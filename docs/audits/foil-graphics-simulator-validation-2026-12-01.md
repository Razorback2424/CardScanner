# Foil graphics simulator validation — 2026-11-30 / 2026-12-01

**Status:** dated simulator evidence, branch `validation/foil-graphics-0b055715` from `0b055715`. Not physical-device evidence.

Combined simulator validation of `integration/foil-graphics` at `0b055715`, followed by a bounded corrective pass on the validation branch. Procedure: [`docs/foil-lab-validation.md`](../foil-lab-validation.md).

**Scope of evidence.** All results are from one iPhone 17 / iOS 27.0 simulator (Xcode 27.2), Debug build-for-testing, with Reduce Motion and Reduce Transparency off. The simulator has no device motion, and Metal System Trace attributes GPU time to the host `WindowServer`, not to the simulated app. Nothing here establishes physical-device appearance, frame rate, GPU cost or physical foil accuracy. Screenshots and raw data are stored outside the repository, on the review SSD under `TradingCardScannerDerivedData/foil-validation-20261130/evidence/`.

## Defects found and corrected

| Defect | Root cause | Correction |
| --- | --- | --- |
| `CollectionFinishPerformance` crashed at launch | `UIImage(named: "AppIcon")` returns `nil` on iOS 27 (confirmed with lldb), so the fixture hit `preconditionFailure` | Fixture artwork is drawn in code at a fixed size and with fixed colors |
| Slice 2 and Material put a haze over the whole card | `.screen` of near-white light that was not localized. At neutral tilt, 83–87% of the card had alpha > 0.05; a never-zero shoulder supplied 53% of the alpha, and the core stripe was wide | Core width ×0.55, core gain ×1.4, compact-support shoulder (floor 0.4), applied in both functions |
| Periodic diamond lattice in Material | Microstructure is the product of two fixed sinusoids; 63% of its 0.72/255 contribution falls in 8 frequency bins | Default `grainStrength` is 0 for every material; the lab slider stays for comparison |
| Specialized motifs could not be captured headlessly | No launch presets existed | `-ui_debug_state specialized-<motif>[-tilt-left\|-tilt-right\|-zero-intensity\|-small]` |
| Catalog preview could not be validated in fixtures | The fixture card had no certified finish coverage, and the DEBUG overlay routes sat outside the renderer-selection environment scope | A DEBUG `-artwork` state uses certified `cel25-1` with real artwork; the overlays receive the renderer environment explicitly |

A numpy port of both shader formulas reproduces the actual screenshots to within 0.3–0.45/255 mean absolute error. Candidate corrections were evaluated with that model before any code changed.

## Measurements

Collection detail (Charizard fixture, neutral tilt). Columns are 5th-percentile luminance / luminance std / mean saturation / mean |Δ| from raw art, on 0–255 values:

| Renderer | Before | After |
| --- | --- | --- |
| Raw art (finish disabled) | 32.2 / 58.2 / 92.5 / 0 | — |
| Legacy | 35.4 / 60.7 / 89.0 / 10.3 | unchanged |
| Slice 2 | 51.8 / 51.1 / 82.7 / 15.9 | 38.2 / 55.0 / 87.9 / 9.3 |
| Material | 51.6 / 51.0 / 82.3 / 16.1 | 37.9 / 54.7 / 86.9 / 9.5 |

- Grid tile difference from legacy: Slice 2 12.1 → 6.5; Material static grid 12.7 → 7.0.
- Catalog preview on real `cel25-1` artwork, |Δ| from raw: 14.2 (model reconstruction of the original shader) → 8.1 (actual capture). It appears only in `materialStaticGrid`/`materialLiveGrid`, and is absent for `materialDetail` and the `disabled` policy.
- Lab verifier passes both models after the correction. Neutral-vs-zero delta 39.6 → 25.9 (Material); left-vs-right tilt response 44.3 → 44.8.
- All five specialized motifs compile. Mean |Δ| neutral vs zero intensity is 5.3–12.1, and left vs right tilt 2.9–8.0. Fine structure fades at the small size.
- Benchmark counters behave as documented: static grid 0 live registrations; live grid 4; `staticAll`, `staticCollection`, `disabled` and the non-foil control 0; sensor callbacks 0 (simulator).
- Memory: every renderer, legacy included, lands bimodally at ~325–340 or ~382–396 MB. On the upper plateau, renderers agree with legacy within about ±5 MB (largest: static grid +3–5 MB with detail open). Peaks vary ±25 MB for legacy alone, so the simulator cannot evaluate the 10 MB peak budget.
- `CardFinishRenderPlanTests` and `CardFinishMotionSourceTests`: 53 run, 0 failures. The 3 on-device compiler tests are skipped by design. Verifier script tests pass.

## Open items (not changed pending owner evaluation)

- Foil remains visibly lifted (lab 5th-percentile luminance 73 → 52 against raw 0); its profile is broader.
- On static surfaces (catalog preview, static grid) the highlight is parked across the card centre, which can tint body text.
- Galaxy glints largely fade out at a 181 pt card width.
- Shader contrast remains below legacy (std 55 vs 60.7).
- The cause of the ~60 MB memory bimodality is not identified; it is not renderer-specific.
- Scan-receipt row in `MagicTreatmentSlice4` renders without text (unrelated, not investigated).
- Still required: physical-device evaluation, the three on-device compiler tests, Instruments on device, real-card calibration and coverage evidence, and reverse-mask geometry.
