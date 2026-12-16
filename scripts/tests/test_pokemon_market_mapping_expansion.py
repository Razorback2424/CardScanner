"""Exact Pokémon market mapping expansion: every printing is mapped, ambiguous or without a product."""
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import pokemon_catalog_v2 as pk
import pokemon_market_mapping_expansion as expansion

REPO = Path(__file__).resolve().parents[2]


def product(pid, name, number, lanes, group=9001, source="marketField"):
    return {"productID": pid, "groupID": group, "name": name, "number": number, "numberSource": source,
            "singleCardCandidate": True, "lanes": {lane: 1.0 for lane in lanes}}


def card(cid, name, number, finishes, links=None):
    return {"id": cid, "name": name, "number": number, "browseFinishes": finishes,
            "market": [{"variant": variant, "productID": pid} for variant, pid in (links or {}).items()]}


GROUPS = [{"groupId": 9001, "name": "SV: Fixture Set", "abbreviation": "FIX", "publishedOn": "2026-11-01T00:00:00"}]


def inventory(cards, set_id="fix1", print_run=None, name="Fixture Set", code="FIX"):
    return {"revision": 26, "sets": [{"id": set_id, "name": name, "code": code, "printRun": print_run,
                                      "officialCount": 30 if set_id.endswith("tg") else 100, "cards": cards}]}


def statuses(result):
    return {(row["cardID"], row["variantID"]): (row["status"], row["reason"]) for row in result["printings"]}


class ExpansionTests(unittest.TestCase):
    def run_generate(self, cards, products, reviewed=(), **kwargs):
        return expansion.generate(inventory(cards, **kwargs), "build", GROUPS,
                                  {row["productID"]: row for row in products}, list(reviewed))

    def test_exact_set_number_name_and_lane_map_one_printing_per_lane(self):
        result = self.run_generate(
            [card("fix1-1", "Pikachu", "001/100", ["normal", "reverse"], {"normal": 11})],
            [product(11, "Pikachu", "001/100", ["Normal", "Reverse Holofoil"])])
        self.assertEqual(statuses(result), {("fix1-1", "normal"): ("mapped", "tcgdexAndNumber"),
                                            ("fix1-1", "reverse"): ("mapped", "exactNumberAndName")})
        self.assertEqual([(row["variantID"], row["lane"], row["number"], row["marketName"]) for row in result["mappings"]],
                         [("normal", "Normal", "001/100", "Pikachu"), ("reverse", "Reverse Holofoil", "001/100", "Pikachu")])
        pk.validate_market_mappings(result["mappings"])

    def test_no_fuzzy_names_totals_or_lanes(self):
        result = self.run_generate(
            [card("fix1-1", "Pikachu", "001/100", ["normal"]),
             card("fix1-2", "Raichu", "002/100", ["holo"]),
             card("fix1-3", "Mew", "003/100", ["normal"])],
            [product(11, "Pikachu ex", "001/100", ["Normal"]),         # different name
             product(12, "Raichu", "002/100", ["Normal"]),             # holo lane absent
             product(13, "Mew", "003/101", ["Normal"])])               # different printed total
        self.assertEqual(statuses(result), {("fix1-1", "normal"): ("noMarketProduct", "noMatchingProduct"),
                                            ("fix1-2", "holo"): ("noMarketProduct", "laneNotListed"),
                                            ("fix1-3", "normal"): ("noMarketProduct", "noMatchingProduct")})
        self.assertEqual(result["mappings"], [])

    def test_conflicting_or_duplicated_evidence_is_ambiguous(self):
        result = self.run_generate(
            [card("fix1-1", "Pikachu", "001/100", ["holo"], {"holo": 99}),
             card("fix1-2", "Eevee", "002/100", ["holo"]),
             card("fix1-3", "Snorlax", "003/100", ["holo"]),
             card("fix1-3a", "Snorlax", "003/100", ["holo"]),
             card("fix1-4", "Mew", "004/100", ["cosmos"]),
             card("fix1-5", "Ditto", "005/100", ["holo"])],
            [product(11, "Pikachu", "001/100", ["Holofoil"]), product(99, "Pikachu", "001/100", ["Holofoil"], group=9002),
             product(21, "Eevee", "002/100", ["Holofoil"]), product(22, "Eevee (Prerelease)", "002/100", ["Holofoil"]),
             product(31, "Snorlax", "003/100", ["Holofoil"]),
             product(51, "Ditto - 005/100", "005/100", ["Holofoil"], source="marketTitle")])
        self.assertEqual(statuses(result), {
            ("fix1-1", "holo"): ("ambiguous", "tcgdexProductDisagrees"),
            ("fix1-2", "holo"): ("ambiguous", "multipleMarketProducts"),
            ("fix1-3", "holo"): ("ambiguous", "sharedMarketLane"),
            ("fix1-3a", "holo"): ("ambiguous", "sharedMarketLane"),
            ("fix1-4", "cosmos"): ("ambiguous", "treatmentNeedsReviewedException"),
            ("fix1-5", "holo"): ("ambiguous", "marketNumberMissing")})
        self.assertEqual(result["mappings"], [])

    def test_a_tcgdex_link_settles_the_plain_listing_beside_a_tagged_treatment(self):
        result = self.run_generate([card("fix1-2", "Eevee", "002/100", ["holo"], {"holo": 21})],
                                   [product(21, "Eevee", "002/100", ["Holofoil"]),
                                    product(22, "Eevee (Prerelease)", "002/100", ["Holofoil"])])
        self.assertEqual(statuses(result), {("fix1-2", "holo"): ("mapped", "tcgdexAndNumber")})

    def test_print_runs_unbound_sets_and_reviewed_cards_are_never_generated(self):
        reviewed = [{"cardID": "fix1-1", "setID": "fix1", "variantID": "holo", "groupID": 9001, "productID": 11,
                     "lane": "Holofoil", "number": "001/100", "marketName": "Pikachu",
                     "allowsMissingMarketNumber": False}]
        result = self.run_generate([card("fix1-1", "Pikachu", "001/100", ["holo", "reverse"])],
                                   [product(11, "Pikachu", "001/100", ["Holofoil", "Reverse Holofoil"])], reviewed)
        self.assertEqual(statuses(result), {("fix1-1", "holo"): ("mapped", "reviewedRevision2"),
                                            ("fix1-1", "reverse"): ("ambiguous", "reviewedExceptionCard")})
        self.assertEqual(result["mappings"], [])
        first = self.run_generate([card("fix1-1", "Pikachu", "001/100", ["normal"])],
                                  [product(11, "Pikachu", "001/100", ["Normal"])], print_run="firstEdition")
        self.assertEqual(statuses(first), {("fix1-1", "normal"): ("noMarketProduct", "printRunLane")})
        unbound = expansion.generate(inventory([card("other-1", "Pikachu", "001/100", ["normal"])], set_id="other"),
                                     "build", [], {}, [])
        self.assertEqual(statuses(unbound), {("other-1", "normal"): ("noMarketProduct", "noMarketGroup")})

    def test_a_lone_stamped_listing_never_prices_the_plain_printing(self):
        result = self.run_generate([card("fix1-7", "Snivy", "007/100", ["holo"])],
                                   [product(71, "Snivy (Prerelease)", "007/100", ["Holofoil"])])
        self.assertEqual(statuses(result), {("fix1-7", "holo"): ("ambiguous", "treatmentListing")})

    def test_reviewed_finish_coverage_group_binds_a_subset_whose_name_differs(self):
        groups = GROUPS + [{"groupId": 9100, "name": "SWSH12: Silver Tempest Trainer Gallery", "abbreviation": "SIT"}]
        cards = [card("fix1tg-TG01", "Braixen", "TG01", ["holo"])]
        args = (inventory(cards, set_id="fix1tg", name="Fixture Gallery", code="FIXTG"), "build", groups,
                {91: product(91, "Braixen", "TG01/TG30", ["Holofoil"], group=9100)}, [])
        self.assertEqual(statuses(expansion.generate(*args)),
                         {("fix1tg-TG01", "holo"): ("noMarketProduct", "noMarketGroup")})
        self.assertEqual(statuses(expansion.generate(*args, reviewed_groups={"fix1tg": 9100})),
                         {("fix1tg-TG01", "holo"): ("mapped", "exactNumberAndName")})

    def test_a_reviewed_subset_group_prices_only_its_prefixed_numbers(self):
        groups = GROUPS + [{"groupId": 9200, "name": "Fixture Set: Radiant Collection", "abbreviation": "FIXRC"}]
        cards = [card("fix1-RC1", "Snivy", "RC1", ["holo"]), card("fix1-1", "Snivy", "1", ["normal"])]
        products = {92: product(92, "Snivy", "RC1/RC25", ["Holofoil"], group=9200),
                    93: product(93, "Snivy", "1/100", ["Normal"], group=9200)}
        subsets = {"fix1": [{"groupID": 9200, "groupName": "Fixture Set: Radiant Collection", "numberPrefix": "RC"}]}
        result = expansion.generate(inventory(cards), "build", groups, products, [], reviewed_subsets=subsets)
        self.assertEqual(statuses(result), {("fix1-RC1", "holo"): ("mapped", "exactNumberAndName"),
                                            ("fix1-1", "normal"): ("noMarketProduct", "noMatchingProduct")})
        renamed = {"fix1": [dict(subsets["fix1"][0], groupName="Renamed")]}
        with self.assertRaisesRegex(ValueError, "no longer named"):
            expansion.generate(inventory(cards), "build", groups, products, [], reviewed_subsets=renamed)

    def test_a_dashed_series_prefix_binds_only_an_exactly_named_set(self):
        cards = [card("lot-1", "Bulbasaur", "1/214", ["normal"])]
        products = {1: product(1, "Bulbasaur", "1/214", ["Normal"], group=2328)}
        bound = expansion.generate(inventory(cards, set_id="lot", name="Lost Thunder", code="LOT"), "build",
                                   [{"groupId": 2328, "name": "SM - Lost Thunder", "abbreviation": "SM8"}],
                                   products, [])
        self.assertEqual(statuses(bound), {("lot-1", "normal"): ("mapped", "exactNumberAndName")})
        unbound = expansion.generate(inventory(cards, set_id="lot", name="Lost Thunder", code="LOT"), "build",
                                     [{"groupId": 2328, "name": "SM - Lost Thunder Collection", "abbreviation": "X"}],
                                     products, [])
        self.assertEqual(statuses(unbound), {("lot-1", "normal"): ("noMarketProduct", "noMarketGroup")})

    def test_rows_the_app_number_check_would_reject_are_held(self):
        # Python normalizes "050a" to "50a"; the app compares alphanumeric numbers as written.
        result = self.run_generate([card("fix1-50a", "Kingdra", "50a", ["holo"])],
                                   [product(50, "Kingdra", "050a/100", ["Holofoil"])])
        self.assertEqual(statuses(result), {("fix1-50a", "holo"): ("ambiguous", "appNumberCheckFails")})
        for requested, candidate, expected in (("001/198", "1", True), ("TG01/TG30", "TG01", True),
                                               ("001/198", "1/199", False), ("050a/147", "50a", False),
                                               ("13 // 11", "13//11", True)):
            self.assertEqual(expansion.app_numbers_match(requested, candidate), expected, (requested, candidate))

    def test_partial_upstream_inventory_never_produces_a_mapping(self):
        cards = [card("fix1-1", "Pikachu", "001/100", ["normal"])]
        result = expansion.generate(inventory(cards), "build", GROUPS,
                                    {11: product(11, "Pikachu", "001/100", ["Normal"])}, [], incomplete=[9001])
        self.assertEqual(statuses(result), {("fix1-1", "normal"): ("ambiguous", "incompleteMarketInventory")})

    def test_only_signed_checklist_slots_are_mapped(self):
        cards = [card("fix1-1", "Pikachu", "001/100", ["normal", "reverse"])]
        result = expansion.generate(inventory(cards), "build", GROUPS,
                                    {11: product(11, "Pikachu", "001/100", ["Normal", "Reverse Holofoil"])}, [],
                                    slots={("fix1", "fix1-1", "normal")})
        self.assertEqual(statuses(result), {("fix1-1", "normal"): ("mapped", "exactNumberAndName"),
                                            ("fix1-1", "reverse"): ("ambiguous", "notSignedChecklistSlot")})
        self.assertEqual([row["variantID"] for row in result["mappings"]], ["normal"])

    def test_expansion_file_round_trips_with_one_mapping_per_line(self):
        rows = [{"cardID": "a-1", "variantID": "normal"}, {"cardID": "a-2", "variantID": "holo"}]
        text = expansion.expansion_text({"schemaVersion": 1, "sourceBuild": "b", "mappings": rows})
        self.assertEqual(json.loads(text), {"schemaVersion": 1, "sourceBuild": "b", "mappings": rows})
        self.assertIn('\n    {"cardID": "a-2", "variantID": "holo"}\n', text)

    def test_report_and_ledger_account_for_every_printing(self):
        cards = [card("fix1-1", "Pikachu", "001/100", ["normal", "holo"])]
        result = self.run_generate(cards, [product(11, "Pikachu", "001/100", ["Normal"])])
        report = expansion.coverage(result, inventory(cards))
        self.assertEqual(report["totals"], {"printings": 2, "mapped": 1, "ambiguous": 0, "noMarketProduct": 1})
        self.assertIn("| `fix1` | Fixture Set | 2026-11-01 | 2 | 1 | 0 | 1 |", expansion.markdown(report))
        ledger = expansion.ledger_rows(result["printings"])
        self.assertEqual([(row["identity"], row["reason"]) for row in ledger], [("fix1-1|holo", "laneNotListed")])


class CandidateExpansionTests(unittest.TestCase):
    def setUp(self):
        self.inputs = pk.read_inputs(REPO)
        signed = self.inputs["snapshot"]["checklistInputs"]
        self.set_id, self.card_id, self.variant = sorted(
            slot for slot in pk.checklist_slots(self.inputs) if slot[2] == "normal")[0]
        del signed
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.path = Path(work.name) / "expansion.json"

    def write(self, **overrides):
        row = {"cardID": self.card_id, "setID": self.set_id, "variantID": self.variant, "groupID": 9001,
               "productID": 123456, "lane": "Normal", "number": "1", "marketName": "Fixture",
               "allowsMissingMarketNumber": False, **overrides}
        self.path.write_text(json.dumps({"schemaVersion": 1, "mappings": [row]}))

    def test_expansion_adds_signed_checklist_rows_after_the_reviewed_bindings(self):
        self.write()
        rows = pk.expanded_market_mappings(REPO, self.inputs, self.path)
        self.assertEqual(len(rows), 302)
        self.assertIn(self.card_id, {row["cardID"] for row in rows})

    def test_effective_slots_apply_certificate_slot_changes(self):
        inputs = {"resources": {"a": [{"setID": {"providerID": "s"}, "providerID": "s-1",
                                       "masterSetVariant": {"id": "normal"}}]},
                  "finish": {"finish-coverage.json": {"sets": {"s": {"slotChanges": {
                      "s-1": {"added": ["holo"], "removed": ["normal"]}}}}}}}
        self.assertEqual(pk.checklist_slots(inputs), {("s", "s-1", "normal")})
        self.assertEqual(pk.effective_slots(inputs), {("s", "s-1", "holo")},
                         "A certified Normal-to-Holo correction is mappable; the removed Normal is not")

    def test_expansion_cannot_override_reviewed_bindings_or_leave_the_checklist(self):
        reviewed = pk.reviewed_market_mappings(REPO, self.inputs["finish"])[0]
        for overrides, message in (
            ({"groupID": reviewed["groupID"], "productID": reviewed["productID"], "lane": reviewed["lane"]},
             "reuses a reviewed lane"),
            ({"variantID": "cosmos"}, "names a treatment"),
            ({"cardID": "not-a-card-1"}, "not a signed"),
            ({"cardID": reviewed["cardID"], "setID": reviewed["setID"], "variantID": reviewed["variantID"]},
             "reuses a reviewed lane|Duplicate|not a signed"),
        ):
            with self.subTest(overrides=overrides):
                self.write(**overrides)
                with self.assertRaisesRegex(ValueError, message):
                    pk.expanded_market_mappings(REPO, self.inputs, self.path)


if __name__ == "__main__":
    unittest.main()
