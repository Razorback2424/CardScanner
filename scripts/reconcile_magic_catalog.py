#!/usr/bin/env python3
"""Write the Magic exception ledger from a retained Scryfall and TCGCSV capture."""

import argparse
from collections import Counter, defaultdict
import gzip
import json
from pathlib import Path
import re
import sys
import unicodedata

from audit_magic_set_products import numbers_agree
from audit_set_pricing import capture, digest, validate_feed
from build_magic_catalog import (
    bulk_rows, capture_receipt, directory_rows, reviewed_card_exclusion, scope_exclusion,
)
from catalog_exceptions import read_ledger, row, write_ledger
from magic_double_sided_tokens import link_entry, match_pairs, vendor_numbers


TCGCSV = "https://tcgcsv.com"
NUMBER_RULE = "numbers_compatible: List prefix, printed set size, zero padding and a one-sided suffix agree"
REVIEW_POLICY = Path(__file__).resolve().parents[1] / "docs/research/magic-catalog/reviewed-ledger-scope-and-groups.json"


def vendor_catalog(directory):
    manifest = json.loads((directory / "capture.json").read_bytes())

    def read(route, filename):
        raw = capture(TCGCSV + route, directory / filename, manifest, False)
        if raw is None:
            raise ValueError(f"Missing captured TCGCSV file {filename}")
        return raw

    stamps = [read("/last-updated.txt", f"last-updated-{when}.txt").decode().strip()
              for when in ("start", "end")]
    if any(stamp != manifest["upstreamBuild"] for stamp in stamps):
        raise ValueError("TCGCSV files are not from one retained build")
    document = json.loads(read("/tcgplayer/1/groups", "groups-1.json"))
    groups = {group["groupId"]: group for group in document["results"]}
    if (document["success"] is not True or document["errors"] or not groups
            or document["totalItems"] != len(groups)):
        raise ValueError("Incomplete TCGCSV Magic group inventory")
    products = {}
    for group in groups:
        raw = read(f"/tcgplayer/1/{group}/products", f"1-{group}-products.json")
        for product in validate_feed(raw, 1, group, "products"):
            identity = product["productId"]
            if identity in products:
                raise ValueError(f"Duplicate TCGCSV Magic product {identity}")
            products[identity] = product
    return manifest["upstreamBuild"], groups, products


def name_key(name):
    text = unicodedata.normalize("NFKD", name).casefold()
    return "".join(char for char in text if char.isalnum())


def name_agrees(printing, product):
    source_names = [printing["name"], printing.get("printed_name"), printing.get("flavor_name")]
    source_names.extend(face["name"] for face in printing.get("card_faces", []))
    vendor_name = product["name"]
    names = {name_key(vendor_name), name_key(product.get("cleanName") or vendor_name)}
    # TCGplayer titles often append a parenthesized printing/treatment label.
    for label in re.split(r"\s+-\s+|\s*//\s*", vendor_name):
        previous = None
        while label != previous:
            previous = label
            label = re.sub(r"\s+(?:\([^()]*\)|\[[^\[\]]*\]|(?:Double.sided )?Token)\s*$", "", label,
                           flags=re.IGNORECASE)
            names.add(name_key(label))
    return any(name_key(name) in names for name in source_names if name)


# The List prints its source set code before the number ("XLN-217"), and
# vendors list that card as "217" or "217/279".
LOOSE_NUMBER = re.compile(r"(?:[A-Za-z0-9]{2,6}-)?[tT]?0*(\d+)([A-Za-z]|[★†])?")


def loose_number(number):
    """Return (digits, suffix) ignoring a List prefix, a printed set size and zero padding."""
    match = LOOSE_NUMBER.fullmatch(number.strip().split("/", 1)[0])
    return (match.group(1), (match.group(2) or "").casefold()) if match else None


def numbers_compatible(source, vendor):
    # Vendors often omit a treatment mark or letter suffix ("317★" is listed as
    # "317"). Two different suffixes still conflict.
    if numbers_agree(source, vendor):
        return True
    left, right = loose_number(source), loose_number(vendor)
    return (left is not None and right is not None and left[0] == right[0]
            and (not left[1] or not right[1] or left[1] == right[1]))


HELD = ("marketplaceProductDisagrees",
        "Hold vendor fallback: the vendor lists another collector number, or the product is missing from the capture.")
ACCEPTED = ("marketplaceListingDiffers",
            "Accepted: the vendor's number agrees; only its group or title convention differs.")


def holds_vendor_fallback(observation):
    """The PR 4.2 rule, by root cause. A vendor number that disagrees (or a
    product absent from the capture) may price a different printing, so the
    paid vendor fallback skips the pair; Scryfall's own price is unaffected.
    A group or title that differs alone is the vendor's filing or naming
    convention for the same printing ("Emblem - X", "X Art Card", box toppers
    filed under an extras group)."""
    return "issue" in observation or observation["differentNumber"]


def redispose(rows):
    """Applies the rule to an older ledger's review rows from their recorded
    evidence, for when its source captures are no longer retained."""
    result = []
    for entry in rows:
        if entry["reason"] != "marketplaceProductNeedsReview":
            result.append(entry)
            continue
        evidence = entry["evidence"]
        for (reason, detail), products in ((HELD, [p for p in evidence["products"] if holds_vendor_fallback(p)]),
                                           (ACCEPTED, [p for p in evidence["products"] if not holds_vendor_fallback(p)])):
            if products:
                result.append(row("magic", entry["set"], entry["identity"], reason, detail,
                                  {**evidence, "products": products}))
    return result


DERIVED_CHANGED = ("derivedProductChanged",
                   "Derived product no longer matches the capture; the app link needs a fresh derivation.")


def read_derived_table(path):
    document = json.loads(path.read_text(encoding="utf-8"))
    seen_printings = set()
    claims = defaultdict(list)
    for entry in document["entries"]:
        if (entry["printing"] in seen_printings
                or entry["finish"] != "nonfoil" or entry["rule"] not in {"artSeries", "doubleSidedToken"}
                or type(entry["productID"]) is not int or entry["productID"] <= 0):
            raise ValueError(f"Invalid derived Magic product {entry.get('printing')}")
        seen_printings.add(entry["printing"])
        claims[entry["productID"]].append(entry)
    for product_id, shared in claims.items():
        if len(shared) == 1 and shared[0]["rule"] == "artSeries" and "pairedPrinting" not in shared[0]:
            continue
        if len(shared) == 2:
            a, b = shared
            if (a["rule"] == b["rule"] == "doubleSidedToken"
                    and a.get("pairedPrinting") == b["printing"] and b.get("pairedPrinting") == a["printing"]
                    and all(a[field] == b[field] for field in ("set", "groupID", "title", "vendorNumbers"))):
                continue
        raise ValueError(f"Invalid derived Magic product claims for {product_id}")
    return document


def derived_products(path):
    """Printing ID → derived product entry (scripts/derive_magic_marketplace_products.py), or {}."""
    if path is None or not path.exists():
        return {}
    return {entry["printing"]: entry for entry in read_derived_table(path)["entries"]}


def reviewed_group_witness(printing, product, review):
    if product["groupId"] != review["group"]["id"]:
        return False
    if "players" in review:
        prefix = re.match(r"[a-z]+", printing["collector_number"])
        player = review["players"].get(prefix[0]) if prefix else None
        title = re.fullmatch(r"(.+) - (\d{4}) (.+?) \([A-Z0-9]+\)(?: \(SB\))?", product["name"])
        return bool(player and title and title[2] == review["year"] and name_key(title[3]) == name_key(player)
                    and name_agrees(printing, {"name": title[1]}))
    if suffix := review.get("titleSuffix"):
        return (product["name"].endswith(suffix)
                and name_key(product["name"].removesuffix(suffix)) == name_key(printing["name"]))
    return name_agrees(printing, product)


def reconcile(source, groups, products, derived=None, policy=None):
    directory = {record["code"]: record for record in directory_rows(source / "sets.json", "set")}
    visible_groups = {name_key(record["name"]) for record in groups.values()}
    pending = []
    excluded = Counter()
    sets_with_cards = set()
    policy = policy or {}
    exclusions = {entry["identity"]: entry for entry in policy.get("exclusions", [])}
    card_exclusions = {entry["identity"]: entry for entry in policy.get("cardExclusions", [])}
    group_reviews = {entry["identity"]: entry for entry in policy.get("groups", [])
                     if groups.get(entry["group"]["id"], {}).get("name") == entry["group"]["name"]}
    witnesses = defaultdict(set)
    pairs, pair_review = match_pairs(bulk_rows(source), directory, groups, products)
    proven_pairs = {identity: link_entry(link) for identity, link in pairs.items()}
    derived = derived or {}
    valid_pairs = {
        identity for identity, entry in proven_pairs.items()
        if derived.get(identity) == entry
        and derived.get(entry["pairedPrinting"]) == proven_pairs[entry["pairedPrinting"]]
    }
    for printing in bulk_rows(source):
        if reason := scope_exclusion(printing) or reviewed_card_exclusion(printing, card_exclusions):
            excluded[reason] += 1
            continue
        code = printing["set"]
        descriptor = directory[code]
        exclusion = exclusions.get(descriptor["id"])
        if exclusion and (code, descriptor["name"]) == (exclusion["printed"], exclusion["name"]):
            excluded[exclusion["type"]] += 1
            continue
        sets_with_cards.add(code)
        identity = printing["id"]
        ordinary = printing.get("tcgplayer_id")
        etched = printing.get("tcgplayer_etched_id")

        def record(reason, detail, **evidence):
            pending.append(row("magic", code, identity, reason, detail, evidence))

        if (link := derived.get(identity)) and link.get("rule") == "doubleSidedToken":
            if identity not in valid_pairs:
                record(*DERIVED_CHANGED, productID=link["productID"], title=link["title"],
                       **pair_review.get(identity, {}))
        elif ordinary is None and etched is None and link:
            product = products.get(link["productID"])
            if (product is None or product["groupId"] != link["groupID"] or product["name"] != link["title"]
                    or vendor_numbers(product) != link["vendorNumbers"]):
                record(*DERIVED_CHANGED, productID=link["productID"], title=link["title"])
        elif ordinary is None and etched is None:
            review = pair_review.get(identity, {})
            detail = ("Double-sided listing found; the capture does not establish a unique pair."
                      if review else "Deferred until Scryfall publishes an exact product ID.")
            record("noMarketplaceID", detail, **review)
        if "etched" in printing["finishes"] and (etched is None or etched == ordinary):
            record("noEtchedMarketplaceID", "Deferred until an independent etched listing is verified.")
        held = []
        accepted = []
        for product_id in sorted({value for value in (ordinary, etched) if value is not None}):
            product = products.get(product_id)
            if product is None:
                held.append({"productID": product_id, "issue": "absentFromCapture"})
                continue
            review = group_reviews.get(descriptor["id"])
            if (review and (code, descriptor["name"]) == (review["printed"], review["name"])
                    and reviewed_group_witness(printing, product, review)):
                witnesses[code].add(product_id)
            numbers = [field["value"] for field in product.get("extendedData", [])
                       if field["name"] == "Number" and field["value"].strip()]
            source_number = printing["collector_number"]
            different_number = bool(numbers) and not any(
                numbers_compatible(source_number, number) for number in numbers
            )
            different_name = not name_agrees(printing, product)
            expected_group = descriptor.get("tcgplayer_id")
            different_group = expected_group in groups and expected_group != product["groupId"]
            if not (different_number or different_name or different_group):
                continue
            observation = {
                "productID": product_id, "vendorGroupID": product["groupId"],
                "expectedGroupID": expected_group, "vendorName": product["name"], "vendorNumbers": numbers,
                "differentName": different_name, "differentNumber": different_number,
                "differentGroup": different_group,
            }
            (held if holds_vendor_fallback(observation) else accepted).append(observation)
        for (reason, detail), observations in ((HELD, held), (ACCEPTED, accepted)):
            if observations:
                record(reason, detail, sourceName=printing["name"], sourceNumber=printing["collector_number"],
                       products=observations)
    for code in sorted(sets_with_cards):
        descriptor = directory[code]
        if descriptor.get("tcgplayer_id") in groups or name_key(descriptor["name"]) in visible_groups:
            continue
        if len(witnesses[code]) >= 2:
            continue
        pending.append(row("magic", code, descriptor["id"], "noMarketplaceGroup",
                           "Deferred pending a reviewed group match.", {"name": descriptor["name"]}))
    return pending, dict(excluded)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path)
    parser.add_argument("--tcgcsv-capture", type=Path)
    parser.add_argument("--redispose", type=Path, help="Re-derive an older ledger's review rows from its evidence")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--review-policy", type=Path, default=REVIEW_POLICY,
                        help="Reviewed ledger-only exclusions and set-to-group evidence")
    parser.add_argument("--derived-products", type=Path,
                        default=Path("docs/research/magic-catalog/derived-marketplace-products.json"),
                        help="Derived products for printings Scryfall has none for (default: %(default)s)")
    args = parser.parse_args(argv)
    if bool(args.redispose) == bool(args.source and args.tcgcsv_capture):
        parser.error("Give --source and --tcgcsv-capture, or --redispose")
    try:
        if args.redispose:
            with gzip.open(args.redispose, "rt", encoding="utf-8") as stream:
                previous = json.load(stream)
            document = write_ledger(args.output, redispose(read_ledger(args.redispose)), source=previous["source"])
            print(json.dumps(document["summary"]["byReason"], sort_keys=True))
            return 0
        receipt = capture_receipt(args.source)
        build, groups, products = vendor_catalog(args.tcgcsv_capture)
        policy = json.loads(args.review_policy.read_bytes())
        pending, excluded = reconcile(args.source, groups, products, derived_products(args.derived_products), policy)
        source = {
            "scryfall": receipt, "tcgcsvBuild": build, "tcgcsvGroups": len(groups), "tcgcsvProducts": len(products),
            "tcgcsvCaptureSHA256": digest(args.tcgcsv_capture / "capture.json"),
            "outOfScopeCounts": excluded, "numberRule": NUMBER_RULE,
            "reviewPolicySHA256": digest(args.review_policy),
        }
        if args.derived_products.is_file():
            source["derivedProducts"] = {"path": args.derived_products.as_posix(),
                                         "sha256": digest(args.derived_products)}
        document = write_ledger(args.output, pending, source=source)
        print(json.dumps(document["summary"]["byReason"], sort_keys=True))
    except (OSError, KeyError, ValueError, TypeError) as error:
        print(f"Magic reconciliation: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
