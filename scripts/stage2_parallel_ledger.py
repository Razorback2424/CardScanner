#!/usr/bin/env python3
"""Evaluate and render the Stage 2 seven-day dual-host parallel validation ledger.

Every counted price publish, rollback-readiness pass, and Cloudflare cache baseline
must be backed by actual GitHub Actions job/step outcomes and downloaded JSON
report artifacts (or explicit offline test fixtures containing those structures).
"""

from __future__ import annotations

import argparse
from datetime import datetime, timedelta, timezone
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
from typing import Any
import zipfile

DEFAULT_REPO = "Razorback2424/CardScanner"
DEFAULT_BASELINE_START = "2026-11-28T14:30:00Z"
DEFAULT_WINDOW_START = "2026-11-28T15:10:00Z"
DEFAULT_CLOCK_ANCHOR = "2026-11-28T15:38:07Z"
DEFAULT_OUTPUT_PATH = Path("docs/plans/stage2-parallel-validation-ledger.md")
DEFAULT_ARCHIVED_ARTIFACTS_DIR = Path("docs/plans/evidence/stage2-baseline")
REQUIRED_DURATION_HOURS = 168.0
REQUIRED_PRICE_DAYS = 7
FUTURE_CLOCK_SKEW = timedelta(minutes=5)

YUGIOH_PUBLISH_JOB = "Publish and verify primary R2 prices"
YUGIOH_PUBLISH_STEP = "Publish immutable R2 prices, read back legacy prices and verify Cloudflare cache"
YUGIOH_ENFORCE_STEP = "Enforce client-visible cache verification status"
YUGIOH_INVENTORY_JOB = "Inventory R2 history for Firebase backup"
YUGIOH_FIREBASE_JOB = "Publish and verify Firebase price backup"
YUGIOH_FIREBASE_REQUIRED_STEPS = (
    "Publish the complete preserved site",
    "Verify published bytes from the origin",
    "Verify continuous rollback readiness and report status",
)

READINESS_REHEARSAL_JOB = "Run offline failure, catch-up & roll-forward rehearsal"
READINESS_LIVE_JOB = "Read-only live Firebase rollback readiness check"
READINESS_LEDGER_JOB = "Update 7-day parallel validation ledger"
READINESS_ARTIFACT_PREFIX = "live-rollback-readiness-"
READINESS_ARTIFACT_FILENAME = "live-rollback-readiness.json"

CACHE_ARTIFACT_PREFIX = "r2-staging-cache-verification-"
CACHE_ARTIFACT_FILENAME = "r2-cache-live-report.json"

# Price publication moved from yugioh-catalog.yml to its own workflow on
# 2026-12-08; earlier runs in the window still come from the old file.
PRICE_WORKFLOWS = ("yugioh-catalog.yml", "market-price-publication.yml")

MONITORED_WORKFLOWS = {
    *PRICE_WORKFLOWS,
    "r2-rollback-readiness.yml",
    "r2-cache-verification.yml",
}


def parse_iso_utc(raw: str, *, field_name: str = "timestamp") -> datetime:
    """Parse an explicit timezone-aware ISO-8601 timestamp normalized to UTC."""
    if not isinstance(raw, str) or not raw.strip():
        raise ValueError(f"Invalid {field_name}: expected non-empty ISO-8601 string")
    normalized = raw.strip()
    if normalized.endswith("Z"):
        normalized = normalized[:-1] + "+00:00"
    try:
        parsed = datetime.fromisoformat(normalized)
    except ValueError as exc:
        raise ValueError(f"Invalid ISO-8601 {field_name}: {raw!r}") from exc
    if parsed.tzinfo is None:
        raise ValueError(f"Timezone offset required for {field_name}: {raw!r}")
    return parsed.astimezone(timezone.utc)


def format_iso_utc(dt: datetime) -> str:
    return dt.astimezone(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def validate_window_bounds(
    baseline_start: datetime,
    window_start: datetime,
    clock_anchor: datetime,
) -> None:
    if baseline_start > window_start:
        raise ValueError(
            f"baseline_start ({format_iso_utc(baseline_start)}) must not exceed "
            f"window_start ({format_iso_utc(window_start)})"
        )
    if window_start > clock_anchor:
        raise ValueError(
            f"window_start ({format_iso_utc(window_start)}) must not exceed "
            f"clock_anchor ({format_iso_utc(clock_anchor)})"
        )


def _workflow_key(run: dict[str, Any]) -> str:
    path = str(run.get("path") or "")
    if path:
        return Path(path).name
    name = str(run.get("name") or "")
    mapping = {
        "Yu-Gi-Oh! Catalog & Market Price Build": "yugioh-catalog.yml",
        "R2 rollback readiness & recovery rehearsal": "r2-rollback-readiness.yml",
        "R2 staging cache verification": "r2-cache-verification.yml",
    }
    return mapping.get(name, name)


def _find_by_name(items: list[dict[str, Any]] | None, name: str) -> dict[str, Any] | None:
    for item in items or ():
        if item.get("name") == name:
            return item
    return None


class GitHubApiFetcher:
    """Thin wrapper over `gh api` returning parsed JSON jobs, artifacts, and zip payloads."""

    def __init__(self, repo: str, *, archived_artifacts_dir: Path | None = DEFAULT_ARCHIVED_ARTIFACTS_DIR) -> None:
        self.repo = repo
        self.archived_artifacts_dir = archived_artifacts_dir

    def _run_gh(self, args: list[str], *, text: bool) -> Any:
        completed = subprocess.run(
            ["gh", *args],
            check=True,
            capture_output=True,
            text=text,
        )
        return completed.stdout

    def list_runs(self, since_date: str) -> list[dict[str, Any]]:
        stdout = self._run_gh(
            [
                "api",
                "--paginate",
                "--slurp",
                f"repos/{self.repo}/actions/runs?branch=main&per_page=100&created=%3E%3D{since_date}",
            ],
            text=True,
        )
        pages = json.loads(stdout)
        runs: list[dict[str, Any]] = []
        for page in pages if isinstance(pages, list) else [pages]:
            runs.extend(page.get("workflow_runs", []))
        return runs

    def get_jobs(self, run_id: int) -> list[dict[str, Any]]:
        stdout = self._run_gh(
            [
                "api",
                "--paginate",
                "--slurp",
                f"repos/{self.repo}/actions/runs/{run_id}/jobs?per_page=100",
            ],
            text=True,
        )
        pages = json.loads(stdout)
        jobs: list[dict[str, Any]] = []
        for page in pages if isinstance(pages, list) else [pages]:
            jobs.extend(page.get("jobs", []))
        return jobs

    def get_artifact_json(
        self,
        run_id: int,
        *,
        name_prefix: str,
        filename: str,
    ) -> dict[str, Any] | None:
        stdout = self._run_gh(
            [
                "api",
                "--paginate",
                "--slurp",
                f"repos/{self.repo}/actions/runs/{run_id}/artifacts?per_page=100",
            ],
            text=True,
        )
        pages = json.loads(stdout)
        artifacts: list[dict[str, Any]] = []
        for page in pages if isinstance(pages, list) else [pages]:
            artifacts.extend(page.get("artifacts", []))
        matching = [
            artifact
            for artifact in artifacts
            if str(artifact.get("name") or "").startswith(name_prefix)
        ]
        unexpired = [artifact for artifact in matching if not artifact.get("expired", False)]
        if unexpired:
            artifact_id = unexpired[0]["id"]
            raw_zip = self._run_gh(
                ["api", f"repos/{self.repo}/actions/artifacts/{artifact_id}/zip"],
                text=False,
            )
            with zipfile.ZipFile(io.BytesIO(raw_zip)) as zf:
                for member in zf.namelist():
                    if Path(member).name == filename:
                        return json.loads(zf.read(member).decode("utf-8"))
            return None
        return load_archived_artifact_json(
            archived_artifacts_dir=getattr(self, "archived_artifacts_dir", DEFAULT_ARCHIVED_ARTIFACTS_DIR),
            run_id=run_id,
            artifact_id=matching[0].get("id") if matching else None,
            artifact_name=str(matching[0].get("name") or "") if matching else None,
            name_prefix=name_prefix,
            filename=filename,
        )


def load_archived_artifact_json(
    *,
    archived_artifacts_dir: Path | None,
    run_id: int,
    artifact_id: int | str | None,
    artifact_name: str | None,
    filename: str,
    name_prefix: str = "",
) -> dict[str, Any] | None:
    """Load an expired or purged baseline artifact strictly from a hash-pinned local archive."""
    if archived_artifacts_dir is None:
        return None
    archive_dir = Path(archived_artifacts_dir)
    manifest_path = archive_dir / "manifest.json"
    if manifest_path.is_symlink() or not manifest_path.is_file():
        return None
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    if not isinstance(manifest, dict) or manifest.get("schemaVersion") != 1:
        return None
    candidates = [
        entry
        for entry in manifest.get("artifacts", [])
        if isinstance(entry, dict)
        and entry.get("runId") == run_id
        and entry.get("filename") == filename
        and (not name_prefix or str(entry.get("artifactName") or "").startswith(name_prefix))
        and (artifact_id is None or entry.get("artifactId") == artifact_id)
        and (not artifact_name or entry.get("artifactName") == artifact_name)
    ]
    if len(candidates) != 1:
        return None
    entry = candidates[0]
    rel = str(entry.get("archivedFile") or "")
    if not rel:
        return None
    target = archive_dir / rel
    if target.is_symlink() or not target.is_file():
        return None
    resolved = target.resolve()
    if not resolved.is_relative_to(archive_dir.resolve()):
        return None
    raw = target.read_bytes()
    if len(raw) != entry.get("bytes") or hashlib.sha256(raw).hexdigest() != entry.get("sha256"):
        return None
    return json.loads(raw.decode("utf-8"))


def _resolve_jobs(run: dict[str, Any], fetcher: GitHubApiFetcher | None) -> list[dict[str, Any]] | None:
    if "jobs" in run:
        return run["jobs"]
    if fetcher is None or "id" not in run:
        return None
    return fetcher.get_jobs(int(run["id"]))


def _evaluate_yugioh_run(
    run: dict[str, Any],
    *,
    fetcher: GitHubApiFetcher | None,
) -> dict[str, Any]:
    run_id = run.get("id")
    run_conclusion = str(run.get("conclusion") or "")
    created_at = run["created_at"]
    jobs = _resolve_jobs(run, fetcher)
    base = {
        "id": run_id,
        "created_at": created_at,
        "date": parse_iso_utc(created_at, field_name="run.created_at").strftime("%Y-%m-%d"),
        "conclusion": run_conclusion,
        "html_url": run.get("html_url"),
    }

    if jobs is None:
        return {
            **base,
            "classification": "failed",
            "reason": "Missing job details for yugioh-catalog.yml run",
        }

    publish_job = _find_by_name(jobs, YUGIOH_PUBLISH_JOB)
    if publish_job is None or publish_job.get("conclusion") == "skipped":
        if run_conclusion == "success":
            return {
                **base,
                "classification": "candidate_only",
                "reason": "Price publication job was skipped or not scheduled",
            }
        return {
            **base,
            "classification": "failed",
            "reason": f"Non-publish yugioh-catalog.yml run concluded {run_conclusion!r}",
        }

    if run_conclusion != "success":
        return {
            **base,
            "classification": "failed",
            "reason": f"Price publish run concluded {run_conclusion!r}",
        }
    if publish_job.get("status") != "completed" or publish_job.get("conclusion") != "success":
        return {
            **base,
            "classification": "failed",
            "reason": f"Job {YUGIOH_PUBLISH_JOB!r} concluded {publish_job.get('conclusion')!r}",
        }

    pub_steps = publish_job.get("steps") or []
    pub_step = _find_by_name(pub_steps, YUGIOH_PUBLISH_STEP)
    if pub_step is None or pub_step.get("conclusion") != "success":
        return {
            **base,
            "classification": "failed",
            "reason": f"Step {YUGIOH_PUBLISH_STEP!r} missing or not successful",
        }

    inventory_job = _find_by_name(jobs, YUGIOH_INVENTORY_JOB)
    if (
        inventory_job is None
        or inventory_job.get("status") != "completed"
        or inventory_job.get("conclusion") != "success"
    ):
        return {
            **base,
            "classification": "failed",
            "reason": f"Job {YUGIOH_INVENTORY_JOB!r} missing or not successful",
        }

    firebase_job = _find_by_name(jobs, YUGIOH_FIREBASE_JOB)
    if (
        firebase_job is None
        or firebase_job.get("status") != "completed"
        or firebase_job.get("conclusion") != "success"
    ):
        return {
            **base,
            "classification": "failed",
            "reason": f"Job {YUGIOH_FIREBASE_JOB!r} missing or not successful",
        }

    firebase_steps = firebase_job.get("steps") or []
    for step_name in YUGIOH_FIREBASE_REQUIRED_STEPS:
        step = _find_by_name(firebase_steps, step_name)
        if step is None or step.get("conclusion") != "success":
            return {
                **base,
                "classification": "failed",
                "reason": f"Firebase step {step_name!r} missing or not successful",
            }

    enforce_step = _find_by_name(pub_steps, YUGIOH_ENFORCE_STEP)
    if enforce_step is None or enforce_step.get("conclusion") != "skipped":
        return {
            **base,
            "classification": "unverified_cache",
            "reason": (
                f"Step {YUGIOH_ENFORCE_STEP!r} was {enforce_step.get('conclusion') if enforce_step else 'missing'!r} "
                "instead of 'skipped' (client-visible cache verification did not pass under enforcement)"
            ),
        }

    return {
        **base,
        "classification": "verified_enforced",
        "reason": "R2 price publish, cache enforcement skip-proof, and Firebase backup succeeded",
    }


def _load_readiness_report(
    run: dict[str, Any],
    *,
    fetcher: GitHubApiFetcher | None,
    current_run_id: int | None,
    current_readiness_report: dict[str, Any] | None,
    archived_artifacts_dir: Path | None,
) -> dict[str, Any] | None:
    if "readinessReport" in run:
        report = run["readinessReport"]
        return report if isinstance(report, dict) else None
    if current_run_id is not None and run.get("id") == current_run_id and current_readiness_report is not None:
        return current_readiness_report
    expired_meta = run.get("expiredArtifact")
    if (isinstance(expired_meta, dict) or run.get("artifactPurged") is True) and "id" in run:
        return load_archived_artifact_json(
            archived_artifacts_dir=archived_artifacts_dir,
            run_id=int(run["id"]),
            artifact_id=expired_meta.get("id") if isinstance(expired_meta, dict) else None,
            artifact_name=str(expired_meta.get("name") or "") if isinstance(expired_meta, dict) else None,
            name_prefix=READINESS_ARTIFACT_PREFIX,
            filename=READINESS_ARTIFACT_FILENAME,
        )
    if fetcher is None or "id" not in run:
        return None
    return fetcher.get_artifact_json(
        int(run["id"]),
        name_prefix=READINESS_ARTIFACT_PREFIX,
        filename=READINESS_ARTIFACT_FILENAME,
    )


def _evaluate_readiness_run(
    run: dict[str, Any],
    *,
    fetcher: GitHubApiFetcher | None,
    window_start: datetime,
    max_allowed: datetime,
    current_run_id: int | None,
    current_readiness_report: dict[str, Any] | None,
    archived_artifacts_dir: Path | None,
) -> dict[str, Any]:
    run_id = run.get("id")
    run_conclusion = str(run.get("conclusion") or "")
    created_at = run["created_at"]
    jobs = _resolve_jobs(run, fetcher)
    base = {
        "id": run_id,
        "created_at": created_at,
        "date": parse_iso_utc(created_at, field_name="run.created_at").strftime("%Y-%m-%d"),
        "conclusion": run_conclusion,
        "html_url": run.get("html_url"),
    }

    if jobs is None:
        return {
            **base,
            "classification": "failed",
            "reason": "Missing job details for r2-rollback-readiness.yml run",
        }

    rehearsal_job = _find_by_name(jobs, READINESS_REHEARSAL_JOB)
    if (
        rehearsal_job is None
        or rehearsal_job.get("status") != "completed"
        or rehearsal_job.get("conclusion") != "success"
    ):
        return {
            **base,
            "classification": "failed",
            "reason": f"Job {READINESS_REHEARSAL_JOB!r} missing or not successful",
        }

    live_job = _find_by_name(jobs, READINESS_LIVE_JOB)
    if live_job is None or live_job.get("conclusion") == "skipped":
        if current_run_id is not None and run_id == current_run_id:
            return {
                **base,
                "classification": "failed",
                "reason": "Current scheduled/dispatched readiness run skipped live Firebase check",
            }
        if run_conclusion == "success":
            return {
                **base,
                "classification": "advisory_or_skipped",
                "reason": "Live Firebase rollback readiness job was skipped",
            }
        return {
            **base,
            "classification": "failed",
            "reason": f"Readiness run concluded {run_conclusion!r} with skipped live check",
        }

    if live_job.get("status") != "completed" or live_job.get("conclusion") != "success":
        return {
            **base,
            "classification": "failed",
            "reason": f"Job {READINESS_LIVE_JOB!r} concluded {live_job.get('conclusion')!r}",
        }

    is_current_in_progress = (
        current_run_id is not None
        and run_id == current_run_id
        and str(run.get("status") or "") != "completed"
    )
    if not is_current_in_progress and run_conclusion != "success":
        return {
            **base,
            "classification": "failed",
            "reason": f"Readiness run concluded {run_conclusion!r}",
        }

    report = _load_readiness_report(
        run,
        fetcher=fetcher,
        current_run_id=current_run_id,
        current_readiness_report=current_readiness_report,
        archived_artifacts_dir=archived_artifacts_dir,
    )
    if report is None:
        return {
            **base,
            "classification": "missing_or_invalid_artifact",
            "reason": f"Artifact {READINESS_ARTIFACT_FILENAME} missing or unreadable",
        }

    try:
        checked_at = parse_iso_utc(str(report.get("checkedAt") or ""), field_name="readinessReport.checkedAt")
    except ValueError as exc:
        return {
            **base,
            "classification": "missing_or_invalid_artifact",
            "reason": str(exc),
        }

    if checked_at < window_start or checked_at > max_allowed:
        return {
            **base,
            "classification": "missing_or_invalid_artifact",
            "reason": f"readinessReport.checkedAt ({format_iso_utc(checked_at)}) outside active window",
        }

    checks = report.get("checks") or {}
    if not isinstance(checks, dict):
        return {
            **base,
            "classification": "missing_or_invalid_artifact",
            "reason": "readinessReport.checks must be an object",
        }

    parity = checks.get("parity") or {}
    cert = checks.get("certificate") or {}
    storage = checks.get("storageHeadroom") or {}
    bandwidth = checks.get("bandwidthHeadroom") or {}
    failures = report.get("failures")

    if (
        report.get("status") != "ready"
        or report.get("rollbackReady") is not True
        or report.get("hardFailed") is not False
        or not isinstance(failures, list)
        or len(failures) != 0
        or parity.get("status") != "passed"
        or cert.get("status") != "passed"
        or storage.get("status") != "passed"
        or bandwidth.get("status") != "passed"
    ):
        return {
            **base,
            "classification": "failed",
            "reason": f"Readiness report not ready (status={report.get('status')!r}, failures={failures!r})",
        }

    if storage.get("quotaMode") != "strict" or bandwidth.get("quotaMode") != "strict":
        return {
            **base,
            "classification": "advisory_or_skipped",
            "reason": (
                f"Quota mode not strict (storage={storage.get('quotaMode')!r}, "
                f"bandwidth={bandwidth.get('quotaMode')!r})"
            ),
        }

    return {
        **base,
        "classification": "strict_ready",
        "checkedAt": format_iso_utc(checked_at),
        "reason": "Offline rehearsal passed and live readiness reported strict READY",
    }


def _evaluate_cache_run(
    run: dict[str, Any],
    *,
    fetcher: GitHubApiFetcher | None,
    baseline_start: datetime,
    max_allowed: datetime,
    archived_artifacts_dir: Path | None,
) -> dict[str, Any]:
    run_id = run.get("id")
    run_conclusion = str(run.get("conclusion") or "")
    created_at = run["created_at"]
    jobs = _resolve_jobs(run, fetcher)
    base = {
        "id": run_id,
        "created_at": created_at,
        "conclusion": run_conclusion,
        "html_url": run.get("html_url"),
    }

    if jobs is None or not jobs:
        return {
            **base,
            "classification": "failed",
            "reason": "Missing job details for r2-cache-verification.yml run",
        }
    if run_conclusion != "success" or any(
        job.get("status") != "completed" or job.get("conclusion") != "success"
        for job in jobs
    ):
        return {
            **base,
            "classification": "failed",
            "reason": f"Staging cache verification job/run did not conclude success ({run_conclusion!r})",
        }

    expired_meta = run.get("expiredArtifact")
    if "cacheReport" in run:
        report = run["cacheReport"] if isinstance(run["cacheReport"], dict) else None
    elif (isinstance(expired_meta, dict) or run.get("artifactPurged") is True) and "id" in run:
        report = load_archived_artifact_json(
            archived_artifacts_dir=archived_artifacts_dir,
            run_id=int(run["id"]),
            artifact_id=expired_meta.get("id") if isinstance(expired_meta, dict) else None,
            artifact_name=str(expired_meta.get("name") or "") if isinstance(expired_meta, dict) else None,
            name_prefix=CACHE_ARTIFACT_PREFIX,
            filename=CACHE_ARTIFACT_FILENAME,
        )
    elif fetcher is not None and "id" in run:
        report = fetcher.get_artifact_json(
            int(run["id"]),
            name_prefix=CACHE_ARTIFACT_PREFIX,
            filename=CACHE_ARTIFACT_FILENAME,
        )
    else:
        report = None

    if report is None:
        return {
            **base,
            "classification": "missing_or_invalid_artifact",
            "reason": f"Artifact {CACHE_ARTIFACT_FILENAME} missing or unreadable",
        }

    try:
        checked_at = parse_iso_utc(str(report.get("checkedAt") or ""), field_name="cacheReport.checkedAt")
    except ValueError as exc:
        return {
            **base,
            "classification": "missing_or_invalid_artifact",
            "reason": str(exc),
        }
    if checked_at < baseline_start or checked_at > max_allowed:
        return {
            **base,
            "classification": "missing_or_invalid_artifact",
            "reason": f"cacheReport.checkedAt ({format_iso_utc(checked_at)}) outside baseline window",
        }

    inspection = report.get("cloudflareRulesInspection")
    immutable = report.get("immutable")
    mutable = report.get("mutable")
    legacy_v1 = report.get("legacyV1")
    neg_probe = report.get("negativeCacheProbe")

    if (
        not isinstance(inspection, dict)
        or not inspection.get("hostname")
        or int(inspection.get("matchedRuleCount") or 0) < 4
        or int(inspection.get("totalEnabledZoneRules") or 0) < 4
        or not isinstance(immutable, list)
        or not immutable
        or not isinstance(mutable, list)
        or not mutable
        or not isinstance(legacy_v1, list)
        or not legacy_v1
    ):
        return {
            **base,
            "classification": "missing_or_invalid_artifact",
            "reason": "Cache verification report incomplete (rules inspection or path classes missing)",
        }

    for entry in immutable:
        statuses = [str(s).upper() for s in (entry.get("cfCacheStatusHistory") or [])]
        if entry.get("status") != 200 or not any(s in {"HIT", "REVALIDATED"} for s in statuses):
            return {
                **base,
                "classification": "missing_or_invalid_artifact",
                "reason": f"Immutable cache check lacked HTTP 200/HIT evidence: {entry.get('url')!r}",
            }

    for entry in mutable:
        if entry.get("status") != 200 or entry.get("cacheControl") != "no-cache":
            return {
                **base,
                "classification": "missing_or_invalid_artifact",
                "reason": f"Mutable cache check lacked HTTP 200/no-cache: {entry.get('url')!r}",
            }

    for entry in legacy_v1:
        if entry.get("status") != 200:
            return {
                **base,
                "classification": "missing_or_invalid_artifact",
                "reason": f"Legacy v1 cache check lacked HTTP 200: {entry.get('url')!r}",
            }

    if neg_probe is not None:
        if (
            not isinstance(neg_probe, dict)
            or neg_probe.get("cleanedUp") is not True
            or (neg_probe.get("afterUpload") or {}).get("status") != 200
        ):
            return {
                **base,
                "classification": "missing_or_invalid_artifact",
                "reason": "Negative cache probe failed post-upload/cleanup invariant",
            }

    return {
        **base,
        "classification": "verified_baseline",
        "checkedAt": format_iso_utc(checked_at),
        "hostname": inspection["hostname"],
        "matchedRuleCount": inspection["matchedRuleCount"],
        "reason": "Cloudflare rule inspection, immutable/mutable/v1 probes, and cleanup verified",
    }


def _is_current_run_ready_for_ledger(
    run: dict[str, Any],
    *,
    fetcher: GitHubApiFetcher | None,
    current_run_id: int | None,
) -> bool:
    if current_run_id is None or run.get("id") != current_run_id:
        return False
    if _workflow_key(run) != "r2-rollback-readiness.yml":
        return False
    jobs = _resolve_jobs(run, fetcher)
    if not jobs:
        return False
    upstream_jobs = [job for job in jobs if job.get("name") != READINESS_LEDGER_JOB]
    return bool(upstream_jobs) and all(job.get("status") == "completed" for job in upstream_jobs)


def evaluate_parallel_window(
    runs: list[dict[str, Any]],
    *,
    baseline_start_iso: str = DEFAULT_BASELINE_START,
    window_start_iso: str = DEFAULT_WINDOW_START,
    clock_anchor_iso: str = DEFAULT_CLOCK_ANCHOR,
    now_iso: str | None = None,
    fetcher: GitHubApiFetcher | None = None,
    current_run_id: int | None = None,
    current_readiness_report: dict[str, Any] | None = None,
    archived_artifacts_dir: Path | None = DEFAULT_ARCHIVED_ARTIFACTS_DIR,
) -> dict[str, Any]:
    """Compute Stage 2 parallel-hosting window evidence and gate status from workflow runs."""
    baseline_start = parse_iso_utc(baseline_start_iso, field_name="baseline_start")
    window_start = parse_iso_utc(window_start_iso, field_name="window_start")
    clock_anchor = parse_iso_utc(clock_anchor_iso, field_name="clock_anchor")
    validate_window_bounds(baseline_start, window_start, clock_anchor)

    observed_now = (
        parse_iso_utc(now_iso, field_name="now")
        if now_iso is not None
        else datetime.now(timezone.utc)
    )
    max_allowed = observed_now + FUTURE_CLOCK_SKEW
    target_end = clock_anchor + timedelta(hours=REQUIRED_DURATION_HOURS)

    yugioh_runs: list[dict[str, Any]] = []
    readiness_runs: list[dict[str, Any]] = []
    cache_runs: list[dict[str, Any]] = []
    active_runs: list[dict[str, Any]] = []
    ignored_future_runs: list[int | str] = []

    for run in sorted(runs, key=lambda r: parse_iso_utc(r["created_at"], field_name="run.created_at")):
        head_branch = run.get("head_branch")
        if head_branch is not None and head_branch != "main":
            continue
        wf_key = _workflow_key(run)
        if wf_key not in MONITORED_WORKFLOWS:
            continue

        created_at = parse_iso_utc(run["created_at"], field_name="run.created_at")
        if created_at > max_allowed:
            if run.get("id") is not None:
                ignored_future_runs.append(run["id"])
            continue
        if created_at < baseline_start:
            continue

        status = str(run.get("status") or "")
        is_current_ready = _is_current_run_ready_for_ledger(
            run, fetcher=fetcher, current_run_id=current_run_id
        )
        if status != "completed" and not is_current_ready:
            active_runs.append({
                "id": run.get("id"),
                "workflow": wf_key,
                "status": status,
                "created_at": format_iso_utc(created_at),
                "html_url": run.get("html_url"),
            })
            continue

        if wf_key == "r2-cache-verification.yml":
            cache_runs.append(
                _evaluate_cache_run(
                    run,
                    fetcher=fetcher,
                    baseline_start=baseline_start,
                    max_allowed=max_allowed,
                    archived_artifacts_dir=archived_artifacts_dir,
                )
            )
            continue

        if created_at < window_start:
            continue

        if wf_key in PRICE_WORKFLOWS:
            yugioh_runs.append({**_evaluate_yugioh_run(run, fetcher=fetcher), "workflow": wf_key})
        elif wf_key == "r2-rollback-readiness.yml":
            readiness_runs.append(
                _evaluate_readiness_run(
                    run,
                    fetcher=fetcher,
                    window_start=window_start,
                    max_allowed=max_allowed,
                    current_run_id=current_run_id,
                    current_readiness_report=current_readiness_report,
                    archived_artifacts_dir=archived_artifacts_dir,
                )
            )

    verified_price_runs = [r for r in yugioh_runs if r["classification"] == "verified_enforced"]
    strict_readiness_runs = [r for r in readiness_runs if r["classification"] == "strict_ready"]
    verified_cache_runs = [r for r in cache_runs if r["classification"] == "verified_baseline"]

    distinct_price_days = sorted({r["date"] for r in verified_price_runs})
    distinct_readiness_days = sorted({r["date"] for r in strict_readiness_runs})
    price_day_set = set(distinct_price_days)

    required_price_dates = [window_start.date() + timedelta(days=offset) for offset in range(REQUIRED_PRICE_DAYS)]
    required_price_days_list = [day.isoformat() for day in required_price_dates]
    missing_price_days: list[str] = []
    # Check both the canonical 7-day window and any extra elapsed day prior to target_end.date().
    extra_days = max(0, (min(observed_now.date(), target_end.date()) - window_start.date()).days - REQUIRED_PRICE_DAYS)
    for offset in range(REQUIRED_PRICE_DAYS + extra_days):
        day = window_start.date() + timedelta(days=offset)
        day_end = datetime(day.year, day.month, day.day, tzinfo=timezone.utc) + timedelta(days=1)
        day_iso = day.isoformat()
        if day_end <= observed_now and day_iso not in price_day_set:
            missing_price_days.append(day_iso)

    failed_runs: list[dict[str, Any]] = []
    for wf_key, entries in (
        ("yugioh-catalog.yml", yugioh_runs),
        ("r2-rollback-readiness.yml", readiness_runs),
        ("r2-cache-verification.yml", cache_runs),
    ):
        for entry in entries:
            if entry["classification"] in {"failed", "missing_or_invalid_artifact", "unverified_cache"}:
                failed_runs.append({"workflow": wf_key, **entry})

    elapsed_hours = max(0.0, (observed_now - clock_anchor).total_seconds() / 3600.0)
    remaining_hours = max(0.0, REQUIRED_DURATION_HOURS - elapsed_hours)

    gaps: list[str] = []
    if not verified_cache_runs:
        gaps.append("No verified staging Cloudflare cache baseline run in [baselineStart, observedNow]")
    if missing_price_days:
        gaps.append(
            f"Missing continuous UTC day(s) of verified enforced price publishing: {', '.join(missing_price_days)}"
        )
    if not verified_price_runs:
        gaps.append("No verified live R2-first price publish under cache enforcement")
    else:
        covered_required = sum(1 for d in required_price_days_list if d in price_day_set)
        if covered_required < REQUIRED_PRICE_DAYS:
            gaps.append(
                f"Need {REQUIRED_PRICE_DAYS - covered_required} more consecutive UTC day(s) "
                f"of verified enforced price publishing ({covered_required}/{REQUIRED_PRICE_DAYS})"
            )
    if not strict_readiness_runs:
        gaps.append("No strict rollback-readiness pass with verified live-rollback-readiness.json artifact")
    if elapsed_hours < REQUIRED_DURATION_HOURS:
        gaps.append(f"Need {remaining_hours:.2f} more hours to reach {REQUIRED_DURATION_HOURS:.0f}h window")
    if active_runs:
        gaps.append(f"{len(active_runs)} monitored workflow run(s) still active on main")
    if failed_runs:
        gaps.append(f"{len(failed_runs)} workflow run(s) failed or lacked required artifact proof")

    continuous_coverage = (
        not missing_price_days
        and all(day_iso in price_day_set for day_iso in required_price_days_list)
    )
    passed = (
        not active_runs
        and not failed_runs
        and bool(verified_cache_runs)
        and continuous_coverage
        and bool(strict_readiness_runs)
        and elapsed_hours >= REQUIRED_DURATION_HOURS
    )
    if passed:
        gate_status = "PASSED"
    elif failed_runs or missing_price_days:
        gate_status = "BLOCKED"
    else:
        gate_status = "IN_PROGRESS"

    return {
        "gateStatus": gate_status,
        "baselineStart": format_iso_utc(baseline_start),
        "windowStart": format_iso_utc(window_start),
        "clockAnchor": format_iso_utc(clock_anchor),
        "targetEnd": format_iso_utc(target_end),
        "observedNow": format_iso_utc(observed_now),
        "elapsedHours": round(elapsed_hours, 2),
        "remainingHours": round(remaining_hours, 2),
        "requiredHours": REQUIRED_DURATION_HOURS,
        "requiredPriceDays": REQUIRED_PRICE_DAYS,
        "requiredPriceDaysList": required_price_days_list,
        "verifiedCacheBaselinePasses": len(verified_cache_runs),
        "verifiedPricePublishes": len(verified_price_runs),
        "distinctPriceDays": distinct_price_days,
        "missingPriceDays": missing_price_days,
        "strictReadinessPasses": len(strict_readiness_runs),
        "distinctReadinessDays": distinct_readiness_days,
        "activeRunCount": len(active_runs),
        "activeRuns": active_runs,
        "failureCount": len(failed_runs),
        "failures": failed_runs,
        "ignoredFutureRuns": ignored_future_runs,
        "gaps": gaps,
        "yugiohRuns": yugioh_runs,
        "readinessRuns": readiness_runs,
        "cacheRuns": cache_runs,
    }


def render_markdown(summary: dict[str, Any], *, repo: str = DEFAULT_REPO) -> str:
    """Render human- and machine-readable Markdown ledger matching strict evidence."""
    lines = [
        "# Stage 2 — Seven-Day Dual-Host Parallel Validation Ledger",
        "",
        "Generated by [`scripts/stage2_parallel_ledger.py`](../../scripts/stage2_parallel_ledger.py) "
        "from verified GitHub Actions jobs, step outcomes, and uploaded report artifacts on `main`.",
        "",
        f"- **Gate status:** `{summary['gateStatus']}`",
        f"- **Baseline start (`baselineStart`, staging cache verification):** `{summary['baselineStart']}`",
        f"- **Window start (`windowStart`, enforced R2-first price publish):** `{summary['windowStart']}`",
        f"- **7-day clock anchor (`clockAnchor`, strict readiness `READY`):** `{summary['clockAnchor']}`",
        f"- **Target 7-day completion (`targetEnd`):** `{summary['targetEnd']}` "
        f"(`{summary['requiredHours']:.0f}` hours elapsed from anchor with zero unexplained parity, "
        "cache-enforcement, or rollback-readiness failures)",
        f"- **Latest evaluation (`observedNow`):** `{summary['observedNow']}` "
        f"(`{summary['elapsedHours']:.2f} h` elapsed; `{summary['remainingHours']:.2f} h` remaining)",
        f"- **Verified Cloudflare cache baseline runs:** `{summary['verifiedCacheBaselinePasses']}`",
        f"- **Verified enforced price publishes:** `{summary['verifiedPricePublishes']}` across "
        f"`{len(summary['distinctPriceDays'])}/{summary['requiredPriceDays']}` distinct UTC day(s) "
        f"({', '.join(summary['distinctPriceDays']) if summary['distinctPriceDays'] else 'none'})",
        f"- **Missing continuous UTC price days:** "
        f"`{', '.join(summary['missingPriceDays']) if summary['missingPriceDays'] else 'none'}`",
        f"- **Verified strict rollback-readiness passes:** `{summary['strictReadinessPasses']}` across "
        f"`{len(summary['distinctReadinessDays'])}` distinct UTC day(s) "
        f"({', '.join(summary['distinctReadinessDays']) if summary['distinctReadinessDays'] else 'none'})",
        f"- **Active runs on `main`:** `{summary['activeRunCount']}`",
        f"- **Failures / missing-artifact defects:** `{summary['failureCount']}`",
        "",
        "## Open requirements before gate can reach `PASSED`",
        "",
    ]

    if summary["gaps"]:
        for gap in summary["gaps"]:
            lines.append(f"- [ ] {gap}")
    else:
        lines.append("- [x] All 7-day parallel-hosting requirements verified (`PASSED`).")

    lines.extend([
        "",
        "## Cloudflare Cache Baseline Runs",
        "",
        "| Run | Created (UTC) | Classification | Hostname / Rules | Evidence |",
        "| --- | --- | --- | --- | --- |",
    ])
    for run in summary["cacheRuns"]:
        run_id = run["id"]
        link = f"[{run_id}](https://github.com/{repo}/actions/runs/{run_id})"
        host = f"`{run.get('hostname', 'n/a')}` ({run.get('matchedRuleCount', 0)} rules)"
        lines.append(
            f"| {link} | `{run['created_at']}` | `{run['classification']}` | {host} | {run['reason']} |"
        )
    if not summary["cacheRuns"]:
        lines.append("| — | — | `missing` | — | No cache verification run found in baseline window |")

    lines.extend([
        "",
        "## Enforced Price Publication Runs (`market-price-publication.yml`, earlier `yugioh-catalog.yml`)",
        "",
        "| Run | Date (UTC) | Created (UTC) | Classification | Details |",
        "| --- | --- | --- | --- | --- |",
    ])
    for run in summary["yugiohRuns"]:
        run_id = run["id"]
        link = f"[{run_id}](https://github.com/{repo}/actions/runs/{run_id})"
        lines.append(
            f"| {link} | `{run['date']}` | `{run['created_at']}` | `{run['classification']}` | {run['reason']} |"
        )
    if not summary["yugiohRuns"]:
        lines.append("| — | — | — | `none` | No price publication runs in window |")

    lines.extend([
        "",
        "## Rollback Readiness Runs (`r2-rollback-readiness.yml`)",
        "",
        "| Run | Date (UTC) | Created (UTC) | Classification | Details |",
        "| --- | --- | --- | --- | --- |",
    ])
    for run in summary["readinessRuns"]:
        run_id = run["id"]
        link = f"[{run_id}](https://github.com/{repo}/actions/runs/{run_id})"
        lines.append(
            f"| {link} | `{run['date']}` | `{run['created_at']}` | `{run['classification']}` | {run['reason']} |"
        )
    if not summary["readinessRuns"]:
        lines.append("| — | — | — | `none` | No `r2-rollback-readiness.yml` runs in window |")

    lines.extend([
        "",
        "## Machine-readable summary",
        "",
        "```json",
        json.dumps(
            {
                key: summary[key]
                for key in (
                    "gateStatus",
                    "baselineStart",
                    "windowStart",
                    "clockAnchor",
                    "targetEnd",
                    "observedNow",
                    "elapsedHours",
                    "remainingHours",
                    "verifiedCacheBaselinePasses",
                    "verifiedPricePublishes",
                    "distinctPriceDays",
                    "requiredPriceDaysList",
                    "missingPriceDays",
                    "strictReadinessPasses",
                    "distinctReadinessDays",
                    "activeRunCount",
                    "failureCount",
                    "gaps",
                )
            },
            indent=2,
        ),
        "```",
        "",
    ])
    return "\n".join(lines)


def _load_runs_from_json(path: Path) -> list[dict[str, Any]]:
    payload = json.loads(path.read_text(encoding="utf-8"))
    if isinstance(payload, list):
        return payload
    if isinstance(payload, dict) and isinstance(payload.get("runs"), list):
        return payload["runs"]
    raise ValueError(f"Unsupported runs JSON structure in {path}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Evaluate Stage 2 7-day parallel validation ledger.")
    parser.add_argument("--repo", default=DEFAULT_REPO)
    parser.add_argument("--baseline-start", default=DEFAULT_BASELINE_START)
    parser.add_argument("--window-start", default=DEFAULT_WINDOW_START)
    parser.add_argument("--clock-anchor", default=DEFAULT_CLOCK_ANCHOR)
    parser.add_argument("--now", default=None, help="Explicit UTC ISO-8601 observation timestamp")
    parser.add_argument("--input-json", type=Path, default=None, help="Offline runs JSON array/dict")
    parser.add_argument("--current-run-id", type=int, default=None)
    parser.add_argument("--current-readiness-report", type=Path, default=None)
    parser.add_argument("--archived-artifacts-dir", type=Path, default=DEFAULT_ARCHIVED_ARTIFACTS_DIR)
    parser.add_argument("--write", type=Path, default=None)
    parser.add_argument("--json-out", type=Path, default=None)
    parser.add_argument("--summary", action="store_true", help="Print JSON summary to stdout")
    args = parser.parse_args(argv)

    baseline_dt = parse_iso_utc(args.baseline_start, field_name="baseline_start")
    since_date = baseline_dt.strftime("%Y-%m-%d")

    current_report: dict[str, Any] | None = None
    if args.current_readiness_report is not None and args.current_readiness_report.exists():
        current_report = json.loads(args.current_readiness_report.read_text(encoding="utf-8"))

    if args.input_json is not None:
        fetcher: GitHubApiFetcher | None = None
        runs = _load_runs_from_json(args.input_json)
    else:
        fetcher = GitHubApiFetcher(args.repo, archived_artifacts_dir=args.archived_artifacts_dir)
        runs = fetcher.list_runs(since_date)

    summary = evaluate_parallel_window(
        runs,
        baseline_start_iso=args.baseline_start,
        window_start_iso=args.window_start,
        clock_anchor_iso=args.clock_anchor,
        now_iso=args.now,
        fetcher=fetcher,
        current_run_id=args.current_run_id,
        current_readiness_report=current_report,
        archived_artifacts_dir=args.archived_artifacts_dir,
    )

    markdown = render_markdown(summary, repo=args.repo)
    if args.write is not None:
        args.write.parent.mkdir(parents=True, exist_ok=True)
        args.write.write_text(markdown, encoding="utf-8")
    if args.json_out is not None:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")

    if args.summary:
        print(json.dumps(summary, indent=2))
    elif args.write is None and args.json_out is None:
        print(markdown)
    else:
        print(
            f"Stage 2 parallel ledger: gateStatus={summary['gateStatus']} "
            f"priceDays={len(summary['distinctPriceDays'])}/{summary['requiredPriceDays']} "
            f"strictReadiness={summary['strictReadinessPasses']} "
            f"cacheBaselines={summary['verifiedCacheBaselinePasses']} "
            f"elapsedHours={summary['elapsedHours']:.2f}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
