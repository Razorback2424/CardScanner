import json
from datetime import datetime, timezone
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import audit_pokemon_unpriced_printings as audit  # noqa: E402

NOW = datetime(2026, 12, 16, tzinfo=timezone.utc)


def lane(price=1.0):
    return {"productId": 1, "marketPrice": price}


class UnpricedPrintingsTests(unittest.TestCase):
    def tree(self, root: Path, coverage: dict, mappings=(), extra_files=None) -> Path:
        tree = root / "tree"
        (tree / "shards").mkdir(parents=True)
        files = {"finish-coverage.json": json.dumps({"schemaVersion": 1, "sets": coverage})}
        files.update({name: json.dumps(value) for name, value in (extra_files or {}).items()})
        (tree / "shards/evidence.json").write_text(json.dumps({"files": files, "marketMappings": list(mappings)}))
        checklist = [{"providerID": "bw11-RC7", "name": "Pikachu", "collectorNumber": "RC7"}]
        (tree / "shards/bw11.json").write_text(json.dumps({"checklistFiles": {"sets/x.json": json.dumps(checklist)}}))
        (tree / "manifest.json").write_text(json.dumps({"shards": [
            {"id": "finish-evidence", "kind": "supplement", "path": "shards/evidence.json"},
            {"id": "set:bw11", "kind": "set", "partitionKey": "bw11", "path": "shards/bw11.json"},
        ]}))
        return tree

    def cache(self, root: Path, details: dict) -> Path:
        cache = root / "cache"
        cache.mkdir()
        for card_id, pricing in details.items():
            body = {"id": card_id, "pricing": {"tcgplayer": pricing}} if pricing is not None else {"id": card_id}
            (cache / f"{card_id}.json").write_text(json.dumps(body))
        return cache

    def test_each_price_path_is_classified(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            coverage = {"bw11": {"cards": {
                "bw11-1": ["normal", "reverse"], "bw11-2": ["holo"], "bw11-3": ["normal"],
                "bw11-RC7": ["holo"], "bw11-4": ["pokemonStamp|holo|gamestop|"],
            }}}
            mappings = [{"cardID": "bw11-1", "variantID": "reverse"}]
            tree = self.tree(root, coverage, mappings)
            cache = self.cache(root, {
                "bw11-1": {"updated": "2026-12-16T01:00:00Z", "normal": lane()},
                "bw11-2": {"updated": "2026-10-01T00:00:00Z", "holofoil": lane()},
                "bw11-3": {"updated": "2026-12-16T01:00:00Z", "reverse-holofoil": lane()},
                "bw11-RC7": None,
            })
            report = audit.audit(tree, cache, offline=True, now=NOW)
        self.assertEqual(report["totals"], {"reviewedProduct": 1, "tcgdexCurrent": 1, "tcgdexStale": 1, "noPrice": 3})
        unpriced = {(row["cardID"], row["finish"]): row for row in report["unpriced"]}
        self.assertEqual(unpriced["bw11-2", "holo"]["status"], "tcgdexStale")
        self.assertEqual(unpriced["bw11-3", "normal"]["reason"], "TCGdex has no normal market price")
        self.assertEqual(unpriced["bw11-RC7", "holo"]["reason"], "TCGdex has no TCGplayer pricing for this card")
        self.assertEqual(unpriced["bw11-RC7", "holo"]["name"], "Pikachu")
        self.assertEqual(unpriced["bw11-4", "pokemonStamp|holo|gamestop|"]["reason"],
                         "special finish without a reviewed binding")

    def test_auxiliary_reviewed_products_count_as_bound(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            coverage = {"bw11": {"cards": {"bw11-5": ["normal"], "bw11-6": ["pokemonStamp|cosmos|x|"]}}}
            extra = {
                "pokemon-deck-exclusive-normals.json": {"entries": [{"cardID": "bw11-5", "printing": "Normal"}]},
                "pokemon-prize-pack-printings.json": {"entries": [{"cardID": "bw11-6", "variantID": "pokemonStamp|cosmos|x|"}]},
            }
            report = audit.audit(self.tree(root, coverage, extra_files=extra), self.cache(root, {}), offline=True, now=NOW)
        self.assertEqual(report["totals"]["reviewedProduct"], 2)
        self.assertEqual(report["unpriced"], [])

    def test_offline_needs_a_cached_response_and_sets_must_be_certified(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tree = self.tree(root, {"bw11": {"cards": {"bw11-1": ["normal"]}}})
            cache = self.cache(root, {})
            with self.assertRaises(FileNotFoundError):
                audit.audit(tree, cache, offline=True, now=NOW)
            with self.assertRaises(ValueError):
                audit.audit(tree, cache, offline=True, now=NOW, sets=["xy1"])

    def test_a_cached_response_for_another_card_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tree = self.tree(root, {"bw11": {"cards": {"bw11-1": ["normal"]}}})
            cache = root / "cache"
            cache.mkdir()
            (cache / "bw11-1.json").write_text(json.dumps({"id": "bw11-2"}))
            with self.assertRaises(ValueError):
                audit.audit(tree, cache, offline=True, now=NOW)


if __name__ == "__main__":
    unittest.main()
