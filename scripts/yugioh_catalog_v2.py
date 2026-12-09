#!/usr/bin/env python3
"""Deterministic Yu-Gi-Oh! Stage 3 v2 sharder, verifier, and v1 reassembler."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
import tempfile
import uuid
from typing import Any, Mapping

from catalog_sharding import (
    CatalogV2Limits,
    build_manifest_payload,
    canonical_bytes,
    limits_for_game,
    parse_iso_utc,
    require_allowed_keys,
    sha256_hex,
    validate_global_partition_uniqueness,
    validate_manifest_payload,
    validate_signed_envelope_bytes,
    verify_sharded_tree,
    write_sharded_tree,
)

GAME = "yugioh"
# A committed signed hosted manifest that replaces the generated bundled seed manifest.
HOSTED_SEED_MANIFEST_NAME = "hosted-manifest.json"
# Revision 1's v1 anchor, pinned apart from the bundled seed, whose catalog.json a refresh replaces.
# Every approved revision and every refreshed seed must carry exactly this anchor, so app builds
# that still bundle revision 1's catalog keep installing later revisions.
PUBLICATION_ANCHOR = Path(__file__).resolve().parents[1] / "publisher/yugioh/v2-publication-anchor.json"
VALID_EDITIONS = frozenset({"yugioh1stEdition", "yugiohUnlimited", "yugiohLimited"})
VALID_MEMBERSHIP_TYPES = frozenset({"providerMarket", "providerListing", "independentlyReviewed"})

V1_TOP_REQUIRED = frozenset({
    "schemaVersion",
    "generation",
    "capturedAt",
    "sets",
    "cards",
    "printings",
    "incompleteCodes",
    "autoEligibleCodes",
})
V1_TOP_ALLOWED = V1_TOP_REQUIRED | frozenset({
    "policyVersion",
    "referencePrintings",
    "referenceInventory",
})

SET_REQUIRED_FULL = frozenset({"g", "n", "a", "d"})
SET_ALLOWED_FULL = SET_REQUIRED_FULL | frozenset({"ref", "created", "sourceSHA256"})
SET_REQUIRED_MINIMAL = frozenset({"g"})

CARD_REQUIRED_FULL = frozenset({"id", "n", "pc"})
CARD_ALLOWED_FULL = CARD_REQUIRED_FULL | frozenset({"imageIDs", "sourceID"})
CARD_REQUIRED_MINIMAL = frozenset({"id"})

PRINTING_COMMON_ALLOWED = frozenset({
    "id",
    "c",
    "g",
    "r",
    "art",
    "p",
    "pn",
    "pg",
    "e",
    "ec",
    "ee",
    "pe",
    "img",
    "m",
    "ir",
    "canonicalLink",
    "pf",
    "vr",
    "on",
    "dn",
    "correspondence",
    "historicalContradictions",
    "limitations",
})
V1_PRINTING_ALLOWED = PRINTING_COMMON_ALLOWED | frozenset({"k"})
V2_PRINTING_ALLOWED = PRINTING_COMMON_ALLOWED | frozenset({"cid"})

MEMBERSHIP_ALLOWED = frozenset({"e", "t", "q", "h", "s", "st"})
PF_EXACT_KEYS = frozenset({
    "rule",
    "url",
    "sha256",
    "count",
    "capturedAt",
    "productsSHA256",
    "groupID",
    "codePrefix",
    "language",
    "rarities",
})
REF_INVENTORY_EXACT_KEYS = frozenset({"sha256", "url"})

META_SHARD_REQUIRED = frozenset({
    "schemaVersion",
    "policyVersion",
    "sets",
    "incompleteCodes",
    "autoEligibleCodes",
})
META_SHARD_ALLOWED = META_SHARD_REQUIRED | frozenset({"referenceInventory", "priceGroups"})

CARDS_SHARD_KEYS = frozenset({"schemaVersion", "cards"})

SET_SHARD_REQUIRED = frozenset({"schemaVersion", "g", "printings"})
SET_SHARD_ALLOWED = SET_SHARD_REQUIRED | frozenset({"ref", "referencePrintings"})

def _shard_row_sort_key(row: Mapping[str, Any]) -> tuple[str, str, str, int, str]:
    product_id = row.get("p")
    return (
        str(row.get("c") or ""),
        str(row.get("r") or ""),
        str(row.get("art") or ""),
        int(product_id) if product_id is not None else 0,
        str(row["id"]).lower(),
    )


def _reassembled_row_sort_key(
    row: Mapping[str, Any],
    set_dates_by_group: Mapping[int, str],
) -> tuple[str, str, str, str, int, str]:
    product_id = row.get("p")
    return (
        str(row.get("c") or ""),
        str(set_dates_by_group.get(int(row["g"])) or ""),
        str(row.get("r") or ""),
        str(row.get("art") or ""),
        int(product_id) if product_id is not None else 0,
        str(row["id"]).lower(),
    )


def _canonical_printing_fields(row: Mapping[str, Any]) -> dict[str, Any]:
    out = dict(row)
    if "e" in out and isinstance(out["e"], list):
        out["e"] = sorted(str(edition) for edition in out["e"])
    if "pe" in out and isinstance(out["pe"], list):
        out["pe"] = sorted(str(edition) for edition in out["pe"])
    if out.get("m") is not None:
        out["m"] = sorted(
            (dict(item) for item in out["m"]),
            key=lambda item: str(item.get("e", "")),
        )
    if out.get("pf") is not None:
        pf = dict(out["pf"])
        require_allowed_keys(pf, required=PF_EXACT_KEYS, allowed=PF_EXACT_KEYS, context="printing.pf")
        out["pf"] = pf
    return out


def _validate_membership(
    members: Any,
    *,
    editions: list[Any],
    captured_dt: Any,
    strict: bool,
    context: str,
) -> None:
    if members is None:
        return
    if not isinstance(members, list):
        raise ValueError(f"{context}: membership must be a list")
    seen_editions: set[str] = set()
    for member in members:
        require_allowed_keys(member, required={"e", "t"}, allowed=MEMBERSHIP_ALLOWED, context=f"{context}.m")
        edition = member["e"]
        if edition in seen_editions:
            raise ValueError(f"{context}: duplicate membership edition {edition!r}")
        seen_editions.add(edition)
        if strict:
            if edition not in editions or edition not in VALID_EDITIONS:
                raise ValueError(f"{context}: membership edition {edition!r} outside admitted editions")
            if member["t"] not in VALID_MEMBERSHIP_TYPES:
                raise ValueError(f"{context}: invalid membership type {member['t']!r}")
            stamp = member.get("s")
            if stamp is not None:
                stamp_dt = parse_iso_utc(stamp, field_name=f"{context}.m.s")
                if captured_dt is not None and stamp_dt > captured_dt:
                    raise ValueError(f"{context}: membership timestamp {stamp!r} exceeds capturedAt")
            digest = member.get("h")
            if digest is not None and not re.fullmatch(r"[0-9a-f]{64}", str(digest)):
                raise ValueError(f"{context}: invalid membership source hash")


def build_yugioh_v2_from_v1(
    document: Mapping[str, Any],
    *,
    revision: int = 1,
    status: str = "bundled",
    review_id: str | None = None,
    parent_revision: int | None = None,
    parent_manifest_sha256: str | None = None,
    checkpoint_base_sha256: str | None = None,
    legacy_v1_anchor_sha256: str | None = None,
    ancestors: Mapping[str, str] | None = None,
    include_price_scope: bool = False,
    strict: bool = True,
    limits: CatalogV2Limits | None = None,
) -> tuple[dict[str, Any], dict[str, bytes]]:
    """Deterministically shard a validated Yu-Gi-Oh! v1 catalog into v2 shards."""
    require_allowed_keys(document, required=V1_TOP_REQUIRED, allowed=V1_TOP_ALLOWED, context="yugioh.v1")
    if document["schemaVersion"] != 1:
        raise ValueError(f"Unsupported Yu-Gi-Oh! v1 schemaVersion: {document['schemaVersion']!r}")

    policy_version = str(document.get("policyVersion") or "")
    captured_at = document["capturedAt"]
    captured_dt = parse_iso_utc(captured_at, field_name="capturedAt") if strict else None

    sets_required = SET_REQUIRED_FULL if strict else SET_REQUIRED_MINIMAL
    cards_required = CARD_REQUIRED_FULL if strict else CARD_REQUIRED_MINIMAL

    sets_by_g: dict[int, dict[str, Any]] = {}
    ref_ids: set[str] = set()
    for raw_set in document["sets"]:
        require_allowed_keys(raw_set, required=sets_required, allowed=SET_ALLOWED_FULL, context="yugioh.set")
        gid = raw_set["g"]
        if type(gid) is not int or gid in sets_by_g:
            raise ValueError(f"Duplicate or invalid set groupID: {gid!r}")
        ref = raw_set.get("ref")
        if ref is not None:
            if gid >= 0 or not isinstance(ref, str) or not re.fullmatch(r"[a-z0-9-]{1,48}", ref) or ref in ref_ids:
                raise ValueError(f"Invalid reference set entry: {raw_set!r}")
            ref_ids.add(ref)
        sets_by_g[gid] = dict(raw_set)
    if not sets_by_g:
        raise ValueError("Yu-Gi-Oh! catalog must contain at least one set")

    input_cards = document["cards"]
    cards_by_id: dict[str, dict[str, Any]] = {}
    card_ids_by_index: list[str] = []
    for raw_card in input_cards:
        require_allowed_keys(raw_card, required=cards_required, allowed=CARD_ALLOWED_FULL, context="yugioh.card")
        cid = str(raw_card["id"]).lower()
        if strict and str(uuid.UUID(cid)) != cid:
            raise ValueError(f"Non-canonical card UUID: {raw_card['id']!r}")
        if cid in cards_by_id:
            raise ValueError(f"Duplicate card UUID: {cid!r}")
        card_copy = dict(raw_card)
        card_copy["id"] = cid
        if "pc" in card_copy:
            card_copy["pc"] = sorted(card_copy["pc"])
        cards_by_id[cid] = card_copy
        card_ids_by_index.append(cid)

    ref_printings = document.get("referencePrintings") or []
    printings_by_g: dict[int, list[dict[str, Any]]] = {}
    refs_by_g: dict[int, list[dict[str, Any]]] = {}
    seen_printing_ids: set[str] = set()
    seen_product_ids: set[int] = set()

    for is_ref, raw_rows in ((False, document["printings"]), (True, ref_printings)):
        for raw_row in raw_rows:
            require_allowed_keys(
                raw_row,
                required={"id", "c", "g", "k", "e", "ec"},
                allowed=V1_PRINTING_ALLOWED,
                context="yugioh.printing",
            )
            pid_str = str(raw_row["id"]).lower()
            if pid_str in seen_printing_ids:
                raise ValueError(f"Duplicate printing UUID: {pid_str!r}")
            if strict and str(uuid.UUID(pid_str)) != pid_str:
                raise ValueError(f"Non-canonical printing UUID: {raw_row['id']!r}")
            seen_printing_ids.add(pid_str)

            k = raw_row["k"]
            if type(k) is not int or not 0 <= k < len(card_ids_by_index):
                raise ValueError(f"Out-of-range card index k={k!r} for printing {pid_str!r}")
            gid = raw_row["g"]
            if gid not in sets_by_g:
                raise ValueError(f"Unknown set groupID {gid!r} for printing {pid_str!r}")
            if not is_ref and sets_by_g[gid].get("ref") is not None:
                raise ValueError(f"Non-reference printing {pid_str!r} targets reference set {gid}")

            product_id = raw_row.get("p")
            if product_id is not None:
                if type(product_id) is not int or product_id <= 0 or product_id in seen_product_ids:
                    raise ValueError(f"Duplicate or invalid productID {product_id!r} on printing {pid_str!r}")
                seen_product_ids.add(product_id)
                market_group = raw_row.get("pg", gid)
                if market_group not in sets_by_g or market_group <= 0:
                    raise ValueError(f"Invalid market group {market_group!r} on printing {pid_str!r}")

            row_copy = _canonical_printing_fields(raw_row)
            row_copy["id"] = pid_str
            row_copy.pop("k")
            row_copy["cid"] = card_ids_by_index[k]

            if strict:
                _validate_membership(
                    row_copy.get("m"),
                    editions=row_copy["e"],
                    captured_dt=captured_dt,
                    strict=True,
                    context=f"yugioh.printing[{pid_str}]",
                )
                if row_copy.get("pf") is not None:
                    pf_dt = parse_iso_utc(row_copy["pf"]["capturedAt"], field_name="printing.pf.capturedAt")
                    if captured_dt is not None and pf_dt > captured_dt:
                        raise ValueError(f"Printing {pid_str!r} family evidence exceeds capturedAt")

            bucket = refs_by_g if is_ref else printings_by_g
            bucket.setdefault(gid, []).append(row_copy)

    if not document["printings"]:
        raise ValueError("Yu-Gi-Oh! catalog must contain at least one printing")

    incomplete_codes = sorted(document["incompleteCodes"])
    auto_codes = sorted(document["autoEligibleCodes"])
    if not set(incomplete_codes).isdisjoint(auto_codes):
        raise ValueError("incompleteCodes and autoEligibleCodes must be disjoint")

    # Note: zero build-specific timestamps, revision numbers, or generation IDs live in shards.
    meta_doc: dict[str, Any] = {
        "schemaVersion": 2,
        "policyVersion": policy_version,
        "sets": [sets_by_g[gid] for gid in sorted(sets_by_g)],
        "incompleteCodes": incomplete_codes,
        "autoEligibleCodes": auto_codes,
    }
    if "referenceInventory" in document and document["referenceInventory"] is not None:
        ref_inv = dict(document["referenceInventory"])
        require_allowed_keys(
            ref_inv,
            required=REF_INVENTORY_EXACT_KEYS,
            allowed=REF_INVENTORY_EXACT_KEYS,
            context="yugioh.referenceInventory",
        )
        meta_doc["referenceInventory"] = ref_inv
    if include_price_scope:
        from market_price_feeds import grouped_price_rows, yugioh_rows

        meta_doc["priceGroups"] = grouped_price_rows(yugioh_rows(document))

    cards_doc = {
        "schemaVersion": 2,
        "cards": [cards_by_id[cid] for cid in sorted(cards_by_id)],
    }

    shard_entries: list[dict[str, Any]] = []
    shard_bytes_by_path: dict[str, bytes] = {}
    shards_by_id: dict[str, bytes] = {}

    def _register_shard(shard_id: str, kind: str, doc: Mapping[str, Any], *, partition_key: str | None = None) -> None:
        raw = canonical_bytes(doc)
        digest = sha256_hex(raw)
        path = f"{GAME}/v2/shards/{digest}.json"
        entry: dict[str, Any] = {
            "id": shard_id,
            "kind": kind,
            "path": path,
            "sha256": digest,
            "bytes": len(raw),
        }
        if partition_key is not None:
            entry["partitionKey"] = partition_key
        shard_entries.append(entry)
        shard_bytes_by_path[path] = raw
        shards_by_id[shard_id] = raw

    _register_shard("meta", "metadata", meta_doc)
    _register_shard("cards", "cards", cards_doc)

    for gid in sorted(sets_by_g):
        normal_rows = sorted(printings_by_g.get(gid, []), key=_shard_row_sort_key)
        ref_rows = sorted(refs_by_g.get(gid, []), key=_shard_row_sort_key)
        if not normal_rows and not ref_rows:
            continue
        set_entry = sets_by_g[gid]
        ref_slug = set_entry.get("ref")
        shard_id = f"ref:{ref_slug}" if ref_slug is not None else f"set:{gid}"
        shard_doc: dict[str, Any] = {
            "schemaVersion": 2,
            "g": gid,
            "printings": normal_rows,
        }
        if ref_slug is not None:
            shard_doc["ref"] = ref_slug
        if ref_rows:
            shard_doc["referencePrintings"] = ref_rows
        _register_shard(shard_id, "set", shard_doc, partition_key=str(gid))

    generation = str(document["generation"])
    if strict:
        # Preserve original generation; if empty in synthetic fixture, derive content generation.
        generation = generation or ("yugioh-en-" + hashlib.sha256(canonical_bytes(meta_doc)).hexdigest()[:12])

    summary = {
        "setCount": len(sets_by_g),
        "cardCount": len(cards_by_id),
        "printingCount": sum(len(rows) for rows in printings_by_g.values()),
        "referencePrintingCount": sum(len(rows) for rows in refs_by_g.values()),
    }
    if include_price_scope:
        summary["priceScopeVersion"] = 1
    manifest = build_manifest_payload(
        game=GAME,
        revision=revision,
        status=status,
        generation=generation,
        policy_version=policy_version or "minimal-fixture",
        captured_at=captured_at,
        summary=summary,
        shard_entries=shard_entries,
        review_id=review_id,
        parent_revision=parent_revision,
        parent_manifest_sha256=parent_manifest_sha256,
        checkpoint_base_sha256=checkpoint_base_sha256,
        legacy_v1_anchor_sha256=legacy_v1_anchor_sha256,
        ancestors=ancestors,
        limits=limits or limits_for_game(GAME),
    )
    validate_yugioh_v2_assembled(manifest, shards_by_id, strict=strict)
    return manifest, shard_bytes_by_path


def validate_yugioh_v2_assembled(
    manifest: Mapping[str, Any],
    shards_by_id: Mapping[str, bytes],
    *,
    strict: bool = True,
) -> dict[str, Any]:
    """Validate global cross-shard invariants and return a reassembled v1-compatible dict."""
    if manifest["game"] != GAME:
        raise ValueError(f"Expected game {GAME!r}, got {manifest['game']!r}")
    captured_dt = parse_iso_utc(manifest["capturedAt"], field_name="manifest.capturedAt") if strict else None

    shard_entries = {entry["id"]: entry for entry in manifest["shards"]}
    if "meta" not in shard_entries or "cards" not in shard_entries:
        raise ValueError("Yu-Gi-Oh! v2 manifest missing required meta or cards shard")
    for entry in manifest["shards"]:
        kind = entry["kind"]
        sid = entry["id"]
        if kind not in {"metadata", "cards", "set"}:
            raise ValueError(f"Unsupported shard kind {kind!r} in Yu-Gi-Oh! v2 catalog")
        if kind == "metadata" and sid != "meta":
            raise ValueError(f"Unexpected metadata shard id {sid!r}")
        if kind == "cards" and sid != "cards":
            raise ValueError(f"Unexpected cards shard id {sid!r}")
        if kind == "metadata" and sid not in shards_by_id:
            raise ValueError("Missing metadata shard payload")
    if shard_entries["meta"]["kind"] != "metadata" or shard_entries["cards"]["kind"] != "cards":
        raise ValueError("meta/cards shard entries have wrong kinds")

    meta_doc = json.loads(shards_by_id["meta"])
    require_allowed_keys(meta_doc, required=META_SHARD_REQUIRED, allowed=META_SHARD_ALLOWED, context="yugioh.v2.meta")
    if meta_doc["schemaVersion"] != 2:
        raise ValueError(f"Unsupported meta shard schemaVersion: {meta_doc['schemaVersion']!r}")
    if strict and meta_doc["policyVersion"] != manifest["policyVersion"]:
        raise ValueError("meta shard policyVersion mismatches manifest.policyVersion")
    if "referenceInventory" in meta_doc and meta_doc["referenceInventory"] is not None:
        require_allowed_keys(
            meta_doc["referenceInventory"],
            required=REF_INVENTORY_EXACT_KEYS,
            allowed=REF_INVENTORY_EXACT_KEYS,
            context="yugioh.v2.meta.referenceInventory",
        )

    sets_required = SET_REQUIRED_FULL if strict else SET_REQUIRED_MINIMAL
    sets_by_g: dict[int, dict[str, Any]] = {}
    set_dates_by_g: dict[int, str] = {}
    seen_refs: set[str] = set()
    for raw_set in meta_doc["sets"]:
        require_allowed_keys(raw_set, required=sets_required, allowed=SET_ALLOWED_FULL, context="yugioh.v2.set")
        gid = raw_set["g"]
        if type(gid) is not int or gid in sets_by_g:
            raise ValueError(f"Duplicate or invalid set groupID {gid!r} in meta shard")
        ref = raw_set.get("ref")
        if strict:
            if gid < 0 and ref is None:
                raise ValueError(f"Reference set {gid} missing ref slug in meta shard")
            if ref is not None:
                if gid >= 0 or not isinstance(ref, str) or not re.fullmatch(r"[a-z0-9-]{1,48}", ref) or ref in seen_refs:
                    raise ValueError(f"Invalid reference set entry {raw_set!r} in meta shard")
                seen_refs.add(ref)
        sets_by_g[gid] = raw_set
        set_dates_by_g[gid] = str(raw_set.get("d") or "")

    incomplete_codes = list(meta_doc["incompleteCodes"])
    auto_codes = list(meta_doc["autoEligibleCodes"])
    if not set(incomplete_codes).isdisjoint(auto_codes):
        raise ValueError("meta shard incompleteCodes and autoEligibleCodes overlap")

    cards_doc = json.loads(shards_by_id["cards"])
    require_allowed_keys(cards_doc, required=CARDS_SHARD_KEYS, allowed=CARDS_SHARD_KEYS, context="yugioh.v2.cards")
    if cards_doc["schemaVersion"] != 2:
        raise ValueError(f"Unsupported cards shard schemaVersion: {cards_doc['schemaVersion']!r}")

    cards_required = CARD_REQUIRED_FULL if strict else CARD_REQUIRED_MINIMAL
    cards_list: list[dict[str, Any]] = []
    card_index_by_id: dict[str, int] = {}
    for raw_card in cards_doc["cards"]:
        require_allowed_keys(raw_card, required=cards_required, allowed=CARD_ALLOWED_FULL, context="yugioh.v2.card")
        cid = str(raw_card["id"]).lower()
        if strict and str(uuid.UUID(cid)) != raw_card["id"]:
            raise ValueError(f"Non-canonical card UUID {raw_card['id']!r} in cards shard")
        if cid in card_index_by_id:
            raise ValueError(f"Duplicate card UUID {cid!r} in cards shard")
        card_index_by_id[cid] = len(cards_list)
        cards_list.append(raw_card)

    partition_printing_ids: dict[str, list[str]] = {}
    seen_product_ids: set[int] = set()
    by_code: dict[str, list[dict[str, Any]]] = {}
    reassembled_printings: list[dict[str, Any]] = []
    reassembled_refs: list[dict[str, Any]] = []

    printing_required = {"id", "c", "g", "cid", "r", "pn", "e", "ec", "pe"} if strict else {"id", "c", "g", "cid", "e", "ec"}

    for entry in manifest["shards"]:
        if entry["kind"] != "set":
            continue
        shard_id = entry["id"]
        shard_doc = json.loads(shards_by_id[shard_id])
        require_allowed_keys(
            shard_doc,
            required=SET_SHARD_REQUIRED,
            allowed=SET_SHARD_ALLOWED,
            context=f"yugioh.v2.shard[{shard_id}]",
        )
        if shard_doc["schemaVersion"] != 2:
            raise ValueError(f"Unsupported set shard schemaVersion in {shard_id!r}")
        shard_gid = shard_doc["g"]
        if shard_gid not in sets_by_g:
            raise ValueError(f"Set shard {shard_id!r} references unknown set {shard_gid}")
        if entry.get("partitionKey") != str(shard_gid):
            raise ValueError(f"Set shard {shard_id!r} partitionKey mismatches g={shard_gid}")
        set_ref = sets_by_g[shard_gid].get("ref")
        if shard_doc.get("ref") != set_ref:
            raise ValueError(f"Set shard {shard_id!r} ref mismatches meta shard")
        expected_shard_id = f"ref:{set_ref}" if set_ref is not None else f"set:{shard_gid}"
        if shard_id != expected_shard_id:
            raise ValueError(f"Set shard id {shard_id!r} != expected {expected_shard_id!r}")

        ids_in_shard: list[str] = []
        for is_ref, key in ((False, "printings"), (True, "referencePrintings")):
            for raw_row in shard_doc.get(key, []):
                require_allowed_keys(
                    raw_row,
                    required=printing_required,
                    allowed=V2_PRINTING_ALLOWED,
                    context=f"yugioh.v2.shard[{shard_id}].{key}",
                )
                pid_str = str(raw_row["id"]).lower()
                cid = str(raw_row["cid"]).lower()
                if strict:
                    if str(uuid.UUID(pid_str)) != raw_row["id"]:
                        raise ValueError(f"Non-canonical printing UUID {raw_row['id']!r} in shard {shard_id!r}")
                    if str(uuid.UUID(cid)) != raw_row["cid"]:
                        raise ValueError(f"Non-canonical cid UUID {raw_row['cid']!r} on printing {pid_str!r}")
                    if not isinstance(raw_row["r"], str) or not raw_row["r"]:
                        raise ValueError(f"Missing/empty rarity r on printing {pid_str!r}")
                    if not isinstance(raw_row["pn"], str) or not raw_row["pn"]:
                        raise ValueError(f"Missing/empty productName pn on printing {pid_str!r}")
                    if (not isinstance(raw_row["e"], list) or len(raw_row["e"]) != len(set(raw_row["e"]))
                            or not set(raw_row["e"]) <= VALID_EDITIONS):
                        raise ValueError(f"Invalid editions e on printing {pid_str!r}")
                    if (not isinstance(raw_row["pe"], list) or len(raw_row["pe"]) != len(set(raw_row["pe"]))
                            or not set(raw_row["pe"]) <= VALID_EDITIONS):
                        raise ValueError(f"Invalid pricedEditions pe on printing {pid_str!r}")
                    if raw_row["ec"] and (not raw_row["e"] or not raw_row.get("ee")):
                        raise ValueError(f"Certified printing {pid_str!r} missing editions or editionEvidence")
                ids_in_shard.append(pid_str)
                if raw_row["g"] != shard_gid:
                    raise ValueError(
                        f"Printing {pid_str!r} set g={raw_row['g']} mismatches shard {shard_id!r} g={shard_gid}"
                    )
                if not is_ref and sets_by_g[shard_gid].get("ref") is not None:
                    raise ValueError(f"Non-reference printing {pid_str!r} placed in reference set shard {shard_id!r}")
                if cid not in card_index_by_id:
                    raise ValueError(f"Dangling card UUID cid={cid!r} on printing {pid_str!r}")
                product_id = raw_row.get("p")
                if product_id is not None:
                    if type(product_id) is not int or product_id <= 0 or product_id in seen_product_ids:
                        raise ValueError(f"Duplicate or invalid productID {product_id!r} in shard {shard_id!r}")
                    seen_product_ids.add(product_id)
                    market_group = raw_row.get("pg", shard_gid)
                    if market_group not in sets_by_g or market_group <= 0:
                        raise ValueError(f"Invalid market group {market_group!r} on printing {pid_str!r}")
                elif strict:
                    members = raw_row.get("m") or []
                    if (not is_ref or raw_row.get("pg") is not None or raw_row["pe"]
                            or raw_row["ec"] or raw_row.get("pf") is not None
                            or set(raw_row["e"]) != {item["e"] for item in members}
                            or any(item["t"] != "independentlyReviewed" or item.get("q") is not None for item in members)):
                        raise ValueError(f"Invalid unpriced reference printing {pid_str!r}")
                if strict:
                    _validate_membership(
                        raw_row.get("m"),
                        editions=raw_row["e"],
                        captured_dt=captured_dt,
                        strict=True,
                        context=f"yugioh.v2.printing[{pid_str}]",
                    )
                    if raw_row.get("pf") is not None:
                        require_allowed_keys(
                            raw_row["pf"],
                            required=PF_EXACT_KEYS,
                            allowed=PF_EXACT_KEYS,
                            context=f"yugioh.v2.printing[{pid_str}].pf",
                        )
                        if parse_iso_utc(raw_row["pf"]["capturedAt"]) > captured_dt:
                            raise ValueError(f"Printing {pid_str!r} family evidence exceeds capturedAt")
                    if raw_row["c"]:
                        by_code.setdefault(raw_row["c"], []).append(raw_row)

                row_v1 = dict(raw_row)
                row_v1.pop("cid")
                row_v1["k"] = card_index_by_id[cid]
                if is_ref:
                    reassembled_refs.append(row_v1)
                else:
                    reassembled_printings.append(row_v1)

        partition_printing_ids[shard_id] = ids_in_shard

    validate_global_partition_uniqueness(partition_printing_ids)

    if strict:
        for code in auto_codes:
            family = by_code.get(code, [])
            if (len(family) != 1 or family[0].get("art") is not None
                    or family[0].get("ir") is not None
                    or not (family[0]["ec"] or family[0].get("pf") is not None)):
                raise ValueError(f"autoEligibleCode {code!r} violates singleton/admission invariant")

    reassembled_printings.sort(key=lambda row: _reassembled_row_sort_key(row, set_dates_by_g))
    reassembled_refs.sort(key=lambda row: _reassembled_row_sort_key(row, set_dates_by_g))

    summary = manifest["summary"]
    expected_summary = {
        "setCount": len(meta_doc["sets"]),
        "cardCount": len(cards_list),
        "printingCount": len(reassembled_printings),
        "referencePrintingCount": len(reassembled_refs),
    }
    if "priceGroups" in meta_doc:
        from market_price_feeds import grouped_price_rows, yugioh_rows

        expected_summary["priceScopeVersion"] = 1
        expected_groups = grouped_price_rows(yugioh_rows({"printings": reassembled_printings,
                                                        "referencePrintings": reassembled_refs}))
        if canonical_bytes(meta_doc["priceGroups"]) != canonical_bytes(expected_groups):
            raise ValueError("Yu-Gi-Oh! price scope does not match the verified printings and editions")
    if summary != expected_summary:
        raise ValueError(f"Manifest summary {summary!r} does not match assembled counts {expected_summary!r}")

    assembled: dict[str, Any] = {
        "schemaVersion": 1,
        "generation": manifest["generation"],
        "capturedAt": manifest["capturedAt"],
        "sets": meta_doc["sets"],
        "cards": cards_list,
        "printings": reassembled_printings,
        "incompleteCodes": incomplete_codes,
        "autoEligibleCodes": auto_codes,
    }
    if meta_doc["policyVersion"] and meta_doc["policyVersion"] != "minimal-fixture":
        assembled["policyVersion"] = meta_doc["policyVersion"]
    if reassembled_refs:
        assembled["referencePrintings"] = reassembled_refs
    if meta_doc.get("referenceInventory") is not None:
        assembled["referenceInventory"] = meta_doc["referenceInventory"]
    return assembled


def load_parent_release(parent_manifest: Path, revision: int) -> tuple[dict[str, Any], dict[str, Any]]:
    """Read the published parent of revision N + 1 from its tree.

    `parent_manifest` is `yugioh/v2/manifests/<sha256>.json` inside a copy of
    the published site. This checks only the envelope framing: the Swift
    verifier checks the signature when the new release is signed and again
    before publication. Returns the ancestry fields for the new manifest and
    the parent's reassembled v1 catalog for the transition check.
    """
    limits = limits_for_game(GAME)
    raw = _read_limited(parent_manifest, limits.maximum_manifest_bytes)
    payload = validate_manifest_payload(json.loads(validate_signed_envelope_bytes(
        raw, game=GAME, require_production_key=True, max_bytes=limits.maximum_manifest_bytes,
    )), limits=limits)
    if payload["game"] != GAME or payload["status"] != "approved":
        raise ValueError("Expected an approved Yu-Gi-Oh! parent manifest")
    if revision != payload["revision"] + 1:
        raise ValueError("A Yu-Gi-Oh! revision must immediately follow its parent")
    digest = sha256_hex(raw)
    if (parent_manifest.parent.name != "manifests" or parent_manifest.stem != digest
            or parent_manifest.parent.parent.name != "v2" or parent_manifest.parent.parent.parent.name != GAME):
        raise ValueError("Parent manifest must be yugioh/v2/manifests/<its sha256>.json in a published tree")
    manifest, shards = verify_sharded_tree(
        parent_manifest.parents[3], manifest_path=parent_manifest, limits=limits,
        allow_unverified_envelope_structure=True,
    )
    if not payload.get("legacyV1AnchorSHA256"):
        raise ValueError("The parent manifest has no v1 anchor to carry forward")
    ancestry = {
        "parent_revision": payload["revision"],
        "parent_manifest_sha256": digest,
        "ancestors": {**payload.get("ancestors", {}), str(payload["revision"]): digest},
        "legacy_v1_anchor_sha256": payload["legacyV1AnchorSHA256"],
    }
    return ancestry, validate_yugioh_v2_assembled(manifest, shards)


def _read_limited(path: Path, limit: int) -> bytes:
    with Path(path).open("rb") as file:
        raw = file.read(limit + 1)
    if len(raw) > limit:
        raise ValueError(f"{path} exceeds {limit} bytes")
    return raw


def load_hosted_seed_manifest(path: Path) -> tuple[bytes, dict[str, Any]]:
    """Read the signed manifest of an approved hosted revision to bundle as the seed.

    Checks the envelope framing only; the app verifies the signature against
    its production pin before trusting the bundled seed, and the build fails
    unless the committed v1 catalog rebuilds exactly this manifest's payload.
    """
    limits = limits_for_game(GAME)
    raw = _read_limited(path, limits.maximum_manifest_bytes)
    payload = validate_manifest_payload(json.loads(validate_signed_envelope_bytes(
        raw, game=GAME, require_production_key=True, max_bytes=limits.maximum_manifest_bytes,
    )), limits=limits)
    if payload["game"] != GAME or payload["status"] != "approved":
        raise ValueError("A refreshed Yu-Gi-Oh! seed must be an approved hosted revision")
    if not payload.get("legacyV1AnchorSHA256"):
        raise ValueError("A refreshed Yu-Gi-Oh! seed must keep its v1 anchor")
    return raw, payload


def publication_anchor(path: Path = PUBLICATION_ANCHOR) -> str:
    """The pinned v1 anchor of the published Yu-Gi-Oh! revision 1."""
    anchor = json.loads(_read_limited(path, 4096))["legacyV1AnchorSHA256"]
    if not isinstance(anchor, str) or not re.fullmatch(r"[0-9a-f]{64}", anchor):
        raise ValueError("The Yu-Gi-Oh! publication anchor must be a lowercase SHA-256")
    return anchor


def hosted_seed_build_arguments(payload: Mapping[str, Any]) -> dict[str, Any]:
    """The `build_yugioh_v2_from_v1` arguments that reproduce a hosted manifest."""
    return {
        "revision": payload["revision"],
        "status": payload["status"],
        "review_id": payload.get("reviewID"),
        "parent_revision": payload.get("parentRevision"),
        "parent_manifest_sha256": payload.get("parentManifestSHA256"),
        "checkpoint_base_sha256": payload.get("checkpointBaseSHA256"),
        "legacy_v1_anchor_sha256": payload["legacyV1AnchorSHA256"],
        "ancestors": payload.get("ancestors"),
        "include_price_scope": payload["summary"].get("priceScopeVersion") == 1,
    }


def printing_identities(document: Mapping[str, Any]) -> dict[str, dict[str, Any]]:
    """The identity fields `YuGiOhCatalog.Printing.preservesIdentity` compares, by printing ID."""
    cards = document["cards"]
    references = {row["g"]: row.get("ref") for row in document["sets"]}
    identities: dict[str, dict[str, Any]] = {}
    for is_reference, key in ((False, "printings"), (True, "referencePrintings")):
        for row in document.get(key) or []:
            identities[str(row["id"]).lower()] = {
                "card": str(cards[row["k"]]["id"]).lower(), "code": row["c"], "group": row["g"],
                "reference": references.get(row["g"]), "isReference": is_reference,
                "productName": row.get("pn"), "rarity": row.get("r"), "artLabel": row.get("art"),
                "productID": row.get("p"),
                "marketGroupID": (row.get("pg") or row["g"]) if row.get("p") is not None else None,
            }
    return identities


def _preserves_identity(new: Mapping[str, Any], old: Mapping[str, Any]) -> bool:
    fixed = ("card", "code", "group", "reference", "isReference", "productName", "rarity", "artLabel")
    if any(new[field] != old[field] for field in fixed):
        return False
    if old["isReference"] and old["productID"] is None and new["productID"] is not None:
        return True
    return new["productID"] == old["productID"] and new["marketGroupID"] == old["marketGroupID"]


_EDITION_ORDER = {"yugioh1stEdition": 0, "yugiohUnlimited": 1, "yugiohLimited": 2}
_MEMBERSHIP_FIELDS = ("e", "t", "q", "h", "s", "st")
_FAMILY_FIELDS = ("rule", "url", "sha256", "count", "capturedAt", "productsSHA256", "groupID", "codePrefix",
                  "language", "rarities")


def _set_info(row: Mapping[str, Any]) -> tuple:
    """The fields of `YuGiOhCatalog.SetInfo`."""
    return row["g"], row["n"], row["a"], row["d"], row.get("ref")


def decoded_printings(document: Mapping[str, Any]) -> dict[str, tuple]:
    """Every field `YuGiOhCatalog.Printing` decodes and compares, by printing ID.

    Same-generation catalogs must be equal on exactly these values, as the app's
    `printingByID == printingByID` requires; row keys the app ignores are left out.
    """
    cards = document["cards"]
    sets = {row["g"]: _set_info(row) for row in document["sets"]}
    result: dict[str, tuple] = {}
    for is_reference, key in ((False, "printings"), (True, "referencePrintings")):
        for row in document.get(key) or []:
            card = cards[row["k"]]
            family = row.get("pf")
            result[str(row["id"]).lower()] = (
                row["c"], sets[row["g"]], (str(card["id"]).lower(), card["n"], frozenset(card["pc"])), is_reference,
                row["r"], row.get("art"), row.get("p"), row["pn"],
                (row.get("pg") or row["g"]) if row.get("p") is not None else None,
                row.get("vr"), row.get("on"), row.get("dn"),
                tuple(sorted(row["e"], key=_EDITION_ORDER.__getitem__)), row["ec"], row.get("ee"), tuple(row["pe"]),
                tuple(tuple(m.get(field) for field in _MEMBERSHIP_FIELDS) for m in row.get("m") or []),
                row.get("ir"), row.get("canonicalLink"),
                None if family is None else tuple(
                    tuple(family[f]) if f == "rarities" else family.get(f) for f in _FAMILY_FIELDS),
                row.get("img"),
            )
    return result


def transition_problems(old: Mapping[str, Any], new: Mapping[str, Any], *, reviewed_same_snapshot: bool = False) -> list[str]:
    """Mirror of `YuGiOhCatalog.validateTransition`: why an app holding `old` would refuse `new`.

    `TestFixtures/YuGiOhDelivery/transition-cases.json` holds the cases both implementations must agree on.
    """
    problems = []
    old_at = parse_iso_utc(old["capturedAt"], field_name="capturedAt")
    new_at = parse_iso_utc(new["capturedAt"], field_name="capturedAt")
    same_generation = new["generation"] == old["generation"]
    if new_at < old_at:
        problems.append("capturedAt moves backwards")
    elif not (same_generation or new_at > old_at or reviewed_same_snapshot):
        problems.append("new generation without a later capturedAt")
    old_ids, new_ids = printing_identities(old), printing_identities(new)
    if same_generation and (new_at != old_at or decoded_printings(new) != decoded_printings(old)
                            or {row["g"]: _set_info(row) for row in new["sets"]}
                            != {row["g"]: _set_info(row) for row in old["sets"]}
                            or set(new["autoEligibleCodes"]) != set(old["autoEligibleCodes"])
                            or set(new["incompleteCodes"]) != set(old["incompleteCodes"])):
        problems.append("same generation with different content")
    dropped = sorted(set(old_ids) - set(new_ids))
    changed = sorted(pid for pid, row in old_ids.items() if pid in new_ids and not _preserves_identity(new_ids[pid], row))
    if dropped:
        problems.append(f"{len(dropped)} printing(s) dropped, first {dropped[:5]}")
    if changed:
        problems.append(f"{len(changed)} printing identity change(s), first {changed[:5]}")
    return problems


def load_and_reassemble_yugioh_v2(
    path: Path,
    *,
    strict: bool = True,
    limits: CatalogV2Limits | None = None,
) -> dict[str, Any]:
    """Load, hash-verify, globally validate, and reassemble a v2 sharded directory."""
    path = Path(path)
    if path.is_file():
        manifest_path = path
        root = path.parent
        for ancestor in manifest_path.parents:
            if ancestor.name == "manifests" and ancestor.parent.name == "v2" and ancestor.parent.parent.name == GAME:
                root = ancestor.parent.parent.parent
                break
    else:
        manifest_path = None
        root = path
    manifest, shards_by_id = verify_sharded_tree(
        root,
        manifest_path=manifest_path,
        limits=limits or limits_for_game(GAME),
    )
    return validate_yugioh_v2_assembled(manifest, shards_by_id, strict=strict)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    build_p = subparsers.add_parser("build", help="Shard a v1 Yu-Gi-Oh! catalog.json into a v2 tree")
    build_p.add_argument("--input", type=Path, required=True)
    build_p.add_argument("--output-dir", type=Path, required=True)
    build_p.add_argument("--revision", type=int, default=1)
    build_p.add_argument("--status", default="bundled")
    build_p.add_argument("--review-id", default=None)
    build_p.add_argument("--with-price-scope", action="store_true",
                         help="Bind compact price groups in the manifest's metadata shard")
    build_p.add_argument("--bundled-v1", type=Path,
                         help="Anchor an approved release to the exact v1 bytes used by the app")
    build_p.add_argument("--parent-manifest", type=Path,
                         help="Published yugioh/v2/manifests/<sha256>.json of revision N, for revision N + 1")
    build_p.add_argument("--app-bundle", action="store_true",
                         help="Replace the generated app resource with a bundled manifest and its shards")
    build_p.add_argument("--hosted-manifest", type=Path,
                         help="With --app-bundle: bundle this signed approved manifest, rebuilt exactly from --input")
    build_p.add_argument("--publication-anchor", type=Path, default=PUBLICATION_ANCHOR,
                         help="Pinned revision 1 v1 anchor that approved revisions and refreshed seeds must carry")

    verify_p = subparsers.add_parser("verify", help="Verify a v2 sharded Yu-Gi-Oh! catalog directory")
    verify_p.add_argument("--input-dir", type=Path, required=True)

    args = parser.parse_args(argv)
    if args.command == "build":
        if args.bundled_v1 is not None and args.status != "approved":
            parser.error("--bundled-v1 requires approved status")
        if args.parent_manifest is not None and args.status != "approved":
            parser.error("--parent-manifest requires approved status")
        if args.status == "approved" and args.revision > 1 and args.parent_manifest is None:
            parser.error("Approved revisions above 1 require --parent-manifest")
        if args.hosted_manifest is not None and not args.app_bundle:
            parser.error("--hosted-manifest requires --app-bundle")
        if args.app_bundle:
            if args.status != "bundled":
                parser.error("--app-bundle requires bundled status")
            if args.input.resolve().is_relative_to(args.output_dir.resolve()):
                parser.error("--output-dir cannot contain the publisher input")
            if args.output_dir.is_symlink() or (args.output_dir.exists() and (
                not args.output_dir.is_dir()
                or any(child.name not in {"catalog.json", "manifest.json", HOSTED_SEED_MANIFEST_NAME, GAME}
                       for child in args.output_dir.iterdir())
            )):
                parser.error("--output-dir contains files outside the generated Yu-Gi-Oh! seed")
        source_bytes = args.input.read_bytes()
        v1 = json.loads(source_bytes)
        anchor_bytes = source_bytes if args.app_bundle else (
            args.bundled_v1.read_bytes() if args.bundled_v1 else None
        )
        ancestry: dict[str, Any] = {}
        legacy_anchor = sha256_hex(anchor_bytes) if anchor_bytes is not None else None
        if args.parent_manifest is not None:
            ancestry, parent_catalog = load_parent_release(args.parent_manifest, args.revision)
            # Every revision keeps revision 1's v1 anchor. After a seed refresh the
            # app's catalog.json is a later revision's, so the parent is the source.
            inherited = ancestry.pop("legacy_v1_anchor_sha256")
            if legacy_anchor is not None and legacy_anchor != inherited:
                print("Refusing a revision with a different v1 anchor from its parent; omit --bundled-v1 "
                      "after a seed refresh", file=sys.stderr)
                return 1
            legacy_anchor = inherited
            problems = transition_problems(parent_catalog, v1, reviewed_same_snapshot=True)
            if problems:
                print("Refusing a revision the app would reject: " + "; ".join(problems), file=sys.stderr)
                return 1
        if args.status == "approved" and legacy_anchor != publication_anchor(args.publication_anchor):
            print("Refusing an approved revision whose v1 anchor is not the pinned revision 1 anchor "
                  f"in {args.publication_anchor}", file=sys.stderr)
            return 1
        hosted_raw: bytes | None = None
        if args.hosted_manifest is not None:
            hosted_raw, hosted_payload = load_hosted_seed_manifest(args.hosted_manifest)
            if hosted_payload["legacyV1AnchorSHA256"] != publication_anchor(args.publication_anchor):
                print("Refusing the refreshed seed: its manifest does not carry the pinned revision 1 anchor",
                      file=sys.stderr)
                return 1
            manifest, shard_bytes = build_yugioh_v2_from_v1(v1, **hosted_seed_build_arguments(hosted_payload))
            if canonical_bytes(validate_manifest_payload(manifest, limits=limits_for_game(GAME))) != \
                    canonical_bytes(hosted_payload):
                print("Refusing the refreshed seed: the committed catalog does not rebuild the hosted "
                      f"revision {hosted_payload['revision']} manifest exactly", file=sys.stderr)
                return 1
        else:
            manifest, shard_bytes = build_yugioh_v2_from_v1(
                v1,
                revision=args.revision,
                status=args.status,
                review_id=args.review_id,
                legacy_v1_anchor_sha256=legacy_anchor,
                include_price_scope=args.with_price_scope,
                **ancestry,
            )
        if args.app_bundle:
            args.output_dir.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=args.output_dir.parent, prefix=".yugioh-seed-") as scratch:
                tree = Path(scratch) / "seed"
                write_sharded_tree(tree, manifest=manifest, shard_bytes_by_path=shard_bytes,
                                   write_immutable_manifest=False)
                if hosted_raw is not None:
                    # The app trusts the signed envelope itself, so bundle its exact bytes.
                    (tree / "manifest.json").write_bytes(hosted_raw)
                if args.output_dir.exists():
                    shutil.rmtree(args.output_dir)
                tree.rename(args.output_dir)
            print(f"Packaged {len(manifest['shards'])} verified Yu-Gi-Oh! shards in {args.output_dir}")
            return 0
        manifest_file = write_sharded_tree(
            args.output_dir,
            manifest=manifest,
            shard_bytes_by_path=shard_bytes,
            write_bundled_manifest=True,
        )
        print(
            f"Built Yu-Gi-Oh! v2 shards: {len(manifest['shards'])} shards, "
            f"{manifest['totalShardBytes']} bytes, manifest={manifest_file}"
        )
        return 0

    reassembled = load_and_reassemble_yugioh_v2(args.input_dir)
    print(
        f"Verified Yu-Gi-Oh! v2 sharded catalog: {len(reassembled['sets'])} sets, "
        f"{len(reassembled['cards'])} cards, {len(reassembled['printings'])} printings, "
        f"{len(reassembled.get('referencePrintings', []))} referencePrintings"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
