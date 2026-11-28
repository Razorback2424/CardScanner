# Stage 2 — Seven-Day Dual-Host Parallel Validation Ledger

**Status, 2026-11-28.** `In progress (live monitoring window)` — generated automatically by [`scripts/stage2_parallel_ledger.py`](../../scripts/stage2_parallel_ledger.py) against `main` runs in `Razorback2424/CardScanner`.

## Window Definition & Anchor Justification

- **Earliest defensible start (`windowStart`):** `2026-11-28T15:10:00Z` — Run [`46158438489`](https://github.com/Razorback2424/CardScanner/actions/runs/46158438489) was the first live R2-first price publication + Firebase backup executed with `CLOUDFLARE_CACHE_ENFORCE=true` after PR #82 merged (`c9343034`) and staging Cloudflare cache rules passed live inspection ([`46155407293`](https://github.com/Razorback2424/CardScanner/actions/runs/46155407293)).
- **Full-condition clock anchor (`clockAnchor`):** `2026-11-28T15:38:07Z` — Strict live Firebase rollback readiness ([`46160858877`](https://github.com/Razorback2424/CardScanner/actions/runs/46160858877)) verified `READY` (`quota_mode=strict`, parity, SNI certs, storage/bandwidth headroom) right after the enforced price publish.
- **Target 7-day completion (`targetEnd`):** `2026-12-05T15:38:07Z` (`168` hours elapsed from anchor with zero unexplained parity, cache-enforcement, or rollback-readiness failures).
- **Elapsed / remaining:** `3.09 h` elapsed (`164.91 h` remaining).

## Window Summary

| Metric | Observed |
| --- | --- |
| Gate status | `IN_PROGRESS` |
| Total qualifying runs since start | `4` (`4` completed, `0` active) |
| Unexplained failed runs | `0` |
| Distinct UTC days with passing R2-first price + Firebase backup (`yugioh-catalog.yml`) | `1` / `7` |
| Missing complete UTC days | `none` |
| Strict live rollback readiness passes (`r2-rollback-readiness.yml`) | `1` |

## Daily Rollup (UTC)

| UTC Date | Total Runs | Passed | Failed | Active | `yugioh-catalog.yml` Passed | Workflows Observed |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| `2026-11-28` | 4 | 4 | 0 | 0 | 1 | `magic-catalog.yml`, `pokemon-catalog.yml`, `r2-rollback-readiness.yml`, `yugioh-catalog.yml` |

## Qualifying Runs Ledger

| UTC Timestamp | Workflow | Event | Status / Conclusion | Commit | Run Link |
| --- | --- | --- | --- | --- | --- |
| `2026-11-28T14:34:59Z` | `r2-cache-verification.yml` *(prerequisite baseline)* | `workflow_dispatch` | `completed / success` | `c9343034` | [`46155407293`](https://github.com/Razorback2424/CardScanner/actions/runs/46155407293) |
| `2026-11-28T15:10:18Z` | `yugioh-catalog.yml` | `workflow_dispatch` | `completed / success` | `c9343034` | [`46158438489`](https://github.com/Razorback2424/CardScanner/actions/runs/46158438489) |
| `2026-11-28T15:34:04Z` | `pokemon-catalog.yml` | `schedule` | `completed / success` | `c9343034` | [`46160541844`](https://github.com/Razorback2424/CardScanner/actions/runs/46160541844) |
| `2026-11-28T15:37:40Z` | `r2-rollback-readiness.yml` | `workflow_dispatch` | `completed / success` | `c9343034` | [`46160858877`](https://github.com/Razorback2424/CardScanner/actions/runs/46160858877) |
| `2026-11-28T15:49:21Z` | `magic-catalog.yml` | `schedule` | `completed / success` | `c9343034` | [`46161873784`](https://github.com/Razorback2424/CardScanner/actions/runs/46161873784) |

## Updating This Ledger

```bash
python3 scripts/stage2_parallel_ledger.py --write docs/plans/stage2-parallel-validation-ledger.md
```
