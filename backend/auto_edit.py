"""Automatic cuts on the same mono 16 kHz mix used by Moments."""
from __future__ import annotations

import numpy as np


def silence_cuts(audio, settings, holds=None, manifest=None, offset=0):
    """Shorten quiet or speech-free runs, optionally confined to video holds."""
    minimum = settings["minimum_ms"]
    leave = settings["leave_ms"]
    if not 0 <= leave < minimum or minimum < 500 or not -70 <= settings["db"] <= -20:
        raise ValueError("Invalid pause settings")
    from pauses import detect_speech, quiet_intervals, recorded_intervals

    speech = detect_speech(audio) if settings.get("speech_gaps") else None
    detail = "No speech" if speech is not None else "Quiet audio"
    margin = leave / 2000
    intervals = quiet_intervals(audio, settings["db"], speech, holds)
    for first, last in recorded_intervals(intervals, manifest, offset):
        if (last-first)*1000 >= minimum - 1e-6:
            yield first + margin, last - margin, "Cut", 0, detail


def quiet_boundary(audio, target, limit):
    """Find a 150 ms lull between the proposed edit and its inward limit."""
    # Inspect only the neighbourhood of each cut, even on multi-hour mixes.
    first = max(0, round(target * 20) - 41)
    last = min(len(audio) // 800, round(target * 20) + 42)
    if last - first < 3:
        return target
    blocks = audio[first*800:last*800].reshape(-1, 800)
    power = np.einsum("ij,ij->i", blocks, blocks) / 800
    # At least 12 dB below local speech, with a floor for already quiet clips.
    threshold = max(.003**2, min(.02**2, float(np.percentile(power, 80)) / 16))
    quiet = power <= threshold
    centers = np.flatnonzero(quiet[:-2] & quiet[1:-1] & quiet[2:])
    if not len(centers):
        return target
    times = (first + centers + 1.5) / 20
    low, high = sorted((target, limit))
    times = times[(times >= low) & (times <= high)]
    if not len(times):
        return target
    nearest = float(times[np.argmin(np.abs(times - target))])
    return nearest if abs(nearest - target) > .05 else target


def select_clips(ranked, audio, duration, settings):
    """Pick whole, non-overlapping moments in rank order, then assemble in source order."""
    length = min(duration, settings["seconds"])
    count = settings["count"]
    lead = settings["lead"]
    if length <= 0 or not 1 <= count <= 30 or not 0 <= lead < settings["seconds"]:
        raise ValueError("Invalid clip settings")
    chosen = []
    for score, start, end, kind, detail in ranked:
        end = min(end, duration)
        if end <= start or end-start > length:
            continue
        # If the reaction is long or near either edge, trade lead-in for usable context.
        first = max(0, min(duration-length, max(start-lead, end-length)))
        last = first + length
        # Snap inward only. Leave a small buffer around the event and keep
        # most of the requested length even for very short clips.
        shift = min(2, length*.1)
        if 0 < first < start-.25:
            first = quiet_boundary(audio, first, min(start-.25, first+shift))
        if end+.25 < last < duration:
            last = quiet_boundary(audio, last, max(end+.25, last-shift))
        if any(a < last and b > first for a,b,*_ in chosen):
            continue
        chosen.append((first, last, "Highlight", score, f"{kind} · {detail}"))
        if len(chosen) == count:
            break
    return sorted(chosen)
