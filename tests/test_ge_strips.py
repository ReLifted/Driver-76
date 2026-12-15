"""Exercise the GE strip batching code without requiring the PSP disc."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class StripTests(unittest.TestCase):
    def test_strip_boundaries_and_winding(self):
        source = Path(__file__).with_name("ge_strips.cpp").resolve()
        with tempfile.TemporaryDirectory() as folder:
            exe = Path(folder) / "strips.exe"
            if shutil.which("cl"):
                command = ["cl", "/nologo", "/std:c++20", "/EHsc", source, f"/Fe:{exe}"]
            elif compiler := shutil.which("g++") or shutil.which("clang++"):
                command = [compiler, "-std=c++20", source, "-o", exe]
            else:
                self.skipTest("C++ compiler unavailable")
            subprocess.run(command, cwd=folder, check=True)
            subprocess.run([exe], cwd=folder, check=True)
