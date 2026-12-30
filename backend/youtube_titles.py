"""Read visible YouTube headings from a few source frames of each selected watch."""
from __future__ import annotations

from difflib import SequenceMatcher
from pathlib import Path
import re
import subprocess
import sys

import numpy as np

import scan_cache
from process_utils import NO_WINDOW

MODEL = "PaddlePaddle/cyrillic_PP-OCRv5_mobile_rec_onnx"
REVISION = "2cef88145434beb8afa9dd82d77d799eb1ad7b29"


def title_frames(watch, masks, player_rows, fps):
    """Keep only timestamps and player positions. Prefer stable full-screen headings."""
    from watch_sessions import same_title
    full, window, controls = [], [], []
    for i in range(round(watch["start"]*fps), round(watch["end"]*fps)-1):
        if i in player_rows and abs(player_rows[i]-player_rows.get(i+1, 0)) <= 3:
            window.append(i)
        elif i in masks and i+1 in masks and i not in player_rows and i+1 not in player_rows:
            # Bright backgrounds can saturate the small title mask even though
            # both frames show controls and the source heading remains legible.
            if (same_title(masks[i], masks[i+1]) or 0) >= .64:
                full.append(i)
            else:
                controls.append(i)

    result = []
    for candidates in (full or controls, window):
        if not candidates:
            continue
        if len(candidates) == 1:
            candidates = [candidates[0], candidates[0]+1]
        # Spread reads over independent observations, away from overlay fades.
        last = len(candidates)-1
        for j in dict.fromkeys(round(p*last) for p in (.45, .15, .8, .03, .97)):
            i = candidates[j]
            result.append([(i+.5)/fps, player_rows.get(i,0)])
    return result


class Reader:
    """Single-line CTC recognition. Reuse one CPU session across a scan."""

    def __init__(self):
        import onnxruntime as rt
        import yaml
        from semantic_search import model_file

        cfg = Path(model_file("inference.yml", MODEL, REVISION))
        tokens = yaml.safe_load(cfg.read_text(encoding="utf-8"))["PostProcess"]["character_dict"]
        self.alphabet = [""] + tokens + [" "]
        options = rt.SessionOptions()
        options.intra_op_num_threads = 3
        options.log_severity_level = 3
        self.session = rt.InferenceSession(model_file("inference.onnx", MODEL, REVISION),
                                           options, providers=["CPUExecutionProvider"])
        self.name = self.session.get_inputs()[0].name

    def read(self, image):
        gray = (255-image).astype(np.float32)/127.5 - 1
        data = np.tile(gray[None, None], (1, 3, 1, 1))
        probs = self.session.run(None, {self.name: data})[0][0]
        ids = probs.argmax(axis=1)
        keep = (ids != 0) & np.r_[True, ids[1:] != ids[:-1]]
        if not keep.any():
            return "", 0.
        text = "".join(self.alphabet[i] for i in ids[keep])
        return text, float(probs.max(axis=1)[keep].mean())


def _heading(record, time, row):
    """Use the same player crop as the scan, at the original file time."""
    import imageio_ffmpeg
    from youtube_visual import _crop

    center = (row+19)*3 if row else 35
    filters = [_crop(record["crop"]), "scale=1920:1080:flags=bicubic", "format=gray",
               f"crop=1920:80:0:{center-35}", "scale=3840:160:flags=bicubic"]
    args = [imageio_ffmpeg.get_ffmpeg_exe(), "-nostdin", "-v", "error", "-ss",
            str(record["offset"]+time), "-threads", "2", "-i", record["source"],
            "-map", "0:v:0", "-frames:v", "1", "-vf", ",".join(filters), "-f", "rawvideo", "-"]
    frame = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           timeout=12, creationflags=NO_WINDOW, check=True).stdout
    if len(frame) != 3840*160:
        return None
    strip = np.frombuffer(frame, dtype=np.uint8).reshape(160,3840)
    return _line(strip[46:94, 20:2668] if row else strip[46:94, 28:3600])


def _line(strip):
    # Avoid accepting a suffix when the webcam hides the start of the title.
    xs = np.flatnonzero((strip > 213).sum(axis=0) >= 2)
    if not len(xs) or xs[0] > 80:
        return None
    gaps = np.flatnonzero(np.diff(xs) > 64)
    end = int(xs[gaps[0]] if len(gaps) else xs[-1])
    if end < 90 or end+12 >= strip.shape[1]:
        return None
    line = strip[:, :end+24]
    if np.median(line) > 85:
        line = np.maximum(0, 255 - (255-line.astype(np.float32))*1.4).astype(np.uint8)
    return line


_LATIN = "ABCEHKMOPTXIaceopxyi"
_CYRILLIC = "АВСЕНКМОРТХІасеорхуі"


def _script(match):
    """Unify lookalikes only when a whole word can be written in one script."""
    word = match.group()
    latin = len(re.findall("[A-Za-z]", word))
    if 0 < latin < len(word):
        english = word.translate(str.maketrans(_CYRILLIC, _LATIN))
        russian = word.translate(str.maketrans(_LATIN, _CYRILLIC))
        can_latin = english.isascii()
        can_cyrillic = not re.search("[A-Za-z]", russian)
        if can_latin and (not can_cyrillic or latin > len(word)/2):
            return english
        if can_cyrillic and (not can_latin or latin < len(word)/2):
            return russian
    return word


def _clean(text):
    text = " ".join(text.split())
    if (not 3 <= len(text) <= 110 or sum(c.isalpha() for c in text) < 3 or
            text.endswith(("…", "...")) or re.search(r"(.)\1{5}|https?://", text, re.I)):
        return ""
    text = re.sub(r" /(?=\w)", " / ", text)
    return re.sub("[A-Za-zА-Яа-яЁёІі]+", _script, text)


def _agree(readings):
    """Require a majority of independent frames. Never splice guessed words."""
    if len(readings) < 2:
        return ""
    keys = [text.casefold() for text, _ in readings]
    matches = [[j for j,b in enumerate(keys) if SequenceMatcher(None,a,b).ratio() >= .92]
               for a in keys]
    i = max(range(len(keys)), key=lambda i: (len(matches[i]), keys.count(keys[i]), readings[i][1]))
    return readings[i][0] if len(matches[i]) > len(keys)/2 else ""


def _recognize(reader, record, frames):
    for window in (False, True):
        readings = []
        seen = set()
        for time, row in frames:
            if bool(row) != window or time in seen:
                continue
            seen.add(time)
            try:
                line = _heading(record, time, row)
            except (OSError, subprocess.SubprocessError):
                continue
            if line is None:
                continue
            text, confidence = reader.read(line)
            text = _clean(text)
            if text and confidence >= .90:
                readings.append((text, confidence))
                if len(readings) == 3 and len({t for t,_ in readings}) == 1:
                    break
        if len(readings) >= 2:
            return _agree(readings)
    return ""


def timeline_titles(rows, records, *, shorts=False):
    """Resolve only selected watches. A failed optional OCR pass must not block editing."""
    reader = None
    results = {}
    titles = [""]*len(rows)
    for i, (start, end, _, _, detail) in enumerate(rows):
        if shorts:
            # The reaction trigger, not a long lead-in, identifies the player.
            trigger = re.match(r"^.*? · (\d+\.\d+) · ", detail)
            if not trigger:
                continue
            start = float(trigger[1])
            end = start+.001
        candidates = []
        for record in records:
            for watch in record.get("sessions", []):
                a, b = record["origin"]+watch["start"], record["origin"]+watch["end"]
                overlap = min(end,b)-max(start,a)
                if overlap > 0 and watch.get("title_frames"):
                    candidates.append((overlap, record, watch["title_frames"]))
        if not candidates:
            continue
        _, record, frames = max(candidates, key=lambda x: x[0])
        if id(frames) in results:
            titles[i] = results[id(frames)]
            continue
        try:
            path = Path(record["source"])
            stat = path.stat()
        except (KeyError, OSError):
            continue
        key = ["youtube-title", 1, REVISION, str(path), stat.st_size, stat.st_mtime_ns,
               record["offset"], record["crop"], frames]
        cache = scan_cache.record("video", key)
        title = scan_cache.read(cache).get("title", "")
        if not title and reader is not False:
            try:
                if reader is None:
                    reader = Reader()
                title = _recognize(reader, record, frames)
                if title:
                    scan_cache.save(cache, {"title": title})
            except Exception as exc:
                # Do not retry a failed model download for each remaining watch.
                # Previously cached titles are still usable offline.
                print("YouTube title recognition unavailable:", type(exc).__name__, file=sys.stderr)
                reader = False
        titles[i] = results[id(frames)] = title
    return titles
