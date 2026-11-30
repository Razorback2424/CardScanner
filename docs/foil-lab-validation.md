# Foil lab validation (slice 2)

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
python3 scripts/verify_card_foil_lab_capture.py \
  --neutral "<external SSD output>/neutral" \
  --zero "<external SSD output>/zero-intensity" \
  --left "<external SSD output>/tilt-left" \
  --right "<external SSD output>/tilt-right"
```

The Python verifier requires Pillow. It checks actual screenshot pixel deltas, not just a compiler return value: the legacy control must remain stable when only Metal intensity changes, and the Metal sample must respond to intensity and tilt. Thresholds are provisional smoke checks. The JSON marker reports compiler status and geometry, not GPU output. A simulator that cannot compile the shader must report failure for this opt-in capture; don't treat fallback pixels as Metal.

Capture foil, reverse and neon presets separately for manual review of coverage and aesthetics. Inspect actual screenshots for correct blending, card edges, masks and absence of placeholder artifacts. Run the physical-device test `CardFinishRenderPlanTests/testActualShapeStyleCompilerOnDevice` and check lab output on device before considering promotion. Simulator output does not establish physical GPU quality or performance.

## Benchmark

Record the same existing CollectionFinishPerformance route on slice 1 main and slice 2 with `-card-finish-renderer legacy` and `-card-finish-renderer shader`, including live/static/disabled policies. Record legacy and shader body counts, compile result/time, registrations, frame time, GPU cost and memory separately. Compile result and counts are diagnostics, not proof of visual correctness. No automatic promotion. The lab uses synthetic art and does not run collection writes or subscribe to device motion.
