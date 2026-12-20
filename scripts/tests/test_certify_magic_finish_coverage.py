import csv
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
    def test_load_protected_tables_reads_neo_neon_ink_and_vendor_holds(self):
        protected = cert.load_protected_tables(ROOT)
        self.assertEqual(len(protected["modelledTreatments"]), 31)
        self.assertEqual(protected["treatmentEntries"][NEO_RED]["qualifiers"], {"neonink": "red"})
        self.assertEqual(len(protected["derivedProducts"]), 2783)
        self.assertEqual(len(protected["vendorHolds"]), 40)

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

    def test_export_vendor_holds_matches_swift_table(self):
        with tempfile.TemporaryDirectory() as tmp:
            out_csv = Path(tmp) / "holds.csv"
            rows = cert.export_vendor_holds_csv(out_csv, root=ROOT)
            swift_holds = cert.parse_vendor_holds_swift(ROOT / cert.DEFAULT_VENDOR_HOLDS)
            self.assertEqual(len(rows), 40)
            self.assertEqual({r["cardID"] for r in rows}, set(swift_holds))
            with out_csv.open(encoding="utf-8", newline="") as f:
                reader = csv.DictReader(f)
                self.assertEqual(reader.fieldnames, cert.CSV_COLUMNS)
                parsed = list(reader)
            self.assertEqual(len(parsed), 40)
            for item in parsed:
                self.assertIsInstance(json.loads(item["candidates"]), list)
                facts = json.loads(item["scryfallFacts"])
                self.assertEqual(set(facts), {"finishes", "promo_types", "frame_effects"})


if __name__ == "__main__":
    unittest.main()
