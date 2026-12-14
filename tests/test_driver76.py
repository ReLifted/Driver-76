import unittest

import driver76 as port


class BootTests(unittest.TestCase):
    def test_runtime_diagnostic_must_be_explicit(self):
        good = "Functions: 42\nRuntime stopped: VBlank diagnostic stop at 120\n"
        self.assertTrue(port.reached_vblank(good, 4, 120))
        self.assertFalse(port.reached_vblank(good, 4, 12))
        self.assertFalse(port.reached_vblank(good, 1, 120))
        self.assertFalse(port.reached_vblank(good.replace("42", "0"), 4, 120))
        self.assertFalse(port.reached_vblank("Runtime stopped: Missing HLE import", 4, 120))
