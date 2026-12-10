# App Test Guide

**Scope:** `TradingCardScannerTests/`. Also follow the root [`AGENTS.md`](../AGENTS.md). Before changing an expectation, read the guide for the code under test: [`TradingCardScanner/`](../TradingCardScanner/AGENTS.md), [`Services/`](../TradingCardScanner/Services/AGENTS.md), [`Models/`](../TradingCardScanner/Models/AGENTS.md), [`Views/`](../TradingCardScanner/Views/AGENTS.md), [`Games/`](../TradingCardScanner/Games/AGENTS.md).

## Filenames do not identify test classes

`-only-testing:` selects **classes**, and many files declare several classes or a class whose name differs from the file. Running the class named after a file often misses the tests you need. Look up the declaring file instead of guessing:

```bash
grep -rn "class CenteringNativePrecisionTests" TradingCardScannerTests
```

```bash
grep -rhoE "class [A-Za-z0-9_]+ *: *XCTestCase" TradingCardScannerTests/CenteringExportTests.swift
```

Notable multi-class files: `CenteringExportTests.swift`, `OpusImplementationPlanTests.swift`, `UncoveredSurfaceTests.swift` (17 surface/smoke classes), `YuGiOhIntegrationTests.swift`, `BrowseFeatureTests.swift`, `PokemonCatalogTests.swift`, `PokemonCatalogSliceBTests.swift`, `SignedCatalogReleaseStoreTests.swift`, `VariantResolverTests.swift`, `CenteringNativeResearchTests.swift`.

## Catalog health and exact-quote tests (November 2026)

- `ActiveCatalogHealthExportTests` is declared inside
  `BrowseFeatureTests.swift`, **not** a file named after the class.
  The catalog coverage workflow explicitly selects this class. It checks
  discovery/finish issue classification and generated CSV behavior, but
  does not prove the physical iPhone file-export flow or full provider coverage.
  It also covers the shared `ScryfallRequestPacer`.
- `ScryfallBulkCatalogHealthTests` (Magic bulk-file index, gzip streaming and
  download validation) and `CatalogPriceAuditTests` (targeted price audit
  scope and throttle stop) are also declared in `BrowseFeatureTests.swift`
  and are selected by the same workflow. They use local fixtures, not the
  live Scryfall file.
- `JustTCGContractTests` lives in `JustTCGContractTests.swift`. When changing
  exact quote/history fallback, include the reviewed Pokémon promo cases,
  quote-lifecycle/expiry guards, and existing-price preservation. Also test
  affected card detail and storage-generation behavior; a chart point is not
  automatically a current quote.
- Publisher-side EB-05 and offline catalog-health logic have separate Python
  regressions: `scripts/tests/test_one_piece_eb05_market.py` and
  `scripts/tests/test_catalog_health_export.py`. These cannot replace
  iOS integration/device checks.

## Centering: behavior → class

| Changed behavior | Class | File |
| --- | --- | --- |
| Typed numbers, Done, localized input, blur/refocus/removal | `CenteringNativePrecisionTests` | `CenteringExportTests.swift` |
| Boundary choices and their provenance | `CenteringBoundaryEvidenceTests` | `CenteringExportTests.swift` |
| Guide editing, confirmation, export, rotation, zoom/pan | `CenteringExportTests` | `CenteringExportTests.swift` |
| Detection, pixel kernels, synthetic scenes | `CardCenteringAnalyzerTests` | `CenteringExportTests.swift` |
| Review rendering, stale review/share snapshots | `CenteringReviewTests` | `CenteringReviewTests.swift` |
| Spatial ratios, coordinate transforms | `CenteringSpatialMeasurementTests` | `CenteringSpatialMeasurementTests.swift` |
| Ground-truth fixtures through the production pipeline | `CardCenteringGroundTruthTests` | `OpusImplementationPlanTests.swift` |
| Measurement invariants | `CardCenteringInvariantTests` | `OpusImplementationPlanTests.swift` |
| Frozen fixture manifests | `CardCenteringCorpusManifestTests` | `OpusImplementationPlanTests.swift` |

Example for a precision-editor change: `-only-testing:TradingCardScannerTests/CenteringNativePrecisionTests`.

## Running

Use the ProfileLocal scheme for local tests. Keep derived data and result bundles on the external SSD, in the workstream's persistent folder (see the root guide). Build once, then run selected classes without rebuilding:

```bash
xcodebuild build-for-testing -project TradingCardScanner.xcodeproj -scheme TradingCardScanner-ProfileLocal -destination "platform=iOS Simulator,id=<SIMULATOR_ID>" -derivedDataPath "<SSD>/TradingCardScannerDerivedData/<workstream>/DebugRemoteLocal"
```

```bash
xcodebuild test-without-building -project TradingCardScanner.xcodeproj -scheme TradingCardScanner-ProfileLocal -destination "platform=iOS Simulator,id=<SIMULATOR_ID>" -derivedDataPath "<SSD>/TradingCardScannerDerivedData/<workstream>/DebugRemoteLocal" -resultBundlePath "<SSD>/TradingCardScannerDerivedData/<workstream>/results/<run>.xcresult" -only-testing:TradingCardScannerTests/<Class>
```

After a source change, rerun `build-for-testing` against the same folder; it rebuilds incrementally.

Select classes (or `<Class>/<testMethod>`) by changed behavior; widen to neighboring suites when the change crosses a boundary named in the source guides.

## Writing tests

- The project lists files explicitly. Add a new test file, and any fixture it reads, to the `TradingCardScannerTests` target in `TradingCardScanner.xcodeproj`; a fixture that is not in the bundle makes tests skip or fail for the wrong reason.
- Prefer retained inputs (`Fixtures/`, root `TestFixtures/`) and existing injection seams (`…ForTesting` hooks) over live providers, wall-clock waits, or randomness.
- When a Browse test needs a pre-existing reference quote, seed it directly in the test's private in-memory store and require the save to succeed. `ReferenceQuoteStore.store` is best effort and can skip the fixture write under app-wide lock contention. Exercise it directly when the write behavior is the subject of the test. [Diagnosed fixture race and CI evidence](../docs/plans/r2-price-v2-client.md#known-ci-failures-during-pr-122-validation)
- Keep expected results independent of the implementation under test; do not regenerate an expectation from the code you just changed.

## Reporting evidence

- Record source SHA (plus whether the tree was dirty), configuration, destination, selected tests, result bundle path, failures, and skips.
- A filtered run is not complete-target evidence; say which it is.
- Check whether XCTest started before diagnosing a red simulator job. A test-runner launch failure such as Mach error `-308` leaves the test outcome unknown. Rerun the failed job on the same commit and check its case results.
- Opt-in checks are gated by environment (for example `RUN_NATIVE_REFINEMENT_BENCHMARK`, `RUN_CENTERING_RESEARCH_TESTS`, `RUN_CENTERING_SIMULATOR_TIMING_GATE`, `RUN_HISTORICAL_DISPUTED_GT_GATE`, `TCS_ENTITLED_INTEGRATION`). A skipped test provides no passing evidence for its behavior.
- When a test fails, check the product contract (the relevant guide and current plan) before changing either the expectation or production code. Do not record current pass counts in this file.
