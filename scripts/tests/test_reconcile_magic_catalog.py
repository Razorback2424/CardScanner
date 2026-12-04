from pathlib import Path
import tempfile
import unittest

from test_build_magic_catalog import capture, uuid
from reconcile_magic_catalog import name_agrees, reconcile


class MagicReconciliationTests(unittest.TestCase):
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
        self.assertEqual(set(reasons), {"marketplaceProductDisagrees", "marketplaceProductNeedsReview",
                                        "noMarketplaceGroup", "noMarketplaceID", "noEtchedMarketplaceID"})
        held = reasons["marketplaceProductDisagrees"]
        self.assertEqual(held["identity"], uuid(1))
        self.assertEqual([product["productID"] for product in held["evidence"]["products"]], [10])
        self.assertEqual(reasons["marketplaceProductNeedsReview"]["identity"], uuid(4))
        self.assertEqual(excluded, {"nonEnglish": 1})

    def test_printed_alternate_and_front_face_names_are_evidence(self):
        printing = {"name": "Front // Back", "flavor_name": "Alternate", "card_faces": [{"name": "Front"}]}
        self.assertTrue(name_agrees(printing, {"name": "Front (Borderless)"}))
        self.assertTrue(name_agrees(printing, {"name": "Alternate (Extended Art)"}))
        self.assertTrue(name_agrees(printing, {"name": "Different Display Name - Front [Version 2]"}))
        self.assertFalse(name_agrees(printing, {"name": "Frontier"}))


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
