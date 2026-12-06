#!/usr/bin/env python3
"""Prepare Magic v2 publication inputs.

Signatures are not checked here; the workflow runs Swift `verify-v2` on DIR before anything reads `DIR/manifest.json`.
"""

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
from http.client import IncompleteRead
import json
from pathlib import Path
import re
import secrets
import shutil
from ssl import SSLEOFError
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
import zlib

from build_magic_catalog import validate_magic_v2_assembled
from catalog_sharding import (
    REVIEW_ID_RE, canonical_bytes, decode_url, limits_for_game, sha256_hex,
    validate_manifest_payload, validate_pointer_manifest_pair, validate_pointer_payload,
    validate_signed_envelope_bytes, verify_sharded_tree,
)
from magic_catalog_seed import inflate_shard, read_limited, seed_manifest


LIMITS = limits_for_game("magic")
POINTER_PATH = "magic/v2/current.json"


class HTTPSRedirects(HTTPRedirectHandler):
    max_redirections = 3

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urlsplit(newurl).scheme != "https":
            raise ValueError("Magic release redirect must use HTTPS")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch_bytes(url, limit):
    request = Request(url, headers={
        "Cache-Control": "no-cache",
        "Accept-Encoding": "identity",
        "User-Agent": "ScanStashCatalogPublisher/1.0",
    })
    opener = build_opener(HTTPSRedirects())
    for attempt in range(3):
        try:
            with opener.open(request, timeout=30) as response:
                if response.status != 200:
                    return response.status, b""
                return response.status, response.read(limit + 1)
        except HTTPError as error:
            with error:
                if attempt == 2 or not (error.code == 429 or 500 <= error.code < 600):
                    return error.code, b""
        except (URLError, TimeoutError, ConnectionError, IncompleteRead, SSLEOFError):
            if attempt == 2:
                raise
        time.sleep(2 ** attempt)


def signed_payload(raw, maximum):
    return json.loads(validate_signed_envelope_bytes(
        raw, game="magic", require_production_key=True, max_bytes=maximum,
    ))


def approved_pointer(raw):
    pointer = validate_pointer_payload(signed_payload(raw, LIMITS.maximum_pointer_bytes), limits=LIMITS)
    if pointer["game"] != "magic" or pointer["status"] != "approved":
        raise ValueError("Expected an approved Magic pointer")
    return pointer


def write_file(root, name, raw):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(raw)
    return path


def require_new_output(output):
    if output.exists() or output.is_symlink():
        raise ValueError(f"Output already exists: {output}")


def fetch_release(origin, output, fetch=fetch_bytes):
    """Return the live revision, or None when only the pointer returns 404."""
    require_new_output(output)
    parsed = urlsplit(origin)
    if (parsed.scheme != "https" or not parsed.hostname or parsed.username is not None
            or parsed.path not in ("", "/") or parsed.query or parsed.fragment):
        raise ValueError("Expected an HTTPS origin without credentials, path, query or fragment")
    origin = origin.rstrip("/")

    def get(name, limit, *, allow_missing=False):
        status, raw = fetch(f"{origin}/{name}", limit)
        if status == 404 and allow_missing:
            return None
        if status != 200:
            raise ValueError(f"HTTP {status} reading {name}")
        if len(raw) > limit:
            raise ValueError(f"Response exceeds byte limit: {name}")
        return raw

    pointer_bytes = get(f"{POINTER_PATH}?r2v={secrets.token_hex(12)}", LIMITS.maximum_pointer_bytes,
                        allow_missing=True)
    if pointer_bytes is None:
        return None
    pointer = approved_pointer(pointer_bytes)
    manifest_path = pointer["manifestPath"]
    manifest_bytes = get(manifest_path, LIMITS.maximum_manifest_bytes)
    manifest = signed_payload(manifest_bytes, LIMITS.maximum_manifest_bytes)
    validate_pointer_manifest_pair(pointer, manifest, manifest_bytes, limits=LIMITS)

    def fetch_shard(entry):
        name = entry["path"]
        raw = get(name, entry["bytes"])
        if len(raw) != entry["bytes"] or sha256_hex(raw) != entry["sha256"]:
            raise ValueError(f"Corrupt shard hash/length at {name}")
        write_file(output, name, raw)

    output.mkdir()
    try:
        with ThreadPoolExecutor(max_workers=8) as pool:
            for _ in pool.map(fetch_shard, manifest["shards"]):
                pass
        write_file(output, manifest_path, manifest_bytes)
        write_file(output, POINTER_PATH, pointer_bytes)
        write_file(output, "manifest.json", canonical_bytes(manifest))
    except BaseException:
        shutil.rmtree(output)
        raise
    return pointer["revision"]


def site_from_seed(seed, pointer_path, output):
    require_new_output(output)
    manifest_bytes, manifest = seed_manifest(seed, allow_unsigned=False)
    pointer_bytes = read_limited(pointer_path, LIMITS.maximum_pointer_bytes)
    pointer = approved_pointer(pointer_bytes)
    validate_pointer_manifest_pair(pointer, manifest, manifest_bytes, limits=LIMITS)
    if (manifest["revision"] != 1 or manifest.get("parentRevision") is not None
            or manifest.get("parentManifestSHA256") is not None or manifest.get("ancestors")):
        raise ValueError("Expected a parentless Magic genesis seed")
    output.mkdir()
    try:
        immutable = write_file(output, pointer["manifestPath"], manifest_bytes)
        for entry in manifest["shards"]:
            size = entry["bytes"]
            packed = read_limited(seed / (entry["path"] + ".deflate"), size + size // 100 + 64)
            write_file(output, entry["path"], inflate_shard(packed, size))
        verified, shards = verify_sharded_tree(
            output, manifest_path=immutable, limits=LIMITS, allow_unverified_envelope_structure=True,
        )
        validate_magic_v2_assembled(verified, shards)
        write_file(output, POINTER_PATH, pointer_bytes)
    except BaseException:
        shutil.rmtree(output)
        raise


def approve(tree, review_id, revision):
    path = tree / "manifest.json"
    manifest = json.loads(read_limited(path, LIMITS.maximum_manifest_bytes))
    if ("signature" in manifest or manifest.get("game") != "magic" or manifest.get("status") != "bundled"
            or "reviewID" in manifest or manifest.get("revision") != revision):
        raise ValueError(f"Expected unsigned bundled Magic revision {revision} without a review ID")
    if not REVIEW_ID_RE.fullmatch(review_id):
        raise ValueError("Invalid Magic review ID")
    manifest.update(status="approved", reviewID=review_id)
    path.write_bytes(canonical_bytes(validate_manifest_payload(manifest, limits=LIMITS)))


def write_keys(pin_file, output):
    pins = {}
    for line in pin_file.read_text().splitlines():
        match = re.fullmatch(r"\s*MAGIC_CATALOG_PINNED_KEYS\s*=\s*(.+?)\s*", line)
        if not match:
            continue
        for entry in match[1].split(";"):
            key_id, public = (part.strip() for part in entry.split(":", 1))
            key = decode_url(public)
            if not key_id or key_id in pins or len(key) != 32:
                raise ValueError("Invalid or duplicate Magic public key pin")
            pins[key_id] = base64.b64encode(key).decode("ascii")
    if not pins:
        raise ValueError("No Magic public key pins found")
    output.write_bytes(canonical_bytes(pins))


def main(argv=None, *, fetch=fetch_bytes):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    download = commands.add_parser("fetch")
    download.add_argument("--origin", required=True)
    download.add_argument("--output", type=Path, required=True)
    genesis = commands.add_parser("site-from-seed")
    genesis.add_argument("seed", type=Path)
    genesis.add_argument("pointer", type=Path)
    genesis.add_argument("output", type=Path)
    approval = commands.add_parser("approve")
    approval.add_argument("tree", type=Path)
    approval.add_argument("--review-id", required=True)
    approval.add_argument("--revision", type=int, required=True)
    keys = commands.add_parser("keys")
    keys.add_argument("--pin-file", type=Path, required=True)
    keys.add_argument("--output", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        if args.command == "fetch":
            revision = fetch_release(args.origin, args.output, fetch=fetch)
            if revision is None:
                print("absent")
                return 3
            print(revision)
        elif args.command == "site-from-seed":
            site_from_seed(args.seed, args.pointer, args.output)
        elif args.command == "approve":
            approve(args.tree, args.review_id, args.revision)
        else:
            write_keys(args.pin_file, args.output)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, IncompleteRead, zlib.error) as error:
        print("Magic v2 release: " + " ".join(str(error).splitlines()), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
