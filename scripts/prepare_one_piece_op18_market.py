#!/usr/bin/env python3
"""Replay post-release OP-18 evidence against the verified revision 7 payload."""

import argparse
from collections import defaultdict
import json
from pathlib import Path

from audit_one_piece_coverage import capture_inventory, compare, discovery_inputs
from capture_one_piece_products import ProductCapture
from catalog_exceptions import row, write_ledger
from market_price_feeds import digest, instant, validate_response
from one_piece_tcgcsv_capture import TCGCSVSnapshot
from review_one_piece_base_market_mappings import base_title_matches


SERIES = "569118"
RELEASE = f"product:bandai-series:{SERIES}"
EVENT = "event:the-dominance-of-god-release-event-cards"
GROUP = 24833
SOURCE = f"https://tcgcsv.com/tcgplayer/68/{GROUP}"
SLEEPTIDS_TITLE = "Sleeptids (...That Terrifies the Children Most!!!)"
SLEEPTIDS_IMAGE = "https://product-images.tcgplayer.com/fit-in/600x600/733000.jpg"


def exact_base_title(product, same_number, proof, name, number, image_receipt):
    if not base_title_matches(proof.get("retailerTitle", ""), name, number):
        return False
    if number == "OP18-093" and product["productId"] == 733000 and product["name"] == SLEEPTIDS_TITLE:
        # The post-release split reused the unqualified title for another artwork.
        return (image_receipt is not None and image_receipt["sourceURL"] == SLEEPTIDS_IMAGE
                and image_receipt["payloadSHA256"] == proof.get("retailerImageSHA256"))
    return (base_title_matches(product["name"], name, number)
            and sum(base_title_matches(p["name"], name, number) for p in same_number) == 1)


def add_market_mappings(inputs, products_raw, prices_raw, observed_at, image_receipt):
    products = validate_response(products_raw, 68, GROUP, "products", upstream=True)
    prices = validate_response(prices_raw, 68, GROUP, "prices", upstream=True)
    by_number = defaultdict(list)
    for product in products:
        numbers = [f["value"] for f in product.get("extendedData", []) if f["name"] == "Number"]
        if len(numbers) == 1:
            by_number[numbers[0]].append(product)
    lanes = {(row["productId"], row["subTypeName"]) for row in prices}
    registry = inputs["registry"]
    cards = {c["id"]: c for c in registry["canonicalCards"]}
    artworks = {a["id"]: a for a in registry["artworks"]}
    observations = {o["id"]: o for o in inputs["observations"]}
    used = {int(m["productID"]) for p in registry["printings"] for m in p["marketMappings"]
            if m["provider"] == "tcgplayer" and m["status"] == "exact"
            and m["qualifiers"].get("groupID") == str(GROUP)}
    products_sha, prices_sha = digest(products_raw), digest(prices_raw)
    added, before, after = [], [], []
    for printing in registry["printings"]:
        if printing.get("releaseID") not in {RELEASE, EVENT}:
            continue
        card = cards[printing["canonicalCardID"]]
        name, number = card["name"], card["printedNumber"]
        if printing["releaseID"] == EVENT:
            issue = row("one-piece", "OP-18", printing["id"], "stampAndFinishNeedVerification", number)
            before.append(issue)
            after.append(issue)
            continue
        if printing["marketMappings"]:
            continue
        issue = row("one-piece", "OP-18", printing["id"], "baseMarketMappingPending", number)
        before.append(issue)
        if (printing["status"] != "verified" or printing["language"] != "en" or printing.get("stamp")
                or printing.get("distributionLabel") or printing.get("treatment") != "Standard artwork"
                or printing["supportedVariantIDs"] not in (["normal"], ["foil"])):
            after.append(issue)
            continue
        variant = printing["supportedVariantIDs"][0]
        lane = {"normal": "Normal", "foil": "Foil"}[variant]
        finish = next((observations[e["observationID"]] for e in printing["review"]["evidence"]
                       if e["kind"] == "finish"), None)
        proof = finish["printedEvidence"] if finish else {}
        if (not finish or finish["sourceURL"] != f"{SOURCE}/products" or RELEASE not in finish["productEvidence"]
                or finish["alias"] not in printing["sourceAliases"]
                or finish["alias"]["provider"] != "tcgplayer"
                or finish["alias"]["sourceID"] != proof.get("retailerReferenceProductID")
                or proof.get("sourceRole") != "retailer-exact-printing-specification"
                or proof.get("number") != number or proof.get("sourceArtworkAlias") != number
                or proof.get("finishVariantID") != variant or proof.get("treatment") != "Standard artwork"
                or not proof.get("retailerImageSHA256") or not proof.get("matchedBandaiImageSHA256")
                or proof["matchedBandaiImageSHA256"] != artworks[printing["artworkID"]].get("imageSHA256")):
            after.append(dict(issue, detail=f"{number}: missing exact printing evidence"))
            continue
        pid = finish["alias"]["sourceID"]
        same_number = by_number[number]
        product = next((p for p in same_number if str(p["productId"]) == pid), None)
        presale = product.get("presaleInfo") if product else None
        if (not isinstance(presale, dict) or presale.get("isPresale") is not False
                or product["productId"] in used or not exact_base_title(product, same_number, proof, name, number, image_receipt)):
            after.append(dict(issue, detail=f"{number}: exact post-release listing still needs review", evidence={"productID": pid}))
            continue
        if (product["productId"], lane) not in lanes:
            after.append(dict(issue, detail=f"{number}: missing {lane} lane", evidence={"productID": pid}))
            continue
        oid = f'op18-market:{printing["id"]}:{pid}:{variant}'
        qualifiers = dict(groupID=str(GROUP), productName=product["name"], finish=lane)
        fields = dict(number=number, marketProductID=pid, marketVariantID=lane, finishVariantID=variant,
                      market="us", currency="USD", condition="aggregate", treatment=printing["treatment"],
                      retailerEvidenceID=finish["id"], sourcePricePayloadSHA256=prices_sha,
                      **{f"qualifier:{k}": v for k, v in qualifiers.items()})
        detail = "The post-release listing agrees with the reviewed number, product ID, artwork and exact finish."
        if product["name"] == SLEEPTIDS_TITLE:
            fields["postReleaseRetailerImageSHA256"] = image_receipt["payloadSHA256"]
            detail = "The renamed listing retains the reviewed product ID and byte-identical artwork, with the same foil lane."
        added.append(dict(id=oid, kind="market", alias=finish["alias"], sourceURL=f"{SOURCE}/products",
                          observedAt=observed_at, language="en", payloadSHA256=products_sha,
                          productEvidence=[RELEASE], printedEvidence=fields))
        printing["marketMappings"].append(dict(
            printingID=printing["id"], provider="tcgplayer", productID=pid, providerVariantID=lane,
            variantID=variant, market="us", currency="USD", condition="aggregate", qualifiers=qualifiers,
            status="exact", review=dict(reference=f"{SOURCE}/products#{pid}", evidence=[
                dict(kind=kind, observationID=oid, detail=detail) for kind in ("printedIdentity", "marketIdentity")])))
        used.add(product["productId"])
    if added:
        inputs["observations"].extend(added)
        inputs["inventories"].append(dict(provider="tcgplayer", snapshotID=f"op18-market:{products_sha}:{prices_sha}",
                                          paginationComplete=False, observationIDs=sorted(o["id"] for o in added)))
    return before, after


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("verified-payload", "tcgcsv-capture", "bandai-capture", "output"):
        parser.add_argument(f"--{name}", required=True, type=Path)
    parser.add_argument("--sleeptids-capture", type=Path)
    args = parser.parse_args()
    payload = args.verified_payload.read_bytes()
    release = json.loads(payload)
    if release["revision"] != 7:
        parser.error("Expected the decoded, verified production revision 7")

    feed = TCGCSVSnapshot(args.tcgcsv_capture, "ScanStashCatalogReview/1.0", 0.15, offline=True)
    if feed.manifest.get("complete") is not True or feed.manifest.get("upstreamBuild") != feed.upstream_build:
        parser.error("Expected a complete retained TCGCSV snapshot")
    feed_docs = {}
    for kind in ("products", "prices"):
        url = f"{SOURCE}/{kind}"
        feed.fetch_json(url)
        receipt = feed.manifest["captures"][url]
        feed_docs[kind] = (args.tcgcsv_capture / receipt["rawFile"]).read_bytes(), receipt
    feed.finish()
    if instant(feed.upstream_build) <= instant("2026-11-20T00:00:00Z"):
        parser.error("Expected a post-release TCGCSV build")
    _, inventory = capture_inventory(ProductCapture(args.bandai_capture, offline=True), (SERIES,))
    coverage = compare(inventory, release)
    inputs = discovery_inputs(release, coverage)
    image_receipt = None
    if args.sleeptids_capture:
        image_receipt, _ = ProductCapture(args.sleeptids_capture, offline=True).capture(SLEEPTIDS_IMAGE, "733000.jpg")
    products, products_receipt = feed_docs["products"]
    prices, prices_receipt = feed_docs["prices"]
    before, after = add_market_mappings(inputs, products, prices, products_receipt["observedAt"], image_receipt)
    bandai_receipt = coverage[0]["source"]
    for presentation in coverage[0]["rows"]:
        if presentation["status"] == "missing-printing-or-appearance":
            issue = row("one-piece", "OP-18", presentation["artworkAlias"], "physicalPrintingNeedsVerification",
                        presentation["number"], {"sourceURL": bandai_receipt["sourceURL"]})
            before.append(issue)
            after.append(issue)
    source = dict(baselinePayloadSHA256=digest(payload), upstreamBuild=feed.upstream_build,
                  products=products_receipt, prices=prices_receipt, bandai=bandai_receipt)
    if image_receipt:
        source["sleeptidsImage"] = image_receipt
    args.output.mkdir()
    for key, value in inputs.items():
        (args.output / f"{key}.json").write_text(json.dumps(value) + "\n")
    write_ledger(args.output / "exceptions-before.json", before, source=source)
    write_ledger(args.output / "exceptions.json", after, source=source)


if __name__ == "__main__":
    main()
