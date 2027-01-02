import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from audit_market_drift import compare, read_capture


def capture(root, products, lanes, group=7):
    root.mkdir()
    rows = [{"productId": pid, "groupId": group, "name": name,
             "extendedData": [{"name": "Number", "value": number}] if number else []}
            for pid, name, number in products]
    prices = [{"productId": pid, "subTypeName": lane} for pid, names in lanes.items() for lane in names]
    for kind, results in (("products", rows), ("prices", prices)):
        (root / f"71-{group}-{kind}.json").write_text(json.dumps({"success": True, "errors": [], "results": results}))
    return read_capture(root)


class MarketDriftTests(unittest.TestCase):
    def test_reports_changes_a_ledger_cannot_count(self):
        with TemporaryDirectory() as tmp:
            before = capture(Path(tmp) / "a", [(1, "Lilo", "25"), (2, "Mewtwo", "99"), (3, "Gone", "3"), (4, "Box", "")],
                             {1: ["Holofoil"], 2: ["Holofoil"]})
            after = capture(Path(tmp) / "b", [(1, "Lilo (Gift Box Promo)", "25"), (2, "Mewtwo", "99"), (5, "New", "5"),
                                              (6, "Case", "")], {1: ["Holofoil"], 2: ["Normal"]})
        self.assertEqual([(row["kind"], row["productID"]) for row in compare(before, after)],
                         [("renamed", 1), ("laneLost", 2), ("laneGained", 2), ("removed", 3), ("added", 5)])
        self.assertEqual(compare(before, before), [])

    def test_uncaptured_group_is_not_reported_as_removed(self):
        with TemporaryDirectory() as tmp:
            before = capture(Path(tmp) / "a", [(1, "Lilo", "25")], {})
            after = capture(Path(tmp) / "b", [(9, "Other", "1")], {}, group=8)
            (Path(tmp) / "empty").mkdir()
            with self.assertRaisesRegex(ValueError, "No TCGCSV product files"):
                read_capture(Path(tmp) / "empty")
        self.assertEqual([(row["kind"], row["detail"]) for row in compare(before, after)], [("added", "new group")])


if __name__ == "__main__":
    unittest.main()
