import unittest

from replay_pokemon_print_runs import (
    BASE_SET, EDITION_LANES, PRODUCT_EVIDENCE, checklist_removals, match_product, replay, reviewed_product,
    side_print_lane, side_prints, unpriced_finishes,
)
import json
from pathlib import Path
import tempfile


class FakeMarket:
    def __init__(self, groups):
        self.groups = [{"groupId": group, "name": name} for group, (name, _) in groups.items()]
        self.by_group = {group: products for group, (_, products) in groups.items()}

    def products(self, group):
        found = {}
        for product in self.by_group[group]:
            found.setdefault(product["number"].split("/")[0].lstrip("0"), []).append(product)
        return found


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

    def test_unpriced_finishes_need_high_confidence_evidence_and_a_known_run(self):
        rule = {"set": "neo4", "finish": "holo", "printRuns": ["firstEdition"], "cards": ["neo4-109"],
                "evidence": "e", "sources": ["s"], "approval": "a", "confidence": "high"}
        self.assertEqual(unpriced_finishes({"unpricedFinishes": [rule]}), {("neo4", "neo4-109", "firstEdition"): {"holo"}})
        for broken in ({**rule, "confidence": "medium"}, {**rule, "approval": ""}, {**rule, "cards": ["neo3-1"]},
                       {**rule, "printRuns": ["shadowless"]}, {**rule, "finish": ""}):
            with self.assertRaises(ValueError):
                unpriced_finishes({"unpricedFinishes": [broken]})
        self.assertEqual(checklist_removals({"checklistRemovals": [
            {**rule, "set": "base1", "cards": ["base1-8"], "printRuns": ["shadowless"]}]}),
            {("base1", "base1-8", "shadowless"): {"holo"}})

    def replay_one(self, slots, products, reviewed):
        """One two-edition set, sample-1 in its own group 10 and side products in group 20."""
        with tempfile.TemporaryDirectory() as temp:
            snapshot = Path(temp)
            entries = []
            for run in ("firstEdition", "unlimited"):
                entries.append({"providerID": "sample", "resource": f"sets/{run}.json", "officialCount": 9,
                                "set": {"catalogID": {"pokemonPrintRun": run}}})
                (snapshot / "sets").mkdir(exist_ok=True)
                (snapshot / f"sets/{run}.json").write_text(json.dumps([
                    {"providerID": "sample-1", "collectorNumber": "1", "name": "Example", "masterSetVariant": {"id": finish},
                     "setID": {"game": "pokemon", "providerID": "sample", "pokemonPrintRun": run}}
                    for finish in slots[run]]))
            (snapshot / "manifest.json").write_text(json.dumps({"entries": entries}))
            market = FakeMarket({10: ("Sample", products), 20: ("WoTC Promo", reviewed.pop("side products", []))})
            original = [{"set": "sample", "identity": "set:sample", "reason": "multiplePrintRuns", "evidence": {"groupID": 10}}]
            return replay(snapshot, market, original, **reviewed)

    def test_unpriced_and_side_print_finishes_complete_an_edition_only_with_reviewed_evidence(self):
        own = {"productId": 1, "name": "Example", "number": "1/9", "subtypes": ["Unlimited Holofoil"]}
        stamp = "pokemonStamp|holo|pre-release|"
        side = {"productId": 2, "name": "Example (Prerelease)", "number": "1/9", "subtypes": ["Holofoil"]}
        slots = {"firstEdition": ["holo", stamp], "unlimited": ["holo", stamp]}
        sides = {("sample", "sample-1", None): [{"finish": stamp, "lane": "Holofoil", "product":
                 {"group": 20, "id": 2, "title": "Example (Prerelease)", "number": "1/9"}}]}
        unpriced = {("sample", "sample-1", "firstEdition"): {"holo"}}
        _, pending = self.replay_one(slots, [own], {"sides": sides, "side products": [side]})
        self.assertEqual([row["identity"] for row in pending], ["sample-1"], "1st Edition Holo is unpriced")
        report, pending = self.replay_one(slots, [own], {"sides": sides, "unpriced": unpriced, "side products": [side]})
        self.assertEqual(pending, [])
        card = report["sample"]["printRuns"]["firstEdition"]["cards"]["sample-1"]
        self.assertEqual((card["required"], card["unpriced"]), (["holo", stamp], ["holo"]))
        sold = dict(own, subtypes=["1st Edition Holofoil", "Unlimited Holofoil"])
        report, pending = self.replay_one(slots, [sold], {"sides": sides, "unpriced": unpriced, "side products": [side]})
        self.assertEqual(pending, [])
        self.assertNotIn("unpriced", report["sample"]["printRuns"]["firstEdition"]["cards"]["sample-1"],
                         "A priced lane replaces the unpriced research")
        with self.assertRaisesRegex(ValueError, "unpriced finishes no longer match"):
            self.replay_one(slots, [own], {"sides": sides, "unpriced": {("sample", "sample-1", None): {"cosmos"}},
                                           "side products": [side]})

    def test_a_card_outside_its_own_group_needs_every_finish_reviewed_or_removed(self):
        side = {"productId": 2, "name": "Example - 1/9 (Deck)", "number": "1/9", "subtypes": ["1st Edition Holofoil"]}
        slots = {"firstEdition": ["holo"], "unlimited": ["holo"]}
        sides = {("sample", "sample-1", "firstEdition"): [{"finish": "holo", "lane": "1st Edition Holofoil", "product":
                 {"group": 20, "id": 2, "title": "Example - 1/9 (Deck)", "number": "1/9"}}]}
        _, pending = self.replay_one(slots, [], {"sides": sides, "side products": [side]})
        self.assertEqual(len(pending), 1, "The Unlimited holo still has no evidence")
        removals = {("sample", "sample-1", "unlimited"): {"holo"}}
        report, pending = self.replay_one(slots, [], {"sides": sides, "removals": removals, "side products": [side]})
        self.assertEqual(pending, [])
        self.assertEqual(report["sample"]["printRuns"]["unlimited"]["cards"]["sample-1"]["required"], [])

    def test_a_reviewed_error_variant_adds_its_slot_only_while_its_product_sells_the_lane(self):
        own = {"productId": 1, "name": "Example", "number": "1/9", "subtypes": ["1st Edition", "Unlimited"]}
        variant = {"productId": 3, "name": "Example (Red Cheeks)", "number": "1/9", "subtypes": ["1st Edition"]}
        red = "pokemonStamp|normal|red-cheeks|"
        rule = {"finish": red, "lane": "1st Edition", "addsSlot": True, "confidence": "high",
                "product": {"group": 10, "id": 3, "title": "Example (Red Cheeks)", "number": "1/9"}}
        slots = {"firstEdition": ["normal"], "unlimited": ["normal"]}
        sides = {("sample", "sample-1", "firstEdition"): [rule]}
        _, pending = self.replay_one(slots, [own, variant], {})
        self.assertEqual([row["identity"] for row in pending], ["set:sample"], "Without review product 3 is unresolved")
        report, pending = self.replay_one(slots, [own, variant], {"sides": sides})
        self.assertEqual(pending, [])
        card = report["sample"]["printRuns"]["firstEdition"]["cards"]["sample-1"]
        self.assertEqual((card["required"], card["added"]), (["normal", red], [red]))
        self.assertNotIn("added", report["sample"]["printRuns"]["unlimited"]["cards"]["sample-1"])
        report, _ = self.replay_one(slots, [own, dict(variant, subtypes=["Unlimited"])], {"sides": sides})
        self.assertEqual(report["sample"]["printRuns"]["firstEdition"]["cards"]["sample-1"]["required"], ["normal"],
                         "A variant whose lane is gone adds nothing")
        base = {"set": "base1", "identity": "base1-58", "printRuns": ["firstEdition"], "evidence": "e", "sources": ["s"],
                "approval": "a", **rule}
        self.assertEqual(len(side_prints({"sidePrintProducts": [base]})[("base1", "base1-58", "firstEdition")]), 1)
        with self.assertRaises(ValueError):
            side_prints({"sidePrintProducts": [dict(base, confidence="medium")]})
