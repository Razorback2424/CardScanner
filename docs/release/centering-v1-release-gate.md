# Centering v1 Release Gate

**Status:** current v1 release-gate authority — 2026-12-08, references updated 2026-12-27.
**Product goal:** fast, accurate auto-centering for raw and penny-sleeved cards where manual tweaking is rarely needed, paired with effortless direct-drag + jeweler's loupe adjustment and 1-tap confirmation.

This document defines the practical shipping gates for ScanStash 1.0 centering. It supersedes the older automatic-only research requirements as v1 release blockers while preserving [`docs/audits/centering-guided-repair.md`](../audits/centering-guided-repair.md) and [`review/opus-card-centering-implementation-plan.md`](../../review/opus-card-centering-implementation-plan.md) as historical evidence and post-1.0 research references.

---

## 1. Automated v1 Regression Gates (Required Green in Default Suite)

These checks run in `TradingCardScannerTests` without opt-in flags and must pass cleanly:

| Gate | Requirement | Enforcing Test Class / Method |
| --- | --- | --- |
| **Zero confidently-wrong outputs & mandatory confirmation** | Every automatic proposal starts unconfirmed (`canReportRatios == false`); declined or invalid geometry cannot report ratios. | `CardCenteringGroundTruthTests`, `CenteringExportTests` |
| **Undisputed straight-border initial accuracy** | All 6 undisputed flat `DEV-HISTORICAL` fixtures (`IMG_0347`, `IMG_0349`, `IMG_0350`, `IMG_0352`, `IMG_0781`, `IMG_0783`) stay within `≤ 2.0 pp` on both axes untouched. `IMG_0782` has a decorative top border and no straight reference: any suggested frame must sit inside the card and stay unconfirmed. | `CardCenteringGroundTruthTests/testInitialGuidesMatchExistingDevelopmentAnnotations` |
| **Bowed-border safety** | Physically bowed border (`IMG_0351`) proposes a valid inner frame, warns about border curvature, and declines automatic confidence rather than silently reporting. | `CardCenteringGroundTruthTests/testInitialGuidesMatchExistingDevelopmentAnnotations`, `testBowedPrintedBorderDoesNotFallBackToInternalText` |
| **Manual adjustment & loupe/render fidelity** | Rendered guide placement stays within `≤ 1` device px and `≤ 0.5 pt`; direct drag, loupe, 1 px nudge, undo, and confirmation/export round-trip cleanly. | `CenteringExportTests`, `CenteringReviewTests`, `CenteringNativePrecisionTests` |
| **Geometry, determinism & EXIF invariance** | Byte-exact determinism (`INV-1`), homography/spatial math (`CenteringSpatialMeasurementTests`), and EXIF orientation invariance (`INV-6` `≤ 0.5 pp`). | `CardCenteringInvariantTests`, `CenteringSpatialMeasurementTests` |

### Disputed Historical Annotations (Tracked Transparently, Not Faked)

Per the 2026-11-24 review in [`docs/audits/release-stability-ledger.md`](../audits/release-stability-ledger.md#centering-accuracy-investigation), two historical `*.gt.json` files (`IMG_0348`, `IMG_0780`) have documented annotation defects or reference-definition conflicts (copyright/text-crossing bottom guides on `IMG_0348`, gold type banner instead of outer printed frame on `IMG_0780`).

- Historical `*.gt.json` files are **not** overwritten with detector output.
- `IMG_0347` and `IMG_0349` were re-marked on 2026-12-27 from enlarged, unannotated native-pixel strips, because their old straight guides missed the visible card edge by up to 30 px. Claude read both passes and had already seen the app's coordinates, so the readings are not blind. The old records are kept in `review/centering-evidence/diagnostics/GT-rederived/records/`.
- Both disputed fixtures still run in `testInitialGuidesMatchExistingDevelopmentAnnotations`, must produce valid outer+inner proposals requiring confirmation, and emit full error diagnostics and overlay attachments.
- Set `RUN_HISTORICAL_DISPUTED_GT_GATE=1` to re-enable the raw `≤ 2.0 pp` assertion against those two historical JSON files.

---

## 2. Opt-In Research & Simulator Benchmarks (Excluded from Default Release Gate)

Opt-in checks skip cleanly unless their environment variable is set (`1`). Skipped tests are never counted as passing evidence:

| Env Var | Scope |
| --- | --- |
| `RUN_CENTERING_RESEARCH_TESTS=1` | `#if DEBUG` print-reference pilots (`CenteringPrintPilotTests`), supplied-layout experiment (`CenteringBoundaryResolverExperimentTests`), and 36-config native ablation benchmark (`testDevelopmentAblationsRecordRecallSelectionAbstentionAndFullRatioError`). |
| `RUN_CENTERING_SIMULATOR_TIMING_GATE=1` | Simulator wall-clock check (`testREQ022AnalysisPerformanceOverAllFixtures`, `≤ 0.80 s` median / `≤ 1.50 s` max). Useful for local regression checks, but noisy under CI load. |
| `RUN_NATIVE_REFINEMENT_BENCHMARK=1` | Experimental native local refinement timing check (`testNativeV2bDevelopmentPerformanceUsesUnchangedBudget`). |
| `RUN_HISTORICAL_DISPUTED_GT_GATE=1` | Raw historical `≤ 2.0 pp` assertion on `IMG_0348` and `IMG_0780`. |

---

## 3. Physical iPhone Acceptance Gate (Open — Required Before 1.0 Ship)

Simulator runs cannot certify camera optics, distortion correction, level-indicator feel, or real hardware latency. Before shipping centering in 1.0, complete one physical-device session on a `ReleaseLocal` / `ProfileLocal` iPhone build:

- [ ] **Real-card smoke set (15–20 cards):** Mix of raw and penny-sleeved cards (Pokémon, Magic, One Piece; foil/holo; dark and light backgrounds). Target **≥ 85–90% within `≤ 2.0 pp` untouched** (median `≤ 1.0 pp`), with any miss fixed in seconds via drag + loupe.
- [ ] **On-device latency (`DEVICE-PENDING-5`):** Median **≤ 1.0 s**, max **≤ 2.0 s** from capture/import to interactive guides on the target iPhone.
- [ ] **End-to-end UX (`J08` & `DEVICE-PENDING-1..4`):** Macro/wide lens selection, geometric distortion correction, `CMMotionManager` level indicator, direct drag + loupe feel, 1-tap Confirm, and exported PNG agreement.
- [ ] **iPad & VoiceOver spot check:** Level indicator orientation on iPad and VoiceOver reachability for Confirm, Undo, and Share.

---

## 4. Explicitly Deferred to Post-1.0

These remain valid future research goals but do **not** block ScanStash 1.0:

- **`REQ-040`:** 30+ multi-photographer / multi-device capture cohort + unseen holdout + physical caliper/flatbed cross-check.
- **`REQ-052`:** Automatic graded-slab occlusion reconstruction (raw and penny-sleeved cards are the v1 auto-centering target; slabs use manual guides).
- **Curved print-reference matching (`CardCenteringPrintReference`):** `#if DEBUG`-only per-card reference library and curved observed-path transfer.
- **Sub-1.0 pp synthetic transform invariance (`INV-4/5/7/8`):** Current guided-frame invariance stays tested; stricter unattended auto-proposal transform thresholds are post-1.0.
