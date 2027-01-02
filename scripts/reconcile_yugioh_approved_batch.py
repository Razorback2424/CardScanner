#!/usr/bin/env python3
"""Apply the Jan 1 Yu-Gi-Oh! owner decisions to the pinned review ledger."""

import argparse
from collections import Counter, defaultdict
from hashlib import sha256
import json
from pathlib import Path
import sys

import catalog_exceptions


APPROVAL = Path(__file__).with_name("yugioh_20270101_approved_rows.json")
# Every approved batch a rebuild must keep. A closure recorded only in a signed seed reopens on the next rebuild.
REBUILD_APPROVALS = (Path(__file__).with_name("yugioh_20261229_approved_rows.json"), APPROVAL,
                     Path(__file__).with_name("yugioh_20270102_approved_rows.json"))


def evidence_fingerprints(codes, seed, products, cards, reference_inventory):
    """Fingerprint the exact code's source rows and physical printing family."""
    source = defaultdict(list)
    market = defaultdict(list)
    printings = defaultdict(list)
    references = {}
    for card in cards:
        for entry in card.get("card_sets", []):
            code = entry["set_code"]
            if code in codes:
                source[code].append((card["id"], card["name"], entry["set_name"], entry["set_rarity"]))
    for group in products.values():
        for product in group:
            numbers = tuple(sorted(field["value"].strip().upper()
                                   for field in product.get("extendedData", []) if field["name"] == "Number"))
            if not codes.intersection(numbers):
                continue
            rarities = tuple(sorted(field["value"].strip()
                                   for field in product["extendedData"] if field["name"] == "Rarity"))
            observation = (product["productId"], product.get("groupId"), product.get("categoryId"),
                           product["name"], numbers, rarities)
            for code in codes.intersection(numbers):
                market[code].append(observation)
    for release in (reference_inventory or {}).get("releases", []):
        for code, passcode, name, rarity in release["rows"]:
            if code in codes:
                references[code] = (release["groupID"], release.get("sourceSHA256"), passcode, name, rarity)
    for entry in seed["printings"] + seed.get("referencePrintings", []):
        if (code := entry["c"]) in codes:
            canonical = seed["cards"][entry["k"]]
            printings[code].append((entry["g"], entry.get("p") or 0, entry["pn"], entry["r"],
                                    entry.get("art") or "", canonical["sourceID"], canonical["n"],
                                    entry.get("ir") or ""))
    return {
        code: sha256(json.dumps([sorted(source[code]), sorted(market[code]), sorted(printings[code]),
                                 references.get(code)], ensure_ascii=False).encode()).hexdigest()
        for code in codes
    }


def apply_to_rebuild(seed, incomplete, products, cards, reference_inventory, approval):
    """Resolve only the reviewed reasons whose exact evidence survives this rebuild."""
    rules = {code: reasons for entries in approval["closureRules"].values() for code, reasons in entries.items()}
    rules.update(approval.get("placeholderFollowup", {}))
    fingerprints = evidence_fingerprints(set(rules), seed, products, cards, reference_inventory)
    passed = {code for code, expected in approval["codeEvidenceSHA256"].items()
              if fingerprints[code] == expected}
    for code in passed:
        incomplete[code].difference_update(rules[code])
    resolved = passed - {code for code, reasons in incomplete.items() if reasons}
    for entry in seed["printings"] + seed.get("referencePrintings", []):
        if entry["c"] in resolved and entry.get("p") is not None:
            entry["correspondence"] = "exactOrScopedTaxonomy"
    seed["incompleteCodes"] = sorted(code for code, reasons in incomplete.items() if reasons)
    return passed


def pinned_bytes(path, expected):
    raw = path.read_bytes()
    if sha256(raw).hexdigest() != expected:
        raise ValueError(f"Approved input changed: {path}")
    return raw


def reconcile(rows, seed, approval):
    approved = {
        (code, reason)
        for rules in approval["closureRules"].values()
        for code, reasons in rules.items()
        for reason in reasons
    }
    storage = {
        code: category
        for category, codes in approval["storageDeferrals"].items()
        for code in codes
    }
    by_key = {(entry["identity"], entry["reason"]): entry for entry in rows}
    closed_codes = {code for code, _ in approved}
    storage_rows = sum(code in storage for code, _ in by_key)
    if (len(rows) != 1344 or len(approved) != 470 or len(closed_codes) != 362
            or len(storage) != 57 or storage_rows != 113
            or not approved <= by_key.keys() or closed_codes & storage.keys()
            or not closed_codes <= set(seed["incompleteCodes"])
            or len(set(seed["autoEligibleCodes"])) != 720
            or any(entry["game"] != "yugioh" for entry in rows)):
        raise ValueError("Approved Yu-Gi-Oh! baseline or decision counts differ")
    if any(code in closed_codes and (code, reason) not in approved for code, reason in by_key):
        raise ValueError("An approved code still has an unapproved reason")

    pending = []
    for key, entry in by_key.items():
        if key in approved:
            continue
        if category := storage.get(entry["identity"]):
            entry = {**entry, "evidence": {**entry["evidence"], "storageDeferral": {
                "category": category, "status": "deferredUntilAfterLaunch",
                "approvedBy": "Sean", "approvedOn": approval["approvalDate"],
            }}}
        pending.append(entry)
    pending_keys = {(entry["identity"], entry["reason"]) for entry in pending}
    if len(pending) != 874 or pending_keys != by_key.keys() - approved:
        raise ValueError("Approved Yu-Gi-Oh! replay changed another reason")
    return pending, dict(sorted(Counter(reason for _, reason in approved).items()))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("ledger", "seed", "capture", "australian-evidence", "output"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        if args.output.exists() or args.output.is_symlink():
            raise ValueError("Use a new output path for the ledger")
        raw_approval = APPROVAL.read_bytes()
        approval = json.loads(raw_approval)
        for base, pins in ((args.capture, approval["captureSHA256"]),
                           (args.australian_evidence, approval["australianCaptureSHA256"])):
            for name, expected in pins.items():
                pinned_bytes(base / name, expected)
        baseline = json.loads(pinned_bytes(args.ledger, approval["ledgerSHA256"]))
        seed = json.loads(pinned_bytes(args.seed, approval["seedSHA256"]))
        rows = baseline["rows"]
        catalog_exceptions.validate(rows)
        pending, reasons = reconcile(rows, seed, approval)
        document = catalog_exceptions.write_ledger(args.output, pending, source={
            **baseline["source"],
            "approvalSHA256": sha256(raw_approval).hexdigest(),
            "baselineLedgerSHA256": approval["ledgerSHA256"],
            "signedSeedSHA256": approval["seedSHA256"],
            "closedByReason": reasons,
            "storageDeferredRows": 113,
        })
        print(json.dumps(document["summary"], sort_keys=True))
    except (KeyError, OSError, TypeError, ValueError) as error:
        print(f"Yu-Gi-Oh! approved batch: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
