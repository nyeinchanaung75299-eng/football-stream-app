import pathlib
import tempfile
import unittest

from merge_lcov import merge


class MergeLcovTest(unittest.TestCase):
    def test_max_hit_and_unique_lines(self):
        with tempfile.TemporaryDirectory() as tmp:
            a = pathlib.Path(tmp) / "a.info"
            b = pathlib.Path(tmp) / "b.info"
            a.write_text("SF:lib/x.dart\nDA:1,0\nDA:2,3\nLF:2\nLH:1\nend_of_record\n")
            b.write_text("SF:lib/x.dart\nDA:1,5\nDA:3,0\nLF:2\nLH:1\nend_of_record\n")
            out = merge([str(a), str(b)])
        self.assertIn("DA:1,5", out)
        self.assertIn("LF:3", out)
        self.assertIn("LH:2", out)


if __name__ == "__main__":
    unittest.main()
