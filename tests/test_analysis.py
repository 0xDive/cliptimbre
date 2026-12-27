import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
from moments import audio_checks, subtitles
from scan_cache import manage
from scan_queue import run
from video_pauses import inspect_clip

HAS_MEDIA = all(importlib.util.find_spec(m) for m in ("numpy", "imageio_ffmpeg"))


class AnalysisTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_video_parallel_with_voice_but_moments_wait(self):
        (self.root / "plan.json").write_text('[["voice"],["speech"],["video"],["moments","--samples-in","samples.json"]]')
        started = []
        def start(cmd, **kwargs):
            stage = Path(cmd[3]).stem
            started.append(stage)
            if stage == "moments":
                self.assertTrue((self.root / "video.done").exists())
                self.assertTrue((self.root / "speech.done").exists())
            proc = Mock(returncode=0)
            def poll():
                if stage == "analyze":
                    self.assertIn("video_pauses", started)
                return 0
            proc.poll.side_effect = [None,None,0] if stage=="video_pauses" else poll
            return proc
        with patch("scan_queue.subprocess.Popen", side_effect=start), patch("scan_queue.time.sleep"):
            self.assertEqual(run(self.root), 0)
        self.assertEqual(started, ["analyze", "video_pauses", "pauses", "moments"])

    def test_failed_stage_stops_sibling(self):
        (self.root / "plan.json").write_text('[["safety"],["video"]]')
        failure, sibling = Mock(returncode=1), Mock()
        failure.poll.return_value = 1
        with patch("scan_queue.subprocess.Popen", side_effect=[failure, sibling]), patch("scan_queue.stop") as stop:
            self.assertEqual(run(self.root), 1)
            stop.assert_called_once_with(sibling)

    def test_selective_cache_clear(self):
        (self.root/"whisper").mkdir()
        (self.root/"whisper"/"a.json").write_bytes(b"test")
        (self.root/"timeline_1.npz").touch()
        (self.root/"unrelated.json").touch()
        manage(self.root, "Whisper")
        self.assertFalse((self.root/"whisper"/"a.json").exists())
        self.assertTrue((self.root/"timeline_1.npz").exists())
        manage(self.root, "All")
        self.assertTrue((self.root/"unrelated.json").exists())

    @unittest.skipUnless(HAS_MEDIA, "needs media wheels")
    def test_whisper_digital_silence_between_clips(self):
        import numpy as np
        from ad_safety import audible_segments
        audio = np.zeros(48000, dtype=np.float32)
        audio[15999] = 1e-8
        audio[32000] = -1e-8
        rows = [{"start": i, "end": i+1} for i in range(4)]
        self.assertEqual(list(audible_segments(audio, rows)), [rows[0], rows[2]])

    def test_subtitles_range_and_rounding(self):
        report = {"segments": [{"start": .9998, "end": 2.5, "text": "Я <тут>\n& вы"}]}
        self.assertIn("01:00:00,000 --> 01:00:01,500", subtitles(report, offset=3599))
        vtt = subtitles(report, True)
        self.assertTrue(vtt.startswith("WEBVTT\n\n00:00:01.000"))
        self.assertIn("Я &lt;тут&gt; &amp; вы", vtt)

    @unittest.skipUnless(HAS_MEDIA, "needs media wheels")
    def test_smart_cut_protects_audio_and_motion(self):
        import numpy as np
        samples = np.zeros(16000*10, dtype=np.float32)
        samples[4*16000:5*16000] = 1
        rows = list(audio_checks(samples, [(1, 8)], True, True))
        self.assertEqual([(a,b) for a,b,k,*_ in rows if k=="Smart Cut"], [(1.25,3.75),(5.25,7.75)])
        self.assertIn("Peak", {row[2] for row in rows})
        self.assertIn("Silence", {row[2] for row in rows})

    @unittest.skipUnless(HAS_MEDIA, "needs media wheels")
    def test_shared_mix_isolated_and_source_specific(self):
        import numpy as np
        import timeline_audio as ta
        source = self.root / "audio"
        with patch.dict(os.environ, {"CLIPTIMBRE_SOURCE":str(source.resolve()), "CLIPTIMBRE_PCM":str(self.root/"mix.f32")}):
            decode = Mock(return_value=np.arange(100, dtype=np.float32))
            decode.__name__ = "decode"
            load = ta.shared_mix(decode)
            load(source)[0] = 42
            self.assertEqual(load(source)[0], 0)
            self.assertEqual(decode.call_count, 1)
            load(source, 1)
            load(self.root / "reference")
            self.assertEqual(decode.call_count, 3)

    @unittest.skipUnless(HAS_MEDIA, "needs media wheels")
    def test_persistent_transcript_only_invalidates_changed_chunk(self):
        import numpy as np
        from ad_safety import transcribe_chunks, SAMPLE_RATE
        audio = np.zeros(SAMPLE_RATE*70, dtype=np.float32)
        args = SimpleNamespace(language="ru", compute_type=None, chunk_seconds=60)
        decode = Mock(return_value={"segments":[{"text":"да","words":[{"word":"да","start":2,"end":3}]}]})
        with patch.dict(os.environ, {"CLIPTIMBRE_CACHE":str(self.root/"cache")}):
            for turn in range(3):
                args.checkpoint_dir = self.root/str(turn)
                if turn == 1:
                    audio[0] = 1
                if turn == 2:
                    args.language = "en"
                records, *_ = transcribe_chunks(audio, args, None, "mlx", "metal", "small", decode)
                self.assertEqual([r["start"] for r in records], [2,60.5])
                self.assertEqual(decode.call_count,[2,3,5][turn])

    @unittest.skipUnless(HAS_MEDIA, "needs media wheels")
    def test_one_decode_and_reuse_moved_video(self):
        import imageio_ffmpeg
        exe = imageio_ffmpeg.get_ffmpeg_exe()
        video = self.root/"video.mkv"
        source = ("testsrc2=s=320x180:r=30:d=2,tpad=stop_mode=clone:stop_duration=3[a];"
                  "testsrc2=s=320x180:r=30:d=2[b];color=black:s=320x180:r=30:d=1[c];"
                  "[a][b][c]concat=n=3:v=1:a=0")
        subprocess.run([exe, "-v","error","-f","lavfi","-i",source,"-c:v","ffv1",str(video)],check=True)
        clip = dict(path=str(video), duration=8, source_offset=0, timeline_start=0)
        def scan():
            return inspect_clip(exe, clip, (0,0,100,100), False, [], True, True)
        with patch.dict(os.environ, {"CLIPTIMBRE_CACHE":str(self.root)}), patch("video_pauses.subprocess.run", wraps=subprocess.run) as invoke:
            result = scan()
            self.assertTrue(result["frames"] and result["black"] and result["holds"])
            clip["timeline_start"] = 20
            self.assertEqual(scan()["frames"],result["frames"])
            self.assertEqual(invoke.call_count,1)
            clip["source_offset"] = 1
            scan()
            self.assertEqual(invoke.call_count,2)
            clip["duration"] = 4/60
            edge = scan()
            self.assertEqual(edge["frames"], "")
            self.assertEqual(edge["holds"], [])

    @unittest.skipUnless(HAS_MEDIA, "needs media wheels")
    def test_trim_preserves_source_aligned_chunks(self):
        import numpy as np
        from ad_safety import iter_overlapped_chunks, SAMPLE_RATE
        audio = np.arange(245*SAMPLE_RATE,dtype=np.float32)
        original = list(iter_overlapped_chunks(audio, 60))
        trimmed = list(iter_overlapped_chunks(audio[15*SAMPLE_RATE:],60,args=SimpleNamespace(input_offset=15)))
        self.assertEqual(trimmed[1][:2],(45,105))
        np.testing.assert_array_equal(original[1][-1],trimmed[1][-1])

    @unittest.skipUnless(HAS_MEDIA, "needs media wheels")
    def test_quiet_voice_vetoes_smart_cut(self):
        import numpy as np
        quiet = np.zeros(3*16000,dtype=np.float32)
        self.assertFalse(list(audio_checks(quiet, [(0,3)], True, False, [(16000,32000)])))
