"""Focused offline tests for static and live Cloudflare/Firebase cache verification."""
import base64
import copy
import hashlib
from io import BytesIO
import json
from pathlib import Path
import sys
import tempfile
import unittest
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import market_price_feeds as feeds
import market_price_v2 as v2
import r2_catalog_publish as r2
import verify_hosting_cache as verify


def _signed_envelope(revision, extra=None):
    payload = {"revision": revision}
    if extra:
        payload.update(extra)
    encoded = base64.urlsafe_b64encode(feeds.packed(payload)).decode().rstrip("=")
    return feeds.packed({"keyID": "fixture", "payload": encoded, "signature": "sig"})


class StaticHostingCacheVerificationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_repository_firebase_and_cloudflare_specs_pass_static_checks(self):
        summary = verify.verify_static(ROOT / "firebase.json", ROOT / "Config/Cloudflare/catalog-cache-rules.json")
        self.assertEqual(summary["firebase"], "valid")
        self.assertEqual(summary["cloudflareRules"], "valid")
        self.assertGreaterEqual(summary["verifiedPaths"], 20)

    def test_firebase_headers_must_match_the_r2_hosting_rules(self):
        # The R2 publisher reads publisher/r2-hosting-rules.json (D11). Firebase
        # Hosting stays the rollback host, so its copy must not drift.
        firebase = json.loads((ROOT / "firebase.json").read_text())
        firebase["hosting"][0]["headers"][0]["headers"][0]["value"] = "public,max-age=60"
        drifted = self.root / "firebase.json"
        drifted.write_text(json.dumps(firebase))
        with self.assertRaisesRegex(ValueError, "differs from publisher/r2-hosting-rules.json"):
            verify.verify_static(drifted, ROOT / "Config/Cloudflare/catalog-cache-rules.json")

    def test_publisher_rules_do_not_depend_on_firebase_json(self):
        rules = r2.HostingRules.load()
        self.assertEqual(rules.headers("market-prices/v2/latest.json"), ("application/json; charset=utf-8", "no-cache"))
        self.assertEqual(r2.DEFAULT_HOSTING_RULES, ROOT / "publisher/r2-hosting-rules.json")
        # A firebase.json hosting target still loads, for rollback tooling.
        self.assertEqual(r2.HostingRules.load(ROOT / "firebase.json").rules.__len__(), len(rules.rules))

    def test_rejects_zero_second_error_ttl_reordered_bypass_or_premature_production_activation(self):
        spec = json.loads((ROOT / "Config/Cloudflare/catalog-cache-rules.json").read_text())

        # 1. Zero-second status_code_ttl (revalidation) instead of -1 (no-store) is rejected.
        bad_ttl = copy.deepcopy(spec)
        bad_ttl["staging"]["rules"][0]["action_parameters"]["edge_ttl"]["status_code_ttl"][0]["value"] = 0
        p1 = self.root / "bad-ttl.json"
        p1.write_text(json.dumps(bad_ttl))
        with self.assertRaisesRegex(ValueError, "must use -1"):
            verify.verify_static(ROOT / "firebase.json", p1)

        # 2. Putting verification nonce bypass BEFORE immutable rule violates precedence.
        reordered = copy.deepcopy(spec)
        reordered["staging"]["rules"].insert(0, reordered["staging"]["rules"].pop())
        p2 = self.root / "reordered.json"
        p2.write_text(json.dumps(reordered))
        with self.assertRaisesRegex(ValueError, "unexpected rule IDs or order"):
            verify.verify_static(ROOT / "firebase.json", p2)

        # 3. Production rules are live since the 2026-12-06 cutover; marking them inactive is rejected.
        prod_off = copy.deepcopy(spec)
        prod_off["production"]["activated"] = False
        p3 = self.root / "prod-off.json"
        p3.write_text(json.dumps(prod_off))
        with self.assertRaisesRegex(ValueError, "be active"):
            verify.verify_static(ROOT / "firebase.json", p3)

        # 4. Any Firebase service besides Hosting is rejected.
        fb = json.loads((ROOT / "firebase.json").read_text())
        fb["functions"] = [{"source": "pricing-proxy"}]
        p4 = self.root / "bad-fb.json"
        p4.write_text(json.dumps(fb))
        with self.assertRaisesRegex(ValueError, "Hosting only"):
            verify.verify_static(p4, ROOT / "Config/Cloudflare/catalog-cache-rules.json")

    def test_cloudflare_contains_requires_infix_operator_and_rejects_function_syntax(self):
        self.assertTrue(
            verify.eval_expression(
                'http.request.uri.query contains "&r2v="',
                host="catalog-staging.scan-stash.com",
                path="/v1/current.json",
                query="foo=1&r2v=abc",
            )
        )
        self.assertFalse(
            verify.eval_expression(
                'http.request.uri.query contains "&r2v="',
                host="catalog-staging.scan-stash.com",
                path="/v1/current.json",
                query="r2v=abc",
            )
        )
        with self.assertRaisesRegex(ValueError, "infix operator"):
            verify.eval_expression(
                'contains(http.request.uri.query, "&r2v=")',
                host="catalog-staging.scan-stash.com",
                path="/v1/current.json",
                query="foo=1&r2v=abc",
            )

        spec = json.loads((ROOT / "Config/Cloudflare/catalog-cache-rules.json").read_text())

        bad_staging = copy.deepcopy(spec)
        bad_staging["staging"]["rules"][3]["expression"] = bad_staging["staging"]["rules"][3]["expression"].replace(
            'http.request.uri.query contains "&r2v="',
            'contains(http.request.uri.query, "&r2v=")',
        )
        p_staging = self.root / "bad-staging-contains.json"
        p_staging.write_text(json.dumps(bad_staging))
        with self.assertRaisesRegex(ValueError, "infix operator"):
            verify.verify_static(ROOT / "firebase.json", p_staging)

        bad_prod = copy.deepcopy(spec)
        bad_prod["production"]["rules"][3]["expression"] = (
            bad_prod["production"]["rules"][3]["expression"].replace(
                'http.request.uri.query contains "&v2r="',
                'contains(http.request.uri.query, "&v2r=")',
            )
        )
        p_prod = self.root / "bad-prod-contains.json"
        p_prod.write_text(json.dumps(bad_prod))
        with self.assertRaisesRegex(ValueError, "infix operator|differ only by hostname"):
            verify.verify_static(ROOT / "firebase.json", p_prod)

    def test_every_v2_namespace_caches_content_and_bypasses_pointers_scopes_and_nonces(self):
        spec = json.loads((ROOT / "Config/Cloudflare/catalog-cache-rules.json").read_text())
        for section in ("staging", "production"):
            rules = spec[section]["rules"]
            host = spec[section]["hostname"]
            for namespace in sorted(r2.SHARDED_NAMESPACES):
                for kind in ("manifests", "shards"):
                    path = f"/{namespace}/{kind}/{'f' * 64}.json"
                    matched, eff = verify.evaluate_ruleset(rules, host=host, path=path)
                    self.assertEqual(matched, ["immutable-catalog-and-price-builds"], path)
                    self.assertEqual(eff["edge_ttl"]["status_code_ttl"][0]["value"], -1, path)
                    for param in ("r2v", "v2r", "publication_check"):
                        _, eff = verify.evaluate_ruleset(rules, host=host, path=path, query=f"{param}=1")
                        self.assertIs(eff["cache"], False, f"{path}?{param}")
                matched, eff = verify.evaluate_ruleset(rules, host=host, path=f"/{namespace}/current.json")
                self.assertEqual(matched, ["mutable-pointers-scopes-and-markers"], namespace)
            matched, _ = verify.evaluate_ruleset(rules, host=host, path="/one-piece/v2/market-price-scope.json")
            self.assertEqual(matched, ["mutable-pointers-scopes-and-markers"])
            # Unmanaged siblings under a v2 namespace match nothing, so they keep Cloudflare's defaults.
            matched, eff = verify.evaluate_ruleset(rules, host=host, path="/pokemon/v2/other.json")
            self.assertEqual((matched, eff), ([], None))

        def rejected(mutate, message):
            bad = copy.deepcopy(spec)
            for section in ("staging", "production"):
                rules = bad[section]["rules"]
                mutate(rules)
            path = self.root / "bad.json"
            path.write_text(json.dumps(bad))
            with self.assertRaisesRegex(ValueError, message):
                verify.verify_static(ROOT / "firebase.json", path)

        def drop(index, text):
            def mutate(rules):
                self.assertIn(text, rules[index]["expression"])
                rules[index]["expression"] = rules[index]["expression"].replace(text, "")
            return mutate

        rejected(drop(0, ' or starts_with(http.request.uri.path, "/pokemon/v2/shards/")'),
                 "immutable path /pokemon/v2/shards/")
        rejected(drop(2, ' "/one-piece/v2/market-price-scope.json"'),
                 "mutable path /one-piece/v2/market-price-scope.json")
        rejected(drop(2, ' "/lorcana/v2/current.json"'), "mutable path /lorcana/v2/current.json")
        rejected(drop(3, ' or starts_with(http.request.uri.path, "/lorcana/v2/")'), "nonce query /lorcana/v2/")

        # Staging and production must not drift apart, even where each still covers the required paths.
        drift = copy.deepcopy(spec)
        drift["production"]["rules"][0]["expression"] = drift["production"]["rules"][0]["expression"].replace(
            ' or starts_with(http.request.uri.path, "/pokemon/v2/shards/")',
            ' or starts_with(http.request.uri.path, "/pokemon/v2/shards/")'
            ' or starts_with(http.request.uri.path, "/pokemon/v3/shards/")')
        path = self.root / "drift.json"
        path.write_text(json.dumps(drift))
        with self.assertRaisesRegex(ValueError, "differ only by hostname"):
            verify.verify_static(ROOT / "firebase.json", path)


class LiveHostingCacheVerificationTests(unittest.TestCase):
    def setUp(self):
        self.rules = r2.HostingRules.load(ROOT / "firebase.json")
        self.origin = feeds.R2_ORIGIN
        self.objects = {}
        self.counts = {}
        self._seed_fixture_site()

    def _put(self, key, body):
        ctype, ccontrol = self.rules.headers(key)
        self.objects[key] = {
            "body": body,
            "content_type": ctype,
            "cache_control": ccontrol,
            "etag": f'"{hashlib.sha256(body).hexdigest()[:16]}"',
        }

    def _seed_fixture_site(self):
        pk = _signed_envelope(26)
        op = _signed_envelope(7)
        self._put("v1/current.json", pk)
        self._put("v1/releases/26/catalog-release.json", pk)
        self._put("one-piece/v1/current.json", op)
        self._put("one-piece/v1/releases/7/catalog-release.json", op)
        for game, (_, ns) in feeds.CATALOG_NAMESPACES.items():
            scope = feeds.packed({
                "schemaVersion": 1, "game": game, "revision": 7 if game == "one-piece" else None,
                "catalogSHA256": "a" * 64, "pointerSHA256": hashlib.sha256(op).hexdigest() if game == "one-piece" else None,
                "groups": [[1, [[123, ["Normal" if game == "one-piece" else "Unlimited"]]]]],
            })
            self._put(f"{ns}/{feeds.SCOPE_FILE}", scope)

        marker = "2026-11-27T12:00:00+00:00"
        v1_files = {
            "last-updated.txt": (marker + "\n").encode(),
            "tcgplayer/3/1/products": feeds.packed({"success": True, "errors": [], "totalItems": 1,
                "results": [{"productId": 123, "categoryId": 3, "groupId": 1, "name": "Card", "extendedData": []}],
                "sourceBuild": marker, "sourceFetchedAt": marker}),
            "tcgplayer/3/1/prices": feeds.packed({"success": True, "errors": [], "totalItems": 1,
                "results": [{"productId": 123, "subTypeName": "Normal", "marketPrice": 5.0}],
                "sourceBuild": marker, "sourceFetchedAt": marker}),
        }
        v1_index = feeds.packed({"schemaVersion": 1, "sourceBuild": marker,
                                 "files": [v2.entry(p, raw) for p, raw in sorted(v1_files.items())]})
        self._put("market-prices/v1/index.json", v1_index)
        for p, raw in v1_files.items():
            self._put(f"market-prices/v1/{p}", raw)

        v2_files = {
            **v1_files,
            "index.json": v1_index,
            "scopes/one-piece.json": self.objects["one-piece/v1/market-price-scope.json"]["body"],
            "scopes/yugioh.json": self.objects["yugioh/v1/market-price-scope.json"]["body"],
        }
        pointer = v2.pointer_for(marker, [v2.entry(p, raw) for p, raw in v2_files.items()])
        raw_pointer = feeds.packed(pointer)
        build = pointer["build"]
        self._put(v2.LATEST, raw_pointer)
        self._put(f"{v2.V2}/verified-builds/{build}.json", raw_pointer)
        for p, raw in v2_files.items():
            self._put(f"{v2.V2}/builds/{build}/{p}", raw)

    def _fetch(self, url, *, extra_headers=None, force_cf=None):
        key = urlsplit(url).path.lstrip("/")
        self.counts[key] = self.counts.get(key, 0) + 1
        obj = self.objects.get(key)
        if obj is None:
            cf_status = (force_cf or {}).get(key, "DYNAMIC")
            return 404, {"cf-cache-status": cf_status, "cf-ray": "test-DEN"}, b""
        if extra_headers and extra_headers.get("If-None-Match") == obj["etag"]:
            return 304, {"cache-control": obj["cache_control"], "etag": obj["etag"],
                         "cf-cache-status": "BYPASS", "cf-ray": "test-DEN"}, b""
        if obj["cache_control"] == "no-cache" or key.startswith("market-prices/v1/"):
            cf_status = (force_cf or {}).get(key, "BYPASS")
        else:
            cf_status = (force_cf or {}).get(key, "MISS" if self.counts[key] == 1 else "HIT")
        headers = {
            "content-type": obj["content_type"],
            "cache-control": obj["cache_control"],
            "etag": obj["etag"],
            "cf-cache-status": cf_status,
            "cf-ray": "test-DEN",
        }
        if cf_status == "HIT":
            headers["age"] = "12"
        return 200, headers, obj["body"]

    def test_live_verification_succeeds_with_dynamic_discovery_and_missing_object_probe(self):
        uploaded_keys = []
        deleted_keys = []

        def put_obj(key, body, ctype, ccontrol, sha):
            uploaded_keys.append(key)
            self.objects[key] = {"body": body, "content_type": ctype, "cache_control": ccontrol, "etag": '"probe"'}

        def del_obj(key):
            deleted_keys.append(key)
            self.objects.pop(key, None)

        report = verify.verify_live(
            self.origin, fetch=self._fetch, probe_missing=True,
            put_object=put_obj, delete_object=del_obj, sleep=lambda _: None,
        )
        self.assertGreaterEqual(len(report["immutable"]), 5)
        self.assertGreaterEqual(len(report["mutable"]), 6)
        self.assertEqual(len(report["legacyV1"]), 2)
        self.assertTrue(report["negativeCacheProbe"]["cleanedUp"])
        self.assertEqual(uploaded_keys, deleted_keys)
        self.assertTrue(uploaded_keys[0].startswith(verify.PROBE_PREFIX))
        # Verify conditional 304 revalidation was exercised on mutable pointers.
        self.assertTrue(any(row["conditionalRevalidation"]["status"] == 304 for row in report["mutable"]))

    def test_live_verification_rejects_cached_mutable_pointer_legacy_v1_and_negative_cached_404(self):
        with self.assertRaisesRegex(ValueError, "not bypassed"):
            verify.verify_live(
                self.origin,
                fetch=lambda url, extra_headers=None: self._fetch(
                    url, extra_headers=extra_headers, force_cf={"v1/current.json": "HIT"}),
                sleep=lambda _: None,
            )

        with self.assertRaisesRegex(ValueError, "Legacy v1 resource was not bypassed"):
            verify.verify_live(
                self.origin,
                fetch=lambda url, extra_headers=None: self._fetch(
                    url, extra_headers=extra_headers, force_cf={"market-prices/v1/tcgplayer/3/1/prices": "HIT"}),
                sleep=lambda _: None,
            )

        # Negative caching before upload is detected and no upload occurs.
        with self.assertRaisesRegex(ValueError, "Negative caching detected"):
            verify.run_negative_cache_probe(
                self.origin,
                lambda *args: self.fail("Should not upload if 404 is already HIT"),
                lambda *args: None,
                fetch=lambda url: (404, {"cf-cache-status": "HIT", "cf-ray": "test-DEN"}, b""),
                sleep=lambda _: None,
            )

        # Negative cache masking newly uploaded object still cleans up the diagnostic key.
        cleaned = []
        calls = {"n": 0}

        def masked_fetch(url):
            calls["n"] += 1
            if calls["n"] <= 2:
                return 404, {"cf-cache-status": "DYNAMIC"}, b""
            return 404, {"cf-cache-status": "HIT"}, b""

        with self.assertRaisesRegex(ValueError, "Negative cache masked"):
            verify.run_negative_cache_probe(
                self.origin,
                lambda *args: None,
                cleaned.append,
                fetch=masked_fetch,
                retries=1,
                sleep=lambda _: None,
            )
        self.assertEqual(len(cleaned), 1)

        # Missing-object probe is refused on production hostname.
        with self.assertRaisesRegex(ValueError, "staging origin"):
            verify.run_negative_cache_probe("https://catalog.scan-stash.com", lambda *a: None, lambda *a: None)

    def test_read_only_cloudflare_rules_inspection_detects_drift_and_never_leaks_token(self):
        spec = json.loads((ROOT / "Config/Cloudflare/catalog-cache-rules.json").read_text())["staging"]["rules"]
        zone = "0123456789abcdef0123456789abcdef"
        read_token = "cf-readonly-canary-token"

        class Opener:
            def __init__(self, rules_payload):
                self.payload = rules_payload

            def open(self, req, timeout=30):
                self.assert_req = req
                resp = BytesIO(json.dumps({"success": True, "result": {"rules": self.payload}}).encode())
                resp.status = 200
                return resp

        result = verify.inspect_deployed_cloudflare_rules(zone, read_token, opener=Opener(spec))
        self.assertEqual(result["matchedRuleCount"], 4)

        # Production is inspected from the same zone; staging rules alone do not satisfy it.
        prod = json.loads((ROOT / "Config/Cloudflare/catalog-cache-rules.json").read_text())["production"]["rules"]
        both = copy.deepcopy(spec) + copy.deepcopy(prod)
        prod_result = verify.inspect_deployed_cloudflare_rules(zone, read_token, opener=Opener(both),
                                                               section="production")
        self.assertEqual((prod_result["hostname"], prod_result["matchedRuleCount"]), ("catalog.scan-stash.com", 4))
        stale_prod = copy.deepcopy(spec) + copy.deepcopy(prod)
        stale_prod[4]["expression"] = stale_prod[4]["expression"].replace(
            ' or starts_with(http.request.uri.path, "/pokemon/v2/shards/")', "")
        with self.assertRaisesRegex(ValueError, "production rules for catalog.scan-stash.com"):
            verify.inspect_deployed_cloudflare_rules(zone, read_token, opener=Opener(stale_prod), section="production")

        # Dashboard-normalized whitespace in expressions and extra API default keys in action_parameters must pass.
        dashboard_normalized = copy.deepcopy(spec)
        dashboard_normalized[0]["expression"] = "  " + dashboard_normalized[0]["expression"].replace(" and ", "  and\n ")
        dashboard_normalized[0]["action_parameters"]["serve_stale"]["stale_if_error"] = True
        norm_result = verify.inspect_deployed_cloudflare_rules(zone, read_token, opener=Opener(dashboard_normalized))
        self.assertEqual(norm_result["matchedRuleCount"], 4)

        drifted = copy.deepcopy(spec)
        drifted[0]["action_parameters"]["edge_ttl"]["status_code_ttl"][0]["value"] = 0
        with self.assertRaises(ValueError) as ctx:
            verify.inspect_deployed_cloudflare_rules(zone, read_token, opener=Opener(drifted))
        self.assertNotIn(read_token, str(ctx.exception))

        # A catch-all zone rule without http.host placed after our staging rules is rejected.
        with_catchall = copy.deepcopy(spec) + [{
            "id": "zone-catchall", "description": "Catch-all override", "action": "set_cache_settings",
            "enabled": True, "expression": 'starts_with(http.request.uri.path, "/")',
            "action_parameters": {"cache": True},
        }]
        with self.assertRaisesRegex(ValueError, "Overlapping zone Cache Rule"):
            verify.inspect_deployed_cloudflare_rules(zone, read_token, opener=Opener(with_catchall))


class V2EdgeVerificationTests(unittest.TestCase):
    """Read-only v2 edge check: content hits, pointers/scopes/nonces bypass, missing objects never cached."""

    HOST = "https://catalog.scan-stash.com"

    def setUp(self):
        self.objects = {}
        self.cached = set()
        self.behaviour = {}
        for namespace in sorted(r2.SHARDED_NAMESPACES):
            shard = feeds.packed({"namespace": namespace})
            shard_sha = hashlib.sha256(shard).hexdigest()
            shard_path = f"{namespace}/shards/{shard_sha}.json"
            manifest = _signed_envelope(1, {"shards": [{"path": shard_path, "sha256": shard_sha}]})
            manifest_sha = hashlib.sha256(manifest).hexdigest()
            self.objects[f"{namespace}/current.json"] = (
                _signed_envelope(1, {"manifestSHA256": manifest_sha}), "no-cache")
            self.objects[f"{namespace}/manifests/{manifest_sha}.json"] = (manifest, "public,max-age=31536000,immutable")
            self.objects[shard_path] = (shard, "public,max-age=31536000,immutable")
        self.objects["one-piece/v2/market-price-scope.json"] = (b"{}", "no-cache")

    def fetch(self, url, extra_headers=None):
        parts = urlsplit(url)
        key = parts.path.lstrip("/")
        mode = self.behaviour.get(key)
        if key not in self.objects:
            return 404, {"cf-cache-status": mode or "BYPASS"}, b""
        body, cache_control = self.objects[key]
        if parts.query:
            status = mode if mode == "HIT" else "DYNAMIC"
        elif cache_control == "no-cache":
            status = mode or "DYNAMIC"
        else:
            status = mode or ("HIT" if key in self.cached else "MISS")
            self.cached.add(key)
        headers = {"cache-control": cache_control, "content-type": "application/json",
                   "cf-cache-status": status, "etag": '"e"'}
        if extra_headers and extra_headers.get("If-None-Match") == '"e"':
            return 304, headers, b""
        return 200, headers, body

    def run_check(self, **kwargs):
        return verify.verify_v2_edge((self.HOST,), fetch=self.fetch, nonce_fetch=self.fetch,
                                     sleep=lambda _: None, **kwargs)

    def test_all_five_namespaces_pass_when_the_edge_behaves(self):
        report = self.run_check()
        classes = [check["pathClass"] for check in report["hosts"][self.HOST]]
        self.assertEqual(classes.count("immutable"), 10)
        self.assertEqual(classes.count("nonce"), 15)
        self.assertEqual(classes.count("missing"), 10)
        self.assertEqual(classes.count("mutable"), 6)  # five pointers and the One Piece v2 scope
        self.assertEqual(report["skipped"], [])

    def test_uncached_content_is_a_failure(self):
        manifest = next(k for k in self.objects if k.startswith("pokemon/v2/manifests/"))
        self.behaviour[manifest] = "DYNAMIC"
        with self.assertRaisesRegex(ValueError, "did not demonstrate Cloudflare edge caching.*pokemon/v2/manifests"):
            self.run_check()

    def test_a_cached_pointer_or_scope_is_a_failure(self):
        for key in ("lorcana/v2/current.json", "one-piece/v2/market-price-scope.json"):
            self.behaviour = {key: "HIT"}
            with self.assertRaisesRegex(ValueError, f"not bypassed.*{key}|{key}.*not bypassed"):
                self.run_check()

    def test_a_cached_nonce_readback_is_a_failure(self):
        shard = next(k for k in self.objects if k.startswith("one-piece/v2/shards/"))
        self.behaviour[shard] = "HIT"
        with self.assertRaisesRegex(ValueError, "Nonce request .*one-piece/v2/shards/.* was not bypassed"):
            self.run_check()

    def test_a_negatively_cached_missing_object_is_a_failure(self):
        self.behaviour[f"magic/v2/shards/{'0' * 64}.json"] = "HIT"
        with self.assertRaisesRegex(ValueError, "negatively cached"):
            self.run_check()

    def test_an_unpublished_namespace_is_skipped_unless_required(self):
        for key in [k for k in self.objects if k.startswith("lorcana/v2/")]:
            del self.objects[key]
        report = self.run_check(required=())
        self.assertEqual(report["skipped"], [f"{self.HOST}/lorcana/v2"])
        with self.assertRaisesRegex(ValueError, "HTTP 404"):
            self.run_check()

    def test_only_the_two_catalog_hosts_are_checked(self):
        with self.assertRaisesRegex(ValueError, "limited to"):
            verify.verify_v2_edge(("https://scan-stash.com",), fetch=self.fetch)


if __name__ == "__main__":
    unittest.main()
