#!/usr/bin/env python3
"""Reason-coded finish ledger for signed Pokémon sets that no certification ledger covers.

certify_pokemon_finish_coverage.py report-all reads only the bundled checklist snapshot, so its "0 open rows"
says nothing about sets only the signed catalog carries: Black Star promos, POP Series, McDonald's, trainer
kits, Southern Islands, the 30th Celebration sets and Delta Reign. This replays those sets against one
retained TCGCSV capture with the certifier's own comparison and writes one catalog_exceptions ledger.

It measures only. Nothing here certifies a set, adds or removes a finish, or reads a title for certification.
Two reasons say what a future *reviewed* rule would close, and are not themselves evidence:

- titleLabel: agrees once labels that describe the card (its number, deck half, Delta Species) are read;
- stampLabel: agrees once the seller labels in STAMP_LABELS are read as their stamp or foil as well.

A missing lane is never evidence that a finish does not exist, so no reason claims one.
"""
from __future__ import annotations

import argparse
import base64
from collections import Counter, defaultdict
import json
from pathlib import Path
import re

from audit_pokemon_finish_repairs import ROOT, ledger, minimum_table
import catalog_exceptions
from certify_pokemon_finish_coverage import (
    LANES, SIGNED_SNAPSHOT, SNAPSHOT, TRAINER_CHARACTER_LABELS, SnapshotMarket, card_reason, compare, group_links,
    local_number, name_key, read_json, signed_checklist, signed_finish_evidence,
)
from market_price_feeds import digest

HOSTED_MANIFEST = Path("TradingCardScanner/PokemonCatalogV2/hosted-manifest.json")
STAMP_BINDINGS = Path("publisher/pokemon-stamp-bindings.json")
STANDARD = {"normal", "holo", "reverse"}
# Labels that describe the card itself, not one of several printings of it.
CARD_LABELS = {"delta species", "prime", "team plasma", "shiny", "full art", "full art promo", "supporter", "basic"}
NAME_SUFFIXES = (" lv x", " star")
LANE_LABELS = {"holo": "Holofoil", "holofoil": "Holofoil", "non holo": "Normal"}
# Seller label → (stamps, foil). Only used to size a future reviewed rule.
STAMP_LABELS = {
    "prerelease": ({"set-logo"}, None), "staff": ({"staff"}, None), "prerelease staff": ({"set-logo", "staff"}, None),
    "pokemon center exclusive": ({"pokemon-center"}, None), "pokemon center": ({"pokemon-center"}, None),
    "pokemon day stamped": ({"pokemon-day"}, None), "cosmos holo": (set(), "cosmos"), "cosmo holo": (set(), "cosmos"),
    "cosmos holofoil": (set(), "cosmos"), "cracked ice holo": (set(), "cracked-ice"),
}
KIT = re.compile(r"(\w+) trainer kit(?: (\d))? ?\((.+)\)", re.IGNORECASE)
KIT_GROUP = re.compile(r"(\w+) Trainer Kit(?: (\d))?: (.+) & (.+)")


def uncovered_sets(root, document):
    """Signed set IDs in neither the bundled checklist snapshot nor a finish certificate."""
    bundled = {entry["providerID"] for entry in read_json(root / SNAPSHOT / "manifest.json")["entries"]}
    coverage = read_json(root / SNAPSHOT / "finish-coverage.json")
    covered = bundled | set(coverage["sets"]) | set(coverage.get("printRunSets", {}))
    return sorted({entry["providerSetID"] for entry in document["entries"]} - covered)


def signed_links(groups, document, set_ids):
    """Set → (group IDs, this kit half, the group's other halves).

    The certifier's automatic links, plus two exact-name rules: a group named exactly like the set beats a shared
    set code (both 30th Celebration groups use 30C), and a trainer kit half links to the two-deck group naming it.
    """
    names = {entry["providerSetID"]: entry["displayName"] for entry in document["entries"]}
    codes = {set_id: (document["checklistInputs"][set_id]["providerSet"].get("abbreviation") or {}).get("official")
             for set_id in set_ids}
    automatic = group_links(groups, [{"providerID": set_id, "set": {"name": names[set_id], "code": codes[set_id]}}
                                     for set_id in set_ids])
    result = {}
    for set_id in set_ids:
        found, half, others = sorted(automatic.get(set_id, ())), None, []
        exact = [group["groupId"] for group in groups if group["groupId"] in found
                 and name_key(group["name"].split(": ", 1)[-1]) == name_key(names[set_id])]
        if len(found) > 1 and len(exact) == 1:
            found = exact
        if kit := KIT.fullmatch(names[set_id]):
            era = {"HS": "HGSS"}.get(kit[1].upper(), kit[1].upper())
            matches = [(group["groupId"], [member for member in match.groups()[2:] if name_key(member) != name_key(kit[3])])
                       for group in groups if (match := KIT_GROUP.fullmatch(group["name"])) and match[1].upper() == era
                       and (match[2] or "1") == (kit[2] or "1") and name_key(kit[3]) in map(name_key, match.groups()[2:])]
            found, half = sorted({*found, *(group_id for group_id, _ in matches)}), kit[3]
            others = [member for _, members in matches for member in members]
        result[set_id] = (found, half, others)
    return result


def read_title(card, product, half=None, others=()):
    """Labels left on a product title once it is read as this card, or None when it names something else.

    An empty list means the title only describes the card. A label naming the other deck half refuses the card.
    """
    if local_number(card["number"]) != local_number(product["number"]):
        return None
    name, labels = product["name"].strip(), []
    while True:
        if match := re.fullmatch(r"(.*\S)\s*[(\[]([^()\[\]]*)[)\]]", name):
            name = match[1]
            labels.append(match[2])
            continue
        title, separator, suffix = name.rpartition(" -")
        if separator and local_number(suffix) == local_number(product["number"]):
            name = title.rstrip()
            continue
        break
    expected, actual = name_key(card["name"]), name_key(name)
    names = {expected, *(expected + suffix for suffix in NAME_SUFFIXES)}
    if "δ" in card["name"]:
        names.add("delta " + expected)
    if actual not in names:
        return None
    left = []
    for label in labels:
        if re.fullmatch(r"#\d+", label) and local_number(label[1:]) != local_number(product["number"]):
            return None  # The title and the number field name two different cards.
        number = re.match(r"#?\s*([A-Za-z]*\d+)(?:/\d+)?\b[\s-]*", label)
        if number and local_number(number[1]) == local_number(product["number"]):
            label = label[number.end():]
        words = name_key(label)
        if half:
            words = re.sub(r" ?(half )?deck$", "", words)
            if words in map(name_key, others):
                return None
            if words == name_key(half):
                words = ""
        if words in LANE_LABELS and product["subtypes"] in ([], [LANE_LABELS[words]]):
            words = ""
        if words and words not in CARD_LABELS and words not in TRAINER_CHARACTER_LABELS.get(expected, ()):
            left.append(label.strip())
    return left


def label_finish(product, labels):
    """The stamped or patterned finish STAMP_LABELS reads from one labelled, single-lane product, or None."""
    readings = [STAMP_LABELS.get(name_key(label)) for label in labels]
    lanes = [LANES.get(name_key(lane)) for lane in product["subtypes"]]
    foils = {foil for reading in readings if reading for foil in [reading[1]] if foil}
    if not readings or None in readings or len(lanes) != 1 or lanes[0] is None or len(foils) > 1:
        return None
    stamps = sorted(set().union(*(reading[0] for reading in readings)))
    base = next(iter(foils), lanes[0])
    return f"pokemonStamp|{base}|{','.join(stamps)}|" if stamps else base


def assess(set_id, cards, products, *, minimums, historical, signed, official_count=None, half=None, others=(),
           sibling_cards=None, bound_elsewhere=frozenset()):
    """Ledger rows for one set, plus how many cards already agree with no rule at all.

    Left out, because another ledger or certificate covers them: products of the other signed deck in a shared kit
    group, and products a reviewed stamp binding already gives to another set's card.
    """
    sibling_cards = sibling_cards or {}
    evidence = {"historical": historical, "signed": signed, "official_count": official_count}
    plain = compare(cards, minimums, products, **evidence)
    matched = {product["productId"]: card_id for card_id in cards for product in plain[card_id]["products"]}
    readings, foreign, readable = defaultdict(list), [], defaultdict(list)
    for number, items in products.items():
        for product in items:
            if not number or product["productId"] in bound_elsewhere:
                continue
            if card_id := matched.get(product["productId"]):
                readings[card_id].append((product, []))
                readable[number].append(product)
                continue
            found = [(card_id, labels) for card_id, card in cards.items()
                     if (labels := read_title(card, product, half, others)) is not None]
            if not found and any(read_title(card, product, other, [half]) is not None
                                 for other, rows in sibling_cards.items() for card in rows.values()):
                continue
            if not found and any(product["name"].endswith(f"({other})") for other in sibling_cards):
                continue
            if len(found) != 1:
                foreign.append(product)
                readable[number].append(product)
                continue
            card_id, labels = found[0]
            readings[card_id].append((product, labels))
            readable[number].append(product if labels else {**product, "name": cards[card_id]["name"]})
    read = compare(cards, minimums, readable, **evidence)
    agreed = {card_id for card_id in cards if plain[card_id]["status"] == "agree"}
    renumbered = not any(readings.values()) and not any(read[card_id]["products"] for card_id in cards)
    by_name, same_name = defaultdict(list), Counter(name_key(card["name"]) for card in cards.values())
    if renumbered:
        for product in foreign:
            title = name_key(re.sub(r"\s*[(\[].*", "", product["name"]))
            by_name[next((title.removesuffix(end) for end in NAME_SUFFIXES if title.endswith(end)), title)].append(product)

    rows, folded = [], set()

    def add(identity, reason, detail, used, **extra):
        folded.update(product["productId"] for product in used)
        rows.append(catalog_exceptions.row("pokemon", set_id, identity, reason, detail, {
            **extra, "products": [{key: product[key] for key in ("productId", "name", "number", "subtypes")}
                                  for product in used]}))

    for card_id, card in sorted(cards.items()):
        if card_id in agreed:
            continue
        row = read[card_id]
        required, market = set(row["required"]), set(row["market"])
        missing = required - market
        own = [product for product, labels in readings[card_id] if not labels]
        labelled = [(product, labels) for product, labels in readings[card_id] if labels]
        finishes = {finish for product, labels in labelled if (finish := label_finish(product, labels))}
        extra = {"required": sorted(required), "market": sorted(market)}
        every = own + [product for product, _ in labelled]
        names = by_name.get(name_key(card["name"]), [])
        review = row["normalNeedsReview"] or row.get("signedNormalNeedsReview")
        if review:
            reason, detail = card_reason(card_id, row)
            used = own
        elif row["status"] == "agree":
            reason, detail, used = "titleLabel", "Agrees once labels that describe the card are read", own
        elif len(names) == 1 and same_name[name_key(card["name"])] == 1:
            reason, used = "printedNumberDiffers", names
            detail = f"The market files this card under its printed number {names[0]['number']}"
        elif own and not market and any(product["subtypes"] for product in own):
            reason, used = "printedNumberDiffers", own
            detail = f"The market prints {own[0]['number']}, not this set's own total"
        elif labelled and missing - STANDARD and required == market | finishes and all(
                label_finish(product, labels) for product, labels in labelled):
            reason, detail, used = "stampLabel", "Agrees once stamp and foil labels are read", every
        elif labelled and missing - STANDARD:
            reason, used = "stampBindingNeeded", every
            detail = f"Required {sorted(required)}; labelled products need an exact binding"
        elif not own and labelled:
            reason, used = "labelledPrintingOnly", every
            detail = f"Required {sorted(required)}; the market sells only labelled printings"
        elif own and not market and not any(product["subtypes"] for product in own):
            reason, detail, used = "noPriceLane", "The product is listed with no price lane", own
        elif required == {"normal"} and market and "normal" not in market:
            reason, used = "normalPlaceholder", own
            detail = f"The checklist states only Normal; market lanes {sorted(market)}"
        else:
            reason, detail = card_reason(card_id, row)
            used = own
        add(card_id, reason, detail, used, **extra)
    for card_id, items in sorted(readings.items()):
        for product, labels in items:
            if labels and product["productId"] not in folded:
                add(f"{set_id}/market:product:{product['productId']}", "unlistedPrinting",
                    f"{card_id} sold as {labels}; its checklist has no such printing", [product], cardID=card_id)
    for product in foreign:
        if product["productId"] not in folded:
            detail = f"{product['name']} #{product['number']} names no card of this set"
            if half and len(sibling_cards) < len(others):
                detail += "; the other deck in this group has no signed set"
            add(f"{set_id}/market:product:{product['productId']}", "unmatchedMarketProduct", detail, [product])
    return rows, len(agreed)


def build(root, source, *, market=None):
    """(ledger rows, per-set summary, source pin) for every uncovered signed set."""
    market = market or SnapshotMarket(source)
    raw = (root / SIGNED_SNAPSHOT).read_bytes()
    document = json.loads(raw)
    set_ids = uncovered_sets(root, document)
    checklists = {set_id: signed_checklist(document, set_id) for set_id in set_ids}
    links = signed_links(market.groups, document, set_ids)
    audited = minimum_table(ledger(), set())
    legacy = read_json(root / SNAPSHOT / "legacy-finish-evidence.json")["cards"]
    bindings = read_json(root / STAMP_BINDINGS)["bindings"]
    halves = {(links[set_id][0][0], links[set_id][1]): checklists[set_id][0] for set_id in set_ids
              if links[set_id][1] and len(links[set_id][0]) == 1}
    rows, sets = [], {}
    for set_id in set_ids:
        cards, name, official_count = checklists[set_id]
        groups, half, others = links[set_id]

        def applicable(table):
            return {card_id: row for card_id, row in table.items() if card_id in cards
                    and row["setID"] == set_id and card_id == f"{set_id}-{row['number']}"}

        if len(groups) != 1:
            reason = "ambiguousMarketGroup" if groups else "noMarketGroup"
            found, agreed = [catalog_exceptions.row("pokemon", set_id, card_id, reason, f"Linked groups: {groups}")
                             for card_id in sorted(cards)], 0
        else:
            found, agreed = assess(
                set_id, cards, market.products(groups[0], unnumbered=True), minimums=applicable(audited),
                historical=applicable(legacy), signed=signed_finish_evidence(root, set_id, cards),
                official_count=official_count, half=half, others=others,
                sibling_cards={other: halves[groups[0], other] for other in others if (groups[0], other) in halves},
                bound_elsewhere={entry["productId"] for entry in bindings if entry["cardID"] not in cards})
        rows.extend(found)
        sets[set_id] = {"name": name, "groups": groups, "cards": len(cards), "agree": agreed,
                        "openCards": sum(row["identity"] in cards for row in found),
                        "reasons": dict(sorted(Counter(row["reason"] for row in found).items()))}
    envelope = read_json(root / HOSTED_MANIFEST)
    payload = json.loads(base64.urlsafe_b64decode(envelope["payload"] + "=" * (-len(envelope["payload"]) % 4)))
    pin = {"tcgcsvBuild": market.build, "tcgcsvCapture": market.directory.name, "signedRevision": payload["revision"],
           "signedSnapshotSHA256": digest(raw), "mode": "signed-uncovered", "sets": sets}
    return rows, sets, pin


def closing(sets, reasons):
    """Sets, and their cards, left with no rows once every row of these reasons is resolved."""
    done = [set_id for set_id, row in sets.items() if set(row["reasons"]) <= set(reasons)]
    return done, sum(sets[set_id]["cards"] for set_id in done)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--source", required=True, type=Path, help="Completed capture_pokemon_tcgcsv.py snapshot")
    parser.add_argument("--ledger", required=True, type=Path, help="Reason-coded ledger to write")
    args = parser.parse_args(argv)
    try:
        rows, sets, pin = build(ROOT, args.source)
        document = catalog_exceptions.write_ledger(args.ledger, rows, source=pin)
    except (KeyError, OSError, TypeError, ValueError) as error:
        parser.exit(1, f"{error}\n")
    for set_id, row in sets.items():
        print(f"{set_id:12} {row['cards']:4} cards {row['agree']:4} agree  {row['reasons']}")
    print(f"{len(sets)} sets, {sum(row['cards'] for row in sets.values())} cards, {len(rows)} open rows")
    for reason, count in document["summary"]["byReason"].get("pokemon", {}).items():
        print(f"  {count:6d}  {reason}")
    for reasons in ((), ("titleLabel",), ("titleLabel", "stampLabel")):
        done, cards = closing(sets, reasons)
        print(f"Sets with no other open rows after {list(reasons) or 'nothing'}: {len(done)} ({cards} cards)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
