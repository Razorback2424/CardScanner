# Foil lab validation

Latest dated simulator results and corrections: [foil graphics simulator validation, 2026-12-01](audits/foil-graphics-simulator-validation-2026-12-01.md).

The DEBUG-only CardFoilLab bypasses normal catalog/storage/bootstrap tasks and background price scheduling. The explicit shader benchmark in the regular app waits for one asynchronous SwiftUI shape-style compile attempt and falls back to legacy on failure. Automatic selection remains legacy.

## Simulator capture

Use a dedicated QA simulator and external SSD DerivedData. The capture helper can uninstall the app by default, so set UI_PRESERVE_APP_DATA=1. Use a Debug prebuilt app to avoid repeated builds; substitute your scheme, bundle ID, device ID, external SSD paths, and actual app path. Keep the same appearance, device orientation, display scale, dynamic type, and accessibility settings. These tests require Reduce Motion and Reduce Transparency off on the dedicated QA simulator.

```bash
for state in neutral zero-intensity tilt-left tilt-right; do
  UI_DEVICE_ID="<dedicated simulator UUID>" \
  UI_PRESERVE_APP_DATA=1 \
  UI_PREBUILT_APP_PATH="<Debug .app on external SSD>" \
  UI_REQUIRE_FOIL_SHADER=1 \
  ARTIFACTS_DIR="<external SSD output>/$state" \
  scripts/ui_build_and_shoot.sh TradingCardScanner-ProfileLocal "<bundle ID>" CardFoilLab "$state"
done
python3 scripts/verify_card_foil_lab_capture.py --model material \
  --neutral "<external SSD output>/neutral" \
  --zero "<external SSD output>/zero-intensity" \
  --left "<external SSD output>/tilt-left" \
  --right "<external SSD output>/tilt-right"
```

The Python verifier requires Pillow. It checks actual screenshot pixel deltas, not just a compiler return value: the legacy control must remain stable when only Metal intensity changes, and the Metal sample must respond to intensity and tilt. Thresholds are provisional smoke checks. The JSON marker reports compiler status and geometry, not GPU output. A simulator that cannot compile the shader must report failure for this opt-in capture; don't treat fallback pixels as Metal.

Capture foil, reverse and neon presets separately for manual review of coverage and aesthetics. Inspect actual screenshots for correct blending, card edges, masks and absence of placeholder artifacts. Run the physical-device test `CardFinishRenderPlanTests/testActualShapeStyleCompilerOnDevice` and check lab output on device before considering promotion. Simulator output does not establish physical GPU quality or performance.

## Benchmark

Record the same existing CollectionFinishPerformance route on slice 1 main and slice 2 with `-card-finish-renderer legacy` and `-card-finish-renderer shader`, including live/static/disabled policies. Record legacy and shader body counts, compile result/time, registrations, frame time, GPU cost and memory separately. Compile result and counts are diagnostics, not proof of visual correctness. No automatic promotion. The lab uses synthetic art and does not run collection writes or subscribe to device motion.

## Slice 3 candidate: material calibration

The original Slice 2 Metal function stays intact. Regular explicit shader benchmarks still use Slice 2. Only the debug lab exposes the new material model, which is selected by default there. The lab compiles each function independently. Each model is shown only when its own compilation succeeds; a failure in one does not disable the other. The right sample uses legacy fallback when the selected model has not compiled, and the left can still display a successfully compiled Slice 2 reference.

Use the Metal model picker to switch the right sample between Slice 2 and Material; optionally compare Material directly against Slice 2 on the left. Keep the left sample on Legacy for automated smoke checks. The three additional sliders adjust anisotropy (directional stretch), highlight width and microstructure. All defaults are provisional approximations, not calibrated print-specific material data.

Capture the four baseline presets above with the candidate; repeat with `slice2-neutral`, `slice2-zero-intensity`, `slice2-tilt-left`, `slice2-tilt-right` and run the verifier again with `--model slice2` and the corresponding capture directories. The v2 ready marker and verifier require the actual selected/rendered model, its own successful compiler outcome, the legacy reference, the Holo material, exact preset tilt and default tuning (within float conversion tolerance), accessibility off and matching geometry/scale. Old markers, fallback and mixed-model captures cannot count as evidence. A failed unselected compiler does not invalidate a successful selected-model capture. Capture `grain-off` versus `neutral` to isolate microstructure; compare screenshots at identical geometry. The ready marker records model, material and tuning parameters. Do not compare fallback pixels as Metal. Check small surfaces for moire and excessive texture, reverse border leakage, and readability under bright highlights. No specialized print patterns or inferred masks are introduced.

Calibration evidence is still required: photograph or record a known standard foil, holo, reverse holo and Magic neon printing under the same fixed light, at neutral and opposing tilts. Record printing ID, verified finish, light geometry, exposure, card orientation and viewing distance. Compare highlight width, directional movement, spectral strength and grain against the samples before adjusting defaults. A real-card image alone does not establish physical foil coverage. Retain the existing approximate masks until print-specific coverage evidence exists.

Run the new `CardFinishRenderPlanTests/testMaterialShapeStyleCompilerOnDevice` on device. No measured optical accuracy or performance improvement is asserted. Run the same-size live/static benchmarks and assess GPU frame cost, peak memory, shader compilation cost and inactive motion counters before promoting the candidate outside the lab. Neither shader becomes the production automatic renderer in this slice. The source-level numerical spot check of the current generic-holo Fresnel-inspired weight (5:7 surface, 41×41 normalized tilt grid, nine sample points) spans approximately 0.883–0.9085, a 2.9% relative range. This is a provisional formula check, not measured reflectivity. Leave coefficients unchanged until controlled reference captures support calibration.

## Slice 4 — Collection detail integration (experimental)

In DEBUG or CARD_FINISH_PERF_HARNESS builds, launch with `-card-finish-renderer materialDetail`. The experimental host compiles only the selected shader. Collection detail alone opts in to Material; the grid and other surfaces remain legacy. The existing `shader` argument still selects Slice 2. Automatic and ordinary Release remain legacy. Compilation failure falls back to legacy without changing motion registration or eligibility.

Use the existing `CollectionFinishPerformance` route on a dedicated isolated simulator/device. Compare legacy, shader and materialDetail using identical fixture counts, artwork and policy. Verify that the HUD material evaluation count stays zero in grid-only/nonfoil controls and advances for eligible detail after compilation. Body counts are not GPU frame counts. Exercise scroll visibility, navigation back, tab changes, background/foreground, photo picker, sheets, removal confirmation, Reduce Motion, Reduce Transparency, staticAll, staticCollection and disabled. Check actual registration counts and absence of unexpected live delivery. Only decoded catalog artwork or the preexisting exact fixture exception is eligible; no authorization for arbitrary local photos, graded/sealed products or placeholders.

Capture actual physical-device screenshots and Instruments metrics (frame time, GPU cost, peak and steady-state memory) against the same baseline. Target 60 fps detail; investigate incremental GPU work above 1 ms or memory above the earlier 5 MB steady-state/10 MB peak budget. These are targets, not results. Slice 3 calibration and partial compiler failure review remain dependencies. No catalog detail integration or default rollout.

## Slice 5 — catalog preview and Collection grid comparison (experimental)

Two explicit DEBUG / CARD_FINISH_PERF_HARNESS renderer arguments extend Slice 4:

- `-card-finish-renderer materialStaticGrid`: eligible Collection grid cards use the Material shader at neutral tilt, without live grid motion registration; Collection detail retains its existing live/visibility/accessibility policy.
- `-card-finish-renderer materialLiveGrid`: eligible Collection grid cards use the Material shader with the existing passive motion channel and viewport gating. Collection detail behavior is identical to the static-grid mode.

Both modes add a static, explicitly labeled simulated Catalog detail preview only after successful shader compilation and full catalog detail resolution, exact printing identity, selected finish membership and verified physical coverage. Reject provisional or owned-only variants, stale/failed refreshes, unavailable write authority, correction flows, unsupported finishes and unresolved Pokémon print-run options. Do not derive or persist a VariantResolution for an unowned card. A personal photo remains unmodified; existing CatalogCachedImage renders the effect only on decoded artwork, never the placeholder or bundled loading image. Catalog preview does not subscribe to motion. Reduce Transparency and disabled policy remove the effect. Failure to compile preserves the previously existing Catalog appearance; the Collection renderer falls back to legacy (the explicit static-grid policy still holds). Existing automatic, legacy, shader and materialDetail modes are unchanged. These previews approximate reflectivity, not a certified physical foil mask.

Compare identical CollectionFinishPerformance grid-only, grid-with-detail and nonfoil scenarios for legacy, shader, materialDetail, materialStaticGrid and materialLiveGrid. Capture real screenshots and record body counters, registration/delivery counts, GPU frame time and peak/steady memory; static-grid mode should have no passive live registrations, and catalog preview should have none. Exercise selected finish changes, known normal/foil/reverse/unknown printings, personal photo, failed artwork, stale refresh, correction route, Reduce Motion, Reduce Transparency, disabled/staticAll/staticCollection, navigation and backgrounding. Do not interpret synthetic policy tests as rendered or physical-card validation. No production default changes, no catalog write, price, variant resolution or schema changes.

## Slice 6 — specialized motifs (experimental)

A separate stitchable shader provides five provisional effects: quiet etched satin ridges, directional textured ridges, curved surge waves, deterministic galaxy glints and larger cosmos-like glints. It uses no texture, time animation, source-layer sampling or inferred coverage mask. Fine structure fades at small view-point sizes; all colors are premultiplied and opacity bounded. The previous two shader entry points are unchanged.

Use DEBUG CardFoilLab and enable **Specialized motif laboratory** to compare synthetic control/candidate cards at fixed roll, pitch and intensity. For headless capture, pass `-ui_debug_state specialized-<etched|textured|surge|galaxy|cosmos>[-tilt-left|-tilt-right|-zero-intensity|-small]` to `scripts/ui_build_and_shoot.sh ... CardFoilLab`; the samples render above the fold and the ready marker waits for the specialized compiler, recording `specializedCompiled`, the pattern, tilt, intensity and `specializedFrame`. This section compiles independently on demand and preserves the baseline capture marker protocol. Cosmos is synthetic only: the reviewed Sylveon cohort in docs/audits/pokemon-bw-promo-family-2026-11-03/sylveon-cosmos-review.json is explicitly not installed; ordinary holo is not Cosmos evidence. Cosmic Foil is not assumed identical to Galaxy Foil. Other unsupported/conflicting/unknown treatments remain legacy.

In DEBUG / CARD_FINISH_PERF_HARNESS, `-card-finish-renderer specializedDetail` enables the separately compiled shader only on confirmed raw Magic Collection detail art with non-imported identity and no unresolved report. Exact etched finish (without competing finish-specific treatment) or a single compatible textured, surge or galaxy treatment authorizes a motif; neutral identity-only treatment such as serialization does not override it. Unknown or competing physical treatments stay on legacy. Newly eligible etched is disabled until the specialized compiler succeeds; failed compilation cannot grant new legacy eligibility. Ordinary Release, automatic, prior experimental modes, grid and Catalog previews are unchanged. No printed motif layout, rarity inference, persisted identity, pricing, acquisition or coverage changes.

Capture each lab sample at neutral/opposing tilts, zero intensity, small/large scale, Reduce Motion and Reduce Transparency. Record matching real physical printing references before adjusting parameters or approving rollout. Confirm stable positions, directional response, no aliasing, proper masks/edges, no changes to unverified/personal/graded/sealed art, and correct fallback. Run the physical-device compiler test and compare specializedDetail against legacy and materialDetail using the same device, images and lifecycle scenarios. HUD specialized counts are body evaluations, not GPU measurements. No device rendering, calibration or performance results are claimed. The reconciled Slice 3 independent compilation-gate test explicitly covers the two baseline models and rejects specialized readiness from those gates. Specialized compilation remains independent.
