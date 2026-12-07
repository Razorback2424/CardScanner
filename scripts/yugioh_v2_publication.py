#!/usr/bin/env python3
"""Package and unpack owner-signed Yu-Gi-Oh! v2 publication inputs.

Kept for `yugioh-v2-publication.yml` until `catalog-publication.yml` has
published Yu-Gi-Oh! once (completion plan D1). The logic lives in
`publish_catalog.py`; prefer `publish_catalog.py yugioh <command>`.
"""

import argparse
import json
from pathlib import Path

import publish_catalog

GAME = publish_catalog.GAMES["yugioh"]
NAMESPACE = GAME.namespace
POINTER = GAME.pointer
METADATA = publish_catalog.METADATA


def pack(site, metadata_path, output):
    publish_catalog.pack(GAME, site, metadata_path, output)


def unpack(archive_path, output):
    publish_catalog.unpack(GAME, archive_path, output)


def write_keys(config, output):
    output.write_text(json.dumps(publish_catalog.yugioh_keys(config), sort_keys=True) + "\n")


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
