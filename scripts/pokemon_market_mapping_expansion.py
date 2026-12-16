#!/usr/bin/env python3
"""Generate exact Pokémon printing-and-finish → TCGplayer product/lane mappings, set by set.

Offline: reads one retained, complete TCGCSV Pokémon capture and the app's Scan and
Browse inventory exported by `audit_pokemon_tcgcsv.py run` (signed catalog plus
TCGdex's own TCGplayer product links). Nothing is fetched, signed or published.

Every standard printing (finish `normal`, `holo` or `reverse`, no print run) is
classified exactly once:

- **mapped** — one marketplace product in a group bound to the app set has the
  card's exact number (and the set's printed total, when both state one), the
  card's exact normalized name and the finish's price lane, no other printing
  claims that product lane, and TCGdex's product link, when present, names the
  same product;
- **ambiguous** — evidence exists but does not settle one product, or the
  printing is not a signed checklist slot (several
  products, a disagreeing TCGdex link, a shared lane, a missing marketplace
  number, a treatment finish that needs a reviewed exception);
- **noMarketProduct** — no product or no price lane exists for that printing.

There is no fuzzy matching. Reviewed exceptions stay in the existing reviewed
files (`pokemon_catalog_v2.reviewed_market_mappings`); those keys are reported as
mapped by their reviewed source and are never regenerated here.

Commands:
- `generate --inventory APP-INVENTORY.json --capture CAPTURE-DIR --output FILE --report-dir DIR`
  writes the expansion rows `pokemon_catalog_v2.py candidate --mapping-expansion FILE` reads,
  a per-set coverage report, and a ledger of every unmapped printing with one reason code.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re
import sys
from typing import Any, Iterable, Mapping

import catalog_exceptions
from audit_pokemon_tcgcsv import (REVIEW_TREATMENT, STANDARD_LANES, allowed_sets, candidate_names, normalized,
                                  number_parts, read_source)
from market_price_feeds import packed

SCHEMA_VERSION = 1
TREATMENT_TAG = re.compile(r"\([^()]+\)|\[[^\[\]]+\]")
SERIES_DASH = re.compile(r"[A-Z][A-Za-z0-9&]{0,5} - (.+)")
MAPPED, AMBIGUOUS, NO_PRODUCT = "mapped", "ambiguous", "noMarketProduct"


def group_sets(groups: Iterable[Mapping[str, Any]], inventory: Mapping[str, Any],
               reviewed_groups: Mapping[str, int] | None = None,
               reviewed_subsets: Mapping[str, list[dict]] | None = None) -> dict[str, list[dict]]:
    """App set ID → the TCGCSV groups bound to it by exact name, code or the promo table, plus
    the reviewed `tcgplayerGroupID` bindings in the checklist's `finish-coverage.json`."""
    by_set: dict[str, list[dict]] = defaultdict(list)
    by_id = {}
    names = defaultdict(set)
    for entry in inventory["sets"]:
        names[normalized(entry["name"])].add(entry["id"])
    for group in groups:
        by_id[group["groupId"]] = group
        bound = allowed_sets(group, inventory)
        # TCGplayer also writes the series prefix with a dash ("SM - Lost Thunder"). That form
        # binds only when the remaining name is exactly one app set's name.
        dashed = SERIES_DASH.fullmatch(group["name"])
        if not bound and dashed and len(names[normalized(dashed[1])]) == 1:
            bound = set(names[normalized(dashed[1])])
        for set_id in bound:
            by_set[set_id].append(group)
    for set_id, group_id in (reviewed_groups or {}).items():
        if group_id in by_id and by_id[group_id] not in by_set[set_id]:
            by_set[set_id].append(by_id[group_id])
    # Reviewed subset groups (publisher/pokemon-finish-coverage-groups.json), read exactly as certification reads them.
    for set_id, subsets in (reviewed_subsets or {}).items():
        for subset in subsets:
            group = by_id.get(subset["groupID"])
            if group is None or group["name"] != subset["groupName"]:
                raise ValueError(f"Subset group {subset['groupID']} is no longer named {subset['groupName']!r}")
            if group not in by_set[set_id]:
                by_set[set_id].append(group)
    return by_set


def market_index(products: Mapping[int, Mapping[str, Any]]) -> dict[tuple[int, str, str], list[dict]]:
    """(group, local number, normalized name) → single-card products. Names compare exactly after normalization."""
    index: dict[tuple[int, str, str], list[dict]] = defaultdict(list)
    for product in products.values():
        if not product["singleCardCandidate"]:
            continue
        local, _ = number_parts(product["number"])
        if local is None:
            continue
        for name in candidate_names(product["name"]):
            index[product["groupID"], local, name].append(product)
    return index


def totals_match(market: str, app: str, local: str) -> bool:
    """Subset totals print with the subset prefix ("TG01/TG30"); the set's count is plain (30)."""
    if market == app:
        return True
    prefix = re.match(r"[A-Z]*", local).group(0)
    return bool(prefix) and market == prefix + app


def _app_number(value: str) -> str:
    text = value.strip()
    return str(int(text)) if text.isdigit() else text.lower()


def app_numbers_match(requested: str, candidate: str) -> bool:
    """`ProductCatalogIdentity.numbersMatch`, exactly. The app rethrows a mismatch
    on a mapped printing without its provider fallback, so a row it would reject
    must never be generated."""
    def parts(value):
        text = value.strip()
        if "//" in text:
            return "//".join(_app_number(piece) for piece in text.split("//")), None
        pieces = text.split("/", 1)
        return _app_number(pieces[0]), (_app_number(pieces[1]) if len(pieces) > 1 else None)
    (left, left_total), (right, right_total) = parts(requested), parts(candidate)
    if not left or left != right:
        return False
    return left_total is None or right_total is None or left_total == right_total


def tcgdex_product(card: Mapping[str, Any], finish: str) -> int | None:
    return next((market["productID"] for market in card.get("market", []) if market["variant"] == finish), None)


def classify_printing(card, finish, entry, groups, index, products, subset_prefixes=None):
    """Return (status, reason, product) for one standard printing.

    A product from a reviewed subset group may price only a card whose number carries that
    group's prefix (RC1); its printed total is the subset's own, as certification reads it.
    """
    subset_prefixes = subset_prefixes or {}
    lane = STANDARD_LANES[finish]
    linked = tcgdex_product(card, finish)
    if not groups:
        return NO_PRODUCT, "noMarketGroup", None
    local, denominator = number_parts(card.get("number"))
    if local is None:
        return AMBIGUOUS, "appNumberUnparsed", None
    official = entry.get("officialCount")
    found = {}
    for group in groups:
        prefix = subset_prefixes.get(group["groupId"])
        if prefix is not None and not re.fullmatch(prefix.lower() + r"[0-9]+", local.lower()):
            continue
        for product in index.get((group["groupId"], local, normalized(card["name"])), []):
            _, market_total = number_parts(product["number"])
            app_total = denominator or (str(official) if official else None)
            if prefix is None and market_total and app_total and not totals_match(market_total, app_total, local):
                continue
            found[product["productID"]] = product
    if not found:
        if linked is not None and linked in products:
            return AMBIGUOUS, "tcgdexProductIdentityMismatch", products[linked]
        return NO_PRODUCT, "noMatchingProduct", None
    listed = {pid: product for pid, product in found.items() if lane in product["lanes"]}
    if not listed:
        return NO_PRODUCT, "laneNotListed", None
    if len(listed) > 1:
        # Treatment listings (stamps, Cosmos, Prerelease) carry a bracketed tag.
        # Only an untagged product that TCGdex also links is the plain printing.
        plain = [p for p in listed.values() if not TREATMENT_TAG.search(p["name"])]
        if len(plain) == 1 and linked == plain[0]["productID"]:
            listed = {linked: plain[0]}
        else:
            return AMBIGUOUS, "multipleMarketProducts", None
    (product,) = listed.values()
    if REVIEW_TREATMENT.search(product["name"]):
        return AMBIGUOUS, "treatmentListing", product
    if linked is not None and linked != product["productID"]:
        return AMBIGUOUS, "tcgdexProductDisagrees", product
    if product["numberSource"] != "marketField":
        return AMBIGUOUS, "marketNumberMissing", product
    if not app_numbers_match(product["number"], card["number"]):
        return AMBIGUOUS, "appNumberCheckFails", product
    return MAPPED, "tcgdexAndNumber" if linked is not None else "exactNumberAndName", product


def generate(inventory: Mapping[str, Any], source_build: str, groups: list[dict],
             products: Mapping[int, Mapping[str, Any]], reviewed: list[dict],
             incomplete: Iterable[int] = (), slots: set | None = None,
             reviewed_groups: Mapping[str, int] | None = None,
             reviewed_subsets: Mapping[str, list[dict]] | None = None) -> dict[str, Any]:
    reviewed_keys = {(row["cardID"], row["variantID"]): row for row in reviewed}
    reviewed_lanes = {(row["groupID"], row["productID"], row["lane"]) for row in reviewed}
    # The reviewed finish files are the authority for every finish of the cards they cover.
    reviewed_cards = {row["cardID"] for row in reviewed}
    by_set = group_sets(groups, inventory, reviewed_groups, reviewed_subsets)
    incomplete = set(incomplete)
    index = market_index(products)
    printings, claims = [], defaultdict(list)
    for entry in inventory["sets"]:
        set_id = entry["id"]
        set_groups = sorted(by_set.get(set_id, []), key=lambda group: group["groupId"])
        subset_prefixes = {subset["groupID"]: subset["numberPrefix"] for subset in (reviewed_subsets or {}).get(set_id, [])}
        for card in entry["cards"]:
            for finish in card["browseFinishes"]:
                row = {"set": set_id, "printRun": entry.get("printRun"), "cardID": card["id"],
                       "variantID": finish, "name": card["name"], "number": card.get("number")}
                if (card["id"], finish) in reviewed_keys:
                    mapping = reviewed_keys[card["id"], finish]
                    row.update(status=MAPPED, reason="reviewedRevision2", groupID=mapping["groupID"],
                               productID=mapping["productID"], lane=mapping["lane"])
                elif entry.get("printRun") is not None:
                    row.update(status=NO_PRODUCT, reason="printRunLane")
                elif finish not in STANDARD_LANES:
                    row.update(status=AMBIGUOUS, reason="treatmentNeedsReviewedException")
                elif any(group["groupId"] in incomplete for group in set_groups):
                    # Upstream marked this inventory partial; absence or uniqueness cannot be proven.
                    row.update(status=AMBIGUOUS, reason="incompleteMarketInventory")
                elif card["id"] in reviewed_cards or set_id == "tcgplayer:24938":
                    row.update(status=AMBIGUOUS, reason="reviewedExceptionCard")
                else:
                    status, reason, product = classify_printing(card, finish, entry, set_groups, index, products,
                                                                subset_prefixes)
                    row.update(status=status, reason=reason)
                    if product is not None:
                        row.update(groupID=product["groupID"], productID=product["productID"],
                                   lane=STANDARD_LANES[finish], marketName=product["name"],
                                   marketNumber=product["number"])
                    if status == MAPPED:
                        claims[product["groupID"], product["productID"], STANDARD_LANES[finish]].append(row)
                printings.append(row)
    # Only effective printings (signed checklist slots with certificate changes applied) are exact printings.
    if slots is not None:
        for row in printings:
            if row["status"] == MAPPED and row["reason"] != "reviewedRevision2" and (
                    row["set"], row["cardID"], row["variantID"]) not in slots:
                row.update(status=AMBIGUOUS, reason="notSignedChecklistSlot")
                claims_key = (row["groupID"], row["productID"], row["lane"])
                claims[claims_key] = [other for other in claims[claims_key] if other is not row]
    # One marketplace lane prices exactly one printing.
    for lane_key, rows in claims.items():
        if len(rows) > 1 or lane_key in reviewed_lanes:
            for row in rows:
                row.update(status=AMBIGUOUS, reason="sharedMarketLane")
    mappings = sorted(
        ({"cardID": row["cardID"], "setID": row["set"], "variantID": row["variantID"], "groupID": row["groupID"],
          "productID": row["productID"], "lane": row["lane"], "number": row["marketNumber"],
          "marketName": row["marketName"], "allowsMissingMarketNumber": False}
         for row in printings if row["status"] == MAPPED and row["reason"] != "reviewedRevision2"),
        key=lambda row: (row["cardID"], row["variantID"]))
    return {"printings": printings, "mappings": mappings, "sourceBuild": source_build,
            "groups": {group["groupId"]: group for group in groups}, "bySet": by_set}


def set_recency(set_id: str, by_set: Mapping[str, list[dict]]) -> str:
    dates = [group.get("publishedOn") or "" for group in by_set.get(set_id, [])]
    return max(dates, default="")


def coverage(result: Mapping[str, Any], inventory: Mapping[str, Any],
             released: Mapping[str, str] | None = None) -> dict[str, Any]:
    """Per-set totals, newest first. `released` (set → date) comes from the checklist. Without
    it the marketplace group's `publishedOn` is used, which can move long after release."""
    per_set: dict[str, Counter] = defaultdict(Counter)
    reasons: dict[str, Counter] = defaultdict(Counter)
    for row in result["printings"]:
        per_set[row["set"], row["printRun"]][row["status"]] += 1
        reasons[row["status"]][row["reason"]] += 1
    names = {(entry["id"], entry.get("printRun")): entry["name"] for entry in inventory["sets"]}
    sets = []
    for (set_id, print_run), counts in per_set.items():
        total = sum(counts.values())
        sets.append({"set": set_id, "printRun": print_run, "name": names[set_id, print_run], "published": (released.get(set_id, "") if released is not None
                                   else set_recency(set_id, result["bySet"]))[:10],
                     "groups": sorted(group["groupId"] for group in result["bySet"].get(set_id, [])),
                     "printings": total, MAPPED: counts[MAPPED], AMBIGUOUS: counts[AMBIGUOUS],
                     NO_PRODUCT: counts[NO_PRODUCT]})
    sets.sort(key=lambda row: (row["published"], row["set"]), reverse=True)
    totals = Counter()
    for row in sets:
        totals.update({key: row[key] for key in ("printings", MAPPED, AMBIGUOUS, NO_PRODUCT)})
    new_groups = sorted({row["groupID"] for row in result["mappings"]})
    return {"schemaVersion": SCHEMA_VERSION, "sourceBuild": result["sourceBuild"],
            "signedCatalogRevision": inventory["revision"], "totals": dict(totals),
            "newMappings": len(result["mappings"]), "mappingGroups": len(new_groups),
            "reasons": {status: dict(counter.most_common()) for status, counter in reasons.items()},
            "sets": sets}


def markdown(report: Mapping[str, Any]) -> str:
    totals = report["totals"]
    lines = [
        "# Pokémon market mapping coverage",
        "",
        f"Generated by `scripts/pokemon_market_mapping_expansion.py` from TCGCSV build "
        f"`{report['sourceBuild']}` and the app inventory for signed v1 catalog revision "
        f"{report['signedCatalogRevision']}. Sets are ordered by the checklist's release date, newest first; "
        "sets without a checklist date come last.",
        "",
        f"- Printings classified: {totals['printings']:,}",
        f"- Mapped: {totals[MAPPED]:,} ({report['newMappings']:,} new exact bindings across "
        f"{report['mappingGroups']} marketplace groups, plus the reviewed revision 2 bindings)",
        f"- Ambiguous: {totals[AMBIGUOUS]:,}",
        f"- No market product: {totals[NO_PRODUCT]:,}",
        "",
        "## Reasons",
        "",
        "| Status | Reason | Printings |",
        "| --- | --- | ---: |",
    ]
    for status, reasons in report["reasons"].items():
        lines += [f"| {status} | `{reason}` | {count:,} |" for reason, count in reasons.items()]
    lines += ["", "## By set", "", "| Set | Name | Released | Printings | Mapped | Ambiguous | No product |",
              "| --- | --- | --- | ---: | ---: | ---: | ---: |"]
    for row in report["sets"]:
        label = f"{row['set']}` ({row['printRun']})" if row["printRun"] else f"{row['set']}`"
        lines.append(f"| `{label} | {row['name']} | {row['published'] or '—'} | {row['printings']} | "
                     f"{row[MAPPED]} | {row[AMBIGUOUS]} | {row[NO_PRODUCT]} |")
    return "\n".join(lines) + "\n"


def ledger_rows(printings: Iterable[Mapping[str, Any]]) -> list[dict]:
    return [catalog_exceptions.row(
        "pokemon", row["set"], "|".join(filter(None, (row["cardID"], row["variantID"], row["printRun"]))),
        row["reason"], row["name"],
        {key: row[key] for key in ("status", "number", "groupID", "productID", "marketName") if key in row})
        for row in printings if row["status"] != MAPPED]


def expansion_text(document: Mapping[str, Any]) -> str:
    """Readable, diffable JSON: the header fields, then one mapping per line."""
    header = {key: value for key, value in document.items() if key != "mappings"}
    lines = [json.dumps(row, ensure_ascii=False, sort_keys=True) for row in document["mappings"]]
    head = json.dumps(header, ensure_ascii=False, indent=2, sort_keys=True)[:-2]
    return head + ',\n  "mappings": [\n    ' + ",\n    ".join(lines) + "\n  ]\n}\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["generate"])
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--inventory", type=Path, required=True, help="app-inventory.json from an audit run")
    parser.add_argument("--capture", type=Path, required=True, help="A complete retained TCGCSV Pokémon capture")
    parser.add_argument("--output", type=Path, required=True, help="Expansion mappings for the v2 candidate")
    parser.add_argument("--report-dir", type=Path, required=True)
    args = parser.parse_args(argv)
    import pokemon_catalog_v2 as pk
    from certify_pokemon_finish_coverage import reviewed_subset_groups

    inventory = json.loads(args.inventory.read_bytes())
    source_build, groups, products, incomplete = read_source(args.capture)
    inputs = pk.read_inputs(args.repo)
    result = generate(inventory, source_build, groups, products,
                      pk.reviewed_market_mappings(args.repo, inputs["finish"]), incomplete,
                      pk.effective_slots(inputs),
                      {set_id: row["tcgplayerGroupID"] for set_id, row in
                       inputs["finish"]["finish-coverage.json"]["sets"].items() if row.get("tcgplayerGroupID")},
                      reviewed_subset_groups(args.repo))
    pk.validate_market_mappings(result["mappings"])
    released = {entry["providerID"]: entry["set"]["releaseDate"] for entry in inputs["checklist"]["entries"]
                if entry["set"].get("releaseDate")}
    report = coverage(result, inventory, released)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(expansion_text({
        "schemaVersion": SCHEMA_VERSION, "sourceBuild": source_build,
        "signedCatalogRevision": inventory["revision"],
        "policy": "Exact set group, number, printed total, normalized name and finish lane; signed checklist "
                  "slots only; one printing per lane; TCGdex's product link must agree when present. Generated "
                  "by scripts/pokemon_market_mapping_expansion.py.",
        "mappings": result["mappings"]}))
    args.report_dir.mkdir(parents=True, exist_ok=True)
    (args.report_dir / "coverage.json").write_bytes(packed(report))
    (args.report_dir / "coverage.md").write_text(markdown(report))
    catalog_exceptions.write_ledger(args.report_dir / "unmapped-ledger.json", ledger_rows(result["printings"]),
                                    source={"tcgcsvBuild": source_build,
                                            "signedCatalogRevision": inventory["revision"]})
    totals = report["totals"]
    print(f"{totals['printings']:,} printings: {totals[MAPPED]:,} mapped ({report['newMappings']:,} new), "
          f"{totals[AMBIGUOUS]:,} ambiguous, {totals[NO_PRODUCT]:,} without a market product")
    return 0


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    raise SystemExit(main())
