import json
from pathlib import Path
import tempfile
import unittest

from test_build_magic_catalog import capture, uuid
import derive_magic_marketplace_products as derive_module
from reconcile_magic_catalog import read_derived_table, reconcile

REPO = Path(__file__).resolve().parents[2]
ART = {"object": "card", "set": "aabc", "lang": "en", "digital": False, "games": ["paper"],
       "finishes": ["nonfoil"], "layout": "art_series"}
TOKEN = {**ART, "set": "tabc", "layout": "token"}
DIRECTORY = [
    {"object": "set", "id": uuid(100), "code": "abc", "name": "Set ABC", "tcgplayer_id": 20},
    {"object": "set", "id": uuid(101), "code": "aabc", "name": "Set ABC Art Series", "parent_set_code": "abc"},
    {"object": "set", "id": uuid(102), "code": "tabc", "name": "Set ABC Tokens", "set_type": "token",
     "parent_set_code": "abc", "tcgplayer_id": 23},
]
GROUPS = {20: {"name": "Set ABC"}, 21: {"name": "Art Series: Set ABC"},
          22: {"name": "Art Series: Other"}, 23: {"name": "Set ABC Tokens"}}


def product(pid, name, number, group=21):
    return {"productId": pid, "name": name, "groupId": group,
            "extendedData": [{"name": "Number", "value": number}]}


def token(identity, name, number, **fields):
    return {**TOKEN, "id": uuid(identity), "name": name, "collector_number": number, **fields}


PAIR = product(10, "Treasure (006) // Emblem - Elspeth Double-Sided Token", "6 // 7", group=20)
FACES = [token(1, "Treasure", "6", finishes=["nonfoil", "foil"]),
         token(2, "Elspeth Emblem", "7", layout="emblem")]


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

    def test_token_faces_share_one_product_in_the_parent_or_token_group(self):
        for group in (20, 23):
            with self.subTest(group=group):
                entries, pending, drifted = self.derive(FACES, [{**PAIR, "groupId": group}])
                self.assertEqual([(e["printing"], e["pairedPrinting"], e["productID"], e["finish"]) for e in entries],
                                 [(uuid(1), uuid(2), 10, "nonfoil"), (uuid(2), uuid(1), 10, "nonfoil")])
                self.assertEqual(pending, [])
                self.assertCountEqual([(row["identity"], row["reason"]) for row in drifted],
                                      [(uuid(1), "derivedProductChanged"), (uuid(2), "derivedProductChanged")])

    def test_neither_face_links_if_the_other_face_or_its_number_is_unproven(self):
        for cards, listing in [
            (FACES[:1], PAIR),
            ([*FACES, token(3, "Elspeth Emblem", "07", layout="emblem")], PAIR),
            ([FACES[0], {**FACES[1], "set": "abc"}], PAIR),
            ([FACES[0], {**FACES[1], "lang": "ja"}], PAIR),
            ([FACES[0], {**FACES[1], "games": ["arena"]}], PAIR),
            ([FACES[0], {**FACES[1], "oversized": True}], PAIR),
            ([FACES[0], {**FACES[1], "tcgplayer_id": 99}], PAIR),
            ([FACES[0], {**FACES[1], "finishes": ["foil"]}], PAIR),
            ([*FACES, token(3, "Other", "10", tcgplayer_id=10)], PAIR),
            (FACES, {**PAIR, "groupId": 22}),
            (FACES, {**PAIR, "extendedData": []}),
            (FACES, product(10, PAIR["name"], "6", group=20)),
            (FACES, product(10, PAIR["name"], "7 // 6", group=20)),
            (FACES, product(10, PAIR["name"], "6 // 7a", group=20)),
            (FACES, {**PAIR, "name": PAIR["name"].replace("(006)", "(008)")}),
            (FACES, {**PAIR, "name": PAIR["name"] + " (Surge Foil)"}),
        ]:
            with self.subTest(cards=cards, listing=listing):
                entries, _, _ = self.derive(cards, [listing])
                self.assertEqual(entries, [])

    def test_competing_products_include_single_face_and_partially_numbered_listings(self):
        for alternative in [
            product(11, "Treasure // Dog Double-Sided Token", "6 // 8", group=23),
            product(11, "Treasure Token", "6", group=23),
            product(11, "Dog // Treasure Double-Sided Token", "8", group=23),
        ]:
            with self.subTest(alternative=alternative):
                entries, pending, _ = self.derive(FACES, [PAIR, alternative])
                self.assertEqual(entries, [])
                review = next(row["evidence"] for row in pending if row["identity"] == uuid(1))
                self.assertEqual(review["tokenPairReview"], "competingProducts")
                self.assertEqual([row["productID"] for row in review["candidateProducts"]], [10, 11])

    def test_replay_reopens_both_faces_when_an_alternative_is_added(self):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp) / "source"
            capture(source, DIRECTORY, FACES)
            entries = derive_module.derive(source, GROUPS, {10: PAIR})
            alternative = product(11, "Treasure // Dog Double-Sided Token", "6 // 8", group=23)
            pending, _ = reconcile(source, GROUPS, {10: PAIR, 11: alternative},
                                   {entry["printing"]: entry for entry in entries})
        self.assertCountEqual([(row["identity"], row["reason"]) for row in pending],
                              [(uuid(1), "derivedProductChanged"), (uuid(2), "derivedProductChanged")])

    def test_table_rejects_every_sharing_shape_except_a_reciprocal_token_pair(self):
        pair, _, _ = self.derive(FACES, [PAIR])
        first, second = pair
        art = {**first, "rule": "artSeries"}
        art.pop("pairedPrinting")
        other_art = {**art, "printing": uuid(3)}
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "products.json"
            path.write_text(json.dumps({"entries": pair}))
            self.assertEqual(read_derived_table(path)["entries"], pair)
            for malformed in ([first], [first, art], [first, {**second, "pairedPrinting": uuid(3)}],
                              [first, {**second, "groupID": 99}], [first, {**second, "set": "xyz"}],
                              [first, second, other_art], [art, other_art]):
                path.write_text(json.dumps({"entries": malformed}))
                with self.assertRaises(ValueError):
                    read_derived_table(path)

    def test_checked_in_swift_table_matches_the_checked_in_derivation(self):
        self.assertEqual(derive_module.main([
            "--table", str(REPO / derive_module.DEFAULT_TABLE),
            "--swift-output", str(REPO / derive_module.DEFAULT_SWIFT), "--check"]), 0)


if __name__ == "__main__":
    unittest.main()
