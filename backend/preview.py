"""Build a short, local source preview without changing Resolve's edit or playhead."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

from process_utils import NO_WINDOW


def ranges(start, end, duration, *, clip=False):
    if clip:
        return [(max(0, start), min(duration, end))]
    a, b = max(0, start-3), min(duration, end+3)
    if end-start <= 25:
        return [(a, b)]
    return [(a, start+3), (end-3, b)]


def render(folder, start, end, duration, output, *, clip=False):
    import imageio_ffmpeg
    from timeline_audio import materialize_manifest_wav

    ffmpeg = imageio_ffmpeg.get_ffmpeg_exe()
    video = folder / "video.json"
    clips = json.loads(video.read_text(encoding="utf-8"))["clips"] if video.exists() else []
    parts = []
    for i, (a, b) in enumerate(ranges(start, end, duration, clip=clip)):
        length = b-a
        audio = folder / f"{i}.wav"
        if (folder / "audio.json").exists():
            try:
                materialize_manifest_wav(folder / "audio.json", audio, a, length)
            except RuntimeError:
                audio.unlink(missing_ok=True)
        args = [ffmpeg, "-nostdin", "-v", "error", "-y", "-threads", "2",
                "-f", "lavfi", "-i", f"color=black:s=768x432:r=24:d={length}"]
        filters = []
        last = "0:v"
        for clip in clips:
            origin = clip["timeline_start"]
            left, right = max(origin, a), min(origin+clip["duration"], b)
            if right <= left:
                continue
            index = len(filters)//2 + 1
            args.extend(["-ss", str(clip["source_offset"]+left-origin), "-t", str(right-left),
                         "-threads", "2", "-i", clip["path"]])
            filters.append(f"[{index}:v]scale=768:432:force_original_aspect_ratio=decrease,"
                           f"pad=768:432:(ow-iw)/2:(oh-ih)/2,setsar=1,setpts=PTS-STARTPTS+{left-a}/TB[p{index}]")
            filters.append(f"[{last}][p{index}]overlay=eof_action=pass:repeatlast=0[v{index}]")
            last = f"v{index}"
        if not filters and not audio.exists():
            raise RuntimeError("No accessible media at the selected time")
        if audio.exists():
            args.extend(["-i", str(audio)])
        else:
            args.extend(["-f", "lavfi", "-i", "anullsrc=r=16000:cl=mono"])
        if filters:
            args.extend(["-filter_complex", ";".join(filters), "-map", f"[{last}]"])
        else:
            args.extend(["-map", "0:v"])
        part = folder / f"{i}.mp4"
        args.extend(["-map", f"{len(filters)//2+1}:a", "-t", str(length), "-c:v", "libx264",
                     "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", str(part)])
        subprocess.run(args, creationflags=NO_WINDOW, check=True, timeout=max(90, length * 2))
        parts.append(part)
    if len(parts) == 1:
        parts[0].replace(output)
    else:
        playlist = folder / "parts.txt"
        playlist.write_text("file 0.mp4\nfile 1.mp4\n", encoding="ascii")
        subprocess.run([ffmpeg, "-nostdin", "-v", "error", "-f", "concat", "-i", str(playlist),
                        "-c", "copy", str(output)], creationflags=NO_WINDOW, check=True, timeout=20)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("folder", type=Path)
    parser.add_argument("start", type=float)
    parser.add_argument("end", type=float)
    parser.add_argument("duration", type=float)
    parser.add_argument("--clip", action="store_true", help="Play the whole proposed clip, without handles")
    args = parser.parse_args()
    cache = args.folder.parent / "previews"
    cache.mkdir(exist_ok=True)
    for old in cache.glob("preview_*.mp4"):
        try:
            if time.time()-old.stat().st_mtime > 3600:
                old.unlink()
        except OSError:
            pass
    output = cache / f"preview_{args.folder.name}.mp4"
    render(args.folder, args.start, args.end, args.duration, output, clip=args.clip)
    player = shutil.which("ffplay")
    if not player and sys.platform == "darwin" and Path("/opt/homebrew/bin/ffplay").is_file():
        player = "/opt/homebrew/bin/ffplay"
    if player:
        subprocess.Popen([player, "-loglevel", "error", "-autoexit", "-window_title", "ClipTimbre", str(output)],
                         creationflags=NO_WINDOW)
    elif os.name == "nt":
        os.startfile(output)
    else:
        subprocess.run(["open" if sys.platform == "darwin" else "xdg-open", str(output)], check=True)


if __name__ == "__main__":
    main()
