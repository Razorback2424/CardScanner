from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from catalog_exceptions import LedgerError, row, write_ledger
import write_magic_vendor_holds as holds_writer

REPO = Path(__file__).resolve().parents[2]
UUID_A = "00000000-0000-4000-8000-00000000000a"
UUID_B = "00000000-0000-4000-8000-00000000000b"


def disagrees(identity, *product_ids):
    return row("magic", "abc", identity, "marketplaceProductDisagrees", "Hold vendor fallback.",
               {"products": [{"productID": product_id} for product_id in product_ids]})


class MagicVendorHoldTests(unittest.TestCase):
    def test_only_disagreeing_rows_become_holds(self):
        rows = [
            disagrees(UUID_B, 30, 4),
            disagrees(UUID_A, 7),
            row("magic", "abc", "00000000-0000-4000-8000-00000000000c", "marketplaceProductNeedsReview",
                "Deferred.", {"products": [{"productID": 99}]}),
            row("magic", "abc", "00000000-0000-4000-8000-00000000000d", "noMarketplaceID"),
        ]
        self.assertEqual(holds_writer.holds(rows), {UUID_A: ["7"], UUID_B: ["4", "30"]})

    def test_rendered_table_is_sorted_and_empty_ledgers_compile_to_an_empty_dictionary(self):
        rendered = holds_writer.render({UUID_A: ["7"], UUID_B: ["4", "30"]}, "exceptions-x.json.gz")
        self.assertIn(f'        "{UUID_A}": ["7"],\n        "{UUID_B}": ["4", "30"],\n', rendered)
        self.assertIn("2 printing(s)", rendered)
        self.assertIn("= [:]\n", holds_writer.render({}, "exceptions-x.json.gz"))

    def test_a_malformed_hold_is_refused(self):
        for bad in (disagrees(UUID_A.upper(), 7), disagrees(UUID_A),
                    disagrees(UUID_A, "7"), disagrees(UUID_A, 0), disagrees(UUID_A, True)):
            with self.subTest(bad=bad), self.assertRaises(LedgerError):
                holds_writer.holds([bad])

    def test_check_reports_a_stale_table(self):
        with tempfile.TemporaryDirectory() as temp:
            ledger = Path(temp) / "exceptions-2099-01-01.json.gz"
            output = Path(temp) / "holds.swift"
            write_ledger(ledger, [disagrees(UUID_A, 7)])
            arguments = ["--ledger", str(ledger), "--output", str(output)]
            self.assertEqual(holds_writer.main(arguments + ["--check"]), 1)
            self.assertEqual(holds_writer.main(arguments), 0)
            self.assertEqual(holds_writer.main(arguments + ["--check"]), 0)
            self.assertIn(UUID_A, output.read_text())

    def test_checked_in_table_matches_the_newest_checked_in_ledger(self):
        ledger = holds_writer.latest_ledger(REPO / holds_writer.DEFAULT_LEDGER_DIR)
        self.assertEqual(holds_writer.main(["--ledger", str(ledger), "--check",
                                            "--output", str(REPO / holds_writer.DEFAULT_OUTPUT)]), 0)


if __name__ == "__main__":
    unittest.main()
