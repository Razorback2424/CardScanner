import unittest

from replay_pokemon_print_runs import (
    BASE_SET, EDITION_LANES, PRODUCT_EVIDENCE, checklist_removals, match_product, reviewed_product, side_print_lane,
    side_prints,
)
import json


class PokemonPrintRunReplayTests(unittest.TestCase):
    def test_same_title_requires_its_printed_number_and_denominator(self):
        card = {"name": "Magnemite", "number": "26"}
        self.assertTrue(match_product(card, {"name": "Magnemite (26)", "number": "026/075"}, 75))
        self.assertFalse(match_product(card, {"name": "Magnemite (26)", "number": "026/076"}, 75))
        self.assertFalse(match_product(card, {"name": "Magnemite (26)", "number": "26"}, 75))
        self.assertFalse(match_product(card, {"name": "Magnemite (7)", "number": "26/75"}, 75))

    def test_missing_denominator_acceptance_is_bound_to_exact_product_and_group(self):
        card = {"name": "Magnemite", "number": "26"}
        market = {"productId": 87065, "name": "Magnemite (26)", "number": "26"}
        review = {"name": "Magnemite", "printed": "26/75", "product":
                  {"group": 1434, "id": 87065, "title": "Magnemite (26)", "number": "26"}}
        self.assertTrue(reviewed_product(card, market, 75, 1434, review))
        self.assertFalse(reviewed_product(card, market, 75, 1396, review))
        self.assertFalse(reviewed_product(card, {**market, "productId": 999}, 75, 1434, review))

    def test_shadowless_market_lanes_only_apply_inside_the_base_set_shadowless_group(self):
        self.assertNotIn("shadowless", EDITION_LANES)
        self.assertEqual(BASE_SET["shadowless"], (1663, "Base Set (Shadowless)", EDITION_LANES["unlimited"]))
        self.assertNotIn("Unlimited Holofoil", BASE_SET["unlimited"][2])

    def test_reviewed_checklist_removals_need_evidence_and_stay_inside_their_set(self):
        rule = {"set": "base3", "finish": "galaxy", "cards": ["base3-1"], "evidence": "never printed",
                "sources": ["https://example.invalid"], "approval": "owner"}
        self.assertEqual(checklist_removals({"checklistRemovals": [rule]}), {("base3", "base3-1", None): {"galaxy"}})
        scoped = {**rule, "printRuns": ["firstEdition"]}
        self.assertEqual(checklist_removals({"checklistRemovals": [scoped]}),
                         {("base3", "base3-1", "firstEdition"): {"galaxy"}})
        for broken in ({**rule, "approval": ""}, {**rule, "sources": []}, {**rule, "cards": ["base2-1"]},
                       {**rule, "printRuns": ["shadowless"]}, {**rule, "printRuns": []}):
            with self.assertRaises(ValueError):
                checklist_removals({"checklistRemovals": [broken]})

    def test_fossil_galaxy_removal_spares_kabuto_and_the_real_cosmos_slots(self):
        removals = checklist_removals(json.loads(PRODUCT_EVIDENCE.read_bytes()))
        fossil = {card for (set_id, card, run), finishes in removals.items()
                  if set_id == "base3" and run is None and "galaxy" in finishes}
        self.assertEqual(len(fossil), 61)
        self.assertNotIn("base3-50", fossil)
        self.assertEqual(removals[("base3", "base3-50", "firstEdition")], {"pokemonStamp|normal|wotc|"})
        self.assertNotIn(("base3", "base3-50", "unlimited"), removals)

    def test_w_stamped_kabuto_is_an_unlimited_wotc_promo_product(self):
        sides = side_prints(json.loads(PRODUCT_EVIDENCE.read_bytes()))
        rule, = sides[("base3", "base3-50", "unlimited")]
        self.assertEqual((rule["product"]["group"], rule["product"]["id"], rule["lane"]), (1418, 123631, "Normal"))

    def test_side_print_lane_needs_the_exact_listed_product_title_number_and_lane(self):
        rule = {"finish": "pokemonStamp|normal|wotc|", "lane": "Normal",
                "product": {"group": 1418, "id": 123631, "title": "Kabuto [W Stamped]", "number": "50/62"}}
        listed = {"productId": 123631, "name": "Kabuto [W Stamped]", "number": "50/62", "subtypes": ["Normal"]}
        self.assertEqual(side_print_lane(rule, {"50": [listed]}), (123631, "Normal", "pokemonStamp|normal|wotc|"))
        for changed in ({"name": "Kabuto"}, {"number": "50"}, {"subtypes": ["Holofoil"]}, {"productId": 1}):
            self.assertIsNone(side_print_lane(rule, {"50": [{**listed, **changed}]}), changed)
        self.assertIsNone(side_print_lane(rule, {"50": [listed, listed]}))

    def test_one_product_may_witness_several_finishes_but_never_one_finish_twice(self):
        rule = {"set": "base3", "identity": "base3-1", "printRuns": ["firstEdition"], "finish": "cosmos",
                "lane": "1st Edition Holofoil", "evidence": "e", "sources": ["s"], "approval": "a",
                "product": {"group": 1418, "id": 154998, "title": "Aerodactyl (Prerelease)", "number": "01/62"}}
        both = side_prints({"sidePrintProducts": [rule, {**rule, "finish": "starlight"}]})
        self.assertEqual([r["finish"] for r in both[("base3", "base3-1", "firstEdition")]], ["cosmos", "starlight"])
        with self.assertRaises(ValueError):
            side_prints({"sidePrintProducts": [rule, rule]})
