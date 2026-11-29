#!/usr/bin/env python3
"""Tests for Stage 3 deterministic sharding, wire invariants, and full Yu-Gi-Oh! parity."""

from __future__ import annotations

from collections import defaultdict
import copy
import json
from pathlib import Path
import random
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import catalog_parity as parity  # noqa: E402
import catalog_sharding as sharding  # noqa: E402
import market_price_feeds as feeds  # noqa: E402
import yugioh_catalog_v2 as ygo_v2  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[2]
BUNDLED_YUGIOH = REPO_ROOT / "TradingCardScanner/YuGiOhCatalogSeed/catalog.json"

CARD_A_UUID = "11111111-1111-4111-8111-111111111111"
CARD_B_UUID = "22222222-2222-4222-8222-222222222222"
CARD_C_UUID = "33333333-3333-4333-8333-333333333333"
PRINT_1_UUID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1"
PRINT_2_UUID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2"
PRINT_3_UUID = "cccccccc-cccc-4ccc-8ccc-ccccccccccc3"


def _sample_v1_catalog() -> dict:
    return {
        "schemaVersion": 1,
        "generation": "yugioh-en-sample1234",
        "capturedAt": "2026-11-21T18:54:00Z",
        "policyVersion": "yugioh-provider-membership-v1-2026-10-21",
        "sets": [
            {"g": 100, "n": "Alpha Set", "a": "ALPH", "d": "2024-01-01"},
            {"g": 200, "n": "Beta Set", "a": "BETA", "d": "2025-02-01"},
            {"g": -1, "n": "Ref Only", "a": "REFS", "d": "2023-05-01", "ref": "promo-ref"},
        ],
        "cards": [
            {"id": CARD_A_UUID, "n": "Blue-Eyes", "pc": [89631139]},
            {"id": CARD_B_UUID, "n": "Dark Magician", "pc": [46986414]},
        ],
        "printings": [
            {
                "id": PRINT_1_UUID,
                "c": "ALPH-EN001",
                "g": 100,
                "k": 0,
                "r": "Ultra Rare",
                "art": None,
                "p": 50001,
                "pn": "Blue-Eyes",
                "e": ["yugioh1stEdition", "yugiohUnlimited"],
                "ec": True,
                "ee": "konami-checklist",
                "pe": ["yugioh1stEdition"],
                "m": [
                    {
                        "e": "yugioh1stEdition",
                        "t": "providerMarket",
                        "q": 12.5,
                        "h": "a" * 64,
                        "s": "2026-11-20T00:00:00Z",
                        "st": "providerSnapshot",
                    },
                    {
                        "e": "yugiohUnlimited",
                        "t": "providerListing",
                        "h": "b" * 64,
                        "s": "2026-11-20T00:00:00Z",
                    },
                ],
                "ir": None,
                "canonicalLink": "linked",
                "correspondence": "verified",
            },
            {
                "id": PRINT_2_UUID,
                "c": "BETA-EN001",
                "g": 200,
                "k": 1,
                "r": "Common",
                "art": None,
                "p": 50002,
                "pn": "Dark Magician",
                "e": ["yugiohUnlimited"],
                "ec": True,
                "ee": "konami-checklist",
                "pe": ["yugiohUnlimited"],
                "m": [
                    {
                        "e": "yugiohUnlimited",
                        "t": "providerMarket",
                        "q": 0.75,
                        "h": "c" * 64,
                        "s": "2026-11-19T12:00:00Z",
                        "st": "providerSnapshot",
                    }
                ],
                "ir": None,
                "canonicalLink": "linked",
            },
        ],
        "referencePrintings": [
            {
                "id": PRINT_3_UUID,
                "c": "REFS-EN001",
                "g": -1,
                "k": 0,
                "r": "Promo",
                "art": None,
                "pn": "Blue-Eyes",
                "e": ["yugiohLimited"],
                "ec": False,
                "pe": [],
                "m": [
                    {
                        "e": "yugiohLimited",
                        "t": "independentlyReviewed",
                        "h": "d" * 64,
                        "s": "2026-11-18T00:00:00Z",
                    }
                ],
                "ir": None,
                "canonicalLink": "linked",
            }
        ],
        "incompleteCodes": ["REFS-EN001"],
        "autoEligibleCodes": ["ALPH-EN001"],
    }


class Stage3ShardingTests(unittest.TestCase):
    def test_app_bundle_replaces_v1_resource_and_retains_its_anchor(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            source = root / "publisher.json"
            catalog = _sample_v1_catalog()
            catalog["printings"][0]["m"][0]["s"] = "2026-11-20T00:00:00+0000"
            source.write_text(json.dumps(catalog))
            bundle = root / "YuGiOhCatalogSeed"
            bundle.mkdir()
            (bundle / "catalog.json").write_bytes(source.read_bytes())

            self.assertEqual(ygo_v2.main([
                "build", "--app-bundle", "--input", str(source), "--output-dir", str(bundle),
            ]), 0)
            manifest = json.loads((bundle / "manifest.json").read_bytes())
            self.assertEqual(manifest["legacyV1AnchorSHA256"], sharding.sha256_hex(source.read_bytes()))
            self.assertFalse((bundle / "catalog.json").exists())
            self.assertFalse((bundle / "yugioh/v2/manifests").exists())
            self.assertEqual(ygo_v2.main(["verify", "--input-dir", str(bundle)]), 0)

    def test_shards_are_deterministic_and_free_of_build_timestamps(self) -> None:
        doc1 = _sample_v1_catalog()
        doc2 = copy.deepcopy(doc1)
        doc2["capturedAt"] = "2026-12-01T00:00:00Z"
        doc2["generation"] = "yugioh-en-laterbuild999"
        # Reverse sets and cards (updating k) and shuffle printings to prove order invariance.
        doc2["sets"].reverse()
        doc2["cards"].reverse()
        for row in doc2["printings"] + doc2["referencePrintings"]:
            row["k"] = 1 - row["k"]
        doc2["printings"].reverse()

        m1, shards1 = ygo_v2.build_yugioh_v2_from_v1(doc1, revision=1, status="approved", review_id="r1")
        m2, shards2 = ygo_v2.build_yugioh_v2_from_v1(doc2, revision=2, status="approved", review_id="r2")

        self.assertEqual([e["sha256"] for e in m1["shards"]], [e["sha256"] for e in m2["shards"]])
        self.assertEqual(shards1, shards2)

        for raw in shards1.values():
            decoded = json.loads(raw)
            self.assertNotIn("capturedAt", decoded)
            self.assertNotIn("generation", decoded)
            self.assertNotIn("revision", decoded)
            self.assertNotIn("reviewID", decoded)

    def test_adding_card_for_set_b_leaves_set_a_shard_hash_identical(self) -> None:
        base = _sample_v1_catalog()
        m1, _ = ygo_v2.build_yugioh_v2_from_v1(base)
        set_a_hash_1 = next(e["sha256"] for e in m1["shards"] if e["id"] == "set:100")

        updated = copy.deepcopy(base)
        # Insert a card UUID sorting BEFORE CARD_A_UUID — would have shifted k=0 -> k=1 previously.
        early_card_uuid = "00000000-0000-4000-8000-000000000001"
        updated["cards"].append({"id": early_card_uuid, "n": "Red-Eyes", "pc": [74677422]})
        updated["printings"].append({
            "id": "dddddddd-dddd-4ddd-8ddd-ddddddddddd4",
            "c": "BETA-EN002",
            "g": 200,
            "k": 2,
            "r": "Super Rare",
            "p": 50003,
            "pn": "Red-Eyes",
            "e": ["yugiohUnlimited"],
            "ec": True,
            "ee": "konami-checklist",
            "pe": ["yugiohUnlimited"],
            "m": [
                {
                    "e": "yugiohUnlimited",
                    "t": "providerMarket",
                    "q": 2.0,
                    "h": "e" * 64,
                    "s": "2026-11-21T00:00:00Z",
                    "st": "providerSnapshot",
                }
            ],
            "canonicalLink": "linked",
        })
        m2, _ = ygo_v2.build_yugioh_v2_from_v1(updated)
        set_a_hash_2 = next(e["sha256"] for e in m2["shards"] if e["id"] == "set:100")
        set_b_hash_1 = next(e["sha256"] for e in m1["shards"] if e["id"] == "set:200")
        set_b_hash_2 = next(e["sha256"] for e in m2["shards"] if e["id"] == "set:200")

        self.assertEqual(set_a_hash_1, set_a_hash_2)
        self.assertNotEqual(set_b_hash_1, set_b_hash_2)

    def test_pricing_capture_dates_and_certification_evidence_round_trip(self) -> None:
        doc = _sample_v1_catalog()
        m, shard_bytes = ygo_v2.build_yugioh_v2_from_v1(doc)
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            sharding.write_sharded_tree(root, manifest=m, shard_bytes_by_path=shard_bytes)
            reassembled = ygo_v2.load_and_reassemble_yugioh_v2(root)

        self.assertEqual(parity.compare(parity.yugioh(doc), parity.yugioh(reassembled)), [])
        p1 = next(r for r in reassembled["printings"] if r["id"] == PRINT_1_UUID)
        self.assertEqual(p1["m"][0]["s"], "2026-11-20T00:00:00Z")
        self.assertEqual(p1["m"][0]["q"], 12.5)
        self.assertEqual(p1["correspondence"], "verified")

    def test_global_uniqueness_unknown_keys_and_corrupt_shards_fail_closed(self) -> None:
        doc = _sample_v1_catalog()
        manifest, shard_bytes = ygo_v2.build_yugioh_v2_from_v1(doc)
        by_id = {e["id"]: shard_bytes[e["path"]] for e in manifest["shards"]}

        # Unknown key in printing fails closed.
        bad_doc = copy.deepcopy(doc)
        bad_doc["printings"][0]["unexpectedField"] = True
        with self.assertRaisesRegex(ValueError, "unsupported keys"):
            ygo_v2.build_yugioh_v2_from_v1(bad_doc)

        # Unknown key in manifest fails closed.
        bad_manifest = copy.deepcopy(manifest)
        bad_manifest["unexpectedMeta"] = 1
        with self.assertRaisesRegex(ValueError, "unsupported keys"):
            sharding.validate_manifest_payload(bad_manifest)

        # Duplicate product ID across sets fails closed.
        dup_prod = copy.deepcopy(doc)
        dup_prod["printings"][1]["p"] = 50001
        with self.assertRaisesRegex(ValueError, "Duplicate or invalid productID"):
            ygo_v2.build_yugioh_v2_from_v1(dup_prod)

        # Duplicate printing UUID across shards fails closed in assembled validation.
        set200_obj = json.loads(by_id["set:200"])
        set100_obj = json.loads(by_id["set:100"])
        dup_row = copy.deepcopy(set100_obj["printings"][0])
        dup_row["g"] = 200
        dup_row["p"] = 99999
        set200_obj["printings"].append(dup_row)
        tampered_raw = sharding.canonical_bytes(set200_obj)
        tampered_shards = dict(by_id, **{"set:200": tampered_raw})
        with self.assertRaisesRegex(ValueError, "Duplicate item"):
            ygo_v2.validate_yugioh_v2_assembled(manifest, tampered_shards)

        # Corrupt shard bytes fail verification on read.
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            sharding.write_sharded_tree(root, manifest=manifest, shard_bytes_by_path=shard_bytes)
            set_path = root / next(e["path"] for e in manifest["shards"] if e["id"] == "set:100")
            set_path.write_bytes(b"{corrupt")
            with self.assertRaisesRegex(ValueError, "Shard size mismatch|Corrupt shard"):
                ygo_v2.load_and_reassemble_yugioh_v2(root)

    def test_generic_storage_repartition_checks_uniqueness_without_yugioh_identity_relaxation(self) -> None:
        expected = {"id-1", "id-2", "id-3"}
        repartitioned = {"shard-a": ["id-1"], "shard-b": ["id-2", "id-3"]}
        self.assertEqual(sharding.validate_global_partition_uniqueness(repartitioned, expected_ids=expected), expected)

        with self.assertRaisesRegex(ValueError, "Duplicate item"):
            sharding.validate_global_partition_uniqueness(
                {"shard-a": ["id-1", "id-2"], "shard-b": ["id-2", "id-3"]},
                expected_ids=expected,
            )
        with self.assertRaisesRegex(ValueError, "mismatch expected set"):
            sharding.validate_global_partition_uniqueness(
                {"shard-a": ["id-1"], "shard-b": ["id-2"]},
                expected_ids=expected,
            )

    def test_bounded_ancestry_and_envelope_overhead_guards(self) -> None:
        doc = _sample_v1_catalog()
        tight_limits = sharding.CatalogV2Limits(maximum_manifest_bytes=4096, maximum_ancestors=4)
        base_m, base_shards = ygo_v2.build_yugioh_v2_from_v1(doc, limits=tight_limits)
        parent_hex = sharding.sha256_hex(sharding.canonical_bytes(base_m))

        # Valid ancestors within cap + envelope overhead.
        good_m, _ = ygo_v2.build_yugioh_v2_from_v1(
            doc,
            revision=2,
            status="approved",
            review_id="rev-2",
            parent_revision=1,
            parent_manifest_sha256=parent_hex,
            ancestors={"1": parent_hex},
            limits=sharding.CatalogV2Limits(maximum_manifest_bytes=4 * 1024 * 1024, maximum_ancestors=4),
        )
        pointer = sharding.build_pointer_payload(
            manifest=good_m,
            manifest_envelope_bytes=sharding.canonical_bytes(good_m),
            published_at="2026-11-28T00:00:00Z",
        )
        self.assertNotIn("ancestors", pointer)
        sharding.validate_pointer_manifest_pair(pointer, good_m, sharding.canonical_bytes(good_m))

        # Exceeding ancestor cap rejected.
        too_many_ancestors = {str(i): "a" * 64 for i in range(1, 6)}
        with self.assertRaisesRegex(ValueError, "exceeds cap"):
            ygo_v2.build_yugioh_v2_from_v1(
                doc,
                revision=6,
                status="approved",
                review_id="rev-6",
                parent_revision=5,
                parent_manifest_sha256="a" * 64,
                ancestors=too_many_ancestors,
                limits=sharding.CatalogV2Limits(maximum_manifest_bytes=4 * 1024 * 1024, maximum_ancestors=4),
            )

        # Base64url envelope overhead rejects raw payloads > ~3/4 of maximum_manifest_bytes.
        base_size = len(sharding.canonical_bytes(base_m))
        with self.assertRaisesRegex(ValueError, "signed envelope would exceed"):
            sharding.validate_manifest_payload(
                base_m,
                limits=sharding.CatalogV2Limits(maximum_manifest_bytes=base_size + 32),
            )

    def test_bundled_yugioh_seed_sharding_parity_code_order_and_delta_savings(self) -> None:
        raw_v1 = BUNDLED_YUGIOH.read_bytes()
        v1 = json.loads(raw_v1)

        manifest, shard_bytes = ygo_v2.build_yugioh_v2_from_v1(v1, revision=1, status="bundled")
        self.assertEqual(manifest["summary"], {
            "setCount": 687,
            "cardCount": 14794,
            "printingCount": 46859,
            "referencePrintingCount": 1097,
        })

        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            sharding.write_sharded_tree(root, manifest=manifest, shard_bytes_by_path=shard_bytes)

            # 1. Full CLI parity returns 0 diffs.
            self.assertEqual(
                parity.main(["yugioh", "--before", str(BUNDLED_YUGIOH), "--after", str(root)]),
                0,
            )

            # 2. Exact printingsByCode UUID order & price scope parity across all 39,132 codes.
            reassembled = ygo_v2.load_and_reassemble_yugioh_v2(root)

            def codes_index(cat: dict) -> dict[str, list[str]]:
                by_code: dict[str, list[str]] = defaultdict(list)
                for row in cat["printings"] + cat.get("referencePrintings", []):
                    if row["c"]:
                        by_code[row["c"]].append(row["id"].lower())
                return dict(by_code)

            self.assertEqual(codes_index(reassembled), codes_index(v1))
            self.assertEqual(list(feeds.yugioh_rows(reassembled)), list(feeds.yugioh_rows(v1)))

        # 3. Updating a single printing in one set changes exactly 1 set shard out of all shards.
        modified = copy.deepcopy(v1)
        modified["capturedAt"] = "2026-12-01T00:00:00Z"
        target_row = next(row for row in modified["printings"] if row.get("m"))
        target_gid = target_row["g"]
        target_row["m"][0]["q"] = 999.99
        m_mod, _ = ygo_v2.build_yugioh_v2_from_v1(modified, revision=2, status="bundled")

        hashes_before = {e["id"]: e["sha256"] for e in manifest["shards"]}
        hashes_after = {e["id"]: e["sha256"] for e in m_mod["shards"]}
        changed_ids = [sid for sid in hashes_before if hashes_before[sid] != hashes_after[sid]]
        self.assertEqual(changed_ids, [f"set:{target_gid}"])

    def test_bounded_reads_reject_oversized_and_malformed_inputs_before_parsing(self) -> None:
        doc = _sample_v1_catalog()
        manifest, shard_bytes = ygo_v2.build_yugioh_v2_from_v1(doc)
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            sharding.write_sharded_tree(root, manifest=manifest, shard_bytes_by_path=shard_bytes)

            # 1. Oversized non-JSON garbage manifest exceeds byte limit BEFORE JSON parsing.
            oversized = root / "manifest.json"
            oversized.write_bytes(b"{" * (sharding.limits_for_game("yugioh").maximum_manifest_bytes + 128))
            with self.assertRaisesRegex(ValueError, "exceeds byte limit"):
                sharding.verify_sharded_tree(root, limits=sharding.limits_for_game("yugioh"))
            oversized.write_bytes(b"{" * (sharding.limits_for_game("magic").maximum_manifest_bytes + 128))
            with self.assertRaisesRegex(ValueError, "exceeds byte limit"):
                sharding.verify_sharded_tree(root)

            # 2. Malformed JSON manifest fails closed cleanly.
            oversized.write_bytes(b"{not-json")
            with self.assertRaises(json.JSONDecodeError):
                sharding.verify_sharded_tree(root)

            # 3. Signed envelope raw bytes exceeding max_bytes rejected BEFORE JSON parsing.
            oversized_raw = b"{\"keyID\":\"yugioh-test\",\"payload\":\"AAAA\",\"signature\":\"" + b"A" * 512 + b"\"}"
            with self.assertRaisesRegex(ValueError, "raw bytes exceed limit"):
                sharding.validate_signed_envelope_bytes(oversized_raw, game="yugioh", max_bytes=128)

            # 4. Signed manifest envelope cannot be loaded unauthenticated by default.
            payload_b64 = sharding.encode_url(sharding.canonical_bytes(manifest))
            env = {
                "keyID": "yugioh-test-01",
                "payload": payload_b64,
                "signature": sharding.encode_url(b"\x01" * 64),
            }
            oversized.write_bytes(sharding.canonical_bytes(env))
            with self.assertRaisesRegex(ValueError, "cryptographic signature verification"):
                sharding.verify_sharded_tree(root)
            # Explicit structural-only mode succeeds for framing tests ONLY.
            verified_manifest, _ = sharding.verify_sharded_tree(
                root, allow_unverified_envelope_structure=True
            )
            self.assertEqual(verified_manifest["generation"], manifest["generation"])

    def test_strict_assembled_validation_and_parity_reader_reject_semantic_tampering(self) -> None:
        doc = _sample_v1_catalog()
        manifest, shard_bytes = ygo_v2.build_yugioh_v2_from_v1(doc)
        by_id = {e["id"]: shard_bytes[e["path"]] for e in manifest["shards"]}

        # 1. Unexpected shard kind ('supplement') rejected in Yu-Gi-Oh! strict validation.
        bad_supp_manifest = copy.deepcopy(manifest)
        supp_raw = sharding.canonical_bytes({"note": "extra"})
        supp_digest = sharding.sha256_hex(supp_raw)
        bad_supp_manifest["shards"].append({
            "id": "extra-supp",
            "kind": "supplement",
            "path": f"yugioh/v2/shards/{supp_digest}.json",
            "sha256": supp_digest,
            "bytes": len(supp_raw),
        })
        bad_supp_manifest["totalShardBytes"] += len(supp_raw)
        with self.assertRaisesRegex(ValueError, "Unsupported shard kind"):
            ygo_v2.validate_yugioh_v2_assembled(
                bad_supp_manifest, dict(by_id, **{"extra-supp": supp_raw})
            )

        # 2. Set shard ID / groupID mismatch rejected.
        wrong_id_manifest = copy.deepcopy(manifest)
        for entry in wrong_id_manifest["shards"]:
            if entry["id"] == "set:100":
                entry["id"] = "set:999"
        with self.assertRaisesRegex(ValueError, "Set shard id"):
            ygo_v2.validate_yugioh_v2_assembled(
                wrong_id_manifest, dict(by_id, **{"set:999": by_id["set:100"]})
            )

        # 3. Malformed uppercase UUID rejected under strict=True.
        upper_obj = json.loads(by_id["set:100"])
        upper_obj["printings"][0]["id"] = PRINT_1_UUID.upper()
        with self.assertRaisesRegex(ValueError, "Non-canonical printing UUID"):
            ygo_v2.validate_yugioh_v2_assembled(
                manifest, dict(by_id, **{"set:100": sharding.canonical_bytes(upper_obj)})
            )

        # 4. Missing required printing field ('r') rejected under strict=True.
        no_rarity = json.loads(by_id["set:100"])
        del no_rarity["printings"][0]["r"]
        with self.assertRaisesRegex(ValueError, "missing required keys"):
            ygo_v2.validate_yugioh_v2_assembled(
                manifest, dict(by_id, **{"set:100": sharding.canonical_bytes(no_rarity)})
            )

        # 5. catalog_parity reader runs strict=True (rejects future membership timestamp > capturedAt).
        future_doc = copy.deepcopy(doc)
        future_doc["printings"][0]["m"][0]["s"] = "2099-01-01T00:00:00Z"
        m_rel, s_rel = ygo_v2.build_yugioh_v2_from_v1(future_doc, strict=False)
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            sharding.write_sharded_tree(root, manifest=m_rel, shard_bytes_by_path=s_rel)
            with self.assertRaisesRegex(ValueError, "exceeds capturedAt"):
                parity.READERS["yugioh"](root)

            # 6. Passing an oversized manifest.json or arbitrarily named v2/envelope file to
            # parity.READERS["yugioh"] fails on byte bounds BEFORE JSON decoding.
            manifest_limit = sharding.limits_for_game("yugioh").maximum_manifest_bytes
            oversized_manifest = root / "manifest.json"
            oversized_manifest.write_bytes(b"{not-json" + b"x" * (manifest_limit + 64))
            with self.assertRaisesRegex(ValueError, "exceeds byte limit"):
                parity.READERS["yugioh"](oversized_manifest)

            custom_v2 = root / "custom-v2.json"
            custom_v2.write_bytes(b'{"schemaVersion":2,"shards":[' + b" " * (manifest_limit + 64))
            with self.assertRaisesRegex(ValueError, "exceeds byte limit"):
                parity.READERS["yugioh"](custom_v2)

            custom_env = root / "custom-envelope.json"
            custom_env.write_bytes(b'{"keyID":"yugioh-test","signature":"' + b"A" * (manifest_limit + 64))
            with self.assertRaisesRegex(ValueError, "exceeds byte limit"):
                parity.READERS["yugioh"](custom_env)

            oversized_blob = root / "huge-catalog.json"
            oversized_blob.write_bytes(b'{"schemaVersion":1,' + b" " * (48 * 1024 * 1024 + 64))
            with self.assertRaisesRegex(ValueError, "exceeds maximum byte limit"):
                parity.READERS["yugioh"](oversized_blob)


if __name__ == "__main__":
    unittest.main()
