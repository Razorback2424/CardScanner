from dataclasses import replace
from io import StringIO
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from reconcile_pokemon_stamp_side_prints import (RULES, Slot, approved_corrections, open_slots, product_index,
                                                 reconcile, validate_policy)


POLICY = json.loads(RULES.read_bytes())


def product(id, group, name, number, *lanes, number_source="marketField"):
    return {"productID": id, "groupID": group, "name": name, "number": number,
            "lanes": dict.fromkeys(lanes), "numberSource": number_source, "singleCardCandidate": True}


def run(slots, *products, capture="capture-a", previous=None, groups=None, mappings=None, corrections=None):
    group_lanes = {}
    for item in products:
        group_lanes.setdefault(item["groupID"], set()).update(item["lanes"])
    return reconcile({slot.identity: slot for slot in slots},
                     product_index({item["productID"]: item for item in products}),
                     POLICY, capture, previous or {}, groups or {}, mappings=mappings, group_lanes=group_lanes,
                     finish_corrections=corrections)


class StampSidePrintTests(unittest.TestCase):
    def test_world_deck_requires_player_year_number_and_normal_lane(self):
        slot = Slot("hgss1", "hgss1-104", "104/123", "Pokémon’s Energy",
                    "pokemonStamp|holo|ross-cawthorn|", release_year=2010)
        products = [
            product(1, 2282, "Pokemon's Energy - 2011 (Ross Cawthon)", "0104/999", "Normal"),
            product(2, 2282, "Pokemon's Energy - 2011 (David Cohen)", "104/123", "Normal"),
            product(3, 2282, "Pokemon's Energy - 2011 (Ross Cawthon)", "14/123", "Normal"),
            product(4, 2374, "Pokemon's Energy - 2011 (Ross Cawthon)", "104/123", "Normal"),
            product(5, 2282, "Pokemon's Energy - 2011 (Ross Cawthon)", "104/123", "Normal",
                    number_source="marketTitle"),
        ]
        result = run([slot], *products)[slot.identity]
        self.assertEqual(result["physicalFinish"], "holo")
        self.assertEqual(result["binding"]["productId"], 1)
        self.assertEqual(result["binding"]["lane"], "Normal")
        self.assertEqual(result["binding"]["captureID"], "capture-a")
        self.assertEqual(result["binding"]["laneOverride"]["source"], "https://tcgcsv.com/tcgplayer/3/2282/prices")
        unexpected_lane = product(6, 2282, "Other World Deck Card", "14", "Holofoil")
        self.assertEqual(run([slot], *products, unexpected_lane)[slot.identity]["reason"], "laneOverrideRequired")

    def test_eb_apac_and_original_both_qualify(self):
        slot = Slot("swsh2", "swsh2-22", "22", "Flapple", "pokemonStamp|holo|eb-games|")
        result = run([slot],
                     product(1, 2374, "Flapple - 022/192 (EB Games Exclusive)", "022/192", "Holofoil"),
                     product(2, 2374, "Flapple - 022/192 (EB Games Exclusive APAC)", "022/192", "Holofoil"),
                     product(3, 2374, "Flapple - 022/192 (Gamestop Exclusive)", "022/192", "Holofoil"))[slot.identity]
        self.assertEqual(result["reason"], "ruleAmbiguous")
        self.assertEqual([row["productId"] for row in result["candidates"]], [1, 2])

    def test_retailer_spellings_follow_slot_lane_and_exclude_metal_cards(self):
        for stamp, spec in POLICY["retailerTags"].items():
            slot = Slot("sv03", "sv03-130", "130", "Umbreon", f"pokemonStamp|reverse|{stamp}|")
            tags = [f"({store} {suffix})".replace(" )", ")") for store in spec["stores"] for suffix in spec["suffixes"]]
            tags += [tag.upper().replace(" ", "") for tag in tags]
            for tag in tags:
                with self.subTest(tag=tag):
                    match = product(1, 2374, f"Umbreon - 130/197 {tag}", "130/197", "Reverse Holofoil")
                    wrong_lane = product(2, 2374, f"Umbreon - 130/197 {tag}", "130/197", "Holofoil")
                    metal = product(3, 2374, "Umbreon (GameStop Metal Card)", "130/197", "Reverse Holofoil")
                    self.assertEqual(run([slot], match, wrong_lane, metal)[slot.identity]["binding"]["productId"], 1)

    def test_dp_championship_groups_normalize_tags_and_preserve_staff_identity(self):
        slot = Slot("dp1", "dp1-52", "52", "Luxio", "pokemonStamp|normal|state-championships|")
        first = product(1, 1539, "Luxio - 52/130 (State Championship Promo)", "52/130", "Normal")
        staff = product(2, 1539, "Luxio - 52/130 (State Championships) [Staff]", "52/130", "Normal")
        old_group = product(3, 1423, "Luxio - 52/130 (State Championships)", "52/130", "Normal")
        wrong_lane = product(4, 1539, "Luxio - 52/130 (State Championships)", "52/130", "Holofoil")
        self.assertEqual(run([slot], first, staff, wrong_lane)[slot.identity]["binding"]["productId"], 1)
        self.assertEqual(run([slot], first, old_group)[slot.identity]["reason"], "ruleAmbiguous")

    def test_league_ignores_staff_and_prerelease_searches_other_promos(self):
        league = Slot("hgss2", "hgss2-58", "58", "Poliwag", "league")
        prerelease = Slot("dp6", "dp6-130", "130", "Buck's Training", "pokemonStamp|normal|pre-release|")
        regular = product(1, 1539, "Poliwag - 58/95 (League Promo)", "58/95", "Reverse Holofoil")
        staff = product(2, 1539, "Poliwag - 58/95 (League Promo) [Staff]", "58/95", "Reverse Holofoil")
        other_promos = product(3, 2374, "Buck's Training - 130/146 (Prerelease)", "130", "Normal")
        result = run([league, prerelease], regular, staff, other_promos)
        self.assertEqual(result[league.identity]["binding"]["productId"], 1)
        self.assertEqual(result[prerelease.identity]["binding"]["productId"], 3)

    def test_prerelease_staff_cannot_take_non_staff_lane(self):
        slot = Slot("col1", "col1-33", "33", "Snorlax", "pokemonStamp|normal|staff|")
        result = run([slot],
                     product(1, 1423, "Snorlax - 33/95 (Prerelease)", "33/95", "Normal"),
                     product(2, 1423, "Snorlax - 33/95 ( Prerelease) [Staff]", "33/95"))[slot.identity]
        self.assertEqual(result["reason"], "ruleNoProduct")
        self.assertEqual(result["existence"]["productId"], 2)
        self.assertIsNone(result["existence"]["lane"])

    def test_deck_rule_keeps_scope_and_reopens_changed_product(self):
        title = "Delphox - 13/124 (XY Fates Collide)"
        slot = Slot("xy10", "xy10-13", "13", "Delphox", "normal", (title,), checklist_holo=True)
        original = product(1, 1840, title, "13/124", "Normal")
        first = run([slot], original)
        same = run([slot], original, capture="capture-b", previous=first)[slot.identity]
        self.assertEqual(same["binding"]["captureID"], "capture-b")
        replacement = product(2, 1840, "Delphox - 13/124 (Deck Exclusive)", "013/124", "Normal")
        second = run([slot], replacement, capture="capture-b", previous=first)
        self.assertEqual(second[slot.identity]["reason"], "ruleChanged")
        self.assertEqual(second[slot.identity]["previousBinding"]["productId"], 1)
        self.assertEqual(second[slot.identity]["candidates"][0]["productId"], 2)
        self.assertEqual(run([slot], replacement, previous=second)[slot.identity]["reason"], "ruleChanged")
        self.assertEqual(run([slot], previous=second)[slot.identity]["reason"], "ruleNoProduct")

    def test_deck_tiebreaker_uses_number_field_total_only_on_ties(self):
        title = "Charizard - 3/70 (Deck Exclusive)"
        slot = Slot("lc", "lc-3", "3", "Charizard", "normal", (title,), checklist_holo=True, printed_total=110)
        first = product(1, 1840, title, "3/110", "Normal")
        second = product(2, 1840, "Charizard - 3/110 (Deck Exclusive)", "3/70", "Normal")
        unknown = product(3, 1840, title, "3", "Normal")
        self.assertEqual(run([slot], first, second)[slot.identity]["binding"]["productId"], 1)
        self.assertEqual(run([slot], first, unknown)[slot.identity]["binding"]["productId"], 1)
        self.assertEqual(run([slot], second, unknown)[slot.identity]["reason"], "ruleAmbiguous")
        self.assertEqual(run([slot], unknown)[slot.identity]["binding"]["productId"], 3)

    def test_cosmos_candidates_must_pass_lane_and_stamped_twin_is_ambiguous(self):
        slot = Slot("dp1", "dp1-22", "22", "Example", "cosmos")
        plain = product(1, 1840, "Example - 022/100 (Reverse Cosmos Holo)", "22/100", "Reverse Holofoil")
        wrong_lane = product(2, 2374, "Example - 22/100 (Reverse Cosmos Holo)", "22/100", "Holofoil")
        stamped = product(3, 2374, "Example - 022/100 (Reverse Cosmos Holo) [Winner]", "22/100", "Reverse Holofoil")
        self.assertEqual(run([slot], plain, wrong_lane)[slot.identity]["reason"], "laneOverrideRequired")
        self.assertEqual(run([slot], plain, stamped)[slot.identity]["reason"], "ruleAmbiguous")
        self.assertEqual(run([slot], stamped)[slot.identity]["reason"], "ruleNoProduct")

    def test_r8_uses_linked_group_and_preserves_cross_group_ambiguity(self):
        slot = Slot("sve", "sve-001", "001", "Grass Energy", "cosmos")
        base = product(517177, 24382, "Basic Grass Energy (Cosmos Holo)", "001", "Holofoil")
        side = product(2, 2374, "Basic Grass Energy (Cosmos Holo)", "1/16", "Holofoil")
        self.assertEqual(run([slot], base)[slot.identity]["reason"], "ruleNoProduct")
        self.assertEqual(run([slot], base, groups={"sve": {24382}})[slot.identity]["binding"]["productId"], 517177)
        self.assertEqual(run([slot], base, side, groups={"sve": {24382}})[slot.identity]["reason"], "ruleAmbiguous")

    def test_explicit_mapping_needs_both_override_fields_and_exact_candidate(self):
        slot = Slot("sv02", "sv02-012", "012", "Sprigatito", "pokemonStamp|normal|horizons|")
        captured = product(602874, 2374, "Sprigatito (Horizons Stamp)", "012", "Reverse Holofoil")
        row = {"productId": 602874, "groupId": 2374, "providerLane": "Reverse Holofoil",
               "expectedTitle": captured["name"],
               "laneOverride": {"lane": "Reverse Holofoil", "reason": "Provider bucket", "source": ""}}
        self.assertEqual(run([slot], captured, mappings={slot.identity: row})[slot.identity]["reason"],
                         "laneOverrideRequired")
        row["laneOverride"]["source"] = "https://tcgcsv.com/tcgplayer/3/2374/prices"
        row["laneOverride"]["lane"] = "Holofoil"
        self.assertEqual(run([slot], captured, mappings={slot.identity: row})[slot.identity]["reason"],
                         "laneOverrideRequired")
        row["laneOverride"]["lane"] = "Reverse Holofoil"
        accepted = run([slot], captured, mappings={slot.identity: row})[slot.identity]
        self.assertEqual(accepted["binding"]["laneOverride"], row["laneOverride"])
        self.assertEqual(accepted["physicalFinish"], "normal")

    def test_approved_finish_correction_replaces_slot_finish_and_checks_captured_binding(self):
        slot = Slot("g1", "g1-28a", "28a", "Jolteon-EX", "normal")
        captured = product(131697, 1938, "Jolteon EX - 28a/83", "028a/083", "Holofoil")
        row = {"cardID": slot.card_id, "name": slot.name, "slot": slot.variant, "fromFinish": "normal",
               "toFinish": "holo", "correctedVariantID": "holo", "groupId": 1938,
               "productId": captured["productID"], "matchedTitle": captured["name"], "capturedLanes": ["Holofoil"],
               "sources": ["https://bulbapedia.bulbagarden.net/wiki/Yellow_A_Alternate_cards_(TCG)"]}
        decision = {"version": 1, "approval": {"approvedBy": "Reviewer", "approvedAt": "2026-12-12T00:00:00Z",
                                               "approvalText": "Approved"}, "entries": [row]}
        slots = {slot.identity: slot}
        corrections = approved_corrections(decision, slots, {})
        first = run([slot], captured, corrections=corrections)
        self.assertEqual(first[slot.identity]["physicalFinish"], "holo")
        self.assertEqual(first[slot.identity]["finishCorrection"]["slot"], "normal")
        self.assertEqual(first[slot.identity]["binding"]["productId"], 131697)
        self.assertNotIn("laneOverride", first[slot.identity]["binding"])
        changed = {**captured, "name": "Jolteon EX - 28a/83 (Alternate Art)"}
        result = run([slot], changed, previous=first, corrections=corrections)[slot.identity]
        self.assertEqual(result["reason"], "ruleChanged")
        with self.assertRaisesRegex(ValueError, "collides"):
            approved_corrections(decision, slots, {("g1", "28A", "jolteon ex"): {"g1-28a": {"holo"}}})

    def test_prize_pack_uses_expected_lane_and_refuses_two_products_in_that_lane(self):
        slot = Slot("me01", "me01-075", "075", "Solrock", "pokemonStamp|normal|player-rewards-program|")
        normal = product(1, 22880, "Solrock - 075/132", "075/132", "Normal")
        cosmos = product(2, 22880, "Solrock - 075/132 (Cosmos Holo)", "075/132", "Holofoil")
        self.assertEqual(run([slot], normal, cosmos)[slot.identity]["binding"]["productId"], 1)
        second = product(3, 22880, "Solrock - 075/132", "075/132", "Normal")
        self.assertEqual(run([slot], normal, second)[slot.identity]["reason"], "ruleAmbiguous")

    def test_combined_checklist_slot_splits_into_two_independent_bindings(self):
        combined = "pokemonStamp|reverse|player-rewards-program,thank-you|"
        open_rows = StringIO("Set ID,Card Number,Card Name,Open Finish,Candidate TCGplayer Product Titles\n"
                             f'swsh3,150,Bunnelby,"{combined}",\n')
        cards = {("swsh3", "150", "bunnelby"): {"swsh3-150": {combined}}}
        slots = open_slots(open_rows, {"entries": []}, cards, POLICY)
        report = run(slots.values(),
                     product(1, 22880, "Bunnelby - 150/189", "150/189", "Holofoil"),
                     product(2, 2374, "Bunnelby - 150/189 (Thank You Promo)", "150/189", "Reverse Holofoil"))
        self.assertEqual(len(report), 2)
        self.assertEqual({row["splitFrom"] for row in report.values()}, {combined})
        self.assertEqual({row["physicalFinish"] for row in report.values()}, {"reverse"})
        outcomes = {row["variantID"]: row for row in report.values()}
        self.assertEqual(outcomes["pokemonStamp|reverse|player-rewards-program|"]["reason"], "laneOverrideRequired")
        self.assertEqual(outcomes["pokemonStamp|reverse|thank-you|"]["binding"]["productId"], 2)

    def test_retailer_tags_do_not_match_another_store(self):
        slot = Slot("sv03", "sv03-130", "130", "Umbreon", "pokemonStamp|reverse|gamestop|")
        for title in ("Umbreon - 130/197 (EB Games Exclusive)", "Umbreon - 130/197 (GameStop Metal Card)",
                      "Umbreon - 130/197 (Best Buy Exclusive)"):
            with self.subTest(title=title):
                other = product(1, 2374, title, "130/197", "Reverse Holofoil")
                self.assertEqual(run([slot], other)[slot.identity]["reason"], "ruleNoProduct")

    def test_level_and_lv_x_suffixes_are_ignored_on_titles(self):
        slot = Slot("dp6", "dp6-91", "91", "Dratini", "pokemonStamp|normal|city-championships|")
        level = product(1, 1539, "Dratini Lv. 12 - 91/146 (City Championships)", "91/146", "Normal")
        self.assertEqual(run([slot], level)[slot.identity]["binding"]["productId"], 1)
        lv_x = product(2, 1539, "Dratini LV.X - 91/146 (City Championships)", "91/146", "Normal")
        self.assertEqual(run([slot], lv_x)[slot.identity]["binding"]["productId"], 2)
        other = product(3, 1539, "Dragonair LV.X - 91/146 (City Championships)", "91/146", "Normal")
        self.assertEqual(run([slot], other)[slot.identity]["reason"], "ruleNoProduct")

    def test_checklist_symbols_match_tcgplayer_spellings(self):
        cases = (("Eevee δ", "Eevee (Delta Species) - 2007 (Jun Hasebe)"),
                 ("Jolteon ☆", "Jolteon Star - 2008 (Jason Klaczynski)"),
                 ("Nidoran♀", "Nidoran F - 2005 (Jeremy Maron)"),
                 ("Nidoran ♂", "Nidoran M - 2005 (Jeremy Maron)"))
        for name, title in cases:
            with self.subTest(name=name):
                slot = Slot("ex6", "ex6-70", "70", name, "pokemonStamp|normal|jeremy-maron|", release_year=2004)
                if "Jun Hasebe" in title:
                    slot = replace(slot, variant="pokemonStamp|normal|jun-hasebe|")
                if "Klaczynski" in title:
                    slot = replace(slot, variant="pokemonStamp|normal|jason-klaczynski|")
                match = product(1, 2282, title, "70", "Normal")
                self.assertEqual(run([slot], match)[slot.identity]["binding"]["productId"], 1)
        slot = Slot("ex6", "ex6-70", "70", "Nidoran♀", "pokemonStamp|normal|jeremy-maron|", release_year=2004)
        self.assertEqual(run([slot], product(1, 2282, "Nidoran M - 2005 (Jeremy Maron)", "70", "Normal"))
                         [slot.identity]["reason"], "ruleNoProduct")

    def test_policy_lane_overrides_need_lane_reason_and_source(self):
        validate_policy(POLICY)
        for missing in ("lane", "reason", "source"):
            with self.subTest(missing=missing):
                policy = json.loads(RULES.read_bytes())
                del policy["laneOverrides"][0][missing]
                with self.assertRaisesRegex(ValueError, "lane override"):
                    validate_policy(policy)
        policy = json.loads(RULES.read_bytes())
        policy["singleApprovals"][0]["keys"].append("xy1-1/not-a-single")
        with self.assertRaisesRegex(ValueError, "single approval"):
            validate_policy(policy)

    def test_approved_correction_without_a_rule_binds_only_its_named_product(self):
        slot = Slot("sv02", "sv02-099", "099", "Example", "pokemonStamp|normal|unlisted-stamp|")
        row = {"cardID": slot.card_id, "name": slot.name, "slot": slot.variant, "fromFinish": "normal",
               "toFinish": "reverse", "correctedVariantID": "pokemonStamp|reverse|unlisted-stamp|",
               "groupId": 2374, "productId": 7, "matchedTitle": "Example - 099/193 (Stamp)",
               "capturedLanes": ["Reverse Holofoil"], "sources": ["capture"]}
        decision = {"version": 1, "approval": {"approvedBy": "Reviewer", "approvedAt": "2026-12-12T00:00:00Z",
                                               "approvalText": "Approved"}, "entries": [row]}
        corrections = approved_corrections(decision, {slot.identity: slot}, {})
        named = product(7, 2374, row["matchedTitle"], "099/193", "Reverse Holofoil")
        other = product(8, 2374, "Example - 099/193 (Other Stamp)", "099/193", "Reverse Holofoil")
        result = run([slot], named, other, corrections=corrections)[slot.identity]
        self.assertEqual((result["ruleID"], result["binding"]["productId"]), ("correction", 7))
        self.assertEqual(run([slot], other, corrections=corrections)[slot.identity]["reason"], "ruleNoProduct")


    def test_deck_title_without_a_deck_needs_a_recorded_source_for_that_product(self):
        slot = Slot("bw1", "bw1-19", "19", "Emboar", "normal", ("Emboar - 19/114", "Emboar - 19/114 (Red Frenzy)"),
                    checklist_holo=True)
        plain = product(1, 1840, "Emboar - 19/114", "19/114", "Normal")
        named = product(2, 1840, "Emboar - 19/114 (Red Frenzy)", "19/114", "Normal")
        self.assertEqual(run([slot], named)[slot.identity]["binding"]["productId"], 2,
                         "A title that names the deck is its own source")
        self.assertEqual(run([slot], plain)[slot.identity]["reason"], "deckSourceRequired")
        source = {"productId": 1, "deck": "Red Frenzy", "source": "Bulbapedia"}
        policy = {**POLICY, "deckSources": {slot.identity: source}}
        products = product_index({1: plain})
        result = reconcile({slot.identity: slot}, products, policy, "capture-a", {}, {})[slot.identity]
        self.assertEqual((result["binding"]["productId"], result["deckSource"]["deck"]), (1, "Red Frenzy"))
        policy["deckSources"][slot.identity] = {**source, "productId": 9}
        self.assertEqual(reconcile({slot.identity: slot}, products, policy, "capture-a", {}, {})[slot.identity]["reason"],
                         "deckSourceRequired")
        with self.assertRaisesRegex(ValueError, "deck source"):
            validate_policy({**POLICY, "deckSources": {slot.identity: {"productId": 1, "deck": ""}}})

    def test_batch_f_singles_bind_the_sandstorm_promos(self):
        rules = POLICY
        self.assertEqual(rules["singles"]["ex2-1/pre-release"], [2374, 282797, "Holofoil", "(Prerelease)"])
        self.assertEqual(rules["singles"]["ex2-93/winner"], [1539, 236462, "Holofoil", "[Winner]"])
        validate_policy(rules)

    def test_cosmos_batch_singles_and_holiday_calendar_cards(self):
        self.assertEqual(POLICY["singles"]["sv09-041/cosmos"], [2374, 657214, "Normal", "(Cosmos Foil)"])
        self.assertTrue(any(o["ruleID"] == "single" and o.get("productIds") == [657214] and o["lane"] == "Normal"
                            for o in POLICY["laneOverrides"]))
        slot = Slot("sv04", "sv04-045", "45", "Vanilluxe", "cosmos")
        holiday = product(1, 2374, "Vanilluxe (Holiday Calendar)", "045/182", "Holofoil")
        self.assertEqual(run([slot], holiday)[slot.identity]["ruleID"], "R9")
        validate_policy(POLICY)

    def test_set_logo_stamp_binds_only_a_product_stamped_with_the_cards_own_set(self):
        slot = Slot("sv05", "sv05-012", "12", "Tapu Bulu", "pokemonStamp|holo|set-logo|", set_name="Temporal Forces")
        own = product(1, 2374, "Tapu Bulu - 012/162 (Temporal Forces Stamped)", "012/162", "Holofoil")
        result = run([slot], own)[slot.identity]
        self.assertEqual((result["ruleID"], result["binding"]["productId"]), ("SL1", 1))
        for other in (product(2, 2374, "Tapu Bulu - 012/162 (Paldea Evolved Stamped)", "012/162", "Holofoil"),
                      product(3, 2374, "Tapu Bulu - 012/162 (Pikachu Stamped)", "012/162", "Holofoil"),
                      product(4, 2374, "Tapu Bulu - 012/162 (Temporal Forces Stamped)", "012/162", "Normal")):
            with self.subTest(other["name"], lanes=list(other["lanes"])):
                self.assertNotIn("binding", run([slot], other)[slot.identity])
        older = Slot("dp1", "dp1-35", "35", "Pachirisu", "pokemonStamp|normal|set-logo|", set_name="Diamond & Pearl")
        self.assertNotIn("binding", run([older], product(5, 2374, "Pachirisu (Diamond & Pearl Stamped)", "35/130",
                                                          "Normal")).get(older.identity, {}))

if __name__ == "__main__":
    unittest.main()
