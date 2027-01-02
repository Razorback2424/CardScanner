from pathlib import Path
import tempfile
import unittest

from test_build_magic_catalog import capture, uuid
from build_magic_catalog import reviewed_card_exclusion
from reconcile_magic_catalog import name_agrees, reconcile, redispose, reviewed_group_witness


class MagicReconciliationTests(unittest.TestCase):
    def test_reviewed_card_exclusion_needs_the_exact_card_and_scryfalls_oversized_mark(self):
        card = {"id": uuid(1), "set": "o8ed", "collector_number": "208", "name": "Orcish Spy", "oversized": True}
        reviews = {uuid(1): {"set": "o8ed", "number": "208", "name": "Orcish Spy", "type": "oversized"}}
        self.assertEqual(reviewed_card_exclusion(card, reviews), "oversized")
        for change in ({"oversized": False}, {"id": uuid(2)}, {"collector_number": "209"},
                       {"name": "Other"}, {"set": "o9ed"}):
            self.assertIsNone(reviewed_card_exclusion({**card, **change}, reviews), change)
        with self.assertRaisesRegex(ValueError, "Unsupported Magic card exclusion"):
            reviewed_card_exclusion(card, {uuid(1): {**reviews[uuid(1)], "type": "notSold"}})

    def test_holds_only_the_product_with_clear_identity_disagreement(self):
        base = {"object": "card", "name": "Printed Title", "collector_number": "42", "set": "abc",
                "lang": "en", "digital": False, "games": ["paper"], "finishes": ["nonfoil"], "layout": "normal"}
        cards = [
            {**base, "id": uuid(1), "tcgplayer_id": 10, "tcgplayer_etched_id": 11, "finishes": ["foil", "etched"]},
            {**base, "id": uuid(2), "finishes": ["etched"], "set": "def"},
            {**base, "id": uuid(3), "lang": "ja", "set": "def"},
            {**base, "id": uuid(4), "tcgplayer_id": 12},
        ]
        directory = [
            {"object": "set", "id": uuid(100), "code": "abc", "name": "Set ABC", "tcgplayer_id": 20},
            {"object": "set", "id": uuid(101), "code": "def", "name": "Set DEF"},
        ]
        groups = {20: {"name": "Set ABC"}, 30: {"name": "Anthology"}}
        products = {
            10: {"name": "Different Title", "groupId": 20,
                 "extendedData": [{"name": "Number", "value": "84"}]},
            11: {"name": "Printed Title (Foil Etched)", "groupId": 20,
                 "extendedData": [{"name": "Number", "value": "042"}]},
            12: {"name": "Printed Title (Variant)", "groupId": 30,
                 "extendedData": [{"name": "Number", "value": "42"}]},
        }
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp) / "source"
            capture(source, directory, cards)
            pending, excluded = reconcile(source, groups, products)
        reasons = {row["reason"]: row for row in pending}
        self.assertEqual(set(reasons), {"marketplaceProductDisagrees", "marketplaceListingDiffers",
                                        "noMarketplaceGroup", "noMarketplaceID", "noEtchedMarketplaceID"})
        held = reasons["marketplaceProductDisagrees"]
        self.assertEqual(held["identity"], uuid(1))
        self.assertEqual([product["productID"] for product in held["evidence"]["products"]], [10])
        # Same number, another group and a labelled title: the vendor's convention.
        self.assertEqual(reasons["marketplaceListingDiffers"]["identity"], uuid(4))
        self.assertEqual(excluded, {"nonEnglish": 1})

    def test_an_older_review_row_is_split_by_root_cause_from_its_evidence(self):
        def product(pid, number, name=False, group=False):
            return {"productID": pid, "differentNumber": number, "differentName": name, "differentGroup": group,
                    "vendorName": "Title", "vendorNumbers": ["1"], "vendorGroupID": 1, "expectedGroupID": 2}
        review = {"game": "magic", "set": "abc", "identity": uuid(9), "reason": "marketplaceProductNeedsReview",
                  "detail": "Deferred pending exact printing and vendor group evidence.",
                  "evidence": {"sourceName": "Title", "sourceNumber": "1", "products": [
                      product(1, False, group=True), product(2, True, name=True),
                      product(3, False, name=True), {"productID": 4, "issue": "absentFromCapture"}]}}
        other = {**review, "identity": uuid(8), "reason": "noMarketplaceID", "evidence": {}}
        rows = {(entry["identity"], entry["reason"]): entry for entry in redispose([review, other])}
        self.assertEqual(set(rows), {(uuid(9), "marketplaceProductDisagrees"), (uuid(9), "marketplaceListingDiffers"),
                                     (uuid(8), "noMarketplaceID")})
        ids = lambda reason: [p["productID"] for p in rows[(uuid(9), reason)]["evidence"]["products"]]
        self.assertEqual(ids("marketplaceProductDisagrees"), [2, 4])
        self.assertEqual(ids("marketplaceListingDiffers"), [1, 3])
        self.assertEqual(rows[(uuid(9), "marketplaceListingDiffers")]["evidence"]["sourceNumber"], "1")

    def test_printed_alternate_and_front_face_names_are_evidence(self):
        printing = {"name": "Front // Back", "flavor_name": "Alternate", "card_faces": [{"name": "Front"}]}
        self.assertTrue(name_agrees(printing, {"name": "Front (Borderless)"}))
        self.assertTrue(name_agrees(printing, {"name": "Alternate (Extended Art)"}))
        self.assertTrue(name_agrees(printing, {"name": "Different Display Name - Front [Version 2]"}))
        self.assertFalse(name_agrees(printing, {"name": "Frontier"}))

    def test_world_championship_group_witness_needs_the_year_and_player(self):
        printing = {"name": "Chrome Mox", "collector_number": "ap152"}
        review = {"group": {"id": 2198}, "year": "2004", "players": {"ap": "Aeo Paquette"}}
        for title, matches in (("Chrome Mox - 2004 Aeo Paquette (MRD)", True),
                               ("Chrome Mox - 2004 Manuel Bevand (MRD)", False),
                               ("Chrome Mox - 2003 Aeo Paquette (MRD)", False)):
            self.assertEqual(reviewed_group_witness(printing, {"name": title, "groupId": 2198}, review), matches)


class MagicNumberCompatibilityTests(unittest.TestCase):
    def test_vendor_numbers_without_marks_list_prefix_or_set_size_agree(self):
        from reconcile_magic_catalog import numbers_compatible
        for source, vendor in [("317★", "317"), ("48†", "048"), ("XLN-217", "217/279"),
                               ("DDR-37", "37"), ("123a", "123"), ("12", "12/350")]:
            self.assertTrue(numbers_compatible(source, vendor), (source, vendor))

    def test_different_digits_or_different_suffixes_still_conflict(self):
        from reconcile_magic_catalog import numbers_compatible
        for source, vendor in [("123a", "123b"), ("317★", "318"), ("XLN-217", "218"), ("A1", "B1")]:
            self.assertFalse(numbers_compatible(source, vendor), (source, vendor))
