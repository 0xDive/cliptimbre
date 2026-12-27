"""Small, replaceable analysis records. Never store decoded sound in persistent cache."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import tempfile


def record(group, key):
    root = os.getenv("CLIPTIMBRE_CACHE")
    if not root:
        return None
    digest = hashlib.sha256(json.dumps(key, sort_keys=True).encode()).hexdigest()
    return Path(root) / group / (digest + ".json")


def read(path):
    if path:
        try:
            value = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(value, dict):
                return value
        except (ValueError, OSError):
            pass
    return {}


def save(path, value):
    if not path:
        return
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False, encoding="utf-8") as out:
            temp = Path(out.name)
            json.dump(value, out, ensure_ascii=False)
        temp.replace(path)
    except OSError:
        if "temp" in locals():
            temp.unlink(missing_ok=True)


GROUPS = {"Voice": "timeline_*.npz", "Whisper": "whisper/*.json", "Video": "video/*.json"}


def manage(root, clear=None):
    sizes = []
    for group, pattern in GROUPS.items():
        size = 0
        paths = list(root.glob(pattern))
        if group == "Voice":
            paths.extend(root.glob("windows.sqlite"))
        for path in paths:
            if path.parent.is_symlink() or not path.is_file():
                continue
            if clear in (group, "All"):
                path.unlink(missing_ok=True)
            else:
                size += path.stat().st_size
        display = f"{size / 2**20:.1f} MB" if size >= 2**20 else f"{(size+1023)//1024} KB"
        sizes.append(f"{group} {display}")
    return "  ·  ".join(sizes)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("root", type=Path)
    parser.add_argument("--clear", choices=[*GROUPS, "All"])
    opts = parser.parse_args()
    print(manage(opts.root, opts.clear))
