"""End-to-end price publication with One Piece and Yu-Gi-Oh! priced from v2 scopes.

Runs the daily pipeline offline: capture R2 scopes, prepare the feed, stage the
v2 build, plan and publish it to an in-memory R2, then rebuild the Firebase
backup and reproduce the exact verified build while keeping the v1 scopes that
rollback clients read.
"""
from contextlib import redirect_stderr, redirect_stdout
import base64
from io import StringIO
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch
from unittest import mock
from urllib.error import HTTPError
from urllib.parse import urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import catalog_hosting_cache as hosting
import market_price_feeds as feeds
import market_price_rollback as rollback
import market_price_v2 as v2
import r2_catalog_publish as r2
from test_market_price_feeds import fixture_envelope, fixture_keys, yugioh_v2_objects

REPO = Path(__file__).resolve().parents[2]
MARKER = "2026-12-08T20:09:21+0000"
NOW = "2026-12-08T21:00:00+00:00"


class PricePublicationPipelineTests(unittest.TestCase):
    def setUp(self):
        keys = patch.object(feeds, "yugioh_pinned_keys", side_effect=fixture_keys)
        keys.start()
        self.addCleanup(keys.stop)
        self.enterContext(patch.object(feeds, "one_piece_v2_pinned_keys",
                                       return_value={"one-piece-fixture": fixture_keys()["yugioh-fixture"]}))
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.enterContext(redirect_stdout(StringIO()))
        empty = self.root / "empty"
        seed, yugioh = yugioh_v2_objects()
        import catalog_sharding as sharding
        from one_piece_catalog_v2 import build_one_piece_v2, v1_payload

        source = (REPO / "TradingCardScanner/OnePieceCatalogSeed/one-piece-catalog-release.json").read_bytes()
        manifest, _ = build_one_piece_v2(source, status="approved", review_id="fixture")
        signed = fixture_envelope(manifest, key_id="one-piece-fixture")
        manifest_sha = feeds.digest(signed)
        pointer = {key: manifest[key] for key in sharding.POINTER_ALL_KEYS if key in manifest}
        pointer.update(manifestPath=f"one-piece/v2/manifests/{manifest_sha}.json", manifestSHA256=manifest_sha,
                       manifestBytes=len(signed), publishedAt=manifest["capturedAt"])
        one_piece_pointer = fixture_envelope(pointer, key_id="one-piece-fixture")
        one_piece_v2 = feeds.scope_document("one-piece", 1, signed, one_piece_pointer, feeds.one_piece_rows(v1_payload(source)))
        # R2 keeps the last v1 scopes for rollback clients: unbound to a pointer
        # and, for Yu-Gi-Oh!, projected from the v1 catalog the v2 release extends.
        self.legacy = {"one-piece": feeds.catalog_scope(REPO, empty, "one-piece"),
                       "yugioh": feeds.scope_document("yugioh", None, b"yugioh/v1 catalog", None,
                                                      feeds.yugioh_rows(seed))}
        self.r2 = dict(yugioh)
        self.r2.update({
            "one-piece/v2/current.json": one_piece_pointer,
            pointer["manifestPath"]: signed,
            f"one-piece/v2/{feeds.SCOPE_FILE}": one_piece_v2,
            f"one-piece/v1/{feeds.SCOPE_FILE}": self.legacy["one-piece"],
            f"yugioh/v1/{feeds.SCOPE_FILE}": self.legacy["yugioh"],
        })
        self.scope = None

    def fetch(self, url, maximum=feeds.MAX_FILE_BYTES, absent_ok=False):
        parsed = urlsplit(url)
        if parsed.netloc == "tcgcsv.com":
            return self.upstream(parsed.path.lstrip("/"))
        origin = f"{parsed.scheme}://{parsed.netloc}"
        raw = self.r2.get(parsed.path.lstrip("/")) if origin == feeds.R2_ORIGIN else None
        if raw is None and not absent_ok:
            raise HTTPError(url, 404, "missing fixture", {}, None)
        if raw is not None and len(raw) > maximum:
            raise ValueError("fixture exceeded read budget")
        return raw

    def upstream(self, path):
        if path == "last-updated.txt":
            return (MARKER + "\n").encode()
        _, category, group, resource = path.split("/")
        products = self.scope[(int(category), int(group))]
        if resource == "products":
            rows = [{"productId": product, "categoryId": int(category), "groupId": int(group),
                     "name": f"Fixture {product}", "extendedData": []} for product in sorted(products)]
            return feeds.packed({"success": True, "errors": [], "totalItems": len(rows), "results": rows})
        rows = [{"productId": product, "subTypeName": lane, "marketPrice": 1.25}
                for product, lanes in sorted(products.items()) for lane in sorted(lanes)]
        return feeds.packed({"success": True, "errors": [], "results": rows})

    def publish_primary(self, pokemon=False):
        candidate = self.root / "price-candidate" / "site"
        feeds.capture_r2_scopes(candidate, self.fetch, one_piece_v2=True, yugioh_v2=True, pokemon_v2=pokemon)
        captures = {game: (candidate / feeds.captured_scope_namespace(candidate, game) / feeds.SCOPE_FILE).read_bytes()
                    for game in feeds.CATALOG_NAMESPACES}
        if pokemon:
            captures["pokemon"] = (candidate / feeds.POKEMON_V2_NAMESPACE / feeds.SCOPE_FILE).read_bytes()
        self.scope = feeds.scope_from_repo(REPO, scopes=captures)
        feeds.prepare(self.scope, self.root / "cache", candidate, fetch=self.fetch,
                      now=lambda: NOW, pause=lambda _: None)
        pointer = v2.stage(candidate)
        feeds.confirm_r2_scopes(candidate, self.fetch)
        # The primary publisher plans only prices; scopes stay read-only inputs.
        objects = r2.plan(candidate, r2.HostingRules.load(), prices_only=True)
        self.assertTrue(objects and all(item["key"].startswith("market-prices/") for item in objects))
        for item in objects:
            self.r2[item["key"]] = item["path"].read_bytes()
        return candidate, pointer

    def back_up(self, candidate):
        """The Firebase job: legacy prices from the artifact, v1 scopes for rollback."""
        backup = self.root / "publisher" / "site"
        shutil.copytree(candidate / feeds.NAMESPACE, backup / feeds.NAMESPACE)
        feeds.write_catalog_scopes(REPO, backup, fetch=self.fetch)
        hosting.confirm_r2_scopes_match(backup, fetch=self.fetch)
        feeds.check_catalog_scopes(backup, candidate, fetch=self.fetch)
        return backup

    def test_backup_reproduces_the_exact_v2_scoped_build_and_keeps_v1_rollback_scopes(self):
        candidate, pointer = self.publish_primary()
        expected = feeds.packed(pointer)
        self.assertEqual(self.r2[v2.LATEST], expected)
        _, files = rollback.read_build(feeds.R2_ORIGIN, pointer["build"], self.fetch)
        self.assertEqual(files["scopes/yugioh.json"], (candidate / "yugioh/v2" / feeds.SCOPE_FILE).read_bytes())
        self.assertEqual(files["scopes/one-piece.json"], (candidate / "one-piece/v2" / feeds.SCOPE_FILE).read_bytes())

        backup = self.back_up(candidate)
        # The defect: restaging from the backup's own (v1) scopes cannot
        # reproduce a build that was prepared from v2 scopes.
        unfixed = shutil.copytree(backup, self.root / "unfixed")
        with self.assertRaisesRegex(ValueError, "does not reproduce|do not match authorized"):
            rollback.prepare(unfixed, {pointer["build"]}, expected, self.fetch)

        self.assertEqual(rollback.prepare(backup, {pointer["build"]}, expected, self.fetch,
                                          scopes_root=candidate), pointer)
        for game, (_, namespace) in feeds.CATALOG_NAMESPACES.items():
            self.assertEqual((backup / namespace / feeds.SCOPE_FILE).read_bytes(), self.legacy[game])
        staged = backup / rollback.BUILDS / pointer["build"]
        self.assertEqual((staged / "scopes/yugioh.json").read_bytes(), files["scopes/yugioh.json"])
        self.assertEqual(rollback.history((backup / rollback.HISTORY).read_bytes()), {pointer["build"]})

        # Legacy (v1) price clients keep every group the legacy scope names.
        legacy_groups = set(feeds.validate_catalog_scope(self.legacy["yugioh"], "yugioh"))
        index = json.loads((backup / feeds.NAMESPACE / "index.json").read_bytes())
        published = {int(row["path"].split("/")[2]) for row in index["files"] if row["path"].startswith("tcgplayer/2/")}
        self.assertLessEqual(legacy_groups, published)

    def test_backup_refuses_scopes_that_no_longer_match_r2(self):
        candidate, pointer = self.publish_primary()
        pointer_key = "one-piece/v2/current.json"
        self.r2[pointer_key] = b'{"fixture":"one-piece/v2 revision 2"}'
        with self.assertRaisesRegex(ValueError, "one-piece (price scope changed|scope does not match)"):
            self.back_up(candidate)

    def publish_pokemon_fixture(self, extra=()):
        """Sign a Pokémon v2 revision 2 fixture with the reviewed bindings plus `extra` rows."""
        import catalog_sharding as sharding
        import pokemon_catalog_v2 as pk

        inputs = pk.read_inputs(REPO)
        inputs["marketMappings"] = sorted([*pk.reviewed_market_mappings(REPO, inputs["finish"]), *extra],
                                          key=lambda row: (row["cardID"], row["variantID"]))
        manifest, shards = pk.build_pokemon_v2(inputs, revision=2, status="approved", review_id="fixture")
        key_id = "pokemon-production-v2-fixture"
        signed = fixture_envelope(manifest, key_id=key_id)
        manifest_sha = feeds.digest(signed)
        pointer = {field: manifest[field] for field in sharding.POINTER_ALL_KEYS if field in manifest}
        pointer.update(manifestPath=f"pokemon/v2/manifests/{manifest_sha}.json", manifestSHA256=manifest_sha,
                       manifestBytes=len(signed), publishedAt=manifest["capturedAt"])
        meta = next(entry["path"] for entry in manifest["shards"] if entry["id"] == "finish-evidence")
        self.r2.update({"pokemon/v2/current.json": fixture_envelope(pointer, key_id=key_id),
                        pointer["manifestPath"]: signed, meta: shards[meta]})
        keys = {key_id: base64.b64encode(fixture_keys()["yugioh-fixture"]).decode()}
        return meta, shards, patch("publish_catalog.pokemon_keys", return_value=keys)

    def test_backup_reproduces_a_build_with_an_authenticated_pokemon_scope(self):
        meta, shards, keys = self.publish_pokemon_fixture()
        with keys:
            candidate, active = self.publish_primary(pokemon=True)
            backup = self.back_up(candidate)
            expected = feeds.packed(active)
            _, files = rollback.read_build(feeds.R2_ORIGIN, active["build"], self.fetch)
            self.assertEqual(files[v2.POKEMON_SCOPE], (candidate / feeds.POKEMON_V2_NAMESPACE / feeds.SCOPE_FILE).read_bytes())
            self.assertEqual(rollback.prepare(backup, {active["build"]}, expected, self.fetch, scopes_root=candidate), active)
            self.assertIn(f"/{rollback.BUILDS}{active['build']}/{v2.POKEMON_SCOPE}",
                          rollback.local_build_expected_paths(backup, active["build"]))
            self.r2[meta] = shards[meta].replace(b'"marketMappings"', b'"MarketMappings"')
            with self.assertRaisesRegex(ValueError, "failed their integrity check"):
                feeds.confirm_r2_scopes(candidate, self.fetch)

    def test_gate_l4_holds_wider_signed_pokemon_mappings_out_of_the_distributed_scope(self):
        # A future signed revision maps a printing in a group the feed has never carried.
        wider = {"cardID": "sv01-1", "setID": "sv01", "variantID": "normal", "groupID": 22873,
                 "productID": 477051, "lane": "Normal", "number": "001/198", "marketName": "Pineco",
                 "allowsMissingMarketNumber": False}
        _, _, keys = self.publish_pokemon_fixture([wider])
        cleared, reviewed = feeds.pokemon_scope_policy()
        self.assertFalse(cleared, "L4 is not recorded as cleared; the committed control must stay off")
        with keys:
            # Default: exactly today's reviewed lanes, and the publisher runs end to end.
            candidate, _ = self.publish_primary(pokemon=True)
            scope = feeds.validate_catalog_scope(
                (candidate / feeds.POKEMON_V2_NAMESPACE / feeds.SCOPE_FILE).read_bytes(), "pokemon")
            self.assertEqual(scope, reviewed)
            self.assertNotIn(22873, scope)
            feeds.confirm_r2_scopes(candidate, self.fetch)

            # Clearing requires the owner's dated record; then the signed scope widens.
            policy = json.loads(feeds.POKEMON_SCOPE_POLICY.read_bytes())
            path = self.root / "policy.json"
            path.write_bytes(feeds.packed(dict(policy, distributionCleared=True)))
            with patch.object(feeds, "POKEMON_SCOPE_POLICY", path):
                with self.assertRaisesRegex(ValueError, "requires clearedOn"):
                    feeds.pokemon_v2_scope(self.fetch)
                path.write_bytes(feeds.packed(dict(policy, distributionCleared=True, clearedOn="2027-01-01",
                                                   record="fixture owner record")))
                widened = feeds.validate_catalog_scope(feeds.pokemon_v2_scope(self.fetch), "pokemon")
            self.assertEqual(widened[22873], {477051: {"Normal"}})
            self.assertEqual({group: products for group, products in widened.items() if group != 22873}, reviewed)

    def test_gate_l4_reviewed_scope_is_exactly_the_revision_2_bindings(self):
        import pokemon_catalog_v2 as pk

        inputs = pk.read_inputs(REPO)
        rows = pk.reviewed_market_mappings(REPO, inputs["finish"])
        expected = {}
        for row in rows:
            expected.setdefault(row["groupID"], {}).setdefault(row["productID"], set()).add(row["lane"])
        self.assertEqual(len(rows), 301)
        self.assertEqual(feeds.pokemon_scope_policy()[1], expected)
        self.assertEqual(len(expected), 7)

    def test_one_piece_scope_must_match_signed_printings_even_with_the_correct_pointer_digest(self):
        key = f"one-piece/v2/{feeds.SCOPE_FILE}"
        amended = json.loads(self.r2[key])
        amended["groups"] = amended["groups"][1:]
        self.r2[key] = feeds.packed(amended)
        with self.assertRaisesRegex(ValueError, "scope changed from its signed v2 catalog"):
            feeds.read_r2_scope("one-piece", feeds.ONE_PIECE_V2_NAMESPACE, self.fetch)

    def test_prepare_cli_requires_the_verified_scope_artifact(self):
        argv = ["market_price_rollback.py", "prepare", "--site-root", str(self.root),
                "--r2-inventory", str(self.root / "inventory.json"),
                "--primary-pointer", str(self.root / "latest.json")]
        with mock.patch.object(sys, "argv", argv), redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            rollback.main()


if __name__ == "__main__":
    unittest.main()
