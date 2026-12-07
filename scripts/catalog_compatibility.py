#!/usr/bin/env python3
"""Fail a catalog publication or a rollback revert that would orphan a held printing.

A saved collection row is keyed by its printing ID. The check passes only when
every printing ID in the reviewed collection baseline, plus any supplied ID
list, is present in the target catalog. Additions are fine; any missing ID
fails, and the IDs are printed so the change can be reviewed.

The target is any form the Yu-Gi-Oh! catalog takes:
- a v1 `catalog.json`, such as the bundled seed of the build being reverted to;
- a v2 tree with `manifest.json`, such as builder output;
- a published site root, read through its `yugioh/v2/current.json` pointer;
- a content-addressed `yugioh/v2/manifests/<sha256>.json` inside a site.

Shard digests are verified; signatures are left to the Swift verifier, which
publication runs separately. The ID list is redacted: one printing UUID per
line, `#` comments allowed, and nothing else.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys
from typing import Any, Iterable
import zlib

from catalog_sharding import validate_signed_envelope_bytes, verify_sharded_tree
import yugioh_catalog_v2 as ygo_v2

ROOT = Path(__file__).resolve().parents[1]
BASELINE_DIRECTORY = ROOT / "TestFixtures/CollectionPrintingBaseline"
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
MAXIMUM_ID_LIST_BYTES = 16 * 1024 * 1024
GAMES = ("yugioh",)


class CompatibilityError(ValueError):
    pass


def baseline_ids(game: str, directory: Path = BASELINE_DIRECTORY) -> set[str]:
    """The reviewed holdable-printing baseline that `CollectionPrintingBaselineTests` records."""
    # NSData's zlib compression is raw DEFLATE, without a zlib header.
    text = zlib.decompress((directory / f"{game}.txt.zlib").read_bytes(), -zlib.MAX_WBITS).decode("utf-8")
    ids = parse_ids(text.splitlines(), source=f"{game} baseline")
    if not ids:
        raise CompatibilityError(f"The {game} baseline is empty")
    return ids


def parse_ids(lines: Iterable[str], *, source: str) -> set[str]:
    ids: set[str] = set()
    for number, raw in enumerate(lines, start=1):
        line = raw.strip().lower()
        if not line or line.startswith("#"):
            continue
        if not UUID_RE.fullmatch(line):
            raise CompatibilityError(f"{source} line {number} is not a printing UUID")
        ids.add(line)
    return ids


def read_id_list(path: Path) -> set[str]:
    raw = path.read_bytes()
    if len(raw) > MAXIMUM_ID_LIST_BYTES:
        raise CompatibilityError(f"{path} exceeds {MAXIMUM_ID_LIST_BYTES} bytes")
    return parse_ids(raw.decode("utf-8").splitlines(), source=str(path))


def yugioh_document(target: Path) -> dict[str, Any]:
    """The target Yu-Gi-Oh! catalog as a v1 document, from any of its forms."""
    target = Path(target)
    pointer = target / ygo_v2.GAME / "v2/current.json"
    if target.is_dir() and pointer.is_file():
        payload = json.loads(validate_signed_envelope_bytes(pointer.read_bytes(), game=ygo_v2.GAME))
        manifest_path = target / payload["manifestPath"]
        manifest, shards = verify_sharded_tree(target, manifest_path=manifest_path,
                                               allow_unverified_envelope_structure=True)
        return ygo_v2.validate_yugioh_v2_assembled(manifest, shards)
    if target.is_dir():
        manifest, shards = verify_sharded_tree(target)
        return ygo_v2.validate_yugioh_v2_assembled(manifest, shards)
    if target.parent.name == "manifests":
        manifest, shards = verify_sharded_tree(target.parents[3], manifest_path=target,
                                               allow_unverified_envelope_structure=True)
        return ygo_v2.validate_yugioh_v2_assembled(manifest, shards)
    document = json.loads(target.read_bytes())
    if document.get("schemaVersion") != 1:
        raise CompatibilityError(f"{target} is not a Yu-Gi-Oh! v1 catalog, v2 tree or published site")
    return document


def catalog_ids(game: str, target: Path) -> set[str]:
    if game != "yugioh":
        raise CompatibilityError(f"Unsupported game {game!r}")
    return set(ygo_v2.printing_identities(yugioh_document(target)))


def missing_ids(game: str, target: Path, *, use_baseline: bool = True,
                id_lists: Iterable[Path] = (), baseline_directory: Path = BASELINE_DIRECTORY) -> list[str]:
    required: set[str] = baseline_ids(game, baseline_directory) if use_baseline else set()
    for path in id_lists:
        required |= read_id_list(path)
    if not required:
        raise CompatibilityError("Nothing to check: give the baseline or an ID list")
    return sorted(required - catalog_ids(game, target))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("game", choices=GAMES)
    parser.add_argument("--target", type=Path, required=True,
                        help="Catalog that clients would hold after the change")
    parser.add_argument("--ids", type=Path, action="append", default=[],
                        help="Redacted printing-ID list that must keep resolving; repeatable")
    parser.add_argument("--no-baseline", action="store_true",
                        help="Check only the supplied ID lists")
    args = parser.parse_args(argv)
    try:
        missing = missing_ids(args.game, args.target, use_baseline=not args.no_baseline, id_lists=args.ids,
                              baseline_directory=BASELINE_DIRECTORY)
    except (CompatibilityError, ValueError, OSError) as error:
        print(f"Compatibility check could not run: {error}", file=sys.stderr)
        return 2
    if missing:
        print(f"Refusing: {len(missing)} held printing(s) would stop resolving in {args.target}:", file=sys.stderr)
        for printing_id in missing[:50]:
            print(f"  {printing_id}", file=sys.stderr)
        if len(missing) > 50:
            print(f"  … and {len(missing) - 50} more", file=sys.stderr)
        return 1
    print(f"Compatible: every required {args.game} printing resolves in {args.target}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
