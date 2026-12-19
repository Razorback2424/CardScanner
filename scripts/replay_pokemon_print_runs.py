#!/usr/bin/env python3
"""Replay English Pokémon print-run evidence without publishing a certificate."""

import argparse
from collections import defaultdict
import json
from pathlib import Path
import re

import catalog_exceptions
from certify_pokemon_finish_coverage import (
    BASE, ROOT, SNAPSHOT, SnapshotMarket, checklist_entries, digest, local_number, name_key, write_json,
)


EDITION_LANES = {
    "firstEdition": {"1st Edition": "normal", "1st Edition Holofoil": "holo"},
    "unlimited": {"Unlimited": "normal", "Unlimited Holofoil": "holo"},
}
BASE_SET = {
    "firstEdition": (1663, "Base Set (Shadowless)", EDITION_LANES["firstEdition"]),
    "shadowless": (1663, "Base Set (Shadowless)", EDITION_LANES["unlimited"]),
    "unlimited": (604, "Base Set", {"Normal": "normal", "Holofoil": "holo"}),
}
STRUCTURAL = {"multiplePrintRuns", "ambiguousMarketGroup"}
EDITION_SOURCE = "https://www.psacard.com/info/tcg/pokemon-basics-guide"
PRODUCT_EVIDENCE = ROOT / "docs/research/pokemon-finish-coverage/reviewed-print-run-products.json"


def match_product(card, product, total):
    """Require the printed denominator and a title with at most its exact number suffix."""
    parts = product["number"].split("/")
    if len(parts) != 2 or tuple(map(local_number, parts)) != (local_number(card["number"]), str(total)):
        return False
    title = product["name"]
    m = re.fullmatch(r"(.+) \((\d+)\)", title)
    if m and local_number(m[2]) == local_number(card["number"]):
        title = m[1]
    return name_key(title) == name_key(card["name"])


def reviewed_product(card, product, total, group, review):
    if not review or (card["name"], f'{local_number(card["number"])}/{total}') != (review["name"], review["printed"]):
        return False
    observed = {"group": group, "id": product["productId"], "title": product["name"], "number": product["number"]}
    return observed == review["product"]


def reviewed(rule, label):
    if not rule.get("evidence") or not rule.get("sources") or not rule.get("approval"):
        raise ValueError(f"{label} for {rule.get('set')} needs evidence, sources and approval")
    runs = rule.get("printRuns")
    known = set(EDITION_LANES) | (set(BASE_SET) if rule.get("set") == "base1" else set())
    if runs is not None and (not runs or not set(runs) <= known):
        raise ValueError(f"{label} for {rule.get('set')} names an unknown print run")
    return runs or [None]


def checklist_removals(document):
    """Reviewed checklist finishes never printed, keyed by (set, card, print run or None for every run)."""
    removals = defaultdict(set)
    for rule in document.get("checklistRemovals", []):
        runs = reviewed(rule, "Checklist removal")
        if not rule.get("cards"):
            raise ValueError(f"Checklist removal for {rule.get('set')} lists no cards")
        for card_id in rule["cards"]:
            if not card_id.startswith(rule["set"] + "-"):
                raise ValueError(f"Checklist removal card {card_id} is outside {rule['set']}")
            for run in runs:
                removals[(rule["set"], card_id, run)].add(rule["finish"])
    return removals


def unpriced_finishes(document):
    """Reviewed finishes printed in English that no captured lane prices, keyed like checklist removals."""
    found = defaultdict(set)
    for rule in document.get("unpricedFinishes", []):
        runs = reviewed(rule, "Unpriced finish")
        if rule.get("confidence") != "high" or not rule.get("finish") or not rule.get("cards"):
            raise ValueError(f"Unpriced finish for {rule.get('set')} needs high confidence, a finish and cards")
        for card_id in rule["cards"]:
            if not card_id.startswith(rule["set"] + "-"):
                raise ValueError(f"Unpriced finish card {card_id} is outside {rule['set']}")
            for run in runs:
                found[(rule["set"], card_id, run)].add(rule["finish"])
    return found


def side_prints(document):
    """Reviewed products in another TCGplayer group, keyed by (set, card, print run or None).

    One product may witness several finishes of a card (one rule each), never one finish twice.
    """
    found = defaultdict(list)
    for rule in document.get("sidePrintProducts", []):
        runs = reviewed(rule, "Side-print product")
        product = rule.get("product", {})
        if (not rule.get("identity", "").startswith(rule.get("set", "?") + "-") or not rule.get("finish")
                or not rule.get("lane") or set(product) != {"group", "id", "title", "number"}):
            raise ValueError(f"Invalid side-print product for {rule.get('identity')}")
        if rule.get("addsSlot") is not None and (rule["addsSlot"] is not True or rule.get("confidence") != "high"):
            raise ValueError(f"A side print that adds a slot needs high confidence: {rule.get('identity')}")
        for run in runs:
            key = (rule["set"], rule["identity"], run)
            if any(other["finish"] == rule["finish"] for other in found[key]):
                raise ValueError(f"Duplicate side-print product for {key} {rule['finish']}")
            found[key].append(rule)
    return dict(found)


def side_print_lane(rule, products):
    """The reviewed lane, only when the capture still lists the exact product, title, number and lane."""
    product = rule["product"]
    listed = [p for batch in products.values() for p in batch if p["productId"] == product["id"]]
    if (len(listed) == 1 and (listed[0]["name"], listed[0]["number"]) == (product["title"], product["number"])
            and rule["lane"] in listed[0]["subtypes"]):
        return product["id"], rule["lane"], rule["finish"]
    return None


def replay(snapshot, market, original, reviews=None, removals=None, sides=None, unpriced=None):
    reviews = reviews or {}
    removals = removals or {}
    sides = sides or {}
    unpriced = unpriced or {}
    unused_unpriced = {(*key, finish) for key, finishes in unpriced.items() for finish in finishes}
    unused = {(*key, finish) for key, finishes in removals.items() for finish in finishes}
    unused_sides = {(*key, rule["finish"]) for key, rules in sides.items() for rule in rules}
    by_set = defaultdict(list)
    for row in original:
        by_set[row["set"]].append(row)
    directory = {group["groupId"]: group["name"] for group in market.groups}
    report, pending = {}, []
    for set_id, rows in sorted(by_set.items()):
        entries = checklist_entries(snapshot, set_id)
        runs = {entry["set"]["catalogID"].get("pokemonPrintRun") for entry in entries}
        if not any(row["reason"] == "multiplePrintRuns" for row in rows):
            pending.extend(rows)
            continue
        structural = [row for row in rows if row["reason"] in STRUCTURAL]
        mapped_groups = {row["evidence"].get("groupID") for row in structural} - {None}
        scopes = BASE_SET if set_id == "base1" else {}
        if not scopes and len(mapped_groups) == 1:
            group, = mapped_groups
            scopes = {run: (group, directory.get(group), lanes) for run, lanes in EDITION_LANES.items()}
        if (runs != scopes.keys() or len(entries) != len(runs)
                or any(not label or directory.get(group) != label for group, label, _ in scopes.values())):
            pending.extend(rows)
            continue

        pending.extend(row for row in rows if row["reason"] not in STRUCTURAL)
        sets_pending = defaultdict(dict)
        available = {}
        for entry in entries:
            run = entry["set"]["catalogID"]["pokemonPrintRun"]
            group, _, lanes = scopes[run]
            if group not in available:
                available[group] = market.products(group)
            products = available[group]
            resource = snapshot / entry["resource"]
            raw = resource.read_bytes()
            cards = {}
            for slot in json.loads(raw):
                if slot["setID"] != {"game": "pokemon", "providerID": set_id, "pokemonPrintRun": run}:
                    raise ValueError(f"Checklist row differs from print-run scope: {slot['providerID']}")
                card = cards.setdefault(slot["providerID"], {"number": slot["collectorNumber"],
                    "name": slot["name"], "required": set()})
                card["required"].add((slot.get("masterSetVariant") or {}).get("id") or "unknown")

            claimed = set()
            for card_id, card in cards.items():
                review = reviews.get(card_id)
                candidates = products.get(local_number(card["number"]), [])
                matches = [p for p in candidates if match_product(card, p, entry["officialCount"])
                           or reviewed_product(card, p, entry["officialCount"], group, review)]
                observed = [(product["productId"], lane, lanes[lane]) for product in matches
                            for lane in product["subtypes"] if lane in lanes]
                card["products"] = observed
                # A reviewed never-printed finish is dropped only while the market sells no lane for it.
                for scope in (run, None):
                    for side in sides.get((set_id, card_id, scope), []):
                        # A reviewed variant the checklist leaves out (an error print) is added only while its
                        # exact product still sells the lane; every other side print proves a listed slot.
                        if side["finish"] not in card["required"] and not side.get("addsSlot"):
                            continue
                        unused_sides.discard((set_id, card_id, scope, side["finish"]))
                        if side["product"]["group"] not in available:
                            available[side["product"]["group"]] = market.products(side["product"]["group"])
                        if lane := side_print_lane(side, available[side["product"]["group"]]):
                            if side["finish"] not in card["required"]:
                                card["required"].add(side["finish"])
                                card.setdefault("added", []).append(side["finish"])
                            observed.append(lane)
                            card.setdefault("sidePrints", []).append({"group": side["product"]["group"], **dict(zip(
                                ("productId", "lane", "finish"), lane))})
                listed = set()
                for scope in (run, None):
                    scoped = removals.get((set_id, card_id, scope), set()) & card["required"]
                    unused -= {(set_id, card_id, scope, finish) for finish in scoped}
                    listed |= scoped
                removed = sorted(listed - {finish for _, _, finish in observed})
                if removed:
                    card["removed"] = removed
                required = card["required"] = sorted(card["required"] - set(removed))
                # A reviewed unpriced finish counts only while no captured lane already proves it.
                sold = {finish for _, _, finish in observed}
                kept = set()
                for scope in (run, None):
                    scoped = unpriced.get((set_id, card_id, scope), set()) & set(required)
                    unused_unpriced -= {(set_id, card_id, scope, finish) for finish in scoped}
                    kept |= scoped - sold
                if kept:
                    card["unpriced"] = sorted(kept)
                # With no product in the edition's own group, every finish must come from reviewed side prints
                # or unpriced research, or the card must have no finish left in this edition.
                own = len(matches) == 1 or (not matches and len(observed) == len(card.get("sidePrints", [])))
                exact = own and sorted([finish for _, _, finish in observed] + sorted(kept)) == required
                if exact:
                    claimed.update(product_id for product_id, _, _ in observed)
                    card["confidence"] = "high"
                    if review and reviewed_product(card, matches[0], entry["officialCount"], group, review):
                        card["sources"] = review["sources"]
                else:
                    sets_pending[card_id][run] = {"required": required, "market": observed,
                                                 "candidateIDs": [p["productId"] for p in matches],
                                                 **({"removed": removed} if removed else {})}
            unresolved_products = sorted({p["productId"] for batch in products.values() for p in batch
                                          if set(lanes) & set(p["subtypes"])} - claimed)
            if unresolved_products:
                sets_pending[f"set:{set_id}"][run] = {"unresolvedProducts": unresolved_products}
            report.setdefault(set_id, {"printRuns": {}})["printRuns"][run] = {
                "groupID": group, "checklistSHA256": digest(raw),
                "sources": [EDITION_SOURCE, f"{BASE}/{group}/products", f"{BASE}/{group}/prices"],
                "cards": cards,
            }
        for identity, unresolved_runs in sets_pending.items():
            pending.append(catalog_exceptions.row("pokemon", set_id, identity, "printRunEvidenceIncomplete",
                "The edition needs exact name, full collector number and all reviewed finishes.",
                {"printRuns": unresolved_runs}))
        report[set_id]["certifiable"] = not sets_pending and not any(row["reason"] not in STRUCTURAL for row in rows)
    unused = {item for item in unused if item[0] in report}
    if unused:
        raise ValueError(f"Reviewed checklist removals no longer match a checklist slot: {sorted(unused, key=str)[:5]}")
    unused_sides = {item for item in unused_sides if item[0] in report}
    unused_unpriced = {item for item in unused_unpriced if item[0] in report}
    if unused_unpriced:
        raise ValueError(f"Reviewed unpriced finishes no longer match a checklist slot: {sorted(unused_unpriced, key=str)}")
    if unused_sides:
        raise ValueError(f"Reviewed side-print products no longer match a checklist slot: {sorted(unused_sides, key=str)}")
    return report, pending


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", required=True, type=Path)
    parser.add_argument("--baseline", required=True, type=Path)
    parser.add_argument("--ledger", required=True, type=Path)
    parser.add_argument("--evidence", required=True, type=Path)
    parser.add_argument("--certificate-candidate", type=Path, help="Write a branch-only finish-coverage candidate")
    args = parser.parse_args()
    market = SnapshotMarket(args.source)
    original = catalog_exceptions.read_ledger(args.baseline)
    product_evidence = json.loads(PRODUCT_EVIDENCE.read_bytes())
    reviews = {row["identity"]: row for row in product_evidence["records"]}
    report, pending = replay(ROOT / SNAPSHOT, market, original, reviews, checklist_removals(product_evidence),
                             side_prints(product_evidence), unpriced_finishes(product_evidence))
    source = {"baselineSHA256": digest(args.baseline.read_bytes()), "tcgcsvBuild": market.build,
              "tcgcsvCapture": market.directory.name, "productEvidenceSHA256": digest(PRODUCT_EVIDENCE.read_bytes())}
    write_json(args.evidence, {"schemaVersion": 2, "source": source, "sets": report})
    result = catalog_exceptions.write_ledger(args.ledger, pending, source=source)
    if args.certificate_candidate:
        coverage = json.loads((ROOT / SNAPSHOT / "finish-coverage.json").read_bytes())
        edition_sets = dict(coverage.get("printRunSets", {}))
        for set_id, entry in report.items():
            if not entry["certifiable"]:
                continue
            certificate = {run: {"tcgplayerGroupID": proof["groupID"], "checklistSHA256": proof["checklistSHA256"],
                                 "cards": {card_id: row["required"] for card_id, row in proof["cards"].items()},
                                 **({"slotChanges": changes} if (changes := {
                                     card_id: {key: row[key] for key in ("added", "removed") if row.get(key)}
                                     for card_id, row in proof["cards"].items()
                                     if row.get("removed") or row.get("added")}) else {})}
                           for run, proof in entry["printRuns"].items()}
            if set_id in edition_sets and edition_sets[set_id] != certificate:
                raise ValueError(f"Replay would replace a retained print-run certificate: {set_id}")
            edition_sets[set_id] = certificate
        coverage["printRunSets"] = edition_sets
        write_json(args.certificate_candidate, coverage)
    print(f"Open rows: {len(original)} → {result['summary']['total']}; {len(report)} sets assessed by print run")


if __name__ == "__main__":
    main()
