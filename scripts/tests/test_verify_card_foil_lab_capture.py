"""Foil capture evidence validation; synthetic images are test data, not GPU evidence."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

from PIL import Image

SCRIPT = Path(__file__).resolve().parents[1] / "verify_card_foil_lab_capture.py"
spec = importlib.util.spec_from_file_location("foil_capture", SCRIPT)
foil = importlib.util.module_from_spec(spec)
spec.loader.exec_module(foil)


def marker(model="material", preset="neutral"):
    label, compiled, prefix = foil.MODELS[model]
    roll, pitch = foil.TILTS[preset]
    return {
        "schemaVersion": 2, "cardFoilLabReady": True, "shaderCompiled": True,
        "slice2Compiled": model == "slice2", "materialCompiled": model == "material",
        "shaderModel": label, "renderedModel": label, "reference": "Legacy",
        "material": "Holo", "preset": prefix + preset,
        "reduceMotion": False, "reduceTransparency": False,
        "scale": 1, "legacyFrame": [0, 0, 100, 140], "metalFrame": [100, 0, 100, 140],
        "roll": roll, "pitch": pitch, "intensity": 0 if preset == "zero-intensity" else 0.70,
        **foil.HOLO_DEFAULTS,
    }


class FoilCaptureTests(unittest.TestCase):
    def test_each_model_can_pass_with_other_compiler_failed(self):
        for model in foil.MODELS:
            for preset in foil.TILTS:
                foil.validate_marker(marker(model, preset), preset, model)

    def test_wrong_model_and_fallback_cannot_pass(self):
        with self.assertRaises(ValueError):
            foil.validate_marker(marker("slice2"), "neutral", "material")
        for key, value in (("renderedModel", "Legacy"), ("materialCompiled", False),
                           ("shaderCompiled", 1), ("reference", "Slice 2"),
                           ("schemaVersion", 1), ("material", "Foil")):
            with self.subTest(key=key), self.assertRaises(ValueError):
                foil.validate_marker(dict(marker(), **{key: value}), "neutral", "material")

    def test_exact_tilt_and_tuning(self):
        for key, value in (("pitch", 0), ("roll", 1), ("roughness", .5),
                           ("spectralStrength", .3), ("grainStrength", .12),
                           ("fresnelStrength", float("nan")), ("intensity", True)):
            with self.subTest(key=key), self.assertRaises(ValueError):
                foil.validate_marker(dict(marker(preset="tilt-left"), **{key: value}),
                                     "tilt-left", "material")

    def test_missing_and_invalid_metadata_rejected(self):
        for key in ("reference", "pitch", "grainFrequency", "reduceMotion", "scale"):
            record = marker()
            record.pop(key)
            with self.subTest(key=key), self.assertRaises(ValueError):
                foil.validate_marker(record, "neutral", "material")
        for key, value in (("scale", 0), ("metalFrame", [0, 0, -1, 140]),
                           ("legacyFrame", [0, float("inf"), 100, 140])):
            with self.subTest(key=key), self.assertRaises(ValueError):
                foil.validate_marker(dict(marker(), **{key: value}), "neutral", "material")

    def test_capture_and_pixel_delta(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            results = {}
            for preset, color in (("neutral", 30), ("zero-intensity", 0),
                                  ("tilt-left", 10), ("tilt-right", 40)):
                folder = root / preset
                folder.mkdir()
                (folder / "card-foil-lab-ready.json").write_text(json.dumps(marker(preset=preset)))
                image = Image.new("RGB", (200, 140), (0, 0, 0))
                image.paste((color, color, color), (100, 0, 200, 140))
                image.save(folder / "ui-latest.png")
                _, results[preset] = foil.capture(folder, preset, "material")
            self.assertEqual(foil.difference(results["neutral"], results["zero-intensity"], "legacyFrame"), 0)
            self.assertEqual(foil.difference(results["neutral"], results["zero-intensity"], "metalFrame"), 30)
            self.assertEqual(foil.difference(results["tilt-left"], results["tilt-right"], "metalFrame"), 30)


if __name__ == "__main__":
    unittest.main()
