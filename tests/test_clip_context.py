import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
from clip_context import clip_spans, select_context_clips
from preview import ranges
from scan_queue import run


class ContextTests(unittest.TestCase):
    def select(self, words, *, events=(), spans=((0, 100),), voice=None, **options):
        settings = dict(context=1, seconds=30, lead=12, count=6)
        settings.update(options)
        return select_context_clips(events, {"words": words}, 100, settings, spans, voice)

    def test_questions_stories_endings_and_order(self):
        words = [(1, 3, "А знаете, почему мы проиграли матч?"),
                 (3.3, 5, "Я смотрел запись прошлой игры."),
                 (10, 14, "Представьте, мы выехали на рыбалку."),
                 (14.2, 17, "И тут я понял, что забыл лодку!"),
                 (22, 24, "Зачем мы вообще это сделали?")]
        rows = self.select(words, context=3)
        self.assertEqual(len(rows), 2)
        self.assertIn("матч? Я смотрел", rows[0][4])
        self.assertIn("рыбалку. И тут", rows[1][4])
        self.assertLess(rows[0][1], rows[1][0])
        self.assertGreater(rows[1][1], 17)
        self.assertLess(rows[1][1], 22)

    def test_event_and_laugh_keep_setup_and_reply(self):
        words = [(1, 4, "Как ты попал на крышу?"), (6, 9, "Я просто нажал не ту кнопку!")]
        events = [(.8, 4.1, 4.5, "Shout?", ""), (1., 5, 5.5, "Laughter?", "")]
        [row] = self.select(words, events=events, context=2, seconds=10, lead=4)
        self.assertLessEqual(row[0], 1)
        self.assertGreaterEqual(row[1], 9)
        self.assertLessEqual(row[1]-row[0], 10)
        self.assertTrue(row[4].startswith("Laughter?"))
        self.assertEqual(self.select(words, events=events, context=2, query="другая тема", exact=1), [])

    def test_phrase_spans_punctuation_and_handles_single_short_answer(self):
        words = [(1, 2, "Ну, всё!"), (2.1, 3, "Идём домой."), (30, 30.8, "Запуск!")]
        [hit] = self.select(words, query="все, ИДЕМ", exact=1)
        self.assertIn("всё! Идём", hit[4])
        [hit] = self.select(words, query="запуск", exact=1)
        self.assertTrue(hit[0] <= 30 < hit[1])
        for phrase in ("идё", "домой запуск", "всё домой"):
            self.assertFalse(self.select(words, query=phrase, exact=1))

    @patch("semantic_search.similarities", return_value=[.2, .8])
    def test_topic_and_exact_are_different(self, compare):
        words = [(1, 4, "Как прошла встреча?"), (10, 14, "Я купил новый процессор и видеокарту.")]
        [row] = self.select(words, query="комплектующие ПК")
        self.assertIn("процессор", row[4])
        self.assertNotIn("встреча", row[4])
        self.assertFalse(self.select(words, query="комплектующие ПК", exact=1))
        compare.assert_called_once()
        compare.return_value = [.1, .2]
        self.assertFalse(self.select(words, query="беговые лыжи"))

    def test_no_reply_without_two_distinct_voices(self):
        words = [(1, 4, "Как это вообще возможно?"), (5, 9, "Сейчас покажу повтор ещё раз!")]
        voice = {"different_voice": [[1, 4]], "speech_matches": [{"start": 5, "end": 9}]}
        [row] = self.select(words, context=4, voice=voice)
        self.assertIn("возможно? Сейчас", row[4])
        self.assertTrue(row[0] <= 1 and row[1] >= 9)
        for changes in (dict(different_voice=[]), dict(different_voice=[[2, 2.8]]),
                        dict(speech_matches=[]), dict(speech_matches=[dict(start=12, end=16)])):
            self.assertFalse(self.select(words, context=4, voice=dict(voice, **changes)))
        [row] = self.select(words[:1], context=4, voice=voice)
        self.assertGreaterEqual(row[1], 9)

    def test_separate_recorded_spans_no_bridging_holes_or_jumps(self):
        words = [(2, 4, "Вдруг я понял одно"), (4, 6, "сегодня будет дождь")]
        spans = [(0, 4), (4, 9)]
        self.assertFalse(self.select(words, query="одно сегодня", exact=1, spans=spans))
        [row] = self.select(words, query="сегодня", exact=1, spans=spans)
        self.assertGreaterEqual(row[0], 4)
        self.assertNotIn("понял", row[4])
        self.assertFalse(self.select([], events=[(.8, 4, 5, "Replay", "")], spans=[(0, 3), (6, 8)]))

    def test_duplicate_story_and_overlapping_reactions(self):
        text = "Однажды на стриме мы впервые сыграли вместе в футбол."
        rows = self.select([(a, a+6, text) for a in [2, 20, 40]])
        self.assertEqual(len(rows), 1)
        self.assertFalse(self.select([(2, 8, "пока "*18)], query="пока", exact=1))

    def test_preview_plays_whole_clip_only(self):
        self.assertEqual(ranges(30, 90, 150, clip=True), [(30, 90)])
        self.assertEqual(ranges(30, 90, 150), [(27, 33), (87, 93)])

    @unittest.skipUnless(importlib.util.find_spec("numpy"), "needs the plugin runtime")
    def test_manifest_offsets_trim_small_gaps_and_large_jumps(self):
        with tempfile.TemporaryDirectory() as work:
            path = Path(work)/"map.json"
            clips = [dict(timeline_start=a, source_offset=b, duration=5, path="a.mp4", track=1)
                     for a, b in [(20, 51), (25, 60), (30, 200), (39, 205)]]
            path.write_text(json.dumps(dict(version=1, clips=clips)))
            self.assertEqual(list(clip_spans(21, path, 21)), [(0, 9), (9, 14), (18, 21)])

    def test_transcript_queue_uses_scan_local_files(self):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            report = folder/"clip_words.json"
            report.write_text(json.dumps(dict(duration_seconds=25, words=[[7, 9, "Работает!"]])), encoding="utf-8")
            output = folder/"moments.tsv"
            settings = dict(mode="reel", context=3, exact=1, query="работает", seconds=10, lead=3, count=2)
            plan = [["moments", "--clip-transcript", str(report), "--highlights", "--duration", "25",
                     "--auto-edit", json.dumps(settings), "--output", str(output)]]
            (folder/"plan.json").write_text(json.dumps(plan))
            self.assertEqual(run(folder), 0)
            self.assertIn("Phrase · Работает!", output.read_text(encoding="utf-8"))
