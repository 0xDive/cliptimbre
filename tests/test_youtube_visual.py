import base64
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
from clip_context import select_context_clips
from scan_queue import run

HAS_MEDIA = importlib.util.find_spec("numpy") and importlib.util.find_spec("imageio_ffmpeg")
if HAS_MEDIA:
    import numpy as np
    import youtube_visual as visual


def record(origin=30, kind="Player pause", at=8, end=15, **fields):
    event = dict(at=at, end=end, scene="Food", kind=kind, **fields)
    return dict(origin=origin, duration=20, youtube=[event])


class ReactionTests(unittest.TestCase):
    def setUp(self):
        self.words = [(28, 29, "Чужой клип."), (32, 35, "Что у нас в коробке?"),
                      (35.2, 37.9, "Посмотрим, что внутри."),
                      (38.5, 39.5, "Ничего"), (39.5, 41, "себе!"), (41.1, 44, "Вот это сюрприз."),
                      (51, 53, "Другой клип.")]
        self.visual = [record()]

    def clips(self, voice=None, ranked=(), coverage=((0., 80.),), **options):
        settings = dict(mode="clips", context=5, lead=10, seconds=20, count=3)
        settings.update(options)
        return select_context_clips(ranked, {"words": self.words}, 80., settings,
                                    coverage, voice, self.visual)

    def test_video_origin_and_complete_reaction(self):
        [row] = self.clips()
        self.assertTrue(30 <= row[0] <= 35 and 44 <= row[1] <= 50)
        self.assertTrue(row[4].startswith("Player pause · 38.000 · Food · "))
        self.assertIn("Посмотрим", row[4])
        self.assertIn("Ничего себе!", row[4])
        self.assertNotIn("клип", row[4])
        self.assertFalse(self.clips(coverage=[(0, 37), (38.2, 80)]))
        self.assertTrue(self.clips(exact=1, query="ничего себе"))
        self.assertFalse(self.clips(exact=1, query="снег"))

    def test_requires_hold_and_response_even_with_audio_peaks(self):
        self.words = self.words[:3]
        self.assertFalse(self.clips())
        self.assertFalse(self.clips(ranked=[(1,39,40,"Shout?", "")]))
        laugh = [(1.,39,40,"Laughter?", "")]
        self.assertEqual(len(self.clips(ranked=laugh)), 1)
        self.visual = []
        self.assertFalse(self.clips(ranked=laugh))

    def test_speaker_filter_never_falls_back_to_unidentified_speech(self):
        self.assertFalse(self.clips(dict(speech_matches=[])))
        self.assertFalse(self.clips(dict(speech_matches=[dict(start=32, end=37)])))
        voice = dict(speech_matches=[dict(start=38.4, end=41)])
        self.assertEqual(len(self.clips(voice)), 1)
        self.visual = [record(kind="Scene change")]
        self.assertFalse(self.clips())
        [row] = self.clips(voice)
        self.assertIn("Scene change", row[4])
        self.assertFalse(self.clips(dict(speech_matches=[dict(start=32, end=42)])))

    def test_query_on_screen_uses_images_instead_of_spoken_words(self):
        if not HAS_MEDIA:
            self.skipTest("media dependencies missing")
        image = base64.b64encode(np.array([1., 0.], dtype="<f2").tobytes()).decode("ascii")
        self.visual = [record(image=image)]
        with patch("semantic_search.image_query", return_value=np.array([1., 0.])) as encode:
            self.assertEqual(len(self.clips(exact=2, query="шоколадное яйцо")), 1)
            encode.assert_called_once_with("шоколадное яйцо")
            encode.return_value = np.array([0., 1.])
            self.assertFalse(self.clips(exact=2, query="ничего себе"))


@unittest.skipUnless(HAS_MEDIA, "needs NumPy and imageio-ffmpeg")
class VisualAnalysisTests(unittest.TestCase):
    def test_player_glyphs_seek_bar_and_moving_chat(self):
        frame = np.zeros((360, 640, 3), dtype=np.uint8)
        self.assertFalse(visual.player_visible(frame))
        baseline = visual.motion_grid(frame)
        frame[100:300, :120] = 255
        frame[338:340, 5:310] = [230, 15, 50]
        self.assertTrue(visual.player_visible(frame))
        self.assertEqual(visual.motion(baseline, visual.motion_grid(frame)), 0)
        frame[325:355] = 0
        for y in [326, 350]:
            for x in [563,579,595,611,627]:
                frame[y:y+2,x-1:x+2] = 255
        self.assertTrue(visual.player_visible(frame))
        frame[326:334] = 0
        self.assertFalse(visual.player_visible(frame))

    def test_hold_needs_motion_player_and_non_desktop_scene(self):
        motion = [0,5,7,5,9,0,0,0,0,0,4,5]
        player = [False]*5+[True]*3+[False]*4
        def detect(movement=motion, ui=player, label="Presenter"):
            return [e for _,e in visual._events(movement, ui, {5:label}, [], 6)]
        [event] = detect()
        self.assertEqual((event["at"],event["end"]), (2.25,5.))
        self.assertFalse(detect([0]*12))
        self.assertFalse(detect(ui=[False]*12))
        self.assertFalse(detect(ui=[True]+[False]*11))
        for label in visual.INTERFACE:
            self.assertFalse(detect(label=label))
        self.assertFalse(detect([0,5,7,5,9,0,0,9,1,7,4,5]))

    def test_mask_and_original_coordinates(self):
        mask = visual._mask((25, 0, 50, 100), False, [(20, 0, 15, 50)])
        self.assertTrue(mask[:180, :128].all())
        self.assertFalse(mask[:, 128:].any())
        with self.assertRaises(ValueError):
            visual._mask((25, 0, 50, 100), False, [(0, 0, 100, 100)])

    def test_queue_consumes_visual_output_and_never_uses_an_old_voice_report(self):
        import wave
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            settings = dict(mode="reel", context=5, count=2, seconds=15, lead=4)
            words = [[3, 5, "Открываем коробку."], [8.4, 9.5, "Вот это"], [9.5, 11., "сюрприз!"]]
            (folder/"clip.json").write_text(json.dumps(dict(words=words,duration_seconds=20)))
            (folder/"samples.json").write_text(json.dumps([record(0)]))
            with wave.open(str(folder/"audio.wav"), "wb") as wav:
                wav.setparams((1,2,16000,0,"NONE",""))
                wav.writeframes(bytes(20*32000))
            plan = [["moments", "--highlights", "--duration", "20", "--clip-transcript", str(folder/"clip.json"),
                     "--samples-in", str(folder/"samples.json"), "--audio", str(folder/"audio.wav"),
                     "--auto-edit", json.dumps(settings), "--output", str(folder/"rows.tsv")]]
            (folder/"plan.json").write_text(json.dumps(plan))
            (folder/"result.json").write_text("stale")
            self.assertEqual(run(folder), 0)
            self.assertIn("Player pause · 8.000 · Food", (folder/"rows.tsv").read_text(encoding="utf-8"))
