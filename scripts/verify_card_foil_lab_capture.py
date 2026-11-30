#!/usr/bin/env python3
"""Opt-in visual smoke check of actual CardFoilLab simctl screenshots.

Requires Pillow (pip install Pillow). Run ui_build_and_shoot.sh for each
preset using the same dedicated simulator, orientation, appearance and
accessibility settings; save each capture in its own ARTIFACTS_DIR.
Reads files only. Not a physical-material calibration or GPU timing test.
"""
import argparse
import json
from pathlib import Path

from PIL import Image, ImageChops, ImageStat


def capture(path, expected):
    marker = json.loads((path / "card-foil-lab-ready.json").read_text())
    if not marker.get("cardFoilLabReady") or not marker.get("shaderCompiled"):
        raise ValueError(f"{path}: SwiftUI shader did not compile")
    if marker.get("preset") != expected:
        raise ValueError(f"{path}: expected preset {expected}")
    if marker.get("reduceMotion") or marker.get("reduceTransparency"):
        raise ValueError(f"{path}: disable accessibility overrides on the dedicated QA simulator")
    image = Image.open(path / "ui-latest.png").convert("RGB")
    result = {}
    for key in ("legacyFrame", "metalFrame"):
        x, y, w, h = marker[key]
        scale = marker["scale"]
        # Use the interior of the card; excludes borders and antialiasing.
        bounds = tuple(round(v * scale) for v in
                       (x + 0.15 * w, y + 0.15 * h, x + 0.85 * w, y + 0.85 * h))
        if not (0 <= bounds[0] < bounds[2] <= image.width
                and 0 <= bounds[1] < bounds[3] <= image.height):
            raise ValueError(f"{path}: card frame does not fit screenshot")
        result[key] = (bounds, image.crop(bounds))
    return marker, result


def difference(a, b, key):
    ar, ai = a[key]
    br, bi = b[key]
    if ar != br or ai.size != bi.size:
        raise ValueError(f"{key}: frames differ, use identical capture settings")
    return sum(ImageStat.Stat(ImageChops.difference(ai, bi)).mean) / 3


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--neutral", required=True, type=Path)
    parser.add_argument("--zero", required=True, type=Path)
    parser.add_argument("--left", required=True, type=Path)
    parser.add_argument("--right", required=True, type=Path)
    args = parser.parse_args()
    neutral_meta, neutral = capture(args.neutral, "neutral")
    zero_meta, zero = capture(args.zero, "zero-intensity")
    left_meta, left = capture(args.left, "tilt-left")
    right_meta, right = capture(args.right, "tilt-right")
    if not (neutral_meta["intensity"] > 0 and zero_meta["intensity"] == 0
            and left_meta["roll"] == -1 and right_meta["roll"] == 1):
        raise ValueError("Unexpected shader uniforms")
    metrics = {
        "legacy_neutral_vs_zero_mean_rgb_delta": difference(neutral, zero, "legacyFrame"),
        "metal_neutral_vs_zero_mean_rgb_delta": difference(neutral, zero, "metalFrame"),
        "metal_left_vs_right_mean_rgb_delta": difference(left, right, "metalFrame"),
    }
    # Provisional smoke thresholds on 8-bit RGB, not fidelity targets.
    ok = (metrics["legacy_neutral_vs_zero_mean_rgb_delta"] <= 1.0
          and metrics["metal_neutral_vs_zero_mean_rgb_delta"] >= 2.0
          and metrics["metal_left_vs_right_mean_rgb_delta"] >= 2.0)
    print(json.dumps({"passed": ok, **metrics}, indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
