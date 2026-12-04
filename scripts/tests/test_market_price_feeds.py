import base64
import copy
import gzip
import io
import json
import os
from pathlib import Path
import subprocess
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


class MarketPriceFeedTests(unittest.TestCase):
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
        feeds.write_catalog_scopes(repo, prepared)
        feeds.write_catalog_scopes(repo, site)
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
                         (730455, 730456, 730453, 730454, 730451, 730452, 730130, 732591, 731807, 731799, 732872)})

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

    def test_pokemon_market_mapping_finish_vocabulary(self):
        for variant, lane, allowed in (
            ("masterBall", "Reverse Holofoil", True),
            ("pokemonStamp|pokeBall|set-logo|unlimited", "Holofoil", True),
            ("pokemonObject|reverse|cosmos|", "Reverse Holofoil", True),
            ("masterBall", "Normal", False),
            ("nonfoil", "Holofoil", False),
            ("unknown-token", "Holofoil", False),
        ):
            with self.subTest(variant=variant, lane=lane):
                self.assertEqual(feeds.pokemon_mapping_is_compatible(variant, None, lane), allowed)

    def test_pokemon_mapping_rows_parses_explicit_lanes_and_rejects_unknown_lanes(self):
        swift_text = '''
        Entry(cardID: "30th-001", groupID: 24722, productID: 716435, printedNumber: "001/128", productName: "Exeggcute"),
        Entry(cardID: "sv01-001", groupID: 22873, productID: 487001, printedNumber: "001/198", productName: "Sprigatito (Promo)", lane: "Normal"),
        Entry(cardID: "sv01-001-r", groupID: 22873, productID: 487001, printedNumber: "001/198", productName: "Sprigatito", lane: "Reverse Holofoil"),
        Entry(cardID: "base1-4", groupID: 604, productID: 42382, printedNumber: "4/102", productName: "Charizard (1st Edition)", lane: "1st Edition Holofoil"),
        '''
        self.assertEqual(
            list(feeds.pokemon_mapping_rows(swift_text)),
            [
                (24722, 716435, "Holofoil"),
                (22873, 487001, "Normal"),
                (22873, 487001, "Reverse Holofoil"),
                (604, 42382, "1st Edition Holofoil"),
            ],
        )
        bad_text = 'Entry(cardID: "sv01-001", groupID: 22873, productID: 487001, printedNumber: "001/198", productName: "Sprigatito", lane: "Cold Foil")'
        for text in (bad_text, bad_text.replace("Cold Foil", "")):
            with self.assertRaisesRegex(ValueError, "Invalid Pokémon market lane"):
                list(feeds.pokemon_mapping_rows(text))

    marker = "2026-10-29T07:00:00Z"
    captured = "2026-10-29T08:00:00+00:00"

    def setUp(self):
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

    def _ed25519_keypair(self):
        key_dir = self.root / "keys"
        key_dir.mkdir(exist_ok=True)
        openssl = feeds._find_openssl_ed25519()
        self.assertIsNotNone(openssl, "OpenSSL 3+ is required for Ed25519 tests")
        priv = key_dir / "priv.der"
        if not priv.exists():
            subprocess.run([openssl, "genpkey", "-algorithm", "ed25519", "-outform", "DER", "-out", str(priv)], check=True)
        pub_der = subprocess.run([openssl, "pkey", "-in", str(priv), "-inform", "DER", "-pubout", "-outform", "DER"],
                                 check=True, capture_output=True).stdout
        return priv, pub_der[-32:]

    def _sign_pokemon_release(self, payload_obj, priv_path, key_id="fixture-key"):
        openssl = feeds._find_openssl_ed25519()
        payload_bytes = json.dumps(payload_obj, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
        msg = self.root / "sign_msg.bin"
        sig = self.root / "sign_sig.bin"
        msg.write_bytes(payload_bytes)
        subprocess.run([openssl, "pkeyutl", "-sign", "-inkey", str(priv_path), "-keyform", "DER",
                        "-rawin", "-in", str(msg), "-out", str(sig)], check=True)
        def b64u(raw):
            return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")
        return feeds.packed({"keyID": key_id, "payload": b64u(payload_bytes), "signature": b64u(sig.read_bytes())})

    def test_bundled_pokemon_release_ed25519_and_tamper_rejection(self):
        repo = Path(__file__).resolve().parents[2]
        pinned = feeds.pokemon_pinned_keys(repo)
        bundled_raw = (repo / "TradingCardScanner/PokemonCatalogRelease/catalog-release.json").read_bytes()
        bundled_release = feeds.verify_pokemon_release_envelope(bundled_raw, pinned)
        self.assertEqual(bundled_release["revision"], 26)
        self.assertIsNone(bundled_release.get("marketMappingsSHA256"))

        # Empty-mapping release extracts without touching any snapshot URL.
        captured_scope = feeds.extract_pokemon_release_scope(
            bundled_raw,
            pinned_keys=pinned,
            load_snapshot=lambda _rev: self.fail("Snapshot must not be fetched when marketMappingsSHA256 is absent"),
        )
        groups, scope_doc = feeds.validate_pokemon_scope_file(captured_scope)
        self.assertEqual(groups, {})
        self.assertEqual(scope_doc["revision"], 26)

        # Finding 1: altering payload while keeping known pinned keyID and original signature MUST fail.
        envelope = json.loads(bundled_raw)
        original_payload = feeds._decode_base64url(envelope["payload"])
        mutated_obj = json.loads(original_payload)
        mutated_obj["revision"] = 999
        mutated_payload = base64.urlsafe_b64encode(feeds.packed(mutated_obj)).decode("ascii").rstrip("=")
        tampered_raw = feeds.packed({**envelope, "payload": mutated_payload})
        with self.assertRaisesRegex(ValueError, "Invalid Pokémon release signature"):
            feeds.verify_pokemon_release_envelope(tampered_raw, pinned)
        with self.assertRaisesRegex(ValueError, "Invalid Pokémon release signature"):
            feeds.extract_pokemon_release_scope(tampered_raw, pinned_keys=pinned, load_snapshot=lambda _r: b"")

        # Unknown keyID also fails closed.
        with self.assertRaisesRegex(ValueError, "Untrusted Pokémon release key ID"):
            feeds.verify_pokemon_release_envelope(
                feeds.packed({**envelope, "keyID": "forged-key-id"}),
                pinned,
            )

    def test_pokemon_canonical_mappings_digest_matches_swift_slash_and_utf8_vector_and_rejects_null_print_run(self):
        mappings = [
            {
                "lane": "Holofoil",
                "providerCardID": "sv01-001",
                "tcgplayerGroupID": 22873,
                "tcgplayerProductID": 487001,
                "variantID": "finish/foil",
            },
            {
                "lane": "Reverse Holofoil",
                "providerCardID": "sv01-001",
                "tcgplayerGroupID": 22873,
                "tcgplayerProductID": 487002,
                "variantID": "poké/reverse—é",
            },
        ]
        expected_hash = "770012c95856488fdba8b1527066cfb2f5eb028ae45be81a8e4fcef7fa520b70"
        self.assertEqual(feeds.digest(feeds.canonical_pokemon_mappings_bytes(mappings)), expected_hash)
        decomposed = [{**mappings[0], "variantID": "A\u030A"}, {**mappings[1], "variantID": "B"}]
        self.assertEqual(
            feeds.digest(feeds.canonical_pokemon_mappings_bytes(decomposed)),
            "e78580fceb5146b64ef4e267e05b2cdadb2f9a0f1c6300f18fdfb33ed568f339",
        )

        valid_mappings = [
            {
                "lane": "Holofoil",
                "providerCardID": "sv01-001",
                "tcgplayerGroupID": 22873,
                "tcgplayerProductID": 487001,
                "variantID": "holo",
            },
            {
                "lane": "Reverse Holofoil",
                "providerCardID": "sv01-001",
                "tcgplayerGroupID": 22873,
                "tcgplayerProductID": 487002,
                "variantID": "reverse",
            },
        ]
        valid_hash = feeds.digest(feeds.canonical_pokemon_mappings_bytes(valid_mappings))
        priv, pub = self._ed25519_keypair()
        release_bytes = self._sign_pokemon_release({
            "schemaVersion": 1,
            "catalogKind": "pokemon",
            "revision": 27,
            "marketMappingsSHA256": valid_hash,
            "sets": [{"providerSetID": "sv01"}],
        }, priv)
        snapshot_bytes = feeds.packed({
            "schemaVersion": 1,
            "checklists": {"sv01": [{"providerCardID": "sv01-001", "localID": "001", "name": "Sprigatito"}]},
            "marketMappings": valid_mappings,
        })
        scope_bytes = feeds.extract_pokemon_release_scope(
            release_bytes,
            pinned_keys={"fixture-key": pub},
            load_snapshot=lambda rev: snapshot_bytes if rev == 27 else b"",
        )
        groups, doc = feeds.validate_pokemon_scope_file(scope_bytes)
        self.assertEqual(doc["marketMappingsSHA256"], valid_hash)
        self.assertEqual(groups, {22873: {487001: {"Holofoil"}, 487002: {"Reverse Holofoil"}}})

        # Explicit null printRun must be rejected rather than accepted or re-encoded.
        null_print_run = [{**valid_mappings[0], "printRun": None}]
        with self.assertRaisesRegex(ValueError, "omitted rather than null"):
            feeds.validate_pokemon_market_mappings(
                null_print_run,
                valid_set_ids={"sv01"},
                expected_sha256=feeds.digest(feeds.canonical_pokemon_mappings_bytes(null_print_run)),
            )

        # Contradictory (variantID, printRun, lane) bindings must be rejected.
        contradictory_cases = [
            {
                "lane": "Unlimited Holofoil",
                "printRun": "firstEdition",
                "providerCardID": "sv01-001",
                "tcgplayerGroupID": 22873,
                "tcgplayerProductID": 487001,
                "variantID": "normal",
            },
            {
                "lane": "Holofoil",
                "providerCardID": "sv01-001",
                "tcgplayerGroupID": 22873,
                "tcgplayerProductID": 487001,
                "variantID": "normal",
            },
            {
                "lane": "1st Edition Holofoil",
                "printRun": "shadowless",
                "providerCardID": "sv01-001",
                "tcgplayerGroupID": 22873,
                "tcgplayerProductID": 487001,
                "variantID": "holo",
            },
            {
                "lane": "Reverse Holofoil",
                "printRun": "firstEdition",
                "providerCardID": "sv01-001",
                "tcgplayerGroupID": 22873,
                "tcgplayerProductID": 487001,
                "variantID": "reverse",
            },
        ]
        for bad_row in contradictory_cases:
            bad_rows = [bad_row]
            with self.assertRaisesRegex(ValueError, "Invalid Pokémon market mapping entry"):
                feeds.validate_pokemon_market_mappings(
                    bad_rows,
                    valid_set_ids={"sv01"},
                    expected_sha256=feeds.digest(feeds.canonical_pokemon_mappings_bytes(bad_rows)),
                )

    def test_pokemon_bound_receipt_prepare_and_drift_detection(self):
        repo = Path(__file__).resolve().parents[2]
        priv, pub = self._ed25519_keypair()
        pinned = {"fixture-key": pub}
        mappings = [{
            "lane": "Normal",
            "providerCardID": "sv01-001",
            "tcgplayerGroupID": 22873,
            "tcgplayerProductID": 487001,
            "variantID": "normal",
        }]
        mappings_sha = feeds.digest(feeds.canonical_pokemon_mappings_bytes(mappings))
        pointer_rev27 = self._sign_pokemon_release({
            "schemaVersion": 1,
            "catalogKind": "pokemon",
            "revision": 27,
            "marketMappingsSHA256": mappings_sha,
            "sets": [{"providerSetID": "sv01"}],
        }, priv)
        snapshot_rev27 = json.dumps({
            "schemaVersion": 1,
            "checklists": {"sv01": [{"providerCardID": "sv01-001", "localID": "001", "name": "Sprigatito"}]},
            "marketMappings": mappings,
        }, ensure_ascii=False).encode("utf-8")

        live_pointer = pointer_rev27

        def fake_r2_fetch(url, maximum=feeds.MAX_FILE_BYTES, absent_ok=False):
            if url == f"{feeds.R2_ORIGIN}/v1/current.json":
                return live_pointer
            if url in {f"{feeds.R2_ORIGIN}/v1/releases/{revision}/pokemon-catalog-snapshot.json" for revision in (27, 28)}:
                return snapshot_rev27
            raise AssertionError(f"Unexpected URL: {url}")

        scope_path = self.root / "pokemon-market-scope.json"
        captured_raw = feeds.capture_r2_pokemon_scope(repo, scope_path, fetch=fake_r2_fetch, pinned_keys=pinned)
        full_scope = feeds.scope_from_repo(repo, pokemon_scope=captured_raw)
        self.assertEqual(full_scope[(3, 22873)], {487001: {"Normal"}})

        def upstream_fetch(url, maximum=feeds.MAX_FILE_BYTES, absent_ok=False):
            if url.endswith("last-updated.txt"):
                return (self.marker + "\n").encode()
            parts = url.removeprefix("https://tcgcsv.com/tcgplayer/").split("/")
            category, group, resource = int(parts[0]), int(parts[1]), parts[2]
            return feeds.packed({"success": True, "errors": [], "totalItems": 0, "results": []})

        prepared = self.root / "prepared"
        feeds.prepare(full_scope, self.root / "cache2", prepared,
                      fetch=upstream_fetch, now=lambda: self.captured, pause=lambda _: None)
        receipt_path = self.root / "pokemon-scope-receipt.json"
        feeds.write_pokemon_scope_receipt(captured_raw, prepared, receipt_path)

        # Confirm R2 receipt succeeds while unchanged, and still succeeds after a contentOnly rev bump with same digest.
        feeds.confirm_r2_pokemon_receipt(repo, prepared, receipt_path, fetch=fake_r2_fetch, pinned_keys=pinned)
        content_only_pointer = self._sign_pokemon_release({
            "schemaVersion": 1,
            "catalogKind": "pokemon",
            "revision": 28,
            "marketMappingsSHA256": mappings_sha,
            "sets": [{"providerSetID": "sv01", "displayName": "Scarlet & Violet Updated"}],
        }, priv)
        live_pointer = content_only_pointer
        feeds.confirm_r2_pokemon_receipt(repo, prepared, receipt_path, fetch=fake_r2_fetch, pinned_keys=pinned)

        # check_site_pokemon_receipt verifies both prepared index and restored site index + signed v1/current.json.
        site = self.root / "site_backup"
        feeds.restore(site, origin=feeds.ORIGIN,
                      fetch=lambda url, maximum=feeds.MAX_FILE_BYTES, absent_ok=False: (prepared / feeds.NAMESPACE / url.split("/" + feeds.NAMESPACE + "/", 1)[1]).read_bytes())
        (site / "v1").mkdir(parents=True, exist_ok=True)
        (site / "v1/current.json").write_bytes(content_only_pointer)
        snapshot_path = site / "v1/releases/28/pokemon-catalog-snapshot.json"
        snapshot_path.parent.mkdir(parents=True)
        snapshot_path.write_bytes(snapshot_rev27)
        feeds.check_site_pokemon_receipt(repo, site, prepared, receipt_path, pinned_keys=pinned)

        def stale_lane_fetch(url, *args, **kwargs):
            if url.endswith("/22873/prices"):
                return feeds.packed({"success": True, "errors": [], "results": [
                    {"productId": 487001, "subTypeName": "Holofoil", "marketPrice": 10},
                ]})
            return upstream_fetch(url, *args, **kwargs)

        stale_site = self.root / "same-groups-stale-lane"
        stale_scope = {**full_scope, (3, 22873): {487001: {"Holofoil"}}}
        feeds.prepare(stale_scope, self.root / "stale-lane-cache", stale_site,
                      fetch=stale_lane_fetch, now=lambda: self.captured, pause=lambda _: None)
        stale_receipt = self.root / "stale-receipt.json"
        feeds.write_pokemon_scope_receipt(captured_raw, stale_site, stale_receipt)
        with self.assertRaisesRegex(ValueError, "different Pokémon products or price lanes"):
            feeds.confirm_r2_pokemon_receipt(repo, stale_site, stale_receipt, fetch=fake_r2_fetch, pinned_keys=pinned)

        # Even a receipt matching the stale index must agree with the signed rows.
        substituted_scope = json.loads(captured_raw)
        substituted_scope["groups"] = [[22873, [[487001, ["Holofoil"]]]]]
        substituted_receipt = self.root / "substituted-receipt.json"
        feeds.write_pokemon_scope_receipt(feeds.packed(substituted_scope), stale_site, substituted_receipt)
        with self.assertRaisesRegex(ValueError, "rows disagree with the signed release"):
            feeds.confirm_r2_pokemon_receipt(repo, stale_site, substituted_receipt, fetch=fake_r2_fetch, pinned_keys=pinned)

        # Authority change altering marketMappingsSHA256 fails closed on both R2 confirm and site check.
        drifted_pointer = self._sign_pokemon_release({
            "schemaVersion": 1,
            "catalogKind": "pokemon",
            "revision": 29,
            "marketMappingsSHA256": "f" * 64,
            "sets": [{"providerSetID": "sv01"}],
        }, priv)
        live_pointer = drifted_pointer
        with self.assertRaisesRegex(ValueError, "pokemon market mappings changed"):
            feeds.confirm_r2_pokemon_receipt(repo, prepared, receipt_path, fetch=fake_r2_fetch, pinned_keys=pinned)
        (site / "v1/current.json").write_bytes(drifted_pointer)
        with self.assertRaisesRegex(ValueError, "pokemon market mappings changed"):
            feeds.check_site_pokemon_receipt(repo, site, prepared, receipt_path, pinned_keys=pinned)

        # Receipt bound to a different prepared index (without group 22873) fails closed.
        other_prepared = self.root / "other_prepared"
        feeds.prepare(feeds.scope_from_repo(repo), self.root / "cache3", other_prepared,
                      fetch=upstream_fetch, now=lambda: self.captured, pause=lambda _: None)
        with self.assertRaisesRegex(ValueError, "does not match Pokémon scope receipt"):
            feeds.confirm_r2_pokemon_receipt(repo, other_prepared, receipt_path, fetch=fake_r2_fetch, pinned_keys=pinned)

        # Mutated indexSHA256 claiming other_prepared also fails because repo+signed groups omit 22873.
        other_index_sha = feeds.digest((other_prepared / feeds.NAMESPACE / "index.json").read_bytes())
        mutated_receipt = json.loads(receipt_path.read_bytes())
        mutated_receipt["indexSHA256"] = other_index_sha
        bad_receipt_path = self.root / "bad-receipt.json"
        bad_receipt_path.write_bytes(feeds.packed(mutated_receipt))
        with self.assertRaisesRegex(ValueError, "do not match Pokémon scope receipt"):
            feeds.verify_pokemon_scope_receipt(repo, other_prepared, bad_receipt_path.read_bytes())

    def test_validate_site_allows_expanded_pokemon_group_count_up_to_19981_files(self):
        marker = self.marker
        product_bytes = feeds.packed({"success": True, "errors": [], "totalItems": 0, "results": [],
                                      "sourceBuild": marker, "sourceFetchedAt": self.captured})
        price_bytes = feeds.packed({"success": True, "errors": [], "totalItems": 0, "results": [],
                                    "sourceBuild": marker, "sourceFetchedAt": self.captured})
        product_sha, product_len = feeds.digest(product_bytes), len(product_bytes)
        price_sha, price_len = feeds.digest(price_bytes), len(price_bytes)
        marker_bytes = (marker + "\n").encode()
        files = {"last-updated.txt": marker_bytes}
        entries = [{"path": "last-updated.txt", "sha256": feeds.digest(marker_bytes), "byteCount": len(marker_bytes)}]
        # 901 groups = 1,803 files (above old 1,801 limit, well within 19,981 limit).
        for group in range(1, 902):
            p_path = f"tcgplayer/3/{group}/products"
            r_path = f"tcgplayer/3/{group}/prices"
            files[p_path] = product_bytes
            files[r_path] = price_bytes
            entries.append({"path": p_path, "sha256": product_sha, "byteCount": product_len})
            entries.append({"path": r_path, "sha256": price_sha, "byteCount": price_len})
        feeds.validate_site({"schemaVersion": 1, "sourceBuild": marker, "files": entries}, files)

        too_many_entries = entries + [entries[-1]] * (19_982 - len(entries))
        with self.assertRaisesRegex(ValueError, "Invalid price feed index"):
            feeds.validate_site({"schemaVersion": 1, "sourceBuild": marker, "files": too_many_entries}, files)


if __name__ == "__main__":
    unittest.main()
