# Offline catalog delivery · Stage 4 implementation plan (Magic)

**Status · December 6, 2026.** Yu-Gi-Oh! v2 revision 1 is live on R2.
The iPhone acknowledged revision 1 and the collection reopened offline.
The owner skipped further manual device checks for the current stage and
directed Magic implementation to continue. The existing workflow and
signed genesis were ported to the local `codex/magic-v2-publication`
worktree based on `main`. Swift signature verification and the R2 plan
reproduced the original revision 1 metadata byte for byte. Twelve focused
Python suites and 21 MagicCatalogCore tests passed in that checkout.
[PR #125](https://github.com/Razorback2424/CardScanner/pull/125) passed all
nine CI jobs that ran and merged into `main` at `a388f478`. Both R2
hostnames returned 404 for the Magic v2 pointer before dispatch.
`MAGIC_V2_PUBLISHING` is enabled and
[genesis run 47711221273](https://github.com/Razorback2424/CardScanner/actions/runs/47711221273)
passed the protected `magic-catalog-production` approval, published the
exact signed revision 1 and verified all 981 R2 objects. Canonical cache
verification passed on the production host. Independent canonical and
cache-bypassed pointer readback, plus manifest and shard readback, matched
the signed artifacts on both R2 hostnames. The production app stays on
`legacy-live`. [Stage 3 evidence](yugioh-v2-first-publication.md).

## Cutover reconciliation against `main`, 2026-12-06

Checked against `main` at `27d3b53e` (after [PR #126](https://github.com/Razorback2424/CardScanner/pull/126)) and the live hostname. PRs #122, #124, #125 and #126 landed the price switch, both publication workflows and the Magic v2 reader, but four pieces of the reviewed integration branch did not reach `main`. Branch `codex/stage-cutover-readiness` ports them and prepares activation without turning anything on.

| Requirement | State on `main` | This branch |
| --- | --- | --- |
| Stage 2: production prices on v2, `catalog.scan-stash.com` on R2 | Done. #122 set v2. On 2026-12-06 the hostname answered through Cloudflare for `market-prices/v2`, `magic/v2/current.json` and `yugioh/v2/current.json`, which exist only on R2. Firebase stays the 30-day rollback host in strict quota mode. | Docs updated. |
| Stage 3: Yu-Gi-Oh! v2 revision 1 published and verified | Done (#124, revision 1 live on both R2 hostnames). | — |
| Stage 3.7: collection carried through authority cutover and offline relaunch | Missing. | Ported the drill, the approved-release v1 anchor option in `yugioh_catalog_v2.py`, and staging origin for local-signing builds only. |
| Stage 3: production builds can turn the v2 channel on | Not possible. `YuGiOhCatalogV2Bootstrap` reads `YUGIOH_CATALOG_*` from `Info.plist`, which had none of those keys. | `Info.plist` exposes the four keys. Production sets `YUGIOH_CATALOG_V2_ENABLED = NO` and `YUGIOH_CATALOG_V2_ROLLOUT_MODE = disabled`. v1 hosted delivery keys off a separate setting and stays off. |
| Stage 4 PR 4.2 ledger and D9 vendor skip list | Missing (no ledger, `reconcile_magic_catalog.py`, `write_magic_vendor_holds.py` or `MagicVendorHolds`). | Ported, with gzip ledger reading in `catalog_exceptions.py`. The checked-in table matches the newest ledger (`write_magic_vendor_holds.py --check`). |
| Stage 4 PR 4.6: daily Magic automatic refresh, batch outage reporting | Missing (Magic refreshed every 8 h; one failed 75-card batch was not reported as an outage). | Ported, with the Scryfall outage drill. |
| Stage 4: Magic v2 revision 1 published and verified | Done (genesis run 47711221273). | — |
| Production activation guard | Release gate checked Magic's mode only. | `MAGIC_CATALOG_V2_ENABLED = NO` is explicit. The Release gate and `scripts/tests/test_catalog_activation_config.py` check every activation setting, so a change needs the reviewed commit below. |

### Activation change (owner approval required)

One commit per game. Each changes two lines in its xcconfig and the matching expectations in `.github/workflows/ios-release-gate.yml` and `scripts/tests/test_catalog_activation_config.py`.

| Game | `Config/…Production.xcconfig` |
| --- | --- |
| Yu-Gi-Oh! | `YUGIOH_CATALOG_V2_ENABLED = YES`, `YUGIOH_CATALOG_V2_ROLLOUT_MODE = remoteAuthority` |
| Magic | `MAGIC_CATALOG_V2_ENABLED = YES`, `MAGIC_CATALOG_ROLLOUT_MODE = remote-authority` |

**Rollback.** Revert the commit and reinstall. Yu-Gi-Oh! returns to its bundled catalog and Magic to `legacy-live`. Neither switch rewrites a collection row, and prices stay with the existing providers: Scryfall for Magic, the v2 mirror for Yu-Gi-Oh!. Magic loses nothing on rollback, because `legacy-live` resolves any Scryfall ID live. For Yu-Gi-Oh!, rollback is clean only while the active hosted revision matches the bundled seed, as revision 1 does. Once a hosted revision adds printings the bundle lacks, fix forward with a new revision instead of reverting.

### P5 · Scryfall data rules assessment (owner, 2026-12-06)

The owner judged the Stage 4 use consistent with the approach the app already follows for Scryfall data:

- **Free access.** Magic catalog data and Scryfall prices stay free to every user. No Browse, scan, price or Magic catalog code checks the Collector Tools entitlement; it gates features the app develops itself.
- **Sources disclosed.** Each quote names Scryfall as its source (`PriceRecord`). Images still load from Scryfall unchanged, with no cropping or watermarks.
- **Value added.** Monetization covers the app's own features: scanning, collection management, and Collector Tools. The catalog adds offline delivery, collection-safe identities, printing families and routing on top of Scryfall's fields.
- **Agent string.** Requests now identify as `ScanStash/<version> (build <n>; iOS; +https://scan-stash.com)`, built from the installed app's version (`ScanStashUserAgent`). This replaces the static `TradingCardScanner/0.1 (iOS)`.

**Remaining ambiguity: public redistribution of processed catalog files.** The signed Magic manifest and shards on R2 are public. Anyone with the URL can download them without the app. They are a transformed subset in the app's delivery format, not a copy of Scryfall's bulk file. But Scryfall's rules bar data being "simply" repackaged or republished, and do not say where an app's own offline delivery format stands. This is not resolved by engineering. Until Scryfall confirms it or the owner decides otherwise:

- the files are not described, linked or offered anywhere as a dataset;
- they carry no data beyond what the app reads;
- each app version identifies itself in the agent string.

Asking Scryfall directly is the way to close this; that is an owner action. Not verified here: whether the app shows a general "card data from Scryfall" credit outside price sources. Add one to the data-sources disclosure if it does not.

### Owner items before activation

1. **Activation approval**, per game, for the change above.
2. **Device checks**, waived for the current stage on December 6: the next due phone-to-R2 price refresh (Stage 2), and one offline launch after installing each activated build.
3. **Optional:** confirm the redistribution question with Scryfall (P5 above).
4. **Ledger rows that disagree with reviewed proofs (not blocking).** Ten printings in the reviewed `magic-direct-product-proof.json` fixture carry `marketplaceProductDisagrees` rows in the 2026-12-03 ledger: CST Skull Catapult 336 and Deadly Insect 86a, FNM River Boa 1, JGP Stroke of Genius 2, PGRU Plains 1 and Swamp 3, PSUS Thran Quarry 1 and Slith Firewalker 10, and PUMA Emrakul U1 and Karn Liberated U2. D9 skips their exact vendor lookup. The identity-validated search and Scryfall prices are unaffected. The contract test now pins the exact-product path apart from the table, and `testMagicVendorHoldsSkipTheLedgerFlaggedReviewedProofs` pins the hold. A later ledger pass decides each row; if a proof is right, the row is dispositioned and the hold lifts.

### Stage 5 entry

Stage 5 removes a legacy path only after its replacement is active in production. For Yu-Gi-Oh!, it also waits for the gaps listed under [rollback beyond revision 1](yugioh-v2-first-publication.md#rollback-beyond-revision-1). Shared infrastructure that Pokémon, One Piece or Lorcana still use stays, including `SignedCatalogReleaseStore`, the v1 envelope types, the price mirror and the hosting workflows. Their migrations under Stage 3.8 and 3.9 remain planned work. Nothing qualifies until the activation commits ship. Then, in order: the Yu-Gi-Oh! v1 hosted-delivery code that never shipped; Magic `legacy-live`, the v1 set-descriptor release path, the live Browse page cache and `ResolvedMagicCardCache`. Retiring Firebase Hosting is not game-specific: it is the rollback host for every game, so it is a separate owner decision after its 30-day window. The single-user app has no older installed builds to wait for beyond the owner's phone. Game-specific cleanup does not wait for those migrations.

## Implementation evidence before cutover work

- **Signed genesis handoff, 2026-12-06, working tree base `1bcfe714`.** Reconstructed the site from the bundled signed seed and original pointer. Swift signature and ancestry verification, packed-seed verification, the Magic content validator, and the local R2 plan passed for 980 immutable objects and one pointer. The package is on the external SSD under `YuGiOh-v2-20261206.t0CvOW/magic-stage4-genesis`. Both R2 hostnames returned 404 for the Magic v2 pointer at this checkpoint.

- **Stage 4 remaining engineering items (PR 4.5, 4.7, 4.10), 2026-12-05, uncommitted (on `504f7047`, dirty).** Simulator and offline evidence only; no device or R2 run.
  - PR 4.5 cleanup: `MagicCatalogV2Coordinator` removes any superseded `local-shadow/` store best-effort when loading in `.localAuthority`, protecting the `< 300 MB` replaceable-storage budget after the shadow period.
  - PR 4.7 / D6 search: `MagicLocalBrowse.search` now supports fast offline collector-number lookup (`<set> <number>`, `<set>/<number>`, `<set> #<number>`, and bare `<number>` when set filters are active) without scanning all set shards on bare numeric queries.
  - PR 4.10 automated shadow parity & diagnostics export: added `scripts/verify_magic_shadow_parity.py` (wired into `.github/workflows/magic-catalog.yml` for daily `prepare-v2` source-to-tree verification; tautological `--seed` self-check removed), added `Stage4MagicDeliveryDrillTests.testAutomatedShadowParityComparesLocalReaderAgainstLegacyLiveRules` (runs the Swift local reader `MagicCatalogV2`/`MagicLocalBrowse`/`MagicCatalogRegistry` against `legacy-live` Swift rules `MagicCatalogPolicy`/`ScryfallService.childSet`/`ScryfallService.validate`/`BrowseCatalog.magicSummary` across all 1,008 sets and 108,460 printings in `TradingCardScanner/MagicCatalogV2Seed`), and added redacted per-surface `magicShadowParity` counts (`MagicCatalogShadowDiagnostics`) to `CloudSyncDiagnosticsSnapshot` in Scanner Settings diagnostics export.
  - Seed size clarification & `ReleaseLocal` simulator measurement: `TradingCardScanner/MagicCatalogV2Seed` is 9,060,392 logical bytes across 981 files inside a `ReleaseLocal` simulator build of `504f7047` (dirty): 283,548,617 logical bytes with the signed seed vs. 274,488,225 without (+9,060,392 bytes = 3.30%, inside the 5% budget; the 11.5 MB figure noted in rehearsal is APFS 4 KB block allocation).
  - Verification: 83 Magic Python tests (`test_*magic*.py`) passed; focused `TradingCardScanner-ProfileLocal` simulator run (`iPhone 17`, iOS 27.0, `/tmp/TradingCardScannerDerivedData/confirmed-miss-and-parity-v2.xcresult`) passed 96 executed, 0 failures, 2 skipped (`QuoteCacheTests` 48, `BrowseFeatureTests` confirmed-miss cases 2, `BrowseLoadingRefinementTests` 23/1 skipped, `Stage4MagicDeliveryDrillTests` 23/1 skipped including full-seed Swift parity). Earlier run `/tmp/TradingCardScannerDerivedData/stage4-remaining.xcresult` also passed `MagicCatalogActivationTests` (9) and `MagicContentKindTests` (33).
- **Stage 4 coordinator & lifecycle review fixes, 2026-12-05, uncommitted (on `504f7047`, dirty).** Simulator evidence only; no device or R2 run.
  - `MagicCatalogCoordinator` in local authority now loads the active v2 catalog's registry and revision in `performInitialLoad()`, observes `MagicCatalogV2Coordinator.activations()`, updates `activeRegistry`/`activeRevision`, emits `ActivationEvent`s on `activationEvents()` (including persisted restores after `bind`), and returns `.activated(event)` from `refresh()`. `ScannerViewModel` now receives the v2 seed's set directory at startup and updated `scannerDefinitions` when hosted v2 revisions activate, and `BrowseCatalog` clears `localMagicSetGeneration` on invalidation and registry updates.
  - `bindCollection(isCurrent:)` no longer spawns competing unstructured `Task`s; `MagicCatalogV2Coordinator` is bound once to a dynamic callback reading the coordinator's latest `collectionAcceptance`, eliminating storage-switch ordering races while keeping launch binding lazy.
  - `CardGameRuntimeContainer.refreshCatalogsAtLaunch()` and `refreshCatalogsOnForeground()` now invoke `MagicCatalogCoordinator.refreshAtLaunch()` / `refreshOnForeground()` (no-op in `legacy-live`), wiring deferred launch refresh on early calls and offline pending-activation reconciliation on foreground.
  - Focused `TradingCardScanner-ProfileLocal` simulator run (`iPhone 17`, iOS 27.0, result bundle `/tmp/TradingCardScannerDerivedData/stage4-review-fixes.xcresult`): 86 executed, 0 failures, 2 skipped (`BrowseLoadingRefinementTests` 22/1 skipped, `MagicCatalogActivationTests` 9, `MagicContentKindTests` 33, `ScannerViewModelTests/testCatalogObserversReleaseReplacedModels` 1, `Stage4MagicDeliveryDrillTests` 21/1 skipped including 4 new regression tests).
- **PR 4.9 workflow, 2026-12-05, committed in `fe6f1457`.** The macOS jobs on `main` require `MAGIC_V2_PUBLISHING=enabled`. They authenticate only the live R2 revision against the seed's manifest digest, carry its ancestry into the next revision, and validate source parity and budgets before classifying. An unchanged day stops before signing. A scheduled auto change signs in `magic-catalog-production-auto`. A review change needs a manual `publish_v2` dispatch and approval in `magic-catalog-production`. The workflow retains the checksummed candidate, the exact predecessor pointer and the reports. Explicit removals need a reason in the [removal approvals file](../../magic-publisher/v2-approved-removals.json). The separate protected genesis job reconstructs the original site from the [signed pointer](../../magic-publisher/v2-genesis-pointer.json) and the bundled seed, then verifies it with the production public pin. Magic v2 publishes to R2 and verifies the app's production hostname.
  - The genesis reconstruction is byte-identical to the SSD copy and passed the Swift verifier. The retained 2026-12-05 capture replayed offline through revisions 1–3 with a temporary key. An unchanged day classified as `none`, an image-only day as `auto`, and an approved removal as `review` after the build refused the unapproved removal. The revision 2 R2 publication plan validated locally, and revision 3 verified against the revision 1 anchor with both ancestors recorded. Six Python suites passed 91 tests, and MagicCatalogCore passed 21 tests. The rehearsal log is on the external SSD under `magic-pr49/rehearsal/results.md`. No R2 publish performed.
- Capture, full-tree parity, Swift set descriptors, the lazy Swift reader, and the raw-DEFLATE seed tools are implemented. The fresh Scryfall bulk capture at `2026-12-03T22:06:58.044Z` matched 108,459 English paper printings and 1,008 set descriptors. Of those sets, 975 have in-scope printings. The decoded shards total 44,860,625 bytes, including a 4,798,056-byte Oracle index.
- The packed unsigned test seed verified at 8,989,806 bytes. Compared with a 272,975,855-byte ReleaseLocal simulator app, the projected increment is 3.29%. Paired packaged builds measured on 2026-12-05 (simulator only, below) put the actual increment at 3.42% and found no cold-launch regression. The staging and shipping seed flow requires an authentic published Magic envelope.
- The focused ProfileLocal suite passed 95 simulator tests, including Swift/Python fixture parity, card treatment and purchase-link parity, a synthetic legacy-mode store reopening (`CollectionPrintingBaselineTests.testMagicCandidatePreservesExistingStoreRowsIncludingAbsentProviderID`), and signed-seed lazy readback. Owner clarified 2026-12-05 that there is no public App Store release (single-user app), so no separate App Store binary store is required; active Magic v2 runtime continuity is covered by `Stage4MagicDeliveryDrillTests.testPortfolioCarriesAcrossAnAcceptedRevisionWithNoPriceChange` plus the owner's on-device install upgrade during device acceptance.
- A first public TCGCSV reconciliation captured 459 groups and 121,651 products. The [exception ledger](../research/magic-catalog/exceptions-2026-12-03.json.gz) records 5,476 printings without a marketplace ID, 604 sets needing a marketplace-group match, and 2,476 printings needing product evidence review. Out-of-scope counts are tracked separately. The first pass recorded zero confirmed vendor holds; the PR 4.2 dispositions (below) later held 910 printings and accepted 1,566. The first draft flagged 16,683 printings for review; 14,207 of those differed from the vendor only by a `★`/`†`/letter suffix, a The List `SET-` prefix, a printed set size or zero padding, with matching name and group. `numbers_compatible` now accepts those, and the rows were re-derived from the recorded evidence because the source captures are no longer on the SSD. The remaining number-only rows (867) are real numbering differences such as art variants, Unknown Event cards and spreadsheet-mangled vendor numbers. Source captures are on the external SSD.
- **Second implementation pass, 2026-12-03 (subsequently committed on the integration branch).** Simulator and offline evidence only; nothing was uploaded or signed with a production key.
  - PR 4.1: a published printing that disappears without a Scryfall migration fails the build unless `--approved-removals` gives it a reason. An approved removal stays in `unresolvedPublishedIDs`, so it needs approval once.
  - PR 4.3: number lookup tries the provider form first, then the OCR-corrected reading. Name search uses a lazily built title index.
  - PR 4.5, partial: `MagicCatalogV2Coordinator` runs the shared channel with the bundled envelope as anchor. Local shadow activates hosted revisions without collection approval. Local authority waits for an acceptance callback before acknowledging. A transition must raise the revision and keep migration history. `Stage4MagicDeliveryDrillTests` (6 tests) covers fresh-install ancestry, parent-only rejection, deferred acceptance, offline relaunch with rollback refusal, a corrupt hosted shard, and migration history. Not yet done: runtime and `Info.plist` wiring, mismatch counts, interrupted-activation and low-disk drills.
  - PR 4.6, partial: a `/cards/collection` response containing an unrequested card accepts no card from that batch. Automatic refresh waits 24 hours for priced Magic rows through `GamePriceAdapter.automaticRefreshInterval`; manual refresh and other games keep 8 hours. Not yet done: `not_found` decoding with migration follow-through, price-store reads for local cards, Browse sort batching, the ledger skip list.
  - PR 4.9, partial: `classify_magic_catalog_change.py` reports `none`, `auto` or `review` per D5. `catalog_release_preflight.py --game magic-v2 --tree` checks manifest, largest shard and total against limits pinned to the Swift switch. `r2_catalog_publish.py` and `cloudflare_cache.py` accept `magic/v2`, guard the single-pointer conditional write, and anchor Magic through `--sharded-genesis` or `--sharded-bundled-anchor` (the Swift `verify-v2 --genesis` accepts only a parentless Magic revision 1). `Config/Cloudflare/catalog-cache-rules.json` now covers `yugioh/v2` and `magic/v2`; the live staging rules must be re-applied by the owner before either namespace is published. Not yet done: the `magic-catalog.yml` workflow, and checking R2's response to conditional writes against staging.
- **Review fixes, 2026-12-04 (subsequently committed on the integration branch).** Simulator and offline evidence only.
  - PR 4.1: a Scryfall ID that was migrated in an earlier revision and returns as a printing stops the build. The build report moved to a required `--report` path outside the tree.
  - PR 4.5: shadow and authority keep separate channel state (`local-shadow/`, `local-authority/`), so a revision shadow acknowledged never restores as the authority catalog. Before `bind`, local authority's `refresh` and `reconcilePendingActivation` return `.disabled` and download nothing. Two drills were added.
  - PR 4.6: a batch response with an unrequested card counts as an unreachable provider, so no card in it is stamped as failed. As with an outage, the batch still goes to the paid fallback when that is on. The 24-hour automatic cadence now also covers unpriced rows, rows that need artwork, imported metadata, the foreground stale check and the pending-fallback count.
  - PR 4.9: the classifier reports mixed days under separate change names (`oracleAddedNeedsReview`, `oracleSetCodesNeedsReview`) instead of raising. v2 manifests and shards get `public,max-age=31536000,immutable`, the header the live verifier expects, and `verify_hosting_cache.py --static` now checks the v2 paths. `r2_catalog_publish.py` also validates Magic shard contents after the Swift verifier, which checks Magic signatures and digests only.
  - Shard lifetime (from the review), decided 2026-12-04 with no code change: the shard store keeps the current and previous releases pinned, and no consumer keeps a `MagicCatalogV2` across activations. Browse builds `MagicLocalBrowse` per call, the price adapter and scanner fetch the coordinator's catalog per call, and Browse cursors are refused once the revision moves. A lazy set read whose shard was collected throws from every lookup (`contents(for:)` never swallows), so a stale reference fails loudly and the next call gets the new catalog. Revisit only if PR 4.8 scan keeps a catalog between scans.
  - Name search opening every set that holds the title, closed 2026-12-04: Browse search pages through sets and opens only those it shows (PR 4.7), and `cards(named:)` now serves only historical scans, which skip sets released on or after the pre-modern cutoff (PR 4.8). Its worst case, a basic land, measured 0.6–1.2 s on the simulator. Open from the review: tile artwork order and the vendor number rule's prefix handling were left as they are.
  - Follow-ups for PR 4.7 and 4.8: the historical scan path now skips sets released on or after the pre-modern cutoff before it opens shards (PR 4.8, below). At authority cutover, delete `local-shadow/`. Refresh only through the coordinator: its transition check uses the catalog the collection accepted, not the channel's pending release.

## Goal

Magic becomes a local, signed catalog of English paper printings that Browse and scan read without a network connection. Scryfall remains the price provider and the image host. The `legacy-live` path stays available until the local catalog's coverage is equal or better and the gates below pass.

**Done means:**
- A fresh install with no network can browse every Browse-eligible Magic set and open every cataloged printing. Modern footers resolve to an exact printing or an explicit choice when ambiguous. Pre-modern titles offer a printing choice. Artwork appears when cached or when Scryfall is reachable.
- An existing install upgrades without losing, re-identifying or orphaning any Magic collection row.
- Prices come from Scryfall through the shared price store and freshness model, checked against the requested Scryfall ID. Prices shown offline carry their age and are never presented as current.
- Catalog updates arrive through the shared v2 channel (signed pointer, signed manifest, content-addressed per-set shards) with a dedicated Magic signing key.
- Production configuration uses the local catalog as authority. Deleting `legacy-live` code is Stage 5 work.

## Where Magic is today

| Area | Current behavior | Source |
| --- | --- | --- |
| Set directory | `legacy-live`: live Scryfall `/sets`, filtered by `MagicCatalogPolicy`. A signed v1 set-descriptor release (`MagicCatalogRelease`, schema 1) and a bundled set seed exist, but no Magic release has ever been hosted (pointer 404 on 2026-10-25; absent from the 2026-11-26 origin inventory). | [`BrowseCatalog.magicSets`](../../TradingCardScanner/Services/BrowseCatalog.swift), [`MagicCatalogCoordinator`](../../TradingCardScanner/Services/MagicCatalogCoordinator.swift), [`MagicCatalogCore`](../../MagicCatalogCore/Sources/MagicCatalogCore/CatalogContract.swift) |
| Browse pages and search | Live `/cards/search` with `unique=prints`, `include_variations=true`, `order=released`, `dir=desc`, through `ScryfallRequestPacer`. Each loaded page is cached by set and cursor. Page prices come from the search response. | [`BrowseRequestBuilder.scryfallSearchURL`, `loadMagicPage`, `magicCards`](../../TradingCardScanner/Services/BrowseCatalog.swift) |
| Set artwork | Each Browse set tile without artwork hints runs one live `/cards/search` for its set (`loadMagicSetArtwork`), preferring `art_crop` images, and caches the result. | [`BrowseCatalog.artwork(for:)`](../../TradingCardScanner/Services/BrowseCatalog.swift) |
| Scan resolution | Modern footers: live lookup by set, collector number and language. Ambiguous footers use bundled printing families (`MagicCatalogSeed/printing-families.json`), then fetch each family member live. A resolved footer is kept in `ResolvedMagicCardCache`: at most 512 entries in purgeable `Caches/`, keyed by request URL, fresh for 24 h and reused when stale only during an outage. **Pre-modern frames** use `historical-live`: OCR reads the title, then an exact-name Scryfall search (`lang:en game:paper date<2014-07-18`) lists the printings, and the chosen one is fetched again by ID. The bundled `MagicHistoricalIndex` path is a pilot that is off in production (`historicalEnabled = false`). | [`MagicCatalogAdapter`](../../TradingCardScanner/Games/Magic/MagicCatalogAdapter.swift), [`MagicPrintingFamily`](../../TradingCardScanner/Services/MagicCatalogRegistry.swift), [`ScryfallService.historicalPrintings`](../../TradingCardScanner/Services/TCGdexService.swift), [`CardScanner`](../../TradingCardScanner/Services/CardScanner.swift) |
| Prices | Collection refresh already batches up to 75 Magic printings per `/cards/collection` request and matches results by ID (`catalogRequestBatches`, `fetchBatch`). It does not decode `not_found` and silently ignores returned IDs it did not ask for. A single price check (`MagicPriceAdapter`) and Browse sort-by-price (`sortPriceGroup` → `details(for:)`) fetch one card per request. Automatic refresh runs every 8 h for every game; Browse rechecks a missing price after 6 h and a priced one after 24 h. | [`PriceRefreshController`](../../TradingCardScanner/Services/PriceRefreshController.swift), [`MagicPriceAdapter`](../../TradingCardScanner/Games/Magic/MagicPriceAdapter.swift), [`BrowseCatalog`](../../TradingCardScanner/Services/BrowseCatalog.swift) |
| Vendor fallback and links | The paid-vendor fallback looks up a Magic printing by its TCGplayer product ID, which comes from Scryfall's `tcgplayer_id` / `tcgplayer_etched_id` (`CardPricing.tcgplayerProductID` → `PriceFallbackQuoteResolver.directLookups`). Refresh also saves that ID to `CollectedCard.tcgplayerProductID`. TCGplayer links are built from the same ID; Scryfall's `purchase_uris.tcgplayer` is only a fallback and is accepted only when it is a `tcgplayer.com/product/<id>` page. No catalog price authority is installed for Magic. | [`PriceFallbackQuoteResolver`](../../TradingCardScanner/Services/PriceFallbackQuoteResolver.swift), [`TCGplayerLinkBuilder`](../../TradingCardScanner/Services/TCGplayerLink.swift) |
| Pacing | `ScryfallRequestPacer` already spaces the 2-per-second endpoints (`/cards/search`, `/cards/named`, `/cards/random`, `/cards/collection`) at 600 ms and others at above 100 ms, and locks out for 30 s after a 429. | [`ScryfallRequestPacer`](../../TradingCardScanner/Services/ScryfallRequestPacer.swift) |
| Shadow parity | In `remote-validation-only`, each `magicSets()` call makes two extra live requests (`fetchSupportedSets`, `fetchChildSets`). `recordLegacyParity` keeps only the latest mismatch for each set-directory surface (scanner, Browse, routing), with no counts. | [`BrowseCatalog.magicSets`](../../TradingCardScanner/Services/BrowseCatalog.swift), [`MagicCatalogCoordinator`](../../TradingCardScanner/Services/MagicCatalogCoordinator.swift) |
| Signing | Production pins the temporary Pokémon public key. Magic publication is blocked on owner-controlled setup. The v2 channel accepts a production key only if its ID starts with `magic-production-`; the key handling runbook currently prescribes `magic-catalog-production-…`, which the channel would reject. | [`MagicCatalogProduction.xcconfig`](../../Config/MagicCatalogProduction.xcconfig), [key handling runbook](magic_catalog_key_handling_runbook.md), `CatalogChannelWire`, `catalog_sharding.py` |
| Publishing | `magic-catalog.yml` classifies a candidate by set-descriptor fields only: `none` skips publishing and `contentOnly` publishes through `magic-catalog-production-auto` without review. `r2_catalog_publish.py` and the `firebase.json` cache rules know only v1 catalog paths; `catalog_release_preflight.py` has v2 budgets only for `yugioh-v2`. No game publishes a v2 catalog to production yet. | [`magic-catalog.yml`](../../.github/workflows/magic-catalog.yml), [`r2_catalog_publish.py`](../../scripts/r2_catalog_publish.py), [`catalog_release_preflight.py`](../../scripts/catalog_release_preflight.py) |
| Gate tooling | `catalog_parity.py magic` reads a Scryfall `/sets` file and a `default-cards` JSONL and compares raw set objects, printings, finishes, `tcgplayer_id` / `tcgplayer_etched_id` / `cardmarket_id`, and which price lanes are filled. It is fixture-tested and not in `catalog-coverage-tests.yml`. `catalog_sharding.py` already defines Magic v2 limits (8 MiB manifest, 16 MiB shard, 256 MiB total). `CollectionPrintingBaselineTests` does not cover Magic. No reconciliation ledger. | [`catalog_parity.py`](../../scripts/catalog_parity.py), [`catalog_sharding.py`](../../scripts/catalog_sharding.py), [`CollectionPrintingBaselineTests`](../../TradingCardScannerTests/CollectionPrintingBaselineTests.swift) |

## Size and data estimate

Measured on a retained 2026-11-11 `default-cards` capture (81 MB gzip; Scryfall listed the file at 77.6 MB on 2026-12-03). Local evidence only, not committed. The numbers are for sizing and will change with the first real build.

| Measure | Value |
| --- | ---: |
| Bulk rows | 120,054 |
| English paper printings (after excluding 9,162 digital and 2,660 non-English) | 108,232 |
| Sets with at least one English paper printing / sets in `/sets` | 971 / 1,067 |
| Set descriptors in the bundled v1 seed (policy-admitted sets only) | 910 |
| Finishes: nonfoil / foil / etched | 95,054 / 64,635 / 1,148 |
| Printings with no TCGplayer ID / with an etched TCGplayer ID | 5,415 / 1,155 |
| Multi-face printings / with per-face images | 5,164 / 4,138 |
| `reversible_card` printings with no top-level `oracle_id` | 87 |
| Printings with no image at all | 162 |
| Collector numbers that are not purely numeric / contain non-alphanumeric characters | 17,544 / 7,795 |
| Longest set code | 5 characters (for example `plg20`) |
| Compact per-set JSON (identity, finishes, treatments, marketplace IDs, names per printing; no prices or image URLs) | ≈ 35.7 MB |
| Same, deflate level 9 | ≈ 7.4 MB |
| Largest set shard / median set shard | 1.79 MB / 6.7 KB |

The Stage 3.6 `ReleaseLocal` app measured about 270 MB, so the 5% per-stage bundle budget is about 13.5 MB. **An uncompressed bundled seed (≈ 13% growth) does not fit.** See decision D1.

Yu-Gi-Oh! v2 holds 47,956 printings in about 36 MB. Magic has about 2.3 times as many printings, so lazy per-set loading is required from the start. The owner's 2026-11-30 rule applies: no catalog restructuring solely for memory, but the physical-device stability protocol must pass.

- **PR 4.5 continued, 2026-12-04, committed in `931cf8cc` and `d7ad3e1b`.** Simulator evidence only.
  - `Stage4MagicDeliveryDrillTests` now has 10 drills. New: a skipped-revision catch-up through `ancestors`, an interrupted update that reuses installed shards, and a low-disk refusal that keeps the bundled catalog answering. The seed clock-skew case is covered by `testMagicSeedChecksSignatureAndInflatesShardsOnDemand`, which loads a manifest captured in 2099.
  - Mismatch recording: `MagicCatalogParityLedger` keeps per-surface comparison and mismatch counts with up to eight recent distinct examples, replacing the single overwritten mismatch. It adds `card-pages`, `search` and `scan-resolution` surfaces. `recordLegacyParity(_:comparing:)` counts only the surfaces a caller compared.
  - Owner decision, 2026-12-04: an unsigned, local-only test seed may be committed behind a build flag that is off by default, so runtime wiring can proceed before P2 and P3. It can never anchor a hosted update and must never ship; the signed published seed replaces it in PR 4.4.
  - Test seed: `TradingCardScanner/MagicCatalogV2TestSeed/`, packed from a Scryfall capture updated 2026-12-04T10:06:28Z: 108,459 printings, 38,605 Oracle cards, 1,008 sets, 8,989,595 bytes in 981 files. Source-to-tree parity matched every set and printing, and `catalog_release_preflight.py --game magic-v2 --tree` passed (manifest 0.20 MiB, largest shard 4.58 MiB, total 42.78 MiB). The Release and DebugProduction configurations exclude the folder through `EXCLUDED_SOURCE_FILE_NAMES`, as they already do for the owner-only One Piece catalog. The capture and build are on the external SSD.
  - Runtime wiring, shadow only: `MAGIC_CATALOG_V2_ENABLED` (`Info.plist`, empty by default) turns on `MagicCatalogV2Bootstrap`. With it on, `remote-validation-only` builds the local catalog on first use rather than at launch. Refresh follows the v2 channel instead of the never-hosted v1 set release, and the scanner, routing and Browse comparisons use the local catalog's registry. Browse compares the set list it just loaded and no longer makes the two extra live `/sets` requests (tested). A signed seed gets the production pointer; the unsigned test seed gets no endpoint, so it never downloads.
  - Shadow wiring review fixes, 2026-12-04:
    - The local catalog is built off the Magic coordinator's actor in one shared task, so inflating the seed does not hold up scan or Browse.
    - With Magic v2 on and a seed that failed to load, refresh returns not-modified instead of requesting the never-hosted v1 release. Browse compares against the bundled v1 registry without extra live requests.
    - Local-signing builds may point the v2 pointer at `catalog-staging.scan-stash.com`, as Yu-Gi-Oh! does; everything else uses production.
    - Only `DEBUG` or `LOCAL_ONLY_SIGNING` builds can load the unsigned test seed.
    - Channel state lives under `CatalogShardStore.defaultRoot(game: "magic")`.
    - The two tests that need the unsigned seed skip once a signed seed replaces it.
    - The seed's 9.0 MB in git history stands by owner decision.
  - Shadow comparison callers, 2026-12-04, committed in `b1930f25`. In local shadow, each live answer the app already fetched is checked against the local catalog in a detached utility task, so pages and scans do not wait and no extra request is made:
    - `card-pages`: every printing on a freshly loaded live Browse set page must be in the local catalog under the same set. Cached page replays are not compared again.
    - `search`: the first 20 live search results must be in the local catalog under their sets. The cap keeps one search from opening many set shards. The query text is never recorded.
    - `scan-resolution`: the local catalog must resolve the scanned set and collector number (ordinary or token/art child set) to the printing live Scryfall returned, as PR 4.8's local scan will. English lookups only.
    - A shard that cannot be read counts as a mismatch. The reverse direction (local printings live never listed) is left to PR 4.10's full-capture CI comparison.
    - Tests: `testShadowChecksLiveAnswersAgainstTheLocalCatalogOnly` (rules, and no recording outside shadow), the Browse shadow test (card pages and search with no extra requests) and `testShadowChecksALiveScanAnswerAgainstTheLocalCatalog`. Disabling the call sites fails the two wiring tests.
  - `not_found` migration follow-through landed in PR 4.6, and the collection binding landed later in PR 4.5 (below).
- **PR 4.7, 2026-12-04, committed in `cf278704`.** Simulator evidence only, on the unsigned test seed.
  - With Magic v2 on, `remote-authority` is now local authority for Browse. Scan keeps the v1 registry until PR 4.8. Nothing installs until the collection binds, so Browse shows the bundled seed, and refresh never asks for the v1 release.
  - `MagicLocalBrowse` serves:
    - the Browse-eligible sets from `meta`, each with its tile hints, so the set grid never opens a set shard or searches Scryfall for artwork;
    - set pages of 175 from `set:<code>` shards, in the documented local order (release date, newest first, then natural collector number, then Scryfall ID);
    - name search over card and face names, ordered by Oracle name, then set release date, newest first. A page holds at most 175 cards, splitting inside one card's printings when needed, and opens only the sets it shows.
  - Cursors are tied to the revision and query, so a cursor from another set, query or revision is refused as stale. The cached set list is tagged with the local revision it came from.
  - The detail view first shows the local printing, as Pokémon does with its installed checklist. It has no price, which reads as not checked, and it is never cached or fresh. The live Scryfall request still runs. If it fails, the error reaches the price check, which offers Retry, keeps any earlier priced detail, and does not start the paid fallback.
  - If the v2 seed fails to load in authority mode, Browse keeps the v1 set directory, as before PR 4.7, with live set artwork.
  - The live page cache stays for `legacy-live` and shadow.
  - Tests:
    - the full set list and every tile's artwork, offline, with zero requests and no set shard decoded;
    - Alpha paged in local order, its local printing opened with no request, and the live detail failure passed through;
    - search by name, by set and by a back-face name, and paging "dragon" and "island" without duplicates or a page over 175;
    - a failed v2 seed in authority mode serving the v1 set directory with no live request.
  - The One Piece, Pokémon, Yu-Gi-Oh! and other Browse suites pass unchanged (588 tests in all).
  - Review fixes, 2026-12-04: an external review found the offline detail fallback sat in the shared detail path. It turned every Scryfall failure into an unpriced card, which replaced a cached priced detail, hid Retry and could start the paid fallback during a Scryfall outage. The fallback moved to the installed-detail path. The review also found that set pages sorted by parsing dates on every comparison and summarized the whole set for each page, that search pages could exceed 175, and that a failed seed left blank set artwork. All are fixed. 722 tests across the Browse, Magic, release-channel and Pokémon detail suites pass, with 6 skips from existing seed and environment guards.
  - Still open:
    - Prices: local pages carry no embedded price. Sort-by-price and grid prices now batch through `/cards/collection` (PR 4.6, below); the rest of PR 4.6 must land before authority is turned on for users.
    - Activation: no extra wiring was needed. Browse tags its cached Magic set list with the local catalog generation and rebuilds it on the next request after an activation.
    - Search: collector-number search is not built. A broad word such as "Island" still decodes many sets across later pages.
    - Correction picker: with local authority, a Magic correction saves the local printing, which has no price. Closed in PR 4.6 (correction picker, below): the copy shows the price store's dated quote, and its live check was already queued.
    - Membership parity against live Scryfall for fixture sets rests on the build tooling's full-tree parity (every set and printing). The set directory now matches the seed's own `/sets` capture (PR 4.5, set-level shadow parity, below); local shadow also checks each live set page it loads (`card-pages`, PR 4.5 above), so the device shadow period supplies that evidence.
- **PR 4.6, Browse batching and `not_found`, 2026-12-04, committed in `d5114b1b`.** Simulator evidence only.
  - `ScryfallService.fetchCollection` decodes Scryfall's `not_found` list. `classifyMagicBatchResponse` now requires every requested ID to come back exactly once or be listed as not found. The whole batch is untrusted for a card nobody asked for, a card returned twice, a `not_found` entry nobody asked for or with no ID, a card in both lists, or an omitted card with no `not_found` list to account for it. A listed ID is `notFound`, which price refresh still records as a plain failure.
  - In local authority, Browse sort-by-price and grid prices group Magic printings 75 at a time and price each group from one `/cards/collection` request, priced in memory as a detail fetch would be. Quotes from the price store still overlay first, and the new quotes are stored there. A failed request or a mismatched response leaves every printing unresolved, never unpriced; a not-found card stays unresolved. `legacy-live` and shadow are unchanged, because their live pages already carry prices.
  - When every finish of a printing is priced together, a confirmed "no USD price" from a named source is now recorded in the price store, as it already was for a single finish, so an older saved quote is retired.
  - Tests: 160 Alpha printings take 3 requests, with a `not_found` gap in the middle; a response with an unrequested card, one that omits a card without a `not_found` list, and a server error each price nothing; classifier cases for each refusal above. After a review of this slice, 872 tests across the Browse, Magic, price refresh, release-channel and Pokémon price suites pass.
  - Batched cards do not seed the detail cache, so opening one after sorting still makes its own detail request.
  - Nothing in PR 4.6 remains open; the merged-printing detail view was decided against (below).
- **PR 4.6, merged printings in price refresh, 2026-12-04, committed in `f2d78880`.** Simulator evidence only.
  - `GamePriceAdapter.mergedPrintingIDs` reports which printings a game's catalog records as merged, and into what. `MagicPriceAdapter` answers from the local catalog's `supplement:migrations` in local authority only. It follows a merge chain to its end, and follows no deletion. Shadow and `legacy-live` follow nothing.
  - When a refresh batch's `not_found` list names a merged printing, one more `/cards/collection` request fetches the printings they merged into. A new printing already in the first batch is reused, with no request, and IDs match regardless of case. A refresh of one card, and a single price check through `MagicPriceAdapter.refresh`, follow a merge the same way after `/cards/<id>` returns not found. Each saved row is priced through its new printing and keeps its stored ID and price key; marketplace links come from the new printing.
  - A new printing that is missing too is a plain data miss. A failed follow-up request is handled like a failed first batch: no card is stamped as failed, but each row still queues the paid fallback.
  - A merged row's catalog detail still falls back to the saved-row view, which displays from the row's own fields, because `CatalogDetailLookup.matches` requires the fetched card's ID to equal the row's. Showing the merged printing there needs a decision on that identity rule.
  - Decision, 2026-12-04: a merged row keeps the saved-row view. It already shows the price refresh stores through the merge, under the row's own price key. Opening the merged printing instead would list the person's own copy as unowned, because detail-view ownership matches by printing ID, and fixing that means teaching the ownership index about merges. Scryfall merges are rare, so that complexity is not worth it.
  - Tests: a merge chain, a deletion and an unmigrated ID through the adapter in authority, shadow and `legacy-live`; two rows merged into one printing priced from a single request, a missing new printing, and a failed follow-up; a one-card refresh following a merge, and the same card unfollowed without the catalog; a new printing reused from the first batch; and a single price check priced through the merge in authority but not found without the catalog. After the review fixes, 597 tests across the Browse, Magic, delivery drill, price refresh, release-channel, Pokémon price, collection continuity and scanner suites pass, with 1 skipped.
- **PR 4.6, purchase links from local cards, 2026-12-04, committed in `fdb5b840`.** Simulator evidence only.
  - No code change was needed. A source trace found no path where a local printing can clear a saved Magic link. Refresh, merge follow-through and import normalization write links only from live Scryfall responses. Adding a copy writes marketplace metadata only when the card yields an exact product destination, so a local printing with no TCGplayer ID leaves the saved link alone. A new row saved from a local printing links only through its TCGplayer ID, and the detail view and the next refresh then fill the link from Scryfall. A finish correction still clears the link on purpose, because the product belongs to the old finish.
  - Test: a row saved from Scryfall's `purchase_uris` product page keeps that link and product ID when a copy is added from the local form of the printing, upgrades to the exact product when a local printing carries a TCGplayer ID, and a new row from a local printing without one has no link. The collection activity, TCGplayer link and refresh structural-write suites pass, 141 tests.
- **PR 4.6, vendor ledger skip list, 2026-12-04, committed in `12c0270f`.** Simulator and offline evidence only.
  - `scripts/write_magic_vendor_holds.py` turns the newest ledger's `marketplaceProductDisagrees` rows into `MagicVendorHolds.generated.swift`, a table of Scryfall printing → held TCGplayer product IDs. Other reasons are review questions and hold nothing. When first committed, the 2026-12-03 ledger had no disagreeing rows, so the table was empty (910 held printings since the PR 4.2 dispositions below) and today's behavior is unchanged.
  - Delivery: the table ships with the app, not in a catalog shard. It applies in every rollout mode, including `legacy-live`, and needs no v2 format change. A new hold reaches users with the next app release rather than the next catalog revision; holds only narrow the optional vendor fallback, so that delay costs nothing in accuracy. The Python test fails when the table does not match the newest checked-in ledger, and `catalog-coverage-tests.yml` now also runs on ledger changes.
  - A held pair is never sent to the vendor: `CardPricing.tcgplayerProductID` drops it for Magic, which covers `directLookups`, the Price Check exact product and market history, and the saved row's product ID is dropped in `PriceFallbackCardInput`, refresh's `FallbackCandidate`, `CardMarketHistoryRequest(card:)` and the graded client. A held printing also ignores its cached vendor variant and card handles, which may have been resolved through the held product, and goes to the identity-validated search instead. That search may run again each fallback interval for a held printing.
  - The hold is a printing and product pair. Another printing with the same product, purchase links, the product ID saved on the row and Scryfall prices are unchanged.
  - Review fixes: an owned graded slab keeps its graded-picker variant for price history, which needs exactly that variant; the graded client already treats a held product as absent. A row merged into another printing checks both printings for a hold, because its handles were cached under its own. Refresh ignores every saved handle for a printing with any hold, even an unheld product on another finish, which is stricter than Price Check and still falls back to the search.
  - Tests: a held pair is skipped by every lookup path while another printing with the same product and the purchase link keep it; a hold on a different product leaves the lookup alone; generator, refusal and freshness tests. 905 tests across the pricing, vendor fallback, graded, history, price refresh, TCGplayer link and Stage 4 drill suites pass, with 8 skipped, and the Python script tests pass.
- **PR 4.6, outage drill, 2026-12-04, committed in `5c4b5f86`.** Simulator evidence only.
  - `testMagicRefreshOutageDrillKeepsDatedPricesAndLocksThePacer` runs a full manual refresh of two Magic rows, priced three days earlier, through a stubbed `/cards/collection` that answers 429, 500, 503 with `Retry-After: 120`, or times out. In each case the refresh sends one batch request, prices nothing, marks no card failed, and keeps both dated prices with their dates. A 429 locks the shared pacer for Scryfall's 30-second floor, and a 503 locks it for the requested 120 seconds; a refresh during the lockout sends no request and still keeps the prices. A 500 and a timeout leave the pacer open and trip only the circuit breaker. A single price check during a lockout throws `rateLimited` rather than reporting no price, so its caller keeps the dated quote. Once Scryfall answers, the next refresh prices both rows.
  - Fixed by the drill: a refresh reports "Pricing provider unavailable" only after four requests in a row fail to connect, a threshold set for games that send one request per card. A Magic batch carries up to 75 printings, so a collection of 300 or fewer Magic cards could never reach it, and an outage looked like a quiet refresh. For Magic, a run in which no request reached Scryfall now reports the outage. A partial outage, where one batch is priced and a later one fails, still reports nothing unless four requests fail in a row, which avoids warnings for a passing hiccup. Other games keep the request threshold, because a Pokémon card can still be priced from the mirror when TCGdex is down.
  - `PriceRefreshModelActor.setScryfallServiceForTesting` lets the drill route Scryfall through a stubbed session, breaker and pacer.
  - Tests: the drill; one unreachable Magic batch reports an outage, a batch that reaches Scryfall clears it, and one unreachable Pokémon card does not. 1,180 tests across the pricing, vendor fallback, price refresh, Browse, Magic, Stage 4 drill, Pokémon price, collection and scanner suites pass, with 2 skipped.
- **PR 4.6, portfolio continuity, 2026-12-04, committed in `c1d627d8`.** Simulator evidence only.
  - No code change was needed. `testPortfolioCarriesAcrossAnAcceptedRevisionWithNoPriceChange` saves four copies from local printings in local authority: Alpha nonfoil, a foil reprint, an etched Commander Legends card with frame effects and a booster-fun promo type, and a showcase nonfoil. Each gets a dated Scryfall quote. The collection then accepts revision 2, which merges an unowned printing into one of the owned ones.
  - After activation, each owned printing is unmigrated, and the revision-2 printing gives the same collection key, row price key and Browse `CatalogQuoteKey` as the saved row. Stored quotes and the portfolio value ($58.10, nothing unpriced) are unchanged.
  - A full manual refresh through the authority catalog then sends one `/cards/collection` request for the four rows and gets the same prices back. It prices all four, marks none failed, reports no price change and no outage, and the quotes, portfolio value and row keys stay the same. Serving one changed price instead fails the change, quote and value assertions.
  - The test accepts the revision through `MagicCatalogV2Coordinator.bind(acceptRevision:)` directly. The app now binds the collection the same way (PR 4.5, collection binding, below); a device run waits for the cutover.
  - 267 tests across the Stage 4 drill, price refresh, pricing and portfolio reconciliation suites pass, with 1 opt-in skip.
- **PR 4.6, correction picker, 2026-12-04, committed in `905195fc`.** Simulator evidence only.
  - A test of the existing flow found most of it already correct. A correction to a local printing, which has no embedded price, reads as not checked (`.unavailable(nil)`), never "no USD price". The collection write stores nothing from it, so a saved quote for the new printing is not retired. The correction already queues one live Scryfall check, which prices the copy and stores the quote when online. An offline check records no failure.
  - The gap: the scan result and receipt ignored a dated quote the price store already held for the chosen printing, finish and treatment. Offline, they read "not checked" even though Collection valued the copy from that quote.
  - Fix: for Magic, when the catalog lookup is not checked, the scanner shows the stored quote, with its original date, through Price Check's `savedOwnedQuote` and its acceptance rules. It does this when a copy is saved, when its finish is corrected and when it is replaced with another printing. This only reads. The collection write and the queued live check still use the catalog lookup, and a live answer replaces the stored quote when it arrives. Other games are unchanged.
  - Test: a copy saved from Needs attention and then replaced with another local printing, online, offline with stored quotes, and offline with none. Each makes one live check per printing. Online shows and stores Scryfall's price. Offline shows the stored quote with its date, or "not checked" with nothing stored, and records no failure. Disabling the read fails the offline assertions. The finish-correction site uses the same helper but has no test of its own.
  - 678 tests across the scanner, pricing, Stage 4 drill, price refresh, quote cache, card correction, Pokémon and Lorcana price, graded resolver and collection suites pass, with 7 live or opt-in skips.

- **PR 4.5, collection binding, 2026-12-04, committed in `16647335`.** Simulator evidence only.
  - The app now binds the collection: whenever `CardGameRuntimeContainer` binds runtimes to a collection container, it calls `MagicCatalogCoordinator.bindCollection(isCurrent:)`, which hands `MagicCatalogV2Coordinator.bind(acceptRevision:)` an acceptance check. In local authority, a hosted revision activates only while that collection is still the current storage session. Shadow and `legacy-live` ignore the call.
  - Why acceptance needs no row check, unlike Yu-Gi-Oh!'s `CollectionAuthorizedActivationSource`: a Magic revision never rewrites a collection row (merged and missing printings keep their stored identity, per "Removed and merged printings"), and Magic installs no price authority (D9). Consumers read the active catalog through the coordinator, so the price adapter and Browse follow an activation without a separate switch. This departs from the PR 4.5 text that named `CollectionAuthorizedActivationSource.accept` as the single switch. Using it would mean building a Magic `GameCatalogSnapshot` and collection adapter generation, which is PR 4.8 scan territory and gains nothing for activation.
  - Binding never builds the local catalog, so launch does not inflate the seed. The acceptance check is applied inside the shared build task, so no caller can refresh through an unbound catalog. A later binding, such as after a storage switch, replaces the check.
  - Test: binding builds nothing and makes no request; a refresh while the bound collection is not current leaves revision 1 active; once current, the next refresh activates revision 2. 905 tests across the delivery drill, runtime binding, Magic activation, Browse, scanner, price refresh, pricing and other-game suites pass, with 1 opt-in skip.
  - Merged-printing detail decision recorded under PR 4.6 above; PR 4.6 has nothing open.
- **PR 4.8, scan on the local catalog, 2026-12-04, committed in `0e55e8fd`.** Simulator evidence only, on the unsigned test seed; no device run.
  - In local authority (`remote-authority` with Magic v2 on and a seed that loaded), `MagicCatalogAdapter` answers from the local catalog with no Scryfall request:
    - Footers resolve from the local index under the live lookup's rules: identity through `ScryfallService.validate`, `validateSupported` for ordinary cards, child-set routing from the local registry and the claimed layout for tokens and art cards. The live errors hold (`unsupportedPrinting`, `cardNotFound`, `identityMismatch`).
    - Ambiguous footers use the catalog's `supplement:printing-families` shard, and members come from local shards. A family with a member the catalog lacks fails as `catalogIncomplete`, as a short live batch does.
    - `historical-live` builds its family inside `liveHistoricalFamily`, which serves lookup, `resolve` and both `validateAcquisition` overloads, so saving a historical choice works offline. It takes exact normalized titles from the `cards` shard and opens only sets released before 2014-07-18, then applies the same layout, `oversized` and `validHistoricalCard` rules. A title with no printing answers `cardNotFound`, as the live search does. There is no deadline or page cap.
    - After a choice, the local row is used instead of `fetchCard(id:)`. It has no price, so the scanner reads the price store and queues its live check (PR 4.6). `ResolvedMagicCardCache` is not used.
    - Legacy-live, shadow and a failed seed keep the live path unchanged.
  - Generation rule: every mode keeps `magic-provider-v1`. A printing keeps its Scryfall ID across revisions and every step re-reads the current catalog, so a scan that spans an activation completes; a printing the new revision lacks fails as an invalid choice or incomplete family, never as `staleCatalog`.
  - Builder: a set dated on or after 2014-07-18 that holds an earlier printing fails `validate_magic_v2_assembled` (build, seed packing and publish), which is what makes skipping those sets safe. The test seed has none.
  - Builder: `build_magic_catalog.py` now derives printing families from its own capture (through the capture's UTC date) instead of taking `--printing-families`, so each revision's families are as current as its printings. `build_magic_printing_families.py --check --catalog <tree>` replays a tree's families against a capture. Run against the test seed tree it fails as it should: recomputed from the seed's own 2026-12-04 capture there are 7,631 families, and the seed ships the pinned 2026-11-11 artifact's 7,629, missing `j25/231` and `trk/450`. The test seed never ships and keeps those two until the signed seed is built (PR 4.4); until then those footers resolve without a choice, as the live path does today with the same artifact.
  - Measured on the simulator (Mac host): a cold local historical lookup takes 92 ms for Lightning Bolt (18 printings), 169–198 ms for Counterspell and Llanowar Elves, and 0.6–1.2 s for Island or Forest (about 345 printings, the worst case). Devices will be slower, and no device timing was taken.
  - Tests:
    - `testLocalAuthorityScansEveryKindOfMagicCardOffline` covers a modern footer, a token, an art card, both live errors, a family choice and a `historical-live` choice saved through `validateAcquisition`, all with every request failing and none made.
    - `testLocalHistoricalFamiliesMatchTheLiveSearch` replays recorded live searches (`TestFixtures/TradingCards/MagicDelivery/historical-families.json`, recorded 2026-12-04) for a split, flip, transform and leveler card, a quoted title, and three titles with many printings. The local group, printing order, Oracle IDs and numbers match the live path for all eight.
    - `testAScanThatSpansACatalogActivationCompletesOnTheNewRevision` resolves a footer and offers a historical choice on revision 1, activates revision 2, then resolves and saves the choice and refuses a family whose new member is missing.
    - Mutation checks: turning the local path off fails the offline test, and an earlier date cutoff fails the live comparison.
    - The recognition suites named above (`MagicRecognitionProfileTests`, `MagicPhysicalObjectTests`, `MagicTokenPairingSessionTests`) never reach the adapter, so lookup mode cannot change them; they ran unchanged. `MagicContentKindTests` holds the adapter's checks in both modes.
    - 140 tests across the Magic, delivery, Browse and baseline classes and 168 `ScannerViewModelTests` passed. The script suites for the builder, families, parity, preflight, seed and publish passed.
- **PR 4.2, ledger dispositions, 2026-12-04, committed in `148794c4`.** Offline evidence only; no source capture was re-run.
  - The 2,476 `marketplaceProductNeedsReview` rows are now decided by root cause, in `reconcile_magic_catalog.py` (`holds_vendor_fallback`), so future reconciliations apply the same rule:
    - Hold, as `marketplaceProductDisagrees` (910 printings): the vendor lists a different collector number (867 number-only, 41 with a group or title difference too, mostly basic-land art variants such as "Mountain (C)"), or the product is missing from the capture (2). A different number may price a different printing, so the paid vendor fallback, Price Check's exact product and vendor market history skip the pair. Scryfall's own price is unaffected.
    - Accept, as `marketplaceListingDiffers` (1,566 printings): the number agrees and only the vendor's group (1,342, such as box toppers and 30th Anniversary Edition filed under another group) or title convention (224, such as "Emblem - X", "X Art Card" and "Biography Card") differs. These keep the vendor fallback.
  - The TCGCSV capture behind the 2026-12-03 ledger is no longer retained, so `reconcile_magic_catalog.py --redispose` re-derived the rows from their recorded evidence and rewrote that ledger in place; its `source` block is unchanged. `MagicVendorHolds.generated.swift` was regenerated and now holds 910 printings.
  - Every other row stays explicitly deferred with its reason: 5,476 `noMarketplaceID` (Scryfall publishes no product ID, so there is no vendor lookup to hold) and 604 `noMarketplaceGroup` (no app behavior depends on it). With that, PR 4.2's exit is met.
  - Tests: the reconciler test now expects the accepted reason, and a new test splits an older review row by root cause from its evidence. The vendor-hold script tests and 122 `PricingTests` pass with the generated table.
- **PR 4.5, set-level shadow parity on the full-build fixture, 2026-12-04, committed in `00836863`.** Simulator evidence only.
  - `BrowseLoadingRefinementTests.testMagicShadowRecordsNoSetMismatchAgainstTheSeedsOwnCapture` feeds the seed's own Scryfall `/sets` capture through the live code paths (Browse's live set list, `ScryfallService.fetchSupportedSets()` for the scanner and `fetchChildSets()` for routing) and compares them with `MagicCatalogRegistry.legacyParityMismatches(scanner:browse:routing:)`. It skips unless `TEST_RUNNER_MAGIC_SHADOW_SETS_JSON` names a capture, because the capture is not checked in.
  - The first run found one mismatch class: live Browse kept Scryfall's response order for sets released the same day, while the local registry orders them by code, so only `sortRank` differed. Live Magic sets now break same-day ties by code (`BrowseCatalog`), so the directory no longer depends on Scryfall's response order. `testLiveMagicSetsReleasedTheSameDayOrderByCode` covers it.
  - After the fix: zero mismatches across 673 Browse sets, 361 scanner sets and 195 routing parents. This meets the PR 4.5 exit for the set-level surfaces (`scanner`, `browse`, `routing`). Card pages, search and scan resolution compare per answer and get their evidence from the device shadow period.
  - Tests: the Browse suites ran 22 tests with the harness skipped. `BrowseFeatureTests.testConfirmedSameSourceMissKeepsSharedQuoteOutOfColdBrowse` (Pokémon pricing) failed once in the full run and passed twice alone; it does not touch Magic sets and looks timing-sensitive.

- **PR 4.4, paired build and cold launch, 2026-12-05.** Simulator evidence only, with the unsigned test seed; no device timing.
  - Two `ReleaseLocal` simulator builds of `9e4bd26c` differ only in `EXCLUDED_SOURCE_FILE_NAMES=MagicCatalogV2TestSeed`. Logical app bytes: 284,261,882 with the seed and 274,863,447 without, so the seed adds 9,398,435 bytes (3.42%), inside the 5% budget.
  - Cold launch: after one uncounted warm-up launch per install, six cold launches each on simulator `E74A9F86`, timed from the app's first log entry to the first `portfolio.recompute` end. No `Launch.handoff` was logged in this setup, so it was not the endpoint. Median 3,282 ms with the seed and 3,273 ms without (ranges 3,240–3,342 and 3,218–3,339 ms), a difference well inside the run-to-run spread. `Launch.catalogPrepare game=magic` took 170–177 ms with the seed and 156–165 ms without, off the main thread and overlapping other games' preparation.
  - Not yet measured: a device launch, and a build with the signed seed (PR 4.4), which replaces the test seed.

- **P3, Magic signing key, 2026-12-05, committed in `5e2cf84d`.** The owner provisioned `magic-production-2026-12-05-01` and both Magic GitHub environments. Read back through the GitHub API: `magic-catalog-production` requires the owner's review, `magic-catalog-production-auto` has no reviewer, both deploy only from `main`, administrator bypass is off in both, and each holds `MAGIC_CATALOG_SIGNING_KEY` and `MAGIC_CATALOG_KEY_ID` (values are not readable).
  - Pin: `Config/MagicCatalogProduction.xcconfig` and the release gate's expected Info.plist now carry the Magic key in place of the temporary Pokémon pin. Its public key decodes to 32 bytes, and a freshly built app reads it. 177 tests across Magic activation, the delivery drill, One Piece, Lorcana and the Pokémon slice F suites pass with 1 opt-in skip. No Magic release was ever signed with the old pin.
  - Signing checks: two dispatch-only jobs run in the protected environment, so each needs the owner's approval, and both write nothing to hosting. `check_signing` signs the recorded fixture and verifies it against the pin. `sign_v2_genesis` captures Scryfall and runs `scripts/sign_magic_v2_genesis.sh`, which builds revision 1, marks it approved with a `magic-genesis-*` review ID, signs it with `sign-v2 --genesis` (refusing a key that does not match the pin), verifies it, packs the seed and keeps both as an artifact. Workflow tests cover both jobs. Environment secrets reach only jobs running from `main`, which lacks the Stage 4 tools, so these jobs wait for this branch to merge; until then the owner can run the same script locally.
  - Rehearsals with a throwaway key on the 2026-12-04 and 2026-12-05 captures sign, verify and pack an 11.5 MB seed of 981 files. A mismatched key fails before any pointer is written. The 2026-12-05 capture (Scryfall `updated_at` 10:06:31 UTC) is retained on the external SSD for the signed build.
  - Automatic publishing: the daily schedule may sign only a `contentOnly` change, in the automatic environment. With no Magic v1 release live, the first publication classifies as `newSet`, so scheduled runs stop before signing (confirmed in the 2026-12-04 scheduled run: signing and R2 jobs skipped). A manual `publish` run goes to the reviewed environment for anything but `contentOnly`. Pull requests and other branches cannot reach either environment. Once a first v1 release is approved, later content-only changes would publish daily without review, as D5 intends for v2.
  - Firebase secrets: nothing reads `FIREBASE_*` from either Magic environment. Signing checks only the two Magic values (`--signing-only`), and the Firebase backup job runs in `pokemon-catalog-production`, whose secrets must stay. The Magic copies can be removed.
  - `r2-catalog-production` still allows administrator bypass and has no reviewer; it is shared with the other games and is reached only after a signed Magic candidate exists.

- **PR 4.4, signed bundled seed, 2026-12-05, committed in `065ff09f`.** Simulator evidence only.
  - The owner ran `scripts/sign_magic_v2_genesis.sh` locally with the production key on the 2026-12-05 capture (Scryfall `updated_at` 2026-12-05T10:06:31.469Z). The result is approved revision 1, review ID `magic-genesis-2026-12-05`, key `magic-production-2026-12-05-01`, with 108,460 printings, 38,605 Oracle cards and 1,008 sets. An independent `verify-v2 --genesis --require-production-key` against the pinned key and `magic_catalog_seed.py verify` both pass. The signed site (pointer, manifest, shards) is kept on the external SSD under `magic-genesis-20261205/out/site` for the first R2 publish with `--sharded-genesis`; it must be published unchanged before any build ships with this seed.
  - `TradingCardScanner/MagicCatalogV2Seed/` (981 files) replaces `MagicCatalogV2TestSeed/`, which is deleted. Release and DebugProduction no longer exclude a Magic seed, so they bundle the signed one; `MAGIC_CATALOG_V2_ENABLED` stays off, so no build uses it until rollout. The families shard holds 7,631 families, including `j25/231` and `trk/450`, which the test seed lacked.
  - Tests now load the bundled seed with the app's pinned keys and run with either seed. New: `testTheBundledSignedSeedIsTheApprovedGenesisRevisionUnderThePinnedKey`, which also checks that the seed does not load without the pin. 197 tests across the Stage 4 drill, Magic content kinds, activation, collection baseline, Browse and Yu-Gi-Oh! integration suites pass. The only skips are the unsigned-seed test and the opt-in shadow test. With the capture supplied, the shadow test records zero set mismatches against the signed seed.

## Entry prerequisites

PRs 4.0–4.4 build tools, formats and readers behind flags and can start now. PRs 4.5 onward need all of the following.

| # | Prerequisite | Why |
| --- | --- | --- |
| P1 | Stage 3 signed activation and offline collection reopening recorded. The owner skipped additional manual device checks for the current implementation stage on December 6. | Magic reuses `CatalogReleaseChannel`, `CatalogShardStore` and the activation acknowledgement. The Yu-Gi-Oh! pilot exercised them using the shared R2 bucket. |
| P2 | Stage 2 R2 production cutover complete | Magic v2 objects publish to R2 only. No new Firebase-hosted catalog paths. |
| P3 | Provision a dedicated Magic Ed25519 key in the Magic publication environments and replace the Pokémon pin. The [key handling runbook](magic_catalog_key_handling_runbook.md) now specifies `magic-production-YYYY-MM-DD-01`. Its Firebase secret steps expire after P2. | `CatalogChannelWire` and `catalog_sharding.py` enforce the game's production key ID prefix. The same dedicated key ID also works with the v1 verifier. |
| P4 | 2026-12-03 price-refresh review fixes merged | Stage 4 changes the Magic branch of the same refresh code. |
| P5 | Owner review of Scryfall's published data rules for this use: the data must not be paywalled, must not be "simply" repackaged or republished, and the software must add value for users. The image rules (no cropping of copyright or artist lines, no watermarks) are unchanged by Stage 4. | Stage 4 republishes Scryfall-derived card data inside our signed catalog. Whether that is acceptable is an owner judgment, not an engineering one. The no-paywall rule also bears on any Magic card data placed behind Collector Tools. |

## Owner decisions

The owner approved D1–D9 on 2026-12-03 and directed work to complete the Stage 2 and Stage 3 cutover prerequisites first. The Stage 2 observation window closed early by owner decision on the same date. The remaining entry prerequisites above still govern Magic rollout.

| ID | Decision | Options | Recommendation |
| --- | --- | --- | --- |
| D1 | How the offline seed ships | (a) bundle all shards deflate-compressed (≈ 7.4 MB); (b) bundle set descriptors plus a recent-set subset and download the rest on first online launch; (c) bundle nothing and download on first launch | **(a).** Within the 5% budget, and the only option that works at a card show with no reception on a fresh install. Compression is a property of the bundled copy only; see [Data format](#data-format). |
| D2 | How prices reach the app | (a) keep live Scryfall prices fetched by the app, batched through `/cards/collection` (75 IDs per request); (b) republish daily bulk prices through the R2 price feed | **(a).** Scryfall's rules bar simply republishing its data, and (b) would add that question. Note that Scryfall asks apps that need to "rapidly look up" many prices to use bulk files; (a) stays within that only if the app avoids whole-set price sweeps (see PR 4.6). |
| D3 | Catalog scope | (a) every English paper printing, including sets the current policy keeps out of Browse, scan and routing; (b) only policy-admitted sets (910 descriptors in the bundled v1 seed, out of 971 sets with English paper printings) | **(a).** Owned rows from the 61 or so excluded sets (non-Art-Series memorabilia, minigame and `art_series` sets, and token or art sets with no parent) still need local display and identity. Those sets get descriptors with Browse, scan and routing all off, so what Browse and scan show does not change; see PR 4.1. Non-English stays out. |
| D4 | Images | Store each printing's Scryfall image URLs, or rebuild them | Scryfall does not document URL derivation, and its image URLs carry a version query that changes when an image is replaced (for example from low-resolution to a full scan). Store the **image stamp** (that query value): one per printing, or one per face when a multi-face printing's faces differ. The builder rebuilds every `image_uris` URL the app reads (`small`, `normal`, `large`, `art_crop`, top level and per face) from ID, face and stamp. It **fails the build** on any printing whose bulk URLs differ from the rebuilt ones, so the derivation is checked on every build. The 162 printings without images show the existing placeholder. |
| D5 | Publish cadence and review | Every Scryfall bulk refresh (Scryfall collects bulk every 12–24 hours), or less often; which change classes publish without review | Check daily and publish only when the v2 change classifier (PR 4.9) reports a catalog change. Price-only changes never publish, because shards carry no prices. **Owner-approved 2026-12-03.** **Auto-publish** (`magic-catalog-production-auto`): image-stamp changes; set display-text changes (`displayName`, `releaseDate`, `cardCount`, `iconSVGURL`); and printings added to an existing set, provided `supplement:printing-families` is unchanged. **Review** (`magic-catalog-production`): new sets, removals, migrations, eligibility or routing changes, any change to `supplement:printing-families` (it decides how ambiguous footers resolve), and any change to an existing printing's identity, finishes or TCGplayer IDs. A release containing any review-class change needs review as a whole. An added printing's TCGplayer IDs are accepted as Scryfall supplies them until the next ledger pass, the same trust the app gives live Scryfall data today; D9 covers changes after that. Owner's reason: Scryfall adds printings to approved sets almost daily around releases, so gating additions would delay scanning new cards, while every destructive or identity-changing edit stays reviewed. |
| D6 | Search offline | Local name / set / collector-number search only, or keep the Scryfall query syntax online | Local search is authoritative and works offline. Online Scryfall query syntax is out of scope for Stage 4. |
| D7 | TCGplayer purchase links | (a) keep today's primary path, which builds the link from the TCGplayer product ID that shards carry; (b) also capture Scryfall's `purchase_uris.tcgplayer` from price responses and store it | **(a).** It is current behavior and needs no new storage. Today's fallback to Scryfall's link only accepts a `tcgplayer.com/product/<id>` page, so dropping it can lose a link only for a printing with no TCGplayer ID; how often that happens is not measured. |
| D8 | Rollout mode names | Add two new modes next to the three existing ones, or repoint the existing `remote-validation-only` and `remote-authority` modes from the never-hosted v1 set release to the v2 local catalog | **Repoint.** No client has ever activated a hosted v1 Magic release, so nothing depends on their old meaning, and five modes would be harder to reason about than three. Repointing also removes the two extra live `/sets` requests that shadow mode makes today. The v1 code itself is removed in Stage 5, per the parent plan's removal rule. |
| D9 | Catalog TCGplayer IDs and the vendor fallback | Once shards supply `tcgplayer_id` / `tcgplayer_etched_id`, the catalog supplies the vendor fallback's lookup handle and the ID refresh saves to the row. (a) no Magic price authority; any change to an existing printing's TCGplayer IDs is a review-class change (D5), and vendor lookups skip IDs the PR 4.2 ledger marks as disagreeing; (b) a Magic `GameCatalogPriceAuthority` that withdraws vendor quotes when a mapping changes | **(a), owner-approved 2026-12-03.** No Magic `GameCatalogPriceAuthority` in Stage 4. Shard IDs are copies of the Scryfall field the app already uses live, so their meaning does not change, and review plus the ledger filter make this stricter than `legacy-live`. Magic's primary prices come from Scryfall by Scryfall ID, so (b) would only guard the optional vendor fallback. Its cost would be a mapping index over every printing and a withdrawal pass over owned Magic prices on each catalog update. **Revisit** if the PR 4.2 ledger or operations show meaningful TCGplayer ID churn on owned cards, or if Magic primary pricing ever moves off Scryfall. |

## Data format

Reuse the Stage 3 v2 wire format and its verifiers in [`catalog_sharding.py`](../../scripts/catalog_sharding.py) and `CatalogChannelWire` without changing them, using the Magic limits already defined there. Two things are new and belong to Magic: inflating the compressed bundled copy, and the classifier and publishing work in PR 4.9.

- **Pointer** `magic/v2/current.json`: Ed25519-signed with the Magic key (key ID `magic-production-…`, P3); names `revision`, `generation`, `policyVersion`, and the manifest digest and size.
- **Manifest** `magic/v2/manifests/<sha256>.json`: signed; bounded ancestry; lists shards with their digest and size.
- **Shards** `magic/v2/shards/<sha256>.json`:
  - `meta` (kind `metadata`): contract and rules versions, the Scryfall bulk `updated_at`, the source hashes, and the set descriptors. The descriptors keep the v1 `MagicCatalogSetDescriptor` fields (`scryfallSetID`, `code`, `displayName`, `releaseDate`, `setType`, `printedSize`, `cardCount`, `iconSVGURL`, `parentSetCode`, `routingKind`, `scanEnabled`, `browseEnabled`). Sets outside the current policy (D3) have `routingKind`, `parentSetCode`, `scanEnabled` and `browseEnabled` all empty or off, which the v1 release validator already accepts. Each Browse-eligible set also carries up to three **tile artwork hints** (printing ID, face and image stamp), about 2,000 entries in all, so the set grid never opens a set shard (PR 4.7).
  - `cards`: one row per Oracle card: Oracle ID, name, face names, layout, and the set codes it is printed in. This shard is the offline name-search index; the set codes let a search open only the sets it needs. A `reversible_card` printing has no top-level Oracle ID (87 printings), so it is keyed by its sorted face Oracle IDs.
  - `set:<code>` (kind `set`): one shard per set. Rows are sorted by Scryfall ID. Each row holds the printing-level fields Browse, scan, historical validation, treatments and links read today from `ScryfallCard`: `id`, Oracle key, `set`, `collector_number`, `layout`, `rarity`, `frame`, `frame_effects`, `promo_types`, `variation`, `variation_of`, `finishes`, `released_at`, `oversized`, `tcgplayer_id`, `tcgplayer_etched_id`, and the image stamps (D4). The reader fills `set_id` from the set descriptor's `scryfallSetID`. It sets `lang` to `en`, `digital` to false and `games` to `["paper"]`, because only such rows are in the catalog. `cardmarket_id` is not stored: no Magic app path reads it.
  - `supplement:printing-families` and `supplement:migrations` (kind `supplement`): the footer families now bundled as `printing-families.json`, so they update with the catalog; and Scryfall card migrations affecting any ID the catalog ever published (see [Removed and merged printings](#removed-and-merged-printings)).
- **Not in shards:** prices and Scryfall's purchase links. Every app path that reads prices from a `ScryfallCard` gets them from the price store instead (PR 4.6). Links are built from the TCGplayer IDs (D7).
- **Identity.** The canonical card ID (`cid`) **is the Scryfall card UUID**, which is already the collection row's provider ID. No ID mapping table is introduced.
- **Determinism.** Shards carry no prices or local build times. An unchanged set produces a byte-identical shard across rebuilds. The metadata shard records capture provenance, which can change on a price-only day. The classifier ignores that provenance when determining whether to publish.
- **Bundled compression (D1).** Digests and sizes in the manifest describe the decoded shard bytes. The bundle stores each shard as raw DEFLATE (RFC 1951), in a file named `<sha256>.json.deflate`. The Swift loader inflates it with the manifest's size as a hard limit and verifies the digest. CI inflates the bundled tree into a temporary directory and verifies the reconstructed site. Hosted shards are ordinary JSON and can use HTTP compression. The signed genesis contains 42.78 MiB of decoded shard data. The actual transfer size depends on compression and how many shards the client already has.
- **Bundled manifest.** The app bundle carries the **signed `approved` manifest envelope** of a published revision, not an unsigned `bundled`-status manifest. Yu-Gi-Oh! can anchor an unsigned seed because its hosted manifests carry `legacyV1AnchorSHA256`, a digest of its v1 full catalog. Magic has no v1 card catalog, so the only anchor a hosted update can name is the published envelope's digest. It must appear in the hosted manifest's `ancestors`: `canInstallFromAncestry` accepts a parent digest as a fresh-install anchor only when `parentRevision` is empty, and the manifest validator requires `ancestors[parentRevision]` to equal `parentManifestSHA256`. Revision 1 is published without an anchor (`--sharded-genesis`) and becomes the bundled revision. The loader verifies the envelope with `CatalogChannelWire.verifyManifestEnvelope` against the pinned Magic key and passes its `manifestEnvelopeSHA256` as `bundledAnchorSHA256`. That verifier rejects a manifest whose `capturedAt` is more than 5 minutes after `now`, and its `now` is not optional, unlike `verifyUnsignedManifest`. So the seed loader passes `now: .distantFuture`: a bundled, already-published revision must load on a device whose clock is behind.

## Removed and merged printings

Scryfall publishes [card migrations](https://scryfall.com/docs/api/migrations): `merge` (an old ID is replaced by a new one) and `delete` (an ID is discarded without replacement). Recent entries are mostly non-English printings, which are out of scope, but the catalog must handle both:

- The builder reads `/migrations` and retains published-ID migration history and required merge-chain links. An explicitly approved removal without a migration keeps its ID in the supplement so a future feed can supply the missing migration.
- A collection row is **never rewritten** by a catalog update. For a `merge`, the app resolves the old ID through the migration to the new printing for display and pricing, and the row keeps its stored ID. Any change of stored identity would be a separate, user-visible repair with its own design.
- For a `delete`, or any row whose ID is absent from the catalog (for example a pre-Stage-4 import of an out-of-scope printing), the row keeps displaying from its own stored fields (name, set, number, finish, image and thumbnail URLs), is still priced by ID online, and is counted in a diagnostic. `ResolvedMagicCardCache` cannot help here: it is keyed by lookup URL, holds 512 purgeable entries, and is never read for saved rows.
- Parity against the previous revision treats a printing that disappeared without a migration as a failure unless it is allowlisted with a reason.

## PR sequence

Each PR leaves `main` releasable, keeps `legacy-live` as the production default until PR 4.10, and changes no production DNS, hosting workflow or `.xcconfig` production default before then.

### PR 4.0 · Gate tooling first

- **Capture script.** Add `scripts/capture_magic_source.py`:
  - Downloads Scryfall `/sets`, `/migrations` and the `default-cards` bulk file through the bulk metadata endpoint, with the host and size checks in `ScryfallBulkDataMetadata.validated`.
  - Sends an accurate `User-Agent` and an `Accept` header, which Scryfall requires on every API request.
  - Records SHA-256 hashes and `updated_at` in a receipt.
  - Writes to a caller-supplied directory: the SSD locally, a workflow artifact in CI, never the repository.
- **Key ID.** Correct the key handling runbook to the `magic-production-YYYY-MM-DD-01` form (P3) before the owner provisions the key.
- **Parity in CI.** Add Magic to the `compare` list in `catalog-coverage-tests.yml`, run on a small checked-in fixture on every PR. The full capture runs in the publish workflow. Extend the reader so it can compare a v2 tree against Scryfall input, not only Scryfall against Scryfall. A v2 tree holds less than a Scryfall capture, so the v2-to-Scryfall comparison uses a fixed projection:
  - sets by Scryfall set ID and code, with the descriptor fields in `meta`, not raw `/sets` objects;
  - printings by ID, set, number and Oracle key, with their finishes;
  - `tcgplayer_id` and `tcgplayer_etched_id`;
  - `cardmarket_id` and filled price lanes are skipped, because the v2 tree has none by design.

  The existing Scryfall-to-Scryfall comparison is unchanged.
- **Collection safety.**
  - Extend `CollectionPrintingBaselineTests` with a Magic fixture. It is a pinned list of Scryfall IDs covering:
    - every finish, every `routingKind`, multi-face, reversible, variations and etched printings;
    - five-character set codes and `★` collector numbers;
    - historical-index printings and legacy "Normal" imports.
  - Add the Stage 4 upgrade test. Open a saved collection store built on the current pre-Stage-4 schema (the app has no public App Store release; owner is the sole user), containing Magic rows (including rows whose ID is absent from the catalog) plus rows for every other game. Run the new build and assert:
    - no row is lost, orphaned or re-identified;
    - treatments and variants are unchanged.
- **Tests:** `python3 -m unittest discover -s scripts/tests -p test_catalog_parity.py` and the new capture tests; `xcodebuild … -only-testing:TradingCardScannerTests/CollectionPrintingBaselineTests`.
- **Exit:** Magic parity runs green on the fixture in CI; the upgrade test passes against the current release's store.

### PR 4.1 · Builder: `scripts/build_magic_catalog.py`

- Stream the gzip JSONL line by line, as `catalog_parity.magic` does; never load the whole file.
- **Do not port `MagicCatalogPolicy` to Python.** Take the set descriptors, including eligibility and `routingKind`, from the Swift `magic-catalog-publisher`. Its builder drops every set the policy does not admit (`makeDescriptor` returns nil, and routing children with no parent are excluded). So add an all-paper-sets mode to `MagicCatalogBuilder` that also emits a descriptor, with routing, scan and Browse off, for every non-digital set the policy drops (D3). The policy still decides every flag; the Python builder only adds printings to those sets. A build fails on a printing whose set has no descriptor.
- Emit the v2 tree through `catalog_sharding.build_manifest_payload` and `build_pointer_payload`. Add `validate_magic_v2_assembled` and `load_and_reassemble_magic_v2`, mirroring `yugioh_catalog_v2.py`.
- Build-time checks:
  - Every rebuilt image URL, top level and per face, equals its bulk value (D4).
  - The builder rejects unknown `object` values and missing required keys.
- Emit a build report: per-set counts, excluded rows by reason, and printings with no marketplace ID.
- **Tests:**
  - A determinism test: build twice and require byte-identical output.
  - A round trip: build, reassemble, then `catalog_parity.py` (PR 4.0 projection) against the Scryfall input with zero unexplained differences.
  - The all-paper-sets mode leaves every policy-admitted descriptor byte-identical to the current publisher output.
  - The `meta` tile hints rebuild to the same URLs as the set shard's rows.
  - Fixtures for multi-face and reversible cards (including faces with different image stamps), variations, etched printings, tokens, art cards, a policy-excluded set (for example a minigame set) and a parentless token set, five-character set codes, non-alphanumeric collector numbers, printings without images, and a merge and a delete migration.
- **Exit:** a full build from a fresh capture passes strict validation, parity and the image check. Record its size and the size of the `cards` shard in this document.

### PR 4.2 · First Magic reconciliation ledger

- Follow the runbook's proposed first pass. Write a ledger with `catalog_exceptions.row()`, using these reason codes:
  - no marketplace ID;
  - marketplace product disagrees on name, set or number;
  - etched finish without an etched product;
  - set name with no marketplace group;
  - out of scope (recorded, not counted).
- Choose rules by root cause.
- **Exit:** the ledger is checked in with counts, and every open row has a disposition or is explicitly deferred. Scryfall prices are keyed by Scryfall ID and do not depend on these mappings. The ledger blocks the cutover (PR 4.10). Its "marketplace product disagrees" rows identify the exact Scryfall printing and TCGplayer product pair that vendor fallback skips (D9).

### PR 4.3 · Swift reader

- Add `MagicCatalogV2` in `Games/Magic/`, modeled on the Yu-Gi-Oh! lazy reader (PR 3.4):
  - Read `meta` and `cards` at load.
  - Load a `set:<code>` shard on first access and verify it against the manifest.
  - Keep a bounded set of decoded set shards. Start at 16 and tune on device.
- Produce `ScryfallCard` values with `prices` and `purchaseURIs` left empty, `imageURIs` (top level and per face) rebuilt per D4, and `set_id`, `lang`, `digital` and `games` filled as described in [Data format](#data-format). Then `catalogVariants`, `magicTreatmentEvidence`, display labels, printing families and the historical validators work unchanged.
- **Tests:**
  - A parity test decodes the same fixture twice: as live `ScryfallCard` JSON and as v2 shards. For every fixture printing it asserts identical:
    - `catalogVariants`, treatments and treatment display labels;
    - `tcgplayerID` and etched IDs, and the TCGplayer link each one builds;
    - image URLs, including the reverse face used by printing-family choices;
    - printing-family membership;
    - the result of `MagicCatalogAdapter.validHistoricalCard` for pre-2014 printings.
  - Run the existing `MagicTreatmentTests`, `MagicTreatmentSnapshotTests` and `MagicHistoricalIndexTests` unchanged.
- **Exit:** the parity test passes on a full-build sample of at least one shard per set type.

### PR 4.4 · Bundled seed

- Yu-Gi-Oh!'s seed is generated at build time from its 34 MB v1 seed, kept in the repository. Magic's input is an 81 MB bulk file that will not be committed, so commit the v2 tree itself (≈ 7.4 MB compressed, see [Data format](#data-format)) and its capture receipt.
- **Ancestry.** A fresh install accepts a hosted update only if it can trace the update back to its bundled anchor. So each release bundles the **signed `approved` manifest envelope of a published revision**: publish first (PR 4.9), then bundle that exact revision. The loader verifies it with `verifyManifestEnvelope`, the pinned Magic key and `now: .distantFuture` (see [Data format](#data-format)), and uses its envelope digest as `bundledAnchorSHA256`. Every later hosted revision lists that digest in `ancestors` (see [Data format](#data-format)), with no change to `canInstallFromAncestry`. `r2_catalog_publish.py --sharded-bundled-anchor` verifies this before upload.
- **Before PR 4.9 exists**, flagged builds may bundle an unsigned `bundled`-status candidate. Such a build cannot accept any hosted update, because no hosted manifest can name that candidate's digest. It is for local testing only and never ships.
- The loader inflates each shard (see [Data format](#data-format)) and verifies it against the bundled manifest before use, as in PR 3.6.
- CI checks the committed tree in three steps. A Swift test verifies the envelope's signature against the pinned key. A script inflates the shards into a temporary directory and runs `catalog_sharding.verify_sharded_tree` on that copy; the script has no signature check of its own, so it is called with `allow_unverified_envelope_structure=True`. Parity then runs against the fixture. Scryfall replaces bulk files every 12–24 hours, so a byte-for-byte rebuild from the original capture is checked by the PR author from the retained capture and recorded in the PR, not in CI.
- Keep the existing bundled v1 set seed until Stage 5, so `legacy-live` keeps working.
- **Measure:**
  - paired `ReleaseLocal` builds with and without the seed, comparing logical app bytes against the 5% budget;
  - cold launch to Portfolio, using the Stage 3.6 method.
- **Exit:** bundle growth ≤ 5%, no cold-launch regression, and the seed passes strict verification and parity.

### PR 4.5 · Channel wiring and rollout modes

- Add `MagicCatalogV2Bootstrap`, mirroring `YuGiOhCatalogV2Bootstrap`:
  - `CatalogReleaseChannel` and `CatalogShardStore` (backup-excluded Application Support, staging, corrupt-shard repair, pin-safe GC);
  - `CollectionAuthorizedActivationSource.accept` as the single generation switch.
- Repoint the existing modes (D8):
  - `remote-validation-only` becomes local shadow. The local catalog loads and answers in the background, live Scryfall stays authoritative, and every disagreement is recorded by surface (see Mismatch recording below).
  - `remote-authority` becomes local authority. The local catalog answers; live Scryfall is used only for prices and images.
  - `legacy-live` is unchanged.
  - In local shadow, `magicSets()` no longer calls `fetchSupportedSets` and `fetchChildSets`. It compares the local set directory with the live one Browse has already loaded.
- Same-revision retry reconciles a pending activation, and the ETag advances only after acknowledgement, as in PR 3.3.
- **Mismatch recording.** `recordLegacyParity` keeps one overwritten mismatch per set-directory surface today. Replace it with per-surface counts plus a bounded list of recent examples. Add surfaces for card pages, search and scan resolution next to scanner, Browse and routing. PR 4.10 exports these counts.
- **Tests:** activation, anti-rollback, skipped revision, interrupted activation, corrupt shard repair and low disk space. Port them from `Stage3YuGiOhDeliveryDrillTests` into a `Stage4MagicDeliveryDrillTests` class. Add a fresh-install test in which the bundled signed revision accepts the next hosted revision, a test that the seed loads with the device clock set a day before its `capturedAt`, and a test that shadow mode makes no extra live requests.
- **Exit:** all drills pass on the simulator. Shadow mode records zero mismatches on the full-build fixture.

### PR 4.6 · Pricing through the shared system

This PR comes before Browse and scan switch to the local catalog. Local printings carry no embedded prices, so without it every Magic price path would silently report "no price".

- **Price reads.** `CardPricing.price(for: .magic(card), …)`, `CardPricing.highestPublishedUSDPrice(for: .magic(card))` and `ScryfallPrices.amount` read `ScryfallCard.prices` from the live response today.
  - Inventory every Magic call site: Browse pages and sort, card detail, scan result, Price Check, portfolio and collection refresh, and `ScannerSettingsView` diagnostics.
  - Route each one through the shared price store.
  - A local card without a stored quote is "not checked yet", never "no USD price".
- **Batching.** Collection refresh already batches through `/cards/collection` (75 IDs per request) and matches by ID. What remains:
  - Decode `not_found` in `ScryfallCollectionResponse`. IDs in it follow [Removed and merged printings](#removed-and-merged-printings) instead of a plain failure.
  - In `fetchBatch`, treat a returned ID that was not requested as an identity failure for the whole batch, not something to ignore.
  - Browse sort-by-price (`sortPriceGroup`) fetches the visible range through `/cards/collection` instead of one `details(for:)` request per card.
  - A single price check (`MagicPriceAdapter`) stays one request per card.
  - `ScryfallRequestPacer` already spaces `/cards/collection` at 600 ms.
- **Freshness.**
  - Scryfall updates prices once a day. Add a per-game minimum interval to automatic refresh (today 8 h for every game) and set Magic's to 24 h. Browse's existing 6 h retry for a missing price and 24 h recheck for a priced one stay.
  - Failures never overwrite a price.
  - The cache key does not include the catalog generation.
- **Volume.** Browse never fetches prices for a whole large set at once. The largest set has 5,736 printings, about 77 requests and 46 seconds. Sort-by-price orders by stored quotes and fills the visible range first, as the existing `SortPriceSlot` path does for other games.
- **Etched.** Etched quotes come from `usd_etched`, and only for printings whose finishes include etched.
- **Purchase links** follow D7. Refresh rewrites `CollectedCard.tcgplayerURL` from `TCGplayerLinkBuilder` on every Magic row. A local card has no Scryfall purchase link, so a row whose saved link came from that fallback must not be cleared when the new value is empty.
- **Vendor fallback** follows D9. Its lookup handle and the saved `CollectedCard.tcgplayerProductID` both come from the catalog's TCGplayer IDs. Changes to an existing printing's IDs are review-class (PR 4.9), and vendor lookups skip IDs the PR 4.2 ledger marks as disagreeing. A newly added printing's IDs are used as Scryfall supplies them until the next ledger pass (D5).
- **Tests:**
  - result matching with a `not_found` gap in the middle of a batch;
  - an unrequested returned ID;
  - Browse sort-by-price on a large set makes at most ⌈visible/75⌉ requests;
  - an outage drill (HTTP 429, 5xx and timeout keep dated prices; a 429 triggers the pacer lockout);
  - no automatic Magic refetch within 24 hours, while other games keep 8 hours;
  - portfolio continuity across a catalog revision with no price change;
  - a refresh from a local card never clears a saved purchase link;
  - vendor lookups skip a ledger-flagged TCGplayer ID, and are otherwise unchanged;
  - all existing Magic pricing tests pass in `legacy-live`.
- **Exit:** a full refresh of the fixture collection makes at most ⌈N/75⌉ price requests, plus retries.

### PR 4.7 · Browse on the local catalog

- In local authority:
  - `magicSets()` returns the Browse-eligible sets from the `meta` shard.
  - Set pages come from `set:<code>` shards, paginated locally.
  - Search covers name (including face names), set and collector number. It uses the `cards` shard and opens only the sets that hold matches.
- **Order.** The live query sorts by release date descending, and Scryfall documents no tie order within a set. Define an explicit local order: release date descending, then collector number in natural order, then Scryfall ID. Parity tests compare set membership exactly and check the documented order, not Scryfall's tie order.
- **Set artwork.** Every visible tile in `BrowseView` and `CatalogSetTile` calls `artwork(for:)`. Opening a set shard for each one would churn the bounded shard cache while the grid scrolls. Instead, `magicSets()` fills each set's `artworkFallbackURLs` from the tile hints in `meta`: `art_crop` and card image URLs rebuilt per D4. `artwork(for:)` already returns those without any request, so `loadMagicSetArtwork` and its live `/cards/search` never run in this mode. The builder picks the hints as the first three printings with images in the local order. The images still load from Scryfall and fall back to the placeholder offline.
- Offline Browse no longer depends on cached live pages in this mode. The page cache stays for `legacy-live`.
- **Tests:**
  - membership parity between live and local for fixture sets;
  - offline Browse with no prior network;
  - scrolling the full set list in local authority makes no `/cards/search` requests and opens no set shard;
  - search for multi-face and reversible names;
  - One Piece, Pokémon and Yu-Gi-Oh! Browse tests unaffected.

### PR 4.8 · Scan on the local catalog

- `MagicCatalogAdapter.resolution(setCode:collectorNumber:language:)` resolves from the local index in local authority.
- Ambiguous footers use the `supplement:printing-families` shard, and their member cards come from local shards instead of live fetches.
- **Historical scans (`historical-live`)**, the production path for pre-modern frames, move to the local catalog in local authority. The switch goes inside `liveHistoricalFamily`, which all three callers use: lookup, the post-choice `resolve`, and `currentHistoricalPrinting` in both `validateAcquisition` overloads. Changing only `resolve` would leave saving a historical card dependent on a live search.
  - The printing list comes from the `cards` shard: an exact match of the normalized OCR title (`MagicHistoricalTitleVocabulary`) against card or face names. That gives the Oracle cards, then their set shards, filtered as the live query is (`lang:en`, `game:paper`, released before 2014-07-18).
  - The same `supportedHistoricalLayouts`, `oversized` and `validHistoricalCard` rules apply.
  - After the user chooses, the local row is used instead of a second `fetchCard(id:)` request, and its price comes from the price store (PR 4.6).
  - The live search's 8-second deadline, 10-page cap and 1,750-result cap stop applying in this mode.
- **Scan identifier generation.** Every Magic scan identifier is stamped with the constant `MagicCatalogAdapter.providerGeneration` (`magic-provider-v1`): `MagicHistoricalLiveEvidence.identifier()`, the historical index identifier, and `generation` itself. `prepareLookupIdentifier` and `CardCatalog.lookupOutcome` reject any identifier whose generation differs from the adapter's. If local authority gives the adapter the v2 catalog generation, the stamping sites must use that same value. Otherwise every scan fails as `staleCatalog`. Choose one rule in this PR, and test a scan that spans a catalog activation.
- The `historical` pilot path (`MagicHistoricalIndex`, `hydrateHistorical`) is off in production and stays as it is; it is not part of Stage 4. The PR 4.0 baseline still asserts that every historical-index printing exists in the local catalog.
- `ResolvedMagicCardCache` is not used in local authority. It stays, unchanged, for `legacy-live` until Stage 5.
- **Tests:**
  - The existing Magic recognition tests run in both modes: `MagicRecognitionProfileTests`, `MagicPhysicalObjectTests`, `MagicContentKindTests` and `MagicTokenPairingSessionTests`.
  - Offline scans of a modern footer, a token, an art card and a `historical-live` card.
  - For a fixture of titles (including split, flip, transform and leveler cards, and titles with quotes), the local historical family equals the live `historicalPrintings(title:)` result after the existing filters.
  - Saving a `historical-live` choice offline succeeds, which exercises `validateAcquisition`.
  - `build_magic_printing_families.py --check` replays against the local catalog.

### PR 4.9 · Publish workflow

The [Magic workflow](../../.github/workflows/magic-catalog.yml) captures Scryfall, builds Swift set descriptors and a candidate, checks same-capture parity and size limits, then applies D5 to differences against the authenticated live revision. The bulk-reuse optimization was dropped because Scryfall normally refreshes bulk data daily. The `none` class handles captures whose changes would have no effect in the app.

The R2 publisher verifies the exact manifest and shard list before advancing `magic/v2/current.json`. It writes new immutable objects first and makes the final pointer write conditional on the predecessor, or on an empty namespace for genesis. The workflow has no Firebase backup. A staging publish that a simulator build can follow, live no-change behavior, compression, and conditional writes remain rollout evidence to collect.

#### Owner cutover steps (P2, Magic v2)

1. Complete the [Stage 2 DNS cutover](r2-price-v2-client.md#release-distribution-dns-cutover-and-abort-sequence) and satisfy the Stage 4 entry gates before enabling publication. Apply the checked-in [Cloudflare cache rules](../../Config/Cloudflare/catalog-cache-rules.json) to staging and production. Confirm the R2 production bucket and cache credentials are scoped to the intended environments.
2. Use the existing publication job. Yu-Gi-Oh! revision 1 verified the
   shared bucket's conditional create path for a first sharded publication.
   The Magic genesis also uses conditional create. Later Magic updates
   use the publisher's ETag and predecessor checks.
3. After the workflow lands on `main` and the entry gates pass, set the
   repository variable `MAGIC_V2_PUBLISHING=enabled`. Dispatch the
   [Magic workflow](../../.github/workflows/magic-catalog.yml) with
   `publish_v2_genesis` and approve it in `magic-catalog-production`.
4. Confirm origin and canonical cache verification for revision 1. It must
   match the signed app bundle before any build containing that seed ships.
   Compare identity and compressed transfer sizes on an actual published
   Magic shard from the verified manifest. Once genesis is live, scheduled
   auto changes publish without approval. Review-class changes require
   `publish_v2` and owner review.
5. To stop future Magic v2 jobs, unset the variable. Cancel any already-running
   v2 job separately.

### PR 4.10 · Shadow period, cutover and acceptance

For the current implementation stage, use automated parity and regression
evidence. The manual device steps below remain available for a future
rollout decision.

1. **Automated shadow comparison.** A CI job resolves every printing in the same-day capture through the local reader: set directory, Browse membership, scan resolution by set and collector number, and routing kind. It compares the results with what the `legacy-live` code derives from the same Scryfall rows. This is the full-coverage evidence and needs no live API traffic.
2. **Device shadow period.** Run local shadow on internal and TestFlight builds for an agreed period, proposed at 7 days.
   - Mismatches stay on the device, and no analytics SDK is linked.
   - So this PR adds the per-surface counts from PR 4.5, redacted, to the existing diagnostics export in Scanner settings.
   - After PR 4.5, shadow mode compares against live answers the app already fetched, so it adds no network requests.
3. Fix or allowlist every mismatch class, with a root cause.
4. Run the physical-device acceptance protocol from the [parent plan](offline-catalog-delivery-plan.md#stage-3-physical-device-acceptance-owner-decision-november-30), with Magic Browse, search, card detail and scan added to the ten-loop workload. Then run the offline and pending-update drill against a staging Magic revision.
5. With owner approval, switch production configuration to local authority.
6. Record evidence in an `offline-catalog-delivery-stage-4-evidence.md` and a dated `progress.md` entry.

`legacy-live` code, the v1 set-descriptor release path, the live Browse page cache and `ResolvedMagicCardCache` are removed in Stage 5, after old builds age out.

## Gates

| Gate | Required evidence |
| --- | --- |
| Full-catalog parity | `catalog_parity.py magic` (PR 4.0 projection) against Scryfall's `/sets` and `default-cards` from the same day: no lost sets or printings, no changed IDs, finish and marketplace-mapping coverage equal, every difference allowlisted with a reason. |
| Coverage equal or better than `legacy-live` | Every set and printing Browse and scan reach live today is reachable locally (automated and device shadow mismatches resolved). |
| Collection safety | Magic baseline IDs all resolve; the upgrade test passes; no row lost, orphaned, re-identified or rewritten; rows with merged, deleted or absent IDs still display and price online. |
| Existing Magic tests | Recognition, treatment, historical index, activation, bootstrap and pricing test classes pass in `legacy-live` and local authority. |
| Failure drills | Fresh offline install; upgrade; corrupted download; interrupted activation; low disk space; Scryfall unavailable (429, 5xx, timeout); R2 unavailable. Browse and scan keep working and the previous verified catalog stays active. |
| Budgets | Bundle growth ≤ 5%; replaceable catalog and price data < 300 MB across all games, including peak during a Magic update; no cold-launch regression. |
| Device | Physical-device protocol passed on the lowest-RAM supported iPhone available, or the coverage gap explicitly accepted by the owner. |

Simulator results are labelled as such. None of these gates is claimed from source inspection or simulator-only evidence.

## Risks

| Risk | Mitigation |
| --- | --- |
| Memory: 108k printings is about 2.3 times Yu-Gi-Oh!'s count | Lazy per-set shards, a bounded decoded-set cache, and a name index of Oracle cards rather than printings. Measure in PR 4.3 and on device in PR 4.10. |
| Local cards silently unpriced | PR 4.6 reroutes every Magic price read before Browse or scan switch. A missing stored quote reads "not checked yet". |
| Treatment or variant drift between live JSON and shard rows | The PR 4.3 parity test compares derived behavior (variants, treatments, families, image URLs), not only raw fields. |
| Scryfall changes image URL shape | The builder rebuilds and compares every image URL and fails the publish on a difference. The previous catalog stays live. |
| Scryfall bulk shape changes | The builder rejects unknown `object` values and missing required keys, then fails the publish. The previous catalog stays live. |
| Daily churn | Content-addressed shards mean only changed sets download; price-only days publish nothing. |
| Scryfall rate limits or blocking | The existing pacer, the 30 s lockout after a 429, batched requests, no refetch within 24 h, and no whole-set price sweeps. |
| Scryfall data rules | Owner review in P5 before PR 4.5. |
| A bad or changed TCGplayer ID in a shard changes a vendor fallback quote or a saved product ID | D9: ID changes on existing printings need review, and ledger-flagged IDs are skipped by the vendor fallback. |
| Wrong signing key ID or unanchored seed blocks every update | P3 fixes the key ID form before provisioning; PR 4.4 bundles the signed published envelope and PR 4.5 tests that a fresh install accepts the next hosted revision. |
| Stage 3 slips | PRs 4.0–4.4 have no dependency on the Stage 3 exit and can merge behind flags. |

## Out of scope

- Moving Magic prices to TCGCSV or any provider other than Scryfall.
- Non-English printings.
- Online Scryfall query-syntax search.
- Rewriting a collection row's stored Scryfall ID after a Scryfall merge.
- A Magic catalog price authority (D9).
- Deleting `legacy-live` and related code (Stage 5).
- Moving the `historical` pilot path (`MagicHistoricalIndex`, off in production) onto the local catalog.
- Republishing Scryfall prices through the R2 price feed.

## Verification log

Checked on 2026-12-03. A third pass the same day found four more problems, all confirmed and corrected: the seed's clock check, set-tile artwork churning the shard cache, the scan identifier generation and save-time validation for historical scans, and review classes for printing families and new TCGplayer IDs. A second review the same day reported eleven errors in the first draft. All eleven were confirmed against the source and are corrected above. They were: the key ID form, the unsigned seed anchor and the compressed-tree check, the set-descriptor scope, the descriptor-only classifier, live historical scanning and the cache claim, the vendor fallback's use of TCGplayer IDs, the v1-only publish tools, the purchase-link recommendation, the parity projection, set artwork and per-face images, and the batching and shadow-mode baseline.

| Claim | How it was checked |
| --- | --- |
| Rollout modes, production `legacy-live`, Pokémon key pin | `MagicCatalogRollout.swift`, `Config/MagicCatalogProduction.xcconfig` |
| Live Browse query parameters and per-cursor page cache | `BrowseRequestBuilder.scryfallSearchURL`, `CatalogCacheStore.cardPageKey(for:cursor:)` call in `BrowseCatalog.swift` |
| Printing families are bundled; members fetched live | `MagicPrintingFamily` in `MagicCatalogRegistry.swift`; `MagicCatalogAdapter.modernPrintingChoices` |
| Refresh already batches 75 Magic IDs per `/cards/collection` request; `not_found` not decoded; unrequested IDs ignored; single price check and Browse sort fetch one card | `PriceRefreshController.catalogRequestBatches`, `fetchBatch`, `classifyMagicBatchResponse`; `ScryfallCollectionResponse` in `TCGdexService.swift`; `MagicPriceAdapter.swift`; `BrowseCatalog.sortPriceGroup` |
| Automatic refresh every 8 h for all games; Browse 6 h / 24 h | `PriceRefreshController.automaticRefreshInterval`; `BrowseCatalog.swift` price recheck intervals |
| Vendor fallback looks up by Scryfall's TCGplayer IDs, and refresh saves the ID to the row; no Magic price authority | `CardPricing.tcgplayerProductID` in `PriceProvider.swift`; `PriceFallbackQuoteResolver.directLookups` and `exactPhysicalProductID`; `CollectedCard` catalog metadata update; no Magic `GameCatalogPriceAuthority` construction found |
| TCGplayer links built from product ID first; Scryfall link accepted only as a `tcgplayer.com/product` page; refresh rewrites the saved link | `TCGplayerLinkBuilder` and `providerURL` in `TCGplayerLink.swift`; `ResolvedCatalogCard.updatesProviderPurchaseURL`; `CollectedCard.swift` metadata update |
| Production pre-modern scans use `historical-live` (live exact-name search); `MagicHistoricalIndex` pilot off by default | `CardScanner.swift` (`MagicHistoricalLiveOCR`), `MagicCatalogAdapter.historicalEnabled`, `liveHistoricalFamily`, `ScryfallService.historicalPrintings` |
| `ResolvedMagicCardCache` is URL-keyed, 512 entries, purgeable, scoped to modern footer lookups | `ResolvedMagicCardCache` and `resolution(setCode:collectorNumber:language:contentKind:)` in `MagicCatalogAdapter.swift` |
| Set tiles run a live `/cards/search` per set, preferring `art_crop` | `BrowseCatalog.artwork(for:)` and `loadMagicSetArtwork` |
| Shadow mode makes two extra `/sets` requests and keeps one mismatch per surface | `BrowseCatalog.magicSets`; `MagicCatalogCoordinator.recordLegacyParity` |
| v2 production key IDs must start with `<game>-production-`; the runbook says `magic-catalog-production-`; the v1 Magic verifier has no prefix rule | `CatalogChannelWire.swift` (`expectedPrefix`), `catalog_sharding.py` (`prefix`), key handling runbook, `MagicCatalogSignatureVerifier.swift` |
| An unsigned `bundled` manifest's digest cannot anchor hosted Magic updates; Yu-Gi-Oh! anchors through `legacyV1AnchorSHA256`; manifest checks have no expiry | `CatalogChannelWire.verifyUnsignedManifest`, `verifyManifestEnvelope`, `canInstallFromAncestry`; `YuGiOhCatalogV2Bootstrap`; `validateManifestPayload` checks only that `capturedAt` is at most 5 minutes after `now`, which `verifyManifestEnvelope` always supplies; the pointer has the same check on `publishedAt` |
| `verify_sharded_tree` reads shard files as they are and has no signature check | `catalog_sharding.verify_sharded_tree` |
| The Swift publisher drops sets the policy does not admit; the bundled seed has 910 descriptors (353 Browse+scan, 309 Browse only, 209 token, 38 art card, 1 other); all-off descriptors pass validation | `MagicCatalogBuilder.makeDescriptor`, `MagicCatalogPolicy`, `MagicCatalogReleaseValidator`; count of `TradingCardScanner/MagicCatalogSeed/catalog.json` |
| The v1 classifier compares descriptors only; `none` skips and `contentOnly` auto-publishes | `MagicCatalogChangeClassifier`; classification step in `magic-catalog.yml` |
| No v2 catalog path in `r2_catalog_publish.py`, `firebase.json` or Magic preflight budgets | `PRIMARY_CATALOG_NAMESPACES` in `r2_catalog_publish.py`; `firebase.json` headers; `BUDGET_SOURCES` in `catalog_release_preflight.py` |
| `catalog_parity.magic` compares raw sets, `cardmarket_id` and filled price lanes | `catalog_parity.py` (`magic`) |
| Pacer spacing and 429 lockout | `ScryfallRequestPacer.swift` |
| Scryfall ID is the collection provider ID | `LegacyResolvedCard.providerID` |
| Magic v2 limits exist | `DEFAULT_LIMITS_BY_GAME["magic"]` in `catalog_sharding.py` |
| Magic parity not in CI | `compare` calls in `.github/workflows/catalog-coverage-tests.yml` |
| No analytics SDK; diagnostics export exists | No analytics or crash SDK imports found in `TradingCardScanner/`; `diagnosticsSection` and `JSONExportDocument` in `ScannerSettingsView.swift` |
| No Magic release hosted | Key handling runbook (pointer 404, 2026-10-25) and the Stage 1 origin inventory (2026-11-26) |
| Size and data edge counts | Streaming measurement of the 2026-11-11 capture; local scripts, not committed |
| `/cards/collection`: POST, max 75 identifiers, `id` supported, `not_found` list, positions shift, 2/s | Scryfall `/docs/api/cards/collection` and `/docs/api/rate-limits`, read 2026-12-03 |
| 429 gives a 30 s limit; prices update once a day; bulk collected every 12–24 h; bulk prices stale after 24 h; Default Cards 77.6 MB | Scryfall `/docs/api/rate-limits` and `/docs/api/bulk-data`, read 2026-12-03 |
| Image URLs carry a version query; images change with `image_status`; derivation not documented | Scryfall `/docs/api/images` and the `/cards/collection` example response |
| Migrations: `merge` and `delete`, old and new IDs | Scryfall `/docs/api/migrations` |
| Data rules: no paywall, no simple republishing, value added, image handling; required `User-Agent` and `Accept` | Scryfall `/docs/api`, "Use of Scryfall Data and Images" and "Required Headers" |
| **Not verified:** R2 serves shard objects compressed; ≈ 36 MB first sync if not | To be recorded in PR 4.9 |
| Apple's `COMPRESSION_ZLIB` decodes raw DEFLATE (Python `wbits=-15`) and rejects zlib-wrapped data (`wbits=15`) | Round trip through `compression_decode_buffer` in `/usr/lib/libcompression.dylib` on macOS, 2026-12-03; PR 4.4 keeps a round-trip test in the app tests |
| Every Browse set tile calls `artwork(for:)`; `artworkFallbackURLs` short-circuits it | `BrowseView.swift`, `CatalogSetTile.swift`, `BrowseCatalog.artwork(for:)` |
| Magic scan identifiers are stamped with the constant `providerGeneration`, and a mismatch is `staleCatalog`; `validateAcquisition` reaches `liveHistoricalFamily` | `MagicHistoricalRecognition.swift`, `MagicCatalogAdapter.prepareLookupIdentifier`, `CardCatalog.lookupOutcome`, `MagicCatalogAdapter.currentHistoricalPrinting` |
| **Not measured:** how many printings without a TCGplayer ID have a Scryfall link that is a `tcgplayer.com/product` page (the only links D7 can drop) | Measure on the PR 4.1 capture |
| The app's Scryfall requests send `User-Agent` and `Accept` | `BrowseCatalog.catalogRequest(_:scryfall:)` and `ScryfallService` in `TCGdexService.swift`. The agent string `TradingCardScanner/0.1 (iOS)` is static; whether it is "accurate to your usage context" (for example, carries the app version) is an owner call. |
