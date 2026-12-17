import unittest

from replay_pokemon_print_runs import (
    BASE_SET, EDITION_LANES, PRODUCT_EVIDENCE, checklist_removals, match_product, reviewed_product,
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
        self.assertEqual(checklist_removals({"checklistRemovals": [rule]}), {("base3", "base3-1"): {"galaxy"}})
        for broken in ({**rule, "approval": ""}, {**rule, "sources": []}, {**rule, "cards": ["base2-1"]}):
            with self.assertRaises(ValueError):
                checklist_removals({"checklistRemovals": [broken]})

    def test_fossil_galaxy_removal_spares_kabuto_and_the_real_cosmos_slots(self):
        removals = checklist_removals(json.loads(PRODUCT_EVIDENCE.read_bytes()))
        fossil = {card for (set_id, card), finishes in removals.items() if set_id == "base3" and "galaxy" in finishes}
        self.assertEqual(len(fossil), 61)
        self.assertNotIn("base3-50", fossil)
        self.assertTrue(all(finishes == {"galaxy"} for finishes in removals.values()))
