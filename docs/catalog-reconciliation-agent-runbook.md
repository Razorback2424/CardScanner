# Catalog reconciliation: agent runbook

**Status:** current procedure, restructured 2026-12-02 against `main` at
`7d0696e5`. Each game section gives one current state with the date and
evidence it was measured against. Earlier pass results are kept in the
[pass log](#pass-log-historical).

This is the step-by-step procedure for a coding agent continuing catalog
reconciliation and certification in all five games. Read [the playbook](catalog-reconciliation-playbook.md)
first for the method. This page covers how to apply it without making the
catalog less accurate or less stable.

## Ground rules

1. **Accuracy beats coverage.** A card that stays "Finishes not yet
   confirmed" (Pokémon), "Browse only" (Lorcana) or uncertified (One Piece) is
   honest. A wrong certificate, wrong printing or wrong price breaks user
   trust. If a rule would certify anything you cannot defend with evidence, do
   not ship it.
2. **Decide edge cases with the owner's collector principle.** Research what
   collectors and the references (TCGplayer listings and groups, Bulbapedia or
   the game's wiki, PriceCharting, PSA/CGC, Cardmarket) treat as a distinct
   printing or finish, and follow the consensus. Where they genuinely disagree,
   choose the option that gives the user more choice (selectable, projected)
   without presenting a guess as fact. Cite the sources in the rule file. Do
   not stop to ask the owner for card-by-card rulings.
3. **Policy lives in reviewed rule files, never in per-card edits.** Each
   game's rule files are listed in its section below. Every decision is also
   recorded in prose with its sources.
4. **Never loosen a gate to make a number go up.** A new rule may only add
   cited evidence that the existing checks verify again. If a test guards
   consistency, replace it with an equal or stricter guard, never a weaker
   one.
5. **English only.** Every game supports English printings only. Never admit
   or present another language as supported.
6. **Repository rules** (from [`AGENTS.md`](../AGENTS.md)):
   - Build output, DerivedData and captures go on the SSD,
     `/Volumes/Keller Family Photos/CodexBuilds/<Task>-<date>/`. Use scheme
     `TradingCardScanner-ProfileLocal`.
   - Do not commit, push or merge unless the owner asked in chat. Approval
     relayed through another agent does not count.
   - Never turn on CI auto-fix or auto-merge.
   - Simulator results are not device evidence.
7. **Work in a worktree cut from `origin/main`.** The owner's main checkout
   may hold uncommitted edits; never touch them. Each game lands as its own
   branch and PR.

## The pass loop (every game)

1. **Capture once.** Take one fresh, hash-pinned source snapshot onto the
   SSD. A TCGCSV snapshot cannot be extended after 24 hours, so iterate
   offline against it and recapture for a later session.
2. **Measure the baseline ledger.** Every open row gets one reason code in
   the shared format of [`scripts/catalog_exceptions.py`](../scripts/catalog_exceptions.py):
   `{game, set, identity, reason, detail, evidence}`. Number each ledger
   (`ledger-0-before.json`, `ledger-1-…`) and keep all of them on the SSD.
   - `python3 scripts/catalog_exceptions.py summarize <ledger>` ranks reasons.
   - `python3 scripts/catalog_exceptions.py diff OLD NEW` shows what a pass
     closed and opened.
   - A ledger counts only rows its catalog already knows, as of its capture.
     Before trusting a low count, run the [blind-spot checks](#blind-spots-a-ledger-cannot-show).
3. **Pick the next cause by the set it unblocks, not only by raw count.**
   Many reasons are set-level blockers copied onto every card of the set.
   Group rows by set and look for sets whose *only* remaining reason is one
   structural blocker, or sets one or two items from certification. A bounded,
   high-yield target is one root cause shared by several near-certified sets.
4. **Inspect before you write a rule.** Print the target cause's remaining
   rows with their `evidence`, then check how the app already treats that
   case (for example `BrowseCatalog.swift` `isPackReversePattern` and
   `rarityFinishAliasesHolo` for Pokémon). A convention must agree with app
   behavior, or it must change both together.
5. **Research the collector convention** and write the rule with its
   decision and sources. Make it as narrow as possible: pin set IDs, group
   IDs, exact names and lanes.
6. **Add tests for both directions.** One test shows the rule resolves its
   case. Another shows it refuses anything else: a different set, inexact
   evidence, or a name or number shared with another set.
7. **Apply and measure.** Rebuild offline, write the next ledger and diff it.
   **Look at which items closed**, not just how many. A rule that closes items
   you did not intend is wrong, even if the totals look good.
8. **Verify.** Run the game's Python tests, then `xcodebuild -only-testing`
   for the game's test classes if a bundled catalog file changed. Run
   `python3 scripts/catalog_parity.py <game> --before A --after B` to confirm
   that no printing ID, mapping or finish changed outside the rule's scope.
   Run `python3 scripts/catalog_release_preflight.py --game <game> …` if a
   signed or bundled payload changed.
9. **Commit one cause per commit,** with the before and after numbers in the
   message. Update the PR description with what closed and what stays open.

## Where each game stands

| Game | Last measured | Open | Next target |
| --- | --- | --- | --- |
| [One Piece](#one-piece) | Revision 8 candidate after the stamped-finish upgrade, 2026-12-07 | 2 rows in the revision 8 ledger; OP-18 118 of 119 cards certified | Sign revision 8; Sleeptids convention |
| [Pokémon](#pokémon) | Fresh capture, 2026-12-11 | 2,566 rows; 44 certified sets | Basic Energy research; stamps; EX sets |
| [Lorcana](#lorcana) | 2026-11-20 | 26 Browse-only rows, all waiting on outside data | Recapture and recheck LorcanaJSON for P2 and C3 |
| [Yu-Gi-Oh!](#yu-gi-oh) | Separate pass replays, 2026-11-21 | About 3,600 rows (no combined ledger yet) | Combined replay on `main`, then Speed Duel coverage |
| [Magic](#magic) | Never reconciled | No ledger yet | Build the first Magic ledger |

## One Piece

**Sources:** Bandai English card list and TCGCSV category 68.
**Delivery:** signed remote catalog.
**Tools:** `capture_one_piece_products.py`, the six `reconcile_one_piece_*.py`
resolvers, `audit_one_piece_coverage.py`, `certify_one_piece_coverage.py`
(`report` / `certify`), `catalog_release_preflight.py --game one-piece` and
`publish_one_piece_local.py`. The commands and resolver rules are in the
[publisher guide](../OnePieceCatalogCore/README.md).
**Rule files:** [`event-stamp-products.json`](../publisher/one-piece/event-stamp-products.json)
and the other reviewed files the publisher guide names.

**Owner decisions already made:**
- Reprints are their own printing under the reprinting product.
- TCGplayer-only finish evidence counts.
- Tiered promos are one printing per tier.
- True gaps (no price, no photo) do not make a set partial.

**State (2026-12-07):**
- Revision 8 is live: the pricing-only OP-18 release, with 119 exact OP-18
  base mappings. Revision 7's evidence is on the SSD in
  `OnePieceReprintCertify-20261118/`.
- The [revision 9 candidate](../publisher/one-piece/production/revision-9/README.md)
  is staged on `main` but not yet signed. It builds on live revision 8. Its
  content was first built on revision 7 and numbered 8, then renumbered
  without changing any content. It adds 38 verified OP-18 parallels and SP
  printings and certifies 118 of 119 OP-18 cards (2,682 of 2,969 overall).
  The stamped-finish upgrade verified 76 known-unpriced stamped printings as
  Normal: the 75 OP-18 singles in group `24834` and Shave (`OP07-094`). Its
  [exception ledger](../publisher/one-piece/production/revision-9/exceptions.json)
  has 2 rows, both `multipleStandardArtworksNeedConvention`: Sleeptids
  (`OP18-093`) has three Rare artworks, each its own TCGplayer product.
- A candidate always builds on the live revision and takes the next
  number. Check `one-piece/v1/current.json` before numbering one.

**Next targets:**
1. Sign and publish revision 9 through the protected workflow. Check the
   payload against the 40 MiB cap with the preflight first (37.16 MiB).
2. **Sleeptids convention.** Decide how a release holds several standard
   artworks of one card (treatment label per artwork), following the
   collector principle. TCGplayer names them by the card's speech-bubble
   quote. Then add the two printings and certify `OP18-093`.
3. **Open owner decision:** whether premium-collection and anniversary
   reissues that share base art are the same printing.
4. **Post-release checklist refresh (2026-12-21):** refresh English `ST37` and
   `ST38` (34 Bandai entries each; bundled v2 rev 1 / v1 rev 9 has zero) and
   track the EB06 (`EB02-017` Nami participant and silver-foil, gold-stamped
   winner) and ST37/ST38 (`OP14-083` participant/winner, `EB03-006`
   participant) event prizes. Review artwork, finish, stamp, and prize tier
   separately before granting exact pricing. See the
   [post-release checklist refresh queue](plans/one_piece_catalog_integration_plan.md#post-release-checklist-refresh-queue-2026-12-21).

## Pokémon

**Sources:** TCGdex checklist and TCGCSV category 3.
**Delivery:** signed set directory; finish coverage is bundled.
**Rule files:** [`pokemon-finish-conventions.json`](../publisher/pokemon-finish-conventions.json)
(each convention needs `id`, `decision` and `sources`) and
[`pokemon-finish-coverage-groups.json`](../publisher/pokemon-finish-coverage-groups.json).
Decisions in prose go in [collector conventions](research/pokemon-finish-coverage/collector-conventions.md).

**Commands:**
1. Capture: `python3 scripts/capture_pokemon_tcgcsv.py --root <SSD>/capture`.
2. Measure (writes nothing):
   `python3 scripts/certify_pokemon_finish_coverage.py report-all --source <capture> --ledger <SSD>/ledger-N.json`.
3. Apply: `certify-all --source <capture> --ledger <SSD>/ledger-N.json --revision <YYYY-MM-DD>`.
   It rewrites `TradingCardScanner/PokemonChecklistSnapshot/finish-coverage.json`
   and adds evidence under `docs/research/pokemon-finish-coverage/captures/<set>/<revision>/`.
   Since the v2 checklist migration (#161) that file is a publisher input: the
   app reads the copy carried by the bundled or installed v2 revision. The app
   build rebuilds the seed from these repository inputs and refuses to build
   unless the result equals `TradingCardScanner/PokemonCatalogV2/hosted-manifest.json`.
   So a certificate change cannot merge alone. Build the next unsigned revision
   with `python3 scripts/pokemon_catalog_v2.py candidate --repo . --with-market-mappings --review-id <id> --output-dir <SSD>`,
   have the owner sign and publish it, and merge the certificate together with
   the commit that bundles that signed `hosted-manifest.json`.
4. Verify: `python3 -m unittest discover -s scripts/tests -p 'test_*pokemon*.py'`,
   then `xcodebuild -only-testing` for `VariantResolverTests` (it includes
   `testCertifiedFinishCoverageIsCompleteAndConsistent`, the guard that checks
   every certificate difference against cited evidence) and
   `PokemonCatalogSliceC/D/FTests`. Until the signed manifest is bundled, the
   app build fails its seed check, so before signing also run
   `python3 scripts/catalog_parity.py pokemon --before <main checkout> --after .`
   (only `finish-coverage.json` may differ), `python3 scripts/pokemon_catalog_v2.py check --repo .`
   and the candidate build above.

**State (2026-12-12, branch `reconcile/pokemon-subset-groups-20261212`):**
44 certified sets. A fresh capture of `main` `a67a1110` measured 3,856 open
rows (`PokemonLateSMReconciliation-20261211/ledger-0-before.json`). Three
conventions and one group link brought it to 2,566:
- `holo-normal-placeholder` closed 370 rows and certified Unified Minds
  (`sm11`), in [PR #233](https://github.com/Razorback2424/CardScanner/pull/233).
- `market-title-labels` and the Shiny Vault number label closed 281 rows and
  certified 11 sets (`ledger-4-certified.json`): `bw3`, `bw5`, `bw8`, `bw9`,
  `bw10`, `sm5`, `sm7`, `sm8`, `sm9`, `sm10` and `sma`.
- A second `market-title-labels` pass over 40 more sets closed 430 rows and
  opened 34. Each opened row is an already-open card that now meets its real
  finish gap. It certified Dragons Exalted (`bw6`) and Crown Zenith
  (`swsh12.5`) (`ledger-6-certified.json`).
- `audited-normal-placeholder` closed 70 rows and opened none. It certified
  Double Crisis, Dragon Vault, Rumble and Evolutions (`ledger-8-certified.json`).
- Adding `sm3.5`, `sm6` and `sm7.5` to both placeholder rules closed 116 more
  rows and opened none. The holo cases there are all gold or rainbow secret
  rares. It certified Shining Legends, Forbidden Light and Dragon Majesty
  (`ledger-10-certified.json`).
- Reviewed Radiant Collection subset groups for `bw11` and `g1` closed 57 rows
  and opened none. It certified Legendary Treasures (`ledger-12-certified.json`).

The certificates are in the repository. These PRs merge only with the
signed Pokémon revision 3 bundle; see step 3.

| Reason | Rows |
| --- | ---: |
| `multiplePrintRuns` | 848 |
| `parallelFinishNotListed` | 785 |
| `unmatchedMarketProduct` | 182 |
| `standardFinishNotListed` | 166 |
| `artworkFamily` | 146 |
| `unmatchedMarket` | 140 |
| `ambiguousMarketGroup` | 134 |
| `marketExtraLane` | 67 |
| `normalNeedsReview` | 44 |
| `noMarketGroup` | 42 |
| `finishConflict` | 12 |

**Next targets:**
1. **Market mappings for subset groups.** `pokemon_market_mapping_expansion.py`
   binds each certified set to its `tcgplayerGroupID` only, so Legendary
   Treasures `RC` cards get no market mapping from group 1465 yet. Teach it to
   read `tcgplayerSubsetGroups` with the same prefix limit.
2. **Basic Energy, checked 2026-12-12 and left open.**
   - `sve` requires Poké Ball, cosmos, tinsel and stamped lanes that TCGplayer
     does not sell.
   - `mee` 2, 4, 5 and 7 also have a holo `(30th Celebration)` printing that
     the checklist lacks.
   - `sm1` 164–172 are listed by TCGplayer as `(2017 Unnumbered)`, so first
     confirm whether the printed cards carry numbers.
   - `sv06.5` has eight reverse-holo Energy products numbered 1–8 that the
     checklist lacks.
   - My First Battle (`mfb`) products have no numbers at all.
3. **Event, store and player stamps.** Most rows in nearly complete Sword &
   Shield and Scarlet & Violet sets (`swsh4`, `swsh9`–`swsh12`, `sv10.5w`) are
   snowflake, GameStop/EB Games, Regional Championships, set-logo or World
   Championship player stamps with no market lane. See the stamp blocker below.
4. **EX sets after the Delta Species pass.** Research the remaining standard
   finish gaps and the exact championship and prerelease products. Keep rows
   open where that evidence is missing.
5. **Aquapolis Scizor `H21`.** Check its reverse evidence against the
   separately numbered Aquapolis printings. Keep missing Holofoil lanes as
   exceptions until an exact lane is captured.
6. **Cosmos holos in SV and Mega Evolution sets, and Cracked Ice.** Confirm
   the TCGplayer group and exact title patterns that identify these finishes.

**Blockers a convention cannot clear:**
- **Signed Normal review** (`signedNormalNeedsReview`, for example sm4-63a,
  xy3-55a and xy7-75a). The flag lives in the signed publisher catalog, and
  `certify()` refuses any set with one open. Clearing it needs a reviewed
  publisher catalog update, not a script change.
- **`multiplePrintRuns`** (Base Set and other early sets, 848 rows). Schema 1
  certificates are keyed by card ID, so 1st Edition and Unlimited cannot be
  told apart. This needs a certificate schema change on both the app and the
  script side.
- **Event and deck stamps** (Player Rewards, League, Snowflake, World
  Championship decks, GameStop/EB Games). No verified TCGplayer title rule
  exists yet. Each needs its own research, and a rule may be added only after
  its title pattern is confirmed against real listings.

## Lorcana

**Sources:** LorcanaJSON and TCGCSV category 71.
**Delivery:** bundled seed.
**Rule files:** [`lorcana_promo_distributions.json`](../scripts/lorcana_promo_distributions.json)
and [`lorcana_product_evidence.json`](../scripts/lorcana_product_evidence.json).

**Commands:**
1. Capture: `python3 scripts/capture_lorcana_tcgcsv.py --output <SSD>/capture --selected <groups>`.
2. Reconcile: `python3 scripts/reconcile_lorcana_promo_distributions.py --discovery … --market <capture>/market --output … --report …`,
   then rebuild with `build_lorcana_discovery_catalog.py` and
   `build_lorcana_market_catalog.py`.
3. Measure: `python3 scripts/audit_catalog_coverage.py --output <SSD>/audit`
   writes the ledger.
4. Verify: `python3 -m unittest discover -s scripts/tests -p 'test_lorcana_*.py'`,
   then the Lorcana test classes and `BrowseFeatureTests`.

**State (2026-11-20):** the promo pass took Browse-only rows from 169 to 26.
All 26 are documented in the rule file and wait on outside data:

| Group | Rows | What clears it |
| --- | ---: | --- |
| Challenge and promo products with no confirmed printed footer | 10 | A photo or listing that shows the footer |
| P2 promos numbered 15–17 | 3 | LorcanaJSON adding those entries |
| C3 Challenge promos | 2 | LorcanaJSON adding C3 cards |
| Quest components and oversized battleground cards | 8 | None: they have no standard collector number and stay `noFooter` |
| Serialized Hades | 3 | None: held by existing policy |

**Next target:** recapture and check whether LorcanaJSON has added the P2
15–17 and C3 entries and whether footer photos now exist for the 10 products.
Pick any test example from the current ledger: an earlier scanner test used
a footer that later became a valid two-card choice.

## Yu-Gi-Oh!

**Sources:** YGOPRODeck, TCGCSV category 2 and Konami release inventories.
**Delivery:** bundled seed, packaged as the verified v2 sharded tree since
Stage 3.6.
**Rule files:** [`yugioh_correspondence_rules.json`](../scripts/yugioh_correspondence_rules.json),
[`yugioh_printing_inventories.json`](../scripts/yugioh_printing_inventories.json)
and the per-release inventory files beside it. Decisions are recorded in
[rarity taxonomy](research/yugioh-catalog/rarity-taxonomy.md) and
[release-name aliases](research/yugioh-catalog/release-name-aliases.md).

**How "incomplete" works:**
- `build_yugioh_catalog.py` marks a printed code incomplete when its
  TCGplayer products and its YGOPRODeck `card_sets` rows do not correspond
  exactly. The reasons go to a `<report>.ledger.json` sidecar, never into the
  seed.
- An incomplete code **only withholds automatic scan selection**. Every
  printing can still be chosen explicitly.
- Automatic selection also needs a reviewed Konami release inventory. So
  clearing correspondence makes the ledger honest but does not make scanning
  faster by itself.
- Do not show "Partial catalog" for incompleteness. Browse marks a set partial
  only when one of its own coded rows cannot be added.

**Commands:**
1. Capture by running the builder without `--offline` into a fresh
   `--cache-dir` on the SSD. It takes about 40 minutes for 660 groups.
2. Bind the capture to TCGCSV's snapshot marker before the next daily update
   (about 20:00 UTC):
   `python3 scripts/capture_yugioh_price_receipt.py <cache> --out <receipt>`.
   Without a receipt every quote carries the local capture time instead of
   TCGplayer's snapshot time. PR #52 shipped that way, and
   `testRealListingOnlyPairAndBundledSnapshotNeverPretendLiveRefresh` caught it.
3. Replay with `--offline --price-receipt <receipt> --previous-seed <seed>`.
   Pass the last seed built from a *different* capture; a seed from the same
   capture adds duplicate history entries. To replay the capture behind the
   current bundle, pass the earlier seed used to generate it.
4. Release-name aliases:
   `python3 scripts/reconcile_yugioh_release_names.py <ledger> --refusals <file> [--write --reviewed-at YYYY-MM-DD]`.
   Always regenerate from the pre-alias baseline ledger, because `--write`
   replaces the whole list. Before writing, read every proposal sorted by name
   similarity and review the refusals.
5. Confirm the candidate changed only what the rule intended: compare
   printing IDs and fields against the previous build, check that
   `parentRegressions` is empty, and check that `autoEligibleCodes` is
   unchanged unless you meant to change it.
6. Copy the candidate over the bundled seed, then run every `YuGiOh*Tests`
   class and `BrowseFeatureTests`.

**State (2026-11-21):** four passes were measured separately against the same
retained capture (4,883 open rows) and are all merged to `main`. Each opened
zero rows and kept all 720 automatic scan codes.

| Pass | Rows closed |
| --- | ---: |
| Publisher rarity for placeholder rows | 252 |
| Common and Short Print for the same code | 34 |
| Gallery-backed English references | 860 |
| Star Pack VRAINS Starfoil labels | 147 |

If none of the passes closed the same rows, about 3,590 rows remain. No
combined ledger has been written on `main` since the merges. The fresh capture
flags four changed canonical identities for `MAMO-EN013` products that the
retained capture does not.

**Next targets:**
1. **Combined baseline.** Replay the merged rules on `main` and record one
   ledger before starting new work.
2. **Speed Duel code coverage.** The retained YGOPRODeck snapshot lacks exact
   rows for 367 codes in Battle City Finals (`SBC2`), Midterm Destruction
   (`SGX4`) and Tournament Pack 7 (`STP7`). Validate exact English printed
   codes and alternates against the Konami checklists already in the SSD
   pass's `konami/` directory, and preserve existing parent identities before
   admitting a crosswalk. `TP7` and `OP07` are separate releases.
3. **`MAMO-EN013` parent identity.** Validate YGOPRODeck's new canonical link
   for Odd-Eyes Pendulum Dragon, Four Heavenly Dragons against the four
   TCGplayer products. Preserve the parent identity through a reviewed linkage
   before bundling a capture that contains the change.
4. **Generation Force (`GENF`).** Review the distribution and card image of
   the separately listed oversized Tiras, Keeper of Genesis (`GENF-EN044`)
   before treating that code as complete.
5. **Remaining identity gaps.** `MZTM-EN046` (YGOPRODeck attaches it to
   Buzzsaw Shark; Konami and TCGplayer list Cutter Shark), `KC01-EN033` and
   three `L5DD` tokens need exact numbered identity evidence. HAC1 still has
   nine open codes with other identity, correspondence or printing gaps.
6. **More reviewed Konami release inventories.** This is still the only way
   to make more codes resolve automatically on scan. Prioritize releases with
   clean correspondence and many single-print, single-art families.

## Magic

**Sources:** Scryfall `default-cards` bulk file and `/sets`. TCGplayer
product IDs come from Scryfall's `tcgplayer_id` and `tcgplayer_etched_id`.
**Delivery today:** card data is live from Scryfall. The signed Magic catalog
covers set descriptors only, and its publication is blocked on
owner-controlled configuration (see the [key handling runbook](plans/magic_catalog_key_handling_runbook.md)).
**Delivery planned:** Stage 4 of the [offline catalog delivery plan](plans/offline-catalog-delivery-plan.md)
makes Magic a full offline catalog of English paper printings, with Scryfall
still supplying prices.

Magic has never had a reconciliation pass, because a live provider catalog
had nothing to certify. Stage 4 changes that: once Magic ships its own
printings, they need the same ledger and gates as the other games.

**Decisions already in force:**
- A Scryfall card ID is the printing identity, including after selection.
- Etched printings are separate marketplace products.
- Legacy Magic "Normal" imports keep their nonfoil meaning.
- A marketplace product is admitted only when Scryfall's ID, name, set and
  full collector number agree, and the card is an English paper card with a
  supported layout and declared finishes
  ([set pricing audit](research/set-pricing-audit.md#direct-magic-printing-identity)).

**Tools that exist:**
- `catalog_exceptions.py` already accepts `magic` rows.
- `catalog_parity.py magic` reads a retained Scryfall sets file and JSONL
  directory. It is fixture-tested but not yet required in CI. The delivery
  plan requires it before the Stage 4 migration.
- `build_magic_printing_families.py --check` replays the scanner's ambiguous
  footer families from pinned Scryfall inputs.
- `audit_magic_set_products.py` and `audit_set_pricing.py` cover set-name
  and product lookup.
- `build_magic_catalog.py`, the Stage 4 builder, does not exist yet.

**Known gaps (2026-10-24, [set pricing audit](research/set-pricing-audit.md)):**
- 321 of 662 Browse set names resolve to a marketplace group, and 341 are
  still in review. These are directory-name counts: an exact printing can
  still resolve by product ID while its set name is unaliased.
- The 58 sets with explicit source groups are only sample-verified
  ([per-set dispositions](research/set-pricing-audit/2026-10-24/magic-product-dispositions.csv)).
- Seven sets use long set codes that need special handling
  ([list](research/catalog-variant-coverage-2026-10-15/magic-long-code-sets.csv)).

**First pass (proposed, not implemented):**
1. Capture one day's `default-cards` bulk file and `/sets` response to the
   SSD and record their hashes.
2. Write a Magic ledger writer on `catalog_exceptions.row()`. Candidate
   reason codes: a printing with no marketplace ID; a marketplace ID whose
   product disagrees on name, set or number; an etched finish with no etched
   product; a set name with no marketplace group; and out-of-scope printings
   (non-English, digital, oversized), which are recorded but not counted as
   gaps.
3. Use the first ledger to choose rules by root cause, the same way as the
   other games. The Stage 4 gate (parity against Scryfall's live sets and
   printings for the same day) must pass before `legacy-live` is removed.

## Blind spots a ledger cannot show

Added 2027-01-02, after every game's ledger was compared with one fresh capture.
Run these at the start of a pass, even when the ledger says zero.

1. **Compare the new capture with the last one:**
   `python3 scripts/audit_market_drift.py --before <old capture> --after <new capture>`.
   Look at every `added`, `renamed` and `renumbered` product. The app matches the
   stored product name exactly, so a rename alone stops a price: two Lorcana promos
   lost theirs when TCGplayer added "(Gift Box Promo)".
2. **A price lane is inventory, not a fact about the card.** TCGCSV lists a lane only
   while someone sells that finish. Between December 11 and January 1, lanes
   disappeared for real cards (Garchomp LV.X, Torchic ☆) and wrong ones appeared
   (a "Normal" Rocket's Mewtwo ex). A lane that disappears never removes a finish,
   and a new lane alone never adds one. Check an earlier capture before opening,
   closing or withdrawing anything on a lane.
3. **Count verified printings that have no price link.** An unlinked printing holds
   nothing open, so no ledger showed it. One Piece had 3,683 of 6,749; see
   [`link_one_piece_verified_products.py`](../scripts/link_one_piece_verified_products.py).
4. **Rebuild from fresh sources, not only from the retained ones.** Replaying the
   reviewed bytes hides a wrong pin. MP25's identity digest never matched its own
   capture, so any fresh rebuild withdrew 446 of Yu-Gi-Oh!'s 720 automatic codes.
5. **Put every approved closure where the next rebuild reads it.** A closure recorded
   only in a signed seed reopens on the next build. For Yu-Gi-Oh!, add the approval
   file to `REBUILD_APPROVALS` in `reconcile_yugioh_approved_batch.py`.
6. **Check what the ledger's mode covers.** Pokémon's zero comes from
   `revalidate-all`, which reads only certified sets. 54 signed sets (promos, trainer
   kits, McDonald's, `me06`, `30th`) have no finish certificate and are in no count.
7. **Expect a source to change its own IDs.** YGOPRODeck moved Dark Magician,
   Stardust Dragon and others to another main passcode. Keep the published
   identity, and compare printing IDs against the live release before building.
8. **Run each game's producer after editing its rule file.** A note added to
   Lorcana's holds on December 29 stopped its reconciler from writing at all.

## Mistakes already made (do not repeat)

- **"No product anywhere" true-gap rule (Pokémon): reverted.** It searched
  every TCGplayer group for the card's name plus collector number and falsely
  marked 13 Celebrations Classic Collection cards as unsold. TCGplayer lists
  them under their *original* numbers, not `CCxx`. Absence of evidence in one
  numbering scheme does not prove a card is not sold. A true-gap claim needs a
  reviewed, per-case source, like the Lorcana `noMarketPrintings` entries.
- **Refreshing the Pokémon checklist from TCGdex does not fix missing
  reverses.** TCGdex itself omits them. Certificates record `slotChanges`
  instead, and the app test checks each change against market lanes or a
  cited resolution.
- **A test example can go stale when the catalog improves.** Pick examples
  from the current ledger, and wait for asynchronous UI notes (`waitUntil`)
  rather than reading them right away.
- **Yu-Gi-Oh! without a price receipt.** PR #52 shipped capture-time stamps;
  always replay with `--price-receipt`.
- **`progress.md` conflicts** when two game branches both add an entry at the
  top. Rebase before merging the second branch.

## Pass log (historical)

These results were each measured on their own branch and are all merged.
The current state is in each game's section above.

| Date | Game | Pass | Result |
| --- | --- | --- | --- |
| 2026-11-18 | One Piece | Root-cause reconciliation, revision 7 | 684 "Printing needs review" rows → 2,670 of 2,969 cards certified, 173 exceptions |
| 2026-11-18 | Pokémon | Ledger and collector conventions ([PR #47](https://github.com/Razorback2424/CardScanner/pull/47)) | 1 set and 5 cards → 18 sets and 1,834 cards certified; open rows 10,640 → about 5,100 |
| 2026-11-18 | Lorcana | Promo distributions ([PR #48](https://github.com/Razorback2424/CardScanner/pull/48)) | Browse-only rows 169 → 26 |
| 2026-11-19 | Yu-Gi-Oh! | Release-name aliases | Open rows 24,204 → 8,671; incomplete codes 12,331 → 4,384 |
| 2026-11-20 | Yu-Gi-Oh! | Price receipts, code-level aliases, Prismatic and Short Print rules | Open rows 8,671 → 5,211; automatic codes 262 → 274 |
| 2026-11-21 | Yu-Gi-Oh! | Publisher rarity for placeholder rows | 4,883 → 4,631 (retained capture) |
| 2026-11-21 | Yu-Gi-Oh! | Common and Short Print for the same code | 4,883 → 4,849 |
| 2026-11-21 | Yu-Gi-Oh! | Gallery-backed English references | 4,883 → 4,023 |
| 2026-11-21 | Yu-Gi-Oh! | Star Pack VRAINS Starfoil | 4,883 → 4,736 |
| 2026-11-21 | Pokémon | Celebrations Classic Collection remap, Professor's Letter, Nidoran names | Merged before the passes below |
| 2026-11-21 | Pokémon | Shining Fates Shiny Vault group | 4,485 → 4,290 (fresh capture); 122 cards certified |
| 2026-11-21 | Pokémon | EX Delta Species title suffixes | 4,485 → 4,158 (fresh capture) |
| 2026-11-21 | Pokémon | Aquapolis and Skyridge H-numbered titles | 4,485 → 4,374 (fresh capture) |
| 2026-11-21 | Pokémon | Combined overlay of the three passes | 4,485 → 3,852 |
| 2026-12-02 | One Piece | Revision 8 OP-18 pricing candidate (#120) | 119 OP-18 mappings; 115-row exception ledger |
| 2026-12-02 | One Piece | OP-18 certification pass | 38 printings verified; OP-18 92 → 118 of 119 certified; ledger 115 → 77 |
| 2026-12-11 | Pokémon | Holo Normal placeholder in seven BW and late SM sets | 3,856 → 3,486 (fresh capture); `sm11` certified, 258 cards |
| 2026-12-12 | Pokémon | Market title labels and Shiny Vault number labels | 3,486 → 3,205 (same capture); 11 sets certified, 1,694 cards |
| 2026-12-12 | Pokémon | Market title labels, second pass (40 sets) | 3,205 → 2,809 (same capture); `bw6` and `swsh12.5` certified, 288 cards |
| 2026-12-12 | Pokémon | Audited Normal placeholder | 2,809 → 2,739 (same capture); `dc1`, `dv1`, `ru1`, `xy12` certified, 184 cards |
| 2026-12-12 | Pokémon | Placeholder rules for `sm3.5`, `sm6`, `sm7.5` | 2,739 → 2,623 (same capture); three sets certified, 302 cards |
| 2026-12-12 | Pokémon | Radiant Collection subset groups | 2,623 → 2,566 (same capture); `bw11` certified, 140 cards |

## Evidence on the SSD

All under `/Volumes/Keller Family Photos/CodexBuilds/`:

| Game | Folders |
| --- | --- |
| One Piece | `OnePieceReprintCertify-20261118/` (captures, `remaining-exceptions.json`, signed revision 7), `OnePieceReconciliation-20261120/`, `OnePieceOP18Certify-20261202/` (complete TCGCSV and Bandai captures, coverage and certification reports) |
| Pokémon | `PokemonReconciliation-20261118/`, `-20261120/`, `-20261121/`, `PokemonDeltaReconciliation-20261121/`, `PokemonECardHoloReconciliation-20261121/`, `PokemonNextBatchReview-20261121/` (combined ledger, Unified Minds checklist), `PokemonLateSMReconciliation-20261211/` (fresh capture, ledgers 0–12, unsigned revision 3 candidates) |
| Lorcana | `LorcanaReconciliation-20261118/` |
| Yu-Gi-Oh! | `YuGiOhReconciliation-20261119/`, `-20261120/`, `-20261121/` (provider captures, receipts, numbered ledgers, `konami/`), `YuGiOhRarityReconciliation-20261121/`, `YuGiOhReferenceReconciliation-20261121/`, `YuGiOhStarfoilReconciliation-20261121/` |
| Magic | `MagicFinishCertification-20261219/` |
| All five | `CatalogReconciliation-20270102/` (one fresh capture of every game, ledgers, drift reports, unsigned One Piece and Lorcana candidates, and the December 29 to January 1 evidence copied out of `/private/tmp`) |
