#!/usr/bin/env python3
"""Read-only, paired OP01 artwork research. Never grants printing authority.

Uses the existing live audit report as the candidate universe, and re-runs the
unchanged matcher at several marketplace resolutions. Additional references are
curated research leads, not replacements for the official sibling set.
"""
import argparse
from datetime import datetime, timezone
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from PIL import Image, ImageChops, ImageStat

from audit_one_piece_live_artwork import (
    COMPARISON_SIZE, MARKET_HOSTS, MAX_BYTES, OFFICIAL_HOST,
    match_products, official_images, parse_cardlist, region_errors,
)

SERIES = "569101"
GROUP = 3188
CARDLIST = f"https://{OFFICIAL_HOST}/cardlist/?series={SERIES}"
ERRATA_PAGE = f"https://{OFFICIAL_HOST}/rules/errata_card/"
# Preselected before the third Vision batch. IDs are hypotheses, not mappings.
TARGETS = {
    "OP01-002_p1": 454514, "OP01-003_p1": 453506,
    "OP01-008_p1": 453507, "OP01-016_p1": 454536,
    "OP01-025_p1": 453511, "OP01-034_p1": 453513,
    "OP01-064_p1": 453518, "OP01-121_p1": 454669,
}
# Exact image URLs from the user's third WEB_DETECTION response, in request
# order. Select one named, English-oriented alternate source per target plus
# the three marketplace-ID-bearing partial leads. Mirrors may share upstream
# pixels; neither a full match nor a filename is independent identity proof.
VISION = {
    "OP01-002_p1": [
        ("full", "https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/one-piece/OP01/OP01-002_p1_EN.webp"),
        ("partial", "https://cardboardgamer.com.au/cdn/shop/products/454514__79417.1669593157_300x.jpg?v=1669759357"),
    ],
    "OP01-003_p1": [
        ("full", "https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/one-piece/OP01/OP01-003_p1_EN.webp"),
        ("partial", "https://public.getcollectr.com/public-assets/products/product_453506.jpg?optimizer=image&format=webp&width=400&quality=80&strip=metadata"),
    ],
    "OP01-008_p1": [("full", "https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/one-piece/OP01/OP01-008_p1_EN.webp")],
    "OP01-016_p1": [("full", "https://storage.googleapis.com/images.pricecharting.com/wscx63swzoztlftx/1600.jpg")],
    "OP01-025_p1": [("full", "https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/one-piece/OP01/OP01-025_p1_EN.webp")],
    "OP01-034_p1": [("full", "https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/one-piece/OP01/OP01-034_p1_EN.webp")],
    "OP01-064_p1": [
        ("full", "https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/one-piece/OP01/OP01-064_p1_EN.webp"),
        ("partial", "https://tcgplayer-cdn.tcgplayer.com/product/453518_in_400x400.jpg"),
    ],
    "OP01-121_p1": [("full", "https://limitlesstcg.nyc3.cdn.digitaloceanspaces.com/one-piece/OP01/OP01-121_p1_EN.webp")],
}
ERRATA = {
    "OP01-016_p1": f"https://{OFFICIAL_HOST}/images/rules/cards/20221125/op01-016p_dummy.png",
    "OP01-034_p1": f"https://{OFFICIAL_HOST}/images/rules/cards/20221111/op01-034p_dummy.png",
    "OP01-064_p1": f"https://{OFFICIAL_HOST}/images/rules/cards/20221111/op01-064p_dummy.png",
}
LEAD_HOSTS = {
    "limitlesstcg.nyc3.cdn.digitaloceanspaces.com", "cardboardgamer.com.au",
    "public.getcollectr.com", "storage.googleapis.com", *MARKET_HOSTS,
}
# Approximate geometric zones, NOT OCR, segmentation or text identity.
# Artwork zone excludes the center SAMPLE watermark and lower effect text.
ZONES = {
    "upperArtworkProxy": (0.17, 0.15, 0.83, 0.39),
    "effectTextProxy": (0.07, 0.63, 0.93, 0.81),
    "nameAndNumberProxy": (0.08, 0.84, 0.92, 0.96),
    "leftBorderProxy": (0.02, 0.15, 0.07, 0.83),
    "rightBorderProxy": (0.93, 0.15, 0.98, 0.83),
}
DETAIL_SIZE = (252, 351)


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        # A redirect is a source gap; do not contact an unreviewed host.
        return None


class DiagnosticFetcher:
    def __init__(self, limit=100):
        self.limit = limit
        self.attempts = 0
        self.cache = {}
        self.receipts = {}

    def get(self, url, hosts):
        parsed = urlsplit(url)
        if (parsed.scheme != "https" or parsed.hostname not in hosts
                or parsed.port is not None or parsed.username is not None
                or parsed.password is not None):
            raise ValueError("Unsupported evidence URL")
        if url in self.cache:
            return self.cache[url]
        if self.attempts >= self.limit:
            raise ValueError("Request budget exceeded")
        self.attempts += 1
        try:
            req = Request(url, headers={"User-Agent": "ScanStash-ArtworkDiagnostics/1.0"})
            with build_opener(NoRedirect()).open(req, timeout=8) as response:
                raw = response.read(MAX_BYTES + 1)
            if len(raw) > MAX_BYTES:
                raise ValueError("Evidence exceeds byte limit")
        except (ValueError, OSError) as exc:
            self.receipts[url] = {"error": type(exc).__name__}
            raise
        self.cache[url] = raw
        self.receipts[url] = {"sha256": sha256(raw).hexdigest(), "bytes": len(raw)}
        return raw


def load_image(fetcher, url, hosts):
    if not url:
        return None, {"error": "missing-image-url"}
    try:
        raw = fetcher.get(url, hosts)
        with Image.open(BytesIO(raw)) as img:
            w, h = img.size
            details = {"width": w, "height": h, "sha256": sha256(raw).hexdigest()}
            if h < 200 or not 0.67 <= w / h <= 0.75 or w * h > 6_000_000:
                return None, dict(details, error="unsupported-image-dimensions")
            return img.convert("RGB"), details
    except (ValueError, OSError, Image.DecompressionBombError) as exc:
        return None, {"error": type(exc).__name__}


def normalized(img):
    return img.resize(COMPARISON_SIZE, Image.Resampling.BILINEAR)


def metrics(candidate, official):
    diff = ImageChops.difference(
        candidate.resize(DETAIL_SIZE, Image.Resampling.BILINEAR),
        official.resize(DETAIL_SIZE, Image.Resampling.BILINEAR))
    w, h = DETAIL_SIZE
    zones = {name: round(sum(ImageStat.Stat(diff.crop(
        tuple(round(v * (w if i % 2 == 0 else h)) for i, v in enumerate(box))
    )).mean) / (3 * 255), 6) for name, box in ZONES.items()}
    return {"originalRegionErrors": [round(x, 6) for x in
            region_errors(normalized(candidate), normalized(official))],
            "geometricZoneErrors": zones}


def market_urls(product_id, original):
    if type(product_id) is not int or product_id <= 0:
        raise ValueError("Invalid product ID")
    root = f"https://tcgplayer-cdn.tcgplayer.com/product/{product_id}"
    # Only construct variants from the exact TCGCSV product ID and verified
    # baseline thumbnail path. Never substitute a guessed product ID.
    if original != root + "_200w.jpg":
        raise ValueError("Unexpected baseline thumbnail URL")
    return {"baseline": original, "400": root + "_in_400x400.jpg",
            "1000": root + "_in_1000x1000.jpg"}


def audit(baseline, fetcher):
    if (baseline.get("schemaVersion"), baseline.get("officialSeries"),
            baseline.get("tcgcsvGroup")) != (1, SERIES, GROUP):
        raise ValueError("Expected OP01 baseline report")
    raw = fetcher.get(CARDLIST, {OFFICIAL_HOST})
    rows = parse_cardlist(raw, SERIES)
    urls = official_images(raw, SERIES)
    indexed = {row["alias"]: row for row in baseline["aliases"]}
    results = []
    for alias, expected_id in TARGETS.items():
        prior = indexed[alias]
        number = alias.split("_")[0]
        siblings = [r for r in rows if r["number"] == number]
        if prior["number"] != number or alias not in {r["artworkAlias"] for r in siblings}:
            raise ValueError("Baseline and official scope disagree: " + alias)
        candidates = prior["candidates"]
        if expected_id not in {p["productID"] for p in candidates}:
            raise ValueError("Preselected hypothesis absent from live baseline: " + alias)
        refs, ref_details = {}, {}
        for row in siblings:
            key = row["artworkAlias"]
            url = urls.get(key)
            refs[key], ref_details[key] = load_image(fetcher, url, {OFFICIAL_HOST})
            ref_details[key]["url"] = url
            old_sha = baseline["sourceReceipts"].get(url, {}).get("sha256")
            ref_details[key]["sameBytesAsBaseline"] = (
                ref_details[key].get("sha256") == old_sha if old_sha and refs[key] is not None else None)
        additional = []
        leads = list(VISION[alias])
        if alias in ERRATA:
            leads.append(("official-post-errata", ERRATA[alias]))
        for label, url in leads:
            img, meta = load_image(fetcher, url, {OFFICIAL_HOST} if label == "official-post-errata" else LEAD_HOSTS)
            record = {"kind": label, "url": url, "source": meta,
                      "comparisonToOfficial": {k: metrics(img, ref) for k, ref in refs.items()
                                               if img is not None and ref is not None}}
            additional.append((record, img))
        per_resolution = {}
        for resolution in ("baseline", "400", "1000"):
            market, images, details = [], {}, {}
            for p in candidates:
                pid = p["productID"]
                url = market_urls(pid, p["imageURL"])[resolution]
                market.append({"productId": pid, "name": p["title"], "imageUrl": url})
                images[pid], details[pid] = load_image(fetcher, url, MARKET_HOSTS)
            def loader(provider, value):
                if provider == "bandai":
                    img, meta = refs[value], ref_details[value]
                else:
                    img, meta = images[value["productId"]], details[value["productId"]]
                return (normalized(img), None) if img is not None else (None, meta["error"])
            decisions, gaps = match_products(number, siblings, market, loader)
            for p in decisions:
                pid = p["productID"]
                img = images[pid]
                p["source"] = details[pid]
                original_url = next(c["imageURL"] for c in candidates if c["productID"] == pid)
                old_sha = baseline["sourceReceipts"].get(original_url, {}).get("sha256")
                p["source"]["sameBytesAsBaselineThumbnail"] = (
                    details[pid].get("sha256") == old_sha if old_sha and img is not None else None)
                p["diagnosticsAgainstOfficial"] = {k: metrics(img, ref) for k, ref in refs.items()
                                                   if img is not None and ref is not None}
                p["diagnosticsAgainstAdditional"] = [
                    {"url": record["url"], "kind": record["kind"], "metrics": metrics(img, ref)}
                    for record, ref in additional if img is not None and ref is not None]
            per_resolution[resolution] = {"candidates": decisions, "missingOfficialSiblings": gaps}
        results.append({"alias": alias, "hypothesisProductID": expected_id,
                        "originalLiveAudit": prior, "officialSources": ref_details,
                        "resolutions": per_resolution,
                        "additionalReferences": [record for record, _ in additional]})
    summary = {}
    for resolution in ("baseline", "400", "1000"):
        outcomes = {"uniqueHypothesisCandidates": 0, "nearHypothesisCandidates": 0,
                    "ambiguousOrUnresolved": 0, "hypothesisImageUnavailable": 0}
        for case in results:
            products = case["resolutions"][resolution]["candidates"]
            expected = next(p for p in products if p["productID"] == case["hypothesisProductID"])
            claims = [p for p in products if p.get("matchedAlias") == case["alias"]]
            if expected["decision"] == "market-image-unavailable":
                outcomes["hypothesisImageUnavailable"] += 1
            elif (len(claims) == 1 and claims[0]["productID"] == case["hypothesisProductID"]
                  and all(p["decision"] not in {"market-image-unavailable",
                           "official-sibling-image-unavailable"} for p in products)):
                key = ("uniqueHypothesisCandidates" if expected["decision"] == "unique-artwork-candidate"
                       else "nearHypothesisCandidates")
                outcomes[key] += 1
            else:
                outcomes["ambiguousOrUnresolved"] += 1
        summary[resolution] = outcomes
    return {"schemaVersion": 1, "generatedAt": datetime.now(timezone.utc).isoformat(),
            "summary": summary,
            "officialSeries": SERIES, "tcgcsvGroup": GROUP,
            "baselineGeneratedAt": baseline["generatedAt"],
            "baselineOfficialReceipt": baseline["sourceReceipts"].get(CARDLIST),
            "officialErrataDocumentation": ERRATA_PAGE,
            "limitations": [
                "All decisions are candidate discovery only; no printing, finish, language, or pricing authority.",
                "Geometric zones are approximate and may contain art and text; not OCR or errata classification.",
                "Higher-resolution URLs may return identical bytes, resized thumbnails, or unavailable images.",
                "Google Vision results are curated leads; mirrors may not be independent.",
                "Only three explicitly reviewed post-errata reference images are included.",
                "No catalog coverage or production status is inferred."
            ], "cases": results, "sourceReceipts": fetcher.receipts,
            "requestsAttempted": fetcher.attempts}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.output.exists():
        parser.error("Require a new output path")
    report = audit(json.loads(args.baseline.read_text()), DiagnosticFetcher())
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    print(json.dumps({"cases": len(report["cases"]), "requests": report["requestsAttempted"],
                      "summary": report["summary"], "certification": False}, sort_keys=True))


if __name__ == "__main__":
    main()
