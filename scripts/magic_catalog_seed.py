#!/usr/bin/env python3
"""Pack a verified Magic tree for the app or verify the packed shard bytes."""

import argparse
import json
from pathlib import Path
import sys
import tempfile
import zlib

from build_magic_catalog import validate_magic_v2_assembled
from catalog_sharding import (
    canonical_bytes, limits_for_game, validate_manifest_payload, validate_signed_envelope_bytes, verify_sharded_tree,
)


LIMITS = limits_for_game("magic")


def read_limited(path, limit):
    if path.is_symlink():
        raise ValueError(f"Unexpected symlink: {path}")
    with path.open("rb") as file:
        raw = file.read(limit + 1)
    if len(raw) > limit:
        raise ValueError(f"File exceeds byte limit: {path}")
    return raw


def seed_manifest(directory, allow_unsigned):
    raw = read_limited(directory / "manifest.json", LIMITS.maximum_manifest_bytes)
    document = json.loads(raw)
    if "signature" in document:
        payload = json.loads(validate_signed_envelope_bytes(raw, max_bytes=LIMITS.maximum_manifest_bytes))
        if payload["status"] != "approved":
            raise ValueError("Signed Magic seed must be an approved published revision")
    elif allow_unsigned and document["status"] == "bundled":
        payload = document
    else:
        raise ValueError("Magic seed requires a signed manifest. Use --allow-unsigned-test-seed for local candidates.")
    if payload["game"] != "magic":
        raise ValueError("Expected a Magic v2 manifest")
    return raw, validate_manifest_payload(payload, limits=LIMITS)


def pack(tree, output, allow_unsigned):
    raw, _ = seed_manifest(tree, allow_unsigned)
    manifest, shards = verify_sharded_tree(tree, limits=LIMITS, allow_unverified_envelope_structure=True)
    validate_magic_v2_assembled(manifest, shards)
    output.mkdir()
    for entry in manifest["shards"]:
        path = output / (entry["path"] + ".deflate")
        path.parent.mkdir(parents=True, exist_ok=True)
        encoder = zlib.compressobj(level=9, wbits=-zlib.MAX_WBITS)
        path.write_bytes(encoder.compress(shards[entry["id"]]) + encoder.flush())
    (output / "receipt.json").write_bytes(canonical_bytes(json.loads(shards["meta"])["source"]))
    (output / "manifest.json").write_bytes(raw)


def inflate_shard(raw, expected_size):
    decoder = zlib.decompressobj(wbits=-zlib.MAX_WBITS)
    decoded = decoder.decompress(raw, expected_size + 1)
    if len(decoded) != expected_size or not decoder.eof or decoder.unused_data or decoder.unconsumed_tail:
        raise ValueError("Invalid Magic raw DEFLATE shard size or stream")
    return decoded


def verify(seed, work_dir, allow_unsigned):
    raw, manifest = seed_manifest(seed, allow_unsigned)
    with tempfile.TemporaryDirectory(prefix="magic-seed-", dir=work_dir) as temporary:
        output = Path(temporary)
        (output / "manifest.json").write_bytes(raw)
        for entry in manifest["shards"]:
            size = entry["bytes"]
            compressed = read_limited(seed / (entry["path"] + ".deflate"), size + size // 100 + 64)
            path = output / entry["path"]
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(inflate_shard(compressed, size))
        manifest, shards = verify_sharded_tree(output, limits=LIMITS, allow_unverified_envelope_structure=True)
        validate_magic_v2_assembled(manifest, shards)
        receipt = read_limited(seed / "receipt.json", 8 * 1024)
        if json.loads(receipt) != json.loads(shards["meta"])["source"]:
            raise ValueError("Magic seed receipt differs from signed metadata")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, epilog="The Swift seed loader checks signatures.")
    parser.add_argument("--allow-unsigned-test-seed", action="store_true")
    commands = parser.add_subparsers(dest="command", required=True)
    packing = commands.add_parser("pack")
    packing.add_argument("tree", type=Path)
    packing.add_argument("output", type=Path)
    verification = commands.add_parser("verify")
    verification.add_argument("seed", type=Path)
    verification.add_argument("--work-dir", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        if args.command == "pack":
            pack(args.tree, args.output, args.allow_unsigned_test_seed)
        else:
            verify(args.seed, args.work_dir, args.allow_unsigned_test_seed)
    except (OSError, KeyError, TypeError, ValueError, zlib.error) as error:
        print(f"Magic seed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
