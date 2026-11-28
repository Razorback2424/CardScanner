"""Offline unit tests for Stage 2 seven-day dual-host validation ledger."""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import stage2_parallel_ledger as ledger  # noqa: E402


def _make_run(
    run_id: int,
    workflow: str,
    created_at: str,
    *,
    event: str = "schedule",
    status: str = "completed",
    conclusion: str | None = "success",
    branch: str = "main",
) -> dict:
    return {
        "id": run_id,
        "path": f".github/workflows/{workflow}",
        "event": event,
        "status": status,
        "conclusion": conclusion,
        "head_branch": branch,
        "head_sha": "c93430345ce509dfc7349387ef331cd3944d8d59",
        "created_at": created_at,
        "html_url": f"https://github.com/Razorback2424/CardScanner/actions/runs/{run_id}",
    }


class Stage2ParallelLedgerTests(unittest.TestCase):
    def test_window_remains_in_progress_until_168_hours_and_seven_price_days(self):
        anchor = datetime(2026, 11, 28, 15, 38, 7, tzinfo=timezone.utc)
        runs = [
            _make_run(100, "yugioh-catalog.yml", "2026-11-28T15:10:18Z", event="workflow_dispatch"),
            _make_run(101, "pokemon-catalog.yml", "2026-11-28T15:34:04Z"),
            _make_run(102, "r2-rollback-readiness.yml", "2026-11-28T15:37:40Z", event="workflow_dispatch"),
            # Prior run before anchor must be excluded.
            _make_run(99, "yugioh-catalog.yml", "2026-11-28T08:58:32Z", conclusion="failure"),
            # Non-main PR run must be excluded.
            _make_run(98, "pokemon-catalog.yml", "2026-11-28T16:00:00Z", branch="feature/test", conclusion="failure"),
        ]
        report = ledger.evaluate_parallel_window(runs, now=anchor + timedelta(hours=2))
        self.assertEqual(report["gateStatus"], "IN_PROGRESS")
        self.assertEqual(report["summary"]["failedRuns"], 0)
        self.assertEqual(report["summary"]["totalRunsInWindow"], 3)
        self.assertEqual(report["summary"]["distinctPriceDays"], 1)

    def test_any_failed_tracked_run_or_missed_complete_day_marks_gate_failed(self):
        anchor = datetime(2026, 11, 28, 15, 38, 7, tzinfo=timezone.utc)
        runs = [
            _make_run(100, "yugioh-catalog.yml", "2026-11-28T15:10:18Z"),
            _make_run(101, "r2-rollback-readiness.yml", "2026-11-28T15:37:40Z"),
            _make_run(102, "yugioh-catalog.yml", "2026-11-29T01:23:00Z", conclusion="failure"),
        ]
        report = ledger.evaluate_parallel_window(runs, now=anchor + timedelta(hours=12))
        self.assertEqual(report["gateStatus"], "FAILED")
        self.assertEqual(report["summary"]["failedRuns"], 1)

        # Missing a complete intermediate UTC day also marks gate FAILED (never false-green).
        no_nov29 = [
            _make_run(100, "yugioh-catalog.yml", "2026-11-28T15:10:18Z"),
            _make_run(101, "r2-rollback-readiness.yml", "2026-11-28T15:37:40Z"),
            _make_run(103, "yugioh-catalog.yml", "2026-11-30T01:23:00Z"),
        ]
        report_gap = ledger.evaluate_parallel_window(no_nov29, now=datetime(2026, 11, 30, 12, 0, tzinfo=timezone.utc))
        self.assertEqual(report_gap["gateStatus"], "FAILED")
        self.assertEqual(report_gap["summary"]["missingCompletePriceDays"], ["2026-11-29"])

    def test_full_seven_days_with_zero_failures_passes_and_renders_markdown(self):
        anchor = datetime(2026, 11, 28, 15, 38, 7, tzinfo=timezone.utc)
        runs = [
            _make_run(200, "r2-rollback-readiness.yml", "2026-11-28T15:37:40Z"),
            _make_run(201, "r2-cache-verification.yml", "2026-12-01T12:00:00Z"),
        ]
        for day_offset in range(8):
            day = (anchor + timedelta(days=day_offset)).strftime("%Y-%m-%d")
            ts = f"{day}T19:23:00Z" if day_offset == 0 else f"{day}T07:23:00Z"
            runs.append(_make_run(300 + day_offset, "yugioh-catalog.yml", ts))

        report = ledger.evaluate_parallel_window(runs, now=anchor + timedelta(hours=168, minutes=1))
        self.assertEqual(report["gateStatus"], "PASSED")
        self.assertEqual(report["summary"]["failedRuns"], 0)
        self.assertEqual(report["summary"]["missingCompletePriceDays"], [])
        self.assertGreaterEqual(report["summary"]["distinctPriceDays"], 7)

        md = ledger.render_markdown(report)
        self.assertIn("`PASSED`", md)
        self.assertIn("`2026-11-28`", md)
        self.assertIn("`46158438489`", md)

        with tempfile.TemporaryDirectory() as tmp:
            in_path = Path(tmp) / "runs.json"
            out_path = Path(tmp) / "ledger.md"
            import json

            in_path.write_text(json.dumps({"workflow_runs": runs}), encoding="utf-8")
            rc = ledger.main(["--input-json", str(in_path), "--now", "2026-12-05T16:00:00Z", "--write", str(out_path)])
            self.assertEqual(rc, 0)
            self.assertIn("`PASSED`", out_path.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
