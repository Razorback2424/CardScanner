#!/usr/bin/env python3
"""Classify a Magic v2 candidate against the published tree (owner decision D5).

Classes, least to most restrictive:

- ``none``: nothing a reader sees changed. Capture provenance in ``meta`` is
  ignored, so a price-only Scryfall day publishes nothing.
- ``auto``: only image stamps, set display text (``displayName``,
  ``releaseDate``, ``cardCount``, ``iconSVGURL``), tile artwork hints, or
  printings added to a set that already exists while
  ``supplement:printing-families`` is unchanged.
- ``review``: everything else, including new or removed sets, removals,
  migrations, eligibility or routing, printing families, and any change to an
  existing printing's identity, finishes or TCGplayer IDs.

A candidate takes the most restrictive class any change needs, and a change
this script does not recognize needs review.

Offline only: reads two local trees.
"""

import argparse
from collections import defaultdict
import json
from pathlib import Path
import sys

from build_magic_catalog import load_and_reassemble_magic_v2
from catalog_sharding import canonical_bytes


CLASSES = ("none", "auto", "review")
AUTO_SET_FIELDS = frozenset({"displayName", "releaseDate", "cardCount", "iconSVGURL", "tileArtwork", "illustrators"})
AUTO_PRINTING_FIELDS = frozenset({"imageStamp", "faceImageStamps", "illustratorCredits"})
EXAMPLES = 5


class Classification:
    def __init__(self):
        self.level = "none"
        self.changes = defaultdict(lambda: {"class": None, "count": 0, "examples": []})

    def add(self, change, level, example):
        if level not in CLASSES[1:]:
            raise ValueError(f"Unknown change class {level}")
        entry = self.changes[change]
        if entry["class"] not in (None, level):
            raise ValueError(f"Change {change} has two classes")
        entry["class"] = level
        entry["count"] += 1
        if len(entry["examples"]) < EXAMPLES:
            entry["examples"].append(example)
        if CLASSES.index(level) > CLASSES.index(self.level):
            self.level = level

    def report(self):
        return {"class": self.level, "changes": {name: self.changes[name] for name in sorted(self.changes)}}


def changed_fields(before, after):
    return sorted(key for key in before.keys() | after.keys() if before.get(key) != after.get(key))


def classify(previous, candidate, *, previous_policy, candidate_policy):
    result = Classification()
    if previous_policy != candidate_policy:
        result.add("policyVersion", "review", {"from": previous_policy, "to": candidate_policy})

    old_sets, new_sets = previous["sets"], candidate["sets"]
    for code in sorted(old_sets.keys() - new_sets.keys()):
        result.add("setRemoved", "review", code)
    for code in sorted(new_sets.keys() - old_sets.keys()):
        result.add("setAdded", "review", code)
    for code in sorted(old_sets.keys() & new_sets.keys()):
        for field in changed_fields(old_sets[code], new_sets[code]):
            if field in AUTO_SET_FIELDS:
                result.add(f"setDisplay:{field}", "auto", code)
            else:
                result.add(f"setDescriptor:{field}", "review", code)

    old_printings, new_printings = previous["printings"], candidate["printings"]
    for identity in sorted(old_printings.keys() - new_printings.keys()):
        result.add("printingRemoved", "review", identity)
    families_changed = previous["families"] != candidate["families"]
    for identity in sorted(new_printings.keys() - old_printings.keys()):
        code = new_printings[identity]["set"]
        if code not in old_sets:
            result.add("printingInNewSet", "review", identity)
        elif families_changed:
            result.add("printingAddedWithFamilyChange", "review", identity)
        else:
            result.add("printingAdded", "auto", identity)
    for identity in sorted(old_printings.keys() & new_printings.keys()):
        for field in changed_fields(old_printings[identity], new_printings[identity]):
            level = "auto" if field in AUTO_PRINTING_FIELDS else "review"
            result.add(f"printingField:{field}", level, identity)

    if families_changed:
        changed = sorted(key for key in previous["families"].keys() | candidate["families"].keys()
                         if previous["families"].get(key) != candidate["families"].get(key))
        for key in changed:
            result.add("printingFamilies", "review", key)
    for key in sorted(previous["migrations"].keys() | candidate["migrations"].keys()):
        if previous["migrations"].get(key) != candidate["migrations"].get(key):
            result.add("migrations", "review", key)
    if previous["unresolvedPublishedIDs"] != candidate["unresolvedPublishedIDs"]:
        result.add("unresolvedPublishedIDs", "review", {
            "added": sorted(set(candidate["unresolvedPublishedIDs"]) - set(previous["unresolvedPublishedIDs"])),
            "removed": sorted(set(previous["unresolvedPublishedIDs"]) - set(candidate["unresolvedPublishedIDs"])),
        })

    # Oracle rows follow printings. A new Oracle card, or a set code gained by
    # an added printing, rides along with that addition; anything else about an
    # existing Oracle card is an identity change.
    added_codes = defaultdict(set)
    for identity in new_printings.keys() - old_printings.keys():
        added_codes[new_printings[identity]["oracleKey"]].add(new_printings[identity]["set"])
    old_cards, new_cards = previous["cards"], candidate["cards"]
    for key in sorted(old_cards.keys() - new_cards.keys()):
        result.add("oracleRemoved", "review", key)
    for key in sorted(new_cards.keys() - old_cards.keys()):
        # Each change name keeps one class, so a mixed day reports both names.
        if key in added_codes and all(code in old_sets for code in new_cards[key]["setCodes"]):
            result.add("oracleAdded", "auto", key)
        else:
            result.add("oracleAddedNeedsReview", "review", key)
    for key in sorted(old_cards.keys() & new_cards.keys()):
        for field in changed_fields(old_cards[key], new_cards[key]):
            if field == "setCodes":
                gained = set(new_cards[key]["setCodes"]) - set(old_cards[key]["setCodes"])
                lost = set(old_cards[key]["setCodes"]) - set(new_cards[key]["setCodes"])
                if not lost and gained <= added_codes[key] and gained <= old_sets.keys():
                    result.add("oracleSetCodes", "auto", key)
                else:
                    result.add("oracleSetCodesNeedsReview", "review", key)
            else:
                result.add(f"oracleField:{field}", "review", key)
    return result.report()


def load(tree):
    manifest = json.loads((tree / "manifest.json").read_bytes())
    payload = manifest
    if "signature" in manifest:
        raise ValueError("Classify unsigned trees; sign the candidate after classification")
    return load_and_reassemble_magic_v2(tree), payload["policyVersion"]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--previous", type=Path, required=True, help="Unsigned tree of the published revision")
    parser.add_argument("--candidate", type=Path, required=True, help="Unsigned candidate tree")
    parser.add_argument("--output", type=Path, help="Write the full report here")
    args = parser.parse_args(argv)
    try:
        previous, previous_policy = load(args.previous)
        candidate, candidate_policy = load(args.candidate)
        report = classify(previous, candidate, previous_policy=previous_policy, candidate_policy=candidate_policy)
    except (OSError, KeyError, TypeError, ValueError) as error:
        print(f"Magic change classifier: {error}", file=sys.stderr)
        return 2
    if args.output:
        args.output.write_bytes(canonical_bytes(report))
    print(report["class"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
