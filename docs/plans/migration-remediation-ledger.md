# Migration remediation ledger

**Status:** current — 2026-12-08. The authoritative backlog is the owner's
consolidated migration audit (2026-12-08), which reconciles the independent
audit, its verification and the implementation agent's response. This
ledger tracks every finding in it, including those the reviewer's
reconciled summary omitted, with evidence, status, tests, limits and
deferrals. Update a row when its status changes; do not delete rows.

Statuses: **open**, **investigating**, **fixed (branch)**, **merged**,
**not a defect** (with evidence), **deferred** (with owner decision).

Scope limits from the owner: no proactive cache population, no unrelated
features; conditional findings are reproduced before any change; measured
performance only; Group 4 retirement waits for the rollback window
(review 2027-01-05) and explicit approval.

## Group 1 — complete the migration (blocks activation)

| ID | Finding | Status | Evidence and change | Tests | Limits / deferrals |
| --- | --- | --- | --- | --- | --- |
| D1 | Firebase backup cannot reproduce a v2-scoped price build | fixed (branch, #175) | Observed in run [48166454832](https://github.com/Razorback2424/CardScanner/actions/runs/48166454832): `v2 price groups do not match authorized catalog scope: yugioh`. `market_price_rollback.py prepare --scopes-root` stages from the verified primary artifact's captured scopes; the restaged pointer must still equal R2's byte for byte. Backup v1 scopes unchanged. | `test_price_publication_pipeline` (fails without the fix); rollback, feeds, publish, hosting, readiness suites | Live verification pending the next run after merge |
| D2 | Pokémon seed update and recovery loop | fixed (branch, #175) | Reproduced by trace: asset resolver and coordinator chose revisions by different rules, so a missing installed directory made each launch rewrite the install marker and fall back to the compiled registry; a hosted revision also outranked a newer bundled seed. Both now use One Piece's rule (hosted only while newer than the seed); markers record their revision; a next-launch install is not overwritten by the seed fallback. | `PokemonCatalogV2Tests` missing-files and newer-seed cases; both fail with the old selection rules restored. Full `PokemonCatalogV2Tests` and `OnePieceIntegrationTests` pass (131, 1 live-feed skip) | Disk-full and concurrent replacement stay under R5 |
| D4 | Catalog unavailable after initial-launch contention | fixed (branch) | Observed on One Piece (2026-12-08 device session evidence). `CollectionAuthorizedActivationSource.currentSnapshot()` waited ≤ 1.5 s on the main thread, then the game was unavailable for the session. It now retries a busy collection without blocking the main thread, re-reads the newest revision, stops for a retired storage session, and gives up after 10 s. | `OnePieceIntegrationTests.testLaunchBindWaitsOutABusyCollectionInsteadOfDisablingTheGame` fails on the old code. Lorcana, Magic, release-channel and launch actor suites pass | 10 s bound is a judgment, not a measurement |
| N1 | No end-to-end pricing regression test | fixed (branch, #175) | Offline pipeline test: capture both v2 scopes, prepare, stage, prices-only R2 plan, backup v1 scopes, scope checks, exact build reproduction, legacy group coverage. | `scripts/tests/test_price_publication_pipeline.py` | Uses in-memory R2, not live hosts |

Group 1 acceptance (owner checklist): backup reproduces the verified R2
build; Pokémon seed-update and recovery tests pass; contention no longer
disables catalogs; legacy price coverage intact (live check 2026-12-08:
the v2 scope contains all 613 legacy groups, 46,829 products and their
finishes; the published v1 feed carries all 613); production and staging
endpoints serve the verified build; rollback READY; #168 and #169 merged;
combined v2 pricing publication passes.

## Group 2 — correctness and reliability

| ID | Finding | Status | Notes |
| --- | --- | --- | --- |
| D3 | Obsolete Magic v1 scheduled jobs | fixed (branch `claude/d3-magic-v1-schedule`) | `magic/v1` is retired: 404 on both hosts, and the app reads v2 only. The daily schedule still built a v1 candidate (run 47908650678). On a `contentOnly` change with no approval required, it would sign it and republish `magic/v1` to R2 and Firebase. The v1 prepare and publish jobs now run only on an explicit `publish: true` dispatch (kept for rollback). `validate` and the v2 jobs still run daily. | `test_magic_catalog_workflow` (the schedule-eligibility test now requires never; it fails on main's workflow) | Removing the v1 jobs entirely waits for Group 4 |
| D5 | Stale storage-session bindings | open | Reproduce the race first |
| D6 | Confirmed price misses not persisted | fixed (branch `claude/d6-confirmed-price-miss`) | Only Browse recorded confirmed misses. A Price Check that got an exact `.unavailable(source)` from the quote's own source left the disproved amount promotable, so Browse showed it as current after relaunch. `recordPriceCheck` now records the miss with the same longer accuracy-write budget. Unattributed gaps, other sources, replays and failures do not. A newer same-source price clears it. New `QuoteCacheTests` case fails on the old code; QuoteCache (49) and Browse/refresh/history (149) suites pass |
| D7 | Clock rollback and future timestamps | fixed (branch `claude/d7-clock-moved-back`) | After the device clock moved backwards, a stamp later than `now` counted as "recent". Price refresh eligibility (`PriceRefreshController.staleTargets`, six interval checks) then never fired until the clock caught up. The history cache, no-listing retry, Magic child-set cache and App Check failure backoff stayed fresh indefinitely. New `Date.hasElapsed(_:at:)` and `Date.isFresh(within:at:)` treat a future stamp as due and not fresh. Browse, owned-price, product-identity and mirror checks already did. | `PricingTests.testAClockMovedBackwardsDoesNotSuppressRefreshUntilItCatchesUp`; PokemonTCGCSVPriceTests and PricingTests pass (207, 1 skip) | Catalog recovery already rejects future publication times |
| D8 | Permissive publisher CLI parsing | fixed (branch `claude/d8-strict-publisher-cli`) | The shared v2 publisher (`scripts/yugioh_catalog_publisher.swift`) ignored unknown options and read any Boolean other than `true` as false. So `--require-production-keys true` or `--require-production-key True` silently verified without the production key. It now refuses unknown options and non-literal Booleans before any work, and `--require-production-key` defaults to on (every production caller already passes `true`). The Pokémon and Magic publishers also refuse unknown and repeated flags, and parse `--live` strictly. New publisher test fails on main's build. Publisher suite and PokemonCatalogCore (94) and MagicCatalogCore (21) pass |
| D9 | Interrupted publication freeze recovery | fixed (branch `claude/d9-r9-freeze-safety`) | `publish_catalog_locally.sh freeze` wrote its records with plain redirection. A failed `gh` read inside the loop recorded an empty state, and a failed environment read left a partial file. A rerun then kept that file as "the original", so thaw would restore the wrong settings or none. Records are now written to a temporary file, checked, then renamed. Each is written before anything it describes changes, so a missing record means nothing changed. An existing record that fails its check stops freeze and thaw. Thaw undoes an interrupted freeze, skipping environments it never changed. | `scripts/tests/test_publish_catalog_locally.py` (fake `gh`; all 5 fail on main) | |
| D10 | Inconsistent maximum price-group limits | fixed (branch `claude/d10-price-group-limits`) | The scope builder allowed 9,990 groups and `read_site` allowed 19,997 index files. `validate_site` refused more than 1,801 files (900 groups), and the live feed already has 693. Python accepted a 5-file v2 build; the app needs 6. All limits now derive from the app's 20,000-file cap (`MAX_V2_FILES` → `MAX_INDEX_FILES` 19,997 → `MAX_PRICE_GROUPS` 9,998), and the v2 minimum is 6. Main's validator rejects a 901-group site; the new test covers the chain. `test_market_price_feeds` and `test_market_price_rollback` pass |
| D12 | Installer catalog reporting | fixed (branch `claude/d12-installer-catalog-report`) | The report read retired v1 files (Pokémon release, Magic seed, One Piece owner catalog) and no v2 channel state, and the after-launch copy was not normalized. It now reports each signed v2 seed and the acknowledged v2 channel release, using the app's rule (hosted only while newer than the seed). It ignores shadow channels, flags an acknowledgement and slot that disagree, and tolerates builds without v1 seeds. `test_iphone_releaselocal_install` passes. Device evidence comes at the next backup-verified install |
| D13a | Obsolete Yu-Gi-Oh! parent retrieval | fixed (branch `claude/d13a-yugioh-parent`) | `yugioh-catalog.yml` fetched the approved parent from `yugioh/v1/current.json`, retired (404), whenever `YUGIOH_APPROVED_PARENT_URL` was set. The variable is unset, so every run already used the bundled seed, which tracks live v2 revision 3. The step and its parent cache are removed; candidates always build on the bundled seed. `export-parent` stays for the v1 rollback restore script (Group 4). | Workflow YAML parses; `test_stage2_parallel_ledger`, `test_publish_one_piece_local` | |
| D13b | Divergent One Piece local publisher | deferred (depends on #168, then Group 4) | `publish_one_piece_local.py` is the local fallback for One Piece **v1**, which stays the active One Piece catalog until #168 merges and is rollback data until the window closes. The shared `publish_catalog.py one-piece` path covers v2. Retire the script with the One Piece v1 hosting in Group 4 | | |
| R2 | Dual-host cache verification | fixed (branch `claude/r2-dual-host-cache`) | The price workflow purged and read back `catalog-staging.scan-stash.com` only, but the app reads `catalog.scan-stash.com`. `cloudflare_cache.purge_and_verify` now purges and reads back every approved host (the requested one first, then the other) for every price and catalog publication. That covers the mutable pointers, `market-prices/v1` markers and the catalog `market-price-scope.json` files. The cache report lists canonical rows for both hosts. | `test_cloudflare_cache` (new price-publication test; recovery expectation now names both hosts), `test_r2_catalog_publish` (48), `test_price_publication_pipeline` | Origin (nonce) readback still uses `--public-base` only; both hosts serve one bucket |
| R3 | HTTP outages classed as generic provider failures | fixed (branch `claude/r3-price-outage-backoff`) | The price marker (`latest.json`) had no failure memory. With a stale marker during an outage, every set's refresh asked the host again; transport errors also skipped the per-set cooldown. `TCGCSVMirrorBuildMarker` now classifies a failed check: transport (`URLError`) gets 30 s; server outage (5xx/429) gets `Retry-After` clamped to 60–900 s, default 120 s; invalid data gets 300 s; cancellation gets none. Ordinary requests reuse the failure for that window. Explicit (forced) retries still check. Callers see the same errors as before: transport stays a `URLError`. | `PokemonTCGCSVPriceTests.testMarkerServerOutageIsAskedOnceThenBacksOffUntilAForcedCheckOrTheWindowEnds`; PokemonTCGCSVPriceTests and PricingTests pass (207, 1 skip) | User-facing wording still says the price is unavailable; no new error states |
| R4 | Recovery ancestry and pending activation | investigating | Establish the trust boundary first |
| R5 | Pokémon disk-full and concurrent asset replacement | open | Where reproducible |
| R6 | Missing Yu-Gi-Oh! authorization guards | open | |
| R7 | Historical price labeling after a failed refresh | open | |
| R8 | Dropped persistence writes | investigating | Separate acceptable cache losses from history or confirmed-miss losses |
| R9 | Local publishing lock and credential handling | fixed (branch `claude/d9-r9-freeze-safety`) | Thaw checked for the publication lock without taking it, so a publication could start between the check and re-enabling the workflows. Freeze, thaw and publish now hold the same `.production-lock`. The Firebase service-account file moved from the persistent evidence directory to `$TMPDIR` (still 0600 and removed on exit), so a crash cannot leave it on the SSD. | Same test file | |
| R10 | Inconsistent verification between games | open | Also Group 3 |
| R11 | Incremental build, pricing race, injected clock | open | Demonstrated defects only |
| A4 | Catalog pointer and price-scope publication ordering | fixed (branch `claude/a4-scope-before-pointer`) | `r2_catalog_publish.py` wrote a catalog's pointer, then its scope. A run stopped between them left the new pointer beside the old scope. The price-build fallback is bound to the old pointer too, so price preparation failed until the catalog run was redone. The scope tier now precedes the pointer tier. A stopped run leaves the previous pointer active, and `read_r2_scope` recovers that pointer's scope from the active immutable price build. | `test_r2_catalog_publish` (48). The interruption test proves the recovery and the rerun completion. It also shows that a price build bound to another pointer fails closed (the several-revisions case). First and later revisions, v1 and sharded v2 cover the order. Conditional writes are unchanged: each object keeps its own state, and the pointer its activation ETag. | Recovery needs a price run since the last completed catalog revision. Otherwise it fails closed until the catalog run is redone |
| N2 | Yu-Gi-Oh! scope projection lacks signature verification | open | `yugioh_v2_scope` checks hashes, sizes and structure, not the Ed25519 signature. Address with N3 |

## Group 3 — performance, efficiency and simplification

| ID | Finding | Status | Notes |
| --- | --- | --- | --- |
| A1 | Sequential shard downloads, repeated integrity sweeps | open | Measure first; keep full SHA-256 |
| A2 | Multiple decoded catalog generations in memory | open | Measure |
| A3 | Unbounded reference quote storage | deferred | Input to the planned offline-caching project; no speculative database move |
| D13c | Pokémon validated-content retention | open | |
| R1 | Repeated scans of historical R2 price builds | fixed (branch `claude/r1-price-build-cache`) | Measured on run 48185463573 (2026-12-08): the Firebase backup's restore re-downloaded every retained build from R2 on every run, about 14 builds of ~1,390 files (13.5 MB each). That took about 13.5 minutes of the 18-minute restore step, and it is where that run's 35 R2 connect-timeout retries happened. The inventory listing itself takes 6 s. Retained builds are now kept in the runner cache after a verified publish (`seal-builds`). Restore reads a cached build only if every file's size and SHA-256 match its index and the recomputed pointer equals the build ID; otherwise it downloads the build. Retention is unchanged: the published history decides which builds are kept. The first run after merge fills the cache, and the saving shows from the run after. | `test_market_price_rollback.test_restore_reuses_a_reverified_cached_build_and_downloads_a_tampered_one`, full `scripts/tests` | Measure the restore step on the second run after merge |
| N3 | Full Yu-Gi-Oh! catalog download per scope projection (up to 4 per run) | open | Compact, signature-verified, pointer-bound scope; with N2 |
| — | Dead code and maintainability candidates (shared seed helpers, One Piece owner resources, Yu-Gi-Oh! `baselineCatalogProvider`, Magic rollout scaffolding, pricing helpers, ModelContext allocations, Pokémon v2 diagnostics, signing tools, cache verification across five games, documentation) | open | Reference-checked removals only |

## Group 4 — legacy retirement (deferred)

| ID | Item | Status |
| --- | --- | --- |
| D11 | R2 publisher reads `firebase.json` hosting rules | open (preparatory work authorized now) |
| — | One Piece, Pokémon and shared v1 delivery removal; Firebase Hosting retirement; archive hosting docs | deferred to the 2027-01-05 review and owner approval |

Unchanged deferrals: Firebase Hosting rollback until at least 2027-01-05;
Firebase Functions, Firestore and App Check stay; historical releases,
keys and recovery artifacts stay; `SignedCatalogReleaseStore` stays where v2
depends on it; destructive fresh-install, extended memory and device
benchmarking before public release; provider licensing before public
release; proactive offline caching is a separate project.
