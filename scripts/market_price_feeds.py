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
from functools import cache
import gzip
import hashlib
from http.client import IncompleteRead
import json
import math
from pathlib import Path
import re
import sys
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
ONE_PIECE_V2_NAMESPACE = "one-piece/v2"
YUGIOH_V2_NAMESPACE = "yugioh/v2"
POKEMON_V2_NAMESPACE = "pokemon/v2"
# Games whose prices may be prepared from their v2 catalog. The legacy scope
# stays on R2 and in the Firebase backup for v1 rollback clients.
V2_SCOPE_NAMESPACES = {"one-piece": ONE_PIECE_V2_NAMESPACE, "yugioh": YUGIOH_V2_NAMESPACE}
MAX_V2_POINTER_BYTES = 64 * 1024
MAX_V2_SHARDS = 4096
# D10: one chain of price-group limits. The app accepts at most 20,000 files in
# a v2 price build (TCGCSVPriceManifest.maxFileCount). That build is the v1
# index plus index.json and the two catalog scopes, and each group adds a
# products/prices pair beside last-updated.txt.
MAX_V2_FILES = 20_000
MAX_INDEX_FILES = MAX_V2_FILES - 3
MAX_PRICE_GROUPS = (MAX_INDEX_FILES - 1) // 2
SCOPE_FILE = "market-price-scope.json"
MAX_SCOPE_BYTES = 4 * 1024 * 1024
YUGIOH_LANES = {"yugioh1stEdition": "1st Edition", "yugiohUnlimited": "Unlimited", "yugiohLimited": "Limited"}


def packed(value):
    return (json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False) + "\n").encode()


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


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


def catalog_scope(repo, site, game, *, namespace=None):
    """Project an already verified staged catalog, or its bundled baseline."""
    default_namespace = CATALOG_NAMESPACES[game][1]
    namespace = namespace or default_namespace
    if namespace != default_namespace and (game, namespace) != ("one-piece", ONE_PIECE_V2_NAMESPACE):
        raise ValueError("Unsupported catalog price scope namespace")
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
        if namespace == ONE_PIECE_V2_NAMESPACE:
            from one_piece_catalog_v2 import load_staged_release

            if pointer_bytes is None:
                raise ValueError("A staged One Piece v2 pointer is required for price scope projection")
            catalog, catalog_bytes = load_staged_release(site, manifest)
        else:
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
    return scope_document(game, revision, catalog_bytes, pointer_bytes, rows)


def grouped_price_rows(rows):
    groups = {}
    for group, product, lane in rows:
        groups.setdefault(group, {}).setdefault(product, set()).add(lane)
    return [[group, [[product, sorted(lanes)] for product, lanes in sorted(products.items())]]
            for group, products in sorted(groups.items())]


def bind_scope_groups(game, revision, catalog_bytes, pointer_bytes, groups):
    document = {"schemaVersion": 1, "game": game, "revision": revision, "catalogSHA256": digest(catalog_bytes),
                "pointerSHA256": digest(pointer_bytes) if pointer_bytes is not None else None,
                "groups": groups}
    return packed(document)


def scope_document(game, revision, catalog_bytes, pointer_bytes, rows):
    return bind_scope_groups(game, revision, catalog_bytes, pointer_bytes, grouped_price_rows(rows))


ED25519_PUBLIC_DER_PREFIX = bytes.fromhex("302a300506032b6570032100")
OPENSSL_CANDIDATES = ("openssl", "/opt/homebrew/opt/openssl@3/bin/openssl", "/usr/local/opt/openssl@3/bin/openssl")
_OPENSSL = []


def openssl3():
    """An OpenSSL 3 binary. LibreSSL (macOS's /usr/bin/openssl) cannot verify
    Ed25519, and a missing tool must not look like a bad signature."""
    import shutil
    import subprocess
    if not _OPENSSL:
        for candidate in OPENSSL_CANDIDATES:
            path = shutil.which(candidate)
            if path and subprocess.run([path, "version"], capture_output=True, text=True).stdout.startswith("OpenSSL 3"):
                _OPENSSL.append(path)
                break
        else:
            raise RuntimeError("OpenSSL 3 is required to verify catalog signatures; install openssl@3")
    return _OPENSSL[0]


def yugioh_pinned_keys():
    """The app's pinned Yu-Gi-Oh! production keys: key ID to raw 32 bytes."""
    from publish_catalog import yugioh_keys
    config = Path(__file__).resolve().parents[1] / "Config/YuGiOhCatalogProduction.xcconfig"
    return {key_id: base64.b64decode(encoded) for key_id, encoded in yugioh_keys(config).items()}


def verified_envelope_payload(raw, keys, game, max_bytes):
    """Return a signed envelope's payload after checking its Ed25519 signature.

    The key ID must be one of `keys` (the app's pins), and the signature must
    verify over the decoded payload bytes, as CatalogChannelWire does.
    """
    import subprocess
    import tempfile
    from catalog_sharding import decode_url, validate_signed_envelope_bytes
    payload = validate_signed_envelope_bytes(raw, game=game, max_bytes=max_bytes)
    envelope = json.loads(raw)
    key = keys.get(envelope["keyID"])
    if key is None or len(key) != 32:
        raise ValueError(f"The {game} envelope is signed by an untrusted key: {envelope['keyID']}")
    with tempfile.TemporaryDirectory(prefix="envelope-verify-") as scratch:
        root = Path(scratch)
        (root / "key.der").write_bytes(ED25519_PUBLIC_DER_PREFIX + key)
        (root / "payload").write_bytes(payload)
        (root / "signature").write_bytes(decode_url(envelope["signature"]))
        result = subprocess.run([openssl3(), "pkeyutl", "-verify", "-pubin", "-keyform", "DER",
                                 "-inkey", str(root / "key.der"), "-rawin", "-in", str(root / "payload"),
                                 "-sigfile", str(root / "signature")], capture_output=True)
    if result.returncode != 0:
        raise ValueError(f"The {game} envelope signature does not verify")
    return payload


def one_piece_v2_pinned_keys():
    from publish_catalog import one_piece_keys

    config = Path(__file__).resolve().parents[1] / "Config/OnePieceCatalogV2Production.xcconfig"
    return {key_id: base64.b64decode(encoded) for key_id, encoded in one_piece_keys(config).items()}


@cache
def bundled_one_piece_shards():
    """Use local bytes only when an authenticated manifest names their digest."""
    from one_piece_catalog_v2 import build_one_piece_v2

    seed = Path(__file__).resolve().parents[1] / "TradingCardScanner/OnePieceCatalogSeed/one-piece-catalog-release.json"
    return build_one_piece_v2(seed.read_bytes())[1]


def verified_one_piece_v2_scope(pointer_bytes, fetch):
    from concurrent.futures import ThreadPoolExecutor
    from catalog_sharding import limits_for_game, validate_pointer_manifest_pair, validate_pointer_payload

    game = "one-piece"
    limits = limits_for_game(game)
    keys = one_piece_v2_pinned_keys()
    pointer = json.loads(verified_envelope_payload(pointer_bytes, keys, game, limits.maximum_pointer_bytes))
    validate_pointer_payload(pointer, limits=limits)
    if pointer["game"] != game or pointer["manifestPath"] != (
            f"{ONE_PIECE_V2_NAMESPACE}/manifests/{pointer['manifestSHA256']}.json"):
        raise ValueError("Invalid One Piece v2 price scope pointer")
    manifest_bytes = fetch(f"{R2_ORIGIN}/{pointer['manifestPath']}", pointer["manifestBytes"])
    manifest = json.loads(verified_envelope_payload(manifest_bytes, keys, game, pointer["manifestBytes"]))
    validate_pointer_manifest_pair(pointer, manifest, manifest_bytes, limits=limits)
    bundled = bundled_one_piece_shards()

    def read_printings(entry):
        raw = bundled.get(entry["path"])
        if raw is None:
            raw = fetch(f"{R2_ORIGIN}/{entry['path']}", entry["bytes"])
        if len(raw) != entry["bytes"] or digest(raw) != entry["sha256"]:
            raise ValueError("One Piece v2 price scope shard failed its integrity check")
        shard = json.loads(raw)
        if shard.get("schemaVersion") != 1 or shard.get("setCode") != entry.get("partitionKey"):
            raise ValueError("Invalid One Piece v2 price scope shard")
        return shard["printings"]

    entries = [entry for entry in manifest["shards"] if entry["kind"] == "set"]
    with ThreadPoolExecutor(max_workers=12) as pool:
        printings = [row for rows in pool.map(read_printings, entries) for row in rows]
    if len({row["id"] for row in printings}) != len(printings) or len(printings) != manifest["summary"].get("printings"):
        raise ValueError("Invalid One Piece v2 price scope printing inventory")
    return scope_document(game, pointer["revision"], manifest_bytes, pointer_bytes,
                          one_piece_rows({"registry": {"printings": printings}}))


def yugioh_v2_scope(fetch):
    """Project the price scope from R2's active Yu-Gi-Oh! v2 catalog.

    New releases bind the compact price groups in the signed metadata shard.
    Earlier revisions still verify and assemble their complete signed tree.
    """
    import tempfile
    from concurrent.futures import ThreadPoolExecutor
    from catalog_sharding import limits_for_game, validate_pointer_manifest_pair, validate_pointer_payload, verify_sharded_tree
    from yugioh_catalog_v2 import validate_yugioh_v2_assembled

    keys = yugioh_pinned_keys()
    pointer_bytes = fetch(f"{R2_ORIGIN}/{YUGIOH_V2_NAMESPACE}/current.json", MAX_V2_POINTER_BYTES)
    pointer = json.loads(verified_envelope_payload(pointer_bytes, keys, "yugioh", MAX_V2_POINTER_BYTES))
    if pointer.get("game") != "yugioh" or pointer.get("status") != "approved":
        raise ValueError("The R2 Yu-Gi-Oh v2 pointer is not an approved Yu-Gi-Oh release")
    limits = limits_for_game("yugioh")
    validate_pointer_payload(pointer, limits=limits)
    manifest_path = pointer["manifestPath"]
    if manifest_path != f"{YUGIOH_V2_NAMESPACE}/manifests/{pointer['manifestSHA256']}.json":
        raise ValueError("Invalid Yu-Gi-Oh v2 manifest path")
    manifest_bytes = fetch(f"{R2_ORIGIN}/{manifest_path}", pointer["manifestBytes"])
    manifest = json.loads(verified_envelope_payload(manifest_bytes, keys, "yugioh", pointer["manifestBytes"]))
    validate_pointer_manifest_pair(pointer, manifest, manifest_bytes, limits=limits)
    if "priceScopeVersion" in manifest["summary"]:
        if type(manifest["summary"]["priceScopeVersion"]) is not int or manifest["summary"]["priceScopeVersion"] != 1:
            raise ValueError("Unsupported Yu-Gi-Oh v2 price scope version")
        entry = next((shard for shard in manifest["shards"] if shard["id"] == "meta"), None)
        if entry is None or entry["kind"] != "metadata":
            raise ValueError("Missing Yu-Gi-Oh v2 price scope metadata")
        raw = fetch(f"{R2_ORIGIN}/{entry['path']}", entry["bytes"])
        if len(raw) != entry["bytes"] or digest(raw) != entry["sha256"]:
            raise ValueError("Yu-Gi-Oh v2 price scope metadata failed its integrity check")
        metadata = json.loads(raw)
        if metadata.get("schemaVersion") != 2 or "priceGroups" not in metadata:
            raise ValueError("Missing Yu-Gi-Oh v2 price groups")
        scope = bind_scope_groups("yugioh", pointer["revision"], manifest_bytes, pointer_bytes, metadata["priceGroups"])
        validate_catalog_scope(scope, "yugioh")
        return scope
    if len(manifest["shards"]) > MAX_V2_SHARDS:
        raise ValueError("The Yu-Gi-Oh v2 manifest names too many shards")
    with tempfile.TemporaryDirectory(prefix="yugioh-v2-scope-") as scratch:
        root = Path(scratch)
        target = root / manifest_path
        target.parent.mkdir(parents=True)
        target.write_bytes(manifest_bytes)
        if any(not entry["path"].startswith(f"{YUGIOH_V2_NAMESPACE}/shards/") for entry in manifest["shards"]):
            raise ValueError("Invalid Yu-Gi-Oh v2 shard path")
        (root / YUGIOH_V2_NAMESPACE / "shards").mkdir(parents=True)

        def download(entry):
            (root / entry["path"]).write_bytes(fetch(f"{R2_ORIGIN}/{entry['path']}", entry["bytes"]))

        with ThreadPoolExecutor(max_workers=16) as pool:
            list(pool.map(download, manifest["shards"]))
        # As for One Piece v2 prices: the manifest is bound to the approved
        # pointer by size and SHA-256, and every shard by its manifest hash.
        verified, shards = verify_sharded_tree(root, manifest_path=target, limits=limits,
                                               allow_unverified_envelope_structure=True)
        catalog = validate_yugioh_v2_assembled(verified, shards)
    return scope_document("yugioh", pointer["revision"], manifest_bytes, pointer_bytes, yugioh_rows(catalog))


def pokemon_v2_scope(fetch):
    """Return a scope only when the signed Pokémon release carries exact price bindings."""
    from catalog_sharding import limits_for_game, validate_pointer_manifest_pair, validate_pointer_payload
    from pokemon_catalog_v2 import validate_market_mappings
    from publish_catalog import pokemon_keys

    config = Path(__file__).resolve().parents[1] / "Config/PokemonCatalogV2Production.xcconfig"
    keys = {key: base64.b64decode(value) for key, value in pokemon_keys(config).items()}
    limits = limits_for_game("pokemon")
    pointer_bytes = fetch(f"{R2_ORIGIN}/{POKEMON_V2_NAMESPACE}/current.json", limits.maximum_pointer_bytes)
    pointer = json.loads(verified_envelope_payload(pointer_bytes, keys, "pokemon", limits.maximum_pointer_bytes))
    validate_pointer_payload(pointer, limits=limits)
    if pointer["game"] != "pokemon" or pointer["manifestPath"] != (
        f"{POKEMON_V2_NAMESPACE}/manifests/{pointer['manifestSHA256']}.json"
    ):
        raise ValueError("Invalid Pokémon v2 scope pointer")
    manifest_bytes = fetch(f"{R2_ORIGIN}/{pointer['manifestPath']}", pointer["manifestBytes"])
    manifest = json.loads(verified_envelope_payload(manifest_bytes, keys, "pokemon", pointer["manifestBytes"]))
    validate_pointer_manifest_pair(pointer, manifest, manifest_bytes, limits=limits)
    entry = next(shard for shard in manifest["shards"] if shard["id"] == "finish-evidence" and shard["kind"] == "supplement")
    raw = fetch(f"{R2_ORIGIN}/{entry['path']}", entry["bytes"])
    if len(raw) != entry["bytes"] or digest(raw) != entry["sha256"]:
        raise ValueError("Pokémon v2 market mappings failed their integrity check")
    finish = json.loads(raw)
    if finish.get("schemaVersion") != 1:
        raise ValueError("Invalid Pokémon finish evidence shard")
    if "marketMappings" not in finish:
        return None
    rows = finish["marketMappings"]
    validate_market_mappings(rows)
    priced = gated_pokemon_rows((row["groupID"], row["productID"], row["lane"]) for row in rows)
    return scope_document("pokemon", pointer["revision"], manifest_bytes, pointer_bytes, priced)


POKEMON_SCOPE_POLICY = Path(__file__).resolve().parents[1] / "publisher/pokemon-price-scope.json"


def pokemon_scope_policy(path=None):
    """Read the owner's L4 control: (cleared, reviewed {group: {product: lanes}})."""
    document = json.loads(Path(path or POKEMON_SCOPE_POLICY).read_bytes())
    if document.get("schemaVersion") != 1 or document.get("gate") != "L4":
        raise ValueError("Unsupported Pokémon price scope policy")
    cleared = document.get("distributionCleared")
    if type(cleared) is not bool:
        raise ValueError("The Pokémon price scope policy must state distributionCleared")
    if cleared and not (isinstance(document.get("clearedOn"), str) and re.fullmatch(
            r"\d{4}-\d{2}-\d{2}", document["clearedOn"]) and isinstance(document.get("record"), str)
            and document["record"].strip()):
        raise ValueError("Clearing L4 requires clearedOn and the owner's record")
    reviewed = {}
    for group, products in document["reviewedScope"]["groups"]:
        for product, lanes in products:
            for lane in lanes:
                reviewed.setdefault(group, {}).setdefault(product, set()).add(lane)
    validate_catalog_scope(bind_scope_groups("pokemon", None, b"policy", None, document["reviewedScope"]["groups"]),
                           "pokemon")
    return cleared, reviewed


def gated_pokemon_rows(rows, policy=None):
    """Gate L4: until the owner clears it, distribute only the reviewed revision 2 lanes.

    A signed revision with wider mappings still activates in the app; the
    mappings outside this scope fall back to the existing provider path.
    """
    cleared, reviewed = pokemon_scope_policy(policy)
    rows = list(rows)
    if cleared:
        return rows
    kept = [row for row in rows if row[2] in reviewed.get(row[0], {}).get(row[1], ())]
    if len(kept) != len(rows):
        print(f"Gate L4: {len(rows) - len(kept)} signed Pokémon price lanes held out of the distributed scope",
              file=sys.stderr, flush=True)
    return kept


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
    allowed = {"one-piece": {"Normal", "Foil"}, "yugioh": set(YUGIOH_LANES.values()),
               "pokemon": {"Normal", "Holofoil", "Reverse Holofoil"}}[game]
    scope = {}
    for group, products in document["groups"]:
        if type(group) is not int or group < 1 or group in scope or not products:
            raise ValueError("Invalid market price scope group")
        scope[group] = {}
        for product, lanes in products:
            if (type(product) is not int or product < 1 or product in scope[group]
                    or not isinstance(lanes, list) or not lanes or len(set(lanes)) != len(lanes)
                    or not set(lanes) <= allowed):
                raise ValueError("Invalid market price scope product or lane")
            scope[group][product] = set(lanes)
    if len(scope) > 900 or (not scope and revision is None):
        raise ValueError("Invalid market price scope group count")
    return scope


def scope_from_repo(repo, one_piece_envelope=None, *, scopes=None):
    """Price lookup scope cannot add physical identity or collection authority."""
    scope = {}

    def add(category, group, product, lane):
        if type(group) is not int or group < 1 or type(product) is not int or product < 1 or not lane:
            raise ValueError("Invalid reviewed market mapping")
        scope.setdefault((category, group), {}).setdefault(product, set()).add(lane)

    mapping = (repo / "TradingCardScanner/Services/PokemonTCGCSVMapping.swift").read_text()
    for group, product in re.findall(r"Entry\(cardID: [^\n]+?groupID: (\d+), productID: (\d+),", mapping):
        add(3, int(group), int(product), "Holofoil")
    battle_decks = json.loads((repo / "publisher/pokemon-battle-deck-finishes.json").read_bytes())
    if battle_decks["schemaVersion"] != 1:
        raise ValueError("Unsupported Pokémon Battle Deck finish catalog")
    for printing in battle_decks["entries"]:
        if (printing["groupID"], printing["printing"]) not in {(1840, "Reverse Holofoil"), (24461, "Holofoil")}:
            raise ValueError("Invalid Pokémon Battle Deck market lane")
        add(3, printing["groupID"], printing["productID"], printing["printing"])
    deck_normals = json.loads((repo / "publisher/pokemon-deck-exclusive-normals.json").read_bytes())
    if deck_normals["schemaVersion"] != 1:
        raise ValueError("Unsupported Pokémon Deck Exclusives catalog")
    for printing in deck_normals["entries"]:
        if ((printing["groupID"], printing["printing"]) != (1840, "Normal")
                or printing["productID"] in scope.get((3, 1840), {})):
            raise ValueError("Invalid Pokémon Deck Exclusives market lane")
        add(3, 1840, printing["productID"], "Normal")
    m26 = json.loads((repo / "publisher/pokemon-mcdonalds-2026.json").read_bytes())
    cards = m26["cards"]
    if (m26["schemaVersion"] != 1 or m26["groupID"] != 24938 or m26["setCode"] != "M26"
            or len(cards) != 15 or {card["number"] for card in cards} != {f"{n:03d}/015" for n in range(1, 16)}
            or len({card["productID"] for card in cards}) != len(cards)):
        raise ValueError("Invalid Pokémon M26 catalog")
    for card in cards:
        if card["printing"] not in {"Normal", "Holofoil"}:
            raise ValueError("Invalid Pokémon M26 market lane")
        add(3, m26["groupID"], card["productID"], card["printing"])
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
            add(3, group, product, lane)
    prize_packs = json.loads((repo / "publisher/pokemon-prize-pack-printings.json").read_bytes())
    if prize_packs["schemaVersion"] != 1 or prize_packs["groupID"] != 22880:
        raise ValueError("Invalid Pokémon Prize Pack printing catalog")
    for entry in prize_packs["entries"]:
        if not entry["variantID"].startswith("pokemonStamp|") or entry["printing"] not in {"Normal", "Holofoil"}:
            raise ValueError("Invalid Pokémon Prize Pack market lane")
        add(3, prize_packs["groupID"], entry["productID"], entry["printing"])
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
        if "pokemon" in scopes:
            signed = validate_catalog_scope(scopes["pokemon"], "pokemon")
            # Old clients still use the bundled bindings. The candidate may
            # add lanes, but must preserve every lane those clients request.
            for (category, group), products in list(scope.items()):
                if category != 3:
                    continue
                for product, lanes in products.items():
                    if not lanes <= signed.get(group, {}).get(product, set()):
                        raise ValueError("The signed Pokémon scope omits a legacy price lane")
            scope.update({(3, group): products for group, products in signed.items()})
    required_categories = {2, 3, 68, 71} if scopes is None else {3, 71}
    if not required_categories <= {category for category, _ in scope} or len(scope) > MAX_PRICE_GROUPS:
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
    if index.get("schemaVersion") != 1 or not isinstance(index.get("files"), list) or not 1 <= len(index["files"]) <= MAX_INDEX_FILES:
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
    if not isinstance(entries, list) or len(entries) > MAX_INDEX_FILES:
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


def write_catalog_scopes(repo, site, game=None, *, namespace=None, fetch=read_http):
    if namespace is not None and game is None:
        raise ValueError("An explicit price scope namespace requires a game")
    for selected in ([game] if game else CATALOG_NAMESPACES):
        legacy = CATALOG_NAMESPACES[selected][1]
        if (selected == "yugioh" and namespace in (None, legacy)
                and not (site / legacy / "current.json").is_file()):
            # D2 retired yugioh/v1 publication, and the bundled seed has moved
            # on to v2 revisions. Keep R2's verified legacy scope for v1
            # rollback clients rather than projecting a new one from the seed.
            raw = read_r2_scope(selected, legacy, fetch)
        else:
            raw = catalog_scope(repo, site, selected, namespace=namespace)
        validate_catalog_scope(raw, selected)
        target = site / (namespace or CATALOG_NAMESPACES[selected][1]) / SCOPE_FILE
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(raw)


def check_catalog_scopes(site, prepared, fetch=read_http):
    """Confirm each scope the prices were prepared with is still authoritative.

    A v1 scope must equal the one the backup site carries. A price build
    prepared from a v2 catalog must still match R2's active v2 scope. The
    backup site keeps the v1 scope for v1 rollback clients and does not host
    the v2 catalog.
    """
    for game, (_, namespace) in CATALOG_NAMESPACES.items():
        backup = (site / namespace / SCOPE_FILE).read_bytes()
        captured = captured_scope_namespace(prepared, game)
        candidate = (prepared / captured / SCOPE_FILE).read_bytes()
        current = backup if captured == namespace else read_r2_scope(game, captured, fetch)
        if current != candidate:
            raise ValueError(f"The {game} price scope changed during preparation. Prepare prices again.")
    confirm_pokemon_scope(prepared, fetch)


def confirm_pokemon_scope(site, fetch):
    path = site / POKEMON_V2_NAMESPACE / SCOPE_FILE
    if path.is_file() and pokemon_v2_scope(fetch) != path.read_bytes():
        raise ValueError("The Pokémon v2 price scope changed during preparation. Prepare prices again.")


def captured_scope_namespace(site, game):
    v2 = V2_SCOPE_NAMESPACES.get(game)
    if v2 is not None and (site / v2 / SCOPE_FILE).is_file():
        return v2
    return CATALOG_NAMESPACES[game][1]


def read_r2_scope(game, namespace, fetch):
    if (game, namespace) == ("yugioh", YUGIOH_V2_NAMESPACE):
        return yugioh_v2_scope(fetch)
    is_one_piece_v2 = (game, namespace) == ("one-piece", ONE_PIECE_V2_NAMESPACE)
    pointer = fetch(f"{R2_ORIGIN}/{namespace}/current.json",
                    MAX_V2_POINTER_BYTES if is_one_piece_v2 else 65 * 1024 * 1024, absent_ok=True)
    if is_one_piece_v2 and pointer is None:
        raise ValueError("One Piece v2 scope requires a published v2 catalog")

    def checked(raw):
        if is_one_piece_v2 and raw != verified_one_piece_v2_scope(pointer, fetch):
            raise ValueError("The one-piece price scope changed from its signed v2 catalog")
        return raw

    expected = digest(pointer) if pointer is not None else None
    raw = fetch(f"{R2_ORIGIN}/{namespace}/{SCOPE_FILE}", MAX_SCOPE_BYTES, absent_ok=True)
    if raw is not None:
        validate_catalog_scope(raw, game)
        if json.loads(raw)["pointerSHA256"] == expected:
            return checked(raw)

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
    return checked(raw)


def capture_r2_scopes(site, fetch=read_http, *, one_piece_v2=False, yugioh_v2=False, pokemon_v2=False):
    """Use the scopes bound to R2's own active catalogs for primary prices."""
    for game, (_, namespace) in CATALOG_NAMESPACES.items():
        if game == "one-piece" and one_piece_v2:
            namespace = ONE_PIECE_V2_NAMESPACE
        if game == "yugioh" and yugioh_v2:
            namespace = YUGIOH_V2_NAMESPACE
        relative = Path(namespace) / SCOPE_FILE
        raw = read_r2_scope(game, namespace, fetch)
        if namespace == ONE_PIECE_V2_NAMESPACE and json.loads(raw)["revision"] is None:
            raise ValueError("One Piece v2 scope requires a published v2 catalog")
        path = site / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(raw)
    if pokemon_v2:
        path = site / POKEMON_V2_NAMESPACE / SCOPE_FILE
        raw = pokemon_v2_scope(fetch)
        if raw is not None:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(raw)
        else:
            path.unlink(missing_ok=True)


def confirm_r2_scopes(site, fetch=read_http):
    for game in CATALOG_NAMESPACES:
        namespace = captured_scope_namespace(site, game)
        relative = Path(namespace) / SCOPE_FILE
        if read_r2_scope(game, namespace, fetch) != (site / relative).read_bytes():
            raise ValueError(f"The R2 {game} scope changed during price preparation")
    confirm_pokemon_scope(site, fetch)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("prepare")
    build.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    build.add_argument("--cache-dir", type=Path, required=True)
    build.add_argument("--site-root", type=Path, required=True)
    build.add_argument("--report", type=Path, required=True)
    build.add_argument("--yugioh-source", type=Path, help="Reuse the same job's build-bound YGO source without another upstream download")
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
    write_scopes.add_argument("--namespace", choices=[ONE_PIECE_V2_NAMESPACE],
                              help="Bind One Piece prices to an already verified v2 release")
    check_scopes = commands.add_parser("check-catalog-scopes")
    check_scopes.add_argument("--site-root", type=Path, required=True)
    check_scopes.add_argument("--prepared", type=Path, required=True)
    capture = commands.add_parser("capture-r2-scopes")
    capture.add_argument("--site-root", type=Path, required=True)
    capture.add_argument("--one-piece-v2", action="store_true",
                         help="Use the active, pointer-bound One Piece v2 price scope")
    capture.add_argument("--yugioh-v2", action="store_true",
                         help="Project the Yu-Gi-Oh price scope from R2's active v2 catalog (pointer and manifest signatures verified against the pinned keys, then shard hashes and structure)")
    capture.add_argument("--pokemon-v2", action="store_true",
                         help="Project Pokémon prices when active signed v2 includes reviewed price bindings")
    args = parser.parse_args()
    if args.command == "prepare":
        captures = ({
            game: (args.catalog_scopes / captured_scope_namespace(args.catalog_scopes, game) / SCOPE_FILE).read_bytes()
            for game in CATALOG_NAMESPACES
        } if args.catalog_scopes else None)
        if captures is not None:
            pokemon = args.catalog_scopes / POKEMON_V2_NAMESPACE / SCOPE_FILE
            if pokemon.is_file():
                captures["pokemon"] = pokemon.read_bytes()
        result = prepare(scope_from_repo(args.repo, args.verified_one_piece_envelope, scopes=captures),
                         args.cache_dir, args.site_root, yugioh_source=args.yugioh_source)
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
        write_catalog_scopes(args.repo, args.site_root, args.game, namespace=args.namespace)
    elif args.command == "capture-r2-scopes":
        capture_r2_scopes(args.site_root, one_piece_v2=args.one_piece_v2, yugioh_v2=args.yugioh_v2,
                         pokemon_v2=args.pokemon_v2)
    else:
        check_catalog_scopes(args.site_root, args.prepared)


if __name__ == "__main__":
    main()
