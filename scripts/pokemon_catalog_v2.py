#!/usr/bin/env python3
"""Lossless Pokémon v1 → v2 sharder and reassembler (completion plan C3 groundwork).

Pokémon v1 ships three bundled inputs that the v2 channel must carry over
unchanged:

- the signed release `PokemonCatalogRelease/catalog-release.json` (set
  metadata plus the `checklistInputSHA256` and `cardRaritySHA256` bindings);
- `PokemonCatalogRelease/pokemon-catalog-snapshot.json`, the signed checklist
  inputs, checklists and card rarities those digests bind;
- `PokemonChecklistSnapshot/`, the checklist directory with each set's rows,
  finish coverage, finish minimums, legacy finish evidence and the reviewed
  artwork and energy lists.

Every record moves to a shard unchanged, and `assemble` rebuilds all three
inputs exactly (JSON value equality). That round trip is the C3 carry-over
check for printing IDs, finish certifications and `finish-coverage.json`.
Marketplace mappings live in app code and publisher inputs, not in these
files, so they are untouched.

Shards:
- `meta` (metadata): the three headers;
- `finish-evidence` (supplement): the six checklist-wide finish files;
- `unassigned-rarities` (supplement): rarities for cards no set lists;
- `set:<providerID>` (set): that provider set's checklist entries and rows,
  its signed set row, checklist input, checklist, snapshot entry and the
  rarities of its signed cards.

List rows keep their published position so order survives the round trip.
The release envelope's SHA-256 becomes `legacyV1AnchorSHA256`.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys
from typing import Any, Mapping

from catalog_sharding import (
    CatalogV2Limits,
    build_manifest_payload,
    canonical_bytes,
    limits_for_game,
    require_allowed_keys,
    sha256_hex,
    validate_manifest_payload,
    validate_signed_envelope_bytes,
    write_sharded_tree,
)

GAME = "pokemon"
POLICY_VERSION = "pokemon-checklist-1"
SHARD_SCHEMA_VERSION = 1
RELEASE_ROOT = Path("TradingCardScanner/PokemonCatalogRelease")
CHECKLIST_ROOT = Path("TradingCardScanner/PokemonChecklistSnapshot")
RELEASE_KEYS = frozenset({"cardRaritySHA256", "catalogKind", "checklistInputSHA256", "generatedAt",
                          "revision", "schemaVersion", "sets"})
SNAPSHOT_KEYS = frozenset({"cardRarities", "checklistInputs", "checklists", "directoryFingerprint",
                           "entries", "generatedAt", "rulesVersion", "schemaVersion"})
CHECKLIST_KEYS = frozenset({"directoryFingerprint", "entries", "generatedAt", "rulesVersion", "schemaVersion"})
FINISH_FILES = ("finish-coverage-variants.json", "finish-coverage.json", "finish-minimums.json",
                "legacy-finish-evidence.json", "reviewed-artwork-printings.json",
                "reviewed-unnumbered-energy.json")


def read_inputs(repo: Path) -> dict[str, Any]:
    """Read the three bundled Pokémon v1 inputs from a checkout."""
    envelope = (repo / RELEASE_ROOT / "catalog-release.json").read_bytes()
    checklist = json.loads((repo / CHECKLIST_ROOT / "manifest.json").read_bytes())
    resources = {}
    for entry in checklist.get("entries", []):
        resource = entry["resource"]
        if not resource.startswith("sets/") or "/" in resource[5:] or ".." in resource:
            raise ValueError(f"Unexpected Pokémon checklist resource: {resource!r}")
        resources[resource] = json.loads((repo / CHECKLIST_ROOT / resource).read_bytes())
    return {
        "envelope": envelope,
        "snapshot": json.loads((repo / RELEASE_ROOT / "pokemon-catalog-snapshot.json").read_bytes()),
        "checklist": checklist,
        "resources": resources,
        "finish": {name: json.loads((repo / CHECKLIST_ROOT / name).read_bytes()) for name in FINISH_FILES},
    }


def release_payload(envelope: bytes) -> dict[str, Any]:
    payload = json.loads(validate_signed_envelope_bytes(envelope, game=GAME))
    require_allowed_keys(payload, required=RELEASE_KEYS, allowed=RELEASE_KEYS, context="pokemon.release")
    if payload["catalogKind"] != "pokemon" or payload["schemaVersion"] != 1:
        raise ValueError("Unsupported Pokémon release")
    return payload


def _validate(inputs: Mapping[str, Any]) -> dict[str, Any]:
    release = release_payload(inputs["envelope"])
    snapshot, checklist = inputs["snapshot"], inputs["checklist"]
    require_allowed_keys(snapshot, required=SNAPSHOT_KEYS, allowed=SNAPSHOT_KEYS, context="pokemon.snapshot")
    require_allowed_keys(checklist, required=CHECKLIST_KEYS, allowed=CHECKLIST_KEYS, context="pokemon.checklist")
    if snapshot["schemaVersion"] != 1 or checklist["schemaVersion"] != 1:
        raise ValueError("Unsupported Pokémon snapshot or checklist")
    signed = [row["providerSetID"] for row in release["sets"]]
    if len(signed) != len(set(signed)):
        raise ValueError("Duplicate Pokémon signed set")
    for label, keys in (("checklistInputs", snapshot["checklistInputs"]), ("checklists", snapshot["checklists"]),
                        ("entries", [row["providerSetID"] for row in snapshot["entries"]])):
        if sorted(keys) != sorted(signed):
            raise ValueError(f"Pokémon snapshot {label} do not match the signed sets")
    resources = [entry["resource"] for entry in checklist["entries"]]
    if len(resources) != len(set(resources)) or set(resources) != set(inputs["resources"]):
        raise ValueError("Pokémon checklist resources must be unique and present")
    if set(inputs["finish"]) != set(FINISH_FILES):
        raise ValueError("Missing Pokémon finish evidence")
    return release


def _shard(entries: list[dict[str, Any]], blobs: dict[str, bytes], sid: str, kind: str,
           document: Mapping[str, Any], partition: str | None = None) -> None:
    raw = canonical_bytes({"schemaVersion": SHARD_SCHEMA_VERSION, **document})
    digest = sha256_hex(raw)
    path = f"{GAME}/v2/shards/{digest}.json"
    entry: dict[str, Any] = {"id": sid, "kind": kind, "path": path, "sha256": digest, "bytes": len(raw)}
    if partition is not None:
        entry["partitionKey"] = partition
    entries.append(entry)
    blobs[path] = raw


def build_pokemon_v2(
    inputs: Mapping[str, Any],
    *,
    revision: int = 1,
    status: str = "bundled",
    review_id: str | None = None,
    parent_revision: int | None = None,
    parent_manifest_sha256: str | None = None,
    checkpoint_base_sha256: str | None = None,
    legacy_v1_anchor_sha256: str | None = None,
    ancestors: Mapping[str, str] | None = None,
    limits: CatalogV2Limits | None = None,
) -> tuple[dict[str, Any], dict[str, bytes]]:
    """Shard the bundled Pokémon v1 inputs. Records are moved, never rewritten."""
    release = _validate(inputs)
    snapshot, checklist = inputs["snapshot"], inputs["checklist"]

    sets: dict[str, dict[str, Any]] = {}

    def bucket(provider_id: str) -> dict[str, Any]:
        return sets.setdefault(provider_id, {
            "checklistEntries": [], "checklistRows": {}, "signedSet": None, "signedInput": None,
            "signedChecklist": None, "snapshotEntry": None, "rarities": {},
        })

    for position, entry in enumerate(checklist["entries"]):
        target = bucket(entry["providerID"])
        target["checklistEntries"].append({"position": position, "entry": entry})
        target["checklistRows"][entry["resource"]] = inputs["resources"][entry["resource"]]
    for position, row in enumerate(release["sets"]):
        bucket(row["providerSetID"])["signedSet"] = {"position": position, "row": row}
    for position, row in enumerate(snapshot["entries"]):
        bucket(row["providerSetID"])["snapshotEntry"] = {"position": position, "row": row}
    owner: dict[str, str] = {}
    for set_id, source in snapshot["checklistInputs"].items():
        target = bucket(set_id)
        target["signedInput"] = source
        target["signedChecklist"] = snapshot["checklists"][set_id]
        for card in source["cards"]:
            if owner.setdefault(card["id"], set_id) != set_id:
                raise ValueError(f"Pokémon card {card['id']} is signed in two sets")
    unassigned = {}
    for card_id, rarity in snapshot["cardRarities"].items():
        if card_id in owner:
            sets[owner[card_id]]["rarities"][card_id] = rarity
        else:
            unassigned[card_id] = rarity

    entries: list[dict[str, Any]] = []
    blobs: dict[str, bytes] = {}
    meta = {
        "release": {key: value for key, value in release.items() if key != "sets"},
        "snapshot": {key: snapshot[key] for key in ("directoryFingerprint", "generatedAt", "rulesVersion",
                                                    "schemaVersion")},
        "checklist": {key: checklist[key] for key in ("directoryFingerprint", "generatedAt", "rulesVersion",
                                                      "schemaVersion")},
    }
    _shard(entries, blobs, "meta", "metadata", meta)
    _shard(entries, blobs, "finish-evidence", "supplement", {"files": dict(inputs["finish"])})
    _shard(entries, blobs, "unassigned-rarities", "supplement", {"rarities": unassigned})
    for provider_id in sorted(sets):
        _shard(entries, blobs, f"set:{provider_id}", "set", {"providerID": provider_id, **sets[provider_id]},
               partition=provider_id)

    printings = sum(len(rows) for rows in inputs["resources"].values())
    limits = limits or limits_for_game(GAME)
    manifest = build_manifest_payload(
        game=GAME, revision=revision, status=status,
        generation=f"pokemon-{sha256_hex(canonical_bytes(meta) + canonical_bytes(sorted(sets)))[:12]}",
        policy_version=POLICY_VERSION, captured_at=release["generatedAt"],
        summary={"checklistSets": len(checklist["entries"]), "printings": printings,
                 "signedSets": len(release["sets"]), "v1Revision": release["revision"]},
        shard_entries=entries, review_id=review_id, parent_revision=parent_revision,
        parent_manifest_sha256=parent_manifest_sha256,
        legacy_v1_anchor_sha256=legacy_v1_anchor_sha256 or sha256_hex(inputs["envelope"]),
        checkpoint_base_sha256=checkpoint_base_sha256, ancestors=ancestors, limits=limits,
    )
    return validate_manifest_payload(manifest, limits=limits), blobs


def assemble(manifest: Mapping[str, Any], shards: Mapping[str, bytes]) -> dict[str, Any]:
    """Rebuild the release payload, snapshot and checklist directory from a verified tree."""
    documents = {}
    for entry in manifest["shards"]:
        document = json.loads(shards[entry["path"]])
        if document.pop("schemaVersion") != SHARD_SCHEMA_VERSION:
            raise ValueError(f"Unsupported Pokémon shard {entry['id']}")
        documents[entry["id"]] = document
    meta = documents["meta"]
    set_documents = [documents[entry["id"]] for entry in manifest["shards"] if entry["kind"] == "set"]

    def ordered(field: str, value: str) -> list[Any]:
        rows = [doc[field] for doc in set_documents if doc[field] is not None]
        rows = [row for group in rows for row in (group if isinstance(group, list) else [group])]
        return [row[value] for row in sorted(rows, key=lambda row: row["position"])]

    release = dict(meta["release"])
    release["sets"] = ordered("signedSet", "row")
    rarities = dict(documents["unassigned-rarities"]["rarities"])
    for doc in set_documents:
        rarities.update(doc["rarities"])
    snapshot = dict(meta["snapshot"])
    snapshot.update(
        entries=ordered("snapshotEntry", "row"),
        checklistInputs={doc["providerID"]: doc["signedInput"] for doc in set_documents if doc["signedInput"]},
        checklists={doc["providerID"]: doc["signedChecklist"] for doc in set_documents
                    if doc["signedChecklist"] is not None},
        cardRarities=rarities,
    )
    checklist = dict(meta["checklist"])
    checklist["entries"] = ordered("checklistEntries", "entry")
    resources = {name: rows for doc in set_documents for name, rows in doc["checklistRows"].items()}
    return {"release": release, "snapshot": snapshot, "checklist": checklist, "resources": resources,
            "finish": documents["finish-evidence"]["files"]}


def expected(inputs: Mapping[str, Any]) -> dict[str, Any]:
    """The values `assemble` must reproduce."""
    return {"release": release_payload(inputs["envelope"]), "snapshot": inputs["snapshot"],
            "checklist": inputs["checklist"], "resources": inputs["resources"], "finish": inputs["finish"]}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["check"])
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--output-dir", type=Path, help="Write the checked unsigned tree here")
    args = parser.parse_args(argv)
    inputs = read_inputs(args.repo)
    manifest, shards = build_pokemon_v2(inputs)
    if canonical_bytes(assemble(manifest, shards)) != canonical_bytes(expected(inputs)):
        print("Pokémon v2 shards do not reassemble the v1 inputs", file=sys.stderr)
        return 1
    largest = max(entry["bytes"] for entry in manifest["shards"])
    summary = manifest["summary"]
    print(f"Lossless: {len(manifest['shards'])} shards, {manifest['totalShardBytes']} bytes, largest {largest}, "
          f"{summary['checklistSets']} checklist sets, {summary['printings']} printings, "
          f"v1 revision {summary['v1Revision']}")
    if args.output_dir is not None:
        print(f"Unsigned tree: {write_sharded_tree(args.output_dir, manifest=manifest, shard_bytes_by_path=shards)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
