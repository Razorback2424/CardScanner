#!/usr/bin/env python3
"""Yu-Gi-Oh! v2 revision N + 1: ancestry from the published parent and the app's transition rules."""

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
sys.path.insert(0, str(Path(__file__).resolve().parent))
import catalog_sharding as sharding  # noqa: E402
import yugioh_catalog_v2 as ygo_v2  # noqa: E402
from test_catalog_sharding import PRINT_1_UUID, _sample_v1_catalog  # noqa: E402


def pin_anchor(bundled: Path) -> Path:
    """A publication anchor file pinning `bundled` as revision 1's v1 catalog."""
    path = bundled.parent / f"{bundled.stem}-publication-anchor.json"
    path.write_text(json.dumps({"legacyV1AnchorSHA256": sharding.sha256_hex(bundled.read_bytes())}))
    return path


def _publish(site: Path, catalog: dict, bundled: Path, revision: int, parent: Path | None = None) -> tuple[int, Path]:
    """Build an approved revision and store a structurally signed manifest, as R2 serves it."""
    source = site.parent / f"input-{revision}.json"
    source.write_text(json.dumps(catalog))
    tree = site.parent / f"tree-{revision}"
    arguments = ["build", "--input", str(source), "--output-dir", str(tree), "--revision", str(revision),
                 "--status", "approved", "--review-id", f"review-{revision}", "--bundled-v1", str(bundled),
                 "--publication-anchor", str(pin_anchor(bundled))]
    if parent is not None:
        arguments += ["--parent-manifest", str(parent)]
    stderr = io.StringIO()
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(stderr):
        status = ygo_v2.main(arguments)
    if status != 0:
        return status, Path(stderr.getvalue())
    payload = json.loads((tree / "manifest.json").read_bytes())
    envelope = sharding.canonical_bytes({
        "keyID": "yugioh-production-test",
        "payload": sharding.encode_url(sharding.canonical_bytes(payload)),
        "signature": sharding.encode_url(bytes(64)),
    })
    for shard in (tree / "yugioh/v2/shards").iterdir():
        target = site / "yugioh/v2/shards" / shard.name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(shard.read_bytes())
    manifest = site / "yugioh/v2/manifests" / f"{sharding.sha256_hex(envelope)}.json"
    manifest.parent.mkdir(parents=True, exist_ok=True)
    manifest.write_bytes(envelope)
    return 0, manifest


class YuGiOhV2RevisionChainTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        self.site = root / "site"
        self.bundled = root / "bundled-catalog.json"
        self.genesis = _sample_v1_catalog()
        self.bundled.write_text(json.dumps(self.genesis))

    def tearDown(self) -> None:
        self.temp.cleanup()

    def _later(self) -> dict:
        catalog = copy.deepcopy(self.genesis)
        catalog["generation"] = "yugioh-en-later5678"
        catalog["capturedAt"] = "2026-12-10T00:00:00Z"
        return catalog

    def test_revision_names_its_parent_full_ancestry_and_the_bundled_anchor(self) -> None:
        _, first = _publish(self.site, self.genesis, self.bundled, 1)
        corrected = self._later()
        corrected["sets"][0]["n"] = "Alpha Set (corrected)"
        _, second = _publish(self.site, corrected, self.bundled, 2, parent=first)
        third_input = self._later()
        third_input["capturedAt"] = "2026-12-11T00:00:00Z"
        third_input["generation"] = "yugioh-en-third9012"
        _, third = _publish(self.site, third_input, self.bundled, 3, parent=second)

        payload = json.loads(sharding.decode_url(json.loads(third.read_bytes())["payload"]))
        self.assertEqual(payload["parentRevision"], 2)
        self.assertEqual(payload["parentManifestSHA256"], second.stem)
        self.assertEqual(payload["ancestors"], {"1": first.stem, "2": second.stem})
        self.assertEqual(payload["legacyV1AnchorSHA256"], sharding.sha256_hex(self.bundled.read_bytes()))

    def test_refuses_what_the_app_would_reject(self) -> None:
        _, first = _publish(self.site, self.genesis, self.bundled, 1)
        cases = {
            "printing(s) dropped": lambda c: c["printings"].pop(),
            "identity change": lambda c: c["printings"][0].update(r="Secret Rare"),
            "capturedAt moves backwards": lambda c: c.update(capturedAt="2026-11-01T00:00:00Z"),
        }
        for message, edit in cases.items():
            with self.subTest(message):
                candidate = self._later()
                edit(candidate)
                status, error = _publish(self.site, candidate, self.bundled, 2, parent=first)
                self.assertEqual(status, 1)
                self.assertIn(message, str(error))

    def test_fix_forward_keeps_every_printing_and_may_correct_display_fields(self) -> None:
        _, first = _publish(self.site, self.genesis, self.bundled, 1)
        corrected = self._later()
        corrected["printings"][0]["img"] = "https://images.example/corrected_200w.jpg"
        corrected["cards"][0]["n"] = "Blue-Eyes White Dragon"
        self.assertEqual(ygo_v2.transition_problems(self.genesis, corrected), [])
        self.assertEqual(_publish(self.site, corrected, self.bundled, 2, parent=first)[0], 0)

    def test_parent_must_be_the_immediately_preceding_published_manifest(self) -> None:
        _, first = _publish(self.site, self.genesis, self.bundled, 1)
        with self.assertRaisesRegex(ValueError, "immediately follow"):
            ygo_v2.load_parent_release(first, 3)
        moved = self.site.parent / f"{first.stem}.json"
        moved.write_bytes(first.read_bytes())
        with self.assertRaisesRegex(ValueError, "published tree"):
            ygo_v2.load_parent_release(moved, 2)

    def test_reference_printing_may_gain_a_market_binding(self) -> None:
        later = self._later()
        old = ygo_v2.printing_identities(self.genesis)
        new = ygo_v2.printing_identities(later)
        ref = next(pid for pid, row in old.items() if row["isReference"])
        new[ref] = {**new[ref], "productID": 90001, "marketGroupID": 100}
        self.assertTrue(ygo_v2._preserves_identity(new[ref], old[ref]))
        self.assertFalse(ygo_v2._preserves_identity({**new[PRINT_1_UUID], "productID": 1}, old[PRINT_1_UUID]))

    def test_later_revisions_inherit_the_revision_one_anchor_after_a_seed_refresh(self) -> None:
        _, first = _publish(self.site, self.genesis, self.bundled, 1)
        # After a refresh the app's catalog.json is revision 2's, not the revision 1 anchor.
        refreshed = self.site.parent / "refreshed-seed.json"
        refreshed.write_text(json.dumps(self._later()))
        status, error = _publish(self.site, self._later(), refreshed, 2, parent=first)
        self.assertEqual(status, 1)
        self.assertIn("different v1 anchor", str(error))

        source = self.site.parent / "input-inherit.json"
        source.write_text(json.dumps(self._later()))
        tree = self.site.parent / "tree-inherit"
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(ygo_v2.main(["build", "--input", str(source), "--output-dir", str(tree),
                                          "--revision", "2", "--status", "approved", "--review-id", "r",
                                          "--parent-manifest", str(first),
                                          "--publication-anchor", str(pin_anchor(self.bundled))]), 0)
        payload = json.loads((tree / "manifest.json").read_bytes())
        self.assertEqual(payload["legacyV1AnchorSHA256"], sharding.sha256_hex(self.bundled.read_bytes()))

    def test_approved_later_revision_requires_its_parent(self) -> None:
        source = self.site.parent / "input.json"
        source.write_text(json.dumps(self._later()))
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            ygo_v2.main(["build", "--input", str(source), "--output-dir", str(self.site.parent / "out"),
                         "--revision", "2", "--status", "approved", "--review-id", "r",
                         "--bundled-v1", str(self.bundled)])


if __name__ == "__main__":
    unittest.main()
