#!/usr/bin/env python3
"""Prepare scoped daily price feeds, or preserve them during a catalog deploy.

This is a static snapshot publisher, not a query API. Only reviewed product IDs
and lanes from the app's bundled catalogs are exported. Recent captures are
reused for an unchanged upstream build; a failed/mixed capture never replaces the site.
"""
from __future__ import annotations

import argparse
import base64
from datetime import datetime, timezone
import gzip
import hashlib
from http.client import IncompleteRead
import json
import math
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.error import HTTPError, URLError
from urllib.request import HTTPRedirectHandler, Request, build_opener

NAMESPACE = "market-prices/v1"
MAX_FILE_BYTES = 8 * 1024 * 1024
MAX_SITE_BYTES = 500 * 1024 * 1024
# Leave two scheduled six-hour opportunities before clients reject a capture.
# Renewing a receipt always requires an actual upstream product/price fetch.
CAPTURE_REUSE_SECONDS = 12 * 60 * 60
MAX_PUBLISH_AGE_SECONDS = 18 * 60 * 60
ORIGIN = "https://scanstash-catalog-prod.web.app"
R2_ORIGIN = "https://catalog-staging.scan-stash.com"
FEED_PATH = re.compile(r"tcgplayer/(2|3|68|71)/[1-9][0-9]*/(products|prices)\Z")
CATALOG_NAMESPACES = {"one-piece": (68, "one-piece/v1"), "yugioh": (2, "yugioh/v1")}
SCOPE_FILE = "market-price-scope.json"
MAX_SCOPE_BYTES = 4 * 1024 * 1024
POKEMON_RELEASE_MAX_BYTES = 512 * 1024
POKEMON_SNAPSHOT_MAX_BYTES = 24 * 1024 * 1024
POKEMON_KEY_CONFIG = "Config/PokemonCatalogProduction.xcconfig"
POKEMON_PRINT_RUNS = {"firstEdition", "shadowless", "unlimited"}
YUGIOH_LANES = {"yugioh1stEdition": "1st Edition", "yugiohUnlimited": "Unlimited", "yugiohLimited": "Limited"}
POKEMON_LANES = {
    "Normal",
    "Holofoil",
    "Reverse Holofoil",
    "1st Edition",
    "Unlimited",
    "1st Edition Holofoil",
    "Unlimited Holofoil",
}


def packed(value):
    return (json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False) + "\n").encode()


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def scope_group_rows(groups):
    return [[group, [[product, sorted(lanes)] for product, lanes in sorted(products.items())]]
            for group, products in sorted(groups.items())]


def instant(value):
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError("A timezone is required")
    return parsed


def stamp():
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


class NoRedirects(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def read_http(url, maximum=MAX_FILE_BYTES, absent_ok=False):
    request = Request(url, headers={"User-Agent": "ScanStashPricePublisher/1.0",
                                    "Accept": "application/json,text/plain", "Accept-Encoding": "gzip"})
    for attempt in range(3):
        try:
            with build_opener(NoRedirects()).open(request, timeout=45) as response:
                encoding = response.headers.get("Content-Encoding", "identity").strip().lower()
                if encoding == "gzip":
                    with gzip.GzipFile(fileobj=response) as decoded:
                        raw = decoded.read(maximum + 1)
                elif encoding == "identity":
                    raw = response.read(maximum + 1)
                else:
                    raise ValueError(f"Unsupported feed content encoding: {encoding}")
            if len(raw) > maximum:
                raise ValueError("Response exceeds the byte limit")
            return raw
        except HTTPError as error:
            if absent_ok and error.code == 404:
                return None
            if error.code not in (429, 500, 502, 503, 504) or attempt == 2:
                raise
        except (URLError, TimeoutError, ConnectionError, IncompleteRead):
            if attempt == 2:
                raise
        print(f"Retrying price feed read ({attempt + 1}/2): {url}", file=sys.stderr, flush=True)
        time.sleep(2 ** attempt)


def envelope_payload(envelope):
    encoded = envelope["payload"]
    return json.loads(base64.b64decode(encoded + "=" * (-len(encoded) % 4), altchars=b"-_", validate=True))


def one_piece_rows(release):
    for printing in release["registry"]["printings"]:
        if printing["status"] != "verified" or printing["language"] != "en":
            continue
        for market in printing.get("marketMappings") or []:
            if (market["status"] == "exact" and market["provider"] == "tcgplayer"
                    and market["market"] == "us" and market["currency"] == "USD"
                    and market["condition"] == "aggregate"):
                yield int(market["qualifiers"]["groupID"]), int(market["productID"]), market["providerVariantID"]


def yugioh_rows(catalog):
    for printing in catalog["printings"] + catalog.get("referencePrintings", []):
        if "p" in printing:
            for edition in printing["e"]:
                yield printing.get("pg", printing["g"]), printing["p"], YUGIOH_LANES[edition]


def catalog_scope(repo, site, game):
    """Project an already verified staged catalog, or its bundled baseline."""
    _, namespace = CATALOG_NAMESPACES[game]
    pointer = site / namespace / "current.json"
    if pointer.is_file():
        pointer_bytes = pointer.read_bytes()
        envelope = json.loads(pointer_bytes)
        manifest = envelope_payload(envelope)
        revision = manifest["revision"]
        if type(revision) is not int or revision < 1:
            raise ValueError("Invalid price scope catalog revision")
    else:
        pointer_bytes, revision = None, None
    if game == "one-piece":
        catalog_bytes = pointer_bytes if pointer_bytes is not None else (
            repo / "TradingCardScanner/OnePieceCatalogSeed/one-piece-catalog-release.json").read_bytes()
        catalog = manifest if pointer_bytes is not None else envelope_payload(json.loads(catalog_bytes))
        if catalog["catalogKind"] != "one-piece":
            raise ValueError("Invalid One Piece scope catalog")
        rows = one_piece_rows(catalog)
    else:
        if pointer_bytes is not None:
            if manifest["status"] != "approved":
                raise ValueError("Yu-Gi-Oh price scope requires an approved release")
            catalog_bytes = base64.b64decode(envelope["catalog"], validate=True)
            if digest(catalog_bytes) != manifest["sha256"]:
                raise ValueError("Yu-Gi-Oh price scope catalog digest mismatch")
        else:
            catalog_bytes = (repo / "TradingCardScanner/YuGiOhCatalogSeed/catalog.json").read_bytes()
        rows = yugioh_rows(json.loads(catalog_bytes))
    groups = {}
    for group, product, lane in rows:
        groups.setdefault(group, {}).setdefault(product, set()).add(lane)
    document = {"schemaVersion": 1, "game": game, "revision": revision, "catalogSHA256": digest(catalog_bytes),
                "pointerSHA256": digest(pointer_bytes) if pointer_bytes is not None else None,
                "groups": scope_group_rows(groups)}
    return packed(document)


def _parse_scope_groups(raw_groups, allowed_lanes, *, max_groups=900):
    if not isinstance(raw_groups, list):
        raise ValueError("Invalid market price scope groups")
    scope = {}
    for entry in raw_groups:
        if not isinstance(entry, (list, tuple)) or len(entry) != 2:
            raise ValueError("Invalid market price scope group")
        group, products = entry
        if type(group) is not int or group < 1 or group in scope or not isinstance(products, list) or not products:
            raise ValueError("Invalid market price scope group")
        scope[group] = {}
        for item in products:
            if not isinstance(item, (list, tuple)) or len(item) != 2:
                raise ValueError("Invalid market price scope product or lane")
            product, lanes = item
            if (type(product) is not int or product < 1 or product in scope[group]
                    or not isinstance(lanes, list) or not lanes
                    or any(not isinstance(lane, str) for lane in lanes) or len(set(lanes)) != len(lanes)
                    or not set(lanes) <= allowed_lanes):
                raise ValueError("Invalid market price scope product or lane")
            scope[group][product] = set(lanes)
    if len(scope) > max_groups:
        raise ValueError("Invalid market price scope group count")
    return scope


def validate_catalog_scope(raw, game):
    if len(raw) > MAX_SCOPE_BYTES:
        raise ValueError("Market price scope exceeds its byte limit")
    document = json.loads(raw)
    if document["schemaVersion"] != 1 or document["game"] != game:
        raise ValueError("Unsupported market price scope")
    revision, pointer_hash = document["revision"], document["pointerSHA256"]
    if revision is not None and (type(revision) is not int or revision < 1):
        raise ValueError("Invalid price scope catalog revision")
    if (revision is None) != (pointer_hash is None):
        raise ValueError("Incomplete price scope catalog pointer")
    for value in (document["catalogSHA256"], pointer_hash):
        if value is not None and not re.fullmatch(r"[0-9a-f]{64}", value):
            raise ValueError("Invalid market price scope digest")
    if document["catalogSHA256"] is None:
        raise ValueError("Missing market price scope catalog digest")
    allowed = {"Normal", "Foil"} if game == "one-piece" else set(YUGIOH_LANES.values())
    scope = _parse_scope_groups(document["groups"], allowed)
    if not scope and revision is None:
        raise ValueError("Invalid market price scope group count")
    return scope


_ED25519_SPKI_PREFIX = bytes.fromhex("302a300506032b6570032100")
_SHA256_HEX_RE = re.compile(r"[0-9a-f]{64}\Z")


def _decode_base64url(encoded):
    if not isinstance(encoded, str) or not re.fullmatch(r"[A-Za-z0-9_-]+={0,2}", encoded):
        raise ValueError("Invalid base64url encoding in signed Pokémon release")
    padded = encoded + "=" * (-len(encoded) % 4)
    return base64.b64decode(padded, altchars=b"-_", validate=True)


def pokemon_pinned_keys(repo):
    """Parse pinned Curve25519 Ed25519 public keys from PokemonCatalogProduction.xcconfig."""
    config = (Path(repo) / POKEMON_KEY_CONFIG).read_text()
    assignments = [
        line.split("=", 1)[1].strip()
        for line in config.splitlines()
        if line.strip().startswith("POKEMON_CATALOG_PINNED_KEYS") and "=" in line
    ]
    if len(assignments) != 1 or not assignments[0]:
        raise ValueError("Missing POKEMON_CATALOG_PINNED_KEYS configuration")
    keys = {}
    for entry in re.split(r"[;,]", assignments[0]):
        item = entry.strip()
        if not item:
            continue
        if ":" in item:
            key_id, encoded = (part.strip() for part in item.split(":", 1))
        elif "=" in item:
            key_id, encoded = (part.strip() for part in item.split("=", 1))
        else:
            raise ValueError("Malformed Pokémon pinned public key entry")
        if not key_id or key_id in keys:
            raise ValueError("Invalid or duplicate Pokémon pinned key ID")
        raw = _decode_base64url(encoded)
        if len(raw) != 32:
            raise ValueError("Pokémon pinned public key must contain 32 bytes")
        keys[key_id] = raw
    if not keys:
        raise ValueError("No valid Pokémon pinned public keys configured")
    return keys


def _find_openssl_ed25519():
    candidates = [
        "/opt/homebrew/opt/openssl@3/bin/openssl",
        "/opt/homebrew/bin/openssl",
        "/usr/local/opt/openssl@3/bin/openssl",
        "/usr/local/bin/openssl",
    ]
    path_openssl = shutil.which("openssl")
    if path_openssl and path_openssl not in candidates:
        candidates.append(path_openssl)
    for binary in candidates:
        if not binary or not Path(binary).is_file():
            continue
        probe = subprocess.run([binary, "version"], capture_output=True, text=True)
        if probe.returncode == 0 and probe.stdout.strip().startswith("OpenSSL "):
            return binary
    return None


def verify_ed25519(public_key_bytes, message, signature):
    """Verify a raw Ed25519 signature before trusting any signed payload bytes."""
    if len(public_key_bytes) != 32 or len(signature) != 64:
        raise ValueError("Invalid Ed25519 key or signature length")
    try:
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
    except ImportError:
        Ed25519PublicKey = None
    if Ed25519PublicKey is not None:
        try:
            Ed25519PublicKey.from_public_bytes(public_key_bytes).verify(signature, message)
            return
        except Exception as error:
            raise ValueError("Invalid Pokémon release signature") from error
    openssl = _find_openssl_ed25519()
    if openssl is None:
        raise ValueError("OpenSSL 3+ or cryptography is required to verify Ed25519 Pokémon releases")
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        pub_path = root / "pub.der"
        msg_path = root / "payload.bin"
        sig_path = root / "sig.bin"
        pub_path.write_bytes(_ED25519_SPKI_PREFIX + public_key_bytes)
        msg_path.write_bytes(message)
        sig_path.write_bytes(signature)
        result = subprocess.run(
            [openssl, "pkeyutl", "-verify", "-pubin", "-inkey", str(pub_path),
             "-keyform", "DER", "-rawin", "-in", str(msg_path), "-sigfile", str(sig_path)],
            capture_output=True,
            text=True,
        )
    if result.returncode != 0:
        raise ValueError("Invalid Pokémon release signature")


def verify_pokemon_release_envelope(raw_bytes, pinned_keys):
    """Verify Ed25519 signature over raw payload bytes before parsing any payload fields."""
    if not isinstance(raw_bytes, (bytes, bytearray)) or not 0 < len(raw_bytes) <= POKEMON_RELEASE_MAX_BYTES:
        raise ValueError("Pokémon release envelope exceeds byte limit or is empty")
    envelope = json.loads(raw_bytes)
    if not isinstance(envelope, dict) or set(envelope) != {"keyID", "payload", "signature"}:
        raise ValueError("Invalid Pokémon release envelope")
    key_id = envelope["keyID"]
    if not isinstance(key_id, str) or key_id not in pinned_keys:
        raise ValueError(f"Untrusted Pokémon release key ID: {key_id!r}")
    payload_bytes = _decode_base64url(envelope["payload"])
    sig_bytes = _decode_base64url(envelope["signature"])
    verify_ed25519(pinned_keys[key_id], payload_bytes, sig_bytes)
    release = json.loads(payload_bytes)
    if (not isinstance(release, dict)
            or release.get("schemaVersion") != 1
            or release.get("catalogKind") not in (None, "pokemon")
            or type(release.get("revision")) is not int
            or release["revision"] < 1
            or not isinstance(release.get("sets"), list)
            or not release["sets"]):
        raise ValueError("Invalid verified Pokémon catalog release")
    for descriptor in release["sets"]:
        if (not isinstance(descriptor, dict)
                or not isinstance(descriptor.get("providerSetID"), str)
                or not descriptor["providerSetID"].strip()):
            raise ValueError("Invalid Pokémon set descriptor in release")
    return release


def canonical_pokemon_mappings_bytes(mappings):
    """Canonical JSON bytes matching Swift PokemonCatalogMarketMappings.encodeCanonical."""
    return json.dumps(mappings, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False).encode("utf-8")


POKEMON_FOIL_PATTERN_IDS = {
    "pokeBall", "masterBall", "duskBall", "friendBall", "quickBall", "loveBall", "wave", "cosmos", "energy",
}


def pokemon_unqualified_lane_matches(variant_id, lane):
    if variant_id == "normal":
        return lane == "Normal"
    if variant_id in {"holo", "jumbo", "pokemonObject|holo|cosmos|"}:
        return lane == "Holofoil"
    if variant_id in {"reverse", "pokemonObject|reverse||", "pokemonObject|reverse||peelable-ditto",
                      "pokemonObject|reverse|cosmos|"}:
        return lane == "Reverse Holofoil"
    if variant_id in POKEMON_FOIL_PATTERN_IDS:
        return lane in {"Holofoil", "Reverse Holofoil"}
    return lane in {"Normal", "Holofoil"} and re.fullmatch(rf"trickOrTrade[0-9]{{4}}{lane}", variant_id) is not None


def pokemon_mapping_is_compatible(variant_id, print_run, lane):
    if not isinstance(variant_id, str) or not isinstance(lane, str) or lane not in POKEMON_LANES:
        return False
    if print_run is not None and (not isinstance(print_run, str) or print_run not in POKEMON_PRINT_RUNS):
        return False
    if variant_id == "normal":
        if print_run is None:
            return lane == "Normal"
        if print_run == "firstEdition":
            return lane == "1st Edition"
        if print_run in ("unlimited", "shadowless"):
            return lane in ("Unlimited", "Normal")
        return False
    if variant_id == "holo":
        if print_run is None:
            return lane == "Holofoil"
        if print_run == "firstEdition":
            return lane == "1st Edition Holofoil"
        if print_run in ("unlimited", "shadowless"):
            return lane in ("Unlimited Holofoil", "Holofoil")
        return False
    if variant_id == "reverse":
        return print_run in (None, "unlimited") and lane == "Reverse Holofoil"
    if print_run is not None:
        return False
    if variant_id.startswith("pokemonStamp|"):
        parts = variant_id.split("|")
        if len(parts) != 4 or parts[3] not in ("", "unlimited") or not parts[2]:
            return False
        variant_id = parts[1]
    return pokemon_unqualified_lane_matches(variant_id, lane)


def pokemon_mapping_set_id(card_id, valid_set_ids):
    if not isinstance(card_id, str):
        return None
    lower_card = card_id.lower()
    matches = [set_id for set_id in valid_set_ids if lower_card.startswith(set_id + "-") and len(lower_card) > len(set_id) + 1]
    return max(matches, key=len) if matches else None


def validate_pokemon_market_mappings(mappings, *, valid_set_ids, expected_sha256, checklists=None):
    if not isinstance(mappings, list) or not mappings:
        raise ValueError("Pokémon market mappings must be a non-empty list")
    required_keys = {"providerCardID", "variantID", "tcgplayerGroupID", "tcgplayerProductID", "lane"}
    allowed_keys = required_keys | {"printRun"}
    rows = []
    seen_identities = set()
    seen_targets = set()
    normalized_sets = {set_id.lower() for set_id in valid_set_ids}
    checklist_cards = None
    if isinstance(checklists, dict):
        checklist_cards = {
            set_id.lower(): {summary["providerCardID"].lower() for summary in summaries if isinstance(summary, dict) and isinstance(summary.get("providerCardID"), str)}
            for set_id, summaries in checklists.items()
            if isinstance(set_id, str) and isinstance(summaries, list)
        }
    sort_keys = []
    for row in mappings:
        if not isinstance(row, dict) or not required_keys <= set(row) <= allowed_keys:
            raise ValueError("Invalid Pokémon market mapping fields")
        if "printRun" in row and row["printRun"] is None:
            raise ValueError("Pokémon market mapping printRun must be omitted rather than null")
        card_id = row["providerCardID"]
        variant_id = row["variantID"]
        print_run = row.get("printRun")
        group_id = row["tcgplayerGroupID"]
        product_id = row["tcgplayerProductID"]
        lane = row["lane"]
        set_id = pokemon_mapping_set_id(card_id, normalized_sets)
        if (set_id is None
                or not isinstance(variant_id, str) or not variant_id or variant_id.strip() != variant_id
                or (print_run is not None and (not isinstance(print_run, str) or print_run not in POKEMON_PRINT_RUNS))
                or type(group_id) is not int or group_id < 1
                or type(product_id) is not int or product_id < 1
                or not pokemon_mapping_is_compatible(variant_id, print_run, lane)):
            raise ValueError(f"Invalid Pokémon market mapping entry: {row!r}")
        if checklist_cards is not None and card_id.lower() not in checklist_cards.get(set_id, set()):
            raise ValueError(f"Pokémon market mapping references unknown card {card_id!r} in {set_id!r}")
        identity_key = (card_id.lower(), variant_id, print_run or "")
        target_key = (group_id, product_id, lane)
        if identity_key in seen_identities or target_key in seen_targets:
            raise ValueError("Duplicate Pokémon market mapping identity or product/lane")
        seen_identities.add(identity_key)
        seen_targets.add(target_key)
        sort_keys.append((card_id.lower(), variant_id, print_run or "", card_id, group_id, product_id, lane))
        rows.append((group_id, product_id, lane))
    if sort_keys != sorted(sort_keys):
        raise ValueError("Pokémon market mappings must be canonically ordered")
    if digest(canonical_pokemon_mappings_bytes(mappings)) != expected_sha256:
        raise ValueError("Pokémon market mappings SHA-256 digest mismatch")
    return rows


def pokemon_release_groups(release, load_snapshot):
    revision = release["revision"]
    mappings_sha = release.get("marketMappingsSHA256")
    groups = {}
    if mappings_sha is not None:
        if not isinstance(mappings_sha, str) or not _SHA256_HEX_RE.match(mappings_sha):
            raise ValueError("Invalid marketMappingsSHA256 in signed Pokémon release")
        snapshot_bytes = load_snapshot(revision)
        if not isinstance(snapshot_bytes, (bytes, bytearray)) or not 0 < len(snapshot_bytes) <= POKEMON_SNAPSHOT_MAX_BYTES:
            raise ValueError("Missing or oversized Pokémon catalog snapshot")
        snapshot = json.loads(snapshot_bytes)
        if not isinstance(snapshot, dict) or snapshot.get("schemaVersion") != 1:
            raise ValueError("Unsupported Pokémon catalog snapshot")
        valid_set_ids = {item["providerSetID"].lower() for item in release["sets"]}
        rows = validate_pokemon_market_mappings(
            snapshot.get("marketMappings"),
            valid_set_ids=valid_set_ids,
            expected_sha256=mappings_sha,
            checklists=snapshot.get("checklists"),
        )
        for group, product, lane in rows:
            groups.setdefault(group, {}).setdefault(product, set()).add(lane)
    return groups


def extract_pokemon_release_scope(pointer_bytes, *, pinned_keys, load_snapshot):
    release = verify_pokemon_release_envelope(pointer_bytes, pinned_keys)
    groups = pokemon_release_groups(release, load_snapshot)
    document = {
        "schemaVersion": 1,
        "game": "pokemon",
        "revision": release["revision"],
        "pointerSHA256": digest(pointer_bytes),
        "marketMappingsSHA256": release.get("marketMappingsSHA256"),
        "groups": scope_group_rows(groups),
    }
    return packed(document)


def validate_pokemon_scope_file(raw):
    if len(raw) > MAX_SCOPE_BYTES:
        raise ValueError("Pokémon market scope exceeds byte limit")
    doc = json.loads(raw)
    expected_keys = {"schemaVersion", "game", "revision", "pointerSHA256", "marketMappingsSHA256", "groups"}
    if (not isinstance(doc, dict) or set(doc) != expected_keys
            or doc["schemaVersion"] != 1 or doc["game"] != "pokemon"
            or type(doc["revision"]) is not int or doc["revision"] < 1
            or not isinstance(doc["pointerSHA256"], str) or not _SHA256_HEX_RE.match(doc["pointerSHA256"])
            or (doc["marketMappingsSHA256"] is not None
                and (not isinstance(doc["marketMappingsSHA256"], str)
                     or not _SHA256_HEX_RE.match(doc["marketMappingsSHA256"])))):
        raise ValueError("Invalid Pokémon market scope document")
    groups = _parse_scope_groups(doc["groups"], POKEMON_LANES)
    if bool(groups) != (doc["marketMappingsSHA256"] is not None):
        raise ValueError("Inconsistent Pokémon scope groups and mapping digest")
    return groups, doc


def capture_r2_pokemon_scope(repo, output_path, fetch=read_http, *, pinned_keys=None):
    keys = pokemon_pinned_keys(repo) if pinned_keys is None else pinned_keys
    pointer = fetch(f"{R2_ORIGIN}/v1/current.json", POKEMON_RELEASE_MAX_BYTES)
    raw = extract_pokemon_release_scope(
        pointer,
        pinned_keys=keys,
        load_snapshot=lambda revision: fetch(
            f"{R2_ORIGIN}/v1/releases/{revision}/pokemon-catalog-snapshot.json",
            POKEMON_SNAPSHOT_MAX_BYTES,
        ),
    )
    validate_pokemon_scope_file(raw)
    out = Path(output_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(raw)
    return raw


def pokemon_mapping_rows(mapping_text):
    """Extract (groupID, productID, lane) rows from PokemonTCGCSVMapping.swift."""
    for match in re.finditer(r'Entry\(\s*cardID:(?:[^")]|"(?:\\.|[^"\\])*")*\)', mapping_text):
        entry = match.group(0)
        group_match = re.search(r"\bgroupID:\s*(\d+)", entry)
        product_match = re.search(r"\bproductID:\s*(\d+)", entry)
        if not group_match or not product_match:
            raise ValueError("Invalid Pokémon mapping entry")
        lane_match = re.search(r',\s*lane:\s*"([^"]*)"\s*,?\s*\)$', entry)
        lane = lane_match.group(1) if lane_match else "Holofoil"
        if lane not in POKEMON_LANES:
            raise ValueError(f"Invalid Pokémon market lane: {lane}")
        yield int(group_match.group(1)), int(product_match.group(1)), lane


def pokemon_repo_scope(repo):
    """Extract reviewed Category 3 (Pokémon) group -> product -> {lanes} from repo tables."""
    repo = Path(repo)
    scope = {}

    def add(group, product, lane):
        if type(group) is not int or group < 1 or type(product) is not int or product < 1 or not lane:
            raise ValueError("Invalid reviewed Pokémon market mapping")
        scope.setdefault(group, {}).setdefault(product, set()).add(lane)

    mapping = (repo / "TradingCardScanner/Services/PokemonTCGCSVMapping.swift").read_text()
    for group, product, lane in pokemon_mapping_rows(mapping):
        add(group, product, lane)
    battle_decks = json.loads((repo / "publisher/pokemon-battle-deck-finishes.json").read_bytes())
    if battle_decks["schemaVersion"] != 1:
        raise ValueError("Unsupported Pokémon Battle Deck finish catalog")
    for printing in battle_decks["entries"]:
        if (printing["groupID"], printing["printing"]) not in {(1840, "Reverse Holofoil"), (24461, "Holofoil")}:
            raise ValueError("Invalid Pokémon Battle Deck market lane")
        add(printing["groupID"], printing["productID"], printing["printing"])
    deck_normals = json.loads((repo / "publisher/pokemon-deck-exclusive-normals.json").read_bytes())
    if deck_normals["schemaVersion"] != 1:
        raise ValueError("Unsupported Pokémon Deck Exclusives catalog")
    for printing in deck_normals["entries"]:
        if ((printing["groupID"], printing["printing"]) != (1840, "Normal")
                or printing["productID"] in scope.get(1840, {})):
            raise ValueError("Invalid Pokémon Deck Exclusives market lane")
        add(1840, printing["productID"], "Normal")
    m26 = json.loads((repo / "publisher/pokemon-mcdonalds-2026.json").read_bytes())
    cards = m26["cards"]
    if (m26["schemaVersion"] != 1 or m26["groupID"] != 24938 or m26["setCode"] != "M26"
            or len(cards) != 15 or {card["number"] for card in cards} != {f"{n:03d}/015" for n in range(1, 16)}
            or len({card["productID"] for card in cards}) != len(cards)):
        raise ValueError("Invalid Pokémon M26 catalog")
    for card in cards:
        if card["printing"] not in {"Normal", "Holofoil"}:
            raise ValueError("Invalid Pokémon M26 market lane")
        add(m26["groupID"], card["productID"], card["printing"])
    delta_reign = json.loads((repo / "publisher/pokemon-delta-reign-printings.json").read_bytes())
    if delta_reign["schemaVersion"] != 1:
        raise ValueError("Invalid Delta Reign printing catalog")
    for card in delta_reign["cards"]:
        set_id, _ = card["cardID"].rsplit("-", 1)
        for printing in card["printings"]:
            finish = printing["finish"]
            if set_id == "me06" and finish == "normal":
                group, lane = 1840, "Normal"
            elif set_id == "mep" and finish in {"prerelease", "staff", "cosmos", "holo", "pokemonCenter"}:
                group, lane = 24451, "Holofoil"
            else:
                raise ValueError("Invalid Delta Reign market lane")
            product = printing.get("productID")
            if product is None and card["cardID"] == "mep-114" and finish == "staff":
                continue
            add(group, product, lane)
    prize_packs = json.loads((repo / "publisher/pokemon-prize-pack-printings.json").read_bytes())
    if prize_packs["schemaVersion"] != 1 or prize_packs["groupID"] != 22880:
        raise ValueError("Invalid Pokémon Prize Pack printing catalog")
    for entry in prize_packs["entries"]:
        if not entry["variantID"].startswith("pokemonStamp|") or entry["printing"] not in {"Normal", "Holofoil"}:
            raise ValueError("Invalid Pokémon Prize Pack market lane")
        add(prize_packs["groupID"], entry["productID"], entry["printing"])
    return scope


def scope_from_repo(repo, one_piece_envelope=None, *, scopes=None, pokemon_scope=None, pinned_keys=None):
    """Price lookup scope cannot add physical identity or collection authority."""
    repo = Path(repo)
    scope = {}

    def add(category, group, product, lane):
        if type(group) is not int or group < 1 or type(product) is not int or product < 1 or not lane:
            raise ValueError("Invalid reviewed market mapping")
        scope.setdefault((category, group), {}).setdefault(product, set()).add(lane)

    for group, products in pokemon_repo_scope(repo).items():
        for product, lanes in products.items():
            for lane in lanes:
                add(3, group, product, lane)
    if pokemon_scope is None:
        bundled_pointer = repo / "TradingCardScanner/PokemonCatalogRelease/catalog-release.json"
        if bundled_pointer.is_file():
            bundled_snapshot = repo / "TradingCardScanner/PokemonCatalogRelease/pokemon-catalog-snapshot.json"
            keys = pokemon_pinned_keys(repo) if pinned_keys is None else pinned_keys
            pokemon_scope = extract_pokemon_release_scope(
                bundled_pointer.read_bytes(),
                pinned_keys=keys,
                load_snapshot=lambda _rev: bundled_snapshot.read_bytes(),
            )
    if pokemon_scope is not None:
        signed_pokemon, _ = validate_pokemon_scope_file(pokemon_scope)
        for group, products in signed_pokemon.items():
            for product, lanes in products.items():
                for lane in lanes:
                    add(3, group, product, lane)
    lorcana = json.loads((repo / "TradingCardScanner/LorcanaCatalogSeed/market.json").read_bytes())
    for printing in lorcana["physicalPrintings"]:
        if printing["status"] != "verified":
            continue
        for market in printing.get("marketMappings") or []:
            add(71, market["groupID"], market["productID"], market["providerVariantID"])
    if scopes is None:
        production_seed = repo / "TradingCardScanner/OnePieceCatalogSeed/one-piece-catalog-release.json"
        for group, product, lane in one_piece_rows(envelope_payload(json.loads((one_piece_envelope or production_seed).read_bytes()))):
            add(68, group, product, lane)
        yugioh = json.loads((repo / "TradingCardScanner/YuGiOhCatalogSeed/catalog.json").read_bytes())
        for group, product, lane in yugioh_rows(yugioh):
            add(2, group, product, lane)
    else:
        for game, (category, _) in CATALOG_NAMESPACES.items():
            for group, products in validate_catalog_scope(scopes[game], game).items():
                scope[(category, group)] = products
    required_categories = {2, 3, 68, 71} if scopes is None else {3, 71}
    if not required_categories <= {category for category, _ in scope} or len(scope) > 9_990:
        raise ValueError("Unexpected catalog pricing scope")
    return scope


def validate_response(raw, category, group, resource, *, upstream=False):
    doc = json.loads(raw)
    if doc.get("success") is not True or doc.get("errors") != [] or not isinstance(doc.get("results"), list):
        raise ValueError("Failed or malformed provider response")
    rows = doc["results"]
    if "totalItems" in doc and (type(doc["totalItems"]) is not int or doc["totalItems"] != len(rows)):
        raise ValueError("Incomplete provider response")
    if any(key in doc for key in ("next", "nextPage", "hasMore", "continuationToken")):
        raise ValueError("Unexpected pagination")
    seen = set()
    for row in rows:
        product = row.get("productId")
        if type(product) is not int or product < 1:
            raise ValueError("Invalid product ID")
        key = product if resource == "products" else (product, row.get("subTypeName"))
        if key in seen:
            raise ValueError("Duplicate provider product or price lane")
        seen.add(key)
        if resource == "products":
            fields = row.get("extendedData", [] if upstream else None)
            if (type(row.get("categoryId")) is not int or type(row.get("groupId")) is not int
                    or row["categoryId"] != category or row["groupId"] != group
                    or not isinstance(row.get("name"), str) or not row["name"]
                    or not isinstance(fields, list)):
                raise ValueError("Foreign or incomplete product")
            if any(not isinstance(field, dict) or not isinstance(field.get("name"), str)
                   or (field["name"] == "Number" and not isinstance(field.get("value"), str)) for field in fields):
                raise ValueError("Malformed product fields")
        else:
            value = row.get("marketPrice")
            if not isinstance(row.get("subTypeName"), str) or (value is not None and (type(value) not in (int, float) or not math.isfinite(value) or value < 0)):
                raise ValueError("Invalid market price")
    return rows


def prepare(scope, cache, site, fetch=read_http, now=stamp, pause=time.sleep, yugioh_source=None):
    # Reuse recent bodies with their original receipts. Aging captures are
    # fetched again, including when upstream has not published a new build.
    pause(0.1)
    marker = fetch("https://tcgcsv.com/last-updated.txt", 1024).decode().strip()
    if len(marker) > 100 or instant(marker) > instant(now()):
        raise ValueError("Invalid upstream daily build")
    if yugioh_source is not None:
        # The existing daily YGO builder already fetched these exact unfiltered
        # source files. Both surrounding markers must bind them to this build.
        for name in ("source-build-start.txt", "source-build-end.txt"):
            if (yugioh_source / name).read_text().strip() != marker:
                raise ValueError("Retained YGO source is not bound to this daily build")
    root = cache / digest(marker.encode())
    root.mkdir(parents=True, exist_ok=True)
    receipts_path = root / "captures.json"
    receipts = json.loads(receipts_path.read_bytes()) if receipts_path.exists() else {}
    output = {"last-updated.txt": (marker + "\n").encode()}
    missing = []
    for completed, ((category, group), products) in enumerate(sorted(scope.items()), 1):
        for resource in ("products", "prices"):
            path = f"tcgplayer/{category}/{group}/{resource}"
            raw_path = root / f"{category}-{group}-{resource}.json"
            receipt = receipts.get(path)
            if receipt:
                raw = raw_path.read_bytes()
                if digest(raw) != receipt["sha256"]:
                    raise ValueError("Retained source bytes changed")
                age = (instant(now()) - instant(receipt["capturedAt"])).total_seconds()
                if age < 0:
                    raise ValueError("Capture receipt is in the future")
                if age >= CAPTURE_REUSE_SECONDS:
                    receipt = None
            if not receipt:
                retained = yugioh_source / "tcgcsv" / f"{group}-{resource}.json" if category == 2 and yugioh_source is not None else None
                if retained is not None and not retained.is_file():
                    retained = None
                if retained is not None:
                    age = (instant(now()) - datetime.fromtimestamp(retained.stat().st_mtime, timezone.utc)).total_seconds()
                    if not 0 <= age < CAPTURE_REUSE_SECONDS:
                        retained = None
                if retained is not None:
                    raw = retained.read_bytes()
                    captured_at = datetime.fromtimestamp(retained.stat().st_mtime, timezone.utc).replace(microsecond=0).isoformat()
                else:
                    pause(0.1)
                    raw = fetch("https://tcgcsv.com/" + path)
                    captured_at = now()
                validate_response(raw, category, group, resource, upstream=True)
                receipt = {"sha256": digest(raw), "capturedAt": captured_at}
                raw_path.write_bytes(raw)
                receipts[path] = receipt
                temporary = receipts_path.with_suffix(".tmp")
                temporary.write_bytes(packed(receipts))
                temporary.replace(receipts_path)
            if not 0 <= (instant(now()) - instant(receipt["capturedAt"])).total_seconds() < 86400:
                raise ValueError("A stale capture cannot be published as current")
            rows = validate_response(raw, category, group, resource, upstream=True)
            selected = []
            for row in rows:
                product = row["productId"]
                if product not in products:
                    continue
                if resource == "products":
                    selected.append({key: row[key] for key in ("productId", "categoryId", "groupId", "name")} | {
                        "extendedData": [field for field in row.get("extendedData", []) if field["name"] == "Number"]})
                elif row["subTypeName"] in products[product]:
                    selected.append({"productId": product, "subTypeName": row["subTypeName"], "marketPrice": row.get("marketPrice")})
            if resource == "products":
                missing.extend([category, group, product] for product in sorted(set(products) - {row["productId"] for row in selected}))
            doc = {"success": True, "errors": [], "totalItems": len(selected), "results": selected,
                   "sourceBuild": marker, "sourceFetchedAt": receipt["capturedAt"]}
            output[path] = packed(doc)
        if completed % 25 == 0 or completed == len(scope):
            print(f"Prepared {completed}/{len(scope)} scoped groups; not published", flush=True)
    pause(0.1)
    if fetch("https://tcgcsv.com/last-updated.txt", 1024).decode().strip() != marker:
        raise ValueError("Upstream changed during capture; publication refused")
    index = {"schemaVersion": 1, "sourceBuild": marker, "files": [
        {"path": path, "sha256": digest(raw), "byteCount": len(raw)} for path, raw in sorted(output.items())]}
    pokemon_groups = {group: products for (category, group), products in scope.items() if category == 3}
    if pokemon_groups:
        # Commit the scope used for filtering even where upstream has no rows.
        index["pokemonPriceScopeSHA256"] = digest(packed(scope_group_rows(pokemon_groups)))
    # Validate the complete candidate before writing any hosting artifact.
    validate_site(index, output)
    namespace = site / NAMESPACE
    if namespace.exists() and any(namespace.iterdir()):
        raise ValueError("Prepare into an empty price namespace")
    for path, raw in output.items():
        destination = namespace / path
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(raw)
    (namespace / "index.json").write_bytes(packed(index))
    return {"sourceBuild": marker, "groups": len(scope), "products": sum(len(value) for value in scope.values()),
            "missingProducts": missing, "files": len(output), "bytes": sum(map(len, output.values())),
            "indexSHA256": digest(packed(index))}


def validate_site(index, files):
    if index.get("schemaVersion") != 1 or not isinstance(index.get("files"), list) or not 1 <= len(index["files"]) <= 19_981:
        raise ValueError("Invalid price feed index")
    instant(index["sourceBuild"])
    paths = set()
    total = 0
    for entry in index["files"]:
        path = entry["path"]
        if path in paths or not (path == "last-updated.txt" or FEED_PATH.fullmatch(path)):
            raise ValueError("Unsafe or duplicate price feed path")
        paths.add(path)
        size = entry["byteCount"]
        if type(size) is not int or not 0 < size <= MAX_FILE_BYTES:
            raise ValueError("Invalid price feed size")
        total += size
        raw = files[path]
        if len(raw) != size or digest(raw) != entry["sha256"]:
            raise ValueError("Price feed hash/size mismatch")
        if path != "last-updated.txt":
            doc = json.loads(raw)
            category, group, resource = path.split("/")[1:]
            validate_response(raw, int(category), int(group), resource)
            captured = instant(doc["sourceFetchedAt"])
            if doc["sourceBuild"] != index["sourceBuild"] or instant(index["sourceBuild"]) > captured:
                raise ValueError("Mixed price build or invalid receipt")
    if total > MAX_SITE_BYTES or "last-updated.txt" not in paths or files["last-updated.txt"].decode().strip() != index["sourceBuild"]:
        raise ValueError("Invalid price site size/build marker")
    feed_paths = paths - {"last-updated.txt"}
    if not feed_paths:
        raise ValueError("Price feed must contain at least one product/price pair")
    for path in feed_paths:
        peer = path.rsplit("/", 1)[0] + ("/prices" if path.endswith("/products") else "/products")
        if peer not in paths:
            raise ValueError("Incomplete product/price pair")


def read_site(raw, read_file):
    index = json.loads(raw)
    # Preflight paths and declared budgets before network/file reads.
    entries = index.get("files")
    if not isinstance(entries, list) or len(entries) > 19_997:
        raise ValueError("Invalid price feed index")
    files = {}
    total = 0
    for entry in entries:
        path, size = entry["path"], entry["byteCount"]
        if not (path == "last-updated.txt" or FEED_PATH.fullmatch(path)) or type(size) is not int or not 0 < size <= MAX_FILE_BYTES:
            raise ValueError("Unsafe price feed path/size")
        total += size
        if total > MAX_SITE_BYTES or path in files:
            raise ValueError("Oversize or duplicate price feed index")
        files[path] = read_file(path, size)
    validate_site(index, files)
    return files


def restore(site, origin=ORIGIN, fetch=read_http, require_fresh=False, now=stamp, require_present=False):
    if origin not in (ORIGIN, R2_ORIGIN):
        raise ValueError("Unexpected production origin")
    namespace = site / NAMESPACE
    local = namespace / "index.json"
    raw = local.read_bytes() if local.exists() else fetch(origin + "/" + NAMESPACE + "/index.json", 4 * 1024 * 1024, absent_ok=True)
    if raw is None:
        if require_present:
            raise ValueError("Published market-prices/v1/index.json is missing; restore the last feed or stage a validated replacement.")
        return False
    def read_file(path, size):
        if local.exists():
            return (namespace / path).read_bytes()
        return fetch(origin + "/" + NAMESPACE + "/" + path, size)
    files = read_site(raw, read_file)
    if require_fresh:
        for path, body in files.items():
            if path == "last-updated.txt":
                continue
            captured = instant(json.loads(body)["sourceFetchedAt"])
            if not 0 <= (instant(now()) - captured).total_seconds() < MAX_PUBLISH_AGE_SECONDS:
                raise ValueError("Price publication requires recent upstream captures")
    for path, body in files.items():
        destination = namespace / path
        if destination.exists() and destination.read_bytes() != body:
            raise ValueError("Conflicting prepared price feed")
    for path, body in files.items():
        destination = namespace / path
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(body)
    local.write_bytes(raw)
    return True


def check_publication_build(site, fetch=read_http):
    """Reject a prepared job that lost the production slot to a newer build."""
    marker = "last-updated.txt"
    candidate = instant((site / NAMESPACE / marker).read_text().strip())
    active = fetch(f"{ORIGIN}/{NAMESPACE}/{marker}", 1024, absent_ok=True)
    if active is not None and candidate < instant(active.decode().strip()):
        raise ValueError("The prepared price feed is older than the active production build")


def write_catalog_scopes(repo, site, game=None):
    for selected in ([game] if game else CATALOG_NAMESPACES):
        raw = catalog_scope(repo, site, selected)
        validate_catalog_scope(raw, selected)
        target = site / CATALOG_NAMESPACES[selected][1] / SCOPE_FILE
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(raw)


def check_catalog_scopes(site, prepared):
    for game, (_, namespace) in CATALOG_NAMESPACES.items():
        expected = (site / namespace / SCOPE_FILE).read_bytes()
        candidate = (prepared / namespace / SCOPE_FILE).read_bytes()
        if expected != candidate:
            raise ValueError(f"The {game} price scope changed during preparation. Prepare prices again.")


def read_r2_scope(game, namespace, fetch):
    pointer = fetch(f"{R2_ORIGIN}/{namespace}/current.json", 65 * 1024 * 1024, absent_ok=True)
    expected = digest(pointer) if pointer is not None else None
    raw = fetch(f"{R2_ORIGIN}/{namespace}/{SCOPE_FILE}", MAX_SCOPE_BYTES, absent_ok=True)
    if raw is not None:
        validate_catalog_scope(raw, game)
        if json.loads(raw)["pointerSHA256"] == expected:
            return raw

    # A catalog sync can be interrupted between its mutable scope and pointer.
    # Reuse an authenticated scope from the current price build only if it
    # still describes the active catalog revision.
    import market_price_v2 as v2
    active = v2.validate_pointer(fetch(f"{R2_ORIGIN}/{v2.LATEST}", v2.MAX_POINTER_BYTES))
    relative = f"scopes/{game}.json"
    row = next(item for item in active["files"] if item["path"] == relative)
    raw = fetch(f"{R2_ORIGIN}/{v2.V2}/builds/{active['build']}/{relative}", row["byteCount"])
    if v2.entry(relative, raw) != row:
        raise ValueError(f"The immutable R2 {game} scope failed its build checks")
    validate_catalog_scope(raw, game)
    if json.loads(raw)["pointerSHA256"] != expected:
        raise ValueError(f"The R2 {game} scope does not match its active catalog")
    return raw


def capture_r2_scopes(site, fetch=read_http):
    """Use the scopes bound to R2's own active catalogs for primary prices."""
    for game, (_, namespace) in CATALOG_NAMESPACES.items():
        relative = Path(namespace) / SCOPE_FILE
        raw = read_r2_scope(game, namespace, fetch)
        path = site / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(raw)


def confirm_r2_scopes(site, fetch=read_http):
    for game, (_, namespace) in CATALOG_NAMESPACES.items():
        relative = Path(namespace) / SCOPE_FILE
        if read_r2_scope(game, namespace, fetch) != (site / relative).read_bytes():
            raise ValueError(f"The R2 {game} scope changed during price preparation")


_CAT3_INDEX_PATH_RE = re.compile(r"\Atcgplayer/3/([1-9][0-9]*)/(products|prices)\Z")


def _index_category3_files(index_raw):
    index = json.loads(index_raw)
    entries = index.get("files")
    if index.get("schemaVersion") != 1 or not isinstance(entries, list):
        raise ValueError("Invalid prepared price index for Pokémon receipt")
    seen_resources = {}
    for entry in entries:
        match = _CAT3_INDEX_PATH_RE.fullmatch(entry.get("path", ""))
        if not match:
            continue
        group, resource = int(match.group(1)), match.group(2)
        resources = seen_resources.setdefault(group, {})
        if resource in resources:
            raise ValueError(f"Duplicate Category 3 file in prepared price index: {entry['path']}")
        resources[resource] = entry
    for group, resources in seen_resources.items():
        if resources.keys() != {"products", "prices"}:
            raise ValueError(f"Incomplete Category 3 group pair in prepared price index: {group}")
    return seen_resources


def write_pokemon_scope_receipt(scope_raw, prepared_site, output_path):
    signed_groups, scope_doc = validate_pokemon_scope_file(scope_raw)
    index_path = Path(prepared_site) / NAMESPACE / "index.json"
    if not index_path.is_file():
        raise ValueError("Missing prepared market-prices/v1/index.json for Pokémon receipt")
    index_raw = index_path.read_bytes()
    actual_cat3_groups = _index_category3_files(index_raw)
    if not set(signed_groups) <= actual_cat3_groups.keys():
        raise ValueError("Prepared price index omitted signed Pokémon groups")
    receipt = {
        "schemaVersion": 1,
        "game": "pokemon",
        "revision": scope_doc["revision"],
        "pointerSHA256": scope_doc["pointerSHA256"],
        "marketMappingsSHA256": scope_doc["marketMappingsSHA256"],
        "scopeSHA256": digest(packed(scope_doc)),
        "indexSHA256": digest(index_raw),
        "category3Groups": sorted(actual_cat3_groups),
        "signedGroups": scope_doc["groups"],
    }
    raw = packed(receipt)
    destination = Path(output_path)
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_bytes(raw)
    return raw


def verify_pokemon_scope_receipt(repo, site, receipt_raw):
    if len(receipt_raw) > MAX_SCOPE_BYTES:
        raise ValueError("Pokémon scope receipt exceeds byte limit")
    receipt = json.loads(receipt_raw)
    expected_keys = {
        "schemaVersion", "game", "revision", "pointerSHA256", "marketMappingsSHA256",
        "scopeSHA256", "indexSHA256", "category3Groups", "signedGroups",
    }
    if (not isinstance(receipt, dict) or set(receipt) != expected_keys
            or receipt["schemaVersion"] != 1 or receipt["game"] != "pokemon"
            or type(receipt["revision"]) is not int or receipt["revision"] < 1):
        raise ValueError("Invalid Pokémon scope receipt")
    for digest_key in ("pointerSHA256", "scopeSHA256", "indexSHA256"):
        value = receipt[digest_key]
        if not isinstance(value, str) or not _SHA256_HEX_RE.match(value):
            raise ValueError(f"Invalid Pokémon receipt digest: {digest_key}")
    mappings_sha = receipt["marketMappingsSHA256"]
    if mappings_sha is not None and (not isinstance(mappings_sha, str) or not _SHA256_HEX_RE.match(mappings_sha)):
        raise ValueError("Invalid Pokémon receipt marketMappingsSHA256")
    cat3_groups = receipt["category3Groups"]
    if (not isinstance(cat3_groups, list)
            or any(type(group) is not int or group < 1 for group in cat3_groups)
            or len(set(cat3_groups)) != len(cat3_groups)
            or cat3_groups != sorted(cat3_groups)):
        raise ValueError("Invalid Pokémon receipt category3Groups")
    scope_doc = {key: receipt[key] for key in ("schemaVersion", "game", "revision", "pointerSHA256", "marketMappingsSHA256")}
    scope_raw = packed({**scope_doc, "groups": receipt["signedGroups"]})
    if digest(scope_raw) != receipt["scopeSHA256"]:
        raise ValueError("Pokémon scope receipt disagrees with its scope digest")
    signed_groups, _ = validate_pokemon_scope_file(scope_raw)
    index_path = Path(site) / NAMESPACE / "index.json"
    if not index_path.is_file():
        raise ValueError("Missing staged market-prices/v1/index.json for Pokémon receipt")
    index_raw = index_path.read_bytes()
    if digest(index_raw) != receipt["indexSHA256"]:
        raise ValueError("Staged price index does not match Pokémon scope receipt")
    category3_files = _index_category3_files(index_raw)
    if category3_files.keys() != set(cat3_groups) or not set(signed_groups) <= category3_files.keys():
        raise ValueError("Staged Category 3 price groups do not match Pokémon scope receipt")
    allowed = pokemon_repo_scope(repo)
    for group, products in signed_groups.items():
        for product, lanes in products.items():
            allowed.setdefault(group, {}).setdefault(product, set()).update(lanes)
    if category3_files.keys() != allowed.keys():
        raise ValueError("Staged Category 3 price groups do not match repository + signed Pokémon scope")
    if json.loads(index_raw).get("pokemonPriceScopeSHA256") != digest(packed(scope_group_rows(allowed))):
        raise ValueError("Prepared index used different Pokémon products or price lanes")

    for group, resources in category3_files.items():
        for resource, entry in resources.items():
            size = entry.get("byteCount")
            if type(size) is not int or not 0 < size <= MAX_FILE_BYTES:
                raise ValueError("Invalid staged Pokémon price file size")
            with (index_path.parent / entry["path"]).open("rb") as stream:
                raw = stream.read(size + 1)
            if len(raw) != size or digest(raw) != entry.get("sha256"):
                raise ValueError("Staged Pokémon price file does not match its index")
            for row in validate_response(raw, 3, group, resource):
                lanes = allowed[group].get(row["productId"], ())
                if not lanes or (resource == "prices" and row["subTypeName"] not in lanes):
                    raise ValueError(f"Staged Pokémon product or price lane is outside the verified scope: {entry['path']}")
    return receipt


def _confirm_pokemon_receipt_release(receipt, pointer, keys, load_snapshot):
    release = verify_pokemon_release_envelope(pointer, keys)
    if release.get("marketMappingsSHA256") != receipt["marketMappingsSHA256"]:
        raise ValueError("The pokemon market mappings changed during price preparation")
    if pokemon_release_groups(release, load_snapshot) != _parse_scope_groups(receipt["signedGroups"], POKEMON_LANES):
        raise ValueError("Pokémon scope receipt rows disagree with the signed release")


def confirm_r2_pokemon_receipt(repo, site, receipt_path, fetch=read_http, *, pinned_keys=None):
    receipt_file = Path(receipt_path)
    if not receipt_file.is_file():
        raise ValueError(f"Missing Pokémon scope receipt: {receipt_file}")
    receipt = verify_pokemon_scope_receipt(repo, site, receipt_file.read_bytes())
    keys = pokemon_pinned_keys(repo) if pinned_keys is None else pinned_keys
    pointer = fetch(f"{R2_ORIGIN}/v1/current.json", POKEMON_RELEASE_MAX_BYTES)
    _confirm_pokemon_receipt_release(receipt, pointer, keys, lambda revision: fetch(
        f"{R2_ORIGIN}/v1/releases/{revision}/pokemon-catalog-snapshot.json", POKEMON_SNAPSHOT_MAX_BYTES,
    ))


def check_site_pokemon_receipt(repo, site, prepared, receipt_path, *, pinned_keys=None):
    receipt_file = Path(receipt_path)
    if not receipt_file.is_file():
        raise ValueError(f"Missing Pokémon scope receipt: {receipt_file}")
    receipt_raw = receipt_file.read_bytes()
    receipt = verify_pokemon_scope_receipt(repo, prepared, receipt_raw)
    site_index = Path(site) / NAMESPACE / "index.json"
    if not site_index.is_file() or digest(site_index.read_bytes()) != receipt["indexSHA256"]:
        raise ValueError("Site price index does not match Pokémon scope receipt")
    pointer_path = Path(site) / "v1/current.json"
    if not pointer_path.is_file():
        raise ValueError("Missing restored v1/current.json for Pokémon receipt check")
    keys = pokemon_pinned_keys(repo) if pinned_keys is None else pinned_keys
    def load_snapshot(revision):
        snapshot_path = pointer_path.parent / "releases" / str(revision) / "pokemon-catalog-snapshot.json"
        with snapshot_path.open("rb") as stream:
            return stream.read(POKEMON_SNAPSHOT_MAX_BYTES + 1)

    _confirm_pokemon_receipt_release(receipt, pointer_path.read_bytes(), keys, load_snapshot)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("prepare")
    build.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    build.add_argument("--cache-dir", type=Path, required=True)
    build.add_argument("--site-root", type=Path, required=True)
    build.add_argument("--report", type=Path, required=True)
    build.add_argument("--yugioh-source", type=Path, help="Reuse the same job's build-bound YGO source without another upstream download")
    build.add_argument("--pokemon-scope", type=Path, help="Verified Pokémon market scope extracted from signed release")
    build.add_argument("--pokemon-receipt", type=Path, help="Write cryptographic receipt binding Pokémon scope to prepared index.json")
    scopes = build.add_mutually_exclusive_group()
    scopes.add_argument("--verified-one-piece-envelope", type=Path,
                        help="Production envelope already verified with the app-pinned keys")
    scopes.add_argument("--catalog-scopes", type=Path, help="Directory of captured catalog price scopes")
    preserve = commands.add_parser("restore")
    preserve.add_argument("--site-root", type=Path, required=True)
    preserve.add_argument("--origin", default=ORIGIN)
    preserve.add_argument("--require-fresh", action="store_true")
    preserve.add_argument("--require-present", action="store_true")
    check = commands.add_parser("check-publication-build")
    check.add_argument("--site-root", type=Path, required=True)
    write_scopes = commands.add_parser("write-catalog-scopes")
    write_scopes.add_argument("--site-root", type=Path, required=True)
    write_scopes.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    write_scopes.add_argument("--game", choices=CATALOG_NAMESPACES)
    check_scopes = commands.add_parser("check-catalog-scopes")
    check_scopes.add_argument("--site-root", type=Path, required=True)
    check_scopes.add_argument("--prepared", type=Path, required=True)
    capture = commands.add_parser("capture-r2-scopes")
    capture.add_argument("--site-root", type=Path, required=True)
    capture_pokemon = commands.add_parser("capture-r2-pokemon-scope")
    capture_pokemon.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    capture_pokemon.add_argument("--output", type=Path, required=True)
    check_pokemon = commands.add_parser("check-pokemon-receipt")
    check_pokemon.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    check_pokemon.add_argument("--site-root", type=Path, required=True)
    check_pokemon.add_argument("--prepared", type=Path, required=True)
    check_pokemon.add_argument("--pokemon-receipt", type=Path, required=True)
    args = parser.parse_args()
    if args.command == "prepare":
        if bool(args.pokemon_scope) != bool(args.pokemon_receipt):
            parser.error("--pokemon-scope and --pokemon-receipt must be supplied together")
        captures = ({game: (args.catalog_scopes / namespace / SCOPE_FILE).read_bytes()
                     for game, (_, namespace) in CATALOG_NAMESPACES.items()} if args.catalog_scopes else None)
        pokemon_scope_raw = args.pokemon_scope.read_bytes() if args.pokemon_scope else None
        result = prepare(scope_from_repo(args.repo, args.verified_one_piece_envelope,
                                         scopes=captures, pokemon_scope=pokemon_scope_raw),
                         args.cache_dir, args.site_root, yugioh_source=args.yugioh_source)
        if args.pokemon_receipt is not None:
            write_pokemon_scope_receipt(pokemon_scope_raw, args.site_root, args.pokemon_receipt)
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_bytes(packed(result))
        print(json.dumps({key: value for key, value in result.items() if key != "missingProducts"}, sort_keys=True))
    elif args.command == "restore":
        restored = restore(args.site_root, args.origin, require_fresh=args.require_fresh,
                           require_present=args.require_present)
        print("Price namespace preserved" if restored else "No price namespace is published")
    elif args.command == "check-publication-build":
        check_publication_build(args.site_root)
    elif args.command == "write-catalog-scopes":
        write_catalog_scopes(args.repo, args.site_root, args.game)
    elif args.command == "capture-r2-scopes":
        capture_r2_scopes(args.site_root)
    elif args.command == "capture-r2-pokemon-scope":
        capture_r2_pokemon_scope(args.repo, args.output)
    elif args.command == "check-pokemon-receipt":
        check_site_pokemon_receipt(args.repo, args.site_root, args.prepared, args.pokemon_receipt)
    else:
        check_catalog_scopes(args.site_root, args.prepared)


if __name__ == "__main__":
    main()
