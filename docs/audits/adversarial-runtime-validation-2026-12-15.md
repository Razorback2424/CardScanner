# Adversarial Runtime Validation Report — ScanStash

- **Date:** 2026-12-15
- **Target commit:** `9958fc55a76a4fb714205f3944536b7c2ae2692c` (`main`, clean tracked working tree; follows remediation commits `150c5a88` and `9958fc55`)
- **Prior audits reviewed:** [coverage-gap-review-2026-12-15.md](coverage-gap-review-2026-12-15.md), [adversarial-launch-readiness-review-2026-12-15.md](adversarial-launch-readiness-review-2026-12-15.md)
- **Baseline referenced:** 3,990 simulator tests, 0 failures, 83 documented skips (not re-run per validation scope)

> [!IMPORTANT]
> **Authority boundary:** All runtime evidence below was produced in an isolated disposable iOS 27.0 simulator (`iPhone 17 Pro`) using an external XCTest harness compiled against the app's `DebugRemoteLocal` debug dylib, real on-disk two-store SQLite containers, live app launches, local `URLProtocol` HTTP stubs, `sqlite3` database inspection, `Release` build-setting resolution, Python config tests, and the local `pricing-proxy` Node test suite. No tracked application source, test, project, or catalog files were modified; no live pricing/catalog/CloudKit/StoreKit endpoints were called; and no physical iOS device was tested.

---

## 1. Executive Verdict & Confidence Assessment

**Does the 3,990-test passing suite justify confidence in ScanStash's actual runtime reliability?**

**Partially — for core local storage serialization, CSV persistence, cross-surface valuation parity, and the recent `150c5a88` session-fence fixes, yes. For public App Store launch readiness and multi-lifecycle edge resilience, no.**

Specifically, runtime experimentation established three important realities that a passing unit-test count alone obscures:

1. **The automated suite disables a production safety invariant during every XCTest run.** [`TradingCardScannerApp.init()`](../../TradingCardScanner/App/TradingCardScannerApp.swift#L18-L19) sets `CollectionWriteSerializer.enforcesOwnershipRule` to `false` whenever `XCTestConfigurationFilePath` is present, and most unit tests run on single in-memory `ModelConfiguration` stores rather than the two-file SQLite partition (`default.store` + `PortfolioLocal.store`). Explicitly turning `enforcesOwnershipRule = true` on real two-store SQLite containers was necessary to prove that production exclusivity gates actually hold at runtime (Experiment 1).
2. **Core local persistence, concurrency isolation, CSV recovery, and the tested `150c5a88` paths held up within the scope exercised.** Across 400+ lines of hostile CSV fuzzing, interrupted/resumed batch imports, multi-actor read/write torture with `SQLITE_ENABLE_THREAD_ASSERTIONS=1` and `libMainThreadChecker.dylib`, narrower mid-request cancellation checks, 1,500-card × 180-day (46,250-observation) scale replays, and live app launch/kill recovery, zero crashes and zero thread assertions occurred (see Experiment 5 scope limits below).
3. **Two real runtime reliability defects and one confirmed release blocker remain:**
   - **Confirmed Release Blocker (Config / Runtime UI):** `Release` still ships with empty `CARD_SCANNER_PRIVACY_URL`, `CARD_SCANNER_SUPPORT_URL`, `JUSTTCG_PROXY_BASE_URL`, `PRICING_APP_CHECK_APP_ID`, and `PRICING_APP_CHECK_API_KEY` ([Config/PokemonCatalogProduction.xcconfig](../../Config/PokemonCatalogProduction.xcconfig#L14-L23)), visually confirmed in the rendered Settings views (`"Privacy policy link is not available in this build."`, `"Support link is not available in this build."`).
   - **Newly Discovered Defect (High — Availability):** Corrupting *only* `PortfolioLocal.store` (the local-only store holding `ReferenceQuote`, `PriceObservation`, `PriceCheckDay`, `PortfolioDailyClose`, and `LocalArtworkOverride`) while leaving `default.store` 100% intact (`PRAGMA integrity_check == "ok"`) locks the user out of their entire collection in `CollectionStorageBootstrap` (`recoveryRequired` with `SwiftDataError error 1` / `NSSQLiteErrorDomain = 26`).
   - **Newly Discovered Defect (Medium — Historical Data Integrity):** While commit `9958fc55` fixes single-lifecycle disposal of a re-keyed holding, re-acquiring and later re-promoting and disposing the same `collectionKey` (e.g., same slab cert number) causes `PortfolioReplaySnapshotBuilder.priceIdentityAliases` to collapse *all* historical `priceStorageKey`s across lifecycles onto the latest key. This **retroactively mutated an already-published `PortfolioDailyClose`** in our experiment from `$60.00` (Revision 1) to `$160.00` (Revision 2) while reporting `isAuthoritative == true` and `unexplained == 0`.

**Readiness summary:**
- **External TestFlight:** **Conditionally ready** *only after* populating non-empty Privacy/Support URLs and (if testing proxy pricing) `JUSTTCG_PROXY_BASE_URL` + App Check settings in `Config/PokemonCatalogProduction.xcconfig`, plus adding a safe recovery path for `PortfolioLocal.store` corruption that positively isolates the damaged store, preserves recovery copies, protects local artwork files from orphan cleanup, and accounts for unrecoverable historical evidence.
- **Public App Store Release:** **Not ready** until the Release `.xcconfig` blocker, the `PortfolioLocal.store` startup lockout defect, the multi-lifecycle `priceIdentityAliases` close-mutation defect, and the unresolved physical-device/live-provider gates (Section 5) are resolved.

---

## 2. Investigative Methodology & Rationale

Rather than repeating static source inspection or re-running the 3,990-test suite, this validation targeted the **structural gaps between XCTest unit coverage and real customer execution**:

| Conventional XCTest Gap | Adversarial Validation Method Chosen |
| --- | --- |
| `CollectionWriteSerializer.enforcesOwnershipRule` is `false` under `XCTestConfigurationFilePath` | Forced `CollectionWriteSerializer.enforcesOwnershipRule = true` in every harness test (`setUp`/`tearDown`) to surface any missing `CollectionExclusiveWrites` / `PriceIdentityRewritePermit` boundary. |
| Single in-memory SwiftData stores hide two-store SQLite split-brain & WAL issues | Used `CollectionStorageBootstrapDependencies.makeContainer(paths:mode:.onDevice)` creating real on-disk `default.store` + `PortfolioLocal.store` SQLite WAL databases; inspected raw tables with `sqlite3`; injected file deletion and byte corruption. |
| Self-referential assertions (`reconcile` checking its own numbers) hide semantic drift | Built an independent Swift reference accounting oracle (`OraclePortfolioLedger`) and independent CSV/valuation tallies, comparing published closes, live valuation, Browse `OwnedCatalogPrice`, Collection `PriceSnapshotStore`, and `TradeDraft` against objective math. |
| Small 1–5 card fixtures hide latency, memory footprint, and lock stalls | Seeded 1,500 cards across all 5 games × 180 days (46,250 `PriceObservation` rows), loaded all 5 real bundled catalogs, executed `CardCenteringAnalyzer` on real HEIC fixtures, and measured wall-clock ms and `task_vm_info` `phys_footprint` MB. |
| Deterministic happy-path stubs miss network faults & session races | Used local `URLProtocol` fault injection (HTTP 429, 500, truncated JSON, negative/zero/`null` prices), suspended tasks during `CollectionStorageGeneration` flips, and concurrent multi-actor stress under `SQLITE_ENABLE_THREAD_ASSERTIONS=1` + `libMainThreadChecker.dylib`. |

**Harness architecture (zero tracked changes):**
- Incremental `xcodebuild build-for-testing` against existing DerivedData confirmed exact `HEAD` `9958fc55` build parity (`TEST BUILD SUCCEEDED`, 45 s).
- Copied `TradingCardScanner.app` to an isolated SSD directory and compiled an external `AdversarialRuntimeTests.xctest` bundle linked directly against `TradingCardScanner.debug.dylib`, executed via `xcodebuild test-without-building` on a freshly created disposable simulator (`ScanStash-Adversarial-Tmp-20261215`, deleted upon completion).

---

## 3. Experiments Performed

### Summary Matrix

| Exp | Focus | Independent Expected Outcome | Measured Outcome | Verdict |
| --- | --- | --- | --- | --- |
| **1** | Production `enforcesOwnershipRule = true` & `150c5a88` finish-correction path | Zero `priceIdentityExclusivityRequired` errors across all mutation paths; all 5 games resolve finishes in `CollectionActivityEditor` | All 6 lifecycle paths (`addGradedSelection` promotion, `CollectionDetailWriter.correctFinish`, `CollectionCSV.applyIsolated`, `CollectionCatalogNormalizer` sealed promotion, all 5 bundled catalog games in `CollectionActivityEditor`, `deleteAll`) succeeded with 0 exclusivity errors | **PASS** (Positive) |
| **2** | 90-day independent Portfolio Accounting Oracle & `9958fc55` multi-lifecycle stress | Single-lifecycle disposal balances (`unexplained = 0`); re-acquiring same `collectionKey` must not alter prior published closes | Single lifecycle & DST passed (`unexplained = 0`, `day3=60, day15=160, day20=10`). **Multi-lifecycle re-acquisition + promotion retroactively mutated Day 26 close from `$60` (Rev 1) to `$160` (Rev 2) while reporting `isAuthoritative = true`** | **DEFECT FOUND** |
| **3** | Two-store SQLite durability, wiped `PortfolioLocal.store`, & corrupt `PortfolioLocal.store` | Intact `default.store` ownership survives wiped or corrupt local store without total app lockout | Wiped `PortfolioLocal.store` recomputed current valuation (`$250`, `isAuthoritative = true`) from surviving `PriceRecord`s, while historical observations/coverage/closes and `LocalArtworkOverride` mappings were lost. **Corrupt `PortfolioLocal.store` trapped `CollectionStorageBootstrap` in `recoveryRequired` despite healthy `default.store`** | **DEFECT FOUND** (Mixed) |
| **4** | Hostile CSV round-trip, mid-import interruption/resume, & fuzz corpus | Exact 5-game/slab/sealed fidelity; interrupted import resumes without double-count; hostile inputs fail cleanly without crash | Round-trip 12/12 qty preserved (`notes/setName` newlines/quotes intact); 117/350 interrupt resumed to exact 350, `"Import all again"` to 700; invalid UTF-8, BOM/CRLF, formulas, `-5`/`0`/`Int.max` handled cleanly | **PASS** (Positive) |
| **5** | Multi-actor concurrency torture, `.mainThread` lock stall, & cancellation-fence checks | Final qty == operation tally == ledger sum under thread assertions; `.mainThread` times out cleanly; 0 leaked rows under early `shouldContinue = false` cancellation | 110 == 110 == 110 with 0 thread/main-thread violations; `.mainThread` waited 1,508 ms and threw `collectionBusy` cleanly; 0 leaked rows in Container A under early `shouldContinue = false` cancellation (narrower than a full storage switch with staged writes and active background preemption) | **PASS** (Scoped) |
| **6** | Hostile local HTTP responses & cross-surface valuation oracle (`$255.00`) | Malformed/429/500/expired/EUR/review-required inputs never overwrite eligible prices or crash; Browse == Collection == Portfolio == `$255.00` | HTTP 500 -> `badResponse(500)`; truncated JSON -> `DecodingError`; `429` enforced `rateLimited`; `$25.00` preserved & physical-review blocked; Browse (`$12.50`), Collection (`$255`), Portfolio (`$255`), Trade (`$20` @ 80% / `$12.50`, 0 missing) all matched | **PASS** (Positive) |
| **7** | 1,500-card × 180-day (46k obs) scale, memory, 5 bundled catalogs, & retained fixtures | Sub-second projection, bounded replay, non-crashing memory, and deterministic HEIC/OCR outputs | Projection: `415.4 ms`; 180d/46k-obs replay: `2,428.6 ms` (`unexplained = 0`); 1k CSV import: `3,387.0 ms`; Yu-Gi-Oh! cold sets: `1,504 ms`; Magic search: `1,130 ms`; footprint `40.5 -> 690.8 MB`; 3 HEIC centerings `372–498 ms`; PSA 10 parsed & ambiguous rejected | **PASS** (Watch Latency/RAM) |
| **8** | Live app launch, SQLite inspection, UI routes, Release config, & `pricing-proxy` | Clean WAL SQLite stores, valid Release URLs/proxy config, `test_catalog_activation_config` & `pricing-proxy` pass | Live `default.store` & `PortfolioLocal.store` WAL + `integrity_check = ok`; `test_catalog_activation_config.py` `4/4` passed; `pricing-proxy` `35/35` passed; **Release `.xcconfig` & UI routes confirmed empty Privacy/Support URLs and disabled proxy** | **BLOCKER CONFIRMED** |

### Detailed Experimental Observations

- **Experiment 1 (Ownership Rule & Bundled Finish Resolution):** Under `CollectionWriteSerializer.enforcesOwnershipRule = true`, `addGradedSelection` (unbound → JustTCG `v2` promotion), `CollectionDetailWriter.correctFinish`, `CollectionCSV.applyIsolated` (2 imported, 0 failed), `CollectionCatalogNormalizer.normalizeImportedCards` (stubbed sealed match promoting unbound sealed product: `finished(matched: 1, unmatched: 0)`), and `CollectionDeletionModelActor.deleteAll` all completed without `CollectionStoreError.priceIdentityExclusivityRequired`. Running `CollectionActivityEditor.correctionDetails` across real bundled catalogs succeeded for all 5 games (`lorcana`: 2 options, `magic`: 3 options, `one-piece`: 2 options, `pokemon`: 2 options, `yu-gi-oh`: 2 options), experimentally confirming the `150c5a88` fix.
- **Experiment 2 (90-Day Oracle & DST):** Beyond the retroactive-close defect detailed in Section 4, single-lifecycle disposal of a promoted slab (`Day 2` `$50` -> `Day 15` `$150` -> `Day 20` removed) balanced at `unexplained = 0`, `isAuthoritative = true`, with `day3Close = 60`, `day14Close = 60`, `day15Close = 160`, `day20Close = 10` (all matching the independent oracle). EUR non-USD card (`€99`) was excluded from USD totals (`rawHeld = $10`). `America/Denver` spring-forward (`2026-03-07` -> `2026-03-09`) produced exact `86400s` and `82800s` day boundary offsets with `dstAuthoritative = true`.
- **Experiment 3 (Two-Store SQLite Partition & Fault Injection):** External `sqlite3` checks confirmed strict partition separation (`default.store`: `ZCOLLECTEDCARD = 1, ZPRICEOBSERVATION = 0`; `PortfolioLocal.store`: `ZCOLLECTEDCARD = 0, ZPRICEOBSERVATION = 1`). When `PortfolioLocal.store*` was deleted (`0` observations remaining), raw `PortfolioReplaySnapshotBuilder.compute` returned `valuationValue = 1725` vs `replayLiveCurrentValue = 0`, whereas running `PortfolioEngine.recompute` recomputed current valuation (`$250`) from surviving `PriceRecord`s. However, deleting `PortfolioLocal.store` does **not** reconstruct prior historical `PriceObservation`s, `PriceCheckDay` coverage, previously published `PortfolioDailyClose`s, or `LocalArtworkOverride` mappings (and exposes unmapped artwork files on disk to `LocalArtworkOverrideMaintenance` orphan cleanup). Injecting a torn `$200` orphan `PriceObservation` into `PortfolioLocal.store` left `valuationValue = 100` unaffected.
- **Experiment 4 (CSV Oracle & Fuzzing):** Round-trip export/parse/import across all 5 real catalog games + PSA 10 slab + sealed box preserved 7 rows / 12 copies (`failedCount = 0`) including Unicode, quotes, and embedded newlines. Interrupting a 350-row import at 117 rows threw `importInterrupted(completedEntries: 117, totalEntries: 350)` with 117 rows durable; resuming skipped all 117 (`alreadyImportedEntries = 117`) and committed the remaining 233 (`qtyAfterResume = 350`); `"Import all again"` added 350 additional copies (`qtyAfterImportAgain = 700`).
- **Experiment 5 (Concurrency & Scoped Cancellation Fences):** With `SQLITE_ENABLE_THREAD_ASSERTIONS=1` and `libMainThreadChecker.dylib` active, 4 concurrent writer tasks + 4 concurrent projection/replay reader tasks completed with exact parity (`110 == 110 == 110`). During a 500-row `CollectionCSV.applyIsolated` holding the exclusive lock, a `.mainThread` `CollectionWriteSerializer.perform` blocked for `1,508 ms` and threw `collectionBusy` without corrupting the 500-row import. Flipping `shouldContinue` to `false` mid-request yielded `0` leaked `ProductIdentity`, `PriceRecord`, and `PriceObservation` rows in Container A, **but** with important harness limitations: Container B was never installed as the active session, the Pokémon fetch override disabled the free-market resolver, the first response fixture had a Swift raw-string interpolation error, and `BackgroundPriceRefresh.preemptActiveRunForForeground` was invoked with no registered runs. Those zero-row assertions therefore establish a narrower cancellation result rather than proving staged-write rejection during an actual storage switch or overlapping background preemption (see follow-up deterministic XCTest coverage added in `PriceRefreshLifecycleTests` and `CollectionActivityHistoryTests`).
- **Experiment 6 (Hostile Pricing & Cross-Surface Parity):**
  - Hostile matrix (fresh ledger state before 429): HTTP 500 -> `badResponse(status: 500)`; truncated JSON -> `DecodingError.dataCorrupted`; negative/zero/null variant prices decoded as `[-5.0, 0.0, nil]` without crashing; HTTP 429 `Retry-After: 60` triggered `rateLimited(retryAt: ...)` and persisted backoff across subsequent calls on the shared transport ledger.
  - Note: `PortfolioPriceEligibility.eligibleUnitPrice(amount: 0.0, currencyCode: "USD")` returned `0.0` (while `EUR`, `-1.0`, and `Double.nan` returned `nil`), though `NormalizedPrice.isUsableUSD` prevents non-positive quotes from entering via standard price stores.
  - `fillMissingMarketPrice` preserved an existing `$25.00` quote (`fillExistingPreservedAmount = 25`) and rejected a `PokemonReviewedPhysicalObjects.requiresReview` card (`sv03.5-004`).
  - Independent `$255.00` oracle matched Browse (`$12.50` for Card A), Collection (`$255.00`, duplicate row B qty `2`), Portfolio (`$255.00`), and `TradeDraft` (`80%` vendor rate + `150c5a88` `alignQuotes`: `missing = 0`, `give cards = $20.00`, `receive cards = $12.50`).
- **Experiment 7 (Scale, Catalogs, & Fixtures):**
  - 1,500 cards / 46,250 observations (`40.47 MB -> 481.24 MB`): `coldOpenMs = 5.36 ms`, `projection1500RowsMs = 415.4 ms`, `replay180Days46kObsMs = 2,428.6 ms` (`180` days, `isAuthoritative = true`, `unexplained = 0`), `csvExport1500Ms = 195.1 ms`, `csvParse1500Ms = 440.2 ms`, `csvImport1000IsolatedMs = 3,387.0 ms` (`1,000` imported, `0` failed).
  - Bundled catalog cold latencies: `lorcana` (33 sets: `0.42 ms`, search `"Dragon"`: `10.9 ms`), `one-piece` (185 sets: `2.76 ms`, search: `24.6 ms`), `pokemon` (218 sets: `75.9 ms`, search: `955.3 ms`), `magic` (673 sets: `356.8 ms`, search: `1,130.2 ms`), `yu-gi-oh` (642 sets: `1,504.0 ms`, search: `3.95 ms`). Process `phys_footprint` reached `690.78 MB` after loading all 5 catalogs and running 3 HEIC centerings.
  - Retained fixtures: `CardCenteringAnalyzer` completed `IMG_0347.HEIC` (`498.4 ms`), `IMG_0348.HEIC` (`371.8 ms`), `IMG_0349.HEIC` (`407.9 ms`); `GradedLabelParser.parse` extracted PSA 10 cert `98765432` and returned `nil` when `"BGS"` was added (`ambiguousRejected = true`).
- **Experiment 8 (Live App, Config, & Proxy Suite):**
  - Installed `TradingCardScanner.app` launched cleanly on disposable simulator, creating WAL-mode `default.store` and `PortfolioLocal.store` (16 tables each, `PRAGMA integrity_check == "ok"`), `manifest.json`, and `store-file.identity`; survived abrupt `simctl terminate` and `-debug_fail_first_collection_container_creation` relaunch without crash or log errors.
  - `scripts/ui_build_and_shoot.sh` settled (`{"settingsReviewReady":true}`) on `PricingSettingsReview` and `StorageSettingsReview`.
  - `xcodebuild ... -configuration Release -showBuildSettings` confirmed `NO_CLOUDKIT`, `TradingCardScanner-Release.entitlements`, `POKEMON_CATALOG_ROLLOUT_MODE = remote-authority`, and empty Privacy/Support/Proxy/App Check keys.
  - `python3 -m unittest discover -s scripts/tests -p test_catalog_activation_config.py`: **4/4 passed** (`0.002s`). `pricing-proxy` `npm test`: **35/35 passed** (`238.2 ms`).

---

## 4. Newly Discovered Defects & Confirmed Release Blockers

### Finding 1 (High — Release Blocker, Experimentally Confirmed): Empty Release `.xcconfig` Values Break Legal/Support Links & Disable Operator Pricing Proxy

- **Status:** Experimentally confirmed via `Release` build settings and rendered `PricingSettingsReview` / `StorageSettingsReview` UI routes. (Previously identified in [adversarial-launch-readiness-review-2026-12-15.md](adversarial-launch-readiness-review-2026-12-15.md#finding-2-high--release-blocker-empty-release-xcconfig-values-disable-legal-links-support-links-and-operator-funded-justtcg-pricing-proxy).)
- **Location:** [Config/PokemonCatalogProduction.xcconfig](../../Config/PokemonCatalogProduction.xcconfig#L14-L23)
- **Customer & App Review Consequence:** Fresh `Release` installs render `"Privacy policy link is not available in this build."` and `"Support link is not available in this build."` in Privacy & Support settings, and ship without the operator-funded pricing proxy (`PricingProxy.isEnabled == false`), requiring every user to supply a personal JustTCG API key for graded/sealed/history lookups.

### Finding 2 (High — Newly Discovered Runtime Defect): Corruption of `PortfolioLocal.store` Alone Locks Users Out of an Intact Collection

- **Evidence classification:** **Experimentally demonstrated** in `Exp3TwoStoreDurabilityTests.testExp3_CorruptPortfolioLocalAfterValidBootstrapAndRowPartition`.
- **Severity:** High (Collection availability / single-point failure on non-authoritative local cache).
- **Location:** [TradingCardScanner/Services/CollectionStorageBootstrap.swift](../../TradingCardScanner/Services/CollectionStorageBootstrap.swift#L478-L529) (`makeContainer(paths:mode:)`) and [CollectionStorageBootstrap.swift](../../TradingCardScanner/Services/CollectionStorageBootstrap.swift#L1432-L1475) (`openLocal`).
- **Reproducible Failure Scenario:**
  1. Run `CollectionStorageBootstrap.start()` cleanly so `manifest.json`, `default.store`, and `PortfolioLocal.store` exist (`ready(mode=onDevice)`), and persist ownership + price records (`default.store` has `ZCOLLECTEDCARD = 1`, `PortfolioLocal.store` has `ZPRICEOBSERVATION = 1`).
  2. Corrupt bytes in `PortfolioLocal.store` (simulating truncated write / I/O corruption on the local cache store) while leaving `default.store` untouched (`PRAGMA integrity_check == "ok"`).
  3. Re-run `CollectionStorageBootstrap.start()`.
  4. **Actual outcome:** `ModelContainer(for:configurations:[collectionConfiguration, portfolioConfiguration])` fails with `NSSQLiteErrorDomain = 26` / `SwiftData.SwiftDataError error 1` for the entire container, putting `CollectionStorageBootstrap.state` into `recoveryRequired(...)`.
- **Customer Consequence:** Because `PortfolioLocal.store` holds non-synced local state (`ReferenceQuote`, `PriceObservation`, `PriceCheckDay`, `PortfolioDailyClose`, and `LocalArtworkOverride` per [CollectionStorageBootstrap.swift:279–285](../../TradingCardScanner/Services/CollectionStorageBootstrap.swift#L279-L285)), a local SQLite fault in that secondary store completely blocks access to the user's primary `CollectedCard` collection in `default.store`. Simply deleting and recreating `PortfolioLocal.store` is **not** lossless: recomputing current portfolio value from `PriceRecord`s cannot reconstruct historical observations, check-day coverage, previously published closes, or `LocalArtworkOverride` mappings, and leaves user photographs vulnerable to permanent deletion by the [artwork orphan sweep](../../TradingCardScanner/Services/CollectionStore.swift#L494). Recovery must positively isolate damage to `PortfolioLocal.store`, preserve recovery copies, protect artwork files from cleanup, and explicitly account for unrecoverable historical evidence.

### Finding 3 (Medium — Newly Discovered Runtime Defect): Re-Acquiring & Re-Promoting a Disposed `collectionKey` Retroactively Mutates Published Daily Closes

- **Evidence classification:** **Experimentally demonstrated** in `Exp2PortfolioOracleTests.testExp2_PublishedDailyCloseRetroactiveMutationCheck`.
- **Severity:** Medium (Historical portfolio accuracy & user trust; `isAuthoritative` remains `true` with `unexplained == 0`, silently masking the drift).
- **Location:** [TradingCardScanner/Services/PortfolioReplaySnapshot.swift](../../TradingCardScanner/Services/PortfolioReplaySnapshot.swift#L444-L467) (`priceIdentityAliases(for:events:collectionKeyAliases:)`).
- **Reproducible Failure Scenario:**
  1. Day 1–3: Hold raw card (`$10`) + unbound scanned PSA 10 slab (`collectionKey = K_pos`, `priceStorageKey = K1`, `$50`). Total = `$60`.
  2. Day 15: Bind slab to JustTCG variant `v1` (`K2`, `$150`). Day 20: Dispose slab (`-1` at `K2`).
  3. Day 25: Re-acquire the same slab certification number unbound (`K1`, worth `$50`). Total on Day 26 = `$60`.
  4. Day 27: Publish daily closes (`PortfolioPersistenceActor.publish`). **Day 26 is persisted as Revision 1 = `$60.00`.**
  5. Day 35: Promote the re-acquired slab to a new variant `v2-new` (`K3`, `$175`). Day 40: Dispose (`-1` at `K3`).
  6. Day 42: Recompute and publish daily closes.
  7. **Actual outcome:** Because `priceIdentityAliases` groups *all* events on the now-disposed `K_pos` and maps *every* historical key (`K1`, `K2`, `K3`) to `K3`, Cycle 1's `$150` observation at `K2` leaks onto Cycle 2's unbound `K1` holding window (`Day 25–34`). `PortfolioPersistenceActor.publish` writes **Day 26 Revision 2 = `$160.00`** (`+$100` phantom value) while `PortfolioReplaySnapshotBuilder.compute` reports `isAuthoritative = true` and `unexplained = 0`.
- **Customer Consequence:** A collector who buys, sells, and later re-buys or restores a graded slab with the same cert number sees previously published daily closing values silently shift in history without any warning or integrity defect.

### Notable Non-Defect Runtime Observations (Performance & Edge Behavior)

- **Main-thread write timeout under bulk CSV import (`1,508 ms`):** Verified by Experiment 5; `CollectionWriteSerializer.perform(timeout: .mainThread)` blocks for ~1.5 s and throws `collectionBusy` if an interactive write occurs during an active bulk CSV import. Data stays consistent, though UI callers must handle `collectionBusy` gracefully.
- **Yu-Gi-Oh! cold set load (`1,504 ms`), Magic/Pokémon search (`1,130 ms` / `955 ms`), and catalog+image memory (`690.78 MB`):** Observed in Experiment 7 when loading all 5 bundled catalogs in one process; low-RAM physical devices (e.g., 4 GB iPhones) should be profiled under Instruments (`ReleaseLocal` build) to confirm zero Jetsam kills during heavy Browse + Camera + Centering sessions.

---

## 5. Meaningful Positive Evidence of Reliability

1. **Production ownership & exclusivity invariants hold (`enforcesOwnershipRule = true`):** All 6 mutation lifecycles in Experiment 1 — including `addGradedSelection`, `CollectionDetailWriter.correctFinish`, `CollectionCSV.applyIsolated`, `CollectionCatalogNormalizer` sealed promotion, `CollectionActivityEditor.correctionDetails` across all 5 bundled catalogs (`150c5a88` fix), and `deleteAll` — executed without a single exclusivity violation.
2. **Two-store SQLite partitioning & wipe limitations:** Experiment 3 proved strict physical separation between `default.store` and `PortfolioLocal.store` in WAL mode, and showed that `PortfolioEngine.recompute` can recompute current portfolio valuation (`$250`) from surviving `PriceRecord`s after `PortfolioLocal.store` is deleted — without reconstructing historical observations, coverage, published closes, or `LocalArtworkOverride` mappings.
3. **CSV portability & crash-safe resume:** Experiment 4 proved 100% quantity and special-character (`Unicode`, quotes, newlines) parity across all 5 games + graded + sealed, deterministic mid-import interruption recovery (`117 -> 350 -> 700`), and resilient rejection/isolation of hostile inputs.
4. **Thread safety & scoped cancellation checks:** Experiment 5 demonstrated zero SQLite thread assertions, zero `MainThreadChecker` warnings, exact `110 == 110 == 110` ledger parity under sustained multi-actor contention, and zero leaked rows on early `shouldContinue = false` cancellation (with full staged-write rejection, cross-session publication isolation, and overlapping run-ID preemption covered separately in deterministic XCTest regressions).
5. **Cross-surface financial consistency & hostile pricing guards:** Experiment 6 proved `$255.00 == $255.00` parity across Browse (`OwnedCatalogPrice`), Collection (`PriceSnapshotStore`), Portfolio (`PortfolioReplaySnapshotBuilder`), and `TradeDraft` (including `80%` vendor scaling and `150c5a88` `alignQuotes`), plus strict enforcement of existing-price preservation, `PokemonReviewedPhysicalObjects.requiresReview`, expired-quote rejection, and HTTP 429/500/malformed-JSON resilience.
6. **1,500-card × 180-day scale replay & proxy logic:** Experiment 7 confirmed 180-day replay over 46,250 observations completes in `2.43 s` with `unexplained = 0`; `pricing-proxy` passed `35/35` local contract tests and `test_catalog_activation_config.py` passed `4/4`.

---

## 6. Limitations & Remaining Material Uncertainties

| Area | Experimental Status | Remaining Uncertainty |
| --- | --- | --- |
| **Physical iPhone hardware & camera/Vision** | **Unresolved hypothesis** (simulator only; AVFoundation camera capture mocked/unavailable in simulator) | Real-device `AVCaptureSession` throughput, autofocus latency, thermal throttling, `CardCenteringAnalyzer` latency on full 12MP/48MP photos, and Jetsam memory ceiling on 4–6 GB devices. |
| **Live `pricing-proxy/` + Firebase App Check (`DCAppAttestService`)** | **Unresolved runtime hypothesis** (proxy unit tests `35/35` passed locally; client used `URLProtocol` stubs) | End-to-end attestation token issuance, Firestore quota/circuit-breaker latency, and live JustTCG/TCGCSV/Scryfall responses in `Release` configuration. |
| **StoreKit 2 Production / Sandbox purchases & restores** | **Unresolved runtime hypothesis** (prior coverage audit noted 3 StoreKit simulator failures & 1 skip; not re-run live) | Real Sandbox/App Store purchase, interruption, family sharing, and revocation handling on device. |
| **iCloud / CloudKit multi-device sync** | **Out of v1.0 scope** (`Release` compiles with `NO_CLOUDKIT` and UI explicitly states on-device only) | Must not be enabled without physical multi-device CloudKit conflict & `PortfolioEpoch` deferral validation. |
| **Background `BGTaskScheduler` execution** | **Unresolved on device** (`BGTaskScheduler` returns unavailable in simulator logs) | Real iOS overnight `.processing` / `.appRefresh` expiration and foreground preemption handoff. |

---

## 7. Minimum Required Remediation & Validation Before Launch

### Before External TestFlight
1. **Populate Release `.xcconfig` URLs & Proxy/App Check keys** in [Config/PokemonCatalogProduction.xcconfig](../../Config/PokemonCatalogProduction.xcconfig) (`CARD_SCANNER_PRIVACY_URL`, `CARD_SCANNER_SUPPORT_URL`, and — for proxy TestFlight validation — `JUSTTCG_PROXY_BASE_URL`, `PRICING_APP_CHECK_APP_ID`, `PRICING_APP_CHECK_API_KEY`), and verify `Privacy & Support` renders active links.
2. **Safe isolated recovery for corrupt `PortfolioLocal.store` in `CollectionStorageBootstrap`:** Only after positively confirming that `default.store` opens cleanly and passes isolation/integrity checks while `PortfolioLocal.store` alone is damaged, preserve recovery copies of the damaged `PortfolioLocal.store*` files (never silently delete them), protect on-disk user artwork files from `LocalArtworkOverrideMaintenance` orphan cleanup, recreate `PortfolioLocal.store`, and explicitly mark/account for unrecoverable historical observations, coverage, and published closes rather than treating the store as silently rebuildable.
3. **Commit any pending remediation, archive a real `Release` build, and execute a physical-device smoke pass** covering live camera scanning, centering on full-res captures, StoreKit Sandbox purchase/restore, and live `pricing-proxy` + App Attest calls.

### Before Public App Store Submission (in addition to TestFlight items)
4. **Fix multi-lifecycle key-aliasing in `PortfolioReplaySnapshotBuilder.priceIdentityAliases`:** Scope alias resolution to contiguous ownership lifecycles (segmented when running held quantity returns to `0`) rather than merging all historical keys of a disposed `collectionKey` into one bucket, and add a regression test asserting Day 26's published close remains `$60.00` after a second acquire/promote/dispose cycle.
5. **Run a full ~4,000-test simulator pass (`DebugRemoteLocal`) after all pre-launch fixes land**, plus Instruments memory/time profiling on a physical iPhone during 5-catalog Browse + 1,500-card Portfolio + Camera scanning.
