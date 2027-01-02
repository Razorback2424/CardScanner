import base64
import copy
import gzip
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from urllib.error import HTTPError, URLError

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import market_price_feeds as feeds


def response_body(body, encoding=None):
    response = io.BytesIO(body)
    response.headers = {"Content-Encoding": encoding} if encoding else {}
    return response


def legacy_r2(scope):
    """R2 with no yugioh/v1 pointer (D2 retired it) and its last legacy scope."""
    def fetch(url, maximum=None, absent_ok=False):
        if url == f"{feeds.R2_ORIGIN}/yugioh/v1/{feeds.SCOPE_FILE}":
            return scope
        if url == f"{feeds.R2_ORIGIN}/yugioh/v1/current.json" and absent_ok:
            return None
        raise AssertionError(f"Unexpected read: {url}")
    return fetch


_FIXTURE_KEY = {}


def fixture_signing_key():
    """A throwaway Ed25519 key, generated once per test process with OpenSSL."""
    import subprocess
    if not _FIXTURE_KEY:
        directory = Path(tempfile.mkdtemp(prefix="yugioh-fixture-key-"))
        private = directory / "key.pem"
        subprocess.run([feeds.openssl3(), "genpkey", "-algorithm", "ed25519", "-out", str(private)], check=True,
                       capture_output=True)
        public = subprocess.run([feeds.openssl3(), "pkey", "-in", str(private), "-pubout", "-outform", "DER"],
                                check=True, capture_output=True).stdout
        _FIXTURE_KEY.update(private=private, public=public[-32:])
    return _FIXTURE_KEY


def fixture_keys():
    return {"yugioh-fixture": fixture_signing_key()["public"]}


def fixture_envelope(payload, key_id="yugioh-fixture"):
    import subprocess
    import catalog_sharding as sharding
    raw = sharding.canonical_bytes(payload)
    key = fixture_signing_key()
    with tempfile.NamedTemporaryFile() as message:
        message.write(raw)
        message.flush()
        signature = subprocess.run([feeds.openssl3(), "pkeyutl", "-sign", "-inkey", str(key["private"]), "-rawin",
                                    "-in", message.name], check=True, capture_output=True).stdout
    encoded = base64.urlsafe_b64encode(raw).decode().rstrip("=")
    return sharding.canonical_bytes({"keyID": key_id, "payload": encoded,
                                     "signature": base64.urlsafe_b64encode(signature).decode().rstrip("=")})


def yugioh_v2_objects(*, include_price_scope=False):
    """A small approved Yu-Gi-Oh! v2 release laid out as R2 serves it."""
    import importlib.util
    import catalog_sharding as sharding
    import yugioh_catalog_v2 as ygo_v2
    scripts = Path(__file__).resolve().parents[1]
    spec = importlib.util.spec_from_file_location("ygo_scope_builder", scripts / "build_yugioh_catalog.py")
    builder = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(builder)
    f = json.loads((scripts / "fixtures/yugioh/catalog.json").read_text())
    seed = builder.build(f["groups"], {1: f["products"]}, {1: f["prices"]}, f["cards"],
                         {"12206212": ["Harpie's Brother"]}, {}, "2026-10-20T00:00:00Z", floor=1,
                         price_provenance={1: {"h": "a" * 64, "s": "2026-10-20T00:00:00Z", "st": "capturedAt"}})[0]
    manifest, shards = ygo_v2.build_yugioh_v2_from_v1(seed, revision=3, status="approved", review_id="fixture-review",
                                                      legacy_v1_anchor_sha256="b" * 64, strict=False,
                                                      include_price_scope=include_price_scope)
    manifest_bytes = fixture_envelope(manifest)
    manifest_sha = sharding.sha256_hex(manifest_bytes)
    pointer = {key: manifest[key] for key in sharding.POINTER_ALL_KEYS if key in manifest}
    pointer.update(manifestPath=f"yugioh/v2/manifests/{manifest_sha}.json", manifestSHA256=manifest_sha,
                   manifestBytes=len(manifest_bytes), publishedAt="2026-10-20T00:05:00Z")
    objects = {"yugioh/v2/current.json": fixture_envelope(pointer), pointer["manifestPath"]: manifest_bytes}
    objects.update(shards)
    return seed, objects


def r2_objects(objects):
    def fetch(url, maximum=None, absent_ok=False):
        key = url.removeprefix(feeds.R2_ORIGIN + "/")
        if key not in objects:
            if absent_ok:
                return None
            raise AssertionError(f"Unexpected read: {url}")
        return objects[key]
    return fetch


class MarketPriceFeedTests(unittest.TestCase):
    def test_compact_yugioh_scope_verifies_exact_groups_without_fetching_set_shards(self):
        import catalog_sharding as sharding
        import yugioh_catalog_v2 as ygo_v2

        old_seed, _ = yugioh_v2_objects()
        _, objects = yugioh_v2_objects(include_price_scope=True)
        pointer = feeds.envelope_payload(json.loads(objects["yugioh/v2/current.json"]))
        manifest = feeds.envelope_payload(json.loads(objects[pointer["manifestPath"]]))
        metadata = next(entry for entry in manifest["shards"] if entry["id"] == "meta")
        minimal = {key: objects[key] for key in ("yugioh/v2/current.json", pointer["manifestPath"], metadata["path"])}
        with patch.object(feeds, "yugioh_pinned_keys", return_value=fixture_keys()):
            scope = json.loads(feeds.yugioh_v2_scope(r2_objects(minimal)))
            self.assertEqual(scope["groups"], feeds.grouped_price_rows(feeds.yugioh_rows(old_seed)))
            self.assertEqual(scope["pointerSHA256"], feeds.digest(minimal["yugioh/v2/current.json"]))
            minimal[metadata["path"]] = minimal[metadata["path"]].replace(b'"priceGroups"', b'"PriceGroups"')
            with self.assertRaisesRegex(ValueError, "failed its integrity check"):
                feeds.yugioh_v2_scope(r2_objects(minimal))

        # The signer-side tree validator also rejects an internally inconsistent scope.
        altered = {entry["id"]: objects[entry["path"]] for entry in manifest["shards"]}
        meta = json.loads(altered["meta"])
        meta["priceGroups"] = []
        altered["meta"] = sharding.canonical_bytes(meta)
        with self.assertRaisesRegex(ValueError, "does not match the verified printings"):
            ygo_v2.validate_yugioh_v2_assembled(manifest, altered, strict=False)

    def test_backup_keeps_r2_legacy_yugioh_scope_after_the_seed_moves_to_v2(self):
        """Reproduces run 48152829736: the backup projected yugioh/v1 from the
        bundled seed (now a v2 revision), so confirm-r2-scopes refused it."""
        import catalog_hosting_cache as hosting
        repo = Path(__file__).resolve().parents[2]
        projected = feeds.catalog_scope(repo, self.root / "empty", "yugioh")
        legacy = json.loads(projected)
        legacy["groups"] = legacy["groups"][1:]
        legacy["catalogSHA256"] = "5" * 64
        legacy = feeds.packed(legacy)
        one_piece = feeds.catalog_scope(repo, self.root / "empty", "one-piece")
        r2 = legacy_r2(legacy)

        def r2_with_one_piece(url, maximum=None, absent_ok=False):
            url = url.split("?r2v=")[0]
            if url.startswith(f"{feeds.R2_ORIGIN}/one-piece/v1/"):
                return None if url.endswith("current.json") else one_piece
            return r2(url, maximum, absent_ok)

        site = self.root / "site"
        feeds.write_catalog_scopes(repo, site, fetch=r2)
        self.assertEqual((site / "yugioh/v1" / feeds.SCOPE_FILE).read_bytes(), legacy)
        self.assertNotEqual(legacy, projected)
        hosting.confirm_r2_scopes_match(site, fetch=r2_with_one_piece)

        # A legacy scope that fails validation is never preserved.
        with self.assertRaises(Exception):
            feeds.write_catalog_scopes(repo, self.root / "bad", "yugioh", fetch=legacy_r2(b"{}"))

    def test_yugioh_v2_scope_is_projected_from_verified_shards_and_bound_to_the_pointer(self):
        seed, objects = yugioh_v2_objects()
        raw = feeds.read_r2_scope("yugioh", feeds.YUGIOH_V2_NAMESPACE, r2_objects(objects))
        scope = json.loads(raw)
        self.assertEqual(scope["revision"], 3)
        self.assertEqual(scope["pointerSHA256"], feeds.digest(objects["yugioh/v2/current.json"]))
        self.assertEqual(feeds.validate_catalog_scope(raw, "yugioh"),
                         feeds.validate_catalog_scope(feeds.scope_document("yugioh", None, b"", None,
                                                                           feeds.yugioh_rows(seed)), "yugioh"))
        shard = next(key for key in objects if "/shards/" in key)
        tampered = dict(objects)
        tampered[shard] = tampered[shard].replace(b"}", b" }", 1)
        with self.assertRaises(Exception):
            feeds.read_r2_scope("yugioh", feeds.YUGIOH_V2_NAMESPACE, r2_objects(tampered))
        # N2: an unpinned key or a changed signature is refused before any shard is read.
        pointer = json.loads(base64.urlsafe_b64decode(
            json.loads(objects["yugioh/v2/current.json"])["payload"] + "=="))
        with self.assertRaisesRegex(ValueError, "untrusted key: yugioh-unpinned"):
            feeds.read_r2_scope("yugioh", feeds.YUGIOH_V2_NAMESPACE, r2_objects(
                {**objects, "yugioh/v2/current.json": fixture_envelope(pointer, key_id="yugioh-unpinned")}))
        flipped = json.loads(objects["yugioh/v2/current.json"])
        flipped["signature"] = ("B" if flipped["signature"][0] == "A" else "A") + flipped["signature"][1:]
        import catalog_sharding as sharding
        with self.assertRaisesRegex(ValueError, "signature does not verify"):
            feeds.read_r2_scope("yugioh", feeds.YUGIOH_V2_NAMESPACE,
                                r2_objects({**objects, "yugioh/v2/current.json": sharding.canonical_bytes(flipped)}))
        unapproved = dict(objects)
        unapproved["yugioh/v2/current.json"] = fixture_envelope(pointer | {"status": "candidate"})
        with self.assertRaisesRegex(ValueError, "not an approved"):
            feeds.read_r2_scope("yugioh", feeds.YUGIOH_V2_NAMESPACE, r2_objects(unapproved))

    def test_prices_prepared_from_yugioh_v2_are_checked_against_r2_and_keep_the_legacy_backup(self):
        repo = Path(__file__).resolve().parents[2]
        _, objects = yugioh_v2_objects()
        objects = dict(objects)
        legacy = feeds.catalog_scope(repo, self.root / "empty", "yugioh")
        objects["yugioh/v1/" + feeds.SCOPE_FILE] = legacy
        objects["one-piece/v1/" + feeds.SCOPE_FILE] = feeds.catalog_scope(repo, self.root / "empty", "one-piece")
        fetch = r2_objects(objects)
        prepared, site = self.root / "prepared", self.root / "site"
        feeds.capture_r2_scopes(prepared, fetch, yugioh_v2=True)
        self.assertEqual(feeds.captured_scope_namespace(prepared, "yugioh"), feeds.YUGIOH_V2_NAMESPACE)
        self.assertFalse((prepared / "yugioh/v1" / feeds.SCOPE_FILE).exists())
        feeds.write_catalog_scopes(repo, site, fetch=fetch)
        self.assertEqual((site / "yugioh/v1" / feeds.SCOPE_FILE).read_bytes(), legacy)
        feeds.check_catalog_scopes(site, prepared, fetch=fetch)
        feeds.confirm_r2_scopes(prepared, fetch)

        # A new v2 revision between preparation and backup invalidates the prices.
        pointer = json.loads(base64.urlsafe_b64decode(
            json.loads(objects["yugioh/v2/current.json"])["payload"] + "=="))
        objects["yugioh/v2/current.json"] = fixture_envelope(pointer | {"publishedAt": "2026-10-21T00:05:00Z"})
        with self.assertRaisesRegex(ValueError, "yugioh price scope changed"):
            feeds.check_catalog_scopes(site, prepared, fetch=r2_objects(objects))
        with self.assertRaisesRegex(ValueError, "yugioh scope changed"):
            feeds.confirm_r2_scopes(prepared, r2_objects(objects))

    def test_bundled_scopes_round_trip_without_losing_a_product_or_finish(self):
        repo = Path(__file__).resolve().parents[2]
        captures = {game: feeds.catalog_scope(repo, self.root / "empty", game) for game in feeds.CATALOG_NAMESPACES}
        legacy = feeds.scope_from_repo(repo)
        self.assertEqual(feeds.scope_from_repo(repo, scopes=captures), legacy)
        for game, raw in captures.items():
            with self.subTest(game=game):
                self.assertLess(len(raw), feeds.MAX_SCOPE_BYTES)
                self.assertIsNone(json.loads(raw)["pointerSHA256"])

    def test_locked_publication_rejects_price_scope_for_superseded_catalog(self):
        repo = Path(__file__).resolve().parents[2]
        site, prepared = self.root / "stage", self.root / "prepared"
        r2 = legacy_r2(feeds.catalog_scope(repo, self.root / "empty", "yugioh"))
        feeds.write_catalog_scopes(repo, prepared, fetch=r2)
        feeds.write_catalog_scopes(repo, site, fetch=r2)
        feeds.check_catalog_scopes(site, prepared)
        # Simulate approval of a Yu-Gi-Oh catalog between ingest and publication.
        catalog = feeds.packed({"printings": [{"p": 99, "g": 1, "e": ["yugiohLimited"]}]})
        payload = feeds.packed({"revision": 7, "status": "approved", "sha256": feeds.digest(catalog)})
        envelope = {"payload": base64.urlsafe_b64encode(payload).decode().rstrip("="),
                    "catalog": base64.b64encode(catalog).decode()}
        pointer = site / "yugioh/v1/current.json"
        pointer.write_bytes(feeds.packed(envelope))
        feeds.write_catalog_scopes(repo, site, "yugioh")
        scope = (pointer.parent / feeds.SCOPE_FILE).read_bytes()
        self.assertEqual(json.loads(scope)["pointerSHA256"], feeds.digest(pointer.read_bytes()))
        self.assertEqual(feeds.validate_catalog_scope(scope, "yugioh"), {1: {99: {"Limited"}}})
        with self.assertRaisesRegex(ValueError, "yugioh price scope changed"):
            feeds.check_catalog_scopes(site, prepared)
        self.assertEqual((site / "one-piece/v1" / feeds.SCOPE_FILE).read_bytes(),
                         (prepared / "one-piece/v1" / feeds.SCOPE_FILE).read_bytes())

    def test_price_group_limits_form_one_chain_up_to_the_app_file_cap(self):
        # D10: a scope the builder accepts must produce a site the validators
        # accept and a v2 build the app accepts (20,000 files).
        import market_price_v2
        self.assertEqual(feeds.MAX_V2_FILES, 20_000)
        self.assertEqual(feeds.MAX_INDEX_FILES + 3, feeds.MAX_V2_FILES)
        self.assertLessEqual(2 * feeds.MAX_PRICE_GROUPS + 1, feeds.MAX_INDEX_FILES)
        # The old site check refused more than 1,801 files (900 groups) while
        # the scope allowed 9,990; a 901-group site now passes the count check.
        files = [{"path": f"tcgplayer/3/{group}/{kind}"} for group in range(1, 902) for kind in ("products", "prices")]
        with self.assertRaises(Exception) as caught:
            feeds.validate_site({"schemaVersion": 1, "files": files + [{"path": "last-updated.txt"}]}, {})
        self.assertNotIn("Invalid price feed index", str(caught.exception))
        too_many = [{"path": "x"}] * (feeds.MAX_INDEX_FILES + 1)
        with self.assertRaisesRegex(ValueError, "Invalid price feed index"):
            feeds.validate_site({"schemaVersion": 1, "files": too_many}, {})
        with self.assertRaisesRegex(ValueError, "Invalid price feed index"):
            feeds.read_site(json.dumps({"files": too_many}), lambda *_: b"")
        self.assertIs(market_price_v2.MAX_V2_FILES, feeds.MAX_V2_FILES)

    def test_scope_rejects_duplicate_groups_and_foreign_lanes(self):
        doc = {"schemaVersion": 1, "game": "one-piece", "pointerSHA256": None, "revision": None,
               "catalogSHA256": "a" * 64, "groups": [[1, [[9, ["Foil"]]]]]}
        with self.assertRaisesRegex(ValueError, "scope group"):
            feeds.validate_catalog_scope(feeds.packed({**doc, "groups": doc["groups"] * 2}), "one-piece")
        doc["groups"][0][1][0][1] = ["Cold Foil"]
        with self.assertRaisesRegex(ValueError, "product or lane"):
            feeds.validate_catalog_scope(feeds.packed(doc), "one-piece")
        doc.update(revision=7, pointerSHA256="b" * 64, groups=[])
        # A verified catalog can deliberately withdraw its last eligible lane.
        self.assertEqual(feeds.validate_catalog_scope(feeds.packed(doc), "one-piece"), {})

    def test_prize_pack_market_scope_uses_only_reviewed_finishes(self):
        scope = feeds.scope_from_repo(Path(__file__).resolve().parents[2])
        self.assertEqual(scope[(3, 22880)], {704473: {"Holofoil"}, 709703: {"Normal"}})

    def test_m26_market_scope_contains_only_the_verified_product_finishes(self):
        repo = Path(__file__).resolve().parents[2]
        scope = feeds.scope_from_repo(repo)
        normal = {730416, 730422, 730424, 730426, 730427, 730430, 730431, 730432}
        holofoil = {730417, 730418, 730419, 730420, 730421, 730423, 730429}
        self.assertEqual(scope[(3, 24938)],
                         {product: {"Normal"} for product in normal} | {product: {"Holofoil"} for product in holofoil})

    def test_battle_deck_products_enter_scope_with_their_exact_lanes(self):
        repo = Path(__file__).resolve().parents[2]
        scope = feeds.scope_from_repo(repo)
        manifest = json.loads((repo / "publisher/pokemon-battle-deck-finishes.json").read_bytes())
        entries = manifest["entries"]
        self.assertEqual(len(entries), 34)
        self.assertEqual(len({entry["cardID"] for entry in entries}), 34)
        self.assertEqual(len({entry["productID"] for entry in entries}), 34)
        self.assertEqual(sum(lanes == {"Reverse Holofoil"} for lanes in scope[(3, 1840)].values()), 30)
        self.assertEqual(scope[(3, 1840)][729924], {"Reverse Holofoil"})
        self.assertEqual(scope[(3, 1840)][729923], {"Reverse Holofoil"})
        self.assertEqual({entry["productID"] for entry in entries if entry["groupID"] == 24461},
                         {729815, 729816, 729817, 729818})
        for entry in entries:
            self.assertEqual(scope[(3, entry["groupID"])][entry["productID"]], {entry["printing"]})

    def test_delta_reign_uses_exact_normal_and_holofoil_products(self):
        scope = feeds.scope_from_repo(Path(__file__).resolve().parents[2])
        for product in (732417, 732418):
            self.assertEqual(scope[(3, 1840)][product], {"Normal"})
        self.assertEqual(scope[(3, 24451)], {pid: {"Holofoil"} for pid in
                         (730455, 730456, 730453, 730454, 730451, 730452, 730130, 734563, 732591, 731807, 731799, 732872)})

    def test_deck_exclusives_scope_only_the_verified_normal_products(self):
        scope = feeds.scope_from_repo(Path(__file__).resolve().parents[2])
        normal = {
            494096, 494950, 494952, 494955, 494956, 494957, 497055, 498187, 501480, 505053, 505059,
            505065, 505070, 505071, 528306, 528307, 528308, 528309, 528428, 528430, 543958, 546428,
            547649, 547650, 547651, 547652, 583519, 583730, 583734, 591109, 598050, 604895, 604896,
            604897, 685652, 725079, 725080, 725081, 725082, 725084, 725085,
        }
        expected = normal | {732417, 732418}
        group = scope[(3, 1840)]
        self.assertEqual({product for product, lanes in group.items() if "Normal" in lanes}, expected)
        self.assertTrue(all(group[product] == {"Normal"} for product in expected))

    marker = "2026-10-29T07:00:00Z"
    captured = "2026-10-29T08:00:00+00:00"

    def setUp(self):
        # Yu-Gi-Oh! v2 fixtures are signed by a throwaway key, pinned here (N2).
        keys = patch.object(feeds, "yugioh_pinned_keys", side_effect=fixture_keys)
        keys.start()
        self.addCleanup(keys.stop)
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.scope = {(71, 1): {123: {"Holofoil"}}}
        self.calls = []
        self.products = {"success": True, "errors": [], "totalItems": 2, "results": [
            {"productId": product, "categoryId": 71, "groupId": 1, "name": "Fixture " + str(product),
             "extendedData": [{"name": "Number", "value": str(product)}, {"name": "Text", "value": None}]}
            for product in (123, 456)]}
        self.prices = {"success": True, "errors": [], "results": [
            {"productId": 123, "subTypeName": "Holofoil", "marketPrice": 12.34},
            {"productId": 123, "subTypeName": "Normal", "marketPrice": 999},
            {"productId": 456, "subTypeName": "Holofoil", "marketPrice": 888}]}

    def tearDown(self):
        self.temp.cleanup()

    def fetch(self, url, maximum=feeds.MAX_FILE_BYTES, absent_ok=False):
        self.calls.append(url)
        if url.endswith("last-updated.txt"):
            return (self.marker + "\n").encode()
        return feeds.packed(self.products if url.endswith("products") else self.prices)

    def prepare(self, name="site", now=None):
        return feeds.prepare(self.scope, self.root / "cache", self.root / name,
                             fetch=self.fetch, now=lambda: now or self.captured, pause=lambda _: None)

    def test_scoped_snapshot_replays_without_new_group_requests_or_new_receipt_date(self):
        result = self.prepare()
        site = self.root / "site" / feeds.NAMESPACE
        index = (site / "index.json").read_bytes()
        product = json.loads((site / "tcgplayer/71/1/products").read_bytes())
        price = json.loads((site / "tcgplayer/71/1/prices").read_bytes())
        self.assertEqual([row["productId"] for row in product["results"]], [123])
        self.assertEqual(product["results"][0]["extendedData"], [{"name": "Number", "value": "123"}])
        self.assertEqual(price["results"], [{"productId": 123, "subTypeName": "Holofoil", "marketPrice": 12.34}])
        self.assertEqual(price["sourceFetchedAt"], self.captured)
        self.assertEqual(result["missingProducts"], [])
        self.calls.clear()
        self.prepare("replay", now="2026-10-29T09:00:00+00:00")
        self.assertEqual(self.calls, ["https://tcgcsv.com/last-updated.txt"] * 2)
        self.assertEqual((self.root / "replay" / feeds.NAMESPACE / "index.json").read_bytes(), index)

    def test_publication_rejects_a_prepared_build_older_than_the_active_marker(self):
        self.prepare()
        site = self.root / "site"
        def fetch(value):
            def read(url, maximum, absent_ok=False):
                self.assertEqual((url, maximum, absent_ok),
                                 (f"{feeds.ORIGIN}/{feeds.NAMESPACE}/last-updated.txt", 1024, True))
                return value
            return read

        feeds.check_publication_build(site, fetch=fetch(None))
        feeds.check_publication_build(site, fetch=fetch(b"2026-10-29T07:00:00+00:00\n"))
        with self.assertRaisesRegex(ValueError, "older than the active"):
            feeds.check_publication_build(site, fetch=fetch(b"2026-10-30T07:00:00Z\n"))

    def test_upstream_product_without_metadata_keeps_an_empty_staged_number_list(self):
        del self.products["results"][0]["extendedData"]
        self.prices["results"] = []
        self.prepare()
        site = self.root / "site" / feeds.NAMESPACE
        product = json.loads((site / "tcgplayer/71/1/products").read_bytes())["results"][0]
        self.assertEqual(product["extendedData"], [])
        self.assertEqual(json.loads((site / "tcgplayer/71/1/prices").read_bytes())["results"], [])

    def test_mixed_build_fails_before_writing_any_hosting_files(self):
        original = self.fetch
        markers = 0

        def changing(url, *args, **kwargs):
            nonlocal markers
            if url.endswith("last-updated.txt"):
                markers += 1
                if markers == 2:
                    return b"2026-10-30T07:00:00Z"
            return original(url, *args, **kwargs)
        self.fetch = changing
        with self.assertRaises(ValueError):
            self.prepare()
        self.assertFalse((self.root / "site").exists())

    def test_same_job_yugioh_capture_is_reused_and_requires_both_build_markers(self):
        source = self.root / "yugioh"
        (source / "tcgcsv").mkdir(parents=True)
        for name in ("source-build-start.txt", "source-build-end.txt"):
            (source / name).write_text(self.marker)
        products = copy.deepcopy(self.products)
        for row in products["results"]:
            row["categoryId"] = 2
        for resource, doc in [("products", products), ("prices", self.prices)]:
            path = source / "tcgcsv" / f"1-{resource}.json"
            path.write_bytes(feeds.packed(doc))
            timestamp = feeds.instant(self.captured).timestamp()
            os.utime(path, (timestamp, timestamp))
        feeds.prepare({(2, 1): {123: {"Holofoil"}}}, self.root / "cache", self.root / "site",
                      fetch=self.fetch, now=lambda: self.captured, pause=lambda _: None, yugioh_source=source)
        self.assertEqual(self.calls, ["https://tcgcsv.com/last-updated.txt"] * 2)
        (source / "source-build-end.txt").write_text("2026-10-30T07:00:00Z")
        with self.assertRaises(ValueError):
            feeds.prepare({(2, 1): {123: {"Holofoil"}}}, self.root / "cache", self.root / "mixed",
                          fetch=self.fetch, now=lambda: self.captured, pause=lambda _: None, yugioh_source=source)

    def test_old_yugioh_job_capture_is_refetched_even_when_upstream_build_is_unchanged(self):
        source = self.root / "yugioh"
        (source / "tcgcsv").mkdir(parents=True)
        for name in ("source-build-start.txt", "source-build-end.txt"):
            (source / name).write_text(self.marker)
        self.products["results"][0]["categoryId"] = 2
        self.products["results"][1]["categoryId"] = 2
        for resource, doc in [("products", self.products), ("prices", self.prices)]:
            path = source / "tcgcsv" / f"1-{resource}.json"
            path.write_bytes(feeds.packed(doc))
            timestamp = feeds.instant(self.captured).timestamp()
            os.utime(path, (timestamp, timestamp))
        feeds.prepare({(2, 1): {123: {"Holofoil"}}}, self.root / "cache", self.root / "site",
                      fetch=self.fetch, now=lambda: "2026-10-30T08:00:00+00:00", pause=lambda _: None,
                      yugioh_source=source)
        self.assertIn("https://tcgcsv.com/tcgplayer/2/1/products", self.calls)
        self.assertIn("https://tcgcsv.com/tcgplayer/2/1/prices", self.calls)
        prices = json.loads((self.root / "site" / feeds.NAMESPACE / "tcgplayer/2/1/prices").read_bytes())
        self.assertEqual(prices["sourceFetchedAt"], "2026-10-30T08:00:00+00:00")

    def test_yugioh_scope_can_include_a_group_absent_from_candidate_capture(self):
        source = self.root / "yugioh"
        source.mkdir()
        for name in ("source-build-start.txt", "source-build-end.txt"):
            (source / name).write_text(self.marker)
        for row in self.products["results"]:
            row["categoryId"] = 2
        feeds.prepare({(2, 1): {123: {"Holofoil"}}}, self.root / "cache", self.root / "site",
                      fetch=self.fetch, now=lambda: self.captured, pause=lambda _: None, yugioh_source=source)
        self.assertIn("https://tcgcsv.com/tcgplayer/2/1/products", self.calls)
        self.assertIn("https://tcgcsv.com/tcgplayer/2/1/prices", self.calls)

    def test_aging_captures_are_refetched_without_relabeling_cached_bytes(self):
        self.prepare()
        self.calls.clear()
        self.prepare("renewed", now="2026-10-29T20:00:00+00:00")
        self.assertEqual(self.calls, ["https://tcgcsv.com/last-updated.txt",
            "https://tcgcsv.com/tcgplayer/71/1/products", "https://tcgcsv.com/tcgplayer/71/1/prices",
            "https://tcgcsv.com/last-updated.txt"])
        doc = json.loads((self.root / "renewed" / feeds.NAMESPACE / "tcgplayer/71/1/prices").read_bytes())
        self.assertEqual(doc["sourceFetchedAt"], "2026-10-29T20:00:00+00:00")
        self.assertEqual(doc["sourceBuild"], self.marker)

    def test_failed_renewal_never_stamps_old_captures_as_new(self):
        self.prepare()
        receipts = next((self.root / "cache").glob("*/captures.json"))
        original = receipts.read_bytes()
        fetch = self.fetch
        def unavailable(url, *args, **kwargs):
            if not url.endswith("last-updated.txt"):
                raise TimeoutError("upstream unavailable")
            return fetch(url, *args, **kwargs)
        self.fetch = unavailable
        with self.assertRaises(TimeoutError):
            self.prepare("failed", now="2026-10-30T08:00:00+00:00")
        self.assertEqual(receipts.read_bytes(), original)
        self.assertFalse((self.root / "failed").exists())

    def test_corrupted_retained_bytes_cannot_be_republished(self):
        self.prepare()
        raw = next((self.root / "cache").glob("*/71-1-prices.json"))
        raw.write_bytes(b"changed")
        with self.assertRaises(ValueError):
            self.prepare("changed")

    def test_http_reads_retry_transient_timeouts_and_server_errors(self):
        with patch.object(feeds, "build_opener") as opener, patch.object(feeds.time, "sleep") as pause:
            opener.return_value.open.side_effect = [URLError(TimeoutError()),
                HTTPError("https://feed.test", 503, "temporary", {}, None), response_body(b"valid")]
            self.assertEqual(feeds.read_http("https://feed.test"), b"valid")
            self.assertEqual(opener.return_value.open.call_count, 3)
            self.assertEqual([call.args[0] for call in pause.call_args_list], [1, 2])

    def test_http_retry_budget_is_bounded_and_permanent_errors_are_not_retried(self):
        with patch.object(feeds, "build_opener") as opener, patch.object(feeds.time, "sleep"):
            opener.return_value.open.side_effect = TimeoutError()
            with self.assertRaises(TimeoutError):
                feeds.read_http("https://feed.test")
            self.assertEqual(opener.return_value.open.call_count, 3)
        for status in (301, 403, 404):
            with patch.object(feeds, "build_opener") as opener, patch.object(feeds.time, "sleep") as pause:
                opener.return_value.open.side_effect = HTTPError("https://feed.test", status, "permanent", {}, None)
                with self.assertRaises(HTTPError):
                    feeds.read_http("https://feed.test")
                self.assertEqual(opener.return_value.open.call_count, 1)
                pause.assert_not_called()

    def test_absent_namespace_and_byte_limit_remain_fail_closed_without_retries(self):
        with patch.object(feeds, "build_opener") as opener, patch.object(feeds.time, "sleep") as pause:
            opener.return_value.open.side_effect = HTTPError("https://feed.test", 404, "absent", {}, None)
            self.assertIsNone(feeds.read_http("https://feed.test", absent_ok=True))
            pause.assert_not_called()
        with patch.object(feeds, "build_opener") as opener, patch.object(feeds.time, "sleep") as pause:
            opener.return_value.open.return_value = response_body(b"too large")
            with self.assertRaises(ValueError):
                feeds.read_http("https://feed.test", maximum=2)
            pause.assert_not_called()

    def test_http_requests_gzip_and_limits_decoded_bytes(self):
        raw = b"catalog " * 1024
        encoded = gzip.compress(raw)
        with patch.object(feeds, "build_opener") as opener:
            opener.return_value.open.side_effect = [
                response_body(encoded, "gzip"), response_body(encoded, "gzip"),
                response_body(encoded, "br"),
            ]
            self.assertEqual(feeds.read_http("https://feed.test", maximum=len(raw)), raw)
            request = opener.return_value.open.call_args.args[0]
            self.assertEqual(request.get_header("Accept-encoding"), "gzip")
            with self.assertRaisesRegex(ValueError, "byte limit"):
                feeds.read_http("https://feed.test", maximum=len(raw) - 1)
            with self.assertRaisesRegex(ValueError, "Unsupported.*encoding"):
                feeds.read_http("https://feed.test")

    def test_invalid_prices_duplicate_lanes_foreign_products_and_partial_exports_fail(self):
        original = self.prices["results"][0]
        for price in [-1, True, "12.34"]:
            invalid = copy.deepcopy(self.prices)
            invalid["results"][0]["marketPrice"] = price
            with self.assertRaises(ValueError):
                feeds.validate_response(feeds.packed(invalid), 71, 1, "prices")
        duplicate = self.prices | {"results": [original, original]}
        with self.assertRaises(ValueError):
            feeds.validate_response(feeds.packed(duplicate), 71, 1, "prices")
        for change in [{"categoryId": 68}, {"groupId": 2}]:
            invalid = copy.deepcopy(self.products)
            invalid["results"][0].update(change)
            with self.assertRaises(ValueError):
                feeds.validate_response(feeds.packed(invalid), 71, 1, "products")
        with self.assertRaises(ValueError):
            feeds.validate_response(feeds.packed(self.products | {"totalItems": 10}), 71, 1, "products")

    def test_missing_products_and_null_market_prices_do_not_borrow_other_rows(self):
        self.scope[(71, 1)][789] = {"Normal"}
        self.prices["results"][0]["marketPrice"] = None
        result = self.prepare()
        self.assertEqual(result["missingProducts"], [[71, 1, 789]])
        price = json.loads((self.root / "site" / feeds.NAMESPACE / "tcgplayer/71/1/prices").read_bytes())
        self.assertIsNone(price["results"][0]["marketPrice"])
        self.assertEqual(len(price["results"]), 1)

    def published(self):
        self.prepare()
        source = self.root / "site" / feeds.NAMESPACE

        def fetch(url, maximum=feeds.MAX_FILE_BYTES, absent_ok=False):
            self.assertTrue(url.startswith(feeds.ORIGIN + "/" + feeds.NAMESPACE + "/"))
            path = source / url.split("/" + feeds.NAMESPACE + "/", 1)[1]
            if not path.exists() and absent_ok:
                return None
            return path.read_bytes()
        return source, fetch

    def test_restore_preserves_published_namespace_and_reuses_a_valid_prepared_candidate(self):
        source, fetch = self.published()
        destination = self.root / "restored"
        self.assertTrue(feeds.restore(destination, fetch=fetch))
        for path in source.rglob("*"):
            if path.is_file():
                self.assertEqual(path.read_bytes(), (destination / feeds.NAMESPACE / path.relative_to(source)).read_bytes())
        self.assertTrue(feeds.restore(destination, fetch=lambda *args, **kwargs: self.fail("Prepared files require no network")))

    def test_publication_rejects_stale_or_future_captures_before_writing_site(self):
        source, fetch = self.published()
        self.assertTrue(feeds.restore(self.root / "fresh", fetch=fetch, require_fresh=True,
                                     now=lambda: "2026-10-29T09:00:00+00:00"))
        for name, now in [("expired", "2026-10-30T02:00:00+00:00"),
                          ("future", "2026-10-29T07:59:59+00:00")]:
            with self.assertRaises(ValueError):
                feeds.restore(self.root / name, fetch=fetch, require_fresh=True, now=lambda: now)
            self.assertFalse((self.root / name).exists())
        # Catalog-only publications must still preserve a valid older namespace.
        self.assertTrue(feeds.restore(self.root / "preserved", fetch=fetch))

    def test_absent_namespace_is_allowed_but_hash_failure_blocks_restore_without_partial_files(self):
        self.assertFalse(feeds.restore(self.root / "absent", fetch=lambda *args, **kwargs: None))
        source, fetch = self.published()
        (source / "tcgplayer/71/1/prices").write_bytes(b"changed")
        with self.assertRaises(ValueError):
            feeds.restore(self.root / "corrupt", fetch=fetch)
        self.assertFalse((self.root / "corrupt").exists())

    def test_required_published_feed_can_use_a_validated_replacement(self):
        with self.assertRaisesRegex(ValueError, "Published market-prices/v1/index.json is missing"):
            feeds.restore(self.root / "absent", fetch=lambda *args, **kwargs: None, require_present=True)
        source, _ = self.published()
        self.assertTrue(feeds.restore(source.parent.parent, require_present=True,
                                     fetch=lambda *args, **kwargs: self.fail("Prepared files require no network")))

    def test_marker_only_feed_cannot_satisfy_publication_checks(self):
        source, fetch = self.published()
        index_path = source / "index.json"
        index = json.loads(index_path.read_bytes())
        index["files"] = [entry for entry in index["files"] if entry["path"] == "last-updated.txt"]
        index_path.write_bytes(feeds.packed(index))

        destination = self.root / "restored"
        for site in (destination, source.parent.parent):
            with self.subTest(site=site.name):
                with self.assertRaisesRegex(ValueError, "at least one product/price pair"):
                    feeds.restore(site, fetch=fetch, require_present=True, require_fresh=True,
                                  now=lambda: "2026-10-29T09:00:00+00:00")
        self.assertFalse(destination.exists())

    def test_restore_rejects_path_escape_duplicate_budget_and_missing_pair_before_publication(self):
        source, fetch = self.published()
        original = json.loads((source / "index.json").read_bytes())
        cases = []
        for path in ["../escaped", "/absolute", "tcgplayer/999/1/products"]:
            invalid = copy.deepcopy(original)
            invalid["files"][0]["path"] = path
            cases.append(invalid)
        invalid = copy.deepcopy(original)
        invalid["files"].append(invalid["files"][0])
        cases.append(invalid)
        invalid = copy.deepcopy(original)
        invalid["files"][0]["byteCount"] = feeds.MAX_FILE_BYTES + 1
        cases.append(invalid)
        cases.append(original | {"files": [entry for entry in original["files"] if not entry["path"].endswith("/prices")]})
        for index, invalid in enumerate(cases):
            (source / "index.json").write_bytes(feeds.packed(invalid))
            with self.assertRaises(ValueError):
                feeds.restore(self.root / str(index), fetch=fetch)
            self.assertFalse((self.root / str(index)).exists())


if __name__ == "__main__":
    unittest.main()
