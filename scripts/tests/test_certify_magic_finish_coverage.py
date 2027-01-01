import csv
from datetime import date
import gzip
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import certify_magic_finish_coverage as cert
from one_piece_tcgcsv_capture import BUILD_MARKER_URL, TCGCSVSnapshot


ROOT = Path(__file__).resolve().parents[2]
CARD_A = "11111111-1111-4111-8111-111111111111"
CARD_B = "22222222-2222-4222-8222-222222222222"
CARD_C = "33333333-3333-4333-8333-333333333333"
SET_UUID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
NEO_RED = "4826991d-c3c3-45ff-9dfc-4246a84b40e0"


def _write_scryfall_fixture(directory: Path, sets: list[dict], cards: list[dict]) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    sets_bytes = json.dumps({"object": "list", "has_more": False, "data": sets}).encode()
    mig_bytes = json.dumps({"object": "list", "has_more": False, "data": []}).encode()
    bulk_bytes = gzip.compress(
        ("\n".join(json.dumps(c) for c in cards) + "\n").encode(), mtime=0
    )
    (directory / "sets.json").write_bytes(sets_bytes)
    (directory / "migrations.json").write_bytes(mig_bytes)
    (directory / "default-cards.jsonl.gz").write_bytes(bulk_bytes)
    receipt = {
        "updated_at": "2026-12-19T00:00:00+00:00",
        "sha256": {
            "sets.json": hashlib.sha256(sets_bytes).hexdigest(),
            "migrations.json": hashlib.sha256(mig_bytes).hexdigest(),
            "default-cards.jsonl.gz": hashlib.sha256(bulk_bytes).hexdigest(),
        },
    }
    (directory / "receipt.json").write_text(json.dumps(receipt), encoding="utf-8")


def _write_tcgcsv_fixture(directory: Path, groups: list[dict], products: dict[int, list[dict]],
                          prices: dict[int, list[dict]]) -> None:
    marker = "2026-12-19T20:00:00+0000"
    base = "https://tcgcsv.com/tcgplayer/1"
    responses = {
        BUILD_MARKER_URL: marker.encode(),
        f"{base}/groups": json.dumps({
            "success": True, "errors": [], "totalItems": len(groups), "results": groups,
        }).encode(),
    }
    for group in groups:
        gid = group["groupId"]
        plist = products.get(gid, [])
        prlist = prices.get(gid, [])
        responses[f"{base}/{gid}/products"] = json.dumps({
            "success": True, "errors": [], "totalItems": len(plist), "results": plist,
        }).encode()
        responses[f"{base}/{gid}/prices"] = json.dumps({
            "success": True, "errors": [], "results": prlist,
        }).encode()

    with mock.patch("one_piece_tcgcsv_capture.fetch_response", side_effect=lambda url, ua, d: responses[url]):
        snap = TCGCSVSnapshot(directory, "FixtureAgent/1.0", 0.12, category_id=1)
        snap.fetch_json(f"{base}/groups")
        for group in groups:
            gid = group["groupId"]
            snap.fetch_json(f"{base}/{gid}/products")
            snap.fetch_json(f"{base}/{gid}/prices")
        snap.finish()


def _card(card_id, set_code="tst", name="Test Card", number="1", finishes=("nonfoil", "foil"), **extra):
    base = {
        "object": "card",
        "id": card_id,
        "set": set_code,
        "name": name,
        "collector_number": number,
        "digital": False,
        "lang": "en",
        "games": ["paper"],
        "finishes": list(finishes),
    }
    base.update(extra)
    return base


class CertifyMagicFinishCoverageTests(unittest.TestCase):
    def test_approved_foil_binding_preserves_the_obsolete_runtime_hold(self):
        protected = cert.load_protected_tables(ROOT)
        card_id = "1956cebe-bb71-45cc-b4ff-72ee3bb95c81"
        binding = protected["approvedBindings"][card_id]
        pid = binding["productID"]
        self.assertEqual(protected["vendorHolds"][card_id], {286677})
        self.assertEqual(len(protected["approvedBindings"]), 7)
        self.assertNotIn(739907, {entry["productID"] for entry in protected["approvedBindings"].values()})
        printing = _card(card_id, "40k", binding["name"], "173", ("foil",),
                         illustration_id=binding["illustrationID"],
                         tcgplayer_id=285791, tcgplayer_etched_id=286677)
        product = {"productId": pid, "groupId": binding["groupID"], "name": binding["vendorTitle"],
                   "extendedData": [{"name": "Number", "value": "173"}]}
        market = cert.MagicTCGCSVMarket.__new__(cert.MagicTCGCSVMarket)
        market.products = {pid: product}
        market.price_lanes = {pid: {"Foil"}}
        market.priced_lanes = {pid: {"Foil"}}
        market.groups = {}
        market.products_by_group = {}
        args = (printing, {"name": "Warhammer 40,000 Commander"}, market, protected, {}, None,
                {"browseEnabled": True, "scanEnabled": False})
        proposal, rows = cert.evaluate_printing(*args)
        self.assertEqual(proposal["ordinaryProductID"], 285791)
        self.assertIsNone(proposal["etchedProductID"])
        self.assertNotIn("vendorHold", {entry["reason"] for entry in rows})
        cert.require_protected_swift_tables(protected, "40k", {card_id: proposal}, market.products)

        product["extendedData"][0]["value"] = "179"
        proposal, rows = cert.evaluate_printing(*args)
        self.assertEqual(proposal["etchedProductID"], 286677)
        self.assertIn("vendorHold", {entry["reason"] for entry in rows})
        with self.assertRaisesRegex(ValueError, "MagicVendorHolds"):
            cert.require_protected_swift_tables(protected, "40k", {card_id: proposal}, market.products)

    def test_load_protected_tables_reads_neo_neon_ink_and_vendor_holds(self):
        protected = cert.load_protected_tables(ROOT)
        self.assertEqual(len(protected["modelledTreatments"]), 31)
        self.assertEqual(protected["treatmentEntries"][NEO_RED]["qualifiers"], {"neonink": "red"})
        self.assertEqual(len(protected["derivedProducts"]), 2783)
        self.assertEqual(len(protected["vendorHolds"]), 4)
        self.assertEqual(len(protected["suppressedTreatments"]), 11)

    def test_require_protected_swift_tables_blocks_conflicts(self):
        protected = {
            "modelledSet": frozenset({"surgefoil", "neonink", "serialized"}),
            "treatmentBySet": {
                "neo": {
                    NEO_RED: {
                        "id": NEO_RED,
                        "setCode": "neo",
                        "collectorNumber": "429",
                        "treatments": ["neonink"],
                        "qualifiers": {"neonink": "red"},
                    }
                }
            },
            "derivedBySet": {
                "abro": {
                    CARD_B: {
                        "printing": CARD_B,
                        "set": "abro",
                        "productID": 999,
                        "groupID": 10,
                        "title": "Art Card",
                        "rule": "artSeries",
                    }
                }
            },
            "vendorHolds": {CARD_C: {555}},
        }
        with self.assertRaisesRegex(ValueError, "MagicVendorHolds"):
            cert.require_protected_swift_tables(protected, "tst", {CARD_C: {"finishes": ["nonfoil"]}}, {})

        with self.assertRaisesRegex(ValueError, "requires \\['foil'\\]"):
            cert.require_protected_swift_tables(
                protected, "neo", {NEO_RED: {"finishes": ["nonfoil"], "qualifiers": {"neonink": "red"}}}, {}
            )

        with self.assertRaisesRegex(ValueError, "qualifier neonink='red'"):
            cert.require_protected_swift_tables(
                protected, "neo", {NEO_RED: {"finishes": ["foil"], "qualifiers": {"neonink": "blue"}}}, {}
            )

        # Matching qualifier and finish passes
        cert.require_protected_swift_tables(
            protected, "neo", {NEO_RED: {"finishes": ["foil"], "qualifiers": {"neonink": "red"}}}, {}
        )

        # Derived product mismatch fails
        with self.assertRaisesRegex(ValueError, "contradicting MagicDerivedProducts"):
            cert.require_protected_swift_tables(
                protected,
                "abro",
                {CARD_B: {"finishes": ["nonfoil"], "ordinaryProductID": 888}},
                {999: {"productId": 999, "groupId": 10, "name": "Art Card"}},
            )

    def test_assess_all_and_certify_and_replay_roundtrip(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            sets = [
                {"object": "set", "id": SET_UUID, "code": "tst", "name": "Test Set",
                 "set_type": "expansion", "digital": False, "released_at": "2024-01-01", "tcgplayer_id": 10},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", "code": "bad",
                 "name": "Bad Set", "set_type": "promo", "digital": False, "released_at": "2010-01-01",
                 "tcgplayer_id": 20},
            ]
            cards = [
                _card(CARD_A, "tst", "Clean Card", "1", ("nonfoil", "foil"), tcgplayer_id=101),
                _card(CARD_B, "bad", "Missing Foil", "2", ("nonfoil", "foil"), tcgplayer_id=201),
                _card(CARD_C, "bad", "Etched Missing", "3", ("etched",), tcgplayer_id=202,
                      promo_types=["surgefoil"]),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 10, "categoryId": 1, "name": "Test Set"},
                {"groupId": 20, "categoryId": 1, "name": "Bad Set"},
            ]
            products = {
                10: [{"productId": 101, "groupId": 10, "name": "Clean Card",
                      "extendedData": [{"name": "Number", "value": "1"}]}],
                20: [
                    {"productId": 201, "groupId": 20, "name": "Missing Foil",
                     "extendedData": [{"name": "Number", "value": "2"}]},
                    {"productId": 202, "groupId": 20, "name": "Etched Missing",
                     "extendedData": [{"name": "Number", "value": "3"}]},
                ],
            }
            prices = {
                10: [
                    {"productId": 101, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 101, "subTypeName": "Foil", "marketPrice": 2.0},
                ],
                20: [
                    {"productId": 201, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 201, "subTypeName": "Etched", "marketPrice": 3.0},
                    {"productId": 202, "subTypeName": "Foil", "marketPrice": 5.0},
                ],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)

            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["tst"])
            self.assertEqual(result["statuses"]["bad"], "pending")
            reasons = {(r["identity"], r["reason"]) for r in result["rows"]}
            self.assertIn((CARD_B, "finishNotListed"), reasons)
            self.assertIn((CARD_C, "noEtchedMarketplaceID"), reasons)
            self.assertIn((CARD_C, "treatmentFinishConflict"), reasons)
            self.assertEqual(result["setsByTier"]["scanEnabled"], 1)
            self.assertEqual(result["setsByTier"]["browseEnabled"], 1)

            # Certify + replay roundtrip
            ledger_path = base / "ledger.json.gz"
            cert_path = base / "certs.json"
            caps_dir = base / "caps"
            with mock.patch.object(cert, "load_protected_tables", return_value=protected), \
                    mock.patch.object(cert, "assess_all", return_value=result):
                out = cert.certify_all(
                    sf, tc, ledger_path, "2026-12-19",
                    root=base, certificates_path=cert_path, captures_dir=caps_dir,
                )
                self.assertEqual(out["newlyCertified"], ["tst"])
                replayed = cert.replay_reports(caps_dir, root=base)
            self.assertEqual(replayed["sets"]["tst"]["cardCount"], 1)
            self.assertEqual(replayed["sets"]["tst"]["verdict"], "agree")

    def test_double_sided_token_pair_skips_single_face_hold_when_capture_matches(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            derived_doc = {
                "entries": [
                    {
                        "printing": CARD_A,
                        "pairedPrinting": CARD_B,
                        "set": "tdst",
                        "finish": "nonfoil",
                        "rule": "doubleSidedToken",
                        "productID": 777,
                        "groupID": 30,
                        "title": "Token A // Token B Double-sided Token",
                        "vendorNumbers": ["1 // 2"],
                    },
                    {
                        "printing": CARD_B,
                        "pairedPrinting": CARD_A,
                        "set": "tdst",
                        "finish": "nonfoil",
                        "rule": "doubleSidedToken",
                        "productID": 777,
                        "groupID": 30,
                        "title": "Token A // Token B Double-sided Token",
                        "vendorNumbers": ["1 // 2"],
                    },
                ]
            }
            derived_path = base / "derived.json"
            derived_path.write_text(json.dumps(derived_doc), encoding="utf-8")

            sets = [
                {"object": "set", "id": SET_UUID, "code": "tdst", "name": "Test Tokens",
                 "set_type": "token", "digital": False, "released_at": "2024-01-01", "tcgplayer_id": 30},
            ]
            cards = [
                _card(CARD_A, "tdst", "Token A", "1", ("nonfoil",)),
                _card(CARD_B, "tdst", "Token B", "2", ("nonfoil",)),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [{"groupId": 30, "categoryId": 1, "name": "Test Tokens"}]
            products = {
                30: [{"productId": 777, "groupId": 30, "name": "Token A // Token B Double-sided Token",
                      "extendedData": [{"name": "Number", "value": "1 // 2"}]}],
            }
            prices = {
                30: [{"productId": 777, "subTypeName": "Normal", "marketPrice": 0.5}],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)

            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                derived_path=derived_path,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["tdst"])
            self.assertEqual(result["rows"], [])

            # Drifted title/vendorNumbers must trigger vendorHold
            drifted_doc = json.loads(json.dumps(derived_doc))
            for entry in drifted_doc["entries"]:
                entry["vendorNumbers"] = ["9 // 9"]
            derived_path.write_text(json.dumps(drifted_doc), encoding="utf-8")
            drifted_protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                derived_path=derived_path,
                vendor_holds_path=empty_holds,
            )
            drifted = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=drifted_protected,
            )
            self.assertEqual(drifted["source"]["certifiableSets"], [])
            reasons = {(r["identity"], r["reason"]) for r in drifted["rows"]}
            self.assertEqual(reasons, {(CARD_A, "vendorHold"), (CARD_B, "vendorHold")})

    def test_reviewed_treatment_overrides_suppress_only_cited_entries(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")
            overrides_path = base / "overrides.json"
            overrides_path.write_text(json.dumps({
                "schemaVersion": 1,
                "decision": "Test suppression",
                "sources": ["batch.json"],
                "suppressions": [{
                    "printing": CARD_A,
                    "set": "plst",
                    "collectorNumber": "M3C-286",
                    "name": "Suppressed Card",
                    "treatment": "ripplefoil",
                    "reason": "Confirmed nonfoil only",
                    "sources": ["source"],
                }],
            }), encoding="utf-8")

            sets = [
                {"object": "set", "id": SET_UUID, "code": "plst", "name": "The List",
                 "set_type": "masters", "digital": False, "released_at": "2024-01-01", "tcgplayer_id": 40},
            ]
            cards = [
                _card(CARD_A, "plst", "Suppressed Card", "M3C-286", ("nonfoil",),
                      promo_types=["ripplefoil"], tcgplayer_id=401),
                _card(CARD_B, "plst", "Uncited Card", "M3C-999", ("nonfoil",),
                      promo_types=["ripplefoil"], tcgplayer_id=402),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [{"groupId": 40, "categoryId": 1, "name": "The List"}]
            products = {
                40: [
                    {"productId": 401, "groupId": 40, "name": "Suppressed Card",
                     "extendedData": [{"name": "Number", "value": "M3C-286"}]},
                    {"productId": 402, "groupId": 40, "name": "Uncited Card",
                     "extendedData": [{"name": "Number", "value": "M3C-999"}]},
                ],
            }
            prices = {
                40: [
                    {"productId": 401, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 402, "subTypeName": "Normal", "marketPrice": 1.0},
                ],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)

            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=overrides_path,
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            conflicts = [r["identity"] for r in result["rows"] if r["reason"] == "treatmentFinishConflict"]
            self.assertEqual(conflicts, [CARD_B])

    def test_shared_product_twin_clears_only_valid_nonfoil_foil_pairs(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            card_d = "44444444-4444-4444-8444-444444444444"
            card_e = "55555555-5555-4555-8555-555555555555"
            sets = [
                {"object": "set", "id": SET_UUID, "code": "8ed", "name": "Eighth Edition",
                 "set_type": "core", "digital": False, "released_at": "2003-07-28", "tcgplayer_id": 3},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", "code": "7ed",
                 "name": "Seventh Edition", "set_type": "core", "digital": False,
                 "released_at": "2001-04-11", "tcgplayer_id": 2},
            ]
            cards = [
                # Valid twin pair in 8ed
                _card(CARD_A, "8ed", "Unholy Strength", "168", ("nonfoil",),
                      oracle_id="aaaaaaaa-0000-4000-8000-000000000001", tcgplayer_id=3131),
                _card(CARD_B, "8ed", "Unholy Strength", "168★", ("foil",),
                      oracle_id="aaaaaaaa-0000-4000-8000-000000000001", tcgplayer_id=3131),
                # Singleton foil missing Foil lane in 7ed
                _card(CARD_C, "7ed", "Sulfurous Springs", "345★", ("foil",),
                      oracle_id="aaaaaaaa-0000-4000-8000-000000000002", tcgplayer_id=3105),
                # Two different cards sharing one product must NOT clear
                _card(card_d, "7ed", "Card One", "1", ("nonfoil",),
                      oracle_id="aaaaaaaa-0000-4000-8000-000000000003", tcgplayer_id=9999),
                _card(card_e, "7ed", "Card Two", "2", ("foil",),
                      oracle_id="aaaaaaaa-0000-4000-8000-000000000004", tcgplayer_id=9999),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 3, "categoryId": 1, "name": "Eighth Edition"},
                {"groupId": 2, "categoryId": 1, "name": "Seventh Edition"},
            ]
            products = {
                3: [{"productId": 3131, "groupId": 3, "name": "Unholy Strength",
                     "extendedData": [{"name": "Number", "value": "168"}]}],
                2: [
                    {"productId": 3105, "groupId": 2, "name": "Sulfurous Springs",
                     "extendedData": [{"name": "Number", "value": "345"}]},
                    {"productId": 9999, "groupId": 2, "name": "Card One",
                     "extendedData": [{"name": "Number", "value": "1"}]},
                ],
            }
            prices = {
                3: [
                    {"productId": 3131, "subTypeName": "Normal", "marketPrice": 0.5},
                    {"productId": 3131, "subTypeName": "Foil", "marketPrice": 5.0},
                ],
                2: [
                    {"productId": 3105, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 9999, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 9999, "subTypeName": "Foil", "marketPrice": 2.0},
                ],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["8ed"])
            self.assertTrue(result["cardsBySet"]["8ed"][CARD_A]["sharedProductTwin"])
            self.assertTrue(result["cardsBySet"]["8ed"][CARD_B]["sharedProductTwin"])
            reasons = {(r["identity"], r["reason"]) for r in result["rows"]}
            self.assertIn((CARD_C, "finishNotListed"), reasons)
            self.assertIn((CARD_C, "extraMarketLane"), reasons)
            self.assertIn((card_d, "extraMarketLane"), reasons)
            self.assertIn((card_e, "extraMarketLane"), reasons)

    def test_sibling_treatment_foil_matches_only_unambiguous_sibling(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            card_d = "44444444-4444-4444-8444-444444444444"
            sets = [
                {"object": "set", "id": SET_UUID, "code": "m3c", "name": "Modern Horizons 3 Commander",
                 "set_type": "commander", "digital": False, "released_at": "2024-06-14", "tcgplayer_id": 23445},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", "code": "bad",
                 "name": "Bad Treatment Set", "set_type": "commander", "digital": False,
                 "released_at": "2024-06-14", "tcgplayer_id": 24000},
            ]
            cards = [
                # Exact Ripple Foil sibling
                _card(CARD_A, "m3c", "Midnight Clock", "189", ("nonfoil", "foil"),
                      promo_types=["ripplefoil"], tcgplayer_id=552915),
                # Flavor-name Surge Foil sibling
                _card(CARD_B, "m3c", "Mutavault", "542", ("nonfoil", "foil"),
                      promo_types=["surgefoil"], tcgplayer_id=700001),
                # Ambiguous: two matching Surge Foil siblings
                _card(CARD_C, "bad", "Ambiguous Card", "10", ("nonfoil", "foil"),
                      promo_types=["surgefoil"], tcgplayer_id=800001),
                # Sibling lacks Foil lane / wrong number
                _card(card_d, "bad", "Wrong Sibling", "11", ("nonfoil", "foil"),
                      promo_types=["surgefoil"], tcgplayer_id=800010),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 23445, "categoryId": 1, "name": "Modern Horizons 3 Commander"},
                {"groupId": 24000, "categoryId": 1, "name": "Bad Treatment Set"},
            ]
            products = {
                23445: [
                    {"productId": 552915, "groupId": 23445, "name": "Midnight Clock",
                     "extendedData": [{"name": "Number", "value": "189"}]},
                    {"productId": 553034, "groupId": 23445, "name": "Midnight Clock (Ripple Foil)",
                     "extendedData": [{"name": "Number", "value": "189"}]},
                    {"productId": 700001, "groupId": 23445, "name": "Galactic Menagerie - Mutavault",
                     "extendedData": [{"name": "Number", "value": "542"}]},
                    {"productId": 700002, "groupId": 23445, "name": "Galactic Menagerie - Mutavault (Surge Foil)",
                     "extendedData": [{"name": "Number", "value": "542"}]},
                ],
                24000: [
                    {"productId": 800001, "groupId": 24000, "name": "Ambiguous Card",
                     "extendedData": [{"name": "Number", "value": "10"}]},
                    {"productId": 800002, "groupId": 24000, "name": "Ambiguous Card (Surge Foil)",
                     "extendedData": [{"name": "Number", "value": "10"}]},
                    {"productId": 800003, "groupId": 24000, "name": "Ambiguous Card (Surge Foil)",
                     "extendedData": [{"name": "Number", "value": "10"}]},
                    {"productId": 800010, "groupId": 24000, "name": "Wrong Sibling",
                     "extendedData": [{"name": "Number", "value": "11"}]},
                    {"productId": 800011, "groupId": 24000, "name": "Wrong Sibling (Surge Foil)",
                     "extendedData": [{"name": "Number", "value": "99"}]},
                    {"productId": 800012, "groupId": 24000, "name": "Wrong Sibling (Surge Foil)",
                     "extendedData": [{"name": "Number", "value": "11"}]},
                ],
            }
            prices = {
                23445: [
                    {"productId": 552915, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 553034, "subTypeName": "Foil", "marketPrice": 3.0},
                    {"productId": 700001, "subTypeName": "Normal", "marketPrice": 10.0},
                    {"productId": 700002, "subTypeName": "Foil", "marketPrice": 25.0},
                ],
                24000: [
                    {"productId": 800001, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 800002, "subTypeName": "Foil", "marketPrice": 2.0},
                    {"productId": 800003, "subTypeName": "Foil", "marketPrice": 3.0},
                    {"productId": 800010, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 800011, "subTypeName": "Foil", "marketPrice": 4.0},
                    {"productId": 800012, "subTypeName": "Normal", "marketPrice": 5.0},
                ],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["m3c"])
            self.assertEqual(result["cardsBySet"]["m3c"][CARD_A]["foilSiblingProductID"], 553034)
            self.assertEqual(result["cardsBySet"]["m3c"][CARD_B]["foilSiblingProductID"], 700002)
            reasons = {(r["identity"], r["reason"]) for r in result["rows"]}
            self.assertEqual(reasons, {(CARD_C, "finishNotListed"), (card_d, "finishNotListed")})

    def test_sibling_rainbow_foil_closes_exact_and_rejects_bad_matches(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            card_d = "44444444-4444-4444-8444-444444444444"
            card_e = "55555555-5555-4555-8555-555555555555"
            card_f = "66666666-6666-4666-8666-666666666666"
            sets = [
                {"object": "set", "id": SET_UUID, "code": "sld", "name": "Secret Lair Drop",
                 "set_type": "box", "digital": False, "released_at": "2019-12-02", "tcgplayer_id": 2576},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", "code": "bad",
                 "name": "Bad Rainbow Set", "set_type": "box", "digital": False,
                 "released_at": "2019-12-02", "tcgplayer_id": 2577},
            ]
            cards = [
                # 1. Exact (Rainbow Foil) match with Foil lane (<Name> (<CN>))
                _card(CARD_A, "sld", "Soul-Scar Mage", "2039", ("nonfoil", "foil"), tcgplayer_id=629991),
                # 2. Exact (Rainbow Foil) match with empty lanes ([])
                _card(CARD_B, "sld", "Empty Foil Sibling", "2040", ("nonfoil", "foil"), tcgplayer_id=629993),
                # 3. Wrong collector number
                _card(CARD_C, "bad", "Wrong CN", "10", ("nonfoil", "foil"), tcgplayer_id=900001),
                # 4. Ambiguous two (Rainbow Foil) siblings
                _card(card_d, "bad", "Ambiguous Rainbow", "11", ("nonfoil", "foil"), tcgplayer_id=900010),
                # 5. Base product lacks Normal lane (empty lanes [])
                _card(card_e, "bad", "Unpriced Base", "12", ("nonfoil", "foil"), tcgplayer_id=900020),
                # 6. Sibling has Normal lane only (non-empty, lacking Foil)
                _card(card_f, "bad", "Normal Only Sibling", "13", ("nonfoil", "foil"), tcgplayer_id=900030),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 2576, "categoryId": 1, "name": "Secret Lair Drop Series"},
                {"groupId": 2577, "categoryId": 1, "name": "Bad Rainbow Set"},
            ]
            products = {
                2576: [
                    {"productId": 629991, "groupId": 2576, "name": "Soul-Scar Mage (2039)",
                     "extendedData": [{"name": "Number", "value": "2039"}]},
                    {"productId": 629992, "groupId": 2576, "name": "Soul-Scar Mage (2039) (Rainbow Foil)",
                     "extendedData": [{"name": "Number", "value": "2039"}]},
                    {"productId": 629993, "groupId": 2576, "name": "Empty Foil Sibling",
                     "extendedData": [{"name": "Number", "value": "2040"}]},
                    {"productId": 629994, "groupId": 2576, "name": "Empty Foil Sibling (Rainbow Foil)",
                     "extendedData": [{"name": "Number", "value": "2040"}]},
                ],
                2577: [
                    {"productId": 900001, "groupId": 2577, "name": "Wrong CN",
                     "extendedData": [{"name": "Number", "value": "10"}]},
                    {"productId": 900002, "groupId": 2577, "name": "Wrong CN (Rainbow Foil)",
                     "extendedData": [{"name": "Number", "value": "99"}]},
                    {"productId": 900010, "groupId": 2577, "name": "Ambiguous Rainbow",
                     "extendedData": [{"name": "Number", "value": "11"}]},
                    {"productId": 900011, "groupId": 2577, "name": "Ambiguous Rainbow (Rainbow Foil)",
                     "extendedData": [{"name": "Number", "value": "11"}]},
                    {"productId": 900012, "groupId": 2577, "name": "Ambiguous Rainbow (Rainbow Foil)",
                     "extendedData": [{"name": "Number", "value": "11"}]},
                    {"productId": 900020, "groupId": 2577, "name": "Unpriced Base",
                     "extendedData": [{"name": "Number", "value": "12"}]},
                    {"productId": 900021, "groupId": 2577, "name": "Unpriced Base (Rainbow Foil)",
                     "extendedData": [{"name": "Number", "value": "12"}]},
                    {"productId": 900030, "groupId": 2577, "name": "Normal Only Sibling",
                     "extendedData": [{"name": "Number", "value": "13"}]},
                    {"productId": 900031, "groupId": 2577, "name": "Normal Only Sibling (Rainbow Foil)",
                     "extendedData": [{"name": "Number", "value": "13"}]},
                ],
            }
            prices = {
                2576: [
                    {"productId": 629991, "subTypeName": "Normal", "marketPrice": 2.0},
                    {"productId": 629992, "subTypeName": "Foil", "marketPrice": 4.0},
                    {"productId": 629993, "subTypeName": "Normal", "marketPrice": 1.0},
                ],
                2577: [
                    {"productId": 900001, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 900002, "subTypeName": "Foil", "marketPrice": 2.0},
                    {"productId": 900010, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 900011, "subTypeName": "Foil", "marketPrice": 2.0},
                    {"productId": 900012, "subTypeName": "Foil", "marketPrice": 3.0},
                    {"productId": 900021, "subTypeName": "Foil", "marketPrice": 2.0},
                    {"productId": 900030, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 900031, "subTypeName": "Normal", "marketPrice": 2.0},
                ],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["sld"])
            self.assertEqual(result["cardsBySet"]["sld"][CARD_A]["foilSiblingProductID"], 629992)
            self.assertEqual(result["cardsBySet"]["sld"][CARD_A]["foilSiblingLanes"], ["Foil"])
            self.assertEqual(result["cardsBySet"]["sld"][CARD_B]["foilSiblingProductID"], 629994)
            self.assertEqual(result["cardsBySet"]["sld"][CARD_B]["foilSiblingLanes"], [])
            reasons = {(r["identity"], r["reason"]) for r in result["rows"]}
            self.assertEqual(reasons, {
                (CARD_C, "finishNotListed"),
                (card_d, "finishNotListed"),
                (card_e, "finishNotListed"),
                (card_f, "finishNotListed"),
            })

    def test_inferred_groups_handle_shared_multi_and_zero_match_sets(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            card_d = "44444444-4444-4444-8444-444444444444"
            card_e = "55555555-5555-4555-8555-555555555555"
            sets = [
                # Shared promo group (no tcgplayer_id, non-matching name)
                {"object": "set", "id": SET_UUID, "code": "f15", "name": "Friday Night Magic 2015",
                 "set_type": "promo", "digital": False, "released_at": "2015-01-01"},
                # Multi-group promo set (cards split across two groups)
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", "code": "pme",
                 "name": "Mixed Promos", "set_type": "promo", "digital": False, "released_at": "2020-01-01"},
                # Zero-match set (no captured product IDs)
                {"object": "set", "id": "cccccccc-cccc-4ccc-8ccc-cccccccccccc", "code": "afic",
                 "name": "Unmatched Scene Box", "set_type": "memorabilia", "digital": False,
                 "released_at": "2025-01-01"},
            ]
            cards = [
                _card(CARD_A, "f15", "Path to Exile", "7", ("foil",), tcgplayer_id=501),
                _card(CARD_B, "pme", "Promo One", "1", ("foil",), tcgplayer_id=502),
                _card(CARD_C, "pme", "Promo Two", "2", ("nonfoil",), tcgplayer_id=601),
                _card(card_d, "afic", "Unmatched Art", "1", ("nonfoil",)),
                # Held product must NOT confer group resolution
                _card(card_e, "afic", "Held Card", "2", ("nonfoil",), tcgplayer_id=701),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 100, "categoryId": 1, "name": "FNM Promos"},
                {"groupId": 200, "categoryId": 1, "name": "Prerelease Cards"},
            ]
            products = {
                100: [
                    {"productId": 501, "groupId": 100, "name": "Path to Exile",
                     "extendedData": [{"name": "Number", "value": "7"}]},
                    {"productId": 502, "groupId": 100, "name": "Promo One",
                     "extendedData": [{"name": "Number", "value": "1"}]},
                ],
                200: [
                    {"productId": 601, "groupId": 200, "name": "Promo Two",
                     "extendedData": [{"name": "Number", "value": "2"}]},
                    {"productId": 701, "groupId": 200, "name": "Held Card",
                     "extendedData": [{"name": "Number", "value": "99"}]},
                ],
            }
            prices = {
                100: [
                    {"productId": 501, "subTypeName": "Foil", "marketPrice": 5.0},
                    {"productId": 502, "subTypeName": "Foil", "marketPrice": 2.0},
                ],
                200: [
                    {"productId": 601, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 701, "subTypeName": "Normal", "marketPrice": 1.0},
                ],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["f15", "pme"])
            self.assertEqual(result["inferredGroupsBySet"]["f15"], [100])
            self.assertEqual(result["inferredGroupsBySet"]["pme"], [100, 200])
            self.assertNotIn("afic", result["inferredGroupsBySet"])
            report_pme = cert.build_set_report("pme", result, "2026-12-19")
            self.assertEqual(report_pme["resolvedGroupIDs"], [100, 200])
            reasons = {(r["identity"], r["reason"]) for r in result["rows"]}
            self.assertIn(("set:afic", "noMarketplaceGroup"), reasons)
            self.assertIn((card_d, "noMarketplaceID"), reasons)
            self.assertIn((card_e, "vendorHold"), reasons)

    def test_unpriced_serialized_certifies_only_bound_serialized_skus(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            card_d = "44444444-4444-4444-8444-444444444444"
            sets = [
                {"object": "set", "id": SET_UUID, "code": "ser", "name": "Serialized Clean",
                 "set_type": "expansion", "digital": False, "released_at": "2024-01-01", "tcgplayer_id": 50},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", "code": "opn",
                 "name": "Open Cases", "set_type": "expansion", "digital": False,
                 "released_at": "2024-01-01", "tcgplayer_id": 60},
            ]
            cards = [
                # Bound serialized SKU with empty prices -> certifies as unpricedSerialized
                _card(CARD_A, "ser", "Serial Ring", "100", ("foil",),
                      promo_types=["serialized"], tcgplayer_id=901),
                # Unbound serialized card -> stays open as noMarketplaceID
                _card(CARD_B, "opn", "Unbound Serial", "101", ("foil",),
                      promo_types=["serialized"]),
                # Serialized card absent from capture -> stays open as vendorHold
                _card(CARD_C, "opn", "Absent Serial", "102", ("foil",),
                      promo_types=["serialized"], tcgplayer_id=999),
                # Non-serialized card with empty prices -> stays open as finishNotListed
                _card(card_d, "opn", "Normal Unpriced", "103", ("foil",), tcgplayer_id=902),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 50, "categoryId": 1, "name": "Serialized Clean"},
                {"groupId": 60, "categoryId": 1, "name": "Open Cases"},
            ]
            products = {
                50: [{"productId": 901, "groupId": 50, "name": "Serial Ring (Serial Numbered)",
                      "extendedData": [{"name": "Number", "value": "100"}]}],
                60: [{"productId": 902, "groupId": 60, "name": "Normal Unpriced",
                      "extendedData": [{"name": "Number", "value": "103"}]}],
            }
            prices = {50: [], 60: []}
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["ser"])
            self.assertEqual(result["cardsBySet"]["ser"][CARD_A]["unpricedSerialized"], ["foil"])
            self.assertEqual(
                result["cardsBySet"]["opn"][card_d]["unpricedSingleFinishSKU"],
                {"productID": 902, "finish": "foil"},
            )
            report_ser = cert.build_set_report("ser", result, "2026-12-19")
            self.assertEqual(report_ser["cards"][CARD_A]["unpricedSerialized"], ["foil"])
            reasons = {(r["identity"], r["reason"]) for r in result["rows"]}
            self.assertEqual(reasons, {
                (CARD_B, "noMarketplaceID"),
                (CARD_C, "vendorHold"),
            })

    def test_lane_overrides_clear_only_exact_pinned_extra_lanes(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            overrides_path = base / "lanes.json"
            overrides_path.write_text(json.dumps({
                "game": "magic",
                "batch": "test-batch",
                "records": [
                    {
                        "action": "laneOverride",
                        "cardID": CARD_A,
                        "setCode": "blb",
                        "collectorNumber": "379",
                        "product": {"groupId": 10, "productId": 101},
                        "change": {"ignoreExtraMarketLane": "Normal", "reason": "phantomMarketLane"},
                        "sources": ["https://example.test"],
                    },
                    {
                        "action": "laneOverride",
                        "cardID": CARD_B,
                        "setCode": "blb",
                        "collectorNumber": "380",
                        "product": {"groupId": 10, "productId": 999},  # wrong productId
                        "change": {"ignoreExtraMarketLane": "Normal", "reason": "phantomMarketLane"},
                        "sources": ["https://example.test"],
                    },
                ],
            }), encoding="utf-8")

            sets = [
                {"object": "set", "id": SET_UUID, "code": "blb", "name": "Bloomburrow",
                 "set_type": "expansion", "digital": False, "released_at": "2024-08-02", "tcgplayer_id": 10},
            ]
            cards = [
                _card(CARD_A, "blb", "Bria", "379", ("foil",), tcgplayer_id=101),
                _card(CARD_B, "blb", "Other", "380", ("foil",), tcgplayer_id=102),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [{"groupId": 10, "categoryId": 1, "name": "Bloomburrow"}]
            products = {
                10: [
                    {"productId": 101, "groupId": 10, "name": "Bria",
                     "extendedData": [{"name": "Number", "value": "379"}]},
                    {"productId": 102, "groupId": 10, "name": "Other",
                     "extendedData": [{"name": "Number", "value": "380"}]},
                ],
            }
            prices = {
                10: [
                    {"productId": 101, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 101, "subTypeName": "Foil", "marketPrice": 2.0},
                    {"productId": 102, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 102, "subTypeName": "Foil", "marketPrice": 2.0},
                ],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=overrides_path,
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["cardsBySet"]["blb"][CARD_A]["laneOverride"]["ignoredExtraMarketLane"], "Normal")
            report = cert.build_set_report("blb", result, "2026-12-19")
            self.assertEqual(report["cards"][CARD_A]["laneOverride"]["batch"], "test-batch")
            self.assertEqual([(r["identity"], r["reason"]) for r in result["rows"]], [(CARD_B, "extraMarketLane")])

    def test_unlinked_star_foil_twin_inherits_only_disjoint_nonfoil_base(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            card_d = "44444444-4444-4444-8444-444444444444"
            card_e = "55555555-5555-4555-8555-555555555555"
            card_f = "66666666-6666-4666-8666-666666666666"
            sets = [
                {"object": "set", "id": SET_UUID, "code": "frf", "name": "Fate Reforged",
                 "set_type": "expansion", "digital": False, "released_at": "2015-01-23", "tcgplayer_id": 1497},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", "code": "gpt",
                 "name": "Guildpact", "set_type": "expansion", "digital": False,
                 "released_at": "2006-02-03", "tcgplayer_id": 55},
            ]
            cards = [
                # Valid disjoint twin pair in frf
                _card(CARD_A, "frf", "Citadel Siege", "8", ("nonfoil",),
                      oracle_id="aaaaaaaa-0000-4000-8000-000000000010", tcgplayer_id=95280),
                _card(CARD_B, "frf", "Citadel Siege", "8★", ("foil",),
                      oracle_id="aaaaaaaa-0000-4000-8000-000000000010"),
                # Invalid: base already declares both nonfoil and foil
                _card(CARD_C, "gpt", "Thunderheads", "37", ("nonfoil", "foil"),
                      oracle_id="aaaaaaaa-0000-4000-8000-000000000020", tcgplayer_id=13796),
                _card(card_d, "gpt", "Thunderheads", "37★", ("foil",),
                      oracle_id="aaaaaaaa-0000-4000-8000-000000000020"),
                # Invalid: base product lacks Foil lane
                _card(card_e, "gpt", "No Foil Base", "40", ("nonfoil",),
                      oracle_id="aaaaaaaa-0000-4000-8000-000000000030", tcgplayer_id=13800),
                _card(card_f, "gpt", "No Foil Base", "40★", ("foil",),
                      oracle_id="aaaaaaaa-0000-4000-8000-000000000030"),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 1497, "categoryId": 1, "name": "Fate Reforged"},
                {"groupId": 55, "categoryId": 1, "name": "Guildpact"},
            ]
            products = {
                1497: [{"productId": 95280, "groupId": 1497, "name": "Citadel Siege",
                        "extendedData": [{"name": "Number", "value": "8"}]}],
                55: [
                    {"productId": 13796, "groupId": 55, "name": "Thunderheads",
                     "extendedData": [{"name": "Number", "value": "37"}]},
                    {"productId": 13800, "groupId": 55, "name": "No Foil Base",
                     "extendedData": [{"name": "Number", "value": "40"}]},
                ],
            }
            prices = {
                1497: [
                    {"productId": 95280, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 95280, "subTypeName": "Foil", "marketPrice": 4.0},
                ],
                55: [
                    {"productId": 13796, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 13796, "subTypeName": "Foil", "marketPrice": 2.0},
                    {"productId": 13800, "subTypeName": "Normal", "marketPrice": 1.0},
                ],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["frf"])
            self.assertTrue(result["cardsBySet"]["frf"][CARD_A]["sharedProductTwin"])
            self.assertEqual(result["cardsBySet"]["frf"][CARD_B]["inheritedTwinProductID"], 95280)
            self.assertEqual(result["cardsBySet"]["frf"][CARD_B]["inheritedTwinBase"], CARD_A)
            # gpt #37★ is now covered by unlinkedVariantTwin (superset ['nonfoil', 'foil'] base)
            self.assertEqual(result["cardsBySet"]["gpt"][card_d]["unlinkedVariantTwin"]["productID"], 13796)
            report = cert.build_set_report("frf", result, "2026-12-19")
            self.assertEqual(report["cards"][CARD_B]["inheritedTwinProductID"], 95280)
            reasons = {(r["identity"], r["reason"]) for r in result["rows"]}
            self.assertEqual(reasons, {(card_f, "noMarketplaceID")})

    def test_meld_result_back_face_exempts_only_paired_meld_results(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            card_d = "44444444-4444-4444-8444-444444444444"
            card_e = "55555555-5555-4555-8555-555555555555"
            card_f = "66666666-6666-4666-8666-666666666666"
            card_g = "77777777-7777-4777-8777-777777777777"
            parts = [
                {"id": CARD_A, "component": "meld_part", "name": "Part One"},
                {"id": CARD_B, "component": "meld_part", "name": "Part Two"},
                {"id": CARD_C, "component": "meld_result", "name": "Meld Result"},
            ]
            sets = [
                {"object": "set", "id": SET_UUID, "code": "bro", "name": "The Brothers War",
                 "set_type": "expansion", "digital": False, "released_at": "2022-11-18", "tcgplayer_id": 10},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", "code": "bad",
                 "name": "Bad Meld", "set_type": "expansion", "digital": False,
                 "released_at": "2022-11-18", "tcgplayer_id": 20},
            ]
            cards = [
                _card(CARD_A, "bro", "Part One", "163", ("nonfoil",), layout="meld", all_parts=parts, tcgplayer_id=101),
                _card(CARD_B, "bro", "Part Two", "216", ("nonfoil",), layout="meld", all_parts=parts, tcgplayer_id=102),
                # Match by exact ID
                _card(CARD_C, "bro", "Meld Result", "163b", ("nonfoil",), layout="meld", all_parts=parts),
                # Alternate-art match by name (all_parts points to CARD_C)
                _card(card_d, "bro", "Part One", "381", ("nonfoil",), layout="meld", all_parts=parts, tcgplayer_id=103),
                _card(card_e, "bro", "Meld Result", "381b", ("nonfoil",), layout="meld", all_parts=parts),
                # Unlinked meld_part front card stays open
                _card(card_f, "bad", "Part One", "10", ("nonfoil",), layout="meld", all_parts=parts),
                # Non-meld #10b stays open
                _card(card_g, "bad", "Regular Back", "10b", ("nonfoil",), layout="normal"),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 10, "categoryId": 1, "name": "The Brothers War"},
                {"groupId": 20, "categoryId": 1, "name": "Bad Meld"},
            ]
            products = {
                10: [
                    {"productId": 101, "groupId": 10, "name": "Part One",
                     "extendedData": [{"name": "Number", "value": "163"}]},
                    {"productId": 102, "groupId": 10, "name": "Part Two",
                     "extendedData": [{"name": "Number", "value": "216"}]},
                    {"productId": 103, "groupId": 10, "name": "Part One",
                     "extendedData": [{"name": "Number", "value": "381"}]},
                ],
                20: [],
            }
            prices = {
                10: [
                    {"productId": 101, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 102, "subTypeName": "Normal", "marketPrice": 2.0},
                    {"productId": 103, "subTypeName": "Normal", "marketPrice": 3.0},
                ],
                20: [],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["bro"])
            self.assertEqual(result["cardsBySet"]["bro"][CARD_C]["meldResultBackFace"]["pairedFrontCollectorNumber"], "163")
            self.assertEqual(result["cardsBySet"]["bro"][card_e]["meldResultBackFace"]["pairedFrontCollectorNumber"], "381")
            report = cert.build_set_report("bro", result, "2026-12-19")
            self.assertIn("meldResultBackFace", report["cards"][CARD_C])
            reasons = {(r["identity"], r["reason"]) for r in result["rows"]}
            self.assertEqual(reasons, {(card_f, "noMarketplaceID"), (card_g, "noMarketplaceID")})

    def test_unlinked_variant_twin_inherits_only_superset_matching_base(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            card_d = "44444444-4444-4444-8444-444444444444"
            card_e = "55555555-5555-4555-8555-555555555555"
            card_f = "66666666-6666-4666-8666-666666666666"
            card_g = "77777777-7777-4777-8777-777777777777"
            card_h = "88888888-8888-4888-8888-888888888888"
            sets = [
                {"object": "set", "id": SET_UUID, "code": "aer", "name": "Aether Revolt",
                 "set_type": "expansion", "digital": False, "released_at": "2017-01-20", "tcgplayer_id": 1857},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", "code": "bad",
                 "name": "Bad Variants", "set_type": "expansion", "digital": False,
                 "released_at": "2017-01-20", "tcgplayer_id": 2000},
            ]
            cards = [
                # Valid nonfoil † inheriting ['nonfoil', 'foil'] base
                _card(CARD_A, "aer", "Wrangle", "101", ("nonfoil", "foil"), tcgplayer_id=126539),
                _card(CARD_B, "aer", "Wrangle", "101†", ("nonfoil",)),
                # Valid foil ★ inheriting ['nonfoil', 'foil'] base
                _card(CARD_C, "aer", "Strict Proctor", "33", ("nonfoil", "foil"), tcgplayer_id=235585),
                _card(card_d, "aer", "Strict Proctor", "33★", ("foil",)),
                # Invalid: variant finishes not subset of base
                _card(card_e, "bad", "Nonfoil Only Base", "20", ("nonfoil",), tcgplayer_id=501),
                _card(card_f, "bad", "Nonfoil Only Base", "20†", ("nonfoil", "foil")),
                # Invalid: name mismatch
                _card(card_g, "bad", "Real Base", "21", ("nonfoil", "foil"), tcgplayer_id=502),
                _card(card_h, "bad", "Different Name", "21†", ("nonfoil",)),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 1857, "categoryId": 1, "name": "Aether Revolt"},
                {"groupId": 2000, "categoryId": 1, "name": "Bad Variants"},
            ]
            products = {
                1857: [
                    {"productId": 126539, "groupId": 1857, "name": "Wrangle",
                     "extendedData": [{"name": "Number", "value": "101"}]},
                    {"productId": 235585, "groupId": 1857, "name": "Strict Proctor",
                     "extendedData": [{"name": "Number", "value": "33"}]},
                ],
                2000: [
                    {"productId": 501, "groupId": 2000, "name": "Nonfoil Only Base",
                     "extendedData": [{"name": "Number", "value": "20"}]},
                    {"productId": 502, "groupId": 2000, "name": "Real Base",
                     "extendedData": [{"name": "Number", "value": "21"}]},
                ],
            }
            prices = {
                1857: [
                    {"productId": 126539, "subTypeName": "Normal", "marketPrice": 0.25},
                    {"productId": 126539, "subTypeName": "Foil", "marketPrice": 1.0},
                    {"productId": 235585, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 235585, "subTypeName": "Foil", "marketPrice": 3.0},
                ],
                2000: [
                    {"productId": 501, "subTypeName": "Normal", "marketPrice": 0.5},
                    {"productId": 502, "subTypeName": "Normal", "marketPrice": 0.5},
                    {"productId": 502, "subTypeName": "Foil", "marketPrice": 1.5},
                ],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["aer"])
            self.assertEqual(result["cardsBySet"]["aer"][CARD_B]["unlinkedVariantTwin"]["productID"], 126539)
            self.assertEqual(result["cardsBySet"]["aer"][card_d]["unlinkedVariantTwin"]["productID"], 235585)
            report = cert.build_set_report("aer", result, "2026-12-19")
            self.assertEqual(report["cards"][CARD_B]["unlinkedVariantTwin"]["baseCollectorNumber"], "101")
            reasons = {(r["identity"], r["reason"]) for r in result["rows"]}
            self.assertEqual(reasons, {(card_f, "noMarketplaceID"), (card_h, "noMarketplaceID")})

    def test_unlinked_variant_twin_reuses_reviewed_base_vendor_number(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            rn_path = base / "rn.json"
            rn_path.write_text(
                json.dumps({
                    "decision": "test",
                    "sources": ["s"],
                    "pairs": [
                        {
                            "printing": CARD_A,
                            "productID": 38445,
                            "vendorName": "Fruitcake Elemental",
                            "vendorNumbers": ["2007"],
                            "source": "test",
                        }
                    ],
                }),
                encoding="utf-8",
            )
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            sets = [
                {"object": "set", "id": SET_UUID, "code": "hho", "name": "Happy Holidays",
                 "set_type": "funny", "digital": False, "released_at": "2007-12-01", "tcgplayer_id": 100},
            ]
            cards = [
                _card(CARD_A, "hho", "Fruitcake Elemental", "7", ("foil",), tcgplayer_id=38445),
                _card(CARD_B, "hho", "Fruitcake Elemental", "7†", ("foil",)),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [{"groupId": 100, "categoryId": 1, "name": "Happy Holidays"}]
            products = {
                100: [
                    {"productId": 38445, "groupId": 100, "name": "Fruitcake Elemental",
                     "extendedData": [{"name": "Number", "value": "2007"}]},
                ],
            }
            prices = {
                100: [{"productId": 38445, "subTypeName": "Foil", "marketPrice": 12.0}],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=rn_path,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["rows"], [])
            self.assertEqual(result["source"]["certifiableSets"], ["hho"])
            self.assertEqual(result["cardsBySet"]["hho"][CARD_B]["unlinkedVariantTwin"]["basePrinting"], CARD_A)

    def test_research_overrides_finish_removal_bind_product_and_unpriced_real_finish(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            c_bad_fr = "44444444-4444-4444-8444-444444444444"
            c_bind_ok = "55555555-5555-4555-8555-555555555555"
            c_bind_bad_title = "66666666-6666-4666-8666-666666666666"
            c_bind_missing_lane = "77777777-7777-4777-8777-777777777777"
            c_ur_ok = "88888888-8888-4888-8888-888888888888"
            c_ur_bad_gid = "99999999-9999-4999-8999-999999999999"
            c_hold = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
            c_ur_bad_pid = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"

            ro_path = base / "batch3.json"
            ro_path.write_text(
                json.dumps({
                    "game": "magic",
                    "batch": "test-batch3",
                    "records": [
                        {
                            "action": "finishRemoval",
                            "cardID": CARD_A,
                            "setCode": "gdy",
                            "collectorNumber": "1",
                            "product": {"groupId": 52, "productId": 272565, "title": "Power Word Kill"},
                            "captureCheck": {"scryfallFinishes": ["nonfoil", "foil"]},
                            "change": {"removeFinishes": ["foil"], "reason": "nonfoilOnlyParticipationPromo"},
                            "sources": ["s"],
                        },
                        {
                            # Mismatched productId -> rejected
                            "action": "finishRemoval",
                            "cardID": c_bad_fr,
                            "setCode": "bad",
                            "collectorNumber": "2",
                            "product": {"groupId": 99, "productId": 999999, "title": "Wrong PID"},
                            "captureCheck": {"scryfallFinishes": ["nonfoil", "foil"]},
                            "change": {"removeFinishes": ["foil"], "reason": "nonfoilOnly"},
                            "sources": ["s"],
                        },
                        {
                            # Valid double-sided token bind despite vendor number '1 // 2' vs '9'
                            "action": "bindProduct",
                            "cardID": c_bind_ok,
                            "setCode": "cc2",
                            "collectorNumber": "9",
                            "product": {"groupId": None, "productId": 247541, "title": "Snake // Zombie Double-Sided Token"},
                            "captureCheck": {"scryfallFinishes": ["nonfoil", "foil"]},
                            "change": {"bindProductId": 247541, "reason": "doubleSidedTokenBind"},
                            "sources": ["s"],
                        },
                        {
                            # Title mismatch -> stays noMarketplaceID
                            "action": "bindProduct",
                            "cardID": c_bind_bad_title,
                            "setCode": "bad",
                            "collectorNumber": "3",
                            "product": {"groupId": None, "productId": 500001, "title": "Expected Title"},
                            "captureCheck": {"scryfallFinishes": ["nonfoil"]},
                            "change": {"bindProductId": 500001, "reason": "doubleSidedTokenBind"},
                            "sources": ["s"],
                        },
                        {
                            # Valid bind but bound product lacks required foil lane -> emits finishNotListed
                            "action": "bindProduct",
                            "cardID": c_bind_missing_lane,
                            "setCode": "bad",
                            "collectorNumber": "4",
                            "product": {"groupId": None, "productId": 500002, "title": "Missing Lane Token"},
                            "captureCheck": {"scryfallFinishes": ["nonfoil", "foil"]},
                            "change": {"bindProductId": 500002, "reason": "doubleSidedTokenBind"},
                            "sources": ["s"],
                        },
                        {
                            # Exact-pinned multi-slot unpricedRealFinish -> closes
                            "action": "laneOverride",
                            "cardID": c_ur_ok,
                            "setCode": "pewk",
                            "collectorNumber": "2025a",
                            "product": {"groupId": 1163, "productId": 650784, "title": "Tendrils of Agony"},
                            "captureCheck": {"scryfallFinishes": ["nonfoil", "foil"]},
                            "change": {"acceptUnpricedFinishes": ["nonfoil", "foil"], "reason": "unpricedRealFinish"},
                            "sources": ["s"],
                        },
                        {
                            # Wrong groupId -> rejected
                            "action": "laneOverride",
                            "cardID": c_ur_bad_gid,
                            "setCode": "bad",
                            "collectorNumber": "5",
                            "product": {"groupId": 7777, "productId": 500003, "title": "Wrong Group"},
                            "captureCheck": {"scryfallFinishes": ["nonfoil", "foil"]},
                            "change": {"acceptUnpricedFinishes": ["foil"], "reason": "unpricedRealFinish"},
                            "sources": ["s"],
                        },
                        {
                            # Wrong productId -> rejected
                            "action": "laneOverride",
                            "cardID": c_ur_bad_pid,
                            "setCode": "bad",
                            "collectorNumber": "6",
                            "product": {"groupId": 99, "productId": 888888, "title": "Wrong Product"},
                            "captureCheck": {"scryfallFinishes": ["nonfoil", "foil"]},
                            "change": {"acceptUnpricedFinishes": ["foil"], "reason": "unpricedRealFinish"},
                            "sources": ["s"],
                        },
                        {
                            # Hold -> ignored and remains open
                            "action": "hold",
                            "cardID": c_hold,
                            "setCode": "bad",
                            "collectorNumber": "7",
                            "product": None,
                            "captureCheck": {"scryfallFinishes": ["nonfoil"]},
                            "change": {"reason": "unreleasedPromo2027"},
                            "sources": ["s"],
                        },
                    ],
                }),
                encoding="utf-8",
            )

            sets = [
                {"object": "set", "id": SET_UUID, "code": "gdy", "name": "Game Day Promos",
                 "set_type": "promo", "digital": False, "released_at": "2022-04-08"},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbc", "code": "cc2",
                 "name": "Commander Collection: Black", "set_type": "arsenal", "digital": False,
                 "released_at": "2022-01-28", "tcgplayer_id": 2905},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbd", "code": "pewk",
                 "name": "Eternal Weekend", "set_type": "promo", "digital": False,
                 "released_at": "2022-11-26"},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbe", "code": "bad",
                 "name": "Bad Overrides", "set_type": "promo", "digital": False,
                 "released_at": "2022-11-26", "tcgplayer_id": 99},
            ]
            cards = [
                _card(CARD_A, "gdy", "Power Word Kill", "1", ("nonfoil", "foil"), tcgplayer_id=272565),
                _card(c_bad_fr, "bad", "Wrong PID", "2", ("nonfoil", "foil"), tcgplayer_id=500000),
                _card(c_bind_ok, "cc2", "Snake // Zombie", "9", ("nonfoil", "foil")),
                _card(c_bind_bad_title, "bad", "Expected Title", "3", ("nonfoil",)),
                _card(c_bind_missing_lane, "bad", "Missing Lane Token", "4", ("nonfoil", "foil")),
                _card(c_ur_ok, "pewk", "Tendrils of Agony", "2025a", ("nonfoil", "foil"), tcgplayer_id=650784),
                _card(c_ur_bad_gid, "bad", "Wrong Group", "5", ("nonfoil", "foil"), tcgplayer_id=500003),
                _card(c_ur_bad_pid, "bad", "Wrong Product", "6", ("nonfoil", "foil"), tcgplayer_id=500004),
                _card(c_hold, "bad", "Held Promo", "7", ("nonfoil",)),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 52, "categoryId": 1, "name": "Game Day and Store Championship Promos"},
                {"groupId": 2905, "categoryId": 1, "name": "Commander Collection: Black"},
                {"groupId": 1163, "categoryId": 1, "name": "Unique and Miscellaneous Promos"},
                {"groupId": 99, "categoryId": 1, "name": "Bad Overrides"},
            ]
            products = {
                52: [{"productId": 272565, "groupId": 52, "name": "Power Word Kill",
                      "extendedData": [{"name": "Number", "value": "1"}]}],
                2905: [{"productId": 247541, "groupId": 2905, "name": "Snake // Zombie Double-Sided Token",
                        "extendedData": [{"name": "Number", "value": "1 // 2"}]}],
                1163: [{"productId": 650784, "groupId": 1163, "name": "Tendrils of Agony",
                        "extendedData": [{"name": "Number", "value": "2025a"}]}],
                99: [
                    {"productId": 500000, "groupId": 99, "name": "Wrong PID",
                     "extendedData": [{"name": "Number", "value": "2"}]},
                    {"productId": 500001, "groupId": 99, "name": "Different Title",
                     "extendedData": [{"name": "Number", "value": "3"}]},
                    {"productId": 500002, "groupId": 99, "name": "Missing Lane Token",
                     "extendedData": [{"name": "Number", "value": "4"}]},
                    {"productId": 500003, "groupId": 99, "name": "Wrong Group",
                     "extendedData": [{"name": "Number", "value": "5"}]},
                    {"productId": 500004, "groupId": 99, "name": "Wrong Product",
                     "extendedData": [{"name": "Number", "value": "6"}]},
                ],
            }
            prices = {
                52: [{"productId": 272565, "subTypeName": "Normal", "marketPrice": 1.0}],
                2905: [
                    {"productId": 247541, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 247541, "subTypeName": "Foil", "marketPrice": 2.0},
                ],
                1163: [],
                99: [
                    {"productId": 500000, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 500002, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 500003, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 500004, "subTypeName": "Normal", "marketPrice": 1.0},
                ],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                research_overrides_path=ro_path,
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["cc2", "gdy", "pewk"])
            self.assertEqual(result["cardsBySet"]["gdy"][CARD_A]["finishes"], ["nonfoil"])
            self.assertEqual(
                result["cardsBySet"]["gdy"][CARD_A]["finishRemoval"]["removedFinishes"], ["foil"]
            )
            self.assertEqual(
                result["cardsBySet"]["cc2"][c_bind_ok]["boundProduct"]["productID"], 247541
            )
            self.assertEqual(
                result["cardsBySet"]["pewk"][c_ur_ok]["unpricedRealFinish"]["acceptedFinishes"],
                ["foil", "nonfoil"],
            )
            report = cert.build_set_report("pewk", result, "2026-12-19")
            self.assertEqual(
                report["cards"][c_ur_ok]["unpricedRealFinish"]["batch"], "test-batch3"
            )
            self.assertEqual(
                cert.build_set_report("cc2", result, "2026-12-19")["cards"][c_bind_ok]["boundProduct"]["productID"],
                247541,
            )
            self.assertEqual(
                cert.build_set_report("gdy", result, "2026-12-19")["cards"][CARD_A]["finishRemoval"]["removedFinishes"],
                ["foil"],
            )
            reasons = {(r["identity"], r["reason"]) for r in result["rows"]}
            self.assertEqual(reasons, {
                (c_bad_fr, "finishNotListed"),
                (c_bind_bad_title, "noMarketplaceID"),
                (c_bind_missing_lane, "finishNotListed"),
                (c_ur_bad_gid, "finishNotListed"),
                (c_ur_bad_pid, "finishNotListed"),
                (c_hold, "noMarketplaceID"),
            })

    def test_unpriced_single_finish_sku_closes_only_empty_lane_single_finish(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")
            empty_tc_manifest = base / "tc-manifest.json"
            empty_tc_manifest.write_text('{"entries":[]}', encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")

            sets = [
                {"object": "set", "id": SET_UUID, "code": "sum", "name": "Summer Magic",
                 "set_type": "core", "digital": False, "released_at": "1994-06-21", "tcgplayer_id": 100},
                {"object": "set", "id": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", "code": "7ed",
                 "name": "Seventh Edition", "set_type": "core", "digital": False,
                 "released_at": "2001-04-11", "tcgplayer_id": 2},
            ]
            cards = [
                # Valid single-finish bound SKU with empty lanes -> closes
                _card(CARD_A, "sum", "Lightning Bolt", "162", ("nonfoil",), tcgplayer_id=1001),
                # Multi-finish bound SKU with empty lanes -> stays open
                _card(CARD_B, "7ed", "Multi Unpriced", "1", ("nonfoil", "foil"), tcgplayer_id=2001),
                # Single-finish bound SKU with non-empty mismatched lane -> stays open
                _card(CARD_C, "7ed", "Sulfurous Springs", "345★", ("foil",), tcgplayer_id=3105),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 100, "categoryId": 1, "name": "Summer Magic"},
                {"groupId": 2, "categoryId": 1, "name": "Seventh Edition"},
            ]
            products = {
                100: [{"productId": 1001, "groupId": 100, "name": "Lightning Bolt",
                       "extendedData": [{"name": "Number", "value": "162"}]}],
                2: [
                    {"productId": 2001, "groupId": 2, "name": "Multi Unpriced",
                     "extendedData": [{"name": "Number", "value": "1"}]},
                    {"productId": 3105, "groupId": 2, "name": "Sulfurous Springs",
                     "extendedData": [{"name": "Number", "value": "345"}]},
                ],
            }
            prices = {
                100: [],
                2: [{"productId": 3105, "subTypeName": "Normal", "marketPrice": 5.0}],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["source"]["certifiableSets"], ["sum"])
            self.assertEqual(
                result["cardsBySet"]["sum"][CARD_A]["unpricedSingleFinishSKU"],
                {"productID": 1001, "finish": "nonfoil"},
            )
            report = cert.build_set_report("sum", result, "2026-12-19")
            self.assertEqual(report["cards"][CARD_A]["unpricedSingleFinishSKU"]["finish"], "nonfoil")
            reasons = {(r["identity"], r["reason"]) for r in result["rows"]}
            self.assertIn((CARD_B, "finishNotListed"), reasons)
            self.assertIn((CARD_C, "finishNotListed"), reasons)
            self.assertIn((CARD_C, "extraMarketLane"), reasons)

    def test_research_overrides_merge_and_bind_with_lane_controls(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            sf = base / "sf"
            tc = base / "tc"
            empty_tc_manifest = base / "tc.json"
            empty_tc_manifest.write_text(json.dumps({"entries": []}), encoding="utf-8")
            empty_derived = base / "derived.json"
            empty_derived.write_text('{"entries":[]}', encoding="utf-8")
            empty_holds = base / "holds.swift"
            empty_holds.write_text("", encoding="utf-8")
            empty_policy = base / "policy.json"
            empty_policy.write_text('{"exclusions":[],"groups":[]}', encoding="utf-8")
            empty_rn = base / "rn.json"
            empty_rn.write_text('{"decision":"test","sources":["s"],"pairs":[]}', encoding="utf-8")

            c_merge = "91111111-1111-4111-8111-111111111111"
            c_bind_unpriced = "92222222-2222-4222-8222-222222222222"
            c_bind_ignore = "93333333-3333-4333-8333-333333333333"

            ro1 = base / "ro1.json"
            ro2 = base / "ro2.json"
            ro_bad = base / "ro_bad.json"
            ro1.write_text(json.dumps({
                "game": "magic",
                "batch": "batch-a",
                "records": [
                    {
                        "action": "laneOverride",
                        "cardID": c_merge,
                        "setCode": "mrg",
                        "collectorNumber": "1",
                        "product": {"groupId": 10, "productId": 1001, "title": "Merge Card"},
                        "captureCheck": {"scryfallFinishes": ["nonfoil", "foil"]},
                        "change": {"acceptUnpricedFinishes": ["foil"], "reason": "unpricedRealFinish"},
                        "sources": ["https://example.com/foil"],
                    },
                ],
            }), encoding="utf-8")
            ro2.write_text(json.dumps({
                "game": "magic",
                "batch": "batch-b",
                "records": [
                    {
                        "action": "laneOverride",
                        "cardID": c_merge,
                        "setCode": "mrg",
                        "collectorNumber": "1",
                        "product": {"groupId": 10, "productId": 1001, "title": "Merge Card"},
                        "captureCheck": {"scryfallFinishes": ["foil", "nonfoil"]},
                        "change": {"acceptUnpricedFinishes": ["nonfoil"], "reason": "unpricedRealFinish"},
                        "sources": ["https://example.com/nonfoil", "https://example.com/foil"],
                    },
                    {
                        "action": "bindProduct",
                        "cardID": c_bind_unpriced,
                        "setCode": "bup",
                        "collectorNumber": "2",
                        "product": {"groupId": 20, "productId": 2002, "title": "Promo Both"},
                        "captureCheck": {"scryfallFinishes": ["nonfoil", "foil"]},
                        "change": {
                            "bindProductId": 2002,
                            "reason": "promoProductBind",
                            "acceptUnpricedFinishes": ["foil"],
                        },
                        "sources": ["https://example.com/promo-both"],
                    },
                    {
                        "action": "bindProduct",
                        "cardID": c_bind_ignore,
                        "setCode": "big",
                        "collectorNumber": "3",
                        "product": {"groupId": 30, "productId": 3003, "title": "Promo Foil Only"},
                        "captureCheck": {"scryfallFinishes": ["foil"]},
                        "change": {
                            "bindProductId": 3003,
                            "reason": "promoProductBind",
                            "ignoreExtraMarketLane": "Normal",
                        },
                        "sources": ["https://example.com/promo-foil"],
                    },
                ],
            }), encoding="utf-8")
            ro_bad.write_text(json.dumps({
                "game": "magic",
                "batch": "batch-bad",
                "records": [
                    {
                        "action": "bindProduct",
                        "cardID": c_merge,
                        "setCode": "mrg",
                        "collectorNumber": "1",
                        "product": {"groupId": 10, "productId": 1001, "title": "Merge Card"},
                        "change": {"bindProductId": 1001, "reason": "promoProductBind"},
                        "sources": ["https://example.com/conflict"],
                    },
                ],
            }), encoding="utf-8")

            with self.assertRaises(ValueError):
                cert.load_research_overrides((ro1, ro_bad))

            sets = [
                {"object": "set", "id": "10000000-0000-4000-8000-000000000010", "code": "mrg", "name": "Merge Set",
                 "set_type": "expansion", "released_at": "2026-10-01", "digital": False, "tcgplayer_id": 10},
                {"object": "set", "id": "10000000-0000-4000-8000-000000000020", "code": "bup", "name": "Bind Unpriced",
                 "set_type": "promo", "released_at": "2026-10-01", "digital": False, "tcgplayer_id": 20},
                {"object": "set", "id": "10000000-0000-4000-8000-000000000030", "code": "big", "name": "Bind Ignore",
                 "set_type": "promo", "released_at": "2026-10-01", "digital": False, "tcgplayer_id": 30},
            ]
            cards = [
                _card(c_merge, "mrg", "Merge Card", "1", ("nonfoil", "foil"), tcgplayer_id=1001),
                _card(c_bind_unpriced, "bup", "Promo Both", "2", ("nonfoil", "foil")),
                _card(c_bind_ignore, "big", "Promo Foil Only", "3", ("foil",)),
            ]
            _write_scryfall_fixture(sf, sets, cards)
            groups = [
                {"groupId": 10, "categoryId": 1, "name": "Merge Set"},
                {"groupId": 20, "categoryId": 1, "name": "Bind Unpriced"},
                {"groupId": 30, "categoryId": 1, "name": "Bind Ignore"},
            ]
            products = {
                10: [{"productId": 1001, "groupId": 10, "name": "Merge Card",
                      "extendedData": [{"name": "Number", "value": "1"}]}],
                20: [{"productId": 2002, "groupId": 20, "name": "Promo Both",
                      "extendedData": [{"name": "Number", "value": "9"}]}],
                30: [{"productId": 3003, "groupId": 30, "name": "Promo Foil Only",
                      "extendedData": [{"name": "Number", "value": "8"}]}],
            }
            prices = {
                10: [],
                20: [{"productId": 2002, "subTypeName": "Normal", "marketPrice": 1.0}],
                30: [
                    {"productId": 3003, "subTypeName": "Normal", "marketPrice": 1.0},
                    {"productId": 3003, "subTypeName": "Foil", "marketPrice": 2.0},
                ],
            }
            _write_tcgcsv_fixture(tc, groups, products, prices)
            protected = cert.load_protected_tables(
                ROOT,
                treatment_catalog_path=empty_tc_manifest,
                treatment_overrides_path=base / "no-overrides.json",
                derived_path=empty_derived,
                vendor_holds_path=empty_holds,
            )
            result = cert.assess_all(
                sf, tc, root=ROOT,
                review_policy_path=empty_policy,
                reviewed_numbers_path=empty_rn,
                lane_overrides_path=base / "no-lane-overrides.json",
                research_overrides_path=(ro1, ro2),
                seed_dir=base / "no-seed",
                protected=protected,
            )
            self.assertEqual(result["rows"], [])
            self.assertEqual(result["source"]["certifiableSets"], ["big", "bup", "mrg"])
            self.assertEqual(
                result["cardsBySet"]["mrg"][c_merge]["unpricedRealFinish"]["acceptedFinishes"],
                ["foil", "nonfoil"],
            )
            bup_report = cert.build_set_report("bup", result, "2026-12-19")["cards"][c_bind_unpriced]
            self.assertEqual(bup_report["boundProduct"]["productID"], 2002)
            self.assertEqual(bup_report["unpricedRealFinish"]["acceptedFinishes"], ["foil"])
            self.assertEqual(bup_report["unpricedRealFinish"]["reason"], "unpricedRealFinish")
            big_report = cert.build_set_report("big", result, "2026-12-19")["cards"][c_bind_ignore]
            self.assertEqual(big_report["boundProduct"]["productID"], 3003)
            self.assertEqual(big_report["laneOverride"]["ignoredExtraMarketLane"], "Normal")
            self.assertEqual(big_report["laneOverride"]["batch"], "batch-b")

    def test_export_vendor_holds_matches_swift_table(self):
        with tempfile.TemporaryDirectory() as tmp:
            out_csv = Path(tmp) / "holds.csv"
            rows = cert.export_vendor_holds_csv(out_csv, root=ROOT)
            swift_holds = cert.parse_vendor_holds_swift(ROOT / cert.DEFAULT_VENDOR_HOLDS)
            self.assertEqual(len(rows), 4)
            self.assertEqual({r["cardID"] for r in rows}, set(swift_holds))
            with out_csv.open(encoding="utf-8", newline="") as f:
                reader = csv.DictReader(f)
                self.assertEqual(reader.fieldnames, cert.CSV_COLUMNS)
                parsed = list(reader)
            self.assertEqual(len(parsed), 4)
            for item in parsed:
                self.assertIsInstance(json.loads(item["candidates"]), list)
                facts = json.loads(item["scryfallFacts"])
                self.assertEqual(set(facts), {"finishes", "promo_types", "frame_effects"})


class UnreleasedOpenCountTests(unittest.TestCase):
    def test_printing_returns_on_release_date_and_protected_rows_remain_open(self):
        directory = {"new": {"set_type": "expansion"}, "token": {"set_type": "token"}}
        printings = [
            {"id": CARD_A, "set": "new", "released_at": "2027-02-05"},
            {"id": CARD_B, "set": "token", "released_at": "2027-02-05"},
            {"id": CARD_C, "set": "new", "layout": "double_faced_token", "released_at": "2027-02-05"},
        ]
        held = cert.catalog_exceptions.row("magic", "new", CARD_A, "vendorHold")
        group = cert.catalog_exceptions.row("magic", "new", "set:new", "noMarketplaceGroup")
        finish = cert.catalog_exceptions.row("magic", "new", CARD_A, "finishNotListed")
        tokens = [cert.catalog_exceptions.row("magic", code, identity, "noMarketplaceID")
                  for code, identity in (("token", CARD_B), ("new", CARD_C))]
        rows = [held, group, finish, *tokens]
        pending, unreleased, protected = cert.partition_unreleased_rows(
            rows, printings, directory, date(2027, 2, 4)
        )
        self.assertEqual(pending, [held, group, *tokens])
        self.assertEqual([row["reason"] for row in unreleased], ["finishNotListed"])
        self.assertEqual(unreleased[0]["evidence"]["releasedAt"], "2027-02-05")
        self.assertEqual(len(protected), 3)
        self.assertEqual(cert.partition_unreleased_rows(rows, printings, directory, date(2027, 2, 5)),
                         (rows, [], []))


if __name__ == "__main__":
    unittest.main()
