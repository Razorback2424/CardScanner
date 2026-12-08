"""Keep the reviewed production catalog settings in sync with the app and Release gate."""
from pathlib import Path
import plistlib
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
CONFIG = ROOT / "Config"
INFO_PLIST = ROOT / "TradingCardScanner/Info.plist"
RELEASE_GATE = ROOT / ".github/workflows/ios-release-gate.yml"

EXPECTED_PRODUCTION = {
    "MAGIC_CATALOG_V2_ENABLED": "YES",
    "MAGIC_CATALOG_ROLLOUT_MODE": "remote-authority",
    "MAGIC_CATALOG_BASE_URL": "https://catalog.scan-stash.com",
    "YUGIOH_CATALOG_V2_ENABLED": "YES",
    "YUGIOH_CATALOG_V2_ROLLOUT_MODE": "remoteAuthority",
    "YUGIOH_CATALOG_BASE_URL": "https://catalog.scan-stash.com",
    "LORCANA_CATALOG_V2_ENABLED": "YES",
    "LORCANA_CATALOG_V2_ROLLOUT_MODE": "remoteAuthority",
    "LORCANA_CATALOG_BASE_URL": "https://catalog.scan-stash.com",
    "ONE_PIECE_CATALOG_V2_ROLLOUT_MODE": "remoteAuthority",
    "POKEMON_CATALOG_V2_ROLLOUT_MODE": "remoteAuthority",
}
PINS = {
    "MAGIC_CATALOG_PINNED_KEYS": "magic-production-",
    "YUGIOH_CATALOG_PINNED_KEYS": "yugioh-production-",
    "ONE_PIECE_CATALOG_V2_PINNED_KEYS": "one-piece-production-v2-",
    "POKEMON_CATALOG_V2_PINNED_KEYS": "pokemon-production-v2-",
}


def production_settings():
    """Resolves the production xcconfig include chain the way Xcode does for these keys."""
    settings = {}

    def load(name):
        for line in (CONFIG / name).read_text(encoding="utf-8").splitlines():
            include = re.match(r'^#include "([^"]+)"', line)
            if include:
                load(include.group(1))
                continue
            setting = re.match(r"^([A-Z0-9_]+)\s*=\s*(.*?)\s*$", line)
            if setting:
                settings[setting.group(1)] = setting.group(2).replace("/$()/", "//")

    load("PokemonCatalogProduction.xcconfig")
    return settings


class CatalogActivationConfigTests(unittest.TestCase):
    def test_runtime_settings_reach_the_info_plist(self):
        plist = plistlib.loads(INFO_PLIST.read_bytes())
        for key in [*EXPECTED_PRODUCTION, *PINS]:
            self.assertEqual(plist.get(key), f"$({key})", key)

    def test_production_uses_the_reviewed_channel_settings(self):
        settings = production_settings()
        for key, expected in EXPECTED_PRODUCTION.items():
            self.assertEqual(settings.get(key), expected, key)

    def test_production_pins_dedicated_game_keys(self):
        settings = production_settings()
        for key, prefix in PINS.items():
            entries = settings[key].split(",")
            self.assertEqual(len(entries), 1, key)
            self.assertTrue(entries[0].startswith(prefix), key)

    def test_release_gate_checks_the_same_production_values(self):
        gate = RELEASE_GATE.read_text(encoding="utf-8")
        settings = production_settings()
        for key in [*EXPECTED_PRODUCTION, *PINS]:
            self.assertIn(f'"{key}": "{settings[key]}"', gate, key)


if __name__ == "__main__":
    unittest.main()
