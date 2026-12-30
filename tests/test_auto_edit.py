import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import wave

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
from scan_queue import run
from pauses import long_pauses, speaker_gaps
from moments import ranked_events

if importlib.util.find_spec("numpy"):
    import numpy as np
    from auto_edit import select_clips, silence_cuts


class PauseSearchTests(unittest.TestCase):
    def test_selected_voice_has_no_upper_limit_and_protects_other_speakers(self):
        matches = [dict(start=a, end=b) for a,b in [(0,2), (1,3), (16,18), (60,63)]]
        pauses = long_pauses(speaker_gaps(matches), 2, .3, speech=[(0,3),(16,18),(22,25),(60,63)])
        self.assertEqual([(r["start"],r["end"],r["action"]) for r in pauses],
                         [(3,16,"auto"), (18,60,"review")])
        self.assertEqual(pauses[1]["reason"], "other_speech")
        self.assertAlmostEqual(pauses[0]["delete_start"], 3.15)
        self.assertAlmostEqual(pauses[0]["delete_end"], 15.85)

    def test_inactive_mix_can_be_marked_but_cannot_be_tightened(self):
        [row] = long_pauses([(0,60)], 2, .3, no_activity=True)
        self.assertEqual((row["action"],row["reason"]), ("review","no_activity"))


@unittest.skipUnless(importlib.util.find_spec("numpy"), "needs NumPy")
class AutoEditTests(unittest.TestCase):
    def setUp(self):
        self.full = dict(mode="full", minimum_ms=1500, leave_ms=300, db=-42)
        self.clips = dict(mode="clips", seconds=10, lead=6, count=2)

    def test_silence_length_level_both_edges_and_transients(self):
        audio = np.full(16000*12, .05, dtype=np.float32)
        audio[:24000] = 0
        audio[32000:48000] = 0  # Below the minimum duration
        audio[64000:96000] = .006
        audio[112000:144000] = 0
        audio[128010] = -.05  # Low RMS but high peak splits the gap
        audio[160000:] = 0
        self.assertEqual([r[:2] for r in silence_cuts(audio, self.full)],
                         [(.15, 1.35), (4.15, 5.85), (10.15, 11.85)])
        self.assertEqual(len(list(silence_cuts(audio, dict(self.full, db=-60)))), 2)
        self.assertFalse(list(silence_cuts(np.zeros_like(audio), self.full)))
        with self.assertRaises(ValueError):
            list(silence_cuts(audio, dict(self.full, leave_ms=1500)))

    def test_still_required_uses_intersection_and_never_treats_no_holds_as_all(self):
        audio = np.zeros(16000*10, dtype=np.float32)
        audio[:16000] = .1
        self.assertFalse(list(silence_cuts(audio, self.full, [])))
        [cut] = silence_cuts(audio, self.full, [(0, 2), (5, 8)])
        self.assertEqual(cut[:2], (5.15, 7.85))

    def test_speech_gaps_with_loud_background_protect_partial_speech_blocks(self):
        audio = np.full(16000*8, .1, dtype=np.float32)
        settings = dict(self.full, speech_gaps=1)
        self.assertFalse(list(silence_cuts(audio, self.full)))
        with patch("pauses.detect_speech", return_value=[(0,32001), (95999,128000)]):
            [cut] = silence_cuts(audio, settings)
            self.assertAlmostEqual(cut[0], 2.17)
            self.assertAlmostEqual(cut[1], 5.83)
        with patch("pauses.detect_speech", return_value=[]):
            self.assertFalse(list(silence_cuts(audio, settings)))

    def test_best_nonoverlapping_clips_in_chronological_order(self):
        audio = np.full(16000*60, .1, dtype=np.float32)
        events = [(1, 2, "Shout?", .75, "early"), (53, 54, "Shout?", .8, "overlap"),
                  (58, 60, "Shout?", 1, "late"), (30, 31, "Shout?", .5, "middle")]
        chosen = select_clips(ranked_events(events, []), audio, 60, self.clips)
        self.assertEqual([(a,b) for a,b,*_ in chosen], [(0,10), (50,60)])
        chosen = select_clips(ranked_events(events, []), audio, 60, dict(self.clips, count=3))
        self.assertEqual(chosen[1][:2], (24,34))
        self.assertFalse(select_clips([], audio, 60, self.clips))

    def test_long_reaction_and_quiet_edges(self):
        audio = np.full(16000*30, .1, dtype=np.float32)
        audio[5*16000+4000:5*16000+8800] = 0
        audio[14*16000+8000:14*16000+12000] = 0
        [row] = select_clips([(1,11,12,"Shout?", "")], audio, 30, self.clips)
        self.assertTrue(5.25 < row[0] < 5.55 and 14.5 < row[1] < 14.75)
        [row] = select_clips([(1,11,19,"Shout?", "")], audio, 30, self.clips)
        self.assertLessEqual(row[0], 11)
        self.assertGreaterEqual(row[1], 19)
        self.assertLessEqual(row[1]-row[0], 10)
        self.assertFalse(select_clips([(1,2,20,"Replay","")], audio, 30, self.clips))

    @unittest.skipUnless(importlib.util.find_spec("imageio_ffmpeg"), "needs FFmpeg")
    def test_silence_markers_use_edited_times_after_trims_and_exclude_timeline_holes(self):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            path = folder / "test.wav"
            samples = np.full(16000*40, 8000, dtype="<i2")
            samples[16000*21:16000*33] = 0
            samples[16000*3:16000*7] = 0
            with wave.open(str(path), "wb") as stream:
                stream.setparams((1, 2, 16000, 0, "NONE", "NONE"))
                stream.writeframes(samples.tobytes())
            # Reordered clips with a 10 s hole, two adjacent cuts and nonzero source trims.
            clips = [dict(path=str(path), timeline_start=a, source_offset=b, duration=d)
                     for a,b,d in [(0,20,7), (7,27,7), (24,2,6)]]
            manifest = folder / "audio.json"
            manifest.write_text(json.dumps(dict(version=1, duration_seconds=30, clips=clips)))
            out = folder / "pauses.json"
            commands = [["speech", "--mode", "silence", "--min-pause", "2", "--target-pause", ".3",
                         "--manifest", str(manifest), "--output", str(folder/"pauses.tsv"),
                         "--output-json", str(out)]]
            (folder/"plan.json").write_text(json.dumps(commands))
            self.assertEqual(run(folder), 0)
            rows = json.loads(out.read_text())["pauses"]
            self.assertEqual([(r["start"],r["end"]) for r in rows], [(1,13),(25,29)])
            mix = np.concatenate((samples[20*16000:34*16000], np.zeros(16000*10), samples[2*16000:8*16000]))
            cuts = list(silence_cuts(mix.astype(np.float32)/32768, self.full, manifest=manifest))
            self.assertEqual([r[:2] for r in cuts], [(1.15,12.85), (25.15,28.85)])

    @unittest.skipUnless(importlib.util.find_spec("imageio_ffmpeg"), "needs FFmpeg")
    def test_scan_queue_decodes_mix_for_full_video_and_short_clips(self):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            path = folder / "test.wav"
            audio = np.full(16000*40, 1000, dtype="<i2")
            audio[16000*3:16000*7] = 0
            for second in (12, 31):
                for i in range(5):
                    a = second*16000+i*4800
                    audio[a:a+2400] = 18000
            with wave.open(str(path), "wb") as stream:
                stream.setparams((1, 2, 16000, 0, "NONE", "NONE"))
                stream.writeframes(audio.tobytes())
            for settings in (self.full, self.clips, dict(self.clips, mode="reel")):
                job = folder / settings["mode"]
                job.mkdir()
                out = job / "moments.tsv"
                stage = ["moments", "--audio", str(path), "--duration", "40", "--output", str(out),
                         "--auto-edit", json.dumps(settings)]
                if settings["mode"] != "full":
                    stage.append("--highlights")
                (job / "plan.json").write_text(json.dumps([stage]))
                self.assertEqual(run(job), 0)
                data = [row.split("\t")[:3] for row in out.read_text(encoding="utf-8").splitlines()]
                if settings["mode"] == "full":
                    self.assertEqual(data, [["3.1500", "6.8500", "Cut"]])
                else:
                    self.assertEqual(data, [["6.0000", "16.0000", "Highlight"],
                                            ["25.0000", "35.0000", "Highlight"]])
