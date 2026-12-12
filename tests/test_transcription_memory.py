import importlib.util
import json
import mmap
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, call, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
HAS_MEDIA = all(importlib.util.find_spec(name) for name in ("numpy", "imageio_ffmpeg"))


@unittest.skipUnless(HAS_MEDIA, "needs NumPy and imageio-ffmpeg")
class TranscriptionMemoryTests(unittest.TestCase):
    def test_limit_mlx_cache_on_current_and_legacy_runtimes(self):
        from ad_safety import MLX_CACHE_LIMIT, limit_mlx_cache

        setter = Mock(return_value=16 * 1024**3)
        limit_mlx_cache(SimpleNamespace(set_cache_limit=setter))
        setter.assert_called_once_with(MLX_CACHE_LIMIT)

        # A smaller pre-existing limit (including a disabled cache) wins.
        legacy = Mock(return_value=0)
        limit_mlx_cache(SimpleNamespace(metal=SimpleNamespace(set_cache_limit=legacy)))
        self.assertEqual(legacy.call_args_list, [call(MLX_CACHE_LIMIT), call(0)])
        limit_mlx_cache(SimpleNamespace())
        limit_mlx_cache(SimpleNamespace(set_cache_limit=Mock(side_effect=RuntimeError("unsupported"))))

    def test_mlx_skips_silent_windows_but_keeps_quiet_overlap_and_resume(self):
        import numpy as np
        import ad_safety as scan

        audio = np.zeros(180 * scan.SAMPLE_RATE, dtype=np.float32)
        audio[120 * scan.SAMPLE_RATE] = 1e-10
        core = SimpleNamespace(set_cache_limit=Mock(return_value=2**32))
        whisper = Mock()
        whisper.transcribe.return_value = {"language": "ru", "segments": []}
        modules = {"mlx": SimpleNamespace(core=core), "mlx.core": core, "mlx_whisper": whisper}
        with tempfile.TemporaryDirectory() as folder, patch.dict(sys.modules, modules):
            args = scan.build_parser().parse_args(["--chunk-seconds", "60", "--checkpoint-dir", folder])
            status = Path(folder) / "progress.json"
            _, runtime = scan.transcribe_mlx(audio, args, status)
            self.assertEqual(runtime["language"], "ru")
            self.assertEqual(whisper.transcribe.call_count, 2)
            self.assertTrue(whisper.transcribe.call_args.kwargs["word_timestamps"])
            self.assertEqual(json.loads(status.read_text())["progress_seconds"], 180)
            self.assertEqual(json.loads((Path(folder) / "000000.json").read_text())["segments"], [])
            scan.transcribe_mlx(audio, args, status)
            self.assertEqual(whisper.transcribe.call_count, 2)

    def test_mapped_mix_preserves_gaps_gain_overlap_and_peak_normalization(self):
        import numpy as np
        import timeline_audio as ta

        with tempfile.TemporaryDirectory() as folder:
            media = Path(folder) / "audio.wav"
            media.touch()
            manifest = Path(folder) / "manifest.json"
            manifest.write_text(json.dumps({"version": 1, "duration_seconds": 4, "clips": [
                dict(path=str(media), timeline_start=0, duration=2),
                dict(path=str(media), timeline_start=1, duration=2, source_offset=1, gain=0.5),
            ]}))
            rate = ta.SAMPLE_RATE
            source = np.repeat(np.array([0.75, -1.0, 0.25], dtype=np.float32), rate)
            with (patch.object(ta, "MIX_DISK_THRESHOLD", 1),
                  patch.object(ta, "MIX_BLOCK_SAMPLES", 493),
                  patch.object(ta.shutil, "disk_usage", return_value=SimpleNamespace(free=2**34)),
                  patch.object(ta, "decode_mono_16k", return_value=source)):
                audio = ta.load_manifest_mono_16k(manifest)
            self.assertIsInstance(audio.base.obj, mmap.mmap)
            expected = np.repeat(np.array([.75, -1.5, .125, 0], dtype=np.float32), rate) / 1.5
            np.testing.assert_array_equal(audio, expected)

    def test_mix_uses_ram_for_short_timelines_or_low_disk_space(self):
        import timeline_audio as ta
        with patch.object(ta.shutil, "disk_usage", return_value=SimpleNamespace(free=0)) as usage:
            self.assertTrue(ta._mix_buffer(42).flags.owndata)
            usage.assert_not_called()
            with patch.object(ta, "MIX_DISK_THRESHOLD", 1):
                self.assertTrue(ta._mix_buffer(42).flags.owndata)
                usage.assert_called_once()
