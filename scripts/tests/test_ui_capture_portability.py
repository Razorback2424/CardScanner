"""Exercise the real capture scripts without Xcode, simulator data, or ripgrep."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

class UICapturePortabilityTests(unittest.TestCase):
    def test_ready_marker_and_failed_shader(self):
        # Use an explicit tool directory, not the host's PATH. No rg.
        for failure in (False, True):
            with self.subTest(shader_failure=failure), tempfile.TemporaryDirectory() as tmp:
                base = Path(tmp)
                tools = base / "tools"
                tools.mkdir()
                for name in ("bash", "grep", "mkdir", "dirname", "rm", "cp", "mv", "mktemp", "seq", "sleep"):
                    source = shutil.which(name)
                    self.assertIsNotNone(source, name)
                    (tools / name).symlink_to(source)
                (tools / "python3").symlink_to(sys.executable)
                container = base / "container"
                documents = container / "Documents"
                documents.mkdir(parents=True)
                app = base / "Fake.app"
                app.mkdir()
                artifacts = base / "artifacts"
                marker = documents / "artwork-atmosphere-ui-ready.json"
                # A stale marker from the previous process must be removed.
                marker.write_text('{"artworkAtmosphereReady":true,"renderer":"old"}')
                xcrun = tools / "xcrun"
                xcrun.write_text("""#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args = sys.argv[2:]
if args[0] == 'get_app_container':
    print(os.environ['MOCK_CONTAINER'])
elif args[0] == 'terminate':
    # Previous process writes once more as it exits.
    (Path(os.environ['MOCK_CONTAINER']) / 'Documents/artwork-atmosphere-ui-ready.json').write_text('stale')
elif args[0] == 'launch':
    marker = Path(args[args.index('-ui_debug_ready_path') + 1])
    if marker.exists():
        sys.exit('stale marker was not removed after termination')
    failed = os.environ['MOCK_SHADER_FAILURE'] == '1'
    marker.write_text(json.dumps({'artworkAtmosphereReady': True, 'renderer': 'metal',
        'shaderPrepared': not failed, 'shaderFailed': failed, 'hasArtwork': True, 'fixture': 'warm'}))
elif args[0] == 'io':
    if '--display=1' not in args:
        sys.exit('Cannot choose between 2 displays; explicit primary display required')
    Path(args[-1]).write_bytes(b'mock screenshot')
""")
                xcrun.chmod(0o755)
                env = {**os.environ, "PATH": str(tools), "MOCK_CONTAINER": str(container),
                       "MOCK_SHADER_FAILURE": str(int(failure)), "UI_DEVICE_ID": "mock-device",
                       "UI_PREBUILT_APP_PATH": str(app), "UI_PRESERVE_APP_DATA": "1",
                       "UI_USE_INSTALLED_APP": "0", "ARTIFACTS_DIR": str(artifacts),
                       "UI_CAPTURE_DELAY_SECONDS": "0", "UI_SCREENSHOT_DISPLAY": "1", "TMPDIR": str(base)}
                # Remove optional caller overrides so the fixture is hermetic.
                for key in ("UI_DEVICE_SET", "UI_ATMOSPHERE_ARTWORK_SOURCE", "UI_CENTERING_EXPECTED_SHA256"):
                    env.pop(key, None)
                result = subprocess.run([str(tools / "bash"), str(ROOT / "scripts/ui_build_and_shoot.sh"),
                                         "test", "test.bundle", "ArtworkAtmosphereLab", "metal"],
                                        env=env, text=True, capture_output=True, timeout=10)
                self.assertNotIn("rg: command not found", result.stderr)
                evidence = artifacts / "artwork-atmosphere-ready.json"
                self.assertTrue(evidence.is_file(), result.stderr)
                self.assertEqual(json.loads(evidence.read_text())["renderer"], "metal")
                if failure:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("Requested atmosphere renderer did not prepare", result.stderr)
                    self.assertFalse((artifacts / "ui-latest.png").exists())
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertTrue((artifacts / "ui-latest.png").is_file())
                    self.assertTrue((artifacts / "ui-latest.json").is_file())

if __name__ == "__main__":
    unittest.main()
