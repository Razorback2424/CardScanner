#!/usr/bin/env python3
"""Lossless Pokémon v1 → v2 sharder and reassembler (completion plan C3 groundwork).

Pokémon v1 ships three bundled inputs that the v2 channel must carry over
unchanged:

- the signed release `PokemonCatalogRelease/catalog-release.json` (set
  metadata plus the checklist, rarity and illustrator digest bindings);
- `PokemonCatalogRelease/pokemon-catalog-snapshot.json`, the signed checklist
  inputs, checklists and card rarities those digests bind;
- `PokemonChecklistSnapshot/`, the checklist directory with each set's rows,
  finish coverage, finish minimums, legacy finish evidence and the reviewed
  artwork and energy lists;
- the finish certifications in `publisher/`: battle deck finishes, deck-exclusive
  normals, Delta Reign, McDonald's 2026 and prize pack printings.

Every record moves to a shard unchanged, and `assemble` rebuilds all three
inputs exactly (JSON value equality). Checklist files and finish files travel
as their exact text, so the app writes them back byte for byte: finish
evidence pins the SHA-256 of specific checklist files. That round trip is the C3 carry-over
check for printing IDs, finish certifications and `finish-coverage.json`.
The optional price-authority candidate adds reviewed marketplace bindings to
the finish-evidence shard while preserving each original input.

Shards:
- `meta` (metadata): the three headers;
- `finish-evidence` (supplement): the six checklist-wide finish files and the
  five finish certifications;
- `unassigned-rarities` (supplement): rarities for cards no set lists;
- `set:<providerID>` (set): that provider set's checklist entries and rows,
  its signed set row, checklist input, checklist, snapshot entry and the
  rarities of its signed cards.

List rows keep their published position so order survives the round trip.
The release envelope's SHA-256 becomes `legacyV1AnchorSHA256`.

Commands (all read the bundled inputs under `--repo`):
- `check [--output-dir DIR]` proves the round trip and can keep the unsigned tree;
- `bundle-seed --output-dir DIR [--hosted-manifest FILE]` writes the app seed
  (manifest, raw-DEFLATE shards and the signed v1 release it anchors). With a hosted manifest it rebuilds that
  exact signed revision or fails;
- `candidate --output-dir DIR --review-id ID` writes unsigned revision 1,
  anchored to the seed the app generates from the same inputs. With
  `--with-market-mappings` it builds an unsigned successor to the verified
  hosted seed.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import shutil
import sys
import tempfile
from typing import Any, Mapping
import zlib

from catalog_sharding import (
    CatalogV2Limits,
    build_manifest_payload,
    canonical_bytes,
    limits_for_game,
    require_allowed_keys,
    sha256_hex,
    validate_manifest_payload,
    validate_signed_envelope_bytes,
    verify_sharded_tree,
    write_sharded_tree,
)

GAME = "pokemon"
POLICY_VERSION = "pokemon-checklist-1"
SHARD_SCHEMA_VERSION = 1
RELEASE_ROOT = Path("TradingCardScanner/PokemonCatalogRelease")
CHECKLIST_ROOT = Path("TradingCardScanner/PokemonChecklistSnapshot")
# The signed seed manifest, once published. It sits outside the bundled folders
# so the generated seed, not this file, is what ships.
HOSTED_MANIFEST = Path("TradingCardScanner/PokemonCatalogV2/hosted-manifest.json")
RELEASE_KEYS = frozenset({"cardRaritySHA256", "catalogKind", "checklistInputSHA256", "generatedAt",
                          "revision", "schemaVersion", "sets"})
SNAPSHOT_KEYS = frozenset({"cardRarities", "checklistInputs", "checklists", "directoryFingerprint",
                           "entries", "generatedAt", "rulesVersion", "schemaVersion"})
CHECKLIST_KEYS = frozenset({"directoryFingerprint", "entries", "generatedAt", "rulesVersion", "schemaVersion"})
CHECKLIST_FINISH_FILES = ("finish-coverage-variants.json", "finish-coverage.json", "finish-minimums.json",
                          "legacy-finish-evidence.json", "reviewed-artwork-printings.json",
                          "reviewed-unnumbered-energy.json")
# Finish certifications the app reads beside the checklist directory. They travel
# in the channel so a catalog update can change them without an app update.
CERTIFICATION_FILES = ("pokemon-battle-deck-finishes.json", "pokemon-deck-exclusive-normals.json",
                       "pokemon-delta-reign-printings.json", "pokemon-mcdonalds-2026.json",
                       "pokemon-prize-pack-printings.json")
CERTIFICATION_ROOT = Path("publisher")
FINISH_FILES = CHECKLIST_FINISH_FILES + CERTIFICATION_FILES


def finish_path(name: str) -> Path:
    return (CERTIFICATION_ROOT if name in CERTIFICATION_FILES else CHECKLIST_ROOT) / name


def read_inputs(repo: Path) -> dict[str, Any]:
    """Read the three bundled Pokémon v1 inputs from a checkout."""
    envelope = (repo / RELEASE_ROOT / "catalog-release.json").read_bytes()
    checklist = json.loads((repo / CHECKLIST_ROOT / "manifest.json").read_bytes())
    resource_text = {}
    for entry in checklist.get("entries", []):
        resource = entry["resource"]
        if not resource.startswith("sets/") or "/" in resource[5:] or ".." in resource:
            raise ValueError(f"Unexpected Pokémon checklist resource: {resource!r}")
        resource_text[resource] = (repo / CHECKLIST_ROOT / resource).read_bytes().decode("utf-8")
    finish_text = {name: (repo / finish_path(name)).read_bytes().decode("utf-8") for name in FINISH_FILES}
    return {
        "envelope": envelope,
        "snapshot": json.loads((repo / RELEASE_ROOT / "pokemon-catalog-snapshot.json").read_bytes()),
        "checklist": checklist,
        **decoded_files(resource_text, finish_text),
    }


def decoded_files(resource_text: Mapping[str, str], finish_text: Mapping[str, str]) -> dict[str, Any]:
    """Exact file text, as shards carry it, with the values it decodes to."""
    return {
        "resourceText": dict(resource_text),
        "finishText": dict(finish_text),
        "resources": {name: json.loads(text) for name, text in resource_text.items()},
        "finish": {name: json.loads(text) for name, text in finish_text.items()},
    }


def release_payload(envelope: bytes) -> dict[str, Any]:
    return json.loads(validate_signed_envelope_bytes(envelope, game=GAME))


def validate_documents(release: Mapping[str, Any], snapshot: Mapping[str, Any], checklist: Mapping[str, Any],
                       resources: Mapping[str, Any], finish: Mapping[str, Any]) -> None:
    """The cross-file bindings a release, its snapshot and the checklist directory must keep."""
    require_allowed_keys(release, required=RELEASE_KEYS, allowed=RELEASE_KEYS | {"cardIllustratorSHA256"},
                         context="pokemon.release")
    if release["catalogKind"] != "pokemon" or release["schemaVersion"] != 1:
        raise ValueError("Unsupported Pokémon release")
    require_allowed_keys(snapshot, required=SNAPSHOT_KEYS, allowed=SNAPSHOT_KEYS | {"cardIllustrators"},
                         context="pokemon.snapshot")
    if ("cardIllustrators" in snapshot) != ("cardIllustratorSHA256" in release):
        raise ValueError("Pokémon illustrator table and digest must be present together")
    if "cardIllustrators" in snapshot:
        credits = snapshot["cardIllustrators"]
        if (not isinstance(credits, dict) or not credits
                or not all(key == key.lower() and key and isinstance(name, str) and name.strip()
                           for key, name in credits.items())
                or not isinstance(release["cardIllustratorSHA256"], str)
                or not re.fullmatch("[a-f0-9]{64}", release["cardIllustratorSHA256"])):
            raise ValueError("Invalid Pokémon illustrator credits")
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
    names = [entry["resource"] for entry in checklist["entries"]]
    if len(names) != len(set(names)) or set(names) != set(resources):
        raise ValueError("Pokémon checklist resources must be unique and present")
    if set(finish) != set(FINISH_FILES):
        raise ValueError("Missing Pokémon finish evidence")
    print_run_sets = finish["finish-coverage.json"].get("printRunSets", {})
    if print_run_sets:
        validate_print_run_sets(checklist, resources, finish, print_run_sets)


def validate_print_run_sets(checklist, resources, finish, print_run_sets):
    entries = {(row["providerID"], row["set"]["catalogID"].get("pokemonPrintRun")): row
               for row in checklist["entries"]}
    allowed = set(finish["finish-coverage-variants.json"])
    for set_id, runs in print_run_sets.items():
        required = {"firstEdition", "unlimited"} | ({"shadowless"} if set_id == "base1" else set())
        if set(runs) != required or set_id in finish["finish-coverage.json"]["sets"]:
            raise ValueError(f"Invalid Pokémon print-run certificate scope: {set_id}")
        for edition, certificate in runs.items():
            listed = entries.get((set_id, edition))
            if (not listed or type(certificate["tcgplayerGroupID"]) is not int or certificate["tcgplayerGroupID"] <= 0
                    or not re.fullmatch("[a-f0-9]{64}", certificate["checklistSHA256"])):
                raise ValueError(f"Pokémon certificate has no checklist for {set_id}/{edition}")
            cards = {}
            for slot in resources[listed["resource"]]:
                identity = slot["setID"]
                variant = (slot.get("masterSetVariant") or {}).get("id")
                if (identity != {"game": "pokemon", "providerID": set_id, "pokemonPrintRun": edition}
                        or variant not in allowed):
                    raise ValueError(f"Invalid Pokémon print-run checklist slot: {set_id}/{edition}")
                cards.setdefault(slot["providerID"], set()).add(variant)
            # A reviewed never-printed checklist finish is recorded as a removal, and a reviewed variant the
            # checklist leaves out (an error print) as an addition, like a set certificate's. Removing every
            # finish records a card this print run never printed (Shadowless Machamp).
            changes = certificate.get("slotChanges", {})
            if any(card_id not in cards or not change or not set(change) <= {"added", "removed"}
                   or any(not change[key] for key in change)
                   or not set(change.get("removed", [])) <= cards[card_id]
                   or not set(change.get("added", [])) <= allowed - cards[card_id]
                   for card_id, change in changes.items()):
                raise ValueError(f"Invalid Pokémon print-run slot changes: {set_id}/{edition}")
            expected = {card_id: sorted(variants - set(changes.get(card_id, {}).get("removed", []))
                                        | set(changes.get(card_id, {}).get("added", [])))
                        for card_id, variants in cards.items()}
            if certificate["cards"] != expected:
                raise ValueError(f"Pokémon print-run certificate does not match checklist: {set_id}/{edition}")


def validate_assembled(documents: Mapping[str, Any]) -> None:
    """Check a reassembled v2 tree before it reaches R2."""
    validate_documents(documents["release"], documents["snapshot"], documents["checklist"],
                       documents["resources"], documents["finish"])
    if "marketMappings" in documents:
        validate_market_mappings(documents["marketMappings"])


MARKET_FIELDS = frozenset({"cardID", "setID", "variantID", "groupID", "productID", "lane", "number",
                           "marketName", "allowsMissingMarketNumber"})


def validate_market_mappings(rows: list[dict[str, Any]]) -> None:
    if not isinstance(rows, list) or not rows:
        raise ValueError("Expected reviewed Pokémon market mappings")
    seen = set()
    for row in rows:
        require_allowed_keys(row, required=MARKET_FIELDS, allowed=MARKET_FIELDS, context="pokemon.marketMapping")
        if any(not isinstance(row[key], str) or not row[key].strip()
               for key in ("cardID", "setID", "variantID", "number", "marketName")):
            raise ValueError("Missing Pokémon market mapping identity")
        if (any(type(row[key]) is not int or not 0 < row[key] <= 2_147_483_647 for key in ("groupID", "productID"))
                or row["lane"] not in {"Normal", "Holofoil", "Reverse Holofoil"}
                or type(row["allowsMissingMarketNumber"]) is not bool):
            raise ValueError("Invalid Pokémon market mapping lane")
        key = (row["cardID"], row["variantID"])
        if key in seen:
            raise ValueError(f"Duplicate Pokémon price key: {key}")
        seen.add(key)


def reviewed_market_mappings(repo: Path, finish: Mapping[str, Any]) -> list[dict[str, Any]]:
    """Seed exact pricing bindings from the same evidence used by the existing client."""
    rows = []

    def add(card, set_id, variant, group, product, lane, number, name, missing=False):
        rows.append(dict(cardID=card, setID=set_id, variantID=variant, groupID=group, productID=product,
                         lane=lane, number=number, marketName=name, allowsMissingMarketNumber=missing))

    source = (repo / "TradingCardScanner/Services/PokemonTCGCSVMapping.swift").read_text()
    for card, group, product, number, name in re.findall(
        r'Entry\(cardID: "([^"]+)", groupID: (\d+), productID: (\d+), printedNumber: "([^"]+)", productName: ("(?:[^"\\]|\\.)+")\)', source
    ):
        set_id = {24461: "mee", 24722: "30th", 24837: "30th-c"}.get(int(group))
        if not set_id:
            raise ValueError(f"Unrecognized legacy Pokémon market group: {group}")
        add(card, set_id, "holo", int(group), int(product), "Holofoil", number, json.loads(name))

    lanes = {"Normal": "normal", "Holofoil": "holo", "Reverse Holofoil": "reverse"}
    for filename in ("pokemon-battle-deck-finishes.json", "pokemon-deck-exclusive-normals.json"):
        for row in finish[filename]["entries"]:
            variant = lanes[row.get("physicalPrinting", row["printing"])]
            if variant != "normal":
                variant = f"pokemonStamp|{variant}|30th-anniversary|"
            add(row["cardID"], row["cardID"].rsplit("-", 1)[0], variant, row["groupID"], row["productID"],
                row["printing"], row["printedNumber"], row["marketName"])

    m26 = finish["pokemon-mcdonalds-2026.json"]
    for row in m26["cards"]:
        add(f"tcgplayer:{row['productID']}", f"tcgplayer:{m26['groupID']}", lanes[row["printing"]],
            m26["groupID"], row["productID"], row["printing"], row["number"], row["name"])

    variants = {"normal": "normal", "holo": "holo", "cosmos": "cosmos",
                "prerelease": "pokemonStamp|holo|set-logo|", "staff": "pokemonStamp|holo|set-logo,staff|",
                "pokemonCenter": "pokemonStamp|holo|pokemon-center|"}
    for card in finish["pokemon-delta-reign-printings.json"]["cards"]:
        set_id = card["cardID"].rsplit("-", 1)[0]
        for row in card["printings"]:
            if row.get("productID") is None:
                continue  # The certified staff printing has no identified listing.
            normal = row["finish"] == "normal"
            add(card["cardID"], set_id, variants[row["finish"]], 1840 if normal else 24451, row["productID"],
                "Normal" if normal else "Holofoil", card["number"], row["marketName"],
                row.get("marketNumberMayBeMissing", False))

    prize_packs = finish["pokemon-prize-pack-printings.json"]
    for row in prize_packs["entries"]:
        add(row["cardID"], row["cardID"].rsplit("-", 1)[0], row["variantID"], prize_packs["groupID"],
            row["productID"], row["printing"], row["number"], row["marketName"])

    validate_market_mappings(rows)
    return sorted(rows, key=lambda row: (row["cardID"], row["variantID"]))


def checklist_slots(inputs: Mapping[str, Any]) -> set[tuple[str, str, str]]:
    """(set, card, finish) for every printing slot the signed checklist directory carries."""
    return {(row["setID"]["providerID"], row["providerID"], row["masterSetVariant"]["id"])
            for rows in inputs["resources"].values() for row in rows if row.get("masterSetVariant")}


def effective_slots(inputs: Mapping[str, Any]) -> set[tuple[str, str, str]]:
    """(set, card, finish) for every printing the app shows.

    The signed checklist slots with each finish certificate's recorded slot changes applied.
    This one projection decides which printings may carry a market mapping, so a finish a
    certificate corrects (for example Normal to Holo) is mappable and a removed one is not.
    """
    slots = checklist_slots(inputs)
    for set_id, certificate in inputs["finish"]["finish-coverage.json"]["sets"].items():
        for card_id, change in certificate.get("slotChanges", {}).items():
            slots -= {(set_id, card_id, finish) for finish in change.get("removed", [])}
            slots |= {(set_id, card_id, finish) for finish in change.get("added", [])}
    for set_id, runs in inputs["finish"]["finish-coverage.json"].get("printRunSets", {}).items():
        # Checklist slots carry no print run, so a finish is gone only when every run removes it.
        removed = [{(card_id, finish) for card_id, change in certificate.get("slotChanges", {}).items()
                    for finish in change.get("removed", [])} for certificate in runs.values()]
        slots -= {(set_id, card_id, finish) for card_id, finish in set.intersection(*removed)} if removed else set()
        slots |= {(set_id, card_id, finish) for certificate in runs.values()
                  for card_id, change in certificate.get("slotChanges", {}).items() for finish in change.get("added", [])}
    return slots


def expanded_market_mappings(repo: Path, inputs: Mapping[str, Any], expansion: Path) -> list[dict[str, Any]]:
    """The reviewed bindings plus generated exact rows (`pokemon_market_mapping_expansion.py`).

    Reviewed rows always win: an expansion row may not reuse a reviewed price key
    or marketplace lane, and every row must be an effective printing (`effective_slots`).
    """
    reviewed = reviewed_market_mappings(repo, inputs["finish"])
    signed = effective_slots(inputs)
    document = json.loads(expansion.read_bytes())
    if document.get("schemaVersion") != 1 or not isinstance(document.get("mappings"), list):
        raise ValueError("Unsupported Pokémon market mapping expansion")
    taken = {(row["groupID"], row["productID"], row["lane"]) for row in reviewed}
    for row in document["mappings"]:
        lane = (row["groupID"], row["productID"], row["lane"])
        if lane in taken or row["variantID"] not in {"normal", "holo", "reverse"}:
            raise ValueError(f"Expansion row {row['cardID']} reuses a reviewed lane or names a treatment")
        if (row["setID"], row["cardID"], row["variantID"]) not in signed:
            raise ValueError(f"Expansion row {row['cardID']} {row['variantID']} is not a signed {row['setID']} "
                             "checklist slot or certified finish")
        taken.add(lane)
    rows = sorted([*reviewed, *document["mappings"]], key=lambda row: (row["cardID"], row["variantID"]))
    validate_market_mappings(rows)
    return rows


def _validate(inputs: Mapping[str, Any]) -> dict[str, Any]:
    release = release_payload(inputs["envelope"])
    if set(inputs["resourceText"]) != set(inputs["resources"]) or set(inputs["finishText"]) != set(inputs["finish"]):
        raise ValueError("Pokémon checklist and finish text must match their decoded files")
    validate_documents(release, inputs["snapshot"], inputs["checklist"], inputs["resources"], inputs["finish"])
    certificates = inputs["finish"]["finish-coverage.json"].get("printRunSets", {})
    for entry in inputs["checklist"]["entries"]:
        edition = entry["set"]["catalogID"].get("pokemonPrintRun")
        if proof := certificates.get(entry["providerID"], {}).get(edition):
            if sha256_hex(inputs["resourceText"][entry["resource"]].encode("utf-8")) != proof["checklistSHA256"]:
                raise ValueError(f"Pokémon print-run checklist bytes changed: {entry['providerID']}/{edition}")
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
            "checklistEntries": [], "checklistFiles": {}, "signedSet": None, "signedInput": None,
            "signedChecklist": None, "snapshotEntry": None, "rarities": {},
        })

    for position, entry in enumerate(checklist["entries"]):
        target = bucket(entry["providerID"])
        target["checklistEntries"].append({"position": position, "entry": entry})
        target["checklistFiles"][entry["resource"]] = inputs["resourceText"][entry["resource"]]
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
    if "cardIllustrators" in snapshot:
        meta["snapshot"]["cardIllustrators"] = snapshot["cardIllustrators"]
    _shard(entries, blobs, "meta", "metadata", meta)
    finish_evidence = {"files": dict(inputs["finishText"])}
    if "marketMappings" in inputs:
        validate_market_mappings(inputs["marketMappings"])
        finish_evidence["marketMappings"] = inputs["marketMappings"]
    _shard(entries, blobs, "finish-evidence", "supplement", finish_evidence)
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
    resource_text = {name: text for doc in set_documents for name, text in doc["checklistFiles"].items()}
    finish_text = documents["finish-evidence"]["files"]
    if not all(isinstance(text, str) for text in [*resource_text.values(), *finish_text.values()]):
        raise ValueError("Pokémon checklist and finish files must travel as text")
    assembled = {"release": release, "snapshot": snapshot, "checklist": checklist,
                 **decoded_files(resource_text, finish_text)}
    if "marketMappings" in documents["finish-evidence"]:
        assembled["marketMappings"] = documents["finish-evidence"]["marketMappings"]
    return assembled


def expected(inputs: Mapping[str, Any]) -> dict[str, Any]:
    """The values `assemble` must reproduce."""
    result = {"release": release_payload(inputs["envelope"]), "snapshot": inputs["snapshot"],
              "checklist": inputs["checklist"], "resourceText": inputs["resourceText"],
              "finishText": inputs["finishText"], "resources": inputs["resources"], "finish": inputs["finish"]}
    if "marketMappings" in inputs:
        result["marketMappings"] = inputs["marketMappings"]
    return result


def load_staged_release(site: Path, pointer: Mapping[str, Any]) -> tuple[dict[str, Any], bytes]:
    """Validate the tree and rebuild the inputs named by an authenticated pointer."""
    path = pointer["manifestPath"]
    digest = pointer["manifestSHA256"]
    if not isinstance(digest, str) or len(digest) != 64 or any(c not in "0123456789abcdef" for c in digest) or (
        path != f"{GAME}/v2/manifests/{digest}.json"
    ):
        raise ValueError("Invalid Pokémon v2 manifest path")
    manifest_path = site / path
    manifest, shards = verify_sharded_tree(site, manifest_path=manifest_path, limits=limits_for_game(GAME),
                                          allow_unverified_envelope_structure=True)
    manifest_bytes = manifest_path.read_bytes()
    if manifest["game"] != GAME or manifest["status"] != "approved" or (
        manifest["revision"] != pointer["revision"] or len(manifest_bytes) != pointer["manifestBytes"]
        or sha256_hex(manifest_bytes) != digest
    ):
        raise ValueError("Pokémon v2 pointer does not match its signed manifest")
    return assemble(manifest, {entry["path"]: shards[entry["id"]] for entry in manifest["shards"]}), manifest_bytes


LEGACY_RELEASE = "legacy-v1-release.json"
SEED_ENTRIES = frozenset({"manifest.json", GAME, LEGACY_RELEASE})


def write_seed(output: Path, manifest_bytes: bytes, shards: Mapping[str, bytes], legacy_release: bytes,
               legacy_anchor: str | None) -> None:
    """Package the manifest, raw-DEFLATE shards and the signed v1 release as a generated app resource.

    The app keeps the signed v1 envelope as its v1-authority baseline and rollback
    anchor; it must be the release the manifest names in `legacyV1AnchorSHA256`.
    """
    if sha256_hex(legacy_release) != legacy_anchor:
        raise ValueError("The bundled v1 release is not the seed's legacy anchor")
    if output.is_symlink() or (output.exists() and (
        not output.is_dir() or any(child.name not in SEED_ENTRIES for child in output.iterdir())
    )):
        raise ValueError("Output contains files outside the generated Pokémon seed")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".pokemon-seed-") as scratch:
        tree = Path(scratch) / "seed"
        (tree / GAME / "v2" / "shards").mkdir(parents=True)
        (tree / "manifest.json").write_bytes(manifest_bytes)
        (tree / LEGACY_RELEASE).write_bytes(legacy_release)
        for path, raw in shards.items():
            compressor = zlib.compressobj(level=9, wbits=-zlib.MAX_WBITS)
            (tree / (path + ".deflate")).write_bytes(compressor.compress(raw) + compressor.flush())
        if output.exists():
            shutil.rmtree(output)
        tree.rename(output)


def hosted_manifest(path: Path) -> dict[str, Any]:
    limits = limits_for_game(GAME)
    with path.open("rb") as stream:
        raw = stream.read(limits.maximum_manifest_bytes + 1)
    hosted = validate_manifest_payload(json.loads(
        validate_signed_envelope_bytes(raw, max_bytes=limits.maximum_manifest_bytes)), limits=limits)
    if hosted["game"] != GAME or hosted["status"] != "approved":
        raise ValueError("--hosted-manifest must carry an approved Pokémon revision")
    return hosted


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["check", "bundle-seed", "candidate"])
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--output-dir", type=Path, help="Write the checked tree or the compressed app seed")
    parser.add_argument("--hosted-manifest", type=Path, help="With bundle-seed, rebuild this exact signed v2 seed")
    parser.add_argument("--review-id", help="With candidate, the review that approved revision 1")
    parser.add_argument("--with-market-mappings", action="store_true",
                        help="Build an unsigned successor to the committed hosted seed with reviewed price bindings")
    parser.add_argument("--mapping-expansion", type=Path,
                        help="With --with-market-mappings, add generated exact bindings from this file")
    args = parser.parse_args(argv)
    if args.command == "candidate" and (args.output_dir is None or not args.review_id):
        parser.error("candidate requires --output-dir and --review-id")
    if args.command == "bundle-seed" and args.output_dir is None:
        parser.error("bundle-seed requires --output-dir")
    if args.hosted_manifest and args.command != "bundle-seed":
        parser.error("--hosted-manifest requires bundle-seed")
    if args.with_market_mappings and args.command != "candidate":
        parser.error("--with-market-mappings requires candidate")
    if args.mapping_expansion and not args.with_market_mappings:
        parser.error("--mapping-expansion requires --with-market-mappings")
    if args.output_dir and args.repo.resolve().is_relative_to(args.output_dir.resolve()):
        parser.error("--output-dir cannot contain the bundled inputs")
    inputs = read_inputs(args.repo)
    if args.hosted_manifest:
        try:
            hosted = hosted_manifest(args.hosted_manifest)
        except ValueError as error:
            parser.error(str(error))
        manifest, shards = build_pokemon_v2(inputs, revision=hosted["revision"], status="approved",
            review_id=hosted.get("reviewID"), parent_revision=hosted.get("parentRevision"),
            parent_manifest_sha256=hosted.get("parentManifestSHA256"),
            checkpoint_base_sha256=hosted.get("checkpointBaseSHA256"),
            legacy_v1_anchor_sha256=hosted.get("legacyV1AnchorSHA256"), ancestors=hosted.get("ancestors"))
        if canonical_bytes(manifest) != canonical_bytes(hosted):
            inputs["marketMappings"] = reviewed_market_mappings(args.repo, inputs["finish"])
            manifest, shards = build_pokemon_v2(inputs, revision=hosted["revision"], status="approved",
                review_id=hosted.get("reviewID"), parent_revision=hosted.get("parentRevision"),
                parent_manifest_sha256=hosted.get("parentManifestSHA256"),
                checkpoint_base_sha256=hosted.get("checkpointBaseSHA256"),
                legacy_v1_anchor_sha256=hosted.get("legacyV1AnchorSHA256"), ancestors=hosted.get("ancestors"))
            if canonical_bytes(manifest) != canonical_bytes(hosted):
                parser.error("the Pokémon seed does not rebuild the hosted manifest")
        manifest_bytes = args.hosted_manifest.read_bytes()
    elif args.with_market_mappings:
        from market_price_feeds import verified_envelope_payload
        from publish_catalog import pokemon_keys
        import base64

        parent_file = args.repo / HOSTED_MANIFEST
        parent_bytes = parent_file.read_bytes()
        maximum = limits_for_game(GAME).maximum_manifest_bytes
        keys = pokemon_keys(args.repo / "Config/PokemonCatalogV2Production.xcconfig")
        verified_envelope_payload(parent_bytes, {key: base64.b64decode(value) for key, value in keys.items()},
                                  GAME, maximum)
        parent = hosted_manifest(parent_file)
        parent_sha256 = sha256_hex(parent_bytes)
        inputs["marketMappings"] = (
            expanded_market_mappings(args.repo, inputs, args.mapping_expansion) if args.mapping_expansion
            else reviewed_market_mappings(args.repo, inputs["finish"]))
        manifest, shards = build_pokemon_v2(inputs, revision=parent["revision"] + 1, status="approved",
            review_id=args.review_id, parent_revision=parent["revision"], parent_manifest_sha256=parent_sha256,
            checkpoint_base_sha256=parent.get("checkpointBaseSHA256"),
            legacy_v1_anchor_sha256=parent.get("legacyV1AnchorSHA256"),
            ancestors={**parent.get("ancestors", {}), str(parent["revision"]): parent_sha256})
        manifest_bytes = canonical_bytes(manifest)
    elif args.command == "candidate":
        # Revision 1 anchors to the seed the app generates from these same
        # inputs, so installs of that seed accept it.
        seed, _ = build_pokemon_v2(inputs)
        manifest, shards = build_pokemon_v2(inputs, revision=1, status="approved", review_id=args.review_id,
            checkpoint_base_sha256=sha256_hex(canonical_bytes(seed)),
            legacy_v1_anchor_sha256=seed.get("legacyV1AnchorSHA256"))
        manifest_bytes = canonical_bytes(manifest)
    else:
        manifest, shards = build_pokemon_v2(inputs)
        manifest_bytes = canonical_bytes(manifest)
    if canonical_bytes(assemble(manifest, shards)) != canonical_bytes(expected(inputs)):
        print("Pokémon v2 shards do not reassemble the v1 inputs", file=sys.stderr)
        return 1
    largest = max(entry["bytes"] for entry in manifest["shards"])
    summary = manifest["summary"]
    print(f"Lossless: {len(manifest['shards'])} shards, {manifest['totalShardBytes']} bytes, largest {largest}, "
          f"{summary['checklistSets']} checklist sets, {summary['printings']} printings, "
          f"v1 revision {summary['v1Revision']}")
    if args.command == "bundle-seed":
        write_seed(args.output_dir, manifest_bytes, shards, inputs["envelope"], manifest.get("legacyV1AnchorSHA256"))
    elif args.output_dir is not None:
        print(f"Unsigned tree: {write_sharded_tree(args.output_dir, manifest=manifest, shard_bytes_by_path=shards)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
