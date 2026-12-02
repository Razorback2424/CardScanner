import copy
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from prepare_one_piece_op18_market import (
    EVENT, GROUP, RELEASE, SLEEPTIDS_IMAGE, SLEEPTIDS_TITLE, SOURCE, add_market_mappings,
)


class OP18MarketTests(unittest.TestCase):
    def setUp(self):
        self.number = "OP18-093"
        self.alias = {"provider": "tcgplayer", "sourceID": "733000"}
        self.printing = dict(id="base", canonicalCardID="card", artworkID="art", releaseID=RELEASE,
                             status="verified", language="en", treatment="Standard artwork",
                             supportedVariantIDs=["foil"], sourceAliases=[self.alias], marketMappings=[],
                             review={"evidence": [{"kind": "finish", "observationID": "proof"}]})
        self.proof = dict(retailerTitle="Sleeptids", retailerReferenceProductID="733000", number=self.number,
                          sourceArtworkAlias=self.number, sourceRole="retailer-exact-printing-specification",
                          finishVariantID="foil", treatment="Standard artwork",
                          retailerImageSHA256="retailer photo hash", matchedBandaiImageSHA256="official art hash")
        self.inputs = {
            "registry": {
                "canonicalCards": [{"id": "card", "name": "Sleeptids", "printedNumber": self.number}],
                "artworks": [{"id": "art", "imageSHA256": "official art hash"}],
                "printings": [self.printing, dict(self.printing, id="event", releaseID=EVENT, status="provisional",
                                                 supportedVariantIDs=[], marketMappings=[])],
            },
            "observations": [dict(id="proof", sourceURL=f"{SOURCE}/products", alias=self.alias,
                                  productEvidence=[RELEASE], printedEvidence=self.proof)],
            "inventories": [],
        }
        self.product = dict(productId=733000, name="Sleeptids", categoryId=68, groupId=GROUP,
                            extendedData=[{"name": "Number", "value": self.number}], presaleInfo={"isPresale": False})
        self.quote = dict(productId=733000, subTypeName="Foil", marketPrice=1.25)

    def add(self, products, quotes, image=None):
        def raw(rows):
            return json.dumps({"success": True, "errors": [], "results": rows}).encode()

        return add_market_mappings(self.inputs, raw(products), raw(quotes), "2026-12-02T15:00:00Z", image)

    def test_supported_base_lane_gets_exact_mapping_and_event_stays_held(self):
        event = copy.deepcopy(self.inputs["registry"]["printings"][1])
        before, after = self.add([self.product], [self.quote])
        self.assertEqual({item["identity"] for item in before}, {"base", "event"})
        self.assertEqual([item["identity"] for item in after], ["event"])
        self.assertEqual(len(self.printing["marketMappings"]), 1)
        mapping = self.printing["marketMappings"][0]
        self.assertEqual((mapping["productID"], mapping["variantID"], mapping["status"]), ("733000", "foil", "exact"))
        self.assertEqual(self.inputs["registry"]["printings"][1], event)
        self.assertEqual(self.inputs["observations"][-1]["printedEvidence"]["retailerEvidenceID"], "proof")
        self.add([self.product], [self.quote])
        self.assertEqual(len(self.printing["marketMappings"]), 1)
        self.assertEqual(len(self.inputs["inventories"]), 1)

    def test_renamed_sleeptids_requires_the_same_reviewed_photo(self):
        products = [dict(self.product, name=SLEEPTIDS_TITLE), dict(self.product, productId=735247)]
        receipt = dict(sourceURL=SLEEPTIDS_IMAGE, payloadSHA256=self.proof["retailerImageSHA256"])
        for image in (None, dict(receipt, payloadSHA256="different photo")):
            with self.subTest(image=image):
                self.add(products, [self.quote], image)
                self.assertFalse(self.printing["marketMappings"])
        self.add(products, [self.quote], receipt)
        mapping = self.printing["marketMappings"][0]
        self.assertEqual(mapping["productID"], "733000")
        self.assertEqual(mapping["qualifiers"]["productName"], SLEEPTIDS_TITLE)

    def test_missing_exact_evidence_or_ambiguous_listing_leaves_mapping_pending(self):
        for products, prices in (
            ([self.product], [dict(self.quote, subTypeName="Normal")]),
            ([dict(self.product, productId=735247)], [self.quote]),
            ([self.product, dict(self.product, productId=735247)], [self.quote]),
            ([dict(self.product, presaleInfo={"isPresale": True})], [self.quote]),
        ):
            with self.subTest(products=products, prices=prices):
                self.add(products, prices)
                self.assertFalse(self.printing["marketMappings"])
        self.proof["matchedBandaiImageSHA256"] = "unrelated art hash"
        self.add([self.product], [self.quote])
        self.assertFalse(self.printing["marketMappings"])

    def test_duplicate_quote_lanes_reject_the_input_without_applying_mappings(self):
        with self.assertRaisesRegex(ValueError, "Duplicate provider"):
            self.add([self.product], [self.quote, self.quote])
        self.assertFalse(self.printing["marketMappings"])


if __name__ == "__main__":
    unittest.main()
