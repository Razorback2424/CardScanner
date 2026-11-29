"""Local signed delivery rehearsal. Set YUGIOH_CATALOG_PUBLISHER to the built CLI.

RFC 8032 test vector only; these bytes must never become production pins.
"""
import base64
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


class YuGiOhPublisherTests(unittest.TestCase):
    def setUp(self):
        self.publisher = os.environ.get("YUGIOH_CATALOG_PUBLISHER")
        if not self.publisher:
            self.skipTest("Build the shared Swift publisher and set YUGIOH_CATALOG_PUBLISHER")
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.keys = self.root / "fixture-keys.json"
        public = bytes.fromhex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
        self.keys.write_text(json.dumps({"yugioh-fixture": base64.b64encode(public).decode()}))
        self.private = self.root / "fixture-key"
        self.private.write_bytes(bytes.fromhex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"))
        scripts = Path(__file__).resolve().parents[1]
        spec = importlib.util.spec_from_file_location("builder", scripts / "build_yugioh_catalog.py")
        builder = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(builder)
        f = json.loads((scripts / "fixtures/yugioh/catalog.json").read_text())
        self.seed = builder.build(f["groups"], {1: f["products"]}, {1: f["prices"]}, f["cards"],
            {"12206212": ["Harpie's Brother"]}, {}, "2026-10-20T00:00:00Z", floor=1,
            price_provenance={1: {"h": "a" * 64, "s": "2026-10-20T00:00:00Z", "st": "capturedAt"}})[0]
        self.bundle = self.root / "bundle.json"
        self.bundle.write_text(json.dumps(self.seed))
        self.site = self.root / "site"

    def run_tool(self, command, **options):
        args = [self.publisher, command, "--keys", str(self.keys)]
        for key, value in options.items():
            args += ["--" + key.replace("_", "-"), str(value)]
        return subprocess.run(args, capture_output=True, text=True)

    def approve(self, revision, parent=None, seed=None):
        seed = copy.deepcopy(seed or self.seed)
        seed["generation"] = f"yugioh-en-rehearsal-{revision}"
        path = self.root / f"catalog-{revision}.json"
        path.write_text(json.dumps(seed))
        output = self.root / f"release-{revision}.json"
        options = dict(catalog=path, revision=revision, key_id="yugioh-fixture", private_key_file=self.private,
                       review_id=f"fixture-review-{revision}", output=output)
        options.update(dict(parent_release=parent) if parent else dict(bundle=self.bundle))
        result = self.run_tool("approve", **options)
        self.assertEqual(result.returncode, 0, result.stderr)
        return output

    def promote(self, release):
        return self.run_tool("promote", input=release, bundle=self.bundle, site_root=self.site)

    def test_multi_generation_approval_same_snapshot_parent_export_and_namespace_preservation(self):
        unrelated = self.site / "magic/v1/current.json"
        unrelated.parent.mkdir(parents=True)
        unrelated.write_bytes(b"unchanged magic")
        parent = None
        ancestors = {}
        for revision in range(1, 4):
            parent = self.approve(revision, parent)
            payload = json.loads(base64.urlsafe_b64decode(json.loads(parent.read_text())["payload"] + "=="))
            self.assertEqual(payload.get("parentRevision"), revision - 1 if revision > 1 else None)
            self.assertEqual(payload["checkpointSHA256"], hashlib.sha256(self.bundle.read_bytes()).hexdigest())
            self.assertEqual(payload.get("ancestors", {}), ancestors)
            ancestors[str(revision)] = payload["sha256"]
            self.assertEqual(self.promote(parent).returncode, 0)
            exported = self.root / "approved-parent.json"
            result = self.run_tool("export-parent", input=parent, output=exported)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(exported.read_text())["capturedAt"], self.seed["capturedAt"])
            self.assertEqual(unrelated.read_bytes(), b"unchanged magic")
        self.assertEqual(self.promote(parent).returncode, 0)
        pointer = self.site / "yugioh/v1/current.json"
        self.assertEqual(pointer.read_bytes(), parent.read_bytes())
        previous = self.site / "yugioh/v1/previous.json"
        self.assertEqual(previous.read_bytes(), (self.root / "release-2.json").read_bytes())
        self.assertNotEqual(self.promote(self.root / "release-1.json").returncode, 0, "No rollback")
        self.assertEqual(pointer.read_bytes(), parent.read_bytes())

    def test_app_wire_fixture_matches_builder_and_actual_publisher_bytes(self):
        release = self.approve(1)
        fixture = Path(__file__).resolve().parents[2] / "TestFixtures/YuGiOhDelivery/approved-wire.json"
        expected = json.loads(fixture.read_bytes())
        actual = json.loads(release.read_bytes())
        # The checked-in fixture predates the optional checkpoint. Compare its
        # catalog and other signed fields, then verify both envelopes.
        expected.pop("signature")
        actual.pop("signature")
        decode = lambda envelope: json.loads(base64.urlsafe_b64decode(envelope.pop("payload") + "=="))
        expected_manifest, actual_manifest = decode(expected), decode(actual)
        self.assertEqual(actual_manifest.pop("checkpointSHA256"), hashlib.sha256(self.bundle.read_bytes()).hexdigest())
        self.assertEqual(expected_manifest, actual_manifest)
        self.assertEqual(expected, actual)
        self.assertEqual(self.run_tool("verify", input=fixture).returncode, 0)
        self.assertEqual(self.run_tool("verify", input=release).returncode, 0)

    def test_interrupted_upload_and_wrong_parent_do_not_advance_approved_pointer(self):
        first = self.approve(1)
        self.assertEqual(self.promote(first).returncode, 0)
        second = self.approve(2, first)
        collision = self.site / "yugioh/v1/releases/2/catalog-release.json"
        collision.parent.mkdir(parents=True)
        collision.write_bytes(b"interrupted/corrupt upload")
        self.assertNotEqual(self.promote(second).returncode, 0)
        self.assertEqual((self.site / "yugioh/v1/current.json").read_bytes(), first.read_bytes())
        wrong_parent = self.approve(3)
        self.assertNotEqual(self.promote(wrong_parent).returncode, 0)
        self.assertEqual((self.site / "yugioh/v1/current.json").read_bytes(), first.read_bytes())

    def test_signature_content_state_and_identity_tampering_fail_closed(self):
        first = self.approve(1)
        original = json.loads(first.read_text())
        for field, value in [("keyID", "yugioh-unknown"), ("signature", "A" * 86), ("catalog", "e30=")]:
            changed = dict(original)
            changed[field] = value
            path = self.root / f"tampered-{field}.json"
            path.write_text(json.dumps(changed))
            self.assertNotEqual(self.run_tool("verify", input=path).returncode, 0)
        self.assertNotEqual(self.run_tool("verify", input=first, expected_revision=2).returncode, 0)
        changed = copy.deepcopy(self.seed)
        changed["generation"] = "yugioh-en-invalid"
        changed["printings"][0]["pn"] = "Changed physical identity"
        path = self.root / "changed.json"
        path.write_text(json.dumps(changed))
        result = self.run_tool("approve", catalog=path, revision=2, key_id="yugioh-fixture",
            private_key_file=self.private, review_id="fixture", output=self.root / "invalid.json", parent_release=first)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root / "invalid.json").exists())

    def test_full_app_schema_rejects_malformed_candidates_before_publication(self):
        first = self.approve(1)
        self.assertEqual(self.promote(first).returncode, 0)
        pointer = self.site / "yugioh/v1/current.json"
        for attack in ["type", "negative", "listing", "duplicate", "product", "card", "automatic", "edition", "uuid"]:
            with self.subTest(attack=attack):
                seed = copy.deepcopy(self.seed)
                seed["generation"] = "yugioh-en-invalid-schema"
                row = seed["printings"][0]
                member = row["m"][0]
                if attack == "type": member["t"] = "unknownSource"
                elif attack == "negative": member["q"] = -1
                elif attack == "listing": member.update(t="providerListing", q=10)
                elif attack == "duplicate": row["m"].append(copy.deepcopy(member))
                elif attack == "product": row["p"] = 0
                elif attack == "card": row["k"] = -1
                elif attack == "automatic": seed["autoEligibleCodes"] = ["MISSING-EN001"]
                elif attack == "edition": row["pe"] = ["unknownEdition"]
                elif attack == "uuid": row["id"] = row["id"].upper()
                path = self.root / "invalid-catalog.json"
                path.write_text(json.dumps(seed))
                output = self.root / "invalid-release.json"
                result = self.run_tool("approve", catalog=path, revision=2, key_id="yugioh-fixture",
                    private_key_file=self.private, review_id="fixture", output=output, parent_release=first)
                self.assertNotEqual(result.returncode, 0, attack)
                self.assertFalse(output.exists())
                self.assertEqual(pointer.read_bytes(), first.read_bytes())

    def test_v2_sign_and_verify_round_trip_and_tampering_failures(self):
        scripts_dir = Path(__file__).resolve().parents[1]
        if str(scripts_dir) not in sys.path:
            sys.path.insert(0, str(scripts_dir))
        import catalog_sharding
        import yugioh_catalog_v2 as ygo_v2

        v2_root = self.root / "v2-site"
        manifest, shard_bytes_by_path = ygo_v2.build_yugioh_v2_from_v1(
            self.seed,
            revision=1,
            status="approved",
            review_id="v2-fixture-review-1",
            strict=False,
        )
        catalog_sharding.write_sharded_tree(
            v2_root,
            manifest=manifest,
            shard_bytes_by_path=shard_bytes_by_path,
            write_bundled_manifest=False,
        )
        unsigned_manifest_path = self.root / "unsigned-v2-manifest.json"
        unsigned_manifest_path.write_bytes(catalog_sharding.canonical_bytes(manifest))

        sign_res = self.run_tool(
            "sign-v2",
            manifest=unsigned_manifest_path,
            key_id="yugioh-fixture",
            private_key_file=self.private,
            site_root=v2_root,
            published_at="2026-10-20T00:05:00Z",
        )
        self.assertEqual(sign_res.returncode, 0, sign_res.stderr)
        self.assertEqual(sign_res.stdout.strip(), "1")

        pointer_path = v2_root / "yugioh/v2/current.json"
        self.assertTrue(pointer_path.is_file())
        # Python structural validator accepts Swift-signed v2 pointer envelope.
        pointer_payload_raw = catalog_sharding.validate_signed_envelope_bytes(
            pointer_path.read_bytes(),
            game="yugioh",
            require_production_key=False,
            max_bytes=catalog_sharding.limits_for_game("yugioh").maximum_pointer_bytes,
        )
        pointer_payload = json.loads(pointer_payload_raw)
        self.assertEqual(pointer_payload["revision"], 1)
        manifest_file = v2_root / pointer_payload["manifestPath"]
        self.assertTrue(manifest_file.is_file())
        self.assertEqual(catalog_sharding.sha256_hex(manifest_file.read_bytes()), pointer_payload["manifestSHA256"])

        verify_res = self.run_tool("verify-v2", site_root=v2_root, expected_revision=1)
        self.assertEqual(verify_res.returncode, 0, verify_res.stderr)
        self.assertEqual(verify_res.stdout.strip(), "1")

        # Production key enforcement rejects non-production fixture keyID.
        prod_reject = self.run_tool(
            "verify-v2",
            site_root=v2_root,
            require_production_key="true",
        )
        self.assertNotEqual(prod_reject.returncode, 0)

        # Tampering a shard fails verify-v2.
        shard_path = v2_root / manifest["shards"][0]["path"]
        original_shard = shard_path.read_bytes()
        shard_path.write_bytes(b"{}")
        tampered_res = self.run_tool("verify-v2", site_root=v2_root)
        self.assertNotEqual(tampered_res.returncode, 0)
        shard_path.write_bytes(original_shard)
        self.assertEqual(self.run_tool("verify-v2", site_root=v2_root).returncode, 0)


if __name__ == "__main__":
    unittest.main()
