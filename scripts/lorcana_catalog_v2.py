#!/usr/bin/env python3
"""Deterministic Lorcana Stage 3 v2 sharder, verifier and reassembler (Track C1).

The input is the reviewed Lorcana seed directory: `discovery.json` (source
records, sealed products and coverage) and `market.json` (the physical
catalog bound to those exact discovery bytes). The output is a v2 tree built
with `catalog_sharding`:

- `meta` (metadata): physical schema, review time, corrections and the
  discovery binding;
- `cards` (cards): canonical cards;
- `discovery` (supplement): the exact committed `discovery.json` bytes, so the
  discovery binding and the app's discovery generation stay unchanged;
- `set:<providerSetCode>` (set): that set's print families, physical printings
  and footer universes.

Lorcana has no hosted v1 channel. The first hosted revision anchors to the
app's generated bundled seed through `checkpointBaseSHA256`; later revisions
name their parent and every earlier revision in `ancestors`. `--app-bundle`
writes the bundled seed the Xcode build ships: the unsigned bundled manifest
plus raw-DEFLATE shards.

Seed refresh: commit an approved hosted revision's signed manifest as
`hosted-manifest.json` beside the reviewed seed, with the seed files that
revision was built from. The build then bundles that exact signed envelope
(the app verifies it against the production pin) and fails unless the
committed seed rebuilds its payload exactly. The refreshed seed is the app's
new fresh-install anchor; later revisions reach it through `ancestors`, and
installs anchored to the generated seed keep `checkpointBaseSHA256`.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import shutil
import sys
import tempfile
from typing import Any, Mapping
import zlib

from build_lorcana_market_catalog import footer_key, validate_source_universes
from catalog_sharding import (
    CatalogV2Limits,
    DEFAULT_BUNDLED_MANIFEST_NAME,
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

GAME = "lorcana"
POLICY_VERSION = "lorcana-physical-2"
DEFLATE_SUFFIX = ".deflate"
# A committed signed hosted manifest that replaces the generated bundled seed manifest.
HOSTED_SEED_MANIFEST_NAME = "hosted-manifest.json"
SWIFT_REFERENCE_DATE = datetime(2001, 1, 1, tzinfo=timezone.utc)

MARKET_KEYS = frozenset({
    "schemaVersion", "reviewedAt", "discoverySHA256", "printFamilies",
    "canonicalCards", "physicalPrintings", "universes", "corrections",
})
META_KEYS = frozenset({"schemaVersion", "reviewedAt", "discoverySHA256", "corrections"})
CARDS_KEYS = frozenset({"schemaVersion", "canonicalCards"})
SET_KEYS = frozenset({"schemaVersion", "providerSetCode", "printFamilies", "physicalPrintings", "universes"})
SHARD_SCHEMA_VERSION = 1


def _footer(row: Mapping[str, Any]) -> str:
    return footer_key(row["footer"])


def _discovery_document(discovery_bytes: bytes) -> dict[str, Any]:
    document = json.loads(discovery_bytes)
    if not isinstance(document, dict) or document.get("schemaVersion") != 1:
        raise ValueError("Unsupported Lorcana discovery schema")
    # The committed file is canonical JSON plus one newline. Keeping its exact
    # bytes keeps the market binding and the app's discovery generation.
    if discovery_bytes != canonical_bytes(document) + b"\n":
        raise ValueError("Lorcana discovery.json must be canonical JSON followed by one newline")
    return document


def captured_at(reviewed_at: Any) -> str:
    """`reviewedAt` is a Swift reference-date interval (seconds since 2001)."""
    if type(reviewed_at) not in (int, float) or not 0 < reviewed_at < 4_000_000_000:
        raise ValueError(f"Invalid Lorcana reviewedAt: {reviewed_at!r}")
    moment = SWIFT_REFERENCE_DATE + timedelta(seconds=reviewed_at)
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ")


def build_lorcana_v2(
    discovery_bytes: bytes,
    market: Mapping[str, Any],
    *,
    revision: int = 1,
    status: str = "bundled",
    review_id: str | None = None,
    parent_revision: int | None = None,
    parent_manifest_sha256: str | None = None,
    checkpoint_base_sha256: str | None = None,
    ancestors: Mapping[str, str] | None = None,
    limits: CatalogV2Limits | None = None,
) -> tuple[dict[str, Any], dict[str, bytes]]:
    """Shard a reviewed Lorcana seed. Every record is kept exactly; only its file changes."""
    require_allowed_keys(market, required=MARKET_KEYS, allowed=MARKET_KEYS, context="lorcana.market")
    if market["schemaVersion"] != 2:
        raise ValueError(f"Unsupported Lorcana physical schema: {market['schemaVersion']!r}")
    discovery = _discovery_document(discovery_bytes)
    if market["discoverySHA256"] != sha256_hex(discovery_bytes):
        raise ValueError("Lorcana physical catalog is bound to different discovery bytes")
    validate_source_universes(discovery["cards"], market)

    families_by_set: dict[str, list[dict[str, Any]]] = {}
    set_by_footer: dict[str, str] = {}
    for family in market["printFamilies"]:
        key = _footer(family)
        code = family["providerSetCode"]
        if not isinstance(code, str) or not code or key in set_by_footer:
            raise ValueError(f"Invalid or duplicate Lorcana print family: {key}")
        set_by_footer[key] = code
        families_by_set.setdefault(code, []).append(dict(family))

    printings_by_set: dict[str, list[dict[str, Any]]] = {}
    printing_ids: set[str] = set()
    for printing in market["physicalPrintings"]:
        pid = printing["id"]
        code = printing["providerSetCode"]
        if pid in printing_ids or code not in families_by_set:
            raise ValueError(f"Duplicate or unscoped Lorcana printing: {pid}")
        if set_by_footer.get(footer_key(printing["identity"]["footer"])) != code:
            raise ValueError(f"Lorcana printing set differs from its print family: {pid}")
        printing_ids.add(pid)
        printings_by_set.setdefault(code, []).append(dict(printing))

    universes_by_set: dict[str, list[dict[str, Any]]] = {}
    universe_footers: set[str] = set()
    for universe in market["universes"]:
        key = _footer(universe)
        if key in universe_footers or key not in set_by_footer:
            raise ValueError(f"Duplicate or familyless Lorcana universe: {key}")
        if not set(universe["printingIDs"]) <= printing_ids:
            raise ValueError(f"Lorcana universe names an unknown printing: {key}")
        universe_footers.add(key)
        universes_by_set.setdefault(set_by_footer[key], []).append(dict(universe))

    card_ids = [card["id"] for card in market["canonicalCards"]]
    if len(set(card_ids)) != len(card_ids) or not card_ids or not printing_ids:
        raise ValueError("Lorcana catalog needs unique canonical cards and printings")

    shard_entries: list[dict[str, Any]] = []
    shard_bytes_by_path: dict[str, bytes] = {}

    def register(shard_id: str, kind: str, raw: bytes, partition_key: str | None = None) -> None:
        digest = sha256_hex(raw)
        path = f"{GAME}/v2/shards/{digest}.json"
        if path in shard_bytes_by_path:
            raise ValueError(f"Two Lorcana shards share content: {shard_id}")
        entry: dict[str, Any] = {"id": shard_id, "kind": kind, "path": path, "sha256": digest, "bytes": len(raw)}
        if partition_key is not None:
            entry["partitionKey"] = partition_key
        shard_entries.append(entry)
        shard_bytes_by_path[path] = raw

    register("meta", "metadata", canonical_bytes({
        "schemaVersion": SHARD_SCHEMA_VERSION,
        "reviewedAt": market["reviewedAt"],
        "discoverySHA256": market["discoverySHA256"],
        "corrections": sorted(market["corrections"], key=lambda row: row["id"]),
    }))
    register("cards", "cards", canonical_bytes({
        "schemaVersion": SHARD_SCHEMA_VERSION,
        "canonicalCards": sorted(market["canonicalCards"], key=lambda row: row["id"]),
    }))
    register("discovery", "supplement", bytes(discovery_bytes))
    for code in sorted(families_by_set):
        register(f"set:{code}", "set", canonical_bytes({
            "schemaVersion": SHARD_SCHEMA_VERSION,
            "providerSetCode": code,
            "printFamilies": sorted(families_by_set[code], key=_footer),
            "physicalPrintings": sorted(printings_by_set.get(code, []), key=lambda row: row["id"]),
            "universes": sorted(universes_by_set.get(code, []), key=_footer),
        }), partition_key=code)

    # Content generation: the same reviewed records always shard to the same name.
    generation = "lorcana-en-" + sha256_hex(canonical_bytes(sorted(
        (entry["id"], entry["sha256"]) for entry in shard_entries
    )))[:24]
    manifest = build_manifest_payload(
        game=GAME,
        revision=revision,
        status=status,
        generation=generation,
        policy_version=POLICY_VERSION,
        captured_at=captured_at(market["reviewedAt"]),
        summary={
            "setCount": len(families_by_set),
            "canonicalCardCount": len(card_ids),
            "printingCount": len(printing_ids),
            "discoveryCardCount": len(discovery["cards"]),
            "sealedProductCount": len(discovery["sealed"]),
        },
        shard_entries=shard_entries,
        review_id=review_id,
        parent_revision=parent_revision,
        parent_manifest_sha256=parent_manifest_sha256,
        checkpoint_base_sha256=checkpoint_base_sha256,
        ancestors=ancestors,
        limits=limits or limits_for_game(GAME),
    )
    shards_by_id = {entry["id"]: shard_bytes_by_path[entry["path"]] for entry in manifest["shards"]}
    reassemble_lorcana_v2(manifest, shards_by_id)
    return manifest, shard_bytes_by_path


def reassemble_lorcana_v2(manifest: Mapping[str, Any], shards_by_id: Mapping[str, bytes]) -> tuple[bytes, dict[str, Any]]:
    """Rebuild the exact discovery bytes and the physical catalog records."""
    if manifest["game"] != GAME:
        raise ValueError(f"Expected a Lorcana manifest, got {manifest['game']!r}")
    kinds = {entry["id"]: entry["kind"] for entry in manifest["shards"]}
    expected = {"meta": "metadata", "cards": "cards", "discovery": "supplement"}
    for shard_id, kind in kinds.items():
        if expected.get(shard_id, "set" if shard_id.startswith("set:") else None) != kind:
            raise ValueError(f"Unexpected Lorcana shard {shard_id!r} of kind {kind!r}")
    if not set(expected) <= set(kinds) or set(shards_by_id) != set(kinds):
        raise ValueError("Lorcana manifest lacks its metadata, cards or discovery shard")

    meta = json.loads(shards_by_id["meta"])
    require_allowed_keys(meta, required=META_KEYS, allowed=META_KEYS, context="lorcana.meta")
    cards = json.loads(shards_by_id["cards"])
    require_allowed_keys(cards, required=CARDS_KEYS, allowed=CARDS_KEYS, context="lorcana.cards")
    if meta["schemaVersion"] != SHARD_SCHEMA_VERSION or cards["schemaVersion"] != SHARD_SCHEMA_VERSION:
        raise ValueError("Unsupported Lorcana shard schema")
    discovery_bytes = shards_by_id["discovery"]
    discovery = _discovery_document(discovery_bytes)
    if meta["discoverySHA256"] != sha256_hex(discovery_bytes):
        raise ValueError("Lorcana discovery shard differs from the physical binding")

    market: dict[str, Any] = {
        "schemaVersion": 2,
        "reviewedAt": meta["reviewedAt"],
        "discoverySHA256": meta["discoverySHA256"],
        "printFamilies": [],
        "canonicalCards": cards["canonicalCards"],
        "physicalPrintings": [],
        "universes": [],
        "corrections": meta["corrections"],
    }
    for entry in manifest["shards"]:
        if entry["kind"] != "set":
            continue
        shard = json.loads(shards_by_id[entry["id"]])
        require_allowed_keys(shard, required=SET_KEYS, allowed=SET_KEYS, context=f"lorcana.{entry['id']}")
        code = shard["providerSetCode"]
        if shard["schemaVersion"] != SHARD_SCHEMA_VERSION or entry["id"] != f"set:{code}" \
                or entry.get("partitionKey") != code or not shard["printFamilies"]:
            raise ValueError(f"Lorcana set shard {entry['id']!r} is mislabelled")
        if any(row["providerSetCode"] != code for row in shard["printFamilies"] + shard["physicalPrintings"]):
            raise ValueError(f"Lorcana set shard {entry['id']!r} holds another set's records")
        for key in ("printFamilies", "physicalPrintings", "universes"):
            market[key].extend(shard[key])
    families = {_footer(row): row["providerSetCode"] for row in market["printFamilies"]}
    if len(families) != len(market["printFamilies"]) or any(
        families.get(_footer(row)) is None for row in market["universes"]
    ):
        raise ValueError("Lorcana shards repeat a family or orphan a universe")
    validate_source_universes(discovery["cards"], market)

    summary = manifest["summary"]
    counts = {
        "setCount": sum(1 for kind in kinds.values() if kind == "set"),
        "canonicalCardCount": len(market["canonicalCards"]),
        "printingCount": len(market["physicalPrintings"]),
        "discoveryCardCount": len(discovery["cards"]),
        "sealedProductCount": len(discovery["sealed"]),
    }
    if dict(summary) != counts:
        raise ValueError(f"Lorcana manifest summary {dict(summary)!r} differs from its shards {counts!r}")
    return bytes(discovery_bytes), market


def transition_problems(old: Mapping[str, Any], new: Mapping[str, Any]) -> list[str]:
    """The app's `LorcanaPhysicalCatalog.validateTransition` rules, as a publisher pre-check."""
    problems: list[str] = []
    new_families = {_footer(row): row for row in new["printFamilies"]}
    for row in old["printFamilies"]:
        current = new_families.get(_footer(row))
        if current is None or not {canonical_bytes(a) for a in row["sourceAliases"]} <= \
                {canonical_bytes(a) for a in current["sourceAliases"]}:
            problems.append(f"print family {_footer(row)} dropped or lost a source alias")
    new_cards = {row["id"]: row for row in new["canonicalCards"]}
    for row in old["canonicalCards"]:
        current = new_cards.get(row["id"])
        if current is None or not set(row["relationshipEvidenceReferences"]) <= \
                set(current["relationshipEvidenceReferences"]):
            problems.append(f"canonical card {row['id']} dropped or lost evidence")
    if not {canonical_bytes(c) for c in old["corrections"]} <= {canonical_bytes(c) for c in new["corrections"]}:
        problems.append("a correction was dropped")
    new_printings = {row["id"]: row for row in new["physicalPrintings"]}
    for row in old["physicalPrintings"]:
        current = new_printings.get(row["id"])
        if current is None:
            problems.append(f"printing {row['id']} dropped")
            continue
        new_finishes = {f["finish"]: set(f["evidenceReferences"]) for f in current["finishes"]}
        if canonical_bytes(current["identity"]) != canonical_bytes(row["identity"]):
            problems.append(f"printing {row['id']} changed identity")
        if any(f["finish"] not in new_finishes or not set(f["evidenceReferences"]) <= new_finishes[f["finish"]]
               for f in row["finishes"]):
            problems.append(f"printing {row['id']} lost a finish or its evidence")
        if not {canonical_bytes(a) for a in row["sourceAliases"]} <= {canonical_bytes(a) for a in current["sourceAliases"]} \
                or not {canonical_bytes(e) for e in row["identityEvidence"]} <= \
                {canonical_bytes(e) for e in current["identityEvidence"]}:
            problems.append(f"printing {row['id']} lost an alias or identity evidence")
        if row["status"] == "superseded" and current["status"] != "superseded":
            problems.append(f"printing {row['id']} left superseded status")
    if new["reviewedAt"] < old["reviewedAt"]:
        problems.append("review time moved backwards")
    return problems


def load_hosted_seed_manifest(path: Path) -> tuple[bytes, dict[str, Any]]:
    """Read the signed manifest of an approved hosted revision to bundle as the seed.

    Checks the envelope framing only; the app verifies the signature against
    its production pin before trusting the bundled seed.
    """
    limits = limits_for_game(GAME)
    raw = _read_bounded(path, limits.maximum_manifest_bytes)
    payload = validate_manifest_payload(json.loads(validate_signed_envelope_bytes(
        raw, game=GAME, require_production_key=True, max_bytes=limits.maximum_manifest_bytes,
    )), limits=limits)
    if payload["game"] != GAME or payload["status"] != "approved":
        raise ValueError("A refreshed Lorcana seed must be an approved hosted revision")
    if not payload.get("checkpointBaseSHA256"):
        raise ValueError("A refreshed Lorcana seed must keep the generated seed's anchor")
    return raw, payload


def hosted_seed_build_arguments(payload: Mapping[str, Any]) -> dict[str, Any]:
    """The `build_lorcana_v2` arguments that reproduce a hosted manifest."""
    return {
        "revision": payload["revision"],
        "status": payload["status"],
        "review_id": payload.get("reviewID"),
        "parent_revision": payload.get("parentRevision"),
        "parent_manifest_sha256": payload.get("parentManifestSHA256"),
        "checkpoint_base_sha256": payload.get("checkpointBaseSHA256"),
        "ancestors": payload.get("ancestors"),
    }


def read_seed_dir(seed_dir: Path) -> tuple[bytes, dict[str, Any]]:
    if (seed_dir / "browse-prices.json").exists():
        # Not carried by the v2 shards yet; refuse rather than drop it silently.
        raise ValueError("Lorcana v2 shards do not carry browse-prices.json yet")
    discovery_bytes = (seed_dir / "discovery.json").read_bytes()
    market = json.loads((seed_dir / "market.json").read_bytes())
    return discovery_bytes, market


def bundled_seed_manifest(seed_dir: Path) -> dict[str, Any]:
    """The unsigned manifest the Xcode build generates from the committed seed."""
    discovery_bytes, market = read_seed_dir(seed_dir)
    manifest, _ = build_lorcana_v2(discovery_bytes, market)
    return manifest


def bundled_anchor_sha256(seed_dir: Path) -> str:
    """The app's fresh-install anchor: the digest of the manifest bytes it bundles.

    That is the committed signed hosted manifest after a seed refresh, and the
    generated unsigned manifest otherwise.
    """
    hosted = seed_dir / HOSTED_SEED_MANIFEST_NAME
    if hosted.exists():
        return sha256_hex(load_hosted_seed_manifest(hosted)[0])
    return sha256_hex(canonical_bytes(bundled_seed_manifest(seed_dir)))


def _read_bounded(path: Path, limit: int) -> bytes:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Missing or symlinked file: {path}")
    with path.open("rb") as stream:
        raw = stream.read(limit + 1)
    if len(raw) > limit:
        raise ValueError(f"File exceeds {limit} bytes: {path}")
    return raw


def load_tree(path: Path) -> tuple[dict[str, Any], dict[str, bytes]]:
    """Load a plain v2 tree, a published immutable manifest, or an app seed of DEFLATE shards."""
    limits = limits_for_game(GAME)
    root = path if path.is_dir() else path.parent
    manifest_path = path if path.is_file() else path / DEFAULT_BUNDLED_MANIFEST_NAME
    if manifest_path.parent.name == "manifests":
        root = manifest_path.parents[3]
    raw = _read_bounded(manifest_path, limits.maximum_manifest_bytes)
    document = json.loads(raw)
    if isinstance(document, dict) and set(document) == {"keyID", "payload", "signature"}:
        document = json.loads(validate_signed_envelope_bytes(raw, max_bytes=limits.maximum_manifest_bytes))
    manifest = validate_manifest_payload(document, limits=limits)
    if manifest["game"] != GAME:
        raise ValueError("Expected a Lorcana manifest")
    first = manifest["shards"][0]["path"]
    if (root / (first + DEFLATE_SUFFIX)).is_file() and not (root / first).exists():
        shards: dict[str, bytes] = {}
        for entry in manifest["shards"]:
            size = entry["bytes"]
            compressed = _read_bounded(root / (entry["path"] + DEFLATE_SUFFIX), size + size // 100 + 64)
            decoded = inflate_shard(compressed, size)
            if sha256_hex(decoded) != entry["sha256"]:
                raise ValueError(f"Corrupt Lorcana seed shard {entry['id']!r}")
            shards[entry["id"]] = decoded
        return manifest, shards
    manifest, shards = verify_sharded_tree(root, manifest_path=manifest_path, limits=limits,
                                           allow_unverified_envelope_structure=True)
    return manifest, shards


def load_and_reassemble_lorcana_v2(path: Path) -> tuple[bytes, dict[str, Any]]:
    manifest, shards = load_tree(path)
    return reassemble_lorcana_v2(manifest, shards)


def deflate(raw: bytes) -> bytes:
    encoder = zlib.compressobj(level=9, wbits=-zlib.MAX_WBITS)
    return encoder.compress(raw) + encoder.flush()


def inflate_shard(raw: bytes, expected_size: int) -> bytes:
    decoder = zlib.decompressobj(wbits=-zlib.MAX_WBITS)
    decoded = decoder.decompress(raw, expected_size + 1)
    if len(decoded) != expected_size or not decoder.eof or decoder.unused_data or decoder.unconsumed_tail:
        raise ValueError("Invalid Lorcana raw DEFLATE shard size or stream")
    return decoded


def load_parent_release(parent_manifest: Path, revision: int) -> tuple[dict[str, Any], dict[str, Any]]:
    """Ancestry fields for revision N + 1 and the parent's physical catalog."""
    raw = _read_bounded(parent_manifest, limits_for_game(GAME).maximum_manifest_bytes)
    manifest, shards = load_tree(parent_manifest)
    if manifest["status"] != "approved" or manifest["revision"] + 1 != revision:
        raise ValueError("--parent-manifest must be the approved revision immediately before --revision")
    _, market = reassemble_lorcana_v2(manifest, shards)
    digest = sha256_hex(raw)
    ancestors = dict(manifest.get("ancestors") or {})
    ancestors[str(manifest["revision"])] = digest
    return {
        "parent_revision": manifest["revision"],
        "parent_manifest_sha256": digest,
        "checkpoint_base_sha256": manifest.get("checkpointBaseSHA256"),
        "ancestors": ancestors,
    }, market


def write_app_seed(output_dir: Path, manifest: Mapping[str, Any], shard_bytes: Mapping[str, bytes],
                   manifest_bytes: bytes | None = None) -> None:
    """Replace `output_dir` with the bundled manifest and its raw-DEFLATE shards.

    `manifest_bytes` is the exact signed envelope of a refreshed seed.
    """
    output_dir.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output_dir.parent, prefix=".lorcana-seed-") as scratch:
        tree = Path(scratch) / "seed"
        (tree / GAME / "v2" / "shards").mkdir(parents=True)
        for path, raw in shard_bytes.items():
            (tree / (path + DEFLATE_SUFFIX)).write_bytes(deflate(raw))
        (tree / DEFAULT_BUNDLED_MANIFEST_NAME).write_bytes(manifest_bytes or canonical_bytes(manifest))
        verified, shards = load_tree(tree)
        reassemble_lorcana_v2(verified, shards)
        if output_dir.exists():
            shutil.rmtree(output_dir)
        tree.rename(output_dir)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    subparsers = parser.add_subparsers(dest="command", required=True)

    build_p = subparsers.add_parser("build", help="Shard a reviewed Lorcana seed directory into a v2 tree")
    build_p.add_argument("--seed-dir", type=Path, required=True, help="Directory with discovery.json and market.json")
    build_p.add_argument("--output-dir", type=Path, required=True)
    build_p.add_argument("--revision", type=int, default=1)
    build_p.add_argument("--status", default="bundled", choices=["bundled", "candidate_not_deployed", "approved"])
    build_p.add_argument("--review-id", default=None)
    build_p.add_argument("--bundled-seed-dir", type=Path,
                         help="The app's committed seed directory; revision 1 anchors to the manifest it bundles")
    build_p.add_argument("--parent-manifest", type=Path,
                         help="Published lorcana/v2/manifests/<sha256>.json of revision N, for revision N + 1")
    build_p.add_argument("--app-bundle", action="store_true",
                         help="Write the app resource: the bundled manifest and raw-DEFLATE shards")
    build_p.add_argument("--hosted-manifest", type=Path,
                         help="With --app-bundle: bundle this approved signed manifest instead (seed refresh)")

    verify_p = subparsers.add_parser("verify", help="Verify and reassemble a Lorcana v2 tree or app seed")
    verify_p.add_argument("--input", type=Path, required=True)

    reassemble_p = subparsers.add_parser("reassemble", help="Write discovery.json and market.json from a v2 tree")
    reassemble_p.add_argument("--input", type=Path, required=True)
    reassemble_p.add_argument("--output-dir", type=Path, required=True)

    anchor_p = subparsers.add_parser("anchor", help="Print the bundled-seed anchor digest for a seed directory")
    anchor_p.add_argument("--seed-dir", type=Path, required=True)

    args = parser.parse_args(argv)
    if args.command == "anchor":
        print(bundled_anchor_sha256(args.seed_dir))
        return 0
    if args.command == "verify":
        discovery_bytes, market = load_and_reassemble_lorcana_v2(args.input)
        print(f"Verified Lorcana v2 catalog: {len(market['physicalPrintings'])} printings, "
              f"{len(market['canonicalCards'])} canonical cards, discovery {sha256_hex(discovery_bytes)}")
        return 0
    if args.command == "reassemble":
        discovery_bytes, market = load_and_reassemble_lorcana_v2(args.input)
        args.output_dir.mkdir(parents=True, exist_ok=True)
        (args.output_dir / "discovery.json").write_bytes(discovery_bytes)
        (args.output_dir / "market.json").write_bytes(canonical_bytes(market) + b"\n")
        print(f"Reassembled Lorcana catalog into {args.output_dir}")
        return 0

    if args.hosted_manifest is not None and not args.app_bundle:
        parser.error("--hosted-manifest requires --app-bundle")
    if args.app_bundle and (args.status != "bundled" or args.revision != 1 or args.parent_manifest
                            or args.bundled_seed_dir or args.review_id):
        parser.error("--app-bundle builds only the bundled seed: revision 1, or --hosted-manifest")
    if args.status != "approved" and (args.parent_manifest or args.bundled_seed_dir):
        parser.error("Anchors and parents belong to approved revisions")
    if args.status == "approved":
        if args.revision == 1 and args.bundled_seed_dir is None:
            parser.error("Approved revision 1 must anchor to --bundled-seed-dir")
        if args.revision > 1 and args.parent_manifest is None:
            parser.error("Approved revisions above 1 require --parent-manifest")
        if args.revision > 1 and args.bundled_seed_dir is not None:
            parser.error("Revisions above 1 inherit their anchor from --parent-manifest")
    if args.app_bundle and args.seed_dir.resolve().is_relative_to(args.output_dir.resolve()):
        parser.error("--output-dir cannot contain the seed input")

    discovery_bytes, market = read_seed_dir(args.seed_dir)
    if args.hosted_manifest is not None:
        hosted_raw, hosted_payload = load_hosted_seed_manifest(args.hosted_manifest)
        manifest, shard_bytes = build_lorcana_v2(discovery_bytes, market,
                                                 **hosted_seed_build_arguments(hosted_payload))
        if canonical_bytes(manifest) != canonical_bytes(hosted_payload):
            print("Refusing the refreshed seed: the committed seed does not rebuild the hosted "
                  f"revision {hosted_payload['revision']} manifest exactly", file=sys.stderr)
            return 1
        write_app_seed(args.output_dir, manifest, shard_bytes, manifest_bytes=hosted_raw)
        print(f"Packaged hosted revision {manifest['revision']}: {len(manifest['shards'])} verified Lorcana "
              f"shards in {args.output_dir}")
        return 0
    ancestry: dict[str, Any] = {}
    if args.bundled_seed_dir is not None:
        ancestry["checkpoint_base_sha256"] = bundled_anchor_sha256(args.bundled_seed_dir)
    if args.parent_manifest is not None:
        ancestry, parent_market = load_parent_release(args.parent_manifest, args.revision)
        problems = transition_problems(parent_market, market)
        if problems:
            print("Refusing a revision the app would reject: " + "; ".join(problems[:20]), file=sys.stderr)
            return 1
    manifest, shard_bytes = build_lorcana_v2(
        discovery_bytes, market, revision=args.revision, status=args.status,
        review_id=args.review_id, **ancestry,
    )
    if args.app_bundle:
        write_app_seed(args.output_dir, manifest, shard_bytes)
        print(f"Packaged {len(manifest['shards'])} verified Lorcana shards in {args.output_dir}")
        return 0
    manifest_file = write_sharded_tree(args.output_dir, manifest=manifest, shard_bytes_by_path=shard_bytes)
    print(f"Built Lorcana v2 tree: {len(manifest['shards'])} shards, {manifest['totalShardBytes']} bytes, "
          f"manifest={manifest_file}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
