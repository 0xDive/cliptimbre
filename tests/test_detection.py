from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))

from pauses import find_pause_candidates
from profanity import load_rules, normalize_pattern, review_transcript
from speaker_evidence import guard_boundaries, matching_windows, reference_weights
from video_pauses import freeze_candidates, parse_crop, preview_position, scan_clip, write_preview


def word(text, start, end=None, probability=0.93):
    return {"word": text, "start": start, "end": start + 0.21 if end is None else end,
            "probability": probability}


class ProfanityTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.rules = load_rules(ROOT / "ad_safety_terms.default.json")

    def scan(self, *chunks):
        return review_transcript([{"words": chunk} for chunk in chunks], self.rules)[0]

    def test_adjacent_chunks_supply_address_context_and_keep_word_bounds(self):
        events = self.scan([word("ты", 4.0)], [word("мудак", 4.23, 4.46)])
        self.assertEqual(len(events), 1)
        event = events[0]
        self.assertEqual((event["start"], event["end"]), (4.23, 4.46))
        self.assertEqual((event["severity"], event["category"]), ("high", "directed_insult"))
        self.assertTrue(event["auto_censor"])

    def test_sentence_boundary_quotes_and_low_confidence_stay_in_review(self):
        separate = self.scan([word("ты.", 1), word("идиот", 1.3)])[0]
        quoted = self.scan([word("«ты", 1), word("идиот»", 1.3)])[0]
        weak = self.scan([word("ты", 1), word("мудак", 1.3, probability=.21)])[0]
        self.assertTrue(all(event["severity"] == "review" for event in (separate, quoted, weak)))
        self.assertFalse(weak["auto_censor"])

    def test_inflected_swears_match_without_matching_benign_substrings(self):
        events = self.scan([word("учёба", 1), word("страхуй", 1.3), word("ёбаного", 1.6), word("охуели", 1.9)])
        self.assertEqual([event["phrase"] for event in events], ["ебаного", "охуели"])

    def test_fragmented_and_stretched_words_keep_timing_and_require_review(self):
        events = self.scan([word("пи", 1, 1.15)], [word("здец", 1.17, 1.5), word("бляяять", 2),
                                                word("сyка", 3), word("fuuuck", 4), word("су-ка", 5)])
        self.assertEqual([e["phrase"] for e in events], ["пиздец", "блять", "сука", "fuck", "сука"])
        self.assertEqual((events[0]["start"], events[0]["end"]), (1, 1.5))
        self.assertIn("пи здец", events[0]["context"])
        self.assertTrue(all(not e["auto_censor"] and e["severity"] == "review" for e in events))

    def test_repairs_respect_pauses_punctuation_and_active_dictionary(self):
        self.assertFalse(self.scan([word("су", 1), word("ка", 1.55), word("пи,", 2), word("здец", 2.24)]))
        only_english = [r for r in self.rules if r.id.startswith("en-")]
        self.assertFalse(review_transcript([{"words": [word("пи", 1), word("здец", 1.22)]}], only_english)[0])
        [direct] = self.scan([word("на", 1), word("хуй", 1.23)])
        self.assertEqual(direct["start"], 1.23)
        self.assertTrue(direct["auto_censor"])

    def test_extended_forms_and_legacy_false_positives(self):
        events = self.scan([word("заебись", 1), word("хуйню", 1.3), word("пиздеть", 1.6)])
        self.assertEqual([e["phrase"] for e in events], ["заебись", "хуйню", "пиздеть"])
        legacy = normalize_pattern(r"\bбл(?:я|ять|ядь|ядина|ядский)\w*\b")
        self.assertEqual(re.findall(legacy, "бляшка бляха блямба блять"), ["блять"])

    def test_split_asr_adverb_is_review_only(self):
        [event] = self.scan([word("у", 1, 1.14), word("Ёбищна", 1.14, 1.76)])
        self.assertEqual((event["phrase"], event["start"], event["end"]), ("уебищна", 1, 1.76))
        self.assertFalse(event["auto_censor"])
        self.assertFalse(self.scan([word("у", 1), word("жилища", 1.21)]))
        legacy = normalize_pattern(r"\b(?:еба|ебать|ебан|ебуч|ебл|ебну|ебош|ебись)\w*\b")
        self.assertEqual(re.findall(legacy, "уебищно ебаный жилище"), ["уебищно", "ебаный"])

    def test_overlapping_asr_tokens_merge_but_repeated_words_remain(self):
        events = self.scan(
            [word("fuck", 1, 1.16, probability=.71), word("fuck", 1.17, 1.33)],
            [word("fuck", 1.01, 1.16, probability=.96)],
        )
        self.assertEqual([event["start"] for event in events], [1.01, 1.17])
        self.assertEqual(events[0]["confidence"], .96)

    def test_repeated_profanity_summary_is_local_and_review_only(self):
        events = self.scan([word("fuck", 600 + i * 4) for i in range(6)])
        cluster = next(event for event in events if event["category"] == "frequent_profanity")
        self.assertEqual(cluster["start"], 600)
        self.assertGreater(cluster["end"], 620)
        self.assertFalse(cluster["auto_censor"])


class SpeakerEvidenceTests(unittest.TestCase):
    def test_refinement_cannot_move_two_hits_to_the_same_transition(self):
        hits = [dict(start=3.308, end=4.108), dict(start=4.908, end=5.472)]
        self.assertEqual(guard_boundaries(hits, 0, 4.108, 5.008), (3.308, 4.108))
        self.assertEqual(guard_boundaries(hits, 1, 4.108, 5.472), (4.908, 5.472))
        self.assertEqual(guard_boundaries(hits, 0, 3.1, 4.3), (3.1, 4.3))
        self.assertEqual(guard_boundaries(hits, 1, 4.7, 5.8), (4.7, 5.8))

    def test_refinement_keeps_evidence_even_without_neighbours(self):
        hit = [dict(start=10, end=10.6)]
        self.assertEqual(guard_boundaries(hit, 0, 10.6, 11.1), (10, 10.6))
        self.assertEqual(guard_boundaries(hit, 0, 10.4, 10.44), (10, 10.6))
        self.assertEqual(guard_boundaries(hit, 0, 10.504, 10.6), (10, 10.6))
        self.assertEqual(guard_boundaries(hit, 0, 9.8, 10.5), (9.8, 10.5))

    def test_reduce_only_outliers_in_a_consistent_profile(self):
        self.assertEqual(reference_weights([.65, .68, .69, .1]), [1, 1, 1, .2])
        self.assertEqual(reference_weights([.5, .55, .1]), [1, 1, 1])
        self.assertEqual(reference_weights([.1, .12, .15, -.4]), [1, 1, 1, 1])

    def test_only_isolated_borderline_scores_are_smoothed(self):
        meta = [dict(speech_index=0, start=i, end=i + 2.4) for i in range(3)]
        for scores, expected in [
            ([.71, .55, .70], [True, True, True]),
            ([.71, .35, .70], [True, False, True]),
            ([.32, .58, .34], [False, False, False]),
            ([.32, .65, .34], [False, True, False]),
        ]:
            self.assertEqual(matching_windows(meta, scores, .57), expected)
        meta[2]["speech_index"] = 1
        self.assertEqual(matching_windows(meta, [.71, .55, .70], .57), [True, False, True])
        self.assertEqual(matching_windows(meta[:1], [.58], .57), [True])


class SpeechPauseTests(unittest.TestCase):
    settings = dict(
        min_pause=.8, target_pause=.22, max_auto_pause=4,
        review_max_pause=8, edge_protect=1.5, min_delete=.35,
    )

    def test_only_confirmed_interior_pause_can_be_tightened(self):
        regions = [{"start": 0, "end": 10}]
        speech = [(0, 1), (2, 4), (5, 6), (7, 10)]
        matches = [{"start": 0, "end": 4}, {"start": 5, "end": 6}]
        pauses = find_pause_candidates(regions, speech, **self.settings, speech_matches=matches)
        self.assertEqual([pause["action"] for pause in pauses], ["review", "auto", "review"])
        self.assertEqual([pause["reason"] for pause in pauses], ["near_boundary", "", "unconfirmed_voice"])
        self.assertAlmostEqual(pauses[1]["delete_duration"], .78)

    def test_long_gap_between_distinct_confirmed_voice_regions_is_reviewable(self):
        matches = [{"start": 0, "end": 3}, {"start": 9, "end": 12}]
        [pause] = find_pause_candidates(matches, [(0, 3), (9, 12)], **self.settings, speech_matches=matches)
        self.assertEqual((pause["start"], pause["end"], pause["reason"]), (3, 9, "long"))


class VideoPauseTests(unittest.TestCase):
    def test_preview_uses_source_under_playhead_or_nearest_supported_clip(self):
        a = dict(timeline_start=1, duration=4, source_offset=10)
        b = dict(timeline_start=8, duration=6, source_offset=20)
        self.assertEqual(preview_position([a, b], 2.5), (a, 1.5, True))
        self.assertEqual(preview_position([a, b], 7), (b, 3, False))
        self.assertEqual(preview_position([a, b], 5), (a, 2, False))
        self.assertEqual(preview_position([a, b], 8), (b, 0, True))
        self.assertEqual(preview_position([a, b], 16), (b, 3, False))

    def test_validated_crop_and_complete_middle_hold(self):
        self.assertEqual(parse_crop("0, 5, 75, 90"), (0, 5, 75, 90))
        with self.assertRaises(ValueError):
            parse_crop("90,0,20,100")
        log = "\n".join(f"lavfi.freezedetect.freeze_{event}: {second}" for event, second in (
            ("start", 0), ("end", 2), ("start", 4), ("end", 6.5), ("start", 8),
        ))
        self.assertEqual(freeze_candidates(log, 12), [(4, 6.5)])

    def test_one_cut_between_static_slides_is_not_a_resume(self):
        log = "\n".join(f"lavfi.freezedetect.freeze_{event}: {second}" for event, second in (
            ("start", 2), ("end", 4), ("start", 4),
        ))
        self.assertEqual(freeze_candidates(log, 9), [])

    def test_require_motion_beyond_the_transition_frames(self):
        log = "lavfi.freezedetect.freeze_start: 1\nlavfi.freezedetect.freeze_end: 3\n"

        def detect(moving):
            samples = [f"lavfi.signalstats.YDIF={3 if i in moving else 0}" for i in range(40)]
            return freeze_candidates(log + "\n".join(samples), 4)

        self.assertEqual(detect({7, 8, 10, 30, 31}), [])
        self.assertEqual(detect({10, 30, 31, 32}), [])
        self.assertEqual(detect({7, 8, 10, 30, 31, 32}), [(1, 3)])

    def test_short_neighboring_freezes_require_independent_motion(self):
        def detect(before, after, moving):
            events = ((1.2, before), (2, 4), (after, 4.8))
            log = "".join(f"lavfi.freezedetect.freeze_start: {a}\nlavfi.freezedetect.freeze_end: {b}\n"
                          for a, b in events)
            if moving is not None:
                log += "\n".join(f"lavfi.signalstats.YDIF={2 if i in moving else 0}" for i in range(60))
            return freeze_candidates(log, 6)

        motion = {17, 18, 19, 41, 42, 43}
        self.assertEqual(detect(1.9, 4.1, motion), [(2, 4)])
        self.assertEqual(detect(1.9, 4.1, None), [])
        self.assertEqual(detect(1.9, 4.1, {19, 20, 40, 41}), [])
        self.assertEqual(detect(2, 4.1, motion), [])
        self.assertEqual(detect(1.9, 4, motion), [])

    def test_corner_overlay_does_not_hide_a_hold_when_masked(self):
        try:
            import imageio_ffmpeg
        except ImportError:
            self.skipTest("requires the plugin's FFmpeg runtime")
        exe = imageio_ffmpeg.get_ffmpeg_exe()
        source = ("testsrc2=s=320x180:r=30:d=1.5,tpad=stop_mode=clone:stop_duration=2[a];"
                  "testsrc2=s=320x180:r=30:d=1.5[b];[a][b]concat=n=2:v=1:a=0,"
                  "drawbox=x=0:y=0:w=72:h=40:t=fill:color=black,"
                  "drawbox=x=0:y=0:w=72:h=40:t=fill:color=white:enable='mod(n,2)'")
        with tempfile.TemporaryDirectory() as work:
            path = str(Path(work) / "hold.mkv")
            subprocess.run([exe, "-nostdin", "-v", "error", "-f", "lavfi", "-i", source,
                            "-an", "-c:v", "ffv1", path], check=True)
            clip = dict(path=path, duration=5, source_offset=0, timeline_start=20)
            preview = Path(work) / "preview.png"
            write_preview(exe, [clip], 21, preview)
            self.assertEqual(preview.with_suffix(".txt").read_text(), "720 405 playhead")
            self.assertTrue(preview.read_bytes().startswith(b"\x89PNG"))
            self.assertEqual(len(scan_clip(exe, clip, (25, 0, 75, 100))), 1)
            self.assertFalse(scan_clip(exe, clip, (0, 0, 100, 100)))
            [(start, end)] = scan_clip(exe, clip, (0, 0, 100, 100), ignore_corners=True)
            self.assertAlmostEqual(start, 1.5, delta=.11)
            self.assertAlmostEqual(end, 3.5, delta=.11)
