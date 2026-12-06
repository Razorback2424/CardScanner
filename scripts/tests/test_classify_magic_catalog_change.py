import copy
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from build_magic_catalog import build_magic_v2, load_and_reassemble_magic_v2
from catalog_sharding import write_sharded_tree
from classify_magic_catalog_change import classify, main
import test_build_magic_catalog as builder_fixture
from test_build_magic_catalog import capture, images, uuid


class MagicChangeClassifierTests(unittest.TestCase):
    def setUp(self):
        fixture = builder_fixture.MagicV2BuilderTests()
        fixture.setUp()
        self.sets, self.descriptors, self.cards, self.families = (
            fixture.sets, fixture.descriptors, fixture.cards, fixture.families)
        self.folder = tempfile.TemporaryDirectory()
        self.root = Path(self.folder.name)
        self.count = 0
        self.previous = self.tree(self.cards)

    def tearDown(self):
        self.folder.cleanup()

    def tree(self, cards, descriptors=None, families=None, sets=None, previous=None, **build):
        self.count += 1
        source, output = self.root / f"source{self.count}", self.root / f"tree{self.count}"
        capture(source, sets or self.sets, cards)
        manifest, shards, _ = build_magic_v2(source, descriptors or self.descriptors,
                                             self.families if families is None else families,
                                             previous=previous, **build)
        write_sharded_tree(output, manifest=manifest, shard_bytes_by_path=shards, write_immutable_manifest=False)
        return output

    def classify(self, candidate):
        return classify(load_and_reassemble_magic_v2(self.previous), load_and_reassemble_magic_v2(candidate),
                        previous_policy="magic-catalog-1", candidate_policy="magic-catalog-1")

    def test_an_unchanged_catalog_publishes_nothing(self):
        report = self.classify(self.tree(self.cards))
        self.assertEqual(report, {"class": "none", "changes": {}})

    def test_a_printings_only_day_is_auto_not_none(self):
        added = {**self.cards[0], "id": uuid(117), "oracle_id": uuid(209), "name": "New Card",
                 "collector_number": "13", "image_uris": images(uuid(117), "front", "1900")}
        report = self.classify(self.tree([*self.cards, added]))
        self.assertEqual(report["class"], "auto")
        self.assertEqual(set(report["changes"]), {"printingAdded", "oracleAdded", "setDisplay:tileArtwork"})

    def test_image_stamp_and_set_display_changes_are_auto(self):
        restamped = {**self.cards[0], "image_uris": images(uuid(110), "front", "2000")}
        descriptors = copy.deepcopy(self.descriptors)
        descriptors[0]["displayName"] = "Fixture Set (Renamed)"
        report = self.classify(self.tree([restamped, *self.cards[1:]], descriptors=descriptors))
        self.assertEqual(report["class"], "auto")
        self.assertIn("printingField:imageStamp", report["changes"])
        self.assertIn("setDisplay:displayName", report["changes"])

    def test_image_stamp_only_is_auto(self):
        restamped = {**self.cards[0], "image_uris": images(uuid(110), "front", "2000")}
        report = self.classify(self.tree([restamped, *self.cards[1:]]))
        self.assertEqual(report["class"], "auto")
        self.assertIn("printingField:imageStamp", report["changes"])
        self.assertLessEqual(set(report["changes"]), {"printingField:imageStamp", "setDisplay:tileArtwork"})

    def test_removal_is_never_auto(self):
        candidate = self.tree(self.cards[:1] + self.cards[2:], families={},
                              previous=load_and_reassemble_magic_v2(self.previous),
                              approved_removals={uuid(111): "Withdrawn duplicate"})
        report = self.classify(candidate)
        self.assertEqual(report["class"], "review")
        self.assertEqual(report["changes"]["printingRemoved"]["examples"], [uuid(111)])

    def test_a_printing_family_change_needs_review_even_with_only_additions(self):
        added = {**self.cards[0], "id": uuid(117), "variation": True, "variation_of": uuid(110), "image_uris": None}
        families = copy.deepcopy(self.families)
        families["tst/12★"]["members"].append(
            {"id": uuid(117), "setCode": "tst", "collectorNumber": "12★", "label": "Second variation"})
        report = self.classify(self.tree([*self.cards, added], families=families))
        self.assertEqual(report["class"], "review")
        self.assertIn("printingAddedWithFamilyChange", report["changes"])
        self.assertIn("printingFamilies", report["changes"])

    def test_identity_marketplace_and_eligibility_changes_need_review(self):
        cases = {
            "printingField:tcgplayer_id": ([{**self.cards[0], "tcgplayer_id": 999}, *self.cards[1:]], None),
            "printingField:finishes": ([{**self.cards[0], "finishes": ["nonfoil"]}, *self.cards[1:]], None),
            "setDescriptor:scanEnabled": (self.cards, [{**self.descriptors[0], "scanEnabled": True},
                                                        *self.descriptors[1:]]),
        }
        for change, (cards, descriptors) in cases.items():
            with self.subTest(change=change):
                report = self.classify(self.tree(cards, descriptors=descriptors))
                self.assertEqual(report["class"], "review")
                self.assertIn(change, report["changes"])

    def test_a_new_set_needs_review(self):
        sets = [*self.sets, {"object": "set", "id": uuid(6), "code": "new", "name": "New Set",
                             "set_type": "expansion", "digital": False}]
        descriptors = [*self.descriptors, {"scryfallSetID": uuid(6), "code": "NEW", "displayName": "New Set",
                                           "setType": "expansion", "scanEnabled": False, "browseEnabled": False}]
        card = {**self.cards[0], "id": uuid(118), "set": "new", "set_id": uuid(6), "collector_number": "1", "image_uris": None}
        report = self.classify(self.tree([*self.cards, card], descriptors=descriptors, sets=sets))
        self.assertEqual(report["class"], "review")
        self.assertIn("setAdded", report["changes"])
        self.assertIn("printingInNewSet", report["changes"])

    def test_a_day_with_auto_and_review_oracle_additions_reports_both(self):
        sets = [*self.sets, {"object": "set", "id": uuid(6), "code": "new", "name": "New Set",
                             "set_type": "expansion", "digital": False}]
        descriptors = [*self.descriptors, {"scryfallSetID": uuid(6), "code": "NEW", "displayName": "New Set",
                                           "setType": "expansion", "scanEnabled": False, "browseEnabled": False}]
        in_old_set = {**self.cards[0], "id": uuid(117), "oracle_id": uuid(209), "name": "Old Set Card",
                      "collector_number": "13", "image_uris": None}
        in_new_set = {**self.cards[0], "id": uuid(118), "oracle_id": uuid(210), "name": "New Set Card",
                      "set": "new", "set_id": uuid(6), "collector_number": "1", "image_uris": None}
        report = self.classify(self.tree([*self.cards, in_old_set, in_new_set], descriptors=descriptors, sets=sets))
        self.assertEqual(report["class"], "review")
        self.assertEqual(report["changes"]["oracleAdded"]["class"], "auto")
        self.assertEqual(report["changes"]["oracleAddedNeedsReview"]["class"], "review")

    def test_cli_prints_the_class(self):
        self.assertEqual(main(["--previous", str(self.previous), "--candidate", str(self.tree(self.cards)),
                               "--output", str(self.root / "report.json")]), 0)
        self.assertTrue((self.root / "report.json").exists())


if __name__ == "__main__":
    unittest.main()
