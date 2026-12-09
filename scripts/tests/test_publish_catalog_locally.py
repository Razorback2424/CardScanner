"""Freeze-record safety for scripts/publish_catalog_locally.sh (audit D9, R9).

A fake `gh` stands in for GitHub; nothing here reaches the network.
"""
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "publish_catalog_locally.sh"
FAKE_GH = r'''#!/usr/bin/env python3
import os, sys
log = os.environ["FAKE_GH_LOG"]
args = sys.argv[1:]
with open(log, "a") as handle:
    handle.write(" ".join(args) + "\n")
path = next((a for a in args if a.startswith("repos/")), "")
if "-X" in args:
    sys.exit(0)
if "/actions/workflows/" in path and path.count("/") == 5:
    if path.rsplit("/", 1)[1] == os.environ.get("FAKE_GH_FAIL_WORKFLOW"):
        sys.exit(1)
    print(os.environ.get("FAKE_GH_STATE", "active"))
    sys.exit(0)
sys.exit(1)  # environments and anything else are unavailable
'''


class FreezeRecordTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        self.evidence = root / "evidence"
        self.evidence.mkdir()
        bin_dir = root / "bin"
        bin_dir.mkdir()
        gh = bin_dir / "gh"
        gh.write_text(FAKE_GH)
        gh.chmod(gh.stat().st_mode | stat.S_IEXEC)
        self.log = root / "gh.log"
        self.env = dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}", FAKE_GH_LOG=str(self.log),
                        CATALOG_EVIDENCE_ROOT=str(self.evidence))

    def tearDown(self):
        self.temp.cleanup()

    def run_script(self, *args, **env):
        return subprocess.run(["bash", str(SCRIPT), *args], env={**self.env, **env},
                              capture_output=True, text=True, timeout=60)

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def state_files(self):
        state = self.evidence / ".github-write-freeze"
        return sorted(p.name for p in state.iterdir()) if state.exists() else []

    def test_a_failed_state_read_records_nothing_and_disables_nothing(self):
        result = self.run_script("freeze", FAKE_GH_FAIL_WORKFLOW="magic-catalog.yml")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("could not record workflows.json completely", result.stderr)
        self.assertEqual(self.state_files(), [], "no partial or empty record may survive")
        self.assertFalse(any("-X PUT" in call for call in self.calls()))
        self.assertFalse((self.evidence / ".production-lock").exists())

    def test_an_interrupted_freeze_keeps_a_complete_record_that_thaw_can_restore(self):
        result = self.run_script("freeze")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("could not read r2-catalog-production; nothing was changed for it", result.stderr)
        self.assertEqual(self.state_files(), ["workflows.json"])
        record = json.loads((self.evidence / ".github-write-freeze/workflows.json").read_text())
        self.assertEqual(len(record), 6)
        self.assertEqual(set(record.values()), {"active"})
        self.assertEqual(sum("/disable" in call for call in self.calls()), 6)
        self.assertFalse((self.evidence / ".production-lock").exists())
        # Thaw skips environments that were never changed and re-enables the workflows.
        self.log.unlink()
        result = self.run_script("thaw", FAKE_GH_STATE="active")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sum("/enable" in call for call in self.calls()), 6)
        self.assertFalse((self.evidence / ".github-write-freeze").exists())

    def test_an_incomplete_record_from_an_older_freeze_is_never_trusted(self):
        state = self.evidence / ".github-write-freeze"
        state.mkdir()
        (state / "workflows.json").write_text('{"magic-catalog.yml": ""}')
        for command in ("freeze", "thaw"):
            result = self.run_script(command)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("is not a complete freeze record", result.stderr)
        self.assertFalse(any("-X PUT" in call for call in self.calls()))

    def test_freeze_and_thaw_wait_for_a_publication_holding_the_lock(self):
        (self.evidence / ".production-lock").mkdir()
        (self.evidence / ".github-write-freeze").mkdir()
        for command in ("freeze", "thaw"):
            result = self.run_script(command)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(".production-lock", result.stderr)
        self.assertEqual(self.calls(), [])
        self.assertTrue((self.evidence / ".production-lock").exists(), "another holder's lock is never removed")

    def test_the_firebase_credential_file_is_not_written_under_the_evidence_root(self):
        text = SCRIPT.read_text()
        self.assertIn('service_account=$(mktemp "${TMPDIR:-/tmp}/firebase-service-account.XXXXXX")', text)
        self.assertNotIn('mktemp "$work/firebase-service-account', text)


if __name__ == "__main__":
    unittest.main()
