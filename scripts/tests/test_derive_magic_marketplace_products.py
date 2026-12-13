from pathlib import Path
import tempfile
import unittest

from test_build_magic_catalog import capture, uuid
import derive_magic_marketplace_products as derive_module
from reconcile_magic_catalog import reconcile

REPO = Path(__file__).resolve().parents[2]
ART = {"object": "card", "set": "aabc", "lang": "en", "digital": False, "games": ["paper"],
       "finishes": ["nonfoil"], "layout": "art_series"}
DIRECTORY = [
    {"object": "set", "id": uuid(100), "code": "abc", "name": "Set ABC", "tcgplayer_id": 20},
    {"object": "set", "id": uuid(101), "code": "aabc", "name": "Set ABC Art Series", "parent_set_code": "abc"},
]
GROUPS = {20: {"name": "Set ABC"}, 21: {"name": "Art Series: Set ABC"}, 22: {"name": "Art Series: Other"}}


def product(pid, name, number, group=21):
    return {"productId": pid, "name": name, "groupId": group,
            "extendedData": [{"name": "Number", "value": number}]}


class DerivedMagicProductTests(unittest.TestCase):
    def derive(self, cards, products):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp) / "source"
            capture(source, DIRECTORY, cards)
            entries = derive_module.derive(source, GROUPS, {p["productId"]: p for p in products})
            pending, _ = reconcile(source, GROUPS, {p["productId"]: p for p in products},
                                   {entry["printing"]: entry for entry in entries})
            changed = {p["productId"]: {**p, "name": p["name"] + " (Variant)"} for p in products}
            drifted, _ = reconcile(source, GROUPS, changed, {entry["printing"]: entry for entry in entries})
        return entries, pending, drifted

    def test_art_series_cards_link_one_to_one_by_title_number_and_signature(self):
        cards = [{**ART, "id": uuid(1), "name": "Lapse // Lapse", "collector_number": "6"},
                 {**ART, "id": uuid(2), "name": "Lapse // Lapse", "collector_number": "6s"},
                 {**ART, "id": uuid(3), "name": "Dawn // Dawn", "collector_number": "7", "finishes": ["foil"]},
                 {**ART, "id": uuid(4), "name": "Scout // Scout", "collector_number": "8", "tcgplayer_id": 99}]
        products = [product(1, "Lapse Art Card", "6"), product(2, "Lapse Art Card (Gold-Stamped Signature)", "06"),
                    product(3, "Dawn Art Card", "7"), product(4, "Scout Art Card", "8"),
                    product(5, "Lapse Art Card", "6", group=22)]
        entries, pending, drifted = self.derive(cards, products)
        self.assertEqual([(entry["printing"], entry["productID"]) for entry in entries], [(uuid(1), 1), (uuid(2), 2)])
        self.assertNotIn(uuid(1), [row["identity"] for row in pending])
        self.assertEqual(sorted((row["identity"], row["reason"]) for row in drifted
                                if row["reason"] == "derivedProductChanged"),
                         [(uuid(1), "derivedProductChanged"), (uuid(2), "derivedProductChanged")])

    def test_an_ambiguous_or_shared_product_is_never_linked(self):
        cards = [{**ART, "id": uuid(1), "name": "Lapse // Lapse", "collector_number": "6"},
                 {**ART, "id": uuid(2), "name": "Lapse // Lapse", "collector_number": "06"},
                 {**ART, "id": uuid(3), "name": "Dawn // Dawn", "collector_number": "7"}]
        products = [product(1, "Lapse Art Card", "6"), product(3, "Dawn Art Card", "7"),
                    product(4, "Dawn Art Card (7/81)", "7")]
        entries, _, _ = self.derive(cards, products)
        self.assertEqual(entries, [])

    def test_checked_in_swift_table_matches_the_checked_in_derivation(self):
        self.assertEqual(derive_module.main([
            "--table", str(REPO / derive_module.DEFAULT_TABLE),
            "--swift-output", str(REPO / derive_module.DEFAULT_SWIFT), "--check"]), 0)


if __name__ == "__main__":
    unittest.main()
