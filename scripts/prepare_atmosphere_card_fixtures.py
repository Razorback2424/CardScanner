#!/usr/bin/env python3
"""Test-only provider image capture; never updates production data."""
import argparse
import hashlib
import json
from pathlib import Path
import time
from urllib.request import Request, urlopen
from urllib.parse import urlparse

CARDS = [
    ("pokemon-pikachu", "Pokemon", "Pikachu ex", "SSP 238/191",
     "https://assets.tcgdex.net/en/sv/sv08/238/high.webp", "webp"),
    ("magic-starting-town", "Magic", "Starting Town", "FIN 289",
     "https://api.scryfall.com/cards/fin/289", "jpg"),
    ("onepiece-zoro", "One Piece", "Roronoa Zoro", "OP01-001",
     "https://en.onepiece-cardgame.com/images/cardlist/card/OP01-001.png", "png"),
    ("lorcana-elsa", "Lorcana", "Elsa - Spirit of Winter", "1/207 enchanted",
     "https://cards.lorcast.io/card/digital/large/crd_cbc18e77d7ec4d50bf19650a9a559686.avif?1709690747", "avif"),
    ("yugioh-dark-magician", "Yu-Gi-Oh!", "Dark Magician", "46986414",
     "https://images.ygoprodeck.com/images/cards/46986414.jpg", "jpg"),
]
HOSTS = {"assets.tcgdex.net", "api.scryfall.com", "cards.scryfall.io",
         "en.onepiece-cardgame.com", "cards.lorcast.io", "images.ygoprodeck.com"}
LIMIT = 8 * 1024 * 1024
# Exact source bytes inspected in PR 108, run 46480710642. A provider
# change requires intentional re-baselining rather than silent substitution.
EXPECTED_SHA256 = {
    "pokemon-pikachu": "5d3659ff87a09d6f8da9d5857571d9b8a44018bbfe17c8c27443793594323b2d",
    "magic-starting-town": "131a3772ebf84b18f659d622135ec95fbaa206259389dbde590377079798880b",
    "onepiece-zoro": "b0c4160dfbeb257338de51a0df816ccf1b7825242044c5ec5057507a0b47cf47",
    "lorcana-elsa": "8461fc906250bb0a7f05ac9ff8ba636523ad1d16a7d866ec5cb44bc583ce1cbe",
    "yugioh-dark-magician": "704d9bd6a620f24084b761555fc9543d3308d3383088106423f72a216dc34764",
}

def fetch(url, media):
    def allowed(value):
        p = urlparse(value)
        return p.scheme == "https" and p.hostname in HOSTS
    if not allowed(url):
        raise ValueError(f"Unapproved URL: {url}")
    req = Request(url, headers={"User-Agent": "ScanStash-GraphicsLab/1.0 (scan-stash.com)",
                                "Accept": media + "/*"})
    with urlopen(req, timeout=30) as response:
        if not allowed(response.geturl()) or response.headers.get_content_maintype() != media:
            raise ValueError(f"Unexpected response: {response.geturl()} {response.headers.get_content_type()}")
        data = response.read(LIMIT + 1)
        if not data or len(data) > LIMIT:
            raise ValueError("Fixture empty or exceeds size limit")
        return data, response.geturl()

def signature_matches(data, extension):
    if extension == "jpg":
        return data.startswith(b"\xff\xd8\xff")
    if extension == "png":
        return data.startswith(b"\x89PNG\r\n\x1a\n")
    if extension == "webp":
        return data[:4] == b"RIFF" and data[8:12] == b"WEBP"
    if extension == "avif":
        return data[4:8] == b"ftyp" and (b"avif" in data[:64] or b"avis" in data[:64])
    return False

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    manifest = []
    for slug, game, name, printing, url, extension in CARDS:
        lookup = url
        if game == "Magic":
            payload, _ = fetch(url, "application")
            card = json.loads(payload)
            if card.get("set") != "fin" or card.get("collector_number") != "289" or card.get("name") != name:
                raise ValueError("Unexpected Scryfall printing")
            url = card["image_uris"]["large"]
            time.sleep(0.15)
        data, final_url = fetch(url, "image")
        if not signature_matches(data, extension):
            raise ValueError(f"Unexpected image bytes for {slug}")
        digest = hashlib.sha256(data).hexdigest()
        if digest != EXPECTED_SHA256[slug]:
            raise ValueError(f"Provider artwork changed for {slug}: {digest}; expected {EXPECTED_SHA256[slug]}")
        filename = f"{slug}.{extension}"
        (args.output / filename).write_bytes(data)
        manifest.append(dict(slug=slug, game=game, name=name, printing=printing,
                             lookup=lookup, url=final_url, filename=filename,
                             sha256=hashlib.sha256(data).hexdigest(), bytes=len(data)))
        (args.output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        print(f"{game}: {name} ({printing}) {manifest[-1]['sha256']}", flush=True)
    (args.output / "capture.tsv").write_text("".join(
        f"{c['slug']}\t{c['filename']}\t{c['name']}\n" for c in manifest))

if __name__ == "__main__":
    main()
