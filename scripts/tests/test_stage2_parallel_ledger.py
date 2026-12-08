#!/usr/bin/env python3
"""Unit and workflow-contract tests for scripts/stage2_parallel_ledger.py."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import stage2_parallel_ledger as ledger  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[2]


def _make_yugioh_run(
    run_id: int,
    created_at: str,
    *,
    status: str = "completed",
    conclusion: str = "success",
    publish_conclusion: str = "success",
    publish_step_conclusion: str = "success",
    enforce_step_conclusion: str = "skipped",
    inventory_conclusion: str = "success",
    firebase_conclusion: str = "success",
    firebase_steps_ok: bool = True,
) -> dict:
    jobs = []
    if publish_conclusion != "ABSENT":
        jobs.append({
            "name": ledger.YUGIOH_PUBLISH_JOB,
            "status": "completed" if status == "completed" else status,
            "conclusion": None if status != "completed" else publish_conclusion,
            "steps": [
                {"name": ledger.YUGIOH_PUBLISH_STEP, "conclusion": publish_step_conclusion},
                {"name": ledger.YUGIOH_ENFORCE_STEP, "conclusion": enforce_step_conclusion},
            ],
        })
    if inventory_conclusion != "ABSENT":
        jobs.append({
            "name": ledger.YUGIOH_INVENTORY_JOB,
            "status": "completed" if status == "completed" else status,
            "conclusion": None if status != "completed" else inventory_conclusion,
            "steps": [],
        })
    if firebase_conclusion != "ABSENT":
        fb_steps = [
            {"name": step_name, "conclusion": "success" if firebase_steps_ok else "failure"}
            for step_name in ledger.YUGIOH_FIREBASE_REQUIRED_STEPS
        ]
        jobs.append({
            "name": ledger.YUGIOH_FIREBASE_JOB,
            "status": "completed" if status == "completed" else status,
            "conclusion": None if status != "completed" else firebase_conclusion,
            "steps": fb_steps,
        })
    return {
        "id": run_id,
        "path": ".github/workflows/yugioh-catalog.yml",
        "head_branch": "main",
        "status": status,
        "conclusion": None if status != "completed" else conclusion,
        "created_at": created_at,
        "html_url": f"https://github.com/{ledger.DEFAULT_REPO}/actions/runs/{run_id}",
        "jobs": jobs,
    }


def _make_readiness_report(
    checked_at: str,
    *,
    status: str = "ready",
    rollback_ready: bool = True,
    hard_failed: bool = False,
    failures: list | None = None,
    quota_mode: str = "strict",
) -> dict:
    return {
        "status": status,
        "rollbackReady": rollback_ready,
        "hardFailed": hard_failed,
        "failures": [] if failures is None else failures,
        "checkedAt": checked_at,
        "checks": {
            "parity": {"status": "passed"},
            "certificate": {"status": "passed"},
            "storageHeadroom": {"status": "passed", "quotaMode": quota_mode},
            "bandwidthHeadroom": {"status": "passed", "quotaMode": quota_mode},
        },
    }


def _make_readiness_run(
    run_id: int,
    created_at: str,
    *,
    status: str = "completed",
    conclusion: str = "success",
    rehearsal_status: str = "completed",
    rehearsal_conclusion: str = "success",
    live_status: str = "completed",
    live_conclusion: str = "success",
    ledger_status: str | None = None,
    readiness_report: dict | None = None,
    omit_report: bool = False,
) -> dict:
    jobs = [
        {
            "name": ledger.READINESS_REHEARSAL_JOB,
            "status": rehearsal_status,
            "conclusion": None if rehearsal_status != "completed" else rehearsal_conclusion,
        },
        {
            "name": ledger.READINESS_LIVE_JOB,
            "status": live_status,
            "conclusion": None if live_status != "completed" else live_conclusion,
        },
    ]
    if ledger_status is not None:
        jobs.append({
            "name": ledger.READINESS_LEDGER_JOB,
            "status": ledger_status,
            "conclusion": None if ledger_status != "completed" else "success",
        })
    run = {
        "id": run_id,
        "path": ".github/workflows/r2-rollback-readiness.yml",
        "head_branch": "main",
        "status": status,
        "conclusion": None if status != "completed" else conclusion,
        "created_at": created_at,
        "html_url": f"https://github.com/{ledger.DEFAULT_REPO}/actions/runs/{run_id}",
        "jobs": jobs,
    }
    if not omit_report:
        run["readinessReport"] = (
            _make_readiness_report(created_at) if readiness_report is None else readiness_report
        )
    return run


def _make_cache_report(
    checked_at: str,
    *,
    matched_rules: int = 4,
    total_rules: int = 4,
    cleaned_up: bool = True,
) -> dict:
    return {
        "origin": "https://catalog-staging.scan-stash.com",
        "checkedAt": checked_at,
        "cloudflareRulesInspection": {
            "hostname": "catalog-staging.scan-stash.com",
            "matchedRuleCount": matched_rules,
            "totalEnabledZoneRules": total_rules,
        },
        "immutable": [
            {"url": "https://catalog-staging.scan-stash.com/v1/releases/26/catalog-release.json", "status": 200, "cfCacheStatusHistory": ["MISS", "HIT"]}
        ],
        "mutable": [
            {"url": "https://catalog-staging.scan-stash.com/v1/current.json", "status": 200, "cacheControl": "no-cache"}
        ],
        "legacyV1": [
            {"url": "https://catalog-staging.scan-stash.com/market-prices/v1/index.json", "status": 200}
        ],
        "negativeCacheProbe": {
            "cleanedUp": cleaned_up,
            "afterUpload": {"status": 200},
        },
    }


def _make_cache_run(
    run_id: int,
    created_at: str,
    *,
    conclusion: str = "success",
    cache_report: dict | None = None,
    omit_report: bool = False,
) -> dict:
    run = {
        "id": run_id,
        "path": ".github/workflows/r2-cache-verification.yml",
        "head_branch": "main",
        "status": "completed",
        "conclusion": conclusion,
        "created_at": created_at,
        "html_url": f"https://github.com/{ledger.DEFAULT_REPO}/actions/runs/{run_id}",
        "jobs": [{"name": "verify-staging-cache", "status": "completed", "conclusion": conclusion}],
    }
    if not omit_report:
        run["cacheReport"] = _make_cache_report(created_at) if cache_report is None else cache_report
    return run


def _full_seven_day_runs() -> list[dict]:
    runs = [_make_cache_run(46155407293, "2026-11-28T14:34:59Z")]
    for offset in range(7):
        day = 28 + offset
        month = "11" if day <= 30 else "12"
        day_num = day if day <= 30 else day - 30
        ts = f"2026-{month}-{day_num:02d}T15:15:00Z"
        runs.append(_make_yugioh_run(46158438489 + offset, ts))
    runs.append(_make_readiness_run(46160858877, "2026-11-28T15:38:07Z"))
    return runs


class Stage2ParallelLedgerTests(unittest.TestCase):
    def test_valid_seven_day_window_passes_only_with_full_artifact_proof(self) -> None:
        summary = ledger.evaluate_parallel_window(
            _full_seven_day_runs(),
            now_iso="2026-12-05T15:38:07Z",
        )
        self.assertEqual(summary["gateStatus"], "PASSED")
        self.assertEqual(summary["verifiedCacheBaselinePasses"], 1)
        self.assertEqual(summary["verifiedPricePublishes"], 7)
        self.assertEqual(len(summary["distinctPriceDays"]), 7)
        self.assertEqual(summary["strictReadinessPasses"], 1)
        self.assertEqual(summary["activeRunCount"], 0)
        self.assertEqual(summary["failureCount"], 0)
        self.assertEqual(summary["gaps"], [])

    def test_price_runs_count_across_the_workflow_move(self) -> None:
        runs = _full_seven_day_runs()
        # The last three days publish from the dedicated workflow; the Yu-Gi-Oh!
        # workflow keeps running candidate-only builds on the same schedule.
        for index in (5, 6, 7):
            runs[index]["path"] = ".github/workflows/market-price-publication.yml"
        runs.append(_make_yugioh_run(9100, "2026-12-04T16:15:00Z", publish_conclusion="ABSENT",
                                     inventory_conclusion="ABSENT", firebase_conclusion="ABSENT"))
        summary = ledger.evaluate_parallel_window(runs, now_iso="2026-12-05T15:38:07Z")
        self.assertEqual(summary["gateStatus"], "PASSED")
        self.assertEqual(summary["verifiedPricePublishes"], 7)
        self.assertEqual(summary["failureCount"], 0)
        self.assertEqual(
            {r["workflow"] for r in summary["yugiohRuns"] if r["classification"] == "verified_enforced"},
            {"yugioh-catalog.yml", "market-price-publication.yml"})
        self.assertTrue(any(r["classification"] == "candidate_only" for r in summary["yugiohRuns"]))

    def test_candidate_only_yugioh_runs_do_not_count_toward_price_days(self) -> None:
        runs = _full_seven_day_runs()
        runs[-2] = _make_yugioh_run(
            9007,
            "2026-12-04T15:15:00Z",
            publish_conclusion="skipped",
            inventory_conclusion="skipped",
            firebase_conclusion="skipped",
        )
        summary = ledger.evaluate_parallel_window(runs, now_iso="2026-12-05T15:38:07Z")
        self.assertEqual(summary["gateStatus"], "BLOCKED")
        self.assertEqual(summary["missingPriceDays"], ["2026-12-04"])
        self.assertEqual(summary["verifiedPricePublishes"], 6)
        self.assertEqual(len(summary["distinctPriceDays"]), 6)
        self.assertEqual(summary["failureCount"], 0)
        self.assertTrue(any(r["classification"] == "candidate_only" for r in summary["yugiohRuns"]))

    def test_unverified_cache_yugioh_run_does_not_count_as_enforced(self) -> None:
        runs = _full_seven_day_runs()
        runs[-2] = _make_yugioh_run(
            9008,
            "2026-12-04T15:15:00Z",
            enforce_step_conclusion="success",
        )
        summary = ledger.evaluate_parallel_window(runs, now_iso="2026-12-05T15:38:07Z")
        self.assertEqual(summary["gateStatus"], "BLOCKED")
        self.assertEqual(summary["missingPriceDays"], ["2026-12-04"])
        self.assertEqual(summary["verifiedPricePublishes"], 6)
        self.assertEqual(summary["failureCount"], 1)
        self.assertTrue(any(r["classification"] == "unverified_cache" for r in summary["yugiohRuns"]))

        # Even if all 7 consecutive days also have verified publishes, an extra unverified_cache run blocks acceptance.
        runs_full_plus_unverified = _full_seven_day_runs() + [
            _make_yugioh_run(9098, "2026-12-04T19:15:00Z", enforce_step_conclusion="success")
        ]
        summary_extra = ledger.evaluate_parallel_window(runs_full_plus_unverified, now_iso="2026-12-05T15:38:07Z")
        self.assertEqual(summary_extra["gateStatus"], "BLOCKED")
        self.assertEqual(summary_extra["verifiedPricePublishes"], 7)
        self.assertEqual(summary_extra["missingPriceDays"], [])
        self.assertEqual(summary_extra["failureCount"], 1)
        self.assertEqual(summary_extra["failures"][0]["classification"], "unverified_cache")

    def test_failed_firebase_backup_blocks_gate(self) -> None:
        runs = _full_seven_day_runs()
        runs[-2] = _make_yugioh_run(
            9009,
            "2026-12-04T15:15:00Z",
            conclusion="failure",
            firebase_conclusion="failure",
            firebase_steps_ok=False,
        )
        summary = ledger.evaluate_parallel_window(runs, now_iso="2026-12-05T15:38:07Z")
        self.assertEqual(summary["gateStatus"], "BLOCKED")
        self.assertEqual(summary["failureCount"], 1)
        self.assertEqual(summary["failures"][0]["classification"], "failed")

    def test_advisory_and_skipped_readiness_runs_do_not_count_as_strict(self) -> None:
        runs = _full_seven_day_runs()
        runs[-1] = _make_readiness_run(
            9010,
            "2026-11-28T15:38:07Z",
            live_conclusion="skipped",
            omit_report=True,
        )
        runs.append(
            _make_readiness_run(
                9011,
                "2026-11-29T16:15:00Z",
                readiness_report=_make_readiness_report("2026-11-29T16:15:00Z", quota_mode="advisory"),
            )
        )
        summary = ledger.evaluate_parallel_window(runs, now_iso="2026-12-05T15:38:07Z")
        self.assertEqual(summary["gateStatus"], "IN_PROGRESS")
        self.assertEqual(summary["strictReadinessPasses"], 0)
        self.assertEqual(summary["failureCount"], 0)

    def test_missing_or_failed_readiness_artifact_blocks_gate(self) -> None:
        runs = _full_seven_day_runs()
        runs[-1] = _make_readiness_run(9012, "2026-11-28T15:38:07Z", omit_report=True)
        summary = ledger.evaluate_parallel_window(runs, now_iso="2026-12-05T15:38:07Z")
        self.assertEqual(summary["gateStatus"], "BLOCKED")
        self.assertEqual(summary["strictReadinessPasses"], 0)
        self.assertEqual(summary["failures"][0]["classification"], "missing_or_invalid_artifact")

    def test_missing_or_invalid_cache_baseline_blocks_passed(self) -> None:
        no_cache_runs = [r for r in _full_seven_day_runs() if "r2-cache-verification" not in r["path"]]
        summary_missing = ledger.evaluate_parallel_window(no_cache_runs, now_iso="2026-12-05T15:38:07Z")
        self.assertEqual(summary_missing["gateStatus"], "IN_PROGRESS")
        self.assertEqual(summary_missing["verifiedCacheBaselinePasses"], 0)

        bad_cache_runs = _full_seven_day_runs()
        bad_cache_runs[0] = _make_cache_run(
            46155407293,
            "2026-11-28T14:34:59Z",
            cache_report=_make_cache_report("2026-11-28T14:34:59Z", matched_rules=3),
        )
        summary_bad = ledger.evaluate_parallel_window(bad_cache_runs, now_iso="2026-12-05T15:38:07Z")
        self.assertEqual(summary_bad["gateStatus"], "BLOCKED")
        self.assertEqual(summary_bad["verifiedCacheBaselinePasses"], 0)

    def test_active_run_blocks_passed_while_completed_upstream_current_run_is_safe(self) -> None:
        runs = _full_seven_day_runs()
        runs.append(
            _make_yugioh_run(9099, "2026-12-05T15:35:00Z", status="in_progress")
        )
        summary_active = ledger.evaluate_parallel_window(runs, now_iso="2026-12-05T15:38:07Z")
        self.assertEqual(summary_active["gateStatus"], "IN_PROGRESS")
        self.assertEqual(summary_active["activeRunCount"], 1)

        runs_with_self = _full_seven_day_runs()[:-1]
        current_report = _make_readiness_report("2026-11-28T15:38:07Z")
        runs_with_self.append(
            _make_readiness_run(
                999001,
                "2026-11-28T15:38:07Z",
                status="in_progress",
                ledger_status="in_progress",
                omit_report=True,
            )
        )
        summary_self = ledger.evaluate_parallel_window(
            runs_with_self,
            now_iso="2026-12-05T15:38:07Z",
            current_run_id=999001,
            current_readiness_report=current_report,
        )
        self.assertEqual(summary_self["gateStatus"], "PASSED")
        self.assertEqual(summary_self["activeRunCount"], 0)
        self.assertEqual(summary_self["strictReadinessPasses"], 1)

        # If upstream live job inside current_run_id is still in_progress, it must stay blocking.
        runs_self_busy = _full_seven_day_runs()[:-1]
        runs_self_busy.append(
            _make_readiness_run(
                999002,
                "2026-11-28T15:38:07Z",
                status="in_progress",
                live_status="in_progress",
                ledger_status="queued",
                omit_report=True,
            )
        )
        summary_busy = ledger.evaluate_parallel_window(
            runs_self_busy,
            now_iso="2026-12-05T15:38:07Z",
            current_run_id=999002,
            current_readiness_report=current_report,
        )
        self.assertEqual(summary_busy["gateStatus"], "IN_PROGRESS")
        self.assertEqual(summary_busy["activeRunCount"], 1)

    def test_timestamp_validation_and_future_run_filtering(self) -> None:
        with self.assertRaises(ValueError):
            ledger.evaluate_parallel_window([], now_iso="2026-12-05T15:38:07")
        with self.assertRaises(ValueError):
            ledger.evaluate_parallel_window(
                [],
                baseline_start_iso="2026-11-28T16:00:00Z",
                window_start_iso="2026-11-28T15:10:00Z",
                now_iso="2026-12-05T15:38:07Z",
            )
        runs = _full_seven_day_runs()
        summary = ledger.evaluate_parallel_window(runs, now_iso="2026-12-01T15:38:07Z")
        self.assertEqual(summary["gateStatus"], "IN_PROGRESS")
        self.assertEqual(len(summary["ignoredFutureRuns"]), 3)
        self.assertEqual(len(summary["distinctPriceDays"]), 4)

    def test_cli_input_json_writes_markdown_and_json_summary(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            input_path = tmp / "runs.json"
            md_path = tmp / "ledger.md"
            json_path = tmp / "ledger.json"
            input_path.write_text(json.dumps({"runs": _full_seven_day_runs()}), encoding="utf-8")

            rc = ledger.main([
                "--input-json", str(input_path),
                "--now", "2026-12-05T15:38:07Z",
                "--write", str(md_path),
                "--json-out", str(json_path),
            ])
            self.assertEqual(rc, 0)
            self.assertEqual(json.loads(json_path.read_text(encoding="utf-8"))["gateStatus"], "PASSED")
            self.assertIn("PASSED", md_path.read_text(encoding="utf-8"))

    def test_readiness_workflow_configures_daily_ledger_monitor(self) -> None:
        wf = (REPO_ROOT / ".github/workflows/r2-rollback-readiness.yml").read_text(encoding="utf-8")
        for expected in (
            "schedule:",
            'cron: "15 16 * * *"',
            "actions: read",
            "retention-days: 30",
            "github.event_name == 'schedule' || inputs.run_live_readiness == true",
            "parallel-validation-ledger:",
            "scripts/stage2_parallel_ledger.py",
            "--current-run-id",
            "--current-readiness-report",
        ):
            self.assertIn(expected, wf)
        self.assertNotIn("retention-days: 7", wf)

    def test_missing_day_within_window_blocks_even_with_seven_distinct_days(self) -> None:
        runs = _full_seven_day_runs()
        # Drop 2026-11-30 and replace with extra 2026-12-05 run (still 7 distinct days total).
        runs = [r for r in runs if not (r.get("path", "").endswith("yugioh-catalog.yml") and r["created_at"].startswith("2026-11-30"))]
        runs.append(_make_yugioh_run(46158439999, "2026-12-05T15:15:00Z"))

        summary_end = ledger.evaluate_parallel_window(runs, now_iso="2026-12-05T16:15:00Z")
        self.assertEqual(summary_end["gateStatus"], "BLOCKED")
        self.assertEqual(summary_end["missingPriceDays"], ["2026-11-30"])
        self.assertEqual(len(summary_end["distinctPriceDays"]), 7)

        summary_mid = ledger.evaluate_parallel_window(runs, now_iso="2026-12-01T16:15:00Z")
        self.assertEqual(summary_mid["gateStatus"], "BLOCKED")
        self.assertEqual(summary_mid["missingPriceDays"], ["2026-11-30"])

    def test_expired_day0_readiness_artifact_uses_hash_pinned_archive_and_fails_on_tamper(self) -> None:
        runs = _full_seven_day_runs()
        # Replace inline Day-0 readiness report with expired artifact reference matching Day-0 baseline archive.
        runs[-1] = _make_readiness_run(46160858877, "2026-11-28T15:38:07Z", omit_report=True)
        runs[-1]["expiredArtifact"] = {
            "id": 15270130359,
            "name": "live-rollback-readiness-46160858877-1",
        }
        archive_dir = REPO_ROOT / "docs/plans/evidence/stage2-baseline"
        summary_ok = ledger.evaluate_parallel_window(
            runs,
            now_iso="2026-12-05T16:15:00Z",
            archived_artifacts_dir=archive_dir,
        )
        self.assertEqual(summary_ok["gateStatus"], "PASSED")
        self.assertEqual(summary_ok["strictReadinessPasses"], 1)

        # Tampered archive or missing archive fails closed.
        with tempfile.TemporaryDirectory() as tmpdir:
            tampered_dir = Path(tmpdir)
            for child in archive_dir.iterdir():
                (tampered_dir / child.name).write_bytes(child.read_bytes())
            target = tampered_dir / "46160858877-live-rollback-readiness.json"
            target.write_bytes(target.read_bytes() + b" ")
            summary_tampered = ledger.evaluate_parallel_window(
                runs,
                now_iso="2026-12-05T16:15:00Z",
                archived_artifacts_dir=tampered_dir,
            )
            self.assertEqual(summary_tampered["gateStatus"], "BLOCKED")
            self.assertEqual(summary_tampered["strictReadinessPasses"], 0)
            self.assertEqual(summary_tampered["failures"][0]["classification"], "missing_or_invalid_artifact")

    def test_purged_github_artifact_listing_falls_back_to_hash_pinned_archive_and_fails_on_unarchived(self) -> None:
        archive_dir = REPO_ROOT / "docs/plans/evidence/stage2-baseline"

        class PurgedGitHubFetcher(ledger.GitHubApiFetcher):
            def __init__(self) -> None:
                super().__init__("Razorback2424/CardScanner", archived_artifacts_dir=archive_dir)

            def _run_gh(self, args: list[str], *, text: bool):
                endpoint = args[-1]
                if endpoint.endswith("/artifacts?per_page=100"):
                    return json.dumps([{"artifacts": []}])
                raise AssertionError(f"Unexpected gh call: {args}")

        fetcher = PurgedGitHubFetcher()
        # Both Day-0 baseline runs recover cleanly when GitHub returns an empty artifacts list.
        runs = _full_seven_day_runs()
        runs[0].pop("cacheReport", None)
        runs[-1].pop("readinessReport", None)
        summary_ok = ledger.evaluate_parallel_window(
            runs,
            now_iso="2026-12-05T16:15:00Z",
            fetcher=fetcher,
            archived_artifacts_dir=archive_dir,
        )
        self.assertEqual(summary_ok["gateStatus"], "PASSED")
        self.assertEqual(summary_ok["verifiedCacheBaselinePasses"], 1)
        self.assertEqual(summary_ok["strictReadinessPasses"], 1)

        # Offline representation (artifactPurged=True) recovers cleanly, and unarchived purged run fails closed.
        purged_runs = _full_seven_day_runs()
        purged_runs[0].pop("cacheReport", None)
        purged_runs[0]["artifactPurged"] = True
        purged_runs[-1].pop("readinessReport", None)
        purged_runs[-1]["artifactPurged"] = True
        self.assertEqual(
            ledger.evaluate_parallel_window(purged_runs, now_iso="2026-12-05T16:15:00Z", archived_artifacts_dir=archive_dir)["gateStatus"],
            "PASSED",
        )

        unarchived_run = _make_readiness_run(999999, "2026-11-29T16:15:00Z", omit_report=True)
        unarchived_run["artifactPurged"] = True
        summary_missing = ledger.evaluate_parallel_window(
            purged_runs + [unarchived_run],
            now_iso="2026-12-05T16:15:00Z",
            fetcher=fetcher,
            archived_artifacts_dir=archive_dir,
        )
        self.assertEqual(summary_missing["gateStatus"], "BLOCKED")
        self.assertEqual(summary_missing["failures"][0]["classification"], "missing_or_invalid_artifact")


if __name__ == "__main__":
    unittest.main()
