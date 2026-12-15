"""Capture-only evidence for pairs of separately cataloged Magic token faces."""

from collections import defaultdict
import re
import unicodedata

from build_magic_catalog import scope_exclusion


PAIR_SUFFIX = re.compile(r"\s+Doubled?[- ]Sided Token\s*$", re.IGNORECASE)
TOKEN_SUFFIX = re.compile(r"\s+(?:Doubled?[- ]Sided )?Token(?:\s*\([^()]*\))?\s*$", re.IGNORECASE)
FACE_NUMBER = re.compile(r"0*([0-9]+)([A-Za-z]?)")
TITLE_NUMBER = re.compile(r"\s+\(([0-9]+[A-Za-z]?)\)$")
TOKEN_LAYOUTS = {"token", "emblem", "double_faced_token"}


def vendor_numbers(product):
    return [field["value"].strip() for field in product.get("extendedData", [])
            if field["name"] == "Number" and field["value"].strip()]


def token_name(name):
    name = unicodedata.normalize("NFC", name).casefold().replace("’", "'")
    if name.startswith("emblem - "):
        name = name.removeprefix("emblem - ") + " emblem"
    return " ".join(name.split())


def token_number(value):
    match = FACE_NUMBER.fullmatch(value.strip())
    return (int(match[1]), match[2].casefold()) if match else None


def listing_faces(product):
    """Return candidate names and numbers, with a stronger flag for positive proof."""
    title = product["name"]
    suffix = PAIR_SUFFIX.search(title)
    token_suffix = TOKEN_SUFFIX.search(title)
    fields = product.get("extendedData", [])
    token_rarity = any(field["name"] == "Rarity" and field["value"] == "T" for field in fields)
    if not (suffix or token_suffix or token_rarity):
        return (), False
    names = TOKEN_SUFFIX.sub("", title).split(" // ")
    numbers = vendor_numbers(product)
    split_numbers = numbers[0].split("//") if len(numbers) == 1 else []
    numbered_by_position = len(split_numbers) == len(names)
    all_numbers = {number for value in numbers for part in value.split("//")
                   if (number := token_number(part)) is not None}
    exact = bool(suffix) and len(names) == 2 and numbered_by_position
    faces = []
    for index, name in enumerate(names):
        hint = TITLE_NUMBER.search(name)
        hint_number = token_number(hint[1]) if hint else None
        name = token_name(TITLE_NUMBER.sub("", name))
        position = token_number(split_numbers[index]) if numbered_by_position else None
        exact = exact and bool(name) and position is not None and (hint is None or hint_number == position)
        # A partially numbered or contradictory listing can veto a link.
        possible_numbers = ({position} if position is not None else set()) | (
            {hint_number} if hint_number is not None else set())
        faces.append((name, possible_numbers or (all_numbers if len(names) == 1 else set()), position))
    return faces, exact


def token_groups(descriptor, sets, groups):
    parent = sets.get(descriptor.get("parent_set_code"), {})
    ids = {descriptor.get("tcgplayer_id"), parent.get("tcgplayer_id")}
    # Exact token-set names are safe evidence for a separately filed token group.
    ids.update(group_id for group_id, group in groups.items()
               if token_name(group["name"]) == token_name(descriptor["name"]))
    return ids & groups.keys()


def can_link(printing):
    return ("nonfoil" in printing["finishes"] and printing.get("tcgplayer_id") is None
            and printing.get("tcgplayer_etched_id") is None)


def match_pairs(printings, sets, groups, products):
    """Return symmetric links and review evidence indexed by Scryfall printing ID."""
    roster = defaultdict(lambda: defaultdict(list))
    exact_roster = defaultdict(list)
    direct_products = set()
    for printing in printings:
        if scope_exclusion(printing):
            continue
        direct_products.update(value for key in ("tcgplayer_id", "tcgplayer_etched_id")
                               if (value := printing.get(key)) is not None)
        code = printing["set"]
        descriptor = sets[code]
        if (descriptor.get("set_type") != "token" or printing.get("oversized")
                or printing["layout"] not in TOKEN_LAYOUTS):
            continue
        name = token_name(printing["name"])
        number = token_number(printing["collector_number"])
        roster[code][name].append((number, printing))
        exact_roster[code, name, number].append(printing)

    sets_by_group = defaultdict(list)
    for code in roster:
        for group_id in token_groups(sets[code], sets, groups):
            sets_by_group[group_id].append(code)

    candidates = defaultdict(set)
    pair_candidates = defaultdict(set)
    proposals = defaultdict(list)
    for product_id, product in products.items():
        codes = sets_by_group.get(product["groupId"], ())
        if not codes:
            continue
        faces, exact = listing_faces(product)
        for code in codes:
            for name, numbers, _ in faces:
                for number, printing in roster[code].get(name, ()):
                    if not numbers or number is None or number in numbers:
                        candidates[printing["id"]].add(product_id)
                        if len(faces) == 2:
                            pair_candidates[printing["id"]].add(product_id)
            if exact:
                matches = [exact_roster[code, name, number] for name, _, number in faces]
                if all(len(rows) == 1 for rows in matches):
                    a, b = (rows[0] for rows in matches)
                    if a["id"] != b["id"]:
                        proposals[product_id].append((a, b))

    links = {}
    for product_id, pairs in proposals.items():
        if len(pairs) != 1 or product_id in direct_products:
            continue
        a, b = pairs[0]
        if all(can_link(face) and candidates[face["id"]] == {product_id} for face in (a, b)):
            links[a["id"]] = (a, b, products[product_id])
            links[b["id"]] = (b, a, products[product_id])

    review = {}
    for printing_id, pair_ids in pair_candidates.items():
        if printing_id not in links:
            product_ids = sorted(candidates[printing_id])
            review[printing_id] = {
                "tokenPairReview": "competingProducts" if len(product_ids) > 1 else "pairUnproven",
                "candidateProducts": [
                    {"productID": pid, "groupID": products[pid]["groupId"], "title": products[pid]["name"],
                     "vendorNumbers": vendor_numbers(products[pid])} for pid in product_ids
                ],
            }
    return links, review


def link_entry(link):
    printing, other, product = link
    return {
        "printing": printing["id"], "set": printing["set"], "name": printing["name"],
        "number": printing["collector_number"], "finish": "nonfoil", "rule": "doubleSidedToken",
        "pairedPrinting": other["id"], "groupID": product["groupId"], "productID": product["productId"],
        "title": product["name"], "vendorNumbers": vendor_numbers(product),
    }
