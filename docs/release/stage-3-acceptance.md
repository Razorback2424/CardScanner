# Stage 3 final acceptance (C4) — runbook

**Status · prepared 2026-12-08, not run.** This sheet gathers what the final
Stage 3 sign-off needs, so the run can start the day its prerequisites are met.
The pass conditions are those in the
[November 30 device protocol](../plans/offline-catalog-delivery-plan.md#stage-3-physical-device-acceptance-owner-decision-november-30)
and the [completion plan](../plans/offline-catalog-delivery-completion.md) (C4, O1, O2).
This sheet does not restate or relax them. Simulator results never satisfy a
device criterion.

## Prerequisites

| Item | State on 2026-12-08 |
| --- | --- |
| Yu-Gi-Oh! on v2 remote authority | Done (#128); device gate waived for the initial activation |
| Magic on v2 remote authority | Done (#129); device gate waived for the initial activation |
| Lorcana on v2 remote authority | Done (#151); device gate waived |
| One Piece on v2 | Revision 1 published 2026-12-08 (pointer `a77abd00…`; its price scope waits on #167). Activation PR is a draft: it merges after the scope is live and the device gate passes (O2, not waived) |
| Pokémon on v2 | Owner: O4 key and pin, signing, publication, activation after One Piece (O1), device gate or waiver (O2) |
| Price publication workflow | `market-price-publication.yml` (#163); its first scheduled run must verify R2 delivery, cache and the Firebase backup |

Final acceptance waits until every row above is done. The three earlier
waivers covered their initial activations only; final Stage 3 acceptance
needs the protocol below or a separate explicit owner waiver.

## Candidate

Build one combined candidate from `main` after the Pokémon activation, using
ReleaseLocal. Record the SHA, the configuration and each game's active v2
revision and manifest SHA-256.

## Simulator record (one matched run, for the record only)

Compare the candidate with the last pre-Stage-3 build on the same simulator.
Use two rounds in opposite order so run-order drift cancels, as in the C3
measurement.

| Measure | How | Gate |
| --- | --- | --- |
| Bundle | `du -sk` of both `.app` bundles | Growth at most 5% per stage |
| Replaceable storage | Application Support size after first launch, then with one staged newer revision per game | Below 300 MB including the update peak |
| Cold launch | First startup log line to `Launch.contentViewInit`, one fresh launch plus six cold launches per build per round | No regression |
| First-launch work | The per-game asset and seed preparation logs, such as `Pokémon catalog assets ready in` | Recorded separately from later launches |
| Parity | `catalog_parity.py` for each game against the active revision | No change |

Per-stage simulator evidence already recorded:

| Game | Bundle effect | Source |
| --- | --- | --- |
| Yu-Gi-Oh! | +0.80% seed; +0.046% revision 3 refresh | Completion plan 3.6, #142 |
| Magic | +3.42% seed | Completion plan 4.x |
| Lorcana | +0.25%, then +0.735% | Completion plan C1 |
| One Piece | Recorded in #141 | Completion plan C2 |
| Pokémon | −6.6% (289,792 → 270,628 KB) | Completion plan C3 Release acceptance |

## Device record (fill in during the run)

Follow the protocol's fixed hardware checklist, steps 1–5. Record:

| Field | Value |
| --- | --- |
| Device model, RAM, iOS version | |
| Candidate SHA and configuration | |
| Baseline SHA on the same device, or the disclosed gap | |
| Collection fixture: counts per game, price mappings | |
| Cold-launch peak and settled Portfolio footprint | |
| F1 … F10 settled footprints; F10 − F1; range of F8–F10 | |
| Five cold launches to usable Portfolio (baseline, candidate) | |
| Median scan-to-result and Browse search-to-result (baseline, candidate) | |
| Memory warnings, gauge excursions, PID changes | |
| JetsamEvent and crash report findings (no raw identifying logs) | |
| Offline drill: fresh offline seed launch; populated offline cold launch with a pending newer revision | |
| Reconnect: generation accepted, consumers switched, offline relaunch kept it, update-peak storage | |

Mark any step that cannot be exercised as "not tested", never "passed". A
pending update must be a real newer signed revision on staging or test data.
Do not change production to run the drill.

## Sign-off

Each criterion is recorded as pass, fail or not tested, with its evidence
location. The owner signs off or records a waiver for each game still
missing device evidence. The completion plan's 3.9 row is then updated with
the result.
