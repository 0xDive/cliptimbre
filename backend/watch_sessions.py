"""Find contiguous watches, preserving pauses, commentary and ordinary trims."""
from __future__ import annotations

from collections import Counter
import numpy as np

from clip_context import sequence_text


def title_mask(frame):
    """Compare visible full-screen titles across player gestures without storing text."""
    strip = frame[5:19, 6:460]
    bright = strip.min(axis=2) > 160
    if not 75 < bright.sum() < 1400 or bright[0].sum() > 25 or bright[-1].sum() > 25:
        return None
    return bright


def tab_mask(frame):
    # A browser tab can disambiguate two adjacent windowed videos. Require
    # a visible favicon and text. This tiny binary mask stays in RAM only.
    tab = frame[:12, :80]
    r,g,b = tab[:, :23].astype(np.int16).transpose(2,0,1)
    if ((r > 140) & (r-g > 70) & (r-b > 60)).sum() < 5:
        return None
    text = tab[2:12,22:].min(axis=2) > 120
    return text if 25 < text.sum() < 180 else None


def same_title(left, right):
    if left is None or right is None or left.shape != right.shape:
        return None
    return (left & right).sum() / max(1, left.sum(), right.sum())


def _runs(mask):
    return np.flatnonzero(np.diff(mask, prepend=False, append=False)).reshape(-1, 2)


def _gestures(icons, positions, titles, fps, embedded):
    visible = np.asarray(icons) | (np.asarray(positions) >= .1)
    for start, end in _runs(visible):
        if end-start < 2:
            continue
        bar = [v for v in positions[start:end] if v]
        # A permanently fixed red line in a game or desktop UI is weak evidence.
        if not any(icons[start:end]) and (len(bar) < 3 or max(bar)-min(bar) < .003):
            continue
        first = None
        for i in range(start, end):
            if i > start and embedded[i] != embedded[i-1]:
                if i-start >= 2:
                    yield start, i, first
                start, first = i, None
            title = titles.get(i)
            if first is None:
                first = title
            # A different title can appear without controls ever fading away.
            if title is None or i+1 == end or i-start < fps:
                continue
            similarity = same_title(first, title)
            if similarity is not None and similarity < (.82 if embedded[i] else .38) and (same_title(title, titles.get(i+1)) or 0) > .75:
                yield start, i, first
                start, first = i, title
        if end-start >= 2:
            yield start, end, first


def detect_sessions(motion, icons, positions, labels, duration, fps, titles=None, embedded=None):
    """Return source-relative playback intervals with player evidence."""
    if not motion:
        return []
    embedded = embedded if embedded is not None else [False]*len(icons)
    gestures = list(_gestures(icons, positions, titles or {}, fps, embedded))
    if not gestures:
        return []
    n = len(motion)
    # Propagate sparse CLIP labels between sampled frames. Do not equate any
    # individual shot of a game, menu or slide in a video with leaving YouTube.
    interface = np.zeros(n, bool)
    last = ""
    for i in range(n):
        last = labels.get(i, last)
        interface[i] = last in {"Browsing", "Browser", "Chat", "Menu", "Desktop", "Game"}
    for a, b, _ in gestures:
        interface[a:b] = False
    gaps = [(a, b) for a,b in _runs(interface) if b-a >= 4*fps]
    splits = []
    left = 0
    right = n
    first, final = gestures[0][0], gestures[-1][1]
    for a,b in gaps:
        if b <= first:
            left = b
        if a >= final:
            right = a
            break
    # A static intermission between leaving the browser and re-entering
    # playback is not an introduction to the next watch.
    for a,b in _runs(np.asarray(motion) < 1.5):
        if b-a >= 8*fps and not any(icons[a:b]) and any(icons[b:b+4*fps]):
            if b <= first and a-left <= 3*fps:
                left = b
            elif any(0 <= a-y <= 3*fps for _,y in gaps):
                gaps.append((a,b))
    gaps.sort()
    references = {}
    for i,(start, end, title) in enumerate(gestures):
        if i:
            prev = gestures[i-1][1]
            middle = [(a,b) for a,b in gaps if prev <= a and b <= start]
            before = max(positions[max(0, prev-4*fps):prev], default=0)
            after = max(positions[start:min(end,start+4*fps)], default=0)
            same = same_title(references.get(embedded[start]), title)
            reset = before > .78 and after < .21 and (after or any(icons[start:end]))
            changed = same is not None and same < (.82 if embedded[start] else .46)
            resumed = (same is not None and same > (.9 if embedded[start] else .54)) or (
                before > 0 and after > 0 and -.035 <= after-before <= .1 and not changed)
            if middle and not (resumed and start-prev < 120*fps):
                splits.append((middle[0][0], middle[-1][1]))
                references.clear()
            elif (changed or reset) and not resumed:
                # A switch of title or near-end to start seek reset. Prefer the
                # actual cut immediately before the new overlay if one is visible.
                lo = max(prev, start-3*fps)
                pivot = max(range(lo,start+1), key=lambda j: motion[j])
                pivot = pivot if motion[pivot] >= 22 else start
                splits.append((pivot, pivot))
                references.clear()
        if title is not None:
            references[embedded[start]] = title
    result = []
    for stop, following in [*splits,(right,n)]:
        a,b = int(left),int(stop)
        left = following
        anchors = [(i,j) for i,j,_ in gestures if a <= i < b]
        if not anchors or b-a < 3*fps or sum(m > 2.2 for m in motion[a:b]) < 3:
            continue
        content = Counter(label for i,label in labels.items() if a <= i < b and
                          label not in {"Desktop","Browser","Browsing","Menu","Chat"})
        if not content:
            continue
        scene = content.most_common(1)[0][0]
        if scene == "Game" and not any(icons[a:b]):
            continue
        result.append(dict(start=a/fps, end=min(duration,b/fps if b < n else duration),
                           scene=scene, gestures=len(anchors)))
    return result


def _watches(records, duration):
    """Stitch across normal trims of one stream, never across holes or large jumps."""
    previous = None
    for record in sorted(records, key=lambda x: x["origin"]):
        origin = record["origin"]
        for session in record["sessions"]:
            a = max(0., origin+session["start"])
            b = min(duration, origin+session["end"])
            if b <= a:
                continue
            events = [(origin+e["at"], e["kind"]) for e in record["youtube"]
                      if a <= origin+e["at"] < b and e["kind"] == "Player pause"]
            faces = [(origin+e["at"], e["label"]) for e in record.get("expressions", [])
                     if a <= origin+e["at"] < b]
            offset = record.get("offset", 0)
            if (previous and abs(previous["end"]-a) < .002 and
                    previous["source"] and previous["source"] == record.get("source") and
                    -.002 <= offset-previous["offset"] < 30 and previous["origin"] != origin):
                previous["end"] = b
                previous["offset"] = offset+record["duration"]
                previous["origin"] = origin
                previous["events"].extend(events)
                previous["faces"].extend(faces)
            else:
                if previous:
                    yield previous
                previous = dict(start=a, end=b, events=events, faces=faces, origin=origin,
                                scene=session["scene"], source=record.get("source"),
                                offset=offset+record["duration"])
    if previous:
        yield previous


def select_watches(records, duration, settings, voice=None):
    """Keep the original watch intact. No short-clip duration or speech requirement."""
    minimum, before, after = (settings[k] for k in ("watch_min", "watch_before", "watch_after"))
    if not (5 <= minimum <= 3600 and 0 <= before <= 120 and 0 <= after <= 300 and 1 <= settings["count"] <= 30):
        raise ValueError("Invalid watch settings")
    watches = list(_watches(records, duration))
    rows = []
    for i,watch in enumerate(watches):
        start, end = watch["start"], watch["end"]
        if end-start < minimum:
            continue
        if voice is not None and not any(min(s["end"],end)-max(s["start"],start) >= .4
                                         for s in voice["speech_matches"]):
            continue
        # The next watch owns its requested lead-in. Never duplicate a frame.
        a = max(watches[i-1]["end"] if i else 0., start-before)
        b = min(end+after, max(end,watches[i+1]["start"]-before) if i+1 < len(watches) else duration)
        steps = [(start, "Playback"), *watch["events"], *watch["faces"]]
        steps.append((end, "Watch end"))
        detail = f"Full watch · {watch['scene']} · {sequence_text(steps)}"
        rows.append((a,b,"Highlight",len(watch["events"]),detail))
        if len(rows) == settings["count"]:
            break
    return rows
