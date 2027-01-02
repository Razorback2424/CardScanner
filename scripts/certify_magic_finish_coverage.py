#!/usr/bin/env python3
"""Compare Magic printings against TCGCSV category 1 products and price lanes.

Mirrors the Pokémon finish-certifier architecture (`report-all`, `certify-all`,
`replay`) plus `export-vendor-holds`, adapted to Magic's canonical finishes
(`nonfoil`, `foil`, `etched`), the 31 `MagicTreatment` IDs, and
`ArtCardTreatment`.

Every certification check enforces `require_protected_swift_tables` so no set
certificate can contradict:
- `TradingCardScanner/MagicTreatmentCatalog/manifest.json` (including the 4
  manual Kamigawa: Neon Dynasty Neon Ink color qualifiers)
- `docs/research/magic-catalog/derived-marketplace-products.json`
- `TradingCardScanner/Games/Magic/MagicVendorHolds.generated.swift`
"""
from __future__ import annotations

import argparse
import base64
from collections import Counter, defaultdict
import csv
from datetime import date, datetime, timezone
import gzip
import json
from pathlib import Path
import re
import sys
import tempfile
import zlib

from build_magic_catalog import (
    bulk_rows, capture_receipt, directory_rows, reviewed_card_exclusion, scope_exclusion,
)
import catalog_exceptions
from magic_approved_bindings import approved_bindings, matches_printing, matches_product
from magic_double_sided_tokens import vendor_numbers
from one_piece_tcgcsv_capture import TCGCSVSnapshot
from reconcile_magic_catalog import (
    derived_products,
    name_agrees,
    name_key,
    numbers_compatible,
)
from write_magic_vendor_holds import reviewed_pairs

ROOT = Path(__file__).resolve().parents[1]
TCGCSV_CATEGORY = 1
TCGCSV_BASE = f"https://tcgcsv.com/tcgplayer/{TCGCSV_CATEGORY}"
USER_AGENT = "TradingCardScannerMagicCertifier/1.0"
DELAY = 0.12

CANONICAL_FINISHES = ("nonfoil", "foil", "etched")
LANE_TO_FINISH = {"normal": "nonfoil", "foil": "foil", "etched": "etched"}
PRICE_FIELDS = ("lowPrice", "midPrice", "highPrice", "marketPrice", "directLowPrice")

# Mirrors MagicTreatment.requiredFinishes in TradingCardScanner/Models/MagicTreatment.swift
PROVENANCE_TREATMENTS = frozenset({"serialized", "thick", "plastic", "metal", "glossy"})
FOIL_OR_ETCHED_TREATMENTS = frozenset({"ripplefoil"})

# Canonical display labels matching MagicTreatment.swift for the 26 foil / foil-or-etched treatments.
FOIL_TREATMENT_LABELS = {
    "surgefoil": "Surge Foil",
    "galaxyfoil": "Galaxy Foil",
    "silverfoil": "Silver Foil",
    "ripplefoil": "Ripple Foil",
    "rainbowfoil": "Rainbow Foil",
    "halofoil": "Halo Foil",
    "doublerainbow": "Double Rainbow",
    "firstplacefoil": "First Place Foil",
    "textured": "Textured",
    "stepandcompleat": "Step and Compleat",
    "raisedfoil": "Raised Foil",
    "fracturefoil": "Fracture Foil",
    "manafoil": "Mana Foil",
    "gilded": "Gilded",
    "confettifoil": "Confetti Foil",
    "oilslick": "Oil Slick",
    "invisibleink": "Invisible Ink",
    "embossed": "Embossed",
    "neonink": "Neon Ink",
    "chocobotrackfoil": "Chocobo Track Foil",
    "dazzlefoil": "Dazzle Foil",
    "dragonscalefoil": "Dragon Scale Foil",
    "facetfoil": "Facet Foil",
    "cosmicfoil": "Cosmic Foil",
    "singularityfoil": "Singularity Foil",
    "gleaminggold": "Gleaming Gold",
}

# Mirrors ArtCardTreatment in TradingCardScanner/Models/MagicPhysicalObjects.swift
ART_CARD_TREATMENTS = ("normal", "goldSignature", "goldPlaneswalker")

# Mirrors MagicCatalogCore/Sources/MagicCatalogCore/Policy.swift
MODERN_FOOTER_START = "2014-07-18"
BROWSE_EXCLUDED_SET_TYPES = frozenset({"token", "memorabilia", "minigame", "art_series"})
COLLECTIBLE_EDITIONS = frozenset({"30a", "ced", "cei"})

DEFAULT_VOCABULARY = Path("TradingCardScanner/MagicTreatmentCatalog/vocabulary.json")
DEFAULT_TREATMENT_CATALOG = Path("TradingCardScanner/MagicTreatmentCatalog/manifest.json")
DEFAULT_DERIVED_PRODUCTS = Path("docs/research/magic-catalog/derived-marketplace-products.json")
DEFAULT_TREATMENT_OVERRIDES = Path("docs/research/magic-catalog/reviewed-treatment-overrides.json")
DEFAULT_LANE_OVERRIDES = Path("docs/research/magic-catalog/extra-market-lanes-20261219.json")
DEFAULT_RESEARCH_OVERRIDES = (
    Path("docs/research/magic-catalog/single-row-sch-pewk-20261219.json"),
    Path("docs/research/magic-catalog/remaining-actionable-20261219.json"),
)
DEFAULT_VENDOR_HOLDS = Path("TradingCardScanner/Games/Magic/MagicVendorHolds.generated.swift")
DEFAULT_REVIEWED_NUMBERS = Path("docs/research/magic-catalog/reviewed-vendor-numbers.json")
DEFAULT_REVIEW_POLICY = Path("docs/research/magic-catalog/reviewed-ledger-scope-and-groups.json")
DEFAULT_SEED = Path("TradingCardScanner/MagicCatalogV2Seed")
DEFAULT_LEDGER = Path("docs/research/magic-catalog/exceptions-2026-12-03.json.gz")
DEFAULT_CERTIFICATES = Path("docs/research/magic-catalog/finish-coverage.json")
DEFAULT_CAPTURES_DIR = Path("docs/research/magic-catalog/captures")

CSV_COLUMNS = [
    "cardID",
    "name",
    "collectorNumber",
    "setCode",
    "browseEnabled",
    "scanEnabled",
    "openSlot",
    "extraMarketLane",
    "blocker",
    "certifierReason",
    "candidates",
    "scryfallFacts",
    "hint",
]

REPORT_VERSION = 1
VENDOR_HOLD_LINE = re.compile(r'"([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})"\s*:\s*\[([^\]]*)\]')
PID_TOKEN = re.compile(r'"(\d+)"')
ALNUM_CODE = re.compile(r"[A-Z0-9]{3,4}")


def read_json(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


def reviewed_group_witness(printing, product, review):
    if product["groupId"] != review["group"]["id"]:
        return False
    if "players" in review:
        prefix = re.match(r"[a-z]+", printing["collector_number"])
        player = review["players"].get(prefix[0]) if prefix else None
        title = re.fullmatch(r"(.+) - (\d{4}) (.+?) \([A-Z0-9]+\)(?: \(SB\))?", product["name"])
        return bool(
            player
            and title
            and title[2] == review["year"]
            and name_key(title[3]) == name_key(player)
            and name_agrees(printing, {"name": title[1]})
        )
    if suffix := review.get("titleSuffix"):
        return (
            product["name"].endswith(suffix)
            and name_key(product["name"].removesuffix(suffix)) == name_key(printing["name"])
        )
    return name_agrees(printing, product)


def write_json(path: Path, value) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as stream:
        temp = Path(stream.name)
        try:
            stream.write(json.dumps(value, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
            stream.close()
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)


def write_csv(path: Path, rows: list[dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", newline="", dir=path.parent, delete=False) as stream:
        temp = Path(stream.name)
        try:
            writer = csv.DictWriter(stream, fieldnames=CSV_COLUMNS, extrasaction="ignore")
            writer.writeheader()
            for item in rows:
                writer.writerow(item)
            stream.close()
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)


def load_modelled_treatments(root: Path = ROOT) -> tuple[str, ...]:
    vocab = read_json(root / DEFAULT_VOCABULARY)
    if not isinstance(vocab, list) or not vocab or not all(isinstance(v, str) and v for v in vocab):
        raise ValueError(f"Invalid Magic treatment vocabulary: {root / DEFAULT_VOCABULARY}")
    return tuple(vocab)


def required_finishes_for_treatment(treatment_id: str, modelled: set[str] | frozenset[str]) -> frozenset[str]:
    normalized = treatment_id.strip().lower()
    if normalized not in modelled or normalized in PROVENANCE_TREATMENTS:
        return frozenset()
    if normalized in FOIL_OR_ETCHED_TREATMENTS:
        return frozenset({"foil", "etched"})
    return frozenset({"foil"})


def parse_vendor_holds_swift(path: Path) -> dict[str, set[int]]:
    if not path.exists():
        return {}
    text = path.read_text(encoding="utf-8")
    holds: dict[str, set[int]] = {}
    for match in VENDOR_HOLD_LINE.finditer(text):
        card_id = match.group(1).lower()
        pids = {int(pid) for pid in PID_TOKEN.findall(match.group(2))}
        if pids:
            holds.setdefault(card_id, set()).update(pids)
    return holds


UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")


def load_treatment_overrides(path: Path) -> dict[tuple[str, str], dict]:
    """Load reviewed treatment suppressions keyed by (lowercase Scryfall UUID, treatment ID)."""
    if not path.is_file():
        return {}
    doc = read_json(path)
    if doc.get("schemaVersion") != 1 or not doc.get("decision") or not doc.get("sources"):
        raise ValueError(f"Invalid Magic treatment overrides file: {path}")
    suppressions: dict[tuple[str, str], dict] = {}
    for entry in doc.get("suppressions", []):
        printing = entry.get("printing")
        set_code = entry.get("set")
        treatment = entry.get("treatment")
        reason = entry.get("reason")
        sources = entry.get("sources")
        if (
            not isinstance(printing, str)
            or not UUID_RE.match(printing)
            or not isinstance(set_code, str)
            or not set_code
            or not isinstance(treatment, str)
            or not treatment
            or not isinstance(reason, str)
            or not reason
            or not isinstance(sources, list)
            or not sources
        ):
            raise ValueError(f"Malformed Magic treatment suppression in {path}: {entry!r}")
        key = (printing, treatment.strip().lower())
        if key in suppressions:
            raise ValueError(f"Duplicate Magic treatment suppression in {path}: {key}")
        suppressions[key] = entry
    return suppressions


def load_lane_overrides(path: Path) -> dict[str, dict]:
    """Load reviewed extra-market-lane overrides keyed by lowercase Scryfall UUID."""
    if not path.is_file():
        return {}
    doc = read_json(path)
    if doc.get("game") != "magic" or not doc.get("batch") or not isinstance(doc.get("records"), list):
        raise ValueError(f"Invalid Magic lane overrides file: {path}")
    overrides: dict[str, dict] = {}
    for entry in doc["records"]:
        if entry.get("action") != "laneOverride":
            continue
        card_id = entry.get("cardID")
        set_code = entry.get("setCode")
        collector_number = entry.get("collectorNumber")
        product = entry.get("product") or {}
        product_id = product.get("productId")
        change = entry.get("change") or {}
        ignored = change.get("ignoreExtraMarketLane")
        reason = change.get("reason")
        sources = entry.get("sources")
        if (
            not isinstance(card_id, str)
            or not UUID_RE.match(card_id)
            or not isinstance(set_code, str)
            or not set_code
            or not isinstance(collector_number, str)
            or not collector_number
            or type(product_id) is not int
            or product_id <= 0
            or ignored not in {"Normal", "Foil"}
            or not isinstance(reason, str)
            or not reason
            or not isinstance(sources, list)
            or not sources
        ):
            raise ValueError(f"Malformed Magic lane override in {path}: {entry!r}")
        if card_id in overrides:
            raise ValueError(f"Duplicate Magic lane override in {path}: {card_id}")
        overrides[card_id] = {**entry, "_batch": doc["batch"]}
    return overrides


def load_research_overrides(paths: Path | tuple[Path, ...] | list[Path]) -> dict[str, dict]:
    """Load exact-pinned Magic research overrides keyed by lowercase Scryfall UUID.

    Supports `finishRemoval`, `bindProduct` (with optional `acceptUnpricedFinishes` and
    `ignoreExtraMarketLane`), and `laneOverride` (`reason == "unpricedRealFinish"`).
    Merges two `laneOverride` (`unpricedRealFinish`) entries for the same printing when
    every pinned field agrees. `hold` records are intentionally skipped so they stay open.
    """
    path_list = [paths] if isinstance(paths, Path) else list(paths)
    valid_finishes = set(CANONICAL_FINISHES)
    overrides: dict[str, dict] = {}
    for path in path_list:
        if not path.is_file():
            continue
        doc = read_json(path)
        if doc.get("game") != "magic" or not doc.get("batch") or not isinstance(doc.get("records"), list):
            raise ValueError(f"Invalid Magic research overrides file: {path}")
        for entry in doc["records"]:
            action = entry.get("action")
            if action == "hold":
                continue
            card_id = entry.get("cardID")
            set_code = entry.get("setCode")
            collector_number = entry.get("collectorNumber")
            sources = entry.get("sources")
            product = entry.get("product") or {}
            change = entry.get("change") or {}
            if (
                not isinstance(card_id, str)
                or not UUID_RE.match(card_id)
                or not isinstance(set_code, str)
                or not set_code
                or not isinstance(collector_number, str)
                or not collector_number
                or not isinstance(sources, list)
                or not sources
            ):
                raise ValueError(f"Malformed Magic research override in {path}: {entry!r}")
            key = card_id.lower()
            product_id = product.get("productId")
            reason = change.get("reason")
            if action == "finishRemoval":
                remove_finishes = change.get("removeFinishes")
                if (
                    type(product_id) is not int
                    or product_id <= 0
                    or not isinstance(remove_finishes, list)
                    or not remove_finishes
                    or not all(isinstance(f, str) and f.lower() in valid_finishes for f in remove_finishes)
                    or not isinstance(reason, str)
                    or not reason
                ):
                    raise ValueError(f"Malformed finishRemoval override in {path}: {entry!r}")
            elif action == "bindProduct":
                title = product.get("title")
                bind_pid = change.get("bindProductId")
                accept_unpriced = change.get("acceptUnpricedFinishes")
                ignore_lane = change.get("ignoreExtraMarketLane")
                if (
                    type(product_id) is not int
                    or product_id <= 0
                    or not isinstance(title, str)
                    or not title
                    or type(bind_pid) is not int
                    or bind_pid != product_id
                    or not isinstance(reason, str)
                    or not reason
                    or (
                        accept_unpriced is not None
                        and (
                            not isinstance(accept_unpriced, list)
                            or not accept_unpriced
                            or not all(isinstance(f, str) and f.lower() in valid_finishes for f in accept_unpriced)
                        )
                    )
                    or (ignore_lane is not None and ignore_lane not in {"Normal", "Foil"})
                ):
                    raise ValueError(f"Malformed bindProduct override in {path}: {entry!r}")
            elif action == "laneOverride":
                accept = change.get("acceptUnpricedFinishes")
                if (
                    type(product_id) is not int
                    or product_id <= 0
                    or reason != "unpricedRealFinish"
                    or not isinstance(accept, list)
                    or not accept
                    or not all(isinstance(f, str) and f.lower() in valid_finishes for f in accept)
                ):
                    raise ValueError(f"Malformed unpricedRealFinish override in {path}: {entry!r}")
            else:
                raise ValueError(f"Unsupported Magic research override action in {path}: {action!r}")

            if key in overrides:
                existing = overrides[key]
                existing_change = existing.get("change") or {}
                existing_product = existing.get("product") or {}
                existing_fin = (existing.get("captureCheck") or {}).get("scryfallFinishes")
                incoming_fin = (entry.get("captureCheck") or {}).get("scryfallFinishes")
                same_fin = (
                    existing_fin is None and incoming_fin is None
                ) or (
                    isinstance(existing_fin, list)
                    and isinstance(incoming_fin, list)
                    and {f.lower() for f in existing_fin} == {f.lower() for f in incoming_fin}
                )
                if (
                    existing.get("action") == "laneOverride"
                    and existing_change.get("reason") == "unpricedRealFinish"
                    and action == "laneOverride"
                    and reason == "unpricedRealFinish"
                    and existing.get("setCode", "").lower() == set_code.lower()
                    and existing.get("collectorNumber") == collector_number
                    and existing_product.get("productId") == product_id
                    and existing_product.get("groupId") == product.get("groupId")
                    and same_fin
                ):
                    merged_accept = sorted(
                        {f.lower() for f in existing_change["acceptUnpricedFinishes"]}
                        | {f.lower() for f in change["acceptUnpricedFinishes"]}
                    )
                    merged_sources = list(existing["sources"])
                    for src in sources:
                        if src not in merged_sources:
                            merged_sources.append(src)
                    overrides[key] = {
                        **existing,
                        "change": {**existing_change, "acceptUnpricedFinishes": merged_accept},
                        "sources": merged_sources,
                    }
                    continue
                raise ValueError(f"Duplicate Magic research override in {path}: {key}")

            overrides[key] = {**entry, "_batch": doc["batch"]}
    return overrides


def load_protected_tables(
    root: Path = ROOT,
    *,
    treatment_catalog_path: Path | None = None,
    treatment_overrides_path: Path | None = None,
    derived_path: Path | None = None,
    vendor_holds_path: Path | None = None,
) -> dict:
    modelled = load_modelled_treatments(root)
    tc_path = treatment_catalog_path or (root / DEFAULT_TREATMENT_CATALOG)
    tc_doc = read_json(tc_path)
    treatment_entries: dict[str, dict] = {}
    treatment_by_set: dict[str, dict[str, dict]] = defaultdict(dict)
    for entry in tc_doc.get("entries", []):
        card_id = entry["id"].strip().lower()
        set_code = entry["setCode"].strip().lower()
        normalized = {
            "id": card_id,
            "setCode": set_code,
            "collectorNumber": entry["collectorNumber"],
            "treatments": [t.strip().lower() for t in entry.get("treatments", [])],
            "qualifiers": {k.strip().lower(): v for k, v in (entry.get("qualifiers") or {}).items()},
        }
        treatment_entries[card_id] = normalized
        treatment_by_set[set_code][card_id] = normalized

    to_path = treatment_overrides_path or (root / DEFAULT_TREATMENT_OVERRIDES)
    suppressed = load_treatment_overrides(to_path)

    dp_path = derived_path or (root / DEFAULT_DERIVED_PRODUCTS)
    derived = derived_products(dp_path)
    derived_by_set: dict[str, dict[str, dict]] = defaultdict(dict)
    for card_id, entry in derived.items():
        derived_by_set[entry["set"].lower()][card_id.lower()] = entry

    vh_path = vendor_holds_path or (root / DEFAULT_VENDOR_HOLDS)
    vendor_holds = parse_vendor_holds_swift(vh_path)

    return {
        "modelledTreatments": modelled,
        "modelledSet": frozenset(modelled),
        "treatmentEntries": treatment_entries,
        "treatmentBySet": dict(treatment_by_set),
        "suppressedTreatments": suppressed,
        "derivedProducts": {k.lower(): v for k, v in derived.items()},
        "derivedBySet": dict(derived_by_set),
        "vendorHolds": vendor_holds,
        "approvedBindings": approved_bindings(),
    }


def require_protected_swift_tables(
    protected: dict,
    set_code: str,
    proposed_cards: dict[str, dict],
    capture_products: dict[int, dict],
) -> None:
    """Refuse certification if a proposed set certificate contradicts any protected Swift table."""
    code = set_code.lower()
    modelled = protected["modelledSet"]

    # 1. MagicVendorHolds: no card in the set may still carry an active vendor hold.
    for card_id in sorted(proposed_cards):
        held_pids = protected["vendorHolds"].get(card_id.lower())
        binding = protected.get("approvedBindings", {}).get(card_id.lower())
        proposed = proposed_cards[card_id]
        if held_pids and binding and "supersededProductID" in binding:
            bound = proposed.get("boundProduct", {})
            if (bound.get("batch") == "owner-20270101"
                    and proposed.get("ordinaryProductID") == binding["productID"]
                    and proposed.get("collectorNumber") == binding["number"]
                    and proposed.get("finishes") == [binding["finish"]]
                    and proposed.get("ordinaryLanes") == ["Foil"]
                    and matches_product(capture_products.get(binding["productID"]), binding)):
                held_pids = held_pids - {binding["supersededProductID"]}
        if held_pids:
            raise ValueError(
                f"Cannot certify {code}: card {card_id} has active MagicVendorHolds entries {sorted(held_pids)}"
            )

    # 2. MagicTreatmentCatalog: requiredFinishes compatibility and manual qualifiers (e.g. NEO Neon Ink colors).
    for card_id, entry in sorted(protected["treatmentBySet"].get(code, {}).items()):
        proposed = proposed_cards.get(card_id)
        if proposed is None:
            continue
        finishes = {f.lower() for f in proposed.get("finishes", [])}
        for treatment_id in entry["treatments"]:
            if (card_id, treatment_id) in protected.get("suppressedTreatments", {}):
                continue
            required = required_finishes_for_treatment(treatment_id, modelled)
            if required and finishes.isdisjoint(required):
                raise ValueError(
                    f"Cannot certify {code}: card {card_id} treatment {treatment_id!r} "
                    f"requires {sorted(required)}, but certificate declares {sorted(finishes)}"
                )
        expected_qualifiers = entry.get("qualifiers") or {}
        if expected_qualifiers:
            proposed_qualifiers = {
                k.strip().lower(): v for k, v in (proposed.get("qualifiers") or {}).items()
            }
            for key, value in sorted(expected_qualifiers.items()):
                if proposed_qualifiers.get(key) != value:
                    raise ValueError(
                        f"Cannot certify {code}: card {card_id} missing or conflicting qualifier "
                        f"{key}={value!r} (got {proposed_qualifiers.get(key)!r})"
                    )

    # 3. MagicDerivedProducts: derived product links must remain intact in capture and agree with proposal.
    for card_id, entry in sorted(protected["derivedBySet"].get(code, {}).items()):
        proposed = proposed_cards.get(card_id)
        if proposed is None:
            continue
        expected_pid = entry["productID"]
        product = capture_products.get(expected_pid)
        if product is None or product.get("groupId") != entry["groupID"] or product.get("name") != entry["title"]:
            raise ValueError(
                f"Cannot certify {code}: derived product {expected_pid} for {card_id} no longer matches capture"
            )
        bound_ordinary = proposed.get("ordinaryProductID")
        if bound_ordinary is not None and bound_ordinary != expected_pid:
            raise ValueError(
                f"Cannot certify {code}: card {card_id} binds product {bound_ordinary}, "
                f"contradicting MagicDerivedProducts {expected_pid}"
            )


def _policy_flags_for_set(descriptor: dict) -> dict:
    code = descriptor["code"].lower()
    set_type = (descriptor.get("set_type") or descriptor.get("setType") or "").lower()
    digital = bool(descriptor.get("digital", False))
    released_at = descriptor.get("released_at") or descriptor.get("releaseDate")
    browse = (not digital) and (
        set_type not in BROWSE_EXCLUDED_SET_TYPES
        or (set_type == "memorabilia" and code in COLLECTIBLE_EDITIONS)
    )
    scan = (
        (not digital)
        and set_type not in BROWSE_EXCLUDED_SET_TYPES
        and isinstance(released_at, str)
        and released_at >= MODERN_FOOTER_START
        and bool(ALNUM_CODE.fullmatch(code.upper()))
    )
    routing = None
    if not digital:
        if set_type == "token":
            routing = "token"
        elif set_type == "memorabilia" and "art series" in (descriptor.get("name") or "").lower():
            routing = "artCard"
    return {
        "browseEnabled": browse,
        "scanEnabled": scan,
        "setType": set_type,
        "routingKind": routing,
    }


def load_seed_set_flags(seed_dir: Path | None = None) -> dict[str, dict]:
    seed_dir = seed_dir or (ROOT / DEFAULT_SEED)
    manifest_path = seed_dir / "manifest.json"
    if not manifest_path.exists():
        return {}
    env = read_json(manifest_path)
    payload = env.get("payload", env)
    manifest = json.loads(base64.b64decode(payload)) if isinstance(payload, str) else payload
    meta_entry = next((s for s in manifest.get("shards", []) if s["id"] == "meta"), None)
    if meta_entry is None:
        return {}
    raw = (seed_dir / (meta_entry["path"] + ".deflate")).read_bytes()
    meta = json.loads(zlib.decompress(raw, -zlib.MAX_WBITS))
    flags: dict[str, dict] = {}
    for s in meta.get("sets", []):
        flags[s["code"].lower()] = {
            "browseEnabled": bool(s["browseEnabled"]),
            "scanEnabled": bool(s["scanEnabled"]),
            "setType": s.get("setType", ""),
            "routingKind": s.get("routingKind"),
        }
    return flags


def set_tier(flags: dict) -> str:
    if flags.get("scanEnabled"):
        return "scanEnabled"
    if flags.get("browseEnabled"):
        return "browseEnabled"
    return "other"


def _resolve_tcgcsv_dir(path: Path) -> Path:
    if (path / "captures.json").is_file():
        return path
    candidates = sorted(p.parent for p in path.glob("*/captures.json"))
    completed = []
    for candidate in candidates:
        manifest = read_json(candidate / "captures.json")
        if manifest.get("complete") is True:
            completed.append(candidate)
    if len(completed) == 1:
        return completed[0]
    if not completed:
        raise ValueError(f"No completed TCGCSV snapshot found under {path}")
    raise ValueError(f"Multiple completed TCGCSV snapshots found under {path}; pass the exact build directory")


class MagicTCGCSVMarket:
    """Offline reader for a completed TCGCSV category 1 capture (products + prices)."""

    def __init__(self, source_dir: Path):
        self.directory = _resolve_tcgcsv_dir(source_dir)
        self.snapshot = TCGCSVSnapshot(
            self.directory, USER_AGENT, DELAY, offline=True, category_id=TCGCSV_CATEGORY
        )
        if not self.snapshot.manifest.get("complete"):
            raise ValueError(f"TCGCSV snapshot is incomplete: {self.directory}")
        self.build = self.snapshot.manifest["upstreamBuild"]
        group_doc = self.snapshot.fetch_json(f"{TCGCSV_BASE}/groups")
        self.groups: dict[int, dict] = {g["groupId"]: g for g in group_doc["results"]}
        self.products: dict[int, dict] = {}
        self.products_by_group: dict[int, list[dict]] = defaultdict(list)
        self.price_lanes: dict[int, set[str]] = defaultdict(set)
        self.priced_lanes: dict[int, set[str]] = defaultdict(set)
        for group_id in sorted(self.groups):
            prod_doc = self.snapshot.fetch_json(f"{TCGCSV_BASE}/{group_id}/products")
            for product in prod_doc["results"]:
                pid = product["productId"]
                if pid in self.products:
                    raise ValueError(f"Duplicate TCGCSV Magic product {pid}")
                self.products[pid] = product
                self.products_by_group[group_id].append(product)
            price_doc = self.snapshot.fetch_json(f"{TCGCSV_BASE}/{group_id}/prices")
            for price in price_doc["results"]:
                pid = price.get("productId")
                lane = price.get("subTypeName")
                if type(pid) is not int or not isinstance(lane, str) or not lane:
                    continue
                self.price_lanes[pid].add(lane)
                if any(price.get(field) is not None for field in PRICE_FIELDS):
                    self.priced_lanes[pid].add(lane)

    def lanes_for(self, product_id: int | None) -> list[str]:
        if product_id is None:
            return []
        return sorted(self.price_lanes.get(product_id, ()))

    def candidate_entry(self, product_id: int, product: dict | None = None) -> dict:
        if product is None:
            return {"productId": product_id, "groupId": None, "title": None, "lanes": []}
        return {
            "productId": product_id,
            "groupId": product.get("groupId"),
            "title": product.get("name"),
            "lanes": self.lanes_for(product_id),
        }


def _card_treatments(printing: dict, protected: dict) -> tuple[list[str], dict[str, str]]:
    card_id = printing["id"].lower()
    modelled = protected["modelledTreatments"]
    modelled_set = protected["modelledSet"]
    suppressed = protected.get("suppressedTreatments", {})
    result: list[str] = []
    qualifiers: dict[str, str] = {}
    if entry := protected["treatmentEntries"].get(card_id):
        for tid in entry["treatments"]:
            if (card_id, tid) not in suppressed and tid not in result:
                result.append(tid)
        qualifiers.update(entry.get("qualifiers") or {})
    signals = {
        s.strip().lower()
        for s in (printing.get("promo_types") or []) + (printing.get("frame_effects") or [])
        if isinstance(s, str) and s.strip()
    }
    for tid in modelled:
        if tid in signals and tid in modelled_set and (card_id, tid) not in suppressed and tid not in result:
            result.append(tid)
    return result, qualifiers


def _scryfall_facts(printing: dict) -> dict:
    return {
        "finishes": list(printing.get("finishes") or []),
        "promo_types": list(printing.get("promo_types") or []),
        "frame_effects": list(printing.get("frame_effects") or []),
    }


def _is_vendor_number_reviewed(printing_id: str, product_id: int, product: dict, numbers: list[str],
                               reviewed: dict, *, different_name: bool = False) -> bool:
    entry = reviewed.get((printing_id, product_id))
    return (
        entry is not None
        and product.get("name") == entry["vendorName"]
        and numbers == entry["vendorNumbers"]
        and (not different_name or entry.get("allowReviewedNameConvention") is True)
    )


def _hint_for_reason(reason: str, **ctx) -> str:
    if reason == "vendorHold":
        return "Confirm whether Scryfall's tcgplayer_id is this exact physical printing despite the number/name/capture difference."
    if reason == "noMarketplaceID":
        return "Policy-deferred until Scryfall publishes tcgplayer_id (or a derived Art Series / double-sided token rule matches)."
    if reason == "noEtchedMarketplaceID":
        return "Find or wait for an independent TCGplayer etched product listing for this printing."
    if reason == "finishNotListed":
        slot = ctx.get("openSlot", "")
        return f"Verify whether the {slot} finish exists physically and whether TCGplayer lists it under another product or lane."
    if reason == "extraMarketLane":
        lane = ctx.get("extraMarketLane", "")
        return f"Verify whether the extra TCGplayer {lane} lane is a real physical finish omitted by Scryfall or a misfiled listing."
    if reason == "treatmentFinishConflict":
        return "Confirm the card's physical finish; a foil-only MagicTreatment contradicts Scryfall's declared finishes."
    if reason == "noMarketplaceGroup":
        return "Match this Scryfall set to its TCGplayer groupId or mark it outOfScope with source evidence."
    return "Review evidence and return an explicit action or hold."


def _row_to_csv_entries(ledger_row: dict) -> list[dict]:
    ev = ledger_row["evidence"]
    base = {
        "cardID": ledger_row["identity"],
        "name": ev.get("name", ""),
        "collectorNumber": ev.get("collectorNumber", ""),
        "setCode": ledger_row["set"],
        "browseEnabled": str(bool(ev.get("browseEnabled", False))).lower(),
        "scanEnabled": str(bool(ev.get("scanEnabled", False))).lower(),
        "blocker": ev.get("blocker", ledger_row["reason"]),
        "certifierReason": ledger_row["reason"],
        "candidates": json.dumps(ev.get("candidates", []), sort_keys=True, ensure_ascii=False),
        "scryfallFacts": json.dumps(ev.get("scryfallFacts", {}), sort_keys=True, ensure_ascii=False),
    }
    slots = ev.get("openSlots")
    if slots:
        entries = []
        for slot in slots:
            entries.append({
                **base,
                "openSlot": slot,
                "extraMarketLane": ev.get("extraMarketLane", ""),
                "hint": ev.get("hint") or _hint_for_reason(ledger_row["reason"], openSlot=slot),
            })
        return entries
    return [{
        **base,
        "openSlot": ev.get("openSlot", ""),
        "extraMarketLane": ev.get("extraMarketLane", ""),
        "hint": ev.get("hint") or _hint_for_reason(
            ledger_row["reason"],
            openSlot=ev.get("openSlot", ""),
            extraMarketLane=ev.get("extraMarketLane", ""),
        ),
    }]


def find_sibling_treatment_foil(
    printing: dict,
    ordinary_product: dict,
    treatments: list[str],
    market: MagicTCGCSVMarket,
) -> dict | None:
    """Find an unambiguous sibling foil product carrying a canonical treatment suffix."""
    base_pid = ordinary_product.get("productId")
    base_lanes = market.lanes_for(base_pid) if base_pid is not None else []
    foil_labels = [FOIL_TREATMENT_LABELS[t] for t in treatments if t in FOIL_TREATMENT_LABELS]
    if "Normal" in base_lanes and "Rainbow Foil" not in foil_labels:
        foil_labels.append("Rainbow Foil")
    if not foil_labels:
        return None
    group_id = ordinary_product.get("groupId")
    base_title_key = name_key(ordinary_product.get("name") or "")
    collector_number = printing.get("collector_number", "")
    matches: list[dict] = []
    for candidate in market.products_by_group.get(group_id, ()):
        cid = candidate.get("productId")
        if cid == base_pid:
            continue
        pnums = [
            field["value"].strip()
            for field in candidate.get("extendedData", [])
            if field["name"] == "Number" and field["value"].strip()
        ]
        if not pnums or not any(numbers_compatible(collector_number, num) for num in pnums):
            continue
        cname = candidate.get("name") or ""
        matched_label = None
        for label in foil_labels:
            pattern = re.compile(rf"\s*\({re.escape(label)}\)", flags=re.IGNORECASE)
            if pattern.search(cname):
                stripped = pattern.sub("", cname, count=1).strip()
                if name_key(stripped) == base_title_key or name_agrees(printing, {"name": stripped}):
                    matched_label = label
                    break
        if matched_label is None:
            continue
        cand_lanes = market.lanes_for(cid)
        if matched_label == "Rainbow Foil":
            if "Foil" not in cand_lanes and cand_lanes:
                continue
        elif "Foil" not in cand_lanes:
            continue
        matches.append(candidate)
    return matches[0] if len(matches) == 1 else None


def find_shared_product_twins(printings: list[dict], market: MagicTCGCSVMarket) -> set[str]:
    """Return lowercase Scryfall UUIDs that form exact (nonfoil, foil) twin pairs on one product."""
    by_set_pid: dict[tuple[str, int], list[dict]] = defaultdict(list)
    for printing in printings:
        pid = printing.get("tcgplayer_id")
        if pid is not None:
            by_set_pid[(printing["set"].lower(), pid)].append(printing)
    twins: set[str] = set()
    for (_set_code, pid), pair in by_set_pid.items():
        if len(pair) != 2:
            continue
        c0, c1 = pair
        if {frozenset(c0.get("finishes") or ()), frozenset(c1.get("finishes") or ())} != {
            frozenset({"nonfoil"}),
            frozenset({"foil"}),
        }:
            continue
        same_identity = (
            (c0.get("oracle_id") is not None and c0.get("oracle_id") == c1.get("oracle_id"))
            or name_key(c0.get("name", "")) == name_key(c1.get("name", ""))
        )
        if not same_identity:
            continue
        if not numbers_compatible(c0.get("collector_number", ""), c1.get("collector_number", "")):
            continue
        if pid not in market.products:
            continue
        active_lanes = {lane.lower() for lane in market.lanes_for(pid)}
        if active_lanes != {"normal", "foil"}:
            continue
        twins.add(c0["id"].lower())
        twins.add(c1["id"].lower())
    return twins


def find_unlinked_star_twins(
    printings: list[dict],
    market: MagicTCGCSVMarket,
    held_ids: set[str],
) -> dict[str, dict]:
    """Return unlinked `#N★` foil-only printings that uniquely inherit a disjoint `#N` nonfoil base product."""
    by_set_cn: dict[tuple[str, str], list[dict]] = defaultdict(list)
    for printing in printings:
        by_set_cn[(printing["set"].lower(), printing.get("collector_number", ""))].append(printing)
    inherited: dict[str, dict] = {}
    for printing in printings:
        cn = printing.get("collector_number", "")
        if not cn.endswith("★"):
            continue
        if printing.get("tcgplayer_id") is not None or printing.get("tcgplayer_etched_id") is not None:
            continue
        if set(printing.get("finishes") or ()) != {"foil"}:
            continue
        set_code = printing["set"].lower()
        base_cn = cn[:-1]
        bases = []
        for base in by_set_cn.get((set_code, base_cn), ()):
            pid = base.get("tcgplayer_id")
            if pid is None or base["id"].lower() in held_ids:
                continue
            if set(base.get("finishes") or ()) != {"nonfoil"}:
                continue
            same_identity = (
                (printing.get("oracle_id") is not None and printing.get("oracle_id") == base.get("oracle_id"))
                or name_key(printing.get("name", "")) == name_key(base.get("name", ""))
            )
            if not same_identity or pid not in market.products:
                continue
            active_lanes = {lane.lower() for lane in market.lanes_for(pid)}
            if active_lanes != {"normal", "foil"}:
                continue
            bases.append(base)
        if len(bases) == 1:
            base = bases[0]
            inherited[printing["id"].lower()] = {
                "productID": base["tcgplayer_id"],
                "basePrinting": base["id"].lower(),
                "baseCollectorNumber": base_cn,
            }
    return inherited


MELD_BACK_CN = re.compile(r"^(\d+)b(s?)$", re.IGNORECASE)


def find_meld_result_back_faces(printings: list[dict]) -> dict[str, dict]:
    """Return unlinked `layout == 'meld'` result back-halves paired with same-set front meld parts."""
    meld_by_set_cn: dict[tuple[str, str], list[dict]] = defaultdict(list)
    meld_names_by_set: dict[str, set[str]] = defaultdict(set)
    for printing in printings:
        if printing.get("layout") != "meld":
            continue
        set_code = printing["set"].lower()
        meld_by_set_cn[(set_code, printing.get("collector_number", ""))].append(printing)
        meld_names_by_set[set_code].add(name_key(printing.get("name", "")))
    results: dict[str, dict] = {}
    for printing in printings:
        if printing.get("layout") != "meld":
            continue
        if printing.get("tcgplayer_id") is not None or printing.get("tcgplayer_etched_id") is not None:
            continue
        match = MELD_BACK_CN.fullmatch(printing.get("collector_number", ""))
        if not match:
            continue
        num, suffix = match.group(1), match.group(2)
        all_parts = printing.get("all_parts") or []
        meld_results = [p for p in all_parts if p.get("component") == "meld_result"]
        meld_parts = [p for p in all_parts if p.get("component") == "meld_part"]
        if len(meld_parts) < 2 or not meld_results:
            continue
        card_id = printing["id"].lower()
        card_name_key = name_key(printing.get("name", ""))
        part_name_keys = {name_key(p.get("name", "")) for p in meld_parts if p.get("name")}
        if card_name_key in part_name_keys:
            continue
        if not any(
            p.get("id", "").lower() == card_id or name_key(p.get("name", "")) == card_name_key
            for p in meld_results
        ):
            continue
        set_code = printing["set"].lower()
        present_parts = part_name_keys & meld_names_by_set[set_code]
        if len(present_parts) < 2:
            continue
        paired_front = None
        for front_cn in (f"{num}{suffix}", f"{num}a{suffix}"):
            fronts = meld_by_set_cn.get((set_code, front_cn), ())
            if any(name_key(f.get("name", "")) in part_name_keys for f in fronts):
                paired_front = front_cn
                break
        if paired_front is None:
            continue
        results[card_id] = {
            "pairedFrontCollectorNumber": paired_front,
            "meldPartNames": sorted({p["name"] for p in meld_parts if p.get("name")}),
        }
    return results


def find_unlinked_variant_twins(
    printings: list[dict],
    market: MagicTCGCSVMarket,
    held_ids: set[str],
    already_inherited: set[str],
) -> dict[str, dict]:
    """Return unlinked `#N†`/`#N★` printings that uniquely inherit a superset `#N` base product."""
    by_set_cn: dict[tuple[str, str], list[dict]] = defaultdict(list)
    for printing in printings:
        by_set_cn[(printing["set"].lower(), printing.get("collector_number", ""))].append(printing)
    inherited: dict[str, dict] = {}
    for printing in printings:
        card_id = printing["id"].lower()
        if card_id in already_inherited:
            continue
        cn = printing.get("collector_number", "")
        if not (cn.endswith("†") or cn.endswith("★")):
            continue
        if printing.get("tcgplayer_id") is not None or printing.get("tcgplayer_etched_id") is not None:
            continue
        c_fin = {f.lower() for f in (printing.get("finishes") or ())}
        if not c_fin or not c_fin <= {"nonfoil", "foil"}:
            continue
        set_code = printing["set"].lower()
        base_cn = cn[:-1]
        c_name_key = name_key(printing.get("name", ""))
        bases = []
        for base in by_set_cn.get((set_code, base_cn), ()):
            pid = base.get("tcgplayer_id")
            if pid is None or base["id"].lower() in held_ids:
                continue
            if name_key(base.get("name", "")) != c_name_key:
                continue
            b_fin = {f.lower() for f in (base.get("finishes") or ())}
            if not c_fin <= b_fin:
                continue
            if pid not in market.products:
                continue
            active_lanes = {lane.lower() for lane in market.lanes_for(pid)}
            required_lanes = {("normal" if f == "nonfoil" else f) for f in c_fin}
            if not required_lanes <= active_lanes:
                continue
            bases.append((base, b_fin))
        if len(bases) == 1:
            base, b_fin = bases[0]
            inherited[card_id] = {
                "productID": base["tcgplayer_id"],
                "basePrinting": base["id"].lower(),
                "baseCollectorNumber": base_cn,
                "baseFinishes": sorted(b_fin),
            }
    return inherited


def evaluate_printing(
    printing: dict,
    descriptor: dict,
    market: MagicTCGCSVMarket,
    protected: dict,
    reviewed_nums: dict,
    group_review: dict | None,
    flags: dict,
    *,
    is_shared_twin: bool = False,
    lane_override: dict | None = None,
    research_override: dict | None = None,
    inherited_twin: dict | None = None,
    inherited_variant: dict | None = None,
    meld_back_face: dict | None = None,
) -> tuple[dict, list[dict]]:
    """Return `(proposed_card_entry, open_ledger_rows)` for one in-scope printing."""
    card_id = printing["id"].lower()
    set_code = printing["set"].lower()
    name = printing.get("name", "")
    collector_number = printing.get("collector_number", "")
    finishes = list(printing.get("finishes") or [])
    finish_set = {f.lower() for f in finishes}
    orig_finish_set = set(finish_set)
    tier = set_tier(flags)
    facts = _scryfall_facts(printing)
    treatments, qualifiers = _card_treatments(printing, protected)

    ro_pin_matches = False
    if (
        research_override is not None
        and research_override["setCode"].lower() == set_code
        and research_override["collectorNumber"] == collector_number
    ):
        cc = research_override.get("captureCheck") or {}
        expected_fin = cc.get("scryfallFinishes")
        if expected_fin is None or {f.lower() for f in expected_fin} == orig_finish_set:
            ro_pin_matches = True

    ordinary_id = printing.get("tcgplayer_id")
    etched_id = printing.get("tcgplayer_etched_id")
    derived_entry = protected["derivedProducts"].get(card_id)
    if ordinary_id is None and derived_entry is not None:
        ordinary_id = derived_entry["productID"]
    if ordinary_id is None and inherited_twin is not None:
        ordinary_id = inherited_twin["productID"]
    if ordinary_id is None and inherited_variant is not None:
        ordinary_id = inherited_variant["productID"]

    applied_bind_product = None
    superseded_product = None
    binding = protected.get("approvedBindings", {}).get(card_id)
    if binding and matches_printing(printing, binding):
        product = market.products.get(binding["productID"])
        if matches_product(product, binding) and market.lanes_for(binding["productID"]) == ["Foil"]:
            ordinary_id = binding["productID"]
            etched_id = None
            superseded_product = binding.get("supersededProductID")
            applied_bind_product = {
                "productID": ordinary_id,
                "groupID": binding["groupID"],
                "title": binding["vendorTitle"],
                "reason": "approvedExactFoilBinding",
                "batch": "owner-20270101",
            }
    if (
        ro_pin_matches
        and research_override["action"] == "bindProduct"
        and printing.get("tcgplayer_id") is None
        and ordinary_id is None
    ):
        bound_pid = research_override["change"]["bindProductId"]
        bound_prod = market.products.get(bound_pid)
        expected_gid = research_override["product"].get("groupId")
        if (
            bound_prod is not None
            and bound_prod.get("name") == research_override["product"]["title"]
            and (expected_gid is None or bound_prod.get("groupId") == expected_gid)
        ):
            ordinary_id = bound_pid
            applied_bind_product = {
                "productID": bound_pid,
                "groupID": bound_prod.get("groupId"),
                "title": bound_prod.get("name"),
                "reason": research_override["change"]["reason"],
                "batch": research_override["_batch"],
            }

    applied_finish_removal = None
    if (
        ro_pin_matches
        and research_override["action"] == "finishRemoval"
        and ordinary_id == research_override["product"]["productId"]
    ):
        remove_set = {f.lower() for f in research_override["change"]["removeFinishes"]}
        if remove_set <= finish_set and (finish_set - remove_set):
            finish_set = finish_set - remove_set
            finishes = [f for f in finishes if f.lower() not in remove_set]
            applied_finish_removal = {
                "removedFinishes": sorted(remove_set),
                "productID": ordinary_id,
                "reason": research_override["change"]["reason"],
                "batch": research_override["_batch"],
            }

    candidates: list[dict] = []
    seen_pids: set[int] = set()
    for pid in (ordinary_id, etched_id):
        if pid is not None and pid not in seen_pids:
            seen_pids.add(pid)
            candidates.append(market.candidate_entry(pid, market.products.get(pid)))

    open_rows: list[dict] = []

    def emit(reason: str, detail: str, *, blocker: str | None = None, open_slot: str = "",
             open_slots: list[str] | None = None, extra_lane: str = "", hint: str | None = None):
        evidence = {
            "browseEnabled": flags["browseEnabled"],
            "scanEnabled": flags["scanEnabled"],
            "tier": tier,
            "name": name,
            "collectorNumber": collector_number,
            "openSlot": open_slot,
            "extraMarketLane": extra_lane,
            "blocker": blocker or reason,
            "candidates": candidates,
            "scryfallFacts": facts,
            "hint": hint or _hint_for_reason(reason, openSlot=open_slot, extraMarketLane=extra_lane),
        }
        if open_slots:
            evidence["openSlots"] = open_slots
        open_rows.append(catalog_exceptions.row("magic", set_code, card_id, reason, detail, evidence))

    # 1. Treatment vs declared finish consistency
    bad_treatments = []
    for tid in treatments:
        req = required_finishes_for_treatment(tid, protected["modelledSet"])
        if req and finish_set.isdisjoint(req):
            bad_treatments.append(tid)
    if bad_treatments:
        emit(
            "treatmentFinishConflict",
            f"Treatment(s) {bad_treatments} require foil/etched but Scryfall declares {finishes}.",
            open_slot=",".join(bad_treatments),
        )

    # 2. Vendor hold check (Swift table OR unreviewed disagreement / absent from capture)
    held_reasons: list[str] = []
    held_products = protected["vendorHolds"].get(card_id, set()) - {superseded_product}
    if held_products:
        held_reasons.append(f"active MagicVendorHolds {sorted(held_products)}")
    for pid in sorted(seen_pids):
        product = market.products.get(pid)
        if product is None:
            held_reasons.append(f"product {pid} absent from capture")
            continue
        if (
            derived_entry is not None
            and derived_entry.get("rule") == "doubleSidedToken"
            and pid == derived_entry["productID"]
        ):
            if (
                product.get("groupId") == derived_entry["groupID"]
                and product.get("name") == derived_entry["title"]
                and vendor_numbers(product) == derived_entry["vendorNumbers"]
            ):
                continue
            held_reasons.append(f"derived doubleSidedToken {pid} no longer matches capture")
            continue
        if applied_bind_product is not None and pid == applied_bind_product["productID"]:
            continue
        numbers = [
            field["value"]
            for field in product.get("extendedData", [])
            if field["name"] == "Number" and field["value"].strip()
        ]
        different_number = bool(numbers) and not any(
            numbers_compatible(collector_number, number) for number in numbers
        )
        if different_number:
            different_name = not name_agrees(printing, product)
            inherited_base_id = (
                inherited_variant["basePrinting"]
                if inherited_variant is not None and pid == inherited_variant["productID"]
                else inherited_twin["basePrinting"]
                if inherited_twin is not None and pid == inherited_twin["productID"]
                else None
            )
            number_reviewed = _is_vendor_number_reviewed(
                card_id, pid, product, numbers, reviewed_nums, different_name=different_name
            ) or (
                inherited_base_id is not None
                and _is_vendor_number_reviewed(
                    inherited_base_id, pid, product, numbers, reviewed_nums, different_name=different_name
                )
            )
            if not number_reviewed:
                held_reasons.append(
                    f"product {pid} number {numbers} disagrees with {collector_number}"
                    + (" and name differs" if different_name else "")
                )
    if held_reasons:
        emit("vendorHold", "; ".join(held_reasons), blocker="vendorHold")

    # 3. Group witness tracking for reviewed group matches & card-ID group inference
    witness_pid = None
    if group_review and (set_code, descriptor["name"]) == (group_review["printed"], group_review["name"]):
        for pid in sorted(seen_pids):
            product = market.products.get(pid)
            if product is not None and reviewed_group_witness(printing, product, group_review):
                witness_pid = pid
                break

    resolved_group_ids: list[int] = []
    if not held_reasons:
        resolved_group_ids = sorted({
            market.products[pid]["groupId"]
            for pid in (ordinary_id, etched_id)
            if pid is not None and pid in market.products and market.products[pid].get("groupId") is not None
        })

    # 4. Marketplace ID presence
    if ordinary_id is None and etched_id is None and meld_back_face is None:
        emit("noMarketplaceID", "Deferred until Scryfall publishes an exact product ID or a derived link exists.")
    if (
        "etched" in finish_set
        and meld_back_face is None
        and (etched_id is None or etched_id == printing.get("tcgplayer_id"))
    ):
        emit(
            "noEtchedMarketplaceID",
            "Deferred until an independent etched listing is verified.",
            open_slot="etched",
        )

    # 5. Price-lane parity
    missing_slots: list[str] = []
    unpriced_serialized_slots: list[str] = []
    unpriced_single_finish: dict | None = None
    accepted_unpriced_real: list[str] = []
    extra_lanes: list[str] = []
    is_serialized = "serialized" in treatments
    base_variant_finishes = set(inherited_variant["baseFinishes"]) if inherited_variant is not None else set()

    ordinary_product = market.products.get(ordinary_id) if ordinary_id is not None else None
    ordinary_lanes_raw = market.lanes_for(ordinary_id) if ordinary_product is not None else []
    ordinary_lanes_norm = {lane.lower(): lane for lane in ordinary_lanes_raw}

    etched_product = market.products.get(etched_id) if etched_id is not None else None
    etched_lanes_raw = market.lanes_for(etched_id) if etched_product is not None else []

    ro_unpriced_pid = None
    ro_unpriced_ordinary: set[str] = set()
    ro_unpriced_etched: set[str] = set()
    if (
        ro_pin_matches
        and research_override["action"] == "laneOverride"
        and research_override["change"]["reason"] == "unpricedRealFinish"
    ):
        target_pid = research_override["product"]["productId"]
        target_gid = research_override["product"].get("groupId")
        allowed = {f.lower() for f in research_override["change"]["acceptUnpricedFinishes"]}
        if (
            ordinary_id == target_pid
            and ordinary_product is not None
            and (target_gid is None or ordinary_product.get("groupId") == target_gid)
        ):
            ro_unpriced_pid = target_pid
            ro_unpriced_ordinary = allowed
        if (
            etched_id == target_pid
            and etched_product is not None
            and (target_gid is None or etched_product.get("groupId") == target_gid)
        ):
            ro_unpriced_pid = target_pid
            ro_unpriced_etched = allowed
    elif (
        applied_bind_product is not None
        and research_override is not None
        and research_override["change"].get("acceptUnpricedFinishes")
    ):
        ro_unpriced_pid = ordinary_id
        ro_unpriced_ordinary = {
            f.lower() for f in research_override["change"]["acceptUnpricedFinishes"]
        }

    sibling_foil = None
    applied_lane_override = None
    pinned_ignored_lane = None
    pinned_lane_source = None
    if (
        lane_override is not None
        and lane_override["setCode"].lower() == set_code
        and lane_override["collectorNumber"] == collector_number
        and lane_override["product"]["productId"] == ordinary_id
    ):
        pinned_ignored_lane = lane_override["change"]["ignoreExtraMarketLane"].lower()
        pinned_lane_source = lane_override
    elif (
        applied_bind_product is not None
        and research_override is not None
        and research_override["change"].get("ignoreExtraMarketLane")
    ):
        pinned_ignored_lane = research_override["change"]["ignoreExtraMarketLane"].lower()
        pinned_lane_source = research_override

    if ordinary_product is not None:
        if "nonfoil" in finish_set and "normal" not in ordinary_lanes_norm:
            if "nonfoil" in ro_unpriced_ordinary:
                accepted_unpriced_real.append("nonfoil")
            elif is_serialized and not ordinary_lanes_raw:
                unpriced_serialized_slots.append("nonfoil")
            elif len(finish_set) == 1 and not ordinary_lanes_raw:
                unpriced_single_finish = {"productID": ordinary_id, "finish": "nonfoil"}
            else:
                missing_slots.append("nonfoil")
        if "foil" in finish_set and "foil" not in ordinary_lanes_norm:
            sibling_foil = find_sibling_treatment_foil(printing, ordinary_product, treatments, market)
            if sibling_foil is None:
                if "foil" in ro_unpriced_ordinary:
                    accepted_unpriced_real.append("foil")
                elif is_serialized and not ordinary_lanes_raw:
                    unpriced_serialized_slots.append("foil")
                elif len(finish_set) == 1 and not ordinary_lanes_raw:
                    unpriced_single_finish = {"productID": ordinary_id, "finish": "foil"}
                else:
                    missing_slots.append("foil")
        # Extra lane checks on ordinary product (ignore etched-only products sharing the ID,
        # verified sharedProductTwin pairs, inherited base-variant lanes, and exact-pinned laneOverride entries)
        is_etched_only = finish_set == {"etched"}
        if (
            "normal" in ordinary_lanes_norm
            and "nonfoil" not in finish_set
            and not is_shared_twin
            and "nonfoil" not in base_variant_finishes
        ):
            if pinned_ignored_lane == "normal":
                applied_lane_override = {
                    "ignoredExtraMarketLane": ordinary_lanes_norm["normal"],
                    "productID": ordinary_id,
                    "reason": pinned_lane_source["change"]["reason"],
                    "batch": pinned_lane_source["_batch"],
                }
            else:
                extra_lanes.append(ordinary_lanes_norm["normal"])
        if (
            "foil" in ordinary_lanes_norm
            and "foil" not in finish_set
            and not is_etched_only
            and not is_shared_twin
            and "foil" not in base_variant_finishes
        ):
            if pinned_ignored_lane == "foil":
                applied_lane_override = {
                    "ignoredExtraMarketLane": ordinary_lanes_norm["foil"],
                    "productID": ordinary_id,
                    "reason": pinned_lane_source["change"]["reason"],
                    "batch": pinned_lane_source["_batch"],
                }
            else:
                extra_lanes.append(ordinary_lanes_norm["foil"])

    if "etched" in finish_set and etched_product is not None and etched_id != printing.get("tcgplayer_id"):
        if not etched_lanes_raw:
            if "etched" in ro_unpriced_etched:
                accepted_unpriced_real.append("etched")
            elif is_serialized:
                unpriced_serialized_slots.append("etched")
            elif len(finish_set) == 1:
                unpriced_single_finish = {"productID": etched_id, "finish": "etched"}
            else:
                missing_slots.append("etched")

    applied_unpriced_real = None
    if accepted_unpriced_real:
        unpriced_reason = (
            "unpricedRealFinish"
            if research_override["action"] == "bindProduct"
            else research_override["change"]["reason"]
        )
        applied_unpriced_real = {
            "acceptedFinishes": sorted(accepted_unpriced_real),
            "productID": ro_unpriced_pid,
            "reason": unpriced_reason,
            "batch": research_override["_batch"],
        }

    if missing_slots:
        emit(
            "finishNotListed",
            f"Declared finish(es) {missing_slots} missing from captured TCGCSV price lanes.",
            open_slot=missing_slots[0],
            open_slots=missing_slots,
        )
    if extra_lanes:
        emit(
            "extraMarketLane",
            f"Captured TCGCSV price lane(s) {extra_lanes} not declared by Scryfall finishes {finishes}.",
            extra_lane=",".join(extra_lanes),
        )

    proposed_card = {
        "name": name,
        "collectorNumber": collector_number,
        "finishes": sorted(finish_set),
        "treatments": treatments,
        "qualifiers": qualifiers,
        "ordinaryProductID": ordinary_id,
        "etchedProductID": etched_id,
        "ordinaryLanes": ordinary_lanes_raw,
        "etchedLanes": etched_lanes_raw,
        "witnessProductID": witness_pid,
        "resolvedGroupIDs": resolved_group_ids,
    }
    if is_shared_twin:
        proposed_card["sharedProductTwin"] = True
    if inherited_twin is not None:
        proposed_card["inheritedTwinProductID"] = inherited_twin["productID"]
        proposed_card["inheritedTwinBase"] = inherited_twin["basePrinting"]
    if inherited_variant is not None:
        proposed_card["unlinkedVariantTwin"] = {
            "productID": inherited_variant["productID"],
            "basePrinting": inherited_variant["basePrinting"],
            "baseCollectorNumber": inherited_variant["baseCollectorNumber"],
        }
    if meld_back_face is not None:
        proposed_card["meldResultBackFace"] = meld_back_face
    if applied_lane_override is not None:
        proposed_card["laneOverride"] = applied_lane_override
    if applied_bind_product is not None:
        proposed_card["boundProduct"] = applied_bind_product
    if applied_finish_removal is not None:
        proposed_card["finishRemoval"] = applied_finish_removal
    if applied_unpriced_real is not None:
        proposed_card["unpricedRealFinish"] = applied_unpriced_real
    if unpriced_serialized_slots:
        proposed_card["unpricedSerialized"] = sorted(unpriced_serialized_slots)
    if unpriced_single_finish is not None:
        proposed_card["unpricedSingleFinishSKU"] = unpriced_single_finish
    if sibling_foil is not None:
        proposed_card["foilSiblingProductID"] = sibling_foil["productId"]
        proposed_card["foilSiblingTitle"] = sibling_foil["name"]
        proposed_card["foilSiblingLanes"] = market.lanes_for(sibling_foil["productId"])
    if derived_entry is not None:
        proposed_card["derivedRule"] = derived_entry["rule"]
    return proposed_card, open_rows


def partition_unreleased_rows(rows, printings, directory, as_of):
    """Defer physical-card exceptions until release without changing certification."""
    future = {}
    for printing in printings:
        if not (released_at := printing.get("released_at")):
            continue
        release = date.fromisoformat(released_at)
        if release <= as_of:
            continue
        token = (directory[printing["set"].lower()].get("set_type") == "token"
                 or printing.get("layout") in {"token", "double_faced_token", "emblem", "double_faced_emblem"}
                 or printing.get("type_line", "").startswith("Token"))
        future[printing["id"]] = (released_at, token)

    open_rows, deferred, protected = [], [], []
    for entry in rows:
        if entry["identity"] not in future:
            open_rows.append(entry)
            continue
        released_at, token = future[entry["identity"]]
        observation = {**entry, "evidence": {**entry["evidence"], "releasedAt": released_at}}
        if token or entry["reason"] == "vendorHold":
            open_rows.append(entry)
            protected.append(observation)
        else:
            deferred.append(observation)
    return open_rows, deferred, protected


def assess_all(
    scryfall_dir: Path,
    tcgcsv_dir: Path,
    *,
    root: Path = ROOT,
    review_policy_path: Path | None = None,
    reviewed_numbers_path: Path | None = None,
    lane_overrides_path: Path | None = None,
    research_overrides_path: Path | tuple[Path, ...] | list[Path] | None = None,
    seed_dir: Path | None = None,
    protected: dict | None = None,
    as_of: date | None = None,
) -> dict:
    """Assess every in-scope English paper Magic set offline against TCGCSV products & prices."""
    receipt = capture_receipt(scryfall_dir)
    market = MagicTCGCSVMarket(tcgcsv_dir)
    protected = protected or load_protected_tables(root)
    policy_path = review_policy_path or (root / DEFAULT_REVIEW_POLICY)
    policy = read_json(policy_path) if policy_path.is_file() else {}
    exclusions = {entry["identity"]: entry for entry in policy.get("exclusions", [])}
    card_exclusions = {entry["identity"]: entry for entry in policy.get("cardExclusions", [])}
    group_reviews = {
        entry["identity"]: entry
        for entry in policy.get("groups", [])
        if market.groups.get(entry["group"]["id"], {}).get("name") == entry["group"]["name"]
    }
    rn_path = reviewed_numbers_path or (root / DEFAULT_REVIEWED_NUMBERS)
    reviewed_nums = reviewed_pairs(rn_path) if rn_path.is_file() else {}
    lo_path = lane_overrides_path or (root / DEFAULT_LANE_OVERRIDES)
    lane_overrides = load_lane_overrides(lo_path)
    ro_paths = (
        research_overrides_path
        if research_overrides_path is not None
        else [root / p for p in DEFAULT_RESEARCH_OVERRIDES]
    )
    research_overrides = load_research_overrides(ro_paths)

    seed_flags = load_seed_set_flags(seed_dir or (root / DEFAULT_SEED))
    directory = {record["code"].lower(): record for record in directory_rows(scryfall_dir / "sets.json", "set")}
    visible_groups = {name_key(record["name"]) for record in market.groups.values()}

    excluded = Counter()
    cards_by_set: dict[str, dict[str, dict]] = defaultdict(dict)
    rows_by_set: dict[str, list[dict]] = defaultdict(list)
    witnesses: dict[str, set[int]] = defaultdict(set)
    inferred_groups_by_set: dict[str, set[int]] = defaultdict(set)
    flags_by_set: dict[str, dict] = {}

    in_scope_printings: list[dict] = []
    for printing in bulk_rows(scryfall_dir):
        if reason := scope_exclusion(printing) or reviewed_card_exclusion(printing, card_exclusions):
            excluded[reason] += 1
            continue
        code = printing["set"].lower()
        descriptor = directory[code]
        exclusion = exclusions.get(descriptor["id"])
        if exclusion and (code, descriptor["name"]) == (exclusion["printed"], exclusion["name"]):
            excluded[exclusion["type"]] += 1
            continue
        in_scope_printings.append(printing)

    shared_twins = find_shared_product_twins(in_scope_printings, market)
    unlinked_star_twins = find_unlinked_star_twins(
        in_scope_printings, market, set(protected["vendorHolds"])
    )
    for star_id, twin_info in unlinked_star_twins.items():
        shared_twins.add(star_id)
        shared_twins.add(twin_info["basePrinting"])
    unlinked_variant_twins = find_unlinked_variant_twins(
        in_scope_printings, market, set(protected["vendorHolds"]), set(unlinked_star_twins)
    )
    meld_back_faces = find_meld_result_back_faces(in_scope_printings)

    for printing in in_scope_printings:
        code = printing["set"].lower()
        descriptor = directory[code]
        flags = seed_flags.get(code) or _policy_flags_for_set(descriptor)
        flags_by_set[code] = flags
        card_id = printing["id"].lower()
        proposed_card, card_rows = evaluate_printing(
            printing,
            descriptor,
            market,
            protected,
            reviewed_nums,
            group_reviews.get(descriptor["id"]),
            flags,
            is_shared_twin=card_id in shared_twins,
            lane_override=lane_overrides.get(card_id),
            research_override=research_overrides.get(card_id),
            inherited_twin=unlinked_star_twins.get(card_id),
            inherited_variant=unlinked_variant_twins.get(card_id),
            meld_back_face=meld_back_faces.get(card_id),
        )
        if proposed_card.get("witnessProductID") is not None:
            witnesses[code].add(proposed_card["witnessProductID"])
        inferred_groups_by_set[code].update(proposed_card.get("resolvedGroupIDs", ()))
        cards_by_set[code][printing["id"].lower()] = proposed_card
        rows_by_set[code].extend(card_rows)

    all_rows: list[dict] = []
    statuses: dict[str, str] = {}
    blocked_by_guard: dict[str, str] = {}

    for code in sorted(cards_by_set):
        descriptor = directory[code]
        flags = flags_by_set[code]
        tier = set_tier(flags)
        set_rows = list(rows_by_set[code])
        has_direct_group = (
            descriptor.get("tcgplayer_id") in market.groups
            or name_key(descriptor["name"]) in visible_groups
            or len(witnesses[code]) >= 2
        )
        inferred_groups = sorted(inferred_groups_by_set[code])
        if not has_direct_group and not inferred_groups:
            set_rows.append(
                catalog_exceptions.row(
                    "magic",
                    code,
                    f"set:{code}",
                    "noMarketplaceGroup",
                    "Deferred pending a reviewed TCGplayer group match.",
                    {
                        "browseEnabled": flags["browseEnabled"],
                        "scanEnabled": flags["scanEnabled"],
                        "tier": tier,
                        "name": descriptor["name"],
                        "collectorNumber": "",
                        "openSlot": "set",
                        "extraMarketLane": "",
                        "blocker": "noMarketplaceGroup",
                        "candidates": [],
                        "scryfallFacts": {"finishes": [], "promo_types": [], "frame_effects": []},
                        "hint": _hint_for_reason("noMarketplaceGroup"),
                    },
                )
            )
        if not set_rows:
            try:
                require_protected_swift_tables(protected, code, cards_by_set[code], market.products)
                statuses[code] = "certifiable"
            except ValueError as error:
                statuses[code] = "blockedByProtectedTable"
                blocked_by_guard[code] = str(error)
                set_rows.append(
                    catalog_exceptions.row(
                        "magic",
                        code,
                        f"set:{code}",
                        "protectedTableConflict",
                        str(error),
                        {
                            "browseEnabled": flags["browseEnabled"],
                            "scanEnabled": flags["scanEnabled"],
                            "tier": tier,
                            "name": descriptor["name"],
                            "collectorNumber": "",
                            "openSlot": "set",
                            "extraMarketLane": "",
                            "blocker": "protectedTableConflict",
                            "candidates": [],
                            "scryfallFacts": {"finishes": [], "promo_types": [], "frame_effects": []},
                            "hint": "Resolve conflict with protected Swift tables before certifying.",
                        },
                    )
                )
        else:
            statuses[code] = "pending"
        all_rows.extend(set_rows)

    as_of = as_of or datetime.now(timezone.utc).date()
    all_rows, unreleased, protected_future = partition_unreleased_rows(
        all_rows, in_scope_printings, directory, as_of
    )
    tier_breakdown: dict[str, Counter] = {
        "scanEnabled": Counter(),
        "browseEnabled": Counter(),
        "other": Counter(),
    }
    sets_by_tier = Counter(set_tier(flags_by_set[code]) for code in cards_by_set)
    certifiable_by_tier = Counter(
        set_tier(flags_by_set[code]) for code, st in statuses.items() if st == "certifiable"
    )
    for item in all_rows:
        tier = item["evidence"].get("tier", "other")
        tier_breakdown[tier][item["reason"]] += 1

    return {
        "source": {
            "scryfallUpdatedAt": receipt["updated_at"],
            "tcgcsvBuild": market.build,
            "tcgcsvGroups": len(market.groups),
            "tcgcsvProducts": len(market.products),
            "outOfScopeCounts": dict(excluded),
            "totalInScopeSets": len(cards_by_set),
            "certifiableSets": sorted(c for c, s in statuses.items() if s == "certifiable"),
            "blockedByProtectedTable": blocked_by_guard,
            "openCountAsOf": as_of.isoformat(),
            "unreleasedRows": unreleased,
            "unreleasedProtectedRows": protected_future,
        },
        "statuses": statuses,
        "flagsBySet": flags_by_set,
        "cardsBySet": dict(cards_by_set),
        "rows": all_rows,
        "setsByTier": dict(sets_by_tier),
        "certifiableByTier": dict(certifiable_by_tier),
        "tierBreakdown": {k: dict(v.most_common()) for k, v in tier_breakdown.items()},
        "inferredGroupsBySet": {code: sorted(gids) for code, gids in inferred_groups_by_set.items() if gids},
        "marketProducts": market.products,
        "protected": protected,
    }


def build_set_report(code: str, assessment: dict, revision: str) -> dict:
    cards = assessment["cardsBySet"][code]
    flags = assessment["flagsBySet"][code]
    inferred_groups = assessment.get("inferredGroupsBySet", {}).get(code)
    report_doc = {
        "version": REPORT_VERSION,
        "game": "magic",
        "setCode": code,
        "revision": revision,
        "browseEnabled": flags["browseEnabled"],
        "scanEnabled": flags["scanEnabled"],
        "tier": set_tier(flags),
        "scryfallUpdatedAt": assessment["source"]["scryfallUpdatedAt"],
        "tcgcsvBuild": assessment["source"]["tcgcsvBuild"],
        "cardCount": len(cards),
        "verdict": "agree",
        "cards": {
            card_id: {
                "name": entry["name"],
                "collectorNumber": entry["collectorNumber"],
                "finishes": entry["finishes"],
                "treatments": entry["treatments"],
                "qualifiers": entry["qualifiers"],
                "ordinaryProductID": entry["ordinaryProductID"],
                "etchedProductID": entry["etchedProductID"],
                "ordinaryLanes": entry["ordinaryLanes"],
                "etchedLanes": entry["etchedLanes"],
                **({"sharedProductTwin": True} if entry.get("sharedProductTwin") else {}),
                **(
                    {
                        "inheritedTwinProductID": entry["inheritedTwinProductID"],
                        "inheritedTwinBase": entry["inheritedTwinBase"],
                    }
                    if entry.get("inheritedTwinProductID") is not None
                    else {}
                ),
                **(
                    {"unlinkedVariantTwin": entry["unlinkedVariantTwin"]}
                    if entry.get("unlinkedVariantTwin") is not None
                    else {}
                ),
                **(
                    {"meldResultBackFace": entry["meldResultBackFace"]}
                    if entry.get("meldResultBackFace") is not None
                    else {}
                ),
                **(
                    {"laneOverride": entry["laneOverride"]}
                    if entry.get("laneOverride") is not None
                    else {}
                ),
                **(
                    {"boundProduct": entry["boundProduct"]}
                    if entry.get("boundProduct") is not None
                    else {}
                ),
                **(
                    {"finishRemoval": entry["finishRemoval"]}
                    if entry.get("finishRemoval") is not None
                    else {}
                ),
                **(
                    {"unpricedRealFinish": entry["unpricedRealFinish"]}
                    if entry.get("unpricedRealFinish") is not None
                    else {}
                ),
                **(
                    {"unpricedSerialized": entry["unpricedSerialized"]}
                    if entry.get("unpricedSerialized")
                    else {}
                ),
                **(
                    {"unpricedSingleFinishSKU": entry["unpricedSingleFinishSKU"]}
                    if entry.get("unpricedSingleFinishSKU") is not None
                    else {}
                ),
                **(
                    {
                        "foilSiblingProductID": entry["foilSiblingProductID"],
                        "foilSiblingTitle": entry["foilSiblingTitle"],
                        "foilSiblingLanes": entry["foilSiblingLanes"],
                    }
                    if entry.get("foilSiblingProductID") is not None
                    else {}
                ),
            }
            for card_id, entry in sorted(cards.items())
        },
    }
    if inferred_groups:
        report_doc["resolvedGroupIDs"] = inferred_groups
    return report_doc


def certify_all(
    scryfall_dir: Path,
    tcgcsv_dir: Path,
    ledger_path: Path,
    revision: str,
    *,
    root: Path = ROOT,
    certificates_path: Path | None = None,
    captures_dir: Path | None = None,
    csv_path: Path | None = None,
) -> dict:
    result = assess_all(scryfall_dir, tcgcsv_dir, root=root)
    cert_path = certificates_path or (root / DEFAULT_CERTIFICATES)
    cap_dir = captures_dir or (root / DEFAULT_CAPTURES_DIR)
    coverage = read_json(cert_path) if cert_path.is_file() else {"schemaVersion": 1, "game": "magic", "sets": {}}
    before = sorted(coverage["sets"])
    newly_certified = []
    for code in result["source"]["certifiableSets"]:
        require_protected_swift_tables(
            result["protected"], code, result["cardsBySet"][code], result["marketProducts"]
        )
        report_doc = build_set_report(code, result, revision)
        report_file = cap_dir / code / revision / "report.json"
        write_json(report_file, report_doc)
        coverage["sets"][code] = {
            "revision": revision,
            "cardCount": report_doc["cardCount"],
            "scryfallUpdatedAt": report_doc["scryfallUpdatedAt"],
            "tcgcsvBuild": report_doc["tcgcsvBuild"],
            "evidence": str(report_file.relative_to(root)) if report_file.is_relative_to(root) else str(report_file),
            "cards": {cid: entry["finishes"] for cid, entry in sorted(report_doc["cards"].items())},
        }
        newly_certified.append(code)
    write_json(cert_path, coverage)
    document = catalog_exceptions.write_ledger(ledger_path, result["rows"], source=result["source"])
    if csv_path is not None:
        csv_rows = [entry for row in result["rows"] for entry in _row_to_csv_entries(row)]
        write_csv(csv_path, csv_rows)
    return {
        "before": before,
        "after": sorted(coverage["sets"]),
        "newlyCertified": newly_certified,
        "summary": document["summary"],
        "result": result,
    }


def replay_reports(reports_dir: Path, *, root: Path = ROOT) -> dict:
    """Deterministically replay retained per-set report.json files against protected Swift tables."""
    protected = load_protected_tables(root)
    replayed_sets: dict[str, dict] = {}
    for report_file in sorted(reports_dir.rglob("report.json")):
        doc = read_json(report_file)
        if doc.get("version") != REPORT_VERSION or doc.get("game") != "magic":
            raise ValueError(f"Unsupported Magic report: {report_file}")
        code = doc["setCode"].lower()
        cards = doc.get("cards") or {}
        if not cards or len(cards) != doc.get("cardCount"):
            raise ValueError(f"Incomplete Magic report card list: {report_file}")
        # Re-verify protected Swift table invariants that do not require raw capture products.
        for card_id in sorted(cards):
            if card_id.lower() in protected["vendorHolds"]:
                raise ValueError(f"Replay failed for {code}: {card_id} is in MagicVendorHolds")
        for card_id, entry in sorted(protected["treatmentBySet"].get(code, {}).items()):
            proposed = cards.get(card_id)
            if proposed is None:
                continue
            finishes = {f.lower() for f in proposed.get("finishes", [])}
            for tid in entry["treatments"]:
                if (card_id, tid) in protected.get("suppressedTreatments", {}):
                    continue
                req = required_finishes_for_treatment(tid, protected["modelledSet"])
                if req and finishes.isdisjoint(req):
                    raise ValueError(
                        f"Replay failed for {code}: {card_id} treatment {tid!r} requires {sorted(req)}"
                    )
            for key, value in sorted((entry.get("qualifiers") or {}).items()):
                if (proposed.get("qualifiers") or {}).get(key) != value:
                    raise ValueError(
                        f"Replay failed for {code}: {card_id} missing qualifier {key}={value!r}"
                    )
        replayed_sets[code] = {
            "revision": doc["revision"],
            "cardCount": len(cards),
            "verdict": doc["verdict"],
            "tcgcsvBuild": doc["tcgcsvBuild"],
            "scryfallUpdatedAt": doc["scryfallUpdatedAt"],
        }
    return {"schemaVersion": 1, "game": "magic", "sets": replayed_sets}


def _load_seed_printings_for_ids(seed_dir: Path, target_ids: set[str]) -> dict[str, dict]:
    """Read Scryfall facts for specific card UUIDs from the bundled MagicCatalogV2Seed."""
    manifest_path = seed_dir / "manifest.json"
    if not manifest_path.exists():
        return {}
    env = read_json(manifest_path)
    payload = env.get("payload", env)
    manifest = json.loads(base64.b64decode(payload)) if isinstance(payload, str) else payload
    found: dict[str, dict] = {}
    remaining = set(target_ids)
    for shard in manifest.get("shards", []):
        if not shard["id"].startswith("set:") or not remaining:
            continue
        raw = (seed_dir / (shard["path"] + ".deflate")).read_bytes()
        rows = json.loads(zlib.decompress(raw, -zlib.MAX_WBITS))
        for printing in rows:
            pid = printing["id"].lower()
            if pid in remaining:
                found[pid] = printing
                remaining.remove(pid)
    return found


def export_vendor_holds_csv(
    output_path: Path,
    *,
    root: Path = ROOT,
    ledger_path: Path | None = None,
    reviewed_numbers_path: Path | None = None,
    seed_dir: Path | None = None,
) -> list[dict]:
    """Export currently held `marketplaceProductDisagrees` rows enriched with Scryfall facts."""
    lp = ledger_path or (root / DEFAULT_LEDGER)
    rnp = reviewed_numbers_path or (root / DEFAULT_REVIEWED_NUMBERS)
    sd = seed_dir or (root / DEFAULT_SEED)
    rows = catalog_exceptions.read_ledger(lp)
    reviewed = reviewed_pairs(rnp) if rnp.is_file() else {}
    seed_flags = load_seed_set_flags(sd)

    held_rows: list[tuple[dict, list[dict]]] = []
    target_ids: set[str] = set()
    for entry in rows:
        if entry["game"] != "magic" or entry["reason"] != "marketplaceProductDisagrees":
            continue
        ev = entry.get("evidence") or {}
        held_products = []
        for product in ev.get("products") or []:
            pid = product.get("productID")
            rev = reviewed.get((entry["identity"], pid))
            is_released = (
                rev is not None
                and "issue" not in product
                and (
                    product.get("differentName") is False
                    or rev.get("allowReviewedNameConvention") is True
                )
                and product.get("vendorName") == rev["vendorName"]
                and product.get("vendorNumbers") == rev["vendorNumbers"]
            )
            if not is_released:
                held_products.append(product)
        if held_products:
            held_rows.append((entry, held_products))
            target_ids.add(entry["identity"].lower())

    printings = _load_seed_printings_for_ids(sd, target_ids)
    csv_rows: list[dict] = []
    for entry, held_products in sorted(held_rows, key=lambda pair: (pair[0]["set"], pair[0]["identity"])):
        card_id = entry["identity"].lower()
        set_code = entry["set"].lower()
        ev = entry.get("evidence") or {}
        printing = printings.get(card_id) or {}
        flags = seed_flags.get(set_code) or {"browseEnabled": False, "scanEnabled": False}
        candidates = []
        reasons = []
        for p in held_products:
            if p.get("issue") == "absentFromCapture":
                candidates.append({
                    "productId": p["productID"],
                    "groupId": None,
                    "title": None,
                    "vendorNumbers": [],
                    "lanes": [],
                    "issue": "absentFromCapture",
                })
                reasons.append("absentFromCapture")
            else:
                candidates.append({
                    "productId": p["productID"],
                    "groupId": p.get("vendorGroupID"),
                    "title": p.get("vendorName"),
                    "vendorNumbers": p.get("vendorNumbers", []),
                    "lanes": [],
                })
                parts = []
                if p.get("differentNumber"):
                    parts.append("differentNumber")
                if p.get("differentName"):
                    parts.append("differentName")
                if p.get("differentGroup"):
                    parts.append("differentGroup")
                reasons.append("+".join(parts) or "vendorHold")
        facts = {
            "finishes": list(printing.get("finishes") or []),
            "promo_types": list(printing.get("promo_types") or []),
            "frame_effects": list(printing.get("frame_effects") or []),
        }
        csv_rows.append({
            "cardID": card_id,
            "name": ev.get("sourceName", ""),
            "collectorNumber": ev.get("sourceNumber", printing.get("collector_number", "")),
            "setCode": set_code,
            "browseEnabled": str(bool(flags["browseEnabled"])).lower(),
            "scanEnabled": str(bool(flags["scanEnabled"])).lower(),
            "openSlot": "vendorHold",
            "extraMarketLane": "",
            "blocker": ";".join(reasons),
            "certifierReason": "marketplaceProductDisagrees",
            "candidates": json.dumps(candidates, sort_keys=True, ensure_ascii=False),
            "scryfallFacts": json.dumps(facts, sort_keys=True, ensure_ascii=False),
            "hint": "Confirm whether Scryfall's tcgplayer_id is this exact physical printing (vendorNumberAccepted) or a wrong card (vendorMismatch).",
        })
    write_csv(output_path, csv_rows)
    return csv_rows


def _print_summary(result: dict) -> None:
    src = result["source"]
    print(
        f"Magic baseline: {src['totalInScopeSets']} in-scope sets "
        f"({len(src['certifiableSets'])} certifiable, {len(src['blockedByProtectedTable'])} blocked by protected tables)"
    )
    print(f"Sets by tier: {result['setsByTier']} | Certifiable by tier: {result['certifiableByTier']}")
    print(f"Out-of-scope dropped: {src['outOfScopeCounts']}")
    summary = catalog_exceptions.summarize(result["rows"])
    print(f"Total open rows: {summary['total']}")
    for reason, count in summary["byReason"].get("magic", {}).items():
        print(f"  {count:6d}  {reason}")
    for tier in ("scanEnabled", "browseEnabled", "other"):
        print(f"Tier [{tier}]:")
        for reason, count in result["tierBreakdown"][tier].items():
            print(f"  {count:6d}  {reason}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)

    exp = commands.add_parser("export-vendor-holds", help="Export currently held marketplaceProductDisagrees rows")
    exp.add_argument("--output", type=Path, required=True)
    exp.add_argument("--ledger", type=Path, default=None)

    for name in ("report-all", "certify-all"):
        cmd = commands.add_parser(name)
        cmd.add_argument("--scryfall", type=Path, required=True, help="Retained Scryfall bulk capture directory")
        cmd.add_argument("--tcgcsv", type=Path, required=True, help="Completed TCGCSV category 1 capture (or root)")
        cmd.add_argument("--ledger", type=Path, required=True, help="Reason-coded ledger output path")
        cmd.add_argument("--csv", type=Path, default=None, help="Optional research CSV export path")
        if name == "report-all":
            cmd.add_argument("--as-of", type=date.fromisoformat, help="UTC date for replaying the open count")
        if name == "certify-all":
            cmd.add_argument("--revision", required=True, help="Revision name for new certificates")
            cmd.add_argument("--certificates", type=Path, default=None)
            cmd.add_argument("--captures-dir", type=Path, default=None)

    rep = commands.add_parser("replay", help="Deterministically replay retained per-set report.json files")
    rep.add_argument("--reports", type=Path, required=True)
    rep.add_argument("--output", type=Path, required=True)

    args = parser.parse_args(argv)
    try:
        if args.command == "export-vendor-holds":
            rows = export_vendor_holds_csv(args.output, ledger_path=args.ledger)
            print(f"Exported {len(rows)} held vendor-disagreement row(s) to {args.output}")
        elif args.command == "report-all":
            result = assess_all(args.scryfall, args.tcgcsv, as_of=args.as_of)
            catalog_exceptions.write_ledger(args.ledger, result["rows"], source=result["source"])
            if args.csv is not None:
                csv_rows = [entry for row in result["rows"] for entry in _row_to_csv_entries(row)]
                write_csv(args.csv, csv_rows)
                print(f"Wrote {len(csv_rows)} CSV row(s) to {args.csv}")
            _print_summary(result)
            print(args.ledger)
        elif args.command == "certify-all":
            out = certify_all(
                args.scryfall,
                args.tcgcsv,
                args.ledger,
                args.revision,
                certificates_path=args.certificates,
                captures_dir=args.captures_dir,
                csv_path=args.csv,
            )
            print(f"Certified sets: {len(out['before'])} -> {len(out['after'])} (+{len(out['newlyCertified'])})")
            _print_summary(out["result"])
        else:
            replayed = replay_reports(args.reports)
            write_json(args.output, replayed)
            print(f"Replayed {len(replayed['sets'])} Magic report(s)")
    except (KeyError, OSError, TypeError, ValueError) as error:
        print(f"Magic finish certifier: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
