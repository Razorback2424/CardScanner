#!/usr/bin/env python3
"""Refresh bundled illustrator credits from a TCGdex source archive and a
Scryfall capture made by capture_magic_source.py. Use a commit-pinned archive
from github.com/tcgdex/cards-database and write to TradingCardScanner/CatalogIllustrators.
"""

import argparse
from collections import defaultdict
import gzip
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import struct
import tarfile
import zlib

from build_magic_catalog import bulk_rows, illustrator_credits, scope_exclusion


SET_ID = re.compile(r"""^\s*id:\s*['"]([a-zA-Z0-9.-]+)['"]""", re.MULTILINE)
ILLUSTRATOR = re.compile(
    r"""^\s*illustrator:\s*("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|`(?:[^`\\]|\\.)*`)""",
    re.MULTILINE,
)


def pokemon_credits(archive):
    sets = {}
    cards = defaultdict(dict)
    # Read only the fixed data tree and never extract or execute provider files.
    with tarfile.open(archive, "r:gz") as source:
        for member in source:
            parts = PurePosixPath(member.name).parts
            if not member.isfile() or len(parts) not in (4, 5) or parts[1] != "data":
                continue
            path = PurePosixPath(*parts[2:])
            if path.suffix != ".ts":
                continue
            with source.extractfile(member) as stream:
                contents = stream.read().decode("utf-8")
            if len(parts) == 4:
                if match := SET_ID.search(contents):
                    sets[path.with_suffix("")] = match[1].lower()
            elif match := ILLUSTRATOR.search(contents):
                # TS artist literals use quotes or template literals. Preserve
                # the provider's spelling, including accents and punctuation.
                artist = re.sub(r"""\\(['"`\\])""", r"\1", match[1][1:-1]).strip()
                if artist:
                    cards[path.parent][path.stem.lower()] = [artist]
    return {
        set_id: {f"{set_id}-{number}": names for number, names in cards[folder].items()}
        for folder, set_id in sets.items() if cards.get(folder)
    }


def magic_credits(source):
    sets = defaultdict(dict)
    for row in bulk_rows(source):
        if scope_exclusion(row):
            continue
        if artists := illustrator_credits(row):
            sets[row["set"]][row["id"]] = artists
    return sets


def write_index(output, game, sets):
    names = sorted({name for cards in sets.values() for credits in cards.values() for name in credits})
    index = {name: offset for offset, name in enumerate(names)}
    payload = {
        "names": names,
        "sets": {
            code: {card_id: [index[name] for name in credits] for card_id, credits in cards.items()}
            for code, cards in sets.items()
        },
    }
    data = json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()
    compressor = zlib.compressobj(level=9, wbits=-zlib.MAX_WBITS)
    output.joinpath(f"{game}.deflate").write_bytes(
        struct.pack(">I", len(data)) + compressor.compress(data) + compressor.flush()
    )
    print(f"{game}: {sum(map(len, sets.values())):,} printings in {len(sets):,} sets, {len(names):,} credits")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tcgdex-archive", type=Path, required=True)
    parser.add_argument("--magic-source", type=Path, required=True, help="Directory from capture_magic_source.py")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    pokemon = pokemon_credits(args.tcgdex_archive)
    magic = magic_credits(args.magic_source)
    if not pokemon or not magic:
        parser.error("Both providers must contribute illustrator credits")
    args.output.mkdir(parents=True, exist_ok=True)
    write_index(args.output, "pokemon", pokemon)
    write_index(args.output, "magic", magic)
    with tarfile.open(args.tcgdex_archive, "r:gz") as source:
        commit = source.pax_headers.get("comment")
        license_member, = (member for member in source.getmembers()
                           if member.isfile() and len(PurePosixPath(member.name).parts) == 2
                           and PurePosixPath(member.name).name == "LICENSE")
        with source.extractfile(license_member) as stream:
            args.output.joinpath("TCGdex-LICENSE.txt").write_bytes(stream.read())
    receipt = {
        "pokemon": {"source": "https://github.com/tcgdex/cards-database", "commit": commit,
                    "archiveSHA256": file_digest(args.tcgdex_archive)},
        "magic": {"source": "https://scryfall.com/docs/api/bulk-data", "capture": json.loads(
            args.magic_source.joinpath("receipt.json").read_bytes()
        )},
    }
    args.output.joinpath("receipt.json").write_text(json.dumps(receipt, sort_keys=True, indent=2) + "\n")


def file_digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


if __name__ == "__main__":
    main()
