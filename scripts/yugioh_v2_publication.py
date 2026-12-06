#!/usr/bin/env python3
"""Package and unpack owner-signed Yu-Gi-Oh! v2 publication inputs."""

import argparse
import base64
import json
from pathlib import Path
import re
from zipfile import ZIP_DEFLATED, ZipFile

from r2_catalog_publish import validate_catalog_metadata, sharded_catalog_layout, sha256


NAMESPACE = "yugioh/v2"
METADATA = "catalog-publish-metadata.json"
POINTER = f"{NAMESPACE}/current.json"
MAX_ARCHIVE_BYTES = 80 * 1024 * 1024
MAX_METADATA_BYTES = 1024 * 1024


def metadata_document(raw):
    metadata = validate_catalog_metadata(raw, expected_namespace=NAMESPACE)
    if metadata["previousRevision"] is None and metadata["revision"] != 1:
        raise ValueError("The parentless Yu-Gi-Oh! release must be revision 1")
    return metadata


def site_paths(metadata):
    return [*metadata["immutableFiles"], POINTER]


def pack(site, metadata_path, output):
    raw = metadata_path.read_bytes()
    metadata = metadata_document(raw)
    _, referenced = sharded_catalog_layout(site, NAMESPACE, metadata["revision"])
    if set(referenced) != set(metadata["immutableFiles"]) or sha256(site / POINTER) != metadata["pointerSHA256"]:
        raise ValueError("Signed tree does not match metadata")
    for path, (digest, size) in referenced.items():
        local = site / path
        if local.stat().st_size != size or sha256(local) != digest:
            raise ValueError(f"Signed tree does not match manifest at {path}")
    with ZipFile(output, "x", compression=ZIP_DEFLATED) as archive:
        archive.writestr(METADATA, raw)
        for path in site_paths(metadata):
            archive.write(site / path, f"site/{path}")


def unpack(archive_path, output):
    if archive_path.stat().st_size > MAX_ARCHIVE_BYTES:
        raise ValueError("Publication archive exceeds the size limit")
    with ZipFile(archive_path) as archive:
        entries = archive.infolist()
        sizes = {row.filename: row.file_size for row in entries}
        if len(sizes) != len(entries) or sum(sizes.values()) > MAX_ARCHIVE_BYTES:
            raise ValueError("Publication archive has duplicate entries or exceeds the unpacked size limit")
        if not 0 < sizes.get(METADATA, 0) <= MAX_METADATA_BYTES:
            raise ValueError("Publication archive metadata is missing or oversized")
        raw = archive.read(METADATA)
        metadata = metadata_document(raw)
        names = {f"site/{path}" for path in site_paths(metadata)}
        if set(sizes) != names | {METADATA}:
            raise ValueError("Publication archive contains unexpected or missing files")
        output.mkdir()
        (output / METADATA).write_bytes(raw)
        for name in sorted(names):
            target = output / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(archive.read(name))
    if sha256(output / "site" / POINTER) != metadata["pointerSHA256"]:
        raise ValueError("Archived pointer does not match metadata")


def write_keys(config, output):
    pin_lines = [line.split("=", 1)[1].strip() for line in config.read_text().splitlines()
                 if re.match(r"^\s*YUGIOH_CATALOG_PINNED_KEYS\s*=", line)]
    if len(pin_lines) != 1:
        raise ValueError("Expected a single Yu-Gi-Oh! pin setting")
    keys = {}
    for entry in pin_lines[0].split(","):
        key_id, encoded = entry.strip().split(":", 1)
        if not re.fullmatch(r"yugioh-production-[a-z0-9][a-z0-9-]{0,40}", key_id) or key_id in keys:
            raise ValueError("Invalid or repeated Yu-Gi-Oh! production key ID")
        if len(base64.b64decode(encoded, validate=True)) != 32:
            raise ValueError("Expected a 32-byte public key")
        keys[key_id] = encoded
    output.write_text(json.dumps(keys, sort_keys=True) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name, arguments, handler in (
        ("pack", ("site", "metadata_path", "output"), pack),
        ("unpack", ("archive_path", "output"), unpack),
        ("keys", ("config", "output"), write_keys),
    ):
        command = commands.add_parser(name)
        for argument in arguments:
            command.add_argument(argument, type=Path)
        command.set_defaults(handler=handler, arguments=arguments)
    args = parser.parse_args()
    args.handler(*(getattr(args, argument) for argument in args.arguments))


if __name__ == "__main__":
    main()
