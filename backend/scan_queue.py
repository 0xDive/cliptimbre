"""Run selected ClipTimbre checks in two lanes with cancellable process trees."""
from __future__ import annotations

import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

from process_utils import NO_WINDOW

STAGES = {"voice": "analyze.py", "speech": "pauses.py", "safety": "ad_safety.py",
          "video": "video_pauses.py", "moments": "moments.py"}


def stop(proc):
    if os.name == "nt":
        subprocess.run(["taskkill.exe", "/PID", str(proc.pid), "/T", "/F"], creationflags=NO_WINDOW, check=False)
    else:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    proc.wait()


def publish(path, text):
    temp = path.with_suffix(".tmp")
    temp.write_text(text, encoding="utf-8")
    temp.replace(path)


def input_state(plan):
    """Refuse to mix stages if media was replaced while a scan was paused."""
    paths = set()
    for stage, *args in plan:
        for i, flag in enumerate(args[:-1]):
            path = Path(args[i+1])
            if flag in ("--audio", "--terms"):
                paths.add(path)
            if flag in ("--manifest", "--video"):
                paths.add(path)
                clips = json.loads(path.read_text(encoding="utf-8"))["clips"]
                paths.update(Path(clip["path"]) for clip in clips)
            if flag == "--data-dir" and stage == "voice":
                active = path / "active_profile.txt"
                paths.add(active)
                if "--speakers" in args:
                    paths.update((path / "profiles").glob("*/refs/ref_*.wav"))
                    paths.update((path / "profiles").glob("*/profile.json"))
                elif active.exists():
                    name = active.read_text(encoding="utf-8").strip()
                    paths.update((path / "profiles" / name / "refs").glob("ref_*.wav"))
    stamps = {}
    for path in paths:
        try:
            stat = path.stat()
            stamps[str(path)] = [stat.st_size, stat.st_mtime_ns]
        except FileNotFoundError:
            stamps[str(path)] = None
    return json.dumps([plan, stamps], sort_keys=True)


def request(folder):
    if (folder / "cancel").exists():
        return 2
    if (folder / "pause").exists():
        return 3
    return 0


def run(folder):
    plan = json.loads((folder / "plan.json").read_text(encoding="utf-8"))
    if request(folder):
        return request(folder)
    state = input_state(plan)
    inputs = folder / "inputs.json"
    if inputs.exists() and inputs.read_text(encoding="utf-8") != state:
        print("Scan inputs have changed. Start a new scan.", file=sys.stderr)
        return 4
    publish(inputs, state)
    settings = folder / "scan.json"
    config = json.loads(settings.read_text(encoding="utf-8")) if settings.exists() else {}
    env = os.environ.copy()
    if config.get("cache"):
        env["CLIPTIMBRE_CACHE"] = str(folder.parent.parent / "cache")
    # Audio consumers run in order, so only one process can populate the mapping.
    audio = [args for stage, *args in plan if stage != "video" and
             ("--audio" in args or "--manifest" in args)]
    if len(audio) > 1 and any(stage in ("safety", "moments") for stage, *_ in plan):
        args = audio[0]
        flag = "--audio" if "--audio" in args else "--manifest"
        env["CLIPTIMBRE_SOURCE"] = str(Path(args[args.index(flag)+1]).resolve())
        env["CLIPTIMBRE_PCM"] = str(folder / "mix.f32")
    waiting = {}
    finished = set()
    for stage, *options in plan:
        outputs = [Path(options[j+1]) for j, flag in enumerate(options)
                   if flag in ("--output", "--output-json", "--output-tsv", "--samples-out", "--speakers")]
        if (folder / f"{stage}.done").exists() and all(path.is_file() for path in outputs):
            finished.add(stage)
            continue
        if stage == "safety":
            options.extend(["--checkpoint-dir", str(folder / "transcript")])
        waiting[stage] = options
    active = {}
    last = 0
    started = time.monotonic()
    elapsed_file = folder / "elapsed"
    previous = float(elapsed_file.read_text()) if elapsed_file.exists() else 0
    try:
        while waiting or active:
            if request(folder):
                return request(folder)
            for stage in list(waiting):
                if stage != "video" and any(k != "video" for k in active):
                    continue
                if stage == "moments" and "--samples-in" in waiting[stage] and ("video" in active or "video" in waiting):
                    continue
                script = Path(__file__).with_name(STAGES[stage])
                active[stage] = subprocess.Popen(
                    [sys.executable, "-X", "utf8", str(script), *waiting.pop(stage)],
                    start_new_session=os.name != "nt", creationflags=NO_WINDOW, env=env)
                current = next((k for k in active if k != "video"), "video")
                publish(folder / "stage", f"{current} {len(finished)+1} {len(plan)}")
            for stage, proc in list(active.items()):
                if proc.poll() is None:
                    continue
                del active[stage]
                if proc.returncode:
                    return 1
                publish(folder / f"{stage}.done", "1")
                finished.add(stage)
                if active:
                    publish(folder / "stage", f"{next(iter(active))} {len(finished)+1} {len(plan)}")
            if time.monotonic() - last >= 3 or not last:
                publish(folder / "heartbeat", str(int(time.time())))
                last = time.monotonic()
            if active:
                time.sleep(.2)
        return 0 if input_state(plan) == state else 4
    finally:
        for proc in active.values():
            stop(proc)
        elapsed = previous + time.monotonic() - started
        publish(elapsed_file, str(elapsed))
        if config.get("duration") and elapsed > 0:
            publish(folder / "speed", f"{config['duration']/elapsed:.2f}×  ·  {elapsed:.1f} s")


if __name__ == "__main__":
    folder = Path(sys.argv[1])
    if "--detach" in sys.argv:
        subprocess.Popen([sys.executable, "-X", "utf8", __file__, str(folder)],
                         stdin=subprocess.DEVNULL, start_new_session=True)
        raise SystemExit(0)
    code = 1
    try:
        code = run(folder)
    finally:
        publish(folder / "exit", str(code))
    raise SystemExit(code)
