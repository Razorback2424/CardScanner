#!/usr/bin/env python3
"""Build and verify an unsigned Magic v2 candidate from retained source files."""

import argparse
from collections import Counter, defaultdict
import gzip
import hashlib
import json
from pathlib import Path
import re
import sys
from urllib.parse import urlsplit
from uuid import UUID

from build_magic_printing_families import family_index, printings as family_printings
from capture_magic_source import SOURCES
from catalog_sharding import (
    build_manifest_payload, canonical_bytes, limits_for_game, parse_iso_utc, sha256_hex,
    validate_manifest_payload, validate_signed_envelope_bytes, verify_sharded_tree, write_sharded_tree,
)
from magic_approved_bindings import approved_bindings, matches_printing


POLICY_VERSION = "magic-catalog-1"
# Historical scans open only sets released before this day, so no later-dated
# set may hold an earlier printing (see MagicCatalogAdapter.historicalCutoff).
HISTORICAL_CUTOFF = "2014-07-18"
IMAGE_SIZES = ("small", "normal", "large", "art_crop")
PRINTING_REQUIRED = ("id", "set", "collector_number", "layout", "rarity", "frame",
                     "variation", "finishes", "released_at", "oversized")
PRINTING_OPTIONAL = ("frame_effects", "promo_types", "variation_of", "tcgplayer_id", "tcgplayer_etched_id")
CODE = re.compile(r"[a-z0-9]+")
STAMP = re.compile(r"[0-9]+")
DESCRIPTOR_REQUIRED = {"scryfallSetID", "code", "displayName", "setType", "scanEnabled", "browseEnabled"}
DESCRIPTOR_OPTIONAL = {"releaseDate", "printedSize", "cardCount", "iconSVGURL", "parentSetCode", "routingKind"}


def canonical_id(value):
    normalized = str(UUID(value))
    if value != normalized:
        raise ValueError(f"Noncanonical Scryfall UUID: {value!r}")
    return normalized


def read_json(path):
    return json.loads(path.read_bytes())


def directory_rows(path, object_type):
    data = read_json(path)
    if data["object"] != "list" or data["has_more"] is not False or not isinstance(data["data"], list):
        raise ValueError(f"Incomplete provider directory: {path}")
    for row in data["data"]:
        if row["object"] != object_type:
            raise ValueError(f"Unexpected object in {path}")
        yield row


def scope_exclusion(row):
    if row["object"] != "card":
        raise ValueError("Unexpected object in Magic Default Cards")
    if (type(row["digital"]) is not bool or not isinstance(row["lang"], str)
            or not isinstance(row["games"], list) or not all(isinstance(game, str) for game in row["games"])):
        raise ValueError("Invalid Magic printing scope fields")
    if row["digital"]:
        return "digital"
    if row["lang"] != "en":
        return "nonEnglish"
    if "paper" not in row["games"]:
        return "nonPaper"
    return None


def reviewed_card_exclusion(row, reviews):
    """The reviewed reason one exact printing is left out of the ledgers, if any.

    `reviews` maps card IDs to the policy's `cardExclusions`. A review binds the
    set, number and name, and an oversized review holds only while Scryfall still
    marks the card oversized. Otherwise the card stays counted.
    """
    review = reviews.get(row["id"])
    if review is None:
        return None
    if review["type"] != "oversized":
        raise ValueError(f"Unsupported Magic card exclusion: {review['type']!r}")
    bound = (row["set"], row["collector_number"], row["name"]) == (review["set"], review["number"], review["name"])
    return "oversized" if bound and row["oversized"] is True else None


def bulk_rows(path):
    archive = path / SOURCES[2]
    opening = gzip.open if archive.exists() else open
    with opening(archive if archive.exists() else path / "default-cards.jsonl", "rb") as source:
        for line in source:
            if line.strip():
                yield json.loads(line)


def oracle_key(row):
    if row.get("oracle_id") is not None:
        return canonical_id(row["oracle_id"])
    if row.get("layout") != "reversible_card" or len(row.get("card_faces", [])) != 2:
        raise ValueError(f"Missing Oracle identity for {row['id']}")
    return ":".join(sorted(canonical_id(face["oracle_id"]) for face in row["card_faces"]))


def image_url(printing_id, size, face, stamp):
    return (f"https://cards.scryfall.io/{size}/{face}/{printing_id[0]}/"
            f"{printing_id[1]}/{printing_id}.jpg?{stamp}")


def image_stamp(images, printing_id, face):
    if images is None:
        return None
    stamp = urlsplit(images["normal"]).query
    if not STAMP.fullmatch(stamp) or any(images[size] != image_url(printing_id, size, face, stamp)
                                        for size in IMAGE_SIZES):
        raise ValueError(f"Unexpected Scryfall image URLs for {printing_id}, {face}")
    return stamp


def illustrator_credits(row):
    def credited_names(card):
        name = card.get("artist")
        if not isinstance(name, str) or not name.strip():
            return []
        names = name.split(" & ")
        ids = card.get("artist_ids") or []
        return [item.strip() for item in names] if len(names) == len(ids) and all(
            item.strip() for item in names
        ) else [name.strip()]

    faces = [name for face in row.get("card_faces", []) for name in credited_names(face)]
    return list(dict.fromkeys(faces or credited_names(row)))


def compact_printing(row):
    printing = {key: row[key] for key in PRINTING_REQUIRED}
    printing.update({key: row[key] for key in PRINTING_OPTIONAL if row.get(key) is not None})
    key = oracle_key(row)
    printing["oracleKey"] = key
    card = {"id": key, "name": row["name"], "layout": row["layout"]}
    printing_id = canonical_id(row["id"])
    if credits := illustrator_credits(row):
        printing["illustratorCredits"] = credits
    if stamp := image_stamp(row.get("image_uris"), printing_id, "front"):
        printing["imageStamp"] = stamp
    if faces := row.get("card_faces"):
        card["faceNames"] = [face["name"] for face in faces]
        stamps = [image_stamp(face.get("image_uris"), printing_id, "front" if index == 0 else "back")
                  for index, face in enumerate(faces)]
        if any(stamps):
            printing["faceImageStamps"] = stamps
    return printing, card


def validate_printing(row):
    fields = set(row)
    required = set(PRINTING_REQUIRED) | {"oracleKey"}
    if not required <= fields or fields - required - set(PRINTING_OPTIONAL) - {
        "imageStamp", "faceImageStamps", "illustratorCredits",
    }:
        raise ValueError(f"Unexpected or missing Magic printing fields for {row.get('id')}")
    canonical_id(row["id"])
    for key in ("collector_number", "layout", "rarity", "frame", "released_at"):
        if not isinstance(row[key], str) or not row[key]:
            raise ValueError(f"Invalid Magic printing field {key} for {row['id']}")
    for key in ("variation", "oversized"):
        if type(row[key]) is not bool:
            raise ValueError(f"Invalid Magic printing field {key} for {row['id']}")
    for key in ("frame_effects", "promo_types", "finishes", "illustratorCredits"):
        if key in row and (not isinstance(row[key], list)
                           or not all(isinstance(value, str) and value for value in row[key])):
            raise ValueError(f"Invalid Magic printing field {key} for {row['id']}")
    finishes = row["finishes"]
    if not finishes or len(set(finishes)) != len(finishes) or set(finishes) - {"nonfoil", "foil", "etched"}:
        raise ValueError(f"Unknown or duplicate finish for {row['id']}")
    for key in ("tcgplayer_id", "tcgplayer_etched_id"):
        if key in row and (type(row[key]) is not int or row[key] <= 0):
            raise ValueError(f"Invalid marketplace ID for {row['id']}")
    if "variation_of" in row:
        canonical_id(row["variation_of"])
    stamps = row.get("faceImageStamps", [])
    if not isinstance(stamps, list) or len(stamps) > 2:
        raise ValueError(f"Invalid Magic face image stamps for {row['id']}")
    for stamp in [row.get("imageStamp"), *stamps]:
        if stamp is not None and (not isinstance(stamp, str) or not STAMP.fullmatch(stamp)):
            raise ValueError(f"Invalid Magic image stamp for {row['id']}")


def tile_artwork(rows):
    hints = []
    for row in rows:
        stamp = row.get("imageStamp") or next(iter(row.get("faceImageStamps", [])), None)
        if stamp:
            hints.append({"id": row["id"], "face": "front", "stamp": stamp})
        if len(hints) == 3:
            break
    return hints


def set_illustrators(rows):
    return sorted({artist for row in rows for artist in row.get("illustratorCredits", [])})


def index_sets(descriptors):
    by_code = {}
    ids = set()
    for descriptor in descriptors:
        code = descriptor["code"].lower()
        set_id = canonical_id(descriptor["scryfallSetID"])
        fields = descriptor.keys()
        if (not CODE.fullmatch(code) or code in by_code or set_id in ids
                or not DESCRIPTOR_REQUIRED <= fields
                or fields - DESCRIPTOR_REQUIRED - DESCRIPTOR_OPTIONAL - {"tileArtwork", "illustrators"}
                or type(descriptor["browseEnabled"]) is not bool
                or type(descriptor["scanEnabled"]) is not bool):
            raise ValueError(f"Invalid or duplicate Magic set descriptor for {code}")
        by_code[code] = descriptor
        ids.add(set_id)
    return by_code


def validate_families(families, printings):
    for key, family in families.items():
        members = family["members"]
        oracle = canonical_id(family["oracleID"])
        if len(members) < 2 or len({member["id"] for member in members}) != len(members):
            raise ValueError(f"Incomplete or duplicate Magic printing family {key}")
        for member in members:
            row = printings.get(member["id"])
            if (row is None or row["oracleKey"] != oracle or row["set"] != member["setCode"]
                    or row["collector_number"] != member["collectorNumber"]):
                raise ValueError(f"Magic printing family {key} does not match {member['id']}")


def capture_receipt(source):
    receipt = read_json(source / "receipt.json")
    parse_iso_utc(receipt["updated_at"], field_name="Magic bulk updated_at")
    if set(receipt["sha256"]) != set(SOURCES):
        raise ValueError("Incomplete Magic capture receipt")
    for name, expected in receipt["sha256"].items():
        digest = hashlib.sha256()
        with (source / name).open("rb") as stream:
            while chunk := stream.read(1024 ** 2):
                digest.update(chunk)
        if digest.hexdigest() != expected:
            raise ValueError(f"Magic capture digest mismatch for {name}")
    return receipt


def capture_families(source):
    """The capture's own ambiguous footer families, through its UTC date, so
    every revision ships families as current as its printings."""
    through = parse_iso_utc(read_json(source / "receipt.json")["updated_at"],
                            field_name="Magic bulk updated_at").date().isoformat()
    sets = {row["code"]: row for row in read_json(source / "sets.json")["data"]}
    return family_index(family_printings(source / "default-cards.jsonl.gz", through)[0], sets)


def migration_rows(source, prior, published_ids, current_ids):
    # Installed apps refuse a revision that drops a migration they already
    # applied, so an ID that comes back as a printing needs a human decision.
    revived = sorted(prior.keys() & set(current_ids))
    if revived:
        raise ValueError(f"Previously migrated Scryfall IDs are printings again: {', '.join(revived[:5])}")
    available = dict(prior)
    observed = set()
    for row in directory_rows(source / "migrations.json", "migration"):
        old = canonical_id(row["old_scryfall_id"])
        strategy = row["migration_strategy"]
        target = row.get("new_scryfall_id")
        if old in observed or strategy not in {"merge", "delete"} or (strategy == "delete" and target):
            raise ValueError(f"Invalid or duplicate Scryfall migration for {old}")
        observed.add(old)
        value = {"strategy": strategy}
        if strategy == "merge":
            value["target"] = canonical_id(target)
        available[old] = value
    selected = {}
    for old in sorted(published_ids | prior.keys()):
        node = old
        seen = set()
        while node in available and node not in current_ids:
            if node in seen:
                raise ValueError(f"Scryfall migration cycle for {old}")
            seen.add(node)
            selected[node] = available[node]
            node = available[node].get("target")
    return selected


def build_magic_v2(source, descriptors, families, *, revision=1, previous=None, approved_removals=None,
                   parent=None):
    receipt = capture_receipt(source)
    metadata = index_sets(descriptors)
    groups = defaultdict(list)
    memberships = defaultdict(set)
    cards, printings = {}, {}
    excluded = Counter()
    bindings = approved_bindings()
    for row in bulk_rows(source):
        if reason := scope_exclusion(row):
            excluded[reason] += 1
            continue
        printing, card = compact_printing(row)
        if (binding := bindings.get(printing["id"])) and matches_printing(row, binding):
            printing["tcgplayer_id"] = binding["productID"]
            printing.pop("tcgplayer_etched_id", None)
        validate_printing(printing)
        code, identity, key = printing["set"], printing["id"], card["id"]
        if code not in metadata or metadata[code]["scryfallSetID"] != row["set_id"] or identity in printings:
            raise ValueError(f"Duplicate Magic printing or missing set descriptor: {identity}")
        if cards.setdefault(key, card) != card:
            raise ValueError(f"Conflicting Oracle name, layout or face order for {identity}: {key}")
        memberships[key].add(code)
        groups[code].append(printing)
        printings[identity] = printing
    if not printings:
        raise ValueError("No English paper Magic printings")
    validate_families(families, printings)
    for key, card in cards.items():
        card["setCodes"] = sorted(memberships[key])
    for code, rows in groups.items():
        rows.sort(key=lambda row: row["id"])
    prior_migrations = previous["migrations"] if previous else {}
    prior_ids = (previous["printings"].keys() | set(previous["unresolvedPublishedIDs"])) if previous else set()
    migrations = migration_rows(source, prior_migrations, prior_ids, printings.keys())
    missing = prior_ids - printings.keys() - migrations.keys()
    # A published ID that vanishes without a Scryfall migration would orphan
    # saved rows, so each new one needs an explicit, reasoned approval.
    approved_removals = approved_removals or {}
    already_open = set(previous.get("unresolvedPublishedIDs", ())) if previous else set()
    unapproved = sorted(missing - already_open - approved_removals.keys())
    if unapproved:
        raise ValueError(f"{len(unapproved)} published Magic printings vanished without a migration, "
                         f"first {unapproved[0]}. Approve each with a reason in --approved-removals.")
    if any(not isinstance(reason, str) or not reason.strip() for reason in approved_removals.values()):
        raise ValueError("Every approved Magic removal needs a reason")
    manifest_data = {
        "schemaVersion": 1,
        "policyVersion": POLICY_VERSION,
        "source": receipt,
        "sets": [{**descriptor, "illustrators": set_illustrators(groups.get(code, ())),
                  "tileArtwork": tile_artwork(groups.get(code, ()))
                  if descriptor["browseEnabled"] else []} for code, descriptor in sorted(metadata.items())],
    }
    partitions = [
        ("meta", "metadata", manifest_data),
        ("cards", "cards", [cards[key] for key in sorted(cards)]),
        ("supplement:printing-families", "supplement", {"families": families}),
        ("supplement:migrations", "supplement", {
            "migrations": migrations, **({"unresolvedPublishedIDs": sorted(missing)} if missing else {}),
        }),
    ]
    partitions.extend((f"set:{code}", "set", rows) for code, rows in sorted(groups.items()))
    entries, shards = [], {}
    for shard_id, kind, value in partitions:
        raw = canonical_bytes(value)
        digest = sha256_hex(raw)
        path = f"magic/v2/shards/{digest}.json"
        entries.append({"id": shard_id, "kind": kind, "path": path, "sha256": digest, "bytes": len(raw)})
        shards[path] = raw
    ancestry = {}
    if parent is not None:
        ancestry = {
            "parent_revision": parent["revision"],
            "parent_manifest_sha256": parent["sha256"],
            "ancestors": {**parent["ancestors"], str(parent["revision"]): parent["sha256"]},
        }
    manifest = build_manifest_payload(
        game="magic", revision=revision, status="bundled", generation=f"magic-v2-{revision}",
        policy_version=POLICY_VERSION, captured_at=receipt["updated_at"], shard_entries=entries,
        summary={"printingCount": len(printings), "oracleCount": len(cards), "setCount": len(metadata)},
        **ancestry,
    )
    report = {
        "perSet": {code: len(rows) for code, rows in sorted(groups.items())},
        "excluded": dict(excluded),
        "withoutMarketplaceID": sum("tcgplayer_id" not in row and "tcgplayer_etched_id" not in row
                                    for row in printings.values()),
        "removedWithoutMigration": sorted(missing),
        "approvedRemovals": {identity: approved_removals[identity]
                             for identity in sorted(missing & approved_removals.keys())},
    }
    return manifest, shards, report


def validate_magic_v2_assembled(manifest, shards):
    if manifest["game"] != "magic" or manifest["policyVersion"] != POLICY_VERSION:
        raise ValueError("Unsupported Magic v2 policy")
    entries = {entry["id"]: entry["kind"] for entry in manifest["shards"]}
    required = {"meta": "metadata", "cards": "cards",
                "supplement:printing-families": "supplement", "supplement:migrations": "supplement"}
    if any(entries.get(key) != kind for key, kind in required.items()):
        raise ValueError("Missing Magic v2 required shard")
    meta = json.loads(shards["meta"])
    if meta["schemaVersion"] != 1 or meta["policyVersion"] != POLICY_VERSION:
        raise ValueError("Unsupported Magic v2 metadata")
    sets = index_sets(meta["sets"])
    cards, printings, artwork = {}, {}, {}
    memberships = defaultdict(set)
    for row in json.loads(shards["cards"]):
        key = row["id"]
        for part in key.split(":"):
            canonical_id(part)
        if key in cards or not row["name"] or not row["layout"]:
            raise ValueError(f"Invalid or duplicate Magic Oracle card {key}")
        cards[key] = row
    for partition in entries.keys() - required.keys():
        code = partition.removeprefix("set:")
        if entries[partition] != "set" or partition != f"set:{code}" or code not in sets:
            raise ValueError(f"Unexpected Magic v2 shard {partition}")
        rows = json.loads(shards[partition])
        if not rows:
            raise ValueError(f"Empty Magic set shard {partition}")
        for row in rows:
            validate_printing(row)
            key = row["oracleKey"]
            identity = row["id"]
            if (identity in printings or row["set"] != code or key not in cards
                    or cards[key]["layout"] != row["layout"]
                    or ("faceImageStamps" in row
                        and len(row["faceImageStamps"]) != len(cards[key].get("faceNames", [])))):
                raise ValueError(f"Invalid Magic set partition or Oracle card for {identity}")
            printings[identity] = row
            memberships[key].add(code)
        released = sets[code].get("releaseDate")
        if released and released >= HISTORICAL_CUTOFF and any(row["released_at"] < HISTORICAL_CUTOFF for row in rows):
            raise ValueError(f"Magic set {code} is dated after the historical cutoff but holds an earlier printing")
        if sets[code]["browseEnabled"]:
            artwork[code] = tile_artwork(rows)
        if "illustrators" in sets[code] and sets[code]["illustrators"] != set_illustrators(rows):
            raise ValueError(f"Magic illustrators do not match set printings for {code}")
    if any(sets[code].get("tileArtwork") != artwork.get(code, []) for code in sets):
        raise ValueError("Magic set artwork does not match set printings")
    if set(cards) != set(memberships) or any(cards[key]["setCodes"] != sorted(codes)
                                              for key, codes in memberships.items()):
        raise ValueError("Magic Oracle membership does not match set shards")
    expected = {"printingCount": len(printings), "oracleCount": len(cards), "setCount": len(sets)}
    if manifest["summary"] != expected or not printings:
        raise ValueError("Magic manifest summary does not match catalog")
    families = json.loads(shards["supplement:printing-families"])["families"]
    validate_families(families, printings)
    migration_data = json.loads(shards["supplement:migrations"])
    migrations = migration_data["migrations"]
    unresolved = migration_data.get("unresolvedPublishedIDs", [])
    if (not isinstance(unresolved, list) or len(set(unresolved)) != len(unresolved)
            or any(canonical_id(identity) in printings or identity in migrations for identity in unresolved)):
        raise ValueError("Invalid unresolved published Magic IDs")
    for old, value in migrations.items():
        canonical_id(old)
        if old in printings or not isinstance(value, dict):
            raise ValueError(f"Invalid Magic migration for {old}")
        if value == {"strategy": "delete"}:
            continue
        if set(value) != {"strategy", "target"} or value["strategy"] != "merge":
            raise ValueError(f"Invalid Magic migration for {old}")
        canonical_id(value["target"])
    for old in migrations:
        seen = set()
        node = old
        while node in migrations:
            if node in seen:
                raise ValueError(f"Magic migration cycle for {old}")
            seen.add(node)
            node = migrations[node].get("target")
    return {"sets": sets, "cards": cards, "printings": printings, "families": families,
            "migrations": migrations, "unresolvedPublishedIDs": unresolved}


def load_and_reassemble_magic_v2(root, *, allow_unverified_envelope_structure=False):
    manifest, shards = verify_sharded_tree(
        root, limits=limits_for_game("magic"),
        allow_unverified_envelope_structure=allow_unverified_envelope_structure,
    )
    return validate_magic_v2_assembled(manifest, shards)


def load_parent_manifest(path, previous, revision):
    """Bind the previous tree to the signed envelope already verified by the caller."""
    limits = limits_for_game("magic")
    with path.open("rb") as file:
        raw = file.read(limits.maximum_manifest_bytes + 1)
    payload = validate_manifest_payload(json.loads(validate_signed_envelope_bytes(
        raw, game="magic", require_production_key=True, max_bytes=limits.maximum_manifest_bytes,
    )), limits=limits)
    if payload["game"] != "magic" or payload["status"] != "approved":
        raise ValueError("Expected an approved Magic parent manifest")
    if revision != payload["revision"] + 1:
        raise ValueError("Magic revision must immediately follow its parent")
    if canonical_bytes(payload) != canonical_bytes(read_json(previous / "manifest.json")):
        raise ValueError("Magic parent manifest does not match the previous tree")
    return {"revision": payload["revision"], "sha256": sha256_hex(raw),
            "ancestors": payload.get("ancestors", {})}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--descriptors", type=Path, required=True, help="Output of describe-paper-sets")
    parser.add_argument("--revision", type=int, required=True)
    parser.add_argument("--previous", type=Path, help="Previously verified unsigned Magic v2 tree")
    parser.add_argument("--parent-manifest", type=Path, help="Verified signed envelope of the previous tree")
    parser.add_argument("--approved-removals", type=Path,
                        help="JSON object mapping a removed published Scryfall ID to its review reason")
    parser.add_argument("--output", type=Path, required=True, help="New directory for the unsigned tree")
    parser.add_argument("--report", type=Path, required=True,
                        help="Build report path outside --output, so the tree holds only published files")
    args = parser.parse_args(argv)
    try:
        if args.parent_manifest and not args.previous:
            raise ValueError("--parent-manifest requires --previous")
        if args.revision > 1 and not args.parent_manifest:
            raise ValueError("Magic revisions above 1 require --parent-manifest")
        if args.revision == 1 and args.parent_manifest:
            raise ValueError("Magic revision 1 cannot have a parent")
        parent = load_parent_manifest(args.parent_manifest, args.previous, args.revision) if args.parent_manifest else None
        previous = load_and_reassemble_magic_v2(args.previous) if args.previous else None
        families = capture_families(args.source)
        manifest, shards, report = build_magic_v2(
            args.source, read_json(args.descriptors), families, revision=args.revision, previous=previous,
            approved_removals=read_json(args.approved_removals) if args.approved_removals else None,
            parent=parent,
        )
        by_id = {entry["id"]: shards[entry["path"]] for entry in manifest["shards"]}
        validate_magic_v2_assembled(manifest, by_id)
        if args.report.resolve().is_relative_to(args.output.resolve()):
            raise ValueError("--report must be outside --output")
        # A new directory only: never write over a tree from an earlier build.
        args.output.mkdir(parents=True)
        write_sharded_tree(args.output, manifest=manifest, shard_bytes_by_path=shards,
                           write_immutable_manifest=False)
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_bytes(canonical_bytes(report))
    except (OSError, KeyError, TypeError, ValueError, AttributeError) as error:
        print(f"Magic v2 build: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
