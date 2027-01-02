#!/usr/bin/env python3
"""Link verified One Piece printings to the TCGplayer product their own evidence already names.

Offline replay. A verified printing with no market mapping can never show a price,
yet the reconcilers that verified it usually recorded the exact TCGplayer product
whose photo and finish lane they checked (``retailerReferenceProductID`` on its
finish evidence). No earlier pass turned that into a mapping, and no ledger counted
it: an unmapped verified printing does not hold its card family open.

A mapping is added only when every gate passes:

* the printing is verified, English, unmapped, and has exactly one finish;
* its reviewed finish evidence names exactly one product, for that finish and number;
* no other printing claims that product by mapping, alias or evidence;
* the product still exists once in the same marketplace group, with that one number;
* its title is unchanged from the title reviewed as evidence (event listings keep
  only the card name, so those titles must be the plain card title); and
* its only price lane is the printing's finish; and
* no photo review holds it (``one_piece_price_link_holds.json``): the listing's own
  photo must show the same printing as the catalog image.

Everything else stays open with one reason code. The script never changes an
existing mapping, identity, finish or certification. It writes builder inputs
(registry, observations, inventories) and two ledgers; it signs nothing.
"""

import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re

import catalog_exceptions
from certify_one_piece_coverage import GROUPS_URL, load_release, market_claims
from market_price_feeds import digest
from one_piece_tcgcsv_capture import TCGCSVSnapshot
from review_one_piece_base_market_mappings import base_title_matches


HOLDS = Path(__file__).with_name("one_piece_price_link_holds.json")
LANES = {"normal": "Normal", "foil": "Foil"}
EVENT_ROLE = "marketplace-event-stamp-listing"
SOURCE_GROUP = re.compile(r"https://tcgcsv\.com/tcgplayer/68/([1-9][0-9]*)/products")
LISTING_GROUP = re.compile(r"/Products/[1-9][0-9]*/68/([1-9][0-9]*)/")
DETAIL = ("The listing this printing was verified against keeps its product ID, group, number, title "
          "and sole finish lane in the retained capture.")


class Market:
    """Products and lanes of every group in one complete retained snapshot."""

    def __init__(self, directory):
        snapshot = TCGCSVSnapshot(directory, "catalog-replay/1.0", 0.15, offline=True, category_id=68)
        if snapshot.manifest.get("complete") is not True or snapshot.manifest.get("upstreamBuild") != snapshot.upstream_build:
            raise ValueError("Linking requires a complete retained TCGCSV snapshot")
        self.build = snapshot.upstream_build
        self.products, self.lanes, self.captures = defaultdict(list), defaultdict(Counter), {}
        for group in snapshot.fetch_json(GROUPS_URL)["results"]:
            base = f"https://tcgcsv.com/tcgplayer/68/{group['groupId']}"
            for product in snapshot.fetch_json(base + "/products")["results"]:
                self.products[product["productId"]].append(product)
            for price in snapshot.fetch_json(base + "/prices")["results"]:
                self.lanes[price["productId"]][price["subTypeName"]] += 1
            self.captures[group["groupId"]] = tuple(snapshot.manifest["captures"][f"{base}/{kind}"]
                                                    for kind in ("products", "prices"))


def evidence_group(observation):
    fields = observation["printedEvidence"]
    if group := fields.get("marketplaceGroupID"):
        return int(group)
    match = (LISTING_GROUP.match(fields.get("retailerListingPath", ""))
             or SOURCE_GROUP.fullmatch(observation["sourceURL"]))
    return int(match[1]) if match else None


def load_holds(path=HOLDS):
    """Return {product ID: held row}. Each row names one printing, its card number and why it is held."""
    rows = json.loads(path.read_text())["holds"]
    holds = {row["productID"]: row for row in rows}
    if len(holds) != len(rows) or any(not row[key] for row in rows for key in ("printingID", "number", "detail")):
        raise ValueError("Every held price link needs its own product, printing, number and detail")
    return holds


def decide(printing, card, observations, claims, aliases, market, holds):
    """Return (mapping evidence, None) or (None, reason, detail) for one unmapped verified printing."""
    variants = printing.get("supportedVariantIDs") or []
    if len(variants) != 1 or variants[0] not in LANES:
        return None, "severalFinishes", "The printing does not have exactly one marketplace finish"
    proofs = [observations[row["observationID"]] for row in printing["review"]["evidence"] if row["kind"] == "finish"]
    named = [row for row in proofs if row["printedEvidence"].get("retailerReferenceProductID")]
    products = {int(row["printedEvidence"]["retailerReferenceProductID"]) for row in named}
    if not products:
        return None, "noReviewedMarketProduct", "Its finish evidence does not name a marketplace product"
    if len(products) != 1:
        return None, "ambiguousMarketProduct", f"Its finish evidence names {sorted(products)}"
    pid, proof = next(iter(products)), named[0]
    fields = proof["printedEvidence"]
    if fields.get("finishVariantID") != variants[0] or fields.get("number") != card["printedNumber"]:
        return None, "marketEvidenceMismatch", f"Product {pid} was reviewed for another finish or number"
    if (claims.get(pid, set()) | aliases.get(pid, set())) != {printing["id"]}:
        return None, "sharedMarketProduct", f"Product {pid} is claimed by another printing"
    if held := holds.get(pid):
        if (held["printingID"], held["number"]) != (printing["id"], card["printedNumber"]):
            raise ValueError(f"The hold on product {pid} names another printing")
        return None, "photoNotConfirmed", f"Product {pid}: {held['detail']}"
    found = market.products.get(pid, [])
    if len(found) != 1:
        return None, "marketProductMissing", f"Product {pid} is not in the retained capture exactly once"
    product = found[0]
    numbers = [row["value"] for row in product.get("extendedData", []) if row["name"] == "Number"]
    if numbers != [card["printedNumber"]] or product["groupId"] != evidence_group(proof):
        return None, "marketProductMoved", f"Product {pid} changed its number or group"
    title = fields.get("retailerTitle") or fields.get("name") or ""
    if not (product["name"] == title or fields.get("sourceRole") == EVENT_ROLE
            and base_title_matches(product["name"], card["name"], card["printedNumber"])):
        return None, "marketTitleChanged", f"Product {pid}: reviewed {title!r}, now {product['name']!r}"
    lanes, lane = market.lanes.get(pid, Counter()), LANES[variants[0]]
    if not lanes:
        return None, "noMarketLane", f"Product {pid} has no price lane in the retained capture"
    if lanes != Counter({lane: 1}):
        return None, "marketLaneConflict", f"Product {pid}: expected only {lane}, found {sorted(lanes.elements())}"
    return (product, lane, proof), None, None


def link(release, market, holds):
    registry = release["registry"]
    observations = {row["id"]: row for row in release["observations"]}
    cards = {row["id"]: row for row in registry["canonicalCards"]}
    claims, aliases = market_claims(registry, observations), defaultdict(set)
    for printing in registry["printings"]:
        for alias in printing["sourceAliases"]:
            if alias["provider"] == "tcgplayer":
                aliases[int(alias["sourceID"])].add(printing["id"])
    before, after, added = [], [], []
    for printing in registry["printings"]:
        if printing["status"] != "verified" or printing["language"] != "en" or printing["marketMappings"]:
            continue
        card = cards[printing["canonicalCardID"]]
        number, variant = card["printedNumber"], (printing.get("supportedVariantIDs") or [None])[0]
        code = printing.get("releaseID") or number.split("-")[0]
        before.append(catalog_exceptions.row("one-piece", code, printing["id"], "verifiedWithoutPriceLink", number))
        found, reason, detail = decide(printing, card, observations, claims, aliases, market, holds)
        if reason:
            after.append(catalog_exceptions.row("one-piece", code, printing["id"], reason, f"{number}: {detail}"))
            continue
        product, lane, proof = found
        group, pid = product["groupId"], str(product["productId"])
        products_capture, prices_capture = market.captures[group]
        qualifiers = {"groupID": str(group), "productName": product["name"], "finish": lane}
        oid = f"reviewed-market:{printing['id']}:{pid}:{variant}"
        presentation = {name: printing[key] for name, key in (("treatment", "treatment"), ("stamp", "stamp"),
                                                              ("distribution", "distributionLabel")) if printing.get(key)}
        added.append({"id": oid, "kind": "market", "alias": {"provider": "tcgplayer", "sourceID": pid},
                      "sourceURL": products_capture["sourceURL"], "observedAt": products_capture["observedAt"],
                      "language": "en", "payloadSHA256": products_capture["payloadSHA256"],
                      "productEvidence": [printing["releaseID"]] if printing.get("releaseID") else [],
                      "printedEvidence": {"number": number, "marketProductID": pid, "marketVariantID": lane,
                                          "finishVariantID": variant, "market": "us", "currency": "USD",
                                          "condition": "aggregate", "retailerEvidenceID": proof["id"],
                                          "sourcePricePayloadSHA256": prices_capture["payloadSHA256"], **presentation,
                                          **{f"qualifier:{key}": value for key, value in qualifiers.items()}}})
        printing["marketMappings"] = [{
            "printingID": printing["id"], "provider": "tcgplayer", "productID": pid, "providerVariantID": lane,
            "variantID": variant, "market": "us", "currency": "USD", "condition": "aggregate",
            "qualifiers": qualifiers, "status": "exact",
            "review": {"reference": f"{products_capture['sourceURL']}#{pid}",
                       "evidence": [{"kind": kind, "observationID": oid, "detail": DETAIL}
                                    for kind in ("printedIdentity", "marketIdentity")]}}]
    if added:
        release["observations"].extend(added)
        release["inventories"].append({"provider": "tcgplayer", "paginationComplete": False,
                                       "snapshotID": "reviewed-market:" + digest(market.build.encode()),
                                       "observationIDs": sorted(row["id"] for row in added)})
    return before, after, added


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--release", type=Path, required=True, help="Live payload, verified envelope or unsigned candidate")
    parser.add_argument("--market-captures", type=Path, required=True, help="Complete retained category 68 snapshot")
    parser.add_argument("--output", type=Path, required=True, help="New directory for builder inputs and ledgers")
    args = parser.parse_args()
    if args.output.exists():
        parser.error("Use a new output directory")
    release, payload_sha = load_release(args.release)
    market = Market(args.market_captures)
    before, after, added = link(release, market, load_holds())
    args.output.mkdir(parents=True)
    for name in ("registry", "observations", "inventories"):
        (args.output / f"{name}.json").write_text(json.dumps(release[name], ensure_ascii=False, sort_keys=True))
    source = {"releasePayloadSHA256": payload_sha, "tcgcsvBuild": market.build}
    catalog_exceptions.write_ledger(args.output / "ledger-before.json", before, source=source)
    document = catalog_exceptions.write_ledger(args.output / "ledger-after.json", after, source=source)
    print(f"{len(before)} verified printings without a price link; {len(added)} linked; {len(after)} still open")
    print(json.dumps(document["summary"]["byReason"], indent=1))


if __name__ == "__main__":
    main()
