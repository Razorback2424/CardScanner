#!/usr/bin/env python3
"""Every game in sign-and-pack.sh runs the whole signing-to-packaging sequence.

The One Piece v2 run of 2026-12-08 signed and verified, then stopped at the
metadata step: `r2_catalog_publish.py` requires a price scope for scoped
namespaces, and the script never wrote one. These tests read the script's
steps per game and check them against the same rule the metadata step uses,
so a namespace that becomes scoped cannot ship without its scope step.
"""

from __future__ import annotations

from pathlib import Path
import re
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/sign-and-pack.sh"
sys.path.insert(0, str(ROOT / "scripts"))
from cloudflare_cache import SCOPED_CATALOG_NAMESPACES  # noqa: E402

# Signing function → catalog game.
GAMES = {"yugioh": "yugioh", "yugioh-revision-4": "yugioh", "lorcana": "lorcana", "one-piece": "one-piece", "pokemon": "pokemon",
         "pokemon_successor": "pokemon"}


def steps(game: str) -> list[str]:
    """The commands of `sign_<game>`, with continuation lines joined."""
    text = SCRIPT.read_text().replace("\\\n", " ")
    body = re.search(rf"^sign_{re.escape(game)}\(\) {{\n(.*?)^}}", text, re.S | re.M)
    assert body, f"sign_{game} is missing"
    return [" ".join(line.split()) for line in body.group(1).splitlines() if line.strip()
            and not line.strip().startswith("#")]


def index(commands: list[str], pattern: str) -> int:
    found = [i for i, command in enumerate(commands) if re.search(pattern, command)]
    assert len(found) == 1, f"expected one step matching {pattern!r}, found {len(found)}"
    return found[0]


class SignAndPackSequenceTests(unittest.TestCase):
    def test_pokemon_successor_targets_select_the_revision_and_require_the_owner_key(self):
        for revision in (2, 3, 4):
            target = f"pokemon-revision-{revision}"
            with self.subTest(target=target):
                self.assertEqual(steps(target), [f"sign_pokemon_successor {revision}"])
                result = subprocess.run(["/bin/bash", str(SCRIPT), target], env={"PATH": ""},
                                        capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Set POKEMON_V2_PRODUCTION_KEY_RAW", result.stderr)

    def test_every_game_signs_verifies_scopes_writes_metadata_and_packs_in_order(self):
        for function, game in GAMES.items():
            with self.subTest(function=function):
                commands = steps(function)
                metadata = index(commands, r"r2_catalog_publish\.py .*--write-catalog-metadata")
                namespace = re.search(r"--namespace (\S+)", commands[metadata]).group(1)
                self.assertEqual(namespace, f"{game}/v2")
                order = [index(commands, rf"publish_catalog\.py {game} keys "),
                         index(commands, rf"sign-v2 --expected-game {game} --require-production-key true"),
                         index(commands, rf"publish_catalog\.py {game} verify .*--expected-revision")]
                scopes = [i for i, c in enumerate(commands) if "write-catalog-scopes" in c]
                if namespace in SCOPED_CATALOG_NAMESPACES:
                    self.assertEqual(len(scopes), 1, f"{namespace} needs its price scope before metadata")
                    scope = commands[scopes[0]]
                    self.assertIn(f"--namespace {namespace}", scope)
                    self.assertIn(f"--game {SCOPED_CATALOG_NAMESPACES[namespace]}", scope)
                    self.assertIn('--site-root "$work/site"', scope)
                    order += scopes
                else:
                    self.assertEqual(scopes, [], f"{namespace} is not scoped")
                order += [metadata,
                          index(commands, rf"publish_catalog\.py {game} pack \"\$work/site\" "
                                          r"\"\$work/catalog-publish-metadata\.json\""),
                          index(commands, r"^shasum -a 256 .*current\.json")]
                self.assertEqual(order, sorted(order), f"sign_{function} runs its steps out of order")
                self.assertIn('--site "$work/site"', commands[metadata])
                self.assertIn('"$work/catalog-publish-metadata.json"', commands[metadata])

    def test_the_rule_is_the_one_the_metadata_step_enforces(self):
        """Not a copy: `r2_catalog_publish.py` refuses scoped namespaces with this same table."""
        import r2_catalog_publish
        self.assertIs(r2_catalog_publish.SCOPED_CATALOG_NAMESPACES, SCOPED_CATALOG_NAMESPACES)
        self.assertEqual(SCOPED_CATALOG_NAMESPACES.get("one-piece/v2"), "one-piece")
        self.assertNotIn("pokemon/v2", SCOPED_CATALOG_NAMESPACES)

    def test_the_script_parses(self):
        subprocess.run(["bash", "-n", str(SCRIPT)], check=True)


if __name__ == "__main__":
    unittest.main()
