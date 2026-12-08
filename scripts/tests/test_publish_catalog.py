#!/usr/bin/env python3
"""The shared catalog publication tool keeps each game's pins and trusted anchors."""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import magic_v2_release  # noqa: E402
import publish_catalog as tool  # noqa: E402


def sha(path):
    return tool.file_sha256(ROOT / path)


class PublishCatalogTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_keys_come_from_each_games_committed_production_pin(self):
        ygo = self.root / "ygo.json"
        self.assertEqual(tool.main(["yugioh", "keys", str(ygo)]), 0)
        self.assertEqual(list(json.loads(ygo.read_text())), ["yugioh-production-2026-12-06-01"])
        magic, reference = self.root / "magic.json", self.root / "reference.json"
        self.assertEqual(tool.main(["magic", "keys", str(magic)]), 0)
        magic_v2_release.write_keys(tool.GAMES["magic"].pin_file, reference)
        self.assertEqual(json.loads(magic.read_text()), json.loads(reference.read_text()))

    def test_anchors_match_what_each_app_bundles(self):
        seed = str(ROOT / "TradingCardScanner/YuGiOhCatalogSeed/catalog.json")
        verifier, publisher = tool.yugioh_anchors(False)
        self.assertEqual(verifier[:2], ["--bundle", seed])
        self.assertEqual(publisher[:2], ["--sharded-bundle", seed])
        hosted = ROOT / "TradingCardScanner/YuGiOhCatalogSeed/hosted-manifest.json"
        if hosted.is_file():
            self.assertEqual(verifier[2:], ["--bundled-anchor", tool.file_sha256(hosted)])
        with self.assertRaises(ValueError):
            tool.yugioh_anchors(True)
        anchor = sha("TradingCardScanner/MagicCatalogV2Seed/manifest.json")
        self.assertEqual(tool.magic_anchors(False), (["--bundled-anchor", anchor], ["--sharded-bundled-anchor", anchor]))
        self.assertEqual(tool.magic_anchors(True), (["--genesis", "true"], ["--sharded-genesis"]))

    def run_with_fake_tools(self, argv):
        calls = []

        def fake_run(command, check=False):
            calls.append([str(part) for part in command])
            return subprocess.CompletedProcess(command, 0)

        publisher = self.root / "catalog-publisher"
        with patch.object(tool.subprocess, "run", side_effect=fake_run):
            code = tool.main([*argv, "--publisher", str(publisher)])
        return code, calls

    def test_yugioh_verify_runs_the_signed_verifier_then_the_compatibility_check(self):
        code, calls = self.run_with_fake_tools(["yugioh", "verify", "--site", "site", "--expected-revision", "2"])
        self.assertEqual(code, 0)
        self.assertEqual(calls[0][1:2], ["verify-v2"])
        self.assertIn("--require-production-key", calls[0])
        self.assertEqual(calls[0][-2:], ["--expected-revision", "2"])
        self.assertIn("--bundle", calls[0])
        pinned = json.loads((ROOT / "publisher/yugioh/v2-publication-anchor.json").read_text())["legacyV1AnchorSHA256"]
        self.assertEqual(calls[1][1:2], ["verify-v2"])
        self.assertIn("--legacy-v1-anchor", calls[1])
        self.assertEqual(calls[1][calls[1].index("--legacy-v1-anchor") + 1], pinned)
        self.assertNotIn("--bundle", calls[1])
        self.assertEqual(calls[2][1:], [str(ROOT / "scripts/catalog_compatibility.py"), "yugioh", "--target", "site"])

    def test_magic_publish_uses_its_namespace_anchor_and_dry_run(self):
        code, calls = self.run_with_fake_tools(["magic", "publish", "--site", "site", "--metadata", "m.json",
                                                "--public-base", "https://example.test", "--dry-run"])
        self.assertEqual(code, 0)
        self.assertEqual(len(calls), 1)
        command = calls[0]
        self.assertEqual(command[command.index("--primary-catalog") + 1], "magic/v2")
        self.assertIn("--sharded-bundled-anchor", command)
        self.assertNotIn("--sharded-bundle", command)
        self.assertEqual(command[-1], "--dry-run")
        self.assertIn("--verify-all", command)

    def test_magic_genesis_publish_has_no_bundled_anchor(self):
        code, calls = self.run_with_fake_tools(["magic", "publish", "--site", "site", "--metadata", "m.json",
                                                "--public-base", "https://example.test", "--genesis"])
        self.assertEqual(code, 0)
        self.assertIn("--sharded-genesis", calls[0])
        self.assertNotIn("--sharded-bundled-anchor", calls[0])

    def test_genesis_is_refused_for_yugioh(self):
        code, calls = self.run_with_fake_tools(["yugioh", "verify", "--site", "site", "--genesis"])
        self.assertEqual((code, calls), (2, []))


class DedicatedV2KeyTests(unittest.TestCase):
    """One Piece and Pokémon v2 need their own pinned key, never the game's v1 key."""

    V1 = {"one-piece": ("OnePieceCatalogProduction.xcconfig", "ONE_PIECE_CATALOG_PINNED_KEYS",
                        "ONE_PIECE_CATALOG_V2_PINNED_KEYS", "one-piece-production-v2-", tool.one_piece_keys),
          "pokemon": ("PokemonCatalogProduction.xcconfig", "POKEMON_CATALOG_PINNED_KEYS",
                      "POKEMON_CATALOG_V2_PINNED_KEYS", "pokemon-production-v2-", tool.pokemon_keys)}

    @staticmethod
    def encode(raw: bytes) -> str:
        import base64
        return base64.urlsafe_b64encode(raw).decode().rstrip("=")

    def parse(self, game: str, pin: str):
        v1_file, v1_setting, setting, _, keys = self.V1[game]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / v1_file).write_text(f"{v1_setting} = v1-key:{self.encode(bytes(range(32)))}\n")
            (root / "v2.xcconfig").write_text(f"// pin\n{setting} = {pin}\n")
            return keys(root / "v2.xcconfig")

    def test_a_dedicated_pin_parses_and_v1_reuse_or_bad_ids_are_refused(self):
        fresh = self.encode(bytes([7] * 32))
        for game, (_, _, _, prefix, _) in self.V1.items():
            with self.subTest(game=game):
                self.assertEqual(list(self.parse(game, f"{prefix}2026-12-08-01:{fresh}")), [f"{prefix}2026-12-08-01"])
                for pin in ("", f"{prefix}2026-12-08-01:{self.encode(bytes(range(32)))}",
                            f"{game}-production-2026-12-08-01:{fresh}", f"{prefix}x:{self.encode(bytes(31))}",
                            f"{prefix}a:{fresh},{prefix}a:{fresh}"):
                    with self.assertRaises(ValueError):
                        self.parse(game, pin)

    def test_the_committed_pins_are_the_owner_generated_v2_keys(self):
        for game, key_id in (("one-piece", "one-piece-production-v2-2026-12-08-01"),
                             ("pokemon", "pokemon-production-v2-2026-12-08-01")):
            with self.subTest(game=game):
                keys = self.V1[game][4](tool.GAMES[game].pin_file)
                self.assertEqual(list(keys), [key_id])


class LorcanaPublicationTests(unittest.TestCase):
    """Lorcana joins the shared tool: an empty pin refuses, and the anchor is what the app bundles."""

    setUp = PublishCatalogTests.setUp
    run_with_fake_tools = PublishCatalogTests.run_with_fake_tools

    def test_lorcana_pin_slot_refuses_empty_and_exports_the_production_pin(self):
        output = self.root / "keys.json"
        self.assertEqual(tool.main(["lorcana", "keys", str(output)]), 0)
        self.assertEqual(list(json.loads(output.read_text())), ["lorcana-production-2026-12-07-01"])
        source = self.root / "LorcanaCatalogV2.swift"
        source.write_text("static let productionPins: [String: String] = [:]")
        with self.assertRaisesRegex(ValueError, "No Lorcana production key"):
            tool.lorcana_keys(source)
        pin = "B" * 43
        source.write_text('static let productionPins: [String: String] = [\n    "lorcana-production-2026-12-07-01": "%s",\n]' % pin)
        self.assertEqual(list(tool.lorcana_keys(source)), ["lorcana-production-2026-12-07-01"])
        source.write_text('static let productionPins: [String: String] = ["lorcana-staging-01": "%s"]' % pin)
        with self.assertRaises(ValueError):
            tool.lorcana_keys(source)

    def test_lorcana_anchor_is_the_bundled_seed_and_has_no_genesis(self):
        import lorcana_catalog_v2
        anchor = lorcana_catalog_v2.bundled_anchor_sha256(ROOT / "TradingCardScanner/LorcanaCatalogSeed")
        self.assertEqual(tool.lorcana_anchors(False), (["--bundled-anchor", anchor], ["--sharded-bundled-anchor", anchor]))
        with self.assertRaises(ValueError):
            tool.lorcana_anchors(True)

    def test_lorcana_publish_uses_its_namespace_and_anchor(self):
        with patch.object(tool, "write_keys"):
            code, calls = self.run_with_fake_tools(["lorcana", "publish", "--site", "site", "--metadata", "m.json",
                                                    "--public-base", "https://example.test", "--dry-run"])
        self.assertEqual(code, 0)
        command = calls[0]
        self.assertEqual(command[command.index("--primary-catalog") + 1], "lorcana/v2")
        self.assertIn("--sharded-bundled-anchor", command)
        self.assertEqual(len(calls), 1, "No held-printing compatibility step for Lorcana")

    def test_lorcana_namespace_is_hosted_like_the_other_sharded_games(self):
        import cloudflare_cache
        import r2_catalog_publish
        self.assertIn("lorcana/v2", r2_catalog_publish.SHARDED_NAMESPACES)
        self.assertIn("lorcana/v2", cloudflare_cache.PRIMARY_CATALOG_NAMESPACES)
        workflow = (ROOT / ".github/workflows/catalog-publication.yml").read_text()
        self.assertIn("options: [yugioh, magic, lorcana, one-piece, pokemon]", workflow)


if __name__ == "__main__":
    unittest.main()
