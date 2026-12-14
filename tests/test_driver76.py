import unittest
import tempfile
from pathlib import Path

import driver76 as port


class BootTests(unittest.TestCase):
    def test_runtime_diagnostic_must_be_explicit(self):
        good = "Functions: 42\nRuntime stopped: VBlank diagnostic stop at 120\n"
        self.assertTrue(port.reached_vblank(good, 4, 120))
        self.assertFalse(port.reached_vblank(good, 4, 12))
        self.assertFalse(port.reached_vblank(good, 1, 120))
        self.assertFalse(port.reached_vblank(good.replace("42", "0"), 4, 120))
        self.assertFalse(port.reached_vblank("Runtime stopped: Missing HLE import", 4, 120))

    def test_require_distinct_complete_frames_and_video_decode(self):
        prefix = b"P6\n480 272\n255\n"
        log = "[mpeg] decoded frame=30 destination=0\n"
        a = prefix + bytes(range(6)) * (480 * 272 // 2)
        b = prefix + bytes(reversed(range(6))) * (480 * 272 // 2)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            (path / "gpu_1.ppm").write_bytes(a)
            for other in (prefix + bytes(480 * 272 * 3), a, b[:-1]):
                (path / "gpu_2.ppm").write_bytes(other)
                with self.assertRaises(ValueError):
                    port.check_frames(path, log)
            (path / "gpu_2.ppm").write_bytes(b)
            with self.assertRaises(ValueError):
                port.check_frames(path, "")
            self.assertEqual(port.check_frames(path, log), 2)

    def test_profile_requires_the_entered_name_and_complete_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            save = path / "SAVEDATA/ULES00740001/00000000.000"
            save.parent.mkdir(parents=True)
            name = "Álex"
            save.write_bytes(name.encode("utf-16le"))
            with self.assertRaises(ValueError):
                port.check_profile(path, name)
            save.write_bytes(save.read_bytes().ljust(41312, b"\0"))
            port.check_profile(path, name)
            with self.assertRaises(ValueError):
                port.check_profile(path, name[:-1])

    def test_gameplay_requires_hw_draws_atrac_and_clean_reads(self):
        good = (
            '[atrac] decoder opened id-source="C:\\audio\\830973952.at3" sample=0\n'
            '[disc-read-summary] from_files=26352445 zero_filled=0 short_reads=0 open_failures=0\n'
            'GE DirectX12: frames=4225 draws=5673264 hw_draws=4326158 pipelines=20\n'
        )
        port.check_gameplay(good)
        for broken in (
            good.replace("hw_draws=4326158", "hw_draws=0"),
            good.replace("830973952.at3", ""),
            good.replace("zero_filled=0", "zero_filled=12"),
            good.replace("open_failures=0", "open_failures=1"),
        ):
            with self.assertRaises(ValueError):
                port.check_gameplay(broken)
