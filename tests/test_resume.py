import importlib.util
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
from scan_queue import run


class ResumeTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)

    def test_completed_stage_skipped_only_while_inputs_and_results_match(self):
        media, output = self.folder/"input", self.folder/"out"
        media.write_bytes(b"old")
        (self.folder/"plan.json").write_text(json.dumps([["voice", "--audio", str(media), "--output", str(output)]]))
        with patch("scan_queue.subprocess.Popen") as start:
            start.return_value.poll.return_value = start.return_value.returncode = 0
            output.touch()
            self.assertEqual(run(self.folder), 0)
            self.assertEqual(run(self.folder), 0)
            self.assertEqual(start.call_count, 1)
            output.unlink()
            self.assertEqual(run(self.folder), 0)
            self.assertEqual(start.call_count, 2)
            media.write_bytes(b"changed")
            self.assertEqual(run(self.folder), 4)
            self.assertEqual(start.call_count, 2)

    def test_pause_keeps_earlier_results(self):
        (self.folder/"plan.json").write_text('[["voice"],["speech"]]')
        with patch("scan_queue.subprocess.Popen") as start, patch("scan_queue.stop") as stop:
            start.return_value.returncode = 0
            def pause():
                if (self.folder/"voice.done").exists():
                    (self.folder/"pause").touch()
                    return None
                return 0
            start.return_value.poll.side_effect = pause
            self.assertEqual(run(self.folder), 3)
            stop.assert_called_once()
            self.assertTrue((self.folder/"voice.done").exists())
            self.assertFalse((self.folder/"speech.done").exists())
            (self.folder/"pause").unlink()
            start.return_value.poll.side_effect = None
            start.return_value.poll.return_value = 0
            self.assertEqual(run(self.folder), 0)
            self.assertEqual(start.call_count, 3)

    @unittest.skipUnless(importlib.util.find_spec("numpy"), "needs NumPy")
    def test_resume_from_overlap_without_repeating_words_or_reusing_modified_audio(self):
        import numpy as np
        from ad_safety import transcribe_chunks, SAMPLE_RATE
        audio = np.zeros(65 * SAMPLE_RATE, dtype=np.float32)
        args = SimpleNamespace(chunk_seconds=60, checkpoint_dir=self.folder, language="ru", compute_type=None)
        calls = []

        def decode(chunk):
            calls.append(len(chunk))
            if len(calls) == 2:
                raise InterruptedError()
            at = 60 if len(chunk) > SAMPLE_RATE * 60 else 1.5
            return {"language":"ru", "segments":[{"words":[{"word":"тест","start":at,"end":at+.1}]}]}

        def scan():
            return transcribe_chunks(audio, args, None, "mlx", "metal", "medium", decode)[0]

        with self.assertRaises(InterruptedError):
            scan()
        self.assertEqual([seg["start"] for seg in scan()], [60.0])
        self.assertEqual(len(calls), 3)
        scan()
        self.assertEqual(len(calls), 3)
        audio[0] = 1
        scan()
        self.assertEqual(len(calls), 4)
        (self.folder/"000001.json").write_text("{")
        scan()
        self.assertEqual(len(calls), 5)
