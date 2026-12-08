#!/usr/bin/env python3
"""The Pokémon v2 layout carries every v1 input unchanged (completion plan C3)."""

from __future__ import annotations

import copy
from pathlib import Path
import sys
import tempfile
import unittest
import zlib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from catalog_sharding import canonical_bytes, encode_url, sha256_hex, verify_sharded_tree  # noqa: E402
import pokemon_catalog_v2 as pk  # noqa: E402


def envelope(payload):
    return canonical_bytes({"keyID": "pokemon-production-fixture", "payload": encode_url(canonical_bytes(payload)),
                            "signature": encode_url(bytes(64))})


class PokemonCatalogV2Tests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.inputs = pk.read_inputs(ROOT)
        cls.manifest, cls.shards = pk.build_pokemon_v2(cls.inputs)

    def assertReassembles(self, inputs, manifest, shards):
        self.assertEqual(canonical_bytes(pk.assemble(manifest, shards)), canonical_bytes(pk.expected(inputs)))

    def test_the_bundled_inputs_reassemble_exactly(self):
        self.assertReassembles(self.inputs, self.manifest, self.shards)
        self.assertEqual(self.manifest["legacyV1AnchorSHA256"], sha256_hex(self.inputs["envelope"]))
        summary = self.manifest["summary"]
        self.assertEqual(summary["checklistSets"], len(self.inputs["checklist"]["entries"]))
        self.assertEqual(summary["printings"], sum(len(rows) for rows in self.inputs["resources"].values()))
        self.assertEqual(summary["signedSets"], len(pk.release_payload(self.inputs["envelope"])["sets"]))

    def test_the_layout_is_deterministic(self):
        again, _ = pk.build_pokemon_v2(self.inputs)
        self.assertEqual(again, self.manifest)

    def test_published_order_survives_the_round_trip(self):
        inputs = copy.deepcopy(self.inputs)
        inputs["checklist"]["entries"].reverse()
        manifest, shards = pk.build_pokemon_v2(inputs)
        assembled = pk.assemble(manifest, shards)
        self.assertEqual([row["resource"] for row in assembled["checklist"]["entries"]],
                         [row["resource"] for row in inputs["checklist"]["entries"]])

    def test_a_one_set_change_rewrites_only_that_set(self):
        inputs = copy.deepcopy(self.inputs)
        entry = inputs["checklist"]["entries"][0]
        rows = inputs["resources"][entry["resource"]]
        rows[0] = {**rows[0], "name": rows[0]["name"] + " (changed)"}
        manifest, shards = pk.build_pokemon_v2(inputs)
        before = {row["id"]: row["sha256"] for row in self.manifest["shards"]}
        after = {row["id"]: row["sha256"] for row in manifest["shards"]}
        self.assertEqual([sid for sid in after if after[sid] != before[sid]], [f"set:{entry['providerID']}"])
        self.assertReassembles(inputs, manifest, shards)

    def test_finish_evidence_and_rarities_are_carried(self):
        assembled = pk.assemble(self.manifest, self.shards)
        for name in pk.FINISH_FILES:
            self.assertEqual(canonical_bytes(assembled["finish"][name]), canonical_bytes(self.inputs["finish"][name]))
        self.assertEqual(assembled["snapshot"]["cardRarities"], self.inputs["snapshot"]["cardRarities"])

    def test_mismatched_or_missing_inputs_are_refused(self):
        broken = copy.deepcopy(self.inputs)
        broken["snapshot"]["checklists"].pop(next(iter(broken["snapshot"]["checklists"])))
        with self.assertRaisesRegex(ValueError, "checklists do not match"):
            pk.build_pokemon_v2(broken)
        broken = copy.deepcopy(self.inputs)
        broken["resources"].pop(next(iter(broken["resources"])))
        with self.assertRaisesRegex(ValueError, "resources"):
            pk.build_pokemon_v2(broken)
        broken = copy.deepcopy(self.inputs)
        broken["finish"].pop("finish-coverage.json")
        with self.assertRaisesRegex(ValueError, "finish evidence"):
            pk.build_pokemon_v2(broken)

    def test_check_writes_a_verified_unsigned_tree(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.assertEqual(pk.main(["check", "--repo", str(ROOT), "--output-dir", str(root)]), 0)
            manifest, shards = verify_sharded_tree(root)
            self.assertEqual(manifest, self.manifest)
            self.assertReassembles(self.inputs, manifest,
                                   {entry["path"]: shards[entry["id"]] for entry in manifest["shards"]})
            self.assertFalse((root / "pokemon/v2/current.json").exists())


    def test_bundle_seed_retains_the_manifest_and_every_shard(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "PokemonCatalogV2Seed"
            self.assertEqual(pk.main(["bundle-seed", "--repo", str(ROOT), "--output-dir", str(root)]), 0)
            self.assertEqual((root / "manifest.json").read_bytes(), canonical_bytes(self.manifest))
            for path, raw in self.shards.items():
                self.assertEqual(zlib.decompress((root / (path + ".deflate")).read_bytes(), -zlib.MAX_WBITS), raw)
            (root / "stray.txt").write_text("x")
            with self.assertRaises(ValueError):
                pk.main(["bundle-seed", "--repo", str(ROOT), "--output-dir", str(root)])

    def test_refreshed_seed_rebuilds_the_approved_inputs_and_preserves_the_envelope(self):
        manifest, _ = pk.build_pokemon_v2(self.inputs, revision=1, status="approved", review_id="fixture",
                                          checkpoint_base_sha256=sha256_hex(canonical_bytes(self.manifest)))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            hosted = root / "hosted-manifest.json"
            hosted.write_bytes(envelope(manifest))
            output = root / "PokemonCatalogV2Seed"
            args = ["bundle-seed", "--repo", str(ROOT), "--output-dir", str(output), "--hosted-manifest", str(hosted)]
            self.assertEqual(pk.main(args), 0)
            self.assertEqual((output / "manifest.json").read_bytes(), hosted.read_bytes())
            hosted.write_bytes(envelope({**manifest, "generation": "different-review"}))
            with self.assertRaises(SystemExit):
                pk.main(args)
            self.assertEqual((output / "manifest.json").read_bytes(), envelope(manifest))

    def test_candidate_is_the_approved_revision_1_anchored_to_the_bundled_seed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.assertEqual(pk.main(["candidate", "--repo", str(ROOT), "--output-dir", str(root),
                                      "--review-id", "pokemon-v2-genesis-test"]), 0)
            manifest, shards = verify_sharded_tree(root)
            self.assertEqual((manifest["status"], manifest["revision"], manifest["reviewID"]),
                             ("approved", 1, "pokemon-v2-genesis-test"))
            self.assertEqual(manifest["checkpointBaseSHA256"], sha256_hex(canonical_bytes(self.manifest)))
            self.assertEqual(manifest["legacyV1AnchorSHA256"], sha256_hex(self.inputs["envelope"]))
            self.assertEqual(manifest["shards"], self.manifest["shards"])
            self.assertReassembles(self.inputs, manifest,
                                   {entry["path"]: shards[entry["id"]] for entry in manifest["shards"]})
            with self.assertRaises(SystemExit):
                pk.main(["candidate", "--repo", str(ROOT), "--output-dir", str(root)])

    def test_staged_release_must_match_its_pointer(self):
        manifest, shards = pk.build_pokemon_v2(self.inputs, revision=1, status="approved", review_id="fixture")
        with tempfile.TemporaryDirectory() as directory:
            site = Path(directory)
            from catalog_sharding import write_sharded_tree
            path = write_sharded_tree(site, manifest=manifest, shard_bytes_by_path=shards)
            raw = path.read_bytes()
            digest = sha256_hex(raw)
            pointer = {"manifestPath": f"pokemon/v2/manifests/{digest}.json", "manifestSHA256": digest,
                       "manifestBytes": len(raw), "revision": 1}
            assembled, manifest_bytes = pk.load_staged_release(site, pointer)
            self.assertEqual(manifest_bytes, raw)
            self.assertEqual(canonical_bytes(assembled), canonical_bytes(pk.expected(self.inputs)))
            for bad in ({"revision": 2}, {"manifestBytes": len(raw) + 1}, {"manifestPath": "magic/v2/x.json"}):
                with self.assertRaises(ValueError):
                    pk.load_staged_release(site, {**pointer, **bad})


if __name__ == "__main__":
    unittest.main()
