#!/usr/bin/env python3
"""Shared Stage 3 v2 signed pointer, manifest, and content-addressed shard contracts.

Pure standard library. Defines deterministic canonical JSON serialization,
fail-closed unknown-key checks, bounded ancestry/envelope size validation, and
local sharded directory read/write verification reused across Stage 3 tools.
"""

from __future__ import annotations

import base64
from dataclasses import dataclass
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import re
from typing import Any, Mapping, Sequence

HEX64_RE = re.compile(r"^[0-9a-f]{64}$")
GAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,31}$")
GENERATION_RE = re.compile(r"^[a-z0-9][a-z0-9-]{1,95}$")
KEY_ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]{1,63}$")
REVIEW_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
SHARD_ID_RE = re.compile(r"^[A-Za-z0-9:._-]{1,128}$")
DEFAULT_BUNDLED_MANIFEST_NAME = "manifest.json"
VALID_STATUSES = frozenset({"approved", "candidate_not_deployed", "bundled"})
VALID_SHARD_KINDS = frozenset({"metadata", "cards", "set", "supplement"})
KIND_SORT_ORDER = {"metadata": 0, "cards": 1, "supplement": 2, "set": 3}

ENVELOPE_KEYS = frozenset({"keyID", "payload", "signature"})
POINTER_REQUIRED_KEYS = frozenset({
    "schemaVersion",
    "game",
    "revision",
    "status",
    "generation",
    "policyVersion",
    "publishedAt",
    "manifestPath",
    "manifestSHA256",
    "manifestBytes",
})
POINTER_OPTIONAL_KEYS = frozenset({
    "parentRevision",
    "parentManifestSHA256",
    "reviewID",
})
POINTER_ALL_KEYS = POINTER_REQUIRED_KEYS | POINTER_OPTIONAL_KEYS

MANIFEST_REQUIRED_KEYS = frozenset({
    "schemaVersion",
    "game",
    "revision",
    "status",
    "generation",
    "policyVersion",
    "capturedAt",
    "totalShardBytes",
    "summary",
    "shards",
})
MANIFEST_OPTIONAL_KEYS = frozenset({
    "reviewID",
    "parentRevision",
    "parentManifestSHA256",
    "checkpointBaseSHA256",
    "legacyV1AnchorSHA256",
    "ancestors",
})
MANIFEST_ALL_KEYS = MANIFEST_REQUIRED_KEYS | MANIFEST_OPTIONAL_KEYS

SHARD_ENTRY_REQUIRED_KEYS = frozenset({"id", "kind", "path", "sha256", "bytes"})
SHARD_ENTRY_OPTIONAL_KEYS = frozenset({"partitionKey"})
SHARD_ENTRY_ALL_KEYS = SHARD_ENTRY_REQUIRED_KEYS | SHARD_ENTRY_OPTIONAL_KEYS

BASE64URL_ENVELOPE_OVERHEAD_BYTES = 256


@dataclass(frozen=True)
class CatalogV2Limits:
    """Configurable per-game limits for signed pointers, manifests, and shards."""

    maximum_pointer_bytes: int = 16 * 1024
    maximum_manifest_bytes: int = 4 * 1024 * 1024
    maximum_shard_bytes: int = 8 * 1024 * 1024
    maximum_shard_count: int = 4096
    maximum_total_catalog_bytes: int = 64 * 1024 * 1024
    maximum_ancestors: int = 2048


DEFAULT_LIMITS_BY_GAME: dict[str, CatalogV2Limits] = {
    "yugioh": CatalogV2Limits(maximum_total_catalog_bytes=64 * 1024 * 1024),
    "lorcana": CatalogV2Limits(maximum_shard_bytes=16 * 1024 * 1024, maximum_total_catalog_bytes=64 * 1024 * 1024),
    "one-piece": CatalogV2Limits(maximum_shard_bytes=16 * 1024 * 1024, maximum_total_catalog_bytes=128 * 1024 * 1024),
    "pokemon": CatalogV2Limits(maximum_total_catalog_bytes=128 * 1024 * 1024),
    "magic": CatalogV2Limits(maximum_manifest_bytes=8 * 1024 * 1024, maximum_shard_bytes=16 * 1024 * 1024, maximum_total_catalog_bytes=256 * 1024 * 1024),
}


def limits_for_game(game: str) -> CatalogV2Limits:
    return DEFAULT_LIMITS_BY_GAME.get(game, CatalogV2Limits())


def canonical_bytes(value: Any) -> bytes:
    """Serialize JSON canonically (UTF-8, sorted keys, no NaN/Inf, compact)."""
    return json.dumps(
        value,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=False,
        allow_nan=False,
    ).encode("utf-8")


def sha256_hex(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def encode_url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def decode_url(value: str) -> bytes:
    if not isinstance(value, str) or not value or not re.fullmatch(r"[A-Za-z0-9_-]+", value):
        raise ValueError("Invalid canonical base64url string")
    padded = value + "=" * (-len(value) % 4)
    raw = base64.urlsafe_b64decode(padded.encode("ascii"))
    if encode_url(raw) != value:
        raise ValueError("Non-canonical base64url encoding")
    return raw


def estimated_signed_envelope_bytes(payload_bytes: int) -> int:
    """Account for base64url expansion (4/3x) plus keyID/signature JSON wrapper."""
    if type(payload_bytes) is not int or payload_bytes <= 0:
        raise ValueError(f"Invalid payload byte count: {payload_bytes!r}")
    return ((payload_bytes + 2) // 3) * 4 + BASE64URL_ENVELOPE_OVERHEAD_BYTES


def parse_iso_utc(raw: str, *, field_name: str = "timestamp") -> datetime:
    if not isinstance(raw, str) or not raw.strip():
        raise ValueError(f"Missing {field_name}")
    normalized = raw[:-1] + "+00:00" if raw.endswith("Z") else raw
    # Xcode's system Python also runs the app bundle generator. Older Python
    # releases require a colon in ISO offsets such as the retained +0000 stamps.
    normalized = re.sub(r"([+-][0-9]{2})([0-9]{2})$", r"\1:\2", normalized)
    try:
        dt = datetime.fromisoformat(normalized)
    except ValueError as exc:
        raise ValueError(f"Invalid ISO-8601 {field_name}: {raw!r}") from exc
    if dt.tzinfo is None:
        raise ValueError(f"Timezone offset required for {field_name}: {raw!r}")
    return dt.astimezone(timezone.utc)


def require_allowed_keys(
    obj: Mapping[str, Any],
    *,
    required: frozenset[str],
    allowed: frozenset[str],
    context: str,
) -> None:
    if not isinstance(obj, Mapping):
        raise ValueError(f"{context} must be a JSON object")
    keys = set(obj.keys())
    missing = sorted(required - keys)
    if missing:
        raise ValueError(f"{context} missing required keys: {missing}")
    unknown = sorted(keys - allowed)
    if unknown:
        raise ValueError(f"{context} contains unsupported keys: {unknown}")


def _validate_hex64(value: Any, *, field_name: str) -> str:
    if not isinstance(value, str) or not HEX64_RE.fullmatch(value):
        raise ValueError(f"Invalid 64-char hex digest for {field_name}: {value!r}")
    return value


def _validate_header(
    *,
    game: Any,
    revision: Any,
    status: Any,
    generation: Any,
    policy_version: Any,
    review_id: Any,
    parent_revision: Any,
    parent_manifest_sha256: Any,
    context: str,
) -> None:
    if not isinstance(game, str) or not GAME_RE.fullmatch(game):
        raise ValueError(f"{context}: invalid game identifier {game!r}")
    if type(revision) is not int or not 1 <= revision <= 100_000:
        raise ValueError(f"{context}: invalid revision {revision!r}")
    if status not in VALID_STATUSES:
        raise ValueError(f"{context}: invalid status {status!r}")
    if not isinstance(generation, str) or not GENERATION_RE.fullmatch(generation):
        raise ValueError(f"{context}: invalid generation {generation!r}")
    if not isinstance(policy_version, str) or not policy_version.strip():
        raise ValueError(f"{context}: empty policyVersion")
    if status == "approved":
        if not isinstance(review_id, str) or not REVIEW_ID_RE.fullmatch(review_id):
            raise ValueError(f"{context}: approved release requires valid reviewID")
    elif review_id is not None and (not isinstance(review_id, str) or not REVIEW_ID_RE.fullmatch(review_id)):
        raise ValueError(f"{context}: invalid reviewID {review_id!r}")
    if parent_revision is not None:
        if type(parent_revision) is not int or not 1 <= parent_revision < revision:
            raise ValueError(f"{context}: parentRevision {parent_revision!r} out of range for revision {revision}")
        if parent_manifest_sha256 is None:
            raise ValueError(f"{context}: parentManifestSHA256 required when parentRevision is set")
    if parent_manifest_sha256 is not None:
        _validate_hex64(parent_manifest_sha256, field_name=f"{context}.parentManifestSHA256")


def validate_signed_envelope_bytes(
    raw: bytes,
    *,
    game: str | None = None,
    require_production_key: bool = False,
    max_bytes: int | None = None,
) -> bytes:
    """Bound raw envelope bytes BEFORE JSON parsing, then validate wire framing.

    WARNING: Structural wire validation ONLY (envelope keys, byte cap, key-ID
    prefix, canonical base64url, and 64-byte signature shape). This helper does
    NOT verify Ed25519 cryptographic signatures; cryptographic authenticity is
    enforced separately (PR 3.2 / Swift wire verifiers).
    """
    if max_bytes is not None and len(raw) > max_bytes:
        raise ValueError(f"Signed envelope raw bytes exceed limit: {len(raw)} > {max_bytes}")
    envelope = json.loads(raw)
    if not isinstance(envelope, Mapping):
        raise ValueError("signedEnvelope must decode to a JSON object")
    return validate_signed_envelope_structure(
        envelope,
        game=game,
        require_production_key=require_production_key,
        max_bytes=max_bytes,
    )


def validate_signed_envelope_structure(
    envelope: Mapping[str, Any],
    *,
    game: str | None = None,
    require_production_key: bool = False,
    max_bytes: int | None = None,
) -> bytes:
    """Validate envelope framing ONLY (not cryptographic Ed25519 signature authenticity)."""
    require_allowed_keys(envelope, required=ENVELOPE_KEYS, allowed=ENVELOPE_KEYS, context="signedEnvelope")
    raw_envelope = canonical_bytes(dict(envelope))
    if max_bytes is not None and len(raw_envelope) > max_bytes:
        raise ValueError(f"Signed envelope exceeds limit: {len(raw_envelope)} > {max_bytes}")
    key_id = envelope["keyID"]
    if not isinstance(key_id, str) or not KEY_ID_RE.fullmatch(key_id):
        raise ValueError(f"Invalid keyID: {key_id!r}")
    if game is not None:
        prefix = f"{game}-production-" if require_production_key else f"{game}-"
        if not key_id.startswith(prefix):
            raise ValueError(f"keyID {key_id!r} does not match expected prefix {prefix!r}")
    sig_raw = decode_url(envelope["signature"])
    if len(sig_raw) != 64 or len(envelope["signature"]) != 86:
        raise ValueError("Invalid Ed25519 signature byte length")
    return decode_url(envelope["payload"])


def shard_sort_key(entry: Mapping[str, Any]) -> tuple[int, str]:
    kind = str(entry.get("kind") or "")
    return (KIND_SORT_ORDER.get(kind, 99), str(entry.get("id") or ""))


def validate_manifest_payload(
    manifest: Mapping[str, Any],
    *,
    limits: CatalogV2Limits | None = None,
) -> dict[str, Any]:
    """Validate a v2 manifest payload strictly (keys, hashes, paths, bounds, ancestry)."""
    require_allowed_keys(
        manifest,
        required=MANIFEST_REQUIRED_KEYS,
        allowed=MANIFEST_ALL_KEYS,
        context="manifest",
    )
    if manifest["schemaVersion"] != 2:
        raise ValueError(f"Unsupported manifest schemaVersion: {manifest['schemaVersion']!r}")

    game = manifest["game"]
    effective_limits = limits or limits_for_game(game if isinstance(game, str) else "")

    raw_payload = canonical_bytes(dict(manifest))
    if len(raw_payload) > effective_limits.maximum_manifest_bytes:
        raise ValueError("Manifest payload exceeds maximumManifestBytes")
    if estimated_signed_envelope_bytes(len(raw_payload)) > effective_limits.maximum_manifest_bytes:
        raise ValueError("Manifest signed envelope would exceed maximumManifestBytes")

    _validate_header(
        game=game,
        revision=manifest["revision"],
        status=manifest["status"],
        generation=manifest["generation"],
        policy_version=manifest["policyVersion"],
        review_id=manifest.get("reviewID"),
        parent_revision=manifest.get("parentRevision"),
        parent_manifest_sha256=manifest.get("parentManifestSHA256"),
        context="manifest",
    )
    parse_iso_utc(manifest["capturedAt"], field_name="manifest.capturedAt")

    if manifest.get("checkpointBaseSHA256") is not None:
        _validate_hex64(manifest["checkpointBaseSHA256"], field_name="manifest.checkpointBaseSHA256")
    if manifest.get("legacyV1AnchorSHA256") is not None:
        _validate_hex64(manifest["legacyV1AnchorSHA256"], field_name="manifest.legacyV1AnchorSHA256")

    ancestors = manifest.get("ancestors")
    revision = manifest["revision"]
    parent_revision = manifest.get("parentRevision")
    if ancestors is not None:
        if not isinstance(ancestors, Mapping):
            raise ValueError("manifest.ancestors must be an object mapping revision -> sha256")
        if len(ancestors) > effective_limits.maximum_ancestors:
            raise ValueError(
                f"manifest.ancestors count {len(ancestors)} exceeds cap {effective_limits.maximum_ancestors}"
            )
        for rev_str, digest in ancestors.items():
            if not isinstance(rev_str, str) or not rev_str.isdigit():
                raise ValueError(f"manifest.ancestors key must be base-10 string: {rev_str!r}")
            rev_num = int(rev_str)
            if not 1 <= rev_num < revision:
                raise ValueError(f"manifest.ancestors revision {rev_num} out of bounds for revision {revision}")
            _validate_hex64(digest, field_name=f"manifest.ancestors[{rev_str}]")
        if parent_revision is not None:
            expected_parent_digest = manifest.get("parentManifestSHA256")
            if ancestors.get(str(parent_revision)) != expected_parent_digest:
                raise ValueError("manifest.ancestors[parentRevision] must equal parentManifestSHA256")

    summary = manifest["summary"]
    if not isinstance(summary, Mapping) or not summary:
        raise ValueError("manifest.summary must be a non-empty object")

    shards = manifest["shards"]
    if not isinstance(shards, list) or not 1 <= len(shards) <= effective_limits.maximum_shard_count:
        raise ValueError("manifest.shards count out of allowed range")

    seen_ids: set[str] = set()
    seen_partitions: set[tuple[str, str]] = set()
    seen_paths: set[str] = set()
    total_bytes = 0
    shard_path_re = re.compile(rf"^{re.escape(game)}/v2/shards/([0-9a-f]{{64}})\.json$")

    for entry in shards:
        require_allowed_keys(
            entry,
            required=SHARD_ENTRY_REQUIRED_KEYS,
            allowed=SHARD_ENTRY_ALL_KEYS,
            context="manifest.shard",
        )
        sid = entry["id"]
        kind = entry["kind"]
        path = entry["path"]
        digest = entry["sha256"]
        size = entry["bytes"]
        if not isinstance(sid, str) or not SHARD_ID_RE.fullmatch(sid) or sid in seen_ids:
            raise ValueError(f"Invalid or duplicate shard id: {sid!r}")
        if kind not in VALID_SHARD_KINDS:
            raise ValueError(f"Invalid shard kind {kind!r} for {sid!r}")
        _validate_hex64(digest, field_name=f"manifest.shard[{sid}].sha256")
        if type(size) is not int or not 1 <= size <= effective_limits.maximum_shard_bytes:
            raise ValueError(f"Shard {sid!r} bytes {size!r} exceeds limit {effective_limits.maximum_shard_bytes}")
        if not isinstance(path, str):
            raise ValueError(f"Invalid shard path: {path!r}")
        match = shard_path_re.fullmatch(path)
        if not match or match.group(1) != digest or path in seen_paths:
            raise ValueError(f"Shard path {path!r} must match <game>/v2/shards/<sha256>.json without duplicates")
        partition_key = entry.get("partitionKey")
        if partition_key is not None:
            if not isinstance(partition_key, str) or not partition_key:
                raise ValueError(f"Invalid partitionKey for shard {sid!r}")
            pair = (kind, partition_key)
            if pair in seen_partitions:
                raise ValueError(f"Duplicate shard partitionKey {pair!r}")
            seen_partitions.add(pair)
        seen_ids.add(sid)
        seen_paths.add(path)
        total_bytes += size

    if [shard_sort_key(entry) for entry in shards] != sorted(shard_sort_key(entry) for entry in shards):
        raise ValueError("manifest.shards is not in canonical sorted order")
    if type(manifest["totalShardBytes"]) is not int or manifest["totalShardBytes"] != total_bytes:
        raise ValueError("manifest.totalShardBytes does not match sum of shard sizes")
    if total_bytes > effective_limits.maximum_total_catalog_bytes:
        raise ValueError(
            f"totalShardBytes {total_bytes} exceeds maximumTotalCatalogBytes {effective_limits.maximum_total_catalog_bytes}"
        )
    return dict(manifest)


def build_manifest_payload(
    *,
    game: str,
    revision: int,
    status: str,
    generation: str,
    policy_version: str,
    captured_at: str,
    summary: Mapping[str, Any],
    shard_entries: Sequence[Mapping[str, Any]],
    review_id: str | None = None,
    parent_revision: int | None = None,
    parent_manifest_sha256: str | None = None,
    checkpoint_base_sha256: str | None = None,
    legacy_v1_anchor_sha256: str | None = None,
    ancestors: Mapping[str, str] | None = None,
    limits: CatalogV2Limits | None = None,
) -> dict[str, Any]:
    ordered_shards = sorted((dict(row) for row in shard_entries), key=shard_sort_key)
    payload: dict[str, Any] = {
        "schemaVersion": 2,
        "game": game,
        "revision": revision,
        "status": status,
        "generation": generation,
        "policyVersion": policy_version,
        "capturedAt": captured_at,
        "totalShardBytes": sum(int(row["bytes"]) for row in ordered_shards),
        "summary": dict(summary),
        "shards": ordered_shards,
    }
    if review_id is not None:
        payload["reviewID"] = review_id
    if parent_revision is not None:
        payload["parentRevision"] = parent_revision
    if parent_manifest_sha256 is not None:
        payload["parentManifestSHA256"] = parent_manifest_sha256
    if checkpoint_base_sha256 is not None:
        payload["checkpointBaseSHA256"] = checkpoint_base_sha256
    if legacy_v1_anchor_sha256 is not None:
        payload["legacyV1AnchorSHA256"] = legacy_v1_anchor_sha256
    if ancestors is not None:
        payload["ancestors"] = {str(k): v for k, v in sorted(ancestors.items(), key=lambda item: int(item[0]))}
    return validate_manifest_payload(payload, limits=limits)


def validate_pointer_payload(
    pointer: Mapping[str, Any],
    *,
    limits: CatalogV2Limits | None = None,
) -> dict[str, Any]:
    """Validate a constant-size v2 signed pointer payload."""
    require_allowed_keys(
        pointer,
        required=POINTER_REQUIRED_KEYS,
        allowed=POINTER_ALL_KEYS,
        context="pointer",
    )
    if pointer["schemaVersion"] != 2:
        raise ValueError(f"Unsupported pointer schemaVersion: {pointer['schemaVersion']!r}")

    game = pointer["game"]
    effective_limits = limits or limits_for_game(game if isinstance(game, str) else "")
    raw_payload = canonical_bytes(dict(pointer))
    if len(raw_payload) > effective_limits.maximum_pointer_bytes:
        raise ValueError("Pointer payload exceeds maximumPointerBytes")
    if estimated_signed_envelope_bytes(len(raw_payload)) > effective_limits.maximum_pointer_bytes:
        raise ValueError("Pointer signed envelope would exceed maximumPointerBytes")

    _validate_header(
        game=game,
        revision=pointer["revision"],
        status=pointer["status"],
        generation=pointer["generation"],
        policy_version=pointer["policyVersion"],
        review_id=pointer.get("reviewID"),
        parent_revision=pointer.get("parentRevision"),
        parent_manifest_sha256=pointer.get("parentManifestSHA256"),
        context="pointer",
    )
    parse_iso_utc(pointer["publishedAt"], field_name="pointer.publishedAt")
    manifest_digest = _validate_hex64(pointer["manifestSHA256"], field_name="pointer.manifestSHA256")
    manifest_bytes = pointer["manifestBytes"]
    if type(manifest_bytes) is not int or not 1 <= manifest_bytes <= effective_limits.maximum_manifest_bytes:
        raise ValueError(f"pointer.manifestBytes {manifest_bytes!r} out of range")
    expected_path = f"{game}/v2/manifests/{manifest_digest}.json"
    if pointer["manifestPath"] != expected_path:
        raise ValueError(f"pointer.manifestPath {pointer['manifestPath']!r} != {expected_path!r}")
    return dict(pointer)


def build_pointer_payload(
    *,
    manifest: Mapping[str, Any],
    manifest_envelope_bytes: bytes,
    published_at: str,
    limits: CatalogV2Limits | None = None,
) -> dict[str, Any]:
    validated_manifest = validate_manifest_payload(manifest, limits=limits)
    game = validated_manifest["game"]
    effective_limits = limits or limits_for_game(game)
    if len(manifest_envelope_bytes) > effective_limits.maximum_manifest_bytes:
        raise ValueError("Manifest envelope exceeds maximumManifestBytes")
    manifest_digest = sha256_hex(manifest_envelope_bytes)
    payload: dict[str, Any] = {
        "schemaVersion": 2,
        "game": game,
        "revision": validated_manifest["revision"],
        "status": validated_manifest["status"],
        "generation": validated_manifest["generation"],
        "policyVersion": validated_manifest["policyVersion"],
        "publishedAt": published_at,
        "manifestPath": f"{game}/v2/manifests/{manifest_digest}.json",
        "manifestSHA256": manifest_digest,
        "manifestBytes": len(manifest_envelope_bytes),
    }
    for optional_key in ("reviewID", "parentRevision", "parentManifestSHA256"):
        if optional_key in validated_manifest:
            payload[optional_key] = validated_manifest[optional_key]
    return validate_pointer_payload(payload, limits=effective_limits)


def validate_pointer_manifest_pair(
    pointer: Mapping[str, Any],
    manifest: Mapping[str, Any],
    manifest_envelope_bytes: bytes,
    *,
    limits: CatalogV2Limits | None = None,
) -> None:
    p = validate_pointer_payload(pointer, limits=limits)
    m = validate_manifest_payload(manifest, limits=limits)
    if len(manifest_envelope_bytes) != p["manifestBytes"]:
        raise ValueError("Manifest byte count mismatch against pointer.manifestBytes")
    if sha256_hex(manifest_envelope_bytes) != p["manifestSHA256"]:
        raise ValueError("Manifest SHA-256 mismatch against pointer.manifestSHA256")
    for field in ("schemaVersion", "game", "revision", "status", "generation", "policyVersion",
                  "reviewID", "parentRevision", "parentManifestSHA256"):
        if p.get(field) != m.get(field):
            raise ValueError(f"Pointer/manifest field mismatch for {field}")


def validate_global_partition_uniqueness(
    partitions: Mapping[str, Sequence[str]],
    *,
    expected_ids: set[str] | None = None,
) -> set[str]:
    """Generic uniqueness guard across shard partitions (independent of game rules)."""
    seen: dict[str, str] = {}
    for partition_id, item_ids in partitions.items():
        for item_id in item_ids:
            if item_id in seen:
                raise ValueError(
                    f"Duplicate item {item_id!r} across partitions {seen[item_id]!r} and {partition_id!r}"
                )
            seen[item_id] = partition_id
    actual = set(seen)
    if expected_ids is not None and actual != expected_ids:
        missing = sorted(expected_ids - actual)
        extra = sorted(actual - expected_ids)
        raise ValueError(f"Partitioned items mismatch expected set (missing={missing[:5]}, extra={extra[:5]})")
    return actual


def _safe_child(root: Path, relative: str) -> Path:
    root_resolved = root.resolve()
    rel = Path(relative)
    if rel.is_absolute():
        raise ValueError(f"Absolute path forbidden: {relative!r}")
    candidate = root / rel
    for part in (candidate, *candidate.parents):
        if part == root:
            break
        if part.is_symlink():
            raise ValueError(f"Symlink component forbidden: {part}")
    resolved = candidate.resolve()
    if not resolved.is_relative_to(root_resolved):
        raise ValueError(f"Path escapes root directory: {relative!r}")
    return candidate


def _write_immutable_bytes(target: Path, raw: bytes) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.is_symlink():
        raise ValueError(f"Refusing to write symlink target: {target}")
    if target.exists():
        existing = target.read_bytes()
        if existing != raw:
            raise ValueError(f"Conflicting immutable bytes at {target}")
        return
    target.write_bytes(raw)


def write_sharded_tree(
    output_dir: Path,
    *,
    manifest: Mapping[str, Any],
    shard_bytes_by_path: Mapping[str, bytes],
    pointer: Mapping[str, Any] | None = None,
    write_bundled_manifest: bool = True,
    write_immutable_manifest: bool = True,
    limits: CatalogV2Limits | None = None,
) -> Path:
    """Write a verified v2 manifest and immutable shard files into `output_dir`."""
    if not write_immutable_manifest and (not write_bundled_manifest or pointer is not None):
        raise ValueError("A tree without an immutable manifest requires a bundled manifest and no pointer")
    validated = validate_manifest_payload(manifest, limits=limits)
    output_dir = Path(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)

    declared_paths = {entry["path"] for entry in validated["shards"]}
    if declared_paths != set(shard_bytes_by_path.keys()):
        raise ValueError("shard_bytes_by_path keys do not match manifest shard paths")

    for entry in validated["shards"]:
        path = entry["path"]
        raw = shard_bytes_by_path[path]
        if len(raw) != entry["bytes"] or sha256_hex(raw) != entry["sha256"]:
            raise ValueError(f"Shard payload hash/size mismatch before writing {path!r}")
        _write_immutable_bytes(_safe_child(output_dir, path), raw)

    manifest_raw = canonical_bytes(validated)
    manifest_digest = sha256_hex(manifest_raw)
    game = validated["game"]
    immutable_manifest = _safe_child(output_dir, f"{game}/v2/manifests/{manifest_digest}.json")
    if write_immutable_manifest:
        _write_immutable_bytes(immutable_manifest, manifest_raw)

    if write_bundled_manifest:
        top_manifest = _safe_child(output_dir, DEFAULT_BUNDLED_MANIFEST_NAME)
        if top_manifest.is_symlink():
            raise ValueError(f"Symlink forbidden: {top_manifest}")
        top_manifest.write_bytes(manifest_raw)

    if pointer is not None:
        validated_pointer = validate_pointer_payload(pointer, limits=limits)
        pointer_path = _safe_child(output_dir, f"{game}/v2/current.json")
        if pointer_path.is_symlink():
            raise ValueError(f"Symlink forbidden: {pointer_path}")
        pointer_path.write_bytes(canonical_bytes(validated_pointer))

    return immutable_manifest if write_immutable_manifest else output_dir / DEFAULT_BUNDLED_MANIFEST_NAME


def _read_bounded_file(path: Path, limit: int, *, label: str) -> bytes:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Missing or symlink {label}: {path}")
    stat_size = path.stat().st_size
    if stat_size > limit:
        raise ValueError(f"{label} exceeds byte limit: {stat_size} > {limit}")
    with path.open("rb") as stream:
        raw = stream.read(limit + 1)
    if len(raw) > limit:
        raise ValueError(f"{label} exceeds byte limit: {len(raw)} > {limit}")
    return raw


def verify_sharded_tree(
    root: Path,
    *,
    manifest_path: Path | None = None,
    limits: CatalogV2Limits | None = None,
    allow_unverified_envelope_structure: bool = False,
) -> tuple[dict[str, Any], dict[str, bytes]]:
    """Read and hash-verify a sharded catalog directory against its manifest."""
    root = Path(root)
    if manifest_path is None:
        manifest_path = root if root.is_file() else root / DEFAULT_BUNDLED_MANIFEST_NAME
        if manifest_path.is_file() and root.is_file():
            root = manifest_path.parent
    else:
        manifest_path = Path(manifest_path)

    if manifest_path.is_symlink() or not manifest_path.is_file():
        raise ValueError(f"Missing v2 manifest file: {manifest_path}")

    initial_limit = (
        limits.maximum_manifest_bytes
        if limits is not None
        else max(cfg.maximum_manifest_bytes for cfg in DEFAULT_LIMITS_BY_GAME.values())
    )
    manifest_raw = _read_bounded_file(manifest_path, initial_limit, label="v2 manifest")
    if manifest_path.parent.name == "manifests" and manifest_path.suffix == ".json":
        expected_manifest_digest = sha256_hex(manifest_raw)
        if manifest_path.stem != expected_manifest_digest:
            raise ValueError(
                f"Immutable manifest digest mismatch: {manifest_path.stem} != {expected_manifest_digest}"
            )
    manifest_obj = json.loads(manifest_raw)
    if not isinstance(manifest_obj, Mapping):
        raise ValueError("v2 manifest must be a JSON object")
    if set(manifest_obj.keys()) == ENVELOPE_KEYS:
        if not allow_unverified_envelope_structure:
            raise ValueError(
                "Signed v2 manifest envelopes require cryptographic signature verification "
                "(PR 3.2); unauthenticated structural loading is disabled by default"
            )
        payload_bytes = validate_signed_envelope_bytes(manifest_raw, max_bytes=initial_limit)
        if len(payload_bytes) > initial_limit:
            raise ValueError(f"Decoded manifest payload exceeds byte limit {initial_limit}")
        manifest_obj = json.loads(payload_bytes)
        if not isinstance(manifest_obj, Mapping):
            raise ValueError("Decoded v2 manifest payload must be a JSON object")

    game_limits = limits or limits_for_game(str(manifest_obj.get("game") or ""))
    if len(manifest_raw) > game_limits.maximum_manifest_bytes:
        raise ValueError(
            f"v2 manifest exceeds game byte limit: {len(manifest_raw)} > {game_limits.maximum_manifest_bytes}"
        )
    validated = validate_manifest_payload(manifest_obj, limits=game_limits)
    effective_limits = limits or limits_for_game(validated["game"])

    shard_bytes_by_id: dict[str, bytes] = {}
    for entry in validated["shards"]:
        shard_file = _safe_child(root, entry["path"])
        if not shard_file.is_file():
            raise ValueError(f"Missing shard file: {entry['path']}")
        if entry["bytes"] > effective_limits.maximum_shard_bytes:
            raise ValueError(f"Manifest shard byte count exceeds limit: {entry['bytes']}")
        raw = _read_bounded_file(
            shard_file,
            entry["bytes"],
            label=f"shard {entry['path']}",
        )
        if len(raw) != entry["bytes"] or sha256_hex(raw) != entry["sha256"]:
            raise ValueError(f"Corrupt shard hash/length at {entry['path']}")
        shard_bytes_by_id[entry["id"]] = raw

    return validated, shard_bytes_by_id
