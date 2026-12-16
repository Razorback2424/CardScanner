#!/usr/bin/env python3
"""Derive TCGplayer products for Magic printings Scryfall publishes no product for.

Scryfall leaves `tcgplayer_id` empty for whole families of paper printings that
TCGplayer does sell. Waiting for Scryfall leaves those printings unpriced, so
this script links them itself, one reviewed convention at a time, from a
retained Scryfall source and TCGCSV capture:

- `artSeries`: an Art Series card ("Memory Lapse // Memory Lapse", number 66)
  is the "Memory Lapse Art Card" product numbered 66 in TCGplayer's
  "Art Series: <set>" group; number "66s" is the "(Gold-Stamped ...)" product.

- `doubleSidedToken`: one product names and numbers two distinct faces in
  the same token set, and neither face has a competing listing.

Art Series links are one-to-one. Token links are reciprocal pairs. Both rules
link only the nonfoil finish. The output records the vendor title, group and
numbers so the reconciler can flag stale links.
"""

import argparse
from collections import defaultdict
import json
from pathlib import Path
import re
import sys

from build_magic_catalog import bulk_rows, capture_receipt, directory_rows, scope_exclusion
from audit_set_pricing import digest
from magic_double_sided_tokens import link_entry, match_pairs, vendor_numbers
from reconcile_magic_catalog import name_key, read_derived_table, vendor_catalog


ART_GROUP_PREFIX = "Art Series: "
ART_TITLE = re.compile(r"^(?P<name>.+?) Art Card(?: \((?P<index>\d+)/\d+\))?(?: \((?P<mark>Gold-Stamped [^()]+)\))?$")
ART_RULE = ('an Art Series card ("Memory Lapse // Memory Lapse", number 66) is the '
            '"Memory Lapse Art Card" product numbered 66 in TCGplayer\'s "Art Series: <set>" group; '
            'number "66s" is the "(Gold-Stamped ...)" product.')
DEFAULT_TABLE = Path("docs/research/magic-catalog/derived-marketplace-products.json")
DEFAULT_SWIFT = Path("TradingCardScanner/Games/Magic/MagicDerivedProducts.generated.swift")


def unpadded(number):
    return number.lstrip("0") or "0"


def art_groups(printing, sets, groups):
    """The one 'Art Series: <set>' group named for the art set or its parent set."""
    descriptor = sets[printing["set"]]
    parent = sets.get(descriptor.get("parent_set_code")) or {}
    names = {name_key(descriptor["name"].removesuffix(" Art Series")), name_key(parent.get("name", ""))}
    parent_group = groups.get(parent.get("tcgplayer_id"))
    if parent_group:
        names.add(name_key(parent_group["name"]))
    names.discard("")
    return [group_id for group_id, group in groups.items()
            if group["name"].startswith(ART_GROUP_PREFIX) and name_key(group["name"][len(ART_GROUP_PREFIX):]) in names]


def art_series_candidates(printing, products_by_group, sets, groups):
    found = art_groups(printing, sets, groups)
    if len(found) != 1:
        return []
    number = printing["collector_number"]
    signed = number.endswith("s")
    base = number[:-1] if signed else number
    if not base.isdigit():
        return []
    front = name_key(printing["name"].split(" // ")[0])
    matches = []
    for product in products_by_group.get(found[0], []):
        title = ART_TITLE.fullmatch(product["name"])
        if (title and name_key(title["name"]) == front and bool(title["mark"]) == signed
                and unpadded(base) in {unpadded(value) for value in vendor_numbers(product)}):
            matches.append(product)
    return matches


def derive(source, groups, products):
    sets = {record["code"]: record for record in directory_rows(source / "sets.json", "set")}
    products_by_group = defaultdict(list)
    for product in products.values():
        products_by_group[product["groupId"]].append(product)
    proposals = {}
    for printing in bulk_rows(source):
        if (scope_exclusion(printing) or printing.get("tcgplayer_id") is not None
                or printing.get("tcgplayer_etched_id") is not None or printing.get("layout") != "art_series"
                or "nonfoil" not in printing["finishes"]):
            continue
        candidates = art_series_candidates(printing, products_by_group, sets, groups)
        if len(candidates) == 1:
            proposals[printing["id"]] = (printing, candidates[0])
    claims = defaultdict(list)
    for printing_id, (_, product) in proposals.items():
        claims[product["productId"]].append(printing_id)
    entries = []
    for printing_id, (printing, product) in sorted(proposals.items()):
        if len(claims[product["productId"]]) != 1:
            continue
        entries.append({
            "printing": printing_id, "set": printing["set"], "name": printing["name"],
            "number": printing["collector_number"], "finish": "nonfoil", "rule": "artSeries",
            "groupID": product["groupId"], "productID": product["productId"],
            "title": product["name"], "vendorNumbers": vendor_numbers(product),
        })
    pairs, _ = match_pairs(bulk_rows(source), sets, groups, products)
    entries.extend(link_entry(link) for link in pairs.values())
    return sorted(entries, key=lambda entry: entry["printing"])


def render_swift(entries, table_name):
    def table(rule):
        lines = "".join(f'        "{entry["printing"]}": {entry["productID"]},\n'
                        for entry in entries if entry["rule"] == rule)
        return f"[\n{lines}    ]" if lines else "[:]"

    return (
        "// Generated by scripts/derive_magic_marketplace_products.py. Do not edit by hand.\n"
        f"// Source table: {table_name}\n"
        "\n"
        "extension MagicDerivedProducts {\n"
        "    /// One-to-one Art Series products eligible for nonfoil pricing.\n"
        f"    static let nonfoilProductByPrinting: [String: Int] = {table('artSeries')}\n"
        "\n"
        "    /// Certified physical-pair products pending a shared ownership model.\n"
        f"    static let doubleSidedTokenProductByPrinting: [String: Int] = {table('doubleSidedToken')}\n"
        "}\n"
    )


def write_table(path, entries, source_receipt):
    rules = {
        "artSeries": ART_RULE,
        "doubleSidedToken": ("Two distinct English paper faces of one token set share one explicitly "
                             "double-sided product with positional title and collector-number agreement. "
                             "Both faces must independently have no competing listing. Nonfoil only."),
    }
    lines = [f"    {json.dumps(entry, ensure_ascii=False, sort_keys=True)}" for entry in entries]
    document = ("{\n"
                f'  "rules": {json.dumps(rules, sort_keys=True)},\n'
                f'  "source": {json.dumps(source_receipt, sort_keys=True)},\n'
                '  "entries": [\n' + ",\n".join(lines) + "\n  ]\n}\n")
    json.loads(document)
    path.write_text(document, encoding="utf-8")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, help="Retained Scryfall source directory")
    parser.add_argument("--tcgcsv-capture", type=Path, help="Retained TCGCSV Magic capture directory")
    parser.add_argument("--table", type=Path, default=DEFAULT_TABLE)
    parser.add_argument("--swift-output", type=Path, default=DEFAULT_SWIFT)
    parser.add_argument("--check", action="store_true", help="Fail if the Swift table does not match the table")
    args = parser.parse_args(argv)
    try:
        if args.source or args.tcgcsv_capture:
            if not (args.source and args.tcgcsv_capture):
                parser.error("Give --source and --tcgcsv-capture together")
            build, groups, products = vendor_catalog(args.tcgcsv_capture)
            entries = derive(args.source, groups, products)
            write_table(args.table, entries, {
                "scryfall": capture_receipt(args.source), "tcgcsvBuild": build,
                "tcgcsvCaptureSHA256": digest(args.tcgcsv_capture / "capture.json")})
        document = read_derived_table(args.table)
        content = render_swift(document["entries"], (DEFAULT_TABLE.parent / args.table.name).as_posix())
        if args.check:
            current = args.swift_output.read_text(encoding="utf-8") if args.swift_output.exists() else None
            if current != content:
                print(f"Magic derived products: {args.swift_output} is stale; rerun without --check", file=sys.stderr)
                return 1
            return 0
        args.swift_output.write_text(content, encoding="utf-8")
        print(f"Magic derived products: {len(document['entries'])} printing(s)")
    except (OSError, KeyError, TypeError, ValueError) as error:
        print(f"Magic derived products: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
