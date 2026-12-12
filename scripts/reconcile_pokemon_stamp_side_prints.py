#!/usr/bin/env python3
"""Replay Batch 2 provider mappings against a retained capture and open-row CSV.

The CSV supplies the targeted checklist finishes and historical deck candidates.
The checklist supplies their stable identity. Output is review evidence for
individual slots, independent of finish certification and price publication.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import csv
from dataclasses import dataclass
import json
from pathlib import Path
import re
import unicodedata

import catalog_exceptions
from audit_pokemon_tcgcsv import STANDARD_LANES, number_parts, read_source
from certify_pokemon_finish_coverage import GROUP_LINKS, group_links
from market_price_feeds import digest


ROOT = Path(__file__).resolve().parents[1]
RULES = ROOT / "publisher/pokemon-stamp-side-print-rules.json"
TITLE_NUMBER = re.compile(r"\s+(?:-\s+[a-z]*\d+[a-z]*(?:\s*/\s*[a-z]*\d+[a-z]*)?"
                          r"|[a-z]*\d+[a-z]*\s*/\s*[a-z]*\d+[a-z]*)$", re.I)
TITLE_TAG = re.compile(r"\s*(\([^()]+\)|\[[^\[\]]+\])$")
WORLD_TITLE = re.compile(r"(.+)\s+-\s+(\d{4})\s+\(\s*([^()]+?)\s*\)")
SIDE_GROUPS = (1840, 2289, 2374, 1539)
PHYSICAL_LANES = {**STANDARD_LANES, "cosmos": "Holofoil", "galaxy": "Holofoil"}


def card_name(name):
    folded = unicodedata.normalize("NFKD", name.casefold())
    return " ".join("".join(c for c in folded if not unicodedata.combining(c) and c not in "'’").split())


def title_parts(title):
    tags = []
    while match := TITLE_TAG.search(title):
        tag = match[1]
        tags.append(tag[0] + card_name(tag[1:-1]) + tag[-1])
        title = title[:match.start()]
    title = TITLE_NUMBER.sub("", title)
    # A character or forme label can occur between the name and number.
    with_labels = card_name(re.sub(r"[()\[\]]", " ", title))
    while match := TITLE_TAG.search(title):
        title = title[:match.start()]
    return {card_name(title), with_labels}, frozenset(tags)


def names(title):
    return {card_name(title)} | title_parts(title)[0]


@dataclass(frozen=True)
class Slot:
    set_id: str
    card_id: str
    number: str
    name: str
    variant: str
    titles: tuple[str, ...] = ()
    split_from: str | None = None
    checklist_holo: bool = False
    release_year: int | None = None

    @property
    def identity(self):
        return f"{self.card_id}/{self.variant}"

    @property
    def treatment(self):
        if self.variant.startswith("pokemonStamp|"):
            _, finish, stamp, _ = self.variant.split("|")
            return finish, stamp
        return self.variant, self.variant


@dataclass(frozen=True)
class Rule:
    id: str
    groups: tuple[int, ...]
    lane: str | None = None
    tags: tuple[str, ...] = ()
    product_id: int | None = None
    staff: bool = False
    player: str | None = None
    years: tuple[int, ...] = ()


def rule_for(slot, policy, deck_scope):
    finish, stamp = slot.treatment
    card, era = slot.card_id, re.match(r"[a-z]+", slot.set_id)
    era = era[0] if era else ""
    if single := policy["singles"].get(f"{card}/{stamp}"):
        group, product, lane, *tags = single
        return Rule("single", (group,), lane, tuple(tags), product)
    if stamp == "thank-you" and slot.split_from:
        return Rule("single", (policy["splitThankYou"][card],), "Reverse Holofoil", ("[Thank You]",)
                    if card == "swsh3-172" else ("(Thank You Promo)",))
    if stamp in policy["worldDecks"] and era in {"ex", "ecard", "dp", "pl", "hgss"}:
        player = policy["playerAliases"].get(stamp, stamp)
        years = [year for year in policy["worldDecks"][stamp]
                 if slot.release_year is None or year >= slot.release_year]
        if stamp == "takashi-yoneda" and era == "ecard":
            years = []
        return Rule("R1", (2282,), "Normal", player=player, years=tuple(years))
    if stamp == "countdown-calendar" and slot.set_id in {"dp1", "dp2", "dp3", "dp4", "dp5"}:
        return Rule("R2", (2155,), "Normal")
    if stamp == "platinum" and slot.set_id in {"dp4", "dp5", "dp6", "dp7"}:
        return Rule("R3", (2175,), "Reverse Holofoil", ("[Platinum]",))
    if stamp == "league" and (era in {"pl", "hgss"} or slot.set_id in {"dp3", "dp4", "dp5", "dp6", "dp7"}):
        return Rule("R4", (1539,), "Reverse Holofoil", ("(League Promo)",))
    if (era in {"dp", "pl", "hgss", "col"} and stamp in {"pre-release", "pre-release,staff"}
            or stamp in policy["prereleaseStampOverrides"].get(card, ())):
        return Rule("R5", (1423,), tags=("(Prerelease)",), staff="staff" in stamp.split(","))
    if stamp == "player-rewards-program" and era in {"swsh", "sv", "me"} and slot.set_id != "sve":
        lane = "Holofoil" if slot.split_from else PHYSICAL_LANES.get(finish)
        return Rule("R6", (22880,), lane)
    if stamp == "normal" and slot.identity in deck_scope:
        return Rule("R7", (1840,), "Normal")
    if stamp in {"cracked-ice", "cosmos"} and card not in {"sv02-053", "sv04-037"}:
        return Rule("R8", SIDE_GROUPS)
    if (stamp == "snowflake" and era in {"swsh", "sv"}
            or card in {"sv02-053", "sv04-037"} and stamp == "cosmos"):
        return Rule("R9", (2374,), "Holofoil", ("(Holiday Calendar)",))
    if stamp == "gamestop":
        return Rule("R10", (2374,), "Holofoil", ("(Gamestop Exclusive)",))
    if stamp == "eb-games":
        return Rule("R10", (2374,), "Holofoil", ("(EB Games Exclusive)",))
    championships = {"ex": (1539, "Holofoil"), "dp": (1423, "Normal"), "swsh": (1539, "Reverse Holofoil")}
    competition = set(stamp.split(",")) - {"staff"}
    if era in championships and competition <= policy["championshipTags"].keys() and len(competition) == 1:
        group, lane = championships[era]
        tag = policy["championshipTags"][next(iter(competition))]
        if card == "swsh8-237" and tag == "(National Championships)":
            tag = "(North America Championships)"
        return Rule("R11", (group,), lane, (tag,), staff="staff" in stamp.split(","))
    return None


def product_index(products):
    index = defaultdict(list)
    for product in products.values():
        if product["numberSource"] == "marketField" and product["singleCardCandidate"]:
            title_names, tags = title_parts(product["name"])
            number = number_parts(product["number"])[0]
            if number:
                for name in title_names:
                    index[product["groupID"], number, name].append((product, tags))
    return index


def eligible_products(slot, rule, index):
    seen = set()
    for group in rule.groups:
        for name in sorted(names(slot.name)):
            for product, tags in index.get((group, number_parts(slot.number)[0], name), ()):
                if product["productID"] in seen:
                    continue
                seen.add(product["productID"])
                if rule.product_id is not None and product["productID"] != rule.product_id:
                    continue
                if rule.player:
                    match = WORLD_TITLE.fullmatch(product["name"])
                    if (not match or int(match[2]) not in rule.years
                            or card_name(match[3]).replace(" ", "-") != rule.player):
                        continue
                required = set(tag.casefold() for tag in rule.tags)
                if rule.id == "R10" and "(eb games exclusive apac)" in tags:
                    tags = tags | {"(eb games exclusive)"}
                if not required <= tags:
                    continue
                if rule.id in {"R5", "R11"} and ("[staff]" in tags) != rule.staff:
                    continue
                if rule.id == "R2" and tags:
                    continue
                yield product, tags


def lane_for(slot, rule, product, tags):
    if rule.id == "R8":
        if slot.variant == "cracked-ice":
            return "Holofoil" if "(cracked ice holo)" in tags else None
        if "(reverse cosmos holo)" in tags:
            return "Reverse Holofoil"
        return "Holofoil" if "(cosmos holo)" in tags else None
    if rule.lane:
        return rule.lane
    if rule.id == "R5":
        # Prerelease has no fixed lane. A multi-lane product needs a
        # compatible checklist finish to select one of its captured lanes.
        lanes = set(product["lanes"]) & set(STANDARD_LANES.values())
        if len(lanes) == 1:
            return next(iter(lanes))
    return PHYSICAL_LANES.get(slot.treatment[0])


def binding(rule, product, lane, capture_id):
    return {"ruleID": rule.id, "groupId": product["groupID"], "productId": product["productID"],
            "matchedTitle": product["name"], "lane": lane, "captureID": capture_id}


def assess(slot, rule, index, capture_id):
    matches, missing_lane = [], []
    for product, tags in eligible_products(slot, rule, index):
        lane = lane_for(slot, rule, product, tags)
        if lane in product["lanes"]:
            matches.append((binding(rule, product, lane, capture_id), tags))
        elif lane or rule.id == "R5":
            missing_lane.append(binding(rule, product, None, capture_id))
    candidates = sorted((match for match, _ in matches), key=lambda match: match["productId"])
    if len(matches) > 1:
        return {"reason": "ruleAmbiguous", "candidates": candidates}
    if not matches:
        result = {"reason": "ruleNoProduct"}
        if rule.id == "R5" and len(missing_lane) == 1:
            result["existence"] = missing_lane[0]
        elif missing_lane:
            result["productsWithoutExpectedLane"] = sorted(missing_lane, key=lambda match: match["productId"])
        return result
    match, tags = matches[0]
    if rule.id == "R8" and tags - {"(cracked ice holo)", "(cosmos holo)", "(reverse cosmos holo)"}:
        return {"reason": "ruleNoProduct", "candidates": candidates}
    return {"binding": match}


def checklist_slots(root):
    manifest = json.loads((root / "manifest.json").read_bytes())
    cards = defaultdict(dict)
    for entry in manifest["entries"]:
        for row in json.loads((root / entry["resource"]).read_bytes()):
            variant = (row.get("masterSetVariant") or {}).get("id")
            if not variant:
                continue
            key = (entry["providerID"], number_parts(row["collectorNumber"])[0], card_name(row["name"]))
            cards[key].setdefault(row["providerID"], set()).add(variant)
    return manifest, cards


def open_slots(open_csv, manifest, cards, policy):
    release_years = {}
    for entry in manifest["entries"]:
        release_date = entry["set"].get("releaseDate")
        if release_date:
            release_years[entry["providerID"]] = int(release_date[:4])
    slots = {}
    for row in csv.DictReader(open_csv):
        set_id, number, name = row["Set ID"], row["Card Number"], row["Card Name"]
        if not number_parts(number)[0]:
            continue
        ids = cards.get((set_id, number_parts(number)[0], card_name(name)), {})
        titles = tuple(row["Candidate TCGplayer Product Titles"].split("; "))
        for variant in row["Open Finish"].split("; "):
            exact = [card_id for card_id, variants in ids.items() if variant in variants]
            if len(exact) != 1:
                continue
            card_id = exact[0]
            slot = Slot(set_id, card_id, number, name, variant, titles, checklist_holo="holo" in ids[card_id],
                        release_year=release_years.get(set_id))
            if card_id in policy["splitThankYou"] and slot.treatment[1] == "player-rewards-program,thank-you":
                for stamp in ("player-rewards-program", "thank-you"):
                    new_id = f"pokemonStamp|{slot.treatment[0]}|{stamp}|"
                    split = Slot(set_id, card_id, number, name, new_id, titles, variant)
                    slots[split.identity] = split
            else:
                slots[slot.identity] = slot
    return slots


def deck_candidates(slots, index, previous, set_groups):
    # Pin eligibility to the historical ledger; retain it on replay even
    # if a deck title has subsequently changed or disappeared.
    scope = {key for key, result in previous.items() if result["ruleID"] == "R7"}
    rule = Rule("R7", (1840,), "Normal")
    for slot in slots.values():
        if slot.variant != "normal":
            continue
        if not any(product["name"] in slot.titles for product, _ in eligible_products(slot, rule, index)):
            continue
        groups = tuple(sorted(set_groups.get(slot.set_id, ())))
        if slot.checklist_holo or len(groups) == 1 and any(
            product["name"] in slot.titles and "Holofoil" in product["lanes"]
            for product, _ in eligible_products(slot, Rule("R7", groups), index)
        ):
            scope.add(slot.identity)
    return scope


def compare_binding(match):
    return {key: value for key, value in match.items() if key != "captureID"}


def reconcile(slots, index, policy, capture_id, previous, set_groups):
    scope = deck_candidates(slots, index, previous, set_groups)
    results = {}
    bindings = defaultdict(list)
    for identity, slot in sorted(slots.items()):
        if rule := rule_for(slot, policy, scope):
            outcome = assess(slot, rule, index, capture_id)
            if match := outcome.get("binding"):
                bindings[match["productId"], match["lane"]].append(identity)
            metadata = {"setID": slot.set_id, "cardID": slot.card_id, "name": slot.name,
                        "number": slot.number, "physicalFinish": slot.treatment[0],
                        "variantID": slot.variant, "ruleID": rule.id}
            if slot.split_from:
                metadata["splitFrom"] = slot.split_from
            results[identity] = {**metadata, **outcome}
    # The same provider product/lane cannot identify two different slots.
    for identities in bindings.values():
        if len(identities) > 1:
            for identity in identities:
                result = results[identity]
                result.update(reason="ruleAmbiguous", candidates=[result.pop("binding")],
                              competingSlots=[other for other in identities if other != identity])
    for identity, was in previous.items():
        old_binding = was.get("previousBinding", was.get("binding"))
        if old_binding is None:
            continue
        if identity not in results:
            raise ValueError(f"Previously closed slot {identity} is absent from the replay inputs")
        result = results[identity]
        current = result.get("binding")
        if current is None or compare_binding(current) != compare_binding(old_binding):
            result["previousBinding"] = old_binding
            if current:
                result.update(reason="ruleChanged", candidates=[result.pop("binding")])
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capture", type=Path, required=True, help="Completed capture ID directory")
    parser.add_argument("--open-csv", type=Path, required=True, help="Corrected open-row CSV export")
    parser.add_argument("--checklist", type=Path, default=ROOT / "TradingCardScanner/PokemonChecklistSnapshot")
    parser.add_argument("--previous", type=Path, help="Prior Batch 2 report to check for binding drift")
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument("--ledger", type=Path, required=True)
    args = parser.parse_args()
    policy_bytes = RULES.read_bytes()
    policy = json.loads(policy_bytes)
    with args.open_csv.open(encoding="utf-8", newline="") as source:
        manifest, cards = checklist_slots(args.checklist)
        slots = open_slots(source, manifest, cards, policy)
    build, groups, products, incomplete = read_source(args.capture)
    capture_id = digest(build.encode())[:20]
    if args.capture.name != capture_id:
        raise ValueError(f"Expected capture directory named {capture_id}")
    required_groups = {2155, 2175, 2282, 22880, 1423, *SIDE_GROUPS,
                       *(entry[0] for entry in policy["singles"].values())}
    unavailable = (required_groups - {group["groupId"] for group in groups}) | (required_groups & set(incomplete))
    if unavailable:
        raise ValueError(f"Required TCGCSV groups are missing or incomplete: {sorted(unavailable)}")
    group_links_bytes = (ROOT / GROUP_LINKS).read_bytes()
    links = group_links(groups, manifest["entries"], json.loads(group_links_bytes))
    source = {"tcgcsvCapture": capture_id, "tcgcsvBuild": build,
              "checklistFingerprint": manifest["directoryFingerprint"],
              "openCsvSHA256": digest(args.open_csv.read_bytes()), "rulesSHA256": digest(policy_bytes),
              "groupLinksSHA256": digest(group_links_bytes)}
    previous = {}
    if args.previous:
        prior = json.loads(args.previous.read_bytes())
        for key in ("checklistFingerprint", "openCsvSHA256", "rulesSHA256", "groupLinksSHA256"):
            if prior["source"][key] != source[key]:
                raise ValueError(f"Previous report has different replay inputs: {key}")
        previous = prior["slots"]
    results = reconcile(slots, product_index(products), policy, capture_id, previous, links)
    summary = defaultdict(Counter)
    rows = []
    for identity, result in results.items():
        reason = result.get("reason")
        counts = summary[result["ruleID"]]
        counts[reason or "closed"] += 1
        if "existence" in result:
            counts["existenceOnly"] += 1
        if reason:
            rows.append(catalog_exceptions.row("pokemon", result["setID"], identity, reason, evidence=result))
    report = {"version": 1, "source": source, "summary": summary, "slots": results}
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, indent=2, sort_keys=True, ensure_ascii=False) + "\n", encoding="utf-8")
    catalog_exceptions.write_ledger(args.ledger, rows, source=source)
    print(json.dumps(summary, sort_keys=True))


if __name__ == "__main__":
    main()
