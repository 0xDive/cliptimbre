"""Run selected ClipTimbre checks sequentially, with a cancellable process tree."""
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
                if active.exists():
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
    for i, (stage, *options) in enumerate(plan):
        if request(folder):
            return request(folder)
        script = Path(__file__).with_name(STAGES[stage])
        completed = folder / f"{stage}.done"
        outputs = [Path(options[j+1]) for j, flag in enumerate(options)
                   if flag in ("--output", "--output-json", "--output-tsv")]
        if completed.exists() and all(path.is_file() for path in outputs):
            continue
        if stage == "safety":
            options.extend(["--checkpoint-dir", str(folder / "transcript")])
        publish(folder / "stage", f"{stage} {i+1} {len(plan)}")
        proc = subprocess.Popen([sys.executable, "-X", "utf8", str(script), *options],
                                start_new_session=os.name != "nt", creationflags=NO_WINDOW)
        last = 0
        while proc.poll() is None:
            code = request(folder)
            if code:
                stop(proc)
                return code
            if time.monotonic() - last >= 3 or not last:
                publish(folder / "heartbeat", str(int(time.time())))
                last = time.monotonic()
            time.sleep(.2)
        if proc.returncode:
            return 1
        publish(completed, "1")
    return 0 if input_state(plan) == state else 4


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
