#!/usr/bin/env python3
"""Verify decoded image/video evidence. Lab QA thresholds, not device metrics."""
import argparse
import itertools
import json
import math
from pathlib import Path
import subprocess
from PIL import Image, ImageChops, ImageStat

PHASES = ("0", "1.5707963267948966", "3.141592653589793", "4.71238898038469", "6.283185307179586")
RENDERERS = ("imageWarpSilk", "imageWarpBloom", "imageWarpDepth", "metalSilk", "metalBloom", "metalDepth")
SOURCE_VARIANTS = {"edge16": (16, "cardAware", False), "edge32": (32, "cardAware", False),
                   "full": (64, "full", False), "interior": (64, "interior", False),
                   "preblur": (64, "cardAware", True)}

def require(condition, message):
    if not condition:
        raise ValueError(message)

def load_frame(path):
    with Image.open(path) as image:
        image.load()
        return image.convert("RGB")

def diff(a, b):
    require(a.size == b.size, f"ROI geometry changed: {a.size} vs {b.size}")
    return sum(ImageStat.Stat(ImageChops.difference(a, b)).mean) / 3

def crop(image, rect):
    x, y, w, h = rect
    bounds = (round(x), round(y), round(x+w), round(y+h))
    require(0 <= bounds[0] < bounds[2] <= image.width and 0 <= bounds[1] < bounds[3] <= image.height,
            f"Invalid ROI {bounds} for {image.size}")
    return image.crop(bounds)

def regions(image, marker, reference_size):
    sx = marker["displayScale"] * image.width / reference_size[0]
    sy = marker["displayScale"] * image.height / reference_size[1]
    def scaled(r):
        return (r[0]*sx, r[1]*sy, r[2]*sx, r[3]*sy)
    x, y, w, h = scaled(marker["previewFrame"])
    cx, cy, cw, ch = scaled(marker["cardFrame"])
    left, right = cx-x, x+w-cx-cw
    require(min(left, right) > w*0.06, "Insufficient background ROI")
    background = [crop(image, (x+left*.18, y+h*.12, left*.35, h*.36)),
                  crop(image, (cx+cw+right*.47, y+h*.12, right*.35, h*.36))]
    foreground = crop(image, (cx+cw*.2, cy+ch*.2, cw*.6, ch*.6))
    pricing = crop(image, (x+w*.14, y+h*.91, w*.11, h*.045))
    text_area = crop(image, (x+w*.28, y+h*.70, w*.44, h*.28))
    return background, foreground, pricing, text_area

def compare(a, b):
    return max(diff(x, y) for x, y in zip(a[0], b[0])), diff(a[1], b[1])

def verify_marker(directory, fixture, renderer, phase=None, motion=False):
    marker = json.loads((directory / "artwork-atmosphere-ready.json").read_text())
    require(marker["fixtureSHA256"] == fixture["sha256"] and marker["fixtureID"] == fixture["slug"], str(directory))
    require(marker["renderer"] == renderer and marker["readiness"] == "ready", str(directory))
    require(marker["shaderPrepared"] and not marker["shaderFailed"], str(directory))
    require(marker["motionRequested"] == motion and marker["motionActive"] == motion, str(directory))
    if phase is not None:
        require(math.isclose(marker["requestedPhase"], float(phase), abs_tol=1e-7), str(directory))
        require(abs(math.remainder(marker["fixedPhase"] - float(phase), 2*math.pi)) < 1e-6, str(directory))
    return marker

def check_contrast(region):
    black = max(ImageStat.Stat(region[2]).mean)
    text = region[3].convert("L")
    require(black < 25 and text.getextrema()[1] >= 180, f"Pricing contrast gate: {black}, {text.getextrema()}")
    return black

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", required=True, type=Path)
    ap.add_argument("--decoder", required=True, type=Path)
    args = ap.parse_args()
    root = args.root
    fixtures = json.loads((root / "atmosphere-fixtures/manifest.json").read_text())
    require(len(fixtures) == 5 and len({f["game"] for f in fixtures}) == 5, "Invalid corpus")
    report, errors = [], []
    def save():
        (root / "atmosphere-visual-report.json").write_text(json.dumps({"results": report, "failures": errors}, indent=2))
    for fixture in fixtures:
        slug = fixture["slug"]
        for renderer in ("legacy", *RENDERERS):
            try:
                base = root / "atmosphere-captures" / slug / renderer
                phases = ("0",) if renderer == "legacy" else PHASES
                frames = []
                for phase in phases:
                    folder = base / phase
                    marker = verify_marker(folder, fixture, renderer, phase)
                    image = load_frame(folder / "ui-latest.png")
                    frame = regions(image, marker, image.size)
                    check_contrast(frame)
                    frames.append(frame)
                if renderer == "legacy":
                    report.append(dict(card=slug, renderer=renderer, result="static control decoded"))
                    continue
                pairs = [compare(a,b) for a,b in itertools.combinations(frames[:4],2)]
                change, card_change = max(p[0] for p in pairs), max(p[1] for p in pairs)
                loop_change, loop_card = compare(frames[0], frames[-1])
                require(change >= 0.35, f"No meaningful phase variation: {change:.3f}")
                require(card_change < 1.5 and loop_card < 1.5, f"Foreground changed: {card_change}, {loop_card}")
                require(loop_change < 1.5, f"Loop endpoints disagree: {loop_change}")
                motion = root / "atmosphere-motion" / slug / renderer
                marker = verify_marker(motion, fixture, renderer, motion=True)
                reference = load_frame(motion / "ui-latest.png").size
                period = 2*math.pi*5/marker["speed"] if slug == "pokemon-pikachu" and renderer in ("imageWarpBloom", "metalDepth") else 0
                decoded = motion / "decoded"
                subprocess.run([str(args.decoder), str(motion / "motion.mp4"), str(decoded), str(period)], check=True)
                metadata = json.loads((decoded / "video.json").read_text())
                live_frames = [regions(load_frame(decoded / f"frame-{i}.png"), marker, reference) for i in range(4)]
                for frame in live_frames:
                    check_contrast(frame)
                live_pairs = [compare(a,b) for a,b in itertools.combinations(live_frames,2)]
                live_change, live_card = max(p[0] for p in live_pairs), max(p[1] for p in live_pairs)
                require(live_change >= 0.35 and live_card < 6, f"Video movement/foreground: {live_change}, {live_card}")
                live_loop = compare(live_frames[0], live_frames[-1])[0] if period else None
                if period:
                    require(live_loop < max(3, live_change*.5), f"Full-cycle continuity: {live_loop}, range {live_change}")
                report.append(dict(card=slug, renderer=renderer, phaseChange=change, foregroundChange=card_change,
                                   loopEndpointChange=loop_change, videoChange=live_change, videoForegroundChange=live_card,
                                   liveCycleChange=live_loop, **metadata))
            except Exception as e:
                errors.append(f"{slug}/{renderer}: {e}")
            save()
        for name, expected in SOURCE_VARIANTS.items():
            try:
                folder = root / "atmosphere-source-comparisons" / slug / name
                marker = verify_marker(folder, fixture, "imageWarpBloom", "0")
                require((marker["derivativeEdge"], marker["cropMode"], marker["preblur"]) == expected, str(folder))
                image = load_frame(folder / "ui-latest.png")
                check_contrast(regions(image, marker, image.size))
                report.append(dict(card=slug, sourceVariant=name, preparationMilliseconds=marker["imagePreparationMilliseconds"]))
            except Exception as e:
                errors.append(f"{slug}/{name}: {e}")
            save()
    require(not errors, "\n".join(errors))
    print(f"Verified 155 phase/control captures, 25 source comparisons and 30 decoded recordings: {len(report)} results")

if __name__ == "__main__":
    main()
