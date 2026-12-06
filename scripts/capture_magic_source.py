#!/usr/bin/env python3
"""Capture an auditable Scryfall directory, migrations and Default Cards JSONL."""

import argparse
import hashlib
import json
import shutil
import sys
import tempfile
import time
from pathlib import Path
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from catalog_sharding import canonical_bytes, parse_iso_utc


API = "https://api.scryfall.com"
MAX_BULK_BYTES = 1024 ** 3
MAX_JSON_BYTES = 8 * 1024 ** 2
CHUNK_BYTES = 1024 ** 2
SOURCES = ("sets.json", "migrations.json", "default-cards.jsonl.gz")


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def checked_url(url, *, bulk=False, route=None):
    parts = urlsplit(url)
    host = parts.hostname or ""
    allowed = host == "scryfall.io" or host.endswith(".scryfall.io") if bulk else host == "api.scryfall.com"
    if (parts.scheme != "https" or not allowed or parts.username is not None
            or parts.password is not None or parts.port not in (None, 443) or parts.fragment
            or (route is not None and parts.path != route)):
        raise ValueError(f"Unexpected Scryfall URL for {route or 'bulk download'}")
    return url


def bulk_metadata(data):
    if data["object"] != "bulk_data" or data["type"] != "default_cards":
        raise ValueError("Expected Scryfall Default Cards metadata")
    size = data["compressed_size"]
    if type(size) is not int or not 0 < size <= MAX_BULK_BYTES:
        raise ValueError("Invalid Scryfall compressed size")
    parse_iso_utc(data["updated_at"], field_name="bulk updated_at")
    return checked_url(data["jsonl_download_uri"], bulk=True), size, data["updated_at"]


class CaptureClient:
    def __init__(self, user_agent):
        self.user_agent = user_agent
        self.opener = build_opener(NoRedirect())
        self.last_api_request = None

    def request(self, url, *, accept, bulk=False, route=None):
        checked_url(url, bulk=bulk, route=route)
        if not bulk:
            if self.last_api_request is not None:
                time.sleep(max(0, 0.12 - (time.monotonic() - self.last_api_request)))
            self.last_api_request = time.monotonic()
        request = Request(url, headers={"User-Agent": self.user_agent, "Accept": accept,
                                        "Accept-Encoding": "identity"})
        return self.opener.open(request, timeout=60)

    def api_json(self, url, route):
        with self.request(url, accept="application/json", route=route) as response:
            raw = response.read(MAX_JSON_BYTES + 1)
        if len(raw) > MAX_JSON_BYTES:
            raise ValueError(f"Scryfall {route} page exceeds byte limit")
        return json.loads(raw)

    def directory(self, route, object_type):
        url = API + route
        seen = set()
        rows = []
        for _ in range(1024):
            if url in seen:
                raise ValueError(f"Scryfall {route} pagination repeats a URL")
            seen.add(url)
            page = self.api_json(url, route)
            if (page["object"] != "list" or type(page["has_more"]) is not bool
                    or not isinstance(page["data"], list)
                    or any(row["object"] != object_type for row in page["data"])):
                raise ValueError(f"Unexpected Scryfall {route} page")
            rows.extend(page["data"])
            if not page["has_more"]:
                return {"object": "list", "has_more": False, "data": rows}
            url = checked_url(page["next_page"], route=route)
        raise ValueError(f"Scryfall {route} exceeds page limit")

    def download(self, url, size, path):
        digest = hashlib.sha256()
        received = 0
        with self.request(url, accept="application/gzip, application/octet-stream", bulk=True) as response:
            with path.open("xb") as output:
                while chunk := response.read(min(CHUNK_BYTES, size - received + 1)):
                    received += len(chunk)
                    if received > size:
                        raise ValueError("Scryfall bulk download exceeds advertised size")
                    digest.update(chunk)
                    output.write(chunk)
        if received != size:
            raise ValueError(f"Incomplete Scryfall bulk download: received {received} of {size} bytes")
        with path.open("rb") as source:
            if source.read(2) != b"\x1f\x8b":
                raise ValueError("Expected a gzip Scryfall bulk file")
        return digest.hexdigest()


def capture(client, output):
    if output.exists() or output.is_symlink():
        raise ValueError("Capture output must be a new directory")
    repository = Path(__file__).resolve().parents[1]
    if output.resolve().is_relative_to(repository):
        raise ValueError("Store Scryfall source captures outside the repository")
    metadata_route = "/bulk-data/default-cards"
    url, size, updated_at = bulk_metadata(client.api_json(API + metadata_route, metadata_route))
    staging = Path(tempfile.mkdtemp(prefix=".magic-capture-", dir=output.parent))
    try:
        hashes = {}
        for name, route, row_type in zip(SOURCES[:2], ("/sets", "/migrations"), ("set", "migration")):
            raw = canonical_bytes(client.directory(route, row_type))
            (staging / name).write_bytes(raw)
            hashes[name] = hashlib.sha256(raw).hexdigest()
        hashes[SOURCES[2]] = client.download(url, size, staging / SOURCES[2])
        latest = bulk_metadata(client.api_json(API + metadata_route, metadata_route))
        if latest != (url, size, updated_at):
            raise ValueError("Scryfall bulk changed during capture. Retry against the new revision.")
        (staging / "receipt.json").write_bytes(canonical_bytes({
            "updated_at": updated_at, "sha256": hashes,
        }))
        staging.rename(output)
    finally:
        if staging.exists():
            shutil.rmtree(staging)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="New directory outside the repository")
    parser.add_argument("--user-agent", default="TradingCardScannerCatalogPublisher/2.0 (Magic bulk capture)")
    args = parser.parse_args(argv)
    try:
        capture(CaptureClient(args.user_agent), args.output)
    except (OSError, KeyError, TypeError, ValueError) as error:
        print(f"Magic source capture: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
