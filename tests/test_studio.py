import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
from moments import as_tsv, highlights, reactions, repeats, search
from preview import ranges, render
from scan_queue import run
from video_pauses import parse_crop, picture_filters, scan_clip


class StudioTests(unittest.TestCase):
    def test_phrase_spans_segments_uses_words_and_skips_long_gaps(self):
        report = {"words": [[.2, .5, "ВСЁ,"], [.6, 1, "хорошо!"], [2, 3, "все"], [7, 8, "хорошо"]]}
        [hit] = search(report, "все хорошо")
        self.assertEqual(hit[:2], (.2, 1))
        self.assertEqual(len(next(as_tsv([hit])).split("\t")), 5)
        self.assertFalse(list(search(report, "хорош")))
        legacy = {"segments": [{"start": 2, "end": 4, "text": "Очень смешно"}]}
        self.assertEqual(next(search(legacy, "очень"))[:2], (2, 4))

    def test_masks_are_in_source_coordinates(self):
        filters = picture_filters((20, 10, 80, 90), False, [(0, 0, 40, 30), (0, 50, 5, 5)])
        self.assertEqual(filters[1:], ["drawbox=x=0:y=0:w=40:h=20:color=black:t=fill"])
        with self.assertRaises(ValueError):
            picture_filters((0, 0, 50, 50), False, [(0, 0, 25, 50), (25, 0, 50, 50)])
        self.assertEqual(parse_crop("98,98,2,2", 2), (98, 98, 2, 2))

    def test_personalized_rank_limits_overlap(self):
        rows = [(6, 8, "Replay", 1, "A"), (7, 9, "Replay", .6, "B"), (25, 27, "Shout?", .9, "C")]
        ranked = list(highlights(rows, 28, [("Shout?", "keep"), ("Replay", "skip")]))
        self.assertEqual(len(ranked), 2)
        self.assertEqual(ranked[0][:3], (18, 28, "Highlight"))
        self.assertEqual(ranked[1][0], 0)

    def test_preview_context_and_long_hold(self):
        self.assertEqual(ranges(1, 4, 10), [(0, 7)])
        self.assertEqual(ranges(20, 120, 122), [(17, 23), (117, 122)])

    def test_cancel_before_first_stage(self):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            (folder / "plan.json").write_text('[["voice"]]')
            (folder / "cancel").touch()
            self.assertEqual(run(folder), 2)
            self.assertFalse((folder / "stage").exists())

    def test_profile_vote_replaces_old_label(self):
        with tempfile.TemporaryDirectory() as work:
            for label in ["wrong", "correct"]:
                subprocess.run([sys.executable, str(ROOT / "backend/profile.py"), "--data-dir", work,
                                "feedback", "--profile=Test", "--event", "run1_25", "--label", label,
                                "--score", ".65"], capture_output=True, check=True)
            data = json.loads((Path(work)/"profiles/Test/profile.json").read_text())
            self.assertEqual([x["label"] for x in data["feedback"]], ["correct"])


@unittest.skipUnless(importlib.util.find_spec("numpy"), "needs the plugin's NumPy runtime")
class SignalTests(unittest.TestCase):
    def test_replays_require_motion_and_do_not_bridge_cuts(self):
        import numpy as np
        frames = np.random.default_rng(42).integers(10, 240, (12, 9, 16), dtype=np.uint8)
        [hit] = repeats([(0, frames), (12, frames + 1)])
        self.assertEqual(hit[:3], (12, 18, "Replay"))
        self.assertFalse(list(repeats([(0, np.zeros((50, 9, 16)))])))
        self.assertFalse(list(repeats([(0, frames), (10, frames[:4]), (12, frames[4:8])])))

    def test_transient_laughter_and_sustained_audio(self):
        import numpy as np
        audio = np.zeros(16000*8, dtype=np.float32)
        audio[200] = 1
        self.assertFalse(list(reactions(audio)))
        audio[:32000] = .015
        for start in range(40000, 64000, 4800):
            audio[start:start+2400] = .55
        self.assertEqual(next(reactions(audio))[2], "Laughter?")
        self.assertFalse(list(reactions(np.full(32000, .8, dtype=np.float32))))

    def test_quiet_background_does_not_turn_each_syllable_into_a_reaction(self):
        import numpy as np
        audio = np.full(16000 * 10, .006, dtype=np.float32)
        audio[96000:] = np.tile(np.repeat([.04, .06, .04, .02], 800), 20)
        self.assertFalse(list(reactions(audio)))
        audio[120000:128000] = np.repeat(np.linspace(.2, .5, 10), 800)
        [peak] = reactions(audio)
        self.assertEqual(peak[:3], (7.5, 8.0, "Shout?"))

    @unittest.skipUnless(importlib.util.find_spec("imageio_ffmpeg"), "needs FFmpeg")
    def test_custom_mask_and_preview(self):
        import imageio_ffmpeg
        exe = imageio_ffmpeg.get_ffmpeg_exe()
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            video = root / "test.mkv"
            source = ("testsrc2=s=320x180:r=30:d=1.5,tpad=stop_mode=clone:stop_duration=2[a];"
                      "testsrc2=s=320x180:r=30:d=1.5[b];[a][b]concat=n=2:v=1:a=0,"
                      "drawbox=x=120:y=70:w=68:h=36:t=fill:color=white:enable='mod(n,2)'")
            subprocess.run([exe, "-nostdin", "-v", "error", "-f", "lavfi", "-i", source,
                            "-c:v", "ffv1", str(video)], check=True)
            clip = dict(path=str(video), duration=5, source_offset=0, timeline_start=0)
            self.assertFalse(scan_clip(exe, clip, (0, 0, 100, 100)))
            self.assertEqual(len(scan_clip(exe, clip, (0, 0, 100, 100), exclusions=[(35, 36, 27, 28)])), 1)
            (root/"video.json").write_text(json.dumps({"clips": [clip]}))
            render(root, 1.5, 3.5, 5, root/"preview.mp4")
            self.assertGreater((root/"preview.mp4").stat().st_size, 2000)
