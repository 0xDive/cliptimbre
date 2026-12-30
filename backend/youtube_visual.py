"""Local video-player cues, scene classification and time-aligned reaction candidates."""
from __future__ import annotations

import base64
from pathlib import Path
import subprocess
import tempfile

import numpy as np

from process_utils import NO_WINDOW
import scan_cache

MODEL = "Xenova/clip-vit-base-patch32"
REVISION = "6b7c523703ae26e39be4b03774966f8571c7f523"
FPS = 2
WIDTH, HEIGHT = 640, 360

# Fixed prompts are encoded locally. The video cache stores descriptors, not pictures.
SCENES = {
    "Desktop": "a screenshot of a computer desktop with icons and a taskbar",
    "Browser": "a web browser showing a webpage, tabs and text",
    "Browsing": "the YouTube homepage with a grid of recommended video thumbnails",
    "Menu": "a screenshot of a video game menu or an inventory",
    "Game": "a screenshot of video gameplay with a HUD and a health bar",
    "Chat": "a screenshot of a messaging app, many lines of chat text",
    "Presenter": "a video of a person speaking to camera in a studio",
    "Conversation": "several people in a conversation or an interview",
    "Face close-up": "a close-up of a person's face in a video",
    "Food": "a video of cooking or eating food, drinks and sweets",
    "Object close-up": "a close-up of hands holding or opening a product or a toy",
    "Demonstration": "a top down video of objects being demonstrated on a table",
    "Animals": "a video of a pet or a wild animal",
    "Outdoors": "a video of an outdoor landscape or a street scene",
    "Sports": "a video of sports, stunts or physical action",
    "Performance": "people performing on stage at a concert or a show",
    "Animation": "a scene from an animated cartoon",
    "Film": "a cinematic scene from a movie or a TV show",
    "Text on screen": "a slide with text, a diagram or a title card",
}
INTERFACE = {"Desktop", "Browser", "Browsing", "Menu", "Chat"}


def _unit(vectors):
    return vectors / np.maximum(1e-8, np.linalg.norm(vectors, axis=1, keepdims=True))


class SceneModel:
    def __init__(self):
        import onnxruntime as rt
        from tokenizers import Tokenizer
        from semantic_search import model_file

        def session(name):
            path = model_file("onnx/" + name + "_model_quantized.onnx", MODEL, REVISION)
            options = rt.SessionOptions()
            options.intra_op_num_threads = 3
            return rt.InferenceSession(path, options, providers=["CPUExecutionProvider"])

        tokenizer = Tokenizer.from_file(model_file("tokenizer.json", MODEL, REVISION))
        tokenizer.enable_padding(pad_id=49407, pad_token="<|endoftext|>")
        ids = np.asarray([s.ids for s in tokenizer.encode_batch(list(SCENES.values()))], dtype=np.int64)
        self.prompts = _unit(session("text").run(None, {"input_ids": ids})[0])
        self.vision = session("vision")
        self.labels = list(SCENES)

    def describe(self, frames):
        pixels = np.asarray(frames, dtype=np.float32) / 255
        pixels -= np.array([.48145466, .4578275, .40821073], np.float32)
        pixels /= np.array([.26862954, .26130258, .27577711], np.float32)
        embeddings = _unit(self.vision.run(None, {"pixel_values": pixels.transpose(0, 3, 1, 2)})[0])
        for vector, similarity in zip(embeddings, embeddings @ self.prompts.T):
            index = int(similarity.argmax())
            yield self.labels[index], vector


# Central crop suppresses chat, avatars and most of the player chrome.
_AXIS = ((np.arange(224)+.5)*HEIGHT/224).astype(int)


def thumbnail(frame):
    return frame[_AXIS[:, None], _AXIS + (WIDTH-HEIGHT)//2]


def _icons(frame):
    white = frame[-45:, -115:].min(axis=2).astype(np.int16)
    # The full-screen player's settings, captions, controls and action buttons
    # scale with the browser zoom. Test icon spacing, not just white pixels.
    for scale in (1., 1.25, .83, .67):
        xs = (115 - np.array([77, 61, 45, 29, 13])*scale).astype(int)
        delta = round(7*scale)
        matches = 0
        for line in (10, 34):
            y = 45-round(line*scale)
            stripe = white[max(0, y-4):y+4].max(axis=0)
            peaks = np.maximum.reduce([stripe[xs+i] for i in (-2, -1, 0, 1, 2)])
            background = (stripe[xs-delta]+stripe[xs+delta])*.5
            matches += int(((peaks >= 145) & (peaks-background >= 43)).sum())
        if matches >= 7:
            return True

    return False


def _embedded_row(frame):
    """Require both the YouTube masthead and a horizontal player control group."""
    header = frame[16:80, 8:85].astype(np.int16)
    r,g,b = header.transpose(2,0,1)
    red = (r > 155) & (r-g > 95) & (r-b > 80)
    if red.sum() < 18:
        return 0
    # In a theater view the bottom of the player moves with its aspect ratio.
    # Scan possible heights for the aligned captions/settings/fullscreen icons.
    white = frame[170:330,-120:].min(axis=2)
    for scale in (1., .83, 1.25, .67):
        xs = (120-np.array([82,66,50,34,18])*scale).astype(int)
        delta = round(7*scale)
        peaks = np.maximum.reduce([white[:,xs+i] for i in range(-2,3)])
        dark = np.maximum(white[:,xs-delta],white[:,xs+delta])
        hit = (peaks>145) & (dark<118)
        rows = np.flatnonzero(np.logical_or.reduce([hit[i:i+156] for i in range(5)]).sum(axis=1) == 5)
        if rows.size:
            return 172 + int(rows[len(rows)//2])
    return 0


def _embedded(frame):
    return bool(_embedded_row(frame))


def seek_position(frame):
    """Progress fraction for a horizontal red player bar, or zero when hidden."""
    strip = frame[-38:-7].astype(np.int16)
    r, g, b = strip.transpose(2, 0, 1)
    red = (r > 140) & (r-g > 88) & (r-b > 58)
    thin = red[3:-3] & ~red[:-6] & ~red[6:]
    runs = thin[:, :-2] & thin[:, 1:-1] & thin[:, 2:]
    counts = runs.sum(axis=1)
    if counts.max() < 12:
        return 0.
    xs = np.flatnonzero(runs[counts.argmax()])
    if xs[0] > 175 or len(xs) < .77*(xs[-1]-xs[0]):
        return 0.
    return round((int(xs[-1])+3)/WIDTH, 4)


def player_visible(frame):
    return _icons(frame) or seek_position(frame) >= .1


def _crop(rect):
    x, y, w, h = rect
    return f"crop=iw*{w}/100:ih*{h}/100:iw*{x}/100:ih*{y}/100"


def _frames(ffmpeg, clip, crop, webcam=None):
    from webcam import TILE
    sampling = f"setpts=PTS-STARTPTS,fps={FPS}"
    width, height = WIDTH, HEIGHT
    if crop:
        player = f"{_crop(crop)},scale={WIDTH}:{HEIGHT}:flags=bilinear,format=rgb24"
    if webcam:
        camera = (f"{_crop(webcam)},scale=256:256:force_original_aspect_ratio=decrease,"
                  f"format=rgb24,pad={WIDTH if crop else TILE}:{TILE}:({TILE}-iw)/2:(oh-ih)/2")
    if webcam and crop:
        # Split before cropping so a webcam outside the player is still visible.
        graph = (f"[0:v:0]{sampling},split=2[p][w];[p]{player}[v];"
                 f"[w]{camera}[c];[v][c]vstack[out]")
        filters = ["-filter_complex_threads", "1", "-filter_complex", graph, "-map", "[out]"]
        height += TILE
    else:
        if webcam:
            width = height = TILE
        filters = ["-map", "0:v:0", "-filter_threads", "1", "-vf", sampling+","+(camera if webcam else player)]
    args = [ffmpeg, "-nostdin", "-v", "error", "-ss", str(clip["source_offset"]),
            "-t", str(clip["duration"]), "-threads", "3", "-i", clip["path"],
            *filters, "-threads", "1", "-f", "rawvideo", "-"]
    size = width*height*3
    with tempfile.TemporaryFile() as log, subprocess.Popen(
            args, stdout=subprocess.PIPE, stderr=log, creationflags=NO_WINDOW) as proc:
        try:
            while raw := proc.stdout.read(size):
                if len(raw) != size:
                    raise RuntimeError("Incomplete video frame")
                yield np.frombuffer(raw, np.uint8).reshape(height, width, 3)
            if proc.wait():
                log.seek(0)
                raise RuntimeError(log.read(1600).decode(errors="replace"))
        finally:
            if proc.poll() is None:
                proc.kill()


def motion_grid(frame):
    # Sample the central picture independently of the webcam and scrolling chat.
    rgb = frame[54:306:3, 152:488:3].astype(np.int16)
    return (rgb[:, :, 0] + rgb[:, :, 1]*2 + rgb[:, :, 2]) // 4


def motion(previous, grid):
    diff = np.abs(previous-grid).reshape(6, 14, 8, 14).mean(axis=(1, 3))
    return float(np.partition(diff.ravel(), 37)[37])


def _mask(crop, corners, exclusions):
    """Match the existing source-space masks. Player chrome is read before masking."""
    x, y, w, h = crop
    mask = np.zeros((HEIGHT, WIDTH), dtype=bool)
    if corners:
        for i in (0, HEIGHT-96):
            for j in (0, WIDTH-160):
                mask[i:i+96, j:j+160] = True
    for a, b, width, height in exclusions:
        left, top = max(0, (a-x)*WIDTH//w), max(0, (b-y)*HEIGHT//h)
        right, bottom = min(WIDTH, -((x-a-width)*WIDTH//w)), min(HEIGHT, -((y-b-height)*HEIGHT//h))
        if left < right and top < bottom:
            mask[top:bottom, left:right] = True
    if mask[54:306, 152:488].all():
        raise ValueError("The scan area is covered by exclusions. Remove or resize a zone.")
    return mask if mask.any() else None


def _events(movement, player, labels, cuts, duration):
    """Require a player gesture near a real change, never just a still image."""
    movement = np.asarray(movement)
    player = np.asarray(player, dtype=bool)
    # A single player-shaped flash from a game or an edit is insufficient.
    confirmed = np.flatnonzero(player[:-1] & player[1:])
    if not len(confirmed):
        return

    def nearby(i, radius):
        pos = np.searchsorted(confirmed, i-radius)
        return pos < len(confirmed) and confirmed[pos] <= i+radius

    still = movement < 1.25
    edges = np.flatnonzero(np.diff(still, prepend=False, append=False))
    for first, last in edges.reshape(-1, 2):
        if last-first < 3 or not (nearby(first, 5) or nearby(last, 4)):
            continue
        if np.count_nonzero(movement[max(0, first-10):first] > 2.2) < 2:
            continue
        # Prefer a settled frame after the animated pause glyph disappears.
        index = next((idx for idx in range(min(first+4, last-1), first-1, -1) if idx in labels), first)
        label = labels.get(index)
        if not label or label in INTERFACE:
            continue
        when = max(0., (first-.5)/FPS)
        yield index, dict(at=when, end=min(duration, last/FPS), scene=label, kind="Player pause")

    # While the video is playing we only trust a scene transition if it is
    # close to a player sighting. Pairing it with the chosen voice is mandatory.
    for i in cuts:
        if not nearby(i, 36) or still[i+1:i+5].sum() >= 3:
            continue
        label = labels.get(i)
        if label and label not in INTERFACE:
            yield i, dict(at=i/FPS, end=min(duration, i/FPS+5), scene=label, kind="Scene change")


def inspect(ffmpeg, clip, crop, corners, exclusions, get_model, progress, webcam=None, get_camera=None):
    """Stream a single edit. Cache only source-relative events, never decoded pictures."""
    source = Path(clip["path"]).resolve()
    stat = source.stat()
    duration = float(clip["duration"])
    key = ["youtube", 8, REVISION, str(source), stat.st_size, stat.st_mtime_ns, clip["source_offset"],
           duration, crop, corners, exclusions, webcam]
    cache = scan_cache.record("video", key)
    cached = scan_cache.read(cache)
    if isinstance(cached.get("youtube"), list) and "sessions" in cached:
        return cached
    mask = _mask(crop, corners, exclusions) if crop else None
    previous = last_feature = None
    motion_scores, controls, cuts, batch, labels = [], [], [], [], {}
    features = {}
    last_sample = -4

    def classify():
        nonlocal last_feature
        if not batch:
            return
        model = get_model()
        for (index, _), (label, feature) in zip(batch, model.describe([f for _, f in batch])):
            labels[index] = label
            features[index] = feature.astype("<f2").tobytes()
            if last_feature is not None and motion_scores[index] >= 18 and last_feature @ feature < .83:
                cuts.append(index)
            last_feature = feature
        batch.clear()

    from webcam import changes, TILE
    from watch_sessions import title_mask, tab_mask
    faces, samples, icons, positions, titles = [], [], [], [], {}
    embedded, player_rows = [], {}
    for i, raw in enumerate(_frames(ffmpeg, clip, crop, webcam)):
        frame = raw[:HEIGHT]
        if webcam:
            faces.append(raw[-TILE:, :TILE].copy())
            if len(faces) == 4:
                samples.extend(get_camera().predict(faces))
                faces.clear()
        if not crop:
            if i % 60 == 0:
                progress(i/FPS)
            continue
        fullscreen = _icons(frame)
        row = 0 if fullscreen else _embedded_row(frame)
        embedded.append(bool(row))
        icons.append(fullscreen or embedded[-1])
        if fullscreen:
            titles[i] = title_mask(frame)
        elif embedded[-1]:
            player_rows[i] = row
            titles[i] = tab_mask(frame)
        positions.append(seek_position(frame))
        controls.append(icons[-1] or positions[-1] >= .1)
        if mask is not None:
            frame = frame.copy()
            frame[mask] = 0
        grid = motion_grid(frame)
        diff = motion(previous, grid) if previous is not None else 0.
        previous = grid
        entering_hold = i and diff < 1.25 <= motion_scores[-1]
        motion_scores.append(diff)
        if entering_hold or i-last_sample >= 4 or (diff >= 18 and i-last_sample >= 2):
            last_sample = i
            batch.append((i, thumbnail(frame)))
            if len(batch) == 8:
                classify()
        if i % 60 == 0:
            progress(i/FPS)
    classify()
    if not controls and not samples and not faces and duration >= 1:
        raise RuntimeError("No video frames decoded")
    events = []
    for index, event in _events(motion_scores, controls, labels, cuts, duration):
        event["image"] = base64.b64encode(features[index]).decode("ascii")
        events.append(event)
    if faces:
        samples.extend(get_camera().predict(faces))
    from watch_sessions import detect_sessions
    sessions = detect_sessions(motion_scores, icons, positions, labels, duration, FPS, titles, embedded)
    if sessions:
        from youtube_titles import title_frames
        for watch in sessions:
            watch["title_frames"] = title_frames(watch, titles, player_rows, FPS)
    expressions = list(changes(samples, FPS))
    # A silent smile during uninterrupted playback can be a reaction too.
    # Require confirmed playback and keep the last sampled picture before it.
    if sessions and expressions:
        from bisect import bisect_right
        frames = sorted(labels)
        for expression in expressions:
            at = expression["at"]
            if not any(w["start"] <= at < w["end"] for w in sessions):
                continue
            if any(0 <= at-e["at"] < 4.5 and at < e["end"] for e in events):
                continue
            idx = frames[bisect_right(frames,at*FPS)-1]
            if labels[idx] not in INTERFACE:
                events.append(dict(at=at,end=min(at+4,duration),kind="Webcam reaction",
                                   scene=labels[idx],image=base64.b64encode(features[idx]).decode("ascii")))
    events.sort(key=lambda e: e["at"])
    result = dict(youtube=events, sessions=sessions, expressions=expressions,
                  face_frames=sum(x is not None for x in samples))
    if source.stat().st_mtime_ns == stat.st_mtime_ns:
        scan_cache.save(cache, result)
    return result


def scan(ffmpeg, clips, crop, corners, exclusions, progress_file, webcam=None):
    total = sum(float(c["duration"]) for c in clips)
    completed = 0.
    model = None

    camera = None

    def get_camera():
        nonlocal camera
        if camera is None:
            from webcam import Webcam
            camera = Webcam()
        return camera

    def get_model():
        nonlocal model
        if model is None:
            model = SceneModel()
        return model

    def progress(relative):
        scan_cache.save(progress_file, {"duration_seconds": total, "progress_seconds": completed+relative})

    for clip in clips:
        data = inspect(ffmpeg, clip, crop, corners, exclusions, get_model, progress, webcam, get_camera)
        completed += clip["duration"]
        progress(0)
        yield dict(origin=clip["timeline_start"], duration=clip["duration"], source=clip["path"],
                   offset=clip["source_offset"], crop=crop, **data)


def match_scenes(records, query, with_speaker):
    """Match the visible content at the reaction, independently of the transcript."""
    from semantic_search import image_query

    images = {e["image"] for r in records for e in r["youtube"]
              if with_speaker or r.get("expressions") or e["kind"] == "Player pause"}
    if not images:
        return {}
    target = image_query(query)
    scores = {image: float(np.frombuffer(base64.b64decode(image), dtype="<f2") @ target) for image in images}
    floor = max(.26, max(scores.values())-.025)
    return {image: s for image,s in scores.items() if s >= floor}
