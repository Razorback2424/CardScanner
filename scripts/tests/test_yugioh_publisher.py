"""Local signed delivery rehearsal. Set YUGIOH_CATALOG_PUBLISHER to the built CLI.

RFC 8032 test vector only; these bytes must never become production pins.
"""
import base64
import contextlib
import copy
import hashlib
import importlib.util
import io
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
        # Fixture keys are not production keys; v2 commands now require one unless told otherwise.
        if command in ("sign-v2", "verify-v2"):
            options.setdefault("require_production_key", "false")
        args = [self.publisher, command, "--keys", str(self.keys)]
        for key, value in options.items():
            args += ["--" + key.replace("_", "-"), str(value)]
        return subprocess.run(args, capture_output=True, text=True)

    def test_unknown_options_and_loose_booleans_are_refused(self):
        # D8: a misspelt flag or a non-literal Boolean must fail, never fall back
        # to a weaker default; production-key enforcement is on unless disabled.
        site = self.root / "empty-site"
        site.mkdir()
        for options in (dict(require_production_keys="true"), dict(require_production_key="True"),
                        dict(require_production_key="yes"), dict(genesis="1")):
            result = subprocess.run([self.publisher, "verify-v2", "--keys", str(self.keys), "--site-root", str(site),
                                     *[x for k, v in options.items() for x in ("--" + k.replace("_", "-"), v)]],
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0, options)
            self.assertIn("arguments", result.stderr, options)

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
        bundle_sha = hashlib.sha256(self.bundle.read_bytes()).hexdigest()
        manifest, shard_bytes_by_path = ygo_v2.build_yugioh_v2_from_v1(
            self.seed,
            revision=1,
            status="approved",
            review_id="v2-fixture-review-1",
            legacy_v1_anchor_sha256=bundle_sha,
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
            bundle=self.bundle,
            published_at="2026-10-20T00:05:00Z",
        )
        self.assertEqual(sign_res.returncode, 0, sign_res.stderr)
        self.assertEqual(sign_res.stdout.strip(), "1")

        pointer_path = v2_root / "yugioh/v2/current.json"
        self.assertTrue(pointer_path.is_file())
        pointer_payload_bytes = pointer_path.read_bytes()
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

        verify_res = self.run_tool("verify-v2", site_root=v2_root, expected_revision=1, bundle=self.bundle)
        self.assertEqual(verify_res.returncode, 0, verify_res.stderr)
        self.assertEqual(verify_res.stdout.strip(), "1")

        # Approved verification and even an idempotent re-sign require a matching trusted reference.
        self.assertNotEqual(self.run_tool("verify-v2", site_root=v2_root).returncode, 0)
        wrong_reference = "f" * 64
        self.assertNotEqual(self.run_tool("verify-v2", site_root=v2_root, legacy_v1_anchor=wrong_reference).returncode, 0)
        self.assertNotEqual(self.run_tool(
            "sign-v2", manifest=unsigned_manifest_path, key_id="yugioh-fixture",
            private_key_file=self.private, site_root=v2_root, legacy_v1_anchor=wrong_reference,
        ).returncode, 0)
        self.assertEqual(pointer_path.read_bytes(), pointer_payload_bytes)

        # --bundled-manifest enforces both ancestry and the bundled capturedAt floor.
        bundled_manifest, _ = ygo_v2.build_yugioh_v2_from_v1(
            self.seed,
            revision=1,
            status="bundled",
            legacy_v1_anchor_sha256=bundle_sha,
            strict=False,
        )
        bundled_manifest_path = self.root / "bundled-v2-manifest.json"
        bundled_manifest_path.write_bytes(catalog_sharding.canonical_bytes(bundled_manifest))
        self.assertEqual(
            self.run_tool("verify-v2", site_root=v2_root, expected_revision=1, bundled_manifest=bundled_manifest_path).returncode,
            0,
        )
        newer_seed = copy.deepcopy(self.seed)
        newer_seed["capturedAt"] = "2026-10-25T00:00:00Z"
        newer_bundled_manifest, _ = ygo_v2.build_yugioh_v2_from_v1(
            newer_seed,
            revision=1,
            status="bundled",
            legacy_v1_anchor_sha256=bundle_sha,
            strict=False,
        )
        newer_bundled_path = self.root / "newer-bundled-v2-manifest.json"
        newer_bundled_path.write_bytes(catalog_sharding.canonical_bytes(newer_bundled_manifest))
        self.assertNotEqual(
            self.run_tool("verify-v2", site_root=v2_root, expected_revision=1, bundled_manifest=newer_bundled_path).returncode,
            0,
        )
        self.assertNotEqual(
            self.run_tool(
                "sign-v2", manifest=unsigned_manifest_path, key_id="yugioh-fixture",
                private_key_file=self.private, site_root=v2_root, bundled_manifest=newer_bundled_path,
            ).returncode,
            0,
        )
        self.assertEqual(pointer_path.read_bytes(), pointer_payload_bytes)

        # Production key enforcement rejects non-production fixture keyID.
        prod_reject = self.run_tool(
            "verify-v2",
            site_root=v2_root,
            bundle=self.bundle,
            require_production_key="true",
        )
        self.assertNotEqual(prod_reject.returncode, 0)

        # Tampering a shard fails verify-v2.
        shard_path = v2_root / manifest["shards"][0]["path"]
        original_shard = shard_path.read_bytes()
        shard_path.write_bytes(b"{}")
        tampered_res = self.run_tool("verify-v2", site_root=v2_root, bundle=self.bundle)
        self.assertNotEqual(tampered_res.returncode, 0)
        shard_path.write_bytes(original_shard)
        self.assertEqual(self.run_tool("verify-v2", site_root=v2_root, bundle=self.bundle).returncode, 0)

    def test_v2_sign_validates_shards_semantics_ancestry_and_monotonicity(self):
        scripts_dir = Path(__file__).resolve().parents[1]
        if str(scripts_dir) not in sys.path:
            sys.path.insert(0, str(scripts_dir))
        import catalog_sharding
        import yugioh_catalog_v2 as ygo_v2

        v2_root = self.root / "v2-monotone-site"
        bundle_sha = hashlib.sha256(self.bundle.read_bytes()).hexdigest()

        def prepare_manifest(seed_doc, revision, label=None, **kwargs):
            manifest, shard_bytes_by_path = ygo_v2.build_yugioh_v2_from_v1(
                seed_doc,
                revision=revision,
                status="approved",
                review_id=f"v2-review-{revision}",
                strict=False,
                **kwargs,
            )
            catalog_sharding.write_sharded_tree(
                v2_root,
                manifest=manifest,
                shard_bytes_by_path=shard_bytes_by_path,
                write_bundled_manifest=False,
            )
            tag = label or f"r{revision}"
            manifest_path = self.root / f"unsigned-v2-{tag}.json"
            manifest_path.write_bytes(catalog_sharding.canonical_bytes(manifest))
            return manifest, manifest_path

        # 1. Missing shard fails sign-v2 before creating current.json.
        m1, m1_path = prepare_manifest(
            copy.deepcopy(self.seed),
            revision=1,
            label="r1-valid",
            legacy_v1_anchor_sha256=bundle_sha,
        )
        missing_shard = v2_root / m1["shards"][0]["path"]
        saved_shard_bytes = missing_shard.read_bytes()
        missing_shard.unlink()
        missing_res = self.run_tool(
            "sign-v2",
            manifest=m1_path,
            key_id="yugioh-fixture",
            private_key_file=self.private,
            site_root=v2_root,
            bundle=self.bundle,
            published_at="2026-10-20T00:05:00Z",
        )
        self.assertNotEqual(missing_res.returncode, 0)
        self.assertFalse((v2_root / "yugioh/v2/current.json").exists())
        missing_shard.write_bytes(saved_shard_bytes)

        # 1b. Unanchored rev 1 (no client anchor) and wrong-anchor rev 1 fail sign-v2 before creating current.json.
        _, unanchored_path = prepare_manifest(copy.deepcopy(self.seed), revision=1, label="r1-unanchored")
        unanchored_res = self.run_tool(
            "sign-v2",
            manifest=unanchored_path,
            key_id="yugioh-fixture",
            private_key_file=self.private,
            site_root=v2_root,
            bundle=self.bundle,
            published_at="2026-10-20T00:05:00Z",
        )
        self.assertNotEqual(unanchored_res.returncode, 0)
        self.assertFalse((v2_root / "yugioh/v2/current.json").exists())

        _, wrong_anchor_path = prepare_manifest(
            copy.deepcopy(self.seed),
            revision=1,
            label="r1-wrong-anchor",
            legacy_v1_anchor_sha256="f" * 64,
        )
        without_reference = self.run_tool(
            "sign-v2", manifest=wrong_anchor_path, key_id="yugioh-fixture",
            private_key_file=self.private, site_root=v2_root,
        )
        self.assertNotEqual(without_reference.returncode, 0)
        self.assertFalse((v2_root / "yugioh/v2/current.json").exists())
        wrong_anchor_res = self.run_tool(
            "sign-v2",
            manifest=wrong_anchor_path,
            key_id="yugioh-fixture",
            private_key_file=self.private,
            site_root=v2_root,
            bundle=self.bundle,
            published_at="2026-10-20T00:05:00Z",
        )
        self.assertNotEqual(wrong_anchor_res.returncode, 0)
        self.assertFalse((v2_root / "yugioh/v2/current.json").exists())

        # 2. Semantically invalid shard (m.s > capturedAt) fails sign-v2.
        bad_seed = copy.deepcopy(self.seed)
        bad_seed["generation"] = "yugioh-en-bad-stamp"
        bad_seed["printings"][0]["m"][0]["s"] = "2026-10-21T00:00:00Z"
        _, bad_path = prepare_manifest(
            bad_seed,
            revision=1,
            label="r1-bad-sem",
            legacy_v1_anchor_sha256=bundle_sha,
        )
        bad_sem_res = self.run_tool(
            "sign-v2",
            manifest=bad_path,
            key_id="yugioh-fixture",
            private_key_file=self.private,
            site_root=v2_root,
            bundle=self.bundle,
            published_at="2026-10-20T00:05:00Z",
        )
        self.assertNotEqual(bad_sem_res.returncode, 0)
        self.assertFalse((v2_root / "yugioh/v2/current.json").exists())

        # 3. Valid anchored rev 1 succeeds; idempotent re-sign succeeds; same-rev collision fails.
        r1_sign = self.run_tool(
            "sign-v2",
            manifest=m1_path,
            key_id="yugioh-fixture",
            private_key_file=self.private,
            site_root=v2_root,
            bundle=self.bundle,
            published_at="2026-10-20T00:05:00Z",
        )
        self.assertEqual(r1_sign.returncode, 0, r1_sign.stderr)
        pointer_path = v2_root / "yugioh/v2/current.json"
        rev1_pointer_bytes = pointer_path.read_bytes()
        rev1_payload = json.loads(catalog_sharding.validate_signed_envelope_bytes(
            rev1_pointer_bytes,
            game="yugioh",
            require_production_key=False,
            max_bytes=catalog_sharding.limits_for_game("yugioh").maximum_pointer_bytes,
        ))
        rev1_manifest_sha = rev1_payload["manifestSHA256"]

        r1_resign = self.run_tool(
            "sign-v2",
            manifest=m1_path,
            key_id="yugioh-fixture",
            private_key_file=self.private,
            site_root=v2_root,
            bundle=self.bundle,
            published_at="2026-10-20T00:05:00Z",
        )
        self.assertEqual(r1_resign.returncode, 0, r1_resign.stderr)

        alt_r1_seed = copy.deepcopy(self.seed)
        alt_r1_seed["generation"] = "yugioh-en-collision-r1"
        _, alt_r1_path = prepare_manifest(
            alt_r1_seed,
            revision=1,
            label="r1-collision",
            legacy_v1_anchor_sha256=bundle_sha,
        )
        self.assertNotEqual(
            self.run_tool(
                "sign-v2",
                manifest=alt_r1_path,
                key_id="yugioh-fixture",
                private_key_file=self.private,
                site_root=v2_root,
                bundle=self.bundle,
                published_at="2026-10-20T00:05:00Z",
            ).returncode,
            0,
        )
        self.assertEqual(pointer_path.read_bytes(), rev1_pointer_bytes)

        # 4. Rev 2 without matching parent ancestry fails without mutating current.json.
        r2_seed = copy.deepcopy(self.seed)
        r2_seed["generation"] = "yugioh-en-r2"
        _, unlinked_r2_path = prepare_manifest(
            r2_seed,
            revision=2,
            label="r2-unlinked",
            legacy_v1_anchor_sha256=bundle_sha,
        )
        self.assertNotEqual(
            self.run_tool(
                "sign-v2",
                manifest=unlinked_r2_path,
                key_id="yugioh-fixture",
                private_key_file=self.private,
                site_root=v2_root,
                bundle=self.bundle,
                published_at="2026-10-20T00:06:00Z",
            ).returncode,
            0,
        )
        self.assertEqual(pointer_path.read_bytes(), rev1_pointer_bytes)

        # 5. Valid same-snapshot rev 2 promotes cleanly, writes previous.json, passes verify-v2, and blocks rollback to rev 1.
        _, linked_r2_path = prepare_manifest(
            r2_seed,
            revision=2,
            label="r2-linked",
            parent_revision=1,
            parent_manifest_sha256=rev1_manifest_sha,
            legacy_v1_anchor_sha256=bundle_sha,
            ancestors={"1": rev1_manifest_sha},
        )
        r2_res = self.run_tool(
            "sign-v2",
            manifest=linked_r2_path,
            key_id="yugioh-fixture",
            private_key_file=self.private,
            site_root=v2_root,
            bundle=self.bundle,
            published_at="2026-10-20T00:07:00Z",
        )
        self.assertEqual(r2_res.returncode, 0, r2_res.stderr)
        self.assertEqual(r2_res.stdout.strip(), "2")
        self.assertEqual((v2_root / "yugioh/v2/previous.json").read_bytes(), rev1_pointer_bytes)
        self.assertEqual(self.run_tool("verify-v2", site_root=v2_root, expected_revision=2, bundle=self.bundle).returncode, 0)

        # Rollback attempt fails and leaves current.json at rev 2.
        rev2_pointer_bytes = pointer_path.read_bytes()
        self.assertNotEqual(
            self.run_tool(
                "sign-v2",
                manifest=m1_path,
                key_id="yugioh-fixture",
                private_key_file=self.private,
                site_root=v2_root,
                bundle=self.bundle,
                published_at="2026-10-20T00:08:00Z",
            ).returncode,
            0,
        )
        self.assertEqual(pointer_path.read_bytes(), rev2_pointer_bytes)

    def test_v2_revision_1_to_2_seed_refresh_then_3_through_the_publishing_tools(self):
        """Builder, sign-v2 and verify-v2 as the owner and the publication workflow run them."""
        scripts_dir = Path(__file__).resolve().parents[1]
        if str(scripts_dir) not in sys.path:
            sys.path.insert(0, str(scripts_dir))
        import catalog_sharding
        import yugioh_catalog_v2 as ygo_v2

        # The parent loader requires a production-named key; reuse the RFC 8032 vector under that name.
        key_id = "yugioh-production-fixture"
        keys = json.loads(self.keys.read_text())
        self.keys.write_text(json.dumps({key_id: keys["yugioh-fixture"]}))
        pinned = self.root / "publication-anchor.json"
        pinned_sha = hashlib.sha256(self.bundle.read_bytes()).hexdigest()
        pinned.write_text(json.dumps({"legacyV1AnchorSHA256": pinned_sha}))
        site = self.root / "chain-site"
        manifests = site / "yugioh/v2/manifests"

        def build(arguments):
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()) as error:
                status = ygo_v2.main(["build", *arguments, "--publication-anchor", str(pinned)])
            self.assertEqual(status, 0, error.getvalue())

        def release(revision, catalog, parent=None, **anchor):
            source = self.root / f"chain-input-{revision}.json"
            source.write_text(json.dumps(catalog))
            tree = self.root / f"chain-tree-{revision}"
            build(["--input", str(source), "--output-dir", str(tree), "--revision", str(revision),
                   "--status", "approved", "--review-id", f"chain-review-{revision}",
                   *(["--parent-manifest", str(parent)] if parent else ["--bundled-v1", str(self.bundle)])])
            for shard in (tree / "yugioh/v2/shards").iterdir():
                target = site / "yugioh/v2/shards" / shard.name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(shard.read_bytes())
            unsigned = self.root / f"chain-unsigned-{revision}.json"
            unsigned.write_bytes(catalog_sharding.canonical_bytes(json.loads((tree / "manifest.json").read_bytes())))
            signed = self.run_tool("sign-v2", manifest=unsigned, key_id=key_id, private_key_file=self.private,
                                   site_root=site, published_at=f"2026-12-0{revision}T00:00:00Z", **anchor)
            self.assertEqual((signed.returncode, signed.stdout.strip()), (0, str(revision)), signed.stderr)
            pointer = json.loads(catalog_sharding.validate_signed_envelope_bytes(
                (site / "yugioh/v2/current.json").read_bytes(), game="yugioh", require_production_key=True,
                max_bytes=catalog_sharding.limits_for_game("yugioh").maximum_pointer_bytes))
            return manifests / f"{pointer['manifestSHA256']}.json"

        def later(revision, day):
            catalog = copy.deepcopy(self.seed)
            catalog["generation"] = f"yugioh-en-chain-{revision}"
            catalog["capturedAt"] = f"2026-10-{day}T00:00:00Z"
            return catalog

        first = release(1, self.seed, bundle=self.bundle)
        second_catalog = later(2, 21)
        second = release(2, second_catalog, parent=first, bundle=self.bundle)

        # Refresh the bundled seed to revision 2, as committed: its catalog plus the signed manifest.
        seed_source = self.root / "YuGiOhCatalogSeed"
        seed_source.mkdir()
        (seed_source / "catalog.json").write_text(json.dumps(second_catalog))
        (seed_source / ygo_v2.HOSTED_SEED_MANIFEST_NAME).write_bytes(second.read_bytes())
        build(["--app-bundle", "--input", str(seed_source / "catalog.json"),
               "--hosted-manifest", str(seed_source / ygo_v2.HOSTED_SEED_MANIFEST_NAME),
               "--output-dir", str(self.root / "app" / "YuGiOhCatalogSeed")])
        hosted_anchor = hashlib.sha256(second.read_bytes()).hexdigest()

        third = release(3, later(3, 22), parent=second, bundle=seed_source / "catalog.json",
                        bundled_anchor=hosted_anchor)
        payload = json.loads(catalog_sharding.decode_url(json.loads(third.read_bytes())["payload"]))
        self.assertEqual(payload["legacyV1AnchorSHA256"], pinned_sha)
        self.assertEqual(payload["ancestors"], {"1": first.stem, "2": second.stem})

        # The workflow's two verifications: the refreshed seed, then the pinned anchor alone.
        refreshed = self.run_tool("verify-v2", site_root=site, expected_revision=3,
                                  bundle=seed_source / "catalog.json", bundled_anchor=hosted_anchor)
        self.assertEqual(refreshed.returncode, 0, refreshed.stderr)
        original = self.run_tool("verify-v2", site_root=site, expected_revision=3, legacy_v1_anchor=pinned_sha)
        self.assertEqual(original.returncode, 0, original.stderr)
        # The refreshed catalog alone is not an anchor for revision 3, and a wrong pin fails closed.
        self.assertNotEqual(self.run_tool("verify-v2", site_root=site, expected_revision=3,
                                          bundle=seed_source / "catalog.json").returncode, 0)
        self.assertNotEqual(self.run_tool("verify-v2", site_root=site, expected_revision=3,
                                          legacy_v1_anchor="f" * 64).returncode, 0)


if __name__ == "__main__":
    unittest.main()
