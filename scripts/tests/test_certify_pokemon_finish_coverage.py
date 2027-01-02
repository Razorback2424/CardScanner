from copy import deepcopy
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import catalog_exceptions
import certify_pokemon_finish_coverage as coverage


class PokemonNameKeyTests(unittest.TestCase):
    def test_nidoran_marketplace_abbreviations_match_checklist_symbols(self):
        self.assertEqual(coverage.name_key("Nidoran M"), coverage.name_key("Nidoran♂"))
        self.assertEqual(coverage.name_key("Nidoran F"), coverage.name_key("Nidoran♀"))
        self.assertEqual(coverage.name_key("Nidoran M (Delta Species)"), coverage.name_key("Nidoran♂ (Delta Species)"))
        self.assertNotEqual(coverage.name_key("Nidoran M"), coverage.name_key("Nidoran F"))

    def test_nidoran_normalization_leaves_other_names_alone(self):
        self.assertEqual(coverage.name_key("Nidoran Max"), "nidoran max")
        self.assertEqual(coverage.name_key("Nidorino M"), "nidorino m")
        self.assertEqual(coverage.name_key("Mew M"), "mew m")

    def test_unown_scope_keeps_question_mark_and_excludes_unreviewed_products(self):
        question = {"productId": 1, "name": "Unown (?)", "number": "?/28", "subtypes": ["Holofoil"]}
        unrelated = {"productId": 2, "name": "Unown (A)", "number": "A/115", "subtypes": ["Holofoil"]}
        products = {"?": [question], "a": [unrelated]}
        cards = {"exu-%3F": {"name": "Unown", "number": "%3F", "checklist": ["holo"]}}
        subset = coverage.compare(cards, {}, products, unseen_forces_scope="exu")
        self.assertEqual(set(subset), {"exu-%3F"})
        self.assertEqual(subset["exu-%3F"]["market"], ["holo"])
        self.assertEqual(subset["exu-%3F"]["products"], [question])
        main = coverage.compare({}, {}, products, unseen_forces_scope="ex10")
        self.assertEqual(set(main), {"market:a"})
        self.assertEqual(main["market:a"]["products"], [unrelated])
        wrong_lane = {"?": [{**question, "subtypes": ["Normal"]}]}
        blocked = coverage.compare(cards, {}, wrong_lane, unseen_forces_scope="exu")
        self.assertEqual(blocked["exu-%3F"]["status"], "conflict")
        self.assertIn("market:product:1", blocked)

    def test_stamped_energy_uses_physical_reverse_and_requires_vendor_holofoil(self):
        card_id = "mee-002"
        stamped = "pokemonStamp|reverse|30th-anniversary|"
        name = "Basic Fire Energy - 002 (30th Celebration)"
        cards = {card_id: {"name": "Fire Energy", "number": "002", "checklist": ["normal", "reverse"]}}
        base = {"productId": 1, "name": "Fire Energy", "number": "002", "subtypes": ["Normal", "Reverse Holofoil"]}
        deck = {"productId": 2, "name": name, "number": "002", "subtypes": ["Holofoil"]}
        matches = {2: {"cardID": card_id, "title": name, "number": "002",
                       "lanes": ["Holofoil"], "physicalFinish": stamped}}
        reviews = {card_id: [stamped]}
        agreed = coverage.compare(cards, {}, {"2": [base, deck]}, product_matches=matches, reviewed_finishes=reviews)
        self.assertEqual(agreed[card_id]["status"], "agree")
        self.assertCountEqual(agreed[card_id]["market"], ["normal", "reverse", stamped])
        mismatch = coverage.compare(cards, {}, {"2": [base, {**deck, "subtypes": ["Reverse Holofoil"]}]},
                                    product_matches=matches, reviewed_finishes=reviews)
        self.assertEqual(mismatch[card_id]["status"], "conflict")
        self.assertIn("market:product:2", mismatch)


class PokemonFinishCoverageTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.snapshot = self.root / coverage.SNAPSHOT
        self.capture = coverage.capture_directory(self.root, "sample", coverage.FIRST_REVISION)
        self.evidence = self.capture / "report.json"
        self.slots = self.snapshot / "sets/opaque.json"
        self.fixture = coverage.read_json(SCRIPTS / "fixtures/pokemon_finish_coverage.json")
        coverage.write_json(self.slots, self.fixture["snapshot"])
        coverage.write_json(self.snapshot / "manifest.json", {"entries": [
            {"providerID": "sample", "resource": "sets/opaque.json", "set": {"name": "Sample Set"}},
        ]})
        coverage.write_json(self.snapshot / "finish-coverage.json", {"schemaVersion": 1, "sets": {}})
        vocabulary = coverage.read_json(coverage.ROOT / coverage.SNAPSHOT / "finish-coverage-variants.json")
        coverage.write_json(self.snapshot / "finish-coverage-variants.json", vocabulary)
        self.publisher = self.root / "publisher/catalog-input.json"
        coverage.write_json(self.publisher, {"sets": []})
        self.ledger = [
            {"provider_id": "sample-002", "set_id": "sample", "collector_number": "002",
             "required_minimum_finishes": "holo", "extra_observed_finishes_requiring_review": "normal"},
            {"provider_id": "other-1", "set_id": "other", "collector_number": "1",
             "required_minimum_finishes": "reverse", "extra_observed_finishes_requiring_review": ""},
        ]
        coverage.write_json(self.snapshot / "finish-minimums.json", coverage.minimum_table(self.ledger, set()))
        self.historical_path = self.snapshot / "legacy-finish-evidence.json"
        self.historical = {"schemaVersion": 1, "cards": {}, "holoAggregates": {}, "reverseAggregates": {}}
        coverage.write_json(self.historical_path, self.historical)
        self.enterContext(patch.object(coverage, "ledger", side_effect=lambda: self.ledger))
        self.enterContext(patch.object(coverage, "stamp", return_value="2026-11-10T20:00:00Z"))

    def fetch(self, url, limit=None):
        if url == coverage.MARKER:
            return b"2026-11-10T20:00:00Z"
        return json.dumps(self.fixture[url.rsplit("/", 1)[-1]]).encode()

    def report(self, revision=None):
        return coverage.report(self.root, "sample", 55, self.fetch, revision=revision)

    def reviewed(self, revision=None):
        result = self.report(revision)
        citation = "https://example.com/retail-evidence"
        result["resolutions"] = {
            "sample-002": {"finishes": ["holo"], "normalReview": "exclude", "citation": citation,
                           "reason": "Retail evidence confirms the holo print."},
            "sample-003": {"finishes": ["holo"], "citation": citation, "reason": "Retail evidence confirms the unmatched number."},
            "market:99": {"exclude": True, "citation": citation, "reason": "This is a numbered product from another set."},
        }
        return result

    def set_signed(self, card_id, **evidence):
        card = next(slot for slot in self.fixture["snapshot"] if slot["providerID"] == card_id)
        coverage.write_json(self.publisher, {"sets": [{"providerSetID": "sample", "additionalVariants": [
            {"providerCardID": card_id, "canonicalName": card["name"], **evidence},
        ]}]})

    def historical_holo(self):
        self.historical["cards"]["sample-001"] = {
            "setID": "sample", "number": "001", "minimum": ["holo"], "normalNeedsReview": True,
        }
        coverage.write_json(self.historical_path, self.historical)

    def signed_only(self, *finishes):
        """Move the fixture to a set only the signed catalog carries, with one card sold as Normal."""
        coverage.write_json(self.snapshot / "manifest.json", {"entries": [
            {"providerID": "other", "resource": "sets/opaque.json", "set": {"name": "Other"}}]})
        self.signed_path = self.root / coverage.SIGNED_SNAPSHOT
        coverage.write_json(self.signed_path, {
            "entries": [{"providerSetID": "sample", "displayName": "Signed Promos", "officialCount": None}],
            "checklistInputs": {"sample": {"cards": [
                {"id": "sample-001", "localId": "001", "name": "Alpha", "setID": "sample",
                 "variants": dict.fromkeys(finishes, True)}]}},
            "checklists": {"sample": [{"providerCardID": "sample-001", "localID": "001", "name": "Alpha"}]}})
        self.fixture["products"]["results"] = [{"productId": 1, "categoryId": 3, "groupId": 55, "name": "Alpha",
                                                "extendedData": [{"name": "Number", "value": "001"}]}]
        self.fixture["prices"]["results"] = [{"productId": 1, "subTypeName": "Normal", "marketPrice": 1}]

    def test_signed_only_set_certifies_from_its_retained_catalog_slice(self):
        self.signed_only("normal")
        report = self.report()
        self.assertEqual(report["setName"], "Signed Promos")
        self.assertEqual([path.name for path in (self.capture / "checklist").iterdir()], [coverage.SIGNED_CHECKLIST])
        retained = coverage.read_json(self.capture / "checklist" / coverage.SIGNED_CHECKLIST)
        self.assertEqual(list(retained["checklists"]), ["sample"])
        self.assertEqual(coverage.certify(self.root, "sample"), 1)
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"], {"sample-001": ["normal"]})
        self.assertNotIn("slotChanges", certificate)
        replayed = coverage.replay(self.root, self.capture)["sets"]
        self.assertEqual([row["cardRows"]["sample-001"]["baseline"] for row in replayed.values()], ["agree"])

    def test_signed_only_certificate_refuses_a_changed_catalog_and_an_unsold_finish(self):
        self.signed_only("normal")
        self.report()
        document = coverage.read_json(self.signed_path)
        document["checklistInputs"]["sample"]["cards"][0]["variants"] = {"normal": True, "holo": True}
        coverage.write_json(self.signed_path, document)
        with self.assertRaisesRegex(ValueError, "checklist bytes"):
            coverage.certify(self.root, "sample")
        # The market omitting Holo never certifies the card without it.
        self.report("second")
        with self.assertRaisesRegex(ValueError, "unresolved cards: sample-001"):
            coverage.certify(self.root, "sample", revision="second")

    def test_report_matches_numbers_and_preserves_named_parallels(self):
        result = self.report()
        self.assertEqual(result["resolutions"], {})
        self.assertEqual({key: card["status"] for key, card in result["cards"].items()}, {
            "sample-001": "agree", "sample-002": "conflict", "sample-003": "unmatched",
            "tcgplayer:14": "agree", "market:99": "unmatched",
        })
        self.assertEqual(result["cards"]["tcgplayer:14"]["market"], ["pokeBall"])
        self.assertEqual(result["cards"]["sample-002"]["market"], ["holo"])
        self.assertTrue(result["cards"]["sample-002"]["normalNeedsReview"])
        self.assertEqual(coverage.read_json(self.evidence), result)

    def test_normal_review_conflicts_even_when_market_matches_checklist(self):
        self.fixture["prices"]["results"].append({"productId": 12, "subTypeName": "Normal", "marketPrice": 1})
        card = self.report()["cards"]["sample-002"]
        self.assertEqual(card["market"], card["checklist"])
        self.assertEqual(card["status"], "conflict")

    def test_wrong_market_identity_conflicts(self):
        self.fixture["products"]["results"][0]["name"] = "Different Card - 1/4"
        comparison = self.report()["cards"]
        self.assertEqual(comparison["sample-001"]["status"], "conflict")
        self.assertEqual(comparison["market:product:11"]["status"], "unmatched")

    def test_shared_collector_number_matches_exact_identities_and_retains_foreign_product(self):
        cards = {
            "sample-1": {"name": "Snivy", "number": "001", "checklist": ["normal"]},
            "sample-1-energy": {"name": "Grass Energy", "number": "1", "checklist": ["holo"]},
        }
        products = {"1": [
            {"productId": 11, "name": "Snivy", "number": "1/4", "subtypes": ["Normal"]},
            {"productId": 12, "name": "Grass Energy", "number": "1/8", "subtypes": ["Holofoil"]},
            {"productId": 13, "name": "Unidentified", "number": "1/7", "subtypes": ["Normal"]},
        ]}
        comparison = coverage.compare(cards, {}, products)
        self.assertEqual(comparison["sample-1"]["status"], "agree")
        self.assertEqual(comparison["sample-1-energy"]["status"], "agree")
        self.assertEqual(comparison["sample-1-energy"]["market"], ["holo"])
        self.assertEqual(comparison["market:product:13"]["products"], [products["1"][2]])
        self.assertEqual(comparison["market:product:13"]["status"], "unmatched")

        cards["other-1"] = dict(cards["sample-1"])
        comparison = coverage.compare(cards, {}, products)
        self.assertEqual(comparison["sample-1"]["status"], "conflict")
        self.assertEqual(comparison["other-1"]["status"], "conflict")
        self.assertEqual(comparison["market:product:11"]["status"], "unmatched")

    def test_alternate_collector_padding_and_finish_labels_preserve_exact_membership(self):
        card = {"name": "Trainers' Mail", "number": "92a", "checklist": ["holo", "normal"]}
        holo = {"productId": 1, "name": "Trainers' Mail - 92a/108 (Holo)",
                "number": "092A/108", "subtypes": ["Holofoil"]}
        normal = {"productId": 2, "name": "Trainers' Mail - 92a/108 (Non-Holo)",
                  "number": "092a/108", "subtypes": ["Normal"]}
        self.assertEqual(coverage.local_number(holo["number"]), "92a")
        self.assertEqual(coverage.product_finishes(card, holo), {"holo"})
        self.assertEqual(coverage.product_finishes(card, normal), {"normal"})
        self.assertIsNone(coverage.product_finishes(card, dict(holo, number="092b/108")))
        self.assertIsNone(coverage.product_finishes(card, dict(holo, subtypes=["Normal"])))
        self.assertIsNone(coverage.product_finishes(card, dict(holo, name="Trainers' Mail - 92a/122 (Holo)")))

    def test_offline_replay_uses_exact_source_bytes_without_mutating_evidence(self):
        original = self.report()
        before = self.evidence.read_bytes()
        comparison = coverage.replay(self.root, self.root / coverage.EVIDENCE)["sets"]["sample@initial"]
        self.assertEqual(comparison["cardRows"]["sample-001"]["replay"], original["cards"]["sample-001"])
        self.assertEqual(self.evidence.read_bytes(), before)
        (self.capture / "prices.json").write_bytes(b"{}")
        with self.assertRaisesRegex(ValueError, "Market prices bytes differ"):
            coverage.replay(self.root, self.capture)

    def test_recognizes_pattern_products_with_a_number_or_trainer_character_qualifier(self):
        cases = [
            ("Amarys", "Amarys - 093/131 (Poke Ball Pattern)", "Holofoil", {"pokeBall"}),
            ("Amarys", "Amarys (Poke Ball Pattern) - 093/131", "Holofoil", {"pokeBall"}),
            ("Amarys", "Amarys - 093/132 (Poke Ball Pattern)", "Holofoil", None),
            ("Professor's Research", "Professor's Research [Professor Oak] (Poke Ball Pattern)", "Holofoil", {"pokeBall"}),
            ("Professor's Research", "Professor's Research [Jumbo] (Poke Ball Pattern)", "Holofoil", None),
            ("Erika's Oddish", "Erika's Oddish (Energy Symbol Pattern)", "Reverse Holofoil", {"energy"}),
            ("Team Rocket's Zubat", "Team Rocket's Zubat (Team Rocket)", "Reverse Holofoil", {"team-rocket"}),
            ("Snivy", "Snivy (93)", "Normal", {"normal"}),
            ("Snivy", "Snivy (94)", "Normal", None),
            ("Serperior", "Serperior (93 Secret Rare)", "Holofoil", {"holo"}),
            ("Serperior", "Serperior (93 Full Art Secret Rare)", "Holofoil", {"holo"}),
            ("Serperior", "Serperior (Full Art)", "Holofoil", {"holo"}),
            ("Serperior", "Serperior (Stamped Full Art)", "Holofoil", None),
            ("Nidoran♂", "Nidoran♀ (93)", "Normal", None),
            ("Legendary Pyroduct", "Legendary Pyroduct - 093/131 (Left)", "Holofoil", {"holo"}),
            ("Legendary Pyroduct", "Legendary Pyroduct - 094/131 (Left)", "Holofoil", None),
            ("Bubbly Water Energy", "Bubbly W Energy", "Holofoil", {"holo"}),
            ("Bubbly Water Energy", "Bubbly G Energy", "Holofoil", None),
        ]
        for card, title, lane, expected in cases:
            with self.subTest(title=title):
                self.assertEqual(coverage.product_finishes(
                    {"name": card, "number": "093"},
                    {"name": title, "number": "93/131", "subtypes": [lane]},
                ), expected)

    def test_refuses_unresolved_or_uncited_rows_without_mutating_tables(self):
        evidence = self.reviewed()
        del evidence["resolutions"]["sample-003"]["citation"]
        del evidence["resolutions"]["market:99"]
        coverage.write_json(self.evidence, evidence)
        path = self.snapshot / "finish-minimums.json"
        before = path.read_bytes()
        with self.assertRaisesRegex(ValueError, "2 unresolved cards: sample-003, market:99"):
            coverage.certify(self.root, "sample")
        self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json")["sets"], {})
        self.assertEqual(path.read_bytes(), before)

    def test_cited_resolutions_certify_whole_set_and_retire_only_its_minimums(self):
        self.set_signed("sample-003", variantID="jumbo")
        coverage.write_json(self.evidence, self.reviewed())
        path = self.snapshot / "finish-coverage.json"
        self.assertEqual(coverage.certify(self.root, "sample"), 4)
        first = path.read_bytes()
        self.assertEqual(coverage.certify(self.root, "sample"), 4)
        self.assertEqual(first, path.read_bytes())
        result = json.loads(first)["sets"]["sample"]
        self.assertEqual(result["evidence"], self.evidence.relative_to(self.root).as_posix())
        self.assertEqual(result["cards"], {"sample-001": ["normal", "reverse"], "sample-002": ["holo"],
                                          "sample-003": ["holo"], "tcgplayer:14": ["pokeBall"]})
        self.assertEqual(set(coverage.read_json(self.snapshot / "finish-minimums.json")), {"other-1"})

    def test_edition_union_can_be_reviewed_but_cannot_become_an_exact_certificate(self):
        manifest_path = self.snapshot / "manifest.json"
        manifest = coverage.read_json(manifest_path)
        first_edition = manifest["entries"][0]
        first_edition["set"]["catalogID"] = {"providerID": "sample", "pokemonPrintRun": "firstEdition"}
        unlimited = deepcopy(first_edition)
        unlimited["set"]["catalogID"]["pokemonPrintRun"] = "unlimited"
        unlimited["resource"] = "sets/unlimited.json"
        unlimited_slots = [slot for slot in self.fixture["snapshot"] if slot["providerID"] != "sample-002"]
        coverage.write_json(self.snapshot / unlimited["resource"], unlimited_slots)
        manifest["entries"].append(unlimited)
        coverage.write_json(manifest_path, manifest)

        evidence = self.reviewed()
        self.assertIn("holo", evidence["cards"]["sample-002"]["checklist"])
        coverage.write_json(self.evidence, evidence)
        minimums = self.snapshot / "finish-minimums.json"
        before = minimums.read_bytes()

        with self.assertRaisesRegex(ValueError, "multiple print runs"):
            coverage.certify(self.root, "sample")

        self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json")["sets"], {})
        self.assertEqual(minimums.read_bytes(), before)

    def test_exact_certificate_cannot_skip_a_separately_reviewed_artwork_printing(self):
        coverage.write_json(self.evidence, self.reviewed())
        coverage.write_json(self.snapshot / "reviewed-artwork-printings.json", {
            "schemaVersion": 1, "families": [{"providerSetID": "sample"}],
        })
        with self.assertRaisesRegex(ValueError, "reviewed artwork printings outside the captured checklist"):
            coverage.certify(self.root, "sample")
        self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json")["sets"], {})

    def test_reviewed_unnumbered_energy_stays_outside_and_no_longer_blocks_the_set(self):
        coverage.write_json(self.evidence, self.reviewed())
        energy = self.snapshot / "reviewed-unnumbered-energy.json"
        coverage.write_json(energy, {"schemaVersion": 1, "families": [{"providerSetID": "sample", "cards": [
            {"providerID": "tcgplayer:900", "name": "Grass Energy", "finishProducts": {"normal": 900}}]}]})
        self.assertEqual(coverage.certify(self.root, "sample"), 4)
        cards = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]["cards"]
        self.assertNotIn("tcgplayer:900", cards)

    def test_certificate_refuses_a_card_that_is_also_reviewed_unnumbered_energy(self):
        coverage.write_json(self.evidence, self.reviewed())
        coverage.write_json(self.snapshot / "reviewed-unnumbered-energy.json", {"schemaVersion": 1, "families": [
            {"providerSetID": "sample", "cards": [{"providerID": "tcgplayer:14", "name": "Energy"}]}]})
        with self.assertRaisesRegex(ValueError, "would include reviewed unnumbered Energy"):
            coverage.certify(self.root, "sample")
        self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json")["sets"], {})

    def numbered_basic_energy(self, reviewed_name="Grass Energy"):
        """A checklist card the provider numbers, which a reviewed unnumbered Energy family also lists."""
        self.fixture["snapshot"].append({"providerID": "sample-005", "collectorNumber": "005", "name": "Grass Energy",
                                         "setID": {"providerID": "sample"}, "masterSetVariant": {"id": "normal"}})
        coverage.write_json(self.slots, self.fixture["snapshot"])
        coverage.write_json(self.snapshot / "reviewed-unnumbered-energy.json", {"schemaVersion": 1, "families": [
            {"providerSetID": "sample", "cards": [
                {"providerID": "sample-005", "name": reviewed_name, "finishProducts": {"normal": 905}}]}]})

    def test_numbered_basic_energy_in_the_reviewed_file_stays_outside_the_certificate(self):
        self.numbered_basic_energy()
        coverage.write_json(self.evidence, self.reviewed())
        self.assertEqual(coverage.certify(self.root, "sample"), 4)
        cards = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]["cards"]
        self.assertNotIn("sample-005", cards)

    def test_reviewed_energy_whose_name_differs_from_the_checklist_card_is_still_refused(self):
        self.numbered_basic_energy(reviewed_name="Fire Energy")
        coverage.write_json(self.evidence, self.reviewed())
        with self.assertRaisesRegex(ValueError, "would include reviewed unnumbered Energy"):
            coverage.certify(self.root, "sample")
        self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json")["sets"], {})

    def test_report_edits_cannot_remove_an_unmatched_product_or_clear_a_conflict(self):
        evidence = self.reviewed()
        removed = deepcopy(evidence)
        del removed["cards"]["market:99"]
        del removed["resolutions"]["market:99"]
        relabeled = deepcopy(evidence)
        relabeled["cards"]["sample-002"]["status"] = "agree"
        del relabeled["resolutions"]["sample-002"]
        for edited in (removed, relabeled):
            coverage.write_json(self.evidence, edited)
            with self.assertRaisesRegex(ValueError, "Report differs from the captured comparison"):
                coverage.certify(self.root, "sample")
        self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json")["sets"], {})

    def test_certification_requires_a_retained_comparison_receipt(self):
        coverage.write_json(self.evidence, self.reviewed())
        (self.capture / "receipt.json").unlink()
        with self.assertRaisesRegex(ValueError, "Missing captured comparison receipt"):
            coverage.certify(self.root, "sample")

    def test_cited_resolution_rejects_unknown_and_nonstandard_finish_ids(self):
        evidence = self.reviewed()
        for finish in ("holoo", "jumbo", "firstEdition", "foil", "pokemonStamp|holo|set-loog|"):
            with self.subTest(finish=finish):
                evidence["resolutions"]["sample-003"]["finishes"] = [finish]
                coverage.write_json(self.evidence, evidence)
                with self.assertRaisesRegex(ValueError, "sample-003 has unsupported standard Pokémon finishes"):
                    coverage.certify(self.root, "sample")
        self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json")["sets"], {})

    def test_signed_standard_membership_must_be_in_the_certificate(self):
        self.set_signed("sample-003", canonicalName="Éxample-Three", variantID="cosmos")
        evidence = self.reviewed()
        self.assertEqual(evidence["cards"]["sample-003"]["signedStandardFinishes"], ["cosmos"])
        coverage.write_json(self.evidence, evidence)
        with self.assertRaisesRegex(ValueError, "sample-003 omits signed standard finishes: cosmos"):
            coverage.certify(self.root, "sample")

        evidence["resolutions"]["sample-003"]["finishes"].append("cosmos")
        coverage.write_json(self.evidence, evidence)
        self.assertEqual(coverage.certify(self.root, "sample"), 4)
        result = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(result["cards"]["sample-003"], ["cosmos", "holo"])

    def test_mismatched_signed_name_blocks_capture_and_certification(self):
        mismatch = "Signed name 'Different Card' differs from checklist name 'Example Three' for sample-003"
        self.set_signed("sample-003", canonicalName="Different Card", normalNeedsReview=True)
        with self.assertRaisesRegex(ValueError, mismatch):
            self.report()
        self.assertFalse(self.capture.exists())

        self.set_signed("sample-003", variantID="cosmos")
        coverage.write_json(self.evidence, self.reviewed())
        self.set_signed("sample-003", canonicalName="Different Card", variantID="cosmos")
        with self.assertRaisesRegex(ValueError, mismatch):
            coverage.certify(self.root, "sample")
        self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json")["sets"], {})

    def test_refuses_report_for_changed_snapshot(self):
        coverage.write_json(self.evidence, self.reviewed())
        self.slots.write_bytes(self.slots.read_bytes() + b"\n")
        with self.assertRaisesRegex(ValueError, "checklist bytes"):
            coverage.certify(self.root, "sample")

    def test_certification_checks_retained_market_bytes(self):
        coverage.write_json(self.evidence, self.reviewed())
        prices = self.capture / "prices.json"
        prices.write_bytes(prices.read_bytes() + b"\n")
        with self.assertRaisesRegex(ValueError, "Market prices bytes differ"):
            coverage.certify(self.root, "sample")

    def test_certificate_cannot_override_an_unaudited_runtime_minimum(self):
        coverage.write_json(self.evidence, self.reviewed())
        path = self.snapshot / "finish-minimums.json"
        projection = coverage.read_json(path)
        projection["sample-002"]["minimum"].append("reverse")
        coverage.write_json(path, projection)
        with self.assertRaisesRegex(ValueError, "Bundled finish minimums differ from the audited source"):
            coverage.certify(self.root, "sample")

    def test_signed_normal_review_must_be_cleared_before_capture(self):
        self.set_signed("sample-001", normalNeedsReview=True)
        with self.assertRaisesRegex(ValueError, "Publisher input still marks Normal for review: sample-001"):
            self.report()
        self.assertFalse(self.capture.exists())

        self.set_signed("sample-001", normalNeedsReview=False)
        coverage.write_json(self.evidence, self.reviewed())
        self.set_signed("sample-001", normalNeedsReview=True)
        with self.assertRaisesRegex(ValueError, "Finish evidence changed"):
            coverage.certify(self.root, "sample")

    def test_ledger_only_membership_requires_specific_supersession_to_omit(self):
        self.historical_holo()
        reviewed = self.reviewed()
        row = reviewed["cards"]["sample-001"]
        self.assertEqual(row["legacyMinimum"], ["holo"])
        self.assertEqual(row["required"], ["holo", "reverse"])
        self.assertEqual(row["status"], "conflict")
        decision = {"finishes": ["normal", "reverse"], "normalReview": "include",
                    "citation": "https://example.com/retail-evidence", "reason": "Confirmed the two listed products."}
        reviewed["resolutions"]["sample-001"] = decision
        coverage.write_json(self.evidence, reviewed)
        with self.assertRaisesRegex(ValueError, "omits reviewed ledger finishes.*legacy-finish-evidence/holo"):
            coverage.certify(self.root, "sample")

        decision["supersedes"] = [
            {"source": "finish-minimums", "finish": "holo", "citation": decision["citation"], "reason": "Duplicate listing."},
        ]
        coverage.write_json(self.evidence, reviewed)
        with self.assertRaisesRegex(ValueError, "without matching omitted evidence"):
            coverage.certify(self.root, "sample")
        decision["supersedes"][0]["source"] = "legacy-finish-evidence"
        coverage.write_json(self.evidence, reviewed)
        self.assertEqual(coverage.certify(self.root, "sample"), 4)

    def test_historical_normal_needs_an_explicit_decision_and_can_certify(self):
        self.historical_holo()
        self.set_signed("sample-003", variantID="cosmos")
        reviewed = self.reviewed()
        decision = {"finishes": ["holo", "normal", "reverse"],
                    "citation": "https://example.com/retail-evidence", "reason": "Physical copies confirm all three finishes."}
        reviewed["resolutions"]["sample-001"] = decision
        reviewed["resolutions"]["sample-003"]["finishes"].append("cosmos")
        coverage.write_json(self.evidence, reviewed)
        with self.assertRaisesRegex(ValueError, "sample-001 needs a cited Normal review decision of include"):
            coverage.certify(self.root, "sample")
        decision["normalReview"] = "include"
        coverage.write_json(self.evidence, reviewed)
        self.assertEqual(coverage.certify(self.root, "sample"), 4)
        self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json"), self.fixture["certificate"])

    def test_historical_normal_review_blocks_automatic_acceptance_on_market_agreement(self):
        self.historical_holo()
        self.fixture["prices"]["results"][0]["subTypeName"] = "Holofoil"
        reviewed = self.reviewed()
        row = reviewed["cards"]["sample-001"]
        self.assertEqual(row["market"], row["required"])
        self.assertEqual(row["status"], "conflict")
        coverage.write_json(self.evidence, reviewed)
        with self.assertRaisesRegex(ValueError, "1 unresolved cards: sample-001"):
            coverage.certify(self.root, "sample")

    def test_every_bound_finish_input_invalidates_receipt_independently(self):
        coverage.write_json(self.evidence, self.reviewed())
        output = self.snapshot / "finish-coverage.json"
        self.assertEqual(coverage.certify(self.root, "sample"), 4)
        certified = output.read_bytes()
        vocabulary = self.snapshot / "finish-coverage-variants.json"
        for path, mutate in [
            (self.historical_path, self.historical_holo),
            (self.publisher, lambda: self.set_signed("sample-003", variantID="cosmos")),
            (vocabulary, lambda: coverage.write_json(vocabulary, ["holo", "normal", "reverse"])),
        ]:
            with self.subTest(path=path.name):
                before = path.read_bytes()
                mutate()
                with self.assertRaisesRegex(ValueError, "Finish evidence changed"):
                    coverage.certify(self.root, "sample")
                self.assertEqual(output.read_bytes(), certified)
                path.write_bytes(before)
        self.ledger[0]["required_minimum_finishes"] = "holo; reverse"
        with self.assertRaisesRegex(ValueError, "Finish evidence changed"):
            coverage.certify(self.root, "sample")
        self.assertEqual(output.read_bytes(), certified)

    def test_recapture_preserves_review_and_replays_after_evidence_and_checklist_change(self):
        coverage.write_json(self.evidence, self.reviewed())
        self.assertEqual(coverage.certify(self.root, "sample"), 4)
        before = {path: path.read_bytes() for path in self.capture.rglob("*") if path.is_file()}
        self.historical_holo()
        self.slots.write_bytes(self.slots.read_bytes() + b"\n")
        with self.assertRaisesRegex(ValueError, "choose a new --revision"):
            self.report()
        second = self.reviewed("recheck")
        self.assertNotEqual(second["finishEvidenceSHA256"], coverage.read_json(self.evidence)["finishEvidenceSHA256"])
        second["resolutions"]["sample-001"] = {
            "finishes": ["holo", "reverse"], "normalReview": "exclude",
            "citation": "https://example.com/retail-evidence", "reason": "Physical copies confirm both foil finishes.",
        }
        second_path = coverage.capture_directory(self.root, "sample", "recheck") / "report.json"
        coverage.write_json(second_path, second)
        with self.assertRaisesRegex(ValueError, "choose a new --revision"):
            self.report("recheck")
        self.assertEqual(coverage.certify(self.root, "sample", revision="recheck"), 4)
        replayed = coverage.replay(self.root, self.root / coverage.EVIDENCE)["sets"]
        self.assertEqual(set(replayed), {"sample@initial", "sample@recheck"})
        first_row = replayed["sample@initial"]["cardRows"]["sample-001"]
        self.assertEqual(first_row["baseline"], "agree")
        self.assertEqual(first_row["replay"]["status"], "conflict")
        for path, raw in before.items():
            self.assertEqual(path.read_bytes(), raw)

    def test_legacy_reports_still_replay_with_retained_market_bytes(self):
        original = self.report()
        legacy = self.root / "legacy"
        original["schemaVersion"] = 1
        del original["captureRevision"]
        del original["finishEvidenceSHA256"]
        coverage.write_json(legacy / "sample.json", original)
        for kind in ("products", "prices"):
            (legacy / f"55-{kind}.json").write_bytes((self.capture / f"{kind}.json").read_bytes())
        # Replay takes the directory of reports separately from the old market cache.
        reports = legacy / "reports"
        reports.mkdir()
        (legacy / "sample.json").rename(reports / "sample.json")
        self.historical_holo()
        self.slots.write_bytes(self.slots.read_bytes() + b"\n")
        with self.assertRaisesRegex(ValueError, "Bundled checklist bytes differ"):
            coverage.replay(self.root, reports, legacy)
        replay = coverage.replay(self.root, reports, legacy, legacy_snapshot=self.capture / "checklist")
        row = replay["sets"]["sample"]["cardRows"]["sample-001"]
        self.assertEqual(row["baseline"], "agree")
        self.assertEqual(row["replay"]["legacyMinimum"], ["holo"])

    def test_aggregate_projection_requires_path_and_matching_resource_bytes(self):
        for index, finish in [(2, "cosmos"), (0, "energy"), (0, "pokeBall")]:
            row = deepcopy(self.fixture["snapshot"][index])
            row["masterSetVariant"]["id"] = finish
            self.fixture["snapshot"].append(row)
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.historical["holoAggregates"] = {"sample-002": ["cosmos"]}
        self.historical["reverseAggregates"] = {"sample-001": ["energy", "pokeBall"]}
        sha256 = coverage.digest(self.slots.read_bytes())
        self.historical["aggregateChecklistSources"] = {"sets/another.json": sha256}
        coverage.write_json(self.historical_path, self.historical)
        wrong_path = self.report()["cards"]["sample-002"]["checklist"]
        self.assertEqual(wrong_path, ["cosmos", "holo", "normal"])

        self.historical["aggregateChecklistSources"] = {"sets/opaque.json": sha256}
        coverage.write_json(self.historical_path, self.historical)
        pinned = self.report("pinned")["cards"]
        self.assertEqual(pinned["sample-002"]["checklist"], ["cosmos", "normal"])
        self.assertEqual(pinned["sample-001"]["checklist"], ["energy", "normal", "pokeBall"])

        self.slots.write_bytes(self.slots.read_bytes() + b"\n")
        changed = self.report("changed")["cards"]
        self.assertEqual(changed["sample-002"]["checklist"], ["cosmos", "holo", "normal"])
        self.assertEqual(changed["sample-001"]["checklist"], ["energy", "normal", "pokeBall", "reverse"])


class FakeMarket:
    """An offline stand-in for SnapshotMarket keyed by group."""

    def __init__(self, groups, documents):
        self.build = "2026-11-10T20:00:00Z"
        self.directory = Path("fake-capture")
        self.groups = groups
        self.documents = documents

    def fetch(self, url, limit=None):
        if url == coverage.MARKER:
            return self.build.encode()
        if url == f"{coverage.BASE}/groups":
            return json.dumps({"success": True, "errors": [], "results": self.groups}).encode()
        group, resource = url.rsplit("/", 2)[-2:]
        return json.dumps(self.documents[int(group)][resource]).encode()

    def products(self, group_id, *, unnumbered=False):
        return coverage.numbered_products(self.fetch(f"{coverage.BASE}/{group_id}/products"),
                                          self.fetch(f"{coverage.BASE}/{group_id}/prices"), group_id,
                                          unnumbered=unnumbered)


class PokemonFinishCoverageBatchTests(unittest.TestCase):
    setUp = PokemonFinishCoverageTests.setUp
    fetch = PokemonFinishCoverageTests.fetch

    def market(self, extra=None):
        extra = {1840: {"name": "Deck Exclusives", "products": {"success": True, "errors": [], "results": self.deck},
                        "prices": {"success": True, "errors": [], "results": []}}, **(extra or {})}
        documents = {55: {"products": self.fixture["products"], "prices": self.fixture["prices"]}, **extra}
        groups = [{"groupId": 55, "name": "Sample Set", "categoryId": 3}]
        groups += [{"groupId": gid, "name": names["name"], "categoryId": 3}
                   for gid, names in extra.items()]
        return FakeMarket(groups, {gid: {k: v for k, v in docs.items() if k != "name"} for gid, docs in documents.items()})

    deck = []

    def holo_only(self, rarity="Ultra Rare", deck=()):
        """Give product 11 a captured rarity, list Deck Exclusives products, and return the reviewed rule."""
        for product in self.fixture["products"]["results"]:
            if product["productId"] == 11:
                product["extendedData"] = [field for field in product["extendedData"] if field["name"] != "Rarity"]
                product["extendedData"].append({"name": "Rarity", "value": rarity})
        self.deck = [{"productId": 900 + index, "categoryId": 3, "groupId": 1840, "name": name,
                      "extendedData": [{"name": "Number", "value": number}]} for index, (name, number) in enumerate(deck)]
        manifest = coverage.read_json(self.snapshot / "manifest.json")
        manifest["entries"][0]["officialCount"] = 4
        coverage.write_json(self.snapshot / "manifest.json", manifest)
        return self.convention(id="holo-only-evidence", rarities=["Secret Rare", "Ultra Rare"],
                               secondaryGroups=[{"groupID": 1840, "groupName": "Deck Exclusives"}])

    def batch(self, market=None, revision=None):
        path = self.root / "ledger.json"
        result = coverage.batch(self.root, None, path, certify_revision=revision, fetch_market=market or self.market())
        return result, catalog_exceptions.read_ledger(path)

    def keep_only(self, *card_ids, products=(11, 14)):
        self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"] if slot["providerID"] in card_ids]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.fixture["products"]["results"] = [row for row in self.fixture["products"]["results"]
                                               if row["productId"] in products]
        self.fixture["prices"]["results"] = [row for row in self.fixture["prices"]["results"]
                                             if row["productId"] in products]

    def subset_market(self, subset_number="RC1/RC25", extra_products=()):
        self.keep_only("sample-001", products=(11,))
        radiant = dict(self.fixture["snapshot"][0], providerID="sample-rc1", collectorNumber="RC1",
                       name="Example Radiant", masterSetVariant={"id": "holo"})
        self.fixture["snapshot"].append(radiant)
        coverage.write_json(self.slots, self.fixture["snapshot"])
        products = [{"productId": 70, "categoryId": 3, "groupId": 56, "name": "Example Radiant",
                     "extendedData": [{"name": "Number", "value": subset_number}]},
                    {"productId": 71, "categoryId": 3, "groupId": 56, "name": "Example One",
                     "extendedData": [{"name": "Number", "value": "1/4"}]}, *extra_products]
        prices = [{"productId": row["productId"], "subTypeName": "Holofoil", "marketPrice": 2.0} for row in products]
        market = self.market({56: {"name": "Sample Set: Radiant Collection",
                                   "products": {"success": True, "errors": [], "results": products},
                                   "prices": {"success": True, "errors": [], "results": prices}}})
        market.documents[3] = {"groups": {"success": True, "errors": [], "results": market.groups}}
        return market

    def review_subset(self, **overrides):
        entry = {"setID": "sample", "groupID": 56, "groupName": "Sample Set: Radiant Collection",
                 "numberPrefix": "RC", "reason": "The subset is sold in its own group.", **overrides}
        coverage.write_json(self.root / coverage.GROUP_LINKS, {"links": [], "subsetGroups": [entry]})

    def test_product_subset_compares_only_the_named_products_of_a_shared_group(self):
        self.keep_only("sample-001", "tcgplayer:14")
        shared = [dict(row, groupId=77) for row in self.fixture["products"]["results"]]
        shared.append({"productId": 80, "categoryId": 3, "groupId": 77, "name": "Unrelated Promo",
                       "extendedData": [{"name": "Number", "value": "009/099"}]})
        prices = self.fixture["prices"]["results"] + [{"productId": 80, "subTypeName": "Holofoil"}]
        market = self.market({77: {"name": "Miscellaneous Cards & Products",
                                   "products": {"success": True, "errors": [], "results": shared},
                                   "prices": {"success": True, "errors": [], "results": prices}}})
        self.fixture["products"]["results"], self.fixture["prices"]["results"] = [], []

        def review(product_ids):
            coverage.write_json(self.root / coverage.GROUP_LINKS, {"links": [], "productSubsets": [
                {"setID": "sample", "groupID": 77, "groupName": "Miscellaneous Cards & Products",
                 "productIDs": product_ids, "reason": "The set is sold inside a shared group."}]})
        review([11, 14])
        result, rows = self.batch(market, revision="products")
        self.assertEqual((result["newlyCertified"], rows), (["sample"], []), "Product 80 is never compared")
        archived = coverage.capture_directory(self.root, "sample", "products")
        self.assertEqual(coverage.read_json(archived / "report.json")["tcgplayerProductScope"], [11, 14])
        replayed = coverage.replay(self.root, archived)["sets"]["sample@products"]
        self.assertEqual(replayed["cardRows"]["sample-001"]["replay"]["status"], "agree")
        self.setUp()
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["products"]["results"], self.fixture["prices"]["results"] = [], []
        review([11, 14, 99])
        with self.assertRaisesRegex(ValueError, "no longer listed exactly"):
            self.batch(market)
        review([11, 14, 14])
        with self.assertRaisesRegex(ValueError, "Invalid reviewed product subset"):
            self.batch(market)

    def test_subset_group_adds_only_its_prefixed_numbers_and_certifies(self):
        market = self.subset_market()
        _, rows = self.batch(market)
        self.assertEqual([(row["identity"], row["reason"]) for row in rows], [("sample-rc1", "unmatchedMarket")],
                         "Without a reviewed subset group the subset card has no product")
        self.review_subset()
        result, rows = self.batch(market, revision="subset")
        self.assertEqual((result["newlyCertified"], rows), (["sample"], []),
                         "Group 56's unprefixed 1/4 product is ignored, not compared")
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["tcgplayerSubsetGroups"], [{"groupID": 56, "numberPrefix": "RC"}])
        self.assertEqual(certificate["cards"]["sample-rc1"], ["holo"])
        archived = coverage.capture_directory(self.root, "sample", "subset")
        replayed = coverage.replay(self.root, archived)["sets"]["sample@subset"]
        self.assertEqual(replayed["cardRows"]["sample-rc1"]["replay"]["status"], "agree")
        self.assertEqual(replayed["cardRows"]["sample-rc1"]["replay"]["products"][0]["groupId"], 56,
                         "A subset product keeps its source group")
        self.review_subset(numberPrefix="SV")
        with self.assertRaisesRegex(ValueError, "differ from the reviewed group links"):
            coverage.replay(self.root, archived)

    def test_subset_group_refuses_collisions_renames_and_unreviewed_evidence(self):
        self.review_subset()
        market = self.subset_market(extra_products=[{"productId": 72, "categoryId": 3, "groupId": 56,
            "name": "Example Radiant", "extendedData": [{"name": "Number", "value": "RC1/RC25"}]}])
        market.documents[55]["products"]["results"].append({"productId": 73, "categoryId": 3, "groupId": 55,
            "name": "Example Radiant", "extendedData": [{"name": "Number", "value": "RC1/RC25"}]})
        with self.assertRaisesRegex(ValueError, "also sold in the main group"):
            self.batch(market)

        self.setUp()
        self.review_subset(groupName="Renamed")
        with self.assertRaisesRegex(ValueError, "no longer uniquely named"):
            self.batch(self.subset_market())

        self.setUp()
        self.review_subset(numberPrefix="rc")
        with self.assertRaisesRegex(ValueError, "Invalid reviewed subset group"):
            self.batch(self.subset_market())

        self.setUp()
        market = self.subset_market()
        self.review_subset()
        coverage.report(self.root, "sample", 55, market.fetch, revision="subset")
        self.review_subset(numberPrefix="SV")
        with self.assertRaisesRegex(ValueError, "subset groups differ"):
            coverage.certify(self.root, "sample", revision="subset")

    def test_report_all_ledgers_each_pending_card_with_one_reason_and_writes_nothing(self):
        coverage_path = self.snapshot / "finish-coverage.json"
        before = coverage_path.read_bytes()
        result, rows = self.batch()
        self.assertEqual(result["statuses"], {"sample": "pending"})
        self.assertEqual({row["identity"]: row["reason"] for row in rows}, {
            "sample-002": "normalNeedsReview", "sample-003": "unmatchedMarket",
            "sample/market:99": "unmatchedMarketProduct",
        })
        self.assertTrue(all(row["game"] == "pokemon" and row["set"] == "sample" for row in rows))
        self.assertEqual(coverage_path.read_bytes(), before)
        self.assertFalse(self.capture.parent.exists())

    def test_certify_all_uses_unchanged_single_set_certification_for_fully_agreeing_sets(self):
        self.keep_only("sample-001", "tcgplayer:14")
        result, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        self.assertEqual(result["newlyCertified"], ["sample"])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"], {"sample-001": ["normal", "reverse"], "tcgplayer:14": ["pokeBall"]})
        self.assertEqual(certificate["tcgplayerGroupID"], 55)
        capture = coverage.capture_directory(self.root, "sample", "batch")
        self.assertEqual(coverage.read_json(capture / "report.json")["resolutions"], {})
        # The certificate replays through the ordinary single-set path, and a rerun is a no-op.
        self.assertEqual(coverage.certify(self.root, "sample", revision="batch"), 2)
        again, _ = self.batch(revision="batch")
        self.assertEqual(again["statuses"], {"sample": "certified"})
        self.assertEqual(again["newlyCertified"], [])

    def test_agreement_beyond_the_bundled_checklist_slots_is_certified_and_recorded(self):
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                    if slot["masterSetVariant"]["id"] != "reverse"]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.ledger.append({"provider_id": "sample-001", "set_id": "sample", "collector_number": "001",
                            "required_minimum_finishes": "reverse", "extra_observed_finishes_requiring_review": ""})
        coverage.write_json(self.snapshot / "finish-minimums.json", coverage.minimum_table(self.ledger, set()))
        result, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["normal", "reverse"])
        # The app's consistency test checks this difference against the evidence report.
        self.assertEqual(certificate["slotChanges"], {"sample-001": {"added": ["reverse"]}})

    def test_certificates_matching_their_slots_record_no_changes(self):
        self.keep_only("sample-001", "tcgplayer:14")
        self.batch(revision="batch")
        self.assertNotIn("slotChanges", coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"])

    def test_finish_differences_split_into_targetable_reasons(self):
        row = {"name": "A", "number": "1", "products": [{"productId": 1}], "normalNeedsReview": False,
               "status": "conflict"}
        cases = [(["normal"], ["normal", "reverse"], "marketExtraLane"),
                 (["normal", "reverse"], ["normal"], "standardFinishNotListed"),
                 (["cosmos", "holo"], ["holo"], "parallelFinishNotListed"),
                 (["normal"], ["holo"], "finishConflict"),
                 (["holo"], ["holo"], None)]
        for required, market, reason in cases:
            with self.subTest(required=required, market=market):
                self.assertEqual(coverage.card_reason("a-1", dict(row, required=required, market=market))[0], reason)
        self.assertEqual(coverage.card_reason("a-1", dict(row, required=["holo"], market=["holo"], products=[]))[0],
                         "unmatchedMarket")

    def test_set_level_blockers_replace_the_comparison(self):
        coverage.write_json(self.snapshot / "manifest.json", {"entries": [
            {"providerID": "sample", "resource": "sets/opaque.json",
             "set": {"name": "Sample Set", "catalogID": {"pokemonPrintRun": "firstEdition"}}},
            {"providerID": "sample", "resource": "sets/opaque.json",
             "set": {"name": "Sample Set", "catalogID": {"pokemonPrintRun": "unlimited"}}},
        ]})
        _, rows = self.batch()
        self.assertEqual({row["reason"] for row in rows}, {"multiplePrintRuns"})
        self.assertIn("set:sample", {row["identity"] for row in rows})
        self.assertNotIn("sample/market:99", {row["identity"] for row in rows})

        unlinked = FakeMarket([{"groupId": 55, "name": "Another Set", "categoryId": 3}], {})
        _, rows = self.batch(unlinked)
        self.assertEqual({row["reason"] for row in rows}, {"noMarketGroup", "multiplePrintRuns"})

    def test_certificates_must_match_the_apps_reviewed_physical_objects(self):
        objects = self.root / coverage.REVIEWED_OBJECTS
        sets = {"sample": {"cards": {"sample-001": ["normal", "pokemonObject|reverse||"]}}}
        self.assertEqual(coverage.reviewed_object_mismatches(self.root, sets), [], "No file, nothing to compare")
        coverage.write_json(objects, {"schemaVersion": 1, "cards": {
            "sample-001": ["pokemonObject|reverse||", "normal"], "other-1": ["holo"]}})
        self.assertEqual(coverage.reviewed_object_mismatches(self.root, sets), [], "Order does not matter")
        sets["sample"]["cards"]["sample-001"] = ["normal", "reverse"]
        self.assertEqual(coverage.reviewed_object_mismatches(self.root, sets), ["sample-001"])
        with self.assertRaisesRegex(ValueError, "reviewed physical objects: sample-001"):
            coverage.require_reviewed_objects(self.root, sets)
        coverage.write_json(self.snapshot / "finish-coverage.json", {"schemaVersion": 1, "sets": {
            "sample": {"tcgplayerGroupID": 55, "evidence": "e", "cards": {"sample-001": ["normal", "reverse"]}}}})
        with self.assertRaisesRegex(ValueError, "reviewed physical objects"):
            self.batch()
        coverage.write_json(objects, {"schemaVersion": 1, "cards": {"sample-001": []}})
        with self.assertRaisesRegex(ValueError, "Unsupported reviewed physical objects"):
            coverage.reviewed_object_mismatches(self.root, sets)

    def test_certificates_must_offer_the_apps_reviewed_parallels(self):
        objects = self.root / coverage.REVIEWED_OBJECTS
        sets = {"sample": {"cards": {"sample-001": ["normal", "reverse"], "sample-002": ["cosmos", "normal"]}}}
        coverage.write_json(objects, {"schemaVersion": 1, "cards": {}, "parallels": {
            "sample-001": {"finish": "cosmos", "productId": 1}, "sample-002": {"finish": "cosmos", "productId": 2},
            "other-1": {"finish": "cosmos", "productId": 3}}})
        self.assertEqual(coverage.reviewed_object_mismatches(self.root, sets), ["sample-001"])
        sets["sample"]["cards"]["sample-001"].insert(0, "cosmos")
        self.assertEqual(coverage.reviewed_object_mismatches(self.root, sets), [])
        coverage.write_json(objects, {"schemaVersion": 1, "cards": {}, "parallels": {"sample-001": {"finish": "cosmos"}}})
        with self.assertRaisesRegex(ValueError, "Unsupported reviewed physical objects"):
            coverage.reviewed_object_mismatches(self.root, sets)

    def test_a_reviewed_duplicate_set_is_skipped_only_while_every_card_has_its_twin(self):
        copy = self.snapshot / "sets/copy.json"
        coverage.write_json(copy, [{"providerID": "copy-1a", "collectorNumber": "1", "name": "EXAMPLE-one",
                                    "setID": {"providerID": "copy"}, "masterSetVariant": {"id": "normal"}}])
        manifest = coverage.read_json(self.snapshot / "manifest.json")
        manifest["entries"].append({"providerID": "copy", "resource": "sets/copy.json", "set": {"name": "Copy Set"}})
        coverage.write_json(self.snapshot / "manifest.json", manifest)
        groups = self.root / coverage.GROUP_LINKS
        declaration = {"setID": "copy", "cards": {"copy-1a": "sample-001"}, "reason": "r", "approval": "a"}
        _, rows = self.batch()
        self.assertIn("set:copy", {row["identity"] for row in rows}, "Without review the copy has no market group")

        coverage.write_json(groups, {"duplicateSets": [declaration]})
        result, rows = self.batch()
        self.assertEqual(result["statuses"]["copy"], "duplicate")
        self.assertFalse([row for row in rows if row["identity"] == "set:copy" or row["identity"].startswith("copy-")])
        self.assertEqual(json.loads((self.root / "ledger.json").read_text())["source"]["duplicateSets"], ["copy"])

        for broken in ({"copy-1a": "sample-002"}, {"copy-1a": "copy-1a"}, {"copy-1a": "sample-001", "copy-2": "sample-001"},
                       {}):
            coverage.write_json(groups, {"duplicateSets": [dict(declaration, cards=broken)]})
            with self.assertRaises(ValueError, msg=broken):
                self.batch()
        coverage.write_json(groups, {"duplicateSets": [dict(declaration, approval=" ")]})
        with self.assertRaises(ValueError):
            self.batch()

    def test_reviewed_group_links_replace_automatic_links_and_pin_the_group_name(self):
        entries = [{"providerID": "sample", "set": {"name": "Sample Set", "code": "SMP"}}]
        groups = [{"groupId": 55, "name": "Sample Set"}, {"groupId": 56, "name": "SMP Trainer Kit", "abbreviation": "SMP"},
                  {"groupId": 57, "name": "Prefixed - Sample"}]
        self.assertEqual(coverage.group_links(groups, entries)["sample"], {55, 56})
        reviewed = {"links": [{"setID": "sample", "groupID": 55, "groupName": "Sample Set", "reason": "Exact name."}]}
        self.assertEqual(coverage.group_links(groups, entries, reviewed)["sample"], {55})
        with self.assertRaisesRegex(ValueError, "no longer named"):
            coverage.group_links(groups, entries, {"links": [dict(reviewed["links"][0], groupName="Renamed")]})
        with self.assertRaisesRegex(ValueError, "duplicate"):
            coverage.group_links(groups, entries, {"links": reviewed["links"] * 2})
        with self.assertRaisesRegex(ValueError, "Invalid"):
            coverage.group_links(groups, entries, {"links": [dict(reviewed["links"][0], reason="")]})

    def test_shining_fates_shiny_vault_selects_its_own_group_only(self):
        reviewed = coverage.read_json(Path(__file__).resolve().parents[2] / coverage.GROUP_LINKS)
        link, = [link for link in reviewed["links"] if link["setID"] == "swsh4.5sv"]
        entries = [
            {"providerID": "swsh4.5", "set": {"name": "Shining Fates", "code": "SHF"}},
            {"providerID": "swsh4.5sv", "set": {"name": "Shining Fates Shiny Vault", "code": "SHF"}},
        ]
        groups = [
            {"groupId": 2754, "name": "Shining Fates", "abbreviation": "SHF"},
            {"groupId": 2781, "name": "Shining Fates: Shiny Vault", "abbreviation": "SHFSV"},
        ]
        self.assertEqual(coverage.group_links(groups, entries, {"links": [link]}), {
            "swsh4.5": {2754}, "swsh4.5sv": {2781},
        })
        with self.assertRaisesRegex(ValueError, "no longer named"):
            coverage.group_links(groups[:1] + [dict(groups[1], name="Shining Fates")], entries, {"links": [link]})

    def conventions(self, **conventions):
        coverage.write_json(self.root / coverage.Conventions.PATH, {"schemaVersion": 1, **conventions})

    def convention(self, **fields):
        return {"id": "test", "decision": "Test convention.", "sources": ["https://example.com"], **fields}

    def lane_prices(self, product_id, lanes):
        self.fixture["prices"]["results"] = [row for row in self.fixture["prices"]["results"]
                                             if row["productId"] != product_id]
        self.fixture["prices"]["results"] += [{"productId": product_id, "subTypeName": lane, "marketPrice": price}
                                              for lane, price in lanes.items()]

    def test_reverse_lane_convention_needs_a_sold_reverse_on_the_cards_own_product(self):
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                    if slot["masterSetVariant"]["id"] != "reverse"]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        for price, certified in ((None, False), (0, False), (0.25, True)):
            with self.subTest(price=price):
                self.setUp()
                self.keep_only("sample-001", "tcgplayer:14")
                self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                            if slot["masterSetVariant"]["id"] != "reverse"]
                coverage.write_json(self.slots, self.fixture["snapshot"])
                self.lane_prices(11, {"Normal": 0.5, "Reverse Holofoil": price})
                self.conventions(reverseLane=self.convention(excludeSetIDs=[]))
                result, rows = self.batch(revision="batch")
                if not certified:
                    self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                                     [("sample-001", "marketExtraLane")])
                    continue
                self.assertEqual(rows, [])
                certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
                self.assertEqual(certificate["cards"]["sample-001"], ["normal", "reverse"])
                self.assertEqual(certificate["slotChanges"]["sample-001"], {"added": ["reverse"]})
        self.setUp()
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                    if slot["masterSetVariant"]["id"] != "reverse"]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.conventions(reverseLane=self.convention(excludeSetIDs=["sample"]))
        _, rows = self.batch()
        self.assertEqual([row["reason"] for row in rows], ["marketExtraLane"], "An excluded set keeps the row open")

    def test_normal_placeholder_convention_excludes_an_unsold_historical_normal(self):
        self.keep_only("sample-001", "tcgplayer:14")
        self.historical["cards"] = {"sample-001": {"setID": "sample", "number": "001", "minimum": ["reverse"],
                                                   "normalNeedsReview": True}}
        coverage.write_json(self.historical_path, self.historical)
        self.lane_prices(11, {"Reverse Holofoil": 1.0})
        _, rows = self.batch()
        self.assertEqual([row["reason"] for row in rows], ["normalNeedsReview"], "No convention, no decision")
        self.conventions(historicalNormalPlaceholder=self.convention(setIDs=["sample"]), holoOnlyEvidence=self.holo_only())
        result, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["reverse"])
        self.assertEqual(certificate["slotChanges"]["sample-001"], {"removed": ["normal"]})
        report_value = coverage.read_json(coverage.capture_directory(self.root, "sample", "batch") / "report.json")
        self.assertEqual(report_value["resolutions"]["sample-001"]["normalReview"], "exclude")

    def test_normal_placeholder_convention_keeps_a_sold_normal_open(self):
        self.keep_only("sample-001", "tcgplayer:14")
        self.historical["cards"] = {"sample-001": {"setID": "sample", "number": "001", "minimum": ["reverse"],
                                                   "normalNeedsReview": True}}
        coverage.write_json(self.historical_path, self.historical)
        self.conventions(historicalNormalPlaceholder=self.convention(setIDs=["sample"]))
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows], [("sample-001", "normalNeedsReview")])

    def deck_normal_setup(self, title="Example One - 1/4", lanes=("Normal",), entry=None):
        self.keep_only("sample-001", "tcgplayer:14")
        self.historical["cards"] = {"sample-001": {"setID": "sample", "number": "001", "minimum": ["reverse"],
                                                   "normalNeedsReview": True}}
        coverage.write_json(self.historical_path, self.historical)
        self.lane_prices(11, {"Reverse Holofoil": 1.0})
        self.deck = [{"productId": 90, "categoryId": 3, "groupId": 1840, "name": title,
                      "extendedData": [{"name": "Number", "value": "001/004"}]}]
        card = {"groupID": 1840, "productId": 90, "title": "Example One - 1/4", **(entry or {})}
        self.conventions(reviewedNormalPrintings=self.convention(id="deck-exclusive-normal", cards={"sample-001": card}))
        market = self.market()
        market.documents[1840]["prices"]["results"] = [{"productId": 90, "subTypeName": lane} for lane in lanes]
        return market

    def reviewed_holo_only_setup(self, entry=None, deck=(), lanes=None):
        self.keep_only("sample-001", "tcgplayer:14")
        self.historical["cards"] = {"sample-001": {"setID": "sample", "number": "001", "minimum": ["reverse"],
                                                   "normalNeedsReview": True}}
        coverage.write_json(self.historical_path, self.historical)
        self.lane_prices(11, lanes or {"Reverse Holofoil": 1.0})
        holo_only = self.holo_only(rarity="Holo Rare", deck=deck)
        card = {"number": "1", "name": "Example One", **(entry or {})}
        self.conventions(holoOnlyEvidence=holo_only, reviewedHoloOnly=self.convention(
            id="reviewed-holo-only", cards={"sample-001": card}))

    def test_reviewed_holo_only_reads_a_lone_normal_slot_as_holo(self):
        self.holo_placeholder_card({"Holofoil": 4.0})
        holo_only = self.holo_only(rarity="Rare Ace")
        self.conventions(holoOnlyEvidence=holo_only, reviewedHoloOnly=self.convention(
            id="reviewed-holo-only", cards={"sample-001": {"number": "1", "name": "Example One"}}))
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["holo"])
        self.setUp()
        self.holo_placeholder_card({"Holofoil": 4.0})
        self.conventions(holoOnlyEvidence=self.holo_only(rarity="Rare Ace", deck=[("Example One - 1/4", "001/004")]),
                         reviewedHoloOnly=self.convention(
                             id="reviewed-holo-only", cards={"sample-001": {"number": "1", "name": "Example One"}}))
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows], [("sample-001", "finishConflict")],
                         "A Deck Exclusives non-holo copy blocks the rule")

    def test_reviewed_normal_printing_proves_a_kept_normal_the_group_does_not_sell(self):
        self.holo_placeholder_card({"Holofoil": 4.0, "Reverse Holofoil": 1.0})
        self.holo_only(rarity="Holo Rare")
        self.deck = [{"productId": 90, "categoryId": 3, "groupId": 1840, "name": "Example One - 1/4",
                      "extendedData": [{"name": "Number", "value": "001/004"}]}]
        conventions = dict(
            holoRareParallel=self.convention(id="holo-rare-parallel", setIDs=["sample"], rarities=["Holo Rare"]),
            reverseLane=self.convention(excludeSetIDs=[]),
            reviewedNormalPrintings=self.convention(id="deck-exclusive-normal", cards={
                "sample-001": {"groupID": 1840, "productId": 90, "title": "Example One - 1/4"}}))
        self.conventions(**conventions)
        market = self.market()
        market.documents[1840]["prices"]["results"] = [{"productId": 90, "subTypeName": "Normal"}]
        _, rows = self.batch(market, revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["holo", "normal", "reverse"])
        self.setUp()
        self.holo_placeholder_card({"Holofoil": 4.0, "Reverse Holofoil": 1.0})
        self.holo_only(rarity="Holo Rare")
        self.deck = [{"productId": 90, "categoryId": 3, "groupId": 1840, "name": "Example One - 1/4 (Staff)",
                      "extendedData": [{"name": "Number", "value": "001/004"}]}]
        self.conventions(**conventions)
        market = self.market()
        market.documents[1840]["prices"]["results"] = [{"productId": 90, "subTypeName": "Normal"}]
        _, rows = self.batch(market)
        self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                         [("sample-001", "standardFinishNotListed")], "A changed title proves nothing")

    def test_reviewed_holo_only_excludes_a_flagged_normal(self):
        self.reviewed_holo_only_setup()
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertNotIn("normal", certificate["cards"]["sample-001"])
        resolution = coverage.read_json(coverage.capture_directory(self.root, "sample", "batch") / "report.json")[
            "resolutions"]["sample-001"]
        self.assertEqual((resolution["normalReview"], resolution["conventions"]), ("exclude", ["reviewed-holo-only"]))

    def test_reviewed_holo_only_needs_number_name_no_deck_print_and_no_normal_lane(self):
        cases = {"another number": dict(entry={"number": "2"}),
                 "another name": dict(entry={"name": "Example Two"}),
                 "a Deck Exclusives non-holo": dict(deck=[("Example One - 1/4", "001/004")]),
                 "a Normal lane": dict(lanes={"Reverse Holofoil": 1.0, "Normal": 0.5})}
        for label, overrides in cases.items():
            with self.subTest(label):
                self.setUp()
                self.reviewed_holo_only_setup(**overrides)
                _, rows = self.batch()
                self.assertIn(("sample-001", "normalNeedsReview"), [(row["identity"], row["reason"]) for row in rows])

    def test_reviewed_product_match_binds_only_the_title_number_and_lanes_the_reviewer_saw(self):
        cards = {"sample-1": {"name": "Grass Energy", "number": "1", "checklist": ["normal", "reverse"]}}
        product = {"productId": 31, "name": "Basic Grass Energy - 001", "number": "001",
                   "subtypes": ["Normal", "Reverse Holofoil"]}
        match = {31: {"cardID": "sample-1", "title": "Basic Grass Energy - 001", "number": "001",
                      "lanes": ["Normal", "Reverse Holofoil"]}}
        comparison = coverage.compare(cards, {}, {"1": [product]})
        self.assertEqual(comparison["market:product:31"]["status"], "unmatched", "The name matcher cannot read it")
        comparison = coverage.compare(cards, {}, {"1": [product]}, product_matches=match)
        self.assertEqual((comparison["sample-1"]["status"], comparison["sample-1"]["market"]),
                         ("agree", ["normal", "reverse"]))
        self.assertNotIn("market:product:31", comparison)
        for label, changed in {"title": dict(product, name="Basic Grass Energy - 001 (Holo)"),
                               "number": dict(product, number="002"),
                               "lanes": dict(product, subtypes=["Holofoil", "Normal", "Reverse Holofoil"])}.items():
            with self.subTest(label):
                comparison = coverage.compare(cards, {}, {"1": [changed]}, product_matches=match)
                self.assertNotEqual(comparison["sample-1"]["status"], "agree")
        other = {31: dict(match[31], cardID="sample-9")}
        comparison = coverage.compare(cards, {}, {"1": [product]}, product_matches=other)
        self.assertIn("market:product:31", comparison, "A card at another number is never bound")

    def test_unnumbered_product_binds_only_through_a_reviewed_match(self):
        def document(rows):
            return json.dumps({"success": True, "errors": [], "results": rows}).encode()
        products = document([{"productId": 41, "name": "Bulbasaur", "categoryId": 3, "groupId": 7, "extendedData": []},
                             {"productId": 42, "name": "Bulbasaur (Blue Border)", "categoryId": 3, "groupId": 7,
                              "extendedData": []}])
        prices = document([{"productId": 41, "subTypeName": "Normal", "marketPrice": 1.0},
                           {"productId": 42, "subTypeName": "Normal", "marketPrice": 2.0}])
        self.assertEqual(coverage.numbered_products(products, prices, 7), {}, "Unnumbered products stay out by default")
        market = coverage.numbered_products(products, prices, 7, unnumbered=True)
        self.assertEqual(sorted(product["productId"] for product in market[""]), [41, 42])
        plain, blue = "pokemonStamp|normal|bulbasaur|", "pokemonStamp|normal|bulbasaur,pokeball|blue-border"
        cards = {"mfb-1": {"name": "Bulbasaur", "number": "1", "checklist": [blue, plain]}}
        comparison = coverage.compare(cards, {}, market)
        self.assertEqual(comparison["mfb-1"]["status"], "unmatched")
        self.assertEqual(set(comparison), {"mfb-1"}, "An unreviewed unnumbered product is never reported")
        match = {41: {"cardID": "mfb-1", "title": "Bulbasaur", "number": "", "unnumbered": True,
                      "lanes": ["Normal"], "physicalFinish": plain},
                 42: {"cardID": "mfb-1", "title": "Bulbasaur (Blue Border)", "number": "", "unnumbered": True,
                      "lanes": ["Normal"], "physicalFinish": blue}}
        comparison = coverage.compare(cards, {}, market, product_matches=match)
        self.assertEqual((comparison["mfb-1"]["status"], comparison["mfb-1"]["market"]), ("agree", [blue, plain]))
        renamed = {"": [dict(market[""][0], name="Bulbasaur (Holo)"), market[""][1]]}
        comparison = coverage.compare(cards, {}, renamed, product_matches=match)
        self.assertEqual(comparison["mfb-1"]["market"], [blue], "A changed title no longer binds")

    def test_reviewed_product_match_allows_an_empty_number_only_when_marked_unnumbered(self):
        entry = {"setID": "mfb", "groupID": 7, "cardID": "mfb-1", "title": "Bulbasaur", "lanes": ["Normal"]}
        def scope(**fields):
            self.conventions(reviewedProductMatches=self.convention(
                id="reviewed-product-match", products={"41": dict(entry, **fields)}))
            return coverage.reviewed_product_match_scope(self.root, "mfb", 7)
        self.assertIn(41, scope(number="", unnumbered=True)["products"])
        for label, fields in {"empty number unmarked": dict(number=""),
                              "marked but numbered": dict(number="1/34", unnumbered=True),
                              "no number": dict()}.items():
            with self.subTest(label), self.assertRaises(ValueError):
                scope(**fields)

    def test_reviewed_market_lane_mislabel_ignores_only_the_named_products_normal_lane(self):
        def setup(entry):
            self.setUp()
            self.keep_only("sample-001", "tcgplayer:14")
            self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                        if slot["providerID"] != "sample-001" or slot["masterSetVariant"]["id"] == "reverse"]
            coverage.write_json(self.slots, self.fixture["snapshot"])
            self.lane_prices(11, {"Reverse Holofoil": 1.0, "Normal": 1.1})
            self.conventions(reviewedMarketLaneMislabels=self.convention(
                id="reviewed-market-lane-mislabel", cards={"sample-001": entry}))
        setup({"productIds": [11], "evidence": "Printed holographic only; same price under both lanes"})
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["reverse"])
        for label, entry in {"another product": {"productIds": [12], "evidence": "x"},
                             "no evidence": {"productIds": [11]}}.items():
            with self.subTest(label):
                setup(entry)
                _, rows = self.batch()
                self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                                 [("sample-001", "marketExtraLane")])

    def test_reviewed_market_lane_mislabel_ignores_another_lane_only_with_high_confidence_research(self):
        def setup(entry):
            self.setUp()
            self.keep_only("sample-001", "tcgplayer:14")
            self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                        if slot["providerID"] != "sample-001" or slot["masterSetVariant"]["id"] == "normal"]
            coverage.write_json(self.slots, self.fixture["snapshot"])
            self.lane_prices(11, {"Normal": 0.5, "Reverse Holofoil": 1.0})
            self.conventions(reviewedMarketLaneMislabels=self.convention(
                id="reviewed-market-lane-mislabel", cards={"sample-001": entry}))
        entry = {"productIds": [11], "lane": "Reverse Holofoil", "confidence": "high",
                 "evidence": "This Energy was printed only non-holo in English", "source": "https://example.com/set"}
        setup(entry)
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["normal"])
        setup(dict(entry, productIds=[12]))
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows], [("sample-001", "marketExtraLane")],
                         "A product the reviewer did not name still sells the lane")
        for label, changed in {"medium confidence": dict(entry, confidence="medium"),
                               "no source": {key: value for key, value in entry.items() if key != "source"},
                               "unknown lane": dict(entry, lane="Foil")}.items():
            with self.subTest(label):
                setup(changed)
                with self.assertRaisesRegex(ValueError, "Invalid reviewed market lane mislabel"):
                    self.batch()

    def test_market_product_bound_to_another_card_is_excluded_only_while_every_lane_is_claimed(self):
        def setup(bindings, lanes=("Holofoil",)):
            self.setUp()
            self.keep_only("sample-001", "tcgplayer:14", products=(11, 14, 15))
            self.lane_prices(15, {lane: 1.0 for lane in lanes})
            coverage.write_json(self.root / "publisher/pokemon-stamp-bindings.json", {"schemaVersion": 1, "bindings": [
                {"cardID": "other-1", "variantID": variant, "ruleID": "R1", "groupId": 55, "productId": 15,
                 "lane": lane, "matchedTitle": "An Unmatched Number", **extra} for variant, lane, extra in bindings]})
            self.conventions(stampSidePrintBindings=self.convention(
                id="stamp-side-print-binding", bindingsFile="publisher/pokemon-stamp-bindings.json"))
        unmatched = [("sample/market:99", "unmatchedMarketProduct")]
        setup([("pokemonStamp|holo|gamestop|", "Holofoil", {})])
        result, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        report_value = coverage.read_json(coverage.capture_directory(self.root, "sample", "batch") / "report.json")
        resolution = report_value["resolutions"]["market:99"]
        self.assertEqual(resolution["conventions"], ["stamp-side-print-binding"])
        self.assertIn("other-1 pokemonStamp|holo|gamestop|", resolution["reason"])
        for label, bindings, lanes in (
                ("another lane still unclaimed", [("pokemonStamp|holo|gamestop|", "Holofoil", {})], ("Holofoil", "Normal")),
                ("title changed", [("pokemonStamp|holo|gamestop|", "Holofoil", {"matchedTitle": "Other Title"})], ("Holofoil",)),
                ("other group", [("pokemonStamp|holo|gamestop|", "Holofoil", {"groupId": 56})], ("Holofoil",))):
            with self.subTest(label):
                setup(bindings, lanes)
                _, rows = self.batch()
                self.assertEqual([(row["identity"], row["reason"]) for row in rows], unmatched)

    def test_reviewed_slot_addition_adds_a_printing_only_while_the_market_proves_it(self):
        stamp = "pokemonStamp|holo|gamestop|"
        entry = {"finish": stamp, "productId": 70, "confidence": "high", "source": "https://example.com/decklist",
                 "evidence": "The deck print carries this card's number"}

        def setup(addition, binding=None):
            self.setUp()
            market = self.stamp_setup(binding=binding)
            self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                        if slot["masterSetVariant"]["id"] != stamp]
            coverage.write_json(self.slots, self.fixture["snapshot"])
            self.conventions(
                stampSidePrintBindings=self.convention(id="stamp-side-print-binding",
                                                       bindingsFile="publisher/pokemon-stamp-bindings.json"),
                reviewedSlotAdditions=self.convention(id="reviewed-slot-addition", cards={"sample-001": addition}))
            return market

        market = setup([entry])
        _, rows = self.batch(market, revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertIn(stamp, certificate["cards"]["sample-001"])
        self.assertEqual(certificate["slotChanges"]["sample-001"], {"added": [stamp]})
        market = setup([dict(entry, productId=71)])
        _, rows = self.batch(market, revision="batch")
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertNotIn(stamp, certificate["cards"]["sample-001"], "Another product's binding adds nothing")
        market = setup([entry], binding={"lane": "Normal"})
        _, rows = self.batch(market, revision="batch")
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertNotIn(stamp, certificate["cards"]["sample-001"], "A binding the capture no longer sells adds nothing")

        standard = {"finish": "holo", "confidence": "high", "source": "https://example.com/set",
                    "evidence": "Rare Holo in boosters"}

        def standard_setup(lanes, additions):
            self.setUp()
            self.keep_only("sample-001", "tcgplayer:14")
            self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"] if slot["providerID"] != "sample-001"
                                        or slot["masterSetVariant"]["id"] == "normal"]
            coverage.write_json(self.slots, self.fixture["snapshot"])
            self.lane_prices(11, lanes)
            self.conventions(reviewedSlotAdditions=self.convention(id="reviewed-slot-addition",
                                                                   cards={"sample-001": additions}))
        standard_setup({"Normal": 0.5, "Holofoil": 1.0}, [])
        _, rows = self.batch()
        self.assertEqual(len(rows), 1, "Without research the sold Holofoil lane stays open")
        standard_setup({"Normal": 0.5, "Holofoil": 1.0}, [standard])
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["holo", "normal"])
        standard_setup({"Normal": 0.5}, [standard])
        _, rows = self.batch(revision="batch")
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["normal"], "An unsold standard finish is never added")

        for label, changed in {"medium confidence": dict(entry, confidence="medium"),
                               "no source": {key: value for key, value in entry.items() if key != "source"},
                               "stamped without a product": {k: v for k, v in entry.items() if k != "productId"}}.items():
            with self.subTest(label):
                setup([changed])
                with self.assertRaisesRegex(ValueError, "Invalid reviewed slot addition"):
                    self.batch()

    def test_reviewed_checklist_removal_drops_a_cited_finish_no_lane_sells(self):
        self.keep_only("sample-001", "tcgplayer:14")
        self.lane_prices(11, {"Normal": 0.5})
        self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                    if slot["providerID"] != "sample-001" or slot["masterSetVariant"]["id"] in ("normal", "reverse")]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows], [("sample-001", "standardFinishNotListed")])
        removal = {"finish": "reverse", "evidence": "Never printed in English"}
        self.conventions(reviewedChecklistRemovals=self.convention(id="reviewed-checklist-removal",
                                                                   cards={"sample-001": removal}))
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual((certificate["cards"]["sample-001"], certificate["slotChanges"]["sample-001"]),
                         (["normal"], {"removed": ["reverse"]}))
        self.setUp()
        self.keep_only("sample-001", "tcgplayer:14")
        self.lane_prices(11, {"Normal": 0.5, "Reverse Holofoil": 1.0})
        self.conventions(reviewedChecklistRemovals=self.convention(id="reviewed-checklist-removal",
                                                                   cards={"sample-001": removal}))
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["normal", "reverse"], "A sold lane is never removed")

    def test_reviewed_lane_finish_reads_a_named_products_lane_as_the_cited_slots_finish(self):
        def setup():
            self.keep_only("sample-001", "tcgplayer:14")
            self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                        if slot["providerID"] != "sample-001" or slot["masterSetVariant"]["id"] == "normal"]
            self.fixture["snapshot"][0]["masterSetVariant"] = {"id": "holo"}
            coverage.write_json(self.slots, self.fixture["snapshot"])
            self.lane_prices(11, {"Holofoil": 1.0})

        entry = {"productIds": [11], "lane": "Holofoil", "finish": "reverse", "replacesSlot": "holo",
                 "evidence": "Every basic Energy was printed only as Reverse Holofoil"}
        setup()
        self.conventions(reviewedLaneFinishes=self.convention(id="reviewed-lane-finish", cards={"sample-001": entry}))
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["reverse"])
        cases = {"an unnamed product sells the lane": dict(entry, productIds=[99]),
                 "no evidence": {key: value for key, value in entry.items() if key != "evidence"},
                 "the slot is not listed": dict(entry, replacesSlot="normal")}
        for label, changed in cases.items():
            with self.subTest(label):
                self.setUp()
                setup()
                self.conventions(reviewedLaneFinishes=self.convention(id="reviewed-lane-finish",
                                                                      cards={"sample-001": changed}))
                _, rows = self.batch(revision="batch")
                self.assertEqual(rows, [])
                certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
                self.assertEqual(certificate["cards"]["sample-001"], ["holo"])

    def test_reviewed_unpriced_finish_certifies_only_high_confidence_cited_research(self):
        stamp = "pokemonStamp|normal|jason-klaczynski|"

        def setup(variants, lanes, entries):
            self.setUp()
            self.keep_only("sample-001", "tcgplayer:14")
            base = next(slot for slot in self.fixture["snapshot"] if slot["providerID"] == "sample-001")
            self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"] if slot["providerID"] != "sample-001"]
            self.fixture["snapshot"] += [dict(base, masterSetVariant={"id": variant}) for variant in variants]
            coverage.write_json(self.slots, self.fixture["snapshot"])
            self.lane_prices(11, lanes)
            self.conventions(reviewedUnpricedFinishes=self.convention(
                id="reviewed-unpriced-finish", cards={"sample-001": entries}))

        entry = {"finish": stamp, "confidence": "high", "source": "https://example.com/decklist",
                 "evidence": "2006 World Championships deck, Non-Holo silver border"}
        setup(["normal", stamp], {"Normal": 0.5}, [entry])
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["normal", stamp])

        setup(["normal", stamp], {"Normal": 0.5}, [])
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                         [("sample-001", "parallelFinishNotListed")], "Without research the slot stays open")

        replacing = dict(entry, replacesSlot="normal")
        setup(["holo", "normal"], {"Holofoil": 1.0}, [replacing])
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["holo", stamp], "The plain Normal is the deck print")

        setup(["holo", "normal"], {"Holofoil": 1.0, "Normal": 0.5}, [replacing])
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["holo", "normal"], "A sold Normal is never replaced")

        for label, changed in {"medium confidence": dict(entry, confidence="medium"),
                               "no source": {key: value for key, value in entry.items() if key != "source"},
                               "no evidence": {key: value for key, value in entry.items() if key != "evidence"},
                               "a standard finish replacing a slot": dict(entry, finish="holo", replacesSlot="normal"),
                               "a stamped finish naming a product": dict(entry, productId=12, groupID=55),
                               "a product without its group": dict(entry, finish="reverse", productId=12)}.items():
            with self.subTest(label):
                setup(["normal", stamp], {"Normal": 0.5}, [changed])
                with self.assertRaisesRegex(ValueError, "Invalid reviewed unpriced finish"):
                    self.batch()

    def test_reviewed_unpriced_standard_finish_needs_research_and_its_named_product_unpriced(self):
        def setup(entries, product_lanes=None):
            self.setUp()
            self.keep_only("sample-001", "tcgplayer:14")
            self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"] if slot["providerID"] != "sample-001"
                                        or slot["masterSetVariant"]["id"] in ("normal", "reverse")]
            coverage.write_json(self.slots, self.fixture["snapshot"])
            self.lane_prices(11, {"Normal": 0.5})
            self.deck = [{"productId": 90, "categoryId": 3, "groupId": 1840, "name": "Example One - 1/4 (Non-Holo)",
                          "extendedData": [{"name": "Number", "value": "001/004"}]}]
            self.deck_prices = [{"productId": 90, "subTypeName": lane} for lane in product_lanes or []]
            self.conventions(reviewedUnpricedFinishes=self.convention(
                id="reviewed-unpriced-finish", cards={"sample-001": entries}))
        reverse = {"finish": "reverse", "confidence": "high", "source": "https://example.com/set",
                   "evidence": "The set's reverse holos include this card"}
        setup([])
        _, rows = self.batch()
        self.assertEqual(len(rows), 1, "Without research the unsold Reverse stays open")
        setup([reverse])
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["normal", "reverse"])
        named = dict(reverse, productId=90, groupID=1840)
        for lanes, certified in (([], True), (["Reverse Holofoil"], False)):
            with self.subTest(lanes=lanes):
                setup([named], lanes)
                market = self.market({1840: {"name": "Deck Exclusives",
                                             "products": {"success": True, "errors": [], "results": self.deck},
                                             "prices": {"success": True, "errors": [], "results": self.deck_prices}}})
                _, rows = self.batch(market)
                self.assertEqual(rows == [], certified, "A named product must be listed with no price lane")

    def test_reviewed_product_match_binds_an_unpriced_product_only_as_its_physical_finish(self):
        cards = {"sample-1": {"name": "Alakazam", "number": "H01", "checklist": ["holo"]}}
        product = {"productId": 31, "name": "Alakazam (H1)", "number": "H01/H32", "subtypes": []}
        key = coverage.local_number(product["number"])
        comparison = coverage.compare(cards, {}, {key: [product]})
        self.assertIn("market:product:31", comparison, "A product with no price lane never matches by title")
        match = {31: {"cardID": "sample-1", "title": "Alakazam (H1)", "number": "H01/H32", "lanes": [],
                      "unpriced": True, "physicalFinish": "holo"}}
        comparison = coverage.compare(cards, {}, {key: [product]}, product_matches=match)
        self.assertEqual((comparison["sample-1"]["status"], comparison["sample-1"]["market"]), ("agree", ["holo"]))
        priced = {key: [dict(product, subtypes=["Holofoil"])]}
        comparison = coverage.compare(cards, {}, priced, product_matches=match)
        self.assertNotIn("sample-1", [key for key, row in comparison.items() if row.get("status") == "agree"],
                         "Once priced, the reviewed unpriced match no longer binds")

        entry = {"setID": "ecard3", "groupID": 7, "cardID": "ecard3-H01", "title": "Alakazam (H1)",
                 "number": "H01/H32"}

        def scope(**fields):
            self.conventions(reviewedProductMatches=self.convention(
                id="reviewed-product-match", products={"31": dict(entry, **fields)}))
            return coverage.reviewed_product_match_scope(self.root, "ecard3", 7)
        self.assertIn(31, scope(lanes=[], unpriced=True, physicalFinish="holo")["products"])
        for label, fields in {"no lanes unmarked": dict(lanes=[]),
                              "unpriced with lanes": dict(lanes=["Holofoil"], unpriced=True, physicalFinish="holo"),
                              "unpriced without a finish": dict(lanes=[], unpriced=True)}.items():
            with self.subTest(label), self.assertRaises(ValueError):
                scope(**fields)

    def add_holo_to_sample_one(self):
        self.keep_only("sample-001", "tcgplayer:14")
        slots = [slot for slot in self.fixture["snapshot"] if slot["providerID"] != "sample-001"
                 or slot["masterSetVariant"]["id"] in ("normal", "reverse")]
        reverse = next(slot for slot in slots
                       if slot["providerID"] == "sample-001" and slot["masterSetVariant"]["id"] == "reverse")
        self.fixture["snapshot"] = slots + [dict(reverse, masterSetVariant={"id": "holo"})]
        coverage.write_json(self.slots, self.fixture["snapshot"])

    def test_reviewed_checklist_removal_takes_a_list_of_cited_finishes(self):
        self.add_holo_to_sample_one()
        self.lane_prices(11, {"Normal": 0.5})
        removals = [{"finish": "reverse", "evidence": "Never printed in English"},
                    {"finish": "holo", "evidence": "German calendar only"}]
        self.conventions(reviewedChecklistRemovals=self.convention(id="reviewed-checklist-removal",
                                                                   cards={"sample-001": removals}))
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual((certificate["cards"]["sample-001"], certificate["slotChanges"]["sample-001"]),
                         (["normal"], {"removed": ["holo", "reverse"]}))
        self.setUp()
        self.add_holo_to_sample_one()
        self.lane_prices(11, {"Normal": 0.5})
        self.conventions(reviewedChecklistRemovals=self.convention(
            id="reviewed-checklist-removal", cards={"sample-001": [removals[0], {"finish": "holo"}]}))
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                         [("sample-001", "standardFinishNotListed")], "An entry without evidence removes nothing")

    def test_reviewed_holo_only_skips_a_recorded_other_set_look_alike(self):
        look_alike = {"otherSetLookAlikes": {"900": "001/009"}, "printedTotal": "4"}
        self.reviewed_holo_only_setup(entry=look_alike, deck=[("Example One - 1/9", "001/009")])
        _, rows = self.batch()
        self.assertEqual(rows, [], "A recorded product from another set no longer blocks the proof")
        cases = {"the card's own total": dict(entry=dict(look_alike, printedTotal="9")),
                 "a changed captured number": dict(entry=dict(look_alike, otherSetLookAlikes={"900": "001/010"})),
                 "an unrecorded product": dict(entry=dict(look_alike, otherSetLookAlikes={"901": "001/009"}))}
        for label, overrides in cases.items():
            with self.subTest(label):
                self.setUp()
                self.reviewed_holo_only_setup(deck=[("Example One - 1/9", "001/009")], **overrides)
                _, rows = self.batch()
                self.assertIn(("sample-001", "normalNeedsReview"), [(row["identity"], row["reason"]) for row in rows])

    def holo_and_normal_card(self, entry):
        self.keep_only("sample-001", "tcgplayer:14")
        normal = next(slot for slot in self.fixture["snapshot"]
                      if slot["providerID"] == "sample-001" and slot["masterSetVariant"]["id"] == "normal")
        self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"] if slot["providerID"] != "sample-001"]
        self.fixture["snapshot"] += [normal, dict(normal, masterSetVariant=dict(normal["masterSetVariant"], id="holo"))]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.lane_prices(11, {"Holofoil": 4.0})
        self.conventions(holoOnlyEvidence=self.holo_only(rarity="Holo Rare"), reviewedHoloOnly=self.convention(
            id="reviewed-holo-only", cards={"sample-001": {"number": "1", "name": "Example One", **entry}}))

    def test_reviewed_holo_only_removes_an_unflagged_checklist_normal_only_when_the_entry_opts_in(self):
        self.holo_and_normal_card({})
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                         [("sample-001", "standardFinishNotListed")], "Holo-only alone never removes a listed Normal")
        self.setUp()
        self.holo_and_normal_card({"removesChecklistNormal": True, "evidence": "Set list: Rare Holo, no other print"})
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["holo"])
        self.assertEqual(certificate["slotChanges"]["sample-001"], {"removed": ["normal"]})
        self.setUp()
        self.holo_and_normal_card({"removesChecklistNormal": True})
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                         [("sample-001", "standardFinishNotListed")], "The entry must cite its evidence")

    def test_reviewed_normal_printing_keeps_a_flagged_normal(self):
        result, rows = self.batch(self.deck_normal_setup(), revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertIn("normal", certificate["cards"]["sample-001"])
        resolution = coverage.read_json(coverage.capture_directory(self.root, "sample", "batch") / "report.json")[
            "resolutions"]["sample-001"]
        self.assertEqual((resolution["normalReview"], resolution["conventions"]), ("include", ["deck-exclusive-normal"]))
        self.assertIn("product 90 in group 1840", resolution["reason"])

    def test_reviewed_normal_printing_needs_the_exact_title_and_a_normal_lane(self):
        for label, overrides in {"title changed": dict(title="Example One - 1/4 (Staff)"),
                                 "no Normal lane": dict(lanes=("Holofoil",)),
                                 "other product": dict(entry={"productId": 91})}.items():
            with self.subTest(label):
                self.setUp()
                _, rows = self.batch(self.deck_normal_setup(**overrides))
                self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                                 [("sample-001", "normalNeedsReview")])

    def holo_placeholder_card(self, lanes):
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                    if slot["providerID"] != "sample-001" or slot["masterSetVariant"]["id"] == "normal"]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.lane_prices(11, lanes)

    def test_holo_placeholder_convention_reads_a_lone_normal_slot_as_the_holofoil_lane(self):
        self.holo_placeholder_card({"Holofoil": 4.0, "Reverse Holofoil": 1.0})
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows], [("sample-001", "finishConflict")],
                         "No convention, no decision")
        placeholder = self.convention(id="holo-normal-placeholder", setIDs=["sample"])
        holo_only = self.holo_only()
        self.conventions(holoNormalPlaceholder=placeholder, holoOnlyEvidence=holo_only)
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows], [("sample-001", "marketExtraLane")],
                         "The placeholder never implies a reverse")
        self.conventions(holoNormalPlaceholder=placeholder, reverseLane=self.convention(excludeSetIDs=[]),
                         holoOnlyEvidence=holo_only)
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["holo", "reverse"])
        self.assertEqual(certificate["slotChanges"]["sample-001"], {"added": ["holo", "reverse"], "removed": ["normal"]})
        report_value = coverage.read_json(coverage.capture_directory(self.root, "sample", "batch") / "report.json")
        resolution = report_value["resolutions"]["sample-001"]
        self.assertEqual(resolution["citation"], coverage.Conventions.PATH.as_posix())
        self.assertNotIn("normalReview", resolution)

    def test_holo_rare_parallel_adds_holo_and_keeps_normal(self):
        self.holo_placeholder_card({"Holofoil": 4.0, "Reverse Holofoil": 1.0})
        self.holo_only(rarity="Holo Rare")
        parallel = self.convention(id="holo-rare-parallel", setIDs=["sample"], rarities=["Holo Rare"])
        self.conventions(holoRareParallel=parallel, reverseLane=self.convention(excludeSetIDs=[]))
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                         [("sample-001", "standardFinishNotListed")])
        self.assertIn("Required ['holo', 'normal', 'reverse']", rows[0]["detail"], "Normal is never removed")
        for label, (rarity, set_ids) in {"another rarity": ("Rare Ace", ["sample"]),
                                         "another set": ("Holo Rare", ["other"])}.items():
            with self.subTest(label):
                self.setUp()
                self.holo_placeholder_card({"Holofoil": 4.0, "Reverse Holofoil": 1.0})
                self.holo_only(rarity=rarity)
                self.conventions(holoRareParallel=dict(parallel, setIDs=set_ids),
                                 reverseLane=self.convention(excludeSetIDs=[]))
                _, rows = self.batch()
                self.assertEqual([(row["identity"], row["reason"]) for row in rows], [("sample-001", "finishConflict")])

    def test_holo_placeholder_convention_certifies_a_holo_only_card(self):
        self.holo_placeholder_card({"Holofoil": 4.0})
        self.conventions(holoNormalPlaceholder=self.convention(setIDs=["sample"]), holoOnlyEvidence=self.holo_only())
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["holo"])
        self.assertEqual(certificate["slotChanges"]["sample-001"], {"added": ["holo"], "removed": ["normal"]})

    def test_holo_placeholder_convention_refuses_other_sets_normal_lanes_and_asserted_finishes(self):
        cases = {
            "another set": ({"Holofoil": 4.0}, ["other"], None),
            "a Normal lane": ({"Holofoil": 4.0, "Normal": 0.5}, ["sample"], None),
            "no Holofoil lane": ({"Reverse Holofoil": 1.0}, ["sample"], None),
            "an audited Normal minimum": ({"Holofoil": 4.0}, ["sample"], "normal"),
        }
        for name, (lanes, set_ids, minimum) in cases.items():
            with self.subTest(name):
                self.setUp()
                self.holo_placeholder_card(lanes)
                if minimum:
                    self.ledger = [{"provider_id": "sample-001", "set_id": "sample", "collector_number": "001",
                                    "required_minimum_finishes": minimum,
                                    "extra_observed_finishes_requiring_review": ""}]
                    coverage.write_json(self.snapshot / "finish-minimums.json",
                                        coverage.minimum_table(self.ledger, set()))
                self.conventions(holoNormalPlaceholder=self.convention(setIDs=set_ids),
                                 reverseLane=self.convention(excludeSetIDs=[]), holoOnlyEvidence=self.holo_only())
                _, rows = self.batch()
                self.assertEqual([row["identity"] for row in rows], ["sample-001"], name)
                self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json")["sets"], {})

    def audited_normal_card(self, lanes, minimum="holo"):
        self.holo_placeholder_card(lanes)
        self.ledger = [{"provider_id": "sample-001", "set_id": "sample", "collector_number": "001",
                        "required_minimum_finishes": minimum,
                        "extra_observed_finishes_requiring_review": "normal"}]
        coverage.write_json(self.snapshot / "finish-minimums.json", coverage.minimum_table(self.ledger, set()))

    def test_audited_normal_placeholder_excludes_an_unsold_audited_normal(self):
        self.audited_normal_card({"Holofoil": 4.0})
        _, rows = self.batch()
        self.assertEqual([row["reason"] for row in rows], ["normalNeedsReview"], "No convention, no decision")
        self.conventions(auditedNormalPlaceholder=self.convention(setIDs=["sample"]), holoOnlyEvidence=self.holo_only())
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["holo"])
        self.assertEqual(certificate["slotChanges"]["sample-001"], {"added": ["holo"], "removed": ["normal"]})
        report_value = coverage.read_json(coverage.capture_directory(self.root, "sample", "batch") / "report.json")
        self.assertEqual(report_value["resolutions"]["sample-001"]["normalReview"], "exclude")
        self.assertNotIn("sample-001", coverage.read_json(self.snapshot / "finish-minimums.json"),
                         "Certification retires the audited minimum")

    def test_audited_normal_placeholder_refuses_other_sets_normal_lanes_and_asserted_normals(self):
        cases = {
            "another set": ({"Holofoil": 4.0}, ["other"], "holo", None),
            "a Normal lane": ({"Holofoil": 4.0, "Normal": 0.5}, ["sample"], "holo", None),
            "an audited Normal minimum": ({"Holofoil": 4.0}, ["sample"], "holo,normal", None),
            "historical evidence": ({"Holofoil": 4.0}, ["sample"], "holo", ["holo"]),
        }
        for name, (lanes, set_ids, minimum, legacy) in cases.items():
            with self.subTest(name):
                self.setUp()
                self.audited_normal_card(lanes, minimum)
                if legacy:
                    self.historical["cards"] = {"sample-001": {"setID": "sample", "number": "001",
                                                               "minimum": legacy}}
                    coverage.write_json(self.historical_path, self.historical)
                self.conventions(auditedNormalPlaceholder=self.convention(setIDs=set_ids),
                                 holoOnlyEvidence=self.holo_only())
                _, rows = self.batch()
                self.assertEqual([row["identity"] for row in rows], ["sample-001"], name)
                self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json")["sets"], {})

    def test_no_normal_placeholder_removes_normal_without_holo_only_evidence(self):
        """A market group without a Normal lane is never evidence that no non-holo printing exists."""
        def historical():
            self.keep_only("sample-001", "tcgplayer:14")
            self.historical["cards"] = {"sample-001": {"setID": "sample", "number": "001", "minimum": ["reverse"],
                                                       "normalNeedsReview": True}}
            coverage.write_json(self.historical_path, self.historical)
            self.lane_prices(11, {"Reverse Holofoil": 1.0})
            return {"historicalNormalPlaceholder": self.convention(setIDs=["sample"])}

        def audited():
            self.audited_normal_card({"Holofoil": 4.0})
            return {"auditedNormalPlaceholder": self.convention(setIDs=["sample"])}

        def holo():
            self.holo_placeholder_card({"Holofoil": 4.0})
            return {"holoNormalPlaceholder": self.convention(setIDs=["sample"])}

        refusals = {
            "no holo-only rule": None,
            "a Holo Rare product": ("Holo Rare", ()),
            "a Deck Exclusives non-holo printing": ("Ultra Rare", [("Example One - 1/4 (Theme Deck Exclusive)", "001/004")]),
            "a Deck Exclusives (Non-Holo) printing": ("Ultra Rare", [("Example One - 1/4 (Sample Set) (Non-Holo)", "1/4")]),
            # Side-group printed totals are unreliable: a listing blocks the proof whatever its total.
            "a Deck Exclusives printing with another total": ("Ultra Rare", [("Example One - 1/99 (Another Set)", "001/099")]),
        }
        for rule_name, arrange in (("historical", historical), ("audited", audited), ("holo", holo)):
            for name, evidence in refusals.items():
                with self.subTest(rule_name, case=name):
                    self.setUp()
                    rules = arrange()
                    if evidence:
                        rules["holoOnlyEvidence"] = self.holo_only(*evidence)
                    self.conventions(**rules)
                    _, rows = self.batch(revision="batch")
                    self.assertEqual([row["identity"] for row in rows], ["sample-001"])
                    self.assertEqual(coverage.read_json(self.snapshot / "finish-coverage.json")["sets"], {})
            with self.subTest(rule_name, case="holo deck printing or another card"):
                self.setUp()
                rules = arrange()
                rules["holoOnlyEvidence"] = self.holo_only("Ultra Rare", [
                    ("Another Card - 1/4 (Theme Deck Exclusive)", "001/004"), ("Example One - 1/4 (Cosmos Holo)", "001/004")])
                self.conventions(**rules)
                _, rows = self.batch(revision="batch")
                self.assertEqual(rows, [])
                resolution = coverage.read_json(coverage.capture_directory(self.root, "sample", "batch")
                                                / "report.json")["resolutions"]["sample-001"]
                self.assertIn("holo-only-evidence", resolution["conventions"])

    def test_mechanical_resolutions_must_rederive_from_the_retained_capture(self):
        self.audited_normal_card({"Holofoil": 4.0})
        self.conventions(auditedNormalPlaceholder=self.convention(setIDs=["sample"]), holoOnlyEvidence=self.holo_only())
        self.batch(revision="batch")
        capture = coverage.capture_directory(self.root, "sample", "batch")
        report_value = coverage.read_json(capture / "report.json")
        self.assertEqual(sorted(report_value["consultedGroupNames"].values()), ["Deck Exclusives", "Sample Set"])
        self.assertIn("consulted-1840-products", report_value["marketSources"])
        coverage.write_json(self.snapshot / "finish-coverage.json", {"schemaVersion": 1, "sets": {}})
        coverage.write_json(self.snapshot / "finish-minimums.json", coverage.minimum_table(self.ledger, set()))
        coverage.certify(self.root, "sample", revision="batch")  # the retained capture re-derives it
        coverage.write_json(self.snapshot / "finish-coverage.json", {"schemaVersion": 1, "sets": {}})
        coverage.write_json(self.snapshot / "finish-minimums.json", coverage.minimum_table(self.ledger, set()))
        report_value["resolutions"]["sample-001"]["reason"] += " (edited)"
        coverage.write_json(capture / "report.json", report_value)
        with self.assertRaisesRegex(ValueError, "does not re-derive"):
            coverage.certify(self.root, "sample", revision="batch")
        report_value["resolutions"]["sample-001"]["reason"] = report_value["resolutions"]["sample-001"]["reason"][:-9]
        coverage.write_json(capture / "report.json", report_value)
        self.conventions(auditedNormalPlaceholder=self.convention(setIDs=["sample"]),
                         holoOnlyEvidence=dict(self.holo_only(), rarities=["Secret Rare"]))
        with self.assertRaisesRegex(ValueError, "does not re-derive"):
            coverage.certify(self.root, "sample", revision="batch")

    def test_revalidation_reports_certificate_drift_without_writing(self):
        self.audited_normal_card({"Holofoil": 4.0})
        holo_only = self.holo_only()
        self.conventions(auditedNormalPlaceholder=self.convention(setIDs=["sample"]), holoOnlyEvidence=holo_only)
        self.batch(revision="batch")
        written = {path: path.read_bytes() for path in (self.snapshot / "finish-coverage.json",
                                                       self.snapshot / "finish-minimums.json")}
        path = self.root / "drift.json"
        self.assertEqual(coverage.revalidate(self.root, None, path, fetch_market=self.market())["rows"], 0)
        self.holo_only(deck=[("Example One - 1/4", "001/004")])
        result = coverage.revalidate(self.root, None, path, fetch_market=self.market())
        self.assertEqual(result["drifted"], {"sample": 1})
        self.assertEqual([(row["identity"], row["reason"]) for row in catalog_exceptions.read_ledger(path)],
                         [("sample-001", "certificateDrift")])
        self.assertEqual({path: path.read_bytes() for path in written}, written, "Revalidation never writes")

    def test_treatment_alias_convention_keeps_only_the_priced_holo_printing(self):
        self.keep_only("sample-001", "tcgplayer:14")
        holo = dict(self.fixture["snapshot"][0], providerID="sample-005", collectorNumber="005", name="Example Five",
                    masterSetVariant={"id": "holo"})
        self.fixture["snapshot"] += [holo, dict(holo, masterSetVariant={"id": "rainbow"})]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.fixture["products"]["results"].append({"productId": 50, "categoryId": 3, "groupId": 55,
            "name": "Example Five (Secret)", "extendedData": [{"name": "Number", "value": "005/004"}]})
        self.lane_prices(50, {"Holofoil": 9.0})
        _, rows = self.batch()
        self.assertEqual([(row["identity"], row["reason"]) for row in rows], [("sample-005", "parallelFinishNotListed")])
        self.conventions(treatmentAliases=self.convention(finishes=["gold", "rainbow"], setIDs=["sample"],
                                                          exceptCardIDs=["sample-005"]))
        _, rows = self.batch()
        self.assertEqual([row["identity"] for row in rows], ["sample-005"], "An excepted card stays open")
        self.conventions(treatmentAliases=self.convention(finishes=["gold", "rainbow"], setIDs=["sample"],
                                                          exceptCardIDs=[]))
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-005"], ["holo"])
        self.assertEqual(certificate["slotChanges"]["sample-005"], {"removed": ["rainbow"]})

    def test_ex_set_logo_reverse_convention_reads_the_reverse_lane_as_the_stamped_reverse(self):
        self.keep_only("sample-001", "tcgplayer:14")
        stamp = "pokemonStamp|normal|set-logo|"
        self.fixture["snapshot"] = [dict(slot, masterSetVariant={"id": stamp})
                                    if slot["masterSetVariant"]["id"] == "reverse" else slot
                                    for slot in self.fixture["snapshot"]]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        _, rows = self.batch()
        self.assertEqual([row["reason"] for row in rows], ["finishConflict"])
        self.conventions(setLogoReverseHolo=self.convention(setIDs=["sample"]),
                         reverseLane=self.convention(excludeSetIDs=[]))
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["normal", stamp])
        self.assertNotIn("slotChanges", certificate)

    def test_ex_energy_reverse_convention_reads_the_one_reverse_lane_as_the_energy_pattern(self):
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"] += [dict(slot, masterSetVariant={"id": "energy"})
                                     for slot in self.fixture["snapshot"]
                                     if slot["masterSetVariant"]["id"] == "reverse"]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        _, rows = self.batch()
        self.assertEqual([row["reason"] for row in rows], ["parallelFinishNotListed"])
        self.conventions(energyReverseHolo=self.convention(setIDs=["sample"]),
                         reverseLane=self.convention(excludeSetIDs=[]))
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["energy", "normal"])

    def test_ex_energy_reverse_convention_only_applies_to_its_sets(self):
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"] += [dict(slot, masterSetVariant={"id": "energy"})
                                     for slot in self.fixture["snapshot"]
                                     if slot["masterSetVariant"]["id"] == "reverse"]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.conventions(energyReverseHolo=self.convention(setIDs=["ex6"]),
                         reverseLane=self.convention(excludeSetIDs=[]))
        _, rows = self.batch(revision="batch")
        self.assertEqual([row["reason"] for row in rows], ["parallelFinishNotListed"])

    def test_conventions_need_a_decision_and_sources(self):
        self.conventions(reverseLane={"id": "x", "excludeSetIDs": []})
        with self.assertRaisesRegex(ValueError, "decision and sources"):
            self.batch()

    def cosmos_setup(self, title="Example One - 1/4 (Cosmos Holo)", lane="Holofoil", number="001/004"):
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"].append(dict(self.fixture["snapshot"][0], masterSetVariant={"id": "cosmos"}))
        coverage.write_json(self.slots, self.fixture["snapshot"])
        coverage.write_json(self.snapshot / "manifest.json", {"entries": [
            {"providerID": "sample", "resource": "sets/opaque.json", "officialCount": 4, "set": {"name": "Sample Set"}},
        ]})
        self.conventions(appearances=[{
            "id": "cosmos-test", "finishes": {"cosmos": ["Holofoil"]}, "titleQualifiers": ["Cosmos Holo"],
            "groups": [{"groupID": 77, "groupName": "Deck Exclusives"}], "decision": "Test rule.",
            "sources": ["https://example.com"]}])
        product = {"productId": 70, "categoryId": 3, "groupId": 77, "name": title,
                   "extendedData": [{"name": "Number", "value": number}]}
        return self.market({
            77: {"name": "Deck Exclusives", "products": {"success": True, "errors": [], "results": [product]},
                 "prices": {"success": True, "errors": [], "results": [{"productId": 70, "subTypeName": lane}]}}})

    def stamp_setup(self, binding=None, title="Example One - 1/4 (GameStop)", lane="Holofoil"):
        """sample-001 with a stamped GameStop slot its own group does not sell, and a reviewed binding."""
        stamp = "pokemonStamp|holo|gamestop|"
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"].append(dict(self.fixture["snapshot"][0], masterSetVariant={"id": stamp}))
        coverage.write_json(self.slots, self.fixture["snapshot"])
        row = {"cardID": "sample-001", "variantID": stamp, "ruleID": "R10", "groupId": 2374, "productId": 70,
               "lane": "Holofoil", "matchedTitle": "Example One - 1/4 (GameStop)", **(binding or {})}
        coverage.write_json(self.root / "publisher/pokemon-stamp-bindings.json", {"schemaVersion": 1, "bindings": [row]})
        self.conventions(stampSidePrintBindings=self.convention(
            id="stamp-side-print-binding", bindingsFile="publisher/pokemon-stamp-bindings.json"))
        product = {"productId": 70, "categoryId": 3, "groupId": 2374, "name": title,
                   "extendedData": [{"name": "Number", "value": "001/004"}]}
        return self.market({
            2374: {"name": "Miscellaneous Cards & Products", "products": {"success": True, "errors": [], "results": [product]},
                   "prices": {"success": True, "errors": [], "results": [{"productId": 70, "subTypeName": lane}]}}})

    def test_stamp_binding_certifies_a_stamped_finish_from_the_retained_capture(self):
        result, rows = self.batch(self.stamp_setup(), revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertIn("pokemonStamp|holo|gamestop|", certificate["cards"]["sample-001"])
        report_value = coverage.read_json(coverage.capture_directory(self.root, "sample", "batch") / "report.json")
        resolution = report_value["resolutions"]["sample-001"]
        self.assertEqual(resolution["conventions"], ["stamp-side-print-binding"])
        self.assertIn("product 70 in group 2374", resolution["reason"])
        self.assertIn(2374, report_value["consultedGroupNames"] and
                      [int(gid) for gid in report_value["consultedGroupNames"]])

    def test_stamp_binding_needs_the_exact_product_title_lane_and_a_stamped_finish(self):
        cases = {
            "lane not sold": dict(lane="Normal"),
            "title changed": dict(title="Example One - 1/4 (GameStop) (Staff)"),
            "other product": dict(binding={"productId": 71}),
            "other card": dict(binding={"cardID": "sample-002"}),
        }
        for label, overrides in cases.items():
            with self.subTest(label):
                self.setUp()
                _, rows = self.batch(self.stamp_setup(**overrides))
                self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                                 [("sample-001", "parallelFinishNotListed")])
        self.setUp()
        self.stamp_setup(binding={"lane": "Foil"})
        with self.assertRaisesRegex(ValueError, "stamp binding"):
            coverage.Conventions.read_stamp_bindings(self.root, {"bindingsFile": "publisher/pokemon-stamp-bindings.json"})

    def test_snowflake_replacement_requires_the_exact_bound_finish_and_printed_total(self):
        old = "pokemonStamp|normal|snowflake|"
        finish = "pokemonStamp|cosmos|snowflake|"
        title = "Example One - 1/4 (Holiday Calendar)"
        market = self.stamp_setup(binding={"variantID": finish, "ruleID": "R9", "matchedTitle": title}, title=title)
        slots = coverage.read_json(self.slots)
        slots[-1]["masterSetVariant"]["id"] = old
        coverage.write_json(self.slots, slots)
        manifest = coverage.read_json(self.snapshot / "manifest.json")
        manifest["entries"][0]["officialCount"] = 4
        coverage.write_json(self.snapshot / "manifest.json", manifest)
        self.conventions(
            stampSidePrintBindings=self.convention(id="stamp-side-print-binding",
                                                  bindingsFile="publisher/pokemon-stamp-bindings.json"),
            reviewedSnowflakeFinishes=self.convention(id="reviewed-snowflake-finish", cards={
                "sample-001": {"remove": old, "number": "001/004", "productId": 70},
            }),
        )
        rules = coverage.Conventions(self.root, market, manifest)
        card = {"number": "1", "checklist": [old]}
        self.assertEqual(rules.snowflake_replacement("sample-001", card, 4, set(), {old})[:2], (old, finish))
        self.assertIsNone(rules.snowflake_replacement("sample-001", card, 5, set(), {old}))
        self.assertIsNone(rules.snowflake_replacement("sample-001", card, 4, {old}, {old}))
        self.assertIsNone(rules.snowflake_replacement("sample-001", {**card, "minimum": [old]}, 4, set(), {old}))

    def correction_setup(self, correction=None):
        """sample-001 lists a Normal GameStop slot; the approved correction says it is the holo stamp."""
        old, new = "pokemonStamp|normal|gamestop|", "pokemonStamp|holo|gamestop|"
        market = self.stamp_setup()
        slots = coverage.read_json(self.slots)
        slots[-1]["masterSetVariant"]["id"] = old
        coverage.write_json(self.slots, slots)
        entry = {"cardID": "sample-001", "slot": old, "correctedVariantID": new, "groupId": 2374,
                 "productId": 70, "sources": ["https://example.com"], **(correction or {})}
        coverage.write_json(self.root / "publisher/pokemon/reviewed-finish-corrections.json",
                            {"version": 1, "entries": [entry]})
        self.conventions(
            stampSidePrintBindings=self.convention(id="stamp-side-print-binding",
                                                  bindingsFile="publisher/pokemon-stamp-bindings.json"),
            reviewedFinishCorrections=self.convention(
                id="reviewed-finish-correction", correctionsFile="publisher/pokemon/reviewed-finish-corrections.json"))
        return market, old, new

    def test_finish_correction_replaces_the_wrong_slot_with_the_bound_corrected_slot(self):
        market, old, new = self.correction_setup()
        _, rows = self.batch(market, revision="batch")
        self.assertEqual(rows, [])
        cards = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]["cards"]
        self.assertIn(new, cards["sample-001"])
        self.assertNotIn(old, cards["sample-001"])

    def test_finish_correction_needs_a_binding_to_its_own_product(self):
        for label, correction in {"other product": {"productId": 71}, "other group": {"groupId": 1539},
                                  "other slot": {"slot": "pokemonStamp|normal|eb-games|"}}.items():
            with self.subTest(label):
                self.setUp()
                market, _, _ = self.correction_setup(correction)
                _, rows = self.batch(market)
                self.assertEqual([row["identity"] for row in rows], ["sample-001"])
        self.setUp()
        self.correction_setup({"sources": []})
        with self.assertRaisesRegex(ValueError, "finish correction"):
            coverage.Conventions.read_finish_corrections(
                self.root, {"correctionsFile": "publisher/pokemon/reviewed-finish-corrections.json"})

    def documented_reverse_setup(self, scope, official_count=4):
        """sample-001 lists normal and reverse; its own group lists it but prices only a Normal lane."""
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                    if slot["providerID"] != "sample-001" or slot["masterSetVariant"]["id"] in ("normal", "reverse")]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.lane_prices(11, {"Normal": 1.0})
        manifest = coverage.read_json(self.snapshot / "manifest.json")
        manifest["entries"][0]["officialCount"] = official_count
        coverage.write_json(self.snapshot / "manifest.json", manifest)
        self.conventions(documentedSetReverse=self.convention(id="documented-set-reverse", sets=scope))

    def test_documented_set_reverse_certifies_an_unpriced_reverse_on_a_listed_regular_card(self):
        self.documented_reverse_setup({"sample": {"secretRares": False}})
        _, rows = self.batch(revision="batch")
        self.assertEqual(rows, [])
        cards = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]["cards"]
        self.assertEqual(cards["sample-001"], ["normal", "reverse"])

    def test_documented_set_reverse_needs_the_set_in_scope_and_a_regular_number(self):
        for label, (scope, count) in {"other set": ({"other": {"secretRares": True}}, 4),
                                      "no printed total": ({"sample": {"secretRares": False}}, None)}.items():
            with self.subTest(label):
                self.setUp()
                self.documented_reverse_setup(scope, count)
                _, rows = self.batch()
                self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                                 [("sample-001", "standardFinishNotListed")])

    def deck_binding_setup(self, binding=None, title="Example One - 1/4", lane="Normal"):
        """sample-001 lists normal and reverse; its own group sells only Reverse Holofoil, and a closed
        stamp-pass deck-source binding names a Deck Exclusives product for the Normal."""
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"] = [slot for slot in self.fixture["snapshot"]
                                    if slot["providerID"] != "sample-001" or slot["masterSetVariant"]["id"] in ("normal", "reverse")]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.lane_prices(11, {"Reverse Holofoil": 1.0})
        row = {"cardID": "sample-001", "variantID": "normal", "ruleID": "R7", "groupId": 1840, "productId": 70,
               "lane": "Normal", "matchedTitle": "Example One - 1/4", **(binding or {})}
        coverage.write_json(self.root / "publisher/pokemon-stamp-bindings.json", {"schemaVersion": 1, "bindings": [row]})
        self.conventions(stampSidePrintBindings=self.convention(
            id="stamp-side-print-binding", bindingsFile="publisher/pokemon-stamp-bindings.json"))
        product = {"productId": 70, "categoryId": 3, "groupId": 1840, "name": title,
                   "extendedData": [{"name": "Number", "value": "001/004"}]}
        return self.market({
            1840: {"name": "Deck Exclusives", "products": {"success": True, "errors": [], "results": [product]},
                   "prices": {"success": True, "errors": [], "results": [{"productId": 70, "subTypeName": lane}]}}})

    def test_a_closed_deck_source_binding_proves_a_normal_the_cards_own_group_does_not_sell(self):
        _, rows = self.batch(self.deck_binding_setup(), revision="batch")
        self.assertEqual(rows, [])
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["normal", "reverse"])
        for label, overrides in {"lane not sold": dict(lane="Holofoil"),
                                 "title changed": dict(title="Example One - 1/4 (Staff)"),
                                 "binding lane is not the finish's lane": dict(binding={"lane": "Holofoil"}, lane="Holofoil")}.items():
            with self.subTest(label):
                self.setUp()
                _, rows = self.batch(self.deck_binding_setup(**overrides))
                self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                                 [("sample-001", "standardFinishNotListed")])

    def test_cosmos_appearance_rule_certifies_with_a_cited_resolution(self):
        market = self.cosmos_setup()
        result, rows = self.batch(market, revision="batch")
        self.assertEqual(rows, [])
        self.assertEqual(result["reconciledCards"], 1)
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]
        self.assertEqual(certificate["cards"]["sample-001"], ["cosmos", "normal", "reverse"])
        report_value = coverage.read_json(coverage.capture_directory(self.root, "sample", "batch") / "report.json")
        resolution = report_value["resolutions"]["sample-001"]
        self.assertEqual(resolution["citation"], "publisher/pokemon-finish-conventions.json")
        self.assertIn("[70]", resolution["reason"])
        self.assertEqual(report_value["cards"]["sample-001"]["status"], "conflict")

    def test_cosmos_appearance_rule_rejects_inexact_evidence(self):
        cases = {
            "wrong lane": dict(lane="Normal"),
            "wrong denominator": dict(title="Example One - 1/5 (Cosmos Holo)", number="001/005"),
            "extra qualifier": dict(title="Example One - 1/4 (Cosmos Holo) (Stamped)"),
            "other name": dict(title="Example Two - 1/4 (Cosmos Holo)"),
            "no denominator": dict(title="Example One (Cosmos Holo)", number="001"),
        }
        for label, overrides in cases.items():
            with self.subTest(label):
                self.setUp()
                _, rows = self.batch(self.cosmos_setup(**overrides))
                self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                                 [("sample-001", "parallelFinishNotListed")])
        self.setUp()
        market = self.cosmos_setup(title="Example One (Cosmos Holo)")
        _, rows = self.batch(market)
        self.assertEqual(rows, [], "A title without a number still matches on the number field")

    def test_cosmos_appearance_rule_refuses_a_name_number_shared_with_another_set(self):
        market = self.cosmos_setup()
        other = self.snapshot / "sets/other.json"
        coverage.write_json(other, [dict(self.fixture["snapshot"][0], providerID="other-001",
                                         setID={"providerID": "other"})])
        manifest = coverage.read_json(self.snapshot / "manifest.json")
        manifest["entries"].append({"providerID": "other", "resource": "sets/other.json", "officialCount": 4,
                                    "set": {"name": "Other Set"}})
        coverage.write_json(self.snapshot / "manifest.json", manifest)
        _, rows = self.batch(market)
        self.assertIn(("sample-001", "parallelFinishNotListed"), [(row["identity"], row["reason"]) for row in rows])


    def number_remap_setup(self):
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"] = [
            {"providerID": "sample-001", "collectorNumber": "CC1", "name": "Example One",
             "setID": {"providerID": "sample"}, "masterSetVariant": {"id": "holo"}},
        ]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.fixture["products"]["results"] = []
        self.fixture["prices"]["results"] = []
        remap_group = {
            "name": "Remap Group",
            "products": {"success": True, "errors": [], "results": [
                {"productId": 70, "categoryId": 3, "groupId": 88,
                 "name": "Example One", "extendedData": [{"name": "Number", "value": "1/4"}]},
            ]},
            "prices": {"success": True, "errors": [], "results": [
                {"productId": 70, "subTypeName": "Holofoil", "marketPrice": 5.0},
            ]},
        }
        self.conventions(numberRemaps=[{
            "id": "test-remap", "setID": "sample", "groupID": 88,
            "mapping": {"CC1": {"marketNumber": "1/4", "productId": 70}},
            "decision": "Test remap.", "sources": ["https://example.com"],
        }])
        return self.market({88: remap_group})

    def test_number_remap_convention_resolves_mismatched_numbers_and_certifies(self):
        market = self.number_remap_setup()
        _, rows = self.batch(market)
        self.assertEqual(rows, [], "Remap should resolve the CC-numbered card and the market product")

    def test_number_remap_convention_refuses_when_product_missing(self):
        market = self.number_remap_setup()
        self.conventions(numberRemaps=[{
            "id": "test-remap", "setID": "sample", "groupID": 88,
            "mapping": {"CC1": {"marketNumber": "1/4", "productId": 999}},
            "decision": "Test remap.", "sources": ["https://example.com"],
        }])
        _, rows = self.batch(market)
        self.assertEqual([(row["identity"], row["reason"]) for row in rows],
                         [("sample-001", "unmatchedMarket")],
                         "A wrong product ID should leave the card unmatched")

    def two_product_remap(self, spec, *, flagged=False, lanes=(("Holofoil", 70), ("Normal", 71))):
        """A lettered card remapped to another group, optionally with a flagged historical Normal."""
        self.keep_only("sample-001", "tcgplayer:14")
        self.fixture["snapshot"] = [{"providerID": "sample-1a", "collectorNumber": "1a", "name": "Example One",
                                     "setID": {"providerID": "sample"}, "masterSetVariant": {"id": variant}}
                                    for variant in (("normal",) if flagged else ("normal", "holo"))]
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.fixture["products"]["results"] = []
        self.fixture["prices"]["results"] = []
        if flagged:
            self.historical["cards"]["sample-1a"] = {"setID": "sample", "number": "1a", "minimum": ["holo"],
                                                     "normalNeedsReview": True}
            coverage.write_json(self.historical_path, self.historical)
        products = [{"productId": product, "categoryId": 3, "groupId": 88, "name": "Example One",
                     "extendedData": [{"name": "Number", "value": "001a/004"}]} for _, product in lanes]
        prices = [{"productId": product, "subTypeName": lane, "marketPrice": 1.0} for lane, product in lanes]
        self.conventions(numberRemaps=[{
            "id": "test-remap", "setID": "sample", "groupID": 88, "mapping": {"1a": spec},
            "decision": "Test remap.", "sources": ["https://example.com"],
        }])
        return self.market({88: {"name": "Alternate Group",
                                 "products": {"success": True, "errors": [], "results": products},
                                 "prices": {"success": True, "errors": [], "results": prices}}})

    def test_number_remap_binds_one_card_to_a_product_per_finish(self):
        market = self.two_product_remap({"marketNumber": "001a/004", "productIds": [71, 70]})
        _, rows = self.batch(market)
        self.assertEqual(rows, [])
        market = self.two_product_remap({"marketNumber": "001a/004", "productIds": [71, 999]})
        _, rows = self.batch(market)
        self.assertEqual([(row["identity"], row["reason"]) for row in rows], [("sample-1a", "unmatchedMarket")],
                         "Every listed product must exist")

    def test_number_remap_excludes_a_flagged_normal_only_on_its_own_reviewed_decision(self):
        holo = (("Holofoil", 70),)
        missing = self.two_product_remap({"marketNumber": "001a/004", "productId": 70}, flagged=True, lanes=holo)
        _, rows = self.batch(missing)
        self.assertEqual([row["identity"] for row in rows], ["sample-1a"], "No Normal lane is not a decision")
        wrong = self.two_product_remap({"marketNumber": "001a/004", "productId": 70, "normalReview": "include"},
                                       flagged=True, lanes=holo)
        _, rows = self.batch(wrong)
        self.assertEqual([row["identity"] for row in rows], ["sample-1a"], "The decision must agree with the lanes")
        reviewed = self.two_product_remap({"marketNumber": "001a/004", "productId": 70, "normalReview": "exclude"},
                                          flagged=True, lanes=holo)
        result, rows = self.batch(reviewed, revision="remap")
        self.assertEqual(rows, [])
        self.assertEqual(result["statuses"], {"sample": "certified"})
        certificate = coverage.read_json(self.snapshot / "finish-coverage.json")["sets"]["sample"]["cards"]
        self.assertEqual(certificate["sample-1a"], ["holo"])

    def test_delta_species_title_replays_and_certifies_with_existing_finish_gates(self):
        self.keep_only("sample-001", products=(11,))
        for slot in self.fixture["snapshot"]:
            slot["name"] = "Example One δ"
        coverage.write_json(self.slots, self.fixture["snapshot"])
        self.fixture["products"]["results"][0]["name"] = "Example One - 01/004 (Delta Species)"
        self.fixture["groups"] = {"success": True, "errors": [],
                                  "results": [{"groupId": 55, "name": "Sample Set"}]}
        self.conventions(deltaSpeciesTitles=self.convention(sets={"sample": {
            "setName": "Sample Set", "groupID": 55, "groupName": "Sample Set", "denominator": 4,
        }}))
        result, rows = self.batch()
        self.assertEqual(result["statuses"], {"sample": "certifiable"})
        self.assertEqual(rows, [])
        first = coverage.report(self.root, "sample", 55, self.fetch, revision="delta")
        self.assertEqual(first["cards"]["sample-001"]["market"], ["normal", "reverse"])
        self.assertEqual(first["cards"]["sample-001"]["status"], "agree")
        archived = coverage.capture_directory(self.root, "sample", "delta")
        replayed = coverage.replay(self.root, archived)["sets"]["sample@delta"]
        self.assertEqual(replayed["cardRows"]["sample-001"]["replay"], first["cards"]["sample-001"])
        self.assertEqual(coverage.certify(self.root, "sample", revision="delta"), 1)

        self.fixture["groups"]["results"][0]["name"] = "Renamed"
        with self.assertRaisesRegex(ValueError, "no longer uniquely named"):
            coverage.report(self.root, "sample", 55, self.fetch, revision="delta-renamed")

    def test_delta_species_title_refuses_wrong_number_title_scope_and_competing_product(self):
        card = {"name": "Ampharos δ", "number": "1", "checklist": ["holo", "reverse"]}
        product = {"productId": 83549, "name": "Ampharos (Delta Species)", "number": "1/101",
                   "subtypes": ["Holofoil", "Reverse Holofoil"]}
        scope = {"denominator": 101}
        cases = [
            ({"delta_species_scope": None}, card, [product]),
            ({"delta_species_scope": scope}, dict(card, name="Ampharos"), [product]),
            ({"delta_species_scope": scope}, card, [dict(product, number="1/113")]),
            ({"delta_species_scope": scope}, card, [dict(product, name="Ampharos - 1/113 (Delta Species)")]),
            ({"delta_species_scope": scope}, card, [dict(product, name="Ampharos (Delta Species) (Promo)")]),
            ({"delta_species_scope": scope}, card, [product, dict(product, productId=90000)]),
        ]
        for index, (kwargs, source, listings) in enumerate(cases):
            with self.subTest(case=index):
                comparison = coverage.compare({"ex15-1": source}, {}, {"1": listings}, **kwargs)
                self.assertFalse(comparison["ex15-1"]["products"])
        limited = dict(product, subtypes=["Holofoil"])
        comparison = coverage.compare({"ex15-1": card}, {}, {"1": [limited]}, delta_species_scope=scope)
        self.assertEqual(comparison["ex15-1"]["status"], "conflict")
        self.assertEqual(comparison["ex15-1"]["market"], ["holo"])

    def test_ecard_holo_title_accepts_only_the_same_number_and_holo_lane(self):
        card = {"name": "Ampharos", "number": "H01", "checklist": ["holo"]}
        market = {"productId": 83537, "name": "Ampharos (H1)", "number": "H01/H32",
                  "subtypes": ["Holofoil"]}
        for product in (
            dict(market, name="Ampharos (H2)"),
            dict(market, name="Ampharos (H001)"),
            dict(market, number="H01/H31"),
            dict(market, number="H02/H32"),
            dict(market, subtypes=[]),
            dict(market, subtypes=["Normal", "Holofoil"]),
        ):
            with self.subTest(product=product):
                self.assertIsNone(coverage.product_finishes(card, product, ecard_holo=True))
        self.assertIsNone(coverage.product_finishes(card, market))
        self.assertIsNone(coverage.product_finishes(dict(card, number="1"), market, ecard_holo=True))
        self.assertEqual(coverage.product_finishes(card, market, ecard_holo=True), {"holo"})
        duplicate = coverage.compare({"a": card}, {}, {"h01": [market, dict(market, productId=90000)]},
                                     ecard_holo=True)
        self.assertFalse(duplicate["a"]["products"])
        conflict = coverage.compare({"a": dict(card, checklist=["holo", "reverse"])}, {}, {"h01": [market]},
                                    ecard_holo=True)
        self.assertEqual(conflict["a"]["market"], ["holo"])
        self.assertEqual(conflict["a"]["status"], "conflict")

    def test_ecard_holo_title_is_bound_to_the_reviewed_group_and_report(self):
        self.keep_only("sample-001", products=(11,))
        slot = self.fixture["snapshot"][0]
        slot["collectorNumber"] = "H01"
        slot["masterSetVariant"]["id"] = "holo"
        coverage.write_json(self.slots, [slot])
        product = self.fixture["products"]["results"][0]
        product["name"] = "Example One (H1)"
        product["extendedData"][0]["value"] = "H01/H32"
        self.fixture["prices"]["results"] = [{"productId": 11, "subTypeName": "Holofoil", "marketPrice": 1}]
        self.fixture["groups"] = {"success": True, "errors": [],
                                  "results": [{"groupId": 55, "name": "Sample Set"}]}
        self.conventions(ecardHoloTitles=self.convention(sets={
            "sample": {"groupID": 55, "groupName": "Sample Set"},
        }))
        self.assertIsNone(coverage.ecard_holo_title_scope(self.root, "sample", "Sample Set", 56))
        self.assertEqual(self.batch()[1], [])
        captured = coverage.report(self.root, "sample", 55, self.fetch, revision="ecard-holo")
        self.assertEqual(captured["cards"]["sample-001"]["status"], "agree")
        archived = coverage.capture_directory(self.root, "sample", "ecard-holo")
        replayed = coverage.replay(self.root, archived)["sets"]["sample@ecard-holo"]
        self.assertEqual(replayed["cardRows"]["sample-001"]["replay"], captured["cards"]["sample-001"])
        self.assertEqual(coverage.certify(self.root, "sample", revision="ecard-holo"), 1)

        self.fixture["groups"]["results"][0]["name"] = "Renamed"
        with self.assertRaisesRegex(ValueError, "no longer uniquely named"):
            coverage.report(self.root, "sample", 55, self.fetch, revision="renamed-holos")

    def test_market_title_labels_drop_only_reviewed_labels_at_a_lone_number(self):
        scope = {"labels": ["Team Plasma", "Supporter", "Prism Star"],
                 "aliases": {"Fairy Charm L": "Fairy Charm Lightning"}}
        accepted = [
            ({"name": "Dialga-EX", "number": "99"}, "Dialga EX (Team Plasma) (99 Full Art)", "99/101", "Holofoil"),
            ({"name": "N", "number": "101"}, "N (Supporter) (Full Art)", "101/101", "Holofoil"),
            ({"name": "Shaymin ◇", "number": "10"}, "Shaymin Prism Star", "10/181", "Holofoil"),
            ({"name": "Fairy Charm Lightning", "number": "172"}, "Fairy Charm L", "172/214", "Normal"),
        ]
        for card, name, number, lane in accepted:
            product = {"productId": 1, "name": name, "number": number, "subtypes": [lane]}
            with self.subTest(name=name):
                self.assertIsNone(coverage.product_finishes(card, product))
                self.assertEqual(coverage.product_finishes(card, product, title_labels=scope),
                                 {"holo" if lane == "Holofoil" else "normal"})
        refused = [
            ({"name": "Dialga-EX", "number": "99"}, "Dialga EX (Promo)", "99/101"),
            ({"name": "Dialga-EX", "number": "99"}, "Palkia EX (Team Plasma)", "99/101"),
            ({"name": "Dialga-EX", "number": "99"}, "Dialga EX (Team Plasma)", "98/101"),
            ({"name": "Shaymin", "number": "10"}, "Shaymin Prism Star", "10/181"),
            ({"name": "Fairy Charm Lightning", "number": "172"}, "Fairy Charm LP", "172/214"),
        ]
        for card, name, number in refused:
            product = {"productId": 1, "name": name, "number": number, "subtypes": ["Holofoil"]}
            with self.subTest(refused=name):
                self.assertIsNone(coverage.product_finishes(card, product, title_labels=scope))
        card = {"name": "N", "number": "92", "checklist": ["normal"]}
        market = {"productId": 87675, "name": "N (Supporter)", "number": "92/101", "subtypes": ["Normal"]}
        alone = coverage.compare({"a": card}, {}, {"92": [market]}, title_labels=scope)
        self.assertEqual(alone["a"]["status"], "agree")
        shared = coverage.compare({"a": card}, {}, {"92": [market, dict(market, productId=2, name="N")]},
                                  title_labels=scope)
        self.assertEqual([product["productId"] for product in shared["a"]["products"]], [2],
                         "A labelled product that shares its number keeps the ordinary title check")

    def test_market_title_labels_map_printed_marks_level_x_and_any_label_case(self):
        scope = {"labels": ["Star", "LV.X", "Top", "Land Forme"]}
        accepted = [
            ({"name": "Entei ☆", "number": "113"}, "Entei Star", "113/115"),
            ({"name": "Gyarados ☆ δ", "number": "102"}, "Gyarados Star", "102/110"),
            ({"name": "Empoleon", "number": "120"}, "Empoleon LV.X", "120/130"),
            ({"name": "Magmortar", "number": "123"}, "Magmortar Lv.X", "123/123"),
            ({"name": "Shaymin LV.X", "number": "126"}, "Shaymin Lv.X (Land Forme)", "126/127"),
            ({"name": "Entei & Raikou LEGEND", "number": "90"}, "Entei & Raikou Legend (top)", "90/95"),
        ]
        for card, name, number in accepted:
            product = {"productId": 1, "name": name, "number": number, "subtypes": ["Holofoil"]}
            with self.subTest(name=name):
                self.assertIsNone(coverage.product_finishes(card, product))
                self.assertEqual(coverage.product_finishes(card, product, title_labels=scope), {"holo"})
        refused = [
            ({"name": "Entei", "number": "113"}, "Entei Star", "113/115"),
            ({"name": "Empoleon", "number": "120"}, "Empoleon LV.X", "121/130"),
            ({"name": "Entei & Raikou LEGEND", "number": "90"}, "Entei & Raikou Legend (Bottom)", "90/95"),
        ]
        for card, name, number in refused:
            product = {"productId": 1, "name": name, "number": number, "subtypes": ["Holofoil"]}
            with self.subTest(refused=name):
                self.assertIsNone(coverage.product_finishes(card, product, title_labels=scope))

    def test_printed_total_must_be_the_sets_own(self):
        card = {"name": "Example One", "number": "1", "checklist": ["holo"]}
        product = {"productId": 1, "name": "Example One", "number": "1/4", "subtypes": ["Holofoil"]}
        scope = {"labels": ["Shiny"]}
        for number, accepted in (("1/4", True), ("001/004", True), ("1/99", False), ("1/104", False),
                                 ("SV1/SV94", False), ("1", True)):
            with self.subTest(number=number):
                found = coverage.product_finishes(card, dict(product, number=number), official_count=4)
                self.assertEqual(found, {"holo"} if accepted else None)
        self.assertIsNone(coverage.product_finishes(card, dict(product, name="Example One (Shiny)", number="1/99"),
                                                    title_labels=scope, official_count=4),
                          "A reviewed label never overrides another printed total")
        lettered = {"name": "Ampharos", "number": "H1", "checklist": ["holo"]}
        for number, accepted in (("H1/H32", True), ("H1/147", True), ("H1/SV32", False), ("H1/99", False)):
            with self.subTest(number=number):
                found = coverage.product_finishes(lettered, {"productId": 2, "name": "Ampharos", "number": number,
                                                             "subtypes": ["Holofoil"]}, official_count=147)
                self.assertEqual(found, {"holo"} if accepted else None)
        manifest = coverage.read_json(self.snapshot / "manifest.json")
        manifest["entries"][0]["officialCount"] = 4
        coverage.write_json(self.snapshot / "manifest.json", manifest)
        for group, expected in ((3, 4), *((side, None) for side in sorted(coverage.SIDE_GROUPS_WITHOUT_RELIABLE_TOTALS))):
            with self.subTest(group=group):
                evidence = coverage.current_inputs(self.root, "sample", {}, group_id=group)[3]
                self.assertEqual(evidence.official_count, expected,
                                 "Only a set's own main group carries a reliable printed total")
        subset = {"productId": 3, "name": "Snivy", "number": "RC1/RC25", "subtypes": ["Holofoil"], "groupId": 1465}
        self.assertEqual(coverage.product_finishes({"name": "Snivy", "number": "RC1"}, subset, official_count=113),
                         {"holo"}, "A reviewed subset group prints its own total")

    def test_labels_that_carry_printing_identity_never_merge_products_at_one_number(self):
        scope = {"labels": ["Shiny", "Alternate Art Secret", "Alpha", "Prime"]}
        card = {"name": "Example One", "number": "1", "checklist": ["holo"]}
        plain = {"productId": 1, "name": "Example One", "number": "1/4", "subtypes": ["Holofoil"]}
        for label in scope["labels"]:
            labeled = dict(plain, productId=2, name=f"Example One ({label})")
            with self.subTest(label=label):
                shared = coverage.compare({"a": card}, {}, {"1": [plain, labeled]}, title_labels=scope, official_count=4)
                self.assertEqual([product["productId"] for product in shared["a"]["products"]], [1])
                self.assertIn("market:product:2", shared, "The labelled product stays an unmatched market row")
                elsewhere = coverage.compare({"a": card}, {}, {"1": [dict(labeled, number="1/99")]},
                                             title_labels=scope, official_count=4)
                self.assertEqual(elsewhere["a"]["products"], [])

    def test_bracketed_trainer_names_include_cyrus_and_professor_willow(self):
        for card, name in (("Boss's Orders", "Boss's Orders [Cyrus]"),
                           ("Professor's Research", "Professor's Research [Professor Willow] (Full Art)")):
            product = {"productId": 1, "name": name, "number": "78/78", "subtypes": ["Holofoil"]}
            with self.subTest(name=name):
                self.assertEqual(coverage.product_finishes({"name": card, "number": "78"}, product), {"holo"})
        product = {"productId": 1, "name": "Boss's Orders [Lysandre]", "number": "78/78", "subtypes": ["Holofoil"]}
        self.assertIsNone(coverage.product_finishes({"name": "Boss's Orders", "number": "78"}, product))

    def test_arceus_ar_number_label_matches_only_its_own_number(self):
        product = {"productId": 1, "name": "Arceus (AR1)", "number": "AR1/AR9", "subtypes": ["Holofoil"]}
        self.assertEqual(coverage.product_finishes({"name": "Arceus", "number": "AR1"}, product), {"holo"})
        self.assertIsNone(coverage.product_finishes({"name": "Arceus", "number": "AR2"},
                                                    dict(product, number="AR2/AR9")))

    def test_shiny_vault_number_label_matches_only_its_own_number(self):
        card = {"name": "Lycanroc-GX", "number": "SV66"}
        product = {"productId": 197820, "name": "Lycanroc GX (SV66)", "number": "SV66/SV94",
                   "subtypes": ["Holofoil"]}
        self.assertEqual(coverage.product_finishes(card, product), {"holo"})
        self.assertIsNone(coverage.product_finishes(dict(card, number="SV67"),
                                                    dict(product, number="SV67/SV94")))

    def test_market_title_labels_are_bound_to_the_reviewed_group_and_report(self):
        self.keep_only("sample-001", products=(11,))
        self.fixture["products"]["results"][0]["name"] = "Example One (Team Plasma)"
        self.fixture["groups"] = {"success": True, "errors": [],
                                  "results": [{"groupId": 55, "name": "Sample Set"}]}
        self.assertEqual({row["reason"] for row in self.batch()[1]}, {"unmatchedMarket", "unmatchedMarketProduct"})
        self.conventions(marketTitleLabels=self.convention(sets={
            "sample": {"groupID": 55, "groupName": "Sample Set", "labels": ["Team Plasma"]},
        }))
        self.assertIsNone(coverage.market_title_label_scope(self.root, "sample", 56))
        self.assertEqual(self.batch()[1], [])
        captured = coverage.report(self.root, "sample", 55, self.fetch, revision="title-labels")
        self.assertEqual(captured["cards"]["sample-001"]["status"], "agree")
        archived = coverage.capture_directory(self.root, "sample", "title-labels")
        replayed = coverage.replay(self.root, archived)["sets"]["sample@title-labels"]
        self.assertEqual(replayed["cardRows"]["sample-001"]["replay"], captured["cards"]["sample-001"])
        self.assertEqual(coverage.certify(self.root, "sample", revision="title-labels"), 1)

        self.fixture["groups"]["results"][0]["name"] = "Renamed"
        with self.assertRaisesRegex(ValueError, "no longer uniquely named"):
            coverage.report(self.root, "sample", 55, self.fetch, revision="renamed-labels")
        self.conventions(marketTitleLabels=self.convention(sets={
            "sample": {"groupID": 55, "groupName": "Sample Set", "labels": [""]},
        }))
        with self.assertRaisesRegex(ValueError, "Invalid market title label scope"):
            coverage.market_title_label_scope(self.root, "sample", 55)


if __name__ == "__main__":
    unittest.main()
