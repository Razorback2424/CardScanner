# Offline-first, outage-resilient catalog and price delivery

**Status** · current plan, updated 2026-11-30. Owner decision: the 400 MB peak is now an optimization objective, not an exit gate. The physical-device acceptance protocol below replaces the old numeric memory gate.
- **Stage 1:** Code merged ([#62](https://github.com/Razorback2424/CardScanner/pull/62), [#63](https://github.com/Razorback2424/CardScanner/pull/63), [#64](https://github.com/Razorback2424/CardScanner/pull/64)); Blaze-era origin inventory, rollback rehearsal, production price publish, and populated simulator memory measurements recorded in [`offline-catalog-delivery-stage-1.md`](offline-catalog-delivery-stage-1.md). Stage 1 simulator memory remains the provisional comparison baseline; the former `< 400 MB` exit gate was retired by the owner on 2026-11-30 in favor of measured device stability. Explicit build marker recheck fixes are tracked in PR #80 (merged) and PR #87.
- **Stage 2:** **Live on Cloudflare R2 (2026-12-06).** PR #122 (`081825ee`, merged as `9164c425`) activated production `v2` pricing and is installed on the owner's iPhone; all 8 Cloudflare cache rules are active, `catalog.scan-stash.com` serves from R2 with verified price/catalog/cache parity, and `FIREBASE_QUOTA_MODE=strict` is enabled for the 30-day Firebase rollback window (next phone-to-R2 price refresh will be observed when due). See [`r2-price-v2-client.md`](r2-price-v2-client.md).
- **Stage 3:** Yu-Gi-Oh! v2 revision 1 is live on the owner-approved shared R2 bucket. The iPhone acknowledged the signed release and the owner confirmed the collection reopened offline. On December 6 the owner skipped the remaining manual checks for the current single-user stage and directed implementation to continue. Production app activation remains disabled. [Revision 1 handoff](yugioh-v2-first-publication.md).

- **Completion:** the [completion plan](offline-catalog-delivery-completion.md) (2026-12-06) classifies every remaining requirement and sets the PR sequence and owner actions through Stage 5.

**Owner decisions recorded here:**
- Static hosting moves to Cloudflare R2. The pricing proxy's Functions, Firestore and App Check stay on Firebase. *Superseded 2026-12-22 for the proxy: it moves to a [Cloudflare Worker](../../pricing-proxy/README.md#cloudflare-worker); only App Check stays.*
- Magic becomes a full offline catalog, and Scryfall stays its price provider.
- Internal price delivery is unified, not providers.
- Legacy code is removed only after its replacement is proven.
- Revised Stage 3 v2 architecture (per-set shards, stable canonical card UUIDs, deterministic serialization, reuse of existing activation infrastructure, and Yu-Gi-Oh as initial pilot) is **approved** across PRs **3.1–3.9**.
- Approved performance and storage budgets: Stage 1 memory accepted provisionally as comparison baseline; **populated peak memory `< 400 MB`** is aspirational; the measurable device criteria below are required; **replaceable storage `< 300 MB`**; **bundle growth `<= 5%` per stage**; **no cold-launch regression**.

## Context

**Principle.** ScanStash is an app that works locally and receives updates from the internet. It is not an internet app with offline fallbacks.

**Constraints:**
- It must work at a card show with no reception.
- It must not undo the certification work already done (printing identities, finishes, marketplace mappings, pricing coverage).
- It must not turn into a month of regressions.

**Why we're doing this.** The five games each solved delivery independently:

| | Bundled in the app | Hosted updates | Prices |
|---|---|---|---|
| Pokémon | Signed release + plain checklists | **On** (pointer + snapshot) | TCGdex live → mirror; two separate caches |
| One Piece | Signed 33 MB envelope | **On** (the envelope is served as `current.json`) | Mirror |
| Lorcana | Plain JSON | **Off** (code exists, not wired) | Mirror |
| Yu-Gi-Oh | Plain 34 MB JSON (with seed prices) | **Off** (no keys or URL) | Mirror → seed |
| Magic | Set list only | **Off** (`legacy-live`, borrowed key, pins `*.web.app`) | Scryfall live |

**Two problems we're fixing:**

1. **Firebase 509.** Each deploy replaces the whole site. So `scripts/restore_catalog_hosting_site.sh` first downloads **every past revision of every game** from production, about 0.4 GB per run. `yugioh-catalog.yml` publishes prices 4× a day, and every publish triggers that restore. The publish also reads the One Piece and Yu-Gi-Oh `current.json` (up to 130 MB) just to work out the price scope.
2. **Prices disappearing.** Several things combine:
   - `TCGCSVPriceMirror.canServe` (`Services/TCGCSVProductPriceSource.swift`) hides quotes older than 7 days.
   - Snapshots live in purgeable `Caches/`.
   - Collection refresh for One Piece, Lorcana and Yu-Gi-Oh turns off the stale fallback.
   - The price-cache key includes `catalogGeneration`, so a catalog update throws away valid prices.

**Five stages.** Each one leaves `main` stable and releasable, and launch does not depend on finishing all five. Each stage is a set of small PRs, and nothing old is deleted until its replacement is proven.

## Rules that apply to every stage

- **Unify delivery, not providers.** One internal price system holds a store, a freshness model and an identity check. TCGdex (Pokémon) and Scryfall (Magic) stay. No game moves to TCGCSV for consistency's sake. No new bundled TCGCSV price snapshots ship while the commercial-licensing decision is open (Yu-Gi-Oh's existing seed prices stay as they are). The provider becomes a plug-in, so swapping in a licensed vendor later needs no infrastructure work.
- **Preserve identity.** No printing ID, finish certification, marketplace mapping or collection reference changes unintentionally. This is enforced by the parity tool below, not by spot checks.
- **Remove historical releases only with evidence.** First take an inventory of which revisions existing clients, Yu-Gi-Oh parent chains (up to 32), rollback and audit evidence need. Until then, keep everything.
- **Reuse what exists.**
  - `Services/SignedCatalogReleaseStore.swift`
  - `Services/SignedCatalogUpdateClient.swift`
  - `GameCatalogActivationSource` / `GameCatalogSnapshot` (`Games/Core/GameCatalogAdapter.swift`)
  - `scripts/catalog_release_preflight.py`
  - `scripts/catalog_exceptions.py`

  Game-specific logic that works stays game-specific.

## Gate for every PR: full-catalog parity and budgets

- **New `scripts/catalog_parity.py <game> --before A --after B`.** It compares whole catalogs, never samples, and fails on any unexplained difference in:
  - sets and printings, with no losses;
  - printing IDs, with no changes;
  - finish coverage;
  - marketplace mappings;
  - priced-product coverage.

  An allowlist of reviewed, expected differences is checked into the PR.

  | Comparison | State |
  | --- | --- |
  | Pokémon, Lorcana, One Piece (including the owner catalog), Yu-Gi-Oh catalogs (including Stage 3 `v2` sharded Yu-Gi-Oh layout) | Runs automatically on every PR against its base (`catalog-coverage-tests.yml`) |
  | Magic catalog | Fixture parity runs in `catalog-coverage-tests.yml`; full-capture source and automated shadow parity run in `magic-catalog.yml` |
  | Priced-product coverage from captured price feeds | Comparator active for feed contract verification |
- **Collection safety, in two layers:**
  - **Implemented:** `CollectionPrintingBaselineTests` pins every printing a collection can hold today (Yu-Gi-Oh 47,917, One Piece 4,153, Lorcana 3,576) and fails if any stops resolving. Pokémon and Magic store provider IDs that resolve live, so this layer doesn't cover them.
  - **Required before each catalog-format migration (Stages 3 and 4):** an upgrade test that opens a saved collection store built with the previous app version, with rows for every game, migrates it, and checks that no row is lost or orphaned. A representative store is enough. It does not need tens of thousands of rows, because the baseline layer already covers every ID.
- **Budgets, measured first in Stage 1 and then held.** Each is recorded per game and in total, and any regression must be approved explicitly:
  - app download and install size;
  - on-device catalog and price storage;
  - peak storage during an update;
  - cold-launch time;
  - peak memory.

  Measurements are taken on the simulator and labelled as such. Physical-device confirmation is required before exit/cutover.

  **Approved budget limits:**
  - app bundle growth `<= 5%` per stage (deferred bundled-seed replacement lands in PR 3.6);
  - replaceable catalog and price data `< 300 MB` (user-owned data is never evicted to meet an infrastructure budget);
  - no cold-launch regression from the Stage 1 baseline;
  - populated session peak memory `< 400 MB` is a non-blocking objective; pass the physical-device stability protocol below instead.
- **Failure drills (automated where possible):**
  - fresh offline install;
  - upgrade of an existing install;
  - corrupted download;
  - interrupted activation;
  - not enough disk space;
  - each price provider unavailable (HTTP 509 or timeout).

  Browse and scan must keep working, and the previous verified catalog stays active.

## Stage 1 status

Implemented in [#62](https://github.com/Razorback2424/CardScanner/pull/62), [#63](https://github.com/Razorback2424/CardScanner/pull/63), and [#64](https://github.com/Razorback2424/CardScanner/pull/64), with follow-up marker-recheck fixes in PR #80 and PR #87. Stage 1 simulator memory is recorded as the provisional comparison baseline (546 MB first-launch / 629.5 MB populated session / 491.9 MB later cold launch) with the former `< 400 MB` exit gate superseded by the 2026-11-30 physical-device protocol. See [`offline-catalog-delivery-stage-1.md`](offline-catalog-delivery-stage-1.md).

## Stage 2: move static hosting to R2 (same files, same URLs)

The host changes while the served catalog and price formats stay the same. Live R2 price publication, strict Firebase rollback readiness, four-endpoint build verification, and cross-host parity have recorded staging or simulator evidence. On 2026-12-03 the owner closed the operational observation window before its scheduled 168-hour endpoint. The [automated ledger](stage2-parallel-validation-ledger.md) preserves its measured results. The [cutover runbook](r2-price-v2-client.md) governs the remaining gates.

## Stage 3: shared catalog channel (`v2` sharded format), piloted with Yu-Gi-Oh

**Approved architecture & PR sequence (PR 3.1–3.9):**
- **Format (`scripts/catalog_sharding.py`, `scripts/yugioh_catalog_v2.py` — PR 3.1 merged in [#86](https://github.com/Razorback2424/CardScanner/pull/86)):**
  - Small Ed25519-signed **pointer** (`current.json`) naming `revision`, `generation`, `policyVersion`, and the digest/byte-size of a separate Ed25519-signed immutable **manifest** (`manifests/<sha256>.json`).
  - The manifest lists content-addressed **shards** (`shards/<sha256>.json`) partitioned by `meta`, `cards`, `set:<g>`, and `ref:<ref>`, using **stable canonical card UUIDs** (`cid`) rather than positional array indexes.
  - Deterministic canonical JSON serialization: sorted keys, **no build timestamps or synthetic build IDs inside shards** while preserving domain **pricing capture dates**, **membership timestamps**, and **certification evidence**. Unchanged data produces byte-identical shards across rebuilds.
  - Global invariants and strict `catalog_parity.py` checks enforce zero duplicate/dropped printings and round-trip preservation of finish certifications and market mappings.
- **Bounded ancestry & checkpoints:** Manifests carry bounded ancestry (`maximumAncestors = 2,048`) and checkpoint base digest metadata (accounting for base64url envelope overhead) so stale offline clients catching up across months can verify ancestry directly without fetching every intermediate catalog or letting pointers grow unbounded.
- **Channel, downloader, & shard store (PR 3.2+):**
  - Shared `CatalogChannelWire` + `CatalogShardStore` (backup-excluded `Application Support`, pre-staging free disk-space checks, resumable staging, active/reader/staging pin-safe GC) and `BoundedCatalogDownloader` extracted from `SignedCatalogUpdateClient` (with dedicated legacy transport regression tests).
  - **Corrupt local shard/manifest repair:** Integrity verification detects locally corrupted immutable manifests or shards and repairs them via verified redownload and atomic replacement instead of stranding updates.
  - **Activation acknowledgement & same-revision retry:** `CollectionAuthorizedActivationSource` installation must be explicitly acknowledged **before** advancing the conditional ETag; a same-revision retry reconciles pending collection authority activation rather than short-circuiting as a 304 no-op.
  - **Lazy/demand loading:** Preserves full ancestry, anti-rollback, and transition verification while eliminating whole-envelope decode residency to reduce peak memory without compromising reliability; `< 400 MB` remains an objective, not a release blocker.
- **PR sequence (PR 3.1–3.9):**
  1. **PR 3.1 (merged, #86):** Shared v2 sharding contract (`catalog_sharding.py`), Yu-Gi-Oh v2 builder/assembler (`yugioh_catalog_v2.py`), strict v2 parity reader (`catalog_parity.py`).
  2. **PR 3.2:** Swift shared wire (`CatalogChannelWire`), extracted `BoundedCatalogDownloader` + legacy transport regression tests, `CatalogShardStore` with corrupt-shard repair & reader-safe GC, local publisher v2 sign/verify, preflight budget wiring.
  3. **PR 3.3:** Shared `CatalogReleaseChannel` + activation acknowledgement / same-revision reconciliation + ETag-after-ack ordering.
  4. **PR 3.4 (merged, [#91](https://github.com/Razorback2424/CardScanner/pull/91)):** Yu-Gi-Oh v2 lazy catalog reader / adapter preserving full ancestry & transition checks + memory optimizations toward `< 400 MB`.
  5. **PR 3.5 (merged, [#93](https://github.com/Razorback2424/CardScanner/pull/93)):** Yu-Gi-Oh channel shadow/parallel validation wiring and interruption/corruption failure drills.
  6. **PR 3.6:** Switch Yu-Gi-Oh bundled seed to v2 sharded format (`YuGiOhCatalogSeed`) within `<= 5%` bundle growth budget.
  7. **PR 3.7:** Yu-Gi-Oh offline → authority cutover & collection migration upgrade test.
  8. **PR 3.8:** Channel rollout to Lorcana and One Piece (one PR each after pilot passes parity, drills, physical-device stability and the `< 300 MB` storage budget).
  9. **PR 3.9:** Channel rollout to Pokémon (including `finish-coverage.json`), Stage 3 budget & device sign-off.
- **Delivery:** Revision 1 uses the existing shared bucket and production DNS. The iPhone acceptance build opts in locally. Production app defaults stay disabled during implementation.

### PR 3.7 cutover preparation, December 3

- The ProfileLocal simulator suite passed 20 signed-channel and runtime parity tests at working tree base `008160be`. The collection upgrade drill reopens a persisted fixture, activates a signed v2 revision, and restores that revision offline with the same owned printing, edition, quantity, and managed price. Result bundle `YugiohPrerequisiteRetry.xcresult` on the external SSD.
- A local approved-format release signed with a disposable test key verified against the bundled v1 anchor and matched all 687 sets and 47,956 printings. The signed tree contains 643 shards. The R2 publisher now checks the Swift signature verifier, exact shard membership, public readback, and conditional writes ahead of v2 pointer activation. The rehearsal exercised these checks without uploading the release.
- Local builds can point `YUGIOH_CATALOG_BASE_URL` at `https://catalog-staging.scan-stash.com` with `YUGIOH_CATALOG_V2_ENABLED=YES`, `YUGIOH_CATALOG_V2_ROLLOUT_MODE=remoteAuthority`, and a dedicated non-secret `YUGIOH_CATALOG_PINNED_KEYS` value. Staging origin access is limited to local signing builds. Release defaults stay disabled while Stage 2 cutover and Stage 3 physical-device acceptance are open.
- For the first approved staging revision, build with `yugioh_catalog_v2.py build --status approved --review-id <review> --bundled-v1 <exact-app-v1-seed>`. Copy only the content-addressed shards into the staged site's `yugioh/v2/shards/`. The standalone publisher's `sign-v2` writes the signed manifest and pointer using the dedicated key and the same `--bundle` input. Prepare R2 metadata with `--write-catalog-metadata`, then run `r2_catalog_publish.py --primary-catalog yugioh/v2` with the metadata, Swift verifier, public keys, and trusted seed. A first publication must establish its immutable objects before activating the pointer.
- At the December 3 checkpoint, staging and production Yu-Gi-Oh! v2 pointers returned HTTP 404. The dedicated signing key, a real pending staging update, isolated physical-device provisioning, and owner-approved deployment were still pending.

The December 6 [revision 1 handoff](yugioh-v2-first-publication.md) records
the dedicated pin, exact seed parity, signed R2 publication and remaining
physical iPhone gates.

### Stage 3 physical-device acceptance (owner decision, November 30)

**Owner decisions.** The December 6 waiver covered the initial Yu-Gi-Oh! and
Magic activations. A separate December 7 waiver covered Lorcana. One Piece,
Pokémon and final Stage 3 acceptance require the protocol below or their own
explicit waiver. The
[completion plan](offline-catalog-delivery-completion.md#owner-decisions-and-actions)
records the active decisions.

| Criterion | Required evidence / pass condition |
| --- | --- |
| Peak memory | Record actual physical footprint and peak; 400 MB aspirational only. A peak above 400 MB alone cannot fail the test. |
| Device coverage | Oldest/lowest-RAM supported iPhone available, on a supported iOS version. Record model, RAM, OS, SHA, configuration and test collection. If unavailable, record the coverage gap; the owner's explicit acceptance is required before claiming the low-memory-device gate satisfied. A flagship pass alone does not establish minimum-device coverage. |
| Repeated use | Ten identical loops on a populated test collection, same process; see fixed workload below. All loops complete without crash, unexpected relaunch, data loss, unrecoverable error or blocked navigation. |
| Memory growth | Let F1 be settled footprint after loop 1, F10 after loop 10. Pass if F10 minus F1 is at most max(20 MB, 5% of F1), and max(F8,F9,F10) minus min(F8,F9,F10) is at most 10 MB. Flag a sustained upward pattern over the final five loops even if within tolerance. Repeat once under comparable conditions if flagged; persistent growth fails the gate and merits profiling. These are project-specific tolerances, not Apple limits. |
| Pressure/termination | Zero ScanStash memory-related terminations or crashes during representative instrumented and uninstrumented runs. Record warnings and yellow/red gauge excursions; reproducible warnings or sustained red pressure require investigation before sign-off, not an arbitrary footprint target. Check timestamp-matched JetsamEvent and crash logs; unrelated processes in a jetsam report are not failures. |
| Responsiveness | Compare baseline and candidate on the same device/configuration/workload. Record five cold launches to usable Portfolio, and median scan-to-result and Browse search-to-result over the fixed workload. Investigate any reproducible slowdown exceeding max(0.5 seconds, 10% of baseline median) or visible repeated stalls; no material regression accepted without owner review. Existing no-cold-launch-regression requirement remains. |
| Offline and live update | Fresh offline seed launch and populated offline cold launch with a verified newer revision pending; scan/Browse/Portfolio remain usable. Reconnect with app open, observe exactly the intended newer generation accepted, confirm consumers switch, no invalid collection/price identity or orphaned row, and relaunch offline to confirm persistence. A real pending update is required; a 304/no-op is not evidence. Use staging/test data, never change production just to run the drill. |
| Other existing gates | Full catalog parity, identity and pricing continuity, upgrade and failure drills, replaceable storage below 300 MB including update peak, bundle growth at most 5% per stage, and other delivery/cutover requirements are unchanged. |

**Fixed hardware checklist:**

1. Install the combined candidate on the selected iPhone using the existing ReleaseLocal/ProfileLocal configuration where supported, or equivalent release-like signed build; record exact SHA/configuration. Use a disposable populated collection with representative identities across all available games, and a fixed real-card fixture list; preserve user data. Record starting revisions, collection counts, price mappings, network, device thermal/power state, and test start time. Compare to a fixed baseline on the same hardware if available; disclose if not.
2. Attach Xcode memory gauge or Instruments (physical footprint, not cumulative allocations). Record cold-launch peak and settled Portfolio. Run ten identical loops: scan the same representative cards (avoid accumulating duplicate ownership; use preview/cancel or reset the fixed fixture between runs if needed), Browse each enabled game in the same order, search and open a card detail in each, return to Portfolio, background for 30 seconds, foreground, return to Portfolio and settle for 60 seconds. Record footprint and peak for each loop, warnings, PID/relaunch, scan/search timing, and any visible stalls. Keep images/cache and network conditions comparable. Do not reset app or caches between loops.
3. Calculate F1/F10 and final-three range from the recorded values; inspect the last five points. If growth exceeds criteria, capture memory graph/allocations and repeat once. Run an additional uninstrumented representative session (including background/foreground) because debugger/instrumentation changes behavior. Record any intentional versus unexpected process restart.
4. After tests, open Settings → Privacy & Security → Analytics & Improvements → Analytics Data (wording may vary) or Xcode device logs. Inspect time-matched JetsamEvent and app crash reports for ScanStash/TradingCardScanner; record findings, not raw identifying logs. See [Apple memory gauge guidance](https://developer.apple.com/documentation/xcode/gathering-information-about-memory-use) and [jetsam report guidance](https://developer.apple.com/documentation/xcode/identifying-high-memory-use-with-jetsam-event-reports). Absence of a report alone is not proof: also verify the process survived and all operations completed.
5. Execute the offline/pending-update drill separately: verify airplane mode with Wi-Fi off, fresh offline seed and populated cold launch, then reconnect while the app is open to a controlled newer signed release. Record before/after generations and exact affected printing/price checks, offline relaunch and update peak storage. Preserve redacted traces, results, and a clear pass/fail per criterion. If a prerequisite cannot be exercised, mark not tested, not passed.

One matched simulator run of the final combined candidate is sufficient for the record; it is not a numeric memory gate. The matched G→H′ batch measured ~487→426 MB peak (~12.5%) and 435.8→373.0 MB retained heap (14.4%); original ~657→426 MB is only an approximate cross-batch comparison because host pressure differed. The one unexplained concurrent-reader timeout (1/370) stays tracked via existing diagnostics and CI; do not extend timeouts or embark on further speculative race hunting unless it recurs. H′ concurrency fixes at `feda2d8c` passed remote CI and were approved for integration testing; I at `1049b134` passed the One Piece package workflow and full iOS suite, with catalog-coverage simulator launch failure requiring retry. Combined verification and device testing remain open.

### PR 3.6 baseline and candidate

On 2026-11-28, the offline [v2 builder](../../scripts/yugioh_catalog_v2.py) converted the checked-in seed at `51f3658d` to a bundled-status v2 tree, revision 1. Strict verification and the [parity comparator](../../scripts/catalog_parity.py) passed for 687 sets and 47,956 printings, including 1,097 reference printings. The input seed SHA-256 was `5e57fcc0df7d9011c6c1934b7fbb2ef53313f4fcdd2324906cef9d43353dc5c4`. The candidate manifest SHA-256 was `4f47854a124f7ad5881c4a5a73cafbc55a0e9248ae00a410d29411ec8cd93175`.

| Logical size | Bytes | Evidence |
| --- | ---: | --- |
| Existing v1 seed | 34,368,555 | Input bytes match the simulator app's copy by SHA-256 |
| Generated v2 tree | 36,419,137 | 643 shards plus two copies of the manifest |
| Existing simulator app | 246,521,967 | Local `DebugRemoteLocal` bundle, excluding test plug-ins |
| App with seed replaced | 248,572,549 | Projected growth of 0.83% against the 5% budget |

The projected cost of packaging both seeds is 14.77% app growth. The Xcode app target now generates the sharded resource from the retained v1 publisher input. It packages one manifest and 643 shards totaling 36,265,416 bytes. The packaged manifest SHA-256 is `2e1e52ed35a1bb3f17074800b1775fcb16cb5d4a95f1baa06e664b220da56273`. It carries the v1 input digest for the [legacy updater](../../TradingCardScanner/Games/YuGiOh/YuGiOhCatalogCoordinator.swift) and [v2 pilot bootstrap](../../TradingCardScanner/Games/YuGiOh/YuGiOhCatalogV2Bootstrap.swift). The loader verifies each shard against that manifest and indexes printings one shard at a time.

Paired Xcode `ReleaseLocal` simulator builds measured 267,973,431 logical app bytes at `51f3658d` and 270,110,372 bytes on the Stage 3.6 working tree, an increase of **0.80%** against the 5% budget. The full v2 bundle passed strict catalog verification and the native adapter parity test against the v1 publisher input.

On the same iPhone 17 simulator (iOS 27.0), an XCUITest opened Browse, filtered the search to Yu-Gi-Oh!, searched for Blue-Eyes White Dragon, and tapped a matching result. Peak physical footprint came from `vmmap -summary` after that flow. Cold-launch timing is from process launch to the first screenshot showing Portfolio, across three later launches per build. The app used the normal launch configuration for both builds.

| Simulator measurement | v1 | v2 |
| --- | ---: | ---: |
| Peak physical footprint after Browse | 638.4 MB | 643.8 MB |
| Median later cold launch to Portfolio | 8.40 s | 7.94 s |
| Logical data in Documents, Application Support and Caches after Browse | 63,564,941 bytes | 63,709,139 bytes |

This workload showed no material peak-memory improvement and exceeded the 400 MB target. The sampled container size is below 300 MB. The [full populated-session comparison](offline-catalog-delivery-stage-1.md#populated-session-2026-11-26-simulator-releaselocal-fresh-install-production-serving), peak storage during an update, first offline launch timing, and physical-device measurements remain open.

Focused simulator testing passed 104 of 105 cases on the initial combined run. The skipped-revision drill passed in isolation and then passed with the other three delivery drills after the fixture exercised the production acknowledgement retry for a busy collection writer. The app and packager retained parity across all set and printing identities.


#### November 29 four-variant memory comparison (partial Browse flow)

Owner/local-agent reported measurements, not independently reproduced by the GitHub connector. The same iPhone 17 / iOS 27.0 simulator, `ReleaseLocal` builds, and `Stage36Bench` workload were used for all four variants. Each variant ran twice in an alternating-order comparison; cold-launch medians are from six launches per variant. Source identities: A = [#95](https://github.com/Razorback2424/CardScanner/pull/95) at `eab863cd`; B = A + [#96](https://github.com/Razorback2424/CardScanner/pull/96) at `0fc09fcc`; C = A + [#97](https://github.com/Razorback2424/CardScanner/pull/97) at `e6ecdce3`; D = local combination of B and C (not pushed; exact local merge SHA remains to be recorded). All values below are MB as reported by the benchmark.

| Variant | Peak after Browse (two runs) | Mean | Change vs A | Median later cold launch |
| --- | ---: | ---: | ---: | ---: |
| A: #95 | 638.7 / 634.7 | 636.7 | Baseline | 6.40 s |
| B: + on-demand Browse summaries | 612.6 / 611.9 | 612.3 | −24.4 MB (−3.8%) | 6.69 s |
| C: + shared immutable printing storage | 611.4 / 603.9 | 607.7 | −29.0 MB (−4.6%) | 6.49 s |
| D: both optimizations | 577.7 / 575.2 | 576.5 | −60.2 MB (−9.5%) | 6.67 s |

The reported means are rounded. Application Support was identical across variants; Caches ranged from 7.3 to 7.7 MB. The paired runs suggest complementary memory reductions, but the small sample does not establish statistical significance or prove absence of a cold-launch regression.

**Validity boundary:** all eight UI test runs reported FAILED. The local agent reports that each completed Portfolio → Browse → Blue-Eyes search → Yu-Gi-Oh filter → card detail, including the measured segment, then failed at the later Portfolio tap because the tab bar was hidden. Pokémon and One Piece switching steps never executed. Treat these as partial-flow peaks only, not successful full-session tests. The raw logs, result bundles, benchmark source and worktrees remain on the local Mac's external SSD; they have not been independently inspected here. Local evidence directory: `/Volumes/T7/ScanStash-Stage3.6-Memory-20261129/` (including `SUMMARY.md`).

**Open acceptance work:** preserve the four worktrees and original results. Correct benchmark navigation by exiting card detail before tapping Portfolio; retain all workload steps and assertions. Run matched full-flow comparisons of A and D, recording exact source SHAs, configuration, current and peak physical footprint at initial Portfolio, Browse before search, Yu-Gi-Oh results, card detail, return to Portfolio, Pokémon Browse, One Piece Browse, and final Portfolio. Capture allocation/VM categories where feasible; quantify retained catalog data, artwork, price-authority indexes and transient allocations before further changes. Record successful full-flow evidence separately from this partial-flow comparison. Repeat on physical hardware and measure first offline launch and peak replaceable storage during an update.

The combined partial-flow peak remains **176.5 MB above the 400 MB boundary**; the formal `< 400 MB` populated-session gate is **not met**. Full-session, physical-device, cold-launch and update-storage acceptance remain open. Do not extend the pilot to other games until the approved budgets and other pilot gates pass.

#### November 29 corrected full-session memory comparison

Owner/local-agent evidence; not independently reproduced or raw traces inspected via GitHub. The corrected harness exits card detail using the navigation BackButton, asserts the Portfolio tab exists, then taps it. Original workload/assertions remain; final Portfolio checkpoint added. All four normal runs and both Instruments runs completed successfully. The failed initial harness correction and prior partial-flow results are preserved.

iPhone 17 / iOS 27.0 simulator, ProfileLocal scheme, ReleaseLocal configuration; fresh install and three cold launches per run, workload on third launch. A = #95 at `eab863cd53d2257fdec2a931eb7180bcee0e3561` (later docs-only head not rebuilt); D = unpushed local merge `ca12238e51240150e5d5231a6205747737367451` of #96 `0fc09fcc4e5f66a417a41bfd9dff633b525fbba1` and #97 `e6ecdce3bd08e176ce986a4cbbc58576d403bb34`.

| Checkpoint (current / lifetime peak MB) | A r1 | A r2 | D r1 | D r2 |
| --- | --- | --- | --- | --- |
| Initial Portfolio | 379.8 / 461.4 | 381.1 / 460.5 | 379.7 / 460.2 | 380.7 / 459.0 |
| Browse | 567.0 / 601.1 | 558.3 / 586.5 | 519.9 / 520.8 | 514.2 / 524.0 |
| Yu-Gi-Oh search | 629.0 / 629.0 | 613.0 / 623.7 | 552.6 / 562.3 | 566.8 / 569.6 |
| Card detail | 630.0 / 631.6 | 629.7 / 630.7 | 569.8 / 570.3 | 574.2 / 574.5 |
| Return to Portfolio | 652.3 / 657.4 | 651.7 / 656.9 | 594.2 / 599.4 | 593.6 / 598.9 |
| Pokémon Browse | 652.3 / 657.4 | 651.3 / 656.9 | 594.1 / 599.4 | 593.6 / 598.9 |
| One Piece Browse | 639.7 / 657.4 | 639.0 / 656.9 | 581.8 / 599.4 | 580.8 / 598.9 |
| Final Portfolio | 640.3 / 657.4 | 639.6 / 656.9 | 582.2 / 599.4 | 581.4 / 598.9 |

Mean final current footprint 639.95 → 581.8 MB (−58.15 MB, 9.1%); mean lifetime peak 657.15 → 599.15 MB (−58.0 MB, 8.8%). Worst D peak 599.4 MB, still 199.4 MB above the 400 MB boundary. Launch alone peaks about 460 MB and settles near 380 MB. This supersedes the partial-flow comparison for full-session A/D acceptance, not the isolated B/C measurements. Physical-device, first offline launch timing, cold-launch regression acceptance and peak update storage remain open.

**Attribution (diagnostic only):** D final Portfolio call-stack run approximately 584 MB live heap, of which One Piece ~302 MB (175 MB decoded catalog/registry, 47.6 MB current raw bytes, 47.6 MB decoded current envelope string, 31.8 MB bundled envelope string), Yu-Gi-Oh ~133 MB (114 MB catalog/indexes, 19 MB Browse index), Lorcana ~63 MB, Pokémon ~38 MB, system ~37 MB, image cache ~9 MB. Across variants ~221 MB Swift strings and ~57 MB URL objects; URL origins untraced. The recorded workload allocated/freed 3.74 GB A and 3.57 GB D; Yu-Gi-Oh printing arrays 115 → 0.2 MB; ICU number-format data 62.6 MB across 25,658 creations (churn, not measured retained savings). Attribution recording inflated memory (Pokémon step +175 MB atypically); exclude its footprint from normal comparison, and do not subtract heap categories directly from physical footprint. Reported ~160 MB read-only mapped system files excluded from allocation ownership, not a universal claim that all mapped pages are free.

**Next investigation:** source confirms SignedCatalogReleaseStore retains verified current bytes for exact backup, current/previous/fallback releases, and One Piece coordinator uses verified envelope identity for conditional requests. Prioritize bounded One Piece experiments to reduce redundant envelope residency while preserving signed bytes, rollback/collision checks, recovery transitions, offline first launch, conditional validators and activation authority. Trace retained decoded generations and URL allocations separately; do not assume the 127 MB envelope heap translates one-for-one into peak footprint or bypass verification. Measure launch and full workload independently; keep Stage 3 exit open and do not begin the planned production channel rollout to other games on the basis of these results.

Local evidence: `/Volumes/T7/ScanStash-Stage3.6-Memory-20261129/` (EVIDENCE-full-benchmark.md, Stage36Bench-corrected.swift, profile/a-r1, a-r2, d-r1, d-r2, a-r1-harness-attempt1, a-inst, d-inst, d-msl/attribution-by-game.txt). Original harness backed up; old test binary overwritten by rebuild, source and result bundles retained. No physical-device measurements.

#### November 29 One Piece envelope identity, image URLs and measurement modes

Local-agent evidence from the iPhone 17 / iOS 27.0 simulator (`ReleaseLocal`, `TradingCardScanner-ProfileLocal`). The workload is the corrected full-session harness: fresh install, three cold launches, then the workload on the third launch. Raw evidence is in `/Volumes/T7/ScanStash-Stage3.6-Memory-20261129/`. Nothing has been measured on a physical device.

| Build | Branch and commit | Change |
| --- | --- | --- |
| D | `stage3/benchmark-baseline-d` `dc11a6ef` (same tree `e2916a88` as the local benchmark commit `ca12238e`) | #95 `eab863cd` + #96 `0fc09fcc` + #97 `e6ecdce3`. Benchmark base only, not for merge. |
| E | [#98](https://github.com/Razorback2424/CardScanner/pull/98) `aa579388` | The One Piece store keeps a compact verified envelope identity instead of the bundled and current envelopes |
| F | [#99](https://github.com/Razorback2424/CardScanner/pull/99) `952bf5ff` | The identity reuses the verified payload fingerprint; unverified candidates are compared exactly with `matches(_:)` |
| G | [#103](https://github.com/Razorback2424/CardScanner/pull/103) `304daad4` | Yu-Gi-Oh! printings keep one image string and derive both URLs on access |

**Investigation of D.** Two One Piece generations are decoded and retained at every checkpoint from launch to final Portfolio:

- **Bundled revision 4** (payload fingerprint `fc34f321…`; 16,294 observations, 4,383 printings). Held by the store fallback, `bundledRegistry`, and the static runtime adapters.
- **Current revision 7** (fingerprint `6e14b923…`; 22,181 observations, 6,993 printings). Held by the current slot, `currentBytes`, and the coordinator's registry and cached snapshot.

The benchmark install had no previous slot.

Envelope allocations:
- **Bundled envelope text (31.75 MiB) and current envelope text (47.58 MiB):** used only for equality checks and the conditional-request key, so they can be released.
- **Verified current bytes (47.58 MiB):** must stay while backup rotation has to write verified bytes from memory after the on-disk file is corrupted.

Retained URLs:

| Origin | URLs | Unique |
| --- | ---: | ---: |
| Yu-Gi-Oh! (two per printing) | 93,736 | 93,736 |
| Pokémon search summaries | ≈ 42,300 | not counted |
| One Piece observations | 38,475 | 5,739 |
| Lorcana | ≈ 18,000 | not counted |

The launch peak is One Piece signature verification of both generations. Its temporary base64 and decoded payload buffers are 24–60 MiB each. The step back from card detail adds only about 2 MB of live heap; the rest of its footprint increase is freed malloc pages.

**Launch timing.** Time Profiler cold launches found that E's only added work is about 84 ms of background hashing, with no main-thread One Piece work. F removes that hashing. In the clean D/E/F batch, the medians to Portfolio were 6.58 s (D), 6.65 s (E) and 5.86 s (F). That batch's 1-minute load average ranged from 2 to 16 before sessions. An earlier batch that overlapped a heavy host render job is excluded from timing. No cold-launch regression is established.

**Measurement modes.** Simulator footprint depends on host memory state. In the clean batch, sessions before about 16:08 stayed in a low mode; later sessions settled about 95 MB higher from card detail onward. The retained heap was identical in both modes, 467.4 MB at final Portfolio for E and F. Compare builds only within the same mode. Treat the retained heap from `heap -s` as the stable comparison.

| Lifetime peak (MB) | D | E | F | G |
| --- | ---: | ---: | ---: | ---: |
| Low mode (D c1, E c1, F c1–c2) | 495.7 | 427.5 | 423.4–424.2 | not observed |
| High mode (D c2–c3, E c2–c3, F c3, F g1–g2, G g1–g2) | 596.5–598.5 | 509.8–517.6 | 517.0–521.0 | 488.1–488.6 |
| Retained heap at final Portfolio | 546.7 (D r1) | 467.4 | 467.4–467.5 | 435.8 |

E and F lower the lifetime peak by 68–84 MB against D. G lowers it by a further 30.6 MB against F, matching its 31.6 MB smaller retained heap. Storage is unchanged: Application Support 56,504,5xx bytes and Caches 7.4–7.7 MB for every build. Each candidate passed its focused suites:

- **F:** the core package (54 tests), plus 190 app tests across One Piece, the signed stores and updater, Lorcana, Magic, the release channel, the Yu-Gi-Oh! drills and Pokémon slice B. One test is skipped: the live price check.
- **G:** 26 parity, drill and activation tests, plus 119 Yu-Gi-Oh! integration tests with one live test skipped.

**Gate status.** The populated `< 400 MB` lifetime-peak gate is **not met**. The best observed peaks are F at 423.4 MB in the low mode and G at 488.1 MB in the high mode, all on the simulator. Physical-device measurements, first offline launch timing and peak update storage remain open.

Remaining retained memory, largest first:
- The bundled One Piece generation, which needs generation-following static adapters (an architectural change)
- The Yu-Gi-Oh! catalog and indexes
- Lorcana
- Pokémon search rows
- Duplicate One Piece observation URLs, about 9 MB

#### November 29 One Piece active-generation candidate H and H′ follow-up

Original H is published as draft [#106](https://github.com/Razorback2424/CardScanner/pull/106), exact source `ab2c9f8fd26de1fa92d2484458c3c63c3d1c7b7f`, stacked on G [#103](https://github.com/Razorback2424/CardScanner/pull/103) at `304daad4c4393b57407a9370131cae901344cb88`. It forwards static adapters to an accepted generation and releases superseded decoded store releases while keeping signed disk recovery.

Local-agent reported simulator evidence (not independently reproduced):

| Metric | G | Original H |
| --- | ---: | ---: |
| Final Portfolio retained heap | 435.8 MB | 373.0 MB |
| Lifetime peak physical footprint | approximately 477–487 MB | approximately 427–429 MB |

Retained heap fell 62.8 MB (14.4%); heap attribution reports one One Piece generation instead of two. Seven new tests passed ten repetitions; broad regression set: 322 executed, zero failures, two live network checks skipped. ReleaseLocal build succeeded. Cold-launch comparison is inconclusive because host load varied (approximately 3–9). Run h-h1 failed in the harness at the BackButton tap; the application remained alive with the same PID, a subsequent vmmap was captured, and no crash report was found. Cause of the harness race is not established. The agent preserved that run in `profile/h-h1-failed-harness`; detailed measurements are local in `GH-batch-tables.md`. No new storage measurement supplied for H. Do not combine these results with the earlier low/high-mode batches as a single comparable dataset.

**H′ (`20528a271efbde49c942b6f3e2d6203cf15f1b17`, pushed to #106 on top of original H).** `CollectionAuthorizedActivationSource.accept` is the single generation switch point. After price withdrawal and collection-authority installation commit, still inside the `CollectionWriteSerializer` ownership lock, it records the accepted snapshot and notifies the One Piece static generation and every activation-stream subscriber (scanner, Browse). An acceptance by any path, including a same-revision retry, therefore reaches all consumers. A storage-session binding token rejects late acceptances from superseded sessions, and a newly bound session adopts its own accepted generation even when that revision is lower. Collection writers cannot observe a partial switch. Lock-free static readers may briefly see the new authority before the static adapters move; their generation-stamped identifiers fail closed with `staleCatalog`.

The failed-acceptance fixtures now seed a managed One Piece price outside every fixture authority, so withdrawal really saves. The tests assert the injected fault executed, the price is unchanged after the failure and withdrawn after the retry. The lower-revision session is configured through `configureCollectionAuthority`. Simulator results (iOS 27.0, ProfileLocal):

- New and changed tests: 11/11 pass.
- Broad set: 326 executed, 0 failures, 2 live checks skipped.
- Repetitions: 109/110 in the first 10-iteration run, then 260/260 in follow-up runs. The one failure, `testInFlightIdentifier…ConcurrentReaders`, did not observe revision 2 acceptance within 3 s. The cause is not established; the test now records the coordinator, accepted and static revisions on failure, and it remains an open intermittent.

Matched G/H′ benchmark (alternating runs g-p1..3 and hp-p1..3, all harness runs passed, same footprint mode; host 1-minute load 2.4–16.5 is logged per run):

| Final Portfolio metric | G (`304daad4`) | H′ (`20528a27`) | Δ |
| --- | ---: | ---: | ---: |
| Retained heap | 435.8 MB | 373.0–373.1 MB | −62.8 MB |
| Current physical footprint | 468.9–469.9 MB | 408.5–409.1 MB | about −61 MB |
| Lifetime peak physical footprint | 486.9–487.5 MB | 425.4–426.4 MB | about −61 MB |
| One Piece observation arrays / printing dictionaries | 2 / 2 | 1 / 1 | bundled generation released |
| Median cold launch to Portfolio (9 launches) | 6.78 s | 6.83 s | +0.05 s, within noise |
| App Support after workload | 56.5 MB | 56.5 MB | unchanged |

Original H's failed run h-h1 is preserved separately (`profile/h-h1-failed-harness`). A `BackButton` matched about 3.8 s after the first pop and vanished before the tap. The app process stayed live (same pid, end-of-run vmmap captured) and there was no crash report. The cause is not established, and it did not recur in six H′ runs.

**Acceptance:** H′ is the candidate for review; nothing is merged. The <400 MB populated lifetime-peak gate remains unmet (about 426 MB on the simulator), and physical-device confirmation, first offline launch and peak update storage are still open. Candidate I (decoder-scoped One Piece URL deduplication) starts only after the H′ acceptance mechanism is reviewed.

## Stage 4: offline Magic catalog (Scryfall prices stay)

Approved implementation plan (owner approved D1–D9 on 2026-12-03): [`offline-catalog-delivery-stage-4.md`](offline-catalog-delivery-stage-4.md). The reader and publication workflow are on `main` (#125, #126), and revision 1 is live on R2. The [2026-12-06 cutover reconciliation](offline-catalog-delivery-stage-4.md#cutover-reconciliation-against-main-2026-12-06) lists what that branch ports, the activation change, and the owner's Scryfall data-rules assessment (P5), and the per-game activation change that still needs owner approval.

- New `scripts/build_magic_catalog.py` reads Scryfall's daily bulk `default-cards` file, reusing the streaming approach in `ScryfallBulkCardIndex`. It produces English paper printings as per-set shards and ships through the channel.
- Browse and scan read the local signed catalog. Scryfall stays the **price** provider (and the image source) through the shared price store and freshness model.
- **Gate.** Parity against Scryfall's live sets and printings for the same day, plus existing Magic recognition and pricing tests. The `legacy-live` path stays until Magic's coverage is equal or better.

## Stage 5: consolidate and remove the old code

- **One publish tool.** `scripts/publish_catalog.py <game>` (with `--local`) and one reusable workflow replace the per-game publish paths, once each game has passed through Stage 3. The price publish is its own small workflow.
- **Delete what's been replaced.** Remove the superseded coordinators, mode enums, duplicate envelope types and legacy `v1` paths, each one only after its replacement has passed the gate and, where it applies, old builds have aged out.
- **One reference.** `docs/catalog-delivery.md` becomes the single readable reference: format, paths, cache rules, publish steps, keys, freshness tiers, budgets, rollback, and a per-game table. Archive the older per-game hosting sections under `docs/legacy/`.
