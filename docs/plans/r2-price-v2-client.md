# Stage 2 — Production v2 price client & release preparation

**Status, 2026-12-06 — Stage 2 cutover complete.** PR #122 (`081825ee`, merged into `main` as `9164c425`) activated `TCGCSV_PRICE_BASE_URL` `v2` and was installed on the owner's iPhone. All eight Cloudflare cache rules (4 staging + 4 production) are active, `catalog.scan-stash.com` now resolves to Cloudflare R2 (live prices match the Firebase backup, Pokémon/One Piece catalogs load, and edge cache/bypass headers verified), and `FIREBASE_QUOTA_MODE=strict` is set for the 30-day Firebase rollback window. Only a live phone-to-R2 price refresh remains to be observed on the next due refresh (the iPhone reported "No prices due for refresh").

**Owner decision, 2026-12-03.** The owner closed the observation window early. On the same date the production hostname still resolved to Firebase, and live v1 build markers and v2 price pointer bytes matched across R2 staging, the production hostname, and direct Firebase. The [latest strict rollback-readiness job](https://github.com/Razorback2424/CardScanner/actions/runs/47170567594) succeeded. The approved catalog publication, physical-device rehearsal, release validation, and DNS cutover gates remain separate.

**Status, November 28, 2026.** The v2 price client (PR #71), canonical catalog hostname / release-gate preparation (PR #78), pre-switch client hardening (PR #80), live Cloudflare staging cache verification + enforced R2-first price publication + strict rollback readiness (PR #83 / PR #84), the 4-endpoint `ios-release-gate.yml` `Release` build matrix, 4-game iOS 27.0 simulator live v2 R2 vs. Firebase parity verification, non-destructive roll-forward rehearsals, and the automated [7-day dual-host parallel validation ledger](stage2-parallel-validation-ledger.md) (`IN_PROGRESS`, Day 1 of 7 from `2026-11-28T15:38:07Z`) are complete. Production builds remain on **v1** (`https://catalog.scan-stash.com/market-prices/v1`). Full release readiness is **not** yet claimed: shared `full-app-tests` (`46161724298`) **FAILED** (`3,691` passed, `11` failed, `0` Stage 2 regressions; `6` reproduced locally including `1` shipping-path `LR03` centering failure and `5` `#if DEBUG` research gates), and the owner-controlled physical-device, approved-catalog-under-enforcement, 7-day parallel window completion, v2 release activation, and CNAME cutover gates below remain open. CloudKit settings, JustTCG proxy/App Check settings, and catalog authority modes are unchanged.

## Client contract

The shared TCGCSV product-price actor ([`TCGCSVProductPriceSource.swift`](../../TradingCardScanner/Services/TCGCSVProductPriceSource.swift)) consumes either `/market-prices/v1` or `/market-prices/v2` through the existing `TCGCSV_PRICE_BASE_URL` Info.plist build setting:

- **Schema v2 integrity & forward compatibility:** Validates `schemaVersion == 2`, content-addressed `build` SHA-256 identity (cross-checked against the Python-generated fixture [`TCGCSVPriceV2ManifestParity.json`](../../TradingCardScannerTests/Fixtures/TCGCSVPriceV2ManifestParity.json)), bounded relative paths (accepting any positive integer TCGPlayer category ID and future `scopes/<game>.json` entries up to 20,000 files / 4 MiB manifest / 512 MiB build), paired `products`/`prices` entries, and exact byte count and SHA-256 on every group file before decoding.
- **File-backed marker persistence:** Persists `TCGCSVMirrorBuildMarker` checks and v2 manifests in `Application Support/TCGCSVMirrorBuildMarker-v1/` (`isExcludedFromBackup = true`) rather than `UserDefaults`, migrating and cleaning up any legacy `UserDefaults` blob automatically on launch.
- **Same-day corrections:** Distinct `build` hashes invalidate cached groups even when `sourceBuild` is unchanged.
- **Existing cache compatibility:** Existing v1 group snapshots decode with optional `verifiedBuildID: String?`; upgrading to v2 keeps cached prices available offline without restamping original capture dates and persists `verifiedBuildID` on the first successful v2 refresh.
- **Bootstrap and no-downgrade boundary:** A v2-configured client may fall back to sibling `/market-prices/v1` **only** on a confirmed HTTP 404 for `/market-prices/v2/latest.json` before ever accepting v2. Invalid manifests, hash/size mismatches, transport errors, HTTP 5xx outages, and any missing pointer after v2 has been accepted (persisted across relaunch) never downgrade to v1. There is no automatic cross-host fallback to Firebase; infrastructure rollback uses a DNS change to the verified Firebase backup.

## Canonical catalog hostnames & dependency audit (PR #78)

All production catalog origins now use the provider-independent hostname `https://catalog.scan-stash.com`:

| Game | Production base URL | Rollout mode | Key pins |
| --- | --- | --- | --- |
| Pokémon | `https://catalog.scan-stash.com` (`POKEMON_CATALOG_ALLOWED_ORIGIN_HOST = catalog.scan-stash.com`) | `remote-authority` | `pokemon-catalog-production-2026-09-18-01` (unchanged) |
| One Piece | `https://catalog.scan-stash.com` | `remote-authority` (`ONE_PIECE_COLLECTION_WRITES = YES`) | `one-piece-production-2026-10-23-01` (unchanged) |
| Magic | `https://catalog.scan-stash.com` (corrected from `scanstash-catalog-prod.web.app` in [`MagicCatalogProduction.xcconfig`](../../Config/MagicCatalogProduction.xcconfig) and [`MagicCatalogUpdateClient.swift`](../../TradingCardScanner/Services/MagicCatalogUpdateClient.swift)) | `legacy-live` (unchanged) | `pokemon-catalog-production-2026-09-18-01` (unchanged) |
| Yu-Gi-Oh! / Lorcana | Bundled seeds in production; Yu-Gi-Oh! origin validator permits `catalog.scan-stash.com` and `scanstash-catalog-prod.web.app` | Unchanged | Unchanged |

Retained Firebase (`scanstash-catalog-prod.web.app`) and R2 staging (`catalog-staging.scan-stash.com`) references are intentionally scoped to:

- Publishing workflows and R2-first staging origin reads (`.github/workflows/{pokemon,one-piece,magic,yugioh}-catalog.yml`).
- Firebase backup deploy, readback verification, rollback readiness checks, and recovery rehearsals (`scripts/rollback_readiness.py`, `scripts/catalog_hosting_cache.py`, `scripts/market_price_rollback.py`, `scripts/restore_catalog_hosting_site.sh`, `scripts/publish_one_piece_local.py`).
- Explicit build-setting override allowlists in `TCGCSVPriceMirror.baseURL`, `OnePieceCatalogBootstrapConfiguration`, and `YuGiOhCatalogBootstrap.productionEndpoint` for staging and Firebase rollback client validation.
- Staging-only configuration (`Config/PokemonCatalogStaging.xcconfig`, not included in production) and historical documentation.

## Supported pricing verification configurations

Use the existing `TCGCSV_PRICE_BASE_URL` Xcode build setting across all four configurations without modifying tracked `.xcconfig` files during validation:

| Configuration | `TCGCSV_PRICE_BASE_URL` | Intended use |
| --- | --- | --- |
| **Current production (checked-in default)** | `https://catalog.scan-stash.com/market-prices/v1` | Default `Release` / `Debug` builds until live activation gates pass |
| **R2 staging validation** | `https://catalog-staging.scan-stash.com/market-prices/v2` | Direct v2 client validation against R2 staging (`xcodebuild ... TCGCSV_PRICE_BASE_URL=https://catalog-staging.scan-stash.com/market-prices/v2`) |
| **Firebase rollback validation** | `https://scanstash-catalog-prod.web.app/market-prices/v2` | Direct v2 client rehearsal against verified Firebase backup (`xcodebuild ... TCGCSV_PRICE_BASE_URL=https://scanstash-catalog-prod.web.app/market-prices/v2`) |
| **Future production v2** | `https://catalog.scan-stash.com/market-prices/v2` | Authorized production v2 release candidate (`xcodebuild ... TCGCSV_PRICE_BASE_URL=https://catalog.scan-stash.com/market-prices/v2`, then one-line xcconfig activation) |

### Exact one-line production v2 activation change (when authorized)

In [`Config/PokemonCatalogProduction.xcconfig`](../../Config/PokemonCatalogProduction.xcconfig), change only:

```xcconfig
-TCGCSV_PRICE_BASE_URL = https:/$()/catalog.scan-stash.com/market-prices/v1
+TCGCSV_PRICE_BASE_URL = https:/$()/catalog.scan-stash.com/market-prices/v2
```

And update the checked-in default assertion in `OnePieceIntegrationTests.testBuiltAppConfiguresOnePieceMarketPriceFeed` (`TradingCardScannerTests/OnePieceIntegrationTests.swift`) and `.github/workflows/ios-release-gate.yml` in that tightly bounded activation PR.

## Effective application configuration verification

[`.github/workflows/ios-release-gate.yml`](../../.github/workflows/ios-release-gate.yml) verifies compiled `Release` `TradingCardScanner.app/Info.plist` and `xcodebuild -showBuildSettings` on every PR and manual dispatch:

- Confirms `https:/$()/` expands cleanly with no unresolved `$(` or `/$()/` tokens.
- Confirms canonical hostnames (`https://catalog.scan-stash.com`) for Pokémon, One Piece, and Magic; Magic `legacy-live`; byte-identical pinned keys; `NO_CLOUDKIT`; and unchanged empty proxy/App Check/privacy/support URLs.
- Rejects any staging (`catalog-staging.scan-stash.com`) or Firebase (`scanstash-catalog-prod.web.app`) hostname in production-designated Release builds.
- Confirms an explicit `TCGCSV_PRICE_BASE_URL=https://catalog.scan-stash.com/market-prices/v2` override reaches the compiled `TradingCardScanner.app/Info.plist`.
- Supports manual `workflow_dispatch` with `price_endpoint` (`production-v1`, `production-v2`, `staging-v2`, `firebase-rollback-v2`) plus the full-app test job (`full-app-tests`).

## Production v2 activation checklist & open live gates

Do **not** switch production from `v1` to `v2` or declare full release readiness until every prerequisite and open item below is resolved:

1. [x] PRs #73–84 reviewed, passing all applicable CI checks, and merged into `main` (`b713cbde`).
2. [x] Live R2-first pricing publication under `CLOUDFLARE_CACHE_ENFORCE=true` verified end to end ([`yugioh-catalog.yml` run `46158438489`](https://github.com/Razorback2424/CardScanner/actions/runs/46158438489): `origin_verified=true`, `cache_verified=passed`, 68,252 priced lanes / 53,664 products / 691 groups).
3. [ ] **Live approved R2-first catalog publication under `CLOUDFLARE_CACHE_ENFORCE=true`:** Remaining open pending an owner-approved catalog candidate (`pokemon-catalog.yml` run [`46160541844`](https://github.com/Razorback2424/CardScanner/actions/runs/46160541844) classified `authority` and `magic-catalog.yml` run [`46161873784`](https://github.com/Razorback2424/CardScanner/actions/runs/46161873784) classified `newSet`, both awaiting manual approval).
4. [x] Live Firebase v2 backup verified with preserved historical catalog revisions (`v1` rev `21–26`, `one-piece/v1` rev `2–7`) and earlier v2 price builds (`3` retained builds in `history.json`).
5. [x] Recovery & roll-forward rehearsals verified offline ([`46160858877`](https://github.com/Razorback2424/CardScanner/actions/runs/46160858877) `allPassed: true`) and live non-destructive (`pokemon` rev `26→25→27` verified; `one-piece` rev `7/6` verified after PR #84).
6. [x] Live Cloudflare staging cache rules verified via [`r2-cache-verification.yml` run `46155407293`](https://github.com/Razorback2424/CardScanner/actions/runs/46155407293) (`matchedRuleCount=4`, `MISS`→`HIT` on immutables & extensionless pricing, `DYNAMIC` + `304` on mutables, `DYNAMIC` + `max-age=300` on legacy v1, and non-negative-cached 404 probe `BYPASS`→`MISS` + cleanup).
7. [x] Live targeted Cloudflare invalidation and canonical client-visible readback verified under enforcement ([`46158438489`](https://github.com/Razorback2424/CardScanner/actions/runs/46158438489)).
8. [x] Strict Firebase rollback readiness reporting ([`r2-rollback-readiness.yml` run `46160858877`](https://github.com/Razorback2424/CardScanner/actions/runs/46160858877), `quota_mode=strict`) reporting `READY`.
9. [x] Firebase custom-domain HTTPS certificate (`catalog.scan-stash.com` via SNI on Firebase: 78.37 d headroom; `scanstash-catalog-prod.web.app`: 58.3 d headroom) and quota headroom (`88.12%` storage, `98.24%` 24h / `89.01%` 30d bandwidth) verified.
10. [ ] **Firebase rollback client rehearsal (direct host):** Simulator parity **Done (2026-11-28)** on iOS 27.0 simulator (`TradingCardScanner-ProfileLocal`): both `https://catalog-staging.scan-stash.com/market-prices/v2` and `https://scanstash-catalog-prod.web.app/market-prices/v2` passed **5/5** live + parity tests (`0` failed, `0` skipped) with identical build `85cae384...59bb` (`1,386` files) and identical 4-game quotes. **Physical device rehearsal remains open.**
11. [ ] **`ios-release-gate.yml` matrix & full release readiness:** All 4 `Release` build configurations + compiled `Info.plist` checks passed on `main` (`production-v1` [`46161724298`](https://github.com/Razorback2424/CardScanner/actions/runs/46161724298), `staging-v2` [`46168382414`](https://github.com/Razorback2424/CardScanner/actions/runs/46168382414), `firebase-rollback-v2` [`46171098270`](https://github.com/Razorback2424/CardScanner/actions/runs/46171098270), `production-v2` [`46174627673`](https://github.com/Razorback2424/CardScanner/actions/runs/46174627673)); equivalence established because `full-app-tests` is endpoint-invariant. Shared `full-app-tests` (`46161724298`) **FAILED** (`3,691` passed, `11` failed, `0` Stage 2 regressions) and remains unresolved; release readiness is held pending local failure triage below, physical device verification, and release archive sign-off.
12. [x] **Dual-host observation period:** Closed early by the owner on 2026-12-03. The [automated ledger](stage2-parallel-validation-ledger.md) retains the measurement against the original 168-hour target. Scheduled rollback readiness checks continue.

### `ios-release-gate.yml` Endpoint Matrix & `full-app-tests` Triage (2026-11-28)

| Endpoint | Workflow Run | `release-build` (`Release` + `Info.plist`) | `TCGCSV_PRICE_BASE_URL` Verified | Notes |
| --- | --- | --- | --- | --- |
| `production-v1` | [`46161724298`](https://github.com/Razorback2424/CardScanner/actions/runs/46161724298) (`c9343034`) | **Passed** (`30m42s`) | `https://catalog.scan-stash.com/market-prices/v1` | Also verified `production-v2` override `Info.plist`; shared `full-app-tests` **FAILED** (`3,691/3,702`, `11` failures; unresolved). |
| `staging-v2` | [`46168382414`](https://github.com/Razorback2424/CardScanner/actions/runs/46168382414) (`c9343034`) | **Passed** (`25m26s`) | `https://catalog-staging.scan-stash.com/market-prices/v2` | Local iOS 27.0 simulator passed **5/5** live 4-game v2 tests (`85cae384...59bb`). |
| `firebase-rollback-v2` | [`46171098270`](https://github.com/Razorback2424/CardScanner/actions/runs/46171098270) (`b713cbde`) | **Passed** (`28m37s`) | `https://scanstash-catalog-prod.web.app/market-prices/v2` | Local iOS 27.0 simulator passed **5/5** live 4-game v2 tests (`85cae384...59bb`). |
| `production-v2` | [`46174627673`](https://github.com/Razorback2424/CardScanner/actions/runs/46174627673) (`b713cbde`) | **Passed** (`22m18s`) | `https://catalog.scan-stash.com/market-prices/v2` | Zero staging/Firebase host leakage in `Info.plist`; `NO_CLOUDKIT` preserved. |

All 11 failures in shared `full-app-tests` (`46161724298`) were individually checked locally under `-scheme TradingCardScanner -configuration Debug -parallel-testing-enabled NO` on iOS 27.0 simulator (`6957426B-9EAD-4E76-8CBB-9096C489233D`):

- **1 Shipping-path failure (reproduced locally, pre-existing open `LR03` defect):** `CardCenteringGroundTruthTests.testInitialGuidesMatchExistingDevelopmentAnnotations` (6 assertions, `2.30–10.97` pp initial-guide error).
- **5 Non-shipping `#if DEBUG` centering/research pilot failures (reproduced locally):** `CenteringBoundaryResolverExperimentTests.testSuppliedLayoutRecoversReviewedBoundaryRegions` (`IMG_0780`) and 4 `CenteringPrintPilotTests` (`testFoilGengarNativeFrameTransferResearch`, `testPrismaticPrintUsesColorIdentityAndNativePhotoEdges`, `testReferenceLibraryDevelopmentCorpusSelectsFoilGengar`, `testUnrelatedPhotosFallBackAndLatencyStaysWithinBudget` at `1.636 s` local / `2.180 s` CI).
- **4 CI VM timing / daemon / layout failures that passed locally (`0` failures in exact local `Debug` reproduction):** `CardCenteringInvariantTests.testREQ022AnalysisPerformanceOverAllFixtures` (passed `5.048 s` local vs slow `macos-15-intel` CI `2.081 s`), `CollectorToolsTests.testLocalStoreKitPendingApprovalDoesNotGrantEarlyOrPurchaseAgain` (passed `0.096 s`), `CollectorToolsTests.testLocalStoreKitPurchaseStoreReconstructionRestoreRefundAndPhotoZIP` (passed `0.572 s`), and `DetailDeletionRenderTests.testFinishEditorRendersRetainedLegacyValueAndLoadFailureAtAccessibleSizes` (passed `5.018 s` local `Debug` and `5.339 s` `TradingCardScanner-ProfileLocal`; SwiftUI layout race on CI VM).
- **1 Local `XCTSkip` case (`CollectorToolsTests.swift:420`):** `CollectorToolsTests.testLocalStoreKitInterruptedPurchaseReconcilesAfterIssueResolution` hit existing Xcode 27.1 `XCTSkip` locally (`0.247 s`; timed out in 5 s StoreKit daemon wait on CI VM).

### Known CI failures during PR #122 validation

**Recorded 2026-12-05.** PR #122 remains in draft. Use the exact commit and job log to distinguish a failed assertion from a simulator failure before investigating the price feed. [Production v2 price activation PR](https://github.com/Razorback2424/CardScanner/pull/122)

- **Browse pricing fixture race.** `testConfirmedSameSourceMissKeepsSharedQuoteOutOfColdBrowse` and `testDefinitiveNoQuoteClearsSharedEvidenceUnlessItIsNewerAndCurrent` originally seeded quotes through `ReferenceQuoteStore.store`. That production method makes one non-waiting attempt at the app-wide write lock. A controlled test reproduced the missing fixture while the lock was held. After seeding the quote directly, the production confirmed-miss path retained $42 as last-known evidence and excluded it from current Browse prices. The test-only fix in `490ca948` saves fixture quotes directly in private in-memory SwiftData stores. Both tests passed 20 runs each, then all 110 `BrowseFeatureTests` passed on iOS 27.0. If either assertion fails again, check that CI ran the fixture fix and that the quote was saved before Browse read it. [Failed pre-fix run](https://github.com/Razorback2424/CardScanner/actions/runs/47567733188/job/145840444577) · [Fixture fix](https://github.com/Razorback2424/CardScanner/commit/490ca948)
- **Simulator launch failure.** The first catalog job on `490ca948` exited with code 65 after Mach error `-308` while installing or launching the test runner. XCTest never started. When this signature recurs, rerun the failed job on the same commit and look for named test cases and totals before treating it as an app regression. The rerun executed 2,183 tests with seven skips and zero failures, including passes for both repaired Browse tests. [Launch failure](https://github.com/Razorback2424/CardScanner/actions/runs/47583282050/job/145872413961) · [Passing rerun](https://github.com/Razorback2424/CardScanner/actions/runs/47583282050/job/145877047451)
- **Separate full-app validation.** The PR run on `3104d604` and the fresh `main` baseline on `55779a92` failed the same eleven test cases. These include the Browse header-rendering case, centering, StoreKit, and detail rendering. Both runs passed the two Browse pricing tests. Track the matching failures as baseline release issues. The passing catalog rerun covers the final fixture fix on `490ca948`. [PR full-app result](https://github.com/Razorback2424/CardScanner/actions/runs/47567746413/job/145823264958) · [Current main baseline](https://github.com/Razorback2424/CardScanner/actions/runs/47582869346/job/145871124237)
- **Confirmed-miss write contention (`recordConfirmedMisses`, fixed locally on `504f7047`, dirty).** A follow-up full-app run on `490ca948` (`47589712539/145892964946`) failed `testConfirmedSameSourceMissKeepsSharedQuoteOutOfColdBrowse` even though the `$42` fixture was saved: Browse still showed `$42` as current after a confirmed miss. Root cause: `ReferenceQuoteStore.recordConfirmedMisses` used `writePriceCheck` with `CollectionWriteSerializer.perform(..., timeout: .immediate)` and a 10 × 80 ms (~800 ms) retry cap on the process-global serializer; under full-app host contention exceeding 800 ms, `recordConfirmedMisses` silently returned without persisting `lastConfirmedMissAt`. Fix: `writePriceCheck` now accepts `maximumAttempts` (default 10 for best-effort failures) and `recordConfirmedMisses` uses 75 attempts (~6 s budget); `QuoteCacheTests.testConfirmedMissSurvivesLongerSerializerContention` verifies persistence across a 1.0 s exclusive lock. Verified locally on `TradingCardScanner-ProfileLocal` simulator (`iPhone 17`, iOS 27.0, `/tmp/TradingCardScannerDerivedData/confirmed-miss-and-parity-v2.xcresult`): `QuoteCacheTests` + both `BrowseFeatureTests` confirmed-miss cases + Stage 4/Browse suites passed (`96 executed, 0 failures, 2 skipped`). Committed and pushed as `081825ee` on `codex/stage2-production-price-v2` (PR #122).

## Reconciled DNS Status & Owner-Only Checklist

- **DNS reconciliation (verified 2026-11-28):** `scan-stash.com` authoritative nameservers are **already migrated** from Bluehost to Cloudflare (`jillian.ns.cloudflare.com.`, `yisroel.ns.cloudflare.com.`). Do **not** repeat the Bluehost-to-Cloudflare zone transfer. `catalog-staging.scan-stash.com` already resolves through Cloudflare R2 edge IPs, while `catalog.scan-stash.com` still resolves to `scanstash-catalog-prod.web.app` until cutover.

**Completed owner cleanup & remaining owner-only actions (requiring credentials, physical device, release approval, DNS cutover, or calendar time):**

1. **Credentials cleanup — Completed (verified 2026-11-28):** Owner confirmed the temporary Cloudflare Setup API token is deleted; only least-privilege `CLOUDFLARE_CACHE_PURGE_TOKEN` and `CLOUDFLARE_RULES_READ_TOKEN` remain.
2. **Approved catalog publication under enforcement:** The [reviewed One Piece run](https://github.com/Razorback2424/CardScanner/actions/runs/46919314577) passed primary R2 publication and Cloudflare cache verification on 2026-12-02. That run's Firebase backup job was cancelled. The [separate strict rollback job](https://github.com/Razorback2424/CardScanner/actions/runs/47170567594) subsequently passed on 2026-12-03.
3. **Physical-device & launch prerequisites:** Verify `staging-v2` and `firebase-rollback-v2` builds plus locked-device storage/camera behavior on a physical iPhone; resolve or explicitly waive open launch prerequisites (`LR01`–`LR06` including empty privacy/support URLs and `LR03` centering accuracy) before App Store submission.
4. **Dual-host observation window:** Closed early by the owner on 2026-12-03. Scheduled parity checks and strict rollback-readiness monitoring continue.
5. **Production v2 release & cutover — Completed 2026-12-06:** PR #122 (`081825ee`, merged as `9164c425`) shipped `TCGCSV_PRICE_BASE_URL` `v1 → v2` and was installed on the owner's iPhone; all eight Cloudflare cache rules (staging + production) were activated, `catalog.scan-stash.com` DNS moved to R2 with live price/catalog/cache parity verified, and `FIREBASE_QUOTA_MODE=strict` was enabled for the 30-day Firebase rollback window. Observe the next due phone-to-R2 price refresh on device.

## Release distribution, DNS cutover, and abort sequence

1. **Pre-cutover order:** Because `catalog.scan-stash.com` still points to Firebase before cutover, Firebase **must** already be serving verified v2 builds before shipping the production v2 app release.
2. **Ship v2 app release:** Open the one-line activation PR (`TCGCSV_PRICE_BASE_URL = https:/$()/catalog.scan-stash.com/market-prices/v2`), run the full `ios-release-gate.yml` test suite, archive, and distribute. Legacy `v1` paths remain published indefinitely for older installed app builds.
3. **DNS cutover:** After the v2 app is distributed, confirm current parity and strict rollback readiness `READY`, activate the production ruleset in [`Config/Cloudflare/catalog-cache-rules.json`](../../Config/Cloudflare/catalog-cache-rules.json), and move `catalog.scan-stash.com` DNS to Cloudflare R2. The owner closed the observation window on 2026-12-03.
4. **30-day rollback window:** Keep Firebase backups and continuous rollback readiness checks active for 30 days after cutover.
5. **Aborting activation:** If rollback readiness turns `NOT READY`, parity diverges, or cache/certificate checks fail before release submission, halt the one-line activation PR (production stays on v1). If an infrastructure incident occurs after DNS cutover, revert `catalog.scan-stash.com` DNS back to Firebase Hosting (which serves matching v2 + v1 prices and catalogs).
