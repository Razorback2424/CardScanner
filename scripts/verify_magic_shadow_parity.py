#!/usr/bin/env python3
"""Automated Stage 4 (PR 4.10) source-to-tree shadow comparison for Magic v2.

Compares a Magic v2 tree against a same-day Scryfall capture across:
- Set directory (Browse-eligible, scanner-eligible, and routed child sets)
- Browse membership (every English paper printing in a Browse-eligible set)
- Scan resolution by (set, collector_number)
- Routing kind and parent set links

For Swift local-reader vs. legacy-live rule comparison across all bundled
printings, see `Stage4MagicDeliveryDrillTests.testAutomatedShadowParityComparesLocalReaderAgainstLegacyLiveRules`.

Offline only; makes no live network requests.
"""

import argparse
from collections import defaultdict
import json
from pathlib import Path
import sys

from build_magic_catalog import bulk_rows, load_and_reassemble_magic_v2, read_json, scope_exclusion
from catalog_sharding import canonical_bytes, limits_for_game


LIMITS = limits_for_game("magic")


def canonical_provider_collector_number(number: str) -> str:
    """Mirror ScryfallService.canonicalProviderCollectorNumber."""
    cleaned = number.strip()
    if cleaned.startswith("#"):
        cleaned = cleaned[1:].strip()
    stripped = cleaned.lstrip("0")
    if not stripped:
        return "0" if cleaned else ""
    if not stripped[0].isdigit() and cleaned[0] == "0":
        return "0" + stripped
    return stripped.lower()


def verify_tree_shadow_parity(assembled, *, source=None, descriptors=None):
    sets = assembled["sets"]
    printings = assembled["printings"]
    families = assembled["families"]

    browse_codes = {code for code, desc in sets.items() if desc.get("browseEnabled")}
    scan_codes = {code for code, desc in sets.items() if desc.get("scanEnabled")}
    routed_codes = {code for code, desc in sets.items() if desc.get("routingKind")}

    # 1. Routing integrity: every routed child must name an existing parent set.
    routing_errors = []
    for code in sorted(routed_codes):
        parent = (sets[code].get("parentSetCode") or "").lower()
        if not parent or parent not in sets:
            routing_errors.append(f"{code}: missing routing parent {parent!r}")

    # Build local lookup indexes mirroring MagicCatalogV2.
    by_set_id = defaultdict(dict)
    by_set_number = defaultdict(lambda: defaultdict(set))
    for identity, row in printings.items():
        code = row["set"].lower()
        by_set_id[code][identity.lower()] = row
        num = canonical_provider_collector_number(row["collector_number"])
        by_set_number[code][num].add(identity.lower())

    browse_checked = 0
    scan_checked = 0
    browse_mismatches = []
    scan_mismatches = []
    directory_mismatches = []

    if source is not None:
        raw_sets_doc = read_json(source / "sets.json")
        if raw_sets_doc.get("object") != "list" or raw_sets_doc.get("has_more") is not False:
            raise ValueError("Magic set directory is incomplete")
        raw_sets = {row["code"].lower(): row for row in raw_sets_doc["data"] if not row.get("digital")}

        if descriptors is not None:
            expected_codes = {row["code"].lower() for row in descriptors}
            if expected_codes != set(sets):
                directory_mismatches.append(
                    f"set codes differ: expected {len(expected_codes)}, got {len(sets)}"
                )
            for row in descriptors:
                code = row["code"].lower()
                actual = sets.get(code)
                if actual is None:
                    continue
                for field in ("browseEnabled", "scanEnabled", "routingKind", "parentSetCode"):
                    if actual.get(field) != row.get(field):
                        directory_mismatches.append(f"{code}: {field} mismatch")

        for code in sorted(routed_codes):
            raw = raw_sets.get(code)
            if raw is None:
                routing_errors.append(f"{code}: routed child absent from source /sets")
                continue
            expected_parent = (raw.get("parent_set_code") or "").lower()
            actual_parent = (sets[code].get("parentSetCode") or "").lower()
            if expected_parent != actual_parent:
                routing_errors.append(f"{code}: parent {actual_parent!r} != source {expected_parent!r}")

        for row in bulk_rows(source):
            if scope_exclusion(row):
                continue
            code = row["set"].lower()
            identity = row["id"].lower()
            number = canonical_provider_collector_number(row["collector_number"])
            if code in browse_codes:
                browse_checked += 1
                if identity not in by_set_id[code]:
                    browse_mismatches.append(f"{code}/{identity}")
            if code in scan_codes or code in routed_codes:
                scan_checked += 1
                if identity not in by_set_number[code].get(number, ()):
                    scan_mismatches.append(f"{code} #{row['collector_number']} ({identity})")
    else:
        for identity, row in printings.items():
            code = row["set"].lower()
            ident = identity.lower()
            number = canonical_provider_collector_number(row["collector_number"])
            if code in browse_codes:
                browse_checked += 1
                if ident not in by_set_id[code]:
                    browse_mismatches.append(f"{code}/{ident}")
            if code in scan_codes or code in routed_codes:
                scan_checked += 1
                if ident not in by_set_number[code].get(number, ()):
                    scan_mismatches.append(f"{code} #{row['collector_number']} ({ident})")

    # Verify every printing family member resolves in its set shard.
    family_mismatches = []
    for key, family in sorted(families.items()):
        for member in family["members"]:
            code = member["setCode"].lower()
            ident = member["id"].lower()
            if ident not in by_set_id[code]:
                family_mismatches.append(f"{key} -> {code}/{ident}")

    report = {
        "sets": len(sets),
        "browseSets": len(browse_codes),
        "scannerSets": len(scan_codes),
        "routedChildSets": len(routed_codes),
        "browsePrintingsChecked": browse_checked,
        "scanPrintingsChecked": scan_checked,
        "printingFamiliesChecked": len(families),
        "mismatches": {
            "directory": directory_mismatches[:20],
            "routing": routing_errors[:20],
            "browse": browse_mismatches[:20],
            "scan": scan_mismatches[:20],
            "families": family_mismatches[:20],
        },
        "mismatchCounts": {
            "directory": len(directory_mismatches),
            "routing": len(routing_errors),
            "browse": len(browse_mismatches),
            "scan": len(scan_mismatches),
            "families": len(family_mismatches),
        },
    }
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tree", type=Path, required=True, help="Unsigned or signed Magic v2 tree")
    parser.add_argument("--source", type=Path, required=True, help="Same-day Scryfall capture directory")
    parser.add_argument("--descriptors", type=Path, help="Swift describe-paper-sets JSON output")
    parser.add_argument("--output", type=Path, help="Optional path for JSON report")
    args = parser.parse_args(argv)
    try:
        assembled = load_and_reassemble_magic_v2(args.tree, allow_unverified_envelope_structure=True)
        descriptors = read_json(args.descriptors) if args.descriptors else None
        report = verify_tree_shadow_parity(assembled, source=args.source, descriptors=descriptors)
    except (OSError, KeyError, TypeError, ValueError) as error:
        print(f"Magic shadow parity: {error}", file=sys.stderr)
        return 1
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_bytes(canonical_bytes(report))
    total_mismatches = sum(report["mismatchCounts"].values())
    print(
        f"Magic shadow parity: {report['browseSets']} browse sets, {report['scannerSets']} scanner sets, "
        f"{report['routedChildSets']} routed children, {report['browsePrintingsChecked']} browse printings, "
        f"{report['scanPrintingsChecked']} scan printings, {total_mismatches} mismatches"
    )
    if total_mismatches:
        print(json.dumps(report["mismatches"], indent=2), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
