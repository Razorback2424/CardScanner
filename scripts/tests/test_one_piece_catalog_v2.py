#!/usr/bin/env python3
"""The One Piece v2 layout carries every v1 record unchanged (completion plan C2)."""

from __future__ import annotations

import base64
import copy
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import zlib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from catalog_sharding import (build_pointer_payload, canonical_bytes, encode_url, sha256_hex,  # noqa: E402
                              verify_sharded_tree, write_sharded_tree)
import market_price_feeds as feeds  # noqa: E402
import one_piece_catalog_v2 as op  # noqa: E402
import publish_catalog as publication  # noqa: E402
import r2_catalog_publish as r2  # noqa: E402
from test_market_price_feeds import fixture_envelope, fixture_keys  # noqa: E402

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

    def test_bundle_seed_retains_the_manifest_and_every_shard(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "OnePieceCatalogV2Seed"
            self.assertEqual(op.main(["bundle-seed", "--release", str(SEED), "--output-dir", str(root)]), 0)
            self.assertEqual((root / "manifest.json").read_bytes(), canonical_bytes(self.manifest))
            for path, raw in self.shards.items():
                self.assertEqual(zlib.decompress((root / (path + ".deflate")).read_bytes(), -zlib.MAX_WBITS), raw)

    def test_refreshed_seed_rebuilds_the_approved_payload_and_preserves_the_envelope(self):
        manifest, _ = op.build_one_piece_v2(self.raw, revision=1, status="approved", review_id="fixture",
                                           checkpoint_base_sha256=sha256_hex(canonical_bytes(self.manifest)))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            hosted = root / "hosted-manifest.json"
            hosted.write_bytes(envelope(manifest))
            output = root / "OnePieceCatalogV2Seed"
            args = ["bundle-seed", "--release", str(SEED), "--output-dir", str(output), "--hosted-manifest", str(hosted)]
            self.assertEqual(op.main(args), 0)
            self.assertEqual((output / "manifest.json").read_bytes(), hosted.read_bytes())
            hosted.write_bytes(envelope({**manifest, "generation": "different-review"}))
            with self.assertRaises(SystemExit):
                op.main(args)
            self.assertEqual((output / "manifest.json").read_bytes(), envelope(manifest))

    def test_reviewed_v2_scope_survives_the_shared_publication_package(self):
        manifest, shards = op.build_one_piece_v2(self.raw, revision=1, status="approved", review_id="fixture",
                                                checkpoint_base_sha256=sha256_hex(canonical_bytes(self.manifest)))
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            site = root / "site"
            write_sharded_tree(site, manifest=manifest, shard_bytes_by_path=shards)
            key_id = "one-piece-production-fixture"
            signed_manifest = fixture_envelope(manifest, key_id=key_id)
            manifest_digest = sha256_hex(signed_manifest)
            namespace = "one-piece/v2"
            relative = f"{namespace}/manifests/{manifest_digest}.json"
            (site / relative).write_bytes(signed_manifest)
            pointer = fixture_envelope(build_pointer_payload(manifest=manifest, manifest_envelope_bytes=signed_manifest,
                                                             published_at=manifest["capturedAt"]), key_id=key_id)
            (site / namespace / "current.json").write_bytes(pointer)
            feeds.write_catalog_scopes(ROOT, site, "one-piece", namespace=namespace)
            scope = (site / namespace / feeds.SCOPE_FILE).read_bytes()
            v1_scope = feeds.catalog_scope(ROOT, site, "one-piece")
            self.assertEqual(feeds.validate_catalog_scope(scope, "one-piece"),
                             feeds.validate_catalog_scope(v1_scope, "one-piece"))
            self.assertEqual(json.loads(scope)["pointerSHA256"], sha256_hex(pointer))
            self.assertEqual(json.loads(scope)["catalogSHA256"], manifest_digest)
            r2.validate_sharded_catalog_content(site, namespace)
            captured = root / "captured"
            yugioh_scope = feeds.catalog_scope(ROOT, site, "yugioh")

            def fetch(url, maximum, *, absent_ok=False):
                path = url.removeprefix(feeds.R2_ORIGIN + "/")
                if path == f"{namespace}/current.json":
                    return pointer
                if path == f"{namespace}/{feeds.SCOPE_FILE}":
                    return scope
                if path == relative:
                    return signed_manifest
                if path == f"yugioh/v1/{feeds.SCOPE_FILE}":
                    return yugioh_scope
                self.assertEqual(path, "yugioh/v1/current.json")
                self.assertTrue(absent_ok)
                return None

            with patch.object(feeds, "one_piece_v2_pinned_keys", return_value={key_id: fixture_keys()["yugioh-fixture"]}):
                feeds.capture_r2_scopes(captured, fetch, one_piece_v2=True)
                feeds.confirm_r2_scopes(captured, fetch)
            self.assertEqual((captured / namespace / feeds.SCOPE_FILE).read_bytes(), scope)
            self.assertFalse((captured / "one-piece/v1").exists())
            metadata = root / publication.METADATA
            metadata.write_bytes(r2.packed(r2.build_catalog_metadata(site, namespace, revision=1)))
            archive = root / "release.zip"
            output = root / "unpacked"
            publication.pack(publication.GAMES["one-piece"], site, metadata, archive)
            publication.unpack(publication.GAMES["one-piece"], archive, output)
            self.assertEqual((output / "site" / namespace / feeds.SCOPE_FILE).read_bytes(), scope)

    def test_candidate_is_the_approved_revision_1_anchored_to_the_bundled_seed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.assertEqual(op.main(["candidate", "--release", str(SEED), "--output-dir", str(root),
                                      "--review-id", "one-piece-v2-genesis-test"]), 0)
            manifest, shards = verify_sharded_tree(root)
            self.assertEqual(manifest["status"], "approved")
            self.assertEqual(manifest["revision"], 1)
            self.assertEqual(manifest["reviewID"], "one-piece-v2-genesis-test")
            self.assertEqual(manifest["legacyV1AnchorSHA256"], sha256_hex(self.raw))
            anchor = publication.one_piece_anchors(False)[0]
            hosted = SEED.parent / "hosted-manifest.json"
            if hosted.is_file():
                # After publication the app bundles the signed revision 1, which
                # names the same unsigned anchor; later revisions anchor to it.
                envelope = json.loads(hosted.read_bytes())
                payload = json.loads(base64.urlsafe_b64decode(envelope["payload"] + "=" * (-len(envelope["payload"]) % 4)))
                self.assertEqual(payload["checkpointBaseSHA256"], manifest["checkpointBaseSHA256"])
                self.assertEqual(payload["shards"], manifest["shards"])
                self.assertEqual(anchor, ["--bundled-anchor", sha256_hex(hosted.read_bytes())])
            else:
                # The same anchor the shared publisher verifies revision 1 against.
                self.assertEqual(["--bundled-anchor", manifest["checkpointBaseSHA256"]], anchor)
            self.assertEqual(manifest["shards"], self.manifest["shards"])
            assembled = op.assemble(manifest, {entry["path"]: shards[entry["id"]] for entry in manifest["shards"]})
            self.assertEqual(canonical_bytes(assembled), canonical_bytes(self.payload))
        with self.assertRaises(SystemExit):
            op.main(["candidate", "--release", str(SEED), "--output-dir", str(root)])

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

    def test_candidate_chains_revision_2_from_signed_parent_manifest(self):
        key_id = "one-piece-production-v2-fixture"
        pub_key = base64.b64encode(fixture_keys()["yugioh-fixture"]).decode("ascii")
        parent_manifest, _ = op.build_one_piece_v2(
            self.raw, revision=1, status="approved", review_id="one-piece-v2-genesis-test",
            checkpoint_base_sha256=sha256_hex(canonical_bytes(self.manifest)),
        )
        parent_envelope = fixture_envelope(parent_manifest, key_id=key_id)
        parent_sha = sha256_hex(parent_envelope)
        successor = copy.deepcopy(self.payload)
        successor["revision"] = self.payload["revision"] + 1
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            parent_file = root / "hosted-manifest.json"
            parent_file.write_bytes(parent_envelope)
            payload_file = root / "candidate.json"
            payload_file.write_bytes(canonical_bytes(successor))
            out_dir = root / "v2-rev2"
            with patch.object(publication, "one_piece_keys", return_value={key_id: pub_key}):
                rc = op.main([
                    "candidate", "--payload", str(payload_file), "--parent-manifest", str(parent_file),
                    "--review-id", "one-piece-v2-rev2-test", "--output-dir", str(out_dir),
                ])
                self.assertEqual(rc, 0)
            manifest, shards = verify_sharded_tree(out_dir)
            self.assertEqual(manifest["revision"], 2)
            self.assertEqual(manifest["status"], "approved")
            self.assertEqual(manifest["parentRevision"], 1)
            self.assertEqual(manifest["parentManifestSHA256"], parent_sha)
            self.assertEqual(manifest["ancestors"], {"1": parent_sha})
            self.assertEqual(manifest["checkpointBaseSHA256"], parent_manifest["checkpointBaseSHA256"])
            self.assertEqual(manifest["legacyV1AnchorSHA256"], parent_manifest["legacyV1AnchorSHA256"])
            self.assertEqual(manifest["summary"]["v1Revision"], successor["revision"])
            assembled = op.assemble(manifest, {entry["path"]: shards[entry["id"]] for entry in manifest["shards"]})
            self.assertEqual(canonical_bytes(assembled), canonical_bytes(successor))

            # Non-advancing v1Revision is rejected
            bad_payload = root / "bad-candidate.json"
            bad_payload.write_bytes(canonical_bytes(self.payload))
            with patch.object(publication, "one_piece_keys", return_value={key_id: pub_key}):
                with self.assertRaises(SystemExit):
                    op.main([
                        "candidate", "--payload", str(bad_payload), "--parent-manifest", str(parent_file),
                        "--review-id", "one-piece-v2-rev2-test", "--output-dir", str(root / "bad-out"),
                    ])

            # Bad parent signature is rejected
            bad_parent = root / "bad-parent.json"
            bad_parent.write_bytes(envelope(parent_manifest))
            with patch.object(publication, "one_piece_keys", return_value={key_id: pub_key}):
                with self.assertRaises(ValueError):
                    op.main([
                        "candidate", "--payload", str(payload_file), "--parent-manifest", str(bad_parent),
                        "--review-id", "one-piece-v2-rev2-test", "--output-dir", str(root / "bad-sig"),
                    ])


if __name__ == "__main__":
    unittest.main()
