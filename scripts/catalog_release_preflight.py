#!/usr/bin/env python3
"""Check a catalog candidate against the size limits its readers enforce.

Budgets are read from the Swift constants that verify or download each game's
catalog, so this check cannot drift from the app. A candidate fails when it is
over budget, or within --margin of it (default 5%), before anything is signed.
One Piece revision 7 was the reason: its payload passed the hosting limit but
not the 32 MiB verification cap, and that was only discovered while signing.

Offline only: reads repository sources and the candidate file.
"""
from __future__ import annotations

import argparse
import base64
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
MIB = 1024 * 1024

# (source file, constant name) per game and budget kind.
BUDGET_SOURCES = {
    "one-piece": {
        "payload": ("OnePieceCatalogCore/Sources/OnePieceCatalogCore/CatalogSignature.swift", "maximumPayloadBytes"),
        "envelope": ("OnePieceCatalogCore/Sources/OnePieceCatalogCore/CatalogSignature.swift", "maximumEnvelopeBytes"),
    },
    "pokemon": {
        "payload": ("PokemonCatalogCore/Sources/PokemonCatalogCore/CatalogSnapshot.swift", "maximumPublishedBytes"),
    },
    "lorcana": {
        # The v1 envelope limits left with the v1 release types (D4); v2 limits
        # come from the shared channel.
        "manifest": ("TradingCardScanner/Games/Lorcana/LorcanaCatalogRegistry.swift", "maximumManifestBytes"),
    },
    "yugioh": {
        "payload": ("TradingCardScanner/Games/YuGiOh/YuGiOhReleaseWire.swift", "maximumCatalogBytes"),
        "envelope": ("TradingCardScanner/Games/YuGiOh/YuGiOhReleaseWire.swift", "maximumEnvelopeBytes"),
    },
    "yugioh-v2": {
        "pointer": ("TradingCardScanner/Services/CatalogChannelWire.swift", "maximumPointerBytes"),
        "manifest": ("TradingCardScanner/Services/CatalogChannelWire.swift", "maximumManifestBytes"),
        "shard": ("TradingCardScanner/Services/CatalogChannelWire.swift", "maximumShardBytes"),
        "total": ("TradingCardScanner/Services/CatalogChannelWire.swift", "maximumTotalCatalogBytes"),
    },
}

_FACTOR = r"\d+(?:_\d{3})*"

# Magic's and Pokémon's v2 limits live in a `switch` inside `CatalogV2Limits.forGame`, not in
# named constants, so they come from the Python mirror. A test pins the mirror
# to the Swift switch.
SHARDED_LIMIT_GAMES = {"magic-v2": "magic", "one-piece-v2": "one-piece", "pokemon-v2": "pokemon"}
SHARDED_KINDS = {"pointer": "maximum_pointer_bytes", "manifest": "maximum_manifest_bytes",
                 "shard": "maximum_shard_bytes", "total": "maximum_total_catalog_bytes"}


class PreflightError(ValueError):
    pass


def budget(game: str, kind: str, root: Path = ROOT) -> int:
    """Bytes allowed for `kind` in `game`, parsed from its Swift constant."""
    if game in SHARDED_LIMIT_GAMES:
        from catalog_sharding import limits_for_game
        if kind not in SHARDED_KINDS:
            raise PreflightError(f"no {kind} budget is defined for {game}")
        return getattr(limits_for_game(SHARDED_LIMIT_GAMES[game]), SHARDED_KINDS[kind])
    try:
        relative, name = BUDGET_SOURCES[game][kind]
    except KeyError:
        raise PreflightError(f"no {kind} budget is defined for {game}") from None
    text = (root / relative).read_text()
    match = re.search(rf"static let {name} *= *({_FACTOR}(?: *\* *{_FACTOR})*)\s*$", text, re.MULTILINE)
    if not match:
        raise PreflightError(f"{relative}: could not read {name}")
    value = 1
    for factor in match.group(1).split("*"):
        value *= int(factor.strip().replace("_", ""))
    return value


def envelope_payload_bytes(envelope: Path) -> int:
    """Decoded payload size of a signed envelope ({keyID, payload, signature})."""
    document = json.loads(envelope.read_bytes())
    encoded = document.get("payload")
    if not isinstance(encoded, str):
        raise PreflightError(f"{envelope}: no base64url payload")
    return len(base64.urlsafe_b64decode(encoded + "=" * (-len(encoded) % 4)))


def check(game: str, kind: str, size: int, margin: float, root: Path = ROOT) -> dict:
    limit = budget(game, kind, root)
    used = size / limit
    if size > limit:
        status = "over"
    elif used > 1 - margin:
        status = "near"
    else:
        status = "ok"
    return {"game": game, "kind": kind, "bytes": size, "limit": limit, "headroomBytes": limit - size,
            "used": round(used, 4), "status": status}


def tree_sizes(tree: Path) -> dict:
    """Manifest bytes, largest shard and decoded total of an unsigned v2 tree."""
    manifest_path = tree / "manifest.json"
    if not manifest_path.is_file():
        candidates = sorted(tree.glob("*/v2/manifests/*.json"))
        if len(candidates) != 1:
            raise PreflightError(f"{tree}: expected manifest.json or one */v2/manifests/*.json, found {len(candidates)}")
        manifest_path = candidates[0]
    raw = manifest_path.read_bytes()
    shards = json.loads(raw)["shards"]
    if not shards or not all(isinstance(entry.get("bytes"), int) for entry in shards):
        raise PreflightError(f"{tree}: manifest lists no sized shards")
    sizes = [entry["bytes"] for entry in shards]
    return {"manifest": len(raw), "shard": max(sizes), "total": sum(sizes)}


def describe(result: dict) -> str:
    return (f"{result['game']} {result['kind']}: {result['bytes'] / MIB:.2f} MiB of "
            f"{result['limit'] / MIB:.0f} MiB ({result['used']:.1%}), "
            f"headroom {result['headroomBytes'] / MIB:.2f} MiB — {result['status']}")


# The One Piece signer refuses a payload dated more than five minutes ahead of its clock
# (CatalogSignature.swift). Revision 8 was first built with a later timestamp and only
# failed when the protected signing run started.
FUTURE_TOLERANCE = timedelta(minutes=5)


def future_dated(payload: Path, now: datetime | None = None) -> str | None:
    """Describe a One Piece payload that the signer would refuse as a future release."""
    stamp = json.loads(payload.read_bytes()).get("generatedAt")
    if not isinstance(stamp, str):
        return None
    generated = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
    now = now or datetime.now(timezone.utc)
    if generated > now + FUTURE_TOLERANCE:
        return (f"generatedAt {stamp} is in the future; the signer refuses a release dated more than "
                f"5 minutes ahead. Sign after that time, or rebuild with an earlier --generated-at")
    return None


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--game", required=True, choices=sorted({*BUDGET_SOURCES, *SHARDED_LIMIT_GAMES}))
    parser.add_argument("--payload", type=Path, help="Unsigned canonical payload or published snapshot")
    parser.add_argument("--envelope", type=Path, help="Signed envelope; checks its size and decoded payload")
    parser.add_argument("--manifest", type=Path, help="Physical manifest (Lorcana)")
    parser.add_argument("--tree", type=Path, help="Unsigned v2 tree (manifest.json and shards): "
                        "checks the manifest, the largest shard and the decoded total")
    parser.add_argument("--margin", type=float, default=0.05, help="Fail when less than this share is left")
    parser.add_argument("--root", type=Path, default=ROOT, help=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    if not (args.payload or args.envelope or args.manifest or args.tree):
        parser.error("pass --payload, --envelope, --manifest or --tree")
    if not 0 <= args.margin < 1:
        parser.error("--margin must be in [0, 1)")
    results = []
    try:
        if args.payload:
            results.append(check(args.game, "payload", args.payload.stat().st_size, args.margin, args.root))
            if args.game == "one-piece" and (problem := future_dated(args.payload)):
                print(f"::error::{problem}", file=sys.stderr)
                return 1
        if args.envelope:
            results.append(check(args.game, "envelope", args.envelope.stat().st_size, args.margin, args.root))
            if "payload" in BUDGET_SOURCES[args.game]:
                results.append(check(args.game, "payload", envelope_payload_bytes(args.envelope), args.margin, args.root))
        if args.manifest:
            results.append(check(args.game, "manifest", args.manifest.stat().st_size, args.margin, args.root))
        if args.tree:
            results.extend(check(args.game, kind, size, args.margin, args.root)
                           for kind, size in tree_sizes(args.tree).items())
    except (PreflightError, OSError, ValueError) as error:
        print(f"catalog preflight: {error}", file=sys.stderr)
        return 2
    for result in results:
        print(describe(result))
    failed = [r for r in results if r["status"] != "ok"]
    for result in failed:
        print(f"::error::{describe(result)}. Raise the limit in the reader first, or shrink the catalog.",
              file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
