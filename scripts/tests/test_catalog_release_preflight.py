import base64
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import catalog_release_preflight as preflight

MIB = 1024 * 1024


class PreflightTests(unittest.TestCase):
    def test_a_future_dated_one_piece_payload_is_refused_before_signing(self):
        from datetime import datetime, timezone
        now = datetime(2026, 12, 7, 14, 49, tzinfo=timezone.utc)
        with tempfile.TemporaryDirectory() as temp:
            payload = Path(temp) / "candidate.json"
            payload.write_text(json.dumps({"generatedAt": "2026-12-07T18:00:00Z"}))
            self.assertIn("in the future", preflight.future_dated(payload, now))
            payload.write_text(json.dumps({"generatedAt": "2026-12-07T14:53:00Z"}))
            self.assertIsNone(preflight.future_dated(payload, now))
            payload.write_text(json.dumps({"generatedAt": "2026-12-02T22:00:00Z"}))
            self.assertIsNone(preflight.future_dated(payload, now))

    def test_budgets_come_from_the_swift_readers(self):
        self.assertEqual(preflight.budget("one-piece", "payload"), 40 * MIB)
        self.assertEqual(preflight.budget("one-piece", "envelope"), 64 * MIB)
        self.assertEqual(preflight.budget("pokemon", "payload"), 24 * MIB)
        self.assertEqual(preflight.budget("lorcana", "manifest"), 16 * MIB)
        self.assertEqual(preflight.budget("yugioh", "envelope"), 65 * MIB)
        self.assertEqual(preflight.budget("yugioh-v2", "pointer"), 16 * 1024)
        self.assertEqual(preflight.budget("yugioh-v2", "manifest"), 4 * MIB)
        self.assertEqual(preflight.budget("yugioh-v2", "shard"), 8 * MIB)
        self.assertEqual(preflight.budget("yugioh-v2", "total"), 64 * MIB)
        with self.assertRaises(preflight.PreflightError):
            preflight.budget("pokemon", "envelope")

    def test_magic_v2_budgets_match_the_swift_limits_switch(self):
        import re
        text = (preflight.ROOT / "TradingCardScanner/Services/CatalogChannelWire.swift").read_text()
        block = re.search(r'case "magic":\s*return CatalogV2Limits\((.*?)\)\n', text, re.DOTALL).group(1)
        swift = {name: eval(value.replace("_", "")) for name, value in
                 re.findall(r"(\w+): ([\d_ *]+)", block)}
        self.assertEqual(swift, {"maximumManifestBytes": 8 * MIB, "maximumShardBytes": 16 * MIB,
                                 "maximumTotalCatalogBytes": 256 * MIB})
        self.assertEqual(preflight.budget("magic-v2", "manifest"), swift["maximumManifestBytes"])
        self.assertEqual(preflight.budget("magic-v2", "shard"), swift["maximumShardBytes"])
        self.assertEqual(preflight.budget("magic-v2", "total"), swift["maximumTotalCatalogBytes"])
        self.assertEqual(preflight.budget("magic-v2", "pointer"), 16 * 1024)
        with self.assertRaises(preflight.PreflightError):
            preflight.budget("magic-v2", "payload")

    def test_pokemon_v2_budgets_match_the_swift_limits_switch(self):
        import re
        text = (preflight.ROOT / "TradingCardScanner/Services/CatalogChannelWire.swift").read_text()
        block = re.search(r'case "pokemon":\s*return CatalogV2Limits\((.*?)\)\n', text, re.DOTALL).group(1)
        self.assertEqual({name: eval(value.replace("_", "")) for name, value in re.findall(r"(\w+): ([\d_ *]+)", block)},
                         {"maximumTotalCatalogBytes": 128 * MIB})
        self.assertEqual(preflight.budget("pokemon-v2", "total"), 128 * MIB)
        # The shared channel defaults apply to the limits the switch leaves unset.
        self.assertEqual(preflight.budget("pokemon-v2", "shard"), 8 * MIB)
        self.assertEqual(preflight.budget("pokemon-v2", "manifest"), 4 * MIB)

    def test_one_piece_v2_budgets_match_the_swift_limits_switch(self):
        import re
        text = (preflight.ROOT / "TradingCardScanner/Services/CatalogChannelWire.swift").read_text()
        block = re.search(r'case "one-piece":\s*return CatalogV2Limits\((.*?)\)\n', text, re.DOTALL).group(1)
        swift = {name: eval(value.replace("_", "")) for name, value in re.findall(r"(\w+): ([\d_ *]+)", block)}
        self.assertEqual(swift, {"maximumShardBytes": 16 * MIB, "maximumTotalCatalogBytes": 128 * MIB})
        self.assertEqual(preflight.budget("one-piece-v2", "shard"), swift["maximumShardBytes"])
        self.assertEqual(preflight.budget("one-piece-v2", "total"), swift["maximumTotalCatalogBytes"])
        self.assertEqual(preflight.budget("one-piece-v2", "manifest"), 4 * MIB)
        self.assertEqual(preflight.budget("one-piece-v2", "pointer"), 16 * 1024)

    def test_tree_check_reports_manifest_largest_shard_and_total(self):
        with tempfile.TemporaryDirectory() as directory:
            tree = Path(directory)
            (tree / "manifest.json").write_text(json.dumps({"shards": [{"bytes": 15 * MIB}, {"bytes": 2}]}))
            self.assertEqual(preflight.main(["--game", "magic-v2", "--tree", str(tree)]), 0)
            (tree / "manifest.json").write_text(json.dumps({"shards": [{"bytes": 16 * MIB}]}))
            self.assertEqual(preflight.main(["--game", "magic-v2", "--tree", str(tree)]), 1)
        with tempfile.TemporaryDirectory() as directory:
            tree = Path(directory)
            manifest_dir = tree / "one-piece" / "v2" / "manifests"
            manifest_dir.mkdir(parents=True)
            (manifest_dir / ("a" * 64 + ".json")).write_text(
                json.dumps({"shards": [{"bytes": 4 * MIB}, {"bytes": 100}]}))
            self.assertEqual(preflight.main(["--game", "one-piece-v2", "--tree", str(tree)]), 0)

    def test_parses_underscored_and_unspaced_factors(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            relative, name = preflight.BUDGET_SOURCES["pokemon"]["payload"]
            (root / relative).parent.mkdir(parents=True)
            (root / relative).write_text(f"    public static let {name} = 3*1_024 * 1024\n")
            self.assertEqual(preflight.budget("pokemon", "payload", root), 3 * MIB)

    def test_status_is_ok_near_or_over(self):
        limit = preflight.budget("pokemon", "payload")
        self.assertEqual(preflight.check("pokemon", "payload", limit // 2, 0.05)["status"], "ok")
        self.assertEqual(preflight.check("pokemon", "payload", limit - 1, 0.05)["status"], "near")
        self.assertEqual(preflight.check("pokemon", "payload", limit + 1, 0.05)["status"], "over")
        self.assertEqual(preflight.check("pokemon", "payload", limit - 1, 0.0)["status"], "ok")

    def test_envelope_check_also_bounds_the_decoded_payload(self):
        with tempfile.TemporaryDirectory() as directory:
            envelope = Path(directory, "release-envelope.json")
            payload = b"x" * 1000
            encoded = base64.urlsafe_b64encode(payload).decode().rstrip("=")
            envelope.write_text(json.dumps({"keyID": "one-piece-test", "payload": encoded, "signature": "s"}))
            self.assertEqual(preflight.envelope_payload_bytes(envelope), 1000)
            self.assertEqual(preflight.main(["--game", "one-piece", "--envelope", str(envelope)]), 0)

    def test_cli_fails_an_over_budget_candidate(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            relative, name = preflight.BUDGET_SOURCES["pokemon"]["payload"]
            (root / relative).parent.mkdir(parents=True)
            (root / relative).write_text(f"static let {name} = 1_000\n")
            small, large = root / "small.json", root / "large.json"
            small.write_bytes(b"{}" * 100)
            large.write_bytes(b"{}" * 600)
            self.assertEqual(preflight.main(["--game", "pokemon", "--payload", str(small), "--root", str(root)]), 0)
            self.assertEqual(preflight.main(["--game", "pokemon", "--payload", str(large), "--root", str(root)]), 1)
            self.assertEqual(preflight.main(["--game", "pokemon", "--envelope", str(small), "--root", str(root)]), 2)


if __name__ == "__main__":
    unittest.main()
