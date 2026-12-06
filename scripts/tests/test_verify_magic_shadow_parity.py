import gzip
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

SCRIPTS_DIR = Path(__file__).resolve().parents[1]
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

from build_magic_catalog import build_magic_v2
from catalog_sharding import canonical_bytes, write_sharded_tree
from verify_magic_shadow_parity import main, verify_tree_shadow_parity


def _source_fixture(root: Path):
    sets_doc = {
        "object": "list",
        "has_more": False,
        "data": [
            {"object": "set", "id": "10000000-0000-4000-8000-000000000001", "code": "lea",
             "name": "Limited Edition Alpha", "set_type": "core", "released_at": "1993-08-05",
             "card_count": 1, "printed_size": 295, "digital": False},
            {"object": "set", "id": "10000000-0000-4000-8000-000000000002", "code": "tlea",
             "name": "Alpha Tokens", "set_type": "token", "released_at": "1993-08-05",
             "card_count": 1, "parent_set_code": "lea", "digital": False},
        ],
    }
    cards = [
        {
            "object": "card",
            "id": "b0faa7f2-b547-42c4-a810-839da50dadfe",
            "oracle_id": "5089ec1a-f881-4d55-af14-5d996171203b",
            "name": "Black Lotus",
            "set": "lea",
            "set_id": "10000000-0000-4000-8000-000000000001",
            "collector_number": "232",
            "lang": "en",
            "digital": False,
            "games": ["paper"],
            "layout": "normal",
            "rarity": "rare",
            "frame": "1993",
            "variation": False,
            "finishes": ["nonfoil"],
            "released_at": "1993-08-05",
            "oversized": False,
        },
        {
            "object": "card",
            "id": "20000000-0000-4000-8000-000000000002",
            "oracle_id": "20000000-0000-4000-8000-000000000099",
            "name": "Goblin",
            "set": "tlea",
            "set_id": "10000000-0000-4000-8000-000000000002",
            "collector_number": "001",
            "lang": "en",
            "digital": False,
            "games": ["paper"],
            "layout": "token",
            "rarity": "common",
            "frame": "1993",
            "variation": False,
            "finishes": ["nonfoil"],
            "released_at": "1993-08-05",
            "oversized": False,
        },
    ]
    migrations_doc = {"object": "list", "has_more": False, "data": []}
    sets_bytes = canonical_bytes(sets_doc)
    migrations_bytes = canonical_bytes(migrations_doc)
    bulk_bytes = gzip.compress(b"\n".join(canonical_bytes(c) for c in cards) + b"\n", mtime=0)
    (root / "sets.json").write_bytes(sets_bytes)
    (root / "migrations.json").write_bytes(migrations_bytes)
    (root / "default-cards.jsonl.gz").write_bytes(bulk_bytes)
    receipt = {
        "updated_at": "2026-12-05T10:06:31.469Z",
        "sha256": {
            "sets.json": hashlib.sha256(sets_bytes).hexdigest(),
            "migrations.json": hashlib.sha256(migrations_bytes).hexdigest(),
            "default-cards.jsonl.gz": hashlib.sha256(bulk_bytes).hexdigest(),
        },
    }
    (root / "receipt.json").write_bytes(canonical_bytes(receipt))
    descriptors = [
        {
            "scryfallSetID": "10000000-0000-4000-8000-000000000001",
            "code": "LEA",
            "displayName": "Limited Edition Alpha",
            "releaseDate": "1993-08-05",
            "setType": "core",
            "printedSize": 295,
            "cardCount": 1,
            "scanEnabled": True,
            "browseEnabled": True,
        },
        {
            "scryfallSetID": "10000000-0000-4000-8000-000000000002",
            "code": "TLEA",
            "displayName": "Alpha Tokens",
            "releaseDate": "1993-08-05",
            "setType": "token",
            "cardCount": 1,
            "parentSetCode": "LEA",
            "routingKind": "token",
            "scanEnabled": False,
            "browseEnabled": False,
        },
    ]
    return descriptors


class MagicShadowParityTests(unittest.TestCase):
    def test_source_to_tree_shadow_parity_passes_and_detects_missing_printing(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            source = base / "source"
            source.mkdir()
            descriptors = _source_fixture(source)
            desc_path = base / "descriptors.json"
            desc_path.write_bytes(canonical_bytes(descriptors))
            manifest, shards, _ = build_magic_v2(source, descriptors, {}, revision=1)
            tree = base / "tree"
            tree.mkdir()
            write_sharded_tree(tree, manifest=manifest, shard_bytes_by_path=shards,
                               write_immutable_manifest=False)
            report_path = base / "report.json"
            rc = main([
                "--tree", str(tree), "--source", str(source),
                "--descriptors", str(desc_path), "--output", str(report_path),
            ])
            self.assertEqual(rc, 0)
            report = json.loads(report_path.read_bytes())
            self.assertEqual(report["browseSets"], 1)
            self.assertEqual(report["scannerSets"], 1)
            self.assertEqual(report["routedChildSets"], 1)
            self.assertEqual(report["browsePrintingsChecked"], 1)
            self.assertEqual(report["scanPrintingsChecked"], 2)
            self.assertEqual(sum(report["mismatchCounts"].values()), 0)

            # Removing a printing from the assembled dict must fail browse & scan parity.
            assembled = {
                "sets": {d["code"].lower(): d for d in descriptors},
                "printings": {},
                "families": {},
            }
            broken = verify_tree_shadow_parity(assembled, source=source, descriptors=descriptors)
            self.assertEqual(broken["mismatchCounts"]["browse"], 1)
            self.assertEqual(broken["mismatchCounts"]["scan"], 2)


if __name__ == "__main__":
    unittest.main()
