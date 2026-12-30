"""Local, word-timed clip selection on the edited audio, in seconds relative to the scan."""
from __future__ import annotations

from bisect import bisect_left, bisect_right
from dataclasses import dataclass
import math
import re


def sequence_text(steps):
    return " → ".join(f"{kind}@{time:.3f}" for time,kind in sorted(steps))


def tokens(text):
    return re.findall(r"[^\W_]+", text.casefold().replace("ё", "е"))


# These are cues for ranking, never replacement dialogue or generated summaries.
OPENING = re.compile(r"\b(однажды|помните|представь(?:те)?|прикинь(?:те)?|знаете что|вот история|короче говоря|"
                     r"сейчас покажу|а что если|imagine|remember when|one day|what if|let me tell you|watch this)\b")
TURN = re.compile(r"\b(оказал[а-я]*|в итоге|и тут|внезапно|на самом деле|вот почему|в конце концов|и тогда|"
                  r"turns out|it turned out|in the end|suddenly|that s why|and then)\b")
CONTINUATION = re.compile(r"^(и|но|поэтому|потому|зато|то есть|хотя|просто он|and|but|because|so|except|then)\b")
QUESTION = re.compile(r"^(почему|зачем|кто|когда же|как же|а вы|кто нибудь|why|how do|have you|did you|who)\b")
STOP = re.compile(r'[.!?…]+[»”"\')\]]*$')
BREAK = 3.2  # Do not bridge a long stretch without dialogue to fetch more sentences.


@dataclass(frozen=True)
class Line:
    start: float
    end: float
    text: str
    terms: tuple[str, ...]
    question: bool
    opening: bool
    turn: bool
    dependent: bool
    complete: bool


def clip_spans(duration, manifest, offset):
    """Keep normal trims continuous, but stop at holes and large jumps in the source."""
    from pauses import recorded_intervals
    cuts = set()
    if manifest:
        from timeline_audio import read_manifest
        previous = {}
        for clip in sorted(read_manifest(manifest)["clips"], key=lambda c: c["timeline_start"]):
            last = previous.get(clip.get("track"))
            previous[clip.get("track")] = clip
            if not last or abs(clip["timeline_start"]-last["timeline_start"]-last["duration"]) > .002:
                continue
            if (clip["path"] != last["path"] or
                    abs(clip["source_offset"]-last["source_offset"]-last["duration"]) >= 30):
                cut = clip["timeline_start"]-offset
                if 0 < cut < duration:
                    cuts.add(cut)
    points = [0., *sorted(cuts), duration]
    return recorded_intervals(zip(points, points[1:]), manifest, offset)


def lines(report, duration, limit, boundaries=()):
    """Whisper segments can contain several turns or split mid-sentence. Use word times first."""
    raw = report.get("words") or [(s["start"], s["end"], s["text"]) for s in report.get("segments", [])]
    words = sorted((max(0., a), min(duration, b), w.strip()) for a, b, w in raw
                   if math.isfinite(a) and math.isfinite(b) and 0 <= a < b <= duration+.1 and w.strip())
    part = []
    for i, (start, end, text) in enumerate(words):
        part.append(text)
        if len(part) == 1:
            first = start
        following = words[i+1] if i+1 < len(words) else None
        gap = following[0] - end if following else math.inf
        punctuated = bool(STOP.search(text))
        # Never split overlapping words. In a long monologue use a breath or
        # clause break; a hard word boundary is the last resort for missing punctuation.
        elapsed = end-first
        edge = bisect_right(boundaries, start)
        at_cut = following and edge < len(boundaries) and boundaries[edge] <= following[0]
        if gap < 0 or not (at_cut or punctuated or gap >= .72 or
                           (elapsed >= 4 and (gap >= .36 or text.endswith((",", ";", ":")))) or
                           elapsed >= min(12, limit*.72)):
            continue
        sentence = " ".join(part)
        part = []
        terms = tuple(tokens(sentence))
        if not terms:
            continue
        norm = " ".join(terms)
        question = "?" in sentence or (not punctuated and bool(QUESTION.search(norm)))
        yield Line(first, end, sentence, terms, question, question or bool(OPENING.search(norm)),
                   bool(TURN.search(norm)), bool(CONTINUATION.search(norm)), punctuated or gap >= .72)


def _events(ranked, limit):
    """Treat a shout immediately followed by laughter as one event, with one ending."""
    cluster = None
    for event in sorted(ranked, key=lambda row: row[1]):
        score, start, end, kind, _ = event
        if end <= start or end-start > limit:
            continue
        if cluster and start <= cluster[2] + 1.4 and max(end, cluster[2])-cluster[1] <= limit:
            top, a, b, label = cluster
            cluster = max(top, score), a, max(end, b), label if top >= score else kind
        else:
            if cluster:
                yield cluster
            cluster = score, start, end, kind
    if cluster:
        yield cluster


def _exact_hits(units, needle):
    """Match contiguous words, including phrases split between transcript lines."""
    index = [(word, i) for i, u in enumerate(units) for word in u.terms]
    terms = [word for word, _ in index]
    size = len(needle)
    hits = {}
    for j, (word, first) in enumerate(index):
        if word != needle[0] or terms[j:j+size] != needle:
            continue
        last = index[j+size-1][1]
        if all(units[i].start-units[i-1].end <= 2 for i in range(first+1, last+1)):
            hits[first, last] = 1.
    return hits


def _search(units, query, exact):
    needle = tokens(query)
    if not needle:
        return {}
    hits = _exact_hits(units, needle)
    if exact:
        return hits
    from semantic_search import similarities
    # Short fillers often get spurious similarities. Embed complete thoughts
    # and keep the literal matches even when the model struggles with a name.
    indices = [i for i, u in enumerate(units) if len(u.terms) >= 3]
    scores = similarities(query, [units[i].text for i in indices])
    # Prefer passages that also mention a distinctive part of the query.
    # A shared prefix handles inflections such as парик / парика. No word
    # overlap is required for a paraphrase to match.
    generic = {"истор", "расск", "говор", "момен", "реакц", "стрим", "видео", "story", "video", "strea"}
    prefixes = {t[:5] for t in needle if len(t) >= 5} - generic
    for pos, index in enumerate(indices):
        shared = prefixes.intersection(t[:5] for t in units[index].terms)
        if shared and scores[pos] >= .28:
            scores[pos] += min(.28, .12+.07*len(shared))
    threshold = max(.38, max(scores, default=0)-.12)
    for i, score in zip(indices, scores):
        if score >= threshold:
            hits.setdefault((i, i), score)
    return hits


def _replies(report, limit):
    """Use speaker evidence even when Whisper omits a laugh or a whole reply."""
    from pauses import normalize_speech
    target = normalize_speech([(s["start"], s["end"]) for s in report["speech_matches"]])
    other = normalize_speech(report["different_voice"])
    ends = [b for _, b in other]
    for i, (start, end) in enumerate(target):
        last = bisect_right(ends, start)-1
        if last < 0 or start-ends[last] > BREAK or end-start < .65:
            continue
        a, b = other[last]
        # Bridge breaths within the preceding turn. Avoid promoting an isolated
        # low-scoring window in the middle of the chosen speaker's monologue.
        while last > 0 and a-ends[last-1] <= .4:
            last -= 1
            a = other[last][0]
        if b-a < 1.8 or (i and target[i-1][1] > a):
            continue
        setup = max(a, b-min(4., limit*.4))
        yield 1., setup, end if end-setup <= limit*.75 else start+min(4., limit*.4), "Video reply"


def _speech_seeds(units):
    for i, line in enumerate(units):
        last = i == len(units)-1 or units[i+1].start-line.end > BREAK
        first = not i or line.start-units[i-1].end > BREAK
        if line.question and not last:
            yield .89, line.start, line.end, "Question"
        elif (line.opening and not line.question) or line.turn:
            yield .94, line.start, line.end, "Story"
        elif "!" in line.text and len(line.terms) >= 3:
            yield .72, line.start, line.end, "Exclamation"
        elif (first or units[i-1].complete or line.start-units[i-1].end > 1.) and not line.dependent and len(line.terms) >= 6:
            yield .52, line.start, line.end, "Conversation"


def _visual_spans(records, coverage, report, ranked, voice, limit, lead, image_query):
    """Keep the trigger and response in the same recorded audio and video interval."""
    from pauses import normalize_speech, speech_inside_segment
    words = sorted((a, b) for a, b, text in report.get("words", []) if b > a and tokens(text))
    if not words:
        words = sorted((s["start"], s["end"]) for s in report.get("segments", []) if tokens(s["text"]))
    speaker = normalize_speech([(s["start"], s["end"]) for s in voice["speech_matches"]]) if voice else []
    peaks = sorted((a, b, kind, score) for score, a, b, kind, _ in ranked)
    if image_query:
        from youtube_visual import match_scenes
        scores = match_scenes(records, image_query, voice is not None)
    for record in records:
        origin = record["origin"]
        end = origin + record["duration"]
        expressions = [(origin+e["at"], e) for e in record.get("expressions", [])]
        changes = [origin+e["at"] for e in record["youtube"] if e["kind"] == "Scene change"]
        sessions = [(origin+s["start"],origin+s["end"]) for s in record.get("sessions", [])]
        # Never borrow a setup or a response from the adjacent video.
        bounds = sessions or [(origin,end)]
        for low, high in (span for a,b in bounds for span in speech_inside_segment(coverage, a,b)):
            seeds = []
            for event in record["youtube"]:
                if image_query and event["image"] not in scores:
                    continue
                at = origin + event["at"]
                paused = event["kind"] == "Player pause"
                if not low <= at < high:
                    continue
                first = max(low, at + (.18 if paused else -.35))
                until = min(high, origin+event["end"], at+min(8., limit*.65))
                if until <= first:
                    continue
                # Associate only a change after the event. An expression from
                # before the cut is not evidence of a response to this shot.
                face = max(((t,e) for t,e in expressions if at <= t < min(until,at+4.5)),
                           key=lambda pair: pair[1]["strength"], default=None)
                spoken = speech_inside_segment(speaker, first, until)
                if voice is not None:
                    if not spoken or sum(b-a for a,b in spoken) < .4:
                        continue
                    if not paused and speech_inside_segment(speaker, at-1.6, at-.4):
                        continue
                elif not paused and not face:
                    continue
                after = words[bisect_left(words, (first,)):bisect_left(words, (until,))]
                audio = peaks[bisect_left(peaks, (first,)):bisect_left(peaks, (until,))]
                laugh = next(((a, b) for a,b,kind,_ in audio if kind == "Laughter?"), None)
                steps = [] if event["kind"] == "Webcam reaction" else [(at, event["kind"])]
                if spoken:
                    start, finish = spoken[0]
                    steps.append((start,"Selected voice"))
                elif paused and after and sum(min(b, until)-a for a,b in after) >= .42 and (len(after) >= 2 or audio):
                    start, finish = after[0][0], after[min(1, len(after)-1)][1]
                    steps.append((start,"Speech"))
                elif laugh and paused:
                    start, finish = laugh
                elif face:
                    start, finish = face[0], face[0]+1.
                else:
                    continue
                if face:
                    steps.append((face[0],face[1]["label"]))
                    finish = max(finish, face[0]+.8)
                if laugh and paused:
                    steps.append((laugh[0], "Possible laugh"))
                    finish = max(finish, laugh[1])
                setup = max(low, at-min(lead, 2.5, limit*.3))
                # Prefer the last cut that actually led into a pause. Leave room
                # for the response, even when the previous shot lasted a long time.
                prior = bisect_left(changes, at-.4)-1
                if paused and prior >= 0 and max(low, at-min(lead,limit*.36,10)) <= changes[prior]:
                    setup = min(setup,changes[prior])
                    steps.append((changes[prior],"Scene change"))
                finish = min(until, max(finish, start+1.5, at+.5), at+limit*.68)
                if finish <= start or any(t >= finish for t,_ in steps):
                    continue
                strength = max((score for _,_,_,score in audio), default=0.)
                score = .8 + .25*paused + .3*strength + .22*bool(laugh) + .1*bool(spoken)
                score += .15*min(1., len(after)/12) + .12*max(0,len(steps)-2)
                if face:
                    score += .3+.35*face[1]["strength"]
                if image_query:
                    score += 20*(scores[event["image"]]-.25)
                seeds.append((score, setup, finish, event["kind"], event["scene"], at,
                              origin+event["end"],steps))
            if seeds:
                yield low, high, seeds


def _window(units, starts, ends, seed, bounds, limit, lead):
    """Select a complete setup and ending around the event, inside one recorded span."""
    score, a, b, kind = seed[:4]
    low, high = bounds
    visual = kind in ("Player pause", "Scene change", "Webcam reaction")
    reaction = visual or kind in ("Laughter?", "Shout?", "Replay", "Smile", "Surprised look", "Expression change")
    search = kind in ("Phrase", "Topic")
    if visual:
        # The seed already includes a little picture before the response.
        lead = max(0., lead-(seed[5]-a))
    left = bisect_right(ends, a)
    right = bisect_left(starts, b)-1
    # Whisper often omits the actual laugh. Include the last line before it.
    if left > right:
        if left and a-ends[left-1] <= BREAK and b-starts[left-1] <= limit:
            left -= 1
        elif left < len(units) and starts[left]-b <= 1.5 and ends[left]-a <= limit:
            right = left
        else:
            # Pure action: keep the requested lead but stay out of neighbouring speech.
            low = max(low, ends[left-1] if left else low)
            high = min(high, starts[left] if left < len(units) else high)
            start = max(low, b-limit, min(a-lead, high-limit))
            return start, min(high, start+limit), (), score
    if max(b, ends[right])-min(a, starts[left]) > limit:
        return None

    # Reserve room for the answer before spending the budget on earlier context.
    while units[right].question and not visual and not (kind == "Video reply" and b > ends[right]):
        if (right+1 == len(units) or starts[right+1]-ends[right] > BREAK or
                ends[right+1]-min(a, starts[left]) > limit):
            if search:
                break
            return None
        right += 1
    if not units[left].opening:
        while left > 0 and starts[left]-ends[left-1] <= BREAK:
            prev = units[left-1]
            if starts[left]-prev.end > 1.55 and not (prev.question or units[left].dependent or units[left].turn):
                break
            if max(b, ends[right])-prev.start > limit:
                break
            if a-prev.start > lead and not (prev.question or units[left].dependent or units[left].turn):
                break
            left -= 1
            if prev.opening or a-prev.start >= lead:
                break

    start = min(a, starts[left])
    # Finish the exchange. A new question or a new story usually belongs to
    # the next clip. A dependent reply or punchline belongs to this one.
    while right+1 < len(units):
        current, nxt = units[right], units[right+1]
        finish_question = visual and current.question and nxt.start < seed[6]
        if nxt.end-start > limit or nxt.start-current.end > BREAK or (nxt.opening and not finish_question):
            break
        if kind == "Player pause" and current.complete and nxt.start >= seed[6]-.15:
            break
        if current.complete and not (nxt.turn or nxt.dependent or finish_question):
            if current.turn or nxt.start-current.end > 1.55:
                break
            if current.end >= b + min(6., limit*.25) and current.end-start >= limit*.55:
                break
        right += 1
    if visual and not units[right].complete:
        # When possible end on the last complete reply before the time limit.
        for i in range(right-1, left-1, -1):
            if units[i].end < b:
                break
            if units[i].complete and not units[i].question:
                right = i
                break
    last = units[right]
    if last.question and not (search or visual) and not (kind == "Video reply" and b > last.end):
        return None
    selected = units[left:right+1]
    end = max(b, last.end)
    # Pad only into actual gaps, not over the beginning of the next word.
    before = min(.18, max(0., start-max(low, ends[left-1] if left else low))*.5)
    after = min(.38, max(0., min(high, starts[right+1] if right+1 < len(units) else high)-end)*.5)
    room = max(0., limit-(end-start))
    after = min(after, room)
    before = min(before, room-after)
    size = sum(len(u.terms) for u in selected)
    if not (search or reaction or kind == "Video reply") and (size < 6 or end-start < min(3., limit*.5)):
        return None
    score += .22 * selected[0].opening + .23 * any(u.turn for u in selected)
    score += .14 * last.complete + .12 * (reaction and bool(selected))
    score -= .22 * (selected[0].dependent and not selected[0].opening)
    score -= .18 * (not last.complete)
    score += .22 * min(1., size/22)
    score -= .32 * (end-start < min(6., limit*.55))
    return start-before, end+after, selected, score


def select_context_clips(ranked, report, duration, settings, coverage, voice_report=None, visual=()):
    """Rank complete windows, discard overlaps and repeated dialogue, then restore edit order."""
    mode, limit, lead, count = (settings[k] for k in ("context", "seconds", "lead", "count"))
    if mode not in (1, 2, 3, 4, 5) or not 5 <= limit <= 180 or not 0 <= lead < limit or not 1 <= count <= 30:
        raise ValueError("Invalid context settings")
    query = settings.get("query", "").strip()
    image_query = ""
    if mode == 5 and settings.get("exact") == 2:
        image_query, query = query, ""
    exact = bool(settings.get("exact"))
    coverage = list(coverage)
    boundaries = [end for _, end in coverage]
    if mode == 5:
        boundaries.extend(edge for r in visual for edge in (r["origin"], r["origin"]+r["duration"]))
    speech = list(lines(report, duration, limit, sorted(boundaries)))
    hits = _search(speech, query, exact) if query else {}
    if query and not hits:
        return []
    relevant = {speech[first]: (speech[last], value) for (first, last), value in hits.items()}
    offsets = [u.start for u in speech]
    if mode == 2 and visual:
        ranked = list(ranked)
        for record in visual:
            for face in record.get("expressions", []):
                t = record["origin"] + face["at"]
                end = min(t+1.6, record["origin"]+record["duration"])
                ranked.append((.85+face["strength"]*.6,t,end,face["label"],""))
    events = list(_events(ranked, limit)) if mode in (1, 2) else []
    if mode == 4:
        events = list(_replies(voice_report, limit))
    positions = [e[1] for e in events]
    candidates = []
    spans = ((a, b, events[bisect_left(positions, a):bisect_left(positions, b)]) for a, b in coverage)
    if mode == 5:
        spans = _visual_spans(visual, coverage, report, ranked, voice_report, limit, lead, image_query)
    for low, high, seeds in spans:
        units = [u for u in speech[bisect_left(offsets, low):bisect_left(offsets, high)] if u.end <= high]
        starts, ends = [u.start for u in units], [u.end for u in units]
        if mode in (1, 3):
            if query:
                seeds.extend((1., u.start, relevant[u][0].end, "Phrase" if exact else "Topic")
                             for u in units if u in relevant)
            else:
                seeds.extend(_speech_seeds(units))
        for seed in seeds:
            if seed[2] > high:
                continue
            window = _window(units, starts, ends, seed, (low, high), limit, lead)
            if not window:
                continue
            a, b, selected, score = window
            terms = [t for u in selected for t in u.terms]
            if query:
                similarity = max((relevant[u][1] for u in selected if u in relevant and
                                  relevant[u][0].end <= b), default=0)
                if not similarity:
                    continue
                score += 5 * similarity
            if (not query and b-a < min(2, duration)) or (len(terms) >= 10 and len(set(terms)) < len(terms)*.27):
                continue
            # Repeated ASR text and repeated playbacks should not fill the selection.
            grams = set(zip(terms, terms[1:], terms[2:]))
            excerpt = " ".join(u.text for u in selected)
            reason = seed[3]
            if mode == 5:
                steps = [(t, kind) for t, kind in seed[7] if a <= t < b]
                if not a <= seed[5] < b:
                    continue
                excerpt = f"{seed[5]:.3f} · {seed[4]} · {sequence_text(steps)}" + (" · " + excerpt if excerpt else "")
            if reason == "Conversation" and not selected[-1].complete and len(selected) == 1:
                continue
            candidates.append((score, a, b, reason, excerpt, grams))

    chosen, seen = [], []
    for score, a, b, reason, excerpt, grams in sorted(candidates, key=lambda c: -c[0]):
        if any(start < b and end > a for start, end, *_ in chosen):
            continue
        if len(grams) >= 4 and any(len(grams & old) >= .7*min(len(grams), len(old)) for old in seen):
            continue
        if len(grams) >= 4:
            seen.append(grams)
        chosen.append((a, b, "Highlight", score, reason + (" · " + excerpt if excerpt else "")))
        if len(chosen) == count:
            break
    return sorted(chosen)
