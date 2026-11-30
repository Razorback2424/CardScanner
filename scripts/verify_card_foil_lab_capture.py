#!/usr/bin/env python3
"""Opt-in visual smoke check of actual CardFoilLab simctl screenshots.

Requires Pillow (pip install Pillow). Run ui_build_and_shoot.sh for each
preset using the same dedicated simulator, orientation, appearance and
accessibility settings; save each capture in its own ARTIFACTS_DIR.
Reads files only. Not a physical-material calibration or GPU timing test.
"""
import argparse
import json
import math
from pathlib import Path

from PIL import Image, ImageChops, ImageStat


MODELS = {"material": ("Material", "materialCompiled", ""),
          "slice2": ("Slice 2", "slice2Compiled", "slice2-")}
TILTS = {"neutral": (0, 0), "zero-intensity": (0, 0),
         "tilt-left": (-1, 0.5), "tilt-right": (1, -0.5)}
HOLO_DEFAULTS = {"roughness": 0.36, "spectralStrength": 0.82,
                 "anisotropy": 0.38, "highlightWidth": 0.13,
                 "grainStrength": 0.12, "diffractionCycles": 2.6,
                 "grainFrequency": 24, "fresnelStrength": 0.65}


def near(value, expected):
    return (type(value) in (int, float) and math.isfinite(value)
            and math.isclose(value, expected, rel_tol=0, abs_tol=1e-5))


def validate_marker(marker, preset, model):
    label, compiled_key, prefix = MODELS[model]
    if (marker.get("schemaVersion") != 2
            or marker.get("cardFoilLabReady") is not True
            or marker.get("shaderCompiled") is not True
            or marker.get(compiled_key) is not True):
        raise ValueError("Missing v2 marker or selected SwiftUI shader did not compile")
    expected = {"preset": prefix + preset, "shaderModel": label,
                "renderedModel": label, "reference": "Legacy", "material": "Holo"}
    for key, value in expected.items():
        if marker.get(key) != value:
            raise ValueError(f"{key}: expected {value!r}, got {marker.get(key)!r}")
    for key in ("reduceMotion", "reduceTransparency"):
        if marker.get(key) is not False:
            raise ValueError(f"{key}: disable accessibility overrides on the dedicated QA simulator")
    roll, pitch = TILTS[preset]
    uniforms = {**HOLO_DEFAULTS, "roll": roll, "pitch": pitch,
                "intensity": 0 if preset == "zero-intensity" else 0.70}
    for key, value in uniforms.items():
        if not near(marker.get(key), value):
            raise ValueError(f"{key}: expected {value}, got {marker.get(key)!r}")
    scale = marker.get("scale")
    if type(scale) not in (int, float) or not math.isfinite(scale) or scale <= 0:
        raise ValueError("Invalid display scale")
    for key in ("legacyFrame", "metalFrame"):
        frame = marker.get(key)
        if (not isinstance(frame, list) or len(frame) != 4
                or any(type(v) not in (int, float) or not math.isfinite(v) for v in frame)
                or min(frame[2:]) <= 0):
            raise ValueError(f"Invalid {key}")


def capture(path, preset, model):
    marker = json.loads((path / "card-foil-lab-ready.json").read_text())
    try:
        validate_marker(marker, preset, model)
    except ValueError as error:
        raise ValueError(f"{path}: {error}") from error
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
    parser.add_argument("--model", required=True, choices=MODELS)
    args = parser.parse_args()
    neutral_meta, neutral = capture(args.neutral, "neutral", args.model)
    zero_meta, zero = capture(args.zero, "zero-intensity", args.model)
    left_meta, left = capture(args.left, "tilt-left", args.model)
    right_meta, right = capture(args.right, "tilt-right", args.model)
    for marker in (zero_meta, left_meta, right_meta):
        if any(marker[key] != neutral_meta[key]
               for key in ("scale", "legacyFrame", "metalFrame")):
            raise ValueError("Capture geometry or display scale changed")
    metrics = {
        "legacy_neutral_vs_zero_mean_rgb_delta": difference(neutral, zero, "legacyFrame"),
        "metal_neutral_vs_zero_mean_rgb_delta": difference(neutral, zero, "metalFrame"),
        "metal_left_vs_right_mean_rgb_delta": difference(left, right, "metalFrame"),
    }
    # Provisional smoke thresholds on 8-bit RGB, not fidelity targets.
    ok = (metrics["legacy_neutral_vs_zero_mean_rgb_delta"] <= 1.0
          and metrics["metal_neutral_vs_zero_mean_rgb_delta"] >= 2.0
          and metrics["metal_left_vs_right_mean_rgb_delta"] >= 2.0)
    print(json.dumps({"passed": ok, "model": args.model, **metrics}, indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
