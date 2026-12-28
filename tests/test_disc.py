import hashlib
import struct
import tempfile
import unittest
from pathlib import Path

import disc as port


def sha(data):
    return hashlib.sha256(data).hexdigest()


class DiscTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.disc = self.root / "disc"
        self.iso = self.root / "test.iso"
        data = bytes(2048) + b"test" + b"extra"
        self.iso.write_bytes(data)
        self.info = {"lba": 1, "size": 4, "sha256": sha(b"test")}
        self.profile = {"id": "test", "version": "0", "iso_size": len(data),
                        "iso_sha256": sha(data), "files": {"dir/file": self.info}}

    def test_only_selected_bytes_are_imported_and_repaired(self):
        port.prepare(self.iso, self.disc, self.profile)
        file = self.disc / "dir/file"
        self.assertEqual(file.read_bytes(), b"test")
        file.write_bytes(b"oops")
        port.prepare(self.iso, self.disc, self.profile)
        self.assertEqual(file.read_bytes(), b"test")
        self.assertEqual(port.digest(self.iso), self.profile["iso_sha256"])

    def test_same_size_wrong_disc(self):
        self.iso.write_bytes(bytes(self.profile["iso_size"]))
        with self.assertRaises(ValueError):
            port.prepare(self.iso, self.disc, self.profile)
        self.assertFalse(self.disc.exists())

    def test_failed_import_preserves_prior_file(self):
        target = self.root / "output"
        target.write_bytes(b"previous")
        for change in ({"size": 30}, {"sha256": "invalid"}):
            with self.iso.open("rb") as stream, self.assertRaises(ValueError):
                port.copy_extent(stream, target, self.info | change)
            self.assertEqual(target.read_bytes(), b"previous")
        self.assertEqual(set(self.root.iterdir()), {target, self.iso})

    def test_invalid_destination(self):
        self.profile["files"] = {"../out": self.info}
        with self.assertRaises(ValueError):
            port.prepare(self.iso, self.disc, self.profile)
        self.assertFalse((self.root / "out").exists())

    def test_index_orders_by_position_and_rejects_bad_extents(self):
        header = struct.pack("<4I", 2, 2, 2, 2)
        first = struct.pack("<4I", 1, 4096, 4, 4)
        for offset in (2048, 2047, 0, 4096, 6144):
            table = header + first + struct.pack("<4I", 2, offset, 4, 4)
            self.iso.write_bytes(table.ljust(2048, b"\0") + b"test" + bytes(2044) + b"last")
            if offset == 2048:
                self.assertEqual(list(port.archive_index(self.iso))[0],
                                 ("00000002", 2048, 4, b"test".hex()))
            else:
                with self.assertRaises(ValueError):
                    list(port.archive_index(self.iso))

    def test_movies_with_equal_headers_remain_distinct_and_can_be_repaired(self):
        header = (b"PSMF0014" + struct.pack(">II", 2048, 2048)).ljust(2048, b"\0")
        first = header + b"A" * 2048
        second = header + b"B" * 2048
        self.iso.write_bytes(bytes(2048) + first + second)
        rows = [("one", 2048, 4096, b"PSMF".hex()), ("two", 6144, 4096, b"PSMF".hex())]
        self.assertEqual(port.prepare_movies(self.iso, rows, self.disc), 2)
        self.assertEqual((self.disc / "2048.pmf").read_bytes(), first)
        target = self.disc / "6144.pmf"
        target.write_bytes(first)
        port.prepare_movies(self.iso, rows, self.disc)
        self.assertEqual(target.read_bytes(), second)
        with self.assertRaises(ValueError):
            port.prepare_movies(self.iso, [("bad", 2048, 8192, b"PSMF".hex())], self.disc)

    def test_audio_tracks_with_equal_headers_remain_distinct_and_can_be_repaired(self):
        size = 2048
        header = (b"RIFF" + struct.pack("<I", size - 8) + b"WAVEfmt "
                  + struct.pack("<IH", 16, 0x0270)).ljust(44, b"\0")
        first = header + b"A" * (size - 44)
        second = header + b"B" * (size - 44)
        self.iso.write_bytes(bytes(2048) + first + second)
        rows = [("one", 2048, size, b"RIFF".hex()), ("two", 4096, size, b"RIFF".hex())]
        self.assertEqual(port.prepare_audio(self.iso, rows, self.disc), 2)
        self.assertEqual((self.disc / "2048.at3").read_bytes(), first)
        target = self.disc / "4096.at3"
        target.write_bytes(first)
        port.prepare_audio(self.iso, rows, self.disc)
        self.assertEqual(target.read_bytes(), second)
        with self.assertRaises(ValueError):
            port.prepare_audio(self.iso, [("bad", 2048, 4096, b"RIFF".hex())], self.disc)

    def test_bundled_profiles_include_eu_and_usa_and_detect_by_hash(self):
        self.assertIn("ULES00740", port.PROFILES)
        self.assertIn("ULUS10235", port.PROFILES)
        for pid in ("ULES00740", "ULUS10235"):
            prof = port.PROFILES[pid]
            self.assertEqual(prof["version"], "1.01")
            self.assertEqual(len(prof["files"]), 15)
            self.assertIn(prof["boot"], prof["files"])

        other_iso = self.root / "usa.iso"
        other_data = bytes(2048) + b"usa-data"
        other_iso.write_bytes(other_data)
        other_prof = {
            "id": "ULUS10235",
            "version": "1.01",
            "region": "USA",
            "iso_size": len(other_data),
            "iso_sha256": sha(other_data),
            "boot": "dir/boot",
            "files": {"dir/boot": {"lba": 1, "size": 8, "sha256": sha(b"usa-data")}},
        }
        pool = {"TEST": self.profile, "ULUS10235": other_prof}
        matched = port.detect_profile(other_iso, pool)
        self.assertEqual(matched["id"], "ULUS10235")
        port.prepare(other_iso, self.disc, other_prof)
        installed = port.detect_installed_profile(self.disc, pool)
        self.assertEqual(installed["id"], "ULUS10235")
