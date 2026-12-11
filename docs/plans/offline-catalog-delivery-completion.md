# Offline catalog delivery · completion plan

**Status** · current, 2026-12-08. Reconciled against `origin/main` at
`b21969d2` (after #142 and #153), the open PRs #140, #141 and #154, the
[production handoff](offline-catalog-production-handoff.md) and the
[Stage 4 cutover evidence](offline-catalog-delivery-stage-4.md#cutover-reconciliation-against-main-2026-12-06).
The [delivery plan](offline-catalog-delivery-plan.md) and its stage documents
still govern each requirement.

**Governing rules** (owner, 2026-12-06):
- Finish the approved plan plus owner amendments, with no redesign or scope expansion.
- End state: all five games on the shared signed sharded v2 channel, one publish tool and one reusable catalog workflow, legacy paths removed once their replacements are proven, Firebase Hosting retired after the rollback window, and `docs/catalog-delivery.md` (to be written in PR D7) as the single reference.
- Owner approval stays required for merges, production activation, destructive cleanup and material deviations.
- The 400 MB memory target is aspirational. The [November 30 physical-device protocol](offline-catalog-delivery-plan.md#stage-3-physical-device-acceptance-owner-decision-november-30) governs. The December 6 skip of manual device checks covered the then-current stage only. This plan does not extend it: each later stage lists its device gate as an owner item.

## Requirement ledger

The ledger has four states:
- **Complete:** the code or evidence is on `main`.
- **Ready:** the work is on an open PR that is waiting for review or approval.
- **Partial:** some of the work exists.
- **Outstanding:** none of the work exists yet.

"Complete" in the ledger means the implementation is on `main`. Production
activation, device acceptance and retirement of the superseded path are
separate milestones. This table tracks them per game (2026-12-08; Pokémon revision updated 2026-12-11):

| Game | Implementation on `main` | Production activation | Device acceptance | Superseded path retired |
| --- | --- | --- | --- | --- |
| Yu-Gi-Oh! | Complete | Active (#128), revision 4 live | Waived for the initial activation; final Stage 3 pending | D2 done (#157); D5 and D6 deferred |
| Magic | Complete | Active (#129), daily revisions | Waived for the initial activation; final Stage 3 pending | D3 done (#154, #158); D5 and D6 deferred |
| Lorcana | Complete | Active (#151), revision 1 | Waived; final Stage 3 pending | D4 done (#165); D6 deferred |
| One Piece | Complete (#141) | Active (#168), v2 revision 1 on the bundled signed seed | Reduced device acceptance passed on 2026-12-08 (iPhone 15 Pro Max, owner's collection, functional check); the offline fresh-install drill, extended memory testing and device benchmarking are not tested, deferred by the owner to pre-release acceptance | D4 and D5 deferred until the rollback window closes (review targeted for 2027-01-05) |
| Pokémon | Complete (#156, #160, #161) | Active (#169), v2 revision 2 (price authority, published and bundled 2026-12-09, #208); revision 1 hosted manifest `0845f4b1` | Reduced device acceptance passed on 2026-12-08 (iPhone 15 Pro Max, owner's collection, functional check); the offline fresh-install drill, extended memory testing and device benchmarking are not tested, deferred by the owner to pre-release acceptance | D4 and D5 deferred until the rollback window closes (review targeted for 2027-01-05) |
| Prices | Complete (#163) | Both R2 hosts serve combined v2 build `f20e3f1b8e3e` from [manual run 48207207627](https://github.com/Razorback2424/CardScanner/actions/runs/48207207627). Firebase still serves `e56a14a22a69`, the last verified READY build from [48185463573](https://github.com/Razorback2424/CardScanner/actions/runs/48185463573). (2026-12-08 state.) **2026-12-11:** the schedule now runs at 20:40 UTC with catch-ups; scheduled runs succeeded on 2026-12-09, 12-10 and 12-11 (Actions history); the build ids above are the 2026-12-08 record. | Not applicable | Firebase price backup retires with D6 |

Firebase Hosting retirement (D6) is deferred to no earlier than 2027-01-05
and needs O5. Functions, Firestore and App Check stay.

| Requirement | State | Evidence or gap |
| --- | --- | --- |
| Stage 1 · price freshness tiers, identity check, outage-safe collection refresh, bounded backup-excluded price storage | Complete | [Stage 1 evidence](offline-catalog-delivery-stage-1.md), #62–#64, #80, #87. Providers unchanged: TCGdex (Pokémon), Scryfall (Magic), the v2 mirror for the rest. |
| Stage 2 · static hosting on R2, v2 prices | Complete | #122. R2 has served `catalog.scan-stash.com` since 2026-12-06, and Firebase is in strict quota mode. The next phone-to-R2 price refresh is an observation, not a gate (owner, 2026-12-03). |
| Stage 2 · 30-day Firebase Hosting rollback window | Partial | Opened 2026-12-06. It ends no earlier than **2027-01-05**; see PR 5.6. |
| 3.1–3.5 · v2 format, wire, shard store, release channel, Yu-Gi-Oh! reader, shadow drills | Complete | #86, #91, #93 and the later Stage 3 merges. |
| 3.6 · Yu-Gi-Oh! bundled seed in the v2 format, ≤ 5% bundle growth | Complete | Xcode build phase generates the sharded seed; growth measured at 0.80% (simulator). |
| 3.6 · memory candidates G, H′, I (#96–#110) | Waived (O3, 2026-12-06) | Stacked drafts. The consolidated #110 conflicts with `main`. Measured simulator gain: about 487 → 426 MB peak. They are optimizations toward an aspirational target, not gates. See owner decision O3. |
| 3.7 · Yu-Gi-Oh! authority cutover, collection upgrade test, offline relaunch | Complete except device evidence (waived, O2) | [#127](https://github.com/Razorback2424/CardScanner/pull/127) and the activation [#128](https://github.com/Razorback2424/CardScanner/pull/128) merged 2026-12-07. |
| 3.7 · Yu-Gi-Oh! v2 revision 1 published and verified | Complete | #124; [handoff](yugioh-v2-first-publication.md). |
| 3.7 · Yu-Gi-Oh! recovery beyond revision 1 (Track B) | Complete | Builder, seed refresh and owned-printing checks (#131, #133–#135, #143). Revision 3 is live on both hosts with all 644 shards verified and the 149 historical quotes restored; Unlimited Inaba White Rabbit is the one approved exception. [#142](https://github.com/Razorback2424/CardScanner/pull/142) bundles the signed revision 3 seed (manifest `3ab1ed66…`); bundle +0.046%, no launch regression (simulator). Revision 4 (compact price scope, N3) is live on both hosts since 2026-12-09 and is the bundled seed (manifest `4377fdd0…`). |
| 3.8 · Lorcana on the v2 channel | Activated, device gate waived for Lorcana | Both hosts serve signed revision 1 and [#151](https://github.com/Razorback2424/CardScanner/pull/151) enabled remote authority. See [C1 status](#c1--lorcana-status-2026-12-07). |
| 3.8 · One Piece on the v2 channel | Complete (#141, #168) | Final signed v1 revision 9 (`5fe6bcd0…`) is live on R2 and backed up to Firebase; strict rollback readiness passed. [#141](https://github.com/Razorback2424/CardScanner/pull/141) (merged 2026-12-08) bundles revision 9 as the seed, generates its lossless 67-shard v2 seed, and adds the reader, shadow and authority coordinator, drills and shared-publisher support. Revision 1 is signed and published, and the scope is live. Activated by [#168](https://github.com/Razorback2424/CardScanner/pull/168) with the reduced device acceptance of 2026-12-08. See [C2 status](#c2--one-piece-status-2026-12-08). |
| 3.9 · Pokémon on the v2 channel, including `finish-coverage.json` | Complete (#156, #160, #161, #169) | Live on the signed v1 pointer and snapshot. The sharder (#156), the reader, bootstrap, seed and publication path (#160) and the checklist migration (#161, with ReleaseLocal acceptance) are on `main`. The checklist migration makes the app read every checklist, finish evidence and finish certification file from the v2 seed or installed revision, carried as exact bytes, and stops bundling the v1 copies: the app is about 19 MB smaller. A revision that changes those files installs for the next launch. Revision 1 is signed and published; activated by [#169](https://github.com/Razorback2424/CardScanner/pull/169) after One Piece, with the reduced device acceptance of 2026-12-08. |
| 3.9 · Stage 3 budget and device sign-off | Partial (reduced acceptance passed; rest deferred) | 2026-12-08: backups B0–B2 verified, B0 restore rehearsed in the simulator, baseline and candidate installed on the owner's iPhone, collection and history intact, catalogs activated, no new defects. Not tested, deferred by the owner to pre-release acceptance: the offline fresh-install drill, extended memory testing, device benchmarking, and the final-configuration check after D4 and D5. See the [device record](../release/stage-3-acceptance.md#device-record-fill-in-during-the-run). |
| 4.0–4.9 · Magic builder, ledger, reader, seed, channel, pricing, Browse, scan, publication | Complete | #125–#127 are on `main`. The ledger (8,556 rows, every row dispositioned), D9 holds, daily refresh and outage reporting landed in #127. Seed growth was 3.42%, with no cold-launch regression in the simulator measurements. |
| 4.10 · Magic cutover and acceptance | Complete, initial device evidence waived | [#129](https://github.com/Razorback2424/CardScanner/pull/129) activated `remote-authority` on December 7. Shadow parity is automated in `magic-catalog.yml`. The O2 waiver applies to this initial activation. |
| P5 · Scryfall data rules | Owner decision recorded, one question open | [Assessment](offline-catalog-delivery-stage-4.md#p5--scryfall-data-rules-assessment-owner-2026-12-06). Public redistribution of processed catalog files is still ambiguous. |
| Stage 5 · `scripts/publish_catalog.py <game>` plus one reusable workflow, with price publication separate | Partial | The shared tool published Yu-Gi-Oh! revisions 2 and 3 and Lorcana revision 1 (Actions or the local fallback, #150). Magic's daily refresh uses it. One Piece joined in #141 and Pokémon in #160. Price publication runs separately in `market-price-publication.yml` (#163); it is operationally complete once its first scheduled run verifies R2 delivery, cache and the Firebase backup. |
| Stage 5 · remove superseded code, formats, caches, workflows and migration config | Partial | Done: the standalone Yu-Gi-Oh! v2 publisher (#147) and Lorcana's duplicate plain catalog and local-review delivery code in Release (#153). Magic D3 (#154 and #158). Yu-Gi-Oh! D2 (#157). Lorcana D4 (the v1 coordinator, release store, update client and envelope types; review routes moved to an in-memory source). Outstanding: One Piece and Pokémon D4 after their activations, D5. Shared v1 infrastructure stays until One Piece and Pokémon have migrated. |
| Stage 5 · `docs/catalog-delivery.md`, with per-game hosting docs archived | Partial | The [reference](../catalog-delivery.md) is on `main`. The per-game Hosting sections are still the operating instructions while Hosting serves as rollback, so they are archived with D6. |

**Baseline versus regression.** One failure in the #127 CI run, `JustTCGContractTests.testExactMagicProductLookupAcrossAllReviewedReleaseFamilies`, was an interaction with the ported D9 table, not a baseline failure. The contract test now runs with an empty hold table. A new test pins the hold for the ten reviewed proofs the ledger flags (`4f97b619`); those ten rows are listed for the next ledger pass. The known full-suite baseline failures (LR03 centering, StoreKit and others) are tracked in the [documentation audit](documentation_audit.md) and are not migration regressions.

## PR sequence

Each PR leaves `main` releasable. Every PR runs:
- full-catalog parity on CI;
- focused `TradingCardScanner-ProfileLocal` tests for the changed classes;
- `scripts/tests`;
- the Release gate.

PRs that change a game's catalog format also need:
- the collection upgrade test;
- the failure drills (fresh offline install, upgrade, corrupt download, interrupted activation, low disk, provider 509 or timeout);
- bundle growth ≤ 5%;
- replaceable data < 300 MB, including the update peak;
- no cold-launch regression.

The budgets are measured on the simulator and labelled as such. The device gate is a separate owner item.

### Track A · activate Yu-Gi-Oh! and Magic (now)

| PR | Content | Depends on | Acceptance | Owner action |
| --- | --- | --- | --- | --- |
| A1 · #127 | Readiness port, activation guard, ScanStash user agent, P5 and rollback docs | — | CI green (ios-catalog rerun after `4f97b619`) | Merge |
| A2 · #128 | Yu-Gi-Oh! `remoteAuthority` | A1 | Release gate shows the activated values; the drill and parity tests pass | Approve activation (O1); device gate or waiver (O2) |
| A3 · #129 | Magic `remote-authority` | A1 | As A2; the Magic activation tests pass | Approve activation (O1); device gate or waiver (O2) |

A2 and A3 are independent. Each reverts on its own.

### Track B · Yu-Gi-Oh! recovery (before any Yu-Gi-Oh! legacy removal)

**Complete.** B1–B3 are on `main`; #142 closed the track on 2026-12-07.

| PR | Content | Acceptance |
| --- | --- | --- |
| B1 | **v2 corrective publication.** `yugioh_catalog_v2.py build` prepares revision N+1 and `publish_catalog.py yugioh` verifies the signed candidate and publishes it to R2. `catalog_roll_forward.py` stays v1-only. | The app verifies the transition, with all prior printing identities preserved and a capture date that does not go backwards. A publisher dry run verifies the signed tree. |
| B2 | **Bundled-seed refresh.** The app can bundle the signed v2 tree of an approved hosted revision. The bootstrap then trusts that signed manifest, verified against the production pin, as its anchor. The v1 `legacyV1AnchorSHA256` path stays valid for revision 1. | Native tests cover several cases: launching fresh offline from a refreshed seed, upgrading from a revision-1 install, and hosted revisions at, above and below the seed's revision. The parity, bundle and cold-launch gates pass. |
| B3 | **Owned-printing compatibility check.** A tool and CI step fail a publication, or a rollback revert, when any printing in the collection baseline, or in a supplied redacted ID list, would stop resolving in the target catalog. | Unit tests cover both outcomes; the check is wired into the Yu-Gi-Oh! publication workflow. |

### Track C · Stage 3.8 and 3.9 rollouts (one game at a time)

Each game follows the Yu-Gi-Oh! pattern:
1. A builder that uses `catalog_sharding.py`.
2. A dedicated signing key and pin. Generating the key is owner action O4.
3. The bundled v2 seed.
4. A reader and adapter that keep the game-specific logic.
5. A shadow, validation-only mode, then remote authority.
6. Parity, the upgrade test and the drills.
7. Publication.
8. An activation PR that needs owner approval.

The order puts the lowest risk first:

| PR group | Game | Notes |
| --- | --- | --- |
| C1 | Lorcana | No hosted channel exists, so there is nothing to transition. Pins 3,576 holdable printings. |
| C2 | One Piece | Moves from the signed v1 envelope. Every certified printing, the event-stamp and premium-reprint decisions, and marketplace mappings must carry over exactly. The v1 envelope keeps being served through its rollback window. The One Piece memory candidates (#98, #99, #106, #109) mostly target the v1 envelope this replaces; see O3. |
| C3 | Pokémon | Moves from the v1 pointer and snapshot. Brings `finish-coverage.json` and the finish certifications (battle decks, Delta Reign, prize packs, McDonald's) into the channel. TCGdex stays the price provider. The price-authority and scanner-band integration branch stays separate. |
| C4 | Stage 3 sign-off | Bundle and storage totals across all five games, plus the device protocol (O2). |

#### C1 · Lorcana status (2026-12-07)

Implementation [#139](https://github.com/Razorback2424/CardScanner/pull/139), production pin [#149](https://github.com/Razorback2424/CardScanner/pull/149) and the local publisher's seed anchor fix [#150](https://github.com/Razorback2424/CardScanner/pull/150) are merged.

**Done (steps 1–6):**
- **Builder.** `scripts/lorcana_catalog_v2.py` shards the reviewed seed (`discovery.json` plus `market.json`) with `catalog_sharding.py`. It writes a metadata shard, a canonical-card shard, the exact `discovery.json` bytes as a supplement, and one shard per provider set code: 20 shards in all. There is no hosted v1 to transition from. Approved revision 1 anchors to the app's generated bundled manifest through `checkpointBaseSHA256`. Revision N + 1 names its parent and is refused when it breaks the app's `LorcanaPhysicalCatalog.validateTransition` rules. `catalog_parity.py lorcana` now reads v2 trees, published manifests and the app seed.
- **Production pin.** `LorcanaCatalogV2Keys.productionPins` includes `lorcana-production-2026-12-07-01`. The owner signed revision 1 with its dedicated key.
- **Seed.** The "Generate Lorcana v2 Seed" build phase writes `LorcanaCatalogV2Seed`: the unsigned bundled manifest plus raw-DEFLATE shards, as Magic's seed does. The plain `LorcanaCatalogSeed` stays bundled and remains the authority until activation and the D4 removal. Simulator Debug app: 739,572 KB → 741,424 KB, **+0.25%** (simulator).
- **Reader and modes.** `LorcanaCatalogV2` rebuilds the same records and hands them to the unchanged `LorcanaDiscoveryCatalog`. The seed reproduces the plain catalog's discovery and registry generations exactly. `LorcanaCatalogV2Coordinator` can run `shadowValidation`, which downloads and checks revisions without installing them. Production uses `remoteAuthority` and installs a revision only after the collection accepts it.
- **Gates.** Parity against the plain seed reports no change: 19 sets and 3,576 printings across the app seed, the tree and the published manifest. `CollectionPrintingBaselineTests` resolves all holdable Lorcana printings from both the plain seed and the v2 seed. `LorcanaCatalogV2Tests` covers the collection upgrade with an offline relaunch, plus these drills: fresh offline install, provider 509 and timeout, corrupt pointer, manifest and shard, unanchored and unpinned revisions, dropped printings, low disk, and interrupted activation reconciled on relaunch.

- **Seed refresh and ancestry.** A committed `LorcanaCatalogSeed/hosted-manifest.json` (an approved hosted revision's signed manifest) makes the build bundle that exact envelope, and the build fails unless the committed seed rebuilds its payload exactly. The app verifies it against the production pin and treats its revision as the baseline: an older revision never installs, a stored older revision is superseded, and a pointer naming the bundled revision downloads nothing. Every revision carries all earlier revisions in `ancestors` and keeps the generated seed's `checkpointBaseSHA256`, so installs anchored to either seed keep updating. Python and Swift tests cover the generated-seed install upgrading to a refreshed app, a fresh install of the refreshed app, rollback refusal and an unpinned bundled signature.
- **No double decode.** In remote authority the launch prewarm and registration use only the v2 seed (`LorcanaCatalogV2Seed.main`); the plain catalog is never decoded. Shadow validation and v2-off keep the plain catalog as authority and prewarm it, as before. Without a production pin, authority mode falls back to the plain catalog, and the prewarm follows that.
- **Release cleanup (D4, part).** [#153](https://github.com/Razorback2424/CardScanner/pull/153) removed the duplicate plain Lorcana catalog and the local-review delivery code from Release and ReleaseLocal. Debug keeps the parity inputs and review fixtures on purpose.
- **Shared publication (D1).** Stacked on #138: `publish_catalog.py lorcana` (pin read from `LorcanaCatalogV2Keys.productionPins`, refusing while empty; anchor from `lorcana_catalog_v2.py anchor`, so a refreshed seed is picked up; no genesis), `lorcana/v2` in the R2 publisher and cache purge namespaces, Lorcana shard-content validation in `validate_sharded_catalog_content`, and `lorcana` in `catalog-publication.yml`. No Lorcana-specific workflow.
- **Integration against main.** The shared publisher contains Lorcana support
  and independently verifies the original Yu-Gi-Oh! revision 1 anchor.
  ProfileLocal simulator tests at `92f50afb` recorded 257 tests, zero failures
  and seven skips in the Lorcana and shared-channel selection. This included
  the signed-seed refresh, ancestry, authority-only decode, offline upgrade
  and failure drills. The subsequent main merge changes no app or test source.
- **Measurements (simulator only, Debug builds, iPhone 17 simulator on iOS 27.0; no device timing).**
  - Cold launch, v2 off against the pre-C1 app, 1 uncounted warm-up plus 6 launches each, first log entry to `Launch.bind`: median 6,585 ms (range 5,203–10,084) before and 5,806 ms (5,198–8,103) after, inside the run-to-run spread. `Launch.catalogPrepare game=lorcana`: median 511 ms before and 464 ms after. One Piece's preparation (about 6 s here) is the critical path, not Lorcana.
  - Lorcana decode, 5 decodes per process, two processes each (`LorcanaCatalogV2BenchmarkTests`, opt-in): plain catalog median 1,392 and 1,370 ms, footprint +357 and +370 MB; v2 seed (inflate, verify, decode) 1,314 and 1,325 ms, +324 and +339 MB. The seed costs no more than the plain catalog, so authority mode is no slower than today once the double decode is gone. The footprint figures include allocator retention across the five decodes and are for comparison only.
  - Replaceable storage: 14.5 MB with one revision active and 29.1 MB at the update peak (active plus a fully changed staged revision), far below 300 MB.
  - Bundle: +0.25%, unchanged.
- **ProfileLocal Release simulator verification.** The pre-C1 app was
  249,582,886 logical bytes and the C1 app was 251,417,509 logical bytes
  (`c33a64ea`), an increase of 0.735%. The 20 compressed seed shards and
  manifest occupy 1,598,067 bundled bytes. The Release seed manifest lists
  15,181,354 decoded shard bytes per generation, or 30,362,708 bytes for two
  full generations before store metadata. The packaged Release seed passed
  full parity against the plain source with 19 sets and 3,576 printings.
  With v2 off, five cold launches per build measured first app log to the
  first completion of `Launch.contentViewInit`. The first pass medians were
  3,490 ms baseline and 4,191 ms C1. The reverse-order repeat was 4,427 ms
  baseline and 4,303 ms C1. One repeat C1 launch emitted no marker during
  the 16-second collection window and was rerun. The first-pass increase
  did not reproduce. These measurements cover content-view initialization in
  Release on the simulator. The signed authority mode and physical-device
  protocol remain activation gates.

**Publication.** The owner approved asset `847051842` after the formal local dry run from `782ba5a6`. Publication uploaded 20 shards, the signed manifest and the pointer. Both hosts passed signature, bundled-anchor, object hash and cache checks. Thaw restored all five workflows and deployment environments.

**Activation.** The owner approved [#151](https://github.com/Razorback2424/CardScanner/pull/151) and explicitly waived Lorcana's physical-device gate. The PR passed all ten focused Swift tests and all four production-configuration checks before merging at `43d0686f`. Device cold launch and memory remain unmeasured. One Piece, Pokémon and Stage 3 still require their own device evidence or waivers. The data-use questions below remain public-release blockers.

#### C2 · One Piece status (2026-12-08)

[#141](https://github.com/Razorback2424/CardScanner/pull/141) holds steps 1 and 3–6; publication and activation remain.

- **Baseline.** The app bundled signed revision 4 while production served revision 9, so a v2 genesis built from the bundled file would have moved installs backwards. #141 bundles the exact signed revision 9 envelope (`5fe6bcd0…`, 7,031 printings, 2,969 canonical cards). The CI parity step accepts the revision 4 → 9 changes through an exact-digest allowlist: no printing, card or product is removed. The seed holds marketplace mappings but no price values, the same kind of data revision 4 carried (O6).
- **Builder.** `one_piece_catalog_v2.py` writes 67 shards (62 sets) and rebuilds the signed payload exactly. `candidate` writes the approved, unsigned revision 1 anchored to the bundled seed. `catalog_parity.py one-piece` reads v2 trees.
- **Seed.** A build phase generates `OnePieceCatalogV2Seed`; a committed `hosted-manifest.json` makes it bundle that exact signed manifest.
- **Reader and modes.** `OnePieceCatalogV2` reassembles the unchanged `OnePieceCatalogRelease` and validates it with the existing candidate validator. With `ONE_PIECE_CATALOG_V2_ROLLOUT_MODE` unset, v1 stays authority. Shadow validation keeps v1 as authority and decodes only v1; remote authority decodes only the v2 seed and refuses to start without a signed seed. The v2 pin refuses the v1 production key.
- **Gates (simulator).** `OnePieceCatalogV2Tests` covers the cutover of an existing collection, including raw and PSA-graded rows and a managed quote, with an offline relaunch. It also runs these drills: fresh offline install; provider 509 and timeout; corrupt pointer, manifest and shard; unanchored and unpinned revisions; a dropped set; low disk; interrupted activation reconciled on relaunch; signed-seed refresh and ancestry. Results and measurements are in #141.
- **Price scope.** Prices stay bound to `one-piece/v1` until activation. After it, price preparation captures `one-piece/v2` (`capture-r2-scopes --one-piece-v2`). Quotes are keyed by printing and mapping identity, which the transition preserves.
- **Remaining.** The O4 pin is committed (`one-piece-production-v2-2026-12-08-01`). Still to do: revision 1 signing (owner), dry run and publication ([production handoff](offline-catalog-production-handoff.md), One Piece section added in #141); the signed seed; activation (O1); the device gate or a waiver (O2). The two Sleeptids OP18-093 exceptions stay ordinary maintenance.

#### C3 · Pokémon preparation

[#140](https://github.com/Razorback2424/CardScanner/pull/140) recorded the carry-over contract; this section supersedes its text.

- **Today's delivery.** A signed `v1/current.json` pointer (`PokemonCatalogUpdateClient`), the bundled `PokemonCatalogRelease/` (signed release plus `pokemon-catalog-snapshot.json`) and `PokemonChecklistSnapshot/` (checklists, finish coverage, finish minimums, legacy finish evidence, reviewed artwork and energy lists).
- **Baseline at `782ba5a6`.** 157 checklist sets and 32,428 printing and finish rows; 78 signed snapshot sets and 6,943 signed printing inputs; `finish-coverage.json` SHA-256 `ab6094ca0dcd27f8f68620835b001c6af6e838200b608719dd82e9f7d011e9ef`. These figures are a baseline, not a freeze: reconcile them against the final migration baseline.
- **Carry over unchanged.** Every holdable printing ID, the finish certifications and `finish-coverage.json`, the battle deck, Delta Reign, prize pack and McDonald's decisions, and the marketplace mappings. TCGdex stays the price provider; the catalog embeds no TCGCSV prices.
- **Separation.** The price-authority and scanner-band integration branch and the owner's uncommitted `Config/PokemonCatalogProduction.xcconfig` stay out of C3, which starts from a clean branch.
- **Reader and bootstrap (C3).** `PokemonCatalogV2` reassembles the signed release, snapshot and checklist directory from shards and checks them against the v1 registry. `PokemonCatalogV2Bootstrap` keeps v2 off unless `POKEMON_CATALOG_V2_ROLLOUT_MODE` is set and a dedicated `pokemon-production-v2-…` key is pinned; it refuses the v1 key and refuses remote authority without a signed seed. Shadow mode validates hosted revisions after the v1 refresh and installs nothing. Remote authority installs a newer release with its checklist snapshot and caches it by manifest SHA-256, so launch does not decode shards.
- **Checklist files (C3 checklists).** `PokemonCatalogAssets` writes the seed's, or the installed revision's, checklist directory, finish evidence and the five finish certifications once to Application Support, keyed by manifest SHA-256, and every Pokémon reader uses them. Shards carry those files as exact text, because finish evidence pins the SHA-256 of specific checklist files. Under remote authority a revision that changes them is installed for the next launch, when the files and the registry switch together. The app no longer bundles `PokemonChecklistSnapshot/`, the v1 snapshot or the certification files; the seed keeps the signed v1 release envelope as the v1 baseline and rollback anchor. The repository copies stay as v1 publisher inputs until activation.
- **Release acceptance (C3 checklists, ReleaseLocal, simulator, 2026-12-08).** Measured against the original gates on matched ReleaseLocal builds of `main` (`b7ff4fa6`) and C3:
  - **Bundle:** 289,792 KB → 270,628 KB, −6.6%. The seed adds 1,732 KB and the removed v1 copies take away about 20.9 MB.
  - **Cold launch:** first startup log to `Launch.contentViewInit`. Two rounds of one fresh-install launch plus six cold launches per build, in alternating order. Median 3,423 ms on `main` (range 3,231–6,521) and 3,382 ms on C3 (range 3,220–3,621). Within each round the build measured second was slower, so the 12-launch medians show no regression.
  - **One-time materialization (first launch of a revision):** 0.898 s and 0.903 s in the two rounds. This writes the seed's 19,316 KB of checklist, finish and certification files. It runs off the main thread from `PokemonCatalogAssets.prepare()`, and that launch reached content initialization in 2,425 ms and 2,525 ms.
  - **Later launches:** the assets resolve from the existing directory in 9–11 ms.
  - **Replaceable storage:** 19.3 MB for the active asset directory, with the other directories pruned. At an update peak under remote authority there are two asset directories plus the active and staged shard sets, about 2 × 19.3 + 2 × 22.1 ≈ 83 MB. That figure is computed, not measured, and is far below 300 MB.
  - Device cold launch, memory and storage are part of Pokémon's device gate (O2) and remain unmeasured.
- **Remaining.** O4 key and pin (owner); revision 1 signing of the regenerated candidate, dry run and publication ([production handoff](offline-catalog-production-handoff.md#pokémon-v2-revision-1)); the signed seed; activation (O1) after One Piece activation; the device gate or a waiver (O2).

### Track D · Stage 5 consolidation

| PR | Content | Gate |
| --- | --- | --- |
| D1 | `scripts/publish_catalog.py <game> [--local]` plus one reusable `catalog-publication.yml`. It starts with Yu-Gi-Oh! and Magic; each later game joins when its Track C group lands. Price publication becomes its own small workflow. | The old per-game workflow is removed only after the new one has published that game at least once. |
| D2 | Yu-Gi-Oh! legacy removal: the v1 coordinator path, its rollout mode, and the v1 hosted delivery and price-scope reads. | Requires A2 merged, Track B done, and one corrective publication rehearsed. Owner approval (destructive). |
| D3 | Magic legacy removal: the `legacy-live` and `remote-validation-only` modes, the `MagicCatalogCoordinator` v1 release store and update client, and shadow parity. | Requires A3 merged and the device gate or waiver. Owner approval. |
| D4 | Per-game removals for Lorcana, One Piece and Pokémon after each C group: the superseded coordinators, release stores, update clients and envelope types. | Owner approval for each. |
| D5 | Shared v1 infrastructure: `SignedCatalogReleaseStore`, `SignedCatalogUpdateClient`, v1 envelope types and `restore_*` hosting scripts. | Only after D4 for every v1 game, plus an inventory of the historical releases that clients, ancestry chains and audit evidence still need. |
| D6 | Retire Firebase Hosting: the `firebase-rollback-v2` gate option, `r2-rollback-readiness.yml`, and the hosting deploy paths. Functions, Firestore and App Check stay. | Not before 2027-01-05. Requires a dependency sweep with no hosting references left and owner approval (O5). Historical releases are kept or exported per the inventory. The dependency sweep and inventory are in [Hosting retirement inventory](hosting-retirement-inventory.md) (2026-12-08). |
| D7 | `docs/catalog-delivery.md` covering format, paths, cache rules, publication, keys, freshness tiers, budgets, rollback and a per-game table. Older per-game hosting sections are archived under `docs/legacy/`. | Lands with D1 and is updated by each later D PR. |

**D2 status (2026-12-08).** The standalone v1 coordinator, its
`yugioh/v1` delivery request and the shadow-validation source that paired
it with v2 are removed. `YuGiOhCatalogBootstrap` keeps only the pinned-key
and canonical-origin parsing that the v2 bootstrap uses. With v2 off, the
app runs from the bundled seed. Kept on purpose: the read of an installed v1
release (`legacyV1StoreRootURL`, `YuGiOhCandidateReleaseStore`), which
protects installs holding a newer v1 revision than the bundled seed; the
original publication anchor and ancestor checks; and the v1 envelope types
the hosted rollback depends on. The `yugioh/v1/market-price-scope.json` path
stays for v1 rollback clients. Since #174 the Firebase backup keeps R2's
verified copy rather than projecting it from the bundled seed, which has moved
on to v2 revisions. Removing it is a price-workflow change for D5, not D2. The `yugioh/v1` hosting,
restore and rollback scripts belong to D5 and D6.

**D3 status (2026-12-08).** The owner approved D3. [#154](https://github.com/Razorback2424/CardScanner/pull/154)
merged first. It made Release always use v2 authority and moved shadow parity
into `catalog_parity.py magic`, which fails on any Browse, scan or routing
mismatch. The completion PR then removed the rest. That covers the
`legacy-live` and `remote-validation-only` modes, the Magic v1 release store
and update client, and the in-app shadow parity ledger and diagnostics export
field. It also removed their callers in Browse, scan, routing and runtime
registration. Magic now answers from the signed v2 catalog, or from bundled set
metadata when v2 is off or its seed fails to load. Kept:
`MagicCatalogV2Coordinator`'s shadow mode, which the delivery drills use as a
harness; the v1 envelope types and signature verifier (D5); the
`MAGIC_CATALOG_ROLLOUT_MODE` setting the release gate checks; and the Firebase
rollback inputs for the hosting sweep (D6).

**D1/D7 progress (2026-12-07).**

Yu-Gi-Oh! revision 2 published successfully through the shared workflow
([production run 47870860212](https://github.com/Razorback2424/CardScanner/actions/runs/47870860212),
[approved dry run 47867002219](https://github.com/Razorback2424/CardScanner/actions/runs/47867002219)).
This satisfied the operational gate. [#147](https://github.com/Razorback2424/CardScanner/pull/147)
retired the standalone publisher.
Both hosts serve Yu-Gi-Oh! revision 3. Comparing all three signed trees
confirmed that revision 3 restored 149 exact historical quotes. The
independently reviewed Unlimited Inaba White Rabbit evidence is the sole
approved exception. [#142](https://github.com/Razorback2424/CardScanner/pull/142)
bundles the signed revision 3 seed and closes Track B. ProfileLocal ran 76
focused tests with zero failures and one live-price skip. The matched ReleaseLocal
simulator bundle grew 0.046% and median launch to content initialization was
4.970 s before and 4.863 s after. D2 still requires separate cleanup approval.

On 2026-12-09 Yu-Gi-Oh! revision 4 added the compact price scope (N3) as
one new metadata shard; printings are unchanged (689 sets, 48,059
printings). It was published through the shared workflow
([approved dry run 48405332040](https://github.com/Razorback2424/CardScanner/actions/runs/48405332040),
[production run 48406342612](https://github.com/Razorback2424/CardScanner/actions/runs/48406342612))
and is now the bundled seed. See the
[production handoff](offline-catalog-production-handoff.md#yu-gi-oh-revision-4).

The [production handoff](offline-catalog-production-handoff.md) records the
completed publications and their original inputs. One Piece revision 9 and its
price scope match on R2 and Firebase Hosting. The [strict rollback-readiness run](https://github.com/Razorback2424/CardScanner/actions/runs/47938217819) passed all three jobs. C2 can proceed using this signed release.

Done:
- [`docs/catalog-delivery.md`](../catalog-delivery.md), the shared publishing tool `scripts/publish_catalog.py` and the shared workflow `catalog-publication.yml` cover Yu-Gi-Oh! and Magic.
- Magic's daily R2 publish step calls the tool.

Change from the plan: the tool has no `--local` flag. Its commands run the same locally and in Actions, so a flag would add nothing.

Added 2026-12-07, owner-approved: local publication is a permanent supported fallback, for when Actions runners are unavailable or GitHub leaves runs queued that it will not cancel or delete. `scripts/publish_catalog_locally.sh` runs the existing workflow steps on the owner's Mac. It keeps the same approval, signed-input, ancestry, pointer-last and verification guards. A recorded GitHub write freeze replaces the Actions concurrency group. The procedure is in [Catalog delivery](../catalog-delivery.md#publication).

Still open:
- The first successful scheduled execution of [`market-price-publication.yml`](../../.github/workflows/market-price-publication.yml). The combined manual run passed primary R2 verification. Firebase and rollback verification for that build are tracked in the [remediation ledger](migration-remediation-ledger.md). The Yu-Gi-Oh! price projection verifies the pointer and manifest Ed25519 signatures and the shards named by the manifest. Compact metadata support is merged in #195. Revision 4, live since 2026-12-09, supplies the compact projection. The legacy `yugioh/v1/market-price-scope.json` remains on R2 and in Firebase until D5.
- Archiving the per-game hosting sections under `docs/legacy/`.

## Owner decisions and actions

| ID | Item | Needed before |
| --- | --- | --- |
| O1 | Approve each activation. Yu-Gi-Oh! (#128), Magic (#129), Lorcana (#151), One Piece (#168) and Pokémon (#169) are approved and merged. | Done |
| O2 | Device gate: run the November 30 protocol or record a separate explicit waiver. Yu-Gi-Oh!, Magic and Lorcana have their recorded waivers. One Piece and Pokémon passed a reduced device acceptance on 2026-12-08; the owner deferred the rest to pre-release acceptance. | Pre-release acceptance |
| O3 | 3.6 memory candidates. Recommendation: close the One Piece candidates (#98, #99, #106, #109) as superseded by C2. Keep the Yu-Gi-Oh! ones (#96, #97, #103) closed unless the device protocol shows memory pressure or termination. Close #110 as a validation branch. | Before C2 starts |
| O4 | Dedicated production signing keys and pins for Lorcana, One Piece v2 and Pokémon v2. Generated and held by the owner; never committed. | Each C group's publication |
| O5 | Approve Firebase Hosting retirement after the window, plus the [historical-release inventory](hosting-retirement-inventory.md) | D6 |
| O6 | **Data-use questions (not verified compliance).** Scryfall: public redistribution of processed catalog files (P5). TCGCSV: commercial licensing for mirrored prices; no new bundled TCGCSV snapshots ship meanwhile. YGOPRODeck, Lorcast and TCGdex: the catalog data terms for redistributed signed shards were not reviewed in this pass. | Before public release; not a blocker for single-user activation |
| O7 | The ten Magic ledger rows that disagree with the reviewed direct-product proofs (Stage 4, owner item 4) | Next ledger pass |

### Decisions recorded 2026-12-06

The owner approved O1 and waived O2, and delegated O3–O7 to the project manager under the guiding principle.

- **O1 · approved and merged 2026-12-07.** #127, then #128 (Yu-Gi-Oh!) and #129 (Magic), each as its own merge commit so either can be reverted alone. At the owner's direction they merged on local test evidence while the slow `ios-catalog` reruns were still pending. Every other check had passed, and the earlier runs showed only a known centering timing flake and two job timeouts with no test failures.
- **O2 · December 6 waiver for A2 and A3.** The waiver covered the initial Yu-Gi-Oh! and Magic activations. The separate December 7 Lorcana waiver is recorded under C1. Physical-device readiness remains unmeasured for those activations.
- **O3 · closed, not merged.** The One Piece candidates (#98, #99, #106, #109) close as superseded by C2. The Yu-Gi-Oh! candidates (#96, #97, #103) close as deferred and reopen only if device testing shows memory pressure or termination. #110 closes as a validation branch. The branches stay.
- **O4 · generated per game at publication.** Each Track C group gets a dedicated production key when its first publication is ready. This follows the Magic and Yu-Gi-Oh! precedent: the private half goes only to the publishing secret and an owner-held offline backup, and only the public pin is committed. The owner is told where the backup is before the first signed publication.
- **O5 · conditionally approved.** Retire Firebase Hosting no earlier than 2027-01-05, and only after the dependency sweep finds no remaining hosting references. Historical releases are exported to an archive before shutdown and are not deleted. Functions, Firestore and App Check stay. The sweep and inventory are reported before the hosting site is disabled.
- **O6 · Lorcana finding (2026-12-07, not a compliance claim).** The shipped Lorcana catalog does not use Lorcast. Lorcast feeds only the offline review capture `capture_lorcana_sources.py`. The catalog's sources are LorcanaJSON (card records), TCGCSV category 71 (products and market mappings, already an open O6 question), and image URLs on the Ravensburger and TCGplayer CDNs, which the catalog links to but does not copy.
  - **LorcanaJSON:** its repository is MIT-licensed, but the README says the repository holds only the generator code. The site states no license for the data files.
  - **Lorcast:** the API documentation encourages caching but says nothing about redistribution.
  - **Ravensburger:** both LorcanaJSON and Lorcast say they operate under Ravensburger's Community Code. That policy (effective 2023-05-10) is a conduct policy and grants no data or image licence. Both sites also say they are "expressly prohibited from charging you to use or access this content".
  - **Result:** no reviewed source grants redistribution of the derived signed shards. Before Lorcana's public release, ask LorcanaJSON (and Ravensburger, for card text and images) in writing, alongside the open TCGCSV question. Single-user activation is not blocked.
- **O6 · proceed, with checks before public release.** Activation proceeds; the open questions block public release, not activation. Before public release, request written clarification from Scryfall on public processed catalog files and from TCGCSV on commercial use. The owner sends both requests from drafts. Each Track C game includes a review of its source's terms (Lorcast, TCGdex, and YGOPRODeck for the Yu-Gi-Oh! source) before its publication. Meanwhile no new bundled TCGCSV snapshots ship.
- **O7 · keep the holds; resolve each row on evidence.** The ten rows stay held, so no vendor lookup runs for them. This trades a little price coverage for never showing a wrong product's price. In the next ledger pass, each row is checked against the TCGplayer product page and Scryfall's mapping. Whichever source the evidence supports wins: the reviewed proof or the ledger row is corrected, and the hold is lifted only for rows that resolve.
