import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import catalog_exceptions
from reconcile_yugioh_approved_batch import APPROVAL, pinned_bytes, reconcile


class ApprovedBatchTests(unittest.TestCase):
    def setUp(self):
        self.approval = json.loads(APPROVAL.read_bytes())
        self.closed = [
            catalog_exceptions.row("yugioh", code.split("-")[0], code, reason)
            for codes in self.approval["closureRules"].values()
            for code, reasons in codes.items()
            for reason in reasons
        ]
        self.deferred = [
            catalog_exceptions.row("yugioh", code.split("-")[0], code, "rarityShortfall", evidence={"proof": code})
            for codes in self.approval["storageDeferrals"].values() for code in codes
        ]
        self.deferred += [
            {**entry, "reason": "printingCorrespondenceGap"} for entry in self.deferred[:56]
        ]
        self.other = [
            catalog_exceptions.row("yugioh", "TEST", f"TEST-{i}", "unreviewedCorrespondence")
            for i in range(761)
        ]
        self.rows = self.closed + self.deferred + self.other
        self.seed = {
            "incompleteCodes": sorted({row["identity"] for row in self.closed}),
            "autoEligibleCodes": [f"AUTO-{i}" for i in range(720)],
        }

    def test_pinned_rules_and_reason_counts(self):
        self.assertEqual(
            {name: sum(map(len, codes.values())) for name, codes in self.approval["closureRules"].items()},
            {"Australian checklist": 226, "L26D flags": 18, "LON and LOD Short Print": 20,
             "WCPP Reprint": 30, "WP11 debut": 16, "Parallel foil label": 126, "Gold Rare label": 34},
        )
        self.assertTrue({"L26D-ENX20", "L26D-ENX21", "L26D-ENX24", "LOD-050", "MF03-EN008"}
                        .isdisjoint(self.seed["incompleteCodes"]))
        remaining, closed = reconcile(self.rows, self.seed, self.approval)
        self.assertEqual(sum(closed.values()), 470)
        self.assertEqual(len(remaining), 874)
        self.assertEqual(remaining[113:], self.other)
        for original, deferred in zip(self.deferred, remaining[:113], strict=True):
            self.assertEqual(deferred["identity"], original["identity"])
            self.assertEqual(deferred["reason"], original["reason"])
            self.assertEqual(deferred["evidence"]["proof"], original["evidence"]["proof"])
            self.assertEqual(deferred["evidence"]["storageDeferral"]["status"], "deferredUntilAfterLaunch")

    def test_unapproved_reason_cannot_disappear(self):
        self.rows[-1] = {**self.closed[0], "reason": "nameMismatch"}
        with self.assertRaisesRegex(ValueError, "unapproved reason"):
            reconcile(self.rows, self.seed, self.approval)

    def test_source_hash_drift_stops_the_replay(self):
        with TemporaryDirectory() as tmp:
            changed = Path(tmp) / "capture.json"
            changed.write_text("{}")
            with self.assertRaisesRegex(ValueError, "Approved input changed"):
                pinned_bytes(changed, "0" * 64)
