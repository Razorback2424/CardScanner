from collections import Counter, defaultdict
from copy import deepcopy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from link_one_piece_verified_products import HOLDS, link, load_holds

URL = "https://tcgcsv.com/tcgplayer/68/23737/products"


class FakeMarket:
    build = "2027-01-01T20:05:48+0000"

    def __init__(self, *products, lanes=("Normal",)):
        self.products, self.lanes = defaultdict(list), defaultdict(Counter)
        for product in products:
            self.products[product["productId"]].append(product)
            self.lanes[product["productId"]] = Counter(lanes)
        capture = {"sourceURL": URL, "observedAt": "2027-01-02T07:00:00+00:00", "payloadSHA256": "a" * 64}
        self.captures = {23737: (capture, dict(capture, payloadSHA256="b" * 64))}


def product(pid=575936, name="Moby Dick", number="OP08-056", group=23737):
    return {"productId": pid, "groupId": group, "name": name,
            "extendedData": [{"name": "Number", "value": number}]}


def release():
    proof = {"id": "listing", "kind": "catalog", "language": "en", "sourceURL": URL,
             "alias": {"provider": "tcgplayer", "sourceID": "575936"},
             "printedEvidence": {"number": "OP08-056", "name": "Moby Dick", "finishVariantID": "normal",
                                 "marketplaceGroupID": "23737", "retailerReferenceProductID": "575936",
                                 "stamp": "Pre-Release gold stamp", "sourceRole": "marketplace-event-stamp-listing"}}
    printing = {"id": "STAMPED", "canonicalCardID": "one-piece:en:OP08-056", "language": "en", "status": "verified",
                "releaseID": "event:op08", "stamp": "Pre-Release gold stamp", "supportedVariantIDs": ["normal"],
                "sourceAliases": [proof["alias"]], "marketMappings": [],
                "review": {"evidence": [{"kind": "finish", "observationID": "listing"}]}}
    return {"registry": {"canonicalCards": [{"id": "one-piece:en:OP08-056", "printedNumber": "OP08-056",
                                             "name": "Moby Dick"}], "printings": [printing]},
            "observations": [proof], "inventories": []}


class LinkVerifiedProductTests(unittest.TestCase):
    def reason(self, document, market):
        original = deepcopy(document["registry"])
        before, after, added = link(document, market, {})
        self.assertEqual((len(before), len(added)), (1, 0))
        self.assertEqual(document["registry"], original)
        return after[0]["reason"]

    def test_links_the_exact_product_the_printing_was_verified_against(self):
        document = release()
        before, after, added = link(document, FakeMarket(product()), {})
        self.assertEqual((len(before), after, len(added)), (1, [], 1))
        mapping, = document["registry"]["printings"][0]["marketMappings"]
        self.assertEqual((mapping["productID"], mapping["providerVariantID"], mapping["variantID"]),
                         ("575936", "Normal", "normal"))
        fields = document["observations"][-1]["printedEvidence"]
        self.assertEqual((fields["stamp"], fields["retailerEvidenceID"]), ("Pre-Release gold stamp", "listing"))
        self.assertEqual(link(document, FakeMarket(product()), {}), ([], [], []))

    def test_holds_every_market_disagreement(self):
        cases = {
            "marketProductMissing": FakeMarket(),
            "marketProductMoved": FakeMarket(product(number="OP08-057")),
            "marketTitleChanged": FakeMarket(product(name="Moby Dick (Winner)")),
            "noMarketLane": FakeMarket(product(), lanes=()),
            "marketLaneConflict": FakeMarket(product(), lanes=("Normal", "Foil")),
        }
        for reason, market in cases.items():
            with self.subTest(reason):
                self.assertEqual(self.reason(release(), market), reason)
        self.assertEqual(self.reason(release(), FakeMarket(product(group=23738))), "marketProductMoved")

    def test_holds_ambiguous_or_shared_catalog_evidence(self):
        document = release()
        del document["observations"][0]["printedEvidence"]["retailerReferenceProductID"]
        self.assertEqual(self.reason(document, FakeMarket(product())), "noReviewedMarketProduct")
        document = release()
        document["registry"]["printings"][0]["supportedVariantIDs"] = ["foil"]
        self.assertEqual(self.reason(document, FakeMarket(product())), "marketEvidenceMismatch")
        document = release()
        other = dict(deepcopy(document["registry"]["printings"][0]), id="OTHER", status="provisional")
        document["registry"]["printings"].append(other)
        self.assertEqual(self.reason(document, FakeMarket(product())), "sharedMarketProduct")

    def test_a_photo_hold_keeps_the_printing_and_adds_no_link(self):
        held = {575936: {"productID": 575936, "printingID": "STAMPED", "number": "OP08-056", "detail": "no stamp"}}
        document = release()
        before, after, added = link(document, FakeMarket(product()), held)
        self.assertEqual((len(before), [row["reason"] for row in after], added), (1, ["photoNotConfirmed"], []))
        self.assertEqual(document, release())
        held[575936]["printingID"] = "OTHER"
        with self.assertRaisesRegex(ValueError, "names another printing"):
            link(release(), FakeMarket(product()), held)

    def test_reviewed_holds_are_complete(self):
        self.assertEqual(load_holds(HOLDS)[619216]["number"], "OP09-050")


if __name__ == "__main__":
    unittest.main()
