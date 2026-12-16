# Adversarial Pre-Launch Readiness Review

- **Status:** Current adversarial pre-launch review — 2026-12-15
- **Base commit:** `66a342a2e3e0122357840b10c9aec8fa9e1f04e1` (`main`), plus uncommitted 22-file remediation diff in working tree
- **Prior audit reviewed:** [coverage-gap-review-2026-12-15.md](coverage-gap-review-2026-12-15.md)

> [!IMPORTANT]
> **Authority boundary:** This review is a read-only investigation of source code, build configurations, repository audit scripts, git diffs, and the prior test/coverage artifacts. No tracked source, tests, project files, or generated catalogs were modified, and no live pricing/catalog endpoints were called. This report makes no claim of physical-device, CloudKit, live-provider, archive, or release readiness.

---

## Executive Verdict: Not Ready for Public Release

**TradingCardScanner (ScanStash) is not ready for public App Store submission.**

While core local concurrency isolation (`CollectionWriteSerializer`), `PortfolioReplayEngine` event-walk design, CloudKit SwiftData schema compatibility, and the StoreKit 2 purchase flow show strong engineering discipline—and the uncommitted remediation diff cleanly resolves the defects surfaced in the earlier coverage audit—three release-gating realities block public launch today:

1. **Release configuration ships incomplete (Hard Blocker):** [`Config/PokemonCatalogProduction.xcconfig`](../../Config/PokemonCatalogProduction.xcconfig) (attached to the `Release` configuration in [`TradingCardScanner.xcodeproj/project.pbxproj`](../../TradingCardScanner.xcodeproj/project.pbxproj#L2223-L2225)) leaves `CARD_SCANNER_PRIVACY_URL`, `CARD_SCANNER_SUPPORT_URL`, `JUSTTCG_PROXY_BASE_URL`, `PRICING_APP_CHECK_APP_ID`, and `PRICING_APP_CHECK_API_KEY` empty. Every fresh `Release` install would ship with broken Legal/Support links (`"Privacy policy link is not available in this build."`) and without an operator-funded pricing proxy (`PricingProxy.isEnabled == false`), breaking graded pricing, sealed pricing, and JustTCG gap-filling unless end users provide their own JustTCG API key.
2. **Portfolio accounting identity breaks upon deleting re-keyed holdings (High / Critical Defect):** [`PortfolioReplaySnapshotBuilder.priceIdentityAliases(for:)`](../../TradingCardScanner/Services/PortfolioReplaySnapshot.swift#L415-L436) only constructs instrument-key aliases for *currently held* rows in `projection.positions`. Once a card, graded slab, or sealed item whose `priceStorageKey` evolved (for example, binding `justTCGVariantID` after acquisition, or resolving a catalog identity) is sold or deleted to zero copies, the historical alias vanishes. Subsequent replays leave acquisitions and price observations on disjoint instrument keys while recording disposal at the new key, producing a non-zero `unexplained` residual in [`PortfolioReplayState.apply(delta:position:instrument:)`](../../TradingCardScanner/Services/PortfolioReplay.swift#L798-L811), triggering [`PortfolioEngine.unattributedValueChangeDefect`](../../TradingCardScanner/Services/PortfolioEngine.swift#L870-L888), marking `summary.isAuthoritative = false`, halting new daily closes, and surfacing an unrepairable reconciliation warning.
3. **Uncommitted fixes and unexecuted Release/Hardware validation (Verification Gate):** The 22 modified files addressing the coverage-gap audit remain uncommitted, were verified on 604 targeted simulator tests rather than the full ~4,000-test suite, and have zero physical-device, App Attest, live `pricing-proxy/`, or StoreKit production validation.

---

## 1. Investigative Approach and Rationale

Rather than repeating the coverage-gap scan in [coverage-gap-review-2026-12-15.md](coverage-gap-review-2026-12-15.md), this review focused adversarially on **cross-subsystem invariants and realistic adverse lifecycles** in areas widely assumed to be mature:

- **Remediation audit:** Line-by-line diff review of all 13 modified production files in the working tree to check for incomplete fixes, lock-order regressions, or false confidence.
- **Portfolio accounting identity across lifecycle transitions:** Cross-boundary trace across [`CollectedCard`](../../TradingCardScanner/Models/CollectedCard.swift), [`InventoryLedger`](../../TradingCardScanner/Services/InventoryLedger.swift), [`PriceRecordKeySelection`](../../TradingCardScanner/Services/PriceStore.swift#L351-L395), [`PortfolioReplaySnapshotBuilder`](../../TradingCardScanner/Services/PortfolioReplaySnapshot.swift), [`PortfolioReplayEngine`](../../TradingCardScanner/Services/PortfolioReplay.swift), [`PortfolioEngine`](../../TradingCardScanner/Services/PortfolioEngine.swift), and [`PortfolioHistoryStore`](../../TradingCardScanner/Services/PortfolioHistoryEngine.swift#L256-L354)—specifically testing whether algebraic invariants hold after ownership deletion, key promotion, and cross-session transitions.
- **Collection mutators & CSV portability:** Inspection of [`CollectionStore.deleteAll`](../../TradingCardScanner/Services/CollectionStore.swift#L6299-L6374), commit/rollback semantics, and [`CollectionCSV`](../../TradingCardScanner/Services/CollectionCSV.swift) schema round-trips.
- **Monetization, pricing proxy, & Release build wiring:** Inspection of [`CollectorToolsStore`](../../TradingCardScanner/Services/CollectorToolsStore.swift), [`PricingProxy`](../../TradingCardScanner/Services/PriceVendorCredentials.swift#L156-L244), [`PricingAppCheck`](../../TradingCardScanner/Services/PricingAppCheck.swift), [`JustTCGTransport`](../../TradingCardScanner/Services/JustTCGTransport.swift), [`pricing-proxy/src/proxy.ts`](../../pricing-proxy/src/proxy.ts), [`TradingCardScanner-Release.entitlements`](../../TradingCardScanner/TradingCardScanner-Release.entitlements), and all production `.xcconfig` files under [`Config/`](../../Config/).
- **Storage bootstrap & CloudKit boundaries:** Inspection of [`CollectionStorageBootstrap`](../../TradingCardScanner/Services/CollectionStorageBootstrap.swift) and execution of [`scripts/audit_cloudkit_schema.sh`](../../scripts/audit_cloudkit_schema.sh) and [`scripts/audit_game_boundaries.sh`](../../scripts/audit_game_boundaries.sh).

---

## 2. Newly Identified Defects (Ranked by Severity & Customer Impact)

### Finding 1 (High / Critical): Deleting a Re-Keyed Position Breaks Portfolio Accounting Identity and Permanently Halts History Closes

- **Evidence classification:** Source-traced across production models, snapshot builder, and replay engine.
- **Severity:** High (Data trust / feature outage; does not corrupt `CollectedCard` quantities, but breaks Portfolio History trust and stalls daily close publication indefinitely).
- **Locations:**
  - [`TradingCardScanner/Services/PortfolioReplaySnapshot.swift`](../../TradingCardScanner/Services/PortfolioReplaySnapshot.swift#L282-L309) (`make`, L282, L292) and [`PortfolioReplaySnapshot.swift`](../../TradingCardScanner/Services/PortfolioReplaySnapshot.swift#L415-L436) (`priceIdentityAliases(for:)`)
  - [`TradingCardScanner/Services/PortfolioReplay.swift`](../../TradingCardScanner/Services/PortfolioReplay.swift#L610-L650) (`apply(_:to:into:pendingNewlyAddedQuantities:)`) and [`PortfolioReplay.swift`](../../TradingCardScanner/Services/PortfolioReplay.swift#L798-L819) (`PortfolioReplayState.apply(delta:position:instrument:)`)
  - [`TradingCardScanner/Models/CollectedCard.swift`](../../TradingCardScanner/Models/CollectedCard.swift#L534-L603) (`priceStorageID` and `legacyPriceKeys`)
  - [`TradingCardScanner/Services/PortfolioEngine.swift`](../../TradingCardScanner/Services/PortfolioEngine.swift#L648-L663) and [`PortfolioEngine.swift`](../../TradingCardScanner/Services/PortfolioEngine.swift#L870-L888) (`unattributedValueChangeDefect`)

#### Concrete Failure Scenario

1. A collector acquires or imports a graded slab (or sealed product) before a vendor market variant is bound (`justTCGVariantID == nil`).
   - `CollectedCard.priceStorageID` evaluates to `collectionKey` ([`CollectedCard.swift`](../../TradingCardScanner/Models/CollectedCard.swift#L538-L540)). Let its derived `priceKey` be `K1`.
   - `InventoryLedger.record` appends `InventoryEvent` #1 (`.acquire`, `deltaQuantity = +1`, `priceStorageKey = K1`).
2. Later, a lookup or refresh binds `justTCGVariantID` onto the `CollectedCard` and saves a `$150.00` `PriceRecord` and `PriceObservation` under `K2 = PriceRecord.key(..., printingID: "justtcg:v2:<variantID>", ...)`.
   - `PriceRecordKeySelection.priceStorageKey(for:)` now selects `K2` ([`PriceStore.swift`](../../TradingCardScanner/Services/PriceStore.swift#L387-L394)), while `K1` remains in `card.legacyPriceKeys` ([`CollectedCard.swift`](../../TradingCardScanner/Models/CollectedCard.swift#L594-L603)).
   - While the collector still holds the slab, `projection.positions` contains it, so `priceIdentityAliases(for: projection)` maps `K1 -> K2`. Replays rewrite Event #1 to `K2`, and portfolio accounting balances.
3. Weeks later, the collector sells or deletes that slab (`remove`).
   - `InventoryLedger.record` appends `InventoryEvent` #2 (`.dispose`, `deltaQuantity = -1`, `priceStorageKey = K2` via [`InventoryLedger.swift`](../../TradingCardScanner/Services/InventoryLedger.swift#L491)), and `CollectionStore` deletes the `CollectedCard` row.
4. On the immediate post-deletion replay and every subsequent launch:
   - The `CollectedCard` row is gone, so `projection.positions` no longer contains the slab and `priceIdentityAliases(for:)` emits **no alias** for `K1 -> K2`.
   - During chronological replay:
     - Event #1 (`+1` at `K1`) binds `position` to instrument `K1` (valued at `$0` or its stale pre-bind CSV price `P1`).
     - The `$150.00` `PriceObservation` lands on `K2`, where held quantity is `0`, contributing `$0` to `state.value` and retroactively changing prior historical closes as if the slab never gained/held `$150.00`.
     - Event #2 (`-1` at `K2`) records `accumulator.removed += $150` using `state.prices[K2]` ([`PortfolioReplay.swift`](../../TradingCardScanner/Services/PortfolioReplay.swift#L611-L624)).
     - Immediately afterward, `state.apply(delta: -1, position: position, instrument: K2)` removes `previousQuantity` (`1`) from `previousInstrument` (`K1`, priced at `P1`) and moves `0` copies to `K2` ([`PortfolioReplay.swift`](../../TradingCardScanner/Services/PortfolioReplay.swift#L798-L811)).
   - Algebraic change in `state.value` is `-P1`, whereas `accumulator` recorded `-$150.00`. The resulting residual is `attribution.unexplained = +($150.00 - P1)` (`+$150.00` when unpriced at `K1`).
   - `PortfolioEngine.unattributedValueChangeDefect` fires with `canRepairQuantity: false` ([`PortfolioEngine.swift`](../../TradingCardScanner/Services/PortfolioEngine.swift#L878-L887)), setting `summary.isAuthoritative = false`, halting future `PortfolioDailyClose` publication, and leaving a persistent `"Unexplained value change"` error that no user action can clear.

The same structural flaw affects any position whose `priceStorageKey` changed between acquisition and full disposal (including Pokémon CSV normalization from `csv:...` to `resolvedCatalogPriceKey` once the row is deleted, or treatment-qualified Magic cards disposed after re-keying).

#### Recommended Regression Tests

- Add an accounting unit test in `PortfolioReplayEngineTests` ([`TradingCardScannerTests/PortfolioReplayEngineTests.swift`](../../TradingCardScannerTests/PortfolioReplayEngineTests.swift)) verifying `attribution.unexplained == .zero` when `.acquire` uses `K1`, `PriceObservation` uses `K2`, and `.dispose` uses `K2` (showing whether `apply(_:)` itself or alias resolution owns the invariant).
- Add a store-backed end-to-end test in `PortfolioReconciliationTests` ([`TradingCardScannerTests/PortfolioReconciliationTests.swift`](../../TradingCardScannerTests/PortfolioReconciliationTests.swift#L1006)): acquire a graded card without `justTCGVariantID`, bind `justTCGVariantID` + save a `$150` `PriceRecord`/`PriceObservation` under `K2`, delete the `CollectedCard`, compute `PortfolioReplaySnapshotBuilder.compute`, and assert `defects` contains no `.unattributedValueChange` and `isAuthoritative == true`.

---

### Finding 2 (High — Release Blocker): Empty Release `.xcconfig` Values Disable Legal Links, Support Links, and Operator-Funded JustTCG Pricing Proxy

- **Evidence classification:** Confirmed in Release build configuration and source code.
- **Severity:** High / Release Blocker (App Store Review 5.1.1 / supportability + violation of the [pricing launch contract](../plans/release_followups.md#pricing-launch-first-work-order--2026-11-21)).
- **Locations:**
  - [`Config/PokemonCatalogProduction.xcconfig`](../../Config/PokemonCatalogProduction.xcconfig#L14-L23)
  - [`TradingCardScanner.xcodeproj/project.pbxproj`](../../TradingCardScanner.xcodeproj/project.pbxproj#L2223-L2225) (`Release` build configuration uses `PokemonCatalogProduction.xcconfig`)
  - [`TradingCardScanner/Info.plist`](../../TradingCardScanner/Info.plist#L23-L26) (`PrivacyPolicyURL`, `SupportURL`) and [`TradingCardScanner/Services/CardScannerExternalLinks.swift`](../../TradingCardScanner/Services/CardScannerExternalLinks.swift#L3-L29)
  - [`TradingCardScanner/Views/PrivacyAndSupportSettingsView.swift`](../../TradingCardScanner/Views/PrivacyAndSupportSettingsView.swift#L6-L22)
  - [`TradingCardScanner/Services/PriceVendorCredentials.swift`](../../TradingCardScanner/Services/PriceVendorCredentials.swift#L156-L244) (`PricingProxy`) and [`TradingCardScanner/Services/PricingAppCheck.swift`](../../TradingCardScanner/Services/PricingAppCheck.swift#L33-L65)

#### Concrete Failure Scenario

1. Archiving the `Release` configuration expands [`Config/PokemonCatalogProduction.xcconfig`](../../Config/PokemonCatalogProduction.xcconfig):
   - `JUSTTCG_PROXY_BASE_URL =` (empty)
   - `PRICING_APP_CHECK_APP_ID =` (empty)
   - `PRICING_APP_CHECK_API_KEY =` (empty)
   - `CARD_SCANNER_PRIVACY_URL =` (empty)
   - `CARD_SCANNER_SUPPORT_URL =` (empty)
2. In Settings → Privacy & Support, `CardScannerExternalLinks.privacyPolicy` and `CardScannerExternalLinks.support` both evaluate to `nil`, rendering `"Privacy policy link is not available in this build."` and `"Support link is not available in this build."` instead of clickable links.
3. On launch, `PricingProxy.configured` evaluates to `nil` (`PricingProxy.isEnabled == false`) and `PricingProxy.prepareAtLaunch()` is a no-op ([`PriceVendorCredentials.swift`](../../TradingCardScanner/Services/PriceVendorCredentials.swift#L235-L243)). Any `JustTCGTransport` call (`PriceFallbackQuoteResolver`, graded pricing, sealed pricing, price history charts) falls back to the developer customer-key path and fails with `TransportError.missingCredentials` ([`JustTCGTransport.swift`](../../TradingCardScanner/Services/JustTCGTransport.swift#L464-L468)).

#### Recommended Regression Check

- Extend [`scripts/tests/test_catalog_activation_config.py`](../../scripts/tests/test_catalog_activation_config.py) (or add an archive/release preflight check) to assert non-empty, structurally valid HTTPS `/privacy`, `/support`, and `/v1/justtcg` URLs plus `PRICING_APP_CHECK_APP_ID` / `PRICING_APP_CHECK_API_KEY` before App Store submission.

---

### Finding 3 (Medium): `CollectionCSV.exportFailedEntries` Drops `unverifiedReportJSON`

- **Evidence classification:** Confirmed by source inspection.
- **Severity:** Low–Medium (Data-fidelity gap during CSV import error recovery).
- **Locations:**
  - [`TradingCardScanner/Services/CollectionCSV.swift`](../../TradingCardScanner/Services/CollectionCSV.swift#L412-L465) (`export(_:)` vs `exportFailedEntries(_:)`)

#### Concrete Failure Scenario

While `CollectionCSV.export(_:)` conditionally appends `"unverified_report"` (`card.unverifiedReportJSON ?? ""`), `CollectionCSV.exportFailedEntries(_:)` outputs `exportHeaders + ["source_language", "source_identity_conflict"]` and omits `unverified_report` (`entry.unverifiedReportJSON` is not preserved in the retry export schema). Note: `CollectionCSV.export(_:)` documents at L412-413 that CSV import does not yet restore unverified reports and refuses such rows, so this primarily affects diagnostic fidelity and any future retry path if failed unverified rows are re-exported.

---

### Architectural Observation (Non-Blocking): Game Boundary Script Fails on Pre-Existing Service Exceptions

- **Evidence classification:** Experimentally reproduced locally via `bash scripts/audit_game_boundaries.sh` (exited `1`).
- **Locations:** [`TradingCardScanner/Services/CardCatalog.swift`](../../TradingCardScanner/Services/CardCatalog.swift#L150-L320), [`PriceQuoteService.swift`](../../TradingCardScanner/Services/PriceQuoteService.swift#L112-L122), [`CollectionCatalogNormalizer.swift`](../../TradingCardScanner/Services/CollectionCatalogNormalizer.swift#L688-L1375), [`CardScanner.swift`](../../TradingCardScanner/Services/CardScanner.swift#L4338), [`BrowseCatalog.swift`](../../TradingCardScanner/Services/BrowseCatalog.swift#L112-L4169).
- **Assessment:** Pre-existing game-specific branching in shared services rather than an end-user bug; track as post-launch architecture cleanup rather than a release blocker.

---

## 3. Evidence Classification Summary

| Item | Classification | Basis |
| --- | --- | --- |
| Empty Release URLs, proxy URL, & App Check keys | **Confirmed (Config & Source)** | Read [`Config/PokemonCatalogProduction.xcconfig`](../../Config/PokemonCatalogProduction.xcconfig), [`project.pbxproj`](../../TradingCardScanner.xcodeproj/project.pbxproj#L2223-L2250), [`CardScannerExternalLinks.swift`](../../TradingCardScanner/Services/CardScannerExternalLinks.swift), [`PricingProxy`](../../TradingCardScanner/Services/PriceVendorCredentials.swift#L156-L244) |
| `PortfolioReplay` accounting break on deleting re-keyed card | **Source-traced** | Algebraic trace of [`PortfolioReplay.swift`](../../TradingCardScanner/Services/PortfolioReplay.swift#L610-L819), [`PortfolioReplaySnapshot.swift`](../../TradingCardScanner/Services/PortfolioReplaySnapshot.swift#L282-L436), [`PortfolioEngine.swift`](../../TradingCardScanner/Services/PortfolioEngine.swift#L648-L888), and [`CollectedCard.swift`](../../TradingCardScanner/Models/CollectedCard.swift#L534-L603) |
| `exportFailedEntries` omits `unverified_report` | **Confirmed (Source)** | Read [`CollectionCSV.swift`](../../TradingCardScanner/Services/CollectionCSV.swift#L352-L465) |
| CloudKit schema audit passes | **Experimentally reproduced (script)** | `bash scripts/audit_cloudkit_schema.sh` exited `0` |
| Game boundary audit fails on pre-existing branches | **Experimentally reproduced (script)** | `bash scripts/audit_game_boundaries.sh` exited `1` |
| Prior 9 coverage-audit fixes + Browse pagination fix | **Source-verified + prior filtered simulator run** | Reviewed full working-tree `git diff`; prior user summary reported 604 targeted simulator tests passing after edits (full ~4,000 suite not yet re-run) |
| Physical App Attest, live `pricing-proxy/`, real device camera, StoreKit 2 production | **Unresolved runtime hypotheses** | Cannot be verified in simulator or from source |

---

## 4. Audit of Prior Coverage-Gap Remediation

All 10 findings from [coverage-gap-review-2026-12-15.md](coverage-gap-review-2026-12-15.md) plus the Browse pagination issue were audited against the uncommitted working-tree diff (`22` modified files):

| Prior Finding | Remediation Status | Verification Notes |
| --- | --- | --- |
| 1. Finish correction fails for One Piece, Lorcana, Yu-Gi-Oh! | **Addressed** | Verified diff in `CollectionStore.swift`, `CatalogCardDetailView.swift`, and `CollectionActivityLogView.swift`. |
| 2. `ContentView.runLaunchSequence()` registers retired session | **Addressed** | Verified generation/session gating in `ContentView.swift`. |
| 3. `PriceRefreshModelActor.runFallback` & `applyPendingRowPatches` lack fences | **Addressed** | [`PriceStore.save(shouldContinue:)`](../../TradingCardScanner/Services/PriceStore.swift#L1619-L1672) and [`applyPendingRowPatches`](../../TradingCardScanner/Services/PriceRefreshController.swift#L1233-L1294) now check `storageContinuation` and cancellation before saving. |
| 4. `PriceFallbackQuoteResolver` persists `ProductIdentity` without fence | **Addressed** | Added `shouldContinue: StorageGenerationContinuation` checks in [`PriceFallbackQuoteResolver.swift`](../../TradingCardScanner/Services/PriceFallbackQuoteResolver.swift#L112-L530) and passed `writerContinuation` from `ScannerViewModel.swift`. |
| 5. `CollectionActivityEditor.queueFallbackPrice` omits `collectionKey` | **Addressed** | Passes `result.collectionKey` into `storeCatalogPrice` ([`CollectionActivityLogView.swift`](../../TradingCardScanner/Views/CollectionActivityLogView.swift#L889-L948)). |
| 6. `CollectionActivityEditor.canCorrect` checks `fetchLimit = 1` | **Addressed** | Replaced with `hasEnoughCopies(for:in:)` using `CollectionStore.logicalQuantity` ([`CollectionActivityLogView.swift`](../../TradingCardScanner/Views/CollectionActivityLogView.swift#L752-L828)). |
| 7. `TradeDraft.alignQuotes(for:)` skips unpriced duplicates | **Addressed** | Inverted guard lets unpriced duplicates adopt valid evidence ([`TradeAnalyzer.swift`](../../TradingCardScanner/Views/TradeAnalyzer.swift#L229-L231)). |
| 8. `CatalogCardDetailView.queueFallbackPrice` `let _ = try?` on `PriceDisplay?` | **Closed (False Positive)** | Swift optional flattening means `try?` returns `nil` only when throwing, matching the intended non-throwing fallback guard. |
| 9. `BackgroundPriceRefresh.handle` races `activeRun` | **Addressed** | [`BackgroundPriceRefresh.swift`](../../TradingCardScanner/Services/BackgroundPriceRefresh.swift#L260-L476) now tracks `[UUID: Task<Bool, Never>]` synchronously on `@MainActor`, binds `BGTaskScheduler` registration to `.main`, and checks `!Task.isCancelled`. |
| 10. `ScanReviewSheet` swallows Undo failure & races correction | **Addressed** | Added `isUndoing`, `undoFailed` alert, `.interactiveDismissDisabled(isUndoing)`, and mutual exclusion with `isUpdatingCorrection` ([`ScanReviewSheet.swift`](../../TradingCardScanner/Views/ScanReviewSheet.swift#L22-L265)). |
| Browse pagination | **Addressed** | Diff in `BrowseView.swift` and `BrowseFeatureTests.swift`; full ~4,000-test simulator rerun still pending. |

---

## 5. Significant Risks Investigated But Not Substantiated

The following high-risk hypotheses were traced and **rejected** on the current codebase:

- **Consistent intentional disablement of iCloud sync in v1.0 (not a split-brain defect):** Initially flagged as a potential launch-state mismatch, inspection shows [`Release`](../../TradingCardScanner.xcodeproj/project.pbxproj#L2230) explicitly compiles with `NO_CLOUDKIT`, [`TradingCardScanner-Release.entitlements`](../../TradingCardScanner/TradingCardScanner-Release.entitlements) declares only `com.apple.developer.devicecheck.appattest-environment`, [`CollectionStorageBootstrapDependencies.production()`](../../TradingCardScanner/Services/CollectionStorageBootstrap.swift#L340) defaults to `UnprovenCloudRestorationReadinessSource`, and [`PrivacyAndSupportSettingsView`](../../TradingCardScanner/Views/PrivacyAndSupportSettingsView.swift#L25) explicitly informs the user: *"ScanStash 1.0 stores your collection on this device. iCloud sync is not available in this release."* Ensure App Store marketing copy matches this 1.0 boundary.
- **Pricing proxy leaking upstream `_metadata` quota into per-install `JustTCGRequestLedger`:** `JustTCGTransport` decodes `_metadata` to sync daily request counts ([`JustTCGTransport.swift`](../../TradingCardScanner/Services/JustTCGTransport.swift#L443-L446)), which would exhaust per-install budgets under a shared operator key if forwarded. Verified that [`pricing-proxy/src/proxy.ts`](../../pricing-proxy/src/proxy.ts#L76-L82) explicitly strips `_metadata` from upstream responses before caching/returning them.
- **`CollectionStore.deleteAll` leaving behind duplicate CloudKit-merged `CollectedCard` rows:** Verified that `deleteAll` calls `self.card(forAnyKey:resolveLegacyIdentity:false)` ([`CollectionStore.swift`](../../TradingCardScanner/Services/CollectionStore.swift#L6324-L6331)), which merges/eliminates duplicate physical rows before deleting, and performs the operation inside `CollectionWriteSerializer`.
- **Same-day reversal-of-reversal ledger collapsing via normal UI Undo (`reverseLineage`):** `PortfolioReplay.swift` collapses same-day reversals (`reversesEventID`), which could hide intra-day swings if chained; checked all callers of `CollectionStore.reverseLineage` and confirmed `remove(activityID:)` does not invoke `reverseLineage` through normal UI deletion.
- **StoreKit 2 re-granting revoked Collector Tools entitlements or shipping `LOCAL_COLLECTOR_TOOLS` in Release:** Verified `LOCAL_COLLECTOR_TOOLS` is absent from `Release` build settings in `project.pbxproj`, and [`CollectorToolsStore.handle(_:)`](../../TradingCardScanner/Services/CollectorToolsStore.swift#L126-L136) re-queries `StoreKit.Transaction.currentEntitlements` (`eligible(transaction)` requires `revocationDate == nil`) before calling `finish()`.
- **Immediate dismissal cancelling fallback pricing inside `CollectionActivityEditor`:** Verified [`CollectionActivityEditor`](../../TradingCardScanner/Views/CollectionActivityLogView.swift#L625-L950) does not cancel `fallbackQuoteTask` in `onDisappear`, allowing in-flight fallback pricing to complete against `shouldContinue`.
- **CloudKit SwiftData model compatibility regressions:** `bash scripts/audit_cloudkit_schema.sh` passed across `CollectedCard`, `PriceRecord`, `ProductIdentity`, `CollectionActivity`, and `InventoryEvent`.

---

## 6. Material Uncertainties & Highest-Value Next Investigation

1. **Physical-device validation (highest runtime uncertainty):** Camera/Vision scanning latency and thermal throttling, real `DCAppAttestService` hardware attestation in `PricingAppCheck`, `BGTaskScheduler` background price refresh execution, and `StoreKitCollectorToolsClient` live Sandbox/Production purchases (especially given the skipped entitlement-dependent StoreKit test in the simulator) have zero hardware evidence.
2. **Deployed `pricing-proxy/` integration & `429`/App Check recovery:** End-to-end verification of `PricingProxy` + Firestore rate-limiting + Firebase App Check against the live proxy URL once `JUSTTCG_PROXY_BASE_URL`, `PRICING_APP_CHECK_APP_ID`, and `PRICING_APP_CHECK_API_KEY` are populated in [`Config/PokemonCatalogProduction.xcconfig`](../../Config/PokemonCatalogProduction.xcconfig).
3. **Full ~4,000-test suite verification after committing remediation:** Run the full `TradingCardScannerTests` suite on `DebugRemoteLocal` plus a `Release` archive check once the uncommitted fixes and Finding 1 remediation are in place.
4. **Portfolio Replay behavior across historical `PortfolioClose` revisions on live multi-month collections:** Confirm how existing user collections behave if a re-keyed item was deleted before Finding 1 is fixed (whether a migration or historical key-alias index on `InventoryEvent`/`PriceRecord` is required so already-published closes do not break after upgrading).
5. **Non-engineering owner gates in [`docs/plans/release_followups.md`](../plans/release_followups.md):** Legal/licensing closures (`L3`, `L5`), TCGplayer Impact affiliate approval prior to tracked links, and the pre-February 2027 `pokemontcg.io` sunset migration remain owner-tracked release dependencies.

---

## 7. Release-Readiness Summary

Do **not** submit to the App Store until:

1. **Release `.xcconfig` populated & validated:** `CARD_SCANNER_PRIVACY_URL`, `CARD_SCANNER_SUPPORT_URL`, `JUSTTCG_PROXY_BASE_URL`, `PRICING_APP_CHECK_APP_ID`, and `PRICING_APP_CHECK_API_KEY` are configured in [`Config/PokemonCatalogProduction.xcconfig`](../../Config/PokemonCatalogProduction.xcconfig) and verified end-to-end against live endpoints on a physical device.
2. **Finding 1 fixed & regression-tested:** Preserve pre-promotion `priceStorageKey` aliases (or teach `PortfolioReplay` / `PortfolioReplaySnapshotBuilder` to resolve historical `InventoryEvent` instrument transitions across deleted rows) so deleting any re-keyed item never leaves an unattributable `unexplained` residual.
3. **Uncommitted fixes landed & full verification completed:** Commit the audited remediation changes, re-run the full simulator test suite and `scripts/tests/test_catalog_activation_config.py`, and complete physical-device archive/QA testing (StoreKit 2 purchase/restore, App Attest, live scanning, and background refresh).
