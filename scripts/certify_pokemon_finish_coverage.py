#!/usr/bin/env python3
"""Compare one bundled Pokémon set with TCGCSV, then certify a reviewed report.

Edit only the resolutions map in the capture's report.json. A card resolution
lists finishes, citation and reason. Flagged historical Normal requires a
normalReview decision of include or exclude. Each omitted ledger finish needs
a supersedes entry with source (finish-minimums or legacy-finish-evidence),
finish, citation and reason. Resolve a foreign market product with exclude,
citation and reason.

Clear signed Normal review in publisher input before capture. To refresh
evidence, run report with a new --revision name, review the earlier decisions
against the new comparison, and certify that revision with the same flag.
Each capture keeps its own checklist and market bytes, receipt and review.
Replay accepts these directories and older flat reports with a retained
market cache. Use --legacy-snapshot with the matching archived bundle when
the current checklist has changed since a flat report was captured.

Batch pass (docs/catalog-reconciliation-playbook.md): report-all replays one
complete capture_pokemon_tcgcsv.py snapshot offline against every bundled set
and writes a reason-coded ledger. certify-all also captures and certifies, with
the unchanged single-set report and certify rules, each set whose every card
is a mechanical agree with no set-level blocker. It never writes resolutions.

Signed-only sets (Black Star promos, POP, McDonald's and others the bundled
checklist directory does not carry) are certified one at a time with report and
certify. Their checklist is the set's slice of the signed catalog snapshot, and
the capture retains that slice. report-all still measures bundled sets only.
"""
from __future__ import annotations

import argparse
from collections import defaultdict
from dataclasses import dataclass
import json
from pathlib import Path
import re
import tempfile
import unicodedata
from urllib.error import URLError
from urllib.parse import urlsplit

from audit_pokemon_finish_repairs import ROOT, ledger, minimum_table
from audit_pokemon_tcgcsv import allowed_sets
from capture_pokemon_tcgcsv import BASE, CATEGORY, DELAY, USER_AGENT, groups_in
import catalog_exceptions
from market_price_feeds import digest, packed, read_http, stamp, validate_response
from one_piece_tcgcsv_capture import TCGCSVSnapshot

SNAPSHOT = Path("TradingCardScanner/PokemonChecklistSnapshot")
EVIDENCE = Path("docs/research/pokemon-finish-coverage")
CAPTURES = EVIDENCE / "captures"
MARKER = "https://tcgcsv.com/last-updated.txt"
GROUP_LINKS = Path("publisher/pokemon-finish-coverage-groups.json")
CONVENTIONS = Path("publisher/pokemon-finish-conventions.json")
REVIEWED_OBJECTS = Path("publisher/pokemon-reviewed-physical-objects.json")
SIGNED_SNAPSHOT = Path("TradingCardScanner/PokemonCatalogRelease/pokemon-catalog-snapshot.json")
SIGNED_CHECKLIST = "signed-checklist.json"
REPORT_VERSION = 2
FIRST_REVISION = "initial"
STANDARD = (
    "Each numbered checklist card must agree with the matching TCGplayer products on exact finishes, "
    "or have a cited resolution. Every conflict, unmatched number and Normal review must be resolved. "
    "Market listings are evidence of membership. Physical or retail evidence resolves disagreements."
)
LANES = {"normal": "normal", "holofoil": "holo", "reverse holofoil": "reverse"}
LANE_NAMES = {"Normal", "Holofoil", "Reverse Holofoil"}
UNSEEN_FORCES_GROUP = 1398
PATTERNS = {
    "poke ball": "pokeBall", "master ball": "masterBall", "dusk ball": "duskBall",
    "friend ball": "friendBall", "quick ball": "quickBall", "love ball": "loveBall",
    "energy symbol": "energy", "team rocket": "team-rocket",
}
TRAINER_CHARACTER_LABELS = {
    "boss s orders": {"corbeau", "cyrus", "ghetsis"},
    "professor s research": {
        "professor elm", "professor juniper", "professor oak", "professor rowan",
        "professor sada", "professor sycamore", "professor turo", "professor willow",
    },
}
PRINTED_SYMBOL_LABELS = {"Prism Star": "◇", "Star": "☆"}
MARKET_ENERGY_INITIALS = {"grass": "g", "water": "w", "fire": "r"}


def name_key(value):
    value = value.casefold().replace("&", " and ").replace("♀", " female").replace("♂", " male")
    value = re.sub(r"\bnidoran\s+m\b", "nidoran male", value)
    value = re.sub(r"\bnidoran\s+f\b", "nidoran female", value)
    folded = unicodedata.normalize("NFKD", value)
    return " ".join(re.findall(r"[a-z0-9]+", "".join(c for c in folded if not unicodedata.combining(c))))


def local_number(value):
    number = value.split("/", 1)[0].strip().lower()
    match = re.fullmatch(r"([0-9]+)([a-z]*)", number)
    return f"{int(match[1])}{match[2]}" if match else number


def without_number_suffix(name, number):
    title, separator, suffix = name.rpartition(" - ")
    # Preserve the denominator. Equal numerators alone can name different products.
    if separator and [local_number(part) for part in suffix.split("/")] == [
        local_number(part) for part in number.split("/")
    ]:
        return title
    match = re.fullmatch(
        r"(.+) \(((?:SV|AR)?\d+[a-z]?)(?: Secret Rare| Full Art(?: Secret Rare)?| Secret Full Art)?\)",
        name, re.IGNORECASE,
    )
    if match and local_number(match[2]) == local_number(number):
        return match[1]
    return name


def read_json(path):
    return json.loads(path.read_bytes())


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as stream:
        temp = Path(stream.name)
        try:
            stream.write(json.dumps(value, indent=2, ensure_ascii=False) + "\n")
            stream.close()
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)


def bundled_entries(snapshot, set_id):
    path = snapshot / "manifest.json"
    return [entry for entry in read_json(path)["entries"] if entry["providerID"] == set_id] if path.is_file() else []


def signed_only_document(snapshot, set_id):
    """The signed catalog's slice for a set the bundled checklist directory does not carry, or None.

    The live directory reads the signed snapshot beside it. A capture reads the slice it retained.
    """
    if bundled_entries(snapshot, set_id):
        return None
    retained = snapshot / SIGNED_CHECKLIST
    path = retained if retained.is_file() else snapshot.parent / SIGNED_SNAPSHOT.relative_to(SNAPSHOT.parent)
    document = read_json(path) if path.is_file() else {"checklists": {}}
    if set_id not in document["checklists"]:
        return None
    return {"entries": [entry for entry in document["entries"] if entry["providerSetID"] == set_id],
            "checklistInputs": {set_id: document["checklistInputs"][set_id]},
            "checklists": {set_id: document["checklists"][set_id]}}


def checklist_entries(snapshot, set_id):
    if entries := bundled_entries(snapshot, set_id):
        return entries
    if document := signed_only_document(snapshot, set_id):
        return [{"providerID": set_id, "set": {"name": entry["displayName"]}, "officialCount": entry.get("officialCount")}
                for entry in document["entries"]]
    raise ValueError(f"Set {set_id} is absent from the bundled manifest and the signed catalog")


def checklist(root, set_id, *, aggregate_evidence=None, snapshot=None):
    snapshot = snapshot or root / SNAPSHOT
    if document := signed_only_document(snapshot, set_id):
        cards, name, _ = signed_checklist(document, set_id)
        return cards, {SIGNED_CHECKLIST: digest(packed(document))}, name
    entries = checklist_entries(snapshot, set_id)
    cards, sources = {}, {}
    for entry in entries:
        resource = entry["resource"]
        if Path(resource).is_absolute() or ".." in Path(resource).parts or resource == "manifest.json":
            raise ValueError(f"Unsafe checklist resource {resource}")
        raw = (snapshot / resource).read_bytes()
        slots = json.loads(raw)
        if not slots or len(slots) != entry.get("expandedSlotCount", len(slots)):
            raise ValueError(f"Incomplete checklist resource {resource}")
        sources[resource] = digest(raw)
        variants_by_card = defaultdict(set)
        for slot in slots:
            card_id, number = slot["providerID"], slot["collectorNumber"]
            if slot["setID"]["providerID"] != set_id or not card_id or not local_number(number):
                raise ValueError(f"Foreign or inconsistent checklist card {card_id}")
            card = cards.setdefault(card_id, {"number": number, "name": slot["name"], "checklist": set()})
            if card["name"] != slot["name"] or card["number"] != number:
                raise ValueError(f"Conflicting checklist identity for {card_id}")
            if variant := slot.get("masterSetVariant"):
                variants_by_card[card_id].add(variant["id"])
        evidence = aggregate_evidence or {}
        if evidence.get("aggregateChecklistSources", {}).get(resource) == sources[resource]:
            holo = evidence["holoAggregates"]
            reverse = evidence["reverseAggregates"]
            for card_id, variants in variants_by_card.items():
                if card_id in holo and variants.intersection(holo[card_id]):
                    variants.discard("holo")
                if card_id in reverse and variants.issuperset(reverse[card_id]):
                    variants.discard("reverse")
        for card_id, variants in variants_by_card.items():
            cards[card_id]["checklist"].update(variants)
    for card in cards.values():
        card["checklist"] = sorted(card["checklist"])
    return cards, sources, entries[0]["set"]["name"]


# PhysicalVariant.pokemonFoilPattern: provider foil spellings the app folds onto its own finish IDs.
FOIL_FINISHES = {"pokeball": "pokeBall", "masterball": "masterBall", "duskball": "duskBall",
                 "friendball": "friendBall", "quickball": "quickBall", "loveball": "loveBall", "wave": "waveFoil"}


def signed_finishes(card):
    """The finishes the app shows for one signed provider card, before certificates and reviewed overlays.

    Mirrors TCGdexCard.catalogVariantsWithoutCertification: broad flags, then each standard-size English
    variants_detailed object, with stamped objects replacing their plain finish when a stamp is what tells two
    objects apart, and a broad Holo dropped when every holo object is Cosmos.
    """
    def base(detail):
        if foil := (detail.get("foil") or "").strip():
            return FOIL_FINISHES.get(foil.lower().replace("-", ""), foil)
        return detail["type"] if detail.get("type") in {"normal", "holo", "reverse", "firstEdition"} else None

    def stamps(detail):
        return sorted({stamp.lower() for stamp in detail.get("stamp") or []} - {"1st-edition"})

    def subtype(detail):
        return (detail.get("subtype") or "").lower()

    flags = card.get("variants") or {}
    details = [detail for detail in card.get("variants_detailed") or []
               if (detail.get("size") or "").lower() != "jumbo"
               and (detail.get("languages") is None or "en" in {code.lower() for code in detail["languages"]})]
    by_base = defaultdict(list)
    for detail in details:
        by_base[base(detail)].append(detail)
    stamped, replaced = set(), set()
    for finish, group in by_base.items():
        if finish and any(map(stamps, group)) and len({(*stamps(d), "|", subtype(d)) for d in group}) > 1:
            replaced.add(finish)
            stamped.update(f"pokemonStamp|{finish}|{','.join(stamps(d))}|{subtype(d)}" if stamps(d) else finish
                           for d in group)
    finishes = {finish for finish in ("normal", "holo", "reverse", "firstEdition") if flags.get(finish)}
    finishes = ((finishes | set(by_base)) - replaced - {None}) | stamped
    holos = [detail for detail in details if detail.get("type") == "holo"]
    if (flags.get("holo") and not card.get("hasPlainHoloLane") and "holo" not in stamped and holos
            and all((detail.get("foil") or "").lower() == "cosmos" for detail in holos)):
        finishes.discard("holo")
    return finishes


def signed_checklist(document, set_id):
    """checklist()'s card rows for a set only the signed catalog snapshot carries (promos, POP, trainer kits).

    Returns (cards, display name, official count). Every signed checklist row must have exactly one input card.
    """
    entries = [entry for entry in document["entries"] if entry["providerSetID"] == set_id]
    rows = document["checklists"].get(set_id)
    if len(entries) != 1 or not rows:
        raise ValueError(f"Set {set_id} is absent from the signed catalog snapshot")
    cards = {}
    for card in document["checklistInputs"][set_id]["cards"]:
        if card["setID"] != set_id or card["id"] in cards or not local_number(card["localId"]):
            raise ValueError(f"Foreign or inconsistent signed card {card['id']}")
        cards[card["id"]] = {"number": card["localId"], "name": card["name"], "checklist": sorted(signed_finishes(card))}
    if sorted((row["providerCardID"], row["localID"], row["name"]) for row in rows) != sorted(
            (card_id, card["number"], card["name"]) for card_id, card in cards.items()):
        raise ValueError(f"Signed checklist and provider cards differ for {set_id}")
    return cards, entries[0]["displayName"], entries[0].get("officialCount")


def numbered_products(raw_products, raw_prices, group_id, *, unnumbered=False):
    """Market products keyed by local collector number. With unnumbered, products without a Number field
    are kept under the "" key; only a reviewed product match can bind one to a card."""
    lanes = defaultdict(list)
    for row in validate_response(raw_prices, 3, group_id, "prices"):
        lanes[row["productId"]].append(row["subTypeName"])
    products = defaultdict(list)
    for row in validate_response(raw_products, 3, group_id, "products"):
        numbers = {field["value"].strip() for field in row["extendedData"] if field["name"] == "Number"}
        if not numbers or numbers == {""}:
            if unnumbered:
                products[""].append({"productId": row["productId"], "name": row["name"], "number": "",
                                     "subtypes": sorted(lanes[row["productId"]])})
            continue
        if len(numbers) != 1 or not local_number(next(iter(numbers))):
            raise ValueError(f"Conflicting numbers on market product {row['productId']}")
        number = next(iter(numbers))
        product_id = row["productId"]
        products[local_number(number)].append({
            "productId": product_id, "name": row["name"], "number": number, "subtypes": sorted(lanes[product_id]),
        })
    return products


def product_scope(root, set_id):
    """A reviewed product subset: a set sold inside a shared group (Miscellaneous Cards & Products), limited to
    the exact product IDs a reviewer named. Every named product must stay listed, or the set stops."""
    path = root / GROUP_LINKS
    found = [entry for entry in (read_json(path).get("productSubsets", []) if path.is_file() else [])
             if entry.get("setID") == set_id]
    if not found:
        return None
    entry, = found
    ids = entry.get("productIDs")
    if (len(found) != 1 or type(entry.get("groupID")) is not int or not entry.get("groupName")
            or not isinstance(ids, list) or not ids or any(type(i) is not int for i in ids)
            or len(set(ids)) != len(ids) or not str(entry.get("reason", "")).strip()):
        raise ValueError(f"Invalid reviewed product subset for {set_id}")
    return {"groupID": entry["groupID"], "groupName": entry["groupName"], "productIDs": sorted(ids)}


def scoped_products(products, product_ids, set_id):
    """Only the named products, each still listed exactly once."""
    kept, found = defaultdict(list), []
    for number, items in products.items():
        for item in items:
            if item["productId"] in product_ids:
                kept[number].append(item)
                found.append(item["productId"])
    if sorted(found) != sorted(product_ids):
        raise ValueError(f"The reviewed product subset for {set_id} is no longer listed exactly")
    return kept


def reviewed_subset_groups(root):
    """Set ID → its reviewed subset groups. Certification and market mapping share this one reading."""
    path = root / GROUP_LINKS
    set_ids = {entry.get("setID") for entry in (read_json(path).get("subsetGroups", []) if path.is_file() else [])}
    return {set_id: subset_groups(root, set_id) for set_id in sorted(set_ids)}


def subset_groups(root, set_id):
    """Reviewed subset groups: a second TCGCSV group that sells one numbered subset of the set.

    Each entry pins the group's exact name and the collector-number prefix it may supply,
    such as RC for a Radiant Collection. Products outside the prefix are ignored.
    """
    path = root / GROUP_LINKS
    if not path.is_file():
        return []
    result = []
    for entry in read_json(path).get("subsetGroups", []):
        if entry.get("setID") != set_id:
            continue
        prefix = entry.get("numberPrefix")
        if (type(entry.get("groupID")) is not int or not entry.get("groupName") or not isinstance(prefix, str)
                or not re.fullmatch(r"[A-Z]+", prefix) or not str(entry.get("reason", "")).strip()):
            raise ValueError(f"Invalid reviewed subset group for {set_id}")
        result.append({"groupID": entry["groupID"], "groupName": entry["groupName"], "numberPrefix": prefix})
    return result


def require_subset_group_names(groups, subsets):
    for subset in subsets:
        names = [g["name"] for g in groups if g["groupId"] == subset["groupID"]]
        if names != [subset["groupName"]]:
            raise ValueError(f"Subset group {subset['groupID']} is no longer uniquely named {subset['groupName']!r}")


def with_subset_products(products, subset_products, prefix, group_id):
    merged = defaultdict(list, {number: list(items) for number, items in products.items()})
    for number, items in subset_products.items():
        if not re.fullmatch(prefix.lower() + r"[0-9]+", number):
            continue
        if number in products:
            raise ValueError(f"Subset number {number} is also sold in the main group")
        merged[number].extend({**item, "groupId": group_id} for item in items)
    return merged


def signed_finish_evidence(root, set_id, cards):
    # Match the app's signed catalog identity, which folds punctuation to
    # spaces. Market title matching has separate rules for product qualifiers.
    def catalog_name(value):
        folded = unicodedata.normalize("NFD", value.casefold().replace("&", " and "))
        return " ".join("".join(c if c.isalnum() else " " for c in folded if not unicodedata.combining(c)).split())

    source = read_json(root / "publisher/catalog-input.json")
    matched = defaultdict(list)
    for item in source["sets"]:
        if item["providerSetID"] != set_id:
            continue
        for variant in item.get("additionalVariants", []):
            card_id = variant["providerCardID"]
            if card_id not in cards:
                continue
            signed_name = variant["canonicalName"]
            checklist_name = cards[card_id]["name"]
            if catalog_name(signed_name) != catalog_name(checklist_name):
                raise ValueError(f"Signed name {signed_name!r} differs from checklist name {checklist_name!r} for {card_id}")
            matched[card_id].append(variant)
    return dict(matched)


def signed_standard_finishes(variants):
    return {
        variant_id for variant in variants
        if (variant_id := variant.get("variantID")) and variant_id != "jumbo"
        and not variant.get("excludedTCGplayerProductIDs")
    }


@dataclass(frozen=True)
class FinishEvidence:
    minimums: dict
    historical: dict
    signed: dict
    vocabulary: set
    sha256: str
    delta_species_scope: dict | None = None
    ecard_holo_scope: dict | None = None
    market_title_labels: dict | None = None
    # The set's printed total. A product whose printed number states another total is a different card.
    official_count: int | None = None
    # Reviewed product ID → card binding for products whose title the name matcher cannot read.
    product_matches: dict | None = None
    reviewed_finishes: dict | None = None
    unseen_forces_scope: str | None = None

    def require_signed_review_closed(self):
        open_reviews = sorted(
            card_id for card_id, variants in self.signed.items()
            if any(variant.get("normalNeedsReview") is True for variant in variants)
        )
        if open_reviews:
            raise ValueError(f"Publisher input still marks Normal for review: {', '.join(open_reviews[:12])}")


def unseen_forces_unown_symbol(product):
    """The English 28-card subset uses letter or punctuation numbers and matching titles."""
    match = re.fullmatch(r"([A-Z!?])/28", product["number"])
    return match[1] if match and product["name"] == f"Unown ({match[1]})" else None


def approved_artwork_families(root, set_id, group_id):
    path = root / SNAPSHOT / "reviewed-artwork-printings.json"
    if not path.is_file() or group_id is None:
        return []
    return [family for family in read_json(path)["families"]
            if family["providerSetID"] == set_id and family.get("certificationGroupID") == group_id]


def unapproved_artwork(root, set_id, group_id):
    path = root / SNAPSHOT / "reviewed-artwork-printings.json"
    return path.is_file() and any(
        family["providerSetID"] == set_id and (group_id is None or family.get("certificationGroupID") != group_id)
        for family in read_json(path)["families"]
    )


def delta_species_title_scope(root, set_id, set_name, group_id):
    path = root / CONVENTIONS
    if group_id is None or not path.is_file():
        return None
    rule = read_json(path).get("deltaSpeciesTitles")
    if not rule or (scope := rule["sets"].get(set_id)) is None or scope["groupID"] != group_id:
        return None
    if (scope["setName"] != set_name or type(scope["denominator"]) is not int or scope["denominator"] < 1
            or not rule.get("decision") or not rule.get("sources")):
        raise ValueError(f"Invalid Delta Species title scope for {set_id}")
    return {**scope, "id": rule["id"], "sources": rule["sources"], "decision": rule["decision"]}


def require_delta_species_group(groups, scope):
    names = [g["name"] for g in groups if g["groupId"] == scope["groupID"]]
    if names != [scope["groupName"]]:
        raise ValueError(f"Delta Species group {scope['groupID']} is no longer uniquely named {scope['groupName']!r}")


def ecard_holo_title_scope(root, set_id, set_name, group_id):
    path = root / CONVENTIONS
    if group_id is None or not path.is_file():
        return None
    rule = read_json(path).get("ecardHoloTitles")
    if not rule or (scope := rule["sets"].get(set_id)) is None or scope["groupID"] != group_id:
        return None
    if scope["groupName"] != set_name or not rule.get("decision") or not rule.get("sources"):
        raise ValueError(f"Invalid e-Card holo title scope for {set_id}")
    return {**scope, "id": rule["id"], "decision": rule["decision"], "sources": rule["sources"]}


def require_ecard_holo_group(groups, scope):
    names = [g["name"] for g in groups if g["groupId"] == scope["groupID"]]
    if names != [scope["groupName"]]:
        raise ValueError(f"e-Card holo group {scope['groupID']} is no longer uniquely named {scope['groupName']!r}")


def market_title_label_scope(root, set_id, group_id):
    path = root / CONVENTIONS
    if group_id is None or not path.is_file():
        return None
    rule = read_json(path).get("marketTitleLabels")
    if not rule or (scope := rule["sets"].get(set_id)) is None or scope["groupID"] != group_id:
        return None
    labels, aliases = scope.get("labels", []), scope.get("aliases", {})
    if (not scope.get("groupName") or not (labels or aliases) or not rule.get("decision") or not rule.get("sources")
            or not all(isinstance(label, str) and label for label in labels)
            or not all(isinstance(key, str) and key and isinstance(value, str) and value
                       for key, value in aliases.items())):
        raise ValueError(f"Invalid market title label scope for {set_id}")
    return {**scope, "id": rule["id"], "decision": rule["decision"], "sources": rule["sources"]}


def reviewed_product_match_scope(root, set_id, group_id):
    """This set's reviewed product matches: product ID → the card it is, with the exact captured title,
    number and lanes the reviewer saw. A product binds only while all three are unchanged."""
    path = root / CONVENTIONS
    if group_id is None or not path.is_file():
        return None
    rule = read_json(path).get("reviewedProductMatches")
    if not rule:
        return None
    if not rule.get("id") or not rule.get("decision") or not rule.get("sources"):
        raise ValueError("Invalid reviewed product matches")
    products = {}
    for product_id, entry in rule["products"].items():
        if entry.get("setID") != set_id:
            continue
        # An unpriced product (TCGplayer lists it with no price lane) binds only as a reviewed physical finish.
        unpriced = entry.get("unpriced") is True
        if (not product_id.isdigit() or entry.get("groupID") != group_id or not entry.get("cardID")
                or not entry.get("title") or not isinstance(entry.get("lanes"), list)
                or (bool(entry["lanes"]) == unpriced) or (unpriced and not entry.get("physicalFinish"))
                or (entry.get("number") == "") != (entry.get("unnumbered") is True)
                or not isinstance(entry.get("number"), str)
                or any(lane not in ("Normal", "Holofoil", "Reverse Holofoil") for lane in entry["lanes"])
                or entry["lanes"] != sorted(set(entry["lanes"]))):
            raise ValueError(f"Invalid reviewed product match {product_id} for {set_id}")
        products[int(product_id)] = entry
    return {"id": rule["id"], "products": products} if products else None


def require_market_title_label_group(groups, scope):
    names = [g["name"] for g in groups if g["groupId"] == scope["groupID"]]
    if names != [scope["groupName"]]:
        raise ValueError(f"Market title label group {scope['groupID']} is no longer uniquely named {scope['groupName']!r}")


def without_title_labels(card, name, scope):
    # Reviewed per set: identity labels the marketplace adds to one product at the card's number.
    for market_title, checklist_title in scope.get("aliases", {}).items():
        name = re.sub(rf"^{re.escape(market_title)}(?= \(| - |$)", checklist_title, name)
    for label in scope.get("labels", []):
        if symbol := PRINTED_SYMBOL_LABELS.get(label):
            # The marketplace spells out a mark the checklist prints as a symbol.
            if f" {symbol}" in card["name"]:
                name = re.sub(rf" {re.escape(label)}(?= \(| - |$)", f" {symbol}", name)
        elif label == "LV.X":
            if "lv x" not in name_key(card["name"]):
                name = re.sub(r" LV\.X(?= \(| - |$)", "", name, flags=re.IGNORECASE)
        else:
            name = re.sub(rf" \({re.escape(label)}\)(?= \(| - |$)", "", name, flags=re.IGNORECASE)
    return name


def current_inputs(root, set_id, audited_minimums, *, snapshot=None, group_id=None):
    legacy_raw = (root / SNAPSHOT / "legacy-finish-evidence.json").read_bytes()
    legacy = json.loads(legacy_raw)
    if legacy["schemaVersion"] != 1:
        raise ValueError("Unsupported historical finish evidence schema")
    cards, sources, name = checklist(root, set_id, aggregate_evidence=legacy, snapshot=snapshot)
    for card_id in reviewed_basic_energy_ids(root, set_id, cards):
        del cards[card_id]
    artwork = approved_artwork_families(root, set_id, group_id)
    reviewed_finishes = {}
    for family in artwork:
        primary_id = family["primaryProviderID"]
        anchor = cards[primary_id]
        if (family["name"], family["number"]) != (anchor["name"], anchor["number"]):
            raise ValueError("Reviewed artwork no longer matches its checklist anchor")
        for printing in family["printings"]:
            identity = printing["providerID"]
            if identity in reviewed_finishes or (identity != primary_id and
                    (identity in cards or identity != f"tcgplayer:{printing['artworkProductID']}")):
                raise ValueError(f"Conflicting reviewed artwork identity: {identity}")
            if identity != primary_id:
                cards[identity] = {"name": anchor["name"], "number": anchor["number"], "checklist": []}
            reviewed_finishes[identity] = printing["finishes"]

    def applicable(rows):
        return {card_id: row for card_id, row in rows.items() if card_id in cards
                and row["setID"] == set_id and card_id == f"{set_id}-{row['number']}"}

    minimums = applicable(audited_minimums)
    historical = applicable(legacy["cards"])
    signed = signed_finish_evidence(root, set_id, cards)
    vocabulary_raw = (root / SNAPSHOT / "finish-coverage-variants.json").read_bytes()
    vocabulary = json.loads(vocabulary_raw)
    if (not isinstance(vocabulary, list) or not all(isinstance(value, str) and value for value in vocabulary)
            or "jumbo" in vocabulary or "firstEdition" in vocabulary):
        raise ValueError("Invalid standard Pokémon finish vocabulary")
    inputs = {
        "legacySHA256": digest(legacy_raw),
        "minimums": minimums,
        "signed": signed,
        "vocabularySHA256": digest(vocabulary_raw),
    }
    scope = delta_species_title_scope(root, set_id, name, group_id)
    ecard_scope = ecard_holo_title_scope(root, set_id, name, group_id)
    label_scope = market_title_label_scope(root, set_id, group_id)
    match_scope = reviewed_product_match_scope(root, set_id, group_id)
    matches = dict(match_scope["products"]) if match_scope else {}
    if artwork:
        inputs["reviewedArtwork"] = artwork
        for family in artwork:
            for printing in family["printings"]:
                product_id = printing["artworkProductID"]
                binding = matches.get(product_id)
                if (not binding or binding["cardID"] != printing["providerID"]
                        or {LANES[name_key(lane)] for lane in binding["lanes"]} != set(printing["marketFinishes"])):
                    raise ValueError(f"Missing exact market lanes for reviewed artwork product {product_id}")
    if set_id == "mee" and group_id == 24461:
        deck_path = root / "publisher/pokemon-battle-deck-finishes.json"
        for entry in read_json(deck_path)["entries"] if deck_path.is_file() else []:
            if entry["groupID"] != group_id or "physicalPrinting" not in entry:
                continue
            card_id, product_id = entry["cardID"], entry["productID"]
            card = cards[card_id]
            if (entry["printing"] != "Holofoil" or entry["physicalPrinting"] != "Reverse Holofoil"
                    or (entry["name"], entry["printedNumber"]) != (card["name"], card["number"])
                    or product_id in matches or card_id in reviewed_finishes):
                raise ValueError(f"Invalid stamped deck Energy binding: {product_id}")
            finish = "pokemonStamp|reverse|30th-anniversary|"
            reviewed_finishes[card_id] = [finish]
            matches[product_id] = {"cardID": card_id, "title": entry["marketName"], "number": card["number"],
                                   "lanes": [entry["printing"]], "physicalFinish": finish}
    if matches:
        inputs["reviewedProductMatches"] = {str(key): value for key, value in sorted(matches.items())}
    if unexpected := {finish for finishes in reviewed_finishes.values() for finish in finishes} - set(vocabulary):
        raise ValueError(f"Reviewed finishes outside the vocabulary: {sorted(unexpected)}")
    unseen_scope = None
    if group_id is not None and set_id in {"exu", "ex10"}:
        path = root / GROUP_LINKS
        links = read_json(path)["links"] if path.is_file() else []
        approved = any(link["setID"] == "exu" and link["groupID"] == UNSEEN_FORCES_GROUP
                       and link["groupName"] == "EX Unseen Forces" for link in links)
        if approved and group_id == UNSEEN_FORCES_GROUP:
            unseen_scope = set_id
        elif set_id == "exu":
            raise ValueError("The Unown Collection requires its reviewed EX Unseen Forces group")
    if unseen_scope:
        inputs["unseenForcesScope"] = unseen_scope
    if scope:
        inputs["deltaSpeciesTitles"] = scope
    if ecard_scope:
        inputs["ecardHoloTitles"] = ecard_scope
    if label_scope:
        inputs["marketTitleLabels"] = label_scope
    evidence_hash = digest(packed(inputs))
    counts = {entry.get("officialCount") for entry in checklist_entries(snapshot or root / SNAPSHOT, set_id)}
    main_group_total = group_id not in SIDE_GROUPS_WITHOUT_RELIABLE_TOTALS
    return cards, sources, name, FinishEvidence(
        minimums, historical, signed, set(vocabulary), evidence_hash, scope, ecard_scope, label_scope,
        next(iter(counts)) if len(counts) == 1 and main_group_total else None,
        product_matches=matches, reviewed_finishes=reviewed_finishes, unseen_forces_scope=unseen_scope,
    )


def require_audited_minimum_projection(root, cards, evidence, *, already_certified):
    generated = read_json(root / SNAPSHOT / "finish-minimums.json")
    applicable = {card_id: generated[card_id] for card_id in cards.keys() & generated.keys()}
    # A completed certificate retires these rows. A retry can also repair a
    # partial write that published coverage before retiring the minimums.
    if (any(evidence.minimums.get(card_id) != row for card_id, row in applicable.items())
            or (not already_certified and applicable != evidence.minimums)):
        raise ValueError("Bundled finish minimums differ from the audited source. Regenerate finish-minimums.json.")


# Side groups whose TCGplayer printed totals are wrong or vary by product. A printed
# total is required only inside a set's own main group.
SIDE_GROUPS_WITHOUT_RELIABLE_TOTALS = frozenset({1539, 1840, 2175, 2282, 2374, 22880})


def printed_total_matches(product, official_count):
    """A plain stated printed total must be the set's own; a lettered number needs the same letters on its total.

    A product from a reviewed subset group carries that group's own printed total; its
    collector-number prefix was already checked when the group's products were added.
    """
    numerator, separator, denominator = product["number"].partition("/")
    if not separator or not official_count or product.get("groupId") is not None:
        return True
    prefix = re.match(r"[A-Za-z]*", numerator.strip())[0].lower()
    total = local_number(denominator)
    if prefix:
        # A lettered subset inside the set (H1/H32, SV1/SV94, TG01/TG30) prints its own prefixed total.
        return bool(re.fullmatch(rf"{prefix}[0-9]+", total)) or total == str(official_count)
    return total == str(official_count)


def product_finishes(card, product, *, delta_species_scope=None, ecard_holo=False, title_labels=None,
                     official_count=None):
    if local_number(card["number"]) != local_number(product["number"]):
        return None
    if not printed_total_matches(product, official_count):
        return None
    name = without_title_labels(card, product["name"], title_labels) if title_labels else product["name"]
    name = without_number_suffix(name, product["number"])
    title, separator, qualifier = name.removesuffix(")").rpartition(" (") if name.endswith(")") else (name, "", "")
    qualifier_key = name_key(qualifier)
    if ecard_holo and "holo" in card["checklist"] and product["subtypes"] == ["Holofoil"]:
        title_number = re.fullmatch(r"H(0?[1-9]|[12][0-9]|3[0-2])", qualifier)
        printed_number = re.fullmatch(r"H(0?[1-9]|[12][0-9]|3[0-2])/H32", product["number"])
        if title_number and printed_number and int(title_number[1]) == int(printed_number[1]):
            name = title
    pattern = PATTERNS.get(qualifier_key.removesuffix(" pattern")) if separator else None
    if pattern:
        name = without_number_suffix(title, product["number"])
    expected_name = name_key(card["name"])
    labeled_lane = {"holo": "holofoil", "holofoil": "holofoil", "non holo": "normal"}.get(qualifier_key)
    if labeled_lane:
        if {name_key(value) for value in product["subtypes"]} != {labeled_lane}:
            return None
        name = without_number_suffix(title, product["number"])
    if separator and qualifier_key in {
        "full art", "alternate full art", "shiny full art", "secret", "secret rare",
    }:
        name = without_number_suffix(title, product["number"])
    elif (delta_species_scope and qualifier == "Delta Species" and card["name"].endswith(" δ")
            and re.fullmatch(r"[0-9]+/" + str(delta_species_scope["denominator"]), product["number"])
            and name_key(without_number_suffix(title, product["number"])) == name_key(card["name"].removesuffix(" δ"))):
        name = card["name"]
    elif separator and qualifier_key == "basic" and expected_name.endswith(" energy"):
        name = without_number_suffix(title, product["number"])
    elif separator and qualifier_key in {"left", "right"} and expected_name.startswith("legendary "):
        name = without_number_suffix(title, product["number"])
    if name.endswith("]"):
        title, separator, character = name.removesuffix("]").rpartition(" [")
        if separator and name_key(character) in TRAINER_CHARACTER_LABELS.get(expected_name, ()):
            name = title
    expected_names = {expected_name}
    words = expected_name.rsplit(" ", 2)
    if len(words) == 3 and words[2] == "energy" and words[1] in MARKET_ENERGY_INITIALS:
        expected_names.add(f"{words[0]} {MARKET_ENERGY_INITIALS[words[1]]} energy")
    if name_key(name) not in expected_names or not product["subtypes"]:
        return None
    finishes = set()
    for subtype in product["subtypes"]:
        key = name_key(subtype)
        finish = LANES.get(key) or PATTERNS.get(key.removesuffix(" pattern"))
        if finish is None or (pattern and finish not in ("holo", "reverse", pattern)):
            return None
        finishes.add(pattern or finish)
    return finishes


def reviewed_match(product_matches, product, card_ids):
    """(card ID, finishes) for a reviewed product match whose captured title, number and lanes are unchanged."""
    entry = (product_matches or {}).get(product["productId"])
    if (entry is None or entry["cardID"] not in card_ids or product["name"] != entry["title"]
            or product["number"] != entry["number"] or product["subtypes"] != entry["lanes"]):
        return None
    return entry["cardID"], ({entry["physicalFinish"]} if "physicalFinish" in entry
                             else {LANES[name_key(lane)] for lane in entry["lanes"]})


def compare(cards, minimums, products, *, historical=None, signed=None,
            delta_species_scope=None, ecard_holo=False, title_labels=None, official_count=None,
            product_matches=None, reviewed_finishes=None, unseen_forces_scope=None):
    historical = historical or {}
    signed = signed or {}
    by_number = defaultdict(list)
    for card_id, card in cards.items():
        number = local_number(card["number"])
        by_number["?" if unseen_forces_scope == "exu" and number == "%3f" else number].append(card_id)
    if unseen_forces_scope:
        products = {number: selected for number, items in products.items() if (selected := [
            product for product in items if bool(unseen_forces_unown_symbol(product)) == (unseen_forces_scope == "exu")
        ])}
    unnumbered = products.get("", [])
    results = {}
    for number, card_ids in by_number.items():
        numbered = products.get(number, [])
        reviewed_unnumbered = [product for product in unnumbered
                               if (product_matches or {}).get(product["productId"], {}).get("cardID") in card_ids]
        alias_scope = delta_species_scope if len(numbered) == 1 else None
        matched = defaultdict(list)
        for product in numbered + reviewed_unnumbered:
            if reviewed := reviewed_match(product_matches, product, card_ids):
                matched[reviewed[0]].append((product, reviewed[1]))
                continue
            if unseen_forces_scope == "exu" and len(card_ids) == 1 and product["subtypes"] == ["Holofoil"]:
                card_id, = card_ids
                if cards[card_id]["name"] == "Unown" and cards[card_id]["checklist"] == ["holo"]:
                    matched[card_id].append((product, {"holo"}))
                    continue
            candidates = [
                (card_id, finishes) for card_id in card_ids
                if (finishes := product_finishes(
                    cards[card_id], product, delta_species_scope=alias_scope,
                    ecard_holo=ecard_holo and len(numbered) == 1,
                    title_labels=title_labels if len(numbered) == 1 else None,
                    official_count=official_count,
                )) is not None
            ]
            if len(candidates) == 1:
                card_id, finishes = candidates[0]
                matched[card_id].append((product, finishes))
            else:
                results[f"market:product:{product['productId']}"] = {
                    "status": "unmatched", "products": [product],
                    "checklistIdentitiesAtNumber": card_ids,
                }
        for card_id in card_ids:
            card = cards[card_id]
            minimum = minimums.get(card_id, {})
            legacy = historical.get(card_id, {})
            signed_rows = signed.get(card_id, [])
            signed_finishes = signed_standard_finishes(signed_rows)
            signed_review = any(variant.get("normalNeedsReview") is True for variant in signed_rows)
            checklist_finishes = set(card["checklist"])
            if legacy.get("normalNeedsReview"):
                checklist_finishes.discard("normal")
            required = sorted(checklist_finishes | set((reviewed_finishes or {}).get(card_id, [])) | set(minimum.get("minimum", []))
                              | set(legacy.get("minimum", [])) | signed_finishes)
            matches = matched[card_id]
            market = sorted({finish for _, finishes in matches for finish in finishes})
            normal_review = bool(minimum.get("normalNeedsReview") or legacy.get("normalNeedsReview"))
            agrees = bool(matches) and required == market and not normal_review and not signed_review
            row = {**card, "minimum": minimum.get("minimum", []), "normalNeedsReview": normal_review,
                   "required": required, "market": market, "products": [product for product, _ in matches],
                   "status": "agree" if agrees else "conflict" if numbered or reviewed_unnumbered else "unmatched"}
            if legacy:
                row["legacyMinimum"] = legacy["minimum"]
            if signed_finishes:
                row["signedStandardFinishes"] = sorted(signed_finishes)
            if signed_review:
                row["signedNormalNeedsReview"] = True
            results[card_id] = row
    for number in sorted(products.keys() - by_number.keys() - {""}):
        results[f"market:{number}"] = {"status": "unmatched", "products": products[number]}
    return results


def compare_current(cards, products, evidence):
    return compare(cards, evidence.minimums, products, historical=evidence.historical, signed=evidence.signed,
                   delta_species_scope=evidence.delta_species_scope,
                   ecard_holo=bool(evidence.ecard_holo_scope),
                   title_labels=evidence.market_title_labels, official_count=evidence.official_count,
                   product_matches=evidence.product_matches, reviewed_finishes=evidence.reviewed_finishes,
                   unseen_forces_scope=evidence.unseen_forces_scope)


def capture_directory(root, set_id, revision):
    for value in (set_id, revision):
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", value):
            raise ValueError(f"Invalid set or capture revision: {value!r}")
    return root / CAPTURES / set_id / revision


def verify_receipt(path, report):
    if not path.is_file():
        raise ValueError("Missing captured comparison receipt; generate a bound report before certifying")
    comparison = {key: value for key, value in report.items() if key != "resolutions"}
    if read_json(path)["comparisonSHA256"] != digest(packed(comparison)):
        raise ValueError("Report differs from the captured comparison; edit only resolutions")


def retained_market(report, directory, *, versioned):
    if directory is None:
        raise ValueError("Legacy reports require --market-cache with the retained products and prices")
    group = report["tcgplayerGroupID"]
    raw = {}
    for resource in ("products", "prices"):
        filename = f"{resource}.json" if versioned else f"{group}-{resource}.json"
        raw[resource] = (directory / filename).read_bytes()
        expected = {"url": f"https://tcgcsv.com/tcgplayer/3/{group}/{resource}", "sha256": digest(raw[resource])}
        if report["marketSources"][resource] != expected:
            raise ValueError(f"Market {resource} bytes differ from capture for {report['setID']}")
    products = numbered_products(raw["products"], raw["prices"], group, unnumbered=True)
    if versioned and "tcgplayerProductScope" in report:
        products = scoped_products(products, report["tcgplayerProductScope"], report["setID"])
    for subset in report.get("tcgplayerSubsetGroups", []) if versioned else []:
        subset_raw = {}
        for resource in ("products", "prices"):
            key = f"subset-{subset['groupID']}-{resource}"
            subset_raw[resource] = (directory / f"{key}.json").read_bytes()
            expected = {"url": f"https://tcgcsv.com/tcgplayer/3/{subset['groupID']}/{resource}",
                        "sha256": digest(subset_raw[resource])}
            if report["marketSources"].get(key) != expected:
                raise ValueError(f"Subset market {resource} bytes differ from capture for {report['setID']}")
        products = with_subset_products(
            products, numbered_products(subset_raw["products"], subset_raw["prices"], subset["groupID"]),
            subset["numberPrefix"], subset["groupID"])
    return products


def replay(root, report_dir, market_dir=None, *, legacy_snapshot=None):
    output = {"schemaVersion": 1, "sets": {}}
    audited_minimums = minimum_table(ledger(), set())
    single_report = report_dir / "report.json"
    paths = {single_report} if single_report.is_file() else {
        path for pattern in ("*.json", "*/report.json", "*/*/report.json", "captures/*/*/report.json")
        for path in report_dir.glob(pattern)
    }
    for path in sorted(paths):
        original = read_json(path)
        set_id = original["setID"]
        group = original["tcgplayerGroupID"]
        revision = original.get("captureRevision")
        versioned = original["schemaVersion"] == REPORT_VERSION
        valid_identity = (path.name == "report.json" and path.parent.name == revision
                          and path.parent.parent.name == set_id) if versioned else path.stem == set_id
        if original["schemaVersion"] not in (1, REPORT_VERSION) or not valid_identity or type(group) is not int or group < 1:
            raise ValueError(f"Invalid report identity for {path.name}")
        if versioned:
            verify_receipt(path.with_name("receipt.json"), original)
        cards, sources, _, evidence = current_inputs(root, set_id, audited_minimums,
            snapshot=path.parent / "checklist" if versioned else legacy_snapshot, group_id=group)
        if original["checklistSources"] != sources:
            raise ValueError(f"Bundled checklist bytes differ from capture for {set_id}")
        reviewed_subsets = [{"groupID": subset["groupID"], "numberPrefix": subset["numberPrefix"]}
                            for subset in subset_groups(root, set_id)]
        if original.get("tcgplayerSubsetGroups", []) != (reviewed_subsets if original.get("tcgplayerSubsetGroups") else []):
            raise ValueError(f"Retained subset groups for {set_id} differ from the reviewed group links")
        products = retained_market(original, path.parent if versioned else market_dir, versioned=versioned)
        comparison = compare_current(cards, products, evidence)
        previous = original["cards"]
        if set(cards) != {card_id for card_id in previous if not card_id.startswith("market:")}:
            raise ValueError(f"Archived comparison does not cover the checklist for {set_id}")
        key = f"{set_id}@{revision}" if versioned else set_id
        output["sets"][key] = {
            "checklistSources": sources, "marketSources": original["marketSources"],
            "finishEvidenceSHA256": evidence.sha256,
            "cardRows": {
                card_id: {"baseline": previous[card_id]["status"], "replay": comparison[card_id]}
                for card_id in cards
            },
            "marketRows": {key: row for key, row in comparison.items() if key.startswith("market:")},
        }
    if not output["sets"]:
        raise ValueError("No retained finish comparisons found")
    return output


def convention_group_ids(root):
    """Every market group a reviewed convention may consult, by ID."""
    path = root / CONVENTIONS
    document = read_json(path) if path.is_file() else {}
    ids = {group["groupID"] for rule in document.get("appearances", []) for group in rule["groups"]}
    ids |= {remap["groupID"] for remap in document.get("numberRemaps", [])}
    ids |= {group["groupID"] for group in (document.get("holoOnlyEvidence") or {}).get("secondaryGroups", [])}
    return ids


class RetainedMarket:
    """Serve one capture's retained market bytes, so certify() can re-derive mechanical resolutions."""

    def __init__(self, directory, report_value):
        self.directory = Path(directory)
        self.sources = {source["url"]: (key, source["sha256"]) for key, source in report_value["marketSources"].items()}
        pinned = report_value.get("consultedGroupNames")
        if not isinstance(pinned, dict):
            raise ValueError("Mechanical resolutions need a capture with pinned consulted group names")
        self.groups = [{"groupId": int(group_id), "name": name, "categoryId": CATEGORY} for group_id, name in pinned.items()]

    def fetch(self, url, limit=None):
        if url not in self.sources:
            raise ValueError(f"Capture does not retain {url}; mechanical resolutions cannot be re-derived")
        key, expected = self.sources[url]
        raw = (self.directory / f"{key}.json").read_bytes()
        if digest(raw) != expected:
            raise ValueError(f"Retained market bytes changed: {key}")
        return raw

    def products(self, group_id, *, unnumbered=False):
        return numbered_products(*(self.fetch(f"{BASE}/{group_id}/{resource}") for resource in ("products", "prices")),
                                 group_id, unnumbered=unnumbered)


def report(root, set_id, group_id, fetch=read_http, *, revision=None, consulted=None):
    capture = capture_directory(root, set_id, revision if revision is not None else FIRST_REVISION)
    coverage = read_json(root / SNAPSHOT / "finish-coverage.json")
    legacy = root / EVIDENCE / f"{set_id}.json"
    if capture.exists() or (revision is None and (legacy.exists() or set_id in coverage["sets"])):
        raise ValueError("Preserve the existing capture and choose a new --revision")
    if type(group_id) is not int or group_id < 1:
        raise ValueError("A positive Pokémon TCGplayer group ID is required")
    cards, sources, name, evidence = current_inputs(root, set_id, minimum_table(ledger(), set()), group_id=group_id)
    evidence.require_signed_review_closed()
    require_audited_minimum_projection(root, cards, evidence, already_certified=set_id in coverage["sets"])
    group_url = f"https://tcgcsv.com/tcgplayer/3/{group_id}"
    urls = {resource: f"{group_url}/{resource}" for resource in ("products", "prices")}
    subsets = subset_groups(root, set_id)
    for subset in subsets:
        urls.update({f"subset-{subset['groupID']}-{resource}": f"https://tcgcsv.com/tcgplayer/3/{subset['groupID']}/{resource}"
                     for resource in ("products", "prices")})
    pinned_groups = None
    if consulted is not None:
        retained = {group_id, *(subset["groupID"] for subset in subsets)}
        for consulted_id in sorted(set(consulted) - retained):
            urls.update({f"consulted-{consulted_id}-{resource}": f"{BASE}/{consulted_id}/{resource}"
                         for resource in ("products", "prices")})
    marker = fetch(MARKER, 1024).decode().strip()
    if consulted is not None:
        groups = json.loads(fetch(f"{BASE}/groups"))
        if groups.get("success") is not True or groups.get("errors"):
            raise ValueError("Could not verify the consulted marketplace groups")
        names = {group["groupId"]: group["name"] for group in groups["results"]}
        wanted = convention_group_ids(root) | set(consulted) | {group_id}
        pinned_groups = {str(gid): names[gid] for gid in sorted(wanted) if gid in names}
    if evidence.delta_species_scope or evidence.ecard_holo_scope or evidence.market_title_labels or subsets:
        groups = json.loads(fetch(f"{BASE}/groups"))
        if groups.get("success") is not True or groups.get("errors"):
            raise ValueError("Could not verify the reviewed marketplace group")
        if evidence.delta_species_scope:
            require_delta_species_group(groups["results"], evidence.delta_species_scope)
        if evidence.ecard_holo_scope:
            require_ecard_holo_group(groups["results"], evidence.ecard_holo_scope)
        if evidence.market_title_labels:
            require_market_title_label_group(groups["results"], evidence.market_title_labels)
        require_subset_group_names(groups["results"], subsets)
    raw = {resource: fetch(url) for resource, url in urls.items()}
    if not marker or marker != fetch(MARKER, 1024).decode().strip():
        raise ValueError("TCGCSV changed builds during capture")
    products = numbered_products(raw["products"], raw["prices"], group_id, unnumbered=True)
    scope = product_scope(root, set_id)
    if scope:
        if scope["groupID"] != group_id:
            raise ValueError(f"{set_id} has a reviewed product subset in group {scope['groupID']}")
        products = scoped_products(products, scope["productIDs"], set_id)
    for subset in subsets:
        key = f"subset-{subset['groupID']}"
        products = with_subset_products(
            products, numbered_products(raw[f"{key}-products"], raw[f"{key}-prices"], subset["groupID"]),
            subset["numberPrefix"], subset["groupID"])
    comparison = compare_current(cards, products, evidence)
    result = {"schemaVersion": REPORT_VERSION, "captureRevision": capture.name,
              "setID": set_id, "setName": name, "tcgplayerGroupID": group_id,
              "standard": STANDARD, "capturedAt": stamp(), "sourceBuild": marker, "checklistSources": sources,
              "finishEvidenceSHA256": evidence.sha256,
              "marketSources": {key: {"url": urls[key], "sha256": digest(value)} for key, value in raw.items()},
              "cards": comparison}
    if scope:
        result["tcgplayerProductScope"] = scope["productIDs"]
    if subsets:
        result["tcgplayerSubsetGroups"] = [{"groupID": subset["groupID"], "numberPrefix": subset["numberPrefix"]}
                                           for subset in subsets]
    if pinned_groups is not None:
        result["consultedGroupNames"] = pinned_groups
    receipt = {"comparisonSHA256": digest(packed(result))}
    report_value = {**result, "resolutions": {}}
    capture.parent.mkdir(parents=True, exist_ok=True)
    # Publish all files together. Concurrent recaptures of the same revision
    # cannot replace a populated directory.
    with tempfile.TemporaryDirectory(prefix=".capture-", dir=capture.parent) as temp:
        stage = Path(temp) / "capture"
        archived = stage / "checklist"
        signed_document = signed_only_document(root / SNAPSHOT, set_id)
        for resource in ((SIGNED_CHECKLIST,) if signed_document else ("manifest.json", *sources)):
            dest = archived / resource
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(packed(signed_document) if signed_document else (root / SNAPSHOT / resource).read_bytes())
        _, archived_sources, _ = checklist(root, set_id, snapshot=archived)
        if archived_sources != sources:
            raise ValueError("Bundled checklist changed during capture")
        for resource, data in raw.items():
            (stage / f"{resource}.json").write_bytes(data)
        write_json(stage / "receipt.json", receipt)
        write_json(stage / "report.json", report_value)
        stage.rename(capture)
    return report_value


def require_mechanical_resolutions(root, set_id, capture, report_value, group_id):
    """Re-derive every convention-generated resolution from the retained capture alone.

    A resolution that names conventions must equal what those conventions produce
    today from the captured bytes. Manual resolutions (no conventions) keep their
    cited review path.
    """
    mechanical = {card_id: resolution for card_id, resolution in report_value["resolutions"].items()
                  if isinstance(resolution, dict) and "conventions" in resolution}
    if not mechanical:
        return
    rules = Conventions(root, RetainedMarket(capture, report_value), read_json(root / SNAPSHOT / "manifest.json"))
    official_count = checklist_entries(root / SNAPSHOT, set_id)[0].get("officialCount")
    for card_id, resolution in sorted(mechanical.items()):
        row = report_value["cards"][card_id]
        if card_id.startswith("market:"):
            expected = rules.remap_market_resolution(set_id, card_id, row, group_id)
        else:
            expected, _, _ = rules.reconcile(set_id, card_id, official_count, row, group_id)
        if expected != resolution:
            raise ValueError(f"{card_id} resolution does not re-derive from its conventions and retained capture")


def cited(root, resolution):
    if not isinstance(resolution, dict):
        return False
    citation, reason = resolution.get("citation"), resolution.get("reason")
    if not isinstance(citation, str) or not citation.strip() or not isinstance(reason, str) or not reason.strip():
        return False
    citation = citation.strip()
    url = urlsplit(citation)
    if url.scheme in ("http", "https"):
        return bool(url.netloc)
    path = (root / citation).resolve()
    return path.is_relative_to(root.resolve()) and path.is_file()


def require_ledger_supersession(root, card_id, finishes, resolution, evidence):
    omitted = {
        (source, finish)
        for source, entries in (("finish-minimums", evidence.minimums), ("legacy-finish-evidence", evidence.historical))
        for finish in entries.get(card_id, {}).get("minimum", [])
        if finish not in finishes
    }
    supersedes = resolution.get("supersedes", []) if resolution is not None else []
    if not isinstance(supersedes, list):
        raise ValueError(f"{card_id} needs a list of superseded ledger finishes")
    for item in supersedes:
        if (not cited(root, item) or not isinstance(item.get("source"), str)
                or not isinstance(item.get("finish"), str)
                or (item["source"], item["finish"]) not in omitted):
            raise ValueError(f"{card_id} has a supersession without matching omitted evidence and citation")
        omitted.remove((item["source"], item["finish"]))
    if omitted:
        details = ", ".join(f"{source}/{finish}" for source, finish in sorted(omitted))
        raise ValueError(f"{card_id} omits reviewed ledger finishes without supersession: {details}")


BASIC_ENERGY = re.compile(r"(Grass|Fire|Water|Lightning|Psychic|Fighting|Darkness|Metal|Fairy) Energy")


def reviewed_basic_energy_ids(root, set_id, cards):
    """Checklist cards that a reviewed unnumbered Energy family lists as the same basic Energy.

    The provider numbers some unnumbered basic Energy as set cards (Sun & Moon 164-172). The
    collector convention keeps reviewed unnumbered Energy outside the numbered certificate, so
    these leave the comparison. Any other overlap is a numbering mistake that certify() refuses.
    """
    path = root / SNAPSHOT / "reviewed-unnumbered-energy.json"
    if not path.is_file():
        return set()
    return {card["providerID"] for family in read_json(path)["families"] if family["providerSetID"] == set_id
            for card in family["cards"]
            if card["providerID"] in cards and card.get("finishProducts")
            and BASIC_ENERGY.fullmatch(card["name"]) and cards[card["providerID"]]["name"] == card["name"]}


def unnumbered_energy_ids(root, set_id):
    path = root / SNAPSHOT / "reviewed-unnumbered-energy.json"
    if not path.is_file():
        return set()
    return {card["providerID"] for family in read_json(path)["families"]
            if family["providerSetID"] == set_id for card in family["cards"]}


def reviewed_object_mismatches(root, sets):
    """Cards the app reviews by hand whose certificate disagrees: a PokemonReviewedPhysicalObjects card whose
    certificate lists other finishes, or a PokemonReviewedParallelCatalog card whose certificate omits the
    reviewed parallel (a blister-exclusive Cosmos Holo).

    The app shows a certificate before its own reviewed lists, so a certificate that disagrees would hide a
    real physical object (the Peelable Ditto Bidoof). Only certified sets are compared.
    """
    path = root / REVIEWED_OBJECTS
    if not path.is_file():
        return []
    document = read_json(path)
    cards = document.get("cards")
    if (document.get("schemaVersion") != 1 or not isinstance(cards, dict)
            or not all(isinstance(finishes, list) and finishes and len(set(finishes)) == len(finishes)
                       for finishes in cards.values())):
        raise ValueError("Unsupported reviewed physical objects")
    parallels = document.get("parallels", {})
    if (not isinstance(parallels, dict)
            or not all(isinstance(entry, dict) and isinstance(entry.get("finish"), str) and entry["finish"]
                       and type(entry.get("productId")) is int for entry in parallels.values())):
        raise ValueError("Unsupported reviewed physical objects")

    def certified(card_id):
        return next((certificate["cards"][card_id] for set_id, certificate in sets.items()
                     if card_id.startswith(set_id + "-") and card_id in certificate["cards"]), None)

    return sorted({card_id for card_id, finishes in cards.items()
                   if (found := certified(card_id)) is not None and found != sorted(finishes)}
                  | {card_id for card_id, entry in parallels.items()
                     if (found := certified(card_id)) is not None and entry["finish"] not in found})


def require_reviewed_objects(root, sets):
    if mismatches := reviewed_object_mismatches(root, sets):
        raise ValueError(f"Certificates disagree with the app's reviewed physical objects: {', '.join(mismatches)}")


def certify(root, set_id, *, revision=FIRST_REVISION):
    capture = capture_directory(root, set_id, revision)
    report_path = capture / "report.json"
    if not report_path.is_file():
        raise ValueError("Generate a bound report with report --revision before certifying this capture")
    report_value = read_json(report_path)
    group_id = report_value["tcgplayerGroupID"]
    if (report_value["schemaVersion"] != REPORT_VERSION or report_value["setID"] != set_id
            or report_value.get("captureRevision") != revision or type(group_id) is not int or group_id < 1):
        raise ValueError("Evidence does not identify this capture revision")
    verify_receipt(capture / "receipt.json", report_value)
    print_runs = {entry["set"].get("catalogID", {}).get("pokemonPrintRun")
                  for entry in checklist_entries(root / SNAPSHOT, set_id)}
    if len(print_runs) > 1:
        raise ValueError(f"{set_id} has multiple print runs. Schema 1 certificates are keyed by provider card ID.")
    if unapproved_artwork(root, set_id, group_id):
        raise ValueError(f"{set_id} has reviewed artwork printings outside the captured checklist.")
    # Reviewed unnumbered Energy (collector convention, see
    # docs/research/pokemon-finish-coverage/collector-conventions.md) is its own
    # printing keyed by a TCGplayer product ID. It stays outside the numbered
    # certificate and keeps its reviewed finishes as a projection, so it no
    # longer blocks the set. It must never enter the certificate itself.
    reviewed_energy_ids = unnumbered_energy_ids(root, set_id)
    audited = ledger()
    cards, sources, _, evidence = current_inputs(root, set_id, minimum_table(audited, set()), group_id=group_id)
    if reviewed_energy_ids & set(cards):
        raise ValueError(f"{set_id} certificate would include reviewed unnumbered Energy")
    if report_value["checklistSources"] != sources:
        raise ValueError("Evidence does not match the bundled set and checklist bytes")
    if report_value.get("finishEvidenceSHA256") != evidence.sha256:
        raise ValueError("Finish evidence changed. Capture a new --revision and review its comparison.")
    evidence.require_signed_review_closed()
    _, archived_sources, _ = checklist(root, set_id, snapshot=capture / "checklist")
    if archived_sources != sources:
        raise ValueError("Retained checklist bytes differ from the capture")
    reviewed_subsets = [{"groupID": subset["groupID"], "numberPrefix": subset["numberPrefix"]}
                        for subset in subset_groups(root, set_id)]
    if report_value.get("tcgplayerSubsetGroups", []) != reviewed_subsets:
        raise ValueError("Evidence subset groups differ from the reviewed group links")
    products = retained_market(report_value, capture, versioned=True)
    reviewed = report_value["cards"]
    resolutions = report_value["resolutions"]
    if set(cards) != {card_id for card_id in reviewed if not card_id.startswith("market:")}:
        raise ValueError("Evidence must include every checklist card")
    if resolutions.keys() - reviewed.keys():
        raise ValueError("A resolution references a card absent from the report")
    if reviewed != compare_current(cards, products, evidence):
        raise ValueError("Comparison rules changed. Capture a new --revision and review its comparison.")
    require_mechanical_resolutions(root, set_id, capture, report_value, group_id)
    coverage_path = root / SNAPSHOT / "finish-coverage.json"
    coverage = read_json(coverage_path)
    if coverage["schemaVersion"] != 1:
        raise ValueError("Unsupported finish coverage schema")
    require_audited_minimum_projection(root, cards, evidence, already_certified=set_id in coverage["sets"])
    minimums_path = root / SNAPSHOT / "finish-minimums.json"
    certified, pending = {}, []
    for card_id, item in reviewed.items():
        resolution = resolutions.get(card_id)
        if card_id.startswith("market:"):
            if not resolution or not cited(root, resolution) or resolution.get("exclude") is not True:
                pending.append(card_id)
            continue
        required = item["required"]
        if resolution is not None and cited(root, resolution):
            finishes = resolution.get("finishes")
        elif (resolution is None and item["status"] == "agree" and item["market"] == required
              and not item["normalNeedsReview"]):
            finishes = required
        else:
            finishes = None
        if (not isinstance(finishes, list) or not finishes
                or not all(isinstance(value, str) and value and value == value.strip() for value in finishes)
                or len(set(finishes)) != len(finishes)):
            pending.append(card_id)
            continue
        finish_ids = set(finishes)
        if unsupported := finish_ids - evidence.vocabulary:
            raise ValueError(f"{card_id} has unsupported standard Pokémon finishes: {', '.join(sorted(unsupported))}")
        if omitted := signed_standard_finishes(evidence.signed.get(card_id, [])) - finish_ids:
            raise ValueError(f"{card_id} omits signed standard finishes: {', '.join(sorted(omitted))}")
        if item["normalNeedsReview"]:
            decision = "include" if "normal" in finish_ids else "exclude"
            if resolution is None or resolution.get("normalReview") != decision:
                raise ValueError(f"{card_id} needs a cited Normal review decision of {decision}")
        require_ledger_supersession(root, card_id, finish_ids, resolution, evidence)
        certified[card_id] = sorted(finishes)
    if pending:
        raise ValueError(f"{len(pending)} unresolved cards: {', '.join(pending[:12])}")
    require_reviewed_objects(root, {set_id: {"cards": certified}})
    new_set = {"tcgplayerGroupID": group_id, "evidence": report_path.relative_to(root).as_posix(), "cards": certified}
    if reviewed_subsets:
        new_set["tcgplayerSubsetGroups"] = reviewed_subsets
    # Record how each certificate differs from the bundled checklist slots, so the
    # app's consistency test can check every difference against this evidence.
    if changes := slot_changes(root / SNAPSHOT, set_id, cards, certified):
        new_set["slotChanges"] = changes
    previous = coverage["sets"].get(set_id, {})
    reviewed_at = previous.get("reviewedAt") if all(previous.get(key) == value for key, value in new_set.items()) else None
    coverage["sets"][set_id] = {**new_set, "reviewedAt": reviewed_at or stamp()[:10]}
    certified_ids = {card_id for entry in coverage["sets"].values() for card_id in entry["cards"]}
    table = minimum_table(audited, certified_ids)
    write_json(coverage_path, coverage)
    write_json(minimums_path, table)
    return len(certified)


class SnapshotMarket:
    """Serve one completed TCGCSV Pokémon capture as hash-verified bytes, offline."""

    def __init__(self, directory):
        directory = Path(directory)
        if not (directory / "captures.json").is_file():
            completed = sorted(path.parent for path in directory.glob("*/captures.json")
                               if read_json(path).get("complete") is True)
            if len(completed) != 1:
                raise ValueError("Pass one completed Pokémon TCGCSV capture directory")
            directory = completed[0]
        self.directory = directory
        self.snapshot = TCGCSVSnapshot(directory, USER_AGENT, DELAY, offline=True, category_id=CATEGORY)
        if self.snapshot.manifest.get("complete") is not True:
            raise ValueError("Expected a completed Pokémon TCGCSV capture")
        self.build = self.snapshot.upstream_build
        self.groups = groups_in(self.snapshot)

    def fetch(self, url, limit=None):
        if url == MARKER:
            return self.build.encode()
        self.snapshot.fetch_json(url)
        record = self.snapshot.manifest["captures"][url]
        raw = (self.directory / record["rawFile"]).read_bytes()
        if digest(raw) != record["payloadSHA256"]:
            raise ValueError(f"Retained response bytes changed: {record['rawFile']}")
        return raw

    def products(self, group_id, *, unnumbered=False):
        return numbered_products(*(self.fetch(f"{BASE}/{group_id}/{resource}") for resource in ("products", "prices")),
                                 group_id, unnumbered=unnumbered)


def group_links(groups, entries, reviewed=None):
    """Set ↔ group links: the audit's PROMO_SETS plus exact group-name or code matches.

    A reviewed link (publisher/pokemon-finish-coverage-groups.json) replaces the
    automatic result for its set only. It must name an existing group exactly,
    and no group may be reviewed for two sets.
    """
    inventory = {"sets": [{"id": entry["providerID"], "name": entry["set"]["name"], "code": entry["set"].get("code") or ""}
                          for entry in entries]}
    links = defaultdict(set)
    for group in groups:
        for set_id in allowed_sets(group, inventory):
            links[set_id].add(group["groupId"])
    names = {group["groupId"]: group["name"] for group in groups}
    set_ids = {entry["providerID"] for entry in entries}
    seen_sets, seen_groups = set(), set()
    for link in (reviewed or {}).get("links", []):
        set_id, group_id = link["setID"], link["groupID"]
        if (set_id in seen_sets or group_id in seen_groups or set_id not in set_ids
                or not isinstance(link.get("reason"), str) or not link["reason"].strip()):
            raise ValueError(f"Invalid or duplicate reviewed group link for {set_id}")
        if names.get(group_id) != link["groupName"]:
            raise ValueError(f"Reviewed group {group_id} for {set_id} is no longer named {link['groupName']!r}")
        seen_sets.add(set_id)
        seen_groups.add(group_id)
        links[set_id] = {group_id}
    for subset in (reviewed or {}).get("productSubsets", []):
        set_id, group_id = subset["setID"], subset["groupID"]
        if set_id in seen_sets or set_id not in set_ids or group_id in seen_groups:
            raise ValueError(f"Invalid or duplicate reviewed product subset for {set_id}")
        if names.get(group_id) != subset["groupName"]:
            raise ValueError(f"Reviewed group {group_id} for {set_id} is no longer named {subset['groupName']!r}")
        seen_sets.add(set_id)
        links[set_id] = {group_id}
    return links


def slot_variants(snapshot, entries):
    result = defaultdict(set)
    for entry in entries:
        for slot in read_json(snapshot / entry["resource"]):
            variant = slot.get("masterSetVariant")
            # A slot without a variant can never equal a certificate.
            result[slot["providerID"]].add(variant["id"] if variant else "")
    return result


def slot_changes(snapshot, set_id, cards, certified):
    """Per card: aggregate placeholders removed by the checklist reader, then
    finishes the certificate adds to or removes from the remaining slots."""
    signed_only = not bundled_entries(snapshot, set_id)
    raw = ({card_id: set(card["checklist"]) for card_id, card in cards.items()} if signed_only
           else slot_variants(snapshot, checklist_entries(snapshot, set_id)))
    changes = {}
    for card_id, finishes in sorted(certified.items()):
        slots, base, finishes = raw.get(card_id, set()), set(cards[card_id]["checklist"]), set(finishes)
        change = {key: sorted(values) for key, values in (
            ("aggregate", slots - base), ("added", finishes - base), ("removed", base - finishes)) if values}
        if change:
            changes[card_id] = change
    return changes


STANDARD_FINISHES = {"normal", "holo", "reverse"}
# A set-level blocker that makes a per-card comparison meaningless.
STRUCTURAL_BLOCKERS = {"noMarketGroup", "ambiguousMarketGroup", "multiplePrintRuns"}


def card_reason(card_id, row, market=None, required=None):
    """One reason code per pending comparison row, refined from compare()'s status."""
    if card_id.startswith("market:"):
        product_ids = [product["productId"] for product in row["products"]]
        return "unmatchedMarketProduct", f"Market product {product_ids} matches no checklist card"
    if row["normalNeedsReview"] or row.get("signedNormalNeedsReview"):
        return "normalNeedsReview", "Historical or signed Normal is flagged for review"
    if not row["products"]:
        return "unmatchedMarket", f"No market product matches {row['name']} #{row['number']}"
    market = set(row["market"] if market is None else market)
    required = set(row["required"] if required is None else required)
    if market == required:
        return None, ""
    missing, extra = sorted(required - market), sorted(market - required)
    detail = f"Required {sorted(required)}; market lanes {sorted(market)}"
    if extra and not missing:
        return "marketExtraLane", detail
    if missing and not extra:
        return ("standardFinishNotListed" if set(missing) <= STANDARD_FINISHES else "parallelFinishNotListed"), detail
    return "finishConflict", detail


class Conventions:
    """Reviewed collector conventions (publisher/pokemon-finish-conventions.json).

    Each convention turns retained market evidence into a cited resolution. It
    never closes a card on its own: certify() re-checks the resolution with
    its unchanged gates, and the certificate records every slot difference.
    """

    PATH = CONVENTIONS
    PACK_PATTERNS = {"pokeBall", "masterBall", "duskBall", "friendBall", "quickBall", "loveBall",
                     "energy", "team-rocket", "tinsel"}

    def __init__(self, root, market, manifest):
        self.root = root
        path = root / self.PATH
        document = read_json(path) if path.is_file() else {"schemaVersion": 1}
        if document.get("schemaVersion") != 1:
            raise ValueError("Unsupported finish conventions")
        self.market = market
        self.appearances = document.get("appearances", [])
        self.reverse_lane = document.get("reverseLane")
        self.stamped_reverse = document.get("setLogoReverseHolo")
        self.energy_reverse = document.get("energyReverseHolo")
        self.aliases = document.get("treatmentAliases")
        self.normal_placeholder = document.get("historicalNormalPlaceholder")
        self.audited_placeholder = document.get("auditedNormalPlaceholder")
        self.holo_placeholder = document.get("holoNormalPlaceholder")
        # Holo Rares whose checklist has only Normal: add the sold holo, keep Normal for review.
        self.holo_rare_parallel = document.get("holoRareParallel")
        # Positive evidence that a card is printed only holo, required before any Normal slot is removed.
        self.holo_only = document.get("holoOnlyEvidence")
        # Reviewed stamp and side-print bindings: a stamped finish sold in another TCGplayer group.
        # Reviewed products proving a flagged Normal exists (for example a theme deck print in Deck Exclusives).
        self.normal_printings = document.get("reviewedNormalPrintings")
        # Reviewed holo rares with no non-holo print in the set's variant list or any deck or kit list.
        self.reviewed_holo_only = document.get("reviewedHoloOnly")
        self.checklist_removals = document.get("reviewedChecklistRemovals")
        self.snowflake_finishes = document.get("reviewedSnowflakeFinishes")
        self.lane_mislabels = document.get("reviewedMarketLaneMislabels")
        # Reviewed lanes on a card's own products whose printing has another finish, with the checklist slot
        # that is that printing (Call of Legends Energy sold as Holofoil is Reverse Holofoil).
        self.lane_finishes = document.get("reviewedLaneFinishes")
        # Real printings TCGplayer does not price (a World Championships deck card, a staff promo, a vintage
        # reverse no product lists): certified from high-confidence cited research, a stamped one optionally
        # replacing the checklist slot it is. A standard finish never replaces a slot; with productId and
        # groupID it also needs that exact product listed with no price lane (a Battle Box Non-Holo).
        self.unpriced_finishes = document.get("reviewedUnpricedFinishes")
        for card_id, entries in ((self.unpriced_finishes or {}).get("cards") or {}).items():
            for entry in entries:
                standard = entry.get("finish") in STANDARD_FINISHES
                if (entry.get("confidence") != "high" or not entry.get("evidence") or not entry.get("source")
                        or not entry.get("finish") or (standard and "replacesSlot" in entry)
                        or ("productId" in entry) != ("groupID" in entry)
                        or ("productId" in entry and (not standard or type(entry["productId"]) is not int
                                                      or type(entry["groupID"]) is not int))
                        or entry.get("replacesSlot") == entry["finish"]):
                    raise ValueError(f"Invalid reviewed unpriced finish: {card_id} {entry.get('finish')}")
        # Printings the checklist leaves out (a World Championships deck card filed under the card it reprints,
        # a standard finish the card's own product sells): added only from high-confidence cited research, and
        # only while the market proves the printing (the named product's closed binding, or a sold lane).
        self.slot_additions = document.get("reviewedSlotAdditions")
        for card_id, entries in ((self.slot_additions or {}).get("cards") or {}).items():
            for entry in entries:
                if (entry.get("confidence") != "high" or not entry.get("evidence") or not entry.get("source")
                        or not entry.get("finish") or ("productId" in entry and type(entry["productId"]) is not int)
                        or ("productId" not in entry and entry["finish"] not in STANDARD_FINISHES)):
                    raise ValueError(f"Invalid reviewed slot addition: {card_id} {entry.get('finish')}")
        # A mislabelled lane other than Normal needs high-confidence cited research that the printing never existed.
        for card_id, entry in ((self.lane_mislabels or {}).get("cards") or {}).items():
            lane = entry.get("lane", "Normal")
            if lane not in LANE_NAMES or (lane != "Normal" and (entry.get("confidence") != "high"
                                                                or not entry.get("source"))):
                raise ValueError(f"Invalid reviewed market lane mislabel: {card_id} {lane}")
        # Owner-approved slot corrections (publisher/pokemon/reviewed-finish-corrections.json): a checklist slot
        # whose finish or stamp is wrong is replaced by the corrected slot that a closed binding proves.
        self.finish_correction_rule = document.get("reviewedFinishCorrections")
        # Sets whose every regular card (Skyridge: secret rares too) was printed reverse holo, per a cited source.
        self.documented_reverse = document.get("documentedSetReverse")
        self.finish_corrections = self.read_finish_corrections(root, self.finish_correction_rule)
        self.stamp_rule = document.get("stampSidePrintBindings")
        self.stamp_bindings = self.read_stamp_bindings(root, self.stamp_rule)
        self.number_remaps = {}
        for remap in document.get("numberRemaps", []):
            self.number_remaps[remap["setID"]] = remap
        for convention in [*self.appearances, self.reverse_lane, self.stamped_reverse, self.energy_reverse, self.aliases,
                           self.normal_placeholder, self.audited_placeholder, self.holo_placeholder, self.holo_only,
                           self.holo_rare_parallel, self.reviewed_holo_only, self.stamp_rule, self.normal_printings,
                           self.checklist_removals, self.snowflake_finishes, self.lane_mislabels, self.lane_finishes,
                           self.unpriced_finishes, self.slot_additions, self.finish_correction_rule,
                           self.documented_reverse,
                           *self.number_remaps.values()]:
            if convention is not None and (not convention.get("decision") or not convention.get("sources")):
                raise ValueError(f"Convention {convention.get('id')} needs a decision and sources")
        names = {group["groupId"]: group["name"] for group in market.groups}
        self.products, self.prices, self.rarity_tables = {}, {}, {}
        # Market groups read while reconciling one set; report() retains their bytes so
        # certify() can re-derive every mechanical resolution from the capture alone.
        self.consulted = set()
        for rule in self.appearances:
            if not rule.get("titleQualifiers") or not rule.get("finishes"):
                raise ValueError(f"Appearance rule {rule.get('id')} needs qualifiers and finish lanes")
            for group in rule["groups"]:
                if names.get(group["groupID"]) != group["groupName"]:
                    raise ValueError(f"Appearance group {group['groupID']} is no longer named {group['groupName']!r}")
        if self.holo_only is not None:
            if not self.holo_only.get("rarities") or not isinstance(self.holo_only.get("secondaryGroups"), list):
                raise ValueError("holo-only-evidence needs rarities and secondary groups")
            for group in self.holo_only["secondaryGroups"]:
                if names.get(group["groupID"]) != group["groupName"]:
                    raise ValueError(f"Secondary group {group['groupID']} is no longer named {group['groupName']!r}")
        # (name, number, official count) → sets, so a shared denominator cannot claim the wrong set.
        self.identities = defaultdict(set)
        self.set_names = {}
        for entry in manifest["entries"]:
            count = entry.get("officialCount")
            self.set_names[entry["providerID"]] = entry["set"]["name"]
            for slot in read_json(root / SNAPSHOT / entry["resource"]):
                self.identities[name_key(slot["name"]), local_number(slot["collectorNumber"]), count].add(entry["providerID"])

    def group_products(self, group_id):
        self.consulted.add(group_id)
        if group_id not in self.products:
            self.products[group_id] = self.market.products(group_id)
        return self.products[group_id]

    @staticmethod
    def read_stamp_bindings(root, rule):
        """(card ID, finish) → closed binding from the reviewed stamp bindings file, or {} without the rule."""
        if rule is None:
            return {}
        document = read_json(root / rule["bindingsFile"])
        if document.get("schemaVersion") != 1 or not isinstance(document.get("bindings"), list):
            raise ValueError("Unsupported Pokémon stamp bindings")
        bindings = {}
        for row in document["bindings"]:
            key = row["cardID"], row["variantID"]
            if (key in bindings or type(row["groupId"]) is not int or type(row["productId"]) is not int
                    or row["lane"] not in LANE_NAMES or not row["matchedTitle"]):
                raise ValueError(f"Invalid or duplicate stamp binding: {key}")
            bindings[key] = row
        return bindings

    @staticmethod
    def read_finish_corrections(root, rule):
        """card ID → approved corrections, each naming the wrong slot, the corrected slot and its product."""
        if rule is None:
            return {}
        document = read_json(root / rule["correctionsFile"])
        if document.get("version") != 1 or not isinstance(document.get("entries"), list):
            raise ValueError("Unsupported Pokémon finish corrections")
        corrections = defaultdict(list)
        for entry in document["entries"]:
            if (not entry.get("slot") or not entry.get("correctedVariantID") or entry["slot"] == entry["correctedVariantID"]
                    or type(entry.get("groupId")) is not int or type(entry.get("productId")) is not int
                    or not entry.get("sources")
                    or any(entry["slot"] == other["slot"] for other in corrections[entry["cardID"]])):
                raise ValueError(f"Invalid or duplicate finish correction: {entry.get('cardID')} {entry.get('slot')}")
            corrections[entry["cardID"]].append(entry)
        return dict(corrections)

    def finish_correction(self, card_id, row, market, finishes):
        """(wrong slot, corrected slot, binding) pairs an approved correction proves on the retained capture.

        The wrong slot must be listed, unsold and named by no audited, legacy or signed minimum; the corrected
        slot needs a closed binding to the correction's own product (a standard finish through the standard
        binding route, so its lane must be that finish's lane)."""
        proven = []
        for entry in self.finish_corrections.get(card_id, []):
            old, new = entry["slot"], entry["correctedVariantID"]
            if (old not in finishes or old in market
                    or any(old in row.get(key, []) for key in ("minimum", "legacyMinimum", "signedStandardFinishes"))):
                continue
            binding = (self.standard_binding(card_id, new) if new in STANDARD_FINISHES
                       else self.stamp_binding(card_id, new))
            if binding and binding["productId"] == entry["productId"] and binding["groupId"] == entry["groupId"]:
                proven.append((old, new, binding))
        return proven

    def normal_printing(self, card_id):
        """The reviewed product proving this card's Normal printing, if the retained capture still sells it:
        a reviewed Normal printing, else a closed deck-source binding from the stamp pass."""
        rule = self.normal_printings
        entry = (rule or {}).get("cards", {}).get(card_id)
        if entry is None:
            binding = self.standard_binding(card_id, "normal")
            return binding and {"convention": self.stamp_rule["id"], "productId": binding["productId"],
                                "groupID": binding["groupId"], "title": binding["matchedTitle"],
                                "ruleID": binding["ruleID"]}
        for products in self.group_products(entry["groupID"]).values():
            for product in products:
                if (product["productId"] == entry["productId"] and product["name"] == entry["title"]
                        and "Normal" in product["subtypes"]):
                    return {**entry, "convention": rule["id"]}
        return None

    def standard_binding(self, card_id, finish):
        """A closed stamp-pass binding proving a standard finish on another product (a theme-deck Normal in
        Deck Exclusives, a Yellow A alternate in Alternate Art Promos), only when the binding's lane is that
        finish's lane and the retained capture still sells it under the reviewed title."""
        binding = self.stamp_bindings.get((card_id, finish))
        if binding is None or finish not in STANDARD_FINISHES or LANES.get(binding["lane"].lower()) != finish:
            return None
        for products in self.group_products(binding["groupId"]).values():
            for product in products:
                if (product["productId"] == binding["productId"] and product["name"] == binding["matchedTitle"]
                        and binding["lane"] in product["subtypes"]):
                    return binding
        return None

    def stamp_binding(self, card_id, finish):
        """(binding, product ID) when the reviewed binding's product sells its lane in the retained capture."""
        binding = self.stamp_bindings.get((card_id, finish))
        if binding is None or finish in STANDARD_FINISHES:
            return None
        for products in self.group_products(binding["groupId"]).values():
            for product in products:
                if (product["productId"] == binding["productId"] and product["name"] == binding["matchedTitle"]
                        and binding["lane"] in product["subtypes"]):
                    return binding
        return None

    def snowflake_replacement(self, card_id, row, official_count, market, finishes):
        rule = self.snowflake_finishes
        entry = (rule or {}).get("cards", {}).get(card_id)
        if entry is None:
            return None
        old = entry["remove"]
        finish = "pokemonStamp|cosmos|snowflake|"
        if (old not in finishes or old not in row["checklist"] or old in market
                or any(old in row.get(key, []) for key in ("minimum", "legacyMinimum", "signedStandardFinishes"))
                or not official_count
                or tuple(map(local_number, entry["number"].split("/"))) != (local_number(row["number"]), str(official_count))):
            return None
        binding = self.stamp_binding(card_id, finish)
        if (not binding or binding["groupId"] != 2374 or binding["ruleID"] != "R9"
                or binding["lane"] != "Holofoil" or binding["productId"] != entry["productId"]):
            return None
        if not any(product["productId"] == entry["productId"] and product["number"] == entry["number"]
                   and product["subtypes"] == ["Holofoil"]
                   for product in self.group_products(2374).get(local_number(row["number"]), [])):
            return None
        return old, finish, binding

    def _remap_source(self, remap):
        return self.group_products(remap["groupID"])

    def rarities(self, group_id):
        self.consulted.add(group_id)
        if group_id not in self.rarity_tables:
            rows = validate_response(self.market.fetch(f"{BASE}/{group_id}/products"), 3, group_id, "products")
            self.rarity_tables[group_id] = {
                row["productId"]: next((field["value"] for field in row["extendedData"] if field["name"] == "Rarity"), "")
                for row in rows}
        return self.rarity_tables[group_id]

    def deck_exclusive_non_holo(self, row, look_alikes=None, printed_total=None):
        """True when a reviewed secondary group (Deck Exclusives) lists a non-holo print at this number and name.

        A reviewed other-set look-alike is skipped only while its captured number still matches the
        recorded one and that number's printed total is not the card's own set total.
        """
        for secondary in self.holo_only["secondaryGroups"]:
            for product in self.group_products(secondary["groupID"]).get(local_number(row["number"]), []):
                recorded = (look_alikes or {}).get(str(product["productId"]))
                if (recorded is not None and printed_total and product.get("number") == recorded
                        and "/" in recorded and recorded.split("/")[1].lstrip("0") != str(printed_total).lstrip("0")):
                    continue
                stem = re.sub(r"\s*\([^)]*\)", "", product["name"].split(" - ")[0])
                held = [label.lower() for label in re.findall(r"\(([^)]*)\)", product["name"])]
                if (name_key(stem) == name_key(row["name"])
                        and not any("holo" in label and "non-holo" not in label for label in held)):
                    return True
        return False

    def reviewed_holo_only_proof(self, card_id, row):
        """A note for a reviewed holo-only card whose number, name and captured products still agree, or None."""
        rule = self.reviewed_holo_only
        entry = (rule or {}).get("cards", {}).get(card_id)
        if (entry is None or self.holo_only is None or local_number(row["number"]) != local_number(entry["number"])
                or name_key(row["name"]) != name_key(entry["name"]) or not row["products"]
                or any("Normal" in product["subtypes"] for product in row["products"])
                or self.deck_exclusive_non_holo(row, entry.get("otherSetLookAlikes"), entry.get("printedTotal"))):
            return None
        return (f"{rule['id']}: {entry['name']} {entry['number']} has no non-holo print in the set's variant list, "
                f"its deck and kit lists or {[g['groupName'] for g in self.holo_only['secondaryGroups']]}")

    def holo_only_proof(self, set_id, official_count, row, group):
        """A note proving the card is printed only holo, or None.

        Every one of the card's matched products must carry a reviewed holo-only TCGplayer
        rarity, and no reviewed secondary group (Deck Exclusives) may list a non-holo
        printing at the same number and name. Side-group printed totals are unreliable, so
        any such listing blocks the proof whatever its total. A market group that omits a
        Normal lane is never evidence on its own.
        """
        rule = self.holo_only
        if rule is None or not row["products"] or not official_count:
            return None
        rarity = dict(self.rarities(group))
        for subset in subset_groups(self.root, set_id):
            rarity.update(self.rarities(subset["groupID"]))
        found = {rarity.get(product["productId"], "") for product in row["products"]}
        if not found <= set(rule["rarities"]) or self.deck_exclusive_non_holo(row):
            return None
        return f"{rule['id']}: TCGplayer rarity {sorted(found)}; no {[g['groupName'] for g in rule['secondaryGroups']]} printing"

    @staticmethod
    def _remap_product_ids(spec):
        """A remapped card's products: one productId, or productIds when each finish is its own product."""
        return spec.get("productIds") or [spec["productId"]]

    def _remap_mapped_ids(self, remap):
        return {product_id for spec in remap["mapping"].values() for product_id in self._remap_product_ids(spec)}

    def unpriced_product_listed(self, entry):
        """True without a named product; with one, only while the capture lists it with no price lane."""
        if "productId" not in entry:
            return True
        listed = [product for products in self.group_products(entry["groupID"]).values() for product in products
                  if product["productId"] == entry["productId"]]
        return len(listed) == 1 and not listed[0]["subtypes"]

    def remap_market_resolution(self, set_id, card_id, row, group=None):
        """Exclude a market row whose products are all accounted for by a number remap, or claimed by
        another card's closed binding."""
        remap = self.number_remaps.get(set_id)
        if remap:
            mapped_ids = self._remap_mapped_ids(remap)
            if row.get("products") and all(p["productId"] in mapped_ids for p in row["products"]):
                return {"exclude": True, "citation": self.PATH.as_posix(), "conventions": [remap["id"]],
                        "reason": f"{remap['id']}: products mapped to checklist cards by reviewed number remap"}
        return self.claimed_market_resolution(row, group)

    def claimed_market_resolution(self, row, group):
        """Exclude a market row whose every product, under its listed title, has every lane it sells claimed
        by reviewed stamp-pass bindings to other checklist cards (a parallel sold inside another set's group)."""
        if group is None or not row.get("products"):
            return None
        claims = []
        for product in row["products"]:
            bindings = [binding for binding in self.stamp_bindings.values()
                        if binding["productId"] == product["productId"] and binding["groupId"] == group
                        and binding["matchedTitle"] == product["name"]]
            if not product["subtypes"] or not set(product["subtypes"]) <= {binding["lane"] for binding in bindings}:
                return None
            claims.extend(f"{binding['cardID']} {binding['variantID']}" for binding in bindings)
        rule = self.stamp_rule["id"]
        return {"exclude": True, "citation": self.PATH.as_posix(), "conventions": [rule],
                "reason": f"{rule}: products already bound to {', '.join(sorted(claims))}"}

    def lane_prices(self, group_id):
        self.consulted.add(group_id)
        if group_id not in self.prices:
            rows = validate_response(self.market.fetch(f"{BASE}/{group_id}/prices"), 3, group_id, "prices")
            self.prices[group_id] = {(row["productId"], row["subTypeName"]): row.get("marketPrice") for row in rows}
        return self.prices[group_id]

    def appearance(self, set_id, official_count, card, finish):
        """(rule, product IDs) proving `finish` from a cross-group listing, or None."""
        for rule in self.appearances:
            lanes = rule["finishes"].get(finish)
            if lanes is None:
                continue
            if self.identities.get((name_key(card["name"]), local_number(card["number"]), official_count)) != {set_id}:
                return None
            qualifiers = [value.replace("{setName}", self.set_names[set_id]) for value in rule["titleQualifiers"]]
            found = []
            for group in rule["groups"]:
                matches = [product for product in self.group_products(group["groupID"]).get(local_number(card["number"]), [])
                           if self.matches(qualifiers, lanes, card, official_count, product)]
                if len(matches) > 1:
                    return None
                found.extend(product["productId"] for product in matches)
            if found:
                return rule, sorted(found)
        return None

    @staticmethod
    def matches(qualifiers, lanes, card, official_count, product):
        name = product["name"]
        qualifier = next((value for value in qualifiers if name.endswith(f" ({value})")), None)
        if qualifier is None or "/" not in product["number"]:
            return False
        title = name.removesuffix(f" ({qualifier})")
        numerator, denominator = (part.strip() for part in product["number"].split("/", 1))
        if local_number(denominator) != str(official_count):
            return False
        # The title either repeats the full printed number or carries none.
        stem, separator, printed = title.rpartition(" - ")
        if separator and [local_number(part) for part in printed.split("/")] != [
                local_number(numerator), local_number(denominator)]:
            return False
        return (name_key(stem if separator else title) == name_key(card["name"])
                and local_number(numerator) == local_number(card["number"])
                and set(product["subtypes"]) == set(lanes))

    @staticmethod
    def set_logo_stamp(finish):
        parts = finish.split("|")
        return len(parts) == 4 and parts[0] == "pokemonStamp" and parts[2] == "set-logo" and not parts[3]

    def reconcile(self, set_id, card_id, official_count, row, group):
        """(resolution, effective market, effective required) for one comparison row."""
        market, required = set(row["market"]), set(row["required"])
        if row.get("signedNormalNeedsReview"):
            return None, market, required
        if not row["products"]:
            remap = self.number_remaps.get(set_id)
            if remap:
                spec = remap["mapping"].get(row["number"])
                if spec:
                    wanted = self._remap_product_ids(spec)
                    listed = {product["productId"]: product
                              for product in self._remap_source(remap).get(local_number(spec["marketNumber"]), [])}
                    if all(product_id in listed for product_id in wanted):
                        finishes = {LANES[name_key(subtype)] for product_id in wanted
                                    for subtype in listed[product_id]["subtypes"] if name_key(subtype) in LANES}
                        # A flagged Normal needs the remap's own reviewed decision; a missing
                        # Normal lane is never evidence on its own. The decision must agree with the lanes.
                        review = spec.get("normalReview")
                        reviewed = (review is None if not row.get("normalNeedsReview")
                                    else review == ("include" if "normal" in finishes else "exclude"))
                        if finishes == required and reviewed:
                            resolution = {"finishes": sorted(finishes), "citation": self.PATH.as_posix(),
                                          "conventions": [remap["id"]],
                                          "reason": f"{remap['id']}: {row['number']} maps to product "
                                                    f"{', '.join(map(str, wanted))} ({spec['marketNumber']})"}
                            if review is not None:
                                resolution["normalReview"] = review
                            return resolution, finishes, required
            return None, market, required
        finishes, notes, used, normal_review = set(required), [], set(), None
        # A whole-set Normal placeholder: the historical checklist marks Normal for review,
        # no audited minimum asserts it, and the card's own products sell no Normal lane.
        rule = self.normal_placeholder
        audited = self.audited_placeholder
        if row["normalNeedsReview"] and (printing := self.normal_printing(card_id)):
            # The flagged Normal is real: a reviewed product sells it.
            finishes.add("normal")
            market.add("normal")
            normal_review = "include"
            notes.append(f"{printing['convention']}: Normal is TCGplayer product {printing['productId']} "
                         f"in group {printing['groupID']} ({printing['title']})")
            used.add(printing["convention"])
        elif (row["normalNeedsReview"] and "normal" not in row["minimum"]
              and "normal" not in row.get("legacyMinimum", [])
              and "normal" not in row.get("signedStandardFinishes", [])
              and (proof := self.reviewed_holo_only_proof(card_id, row))):
            finishes.discard("normal")
            normal_review = "exclude"
            notes.append(proof)
            used.add(self.reviewed_holo_only["id"])
        elif row["normalNeedsReview"] and audited and set_id in audited["setIDs"]:
            # The audited minimum, not the historical file, marks this set's Normal placeholder for review.
            # Normal is excluded only when nothing asserts it and the card's own products sell no Normal lane.
            if (not row["minimum"] or "normal" in row["minimum"] or "legacyMinimum" in row
                    or "normal" in row.get("signedStandardFinishes", []) or not row["products"]
                    or any("Normal" in product["subtypes"] for product in row["products"])
                    or not (proof := self.holo_only_proof(set_id, official_count, row, group))):
                return None, market, required
            finishes.discard("normal")
            normal_review = "exclude"
            notes.append(f"{audited['id']}: no Normal lane on TCGplayer products "
                         f"{[product['productId'] for product in row['products']]}")
            notes.append(proof)
            used.update({audited["id"], self.holo_only["id"]})
        elif row["normalNeedsReview"]:
            if (rule is None or set_id not in rule["setIDs"] or "normal" in required
                    or any("Normal" in product["subtypes"] for product in row["products"])
                    or not (proof := self.holo_only_proof(set_id, official_count, row, group))):
                return None, market, required
            normal_review = "exclude"
            notes.append(f"{rule['id']}: no Normal lane on TCGplayer products "
                         f"{[product['productId'] for product in row['products']]}")
            notes.append(proof)
            used.update({rule["id"], self.holo_only["id"]})
        # A checklist whose only slot is a Normal placeholder for a card its own products sell only as
        # Holofoil: no audited, historical or signed finish asserts anything, and no Normal lane exists.
        # Reverse is never inferred here; the reverse-lane convention below still needs a sold lane.
        rule = self.holo_placeholder
        if (rule and set_id in rule["setIDs"] and not row["normalNeedsReview"] and finishes == {"normal"}
                and row["checklist"] == ["normal"] and not row["minimum"] and "legacyMinimum" not in row
                and "signedStandardFinishes" not in row and "holo" in market and market <= {"holo", "reverse"}
                and all("Holofoil" in product["subtypes"] and "Normal" not in product["subtypes"]
                        for product in row["products"])
                and (proof := self.holo_only_proof(set_id, official_count, row, group))):
            finishes = {"holo"}
            notes.append(f"{rule['id']}: Normal placeholder is the Holofoil lane of TCGplayer products "
                         f"{[product['productId'] for product in row['products']]}")
            notes.append(proof)
            used.update({rule["id"], self.holo_only["id"]})
        # A reviewed holo-only card whose only checklist slot is Normal (for example an ACE SPEC): the slot is the holo.
        if (not row["normalNeedsReview"] and finishes == {"normal"} and row["checklist"] == ["normal"]
                and not row["minimum"] and "normal" not in row.get("legacyMinimum", [])
                and "normal" not in row.get("signedStandardFinishes", []) and "holo" in market
                and all("Holofoil" in product["subtypes"] for product in row["products"])
                and (proof := self.reviewed_holo_only_proof(card_id, row))):
            finishes = {"holo"}
            notes.append(proof)
            used.add(self.reviewed_holo_only["id"])
        # A reviewed holo-only card whose checklist also lists an unflagged Normal: the entry must opt in with
        # removesChecklistNormal and cite a source naming the card holo-only (for example a Prime's holo border).
        entry = (self.reviewed_holo_only or {}).get("cards", {}).get(card_id) or {}
        if (entry.get("removesChecklistNormal") is True and entry.get("evidence") and not row["normalNeedsReview"]
                and "normal" in finishes and "normal" not in market and "holo" in market and "holo" in finishes
                and "normal" not in row["minimum"] and "normal" not in row.get("legacyMinimum", [])
                and "normal" not in row.get("signedStandardFinishes", []) and row["products"]
                and not any("Normal" in product["subtypes"] for product in row["products"])
                and (proof := self.reviewed_holo_only_proof(card_id, row))):
            finishes.discard("normal")
            notes.append(f"{proof}; checklist Normal removed: {entry['evidence']}")
            used.add(self.reviewed_holo_only["id"])
        # A Holo Rare the checklist lists only as Normal: its own products sell Holofoil, so holo is added.
        # Normal stays: nothing here shows the card was never printed non-holo (a theme deck print may exist).
        rule = self.holo_rare_parallel
        if (rule and set_id in rule["setIDs"] and not row["normalNeedsReview"] and finishes == {"normal"}
                and row["checklist"] == ["normal"] and "holo" in market and row["products"]
                and all("Holofoil" in product["subtypes"] for product in row["products"])):
            rarity = dict(self.rarities(group))
            for subset in subset_groups(self.root, set_id):
                rarity.update(self.rarities(subset["groupID"]))
            if {rarity.get(product["productId"], "") for product in row["products"]} == set(rule["rarities"]):
                finishes.add("holo")
                notes.append(f"{rule['id']}: TCGplayer rarity {rule['rarities']} with a Holofoil lane on products "
                             f"{[product['productId'] for product in row['products']]}; Normal kept")
                used.add(rule["id"])
        # A kept Normal that the card's own group does not sell: a reviewed deck product is its market evidence.
        if ("normal" in finishes and "normal" not in market and not row["normalNeedsReview"]
                and (printing := self.normal_printing(card_id))):
            market.add("normal")
            notes.append(f"{printing['convention']}: Normal is TCGplayer product {printing['productId']} "
                         f"in group {printing['groupID']} ({printing['title']})")
            used.add(printing["convention"])
        # A holo or reverse the card's own group does not sell: a closed stamp-pass binding is its evidence.
        for finish in sorted(finishes & {"holo", "reverse"} - market):
            if binding := self.standard_binding(card_id, finish):
                market.add(finish)
                notes.append(f"{self.stamp_rule['id']}: {finish} is {binding['lane']} of TCGplayer product "
                             f"{binding['productId']} in group {binding['groupId']} ({binding['ruleID']})")
                used.add(self.stamp_rule["id"])
        # A reviewed checklist finish that was never printed in English (for example a German-only calendar
        # stamp, or a parallel that is the standard finish listed twice): removed with its cited evidence.
        removals = ((self.checklist_removals or {}).get("cards") or {}).get(card_id) or []
        for removal in removals if isinstance(removals, list) else [removals]:
            if (removal.get("evidence") and (finish := removal.get("finish")) in finishes
                    and finish not in market and finish not in row["minimum"]
                    and finish not in row.get("legacyMinimum", [])
                    and finish not in row.get("signedStandardFinishes", [])):
                finishes.discard(finish)
                notes.append(f"{self.checklist_removals['id']}: {finish} removed: {removal['evidence']}")
                used.add(self.checklist_removals["id"])
        if snowflake := self.snowflake_replacement(card_id, row, official_count, market, finishes):
            old, finish, binding = snowflake
            finishes.remove(old)
            finishes.add(finish)
            market.add(finish)
            rule = self.snowflake_finishes
            notes.append(f"{rule['id']}: {old} is {finish} on product {binding['productId']} "
                         f"in group {binding['groupId']} ({binding['matchedTitle']})")
            used.add(rule["id"])
        for old, finish, binding in self.finish_correction(card_id, row, market, finishes):
            finishes.discard(old)
            finishes.add(finish)
            market.add(finish)
            notes.append(f"{self.finish_correction_rule['id']}: {old} is {finish} on product {binding['productId']} "
                         f"in group {binding['groupId']} ({binding['matchedTitle']})")
            used.add(self.finish_correction_rule["id"])
        # Skyridge and Aquapolis: every non-H card has a reverse holo that TCGplayer lists but does not price.
        rule = self.documented_reverse
        scope = ((rule or {}).get("sets") or {}).get(set_id)
        number = str(row["number"])
        if (scope and "reverse" in finishes and "reverse" not in market and row["products"]
                and not number.upper().startswith("H") and number.isdigit() and official_count
                and (scope.get("secretRares") is True or int(number) <= official_count)):
            market.add("reverse")
            notes.append(f"{rule['id']}: reverse holo documented set-wide; card listed as TCGplayer products "
                         f"{[product['productId'] for product in row['products']]}")
            used.add(rule["id"])
        # A reviewed lane TCGplayer lists on a card's own products for a printing that never existed (a Normal lane
        # on a holo-printed card, a Reverse lane on an Energy printed only non-holo): a mislabel, not a print.
        mislabel = ((self.lane_mislabels or {}).get("cards") or {}).get(card_id)
        lane = (mislabel or {}).get("lane", "Normal")
        phantom = LANES[name_key(lane)]
        if (mislabel and mislabel.get("evidence") and phantom in market and phantom not in finishes
                and not (phantom == "normal" and row["normalNeedsReview"]) and phantom not in row["checklist"]
                and phantom not in row["minimum"] and phantom not in row.get("legacyMinimum", [])
                and phantom not in row.get("signedStandardFinishes", [])
                and {product["productId"] for product in row["products"] if lane in product["subtypes"]}
                <= set(mislabel.get("productIds", []))):
            market.discard(phantom)
            notes.append(f"{self.lane_mislabels['id']}: {lane} lane on TCGplayer products {mislabel['productIds']} "
                         f"is a mislabel: {mislabel['evidence']}")
            used.add(self.lane_mislabels["id"])
        # A reviewed lane whose printing has another physical finish: the lane is that finish, and the cited
        # checklist slot is the same printing. Every product selling the lane must be one the reviewer named.
        entry = ((self.lane_finishes or {}).get("cards") or {}).get(card_id)
        if entry and entry.get("evidence") and (lane_finish := LANES.get(name_key(entry.get("lane", "")))):
            slot, finish = entry.get("replacesSlot"), entry.get("finish")
            sellers = {product["productId"] for product in row["products"] if entry["lane"] in product["subtypes"]}
            if (finish and slot in finishes and sellers and sellers <= set(entry.get("productIds", []))
                    and (slot not in market or slot == lane_finish)
                    and not any(slot in row.get(key, []) for key in ("minimum", "legacyMinimum", "signedStandardFinishes"))):
                market.discard(lane_finish)
                market.add(finish)
                finishes.discard(slot)
                finishes.add(finish)
                notes.append(f"{self.lane_finishes['id']}: {entry['lane']} lane on TCGplayer products {sorted(sellers)} "
                             f"is {finish}; checklist {slot} is that printing: {entry['evidence']}")
                used.add(self.lane_finishes["id"])
        # A reviewed printing the checklist leaves out: a stamped one needs a closed binding to the named product,
        # a standard one a lane its own products sell.
        for entry in ((self.slot_additions or {}).get("cards") or {}).get(card_id) or []:
            finish = entry["finish"]
            if finish in finishes:
                continue
            if "productId" in entry:
                binding = (self.standard_binding(card_id, finish) if finish in STANDARD_FINISHES
                           else self.stamp_binding(card_id, finish))
                if not binding or binding["productId"] != entry["productId"]:
                    continue
                market.add(finish)
                proof = f"TCGplayer product {binding['productId']} in group {binding['groupId']} ({binding['matchedTitle']})"
            elif finish in market:
                proof = f"its {finish} lane on TCGplayer products {[product['productId'] for product in row['products']]}"
            else:
                continue
            finishes.add(finish)
            notes.append(f"{self.slot_additions['id']}: {finish} added from {proof}: {entry['evidence']}")
            used.add(self.slot_additions["id"])
        # A reviewed unpriced printing that is a listed checklist slot under the wrong finish or stamp (a plain
        # Normal that is the World Championships deck print): the slot must be unsold and in no minimum.
        unpriced = ((self.unpriced_finishes or {}).get("cards") or {}).get(card_id) or []
        for entry in unpriced:
            slot = entry.get("replacesSlot")
            if (slot and slot in finishes and slot not in market and entry["finish"] not in finishes
                    and not any(slot in row.get(key, []) for key in ("minimum", "legacyMinimum", "signedStandardFinishes"))):
                finishes.discard(slot)
                finishes.add(entry["finish"])
                notes.append(f"{self.unpriced_finishes['id']}: checklist {slot} is {entry['finish']}: {entry['evidence']}")
                used.add(self.unpriced_finishes["id"])
        # EX Team Rocket Returns to EX Power Keepers: the Reverse Holofoil lane is the set-logo stamped reverse.
        rule = self.stamped_reverse
        stamps = [finish for finish in finishes if self.set_logo_stamp(finish)]
        if (rule and set_id in rule["setIDs"] and "reverse" in market and "reverse" not in finishes
                and len(stamps) == 1):
            market.discard("reverse")
            market.add(stamps[0])
            notes.append(f"{rule['id']}: Reverse Holofoil lane is {stamps[0]}")
            used.add(rule["id"])
        # EX Hidden Legends and EX FireRed & LeafGreen: the one Reverse Holofoil lane is the
        # energy-pattern reverse, and the checklist's plain reverse slot is that same printing.
        rule = self.energy_reverse
        if (rule and set_id in rule["setIDs"] and "reverse" in market and "energy" not in market
                and {"reverse", "energy"} <= finishes):
            market.discard("reverse")
            market.add("energy")
            finishes.discard("reverse")
            notes.append(f"{rule['id']}: Reverse Holofoil lane is the energy-pattern reverse; "
                         "the plain reverse slot is the same printing")
            used.add(rule["id"])
        # Gold and rainbow secret rares are one printing; the market lists one Holofoil product.
        rule = self.aliases
        if rule and set_id in rule["setIDs"] and card_id not in rule["exceptCardIDs"] and "holo" in finishes:
            for alias in sorted(finishes & set(rule["finishes"]) - market):
                finishes.discard(alias)
                notes.append(f"{rule['id']}: {alias} is the numbered holo printing")
                used.add(rule["id"])
        for finish in sorted(finishes - market - STANDARD_FINISHES):
            found = self.appearance(set_id, official_count, row, finish)
            if found:
                market.add(finish)
                notes.append(f"{found[0]['id']}: {finish} from TCGplayer products {found[1]}")
                used.add(found[0]["id"])
            elif binding := self.stamp_binding(card_id, finish):
                market.add(finish)
                notes.append(f"{self.stamp_rule['id']}: {finish} is {binding['lane']} of TCGplayer product "
                             f"{binding['productId']} in group {binding['groupId']} ({binding['ruleID']})")
                used.add(self.stamp_rule["id"])
            elif entry := next((entry for entry in unpriced if entry["finish"] == finish), None):
                market.add(finish)
                notes.append(f"{self.unpriced_finishes['id']}: {finish} is a real printing TCGplayer does not price: "
                             f"{entry['evidence']}")
                used.add(self.unpriced_finishes["id"])
        for finish in sorted((finishes - market) & STANDARD_FINISHES):
            entry = next((entry for entry in unpriced if entry["finish"] == finish), None)
            if entry and self.unpriced_product_listed(entry):
                market.add(finish)
                product = f" (TCGplayer product {entry['productId']}, listed with no price lane)" if "productId" in entry else ""
                notes.append(f"{self.unpriced_finishes['id']}: {finish} is a real printing TCGplayer does not "
                             f"price{product}: {entry['evidence']}")
                used.add(self.unpriced_finishes["id"])
        # A Reverse Holofoil lane with sales on the card's own product is a reverse holo printing.
        rule = self.reverse_lane
        if (rule and market - finishes == {"reverse"} and set_id not in rule["excludeSetIDs"]
                and not finishes & self.PACK_PATTERNS and not any(self.set_logo_stamp(f) for f in finishes)):
            prices = dict(self.lane_prices(group))
            for subset in subset_groups(self.root, set_id):
                prices.update(self.lane_prices(subset["groupID"]))
            sold = [product["productId"] for product in row["products"]
                    if "Reverse Holofoil" in product["subtypes"]
                    and type(price := prices.get((product["productId"], "Reverse Holofoil"))) in (int, float)
                    and price > 0]
            if sold:
                finishes.add("reverse")
                notes.append(f"{rule['id']}: Reverse Holofoil sales on TCGplayer products {sold}")
                used.add(rule["id"])
        if not notes or market != finishes:
            return None, market, finishes
        resolution = {"finishes": sorted(finishes), "citation": self.PATH.as_posix(), "conventions": sorted(used),
                      "reason": f"Conventions {sorted(used)}. " + "; ".join(notes)}
        if normal_review:
            resolution["normalReview"] = normal_review
        return resolution, market, finishes


def same_card_name(left, right):
    fold = lambda name: " ".join(re.sub(r"[^a-z0-9]+", " ", unicodedata.normalize("NFKD", name).casefold()).split())
    return fold(left) == fold(right)


def reviewed_duplicate(root, set_id):
    """The twin of every card in a set that reviewers list as a copy of cards kept in other sets, or None.

    TCGdex lists some cards twice, once in their own set and again in a provider-only set (the Yellow A
    alternates). The copy is not certified; its twins carry the finish evidence. The declaration must
    name every card of the copy exactly once, and each twin must be another set's card with the same
    name and collector number, so a changed checklist stops the batch instead of hiding a card.
    """
    path = root / GROUP_LINKS
    found = [item for item in (read_json(path).get("duplicateSets", []) if path.is_file() else [])
             if item.get("setID") == set_id]
    if not found:
        return None
    item = found[0]
    cards, _, _ = checklist(root, set_id)
    twins = item.get("cards")
    if (len(found) > 1 or not isinstance(twins, dict) or set(twins) != set(cards)
            or not all(isinstance(item.get(key), str) and item[key].strip() for key in ("reason", "approval"))):
        raise ValueError(f"Reviewed duplicate set {set_id} must name every card once with a reason and approval")
    others = {}
    for card_id, twin in sorted(twins.items()):
        twin_set = twin.rsplit("-", 1)[0] if isinstance(twin, str) else None
        if twin_set == set_id or not twin_set:
            raise ValueError(f"{card_id} needs a twin in another set")
        if twin_set not in others:
            others[twin_set] = checklist(root, twin_set)[0]
        original = others[twin_set].get(twin)
        if (original is None or not same_card_name(original["name"], cards[card_id]["name"])
                or local_number(original["number"]) != local_number(cards[card_id]["number"])):
            raise ValueError(f"{card_id} does not match its reviewed twin {twin}")
    return twins


def assess_set(root, set_id, market, links, coverage, audited_minimums, *, artwork_sets, energy_sets, rules=None,
               revalidate=False, out=None):
    """Measure one set against the snapshot.

    Returns (status, group, ledger rows, resolutions). Only a set with no rows
    is certifiable; resolutions come from reviewed collector conventions.
    """
    snapshot = root / SNAPSHOT
    entries = checklist_entries(snapshot, set_id)
    if set_id in coverage["sets"] and not revalidate:
        return "certified", coverage["sets"][set_id]["tcgplayerGroupID"], [], {}
    if set_id not in coverage["sets"] and reviewed_duplicate(root, set_id):
        return "duplicate", None, [], {}
    blockers = []
    groups = sorted(links.get(set_id, ()))
    if not groups:
        blockers.append(("noMarketGroup", "No TCGCSV group links to this set"))
    elif len(groups) > 1:
        blockers.append(("ambiguousMarketGroup", f"Several TCGCSV groups link to this set: {groups}"))
    if len({entry["set"].get("catalogID", {}).get("pokemonPrintRun") for entry in entries}) > 1:
        blockers.append(("multiplePrintRuns", "Schema 1 certificates are keyed by provider card ID"))
    group = groups[0] if len(groups) == 1 else None
    if set_id in artwork_sets and (rules is None or unapproved_artwork(root, set_id, group)):
        blockers.append(("artworkFamily", "Reviewed artwork printings sit outside the captured checklist"))
    cards, _, _, evidence = current_inputs(root, set_id, audited_minimums,
                                           group_id=group if rules is not None else None)
    if evidence.delta_species_scope:
        require_delta_species_group(market.groups, evidence.delta_species_scope)
    if evidence.ecard_holo_scope:
        require_ecard_holo_group(market.groups, evidence.ecard_holo_scope)
    if evidence.market_title_labels:
        require_market_title_label_group(market.groups, evidence.market_title_labels)
    subsets = subset_groups(root, set_id) if rules is not None and group is not None else []
    require_subset_group_names(market.groups, subsets)
    try:
        require_audited_minimum_projection(root, cards, evidence, already_certified=revalidate)
    except ValueError as error:
        blockers.append(("minimumsDrift", str(error)))
    structural = next((blocker for blocker in blockers if blocker[0] in STRUCTURAL_BLOCKERS), None)
    products = None
    if not structural:
        products = market.products(group, unnumbered=True)
        if scope := product_scope(root, set_id):
            if scope["groupID"] != group:
                raise ValueError(f"{set_id} has a reviewed product subset in group {scope['groupID']}")
            products = scoped_products(products, scope["productIDs"], set_id)
        for subset in subsets:
            products = with_subset_products(products, market.products(subset["groupID"]), subset["numberPrefix"],
                                                 subset["groupID"])
    comparison = None if structural else compare_current(cards, products, evidence)
    if out is not None:
        out["comparison"] = comparison
    official_count = entries[0].get("officialCount")
    rows, resolutions = [], {}
    for card_id in sorted(comparison or cards):
        row = comparison[card_id] if comparison else None
        if row is None:
            reason, detail = structural
        else:
            if card_id.startswith("market:") and rules is not None:
                resolution = rules.remap_market_resolution(set_id, card_id, row, group)
                effective, required = None, None
            elif card_id.startswith("market:") or rules is None:
                resolution, effective, required = None, None, None
            else:
                resolution, effective, required = rules.reconcile(
                    set_id, card_id, official_count, row, group)
            reason, detail = (None, "") if resolution else card_reason(card_id, row, effective, required)
            if reason is None and blockers:
                reason, detail = blockers[0]
            if reason is None and resolution:
                resolutions[card_id] = resolution
        if reason is None:
            continue
        evidence_row = {"groupID": group}
        if row:
            evidence_row.update(status=row["status"], productIDs=[product["productId"] for product in row["products"]])
            if not card_id.startswith("market:"):
                evidence_row.update(required=row["required"], market=row["market"])
        # Market keys repeat across sets; card IDs are already set-scoped.
        identity = f"{set_id}/{card_id}" if card_id.startswith("market:") else card_id
        rows.append(catalog_exceptions.row("pokemon", set_id, identity, reason, detail, evidence_row))
    for reason, detail in blockers:
        rows.append(catalog_exceptions.row("pokemon", set_id, f"set:{set_id}", reason, detail, {"groups": groups}))
    return ("certifiable" if not rows else "pending"), group, rows, resolutions


def batch(root, source, ledger_path, *, certify_revision=None, fetch_market=None, reconcile=True):
    """Replay every bundled set offline; with certify_revision, certify each fully resolved set."""
    market = fetch_market or SnapshotMarket(source)
    snapshot = root / SNAPSHOT
    manifest = read_json(snapshot / "manifest.json")
    set_ids = sorted({entry["providerID"] for entry in manifest["entries"]})
    reviewed_links = root / GROUP_LINKS
    links = group_links(market.groups, manifest["entries"],
                        read_json(reviewed_links) if reviewed_links.is_file() and reconcile else None)
    rules = Conventions(root, market, manifest) if reconcile else None

    def families(filename):
        path = snapshot / filename
        return {family["providerSetID"] for family in read_json(path)["families"]} if path.is_file() else set()

    artwork_sets, energy_sets = families("reviewed-artwork-printings.json"), families("reviewed-unnumbered-energy.json")
    # Certified signed-only sets are outside this measurement, so they are not in its counts.
    before = sorted(set(read_json(snapshot / "finish-coverage.json")["sets"]) & set(set_ids))
    require_reviewed_objects(root, read_json(snapshot / "finish-coverage.json")["sets"])
    newly_certified, statuses, rows, resolved = [], {}, [], 0
    audited_minimums = minimum_table(ledger(), set())
    for set_id in set_ids:
        coverage = read_json(snapshot / "finish-coverage.json")
        if rules is not None:
            rules.consulted = set()
        status, group, set_rows, resolutions = assess_set(
            root, set_id, market, links, coverage, audited_minimums,
            artwork_sets=artwork_sets, energy_sets=energy_sets, rules=rules)
        if status == "certifiable" and certify_revision is not None:
            captured = report(root, set_id, group, market.fetch, revision=certify_revision,
                              consulted=sorted(rules.consulted) if rules is not None else None)
            if resolutions:
                captured["resolutions"] = resolutions
                write_json(capture_directory(root, set_id, certify_revision) / "report.json", captured)
            certify(root, set_id, revision=certify_revision)
            newly_certified.append(set_id)
            status = "certified"
        if status in ("certifiable", "certified"):
            resolved += len(resolutions)
        statuses[set_id] = status
        rows.extend(set_rows)
    after = sorted(set(read_json(snapshot / "finish-coverage.json")["sets"]) & set(set_ids))
    source_pin = {"tcgcsvBuild": market.build, "tcgcsvCapture": market.directory.name,
                  "checklistFingerprint": manifest.get("directoryFingerprint"), "reconcilers": reconcile,
                  "certifiedSetsBefore": len(before), "certifiedSetsAfter": len(after),
                  "certifiableSets": sorted(set_id for set_id, status in statuses.items() if status == "certifiable"),
                  "newlyCertifiedSets": newly_certified,
                  "duplicateSets": sorted(set_id for set_id, status in statuses.items() if status == "duplicate")}
    document = catalog_exceptions.write_ledger(ledger_path, rows, source=source_pin)
    return {"sets": len(set_ids), "before": before, "after": after, "statuses": statuses,
            "newlyCertified": newly_certified, "reconciledCards": resolved, "summary": document["summary"]}


def revalidate(root, source, ledger_path, *, fetch_market=None):
    """Read-only: re-assess every certified set against newer evidence and current conventions.

    Certificates, minimums and captures are never written. Each difference becomes a
    `certificateDrift` ledger row: a card the current rules no longer resolve, finishes
    that differ from the certificate, a new unmatched product or a changed group.
    """
    require_reviewed_objects(root, read_json(root / SNAPSHOT / "finish-coverage.json")["sets"])
    market = fetch_market or SnapshotMarket(source)
    snapshot = root / SNAPSHOT
    manifest = read_json(snapshot / "manifest.json")
    coverage = read_json(snapshot / "finish-coverage.json")
    reviewed_links = root / GROUP_LINKS
    links = group_links(market.groups, manifest["entries"], read_json(reviewed_links) if reviewed_links.is_file() else None)
    rules = Conventions(root, market, manifest)

    def families(filename):
        path = snapshot / filename
        return {family["providerSetID"] for family in read_json(path)["families"]} if path.is_file() else set()

    artwork_sets, energy_sets = families("reviewed-artwork-printings.json"), families("reviewed-unnumbered-energy.json")
    audited_minimums = minimum_table(ledger(), set())
    rows, drifted = [], {}
    for set_id, certificate in sorted(coverage["sets"].items()):
        rules.consulted = set()
        out = {}
        # A certificate is judged against its own recorded group, which may be a reviewed binding
        # that automatic linking cannot reproduce. Only a vanished group is drift.
        bound = certificate["tcgplayerGroupID"]
        found = []
        if bound not in {group["groupId"] for group in market.groups}:
            found.append((f"set:{set_id}", f"certified group {bound} is no longer in the market capture", {}))
            rows.extend(catalog_exceptions.row("pokemon", set_id, identity, "certificateDrift", detail, evidence)
                        for identity, detail, evidence in found)
            drifted[set_id] = len(found)
            continue
        _, group, set_rows, resolutions = assess_set(
            root, set_id, market, {**links, set_id: {bound}}, coverage, audited_minimums, artwork_sets=artwork_sets,
            energy_sets=energy_sets, rules=rules, revalidate=True, out=out)
        # Manual cited decisions (not convention output) stand while the row the reviewer saw is unchanged.
        evidence_report = read_json(root / certificate["evidence"])
        manual = {card_id: resolution for card_id, resolution in evidence_report.get("resolutions", {}).items()
                  if isinstance(resolution, dict) and "conventions" not in resolution
                  and resolution.get("citation") != CONVENTIONS.as_posix()}
        comparison = out.get("comparison") or {}
        for card_id, resolution in manual.items():
            if card_id in comparison and comparison[card_id] == evidence_report["cards"].get(card_id):
                resolutions[card_id] = resolution
        open_ids = set()
        for row in set_rows:
            card_id = row["identity"].split("/", 1)[1] if row["identity"].startswith(f"{set_id}/market:") else row["identity"]
            if card_id in resolutions and resolutions[card_id] is manual.get(card_id):
                continue
            open_ids.add(row["identity"])
            detail = f"{row['reason']}: {row['detail']}"
            if card_id in manual:
                detail += " (the manual decision's evidence changed)"
            found.append((row["identity"], detail, row["evidence"]))
        for card_id, certified in sorted(certificate["cards"].items()):
            if card_id in open_ids or out.get("comparison") is None or card_id not in out["comparison"]:
                if card_id not in open_ids and (out.get("comparison") is None or card_id not in out["comparison"]):
                    found.append((card_id, "card is no longer in the checklist comparison", {}))
                continue
            fresh = resolutions.get(card_id, {}).get("finishes") or out["comparison"][card_id]["required"]
            if sorted(fresh) != certified:
                found.append((card_id, f"certified {certified}; current evidence {sorted(fresh)}",
                              {"certified": certified, "current": sorted(fresh)}))
        merged = {}
        for identity, detail, evidence in found:
            if identity in merged:
                merged[identity] = (f"{merged[identity][0]}; {detail}", {**merged[identity][1], **evidence})
            else:
                merged[identity] = (detail, evidence)
        found = [(identity, detail, evidence) for identity, (detail, evidence) in merged.items()]
        for identity, detail, evidence in found:
            rows.append(catalog_exceptions.row("pokemon", set_id, identity, "certificateDrift", detail, evidence))
        if found:
            drifted[set_id] = len(found)
    source_pin = {"tcgcsvBuild": market.build, "tcgcsvCapture": market.directory.name, "mode": "revalidate",
                  "checklistFingerprint": manifest.get("directoryFingerprint"),
                  "certifiedSets": len(coverage["sets"]), "driftedSets": drifted}
    catalog_exceptions.write_ledger(ledger_path, rows, source=source_pin)
    return {"certified": len(coverage["sets"]), "drifted": drifted, "rows": len(rows)}


def print_batch(result):
    counts = defaultdict(int)
    for status in result["statuses"].values():
        counts[status] += 1
    print(f"{result['sets']} sets: certified {len(result['before'])} → {len(result['after'])}; {dict(counts)}; "
          f"{result['reconciledCards']} cards resolved by reviewed rules in certifiable sets")
    for reason, count in result["summary"]["byReason"].get("pokemon", {}).items():
        print(f"  {count:6d}  {reason}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    report_parser = commands.add_parser("report")
    report_parser.add_argument("set_id")
    report_parser.add_argument("--group", required=True, type=int)
    report_parser.add_argument("--revision", help="Name for a new capture directory")
    report_parser.add_argument("--source", type=Path,
                               help="Read a completed capture_pokemon_tcgcsv.py snapshot instead of the network")
    replay_parser = commands.add_parser("replay")
    replay_parser.add_argument("--reports", required=True, type=Path)
    replay_parser.add_argument("--market-cache", type=Path, help="Retained market files for legacy reports")
    replay_parser.add_argument("--legacy-snapshot", type=Path, help="Matching archived checklist bundle for legacy reports")
    replay_parser.add_argument("--output", required=True, type=Path)
    certify_parser = commands.add_parser("certify")
    certify_parser.add_argument("set_id")
    certify_parser.add_argument("--revision", default=FIRST_REVISION)
    for name in ("report-all", "certify-all", "revalidate-all"):
        batch_parser = commands.add_parser(name)
        batch_parser.add_argument("--source", required=True, type=Path,
                                  help="Completed capture_pokemon_tcgcsv.py snapshot (or its --root with one capture)")
        batch_parser.add_argument("--ledger", required=True, type=Path, help="Reason-coded ledger to write")
        batch_parser.add_argument("--no-reconcilers", action="store_true",
                                  help="Measure the baseline without reviewed group links or appearance rules")
        if name == "certify-all":
            batch_parser.add_argument("--revision", required=True, help="Capture revision name for each new certificate")
    args = parser.parse_args()
    try:
        if args.command == "report":
            fetch = SnapshotMarket(args.source).fetch if args.source else read_http
            evidence = report(ROOT, args.set_id, args.group, fetch, revision=args.revision)
            counts = {status: sum(card["status"] == status for card in evidence["cards"].values())
                      for status in ("agree", "conflict", "unmatched")}
            print(f"{args.set_id}: {counts}")
            print(capture_directory(ROOT, args.set_id, evidence["captureRevision"]) / "report.json")
        elif args.command == "revalidate-all":
            result = revalidate(ROOT, args.source, args.ledger)
            print(f"{result['certified']} certified sets; {len(result['drifted'])} drifted; {result['rows']} drift rows")
            for set_id, count in sorted(result["drifted"].items()):
                print(f"  {count:5d}  {set_id}")
            print(args.ledger)
        elif args.command in ("report-all", "certify-all"):
            print_batch(batch(ROOT, args.source, args.ledger, certify_revision=getattr(args, "revision", None),
                              reconcile=not args.no_reconcilers))
            print(args.ledger)
        elif args.command == "replay":
            result = replay(ROOT, args.reports, args.market_cache, legacy_snapshot=args.legacy_snapshot)
            write_json(args.output, result)
            print(f"Replayed {len(result['sets'])} retained finish comparisons")
        else:
            count = certify(ROOT, args.set_id, revision=args.revision)
            print(f"{args.set_id}: certified {count} numbered cards")
    except (KeyError, OSError, TypeError, ValueError, URLError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
