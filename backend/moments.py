"""Local transcript lookup, motion repeats and audio reaction candidates."""
from __future__ import annotations

import argparse
import base64
import html
from bisect import bisect_left, bisect_right
from collections import defaultdict, deque
import json
from pathlib import Path
import subprocess
import sys

from process_utils import NO_WINDOW
from clip_context import select_context_clips, tokens
from video_pauses import parse_crop, picture_filters


def search(report, query):
    needle = tokens(query)
    if not needle:
        return
    words = report.get("words") or [(s["start"], s["end"], s["text"]) for s in report["segments"]]
    index = [(token, start, end) for start, end, text in words for token in tokens(text)]
    n = len(needle)
    for i, (word, start, _) in enumerate(index):
        if word != needle[0] or [w[0] for w in index[i:i+n]] != needle:
            continue
        if any(index[j][1] - index[j-1][2] > 2 for j in range(i+1, i+n)):
            continue
        context = " ".join(w[0] for w in index[max(0, i-4):i+n+5])
        yield start, index[i+n-1][2], "Phrase", 0, context


def repeats(sequences):
    """Match runs of six or more moving frames sampled at 2 fps."""
    import numpy as np

    # Index small bands of each frame's difference hash. Verify candidates
    # using the pixels, temporal changes and a consistent delay.
    lookup = defaultdict(lambda: deque(maxlen=32))
    frames, times, groups = [], [], []
    for group, (origin, sequence) in enumerate(sorted(sequences, key=lambda x: x[0])):
        for j, frame in enumerate(sequence):
            times.append(origin + j / 2)
            frames.append(frame)
            groups.append(group)
    if len(frames) < 12:
        return
    data = np.asarray(frames, dtype=np.float32).reshape(-1, 9, 16)
    hashes = np.packbits(data[:, :, 1:] > data[:, :, :-1], axis=2).reshape(len(data), -1)
    changes = np.abs(np.diff(data, axis=0)).mean(axis=(1, 2))
    skip = 0
    for i, row in enumerate(hashes):
        candidates = set()
        for band, key in enumerate(row):
            bucket = lookup[band, int(key)]
            if i >= skip:
                candidates.update(bucket)
            bucket.append(i)
        if i < skip or i+6 > len(data) or groups[i] != groups[i+5]:
            continue
        if np.count_nonzero(changes[i:i+5] >= 2.5) < 3:
            continue
        eligible = [k for k in candidates if times[i]-times[k] >= 3 and groups[k] == groups[k+5]]
        if not eligible:
            continue
        errors = np.abs(data[eligible]-data[i]).mean(axis=(1, 2))
        for idx in errors.argsort()[:10]:
            if errors[idx] > 6:
                break
            k = eligible[idx]
            if np.count_nonzero(changes[k:k+5] >= 2.5) < 3:
                continue
            length = 0
            while i+length < len(data) and k+length < i and groups[i+length] == groups[i] and groups[k+length] == groups[k]:
                if np.abs(data[i+length]-data[k+length]).mean() > 7:
                    break
                length += 1
            if length >= 6:
                skip = i+length
                yield times[i], times[i]+length/2, "Replay", 1, f"Earlier at {times[k]:.2f} s"
                break


def sample_video(clips, filters):
    import imageio_ffmpeg
    import numpy as np

    sequences = []
    for clip in clips:
        proc = subprocess.run(
            [imageio_ffmpeg.get_ffmpeg_exe(), "-nostdin", "-v", "error", "-threads", "2",
             "-ss", str(clip["source_offset"]), "-t", str(clip["duration"]), "-i", clip["path"],
             "-map", "0:v:0", "-an", "-vf", ",".join(filters + ["scale=16:9:flags=area"]),
             "-pix_fmt", "gray", "-f", "rawvideo", "-"], stdout=subprocess.PIPE, creationflags=NO_WINDOW)
        if not proc.returncode and proc.stdout:
            sequences.append((clip["timeline_start"], np.frombuffer(proc.stdout, dtype=np.uint8).reshape(-1, 9, 16)))
    if not sequences:
        raise RuntimeError("No video could be sampled")
    return sequences


def reactions(audio):
    """Find unusually loud voiced bursts and rhythmic laugh-like envelopes."""
    import numpy as np

    # 50 ms RMS, limiting temporary allocations on multi-hour timelines.
    size = len(audio) // 800
    if size < 12:
        return
    blocks = audio[:size*800].reshape(size, 800)
    db = 10*np.log10(np.maximum(1e-10, np.einsum("ij,ij->i", blocks, blocks) / 800))
    audible = db[db > -55]
    if not len(audible):
        return
    # Background music can dominate the median and turn ordinary syllables
    # into peaks. Use the upper quartile with limits for quiet or loud mixes.
    threshold = max(-32, min(-10, float(np.percentile(audible, 75)) + 7))
    peaks = np.flatnonzero(db > threshold)
    for group in np.split(peaks, np.flatnonzero(np.diff(peaks) > 9)+1):
        if len(group) < 4:
            continue
        a, b = int(group[0]), int(group[-1])+1
        if b-a > 220:
            continue
        envelope = db[a:b]
        if envelope.max() < threshold + 3:
            continue
        bursts = np.split(group, np.flatnonzero(np.diff(group) > 1)+1)
        gaps = np.diff([part[0] for part in bursts])
        laugh = (len(gaps) >= 3 and 3 <= np.median(gaps) <= 8 and
                 np.std(gaps) <= 2 and np.percentile(envelope, 85)-np.percentile(envelope, 15) > 6)
        # Reject sustained tones and very short transients.
        if not laugh and (np.std(envelope) < 1.0 or len(group) < 6):
            continue
        strength = min(1., .35 + (float(envelope.max())-threshold)/22 + min(len(group), 30)/100)
        kind = "Laughter?" if laugh else "Shout?"
        yield a/20, b/20, kind, strength, "Rhythmic bursts" if laugh else "Loud vocal peak"


def ranked_events(events, votes):
    # A small prior keeps one vote from dominating the entire list.
    weights = defaultdict(list)
    for label, vote in votes:
        weights[label].append(1 if vote == "keep" else -1)
    ranked = []
    times = defaultdict(list)
    for event in sorted(events):
        times[event[2]].append(event[0])
    for start, end, kind, score, detail in events:
        crowd = sum(bisect_right(points, start+6)-bisect_left(points, start-6)
                    for category, points in times.items() if category != kind)
        history = weights[kind]
        score += .32*sum(history)/(3+len(history)) + min(.25, crowd*.12)
        ranked.append((score, start, end, kind, detail))
    return sorted(ranked, reverse=True)


def highlights(events, duration, votes):
    chosen = []
    for score, start, end, kind, detail in ranked_events(events, votes):
        if any(abs(start-t) < 15 for t in chosen):
            continue
        chosen.append(start)
        yield max(0, start-7), min(duration, end+4), "Highlight", score, f"{kind} · {detail}"
        if len(chosen) >= 30:
            break


def as_tsv(rows, titles=None):
    for i, (start, end, kind, score, detail) in enumerate(rows):
        line = f"{start:.4f}\t{end:.4f}\t{kind}\t{score:.4f}\t{' '.join(detail.split())}"
        if titles and titles[i]:
            line += "\t" + " ".join(titles[i].split())
        yield line


def audio_checks(audio, holds, smart, faults, speech=()):
    """Use 50 ms blocks. Smart Cut requires continuous quiet inside a confirmed hold."""
    import numpy as np

    blocks = audio[:len(audio)//800*800].reshape(-1, 800)
    if not len(blocks):
        return
    rms = np.sqrt(np.einsum("ij,ij->i", blocks, blocks) / 800)
    peaks = np.maximum(blocks.max(axis=1), -blocks.min(axis=1))

    def spans(mask, minimum):
        edges = np.flatnonzero(np.diff(mask, prepend=False, append=False))
        for a, b in edges.reshape(-1, 2):
            if b-a >= minimum:
                yield a/20, b/20

    if faults:
        for a,b in spans(peaks < .0001, 60):
            yield a, b, "Silence", 0, "Near silence for at least 3 seconds"
        for a,b in spans(peaks >= .999, 3):
            yield a, b, "Peak", 0, "Repeated peaks near full scale · check for clipping"
        db = 20*np.log10(np.maximum(1e-6, rms))
        loud = db[:len(db)//10*10].reshape(-1, 10)
        levels = np.median(loud, axis=1)
        for i in np.flatnonzero((np.diff(levels) > 20) & (levels[1:] > -10)):
            yield i/2, i/2+1, "Level jump", 0, "Volume rose over 20 dB"
    if smart:
        still = np.zeros(len(blocks), dtype=bool)
        for a,b in holds:
            still[max(0, int(np.ceil(a*20))):int(b*20)] = True
        for a,b in speech:
            still[max(0, a//800-2):(b+799)//800+2] = False
        for a,b in spans(still & (rms < .003) & (peaks < .02), 40):
            yield a+.25, b-.25, "Smart Cut", 0, "Still picture and quiet audio · 250 ms retained on both sides"


def transcript_rows(report):
    for seg in report["segments"]:
        yield seg["start"], seg["end"], "Transcript", 0, seg["text"]


def subtitles(report, web=False, offset=0):
    def stamp(ms):
        seconds, fraction = divmod(ms, 1000)
        minutes, seconds = divmod(seconds, 60)
        hours, minutes = divmod(minutes, 60)
        return f"{hours:02}:{minutes:02}:{seconds:02}{'.' if web else ','}{fraction:03}"

    lines = ["WEBVTT", ""] if web else []
    previous = number = 0
    for start, end, _, _, raw in transcript_rows(report):
        text = " ".join(raw.split())
        a, b = max(previous, round(1000*(offset+start))), round(1000*(offset+end))
        if not text or b <= a:
            continue
        previous = b
        number += 1
        if not web:
            lines.append(str(number))
        lines.extend([f"{stamp(a)} --> {stamp(b)}", html.escape(text, quote=False), ""])
    return "\n".join(lines)+"\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--search")
    parser.add_argument("--query")
    parser.add_argument("--export", type=Path)
    parser.add_argument("--origin", type=float, default=0.)
    parser.add_argument("--samples-in", type=Path)
    parser.add_argument("--voice-report", type=Path)
    parser.add_argument("--smart", action="store_true")
    parser.add_argument("--faults", action="store_true")
    parser.add_argument("--replays", action="store_true")
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--audio", type=Path)
    parser.add_argument("--input-offset", type=float, default=0)
    parser.add_argument("--input-duration", type=float)
    parser.add_argument("--video", type=Path)
    parser.add_argument("--crop", default="0,0,100,100")
    parser.add_argument("--ignore-corners", action="store_true")
    parser.add_argument("--exclude", action="append", default=[])
    parser.add_argument("--reactions", action="store_true")
    parser.add_argument("--highlights", action="store_true")
    parser.add_argument("--auto-edit", type=json.loads)
    parser.add_argument("--clip-transcript", type=Path)
    parser.add_argument("--votes", type=Path)
    parser.add_argument("--duration", type=float)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.search:
        sys.stdout.reconfigure(encoding="utf-8")
        report = json.loads(Path(args.search).read_text(encoding="utf-8"))
        if args.export:
            for ext in (".srt", ".vtt"):
                args.export.with_suffix(ext).write_text(subtitles(report, ext==".vtt", args.origin), encoding="utf-8")
            print("ok")
        else:
            rows = search(report, args.query) if args.query else transcript_rows(report)
            print("\n".join(as_tsv(rows)))
        return
    events = []
    visual = []
    checks, holds = [], []
    if args.samples_in:
        import numpy as np
        sequences = []
        for record in json.loads(args.samples_in.read_text(encoding="utf-8")):
            if "youtube" in record:
                visual.append(record)
                continue
            t = record["origin"]
            holds.extend((a+t,b+t) for a,b in record["holds"])
            if args.replays:
                frames = np.frombuffer(base64.b64decode(record["frames"]), dtype=np.uint8)
                if frames.size:
                    sequences.append((t, frames.reshape(-1, 9, 16)))
            if args.faults:
                for key, label in [("black", "Black frame"), ("stills", "Long freeze")]:
                    checks.extend((a+t, b+t, label, 0, "Check source video") for a,b in record[key])
        if args.replays:
            events.extend(repeats(sequences))
    elif args.video:
        filters = picture_filters(parse_crop(args.crop), args.ignore_corners, [parse_crop(v, 2) for v in args.exclude], fps=2)
        clips = json.loads(args.video.read_text(encoding="utf-8"))["clips"]
        events.extend(repeats(sample_video(clips, filters)))
    if args.auto_edit and args.auto_edit["mode"] == "youtube":
        from watch_sessions import select_watches
        from youtube_titles import timeline_titles
        voice = json.loads(args.voice_report.read_text(encoding="utf-8")) if args.voice_report else None
        rows = select_watches(visual, args.duration, args.auto_edit, voice)
        titles = timeline_titles(rows, visual)
        args.output.write_text("\n".join(as_tsv(rows, titles))+"\n", encoding="utf-8")
        return
    context = args.auto_edit.get("context", 0) if args.auto_edit and args.highlights else 0
    if (args.audio or args.manifest) and context not in (3, 4):
        from timeline_audio import decode_mono_16k, load_manifest_mono_16k
        load = load_manifest_mono_16k if args.manifest else decode_mono_16k
        options = {"allow_silence": True} if args.manifest and (args.faults or args.auto_edit) else {}
        audio = load(args.manifest or args.audio, args.input_offset, args.input_duration, **options)
        if args.smart or args.faults:
            speech = []
            if args.voice_report:
                speech = json.loads(args.voice_report.read_text(encoding="utf-8"))["vad"]["regions_samples"]
            checks.extend(audio_checks(audio, holds, args.smart, args.faults, speech))
        if args.auto_edit and args.auto_edit["mode"] == "full":
            from auto_edit import silence_cuts
            checks.extend(silence_cuts(audio, args.auto_edit, holds if args.samples_in else None,
                                       args.manifest, args.input_offset))
        elif not (args.smart or args.faults) or args.reactions or args.highlights:
            events.extend(reactions(audio))
    results = sorted(events + checks)
    if args.highlights:
        votes = []
        if args.votes and args.votes.exists():
            for line in args.votes.read_text(encoding="utf-8").splitlines()[-200:]:
                pair = line.split("\t")
                if len(pair) == 2 and pair[1] in ("keep", "skip"):
                    votes.append(pair)
        if args.auto_edit:
            ranked = ranked_events(events, votes)
            if context:
                from clip_context import clip_spans
                report = json.loads(args.clip_transcript.read_text(encoding="utf-8"))
                duration = min(args.duration, report["duration_seconds"])
                coverage = clip_spans(duration, args.manifest, args.input_offset)
                voice = json.loads(args.voice_report.read_text(encoding="utf-8")) if args.voice_report else None
                results = select_context_clips(ranked, report, duration, args.auto_edit, coverage, voice, visual)
            else:
                from auto_edit import select_clips
                results = select_clips(ranked, audio, args.duration, args.auto_edit)
        else:
            results = list(highlights(events, args.duration, votes)) + results
    titles = None
    if context == 5 and args.auto_edit["mode"] == "clips":
        from youtube_titles import timeline_titles
        titles = timeline_titles(results, visual, shorts=True)
    args.output.write_text("\n".join(as_tsv(results, titles))+"\n", encoding="utf-8")


if __name__ == "__main__":
    main()
