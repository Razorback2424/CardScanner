#!/usr/bin/env python3
"""Completion plan B3: publication and rollback refuse to orphan a held printing."""

from __future__ import annotations

import contextlib
import copy
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import catalog_compatibility as compat  # noqa: E402
import catalog_sharding as sharding  # noqa: E402
import yugioh_catalog_v2 as ygo_v2  # noqa: E402
from test_catalog_sharding import _sample_v1_catalog  # noqa: E402
from test_yugioh_v2_revision_chain import _publish  # noqa: E402


def _raw_deflate(text: str) -> bytes:
    compressor = zlib.compressobj(wbits=-zlib.MAX_WBITS)
    return compressor.compress(text.encode()) + compressor.flush()


class CatalogCompatibilityTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.catalog = _sample_v1_catalog()
        self.ids = sorted(ygo_v2.printing_identities(self.catalog))
        self.baselines = self.root / "baselines"
        self.baselines.mkdir()
        (self.baselines / "yugioh.txt.zlib").write_bytes(_raw_deflate("\n".join(self.ids) + "\n"))
        self.target = self.root / "catalog.json"
        self.target.write_text(json.dumps(self.catalog))

    def tearDown(self) -> None:
        self.temp.cleanup()

    def _missing(self, target: Path, **kwargs) -> list[str]:
        return compat.missing_ids("yugioh", target, baseline_directory=self.baselines, **kwargs)

    def test_a_catalog_that_keeps_every_held_printing_passes(self) -> None:
        self.assertEqual(self._missing(self.target), [])
        grown = copy.deepcopy(self.catalog)
        extra = copy.deepcopy(grown["printings"][0])
        extra["id"] = "00000000-0000-4000-8000-0000000000aa"
        extra["c"] = "NEW-EN001"
        grown["printings"].append(extra)
        self.target.write_text(json.dumps(grown))
        self.assertEqual(self._missing(self.target), [], "Additions are fine")

    def test_a_dropped_baseline_printing_fails_and_is_named(self) -> None:
        shrunk = copy.deepcopy(self.catalog)
        dropped = shrunk["printings"].pop()
        self.target.write_text(json.dumps(shrunk))
        self.assertEqual(self._missing(self.target), [dropped["id"].lower()])

    def test_a_supplied_id_list_fails_when_the_revert_target_lacks_an_owned_printing(self) -> None:
        owned = self.root / "owned-ids.txt"
        owned.write_text("# exported owned printings\n" + self.ids[0].upper() + "\n"
                         "00000000-0000-4000-8000-0000000000bb\n")
        self.assertEqual(self._missing(self.target, use_baseline=False, id_lists=[owned]),
                         ["00000000-0000-4000-8000-0000000000bb"])

    def test_the_id_list_is_redacted_ids_only(self) -> None:
        bad = self.root / "bad.txt"
        bad.write_text("Blue-Eyes White Dragon\n")
        with self.assertRaisesRegex(compat.CompatibilityError, "not a printing UUID"):
            self._missing(self.target, use_baseline=False, id_lists=[bad])

    def test_reads_a_published_site_through_its_pointer_and_a_content_addressed_manifest(self) -> None:
        site = self.root / "site"
        bundled = self.root / "bundled.json"
        bundled.write_text(json.dumps(self.catalog))
        _, manifest = _publish(site, self.catalog, bundled, 1)
        self.assertEqual(self._missing(manifest), [])
        envelope = json.loads(manifest.read_bytes())
        pointer = site / "yugioh/v2/current.json"
        payload = {"manifestPath": str(manifest.relative_to(site))}
        pointer.write_bytes(json.dumps({**envelope, "payload": sharding.encode_url(
            json.dumps(payload).encode())}).encode())
        self.assertEqual(self._missing(site), [])

    def test_cli_exit_codes(self) -> None:
        shrunk = copy.deepcopy(self.catalog)
        shrunk["printings"].pop()
        broken = self.root / "broken.json"
        broken.write_text(json.dumps(shrunk))
        original = compat.BASELINE_DIRECTORY
        compat.BASELINE_DIRECTORY = self.baselines
        try:
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                ok = compat.main(["yugioh", "--target", str(self.target)])
                refused = compat.main(["yugioh", "--target", str(broken)])
                unreadable = compat.main(["yugioh", "--target", str(self.root / "missing.json")])
        finally:
            compat.BASELINE_DIRECTORY = original
        self.assertEqual((ok, refused, unreadable), (0, 1, 2))


if __name__ == "__main__":
    unittest.main()
