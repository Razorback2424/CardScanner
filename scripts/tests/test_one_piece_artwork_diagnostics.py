import sys
from pathlib import Path
import unittest

from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from audit_one_piece_artwork_diagnostics import (
    DiagnosticFetcher, ERRATA, TARGETS, VISION, market_urls, metrics, normalized,
)
from audit_one_piece_live_artwork import match_products


class ArtworkDiagnosticsTests(unittest.TestCase):
    def test_market_urls_keep_exact_product_identity(self):
        urls = market_urls(453518, "https://tcgplayer-cdn.tcgplayer.com/product/453518_200w.jpg")
        self.assertEqual(urls["400"], "https://tcgplayer-cdn.tcgplayer.com/product/453518_in_400x400.jpg")
        self.assertEqual(urls["1000"], "https://tcgplayer-cdn.tcgplayer.com/product/453518_in_1000x1000.jpg")
        for invalid in ("https://tcgplayer-cdn.tcgplayer.com/product/453519_200w.jpg",
                        "https://example.com/product/453518_200w.jpg"):
            with self.assertRaises(ValueError):
                market_urls(453518, invalid)

    def test_geometric_zones_report_local_changes_without_changing_matcher(self):
        base = Image.new("RGB", (252, 351), "white")
        candidate = base.copy()
        ImageDraw.Draw(candidate).rectangle((25, 225, 220, 280), fill="black")
        self.assertTrue(all(v == 0 for v in metrics(base, base)["geometricZoneErrors"].values()))
        zones = metrics(candidate, base)["geometricZoneErrors"]
        self.assertGreater(zones["effectTextProxy"], 0.5)
        self.assertEqual(zones["upperArtworkProxy"], 0)
        self.assertEqual(zones["leftBorderProxy"], 0)
        self.assertEqual(zones["nameAndNumberProxy"], 0)

    def test_missing_sibling_still_blocks_matching(self):
        rows = [{"number": "OP01-016", "artworkAlias": alias}
                for alias in ("OP01-016", "OP01-016_p1")]
        img = Image.new("RGB", (252, 351), "navy")
        def loader(provider, value):
            if provider == "bandai" and value == "OP01-016":
                return None, "missing"
            return normalized(img), None
        [result], gaps = match_products("OP01-016", rows, [
            {"productId": 454536, "name": "Nami (Parallel)", "imageUrl": "candidate"}
        ], loader)
        self.assertEqual(result["decision"], "official-sibling-image-unavailable")
        self.assertNotIn("matchedAlias", result)
        self.assertEqual(gaps, {"OP01-016": "missing"})

    def test_budget_and_hosts_are_checked_before_network(self):
        fetcher = DiagnosticFetcher(limit=0)
        with self.assertRaisesRegex(ValueError, "Unsupported"):
            fetcher.get("https://example.com/x", {"tcgplayer-cdn.tcgplayer.com"})
        with self.assertRaisesRegex(ValueError, "Unsupported"):
            fetcher.get("http://tcgplayer-cdn.tcgplayer.com/x", {"tcgplayer-cdn.tcgplayer.com"})
        with self.assertRaisesRegex(ValueError, "budget"):
            fetcher.get("https://tcgplayer-cdn.tcgplayer.com/x", {"tcgplayer-cdn.tcgplayer.com"})
        self.assertEqual(fetcher.attempts, 0)

    def test_fixed_experiment_scope(self):
        self.assertEqual(set(VISION), set(TARGETS))
        self.assertEqual(len(TARGETS), 8)
        self.assertEqual(set(ERRATA), {"OP01-016_p1", "OP01-034_p1", "OP01-064_p1"})
        self.assertEqual(sum(kind == "partial" for leads in VISION.values()
                             for kind, _ in leads), 3)


if __name__ == "__main__":
    unittest.main()
