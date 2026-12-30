import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

try:
    import numpy as np
except ImportError:
    raise unittest.SkipTest("The title reader requires NumPy")

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
import youtube_titles as titles
from moments import as_tsv


def watch(start):
    return dict(start=start, end=start+30, title_frames=[[start+3,0], [start+4,0]])


def row(start, detail="Full watch · People"):
    return start, start+30, "Highlight", 1, detail


class TitleTests(unittest.TestCase):
    def setUp(self):
        cache = tempfile.TemporaryDirectory()
        self.addCleanup(cache.cleanup)
        env = patch.dict(os.environ, CLIPTIMBRE_CACHE=cache.name)
        env.start()
        self.addCleanup(env.stop)
        self.record = dict(origin=20, offset=400, source=__file__, crop=[0,0,100,100],
                           sessions=[watch(0),watch(30)])

    def test_samples_require_player_and_stay_inside_watch(self):
        mask = np.ones((14,454), dtype=bool)
        frames = titles.title_frames(dict(start=1,end=4),
                                     {1:mask,2:mask,3:mask,4:None,7:mask,8:mask},
                                     {5:299,6:300},2)
        self.assertEqual(frames, [[1.25,0],[1.75,0],[2.75,299],[3.25,300]])
        self.assertEqual(titles.title_frames(watch(0),{}, {},2), [])
        self.assertEqual(titles.title_frames(watch(0),{0:None,1:None}, {},2),
                         [[.25,0],[.75,0]])

    def test_blank_occluded_and_truncated_headings(self):
        strip = np.zeros((48,1100), dtype=np.uint8)
        self.assertIsNone(titles._line(strip))
        strip[:,300:500] = 235
        self.assertIsNone(titles._line(strip))
        strip[:,20:165] = 250
        self.assertEqual(titles._line(strip).shape, (48,188))
        for bad in ["...", "Часть заголовка…", "4444444", "https://example.com", " "]:
            self.assertFalse(titles._clean(bad))
        self.assertEqual(titles._clean("Кіndеr\t· Тест /Разбор\n"), "Kinder · Тест / Разбор")

    def test_conflicts_and_unreliable_reads_keep_numbered_name(self):
        self.assertEqual(titles._agree([("One",.98)]), "")
        self.assertEqual(titles._agree([("One",.98), ("Two",.99)]), "")
        self.assertEqual(titles._agree([("One",.93), ("Two",.99), ("One",.92)]), "One")
        with patch.object(titles, "Reader") as reader, patch.object(titles, "_heading", return_value=1):
            reader.return_value.read.side_effect = [("First",.96),("First",.68)]
            self.assertEqual(titles.timeline_titles([row(20)],[self.record]), [""])
            reader.side_effect = RuntimeError("offline")
            self.assertEqual(titles.timeline_titles([row(20)],[self.record]), [""])
        with patch.object(titles, "Reader") as reader:
            self.assertEqual(titles.timeline_titles([row(90)],[self.record]), [""])
            reader.assert_not_called()

    def test_selected_watch_and_cache_use_source_trim_not_timeline_clock(self):
        data = np.zeros((160,3840), dtype=np.uint8)
        data[52:93,48:440] = 255
        command = subprocess.CompletedProcess([],0,stdout=data.tobytes())
        with patch.object(titles, "Reader") as reader, patch.object(titles.subprocess, "run", return_value=command) as run, \
                patch.dict(sys.modules, {"imageio_ffmpeg": unittest.mock.Mock()}):
            reader.return_value.read.return_value = ("Ролик · 2", .99)
            self.assertEqual(titles.timeline_titles([row(50)],[self.record]), ["Ролик · 2"])
            self.assertEqual([x.args[0][x.args[0].index("-ss")+1] for x in run.call_args_list], ["433","434"])
            reader.reset_mock()
            self.assertEqual(titles.timeline_titles([row(50)],[self.record]), ["Ролик · 2"])
            reader.assert_not_called()
            self.record["offset"] += 90
            run.side_effect = subprocess.TimeoutExpired("ffmpeg", 12)
            self.assertEqual(titles.timeline_titles([row(50)],[self.record]), [""])

    def test_shorts_use_reaction_trigger_and_tsv_keeps_context(self):
        detail = "Player pause · 50.100 · Food · Smile@51.000 · Это · тест"
        rows = [row(25,detail), row(36,detail)]
        with patch.object(titles, "Reader") as reader, patch.object(titles, "_heading", return_value=1) as read:
            reader.return_value.read.return_value = ("Название · ролика", .95)
            names = titles.timeline_titles(rows,[self.record],shorts=True)
            self.assertEqual(names, ["Название · ролика"]*2)
            self.assertEqual([x.args[1] for x in read.call_args_list], [33,34])
            self.assertEqual(next(as_tsv(rows,names)).split("\t")[4:], [detail,names[0]])
            self.assertEqual(len(next(as_tsv(rows,["",""])).split("\t")),5)


if __name__ == "__main__":
    unittest.main()
