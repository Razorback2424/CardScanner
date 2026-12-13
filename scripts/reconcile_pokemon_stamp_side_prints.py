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
from dataclasses import dataclass, replace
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
SET_LOGO_TAG = re.compile(r"\((.+) stamp(?:ed)?\)")
TITLE_TAG = re.compile(r"\s*(\([^()]+\)|\[[^\[\]]+\])$")
WORLD_TITLE = re.compile(r"(.+)\s+-\s+(\d{4})\s+\(\s*([^()]+?)\s*\)")
SIDE_GROUPS = (1840, 2289, 2374, 1539)
PRERELEASE_PROMO_GROUPS = (1421, 1453)  # Diamond and Pearl Promos, HGSS Promos
# Plain cosmos slots whose only cosmos print is the snowflake-stamped Holiday Calendar card (approved add-stamp corrections).
HOLIDAY_CALENDAR_COSMOS = frozenset({"sv02-053", "sv02-058", "sv04-037", "sv04-045", "sv06-062"})
PHYSICAL_LANES = {**STANDARD_LANES, "cosmos": "Holofoil", "galaxy": "Holofoil",
                  "cracked-ice": "Holofoil", "tinsel": "Holofoil", "league": "Reverse Holofoil"}
CONFIRMED_MAPPING_VERDICTS = {"CONFIRMED_MAP", "CONFIRMED_MAP_NEEDS_GROUP_24382_CAPTURE"}


def card_name(name):
    folded = unicodedata.normalize("NFKD", name.casefold())
    folded = re.sub(r"-(ex|gx)$", r" \1", folded)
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


LEVEL_SUFFIX = re.compile(r"\s+lv\.?\s*\d+$")


def without_level(names_found):
    """Diamond & Pearl titles can carry the card's level ("Giratina Lv. 70"); the checklist name does not."""
    return names_found | {LEVEL_SUFFIX.sub("", name) for name in names_found}


LV_X_SUFFIX = re.compile(r"\s+lv\.?\s*x$")
# Checklist symbols as TCGplayer spells them in titles ("Eevee (Delta Species)", "Mew Star", "Nidoran F").
SLOT_SPELLINGS = {"δ": " ", "☆": " Star ", "♀": " F ", "♂": " M "}


def slot_spelling(name):
    for symbol, spelled in SLOT_SPELLINGS.items():
        name = name.replace(symbol, spelled)
    return name


def names(title):
    found = {card_name(title)} | title_parts(title)[0]
    spelled = slot_spelling(title)
    if spelled != title:
        found |= {card_name(spelled)} | title_parts(spelled)[0]
    return without_level(found)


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
    printed_total: int | None = None
    set_name: str | None = None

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


def rule_for(slot, policy, deck_scope, set_groups):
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
        # TCGplayer files many DP and HGSS prerelease cards in its era promo groups.
        return Rule("R5", (1423, 2374, *PRERELEASE_PROMO_GROUPS), tags=("(Prerelease)",), staff="staff" in stamp.split(","))
    if stamp == "player-rewards-program" and era in {"swsh", "sv", "me"} and slot.set_id != "sve":
        lane = "Holofoil" if slot.split_from else PHYSICAL_LANES.get(finish)
        return Rule("R6", (22880,), lane)
    if stamp == "set-logo" and era in {"swsh", "sv", "me"} and slot.set_name:
        # A modern set-logo stamp: TCGplayer titles it "(<the card's own set> Stamped)" in Miscellaneous Promos.
        return Rule("SL1", (2374,), None, (slot.set_name,))
    if stamp == "normal" and slot.identity in deck_scope:
        return Rule("R7", (1840,), "Normal")
    if stamp in {"cracked-ice", "cosmos"} and card not in HOLIDAY_CALENDAR_COSMOS:
        linked = tuple(sorted(set_groups.get(slot.set_id, ())))
        groups = tuple(dict.fromkeys((*SIDE_GROUPS, *linked))) if len(linked) == 1 else SIDE_GROUPS
        return Rule("R8", groups)
    if (stamp == "snowflake" and era in {"swsh", "sv"}
            or card in HOLIDAY_CALENDAR_COSMOS and stamp == "cosmos"):
        return Rule("R9", (2374,), "Holofoil", ("(Holiday Calendar)",))
    if stamp in policy["retailerTags"]:
        return Rule("R10", (2374,), PHYSICAL_LANES.get(finish), tuple(sorted(retailer_forms(policy["retailerTags"][stamp]))))
    championships = {"ex": (1539,), "dp": (1423, 1539), "swsh": (1539,)}
    competition = set(stamp.split(",")) - {"staff"}
    if era in championships and competition <= policy["championshipTags"].keys() and len(competition) == 1:
        lane = PHYSICAL_LANES.get(finish)
        tag = policy["championshipTags"][next(iter(competition))]
        if card == "swsh8-237" and tag == "(National Championships)":
            tag = "(North America Championships)"
        return Rule("R11", championships[era], lane, (tag,), staff="staff" in stamp.split(","))
    return None


def product_index(products):
    index = defaultdict(list)
    for product in products.values():
        if product["numberSource"] == "marketField" and product["singleCardCandidate"]:
            title_names, tags = title_parts(product["name"])
            title_names = without_level(title_names)
            title_names |= {LV_X_SUFFIX.sub("", name) for name in title_names}
            number = number_parts(product["number"])[0]
            if number:
                for name in title_names:
                    index[product["groupID"], number, name].append((product, tags))
    return index


def store_tag(tag):
    """A retailer tag with case and spacing collapsed: (Game Stop Promo) and (GameStop promo) compare equal."""
    return re.sub(r"[\s()\[\]]", "", tag.casefold())


def retailer_forms(spec):
    return {store_tag(f"{store} {suffix}") for store in spec["stores"] for suffix in spec["suffixes"]}


def championship_tag(tag):
    return re.sub(r" championships?(?: promo)?\)$", " championship)", tag)


def eligible_products(slot, rule, index):
    seen = set()
    slot_names = names(slot.name)
    if slot.set_id == "sve" and rule.id in {"R8", "batch3"} and slot.name.endswith(" Energy"):
        slot_names.add(card_name(f"Basic {slot.name}"))
    for group in rule.groups:
        for name in sorted(slot_names):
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
                if rule.id == "SL1":
                    tag_matches = any(SET_LOGO_TAG.fullmatch(tag) and card_name(SET_LOGO_TAG.fullmatch(tag)[1])
                                      == card_name(rule.tags[0]) for tag in tags)
                elif rule.id == "R10":
                    tag_matches = bool(required & {store_tag(tag) for tag in tags})
                elif rule.id == "R11":
                    tag_matches = {championship_tag(tag) for tag in required} <= {championship_tag(tag) for tag in tags}
                else:
                    tag_matches = required <= tags
                if not tag_matches:
                    continue
                if rule.id in {"R4", "R5", "R11"} and ("[staff]" in tags) != rule.staff:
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
            matches.append((binding(rule, product, lane, capture_id), tags, number_parts(product["number"])[1]))
        elif lane or rule.id == "R5":
            missing_lane.append({**binding(rule, product, None, capture_id),
                                 "capturedLanes": sorted(product["lanes"])})
    if rule.id == "R7" and len(matches) > 1 and slot.printed_total:
        same_total = [match for match in matches if match[2] == str(slot.printed_total)]
        if same_total:
            matches = same_total
    candidates = sorted((match for match, _, _ in matches), key=lambda match: match["productId"])
    if len(matches) > 1:
        return {"reason": "ruleAmbiguous", "candidates": candidates}
    if not matches:
        result = {"reason": "ruleNoProduct"}
        if rule.id == "R5" and len(missing_lane) == 1:
            result["existence"] = missing_lane[0]
        elif missing_lane:
            result["productsWithoutExpectedLane"] = sorted(missing_lane, key=lambda match: match["productId"])
        return result
    match, tags, _ = matches[0]
    if rule.id == "R8" and tags - {"(cracked ice holo)", "(cosmos holo)", "(reverse cosmos holo)"}:
        return {"reason": "ruleNoProduct", "candidates": candidates}
    return {"binding": match}


def validate_policy(policy):
    lanes = set(STANDARD_LANES.values())
    for override in policy.get("laneOverrides", ()):
        if not valid_override(override) or override["lane"] not in lanes:
            raise ValueError(f"A lane override needs {{lane, reason, source}}: {override}")
    for key, single in policy["singles"].items():
        group, product, lane, *tags = single
        if (type(group) is not int or type(product) is not int or lane not in lanes
                or not all(isinstance(tag, str) and tag[0] in "([" for tag in tags)):
            raise ValueError(f"Invalid single {key}")
    for spec in policy["retailerTags"].values():
        if not spec.get("stores") or "suffixes" not in spec:
            raise ValueError("Retailer tags need stores and suffixes")
    for key, deck in policy.get("deckSources", {}).items():
        if (type(deck.get("productId")) is not int
                or not all(isinstance(deck.get(field), str) and deck[field].strip() for field in ("deck", "source"))):
            raise ValueError(f"A deck source needs productId, deck and source: {key}")
    for approval in policy.get("singleApprovals", ()):
        missing = set(approval["keys"]) - policy["singles"].keys()
        if missing or not all(approval.get(field) for field in ("approvedBy", "approvals", "source")):
            raise ValueError(f"Invalid single approval: {sorted(missing)}")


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
    set_names = {}
    totals = defaultdict(set)
    for entry in manifest["entries"]:
        set_names[entry["providerID"]] = entry["set"].get("name")
        totals[entry["providerID"]].add(entry.get("officialCount"))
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
                        release_year=release_years.get(set_id),
                        printed_total=next(iter(totals[set_id])) if len(totals[set_id]) == 1 else None,
                        set_name=set_names.get(set_id))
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
    return {key: value for key, value in match.items() if key not in {"captureID", "laneOverride"}}


def read_batch3(data):
    try:
        document = json.loads(data)
    except json.JSONDecodeError:
        document = [json.loads(line) for line in data.splitlines() if line.strip()]
    if isinstance(document, dict):
        document = document["entries"] if "entries" in document else [document]
    return document


def batch3_mappings(document, slots):
    """Resolve confirmed mapping records against exact open checklist slots."""
    identities = defaultdict(list)
    for slot in slots.values():
        identities[slot.set_id, number_parts(slot.number)[0], card_name(slot.name), slot.variant].append(slot)
    mappings = {}
    for row in document:
        if row["verdict"] not in CONFIRMED_MAPPING_VERDICTS:
            continue
        key = row["setId"], number_parts(row["number"])[0], card_name(row["name"]), row["openSlot"]
        matches = identities[key]
        if len(matches) != 1 or matches[0].treatment[0] != row["physicalFinish"]:
            raise ValueError(f"Batch 3 record does not identify a unique open checklist slot: {key}")
        identity = matches[0].identity
        if identity in mappings:
            raise ValueError(f"Duplicate Batch 3 mapping: {identity}")
        mappings[identity] = row
    return mappings


OVERRIDE_FIELDS = ("lane", "reason", "source")


def valid_override(override):
    return isinstance(override, dict) and all(isinstance(override.get(key), str) and override[key].strip()
                                              for key in OVERRIDE_FIELDS)


def lane_override(finish, match, explicit, policy, group_lanes):
    """The schema field {lane, reason, source} that permits a provider lane other than the physical finish's."""
    if explicit and all(explicit[key] == match[key] for key in ("productId", "groupId")):
        override = explicit.get("laneOverride")
        if valid_override(override) and override["lane"] == explicit["providerLane"] == match["lane"]:
            return {key: override[key] for key in OVERRIDE_FIELDS}
    for override in policy.get("laneOverrides", ()):
        if (override["physicalFinish"] == finish
                and all(override[key] == match[key] for key in ("ruleID", "groupId", "lane"))
                and ("productIds" not in override or match["productId"] in override["productIds"])
                and (not override.get("requiresNormalOnlyGroup") or group_lanes.get(match["groupId"]) == {"Normal"})):
            return {key: override[key] for key in OVERRIDE_FIELDS}
    return None


def reconcile(slots, index, policy, capture_id, previous, set_groups, *, mappings=None, group_lanes=None,
              finish_corrections=None):
    scope = deck_candidates(slots, index, previous, set_groups)
    results = {}
    bindings = defaultdict(list)
    for identity, slot in sorted(slots.items()):
        correction = (finish_corrections or {}).get(identity)
        if correction:
            slot = replace(slot, variant=correction["correctedVariantID"])
        explicit = (mappings or {}).get(identity)
        rule = rule_for(slot, policy, scope, set_groups)
        if correction and rule is None and correction["groupId"] == 1938 and slot.variant == "holo":
            rule = Rule("yellowA", (correction["groupId"],), "Holofoil")
        elif correction and rule is None:
            # An approved correction names its product; the lane follows the corrected physical finish.
            rule = Rule("correction", (correction["groupId"],), PHYSICAL_LANES.get(slot.treatment[0]),
                        product_id=correction["productId"])
        if correction and rule is None:
            raise ValueError(f"Finish correction has no matching rule: {identity}")
        if explicit and (rule is None or rule.id != "R8"):
            rule = Rule("batch3", (explicit["groupId"],), explicit["providerLane"], product_id=explicit["productId"])
        if rule:
            outcome = assess(slot, rule, index, capture_id)
            if (rule.id == "R7" and (match := outcome.get("binding")) and not title_parts(match["matchedTitle"])[1]
                    and (policy.get("deckSources", {}).get(identity) or {}).get("productId") != match["productId"]):
                # A deck-exclusive title that names no deck needs a recorded deck source for this product.
                outcome = {"reason": "deckSourceRequired", "candidates": [match]}
            if match := outcome.get("binding"):
                if correction and (any(match[key] != correction[key] for key in ("groupId", "productId", "matchedTitle"))
                                   or match["lane"] not in correction["capturedLanes"]):
                    outcome = {"reason": "ruleChanged", "candidates": [match]}
                elif explicit and (any(match[key] != explicit[key] for key in ("groupId", "productId"))
                                 or match["lane"] != explicit["providerLane"]
                                 or "expectedTitle" in explicit and match["matchedTitle"] != explicit["expectedTitle"]):
                    outcome = {"reason": "ruleChanged", "candidates": [match]}
                elif match["lane"] != PHYSICAL_LANES.get(slot.treatment[0]):
                    override = lane_override(slot.treatment[0], match, explicit, policy, group_lanes or {})
                    if override:
                        match["laneOverride"] = override
                    else:
                        outcome = {"reason": "laneOverrideRequired", "candidates": [match]}
                if "binding" in outcome:
                    bindings[match["productId"], match["lane"]].append(identity)
            metadata = {"setID": slot.set_id, "cardID": slot.card_id, "name": slot.name,
                        "number": slot.number, "physicalFinish": slot.treatment[0],
                        "variantID": slot.variant, "ruleID": rule.id}
            if slot.split_from:
                metadata["splitFrom"] = slot.split_from
            if explicit:
                metadata["mappingEvidence"] = explicit.get("evidence", [])
            if correction:
                metadata["finishCorrection"] = correction
            if rule.id == "R7" and identity in policy.get("deckSources", {}) and "binding" in outcome:
                metadata["deckSource"] = policy["deckSources"][identity]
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


def approved_corrections(document, slots, checklist):
    fields = ("approvedBy", "approvedAt", "approvalText")
    if document["version"] != 1 or not all(document["approval"].get(field) for field in fields):
        raise ValueError("Finish corrections require a recorded approval")
    variants_by_card = defaultdict(set)
    for cards in checklist.values():
        for card_id, variants in cards.items():
            variants_by_card[card_id].update(variants)
    corrections = {}
    for row in document["entries"]:
        identity = f'{row["cardID"]}/{row["slot"]}'
        slot = slots.get(identity)
        if (identity in corrections or slot is None or row["fromFinish"] != slot.treatment[0]
                or card_name(row["name"]) != card_name(slot.name) or not row["sources"]
                or row["correctedVariantID"] == row["slot"]
                or "approval" in row and not all(row["approval"].get(field) for field in fields)):
            raise ValueError(f"Invalid or duplicate finish correction: {identity}")
        corrected_slot = replace(slot, variant=row["correctedVariantID"])
        if (corrected_slot.treatment[0] != row["toFinish"] or corrected_slot.identity in slots
                or corrected_slot.variant in variants_by_card[slot.card_id]):
            raise ValueError(f"Finish correction collides with an existing slot or changes the wrong finish: {identity}")
        corrections[identity] = row
    return corrections


def number_selection(value):
    numbers = set()
    for part in value.split("/"):
        first, separator, last = part.strip().partition("-")
        if separator and first.isdecimal() and last.isdecimal():
            numbers.update(str(number) for number in range(int(first), int(last) + 1))
        elif first := number_parts(part)[0]:
            numbers.add(first)
    return numbers


def review_batch3(document, slots, products, results):
    """Check retained observations without promoting pending or disputed rows."""
    reviews = []
    for row in document:
        if row["verdict"] in CONFIRMED_MAPPING_VERDICTS:
            continue
        numbers = number_selection(row["number"])
        slot_ids = sorted(slot.identity for slot in slots.values()
                          if slot.set_id == row["setId"] and slot.variant == row["openSlot"]
                          and number_parts(slot.number)[0] in numbers)
        ids = row["productId"]
        captured = []
        if type(ids) is int:
            candidates = [products[ids]] if ids in products else []
        elif isinstance(ids, str):
            ranges = [part.strip().split("..") for part in re.split(r"[/,]", ids)]
            bounds = [(int(part[0]), int(part[-1])) for part in ranges]
            candidates = [product for product in products.values()
                          if product["groupID"] == row["groupId"] and any(
                              low <= product["productID"] <= high for low, high in bounds)]
        else:
            candidates = []
        for product in sorted(candidates, key=lambda product: product["productID"]):
            # Some side releases reuse SVE numbers rather than the set's numbers.
            if product["groupID"] != row["groupId"] or (type(ids) is not int
                    and number_parts(product["number"])[0] not in numbers):
                continue
            captured.append({"productId": product["productID"], "matchedTitle": product["name"],
                             "number": product["number"], "lanes": sorted(product["lanes"])})
        captured_ids = {product["productId"] for product in captured}
        reviews.append({**row, "openChecklistSlots": slot_ids, "capturedProducts": captured,
                        "matchingBindings": [identity for identity in slot_ids
                                             if results.get(identity, {}).get("binding", {}).get("productId")
                                             in captured_ids]})
    return reviews


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capture", type=Path, required=True, help="Completed capture ID directory")
    parser.add_argument("--open-csv", type=Path, required=True, help="Corrected open-row CSV export")
    parser.add_argument("--checklist", type=Path, default=ROOT / "TradingCardScanner/PokemonChecklistSnapshot")
    parser.add_argument("--previous", type=Path, help="Prior Batch 2 report to check for binding drift")
    parser.add_argument("--batch3-mappings", type=Path, help="Reviewed Batch 3 mappings (JSON or JSON Lines)")
    parser.add_argument("--finish-corrections", type=Path, help="Approved physical finish and stamp corrections")
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument("--ledger", type=Path, required=True)
    args = parser.parse_args()
    policy_bytes = RULES.read_bytes()
    policy = json.loads(policy_bytes)
    validate_policy(policy)
    with args.open_csv.open(encoding="utf-8", newline="") as source:
        manifest, cards = checklist_slots(args.checklist)
        slots = open_slots(source, manifest, cards, policy)
    mappings_bytes = args.batch3_mappings.read_bytes() if args.batch3_mappings else None
    batch3 = read_batch3(mappings_bytes) if mappings_bytes is not None else []
    mappings = batch3_mappings(batch3, slots)
    correction_bytes = args.finish_corrections.read_bytes() if args.finish_corrections else None
    correction_document = json.loads(correction_bytes) if correction_bytes is not None else None
    corrections = approved_corrections(correction_document, slots, cards) if correction_document else {}
    build, groups, products, incomplete = read_source(args.capture)
    capture_id = digest(build.encode())[:20]
    if args.capture.name != capture_id:
        raise ValueError(f"Expected capture directory named {capture_id}")
    required_groups = {2155, 2175, 2282, 22880, 1423, *SIDE_GROUPS, *PRERELEASE_PROMO_GROUPS,
                       *(entry[0] for entry in policy["singles"].values()),
                       *(row["groupId"] for row in mappings.values()),
                       *(row["groupId"] for row in corrections.values())}
    if mappings_bytes is not None:
        required_groups.update((24382, 23529, 24461))
    unavailable = (required_groups - {group["groupId"] for group in groups}) | (required_groups & set(incomplete))
    if unavailable:
        raise ValueError(f"Required TCGCSV groups are missing or incomplete: {sorted(unavailable)}")
    group_links_bytes = (ROOT / GROUP_LINKS).read_bytes()
    links = group_links(groups, manifest["entries"], json.loads(group_links_bytes))
    source = {"tcgcsvCapture": capture_id, "tcgcsvBuild": build,
              "checklistFingerprint": manifest["directoryFingerprint"],
              "openCsvSHA256": digest(args.open_csv.read_bytes()), "rulesSHA256": digest(policy_bytes),
              "groupLinksSHA256": digest(group_links_bytes)}
    if mappings_bytes is not None:
        source["batch3MappingsSHA256"] = digest(mappings_bytes)
    if correction_bytes is not None:
        source["finishCorrectionsSHA256"] = digest(correction_bytes)
    previous = {}
    if args.previous:
        prior = json.loads(args.previous.read_bytes())
        for key in ("checklistFingerprint", "openCsvSHA256", "groupLinksSHA256"):
            if prior["source"][key] != source[key]:
                raise ValueError(f"Previous report has different replay inputs: {key}")
        previous = prior["slots"]
    group_lanes = defaultdict(set)
    for product in products.values():
        group_lanes[product["groupID"]].update(product["lanes"])
    results = reconcile(slots, product_index(products), policy, capture_id, previous, links,
                        mappings=mappings, group_lanes=group_lanes, finish_corrections=corrections)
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
    # Open-row slots with no rule are not evaluated and are not in `slots`.
    report = {"version": 1, "source": source, "summary": summary, "slots": results,
              "openSlotsWithoutRule": len(slots.keys() - results.keys())}
    if batch3:
        report["batch3Review"] = review_batch3(batch3, slots, products, results)
    if correction_document:
        report["finishCorrectionApproval"] = correction_document["approval"]
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, indent=2, sort_keys=True, ensure_ascii=False) + "\n", encoding="utf-8")
    catalog_exceptions.write_ledger(args.ledger, rows, source=source)
    print(json.dumps(summary, sort_keys=True))


if __name__ == "__main__":
    main()
