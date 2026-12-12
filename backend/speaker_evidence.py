"""Conservative post-processing of normalized speaker similarities."""

from statistics import median


def guard_boundaries(segments: list[dict], index: int, start: float, end: float) -> tuple[float, float]:
    """Keep local probes on the detected utterance and away from adjacent hits."""
    original = segments[index]
    left, right = original["start"], original["end"]
    # Each side can extend into at most half the gap. A strong transition in
    # the next utterance must not attract both markers to the same frame.
    if index and start < (segments[index - 1]["end"] + left) / 2:
        start = left
    if index + 1 < len(segments) and end > (right + segments[index + 1]["start"]) / 2:
        end = right
    # Keep enough original speech for the pause detector's confirmation test.
    if min(right, end) - max(left, start) < min(0.18, (right - left) * 0.60):
        return left, right
    return start, end


def reference_weights(affinities: list[float]) -> list[float]:
    """Reduce the influence of isolated samples only for a consistent profile.

    Each affinity is the sample's mean cosine similarity to the *other*
    references. A small or incoherent profile doesn't identify a reliable
    majority, so retain its original uniform weights.
    """
    if len(affinities) < 4:
        return [1.0] * len(affinities)
    center = median(affinities)
    if center < 0.30:
        return [1.0] * len(affinities)
    spread = median(abs(score - center) for score in affinities)
    tolerance = max(0.15, 3 * spread)
    return [max(0.2, 1 - max(0.0, center - score - tolerance) / tolerance) for score in affinities]


def matching_windows(meta: list[dict], scores: list[float], threshold: float) -> list[bool]:
    """Resolve isolated borderline decisions using overlapping windows only."""
    flags = [score >= threshold for score in scores]
    for i in range(1, len(scores) - 1):
        left, middle, right = meta[i - 1], meta[i], meta[i + 1]
        if not (left["speech_index"] == middle["speech_index"] == right["speech_index"]):
            continue
        # The neighbours must share some audio. Never interpolate across a
        # silence, a standalone short utterance or a non-overlapping hop.
        if left["end"] <= right["start"]:
            continue
        margin = scores[i] - threshold
        if -0.035 <= margin < 0 and min(scores[i - 1], scores[i + 1]) >= threshold + 0.06:
            flags[i] = True
        elif 0 <= margin < 0.025 and max(scores[i - 1], scores[i + 1]) < threshold - 0.08:
            flags[i] = False
    return flags
