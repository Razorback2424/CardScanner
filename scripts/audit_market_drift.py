#!/usr/bin/env python3
"""Compare two retained TCGCSV captures of one game, before trusting a ledger's count.

A reconciliation ledger only counts rows its catalog already knows, measured
against one day's capture. This read-only check covers what that leaves out:

* ``added`` numbered products, which no ledger row mentions yet;
* ``renamed`` or ``renumbered`` products. The app and the builders match the exact
  name, so a rename alone stops a mapped price;
* ``removed`` products; and
* ``laneLost`` / ``laneGained``. TCGCSV lists a price lane only while someone sells
  that finish. A lost lane never disproves a finish, and a new lane alone never
  proves one (sellers mislabel). Treat a certificate row that differs only by a
  lane as market noise, and keep the reviewed finish.

Each capture may use any layout the capture scripts write. Offline only.
"""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re

PRODUCT_FILE = re.compile(r"(?:(?:1|2|3|68|71)-)?([1-9][0-9]*)-products\.json")


def results(path):
    document = json.loads(path.read_bytes())
    if document.get("success") is not True or document.get("errors"):
        raise ValueError(f"Failed or malformed capture response: {path}")
    return document["results"]


def read_capture(root):
    """Return numbered products and their price lanes, by product ID."""
    files = [(path, match[1]) for path in sorted(root.glob("*-products.json"))
             if (match := PRODUCT_FILE.fullmatch(path.name))]
    if not files:
        raise ValueError(f"No TCGCSV product files in {root}")
    products, lanes, groups = {}, defaultdict(set), set()
    for path, group in files:
        groups.add(int(group))
        for product in results(path):
            numbers = tuple(row["value"] for row in product.get("extendedData", []) if row["name"] == "Number")
            if numbers:
                products[product["productId"]] = {"group": product["groupId"], "name": product["name"],
                                                  "numbers": numbers}
        for price in results(path.with_name(path.name.replace("-products.json", "-prices.json"))):
            lanes[price["productId"]].add(price["subTypeName"])
    return products, lanes, groups


def compare(before, after):
    old, old_lanes, old_groups = before
    new, new_lanes, new_groups = after
    rows = []

    def add(kind, product_id, detail):
        source = new.get(product_id) or old[product_id]
        rows.append({"kind": kind, "productID": product_id, "groupID": source["group"], "name": source["name"],
                     "number": "/".join(source["numbers"]), "detail": detail})

    for product_id in sorted(old.keys() | new.keys()):
        if product_id not in old:
            add("added", product_id, "new group" if new[product_id]["group"] not in old_groups else "")
        elif product_id not in new:
            # An uncaptured group says nothing about its products.
            if old[product_id]["group"] in new_groups:
                add("removed", product_id, "")
        else:
            was, now = old[product_id], new[product_id]
            if was["name"] != now["name"]:
                add("renamed", product_id, f"{was['name']} → {now['name']}")
            if (was["numbers"], was["group"]) != (now["numbers"], now["group"]):
                add("renumbered", product_id, f"{was['group']} {was['numbers']} → {now['group']} {now['numbers']}")
            for kind, changed in (("laneLost", old_lanes[product_id] - new_lanes[product_id]),
                                  ("laneGained", new_lanes[product_id] - old_lanes[product_id])):
                if changed:
                    add(kind, product_id, ", ".join(sorted(changed)))
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--before", type=Path, required=True, help="Folder holding the older *-products.json files")
    parser.add_argument("--after", type=Path, required=True, help="Folder holding the newer *-products.json files")
    parser.add_argument("--output", type=Path, help="Write every row as JSON")
    args = parser.parse_args()
    rows = compare(read_capture(args.before), read_capture(args.after))
    if args.output:
        args.output.write_text(json.dumps(rows, indent=1, ensure_ascii=False) + "\n")
    for kind, count in Counter(row["kind"] for row in rows).most_common():
        print(f"{count:6d}  {kind}")
    for row in rows:
        if row["kind"] in ("renamed", "renumbered", "removed"):
            print(f"  {row['kind']} {row['productID']} #{row['number']}: {row['detail'] or row['name']}")


if __name__ == "__main__":
    main()
