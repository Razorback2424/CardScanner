import sys
from pathlib import Path
import unittest
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from validate_atmosphere_evidence import compare, crop, diff, regions, check_contrast

class AtmosphereEvidenceTests(unittest.TestCase):
    def test_diff_and_regions(self):
        a = Image.new("RGB", (400, 500), (0, 0, 0))
        marker = dict(displayScale=1, previewFrame=[20, 20, 360, 390], cardFrame=[120, 38, 160, 244])
        a.paste((200, 200, 200), (150, 315, 250, 370))
        a.paste((100, 0, 0), (120, 38, 280, 282))
        b = a.copy()
        b.paste((0, 40, 90), (20, 55, 110, 210))
        first, second = regions(a, marker, a.size), regions(b, marker, b.size)
        movement, foreground = compare(first, second)
        self.assertGreater(movement, 0.35)
        self.assertEqual(foreground, 0)
        self.assertEqual(diff(a, a), 0)
        self.assertEqual(check_contrast(first), 0)
        with self.assertRaises(ValueError):
            crop(a, (-1, 0, 5, 5))
    def test_foreground_change_is_visible(self):
        a = Image.new("RGB", (400, 500), "black")
        b = a.copy()
        b.paste((255,255,255), (120, 38, 280, 282))
        marker = dict(displayScale=1, previewFrame=[20, 20, 360, 390], cardFrame=[120, 38, 160, 244])
        _, foreground = compare(regions(a, marker, a.size), regions(b, marker, b.size))
        self.assertGreater(foreground, 6)
