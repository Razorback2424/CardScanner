#!/usr/bin/env python3
"""Verify, package and publish a signed v2 catalog for any channel game.

One entry point for every game on the shared signed sharded channel
(completion plan D1). Game differences are data in `GAMES`: the namespace,
the production pin, the trusted fresh-install anchor the app bundles, and
whether the held-printing compatibility check applies.

    publish_catalog.py <game> keys OUTPUT
    publish_catalog.py <game> pack SITE METADATA OUTPUT
    publish_catalog.py <game> unpack ARCHIVE OUTPUT
    publish_catalog.py <game> verify --site SITE [--expected-revision N] [--genesis]
    publish_catalog.py <game> publish --site SITE --metadata METADATA --public-base URL [--dry-run] ...

The commands run the same on a workstation and in Actions. Without
`--publisher`, `verify` and `publish` build the Swift verifier into a
temporary directory. R2 and Cloudflare credentials come from the
environment, as `r2_catalog_publish.py` reads them; `publish` without
`--dry-run` writes to the shared production bucket.
"""

from __future__ import annotations

import argparse
import base64
from contextlib import contextmanager
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from typing import Callable, Iterator
from zipfile import ZIP_DEFLATED, ZipFile

from r2_catalog_publish import (sha256, sharded_catalog_layout, validate_catalog_metadata,
                                yugioh_original_anchor_arguments)

ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
METADATA = "catalog-publish-metadata.json"
MAX_ARCHIVE_BYTES = 80 * 1024 * 1024
MAX_METADATA_BYTES = 1024 * 1024


def file_sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def yugioh_keys(config: Path) -> dict[str, str]:
    pin_lines = [line.split("=", 1)[1].strip() for line in config.read_text().splitlines()
                 if re.match(r"^\s*YUGIOH_CATALOG_PINNED_KEYS\s*=", line)]
    if len(pin_lines) != 1:
        raise ValueError("Expected a single Yu-Gi-Oh! pin setting")
    keys: dict[str, str] = {}
    for entry in pin_lines[0].split(","):
        key_id, encoded = entry.strip().split(":", 1)
        if not re.fullmatch(r"yugioh-production-[a-z0-9][a-z0-9-]{0,40}", key_id) or key_id in keys:
            raise ValueError("Invalid or repeated Yu-Gi-Oh! production key ID")
        if len(base64.b64decode(encoded, validate=True)) != 32:
            raise ValueError("Expected a 32-byte public key")
        keys[key_id] = encoded
    return keys


def magic_keys(config: Path) -> dict[str, str]:
    keys: dict[str, str] = {}
    for line in config.read_text().splitlines():
        match = re.fullmatch(r"\s*MAGIC_CATALOG_PINNED_KEYS\s*=\s*(.+?)\s*", line)
        if not match:
            continue
        for entry in match[1].split(";"):
            key_id, public = (part.strip() for part in entry.split(":", 1))
            key = base64.urlsafe_b64decode(public + "=" * (-len(public) % 4))
            if not key_id or key_id in keys or len(key) != 32:
                raise ValueError("Invalid or duplicate Magic public key pin")
            keys[key_id] = base64.b64encode(key).decode("ascii")
    if not keys:
        raise ValueError("No Magic public key pins found")
    return keys


def yugioh_anchors(genesis: bool) -> tuple[list[str], list[str]]:
    """Yu-Gi-Oh! anchors to its bundled v1 seed and, after a seed refresh, the signed manifest it bundles."""
    if genesis:
        raise ValueError("Yu-Gi-Oh! has no genesis release: it anchors to its bundled seed")
    seed = ROOT / "TradingCardScanner/YuGiOhCatalogSeed"
    verifier, publisher = ["--bundle", str(seed / "catalog.json")], ["--sharded-bundle", str(seed / "catalog.json")]
    hosted = seed / "hosted-manifest.json"
    if hosted.is_file():
        anchor = file_sha256(hosted)
        verifier += ["--bundled-anchor", anchor]
        publisher += ["--sharded-bundled-anchor", anchor]
    return verifier, publisher


def magic_anchors(genesis: bool) -> tuple[list[str], list[str]]:
    """Magic bundles a signed revision; only revision 1 stands without an anchor."""
    if genesis:
        return ["--genesis", "true"], ["--sharded-genesis"]
    anchor = file_sha256(ROOT / "TradingCardScanner/MagicCatalogV2Seed/manifest.json")
    return ["--bundled-anchor", anchor], ["--sharded-bundled-anchor", anchor]


def lorcana_keys(source: Path) -> dict[str, str]:
    """Lorcana pins live in `LorcanaCatalogV2Keys.productionPins`, empty until owner item O4."""
    text = source.read_text()
    match = re.search(r"static let productionPins: \[String: String\] = \[(.*?)\]", text, re.S)
    if match is None:
        raise ValueError("Lorcana pin slot not found")
    keys: dict[str, str] = {}
    for key_id, public in re.findall(r'"([^"]+)"\s*:\s*"([^"]+)"', match[1]):
        key = base64.urlsafe_b64decode(public + "=" * (-len(public) % 4))
        if not re.fullmatch(r"lorcana-production-[a-z0-9][a-z0-9-]{1,40}", key_id) or key_id in keys or len(key) != 32:
            raise ValueError("Invalid or duplicate Lorcana public key pin")
        keys[key_id] = base64.b64encode(key).decode("ascii")
    if not keys:
        raise ValueError("No Lorcana production key is pinned yet (owner item O4)")
    return keys


def lorcana_anchors(genesis: bool) -> tuple[list[str], list[str]]:
    """Lorcana anchors to the seed the app bundles: generated, or a refreshed signed revision."""
    if genesis:
        raise ValueError("Lorcana has no genesis release: revision 1 anchors to its bundled seed")
    from lorcana_catalog_v2 import bundled_anchor_sha256

    anchor = bundled_anchor_sha256(ROOT / "TradingCardScanner/LorcanaCatalogSeed")
    return ["--bundled-anchor", anchor], ["--sharded-bundled-anchor", anchor]


def _dedicated_v2_keys(config: Path, *, setting: str, v1_config: str, v1_setting: str, prefix: str,
                       label: str, owner_item: str) -> dict[str, str]:
    """The pinned v2 production keys, which must not reuse the game's v1 key."""
    settings = [line.partition("=")[2].strip() for line in config.read_text().splitlines()
                if line.partition("=")[0].strip() == setting]
    if len(settings) != 1 or not settings[0]:
        raise ValueError(f"No {label} v2 production key is pinned yet (owner item {owner_item})")
    v1_lines = (config.parent / v1_config).read_text().splitlines()
    v1_keys = [line.partition("=")[2].strip() for line in v1_lines if line.partition("=")[0].strip() == v1_setting]

    def decode(value: str) -> bytes:
        return base64.b64decode(value + "=" * (-len(value) % 4), altchars=b"-_", validate=True)

    forbidden = {decode(value.split(":", 1)[1]) for line in v1_keys for value in line.split(",")}
    keys = {}
    for value in settings[0].split(","):
        key_id, public = (part.strip() for part in value.split(":", 1))
        decoded = decode(public)
        if not re.fullmatch(rf"{prefix}[a-z0-9][a-z0-9-]{{0,34}}", key_id):
            raise ValueError(f"Invalid {label} v2 production key ID")
        if key_id in keys or len(decoded) != 32 or decoded in forbidden:
            raise ValueError(f"Invalid, duplicate or reused {label} v2 production pin")
        keys[key_id] = base64.b64encode(decoded).decode("ascii")
    return keys


def one_piece_keys(config: Path) -> dict[str, str]:
    return _dedicated_v2_keys(config, setting="ONE_PIECE_CATALOG_V2_PINNED_KEYS",
                              v1_config="OnePieceCatalogProduction.xcconfig",
                              v1_setting="ONE_PIECE_CATALOG_PINNED_KEYS", prefix="one-piece-production-v2-",
                              label="One Piece", owner_item="O4")


def pokemon_keys(config: Path) -> dict[str, str]:
    return _dedicated_v2_keys(config, setting="POKEMON_CATALOG_V2_PINNED_KEYS",
                              v1_config="PokemonCatalogProduction.xcconfig",
                              v1_setting="POKEMON_CATALOG_PINNED_KEYS", prefix="pokemon-production-v2-",
                              label="Pokémon", owner_item="O4")


def pokemon_anchors(genesis: bool) -> tuple[list[str], list[str]]:
    if genesis:
        raise ValueError("Pokémon revision 1 anchors to its bundled seed")
    from pokemon_catalog_v2 import HOSTED_MANIFEST, build_pokemon_v2, read_inputs
    from catalog_sharding import canonical_bytes, sha256_hex

    signed = ROOT / HOSTED_MANIFEST
    if signed.is_file():
        anchor = file_sha256(signed)
    else:
        seed, _ = build_pokemon_v2(read_inputs(ROOT))
        anchor = sha256_hex(canonical_bytes(seed))
    return ["--bundled-anchor", anchor], ["--sharded-bundled-anchor", anchor]


def one_piece_anchors(genesis: bool) -> tuple[list[str], list[str]]:
    if genesis:
        raise ValueError("One Piece revision 1 anchors to its bundled seed")
    from one_piece_catalog_v2 import build_one_piece_v2
    from catalog_sharding import canonical_bytes, sha256_hex

    seed_dir = ROOT / "TradingCardScanner/OnePieceCatalogSeed"
    signed = seed_dir / "hosted-manifest.json"
    if signed.is_file():
        anchor = file_sha256(signed)
    else:
        seed, _ = build_one_piece_v2((seed_dir / "one-piece-catalog-release.json").read_bytes())
        anchor = sha256_hex(canonical_bytes(seed))
    return ["--bundled-anchor", anchor], ["--sharded-bundled-anchor", anchor]


@dataclass(frozen=True)
class Game:
    namespace: str
    pin_file: Path
    keys: Callable[[Path], dict[str, str]]
    anchors: Callable[[bool], tuple[list[str], list[str]]]
    compatibility_check: bool
    # Verifier anchor sets every candidate must also satisfy, independently of the refreshable seed.
    pinned_anchors: Callable[[], list[list[str]]] = lambda: []

    @property
    def pointer(self) -> str:
        return f"{self.namespace}/current.json"


GAMES = {
    "yugioh": Game("yugioh/v2", ROOT / "Config/YuGiOhCatalogProduction.xcconfig", yugioh_keys, yugioh_anchors, True,
                   # Builds still bundling revision 1's catalog must chain to every candidate.
                   lambda: [yugioh_original_anchor_arguments()]),
    "magic": Game("magic/v2", ROOT / "Config/MagicCatalogProduction.xcconfig", magic_keys, magic_anchors, False),
    # The app and the builder refuse a revision that drops or re-identifies a printing.
    "lorcana": Game("lorcana/v2", ROOT / "TradingCardScanner/Games/Lorcana/LorcanaCatalogV2.swift", lorcana_keys,
                    lorcana_anchors, False),
    "one-piece": Game("one-piece/v2", ROOT / "Config/OnePieceCatalogV2Production.xcconfig",
                      one_piece_keys, one_piece_anchors, False),
    "pokemon": Game("pokemon/v2", ROOT / "Config/PokemonCatalogV2Production.xcconfig",
                    pokemon_keys, pokemon_anchors, False),
}


def write_keys(game: Game, output: Path) -> None:
    output.write_text(json.dumps(game.keys(game.pin_file), sort_keys=True) + "\n")


def metadata_document(game: Game, raw: bytes) -> dict:
    metadata = validate_catalog_metadata(raw, expected_namespace=game.namespace)
    if metadata["previousRevision"] is None and metadata["revision"] != 1:
        raise ValueError("A release without a predecessor must be revision 1")
    return metadata


def pack(game: Game, site: Path, metadata_path: Path, output: Path) -> None:
    """Archive exactly the signed pointer and the immutable files its manifest names."""
    raw = metadata_path.read_bytes()
    metadata = metadata_document(game, raw)
    _, referenced = sharded_catalog_layout(site, game.namespace, metadata["revision"])
    if set(referenced) != set(metadata["immutableFiles"]) or sha256(site / game.pointer) != metadata["pointerSHA256"]:
        raise ValueError("Signed tree does not match metadata")
    for path, (digest, size) in referenced.items():
        local = site / path
        if local.stat().st_size != size or sha256(local) != digest:
            raise ValueError(f"Signed tree does not match manifest at {path}")
    mutable = [game.pointer]
    if metadata["scopeSHA256"] is not None:
        scope = f"{game.namespace}/market-price-scope.json"
        if sha256(site / scope) != metadata["scopeSHA256"]:
            raise ValueError("Price scope does not match metadata")
        mutable.append(scope)
    with ZipFile(output, "x", compression=ZIP_DEFLATED) as archive:
        archive.writestr(METADATA, raw)
        for path in [*metadata["immutableFiles"], *mutable]:
            archive.write(site / path, f"site/{path}")


def unpack(game: Game, archive_path: Path, output: Path) -> None:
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
        metadata = metadata_document(game, raw)
        names = {f"site/{path}" for path in [*metadata["immutableFiles"], game.pointer]}
        scope = f"site/{game.namespace}/market-price-scope.json" if metadata["scopeSHA256"] is not None else None
        if scope is not None:
            names.add(scope)
        if set(sizes) != names | {METADATA}:
            raise ValueError("Publication archive contains unexpected or missing files")
        if scope is not None and hashlib.sha256(archive.read(scope)).hexdigest() != metadata["scopeSHA256"]:
            raise ValueError("Archived price scope does not match metadata")
        output.mkdir()
        (output / METADATA).write_bytes(raw)
        for name in sorted(names):
            target = output / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(archive.read(name))
    if sha256(output / "site" / game.pointer) != metadata["pointerSHA256"]:
        raise ValueError("Archived pointer does not match metadata")


@contextmanager
def tools(game: Game, publisher: Path | None) -> Iterator[tuple[Path, Path]]:
    """The pinned public keys, and the Swift verifier (built unless supplied)."""
    with tempfile.TemporaryDirectory(prefix="publish-catalog-") as scratch:
        keys = Path(scratch) / "keys.json"
        write_keys(game, keys)
        if publisher is None:
            publisher = Path(scratch) / "catalog-publisher"
            subprocess.run(["bash", str(SCRIPTS / "build_yugioh_publisher.sh"), str(publisher)], check=True)
        yield keys, publisher


def verify(game_name: str, site: Path, *, expected_revision: int | None, genesis: bool,
           publisher: Path | None) -> None:
    game = GAMES[game_name]
    verifier_anchors, _ = game.anchors(genesis)
    with tools(game, publisher) as (keys, binary):
        for anchors in (verifier_anchors, *game.pinned_anchors()):
            command = [str(binary), "verify-v2", "--keys", str(keys), "--expected-game", game_name,
                       "--require-production-key", "true", "--site-root", str(site), *anchors]
            if expected_revision is not None:
                command += ["--expected-revision", str(expected_revision)]
            subprocess.run(command, check=True)
    if game.compatibility_check:
        # No held printing may stop resolving (completion plan B3).
        subprocess.run([sys.executable, str(SCRIPTS / "catalog_compatibility.py"), game_name, "--target", str(site)],
                       check=True)


def publish(game_name: str, site: Path, metadata: Path, public_base: str, *, dry_run: bool, genesis: bool,
            publisher: Path | None, extra: list[str]) -> int:
    game = GAMES[game_name]
    _, publisher_anchors = game.anchors(genesis)
    with tools(game, publisher) as (keys, binary):
        command = [sys.executable, str(SCRIPTS / "r2_catalog_publish.py"), "--primary-catalog", game.namespace,
                   "--site", str(site), "--catalog-metadata", str(metadata), "--public-base", public_base,
                   "--sharded-verifier", str(binary), "--sharded-keys", str(keys), "--verify-all",
                   *publisher_anchors, *extra]
        if dry_run:
            command.append("--dry-run")
        return subprocess.run(command).returncode


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("game", choices=sorted(GAMES))
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("keys").add_argument("output", type=Path)
    packer = commands.add_parser("pack")
    for name in ("site", "metadata", "output"):
        packer.add_argument(name, type=Path)
    unpacker = commands.add_parser("unpack")
    for name in ("archive", "output"):
        unpacker.add_argument(name, type=Path)
    for name in ("verify", "publish"):
        command = commands.add_parser(name)
        command.add_argument("--site", type=Path, required=True)
        command.add_argument("--genesis", action="store_true", help="Revision 1 of a game that bundles no anchor")
        command.add_argument("--publisher", type=Path, help="Prebuilt Swift catalog publisher")
    commands.choices["verify"].add_argument("--expected-revision", type=int)
    publisher = commands.choices["publish"]
    publisher.add_argument("--metadata", type=Path, required=True)
    publisher.add_argument("--public-base", required=True)
    publisher.add_argument("--dry-run", action="store_true", help="Compare with the bucket without uploading")
    publisher.add_argument("--cache-report", type=Path)
    publisher.add_argument("--require-cache-verification", action="store_true")
    args = parser.parse_args(argv)
    game = GAMES[args.game]
    try:
        if args.command == "keys":
            write_keys(game, args.output)
        elif args.command == "pack":
            pack(game, args.site, args.metadata, args.output)
        elif args.command == "unpack":
            unpack(game, args.archive, args.output)
        elif args.command == "verify":
            verify(args.game, args.site, expected_revision=args.expected_revision, genesis=args.genesis,
                   publisher=args.publisher)
        else:
            extra = ["--cache-report", str(args.cache_report)] if args.cache_report else []
            if args.require_cache_verification:
                extra.append("--require-cache-verification")
            return publish(args.game, args.site, args.metadata, args.public_base, dry_run=args.dry_run,
                           genesis=args.genesis, publisher=args.publisher, extra=extra)
    except (ValueError, OSError) as error:
        print(f"publish_catalog: {error}", file=sys.stderr)
        return 2
    except subprocess.CalledProcessError as error:
        return error.returncode or 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
