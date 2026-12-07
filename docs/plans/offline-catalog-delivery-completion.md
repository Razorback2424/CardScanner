# Offline catalog delivery · completion plan

**Status** · current, 2026-12-06. Reconciled against `origin/main` after [PR #126](https://github.com/Razorback2424/CardScanner/pull/126), open PRs #96–#129, the `integration/pokemon-price-authority-and-scanner-band` branch, and the live `catalog.scan-stash.com` evidence in the [Stage 4 cutover reconciliation](offline-catalog-delivery-stage-4.md#cutover-reconciliation-against-main-2026-12-06). This document is the sequence to close the migration. The [delivery plan](offline-catalog-delivery-plan.md) and its stage documents still govern each requirement; nothing here redesigns them.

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
| 3.7 · Yu-Gi-Oh! recovery beyond revision 1 | Partial | B1 (revision M + 1 builder with the app's transition rules) and B3 (owned-printing count in the diagnostics export) merged in [#131](https://github.com/Razorback2424/CardScanner/pull/131). B2 (bundled-seed refresh, #133) is done. B3's publication check, `scripts/catalog_compatibility.py`, runs in the publication workflow; see [Rollback beyond revision 1](yugioh-v2-first-publication.md#rollback-beyond-revision-1). An owner-signed rehearsal of B1 and B2 remains. |
| 3.8 · Lorcana on the v2 channel | Outstanding | Bundled plain JSON; hosted updates have never been wired. |
| 3.8 · One Piece on the v2 channel | Outstanding | Live on the signed v1 envelope channel; the newest checked-in production candidate is `publisher/one-piece/production/revision-8`. |
| 3.9 · Pokémon on the v2 channel, including `finish-coverage.json` | Outstanding | Live on the signed v1 pointer and snapshot; the newest checked-in production payload is `publisher/pokemon/production/revision-25`. |
| 3.9 · Stage 3 budget and device sign-off | Outstanding | Needs the device protocol, or an explicit owner waiver for each stage. |
| 4.0–4.9 · Magic builder, ledger, reader, seed, channel, pricing, Browse, scan, publication | Complete or Ready | #125 and #126 are on `main`. The ledger (8,556 rows, every row dispositioned), D9 holds, daily refresh and outage reporting are in #127. Seed growth is 3.42%, with no cold-launch regression (simulator). |
| 4.10 · Magic cutover and acceptance | Ready | The activation is [#129](https://github.com/Razorback2424/CardScanner/pull/129). Shadow parity is automated in `magic-catalog.yml`. The device gate is owner item O2. |
| P5 · Scryfall data rules | Owner decision recorded, one question open | [Assessment](offline-catalog-delivery-stage-4.md#p5--scryfall-data-rules-assessment-owner-2026-12-06). Public redistribution of processed catalog files is still ambiguous. |
| Stage 5 · `scripts/publish_catalog.py <game>` plus one reusable workflow, with price publication separate | Outstanding | Each game has its own publication path today: `yugioh-v2-publication.yml`, `magic-catalog.yml`, `one-piece-catalog.yml`, `pokemon-catalog.yml`, and the price jobs in `yugioh-catalog.yml`. |
| Stage 5 · remove superseded code, formats, caches, workflows and migration config | Outstanding | Ordered per game below. Shared v1 infrastructure stays until One Piece and Pokémon have migrated. |
| Stage 5 · `docs/catalog-delivery.md`, with per-game hosting docs archived | Outstanding | — |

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

| PR | Content | Acceptance |
| --- | --- | --- |
| B1 | **v2 corrective publication.** `yugioh_v2_publication.py` (later `publish_catalog.py yugioh`) builds revision N+1 from a known-good revision's content. It uses the existing builder, signing and R2 publisher. `catalog_roll_forward.py` stays v1-only. | Script tests show three things. A bad revision N is followed by N+1 with N−1's printings. `YuGiOhCatalog.validateTransition` accepts N → N+1, so nothing is dropped or re-identified and capture dates don't go backwards. A publisher dry run verifies the signed tree. |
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

**C2 and C3 preparation (inventory, 2026-12-07, `main@5af87923`).** The shared parts are the builder (`catalog_sharding.py`), the bundled seed, the reader pattern from C1, and publication through `publish_catalog.py` and `catalog-publication.yml` (D1). Each group adds one `GAMES` entry and its namespace in `r2_catalog_publish.SHARDED_NAMESPACES` and `cloudflare_cache.PRIMARY_CATALOG_NAMESPACES`. Neither group adds its own publication workflow.

**C2 · One Piece.** Starts after Lorcana C1 and publication of the final approved signed One Piece v1 baseline. Revision 8 is live. [PR #146](https://github.com/Razorback2424/CardScanner/pull/146) rebuilt the certification candidate as revision 9, which is at the [protected signing gate](https://github.com/Razorback2424/CardScanner/actions/runs/47878028147). Build the v2 genesis from the final signed, published v1 release and carry its complete contents forward.
- The bundled seed is a signed v1 envelope (`OnePieceCatalogSeed/one-piece-catalog-release.json`, key `one-piece-production-2026-10-23-01`, revision 4). It holds:
  - the `registry`: canonical cards, printings, variants, appearances, artworks, products and corrections;
  - `observations` (16,294) and `inventories` (1,888);
  - `indexes`.
- Every registry record and its ID carries over unchanged. That includes the event-stamp and premium-reprint decisions and the marketplace product mappings.
- Fresh installs anchor to the bundled v1 envelope's digest. Test the transition to the v2 genesis from the live revision 8 and the final signed v1 baseline, including a populated collection upgrade.
- Market-price scopes are bound to `one-piece/v1` (`market_price_feeds.CATALOG_NAMESPACES`) and must be rebound to the v2 namespace in the same group.
- `one-piece/v1` keeps being served through its rollback window.

**C3 · Pokémon.** Starts after C2. The price-authority and scanner-band integration branch stays separate.
- Today's delivery has these parts:
  - a signed `v1/current.json` pointer (`PokemonCatalogUpdateClient`);
  - the bundled `PokemonCatalogRelease/` (a signed release plus `pokemon-catalog-snapshot.json`: 78 checklists, 6,525 card rarities);
  - `PokemonChecklistSnapshot/`, covering 157 sets plus finish coverage, finish minimums, legacy finish evidence, and reviewed artwork and energy lists.
- The finish certifications move into the channel unchanged, and so does every holdable printing ID. That includes the battle decks, Delta Reign, prize packs and McDonald's.
- TCGdex stays the price provider. Pokémon embeds no TCGCSV prices in the catalog. Review the catalog sources and the TCGdex price feed's terms under O6 before public release.
- The pin and rollout mode are in `Config/PokemonCatalogProduction.xcconfig`. The owner's working copy has uncommitted changes there, so C3 must start from a clean branch.

### Track D · Stage 5 consolidation

| PR | Content | Gate |
| --- | --- | --- |
| D1 | `scripts/publish_catalog.py <game> [--local]` plus one reusable `catalog-publication.yml`. It starts with Yu-Gi-Oh! and Magic; each later game joins when its Track C group lands. Price publication becomes its own small workflow. | The old per-game workflow is removed only after the new one has published that game at least once. |
| D2 | Yu-Gi-Oh! legacy removal: the v1 coordinator path, its rollout mode, and the v1 hosted delivery and price-scope reads. | Requires A2 merged, Track B done, and one corrective publication rehearsed. Owner approval (destructive). |
| D3 | Magic legacy removal: the `legacy-live` and `remote-validation-only` modes, the `MagicCatalogCoordinator` v1 release store and update client, and shadow parity. | Requires A3 merged and the device gate or waiver. Owner approval. |
| D4 | Per-game removals for Lorcana, One Piece and Pokémon after each C group: the superseded coordinators, release stores, update clients and envelope types. | Owner approval for each. |
| D5 | Shared v1 infrastructure: `SignedCatalogReleaseStore`, `SignedCatalogUpdateClient`, v1 envelope types and `restore_*` hosting scripts. | Only after D4 for every v1 game, plus an inventory of the historical releases that clients, ancestry chains and audit evidence still need. |
| D6 | Retire Firebase Hosting: the `firebase-rollback-v2` gate option, `r2-rollback-readiness.yml`, and the hosting deploy paths. Functions, Firestore and App Check stay. | Not before 2027-01-05. Requires a dependency sweep with no hosting references left and owner approval (O5). Historical releases are kept or exported per the inventory. |
| D7 | `docs/catalog-delivery.md` covering format, paths, cache rules, publication, keys, freshness tiers, budgets, rollback and a per-game table. Older per-game hosting sections are archived under `docs/legacy/`. | Lands with D1 and is updated by each later D PR. |

## Owner decisions and actions

| ID | Item | Needed before |
| --- | --- | --- |
| O1 | Approve each activation, Yu-Gi-Oh! (#128) and Magic (#129) | A2, A3 |
| O2 | Device gate: run the November 30 protocol, or explicitly waive it for this stage. This plan does not carry the December 6 waiver forward. | A2, A3, and each Track C activation |
| O3 | 3.6 memory candidates. Recommendation: close the One Piece candidates (#98, #99, #106, #109) as superseded by C2. Keep the Yu-Gi-Oh! ones (#96, #97, #103) closed unless the device protocol shows memory pressure or termination. Close #110 as a validation branch. | Before C2 starts |
| O4 | Dedicated production signing keys and pins for Lorcana, One Piece v2 and Pokémon v2. Generated and held by the owner; never committed. | Each C group's publication |
| O5 | Approve Firebase Hosting retirement after the window, plus the historical-release inventory | D6 |
| O6 | **Data-use questions (not verified compliance).** Scryfall: public redistribution of processed catalog files (P5). TCGCSV: commercial licensing for mirrored prices; no new bundled TCGCSV snapshots ship meanwhile. YGOPRODeck, Lorcast and TCGdex: the catalog data terms for redistributed signed shards were not reviewed in this pass. | Before public release; not a blocker for single-user activation |
| O7 | The ten Magic ledger rows that disagree with the reviewed direct-product proofs (Stage 4, owner item 4) | Next ledger pass |

### Decisions recorded 2026-12-06

The owner approved O1 and waived O2, and delegated O3–O7 to the project manager under the guiding principle.

- **O1 · approved and merged 2026-12-07.** #127, then #128 (Yu-Gi-Oh!) and #129 (Magic), each as its own merge commit so either can be reverted alone. At the owner's direction they merged on local test evidence while the slow `ios-catalog` reruns were still pending. Every other check had passed, and the earlier runs showed only a known centering timing flake and two job timeouts with no test failures.
- **O2 · waived for A2 and A3 only.** The November 30 device protocol is not required for the Yu-Gi-Oh! and Magic activations. The waiver does not extend to the Track C activations or the C4 sign-off. Each Track C activation needs the protocol or its own explicit waiver. No device evidence exists for these activations, so no physical-device readiness is claimed.
- **O3 · closed, not merged.** The One Piece candidates (#98, #99, #106, #109) close as superseded by C2. The Yu-Gi-Oh! candidates (#96, #97, #103) close as deferred and reopen only if device testing shows memory pressure or termination. #110 closes as a validation branch. The branches stay.
- **O4 · generated per game at publication.** Each Track C group gets a dedicated production key when its first publication is ready. This follows the Magic and Yu-Gi-Oh! precedent: the private half goes only to the publishing secret and an owner-held offline backup, and only the public pin is committed. The owner is told where the backup is before the first signed publication.
- **O5 · conditionally approved.** Retire Firebase Hosting no earlier than 2027-01-05, and only after the dependency sweep finds no remaining hosting references. Historical releases are exported to an archive before shutdown and are not deleted. Functions, Firestore and App Check stay. The sweep and inventory are reported before the hosting site is disabled.
- **O6 · proceed, with checks before public release.** Activation proceeds; the open questions block public release, not activation. Before public release, request written clarification from Scryfall on public processed catalog files and from TCGCSV on commercial use. The owner sends both requests from drafts. Each Track C game includes a review of its source's terms (Lorcast, TCGdex, and YGOPRODeck for the Yu-Gi-Oh! source) before its publication. Meanwhile no new bundled TCGCSV snapshots ship.
- **O7 · keep the holds; resolve each row on evidence.** The ten rows stay held, so no vendor lookup runs for them. This trades a little price coverage for never showing a wrong product's price. In the next ledger pass, each row is checked against the TCGplayer product page and Scryfall's mapping. Whichever source the evidence supports wins: the reviewed proof or the ledger row is corrected, and the hold is lifted only for rows that resolve.
