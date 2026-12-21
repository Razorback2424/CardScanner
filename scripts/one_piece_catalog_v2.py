#!/usr/bin/env python3
"""Lossless One Piece v1 → v2 sharder and reassembler (completion plan C2 groundwork).

The input is a signed One Piece v1 release envelope, such as the bundled
`OnePieceCatalogSeed/one-piece-catalog-release.json` or a published revision.
Every record moves to a shard unchanged; `assemble` rebuilds the v1 payload
exactly (canonical JSON equality), which is the carry-over check C2 needs for
identities, printing IDs, event-stamp and premium-reprint decisions, and
marketplace mappings.

Shards:
- `meta` (metadata): release header, products, variants, corrections and
  product appearances;
- `cards` (cards): canonical cards;
- `indexes` (supplement): the release's lookup indexes, kept as published;
- `inventories` (supplement): provider inventory snapshots, in published order;
- `unnumbered-observations` (supplement): observations without a printed number;
- `set:<code>` (set): that set's printings, their artworks and the
  observations that cite its printed numbers.

A set code is the prefix of a printed number (`OP06-118` → `OP06`). Grouping by
set keeps a revision's changed shards close to the sets that changed.

The v1 envelope's SHA-256 becomes `legacyV1AnchorSHA256`. Verify the signed
v1 envelope with the Swift publisher before using a production release here.
Use `check --release RELEASE --output-dir DIR` to retain the validated
unsigned tree for C2 reader development.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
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

GAME = "one-piece"
POLICY_VERSION = "one-piece-registry-1"
SHARD_SCHEMA_VERSION = 1
PAYLOAD_KEYS = frozenset({"catalogKind", "generatedAt", "indexes", "inventories", "observations",
                          "registry", "revision", "rulesVersion", "schemaVersion"})
REGISTRY_KEYS = frozenset({"appearances", "artworks", "canonicalCards", "corrections", "printings",
                           "products", "schemaVersion", "variants"})
HEADER_KEYS = ("catalogKind", "generatedAt", "revision", "rulesVersion", "schemaVersion")
META_REGISTRY_KEYS = ("appearances", "corrections", "products", "schemaVersion", "variants")


def set_code(printed_number: str) -> str:
    code = printed_number.split("-", 1)[0]
    if not code or not code.isalnum():
        raise ValueError(f"Unrecognized One Piece printed number: {printed_number!r}")
    return code


def card_set(canonical_card_id: str) -> str:
    return set_code(canonical_card_id.rsplit(":", 1)[-1])


def v1_payload(envelope_bytes: bytes) -> dict[str, Any]:
    payload = json.loads(validate_signed_envelope_bytes(envelope_bytes, game=GAME))
    require_allowed_keys(payload, required=PAYLOAD_KEYS, allowed=PAYLOAD_KEYS, context="one-piece.payload")
    require_allowed_keys(payload["registry"], required=REGISTRY_KEYS, allowed=REGISTRY_KEYS,
                         context="one-piece.registry")
    if payload["catalogKind"] != "one-piece" or payload["schemaVersion"] != 1:
        raise ValueError("Unsupported One Piece release")
    return payload


def _sorted_by_id(rows: list[Mapping[str, Any]], label: str) -> None:
    ids = [row["id"] for row in rows]
    if ids != sorted(ids) or len(ids) != len(set(ids)):
        raise ValueError(f"One Piece {label} must be unique and sorted by id")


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


def build_one_piece_v2_payload(
    payload: Mapping[str, Any],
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
    """Shard a validated One Piece v1-format payload. Records are moved, never rewritten."""
    require_allowed_keys(payload, required=PAYLOAD_KEYS, allowed=PAYLOAD_KEYS, context="one-piece.payload")
    require_allowed_keys(payload["registry"], required=REGISTRY_KEYS, allowed=REGISTRY_KEYS,
                         context="one-piece.registry")
    if payload["catalogKind"] != "one-piece" or payload["schemaVersion"] != 1:
        raise ValueError("Unsupported One Piece release")
    registry = payload["registry"]
    for label, rows in (("printings", registry["printings"]), ("artworks", registry["artworks"]),
                        ("canonicalCards", registry["canonicalCards"]), ("observations", payload["observations"])):
        _sorted_by_id(rows, label)

    artwork_set: dict[str, str] = {}
    sets: dict[str, dict[str, list[Any]]] = {}

    def bucket(code: str) -> dict[str, list[Any]]:
        return sets.setdefault(code, {"printings": [], "artworks": [], "observations": []})

    for printing in registry["printings"]:
        code = card_set(printing["canonicalCardID"])
        bucket(code)["printings"].append(printing)
        if artwork_set.setdefault(printing["artworkID"], code) != code:
            raise ValueError(f"Artwork {printing['artworkID']} is shared across sets")
    for artwork in registry["artworks"]:
        if artwork["id"] not in artwork_set:
            raise ValueError(f"Artwork {artwork['id']} has no printing")
        bucket(artwork_set[artwork["id"]])["artworks"].append(artwork)
    unnumbered = []
    for observation in payload["observations"]:
        number = (observation.get("printedEvidence") or {}).get("number")
        if number:
            bucket(set_code(number))["observations"].append(observation)
        else:
            unnumbered.append(observation)

    entries: list[dict[str, Any]] = []
    blobs: dict[str, bytes] = {}
    meta = {"header": {key: payload[key] for key in HEADER_KEYS},
            "registry": {key: registry[key] for key in META_REGISTRY_KEYS}}
    _shard(entries, blobs, "meta", "metadata", meta)
    _shard(entries, blobs, "cards", "cards", {"canonicalCards": registry["canonicalCards"]})
    _shard(entries, blobs, "indexes", "supplement", {"indexes": payload["indexes"]})
    _shard(entries, blobs, "inventories", "supplement", {"inventories": payload["inventories"]})
    _shard(entries, blobs, "unnumbered-observations", "supplement", {"observations": unnumbered})
    for code in sorted(sets):
        _shard(entries, blobs, f"set:{code}", "set", {"setCode": code, **sets[code]}, partition=code)

    limits = limits or limits_for_game(GAME)
    manifest = build_manifest_payload(
        game=GAME, revision=revision, status=status,
        generation=f"one-piece-{sha256_hex(canonical_bytes(payload))[:12]}",
        policy_version=POLICY_VERSION, captured_at=payload["generatedAt"],
        summary={"canonicalCards": len(registry["canonicalCards"]), "printings": len(registry["printings"]),
                 "sets": len(sets), "v1Revision": payload["revision"]},
        shard_entries=entries, review_id=review_id, parent_revision=parent_revision,
        parent_manifest_sha256=parent_manifest_sha256,
        legacy_v1_anchor_sha256=legacy_v1_anchor_sha256,
        checkpoint_base_sha256=checkpoint_base_sha256, ancestors=ancestors, limits=limits,
    )
    return validate_manifest_payload(manifest, limits=limits), blobs


def build_one_piece_v2(
    envelope_bytes: bytes,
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
    """Shard a signed v1 release. Records are moved, never rewritten."""
    return build_one_piece_v2_payload(
        v1_payload(envelope_bytes),
        revision=revision,
        status=status,
        review_id=review_id,
        parent_revision=parent_revision,
        parent_manifest_sha256=parent_manifest_sha256,
        checkpoint_base_sha256=checkpoint_base_sha256,
        legacy_v1_anchor_sha256=legacy_v1_anchor_sha256 or sha256_hex(envelope_bytes),
        ancestors=ancestors,
        limits=limits,
    )


def assemble(manifest: Mapping[str, Any], shards: Mapping[str, bytes]) -> dict[str, Any]:
    """Rebuild the exact v1 payload from a verified v2 manifest and its shard bytes."""
    documents = {}
    for entry in manifest["shards"]:
        document = json.loads(shards[entry["path"]])
        if document.pop("schemaVersion") != SHARD_SCHEMA_VERSION:
            raise ValueError(f"Unsupported One Piece shard {entry['id']}")
        documents[entry["id"]] = document
    meta = documents["meta"]
    registry = dict(meta["registry"])
    registry["canonicalCards"] = documents["cards"]["canonicalCards"]
    set_documents = [documents[entry["id"]] for entry in manifest["shards"] if entry["kind"] == "set"]
    for field, target in (("printings", registry), ("artworks", registry)):
        target[field] = sorted((row for doc in set_documents for row in doc[field]), key=lambda row: row["id"])
    observations = sorted([*documents["unnumbered-observations"]["observations"],
                           *(row for doc in set_documents for row in doc["observations"])], key=lambda row: row["id"])
    payload = dict(meta["header"])
    payload.update(registry=registry, observations=observations,
                   indexes=documents["indexes"]["indexes"], inventories=documents["inventories"]["inventories"])
    return payload


def load_staged_release(site: Path, pointer: Mapping[str, Any]) -> tuple[dict[str, Any], bytes]:
    """Validate the tree and rebuild the payload named by an authenticated pointer."""
    path = pointer["manifestPath"]
    digest = pointer["manifestSHA256"]
    if path != f"{GAME}/v2/manifests/{digest}.json" or not isinstance(digest, str) or (
        len(digest) != 64 or any(c not in "0123456789abcdef" for c in digest)
    ):
        raise ValueError("Invalid One Piece v2 manifest path")
    manifest_path = site / path
    manifest, shards = verify_sharded_tree(site, manifest_path=manifest_path, limits=limits_for_game(GAME),
                                          allow_unverified_envelope_structure=True)
    manifest_bytes = manifest_path.read_bytes()
    if manifest["game"] != GAME or manifest["status"] != "approved" or (
        manifest["revision"] != pointer["revision"] or len(manifest_bytes) != pointer["manifestBytes"]
        or sha256_hex(manifest_bytes) != digest
    ):
        raise ValueError("One Piece v2 pointer does not match its signed manifest")
    return assemble(manifest, {entry["path"]: shards[entry["id"]] for entry in manifest["shards"]}), manifest_bytes


def write_seed(output: Path, manifest_bytes: bytes, shards: Mapping[str, bytes]) -> None:
    """Package the manifest and raw-DEFLATE shards as a generated app resource."""
    if output.is_symlink() or (output.exists() and (
        not output.is_dir() or any(child.name not in {"manifest.json", GAME} for child in output.iterdir())
    )):
        raise ValueError("Output contains files outside the generated One Piece seed")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix=".one-piece-seed-") as scratch:
        tree = Path(scratch) / "seed"
        (tree / GAME / "v2" / "shards").mkdir(parents=True)
        (tree / "manifest.json").write_bytes(manifest_bytes)
        for path, raw in shards.items():
            compressor = zlib.compressobj(level=9, wbits=-zlib.MAX_WBITS)
            (tree / (path + ".deflate")).write_bytes(compressor.compress(raw) + compressor.flush())
        if output.exists():
            shutil.rmtree(output)
        tree.rename(output)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["check", "bundle-seed", "candidate"])
    parser.add_argument("--release", type=Path, help="Signed One Piece v1 release envelope")
    parser.add_argument("--payload", type=Path,
                        help="With candidate and --parent-manifest, unsigned canonical v1-format candidate payload")
    parser.add_argument("--parent-manifest", type=Path,
                        help="With candidate and --payload, signed parent v2 manifest envelope")
    parser.add_argument("--config", type=Path,
                        default=Path(__file__).resolve().parents[1] / "Config/OnePieceCatalogV2Production.xcconfig",
                        help="With --parent-manifest, xcconfig carrying ONE_PIECE_CATALOG_V2_PINNED_KEYS")
    parser.add_argument("--output-dir", type=Path, help="Write the checked tree or the compressed app seed")
    parser.add_argument("--hosted-manifest", type=Path, help="With bundle-seed, rebuild this exact signed v2 seed")
    parser.add_argument("--review-id", help="With candidate, the review that approved the revision")
    args = parser.parse_args(argv)
    if args.command == "candidate" and (args.output_dir is None or not args.review_id):
        parser.error("candidate requires --output-dir and --review-id")
    if args.command == "bundle-seed" and args.output_dir is None:
        parser.error("bundle-seed requires --output-dir")
    if args.hosted_manifest and args.command != "bundle-seed":
        parser.error("--hosted-manifest requires bundle-seed")
    if bool(args.payload) != bool(args.parent_manifest):
        parser.error("--payload and --parent-manifest must be supplied together")
    if args.payload and args.command != "candidate":
        parser.error("--payload and --parent-manifest require candidate")
    if args.payload and args.release:
        parser.error("--release cannot be combined with --payload and --parent-manifest")
    if not args.release and not (args.payload and args.parent_manifest):
        parser.error("--release is required unless candidate uses --payload and --parent-manifest")
    if args.output_dir:
        out_resolved = args.output_dir.resolve()
        for source_path in (args.release, args.payload, args.parent_manifest):
            if source_path and source_path.resolve().is_relative_to(out_resolved):
                parser.error("--output-dir cannot contain the release input")
    if args.payload and args.parent_manifest:
        import base64
        from market_price_feeds import verified_envelope_payload
        from publish_catalog import one_piece_keys

        parent_bytes = args.parent_manifest.read_bytes()
        limits = limits_for_game(GAME)
        keys = one_piece_keys(args.config)
        parent = validate_manifest_payload(json.loads(
            verified_envelope_payload(parent_bytes, {key: base64.b64decode(value) for key, value in keys.items()},
                                      GAME, limits.maximum_manifest_bytes)
        ), limits=limits)
        if parent["game"] != GAME or parent["status"] != "approved":
            parser.error("--parent-manifest must carry an approved One Piece revision")
        expected_payload = json.loads(args.payload.read_bytes())
        parent_v1_rev = parent["summary"]["v1Revision"]
        if type(expected_payload.get("revision")) is not int or expected_payload["revision"] <= parent_v1_rev:
            parser.error(f"--payload revision {expected_payload.get('revision')!r} must exceed parent v1Revision {parent_v1_rev}")
        parent_sha256 = sha256_hex(parent_bytes)
        manifest, shards = build_one_piece_v2_payload(
            expected_payload,
            revision=parent["revision"] + 1,
            status="approved",
            review_id=args.review_id,
            parent_revision=parent["revision"],
            parent_manifest_sha256=parent_sha256,
            checkpoint_base_sha256=parent.get("checkpointBaseSHA256"),
            legacy_v1_anchor_sha256=parent.get("legacyV1AnchorSHA256"),
            ancestors={**parent.get("ancestors", {}), str(parent["revision"]): parent_sha256},
            limits=limits,
        )
        manifest_bytes = canonical_bytes(manifest)
    else:
        raw = args.release.read_bytes()
        expected_payload = v1_payload(raw)
        if args.hosted_manifest:
            limits = limits_for_game(GAME)
            with args.hosted_manifest.open("rb") as stream:
                manifest_bytes = stream.read(limits.maximum_manifest_bytes + 1)
            hosted = validate_manifest_payload(json.loads(
                validate_signed_envelope_bytes(manifest_bytes, max_bytes=limits.maximum_manifest_bytes)
            ), limits=limits)
            if hosted["game"] != GAME or hosted["status"] != "approved":
                parser.error("--hosted-manifest must carry an approved One Piece revision")
            manifest, shards = build_one_piece_v2(raw, revision=hosted["revision"], status="approved",
                review_id=hosted.get("reviewID"), parent_revision=hosted.get("parentRevision"),
                parent_manifest_sha256=hosted.get("parentManifestSHA256"),
                checkpoint_base_sha256=hosted.get("checkpointBaseSHA256"),
                legacy_v1_anchor_sha256=hosted.get("legacyV1AnchorSHA256"), ancestors=hosted.get("ancestors"))
            if canonical_bytes(manifest) != canonical_bytes(hosted):
                parser.error("the One Piece seed does not rebuild the hosted manifest")
        elif args.command == "candidate":
            # Revision 1 anchors to the seed the app generates from this same
            # release, so installs of that seed accept it.
            seed, _ = build_one_piece_v2(raw)
            manifest, shards = build_one_piece_v2(raw, revision=1, status="approved", review_id=args.review_id,
                checkpoint_base_sha256=sha256_hex(canonical_bytes(seed)),
                legacy_v1_anchor_sha256=seed.get("legacyV1AnchorSHA256"))
            manifest_bytes = canonical_bytes(manifest)
        else:
            manifest, shards = build_one_piece_v2(raw)
            manifest_bytes = canonical_bytes(manifest)
    if canonical_bytes(assemble(manifest, shards)) != canonical_bytes(expected_payload):
        print("One Piece v2 shards do not reassemble the v1 release", file=sys.stderr)
        return 1
    largest = max(entry["bytes"] for entry in manifest["shards"])
    print(f"Lossless: {len(manifest['shards'])} shards, {manifest['totalShardBytes']} bytes, "
          f"largest {largest}, v1 revision {manifest['summary']['v1Revision']}")
    if args.command == "bundle-seed":
        write_seed(args.output_dir, manifest_bytes, shards)
    elif args.output_dir is not None:
        path = write_sharded_tree(args.output_dir, manifest=manifest, shard_bytes_by_path=shards)
        print(f"Unsigned tree: {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
