#!/usr/bin/env python3
"""Find possible playback holds in file-backed timeline video."""

from __future__ import annotations

import argparse
import base64
import os

import scan_cache
import json
from pathlib import Path
import re
import struct
import subprocess
import sys

from process_utils import NO_WINDOW

MIN_HOLD = 1.2
MOTION_CONTEXT = 0.35
SAMPLE_FPS = 10
FREEZE_EVENT = re.compile(r"lavfi\.freezedetect\.freeze_(start|end):\s*([0-9.eE+-]+)")
LUMA_DIFF = re.compile(r"lavfi\.signalstats\.YDIF=([0-9.eE+-]+)")


def parse_crop(value: str, minimum: int = 10) -> tuple[int, int, int, int]:
    try:
        x, y, width, height = (int(field) for field in value.split(","))
    except ValueError as exc:
        raise ValueError("Crop must contain x,y,width,height percentages") from exc
    if not (x >= 0 and y >= 0 and width >= minimum and height >= minimum and x + width <= 100 and y + height <= 100):
        raise ValueError(f"Area must fit in the frame and cover at least {minimum}% of each dimension")
    return x, y, width, height


def preview_position(clips: list[dict], playhead: float) -> tuple[dict, float, bool]:
    """Prefer the clip under the playhead. In a gap show the nearest clip."""
    def distance(clip):
        relative = playhead - clip["timeline_start"]
        if 0 <= relative < clip["duration"]:
            return -1
        return max(-relative, relative - clip["duration"])

    clip = min(clips, key=distance)
    at_playhead = distance(clip) < 0
    relative = playhead - clip["timeline_start"] if at_playhead else clip["duration"] / 2
    return clip, relative, at_playhead


def write_preview(ffmpeg: str, clips: list[dict], playhead: float, output: Path) -> None:
    clip, relative, at_playhead = preview_position(clips, playhead)
    # A seek in the final frame can land just beyond the last decodable PTS.
    for position in (relative, clip["duration"] / 2):
        try:
            proc = subprocess.run(
                [ffmpeg, "-nostdin", "-v", "error", "-threads", "2",
                 "-ss", f'{clip["source_offset"] + position:.9f}', "-i", clip["path"],
                 "-map", "0:v:0", "-frames:v", "1", "-an", "-sn", "-dn",
                 "-vf", "scale=720:405:force_original_aspect_ratio=decrease,setsar=1",
                 "-c:v", "png", "-f", "image2pipe", "-"],
                capture_output=True, timeout=12, creationflags=NO_WINDOW,
            )
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError("Timed out reading the preview frame") from exc
        if proc.returncode == 0 and proc.stdout.startswith(b"\x89PNG\r\n\x1a\n"):
            width, height = struct.unpack_from(">II", proc.stdout, 16)
            output.write_bytes(proc.stdout)
            origin = "playhead" if at_playhead and position == relative else "sample"
            output.with_suffix(".txt").write_text(f"{width} {height} {origin}", encoding="ascii")
            return
        if position == clip["duration"] / 2:
            break
    raise RuntimeError("Could not decode the preview frame")


def freeze_candidates(log: str, duration: float) -> list[tuple[float, float]]:
    freezes: list[list[float | None]] = []
    for kind, raw in FREEZE_EVENT.findall(log):
        seconds = float(raw)
        if kind == "start":
            freezes.append([seconds, None])
        elif freezes and freezes[-1][1] is None:
            freezes[-1][1] = seconds
    # YDIF is mean absolute luma change since the preceding sampled frame.
    # Exclude the transitions into and out of a hold: one cut is not playback.
    changes = [float(value) >= 0.65 for value in LUMA_DIFF.findall(log)]
    context = round(MOTION_CONTEXT * SAMPLE_FPS)
    def blocks_motion(neighbor, gap):
        # A quiet crop can trigger a brief freeze even when YDIF shows motion.
        # Keep the gap requirement for touching stills, full holds, unfinished
        # freezes and logs without frame measurements.
        if gap >= MOTION_CONTEXT:
            return False
        left, right = neighbor
        return gap <= 0 or not changes or right is None or right - left + 1e-6 >= MIN_HOLD

    holds = []
    for index, (start, end) in enumerate(freezes):
        if end is None or end - start + 1e-6 < MIN_HOLD:
            continue
        if start < MOTION_CONTEXT or duration - end < MOTION_CONTEXT:
            continue
        if index:
            previous = freezes[index - 1]
            if previous[1] is None or blocks_motion(previous, start - previous[1]):
                continue
        if index + 1 < len(freezes):
            following_freeze = freezes[index + 1]
            if blocks_motion(following_freeze, following_freeze[0] - end):
                continue
        if changes:
            first, last = round(start * SAMPLE_FPS), round(end * SAMPLE_FPS)
            preceding = changes[max(0, first - context):first]
            following = changes[last + 1:last + 1 + context]
            if sum(preceding) < 2 or sum(following) < 2:
                continue
        holds.append((start, end))
    return holds


def picture_filters(crop, ignore_corners=False, exclusions=(), fps=SAMPLE_FPS):
    """Project source-space exclusions onto the cropped scan grid."""
    x, y, width, height = crop
    filters = [
        f"setpts=PTS-STARTPTS,crop=iw*{width}/100:ih*{height}/100:iw*{x}/100:ih*{y}/100,"
        f"fps={fps},scale=160:90,format=gray",
    ]
    boxes = []
    if ignore_corners:
        boxes.extend((a, b, a+40, b+24) for a in (0, 120) for b in (0, 66))
    for a, b, w, h in exclusions:
        left = max(0, (a-x)*160 // width)
        top = max(0, (b-y)*90 // height)
        right = min(160, -((x-a-w)*160 // width))
        bottom = min(90, -((y-b-h)*90 // height))
        if left < right and top < bottom:
            boxes.append((left, top, right, bottom))
    if boxes:
        masked = bytearray(160*90)
        for a,b,c,d in boxes:
            for row in range(b, d):
                masked[row*160+a:row*160+c] = bytes([1])*(c-a)
            filters.append(f"drawbox=x={a}:y={b}:w={c-a}:h={d-b}:color=black:t=fill")
        if all(masked):
            raise ValueError("The scan area is covered by exclusions. Remove or resize a zone.")
    return filters


def scan_clip(ffmpeg: str, clip: dict, crop: tuple[int, int, int, int], *,
              ignore_corners: bool = False, exclusions=()) -> list[tuple[float, float]]:
    return inspect_clip(ffmpeg, clip, crop, ignore_corners, exclusions, False, False)["holds"]


def inspect_clip(ffmpeg, clip, crop, ignore_corners, exclusions, samples, faults):
    """Split after a single decode. Store source-relative results across timeline edits."""
    # An In/Out edge can leave less than one replay frame. FFmpeg then
    # rejects the empty rawvideo output, discarding the other checks too.
    samples = samples and float(clip["duration"]) >= 3
    source = Path(clip["path"]).resolve()
    stat = source.stat()
    key = [2, str(source), stat.st_size, stat.st_mtime_ns, clip["source_offset"], clip["duration"],
           crop, ignore_corners, exclusions, samples, faults]
    path = scan_cache.record("video", key)
    cached = scan_cache.read(path)
    if all(isinstance(cached.get(k), list) for k in ("holds", "black", "stills")) and isinstance(cached.get("frames"), str):
        return cached
    offset, duration = float(clip["source_offset"]), float(clip["duration"])
    filters = picture_filters(crop, ignore_corners, exclusions)
    filters.extend([
        f"freezedetect=n=-48dB:d={MOTION_CONTEXT}",
        "format=yuv420p,signalstats,metadata=mode=print:key=lavfi.signalstats.YDIF",
    ])
    branches = [",".join(filters) + "[motion]"]
    if samples:
        replay = picture_filters(crop, ignore_corners, exclusions, fps=2)
        branches.append(",".join(replay + ["scale=16:9:flags=area", "format=gray"]) + "[out]")
    if faults:
        branches.append("setpts=PTS-STARTPTS,fps=10,scale=160:90,blackdetect=d=0.5:pix_th=0.05[black]")
    labels = [f"[v{i}]" for i in range(len(branches))]
    graph = f"[0:v:0]split={len(labels)}" + "".join(labels) + ";" + ";".join(
        name + branch for name, branch in zip(labels, branches))
    output = ["-map", "[motion]", "-f", "null", os.devnull]
    if faults:
        output.extend(["-map", "[black]", "-f", "null", os.devnull])
    if samples:
        output.extend(["-map", "[out]", "-c:v", "rawvideo", "-threads:v", "1", "-f", "rawvideo", "-"])
    proc = subprocess.run(
        [ffmpeg, "-nostdin", "-hide_banner", "-nostats", "-threads", "2",
         "-ss", f"{offset:.9f}", "-t", f"{duration:.9f}", "-i", clip["path"],
         "-filter_complex_threads", "1", "-filter_complex", graph, "-y", *output],
        capture_output=True, check=False, creationflags=NO_WINDOW)
    log = proc.stderr.decode(errors="replace")
    if proc.returncode:
        raise RuntimeError(log[-2500:].strip())
    black = [(float(a), float(b)) for a,b in re.findall(r"black_start:([.0-9]+) black_end:([.0-9]+)", log)
             if float(b)-float(a) >= .5]
    stills = []
    start = None
    for kind, raw in FREEZE_EVENT.findall(log) + [("end", duration)]:
        if kind == "start":
            start = float(raw)
        elif start is not None:
            if float(raw) - start >= 5:
                stills.append((start, float(raw)))
            start = None
    data = {"holds": freeze_candidates(log, duration), "black": black, "stills": stills,
            "frames": base64.b64encode(proc.stdout).decode("ascii")}
    if source.stat().st_mtime_ns == stat.st_mtime_ns:
        scan_cache.save(path, data)
    return data


def main() -> int:
    import imageio_ffmpeg

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--crop", default="0,0,100,100")
    parser.add_argument("--exclude", action="append", default=[])
    parser.add_argument("--preview-at", type=float, help="Write one source frame at this timeline position in seconds")
    parser.add_argument("--ignore-corners", action="store_true", help="Mask webcam overlays in the four corners")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--samples-out", type=Path)
    parser.add_argument("--webcam", help="Recorded webcam rectangle in source percentages")
    parser.add_argument("--youtube", action="store_true", help="Find player pauses and scene changes")
    parser.add_argument("--replays", action="store_true")
    parser.add_argument("--faults", action="store_true")
    args = parser.parse_args()
    crop = parse_crop(args.crop)
    exclusions = [parse_crop(value, 2) for value in args.exclude]
    clips = json.loads(args.manifest.read_text(encoding="utf-8"))["clips"]
    ffmpeg = imageio_ffmpeg.get_ffmpeg_exe()
    if args.preview_at is not None:
        write_preview(ffmpeg, clips, args.preview_at, args.output)
        return 0
    records = []
    face_frames = 0
    if args.youtube or args.webcam:
        from youtube_visual import scan
        if not args.samples_out:
            parser.error("Visual analysis requires --samples-out")
        records = list(scan(ffmpeg, clips, crop if args.youtube else None, args.ignore_corners, exclusions,
                            args.output.with_name("visual.progress.json"),
                            parse_crop(args.webcam, 5) if args.webcam else None))
        face_frames = sum(r["face_frames"] for r in records)
        if args.youtube or not args.replays:
            args.samples_out.write_text(json.dumps(records), encoding="utf-8")
            args.output.write_text(f"# scanned\t{len(records)}\n# faces\t{face_frames}\n", encoding="utf-8")
            return 0
    holds = []
    scanned = 0
    for clip in clips:
        try:
            data = inspect_clip(ffmpeg, clip, crop, args.ignore_corners, exclusions,
                                args.replays, args.faults)
            candidates = data["holds"]
            records.append(dict(data, origin=clip["timeline_start"]))
        except (RuntimeError, OSError) as exc:
            print(exc, file=sys.stderr)
            continue
        scanned += 1
        origin = float(clip["timeline_start"])
        holds.extend((origin + start, origin + end) for start, end in candidates)
    if not scanned:
        raise RuntimeError("No clips could be decoded as video")
    if args.samples_out:
        args.samples_out.write_text(json.dumps(records), encoding="utf-8")
    lines = [f"# scanned\t{scanned}"]
    if args.webcam:
        lines.append(f"# faces\t{face_frames}")
    lines.extend(f"{start:.6f}\t{end:.6f}" for start, end in sorted(holds))
    args.output.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (ValueError, RuntimeError) as exc:
        raise SystemExit(str(exc)) from exc
