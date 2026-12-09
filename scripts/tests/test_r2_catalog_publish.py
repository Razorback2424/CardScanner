import hashlib
from http.client import IncompleteRead
from io import BytesIO, StringIO
import json
from pathlib import Path
from ssl import SSLEOFError
import sys
import tempfile
import threading
import shutil
import unittest
from unittest.mock import patch
from urllib.error import HTTPError, URLError
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import r2_catalog_publish as r2
from catalog_sharding import build_manifest_payload, build_pointer_payload, canonical_bytes, encode_url, sha256_hex
import market_price_feeds as feeds
import market_price_v2 as v2
import publish_catalog

PUBLIC = "https://catalog-staging.example.test"


class PublicReadbackTests(unittest.TestCase):
    def test_retries_transient_http_and_transport_errors(self):
        transient_errors = (
            HTTPError(PUBLIC, 429, "Rate limited", {}, None),
            HTTPError(PUBLIC, 502, "Bad gateway", {}, None),
            URLError("Temporary name resolution failure"),
            TimeoutError(),
            ConnectionResetError(),
            IncompleteRead(b"partial"),
            SSLEOFError(8, "TLS connection closed during read"),
        )
        for error in transient_errors:
            with self.subTest(error=error), patch.object(r2, "build_opener") as make_opener, \
                    patch.object(r2.time, "sleep") as sleep, patch.object(r2.sys, "stderr", new_callable=StringIO):
                open_request = make_opener.return_value.open
                response = open_request.return_value.__enter__.return_value
                response.status = 200
                response.headers = {"Content-Type": "application/json"}
                if isinstance(error, (IncompleteRead, SSLEOFError)):
                    response.read.side_effect = [error, b"{}"]
                else:
                    open_request.side_effect = [error, open_request.return_value]
                    response.read.return_value = b"{}"

                self.assertEqual(r2.fetch_public(PUBLIC), (200, {"content-type": "application/json"}, b"{}"))
                self.assertEqual(open_request.call_count, 2)
                sleep.assert_called_once_with(1)

    def test_returns_404_without_retrying(self):
        with patch.object(r2, "build_opener") as make_opener, patch.object(r2.time, "sleep") as sleep:
            open_request = make_opener.return_value.open
            open_request.side_effect = HTTPError(PUBLIC, 404, "Not found", {}, None)

            self.assertEqual(r2.fetch_public(PUBLIC), (404, {}, b""))
            open_request.assert_called_once()
            sleep.assert_not_called()

    def test_stops_after_three_retries(self):
        with patch.object(r2, "build_opener") as make_opener, patch.object(r2.time, "sleep") as sleep, \
                patch.object(r2.sys, "stderr", new_callable=StringIO):
            open_request = make_opener.return_value.open
            open_request.side_effect = [HTTPError(PUBLIC, 503, "Unavailable", {}, None) for _ in range(4)]

            self.assertEqual(r2.fetch_public(PUBLIC), (503, {}, b""))
            self.assertEqual(open_request.call_count, 4)
            self.assertEqual([call.args for call in sleep.call_args_list], [(1,), (2,), (4,)])


class FakeBucket:
    """In-memory S3 bucket that serves its objects over a fake public host."""

    def __init__(self):
        self.objects = {}
        self.puts = []
        self.lock = threading.Lock()
        self.corrupt = set()

    def head(self, key):
        item = self.objects.get(key)
        if item is None:
            return None
        return {"sha256": item["sha256"], "content_type": item["content_type"],
                "cache_control": item["cache_control"], "etag": item["sha256"]}

    def put(self, item, *conditions):
        with self.lock:
            existing = self.objects.get(item["key"])
            if conditions == ("--if-none-match", "*") and existing is not None:
                raise r2.PublishError("R2 rejected a concurrent create")
            if conditions and conditions[0] == "--if-match" and (
                    existing is None or existing["sha256"] != conditions[1]):
                raise r2.PublishError("R2 rejected a concurrent replacement")
            self.puts.append(item["key"])
            self.objects[item["key"]] = {"body": item["path"].read_bytes(), "sha256": item["sha256"],
                                         "content_type": item["content_type"],
                                         "cache_control": item["cache_control"]}

    def fetch(self, url):
        key = url[len(PUBLIC) + 1:].split("?", 1)[0]
        item = self.objects.get(key)
        if item is None:
            return 404, {}, b""
        body = b"corrupted" if key in self.corrupt else item["body"]
        return 200, {"content-type": item["content_type"], "cache-control": item["cache_control"]}, body


class R2CatalogPublishTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.site = Path(temp.name) / "site"
        self.rules = r2.HostingRules.load()
        files = {
            "v1/current.json": b'{"revision":2}',
            "v1/releases/1/catalog-release.json": b'{"revision":1}',
            "v1/releases/2/catalog-release.json": b'{"revision":2}',
            "one-piece/v1/current.json": b'{"revision":7}',
            "one-piece/v1/releases/7/catalog-release.json": b'{"revision":7}',
            "one-piece/v1/market-price-scope.json": b'{"groups":[1]}',
            "market-prices/v1/index.json": b'{"build":"b"}',
            "market-prices/v1/last-updated.txt": b"2026-11-26T20:05:59+0000\n",
            "market-prices/v1/tcgplayer/2/1110/prices": b'{"results":[]}',
            "market-prices/v1/tcgplayer/2/1110/products": b'{"results":[]}',
            ".DS_Store": b"ignored",
            "v1/.hidden/file.json": b"ignored",
        }
        for relative, body in files.items():
            path = self.site / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(body)
        self.bucket = FakeBucket()

    def run_publish(self, **options):
        objects = r2.plan(self.site, self.rules)
        return r2.publish(objects, self.bucket, PUBLIC, fetch=self.bucket.fetch, log=lambda _: None, **options)

    def test_headers_match_the_firebase_hosting_rules(self):
        expected = {
            "v1/current.json": ("application/json", "no-cache"),
            "v1/releases/2/catalog-release.json": ("application/json", "public,max-age=31536000,immutable"),
            "one-piece/v1/market-price-scope.json": ("application/json", "no-cache"),
            "market-prices/v1/index.json": ("application/json", "public,max-age=300"),
            "market-prices/v1/last-updated.txt": ("text/plain; charset=utf-8", "no-cache"),
            "market-prices/v1/tcgplayer/2/1110/prices": ("application/json; charset=utf-8", "public,max-age=300"),
        }
        for relative, headers in expected.items():
            self.assertEqual(self.rules.headers(relative), headers, relative)

    def test_ignored_and_reserved_paths_are_not_published(self):
        keys = {item["key"] for item in r2.plan(self.site, self.rules)}
        self.assertNotIn(".DS_Store", keys)
        self.assertNotIn("v1/.hidden/file.json", keys)
        self.assertTrue(self.rules.ignored("__/firebase/init.js"))
        self.assertTrue(self.rules.ignored("firebase.json"))

    def test_tiers_publish_in_order_with_the_marker_last(self):
        self.run_publish()
        order = [r2.tier(key, self.rules.headers(key)[1]) for key in self.bucket.puts]
        self.assertEqual(order, sorted(order))
        self.assertEqual(self.bucket.puts[-1], "market-prices/v1/last-updated.txt")
        pointer = self.bucket.puts.index("v1/current.json")
        self.assertLess(self.bucket.puts.index("v1/releases/2/catalog-release.json"), pointer)
        self.assertLess(self.bucket.puts.index("market-prices/v1/index.json"), pointer)

    def test_failed_readback_stops_before_pointers_and_marker(self):
        original_put = self.bucket.put

        def put_and_corrupt(item):
            original_put(item)
            if item["key"] == "market-prices/v1/tcgplayer/2/1110/prices":
                self.bucket.corrupt.add(item["key"])

        self.bucket.put = put_and_corrupt
        with self.assertRaisesRegex(r2.PublishError, "SHA-256 mismatch"):
            self.run_publish()
        self.assertNotIn("market-prices/v1/index.json", self.bucket.objects)
        self.assertNotIn("v1/current.json", self.bucket.objects)
        self.assertNotIn("market-prices/v1/last-updated.txt", self.bucket.objects)

    def test_rerun_is_a_no_op(self):
        first = self.run_publish()
        self.bucket.puts.clear()
        second = self.run_publish()
        self.assertEqual(self.bucket.puts, [])
        self.assertEqual(second["uploaded"], 0)
        self.assertEqual(second["unchanged"], first["uploaded"])

    def test_changed_header_is_republished_without_changing_bytes(self):
        self.run_publish()
        self.bucket.objects["v1/current.json"]["cache_control"] = "public,max-age=3600"
        self.bucket.puts.clear()
        self.run_publish()
        self.assertEqual(self.bucket.puts, ["v1/current.json"])

    def test_existing_immutable_object_with_different_bytes_is_refused(self):
        self.run_publish()
        key = "v1/releases/1/catalog-release.json"
        self.bucket.objects[key]["sha256"] = hashlib.sha256(b"other").hexdigest()
        self.bucket.puts.clear()
        with self.assertRaisesRegex(r2.PublishError, "Immutable object"):
            self.run_publish()
        self.assertEqual(self.bucket.puts, [])

    def test_dry_run_uploads_nothing(self):
        summary = self.run_publish(dry_run=True)
        self.assertEqual(self.bucket.puts, [])
        self.assertEqual(summary["uploaded"], len(r2.plan(self.site, self.rules)))

    def test_unclassified_mutable_path_is_refused(self):
        stray = self.site / "notes" / "readme.json"
        stray.parent.mkdir(parents=True)
        stray.write_bytes(b"{}")
        with self.assertRaises(r2.PublishError):
            r2.plan(self.site, self.rules)

    def test_readback_rejects_wrong_headers(self):
        self.run_publish()
        item = next(i for i in r2.plan(self.site, self.rules) if i["key"] == "v1/current.json")
        self.bucket.objects["v1/current.json"]["cache_control"] = "public,max-age=600"
        with self.assertRaisesRegex(r2.PublishError, "cache-control"):
            r2.verify_readback(item, PUBLIC, self.bucket.fetch, "n")


class AtomicPriceV2Tests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.rules = r2.HostingRules.load()
        self.bucket = FakeBucket()

    ONE_PIECE_V2_POINTER = b'{"fixture":"one-piece/v2 revision 1"}'

    def fixture(self, name, marker="2026-11-26T20:05:59+00:00", price=12.34, *, omit=(), withdrawn=(),
                one_piece_v2=False):
        site = self.root / name
        old = site / feeds.NAMESPACE
        files = {"last-updated.txt": (marker + "\n").encode()}
        for category in (2, 3, 68, 71):
            if category in omit:
                continue
            for resource in ("products", "prices"):
                row = ({"productId": 123, "categoryId": category, "groupId": 1,
                        "name": "Fixture", "extendedData": []} if resource == "products" else
                       {"productId": 123, "subTypeName": "Normal", "marketPrice": price})
                files[f"tcgplayer/{category}/1/{resource}"] = feeds.packed(
                    {"success": True, "errors": [], "totalItems": 1, "results": [row],
                     "sourceBuild": marker, "sourceFetchedAt": marker})
        index = {"schemaVersion": 1, "sourceBuild": marker,
                 "files": [v2.entry(path, raw) for path, raw in sorted(files.items())]}
        files["index.json"] = feeds.packed(index)
        for path, raw in files.items():
            dest = old / path
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(raw)
        for game, (_, namespace) in feeds.CATALOG_NAMESPACES.items():
            lane = "Normal" if game == "one-piece" else "Unlimited"
            empty = game in withdrawn
            document = {"schemaVersion": 1, "game": game,
                "revision": 7 if empty else None, "pointerSHA256": "b" * 64 if empty else None,
                "catalogSHA256": "a" * 64, "groups": [] if empty else [[1, [[123, [lane]]]]]}
            if game == "one-piece" and one_piece_v2:
                # As `capture-r2-scopes --one-piece-v2` leaves it: only the v2 scope.
                namespace = feeds.ONE_PIECE_V2_NAMESPACE
                document |= {"revision": 1, "pointerSHA256": hashlib.sha256(self.ONE_PIECE_V2_POINTER).hexdigest()}
            scope = site / namespace / feeds.SCOPE_FILE
            scope.parent.mkdir(parents=True, exist_ok=True)
            scope.write_bytes(feeds.packed(document))
        pointer = v2.stage(site)
        return site, pointer

    def publish(self, site, **kwargs):
        return r2.publish(r2.plan(site, self.rules), self.bucket, PUBLIC,
                          fetch=self.bucket.fetch, log=lambda _: None, **kwargs)

    def test_primary_cli_publishes_with_only_r2_and_records_build_before_activation(self):
        site, pointer = self.fixture("primary", marker=feeds.stamp())
        shutil.rmtree(site / v2.V2)
        reads = []

        def scope_fetch(url, maximum, *, absent_ok=False):
            self.assertTrue(url.startswith(feeds.R2_ORIGIN + "/"), url)
            reads.append(url)
            if url.endswith("/current.json"):
                self.assertTrue(absent_ok)
                return None
            return (site / url.removeprefix(feeds.R2_ORIGIN + "/")).read_bytes()

        def publish(*args, **options):
            return real_publish(*args, **options, log=lambda _: None,
                                fetch=lambda url: self.bucket.fetch(PUBLIC + url.removeprefix(feeds.R2_ORIGIN)))

        real_publish = r2.publish
        with patch.object(r2, "AwsCliStore", return_value=self.bucket), patch.object(r2, "publish", side_effect=publish), \
                patch.object(r2, "confirm_r2_scopes", side_effect=lambda root: feeds.confirm_r2_scopes(root, scope_fetch)), \
                patch.object(feeds, "build_opener", side_effect=AssertionError("Unexpected network request")):
            self.assertEqual(r2.main(["--primary-prices", "--site", str(site), "--public-base", feeds.R2_ORIGIN,
                                     "--bucket", "fixture", "--account-id", "a" * 32]), 0)
        receipt = f"{r2.VERIFIED}{pointer['build']}.json"
        self.assertLess(self.bucket.puts.index(receipt), self.bucket.puts.index(v2.LATEST))
        self.assertEqual(self.bucket.objects[receipt]["body"], feeds.packed(pointer))
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(pointer))
        self.assertEqual(self.bucket.puts[-1], feeds.NAMESPACE + "/last-updated.txt")
        self.assertTrue(all(key.startswith("market-prices/") for key in self.bucket.puts))
        self.assertEqual(len(reads), 2 * 2 * len(feeds.CATALOG_NAMESPACES))

    def test_one_piece_v2_scoped_prices_publish_back_up_and_keep_the_v1_rollback_scope(self):
        """The daily price path after One Piece activation, from capture to backup checks."""
        site, pointer = self.fixture("op-v2", marker=feeds.stamp(), one_piece_v2=True)
        v2_scope = "one-piece/v2/market-price-scope.json"
        self.assertFalse((site / "one-piece/v1" / feeds.SCOPE_FILE).exists())
        shutil.rmtree(site / v2.V2)
        r2_objects = {v2_scope: (site / v2_scope).read_bytes(),
                      "one-piece/v2/current.json": self.ONE_PIECE_V2_POINTER,
                      f"yugioh/v1/{feeds.SCOPE_FILE}": (site / "yugioh/v1" / feeds.SCOPE_FILE).read_bytes()}
        # This test exercises price writes and backup layout. The pipeline
        # fixture covers signature and catalog projection checks end to end.
        self.enterContext(patch.object(feeds, "verified_one_piece_v2_scope", return_value=r2_objects[v2_scope]))

        def scope_fetch(url, maximum, *, absent_ok=False):
            self.assertTrue(url.startswith(feeds.R2_ORIGIN + "/"), url)
            key = url.removeprefix(feeds.R2_ORIGIN + "/").split("?", 1)[0]
            return r2_objects.get(key) if absent_ok else r2_objects[key]

        def publish(*args, **options):
            return real_publish(*args, **options, log=lambda _: None,
                                fetch=lambda url: self.bucket.fetch(PUBLIC + url.removeprefix(feeds.R2_ORIGIN)))

        # 1. R2 publication: the staged v2 scope is an input, never written.
        real_publish = r2.publish
        with patch.object(r2, "AwsCliStore", return_value=self.bucket), patch.object(r2, "publish", side_effect=publish), \
                patch.object(r2, "confirm_r2_scopes", side_effect=lambda root: feeds.confirm_r2_scopes(root, scope_fetch)), \
                patch.object(feeds, "build_opener", side_effect=AssertionError("Unexpected network request")):
            self.assertEqual(r2.main(["--primary-prices", "--site", str(site), "--public-base", feeds.R2_ORIGIN,
                                     "--bucket", "fixture", "--account-id", "a" * 32]), 0)
        self.assertTrue(all(key.startswith("market-prices/") for key in self.bucket.puts))
        build = f"{v2.V2}/builds/{pointer['build']}"
        self.assertEqual(self.bucket.objects[f"{build}/scopes/one-piece.json"]["body"], r2_objects[v2_scope])
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(pointer))

        # 2. Firebase backup: the restored site regenerates v1 scopes for v1
        # rollback clients; the prepared v2 scope must still be R2's active one.
        backup = self.root / "backup"
        for game, (_, namespace) in feeds.CATALOG_NAMESPACES.items():
            source = site / feeds.captured_scope_namespace(site, game) / feeds.SCOPE_FILE
            target = backup / namespace / feeds.SCOPE_FILE
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(feeds.packed(json.loads(source.read_bytes()) | {"revision": None, "pointerSHA256": None})
                               if game == "one-piece" else source.read_bytes())
        feeds.check_catalog_scopes(backup, site, scope_fetch)
        # Build history and rollback read the build's own scope files.
        self.assertIn(f"/{build}/scopes/one-piece.json",
                      __import__("market_price_rollback").local_build_expected_paths(site, pointer["build"]))
        r2_objects[v2_scope] = feeds.packed(json.loads(r2_objects[v2_scope]) | {"catalogSHA256": "c" * 64})
        with self.assertRaisesRegex(ValueError, "one-piece price scope changed"):
            feeds.check_catalog_scopes(backup, site, scope_fetch)
        (backup / "one-piece/v1" / feeds.SCOPE_FILE).unlink()
        with self.assertRaises(FileNotFoundError):
            feeds.check_catalog_scopes(backup, site, scope_fetch)

    def test_primary_prices_read_v2_scopes_without_touching_sharded_catalogs(self):
        """Prices prepared from yugioh/v2 and one-piece/v2 publish only market-prices/ keys."""
        site, pointer = self.fixture("v2-scoped", marker=feeds.stamp())
        shutil.rmtree(site / v2.V2)
        for game, namespace in feeds.V2_SCOPE_NAMESPACES.items():
            scope = site / namespace / feeds.SCOPE_FILE
            scope.parent.mkdir(parents=True)
            shutil.move(site / feeds.CATALOG_NAMESPACES[game][1] / feeds.SCOPE_FILE, scope)

        def publish(*args, **options):
            return real_publish(*args, **options, log=lambda _: None,
                                fetch=lambda url: self.bucket.fetch(PUBLIC + url.removeprefix(feeds.R2_ORIGIN)))

        real_publish = r2.publish
        with patch.object(r2, "AwsCliStore", return_value=self.bucket), patch.object(r2, "publish", side_effect=publish), \
                patch.object(r2, "confirm_r2_scopes", side_effect=lambda root: None), \
                patch.object(feeds, "build_opener", side_effect=AssertionError("Unexpected network request")):
            self.assertEqual(r2.main(["--primary-prices", "--site", str(site), "--public-base", feeds.R2_ORIGIN,
                                     "--bucket", "fixture", "--account-id", "a" * 32]), 0)
        self.assertTrue(self.bucket.puts)
        self.assertTrue(all(key.startswith("market-prices/") for key in self.bucket.puts))

    def test_interrupted_catalog_sync_can_reuse_the_scope_bound_to_active_catalog(self):
        site, pointer = self.fixture("prior")
        key = "one-piece/v1/market-price-scope.json"
        old = (site / key).read_bytes()
        newer = json.loads(old) | {"revision": 2, "pointerSHA256": "1" * 64}
        public = {
            key: feeds.packed(newer),
            v2.LATEST: feeds.packed(pointer),
            f"{v2.V2}/builds/{pointer['build']}/scopes/one-piece.json": old,
        }

        def fetch(url, maximum, *, absent_ok=False):
            self.assertTrue(url.startswith(feeds.R2_ORIGIN + "/"))
            key = url.removeprefix(feeds.R2_ORIGIN + "/")
            return public.get(key) if absent_ok else public[key]

        self.assertEqual(feeds.read_r2_scope("one-piece", "one-piece/v1", fetch), old)
        scope = f"{v2.V2}/builds/{pointer['build']}/scopes/one-piece.json"
        public[scope] = public[scope].replace(b'"Normal"', b'"Foil"')
        with self.assertRaisesRegex(ValueError, "failed its build checks"):
            feeds.read_r2_scope("one-piece", "one-piece/v1", fetch)

    def test_same_capture_same_build_and_coverage(self):
        first, a = self.fixture("a")
        second, b = self.fixture("b")
        self.assertEqual(a, b)
        for row in a["files"]:
            path = row["path"]
            self.assertEqual((first / v2.V2 / "builds" / a["build"] / path).read_bytes(),
                             (second / v2.V2 / "builds" / b["build"] / path).read_bytes())
        _, corrected = self.fixture("corrected", price=99)
        self.assertNotEqual(a["build"], corrected["build"])
        self.assertEqual(a["sourceBuild"], corrected["sourceBuild"])

    def test_activation_before_legacy_updates_and_idempotent_retry(self):
        site, pointer = self.fixture("a")
        self.publish(site)
        index = self.bucket.puts.index(v2.LATEST)
        self.assertTrue(all(key.startswith(v2.V2 + "/builds/") for key in self.bucket.puts[:index]))
        self.assertEqual(self.bucket.puts[-1], feeds.NAMESPACE + "/last-updated.txt")
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(pointer))
        self.bucket.puts.clear()
        summary = self.publish(site)
        self.assertEqual(summary["uploaded"], 0)
        self.assertEqual(self.bucket.puts, [])

    def test_corrupt_immutable_readback_never_switches_pointer(self):
        old, pointer = self.fixture("old")
        self.publish(old)
        new, candidate = self.fixture("new", price=99)
        key = f"{v2.V2}/builds/{candidate['build']}/tcgplayer/3/1/prices"
        self.bucket.corrupt.add(key)
        with self.assertRaisesRegex(r2.PublishError, "SHA-256 mismatch"):
            self.publish(new, record_build=True)
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(pointer))
        self.assertNotIn(f"{r2.VERIFIED}{candidate['build']}.json", self.bucket.objects)
        # Even if the failed attempt uploaded it, retry must reverify it.
        with self.assertRaisesRegex(r2.PublishError, "SHA-256 mismatch"):
            self.publish(new)
        self.bucket.corrupt.clear()
        self.publish(new)
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(candidate))

    def test_v1_failure_does_not_break_v2_and_retry_repairs(self):
        old, _ = self.fixture("old")
        self.publish(old)
        new, pointer = self.fixture("new", price=99)
        key = feeds.NAMESPACE + "/tcgplayer/3/1/prices"
        self.bucket.corrupt.add(key)
        with self.assertRaisesRegex(r2.PublishError, "SHA-256 mismatch"):
            self.publish(new)
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(pointer))
        self.bucket.corrupt.clear()
        self.publish(new, verify_all=True)
        self.assertEqual(self.bucket.objects[key]["body"], (new / key).read_bytes())

    def test_older_and_superseded_same_day_candidates_cannot_activate(self):
        new, pointer = self.fixture("new", marker="2026-11-27T20:05:59+00:00")
        self.publish(new)
        old, _ = self.fixture("old")
        with self.assertRaisesRegex(r2.PublishError, "older v2"):
            self.publish(old)
        same, _ = self.fixture("same", marker=pointer["sourceBuild"], price=99)
        def superseded():
            raise ValueError("Firebase changed")
        with self.assertRaisesRegex(ValueError, "Firebase changed"):
            self.publish(same, confirm_current=superseded)
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(pointer))

    def test_missing_or_modified_staged_files_are_rejected(self):
        site, pointer = self.fixture("a")
        path = site / v2.V2 / "builds" / pointer["build"] / "tcgplayer/3/1/prices"
        raw = path.read_bytes()
        path.unlink()
        with self.assertRaisesRegex(r2.PublishError, "Incomplete"):
            self.publish(site)
        path.write_bytes(raw + b" ")
        with self.assertRaisesRegex(r2.PublishError, "hash/size mismatch"):
            self.publish(site)
        self.assertEqual(self.bucket.puts, [])

    def test_catalog_only_mirror_keeps_previous_v2_build(self):
        site, pointer = self.fixture("a")
        self.publish(site)
        catalog = self.root / "catalog" / "v1" / "current.json"
        catalog.parent.mkdir(parents=True)
        catalog.write_bytes(b"{}")
        self.publish(catalog.parents[1])
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(pointer))
        self.assertTrue(all(f"{v2.V2}/builds/{pointer['build']}/{row['path']}" in self.bucket.objects
                            for row in pointer["files"]))

    def test_authorized_empty_scopes_can_publish_without_affecting_other_games(self):
        old, _ = self.fixture("old")
        self.publish(old)
        site, pointer = self.fixture("withdrawn", omit=(2, 68), withdrawn=("yugioh", "one-piece"))
        self.publish(site)
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(pointer))
        paths = {row["path"] for row in pointer["files"]}
        self.assertIn("scopes/yugioh.json", paths)
        self.assertIn("scopes/one-piece.json", paths)
        self.assertTrue(any(path.startswith("tcgplayer/3/") for path in paths))
        self.assertTrue(any(path.startswith("tcgplayer/71/") for path in paths))
        self.assertFalse(any(path.startswith(("tcgplayer/2/", "tcgplayer/68/")) for path in paths))

    def test_missing_or_unexpected_scope_groups_are_refused(self):
        with self.assertRaisesRegex(ValueError, "authorized catalog scope: yugioh"):
            self.fixture("missing", omit=(2,))
        with self.assertRaisesRegex(ValueError, "authorized catalog scope: one-piece"):
            self.fixture("stray", withdrawn=("one-piece",))
        with self.assertRaisesRegex(ValueError, "no groups for category 3"):
            self.fixture("missing-pokemon", omit=(3,))

    def test_retry_repairs_corrupted_legacy_bytes_with_matching_metadata(self):
        site, pointer = self.fixture("old")
        self.publish(site)
        key = feeds.NAMESPACE + "/tcgplayer/3/1/prices"
        self.bucket.objects[key]["body"] = b"wrong bytes"
        self.bucket.puts.clear()
        result = self.publish(site)
        self.assertEqual(self.bucket.puts, [key])
        self.assertEqual(self.bucket.objects[key]["body"], (site / key).read_bytes())
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(pointer))
        self.assertEqual(result["uploaded"], 1)
        self.assertEqual(result["unchanged"] + result["uploaded"], result["verified"])

    def test_retry_never_overwrites_corrupted_immutable_bytes(self):
        site, pointer = self.fixture("old")
        self.publish(site)
        key = f"{v2.V2}/builds/{pointer['build']}/tcgplayer/3/1/prices"
        self.bucket.objects[key]["body"] = b"wrong bytes"
        self.bucket.puts.clear()
        with self.assertRaisesRegex(r2.PublishError, "SHA-256 mismatch"):
            self.publish(site)
        self.assertEqual(self.bucket.puts, [])

    def test_pointer_preflight_and_readback_use_distinct_cache_keys(self):
        old, _ = self.fixture("old")
        self.publish(old)
        site, pointer = self.fixture("corrected", price=99)
        cache = {}
        pointer_urls = []

        def caching_fetch(url):
            if "/" + v2.LATEST + "?" in url:
                pointer_urls.append(url)
                if url not in cache:
                    cache[url] = self.bucket.fetch(url)
                return cache[url]
            return self.bucket.fetch(url)

        r2.publish(r2.plan(site, self.rules), self.bucket, PUBLIC, fetch=caching_fetch,
                   log=lambda _: None)
        self.assertEqual(len(pointer_urls), 2)
        self.assertNotEqual(*pointer_urls)
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(pointer))

    def test_network_retries_and_confirmed_legacy_corruption_repair(self):
        site, _ = self.fixture("old")
        self.publish(site)
        key = feeds.NAMESPACE + "/tcgplayer/3/1/prices"
        self.bucket.puts.clear()
        self.bucket.objects[key]["body"] = b"wrong bytes"
        requests = []
        unavailable_reads = 5

        def open_request(request, timeout):
            nonlocal unavailable_reads
            url = request.full_url
            if "/" + key + "?" in url:
                requests.append(url)
                if unavailable_reads:
                    unavailable_reads -= 1
                    raise HTTPError(url, 503, "Unavailable", {}, None)
            status, headers, body = self.bucket.fetch(url)
            response = BytesIO(body)
            response.status = status
            response.headers = headers
            return response

        objects = r2.plan(site, self.rules)
        with patch.object(r2, "build_opener") as make_opener, patch.object(r2.time, "sleep") as sleep, \
                patch.object(r2.sys, "stderr", new_callable=StringIO):
            make_opener.return_value.open.side_effect = open_request
            with self.assertRaisesRegex(r2.PublishError, "HTTP 503"):
                r2.publish(objects, self.bucket, PUBLIC, log=lambda _: None)
            self.assertEqual(self.bucket.puts, [])
            self.assertEqual(len(requests), 4)

            requests.clear()
            r2.publish(objects, self.bucket, PUBLIC, log=lambda _: None)
            self.assertEqual(self.bucket.puts, [key])
            self.assertEqual(self.bucket.objects[key]["body"], (site / key).read_bytes())
            failed_url, retried_url, repaired_url = requests
            self.assertEqual(failed_url, retried_url)
            self.assertNotEqual(retried_url, repaired_url)
            self.assertEqual([call.args for call in sleep.call_args_list], [(1,), (2,), (4,), (1,)])

    def test_headers(self):
        self.assertEqual(self.rules.headers(v2.LATEST), ("application/json; charset=utf-8", "no-cache"))
        self.assertEqual(self.rules.headers(v2.V2 + "/builds/a/tcgplayer/3/1/prices"),
                         ("application/json; charset=utf-8", "public,max-age=31536000,immutable"))
        self.assertEqual(self.rules.headers(v2.V2 + "/builds/a/last-updated.txt"),
                         ("text/plain; charset=utf-8", "public,max-age=31536000,immutable"))

    def test_swift_v2_manifest_parity_fixture_matches_python_canonical_build_id(self):
        fixture_path = ROOT / "TradingCardScannerTests/Fixtures/TCGCSVPriceV2ManifestParity.json"
        raw = fixture_path.read_bytes()
        pointer = v2.validate_pointer(raw)
        recomputed = v2.pointer_for(pointer["sourceBuild"], pointer["files"])
        self.assertEqual(recomputed["build"], pointer["build"])
        self.assertEqual(feeds.packed(recomputed), raw)
        self.assertEqual(pointer["build"], "cc512246f9c9cc6ba430eb79dc898c7df19e0d5b9b233cdd785986c8ab7c0aee")


class PrimaryCatalogPublishTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.rules = r2.HostingRules.load()
        self.bucket = FakeBucket()

    def stage_sharded_catalog(self, revision, predecessor=None, namespace="yugioh/v2"):
        site = self.root / f"sharded-{namespace.replace('/', '-')}-{revision}"
        game = namespace.split("/")[0]
        timestamp = "2026-12-03T00:00:00Z"

        def envelope(payload):
            # The transport tests exercise the verified artifact's structure.
            # Signature verification is exercised by the native publisher.
            return canonical_bytes({"keyID": f"{game}-production-fixture",
                                    "payload": encode_url(canonical_bytes(payload)),
                                    "signature": encode_url(bytes(64))})

        previous_path = predecessor / namespace / "current.json" if predecessor else None
        previous_manifest = next((predecessor / namespace / "manifests").glob("*.json")).stem if predecessor else None
        shard_data = canonical_bytes({"fixtureRevision": revision})
        shard_hash = sha256_hex(shard_data)
        shard = f"{namespace}/shards/{shard_hash}.json"
        manifest = build_manifest_payload(
            game=game, revision=revision, status="approved", generation=f"fixture-{revision}",
            policy_version="fixture", captured_at=timestamp, review_id="fixture",
            parent_revision=revision - 1 if predecessor else None, parent_manifest_sha256=previous_manifest,
            summary={"printingCount": 1},
            shard_entries=[{"id": "meta", "kind": "metadata", "path": shard,
                            "sha256": shard_hash, "bytes": len(shard_data)}],
        )
        signed_manifest = envelope(manifest)
        pointer = build_pointer_payload(manifest=manifest, manifest_envelope_bytes=signed_manifest, published_at=timestamp)
        files = {shard: shard_data, pointer["manifestPath"]: signed_manifest,
                 f"{namespace}/current.json": envelope(pointer)}
        if namespace in r2.SCOPED_CATALOG_NAMESPACES:
            files[f"{namespace}/market-price-scope.json"] = canonical_bytes({
                "schemaVersion": 1, "game": game, "revision": revision,
                "pointerSHA256": sha256_hex(files[f"{namespace}/current.json"]),
                "catalogSHA256": shard_hash, "groups": [[revision, [[1, ["Normal"]]]]]})
        for key, data in files.items():
            path = site / key
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        return site, r2.build_catalog_metadata(
            site, namespace, revision, previous_revision=revision - 1 if predecessor else None,
            previous_pointer_path=previous_path, rules=self.rules,
        )

    def test_a_scoped_sharded_catalog_writes_its_scope_before_the_pointer_on_first_and_later_revisions(self):
        """One Piece v2 is sharded and price-scoped. Its first production publish
        conditioned the new scope on the pointer's ETag and was refused. Each
        object's write condition is its own state. The scope goes first (A4)."""
        first, metadata = self.stage_sharded_catalog(1, namespace="one-piece/v2")
        self.publish_catalog(first, metadata)
        pointer, scope = "one-piece/v2/current.json", "one-piece/v2/market-price-scope.json"
        self.assertEqual(self.bucket.puts[-2:], [scope, pointer])
        self.assertEqual(self.bucket.objects[scope]["body"], (first / scope).read_bytes())
        second, next_metadata = self.stage_sharded_catalog(2, predecessor=first, namespace="one-piece/v2")
        self.publish_catalog(second, next_metadata)
        self.assertEqual(self.bucket.puts[-2:], [scope, pointer])
        self.assertEqual(self.bucket.objects[scope]["body"], (second / scope).read_bytes())

    def test_a_retry_after_the_pointer_moved_writes_only_the_missing_scope(self):
        site, metadata = self.stage_sharded_catalog(1, namespace="one-piece/v2")
        scope = "one-piece/v2/market-price-scope.json"
        objects = [item for item in r2.plan(site, self.rules) if item["key"] != scope]
        r2.publish(objects, self.bucket, PUBLIC, fetch=self.bucket.fetch, log=lambda _: None)
        self.assertNotIn(scope, self.bucket.objects)
        before = list(self.bucket.puts)
        self.publish_catalog(site, metadata)
        self.assertEqual(self.bucket.puts[len(before):], [scope])

    def test_sharded_catalog_verifies_all_references_and_writes_pointer_last(self):
        first, metadata = self.stage_sharded_catalog(1)
        self.publish_catalog(first, metadata)
        pointer = "yugioh/v2/current.json"
        self.assertEqual(self.bucket.puts[-1], pointer)
        self.assertEqual(self.bucket.objects[pointer]["cache_control"], "no-cache")
        second, next_metadata = self.stage_sharded_catalog(2, predecessor=first)
        shard = next((second / "yugioh/v2/shards").glob("*.json"))
        data = shard.read_bytes()
        shard.write_bytes(b"corrupt")
        with self.assertRaisesRegex(r2.PublishError, "content hash or size"):
            self.publish_catalog(second, next_metadata)
        self.assertEqual(self.bucket.objects[pointer]["body"], (first / pointer).read_bytes())
        shard.write_bytes(data)
        self.publish_catalog(second, next_metadata)
        self.assertEqual(self.bucket.puts[-1], pointer)
        self.assertEqual(self.bucket.objects[pointer]["body"], (second / pointer).read_bytes())
        for key in metadata["immutableFiles"]:
            self.assertIn(key, self.bucket.objects)
        self.assertEqual(self.publish_catalog(second, next_metadata)["uploaded"], 0)

    def test_sharded_catalog_concurrent_pointer_change_refuses_stale_activation(self):
        first, metadata = self.stage_sharded_catalog(1)
        self.publish_catalog(first, metadata)
        second, next_metadata = self.stage_sharded_catalog(2, predecessor=first)
        pointer = "yugioh/v2/current.json"
        put = self.bucket.put

        def simulate_concurrent_change(item, *conditions):
            if item["key"] == pointer:
                self.bucket.objects[pointer]["sha256"] = "new-pointer-etag"
            put(item, *conditions)

        self.bucket.put = simulate_concurrent_change
        with self.assertRaisesRegex(r2.PublishError, "concurrent replacement"):
            self.publish_catalog(second, next_metadata)
        self.assertEqual(self.bucket.objects[pointer]["body"], (first / pointer).read_bytes())

    def test_sharded_dry_run_checks_predecessor_without_uploading(self):
        first, metadata = self.stage_sharded_catalog(1)
        second, next_metadata = self.stage_sharded_catalog(2, predecessor=first)
        expected = r2.plan(second, self.rules)
        with self.assertRaisesRegex(r2.PublishError, "missing; refusing implicit re-baseline"):
            r2.publish(expected, self.bucket, PUBLIC, dry_run=True, fetch=self.bucket.fetch,
                       catalog_metadata=next_metadata)
        self.assertEqual(self.bucket.puts, [])
        self.publish_catalog(first, metadata)
        self.bucket.puts.clear()
        r2.publish(expected, self.bucket, PUBLIC, dry_run=True, fetch=self.bucket.fetch,
                   catalog_metadata=next_metadata)
        self.assertEqual(self.bucket.puts, [])

    def test_yugioh_archive_transfers_only_the_approved_revision(self):
        first, _ = self.stage_sharded_catalog(1)
        second, metadata = self.stage_sharded_catalog(2, predecessor=first)
        yugioh = publish_catalog.GAMES["yugioh"]
        (second / "yugioh/v2/previous.json").write_bytes((first / yugioh.pointer).read_bytes())
        metadata_path = self.root / "metadata.json"
        metadata_path.write_bytes(feeds.packed(metadata))
        archive = self.root / "candidate.zip"
        publish_catalog.pack(yugioh, second, metadata_path, archive)
        unpacked = self.root / "unpacked"
        publish_catalog.unpack(yugioh, archive, unpacked)
        self.assertEqual((unpacked / publish_catalog.METADATA).read_bytes(), metadata_path.read_bytes())
        r2.validate_primary_catalog_plan(r2.plan(unpacked / "site", self.rules), metadata)
        with ZipFile(archive, "a") as zip_file:
            zip_file.writestr("../unexpected.json", b"{}")
        with self.assertRaisesRegex(ValueError, "unexpected or missing files"):
            publish_catalog.unpack(yugioh, archive, self.root / "rejected")

    def stage_catalog(self, name, namespace, revision, payload, *, previous_revision=None, previous_pointer=None,
                      extra_files=(), scope_groups=None):
        site = self.root / name / "site"
        release_dir = site / namespace / "releases" / str(revision)
        release_dir.mkdir(parents=True, exist_ok=True)
        (release_dir / "catalog-release.json").write_bytes(payload)
        for filename, body in extra_files:
            (release_dir / filename).write_bytes(body)
        (site / namespace / "current.json").write_bytes(payload)
        if namespace in r2.SCOPED_CATALOG_NAMESPACES:
            game = r2.SCOPED_CATALOG_NAMESPACES[namespace]
            lane = "Normal" if game == "one-piece" else "Unlimited"
            groups = [[1, [[123, [lane]]]]] if scope_groups is None else scope_groups
            scope_doc = {
                "schemaVersion": 1,
                "game": game,
                "revision": revision,
                "catalogSHA256": hashlib.sha256(payload).hexdigest(),
                "pointerSHA256": hashlib.sha256(payload).hexdigest(),
                "groups": groups,
            }
            (site / namespace / feeds.SCOPE_FILE).write_bytes(feeds.packed(scope_doc))
        metadata = r2.build_catalog_metadata(
            site, namespace, revision,
            previous_revision=previous_revision,
            previous_pointer_path=previous_pointer,
            rules=self.rules,
        )
        metadata_path = self.root / name / "catalog-publish-metadata.json"
        metadata_path.write_bytes(feeds.packed(metadata))
        return site, metadata, metadata_path

    def publish_catalog(self, site, metadata, **options):
        objects = r2.plan(site, self.rules)
        return r2.publish(objects, self.bucket, PUBLIC, fetch=self.bucket.fetch,
                          log=lambda _: None, catalog_metadata=metadata, **options)

    def test_primary_catalog_publishes_immutable_then_scope_then_pointer_and_keeps_history(self):
        rev1_site, rev1_meta, _ = self.stage_catalog("op-1", "one-piece/v1", 1, b'{"rev":1}')
        self.publish_catalog(rev1_site, rev1_meta)
        self.assertEqual(self.bucket.puts, [
            "one-piece/v1/releases/1/catalog-release.json",
            "one-piece/v1/market-price-scope.json",
            "one-piece/v1/current.json",
        ])

        rev2_site, rev2_meta, _ = self.stage_catalog(
            "op-2", "one-piece/v1", 2, b'{"rev":2}',
            previous_revision=1, previous_pointer=rev1_site / "one-piece/v1/current.json",
        )
        self.bucket.puts.clear()
        self.publish_catalog(rev2_site, rev2_meta)
        self.assertEqual(self.bucket.puts, [
            "one-piece/v1/releases/2/catalog-release.json",
            "one-piece/v1/market-price-scope.json",
            "one-piece/v1/current.json",
        ])
        # Historical revision 1 remains intact in R2.
        self.assertEqual(self.bucket.objects["one-piece/v1/releases/1/catalog-release.json"]["body"], b'{"rev":1}')
        self.assertEqual(self.bucket.objects["one-piece/v1/current.json"]["body"], b'{"rev":2}')

    def test_failed_pointer_upload_keeps_the_old_pointer_whose_scope_prices_recover(self):
        """A4: the scope goes first. A run stopped before its pointer leaves the
        previous pointer active. Price preparation reads that pointer's scope
        from the active immutable price build, and a rerun completes the
        publication. With no price build for that pointer it fails closed."""
        rev1_site, rev1_meta, _ = self.stage_catalog("op-scope-1", "one-piece/v1", 1, b'{"rev":1}')
        self.publish_catalog(rev1_site, rev1_meta)
        original_scope = self.bucket.objects["one-piece/v1/market-price-scope.json"]["body"]
        rev2_site, rev2_meta, _ = self.stage_catalog(
            "op-scope-2", "one-piece/v1", 2, b'{"rev":2}',
            previous_revision=1, previous_pointer=rev1_site / "one-piece/v1/current.json",
        )
        real_put = self.bucket.put

        def fail_on_pointer_put(item):
            if item["key"] == "one-piece/v1/current.json":
                raise r2.PublishError("Simulated pointer upload failure")
            return real_put(item)

        self.bucket.puts.clear()
        with patch.object(self.bucket, "put", side_effect=fail_on_pointer_put):
            with self.assertRaisesRegex(r2.PublishError, "Simulated pointer upload failure"):
                self.publish_catalog(rev2_site, rev2_meta)
        self.assertEqual(self.bucket.puts, ["one-piece/v1/releases/2/catalog-release.json",
                                            "one-piece/v1/market-price-scope.json"])
        self.assertEqual(self.bucket.objects["one-piece/v1/current.json"]["body"], b'{"rev":1}')

        def price_build(scope):
            files = {"index.json": b"{}", "last-updated.txt": b"2026-12-08T00:00:00Z",
                     "scopes/one-piece.json": scope, "scopes/yugioh.json": b"{}",
                     "tcgplayer/68/1/products": b"p", "tcgplayer/68/1/prices": b"q"}
            pointer = v2.pointer_for("2026-12-08T00:00:00Z", [v2.entry(k, v) for k, v in files.items()])
            return {v2.LATEST: feeds.packed(pointer),
                    f"{v2.V2}/builds/{pointer['build']}/scopes/one-piece.json": scope}

        def fetcher(extra):
            def fetch(url, maximum, absent_ok=False):
                key = url.removeprefix(feeds.R2_ORIGIN + "/")
                body = extra.get(key, self.bucket.objects.get(key, {}).get("body"))
                if body is None and not absent_ok:
                    raise ValueError(f"missing {key}")
                return body
            return fetch

        self.assertEqual(feeds.read_r2_scope("one-piece", "one-piece/v1", fetcher(price_build(original_scope))),
                         original_scope)
        # A price build older than the active pointer cannot stand in for it.
        stale = feeds.packed({**json.loads(original_scope), "pointerSHA256": "0" * 64})
        with self.assertRaisesRegex(ValueError, "does not match its active catalog"):
            feeds.read_r2_scope("one-piece", "one-piece/v1", fetcher(price_build(stale)))
        # A rerun completes the publication; the scope is already in place.
        self.bucket.puts.clear()
        self.publish_catalog(rev2_site, rev2_meta)
        self.assertEqual(self.bucket.puts, ["one-piece/v1/current.json"])
        self.assertEqual(feeds.read_r2_scope("one-piece", "one-piece/v1", fetcher({})),
                         (rev2_site / "one-piece/v1/market-price-scope.json").read_bytes())

    def test_interrupted_immutable_upload_leaves_pointer_and_scope_untouched_and_retry_reverifies(self):
        rev1_site, rev1_meta, _ = self.stage_catalog("pk-1", "v1", 1, b'{"rev":1}',
                                                     extra_files=(("pokemon-catalog-snapshot.json", b'{"snap":1}'),))
        self.publish_catalog(rev1_site, rev1_meta)
        rev2_site, rev2_meta, _ = self.stage_catalog(
            "pk-2", "v1", 2, b'{"rev":2}',
            previous_revision=1, previous_pointer=rev1_site / "v1/current.json",
            extra_files=(("pokemon-catalog-snapshot.json", b'{"snap":2}'),),
        )
        self.bucket.corrupt.add("v1/releases/2/pokemon-catalog-snapshot.json")
        with self.assertRaisesRegex(r2.PublishError, "SHA-256 mismatch"):
            self.publish_catalog(rev2_site, rev2_meta)
        # Pointer must remain on rev 1.
        self.assertEqual(self.bucket.objects["v1/current.json"]["body"], b'{"rev":1}')
        # Retry must reverify immutable bytes even though metadata already matches, and never overwrite immutable.
        self.bucket.puts.clear()
        with self.assertRaisesRegex(r2.PublishError, "SHA-256 mismatch"):
            self.publish_catalog(rev2_site, rev2_meta)
        self.assertEqual(self.bucket.puts, [])
        self.assertEqual(self.bucket.objects["v1/current.json"]["body"], b'{"rev":1}')
        # Once readback returns intact bytes, retry activates rev 2 cleanly.
        self.bucket.corrupt.clear()
        self.publish_catalog(rev2_site, rev2_meta)
        self.assertEqual(self.bucket.objects["v1/current.json"]["body"], b'{"rev":2}')
        # Idempotent retry after pointer activation succeeds without re-uploading.
        self.bucket.puts.clear()
        summary = self.publish_catalog(rev2_site, rev2_meta)
        self.assertEqual(self.bucket.puts, [])
        self.assertEqual(summary["uploaded"], 0)
        self.assertEqual(summary["verified"], 3)

    def test_concurrent_catalog_advance_or_missing_predecessor_blocks_activation(self):
        rev1_site, rev1_meta, _ = self.stage_catalog("m-1", "magic/v1", 1, b'{"rev":1}')
        self.publish_catalog(rev1_site, rev1_meta)
        rev2a_site, rev2a_meta, _ = self.stage_catalog(
            "m-2a", "magic/v1", 2, b'{"rev":2,"a":1}',
            previous_revision=1, previous_pointer=rev1_site / "magic/v1/current.json",
        )
        rev2b_site, rev2b_meta, _ = self.stage_catalog(
            "m-2b", "magic/v1", 2, b'{"rev":2,"b":2}',
            previous_revision=1, previous_pointer=rev1_site / "magic/v1/current.json",
        )
        self.publish_catalog(rev2a_site, rev2a_meta)
        # Competing candidate built against rev 1 is refused before writing anything.
        self.bucket.puts.clear()
        with self.assertRaisesRegex(r2.PublishError, "changed before activation"):
            self.publish_catalog(rev2b_site, rev2b_meta)
        self.assertEqual(self.bucket.puts, [])
        self.assertEqual(self.bucket.objects["magic/v1/current.json"]["body"], b'{"rev":2,"a":1}')

        # Missing predecessor immutable release on R2 also blocks advancing to rev 3.
        rev3_site, rev3_meta, _ = self.stage_catalog(
            "m-3", "magic/v1", 3, b'{"rev":3}',
            previous_revision=2, previous_pointer=rev2a_site / "magic/v1/current.json",
        )
        del self.bucket.objects["magic/v1/releases/2/catalog-release.json"]
        with self.assertRaisesRegex(r2.PublishError, "Predecessor immutable release"):
            self.publish_catalog(rev3_site, rev3_meta)
        self.assertEqual(self.bucket.objects["magic/v1/current.json"]["body"], b'{"rev":2,"a":1}')

    def test_primary_catalog_rejects_foreign_namespaces_and_price_files(self):
        site, meta, meta_path = self.stage_catalog("pk-isolated", "v1", 1, b'{"rev":1}')
        # Stray file in another catalog namespace is rejected.
        foreign = site / "magic/v1/current.json"
        foreign.parent.mkdir(parents=True)
        foreign.write_bytes(b'{"rev":99}')
        with self.assertRaisesRegex(r2.PublishError, "staged files mismatch"):
            self.publish_catalog(site, meta)
        foreign.unlink()
        # Any market-prices file is refused at CLI level too.
        price = site / "market-prices/v1/last-updated.txt"
        price.parent.mkdir(parents=True)
        price.write_bytes(b"2026-11-27T00:00:00Z\n")
        with patch.object(r2.sys, "stderr", new_callable=StringIO) as stderr:
            code = r2.main(["--primary-catalog", "v1", "--catalog-metadata", str(meta_path),
                            "--site", str(site), "--public-base", feeds.R2_ORIGIN,
                            "--bucket", "fixture", "--account-id", "a" * 32])
        self.assertEqual(code, 1)
        self.assertIn("Only the primary price publisher", stderr.getvalue())

    def test_primary_catalog_cli_publishes_without_touching_firebase_or_prices(self):
        # Seed existing v2 prices in R2 bucket to confirm catalog publish leaves them untouched.
        price_helper = AtomicPriceV2Tests()
        price_helper.root = self.root
        price_helper.rules = self.rules
        price_helper.bucket = self.bucket
        price_site, price_pointer = price_helper.fixture("existing-prices")
        price_helper.publish(price_site)
        self.bucket.puts.clear()

        site, meta, meta_path = self.stage_catalog("pk-cli", "v1", 1, b'{"rev":1}')
        real_publish = r2.publish

        def publish_mock(*args, **options):
            return real_publish(*args, **options, log=lambda _: None,
                                fetch=lambda url: self.bucket.fetch(PUBLIC + url.removeprefix(feeds.R2_ORIGIN)))

        with patch.object(r2, "AwsCliStore", return_value=self.bucket), patch.object(r2, "publish", side_effect=publish_mock), \
                patch.object(feeds, "build_opener", side_effect=AssertionError("Unexpected Firebase or network call")):
            code = r2.main(["--primary-catalog", "v1", "--catalog-metadata", str(meta_path),
                            "--site", str(site), "--public-base", feeds.R2_ORIGIN,
                            "--bucket", "fixture", "--account-id", "a" * 32])
        self.assertEqual(code, 0)
        self.assertEqual(self.bucket.puts, ["v1/releases/1/catalog-release.json", "v1/current.json"])
        self.assertEqual(self.bucket.objects[v2.LATEST]["body"], feeds.packed(price_pointer))

    def test_write_catalog_metadata_cli_ignores_dotfiles_and_validates_scope_binding(self):
        site, _, _ = self.stage_catalog("magic-dot", "magic/v1", 1, b'{"rev":1}',
                                        extra_files=(("catalog-payload.json", b'{"rev":1}'), (".complete", b"complete\n")))
        out = self.root / "magic-dot" / "cli-meta.json"
        code = r2.main(["--site", str(site), "--write-catalog-metadata", str(out),
                        "--namespace", "magic/v1", "--revision", "1"])
        self.assertEqual(code, 0)
        doc = r2.validate_catalog_metadata(out.read_bytes(), expected_namespace="magic/v1")
        self.assertEqual(doc["immutableFiles"], [
            "magic/v1/releases/1/catalog-payload.json",
            "magic/v1/releases/1/catalog-release.json",
        ])


class ShardedAnchorArgumentTests(unittest.TestCase):
    def test_yugioh_anchors_to_its_v1_seed_and_magic_to_its_bundled_manifest(self):
        seed = Path("/seed.json")
        self.assertEqual(r2.sharded_anchor_arguments("yugioh", seed, None, False, 4), ["--bundle", str(seed)])
        # After a seed refresh the app also bundles a signed hosted manifest.
        self.assertEqual(r2.sharded_anchor_arguments("yugioh", seed, "b" * 64, False, 4),
                         ["--bundle", str(seed), "--bundled-anchor", "b" * 64])
        self.assertEqual(r2.sharded_anchor_arguments("magic", None, "a" * 64, False, 3),
                         ["--bundled-anchor", "a" * 64])
        self.assertEqual(r2.sharded_anchor_arguments("magic", None, None, True, 1), ["--genesis", "true"])
        # Lorcana anchors to its bundled seed digest, revision 1 included.
        self.assertEqual(r2.sharded_anchor_arguments("lorcana", None, "c" * 64, False, 1),
                         ["--bundled-anchor", "c" * 64])
        # Pokémon anchors to its bundled seed digest too.
        self.assertEqual(r2.sharded_anchor_arguments("pokemon", None, "d" * 64, False, 1),
                         ["--bundled-anchor", "d" * 64])

    def test_rejects_missing_mixed_or_late_genesis_anchors(self):
        for arguments in (("yugioh", None, None, False, 4), ("yugioh", Path("/s"), None, True, 4),
                          ("yugioh", None, "a" * 64, False, 4), ("yugioh", Path("/s"), "A" * 64, False, 4),
                          ("magic", None, None, False, 2), ("magic", None, "a" * 64, True, 1),
                          ("magic", Path("/s"), "a" * 64, False, 2), ("magic", None, None, True, 2),
                          ("magic", None, "A" * 64, False, 2), ("pokemon", None, None, False, 1),
                          ("pokemon", None, "a" * 64, True, 1), ("pokemon", Path("/s"), "a" * 64, False, 1),
                          ("v1", None, "a" * 64, False, 2),
                          ("lorcana", None, None, False, 1), ("lorcana", None, None, True, 1),
                          ("lorcana", None, "a" * 64, True, 1), ("lorcana", Path("/s"), "a" * 64, False, 1),
                          ("lorcana", None, "A" * 64, False, 1)):
            with self.subTest(arguments=arguments), self.assertRaises(r2.PublishError):
                r2.sharded_anchor_arguments(*arguments)


class ShardedContentValidationTests(unittest.TestCase):
    def stage(self, site, *, summary=None):
        import test_build_magic_catalog as builder_fixture
        from build_magic_catalog import build_magic_v2
        fixture = builder_fixture.MagicV2BuilderTests()
        fixture.setUp()
        source = site.parent / f"{site.name}-source"
        builder_fixture.capture(source, fixture.sets, fixture.cards)
        manifest, shards, _ = build_magic_v2(source, fixture.descriptors, fixture.families)
        manifest.update(status="approved", reviewID="fixture")
        if summary:
            manifest = {**manifest, "summary": {**manifest["summary"], **summary}}

        def envelope(payload):
            return canonical_bytes({"keyID": "magic-production-fixture",
                                    "payload": encode_url(canonical_bytes(payload)),
                                    "signature": encode_url(bytes(64))})

        signed_manifest = envelope(manifest)
        pointer = build_pointer_payload(manifest=manifest, manifest_envelope_bytes=signed_manifest,
                                        published_at="2026-12-03T00:00:00Z")
        for key, data in {**shards, pointer["manifestPath"]: signed_manifest,
                          "magic/v2/current.json": envelope(pointer)}.items():
            (site / key).parent.mkdir(parents=True, exist_ok=True)
            (site / key).write_bytes(data)

    def test_a_signed_magic_tree_must_also_hold_a_consistent_catalog(self):
        with tempfile.TemporaryDirectory() as folder:
            valid, invalid = Path(folder) / "valid", Path(folder) / "invalid"
            self.stage(valid)
            self.stage(invalid, summary={"printingCount": 1})
            r2.validate_sharded_catalog_content(valid, "magic/v2")
            r2.validate_sharded_catalog_content(invalid, "yugioh/v2")
            with self.assertRaisesRegex(r2.PublishError, "summary"):
                r2.validate_sharded_catalog_content(invalid, "magic/v2")

    def test_only_magic_v2_accepts_the_production_client_origin(self):
        with tempfile.TemporaryDirectory() as folder:
            site = Path(folder) / "site"
            self.stage(site)
            metadata = Path(folder) / "metadata.json"
            metadata.write_bytes(canonical_bytes(r2.build_catalog_metadata(site, "magic/v2", 1)))
            arguments = ["--public-base", "https://catalog.scan-stash.com", "--site", str(site),
                         "--catalog-metadata", str(metadata), "--recover-cache-only",
                         "--sharded-verifier", "fake-verifier", "--sharded-keys", "fake-keys.json",
                         "--sharded-genesis"]
            with patch.object(r2.subprocess, "run") as verifier, \
                    patch.object(r2, "verify_existing_origin", return_value={"uploaded": 0, "unchanged": 3, "verified": 3}) as readback, \
                    patch.object(r2, "purge_and_verify", return_value={
                        "status": "passed", "affectedUrls": [], "purged": [], "canonical": [],
                    }):
                verifier.return_value.returncode = 0
                self.assertEqual(r2.main([*arguments, "--primary-catalog", "magic/v2"]), 0)
                self.assertIn("--genesis", verifier.call_args.args[0])
                readback.assert_called_once()
                for namespace in ("magic/v1", "yugioh/v2", "one-piece/v1"):
                    self.assertEqual(r2.main([*arguments, "--primary-catalog", namespace]), 1)
                readback.assert_called_once()


if __name__ == "__main__":
    unittest.main()
