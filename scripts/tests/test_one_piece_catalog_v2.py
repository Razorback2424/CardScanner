#!/usr/bin/env python3
"""The One Piece v2 layout carries every v1 record unchanged (completion plan C2)."""

from __future__ import annotations

import copy
import json
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from catalog_sharding import canonical_bytes, encode_url, sha256_hex, verify_sharded_tree  # noqa: E402
import one_piece_catalog_v2 as op  # noqa: E402

SEED = ROOT / "TradingCardScanner/OnePieceCatalogSeed/one-piece-catalog-release.json"


def envelope(payload):
    return canonical_bytes({"keyID": "one-piece-production-fixture", "payload": encode_url(canonical_bytes(payload)),
                            "signature": encode_url(bytes(64))})


class OnePieceCatalogV2Tests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.raw = SEED.read_bytes()
        cls.payload = op.v1_payload(cls.raw)
        cls.manifest, cls.shards = op.build_one_piece_v2(cls.raw)

    def test_the_bundled_release_reassembles_exactly(self):
        self.assertEqual(canonical_bytes(op.assemble(self.manifest, self.shards)), canonical_bytes(self.payload))
        self.assertEqual(self.manifest["legacyV1AnchorSHA256"], sha256_hex(self.raw))
        self.assertEqual(self.manifest["summary"]["printings"], len(self.payload["registry"]["printings"]))

    def test_the_layout_is_deterministic(self):
        again, _ = op.build_one_piece_v2(self.raw)
        self.assertEqual(again, self.manifest)

    def test_check_writes_a_verified_unsigned_tree(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.assertEqual(op.main(["check", "--release", str(SEED), "--output-dir", str(root)]), 0)
            manifest, shards = verify_sharded_tree(root)
            self.assertEqual(manifest, self.manifest)
            assembled = op.assemble(manifest, {entry["path"]: shards[entry["id"]] for entry in manifest["shards"]})
            self.assertEqual(canonical_bytes(assembled), canonical_bytes(self.payload))
            self.assertFalse((root / "one-piece/v2/current.json").exists())

    def test_a_changed_printing_rewrites_only_its_set_shard(self):
        payload = copy.deepcopy(self.payload)
        printing = next(row for row in payload["registry"]["printings"] if op.card_set(row["canonicalCardID"]) == "OP06")
        printing["marketMappings"] = [*printing["marketMappings"], {"fixture": True}]
        changed, _ = op.build_one_piece_v2(envelope(payload))
        before = {entry["id"]: entry["sha256"] for entry in self.manifest["shards"]}
        after = {entry["id"]: entry["sha256"] for entry in changed["shards"]}
        self.assertEqual(sorted(sid for sid in after if after[sid] != before.get(sid)), ["set:OP06"])

    def test_unsorted_records_are_refused(self):
        payload = copy.deepcopy(self.payload)
        payload["registry"]["printings"].reverse()
        with self.assertRaisesRegex(ValueError, "sorted by id"):
            op.build_one_piece_v2(envelope(payload))


if __name__ == "__main__":
    unittest.main()
