#!/usr/bin/env python3
"""Revalidate the approved December 29 correspondence batch against retained inputs."""

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import re
import zipfile

import build_yugioh_catalog as catalog
import catalog_exceptions
from yugioh_catalog_v2 import transition_problems


ARCHIVE_SHA256 = (
    "70817b212b29eab512df0c86fab0c9e039976d34879b11f745dcdd6b48f3e161",
    "e3daf7a75847cf90d63505d297c5ac343c9fcde3ba843425c24255ae0dd6d877",
)
IDENTITY_RECORDS = "catalog-research-all-games/onepiece-yugioh/yugioh-identity-problems.json"
LART_CHECKLIST = "catalog-research-all-games/onepiece-yugioh/yugipedia-raw/LART.txt"
HAC1_COMMON_ERRORS = {"HAC1-EN001", "HAC1-EN003", "HAC1-EN028", "HAC1-EN119"}
RARITY_ART_LABEL = re.compile(r" \((?:standard art|extended art)\)$", re.IGNORECASE)
LART_RELEASE = re.compile(r"The Lost Art Promotion(?: 20(?:20|21|22|23|24|25))?(?: [A-Z])?")


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def archive_records(path, expected_sha, companion=False):
    if digest(path.read_bytes()) != expected_sha:
        raise ValueError(f"Source ZIP hash mismatch: {path.name}")
    with zipfile.ZipFile(path) as archive:
        names = [IDENTITY_RECORDS] if companion else [
            name for name in archive.namelist()
            if re.fullmatch(r"catalog-research-all-games/onepiece-yugioh/yugioh-[^/]+\.json", name)
        ]
        return [dict(row, archiveFile=name) for name in names
                for row in json.loads(archive.read(name))["records"]]


def approved_records(archive_a, archive_b):
    a = archive_records(archive_a, ARCHIVE_SHA256[0])
    b = archive_records(archive_b, ARCHIVE_SHA256[1], companion=True)
    with zipfile.ZipFile(archive_a) as archive:
        checklist = archive.read(LART_CHECKLIST).decode()
    if "{{Set list|region=EN|rarities=Ultra Rare|" not in checklist:
        raise ValueError("The archived Lost Art list lacks its English Ultra Rare scope")
    lart = {code: catalog.norm(title.split(" //", 1)[0].strip())
            for code, title in re.findall(r"(LART-EN\d{3}); (.*?)(?= LART-EN\d{3};|\}\}|$)", checklist)}
    ready_a = {row["identity"] for row in a if row["recommend"] == "apply"}
    held_a = {row["identity"] for row in a if row["recommend"] == "hold"}
    if len(ready_a) != 646 or len(held_a) != 280:
        raise ValueError("The original handoff has unexpected ready or held code counts")
    held = held_a | {"GENF-EN044"}
    records = defaultdict(list)
    for row in a + b:
        code = row["identity"]
        if row["recommend"] == "apply" and code not in held and code != "UP01-EN045":
            records[code].append(row)
    return records, held, lart


def retained_products(capture, codes):
    root = capture / "tcgcsv"
    groups = {group["groupId"]: group["name"] for group in
              json.loads((root / "groups.json").read_bytes())["results"]}
    products = defaultdict(dict)
    taxonomy = {rule["groupID"]: rule["expectedProductsSHA256"]
                for rule in catalog.CORRESPONDENCE_RULES["rules"]}
    verified_taxonomy = set()
    for gid, group in groups.items():
        raw = (root / f"{gid}-products.json").read_bytes()
        if taxonomy.get(gid) == digest(raw):
            verified_taxonomy.add(gid)
        for product in json.loads(raw)["results"]:
            fields = defaultdict(set)
            for field in product.get("extendedData", []):
                fields[field["name"]].add(field["value"].strip())
            numbers = {code.upper() for code in fields["Number"]}
            for code in numbers & codes:
                pid = product["productId"]
                if (pid in products[code] or len(numbers) != 1 or len(fields["Rarity"]) != 1
                        or product.get("groupId") != gid or product.get("categoryId") != 2):
                    products[code][pid] = None
                    continue
                rarity, = fields["Rarity"]
                physical = catalog.corresponding_rarity(gid, code, rarity) if gid in verified_taxonomy else rarity
                products[code][pid] = (gid, group, product["name"], rarity, physical)
    return products


def normalized_rarity(rarity):
    return catalog.norm(RARITY_ART_LABEL.sub("", rarity))


def reviewed_family(code, records, products):
    """Bind each reviewed printing to a unique exact captured product."""
    verified = set()
    names = set()
    source_ids = set()
    for row in records:
        if row.get("confidence") != "high" or not row.get("sources"):
            return None, "research lacks high-confidence evidence"
        names.add(catalog.norm(row["name"]))
        if row.get("ygoprodeck"):
            source_ids.add(row["ygoprodeck"])
        printed = row["printed"]
        if isinstance(printed, dict):
            if printed.get("code") != code:
                return None, "research printed code disagrees"
            rarities = printed.get("rarities") or printed.get("konamiRarities") or printed.get("versions")
            rarities = rarities or [printed.get("rarity", "")]
        else:
            rarities = [printed]
        witnesses = row.get("product")
        if not witnesses:
            # Code-level notes corroborate the independently checked product rows.
            continue
        for witness in witnesses if isinstance(witnesses, list) else [witnesses]:
            pid = int(witness["id"])
            if not (actual := products.get(pid)):
                return None, "missing, duplicate, or conflicting capture product"
            _, group, title, rarity, physical = actual
            if (witness["title"] != title
                    or (witness.get("group") is not None and witness["group"] != group)):
                return None, "captured product title or group disagrees"
            market_rarity = witness.get("tcgplayerRarity") or witness.get("rarity")
            if market_rarity and normalized_rarity(market_rarity) != normalized_rarity(rarity):
                return None, "captured marketplace rarity disagrees"
            reported = [witness["printing"]] if witness.get("printing") else rarities
            accepted = {normalized_rarity(rarity), normalized_rarity(physical)}
            if code.startswith("HAC1-"):
                # The companion handoff records the exact marketplace label
                # followed by its already scoped Duel Terminal equivalent.
                reported = [value.split(" (Duel Terminal ", 1)[0] for value in reported]
            if not accepted.intersection(normalized_rarity(value) for value in reported):
                return None, "printed rarity differs from captured or reviewed taxonomy"
            verified.add(pid)
    if not verified or verified != set(products):
        return None, "research covers only part of the captured printing family"
    return (names, source_ids), None


def product_families(seed, codes):
    families = defaultdict(list)
    for row in catalog.all_printings(seed):
        if row["c"] in codes:
            families[row["c"]].append(row)
    return families


def same_family(family, products):
    return (len(family) == len(products) and all(not row["ir"] for row in family)
            and {(row.get("p"), row["g"], row["pn"], row["r"]) for row in family} ==
            {(pid, group, title, rarity) for pid, (group, _, title, rarity, _) in products.items()})


def validated_reasons(code, records, proof, products, raw_source, source_names, lart):
    names, reviewed_source_ids = proof
    # A non-printing placeholder contributes no rarity or artwork. A published
    # canonical identity is separately checked before projecting the result.
    source = {row for row in raw_source if row[2].lower() not in catalog.INVALID_RARITIES}
    physical = {catalog.norm(product[4]) for product in products.values()}
    lart_witness = (lart.get(code) in names and len(products) == 1 and physical == {"ultra rare"}
                    and all(gid == 2196 and group == "The Lost Art Promotion"
                            for gid, group, _, _, _ in products.values()))
    if lart_witness and any("lists every LART code as Ultra Rare only" in row.get("ygoprodeckRowNote", "")
                            for row in records):
        source = {row for row in source if row[1:] != ("The Lost Art Promotion (series)", "Common")}
    if code in HAC1_COMMON_ERRORS and "common" not in physical and any(
            row["archiveFile"] == IDENTITY_RECORDS and "extra 'Common' row" in row["change"] for row in records):
        source = {row for row in source if row[1:] != ("Hidden Arsenal: Chapter 1", "Common")}

    if any(cid not in reviewed_source_ids and source_names.get(cid) not in names for cid, _, _ in source):
        return set(), "secondary source disagrees on the card name"
    result = {"nameMismatch"}
    source_rarities = {catalog.norm(catalog.source_physical_rarity(rarity)) for _, _, rarity in source}
    if source_rarities <= physical:
        result.add("rarityShortfall")
    if all(any((catalog.norm(release) in catalog.release_names(gid, group, code)
                or (lart_witness and LART_RELEASE.fullmatch(release)))
               and catalog.norm(catalog.source_physical_rarity(rarity)) == catalog.norm(printed)
               for gid, group, _, _, printed in products.values())
           for _, release, rarity in source):
        result.update(("printingCorrespondenceGap", "unreviewedCorrespondence"))
        if len(source) <= len(products):
            result.add("printingShortfall")
    return result, None


def apply_research(parent, replay, ledger, capture, records, lart):
    codes = set(records)
    products = retained_products(capture, codes)
    replay_families = product_families(replay, codes)
    parent_families = product_families(parent, codes)
    source_names = {}
    sources = defaultdict(set)
    for card in json.loads((capture / "ygoprodeck/cardinfo.json").read_bytes())["data"]:
        source_names[card["id"]] = catalog.norm(card["name"])
        for row in card.get("card_sets", []):
            if (code := row["set_code"]) in codes:
                sources[code].add((card["id"], row["set_name"], row["set_rarity"]))
    open_by_code = defaultdict(set)
    for row in ledger:
        if row["identity"] in codes:
            open_by_code[row["identity"]].add(row["reason"])

    incomplete = set(parent["incompleteCodes"])
    full, closed, detail = set(), set(), {}
    for code, research in sorted(records.items()):
        reasons = open_by_code[code]
        if not reasons:
            detail[code] = {"status": "no open retained reason", "closed": [], "remaining": []}
            continue
        market = products[code]
        proof, blocker = reviewed_family(code, research, market)
        if proof and not same_family(replay_families[code], market):
            blocker = "retained replay cannot represent all reviewed printings distinctly"
        if proof and not blocker and not same_family(parent_families[code], market):
            blocker = "signed parent printing family differs from the retained capture"
        resolved = set()
        if proof and not blocker:
            names, source_ids = proof
            published_names = {catalog.norm(parent["cards"][row["k"]]["n"])
                               for row in parent_families[code] if row.get("canonicalLink") == "linked"}
            if published_names - names and not all(
                    parent["cards"][row["k"]]["sourceID"] in source_ids
                    for row in parent_families[code] if row.get("canonicalLink") == "linked"):
                blocker = "reviewed name would change a published canonical identity"
            else:
                resolved, blocker = validated_reasons(code, research, proof, market, sources[code], source_names, lart)
        resolved &= reasons
        remaining = reasons - resolved
        closed.update((code, reason) for reason in resolved)
        if not remaining:
            full.add(code)
            incomplete.discard(code)
            for row in parent_families[code]:
                row["correspondence"] = "exactOrScopedTaxonomy"
        detail[code] = {
            "status": blocker or ("proved" if not remaining else "additional source or printing evidence required"),
            "closed": sorted(resolved), "remaining": sorted(remaining),
        }
    parent["incompleteCodes"] = sorted(incomplete)
    return closed, full, detail


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("archive-a", "archive-b", "capture", "parent", "replay-seed", "replay-ledger", "out", "report"):
        parser.add_argument("--" + name, required=True, type=Path)
    args = parser.parse_args()
    records, held, lart = approved_records(args.archive_a, args.archive_b)
    parent_raw = args.parent.read_bytes()
    replay_raw = args.replay_seed.read_bytes()
    parent, replay = json.loads(parent_raw), json.loads(replay_raw)
    document = json.loads(args.replay_ledger.read_bytes())
    if document["source"] != {"generation": replay["generation"], "capturedAt": replay["capturedAt"]}:
        raise ValueError("The exception ledger belongs to a different replay")
    ledger = catalog_exceptions.read_ledger(args.replay_ledger)
    inputs = {path.resolve() for path in
              (args.parent, args.replay_seed, args.replay_ledger, args.archive_a, args.archive_b)}
    ledger_out = args.report.with_suffix(".ledger.json")
    targets = {path.resolve() for path in (args.out, args.report, ledger_out)}
    if inputs & targets or len(targets) != 3:
        raise ValueError("Candidate and report must have separate output paths")
    closed, full, detail = apply_research(parent, replay, ledger, args.capture, records, lart)
    parent["generation"] = ""
    parent["generation"] = "yugioh-en-" + digest(catalog.packed(parent))[:12]
    catalog.validate_output(parent, strict=True)
    original = json.loads(parent_raw)
    if problems := transition_problems(original, parent, reviewed_same_snapshot=True):
        raise ValueError("; ".join(problems))
    if original["autoEligibleCodes"] != parent["autoEligibleCodes"] or (
            (set(original["incompleteCodes"]) - set(parent["incompleteCodes"])) & held):
        raise ValueError("The batch changed a held code or automatic eligibility")
    pending = [row for row in ledger if (row["identity"], row["reason"]) not in closed]
    report = {
        "source": {"archiveSHA256": ARCHIVE_SHA256, "parentSHA256": digest(parent_raw),
                   "replaySHA256": digest(replay_raw), "replayLedgerSHA256": digest(args.replay_ledger.read_bytes())},
        "before": catalog_exceptions.summarize(ledger),
        "after": catalog_exceptions.summarize(pending),
        "closedByReason": dict(Counter(reason for _, reason in closed)),
        "closedCodes": sorted(full),
        "newlyClearedSeedCodes": sorted(set(original["incompleteCodes"]) - set(parent["incompleteCodes"])),
        "records": detail,
    }
    args.out.write_bytes(catalog.packed(parent))
    args.report.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    catalog_exceptions.write_ledger(ledger_out, pending, source=report["source"])
    print(f"Research closed {len(closed)} reasons across {len(full)} fully resolved codes")


if __name__ == "__main__":
    main()
