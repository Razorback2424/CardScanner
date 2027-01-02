import json
from pathlib import Path
import sys
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import audit_pokemon_signed_finishes as audit
import certify_pokemon_finish_coverage as coverage


def product(identity, name, number, *lanes):
    return {"productId": identity, "name": name, "number": number, "subtypes": list(lanes)}


def card(name, number, *finishes):
    return {"name": name, "number": number, "checklist": list(finishes)}


def assess(cards, *products, **options):
    by_number = {}
    for item in products:
        by_number.setdefault(coverage.local_number(item["number"]) if item["number"] else "", []).append(item)
    options = {"minimums": {}, "historical": {}, "signed": {}, **options}
    rows, agreed = audit.assess("s", cards, by_number, **options)
    return {row["identity"]: row["reason"] for row in rows}, agreed


class SignedChecklistTests(unittest.TestCase):
    def test_finishes_follow_the_app_projection(self):
        def finishes(flags, *details, **extra):
            return coverage.signed_finishes({"variants": dict.fromkeys(flags, True), "variants_detailed": [
                {"size": "standard", **detail} for detail in details], **extra})

        holo = {"type": "holo"}
        cosmos = {"type": "holo", "foil": "cosmos"}
        logo = {"type": "holo", "stamp": ["set-logo"]}
        staff = {"type": "holo", "stamp": ["staff", "set-logo"]}
        self.assertEqual(finishes(["normal"]), {"normal"})
        self.assertEqual(finishes(["holo"], holo, {"type": "holo", "size": "jumbo", "foil": "mirror"}), {"holo"})
        self.assertEqual(finishes(["holo"], holo, {"type": "reverse", "languages": ["fr"]}), {"holo"})
        # A broad Holo that only summarizes Cosmos objects is dropped, unless a plain holo lane is recorded.
        self.assertEqual(finishes(["holo"], cosmos), {"cosmos"})
        self.assertEqual(finishes(["holo"], cosmos, hasPlainHoloLane=True), {"cosmos", "holo"})
        # Stamps replace the plain finish only when they tell two objects apart.
        self.assertEqual(finishes(["holo"], logo), {"holo"})
        self.assertEqual(finishes(["holo"], logo, staff),
                         {"pokemonStamp|holo|set-logo|", "pokemonStamp|holo|set-logo,staff|"})
        self.assertEqual(finishes(["holo"], holo, logo), {"holo", "pokemonStamp|holo|set-logo|"})

    def test_reader_refuses_a_checklist_that_differs_from_its_cards(self):
        document = {"entries": [{"providerSetID": "s", "displayName": "S"}],
                    "checklistInputs": {"s": {"cards": [
                        {"id": "s-1", "localId": "1", "name": "A", "setID": "s", "variants": {"normal": True}}]}},
                    "checklists": {"s": [{"providerCardID": "s-1", "localID": "1", "name": "A"}]}}
        self.assertEqual(coverage.signed_checklist(document, "s"), ({"s-1": card("A", "1", "normal")}, "S", None))
        document["checklists"]["s"].append({"providerCardID": "s-2", "localID": "2", "name": "B"})
        with self.assertRaisesRegex(ValueError, "differ"):
            coverage.signed_checklist(document, "s")
        with self.assertRaisesRegex(ValueError, "absent"):
            coverage.signed_checklist(document, "other")

    def test_uncovered_sets_are_signed_sets_in_no_ledger(self):
        document = json.loads((coverage.ROOT / coverage.SIGNED_SNAPSHOT).read_bytes())
        found = audit.uncovered_sets(coverage.ROOT, document)
        self.assertNotIn("xya", found)
        certified = coverage.read_json(coverage.ROOT / coverage.SNAPSHOT / "finish-coverage.json")
        self.assertFalse(set(found) & (set(certified["sets"]) | set(certified["printRunSets"])))
        for set_id in found:
            self.assertTrue(coverage.signed_checklist(document, set_id)[0])


class SignedLinkTests(unittest.TestCase):
    def links(self, names, codes=None):
        groups = [{"groupId": 1, "name": "XY Trainer Kit: Latias & Latios", "abbreviation": "PR"},
                  {"groupId": 2, "name": "EX Trainer Kit 1: Latias & Latios", "abbreviation": "PR"},
                  {"groupId": 3, "name": "EX Trainer Kit 2: Plusle & Minun", "abbreviation": "PR"},
                  {"groupId": 4, "name": "ME: 30th Celebration", "abbreviation": "30C"},
                  {"groupId": 5, "name": "ME: 30th Celebration Classic Collection", "abbreviation": "30C"}]
        document = {"entries": [{"providerSetID": key, "displayName": name} for key, name in names.items()],
                    "checklistInputs": {key: {"providerSet": {"abbreviation": {"official": (codes or {}).get(key)}}}
                                        for key in names}}
        return audit.signed_links(groups, document, sorted(names))

    def test_kit_halves_link_by_era_kit_number_and_half_name(self):
        found = self.links({"a": "XY trainer Kit (Latias)", "b": "EX trainer Kit (Latias)",
                            "c": "EX trainer Kit 2 (Minun)", "d": "XY trainer Kit (Minun)"})
        self.assertEqual(found["a"], ([1], "Latias", ["Latios"]))
        self.assertEqual(found["b"], ([2], "Latias", ["Latios"]))
        self.assertEqual(found["c"], ([3], "Minun", ["Plusle"]))
        self.assertEqual(found["d"], ([], "Minun", []))

    def test_an_exact_group_name_beats_a_shared_set_code(self):
        found = self.links({"x": "30th Celebration", "y": "30th Celebration Classic Collection"},
                           {"x": "30C", "y": "30C"})
        self.assertEqual((found["x"][0], found["y"][0]), ([4], [5]))


class ReasonTests(unittest.TestCase):
    def test_card_labels_read_but_printing_labels_do_not(self):
        read = audit.read_title
        self.assertEqual(read(card("Potion", "15"), product(1, "Potion (#15 - Bisharp)", "15/30"), "Bisharp", ["Wigglytuff"]), [])
        self.assertIsNone(read(card("Potion", "15"), product(1, "Potion (#15 - Bisharp)", "15/30"), "Wigglytuff", ["Bisharp"]))
        self.assertEqual(read(card("Dialga", "DP17"), product(1, "Dialga LV.X - DP17", "DP17")), [])
        self.assertEqual(read(card("Mew δ", "3"), product(1, "Mew (Delta Species)", "003/017")), [])
        self.assertEqual(read(card("Xatu", "059"), product(1, "Xatu - 059 (Prerelease) [Staff]", "059")), ["Staff", "Prerelease"])
        self.assertIsNone(read(card("Xatu", "059"), product(1, "Natu - 059", "059")))
        # The title's own position contradicts the number field, so neither card may claim it.
        self.assertIsNone(read(card("Lightning Energy", "2"), product(1, "Lightning Energy (#3)", "2/30")))
        # A Holo label is only believed next to a Holofoil lane.
        self.assertEqual(read(card("Latias", "30"), product(1, "Latias (#30 Holo)", "30/30", "Normal")), ["Holo"])

    def test_title_label_needs_the_sold_lane_to_agree(self):
        cards = {"s-5": card("Water Energy", "5", "normal"), "s-30": card("Latias", "30", "normal")}
        reasons, agreed = assess(cards, product(1, "Water Energy (#5)", "5/30", "Normal"),
                                 product(2, "Latias (#30 Holo)", "30/30", "Holofoil"))
        self.assertEqual((reasons, agreed), ({"s-5": "titleLabel", "s-30": "normalPlaceholder"}, 0))

    def test_agreeing_cards_open_no_row_and_keep_extra_printings_visible(self):
        cards = {"s-8": card("Mew", "8", "normal")}
        reasons, agreed = assess(cards, product(1, "Mew", "8", "Normal"), product(2, "Mew (Glossy Finish)", "8", "Normal"))
        self.assertEqual((reasons, agreed), ({"s/market:product:2": "unlistedPrinting"}, 1))

    def test_stamp_labels_must_account_for_every_finish(self):
        logo, staff = "pokemonStamp|holo|set-logo|", "pokemonStamp|holo|set-logo,staff|"
        cards = {"s-59": card("Xatu", "059", logo, staff)}
        prerelease = product(1, "Xatu - 059 (Prerelease)", "059", "Holofoil")
        both = assess(cards, prerelease, product(2, "Xatu - 059 (Prerelease) [Staff]", "059", "Holofoil"))
        self.assertEqual(both, ({"s-59": "stampLabel"}, 0))
        self.assertEqual(assess(cards, prerelease), ({"s-59": "stampBindingNeeded"}, 0))
        plain = {"s-59": card("Xatu", "059", "normal")}
        self.assertEqual(assess(plain, prerelease), ({"s-59": "labelledPrintingOnly"}, 0))

    def test_missing_lanes_and_other_totals_are_named_without_a_finish_claim(self):
        cards = {"s-5": card("Totodile", "5", "holo")}
        self.assertEqual(assess(cards, product(1, "Totodile - 5/12", "005/012")), ({"s-5": "noPriceLane"}, 0))
        self.assertEqual(assess(cards, product(1, "Totodile", "5/99", "Holofoil"), official_count=12),
                         ({"s-5": "printedNumberDiffers"}, 0))
        self.assertEqual(assess(cards), ({"s-5": "unmatchedMarket"}, 0))

    def test_review_flags_stay_open_even_when_the_market_agrees(self):
        history = {"s-5": {"minimum": ["holo"], "normalNeedsReview": True}}
        reasons, agreed = assess({"s-5": card("Totodile", "5", "normal")}, product(1, "Totodile", "5", "Holofoil"),
                                 historical=history)
        self.assertEqual((reasons, agreed), ({"s-5": "normalNeedsReview"}, 0))

    def test_sibling_deck_and_bound_products_belong_to_other_ledgers(self):
        cards, other = {"s-1": card("Bagon", "1", "normal")}, {"o-1": card("Electrike", "1", "normal")}
        items = [product(1, "Bagon", "1/10", "Normal"), product(2, "Electrike", "1/10", "Normal"),
                 product(3, "Switch (Latios)", "4/10", "Normal"), product(4, "Kabuto [W Stamped]", "50/62", "Normal")]
        signed = assess(cards, *items, half="Latias", others=["Latios"], sibling_cards={"Latios": other},
                        bound_elsewhere={4})
        self.assertEqual(signed, ({}, 1))
        unsigned = assess(cards, *items[:2], half="Latias", others=["Latios"])
        self.assertEqual(unsigned, ({"s/market:product:2": "unmatchedMarketProduct"}, 1))

    def test_only_sets_without_other_reasons_close(self):
        sets = {"a": {"reasons": {}, "cards": 2}, "b": {"reasons": {"titleLabel": 1}, "cards": 3},
                "c": {"reasons": {"titleLabel": 1, "noPriceLane": 1}, "cards": 4}}
        self.assertEqual(audit.closing(sets, ()), (["a"], 2))
        self.assertEqual(audit.closing(sets, ("titleLabel",)), (["a", "b"], 5))


if __name__ == "__main__":
    unittest.main()
