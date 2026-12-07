#!/usr/bin/env python3
"""Yu-Gi-Oh! bundled-seed refresh: bundle a signed hosted revision rebuilt exactly from the committed catalog."""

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
from test_catalog_sharding import _sample_v1_catalog  # noqa: E402
from test_yugioh_v2_revision_chain import _publish, pin_anchor  # noqa: E402


def _run(arguments: list[str]) -> tuple[int, str]:
    stderr = io.StringIO()
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(stderr):
        status = ygo_v2.main(arguments)
    return status, stderr.getvalue()


class YuGiOhV2SeedRefreshTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        self.site = root / "site"
        self.bundled = root / "bundled-catalog.json"
        self.genesis = _sample_v1_catalog()
        self.bundled.write_text(json.dumps(self.genesis))
        _, self.first = _publish(self.site, self.genesis, self.bundled, 1)
        self.later = copy.deepcopy(self.genesis)
        self.later["generation"] = "yugioh-en-later5678"
        self.later["capturedAt"] = "2026-12-10T00:00:00Z"
        self.later["sets"][0]["n"] = "Alpha Set (corrected)"
        _, self.second = _publish(self.site, self.later, self.bundled, 2, parent=self.first)
        # The source folder as committed: the newer v1 catalog and the signed hosted manifest.
        self.source = root / "YuGiOhCatalogSeed"
        self.source.mkdir()
        (self.source / "catalog.json").write_text(json.dumps(self.later))
        (self.source / ygo_v2.HOSTED_SEED_MANIFEST_NAME).write_bytes(self.second.read_bytes())
        self.output = root / "app" / "YuGiOhCatalogSeed"

    def tearDown(self) -> None:
        self.temp.cleanup()

    def _build(self) -> tuple[int, str]:
        return _run(["build", "--app-bundle", "--input", str(self.source / "catalog.json"),
                     "--hosted-manifest", str(self.source / ygo_v2.HOSTED_SEED_MANIFEST_NAME),
                     "--output-dir", str(self.output), "--publication-anchor", str(pin_anchor(self.bundled))])

    def test_bundles_the_exact_signed_envelope_and_its_shards(self) -> None:
        status, error = self._build()
        self.assertEqual(status, 0, error)
        self.assertEqual((self.output / "manifest.json").read_bytes(), self.second.read_bytes())
        payload = json.loads(sharding.decode_url(json.loads(self.second.read_bytes())["payload"]))
        self.assertEqual(payload["revision"], 2)
        self.assertEqual(payload["ancestors"], {"1": self.first.stem})
        self.assertEqual(payload["legacyV1AnchorSHA256"], sharding.sha256_hex(self.bundled.read_bytes()))
        for entry in payload["shards"]:
            shard = (self.output / entry["path"]).read_bytes()
            self.assertEqual(sharding.sha256_hex(shard), entry["sha256"])
        self.assertFalse((self.output / ygo_v2.HOSTED_SEED_MANIFEST_NAME).exists())

    def test_a_catalog_that_does_not_rebuild_the_hosted_manifest_fails_the_build(self) -> None:
        drifted = copy.deepcopy(self.later)
        drifted["sets"][0]["n"] = "Alpha Set (edited after publication)"
        (self.source / "catalog.json").write_text(json.dumps(drifted))
        status, error = self._build()
        self.assertEqual(status, 1)
        self.assertIn("does not rebuild the hosted revision 2 manifest exactly", error)
        self.assertFalse(self.output.exists())

    def test_only_an_approved_hosted_revision_can_be_bundled(self) -> None:
        envelope = json.loads(self.second.read_bytes())
        payload = json.loads(sharding.decode_url(envelope["payload"]))
        payload["status"] = "staged"
        envelope["payload"] = sharding.encode_url(sharding.canonical_bytes(payload))
        (self.source / ygo_v2.HOSTED_SEED_MANIFEST_NAME).write_bytes(sharding.canonical_bytes(envelope))
        with self.assertRaises(ValueError):
            self._build()

    def test_a_refreshed_seed_must_carry_the_pinned_revision_1_anchor(self) -> None:
        other = self.bundled.parent / "other-anchor.json"
        other.write_text(json.dumps({"legacyV1AnchorSHA256": "0" * 64}))
        status, error = _run(["build", "--app-bundle", "--input", str(self.source / "catalog.json"),
                              "--hosted-manifest", str(self.source / ygo_v2.HOSTED_SEED_MANIFEST_NAME),
                              "--output-dir", str(self.output), "--publication-anchor", str(other)])
        self.assertEqual(status, 1)
        self.assertIn("pinned revision 1 anchor", error)
        self.assertFalse(self.output.exists())

    def test_revision_after_a_refresh_keeps_the_pinned_anchor_not_the_refreshed_catalog(self) -> None:
        self.assertEqual(self._build()[0], 0)
        third = copy.deepcopy(self.later)
        third["generation"] = "yugioh-en-third9012"
        third["capturedAt"] = "2026-12-11T00:00:00Z"
        source = self.bundled.parent / "input-3.json"
        source.write_text(json.dumps(third))
        common = ["build", "--input", str(source), "--revision", "3", "--status", "approved",
                  "--review-id", "review-3", "--parent-manifest", str(self.second),
                  "--publication-anchor", str(pin_anchor(self.bundled))]
        status, _ = _run([*common, "--output-dir", str(self.bundled.parent / "tree-3")])
        self.assertEqual(status, 0)
        payload = json.loads((self.bundled.parent / "tree-3" / "manifest.json").read_bytes())
        self.assertEqual(payload["legacyV1AnchorSHA256"], sharding.sha256_hex(self.bundled.read_bytes()))
        self.assertEqual(payload["ancestors"], {"1": self.first.stem, "2": self.second.stem})
        # The refreshed catalog.json is revision 2's, so naming it as the anchor is refused.
        status, error = _run([*common, "--output-dir", str(self.bundled.parent / "tree-3b"),
                              "--bundled-v1", str(self.source / "catalog.json")])
        self.assertEqual(status, 1)
        self.assertIn("different v1 anchor", error)

    def test_hosted_manifest_requires_app_bundle(self) -> None:
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            ygo_v2.main(["build", "--input", str(self.source / "catalog.json"),
                         "--hosted-manifest", str(self.source / ygo_v2.HOSTED_SEED_MANIFEST_NAME),
                         "--output-dir", str(self.output)])


if __name__ == "__main__":
    unittest.main()
