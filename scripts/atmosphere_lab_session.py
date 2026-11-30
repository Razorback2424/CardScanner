#!/usr/bin/env python3
"""Drive ONE running Artwork Atmosphere Lab process through many captures.

The comprehensive CI path (`ui_build_and_shoot.sh`) terminates and relaunches
the app for every capture. This fast path launches the lab once with
`-ui_atmosphere_control_path` and then writes successive control requests.
Each capture waits for a readiness marker carrying the same request id AND
every requested parameter (renderer, phase, derivative edge, crop, preblur,
motion, fixture digest), re-checks the marker after the screenshot, and keeps
the same on-disk layout that `validate_atmosphere_evidence.py` checks.

Simulator evidence only: nothing here measures iPhone GPU cost or battery.
"""
import argparse
import hashlib
import json
import math
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

PHASES = ("0", "1.5707963267948966", "3.141592653589793", "4.71238898038469", "6.283185307179586")
RENDERERS = ("legacy", "imageWarpSilk", "imageWarpBloom", "imageWarpDepth", "metalSilk", "metalBloom", "metalDepth")
DEFAULT_EDGE = {"imageWarpSilk": 16, "imageWarpBloom": 64}
# Mirrors ArtworkAtmosphereLab.profile(for:): (intensity, warp, speed).
PROFILE = {"imageWarpSilk": (0.88, 0.12, 0.65), "imageWarpBloom": (0.94, 0.22, 0.85),
           "imageWarpDepth": (0.90, 0.16, 0.75), "metalSilk": (0.90, 0.12, 0.65),
           "metalBloom": (0.96, 0.18, 0.85), "metalDepth": (0.92, 0.16, 0.75)}
SOURCE_VARIANTS = {"edge16": dict(edge=16), "edge32": dict(edge=32), "full": dict(crop="full"),
                   "interior": dict(crop="interior"), "preblur": dict(preblur=True)}
BUNDLE = "com.seankeller.CardScanner"
SCRIPTS = Path(__file__).resolve().parent


def sh(*args, **kw):
    return subprocess.run(list(args), check=True, text=True, capture_output=True, **kw).stdout.strip()


class Session:
    def __init__(self, device, display, delay, timings):
        self.device, self.display, self.delay, self.timings = device, display, delay, timings
        self.container = Path(sh("xcrun", "simctl", "get_app_container", device, BUNDLE, "data"))
        self.docs = self.container / "Documents"
        self.docs.mkdir(parents=True, exist_ok=True)
        self.control = self.docs / "artwork-atmosphere-control.json"
        self.marker = self.docs / "artwork-atmosphere-ui-ready.json"
        self.request = 0
        self.fixtures = {}
        self.library, self.library_sha = None, "default"

    def load_metal(self, source):
        """Compile a .metal file outside Xcode and hot-load it into the session."""
        t = time.monotonic()
        target = self.docs / f"session-shaders-{int(time.time() * 1000)}.metallib"
        sh("xcrun", "-sdk", "iphonesimulator", "metal", "-target", "air64-apple-ios18.0-simulator",
           "-fmetal-math-mode=fast", "-fmetal-math-fp32-functions=fast", str(source), "-o", str(target))
        self.library, self.library_sha = target, hashlib.sha256(target.read_bytes()).hexdigest()
        self.timings.append(("metallib", time.monotonic() - t))

    def stage_fixture(self, fixture, source):
        target = self.docs / f"session-{fixture['slug']}{source.suffix}"
        shutil.copyfile(source, target)
        self.fixtures[fixture["slug"]] = (target, fixture)

    def launch(self):
        t = time.monotonic()
        subprocess.run(["xcrun", "simctl", "terminate", self.device, BUNDLE], capture_output=True)
        for path in (self.control, self.marker):
            path.unlink(missing_ok=True)
        sh("xcrun", "simctl", "launch", self.device, BUNDLE, "-ui_debug_route", "ArtworkAtmosphereLab",
           "-ui_debug_state", "legacy", "-ui_debug_ready_path", str(self.marker),
           "-ui_atmosphere_control_path", str(self.control))
        self.timings.append(("launch", time.monotonic() - t))

    def apply(self, slug, renderer, phase=0.0, edge=0, crop="cardAware", preblur=False, motion=False, **extra):
        path, fixture = self.fixtures[slug]
        self.request += 1
        request = dict(requestID=self.request, renderer=renderer, phase=float(phase), edge=edge, crop=crop,
                       preblur=preblur, motion=motion, artworkPath=str(path), fixtureID=slug,
                       fixtureLabel=fixture["name"], **extra)
        if self.library:
            request["shaderLibraryPath"] = str(self.library)
        tmp = self.control.with_suffix(".tmp")
        tmp.write_text(json.dumps(request))
        tmp.replace(self.control)
        expected_edge = edge or DEFAULT_EDGE.get(renderer, 32)
        t, deadline, last = time.monotonic(), time.monotonic() + 60, None
        while time.monotonic() < deadline:
            last = self.read_marker()
            if last and last.get("shaderLibrary") == self.library_sha and self.matches(last, request, fixture, expected_edge):
                self.timings.append(("ready", time.monotonic() - t))
                return request, fixture, expected_edge
            if last and last.get("controlRequestID") == request["requestID"] and last.get("shaderFailed"):
                raise RuntimeError(f"Shader failed to compile for request {self.request}: {last}")
            time.sleep(0.03)
        raise RuntimeError(f"Request {self.request} did not settle: {last}")

    def read_marker(self):
        try:
            return json.loads(self.marker.read_text())
        except (FileNotFoundError, json.JSONDecodeError):
            return None

    @staticmethod
    def matches(m, request, fixture, edge):
        phase_ok = request["motion"] or (
            math.isclose(m.get("requestedPhase", -1), request["phase"], abs_tol=1e-7)
            and abs(math.remainder(m.get("fixedPhase", -9) - request["phase"], 2 * math.pi)) < 1e-6)
        defaults = dict(zip(("intensity", "warp", "speed"), PROFILE.get(request["renderer"], (0.85, 0.24, 1.0))))
        tuning_ok = all(math.isclose(m.get(k, -1), request.get(k, v), abs_tol=1e-9) for k, v in defaults.items())
        return (tuning_ok and m.get("controlRequestID") == request["requestID"] and m.get("artworkAtmosphereReady") is True
                and m.get("renderer") == request["renderer"] and m.get("readiness") == "ready"
                and m.get("shaderPrepared") is True and m.get("shaderFailed") is False
                and m.get("fixture") == "local" and m.get("fixtureID") == fixture["slug"]
                and m.get("fixtureSHA256") == fixture["sha256"] and m.get("hasArtwork") is True
                and m.get("derivativeEdge") == edge and m.get("cropMode") == request["crop"]
                and m.get("preblur") == request["preblur"] and phase_ok
                and m.get("motionRequested") == request["motion"] and m.get("motionActive") == request["motion"])

    def capture(self, folder, **request):
        folder.mkdir(parents=True, exist_ok=True)
        req, fixture, edge = self.apply(**request)
        time.sleep(self.delay)
        t = time.monotonic()
        with tempfile.TemporaryDirectory() as staging:  # simctl cannot write to removable volumes
            shot = Path(staging) / "s.png"
            sh("xcrun", "simctl", "io", self.device, "screenshot", "--type=png", f"--display={self.display}", str(shot))
            shutil.move(shot, folder / "ui-latest.png")
        self.timings.append(("screenshot", time.monotonic() - t))
        after = self.read_marker()
        if not (after and after.get("shaderLibrary") == self.library_sha and self.matches(after, req, fixture, edge)):
            raise RuntimeError(f"State changed during capture {folder}: {after}")
        (folder / "artwork-atmosphere-ready.json").write_text(json.dumps(after, sort_keys=True))
        (folder / "ui-latest.json").write_text(json.dumps(dict(mode="session", device=self.device,
            request=req, timestamp=time.strftime("%Y-%m-%dT%H:%M:%S")), indent=2))
        return after

    def record(self, folder, seconds):
        t = time.monotonic()
        subprocess.run([sys.executable, str(SCRIPTS / "record_atmosphere_motion.py"), "--device", self.device,
                        "--display", str(self.display), "--output", str(folder / "motion.mp4"),
                        "--seconds", str(seconds)], check=True)
        self.timings.append(("record", time.monotonic() - t))


def full_matrix(session, root, fixtures_dir, manifest, only=None):
    for fixture in manifest:
        if only and fixture["slug"] not in only:
            continue
        slug = fixture["slug"]
        session.stage_fixture(fixture, fixtures_dir / fixture["filename"])
        for renderer in RENDERERS:
            for phase in PHASES[:1] if renderer == "legacy" else PHASES:
                session.capture(root / "atmosphere-captures" / slug / renderer / phase,
                                slug=slug, renderer=renderer, phase=float(phase))
            if renderer != "legacy":
                folder = root / "atmosphere-motion" / slug / renderer
                session.capture(folder, slug=slug, renderer=renderer, motion=True)
                seconds = 8
                if slug == "pokemon-pikachu":
                    seconds = {"imageWarpBloom": 41, "metalDepth": 46}.get(renderer, 8)
                session.record(folder, seconds)
        for name, variant in SOURCE_VARIANTS.items():
            args = dict(edge=64, crop="cardAware", preblur=False)
            args.update(variant)
            session.capture(root / "atmosphere-source-comparisons" / slug / name,
                            slug=slug, renderer="imageWarpBloom", **args)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--device", required=True)
    ap.add_argument("--display", default="1")
    ap.add_argument("--fixtures", required=True, type=Path, help="directory with manifest.json")
    ap.add_argument("--output", required=True, type=Path)
    ap.add_argument("--delay", type=float, default=1.0, help="settle seconds after the matching marker")
    ap.add_argument("--matrix", action="store_true", help="capture the complete CI evidence matrix")
    ap.add_argument("--cards", nargs="*", help="limit --matrix to these fixture slugs")
    ap.add_argument("--metal", type=Path, help="hot-load this .metal source instead of the bundled shaders")
    ap.add_argument("--plan", type=Path, help="JSON list of ad-hoc captures: {name, slug, renderer, phase, "
                    "edge, crop, preblur, motion, seconds, intensity, warp, speed, blur}")
    args = ap.parse_args()
    manifest = json.loads((args.fixtures / "manifest.json").read_text())
    for fixture in manifest:
        digest = hashlib.sha256((args.fixtures / fixture["filename"]).read_bytes()).hexdigest()
        if digest != fixture["sha256"]:
            raise SystemExit(f"Fixture digest mismatch: {fixture['slug']}")
    args.output.mkdir(parents=True, exist_ok=True)
    timings = []
    session = Session(args.device, args.display, args.delay, timings)
    started = time.monotonic()
    session.launch()
    if args.metal:
        session.load_metal(args.metal)
    if args.matrix:
        full_matrix(session, args.output, args.fixtures, manifest, set(args.cards or []))
    if args.plan:
        for fixture in manifest:
            session.stage_fixture(fixture, args.fixtures / fixture["filename"])
        for item in json.loads(args.plan.read_text()):
            item = dict(item)
            name, seconds = item.pop("name"), item.pop("seconds", 0)
            folder = args.output / "iterations" / name
            session.capture(folder, **item)
            if item.get("motion"):
                session.record(folder, seconds or 8)
    summary = {}
    for kind, value in timings:
        entry = summary.setdefault(kind, dict(count=0, total=0.0, max=0.0))
        entry["count"] += 1
        entry["total"] = round(entry["total"] + value, 3)
        entry["max"] = round(max(entry["max"], value), 3)
    summary["wall"] = round(time.monotonic() - started, 3)
    summary["settleDelayPerCapture"] = args.delay
    (args.output / "session-timings.json").write_text(json.dumps(summary, indent=2))
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
