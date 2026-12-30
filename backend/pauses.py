#!/usr/bin/env python3
from __future__ import annotations

import argparse
from bisect import bisect_right
import json
import sys
from pathlib import Path

def log(msg: str) -> None:
    print(msg, file=sys.stderr, flush=True)


def normalize_speech(speech: list[tuple[float, float]]) -> list[tuple[float, float]]:
    if not speech:
        return []
    speech = sorted(speech)
    out: list[list[float]] = []
    for start, end in speech:
        if end <= start:
            continue
        if not out or start > out[-1][1]:
            out.append([start, end])
        else:
            out[-1][1] = max(out[-1][1], end)
    return [(a, b) for a, b in out]


def speech_inside_segment(speech: list[tuple[float, float]], start: float, end: float) -> list[tuple[float, float]]:
    out: list[tuple[float, float]] = []
    index = bisect_right(speech, start, key=lambda span: span[1])
    while index < len(speech):
        s, e = speech[index]
        if s >= end:
            break
        out.append((max(start, s), min(end, e)))
        index += 1
    return out


def pause_row(index, segment, start, end, keep, reason):
    return {
        "index": index,
        "streamer_segment": segment,
        "start": start, "end": end, "duration": end-start,
        "target": keep, "delete_start": start + keep/2, "delete_end": end - keep/2,
        "delete_duration": max(0.0, end-start-keep),
        "action": "review" if reason else "auto",
        "reason": reason,
    }


def quiet_intervals(audio, db, speech_samples=None, holds=None, *, include_all=False):
    """20 ms runs below a level or outside speech, measured on the edited mix."""
    import numpy as np

    blocks = audio[:len(audio)//320*320].reshape(-1, 320)
    if not len(blocks):
        return
    if speech_samples is not None:
        quiet = np.ones(len(blocks), dtype=bool)
        for start, end in speech_samples:
            quiet[start//320:(end+319)//320] = False
    else:
        # A short loud transient must break the run even when its RMS is low.
        level = 10 ** (db / 20)
        power = np.einsum("ij,ij->i", blocks, blocks) / 320
        quiet = (power <= level**2) & (blocks.max(axis=1) <= 4*level) & (blocks.min(axis=1) >= -4*level)
    if not include_all and quiet.all():
        return  # A silent or misrouted mix is not evidence for removing a whole video.
    if holds is not None:
        still = np.zeros(len(blocks), dtype=bool)
        for start, end in holds:
            still[max(0, int(np.ceil(start*50))):int(end*50)] = True
        quiet &= still
    edges = np.flatnonzero(np.diff(quiet, prepend=False, append=False))
    for first, last in edges.reshape(-1, 2):
        yield float(first/50), float(last/50)


def recorded_intervals(intervals, manifest=None, offset=0):
    """Exclude holes between timeline clips and join adjacent edits at sample precision."""
    if not manifest:
        yield from intervals
        return
    from timeline_audio import read_manifest, SAMPLE_RATE

    def position(seconds):
        return round((seconds-offset)*SAMPLE_RATE) / SAMPLE_RATE

    covered = normalize_speech([
        (position(c["timeline_start"]), position(c["timeline_start"] + c["duration"]))
        for c in read_manifest(manifest)["clips"]
    ])
    for start, end in intervals:
        yield from speech_inside_segment(covered, start, end)


def long_pauses(intervals, minimum, target, *, speech=(), min_delete=.35, no_activity=False):
    """List long gaps without applying the short-pause review ceiling."""
    pauses = []
    speech = normalize_speech(speech)
    for start, end in intervals:
        if end - start < minimum - 1e-7:
            continue
        keep = min(end-start, target)
        reason = ""
        if no_activity:
            reason = "no_activity"
        elif end-start-keep < min_delete:
            reason = "too_short"
        elif speech_inside_segment(speech, start+keep/2, end-keep/2):
            reason = "other_speech"
        pauses.append(pause_row(len(pauses)+1, 0, start, end, keep, reason))
    return pauses


def speaker_gaps(matches):
    # Use confirmed matches from before display grouping or marker padding.
    regions = normalize_speech([(s["start"],s["end"]) for s in matches])
    for (_, start), (end, _) in zip(regions, regions[1:]):
        yield start, end


def find_pause_candidates(
    segments: list[dict],
    speech: list[tuple[float, float]],
    *,
    min_pause: float,
    target_pause: float,
    max_auto_pause: float,
    review_max_pause: float,
    edge_protect: float,
    min_delete: float,
    speech_matches: list[dict] | None = None,
) -> list[dict]:
    pauses: list[dict] = []
    speech = normalize_speech(speech)
    regions = normalize_speech([(float(seg["start"]), float(seg["end"])) for seg in segments])
    matches = normalize_speech([
        (float(seg["start"]), float(seg["end"])) for seg in (speech_matches or [])
    ])
    if not regions:
        return []

    def confirmed(start: float, end: float) -> bool:
        overlap = sum(b - a for a, b in speech_inside_segment(matches, start, end))
        return overlap >= min(0.18, (end - start) * 0.60)

    for (left_start, gap_start), (gap_end, right_end) in zip(speech, speech[1:]):
        gap = gap_end - gap_start
        if not min_pause <= gap <= review_max_pause:
            continue
        index = bisect_right(regions, gap_start, key=lambda span: span[0]) - 1
        inside = index >= 0 and gap_end <= regions[index][1]
        both_sides = confirmed(max(left_start, gap_start - 0.9), gap_start) and confirmed(
            gap_end, min(right_end, gap_end + 0.9)
        )
        if not inside and not both_sides:
            continue
        # Older reports contain only grouped voice ranges. Keep their existing
        # safety margin until a fresh scan provides independent speaker evidence.
        safely_inside = inside and gap_start >= regions[index][0] + edge_protect and gap_end <= regions[index][1] - edge_protect
        keep = min(target_pause, gap)
        if gap - keep < min_delete:
            continue
        if gap > max_auto_pause:
            reason = "long"
        elif not safely_inside:
            reason = "near_boundary"
        elif speech_matches is not None and not both_sides:
            reason = "unconfirmed_voice"
        else:
            reason = ""
        pauses.append(pause_row(len(pauses)+1, max(1, index+1), gap_start, gap_end, keep, reason))
    return pauses


def detect_speech(samples, pad_ms=20, min_silence_ms=120):
    """Return speech intervals in samples of the mono 16 kHz mix."""
    from timeline_audio import SAMPLE_RATE
    import torch
    from silero_vad import get_speech_timestamps, load_silero_vad

    torch.set_num_threads(1)
    wav = torch.from_numpy(samples)
    minimum, maximum = torch.aminmax(wav)
    peak = max(-minimum.item(), maximum.item())
    if peak > 1.0:
        wav.div_(peak)
    timestamps = get_speech_timestamps(
        wav, load_silero_vad(), sampling_rate=SAMPLE_RATE, threshold=0.5,
        min_speech_duration_ms=250, speech_pad_ms=max(0, pad_ms),
        min_silence_duration_ms=max(30, min_silence_ms), return_seconds=False,
    )
    return [(span["start"], span["end"]) for span in timestamps]


def main() -> int:
    from timeline_audio import SAMPLE_RATE, decode_mono_16k, load_manifest_mono_16k, source_identity

    p = argparse.ArgumentParser(description="Find speech gaps, silence or pauses of a selected speaker")
    source = p.add_mutually_exclusive_group(required=True)
    source.add_argument("--audio")
    source.add_argument("--manifest")
    source.add_argument("--cached-render", action="store_true")
    p.add_argument("--rendered", action="store_true")
    p.add_argument("--input-offset", type=float, default=0.0)
    p.add_argument("--input-duration", type=float, default=None)
    p.add_argument("--mode", choices=("short", "speaker", "dialogue", "silence"), default="short")
    p.add_argument("--silence-db", type=float, default=-42)
    p.add_argument("--result", type=Path, help="Voice report for speaker-specific scans")
    p.add_argument("--analysis-id")
    p.add_argument("--plan-id")
    p.add_argument("--min-pause", type=float, default=0.80)
    p.add_argument("--target-pause", type=float, default=0.22)
    p.add_argument("--max-auto-pause", type=float, default=4.0)
    p.add_argument("--review-max-pause", type=float, default=8.0)
    p.add_argument("--edge-protect", type=float, default=1.5)
    p.add_argument("--min-delete", type=float, default=0.35)
    p.add_argument("--vad-pad-ms", type=int, default=20)
    p.add_argument("--vad-min-silence-ms", type=int, default=120)
    p.add_argument("--output", required=True)
    p.add_argument("--output-json")
    args = p.parse_args()

    audio_path = Path(args.audio).expanduser().resolve() if args.audio else None
    manifest_path = Path(args.manifest).expanduser().resolve() if args.manifest else None
    needs_voice = args.mode in ("short", "speaker")
    if needs_voice and not args.result:
        p.error("Speaker-specific pauses require a voice report")
    if not needs_voice and args.cached_render:
        p.error("Pass the actual audio for a standalone pause scan")
    output_path = Path(args.output).expanduser().resolve()
    payload = json.loads(args.result.read_text(encoding="utf-8")) if needs_voice else {}
    if needs_voice and args.analysis_id is not None and payload.get("analysis_id") != args.analysis_id:
        raise RuntimeError("Find Streamer results changed. Run Find Streamer again")
    segments = payload.get("segments") or []
    vad = payload.get("vad") or {}
    identity = None if args.cached_render else source_identity(
        audio_path, manifest_path, args.input_offset, args.input_duration
    )
    if identity and vad and vad["source"] != identity and not (args.rendered and vad.get("rendered")):
        raise RuntimeError("The source audio changed after Find Streamer")
    reusable = (
        "regions_samples" in vad
        and (args.vad_pad_ms, args.vad_min_silence_ms) == (vad["pad_ms"], vad["min_silence_ms"])
        and (identity == vad["source"] or (args.cached_render and vad.get("rendered")))
    )
    if reusable:
        duration = float(payload["duration_seconds"])
        detected = vad["regions_samples"]
        log("Using speech regions from Find Streamer")
    else:
        if args.cached_render:
            raise RuntimeError("No matching rendered speech regions; run Find Streamer again")
        if manifest_path is not None:
            samples = load_manifest_mono_16k(manifest_path, args.input_offset, args.input_duration,
                                               log=log, allow_silence=not needs_voice)
        else:
            assert audio_path is not None
            samples = decode_mono_16k(audio_path, args.input_offset, args.input_duration, log=log)
        duration = len(samples) / SAMPLE_RATE
        detected = [] if args.mode == "silence" else detect_speech(samples, args.vad_pad_ms, args.vad_min_silence_ms)
        if source_identity(audio_path, manifest_path, args.input_offset, args.input_duration) != identity:
            raise RuntimeError("The source audio changed during the pause scan")
    speech = [(start / SAMPLE_RATE, end / SAMPLE_RATE) for start, end in detected]
    log(f"pause scan VAD regions: {len(speech)}")

    if args.mode == "short":
        pauses = find_pause_candidates(
            segments,
            speech,
            min_pause=max(0.1, args.min_pause),
            target_pause=max(0.0, args.target_pause),
            max_auto_pause=max(args.min_pause, args.max_auto_pause),
            review_max_pause=max(args.max_auto_pause, args.review_max_pause),
            edge_protect=max(0.0, args.edge_protect),
            min_delete=max(0.05, args.min_delete),
            speech_matches=payload.get("speech_matches"),
        )
    else:
        no_activity = False
        if args.mode == "speaker":
            intervals = speaker_gaps(payload["speech_matches"])
        else:
            intervals = list(quiet_intervals(samples, args.silence_db,
                                             detected if args.mode == "dialogue" else None, include_all=True))
            no_activity = len(intervals) == 1 and intervals[0][0] == 0 and intervals[0][1] >= duration-.02
        pauses = long_pauses(recorded_intervals(intervals, manifest_path, args.input_offset),
                             args.min_pause, args.target_pause, min_delete=args.min_delete,
                             speech=speech if args.mode == "speaker" else (), no_activity=no_activity)

    auto = [x for x in pauses if x["action"] == "auto"]
    review = [x for x in pauses if x["action"] == "review"]
    total_delete = sum(float(x["delete_duration"]) for x in auto)
    log(
        f"pause candidates: total={len(pauses)} auto={len(auto)} review={len(review)} "
        f"auto_delete={total_delete:.3f}s"
    )

    output_path.parent.mkdir(parents=True, exist_ok=True)
    lines = ["# start\tend\tduration\ttarget\tdelete_start\tdelete_end\tdelete_duration\taction\tstreamer_segment\treason"]
    if args.plan_id:
        lines.insert(0, f"# plan {args.plan_id}")
    for x in pauses:
        lines.append(
            f"{x['start']:.6f}\t{x['end']:.6f}\t{x['duration']:.6f}\t{x['target']:.6f}\t"
            f"{x['delete_start']:.6f}\t{x['delete_end']:.6f}\t{x['delete_duration']:.6f}\t"
            f"{x['action']}\t{x['streamer_segment']}\t{x['reason']}"
        )
    output_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    if args.output_json:
        out_json = Path(args.output_json).expanduser().resolve()
        out_json.parent.mkdir(parents=True, exist_ok=True)
        out_json.write_text(
            json.dumps(
                {
                    "version": 1,
                    "duration_seconds": duration,
                    "settings": {
                        "mode": args.mode,
                        "silence_db": args.silence_db,
                        "min_pause": args.min_pause,
                        "target_pause": args.target_pause,
                        "max_auto_pause": args.max_auto_pause,
                        "review_max_pause": args.review_max_pause,
                        "edge_protect": args.edge_protect,
                        "min_delete": args.min_delete,
                    },
                    "auto_count": len(auto),
                    "review_count": len(review),
                    "auto_delete_seconds": total_delete,
                    "pauses": pauses,
                },
                ensure_ascii=False,
                indent=2,
            ),
            encoding="utf-8",
        )

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
