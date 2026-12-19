#!/usr/bin/env python3
"""Report certified Pokémon printings that have no live price.

Finish certification says which finishes a card has. It says nothing about
price. This report reads a v2 candidate tree and classifies every printing in
a certified set (finish-coverage.json) by the price path the app would use:

- ``reviewedProduct``: a reviewed market binding (market mappings, Prize Pack,
  deck-exclusive or battle-deck rows). The app prices it from the TCGCSV mirror.
- ``tcgdexCurrent``: no binding, but TCGdex embeds a TCGplayer price for that
  finish, updated within ``--stale-after-days``.
- ``tcgdexStale``: TCGdex has the finish lane, but its update is older.
- ``noPrice``: no binding and no TCGdex lane, so the app can only show an old
  stored quote or nothing. Special finishes (stamps, Cosmos, League) have no
  TCGdex lane, so they need a binding.

It only reports: it exits 0 whatever it finds. TCGdex responses are read from
``--tcgdex-cache`` and fetched only when missing, unless ``--offline``.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import re
import sys
from urllib.error import HTTPError
from urllib.parse import quote
from urllib.request import Request, urlopen

TCGDEX_CARD_URL = "https://api.tcgdex.net/v2/en/cards/{}"
USER_AGENT = "ScanStash-PriceCoverageAudit/1.0"
# The app's TCGdex lanes (CardPricing.tcgplayerListing), with TCGdex's alternate keys.
TCGDEX_LANES = {"normal": ("normal",), "holo": ("holofoil", "holo"), "reverse": ("reverse-holofoil", "reverse")}
PRINTING_FINISH = {"Normal": "normal", "Holofoil": "holo", "Reverse Holofoil": "reverse"}
STATUSES = ("reviewedProduct", "tcgdexCurrent", "tcgdexStale", "noPrice")


def read_tree(tree: Path) -> tuple[dict, dict, dict]:
    """Finish-evidence files, market mappings and set-shard paths of a candidate tree."""
    manifest = json.loads((tree / "manifest.json").read_text())
    shards = {shard["id"]: shard for shard in manifest["shards"]}
    evidence = json.loads((tree / shards["finish-evidence"]["path"]).read_text())
    files = {name: json.loads(text) for name, text in evidence["files"].items()}
    set_paths = {shard["partitionKey"]: tree / shard["path"] for shard in manifest["shards"]
                 if shard["kind"] == "set"}
    return files, evidence["marketMappings"], set_paths


def reviewed_products(files: dict, mappings: list[dict]) -> set[tuple[str, str]]:
    """(cardID, finish) pairs the app prices from a reviewed binding."""
    bound = {(row["cardID"], row["variantID"]) for row in mappings}
    bound |= {(row["cardID"], row["variantID"])
              for row in files.get("pokemon-prize-pack-printings.json", {}).get("entries", [])}
    for name in ("pokemon-deck-exclusive-normals.json", "pokemon-battle-deck-finishes.json"):
        for row in files.get(name, {}).get("entries", []):
            if row.get("printing") in PRINTING_FINISH:
                bound.add((row["cardID"], PRINTING_FINISH[row["printing"]]))
    return bound


def card_names(set_path: Path | None) -> dict[str, tuple[str, str]]:
    if set_path is None or not set_path.exists():
        return {}
    names = {}
    for text in json.loads(set_path.read_text()).get("checklistFiles", {}).values():
        for row in json.loads(text):
            names[row["providerID"]] = (row["name"], row["collectorNumber"])
    return names


def tcgdex_pricing(card_id: str, cache: Path, offline: bool) -> dict | None:
    """TCGdex's TCGplayer pricing block for a card; None when it has none."""
    path = cache / (re.sub(r"[^A-Za-z0-9._-]", "_", card_id) + ".json")
    if path.exists():
        detail = json.loads(path.read_text())
    elif offline:
        raise FileNotFoundError(f"No cached TCGdex response for {card_id}; rerun without --offline")
    else:
        request = Request(TCGDEX_CARD_URL.format(quote(card_id, safe="")), headers={"User-Agent": USER_AGENT})
        try:
            with urlopen(request, timeout=30) as response:
                detail = json.load(response)
        except HTTPError as error:
            if error.code != 404:
                raise
            detail = {}
        path.write_text(json.dumps(detail))
    if detail and detail.get("id") != card_id:
        raise ValueError(f"TCGdex answered {detail.get('id')!r} for {card_id}")
    return (detail.get("pricing") or {}).get("tcgplayer")


def classify(card_id: str, finish: str, bound: set, pricing: dict | None, now: datetime,
             stale_after: timedelta) -> tuple[str, str]:
    if (card_id, finish) in bound:
        return "reviewedProduct", "reviewed market binding"
    lanes = TCGDEX_LANES.get(finish)
    if lanes is None:
        return "noPrice", "special finish without a reviewed binding"
    if not pricing:
        return "noPrice", "TCGdex has no TCGplayer pricing for this card"
    point = next((pricing[lane] for lane in lanes if isinstance(pricing.get(lane), dict)), None)
    if point is None or point.get("marketPrice") is None:
        return "noPrice", f"TCGdex has no {finish} market price"
    updated = pricing.get("updated")
    try:
        updated_at = datetime.fromisoformat(updated.replace("Z", "+00:00"))
    except (AttributeError, ValueError):
        return "tcgdexStale", "TCGdex price has no update time"
    if now - updated_at > stale_after:
        return "tcgdexStale", f"TCGdex price last updated {updated[:10]}"
    return "tcgdexCurrent", "TCGdex price"


def audit(tree: Path, cache: Path, *, offline: bool = False, now: datetime | None = None,
          stale_after_days: float = 7, workers: int = 8, sets: list[str] | None = None) -> dict:
    files, mappings, set_paths = read_tree(tree)
    coverage = files["finish-coverage.json"]["sets"]
    bound = reviewed_products(files, mappings)
    selected = sorted(sets or coverage)
    unknown = sorted(set(selected) - set(coverage))
    if unknown:
        raise ValueError(f"Not certified sets: {', '.join(unknown)}")
    cards = [(set_id, card_id, finishes) for set_id in selected
             for card_id, finishes in sorted(coverage[set_id]["cards"].items())]
    # Only cards with an unbound standard finish need TCGdex.
    wanted = sorted({card_id for _, card_id, finishes in cards
                     if any((card_id, f) not in bound and f in TCGDEX_LANES for f in finishes)})
    cache.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(max_workers=workers) as pool:
        pricing = dict(zip(wanted, pool.map(lambda card_id: tcgdex_pricing(card_id, cache, offline), wanted)))
    now = now or datetime.now(timezone.utc)
    stale_after = timedelta(days=stale_after_days)
    rows, by_set = [], defaultdict(Counter)
    names = {set_id: card_names(set_paths.get(set_id)) for set_id in selected}
    for set_id, card_id, finishes in cards:
        for finish in sorted(finishes):
            status, reason = classify(card_id, finish, bound, pricing.get(card_id), now, stale_after)
            by_set[set_id][status] += 1
            if status in ("tcgdexStale", "noPrice"):
                name, number = names[set_id].get(card_id, ("", ""))
                rows.append(dict(setID=set_id, cardID=card_id, name=name, number=number,
                                 finish=finish, status=status, reason=reason))
    totals = Counter()
    for counts in by_set.values():
        totals.update(counts)
    return {
        "schemaVersion": 1,
        "generatedAt": now.isoformat(timespec="seconds"),
        "staleAfterDays": stale_after_days,
        "certifiedSets": len(selected),
        "totals": {status: totals[status] for status in STATUSES},
        "sets": {set_id: {status: by_set[set_id][status] for status in STATUSES} for set_id in selected},
        "unpriced": rows,
    }


def summary(report: dict) -> str:
    totals = report["totals"]
    lines = [f"{report['certifiedSets']} certified sets, {sum(totals.values())} printings: "
             + ", ".join(f"{totals[s]} {s}" for s in STATUSES)]
    reasons = Counter((row["status"], row["reason"].split(" last updated")[0]) for row in report["unpriced"])
    lines += [f"  {count:5} {status}: {reason}" for (status, reason), count in reasons.most_common()]
    affected = [(set_id, c["tcgdexStale"] + c["noPrice"]) for set_id, c in report["sets"].items()]
    affected = sorted((pair for pair in affected if pair[1]), key=lambda pair: (-pair[1], pair[0]))
    if affected:
        lines.append("Sets with unpriced printings: " + ", ".join(f"{s} ({n})" for s, n in affected))
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--tree", type=Path, required=True, help="Unsigned v2 candidate tree (holds manifest.json)")
    parser.add_argument("--tcgdex-cache", type=Path, required=True, help="Directory for TCGdex card responses")
    parser.add_argument("--output", type=Path, help="Write the JSON report here")
    parser.add_argument("--offline", action="store_true", help="Use cached TCGdex responses only")
    parser.add_argument("--stale-after-days", type=float, default=7)
    parser.add_argument("--set", dest="sets", action="append", help="Limit to a certified set (repeatable)")
    args = parser.parse_args(argv)
    report = audit(args.tree, args.tcgdex_cache, offline=args.offline,
                   stale_after_days=args.stale_after_days, sets=args.sets)
    if args.output:
        args.output.write_text(json.dumps(report, indent=1, ensure_ascii=False) + "\n")
    print(summary(report))
    return 0


if __name__ == "__main__":
    sys.exit(main())
