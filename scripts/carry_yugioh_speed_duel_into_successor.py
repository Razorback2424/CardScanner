#!/usr/bin/env python3
"""Carry the three reviewed Speed Duel releases into an unsigned catalog seed."""

import argparse
from collections import Counter
import json
from pathlib import Path

import build_yugioh_catalog as catalog


def carry(seed, replay):
    reviews = json.loads(catalog.SPEED_DUEL_REVIEWS.read_bytes())
    groups = [{"groupId": row["g"], "name": row["n"]} for row in seed["sets"]]
    codes = set(catalog.reviewed_speed_duel_codes(reviews, groups))
    if Counter(code.split("-", 1)[0] for code in codes) != {"SBC2": 220, "SGX4": 112, "STP7": 35}:
        raise ValueError("Reviewed Speed Duel codes differ from the approved scope")
    old_incomplete = set(seed["incompleteCodes"])
    candidate = catalog.apply_speed_duel_replay(seed, replay, reviews)
    cleared = old_incomplete - set(candidate["incompleteCodes"])
    if cleared != old_incomplete & codes:
        raise ValueError("Speed Duel projection changed unrelated codes")
    return candidate, sorted(codes), sorted(cleared)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("seed", "replay-seed", "out", "report"):
        parser.add_argument("--" + name, required=True, type=Path)
    parser.add_argument("--research-report", type=Path, help="Include the independent research replay report")
    args = parser.parse_args()
    inputs = {path.resolve() for path in (args.seed, args.replay_seed, args.research_report) if path}
    if args.out.resolve() == args.report.resolve() or inputs & {args.out.resolve(), args.report.resolve()}:
        raise ValueError("Candidate and report must have separate output paths")
    parent = json.loads(args.seed.read_bytes())
    replay = json.loads(args.replay_seed.read_bytes())
    report = json.loads(args.research_report.read_bytes()) if args.research_report else {}
    previous = set(report.get("newlyClearedSeedCodes", []))
    candidate, codes, cleared = carry(parent, replay)
    if previous & (set(codes) | set(candidate["incompleteCodes"])):
        raise ValueError("Research report does not match the independent candidate input")
    report["newlyClearedSeedCodes"] = sorted(previous | set(cleared))
    report["speedDuel"] = {"codes": codes, "newlyClearedBySet": dict(
        Counter(code.split("-", 1)[0] for code in cleared))}
    args.out.write_bytes(catalog.packed(candidate))
    args.report.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    print(f"Speed Duel carried {len(cleared)} reviewed codes into the unsigned seed")


if __name__ == "__main__":
    main()
