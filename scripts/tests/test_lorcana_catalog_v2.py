#!/usr/bin/env python3
"""Lorcana v2 (Track C1): exact sharding of the committed seed, the app seed, anchors and revision chains."""

from __future__ import annotations

import contextlib
import copy
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import catalog_parity as parity  # noqa: E402
import catalog_sharding as sharding  # noqa: E402
import lorcana_catalog_v2 as lorcana_v2  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
SEED = ROOT / "TradingCardScanner/LorcanaCatalogSeed"


def run(arguments: list[str]) -> tuple[int, str]:
    stderr = io.StringIO()
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(stderr):
        try:
            status = lorcana_v2.main(arguments)
        except SystemExit as exit_:
            status = int(exit_.code or 0)
    return status, stderr.getvalue()


def signed(manifest_path: Path) -> Path:
    """Wrap a manifest as R2 serves it (structurally signed) at its immutable path."""
    payload = json.loads(manifest_path.read_bytes())
    raw = sharding.canonical_bytes({
        "keyID": "lorcana-production-test",
        "payload": sharding.encode_url(sharding.canonical_bytes(payload)),
        "signature": sharding.encode_url(bytes(64)),
    })
    target = manifest_path.parent / f"{sharding.sha256_hex(raw)}.json"
    target.write_bytes(raw)
    return target


class LorcanaV2Tests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.discovery, cls.market = lorcana_v2.read_seed_dir(SEED)

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)

    def tearDown(self):
        self.temp.cleanup()

    def test_app_seed_is_deterministic_and_is_the_bundled_anchor(self):
        first, second = self.root / "a", self.root / "b"
        self.assertEqual(run(["build", "--app-bundle", "--seed-dir", str(SEED), "--output-dir", str(first)])[0], 0)
        self.assertEqual(run(["build", "--app-bundle", "--seed-dir", str(SEED), "--output-dir", str(second)])[0], 0)
        manifest = (first / "manifest.json").read_bytes()
        self.assertEqual(manifest, (second / "manifest.json").read_bytes())
        self.assertEqual(sharding.sha256_hex(manifest), lorcana_v2.bundled_anchor_sha256(SEED))
        payload = json.loads(manifest)
        self.assertEqual((payload["status"], payload["revision"]), ("bundled", 1))
        self.assertEqual(payload["summary"]["printingCount"], 3576)
        # Only the manifest and DEFLATE shards ship; no immutable manifest or pointer.
        files = sorted(p.relative_to(first).as_posix() for p in first.rglob("*") if p.is_file())
        self.assertEqual(files[-1], "manifest.json")
        self.assertTrue(all(f.endswith(".json.deflate") for f in files[:-1]))
        self.assertEqual(len(files) - 1, len(payload["shards"]))

    def test_reassembly_returns_exact_discovery_bytes_and_every_record(self):
        manifest, shards = lorcana_v2.build_lorcana_v2(self.discovery, self.market)
        by_id = {entry["id"]: shards[entry["path"]] for entry in manifest["shards"]}
        discovery, market = lorcana_v2.reassemble_lorcana_v2(manifest, by_id)
        self.assertEqual(discovery, self.discovery)
        for key in ("printFamilies", "canonicalCards", "physicalPrintings", "universes", "corrections"):
            key_of = (lambda row: json.dumps(row, sort_keys=True))
            self.assertEqual(sorted(map(key_of, market[key])), sorted(map(key_of, self.market[key])), key)
        self.assertEqual({k: market[k] for k in ("schemaVersion", "reviewedAt", "discoverySHA256")},
                         {k: self.market[k] for k in ("schemaVersion", "reviewedAt", "discoverySHA256")})

    def test_parity_holds_for_the_seed_and_reports_a_finish_change(self):
        seed = self.root / "seed"
        self.assertEqual(run(["build", "--app-bundle", "--seed-dir", str(SEED), "--output-dir", str(seed)])[0], 0)
        self.assertEqual(parity.compare(parity.lorcana(SEED), parity.lorcana(seed)), [])

        changed = copy.deepcopy(self.market)
        printing = next(p for p in changed["physicalPrintings"] if len(p["finishes"]) > 1)
        printing["finishes"][0]["evidenceReferences"] = ["changed-evidence"]
        manifest, shards = lorcana_v2.build_lorcana_v2(self.discovery, changed)
        tree = self.root / "changed"
        sharding.write_sharded_tree(tree, manifest=manifest, shard_bytes_by_path=shards)
        changes = parity.compare(parity.lorcana(SEED), parity.lorcana(tree))
        self.assertTrue(any("finishes" in str(change) for change in changes), changes)

    def test_corrupt_or_mislabelled_shards_are_refused(self):
        seed = self.root / "seed"
        run(["build", "--app-bundle", "--seed-dir", str(SEED), "--output-dir", str(seed)])
        manifest = json.loads((seed / "manifest.json").read_bytes())
        entry = next(e for e in manifest["shards"] if e["id"].startswith("set:"))
        shard = seed / (entry["path"] + ".deflate")
        original = shard.read_bytes()
        shard.write_bytes(original[:-8])
        with self.assertRaises(ValueError):
            lorcana_v2.load_and_reassemble_lorcana_v2(seed)
        shard.write_bytes(lorcana_v2.deflate(b'{"tampered":true}'))
        with self.assertRaises(ValueError):
            lorcana_v2.load_and_reassemble_lorcana_v2(seed)

        built, shards = lorcana_v2.build_lorcana_v2(self.discovery, self.market)
        by_id = {e["id"]: shards[e["path"]] for e in built["shards"]}
        wrong = dict(built, summary=dict(built["summary"], printingCount=1))
        with self.assertRaisesRegex(ValueError, "summary"):
            lorcana_v2.reassemble_lorcana_v2(wrong, by_id)
        by_id_missing = {k: v for k, v in by_id.items() if k != "discovery"}
        with self.assertRaises(ValueError):
            lorcana_v2.reassemble_lorcana_v2(built, by_id_missing)

    def test_discovery_binding_and_canonical_bytes_are_required(self):
        with self.assertRaisesRegex(ValueError, "bound to different discovery"):
            lorcana_v2.build_lorcana_v2(self.discovery, dict(self.market, discoverySHA256="0" * 64))
        with self.assertRaisesRegex(ValueError, "canonical"):
            lorcana_v2.build_lorcana_v2(self.discovery.rstrip(b"\n"), self.market)

    def test_revision_one_anchors_to_the_bundled_seed_and_revision_two_chains(self):
        status, error = run(["build", "--seed-dir", str(SEED), "--output-dir", str(self.root / "r1"),
                             "--status", "approved", "--review-id", "r1"])
        self.assertEqual(status, 2, error)  # no anchor
        first = self.root / "site1"
        self.assertEqual(run(["build", "--seed-dir", str(SEED), "--output-dir", str(first), "--status", "approved",
                              "--review-id", "r1", "--bundled-seed-dir", str(SEED)])[0], 0)
        r1 = json.loads((first / "manifest.json").read_bytes())
        self.assertEqual(r1["checkpointBaseSHA256"], lorcana_v2.bundled_anchor_sha256(SEED))
        parent = signed(next((first / "lorcana/v2/manifests").glob("*.json")))

        # Revision 2 keeps every record, names revision 1, and inherits the anchor.
        later = copy.deepcopy(self.market)
        later["reviewedAt"] = self.market["reviewedAt"] + 86_400
        source = self.root / "later"
        source.mkdir()
        (source / "discovery.json").write_bytes(self.discovery)
        (source / "market.json").write_text(json.dumps(later))
        second = self.root / "site2"
        status, error = run(["build", "--seed-dir", str(source), "--output-dir", str(second), "--revision", "2",
                             "--status", "approved", "--review-id", "r2", "--parent-manifest", str(parent)])
        self.assertEqual(status, 0, error)
        r2 = json.loads((second / "manifest.json").read_bytes())
        self.assertEqual((r2["parentRevision"], r2["parentManifestSHA256"]), (1, parent.stem))
        self.assertEqual(r2["ancestors"], {"1": parent.stem})
        self.assertEqual(r2["checkpointBaseSHA256"], r1["checkpointBaseSHA256"])

        # A revision that changes a printing's identity is refused before it is built.
        broken = copy.deepcopy(later)
        broken["physicalPrintings"][0]["identity"]["layout"] = "changed"
        (source / "market.json").write_text(json.dumps(broken))
        status, error = run(["build", "--seed-dir", str(source), "--output-dir", str(self.root / "bad"),
                             "--revision", "2", "--status", "approved", "--review-id", "r2",
                             "--parent-manifest", str(parent)])
        self.assertEqual(status, 1)
        self.assertIn("changed identity", error)

    def test_publication_checks_the_signed_tree_holds_a_consistent_catalog(self):
        import r2_catalog_publish as r2

        def stage(site: Path, summary: dict | None = None) -> None:
            manifest, shards = lorcana_v2.build_lorcana_v2(self.discovery, self.market, status="approved",
                                                           review_id="fixture", checkpoint_base_sha256="a" * 64)
            if summary:
                manifest = {**manifest, "summary": {**manifest["summary"], **summary}}

            def envelope(payload):
                return sharding.canonical_bytes({"keyID": "lorcana-production-fixture",
                                                 "payload": sharding.encode_url(sharding.canonical_bytes(payload)),
                                                 "signature": sharding.encode_url(bytes(64))})

            signed_manifest = envelope(manifest)
            pointer = sharding.build_pointer_payload(manifest=manifest, manifest_envelope_bytes=signed_manifest,
                                                     published_at="2026-12-07T00:00:00Z")
            for key, data in {**shards, pointer["manifestPath"]: signed_manifest,
                              "lorcana/v2/current.json": envelope(pointer)}.items():
                (site / key).parent.mkdir(parents=True, exist_ok=True)
                (site / key).write_bytes(data)

        valid, invalid = self.root / "valid", self.root / "invalid"
        stage(valid)
        stage(invalid, summary={"printingCount": 1})
        r2.validate_sharded_catalog_content(valid, "lorcana/v2")
        with self.assertRaisesRegex(r2.PublishError, "Lorcana v2 catalog content is invalid"):
            r2.validate_sharded_catalog_content(invalid, "lorcana/v2")

    def test_transition_rules_report_drops_and_regressions(self):
        newer = copy.deepcopy(self.market)
        dropped = newer["physicalPrintings"].pop()
        newer["reviewedAt"] -= 1
        problems = lorcana_v2.transition_problems(self.market, newer)
        self.assertIn(f"printing {dropped['id']} dropped", problems)
        self.assertIn("review time moved backwards", problems)
        self.assertEqual(lorcana_v2.transition_problems(self.market, self.market), [])


class LorcanaV2SeedRefreshTests(unittest.TestCase):
    """Bundling an approved hosted revision as the seed, and the ancestry that keeps both anchors working."""

    @classmethod
    def setUpClass(cls):
        cls.discovery, cls.market = lorcana_v2.read_seed_dir(SEED)

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        first = self.root / "site1"
        self.assertEqual(run(["build", "--seed-dir", str(SEED), "--output-dir", str(first), "--status", "approved",
                              "--review-id", "r1", "--bundled-seed-dir", str(SEED)])[0], 0)
        self.first = signed(next((first / "lorcana/v2/manifests").glob("*.json")))
        # The committed seed folder after a refresh: revision 2's files and its signed manifest.
        later = copy.deepcopy(self.market)
        later["reviewedAt"] = self.market["reviewedAt"] + 86_400
        self.source = self.root / "LorcanaCatalogSeed"
        self.source.mkdir()
        (self.source / "discovery.json").write_bytes(self.discovery)
        (self.source / "market.json").write_text(json.dumps(later))
        second = self.root / "site2"
        status, error = run(["build", "--seed-dir", str(self.source), "--output-dir", str(second), "--revision", "2",
                             "--status", "approved", "--review-id", "r2", "--parent-manifest", str(self.first)])
        self.assertEqual(status, 0, error)
        self.second = signed(next((second / "lorcana/v2/manifests").glob("*.json")))
        (self.source / lorcana_v2.HOSTED_SEED_MANIFEST_NAME).write_bytes(self.second.read_bytes())
        self.output = self.root / "app" / "LorcanaCatalogV2Seed"

    def tearDown(self):
        self.temp.cleanup()

    def build(self) -> tuple[int, str]:
        return run(["build", "--app-bundle", "--seed-dir", str(self.source), "--output-dir", str(self.output),
                    "--hosted-manifest", str(self.source / lorcana_v2.HOSTED_SEED_MANIFEST_NAME)])

    def test_bundles_the_exact_signed_envelope_and_it_becomes_the_anchor(self):
        status, error = self.build()
        self.assertEqual(status, 0, error)
        self.assertEqual((self.output / "manifest.json").read_bytes(), self.second.read_bytes())
        self.assertEqual(lorcana_v2.bundled_anchor_sha256(self.source), self.second.stem)
        self.assertEqual(run(["verify", "--input", str(self.output)])[0], 0)
        self.assertEqual(parity.compare(parity.lorcana(self.source), parity.lorcana(self.output)), [])
        self.assertFalse((self.output / lorcana_v2.HOSTED_SEED_MANIFEST_NAME).exists())
        payload = json.loads(sharding.decode_url(json.loads(self.second.read_bytes())["payload"]))
        self.assertEqual(payload["ancestors"], {"1": self.first.stem})
        self.assertEqual(payload["checkpointBaseSHA256"], lorcana_v2.bundled_anchor_sha256(SEED))

    def test_later_revisions_reach_both_the_refreshed_and_the_generated_anchor(self):
        later = json.loads((self.source / "market.json").read_bytes())
        later["reviewedAt"] += 86_400
        source = self.root / "third"
        source.mkdir()
        (source / "discovery.json").write_bytes(self.discovery)
        (source / "market.json").write_text(json.dumps(later))
        third = self.root / "site3"
        status, error = run(["build", "--seed-dir", str(source), "--output-dir", str(third), "--revision", "3",
                             "--status", "approved", "--review-id", "r3", "--parent-manifest", str(self.second)])
        self.assertEqual(status, 0, error)
        r3 = json.loads((third / "manifest.json").read_bytes())
        # The refreshed app trusts revision 2's digest; an older app the generated seed's digest.
        self.assertEqual(r3["ancestors"], {"1": self.first.stem, "2": self.second.stem})
        self.assertEqual(r3["checkpointBaseSHA256"], lorcana_v2.bundled_anchor_sha256(SEED))

    def test_a_seed_that_does_not_rebuild_the_hosted_manifest_fails_the_build(self):
        drifted = json.loads((self.source / "market.json").read_bytes())
        drifted["reviewedAt"] += 1
        (self.source / "market.json").write_text(json.dumps(drifted))
        status, error = self.build()
        self.assertEqual(status, 1)
        self.assertIn("does not rebuild the hosted revision 2 manifest exactly", error)
        self.assertFalse(self.output.exists())

    def test_only_an_approved_production_signed_revision_can_be_bundled(self):
        envelope = json.loads(self.second.read_bytes())
        payload = json.loads(sharding.decode_url(envelope["payload"]))
        hosted = self.source / lorcana_v2.HOSTED_SEED_MANIFEST_NAME
        for change in ({"payload": sharding.encode_url(sharding.canonical_bytes(dict(payload, status="staged")))},
                       {"keyID": "lorcana-staging-test"}):
            hosted.write_bytes(sharding.canonical_bytes(dict(envelope, **change)))
            with self.assertRaises(ValueError):
                self.build()

    def test_hosted_manifest_requires_app_bundle(self):
        status, _ = run(["build", "--seed-dir", str(self.source), "--output-dir", str(self.output),
                         "--hosted-manifest", str(self.source / lorcana_v2.HOSTED_SEED_MANIFEST_NAME)])
        self.assertEqual(status, 2)


if __name__ == "__main__":
    unittest.main()
