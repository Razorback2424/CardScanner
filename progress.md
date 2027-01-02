# 2027-01-02 — Unsigned candidate: proven foils for 266 Black Star promos

- Owner-approved. 260 XY, SM and BW promos gain Holo, `BW39`, `BW41`, `BW42` and `BW52` gain Reverse Holo, and `SM65` and `SM86` list Normal and Holo. Sources are in `docs/research/pokemon-finish-coverage/promo-foil-evidence-20270102.json`.
- Normal is not removed anywhere. It is flagged for review on the 173 XY and BW cards. The 91 other SM promos stay unflagged, because a flag would stop price updates on saved Normal copies ([RF-15](docs/plans/release_followups.md#rf-15--keep-a-saved-normal-cards-price-while-its-finish-is-under-review)).
- New scans: XY and BW cards ask with the foil as the only choice. SM cards ask Normal or Holo. Before, all 266 saved Normal without asking.
- Only these 266 of 6,943 signed cards change. No promo set is certified, and the 37 unproven promos are untouched. `report-all` and `revalidate-all` are byte-identical to before.
- Waiting: app tests, until the Mac is free. Not mergeable alone; like the candidate below it needs a signed revision 5. Nothing was signed or published.

# 2027-01-02 — Unsigned candidate: 13 Pokémon sets certified, Kommo-o Staff linked

- The certifier now reads sets that exist only in the signed catalog. It certified the 13 that had no open rows (191 cards): ten McDonald's sets, POP Series 1 and 2, and Southern Islands. Every certificate equals the finishes the app already shows, so no finish was added or removed.
- `mep-114` Kommo-o Staff now links to TCGplayer product `734563`. Its finish ID is unchanged.
- `report-all` is byte-identical to before. `revalidate-all` shows the same 35 drift rows. Parity shows only these two changes.
- App tests: 185 passed and 1 skipped, on an unsigned local seed with the signed manifest set aside.
- Not mergeable alone: the app build refuses these inputs until the owner signs Pokémon v2 revision 5 and its `hosted-manifest.json` is bundled in the same merge. Nothing was signed or published.

# 2027-01-02 — First finish ledger for Pokémon sets outside the checklist snapshot

- `report-all` reads only the bundled checklist snapshot, so its "0 open rows" never covered 54 signed sets (2,510 cards): Black Star promos, POP, McDonald's, trainer kits, Southern Islands, both 30th Celebration sets and Delta Reign. `scripts/audit_pokemon_signed_finishes.py` now measures them offline and read-only.
- Against the 2027-01-01 TCGCSV build: 1,059 cards agree and 1,451 are open, in 1,559 ledger rows. Thirteen sets (191 cards) have no open row.
- No set was certified and no finish changed. `report-all` output is byte-identical to before.
- Open: the certifier cannot yet certify a set that exists only in the signed catalog.

# 2026-12-27 — Centering finds the card edge more precisely

- Each card edge is now found as one straight line, the strongest color edge near Vision's outline. The old code compared the edge with pixels inside the artwork and often moved a good edge to a worse place. An inner frame that falls outside the card is no longer suggested.
- On the owner's test set (23 hard listing images; two rigid-holder cards removed), 8 cards are within 2 points on both axes, up from 3. Rated confident but clearly wrong: 4, down from 8. These are not phone photos and don't show everyday accuracy.
- `IMG_0347` and `IMG_0349` were re-marked from enlarged native pixels because the old lines missed the visible card edge by up to 30 px. The app is within 1 point of both, and `IMG_0347` is now enforced. Claude did the marking and had already seen the app's coordinates.
- `IMG_0782` has a crowned top border and no straight reference. It now gets a suggested frame; its tests require that the frame sits inside the card and waits for confirmation, instead of requiring no frame.
- Removed `testREQ044OuterRefinementRejectsBroadAmbiguousTransitions`, which required the old method to reject two left edges. `testREQ044SelectedOuterTracksPhysicalCardOnDevelopmentBacks` still checks the backs against their marked edges.
- Open: wrong starting outlines (Shining Rayquaza, Victini and others) and borders thinner than 2% of the card (Lava Golem) still fail. The physical iPhone session in `docs/release/centering-v1-release-gate.md` has not been done.

# 2026-12-24 — Background refresh setup, double startup, and trade stacks

- Opening the app loaded every catalog and opened the collection twice. The launch task from 2026-12-22 was restarted by its own trigger. It now starts once: five catalog loads instead of ten in the App Store build. The separate early-preparation step is gone.
- A background price run loads only the games in the collection, or none when the app is still in memory and has already loaded them. A run still preparing when the app opens stops and leaves the app's own setup in place.
- When iOS ends a background run, the prices already fetched are saved before the app reports that it is finished, with a two-second limit. The run log keeps the step the run was on and how many cards it checked.
- Trade stacks showed the oldest three cards on each side. They now show the newest three, with the latest scan on top.
- Open: the owner's iPhone has not run the new background code yet. A collection that includes One Piece cards still loads that large catalog.

# 2026-12-24 — Last new-user pass before launch

- Walked through the App Store build as a new user on iPhone and iPad simulators: no cards, camera denied, offline, and largest text. Sealed products, listing photos and a first launch while offline were not covered.
- The "Unexplained portfolio change" banner: a price saved while Portfolio was being read appeared in the value but not in the history. Both now come from one read. `testPriceSavedWhileThePortfolioIsBeingReadIsNotAnUnexplainedChange` failed before the fix.
- Collection value could stay stale after adding a card. The several saves of one add changed a `task(id:)` too often within one frame, and SwiftUI skipped the newest change. `StoreRevisionMonitor` now groups saves that arrive together. `testSeveralSavesInOneFrameReachThePortfolioAsOneChange` failed before the fix.
- Adding a card from its page saves the price on screen rather than the older one inside the card's details.
- iPad Browse: filters open as a sheet instead of an inspector, which had blocked the New Release banner and leaked its title. The page no longer moves up after a visit to a set.
- Largest text: the camera message, Browse buttons and set progress fit. Refresh on Portfolio reports its result. Browse, Guides and filter buttons have readable backgrounds before iOS 26.
- Catalog Health, Price Audit, Browse Price Coverage and Study Metrics are left out of the App Store build and stay in local builds.
- Open: background price refresh still fails on the owner's iPhone. A skipped run now records why the collection could not be opened. iOS 18 itself is untested; only its button styling was checked, on iOS 27.

# 2026-12-22 — Background price refresh runs again

- The owner's iPhone log showed 20 background runs in a row that checked zero prices. iOS also builds the main screen when it wakes the app in the background. That screen opened storage first, so the refresh stopped with "store unavailable"; when the refresh won, `ContentView`'s launch cancelled it.
- The main screen now starts only once it is shown, and reuses the collection a background run opened. A failed run records which step failed.
- Reproduced both failures in the simulator with 25 owner cards from five games. With the fix, the same run checked and priced 25 of 25, and opening the app afterwards worked. A real background launch on a phone has not been observed yet: check Settings → Pricing after a night on the charger.
- Same-day refreshes no longer add duplicate `PriceCheckDay` rows for TCGCSV-priced cards. A third of the owner's 144,437 rows were duplicates; totals were unaffected.
- Pricing proxy, before launch: a quota refusal holds back only the lane that was refused, for at most 15 minutes. Answers past their freshness window keep their real date. The proxy never replays an expired "not found" and returns every finish of a card.
- Pokémon scans retry again after the phone briefly loses its connection. Removing the Pokémon TCG API fallback on 2026-12-22 had turned that into "try again later" and blocked lookups for 30 seconds. `ScannerViewModelTests` catches it, but had been dropped from the earlier hand-listed test runs.
- Removed the never-deployed Firebase pricing server and the Pokémon set-wide price path that only tests used.

# 2026-12-22 — Lorcana sealed products can be saved

- Browse listed 188 sealed Lorcana products with an Add button, but the catalog's save check accepted only raw cards, so every Add failed with a catalog error. CSV import refused them too.
- The save check and the Lorcana importer now accept a sealed row whose own key names the product it came from. Raw-card checks are unchanged. `testSealedProductsCanBeAddedAndRestoredFromCSV` failed before the fix and passes after it.

# 2026-12-22 — Release blockers from the App Store readiness audit

- Privacy manifest: declared the disk-space check (`E174.1`) that `CatalogShardStore` makes before a catalog download.
- Damaged price history no longer locks the owner out. If `PortfolioLocal.store` is corrupt and the collection file is healthy, launch moves the damaged file to `CollectionStorage/DamagedPortfolioStore`, opens the collection, tells the owner, and stops deleting unlinked artwork files. A damaged collection file, or any other open failure, still stops at the recovery screen.
- Removed the app's calls to `api.pokemontcg.io`, which shuts down on March 1, 2027. Scanning reports an outage when TCGdex is down; Browse uses the exact TCGCSV and TCGdex prices it already preferred. The catalog publisher still uses the API as an optional source.
- With camera access off, or no back camera, Scan offers a way to add cards from Browse.
- Settings → About carries the Wizards Fan Content notice and a Scryfall credit. Browse game tiles show the whole card, because Scryfall forbids cropping off the artist and copyright line.
- The release gate accepts blank or canonical launch settings and rejects partial ones. The privacy and support pages match the app; they are not published. Reviewer notes: `docs/release/app-review-notes.md`.

# 2026-12-21 — One Piece Bandai heading support and post-release checklist refresh plan

- Added `BANDAI_PRODUCT_HEADINGS` (`"Card Set(s)"` and `"Information Obtained"`) and `bandai_product_nodes(modal)` in `scripts/normalize_one_piece_sources.py`, and reused it in `scripts/audit_one_piece_coverage.py` so current Bandai pages parse alongside retained captures while still rejecting `"Notes"`-only, unknown, empty, or dual product headings.
- Added unit tests covering `"Information Obtained"` and negative heading cases in `scripts/tests/test_normalize_one_piece_sources.py` and `scripts/tests/test_one_piece_coverage.py`.
- Added the post-release checklist refresh queue (English `ST37`/`ST38` at 34 entries each on Bandai and Limitless; tracked `EB02-017` EB06 event and `OP14-083`/`EB03-006` ST37/ST38 event prizes lacking exact event mappings in the bundled v2 rev 1 / v1 rev 9 baseline; separate artwork/finish/stamp/prize-tier review gates) to `docs/plans/one_piece_catalog_integration_plan.md` and `docs/catalog-reconciliation-agent-runbook.md`.
- Verification: `test_normalize_one_piece_sources.py` (9), `test_one_piece_coverage.py` (8), `test_one_piece_fixed_foil_products.py` (4), `test_one_piece_event_stamps.py` (7), `test_one_piece_retail_printings.py` (19), and `test_one_piece_promo_tiers.py` (2) all passed (49/49, 0 failures). No bundled catalogs were modified and no live captures were run.

# 2026-12-17 — Pokémon Sun & Moon, Crimson Invasion, BREAKpoint and Fates Collide certified

- Owner-approved. Eight lettered alternates bind to TCGplayer Alternate Art Promos (group 1938), the route that certified BREAKthrough's Professor's Letter 146a. Guzzlord-GX 63a, Regirock-EX 43a, Zygarde-EX 54a, N 105a, Shauna 111a and Delinquent 98b exclude their flagged Normal; Delinquent 98a and Professor Sycamore 107a keep Normal and Holo.
- Sun & Moon 164–172 basic Energy stay outside the certificate with their reviewed finishes and the "Finishes not yet confirmed" note. The certifier and the app's consistency test skip only a reviewed basic Energy whose name matches its checklist card; any other overlap is still refused.
- On the same capture, the replay closed 17 rows and opened none (601 → 584). That makes 65 certified sets. Against what the app showed, no finish is removed; 12 cards gain a Normal from the existing deck-exclusive convention. Certifier 96, replay 8, v2 17 and 573 app tests passed.

# 2026-12-17 — Pokémon Fossil and Brilliant Stars Trainer Gallery certified

- Owner-approved. Zapdos 15 keeps one Unlimited cosmos slot (Thunderstorm theme deck, Miscellaneous product `254761`, Holofoil). Aerodactyl 1 keeps cosmos and starlight in 1st Edition only (prerelease, WoTC Promo product `154998`, 1st Edition Holofoil). Trainer Gallery TG24 and TG26 lose their reverse slots.
- On the same capture, the replay closed 5 rows and opened none (606 → 601). Fossil now has print-run certificates for both editions, and the Trainer Gallery certifies all 30 cards. That makes 61 certified sets plus three print-run sets.
- The replay now lets one approved product back several finishes of a card, never the same finish twice. Aerodactyl's two slots share one listing that cannot tell them apart, and the slots don't mention the prerelease stamp. Replay 8, v2 17 and certifier 92 tests passed.

# 2026-12-17 — Pokémon Brilliant Stars Trainer Gallery group link

- Owner-approved: `swsh9tg` now compares only TCGplayer group 3020 ("SWSH09: Brilliant Stars Trainer Gallery"), the same pattern as the certified Astral Radiance, Lost Origin and Silver Tempest galleries. Code matching had also linked the main Brilliant Stars group.
- On the same capture, the 31 ambiguous-group rows closed. Two rows opened in their place: the checklist lists reverse for Acerola's Premonition TG24 and Gloria TG26, but the market sells only holo. Net 635 → 606. The set certifies once research settles those two reverse slots. Certifier tests: 92 OK.

# 2026-12-17 — Pokémon Fossil W-stamped Kabuto

- Owner-approved: Kabuto 50's W-stamp slot is the Unlimited Top Deck Magazine promo, proven by WoTC Promo product `123631` ("Kabuto [W Stamped]", 50/62, Normal lane). The 1st Edition W-stamp slot is removed because the card carries no 1st Edition symbol.
- The print-run replay now accepts reviewed products from another TCGplayer group and removals limited to one print run. It still re-checks each product's title, number and lane against the capture. On the same capture, 1 row closed, 0 opened, and no certificate changed.
- Fossil's three remaining rows are the Aerodactyl 1 and Zapdos 15 cosmos cards, deferred. All 116 focused replay, v2 and certifier tests passed.

# 2026-12-17 — Pokémon Fossil galaxy removal

- Removed the checklist's set-wide `galaxy` finish from 61 Fossil cards in both print runs (all but Kabuto 50, which has none), per collector research: Fossil printed holo 1–15 and non-holo 16–62 only, and Bulbapedia's 1–15 cosmos holos are staff test prints. The decision is recorded in `reviewed-print-run-products.json`, and the print-run replay drops a finish only while no market lane sells it.
- On the same capture, the replay closed 59 rows, opened zero, and changed no certificate. Fossil still has four open rows: Aerodactyl 1 (cosmos, starlight), Zapdos 15 (cosmos), Kabuto 50 (WotC stamp), and the set's three unclaimed products.
- Print-run certificates now record removals as `slotChanges`, which the v2 validator checks against the checklist. All 113 focused replay, v2 and certifier tests passed.

# 2026-12-17 — Pokémon XY, Unseen Forces Unown and MEE Energy certification

- The owner-approved replay on `reconcile/catalog-certification-20261217` changed Pokémon from 904 to 694 open rows. XY closed 149, the Unown subset closed 29, its parent set closed 28 duplicate marketplace exceptions, and MEE closed 4. XY, the 28-card Unown Collection, and MEE Basic Energies certified. Every other ledger row and all prior certificates matched the baseline.
- Vivillon now certifies both `17/146` artwork IDs with holo and reverse finishes. Meadow retains its separately documented Cosmos Holo. The Unown subset requires exact `/28` letters or punctuation and matching titles inside the shared EX Unseen Forces group.
- The four stamped deck Energies certify as Reverse Holo while their exact products keep the vendor's `Holofoil` price lane. The unsigned Pokémon v2 candidate with reviewed market mappings built successfully.

# 2026-12-17 — Pokémon White Flare and 30th Celebration Energy

- On `reconcile/catalog-certification-20261217` at base `9b5637d8`, the owner-approved non-holo Fossil Museum Archeops certified all 173 numbered White Flare cards. TCGCSV product `695136` keeps its `Normal` lane.
- Eight exact 30th Celebration Basic Energy matches closed eight checklist rows and eight unmatched product rows. The combined replay moved Pokémon from 921 to 904 open rows with zero opened. Four stamped Energy products still need distinct slots and exact vendor lane bindings.
- The 90 focused certification tests and lossless Pokémon v2 check passed. The app test build stopped during signed seed generation because the branch evidence differs from the published hosted manifest.

# 2026-12-15 — Magic double-sided token product evidence

- Replayed the hash-pinned December 3 captures. Certified 105 disjoint physical pairs, closing 210 of 2,903 `noMarketplaceID` rows. Another 1,121 rows now record candidate products for pair review.
- Both faces must independently identify the same listing by group, title and positional collector number. Both remain open when a competing listing, missing partner or unsupported listing prevents proof.
- Shared product evidence is bundled separately from eligible Art Series prices. Adding both face IDs can represent one card or two copies, so shared derived quotes wait for an ownership decision.

# 2026-12-13 — Pokémon Browse search scroll and print-run repair

- Pokémon game search returns to the top when the query or filters change and shows a loading state while the first results are prepared.
- Game-search tiles group 1st Edition and Unlimited rows by numbered card. Each row still opens its exact print run with its own price and ownership.
- The Yuka Morii regression replaced a scrolled query and verified four Neo Discovery tiles for eight print-run results. The dark-mode iPhone 17 Pro simulator capture showed the first results immediately and both edition labels. All 67 focused tests passed.
- The signed ReleaseLocal build was installed in place and launched on the owner's iPhone after verifying a fresh backup.

# 2026-12-12 — Pokémon certification: Radiant Collection subset groups; Legendary Treasures certified

- Cause: TCGdex keeps the Radiant Collection (`RC` numbers) inside Legendary Treasures and Generations, but TCGplayer sells it in separate groups, and a certificate compared one group.
- Change: reviewed `subsetGroups` in `publisher/pokemon-finish-coverage-groups.json`. Each pins the group's exact name and the `RC` number prefix; only prefixed products are added, and a number sold in both groups stops the set. Reports keep the subset group's bytes, certification checks them against the reviewed file, and the certificate records `tcgplayerSubsetGroups`, which the app's decoder ignores. Two new tests.
- Measured on the same 2026-12-11 capture: 2,623 → 2,566 open rows, 57 closed and 0 opened. Legendary Treasures is certified (140 cards); 44 sets. Generations keeps three real blockers.
- Verification: Pokémon script tests 119 OK. Parity shows only `finish-coverage.json` changed (157 sets, 32,428 printings). The v2 check is lossless and the unsigned revision 3 candidate builds. The guard mirror passes all 140 cards.
- Follow-up: market-mapping expansion still reads only the main group.
- Not mergeable alone: merges only with the signed Pokémon revision 3 `hosted-manifest.json`.

# 2026-12-12 — Pokémon certification: Shining Legends, Forbidden Light and Dragon Majesty certified

- Cause: these three sets were left out of the holo placeholder rule as a precaution. Their 27 lone-Normal holo cards turned out to be all gold or rainbow secret rares, and their 87 Normal-review rows have the audited-placeholder shape (audit lists holo, flags Normal; market sells only holo).
- Change: `sm3.5`, `sm6` and `sm7.5` join `holo-normal-placeholder` and `audited-normal-placeholder`, and Shining Legends gets a `(Secret Shining)` title label. Decisions and [collector conventions](docs/research/pokemon-finish-coverage/collector-conventions.md) record why.
- Measured on the same 2026-12-11 capture: 2,739 → 2,623 open rows, 116 closed and 0 opened. Shining Legends (78), Forbidden Light (146) and Dragon Majesty (78) are certified; 43 sets in all.
- Verification: Pokémon script tests 117 OK. Parity shows only `finish-coverage.json` and `finish-minimums.json` changed (157 sets, 32,428 printings). The v2 check is lossless and the unsigned revision 3 candidate builds. The guard mirror passes all 302 new cards.
- Not mergeable alone: merges only with the signed Pokémon revision 3 `hosted-manifest.json`.

# 2026-12-12 — Pokémon certification: audited Normal placeholder; four sets certified

- Cause: in Dragon Vault, Double Crisis, Rumble and Evolutions the audited finish minimums mark a holo card's Normal slot for review, but only the historical placeholder rule could exclude a flagged Normal, so 70 cards held the four sets.
- Rule: `audited-normal-placeholder` in `publisher/pokemon-finish-conventions.json` ([collector conventions](docs/research/pokemon-finish-coverage/collector-conventions.md#audited-normal-placeholder-audited-normal-placeholder-2026-12-12)). In the pinned sets it records Normal review `exclude` only when the audit flags Normal with a minimum that lists no Normal, nothing historical or signed asserts Normal, and the card's matched products sell no Normal lane. Two new tests cover both directions.
- Measured on the same 2026-12-11 capture: 2,809 → 2,739 open rows, 70 closed and 0 opened. Double Crisis, Dragon Vault, Rumble and Evolutions are certified (184 cards); 40 sets in all. Certification retired their audited-minimum rows, so `finish-minimums.json` changes too.
- Checked and left open: the Basic Energy target (`sve`, `mee`, `sm1`, `sv06.5`, `mfb`) needs product research, not a title rule; the runbook lists why.
- Verification: Pokémon script tests 117 OK. `catalog_parity.py pokemon` shows only `finish-coverage.json` and `finish-minimums.json` changed (157 sets, 32,428 printings). `pokemon_catalog_v2.py check` is lossless, and the unsigned revision 3 candidate builds. A Python mirror of `testCertifiedFinishCoverageIsCompleteAndConsistent` passes all 184 new cards.
- Not mergeable alone: merges only with the signed Pokémon revision 3 `hosted-manifest.json`. No signing, publication or device install.

# 2026-12-12 — Pokémon certification: title labels, second pass; Dragons Exalted and Crown Zenith certified

- Cause: the same kind of TCGplayer title label held 40 more sets. Examples are `(Prime)`, `(Shiny)`, `(Special)`, `Star` for `☆`, `LV.X`, LEGEND `(Top)`/`(Bottom)`, formes, Ancient Traits, `(Alternate Art Secret)`, `(Texture Full Art)` and Energy initials. A pairing of every unmatched card with the one renamed product at its number found them.
- Rule: those sets are added to `market-title-labels`, each listing only the labels seen in its own pairs; the 11 certified sets' entries are unchanged. New label kinds: printed marks (`Star` → `☆`, only when the card prints it), `LV.X` (dropped only when the checklist name lacks it), and case-insensitive parenthetical labels. Also: Cyrus and Professor Willow join the bracketed trainer names, and number labels accept `AR`. The certifier has three new tests.
- Measured on the same 2026-12-11 capture: 3,205 → 2,809 open rows, 430 closed and 34 opened; each opened row is an already-open card now matched and held on a real finish or stamp gap. Dragons Exalted (`bw6`, 128 cards) and Crown Zenith (`swsh12.5`, 160 cards) are certified; 36 sets in all.
- Verification: Pokémon script tests 115 OK. `catalog_parity.py pokemon` shows only `finish-coverage.json` changed (157 sets, 32,428 printings). `pokemon_catalog_v2.py check` is lossless, and the unsigned revision 3 candidate builds. A Python mirror of `testCertifiedFinishCoverageIsCompleteAndConsistent` passes all 288 new cards.
- Not mergeable alone: like #233 and #234, this merges only with the signed Pokémon revision 3 `hosted-manifest.json`. No signing, publication or device install.

# 2026-12-12 — Pokémon certification: market title labels; 11 sets certified

- Cause: TCGplayer adds identity labels the checklist lacks, so the card and its product matched nothing:
  - `(Team Plasma)` in `bw8`–`bw11`;
  - `(Supporter)` in `bw3`, `bw5` and `xy10`;
  - `(Gold)` on Dark Explorers' gold Pokémon Catcher;
  - `Prism Star` for `◇` in `sm5`–`sm9`;
  - Unit Energy and Fairy Charm type initials in `sm5`, `sm8` and `sm10`;
  - `(SV66)`-style number labels in the Shiny Vault.
- Rule: `market-title-labels` in `publisher/pokemon-finish-conventions.json`, with its decision and sources in the [collector conventions](docs/research/pokemon-finish-coverage/collector-conventions.md#market-title-labels-market-title-labels-2026-12-12). It is pinned per set to the TCGplayer group ID and name, and lists the labels it may drop and the exact titles it may replace. It applies only to the one product at the card's number, and the title, number, denominator and finish checks still apply. The number-label check also accepts an `SV` prefix. The certifier has three new tests.
- Measured on the same 2026-12-11 capture: 3,486 → 3,205 open rows, 281 closed and 0 opened. Eleven sets are certified (`bw3`, `bw5`, `bw8`, `bw9`, `bw10`, `sm5`, `sm7`, `sm8`, `sm9`, `sm10`, `sma`; 1,694 cards), so 34 sets are now certified.
- Verification: Pokémon script tests 112 OK. `catalog_parity.py pokemon` shows 157 → 157 sets and 32,428 → 32,428 printings, with only `finish-coverage.json` changed. `pokemon_catalog_v2.py check` is lossless. A Python mirror of `testCertifiedFinishCoverageIsCompleteAndConsistent` passes all 1,694 new cards. An unsigned revision 3 candidate built from this branch is lossless (203 shards).
- Not mergeable alone: like #233, this merges only together with the signed Pokémon revision 3 `hosted-manifest.json`. No signing, publication or device install.

# 2026-12-11 — Pokémon certification: holo Normal placeholder; Unified Minds certified

- Cause: in seven sets (`bw3`, `bw5`, `bw10`, `sm9`, `sm10`, `sm11`, `sma`) TCGdex gives nearly every card one Normal slot, holo cards included, so every Holo Rare, GX, Prism and Shiny Vault card was a `finishConflict` row.
- Rule: `holo-normal-placeholder` in `publisher/pokemon-finish-conventions.json`, with its decision and sources in the [collector conventions](docs/research/pokemon-finish-coverage/collector-conventions.md#holo-normal-placeholder-holo-normal-placeholder-2026-12-11). It reads a lone Normal slot as the holo printing only in the pinned sets, and only when the card's own products sell Holofoil and no Normal lane and nothing audited, historical or signed asserts a finish. Reverse still needs the sold-lane rule. The certifier has three new tests, covering both directions.
- Measured on a fresh TCGCSV capture of `main` `a67a1110`: 3,856 → 3,486 open rows, 370 closed and 0 opened, every one an intended placeholder row. Unified Minds (`sm11`) is certified, 258 cards; 23 sets are now certified.
- Verification: Pokémon script tests 109 OK. `catalog_parity.py pokemon` shows 157 → 157 sets and 32,428 → 32,428 printings, with only `finish-coverage.json` changed. `pokemon_catalog_v2.py check` is lossless. A Python mirror of `testCertifiedFinishCoverageIsCompleteAndConsistent` passes all 258 `sm11` cards. An unsigned revision 3 candidate builds losslessly from this branch.
- Not mergeable alone: the app build rebuilds the seed from these inputs and requires it to equal the bundled signed manifest, so CI's iOS jobs fail until revision 3 is signed and its `hosted-manifest.json` is bundled in the same merge. No signing, publication or device install.

# 2026-12-11 — `55bfc3d3` installed on the owner's iPhone (profile renewal)

- Why: the previous provisioning profile expired 2026-12-12 08:45. The new profile expires 2026-12-18 12:35 MST, so reinstall before then.
- Candidate: `main` `55bfc3d3` = `a4ba0f9b` plus #227 (Settings → About independence notice, docs) and #228 (docs). No schema, catalog or switch changes. Signed ReleaseLocal; every `OFFLINE_PREFETCH_*` and `JUSTTCG_PROXY_BASE_URL` empty; L4 `distributionCleared` false.
- Installed with the backup-verified installer:
  - The first attempt was refused before installing because iOS removed a saved-scene-state file during the copy.
  - The retry verified backup `T7/CardScannerDeviceBackups/20261211-123719` (3,635 files) and installed.
  - Its after-launch copy failed while the app held the store open, so the stores were copied again after quitting the app (`install-55bfc3d3-20261211/after-launch-retry`).
- Data after launch: both stores pass `integrity_check`. Collected cards 1,247, activity 2,780, inventory events 2,829, price records 1,530, product identities 655, reference quotes 1,532, daily closes 123, price-check days and observations all unchanged. The hashes of cards (non-price fields), inventory and activity are identical.

# 2026-12-11 — Support manifest declared; launch documents reconciled

- The [support manifest](docs/release/launch-contract.md#support-manifest-mandatory-release-artifact) is filled from source on `main` `30ce4500` for all five games: card families and languages, scan, Browse and manual entry, saving, raw/graded/sealed, price and history sources, artwork, offline behavior and visible limitations. Each cell is declared, not verified on a candidate, so G01 still fails.
- Corrections:
  - The One Piece column said production was disabled and saving was off. One Piece has been on remote authority with saving on since #168.
  - Yu-Gi-Oh! has no graded or sealed support, and One Piece and Lorcana have no graded support.
  - JustTCG-backed features (graded, sealed, history charts) need the G07 proxy at launch.
  - The open requirement for USD-only valuation (EUR-only Pokémon quotes are excluded from totals) and the unpriced special finishes are recorded as visible limitations.
- Reconciled: G01 status; the Stage 3 runbook (#168 and #169 merged 2026-12-09, Pokémon revision 2 bundled in #208, price publication running on schedule); the completion plan's Pokémon and price rows; the iPhone acceptance status; and a launch-status summary in the docs index.
- Documentation only; links checked and `git diff --check` clean. No build, publication or install.

# 2026-12-10 — TCGCSV pricing posture for v1.0: L1 closed, residual risk accepted

- Owner decision: ScanStash v1.0 keeps TCGCSV as a source of numeric market prices and product mappings. **L1 — Closed for v1.0 — residual risk accepted.** Affirmative written TCGplayer permission is no longer a release prerequisite; stronger licensing is a post-launch milestone. This restores the 2026-11-21 launch-first posture with guardrails and supersedes the 2026-12-09 L1 blocker. It is a business-risk acceptance, not a legal opinion or a claim that the data is licensed. Authority: [launch contract](docs/release/launch-contract.md#tcgcsv-pricing-posture-for-v10--owner-decision-2026-12-10).
- Rationale (summary): public data via TCGCSV, whose maintainer permits use; TCGplayer's API agreement binds its licensees; numeric prices have a credible argument for limited copyright protection; a pre-launch permission requirement could delay release indefinitely. App Review, upstream continuity and rights-holder objections remain residual risks.
- Docs: launch contract (decision, guardrails A–D, TCGCSV usage evidence, derived-valuation research, reopening triggers; S17.05 and G07 status), [release follow-ups](docs/plans/release_followups.md#commercial-data-use-release-gates) (L1 disposition; L2 and L4 reworded as separate decisions not authorized by L1), proactive offline caching plan, artwork design (TCGplayer CDN review), documentation audit, docs index.
- Guardrail review: prices already reach the app only through ScanStash's hosted feed, so withdrawing it from our host disables TCGCSV-derived pricing without an app update while holdings and dated prices remain. No straightforward TCGplayer-artwork substitute exists without losing quality or completeness, so none was made. Source labels were already accurate.
- App change: a one-line non-affiliation and informational-estimate notice in the Settings → About footer, with a source test. Validation: `PrivacyAndSupportSurfaceTests` and `ViewConstructionSmokeTests`, 9 run, 0 failures (DebugRemoteLocal, simulator).
- Comparable-based valuation research may proceed; no valuation engine is authorized. Still excluded: currency conversion, manual valuations, fabricated prices, unsupported grading premiums, unverified substitutions, new paid providers.
- Unchanged: L2–L5, every `OFFLINE_PREFETCH_*` switch, L4 `distributionCleared: false`, freshness thresholds and Portfolio warnings. The paid JustTCG launch requirements (S09.07, G07) remain. No publication, activation or device install.

# 2026-12-10 — Installation candidate `a4ba0f9b` installed on the owner's iPhone

- Candidate: `main` `a4ba0f9b`: `ae60daf9` plus #224 (36-hour TCGCSV freshness window, unchanged-publication coverage) and #225 (build settings). No catalog, schema or control changes. Drafts #215 and #216 are excluded as unfinished.
- Validation (ProfileLocal DebugRemoteLocal, iPhone 17 / iOS 27.0 simulator): 19 classes covering the five catalogs, pricing, Portfolio, prefetch controls and view construction. 586 run, 3 skipped, 1 failure. The failure was `MagicOfflinePriceTableTests.testPeakStorageOfAReplacementStaysInsideTheCharge`, whose storage sampler recorded nothing under full-run load. Its class then passed twice alone (19 run, 1 opt-in skip each), and the code it covers is unchanged since `ae60daf9`.
- Build: signed ReleaseLocal (whole-module `-O`), `com.seankeller.CardScanner`, team `D4X943SP8Z`, `LOCAL_ONLY_SIGNING NO_CLOUDKIT`. Every `OFFLINE_PREFETCH_*` is empty and L4 `distributionCleared` is false. The profile expires 2026-12-12.
- Installed in place with the backup-verified installer. Backup: `T7/CardScannerDeviceBackups/20261210-065127` (3,522 files checksummed). An earlier attempt the night before stopped because the phone was locked; nothing was installed then.
- Active catalogs after launch: Pokémon r2, Magic r2 (hosted), One Piece r1, Yu-Gi-Oh! r4, Lorcana r1.
- Data:
  - Both stores pass `integrity_check`.
  - Unchanged: collected cards 1,247, activity 2,780, inventory events 2,829, price records 1,530, reference quotes 1,532, product identities 655.
  - Non-price fields of cards, inventory and activity are identical.
  - Normal refresh growth: daily closes 120 → 121, price-check days +1,245, price observations +758. Two product identities got new resolve and fallback-check timestamps.

# 2026-12-09 — Build performance: eager test compilation, parallel seed scripts, persistent DerivedData

The investigation measured local build times on the M1 Pro (8 cores, 16 GB) with DerivedData on the external SSD. Builds used the ProfileLocal `build-for-testing` path (DebugRemoteLocal) on an iPhone 17 / iOS 27.0 simulator, from `c7943b43`.

**Findings.**
- A clean build took 128–144 s, with CPU about 60% busy on average.
- The test target could not start compiling until the app's four seed-generating Run Script phases had finished. Xcode turns eager compilation off for a target that depends on one with script phases. Those phases also ran one after another.
- The app's largest 24-file compile batch also ran alone for about 30 s at the end of its compile.
- Memory and disk were not limits: no swap-outs, at least 41% memory free, and about 18 MB/s of disk I/O.
- An earlier 20-minute clean build happened under unusual machine load and is excluded.
- An incremental build after editing one view took about 20 s.

**Measured alternatives, not adopted.**
- Compiling each file separately took 98 s, and 8-file batches took 87 s. Neither beat the adopted settings alone (86 s).
- Running 6 parallel jobs took 88 s and 4 jobs took 110 s, so Xcode's default of 8 stays.
- Xcode compilation caching gave no Swift cache hits across DerivedData folders without prefix mapping. It was not pursued.

**Change.** The project-level build settings now set `EAGER_COMPILATION_ALLOW_SCRIPTS = YES` and `FUSE_BUILD_SCRIPT_PHASES = YES`. No source, script, or build-phase content changed.

**Verification.**
- A clean `build-for-testing` took 88 s, down from 128–144 s.
- Generated seed folders are byte-identical to the baseline build: Yu-Gi-Oh! 645 files, Lorcana v2 21, One Piece v2 68, Pokémon v2 205.
- All other resources match except `Assets.car`, which differs between baseline builds too, and the test binary.
- A no-op rebuild reruns nothing.
- Touching `scripts/catalog_sharding.py` reruns all four seed scripts, compiles no Swift, and produces identical seeds.
- The first rebuild after a clean build reran the four scripts once (about 10 s) without changing their output.
- `test-without-building` passed 56 of 56 tests across `PokemonCatalogV2Tests`, `OnePieceCatalogV2Tests`, `LorcanaCatalogV2Tests`, `YuGiOhShardedRuntimeParityTests`, and `CollectionPrintingBaselineTests`. That is a filtered run.
- An unsigned ReleaseLocal build for a generic iOS device succeeded in 304 s. It still uses whole-module `-O`, with the same seed file counts.
- Simulator and unsigned device builds only; no signed device install or release claim.

**Not changed (follow-ups).** Two type-check hotspots remain:
- `SealedBrowseViews.swift:1066` (`body`, 15.6 s)
- `CollectionCardDetailView.swift:833` (`#Predicate`, 14.1 s)

Workflow rules for persistent DerivedData folders, separate configurations, and build-once/test-many runs are now in `AGENTS.md` and `TradingCardScannerTests/AGENTS.md`.

# 2026-12-09 — Daily feed freshness, unchanged-publication coverage and publication schedule

After the `ae60daf9` install, Portfolio showed "Includes stale prices" with 1,098 of 1,247 holdings checked and 149 carried forward. Read-only analysis of the post-install copy:
- **Carried forward (149):** 147 TCGCSV-mirror holdings plus 2 graded slabs no provider prices.
  - TCGCSV breakdown: One Piece 80, Yu-Gi-Oh! 57, Lorcana 6, Pokémon 4.
  - Every one of the 147 has its exact mapping. Each was checked at 14:53, and the mirror confirmed an unchanged publication; the app recorded only the attempt.
  - Their capture (Dec 8 13:25 MST) was just over 24 hours old.
- **Mirror:** the live build was TCGCSV's Dec 8 20:09 UTC publication. GitHub skipped the 07:23 and 13:23 UTC runs and started the others about 3 hours late. The 19:23 slot also ran before TCGCSV's 20:10 update.
- **Yu-Gi-Oh!:** all 57 use the daily feed, not the December 6 fallback.
- **The One Ring:** the surge foil's legacy ledger key (`…:foil`) is aliased to the current `…:foil:treatment=surgefoil` key in both valuation and replay. It is valued once, at $397.53, with its Sept 4 observation kept as the first point of the surge foil history.
- **Count difference:** the earlier "148" counted that legacy key separately. The TCGCSV count is 147.
- **N's Zekrom (Pokémon Center stamp):** an upstream gap. TCGplayer lists only the plain, Poké Ball and Energy Symbol N's Zekrom products. The only price is Cardmarket in EUR, which is correctly excluded from the USD total.

Changes (owner-approved):
- `market-price-publication.yml` now runs at 20:40 UTC, with catch-ups at 23:40, 03:40 and 11:40. Still four runs a day.
- `PriceDisplay.freshness(asOf:source:)`: TCGCSV quotes are current for 36 hours. Every other source stays at 24 hours, and historical stays at 30 days for all. The Portfolio banner judges each holding by its own source's window.
- A check confirming an unchanged TCGCSV publication that still holds the stored quote now records a successful check (`lastSuccessfulCheckAt` and today's `PriceCheckDay`).
  - It writes no observation and never touches the capture time.
  - It never counts a quote retained after a failure, or a record with a failure recorded.
- Tests (ProfileLocal, iPhone 17 / iOS 27.0 simulator):
  - New `DailyMarketFeedFreshnessTests` (7): the 36-hour TCGCSV window versus 24 hours for other sources, the 30-day historical threshold, per-source Portfolio banner and outage staleness, unchanged-publication coverage with no new observation and no duplicate day, a quote retained after failure, a prior failure, and a newer publication still recording an observation.
  - 22 pricing, Portfolio, refresh and display classes: 790 passed, 10 skipped by design. `testAutomaticCollectionRefreshRevalidatesOlderMirrorWithoutRewritingCapture` was updated to the approved coverage rule.
- Replaying the post-install data at 14:53 under the new rule leaves 5 JustTCG Pokémon quotes (about 24.3 hours old) still over their unchanged 24-hour window, so the banner would still have shown at that moment.

# 2026-12-09 — Installation candidate `ae60daf9` installed on the owner's iPhone

- Candidate: `main` `ae60daf9` (offline caching engineering, cache-first artwork, bundled Yu-Gi-Oh! v2 revision 4). Scope frozen; #215, #216 and other feature work excluded.
- Validation on `6d58121a`: 37 focused classes, 1,085 tests, 0 failures, 12 environment-gated skips; #222's Yu-Gi-Oh! set (136 run, 0 failed) covers the seed delta. Simulator: Offline Availability shows all four switches off.
- Build: signed ReleaseLocal, `com.seankeller.CardScanner`, team `D4X943SP8Z`, local-only storage, every `OFFLINE_PREFETCH_*` empty, L4 off, affiliate redirects compiled out. Profile expires 2026-12-12.
- Installed in place with `devicectl` (no uninstall). At the owner's direction no fresh backup or restore rehearsal was taken; the verified 2026-12-09 05:29 backup is the baseline.
- After launch: collected cards 1,247 (identity fields byte-identical), activity 2,780, inventory events 2,829, price records 1,530, product identities 655, daily closes 120 — all unchanged; both stores pass `quick_check`. Price observations, reference quotes and price-check days grew from normal refreshes. Active catalogs: Pokémon r2, Magic r2 (downloaded), One Piece r1, Yu-Gi-Oh! r4, Lorcana r1.
- Phone checks from the consolidated acceptance checklist (artwork, Portfolio thumbnails, offline details) are with the owner.

# 2026-12-09 — Yu-Gi-Oh! v2 revision 4 published and bundled

- Revision 4 adds the compact price scope (N3, #195) as one new metadata shard; printings are unchanged (689 sets, 48,059 printings). The owner signed it with `sign-and-pack.sh yugioh-revision-4` (#206). Independent verification, [dry run 48405332040](https://github.com/Razorback2424/CardScanner/actions/runs/48405332040) and, after owner approval, [production run 48406342612](https://github.com/Razorback2424/CardScanner/actions/runs/48406342612): 3 objects uploaded, 643 unchanged, 646 verified. Both hosts serve pointer `48532b6f…` byte-identical. Details: [production handoff](docs/plans/offline-catalog-production-handoff.md#yu-gi-oh-revision-4).
- The bundled seed now carries the signed revision 4 manifest (`4377fdd0…`); `catalog.json` is unchanged.
- ProfileLocal DebugRemoteLocal, dedicated iPhone 17 / iOS 27.0 simulator: `Stage3YuGiOhDeliveryDrillTests`, `YuGiOhShardedRuntimeParityTests` and the ten classes in `YuGiOhIntegrationTests.swift`: 136 run, 135 passed, 1 skipped (opt-in live price check), 0 failed. Focused script tests (seed refresh, publish catalog, publisher, sharding, sign-and-pack, compatibility): 46 passed.
- No device test and no bundle-size or launch measurement for this refresh. Pokémon revision 3, L4 and the offline-caching switches are untouched.

# 2026-12-09 — Proactive offline caching: engineering closed

- Owner closed the cache-first artwork workstream (#220) and kept PNG for Pokémon artwork. No further proactive artwork downloading or wider offline caching is planned now. Every switch and L4 stay off; the 300 MB and 60 MiB budgets and the January 5 v1 review are unchanged.
- Deferred checks are now one [consolidated acceptance checklist](docs/plans/proactive-offline-caching.md#consolidated-acceptance-checklist) in the tracker: the offline pricing visuals (#211, #218), Portfolio row thumbnails and cache-first performance on a phone (#220), five-game offline details (#214), and per-switch device measurements. The tracker remains the authoritative record of what remains before activation. Documentation only.

# 2026-12-09 — Cache-first artwork display

- On-demand artwork now shows an image already on the device before any network request: the preferred image if cached, otherwise a cached lower-preference one (usually the thumbnail), upgraded only when it is clearly too small for its slot. A failed upgrade keeps the cached image. Portfolio rows prefer thumbnails. No new cache, no prefetching, no switch changes. Details: [design doc](docs/plans/offline-card-details-artwork.md#cache-first-artwork-display-implemented).
- Simulated 800 ms network with only the thumbnail cached: first artwork 800 ms before, 37 ms after.
- Pokémon `low.webp` evaluated on 10 cards: 64% smaller, same size, faster decode, but one card lost its transparent corners, so PNG stays.
- ProfileLocal, dedicated iPhone 17 / iOS 27.0 simulator: `CacheFirstArtworkTests` (14), `BrowseFeatureTests` (110) and `ViewConstructionSmokeTests` (2) all pass. Simulator screenshots of Collection, Portfolio, card detail and Browse showed no regressions. No device test; scrolling and memory not measured on a phone.

# 2026-12-09 — Proactive offline caching: closeout of Workstreams A, B and C

- Merged: #214 (details and artwork design, `ff005271`), #217 (prefetch activation readiness, `86741185`) and #218 (display-only offline Magic pricing, `8524ae93`). The tracker now records each as done and lists [what remains before activation](docs/plans/proactive-offline-caching.md#remaining-before-activation): commercial permissions L1–L5, the owner's signature for Pokémon revision 3, device validation for each switch, and the deferred acceptance screenshots.
- Every `OFFLINE_PREFETCH_*` switch and the L4 scope stay off. Nothing signed or published. Documentation only; no new testing for the closeout.

# 2026-12-09 — Offline Magic pricing in Scanner and Price Check (display-only)

- Branch `claude/magic-offline-scanner-pricecheck-d0ecb6`. Scanner receipts and Price Check show an eligible price from the #211 Magic table while no usable quote exists, including while the live check runs. Read only through `MagicPriceAdapter.offlineQuote`. No new cache, no new authority, no read-API change. Inert while `OFFLINE_PREFETCH_MAGIC_BULK` is off.
- Display-only: the price is held beside the result's quote (`onDevicePrice`), so no Price Check refresh, reference write, `reconcileOwnedPrice`, scanner `storeCatalogPrice` or session value can save it. A newer local price, a newer confirmed miss or a live answer always wins.
- The safeguards a future saved table price would need are recorded in the [tracker](docs/plans/proactive-offline-caching.md#future-enhancement-saving-validated-table-prices-not-approved-not-built).
- ProfileLocal, dedicated iPhone 17 / iOS 27.0 simulator: `ScannerViewModelTests`, `QuoteCacheTests`, the new `PriceCheckOnDevicePriceTests`, `MagicOfflinePriceTableTests`, `PricingTests`, `PriceAvailabilityStateTests`, `MagicCatalogActivationTests` and `ViewConstructionSmokeTests`: 381 run, 380 passed, 1 skipped (the opt-in table measurement), 0 failed, on the branch rebased onto #217.
- No device test. The screenshot is deferred to the consolidated acceptance session. L3 still applies.

# 2026-12-09 — Prefetch activation readiness (Workstream A)

- Branch `claude/prefetch-activation-readiness-bbe311`. The three activation requirements in [`docs/plans/proactive-offline-caching.md`](docs/plans/proactive-offline-caching.md#before-any-prefetch-switch-is-turned-on) are done for the price-feed prefetcher and the Magic bulk prefetcher through one shared `OfflinePrefetchRunGuard` (`OfflinePrefetch.swift`), which a future thumbnail prefetcher can reuse.
  - Conditions (Wi-Fi, no expensive or constrained network, no Low Power Mode) are rechecked before every price-feed group, and periodically during the Magic download and ingestion. A change stops the run with `.conditions` and keeps its resume state.
  - Replaceable storage is re-measured during the run (price-feed groups; Magic download, ingestion and replace). Each check counts bytes stored since the last measurement and the next step's temporary files.
  - Superseded data: a price-feed group is discarded if the host publishes a newer build during its download (new stop reason `.superseded`). The Magic table replace refuses an older Scryfall snapshot than the table on disk, and an older snapshot is not downloaded.
- Every `OFFLINE_PREFETCH_*` switch and the L4 scope stay off; L1–L5 unchanged. Nothing ran against the live feed or Scryfall; no device testing.
- ProfileLocal, dedicated iPhone 17 / iOS 27.0 simulator, local fixtures only: `OfflinePriceFeedPrefetchTests`, `PriceGroupRetentionTests`, `MagicOfflinePriceTableTests` and `PokemonTCGCSVPriceTests`: 123 run, 121 passed, 2 skipped (opt-in real-catalog and live checks), 0 failed. The three timing-sensitive new tests passed 10 repeated iterations (30 runs).
- Review correction: conditions now require a Wi-Fi interface (`NWPath.usesInterfaceType(.wifi)`), so an inexpensive, unconstrained cellular path is refused; the tracker states where checks run (between price-feed groups; every 5 s for Magic). `OfflinePriceFeedPrefetchTests` and `MagicOfflinePriceTableTests`: 31 run, 30 passed, 1 opt-in skip, 0 failed.

# 2026-12-09 — Offline card details and artwork design (proposal)

- Preserves the design and sampled measurements from `e80991bd`. See [`docs/plans/offline-card-details-artwork.md`](docs/plans/offline-card-details-artwork.md).
- Proposed closeout: no separate card-detail prefetcher unless consolidated offline checks identify a gap; evaluate cache-first display and Pokémon WebP separately. Owned-card and recently browsed thumbnails use provisional ceilings within the existing 60 MiB artwork cache and 300 MB overall budget, with no cache-cap increase. L5 remains open per provider; Workstream A safeguards are prerequisites to proactive artwork downloads.
- Documentation only. No new app code, simulator/device testing, provider downloads, production signing, publication or activation. Local workstreams A and B remain untouched.

# 2026-12-09 — Pokémon market mapping expansion: unsigned candidate and L4 scope gate

- Branch `claude/pokemon-mapping-expansion-f8c8a2` (from `offline-price-coverage-step1`, #210). Report: [`docs/research/pokemon-market-mapping-coverage/2026-12-09/`](docs/research/pokemon-market-mapping-coverage/2026-12-09/README.md).
- `scripts/pokemon_market_mapping_expansion.py` classifies every browsable printing as mapped, ambiguous or without a market product, with one reason code. It maps only on exact matches; the report gives the full rule.
  - Inputs: TCGCSV build `2026-12-08T20:09:21+0000` and the app's Scan and Browse inventory for signed revision 26.
  - Results: 38,264 printings; 23,909 mapped, 9,404 ambiguous, 4,951 with no market product.
- Unsigned v2 revision 3 candidate (manifest `1fd3ce80…`, parent revision 2 `7114d5fb…`). Only `finish-evidence` changes. It carries 23,917 bindings: 301 reviewed plus 23,616 generated, across 131 groups. `catalog_release_preflight.py --game pokemon-v2` (new option): largest shard 5.57 of 8 MiB, total 25.46 of 128 MiB.
- Gate L4: `publisher/pokemon-price-scope.json` (`distributionCleared: false`) keeps the distributed Pokémon scope at the 301 revision 2 lanes in 7 groups, even if a wider signed revision goes live. Clearing it requires a date and the owner's record.
- Local script tests: `test_pokemon_market_mapping_expansion`, `test_price_publication_pipeline`, `test_market_price_feeds`, `test_pokemon_catalog_v2`, `test_catalog_parity`, `test_catalog_release_preflight`, `test_pokemon_tcgcsv_audit` and `test_market_price_rollback` all pass. Nothing was signed, uploaded or published.
- Pre-merge checks (no app code changed; tests only): the generator now also requires the app's exact number check (12 e-Card rows held). Opt-in `PokemonCatalogV2CandidateTests` loads the candidate through the Swift reader with the fixture key: 23,917 mappings, all 301 revision 2 identities unchanged. Simulator cost against revision 2: mapping decode 8 → 268 ms, resident table 2.8 → 29.1 MiB, bundled seed +323 KiB. `testV2GroupOutsideThePublishedScopeNeverReachesTheNetwork` passes. A 233-row stratified review found no mismatches. The 5,284 checklist-missing finishes and the `mee` Energy identity split are a separate [investigation](docs/research/pokemon-market-mapping-coverage/2026-12-09/checklist-consistency-investigation.md).

# 2026-12-09 — Proactive offline caching: Magic compact price table (built, off)

- On branch `claude/magic-offline-price-table-13a6ad` (from #210): `MagicBulkPricePrefetcher` builds a compact table of Scryfall USD prices from the `default_cards` bulk file. It runs as a step of the existing background prefetch phase behind the switch `OFFLINE_PREFETCH_MAGIC_BULK`, which stays off in every configuration. Release gate L3 applies.
  - Wi-Fi only, yields to the app, resumes an interrupted download or ingestion, uses the price feed's storage budget, and deletes the bulk file after ingestion.
  - Lookups go only through `MagicPriceAdapter.offlineQuote`, for display in Browse card detail when no live quote exists. Collection prices, saved quotes and portfolio history never read it.
- Real catalog, measured from one manual download (`updated_at` 2026-12-09T10:07:24Z, not committed): 108,466 English paper printings, 101,215 with a USD price, a 2,834,052-byte table (2.8 MB), ingested in 9.1 s on the simulator.
- ProfileLocal, dedicated iPhone 17 / iOS 27.0 simulator, local fixtures only:
  - `MagicOfflinePriceTableTests` and `ScryfallBulkCatalogHealthTests`: 20 passed, including the opt-in measurement.
  - With `PricingTests`, `PriceAvailabilityStateTests`, `OfflinePriceFeedPrefetchTests`, `BackgroundPriceRefreshSurfaceTests`, `ViewConstructionSmokeTests`, `CardGameForwardCompatibilityTests` and `MagicCatalogActivationTests`: 188 run, 187 passed, 1 skipped (the opt-in measurement), 0 failed.
- Pre-merge coverage added in [#211](https://github.com/Razorback2424/CardScanner/pull/211):
  - merged printings
  - finish-specific pricing
  - sampled peak storage against the charge
  - an unchanged snapshot is neither downloaded nor ingested
  - failed, short, damaged and interrupted updates keep the previous table
- Offline Magic pricing in Scanner and Price Check is recorded as the next workstream, reusing this table.
- The owner approved #211 for integration after #210, with the switch kept off. The visual check of the Browse fallback and diagnostics is deferred to the consolidated offline caching acceptance session, not a merge blocker. Not tested on a device.

# 2026-12-09 — Proactive offline caching: owner decisions and prefetch infrastructure

- The owner separated engineering approvals from commercial data-use permissions. The permissions are now release gates L1–L5 in [`docs/plans/release_followups.md`](docs/plans/release_followups.md#commercial-data-use-release-gates). L1 makes rights for the existing R2 price mirror a release requirement, superseding the 2026-11-21 "accept unresolved risk" disposition.
- On branch `offline-price-coverage-step1`:
  - Per-provider prefetch switches (`OfflinePrefetchSource`), off in every configuration.
  - `OfflinePriceFeedPrefetcher` runs at the end of the existing background processing task:
    - Wi-Fi only, yields to the app, stops before the 300 MB budget
    - verified v2 manifest only; speculative writes only
    - an interrupted run resumes by skipping groups already at the current build
  - The diagnostics screen shows each switch and the last prefetch run.
- Tests used the local fixture server only; nothing ran against the live feed. ProfileLocal, iPhone 17 / iOS 27.0 simulator, filtered run: 302 run across `OfflinePriceFeedPrefetchTests`, `PriceGroupRetentionTests`, `PriceAvailabilityStateTests`, `PokemonTCGCSVPriceTests`, `PricingTests`, `QuoteCacheTests`, `CollectionStoreContinuityTests`, `BackgroundPriceRefreshSurfaceTests` and `ViewConstructionSmokeTests`. 301 passed, 1 skipped (opt-in), 0 failed.

# 2026-12-09 — Proactive offline caching: Step 0 and Step 1

- Step 0 recorded in [`docs/plans/proactive-offline-caching.md`](docs/plans/proactive-offline-caching.md):
  - The whole R2 price feed is 692 groups, 13.5 MB raw (about 12 MB stored, about 1.4 MB over the network).
  - Pokémon has only the 7 reviewed groups in the feed.
  - Orphaned One Piece v1 catalog copies (about 100 MB) are the main storage cost.
  - Licensing and v1-retirement decisions are listed for the owner.
- Step 1 on branch `offline-price-coverage-step1` (from `main` `b7922de3`):
  - one five-state price classifier (`PriceDisplay.availability`)
  - speculative-first group eviction, marked with an extended attribute on each group file
  - Settings → Diagnostics → Offline Availability
- ProfileLocal, iPhone 17 / iOS 27.0 simulator, filtered runs:
  - `PriceAvailabilityStateTests`, `PriceGroupRetentionTests`, `QuoteCacheTests`: 62 passed.
  - `PricingTests`, `PokemonTCGCSVPriceTests`, `LorcanaPricingTests`, `YuGiOhPricingTests`, `ViewConstructionSmokeTests`: 256 run, 248 passed, 8 skipped (opt-in tests skipped by default), 0 failed.
- The new screen has not been inspected visually or on a device.

# 2026-12-09 — Pokémon revision 2 published and final closeout

- Pokémon v2 revision 2 was published in [run 48292072979](https://github.com/Razorback2424/CardScanner/actions/runs/48292072979) (dry run 48290617734; the first dry run was refused at the publish gate after `main` moved, and the rerun's receipt was byte-identical). Both hosts serve pointer `1abf5ca8…`; 203 files hash-verify on each; revision 1 stays available for rollback. 299 of 301 mappings are priced live.
- [#208](https://github.com/Razorback2424/CardScanner/pull/208) bundles the signed revision 2 seed (`7114d5fb…`). [#207](https://github.com/Razorback2424/CardScanner/pull/207) fixes a bind regression from #201: a required game no longer becomes unavailable when the collection is busy. [#176](https://github.com/Razorback2424/CardScanner/pull/176) (affiliate links, redirects inactive outside App Store production and pending owner confirmation) and [#206](https://github.com/Razorback2424/CardScanner/pull/206) (Yu-Gi-Oh! revision 4 signing path, awaiting the owner's signature) merged.
- Scheduled price run 48226457779 is the first recorded scheduled success. With the #193 cache its restore step took 2 min 28 s instead of about 18 min.

# 2026-12-09 — Pokémon price authority, remediation closeout and branch cleanup

- Run 48207207627 completed: the Firebase backup reported `Firebase Rollback Readiness: READY`, and both hosts serve build `f20e3f1b8e3e`. Scheduled run 48226457779 started at 04:10 UTC, the first scheduled execution observed.
- [#201](https://github.com/Razorback2424/CardScanner/pull/201) merged the Pokémon price authority, including the recovered coordinator commit, after 769 script tests and 359 ProfileLocal tests. The unsigned revision 2 rebuilds byte for byte (manifest `91aac1f4…`). Its parent is the live revision 1 (`0845f4b1…`), and only `finish-evidence` changes: 301 mappings, 299 of them priced in build `f20e3f1b8e3e`. `sign-and-pack.sh pokemon-revision-2` awaits the owner's signature.
- [#202](https://github.com/Razorback2424/CardScanner/pull/202) (R8) merged after 188 ProfileLocal tests. R4 is closed as intended behavior. R10, R11, A2 and D13c are recorded as merged, and the dead-code row is closed; see the [ledger](docs/plans/migration-remediation-ledger.md).
- Merged branches and the `migration-remediation` and `yugioh-price-scope` worktrees were removed ([inventory](docs/plans/consolidation-archive-inventory.md)). #176 stays open pending the owner's affiliate decisions.

# 2026-12-09 — Combined price publication and remediation follow-up

- [Manual run 48207207627](https://github.com/Razorback2424/CardScanner/actions/runs/48207207627) passed R2 verification at `28375991`. Production and staging returned the exact pointer, both catalog scopes, the legacy price index and marker for build `f20e3f1b8e3e`. The legacy One Piece and Yu-Gi-Oh! groups, products and finish lanes are covered. The Firebase backup was queued. GitHub showed no scheduled execution for 01:23 UTC at this checkpoint.
- [#191](https://github.com/Razorback2424/CardScanner/pull/191) merged after 754 script passes and 9 skips. Both Ubuntu images and the local macOS OpenSSL 3 path verified the production Ed25519 signatures and rejected a changed signature. Hosted macOS jobs were queued at merge.
- [#178](https://github.com/Razorback2424/CardScanner/pull/178) moved R2 headers into their own file. Firebase Hosting stays configured for rollback. 161 focused script tests and the static policy check passed.
- [#194](https://github.com/Razorback2424/CardScanner/pull/194) merged after 74 ProfileLocal tests on the existing Migration Closeout simulator. A 12-shard fixture staged in 169 ms with four transfers at peak. [#195](https://github.com/Razorback2424/CardScanner/pull/195) merged after 110 focused script tests. The compact Yu-Gi-Oh! scope needs a signed successor before it can run in production.

# 2026-12-08 — Migration consolidation: Group 1 fixes, integrations and archives

- Group 1 ([#175](https://github.com/Razorback2424/CardScanner/pull/175)):
  - D1 + N1: the Firebase price backup restages the v2 build from the verified primary artifact's scopes. An offline end-to-end pipeline test covers it.
  - D2: Pokémon v2 assets and catalog pick one revision.
  - D4: launch bind waits out a busy collection instead of disabling the game.
  - Each regression test fails on the old code.
- Group 2:
  - D6 ([#179](https://github.com/Razorback2424/CardScanner/pull/179)): Price Check now records confirmed price misses from the quote's own source.
  - D12 ([#180](https://github.com/Razorback2424/CardScanner/pull/180)): the installer reports v2 seeds and acknowledged channel releases, and normalizes the after-launch copy.
- Group 4 preparation (D11, [#178](https://github.com/Razorback2424/CardScanner/pull/178)): R2 response headers move to `publisher/r2-hosting-rules.json`, with a parity check against `firebase.json`.
- Integrated:
  - #145, the future-dated release preflight;
  - the scanner band ([#177](https://github.com/Razorback2424/CardScanner/pull/177));
  - centering v1 (#172);
  - share images without captions (#123);
  - the installer `--no-launch` option, two test-guide lines and twelve 2026-12-06 progress entries from the primary checkout.
- The TCGplayer affiliate links are preserved as draft [#176](https://github.com/Razorback2424/CardScanner/pull/176), inactive behind an unset approval flag.
- Pokémon price authority: [proposal](docs/plans/pokemon-price-authority-v2-proposal.md) for the owner's decision. The branch has the machinery but no mapping data. The live v1 release never carried mappings, so v2 had nothing to carry.
- Thirty-four archive tags under `archive/2026-12-08/` preserve every branch, stash and uncommitted change not integrated; see the [inventory](docs/plans/consolidation-archive-inventory.md).
- Evidence is local only: simulator iPhone 17 / iOS 27.0, ProfileLocal and script suites. No device install was made.

# 2026-12-08 — Centering v1 reliability, latency, and release-gate improvements (isolated draft branch)

Isolated centering work on `feat/centering-v1-improvements` (based on `origin/main` at `9828c895`), kept separate from offline catalog activation work for independent evaluation after catalog device acceptance.

**Genuine reliability, speed, and UX improvements:**
- **Outer/inner detection bug fixes (`CardCenteringAnalyzer.swift`):**
  1. `frameEnclosedCard` now checks `.max()` across all four corners (`<= 0.02`) instead of `.min()`, preventing a single tight photo margin from mistaking the physical card for a crop boundary and promoting its printed inner border to the red outer quad.
  2. `registeredBackTemplate` Magic-back identity gate now requires a dark outer border (`outerBorderBrightness <= 0.35`) and non-bright interior (`centralPatchBrightness <= 0.62`), preventing bright yellow/orange front cards from false-matching `magic-back-classic-v1`.
  3. `innerQuadFromProfiles` now checks `scores[index - 1]` at the `0.02` boundary and clamps `coherentFit` so `depth` stays in `[0.02, 0.12]` and `depth - radiusNormalized >= 0.015`, preventing inner lines from drifting outward into the outer cut edge.
- **3-of-4 partial inner-frame recovery (`CardCenteringAnalyzer.swift`):** When 3 sides have strong consensus (`>= 0.30` each, mean `>= 0.38`) and neither Vision nor scalar found a complete 4-sided inner frame, estimates the 4th starting edge from the opposite border, marks `.declined`, and discloses the estimate.
- **Bit-exact C Lab profile kernel (`CardCenteringPixelKernels.c/.h`, `TCSCenteringProfileScores`):** Moves the 4 × 320 × 240 bilinear Lab profile loop from Swift into C, cutting simulator `REQ-022` wall time from `0.557 s` median / `0.609 s` max to **`0.402 s` median / `0.439 s` max** while passing `testOptimizedCalculationsMatchReferenceGeometryAndProfiles` bit-exact.
- **UI polish & dead Release code cleanup (`CardCenteringView.swift`, `CardCenteringMeasurement.swift`, `CardCenteringAnalyzer.swift`):** Cached decoded source `UIImage` per `imageRevision` in `nativeDetailCrop(in:)`; dimmed `"Measuring…"` view during photo replacement; stopped auto-expanding `Exact Values` steppers; guarded ~780 lines of `#if DEBUG`/test-only centering code out of Release builds.
- **New regression tests (`CenteringExportTests.swift`):** Added `testThreeOfFourInnerBordersRecoverStartingFrameAndStayDeclined` and `testHighContrastOuterEdgeDoesNotPullInnerBorderIntoOuterCut`.

**Reductions in default test coverage (explicitly opt-in, not counted as passing when skipped):**
- `RUN_CENTERING_RESEARCH_TESTS=1`: Quarantines `CenteringPrintPilotTests` (45 DEBUG-only print-reference pilot tests), `CenteringBoundaryResolverExperimentTests` (3 supplied-layout experiments), and `testDevelopmentAblationsRecordRecallSelectionAbstentionAndFullRatioError` (36-config ablation matrix).
- `RUN_CENTERING_SIMULATOR_TIMING_GATE=1`: Moves `testREQ022AnalysisPerformanceOverAllFixtures` simulator wall-clock assertion behind opt-in; real latency is gated on physical iPhone.
- `RUN_HISTORICAL_DISPUTED_GT_GATE=1`: Keeps `IMG_0347`, `IMG_0348`, and `IMG_0780` analyzed, geometry-checked, and logged in `testInitialGuidesMatchExistingDevelopmentAnnotations`, while making their raw historical `<= 2.0 pp` assertions opt-in pending independent re-annotation; `IMG_0351` is gated on curvature warning + declined confidence; the 5 undisputed flat fixtures (`IMG_0349`, `IMG_0350`, `IMG_0352`, `IMG_0781`, `IMG_0783`) remain hard-gated at `<= 2.0 pp` and `IMG_0782` remains hard-gated at `nil` inner frame.
- Published [Centering v1 Release Gate](docs/release/centering-v1-release-gate.md) and indexed it in [docs/README.md](docs/README.md).

**Verification & remaining limitations:**
- Simulator runs performed against the pre-isolation working tree (`1bcfe714` dirty, `TradingCardScanner-ProfileLocal`, iOS 27.0 Simulator `088BA8A3-C59A-47D3-91D1-A8111F1E62B2`): `CardCenteringAnalyzerTests` 26/26, `CardCenteringGroundTruthTests` 15/15, `CardCenteringInvariantTests` (`INV-1`, bit-exact reference match, `REQ-022` timing, `REQ-043` front negative class) passed, `CenteringExportTests` 64/64, `CenteringReviewTests` 10/10, `CenteringSpatialMeasurementTests` 13/13; `ReleaseLocal` simulator build succeeded; visual zoomed-corner checks on two real white-background Pokémon cards (Pikachu `LR 41.0/59.0, TB 50.1/49.9` and Mew `LR 45.7/54.3, TB 54.2/45.8`) confirmed red outer and cyan inner alignment.
- Remaining limitations: physical iPhone acceptance (`J08`, `DEVICE-PENDING-1..5`, 15–20 real-card smoke test, on-device latency) and independent re-annotation of `IMG_0347`/`IMG_0348`/`IMG_0780` remain open; branch has not yet been re-tested after rebasing onto `9828c895`.

# 2026-12-08 — Combined device session: candidate installed on the owner's iPhone

- Backups B0, B1 and B2 of the owner's full app container were taken and verified on the T7 SSD; B0's full restore was rehearsed in the simulator. The original installed build is preserved read-only.
- Baseline (main 13aad8ac), then the candidate (2119ec27: #168 + #169), were installed under the real bundle ID with the backup-verified installer. The collection, history, inventory and price records are unchanged after both installs.
- Candidate first launch: Pokémon v2 installed hosted manifest `0845f4b1`; One Piece v2 runs on its bundled signed revision 1.
- Deferred by the owner to pre-release acceptance, recorded as not tested: the destructive offline fresh-install drill, extended memory testing and device benchmarking (cold-launch timings, scan and search medians).
- No new defects. A pre-existing launch race can briefly mark One Piece unavailable on a cold first launch after an update; relaunching recovers it.

# 2026-12-08 — v2 cache rules live on both hosts; combined device session prepared

The owner applied the #170 cache rules in Cloudflare: staging first, then production. Rule 1, then rules 3
and 4, were each checked as they propagated. `verify_hosting_cache.py v2-edge` passed on both hosts, with 41 checks
each:
- every v2 manifest and shard is a cache hit;
- pointers and the One Piece v2 scope are never cached;
- all three nonce parameters bypass the edge;
- missing objects return uncached 404s.

The staging `live` check (v1 releases, price builds, pointers, v1 prices) and production spot checks of
pricing and v1 paths were unchanged. Evidence is in `/Volumes/T7/CodexBuild/stage3-device-session-20261208/`.

The combined device session is prepared: a baseline at `13aad8ac` and a candidate tree `03457711` (#169 on #168 on
`main`). Both install as the owner's app, through the backup-verified installer. No install or deletion starts until
backup B0 has passed the installer's checks, an independent verification and a simulator restore rehearsal. The
owner's data is restored from B0 after the offline fresh-install test. The owner accepted the iPhone 15 Pro Max
coverage limitation.
The owner accepted that a later One Piece or Pokémon revision arriving on device is not tested on device; the
simulator drills and a real signed Magic update on the shared channel cover it. The runbook records that this
baseline measures only the activation increment, and that the final configuration, with legacy removals, gets its
own bundle, storage, launch and regression check.

# 2026-12-08 — Edge caching for every v2 catalog; Stage 3 runbook updated

The Cloudflare cache rules now cover all five v2 catalog namespaces, on both staging and production:
- **Immutable rule:** gains the Lorcana, One Piece and Pokémon v2 manifests and shards.
- **Bypass rule:** gains their pointers and the One Piece v2 price scope.
- **Nonce rule:** gains their prefixes.

Rule order, error-response no-store and pricing paths are unchanged. The repository now records the production
rules as active, as they have been since the 2026-12-06 cutover. The static check requires staging and production
to differ only by hostname, and it derives the required v2 paths from the publisher's own namespace list.

A new read-only `verify_hosting_cache.py v2-edge` checks both hosts:
- pointers and scopes are never cached;
- manifests and shards become edge hits;
- nonce readbacks bypass the edge;
- missing objects return uncached 404s.

Before the change it fails at `lorcana/v2` (`DYNAMIC`); restricted to Yu-Gi-Oh! and Magic it passes on both hosts.
The owner applies the rules in the Dashboard, following `docs/plans/r2-cache-verification.md`.

The Stage 3 runbook now records both catalogs as signed and published. It adds the two pricing acceptance runs and
combines the One Piece and Pokémon device gates with final C4 acceptance: one baseline build, one candidate build
and one device session.

# 2026-12-08 — One Piece v2 pricing path traced; two breaks fixed

Switching price preparation to `capture-r2-scopes --one-piece-v2` would have
broken two later steps in `market-price-publication.yml`:

- **R2 price publish.** `r2_catalog_publish.py --primary-prices` refused any
  planned key under a sharded namespace before it filtered to
  `market-prices/`, and the candidate now holds
  `one-piece/v2/market-price-scope.json`. It now filters first.
- **Firebase backup.** `check-catalog-scopes` compared v1 scope paths in the
  restored site with the candidate, which no longer has a One Piece v1 scope.
  It now checks the v1 scope against the backup site and the v2 scope against
  R2's active `one-piece/v2` scope. It still requires the v1 scope that the
  restore script writes for v1 rollback clients.

The rest of the path reads only paths that do not change. These steps use v1
paths on both sides, and those stay as they are: `confirm-r2-scopes`, the
Firebase readback, `rollback_readiness.py` and
`verify-firebase-catalogs`. Price builds carry `scopes/one-piece.json`,
validated against their own price groups. Today the v2 scope equals the v1
scope in all 52 groups and 3,066 products and lanes, so prices do not
change. A new test runs the whole v2-scoped path: R2 publish (only
`market-prices/` written; the build's scope is the v2 scope), the backup
scope check, build-history paths, and refusal when the R2 scope moves or
the v1 rollback scope is missing. It fails without either fix.

The Cloudflare check found that the cache rules cover Yu-Gi-Oh! v2 and Magic v2
immutable objects but not Lorcana, One Piece or Pokémon v2, which are
`DYNAMIC`. This is recorded in `docs/catalog-delivery.md` and left unchanged.

# 2026-12-08 — One Piece v2 activation prepared (not merged)

The signed revision 1 manifest (`54fce004…`) is now the bundled seed
`OnePieceCatalogSeed/hosted-manifest.json`. The build phase rebuilds exactly
that manifest. `ONE_PIECE_CATALOG_V2_ROLLOUT_MODE = remoteAuthority`. The
Release gate checks the mode, the v2 pin and the bundled manifest hash. Price
preparation reads the `one-piece/v2` scope (`capture-r2-scopes
--one-piece-v2`). The drills keep their unsigned baseline: the fixture rebuilds
the unsigned seed from the signed payload and checks that it hashes to the
anchor `b2c8f414…` that production signed. The 10 One Piece v2 tests and 956
One Piece–adjacent tests pass on the simulator, with 1 skipped. The v2 price scope went live the same day,
in a retry from `a264b8d3` that wrote only that object. The PR merges only after the One Piece device gate
passes (not waived) and the owner approves.

# 2026-12-08 — Pokémon v2 revision 1 published; activation prepared (not merged)

The approved Pokémon v2 revision 1 (asset 851216712, archive `05b7f915…`, pointer `8e3f7cf7…`) was published
locally from `a264b8d3` under a verified GitHub write freeze. The new dry run's receipt was byte-identical to the
approved one. All 204 immutable objects and the pointer read back byte-identical on both hosts at plain and
cache-busted URLs. The One Piece v2 price scope was published in the same freeze window (only that object). The
One Piece v1 pointer and scope are unchanged. The freeze was lifted and every workflow and environment was restored.

The activation branch bundles the signed manifest (`0845f4b1…`) as `PokemonCatalogV2/hosted-manifest.json` and
sets `POKEMON_CATALOG_V2_ROLLOUT_MODE = remoteAuthority`. The Release gate checks the mode, the v2 pin and the bundled
manifest hash. The drills keep their unsigned baseline, rebuilt from the signed payload and checked against the
anchor `b2009131…` that production signed. The PR merges only after One Piece activation, the Pokémon device gate
(not waived) and owner approval.

# 2026-12-08 — One Piece v2 revision 1 published; scope write fixed

The approved One Piece v2 revision 1 (asset 851198063, pointer `a77abd00…`)
was published locally from `546cba2b` under a verified GitHub write freeze.
All 68 immutable objects and the signed pointer read back byte-identical on
both hosts, at plain and cache-busted URLs. The v1 pointer and v1 price scope
did not change. The run then stopped before writing
`one-piece/v2/market-price-scope.json`. For a sharded namespace,
`r2_catalog_publish.py` conditioned every write in the pointer and scope tiers
on the pointer's ETag, so R2 refused the new scope (412). `one-piece/v2` is the
first sharded namespace with a price scope. Only the pointer tier uses that
condition now; the scope uses its own state. Tests cover a first publish, a
later revision, and a retry that writes only the missing scope. Nothing
reads the v2 scope until activation, and the freeze was lifted with every
workflow and environment restored.

# 2026-12-08 — Pokémon v2 pin committed; One Piece signing recovered

The owner generated the dedicated Pokémon v2 key. Its public pin
`pokemon-production-v2-2026-12-08-01` is in
`Config/PokemonCatalogV2Production.xcconfig`. `POKEMON_CATALOG_V2_ROLLOUT_MODE`
stays unset, so v1 remains authority. With this pin, the steps up to the
public-key export pass against the regenerated revision 1 candidate (unsigned
manifest `85a91ac5…`, anchor `b2009131…`, 32,428 → 32,428 printings). The
next step is owner-run signing with `scripts/sign-and-pack.sh pokemon`.

The One Piece signing run signed and verified, then stopped at metadata: the
script never wrote the `one-piece/v2` price scope. The signed tree was
recovered without re-signing. It was verified again, given its pointer-bound scope
(52 groups, the same as v1), metadata and ZIP (`6d8282ff…`, pointer
`a77abd00…`). `sign-and-pack.sh` now writes the scope, and
`test_sign_and_pack.py` checks each game's full signing-to-packaging sequence
against the scoped-namespace table the metadata step enforces.

# 2026-12-08 — Lorcana D4: v1 delivery code removed

The completion ledger now tracks implementation, production activation,
device acceptance and retirement as separate milestones per game.

Lorcana's v1 coordinator, update client, release store, envelope and
signature are gone. Production already ran on v2, and only the Debug review kit
and tests still built them. The review routes (`LorcanaReview`,
`LorcanaPricingReview`) and the collection-authority tests now activate
reviewed manifests through `LorcanaReviewCatalogSource`. It is Debug-only and
in memory, and keeps the rollback, collision and UUID/finish-evidence
transition rules. The preflight drops the v1 Lorcana envelope budgets and keeps
the manifest budget. The ReleaseLocal build succeeds. All 161 Lorcana tests pass on the simulator, with 9
opt-in live, prepared-expansion and benchmark tests skipped. Current `main`
also passed the regression deferred while the build drive was disconnected:
35 Yu-Gi-Oh! resolution and Pokémon v2 tests, 0 failures.

# 2026-12-08 — Hosting retirement inventory (D5, D6 preparation)

[`docs/plans/hosting-retirement-inventory.md`](docs/plans/hosting-retirement-inventory.md)
records every remaining Firebase Hosting dependency and the historical
releases D5 and D6 must keep. Every production configuration already points the
app at `catalog.scan-stash.com`. Three allowlists still accept the `web.app`
origin. A live check found identical Pokémon and One Piece v1 pointers on both
hosts. The Hosting price copy trails R2 by a day. Hosting stays until at least
2027-01-05; Functions, Firestore and App Check stay.
# 2026-12-08 — Price publication in its own workflow

The R2 price publish, the R2 build inventory and the Firebase price backup
moved unchanged from `yugioh-catalog.yml` to `market-price-publication.yml`,
with the same schedule, inputs, environments and concurrency groups.
`yugioh-catalog.yml` keeps only the catalog candidate build. The local
publication write freeze, the One Piece shared-site check, the rollback
readiness and price rollback tests now name the new workflow. The freeze and
started-job checks keep `yugioh-catalog.yml` until 2027-01-08. Its runs from
before the move still hold the price jobs, and GitHub can re-run them for 30
days. The migration is not operationally complete until the first scheduled
run of the new workflow is verified: R2 delivery, cache verification and the
Firebase backup. The Stage 2
ledger counts price runs from both files, so earlier runs in its window still
count. All 728 script tests pass, with 8 skipped.
# 2026-12-08 — Magnificent Maestros quote lanes reconciled (#159)

The 2026-12-06 capture recorded a TCGplayer market price for MAMS-EN005,
MAMS-EN011 and MAMS-EN016. Their membership moved to `providerMarket`, and
decision O6 withholds the quote. All 12 listed Grand Master Rares remain
quote-less and priced for First Edition, so the catalog needed no change. The
test now counts both provider lanes and pins the three market observations.
`YuGiOhResolutionTests` passed all 25 tests on the simulator.
# 2026-12-08 — Pokémon checklists, finish evidence and certifications from v2 (C3)

Every Pokémon checklist, finish evidence and finish certification file now
comes from the v2 seed or, under remote authority, the installed revision. The
five certifications (battle decks, deck-exclusive normals, Delta Reign,
McDonald's 2026, prize packs) join the `finish-evidence` shard. Checklist and
finish files travel as exact text. `legacy-finish-evidence.json` pins the
SHA-256 of specific checklist files, and a re-serialized copy silently dropped
those reviewed repairs: the first regression run showed 28 failures across
finish evidence, Delta Reign, McDonald's 2026 and collector-scope Browse.
`PokemonCatalogAssets` writes a revision's files once, keyed by manifest
SHA-256. In ReleaseLocal on the simulator, that one-time materialization took
0.90 s off the main thread on a revision's first launch. Later launches
resolve in about 10 ms. Matched ReleaseLocal cold launches show no regression:
the 12-launch median was 3,423 ms on main and 3,382 ms with this change. A revision that changes the
files installs for the next launch, so the registry and the files switch
together. The app no longer bundles `PokemonChecklistSnapshot/`, the v1
snapshot or the certification files. The seed keeps the signed v1 envelope as
the v1 baseline and rollback anchor. The ReleaseLocal app drops from 289,792 KB
to 270,628 KB (−6.6%). The repository copies stay as v1 publisher inputs until
activation. The revision 1 preflight was regenerated (unsigned manifest
`85a91ac5…`, anchor `b2009131…`, 22,112,985 shard bytes); parity is unchanged
at 32,428 printings. 1,653 app tests across the Pokémon, Browse, pricing,
scanner, collection and app-surface suites pass with 3 skipped, and 117 script
tests pass. Simulator evidence only; activation still waits for One Piece and
the device gate.

# 2026-12-08 — Pokémon v2 reader, bootstrap, seed and publication path (C3)

The app can now read Pokémon from the shared v2 channel. v2 stays off until
`POKEMON_CATALOG_V2_ROLLOUT_MODE` is set and a dedicated
`pokemon-production-v2-…` key is pinned. The bootstrap refuses the v1 key, and
it refuses remote authority without a signed seed. The build generates a 1.4 MB
compressed seed from the bundled signed v1 inputs (revision 26). In a
ReleaseLocal build that adds 1,444 KB to a 291,096 KB app, 0.50%. Shadow mode
validates hosted revisions after the v1 refresh and installs nothing. Remote
authority installs a newer release with its signed checklist snapshot. It
caches the installed release by manifest SHA-256, so launch does not decode
shards. Until checklist assets are read from the channel, it refuses any
revision that changes the checklist directory. `publish_catalog.py pokemon`,
the R2 publisher, cache purge, the Catalog v2 publication workflow and
`sign-and-pack.sh pokemon` now handle `pokemon/v2`. The revision 1 preflight
(unsigned manifest `e797ba33…`, anchor `98f55323…`) has parity at 32,428 →
32,428 printings. It is recorded in the
[production handoff](docs/plans/offline-catalog-production-handoff.md#pokémon-v2-revision-1).
After merging `main`, 656 app tests across the Pokémon, Browse, scanner, One
Piece v2 and app-surface suites pass with 2 skipped, including the eight
`PokemonCatalogV2Tests`. 104 script tests pass. Signing waits for the O4 key.
Simulator evidence only.
# 2026-12-08 — Yu-Gi-Oh! D2 legacy removal

The v1 Yu-Gi-Oh! coordinator, its delivery request and the v1/v2 shadow
pairing are gone; the app reads only the signed v2 catalog or the bundled
seed. The installed-v1 read, the original publication anchor, ancestor
checks, collection compatibility and the hosted rollback inputs stay. The
`yugioh/v1` price-scope path moves with the price workflow (D1/D5).
Simulator evidence: Debug build; 182 focused tests with 1 skipped and 1
failure. That failure, the Magnificent Maestros listing count, reproduces on
`main` and is tracked in [#159](https://github.com/Razorback2424/CardScanner/issues/159).

# 2026-12-08 — Magic D3 complete

After #154, the owner-approved completion removes Magic's `legacy-live` and
`remote-validation-only` modes, the v1 release store and update client, and
the in-app shadow parity ledger, comparisons and diagnostics field (−1,116
lines). Magic answers from the signed v2 catalog, or from bundled set metadata
when v2 is off. ProfileLocal ran 448 Magic, Browse, scanner, collection and
configuration tests with 4 skipped and 0 failures. Printing parity stays in
`catalog_parity.py magic`. Simulator evidence only.

# 2026-12-08 — Pokémon v2 sharder (C3 groundwork)

`scripts/pokemon_catalog_v2.py` shards the three bundled Pokémon v1 inputs into
the shared v2 layout and rebuilds them exactly. Those inputs are the signed
release, the snapshot its digests bind, and the checklist directory with finish
coverage, minimums, legacy evidence and reviewed lists. The result is 203 shards
(18.75 MB, largest 0.59 MB): one per provider set, plus metadata, finish evidence
and unassigned rarities. It covers 157 checklist sets and 32,428 printings, from
v1 revision 26. Marketplace mappings stay in app code and publisher inputs.
Seven focused tests pass. The reader, seed and publication follow, in the order
the C3 plan sets.

# 2026-12-08 — One Piece v2 production pin committed

The owner generated the dedicated One Piece v2 key. Its public pin
`one-piece-production-v2-2026-12-08-01` is in
`Config/OnePieceCatalogV2Production.xcconfig`. `ONE_PIECE_CATALOG_V2_ROLLOUT_MODE`
stays unset, so v1 remains authority. With this pin, the steps up to the
public-key export pass. They cover the bundled-release and unsigned-manifest
hashes, the anchor `b2c8f414…`, and parity at 7,031 → 7,031 printings. The
next step is owner-run signing with `scripts/sign-and-pack.sh one-piece`.

# 2026-12-08 — One Piece v2 revision 1 ready to sign

[#141](https://github.com/Razorback2424/CardScanner/pull/141) bundles the signed
revision 9 v1 seed as the v2 genesis baseline, adds the reader, bootstrap and
signing step, and documents key generation. Simulator evidence: 209 focused
tests passed, plus the fixed EB05 check. Storage peaks at 74.6 MB. In
ReleaseLocal the bundle grows 8.55% and the launch seed decode adds 370 ms.
Both exceed budget until v2 authority retires the v1 seed. The owner accepted
them for this transitional state and approved the merge. No app release ships
in this configuration. The implementation, activation and the eligible
removal of the legacy seed ship as one release group. The size and launch
requirements apply to that finished configuration, measured against the
original `main` baseline (268.6 MB, 732 ms seed load). Hosted v1 stays
compatible through its rollback window. The key, publication, activation and
device gate remain open.

# 2026-12-08 — Requirement ledger reconciled with GitHub

The completion ledger now matches `main` at `b21969d2`. Yu-Gi-Oh! Track B
is marked complete. One Piece stays Partial: its v2 genesis work, including
the rev 9 seed refresh, is in [#141](https://github.com/Razorback2424/CardScanner/pull/141).
Pokémon stays Partial at inventory. The Stage 5 publication and removal rows
are Partial. A single C3 Pokémon section replaces the preparation text from
[#140](https://github.com/Razorback2424/CardScanner/pull/140). The ledger also
records the Yu-Gi-Oh! D2 inventory and the Magic D3 status in
[#154](https://github.com/Razorback2424/CardScanner/pull/154). The key and
delivery tables in `docs/catalog-delivery.md` now list the One Piece v2 and
Pokémon v2 rows.

# 2026-12-07 — Yu-Gi-Oh! Track B accepted

[#142](https://github.com/Razorback2424/CardScanner/pull/142) bundles the
exact reviewed revision 3 source and its signed hosted manifest. All 644
shards rebuilt against that manifest. Quote reconciliation and collection
compatibility passed. ProfileLocal ran 76 focused tests with zero failures
and one opt-in live-price skip. In ReleaseLocal the bundle grew 0.046% and
six measured launches per seed had median times of 4.970 s before and
4.863 s after. D2 remains a separate cleanup decision.

# 2026-12-07 — Lorcana revision 1 published and activated

The formal local dry run on `782ba5a6` matched the reviewed asset
`847051842` and pointer digest `2a415dfc…`. After owner approval,
publication uploaded the 20 shards, signed manifest and pointer.
Both hosts served the same signed revision and bundled ancestry anchor.
The pointer was served `no-cache` and the 21 immutable objects passed
size, hash and cache checks on both hosts. Thaw restored all five
workflows and deployment environments. The owner separately approved
activation and waived Lorcana's device gate. [#151](https://github.com/Razorback2424/CardScanner/pull/151)
merged after all ten focused ProfileLocal tests and four configuration
checks passed.

# 2026-12-07 — Local publication of Yu-Gi-Oh! revision 3 and the One Piece revision 9 backup

GitHub refused to cancel or delete two queued runs, so `scripts/publish_catalog_locally.sh freeze`
left the five production environments with a branch rule no ref can match and disabled the
production-writing workflows. Dry runs from the publication commit reproduced the reviewed
receipts byte for byte. Yu-Gi-Oh! revision 3 (pointer `adc68c2c…`, parent revision 2) is live on
both hosts. All 644 shards and the manifest hash-check, and the pointer is served `no-cache`. The
One Piece revision 9 R2 objects were unchanged. Firebase now serves revision 9 (`5fe6bcd0…`) and
its price scope.

The local readiness check could not read Cloud Monitoring: the Keychain Firebase account lacks
`roles/monitoring.viewer`. The scheduled readiness workflow, dispatched afterwards in strict mode
(run `47938217819`), reported READY. `thaw` restored every environment and workflow to its
recorded state. The two queued runs cannot regress production: the publisher moves a pointer
only from its predecessor or to itself.

# 2026-12-07 — Catalog production handoff

[#147](https://github.com/Razorback2424/CardScanner/pull/147) retired the old
Yu-Gi-Oh! workflow. [#139](https://github.com/Razorback2424/CardScanner/pull/139)
merged the Lorcana implementation with activation disabled. The 20-shard
unsigned Lorcana revision 1 matched the bundled catalog, and the Swift
publisher signed and verified it in a test-key rehearsal. The production
pin is still empty.

Revision 2's quote retention matched by printing, edition and evidence
kind, so 149 listing-only replacements never matched their old market
quotes. A separately reviewed record occupied the one remaining edition
slot. The complete-set regression covers missing and changed slots as
well as new quotes. The signed revision 1 and 2 trees and unsigned revision
3 tree contain 58,567, 58,417 and 58,566 non-null quotes respectively.
Exactly 149 observations changed between revisions 2 and 3. All 149 match
revision 1 in full, and Unlimited Inaba White Rabbit is the sole approved
exception. #142 moves directly to verified revision 3.

One Piece signing run `47878028147` passed. The independently verified
revision 9 envelope passed local publication staging and round-trips through
the existing 67-shard C2 builder. Production publication awaits approval.
See the [owner handoff](docs/plans/offline-catalog-production-handoff.md)
for the exact signing and publication inputs.

# 2026-12-07 — One Piece revision 9 signed publication preflight

Signing run `47878028147` succeeded. The production pin, reviewed payload,
recomputed verification manifest and transition from the revision 8
served by both hosts all matched. The signed envelope is 49.55 MiB and
its payload is 37.16 MiB. Local staging generated the one-piece/v1 market
scope and R2 metadata. The existing C2 builder round-tripped the signed
release exactly through 67 shards. Production publication awaits approval.

# 2026-12-07 — Lorcana C1 Release verification

The packaged Lorcana v2 seed passed full parity for 19 sets and 3,576
printings. ProfileLocal Release simulator bundle growth was 0.735%.
The first content-view initialization comparison showed a slower C1
median, which did not reproduce in the reverse-order repeat. The
focused Swift run counted 257 tests, zero failures and seven skips.
See the [C1 acceptance evidence](docs/plans/offline-catalog-delivery-completion.md#c1--lorcana-status-2026-12-07).

# 2026-12-07 — Track C1: Lorcana seed refresh, single decode, shared publication and measurements (PR #139, not merged)

The bundled Lorcana seed can now be an approved signed hosted revision. A committed `hosted-manifest.json` is bundled only if the committed seed rebuilds it exactly. The app pins it, treats its revision as the baseline, and keeps ancestry reachable from both the generated and the refreshed seed. Remote authority now prewarms and decodes only the v2 seed. Lorcana joins #138's `publish_catalog.py` and `catalog-publication.yml`; there is no new workflow. Simulator measurements:
- Cold launch with v2 off: median 5,806 ms, against 6,585 ms before C1 (within the run-to-run spread).
- Seed decode: 1.3 s, no slower than the plain catalog's 1.4 s.
- Storage peak during an update: 29.1 MB.

The O4 key, revision 1 and activation (owner approval and the O2 device gate) remain. The O6 data-use questions stay open until public release. No device evidence.

# 2026-12-07 — Track C1: Lorcana on the v2 channel (steps 1–6, not merged)

Branch `claude/lorcana-v2-channel-0bc4b1` from `main` at `5af87923`. It adds the Lorcana v2 builder `scripts/lorcana_catalog_v2.py`, a generated bundled v2 seed (+0.25% app size, simulator Debug), and the `LorcanaCatalogV2` reader, coordinator and bootstrap. It also adds an empty production pin slot that refuses production use (O4). The plain bundled catalog stays the authority, and v2 is off in every configuration. Parity reports no printing, mapping or finish change across 3,576 printings. `CollectionPrintingBaselineTests` passes from both seeds, and `LorcanaCatalogV2Tests` covers the collection upgrade and the failure drills. The O6 review found that no Lorcana source grants redistribution of derived shards. Signing, publication and activation remain; see the [C1 status](docs/plans/offline-catalog-delivery-completion.md#c1--lorcana-status-2026-12-07). No device evidence.

# 2026-12-07 — Yu-Gi-Oh! revision 2 readback and price audit

The shared workflow published the approved revision 2. Both R2 hostnames
matched the signed pointer and manifest. The Swift verifier accepted the
production signatures and both trusted anchor checks. Revision 2 adds 103
printings and preserves the identities of all 47,956 prior printings. The
signed-catalog comparison found 150 missing prior market quotes and no added
quotes. The bundled seed and D2 remain pending. See the
[readback](docs/plans/yugioh-v2-first-publication.md#revision-2-publication-and-readback-2026-12-07).

The [local-first rule](https://github.com/Razorback2424/CardScanner/pull/144)
merged after readback. The signed revision 8 One Piece live envelope matched
the reviewed revision 9 candidate's predecessor. [PR #146](https://github.com/Razorback2424/CardScanner/pull/146)
merged after its One Piece and market checks passed. The cancelled Pokémon
job was reproduced at `24c12e34`: 94 package tests, zero failures, one skip,
plus the Release publisher build, hosting configuration and recorded fixture
validation. [Signing run 47878028147](https://github.com/Razorback2424/CardScanner/actions/runs/47878028147)
passed both validation jobs and reached the required reviewer gate.
All publication jobs were skipped.

The revision 2 seed PR passed the Release simulator bundle budget at
0.046% growth. Median startup to content-view initialization was 3,428 ms,
compared with 3,490 ms on the baseline. The offline-ingestion regression
passed after updating the assertions for the reviewed catalog additions.

# 2026-12-07 — Yu-Gi-Oh! v2 review fixes before the revision 2 rehearsal

Addressed the review findings on #131, #133 and #134; see the [publication plan](docs/plans/yugioh-v2-first-publication.md#rollback-beyond-revision-1).
- Revision 1's v1 anchor is pinned in `publisher/yugioh/v2-publication-anchor.json`. The builder, the R2 publisher and the publication workflow verify every candidate against it, separately from the refreshable `catalog.json`. A script test signs revision 1, revision 2, a seed refresh and revision 3 with the real Swift publisher.
- The rollback check counts graded cards by their underlying printing. A row it cannot verify makes the revert unsafe.
- Python's transition check now matches Swift's for unchanged generations and reviewed same-snapshot corrections. Both run `TestFixtures/YuGiOhDelivery/transition-cases.json`.
- The seed build phase reruns when `hosted-manifest.json` is added, changed or removed.
- Only authority channels skip downloading the release their seed bundles; shadow validation still downloads and checks it.

# 2026-12-07 — One Piece stamped-finish upgrade

The event-stamp reconciler gained a reviewed upgrade path: a stamped printing an earlier run added as known-unpriced is verified as Normal once its marketplace group lists one Normal lane and the card passes every card-level check again. Replayed against the retained TCGCSV build `2026-12-02T20:05:44+0000`, it verified the 75 OP-18 4th Anniversary gold-stamped singles and Shave (`OP07-094`). `catalog_parity.py one-piece` shows only those 76 printings changed. The [revision 8 candidate](publisher/one-piece/production/revision-8/README.md) is 37.16 MiB of 40 MiB and still unsigned, with 2 ledger rows left (Sleeptids `OP18-093`). Certification is unchanged at 2,682 of 2,969 cards. One Piece Python tests pass; nothing was run on a device.

# 2026-12-06 — Magic v2 revision 1 published and verified on R2

[Magic genesis run 47711221273](https://github.com/Razorback2424/CardScanner/actions/runs/47711221273)
completed after the protected owner approval on `main` at `a388f478`.
It verified all 980 immutable objects and the pointer at R2 and passed
the production canonical cache check. Independent canonical and nonce
pointer checks, signed manifest readback and one sampled shard matched the
original artifact on both R2 hostnames. The production app remains
in `legacy-live`. [Stage 4 evidence](docs/plans/offline-catalog-delivery-stage-4.md).

# 2026-12-06 — Merged Magic v2 publication and queued the protected genesis

[PR #125](https://github.com/Razorback2424/CardScanner/pull/125) merged to
`main` at `a388f478` with nine passing CI jobs. Verified the existing
`magic-catalog-production` reviewer gate, including disabled administrator
bypass and its `main` restriction. Both R2 hosts returned 404 for the Magic
v2 pointer before dispatch. Enabled the existing workflow toggle and queued
[genesis run 47711221273](https://github.com/Razorback2424/CardScanner/actions/runs/47711221273).
Its validation passed and the protected job is waiting for owner review.
The production app stays on `legacy-live`.

# 2026-12-06 — Magic v2 publication PR passed CI

[PR #125](https://github.com/Razorback2424/CardScanner/pull/125) is
open and mergeable at `38b75a79`. All nine jobs that ran passed, including
the Release pin check and a successful retry of the iOS regression suite.
The signed seed matches the original bytes. The workflow remains pending
merge and protected publication.

# 2026-12-06 — Prepared the established Magic workflow on main

The owner skipped the remaining manual device checks for the current
single-user stage. Ported the existing Magic workflow, signed genesis seed
and required publisher changes to the local `codex/magic-v2-publication`
worktree at `.worktrees/magic-v2-publication`, based on `cf0174f9`.
The signed genesis reproduced the existing release metadata byte for byte.
Twelve focused Python suites, 21 MagicCatalogCore tests and static hosting
policy passed. Live Magic pointers still returned 404 and both existing
Magic signing environments listed the required secret names. Magic app
configuration stays on `legacy-live`. The worktree is local and publication
remains behind the protected workflow.
[Stage 4 plan](docs/plans/offline-catalog-delivery-stage-4.md).

# 2026-12-06 — Confirmed the collection opens offline after Yu-Gi-Oh! activation

The owner's post-activation screenshot shows a populated Collection screen
in Airplane Mode, with cached artwork, finishes and saved prices.
[Device evidence](docs/plans/yugioh-v2-first-publication.md).

# 2026-12-06 — Verified Yu-Gi-Oh! v2 revision 1 activation on iPhone

After reconnecting, the in-place `ReleaseLocal` iPhone build finished all
643 shards and acknowledged revision 1 at 1:16:40 p.m. Mountain time. The
on-device receipt matched the live signed pointer's key ID, signature and
manifest digest. The v2 catalog directory held 36,319,061 bytes. Offline
relaunch, ownership and price continuity and the Stage 3 physical
stability workload remain open. [Device evidence](docs/plans/yugioh-v2-first-publication.md).

# 2026-12-06 — Yu-Gi-Oh! offline card detail observed on iPhone

The owner's Airplane Mode screenshot showed the S-Force Signify detail
for `CORI-EN020`, Common, with the saved $0.10 price, an artwork placeholder
and the offline history message. A read-only device listing confirmed no
v2 activation acknowledgement at this checkpoint. Portfolio and owned
edition and quantity still need verification, followed by reconnect and
persisted activation. [Device evidence](docs/plans/yugioh-v2-first-publication.md).

# 2026-12-06 — Yu-Gi-Oh! v2 revision 1 live and iPhone upgraded in place

[Dry run 47692663922](https://github.com/Razorback2424/CardScanner/actions/runs/47692663922)
and [publication 47693311360](https://github.com/Razorback2424/CardScanner/actions/runs/47693311360)
passed on `main` at `cf0174f9`. Independent canonical and cache-bypassed
readbacks at both R2 hostnames matched the signed pointer. The existing
ScanStash development app on the iPhone 15 Pro Max was backed up and
upgraded under its original ID with a staging-enabled `ReleaseLocal` build
from integration base `1bcfe714` (dirty checkout). The installer checksummed
the backup and prepared the restore set. After installation, all 12
collection SQLite files still matched the backup and the app had no
activation acknowledgement. First launch remains pending for the offline
drill. All 16 installer tests and 11 Magic workflow tests passed. Magic's
already-signed genesis independently verified again. Its live workflow
dispatch awaits the Stage 3 device gate and integration on `main`.
[Device and publication evidence](docs/plans/yugioh-v2-first-publication.md).

# 2026-12-06 — Prepared permanent Yu-Gi-Oh! v2 publication workflow

Added a manual GitHub Actions workflow that reuses the shared
`r2-catalog-production` environment and R2 lock. A dry run checks the live
predecessor without uploading. Publish requires a separate dispatch with
the successful dry-run ID and reviewed pointer digest. The verified
revision 1 ZIP was staged as GitHub draft release asset `841737706`.
The 46 R2 tests passed, and a mocked approval check covered six acceptance
and rejection cases. The workflow awaits merge to `main` before any live
dry run. See the [GitHub publication procedure](docs/plans/yugioh-v2-first-publication.md#publish-through-github-actions).

# 2026-12-06 — Confirmed shared R2 target and prepared the Magic genesis

The owner confirmed and accepted first publication to the shared
`scanstash-catalog-prod` bucket. Checked the deployed GitHub workflows and
confirmed they have no signed Yu-Gi-Oh! v2 dispatch and no deployed Magic
genesis dispatch. The Mac's default AWS profile reported an expired
session. The revised [Yu-Gi-Oh! handoff](docs/plans/yugioh-v2-first-publication.md)
provides the authenticated dry-run, upload and readback commands for the
existing bucket. The paired iPhone refused to install the separate
acceptance app because its three free developer-profile slots were in use.
Production app rollout stays off. Independently verified the signed Magic
genesis, packed seed, shard content and R2 plan for 980 immutable objects
and one pointer. Neither namespace was uploaded.

# 2026-12-06 — Independently verified signed Yu-Gi-Oh! v2 revision 1

Verified the owner-signed pointer and manifest against the production pin
and exact retained v1 seed. The signed manifest matches the reviewed
unsigned payload. Fresh R2 metadata matched the owner's metadata byte for
byte, and the local publisher plan contains 644 immutable objects and one
pointer in `yugioh/v2`. Canonical and nonce requests returned 404 on staging,
production and Firebase rollback. Cloudflare account access is required to
establish the bucket mapping before a live staging dry run or publication.
The separate `ReleaseLocal` acceptance app built with an Apple development
signature and a profile covering the paired iPhone 15 Pro Max. The built
app's staging URL, public pin, and embedded seed were verified. The
physical acceptance run remains pending.
See the [revision 1 handoff](docs/plans/yugioh-v2-first-publication.md).

# 2026-12-06 — Yu-Gi-Oh! v2 revision 1 prepared for owner signing

Configured the dedicated Yu-Gi-Oh! verification pin and built the unsigned
approved-format revision 1 against the exact retained v1 seed at working
tree base `1bcfe714`. The 643 shards passed strict verification, parity for
687 sets and 47,956 printings, and app release size preflight. The publisher,
sharding, preflight and R2 publisher suites passed 68 tests. The app's Swift
wire verifier accepted the unsigned manifest and seed anchor. An unsigned
generic iOS `ReleaseLocal` build passed with a separate staging app ID, the
staging origin and the same embedded seed anchor and shard descriptors.
The `Release` build settings resolve the pin with Yu-Gi-Oh! rollout off. The staging,
production and Firebase rollback v2 pointers all returned 404 on canonical
and nonce requests. Authenticated bucket isolation, owner signing, staging
publication and physical acceptance remain open. See the
[revision 1 handoff](docs/plans/yugioh-v2-first-publication.md).

# 2026-12-02 — One Piece OP-18 certification pass

On a fresh complete TCGCSV capture (build `2026-12-02T20:05:44+0000`) and Bandai capture, the retail replay verified 38 of the 40 OP-18 presentations that the pricing step left as Browse discoveries. A new reviewed title rule covers "(Alternate Art) (Gold)" and "(Holy Knights of God Super-Alt Art)", and each pairing was photo-reviewed. The coverage certifier then certified 118 of 119 OP-18 cards (92 before) and 2,682 of 2,969 cards overall, with none lost and no existing printing, finish or mapping changed. The replacement [revision 8 candidate](publisher/one-piece/production/revision-8/README.md) is 37.07 MiB of 40 MiB and is not signed. Still open: Sleeptids `OP18-093` (three Rare artworks with no catalog convention) and the 75 stamped release-event singles (provisional, now with Normal lanes). One Piece Python tests pass; nothing was run on a device.

# 2026-12-06 — Offline catalog delivery completion plan

Reconciled the approved plan, owner decisions, `main`, open PRs #96–#129 and live evidence into the [completion plan](docs/plans/offline-catalog-delivery-completion.md). It classifies each remaining requirement and sets the sequence:
- Track A: activation, #127–#129.
- Track B: Yu-Gi-Oh! recovery tooling, before legacy removal.
- Track C: Stage 3.8 Lorcana and One Piece, then 3.9 Pokémon.
- Track D: Stage 5 publish tool, legacy removal, Firebase Hosting retirement no earlier than 2027-01-05, and `docs/catalog-delivery.md`.

The #127 ios-catalog failure was the ported D9 hold table skipping ten reviewed Magic direct-product proofs, not a baseline failure. The fix is `4f97b619`.

# 2026-12-06 — Stage 2–4 cutover reconciliation against `main`

Compared `main` at `27d3b53e` (after #126) with the reviewed integration branch and the live hostname. Stage 2 is live: `catalog.scan-stash.com` answers through Cloudflare for the v2 price feed and both v2 catalog pointers, which exist only on R2. Yu-Gi-Oh! and Magic v2 revision 1 are published. Production still runs neither channel.

Branch `codex/stage-cutover-readiness` ports what did not reach `main`:

- Magic's D9 vendor skip list, the PR 4.2 ledger and its tools, daily automatic refresh, and batch outage reporting.
- The Yu-Gi-Oh! authority-cutover collection drill.
- The `Info.plist` keys without which no build could turn on Yu-Gi-Oh! v2. Production defaults stay off for both games, and the Release gate and a new static test check every activation setting.

Owner items: per-game activation approval. The owner's P5 assessment and the Yu-Gi-Oh! rollback strategy beyond revision 1 are recorded; redistribution of processed catalog files remains an open question for Scryfall. The [Stage 4 plan](docs/plans/offline-catalog-delivery-stage-4.md#cutover-reconciliation-against-main-2026-12-06) records the table, the activation change, rollback, and Stage 5 entry.

# 2026-11-30 — Stage 3 memory acceptance revised by owner

The hard <400 MB populated peak gate is retired; it remains an aspirational metric. The [current physical-device acceptance protocol](docs/plans/offline-catalog-delivery-plan.md#stage-3-physical-device-acceptance-owner-decision-november-30) defines a fixed ten-loop workload, settled memory-growth tolerances, minimum-device coverage, termination/pressure checks, responsiveness and offline pending-update drill. Existing storage, bundle, identity, parity, offline and cutover gates remain. Original H′ matched G peak ~487 → 426 MB; cross-batch comparisons are approximate. H′ concurrency fixes `feda2d8c` approved for integration, I `1049b134` and #107 to be combined and verified. No physical-device evidence or merge approval yet; do not restructure catalogs solely to reach 400 MB. Track the earlier intermittent via CI and existing diagnostics.

# 2026-11-29 — Stage 3.6 One Piece active generation H′

H′ `20528a27` is pushed to [draft #106](https://github.com/Razorback2424/CardScanner/pull/106). It moves the One Piece static generation switch into collection acceptance itself: price withdrawal and collection authority install first, then, under the same ownership lock, the static adapters and every activation stream subscriber are notified. Superseded storage sessions can no longer publish a generation.

- Tests: the corrected failed-acceptance fixtures prove the save fault ran. Broad set 326 executed, 0 failures, 2 skipped. Repetitions: 369 of 370 passed. The single concurrent-readers failure did not reproduce and remains an open intermittent.
- Matched simulator benchmark against G: at final Portfolio, retained heap is 373.0 MB against 435.8 MB, and lifetime peak about 426 MB against about 487 MB. One One Piece generation is resident instead of two. Cold launch (6.83 s against 6.78 s) and storage are unchanged.
- Still open: the populated lifetime peak is above the 400 MB gate, and nothing is physical-device validated. Nothing is merged.

# 2026-11-29 — Stage 3.6 One Piece active generation candidate H

Original H [draft #106](https://github.com/Razorback2424/CardScanner/pull/106) at `ab2c9f8f` reportedly reduces final Portfolio retained heap from G's 435.8 MB to 373.0 MB and lifetime peak to approximately 427–429 MB. Seven new tests passed ten repetitions; broad original H set 322 executed, zero failures, two live checks skipped. Cold launch inconclusive; one preserved harness failure did not crash the app. H′ corrects acceptance publication and storage-session binding locally but is uncommitted and has three failing new tests. The [delivery plan](docs/plans/offline-catalog-delivery-plan.md#november-29-one-piece-active-generation-candidate-h-and-h-follow-up) records evidence and remaining gates. No raw traces or H′ code inspected via GitHub; no physical-device data. The <400 MB gate remains unmet.

# 2026-11-29 — Stage 3.6 One Piece envelope identity and Yu-Gi-Oh! image URL candidates

Three draft candidates were measured on the simulator against benchmark baseline D:

- [#98](https://github.com/Razorback2424/CardScanner/pull/98): the One Piece store keeps a compact verified envelope identity.
- [#99](https://github.com/Razorback2424/CardScanner/pull/99): the identity reuses the verified payload fingerprint.
- [#103](https://github.com/Razorback2424/CardScanner/pull/103): Yu-Gi-Oh! printings derive their image URLs on access.

E and F lower the lifetime peak by 68–84 MB against D, and G lowers it a further 30.6 MB against F. The retained heap at final Portfolio goes 546.7 (D) → 467.4 (E and F) → 435.8 MB (G). Simulator footprint showed two host-dependent modes about 95 MB apart, with identical retained heaps. No cold-launch regression was established. The best observed peak is 423.4 MB, so the `< 400 MB` gate is still not met. Physical-device measurements are still open. The [delivery plan](docs/plans/offline-catalog-delivery-plan.md#november-29-one-piece-envelope-identity-image-urls-and-measurement-modes) records the evidence.

# 2026-11-29 — Stage 3.6 corrected full-session memory comparison

The [delivery plan](docs/plans/offline-catalog-delivery-plan.md#november-29-corrected-full-session-memory-comparison) records the owner/local-agent corrected A/D comparison: four normal simulator runs and both Instruments runs passed the full workload. Mean peak 657.15 → 599.15 MB; final current 639.95 → 581.8 MB. One Piece is the largest attributed heap owner (~302 MB), including ~127 MB envelope representations; attribution is approximate and recorder-inflated. The GitHub connector reviewed ownership source but did not rerun or inspect raw local evidence. The 400 MB gate, first offline launch, cold-launch regression acceptance, peak update storage and physical-device confirmation remain open.

# 2026-11-29 — Stage 3.6 partial-flow memory comparison

The [delivery plan](docs/plans/offline-catalog-delivery-plan.md#november-29-four-variant-memory-comparison-partial-browse-flow) records the owner/local-agent four-variant simulator comparison of #95, #96 and #97. The reported combined mean peak is 576.5 MB versus 636.7 MB for #95 (−60.2 MB, −9.5%). All eight UI tests completed the measured Browse segment but failed at the later Portfolio navigation step; full game-switch and physical-device measurements are still open. The GitHub connector recorded the evidence without rerunning the benchmark or inspecting local raw logs. The 400 MB exit gate remains unmet.

# 2026-11-28 — Stage 3.6 Yu-Gi-Oh bundled seed baseline

Stage 3.6 started locally from PR #93 head `51f3658d`. The app now packages a verified v2 Yu-Gi-Oh seed and indexes printings one shard at a time. Offline parity passed across 687 sets and 47,956 printings. Paired `ReleaseLocal` simulator builds measured 0.80% app bundle growth. The matching Yu-Gi-Oh Browse workload measured 638.4 MB peak on v1 and 643.8 MB on v2. The [delivery plan](docs/plans/offline-catalog-delivery-plan.md#pr-36-baseline-and-candidate) records the launch, storage, and verification evidence.

# 2026-11-28 — Stage 2 acceptance matrix, live v2 client parity, roll-forward rehearsals, and 7-day ledger

Completed all remaining non-manual Stage 2 acceptance activities on `main`
(`b713cbde` after merging PR #83 and PR #84):

- **Non-destructive roll-forward rehearsals & One Piece CLI fix (`PR #84`):**
  Verified live [`scripts/catalog_roll_forward.py`](scripts/catalog_roll_forward.py)
  against hosted signed revisions on `https://catalog-staging.scan-stash.com`.
  Pokémon (`rev 26 → rev 25 → candidate rev 27`) passed real pinned-key Swift
  verification (`pokemon-catalog-publisher verify-release`), parity, and size
  preflight (`16.21%`). Live One Piece rehearsal (`rev 7 / rev 6`) caught a
  positional-argument invocation bug calling `scripts/one_piece_pinned_keys.py`,
  fixed and merged in PR #84 (`test_catalog_roll_forward` +
  `test_one_piece_pinned_keys`: `10/10` passed); re-running live confirmed both
  signed envelopes pass `verify-hosted-release` before One Piece's intentional
  fail-closed permanent-identity guardrail blocks rev `6` (`2,610` new permanent
  UUIDs in rev `7`).
- **4-endpoint `ios-release-gate.yml` `Release` matrix + local `full-app-tests` triage:**
  All four `Release` configurations and compiled `Info.plist` checks passed on
  `main`: `production-v1` ([`46161724298`](https://github.com/Razorback2424/CardScanner/actions/runs/46161724298),
  `30m42s`, also verifying `production-v2` override), `staging-v2`
  ([`46168382414`](https://github.com/Razorback2424/CardScanner/actions/runs/46168382414),
  `25m26s`), `firebase-rollback-v2` ([`46171098270`](https://github.com/Razorback2424/CardScanner/actions/runs/46171098270),
  `28m37s`), and `production-v2` ([`46174627673`](https://github.com/Razorback2424/CardScanner/actions/runs/46174627673),
  `22m18s`, zero staging/Firebase leakage). Shared `full-app-tests` (`46161724298`)
  **FAILED** (`3,691` passed, `11` failed, zero Stage 2 regressions; remains
  unresolved); checked all 11 individually under CI's exact
  `-scheme TradingCardScanner -configuration Debug` (`1` shipping-path `LR03`
  failure and `5` non-shipping `#if DEBUG` centering/research pilot failures
  reproduced locally; `4` passed locally with `0` failures; `1` hit
  existing `XCTSkip` in `CollectorToolsTests.swift:420`). Full release
  readiness remains held until `full-app-tests` / `LR03` and owner
  prerequisites close.
- **iOS 27.0 simulator live v2 parity (R2 vs. Firebase):** Ran
  `TradingCardScanner-ProfileLocal` across all 4 live game acceptance tests
  plus `testV2ManifestMatchesPythonGeneratedParityFixture` against both
  `https://catalog-staging.scan-stash.com/market-prices/v2` and
  `https://scanstash-catalog-prod.web.app/market-prices/v2` (`5/5` passed, `0`
  failed, `0` skipped on each origin, persisting identical v2 marker build
  `85cae384...59bb`, `1,386` files, identical live quotes).
- **Automated 7-day ledger, daily CI monitor & DNS reconciliation:** Hardened
  [`scripts/stage2_parallel_ledger.py`](scripts/stage2_parallel_ledger.py)
  (requiring actual job/step proof and downloaded readiness/cache artifacts)
  and [`docs/plans/stage2-parallel-validation-ledger.md`](docs/plans/stage2-parallel-validation-ledger.md)
  anchored at `2026-11-28T15:38:07Z` → target `2026-12-05T15:38:07Z`, with a
  daily scheduled monitor in
  [`.github/workflows/r2-rollback-readiness.yml`](.github/workflows/r2-rollback-readiness.yml).
  Verified `scan-stash.com` NS already moved to Cloudflare
  (`jillian.ns.cloudflare.com`, `yisroel.ns.cloudflare.com`) and Setup API token
  already deleted; confirmed no unapproved catalog candidate exists for
  automatic catalog publish (`pokemon` `46160541844` `authority`, `magic`
  `46161873784` `newSet`). Updated the
  [v2 client & release checklist](docs/plans/r2-price-v2-client.md),
  [rollback readiness runbook](docs/plans/r2-rollback-readiness.md), and
  [cache verification runbook](docs/plans/r2-cache-verification.md) with the
  remaining owner-only checklist.

# 2026-11-28 — Live Cloudflare staging cache verification and enforcement activation

Completed Stage 2, Step 5 live Cloudflare staging cache verification on `main`
(`c9343034`) after merging PR #82 and applying the four staging Cache Rules to
`catalog-staging.scan-stash.com`.

- Workflow run:
  [`r2-cache-verification.yml` run `46155407293`](https://github.com/Razorback2424/CardScanner/actions/runs/46155407293)
  (artifact `r2-staging-cache-verification-46155407293-1` →
  `r2-cache-live-report.json`, checked `2026-11-28T14:35:26+00:00`).
- Verified deployed ruleset inspection (`matchedRuleCount = 4`,
  `totalEnabledZoneRules = 4` matching
  [`Config/Cloudflare/catalog-cache-rules.json`](Config/Cloudflare/catalog-cache-rules.json)),
  edge caching (`MISS` → `HIT` / `HIT`) across immutable catalog releases, v2
  price build artifacts (including extensionless `tcgplayer/2/1110/prices`), and
  `verified-builds/*.json`, edge bypass (`DYNAMIC`) + `304` `If-None-Match`
  conditional revalidation across mutable pointers, scopes, and markers, edge
  bypass with origin `public,max-age=300` headers on legacy v1 pricing paths,
  and missing-object negative-cache prevention (`404` `BYPASS` pre-upload,
  immediate `200` `MISS` post-upload, and `cleanedUp = true`).
- Enabled `CLOUDFLARE_CACHE_ENFORCE = true` in GitHub Environment
  `r2-catalog-production` and confirmed readback after all live checks passed.
- Executed the first qualifying live R2-first price publication under
  `CLOUDFLARE_CACHE_ENFORCE = true`
  ([`yugioh-catalog.yml` run `46158438489`](https://github.com/Razorback2424/CardScanner/actions/runs/46158438489)
  on `c9343034`): confirmed `origin_verified = true` (2,771 R2 objects),
  targeted Cloudflare purge + canonical `DYNAMIC` readback (`cache_verified =
  passed`), unchanged 4-game coverage (68,252 priced lanes across 53,664
  products / 691 groups), Firebase backup finalization, byte-identical active
  `v2/latest.json`, `v1/index.json`, and `v1/last-updated.txt` across R2 and
  Firebase, and 3 preserved historical builds in `history.json`. Strict
  live rollback readiness
  ([`r2-rollback-readiness.yml` run `46160858877`](https://github.com/Razorback2424/CardScanner/actions/runs/46160858877))
  subsequently reported `READY` under `quota_mode = strict` (certs 58.3 d /
  78.37 d, storage headroom 88.12%, bandwidth headroom 98.24% 24h / 89.01% 30d).
- Inspected the PR #82 `Catalog coverage regressions` failure on `main`-adjacent
  docs/config branch ([`46115552364`](https://github.com/Razorback2424/CardScanner/actions/runs/46115552364)):
  both failure lines reported
  `CenteringNativePrecisionTests.testPrecisionEditingContextReplacementKeepsOldCallbacksOutOfNewField()`
  after a 3.0 s macOS Intel runner UIKit stall between `view.window-detached`
  (`1413 ms`) and `uikit.end` (`4413 ms`), which tripped the fixture's 4.4 s
  wait timeout (`fixture.timeout` at `5654 ms`) and left a delayed
  `commit.update-call` (`9361 ms`) during teardown (`log.lateEvents`). PR #82
  changed zero Swift files and `iOS Release build and full-suite validation`
  (`46115552270`) passed on the same commit; recorded as a likely runner timing
  flake without modifying centering code or test assertions.
- Recorded full evidence in the
  [Cloudflare cache verification ledger](docs/plans/r2-cache-verification.md)
  and [rollback readiness runbook](docs/plans/r2-rollback-readiness.md).
  Qualifying live approved catalog publication under cache enforcement,
  remaining Stage 2 recovery/roll-forward drills, client rollback rehearsal,
  seven-day parallel publishing, production v2 client activation, and
  production DNS cutover remain open.

# 2026-11-27 — Canonical catalog hostname and production v2 release preparation

Corrected Magic's production catalog origin from `scanstash-catalog-prod.web.app`
to the canonical hostname `https://catalog.scan-stash.com` in
[`Config/MagicCatalogProduction.xcconfig`](Config/MagicCatalogProduction.xcconfig)
and [`TradingCardScanner/Services/MagicCatalogUpdateClient.swift`](TradingCardScanner/Services/MagicCatalogUpdateClient.swift)
while preserving `MAGIC_CATALOG_ROLLOUT_MODE = legacy-live` and existing key pins
(plus replacing the local-review stub origin in
`TradingCardScanner/Services/OnePieceCatalogBootstrap.swift`). Kept production
pricing on `v1` by default (`https://catalog.scan-stash.com/market-prices/v1`),
documented the exact one-line `v2` activation change and all four verification
configurations in [`docs/plans/r2-price-v2-client.md`](docs/plans/r2-price-v2-client.md),
and extended [`.github/workflows/ios-release-gate.yml`](.github/workflows/ios-release-gate.yml)
to verify compiled `Release` `Info.plist` settings, reject accidental staging or
Firebase hosts in production-designated builds, and verify the explicit `v2`
build-setting override.

Evidence on `stage2/production-v2-readiness` (based on `bf79d2d8`, Xcode 27.2,
DerivedData and `.xcresult` bundles on `/Volumes/T7`):
- `Release` simulator build compiled cleanly and `plutil` verified every compiled
  `Info.plist` key (`POKEMON_CATALOG_BASE_URL`, `ONE_PIECE_CATALOG_BASE_URL`, and
  `MAGIC_CATALOG_BASE_URL` all expand to `https://catalog.scan-stash.com`;
  `MAGIC_CATALOG_ROLLOUT_MODE = legacy-live`; `TCGCSV_PRICE_BASE_URL` defaults to
  `v1`; `NO_CLOUDKIT` preserved; and explicit `production-v2`, `staging-v2`, and
  `firebase-rollback-v2` build-setting overrides expand cleanly).
- Focused `TradingCardScanner-ProfileLocal` run across 15 pricing, catalog,
  config, and collection-identity classes on an iOS 27.0 iPhone 17 Pro simulator
  (`pr78-focused-20261127.xcresult` + `PokemonTCGCSVPriceTests` rerun
  `pr78-pricing-rerun-20261127.xcresult`): **505 passed, 0 failed, 9 opt-in
  skips** (live-feed receipt tests across Pokémon, One Piece, Lorcana, and
  Yu-Gi-Oh!, plus 3 retained-expansion Lorcana tests). Added focused regressions
  for Magic canonical origin enforcement, v1-to-v2 offline upgrade and build-ID
  retention, relaunch persistence of the v2 no-downgrade boundary, older build
  rejection, and four-game v1 vs v2 price parity.
- Python parity, preflight, workflow, and rollback-readiness checks passed
  (39/39), and `ios-release-gate.yml` YAML and Markdown link checks passed.
- Live infrastructure, direct Firebase rollback client rehearsal, full
  manually-dispatched `ios-release-gate.yml` suite, physical-device verification,
  and the seven-day parallel-hosting gate remain open before switching production
  to `v2` or moving DNS.

# 2026-11-27 — Continuous rollback readiness, content roll-forward, and recovery rehearsals

Added continuous Firebase rollback readiness verification and explicit `READY`
/ `NOT READY` reporting in `scripts/rollback_readiness.py`, covering live
catalog/scope/price parity against R2, Firebase origin and SNI custom-domain
(`catalog.scan-stash.com`) HTTPS certificate validity and expiry headroom, and
Firebase Hosting storage and bandwidth headroom (staged site plus Firebase
Hosting REST API and Cloud Monitoring metrics without false-green reporting).
Wired rollback readiness reporting and artifact uploads into all four
independent Firebase backup jobs (`pokemon-catalog.yml`,
`one-piece-catalog.yml`, `magic-catalog.yml`, `yugioh-catalog.yml`), added
signed monotonic content roll-forward preparation and a 6-phase offline
infrastructure failure/recovery rehearsal in `scripts/catalog_roll_forward.py`,
and added the read-only `.github/workflows/r2-rollback-readiness.yml` dispatch
workflow. See the [rollback readiness runbook](docs/plans/r2-rollback-readiness.md)
for IAM and open live acceptance gates. Production DNS and v1 client
configuration remain unchanged.

# 2026-11-27 — Cloudflare cache rules, targeted invalidation, and live verification

Defined the version-controlled Cloudflare Cache Rules specification in
[`Config/Cloudflare/catalog-cache-rules.json`](Config/Cloudflare/catalog-cache-rules.json)
(staging active, production cutover template inactive), added targeted
single-file Cloudflare purge and canonical client-visible readback
verification in `scripts/cloudflare_cache.py`, integrated them across all
R2-first catalog and pricing publishers without blocking independent
Firebase backup on post-activation cache-control-plane failures, and
extended `scripts/verify_pokemon_catalog_hosting_config.sh` +
`scripts/verify_hosting_cache.py` with static and live staging verification
(including authorized negative-cache probing and read-only ruleset
inspection). See the [cache verification runbook](docs/plans/r2-cache-verification.md)
for the open live staging acceptance gates. Production DNS and v1 client
configuration remain unchanged.

# 2026-11-27 — R2-first catalog publication

Converted Pokémon, One Piece, Magic, and the local One Piece fallback to
publish verified immutable catalog releases, price scopes, and active
pointers directly to Cloudflare R2 before running independent Firebase
backups from R2. Removed Firebase-originated catalog syncing from
`yugioh-catalog.yml`, coordinated catalog and price writes under the shared
R2 and Firebase locks, and added `sync-r2` backup catch-up so Firebase
recovers missed catalog revisions and price builds after outages. Offline
tests verified ordering, interrupted uploads, predecessor/monotonicity
checks, namespace isolation, Firebase backup catch-up, and five-game
catalog/pricing parity. Live acceptance requirements are recorded in the
[Stage 2 publishing plan](docs/plans/r2-price-v2-staging.md). Production
clients remain on v1.

# 2026-11-27 — R2-first price publication

Separated the primary R2 price job from Firebase catalog preparation and
backup. Local replay verified that primary publication succeeds without a
Firebase request, and that a later backup retains builds missed during a
Firebase outage. The R2 scope check resolved the two live staging catalog
scopes for 691 price groups. The [Stage 2 publishing plan](docs/plans/r2-price-v2-staging.md)
records the remaining live acceptance. Production clients use v1.

# 2026-11-27 — Firebase v2 price rollback compatibility

Added bootstrap inventory from R2, immutable price history preservation for
Firebase full-site deploys, and an active-pointer byte comparison before and
after R2 activation. Fixture replay verified that a subsequent catalog deploy
keeps earlier builds and refuses missing or corrupt history. The
[Stage 2 publishing plan](docs/plans/r2-price-v2-staging.md) records the
remaining live Firebase and client rollback gates. Production clients use v1.

# 2026-11-26 — Revision-bound publisher price scopes

Added compact One Piece and Yu-Gi-Oh! scope files generated from verified
catalogs. The price workflow reads those files and verifies both against the
restored catalog tree before deployment. Local replay confirmed 1.35 MB of
uncompressed scope input and rejected a prepared feed after an intervening
catalog approval. All 60 focused Python cases passed.

# 2026-11-26 — Catalog parity across retained game inputs

Expanded the parity command to all five games. The four repository-backed
inputs matched `cf59824f`; the retained Magic capture enumerated 108,232
English paper printings. The optional before-and-after mirror captures use
the publisher's integrity checks and report changes to priced product and
finish coverage. The [Stage 1 ledger](docs/plans/offline-catalog-delivery-stage-1.md#parity-and-release-gates)
records the input for each reader and the outstanding production gates.

# 2026-11-26 — Offline price reliability and Firebase restore caching

Verified dated mirror fallback, snapshot migration to Application Support,
withdrawal watermarks and signed Pokémon and Magic pointer validators. The
price publication job now reuses immutable catalog revisions and checks for
pointer changes before deployment. The final ProfileLocal results on the
review simulator were 797 passes and 11 skips across 808 distinct cases.
The focused Python selections passed all
82 cases. The [Stage 1 ledger](docs/plans/offline-catalog-delivery-stage-1.md)
records the simulator bundle sizes, complete Yu-Gi-Oh! seed comparison, HTTP 509
checks, and remaining release gates.

# 2026-11-24 — Production Hosting transfer

The [audit ledger](docs/audits/release-stability-ledger.md) records the
10.5 GB Hosting Usage total, repeated production downloads during successful
price publishes, and a bandwidth reduction for catalog and feed downloads.
The focused offline suites passed 44 cases. Both readers preserved exact
payload bytes in a compressed HTTP fixture. Firebase still returned HTTP
509 on both public domains with Cloud Billing disabled.

# 2026-11-24 — Relative centering inset trial

One [audit trial](docs/audits/release-stability-ledger.md#centering-accuracy-investigation)
ranked Vision rectangles by their normalized inset from the card edge.
Starting Town and the three other failing development references had unchanged
geometry. Three prior analyzer passes regressed, so the candidate was reverted.
The production catalog pointer and market-feed marker still returned HTTP 509
on both hosting domains.

# 2026-11-24 — Collection quantity under concurrent changes

The [audit ledger](docs/audits/release-stability-ledger.md) records a
quantity edit that could replace newly acquired copies if the newer read
finished between the tap and the queued write. Detail now validates the
write against the count observed at the tap. The signed ownership,
continuity, rendered detail and activity suites passed all 142 cases.

# 2026-11-24 — Portfolio history after a clock correction

The [audit ledger](docs/audits/release-stability-ledger.md) records a
reproduced future daily close replacing the live history point and inflating
market movement. History and launch presentation now respect the current
clock. The persisted closes remain available at their normal boundary.
The signed history, replay, ledger and opening run passed 241 cases with
one opt-in performance skip.

# 2026-11-24 — Catalog activation and delayed pricing saves

The [audit ledger](docs/audits/release-stability-ledger.md) records a
reproduced race between a catalog mapping replacement and a delayed first
quote save. The serialized checkpoint now checks the active mapping before
writing the amount and portfolio observation. The signed pricing and
structural write run passed 287 cases with eight opt-in skips. Read-only
production checks confirmed HTTP 509, Cloud Billing disabled, and the
Firebase Hosting API enabled. The owner deferred further centering work
and specified the outer printed frame as the measurement reference.

# 2026-11-24 — Release-stability blockers and verification

The [audit ledger](docs/audits/release-stability-ledger.md) records the
remaining centering and live-delivery blockers. The signed broad regression
resume passed 1,757 cases with six skips. All 20 Magic publisher tests and
16 opening tests passed after their focused repairs, and the catalog recovery
banner rendered legibly at the largest accessibility text size. Production
centering replay and raw-photo boundary checks found discrepancies in the
retained references. The accuracy gate remains open. Production catalog
and market-feed endpoints still returned HTTP 509 on recheck.

# 2026-11-23 — Release-stability audit repairs and verification

The [audit ledger](docs/audits/release-stability-ledger.md) records the
isolated work from `5800704b`. Focused checks verified restoration of
legacy artwork after removal, withheld trade comparisons while quotes are
incomplete, and retained last-known scan quotes when Browse has confirmed a
miss. The Yu-Gi-Oh! publisher compiles again and both native and app-side
checks passed. Camera tests now model the readiness race, the ProfileLocal
scheme loads the existing StoreKit fixture, and bundled Pokémon tests check
the signed package revision.

The simulator Release build passed. Offline script and package results,
signed simulator results and the StoreKit skip are in the ledger. The
previous centering initial-guide failure reproduced, and production catalog
and feed requests returned HTTP 509 from both public origins. Review and
release gates remain open.

# 2026-11-23 — Release-stability audit baseline

The [audit ledger](docs/audits/release-stability-ledger.md) maps the source
and workflow checkpoints from `5800704b`. The offline baseline found a
Python indentation error that blocked discovery of the entire Pokémon
finish-certification test module. The corrected module passed all 56 tests,
with the broad script suite scheduled for a rerun.

# 2026-11-23 — Production review pricing fixes

Fixes for the eight code findings in the `c624c506` production review:
catalog-detail owned writes now check the live catalog price authority at
the serialized write; Browse keeps a source-confirmed miss on the local
reference quote (`ReferenceQuote.lastConfirmedMissAt`, new optional
local-only attribute) so a relaunch does not promote the disproved amount;
catalog detail shows an exact market quote, labelled as outside collection
value, for an unpriced owned finish; identical trade rows share the newest
eligible quote; Price Check narrows owned rows to the scanned Pokémon print
run; initial Price Check refresh uses the presented quote age for every
game; the Pro camera shutter waits for a running capture session; and an
interrupted CSV import reports entries processed rather than added.

Source base `c624c506` with the uncommitted fix set. ProfileLocal on an
iPhone 17 / iOS 27.0 simulator: OnePieceIntegrationTests,
BrowseFeatureTests, QuoteCacheTests, ScannerViewModelTests,
CSVImportResumeTests, PricingTests and RefreshStructuralWriteTests executed
583 tests with one skip (live One Piece feed receipt) and zero failures.
All six new regressions failed on the unfixed source. The camera readiness
change and the detail estimate caption are not covered by tests and were
not exercised on a device. Results are in
`pricing-review-fixes-20261123` on the external SSD.

# 2026-11-23 — Pricing smoothness

The pricing review fixes keep JustTCG fallback in the reference store.
Price Check writes wait on the serializer in the background. Browse emits
cached hints before shared quotes and applies definitive misses against the
quote's age and receipt. Detail refresh applies the returned card data and
tracks catalog identity reloads independently of Check again.

The six ProfileLocal suites executed 505 tests with one skip and zero
failures. All seven focused regressions passed on the final build.
The review simulator rendered the same owned Holo fixture at **$713.30**
in Browse, catalog detail and Collection. The scanner promotion, JustTCG
fallback and grid emission order were exercised by simulator tests.

The `pricing-smoothness` working tree is based on `a36f2909519d`.
Owned detail uses the eight-hour automatic recheck interval and exposes
Check again for a stale saved amount. The market mirror reuses its persisted
build marker and displays dated captures up to seven days old. Browse and
scanner workflows share exact local quotes. Eligible raw-card Price Checks
promote the owned value through the existing reconciliation writer.
[Pricing plan](docs/plans/pricing_correctness_and_coverage.md)

The ProfileLocal review simulator showed the same saved **$713.30** for the
Holo fixture in the Browse grid, catalog detail and Collection detail.
Catalog detail showed the age, Check again, and the retained-price reason.
Captures are in `pricing-smoothness-ui` on the external SSD.

The focused ProfileLocal run executed 841 tests with 9 skips and zero
failures. All 10 follow-up tests passed after the grid-key placement and
Browse clock wiring update. The marker fixture recorded a 24-byte initial
marker and a zero-byte HTTP 304 on revalidation, with no repeat group
downloads. The focused results and follow-up results are in
`pricing-smoothness-final-focused.xcresult` and
`pricing-smoothness-final-smoke.xcresult` on the external SSD.

The final broad run executed 3,539 methods, with 3,511 passes, 22 skips
and six failing methods. The five centering corpus and profile suites were
excluded. Two bundled Pokémon tests expected revision 24 on a branch base
that packages revision 26. The documented centering boundary research
failure reproduced. Three StoreKit tests failed to load the local test
configuration and reproduced on the warm review simulator. The result is
`pricing-smoothness-final-broad.xcresult` on the external SSD.

Instruments could not export its recording. Simulator performance log
signposts supplied the byte-count evidence. The full rendered Price Check,
Trade Analyzer and mirror-outage walkthrough remains open.

# 2026-11-22 — Trade Analyzer

Trade Analyzer is available in the Scan mode menu. The camera shows card
counts and an undoable receipt. Review trade shows exact-price coverage,
quantities, cash on both sides, and the amount needed to balance the offer.
The draft lives in memory and uses reference quotes without writing ownership.
[Trade Analyzer implementation and acceptance plan](docs/plans/trade-analyzer-plan.md)

On the working tree based on `251df8ec`, 156 ProfileLocal scanner and camera
tests passed on an iOS 27.0 iPhone SE (3rd generation) simulator. The final
build passed the five focused Trade Analyzer and camera tests. The small-screen
layout keeps the card and footer guides clear of the progress controls and
receipt. Physical-camera and live-price acceptance remain open.

# 2026-11-21 — Five-game Browse filters and sorting

Game-wide Browse and set detail now keep filter and sort choices independent.
The card grid uses exact-finish USD quotes for price ranges, displayed
amounts and ranking. Root search and supported sealed product grids expose
sorts within their respective result scopes. Broad provider scopes can
explicitly complete a partial sort. [Implementation and follow-up](docs/plans/browse-filter-sort-plan.md)

Implementation is committed on `main` as `e970ef63`. The simulator evidence
below is from the documented `a1dde0b9` investigation baseline with the
working changes; live provider and physical-device acceptance remain open.

At `a1dde0b9` with working changes, 295 focused ProfileLocal tests passed
on an iOS 27.0 iPhone simulator with 8 skips and zero failures. The run
covered Chocobo Track Foil, five-game ordering, pagination, set presentation,
shared pricing and sealed product Browse. Live provider performance and
physical-device acceptance remain open.

The follow-up review fixed repeated cursors, duplicate sealed rows, sealed
page loss on re-entry, automatic paging after a price-filter miss, and
overlapping quote batches that could overwrite each other’s cache entries.
Root search now identifies quote failures and opens the finish represented by
its displayed price. A failed retry preserves the last known amount and its
evidence date. The final review run passed 91 focused ProfileLocal simulator
tests with zero skips or failures.

A second review scoped quote retries to the requested finish IDs and kept
unrelated streams active. A retry can bypass a saved sort hint and still reuse
a current card response. Filtered walks now ignore publications outside their
selected sets, and full local sorts invalidate a snapshot when an eligible
set changes during the read. All 71 selected ProfileLocal iPhone simulator
tests passed with zero skips or failures.

# 2026-11-21 — EX Delta Species marketplace title reconciliation

The Pokémon candidate on `467581b4` matches a checklist title ending in
`δ` to the exact TCGplayer product in five reviewed English EX set groups.
It matched 169 products and reduced the fresh ledger from 4,485 to 4,158
entries. Eleven pre-existing identities now show their separate finish or
stamp exceptions. Zero new identities opened, and both retained snapshots
reproduced the same changes. This pass leaves the five finish certificates
pending. [Decision and source scope](docs/research/pokemon-finish-coverage/collector-conventions.md#ex-delta-species-title-suffixes-2026-11-21)

All 75 focused Pokémon Python tests and six ledger tests passed. The
versioned-report fixture exercised capture, replay and certification with
the scoped title rule. No bundled certificate data changed.

# 2026-11-21 — Aquapolis and Skyridge holo title reconciliation

The Pokémon candidate on `467581b4` matched 56 H-numbered products in
the fresh capture. Open ledger entries fell from 4,485 to 4,374, with zero
new identities. Aquapolis Scizor `H21` retains its reverse-finish exception.
The older capture matched 55 products because its Skyridge Articuno lacked
a Holofoil lane. Both set certificates remain pending. All 75 focused
Pokémon tests and six ledger tests passed.
[Decision and source scope](docs/research/pokemon-finish-coverage/collector-conventions.md#aquapolis-and-skyridge-h-numbered-titles-2026-11-21)

# 2026-11-21 — Shining Fates Shiny Vault finish certification

The Pokémon candidate on `467581b4` links `swsh4.5sv` to its dedicated
TCGplayer group 2781. The exact marketplace titles, numbered publisher
checklist and Holofoil lanes agreed for 122 English cards. The existing
validator certified the whole Vault with zero checklist slot changes.
The fresh replay closed 195 rows, from 4,485 to 4,290, with zero opened.
The retained comparison closed the same rows, from 4,486 to 4,291.
[Decision and sources](docs/research/pokemon-finish-coverage/collector-conventions.md#shining-fates-shiny-vault-group-2026-11-21)

All 74 focused Python tests and all 301 selected `TradingCardScanner-ProfileLocal`
simulator tests passed, including the certificate consistency check. The
numbered ledgers, publisher capture and Xcode result are in
`PokemonReconciliation-20261121/` on the SSD.

# 2026-11-21 — Yu-Gi-Oh! rarity placeholders

The `reconcile/yugioh-official-rarities-20261121` worktree, based on
`467581b4`, uses exact English Konami rarity evidence for 126 printed codes
with placeholder source labels. The retained ledger fell from 4,883 to 4,631
and the fresh ledger from 4,880 to 4,628. Both runs closed the same 252 rows
and opened zero. Monster Mayhem cleared its final 22 correspondence gaps.
Both runs retained 720 automatic codes. The retained seed had no parent
regressions. The fresh capture still has four previously recorded
`MAMO-EN013` identity changes. See the [rarity evidence](docs/research/yugioh-catalog/rarity-taxonomy.md#publisher-confirmed-rarity-for-source-placeholders)
and the [reconciliation runbook](docs/catalog-reconciliation-agent-runbook.md#yu-gi-oh).
Focused Python checks and the payload size preflight passed. The Yu-Gi-Oh!
and Browse simulator suite passed 248 tests, with the live-price check
skipped because it requires an unexpired local receipt.

# 2026-11-21 — Yu-Gi-Oh! Common and Short Print reconciliation

The candidate on `reconcile/yugioh-20261121` started from `467581b4`.
An offline replay reproduced that bundle byte for byte before applying the
reviewed distribution-label rule. The final rule closed 34
`printingShortfall` rows and cleared the last exceptions for eight English
set prefixes. Open ledger rows fell from 4,883 to 4,849, incomplete codes
fell from 2,527 to 2,493, and automatic scan eligibility stayed at 720
identical codes. The replay opened zero rows and the parent regression
report was empty. [Decision and reviewed rows](docs/research/yugioh-catalog/rarity-taxonomy.md#common-and-short-print-rows-for-the-same-code-2026-11-21)

The fresh, hash-bound capture reproduced the same 34 closures and zero
opened rows. Its baseline and final replay both flagged four canonical
identity changes for `MAMO-EN013`. The bundle uses the retained capture
for this rule-only candidate.

All 77 focused Python, builder and ledger tests passed. The dirty worktree on
`467581b4` passed 248 of 249 selected iOS simulator tests in
`TradingCardScanner-ProfileLocal` across Yu-Gi-Oh!, Browse and neighboring
game registry suites. The live-feed acceptance test skipped because it
requires an unexpired local receipt. Results are in
`YuGiOhReconciliation-20261121/YuGiOhReconciliationFinal.xcresult` on the SSD.

# 2026-11-21 — Yu-Gi-Oh! photographed reference correspondence

The cross-game review selected 860 Yu-Gi-Oh! correspondence exceptions
backed by the existing English reference inventory and photographed gallery
receipts. In the isolated candidate on `467581b4`, the bundled-capture replay
went from 4,883 to 4,023 open rows, with zero opened. Incomplete codes fell
from 2,527 to 1,667. The bundle preserved all printing data and 720 automatic
scan codes, and the parent regression report was empty. The fresh capture
reproduced the same closures and separately flagged four `MAMO-EN013`
canonical identity changes. [Decision and review scope](docs/research/yugioh-catalog/release-name-aliases.md#gallery-backed-english-reference-correspondence-2026-11-21)

All 77 focused Python, builder and ledger tests passed. The selected
`TradingCardScanner-ProfileLocal` iOS simulator suites had 248 passes and
zero failures. The live-feed test skipped because it requires an unexpired
receipt. The SSD pass directory contains the Xcode result and both ledger
diffs.

# 2026-11-21 — Star Pack VRAINS finish correspondence

The isolated Yu-Gi-Oh! candidate on `467581b4` removes the duplicate
“Starfoil” source label for 49 reviewed Common-and-Starfoil codes. It closes
147 ledger rows, from 4,883 to 4,736 in the bundled replay, and preserves
every printing, price and automatic scan code. The bundled replay has
zero newly opened rows and empty parent regressions. The fresh capture
reproduced all intended closures.
[Decision and sources](docs/research/yugioh-catalog/rarity-taxonomy.md#star-pack-vrains-duplicate-starfoil-label-2026-11-21)

All 77 focused Python tests passed. The selected `TradingCardScanner-ProfileLocal`
simulator suites passed 248 tests with zero failures. The live-feed test
skipped because it requires an unexpired receipt. The SSD pass directory
contains the result bundle and the exact before-and-after ledger diffs.

# 2026-11-20 — Current documentation authority cleanup after PRs #54/#55

Source-bound review at `main@146161c`: corrected stale current-sounding
portfolio navigation, scan correction, signed One Piece catalog revision,
Lorcana coverage, Pokémon publication and 30th pricing scope, dated Yu-Gi-Oh
counts and the expired commercial purchase target. Historical snapshots and live release
gates remain distinct. Three broken Swift file/line Markdown links were
repaired. The [documentation map](docs/README.md) and
[reconciliation audit](docs/plans/documentation_audit.md) record the scope,
evidence, and remaining archival/link-check work. This is documentation
review only; no new iOS build, provider capture or device/release acceptance
was performed.

# 2026-11-20 — Fixing a wrong scan from the scanner and Needs attention (scan correction step 4)

The scan review sheet now has **Not this card?** (not for slabs). It opens the
Fix match sheet and swaps the saved card in place; both sheets close and the
receipt shows the new card. Needs attention's **Search catalog** opens the
same sheet to add the card, through the existing catalog resolution, instead
of the full Browse screen. Graded records get no finish chips, and a
single-finish card is left for the scanner to settle, as before. The receipt
Undo hint no longer promises a correction; it says Undo removes the card.
Verified on the iOS 27.0 Simulator, against `90554874` plus the working tree,
with `ScannerViewModelTests`, `CardCorrectionRequestTests`,
`PokemonChecklistBrowseTests`, `ViewConstructionSmokeTests`,
`BrowseCollectionTests`, `LorcanaOwnershipTests`, `YuGiOhWorkflowTests` and
`CardGameForwardCompatibilityTests` (391 tests, 0 failures). Opening and saving
from either screen was not exercised on screen; not yet tried on a device. See
the [scan correction plan](docs/plans/scan-correction-plan.md).

# 2026-11-20 — The Fix match sheet (scan correction step 3)

`CardCorrectionPicker` is built but not yet opened from anywhere (step 4).
It searches the Browse catalog with Likely matches first: the card being
replaced, marked **Current**, then the same number in other sets, then the
scanner's title readings. Each game's recognition adapter now supplies the
search text for a scan (`catalogSearchText(for:)`): `25/198` or `TG05/TG30`
for Pokémon, `5/204` for Lorcana, the printed number for One Piece and the set
code for Yu-Gi-Oh; Magic uses the title. Rows with several finishes open
chips; owned cards say "You have N". Verified on the iOS 27.0 Simulator,
against `90554874` plus the working tree, with `CardCorrectionRequestTests`,
`PokemonChecklistBrowseTests`, `CardGameForwardCompatibilityTests`,
`YuGiOhRecognitionTests`, `OnePieceIntegrationTests`,
`GameRecognitionRegistrySupplementalTests` and `ViewConstructionSmokeTests`
(262 tests, 0 failures, 1 skipped: the live One Piece price check), then the
sheet's own classes again after a last change (104 tests, 0 failures).
Screenshots of the `CardCorrection` debug route in light, dark and
accessibility text; row taps and chips were not exercised on screen. Not yet
tried on a device. See the [scan correction plan](docs/plans/scan-correction-plan.md).

# 2026-11-20 — Needs attention says when adding a card fails (scan correction step 2)

Picking a card for a Needs attention record already saved it through the
scanner's normal write and removed the record only after the save succeeded.
What was missing: when that save failed, the only message was a scanner note
behind the Needs attention screen. The row now says "Couldn't add card. Tap
Retry save to try again." The message clears when a new attempt starts or the
record is resolved, and a pick the catalog won't allow shows its reason on the
row too. Verified on the iOS 27.0 Simulator, against `90554874` plus the
working tree, with `ScannerViewModelTests`, `LorcanaOwnershipTests`,
`OnePieceIntegrationTests` and `YuGiOhWorkflowTests` (325 tests, 0 failures,
1 skipped: the live One Piece price check). Not yet tried on a device. See the
[scan correction plan](docs/plans/scan-correction-plan.md).

# 2026-11-20 — Swapping a scanned card for the right one (scan correction step 1)

The save step for fixing a wrong scan is in, with no screen yet.
`CollectionStore.replaceIdentity` moves a scanned copy to a different card and
shares one implementation with the scanner's finish correction. It keeps the
scan's acquisition activity, date and ledger lineage, and records a two-leg
correction rather than a sale and a purchase. Unlike a finish correction it
compares the whole card, so a swap that keeps the finish is a real change, and
it checks the finish against the new printing. Picking the saved card again
changes nothing; slabs, sealed items and report rows are refused.
`ScannerCollectionWriter.replace` admits the new card the way a Browse addition
does (the checks now live in one shared helper) and stages its price in the
same save. `ScannerViewModel.replace` updates the scan, rail and receipt in
place; Undo still removes the card. A swapped scan shows the saved card's set
and number instead of the scanner's reading. Verified on the iOS 27.0
Simulator, against `90554874` plus the working tree, with `BrowseCollectionTests`,
`ScannerViewModelTests`, `YuGiOhWorkflowTests`, `OwnershipLedgerCompletenessTests`,
`CollectionActivityHistoryTests`, `CollectionItemKindTests`,
`LorcanaOwnershipTests`, `OnePieceIntegrationTests`,
`CardGameForwardCompatibilityTests`, `RefreshStructuralWriteTests` and
`PortfolioLedgerTests` (593 tests, 0 failures, 1 skipped: the live One Piece
price check, which needs a local receipt). Not yet tried on a device. See the
[scan correction plan](docs/plans/scan-correction-plan.md).

# 2026-11-20 — Pokémon search reads printed subset numbers and name plus number

Installed Pokémon search (Browse, and the planned scan-correction sheet) now
finds a card from its printed subset number, such as `TG05/TG30`, `GG01/GG70`
or `RC5/RC32`, which used to find nothing. The subset total isn't used to
narrow results, because the catalog's subsets include secret cards past the
printed total (the Trainer Gallery sets hold 32 TG cards, printed `/TG30`).
A name beside a number, before or after it (`Gardevoir TG05`,
`TG05 Pikachu`, `Charizard RC5`), now finds that card; the number part must
contain a digit, so a two-word name is never read as a number. Main-set
fractions keep their existing rule. Every set that prints a set code stores
the same code in the catalog, so typing the code still narrows results.
Verified on the iOS 27.0 Simulator, against `90554874` plus the working tree,
with `PokemonChecklistBrowseTests` and `BrowseFeatureTests` (199 tests,
0 failures). See the [scan correction plan](docs/plans/scan-correction-plan.md).

# 2026-11-19 — Scan options behind the gear

At the owner's direction, the Scan gear now opens a **Scan options** popover
instead of full Settings: the light toggle, the brightness slider while it is
on, the Standard/Macro lens switch, and **All Settings**. The separate
flashlight button and the slider row under the top bar are gone, so the
standard-size bar is one row again (purpose, finish lock, gear) and the space
above the reading band is not squeezed. The finish lock stays its own control,
keeping the card type; its lens picker moved to the popover. The popover does
not pause scanning or turn the light off. Opening All Settings still does. A
simulator-only `scan-light-on` / `scan-options-open` fixture on the
`WholeCardScanner` route was added for screenshots. Verified with
`CardLatchTests` and `ViewConstructionSmokeTests` (94 tests, 0 failures) and
simulator screenshots; physical-device trials are still pending. See the
[low-light plan](docs/plans/scanner-low-light-plan.md).

# 2026-11-18 — Scan light moves to Scan with a brightness slider

At the owner's direction, the Pro-tab **Macro light check** (a ProfileLocal-only
screen with fixed Off/15%/30% levels) is gone. A flashlight button now sits
beside Settings in the Scan top bar and is hidden when the active lens has no
torch. While the light is on, a slider under the top bar sets brightness from
5% to 100%. The default is 15%, and the last choice is remembered. The light
starts Off each time Scan regains the camera. It turns off for sheets, Price
Check, inactivity, interruptions, runtime errors and leaving Scan. An
unexpected shutoff, such as from heat, clears the request. An eligible lens
switch carries the light across. Every torch change invalidates spatial
tracking first. See the [low-light plan](docs/plans/scanner-low-light-plan.md).

Debug on the iOS 27.0 Simulator, against `75c2c16a` plus the working tree:
`CardLatchTests` ran 92 tests with 0 failures, including 11 new Scan light
cases that use a stand-in torch. Physical-device brightness, glare and
duplicate trials are still pending.

# 2026-11-18 — Pokémon finish coverage: batch certifier and collector conventions

`certify_pokemon_finish_coverage.py` gains `report-all` and `certify-all`. They
replay one TCGCSV capture offline against all 146 bundled sets and write a
reason-coded ledger. `certify-all` certifies a set only when every card agrees,
or carries a cited resolution from a reviewed convention, and no set-level
blocker applies. It runs the unchanged single-set `report` and `certify` steps.

The owner's principle: follow collector expectations, and where references
disagree, allow more choice without presenting guesses as fact. The
conventions are recorded with sources in
[collector conventions](docs/research/pokemon-finish-coverage/collector-conventions.md)
and `publisher/pokemon-finish-conventions.json`. They cover:
- reverse-holo lanes;
- the historical Normal placeholder;
- EX-era set-logo reverses;
- Gold/Rainbow single printings;
- Cosmos and set-name stamp appearances (Prize Pack excluded as stamped).

Certificates now record `slotChanges`.
`testCertifiedFinishCoverageIsCompleteAndConsistent` checks every difference
from the bundled slots against the evidence report, instead of requiring
equality.

Against TCGCSV build 2026-11-18T20:05:56+0000:
- Certified sets: 1 → 17; 1,618 cards.
- Open ledger rows: 10,640 → 5,179.
- Largest open reasons:
  - `unmatchedMarketProduct` 895 and `unmatchedMarket` 852 (title-matching
    tails);
  - `parallelFinishNotListed` 854 (event stamps not yet decided);
  - `multiplePrintRuns` 848;
  - clean cards in sets blocked by reviewed Energy or artwork families: 504
    and 146.

`audit_pokemon_tcgcsv.py`'s review queue gains a Reason column and
`review-ledger.json`. In the app, a Pokémon card without a certificate shows
"Finishes not yet confirmed" under its finishes. Set badges stay off.

# 2026-11-18 — Lorcana promo distributions reconciled

Step 1 of the [reconciliation playbook](docs/catalog-reconciliation-playbook.md)
rollout. `reconcile_lorcana_promo_distributions.py` applies 36 reviewed rules
(`scripts/lorcana_promo_distributions.json`) and writes physical evidence that
the existing builders promote. The rebuilt bundle, from a fresh TCGCSV snapshot,
has 3,576 printings (was 3,426). Browse-only rows fell from 169 to 26; each has
a reason in the audit's new `ledger.json`. Edge cases (Moana/Vaiana, real
printings without a TCGplayer product, the serialized Mickey) follow collector
references, cited in the rule file. Browse now shows "Not yet priced"
for reviewed printings without a price, and marks a set "Partial catalog" only
when one of its own cards is still browse only. Details and remaining reasons:
[Lorcana coverage](docs/audits/lorcana-coverage-2026-11-11.md).

# 2026-11-18 — Shared catalog reconciliation foundation

The method behind One Piece revision 7 is recorded in the
[reconciliation playbook](docs/catalog-reconciliation-playbook.md) for the
other games. Two shared scripts back it:
- `scripts/catalog_exceptions.py`: a reason-coded ledger of open rows, with
  `summarize` and `diff` between passes.
- `scripts/catalog_release_preflight.py`: reads each game's size caps from the
  Swift readers and fails a candidate within 5% of one. The One Piece signing
  job now runs it on the payload before signing and on the envelope after.
  The Pokémon production job runs it on the snapshot.

Revision 7 measures 35.68 of 40 MiB (payload) and 47.57 of 64 MiB (envelope).
Current bundled seeds:
- Lorcana manifest: 11.56 of 16 MiB.
- Yu-Gi-Oh catalog: 32.69 of 48 MiB.
- Pokémon snapshot: 3.99 of 24 MiB.

New tests: `test_catalog_exceptions.py` (6) and
`test_catalog_release_preflight.py` (5). `test_one_piece_workflow.py` passes.

# 2026-11-18 — One Piece catalog revision 7 candidate

Unsigned revision 7 is staged in
[publisher/one-piece/production/revision-7](publisher/one-piece/production/revision-7/README.md):
6,993 printings, 2,670 of 2,969 cards certified complete, and 173 Bandai rows
still under "Printing needs review" (684 in revision 6). New reviewed scripts
cover the coverage certifier, reprints, stamped event packs, tiered promos,
errata holds and promo binding; see the
[publisher guide](OnePieceCatalogCore/README.md). In the app, Browse's
"Partial catalog" badge now describes a set's own contents. Known printings
TCGplayer has never priced, or lists without a photo, show "Not yet priced" or
"Art not yet confirmed" on their row. Evidence: publisher validation of the
candidate against the live revision 6 envelope; 138 One Piece script tests; 215
simulator tests (OnePieceIntegrationTests and BrowseFeatureTests). Signing,
publication and device testing have not been done.

# 2026-11-17 — Browse tab; Collection moves under Portfolio

The tabs are now Portfolio, Browse, Scan and Pro. Collection is pushed from
Portfolio (a toolbar button, or "See all" beside "Your best cards", which sorts
by price); its **+** and empty-state "Find Items to Add" switch to the Browse
tab. On iPad, Collection is a full-width grid whose cards push their detail;
the split view is gone. The Catalog screen is now titled Browse. The decision
is recorded in [the Browse spec](docs/plans/browse_screen_spec.md) §1.
Evidence: 242 focused simulator tests pass on branch
`feat/browse-tab-navigation` (Browse, Collection push, Portfolio, detail and
opening classes), plus debug-route screenshots on an iPhone 17 and an iPad Air
simulator. Tapping through the tab switch by hand and device testing have not
been done.

# 2026-11-16 — Scryfall pacing, Magic bulk data and targeted price audit

Catalog Health's Magic searches were spaced 200 ms apart, above Scryfall's
published 2-per-second limit for `/cards/search`. That is the likely cause of
the Nov. 15 Magic errors, though their statuses were not retained. Every
Scryfall API request in the app now goes through one shared pacer (600 ms for
card searches, 120 ms otherwise, 30-second lockout after a 429). The full
report reads Magic from the daily Default Cards bulk file instead of about 750
searches. **Export Price Audit** prices only mapped finishes for one game or
set, stops when a provider throttles, and lists only pricing failures.
**Check catalog prices** now starts off. Details:
[catalog-health guide](scripts/CATALOG_HEALTH.md). Evidence: focused simulator
classes and the live bulk-file validation described there. A device export
has not been run.

# 2026-11-15 — Catalog and pricing documentation review

The [implementation checkpoint](docs/current-implementation-2026-11-15.md)
records the source and targeted simulator evidence for catalog health and
exact JustTCG pricing at `a8d3103a`. The retained EB-05 replay reproduced
all 64 committed mappings. A fresh device export and live-provider
acceptance remain open.

# 2026-11-14 — Combined review of seven pull requests

[Integration PR #31](https://github.com/Razorback2424/CardScanner/pull/31)
resolves the overlap in price snapshot recovery and collection provenance,
keeps exact graded quote withdrawals in portfolio history through later lookup
misses, and covers interrupted multi-batch raw CSV import. Pull requests run
the curated app/catalog checks, a Release simulator build and static analysis.
The complete Debug suite can be dispatched separately. The
[release verification plan](docs/plans/pr23-production-review-validation.md)
records the remaining centering, StoreKit and finish-editor evidence gaps.

# 2026-11-13 — Backup-verified iPhone install and acceptance checklist

The ReleaseLocal build now enables unverified report creation through
`UNVERIFIED_REPORTS_LOCAL_BETA` (`8e547b6`). The device installer
(`scripts/iphone_releaselocal_install.py`, wrapped by
`install_releaselocal_on_iphone.sh`) now fails closed: it quits the app,
copies the whole data container, matches the copy to the device's file
listing, runs SQLite `integrity_check` on every store with its WAL, checksums
and write-protects the backup and prepares a WAL-safe restore set before
installing. The earlier version accepted any nonempty `default.store` and had
a `FORCE_INSTALL` bypass; both are gone, and the queued job that would have
run it was cancelled. Its offline checks pass 15 of 15 tests
(`scripts/tests/test_iphone_releaselocal_install.py`). The catalog report
read the packaged ReleaseLocal app as Pokémon 24, One Piece owner 10, Magic 1,
Yu-Gi-Oh `yugioh-en-fe3eaff93a48` and Lorcana 2026-11-08. The first device run
refused before installing because the device file listing reports sizes under
`metadata.size`; the parser now reads that shape. The second run verified a
complete backup and collection-store `integrity_check`, then installed and
launched the build. After launch the store passed the same check, retained
the collection state, and had migrated to the report column.
The persisted Pokémon release was revision 24. The on-device checklist has
not been run.
[Acceptance checklist](docs/release/iphone-releaselocal-acceptance.md).

# 2026-11-13 — Test baseline, catalog fixes and unverified Pokémon reports

**Baseline.** A full run of committed `1a2a662` in a separate worktree had
3,379 passed, 15 failed and 23 skipped. Eight of the failures were stale
tests or one production defect, fixed in `64042b5`: five acquisition tests
used printings that cannot exist (finishes missing from the shared Eevee
fixture; 1st Edition on Celebrations and Prismatic Evolutions), the Lorcana
sealed count predated the reviewed regeneration, the One Piece owner catalog
was verified at a date before its re-signing, and the Pokémon snapshot
refresh fetched the provider directory on every run because the bundled M26
descriptor has no fingerprint. Production validation was not relaxed.

**Unverified Pokémon reports (DEBUG only).** Implemented per
[`docs/plans/unverified_pokemon_reports.md`](docs/plans/unverified_pokemon_reports.md):
synced report rows with fail-closed key markers and no price, guards on every
automatic identity path, unverified acquisition and "Report a different
variant", an evaluator and reconciler, and link and undo through dated ledger
corrections that never edit existing events. Links require every acquisition
claim to be intact and to reconcile exactly to the row's quantity. CSV export
keeps the report; CSV import refuses report rows for now. The review screen,
CSV restore, replay-engine verification, reconciliation at launch and on sync,
and the CloudKit, two-device and pre-feature build gates remain open.
`UnverifiedReportTests` passes 23 of 23.

**Current tree.** Parallel runs with `scripts/run_app_tests.sh` (4 workers):
`fast` mode passed 3,139, skipped 22 and failed only
`RetailVariantTests/testAdapterAppliesSignedMembershipToLiveAndCachedReadsAndCanWithdrawIt`,
which also fails at `1a2a662` and passes alone; its root cause is under
separate investigation. `centering` mode passed 275, skipped 1 and failed the
same six known centering tests as the baseline, with identical accuracy
values. The latency case measured 2.90 s against its 1.5 s budget (1.59 s at
baseline) while a second full suite ran concurrently, so that run is not a
latency measurement. Simulator only; no device, CloudKit or release claim.

# 2026-11-12 — Latest catalogs in the Release build

Release now enables One Piece. It bundles production revision 2, which holds
the same 4,383 printings as owner revision 10, including the dated EB-05 set.
GitHub run `43348336714` signed it with the production key after owner
approval. A local check against the app pin and revision 1 matched the
workflow manifest. The production configuration uses `remote-authority` and
allows collection writes, as the owner approved. Release builds have no
CloudKit sync. The CI change runs the fixed-foil test with Pillow; validation
had failed before signing without it.

Pokémon Release builds also bundle signed revision 24 and its checklist
snapshot. Both files match the bytes served by both production hosts. An
offline first launch, or an install with an older stored release, installs
them through the existing signature, checklist digest and two-slot
activation. Revision 24 includes the Scarlet & Violet, Mega Evolution and
promo sets that the older compiled seed lacks.

The ProfileLocal simulator run passed 277 of 278 focused tests with one
opt-in live skip, across Pokémon, One Piece, Browse and forward-compatibility
suites. All 12 One Piece script suites and 49 catalog package tests passed.
The unsigned Release simulator build packages both releases and omits the
owner catalog. Its plist reports One Piece `remote-authority` with writes
`YES`.

Publication remains open. Run `43349372499` verified and staged production
revision 1, then stopped before deploying because the
`one-piece-catalog-production` environment lacks `FIREBASE_SERVICE_ACCOUNT`.
Nothing was deployed, and the One Piece pointer still returns 404. The app
uses its bundled release until revisions 1 and 2 are published. Physical
device acceptance is still pending. Artifacts are on T7 under
`CodexBuilds/OnePieceProductionR2-20261112` and
`CodexBuilds/PokemonBundledFallback-20261112`.

# 2026-11-12 — One Piece EB-05 set listing

EB-05 had 64 verified printings in owner revision 9, and Scan and card search
already resolved them. Its product was a card-list placeholder with the raw
Bandai label and no release date, so Browse listed it under "Earlier" among
the undated promos. Owner revision 10 changes only that product record. It is
named "Extra Booster: One Piece Heroines Edition Vol. 2 · EB05" and dated
October 30, 2026, from Bandai's English product page. The
[reviewed product update](publisher/one-piece/product-updates.json) is
retained for later replays.

The revision 10 payload matches the revision 9 inputs except for that product.
It was signed with a fresh owner key and verified against revision 9. On the
working tree based on `c52d16f`, the ProfileLocal run of
`OnePieceIntegrationTests` and `BrowseFeatureTests` passed 201 tests with one
skip. All six coverage script tests passed. The signed artifact and inputs are
under `CodexBuilds/OnePieceCatalogFix-20261112-EB05` on T7.

# 2026-11-12 — Lorcana catalog verification

The bundle now includes 3,426 reviewed printings. The published gallery
matched 3,556 card identities and 6,436 finish declarations. The scoped price
publisher replay verified all 6,288 mapped lanes across 20 groups. The Floodborn
errata pairs use separate artwork, finish, and price records. The 103 numbered
Quest cards, both Curator’s Collections, released C2 prizes, and the reviewed
D23 and prerelease runs are addable. Nine Challenge Year 1 cards now include
their reviewed finishes. D23 import accepts the literal and normalized
footers.
The focused app run passed 458 tests with three live skips. All 46 offline
catalog and audit tests passed, and the final resource replay matched byte
for byte.

The later production readback verified all 20 Lorcana groups and matched all
6,288 finish lanes to the upstream daily build. All 1,373 indexed files
matched on both production hosts, with every previously published game group
and product still present.
All three live simulator acceptance tests later passed without skips. The
20-group readback matched all 6,288 lanes, and the normal app's Scan and
Browse agreed on three priced edge cases and an unmapped foil.
[Coverage audit](docs/audits/lorcana-coverage-2026-11-11.md).

# 2026-11-12 — Yu-Gi-Oh! regional, prize and Magnificent Maestros coverage

The replay on the working tree based on `c52d16f` added 435 printings and
preserved all 47,521 prior printing IDs and 262 automatic Scan families.
Scan and Browse share 47,917 selectable printings out of 47,956. Magnificent
Maestros matches all 248 official name and rarity pairs. The replay adds 146
European-English printings across two complete releases, corrects 29 printed
passcodes, and withdraws the unverified Ancient Gear Golem Mattel edition
while keeping the Browse entry and its prior evidence.

The final ProfileLocal selection passed 141 simulator tests with one opt-in
live price check skipped. All 52 builder and five publisher tests passed.
The deterministic replay, bundled and packaged resources, and local signed
revision 6 export matched SHA-256
`2fb9afd42b1e37cfb31586fafb77dec6918622d37e7d5d6bb624455002ea5407`.
`ReconciledVerified.xcresult` and `reconciled-final.md` are under
`CodexBuilds/YuGiOhCatalogGoal-20261112/reconciliation-continuation` on T7.
Physical-camera acceptance and production publication remain open. The
missing Anotherverse Stratios prize variants and disputed Duel Terminal
finishes are recorded in the [catalog plan](docs/plans/yugioh_code_implementation.md).

# 2026-11-12 — Yu-Gi-Oh! marketplace editions and printed passcodes

The working-tree replay at `7daef56` adds selection for 205 printings.
Scan and Browse now share 47,483 selectable printings out of 47,521. The
full Thank You Pack and Winner's Pack cohorts have edition support. All 731
original Duel Terminal rows show the printed stamp and retain their existing
ownership IDs. Five contradicted marketplace editions and their prices were
withdrawn with the original observations retained. Exact rarity corrections
cover six Duel Terminal cards and Gold Sarcophagus. Dark Magician and
Polymerization now accept their verified printed passcodes. The
[catalog notes](docs/plans/yugioh_code_implementation.md) record the remaining
Browse-only rows and source disagreements.

The final ProfileLocal run passed 110 tests and skipped the opt-in live
pricing test. It exercised Scan, Browse, CSV, pricing authority and recovery.
All 48 builder and five publisher tests passed. The offline replay, bundled
and packaged resources, and local signed revision 5 export matched SHA-256
`178abedfba8d70b68b19c6513a79ad917edb10422797a063c73624f32c3f6928`.
The result bundle `ReviewedCatalog.xcresult` and coverage report are under
`CodexBuilds/YuGiOhCatalogGoal-20261112/edition-continuation` on T7.
Physical-camera acceptance and production publication remain open.

# 2026-11-12 — Yu-Gi-Oh! edition evidence and release chronology

The retained source replay on the working tree at `7daef56` verified
selectable editions for 903 more printings, including 226 Australian-English
additions. Browse gained 163 verified set dates and all six unnumbered Duel
Overload display cards. The coverage report
now checks the exact Beyond the Brave premiere promo inside the booster
group and classifies 90 provider-identified field center accessories. All
six checked Konami inventories and 16 regional inventories matched. The
catalog has 47,521 printings, with existing IDs, quotes and 262 automatic
families preserved. [Catalog workflow and scope](docs/plans/yugioh_code_implementation.md).

All 45 builder tests and five signed-publisher fixtures passed. The earlier
simulator run passed 102 Yu-Gi-Oh! tests with one live-feed skip. The final
Australian-inclusive bundle passed seven focused simulator tests after
restarting the test device. Its app resource, repeated build and locally
approved export matched byte for byte. The final result is
`CodexBuilds/YuGiOhCatalogGoal-20261112/VerifiedRegionalFlows.xcresult` on T7.

# 2026-11-12 — Pokémon revision 23 catalog verification

The historical finish replay on the local `7daef56` worktree added 18
alternate printings and two Plasma Freeze holos. All nine unnumbered Sun &
Moon Energy cards have Normal and Reverse Holofoil entries and appear by name
in Browse. The five Poké Card Creator Pack cards have an exact Normal finish
certificate. Scan offers an artwork choice for the two Vivillon cards with
the same printed footer. Browse uses separate identities and market products.

The selected ProfileLocal run had 659 passes and one opt-in live pricing
skip. It exercised the prepared 76-set revision 23 candidate, historical
finish and artwork choices, and offline Scan and Browse. Results are under
`CodexBuilds/PokemonCatalogFix-RxLf6u/PokemonCatalogHistoricalFinal23.xcresult`
on T7. Both production hosts served signed revision 22 during readback.
Physical-camera and production release acceptance are pending.

A two-revision fixture reproduced Scan using a newer signed checklist with an
older registry when both revisions had the same provider fingerprint. Scan
and Browse detail reads now check the captured signed revision and digest.
The focused rerun passed all three checks on a fresh simulator after the
earlier simulator lost its connection during startup. The tests exercised the
revision transition, candidate installation, and offline restart and rollback.
The T7 result is `CodexBuilds/PokemonCatalogFix-RxLf6u/PokemonCatalogAuthorityFresh23.xcresult`.

The unnumbered Basic Energy replay covers 72 English printings in nine
copyright-year groups, with 125 exact finish slots. It preserves the nine
existing Sun & Moon identities and maps nine Wave Foils separately from
Reverse. Browse finds all nine groups offline. Scan offers a printing and
finish choice for five newer layouts. Collection and share display
“Unnumbered” after saving. A placed-image Vision replay read both regions on
all 35 specimens from 2017 through 2022 and three of nine 2013 specimens.
Physical-camera verification remains open. The final ProfileLocal selection
passed 789 tests with one opt-in live pricing skip. All 43 Pokémon script tests
passed and the evidence generator reproduced the bundled bytes.

Both production hosts now serve signed revision 23 with 76 sets, 6,850 cards,
and the full Delta Reign checklist. The live release uses the legacy format
without a checklist-input digest. The local revision 24 rehearsal validated
against that signed baseline as a baseline migration and preserved the
published checklist, card IDs, and artwork. The rehearsal remains unsigned.
Results are under `CodexBuilds/PokemonCatalogFix-RxLf6u` on T7, in
`PokemonCatalogScopeVerified23.xcresult` and
`Revision24Rehearsal.40GHUX/PresentationPreserved`.
[Audit and replay commands](docs/audits/catalog-follow-up-2026-11-10.md#pokémon-unnumbered-basic-energy).

The English 30th Celebration Battle Deck audit joined all 38 distinct deck
entries to production revision 23 and verified the exact English marketplace
SKUs. TCGdex lacks the 30 deck Reverse entries and four stamped Energy
entries. The two photographed variants have separate marketplace products.
[Deck inventory and weekly provider recheck](docs/audits/pokemon-30th-battle-deck-coverage-2026-11-12.md).

The app now offers all 34 verified deck finishes in Scan and Browse Grand
Master. Card detail links and quotes use the exact TCGplayer product and
finish. The ProfileLocal run against revision 23 passed 223 tests, with one
opt-in live price test skipped. All 29 feed and hosting script tests passed.
A replay of the November 11 TCGCSV feed supplied 34 exact deck prices and
preserved the eight existing anniversary Energy products. Production price
publication is pending. The simulator result is
`CodexBuilds/PokemonCatalogFix-RxLf6u/BattleDeckFinalRevision23.xcresult` on T7.

# 2026-11-12 — English McDonald's 2026 set

The app bundles all 15 M26 cards while TCGdex lacks the set. Scan matches
the printed M26 code and fraction. Browse lists the set with eight Normal
and seven Holofoil cards. Card detail and the price publisher use the exact
TCGplayer products in group `24938`.
[Shared M26 catalog](publisher/pokemon-mcdonalds-2026.json).

All 15 product IDs and finishes matched direct English TCGplayer SKUs. A
local replay of the November 12 `20:06:19 UTC` TCGCSV build returned all 15
market prices from the exact product and finish rows. All 30 price feed and
hosting script tests passed. The scoped replay is under
`CodexBuilds/PokemonCatalogFix-RxLf6u/M26PriceReplay.Fk61Br` on T7.

The ProfileLocal simulator run on the working tree based on `03fcf38`
passed 307 tests, with one opt-in live pricing test skipped. It reopened a
signed test catalog, matched all 15 M26 Scan and Browse results to their exact
marketplace records, and saved one card of each finish from Scan. The result
is `CodexBuilds/PokemonCatalogFix-RxLf6u/M26CatalogVerified.xcresult` on T7.
The November 12 `20:40 UTC` production readback still returned HTTP 404 for
both M26 price files. The updated app build and price publication are pending.

# 2026-11-12 — Daily Pokémon TCGCSV comparison

Captured 221 groups, 33,100 products, and 45,773 price rows. A ProfileLocal
simulator export verified signed revision 24 on the working tree based on
`03fcf38`. All 34 reviewed Battle Deck and 15 M26 products matched Scan,
Browse, and the exact detail links. The updated hosted feed had the 34 deck
quotes and lacked all 15 M26 quotes. A repeat run reused the source and app
export and found no coverage changes. The daily local Codex run is active.
The [first-pass report](docs/audits/pokemon-tcgcsv-first-pass-2026-11-12.md)
records the new deck, promo, and Prize Pack gaps and verification scope.

# 2026-11-12 — Delta Reign printings and M26 price publication

Added two Normal deck reprints and twelve English MEP 111–117 printings to
Scan and Browse. The signed revision 24 simulator export matched all fourteen
choices and thirteen exact TCGplayer product IDs. Staff Kommo-o is a separate
choice with a pending product ID. Pokémon Center Kyogre has a product link
while its price is pending. [Printing evidence](publisher/pokemon-delta-reign-evidence.md).

Published the November 12 `20:06:19 UTC` price build with 15 M26 quotes and
12 Delta Reign quotes. Readback on both production hosts matched the new
price files, the signed revision 24 pointer, and the revision 23 and 24
checklists. The Firebase deployment used the preserved production site and
the validated local price scope. GitHub's scheduled publisher still uses
the earlier scope until the price-feed changes reach `main`.

The final ProfileLocal regression run on the `03fcf38` working tree passed
186 tests with one opt-in live check skipped. It covered exact promo search,
the bundled promo checklist, all reviewed quotes and marketplace links,
and the neighboring Browse and compatibility cases. The result bundle is
`CodexBuilds/PokemonCatalogFix-RxLf6u/DeltaReignMarketFinal.xcresult` on T7.
The 22 price-publisher, 10 hosting-restore, and 13 capture and audit tests passed.

# 2026-11-12 — One Piece PRB-01 and promo finish batches

Signed and verified local owner revision 9 on dirty `c52d16f`. The retained
Bandai inventory joins 4,152 of 4,946 English numbered rows across 61 series
to verified printings. It includes 41 new PRB-01 printings and 80 new promo
and other-product printings. All 4,262 revision 8 printing records and 2,367
market mappings carry forward. The unsigned candidate and all three source
batches replayed exactly.

Higher-resolution comparisons distinguish Jolly Roger and textured foil from
closely related PRB-01 designs. Exact English listings and marketplace reprint
specifications identify the nine manga foil reissues. The promo batch verifies
21 printings from named products, including all eight Uta Deck Battle
participation cards as Normal, and 56 visually reviewed foil photos pinned to
their exact captured references. Bandai's featured images and finish note
verify three further finalist printings as holo and textured foil.

The audit leaves 167 Promotion, 29 Other Product and 67 PRB-01 rows open.
Among the 58 unresolved PRB-01 reprint aliases, 54 lack an exact Reprint title
in the retained marketplace group. Four have such a listing and still need
exact finish or artwork reconciliation. The public finalist section lists
six designs. Shanks P-083 is absent from those images and remains open.

The ProfileLocal / DebugRemoteLocal iOS 27.1 simulator run passed 160 selected
tests with one opt-in live-provider skip. Its packaged catalog and pins matched
the signed revision 9 artifacts. The new integration test resolves the same
physical IDs and exact finishes in Scan and Browse for seven printings,
including both Guard Point foils and the Uta participation Normal. It rejects
the alternate finish for each verified printing. All 49 publisher and 95 Python
tests passed.

The bundle, audited inputs and review sheets are on T7 under
`CodexBuilds/OnePieceCatalogFix-20261112-Resume4/VerifiedR9`. The simulator result
is `App-r9-regression.xcresult` in the parent directory.
[Catalog ledger](docs/plans/one_piece_code_implementation.md).

# 2026-11-12 — One Piece stamp and finish reconciliation

Signed and verified owner revision 8 on the dirty `03fcf38` tree. Replayed
the source captures against the earlier catalog to add 220 verified printing
IDs across PRB-01/02, ST-30, named promos and EB-05. The combined audit matches
4,031 of 4,946 official numbered rows across 61 series. All 4,042 retained
printing records and 2,367 market mappings carry forward from revision 6.

The digital comparison checks the pixels that distinguish each sibling,
including stamps obscured in the earlier comparison. The photo comparison
checks a distinct design after normalizing lighting. Each accepted retailer
listing identifies the exact English finish and agrees with the marketplace.
Membership-specific inventory IDs let later batches reuse a retained source
without replacing an earlier inventory.

ProfileLocal / DebugRemoteLocal on the iPhone Duo iOS 27.1 simulator passed
159 selected tests with one opt-in live-provider skip. The app packaged the
exact signed revision 8 bytes. Tests verified P-083 Normal and Pirate Foil,
P-070 Finalist Foil, and EB05-001 Foil with its parallel available for read-only
discovery. Finish-qualified Browse searches match the verified printing in
global and set search. All 49 publisher and 91 Python tests passed.

The unsigned production revision 2 candidate validated against signed
production revision 1 with a test-only continuation signature. Both
production pointers returned HTTP 404. Captures, exact replays, audit,
signed owner bundle and test results are on T7 under
`CodexBuilds/OnePieceCatalogFix-20261112-Resume3/`.
[Remaining evidence and publication steps](docs/plans/one_piece_code_implementation.md).

# 2026-11-12 — One Piece product batches and owner revision 6

Signed and verified owner revision 6 on the dirty `7daef56` tree. Against
revision 4, retained EB-05, booster, named promo and starter captures replay
738 new verified printing IDs and seven exact finish confirmations. All 2,367
market mappings carry forward. The Bandai audit joins 3,811 of 4,946 official
numbered rows across 61 series, with 906 read-only discoveries searchable by
official product label and 229 held rows.

ProfileLocal / DebugRemoteLocal passed 159 selected simulator tests and
skipped the opt-in live-provider check. The app packaged the exact signed
revision 6 bytes. The bundled catalog test confirmed separate Normal and Foil
P-101 printings by named pack, ST21-016 Foil under its retained ID, and read-only
EB05-001 discovery. All 49 publisher tests and 87 Python tests passed.

The unsigned production revision 2 candidate validated against signed
production revision 1. Its continuation signature was exercised with a test
key. Both production pointers returned HTTP 404. The signed owner bundle,
replayed candidates, coverage audit and test results are on T7 under
`CodexBuilds/OnePieceCatalogFix-20261112-Resume2/`. The
[One Piece ledger](docs/plans/one_piece_code_implementation.md) tracks the open
evidence and release steps.

# 2026-11-12 — One Piece English catalog reconciliation

Signed owner catalog revision 4 and verified its chain with owner-only review
pins. Production revision 2 is an unsigned continuation candidate. Its audit
joins 3,066 of 4,946 Bandai rows across 61 series to verified printings. The
batch adds 556 physical IDs, verifies finishes for 18 existing IDs, and
preserves all 2,367 market mappings. It leaves 1,644 discovery rows and 236
held rows. Both production pointers returned HTTP 404.

The dirty `7daef56` tree passed 49 One Piece publisher tests and 83 selected
Python tests. The fixed-product additions, retailer additions, and canonical
candidate each replayed byte for byte. The unsigned candidate and coverage
report are under `CodexBuilds/OnePieceCatalogFix-20261112/Final` on T7.
The [One Piece ledger](docs/plans/one_piece_code_implementation.md) records
the remaining evidence and publication steps.

The earlier ProfileLocal run on the iOS 27.0 catalog verification simulator
passed 158 selected tests and skipped the opt-in live-provider check. The
final build packaged the exact owner revision 4 bytes. The simulator exited
before XCTest connected on the final build and on focused retry. Its ordinary
app process launched and stayed running. A later ProfileLocal rerun passed
159 tests and skipped the opt-in live-provider check. The original attempts
are under `CodexBuilds/OnePieceCatalogFix-20261112`.

# 2026-11-11 — Centering warnings and confirmation during guide edits

The centering panel shows the detector’s photo warnings through confirmation
and while a guide is selected. The red-frame proportions message asks the
user to check the outline. Confirm is available beside the guide controls.

ProfileLocal / DebugRemoteLocal ran 65 tests with no failures or skips on the
iPhone 17 / iOS 27.0 `Centering Review 2026-11-11` simulator from the dirty
`7daef56` tree. The local Collector Tools build showed the angled-photo warning
before and after confirming repaired guides. Confirm enabled Share from the
selected-line panel at standard and maximum accessibility text sizes. Results
and captures are under `CodexBuilds/ScanStash-CenteringWarnings-20261111` on T7.

# 2026-11-11 — Live centering preview and one-step confirmation

Valid guides show live ratios marked Unconfirmed. Confirm records both frames
and enables export. Registered references carry through to the report, and
unidentified references produce a neutral geometric estimate. Undo is visible
in both editing panels. The More menu contains four actions, and the tilt row
holds Square.

On the dirty `7daef56` tree, ProfileLocal / DebugRemoteLocal ran the five
requested suites and the analyzer warning regression on the iPhone 17 / iOS
27.0 `Centering Review 2026-11-11` simulator. The run had 123 passes, no failures,
and one opt-in benchmark skip. The T7 result is
`CodexBuilds/ScanStash-CenteringWorkflow-20261111/Focused.xcresult`.

The local Collector Tools build captured pending, confirmed, tilted, invalid,
missing, and selected-guide states at standard and maximum accessibility text
sizes. Simulator interactions verified live corner edits, one-tap Undo, corner
tap selection, the four menu actions, and Share gating after Confirm and photo
rotation. The captures are in the `Render/` directory beside the result bundle.

# 2026-11-11 — Direct corner and edge adjustment in Card Centering

The red card outline and cyan inner frame have independent corner handles.
Each corner moves in two axes with the drag magnifier and Undo. Edge slides and
turns use manual placement. Removed photo-edge and near-square snapping.

The isolated centering patch on `7daef56` passed all 58 selected tests in
`CenteringExportTests` and `CenteringReviewTests` using
`TradingCardScanner-ProfileLocal`, DebugRemoteLocal, and an iOS 27.0 simulator.
The T7 result bundle is `CodexBuild/CenteringManualDrag-20261111/VerifiedCentering.xcresult`.
Using the Simulator-only Collector Tools path in the isolated copy, dragged a
red corner, cyan corner and red edge on a retained photo fixture. Inspected the
magnifier during corner and edge drags and verified the guide positions after
release. The T7 captures are under `CodexBuild/CenteringManualDrag-20261111/Render/`.

Corner drag follow-up on the dirty `7daef56` tree: corners slide along the
photo bounds, keep the selected line active, and record Undo on the first
accepted change. On the iPhone 17 / iOS 27.0 simulator, dragged a red corner
past the left edge with the cyan right guide selected. Dragging farther past
the edge left the frame unchanged; one Undo restored the original and then
disabled. Inspected the synthetic fixture captures in
`CodexBuilds/ScanStash-CenteringCornerDragFollowup-20261111/Render/` on T7.
ProfileLocal / DebugRemoteLocal: 105 passed, zero failed, and one opt-in
benchmark skipped across `CenteringExportTests`, `CenteringNativePrecisionTests`,
and `CenteringReviewTests`. The result is `Focused.xcresult` beside `Render/`.

# 2026-11-11 — Lorcana catalog coverage

The English publisher census matched all 3,556 LorcanaJSON card IDs and
printed identifiers. The updated app bundle contains 3,251 reviewed printings
and 6,120 exact price mappings. All 1,749 original printing records survived
unchanged. The audit now checks known release numbers, source siblings,
finish declarations, and existing physical identity. See the
[Lorcana coverage audit](docs/audits/lorcana-coverage-2026-11-11.md).

# 2026-11-11 — Yu-Gi-Oh! catalog coverage and release verification

Replayed the bundled catalog from retained source and price captures on the
working tree at `7daef56`. The seed now contains 47,289 printings and 262
automatic families. It includes 696 European-English additions, 22 with
verified First Edition evidence, and the unnumbered Kaiba display promo.
Replay retained the prior printing identities and edition authority. Five
Konami checklists and the 13 regional inventories matched the regenerated
catalog within their checked scope. The 41 Python builder tests passed.

Browse now indexes search order once and cancels obsolete searches. The
publisher validates full catalog snapshots and signs their approval ancestry.
See the [catalog coverage workflow and evidence boundaries](docs/plans/yugioh_code_implementation.md#yu-gi-oh-implementation-and-verification).

# 2026-11-11 — Follow-up to the seven-commit review

Pokémon finish certification now rejects signed names that disagree with the
checklist for the same card ID. The derivation replays from the bundled source
when the reviewed hashes match and accepts the original checklist directory
through `--aggregate-baseline`. The retained captures reproduced all 4,104 card
rows and 36 resource hashes byte for byte. All 29 focused Python tests passed.
[Replay instructions](docs/audits/catalog-follow-up-2026-11-10.md#replaying-the-data).

Provisional scans share pending lookups and reuse the projected checklist. The
Macro check reports failed light commands for three seconds. The chart clears
scrub selection when its date range changes. The working tree based on
`501f14b` passed 251 selected tests with zero failures or skips in
`TradingCardScanner-ProfileLocal`, using DebugRemoteLocal with collector tools
enabled on an iOS 27.0 iPhone 17 Pro simulator. The result bundle is
`CodexBuilds/ScanStashReviewFixes-20261111.YyU1jM/Focused.xcresult` on the T7.
Physical Macro torch output still needs verification.

# 2026-11-11 — Pokémon checklist provenance and finish certification

The scanner rechecks provisional offline results on the next lookup, including
when the matching checklist installs during the first lookup. Finish review
now retains each capture revision and binds it to the audited minimums,
historical ledger, signed evidence, and vocabulary. The Cosmos Holo and
Ascended Heroes Reverse repairs verify the bundled resource path and bytes.

The Debug iOS 27.0 simulator run on the local `d1d7fb8` working tree passed
162 tests with zero failures or skips. The selection covered
`PokemonChecklistBrowseTests`, `PokemonFinishEvidenceTests`, `RetailVariantTests`,
`PokemonCatalogInvalidationTests`, and `CardGameForwardCompatibilityTests`.
The Launch Review simulator result is `PokemonProvenance-20261111/Catalog-Final.xcresult`
on the external build volume. The nine focused regressions also passed under
`TradingCardScanner-ProfileLocal` with DebugRemoteLocal on the same simulator.
That result is `PokemonProvenance-20261111/ProfileLocal.xcresult`.

Separately, 26 focused Python tests and the audited minimums check passed.
The retained Ascended Heroes comparison replayed for all 295 card rows, and
the retained generator reproduced the bundled evidence file byte for byte.
[Certification workflow](docs/audits/launch-review-2026-11-10.md#lr06--pokémon-singleton-certainty-requires-certified-coverage).

# 2026-11-11 — Macro hardware check in ProfileLocal

ProfileLocal exposes the Macro light check under Pro. The check uses Scan’s
Macro camera setup, pauses recognition and compares Off, Low and Medium. The
optimized `ReleaseLocal` simulator build from the working tree at `d1d7fb8`
opened the check and returned to Pro with Done on an iPhone 13 mini simulator.
The arm64 iPhone build passed with signing disabled after unattended signing
stalled. The paired iPhone was disconnected. Torch output and card readability
still need the physical check. [Manual checklist](docs/plans/scanner-low-light-plan.md#run-the-manual-check).

# 2026-11-11 — Camera lens shortcut in Scan

Added Macro and Standard to the existing scan-options menu on devices with
both lenses. The checkmark follows the confirmed input, and switching lenses
invalidates tracking while preserving duplicate protection. The toolbar keeps
its spinner in the second row when needed and summarizes multiple finish locks
at accessibility text sizes. The focused Debug run passed 234 tests. Rendered
iPhone and iPad fixtures confirmed the menu and the Settings selection. Scan
light awaits the Macro hardware check. The paired phone could launch over
Wi-Fi, but the debugger did not return the torch capability.
[Plan and verification](docs/plans/scanner-low-light-plan.md).

# 2026-11-11 — Rehearsed One Piece Hosting publication

Prepared the opt-in revision 1 publication job with a dedicated environment
and the existing shared Hosting concurrency group. The exact signed artifact
passed verification and the tampered hash probe failed. The read-only staging
rehearsal preserved every live catalog and price path and added the two One
Piece paths. Firebase supplies its reserved SDK initialization paths. All 12
restoration and pin-export tests passed. The isolated workflow change awaits
PR delivery and the protected One Piece Hosting environment.
[Publication instructions](docs/release/one-piece-production-setup-2026-10-23.md#protected-firebase-publication).
[Automation follow-up](docs/plans/release_followups.md#catalog-publication-automation--2026-11-11).

# 2026-11-11 — Verified and bundled signed One Piece revision 1

Run `42964299916` signed revision 1 after owner approval. The local verifier
matched the signed payload to the reviewed hash and app pin, and reproduced
the workflow manifest. Added the exact signed envelope to the app bundle. An
unsigned Release simulator build reproduced the envelope hash and read back
the production origin and pin with rollout disabled and writes off. All five
selected launch-review tests passed. Both live One Piece pointer checks
returned 404. Hosted publication and installed Release acceptance remain open.
[Artifact and verification](docs/release/one-piece-production-setup-2026-10-23.md).

# 2026-11-10 — Started protected One Piece revision 1 signing

Verified PR #21 is merged and GitHub `main` at `d1d7fb8` contains the exact
reviewed candidate, the production public pin and the test fixture corrections.
Started the One Piece signing workflow with the approved payload hash.
Validation passed. The owner subsequently approved the signing job.
[Signing run](https://github.com/Razorback2424/CardScanner/actions/runs/42964299916).

# 2026-11-10 — Corrected the remaining finish-certification test fixtures

PR #21's broad iOS check on `7a6223c` failed with seven assertions across four
methods. The newer local tree already contained the pricing fixture corrections.
Updated the missing-variants expectation to require a finish choice, and gave
the structural refresh fixture certified Normal coverage. All four affected
suites passed locally with 90 tests passed, one live-price skip and zero
failures, including the cache-reopen regression. Results are retained on the
External SSD result bundle: `CodexBuilds/CatalogGateFollowup/Focused.xcresult`.
Local `main` advanced to `676503a` during verification. GitHub `main` was
`f73d2e0` at that readback.
[Verification details](docs/audits/catalog-follow-up-2026-11-10.md#verification).

# 2026-11-10 — Validated and repaired the catalog findings

Corrected 3,831 historical Pokémon finish records, corroborated all 141 Delta
Reign cards, and held the remaining 72 historical identities. Fixed the Cosmos and Ascended
Heroes aggregate flags, scoped Browse refreshes and recovery, and stale
Pokémon cache reads. Refreshed the bundled Yu-Gi-Oh! tournament pack with 50
printings. Inspected the Collection and Portfolio Dynamic Type repairs.

The broad simulator selection passed 909 tests with three opt-in live checks
skipped. The unsigned device Release build contains the exact replayed data.
Production still serves verified Pokémon revision 22. Unsigned revision 23
is staged for protected review with the updated app finish evidence.
[Catalog follow-up](docs/audits/catalog-follow-up-2026-11-10.md).

# 2026-11-10 — Verified the One Piece solo signing approval policy

The owner enabled self-review for the One Piece signing environment. GitHub
readback confirms the owner is still required to approve the job and `main`
is the only allowed branch. After PR #21 merges, the owner can start the run
and separately approve the waiting signing job.
[Production setup](docs/release/one-piece-production-setup-2026-10-23.md).

# 2026-11-10 — Opened draft One Piece signing preparation PR

With explicit owner authorization, committed and pushed only the public
production pin and exact unsigned revision 1 candidate from an isolated SSD
checkout. Draft PR #21 is at `7a6223c`. Rebuilding from the retained inputs
reproduced the approved payload hash. All 46 package tests and both pin-exporter
tests passed locally. The public key differs from the configured production,
staging and owner review keys. GitHub One Piece, Pokémon, Magic and offline
ingestion validation passed. The iOS catalog job subsequently failed with
seven assertions across four methods on the earlier committed source.
The catalog follow-up records the newer working-tree verification separately.
Review, merge and protected signing remain pending.
[Draft PR](https://github.com/Razorback2424/CardScanner/pull/21).

# 2026-11-10 — Require a product and price pair for shared hosting

Feed validation rejects a marker-only index before staging files. The
regression reproduces the failure with a hosted feed and a staged replacement.
Two consumer fixtures now supply certified finish evidence for automatic repair
and exercise refusal when coverage is uncertified.

Verified against `f73d2e0` plus the working tree. All 28 offline feed and
hosting tests and the hosting configuration check passed. On the dedicated
iOS 27.0 simulator, 54 consumer tests passed and one live test skipped.
Results are on T7 at `CodexBuilds/PriceFeed-RequirePair-20261110/PriceConsumerFinal.xcresult`.

# 2026-11-10 — Prepared protected One Piece signing environment

After publication clearance, staged the exact unsigned revision 1 candidate
locally and rechecked its approval hash. The validation-only workflow passed.
GitHub readback confirmed required owner review, prevention of self-review,
the `main` branch restriction, and the public key ID variable. The owner
confirmed administrator bypass is disabled and supplied the public pin. GitHub
lists the signing secret, and the pin is in the local production configuration.
The candidate and pin are ready to merge for protected signing.
[Production setup](docs/release/one-piece-production-setup-2026-10-23.md).

# 2026-11-10 — Restored signed Pokémon revision 22

Restored the November 5 catalog namespace at 00:02 UTC on November 11. The
Firebase release retained 89 historical catalog files and all 1,338 files
from the active version. The origin and custom domain served the same verified
revision 22 envelope. The price index and both sampled feeds matched the live
bytes captured before release. The [launch review](docs/audits/launch-review-2026-11-10.md#revision-22-recovery-follow-up--2026-11-10)
records the release history and SSD receipts. The next routine publication and
app acceptance remain open.

Replayed the retained Pitch Black capture into a receipt-bound draft and
resolved Marshadow `040/084` with the reviewed Cosmos Holo blister printing.
Five rows still block certification. The unsigned One Piece revision 1
candidate hash matches its approval receipt.

# 2026-11-10 — Catalog certification and shared hosting review fixes

Bound finish reports to separate capture receipts so omitted market rows and
edited classifications block certification. The certifier and the app use the
same standard Pokémon finish vocabulary. A certified standard list preserves
the signed Jumbo acquisition option for Obsidian Flames Charizard ex while
Browse retains the standard Holo slot. Magic and price publication require the
existing Pokémon pointer, and shared restoration validates the active immutable
release and the published or replacement price feed.

Verified against `f73d2e0` plus the working tree on the dedicated iOS 27.0
review simulator. All 518 selected signed Debug tests, 38 offline script tests,
and 11 mocked workflow scenarios passed. The SSD result bundle is
`CodexBuilds/launch-review-followup-f73d2e0/Focused.xcresult`. The
[launch review](docs/audits/launch-review-2026-11-10.md) retains the owner
restore, One Piece activation, and finish data review gates.

# 2026-11-10 — Catalog recovery guard and Pokémon finish review

Moved four workflows to `macos-15` and made both Pokémon pointer reads require
explicit bootstrap on HTTP 404. Backed up and hash-checked the revision 22
candidate on the SSD. Fresh GETs confirmed 404 for the pointer and immutable
revision object and 200 for both sampled price feeds. CI evidence brackets the
namespace loss between the November 5 deploy and November 8 price publication.
The owner restore and signature readback remain open.

Added the bundled exact-finish coverage reader and the set reporting and
certification tool. Comparison of 24 recent bundled sets flagged 618 conflicts.
The Pitch Black draft includes four cited resolutions and evidence for six
outstanding rows. Zero bundled sets are certified. The full data review gates
removal of the existing incomplete-singleton resolver exception.

Verification against `680e868` plus this working tree includes 516 passing
signed Debug tests on the dedicated iOS 27.0 review simulator, an ordinary
Release simulator build and processed One Piece plist readback. The One Piece
keys read `disabled`, empty origin, empty pins and `NO`. The seven certification
tool tests, 23 feed and hosting tests and 12 pointer-guard scenarios passed.
The [launch review](docs/audits/launch-review-2026-11-10.md) records the gates
and SSD evidence paths.

# 2026-11-10 — Detailed reproduction for launch-review items 2 and 4

Added the [reproduction supplement](docs/audits/launch-review-items-2-and-4-reproduction-2026-11-10.md)
with exact Release readback, HTTP and selected-test instructions, expected
results, safety controls and closure criteria. Re-read retained passing test
receipts; no new build/app-test run is claimed. Fresh HTTPS checks reproduce
catalog-pointer 404 and sampled price-feed 200. The resolver's unverified
singleton can become catalogCertain / “Only variant printed.”
Corrected the earlier cross-printing Tropius comparison: Pitch Black 001 is not
30th-005; current code already overrides the reviewed 30th upstream flag.
That comparison is withdrawn from the audit and handoff. Existing app/test/
catalog/project source remains unchanged; no real wrong physical assignment is
claimed.

# 2026-11-10 — Independent launch review and implementation handoff

Completed a risk-weighted whole-app review against `2527c9b` plus the existing
dirty tree, without changing app, test, catalog, script or project source.
Fresh broad filtered Debug verification: 3,202 passed, two failed, 21 skipped;
four selected centering research checks also fail. The six distinct failures
separate one shipped initial-guide gate from five DEBUG research gates. Catalog
packages: 152 passed, one skipped. Debug/test and Release simulator builds pass.
Offline price-feed/hosting scripts: 23 passed; hosting configuration check passes.
Persisted collection/Undo/history, native CSV export/readback and import
preflight/cancel, real-photo centering reference/Done/export, listing JPEG/ZIP
output, iPad selection/rotation and large-text rendering were inspected.
Two accessibility layout defects and remaining launch prerequisites are in the
[review](docs/audits/launch-review-2026-11-10.md), with a bounded
[implementation handoff](docs/plans/launch-review-handoff-2026-11-10.md).
Artifacts/build data remain on T7 under `CodexBuilds/LaunchReview-20261110-Codex/`.
Existing phone review holdings and user source changes are preserved. No
physical-device, live paid-provider, archive or release acceptance is claimed.

# 2026-11-10 — Portfolio/detail daily movement consistency verified

Owned card detail now reads the selected period's portfolio contribution for
its impact summary and historical copy breakdown. The independently labeled
JustTCG chart retains its provider values and shared current quote. A single
anchor close plus live updates no longer hides proven movement. Regression
coverage exercises the reported $1.16 → $1.65 / +$0.49 scenario, multiple copy
counts and flat/unavailable chart rendering at standard/accessibility text.
Target route: `CardDetail / price-chart-portfolio` on an isolated simulator.
Done criteria: matching impact, explicit chart provenance, no conflicting flat
movement claim, readable text and passing focused/neighboring regressions.
Verified against `2527c9b` plus the dirty working tree, Debug arm64 on an isolated
iPhone 17 Pro / iOS 27.0 simulator. Nine focused tests passed. The related
selection passed 249 tests with zero failures and one opt-in aged-store
performance baseline skipped (`PERF_BASELINE=1`). Selected classes and artifact
details are in [the chart authority](docs/plans/price_history_chart_plan.md).
Inspected flat/unavailable-history render attachments at standard/maximum
accessibility text, full-route captures and the final recapture: matching
impact and historical quantity, explicit provider provenance, readable summary,
and no conflicting flat-movement claim. Artifacts remain on the external T7 in
`CodexBuilds/PortfolioMovement-20261110/`. Documentation links and
`git diff --check` pass. No device, provider or release gate is closed.

# 2026-11-10 — Grade and finish review verified

Reproduced F16 with a focused baseline: all 18 contradictory word/number probes
were accepted, including `PSA GEM MT 1`. Added grader-specific numeric bounds.
H1 now loads exact card finishes and validates their membership inside the
serialized history correction. H2 keeps missing prices informational, wraps tile
diagnostics, omits current-only charts and duplicate single-copy totals, and
places catalog Undo above the content. Final checks also preserve hyphenated
set IDs/imported catalog aliases and catalog-supplied finish labels.

Final affected run: 270/270 passed, Debug arm64 on iPhone 17 Pro / iOS 27.0.
Reconciliation with the broader and signed-neighbor runs gives 734 distinct
passing app methods. Two unsigned-host Keychain setup failures pass in the
signed 142-test scanner rerun. Direct UI runners that lingered after case
completion were stopped; separate build-for-testing/test-without-building
with verbose diagnostics disabled exits zero and produces the final receipt.
Fresh catalog packages: 152 passed, one opt-in live CDN check skipped.

Inspected normal/maximum-text tiles and editor success/failure states, one-copy
and two-copy detail, and Add/Undo. Failed banner wrapping and compressed history
text found in the screenshot loop are fixed and recaptured. HIG passes this
inspected scope. Existing review data and concurrent portfolio changes are
preserved; no commit, push, physical-device or release acceptance is claimed.
Evidence and remaining gates: [grade/finish receipt](docs/plans/release_followups.md#grade-and-finish-review--2026-11-10).

# 2026-11-10 — Follow-up launch review local fixes verified

Separated entitlement-free storage (`NO_CLOUDKIT`) from local owner/review
configuration. Final Release simulator flags contain only `NO_CLOUDKIT`; its
binary/resource readback excludes the One Piece owner bootstrap, preference/file
markers and resource directory, with Debug as a positive control.

Scan receipts/review now distinguish a failed/unperformed price check from a
provider-confirmed missing quote. Pending review preserves the saved-card state.
The scanner offers Open Settings and explains multitasking interruption recovery.
Maximum Dynamic Type initially clipped the new action; the final layout scrolls
the message while keeping its button visible. Settings shows version/build,
renames Collection Diagnostics and hides sync diagnostics in the local build.

Final selected Debug simulator run: **303 passed, six expected storage/CloudKit
skips, zero failures** across eight classes. A separate final-source Release
simulator build succeeds. All 410 source/build-setting fingerprints match across
the final tests/readback. Inspected price success/failure/no-quote screenshots,
normal and maximum-text camera recovery, multitasking guidance and Settings.
HIG gate passes this inspected scope; device/VoiceOver acceptance remains open.
The initial DEBUG-hook compile error was corrected before testing; the first
Release tool timed out waiting, while its retained log records a passing build.

Recorded the owner's paid JustTCG selection and checked published paid-tier
terms. Exact tier, active subscription, backend/quota setup and no-customer-key
integration remain open. Rechecked the production Pokémon pointer: HTTP 404.
Documented the five DEBUG-only centering research gates separately from the
unaccepted shipped initial-guide accuracy gate; tests/tolerances are unchanged.
No singleton audit, device session, purchase acceptance or publication was claimed.

Existing user changes are preserved. Evidence remains on the external SSD under
`/Volumes/T7/CodexBuilds/LaunchReview-20261110/`; see the
[complete scope and verification receipt](docs/plans/release_followups.md#follow-up-review-remediation--2026-11-10).
No commit, push or launch-gate closure was performed.

# 2026-11-09 — Four uncommitted-review regressions corrected

- An offline identity-only add preserves the existing exact marketplace handle;
  authoritative metadata refresh can still replace or withdraw a mapping.
- Post-commit pricing can use the configured fallback after catalog transport
  failure or an empty pricing payload. Cancellation, unsupported pricing,
  identity failure and missing approved mappings remain terminal.
- An open scan review reads its quote and pending flags from the same current
  session item. Empty holdings retain recorded portfolio history and range
  controls; first-card guidance waits for a loaded, empty history result.
- Five new regression methods cover these paths, including successful/failed
  rendered review completion and empty-portfolio states. Focused verification:
  **29/29 passed**, Debug, dedicated iOS 27.0 simulator, `aad6bd6` plus the dirty
  working tree. The initial screenshot assertion had an incorrect text-case
  expectation; it was corrected before the passing rerun.
- Inspected final synthetic PNG attachments: `$12.50` and unavailable review
  states, zero holdings with recorded history, and true first launch. HIG gate
  passes this inspected scope: native controls, clear states, preserved layout
  and no extra interaction. No physical-device or provider acceptance claimed.
  Results and screenshots stay on the external SSD.
- Final split regression selections pass **514/514**, zero failures or skips:
  all 142 `ScannerViewModelTests` plus 372 neighboring cases across 12 suites.
  The 29 focused cases overlap this selection. An earlier combined run ended
  with test-host SIGKILL and a failed relaunch; the interrupted test passed in
  isolation, followed by both complete split reruns. This is selected-suite
  simulator evidence, not a complete-target or release certification. Details:
  [release follow-up](docs/plans/release_followups.md#four-uncommitted-review-regressions--2026-11-09).

# 2026-11-09 — Launch-review fixes and verification

Implemented post-commit pricing for offline scan matches, explicit pending-price
presentation, exact owned marketplace handles and guarded refresh backfill,
keyless history explanation, raw-detail finish correction, first-launch guidance
and local-storage Release configuration. Privacy/support URLs remain blank at
the owner's explicit request. Commercial provider integration remains a launch
prerequisite; singleton auto-resolution is unchanged and is not certified as
exhaustive physical evidence.

Scoped Activity reads preserve cross-position correction/reversal lineage.
The retained 1,500-card SQLite case improves from 94–100 ms to 20–24 ms on the
simulator. Combined regression: 624 executed, 622 passed, two existing skips,
zero failures. Navigation follow-up passes 104/104; accessible detail-layout
follow-up passes 10/10. These overlap and are not a complete-target run.

UI loop targets `FirstLaunch`, `TrustScanReceipt/price-pending`,
`CardDetail/price-chart-keyless` and `TrustCardDetail/uniqueInCatalog`.
Inspected clear next actions, pending/configuration states, text wrapping,
accessible range controls and correction navigation; the scan action reaches
the scanner and its permission handling. Initial opening-screen captures are
not final-state evidence. Build products and verified artifacts are kept off
the repository on the external SSD. See the [dated verification and remaining
gates](docs/plans/release_followups.md#launch-review-remediation--2026-11-09).

# 2026-11-09 — Commercial pricing launch prerequisite (documentation only)

- Amended the [launch contract](docs/release/launch-contract.md) to require an
  appropriate app-funded commercial pricing API for launch, likely paid JustTCG
  or Scrydex. Promised history charts, graded prices and sealed prices must work
  without a customer provider account, subscription or API key.
- Added S09.07 (86 total requirements) and tied the prerequisite to J06/G07:
  provider/coverage selection, active paid entitlement and usage rights,
  recurring cost/quota budget, protected credentials and no-key distribution
  acceptance. These remain open product/licensing prerequisites, not a newly
  observed runtime bug or a completed integration.
- Verified current BYOK against `PriceVendorCredentials`, `JustTCGTransport`
  and Settings; checked the published JustTCG commercial-use terms and Scrydex
  terms on 2026-11-09. Reconciled the shared-cache proposal, documentation map
  and audit. No app code changed, provider selected, subscription purchased or
  infrastructure created; no release gate closed.
- Markdown file links and anchors validate across the five changed documents;
  the contract has 86 unique requirements, 12 journeys and nine gates.
  `git diff --check` passes. No app tests run for this documentation-only change.

# 2026-11-09 — Launch contract adopted (documentation only)

- Validated the owner-supplied launch contract against `df6d4c0` and the
  current working tree: all 76 named source files and 36 named test suites exist;
  platform declarations, test counts, six open centering gates, disabled One Piece
  production rollout/writes, `ReleaseLocal`-only purchase bypass, empty
  privacy/support URLs and photo-draft retention scope match the repository.
- Adopted it as [`docs/release/launch-contract.md`](docs/release/launch-contract.md)
  with all 85 requirements (S01–S17), J01–J12 and G01–G09. Archived the
  contradictory free-only go/no-go framework to `docs/legacy/` with a pointer at
  its old path.
- Recorded known failures: S04.01 (One Piece), S12.05 (centering acceptance),
  S15.05 (version/build only inside the diagnostics export, found during
  validation) and S17.03 (unpublished links). No code changed; no gate closed.
- Markdown links in changed documents validate; `git diff --check` passes.

# 2026-11-09 — ProfileLocal startup credential read

- The owner reports another 804 ms on-device startup hang in ProfileLocal with
  optional pricing fallback enabled. The console excerpt has no stalled stack;
  its persisted catalog load and HTTP 404 do not attribute that hang.
- Moved the startup pricing-availability credential-presence read off the main
  actor. Newer availability checks and price-refresh queues supersede old work;
  cancellation and disabled fallback prevent stale publication. No credential
  content is changed or logged.
- Added synchronous `Startup` console timings for startup service construction
  and the credential read, including optimized builds. The
  [hang inspection plan](docs/plans/hang-inspection-plan.md#on-device-804-ms-startup-follow-up--2026-11-09)
  records stages, interpretation and the separate catalog-refresh failure.
- Focused DebugRemoteLocal simulator verification: **37 passed, zero failed**,
  including four new credential/lifecycle regressions and all eight launch worker
  cases. The injected blocked read runs with `main=false`. Device rerun and
  incident attribution remain open; no physical-device performance or release
  acceptance is claimed.

# 2026-11-09 — Startup database blockers and export timing

- Moved production storage opening and legacy probing off-main while retaining
  serialized opens, Cloud readiness ordering and generation checks for delayed
  successes and failures. Magic migration now passes only the container into an
  explicitly concurrent phase; empty exact-ID work skips the treatment catalog.
- Moved portfolio epoch/close transactions to the dedicated background model
  executor. Main-actor presentation follows persistence, respects obsolete
  storage and preserves live price deltas received during the save.
- Added privacy-safe `CSVExport` console timings and performance markers for
  preparation, fetch/filter/sort/format/assembly, serialization, picker lifecycle
  and cleanup. Each operation carries one opaque ID into its FileDocument.
- Final focused/expanded simulator selection: **255 passed, 7 skipped, zero
  failed** (262 cases), DebugRemoteLocal on iPhone 17 Pro / iOS 27.0. An initial
  queued-container test hit a yield-count completion wait; bounded asynchronous
  completion helpers fix the test timing assumption, and the complete selection
  passes. Native picker UI automation remained unreliable; device timing and
  save/cancel verification remain open.
- Scope, diagnostics instructions and evidence are in the existing
  [hang inspection plan](docs/plans/hang-inspection-plan.md#startup-and-unpriced-export-implementation--2026-11-09).
  No physical-device, provider, CloudKit, full-target or release gate is closed.

# 2026-11-09 — Automatic market-feed refresh repaired

The 8 November scheduled publication failed on a timeout while unnecessarily
downloading the old price namespace. Pushed the focused publisher/workflow repair
as `950236b` and runner follow-up `91f9491`, preserving unrelated workspace edits.
Publication stages a complete validated replacement before catalog restoration,
retries transient reads twice, runs every six hours, and renews twelve-hour-old
captures only by fetching upstream again. Freshness checks protect publication
and readback; the active workflow uses an explicit supported Intel runner.

Restored the validated feed through existing local Firebase access while the
hosted ARM runner was queued. All 2,367 One Piece mappings and 59,965 Yu-Gi-Oh
edition mappings match product/name/number identity; 58,275 Yu-Gi-Oh lanes have
amounts and 1,690 lack them. ProfileLocal's optimized ReleaseLocal simulator build
passes. Three ProfileLocal test-action cases pass, including live checks for both
games; all 23 publisher/preservation Python tests pass. The repaired hosted
workflow publishes successfully and verifies all 1,335 feed files from the
production origin. Automatic publication remains enabled every six hours.
[Authority](docs/plans/documentation_audit.md#2026-11-09--automatic-market-feed-refresh-reliability).

# 2026-11-09 — Remaining centering failure investigation

Investigated all six persistent methods using native-mapped overlays, enlarged
source pixels, reference/candidate tracing and named timing stages. Starting
Town's historical annotation and supplied-layout probe target different
rectangles; neither was edited. Foil Gengar's missing bottom seed remains about
88 px from registration, beyond the unchanged 24 px gate. Prismatic Pikachu's
right edge remains 11.949 px from frozen observations, beyond the unchanged 4 px
limit. The four historical initial-guide misses also reproduce unchanged.

Removed redundant registrations from the DEBUG paired-reference path by passing
the selected immutable quad through private helpers. The direct Spinerock entry
registers once instead of five times, with every observation, margin, local
share and seed exactly equal to the pre-change attachment. This does not affect
Release routing or establish an end-to-end speedup. Timing still fails its
existing maximum, with substantial unrelated-photo variability; budgets remain
0.8 s upper median and 1.5 s maximum. No accuracy tolerance, annotation or manual
reporting guard was relaxed. The
[current centering ledger](docs/audits/centering-guided-repair.md#six-remaining-failures-focused-investigation--2026-11-09)
contains the investigation, diagnostic correction and external T7 evidence.

Final focused verification: **26 executions, 23 distinct methods; 17 distinct
methods pass and the same six acceptance methods fail**, with no new failed
method. All affected native-transfer and fallback controls pass. The 34-photo
development-library check still fails only its expected Foil Gengar membership
and four-versus-five count. Results are `CenteringRegionReuse.xcresult` and
`CenteringTransferRegression.xcresult` under T7
`ScanStash_ReadOnly_20261109/`. Added local links/anchors validate and
`git diff --check` passes. This was focused simulator verification; no new
full-target, physical-device or release-readiness claim. No commit or publication.

# 2026-11-09 — Full-checkout tests and regression fixes

Ran the unfiltered, signed Debug simulator target on `dd48a5f` plus the existing
refinement diffs: **3,195 passed, 32 failed, 21 skipped** (3,248 cases).
All three catalog package suites also completed: **152 passed, one skipped,
zero failed**. Investigated every failure group; the simulator shutdown was
owner-confirmed, and a permission overlay explained the missing active scenes.

Fixed CSV replay's staged read-through identity repairs without moving replay
recognition ahead of validation; repeated isolated imports no longer trip the
Debug unsaved-write assertion. Resolved Pokémon cache entries retain underlying
finish evidence rather than signed overlays, and generation 3 discards earlier
flattened entries. Disabled camera capture remains disabled across foreground
callbacks, preserving the synthetic/review workflow and its pending decisions.
No ownership schema, dependency or purchase authority changed.

Corrected three demonstrated test assumptions: card-fit coordinates in canvas
pixel probes, back-only fixtures in a profile-branch diagnostic, and SwiftData's
additional save-notification metadata. Cache fixtures track the new derived
format. Accuracy thresholds, annotations, reporting guards and timing budgets
are unchanged. The final-source broad rerun reports **3,174 passed, two failed,
21 skipped** across 3,197 cases, including all 136 scanner view-model tests.
The remaining two failures are existing centering accuracy gates. The two long
research classes completed in the unfiltered baseline; their failed/interrupted
cases are checked separately, not counted as a green full-target rerun.

All five failed/interrupted pilot cases were subsequently rerun: the interrupted
Prismatic library case passes, three accuracy checks still fail, and the
assisted-reference latency budget still fails in a fresh host (upper median
0.963 s, maximum 2.393 s). Together with the two broad-run accuracy failures,
six centering gates remain open. The injected-reference timing route is
DEBUG-only. No algorithm, promotion criterion or budget was changed to conceal
these failures; device profiling remains necessary for Release performance.
Result-tree reconciliation accounts for all 32 original failures: 26 pass on
final source, six still fail, and none were left unrerun.
Final unsigned ARM64 Release simulator compilation passes with no compiler
errors. Added documentation links/anchors validate and `git diff --check` passes;
production source is unchanged since final test verification.

Detailed findings, risks and verification are in the
[fix record](app_review_fix_plan.md#full-checkout-regression-investigation--2026-11-09).
Build data and result bundles use the T7 SSD. No commit, publication, device,
provider, CloudKit, archive or release acceptance is claimed. Privacy/support
URLs remain owner-deferred until final launch preparation.

# 2026-11-09 — Production refinement fixes

Implemented the six focused findings from the source-wide refinement review.
Retry Save preserves the original catalog/quote timestamp. Automatic collection
intake no longer waits on optional Pokémon image discovery; signed/payload images
remain immediate, Collection retains its existing exact metadata enrichment,
and read-only presentation retains artwork recovery and durable image caching.
Browse presents card identity before supplemental TCGCSV prices, retaining quote
provenance and offline evidence. Unowned-card price lookups skip collection
projection rebuilds. Sealed additions can proceed during the latest Undo banner,
with active-write/undo guards retained. The shared photo level indicator maps
device gravity into the current interface orientation.

No schemas, dependencies, ownership rules or purchase access rules changed.
Affected-scope signed Debug simulator verification: **383 passed, 0 failed,
1 existing live-provider skip**. After extending the same nonblocking policy to
explicit historical printing choices and recovery, the final scanner/catalog
rerun passed **223 tests, 0 failed, 0 skipped**. The complementary expanded run passed **468
tests, 0 failed, 1 existing live-provider skip** before the final artwork-cache
refinement. Regression coverage includes retry timestamp preservation, content
loading without price-source requests, offline quote provenance, missing-artwork
intake, retained read-only artwork recovery/cold-cache persistence, scanner
workflows, normalization, ownership history and all four level orientations.
An initially incomplete new artwork fixture was corrected before the final pass.
Build data and result bundles are on the external T7 SSD. This is selected-scope
simulator evidence, not full-suite, device, provider, archive or release proof.

Privacy/support URLs remain explicitly owner-deferred until final launch
preparation, as recorded in the
[release follow-ups](docs/plans/release_followups.md#owner-deferred-launch-links--2026-11-08).
Physical-device level directions, camera cadence/thermal behavior, large-store
latency and native-detail slider performance remain measurement gates; no
speculative optimizations were introduced. Nothing was committed or published.

# 2026-11-08 — Ownership and purchase refinement fixes

Implemented the third review's two High and two Medium findings, preserving all
60 pre-existing modified files. Non-raw CSV imports reject incompatible explicit
keys and existing owners before merges or replay recognition, while preserving
legacy and bound/unbound round trips. Both authenticated pricing clients reject
redirects before forwarding API keys. Purchase feedback follows accepted
ownership reconciliation and clears obsolete pending/error feedback, including
approval arriving before the purchase call returns. Sale totals accept localized
decimal digits while retaining exact checked cents arithmetic.

Final affected-scope Debug simulator verification: **572 passed, 0 failed,
2 existing skips** (574 executed). The real loopback redirect test covers both
clients, five redirect statuses and same/cross-host destinations, with a positive
control for synthetic-key forwarding. Controlled purchase races, pending
approval, purchase/restore/refund/photo ZIP, rejected-import store digests,
failed-row retry, ownership/history and localized digit regressions pass.
Skips are the opt-in aged-store benchmark and a local StoreKit interruption
fixture that supplied an entitlement before issue resolution; sandbox
interrupted-purchase acceptance remains open. Final unsigned ARM64 Release
simulator compilation passes with zero errors and the same 11 existing production
warnings. Build data uses the external SSD. Local documentation links and
`git diff --check` pass; no source changed after final verification.

The opt-in metrics host probe does not justify changing retention or durability.
Catalog peak-memory and rendered inspection gestures still require representative
device evidence; no speculative changes were made. No schemas, dependencies or
purchase access rules changed. Nothing was committed or published. Privacy/support
URLs remain owner-deferred until launch preparation. Scope, investigation results and
verification are recorded in the
[fix plan](app_review_fix_plan.md#ownership-and-purchase-refinement--2026-11-08).
This does not certify the full suite, physical devices, CloudKit, providers or
release readiness.

# 2026-11-08 — Additional workflow refinement fixes

Implemented the additional review's two High and five Medium findings on
`304328e` plus the existing uncommitted refinement/marketplace work. Listing
JPEGs remove private metadata while preserving compressed pixels, color and
orientation. CSV imports reject contradictory raw keys and incompatible owner
merges before replay detection; legacy/treatment aliases and certified round
trips remain covered. Centering and asking-price inputs require complete,
localized finite decimals; asking-price comparisons also reject unrepresentable
percentages. Valid market history survives derived-cache write failures.
Portfolio economic-day labels use the pinned timezone without changing event
timestamps or calendar/locale preferences. CSV preparation shows reading state
and disables repeat selection, with the existing generation/request fences.
Centering analysis cancels when its model is released.

Final affected-scope simulator verification: **614 passed, 0 failed, 2 skipped**
(the existing opt-in native-refinement and aged-store benchmarks). The expanded
selection required correcting two accounting fixtures whose keys contradicted
their provider IDs; all accounting assertions remain, with explicit import-success
checks added. Metadata tests now compare identical decoded pixels/color instead
of retaining private source bytes. Temporary synthetic probes were removed after
measurement; no permanent diagnostics, dependencies or schema changes were added.
The native ARM64 Release simulator build passes with zero errors and the same
11 previously recorded production warnings. Build data is on the external SSD;
`git diff --check` and local links in these new entries pass.

Simulator measurements do not justify replacing the CSV parser, weakening row
durability, adding another image cache or rewriting export scheduling. Device
crop/export latency, large-photo memory pressure, thermal behavior and interactive
file-picker/travel/accessibility checks remain open. Privacy/support URLs remain
owner-deferred until final launch preparation. Verification history, measurements,
acceptance boundaries and the final Release compilation result are tracked in the
[fix plan](app_review_fix_plan.md#additional-workflow-refinement--2026-11-08).
No commit, push, archive or release acceptance is implied.

# 2026-11-08 — Production refinement fixes

Graded refresh now commits binding and complete price/ownership history in one
serialized checkpoint, revalidating the exact owner after network I/O. Removed
owners retain their history, and rejected quotes roll back the binding. The
obsolete split patch and price-only enqueue wrapper are removed. Exact price
keys now select graded owners, avoiding arbitrary matches by shared vendor handle.
Sealed Add preserves provider retrieval dates through saved Browse pages,
including the legacy page-envelope date, instead of creating fresh check evidence.

Scanner writes avoid a second repair lookup; quantity reads no longer stage
history mutations. Magic pages retain confirmed no-USD answers for the existing
negative-cache period, while newer saved prices supersede older saved gaps.
Catalog identity folding is locale-independent, while
price-filter input supports localized decimals/digits and rejects invalid ranges.
Scanner prices show stale raw quotes and their real source, graded acquisitions
record scan provenance, and scanner feedback honors Reduce Motion.

The expanded affected simulator selection passes 702 distinct methods without
failures or skips. The 162-test graded/pricing/surface recheck and the final
95-test Browse/cache selection also pass without failures or skips. The final
unsigned ARM64 Release simulator build passes with zero compiler errors;
existing concurrency/closure warnings remain. Host catalog checks pass 88 tests
with one opt-in live CDN
check skipped. Existing marketplace/feed edits are preserved; nothing is committed
or published. The owner explicitly deferred privacy/support pages and URL
configuration until final launch preparation, recorded in the
[release follow-up](docs/plans/release_followups.md#owner-deferred-launch-links--2026-11-08).
Device performance, visual polish and release acceptance remain separate gates.
[Implementation and evidence](app_review_fix_plan.md#production-refinement-fixes--2026-11-08).

# 2026-11-07 — Yu-Gi-Oh current pricing verified

Yu-Gi-Oh uses the same daily feed restored during the One Piece repair. Checked
all 59,965 supported product/edition mappings against the published artifact:
58,261 have market amounts, 1,704 have no amount, and no product/name/number
mismatches were found. The public custom-domain feed index matches that artifact.

All 62 focused pricing, catalog, resolution and scanner/import workflow tests
pass, including real Price Check requests for Unlimited, Limited and 1st Edition,
two Rescue Cat artwork variants, and a missing First Edition quote that must not
borrow the Unlimited amount. Two historical/offline tests initially failed
because they implicitly used the now-active live feed; they now explicitly use
the bundled source. A temporary-receipt-gated live test retains the provider
acceptance coverage. No additional app pricing implementation change was needed.
Existing installations still need the shared endpoint's new build. No physical
device, CloudKit or release acceptance is claimed.
[Authority](docs/plans/documentation_audit.md#2026-11-07--yu-gi-oh-daily-price-verification).

# 2026-11-07 — One Piece market feed restored

One Piece Price Check was blocked by an empty shared feed URL and an unpublished
price namespace, despite correct scan/catalog identity. Configured the app's
reviewed daily feed endpoint, published the prepared production feed with owner
approval, and enabled `MARKET_PRICE_FEEDS_ACTIVE` for daily publication. The new
daily artifact validates all 2,367 existing One Piece mappings with exact product,
number, finish and USD prices. The other 123 verified catalog printings still
lack reviewed mappings; this repair does not invent those associations.
The publication workflow completed successfully, including complete feed readback.

Focused simulator verification passes 158 tests with two opt-in live checks
skipped. A separate live Price Check test passes against the production custom
domain for OP01-120, OP05-119, ST01-012 and EB01-001. The initial shared build
directory was locked; isolated SSD verification then exposed an old purchase-link
fixture without its required market mapping, corrected before the clean rerun.
All 16 publisher/hosting-preservation Python tests and the hosting configuration
check pass. Installed apps need a new build to receive the endpoint setting.
This is simulator/provider evidence, not physical-device or release acceptance.
[Authority and publication](docs/plans/documentation_audit.md#2026-11-07--one-piece-price-feed-activation).

# 2026-11-07 — Exact TCGplayer product links

The shared marketplace action now opens only an exact TCGplayer product URL.
Reviewed One Piece, Lorcana, and Yu-Gi-Oh product mappings reach resolved card
details and newly collected rows; existing Magic and Pokémon exact links remain
available. Detail, Price Check, scan review, and collection surfaces omit the
action when product identity is unresolved, including loading and failure
states. No search URL is offered. Focused simulator link, variant, and detail
rendering tests passed 69/69; the final link and adapter mapping rerun passed
20/20. These are simulator checks, not live marketplace or device acceptance.

The edge-case follow-up rejects malformed product IDs and non-product provider
URLs, uses conflict-aware Pokémon product extraction, and prevents incomplete
finish mappings from selecting a product. Withdrawn/replaced catalog mappings
now clear or replace stale stored product IDs through both metadata paths.
Magic detail backfill uses its selected finish, including separate etched IDs.
The broader simulator selection passed 116/116; after the final metadata and
backfill changes, 29/29 link, normalization, and structural refresh tests passed.
Saved-only identities require a catalog refresh to reconcile withdrawn mappings.

# 2026-11-07 — Squirtle bottom edge retained for review

Reviewed native source pixels and found that the earlier frozen bottom path
follows the fading dark band, while a competing path follows the end of the
visible textured surface. A clipping-aware, explicit DEBUG candidate retains 44
of 61 observations and appears as an unidentified edge for comparison; existing
guides, certainty and confirmation are preserved. A synthetic printed stripe
can imitate the cue, so it is not an automatic cut. Two focused native tests and
the existing Magic-back transfer test pass. The complete Squirtle measurement
and physical-cut identity remain unresolved.
[Evidence](docs/audits/centering-guided-repair.md#squirtle-shadow-contact-alternative--2026-11-07).

# 2026-11-07 — Design evidence combined with boundary fragments

Combined existing reference-profile and multi-candidate photo evidence without
selecting a boundary or changing app behavior. Dewott's reviewed bottom candidate
agrees at 34 profile stations, with one unsupported; Squirtle has 15 middle-only
profile stations and two agreeing candidates that diverge elsewhere. Five focused
controls and source/output guards pass; ±8 px reference translations retain the
same supported stations and comparisons. A separate full-silhouette experiment
passes simple controls but switches with the seed when the physical cut is hidden;
it is rejected. Next investigate selective native Dewott printed-path transfer
and separately resolve its physical cut. No automatic pass or calibrated physical
accuracy claim is added.
[Evidence](docs/audits/centering-guided-repair.md#reference-fragment-corroboration-and-silhouette-stop--2026-11-07).

# 2026-11-07 — Multi-candidate prototype tested offline

Added a review-only research prototype retaining multiple transitions, fitted
lines/curves and explicit inferred gaps. Six known-geometry controls pass; an
initial curve suppression failure was corrected. Squirtle's supported curve
matches 40 frozen points within four pixels, Dewott has a strong border candidate,
and three previously working sides match 131 frozen points. Divergent false and
partly mixed candidates remain, and a competing Squirtle bottom cut changes the
conditional top share by 1.624 percentage points. No automatic choice, app or
reporting behavior changed. Next investigate full-image boundary identity.
[Evidence](docs/audits/centering-guided-repair.md#multi-candidate-prototype-tested-identity-remains-open--2026-11-07).

# 2026-11-07 — Supported segments inform line proposals

Tested connecting supported points instead of discarding a whole side. On
Squirtle's nine-station gap, a bridge differs by at most 0.880 px from six later
same-photo observations. Dewott's robust bottom line retains 49/56 candidates
and excludes points on the card number; the photo crop supports the proposal.
A synthetic wrong edge nevertheless fits 61/61 points perfectly and passes the
experimental material gate while missing the actual cut by 24.964 px. Preserve
observed/inferred distinctions and develop independent identity checks before
automatic measurement. No new accuracy pass or reporting change.
[Evidence](docs/audits/centering-guided-repair.md#supported-segment-line-proposals-and-dewott--2026-11-07).

# 2026-11-07 — PRE region trials reject; Dewott review started

PRE's right-side uniform-border and wider RGB-region trials support 0/61 and
4/61; both reject with previous geometry and limits unchanged. The next existing
development capture, Dewott `IMG_0795`, registers to a provider image with
883 inliers across four quadrants but no bottom-fifth matches. Its photo edges
remain unverified; no automatic pass or production change is claimed.
[Evidence](docs/audits/centering-guided-repair.md#prismatic-pikachu-region-trials-stopped-dewott-selected-next--2026-11-07).

# 2026-11-07 — Squirtle native physical transfer stopped

The first native diagnostic failed on an unavailable bottom cut; the follow-up
recorded available sides but is not an accuracy pass. Printed top/right and all
physical sides remain incomplete. A synthetic stronger interior rule causes the
offline background tracker to return 61 points per side 24.964 px inside the
known cut. A stricter border-consistency gate rejects the bottom at 29/61. The
offline paths remain provisional; no tracker is promoted or threshold relaxed.
Move to another failing card. Reporting still requires confirmation.
[Evidence](docs/audits/centering-guided-repair.md#squirtle-native-transfer-stopped-on-physical-edge-identity--2026-11-07).

# 2026-11-07 — Squirtle selective foil paths supported offline

Preserved existing supported edges and added a conservative photo-border chroma
test for missing right points. The measured-span gap falls from nine to three;
all eight paths pass offline support, with 334 points frozen for native transfer.
Right-only reference shifts of ±8 px move shared points at most 0.0072 px and
leave paired support intact. Synthetic ambiguity and difficult stronger-neighbor
cases reject. Native and automatic acceptance are still pending; timing work
remains deferred and reporting requires confirmation.
[Evidence](docs/audits/centering-guided-repair.md#squirtle-selective-foil-boundary-research--2026-11-07).

# 2026-11-07 — Magic native selective repair accepted; Squirtle remains partial

The opt-in DEBUG family repair passes two focused methods: 344 frozen photo
positions within four pixels (worst 2.507), other 33 development outputs exact.
Printed support 40/60/60/48, physical 61 each; shares 45.044967/51.759939%.
Twelve validated transfers plus PRE partial now select; reporting still requires
confirmation. Run timing upper median/max 0.994/7.431 s recorded and optimization
deferred. Squirtle's cut-anchored border and wider region trials reject with 5/61
and 9/61 right positions. Next investigate foil texture and neighboring rules;
all 44 acceptance, independent physical calibration and production provisioning
remain open. [Evidence](docs/audits/centering-guided-repair.md#magic-selective-native-repair-and-squirtle-follow-up--2026-11-07).

# 2026-11-07 — Magic bottom recovered offline while preserving stronger proposals

Complete offline paired support now passes for IMG_0810. Existing detector
left/top/right proposals are locally refined; the bottom uses region identity
anchored to observed physical cuts. Printed support 36/61/61/47, shares
45.000088/51.765894%; 344 source positions frozen for native transfer. Bottom
±8 px seed perturbations retain the same 47 positions to numerical precision.
Stopped wider averaging that followed a wrong interior rule, the replacement
left identity route and publisher registration. No app changes, native run or new
automatic pass. Next selective native transfer; reporting remains confirmation-gated.
[Evidence](docs/audits/centering-guided-repair.md#magic-selective-paths-recovered-offline-native-transfer-next--2026-11-07).

# 2026-11-07 — Shared Pokémon backs pass automatic selection; Magic bottom remains partial

Added opt-in native printed continuity and a shared provider reference. Both backs
pass 742 physical/printed comparisons, worst 0.786 px, and automatic selection in
the DEBUG library. Other 32 development results are exact; two final methods pass.
Twelve selections include eleven validated transfers plus PRE partial. Timing
0.923/4.859 s is recorded/deferred. Magic-back physical paths are supported; bottom
gradient/region trials remain rejected for insufficient support or an excessive
gap. Next spatial texture/border-region evidence, preserving all accepted paths.
Reporting still needs confirmation; all 44 and default provisioning remain open.
[Evidence](docs/audits/centering-guided-repair.md#shared-pokémon-backs-automatically-selected-magic-seam-isolated--2026-11-07).

# 2026-11-07 — Shared-back physical paths pass; continuity retained for printed edges

One focused native method passes with zero failures/skips: 376 frozen physical
positions across two Pokémon backs agree within 0.649 px. Offline printed paths
support paired measurements, with scalar/color shares differing by at most
0.011 pp. Publisher-profile transfer and simpler isolated-gradient searches fail;
both stopped without relaxed thresholds. Next native continuity-assisted printed
paths and full paired validation before shared-design automatic integration.
No new whole-card automatic pass or default detector change. Timing remains
recorded/deferred, reporting confirmation-gated, all 44 and provisioning open.
[Evidence](docs/audits/centering-guided-repair.md#shared-back-physical-paths-accepted-printed-continuity-retained-offline--2026-11-07).

# 2026-11-07 — Saga artwork placement passes; shared-back cut errors isolated

The Saga front’s right-hand artwork rule passes 375 native photo comparisons,
worst 1.004 px, with correct intended asymmetry and reverse-face rejection. Two
focused methods pass; other 33 development results are exact. No detector changes.
Timing median/max 0.817/4.963 s is recorded/deferred. Review of two Pokémon backs
finds physical left-cut discrepancies up to 28.728/24.247 px despite plausible
thumbnail guides. Next independent physical refinement for shared backs, followed
by separate printed-path validation. Automatic reporting still needs confirmation;
all 44 acceptance and production provisioning remain open.
[Evidence](docs/audits/centering-guided-repair.md#kyoshi-saga-artwork-placement-accepted-back-card-cut-errors-identified--2026-11-07).

# 2026-11-07 — Y’shtola passes; Ojer artwork retained separately

The existing profile method accepts Y’shtola with no detector changes: 376 native
photo comparisons, worst 1.139 px, shares 49.869258/20.081672%. Ojer’s artwork also
passes 188 comparisons, worst 1.400 px, but its shadowed physical right/bottom stay
open. A direct-gradient alternative supports the bottom; right gaps persist and
widening the search rejects. Three focused native methods pass; all other 33
development results are exact. Full-span frozen comparisons are now fixture-backed.
Timing median/max 0.789/4.859 s is recorded/deferred. Reporting still requires
confirmation. Next Saga layout; all 44 and production provisioning remain open.
[Evidence](docs/audits/centering-guided-repair.md#yshtola-transfer-accepted-ojer-artwork-retained-as-partial--2026-11-07).

# 2026-11-07 — Michelangelo passes existing boundary-identity method

Added its provider-only profile reference without changing detector logic or
thresholds. Two focused native methods pass. All 374 compared positions across
artwork and physical paths are within four native pixels, worst 1.581 px; left/top
shares 51.581756/21.050084%. Other 33 development results are exactly preserved.
The rejected broad search's perfectly supported bottom rule was 23.530 px wrong,
confirming that boundary identity must precede confidence in geometry. Median/max
0.771/4.824 s is recorded/deferred. Automatic reporting remains disabled until
confirmation; remaining failures and production provisioning stay open.
[Evidence](docs/audits/centering-guided-repair.md#michelangelo-reference-transfer-accepted--2026-11-07).

# 2026-11-07 — Spinerock automatic curved guides integrated

The supplied library now automatically selects Spinerock's curved measurement;
screen/export retain its observed paths. Four integrated-v2 methods pass, including
34 images; accessibility-only v3 passes one lifecycle/render check. All other 33
quads are exact. Confirmation/manual conversion/undo/reset pass; reporting remains
disabled until review. Validated paths and 49.780625/19.757022% shares reproduce
exactly. Timing median/max 0.763/4.764 s is recorded/deferred. PRE/Gengar signed and
unsigned profile transfers lack support and are stopped. Next other observable
features/cases; default provisioning and all-corpus acceptance remain open.
[Evidence](docs/audits/centering-guided-repair.md#spinerock-automatic-selection-and-curved-guides-integrated--2026-11-07).

# 2026-11-07 — Spinerock native curved measurement passes

Added optional provider boundary strips, native curved artwork/physical observations
and bounded paired-path ratios without changing existing straight analysis. Four
focused methods pass. All 369 photo comparisons across eight native boundaries are
within four pixels (worst 1.137 px); left/top shares 49.780625/19.757022% differ from
offline by −0.018369/+0.002109 pp. Known curvature/support controls and Starting Town
pass. Next integrate path-capable app measurement/guide state and automatic selection;
current native method is explicitly invoked research. Automatic reporting disabled,
performance work deferred, full-corpus objective still open.
[Evidence](docs/audits/centering-guided-repair.md#spinerock-native-curved-paths-and-paired-measurement-accepted--2026-11-07).

# 2026-11-07 — Spinerock foil identity recovered; curvature retained

Moved to Spinerock Tyrant. Reference-profile identity followed by local photo
gradients fixes the artwork top's jump to the title rule. All four artwork and
physical paths have supported spans; a known-curvature control recovers 61 points
within 0.456 px. Preserve the previous accurate left/right/bottom artwork paths.
Straight fitting misses artwork top by 5.545 px and physical top/bottom by
8.205/7.842 px, so direct native transfer is stopped before another build. Next
paired curved-path research measurement; no new ratio, native pass or reporting.
[Evidence](docs/audits/centering-guided-repair.md#spinerock-foil-paths-recovered-offline-straight-line-transfer-stopped--2026-11-07).

# 2026-11-07 — Native physical cuts refined with artwork preserved

Added independent background-contrast physical fitting to the DEBUG supplied-artwork
route. Six focused methods pass, including competing-transition rejection and the
34-image library sweep. All inner quads remain exact; only Starting Town, Kyoshi
and The Ooze outer quads change. All 547 supported full-span photo observations
are within four pixels (worst 3.990 px). Timing upper median/max 0.745/1.782 s is
recorded and deferred. Automatic reporting stays disabled. Next Spinerock Tyrant
foil artwork; remaining designs, production promotion and full-corpus acceptance
are still open. [Evidence](docs/audits/centering-guided-repair.md#native-physical-cut-refinement-accepted--2026-11-07).

# 2026-11-07 — Kyoshi and The Ooze artwork pass; physical-cut gap measured

Applied the existing full-span support criteria to artwork and added bounded
alternate-proposal fitting when initial proposals lack support. Kyoshi's left
error drops from 17.014 to 0.829 px. The Ooze transfers through the same method,
worst artwork discrepancy 1.625 px. Both final selections pass four methods;
each preserves all other 33 native quads exactly. Timing recorded, not optimized.
Independent physical tracking exposes outer-guide differences up to 11.702 and
17.937 px, with ratio effects below 1 pp. Next native physical-cut refinement,
preserving the accurate inner lines. Automatic reporting stays disabled; no
whole-corpus or physical calibration claim.
[Evidence](docs/audits/centering-guided-repair.md#kyoshi-and-the-ooze-artwork-transfers-accepted--2026-11-07).

# 2026-11-07 — Kyoshi three-side native transfer; Squirtle bottom support

Dense RGB sampling supports Squirtle's bottom under the existing gap limit; right
still rejects. Stopped the new region model at 5/61 supported real-photo positions.
Added the exact Kyoshi transformed-face artwork reference, corrected its provider
boundary coordinates from source pixels and froze photo observations. Native
top/right/bottom pass within 0.751 px; left fails at 17.014 px. Four focused methods:
three pass, one fails. The library selects five designs; all other 33 native quads
are exact. Warm upper median/max 0.739/0.992 s recorded without optimization. Next
inspect/reacquire Kyoshi's angled left seed, retaining the accurate sides. Automatic
reporting remains disabled; the full corpus goal remains open.
[Evidence](docs/audits/centering-guided-repair.md#kyoshi-native-partial-transfer-and-squirtle-bottom-support--2026-11-07).

# 2026-11-07 — Foil Gengar stop; Squirtle physical edges recovered offline

Provider-only frame landmarks recover native foil-Gengar recognition, but bottom
localization still rejects. Two targeted methods fail; all 34 native quads are
unchanged. Warm upper median/max 0.728/0.988 s recorded without optimization.
Moved to Squirtle: background-contrast polarity supports all four physical paths,
and ±8 px left-seed controls reproduce the positions. RGB contrast raises printed
right-side support from 16 to 38 observations, but right/bottom gaps still reject
a complete ratio. Existing scalar behavior and reference generation reproduce
exactly. Preserve partial progress; next isolate the missing printed evidence
before native transfer. No Squirtle app build, UI run, holdout or automatic report.
[Evidence](docs/audits/centering-guided-repair.md#foil-gengar-stop-and-squirtle-physical-edge-progress--2026-11-07).

# 2026-11-07 — Prismatic foil identity recovered; right-edge uncertainty retained

Added optional chromaticity alternatives with one vote per spatial location and
provider-only landmark coverage. Native PRE identity now passes; near-tied seeds
are resolved only through supported geometry agreement. PRE's left/top/bottom
point comparisons pass, while the right fails at 11.949 px. Six of seven focused
methods pass. The four-design development sweep passes, and all other 33 native
quads are exactly unchanged. Warm upper median/max 0.648/0.902 s recorded. Preserve
the right-side failure and transfer the color method to other foil cases; no
automatic reporting or production promotion.
[Evidence](docs/audits/centering-guided-repair.md#prismatic-foil-identity-and-unresolved-right-edge--2026-11-07).

# 2026-11-07 — Gold Pikachu native transfer passes

Corrected endpoint bracketing and added bounded strip consensus on rejected printed
sides. SSP Pikachu now gives 50.608/52.899% left/top shares; worst reviewed-point
distance 2.703 native px. Five focused methods pass, including the 34-image
three-design library sweep. All other 33 native quads exactly match the preceding
library receipt. Corrected two foil-texture comparison points from native crops
before validation, preserving their original evidence. Warm median/max 0.557/0.849 s
recorded; no optimization or UI pass. DEBUG only, automatic reporting disabled.
Next PRE foil identity and remaining captures; all 44 passing remains open.
[Evidence](docs/audits/centering-guided-repair.md#native-gold-pikachu-transfer-accepted--2026-11-07).

# 2026-11-07 — Stopped shadow model; exposed gold-card routing and fitting gap

Venipede's separate shadow model passes four synthetic controls but supports zero
of nine photo locations; stopped without promotion. SSP Pikachu's offline reference
paths support all four panel sides. A native check exposed false Magic-back routing;
the DEBUG supplied-reference path now evaluates independent identity despite that
classification. Correct artwork recognizes, but only bottom native fitting passes,
so the new gold transfer test still fails. The existing 34-image library control
passes unchanged. Next reconcile native/photo-side disagreement and retain the
accepted bottom, not relax thresholds. Automatic reporting remains disabled.
[Evidence](docs/audits/centering-guided-repair.md#shadow-stop-and-gold-pikachu-routing--2026-11-07).

# 2026-11-07 — Automatic library selection and Venipede selective repair

The DEBUG supplied library now selects Starting Town/Gengar without per-capture
design selection. Three focused methods pass; all 32 unrelated development images
retain exact ordinary measurements. Ambiguous identities fall back independently
of order. Warm median/max 0.546/0.812 s recorded; no more optimization. Venipede's
offline printed-frame repair combines reference-guided sides with the supported
existing top. Its physical bottom still follows shadow, so this is not a full-card
accuracy pass. Retained one local top-seed failure; stopped the unsupported physical
probe. Next cut/shadow identity, preserving supported inner work. Automatic reporting
remains disabled. [Evidence](docs/audits/centering-guided-repair.md#reference-library-and-selective-venipede-repair--2026-11-07).

# 2026-11-07 — Native printed-frame pilot validated

Added explicit printed-frame semantics, distinctive-artwork corroboration,
perimeter candidate selection and native color-edge fitting to the DEBUG matcher.
PNG Gengar now gives 49.772/45.725% left/top shares, with worst sampled-side
disagreement 0.723 native px against the frozen photo observations. Five distinct
focused methods pass; the 34-image sweep preserves all 33 unrelated results
exactly. Starting Town artwork behavior and confirmation/detector-certainty
separation remain intact. This is a caller-supplied native pilot, not automatic
catalog selection or production promotion. Timing recorded; no further optimization.
[Evidence](docs/audits/centering-guided-repair.md#native-printed-frame-pilot--2026-11-07).

# 2026-11-06 — Design recognition resolves PNG Gengar boundary identity

Two-design recognition across 34 development captures selects only the two
intended Gengars. Requiring distinctive artwork matches rejects Ferrothorn's
misleading shared-layout alignment. Reference-guided photo refinement supports
all four PNG Gengar sides; supported-only paired measurement gives 49.166/45.236%
left/top shares instead of the footer-based 46.527/15.766%. Foil Gengar rejects
for weak coverage, with no replacement ratio. These remain offline candidates;
next add native printed-frame semantics without changing the existing artwork
route or reporting gate. [Evidence](docs/audits/centering-guided-repair.md#design-identity-and-supported-gengar-frame--2026-11-06).

# 2026-11-06 — Broader development coverage and stopped reacquisition probe

Ran the production analyzer on all 34 development captures, including the PNGs
omitted by the old HEIC-only batch harness. All decoded/analyzed; the original
ten exactly reproduce their saved geometry. Reviewed all 24 additional overlays:
three visible mismatches, five needing closer boundary review, eight plausible
but unscored, eight requiring a clear design reference. A native search seeded
from the physical perimeter yields a Gengar-left candidate but fails transfer to
Venipede and the back control; stopped without app promotion. Next resolve
semantic reference identity before refining bad inner guides. Holdouts remain
sealed; no new accuracy pass, app UI run or reporting change.
[Evidence](docs/audits/centering-guided-repair.md#development-corpus-coverage--2026-11-06).

# 2026-11-06 — Photo-grounded comparison and Pokémon-back transfer

Recorded Charmander's unmarked native-photo bands and compared the frozen
candidate on a shared central-50% span. Its midpoint differences are
0.743/1.264 pp; wide visual uncertainty prevents an accuracy certification.
Transferred the unchanged physical/printed path methods to IMG_0347. Combined
printed-path perturbations vary ratios by at most 0.013 pp. One local four-pixel
check fails outside the actual measurement span; preserved without more tuning.
Next cover remaining cards and handle supported observations explicitly before
app integration. No app build, UI work, annotation replacement or automatic
reporting change. [Evidence](docs/audits/centering-guided-repair.md#source-photo-bands-and-back-transfer--2026-11-06).

# 2026-11-06 — Local content and aggregate centering sensitivity

Reference-header patches confirm nonuniform local alignment: BASIC is weak and
smaller/shifted, while name/HP/symbol patches align more strongly. Do not derive
precise border geometry from that weak patch. Propagated all saved printed-top
fits, including unsupported estimates: Clefairy's top-share sensitivity is
41.287–42.662% with other edges fixed. This is not accuracy truth, but directs
work toward photo-grounded aggregate scoring and historical-reference adjudication
rather than indefinite registration tuning. Four-pixel failures remain recorded;
the product's ≤2 pp accuracy/identity gates remain unmet.
[Evidence](docs/audits/centering-guided-repair.md#local-reference-content-and-aggregate-sensitivity--2026-11-06).

# 2026-11-06 — Stopped reference-position veto

A fixed reference gate rejects all 15 combinations of saved photo-seed cases and
reference-line shifts, rather than extrapolate unsupported endpoints. Native
inspection shows the global projected line 25–31 px above the left printed
transition. Strong print recognition is insufficient local boundary alignment.
Next investigate nearby content registration/coverage; do not expand the band
to conceal the discrepancy. No app or annotation changes.
[Evidence](docs/audits/centering-guided-repair.md#reference-position-veto-stopped--2026-11-06).

# 2026-11-06 — Clefairy reference recognition

Exact ASC 280 recognition finds 838 inliers across four quadrants; the unrelated
back is rejected. Global alignment has about 3 px median residual but tails above
four pixels. A low-order warp and a native-resolution control do not improve the
worst held-out errors, so neither is promoted. Retain reference alignment for
boundary identity and use native photo candidates for measurement. No app changes
or accuracy pass claimed. [Evidence](docs/audits/centering-guided-repair.md#clefairy-exact-print-recognition--2026-11-06).

# 2026-11-06 — Stopped Clefairy signal-only alternatives

Estimator consensus preserves Charmander but fails Clefairy (9.100 px held-out
error). A native close-up shows grayscale ambiguity between dark foil and blue
art. An isolated chroma signal also fails (100.551 px worst seed displacement,
6.280 pp ratio change), so neither route is promoted. Located the exact ASC 280
provider image in the bundled catalog, downloaded it and verified matching
printing/art visually. Next use exact-print recognition for boundary identity;
the reference is not yet registered or scored. [Evidence](docs/audits/centering-guided-repair.md#estimator-consensus-and-color-ablation--2026-11-06).

# 2026-11-06 — Clefairy transfer control

Transferred the frozen selective method to Clefairy's physical perimeter:
left/right retain all 61 samples, and top has 60 stable samples. Inspected the
overlay. An isolated printed-top proposal initially follows the border, but
3/5 perturbations exceed four pixels (worst 8.967 px) despite ratio variation
below 0.111 pp. Local sharp/broad estimator switching causes the largest miss.
Stop that printed-top version; next resolve estimator support/disagreement rather
than tune its width threshold. Zapdos's repair rejects an out-of-image band and
produces no replacement measurement. No app changes or corpus pass claimed.
[Record](docs/audits/centering-guided-repair.md#clefairy-transfer-and-estimator-switch-failure--2026-11-06).

# 2026-11-06 — Sharp top-edge localization

The remaining Charmander top miss came from blurred-step fitting on a sharp cut
with foil texture. Added a separately selectable sharp-gradient estimator and
retained the broad-transition fitter. All five fixed physical-geometry controls
now pass the unchanged 4 px / 2 pp limits (max 3.601 px / 0.790 pp). Twenty-seven
sharp synthetic controls localize within 0.448 px. Inspected the native top strip.
Freeze this research candidate for transfer to Clefairy; this is stability evidence,
not independent accuracy or app integration. [Record](docs/audits/centering-guided-repair.md#sharp-physical-top-refinement--2026-11-06).

# 2026-11-06 — Selective measurement stability

Fixed controls exposed a truncated physical-side search: an −8 px seed shift
made the 16 px window fail right coverage and move the left fit 12.814 px. One
32 px window control passes all five side-fit cases, worst displacement 1.401 px.
Reanalyzing all physical sides passes 4/5 cases; the remaining top-path miss is
4.780 px at a weak observation. All ratio changes remain below 0.658 pp. Preserve
the wider-window research improvement, retain the top miss, and localize the next
work there. No app promotion or relaxed thresholds.
[Evidence](docs/audits/centering-guided-repair.md#selective-measurement-stability--2026-11-06).

# 2026-11-06 — Selective Charmander measurement

Combined the recovered physical-bottom path with the physical-top candidate and
native left/right fits, preserving all four production printed lines. The paired
rectified-plane diagnostic gives 45.065% left share / 42.445% top share. Substituting
earlier reviewed physical left/right/top lines changes the corresponding result
by 0.064/0.001/0.713 pp. A known perspective control passes numerically. Inspected
the combined overlay; no text/banner excursions remain. This is same-photo
corroboration, not a calibrated accuracy pass; weak top/bottom observations and
deformation uncertainty remain. No app or annotation changes.
[Record](docs/audits/centering-guided-repair.md#selective-geometry-and-paired-margins--2026-11-06).

# 2026-11-06 — Stopped all-side path generalization

Implemented and inspected two bounded all-side experiments on Charmander.
Strongest endpoints displace working printed boundaries onto text/banner features.
A fixed position prior repairs the bottom but breaks the top, with zero stable
top observations. Stop before ratio calculation or app promotion. Continue with
selective physical-boundary repair and preserve supported independent printed
lines. Also corrected the earlier polarity explanation: the original audit's
inward falling transition already means outward brightening.
[Evidence](docs/audits/centering-guided-repair.md#stopped-all-side-generalization--2026-11-06).

# 2026-11-06 — Detector-seeded physical boundary tracking

Implemented broad-band continuity tracking from saved production cut geometry.
Without a hand-supplied vertical crop, Charmander's selected path follows the
card while preserving a separate sleeve candidate. Worst held-out interpolation
disagreement is 2.241 px. The same parameters yield 0.705 px on Pokémon back 0347
and 0.840 px on Clefairy; all three cover every spatial bin. Charmander's refined
positions are unchanged under ±16 px seed shifts. These are consistency/identity
diagnostics, not full-card accuracy passes. The next work is all-side path geometry
and perspective-aware margin measurement, retaining weak/competing evidence.
[Record](docs/audits/centering-guided-repair.md#detector-seeded-continuity-tracking--2026-11-06).

# 2026-11-06 — Local Charmander boundary refinement

Added local blurred-transition fitting and known-signal controls. In the supplied
card-edge region, 50/61 observations are stable across two models and three strip
widths, with all spatial bins covered. Local interpolation worst held-out
disagreement is 3.873 px; 54 synthetic fits have worst localization error 0.538 px.
A wider region including sleeve/text fails with 110.916 px worst disagreement.
The next step is continuity-constrained boundary identity selection, followed by
this local refinement. Neither this diagnostic nor its unrectified 42.435% margin
share is accepted automatic centering. [Evidence](docs/audits/centering-guided-repair.md#local-transition-refinement-follow-up--2026-11-06).

# 2026-11-06 — Accuracy-first centering continuation

Validated the pending optimization at `11ff208` plus the working tree. Starting
Town retains 0.840 px worst artwork-edge error and 0.645 / 0.337 pp ratio error;
all nine unrelated-photo fallbacks and confirmation checks pass. The three-method
run has two passing methods and one failing only its timing assertions. Record
0.853 s upper median, 1.629 s sequence maximum and 2.197 s cold Starting Town.
Per owner direction, defer timing optimization and UI polish rather than making
them prerequisites for accuracy research.

Added and ran a bounded native-photo continuity diagnostic on Charmander.
Strong-edge filtering discards the faint central physical boundary, producing
misleadingly low fit residuals. Including scale-stable weaker observations exposes
curvature, but quadratic held-out worst error remains 7.262 px. Stop before
promotion. Preserve local uncertainty and require spatial coverage in the next
method. [Full evidence and next direction](docs/audits/centering-guided-repair.md#accuracy-first-continuation--2026-11-06).

# 2026-11-05 — Debug Centering screen print pilot (historical criteria)

Target: the actual Centering screen on the dedicated iPhone 17 Pro simulator,
with original Starting Town bytes and a caller-supplied print reference.
Acceptance requires the frozen four native-pixel and two-percentage-point
limits, all nine other photos falling back to their ordinary measurements,
the existing 0.8 s median / 1.5 s maximum budget, and human confirmation.
Inspect pending and confirmed review for placement labels, design comparison,
visible guides and unclipped controls. The first translation-only build fell
back on Starting Town and exceeded the median timing budget; the later
controlled-layout findings are recorded below. Results are on T7 under
`CodexBuilds/CardScanner-PrintPilot-20261105/`.

# 2026-11-05 — Exact-print Starting Town control

Reviewed the four disputed originals independently of detector overlays.
Starting Town supported a full artwork-placement measurement against the
publisher's exact FIN 289 image. The offline recognizer selected all four
artwork edges from 34 saved detector candidates. The worst checked line error
was 1.08 native pixels. Errors with the normal cut were 0.755 pp horizontally
and 0.320 pp vertically. Both transformation controls passed and an unrelated
card abstained. The other three photos supplied partial straight-guide evidence.
Four native audit tests passed and all ten historical annotations validated.
The app continues to require confirmation. The experiment is packaged as
research evidence and committed on `main` in `f8c05c6`.
[Measurement record](docs/audits/centering-guided-repair.md#exact-printing-and-artwork-placement--2026-11-05)

# 2026-11-05 — Stopped controlled centering layout experiment

Implemented the proposed first control above `0a11fc7`: a separate DEBUG probe
supplies broad design regions to the existing pixel fitter and preserves native
candidate evidence. Two shifted synthetic artwork windows pass, as does rejection
of geometry from another capture. The three-front accuracy gate fails: the two
foil fronts already pass the coarse identity regions, while Starting Town moves
from 0/4 to only 1/4 matching sides. Intended-region candidates exist, but the
selector prefers adjacent frame/banner structures. Per the owner's stop rule,
no automatic routing, threshold sweep or production promotion follows.

All ten normal-analysis records exactly match the saved baseline. Historical
accuracy remains 5/9 within both 2 pp limits, four failures and one correct
no-reference result. The unchanged historical accuracy method still fails;
35/35 separate preservation regressions pass, including determinism, provenance,
confirmation uncertainty and timing (upper median 0.627 s, max 0.802 s). The arm64
Release simulator build passes. The [centering ledger](docs/audits/centering-guided-repair.md#controlled-layout-experiment--2026-11-05)
records the fixed criteria, inspected overlays, exact receipts and external-SSD
source/evidence snapshot. No annotations or user-facing flow changed; automatic
reporting remains disabled. The debug-only probe and evidence are committed on
`main` in `f8c05c6`; no production routing was promoted.

# 2026-11-05 — Independent Browse pagination

Traced the intermittent render failure to an app concurrency bug: a shared
pagination batch blocked a lane whose initial response arrived later. The
single footer now owns independent card/sealed tasks, retaining query, error,
filter and hidden-screen gates. Each lane's cancellation revision also resumes
a footer that returned before its cancelled request settled. The two production
files have 41 fewer net lines; no persistence schema changed.

The original render test body, assertions and deadlines are unchanged. Its
unmodified baseline failed 8/10 repetitions; the final source passes **80 repeated
executions across four native cases (20/20 each)** and **254 distinct broader
Browse tests**, zero failures/skips. Controlled rendering covers both initial
response orders, departure/return and footer scroll-out/re-entry. Stored counts
and console records reconcile, including four distinct methods in the repeated
bundle and 80 executions in its console log.

Verification uses an isolated `0a11fc7` plus this Browse patch; concurrent
chart/detail changes are preserved and excluded from that evidence. The exact
final **arm64 Release simulator build passed**; whitespace, project-file syntax
and added local documentation links pass. The source is committed on `main` in
`9b5984f`. See the
[fix record](app_review_fix_plan.md#browse-pagination-render-investigation--2026-11-05)
for retained reproductions, the separate zero-test host-launch failure, final
source hashes and external-SSD artifacts. Physical-device and release gates
remain separate.

# 2026-11-05 — Shared current quote for today's card chart

Corrected the card chart above `0a11fc7` so today's plotted and scrubbed price
uses the same selected `PriceDisplay` as Collection, Portfolio and card detail.
Catalog detail also passes its displayed owned or catalog quote for the selected
finish. Earlier provider dates and all stored history remain intact; today's
provider samples are replaced only in presentation. Quote refreshes update the
endpoint independently of the six-hour history cache. Source dates, stale-price
labels and unavailable/withdrawn-price behavior remain truthful. No persistence
schema or portfolio-accounting changes were made.

Added six model/integration regressions and one rendered regression, including
the exact $651.85 current / $635 history case, earlier-price preservation,
refreshes, local midnight, quote age, unavailable prices and accessible rendering.
The focused selection passes 16/16; the final related pricing, chart, history,
portfolio-trust and detail-render selection passes **275/275**, zero skipped.
Both synthetic render attachments were visually inspected. The initial test
host terminated before connecting (zero tests); its result is retained beside
the passing bundles on the external T7 SSD in
`CardScannerPriceConsistency-20261105/`. The chart source and regressions are
committed on `main` in `3527a29`; the Browse fix is committed in `9b5984f`.
See the
[chart authority](docs/plans/price_history_chart_plan.md).
Physical-device, live-provider and release acceptance remain separate.

# 2026-11-05 — High-confidence refinement fixes

Implemented the source-proven review fixes from clean `40403c1`: enforce graded
quote expiry consistently, correct sealed pagination and legacy-cache
continuations, show missing setup for the requested game, and reject known
quota/cooldown blocks before pacing in both pricing clients. Removed the unused
Browse history recorder/chart/stamp request and diagnostics, reducing production
code by 1,281 net lines. Current market charts, original provider timestamps,
stored files and ownership/portfolio history are preserved; no persistence
schema changed. These changes were committed to `main` and pushed to `origin`.

The original regressions reproduced against unchanged production code before
fixing them. The final contract/fallback recheck passes 185/185 tests, and all
11 sealed surface tests pass, including cache migration and fresh terminal-page
reuse. The exact final affected selection executes 968 distinct methods:
**966 passed, one opt-in benchmark skipped, one pre-existing Browse render
assertion failed**. Stored result-bundle and console counts agree. That same
assertion also failed in an isolated unmodified `40403c1` export; its test and
card-pagination implementation remain unchanged. An earlier combined run passed
966 with one skip before the last cache refinement and fixture hardening; it
does not supersede the non-green final result.

The exact final **arm64 Release simulator build passed**. Whitespace, project-file
syntax and local documentation links pass validation. See the
[fix record](app_review_fix_plan.md#high-confidence-refinement-fixes--2026-11-05)
for scope, artifacts and the retained failure. Centering accuracy/reference
adjudication, publication/public URLs, physical-device profiling, CloudKit,
archive and release gates remain open.

# 2026-11-02 — Final native verification and repository consolidation

Squash-merged PRs #19, #18 and #20 using the green exact final integration tree. The
verified combined source executes 1,737 selected native methods: 1,734 passed,
three expected opt-in skips, zero failures, with reconciled stdout/result-bundle
records. Offline Python tests pass 159 with five prerequisite skips; the pinned
Pokémon finish audit passes. The centering repair proves SwiftUI-owned pending
removal through B, same-field supersession, valid different-field delivery once,
delivery-time validity, synchronous Done/blur and isolated one-shot scheduling.
Hosted trace corrections retain the original deadlines and precision assertions.
Extra #19 comparisons and the explained #18 infrastructure rerun were pending
at merge time; those runs are not claimed green.
Historical crashes/failures remain retained and are not promoted to a proven
hierarchy diagnosis. See the [consolidation receipt](docs/audits/repository-consolidation-2026-11-02.md)
for exact commits, runs and evidence scope. Earlier entries below are dated
checkpoints, including the now-superseded uncommitted/draft status.

All branch/worktree heads and the superseded stash are preserved in verified
external recovery bundles before cleanup. Existing ignored settings and archives
are preserved. Simulator/component evidence does not certify device, provider,
CloudKit, archive or release readiness.

# 2026-11-02 — Local centering removal-race follow-up (PR #19)

From failed PR head `7d15be1`, replaced direct native-view removal and the
auxiliary controller arrangement with SwiftUI-owned fixture views. A Debug
hook holds the real production removal completion; its per-completion guard
prevents duplicate delivery while Done/blur stay synchronous. Native tests
prove A is pending before B, same-field suppression, valid different-field
delivery, later sessions and context validity at delivery. Final simulator
checks: 15 focused passed; native 46 passed / 1 skipped; affected 131 passed /
1 skipped; combined 1,513 passed / 2 skipped. Exact stdout/bundle method
records reconcile with no missing/duplicate cases, unexpected skips, restarts
or runtime warnings; Python evidence checks pass 9/9. Earlier failed bundles
remain retained; the runtime allocator abort's trigger is not proven to be
hierarchy setup. The patch is uncommitted in an isolated checkout, with source
hashes and receipts in the [centering ledger](docs/audits/centering-guided-repair.md#local-removal-race-repair-and-verification--2026-11-02).
Remote #19 remains draft at failed `7d15be1`; final-commit CI is pending.

# 2026-11-02 — Explicit centering Done boundary and native follow-up (PR #19)

Rechecked remote main `4a9d70b12d941877e2752fe9cfb5fd1508ce0520` and draft
head `47279260010de4d6d1c4ab1c9062115334e0ae4d`. The actual logs from run
41384336534 establish lost/misattributed drafts under rapid refocus and Done
delivery while SwiftUI focus is stale false. Combined: 1,500 passed, one failed
method, two skipped; the native class and affected suites fail the same method.
The earlier queued/pending statement below is a historical checkpoint.

The precision field now captures an explicit per-edit commit boundary and
keeps dismissal separate. Native end callbacks retain their own draft/context;
ordinary blur and removal still commit. Locale parsing, full precision,
unchanged/invalid handling and no update while typing are preserved. Seven
additional native regressions and an explicit focused sequencing selection were
executed at `ecb4d6a7d6cf108a06a4c7a5a1cacecb216f086a`. Run 41444747470 passes
all nine sequencing methods and the native class (41 passed / 1 skipped).
Affected XCTest reports 126 passed / 1 skipped, but an interleaved method line
fails the exact-method gate. Combined XCTest completes 1,508 passed / 2 skipped;
the job is then cancelled during result finalization and native upload fails.
Two earlier focused localized attempts remain failed: required readiness events
completed within two seconds, but their polling tasks resumed after the deadline.
Eight new view-update publication warnings also require correction. These are
not a successful workflow or a retained native result bundle.

The follow-up keeps the two-second deadline and all original assertions, uses
every required event's timestamp for readiness, and adds deadline-rejection
coverage. Native removal consumes its immutable context before deferring only
its model publication beyond SwiftUI reconciliation; per-field session fences
protect replacement editors. Done and ordinary blur remain synchronous. The
recorder reconciles exact method records from finalized result bundles, keeps
all failures, consolidates redundant focused launches without omitting a case,
and uploads completed comparisons before the original combined selection.
The exact current-head validation receipt and artifact links are maintained in
[draft PR #19](https://github.com/Razorback2424/CardScanner/pull/19); no earlier
commit's result is substituted for final-head execution.
One fresh pre-fix reproduction rerun again failed the rapid-refocus method in
all three broader selections (combined: 1,500 passed / 1 failed / 2 skipped);
its logs and native artifact `13142235545` are retained separately. No merge, deployment,
physical-device installation or collection change. See the
[current centering ledger](docs/audits/centering-guided-repair.md#explicit-done-boundary-repair--2026-11-02)
for actual attempts, limits and final validation.

# 2026-11-01 — Isolated localized Done investigation (historical checkpoint)

From remote main `4a9d70b12d941877e2752fe9cfb5fd1508ce0520`, draft PR #19
adds observational event diagnostics and bounded native comparisons for the
localized centering Done timeout. It is separate from portfolio/token repairs.
The original job's complete log confirms 1,498 native passes, two skips and one
failure, but lacks the event order needed to establish its cause. The unchanged
instrumented baseline passed three focused runs, the 33-case native class,
118 affected cases and the 1,501-case combined selection. Its traces demonstrate
eight coalesced initial unchanged-Done blurs in 18 cases and 14 callbacks after
case teardown. All 18 edited drafts committed once within 70–645 ms; the
historical edited-Done timeout remains unreproduced.

The fixture correction observes actual focus/blur/draft/commit state and owns
teardown, preserving the original Combine expectation and two-second deadline.
Two native cases add repeat/refocus/field-change and removal coverage. Candidate
execution is pending; production commit behavior is unchanged. An initial
missing-brace correction superseded a canceled build with zero native cases.
No physical-device verification or merge is claimed. The
[centering ledger](docs/audits/centering-guided-repair.md#historical-localized-done-investigation--2026-11-01)
retains provenance, counts, timing limits and current status.

# 2026-11-02 — Isolated combined validation candidate

This local candidate combines the independently reviewed branch repairs; it is
not a merge of any remote PR. Source/test merges were clean. Workflow selections
and progress evidence were reconciled by retaining every branch's additions.
The earlier entries below are chronological evidence, including failures, not
claims of current blanket approval.

Inputs: #14 `f495e36865fb228d398c337c9814529bbfdfaf0f`,
#13 `6b78bd5c29597edde3dfe24f53208ed9b5f0fe37`,
#15 `7ec2261bacbcb417cd70b63ae8957c294020b194`,
#16 `b95c883ffbdd9db08a8d5d1680d76dbe77736e69`, and draft #17
`43f32a86aadae4e9ad503fa7553c52971803a507`.
All began at the reviewed heads. No interrupted repairs were recovered; an
unrelated September stash was preserved. Main remains `0ab3b0e` and unchanged.

Exact #14 local execution: 618 tests, 617 passed, one existing skip, no failures,
including all six integrated eligibility tests. #15: 85 passed. #16: 48 passed.
#13: 112 executed, 110 passed, one existing skip, one Keychain `-34018` failure;
the exact failing test also failed on unchanged main. CI run 41370829274 executed
all three centering/Opus classes (712 total, one skip, the same one failure).
CI run 41371144187 executed both token classes (26 + 22, all passed), but its
648-test selection failed in unrelated Lorcana temporary-directory cleanup.
That failure remains recorded and is not waived. Further branch CI and the
exact combined commit's local union results belong in the final handoff.

The first combined candidate `e0d74b9` executed 1,501 native cases: 1,498 passed,
two existing opt-in skips, and the inherited Keychain failure. No other failure,
including the Lorcana cleanup case, reproduced locally. This final candidate adds
only #14's stronger disk-reopen/later-refresh and persisted physical-review-close
assertions. It is preserved separately so earlier test evidence remains tied to
its actual commit. Short-title local selection passed 142; its exact-head CI run
41371814570 passed 612 native cases, including historical title 10, parser 104,
and catalog slice 19. Final candidate evidence is recorded in the final handoff.

The combined selection also includes replay, history, close, ledger and trust
classes. Local simulator/package tests and branch pushes/draft #17 were explicitly
approved by the owner. No device installation, feed publication or user collection
mutation is part of this validation. Native either-finger pinch, live providers,
old-binary downgrade and deferred token ownership/UI integration remain unverified.

# 2026-11-02 — PR #14 reconciled eligibility history and graded writers

Started from reviewed `ce17ea0`; no interrupted local repair was recovered.
Retained-set validation is a separate commit. Lifecycle/history repairs and
their clock contract are in the [pricing plan](docs/plans/pricing_correctness_and_coverage.md#reconciled-pr-14--2026-11-02).
All graded-add paths now retain full quote evidence; local eligibility events
survive recovery, reopen and repeated reconciliation without changing ownership.
Unknown semantics, failed durability and unexplained replay cannot publish
authoritative closes. Expanded CI includes the integration and ownership suites.

Native evidence retained: initial 175-test selection had one new Japanese
fixture failure (fixed by using its production set-ID prefix). A Swift test
closure required an explicit type after a compiler diagnostic failure. One
build was blocked by T7 exhaustion before tests. Initial integrated execution
reported 28 assertion failures: fixture activity history was missing, historical
alias selection lost its earlier record key, and an old test expected publication
despite unexplained value. Fixtures now carry coherent activity/ledger history;
production alias selection is repaired and the publication assertion enforces
the corrected contract. No failure was skipped or weakened.

Subsequent runs: 272 executed / 271 passed / one existing skip; expanded 617
executed / 616 passed / one existing skip, zero failures (repeated after re-add
retention). Final ordering/unknown-kind tests and exact CI evidence are pending
the final validation pass. Physical-device, live-provider and release gates stay open.

# 2026-11-02 — PR #13 reconciled centering fixes

Starting head: `4e85936465489b258183c2f432efc392ca78e3a5`. No interrupted
local repair was present in registered worktrees, branches or normal history.
Pinch handoff now clamps once before setting both display and continuation
baseline, preserving the drag checkpoint. Any photo/orientation change revokes
current and saved approvals; Undo retains geometry without restoring stale
export eligibility. Added production-helper boundary/reverse tests and model
canvas/Exact Values/rotation/reset/repeated-Undo/photo-change export regressions.

Xcode 27.1 unsigned iOS 27 simulator run: 112 executed, 110 passed, one skipped,
one failed (`OpusImplementationPlanTests.testREQ013ImportedSealedRowConvergesWithBrowseAdd`,
Keychain `storeFailed(-34018)`). New regressions passed. Failure is preserved;
unchanged-main comparison is pending. All three affected classes are now in CI.
Either-finger native pinch release and physical-device acceptance remain open.

The unchanged main reproduced the same Keychain failure. The sealed-import
fixture now uses the normalizer's existing `sealedCredentialsAvailable` injection
alongside its existing fake transport/API-key override, instead of writing/removing
a fake Keychain credential. Every ownership/identity assertion remains unchanged;
production credentials are untouched. This fixture-only follow-up must pass the
same selected CI and final combined union before the owner's authorized squash merges.

The next local run passed the Opus fixture but exposed a timing failure in the
existing localized Exact Values UI test (three assertions in one case after its
fixed 80 ms Done wait). The test now waits, bounded to two seconds, for its existing
published value commit; all digit, value and no-premature-update assertions remain.
The unchanged 112-case selection then passed 111 with one existing benchmark skip.

# 2026-11-01 — Retain completed Browse artwork and observe settled bulk writes

Separate local polish branch `polish/catalog-image-bulk-refresh-2026-11-01`
starts at remote `main` (`0ab3b0e`). Pricing PR #14 and its clean checkout remain
untouched at `ce17ea0`. Two small source fixes are isolated in local commits:
`d58e618` preserves successfully displayed artwork independently of cancelled
pending requests, and `3ca908d` skips ordinary debounce only for an unprocessed
completed bulk generation. Cancellation, stale completion rejection, source and
reload switching, ordinary 300 ms save/remote coalescing, storage tokens, active
bulk guards and apply-generation safeguards remain covered.

Three deterministic baseline tests reproduced the original behavior. At source
candidate `3ca908d44c4a6b1689cf63c509d867d83f56764e`, the initial focused native
selection passed 17/17; the relevant aggregate executed 350 tests, with 349
passed, zero failed and one existing opt-in aged-store performance skip. Xcode
27.1, Debug, iOS 27.0 iPhone 17 Pro simulator, unsigned. The
[bounded review](review/catalog-image-bulk-polish-2026-11-01.md) records scope,
before/after behavior, results and evidence limits. Real SwiftUI hosting proves
lifecycle behavior with synthetic artwork; no measured user-visible 300 ms gain
or physical-device certification is claimed. No PR/body was published.

Independent review requested two additional acknowledgement regressions.
Test-only commit `8d01aab42c2dcd1720e3858a622a260f251eecb6` verifies no-op bulk
completion restores ordinary debounce, and a superseded apply leaves its bulk
generation pending until a same-generation retry settles. The final focused
selection passed 19/19 with zero failures/skips. Production files remain exactly
those of `3ca908d`; no additional aggregate or performance measurement was run.

# 2026-11-02 — PR #15 reconciled validation selection

Starting head `fc19b8ccaf33f8359a50bdd632b5bbd5c0cd0c95` matches the review.
Preserved completed-image retention and bulk-generation/acknowledgment behavior
without production changes. Added `BrowseFeatureTests` and
`StoreRevisionMonitorTests` to actual CI execution. Native and exact-head CI
results are pending the reconciled validation pass; prior selected green runs
did not execute these affected suites and are not blanket approval.

# 2026-11-02 — PR #16 reconciled engine/model repairs

Started at `c693463b213d68df3a77d34fbc4fbf3045206f51`; no interrupted local
repair survived in accessible normal Git history. Camera presence is now
independent of pending questions, and pair confirmation uses the most recently
observed side. Reserved colon/pipe components cannot create a physical key or
enter a decoded catalog; valid legacy key spellings remain unchanged. Corrected
source versus retained snapshot counts and documented write acknowledgment/undo
as deferred integration work. No scanner, storage, pricing or UI integration.

Xcode 27.1 unsigned iOS 27 simulator: **48 executed, 48 passed, zero skipped**
(`MagicPhysicalObjectTests`: 26; `MagicTokenPairingSessionTests`: 22), including
removed-versus-present answers and both latest-side directions. Both suites are
now selected by CI. The first build ran out of T7 space before tests; its failure
log is retained. Only this session's rebuildable artifacts were removed for the
successful sequential retry. Device flip/latch acceptance remains open.

# 2026-11-01 — Design and engine for double-sided Magic token scanning

On `claude/mtg-token-scanner-g4un9y`, the [token scanning plan](docs/plans/magic-token-scanning.md)
defines token scope from repository data. Its evidence includes TCGplayer Guild
Kit/Event Deck listings showing one face on up to three cards and printed
numbers reused for different faces. The previously unused number-only token model was replaced
with set-qualified face identity, an order-independent physical key,
per-set coverage gating, merged listings and a validated catalog wire format.
A new pure `MagicTokenPairingSession` implements flip-to-resolve, sibling-face
suppression, moved-on parking, single-sided declaration and observed-pair
confirmation. Tests were added for both. **Not built or run:** the authoring
environment had no Xcode or Swift toolchain, and Scryfall/TCGCSV were unreachable.
No scanner, persistence, pricing or UI integration; no device or provider evidence.

# 2026-11-02 — Preserve short-title scope and execute historical capture in CI

The reviewed/fetched head is `b1a635611352564a08de43e171adea6d6fd0e276`.
The N/AZ parser/matcher/catalog changes are preserved without speculative OCR
changes. Added `HistoricalTitleCaptureTests` to the existing parser/catalog CI
selection. Separate draft PR preparation is authorized; native and exact-head
CI evidence are pending the validation pass. Physical OCR ambiguity remains an
unproven risk, not a new defect claim.

# 2026-11-01 — Make short Pokémon titles (N, AZ) scannable

Follow-up coverage sweep (no provider network, no Swift toolchain in the
session). Historical title capture discarded every title under three
characters, so Supporter `N` (bw3-92, bw3-101, bw5-96, xy10-105, xy10-105a,
30th-c-021) and `AZ` (xy4-91, xy4-117) could never produce title evidence; the
bundled 30th Classic `n` 101/101 membership was unreachable. Only these exact
reviewed titles are now retained, and a short exact reading no longer
suppresses a fuzzy match for a longer title, so stray OCR stays ambiguous.
New regressions cover the parser, matcher and bundled-checklist resolution.
**Not compiled or run here**; CI must confirm. Details and residual risks are
in the [dated audit](docs/audits/catalog-coverage-audit-2026-11-01.md#follow-up-sweep--short-titles-2026-11-01).

# 2026-11-01 — Close remaining CSV validation bypasses in the catalog PR stack

Reviewed current PRs #8 (`b57519f`), #9 (`9b468b0`) and #10 (`0c49781`)
individually and together. Two additional P2 findings in #10 allowed source
normalization or first-value alias lookup to conceal contradictory identity,
language, grading or cross-game metadata. The CSV parser now retains a conflict
marker before that evidence can disappear. Regression cases reproduced invalid
ownership/ledger writes before the fix and now require zero writes; agreeing
aliases, empty treatment fields, valid One Piece imports, split Magic quantities
and Pokémon print runs remain covered. Failed-entry export/retry preserves rejection.

Local Xcode 27.1 simulator verification: 754 native tests, 753 passed and one
existing opt-in performance skip; a final 26-test import selection passed with
zero failures/skips. Core/offline verification reproduced 83 Pokémon passes
(one opt-in skip), 18 Magic passes, 148 Python passes (five prerequisite skips)
and 33 Yu-Gi-Oh fixture passes. The census output is byte-identical to the retained
912-source/2,569-row run, with zero structural errors. The
[dated audit](docs/audits/catalog-coverage-audit-2026-11-01.md) records findings,
exact scopes and evidence limits. #8/#9 needed no further source changes at the
time. The stack was later merged through PR #10. No signed catalog was published
or activated, and physical-device/release gates remain open.

# 2026-11-01 — Correct and consolidate catalog PR review findings

PR #10 now builds on corrected PR #9 (which builds on PR #8). The consolidated
candidate preserves provider CC numbering and set count 25, holds Birthday
Pikachu outside fraction recognition, and rejects incomplete live reprint
families. Historical Celebrations aliases stay outside the signed publisher
and ordinary registry descriptors, preserving complete-membership validation
and Browse artwork authorization. The degraded `SV 049/198` guard and both
saved-finish physical-review guards from PR #8 are retained.

ULST imports use their real numeric collectors, with exact UUID/response checks
unchanged. CSV source evidence survives alternate format paths before One Piece
validation. Regression additions exercise these reviewed failures, production
publisher input and image-less checklist persistence. The corrected stack at
`dd0faea` passed 599 native tests, 83 Pokémon core tests (one opt-in skip),
18 Magic core tests, 148 Python tests (five prerequisite skips) and 33 separate
Yu-Gi-Oh fixtures. The [dated audit](docs/audits/catalog-coverage-audit-2026-11-01.md)
links the exact run and records all results and limits. A stale Birthday test
lookup was corrected to inspect historical membership; the full rerun passed.
An independent integration check also found that shared metadata could attach
a Pokémon print-run axis to a Magic import. The shared validation boundary now
rejects that contradiction before either adapter path writes, preserving the
failed-row evidence and valid Pokémon imports. Both catalog-core suites run on
the working Xcode 27.1 validation runner alongside the native regression gate.
PRs #8–#10 were later merged into main; no signed catalog or release publication
was performed.

# 2026-11-01 — Five-game catalog coverage and printing identity audit

Work on `fix/catalog-coverage-audit-2026-11-01` from `main@a2b11ade` was delivered
through [PR #10](https://github.com/Razorback2424/CardScanner/pull/10), later
merged into main. The [dated audit](docs/audits/catalog-coverage-audit-2026-11-01.md)
records evidence, exact changed identities, regression results and unresolved
coverage across Pokémon, Magic, One Piece, Lorcana and Yu-Gi-Oh.

Verified work covers Shiny Vault recognition and finish evidence, omitted promo
prefixes, exact Magic promo/late-printing/startup routes, List import identity,
Yu-Gi-Oh mixed-canonical code families and passcode conflicts, One Piece import
boundaries and Lorcana ingestion review boundaries. The new offline census
retains source hashes and distinguishes intentional holds from structural
errors. CI exercises the affected native paths and offline pipelines; exact
final counts and any blockers are kept in the dated audit.

This does not certify every physical card. Modern Magic original-footer
reprints and One Piece signed-seed lag remain wrong-printing risks. Other
Pokémon finishes and denominator-free identifiers require reviewed evidence;
unreviewed physical records stay held. No production catalog was signed,
published or activated. Existing physical-device and release gates remain open.

# 2026-11-01 — Correct live Celebrations ambiguity and Birthday recognition

PR #9 review follow-up on `e9b0830`: the live automatic resolver now rejects an
exact reviewed Celebrations reprint when an incomplete or contradictory
original family makes it appear unique. Explicit selection retains provider
numbers (`CC015`/`CC016`), set count 25 and the CEL artwork code. Removed Birthday
Pikachu's nonphysical `24/53` membership; all 25 Browse records remain.
Regressions cover missing original sets/cards, conflicting names, positive
original/reprint selection, and the standalone-number hold. Source/data and
whitespace checks pass; the integrated `dd0faea` run above verifies these paths.

# 2026-11-01 — Correct Celebrations physical-number evidence

Review follow-up on PR #8 at `c1d14b8`: Birthday Pikachu prints standalone `24`,
not the supplier's `24/53`. Corrected the coverage table and replaced the
all-25 signed-membership proposal with the 24-fraction historical approach
being corrected in stacked PR #9. Existing Shiny Vault runtime behavior and
saved-holding protection are unchanged. Documentation links and whitespace are
checked separately; no new native or physical-card test pass is claimed.

# 2026-11-01 — Five-game catalog coverage sweep

Branch `refinement/catalog-coverage-2026-11-01` from `main@a2b11ad`. Each game
was traced from printed identifier to catalog identity and finish, and the
results were compared with the live signed Pokémon revision 18 and with public
TCGdex, TCGCSV, pokemontcg.io and Scryfall data. Findings and evidence are in
the [coverage audit](docs/audits/card-coverage-gaps-and-research.md#five-game-coverage-sweep--2026-11-01).

Fixed:
- Shiny Vault footers `SV49/SV94` (Hidden Fates) and `SV001/SV122`
  (Shining Fates) are now scannable. Previously they were unreadable.
- Hidden Fates Shiny Vault cards resolve as Holofoil instead of TCGdex's
  incorrect Normal.
- Review follow-up: an existing automatic Normal holding could still be
  rekeyed to Holo after two refreshes 24 hours apart. Finish reconciliation now
  skips any stored finish that a reviewed card requires a person to check.

The focused selection passed **382 tests** and a wider scanner/Browse/pricing
selection passed **385 tests**, both with zero failures or skips.

Initial stacked follow-up on `refinement/celebrations-classic-membership-2026-11-01`
(historical checkpoint; the corrected 24-fraction scope is recorded above):
the 25 Celebrations Classic Collection reprints used to resolve silently as their
original vintage printings, for example Claydol `15/106` as Great Encounters.
They are now an explicit printing choice. The resolver reads a code-level
membership list. It is not a registry descriptor, because a descriptor would
switch off this set's only artwork source. Browse, publisher input, the signed
catalog and the 30th Classic Collection are unchanged. A 22-class historical,
registry, scanner and Browse selection passed **581 tests, zero failures or
skips**.

Review follow-ups:
- A selected reprint keeps TCGdex numbering (`CC016`), so price refresh and
  Limitless artwork (`CEL_CC16`) work.
- A reprint that is the only offline match (Umbreon `17/17`) defers to the
  live directory.
- Both "Impostor" and "Imposter" Oak spellings offer both printings.

Those initial tests reproduced their covered defects before the fixes. This is
simulator evidence only and does not cover the later review corrections above.

# 2026-10-31 — Second-pass production review slices S2–S7a

Implements the later 2026-10-31 production review on
`refinement/production-review-2026-10-31` from `main@b592c91`, originally pushed
one commit per slice. The branch was later merged into main in the 2026-11-01
branch closeout. The review found no new crash or data-loss defect.
Its findings R1–R10, the slice table and every per-slice count are in the
[master review](docs/audits/production-refinement-master-review-2026-10-26.md#2026-10-31-production-review-second-pass).

- S2 `3808d8d`: scanner bookkeeping no longer redraws every scanner observer;
  reload availability publishes only when it flips.
- S3 `228d52f`: the price-check share bitmap renders after asking-price typing
  pauses, never with a superseded price.
- S4 `b60c250`: decoded artwork caches are bounded by bytes, not 60 entries.
- S5 `3ba8801`: the listing-photo picker reads only cards with a saved photo.
- S6 `6f37dce`: card detail reuses the session's shared Browse catalog.
- S7a `8b8ee92`: signposts and the [device runbook](docs/plans/hang-inspection-plan.md#2026-10-31-review-measurement-batch)
  for the measure-first findings R5, R8 and R9.

A combined run of the fourteen touched test classes at `8b8ee92` passed 494
of 496 tests with 1 self-skip. The test runner exited once, during a Browse
search test, while the rebooted simulator's system daemons were being killed;
that class then passed 69 of 69 alone.

The S1 artwork work (R1) was active in the main checkout, so this branch was
built from a separate worktree on a dedicated iPhone 17 Pro / iOS 27.0
simulator with Xcode 27.1. Evidence stays under
`/Volumes/T7/CodexBuild/production-review-2026-10-31/`. A ProfileLocal
(`ReleaseLocal`) device build of `8b8ee92` was signed with the existing team
profile and installed on the owner's iPhone at their request; no trace has been
recorded yet. Typing in the share sheet and the picker, detail and scanner
screens were not exercised in the UI. Device measurements M1–M9, and therefore
S8–S10, remain open. No physical-device, provider, CloudKit, archive or release
readiness is claimed.
# 2026-11-01 — Manual price refresh and missing daily feed

The [pricing correctness follow-up](docs/plans/pricing_correctness_and_coverage.md#2026-11-01--stale-collection-quotes-after-manual-refresh)
records collection manual-retry propagation, per-set request sharing, overlap
handling, original-capture expiry and durable failed-check reporting. Focused
simulator verification passes 169/169; feed publisher tests pass 9/9 and the
hosting configuration validates. The real provider and today's hash-validated
feed candidate both carry Misty Holofoil at $6.03, rather than the supplied
October 28 saved $6.85.

Production feed URLs still returned 404. The requested publication was cancelled
by GitHub's retiring macOS 14 runner before deployment. The one-line workflow
repair is included in the requested commit/push. Publication/daily activation,
app endpoint configuration and live native acceptance remain pending. Existing
physical-device, CloudKit and release gates remain separate.

# 2026-10-31 — Card sharing post-merge artwork recovery

Follow-up on `fix/card-share-artwork-recovery` from `main@3053218`.
[PR #6](https://github.com/Razorback2424/CardScanner/pull/6) merged at 15:41:17
UTC after its 15:37 draft state was reported. Its manual acceptance gates now
apply to main. Review correctly identified that the original `e503728` export
guard stranded items without artwork; the old guard-only test did not prove a
usable sharing flow.

Both sheets now render the facts without artwork during missing, slow or failed
loads. Share stays available, Retry is offered when there is a source, and late
results cannot replace a newer attempt. The renderer accepts only the actual
view; tests no longer supply unrelated artwork to bypass a guard. Ordinary
personal-photo proportions are preserved from 1:3 through 3:1; more extreme
photos use a centered crop and proportional corners. The asking field has equal
accessibility insets and intrinsic height. DEBUG review artwork is generated
locally rather than fetched from a provider.

The final Debug selection passes **33 tests, zero failures/skips**: 17 logic,
eight render/recovery and eight detail-render cases. It covers empty sources,
suspended loading, failure, retry, superseded results and extreme aspect ratios.
Twenty-three exported fixtures were inspected. SE captures show an enabled
Share without artwork and a readable accessibility3 failure/Retry row; a row
compression found during the loop was repaired and recaptured. The final Release
build passes on the arm64 iPhone 16 / iOS 27 simulator with Xcode 27.1 and
`ONLY_ACTIVE_ARCH=YES`. No fresh full suite is claimed; the initial
full-run counts below are historical.

Evidence stays on the external SSD. Native Share/Retry/Close with actual missing
images or networking off, extreme-photo acceptance, saved-file parity, keyboard
interactions, spoken VoiceOver and physical-phone destinations remain manual.
The current [handoff](docs/plans/card_sharing_handoff.md) distinguishes the
reviewed main regression, follow-up evidence and those owner checks.

# 2026-10-31 — Preserve saved feed prices during rollover outages

Follow-up to review of `21e6ec1`, based on clean `main@17658c9`. A still-valid
Pokémon feed snapshot remains available when a newer build cannot be downloaded,
including ordinary backoff and manual retry. Its quote and validation dates and
disk bytes stay unchanged; failed-request backoff remains active. Expired data
and cancellation still fail, and incomplete new files are never accepted.

Both new outage regressions failed before the fix. The post-fix feed suite passed
**50 tests, zero failures/skips**. Five new cases cover known-build outages,
marker outages, lagging publication files, expiry during a request and shared
cancelled/non-cancelled waiters. The expanded feed/pricing/quote-cache selection
passed **171 tests, zero failures/skips**. The Release simulator build and final
**50/50** feed-suite rerun passed, including the deterministic in-flight expiry
check. Diff whitespace and added local links pass validation. See the
[fix plan](app_review_fix_plan.md). The source/test fix is committed as
`2b31f0d`. This is recorded-response simulator evidence, not live-provider or
device acceptance.

# 2026-10-31 — Card sharing — initial Mac verification

Historical checkpoint: the original artwork guard below introduced a missing-art
dead end, and unlimited personal-photo proportions could become thin strips.
The post-merge follow-up above supersedes those behavior claims. The recorded
initial build/test counts are unchanged; manual gates were not closed by merge.

On `claude/card-share-sheet`, a Share button on collection card details and on
the Price Check result replaces screenshots with a rendered 1080 × 1350 image
plus the same facts as plain text. Collection shares (pulls and trades) have one
choice, Price on/off, remembered across shares; the user's own photo is used
when present, and a raw price is labelled with the provider's condition, never
the copy's. Price-check shares add an optional asking price and a 3-month trend
that is omitted below five observations or two weeks of history; graded checks
send no chart. Logic is in `CardShareContent.swift` with
`CardShareContentTests`; views are in `CardShareViews.swift`.

Mac verification merged committed `main@17658c9` through `f1ff681`, preserving
the original checkout's unrelated uncommitted work. Final Debug and Release
builds pass on the arm64 iPhone 16 / iOS 27 simulator with Xcode 27.1; Release
used `ONLY_ACTIVE_ARCH=YES`. No project-reference or original logic-test fixes
were required. `CardShareContentTests` passes **17/17**; four added export tests
and eight detail-render regressions bring the focused run to **29/29**, including
the final post-fix rerun.

The full sharing regression has **2,780 passed, 16 skipped and six failed**;
clean main has **2,758 passed, 16 skipped and seven failed**. Every branch
failure also occurs on main: **zero new failures**. The six shared failures
cover collection/graded identity assertions, three local-StoreKit cases and
SwiftData notification keys. Main's additional app-opening timeout passed on
the branch. This is not a green full suite.

Verification repaired placeholder-image export after failed artwork loading,
cropping of unusually wide/tall personal photos, and a reproduced accessibility
text truncation in the asking-price row. Fifteen 1080 × 1350 export fixtures
were inspected; iPhone SE and iPad captures cover both sheets, accessibility3
control rows, light surroundings and German currency formatting. The full
regression preceded the final control-row layout repair; final builds, the
29-test rerun and recaptured rows cover that repair. Artifacts remain on the
external SSD; no screenshots or raw logs are committed.

Native Save Image/preview parity, Price persistence, actual asking-price input
and keyboard dismissal, real collection/scan cases, spoken VoiceOver and
physical-phone share destinations remain manual. Catalog-detail and sealed-browse
entry points are not wired yet. The evidence and remaining checklist are in
[`docs/plans/card_sharing_handoff.md`](docs/plans/card_sharing_handoff.md).

# 2026-10-31 — High-confidence production review fixes

Remediation based on clean `main@36c2a64`, split into four focused commits:
`c1798ca` (graded finish correction claims), `8229bc6` (retry and unavailable
states), `21e6ec1` (feed publication rollover recovery), and `21c75ff`
(resolved-identity pricing diagnostics).
Graded finish correction now respects acquisition quantities, reuses the
existing split/ledger transaction, preserves another slab's shared vendor
quote and previously recorded history, and explains partial corrections in
detail. Added split/merge, bound-quote, print-run, rollback, undo and historical
acquisition coverage; CSV reopen/round-trip coverage includes a partial correction.

Missing artwork now ends in an unavailable state in Price Check and scan review.
Graded discovery retries transient/incomplete results in place, ignores
cancellation, and removes unused summary state. The resolved-identity pricing
explanation is reachable without treating an unsupported finish or raw identity
as sufficient graded pricing evidence. Daily-feed rollover recovery has one
bounded marker refresh and retains exact-file validation and original quote dates.

The focused baseline passed 168 tests; the original correction/rollover/diagnostic
regressions reproduced their failures before fixes. The combined signed iOS 27
simulator selection passed **764 tests, zero failures, one opt-in performance
benchmark skipped**. Hosted unavailable-artwork rendering passed at standard and
accessibility text sizes. An unsigned Keychain test-host failure was resolved by
signed-simulator verification. The final 45-test feed suite also passed, including
manual retry with a fresh cache and invalidation of cached sets after observing
a newer publication. The final Release simulator rebuild passed, with no new
compiler warning messages relative to the earlier Release build; see the
[fix plan](app_review_fix_plan.md). Diff whitespace and added local links pass.

DerivedData is on the external SSD. Activity/CSV optimizations remain
measurement-gated. Privacy/support publication remains owner-deferred; no URLs,
feed activation, One Piece production gate or CloudKit policy was changed.
These checks do not certify physical-device, live-provider, distribution or
release readiness.

# 2026-10-31 — Refinement follow-up closed

Steps 1–4 are complete on `refinement/review-followup-2026-10-31` at
`5344635`. A direct remote check confirms that branch is pushed; `origin/main`
was at `ade96f1` when the closeout was first published, before the requested
main integration. The branch was pushed directly without a PR.

The [closeout ledger](docs/audits/production-refinement-master-review-2026-10-26.md#2026-10-31-refinement-follow-up-verification-and-accuracy-fixes)
records shipped-code verification, both accuracy fixes and their reproduced
regressions, and reconciled docs. Existing Mac artifacts confirm the final
selection: **808 passed, eight skipped, zero failed**, with a passing Release
build. This closeout adds no code or fresh test run. Physical index creation
after upgrade, cross-device backdated coverage and owner-device/release gates
remain open; earlier S6-reverted/S7-pending entries are historical.

# 2026-10-31 — Refinement follow-up verification

On `refinement/review-followup-2026-10-31` from `ade96f1`, Debug, Release and
ReleaseLocal simulator builds pass; Release omits the owner One Piece catalog.
The initial second S6 gate run failed a live-network-dependent lifecycle test.
Test-only `9453ea5` supplies its existing fixture override and awaits queue
completion. Both full S6 repetitions then pass: 120 passed, one skipped each.
The shipped catalog-alias suites pass 87/87; storage/replay has 100 passed and
one skipped; expanded S2 has 499 passed and six skipped, with no failures.

The exact pre-index 1,500 × 365 benchmark writes a scan price in 51.261084 ms,
over the 50 ms gate; the indexed main product measures 29.578375 ms. The
in-place simulator upgrade retains every semantic collection, price, ledger
and Portfolio row and its store identity. Physical index creation on that
upgraded store is not established: its two local tables still list no indexes.
A second in-place upgrade preserves a three-point chart disk cache and displays
the same +$10 / +100% without chart injection. Synthetic-ID price refresh
reports prices unavailable; these checks do not establish live-provider success.

`3241304` fixes catalog quotes leaking into owned history after a later refresh;
`408e439` widens coverage for newly recorded backdated inventory events. Both
new regressions fail against main production logic and pass after their fixes.
Their expanded selections pass 159 with one skipped and 274 with one skipped,
respectively, with no failures.
Post-fix newest-close coverage reads take 0.021548084 s versus 1.021585834 s for
the full 300 × 365 window. The final combined selection at `408e439` executes
816 cases: **808 passed, eight skipped, zero failed**.
The final Release rebuild also passes and still omits the owner catalog.

See the [dated verification and accuracy fixes](docs/audits/production-refinement-master-review-2026-10-26.md#2026-10-31-refinement-follow-up-verification-and-accuracy-fixes)
for the original failure, counts, benchmark comparison, upgrade limits and the
known cross-device coverage residual. No PR or main merge was made. Device,
provider, CloudKit, archive and release gates remain open.

# 2026-10-30 — Indexed price history and resolved catalog pricing

The aged-store 1,500-instrument × 365-day scan-write benchmark exceeded the
owner-approved 50 ms gate. Added SwiftData indexes for daily price checks and
price observations, and raised the app and test deployment targets to iOS 18.
The [Lorcana production acceptance ledger](docs/release/lorcana-production-acceptance.md)
distinguishes this source update from the earlier archived build; no new archive
or distribution package is certified.

Normalized Pokémon CSV holdings keep their local ownership identity. Raw
Pokémon rows can now read through an exact catalog price only when finish and
print run match; an owned quote or withdrawal takes precedence. Collection
snapshots follow the selected price key, portfolio replay preserves earlier
shared quotes only until an owned quote or withdrawal, and an open additions
breakdown refreshes prices learned during the same selected period. Regression
coverage was added for these paths and same-period refresh. This entry's
unverified status is superseded by the dated 2026-10-31 verification above.

# 2026-10-30 — High-confidence review fixes

Follow-up based on `db318a8`, committed as `00942d9`, `6813f22` and `4d420ab`,
preserving the existing sale/trade work:
closed the certified-card restore/reacquisition loophole; aligned raw history
correction eligibility with the writer's remaining-quantity check and explained
the partial-claim restriction; moved metadata application to the existing
background model actor with fresh-context serialization and generation checks.

Undo uses the actual removal/history timestamp and expires in Collection and
Portfolio. The timestamp is optional snapshot JSON, retaining older decoding
and pre-ledger restoration. Removed the unused photo-workflow state and the
now-unused history card index. No new actor, dependency or SwiftData model field.

Baseline: 111 focused tests passed. Both new regressions reproduced the old
certificate duplication/main-actor blocking before the fixes. Final Debug
simulator verification: **208 passed, zero failures/skips** (202 ownership,
normalization, ledger, item-kind, schema and digest tests plus six cross-game
and construction/workflow checks). Existing compiler diagnostics remain.
Artifacts are on the external volume under
`CodexBuilds/TradingCardScannerReviewFixes-20261030/`; the initial full-T7 build
failure was superseded by the passing baseline on the other external volume.

See the [implementation ledger](docs/plans/october-refinement-implementation-plan.md).
Graded-refresh scheduling, measurement-only performance work and gated production
URL activation remain deferred. No physical-device, live-provider, CloudKit,
rendered UI, archive or release acceptance is claimed. No deployment was made.

# 2026-10-29 — Saved-card artwork and price-history identity repair

At `44b1831`, fixed Collection grid/detail artwork
requests that omitted the catalog identity required by the existing Classic
fallback. The wider sweep repaired the same omission in Portfolio thumbnails,
historical addition tiles with retained snapshots and Browse's owned-card fan.
Resolved IDs survive imported ownership keys. Extended the existing reviewed
artwork join to all 196 products across 30th Celebration, Classic Collection
and eight Mega Evolution Energy cards; no schema migration or re-import.

History now uses those reviewed product/finish identities and all 90 Trick or
Trade mappings ahead of stale original-release handles. Corrected cache keys
bypass unrelated earlier misses, and a modern Unlimited marker does not trigger
a redundant name search. Exact product, English/raw/USD, Near Mint and finish
checks remain required. No provider history is synthesized from a current quote
and no portfolio accounting history is rewritten.

The initial simulator selection passed 154/154. Final expanded selections
executed 326 cases: 320 passed, six Lorcana live/candidate opt-ins skipped,
zero failures. The six Yu-Gi-Oh! history controls were run by their actual test
class separately. Build data/results are on the external SSD under
`CodexBuilds/TradingCardScannerMVP_fixed_v4/collection-detail-redesign/DerivedData/Logs/Test/`;
final result names end in `18-05-27--0600.xcresult` and
`18-09-12--0600.xcresult`. Existing compiler/platform diagnostics remain;
this is not a warning-free or full-target claim.

All 196 reviewed full-size image endpoints returned HTTP 200/image MIME on
HEAD checks. Misty and Crobat G downloads also decoded and visually retained
the anniversary stamp. The bundled sweep found 844 rows without stored image
URLs; 653 have an existing allowed derived path and 191 need separate source
verification. Those counts include variant/print-run slots and are not a live
missing-card census. See the [artwork authority](docs/plans/artwork-fallback-plan.md)
and [history authority](docs/plans/price_history_chart_plan.md). No authenticated
history, physical-device installation, provider-wide, CloudKit or release
acceptance is claimed. The implementation and tests are committed through
`9aeeff4`.

# 2026-10-29 — Launch-speed branch native verification

Fetched and checked out `claude/launch-speed` at `c557499`, preserving the
existing listing-photo work. Corrected only the One Piece concurrency fixture's
server capture timestamps so an older delayed feed cannot masquerade as a newer
capture. The dedicated iPhone 17 / iOS 27.0 simulator selection passed all 186
launch/catalog/ownership/migration tests with zero failures/skips/runtime warnings.
Earlier shared-simulator attempts were superseded because concurrent photo UI
launches terminated the test host.

The full test target completed with 2,693 passed, six failed and 16 skipped.
Two StoreKit product-loading failures passed in isolation; interrupted-purchase
acceptance skipped because local StoreKit granted an entitlement early, leaving
sandbox follow-up open. Collection-key, graded-grouping and SwiftData
notification-key assertions still failed. Eight
full-run warnings concern SwiftUI State/Environment access in unhosted test views.
The full target remains failed. Release device code compiled with signing
disabled; normal signing failed on missing iCloud provisioning entitlements.
Device installation, collection changes and first/repeat launch measurements
were not performed. See [RF-1](docs/plans/release_followups.md) for the precise
failures, external evidence location and remaining device workload/signing gates.

# 2026-10-29 — Daily price delivery implementation (in progress)

Removed app requests to upstream TCGCSV across the shared product source and
Pokémon service. Default transports use the configured app-owned HTTPS feed,
block redirects/upstream URLs, and require a consistent daily build and original
server capture date. Missing, future, mixed and 24-hour-old metadata cannot
create current observations. Existing cached/saved values retain their dates.
Added the YGO daily source with dated bundle recovery for offline acquisition;
fresh null lanes and identity/cancellation errors cannot borrow another edition.

Prepared a scoped static publisher and full-site restoration contract using the
existing hosting path. The YGO candidate job reuses its exact raw capture, with
start/end build markers; other groups are fetched once per build. Sixteen Python
publisher/restoration cases passed, hosting cache validation passed, and YAML and
shell syntax checks passed. Initial native checks proved endpoint denial and
provenance preservation; the two-class run had 62 passes, six expected opt-in
skips and one outdated malformed-feed error expectation. That expectation is now
aligned with the new provider-rejection contract and its focused rerun passed.
Final native selections are still running. Logs/results now resolve to external
SSDs through the verified build-storage links.

The production feed endpoint remains empty. Uncached feed-backed prices in this
intermediate build require approved publication/readback and activation before
release. No deployment, workflow dispatch, credentials, signing or production
catalog activation occurred. See the [finding ledger](docs/audits/feature-completeness-review-2026-10-29.md)
for the exact scope and remaining gates. Graded support and other catalog/release
gaps remain open.

# 2026-10-29 — External build storage verification

Paused implementation at the owner's instruction and checked build/test/cache
locations before continuing. Verified 39,737 files / 12,983,327,216 bytes during
the content-hashed relocation of XcodeBuildMCP workspaces, Node tooling caches,
Python caches and Swift generated sources. Existing/concurrent moves of the
default Xcode DerivedData, archives, products, IDE cache and repository artifacts
were rechecked. All 16 inspected artifact/cache paths resolve onto T7 or Keller
Family Photos, both reported as external solid-state volumes. Compatibility
symlinks retain tool paths; DerivedData, compiler module caches and SourcePackages
remain external. The relocation report is outside the repository at
`CodexBuilds/TradingCardScannerMVP_fixed_v4/InternalBuildStorage-20261029/relocation-report.json` on the external SSD.
Updated generated-path ignore rules so external links cannot be staged as source.
Source files and concurrent Browse changes were preserved. Apple-managed simulator
runtime installation is separate from these build/cache locations.

# 2026-10-29 — Feature completeness remediation (in progress)

Repaired normal-runtime Lorcana raw history by resolving the discovery wrapper's
reviewed physical registry. Three focused native tests passed, including catalog
and collection requests sharing the exact listing cache, unsupported finishes,
withdrawal, and existing remapping/in-flight checks. The research-runtime test
remains a separate control. Magic now retains expired validated modern metadata
for provider outages without renewing its price age; all 22 content-kind tests
pass, including reopened 90-day-old data, unseen-card refusal and identity
rejection. Initial offline failures were corrected and the whole focused class
rerun. README now states the first-use/token/historical offline boundaries.

Pricing Settings now explains the actual JustTCG features, the gap-filling
toggle and key recovery. Storage Settings explains CSV's recovery limits.
Standard and accessibility-size Settings captures were inspected, including
scrolling and final captures. The isolated Debug/local routes wait for view
appearance; initial fixed-delay captures had shown startup. Saved-key rendering
and save/remove interaction remain unverified because secure-field automation
did not change the input. No credential was saved. See
[the checklist](references/pricing_settings_success_checklist.md).

The final broader run passed 54 tests with six explicit opt-in/workspace skips;
the separate actual `YuGiOhMarketHistoryTests` class passed all six tests.
An earlier selection naming its source file instead of class discovered none
of those cases and is not counted. History now applies the same exact raw
English/USD/condition/printing uniqueness filter to Lorcana/One Piece/YGO;
the normal Lorcana fixture rejects earlier foreign and graded rows. Logs,
xcresults and screenshots are on the external SSD. Provider
access, graded expansion, data coverage and owner-controlled distribution gates
remain open; no deployment, purchase, credential change or release certification
is implied. See the [finding ledger](docs/audits/feature-completeness-review-2026-10-29.md).

# 2026-10-29 — Cross-game feature completeness review

Completed a source/data capability pass against clean base `b03a74f`; the
[dated matrix and findings](docs/audits/feature-completeness-review-2026-10-29.md)
separate a newly identified normal-app Lorcana raw-history mapping defect and
TCGCSV device-access, Magic offline, graded-action and
provider-setup issues from previously recorded Lorcana/One Piece/release gaps.
Recomputed the Lorcana payload: 3,582 discovery rows, 1,749 physical records in
sets 1–8, 1,460 discovery rows in sets 9–14 and 3,364 physical mapping lanes.
Seven read-only data/configuration assertions passed. A temporary native
characterization and existing control both passed, reproducing that normal
Lorcana registration loses a reviewed raw-history mapping while the research
runtime resolves it. The normal service throws `noListing` before HTTP; the
passes characterize the defect, not feature acceptance. Evidence and the
reproduction patch are retained on the external SSD. The temporary test was
removed afterward; no application/test source, credentials, collection data,
publication, device or release settings remain changed. No live pricing
coverage is claimed. Updated the document
map/audit so the capability gaps remain visible across later reviews.

# 2026-10-28 — Refinement review implementation

Validated and implemented the eight code findings from the comprehensive review:
edition pseudo-finishes cannot be newly saved by finish correction; unknown
finishes retain truthful labels; the first revision baseline reconciles same-count
ownership edits; shared market-history fetches cancel when their last consumer
leaves; saved Pokémon/Magic slabs reload exact catalog finish alternatives;
listing-photo tasks/files survive temporary inspection and reset correctly on
exit; Browse directories publish independently with stale-response guards; and
Portfolio period controls scale and reflow with 44-point minimum targets.

Regression source covers identity/ledger preservation, model/projection labels,
same-count launch edits, history consumers and quota, exact slab alternatives,
shared-file lifetime, independent directory publication, cancellation and retries.
A DEBUG-only `ListingPhotos` route generates its own pixels for private-media-free
inspection. Existing source changes and untracked files were preserved.

Implementation is complete. The final signed Debug selection ran 472 cases:
470 passed, one failed and one skipped. All nine new regressions passed. The
existing StoreKit purchase test failed with the simulator's "No transactions in
response" error, then passed in isolation using the same compiled test products.
The existing interrupted-purchase case skipped under its SDK/runtime guard; the
combined run is not represented as fully green. Debug compilation passed, and the
optimized ReleaseLocal simulator build's native log ended with `BUILD SUCCEEDED`
after the plugin's five-minute response timeout. Both build products and result
bundles use `/Volumes/T7/CodexBuild/TradingCardScanner-Refinement/` (plugin-managed
test product copies/logs also live in its standard workspace).

Inspected Portfolio period controls at normal and largest accessibility text
sizes: the latter uses two columns with readable labels. The synthetic listing
fixture opened its full-screen inspector and returned to ten prepared outputs
with Export still available. Automatic approval review blocked photo-picker
inspection because it could expose unrelated personal media; the generated-only
route supplied the safe alternative. A 326-file source/project hash snapshot
matched before and after final verification. Documentation links and diff
whitespace checks passed. This is scoped simulator evidence, not a full suite,
physical-device, live-provider, archive or release certification.

The owner explicitly kept privacy/support publication and URL configuration
deferred. Device latency, real camera/Photos/AirDrop behavior and release gates
remain separate acceptance work. Shared photo exports are retained for the process
and retired by the next process's existing temporary-directory sweep; initial
store reconciliation deliberately adds one launch read/replay to protect accuracy.

# 2026-10-28 — Classic artwork repair installed and verified on the iPhone

After the owner handled Keychain signing, the normal optimized device build
completed successfully and was installed in place on the unlocked iPhone.
Source hashes match the 12-test artwork patch. Normal-launch Device Hub
observations confirmed Classic artwork for Charizard, Lugia (via local search)
and neighboring cards, with progress/finish rows present. No uninstall, seed,
collection edit or cache reset was performed. Keyboard capture/mirroring were
released. Full-size detail/global-search rendering and all 30 cards on the
phone were not individually checked; the endpoint check covers all 60 URLs.

The installed binary also includes the 15-test focus cleanup. Its unmirrored
snapshot comparison remains pending; no full hang-free acceptance claim.
See the [updated artwork report](docs/audits/classic-collection-artwork-repair-2026-10-28.md).

# 2026-10-28 — Classic Collection artwork recovery

Investigated the owner's blank Classic Browse artwork. TCGdex returned
`image: null` for Charizard/Lugia; checked Scrydex image paths returned HTTP 403.
The shared card-artwork source now appends existing reviewed exact TCGplayer
product images for Pokémon / `30th-c`, preserving original URLs first. Browse
tiles, global card search and catalog detail supply exact card/set identities;
names or repeated printed numbers never select a product. Unknown IDs and
wrong-game/wrong-set contexts remain excluded. No identity, finish, price,
ownership, scanner, schema or cache-policy change; no data/cache reset.

All 60 thumbnail/full-size endpoints for the 30 reviewed cards returned
HTTP 200/image MIME. Charizard and Lugia were visually checked for the 30th
anniversary artwork. Optimized native verification passed **12 tests**, zero
failures/skips and no finalized runtime warnings. The normal device build
compiled through linking but is waiting on a protected macOS Keychain signing
prompt. The owner was asked to handle it; installation and phone rendering
remain pending. The older signing build was interrupted so this binary also
contains the already tested search-focus cleanup; its snapshot comparison
remains open. No commit, push or release acceptance.

See the [artwork recovery report](docs/audits/classic-collection-artwork-repair-2026-10-28.md).
Build/test results, public artwork samples and endpoint/source hashes remain
outside the repository on T7.

# 2026-10-28 — Browse keyboard/layout repair and direct typing evidence

Removed unused full-screen viewport observation on iOS 18+ while preserving
the iOS 17 pagination fallback. Reserved the native search clear target so
first/last-character edits do not resize the input. Installed that optimized
layout patch in place. The owner typed directly on the phone with mirroring
off and reported smooth behavior. The 73.92-second trace captured 29 off-main
projections at 0.205–0.856 ms (median 0.244 ms), with no detected typing hang.
It still captured 478.61 ms initial app/Collection layout and 451.16 ms
background snapshot stalls; no first-entry marker was exported in this run.

Added native focus cleanup on resign-active before background snapshotting,
preserving the query. Final optimized verification passed 15 tests, zero
failures/skips and no finalized runtime warnings, including a new hosted
input-width/focus/query-retention regression. The device rebuild compiled
through linking but is waiting on a macOS Keychain signing prompt. The protected
security window cannot be automated; the owner was asked to handle it and unlock
the iPhone. Focus-cleanup installation and snapshot comparison remain pending;
full hang-free acceptance remains open. No collection/cache reset was used.

See the [focused remediation evidence](docs/audits/browse-performance-repair-2026-10-28.md#keyboard-and-snapshot-remediation--2026-10-28).
Raw traces, hashes and build/test results remain on T7 outside the repository.
No commit, push or release acceptance.

# 2026-10-28 — Browse repair installed and profiled on the physical iPhone

Built normal signed ReleaseLocal (`-O`, whole-module, no DEBUG fixture flags)
and updated ScanStash in place on iPhone 15 Pro Max / iOS 27.0.1. Source hashes
match the previously tested repair; app/dSYM UUIDs match. Application source
remained unchanged. No collection reset, uninstall or cache-clear command was
performed. All 616 existing cache and 174 Application Support entries survived the
installation. Ordinary use then added/evicted artwork and HTTP cache entries
under unchanged policies; all Application Support entries remained present.

The 160.51-second physical trace covered Collection → Browse → Pokémon → Sets
→ Destined Rivals, initial empty query, incremental/rapid typing, clearing and
Back/reopen. First-usable markers were **131.00 / 120.63 ms**; ten nonempty
typing projections were **0.236–0.843 ms**, median **0.334 ms**, all off-main.
Rendered results/progress/finish rows and clearing/reopening were checked.
Normal launch additionally confirmed a final nonmatching character produces
the empty result, then clearing restores the full set. App remains open there.

Hangs detected **two microhangs**: **260.16 ms** in keyboard setup before the
set opened, and **334.45 ms** in snapshot/SwiftUI layout after rapid typing.
Neither overlaps entry or query-worker intervals. Matching-symbol CPU evidence
does not isolate automation from ordinary UIKit/render costs; full hang-free
acceptance remains open. A 120-second follow-up captured another **132.15 ms**
entry and no hangs but no card typing because Device Hub did not expose the
software keyboard. It is not accepted as a clean typing run. Instruments attach
lookup failed; launch-under-recording worked. No pre-patch device speedup claim.

Detailed scoped evidence and limits are in the
[Browse report](docs/audits/browse-performance-repair-2026-10-28.md#physical-device-follow-up--2026-10-28).
Raw trace/metadata/build artifacts remain on T7 under
`CodexBuild/TradingCardScanner-BrowseDeviceEvidence/`, outside the repository.
No commit, push, merge or release acceptance.

# 2026-10-28 — Focused Browse entry and local-search performance repair

Started on `main` at the supplied baseline `e92db19`; preserved existing
documentation edits. Set presentation now prepares normalized text, number keys
and grouping identities once per changed snapshot, filters retained ordering on
an actor and rejects obsolete/canceled publications. Search remains immediate.
Directory fallback uses prepared ownership buckets; completion prepares each
available game without waiting for unrelated catalogs and invalidates stale
ownership/tier/catalog results. Provider pacing/concurrency, image loading,
price batching, writers, persistence schema and catalog authority are retained.

Optimized iPhone 17 / iOS 27.0 hosted fixtures: Destined Rivals first empty-query
projection **4.49 → 2.54 ms**, typing median **1.73 → 0.246 ms**. Twelve requests
now use one preparation/ascending sort and ten projections. The frozen original
directory fallback took **5.71 seconds** for 2,000 synthetic rows / 60 sets
(120,000 row visits); prepared lookup took **0.46 ms**, after a **105 ms** complete
ownership-index build on the existing background projection boundary in production.
These are fixture costs, not physical-device/frame-delivery speedup claims.

Final native verification: **37 focused + 5 existing shared-ownership cases
passed**, zero failures/skips; both finalized summaries have no runtime warnings.
Includes hosted navigation/scroll/pagination/reappearance, stale results, same-count
catalog replacement, ownership/tier/price changes, finish grouping, exact cross-game
membership and a delayed/failed unrelated directory. Plain ReleaseLocal could not
compile the existing DEBUG-only test seams; accepted runs retain ReleaseLocal `-O`
optimization with those seams enabled. The baseline MCP response timed out, but
its completed passing result was recovered. Final verification used direct
xcodebuild logging on the T7 SSD. `git diff --check` and changed-document link
checks pass. Full evidence and remaining limits are in the
[Browse repair report](docs/audits/browse-performance-repair-2026-10-28.md).

The discoverable physical iPhone required unlocking, so no device install/trace
or hang acceptance is claimed. History projection, the M08 first-baseline
same-count gap and other profiling candidates remain separate. No commit,
push, merge, publication or whole-app/release acceptance.

# 2026-10-27 — M07 first slice: usable graded finish correction actions

Fix finish now appears only when the existing resolver supplies a different
valid finish ID. The Printed finish label and saved value (including Not
determined) remain visible for the same eligible acquisitions. The menu excludes
the current finish, and its explanatory copy appears only with the action.
Existing reviewed pattern/stamped/printing alternatives, pending-write guard,
accessibility label and correction writer remain. No global finish list,
catalog fetch, state/model refactor or persistence policy change was added.

Three new regressions cover ordinary Pokémon/Magic known/unknown finishes,
reviewed singleton/multiple alternatives, pattern/stamped supplements and the
separate print-run axis. The bounded Debug iPhone 17 / iOS 27.0 Simulator
selection passed **124 tests, zero failures/skips**: three new M07 tests, two
existing supplemental-options tests, all 43 CollectionItemKind and all 76
CollectionActivityHistory tests. Existing correction/binding/quantity/Undo and
authorization regressions are reused. The finalized summary has no runtime
warnings or test failures. Visibility and retained finish text are source-checked;
these native tests exercise the exact option helper used by the view.

Tested source/test revision: `e92db193be32024304de5cf24cdc8017b69ed3f6`.
Work began on clean `54af5ec`; after interruption the same implementation/tests
were already committed in `e92db19`, with a clean worktree. That commit was
preserved; this resumed pass made no commit or push. Its patch from `54af5ec`
matches `final-tested.patch` SHA-256
`0ad5ae96318eb9cf79bb6c63ab2445a6459973ea82ebfcc0cdc40cae7358a9c0`.
The first build failed before tests because the outer detail facade did not
yet forward the new helper; corrected before the next build. The next run
compiled and began tests, then was interrupted without a finalized bundle.
The final `xcodebuild test-without-building` reused that build and the same
bounded selection, with serial execution and a 120-second per-test limit;
exit 0. No incomplete run is counted as passing evidence.

External SSD evidence:
`CodexBuildArtifacts/TradingCardScannerM01/M07-first-slice/` on the external SSD.
`resumed-focused.log` contains the exact invocation and per-case results;
`resumed-focused.xcresult`, `resumed-summary.json` and `final-tested.patch` retain
the accepted evidence. The same root's earlier `focused` and `final-focused`
artifacts preserve the build failure and interrupted run. Derived data remains
in the sibling `DerivedData` directory; temporary run data stays on the SSD.

Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md#m07-graded-finish-correction-often-offers-no-correction)
and documentation audit. Source HIG gate: PASS, no source issues identified;
native controls/system text remain, no prompt/tap added, and misleading no-op
actions removed. Broader catalog-backed alternative discovery is deferred.
Rendered phone/tablet, Dynamic Type/VoiceOver, physical-device, live-provider,
CloudKit, full-suite, archive and release acceptance remain unverified.
M08 and later findings are unchanged.

# 2026-10-27 — PR #5 focused verification of review follow-ups

Source review of `019ca6f`..`c091381` found three follow-ups. After M01, a
certless scanned slab never rewrites an existing holding's finish (exact match
or new holding), but the scanner/raw-conversion preflight still requested the
price-identity gate whenever a same-grade certless row had a different finish,
cancelling an active price refresh for an ordinary insert. The preflight now
flags only an unknown-finish refinement, and unbound certless scans skip it;
the in-write retry remains authoritative. History's loading flag no longer
sticks when storage is not ready, and the now-unused sealed promotion
preflight is removed. The original store-level regression is retained.

Verified branch `claude/review-followups-2026-10-27`, tested base
`7a72ff8f499aa29da27fbe68686f5f29a3e8ae6a`, plus the verification (then uncommitted)
patch SHA-256 `31bf929e4809a4e419526ae4fb1d28a1f547f15fbb8798004cc72377b49e9748`.
Started from clean `main` at `c0913819c5450f8da1a8a6adc1bfda8573df2633`;
GitHub PR head matched the requested reviewed head before checkout. No unrelated
work was changed; no commit, push or merge was performed during verification.

Two new refresh regressions directly call both changed ScannerCollectionWriter
preflight overloads for unbound certless scans and raw conversions, each with
an existing unknown or different finish. With ownership enforcement enabled,
preflight is false and the write succeeds in one attempt without an identity
permit. Both holdings retain distinct keys/finishes, one copy each, no vendor or
certificate binding, correct ledger quantities and valid activity lineage; raw
conversion leaves no raw copy. The shared refresh controller remains in flight
through each write and its paused stub fetch completes once without replay or
preemption. The refresh uses a separate in-memory fixture store; this is not an
end-to-end scanner UI or live-provider cancellation claim. Existing bound/
certified repair and stale-preflight retry coverage was reused.

Extracted only the History loading/token wrapper into its existing read-state
type, retaining the view's read/error handling. Two new regressions prove a
missing token clears loading before work runs, and an obsolete cancelled request
cannot clear a newer active request's loading flag; the newer request clears its
own flag. This tests the same wrapper used by the view, without a view-model
refactor or rendered UI acceptance.

Final Debug iPhone 17 / iOS 27.0 Simulator result: **251 passed, zero failed,
zero skipped** (43 CollectionItemKind, 76 CollectionActivityHistory, 126
ScannerViewModel, 6 selected PriceRefreshLifecycle). Finalized xcresult summary
has no runtime warnings or test failures. Unchanged test-target compiler
warnings and App Intents metadata notices remain. The first invocation was
interrupted (exit 75) after the new fixture seeded outside the required
serializer and asserted. After that fixture correction, the same selection
passed, but its synthetic refresh row logged a missing-ledger diagnostic.
Seeding that row through the production acquisition path removed the diagnostic;
the final complete selection passed again (exit 0). These were related fixture
corrections only; all three invocations reused the same SSD build and selection.

External SSD evidence root:
`CodexBuildArtifacts/TradingCardScannerM01/PR5-20261027/` on the external SSD.
`accepted-focused.xcresult`, `accepted-focused.log`, `accepted-summary.json`,
`accepted-tested.patch`, its SHA-256 file and `verification-command.sh` preserve
the final evidence; earlier logs/results/patches are retained separately.
The exact test invocation in that script was:

```sh
pr5_root="${EXTERNAL_SSD_ROOT:?Set to the external SSD root}/CodexBuildArtifacts/TradingCardScannerM01"
pr5_run="$pr5_root/PR5-20261027"
TMPDIR="$pr5_run/tmp" xcodebuild test \
  -project TradingCardScanner.xcodeproj -scheme TradingCardScanner -configuration Debug \
  -destination 'platform=iOS Simulator,id=A23ECC25-0B75-4735-B26F-491044CDAF28' \
  -derivedDataPath "$pr5_root/DerivedData" \
  -parallel-testing-enabled NO -collect-test-diagnostics never \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 120 \
  -resultBundlePath "$pr5_run/accepted-focused.xcresult" \
  -only-testing:TradingCardScannerTests/CollectionItemKindTests \
  -only-testing:TradingCardScannerTests/CollectionActivityHistoryTests \
  -only-testing:TradingCardScannerTests/ScannerViewModelTests \
  -only-testing:TradingCardScannerTests/PriceRefreshLifecycleTests/testStaleIdentityPreflightRetriesOnceInsideAuthorizedGate \
  -only-testing:TradingCardScannerTests/PriceRefreshLifecycleTests/testAddGradedUsesPermitForUnboundSlabIdentityRewrite \
  -only-testing:TradingCardScannerTests/PriceRefreshLifecycleTests/testAddScannedGradedUsesPermitForVariantIdentityRewrite \
  -only-testing:TradingCardScannerTests/PriceRefreshLifecycleTests/testAddSealedUsesPermitForUnboundIdentityPromotion \
  -only-testing:TradingCardScannerTests/PriceRefreshLifecycleTests/testUnboundCertlessScanPreflightPreservesActiveRefreshAndOwnership \
  -only-testing:TradingCardScannerTests/PriceRefreshLifecycleTests/testCertlessRawConversionPreflightPreservesActiveRefreshAndOwnership \
  > "$pr5_run/accepted-focused.log" 2>&1
```

Also inspected the finalized bundle with `xcrun xcresulttool get test-results
summary --path <evidence-root>/accepted-focused.xcresult` and ran
`git diff --check`. Simulator/stub and focused-suite evidence only: no physical
device, provider, CloudKit, full-app audit, archive or release acceptance.

# 2026-10-27 — M06 collection owned-game filter choices

Three native regressions reproduced the Game picker offering only Pokémon and
Magic despite held Lorcana, Yu-Gi-Oh!, One Piece and a retained unknown identity.
The picker now receives unique owned games from the full collection snapshot,
only while presented, independent of search, item-kind and selected-game filters.
Existing identity descriptors determine stable order/labels; retained unknown IDs
remain selectable with their raw labels. If a last holding disappears, the current
game remains a valid selection until changed or cleared. No browse, pricing or
collection-write capability enabled; no fetch, task, model or cache added.

All three focused regressions pass. They cover mixed/retained identities,
empty/subset collections, stable order/labels, exact query results/copy counts,
selection retention/clearing and the real picker binding's game-scoped resets.
Set/finish/treatment clear on a game change; same-game selection and all other
filters retain their behavior. Expanded verification on iPhone 17 / iOS 27.0
Simulator: **124 passed, zero failed/skipped** (46 CollectionQuery, 42
CollectionItemKind, 36 BrowseCollection). Finalized summaries contain no runtime
warnings. Evidence is on the external SSD under
`CodexBuildArtifacts/TradingCardScannerM01/Evidence/M06-*`.

Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md#m06-collection-game-filter-omits-owned-games),
documentation map and audit. Source HIG gate passes; rendered phone/tablet
sheet/inspector and VoiceOver acceptance remain unverified. No device/provider/
CloudKit/full-suite/release acceptance claimed. M07 and later findings unchanged.

# 2026-10-27 — M05 opening readiness hold removed

Reproduced the actual hosted opening container waiting about 444 ms on fast
readiness and 757 ms after a slower load. Removed the pre-reveal sleep and two
unused hold constants. Handoff now starts at readiness, retaining the existing
fade/scale, Reduce Motion reveal, post-reveal settling, loading/restoration gates
and recovery/session-reset behavior. No new production API, state or abstraction.

Added two hosted regression cases: fast/slow handoff within 100 ms with reveal
completion, and cancellation of old settling on phase reset plus blocked-startup
recovery exposure. All nine focused opening tests pass. Fixed readiness-to-handoff
was about 32 ms fast / under 1 ms slow in that run. Expanded verification on
iPhone 17 / iOS 27.0 Simulator selected 69 opening/storage-bootstrap/storage-policy/
launch-executor cases: **68 passed, zero failed, one skipped**. The skipped
data-protection test requires a locked physical device. Expanded hosted timings
were about 1.5 ms fast / 0.7 ms slow. Finalized summaries contain no runtime warnings.
The first new fixture build tried to override a read-only SwiftUI environment
value; corrected before accepted baseline evidence. Evidence is on the external
SSD under `CodexBuildArtifacts/TradingCardScannerM01/Evidence/M05-*`.

Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md#m05-opening-handoff-adds-waiting-after-readiness),
documentation map and audit. Source HIG gate passes; visual/VoiceOver/native
Reduce Motion and Release-device cold/warm interaction acceptance remain
unverified. Simulator handoff measurements do not certify total launch latency,
touch delivery or release readiness. No later finding changed.

# 2026-10-27 — M04 reviewed UI ownership scope completed locally

Finished sealed add/Undo, Browse release-order backfill and Portfolio quantity
repair using the existing background writer and fresh serialized transactions.
The caller sweep additionally moved CSV-import and collection-delete exclusive
lock acquisition off the UI thread while retaining same-task authorization and
the existing token barrier. Pending feedback, repeat-action guards, cancellation
and storage-generation checks protect current UI state. Backfill preserves price
lineage; repair refuses mixed/stale defects without changing owned quantities.
Removed redundant sealed preflight branches; no schema or new actor added.

The native legacy characterization reproduced five blocking paths at about
510–632 ms under a forced 500 ms hold. Seven focused regressions pass, covering
responsive heartbeats, durable results, lineage, exact Undo, real promotion,
stale repair refusal and canceled/retired exclusive-session cleanup. Expanded
verification on iPhone 17 / iOS 27.0 Simulator selected 616 cases: **615 passed,
zero failed, one existing opt-in benchmark skipped**. Finalized result summaries
contain no runtime warnings. Includes all 74 history, 42 item-kind and 36
BrowseCollection cases, executor, hosted detail/deletion, artwork, CSV resume,
ownership stress and earlier pricing/scanner/refresh selections. The initial
sealed fixture build omitted required `imageURL: nil`; corrected before the
accepted baseline. Evidence remains on the external SSD under
`CodexBuildArtifacts/TradingCardScannerM01/Evidence/M04-completion-*`.

Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md#m04-completion-and-caller-sweep--2026-10-27),
documentation map and audit. No further named M04 UI action implementation slice
remains; earlier open-slice entries below are historical. Broader automatic
catalog/normalization, Magic migration, portfolio epoch and shared price/cache
service transactions remain outside this UI ownership repair and are not
certified as nonblocking. Source HIG gate passes; Release-device latency,
rendered pending/back/Cancel/VoiceOver, provider/CloudKit/full-suite/release
acceptance remain unverified. Later findings were not implemented.

# 2026-10-27 — M04 graded-picker acquisition writes

Reproduced the confirmation's synchronous write blocking a queued main-thread
heartbeat for about 669 ms under forced 500 ms contention. One method on the
existing scanner writer/private executor now runs the unchanged store add,
listing price, promotion, certificate and lineage work off-main. Value inputs
and a mutation receipt cross the boundary; post-lock cancellation/storage checks
reject queued obsolete work. The main-actor optimistic promotion preflight and
duplicate gate branches are removed; the existing in-write permit and same-task
retry remain authoritative. The real promotion test requires two attempts and
preserves one physical copy/acquisition with migrated lineage.

The confirmation's save task is view-owned so departure cancels queued work;
already-started transactions remain atomic. Pending progress/certificate pause
preserve navigation and the immediate repeat-tap guard. Canceled/retired results
do not call the success/dismiss callback. Selected-listing pricing, including an
explicit listing with unrecorded physical finish, stays distinct from M02's
automatic binding rules. No store/provider policy, new actor or schema added;
production code size is unchanged while UI coordination is simpler.

All five focused native tests pass. Expanded verification on iPhone 17 / iOS 27.0
Simulator selected 609 cases: 608 passed, zero failed, one existing opt-in
benchmark skipped; finalized summary inspected with no runtime warnings. Includes
all 42 item-kind, 67 history and 36 BrowseCollection cases, both executor tests,
hosted detail/deletion, artwork, ownership stress and earlier M01–M04 selections.
Evidence is on the external SSD under
`CodexBuildArtifacts/TradingCardScannerM01/Evidence/M04-graded-picker-*`.
Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md)
and documentation map/audit. HIG source gate passes; rendered pending/back/Cancel/
VoiceOver, ordinary device latency and provider/release gates remain unverified.
M04 stays open for sealed acquisition, Browse release-order backfill and Portfolio
quantity repair; no later finding implemented.

# 2026-10-27 — M04 catalog/raw acquisition writes

Reproduced blocked main-thread heartbeats in raw catalog add, acquisition Undo
and catalog-price checkpoint under a forced 500 ms lock hold (about 524–647 ms).
These transactions now extend the existing scanner writer and private executor.
Catalog details/resolution/print run cross as values; the fresh transaction stages
and saves the acquisition with its actual stored price identity before returning
a receipt. Imported aliases, source/provenance, finish/edition and lineage stay
intact. Post-lock cancellation/storage checks reject queued obsolete work.
Ownership and price remain separate: price failure returns the durable receipt
and warning rather than retrying acquisition. Initial and callback quote
checkpoints run on the worker; shared fallback resolver identity-cache work is
unchanged. Pending UI pauses overlapping add/Undo and starts the six-second Undo
window after the receipt, retaining navigation and mutation-matched completion.

All eight final focused native tests pass, including failed final save rollback,
exact/repeated Undo, intentional copies, imported alias price identity, editions,
invalid quote rollback, post-commit price failure, stale quote provenance and
queued lifecycle invalidation for all three methods. Initial fixture builds
needed the required source-variant string. The first focused run exposed a wrong
non-USD rejection assumption; the fixture now uses a negative USD amount. A
separate native red test caught a freshness regression in the first worker
version; the accepted version mirrors checkpoint replay's actual-write-time
comparison while retaining the quote's original retrieval time. Neither provider
currency support nor the original checkpoint freshness policy was changed.

Expanded native verification on iPhone 17 / iOS 27.0 Simulator selected 604 cases:
603 passed, zero failed, one existing opt-in benchmark skipped. Finalized summary
inspected with no runtime warnings. Includes all 67 history and 36 BrowseCollection
cases, three earlier artwork cases, both executor tests, seven hosted detail/
deletion cases, ownership stress and previous M01–M04 selections. The catalog
detail view no longer calls the synchronous serializer or saves price contexts
directly. Evidence is on the external SSD under
`CodexBuildArtifacts/TradingCardScannerM01/Evidence/M04-catalog-raw-*`.
Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md)
and documentation map/audit. Source HIG gate passes; rendered pending-state/VoiceOver,
ordinary device latency and provider/release gates remain unverified. M04 stays
open for graded/sealed additions, Browse release-order backfill and Portfolio
quantity repair; no later finding implemented.

# 2026-10-27 — M04 detail artwork/metadata writes

Reproduced all four synchronous transaction shapes blocking queued main-thread
heartbeats for about 507–538 ms under forced 500 ms contention. Moved photo
normalization/file creation and artwork mapping/removal, graded finish correction,
and marketplace persistence to the existing detail writer's dedicated executor.
Fresh metadata/claim/lineage checks, shared-file references, retained-game local
suppression and the task-bound identity gate remain. File cleanup belongs to the
worker: pre-commit failure removes the minted file; cancellation after commit
cannot delete referenced artwork. The current mapping is read inside the
transaction, rather than captured by the UI before waiting. User actions reuse
pending controls with a native toolbar spinner; navigation remains available.

The first focused run caught a new graded-ledger test assumption and reproduced
a repeated-finish no-op Debug assertion. The exported crash stack points at the
repeat call: read-through identity repair dirties the context, then the current
finish returns no mutation. The detail worker explicitly rolls back that no-op
context. The corrected test verifies the existing graded behavior: one quantity
event, one correction activity, unchanged quantity, no repeated mutation. Real
graded authorization traverses the existing retry gate in the same task.

All six focused cases pass. Expanded native verification on iPhone 17 / iOS 27.0
Simulator selected 557 cases: 556 passed, zero failed, one existing opt-in
benchmark skipped; finalized summary inspected with no runtime warnings. Includes
all 59 history cases, both executor tests, seven hosted detail/deletion cases,
ownership stress, refresh structural races and all earlier M01–M04 selections.
Three extra artwork selectors initially used the file name instead of their
actual XCTest class; the corrected separate prepared-build run passed all three
with zero failures/skips or runtime warnings in its finalized summary. Evidence is on the
external SSD under `CodexBuildArtifacts/TradingCardScannerM01/Evidence/M04-detail-metadata-*`.
Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md)
and documentation map/audit. No synchronous serializer calls remain in the detail
view. M04 remains open for catalog/raw, graded-picker, sealed acquisition and
Portfolio quantity-repair writes; no later finding implemented. Source HIG gate
passes; rendered pending-state/VoiceOver, PhotosUI/device memory, ordinary
Release-device latency and release gates remain unverified.

# 2026-10-27 — M04 undo-banner restoration

Reproduced the synchronous Collection/Portfolio undo sequence blocking a queued
main-thread heartbeat for about 518 ms under a forced 500 ms lock hold. Both
banners now await a snapshot-restore overload on the existing background activity
writer. Store validation, durable snapshot authority, ledger inversion and the
same-task identity gate stay intact. Pending spinner/controls prevent repeat
taps; matching removal IDs and storage-generation checks prevent an older result
from clearing a newer banner or surfacing against retired storage.

Five focused native tests pass. Expanded verification on iPhone 17 / iOS 27.0
Simulator selected 551 cases: 550 passed, zero failed, one existing opt-in
benchmark skipped. Finalized summary inspected with no runtime warnings. Includes
all 53 history cases, both executor tests, seven hosted detail/deletion tests and
earlier M01–M04 selections. Evidence is on the external SSD under
`CodexBuildArtifacts/TradingCardScannerM01/Evidence/M04-undo-*`.
The first focused build caught an immutable-field error in the new fixture;
the corrected fixture uses the snapshot's mutable finish and verifies the stored
finish wins. Production behavior was not changed to accommodate that error.

Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md)
and documentation map/audit. M04 remains open for detail artwork/metadata, catalog
and picker writes. HIG source gate passes; pending-state rendering, VoiceOver,
ordinary Release-device latency and release gates remain unverified. No later
finding implemented.

# 2026-10-27 — M04 activity/history writes

Reproduced backfill, removal, restoration and correction blocking queued
main-thread heartbeats under a forced 500 ms lock hold (about 517–526 ms per
old sequence). Moved these four transactions to a history model actor using the
existing dedicated executor, serializer and task-bound identity gate. Capture
claim quantities before suspension; retain fresh lineage checks and durable
outcomes. The editor receives a value-only correction/fallback receipt built on
the context owner. Pending/retry state pauses conflicting actions, rejects
superseded reload completions and surfaces backfill failures while retaining the
last complete snapshot. No synchronous serializer calls remain in the history
view. Read/projection work remains the separate measure-first P06 item.

The first five focused tests pass. Final expanded prepared-build verification on
iPhone 17 / iOS 27.0 Simulator selected 547 cases: 546 passed, zero failed, one
existing opt-in aged-store benchmark skipped. Includes all six new history cases,
49 history tests total, 51 fallback tests, queued storage-retirement coverage,
both executor tests and earlier M01–M04 selections. The first expanded run's sole
assertion failure required accepting either existing duplicate-restore refusal;
the unchanged ledger is explicitly checked. A subsequent runner startup channel
disconnect and simulator-launch wait recovered without shared resets or source
changes; the final retry passed. Evidence is on the external SSD in
`CodexBuildArtifacts/TradingCardScannerM01/Evidence/M04-history-*.xcresult` / `.log`.

Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md),
documentation map and audit. M04 remains open for undo-banner, detail artwork/
metadata, catalog and picker writes. Source HIG gate passes the bounded native
pending/error feedback; rendered history pending-state/VoiceOver and Release-device
latency remain unverified. No later findings implemented or release gates closed.

# 2026-10-26 — M04 detail ownership write slice

Demonstrated the old detail serializer/store sequence blocking a queued
main-thread heartbeat under a forced 500 ms ownership-lock hold; native baseline
reported mainThread=true, heartbeatDuringLock=false and about 515 ms elapsed.
Moved detail quantity/removal to the existing dedicated background-model-actor
pattern, preserving fresh-context transactions and task-bound identity retries.
The UI prevents overlapping actions and shows pending feedback; removal publishes
its receipt/dismissal after commit. Queued removal also validates the confirmed
quantity, and cancellation/retired-storage work is fenced after lock acquisition.
No global serializer or lock-policy change.

Five focused tests pass for heartbeat responsiveness, off-main execution, one
mutation, stale/repeated-action rejection, cancellation/storage fences,
task-bound authorization, and removal/undo. Expanded Debug iPhone 17 / iOS 27.0
Simulator verification selected 490 cases: 489 passed, zero failed, one existing
opt-in aged-store benchmark skipped. Includes all M01–M03 selections, both
executor tests, seven detail rendering/deletion cases, structural refresh races
and ownership stress. Finalized summaries inspected; evidence is on the external
SSD in `CodexBuildArtifacts/TradingCardScannerM01/Evidence/M04-*.xcresult` / `.log`.

Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md),
documentation map and audit. M04 remains **partially repaired**: activity/history,
undo-banner, artwork/metadata, catalog and picker synchronous writes still need
independent slices. Source HIG gate passes the bounded pending-feedback change;
pending-state screenshot/VoiceOver and ordinary Release-device measurements remain
open. No later findings implemented, no full-suite/device/release acceptance claimed.

# 2026-10-26 — M03 CSV price interpretation

Reproduced `€12.50` importing as USD 12.50 and `12,50` as USD 1,250,
including incorrect persisted observations and ledger valuation. The four-test
before-fix selection had three defect tests fail and the supported-format control
pass. Changed only CollectionCSV.swift: accept one supported Market Price header
and strict US-style USD amounts, preserve valid zero/fractional/date evidence,
reject foreign/malformed values and competing/duplicate price columns, and keep
valid inventory rows without those prices. No conversion, persistence migration,
or historical price/history cleanup. Re-importing the same inventory is still
idempotent and does not correct past values.

All four focused regressions pass. Expanded Debug iPhone 17 / iOS 27.0 Simulator
verification selected 470 cases: 469 passed, zero failed, one existing opt-in
aged-store benchmark skipped. This includes import/resume, portfolio
reconciliation and all M01/M02 selections. Finalized native summaries inspected;
evidence is on the external SSD in
`CodexBuildArtifacts/TradingCardScannerM01/Evidence/M03-*.xcresult` and `.log`.
Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md),
documentation map and audit. No later findings implemented; no full-suite,
live-provider, physical-device or release acceptance claimed.

# 2026-10-26 — M02 unknown-finish graded pricing

Reproduced unknown slabs acquiring vendor bindings and $123 quotes, unknown
Price Check publishing a quote, and a catalog Holo singleton accepting a Normal
listing. The bounded two-file production fix requires finish evidence for new
automatic bindings, carries catalog singleton evidence through matching, skips
unknown unbound vendor refresh, and rejects missing/conflicting printing before
durable binding. Existing exact listing handles remain refreshable. No schema
change or historical binding/price cleanup; stored data cannot distinguish an
explicit selection from an old inferred binding.

Six focused regressions pass. Final expanded Debug simulator verification on
iPhone 17 / iOS 27.0: 318 passed, zero failed/skipped, including all 126 scanner
tests and all six M01 regressions. Initial expanded failures exposed scanner
fixtures that omitted printing or expected unknown-finish pricing; their
reconciled cases now verify no quote until confirmation, correction/recheck,
delayed binding, and incompatible-price replacement. Evidence/results are on
the external SSD in `CodexBuildArtifacts/TradingCardScannerM01/Evidence/`.
Updated the [master report](docs/audits/production-refinement-master-review-2026-10-26.md),
documentation map and audit. No later findings implemented; no full-suite,
live-provider, device or release acceptance claimed.

# 2026-10-26 — M01 scanned graded finish collision

Demonstrated Normal + Reverse + Normal merging into one quantity-3 Normal slab
holding with a focused failing regression. Changed only CollectionStore's scanned
certificate-less path: match current physical identity including finish, retain
existing keys/history, and allocate a separate holding key when an incompatible
row occupies the old key. No schema migration or automatic repair of previously
merged quantities. Six new regressions pass for Pokémon/Magic, unknown/legacy
finishes, correction, binding, certificate refinement, undo/restore, on-disk
reopen and CSV; final standalone selection confirms six passed, zero failed or
skipped. Expanded simulator run: 123 passed / 124, zero skipped. The sole
sealed-product metadata assertion reproduces in cached pre-fix test products;
it remains unchanged. Updated the
[master report](docs/audits/production-refinement-master-review-2026-10-26.md)
with exact scope/evidence. Other findings were not implemented; no full-suite or
device/release acceptance claimed. Build data and expanded evidence use the
external SSD.

# 2026-10-26 — Production refinement review reconciliation

Reconciled the earlier ten-finding chat review and supplied nine-finding review
against clean `028b135`. The
[master report](docs/audits/production-refinement-master-review-2026-10-26.md)
accounts for every original finding once, prioritizes graded identity/valuation
and CSV correctness, merges the main-thread removal issue, and separates
measurement/reproduction work from validated source behavior. Unsupported
performance estimates and unsafe simplifications are explicitly not adopted.
Updated the documentation map and authority audit. Production code and tests
were not changed; no fresh native tests, profiling, provider or release
acceptance is claimed. Documentation links and diff validation are recorded in
the handoff.

# 2026-10-25 — Magic publication failure investigation

Inspected run 40191118826 on `main` at `9c73abe`. Core/fixture validation and
live candidate preparation passed; publication preflight found all five
required signing/Firebase variables empty and stopped before signing/deploying.
Read-only inspection confirmed no repository or Magic production secrets,
no Magic production protection rules, and no automatic Magic environment.
Firebase secret names exist only in the Pokémon production environment; their
values cannot be retrieved from GitHub. The hosted Magic pointer returned 404
and the config still uses the temporary Pokémon public pin. Updated the
[runbook](docs/plans/magic_catalog_key_handling_runbook.md#publication-failure-and-recovery--2026-10-25)
with exact provisioning, protection, pin replacement and fresh-run recovery
steps, and reconciled the documented setup with actual GitHub state. No keys,
workflow guards, environment settings, rollout or deployment were changed.
Resolution requires owner-held credentials and the dedicated Magic key/pin.

# 2026-10-24 — Finish-aware Magic raw product identity

Continued the systematic audit on `30a56af` plus preserved local changes.
Found the raw fallback, market history and marketplace-link paths still used
the ordinary Scryfall product for etched copies with a separate product ID.
Shared finish-aware selection now supplies all raw/graded paths and links saved
when adding or refreshing owned rows. Unknown finishes cannot choose between
distinct products; legacy Normal retains nonfoil semantics. All **40 H1R pairs**
pass raw/history/link projections and graded HTTP replays. Focused native
verification: **311 passed, zero failed**. All **15 Python tests**, both Magic
proofs, both Pokémon proofs and the whole installed mapping replay pass; census
and ledger hashes are unchanged. No saved holdings, signed catalogs, keys,
rollout flags or deployments were modified by this audit run. Live authenticated
graded coverage remains unverified. See the
[current audit](docs/research/set-pricing-audit.md#direct-magic-printing-identity).

# 2026-10-24 — Yellow A physical finish reconciliation

Continued on `30a56af` plus preserved local changes. Reviewed all six generated
Normal Yellow A records against the complete vendor group and price lanes.
Four EX cards are Holofoil; both trainers have separate Normal/Holofoil products.
Added all eight exact products to the reviewed raw/graded identity route,
corrected variant choices, exact marketplace links and printed totals, and
kept provider/local identifiers stable. Scoped padding preserves letter suffixes
and stated denominators. Bundled/old offline Browse checklists project the
correct eight physical slots and counts without rewriting source files or
fingerprints; the upgrade/cache tests pass in a **76-test** follow-up.
Conflicting detailed quotes and stale Normal EX Price
Check references cannot override reviewed physical identity; no cached data or
holdings are rewritten. Scans require a known finish when the catalog is
ambiguous, and Price Check forwards confirmed finish/edition evidence. Native
validation: **356 broad tests passed**, plus later **190 pipeline** and **39 cache
review** checks, zero failed. All 15 Python tests and both Pokémon/Magic source
projections pass. The reviewed Pokémon scope is now 39 cards/41 products.
Best of remains open: all nine detailed sources establish 15 standard products
and eight excluded jumbo objects, retained for stamp provenance work. No signed
catalog, key, rollout, deployment or collection changes. See the
[current audit](docs/research/set-pricing-audit.md#yellow-a-finish-reconciliation).

# 2026-10-24 — Reviewed Pokémon subset graded identities

Continued on `30a56af` plus preserved local changes. Independently captured every
detailed Unown Collection and Futsal card: all 33 have one standard English
unstamped Holofoil object and an explicit TCGplayer product ID. Added reviewed
per-card graded identities through the shared exact-product path. Parent vendor
groups stay separate catalog namespaces; the question-mark translation is
scoped to `exu-%3F` and preserves denominators/provider IDs. Wrong letters,
metadata, finishes, languages and edition claims fail closed. All 33 mappings
pass native requests with absent and Unlimited print runs; existing raw product
extraction agrees with the same source IDs. Targeted verification: **155 passed**;
broad five-game pricing/ownership/treatment/cache selection: **339 passed**, zero
failures. All 14 Python tests, complete subset/source projection verification,
Magic proof replay, cross-game mapping replay, links and diff checks pass.
Detailed Best of samples expose stamp/jumbo provenance work; two Yellow A
samples have generated Normal metadata without product IDs, while all eight
candidate vendor finish lanes have quotes. Those remaining fixes need physical
identity reconciliation. The 463-resolved/345-unaliased name census is unchanged;
it is not a count of application lookup failures. No collection, signed catalog,
key, rollout or deployment changes. See the
[current audit](docs/research/set-pricing-audit.md#reviewed-pokémon-subset-identity)
for retained receipts and live-provider limitations.

# 2026-10-24 — Exact Magic graded product identity

Continued on `30a56af` plus preserved local changes. Added a shared exact-product
route to the graded picker, scanned resolver and owned refresh. Re-resolved
Scryfall UUID/name/set/number and English paper/finish evidence authorizes the
snake-case v2 product request; returned external product/game/source IDs must
agree. Vendor group and collector-number conventions no longer block that
verified product. Source-declared face names handle Pathway-style vendor names.
Missing source product coverage retains the strict legacy route; source outages,
ambiguity, budget and pagination failures remain distinct from vendor absence.
All 40 H1R printings retain separate ordinary/etched product IDs, and legacy
Magic Normal imports retain nonfoil semantics. Native replays cover 103 cases
across 52 families plus every H1R etched pair: 141 distinct source printings,
181 product IDs. Samples cover 42 still-unaliased directory names; they do not
certify every printing or live graded availability. Broad verification:
**335 passed, zero failed**. Subsequent compatibility follow-up: **182 passed,
zero failed**. All 13 Python tests, pinned proof projections, cross-game replay,
documentation links and diff checks pass. The name census remains 463 resolved
and 345 unaliased; its scope is explicit. No collection, signed catalog, key,
deployment or rollout changes. See the
[current audit and sample ledger](docs/research/set-pricing-audit.md#direct-magic-printing-identity).

# 2026-10-24 — Card-level set pricing audit, second pass

Continued on `30a56af` plus preserved local changes. Completed independent
product/number review of all 58 queued Magic sets with known source groups:
8,448 English paper prints across 37 vendor groups. Ten aliases passed native
whole-group uniqueness checks for all 594 source cards. A proposed Secret Lair
alias was withheld after the native proof exposed ten double-faced name
rejections. Reviewed all five remaining Pokémon catalogs (53 cards), repaired
Creator Pack/Kids WB with a five-card proof, and retained specific identity
limitations for the other four. The census now resolves 463/808 names, with
345 explicitly queued and zero directory-resolved-but-rejected cases; the
cumulative systematic regression ledger contains 61 repairs. Final focused
native selection: **186 passed, zero failed**; expanded Magic-stage selection:
309 passed, six opt-in skips, zero failed. All 12 Python audit tests pass,
including pagination, rate limits and offline receipt validation. Projection
validation added 14 omitted sealed/numberless fixture records;
the affected 31 native identity tests passed again with those records included.
Source captures and full card diagnostics remain on the external SSD; per-set
metrics, dispositions and replay input are retained in the
[current audit](docs/research/set-pricing-audit.md). No signed catalog, key,
deployment, collection or rollout changes. JustTCG graded/device coverage and
the remaining identity repairs are still open.

# 2026-10-24 — Systematic set pricing identity audit

Continued on `30a56af` plus preserved local changes. Captured all 1,443 public
vendor groups and inventoried 1,804 installed directory entries. The native
Pokémon/Magic census checks 808 distinct Browse set names: 452 now resolve,
356 remain explicitly queued, and zero resolved sets fail graded identity.
Fixed 26 redundant display-name rejections and 24 reviewed aliases/ambiguity
cases. Ten edition-decorated audit rows were corrected as projections, not
counted as application fixes. All 5,731 installed One Piece/Lorcana lanes
across 56 groups match retained live identities and have quotes. Yu-Gi-Oh's
59,965 edition memberships retain dated snapshot authority; 1,701 have no quote.
Independent GN2 card-level IDs resolve a contradictory Scryfall set-level
group field. Final focused native verification: **184 passed, zero failed**;
six Python audit tests passed. No signed catalog, key, deployment, collection
or rollout changes. JustTCG graded/device/provider-wide coverage remains open.
See the [current audit and replay workflow](docs/research/set-pricing-audit.md)
for exact denominators, source hashes, all 50 regressions and next-review order.

# 2026-10-23 — Saved Files ZIP acceptance

Continued from clean `14c1c95` with the same accepted installed Debug binary
and retained synthetic batch. Completed **Save to Files** in the local
`CardScanner-Acceptanc` folder, then opened the destination ZIP in system
Files. Files extracted `Card-01` and `Card-02`, each with ten items. Independent
CRC, exact-path, full JPEG decode and byte comparisons passed for all twenty
destination/archive and Files-extracted images against generated originals.
The destination ZIP SHA-256 remains
`fe11d996ea102dff0e8822ff0742ba5e00a3c8f90c663f4c23a34b279e28c74e`.
This closes the prior local Files handoff/reopen gap; ownership restart was
already closed. Fresh purchase/interruption reconciliation, unowned single-card
UI export, generation cancellation, TestFlight and catalog-production work
remain separate. Only evidence documents changed; no build, test rerun,
commit, push or production action. See the
[destination evidence and receipt](docs/release/five-game-launch-readiness-2026-10-23.md#files-destination-save-and-reopen--2026-10-23).

# 2026-10-23 — Bounded process-restart and photo-export acceptance

Validated clean `bb72741` against the exact supplied reviewed-delta SHA-256.
Read the relevant historical 106/106 test log; no XCTest suite was rerun.
Using the existing Debug artifact and isolated Simulator storage, verified
owned entitlement reload and centering/batch access across terminated PID
52218 → new PID 52845, without purchase/restore or ownership overrides between
those checkpoints. Prepared a synthetic two-card ZIP, presented/canceled/
reopened system sharing and verified twenty exact decodable JPEGs in the
retained temporary archive. Background/resume retained the same PID and work.
Save to Files reached its local destination view, but completed save and
reopened destination contents remain unverified because system input/AX
tooling did not complete the handoff. Fresh local purchase provenance, other
purchase/generation interruptions and unowned single-card UI export also
remain open. No product defect was isolated; only evidence documents changed.
See the [bounded acceptance record](docs/release/five-game-launch-readiness-2026-10-23.md#app-process-and-files-acceptance-follow-up--2026-10-23)
for exact limits and manual entry points. Released Lorcana coverage and approved
One Piece production setup remain next; neither was started.

# 2026-10-23 — Yu-Gi-Oh automatic-resolution verification

Re-ran the current candidate based on `1ac6750`: 457 selected iOS 27.0 Simulator
tests passed with zero failures, including catalog admission, current-authority
save validation, scanner workflows and neighboring-game regressions. The Python
builder suite passed 33 tests and its self-test passed. Results are on the
external SSD at `CardBuilds/yugioh-integration-20261023/`; no device-install or
physical-camera claim is made. See the [automatic-family evidence](docs/research/yugioh-catalog/automatic-family-verification.md).

# 2026-10-22 — Game-wide Yu-Gi-Oh! automatic resolution

Validated the supplied scanning prompt against clean `1ac6750`. Replaced the
coupled printing/edition authority assumption with release-driven family
provenance and shared acquisition resolution at recognition and final save.
Verified 260 families across MP24, Duelist Nexus and Pharaoh's Servant; every
edition-coverage flag remains unknown. Positive supported edition text can skip
both pickers, while absent text requires the edition answer. Updated Yu-Gi-Oh!
copy and isolated debug OCR routes. All-printings source coverage remains open;
this is not full automatic-scanning completion. Builder (33), local publisher
(5) and final native (119) regressions pass. The earlier lifecycle failure also
passed on both unchanged HEAD and the final implementation in isolation.
Final Simulator and generic iOS builds passed. Inspected edition-only and
positive-First injected UI captures; the explicit edition tap and automatic
one-card receipt/Undo both work. First-launch camera permission was declined;
these remain fixture/UI evidence, not physical-camera acceptance. See the
[current evidence](docs/research/yugioh-catalog/automatic-family-verification.md).

# 2026-10-22 — Validated b11fd6f sealed-history review

Confirmed the attached review's P2 against clean `b11fd6f`; both new sealed-history
tests failed against the original source. Restricted One Piece/Lorcana catalog
mapping enforcement to raw cards, preserving exact sealed vendor identities and
the existing cache format. Added both-game exact-variant fetch, persisted-cache
reuse and listing-isolation coverage. Fixed the cross-game cache assertion to
restore and confirm the cached finish before changing game.

Focused Simulator verification passed eight tests with zero failures, including
raw remap/withdrawal, graded history and existing sealed add/undo/repricing.
[Review follow-up evidence](docs/research/yugioh-catalog/audited-verification.md#sealed-history-review-follow-up-on-b11fd6f--2026-10-22-local)
records the selection and logs. This is synthetic-provider service evidence;
mixed-game Files/UI acceptance, device installation and production/release gates
remain open. The review validation run made no commit or push; this follow-up is
being recorded in separate auditability commits.

# 2026-10-23 — Focused correctness and bounded local acceptance

Working from clean base `7502144`. Quantity edits retain the count visible before
the initial async read; stale intent refreshes without saving. History cache v2
pins exact product/provider finish, resolves current catalog authority before
reading and fences completion across activation. The focused Phase A run passed
43 native tests. Phase B's initial selection passed 28 tests, including suspended
collection recovery preflight cancellation/authority replacement and active-source
pricing wording. The combined follow-up passed 79 tests, including the four-position
14-copy mixed-game CSV reopen/resume/additional-copy regression and slab guards.
A final five-test pass verified return-time history authority and final source.
These overlapping selections are not full-suite or release certification.

Screenshot loop: the initial debug pricing review overlapped its fixture controls
and timed out waiting for an OCR-only readiness marker. The second iteration fixed
the debug layout/readiness and passed visual inspection in
`/tmp/cardscanner-ui-pricing/ui-latest.png`. Bundled and synthetic approved-source
text is legible, retains October 20 capture dates and discloses unavailable live
refresh. Final tested-build capture was inspected again with the same result.
Mixed-quantity Files interaction is blocked at the system picker because the Mac
is locked; native persistence evidence does not close UI totals or Files acceptance.
The [current evidence](docs/research/yugioh-catalog/audited-verification.md#correctness-and-bounded-local-acceptance-on-7502144--2026-10-23)
records exact selections, isolated routes, unperformed steps and the prepared
owner handoff for trust/hosting, approved-parent continuity and bounded bundles.
The acceptance pass performed no rollout or owner-data reset; its evidence was
recorded before the subsequent auditability commits and push.

# 2026-10-22 — Magic publication preflight and latest review follow-up

Reviewed the latest attachment against `main` at `38fd8e6`. The actual failed
Magic job completed hosting restoration, then failed at signing; the attachment
misattributes that failure to restoration. All five signing/hosting bindings
were empty in the job. Added an early presence check and isolated subprocess
tests, wired into Magic PR validation. The owner must still diagnose secret
availability/scope before a separately authorized publication retry.

The [current evidence](docs/research/yugioh-catalog/audited-verification.md#latest-review-follow-up-on-38fd8e6--2026-10-22)
records the corrected command boundary and explicit remaining acceptance and
bounded-rollout gates. No native/UI acceptance, secret provisioning, deployment
or production delivery enablement is claimed.

# 2026-10-22 — Latest review delivery and lineage corrections

Validated the supplied 22 October review against clean `9a1d8b0`. Added signed
parent revision locators and bounded immutable-ancestor retrieval for fresh and
skipped-release clients. The offline publisher now compiles and executes the
app's complete catalog loader; hosting/workflow compilation includes that source.
Durable lineage accumulation rejects arithmetic overflow with a recoverable
error. Local regressions cover malformed catalogs, missing/mismatched ancestry,
cancellation/reopen/retry, traversal limits and persisted lineage corruption.
Final verification passed 35 focused native tests and 40 Python tests, with
zero failures. Build artifacts and compiler caches stayed on the external SSD.

Verification and protocol limits are recorded in the
[review correction evidence](docs/research/yugioh-catalog/audited-verification.md#latest-review-corrections-on-9a1d8b0--2026-10-22).
Production delivery remains disabled. Existing CSV UI, recovery-preflight,
active-source copy, provider, device, CloudKit and release gates remain open;
no deployment or owner-data reset occurred.

# 2026-10-21 — Cyclic Undo repair and local delivery checkpoint

On reviewed base `eb12b5c`, reproduced and fixed retired-edition A → B → A Undo
using exact durable inverse lineage; retained acquisition restrictions and added
tamper, duplicate, rollback/retry and reopen coverage. Implemented shared signed
approved delivery, local publisher, parent-based ingestion, hosting preservation
and atomic runtime/price/capability adoption. Production delivery remains disabled
without owner configuration. Actual Files CSV export and seven-card import into
a separate isolated store succeeded, duplicate resume offered zero remaining
entries, and reopen preserved the collection. Fixed the twice-reproduced hidden
import confirmation by attaching presentation to the persistent NavigationStack.

Final source compiled and passed 121 focused native tests; 39 Python builder,
publisher and hosting tests passed. The earlier 482-test result predates final
changes and is not added to this count. The interrupted run is not a completed
result. [Exact evidence and remaining acceptance](docs/research/yugioh-catalog/audited-verification.md#completion-checkpoint-on-eb12b5c--2026-10-21)
includes unfinished CSV variations, recovery-preflight cancellation, active-source
pricing copy, production/provider/device/CloudKit/release gates. At evidence-
capture time, these changes were local and uncommitted; no deployment or owner-
data reset occurred.

# 2026-10-21 — Generic iPhone 17 interactive follow-up

Used the owner-selected generic iPhone 17 with isolated fixture OCR and stores.
Fixed acceptance preview geometry, added deterministic initial samples/readiness,
and replaced unsupported Yu-Gi-Oh history controls with truthful snapshot copy.
Preserved concurrent residual F3/F4 source and test changes. Verified real saved
outcomes for older, alternate-art, reissue, E-code and IOC-SE records; disabled
DCR discovery choices in both pickers; explicit editions; cancellation/recovery;
duplicate protection; Browse Add; quantity edits; delete/Undo; and seven holdings
after reopen. Unknown visibly identified/added nothing. Native follow-ups passed
54 affected and 37 neighbor tests with zero failures; these overlap older gates.
Final app build succeeded. External-SSD screenshots and exact scope are in the
[interactive evidence](docs/research/yugioh-catalog/audited-verification.md#generic-iphone-17-interactive-acceptance--2026-10-21).
CSV export reached system Files, but Save could not be activated by the available
input tools; interactive export/import remains pending. Pricing is historical
bundled data. Physical camera, production delivery and release remain open.
Deployment, owner-data reset and Journey interaction were outside this
acceptance run.

# 2026-10-21 — Residual F3/F4 corrective pass at `09c4a40`

Corrected the three remaining reviewed paths: durable duplicate-row maintenance
now uses exact contributing identities and bounded logical quantity/ledger deltas;
bulk deletion uses maintenance eligibility with final validation; Needs attention
disables/explains unavailable printings, guards direct actions and checks current
catalog authority before dismissal. Isolated real-store regressions cover
duplicate remove/reduce/correct/restore, rollback/retry, mixed-game bulk deletion,
safe-sibling acquisition rejection, and persisted/legacy/stale DCR recovery.

Executed native selections: 318 passed and 196 passed, both with zero
failures/skips; these overlap and must not be summed. The unchanged builder
guard passed all 29 tests. The final five-test run also passed after the
forged-restore refinement and rebuilt the final app/test targets. F4's residual
paths are native-verified; F3 is fixed/native-verified with interactive acceptance
pending: a reported successful Don't Allow tap left the Simulator camera alert
visible in both accessibility snapshot and screenshot. No app hang is inferred.
Exact evidence is in the [residual verification record](docs/research/yugioh-catalog/audited-verification.md#residual-f3f4-corrective-pass-after-09c4a40).
Build artifacts use the external SSD and native stores use the dedicated QA
simulator. Concurrent acceptance-route changes were preserved. The verification
did not use owner data, Journey or physical devices and did not deploy.

# 2026-10-21 — Yu-Gi-Oh review corrections and local delivery seam

Candidate based on reviewed `1a3242d`; fixed F1–F7: acceptance recovery scope,
missing historical quote freshness, disabled discovery siblings/stale-family
recovery, persisted/ledger-backed maintenance, complete-review precedence,
quarantine/automatic invariants, and observable Unknown recognition diagnostic.
New Phase A gate: 425 native tests passed; Python builder: 29 passed. Earlier
47-test focused run overlaps. Local signed delivery/loader: 11 passed, followed
by 17 full-bundle delivery/maintenance checks and 133 final stale-family/scanner
checks; these selections also overlap.
App/test builds use the existing external SSD. Fixed offline rebuild is identical
to the committed seed, retaining all catalog counts/identities.

Phase B adds a local Ed25519/hash/provenance-verified consumer using the existing
two-slot store and bundled fallback, plus consistent snapshot/live-unavailable
copy. No remote YGO activation, endpoint, production trust or deployment was
added. Daily approved-parent continuity and signed publishing/restoration need
the existing publisher owner. After owner unlock, native/browser automated input
still produced no UI changes, including after restarting only the dedicated
simulator without erasing data. A manual Collection-tab check is pending;
native fixture OCR is not camera acceptance. This verification did not modify
owner data, Journey work, credentials or personal-device state. See the
[corrective evidence](docs/research/yugioh-catalog/audited-verification.md#corrective-pass-after-four-commit-review)
and [canonical plan](docs/plans/yugioh_code_implementation.md).

# 2026-10-21 — Audited Yu-Gi-Oh! exact membership integration

Candidate implementation based on `402c7655be3ad94b08986d9d1b41d9b8774db2f0`.
Implemented independent product membership/coverage/quote facts and broad explicit
selection, retaining all 46,504 original printing/canonical UUIDs and distinctions.
Offline rebuild from 1,321 hash-verified original cached inputs retains 46,542
app products: 46,303 explicit-choice eligible, 239 discovery-only, zero automatic
and zero quarantined. Across all 47,910 raw products, 932 are excluded by bounded
source metadata and 436 missing-identity records remain in the diagnostic ledger.
There are 59,965 supported edition pairs, 58,264 exact market quotes and 1,701
listing-only pairs. Unknown physical-world coverage remains unknown for all rows.

Corrected scoped RA02 taxonomy, IOC-SE1–SE4 grammar, group creation-date semantics,
image/passcode separation and canonical-ID retention when YGO rarity labels are
invalid. Existing-holding correction and final save now agree on exact supported
membership independently of family completeness. No existing-row/import bypass
was added. Browse retains discovery records with limits. YuGiOh pricing reads
dated bundled snapshots, with no direct device TCGCSV requests. Daily server
candidate ingestion/staging uses the existing Firebase namespace; no deployment
or remote activation was performed.

Verification captured on the candidate: 646 package manifest entries validated;
four offline audit commands reproduced counters; seed replay is byte-identical.
The selected native suite passed **232/232**, followed by **14/14** strengthened
changed-catalog workflow, ledger correction/delete/restore and supplemental-registry
checks. Python policy tests passed **26/26**. App/test targets built on the external
SSD. A fresh generic iOS build-for-testing also succeeded; that build-only run did
not execute tests. The boundary audit still reports 48 pre-existing lexical findings.
Interactive UI acceptance is blocked by the locked Mac: the isolated app
launches/renders but taps cannot be validated. Physical camera, provider rights,
signed hosted activation, CloudKit and release gates remain open. No owner-data
reset, physical-device installation or deployment was part of this verification.
See the [canonical plan](docs/plans/yugioh_code_implementation.md) and
[audited verification](docs/research/yugioh-catalog/audited-verification.md).

- ScanStash opening-screen rebrand (2026-10-20; merged `origin/claude/scanstash-opening-rebrand` at `ece69bc`): adopted the ScanStash display name, adaptive app and launch artwork, and matching opening view while preserving main's full-bleed status-bar handling and handoff zoom. Generic iOS Debug app and test-bundle builds succeeded on the final merged worktree. Yu-Gi-Oh! builder self-test: 14 passed. CoreSimulator was unavailable, so tests were not executed and no visual acceptance is claimed.

- Yu-Gi-Oh! merged-review repairs (2026-10-20; base `4c3e53c`, local changes):
  production runtime is unavailable while the bundled catalog has no eligible
  printings. Direct acquisition resolution now enforces incomplete-code and
  family coverage gates. Edition conflicts finish the acknowledgement/scan
  interval while preserving recovery evidence. Scan, Browse Add and CSV import
  use epoch-day release order; verified local import metadata repairs the case
  where existing artwork/catalog identity prevented later normalization.
  Builder correspondence now requires source-row coverage and evidence-backed
  mappings for differing provider labels. Final focused simulator run: 170
  passed, zero failures/skips; Python: 14 passed. Boundary audit still fails
  with 48 existing branches. No production products were approved, no seed
  was regenerated, and no real-camera or release acceptance is claimed. See
  the [review follow-up](docs/research/yugioh-catalog/review-fixes.md).

- Repository consolidation and combined build (2026-10-20; merged app tree at
  `433ebd2`): Yu-Gi-Oh app integration, reproducible catalog data, and source
  evidence were committed separately. Merged the outstanding opening-screen
  redesign and Yu-Gi-Oh plan-review branches into `main`; retained the current
  implementation authority and its reviewed predecessor under `docs/legacy/`.
  Xcode Debug app build for generic iOS succeeded with signing disabled, using
  the external build volume. CoreSimulator was unavailable in this follow-up,
  so the merged opening-screen change has no new simulator or rendered UI
  acceptance. The focused Yu-Gi-Oh simulator results remain in the dated
  [verification record](docs/research/yugioh-catalog/verification.md).

- Yu-Gi-Oh! implementation plan (2026-10-20; HEAD `06459ea`): added
  [`docs/plans/yugioh_code_implementation.md`](docs/plans/yugioh_code_implementation.md).
  It validates the external research handoff against source, live TCGCSV
  category 2 / YGOPRODeck v7 responses and local Vision OCR of five TCGplayer
  card scans. Corrections: the set code sits at card-relative y ≈ 0.24–0.28,
  not the proposed 0.28–0.45 band; RA02-EN037's rarities include Prismatic
  Ultimate/Collector's and are 1st Edition only; the shared TCGCSV lane
  whitelist rejects YGO edition subtypes. Documentation only: no code, build,
  test, device or rights evidence.

- Workflow repairs and requested device install (2026-10-20): the four source
  repair groups and their review record were committed in auditable commits and
  pushed to `origin/main`; all local branches were merged into `main`. After the
  user's keychain authorization, Xcode automatic provisioning completed a
  successful `ReleaseLocal` device build, strict signature verification passed,
  and CoreDevice installed the app over the existing app on the paired iPhone.
  It was not launched. The source-review fixes have no test-suite or post-install
  runtime evidence; the earlier 167-test result applies only to the rescan and
  scanner-prompt repairs. Build artifacts and caches remain on the external
  build volume. [Review and installation record](docs/release/workflow-source-review-2026-10-20.md).

- Review follow-up (2026-10-20; starting HEAD `0c04c63`): repaired the two
  remaining P2 edges. Certified rescans validate final finish/edition together,
  invalidate incompatible pricing and resolve it without another acquisition;
  compatible quotes and ownership accounting remain intact. Failed authorized
  additional-copy writes retain recovery intent while abandoned prompts stay
  dismissed after Price Check, subject-mode and background transitions. Four
  focused regressions pass; the final affected-suite run includes those cases
  and passes 167 tests, zero failures/skips. App/test compilation, local links
  and `git diff --check` pass. No device, provider, interactive acceptance or
  Meditite incident-causation claim; no commit or push.
  [Evidence](docs/release/verified-bug-repairs-2026-10-20.md).

- Bounded card-detail cleanup (2026-10-20; starting HEAD `e2c37ad` plus retained
  local F1–F13 work): chart-domain reuse, stable same-source image derivatives,
  one live artwork-override query, explicit manual primary-refresh intent and
  distinct source/check/failure attribution. Combined affected native suites:
  508 tests, zero failures; final focused fallback/failure checks: 5 passed;
  final image guard checks: 3 passed; app build passed. Hosted dense-chart
  layout/snapshot median was 3180.59 ms with repeated domain evaluation and
  2560.97 ms with domain reuse on the same QA simulator; no physical-device or
  incident causation claim. Existing Cards Added sealed-fixture detail opened
  cold and warm. Full delayed raw-normal UI scenario remains unexecuted.
  [Evidence and exact checks](docs/release/card-detail-cleanup-2026-10-20.md)
  distinguish those limits. Existing repairs, Collector Tools, provider policy,
  owner data and commercial scope preserved; no commits or pushes.

- F1–F13 final audited native verification (2026-10-20): 804 tests, 0 failures,
  1 unchanged opt-in performance skip. In addition to the compatible-quote F2
  regression repaired below, the F4 choice regression now covers interruption
  of held-repeat finish/print-run choices: both initially lost additional-copy
  intent. Recovery now retains that marker only for a matching consumed permit;
  native checks verify no second copy is written before fresh confirmation.
  The final run includes the distinct $250 Holo → corrected $80 Normal case and
  stable certificate/ledger quantity checks; the final app build also passes.
  Requested full interactive UI
  acceptance remains blocked/unexecuted as recorded in the
  [handoff](docs/release/verified-bug-repairs-2026-10-20.md), so the full goal is
  not marked complete. Scope and unrelated work remain preserved.

- F1–F13 continuation audit (2026-10-20): a new native case exposed a regression
  in the initial F2 repair: a compatible graded quote disappeared unless a
  second lookup succeeded. The serialized correction now returns only a proven
  compatible durable quote; incompatible identities still use the graded
  resolver. Native affected suites pass again: 803 tests, 0 failures, 1 existing
  opt-in skip. Four focused F2 cases and two final price-preservation/replacement
  cases pass, including $250 Holo → corrected $80 Normal without changing
  certificate or ownership quantity. Full requested UI acceptance remains
  incomplete for the entitlement/automation reasons in the
  [handoff](docs/release/verified-bug-repairs-2026-10-20.md); the full goal is not
  claimed complete. No commercial boundary, rollout, collection-data reset,
  commit, push or normal-device deployment changes.

- Bounded F1–F13 bug-review repairs (2026-10-20; starting HEAD `e2c37ad`, clean
  worktree): repaired recovery isolation, graded price identity/races, scanner
  lifecycle/held choices, independent restores, edition/sealed normalization,
  portfolio trust/first-price attribution and export/history edge cases. Native
  affected suites pass: 802 tests, 0 failures, 1 existing opt-in performance
  skip; two strengthened F1/F2 tests pass separately; Debug simulator app build
  passes. UI smoke is partial: Needs attention fixture renders, centering is
  entitlement-gated, system Photos picker cannot be driven by available UI
  automation, and full interactive held/graded camera flows remain unexecuted.
  See the [repair handoff](docs/release/verified-bug-repairs-2026-10-20.md) for
  finding/file/regression mapping, exact command arguments and intermediate
  failures. Collector Tools work, rollout flags and the free/paid boundary are
  preserved; no commits, pushes, purchases, normal-device deployment, collection
  resets or commercial configuration changes.

- Collector Tools one-time unlock implementation (2026-10-20; clean starting
  checkout `be183f2`): added one StoreKit 2 non-consumable, shared verified
  entitlement, explicit restore, localized-price offer, multi-card action/share
  guards and the existing guided-centering gate/output disclaimer. One-card
  output remains free in both workflows; collection/scanning/crop logic is
  unchanged. Final Debug simulator app/test-host build passes for arm64/x86_64;
  seven isolated macOS entitlement/share-state tests pass. The local
  StoreKit integration test is added; iOS StoreKit/photo/centering runtime checks
  are blocked because Xcode 27.1 needs CoreSimulator 1174.9.2 but the service is
  1171.7.0. No runtime or release acceptance is claimed. See the
  [canonical decision](docs/plans/CARDSCANNER_LAUNCH_MONETIZATION.md) for exact
  behavior, remaining checks and owner setup. No live product/account changes,
  live purchases, provider clearance, commit or push occurred.

- Launch rationale retained and commercial gaps assessed (2026-10-20): clean
  `main` at `922dc9bb3d158a599e874d4a00e85297a138b6f8`; retained the supplied
  [canonical decision](docs/plans/CARDSCANNER_LAUNCH_MONETIZATION.md), linked the
  photo plan and active planning authorities, and marked older conflicting
  commercial guidance superseded. The proposed $9.99 one-time batch offer and
  entitlement boundary await owner approval. Single/batch output is present in
  source; StoreKit and paid messaging/gating are missing. Source review only;
  no build, simulator, purchase, provider or upload acceptance ran. Runtime and
  owner gates remain open; documentation links and diff checks are recorded at
  handoff. No application code or commercial actions changed.

- Collection quote fix personal-device installation (2026-10-18; `23fd978`):
  committed and pushed the quote-consistency, history-labeling and exact
  marketplace-link fix with its documentation. After fetching all remotes,
  every other local and remote branch was already an ancestor of main; no
  additional merge was needed. The optimized, development-signed `ReleaseLocal`
  iOS build succeeded on the external SSD, and strict signature verification
  passed. Bundled One Piece owner catalog and public pins match the committed
  source byte-for-byte. CoreDevice successfully installed the update over the
  existing personal iPhone app and launched it normally, without uninstalling
  or resetting app data. Build/install/launch evidence remains external under
  `CodexBuilds/CollectionQuoteFix-20261018/`. The preceding 27 focused simulator
  tests and rendered quote/ownership checks passed. Installation and process
  launch do not establish physical-screen or live-provider price acceptance.

- Personal-device installation (2026-10-18; `75601a1`): the One Piece
  availability fix, tests and simulator evidence were committed and pushed to
  `origin/main`. Every other fetched local/remote branch was already an ancestor
  of main. The development-signed `ReleaseLocal` iOS build succeeded using the
  external SSD; the bundled owner catalog and public pins matched the committed
  source byte-for-byte. CoreDevice successfully installed the app over the
  existing personal iPhone installation. The initial launch was denied while
  the phone was locked; after the owner unlocked it, CoreDevice successfully
  launched the installed app. Visible One Piece availability remains unverified.
  The Mac's standalone strict signature check
  reported `CSSMERR_TP_NOT_TRUSTED`; the device nevertheless accepted installation.
  No production rollout or release-readiness claim is made.

- One Piece availability across local build configurations (2026-10-18): fixed
  the bundled owner runtime being excluded from `ReleaseLocal` by a Debug-only
  compilation guard. ProfileLocal can now replace Debug under the same app
  identity while retaining One Piece. Signed catalog verification, collection
  storage and production rollout settings are unchanged. The standalone
  availability regression passed against the optimized ReleaseLocal simulator
  app (1 test, zero failures), checking repeated bootstrap with fresh settings
  and scan/Browse/pricing/sealed/collection-write capabilities. The first
  full-target ReleaseLocal test attempt could not compile existing tests that
  depend on Debug-only helpers; the passing isolated run excluded other test
  sources and enabled testability. The signed Debug simulator follow-up passed
  all 91 selected cases (90 One Piece integration tests plus the availability
  regression), with zero failures. Both final runs reported `TEST SUCCEEDED`;
  build data and result bundles used the external SSD. This is simulator
  evidence; no physical-device install or production rollout was performed.
  Added documentation links and `git diff --check` pass. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- Pricing correctness before coverage expansion (2026-10-18; `56d981f` plus
  local changes): completed the Priority 1 follow-up to the committed pricing
  baseline, preserving pre-existing navigation edits. Missing marketplace
  mappings now have a distinct outcome across Browse, details, Price Check,
  collection diagnostics and refresh summaries; they neither count as provider
  failures nor fabricate observations/successful provider checks. A priced
  finish still supplies an unqualified printing's sort price when a sibling
  finish lacks a mapping. Foreign/invalid Price Check responses cannot replace
  a valid USD reference quote. Newly available exact handles and matcher
  revisions reopen obsolete search misses; successful keyed responses restore
  ordinary cooldowns. New exact adapters also supersede old raw capability
  stamps without requiring paid fallback. Signed iPhone 17 / iOS 27 regression:
  522 passed, four deliberate opt-in skips, zero failures across 526 cases;
  `TEST SUCCEEDED`, exit zero. Coverage includes pricing/transport contracts,
  Browse, source-null/mapping distinction, reference-cache and refresh recovery,
  ownership preservation, portfolio reconciliation and Collection status copy.
  The first unsigned run exposed aggregation/expectation changes and Keychain
  entitlement failures; code/tests were corrected and simulator signing restored
  the credential tests without production credential changes. Evidence:
  the external SSD under `CardScannerBuild/PricingCorrectness-20261018-Verified.xcresult`.
  No new mapping data, UUIDs, ownership/schema migration, provider deployment,
  physical-device install, commit or push. Provider-path unification, reviewed
  coverage batches, prerelease/serialized reconciliation and the complete
  census remain deferred in
  [the current execution plan](docs/plans/pricing_correctness_and_coverage.md).
  HIG source review passes; no new rendered-device/VoiceOver or release claim.
  All 195 local links in affected documentation and `git diff --check` pass.

- Performance follow-up sweep (2026-10-18; local changes over `8e882eb`):
  extended the dedicated serial model executor to the six remaining database
  workers used by scanner writes, detail quantity reads, collection deletion,
  CSV import/export and catalog-normalization inputs. Scanner startup prepares
  its writer asynchronously; writes await that session's preparation inside
  the existing tracked-write lifetime so session shutdown still drains them.
  Moved value-history, unpriced-card, missing-artwork and sync-diagnostic
  exports off the UI thread; only text/value results return to settings, with
  single-flight and storage-generation guards. Diagnostic canonical sorting
  now encodes each sort key once instead of encoding both records on every
  comparison, preserving the version-1 byte ordering. All 13 database actors
  pass background-thread probes after real reads in memory and on disk.
  Final iOS 27 simulator regression passes 349 tests, one opt-in skip and zero
  failures across 350 cases, covering scanner lifecycle/undo/corrections,
  concurrent ownership, deletion, normalization, CSV recovery/exports and
  portfolio reconciliation. The initial run exposed a missing local-artwork
  table in the new test fixture; the fixture now uses the complete schema and
  the selected suite passes on rerun. Evidence stays on the external SSD under
  `CodexBuilds/PerformanceSweep-20261018/`. Concurrent pricing-model/controller
  edits appeared after the simulator run and are outside this sweep's changes
  and test claim. The owner requested no further builds/tests. Cancellation was
  sent to the running optimized build, which completed successfully before the
  cancellation took effect; no further validation was started. This follow-up uses synthetic local
  fixtures; no additional personal-device capture or install, collection
  export, measured latency claim, commit or push.

- Physical launch-hang follow-up (2026-10-18; local changes over `0748747`):
  built, signature-verified and installed optimized `ReleaseLocal` updates in
  place on the owner's iPhone 15 Pro Max / iOS 27.0.1 with explicit permission
  for bounded device diagnostics. The initial background-construction fix below
  was insufficient: the first device profile still attributed 1,652 ms of
  running main-thread samples to portfolio computation and 762 ms to the
  refresh worker, and the owner still observed hangs. Replaced the default
  executor for all six launch workers with an explicitly owned private serial
  model executor; context creation and every actor job use the same queue.
  Contexts/models remain with their actor, and existing task identity,
  cancellation/session guards and main-actor publication remain in place.
  Added disk-backed regression coverage alongside the in-memory probe.
  iOS 27 simulator verification passes 332 tests, four opt-in skips and zero
  failures across 336 cases. Final optimized device build and strict signature
  verification pass; the corrected build is installed and left open.
  The final phone profile shows zero running main-thread samples in all six
  sampled worker workloads, with the work present on background threads.
  Total running main-thread sample weight fell from 3,197 ms to 692 ms in the
  short recordings; these are CPU samples, not measured launch/hang durations
  or a controlled speedup benchmark. Instruments warned about mixed sampling
  periods; analysis consistently uses the 1 ms running-only table and excludes
  the conflicting 5 ms/context-switch table. The owner confirmed Portfolio now
  responds normally. Capture scope: two 15-second app-targeted profiles and two
  12-second app-console sessions, all retained locally on the external SSD at
  `CodexBuilds/LaunchHangs-20261018/`, including a privacy-safe comparison JSON.
  Console streaming is stopped. No collection export, sysdiagnose, raw device
  evidence in the repository, commit, push or general release certification.
  `git diff --check` passes. This supersedes the simulator-only executor evidence
  in the initial entry below.

- Launch hang remediation, initial simulator pass (2026-10-18; local changes over `0748747`): reproduced
  main-thread database execution in all six launch model actors: portfolio
  replay, collection projection, price snapshots, store revision fingerprinting,
  stale-price targets and the refresh worker. Added a shared background factory
  and switched every production construction site for these workers to it.
  Detached construction keeps SwiftData contexts on background executors while
  existing awaited operations, cancellation/session guards and main-actor UI
  publication remain in place. The synthetic executor regression first failed
  with six threading assertions and then passed after the fix. Focused iOS 26.5
  simulator verification passes 331 tests, with four opt-in skips and zero
  failures across 335 cases, including portfolio accounting/history, collection
  snapshots, refresh lifecycle, revision monitoring and cross-game pricing/
  integration. `git diff --check` passes. Results are retained on the external
  SSD under `CodexBuilds/LaunchHangs-20261018/`. No personal-device access or
  collection capture; physical-device launch timing and confirmation that every
  reported hang is resolved remain unmeasured. No commit or push.

- Four-game specialty catalog coverage (2026-10-15; `35473ed` plus existing
  local changes): compared fresh Scryfall/TCGdex directories, all 87 One Piece
  marketplace groups, LorcanaJSON and eight fresh Lorcana product/finish feeds.
  Adopted 132 original Enchanted printings with exact Holofoil joins; all previous
  1,617 Lorcana physical records are preserved. Current catalog has 1,749 physical
  records and 3,364 exact price lanes. Replaced the broad Pokémon reverse-holo
  ball fallback with 471 exact eligibility rows, shared with Browse generation;
  standard-English detailed lookup also excludes foreign/jumbo identity and
  quote/link evidence. Added six Magic mappings for actual PRM/Dragonfury footer
  labels rather than assuming provider set codes are printed. Added three verified
  original Romance Dawn parallel/manga records to the One Piece review registry,
  with 2,748 retained / 2,493 verified English records and all 2,745 previous
  printing records preserved. New acquisition validation prevents automatic saves
  from bypassing known sibling choices; existing sole-verified policy is retained.
  Unsigned revision 3 validates as protected review. Automatic approval review
  rejected generating/trusting a new signing key and replacing the local owner
  seed without explicit approval; installed owner revision 2/pins are unchanged.
  The [dated audit and discrepancy tables](docs/research/catalog-variant-coverage-2026-10-15/README.md)
  distinguish offline gaps, unreviewed source products and physical ownership.
  Publisher tests pass 46/46, Python tests 95/95, and the final Pokémon price/link/
  Browse/identity replay passes 211/211. The finalized cross-game selection passes
  467 tests, zero failures, three deliberate live-only skips across 470 cases.
  Intermediate failures exposed stale fixture loading, artwork opt-in leakage,
  automatic picker bypass, and a nondeterministic standard-art test; all corrected
  before the final green run. Public captures and unsigned candidate are retained
  under external `CodexBuilds/CatalogCoverage-20261015/PublicSources`; final result
  bundles use the SSD volume's `CodexBuilds/CatalogCoverage-20261015/`. No commit,
  push, production deployment, private signing material, optical/device or
  worldwide-completeness certification.

- Lorcana holistic edge-case sweep (2026-10-14; local changes over `ec6d64c`
  and the preceding uncommitted recovery work): reproduced three defects in
  selected failing regressions. Mapped offline batches retried the same
  unreachable feed for every owned finish without reporting unreachability;
  explicit no-price results missed completed-check accounting; invalid decoded
  data could poison the daily disk cache, including unrepresentable amounts.
  Fixed batch stopping/summary handling with independent mapped/legacy flags,
  named-provider absence accounting, and validation before cache publication and
  disk hydration. Duplicate products/lanes, cross-category/group data and invalid
  amounts reject; valid null/zero caches remain usable. Added five tests including
  corrected legacy-cache recovery and healthy Pokémon work continuing past its
  first concurrent batches. Finalized final shared/live replay passes 162/162,
  zero failures/skips and two internal QoS warnings; fresh matrix still returns
  all 3,232 quotes across eight sets. Earlier focused replay passes 50 with three
  live skips before the final mixed-provider test. Evidence, fresh reports and
  eight group snapshots remain on SSD at `CodexBuilds/LorcanaEdgeSweep-20261014/`;
  exact-seed live opt-in removed. Updated the implementation/production checkpoints
  and doc pointers. No mappings, schema, CSV or UI changes; no full-target rerun,
  App Store export, web update, physical test, portal change, commit or push.

- Lorcana collection-integrity/failure-recovery acceptance (2026-10-14;
  clean starting `feat/lorcana-implementation@ec6d64c`, local changes): reproduced
  the shared TCGCSV feed retaining transport failures for 15 minutes across
  offline, connection loss, timeout and URL cancellation. The source now permits
  recovered transport retries while keeping rejected-feed/HTTP cooldowns,
  pacing, exact product/finish and cache/watermark rules. Mapped refresh now
  treats URL cancellation and cancelled-task errors as abandoned work instead
  of provider failures. Added seven meaningful acceptance cases for recovery,
  last-good price/ownership retention, Normal/Foil quantities, Add/Undo, stale
  edits, disk reopen, CSV round-trip/idempotence and failed-row correction/retry.
  Stored owner-entered/imported reference values survive reopen; CSV remains
  inventory-only, with no new price/history backup claim. Finalized shared run
  passes 154, zero failures, three deliberate live opt-in skips across 157 cases,
  one internal QoS runtime warning; includes One Piece integration, CSV resume
  and refresh lifecycle. Earlier red bundle has one failed recovery case; first
  focused follow-up passes 44 with three skips before final scenario additions.
  Evidence stays on SSD at `CodexBuilds/LorcanaIntegrityRecovery-20261014/`.
  No mappings/schema/CSV format/UI changes, personal export, live opt-in,
  physical-card work, App Store export, web update, commit or push. Updated
  implementation/production checkpoints and documentation authority pointers;
  exports and web page/URL work remain explicitly deferred. Earlier full-target
  and development archive evidence predates these production recovery fixes.

- Lorcana independent rollout continuation (2026-10-14; local changes): added
  seed-bound opt-in acceptance for every enabled printing/finish using the
  existing runtime, quote service and TCGCSV adapter with fresh isolated group
  caches. All 3,232 lanes / 1,616 printings return valid exact quotes across
  eight sets, zero unavailable/mismatched; the full pricing class passes 19/19
  with zero skips and two internal QoS runtime warnings. Offline replay passes
  16 with three deliberate live skips and one QoS warning. Removed redundant
  nil fallbacks in test receipt serialization. Twelve Python tests pass; retained
  sources reproduce the market catalog/UUID ledger byte-identically with the
  same 15 held decisions. CloudKit source audit passes; strict game-boundary
  audit finds 48 existing matches identical to HEAD and zero Lorcana matches.
  Actual local App Store export fails because the distribution profile is
  unavailable; local identity inventory remains one development/zero distribution.
  No portal updates, signing asset creation, upload, production app/catalog edit,
  physical-card testing or deferred privacy/support work. Reconnected SSD holds
  current evidence and retained earlier full regression/development archive/IPA
  under `CodexBuilds/LorcanaRolloutCloseout-20261014/`. Temporary live opt-in and
  private export options removed; no full-target rerun claimed for test-only work.
  Updated the plan, pricing checkpoint and production checkpoint with results
  and remaining owner-controlled rights/distribution acceptance.

- Owner-requested deferral (2026-10-14): deferred privacy/support page
  publication, live verification and app/App Store Connect URL configuration
  until resumed. Updated the Lorcana plan, production checkpoint, legal checklist,
  Bluehost guide and documentation audit; retained drafts/upload files and left
  the submission prerequisite uncompleted. Documentation-only change; no hosting,
  app configuration or App Store Connect changes.

- Lorcana nonphysical rollout follow-up (2026-10-14; local changes on
  `feat/lorcana-implementation`, base `8613a1d`): profiled the reproduced
  centering latency failure and reused strict native pixel kernels for RGBA
  decoding, gradient averages, silhouette counts and Float/Double medians.
  Exact kernel and ten-fixture geometry/profile comparisons pass without
  weakening resolution, samples, thresholds, selection, confidence or timing
  limits. Focused REQ-022 median/max are 0.540/0.615 s; final complete simulator
  run reports 0.586/0.649 s against unchanged 0.8/1.5 s limits. Finalized full
  target: 2,188 passed, zero failed, 12 skipped, five runtime warnings. The first
  follow-up's seven Browse render failures were an outstanding simulator camera
  permission dialog; all seven replayed successfully after foreground setup,
  then the complete target passed. No Browse assertions or production behavior
  changed. Rebuilt actual iOS ReleaseLocal development archive and IPA export
  pass strict signature, byte-identical catalog, privacy manifest, iOS/minimum17
  and DEBUG-route exclusion checks. No hardware install, distribution upload,
  portal/key/sync change, commit or push. The disconnected SSD required internal
  `/private/tmp/LorcanaRollout-20261014/` fallback; temporary package-cache links
  are restored. Prepared app-and-website privacy/support HTML, mobile/desktop
  browser QA, a Bluehost upload guide and reviewer notes without cards. Live
  website privacy still covers only the website and support returns 404;
  publication/verified app URLs, rights/provider details, distribution and
  physical-device/card acceptance remain open. See
  [the production checkpoint](docs/release/lorcana-production-acceptance.md) and
  [Bluehost guide](docs/legal/bluehost-publication.md).

- Lorcana catalog accuracy continuation (2026-10-13; local changes): inspected
  58 public card images and retained references/digests. Corrected 53 redundant
  card listings and one card bundle, added 13 missing promo footers, verified
  six oversized/errata footers and four unnumbered Quest mappings. Exact source
  joins now handle accents/rarity qualifiers within the correct set; cross-set
  promo aliases need image evidence. Inventory is 3,582 English card records
  and 177 sealed products. All 3,574 numbered records pass recognition/lookup;
  all five unnumbered records pass exact title/Quest checks; all records support
  explicit scanner recovery. The three unreadable Palace Heist components stay
  held for automatic recognition. Upcoming labels advance on release and bind
  browse generations to the transition. Continuation passes 135 simulator and
  eight Python tests; all 58 image digests match. A further camera integration
  fix conditionally reads same-frame card text for known unnumbered Quest footers,
  isolates that text from other games and blocks unrelated historical fallback.
  Six public-image macOS CPU OCR probes succeeded after host acceleration failed;
  observed hyphens/S7 now receive bounded repairs, while real suffixes and
  competing repairs remain protected. Unnumbered source sequence numbers are
  hidden from printed-number presentation. Final expanded run passes 322 tests,
  zero failures/skips. SSD result:
  `CodexBuilds/LorcanaCoverage-20261013/Continuation-4.xcresult` (one internal QoS
  runtime warning). Final oversized/errata browse regrouping also passes all 16
  coverage tests at `Final-Browse-Grouping.xcresult` (two internal QoS warnings).
  Physical acquisition/collection writes, signed delivery,
  pricing, camera/device/CloudKit/release gates remain open. No commit or push.
- Lorcana English catalog completeness pass (2026-10-13; local changes):
  registered offline source discovery with all 3,556 English LorcanaJSON cards,
  80 additional market observations and 177 sealed products across all 21
  TCGCSV groups. Fixed actual bullet/D23 footer formats, artwork suffixes,
  Fabled collector zero and the unnumbered Q3 token. Preserved unknown finishes,
  partial/upcoming labels and separate physical authority. All 3,555 numbered
  source cards pass OCR-text recognition/lookup; all 3,636 card records and 177
  sealed products pass inventory traversal. Final focused simulator run passes
  134 tests, zero failures/skips; six builder tests pass. SSD result:
  `CodexBuilds/LorcanaCoverage-20261013/Focused-3.xcresult`. Thirty-three market
  rows still need footer review; source-only acquisition/saving, pricing,
  signed production delivery, device/camera/CloudKit/release acceptance remain
  gated. See `docs/research/lorcana-catalog-coverage.md`. No commit or push.
- Lorcana isolated UI review launch (2026-10-12; base `1e368b3` plus local
  changes): implemented the opt-in `LorcanaReview` DebugRemoteLocal route with
  isolated collection/portfolio/recovery/catalog-cache storage and an ephemeral
  signed synthetic seed. Eight samples exercise actual scanner callback lookup,
  size/stamp choices, finish selection and held/unknown/unavailable-artwork
  recovery through existing screens. Synthetic names/banner remain visible;
  no camera or price provider runs in this harness. App/test compilation passes;
  the final three new review-launch tests pass with zero failures/skips/runtime
  warnings. The earlier regression log records 62 selected contract passes;
  Xcode stalled in result finalization and that process was stopped, so only the
  later three-test bundle is confirmed finalized. SSD artifacts are under
  `CodexBuilds/LorcanaReviewLaunch-20261012/`. Rendered UI, phone/iPad/large-text,
  VoiceOver, real-card and device acceptance remain open. Production Lorcana
  stays disabled; no commit or push was made.
- Lorcana minimum physical acceptance preparation (2026-10-12): retained the
  supplied 26-file package under the real-card corpus, with all checksums matching
  and three source snapshots identical to the earlier import. Locally replayed
  23 offline assertions and 16 Python evidence-precheck tests, all passing.
  Twelve specimen packets remain unapproved; all 25 iOS scenarios remain unrun.
  Linked the acquisition workflow and documented the precheck's declaration-only
  boundary. No real photos, measurements, human approvals, UUIDs, finishes or
  signed seed were created. No Swift/runtime changes, simulator tests, commits
  or pushes; production Lorcana remains disabled.
- Lorcana representative reference corpus (2026-10-12; base `1e368b3`):
  imported the supplied eight-file research package byte-for-byte under
  `docs/research/lorcana-real-card-corpus/source-package/` and linked its review
  workflow from the current plan. Offline validation passes for 29 inactive
  reference candidates, 35 cited sources and 25 specified scenarios; all supplied
  SHA-256 checksums match. Documented the original guide's stale 23-scenario
  count and generator-only `/mnt/data` paths. Physical specimens, two independent
  reviews, exact UUID/finish approval and approved isolated-seed promotion remain
  open. No acceptance scenarios or simulator tests were executed, no runtime
  changed and production Lorcana support remains disabled.
- Lorcana Slice 4 local ownership/Browse/CSV (2026-10-12;
  `feat/lorcana-implementation` at `9d7c780c` plus local changes): completed the
  partly implemented local adapters and connected them to coherent runtime
  activation. Added checked isolated debug binding, exact UUID/finish import,
  duplicate-source conflict retention and final container catalog validation
  before collection/CSV saves. Scanner printing/finish acquisition and recovery,
  Browse add/undo, finish correction/withdrawal, pagination, normalization,
  disk-backed relaunch and CSV round-trip have deterministic coverage. App/test
  builds pass. The broad selected run passed 252/253; one new test expected an
  imported set name to be replaced, contrary to the metadata contract. The final
  corrected ownership replay passes 13/13 with no failures/skips; 240 other
  regression cases passed and were not repeated. These runs establish passing
  evidence for 253 distinct selected cases. Results retain an internal QoS
  warning. SSD build/cache/log/result artifacts remain under
  `CodexBuilds/LorcanaImplementation-20261012/`, including
  `ownership-regressions.xcresult` and `ownership-final.xcresult`. All physical
  records remain synthetic. Rendered UI, real seed/corpus/device/performance,
  pricing, production ownership/CloudKit and release gates remain open; production
  defaults omit Lorcana. No commit or push was made.
- Lorcana Slice 3 signed local activation (2026-10-12; `feat/lorcana-implementation`
  at `9d7c780c` plus local changes): added bounded canonical Ed25519 releases,
  independent trust/cache/transport wrappers, protected durable UUID/finish/
  evidence transitions and predecessor-validated recovery. Added immutable
  coordinator snapshots, container-authorized publication, scanner/recovery
  activation and a supplied-manifest debug kit with ephemeral keys. Production
  remains disabled and the runtime retains only `.scan`. The final app/test build
  and 129/129 selected simulator cases pass, including 23 new activation cases
  and shared/One Piece regressions, with no failures/skips. One internal QoS
  warning remains in a write-fault case. Build/cache/temp/package/log/result
  artifacts use the external SSD's `CodexBuilds/LorcanaImplementation-20261012/`.
  Selected packaging retains all app resources, tested fixtures and compiled
  code; unused test assets are preserved in the full package/source. Fixture
  compiler annotations and a signature-equality assumption were corrected;
  canonical payload/pin equality now permits independently verified re-signatures.
  Installer/storage attempts failed before cases ran. Prior QA app bundles/data
  were preserved on the SSD; its runtime directory was restored after macOS
  denied an external data path, and app data restored after placeholder repair.
  No simulator erase or main-simulator change occurred. See the
  [plan](docs/plans/lorcana_code_implementation.md) and
  [signed contract](docs/research/lorcana-signed-activation.md). Real corpus/seed,
  rendered/device/camera/performance, production keys/hosting/rights, ownership/
  Browse/import/pricing, sync and release acceptance remain open. No commit/push.

- Lorcana Slice 2 physical contract (2026-10-12; `feat/lorcana-implementation`
  at `9d7c780c` plus local changes): added schema-2 canonical/physical UUIDs,
  size/artwork/distribution/stamp identity, explicit per-printing finish evidence,
  complete candidate universes and retained correction/transition history.
  Extended local catalog lookup, exact printing choice, acquisition validation,
  finish menu and UUID-specific finish correction through existing game adapters.
  Known verified UUIDs retain finish authority when discovery is incomplete;
  acquisition cannot infer uniqueness by filtering unresolved alternatives.
  Real recognizer input, size/stamp/artwork distinctions, stable keys, stale/
  tampered choices and relaunch/read-only recovery are covered by 22 new
  synthetic physical-contract tests. App/test target build and final 82/82
  selected simulator cases pass, with no failures/skips. External SSD artifacts
  use `CodexBuilds/LorcanaImplementation-20261012/physical-final.*`.
  Internal disk exhaustion blocked the wrapper's initial package copy; only
  this conversation's generated packages were preserved by relocation to the
  SSD. Buffered progress led to interrupted runs; one prepared run had 52
  passes and a canceled test. A complete replay then had 81 passes and one
  ineffective JSON-tampering fixture; decoded-field edits fixed it before the
  final pass. One internal QoS warning remains. Project syntax, links and
  whitespace checks pass. See the [plan](docs/plans/lorcana_code_implementation.md)
  and [physical contract](docs/research/lorcana-physical-contract.md). Real physical
  corpus, signing, ownership/Browse/import/pricing, native/device/camera, rights,
  sync and release gates remain open; production stays disabled. No collection
  schema changes, simulator erase, commit or push was made.

- Lorcana Slice 2 provider ingestion (2026-10-12; `feat/lorcana-implementation`
  at base `b1959c6` plus local changes): created the requested implementation
  branch while preserving existing Browse/Collection edits. Rechecked Lorcast's
  API and added bounded offline card/set normalization, mandatory all-print
  requests, receipt/body provenance, continuation/envelope rejection and
  fail-closed malformed/duplicate/conflicting metadata checks. Retained four
  public JSON responses containing 31 card rows and 26 provider sets, with no
  image downloads or inferred physical UUID/footer/finish/market authority.
  App/test target build and 60/60 selected simulator cases pass (12 new ingestion,
  13 Lorcana integration, 31 forward compatibility, four suppression; no skips
  or failures). External SSD results use `CodexBuilds/LorcanaImplementation-20261012/`.
  XcodeBuildMCP's post-run parser hit internal disk exhaustion; direct result
  inspection confirmed the completed passing bundle, which also records one
  internal QoS warning. Capture syntax, receipt digests, project syntax, links
  and whitespace checks pass. See the [implementation plan](docs/plans/lorcana_code_implementation.md)
  and [source inventory](docs/research/lorcana-source-corpus.md). Physical records,
  finish evidence, rights, camera/device, activation, ownership, pricing, sync
  and release acceptance remain open; production stays disabled. No commit or
  push was made.

- Portfolio validation and remediation (2026-10-09; `3c28b30` plus local changes):
  validated the ten supplied findings and fixed ownership refresh staleness,
  synchronous history ranges, replay-consistent accounting, pre-epoch holdings,
  no-op delta publications, loading/exclusion/diagnostic copy and live details.
  Retained terminal pricing replay and the tested performance-factor pipeline.
  Focused simulator suite: 147 executed, one opt-in performance baseline skipped,
  zero failures (146 passed). The first runner failed to bootstrap; two new
  fixtures were corrected before the final pass. Inspected normal PortfolioToday
  and PortfolioHistory screenshots from the tested app on an isolated simulator;
  artifacts remain outside the repo. Build/results use external-drive
  `CodexBuilds/PortfolioReview/`. The
  [remediation ledger](docs/audits/portfolio-review-remediation.md) records scope,
  plan reconciliation, HIG review and evidence limits. Device timing, provider,
  CloudKit and release gates remain open. No commit or push was made by this task.

- Bulk intake Stage 0 (2026-10-07; `3fe972a` plus existing local changes):
  added the default-off, local, backup-excluded session metrics actor, ordered
  scanner event hooks and JSON ShareLink export in Settings → Scanning. The
  payload contains fixed outcomes, durations, interruptions and counters;
  runtime IDs, card names, prices and images are excluded. Unreadable evidence
  is preserved. Debug build and 118/118 selected simulator tests pass (4 new
  metrics-log, 97 scanner, 17 unresolved-store; no failures or skips), including
  dismissed-choice logging with baseline behavior unchanged. Build/test results
  use the external SSD at `TradingCardScannerDerivedData/bulk-intake-stage-0/`.
  Documentation links and whitespace checks pass. The
  [staged plan](docs/plans/bulk-intake-differentiation-plan.md) records the accepted
  later fixes; Stage 1 waits for the owner's pre-change device baseline. No
  physical-device, system share-sheet, provider, CloudKit or release acceptance
  is claimed. No commit or push was made.

- Cross-game scanner edge cases (2026-10-06; `412a09d` plus local changes):
  fixed explicit foreign Pokémon footer leakage into English recognition and
  secondary fallback, unknown Pokémon identity fields in live/recovery lookups,
  modern Magic future/missing/invalid printing metadata and provider-flagged
  oversized objects, and partially overlapping One Piece OCR bounds. Existing
  retro/multiface Magic, Pokémon subset/promo/collision rules, and One Piece
  alternate printing/finish/price/recovery behavior remain covered. Four focused
  tests, final Debug build-for-testing, and 619/619 affected simulator tests pass
  with no skips/failures, including all 27 historical Magic corpus references.
  A public French SVI footer was visually reviewed; this adds no physical-device
  or release acceptance claim. See the [dated edge-case report](docs/audits/scanner-cross-game-edge-cases-2026-10-06.md).

- Historical Magic edge-case review (2026-10-06; `412a09d` plus local changes):
  fixed excluded level-up cards (24 additional general titles), quoted names and
  old ligatures/typographic quotes. Same-title logical identities now remain
  separate exact choices, including B.F.M. halves. Unrelated recognized titles
  abstain; malformed ordinary provider rows fail incomplete rather than silently
  disappearing. Back-face/split aliases, suffixes/stars/leading zeroes, duplicate
  or truncated pages, changing totals and hydration drift have added regression
  coverage. The first provider replay caught Scryfall warnings from escaped
  embedded quotes; a warning-free query was verified for all three historical
  quoted names, with strict complete-name agreement retained. Final build,
  nine focused tests, 432/432 broader affected simulator tests (no skips/failures)
  and 22/22 Python checks pass. All 27 corpus titles/choices still pass; eleven
  captured provider searches resolve 29 exact printings through the shared catalog.
  New provider cases are metadata evidence, not new optical/device acceptance.
  See [edge cases and retained evidence](docs/research/magic-historical-corpus/edge-cases.md).

- General historical Magic scanning (2026-10-06; `412a09d` plus local changes):
  implemented the user's corrected scope, using the corpus as frame/layout
  references rather than adding individually activated cards. Normal raw/slab
  dispatch uses general OCR with 14,360 historical root/face titles, including
  title-only pre-Exodus, full-art, split/flip/transform, foil and planeswalker
  references. Complete current English paper printing searches drive explicit
  printing choice; collector OCR ranks without hiding alternatives. Encounter
  English confirmation, exact-ID hydration, refreshed choice membership and
  immediate pre-write checks preserve exact ownership/finish identity. Large
  printing families have native Details search. All 27 originals reach matching
  titles and printing choices without manual card framing or a per-card allowlist.
  An unlisted Counterspell fixture verifies the ordinary collection writer.
  Debug build-for-testing, 388/388 affected simulator tests (no skips/failures)
  and 22/22 Python checks pass. Three native search captures pass source/render
  HIG review, including accessibility3 wrapping. Static references do not certify live-camera or
  physical-device accuracy. Optional automatic index selection stays disabled.
  See [general implementation evidence](docs/research/magic-historical-corpus/general-scanning.md).

- Historical Magic corpus-backed OCR/save (2026-10-06; `412a09d` plus local
  changes): shared actual card-relative Vision requests between the local scanner
  pilot and private-corpus evaluator. Reconciled Survival of the Fittest `129/143`
  to its exact Exodus printing/current collision family, adding photographic
  visible-number evidence and a fourth dated complete key; retained 150 printing
  IDs and collision blockers. Hash-pinned staging keeps all original images on
  the external SSD and rejects changed/escaping/duplicate sources. Actual OCR on
  27 originals produces one calibrated positive and 26 scope abstentions. The
  normal scanner choice/writer saves its exact printing after English confirmation
  and writes nothing beforehand. Fixed the first run's duplicate source-receipt
  refresh defect with replacement/rerun coverage. Focused simulator 27/27,
  affected regression 316/316, Python 20/20 and Debug build-for-testing pass.
  Annotated framing/repeated stills do not certify held-out positive, independent
  camera-frame, live-provider acquisition or physical-device acceptance. Production
  remains disabled; broader frame templates are next. See the
  [corpus evidence and reproduction](docs/research/magic-historical-corpus/README.md).

- Historical Magic photographic corpus intake (2026-10-06; `412a09d` plus local
  changes): inspected the supplied sources-only archive without executing its
  embedded downloader; separately downloaded and decode-verified all 27 images
  on the external SSD. Visual review supports 20 photographic examples and seven
  clean-front controls. Recorded per-image hashes, preserved manifest labels and
  corrected the Unhinged Forest test-case assumption to black-border full-art.
  Survival of the Fittest has visible `129/143`, supplying an Exodus photographic
  review lead. Exact printing/face labels, held-out OCR evaluation and device
  acceptance remain open; no runtime/index changes or optical pass claims.
  See the [corpus review](docs/research/magic-historical-corpus/README.md).

- Historical Magic D integration (2026-10-06; `412a09d` plus local changes):
  reviewed three provider fronts for printed `number/143`; retained five complete
  all-era English/paper searches and seven exact-ID collision captures. Reconciled
  all 150 index identities, normalized Spanish/`es` and corrected PEXO's per-printing
  date before Exodus. Three dated key receipts expire 2026-10-07 UTC; outside-era
  and promo matches remain blockers. Added bounded same-frame OCR, historical
  namespace/profile pins, encounter-scoped English confirmation, exact hydration,
  printing choice, pre-save collision/activation checks and persisted recovery.
  Historical scanner/adapter production defaults remain off. Final selected
  regression passed 314/314 and Python importer/reconciliation passed 13/13.
  The real-store recovery recheck passed 10/10 after fixing identifier generation
  and correcting a fixture that bypassed held-card protection; exact row/finish
  keys remain unchanged. Evidence is retained on the external SSD under
  `CodexBuilds/MagicHistorical`. Final Debug build and standard/accessibility
  picker/Details captures pass the inspected UI checklist; English confirmation
  carries within an encounter and direct recovery applies the same gate. No known camera-photo folder is available;
  physical/device acceptance and broader plan gates remain open. See the
  [plan](docs/plans/magic_historical_recognition_plan.md) and
  [pilot report](docs/research/magic-historical-pilot/README.md).

- Historical Magic initial C index slice (2026-10-06; `412a09d` plus local
  changes): captured/hash-pinned dated MTGJSON AllPrintings/EXO and complete
  Scryfall EXO inputs on the external drive. Streamed 123,822 source rows into
  a full disposition ledger; source rows/faces are not a physical denominator.
  Bundled 143 exact-ID reconciled Exodus printings plus seven held cross-era
  collision records. Added dictionary lookup, explicit per-key all-era receipt
  membership/expiry/source-context checks and atomic compatible profile/index
  activation. Physical number visibility is unknown and actual completeness
  receipts are empty, so historical acquisition stays disabled. All 145 focused
  simulator tests and eight importer tests pass. Artifact size is 383,009 bytes;
  simulator load p95 68.3 ms and warm-query p95 0.036 ms. Memory/device/optical,
  current-source reconciliation and D adapter/save gates remain open. See
  `docs/research/magic-historical-pilot/README.md` and the current recognition plan.

- Historical Magic first implementation slice (2026-10-06; `412a09d` plus local
  changes): added versioned inert local recognition profiles, exact printing-ID
  overrides, deterministic catalog/profile/index generations and atomic
  compare-and-publish activation. Registry projection preserves schema-1 modern
  vocabulary and authority. Added six profile tests; 136 focused simulator tests
  and 18 MagicCatalogCore tests pass after a 130-test pre-change baseline.
  External drive holds DerivedData, package caches and result bundles. Retained
  a reproducible 910-set inventory (262 Phase-1 review leads), source/output
  hashes and explicit language/layout policy. Set counts do not establish a
  physical denominator. Historical acquisition remains disabled; physical corpus,
  reconciliation/index/freshness, historical adapter/OCR/picker/save and device
  gates remain pending in `docs/plans/magic_historical_recognition_plan.md`.

- Historical Magic plan review follow-up (2026-10-06): incorporated namespace-aware
  adapter preparation/lookup/choice/retry, candidate-universe completeness/freshness
  checks at lookup and save, printing-versus-finish/SKU identity rules, explicit
  encounter-scoped language evidence/confirmation and a reviewed legacy layout
  allowlist. Split B into app-local B1 and deferred signed schema-2 B2 after the
  bundled pilot; added failure/acceptance cases for each invariant. Documentation
  only; no app, catalog, schema, signing or rollout changes.

- Historical Magic implementation planning (2026-10-06; `412a09d` plus local
  documentation changes): source-checked the collector-number-era proposal and
  wrote `docs/plans/magic_historical_recognition_plan.md`. Corrected the scanner
  gate, set-versus-printing/profile assumptions, inventory-helper completeness,
  candidate uniqueness and exact scope claims. The plan covers inert profile
  contracts, a reconciled index, a bounded legacy OCR pilot, printing/finish
  choice, round-trips and device/rollout acceptance, with pre-Exodus deferred.
  No implementation, catalog adoption, build or rollout was performed.

- Card coverage data intake (2026-10-06; `412a09d` plus local changes):
  retained only 471 exact Pokémon parallel eligibility rows, two Magic PLG20
  filter regressions and 21 One Piece printing review leads. Retained hashes,
  sizes/counts, unique eligibility keys and negative cases pass. Compared
  existing NEO mappings and One Piece families; excluded duplicate data, stale
  aggregate counts, competing contracts and flawed helpers. Internal One Piece
  rows are available here despite the package's missing-input claim. No runtime
  adoption or release acceptance change. See the
  [intake note](docs/research/card-coverage-gap-data/README.md).

- Card coverage research report (2026-10-05; `f40e704` plus local changes):
  added `docs/audits/card-coverage-gaps-and-research.md` with known boundaries,
  unverified coverage, research priorities and closure criteria for Magic,
  Pokémon and One Piece. Direct Pokémon payload inspection corrected the
  earlier inference that low manifest cardCount values demonstrated missing
  cards; payload row counts meet the recorded standard slot counts for those
  eight entries. Magic token/art routes are distinguished from ordinary-path
  exclusions. Relative report links and diff whitespace checks pass. No source,
  catalog, device or release acceptance change is claimed.

- One Piece normal-app correction (2026-10-05): owner rejected the renamed app
  and isolated review collection. Built and installed the original
  TradingCardScanner identity/name with normal collection paths and a verified
  owner-local signed catalog enabling One Piece alongside Pokémon and Magic.
  Only the verified public pin is retained for subsequent ordinary local builds.
  The catalog copy and in-place installation succeeded without uninstall/export.
  Focused owner-catalog/storage selection executed 32 tests with zero failures
  and one expected simulator data-protection skip. Collection contents and camera
  behavior await phone confirmation. This supersedes the review-storage flow below.

- One Piece existing-app review update (2026-10-05; superseded): owner declined backup/app
  removal and explicitly requested reuse of the working scanner app. Added a
  signed debug-only opt-in for Home Screen review under the existing app identity,
  still using the separate OnePieceLocalReview storage root. The kit tool supports
  `--reuse-existing-app`; ordinary builds without the opt-in remain unchanged.
  Device build passed and two focused simulator tests passed. In-place install
  and signed catalog copy succeeded without uninstall/export. Remote launch was
  denied because the phone is locked; owner unlock/open and first physical scan
  remain pending. No production or shared-collection acceptance is claimed.

- One Piece physical-review preparation (2026-10-05; local changes): prepared a
  fresh full-corpus ephemeral signed kit and a separately identified “One Piece
  Review” DebugRemoteLocal app. Home Screen activation is restricted to the
  separate debug/local-only bundle and explicit public review pin; the kit tool
  now emits its review Info.plist. Device build passed with separate identity and
  no iCloud entitlements; two focused simulator tests passed. iPhone installation
  failed because its free developer-profile app slots are occupied. No existing
  app was replaced/deleted. Backup of the older scanner container was blocked by
  automatic approval review pending explicit export authorization; no backup
  ran. `docs/plans/one_piece_device_review.md` records the first-card checklist.

- One Piece v1 preparation (2026-10-05; uncommitted changes based on `534127f`,
  matching cached and live remote `main`): recorded owner approvals for private
  installs, English/verified/text-only scope and source roles in
  `docs/plans/one_piece_release_acceptance.md`. Moved seed preparation off the
  main actor, made recovery reload explicit and blocked during scanner work,
  retained authorities on no-change retries, and added the default-off production
  collection-write flag (remote-authority only). Added One Piece hosting cache
  rules and signed immutable namespace restoration, preserving existing publisher
  callers. Prepared deterministic printing/price/device samples and corrected
  local review pricing and CSV documentation. App build and 59 One Piece tests
  passed; final broader selection executed 159, zero failures and one expected
  simulator data-protection skip. Core suite 40 passed plus enhanced CLI case;
  seven focused Python tests and cache/link/diff checks passed.
  Rendered recovery QA preserved the Collection tab on no-op Retry and disabled
  Retry during Scan, restoring it after leaving Scan. This is simulator UI evidence.
  MCP's later export hit internal disk space; preserved this task's two bundles on the external SSD
  and reran directly there. No commits/push, production keys/publication, physical
  acceptance, CloudKit or archive evidence. Signing-key storage choice is pending.

- One Piece remaining-audit cleanup (2026-10-05; local changes on
  `merge/one-piece-integration@55dc1e4`, verified equal to freshly fetched
  `origin/main` before editing): removed three accidentally committed
  `undefined/` adapter copies, corrected model spacing and stale scope wording,
  accepted registered CSV display names while preserving unknown identities,
  moved fresh withdrawal-watermark reads off the main thread, and separated
  in-flight requests across withdrawals. Fetch-start timestamps and newer-cache
  retention prevent an older completion from replacing fresh data; the default
  cache moves to v2. Optional catalog failures now have a visible Retry action
  and retain update observers so later verified activation can restore the
  module without relaunch or weakening collection-write policy. The initial
  focused simulator selection passed 94/94; final pricing/cache, runtime,
  scanner/recovery, activity and CSV selection passed 257/257, zero failures or
  skips, with terminal `TEST SUCCEEDED`. Result:
  `<external-ssd>/CardScannerBuild/OnePieceAudit-2026-10-05/FinalRegression.xcresult`.
  The initial MCP test export uses its fixed app-support directory; derived
  data and the final run's result/logs use the external drive. A subsequent
  layout-only fix and final build passed; inspected the deterministic
  `CatalogUnavailable` screenshots on iPhone 17 Pro / iOS 26.5, checked Retry
  and Collection navigation, and verified headers/tabs remain visible. Local
  screenshots/checklist are ignored artifacts; prior `ui-latest` captures were
  preserved. The architecture audit still reports the same 37 existing legacy
  branches. No commit, push, device/provider/CloudKit or release certification.
  See the [current handoff](docs/audits/one-piece-integration-review-handoff.md).

- One Piece integration review fixes (historical checkpoint, 2026-10-05;
  uncommitted on `6b64abe` at verification time, subsequently committed through
  `55dc1e4`):
  isolate optional launch failures, reuse verified catalog snapshots/seeds,
  restore activity/CSV compatibility, preserve recovery copy state and purchase
  links, rehydrate current Pokémon definitions, batch history-write validation,
  make price-cache generation/freshness explicit, and verify signing against
  app-pinned keys. The activity finish picker now uses the bound registry and
  enables selection before Save. Final simulator regression: 300 passed, zero
  failures/skips across scanner, recovery, import, activity, pricing/cache,
  runtime, and signed-store suites. One Piece core/publisher: 40 passed; Python
  One Piece pipelines/trust anchors: 48 passed. Workflow YAML/shell syntax,
  165 local documentation links, and `git diff --check` pass. The expanded
  boundary audit reports 37 existing branches; legacy extraction and production
  rollout/collection-write/device/release gates remain open. Existing user
  edits are preserved; no commit, deployment, or release certification.
  See the [corrected handoff](docs/audits/one-piece-integration-review-handoff.md).

- One Piece plan/source reconciliation (2026-10-05; main checkout at `6b64abe`):
  updated the [implementation ledger](docs/plans/one_piece_code_implementation.md)
  and [catalog design](docs/plans/one_piece_catalog_integration_plan.md) for the
  committed integration, current corpus/base mappings, exact finish correction,
  container-bound withdrawal and catalog adapter extraction. Existing full-kit
  local base-case acceptance is next; legacy Browse/import and external gates
  remain open. Read-only boundary audit confirms eight Browse labels. Plan-only
  update; no implementation, build or app/package test rerun, and the recorded
  192-test selected checkpoint remains historical evidence.

- One Piece merge-branch review handoff (2026-10-05): transferred 183 integration
  files onto `merge/one-piece-integration` in the main checkout, preserving its
  existing whitespace edit and `undefined/` files. `main` and the source worktree
  remain unchanged; no commit was created. Added a factual
  [change report](docs/audits/one-piece-integration-review-handoff.md) identifying
  code boundaries, catalog/pricing scope, existing verification and remaining
  acceptance work. Documentation-only follow-up; no new build/test run.

- Base-case handoff / Pokémon catalog extraction (2026-10-05; One Piece worktree
  at `69c714f`): moved Pokémon provider/offline/disk-cache/historical behavior
  into game-owned catalog files, retaining persisted keys and captured modern
  definitions. Central catalog dispatch/coalescing is generic; eight remaining
  audited branches are all in Browse. All 192 selected tests passed in one
  checkpoint, including One Piece scan/save pricing, exact lanes and quote
  withdrawal, pricing/cache suites and legacy game compatibility. Result:
  `test_sim_2026-10-05T13-01-49-160Z_pid18958_cc372487.xcresult`.
  Installed and relaunched the simulator build with the unchanged full ordinary/
  base-pricing kit. Plan priority is local base-case acceptance before further
  framework or special-printing work; device/camera/production gates stay open.
  See [Package 3](docs/plans/one_piece_code_implementation.md#package-3-move-existing-behavior-behind-existing-adapters).

- Magic catalog adapter extraction (2026-10-05; One Piece worktree at `69c714f`):
  moved ordinary-card and signed/live token/art routing into `MagicCatalogAdapter`,
  registered by the runtime and legacy-compatible default factory. Central catalog
  now prepares/coalesces adapter identifiers, caches bounded lookup outcomes and
  preserves retrieval timestamps without storing the user's printing selection.
  All 55 focused Magic/forward-compatibility/historical-Pokémon/One-Piece cases pass
  in `test_sim_2026-10-05T12-37-17-792Z_pid18958_d68ce592.xcresult`. The strict
  boundary audit remains red at 11 matching labels. Signed Magic activation,
  Pokémon catalog, Browse/import extraction and release gates remain open.
  Updated app/full-kit relaunch retained the existing Shanks/portfolio $8.16
  display; no new provider request or camera acceptance was claimed.
  See [Package 3](docs/plans/one_piece_code_implementation.md#package-3-move-existing-behavior-behind-existing-adapters).

- One Piece withdrawal/retired-session acceptance (2026-10-05; existing worktree
  at `69c714f`): expanded the signed activation fixture to attempt actual
  single/multi-claim finish corrections after quarantine. Rows, acquisition
  claims, ledger operations, inventory events and price history remain unchanged.
  Added conflict/stale revision and retired/replacement storage-session coverage.
  All three focused tests pass in `test_sim_2026-10-05T12-24-13-145Z_pid18958_115e2d5a.xcresult`;
  no app behavior change or full regression run. The architecture audit still
  identifies 13 legacy Pokémon/Magic case labels. Full-plan/device/production
  gates stay open; local base-case testing remains the immediate handoff.
  See [Package 1 evidence](docs/plans/one_piece_code_implementation.md#package-1-implementation-checkpoint-2026-10-04).

- One Piece cached-price withdrawal (2026-10-05; existing worktree at `69c714f`):
  exact mapping fingerprints persist with owned/reference quotes. Catalog
  publication withdraws managed-provider values before exposing a changed
  generation; manual prices and permanent printing IDs stay intact. Older quote
  receipts cannot restore a withdrawn value. The app binds consumers to its
  authoritative storage container, using the coordinator's current snapshot.
  The consolidated One Piece/pricing selection passed 103/103; the focused
  same-container rebinding/quote-cache recheck passed 18/18. Relaunch found that
  older feed-cache receipts could delay restoration; feed caches are now bound
  to catalog generation. Its test caught default-protocol dispatch; explicitly
  async actor implementation fixed it and the affected test passed. Internal
  disk exhaustion during test packaging was resolved by retaining two generated
  bundles on the SSD. Final full-kit relaunch/Refresh Prices restored the saved
  Shanks copy and portfolio value to $8.16. Base-case local
  acceptance is next; production/device and special-printing gates remain open.
  See the [current handoff](docs/plans/one_piece_code_implementation.md#base-case-pricing-priority--2026-10-04).

- One Piece exact base pricing (2026-10-04; existing worktree at `69c714f`):
  reviewed 1,961 original base mappings across 48 retained price groups; 412
  ambiguous/qualified-title or missing-lane decisions remain held. Permanent
  physical IDs/counts preserved. Exact TCGCSV product/Normal-Foil quotes are wired
  through runtime, Price Check, Browse details/add and collection refresh; no
  condition SKU, base-card fallback or zero-dollar placeholder is invented.
  Four Python review tests and two affected core tests pass. The app checkpoint
  passed 56/59 initially; corrected three synthetic completeness claims, then
  all three pricing tests plus affected Browse registration passed. Full debug
  kit verifies (20,873,783-byte envelope); unsigned revision 14 validates against
  revision 13. Live simulator: Shanks Romance Dawn Foil showed $8.16, adding one
  copy persisted/displayed $8.16 in collection; unmapped FILM RED Nami stayed
  unpriced. Camera save now also routes to the exact adapter; its focused
  save/choice/quote/persistence test passes without paid credentials. There are
  61 distinct passing app cases across the checkpoint and affected rechecks.
  No production sync/rights/device gate closed.
  See the [base pricing ledger](docs/plans/one_piece_code_implementation.md#base-case-pricing-priority--2026-10-04).

- One Piece full ordinary app checkpoint/local kit (2026-10-04; existing worktree
  at `69c714f`): expanded scan/printing-choice/finish/save coverage through ST13,
  OP17, EB03/EB04 and PRB01/PRB02; held ST30/ST31 rows remain unowned. The 43-case
  app selection passed 41 initially, with two new assertions incorrectly assuming
  Browse exposed all retained products. Corrected to 52 verified-target groups;
  both affected rechecks pass. No full suite repeated. Generated and verified one
  full-corpus debug kit on the SSD; 2,745 printing records, 16,119,026-byte signed
  envelope, independent ephemeral key/revision-one local bootstrap. Unsigned
  publisher successor remains revision 13. Production, pricing, image rights,
  sync, rendered/device and activation/memory gates remain open. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md#latest-full-ordinary-batch--2026-10-04).

- One Piece full ordinary corpus adoption (2026-10-04; existing worktree at
  `69c714f`): adopted all 58 ordinary product groups and 2,731 selected rows,
  including the retained legacy PRB01 release page. Current corpus: 2,692
  canonical cards, 2,745 printings (2,490 verified, 224 provisional, 31 conflicted),
  8,237 observations, 2,940 captures and 257 open discrepancies. All 817 earlier
  printing/artwork records, 794 canonical records and 19 product records remain
  unchanged. Exact replay matches all five artifacts; unsigned revision 13
  validates against revision 12 as protected review and is retained on the SSD.
  All 42 selected Python tests pass. Core: 39 passes and one assertion failure
  from the new test assigning base EB04-061 to OP17 instead of OP15; corrected
  and the affected recheck passes. App checkpoint/local kit remain pending; no
  production, rights, pricing or completeness gate closed. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md#latest-full-ordinary-batch--2026-10-04).

- One Piece full ordinary capture/source review (2026-10-04; existing worktree at
  `69c714f`): completed the 57-product capture with no availability/empty-page
  gaps and 2,935 retained source records. Extracted shared retained-source
  validation and added `--audit-only`: full-batch issue reporting without identity
  allocation or corpus adoption. Initial audit: 22 of 57 products source-ready;
  remaining issues include provider title annotations, special physical listings
  and missing starter finish evidence. Corrected exact printed-number title
  annotations while preserving treatment labels. New authored fixtures remain
  deferred to the consolidated checkpoint. No builds/suites, revised registry
  or successor candidate. Audit artifact:
  `/private/tmp/one-piece-bulk-source-audit-20261004/product-source-audit.json`.
  See the [execution plan](docs/plans/one_piece_code_implementation.md#ordered-work-packages-and-exit-evidence).

- One Piece full ordinary draft/capture (2026-10-04; existing worktree at
  `69c714f`): prepared a private unadopted 57-product, 2,730-row batch, preserving
  all 17 earlier product specifications. Combined-release base rows, selected
  starter reprints and held parallel artwork stay explicit; PRB-01 release-page
  evidence remains a scoped gap. Added whole-batch capture continuation for HTTP
  availability/empty retailer results while retaining fatal integrity checks.
  Corrected reuse of the already-retained OP17 series-index capture ID/filename
  without changing its bytes. Full-batch capture is running; no revised physical
  registry or catalog candidate yet. Authored fixtures are deferred to the final
  consolidated checkpoint; no builds or suites run. See the
  [execution plan](docs/plans/one_piece_code_implementation.md#ordered-work-packages-and-exit-evidence).

- One Piece bulk inventory implementation (2026-10-04; existing worktree at
  `69c714f`): added `scripts/discover_one_piece_products.py` using the retained,
  paced capture transport. Captured all 18 observed official product-index pages,
  58 ordinary series lists and 3,881 numbered artwork rows; 52 linked product
  pages include older PHP and directory-style release pages. Combined OP14/OP15
  and EB04 prefixes, shared deck pages, reprint aliases, future products and
  independent market-group candidates remain explicit discovery evidence.
  Private `bulk-product-discovery-v3.json` is retained on the external SSD.
  No physical UUIDs allocated, catalog coverage promoted, builds or suites run.
  Authored pagination/combined-release/reprint/offline fixtures and added the CI
  entry; execute them at the consolidated checkpoint. Next: review the complete
  product manifest and capture/reconcile ordinary printing evidence as one batch.
  See the [execution plan](docs/plans/one_piece_code_implementation.md#ordered-work-packages-and-exit-evidence).

- One Piece bulk execution change (2026-10-04; owner instruction): plan now
  batches all remaining ordinary OP/ST/EB/PRB products into one implementation
  deliverable with one consolidated replay/core/app checkpoint and one successor
  candidate/local kit. Bounded capture chunks remain resumable internal work;
  missing physical evidence stays held. The remaining physical distinctions form
  a second bulk pass. No implementation or tests in this planning update. See the
  [ordered execution plan](docs/plans/one_piece_code_implementation.md#ordered-work-packages-and-exit-evidence).

- One Piece OP-04/OP-05/ST-11/ST-12 batch (2026-10-04; existing worktree at
  `69c714f`): retained 270 new standard identities, 246 verified and 24 provisional.
  Missing retailer finishes remain held; OP-05 PSA Magazine/SP rows are explicitly
  excluded from base-art evidence. Preserved all 547 earlier printing records.
  Current corpus: 794 canonical cards, 817 printings (692 verified, 117 provisional,
  eight conflicted), 2,515 observations, 856 captures and 127 open discrepancies.
  Allocation-free replay matches all five artifacts. Unsigned revision 12 validates
  against revision 11 as protected review; no signed kit/publication. All 40 core
  and 35 Python tests pass. All 43 selected One Piece integration tests pass,
  including the four new product choice/finish/save flows and held-finish ownership
  exclusions. The unsigned revision-12 candidate is retained on the external SSD;
  see the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece capture/discrepancy pipeline (2026-10-04; existing worktree at
  `69c714f`): added bounded retained-byte product capture with observed pagination,
  exact source/group checks, four globally paced image workers, explicit orphan
  recovery and offline mode. Replayed all 13 real products/533 selected artworks
  without network or source-manifest changes. Added 103 durable held-record/scope
  discrepancies with retained resolution history; all five reconciler artifacts
  match replay. All 32 selected Python tests pass. No iOS/core build or new live
  coverage. Next: ordinary-product expansion and the remaining activation checks;
  see the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece reviewed-product manifest migration (2026-10-04; existing worktree
  at `69c714f`): replaced reconciler product/reprint constants with the durable
  13-product, 533-identity manifest. Preserved all 547 printing records, artwork,
  aliases, finish evidence and existing observation keys. Two retained-byte runs
  reproduce identical outputs; registry/observations/inventories also match the
  prior corpus. Updated only review scope and the inaccurate retailer-only finish
  limitation. Added seven authored pipeline tests and workflow coverage; all
  24 selected Python tests pass. No iOS/core build. Capture automation, further
  coverage and activation ordering remain open in the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece developer-handoff recalibration (2026-10-04; existing worktree at
  `69c714f`): reviewed uncommitted runtime, correction, capture/reconciliation and
  workflow source. Updated documentation only: distinguish implemented work from
  remaining activation ordering, specify the reviewed product/discrepancy schemas,
  split retained-byte manifest migration from capture expansion, and define replay
  and crash-recovery acceptance. Corrected the focused verification scheme and
  removed a nonexistent test-file requirement. No implementation, build or test
  run. See the [code/file-level handoff](docs/plans/one_piece_code_implementation.md#codefile-level-implementation-handoff).

- One Piece exact correction and evidence checkpoint (2026-10-04; worktree
  `one-piece-integration`, base `69c714f`): corrected the two ST-10 OP-01 review
  descriptions and reconciler output; replay retained all 533 standard identities
  and reproduced registry, observation, inventory and review JSON exactly. Added
  synchronous printing/finish validation to the One Piece adapter and all three
  collection correction mutations, with per-container adapters and monotonic
  activation revisions configured from the app root. The selected 42-case suite
  compiled with 41 passes and one test-fixture failure; after fixing its
  uppercase-UUID input and adding no-adapter/price-key assertions, the affected
  test passed in isolation. The full selected suite was not rerun after that
  test edit. A source audit also traced CSV, normalizer, detail-edit, quantity
  and removal writes to their capability/store gates. See the
  [Package 1 checkpoint](docs/plans/one_piece_code_implementation.md#package-1-implementation-checkpoint-2026-10-04).

- One Piece implementation handoff detail (2026-10-04; existing worktree at
  `69c714f`): expanded the current execution plan with prescribed files/APIs,
  collection authority and mutation ordering, product capture/manifest schema,
  Pokémon/Magic extraction targets, signed seed/hosting contract and focused
  verification inputs. External release decisions are explicit owner inputs.
  Documentation-only; no implementation, build or test rerun. See the
  [code/file-level handoff](docs/plans/one_piece_code_implementation.md#codefile-level-implementation-handoff).

- One Piece efficiency/plan audit (2026-10-04; existing worktree at `69c714f`):
  inspected current code, registry, publisher artifacts and existing test logs.
  Current state reaches ST-10/OP-03: 534 canonical cards, 547 printing records
  (446 verified, 93 provisional, eight conflicted) and 1,727 observations. Latest
  logs record 40 core and 40 One Piece integration passes. Updated only plans:
  retire small-demo-next priorities, batch catalog work, close exact correction
  and remaining routing gaps, and consolidate verification at milestones.
  Retained full physical coverage, rights, delivery, device and sync requirements.
  The two ST-10 reprint evidence descriptions still need manufacturer-only wording;
  no code/data fix, build or test was performed in this audit. See the current
  [execution plan](docs/plans/one_piece_code_implementation.md).

- One Piece next starter/booster coverage (2026-10-04; existing isolated worktree
  at `69c714f`): retained all 202 standard OP-02/ST-05–ST-09 rows, with 200 new
  verified printings and two provisional revision records. Current corpus: 394
  canonical cards, 405 printings (306 verified, 91 provisional, eight conflicted),
  1,284 observations. All earlier 203 printing records are unchanged; offline
  replay is exact and protected publisher revision 10 validates against revision 9.
  Prepared the expanded signed local kit externally. Fixed source timestamp
  validation to accept fractional ISO-8601 seconds; invalid values still fail.
  All 40 core and 40 One Piece integration tests pass, exercising one card per
  new product through recognition/choice/finish/save. Later products, revision
  reconciliation and production gates remain open in the
  [review corpus](OnePieceCatalogCore/ReviewCorpus/english-stress/README.md).

- One Piece remaining launch starters (2026-10-04; existing isolated worktree
  at `69c714f`): added all 51 standard numbered ST-02/ST-03/ST-04 records, with
  24 more verified acquisition printings. The corpus now retains 192 canonical
  cards, 203 printing records (106 verified, 89 provisional, eight conflicted)
  and 678 observations. Retained every duplicate retailer finish assertion;
  unresolved original/revision and normal/foil disagreements remain review-only.
  Publisher revision 9 preserves revision 8 identities, offline replay is exact,
  and the expanded signed debug kit is prepared externally. All 39 core and 40
  One Piece integration cases pass, now exercising all four launch starters.
  Later products, original/revision reconciliation and production gates stay open
  in the [review corpus](OnePieceCatalogCore/ReviewCorpus/english-stress/README.md).

- One Piece standard starter/booster expansion (2026-10-04; existing isolated
  worktree at `69c714f`): retained all 17 ST-01 and 121 OP-01 standard-art rows with
  permanent UUIDs and independent retailer finish evidence. Enabled 69 additional
  verified printings (ten starter, 59 booster); 68 errata records remain provisional
  and one conflicting starter leader remains excluded. The corpus now has 141
  canonical cards, 152 printing records and 518 observations. Offline replay
  reproduces all artifacts without UUID allocation; publisher revision 8 retains
  the earlier identities and an expanded signed debug kit is prepared externally.
  All 39 core and 40 One Piece integration tests pass, including ordinary Karoo,
  starter Luffy and booster Shanks choice/finish/collection paths. No app images,
  market joins, prices or production enablement were added. Remaining original/
  revision distinctions and further starter/booster products are still open in
  the [review corpus](OnePieceCatalogCore/ReviewCorpus/english-stress/README.md).

- One Piece rendered Browse base case (2026-10-04; existing isolated worktree at
  `69c714f`): launched the expanded signed review kit, searched for FILM RED Nami,
  added one raw foil copy and verified release/finish/quantity after stopping and
  relaunching the app. Reinstallation also retained the review collection. Fixed
  internal product IDs in Browse projections and replaced unsupported-pricing
  retrieval/history claims with “Pricing unavailable”; the updated detail
  accessibility tree confirms that state. All 102 selected One Piece/Browse tests
  pass with no skips or failures. Camera OCR, rendered scanner choice, broader
  English corpus and production gates stay open. See the
  [local review instructions](TradingCardScanner/OnePieceCatalogSeed/LOCAL_REVIEW.md).

- One Piece retail base-catalog expansion (2026-10-04; existing isolated worktree
  at `69c714f`): reviewed twelve FILM RED retail alternate-art printings against
  the manufacturer's product/card list and explicit foil specification. The
  durable corpus now holds 13 verified printings and one provisional record,
  14 canonical cards and 103 observations. Retained sixteen raw source responses
  privately on the external review drive; app artwork URLs and market joins stay
  absent. All 38 core tests and 39 selected app cases pass, including real retail
  Nami scanning, explicit choice, foil and collection identity. Publisher revisions
  6/7 retain UUIDs across protected expansion and unchanged replay; prepared an
  expanded signed local kit. Original starter Nami finish, ordinary booster/starter
  coverage, rendered/device and production gates remain open. See the
  [review corpus](OnePieceCatalogCore/ReviewCorpus/english-stress/README.md).

- One Piece real local base case (2026-10-04; existing isolated worktree at
  `69c714f`): debug/local-only launches can load a signed review catalog, scan and
  Browse One Piece and write an isolated persistent collection. Databases and
  recovery use a separate review directory; no remote One Piece updater or price
  adapter is created. Prepared a real small signed catalog on the external SSD
  with an ephemeral key. The real P-001 winner test covers recognition, explicit
  choice, sole foil resolution, disk save/reopen, CSV export and offline Browse.
  The checkpoint executes 68 cases: 67 passed, one existing storage skip, zero
  failures. The test runner shut down the simulator before separate installation,
  so rendered launch and physical-camera/process-relaunch acceptance stay open.
  See the [local review instructions](TradingCardScanner/OnePieceCatalogSeed/LOCAL_REVIEW.md)
  and [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece required import validator (2026-10-04; existing isolated worktree
  at `69c714f`): new-game CSV rows now require their installed printing adapter
  before any ownership operation. Writable capability alone cannot bypass exact
  identity validation; existing Pokémon/Magic legacy import behavior is retained.
  The simulator checkpoint passes all 72 selected One Piece integration, CSV
  resume and forward-compatibility cases, including refusal of numbered/UUID
  One Piece and future-game rows without an adapter. The plan records the remaining
  exact-printing finish-correction gap before write enablement. Links and diff
  whitespace pass; production remains gated in the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece normalization live-policy guard (2026-10-04; existing isolated
  worktree at `69c714f`): request discovery, legacy sealed-artwork repair and
  metadata application now honor current container write permissions. Both save
  paths validate pending game writes; sealed rekeying shares the configured store.
  A suspended One Piece lookup discards its result after permission withdrawal,
  preserving identity, metadata, artwork, history and price observations.
  The focused simulator checkpoint passes 84 cases across One Piece integration,
  normalization and forward compatibility. Plan links and whitespace checks pass;
  wider direct-save, physical reconciliation and production sync gates remain
  open in the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece Browse activation refresh (2026-10-04; existing isolated worktree at
  `69c714f`): updates now carry their own game and catalog revision, preserving
  older global provider events. Refresh only affected game directories; restart
  unchanged active searches through the existing debounce so old-generation rows
  and cursors are discarded. Open sets filter updates by game/set and rebase their
  descriptor on deliberate reset; pagination remains pinned. Withdrawn sets clear
  old selectable rows. The Browse checkpoint passes 104 selected tests, four
  focused rebase/scoping follow-ups pass, and the final withdrawal guard compiles
  in a build-only checkpoint. Whitespace and plan links pass. Rendered navigation,
  device, production and wider corpus gates remain open in the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece required finish evidence (2026-10-04; existing isolated worktree at
  `69c714f`): rules version 2 requires an explicit catalog-supported finish review
  for every verified physical variant, agreeing with canonical number, language
  and release. Missing/contradictory claims, market observations and image-only
  roles are rejected. Migrated the real winner review to its manufacturer finish
  specification; participant stays provisional with no finish. Unsigned publisher
  revisions 4/5 preserve both UUIDs across protected migration and replay.
  All 38 core/publisher tests and 43 selected app tests pass, with successful
  terminal processes. Plans, JSON/candidate hashes and whitespace checks pass.
  Production, corpus coverage, rights and device/sync acceptance remain open in
  the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece first real award reconciliation (2026-10-04; existing isolated
  worktree at `69c714f`): allocated durable P-001 winner and participation UUIDs
  from reviewed official event evidence. The manufacturer specifies the winner's
  silver foil; a grading-company physical photograph independently corroborates
  the award identity and WINNER lettering. Participation remains provisional
  with unknown finish. Five retained responses match recorded hashes; six new
  observations bring the combined review candidate to 67. Publisher revisions
  2/3 retain both UUIDs and evidence, with no automatic candidates or market joins.
  The package checkpoint passed 32/34 initially; both affected corpus tests pass
  after timestamp/canonical-order corrections. Three selected app tests pass for
  the real OCR/choice/finish/Browse boundary and existing scanner regressions.
  Image URLs, production sync and pricing remain disabled; coverage, rights,
  further physical reconciliation and device acceptance remain open. See the
  [reviewed award evidence](OnePieceCatalogCore/ReviewCorpus/english-stress/README.md).

- One Piece unresolved-finish contract (2026-10-04; existing isolated worktree
  at `69c714f`): unverified publisher review printings can retain an empty finish
  list without inventing a normal/foil variant. Verified printings still require
  registered variants. Two new core tests cover stable regeneration, exclusion
  from automatic authority, invalid variant rejection and protected promotion.
  All 34 core/publisher tests pass; no app build was run for this package-only
  change. Real physical evidence and reviewed UUID allocation remain unfinished
  in the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece collection-policy follow-up (2026-10-04; existing isolated worktree
  at `69c714f`): guarded commits now inspect blank-game history and inventory-only
  ownership, existing stores honor configured policy withdrawal, and backfill
  excludes unsupported rows/history. Local artwork overrides and removal survive
  relaunch without clearing unsupported synced legacy metadata. Simulator checks
  cover 66 distinct passing cases across one checkpoint and targeted follow-ups;
  initial failures were a retained-object rollback assertion and an import fixture
  that needed to enable its isolated container explicitly. Two artwork tests were
  rerun with their correct class selector. Plan links and diff whitespace pass.
  Remaining direct-save audit, physical reconciliation and mixed-client CloudKit
  enforcement stay open in the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece broad market discovery (2026-10-04; existing isolated worktree at
  `69c714f`): inspected and adapted the owner's English catalog kit, retained 90
  paced TCGCSV responses from the Oct. 3 daily build, and generated 7,408 review
  rows across 87 groups. One empty presale inventory remains explicitly incomplete;
  DON!!, unnumbered and metadata-conflict candidates are retained outside exact
  numbered-card authority. Added 31 hashed stress market observations and a
  no-ownership candidate crosswalk (Shanks 7, Nami 10, P-001 Luffy 14 products).
  Private source thumbnails support seven illustration correspondences; Nami's
  market image is a placeholder. Recorded digital/footer discrepancies without
  asserting original physical footer, finish, exact UUIDs or market joins.
  Nine Python tests and 32 core/publisher tests pass; offline replay produces all
  four CSV/JSON outputs byte-identically, with a focused unchanged-mtime follow-up.
  No app rebuild or production enablement. See the [review evidence](OnePieceCatalogCore/ReviewCorpus/english-stress/README.md).

- Lorcana first slice (2026-10-04; existing `one-piece-integration` worktree at
  base `69c714f`, including uncommitted shared infrastructure): recalibrated the
  [implementation plan](docs/plans/lorcana_code_implementation.md) and implemented
  validated local print-family mappings, content-derived generations, conservative
  complete-footer recognition and generic incomplete lookup/recovery. Provider
  set codes remain independent from printed markers, premium numerators and promo
  tokens remain literal evidence, and unknown/cross-game ambiguity cannot borrow
  an exact physical identity. The focused simulator checkpoint passes 44 cases,
  including 13 new Lorcana tests. An initial project-ID collision was corrected
  before the successful checkpoint. Production registration, physical UUID/finish
  evidence, real corpus normalization, pricing and collection writes remain open.
  No full suite or physical-device/provider/CloudKit certification was performed.

- One Piece real source-review checkpoint (2026-10-04; existing isolated worktree
  at `69c714f`): retained exact response bytes for six official/Limitless pages
  externally, with SHA-256/timestamp manifests and 30 normalized observations in
  the [stress-source review inputs](OnePieceCatalogCore/ReviewCorpus/english-stress/README.md).
  Added bounded fail-closed normalization, preserving separate reprint appearances,
  provider aliases and incomplete discovery inventories. Eight parser/CLI tests
  and all 31 core tests pass. Publisher accepts the canonical-only unsigned review
  candidate with zero physical printings/automatic candidates; identical reruns
  preserve normalized outputs. No app build or wider scanner suite repeated.
  Real physical UUID allocation/reconciliation, permitted image evidence, rights,
  signing/delivery and collection sync acceptance remain open.

- One Piece compact picker (2026-10-04; existing isolated worktree at `69c714f`):
  replaced the verbose default with Pokémon/Magic-style header and short option
  buttons, bounded grid for long histories and Details on demand. Recovery uses
  the same concise labels; exact-printing/artwork safeguards remain. One batched
  checkpoint passed 37 cases; the affected label test passed a focused follow-up.
  Rendered header/contrast fixes received build-only verification. Final phone,
  tablet, large-text, footer and missing-artwork captures were inspected; native
  checks reached/selected fixture 61, skipped, and opened Details without choosing.
  These are component-fixture checks, not real catalog or ownership/sync readiness.
  See the [visual checklist](docs/plans/one_piece_printing_choice_visual_checklist.md)
  for evidence and open loaded-artwork/device/VoiceOver/owner acceptance.

- One Piece plan reconciliation and picker direction (2026-10-04; existing
  isolated worktree at `69c714f`, tracked and untracked changes reviewed): plans
  now reflect bounded picker mechanics and recovery validation already present.
  Existing picker checkpoint log records 52 passing selected tests; no tests or
  builds were run in this documentation-only pass. The owner rejected the verbose
  picker and requires the existing Pokémon/Magic header/short option-button
  format, with bounded scrolling for long printing histories. UX acceptance stays
  open. Retain Lorcana-relevant seams and prioritize compact picker plus a small
  real reviewed corpus and remaining write guards over optional extraction.
  Production data/rights, delivery, device/performance and CloudKit gates remain
  open. See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece recovery/identity follow-up (2026-10-04; existing isolated worktree
  at `69c714f`): retry-save after relaunch now revalidates evidence against the
  active catalog and asks for a printing again. One Piece live lookup, choice and
  retry share strict payload validation; incomplete local catalogs retain a
  retryable explanation. A single batched simulator checkpoint passed 138 of
  139 cases; a missing inventory entry in the new later-release fixture was
  corrected and its one-case follow-up passed. Passing evidence now covers all
  139 selected cases (29 One Piece, 94 scanner model, 16 recovery store), not a
  full-suite/device/provider/sync gate. Production support remains disabled.
  See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece plan/code audit (2026-10-04; existing isolated worktree at detached
  `69c714f`, including tracked/untracked implementation): documentation-only
  review confirms the shared identity/runtime/local fixture architecture is on
  track, with production support disabled. Updated the
  [implementation ledger](docs/plans/one_piece_code_implementation.md) with a
  slice status matrix, prioritized picker/write/backfill/recovery/Browse gaps,
  missing real corpus and shared-host publication hazards, and a KISS sequence
  retaining the seams needed for later Lorcana. Reconciled stale no-implementation
  wording in the design/audit. No implementation changes or builds/tests in this
  pass; historical checkpoint counts remain dated evidence.

- One Piece uncataloged-number recognition checkpoint (2026-10-04; isolated
  worktree based on `69c714f`): registry-supported series recognize valid printed
  numbers independently of catalog membership. Missing numbers participate in
  frame ambiguity and remain incomplete/recoverable instead of creating owned
  printings. Unknown series remain excluded. One app build passed all 25 One
  Piece integration tests, including live unresolved retention without ownership.
  Clearer incomplete-catalog messaging, later-catalog recovery and picker/device/
  performance evidence remain open. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece configured bootstrap checkpoint (2026-10-04; isolated worktree
  based on `69c714f`): app registration can use a verified signed seed and
  dedicated configured keys/origin. Disabled mode omits the module;
  validation-only mode hides scan/Browse/write capabilities. Startup refreshes
  registered sources once per coordinator. One app build passed 61 selected
  tests; built plist/resource inspection confirms One Piece remains disabled
  with no endpoint, keys or production seed. Real reviewed data/signing/hosting,
  cold-start performance and independent sync policy remain open. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece publication preparation checkpoint (2026-10-04; isolated worktree
  based on `69c714f`): signing binds reviewed canonical payload hashes to pinned
  public keys and verified revision baselines, with explicit initial bootstrap.
  Publisher sign/verify produces identity/change manifests and protects inputs
  and existing artifacts. Optional workflow signing prepares artifacts without
  deploying; production configuration remains disabled and unprovisioned.
  The package checkpoint passed 29 cases; the initially failing CLI case passed
  after focused discovery/write/idempotency corrections, giving passing evidence
  for all 30 cases. Workflow YAML/shell, ledger links and whitespace checks pass.
  Real reviewed data/keys/rights, hosting publication, bootstrap and sync gates
  remain open. See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece signed update transport checkpoint (2026-10-04; isolated worktree
  based on `69c714f`): generic bounded HTTP envelope transport supports conditional
  fetch, cancellation, redirect refusal and transient retries. One Piece refresh
  coalesces callers, validates or durably activates signed candidates, retains
  last-known-good data on rejection and clears rejected conditional validators.
  Disabled rollout makes no request. One app build passed 43 selected tests.
  Production URL/keys/seed/publication, bootstrap scheduling, legacy transport
  extraction and provider/device/sync gates remain open. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece shared-screen runtime checkpoint (2026-10-04; isolated worktree
  based on `69c714f`): Collection and Settings now receive the app runtime and
  construct their normalizers from its adapters/capabilities/activation sources.
  Settings resolves current import adapters before acquiring the exclusive
  ownership lock and passes them into the isolated CSV actor. One app build
  passed 70 selected tests, including a signed revision activation followed by
  importing and enriching a newly introduced exact printing UUID. No rendered
  UI/device/provider evidence is claimed. Legacy adapter extraction, remaining
  mutation/import policies, production data/update publication and sync gates
  remain open. See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece collection transaction guard checkpoint (2026-10-04; isolated
  worktree based on `69c714f`): container-scoped game write policy now reaches
  scanner writers and explicitly configured CSV transactions. Common commit
  guards cover saved/staged ownership and history changes; unsupported rows
  reject acquisition, quantity/removal/undo/restore/correction/bulk deletion.
  Quantity repair uses the guarded commit and history backfill skips unsupported
  rows. One build passed 63 selected tests, including four new guard cases;
  56 existing ownership/history and graded/sealed tests passed without rebuilding.
  Shared-screen runtime propagation, remaining metadata/ledger-only policies,
  production data and mixed-client sync gates remain open. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece exact import/normalization milestone (2026-10-03; isolated worktree
  based on `69c714f`): registered game import adapters and runtime factories;
  CSV row validation/headless import preserve exact UUID/finish/ownership keys.
  One Piece accepts verified raw printing identities, with specific failures
  for unsupported finishes and conflicting evidence; no number/name inference
  allocates a printing. Normalization keys include game, item kind and exact
  attached ID; unsupported/gated rows receive no metadata/watermark writes.
  Unknown non-Pokémon first-edition CSV finishes retain their own identity.
  The batched app checkpoint passed 75 tests; the focused identity follow-up
  passed 21. Project parsing, ledger links and whitespace checks pass. Runtime
  propagation into shared screens, complete mutation guards, legacy adapter
  extraction, alias/ambiguous/manual and graded/sealed import policies remain
  open. App defaults still omit One Piece; production data/publication, rights,
  mixed-client sync, rendered/device/performance and release gates remain open.
  See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece local Browse milestone (2026-10-03; isolated worktree based on
  `69c714f`): added game-owned Browse adapters/runtime dispatch, verified English
  product/card projections, local search/details and generation-bound pagination.
  Product appearances share one physical UUID; exact ownership and physical
  completion cannot borrow another printing's matching number/set label.
  Runtime catalog updates invalidate old details/summaries. Browse enumeration
  uses injected game capabilities; One Piece requests no sealed provider setup
  and its raw/graded additions remain gated. The batched app checkpoint passed
  75 tests; 38 affected legacy ownership/completion tests passed without rebuilding;
  one focused capability-state follow-up passed. Project parsing, ledger links
  and whitespace checks pass. Import/export/normalization, complete mutation
  guards, production data/publication, rendered UI/performance and sync/device
  gates remain open. App defaults still omit One Piece. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece signed storage/live activation milestone (2026-10-03; isolated
  worktree based on `69c714f`): extracted shared verified current/previous
  storage while retaining Pokémon/Magic contracts and revision policies; added
  bounded One Piece signed slots, durable transition validation and activation.
  Generic runtime activation now updates scanner/catalog/variant snapshots and
  recovery. Explicit retry revalidates printed evidence against the new generation;
  saved choices and old lookup completions cannot silently cross generations.
  Initial loads share one task and slow subscribers retain only the newest event.
  The batched app checkpoint passed 57 selected cases; the follow-up passed nine
  targeted concurrency, stale-choice and legacy recovery cases. Remote updates,
  production seed/data/publication, Browse/import, complete mutation guards and
  mixed-client sync/device gates remain open. One Piece remains disabled in app
  bootstrap with pricing and shared-collection writes off. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece local scanner milestone (2026-10-03; isolated worktree based on
  `69c714f`): added pinned-key signed-release verification, an immutable indexed
  One Piece registry, registry-derived numbered recognition, game-owned catalog
  and variant adapters, and runtime recognizer installation between frames.
  Number recognition leaves language unconfirmed; English physical choices are
  explicit, and incomplete/conflicted scope cannot manufacture automatic
  uniqueness. The scanner commit boundary now checks collection-write capability;
  One Piece remains scan-only with pricing and shared-collection writes off.
  Focused app build/tests passed all 222 cases. Synthetic signed fixtures
  exercised recognition, printing/finish ordering, separate physical copies in
  an in-memory collection, stale choices and write-gate refusal. Package tests
  passed all 27 cases including signature failure checks. Project parsing,
  ledger links and whitespace checks pass. Production seed/data, current/previous
  storage, activation/recovery, full mutation guards and sync/device gates remain
  open. See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece catalog-core milestone (2026-10-03; isolated worktree based on
  `69c714f`): added OnePieceCatalogCore contracts, durable-registry builder,
  reconciliation/index validator, protected change classification, market quote
  invalidations, normalized provider captures and a local unsigned publisher.
  Synthetic stress cases preserve every printing, identical-art reprints,
  product appearances, reviewed alias/supersession/split/merge history and exact
  SKU qualifiers; they do not claim vendor counts or production completeness.
  The final batched package checkpoint passed all 25 tests, including publisher
  baseline/input/symlink protection. Project parsing, ledger links and whitespace
  checks pass. No app build was run for this package-only checkpoint. Real
  ingestion/data review, signed activation, One Piece runtime/OCR and sync gates
  remain open. See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece printing-picker/recovery milestone (2026-10-03; isolated worktree
  based on `69c714f`): generic catalog choices now open a game-neutral picker;
  selected printings proceed to finish resolution with the original catalog
  timestamp. Dismissed generic encounters retain separate recovery rows and
  generation-bound candidate lists. Reload keeps absent game modules read-only;
  supported recovery selections revalidate catalog membership and identity.
  Scanner/compatibility checkpoint passed 116 tests; the batched recovery
  checkpoint passed 19 tests. Full D/E migration, bounded live picker layout,
  production One Piece catalog/OCR, and sync gates remain open. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece execution-priority clarification (2026-10-03): the owner plans
  Lorcana next, so retain shared identity, recognition, printing-choice/recovery
  and pricing-capability boundaries. Prioritize a complete One Piece local
  scan-to-collection/relaunch flow over finishing all legacy adapter migration
  or shared transport extraction first. Lorcana implementation is not added to
  this goal; the full One Piece checklist and production gates remain intact.
  This is a sequencing decision, not additional implementation or test evidence.
  See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece generic resolved-card/catalog foundation (2026-10-03; isolated
  worktree based on `69c714f`): ResolvedCatalogCard replaces the closed downstream
  card enum, with a source alias and legacy provider projection preserving
  existing keys, metadata, treatment and pricing behavior. Generic printing
  keys remain stable across variant-count changes. Runtime catalog adapters
  expose resolved/printing-choice/incomplete outcomes, retain provenance and
  payload timestamps, validate generation and candidate membership, and keep
  different copies' printing selections independent. Expanded simulator
  regression passed 333 cases; final scanner/variant/pricing/fallback regression
  passed all 248 cases. Project parsing, ledger links and diff whitespace checks
  pass. Scanner choice/recovery UI and existing catalog providers still need
  migration; no One Piece production or sync/provider gate enabled. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece pricing adapter extraction (2026-10-03; isolated worktree based on
  `69c714f`): Pokémon/Magic module adapters now own exact-provider refresh and
  Pokémon bulk fallback. Runtime injection routes scanner Price Check through
  the generic pricing service; absent capability/adapter stops foreground
  fallback with a distinct unsupported-game state. Stored-card fallback and
  background/camera graded paths check capabilities before provider work.
  Expanded simulator regression passed 286 cases; the final slab capability
  change passed a focused 45-case rerun. Tests cover exact printing/variant
  forwarding, missing adapters, zero bulk/vendor requests and no synthetic
  price/product observations for unsupported games. Project parsing, ledger
  links and diff whitespace checks pass. The architecture gate still rejects
  catalog/Browse switches; background provider dispatch, generic resolved cards,
  and the remaining full-plan slices are unfinished. No One Piece production,
  provider, device or CloudKit gate enabled. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece runtime/variant foundation (2026-10-03; isolated worktree based on
  `69c714f`): app bootstrap and ContentView now use the registered runtime
  container, retaining existing coordinator behavior through an explicit legacy
  bridge. Game-owned policies supply variants and generic VariantLock options;
  scanner menus and lock validation use the injected registry. Final simulator
  runs passed 136 runtime/scanner/variant cases, all 166 Browse cases across four
  classes, and two screen-construction cases. Added the strict game-boundary
  audit: shell syntax passes, but existing catalog/Browse/pricing switches still
  fail its architecture gate pending adapter extraction. Full scope remains
  active; no One Piece production support, device/provider or sync gate enabled.
  See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece recognition adapter foundation (2026-10-03; isolated worktree
  based on `69c714f`): primary recognition dispatches through registered adapters
  with explicit same-game/cross-game ambiguity and soft fallback rejection.
  Magic spatial rejection moved behind its adapter. Added semantic catalog
  generation to identifiers/snapshots; confirmation cannot merge generations,
  while suppression remains stable across activation. Focused simulator runs
  passed 99 recognition/historical cases and 107 parser/game/recovery cases.
  App bootstrap/runtime extraction and historical fallback context migration
  remain unfinished; One Piece catalog/support remains disabled.
  See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece generic identifier/recovery foundation (2026-10-03; isolated
  worktree based on `69c714f`): replaced the closed scanner identity with generic
  canonical fields and separate suppression identity, retaining a typed
  Pokémon/Magic migration bridge. Added versioned recovery snapshots, legacy
  decoding, read-only future-game/version handling, original unknown-field
  retention, and malformed-neighbor isolation. App build passed; 120 unique
  focused simulator cases passed across final per-suite runs. One new test
  initially expected an empty plan instead of the existing `noCards` rejection;
  corrected it and reran all 25 game/recovery cases successfully. Full runtime,
  recognition, printing, catalog, provider, and rollout work remains incomplete.
  See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- One Piece implementation foundation (2026-10-03; isolated worktree based on
  `69c714f`): started open game identities, capability enumeration, explicit-game
  CSV preservation/write refusal, and unsupported JustTCG mapping guards. Eight
  isolated Swift identity/capability checks passed. Registered app regressions
  have not run; simulator compilation still fails at unknown-game unresolved
  rehydration pending the generic identifier/recovery slice. Full implementation
  remains in progress. No CloudKit, provider, device, or release readiness claim.
  See the [implementation ledger](docs/plans/one_piece_code_implementation.md).

- Uncommitted-change review follow-up (2026-10-03; working tree against
  `dd2a1e3`): tightened edition quote matching by size/language/stamp and physical
  finish; validated catalog recovery finishes, retained raw vintage edition
  choice, and preserved validated slab edition evidence. Added five regression
  cases using existing pricing/resolution paths. Corrected offline support copy
  and historical F2 status wording. All 418 affected simulator cases passed
  across the final per-suite runs, and the Pokémon package passed 74/74. Two
  initial new-fixture decoding failures were corrected before the pricing rerun.
  Relative links and `git diff --check` passed. Artifacts are on the external
  SSD; no new full-suite, device, provider, or release acceptance is claimed.
  See the [review evidence](docs/plans/october-production-refinement-review-plan.md).

- Privacy/support page review (2026-10-03; working tree at `dd2a1e3`): found
  existing Markdown drafts and in-app link surfaces. Updated the drafts to
  Scanstash and the owner-confirmed Info@scan-stash.com contact, corrected partial
  collection deletion, and added photo/permission, provider/authentication,
  support-data, export, and privacy-request disclosures. Added
  [publication checks](docs/legal/README.md) against Apple's current 5.1.1 and
  Support URL requirements. Documentation only; operator details, routine support
  retention, provider safeguards, live hosting, and empty Release URL settings
  remain open. No deployment or App Review approval is claimed.

- Production refinement slice A / F1 (2026-10-03; uncommitted working tree on
  `fix/october-review-boundaries` at `dd2a1e3`): both pricing paths now apply the
  same persisted fifteen-minute cooldown to headerless transient/unrecognized
  429s, honor numeric/date retry headers, and preserve next-day rechecks for
  explicit quota errors. Request ceilings and interactive reserves remain;
  duplicate parser/reset helpers were removed. Six new mocked-response cases
  cover both paths, persistence, cross-lane blocking, and expiry. The complete
  JustTCG contract and product fallback classes passed 121/121 on a disposable
  iPhone 17 Pro / iOS 26.5 simulator with normal signing; existing simulator data
  was preserved. Build artifacts, log, and result bundle use the external SSD.
  Monthly-period accounting and other slices remain open; no full-suite,
  physical-device, live-provider, or release acceptance is claimed. See the
  [production refinement review plan](docs/plans/october-production-refinement-review-plan.md).

- Production refinement review documented (2026-10-02;
  `fix/october-review-boundaries` at `73898e8`): recorded the repository-wide
  source review's ten additional findings, minimum remedies, confidence/risk/
  complexity, acceptance cases, and independent implementation slices in the
  [production refinement review plan](docs/plans/october-production-refinement-review-plan.md).
  Linked the plan from the documentation map and reconciled prior authority
  boundaries in the documentation audit. Existing uncommitted centering/code/
  test/script changes were preserved; overlapping export work needs revalidation.
  This is documentation only, not implementation or fresh app/runtime evidence.

- Browse supplemental quote retention (2026-10-02; uncommitted working tree on
  `fix/october-review-boundaries` at `55b2d40`): failed supplemental refresh now
  preserves cached Pokémon prices and their provenance. The regression covers
  fresh and expired details plus replacement by a successful missing quote.
  Focused simulator pricing/Browse tests pass 30 cases, and the existing shared
  detail waiter cancellation case passes separately. Build caches, results, and
  command logs are on the external SSD; full-suite and device/provider gates
  remain unchanged. See the [refinement implementation plan](docs/plans/october-refinement-implementation-plan.md).

- October refinement review and plan (2026-10-02; `fix/october-review-boundaries`
  at `55b2d40`): validated the ten supplied follow-up findings against current
  source, tests, and configuration; documented minimal slices, regression cases,
  centering test/confirmation-contract reconciliation, owner-controlled URL
  dependency, and measurement-only targets. No application code changed and no
  new build, test suite, simulator/device capture, provider, or Photos check ran.
  Prior centering failures remain historical evidence, not a current rerun.
  See the [refinement implementation plan](docs/plans/october-refinement-implementation-plan.md).

- October review boundary fixes (2026-10-01–02; `fix/october-review-boundaries`,
  `cdd60e1` → `248a61d`): committed slices 1–10 separately. Checked grade
  conversion, export-container ownership, unrestricted Needs attention
  retention, certless Pokémon graded print-run identity including CSV and
  price preflight, interrupted recognition and duplicate-prompt recovery,
  Browse filter retention, stable collection destinations, catalog activation
  retries, artwork failure/cache behavior, and essential Dynamic Type text.
  Inventory ledger, serialized fresh-context writes, conservative matching,
  and explicit ownership confirmation remain in place. Focused simulator
  selections passed 14, 17, 40, and 124 tests; the final build-for-testing passed.
  The full suite after slice 4 executed 1,732 tests with 7 skipped and 25
  assertion failures across 10 centering cases. The required full follow-up
  after slice 5 executed 1,743 tests with 7 skipped and 25 failures across the
  same 10 centering cases; no other test cases failed. Scoped default and
  largest-text screenshots were inspected; existing wider contrast/toolbar
  risks and remaining manual share/save acceptance are recorded. The export
  interaction check reached the photo picker with synthetic fixtures, then
  native UI control was blocked by the locked Mac. Build and
  result artifacts use the external drive; an isolated task simulator preserves
  existing simulator data. No physical device was connected, so slice 11 and
  its conditional slice 12 remain pending, without performance or release claims.
  No push or PR. See the
  [October review ledger](docs/audits/october-review-remediation.md).

- Two-set TCGCSV pricing fallback (2026-09-30; working tree based on `a707356`):
  added reviewed exact TCGplayer product mappings for all 158 `30th` and 30
  `30th-c` cards and one shared device-local daily feed client. Browse sorting
  and card details, scanner background quotes, Price Check, and collection
  refresh now use the exact Holofoil quote when existing USD evidence is absent,
  independently of JustTCG credentials/settings or legacy secondary-set matching.
  Product ID, group, name, printed number, and finish are validated; unrelated
  products and other finishes cannot supply a price. Daily downloads coalesce,
  persist atomically, preserve original retrieval time for unchanged exports,
  and back off after failures. Export timestamps are not market-price timestamps.
  Reviewed finish metadata corrects upstream generated Normal flags, including
  old Browse slots. Automatically assigned collection finishes can be corrected
  and priced in one refresh with existing ledger/ownership safeguards; explicit
  user choices remain protected. Recent legacy misses cannot suppress trying
  the new source after upgrade. Registered the new service/mapping/test files
  and recorded JSON fixture in their Xcode targets. The final normally signed
  iPhone 17 Pro / iOS 26.5 focused selection passed 322/322 (21 new TCGCSV tests);
  result bundle: `/private/tmp/cardscanner-tcgcsv-verified.xcresult`. The unchanged
  production feed client, exercised on macOS with minimal value-type adapters,
  validated all 188 quotes against live build `2026-09-30T20:05:12+0000`.
  No external SSD was available, so generated build data used `/private/tmp`.
  No full suite, physical-device run, catalog signing, deployment, commit, or
  push was performed. See the
  [current pricing contract](docs/plans/browse_pricing_coverage_plan.md).

- Classic Collection authority review corrections (2026-09-30; working tree
  based on `7db2e18`, reviewing `82d0611`): added the missing bundled main-set
  `30th` / `30C` / 128 scanner definition, tested all 30 bundled membership
  rows against production publisher input, used parent `30C` display metadata
  for offline and live membership results, and narrowed stale-cache eviction
  to one key with a same-set persistence regression. Historical identifiers
  already have no persistent key in this checkout, so the stale-cache branch
  is defensive. All 30 numbers agree with rendered TCGplayer listings and all
  provider IDs/canonical names agree with TCGdex; the evidence explains LEGEND
  and the provider's `Palkia` name versus marketplace `Palkia LV.X`. A publisher
  test confirms explicit revision 11 replacement corrects revision 10 while
  omitted membership preserves authority. The focused iPhone 17 Pro / iOS 26.5
  simulator run passed 50/50; focused publisher tests passed 3/3. With no
  external SSD mounted, generated build data used `/private/tmp`; result bundle:
  `/private/tmp/cardscanner-review-20260930/catalog-verified.xcresult`.
  First-launch Classic resolution remains unavailable offline until its
  checklist downloads; the new bundled-snapshot test verifies fail-closed
  behavior. No physical-card inspection, signing, deployment, archive, or full
  suite was performed. See the
  [membership evidence and correction boundary](publisher/classic-collection-evidence.md).

- Pokémon USD price gap validation (2026-09-26; `claude/pokemon-price-feed-gaps-kpxv5w`
  after `23566a0`): source-data audit only, no pricing code changed. TCGdex
  `cards-database@a9bf1ef` omits the set-level TCGplayer group for `30th` and
  `30th-c`, so its server never prices either set. Its list and GraphQL
  endpoints expose no bulk pricing (Phase 6.0 outcome B). Five bundled
  checklist slots are phantom: Perfect Order 019/024/028/050 Normal and Chaos
  Rising 122 Holo. Live price hosts were unreachable from the audit
  environment, so live counts remain open. Proposal:
  [`Pokémon USD price gap plan`](docs/plans/pokemon_usd_price_gap_plan.md).

- Scanner recognition remediation review corrections (2026-09-25; working tree
  based on `main@6747859f5e8c`): fixed the async candidate-list writeback by
  looking rows up again by ID, kept Needs attention rows until a successful
  commit or a verified existing collection entry, and carried slab identity
  through candidate choice. Exact chosen Pokémon printings now resolve from the
  offline checklist before broad historical matching. Cleanup is conservative
  for shared denominators and ignores candidate suggestions; historical rows
  are scoped across sessions, while a list-originated retry updates its source
  row by ID across that boundary. Persistence preserves records that an early
  registry cannot yet rehydrate, deduplicates row IDs, waits for ordered saves
  before catalog reloads, and retains Magic language. Retry-save checks the
  exact collection entry before routing, and Price Check/retry messages now
  reflect what actually happened. Same-number historical title evidence starts
  fresh after its TTL to prevent OCR from carrying over to a second card. The
  app-scoped Browse catalog is passed into Needs attention search, and Magic
  no-confirmed-match rows can retry lookup. The focused iPhone 17 Pro / iOS 26.5
  Simulator selection passed 229/229 tests with 0 skipped, including scanner,
  parser/latch, historical catalog, Pokémon catalog, retry-bound, and unresolved
  store coverage. Result bundle: `ReviewFixes-final-r3-2026-09-25.xcresult`
  under the external SSD's
  `CardScannerBuild/ScannerRecognitionReview-2026-09-25/Results/` folder. The
  full non-centering suite was not rerun for this follow-up; its 1,561 pass / 7
  skipped result is from the preceding source-review snapshot. Physical
  Ascended Heroes recognition, failure/relaunch actions, and the Instruments
  comparison remain open; simulator evidence does not establish device
  readiness. The plan records the review decisions in
  [`scanner recognition remediation`](docs/plans/scanner-recognition-remediation.md).

- Scanner recognition remediation review follow-up (2026-09-25; working tree
  based on `main@a55f4df83e5cab`): completed a source-to-plan audit and fixed
  several correctness gaps. Denominator ownership now includes active registry
  official counts as well as checklist overrides. Same-key unresolved rows keep
  unioned evidence and candidates while updating to the latest failure reason;
  merging a direct set-code read keeps inferred-name validation disabled, and
  only rows first created in the current session count in its summary. The
  focused iPhone 17 Pro / iOS 26.5 simulator selection passed 227/227 tests;
  the full non-centering suite passed 1,561 tests with 7 skipped and 0 failures.
  Result bundles are `Focused-final-2026-09-25.xcresult` and
  `Full-noncentering-2026-09-25.xcresult` under the external SSD's
  `CardScannerBuild/ScannerRecognitionReview-2026-09-25/Results/` folder.
  Physical ASC-stack recognition, forced-failure/relaunch actions, and the
  Instruments comparison remain open; these simulator results do not establish
  device readiness. The current merge and inference behavior is described in
  [`scanner recognition remediation`](docs/plans/scanner-recognition-remediation.md).

- Scanner recognition and Needs attention remediation (2026-09-24; working tree
  based on `main@a55f4df83e5c`): implemented denominator-owned modern Pokémon
  set inference with a unique fuzzy title agreement gate, Pokémon footer-code
  spacing support, historical OCR matching and evidence merging, scoped latch
  retries, and post-commit label OCR. Collection failures now file immediately
  to the capped local unresolved-scan store, survive Scan-tab departures and
  relaunch, expose candidate/retry/save/search/dismiss actions, and clear when a
  matching card is resolved or committed. The record also preserves graded
  label identity evidence so a relaunch cannot downgrade a slab retry into a
  raw-card add. Collection lock-wait signposts and 25-patch writer batches are
  included. Focused iPhone 17 Pro / iOS 26.5 simulator suites pass 225/225; the
  full non-centering suite passes 1,559 tests with 7 skipped and 0 failures.
  The injected unresolved-store suite passes 5/5, including corrupt-file,
  50-row-cap, unknown-set read-only, and slab-evidence round trips. Result
  bundles are `Test-TradingCardScanner-2026.09.24_22-27-41--0600.xcresult`
  (focused) and `Test-TradingCardScanner-2026.09.24_22-28-18--0600.xcresult`
  (full non-centering), under the external SSD result folder.
  The plan's “9 known pre-existing failures” referred to the superseded first
  2026-09-23 snapshot; the later same-day baseline at the top of this file had
  0 failures, and the current rerun also has 0. Result bundles are under the
  external SSD's `CardScannerBuild/ScannerRecognitionDerivedData/Logs/Test/`
  folder. The physical ASC stack, forced-failure/relaunch flows, and Instruments
  comparisons remain open; simulator evidence is not device readiness. Details
  are in [`scanner recognition remediation`](docs/plans/scanner-recognition-remediation.md).

- Systems-review pass-2 follow-up (2026-09-23; working tree based on
  `main@c1837b2`): fixed the refresh/migration-gate deadlock, made refresh
  suspension clear to idle when no work remains, prevented a cancelled
  background caller from starting a refresh after shared migration completes,
  resumed CSV imports by deterministic ledger operation ID after rows are
  rekeyed, preserved all-again CSV salts across interruption, and kept graded
  price identity promotion canonical across repeated passes. Added tap guards
  for graded/sealed adds, limited identity pauses to actual promotions,
  required a saved quantity before detail edits, and moved launch history
  backfill waits off the main thread. Native-currency evidence remains visible
  while being excluded from USD valuation and sorting. Updated the stale slab,
  currency, chart-envelope, and storage-copy assertions. Final non-centering
  iPhone 17 Pro / iOS 26.5 simulator run: 1,510 tests executed, 7 skipped, 0
  failures. The separate Debug simulator build succeeded. Centering tests were
  excluded. Physical-device/background expiration, large-fixture signposts,
  and the manual flows in [`RF-12`](docs/plans/release_followups.md#rf-12--collection-write-refresh-and-lifecycle-acceptance)
  remain open.

- Historical first-pass checkpoint (2026-09-23; superseded by the follow-up
  evidence above): Systems-review pass-2 remediation (working tree based on
  `main@c1837b2`): implemented the storage retry marker, monotonic price
  freshness, Magic migration trigger, USD-only portfolio valuation, server
  clock cutoff, and unproven-readiness local preflight; added the fresh-context
  `CollectionWriteSerializer`, guarded refresh-row patches and resumable pass
  suspension, resumable/idempotent CSV import, foreground/background refresh
  ownership, relevant-save filtering, and per-context artwork cleanup with a
  launch orphan sweep. Added concurrency, lifecycle, structural-refresh, CSV,
  detail-deletion, and artwork sweep coverage, plus the one-shot Debug
  first-container-failure launch argument. The non-centering iPhone 17 Pro /
  iOS 26.5 simulator run executed 1,520 tests: 1,504 passed, 9 failed, and 7
  skipped. Those same nine failures occurred in the Phase 0 baseline (1,444
  passed, 9 failed, 7 skipped); no new failure remained after updating the
  Magic migration test to re-fetch through a fresh context. The unchanged
  failures are `ScannerViewModelTests.testCertificateReadAfterCertlessSlabCommitRefinesTheSameCollectionEntry`,
  `PrivacyAndSupportSurfaceTests.testCollectionStorageStatusDistinguishesTransientLocalFallback`,
  `CardLatchTests.testDifferentConfirmedCertificateOnSameFooterCanRelatchQuickCopySwap`,
  `PortfolioReconciliationTests.testFastAndAuthoritativeValuationAgreeAcrossCurrencyAndInvalidationTransitions`,
  `CardLatchTests.testHeldSlabIgnoresGradeFlickerAndEnrichesCertificateWithChangedCardText`,
  `PriceHistoryChartModelTests.testNearFlatExpensiveHistoryUsesMinimumVisualEnvelope`,
  `OpusImplementationPlanTests.testREQ005NonUSDTransitionDepricesCurrentAndReplaySymmetrically`,
  `OpusImplementationPlanTests.testREQ006NonUSDLocalPriceRecordIsCheckingButStillVisible`,
  and `OpusImplementationPlanTests.testRM006NonUSDTransitionAcrossDayBoundaryKeepsCurrentAndReplayAligned`.
  The targeted
  storage suites passed 56 tests with 1 skipped. The Debug simulator build
  succeeded, and the first-open injection reached Retry then opened the
  existing collection. No centering tests ran. OS background expiration,
  device timing, large-fixture signpost comparison, and the remaining manual
  flows remain open in [`RF-12`](docs/plans/release_followups.md#rf-12--collection-write-refresh-and-lifecycle-acceptance).

- Raw / Slab scanner review follow-up (2026-09-23; working tree based on
  `main@30bd84e`): fixed held-slab duplicate saves by accepting only same-grade
  certificate refinement or a distinct confirmed certificate for a copy swap,
  and rekeyed the latch when cert evidence arrives. Slab label OCR now requires
  a matching footer and runs at most every 0.5 s before confirmation and every
  2.0 s afterward; one footer miss ages the 2-of-4 commit window, and a single
  footer-key misread preserves label progress. Raw post-commit reads require
  the saved footer identity. Restored the missing-row graded-price fallback,
  FIFO evidence eviction, no-key guidance, and wider footer ROI. Simulator
  `build-for-testing` succeeded; 11 selected non-centering regression tests
  passed on iPhone 17 Pro / iOS 26.5. No centering tests ran, and the earlier
  full-suite failures were not rerun.

- Explicit Raw / Slab scanning mode implementation (2026-09-23; working tree
  based on `main@30bd84e`): added the session-only mode picker, separate raw
  and slab recognition paths, slab-gated commits, post-save raw-to-graded
  conversion, and asynchronous graded price binding. The focused iPhone 17 Pro
  / iOS 26.5 Simulator selection passed 166 tests with 0 failures. The broader
  selection excluded all seven centering-specific test classes at the user's
  request and executed 1,445 tests: 1,427 passed, 7 skipped, and 11 failed;
  the failure names are recorded in
  [`explicit-raw-slab-scanning-mode.md`](docs/plans/explicit-raw-slab-scanning-mode.md).
  Generic iOS build and simulator build/run succeeded. The menu and Slabs pill
  were visually confirmed; the simulator back camera is unavailable, so live
  framing and recognition remain device checks.

- Explicit Raw / Slab scanning mode plan (2026-09-23): added
  [`docs/plans/explicit-raw-slab-scanning-mode.md`](docs/plans/explicit-raw-slab-scanning-mode.md)
  word for word as provided. Updated the documentation map and audit to identify
  it as the current proposed scanner architecture, and marked the archived
  scanner workflow review's conflicting slab auto-detection and blocking-price
  recommendations as superseded. Documentation only; no implementation or
  verification claims were added.

App-review follow-up fixes (2026-09-22): Settings opened from Scan now releases
the scanner's session-wide bulk interval and reacquires it after dismissal;
the sheet cannot close through Done or a swipe while import/delete owns the
exclusive token. Fallback eligibility is independent from price-observation
storage: identity-confirmed cards with no catalog quote can reach JustTCG while
`.unavailable(nil)` is still never persisted as an observation. A pending
forced retry survives same-collection coalescing, re-fingerprints after the
active pass, and clears if fallback is disabled. Deletion copy now states that
removal activity, price records, and Value History stay on-device. The focused
iPhone 17 Pro / iOS 26.5 Simulator selection passed 4/4 tests; same-collection
live-toggle timing and device behavior remain unverified.

App-review remediation worktree (2026-09-22): implemented session proof
retention across automatic, Add Another, held-repeat, and undo flows; kept
unqueried prices out of persistence while making fallback eligibility explicit
for identified catalog cards; bounded unpriced, missing-artwork, and
no-supported-provider automatic retries; made exact-row
catalog enrichment fill-only while retaining canonical normalization for
synthetic CSV rows; skipped CloudKit account probes while restoration readiness
is unproven and reused the matching active local container; enabled locked
background access to small metadata files with a privacy-policy disclosure;
delivered store notifications on the main run loop; and moved collection
deletion to a model actor with mutually exclusive import/delete coordination.
The affected iPhone 17 Pro iOS 26.5 simulator selection passed 99 tests with 1
data-protection-attribute test skipped because Simulator exposes no such
metadata. The separate delete-actor integration test passed 1/1. A wider
intermediate normalization run exposed and led to a fix for CSV set-code
canonicalization; that broader run also reported a Cardmarket test expectation
that conflicts with the current `CardPricing` implementation. The full suite, locked-device behavior,
physical scanner stack, actual privacy/support URLs, archive/TestFlight,
provider behavior, and release status remain open. See
[`app_review_fix_plan.md`](app_review_fix_plan.md) and
[`docs/plans/documentation_audit.md`](docs/plans/documentation_audit.md).

Browse pricing coverage Stage 4A (2026-09-22): implemented the revised
`browse_pricing_coverage_plan.md` Stage 4A slice. Browse now has a separate
device-local, per-set `BrowsePriceHistoryStore` under Application Support with
atomic writes, corrupt-file isolation, excluded-backup storage, 90-day
provider-day retention, versioned finish descriptors, restricted USD market
sources, and UTC/provider timestamp normalization. Existing Pokémon bulk and
TCGdex normalized price paths feed history without changing current-price
behavior; Magic uses a 24-hour Scryfall bulk-dataset stamp and labels that day
as approximate. Added the Browse detail chart with independent gap segments,
history diagnostics, migration coverage, and 104 focused history/Browse/pricing
tests passing on the iPhone 17 Pro iOS 26.5 simulator. The full external-SSD
baseline after the stale test compile repair was 1,442 passed, 18 failed, and 6
skipped; remaining failures are pre-existing centering, fixture, Keychain
environment, and legacy pricing-expectation failures. Phase 6.0 remains
unresolved because the current TCGdex service has no supported set-level
pricing response; pokemontcg.io remains authoritative. Stage 4B remains
disabled, and no provider, device, CloudKit, or release-readiness claim is
made.

Browse Pokémon pricing join/fallback hardening (2026-09-22): implemented the
attached follow-up plan. Bulk set requests now resolve TCGdex ids through the
existing conservative secondary-set matcher, cache the mapping, and decline
ambiguous/unresolved joins. Bulk card keys are canonicalized as
`<tcgdexSetID>|<localNumber>` so unpadded pokemontcg.io payloads join padded
TCGdex summaries. Pokémon fallback work is one card per six-wide worker slot
with incremental progress; the browse banner now separates unresolved cards
with Retry from resolved cards with no USD quote. Bulk requests use the
existing transient retry budget and have injectable recorded-response seams.
The app target builds cleanly with `CODE_SIGNING_ALLOWED=NO`. The test target
remains blocked before execution by the pre-existing missing
`CardCenteringMeasurement.confirmManualPlacement()` references in
`CenteringExportTests.swift:941` and `OpusImplementationPlanTests.swift:2434,
2506`; no provider, device, CloudKit, or release-readiness claim is made.

Browse pricing coverage stages 1–3 (2026-09-22): completed the USD-only
catalog rule and Settings coverage-gap diagnostics, persisted Magic page price
maps, added cached per-set Pokémon USD bulk pricing with exact-finish mapping
and per-card fallback, removed the 400-key prefetch cap, and made Browse price
loads queueable/retryable with a terminal “no USD price” state. Added focused
regression coverage for cache persistence, finish isolation, and one bulk
request per set. The app target builds cleanly; the test target remains blocked
by the pre-existing `CenteringExportTests.swift:941` reference to the missing
`CardCenteringMeasurement.confirmManualPlacement()` API. Stage 4 remains behind
the written redistribution-licensing gate; Stage 5 history remains pending.

Automatic set artwork on new-set release (2026-09-21): implemented the
zero-official-count browse-only admission path, 448 KiB publisher payload guard,
status/MIME/body artwork probe, gated derived-parent artwork, optional
pokemontcg.io/Scrydex set and card-art enrichment with whole-directory
fail-closed matching, signed descriptor card-art fallbacks, and app preference
for published fallbacks while preserving the snapshot fallback. PokemonCatalogCore
passes 54/54 tests and the fixed-timestamp offline publisher validation is
repeatable. A clean iOS test build is currently blocked by an unrelated existing
centering test/source mismatch (`confirmManualPlacement` is referenced by a test
but absent from the current `CardCenteringMeasurement` source); the app source
build itself completed successfully. No physical-device, provider, or release
readiness claim is made.

Centering remediation checkpoint (2026-09-20, current working tree): followed the required
order without changing contract thresholds. Formalized the ten-image `HOLDOUT-INTERIM` split
with a machine-readable `holdoutFreeze` block, kept its final REQ-040 gate open, and redirected
centering diagnostic writers to simulator temporary storage (or the explicit
`CENTERING_DIAGNOSTIC_OUTPUT_ROOT`) instead of tracked review paths. Implemented the registered
Pokémon/Magic back-template branch using observed border registration, then the separate
front-bottom art-window candidate generator with role-tagged alternatives and deferred joint
selection. Verification passed 4/4 focused manifest/source/semantic/outer checks and 1/1 REQ-042
ledger diagnostic; the temporary ledger measured 34/40 outer and 34/36 gradeable inner edges,
with remaining misses at IMG_0352 left and IMG_0780 right. All five development backs selected
the registered branch and IMG_0782 remained `none`/declined. The public L1 accuracy test still
failed with 53 assertions, so accuracy, metamorphic invariants, latency, final holdout
generalisation, joint selection, and physical-device gates remain open. The redirected REQ-041
profile passed 1/1 over 20 analyses with 2.7409/3.2918 s median/max wall time; the 0.80/1.50 s
budget remains unmet. No tolerance was loosened.

Centering remediation follow-up (2026-09-21): gated the discarded front-bottom candidate
generator call to DEBUG, then ran a same-session ten-fixture A/B on the pinned iPhone 17 Pro /
iOS 26.5 simulator. Without/with generator inner-generation medians were 0.7869/1.0085 s and
wall medians were 2.5304/2.7284 s; Release no longer executes that observational work, but the
0.80/1.50 s contract remains open. Added diagnostic-only identity telemetry and scored the five
development fronts: the maximum winning family score was 0.5500 versus the unchanged 0.72 gate,
and no front passed the full registered-back gate. Inventoried the new branch constants in the
centering plan. The interim holdout remains sealed; at that checkpoint joint selection was the
next permitted perception change, and the public L1/recall/device gates remained open. The later
REQ-045 entry records the bounded attempt and its failed pre-registered bar. No tolerance was
loosened.

Centering REQ-045 safety decision (2026-09-21): development evidence is now treated as a
fail-safe release decision, not a holdout result. Inner candidate recall is 34/36 (94.4%) against
the 95% gate, 0/8 confident numeric fixtures meet both ratio tolerances, and front T/B error is
19–22 pp across tested resolutions. The decision stopped automatic release and authorized one
bounded, development-only joint-selection experiment measured against L1; the sealed capture-diverse
holdout must not be evaluated to confirm this development-visible failure. The pre-registered
bar is zero confidently-wrong outputs and at least 80% confident-and-correct coverage; if it were
met, it could only expand a reliable automatic subset after the remaining REQ-045 gates. The
REQ-045 hybrid path is the product path now, with automatic starting geometry, user-placed inner
guides, exact ratio/rendering math, and guided manual correction. The selector outcome is recorded
in the following entry; no tolerance was loosened.

Centering REQ-044 experiment and hybrid implementation (2026-09-21): ran the one authorized
DEBUG-only joint selector over all ten development fixtures without reading the sealed holdout.
Nine fixtures had gradeable inner ground truth; 0/9 candidate readings met both ≤2.0 pp ratio
tolerances and 9/9 remained wrong under the pre-hybrid automatic-confidence interpretation, so
the zero-wrong / ≥80% pre-registered bar failed and the selector was not promoted. The analyzer
and view now expose a manualConfirmationRequired state: automatic outer/best-inner geometry
remains an editable starting guide, while ratio reporting and export require explicit confirmation
or adjustment of both frames; unsupported cases remain declined. Focused hybrid L1, confirmation,
and selector-evidence tests passed. The holdout remains sealed and no tolerance was loosened.

Centering hybrid verification (2026-09-21): reran the complete centering test selection after
making outer-frame confirmation explicit. On the pinned iPhone 17 Pro / iOS 26.5 simulator with
`CODE_SIGNING_ALLOWED=NO`, the seven centering classes executed 92 tests: 72 passed and 20
failed in 1,077.241 s. `CardCenteringAnalyzerTests` passed 21/21, `CenteringExportTests` 19/19,
`CardCenteringGroundTruthTests` 12/12, `CardCenteringSurfaceTests` 2/2, and the corpus manifest
1/1; the remaining failures are the already-open INV-2/4/5/7/8, REQ-022 latency, and E0/E-E
profile diagnostics. The new confirmation contract and REQ-045 confirmation test passed. The
holdout was not read; no tolerance was loosened. Result bundle: `/tmp/TradingCardScannerCenteringFull-20260921-v2.xcresult`.

Centering hybrid seed-prior diagnostic (2026-09-21): measured the detector's seeded inner
depths against a leave-one-out median prior from the same game family over the nine gradeable
development fixtures (36 edges). Depths were normalized by the annotated outer width for
left/right and height for top/bottom. The result was mixed: the family prior was clearly better
for Pokémon bottom edges (`0.10` versus `0.75` pp median; 5/6 per-edge wins), while the
detector was better for Pokémon top (`0.07` versus `1.21` pp) and Magic top/bottom (`1.18/2.77`
versus `2.54/16.99` pp). Magic left/right favored the prior, and Pokémon left/right were mixed
(the Pokémon-left median was effectively tied, `0.25` versus `0.24` pp). No blanket T/B seed
replacement is justified by this small family/side split; no production seed, threshold, or
selector behavior changed. The sealed holdout remains untouched. The focused
`testHybridSeedAgainstLeaveOneOutFamilyPrior` passed 1/1 on the pinned simulator.

Magic semantic publication hardening (2026-09-20, current working tree): added
shared Magic surface-diff and fail-closed semantic classification, with only
displayName, releaseDate, cardCount, and iconSVGURL eligible for the automatic
content-only lane. Added origin validation for signed icon URLs, explicit
removal authorization, publish-time candidate/report recomputation, dynamic
protected-versus-automatic workflow routing, and Magic-specific environment
guards. Verification passed: MagicCatalogCore 18/18, PokemonCatalogCore 39/39,
Magic release build, recorded fixture validation, hosting configuration
validation, and a serialized Debug iPhone 17 Pro Simulator build whose app
bundle was produced under external-SSD DerivedData. The hosted Magic pointer
check returned HTTP 404. The old Pokémon public pin remains temporary pending
owner input for the Magic key ID and public key; rollout remains legacy-live.

Magic catalog signing and domain-separation safeguards (2026-09-20, current
working tree based at `080db79`): brought `MagicCatalogSigningKeyLoader` to
parity with Pokémon's four GitHub publication-context checks, added the
explicit `MAGIC_CATALOG_PUBLISH` workflow marker, and made the variable source
injectable for unit coverage. Added an additive optional Pokémon schema-1
`catalogKind` marker: publisher-generated releases emit `pokemon`, the
verifier rejects a present wrong domain, and legacy releases that omit it stay
readable. Updated the key runbook to document Magic's second protected
environment and separate-key custody boundaries. Verification passed:
MagicCatalogCore 10/10, PokemonCatalogCore 39/39, Debug iOS Simulator build,
and `git diff --check`.

Documentation freshness reconciliation (2026-09-20, current `main` at
`31eb97e`): updated the current App Review/release ledgers, launch plan, and
repository audit to distinguish the clean current checkout from historical
candidate evidence; recorded the committed F01–F03 source remediation while
keeping entitled-device/runtime and release gates open; and updated the Pro/
eBay plan and centering contract to reflect their merge into `main`. Dated
historical evidence and older progress entries were preserved. Documentation
only; no source, tests, or build settings changed.

Pokemon catalog artwork fingerprint parity fix (2026-09-20, current working
tree): preserved raw provider `logo`/`symbol` values while carrying resolved
artwork in transient fields used only by descriptor construction. `v1` now
hashes the decoded provider payload, including the distinct `nil`/empty-string
tokens, so directory fallback, CDN resolution, and resolver failure cannot
make publisher and device fingerprints diverge. Added a Core parity test that
drives the real fixture fetch through the directory, CDN, and empty-string
paths and verifies both fingerprint equality and descriptor artwork delivery.
Verification passed: PokemonCatalogCore 38/38, the focused parity test,
`xcodebuild` Debug simulator build, and `git diff --check`. Two non-blocking
follow-ups are recorded in
[`docs/plans/release_followups.md`](docs/plans/release_followups.md): document
the load-bearing directory-row artwork fallback and add an iOS test covering
the device-side `canonicalFingerprint` mapping.

Catalog schema-1 provider-content propagation (2026-09-20, current working
tree): kept `PokemonCatalogCoreContract.releaseSchemaVersion == 1` and added
`providerFingerprint` as an optional additive descriptor field. Legacy
schema-1 releases decode it as `nil`, while new releases can carry a signed
desired content value without requiring an app update. Added one canonical
Core fingerprint for publisher/device parity, a distinct local-only probe
fingerprint for the independent 24-hour sweep, and fail-closed change
classification for content-only, baseline, authority, new-set, and unknown
changes. The first nil-to-fingerprint population is therefore protected
baseline migration; only later explicit content-only changes select
`pokemon-catalog-production-auto`.

The device now persists `(providerSetID, desiredFingerprint)` reconciliation
targets, retries mismatches without clearing them, publishes a set overlay only
after the computed canonical fingerprint matches, preserves full-sweep state,
and emits a set-specific Browse update. Activation events also carry content
change IDs and invalidate the existing resolved-card cache path. Verification
passed: PokemonCatalogCore 36/36 and 37/37 focused catalog app tests on the
arm64 iPhone 17 Pro simulator, with DerivedData, module caches, temporary files,
and the xcresult on the external SSD. Protected baseline publication, auto
environment setup, four-hour scheduling, live-provider, and physical-device
acceptance remain open.

F04 automatic Pokémon catalog preparation (2026-09-19, isolated branch
`codex/automatic-catalog-discovery-f04` from committed `edd8dc6`): added TCGdex
series/official-abbreviation evidence decoding, provider-side image-MIME-gated
CDN artwork resolution, safe active-descriptor metadata merges, automatic
ordinary-expansion code/count/release-order derivation, discovery policy and
due-set CLI preparation, card-art fallback hints, explicit `30th-c` support,
and scheduled workflow preparation with protected approval still required.
The signed release remains the only scanner authority; production config was
not changed. Verification passed: PokemonCatalogCore 22/22, recorded CLI
validation, BrowseFeatureTests 49/49, PokemonChecklistBrowseTests 56/56,
Slice B 29/29, Slice C 6/6, Slice D 4/4, Slice F 8/8, focused legacy snapshot
compatibility 1/1, and DebugProduction build. Live TCGdex candidate generation,
production approval/deployment, and device acceptance remain open. The main
working tree was left untouched.

Catalog authority rehearsal completed (2026-09-19): commit `54960fd` was
pushed with the same-revision coordinator fix and its production-configured
catalog suites passed 8/8 focused and 64/64 broader. The validation-only
production binary fetched hosted revision 1 from `catalog.scan-stash.com`,
validated 28/28 descriptors, ran validate-and-discard, and kept remote-store
disk usage at zero. A one-off external-SSD build with
`POKEMON_CATALOG_ROLLOUT_MODE=remote-authority` then activated revision 1,
persisted `current` with no `previous`, survived relaunch, and treated the
identical HTTP 200 envelope as `notModified`. The committed production
xcconfig remains `bundled-validation-only`; physical-device and genuine
offline evidence remain open.

Revision-2 candidate intentionally not published (2026-09-19): workflow run
[35443012617](https://github.com/Razorback2424/CardScanner/actions/runs/35443012617)
passed core validation and production candidate preparation from `54960fd`.
Its revision-2 candidate matched hosted revision 1 across all 28 descriptors,
provider card counts, provider fingerprints, and snapshot entries, with zero
added/changed/excluded IDs. The protected publish job was canceled before
signing or deployment, so hosted revision 1 remains current and the candidate
and reports are retained as external-SSD evidence only. The first real catalog
change should become revision 2.

Centering diagnostics slices implemented (2026-09-18): added REQ-049 positional
consistency diagnostics that report left/right and top/bottom ratios at five
evenly spaced positions with min/max/spread, without feeding the result into
selection or confidence. Added REQ-050 numerical-parameter injection with
unchanged production defaults plus a standalone recorded-grid harness under
`review/centering-harness/`; the harness has not yet been run over the corpus
or holdout, so REQ-050 completion and signed evidence remain open. Focused
simulator verification passed 19 `CenteringExportTests` and the two new
REQ-049/REQ-050 invariant tests on iPhone 17 Pro, iOS 26.5. The full suite,
corpus sensitivity sweep, and REQ-051 resolution comparison were intentionally
deferred. See
[`review/opus-card-centering-implementation-plan.md`](review/opus-card-centering-implementation-plan.md).

Catalog infrastructure state verified (2026-09-18): recorded the actual
deployment prerequisites in the plan's "Resume here" table after checking them
directly rather than inferring them. All catalog work for Slices A-F is in the
working tree and is **uncommitted and unpushed** at `db50515`, so
`.github/workflows/pokemon-catalog.yml` has never run and its `validate` job has
never executed on a runner. `catalog.scan-stash.com` does not resolve;
`scan-stash.com` resolves to Bluehost, which serves the marketing site and is
deliberately not the catalog origin. The `pokemon-catalog-production` GitHub
environment does not exist (HTTP 404); `pokemon-catalog-staging` exists but
holds only `POKEMON_CATALOG_KEY_ID` and `POKEMON_CATALOG_SIGNING_KEY`, and no
environment holds `FIREBASE_SERVICE_ACCOUNT` or `FIREBASE_PROJECT_ID`, both of
which the publish job requires. Also recorded one open gap the plan had been
claiming as a control: `PokemonCatalogUpdateClient.defaultBaseURL` validates
HTTPS, host presence, and unexpanded build variables, but implements no host
allowlist, so the plan's "release origin is a separate allowlist entry" claim is
aspirational until either the allowlist is added or the claim is dropped. The
earlier duplicated environment-path mapping in the publisher CLI is confirmed
fixed: `PokemonCatalogPublicationEnvironment.path` is now `public` and
`main.swift` consumes it instead of its own ternary. Documentation only; no
code, tests, or build settings changed. See
[`docs/plans/automatic_pokemon_catalog_updates_plan.md`](docs/plans/automatic_pokemon_catalog_updates_plan.md).

Catalog publication first-channel readiness (2026-09-18): kept the publisher
on one Firebase Hosting target and one local site root (`publisher/site`) for
the first Slice F rehearsal. The publisher environment path is public and is
the single source used by the CLI and filesystem publisher; staging retains its
future `staging/v1` namespace but is not wired into the current workflow.
Added production-only restoration with the existing 404-versus-corruption
semantics, dot-file Hosting ignores, local `.complete` markers, and a checked-
in Firebase target example. The app remains `bundled-validation-only`, so the
production hostname is acting as the rehearsal origin without granting remote
authority. Core tests pass 8/8 and the DebugProduction simulator build passes;
the focused Slice F simulator test target built but the runner exited before
XCTest bootstrapped, so its assertions remain unverified. GitHub PR validation,
Firebase project/DNS provisioning, production credentials/key pin, and the
ordered live rollout remain owner-controlled gates. Staging is deferred until
remote authority is close. The first validation-only GitHub Actions dispatch
after the push passed all four validation steps in 40 seconds (run
35394732002); publication was skipped because `publish=false`.

Catalog publication review remediation (2026-09-18): production publication is
now workflow-dispatch-only while Slice F is incomplete; scheduled runs remain
validation-only. The production job reconstructs the previously served
versioned release objects before deploying the fresh Hosting tree, and retains
the public review report as a 90-day Actions artifact. The Slice E checklist
now labels its publisher/filesystem and configuration evidence separately from
the still-open device rehearsal; Slice F records that privacy/support updates
are complete while App Store metadata confirmation remains open. Pointer fetch
failures now stop publication; only an explicit 404 is accepted as an initial
deployment.

Measured catalog rollout guard (2026-09-18): implemented Slice F's bundled-authority rollout mode. Production/default builds now fetch the signed catalog pointer for validation but never load or persist a remote registry; remote authority remains disabled until the future staging boundary and no-op rehearsal are ready. Added fail-closed public-key build configuration, launch/network/validation/activation/disk/memory diagnostics, and focused simulator coverage for validation-and-discard, explicit activation, persisted-release isolation, and configuration parsing. The focused Slice F target built, but its simulator test runner exited before XCTest bootstrapped, so those assertions remain unverified; the app build passes. The live Firebase pointer, production key ceremony and signing secrets, real new-set clean-install/upgrade/offline/cancellation/rollback run, physical-device measurements, and App Store evidence remain open. See [`docs/plans/automatic_pokemon_catalog_updates_plan.md`](docs/plans/automatic_pokemon_catalog_updates_plan.md).

Slice E checkpoint (2026-09-18, before Slice F rollout guard): automatic Pokémon catalog updates Slices A–D are implemented, and Slice E publisher/staging implementation has begun. Slice D makes the shared signed `PokemonCatalogCoordinator` the production Browse activation authority: TCGdex remains transport for authorized provider IDs, provider-only discoveries stay out of Browse until activated, and the checklist refresh validates official counts before publishing. Browse reloads on registry/checklist updates, preserves the previous complete directory on provider failure, uses registry release ordering through rollback, and removes the obsolete UserDefaults ordering authority and Pocket request. Pending sets intentionally render as nothing until active; legacy/diagnostic representations use `Code pending`, never a provider ID. Added `PokemonCatalogSliceDTests.swift`; the focused Slice D run passed 4/4 on the iPhone 17 Pro simulator. Slice C installs the same registry into Scanner; the app build and existing Slice A/B/C catalog/coordinator suites pass. Slice E adds the UIKit-free `PokemonCatalogCore` package, deterministic publisher fixtures, human-input gate, guarded signer, immutable filesystem publication, Firebase cache policy, CI workflow, and staging configuration. Its focused core run passed 7/7, recorded CLI validation passed, and the compile-only iOS build passed. The live Firebase deployment, production signing secret, populated production input, app `pinnedKeys`, provider/device/archive/release gates remain open; no full simulator suite or centering tests were run. See `docs/plans/automatic_pokemon_catalog_updates_plan.md`.

Historical checkpoint (2026-09-17): automatic Pokémon catalog updates Slice A is complete. Created `PokemonCatalogRelease.swift`, `PokemonCatalogRegistry.swift`, `PokemonCatalogSignatureVerifier.swift` (contract, bundled registry, signature verifier); added `PokemonCatalogDiagnostics` diagnostic counters on both `set.id.uppercased()` fallback paths (`PokemonChecklistSnapshot.swift:192` and `CollectionCatalogNormalizer.swift:741`); migrated all nine disposition-table consumers from `SetCodeMap`/`PokemonPromoCodeMap` to the registry (`ScanParser`, `RecognitionProfile.customWords`, `CardCatalog` officialCount, `BrowseCatalog` sort, `PriceRefreshController`, `CollectionCatalogNormalizer`, `PokemonChecklistSnapshot` display code, `TCGdexCard` release order); the generator coverage list at `PokemonChecklistSnapshot.swift:1203` stays on the seed. `CollectionCatalogNormalizer.resolvePokemonSet` receives the registry as a parameter, pinned for the pass. `PokemonCatalogTests.swift` (40 tests, 0 failures) covers round-trip/malformed envelopes, signature success/wrong-key/changed-byte/unknown-key/replay/future-skew, registry collision (expansion, promo, provider ID, cross-namespace) and `scanEnabled`/`.notScannable`, promo pad-width parity for all six series, and the parity gate across all migrated consumers including end-to-end ScanParser parsing. The targeted existing-suite run (ScanParser, BrowseFeature, CatalogNormalization, CardLatch plus all new tests) passed 227 tests with 0 failures. Slices B–F remain unimplemented. See `docs/plans/automatic_pokemon_catalog_updates_plan.md`.

Previous checkpoint (2026-09-16): the current branch is `main`; the focused
Browse/cache and PBX resource correction verification ran on the tree based at
`c381c99`. Browse selectors pass 133/133, the A8/B6 light/dark visual checks
are closed, and C7/RF-9 live-provider measurement remains open. The PBX fix
restored all 57 committed centering corpus files to the test bundle.

The latest complete full simulator run remains the pass-2 run at `a4375df`:
1,277 executed, 6 skipped, and 40 failures (36 fixture-resource lookup, 1
load-sensitive, 3 substantive). A focused post-fix centering run produced 38
results: 28 passed, 9 test cases failed on known centering assertions, and 1 profile-dump
test canceled; it was not a full-suite baseline. Card-centering accuracy,
invariant, latency, and device-only gates remain open, as do App Review
storage/CloudKit, physical-device, provider, archive/TestFlight,
ownership-ledger, and release-candidate evidence. The current documentation
boundary and contradiction matrix are in
[`docs/plans/documentation_audit.md`](docs/plans/documentation_audit.md).

## Historical checkpoint — 2026-09-12

Current checkpoint (2026-09-12): the repository-wide documentation and artifact
audit remains tracked in `docs/plans/documentation_audit.md`. The active
card-centering contract and evidence are tracked in
`review/opus-card-centering-implementation-plan.md` and
`review/centering-evidence/`. The current signed post-E-REQ044 full suite on
the pinned iPhone 17 Pro / iOS 26.5 simulator reports 1,095 result entries:
1,085 passed, 1 skipped, and 9 failed. All nine failed entries are centering
gates; the known pre-existing Magic-treatment failure from an older baseline
did not recur in this run. No Keychain entitlement failures occurred. The
current production accuracy, invariant, semantic-role, and latency gates remain
failing.

The rederived ground truth is adjudicable. The current E-A/E7 branch is 9
confident and 1 declined, with IMG_0782 correctly declining, but 3/10
development records meet the descriptive ratio target at 1200/1600/2000/2400.
The corrected REQ-042 ledger finds 34/40 outer candidates (85.0%) and 28/36
gradeable inner candidates (77.8%) under the exact role-specific tolerances;
the eight inner misses are generator failures, not selector measurements.
All nine non-none outputs still report `art_window`, including the five backs.
The screenshot batch remains a pre-E-B historical 3/7 snapshot. The 34-image
supplementary intake is now covered by a SHA-256 manifest: 24 new files are
development data and 10 are sealed as `HOLDOUT-INTERIM` before new analyzer
work. This is an interim safeguard, not final generalization evidence: the
HEICs are from one iPhone model, the PNG capture role is unknown, and no new
ground truth has been assigned. The capture-condition-diverse REQ-040 gate
therefore remains open; see `review/opus-card-centering-implementation-plan.md`.
Historical “pending” entries below are retained as chronology, not as the
current status.

Original prompt: Implement Browse Sets and Cards across Pokémon/TCGdex and Magic/Scryfall.

- Portfolio history Phase 2: fixed closed-close half-open attribution, unified state replay with the deterministic timeline, added pure value snapshots/history engine, cached SwiftData flattener, history card, Audio Graph/VoiceOver descriptor, and focused accounting/TWR tests. Source compile reached the new files; simulator build/capture is pending CoreSimulator availability.

- Added deterministic Browse launch route and QA checklist. Build/screenshot execution intentionally not run per user instruction.
- Implemented provider-neutral catalog browsing, both providers, global filtering/search, exact-printing add/undo, ownership aliases, release ranks, and unit-test coverage. Static checks only.
- Added at-a-glance unique-card set completion (`owned/total`) and progress bars to game set lists. Builds/tests/screenshots remain intentionally unrun.
- Added per-set card sorting by price or collector number plus owned/not-owned product filters. Price sorting hydrates exact-printing prices on demand with bounded concurrency and caching; execution checks remain intentionally unrun.
- Made the optional price fallback free-tier safe: fresh non-USD values become fallback work only when enabled, actual HTTP requests are capped at 95 per UTC day with background work capped at 75, 429 backoff is persisted, and Collection now exposes pending work, allowance state, and shared fallback settings. Builds/tests remain intentionally unrun.
- Unified camera, finish lock, price fallback, and collection deletion in one shared SettingsView accessible from all four tabs; Collection refresh is now a compact icon beside the green collection value. Build/test verification stopped at the user's request.
- Sealed-artwork loop target: `SealedArtwork`. Done means priced and null-price responses persist artwork independently, existing rows receive one backfill, terminal provider misses stop artwork retries, and the real remote image plus diagnostic placeholder pass `artifacts/sealed_artwork_checklist.md` in a simulator screenshot.
- Sealed-artwork loop 1: focused tests passed; screenshot harness failed because the named iOS 18.2 simulator was combined with an implicit `OS=latest`. Updated the harness to target its stable simulator UUID.
- Sealed-artwork loop 2: app compiled for the correct device, but workspace-local DerivedData inherited iCloud resource metadata and failed code signing. Moved the disposable screenshot build cache to `/tmp`.
- Sealed-artwork loop 3: screenshot rendered the network image and terminal diagnostic correctly, but exposed that fixture ID `610553` is a Suicune single. Replaced it with TCGplayer product `98580`, verified as Legendary Treasures Booster Box and returning HTTP 200 JPEG.
- Sealed-artwork loop 4: verified product `98580` rendered the correct Legendary Treasures Booster Box. HIG review found the name squeezed beside the five-digit price, so the tile now gives the name and price separate full-width lines.
- Sealed-artwork loop 5: final screenshot passed every visual and behavior item. Missing legacy sealed artwork may backfill with a configured vendor key even when general fallback pricing is off; ordinary fallback pricing remains opt-in. Full test suite and Release build passed.
- Whole-card scanner loop 1: replaced modal historical title capture with an on-demand same-frame title request, added a whole-card guide/footer band, and added conservative assistance models. Debug build and focused whole-card tests pass; visual route added for screenshot verification.
- Whole-card scanner loop 2: first deterministic capture reached the correct Scan tab but the reinstall-triggered camera permission alert obscured the guide. Updated the harness to grant camera permission after install for this route.
- Whole-card scanner loop 3: simulator privacy grant still surfaced the authorization sheet. Made the DEBUG-only `WholeCardScanner` route render the production scanner surface without starting capture; normal app launches still request and use the camera.
- Whole-card scanner loop 4: view-level bypass was insufficient because authorization still occurred below SwiftUI lifecycle ordering. Added the same DEBUG-route guard at `CardScanner.start()`, the single authorization entry point.
- Whole-card scanner loop 5: scanner-focused tests pass and the Release simulator app builds. The full suite passes 356/359; the only failures are existing Keychain tests rejected by the simulator with entitlement error `-34018`. Visual verification remains unclaimed because the simulator retained a camera-permission sheet over the deterministic route.
- Whole-card scanner loop 6: corrected the whole-card guide's normalized geometry for the portrait 16:9 source-pixel aspect. The old constants produced the ~0.40 aspect seen on device; the guide now resolves to the physical 2.5:3.5 card ratio, with footer/title ROIs expressed card-relatively.
- Portfolio stabilization loop target: `PortfolioToday`. Done means the deterministic normal-day fixture renders whole-collection value, reconciliation rows, honest checked/not-refreshed coverage wording, and no clipping or hidden residual in `artifacts/ui-latest.png`.
- Portfolio stabilization loop 1: the explicit-device harness built and launched `PortfolioToday`; the screenshot passed the checklist with a $125 whole-collection hero, $125 Added/Total reconciliation, an Aug 24 close, “1 of 1 checked today,” and no clipping, overlap, or unexplained residual. The harness now installs, launches, and captures from its requested simulator UUID instead of an arbitrary booted device.
- Portfolio populated-store migration: built d23347b in a detached temporary worktree, seeded its `SealedArtwork` route (2 cards, 2 inventory events, 2 price records), installed the stabilized build in place, and launched successfully. All six synced rows survived; the new local-knowledge backfill created 2 observations and 2 check rows, while close count remained 0 on migration day as required.
- Portfolio stabilization loop 2: added the explicit Current row required by the accounting-card contract and recaptured the route. The final artifact shows prior close and current together, still fits above the secondary collection grid, and passes the complete checklist.
- Portfolio stabilization loop 3: after the final epoch durability, earliest-baseline, and CSV attribution fixes, `PortfolioToday` was rebuilt and recaptured. The $125 hero, Added/Total, Aug 24 close, Current, and “1 of 1 checked today” remain correct with no clipping, overlap, or visible residual.
- Portfolio final populated-store migration: rebuilt and seeded d23347b with 2 cards, 2 inventory events, and 2 price records, then updated in place to the final hardening build. The app remained running, all six synced rows survived, 2 local observations and 2 check rows backfilled, and migration-day closes remained 0.
- Portfolio history hardening: closes now plot at their next-midnight economic instant with separate display days, the portfolio engine publishes a monotonic history refresh revision, the chart has a visible snapped-point inspector, Audio Graph and VoiceOver strings use correct percentage interpolation, and the Phase 2 acceptance tests cover new assets, nonmarket observations, reversals, DST, live deduplication, empty states, and shuffled-input reproducibility. Full scheme compilation passed; runtime tests and screenshots remain blocked by CoreSimulator service/device availability.
- Portfolio F: one computation per input change (history consumes the engine's replay result instead of building its own snapshot and replaying 47k observations again), SwiftData materialization moved off MainActor onto a @ModelActor with stale-result versioning, and the PortfolioHistory route captured for the first time. Two bugs surfaced only in the real UI: inputRevision was published before the result existed so the history card never refreshed, and the QA fixture seeded fabricated zero-valued closes that the replay correctly overwrote. Verified on simulator: Performance 25% traces the seeded 100/104/101/112/118/125 with the $100 acquisition excluded, Collection Value shows +$25 with $0 net collection activity, mode switching is instant, and scrubbing snaps to published closes. Real-device timing remains unverified.
- Marketplace link: persisted TCGplayer product/SKU identity from the JustTCG batch path and sealed browse, added TCGplayerLinkBuilder (product id + printing, else provider-supplied URL, else no button — never a name/set search), and a "View on TCGplayer" action directly under the price on card detail. Verified on simulator. The observation log records explicit invalidations on marketplace-variant changes, while the grid and portfolio now share record-backed instrument selection and keep observation-aware valuation. Holding detail was moved onto the grid's rule deliberately; see performance_review_remediation_plan.md R2/C2.
- Device signing: Debug now uses TradingCardScanner-Local.entitlements (no iCloud, no Sign in with Apple) so a personal Apple Developer team can provision and install on a real device; Release keeps the full entitlements for a paid team. LOCAL_ONLY_SIGNING skips the CloudKit container attempt and replaces the sign-in button with an explanation. Verified: generic/platform=iOS Debug build signs, and the signed app carries no iCloud or applesignin entitlements.
- Phase 3 explainability loop target: `PortfolioToday`. Done means the existing portfolio hierarchy retains its Today and Phase 2 surfaces, then presents Impact-ranked Biggest movers and Largest holdings with no clipping. The current fixture now seeds four deterministic positions with positive and negative contributions for visual QA.
- Centering camera/measurement fix: centering now follows the scanner's macro-first lens and near-focus configuration; captured image orientation is normalized before edge detection so portrait cards are not stretched into false desk-edge measurements. Simulator verification remains blocked by CoreSimulator service availability.
- Price Check implementation: added purpose-captured scanner routing, a device-local quote cache isolated from portfolio evidence, a dedicated result view and forced exact-card refresh, plus the deterministic `PriceCheck` screenshot route/checklist. Build, tests, and screenshot validation intentionally deferred at the user's request.
- Pokémon checklist snapshot loop: bundled 159 checklist resources across 148 supported provider sets, added local-first Browse loading and atomic opportunistic refresh, and passed focused plus non-keychain full-suite tests. The simulator rendered-test path passed, but the standalone screenshot helper could not capture after CoreSimulatorService disconnected.
- Scanner chrome loop 1: removed unused presentation state from published assistance, added downward hysteresis and a focused regression test, scoped transient scanner animations to mutation sites, stabilized Menu/control identities and 44pt hit targets, and narrowed CameraPreview observation to rotation/debug-box state. Build and screenshot verification pending.
- Scanner chrome loop 2: generic simulator build passed with the scanner changes compiled; the focused runtime test and deterministic screenshot were blocked when CoreSimulatorService disconnected and the configured device UUID was unavailable. Unrelated temporary compile workarounds were restored exactly.
- Scanner chrome loop 3: removed the sealed-set `releaseDate` stored-property default and updated its undated fixture, capped presentation hysteresis, animated slow-identification state at the mutation sites, preserved 34pt pill visuals inside 44pt targets, and added long-run hysteresis coverage. Full `build-for-testing` and the full simulator test suite pass; real-device interaction and screenshots remain pending.
- Collection navigation fix: compact-width Collection now uses the grid as the NavigationStack root, so card detail Back returns directly to the grid instead of exposing the split-view placeholder. The simulator build passed; screenshot capture is pending CoreSimulator availability.
- Portfolio market-movement simplification: primary Portfolio now uses one canonical additive market series for the headline, chart, movers, and all five existing ranges; full value reconciliation remains behind Details and contributor residual labels are clarified. The later cleanup removed the unused presentation-mode plumbing while retaining performance factors as internal replay data. App build passed; the focused history test target was previously blocked by unrelated `PortfolioReconciliationTests.swift` compile errors, and the user requested no further screenshot captures.
- Centering controls loop 1: rotation is now a display-only transform that preserves existing red/cyan guide positions and measurements; outer/inner guide rows accept direct numeric entry alongside steppers; the card preview remains pinned above a scrollable controls pane. Final Debug build and focused centering export tests pass; expanded simulator capture inspected before CoreSimulatorService disconnected again.
- Magic treatment Slice 4 loop 1: composed Magic finish/treatment labels now feed scan receipts and catalog card detail, explicit finish/treatment contradictions are read-only diagnostics, and a deterministic DEBUG route is ready; screenshot capture remains pending CoreSimulator availability.
- Magic treatment Slice 4 loop 2: finish-aware labels now suppress a foil-only treatment on a selected nonfoil copy, while browse detail presents dual-finish treatments without silently choosing foil; FIC #10 is the deterministic QA fixture.
- Magic treatment Slice 5: persisted forward-compatible treatment ids through collection rows, activity history, removal snapshots, prices, reference quotes, and vendor identities; centralized independent collection/price key codecs across raw, graded, sealed, and CSV paths; treatment-qualified rows refuse generic price read-through. Generic iOS build passed; simulator suite passed 692 tests with only the three pre-existing Keychain-entitlement tests excluded.
- Magic treatment Slice 6: made catalog pricing treatment-aware through the shared finish-filtered derivation; quarantined pre-existing generic treatment-keyed prices from collection, quote, portfolio, and replay reads; blocked generic JustTCG matching and scoped vendor misses by treatment; kept ordinary finish pricing independent; and hid unproven treatment marketplace links across both detail paths. Focused and full simulator suites passed, with the full suite at 710 tests under normal signing and no exclusions; visual/device capture remains pending.
- Magic treatment Slice 7: carried exact treatment identity, publisher qualifiers, and printed content kind through Browse summaries, ownership/completion, collection badges and filtering, history, removal/rekey paths, and lossless CSV export/import. Collector-number ordering keeps bare numbers before `a`/`b` suffixes, treatment remains a qualifier rather than a new set slot, and pre-/post-Slice-5 CSVs use the collection read-through. Full scheme suite passed 723 tests under normal signing with no exclusions; visual/device capture remains pending.
- Magic treatment Slice 6–7 review hardening: treatment capability gaps now return a distinct non-evidence outcome through product fallback and never create a 30-day vendor-miss identity; ProductPriceSubject requires an explicit treatment axis; and completion canonicalization maps zero-padded suffixed numbers such as `0523a` to `523a`. Full scheme suite passed 725 tests under normal signing with no exclusions; visual/device capture remains pending.
- Magic treatment Slice 8: added a per-row exact-printing migration that understands raw, graded, certified, sealed, and imported collection identities; enriches only from embedded Scryfall ids; preserves opaque vendor price bases without moving generic evidence into treatment keys; repairs safe canonical/legacy collisions with deterministic, idempotent correction legs; retains activities, removal snapshots, content kind, and ledger lineage; skips certified slabs; clears stale treatment-qualified vendor negatives; and handles pre-ledger collections before portfolio baseline creation. Launch now performs local repairs before portfolio startup, then batches deferred exact-id Scryfall enrichment in groups of 75 with pacing and recomputes afterward; optional identity fields require agreement rather than treating missing metadata as a match. Full scheme suite passed 742 tests under normal signing with no exclusions; visual/device capture remains pending.
- Magic treatment Slice 9: completed the cross-slice regression gate for all four audited NEO Neon Ink qualifiers, FIN collector-number suffix identity and completion, dual-finish FIC keying and treatment-aware pricing, deterministic two-device migration correction payloads, quantity/ledger conservation, and the existing parser, star, rescan, collision, CSV, and generic-price-substitution matrix. The first requested simulator build succeeded with no warnings, followed by 746/746 full-suite tests passing with zero failures or skips; visual/device capture remains pending.
- Magic treatment post-Slice-9 audit fixes: serialized local/network treatment migration with foreground, automatic, and background price-refresh planning; rebuilt foreground targets from the live model context after the gate; preserved queued portfolio recomputes across cancellation; centralized catalog retry-watermark writes in CollectionCatalogNormalizer; and invalidated completed migration results when observed Magic collection inputs change, including stale in-flight results. Added deterministic gate, cancellation, and migration-invalidation coverage. Simulator build and 750/750 full-suite tests pass with zero failures or skips; visual/device capture remains pending.
- UI Updates: centralized iOS 26 scanner glass with tinted locked/unresolved states, carried catalog unit price through scan receipt/review, and refactored collection card detail into grouped List sections with honest checked-day step/gap history and instrument-key predicates. Debug simulator build plus affected tests pass; screenshot capture deferred at the user's request after CoreSimulatorService became unavailable.
- UI Updates hardening: the scanner tab bar now hides only while a choice, duplicate confirmation, or receipt occupies the thumb zone and reappears when idle; legacy tinted-pill fallbacks preserve the red lock and 0.85 orange attention chip. Debug build and affected tests pass; screenshot remains deferred.
- Performance remediation slices 1-4, 6, 7, 11 (branch `perf/remediation-slices`, see performance_review_remediation_plan.md §0): holding detail projects from price records instead of the ledger, with a test pinning which of the three instrument-resolution rules it now follows; LedgerIntegrityLog and the unused epoch context parameter removed; Portfolio and Collection stopped observing PriceRefreshController from whole screens and share one activity row, and Collection's pull-to-refresh returns instead of awaiting the pass; the refresh write path (applyVendorBatchHit, ProductIdentityStore, ProductIdentityIndex and five transitive helpers) is context-owned rather than @MainActor, which is the prerequisite audit for moving refresh persistence to a @ModelActor; background task identifiers derive from the bundle id in both code and Info.plist; catalog fallback quotes dedupe by instrument instead of cancelling the previous card's; the Magic scan vocabulary is no longer recompiled on every Scan-tab appearance. Slice 4 bounds PriceCheckDay coverage to a 400-day window and prunes behind it, with pruned days' coverage read back from the published closes so ALL still renders — measured flat at 1.66s for an 800-day store where the unbounded read would have cost ~3.3s and kept climbing. Signposts and an opt-in aged-store fixture (PERF_BASELINE) produce the numbers. 851 tests, 1 skipped, 0 failures. Slice 5 is now implemented and simulator-verified; its live-provider event-count profile remains recommended. Slice 9's P1/U2/U3 items remain hardware gates, and Slice 10 is closed by the current iOS 17 deployment decision; Slice 8 is recorded below.
- Performance remediation correction: `PortfolioEngine.publish` now carries `carriedForwardValue` from pruned `PortfolioDailyClose` rows alongside the three coverage fields already carried. `testPrunedDaysKeepPublishedCoverage` uses a published `$2` versus pruned `$9` fixture and confirms both the no-revision and late-revision cases preserve the original value/coverage.
- Performance remediation Slice 8 (R4): refresh persistence now runs through a dedicated `@ModelActor`; the main-actor controller retains only the migration gate, queue, cancellation, status/progress, and fallback-budget UI. Targets, both whole-table indexes, `PriceStore`, identity/artwork writes, checkpoint saves, and background refresh target construction are actor-owned; only value requests/results and `PersistentIdentifier`s cross. Target-build failures remain retryable for the automatic stale check, and queued unlimited limits are preserved. Full simulator build/test passed: 850 tests, 1 skipped, 0 failures in 24.561 s. Runtime Instruments capture against a live provider remains recommended; device-gated slices are unchanged.
- Performance remediation Slice 5 (R3): the portfolio observer no longer hashes local price fetch/check timestamps, and the collection projection token preserves only freshness-presence bits plus exact `fetchedAt` for unstamped providers. Focused freshness tests and the full simulator suite pass: 851 tests, 1 skipped, 0 failures. No seeded-store number is substituted for the planned live-provider `makeCachedProjection`/`startRecompute` event count.
- Performance remediation Slice 8 (R4): refresh persistence now runs through a dedicated `@ModelActor`; the main-actor controller retains only the migration gate, queue, cancellation, status/progress, and fallback-budget UI. Targets, both whole-table indexes, `PriceStore`, identity/artwork writes, checkpoint saves, and background refresh target construction are actor-owned; only value requests/results and `PersistentIdentifier`s cross. Target-build failures remain retryable for the automatic stale check, and queued unlimited limits are preserved. Full simulator build/test passed: 850 tests, 1 skipped, 0 failures in 24.561 s. Runtime Instruments capture against a live provider remains recommended; device-gated slices are unchanged.
- Performance remediation closeout evidence: the app-only iPhone build and signed physical test bundle build succeed. The physical test run reached 851 tests with 1 skipped but failed only at `BrowseFeatureTests.testBrowseSearchDebouncesBeforeStartingBothSearchLanes` (a focused retry reproduced its provider-start count mismatch, `0` vs `2`); no P1/U2/U3 code was changed or claimed verified. R5 `#Index` is closed without code because both targets remain iOS 17.0 and `#Index` requires iOS 18; raising the target remains a separate product/migration decision.
- Performance remediation fourth-pass correction (2026-09-05): `ContentView` now keeps `PriceRefreshController.shared` as a plain reference; only the small refresh controls, attention badge and activity row observe progress, so 250 ms status publications no longer invalidate the whole tab tree. Graded v2 requests are also bounded by `JustTCGQuota.maximumPageSize` (20). Focused post-correction simulator tests pass 62/62, the generic test build succeeds, and the full suite passes 857 tests with 1 skipped and 0 failures in 24.814 s. Live SwiftUI/Instruments body and signpost counts remain unmeasured.
- Card-detail redesign S0 (2026-09-06): promoted the shared Liquid Glass surface into `AppGlass.swift`, renamed the scanner-prefixed modifiers to app-scoped names, and kept the iOS 17 fallback plus iOS 26 material branch unchanged. The simulator app build succeeds.
- Card-detail redesign S1–S6 (2026-09-06): rebuilt owned-card detail around a full-bleed hero, unified identity and accessible badges, a single price/movement surface, a bounded treatment-aware finish sheen, and one Market/History/Quantity action strip. Collection tiles and Portfolio holding/contribution rows now reuse the same badge vocabulary; the scoped instrument-key queries, chart step/gap rules, observation kinds, and collection actions remain unchanged. The simulator app build succeeds and the full suite passes 861 tests with 1 skipped and 0 failures. The deterministic CardDetail route launched, but CoreSimulatorService disconnected before screenshot capture, so the visual checklist remains pending a healthy simulator/device session.
- Card-detail visual follow-up (2026-09-06): nil remote artwork now terminates in the existing diagnostic placeholder, the pushed detail destination hides the collection tab bar so the resting identity block is not occluded, and quantity-one movement summaries no longer repeat the same dollar amount per card. The deterministic CardDetail fixtures now carry direct Charizard artwork, and the debug auto-open waits for the seeded snapshot instead of racing it. The inspected dark-mode capture shows the real hero and fully visible identity block. Full simulator suite passes 861 tests with 1 skipped and 0 failures. The clustered-data chart axis remains unchanged pending real multi-day data.
- Card-detail follow-up (2026-09-06): artwork actions now live in the navigation toolbar instead of covering printed hero content. The CardDetail fixture no longer duplicates the current price and successful check day already recorded by `addSealed`, so its chart has exactly two observations and one checked day; a DEBUG surface test pins the stored rows and `2 changed prices across 1 checked day.` summary. The settled dark-mode CardDetail capture was inspected after the cold-launch frame and shows the menu outside the artwork. Full simulator suite passes 862 tests with 1 skipped and 0 failures. Dominant-colour extraction, finish-qualified fixture data, and the clustered-data axis remain explicitly deferred.
- Card-detail deferred-item closure (2026-09-06): artwork accents are now extracted asynchronously from the existing local/remote artwork source, cached by source key, and applied to the hero backdrop without work in `body`; the DEBUG fixture now uses a catalog-resolved holo card with direct artwork so the treatment-aware finish path is exercised; and clustered price observations use their observed span plus bounded padding for the plot domain while preserving step/gap semantics. Focused chart, fixture, and accent tests pass; the settled dark-mode CardDetail capture shows the loaded hero, visible identity block, and menu outside the artwork. Full scheme suite passes 864 tests with 1 skipped and 0 failures.
- Card-detail chart accessibility follow-up (2026-09-06): x-axis tick dates now derive from the fitted plot span, short spans include date-plus-time context, and accessibility-large caps the axis at two labels; fitted charts identify that the selected range is wider than the available data. Dark, light, and accessibility-large route captures were inspected, focused chart tests pass, and the full suite remains green at 864 tests with 1 skipped and 0 failures. The simulator was restored to dark appearance and default text size.
- Card detail finish and holding controls: replaced the foil overlay, which drew a hard-edged rounded rectangle at 82% of the card's width and screen-blended it at 0.72 opacity — a translucent box sitting on the artwork, showing its own corners and lifting the art's blacks. It is now a directional band wider than the card's diagonal, masked to the card so no edge is ever in frame, soft-light blended so the sheen blooms on highlights and leaves shadows alone, with a single narrow additive specular core. Surge Foil renders three bands out of phase, Neon Ink two hue-shifted, reverse holo is masked to the border the printing actually foils. Motion was running the whole time but peaked at 3.6pt of travel on a 400pt card; it now derives from device attitude against a reference captured on appear, tracks rather than lags, and sweeps most of the card. Reduce Motion keeps the finish and rests the band at centre. Quantity moved from a menu at the bottom of the page into the identity block as a stepper, removal moved to the overflow menu, and holding total appears beside the unit price when quantity exceeds one. The artwork is inset with the card's own corner radius, edge and shadow rather than bleeding square-cornered to the screen edge, and the extracted accent is layered over the system background weighted to the top instead of a single 20% stop that was invisible on device. 864 tests, 1 skipped, 0 failures; verified in the simulator in both appearances.
- Card-detail identity block (2026-09-06): relocated printing provenance and rarity to one glance row, reduced copy condition to the most specific true description, kept quantity beside it, and disclosed all remaining metadata through a collapsed-by-default `LabeledContent` fact list. Unknown finish now becomes an actionable confidence note; treatment, graded, unclassified, and sealed branches preserve their evidence without badge clutter. Added tolerant rarity-token coverage, a local artwork accent, and Reduce Motion handling. Dark/light, expanded, and accessibility-large captures were inspected; the full simulator suite passes 864 tests with 1 skipped and 0 failures.
- Card-detail identity review follow-up (2026-09-06): rarity tokens now retain the provider's exact label while classifying only for tint, so named rarities such as `Illustration Rare` are not flattened. The glance palette now uses neutral/silver common families, gold rare, and orange-red mythic; the condition row is semibold primary text. Focused rarity coverage passes; the full simulator suite passes 872 tests with 1 skipped and 0 failures. Settled dark and light CardDetail captures were inspected and the simulator was restored to dark.
- Scan receipt layout fix (2026-09-06): the receipt's `Undo Scan` label had a large intrinsic width and no compression limit, so it beat both the name and the price for space — the price column collapsed and `$62.47` typeset one character per line as a vertical strip, which set the card's height, while the name and identifier both truncated. Undo is now an icon-only 44 pt bordered button keeping its full VoiceOver label and hint; the price is `lineLimit(1)` + `fixedSize` with priority above the title column; the 40 pt thumbnail is gone in favour of a leading green check, since at that size it could not identify a card and cost the name the width that confirms a fast scan; treatment diagnostics moved to their own full-width line. The `WholeCardScanner` DEBUG route now seeds a receipt fixture, because this surface could not previously be captured without a camera, which is how the defect shipped. Capture in `artifacts/scan-receipt-card.png`; full suite passes 873 tests with 1 skipped and 0 failures.
- Card-detail history/options follow-up (2026-09-06): the per-card history destination now captures its collection key in a stable local before building the SwiftData predicate, matching the safe query pattern used by the rest of the app; this removes the dynamic-query crash path when opening history. The artwork actions menu no longer adds a custom black circle behind its label, leaving the navigation toolbar's single Liquid Glass surface in charge. The patched CardDetail route built successfully, opened History, opened the artwork actions menu, and the full simulator suite passed 872 tests with 1 skipped and 0 failures. Direct screenshot-harness capture lost CoreSimulatorService during `simctl` output, so the loaded XcodeBuildMCP frame was inspected instead.
- Graded slab scanning review hardening (2026-09-06): vendor binding now matches company + numeric grade + qualifier, with the label used only to break stable-axis ties; slab suppression, consecutive identity, held-repeat publication, and catalog-miss verification all carry `ScanSubject`; confirmed slab framing remains sticky until the band exits; non-TAG bare numbers cannot become grades; legacy unbound graded price keys remain readable; graded Price Check refreshes cache exact vendor keys and retries unavailable states; and dismissal paths clear pending graded outcomes. The latch compatibility overloads were removed and the regression suite now exercises the subject-aware APIs directly. Focused tests, the generic iOS simulator test build, and the full simulator suite pass. Per-company slab geometry remains a shared calibration hook, and TAG/SGC calibration plus real-device slab capture remain pending hardware verification.
- Scanner pipeline and session UX implementation (2026-09-06): footer OCR now wins same-frame scheduling, tracking defaults to 8 Hz on non-OCR frames, first-plausible confirmation is pulled forward, slab-label OCR is gated, and signposts cover frame, tracking, OCR, confirmation, catalog, persistence, and success UI. Collection writes use an ordered `ScannerCollectionWriter` `@ModelActor` with value-only commit routing and honest Recognized/Added/Failed feedback. Scan keeps a five-card rail plus full session review with async undo/correction, and departure publishes known/unpriced/unresolved counts while clearing the session; backgrounding does not finalize it. Generic app/test builds pass; simulator tests and visual capture remain blocked by the locked Mac/CoreSimulatorService connection.
- Scanner pipeline review hardening (2026-09-06): JustTCG graded requests now send documented uppercase company tokens, omit unsupported TAG and malformed/named grade filters, normalize numeric grade lists, enforce the v2 `type` discriminator, and consume `grading.canonical` for Authentic display. Refresh matching normalizes stored numeric grades. Scanner finalization now has a bounded drain and per-session write fencing so late actor completions cannot contaminate a later visit. Generic build, focused contract/resolver tests, and the full booted-simulator suite pass; real-card timing and visual capture remain hardware validation work.
- Release follow-up backlog (2026-09-07): removed the dead `PortfolioHistoryMode` plumbing and centralized the remaining launch, scanner hardware, projection profiling, and graded-parser test debt in `release_followups.md`.
- Portfolio movers display redesign loop 1 (2026-09-07): contributor rows now label the right-side amount as total movement and show exact replay-derived per-card movement for consistent multi-copy holdings, with a total-only fallback when the affected quantity is unavailable or varied. Debug build and `PortfolioPhase3` screenshot capture passed; the full simulator suite passed 916 tests with 1 skipped and 0 failures.
- Collection tile plan loop 1 (2026-09-07): collection footer hierarchy, footer quantity badges, finish/treatment display suppression, target-sized remote image decoding, high-resolution collection artwork, bounded local artwork storage, and deterministic CollectionTiles QA route implemented. Debug build, focused treatment/downsampling tests, dark/light accessibility-large captures, and the full simulator suite passed 917 tests with 1 skipped and 0 failures.
- Centering keyboard dismissal (2026-09-07): guide numeric fields now track local focus and expose a keyboard-toolbar Done action that clears it, so the number pad can be dismissed while editing outer or inner guide values. Debug simulator build passed; live screenshot capture was blocked after CoreSimulatorService disconnected.
- Most valuable cards owned (2026-09-08): split per-card market price from total position value, rank the dashboard section by the former, and keep duplicate quantity obvious with the existing badge plus total and per-card values. Added focused ranking coverage and a deterministic duplicate-heavy screenshot route; the settled simulator capture shows the higher single-card price above the larger two-copy total.
- Finish lock menu (2026-09-08): replaced the flattened cross-game picker with native per-game submenus, added game-qualified collapsed summaries, and verified the `WholeCardScanner` route on the iPhone 17 Pro simulator. The initial render showed separate `Pokémon Auto` and `Magic Auto` submenu rows; each opened only its own variants, and an active two-game state announced `Pokémon Reverse · Magic Foil`.
- Finish lock global Auto follow-up (2026-09-09): made `Auto` one top-level reset action that clears every per-game lock, removed duplicate Auto rows from the Pokémon and Magic variant submenus, and labels unlocked game rows only by game. The iPhone 17 Pro simulator shows top-level `Auto`, `Pokémon`, and `Magic`; Pokémon exposes only its ten lockable variants, Magic exposes only its three, and selecting `Magic Foil` then global `Auto` restores the unlocked state.
- Documentation/artifact audit (2026-09-09): reconciled stale checklist language with the current additive market-movement and choice-time Price Check designs, recorded deterministic simulator evidence for collection navigation, movement, portfolio, Browse, centering, Price Check, and Magic treatment surfaces, and separated genuine hardware/provider/review gates into the live follow-up documents. The audit also found and fixed the missing `CollectionProjectionStore` environment injection on the `MagicTreatmentSlice4` debug route; the route now builds, launches, scrolls, and renders its receipt and catalog-detail evidence.
- Scanner cancellation recovery (2026-09-09): dismissing a variant, print-run, or identity choice now clears only that encounter's pending "Saving to your collection..." acknowledgement, so a cancelled no-write scan cannot leave the scanner latched indefinitely. Added regression coverage plus a deterministic `ScanChoiceCancellation` DEBUG route; the focused test and full 955-test simulator suite pass. The rendered capture reached the scanner but was covered by the simulator's notification-permission prompt.
- Scanner choice transition follow-up (2026-09-09): the visible "Saving to your collection..." acknowledgement now begins only at the authorized collection-write boundary, after identity/print-run/variant resolution. Recognition haptics and counting remain immediate, while choice-required scans go directly to their choice bar without a transient save banner. The gated timing regression, focused scanner tests, and full 955-test suite pass; the final `ScanChoiceCancellation` capture was inspected with clean scanner chrome and no save banner, choice, or receipt after cancellation.
- Portfolio tab redesign loop 1 (2026-09-09): implemented the mockup refresh on `portfolio-tab-redesign` with split hero currency, gated period-change badge, direction-tinted capsule range control, gradient area chart with start/today captions, horizontal best-card rail, and pill-based mover rows. The app build succeeds; simulator visual and focused Portfolio test verification are next.
- Portfolio tab redesign loop 2 (2026-09-09): settled iPhone 17 Pro captures were inspected for the full Portfolio, movers, and best-cards states; range switching and the accessibility chart surface were verified; focused Portfolio tests passed 146 with 1 skipped and 0 failures. The existing chart scrub overlay, haptics, and descriptor paths remain intact.
- Portfolio tab redesign remaining polish loop 1 (2026-09-09): restored composed VoiceOver labels for best-card tiles and the hero change badge, removed the obsolete axis-precision helper and its stale test, and added `1D` as the leftmost history range with explicit previous-day/live-endpoint coverage. The iPhone 17 Pro shows a sane two-point 1D chart and all six per-card history segments without truncation; the full Contributors sheet intentionally keeps the shared pill-only rows because its range header and movers explanation already provide the context formerly supplied by the redundant per-row caption.
- Portfolio tab redesign remaining polish loop 2 (2026-09-09): suppressed the published-history caveat for the live-only `1D` window and aligned best-card VoiceOver output with the visible movement line by omitting zero-valued per-card movement from the composed label.
- Portfolio tab redesign remaining polish loop 3 (2026-09-09): rebuilt and reran the focused Portfolio suites after the 1D caveat and zero-movement accessibility fixes; the post-fix 1D capture shows the two-point chart without the misleading “History is being recorded.” message.
- Portfolio tab remaining redesign (2026-09-09): completed the palette, value-series chart, full-bleed layout, labeled market-movement total, distributed six-range control, best-card rail, mover row geometry/dividers, direction badge, and arrow-only pill accessibility pass. Live iPhone 17 Pro captures were inspected at the PortfolioToday, PortfolioPhase3, and PortfolioMostValuable routes; the movers popover exposes Full accounting. Portfolio-focused verification passed 174 tests with 1 skipped and 0 failures.
- Portfolio tab mockup completion: implementing the remaining palette, value-chart, full-bleed layout, mover accounting, rail, and badge polish from AppScreen.dc.html; screenshot loop and focused verification pending.
- Portfolio chart fill boundary (2026-09-09): changed the AreaMark from Swift Charts' padded axis baseline to the accounting anchor value, so positive and negative fills terminate at the dashed period-start rule and cannot tint the sections below the chart. Build/run and live PortfolioToday/PortfolioPhase3 captures pass.
- Collection tile footer plan (2026-09-09): replaced variable badge wrapping with four fixed footer rows, added compact rounded/tabular prices, unpriced caveats and counts, appearance-aware finish dots, relative artwork glow, and shared 30/60 Hz finish motion. Added slab/sealed-first status resolution and focused treatment/specular coverage. Standard dark/light and accessibility-large captures were inspected; the full simulator suite passes 959 tests with 1 skipped and 0 failures.
- Collection tile follow-up (2026-09-09): motion now refuses to start and stops on Reduce Motion changes, the grid only requests motion when filtered content has a specular row, and accent extraction follows both remote artwork URLs plus stale-local fallback. DEBUG logs confirmed all four CollectionTiles fixture accents loaded; the settled capture shows the low colored halo below the artwork. Full simulator suite passes 959 tests with 1 skipped and 0 failures.
- Trust-hardening execution (2026-09-10): committed the design spec and created the adversarial benchmark template; the focused pre-change baseline passed 171 selected tests with 1 skipped and 0 failures. Implementation checkpoints follow.
- Trust-hardening UI loop (2026-09-10): beginning the deterministic `TrustCardDetail` capture with `catalogSilent`; checklist is in `docs/benchmarks/trust-provenance-ui-checklist.md`.
- Trust-hardening UI loop (2026-09-10): fixed the replay helper's missing explicit return exposed by the first UI build and rerunning `TrustCardDetail/catalogSilent`.
- Trust-hardening UI loop (2026-09-10): build passed; simulator screenshot output is being staged in `/tmp` because the sandbox rejects direct `simctl` writes to `artifacts`.
- Trust-hardening UI loop (2026-09-10): app-aware simulator capture reached the `catalogSilent` detail state; it visibly shows “Finish not published” without duplicating the finish row.
- Trust-hardening UI loop (2026-09-10): starting the `finishLock` detail capture after the simulator bridge recovered.
- Trust-hardening UI loop (2026-09-10): made the detail route target the exact seeded collection key and wait for projection readiness; the rebuilt `catalogSilent` capture now opens the intended detail and visibly shows “Finish not published.”
- Trust-hardening UI loop (2026-09-10): the rebuilt `finishLock` detail capture opens the exact fixture and shows the finish together with “Finish Lock” in the identity block.
- Trust-hardening UI loop (2026-09-10): the rebuilt `userConfirmed` detail capture shows “Holo · You confirmed” beneath the exact card identity, with no duplicate finish row.
- Trust-hardening UI loop (2026-09-10): the rebuilt `catalogSilent` scan receipt keeps the provenance line prominent in orange; the receipt also exposes the unknown finish as intended.
- Trust-hardening UI loop (2026-09-10): the rebuilt `finishLock` scan receipt shows “Reverse Holo · Finish Lock” as an attention state.
- Trust-hardening UI loop (2026-09-10): the rebuilt `userConfirmed` scan receipt shows “Holofoil · You confirmed” as the attention state.
- Trust-hardening UI loop (2026-09-10): the rebuilt routine `uniqueInCatalog` receipt stays visually quiet—no attention icon or orange emphasis—while still stating “Holofoil · Only variant printed.”
- Trust-hardening UI loop (2026-09-10): final visual pass is captured through the XcodeBuildMCP simulator workflow; the checklist covers deterministic routing, provenance/accessibility text, attention hierarchy, and safe-area layout.
- Trust-hardening verification (2026-09-10): focused trust suites pass 283 tests with 1 skipped and 0 failures; the full simulator suite passes 980 tests with 1 skipped and 0 failures on the final rerun; the compile-only simulator build also passes. The manual 150–300-card adversarial benchmark remains intentionally not executed and is recorded in `docs/benchmarks/trust-adversarial-benchmark.md`.
- Browse screen loop 1 (2026-09-13): implemented the codebase-corrected Catalog root and set-directory spec with Browse kept as a Collection push destination, an all-lane search model, set rail/game fan, adaptive year-grouped set grid, local sort/filter controls, ownership progress treatment, dark-safe asset tints, and Magic SVG fallbacks. App build and focused BrowseFeatureTests pass; deterministic screenshot capture is next.
- Browse screen loop 2 (2026-09-13): inspected the final deterministic Catalog capture, confirmed the title/search/rail/game hierarchy and sealed entry point, then fixed set-list formatting and deterministic completion-sort ties. Final simulator build and focused BrowseFeatureTests pass; alternate appearance capture was unavailable after CoreSimulatorService became unstable.
- Browse screen loop 3 (2026-09-14): reran the deterministic Browse capture, inspected settled Catalog root, Pokémon set directory, search ordering, sort menu, Started filter, and Magic fallback states, and refreshed the Browse checklist. XcodeBuildMCP build and focused BrowseFeatureTests pass (22/22); the repository-wide run reached 1,163 passed and 1 skipped but still reports 45 unrelated missing-fixture/source-environment failures.
- Browse catalog remediation loop 1 (2026-09-14): fixed non-chronological set sorting/grouping, tile progress and hairline layout, dark progress/badge contrast, lazy sealed search gating, hot-path artwork/set-ordering work, rail readiness, and related accessibility/polish details. The focused BrowseFeatureTests suite passes 28/28 and the app build succeeds; a fresh screenshot attempt was blocked by a recurring CoreSimulatorService connection failure.
- Browse catalog close-out (2026-09-14): removed the lazy sealed-search trigger and stale directory mirror, restored ordered card-then-sealed search, capped fan artwork defensively, simplified recent-row ordering, and added oldest-first/Started-filter coverage. BrowseFeatureTests passes 30/30 and the iOS Simulator build succeeds. Pre-release manual pass remains: confirm set tiles announce their set name and button trait without exposing artwork/progress internals, DisclosureGroup expands and collapses cleanly, and BrowseSetBadgeFill remains legible in dark mode with tiles fitting at AX5.
- Scanning workflow review (2026-09-14): completed roadmap Slices 1–5 and Slice 6 instrumentation: invalidated identification tasks are cleared immediately, scan counter resets no longer flash, dead scanner state was removed, catalog-miss observation hops are gated, informational receipts keep the tab bar stable, and fallback-price queue cost is signposted. ScannerViewModel, CameraPreview, and catalog-miss regressions pass; the WholeCardScanner receipt capture confirms tab-bar/safe-area behavior. The XcodeBuildMCP full simulator run discovered 1,256 tests and reported 48 unrelated fixture/source-environment or signal-kill failures, so the repository-wide suite is not recorded as clean.
- Browse implementation close-out (2026-09-14): implemented the unified card/sealed Catalog search, game-level Cards/Sealed navigation, cached-credential sealed states, dated release rail, game summaries, set sorting/progress copy, missing-art fallback, and grouped Pokémon finish tiles. The prescribed Browse route built and rendered a settled Catalog root with the Collection tab selected, release rail peek, and one row per game. `BrowseFeatureTests` plus `UncoveredSurfaceTests` pass; the full target remains non-clean only in unrelated centering/fixture and scanner-environment tests.
- Browse implementation visual recheck (2026-09-14): after the final grouped-tile cleanup, the simulator briefly returned a black frame while CoreSimulatorService disconnected; a delayed capture after service recovery again rendered the settled Catalog root correctly.
- Browse audit remediation (2026-09-14): stabilized unified pagination task identity and cancellation handling, made cached sealed directories load without credentials, gated inactive card search, cached ranking/grouping hot paths, pre-sorted game-row artwork, added tile re-appearance artwork retry and grid card-count fallback, hardened Magic display identities, and completed the Browse cleanup. Focused `BrowseFeatureTests` plus `UncoveredSurfaceTests` pass; the Debug Browse build and settled iPhone 17 Pro capture pass.
- Browse audit verification follow-up (2026-09-14): corrected the sealed credential test ordering so its provider-call and error-copy assertions are independent, added regression coverage for the inactive Sealed-segment card-search gate, and verified the real `BrowseFeatureTests`, `SealedBrowseSurfaceTests`, and `ViewConstructionSmokeTests` selectors (46 tests, 0 failures). The final Debug Browse build and settled iPhone 17 Pro capture pass; the full target remains non-clean only in the previously identified unrelated suites.
- Collection header redesign (2026-09-14): implemented the Collection-scoped leading navigation row, full-collection value hero, source-aware refresh status, inline search/filter/sort controls, mixed-scope footer semantics, and Settings-based activity entry point. Focused Collection/view tests pass 43/43; dark, light, accessibility-size, and CardDetail navigation captures were inspected.
- Production defect audit pass 2 (2026-09-14): reviewed the repository against `a4375df` for real and highly probable defects; no application code, tests, schemas, or build settings were changed. The findings are recorded in `docs/audits/defect_review_pass_2.md`: six findings, five confirmed and one suspected. F01 — the shipped `UnprovenCloudRestorationReadinessSource` default makes every `openCloud`/`adoptRemoteCollection` decision terminate in `.restoringFromCloud(.failed)` without installing a session, so a clean install on an iCloud-signed-in device reaches a state whose only affordance reproduces itself; the failed attempt has already written `attachmentState = .attached`. F02 — `CollectionStorageHeadlessPreflightDependencies.production` selects `backgroundMode` from the entitlement alone, so the background refresh builds a CloudKit-mirrored container for exactly the `.neverAttached`/`.suspended` stores it then reports as `.onDevice`. F03 (suspected) — `beginPendingResolution` returns without running its operation after the caller has already cleared the pending choice. F04 — `PortfolioEpoch.establishIfNeeded` writes `initialBalance` events with no matching `CollectionActivity`, which `CollectionActivity.integrityDefects` rejects; production is masked only by a `try?`-swallowed `backfillExistingCollectionIfNeeded` running first. F05 — `InventoryLedger.quantities(from:)` retains negative nets and has no production callers. F06 — 36 of the 40 suite failures are absent-fixture failures that `XCTUnwrap` rather than skip, so the exit status cannot carry gate evidence. Build passes; the full simulator run executed 1,277 with 6 skipped and 40 failures, triaged per suite rather than in aggregate, with the three substantive failures reproduced in isolation. The documentation map, repository audit (C-09/C-10/C-11), release framework §14, ownership-ledger audit, and release follow-ups (RF-6, RF-7) were updated to point at the new audit. No physical device, entitled CloudKit container, live provider, second device, or real camera was exercised.
- Per-card price history chart plan (2026-09-14): traced why the card detail chart renders as isolated dots and recorded the plan in `docs/plans/price_history_chart_plan.md`. No code changed; nothing in the plan is implemented. Cause is coverage, not a chart bug: `allDaysChecked` joins two samples only when every calendar day between them has a `PriceCheckDay` row, those rows exist only for days a refresh actually succeeded for that instrument, and `BackgroundPriceRefresh.appRefreshTargetLimit` prices three cards per `BGAppRefresh` launch. Slice A adds a derived carried-forward bridge between adjacent segments, rendered dashed and step-end, so the chart reads as a line while keeping measured spans visually distinct from last-known ones; it introduces no sample, date, or amount, and leaves `samples`/`segments`/`hasGaps` unchanged. Slice B replaces the background count cap with an elapsed-time budget and is blocked on pass-2 F02 plus the new RF-8 device measurement. Provider history backfill was investigated and rejected for this plan: `PriceObservation`/`PriceCheckDay` are the portfolio valuation ledger, so backfilled rows would rewrite published closes; JustTCG does publish a per-day `priceHistory` array and the `include_price_history` parameter is already plumbed with every caller passing `false`, while Scryfall publishes current prices only and TCGdex exposes rolling `avg7`/`avg30`/`trend` aggregates. The documentation map, repository audit, and release follow-ups were updated to point at the plan.
- Follow-up reference wiring (2026-09-15): bound the open pass-2 findings and the per-card chart plan into the active launch plan so they cannot be orphaned when Phase 0/1 execution resumes. The launch plan gains §0.1.1 (a finding→task table: F01/F02 bind Task 4 and Task 8, F04/F05 bind Task 12, F06 binds Task 1 and Task 11, F03 has no owning task and is triaged before RC) and §0.1.2 (current plans outside launch scope, recording that chart Slice B is blocked on F02). Its §0.1 locator was corrected from `0b4ac34` to `a4375df`, §1.5 no longer repeats the "48 unrelated failures" characterisation that documentation audit C-11 marked partially incorrect, and §7 execution discipline now requires re-reading both new sections before a task is started. Back-references were added from the pass-2 audit, the chart plan, and the documentation-audit roadmap row so either document leads to the other. Documentation only; no code, tests, or build settings changed.
- Pro tab and eBay listing photos plan (2026-09-15): recorded `docs/plans/pro_tab_ebay_listing_photos_plan.md` after reading a separate local eBay Photos Flask tool and the current Pro/centering source. No code changed; nothing in the plan is implemented. The plan replaces the Centering tab with a Pro tab hosting card centering plus a new card-independent eBay listing-photo module, and ports only the tool's live path: its worker always calls `process_scans(..., use_full_frame=True)`, so contour detection, perspective warp, OCR, and Pokémon-TCG auto-naming are dead code and are not ported; the ported geometry is `create_quadrant_crops`' four overlapping corner crops at `int(dimension * ratio)` truncation, ratio 0.60 front and 0.63 back. Five deliberate divergences are recorded: the ratio throws outside `0.5...0.9` instead of being silently clamped, JPEG quality matches OpenCV's default 95, EXIF orientation is applied during the single decode (the original ignores it and would crop a rotated photo at the wrong physical corners), exports are numbered `01-Front.jpg`…`10-Back-BL.jpg` because eBay uploads in arrival order, and multi-pair batching is scheduled as Slice C rather than dropped. Outputs are native-resolution slices with no resampling: one decoded side is held at a time, `CGImage.cropping(to:)` is relied on as a non-copying view, orientation is baked by decoding through ImageIO with `kCGImageSourceThumbnailMaxPixelSize` set to the image's own longest edge, and file-size pressure is answered by stepping JPEG quality rather than dimensions. Two source facts drive required changes: `CardCenteringView` owns its own `NavigationStack` and must give it up to be pushed, and `CenteringCameraView` sets no `maxPhotoDimensions` and prefers the ultra-wide macro lens, so the capture path would silently produce ~12 MP while the library path produces 48 MP. An earlier draft's claim that `CenteringCameraView` is too coupled to reuse is corrected in the plan; it already exposes `onCapture: (Data) -> Void`. The plan is sequenced after the release candidate is certified.
- Documentation reconciliation (2026-09-15): synchronized the current documentation set with the new Pro tab plan without changing any status claim. The documentation map and repository audit gained Pro tab rows; the active launch plan's §0.1.2 open-plans table now carries the plan with a "must not begin before Task 18" constraint drawn from its own §7 evidence-invalidation rule; `review/opus-card-centering-implementation-plan.md` gained a presentation-scope note stating that the plan may move where centering is presented and add a camera configuration parameter defaulting to today's macro/`.near` capture, but may not loosen, renumber, or waive any centering requirement; and `browse_screen_spec.md`'s "do not change Centering tab structure" constraint and the audit's C-01 evidence line now name the planned rename as proposed and not implemented. Markdown links in the touched files were validated and `git diff --check` is clean.
- Pro tab and eBay listing photos implementation (2026-09-15, isolated `pro-implementation` worktree based at `523f3e2`): implemented Slices A–C from `docs/plans/pro_tab_ebay_listing_photos_plan.md`. The fourth tab is now a Pro module list; centering is pushed without a nested navigation container; the shared camera keeps its centering default while listing-photo capture selects the main wide lens and active format's maximum still dimensions; the eBay workflow captures or picks front/back data, decodes one side at a time with ImageIO orientation, preserves eligible JPEG bytes, emits native-resolution numbered full/corner JPEGs with eBay's 12 MB byte ceiling and quality step-down, and builds sequentially packaged batch folders/archives without SwiftData persistence. Added cropper/export tests plus view-construction coverage and registered all new files in the Xcode project. Focused simulator verification passes 27/27 (17 centering export, 9 cropper, 1 listing-export), and the compile-only simulator build succeeds. Screenshots were intentionally skipped at the user's request; manual, physical-device, provider, archive, and release-readiness gates remain open, and the implementation is not merged back into `main`.
- eBay listing-photo review remediation (2026-09-15, isolated `pro-implementation` worktree): applied F1–F7 from `review/ebay-listing-photos-review-plan.md`. Batch moves and archive creation now run off the main actor; export quality steps continue through `0.45`; camera max dimensions are applied after session commit and read back from the photo output; in-flight batch controls are disabled and batch start is re-entrancy-safe; EXIF orientation transcode coverage was added; both feature temp roots are swept on entry; and the dead `CenteringCameraView` configuration property was removed. The focused remediation selectors pass 14/14 and the Debug simulator build/run succeeds. F3 hardware capture, manual, archive, provider, and release-readiness gates remain open; the implementation is not merged back into `main`.
- eBay listing-photo follow-up remediation (2026-09-15, isolated `pro-implementation` worktree): fixed N1's stale archive publication after cancellation by re-checking generation/cancellation after the detached archive worker returns; fixed N3 by clearing `isPreparingBatch` on an early `processBatch` exit; and fixed N2 test hygiene by injecting the byte budget and using a small high-frequency fixture. The focused remediation selectors pass 14/14 in 12.2 seconds, and the Debug simulator build/run succeeds. Hardware capture, manual, archive, provider, and release-readiness gates remain open; the implementation is not merged back into `main`.
- Browse set-directory remediation (2026-09-15): completed the artwork fallback, checklist-backed denominator, empty-set, incremental price-sort, shared-detail cancellation, truthful price-load, completion-index ownership, and deterministic candidate-priority slices. The focused Browse selectors pass 127/127 with 0 failures; the regenerated external-SSD snapshot contains 157 entries with standard/expanded denominator parity and no `rc`/`sp`/`wp` entries. All derived data, build products, module caches, temporary files, and result bundles for this verification were redirected to the external SSD. Screenshots A8/B6 and live-provider/device measurement C7/RF-9 remain intentionally open.
- Browse set-directory remediation hardening (2026-09-15): fixed case-folded duplicate set-ID checklist reuse, one-pass ownership ranking across provider aliases, retry-triggered completion rebuilds, single price-request identity, memory-warning detail-waiter safety, and artwork candidate deduplication/data-driven parent ordering. The focused Browse selectors pass 128/128 with 0 failures; the regenerated external-SSD snapshot contains 157 entries with standard/expanded denominator parity and no `rc`/`sp`/`wp` entries. All derived data, build products, module caches, temporary files, and result bundles for this verification were redirected to the external SSD. Screenshots A8/B6 and live-provider/device measurement C7/RF-9 remain intentionally open.
- Browse set-directory sort-price cache correction (2026-09-15): fixed two defects found reviewing the second hardening pass. `BrowseCatalog.produceSortPrices` wrote back only the slots the current request covered, so the C5 first-page prefetch truncated a fully priced set's stored ordering map to one page on every cold open and re-crawled the remainder — it now merges into the stored map and carries forward only a fresh envelope, so a stale map's age is never reset without re-pricing the slots the request skipped. Its early returns on cancellation and on a task-group throw also skipped `continuation.finish()`, which would leave the set screen suspended in `for await` with the price banner stuck; the finish moved to a `defer`. Added `testNarrowerSortPriceRequestDoesNotTruncateTheStoredMap`, confirmed failing against the pre-fix write path before the fix was restored. The focused Browse selectors pass 129/129 with 0 failures on the external SSD. Plan C4 and its C6 box were reconciled. A8/B6 visual verification and C7/RF-9 provider measurement remain open.
- Browse set-directory visual close-out (2026-09-15): completed the authorized settled light/dark simulator capture at the Pokémon set directory, confirmed the A8 logo-weight/wordmark/plaque checks, HIF's non-zero `69 cards` count, CRI's `203` completion-denominator parity, and the absence of `rc`/`sp`/`wp` tiles. The same scroll session visually confirmed all eight remaining bundled-logo identities; their exact MD5s are recorded in the remediation plan. Evidence was recorded in the local-only file `artifacts/pokemon_browse_checklist.md`. A8/B6 are closed; C7/RF-9 remains open.
- Browse set-directory artwork fallback correction and final revalidation (2026-09-15): the initial A8 frame exposed SVI's dead stored `.png` derivative, so the artwork chain now tries the stored `.png`, its extensionless stem, and the explicit TCGdex `.webp` image derivative in that order, including for older downloaded overlays and inherited parent artwork. The focused Browse selectors pass 130/130 with 0 failures. The final settled light/dark `rerun2` capture shows SVI rendered normally, confirms the logo-weight/wordmark/symbol-plaque checks, HIF's non-zero count, CRI's `0/203` detail denominator, and the absence of `rc`/`sp`/`wp`; A8/B6 are closed again. The eight bundled-logo MD5 results and visual identity checks are recorded in the remediation plan. All build products, caches, temporary files, and result bundles remained on the external SSD; C7/RF-9 remains open.
- Browse artwork/cache hardening (2026-09-16): added TCGdex-only host gating for extensionless candidates, `/univ/`↔`/en/` symbol-prefix fallback, decode-before-persist with eviction/retry for undecodable legacy cache entries, and regression coverage for both invalid and valid cache bodies plus concurrent fetch coalescing. The focused Browse selectors pass 133/133 with 0 failures. A storage-controlled `xcodebuild` rerun routed `TMPDIR`, Clang/Swift module caches, DerivedData, and the `.xcresult` to the external SSD; the result is `.codex-cardscanner-build/browse-set-remediation-20260915/results/browse-artwork-hardening-20260916-external.xcresult`. The XcodeBuildMCP test-products bundle and logs from the initial run were also moved onto the SSD. No screenshots were taken in this follow-up. A8/B6 remain closed and C7/RF-9 remains open. Xcode emitted one non-failing warning that `CardFinishRenderPlanTests.swift` is in the Copy Bundle Resources phase.
- Browse artwork batch / F06 project-resource correction (2026-09-16): verified the 57-file centering corpus is tracked and fixed the duplicate PBXBuildFile/PBXFileReference UUIDs plus the dangling fixture-group reference. The simulator build succeeded and fixture-reachability and corpus-manifest tests passed. The focused selection produced 38 results: 28 passed, 9 test cases failed on known centering accuracy/invariant/performance assertions, and 1 profile-dump test was canceled; this was not a full-suite rerun. Diagnostic-dump tests wrote seven tracked outputs in the repository; exact generated versions were copied to `.codex-cardscanner-build/browse-set-remediation-20260915/results/f06-generated-diagnostics-20260916/`, and tracked copies were restored. DerivedData (including Xcode's module and compilation caches), TMPDIR, result bundle (`f06-fixture-copy-20260916.xcresult`), and preserved generated diagnostics are on the external SSD; the package-source clone path was also directed there (no package fetch was needed). No screenshots were taken. F06's missing-bundle cause is corrected; centering assertions and a complete suite baseline remain open.
- Pass-2 storage/scanner remediation (2026-09-19): implemented F01's safe local fallback and delayed `.attached` manifest claim, F02's manifest-derived headless container mode plus active-mode publication, and F03's pending-answer retention when the identification pipeline is busy. Focused iPhone 17 Pro iOS 26.5 simulator verification passes 64 storage/policy/continuity tests in Debug, the same 64 in DebugProduction with one intentional entitlement-gated skip, 20 readiness tests, and the new pending-resolution regression. Entitled-device clean-install, background-refresh, CloudKit production, archive, and full-suite gates remain open; F03 chose recoverable retry rather than a formal reachability proof.
Exact-branch evidence pass (2026-09-20, candidate `7dbaf40`): focused iPhone
17 Pro iOS 26.5 simulator selection covering scanner, Browse/UI,
collection/projection, Pokémon catalog, and Magic catalog suites executed 581
tests: 579 passed, 1 skipped, and 1 failed in
`ScannerViewModelTests/testCatalogMissVerificationStillFilesUnresolvedCard`.
The storage-safe full simulator suite used external-SSD DerivedData, module
caches, package cache, and result bundle; it executed 1,278 tests with 6
skipped and 4 failures (1 unexpected), spanning current centering,
ownership-ledger, and the scanner catalog-miss test. Result bundles are under
the external-SSD `exact-7dbaf40` directory. The earlier `a4375df` run remains
historical.
- Ownership-ledger gate close (2026-09-20, candidate `7dbaf40`): reproduced and
  fixed F04 by writing baseline `CollectionActivity` alongside each
  `initialBalance` event, fixed F05 by excluding negative reconstructed nets,
  and made source-inventory verification independent of the test runner's
  working directory. The exhaustive mutation/restart/rollback matrix passed
  105 of 106 selected tests with one intentional opt-in skip and zero
  failures. Evidence is in the external-SSD
  `exact-7dbaf40/ownership-matrix.xcresult`; simulator ownership is closed,
  while entitled CloudKit production and two-device convergence remain open.
- Collection card detail redesign (2026-09-22): restructured the detail page into
  centered artwork/identity/valuation, truthful chart, marketplace, ownership,
  and printing-details sections; added the minimum-envelope chart-domain tests;
  the external-SSD Debug simulator build succeeded. The focused chart test
  selection remains blocked by the pre-existing `CardCenteringMeasurement`
  API mismatch in `CenteringExportTests`; screenshot iteration was stopped at
  the user's request after the detail route was visibly reached.
- MEP 095 unresolved-scan messaging (2026-09-22): distinguish explicit
  provider not-found results for exact identifiers from unconfirmed matches,
  preserve the cautious reason when rows merge, and show provider-unavailable
  retry copy. The focused HistoricalTitleCapture, ScannerViewModel, and
  ScanParser selections pass 115 tests; iPhone 17 Pro iOS 26.5 simulator
  screenshots confirmed mixed-row and catalog-only copy plus combined row
  accessibility labels. No physical-device or later TCGdex publication check
  was performed.
- Guided centering repair verification (2026-10-02; uncommitted working tree
  based on `73898e8`): implemented perspective-preserving guide edits, shared
  finite/nested geometry eligibility, request-scoped diagnostics, newest-input
  fencing, and immutable export snapshots. Seven centering classes executed
  109 cases with only the latency case failing (two unchanged assertions);
  the remaining target executed 1,661 cases with seven existing skips and zero
  failures. Original automatic transform research gates remain open; independent
  reviewed annotations validate the guided path. The owner accepted latency
  deferral. Initial phone/default and maximum accessibility captures were
  inspected; toolbar crowding and preview height prompted focused UI refinements.
  Final visual/build verification continues in the
  [repair ledger](docs/audits/centering-guided-repair.md).
- Guided centering final verification (2026-10-02; same repair working tree):
  final regression selection passes 1,692 cases with seven existing skips and
  zero failures; the preceding 109-case centering selection retains only its
  unchanged latency failure. ReleaseLocal builds for both simulator architectures.
  Final phone/tablet light/dark, rotation, zoom/pan, numeric-control, and maximum
  accessibility-text captures were inspected. Native simulator confirmation,
  live edge updates, phone share-sheet presentation, and anchored iPad export
  popover were verified. Temporary appearance/text-size settings were restored.
  Physical-device test launch was blocked by a locked-device/runner connection;
  no device pass is claimed. The owner accepted latency deferral; automatic
  accuracy, actual VoiceOver/share/save, and release gates remain open in the
  [repair ledger](docs/audits/centering-guided-repair.md).
- Uncommitted-change review (2026-10-02; `73898e8` plus the repair working tree):
  fixed crossed-guide coordinate relabeling, unrecoverable coincident guides,
  double-inversion eligibility, confirmed control-route expansion, and numeric
  fields embedded in Stepper labels. Three geometry regressions were reproduced
  before fixing them. Seven centering classes execute 111 cases with only the
  existing latency case failing; the final UI/export/input rerun passes all 33
  correctness cases, with the isolated latency recheck still failing at
  1.5814/1.8764 seconds median/maximum. Final ReleaseLocal simulator build passes
  for arm64 and x86_64; project parsing, shell syntax, 202 local Markdown links,
  and diff whitespace checks pass. Final outer controls were visually checked;
  the locked Mac blocks the final accessibility-tree and incomplete inner-capture
  rechecks. Current evidence and limits are in the
  [repair ledger](docs/audits/centering-guided-repair.md).
- Production refinement B–J implementation (2026-10-03; uncommitted tree on
  `fix/october-review-boundaries` against `dd2a1e3`): separate local monthly
  spending from provider billing counts; fence batch/certificate publication;
  route catalog recovery through the original scan; refresh live Magic
  directories; display slab grades and exact vintage quotes; preserve complete
  activity snapshots on read failure; reject duplicate publisher IDs safely.
  Final signed simulator regression: 1,714 cases, 1,707 passed, seven existing
  skips, zero failures; Pokémon package: 74/74 passed. The initial full run's
  mock and edition-price defects were corrected; its centering latency case
  remains open with unchanged limits. The retry-save harness now waits for the
  task to become idle before answering. The owner deferred further screenshots,
  profiling/device/native acceptance and confirmed legal/support placeholders.
  No commit, deployment, speed improvement, or release certification is claimed.
  See the [implementation and evidence record](docs/plans/october-production-refinement-review-plan.md).

- One Piece scanner choice/UI correction (2026-10-05; `534127f` plus local
  changes): one available verified printing now resolves automatically, matching
  Pokémon/Magic's choice rule; multiple printings and supported finishes still
  ask. The bundled Shiki OP17-047 saves without either picker. Persisted singleton
  choices remain valid only after exact adapter revalidation. The remaining
  picker uses a smaller headline, stacked set subtitle, compact rounded actions,
  and two columns from three choices. Two passing simulator runs cover 118
  distinct cases (97 plus 56 overlapping); phone captures verify long titles,
  accessibility3, 61 choices and unavailable artwork. Native fixture checks
  verify Details without selection, choice 2/61 and skip. The screenshot helper
  accepts an optional capture delay for catalog preparation. Logs/captures remain
  on the external drive; no physical-device or release acceptance is claimed.

- One Piece integrated local acceptance (2026-10-05; `f40e704` plus local
  changes on `merge/one-piece-integration`): implemented the plan's next major
  slice using the full signed owner catalog and actual scanner callbacks,
  printing/finish selection and collection writer. The optional Debug route
  isolates test collection/recovery storage and starts after initial projection;
  ordinary owner launches retain their storage. Initial captures exposed startup
  projection and recovery-load races. The route now waits for readiness; shared
  recovery serializes disk reloads, defers saves and retains removals while loading.
  Full-corpus regressions verify distinct same-number UUIDs, exact mapped/unmapped
  pricing and overdue refresh, Browse/details/add, disk reopen, CSV and skip/retry.
  Nine-class regression: 315/316 passed; its monitor fixture enabled observation
  before starting Portfolio. After correcting the fixture, all five monitor cases
  passed. All 70 One Piece and 96 scanner cases passed in the broader run. Final
  Debug simulator build and helper syntax check pass. Inspected settled picker,
  Normal starter and Foil booster receipts; native recovery/details/retry and
  relaunch checks are recorded in the
  [acceptance checklist](references/one_piece_acceptance_success_checklist.md).
  Evidence remains on the external SSD. The next code slice is explicit
  supersession migration and failed-save collection evidence; hardware/provider,
  CloudKit, rights and release gates remain open. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md).
  The ready-marker loop caught an unsupported unknown-sample series; replaced
  it with OP01-999. The affected real-catalog sample regression passes for every
  route state in `Acceptance-Samples.xcresult`.

- **2026-10-05 — One Piece variants/catalog edge-case audit:** reviewed the
  retained 2,692 canonical cards and 2,745 printings across admission, scan,
  printing/finish choice, Browse, CSV, recovery and exact pricing. Fixed external
  SKU qualifier/numeric alias collisions, duplicate mappings, unanchored product
  appearances, invalid product/finish metadata, missing CSV finish, foreign
  price authority, primary-release order, older persisted printing choices and
  exact One Piece finish-lock identity. Negative cases reproduce the defects;
  full core 44/44 and offline Python 49/49 pass. The broader selected app run
  passed 389/389, including all 2,490 eligible English printings across Browse,
  recognition/choices and CSV finishes. After the final finish-lock fix, the
  affected recheck passed 204/204 (74 One Piece, 96 scanner, 34 variant), including
  the full-corpus walk again. These are separate passing selections. Evidence
  is retained on the external SSD under
  `CardScannerBuild/OnePieceVariantAudit-2026-10-05/`. Catalog statuses, permanent
  UUIDs and ownership/payload formats are unchanged; no retained rows were
  migrated. See the [edge-case audit](docs/audits/one-piece-variants-catalog-edge-cases.md)
  and [implementation ledger](docs/plans/one_piece_code_implementation.md).

- **2026-10-06 — One Piece existing-save reliability** (`230a55f` plus local
  changes on `merge/one-piece-integration`): added disk-backed real-writer
  failure/retry coverage for scanner insert/increment, same-session and relaunch
  recovery, an unrelated subsequent save, six finish-correction combinations,
  and signed catalog price-withdrawal publication. Failed writes preserve
  ownership, claims, ledger lineage, price/history and artwork; retry commits
  once. Withdrawal failure retains installed authority and manual/imported
  values. Source artwork remains available for undo. Scoped Debug hooks throw
  immediately before the normal save; no production save defect was reproduced.
  The initial compile and fixture-expectation errors were corrected. Final
  focused tests pass 5/5; the affected twelve-class Debug simulator selection
  passes 380/380 with no skips/failures, including all 80 One Piece and 96 scanner
  cases. These are separate runs with overlapping tests, not 385 distinct cases.
  Debug and generic `ReleaseLocal` simulator builds pass; the release executable
  contains arm64/x86_64, and its arm64 symbols omit the Debug failure hooks.
  All 149 checked local links and diff whitespace checks pass; no screenshots
  were required for this unchanged interface.
  Results and synthetic fixtures are on the external drive under
  `CodexBuilds/OnePieceSaveReliability-20261006/`. The owner deferred speculative
  supersession under KISS/YAGNI; the retained registry has no correction records
  or superseding printings. Next recommended acceptance slice: existing One Piece
  physical-camera scan/choice/save/relaunch. Mid-save crash recovery across two
  SQLite configurations, full storage/account, device/provider/CloudKit and
  release gates remain open. See the
  [implementation ledger](docs/plans/one_piece_code_implementation.md) and
  [priority reconciliation](docs/plans/documentation_audit.md).

- **2026-10-06 — One Piece camera acceptance preparation** (clean `3fe972a`,
  `merge/one-piece-integration`, before these evidence-document edits): built
  the ordinary signed Debug iOS app with all build data on the external SSD.
  Build and signature verification pass; original name/bundle identity and
  unchanged owner seed hash are verified. In-place installation succeeds on
  iPhone 15 Pro Max / iOS 26.6.1. Launch without review flags is denied because
  the phone is locked. Five compile warnings, no errors; no application code
  changed or tests rerun. Prepared six bounded sample records using the retained
  registry and the existing parent sample selector. All physical observations,
  existing-collection confirmation, camera/save/relaunch, offline/recovery,
  accessibility, provider and sync acceptance remain pending. No uninstall,
  data reset or collection export occurred. Evidence is external under
  `CodexBuilds/OnePieceCameraAcceptance-20261006-3fe972a/`; raw device logs and
  identifiers are not in the repository. Next: unlock/open the usual app and
  present an exactly matched owner card for the first checkpoint in the
  [camera plan](docs/plans/one_piece_camera_acceptance_slice.md); see the
  [device record](docs/plans/one_piece_device_review.md).

- **2026-10-07 — Catalog artwork, visual iteration 1:** initial simulator
  capture confirmed deliberate Magic code tiles, missing One Piece artwork
  projection and card-fan overflow. Reused real Magic card/illustration URLs,
  and constrained fan alignment. Existing regression coverage established that
  One Piece source images are review evidence by default. The owner explicitly
  requested real One Piece cards, so the owner bootstrap now opts into exact
  recorded manufacturer image URLs tied to each artwork's hash; general review
  and production defaults are preserved. One Piece does not use the nautical
  emblem. Missing-art visual QA uses a Debug-only fixture with no collection
  writes. Evidence is external under
  `CodexBuilds/CatalogArtwork-20261007/`.

- **2026-10-07 — Catalog artwork, final visual verification:** corrected the
  illustration bounds so NEW/game badges stay visible, and suppressed failed
  fan slots instead of showing gray card backs. Inspected the settled real
  catalog in light and dark, accessibility-extra-large text, the deterministic
  missing-artwork state and the repeated final dark capture. The owner catalog
  shows actual One Piece card renders; absent One Piece game artwork leaves a
  text-only row. Decorative fans hide at accessibility text sizes. The focused
  browse/One Piece/Pokémon suites passed 216 tests; a final selected rendering
  recheck passed 7 overlapping tests, and the final app build succeeded.
  `git diff --check` passed. The scoped visual/HIG checklist and screenshots
  remain on the external SSD under `CodexBuilds/CatalogArtwork-20261007/`.
  General review/production artwork defaults remain unchanged; this enables
  recorded artwork in the owner's local configuration. No physical-device
  installation or verification was performed.

- **2026-10-07 — Card detail price chart:** added currency Y-axis labels,
  subtle gridlines, smaller observation dots and horizontal scrubbing that
  updates the headline price/date. Unchecked spans show no price; release,
  cancellation and range changes restore the current display. VoiceOver
  stepping/reset actions are implemented; source timestamps can wrap. The
  focused owned/Browse chart tests pass 15/15, including recorded-step and
  unchecked-gap regressions. Inspected synthetic month, held-price scrub and
  gap captures in a separate QA Simulator; native post-release snapshots
  restore the current amount. Existing user edits and Simulator data were
  preserved. Testing concluded at the owner's request; larger-text, actual
  VoiceOver and physical-device acceptance remain unverified. Evidence is on
  the SSD under `CodexBuilds/CardPriceChart-20261007/`; scoped acceptance is in
  [the chart checklist](references/card_price_chart_success_checklist.md).
  The source audit confirms Browse-only local accumulation landed, while
  JustTCG historical series fetching/decoding never landed. Corrected
  aspirational comments and recorded the distinct provider-history slice in
  [the pricing plan](docs/plans/browse_pricing_coverage_plan.md#final-architectural-decision).
  No historical backfill, provider acceptance or release readiness is claimed.
  Final Debug simulator build passes after moving the VoiceOver reset action
  outside the chart modifier chain to resolve a compiler complexity error;
  whitespace checks pass. No additional test run was started after the owner
  requested testing conclude.

- **2026-10-07 — Startup, iteration 1:** replaced separate storage/catalog
  loading labels with one collection opening. The tab tree stays mounted but
  hidden until the first local portfolio result or an integrity defect arrives;
  subsequent replays retain the visible portfolio. The reveal uses a short
  opacity transition and respects Reduce Motion, with no minimum splash time.
  Simulator build succeeded. Visual and focused test verification are in
  progress; synthetic evidence is external under `CodexBuilds/Startup-20261007/`.

- **2026-10-07 — Startup, verified:** inspected the opening in light, dark,
  and accessibility-extra-large text, repeated the final opening capture, and
  verified the settled synthetic Portfolio route shows its value and tabs.
  The simulator build and 8 selected portfolio trust/cold-start/retained-value
  tests passed; `git diff --check` passed. Source review confirms integrity
  defects reveal the failure UI and Reduce Motion disables the reveal fade.
  HIG gate passed for this scoped change. No startup speed measurement or
  physical-device verification is claimed. Evidence and scoped checklist remain
  external under `CodexBuilds/Startup-20261007/`.

- **2026-10-07 — Opening v2, iteration 1:** implemented the supplied lock-on
  handoff plan with one app-level overlay, an honest count from the existing
  valuation pass, matching light/dark launch assets, readiness latching, fast
  handoff and Reduce Motion support. Replaced the first-pass opening views.
  Initial simulator build passed; focused tests and visual checks are underway.
  Evidence is external under `CodexBuilds/OpeningV2-20261007/`.

- **2026-10-07 — Opening v2, review stopping point (unfinished):** stopped
  at the owner's request. The v2 card/guides, captions, app-level coordinator,
  copy-count projection and matching launch assets are implemented and uncommitted.
  Simulator builds passed; the selected opening/portfolio suites executed 93
  tests with 1 skipped and 0 failures, and a later focused recheck passed 15 tests.
  Inspected light and dark/accessibility opening layouts and recorded launch
  frames. **The live Portfolio handoff remains unresolved:** a normal
  `PortfolioToday` launch stays on the opening even though storage is ready.
  Changes to container construction and scene dependency registration did not
  resolve the observed issue. Next: trace runtime/service mounting and the
  readiness reporter, then repeat the motion recordings. Reduce Motion motion,
  warm fast-path behavior, Scan bypass, tap timing and iCloud/error transitions
  remain unverified. Debuggers are detached; unrelated existing user changes
  are preserved. No physical-device readiness is claimed.

- **2026-10-07 — Opening v2, polish iteration:** preserved the owner's
  `Color.clear` bootstrap fix and overflow-safe valuation changes. Slowed the
  guide settle, staggered the ready caption, added a subtle ready outline, and
  expanded the handoff to a 720 ms ready beat plus a 480 ms reveal. Quick-ready
  launches use a shorter beat; Reduce Motion keeps a brief fade without inset,
  entry-offset or scale movement. The opening test suite passed; simulator
  motion captures are underway. This intentionally gives the ready presentation
  more time rather than claiming faster startup computation.

- **2026-10-07 — Browse reliability and One Piece sealed:** implemented on
  `merge/one-piece-integration`, base `1711b06` plus preserved local changes.
  Pokémon checklist/detail authorization now accepts active signed registry
  sets and verified bundled sets under one policy, without granting bundled
  scanner authority. Provider identity/membership and signed count checks remain;
  registry changes invalidate authority, shared provider fetches preserve virtual
  edition context, and mixed release ordering uses complete signed ordering or
  consistent bundled ranks. Cancellation/shared-waiter, stale-price fallback and
  supplemental-pricing regressions remain covered.
  Enabled One Piece runtimes now expose sealed browsing through the documented
  JustTCG mapping, injected capability gates and existing vendor directories,
  pagination, caches, artwork and request budgets. Add/Undo retains existing write
  gates; blocked saving is explicit. Exact vendor sealed variants reach batch
  repricing; raw-card pricing behavior remains covered. Typed recovery feedback
  offers Retry/Refresh Catalog appropriately and retains usable cached content.
  No persistence migration or production rollout/write-permission change occurred.
  Focused browse/checklist/One Piece/pricing tests passed **405/405**, and the final
  targeted recheck passed **95/95**, zero failures (overlapping selections).
  The final Debug simulator build passed; artifacts/results are external under
  `CodexBuilds/BrowseReliability-20261007*`. Earlier failing runs exposed obsolete
  empty-membership fixtures and a request-body-stream fixture crash; the fixtures
  were corrected before the clean runs.
  Cold-launch Browse → Pokémon → first card loaded Tropius / Pitch Black on iPad
  iOS 26.5. The exact reported installed-build card remains unconfirmed.
  Post-catalog-refresh detail loading passed deterministically; a manual live
  full-refresh route remains unverified. An opt-in Debug recorded-provider route
  with isolated collection storage verified One Piece directory → two product
  pages → detail → permitted Add/Undo (quantity returns to its prior value),
  blocked saving, and offline Retry recovery. Inspected accessibility XXXL
  directory/error layouts remain readable, with no empty vendor section on total
  failure; restored the simulator's original text size. Scoped HIG feedback review
  passes; no full VoiceOver audit is claimed. Exact sealed repricing is test
  evidence, not a live request. Live JustTCG acceptance remains open: the existing
  key was unavailable in the simulator and host keychain. Physical-device,
  CloudKit, archive and release readiness remain unverified. Current browse and
  One Piece plans and documentation reconciliation were updated; user changes
  remain uncommitted. All 363 checked local documentation links and
  `git diff --check` pass.

- **2026-10-07 — OP16/OP17 pricing gap investigation:** read-only audit of the
  owner signed payload, retained review decisions, pricing/sort UI and fresh
  public TCGCSV products/prices. The strict canonical-name match holds vendor
  number-suffixed titles: 27 missing mappings for OP17, matching the reported
  count, and 37 for OP16 versus the reported 36 (installed generation/cache not
  inspected). All have unique number-suffixed base candidates; 63 have the exact
  catalog finish and a live quote. OP16-030 is Normal in the catalog but Foil at
  the vendor and requires separate review. All 174 existing mappings validate
  against live data. Missing mappings become unresolved Retry UI; Retry cannot
  add catalog authority. Findings and focused repair direction are recorded in
  `docs/audits/one-piece-op16-op17-pricing-gaps.md`; public captures and per-card
  audit are external under `CodexBuilds/OnePiecePricingGaps-20261007/`. No code,
  signed catalog, collection or rollout changes; no simulator tests required for
  this investigation.

- **2026-10-07 — Systematic One Piece mapping repair:** audited all 2,373
  eligible ordinary-base decisions across 48 sets, then fixed the shared title
  policy for exact short/full parenthesized identifiers and hyphenated full
  identifiers. Independent printed-number, release-group, unique-product and
  finish checks remain strict. Wrong numbers, duplicate products, Alternate Art,
  Manga and other treatment qualifiers remain rejected. Added **406 mappings
  across 39 sets** (OP17 +27, OP16 +36), raising exact coverage to **2,367**.
  Fresh paced public TCGCSV captures validate all 2,367 identities and expected
  finish quotes with zero failures. Six true finish disagreements stay held:
  EB03-001, OP16-030, ST22-001, ST21-001, ST21-003 and ST21-008. No physical
  finish or ownership identity was changed to force a quote.
  Updated corpus/evidence and per-set held-reason reporting; the reusable
  `prepare_one_piece_owner_update.py` validates a mapping-only transition from
  the previous signed baseline and signs/verifies the next owner revision with
  an ephemeral review key. Bundled owner revision **2** retains the previous pin
  and adds its new public pin; local bootstrap supports that explicitly pinned
  rotation. Production rollout, collection permissions and persistence are
  unchanged. All **81 Python**, **46 core**, and **88 One Piece simulator app**
  tests pass. The initial core run exposed an obsolete 1,961-count expectation;
  it was updated for the expanded reviewed corpus before the clean recheck.
  The publication manifests agree and list exactly 406 mapping invalidations.
  The built app contains revision 2 and its pin. Verified against `0641b3a` plus
  local changes after owner commits advanced the checkout during this task.
  Accepted publication, captures, tests and logs remain external under
  `CodexBuilds/OnePieceMappingRepair-20261007/` (accepted signed artifacts are in
  `publication-r2/`). Device installation, CloudKit and release readiness are
  not established. Final Debug simulator build, 271 local documentation links
  and `git diff --check` pass. I did not commit or push.

- **2026-10-13 — Lorcana exact pricing implementation:** implemented Slice 5's
  `LorcanaPriceAdapter` for resolved and stored physical printings, with explicit
  reviewed product/finish mappings, USD aggregate scope, no name/number fallback,
  and independent pricing capability. Reused One Piece's transport/cache logic
  through `TCGCSVProductPriceSource`, with category/group isolation and preserved
  receipt times, coalescing, generation checks and withdrawal watermarks. Public
  category-71 products/prices confirm Lorcana's Normal, Cold Foil and Holofoil
  lanes; those observations do not approve physical UUID mappings. Signed
  snapshots now carry price authority so changed/withdrawn mappings invalidate
  collection/reference quotes before publication, reject in-flight receipts and
  preserve imported manual values. Older unmapped manifests retain canonical
  bytes; mappings do not change ownership keys.
  Debug build and **125 Lorcana/Lorcast tests**, including **13 new pricing
  tests**, plus **88 One Piece tests** pass. Price Check, scanner save, Browse
  detail/sort, collection refresh/relaunch and mapping withdrawal are exercised.
  Broader pricing regression: **321 passed, 1 failed, 0 skipped** out of 322;
  the unchanged Pokémon offline-Browse case fails with `unknownSet`, also when
  run alone. No full-suite success is claimed. Evidence and public-feed hash
  provenance remain on the external SSD at `CodexBuilds/LorcanaPricing-20261013/`.
  Verified at `8613a1d` on `feat/lorcana-implementation` plus local changes.
  Default source discovery remains unpriced until reviewed real physical market
  mappings are supplied; rendered/device/provider-rights, production activation,
  CloudKit and release gates remain open. Current authority is
  [the Lorcana implementation plan](docs/plans/lorcana_code_implementation.md).

- **2026-10-13 — Lorcana rendered UI loop 1:** the isolated iPhone review route
  exposed white controls on a stopped white preview and a first-save ownership
  projection that stayed empty until relaunch. Added a black preview backing,
  dark camera-chrome material, an initial loaded-projection reconciliation and
  a readiness marker for deterministic captures. Initial monitor regressions
  exposed an unnecessarily broad uninitialized-projection replay; restricting
  reconciliation to an existing loaded projection restores all six monitor tests.
  Captures and build/test results remain external under
  `CodexBuilds/LorcanaUIAcceptance-20261013/`.
- **2026-10-13 — Lorcana rendered UI loop 2:** the eight-state iPhone sweep found
  truncated finish titles, an oversized-only action labeled as artwork, and an
  inaccurate missing-card claim for incomplete physical resolution. Fixed full
  title/footer presentation, explicit singleton size labeling, printing-Details
  text contrast and neutral incomplete-lookup copy. Added first-save projection
  and compact size-label regressions. All 204 focused tests pass. A fresh iPad
  iOS 26.5 rendered first save now updates Collection and Browse ownership without
  relaunch. Accessibility-size capture exposed further mode/finish truncation;
  the subsequent final loop completes that Dynamic Type layout replay.
- **2026-10-13 — Lorcana rendered UI loop 3:** inspected all eight final fixture
  states on dedicated iPhone 17 Pro and iPad Pro 11-inch M4 iOS 26.5 simulators.
  Default light and accessibility-extra-large dark layouts pass the bounded
  printing/finish review; the phone scroll reaches both sizes and finishes.
  Exercised Standard/Foil save, immediate scan Undo, repeated-card suppression,
  iPad first-save Collection/Browse projection, Browse Normal add/Undo, persistent
  review ownership and unresolved recovery/retry. Final current-source regression
  passed 204/204 with zero failures/skips; a QoS warning is recorded. Updated
  [the implementation plan](docs/plans/lorcana_code_implementation.md) and
  [UI checkpoint](docs/research/lorcana-ui-review.md), retaining captures/results
  on the SSD at `CodexBuilds/LorcanaUIAcceptance-20261013/`. Real corpus,
  camera/device/VoiceOver interaction, live mapped pricing, production activation,
  sync and release acceptance remain open. No commit or push was made.
- **2026-10-13 — Lorcana live pricing loop 1:** owner authorized public online
  evidence for mapping review. Inspected the publisher's Hades footer/artwork,
  official standard/oversized gift-set package and the distinct oversized market
  image; retrieved category-71/group-22937 products/prices with receipt hashes.
  Added a bounded public-reference local seed with stable app UUIDs and explicit
  Normal/Cold Foil mappings for ordinary Hades; oversized stays unmapped in this
  slice. Added the isolated `LorcanaPricingReview` route, expiring seed-bound live
  test opt-in and existing-workflow acceptance replay. Build-for-testing passes;
  the first rendered choice screen correctly identifies public reference review
  and separate storage. Live/regression results remain in progress on the SSD at
  `CodexBuilds/LorcanaLivePricing-20261013/`; physical packets and production
  defaults are not promoted by this source review.
- **2026-10-13 — Lorcana live pricing loop 2:** actual URLSession/provider
  acceptance passed across the existing Price Check, scanner, Browse, collection
  refresh, relaunch/cache receipt and withdrawal paths. Observed ordinary Hades
  Normal/Cold Foil at $0.19/$0.35 USD aggregate; oversized stays unavailable.
  Initial finalized bundle passed all 86 selected cases; the evidence-anchor
  corrected final replay logs 86 passes; final bundle confirmation follows below. Removing
  the test opt-in produces one expected skip with zero failures. Rendered phone
  Collection/Browse prices, withdrawal without ownership loss, restored refresh
  and independent unpriced oversized all pass. Tablet choice render is inspected;
  automation taps did not advance it, so no tablet pricing interaction is claimed.
  The [public-reference checkpoint](docs/research/lorcana-pricing-review.md)
  records sources and scope; final captures/results remain external.
- **2026-10-13 — Lorcana live pricing loop 3:** final evidence-corrected seed
  build and `live-final.xcresult` pass, verified with `xcresulttool`: 86 passed,
  zero failures/skips, two internal QoS warnings. Xcode finalized the bundle
  roughly ten minutes after case completion. Rendered Normal Price Check shows
  $0.19 plus provider/receipt time and leaves the two Foil ownership rows intact;
  final Collection shows standard $0.35 and oversized unpriced/excluded from the
  total. Mappings and storage remain scoped to `LorcanaPricingReview`; the live
  opt-in is removed and Collection mode restored. Updated the implementation
  plan, source/provider review, documentation map/audit and external capture
  manifest. All 199 checked relative links, JSON/shell syntax and diff whitespace
  pass. Broader mappings, physical packets/device/camera/VoiceOver, production
  rights/keys/activation, sync and release remain open. No commit or push made.
- **2026-10-13 — Lorcana normal rollout loop 1:** owner requested ordinary-app
  pricing and fast production rollout using public sources. Added an offline
  exact-join builder and persistent app UUID ledger: 1,616 mapped ordinary
  printings / 3,232 Normal/Cold Foil lanes across expansions 1–8, retaining the
  existing unpriced oversized Hades record. Fifteen additional rows stay held.
  Normal app registration now composes reviewed physical/pricing/import/write
  authority with the existing discovery/Browse/sealed adapter; source aliases
  cannot authorize ownership and snapshot mismatches fail closed. Generation
  follows both reviewed metadata and discovery/release presentation. Twelve
  Python checks and final build-for-testing pass. Multi-set live/regression and
  normal Browse rendered acceptance are in progress on the SSD under
  `CodexBuilds/LorcanaNormalRollout-20261013/`. No commit, push or release made.
- **2026-10-13 — Lorcana normal rollout acceptance:** finalized bundles confirm
  260/260 scoped pricing/catalog/ownership/activation/One Piece cases, 100/100
  Lorcana/Browse cases, then 66/66 Browse cases after the final rendered fix;
  zero failures/skips, overlapping selections. The first two have three internal
  QoS warnings each. Twelve Python builder tests, resource/hash/UUID validation,
  final Debug build-for-testing, generic simulator ReleaseLocal build, shell
  syntax and diff whitespace pass. Actual normal-runtime live transport returns
  16 exact Normal/Cold Foil quotes across eight expansions; eight saved foil rows
  refresh through the common worker. Removed the expiring live opt-in. Normal
  iPhone Browse displays Ariel's separate $0.13/$0.75 observations, existing
  finish choice and ordinary Collection save/quote/refresh; relaunch retains
  ownership. Fixed held details offering Add and misleading price retries;
  unsupported Fru Fru now shows unavailable/review copy with Add disabled.
  Native Device Hub controls resolved the iPad semantic-tap automation issue;
  normal split-view search/detail shows both quotes and the existing popover
  saves one Normal copy, immediately visible in Collection at $0.13 and retained
  after relaunch. A redundant relaunch accidentally invoked the default `/tmp`
  Debug build and exited 75 with an internal Xcode IDE failure before installation;
  corrected to reuse the tested SSD binary. Current plan, documentation
  map and audit now supersede older default-unpriced/isolated-only claims for
  1,616 mapped ordinary printings while preserving unsupported inventory. The
  earlier Pokémon `unknownSet` failure and physical-device/camera/VoiceOver,
  mixed-client CloudKit, publication/asset-rights and archive/release gates remain
  separate. Receipts, reports, screenshots, logs and results are external under
  `CodexBuilds/LorcanaNormalRollout-20261013/`; no commit, push or release made.
- **2026-10-13 — Lorcana relaunch refresh follow-up:** normal iPad relaunch
  revealed a shared presentation defect: an empty automatic pass can stay idle
  throughout and finish without notifying the small refresh observers. Published
  queue ownership so completion clears the indicator, without changing provider,
  freshness or queue policy. Added a meaningful idle-to-idle observer regression.
  Final phone/tablet relaunch retains normal/foil ownership and prices with a
  clean indicator; explicit iPad refresh returns prices already current. Full
  retained-source generator replay reproduces the bundled market catalog and
  UUID ledger exactly, including 15 held joins. Debug build-for-testing and
  arm64 ReleaseLocal build pass. Post-fix case logs show 239 passed, zero failed,
  two expected live-opt-in skips across 241 selected cases. Bundle finalization
  was initially pending; `xcresulttool` now confirms Passed with those exact totals
  and one internal QoS warning, about ten minutes after case completion. The
  direct architecture CLI flag was rejected before building, then
  corrected to supported ARCHS/ONLY_ACTIVE_ARCH build settings. The existing
  broader Pokémon failure and physical/device/sync/release gates remain separate.
- **2026-10-13 — Lorcana production-check follow-up:** fixed the stale Pokémon
  supplemental-pricing fixture by including its exact card in the set; all 25
  Pokémon TCGCSV cases pass without weakening the production membership guard.
  Finalized storage/schema/forward-compatibility/Lorcana selectors pass 140 cases,
  zero failures, three expected hardware/live opt-in skips and zero warnings;
  shell schema audit passes. Actual generic-iOS unsigned Release and development-
  signed ReleaseLocal archives succeed. Strict signature verification succeeds
  outside the sandbox (the unchanged archive had a sandbox trust error).
  Development export succeeds with the existing automatic profile and no portal
  updates/uploads; initial manual export settings correctly rejected that managed
  profile. Archive/IPA catalog bytes match the checkout, with 1,617 physical
  records, 3,232 mapped lanes, matching discovery SHA and privacy manifest.
  Found an impossible `nil` enum pattern in the existing finish chooser; `.opaque`
  now displays full Lorcana footers. Separate final simulator build and inspected
  initial/final phone/tablet captures show `23/204 EN 1` with intact controls and
  layout. Final signed iOS archive, strict verification and development IPA export
  pass with unchanged catalog hashes and the footer correction; five unrelated
  source warnings plus App Intents metadata extraction remain. Finalized full results
  finish 2,200 cases: 2,186 passed, two failed and 12 skipped. Corrected a second
  stale test expecting Lorcana sealed Browse to throw: it now verifies all 177
  bundled products without JustTCG transport and retains unknown-game rejection.
  Finalized targeted replay shows 276 passed, one failed and zero skipped across
  277 cases; all 77 JustTCG contract cases pass. Centering timing reproduces with
  no competing builds (median 1.663s/max 1.955s vs 0.8s/1.5s limits), so its
  existing app-wide performance gate remains open; budgets/algorithm unchanged.
  The targeted bundle has two internal QoS warnings; the full bundle has five
  QoS/SwiftUI view-state diagnostics and finalized about nine minutes after case
  completion. Both summaries are verified with `xcresulttool`. Updated the implementation plan, legal draft, documentation
  map/audit and new production checkpoint. Current 1.0 sync is unavailable, so
  live CloudKit gates are deferred to enabling sync rather than required for
  on-device Lorcana. Physical cards are unavailable and the paired phone was
  locked; no device installation/camera acceptance is claimed. Website-only
  privacy text, missing support route, provider/asset confirmation and distribution
  remain open. Evidence stays external under
  `CodexBuilds/LorcanaProductionChecks-20261013/`; no commit, push or release.
- **2026-10-18 — Catalog set scrolling/navigation follow-up:** replaced the
  game, set-directory and set-card navigation search drawers with native text
  fields in each screen's top safe-area inset, removing the shared search
  presentation dependency. Set cards now use a stable outer VStack around the
  existing lazy card grid so loading-to-content layout does not depend on lazy
  header estimation. The original intermittent failure did not reproduce in
  the initial simulator sequence; the revised build shows the complete header
  at rest and after returning to the top. Verified Lorcana search, Back while
  focused, immediately responsive Catalog taps/reopening, and the filtered
  Pokémon directory-to-set route on iPhone 17 / iOS 27.0 Simulator. Debug build
  succeeds; all 8 BrowsePaginationRenderTests pass, including the new delayed
  loading/scroll-origin regression. Existing compiler warnings remain. Final
  reopened-set screenshot inspected; evidence is external under
  `CodexBuilds/CatalogScrollFix-20261018/`, with the local checklist in
  `artifacts/catalog_navigation_checklist.md`. No physical-device verification,
  commit, push or release is claimed. Existing and concurrent user changes
  were preserved.
- **2026-10-18 — Reproduced and fixed normal-launch Catalog safe-area loss:**
  user screenshots showed search behind the status bar and clipped card-detail
  artwork. Reproduced on iOS 27 Simulator only after starting on Portfolio and
  switching to Collection before Plus → Magic; the earlier direct-Collection
  checks missed this path. The closed Collection inspector installs a UIKit
  split wrapper around the phone stack and loses pushed content's safe-area
  layout/touch handling in this lifecycle. Compact/unspecified-width filters now
  use a sheet; regular-width filters retain the inspector. Collection chrome,
  navigation and catalog behavior otherwise remain unchanged. New inactive-tab
  navigation regression passes with the fix and fails when restoring the old
  inspector (search minY 19.67 vs required 106 points, on first push and reopen).
  Restored correct code; final suite passes 11/11 Browse/detail render tests.
  Direct touch events verify normal launch → Collection → Plus → Magic → card
  detail → Back → Catalog → Pokémon → Sets → set, scrolling back to its complete
  header, then returning to Collection and opening/closing filters. Inspected
  before/after captures and local checklist; external evidence remains under
  `CodexBuilds/CatalogScrollFix-20261018/`. Optimized signed ReleaseLocal iPhone
  build, strict signature verification, in-place installation and normal launch
  succeed; no uninstall or data reset. Owner confirmation of physical navigation
  remains distinct from install/launch success. No commit, push or release.
- **2026-10-18 — Card detail holo bounds:** removed the flexible artwork stack
  and outer fixed aspect ratio that let the sheen and border extend above and
  below the fitted card. The finish is now an overlay of the naturally sized
  artwork; absent artwork keeps a card-shaped placeholder. Debug simulator
  build and focused finish-plan/detail-render tests pass. Inspected initial
  and final settled holo-card captures on isolated iPhone 17 / iOS 27 Simulator;
  no bands, cropping, or toolbar/content overlap. Evidence is external under
  `CodexBuilds/CardArtworkBounds-20261018/`; local checklist is
  `artifacts/card_artwork_bounds_checklist.md`. Preserved concurrent edits.
  No physical-device verification, commit, push, or release.
- **2026-10-18 — Individual-card provider history** (local changes over
  `a0c707e`): collection and catalog details now request JustTCG's full supported
  trailing year of history for the exact printing/finish or graded listing.
  One Piece and Lorcana consume reviewed mappings from the active catalog.
  The continuous linear chart and range movement use provider prices rather
  than ownership dates or local check days. Separate persistent caching retains
  older points for ALL, preserves history when raw vendor handles resolve,
  and returns the complete merged series to concurrent viewers. Portfolio
  observations/check days, inventory events and closes are not backfilled.
  Final focused iPhone 17 / iOS 27 simulator run: 96 tests passed, zero failures;
  provider v1/v2 contracts, exact-listing isolation, pre-acquisition dates,
  cache merge/concurrency, range/scrubbing and module mapping tests are covered.
  Evidence: external SSD `CardScannerBuild/DerivedData/Logs/Test/` result
  `Test-TradingCardScanner-2026.10.18_08-03-06--0600.xcresult`. Main, empty and
  retry/error simulator states were rendered and inspected using synthetic
  provider-shaped history; checklist: `artifacts/card_market_history_checklist.md`.
  The September rejection of provider history is archived and superseded in
  the current chart authority and documentation audit. All 208 affected local
  documentation links and `git diff --check` pass. Existing user changes were
  preserved. No live-provider acceptance, physical-device install, commit,
  push, archive or release claim.
- **2026-10-18 — Collection detail quote consistency:** the default headline
  now uses the same `PriceDisplay` as ownership value and collection totals,
  instead of replacing it with the newest JustTCG history point. Quote source
  and timestamp are visible; historical movement and timestamps are grouped
  and labeled as history. Removed the Magic-only screen restriction on exact
  marketplace links, reusing the existing cross-game link builder. Debug
  simulator build and 27 focused tests pass (14 link, 13 chart-model). Inspected
  populated-history and empty/error captures on isolated iPhone 17 / iOS 27;
  the synthetic $342 quote remains separate from the historical series and
  equals the one-copy holding value. Evidence: external SSD
  `CodexBuilds/CollectionQuoteFix-20261018/`; checklist:
  `artifacts/collection_quote_fix_checklist.md`. Fresh simulator startup needed
  a settled recapture; an unrelated existing catalog-unavailable banner was
  left unchanged. Documentation links and diff whitespace checks pass. No
  hardcoded user price, physical-device installation, commit, push or release.
- **2026-10-18 — Scanner confirmation placement:** moved passive saving/add
  feedback below the top controls, leaving the footer reading area clear while
  the recent-card rail and session review remain at the bottom. Explicit choices
  retain their existing lower action surface. Camera/recognition geometry is
  unchanged. Added a DEBUG-only 38-card session fixture with no collection writes.
  Simulator build passed; inspected the standard-size 38-card layout on a
  dedicated iPhone 17 / iOS 27 simulator. Evidence: external SSD
  `CodexBuilds/ScannerFeedback-20261018/`; checklist:
  `artifacts/scanner_feedback_checklist.md`. Accessibility-large exposed existing
  title compression and session-control overlap, recorded as unresolved limits.
  Simulator camera guides are absent without live camera input; no physical
  camera alignment, device installation or release claim. Concurrent scanner
  routing/test changes were preserved. Whitespace validation passed.
- **2026-10-18 — Cards Added quantities:** added period-scoped acquisition
  counts from the same replay as added value, exposed each card's copy count
  visually and to VoiceOver, and clarified that displayed amounts are totals.
  Delayed first prices do not count as new copies. The 67 focused replay/history
  tests passed, including changing prices, disposals, undo, and range boundaries.
  Inspected standard light and accessibility-large dark simulator captures;
  quantity labels remain readable and scroll above the tab bar. Initial route
  captures needed additional startup time. Fixed the DEBUG fixture's sealed-key
  check after relaunch exposed repeated sample additions. Final fixture rebuild
  passed; inspected the clean dark-mode capture showing 3 copies at $126.75
  plus 1 copy at $39.39 reconciling to $166.14. HIG gate PASS; no new prompts
  or navigation changes. Evidence on external SSD:
  `CodexBuilds/PortfolioReview/CardsAdded-20261018/`. Concurrent scanner changes
  preserved; no physical-device or release verification claimed.
- **2026-10-18 — Cards Added search:** added native search scoped to the frozen
  period's cards, matching name, set, number, and variant. Search reports the
  matching count and a period-specific empty state. Simulator build and
  whitespace checks passed. Inspected the rendered native search field and
  period contents; source confines filtering to `result.additions`. Simulator
  automation reported successful taps/types without UI changes, then timed out
  after restarting the isolated simulator, so interactive typing/clearing and
  filtered-state screenshots remain unverified. No physical-device claim.
  Evidence: external SSD `CodexBuilds/PortfolioReview/CardsAddedSearch-20261018/`.
- **2026-10-18 — Scanner band and disclosures:** supersedes the earlier scanner
  confirmation placement above. Recent scans/session review and needs-attention
  now live in separate, initially collapsed disclosures at the top. Other scan
  controls and guidance also stay above the footer band; the name/price receipt
  sits below it, using the preview's rendered bounds and a 12-point gap. Camera
  ROI and production conversion are unchanged. Standard-size captures show a
  38-card session and five attention items without footer overlap; expansion
  reveals the rail and review actions. Simulator Debug build and whitespace
  validation pass. Large text wraps the receipt name within a bounded scroll
  surface, but automated swipes did not prove access to offscreen price/Undo;
  recent-scans collapse automation also hits child content. Needs-attention
  expansion and collapse are verified. The other checks remain
  explicit verification limits, not passing interaction claims. Evidence:
  external SSD `CodexBuilds/ScannerBandLayout-20261018/`; local checklist:
  `artifacts/scanner_band_layout_checklist.md`. Preserved concurrent changes.
  No physical-device installation, live-camera alignment or release claim.
- **2026-10-18 — MEE Basic Energy recognition and exact catalog identity:**
  explicitly onboarded denominator-free MEE through a rules-2 Energy descriptor
  and a separate scan namespace, preserving expansion denominators and old
  identities. TCGdex still has only 001–008; reviewed public product records
  supply 009–016 with explicit secondary IDs, exact artwork, Holofoil-only price
  joins, and generic anniversary stamp metadata. Psychic 013 maps to TCGplayer
  713252; Darkness 015 maps to 713254. Bounded checklist regeneration preserves
  every original primary row and produces 16 numbers / 24 slots. Catalog package
  75 passed; final focused Simulator batch 275 passed after correcting fixture
  access (first batch: 3 access failures). Exactly two app builds; no interactive
  Simulator review. Original photo inputs were unavailable, so photo OCR and
  live-camera acceptance remain open. Signed remote activation still requires
  a release including the explicit override; no publication, personal-device
  run, commit or normal-collection mutation. See
  [MEE evidence and commands](publisher/mee-energy-evidence.md).
  Final audit then added an Energy-only exclusion to historical fraction
  matching and regression assertions for false /8 identities. Both app-build
  slots were already used; final guard syntax parsing and diff checks pass,
  but its new assertions were not rerun. The 275-pass result precedes that
  final guard and does not certify the final source in Simulator.
- **2026-10-20 — Unused-code cleanup:** removed the 11 owner-approved
  declarations listed in the [documentation audit](docs/plans/documentation_audit.md)
  after reconfirming no app or test callers. The six source files lose 259 lines;
  active helpers and archived documentation remain intact. Base: `main` at
  `c695da8` plus existing local pricing/history work, preserved throughout.
  A reference scan across 309 app/test Swift files finds none of the removed
  names. Xcode Debug `build-for-testing` for the `TradingCardScanner` scheme on
  the iPhone 17 iOS Simulator destination succeeded, compiling both app and test
  targets with signing disabled. Tests were not executed. Concurrency warnings
  were reported in scanner/storage code outside this cleanup. Build artifacts:
  external SSD `CodexBuilds/DeadCodeCleanup-20261020/`, including
  `Compile.xcresult`; command output: `/tmp/trading-card-dead-code-build.log`.
  Updated-document links and `git diff --check` pass. No physical-device,
  provider, CloudKit, archive, or release-readiness claim.
- **2026-10-20 — Workflow source review, in progress:** reviewed CSV parsing,
  import confirmation, durable per-row writes, interruption/retry, collection
  export, and listing-photo selection, preview, processing, archive, Photos save,
  and cleanup paths. File preparation now restores a pending additional-copy
  import's operation salt before counting completed entries and fences its
  result against collection-storage replacement. Batch pair edits now invalidate
  thumbnail requests before an export directory exists, preventing an old
  request from overwriting swapped front/back previews. Scanner tracing covered
  identification routing, printing/run/finish choices, duplicate authorization,
  collection commit, interruption, undo/correction, and Price Check routing.
  Pending answer requests now remain recoverable until write authorization;
  cancellation before that boundary files them to Needs attention, while
  authorized writes remain excluded. Updated the CSV resume regression and
  authored scanner boundary regressions. Source/diff inspection only; no builds,
  tests, or simulator runs, as requested. This is a checkpoint, not completion
  of the whole-workflow review: finish scanner/catalog/recognition internals,
  collection editing/history/artwork and deletion, Browse/catalog activation,
  foreground/background pricing, portfolio/history/reconciliation, storage
  bootstrap/switching/sync recovery, and centering analysis/export before closing
  the goal. No runtime, device, provider, CloudKit, or release claim.
- **2026-10-20 — Workflow source review, collection and Browse continuation:**
  traced collection filters/projection, quantity editing, activity finish
  correction, removal/restore, local artwork writes and cleanup, and delete-all
  entry points. Consolidated market-history identity changes and Retry into one
  cancellable task in both detail surfaces; cancelled requests can no longer
  overwrite the next chart's cached data, results, error, or loading state.
  Continued through Browse search/pagination, set pages, raw/graded/sealed adds,
  undo, and signed-catalog transport/storage/publication. Sealed cache-miss
  continuations now recheck request ownership before publishing offline state
  or beginning a provider request. Pokémon and Magic startup callers share and
  await the complete persisted load. Pokémon publishes only increasing
  revisions after the persistence await and computes change events from its
  actual published predecessor; registry and revision startup reads use one
  stored-release snapshot. One Piece recovery now validates cached revisions
  and transitions against the bundled fallback, preventing an app update's
  newer bundled catalog from being replaced by an older saved release.
  Authored regression coverage for concurrent startup/activation and newer
  bundled fallback recovery; none was executed. All verification remains
  source/diff inspection, with `git diff --check` passing. No builds, tests, or
  simulator runs. The goal remains open for the scanner/recognition internals,
  catalog cache/provider details, pricing/background refresh, portfolio/history
  reconciliation, storage bootstrap/switching/sync recovery, and centering
  analysis/export passes; these changes do not certify runtime or release gates.
- **2026-10-20 — Workflow source review, pricing continuation:** traced refresh
  target construction/staleness, catalog fetch batching, mapped/free/paid price
  lanes, finish/condition matching, graded resolution/binding, fresh-context
  checkpoints, quote/identity caching, pacing/quota/cooldowns, queue suspension
  and foreground/background handoff. Label-only slab grades such as Authentic
  can now reach graded refresh instead of being stamped unsupported. A failed
  graded checkpoint now discards its staged progress counts with its writes,
  preventing a later save from counting rolled-back prices. Background work
  reports target-build failure to iOS after settling any durable portfolio
  work. JustTCG and Scryfall reject nonfinite Retry-After seconds rather than
  keeping an infinite cooldown. Direct Scryfall card lookup now rejects a
  response whose printing ID differs from the requested ID, protecting refresh
  and metadata callers at the service boundary. Authored regression cases for
  label-only graded refresh, malformed cooldown values, and direct Scryfall
  identity checking; none was executed. Source/diff inspection only;
  `git diff --check` passes. No builds, tests, simulator runs, commits, or
  runtime/release claims. Remaining review: scanner/recognition internals,
  catalog cache/provider details beyond the pricing path, portfolio/history
  reconciliation, storage bootstrap/switching/sync recovery, and centering
  analysis/export. The whole-workflow goal remains active.
- **2026-10-20 — Workflow source review, portfolio/history continuation:**
  traced bulk ledger/evidence snapshots, price-observation reconciliation,
  forward replay and attribution, daily-close publication/revisions, history
  range accounting, and chart/headline presentation. Currency hero values now
  split at the locale's decimal separator, preventing grouping periods from
  splitting German-style values. Same-day Undo collapsing respects the replay
  cutoff, preserving ownership before a later Undo. Synced native-currency
  price transitions now reach local observations, so a USD-to-EUR change is
  explained as loss of USD priceability rather than leaving replay on the old
  USD value. Authored regression cases for localized rendering, before/after
  Undo cutoffs, and synced currency transitions; none was executed. Verification
  is source/diff inspection only; `git diff --check` passes. No builds, tests,
  simulator runs, commits, or runtime/release claims. The audit remains active
  for the remaining portfolio ledger/bootstrap details, scanner/recognition
  internals, catalog cache/provider details beyond pricing, storage
  bootstrap/switching/sync recovery, and centering analysis/export.
- **2026-10-20 — Workflow source review, ownership and storage continuation:**
  completed the portfolio ownership pass through ledger append/deduplication,
  correction and inverse operations, collection Undo lineage, quantity repair,
  and epoch/initial-sync baseline establishment. Traced storage startup through
  store discovery and legacy adoption, manifest/sidecar validation, account and
  anchor policy, attachment confirmation, restoration probes/checkpoints,
  local fallback, headless reuse, session-generation publication, and recovery
  UI. Both fresh-store and existing-store anchor claims now recheck bootstrap
  generation immediately after awaiting the claim, preventing a superseded
  failure or conflict from replacing a newer session's state. Authored an
  unrun regression case that completes a newer retry during each claim path
  and verifies the older failure cannot replace its ready state. Source/diff
  inspection only; `git diff --check` passes. No builds, tests, simulator runs,
  commits, or cloud/runtime/release certification. The goal remains active for
  scanner/recognition internals, remaining catalog cache/provider details, and
  centering analysis/export.
- **2026-10-20 — Workflow source review, scanner recognition continuation:**
  traced camera start/stop and recovery, OCR cadence and frame processing,
  footer/title/label evidence, physical-card latch and explicit repeat permits,
  spatial exit tracking, modern/historical parser arbitration, and the shared
  catalog lookup/printing-choice boundary; continued into Pokémon provider and
  historical identity resolution. Failed Vision or malformed-buffer passes no
  longer feed synthetic empty-band observations into duplicate protection:
  failures clear partial confirmation/evidence windows while retaining the
  consumed-card latch and established slab identity. This prevents an OCR
  outage from counting as proof that a stationary card left. Authored an unrun
  regression case for clearing partial confirmation while retaining consumed
  identity through sustained failures and recovery. Source/diff inspection
  only; `git diff --check` passes. No builds, tests, simulator runs, or commits.
  Remaining audit: game-specific recognition/resolution and catalog caches,
  then centering analysis/export. The whole-workflow goal remains active.
- **2026-10-20 — Workflow source review, recognition/catalog continuation:**
  continued through One Piece and Lorcana footer recognition, verified-printing
  choices and acquisition checks, Magic modern/child-set/historical resolution
  and exact hydration, Pokémon historical/offline resolution, and resolved-card
  disk-cache loading, expiry, persistence, and invalidation. Pokémon offline
  loads now carry an invalidation generation and join the replacement load
  rather than allowing a canceled older load to republish stale entries.
  Set-based resolved-card invalidation now loads the disk cache before removing
  entries, so activation cannot miss saved entries in a cold cache instance.
  Authored an unrun regression case that writes a complete cache entry,
  invalidates it from a fresh instance, and checks another fresh instance still
  misses it. Source/diff inspection only; `git diff --check` passes. No builds,
  tests, simulator runs, or commits. Centering analysis/export and the final
  workflow-coverage audit remain; the goal stays active.
- **2026-10-20 — Workflow source review, centering and completion audit:**
  traced centering image/file/camera input, analysis-generation ownership,
  orientation/downscaling, outer/inner candidate selection and confidence,
  coordinate mapping/rectification, manual guide edits and confirmation,
  ratios/warnings, and snapshot-based image export. The shared still-camera
  controller now matches callbacks to their AVFoundation photo request IDs and
  checks the main-actor lifecycle before publishing either image data or a
  capture error. A late callback after stop/restart can no longer consume a
  newer capture or publish an old image into centering/listing photos.
  Compared the app's Portfolio, Collection, Scan, and Pro routes plus Settings
  actions against this review's workflow entries: scanner intake/questions/
  recovery/Price Check; collection editing/history/artwork/deletion; Browse
  raw/graded/sealed acquisition; CSV import/resume/export; listing-photo
  preparation/export; catalog recognition/resolution/activation/caches;
  foreground/background pricing; portfolio ledger/replay/history; storage
  startup/identity/account transitions/recovery; and centering/export are all
  covered at the source level. Re-read the accumulated implementation and
  regression diffs and checked changed async call sites. No further
  high-confidence concrete findings remain from this review. `git diff --check`
  passes. The requested source-only workflow audit is complete; all authored
  regression cases remain unrun. No builds, tests, simulator runs, commits,
  device/provider/CloudKit validation, or runtime/release certification.
- Workflow source review (2026-10-20; HEAD `0c04c63` plus preserved local work):
  traced major app workflows and catalog publication. Fixed photo retry in
  listing/centering, CSV preparation ordering and stale import errors, and
  Magic publisher pointer rollback. Source/diff and local-link checks only;
  no builds, tests or simulator runs, per request. No runtime acceptance claim,
  commit or push. [Coverage and repairs](docs/release/workflow-source-review-2026-10-20.md).
- **2026-10-20 — Yu-Gi-Oh source integration and corrected safety model:**
  started from clean `main` at `81a6f2c`, fetched and compared reviewed plan
  `fd917fd`, and implemented the bundled catalog builder, recognition module,
  generic supplemental OCR, printing/edition resolution, exact TCGCSV pricing,
  Browse/import/collection adapters and Xcode registration. Edition evidence
  retains contradictory positives independently of illegibility through
  confirmation, retry, record re-filing, recovery merges and tagged persistence;
  physical exit/new encounters clear the partial accumulator. Bare EDITION and
  ambiguous Limited fragments never become First. Product-specific physical
  edition support/completeness is separate from observed price lanes; unknown
  coverage cannot be bypassed by locks or singleton resolution. Valid reviewed
  mappings can discover later prices without a new seed; no edition or low/mid
  substitution. The broad catalog contains 46,504 printings / 37,846 codes from
  659 groups, but **all 46,504 remain quarantined** pending independent physical
  edition metadata (zero automatic/manual acquisition eligible products).
  Offline rebuild is byte-identical; 11 builder fixtures pass. Dedicated iOS
  Simulator verification: 319 focused/scanner cases passed; final affected
  Price Check/pricing/workflow batch 9 passed; final explicit catalog boundary
  batch 2 passed. Neighbor batch: 543 passed,
  1 failure, 3 opt-in skips (547 executed); its sealed-product collection-key
  failure reproduces identically in an isolated archive of unchanged HEAD.
  Counts overlap and are not summed. Both stubbed edition-by-tap and
  printed-edition scan → printing choice → save → exact refresh → CSV export →
  fresh-store import → persistence reload chains pass. Earlier test-build
  errors and corrections are recorded separately. Strict boundary audit stays
  red on the same 48 pre-existing branches; no YGO branch was added to its
  central files. Project integrity, local documentation links and whitespace
  checks pass. HIG source gate retains catalog/usability risks; rendered camera,
  accessibility, provider rights, physical-device, CloudKit, archive/App Store
  and release gates remain open. External SSD evidence:
  `CardScannerBuilds/yugioh/`; raw cache: `YuGiOhSourceCache/2026-10-21/`.
  Journey's devices, processes and saves were untouched. No commit, push,
  deployment or physical-device installation. See the
  [canonical plan](docs/plans/yugioh_code_implementation.md) and
  [commands, counts and remaining owner action](docs/research/yugioh-catalog/verification.md).
- **2026-10-23 — Supplied five-game launch-readiness review (`c4e1198` plus local changes):**
  validated the exact source pin, resolved Release settings and Lorcana payload/
  discrepancy counts. One Piece now requires explicit verified-printing choice
  when a known active held sibling exists; P-001 cannot automatically become the
  winner. Unambiguous singletons and explicit acquisition remain supported.
  Fixed missing local StoreKit scheme configuration and strengthened missing-
  product/JPEG acceptance. Final native selection: 91 One Piece + 8 Collector
  Tools tests, **99 passed, zero failed**, including real local StoreKit
  purchase/relaunch/restore/refund and ordered decodable twenty-JPEG/two-card ZIP
  output. Initial StoreKit setup failure and intermediate old-policy assertions
  are recorded separately. Reconciled Hyperia City's October 23 general release
  and stale monetization-approval wording. Production One Piece configuration,
  Lorcana later-set physical authority, physical-device/camera, rights, public
  pages, sandbox/TestFlight and distribution gates remain open; full five-game
  scope was not reduced. No commit, push, deployment or device installation.
  See the [validated findings and finish sequence](docs/release/five-game-launch-readiness-2026-10-23.md).
  Owner-directed continuation prepared an unsigned production revision-1
  bootstrap candidate on the external SSD, SHA-256
  `251165ad79ebe34e9b2d8a37919f711d8affb2d550386eac7a71bd27d8323c0b`.
  The current publisher validates 2,748 retained printings / 2,367 exact mappings;
  decoded comparison proves only revision/timestamp changed from the reviewed
  unsigned r3, and all 2,745 owner-r2 printing objects remain unchanged. The
  existing host's One Piece pointer returned 404. Signing-environment metadata
  and secret-name API requests also returned 404, leaving protection/access
  unverified. [Production setup and receipt](docs/release/one-piece-production-setup-2026-10-23.md)
  are ready for owner review. No production key generation/provisioning, signing,
  workflow dispatch, publication or activation occurred; production stays disabled.
  Final independent checks: all 46 One Piece core/publisher package tests pass;
  unsigned production replay is byte-identical. Normal Release simulator build
  succeeds for arm64/x86_64 with signing disabled. Built-app inspection confirms
  `ScanStash`, One Piece disabled/writes off, empty production pins/privacy/support
  URLs and absent production seed. These checks do not establish distribution,
  physical-camera, source-rights or production activation acceptance.

## 2026-10-23 — One Piece serialized acquisition and extracted ZIP acceptance

- Validated the supplied focused review at `872dbf2` and reproduced its retained
  automatic-finish defect with signed coordinator activation and disk-backed
  persistence. Closed the gap with synchronous current-authority validation
  inside the collection serializer, preserving eligible explicit selections
  and actionable recovery. Added six writer/scanner regressions, including
  post-preflight activation and retired identities with historical Undo.
- ZIP tests now extract the exact twenty archive entries and decode/compare the
  archived JPEG bytes. Renamed local StoreKit reconstruction coverage accurately;
  actual process restart and system-share/Files handoff remain unrun with an
  exact checklist in the [release follow-up](docs/release/five-game-launch-readiness-2026-10-23.md).
- Fresh Debug iPhone 17 / iOS 27.0 Simulator selection: 97 One Piece + nine
  Collector Tools tests = **106 passed, zero failures**, `xcodebuild` exit 0.
  External SSD evidence: `CardScannerBuilds/yugioh/acquisition-verified.xcresult`
  and `logs/acquisition-verified.log`. Source is `872dbf2` plus local changes;
  production remains disabled and no commit, signing-key, publication or account
  change was made. Local Debug signing is not distribution signing.

## 2026-10-23 — Isolated Collector Tools purchase and cancellation acceptance

- Started clean at `main` / `b6e4728`; preserved the accepted owned Files workflow
  and existing Simulator. Created a disposable iPhone 17 / iOS 27.0 Simulator.
  Actual unowned UI and zero transactions preceded free output and purchase.
- Free UI Save to Files yields exactly ten decodable, byte-matching JPEGs.
  Actual local purchase-sheet cancel retains six pairs, an edited name and swap.
  Successful Xcode purchase yields one configured non-consumable transaction;
  the same pairs generate sixty verified JPEGs without reselection. Actual
  termination/relaunch reloads owned access before Restore; Restore stays at one
  transaction. Same-process background recovery passes separately.
- Real large-image generation canceled at Card 1 of 6, returns to Prepare with
  pairs/name preserved and empty output roots. Retry produces sixty verified
  JPEGs. Existing delayed-completion regression passes. No app repair was needed.
- Added real pending-approval and transaction-count/verified-identity assertions.
  Final focused native selection: **12 passed, zero failures, one explicit skip**
  across 13 cases. Precommit rerun on this checkout confirms the same result;
  `collector-tools-commit-validation-20261023.xcresult` is under the machine-local
  external build root. Do not add this overlapping selection to historical totals.
  The skipped interruption fixture exposes a failed/issue transaction while
  StoreKit 2 already returns a verified unrevoked entitlement; two diagnostic
  runs failed the no-early-access expectation. This remains an acceptance gap,
  not a passed interruption check or proven production-app defect.
- Exact matrix, commands, UI/build identity, retained external synthetic evidence
  and sandbox/TestFlight handoff are in the [release ledger](docs/release/five-game-launch-readiness-2026-10-23.md#isolated-collector-tools-purchase-and-cancellation-acceptance--2026-10-23).
  Only tests and documentation changed; no commit/push or production actions.

### 2026-10-23 — Three-gate independent preparation at `4cefbfa`

- Preserved the existing plan diff. No app/catalog/workflow change, commit,
  push, production key/environment creation, signing, publication or activation.
- Owner confirmed no paid Apple Developer Program account. Enrollment is the
  concrete first blocker for App Store Connect, real-store sandbox and TestFlight.
  Source product ID/type and production scheme configuration match; no real
  product/account availability was inspected or claimed.
- Replayed the 1,749-printing Lorcana catalog byte-identically with unchanged
  UUID ledger; independently reproduced all 1,833 discovery-only discrepancy IDs.
  Captured twelve fresh later-set product/price feeds. Isolated dry run retains
  every existing physical object and deterministically prepares 970 additional
  exact joins / 1,940 mappings; 490 later-set and 373 earlier/special/Quest rows
  remain held. No additions were installed. Set 13's 207 denominator, newer foil
  policy, 19 exact-join holds and newer Hydra artwork/text drift require review.
- Revalidated the retained unsigned One Piece hash and metadata-only difference
  from the reviewed source; current publisher replay is byte-identical. Both
  public pointers return 404. Read-only GitHub environment inventory confirms
  proposed signing and deployment environments are absent. Exact candidate/key
  custody/reviewer approval is prepared; publication and activation stay separate.
- Fresh checks pass: One Piece Core 46; Lorcana Python 14; One Piece Python 47;
  normalization 8; hosting restoration 6. Existing Collector Tools XCTest runs
  were not repeated. External artifacts/receipts/worklist are retained under
  `CardScannerBuilds/ThreeGatePreparation-20261023/` on the external SSD.
  The [launch ledger](docs/release/five-game-launch-readiness-2026-10-23.md#independent-preparation-executed--2026-10-23)
  owns results, limits, owner blockers and approval details. All launch gates open.

### 2026-10-23 — Lorcana isolated candidate and held-row review

- Continued at `4cefbfa` plus prior preparation-document changes. Honored the
  owner's hold on production keys, publication, activation and bundle adoption.
  The active catalog, UUID ledger, configuration and workflows remain unchanged.
- Validated all original 970 additions through native footer resolution,
  supported finish/CSV identity, acquisition checks and representative disk-store
  add/Undo/reopen/CSV replay. That first two-test run passes with no skips.
- Added an explicit opt-in later-set review mode to the existing Python builder.
  Scoped set 13's 207 denominator, 25 explicit separate Normal/Foil product
  pairs, later Epic/Enchanted/Iconic physical numbers/patterns, set-9 zero and
  set-10 single-pattern Whisper Holofoil. Unexpected siblings, multiple foil
  patterns, wrong source groups and duplicate lanes remain held. Default
  generator replay remains byte-identical to the active catalog.
- The isolated candidate now adds 1,440 physical records / 2,652 exact mappings,
  preserving all 1,749 existing physical objects and original 970 identity/
  mapping identities. Second replay with the retained review UUID ledger matches.
  Every original discrepancy row has a disposition: 1,440 validated candidate,
  393 held (20 later-set, 373 earlier/special/Quest). Retained 15 further product
  captures; row-level evidence requirements and exact associations are external.
- Final native selection: **136 passed, zero failed, three existing live-opt-in
  skips / 139 cases**, exit 0. All three candidate checks execute, including
  every new lane through the real pricing adapter using retained feeds; this
  is not a fresh live census. Python discovery/builder tests: **20 passed**.
- Packaging remains blocked: 11,364,404-byte candidate exceeds the 8 MiB
  byte-loader bounds. Typed-manifest acceptance is separate from package loading;
  no bound was relaxed. No paid Apple account is needed for completed checks.
  No physical-camera, rights, accessibility, archive or launch coverage claim.
  Detailed evidence and reproduction are in the
  [candidate review](docs/research/lorcana-expansion-candidate-review-2026-10-23.md).

### 2026-10-23 — Actual Lorcana loader and Disney100 held-row continuation

- Resolved the local 8 MiB blocker with one shared 16 MiB manifest budget in
  registry byte decoding and bundled market loading. The app's actual resource
  loader reads at most each resource limit plus one before rejection; source
  binding, schema/identity/record limits and discovery/Browse bounds remain.
  Signed network payload/envelope limits remain 8/12 MiB.
- Replaced the candidate tests' typed-manifest bypass with byte loading and an
  isolated resource bundle through the same function used by `bundledMarket`.
  Exact original 1,440-addition candidate: five focused tests pass, zero failures/
  skips, including size boundary/oversize/source-binding checks and all mappings.
- Continued the held ledger with six exact Disney100 source/product joins.
  Manufacturer distribution/foil/printed-signature evidence, source footers and
  exact group 23305 products agree. New explicit review option preserves all
  previous objects; signatures are modeled as printed designs, not autographs.
  Isolated candidate: 1,446 additions, 3,195 total objects, 6,022 total mappings;
  remaining held rows: 387. Candidate/replay/UUID ledger and all-row dispositions
  are external under the existing review root's `LoaderAndDisney100/` directory.
- Final six-suite native selection: **138 passed, zero failed, three existing
  live-opt-in skips / 141 cases**, exit 0. All three candidate tests execute,
  including 2,658 exact captured price lanes and foil-only Normal rejection.
  Python builder/discovery selection: **23 passed**. SDK/Simulator diagnostics
  remain; no full-app or physical-device/performance certification.
- Active catalog/discovery/UUID resources, production keys, hosting and rollout
  settings remain untouched. No publication, activation, enrollment or upload.
  The [review checkpoint](docs/research/lorcana-expansion-candidate-review-2026-10-23.md#local-loader-and-disney100-follow-up--2026-10-23)
  owns detailed evidence and the remaining physical/distribution/model checks.

### 2026-10-24 — Portfolio period-switch chart flash

- Kept the completed history result rendered while a requested period computes;
  the selected chip, chart, totals and movers now present the same completed
  period and switch together. Animation follows the displayed range. Scrub
  selection resets on both the request and the completed range change.
- Added delayed-calculation coverage for retained chart rendering (actual
  SwiftUI hosting height), aligned period selection, rapid taps, obsolete-result
  rejection and clearing inputs. Final focused run: **51 passed, zero failures**,
  xcodebuild exit 0; `git diff --check` passes. The first test fixture lacked a
  published close and was corrected before the successful runs.
- Inspected the settled iPhone 17 runtime screenshot. Scoped HIG gate passes;
  existing Reduce Motion and selected-chip accessibility remain intact. Live
  tap-driven animation verification remains limited: simulator input reports
  successful taps without changing the visible selection; native input is
  unavailable while the Mac is locked. No physical-device verification.
- Results, final runtime screenshot and checklist are on the external SSD under
  `CodexBuilds/PortfolioPeriodSwitch-20261024/`. Existing Lorcana work is preserved.

### 2026-10-24 — Device build and focused native verification

- At `e9d26a0`, the focused iOS Simulator run discovered 98 cases: **95 passed,
  zero failed, three live-opt-in cases skipped**. All three prepared Lorcana
  expansion cases and the portfolio period-switch regression test executed.
  Lorcana Python tests: **23 passed**. The changed documentation's relative links
  and `git diff --check` also passed.
- A generic iOS build with signing disabled completed. Xcode found the connected
  personal iPhone, but the signed build remained blocked in Apple's key-signing
  service; the device-targeted retry timed out after three minutes. No app was
  installed. Physical-device acceptance remains open.
- Device-build DerivedData is under the external SSD's
  `CardScannerBuilds/CommitAndInstall-20261024/` directory.

### 2026-10-28 — Yu-Gi-Oh! market history implementation

- Added active-catalog product/edition mapping to the existing JustTCG history
  service; both detail screens now allow Yu-Gi-Oh! charts. Current valuation
  quotes retain their snapshot provenance and dates.
- Final focused simulator selection passed **149 tests, zero failures/skips**,
  including six new history regressions, existing vendor/game contracts and
  chart/render tests. Collection/catalog requests share the same edition cache;
  stale vendor handles and catalog withdrawal cannot redirect it.
- Inspected synthetic chart, missing-key recovery and unavailable-history
  presentation on Simulator; final chart capture uses the isolated QA device.
  See the [history checklist](references/yugioh_history_success_checklist.md).
  Results/screenshots are external under `CodexBuild/YuGiOhHistory-20261028/`.
- HIG source/individual-capture review passes; repeated full-shell visual
  acceptance remains a risk because some QA captures lose static header glyphs.
  Complete individual captures and the limitation are recorded in the checklist.
  Current plans/map/audit distinguish the new history
  provider from valuation freshness; added local links, shell syntax and
  `git diff --check` pass.
- Build/test products use the external SSD. No live-provider, physical-device,
  deployment or release acceptance is claimed.

### 2026-10-25 — Seamless card market-history loading

- Collection and catalog detail now distinguish initial loading, unavailable
  history, an empty selected period and a failed request. Loading uses one compact
  row; saved charts remain usable during refresh and after failures. Empty periods
  offer View all history. Provenance/timestamps live under Price details.
- Removed duplicate startup history reloads for games without catalog-owned
  mappings. Recover the same raw Pokémon/Magic printing's unbound disk cache when
  its product ID is learned, while preserving game/finish/product isolation and
  catalog-activation safeguards. A one-time binding claim prevents recovery into
  a subsequently different product.
- Final focused native selection: **8 passed, zero failures, zero skips**;
  simulator build, shell syntax and `git diff --check` pass. Coverage includes
  cross-launch cache reuse, retained history after refresh failure, listing and
  catalog-remapping isolation, accessible loading size and the recovery binding.
  The final MCP response timed out during rebuilding; its runner continued and
  the completed final xcresult independently confirms the eight passing cases.
- Inspected deterministic iPhone 17 screenshots for loading, refreshing, empty
  period, unavailable, first-load failure and saved-history failure. Added a
  DEBUG-only readiness marker to the existing screenshot harness. Scoped HIG gate
  passes. Simulator taps reported success without changing the period; the action
  is verified at the binding level, not claimed as an end-to-end tap check.
- Build products, final test bundle, screenshots and checklist are external under
  `CodexBuilds/MarketHistory-20261025/`. No physical-device install, live-provider
  verification or release-readiness claim. Existing documentation edits preserved.

### 2026-10-29 — Pokémon collector-tier definitions and external build storage

- Researched Master / Grand Master conventions and recorded the explicit English,
  set/run-scoped contract in
  [the collector criteria review](docs/research/pokemon-master-set-definitions-2026-10-29.md).
  Renamed the displayed tiers while preserving saved `standard` / `expanded` values.
- Master now includes confirmed booster ball/Energy/Team Rocket patterns and
  EX-era stamped reverses. Removed reviewed rarity/reverse descriptor duplicates,
  excluded 151's phantom plain-holo product aliases and Prismatic non-holo Lugia
  from Master, preserved existing ownership aliases and the distinct metal Mew.
  Directory/detail counts share the corrected read-time projection; original
  source resources, fingerprints and holdings are not rewritten.
- Representative Master checks: 151 **360**, Prismatic **447**, Celebrations **25**,
  Classic Collection **25**, Destined Rivals **415**, Brilliant Stars **310**.
  Both 30th builder fixtures retain one Holofoil scope and no duplicate tier option.
  Separately numbered promos, subsets, energies and vintage runs remain separately
  tracked; cataloged Grand Master totals are not exhaustive promo certification.
- Final simulator build/test selection: **122 passed, zero failures, zero skips**
  (84 checklist, 36 ownership/collection, two offline-upgrade cases), including
  all 157 bundled manifest/checklist denominators. Documentation links and
  `git diff --check` pass. HIG source review passes; no new screenshot/device or
  release-readiness claim.
- Moved **12.56 GiB** of generated internal XcodeBuildMCP output, DerivedData,
  archives/products, Xcode/Clang caches and repository artifacts to the T7 with
  verified inventories and compatibility symlinks. Research temporary inputs
  moved too. Final build commands explicitly route host temporary files,
  package/compiler caches, logs and results externally; compiler cache paths
  were verified from the build log. Evidence is under
  `/Volumes/T7/CodexBuild/InternalArtifactMigration-20261029/MasterSetReview/`.

### 2026-10-29 — Repeatable hang inspection plan

- Reviewed clean `main` at `fe7ac88`, existing signposts, optimized profiling
  scheme/dSYM settings and prior device traces. Confirmed installed Instruments
  templates through `xctrace`; the initial sandboxed inventory failed on an
  Instruments cache permission, then the approved read-only retry succeeded.
- Added the [inspection protocol](docs/plans/hang-inspection-plan.md): eight
  ordered scenarios, focused capture instructions, source/stack attribution,
  sanitized finding records and comparable before/after completion criteria.
  Start with the unresolved initial-layout and background-snapshot stalls.
- Linked the workflow from the documentation map, audit and release follow-ups;
  existing issue authorities and device/release gates remain in place.
- Documentation only: no application instrumentation, runtime capture or fix;
  no build/test or new responsiveness acceptance claimed. Local Markdown link
  targets across all five changed documents and `git diff --check` pass.

### 2026-10-29 — Centering rotates only the photo

- Moved manual rotation from the shared photo/guide layer onto the photo;
  exports also leave the guide geometry fixed. Zoom/pan continue moving both
  layers together. Updated the helper text to “Rotates photo only.”
- Corrected earlier render tests and checklist expectations that required
  shared rotation. The documentation audit explicitly supersedes that contract.
- Focused normal Debug Simulator run: **28 passed, zero failures/skips**.
  Tests cover fixed rendered guides, opposite photo rotations, export and
  zoom/pan geometry. The first run's two assertions expected reversed photo
  slope signs; corrected assertions pass. Its runner lingered after reporting
  results and was terminated after the successful rerun completed.
- Inspected the final seven-degree iPhone 17 Simulator screenshot: photo tilted,
  red/cyan guides fixed, controls/title/safe areas legible. Used the existing
  local Collector Tools build flag for the visual check after the normal
  Simulator correctly presented its unowned gate. Final local build, links and
  `git diff --check` pass. No physical-device or live-purchase verification.
- Evidence remains on the external SSD under
  `/Volumes/T7/CodexBuild/CenteringRotation-20261029/`;
  [current checklist](references/centering_guided_success_checklist.md).

### 2026-10-29 — Simpler listing photo controls and optional sides

- Replaced each side's three source buttons with one native Add / Replace menu;
  camera, Photos and Files remain available. Added visible per-side removal that
  invalidates pending loads and generated exports while keeping original photos.
- Single-card generation is now an explicit action. Either attached side creates
  five photos; with both attached, choose Both sides, Front only or Back only.
  Side-only exports preserve 01–05 / 06–10 numbering and all export actions use
  the actual photo count. Batch pairing remains unchanged.
- Focused Debug Simulator run: **38 passed, 1 skipped, 0 failures** across export,
  crop and Collector Tools tests. The existing interrupted-purchase case skipped
  because local StoreKit supplied entitlement early; sandbox acceptance is open.
  Added tests for each side's filenames, pixels, dimensions and ZIP contents,
  plus empty-source rejection. Final UI build and `git diff --check` pass.
- Verified source menu presentation, Photos cancel preserving the attachment,
  removal/empty-state disabling, front-only output/export options, back-only
  output with both inputs attached, and clearing front while back stays ready.
  Inspected light/dark and maximum Dynamic Type; fixed mid-word label wrapping
  using vertical accessibility rows and a scope menu. Final dark preview passes;
  restored Simulator light appearance / standard text size afterward.
- [Acceptance checklist](references/listing_photos_success_checklist.md) records
  the scoped HIG review and manual camera/save/share/VoiceOver limitations.
  Build/test/screenshot evidence remains on the external SSD under
  `/Volumes/T7/CodexBuild/ListingPhotos-20261029/`. No physical-device or release
  readiness claim; pre-existing user changes were preserved.

### 2026-10-29 — Listing Photos mock-up implementation

- Reviewed the supplied HTML's empty, ready and results states as design input.
  Implemented side-by-side source tiles, source thumbnails and corner previews,
  a pinned Generate action, and a separate photo review/export state.
- Added native Files export, source selection from device-local Collection
  artwork, and lossless reorder copies with numbered filenames. Collection
  currently retains one saved photo per card, so the UI says this explicitly.
- Final Simulator build and 31 photo export/crop tests pass without failures or
  skips, including three new preview/reorder cases. The wider run had 40 passed,
  1 skipped and 1 failed; the unchanged local StoreKit entitlement test then
  passed in isolation. No live-purchase or device claim.
- Inspected empty, ready and results states, light/dark appearance and maximum
  Dynamic Type. Fixed decorative badge overflow, primary button padding and
  dark secondary-action contrast found during the screenshot loop. Verified
  source removal, scope selection, Collection empty state, thumbnail selection,
  Make Cover Photo, Files/share cancellation and full-size inspection.
- [Current acceptance checklist](references/listing_photos_success_checklist.md)
  records HIG results and remaining manual checks. Evidence is under
  `/Volumes/T7/CodexBuild/ListingPhotosRedesign-20261029/`; Simulator settings
  were restored. No physical-device or release-readiness claim.

### 2026-10-29 — Photo Styles responsiveness and list usability

- Put side selection first, with 5/10-photo counts and full-row targets. Added
  actual style thumbnails, removed the duplicate picker heading, and defaulted
  the sheet to its expanded size. Large text stacks counts and uses compact
  decorative symbols; long corner labels remain readable while scrolling.
- Kept selection state inside the sheet and applied only a changed final choice
  on dismissal. Verified that Front → Both → Done preserves an existing ten-photo
  export and that Back → Done updates generation to five back photos.
- Replaced full-image preview-task identifiers with lightweight load-state
  identifiers. Added localized 150 ms fades for selection feedback and review
  image changes, with Reduce Motion support. No device frame-rate claim.
- Final Debug Simulator build and `git diff --check` pass. Light/dark, maximum
  text and native list scrolling were visually inspected; no export algorithm
  changes or new implementation-mirroring tests. See the
  [current checklist](references/listing_photos_success_checklist.md).
- Used an external SSD for remaining captures after T7 reached about
  3.6 GiB free: `CodexBuild/ListingPhotoStyles-20261029/`.

### 2026-10-29 — High-confidence production refinement fixes

- Reject ambiguous fallback products before retaining provider handles. Cancel
  shared directory/daily-price waiters promptly while the operation completes
  its own cache publication and cleanup. Retain catalog activation through
  writer contention, coalesce newer revisions and stop for retired sessions.
- Label Lorcana browse-only sets/cards/search results before acquisition,
  preserve supported raw/graded actions, and omit unsupported graded actions.
  A rendered maximum-text check also led to a small stacked Browse filter/badge
  layout. Removed redundant centering source bytes and made failed key removal
  preserve settings state with an error.
- Final normal Debug Simulator regression selection: **431 passed, 6 skipped,
  0 failures**. The skips require prepared Lorcana expansion inputs. An initial
  unsigned Keychain setup failure was corrected by normal local signing; its
  focused rerun passed 53/53. Existing user/concurrent changes were preserved.
- Verified Browse set/card/search notices and accessibility labels, unsupported
  and supported detail actions, maximum text/dark appearance, and dummy-key
  save/remove. Standard Simulator appearance/text size restored afterward.
  See the [implementation and confidence ledger](docs/audits/production-refinement-master-review-2026-10-26.md#2026-10-29-high-confidence-refinement-fixes).
  Evidence is on the external SSD under
  `CodexBuilds/CardScannerRefinement-20261029/`.
- Measurements, published endpoints, catalog expansion and owner-controlled
  release gates remain separate. No full-suite or device/release-readiness claim.
- Centering's deterministic image/controls also render with the existing
  `LOCAL_COLLECTOR_TOOLS` test flag; normal Debug still enforces its purchase gate.
- Final rail QA caught a clipped availability caption caused by the lazy
  horizontal stack's initial height. Reserved caption space in rail tiles;
  the subsequent normal Debug build and 81 Browse/loading/set-artwork tests
  pass with no skips or failures. The expanded 431-pass run preceded this
  final layout-only repair.

### 2026-10-29 — Zero quantity and optional personal sales/trades

- The collection detail minus action can remove the last copy through the
  existing removal/history/undo path. The store also accepts zero quantity
  with its existing stale-value protection; negative quantities are rejected.
- Added optional sale/trade entry with quantity, exact total sale price in USD
  before fees, and notes/received items. Blank prices remain unknown; an
  explicit zero remains zero. Metadata lives on removal activity, persists
  after the last owned copy leaves, and participates in the store digest.
  Personal transaction evidence does not replace provider market prices.
- Normal Debug iOS Simulator regression: **202 passed, 0 failures**, covering
  collection history, ledger completeness, portfolio ledger, store digest,
  schema compatibility, item kinds and forward-compatible games. An initial
  new schema test selected the relationship's entity accidentally; its entity
  lookup was corrected before the green rerun. New coverage includes partial
  sale/full trade, last-copy removal, restore, stale/invalid requests, failed
  save rollback, exact localized amount parsing and reopening a disk store.
- Isolated synthetic simulator interaction verified a $12.34 sale with a note,
  undo, retained Sold history and reviewable original details after restore.
  Final Debug build succeeded after a copy adjustment and deterministic
  ownership capture route. Rendered last-copy decrement removed the card and
  showed Undo; light sale, dark trade and maximum accessibility text/scrolling
  were inspected. Native controls, clarity, legibility, accessibility,
  one-tap decrement and navigation consistency pass the HIG design gate.
  Evidence and generated build data are under
  `CodexBuilds/CardTransactions-20261029/` on the external SSD.
  Physical-device, live CloudKit migration/sync and release acceptance remain
  unverified; these are personal records, with no shared transaction backend.

### 2026-10-30 — Ordered refinement implementation; stopped at S6

**Historical checkpoint:** superseded by the
[2026-10-31 closeout](#2026-10-31--refinement-follow-up-closed).

- Created `refinement/review-2026-10-30` from `f22d28f`. Accepted and pushed one
  commit per slice: S1 `f0149b0` (production owner-catalog exclusion), S2
  `bc6e369` (background fallback writes), S3 `ecd1eab` (bounded coverage read),
  S4 `204d6d7` (reuse incomplete migration reports), S5 `f05a734` (shared launch
  and binding code). No PR was opened. The eight existing uncommitted changes
  were preserved and excluded from these commits.
- Accepted slices passed their required simulator builds/tests with normal
  signing. S1: 102 passes; S2: focused regression plus 498 expanded passes and
  six prepared-data skips; S3: 86 reconciliation passes, one opt-in skip,
  129 expanded passes and both deliberate benchmarks; S4: focused regression
  plus 109 expanded passes; S5: three build configurations, 48 passes and one
  device-only skip. Actual Yu-Gi-Oh! file classes and the Magic migration class
  were selected explicitly where the supplied suite name was insufficient.
- At 300 instruments × 365 days, S3's full coverage read measured 1.057006 s
  before and 0.961710 s after; with yesterday's close present it took
  0.025211 s, about 2.6% of the full read. Refresh-index construction measured
  0.129414 s before and 0.101061 s after. External test-run specifications
  supplied benchmark variables that Xcode did not forward from the shell.
- S6's optimized on-disk fixture trace measured a 6.884908291 s lower bound from
  launch storage start to the first refresh-attempt signpost. The one-line
  change passed M08's focused case but its expanded run crashed in SwiftData
  through queued portfolio recomputation. Xcode restarted, then stalled
  finalizing; the runner was terminated with exit 143. Reverting only S6 made
  the identical selection pass: 119 passes, one benchmark skip, no failures.
  S6 remains reverted and uncommitted; no broader engine fix was attempted.
- The stop rule leaves S7a, the conditional S7b gate/upgrade check and final
  expanded regression pending. No scan-write benchmark, index benefit,
  minimum-OS change or upgrade acceptance is claimed. Release still excludes
  the 20.9 MiB owner catalog, while Debug retains it.
- See the [dated implementation and stop-gate ledger](docs/audits/production-refinement-master-review-2026-10-26.md#2026-10-30-refinement-implementation-and-s6-stop-gate).
  Evidence is external under
  `CodexBuilds/refinement-review-2026-10-30/` on the external SSD.
  The temporary seeder was removed; no logs, screenshots, stores or results were
  committed. Device lock-wait, mature launch and quantity-edit checks remain
  owner-run. No device/provider/CloudKit/archive/release readiness claim.

### 2026-11-01 — Local centering precision candidate; native selection unresolved

- Candidate source and tests are committed as `f5f2e14` on isolated branch
  `refinement/centering-native-2026-11-01`, based on `b592c914`. This records the
  implementation/evidence snapshot; it does not imply publication, automatic
  precision release, or a signing/account change.
- Implemented raster/EXIF mapping, Double line translation and midpoint angle
  controls, native detail, undo/reset, invalid-edit reasons and rotation/export
  confirmation safeguards. Automatic ratios and the failed joint selector stay
  disabled. Decimal controls describe granularity, not physical accuracy.
- Native development V1/V2/V2b experiments expose both bad seed coverage and
  unresolved reference semantics. V2b accepts 3/36 inner sides, including wrong
  artwork boundaries; it remains DEBUG opt-in and disabled in production.
- Selected guided tests: 57 pass, one deliberate benchmark skip. Applicable
  aggregate: 109 cases, two timing assertions fail in one native case; all other
  108 cases pass. Excluding an unused research generator, the isolated native
  benchmark passes unchanged limits at upper median 0.715 s/max 1.414 s.
  Production REQ-022 passes at 0.493/0.540 s. This is not a full-target or device run.
- Final corrected-configuration applicable recheck: **109 passes, zero failures
  or skips**; production timing 0.491/0.536 s, experimental native 0.538/1.380 s.
  Earlier failure and isolated 0.715/1.414 s receipt remain separate evidence.
- Final draft-field candidate adds scene-backed UIKit editing-event coverage:
  **110/110 applicable passes, zero failures/skips**. Production upper median/
  maximum 0.495113/0.542783 s; experimental native 0.549302/1.387473 s.
  French comma/negative and English typed drafts commit exactly on Done.
  Focusing/Done without typing preserves the unrounded authoritative Double.
  Headless HID injection leaves replacements unchanged and remains uncertain;
  it is not treated as app keyboard acceptance.
- Unchanged Gengar bytes replayed with exact branches and raw/confirmed outputs;
  ten development fixtures compared without opening a sealed holdout. Private
  evidence and current limitations are recorded in the
  [guided centering ledger](docs/audits/centering-guided-repair.md#current-precision-candidate--2026-11-01).
  Independent visual, physical capture, share/save/VoiceOver and device gates
  remain open; no automatic precision or release readiness claim.

## 2026-11-01 — Exact Cosmos choices and pricing regression cases

- From `main@0ab3b0e`, added exact Cosmos choices/bindings for PBL Marshadow
  and ASC Team Rocket's Mimikyu, and missing Cosmos product handles for PAF
  Charmander/Charmeleon. Cached checklist projection repairs choices without
  rewriting source fingerprints or stored collection identities.
- Reused the existing Genesect/30th mapping for direct paid-provider lookup
  when the daily feed cannot answer. Gengar's existing exact Cosmos handle is
  regression-tested separately from ordinary, GameStop and EB Games products.
  No generic Cosmos/Tinsel finish alias, automatic identity rekey, invented
  price, signed catalog publication or device install was added.
- Final simulator aggregate: **820 passed, zero failures, one deliberate live
  feed skip** (821 cases), including required catalog selections plus pricing,
  graded and refresh suites. Earlier unsigned fixture Keychain failure is
  recorded separately. Python: 149 passed/five optional publisher skips;
  Yu-Gi-Oh families 33 passed; Pokémon core 83 passed/one skip; Magic core 18
  passed. Census has zero structural errors and five exact Cosmos proofs.
- [Case matrix and acceptance limits](docs/audits/catalog-pricing-cases-2026-11-01.md)
  retain the physical-review, Tinsel, unavailable authenticated graded replay,
  disconnected-device and unpublished-feed gaps. Private photos, collection
  export, holdings and certificate identifiers remain outside the repository.

## 2026-11-01 — Graded safety and bounded physical catalog accuracy

- Draft PR14 expands the same focused case pass: exact Cosmos product proof
  reaches raw and graded binding, persisted/offline checklist lifecycle,
  scanner reconstruction, Browse and collection reopen. Wrong products,
  retailer stamps, language, grades and qualifiers reject independently.
- Premium BGS/CGC labels cannot use ordinary unlabeled quotes. PSA qualifiers
  remain qualifiers; explicit imported slab finishes and distinct unbound keys
  survive save/reopen. v2 language and Japanese raw lookup remain exact.
- Exact graded quote lifecycle retains current/expired/never-priced states,
  historical price, sale and expiry in the existing metadata JSON column.
  Explicit expiry withdraws value; timeouts retain valid quotes, later sales
  can restore them, and stale expiry cannot overwrite newer evidence. Bound
  refresh uses retained card/variant identifiers; discovery includes all-null
  cards without turning unresolved responses into terminal coverage claims.
- Bidoof ordinary Reverse/Peelable Ditto and 151 Charmander Cosmos Holo/Reverse
  have separate physical IDs. Ambiguous legacy holdings keep identity and
  history while current views/valuation hold them for review. GO pack scope
  remains Master; 151 retail Cosmos remains Grand Master. No migration or
  silent holding merge is included. TCGCSV sharing says Market price.
- Final source `b9177dd`: **1,060 native passes, zero failures, two deliberate
  live-feed/performance skips** (1,062 selected cases). This closes the
  intermediate collector-scope count assertions. Python **150 passed/five
  optional skips**; census: zero structural errors across 914 source files,
  separate three-member/product/dated-quote counts and two physical collisions.
  The unrelated CollectionKey assertion was reproduced on untouched `0ab3b0e`
  and is not represented as passing.
- The explicitly approved app-specific Keychain read ran once and found no
  item (exit 44): no key read and zero authenticated API requests. Live
  Spinarak diagnosis, current device acceptance, feed activation, physical
  reviews and Tinsel USD evidence remain open. No device install, owner-store
  mutation, signed publication, deployment, merge or expanded credential access.
  Details and the exact limits remain in the
  [case ledger](docs/audits/catalog-pricing-cases-2026-11-01.md).

## 2026-11-01 — Graded expiry chronology review

- Follow-up to PR14 review threads: replay valuation and price-key selection
  use the requested cutoff for expiry, preserving earlier valid quotes and the
  knowledge timestamp of explicit withdrawal. Expired canonical evidence cannot
  fall back to an old imported value.
- Newer exact JustTCG USD sale observations can supersede an older mutable
  withdrawal; mismatched UUIDs, stale/future receipts, foreign currency and
  provably old provider price-update clocks cannot revive it. Later-fetched stale
  expiry responses cannot withdraw newer known provider sales. Imported-value
  timestamps are excluded from provider-clock comparison.
- Source `72bcbeb` passed 1,066 of 1,068 selected native cases, with two deliberate
  skips and zero failures. Source `bd26f35` adds old-provider-clock negatives;
  all six focused chronology regressions pass. Final aggregate at `bd26f35`:
  **1,068 total, 1,066 passed, two deliberate skips, zero failures**.
- The existing JSON envelope gains an optional provider timestamp; no SwiftData
  field, holding migration, credential access, device install or publication.

## 2026-11-01 — Separate provider clock fields

- Reproduced the remaining mixed-clock defect against `4ca368a` before editing
  source: one test failed seven assertions. A genuine same-sale expiry was
  rejected when sale time was compared against a different update-time field.
- `b5eb58b` compares sale with sale, and price-update with price-update. Equal
  or newer updates allow genuine same-sale expiry; old sale/update snapshots
  still reject. Exact-observation recovery also avoids cross-field comparison.
- Focused run: **197 total, 196 passed, one deliberate performance skip,
  zero failures**. Final aggregate at `b5eb58b`: **1,071 total, 1,069 passed,
  two deliberate skips, zero failures**. No schema or credential change.

## 2026-11-01 — Unsigned CI retry-test repair

- Inspected failed native CI job `124986000282` on `27512fa`: one of 827 cases
  failed before retry assertions because the test wrote an OS Keychain fixture
  in an unsigned simulator (`errSecMissingEntitlement`, -34018). Earlier signed
  local passes did not close this CI gate.
- `145012f` injects credential availability into the graded picker model for
  tests, while production retains its live gate. Removed fixture Keychain
  read/store/restore; retained every retry/overlap/terminal/cancellation assertion
  and added unavailable-gate/no-transport coverage. CI remains unsigned.
- The exact formerly failing case passes in a fresh local unsigned build:
  **one executed, one passed, zero skipped/failed**. The broader unsigned run
  exposed nine equivalent fixture failures in fallback helpers. `4584913`
  removes their Keychain dependencies using a synthetic-key override, preserving
  production defaults and every pricing/matching/backoff assertion; all **53
  fallback tests pass unsigned**. This class is also selected in unsigned CI.
  Final unsigned aggregate at `4584913`: **1,071 total, 1,069 passed, two
  deliberate skips, zero failures**. All 33 required workflow selections are
  covered. Exact-head remote verification is tracked on PR14 checks; the local
  unsigned result does not override the earlier CI failure.

# 2026-11-02 — Bounded Pokémon finish-evidence repair

An isolated branch from `4a9d70b` retains the original failing native reproduction
(`7a44011`) and extends the same correction mechanism to the v2 workbook's 457 IDs
and 510 memberships. The ledger/blob audit verifies eight actual Git resources,
1,015 repaired slots, unchanged 504 identities, no removed memberships and no
held/unassessed additions. Native regeneration and all nine new entry-point
methods passed in the first expanded run. Broader candidate failures and the
T7 storage/finalization failure remain recorded. The complete implementation
`2fd1325` executed 597 methods: 595 passed, one existing skip, and one sealed-product
assertion also reproduced on unchanged `4a9d70b`. All nine new Pokémon methods
passed. The final CI-selection/docs head is rerun and reported in
[draft PR #20](https://github.com/Razorback2424/CardScanner/pull/20).
See the [evidence record](docs/audits/pokemon-finish-evidence-2026-11-02.md)
for exact scope, source hashes, confidence/cache boundaries and remaining holds.
No real collection, device, feed, release, portfolio/token or centering mutation.

# 2026-11-02 — One owned price and honest sort-price dates

Validated the supplied plan against `51b97bc` and implemented the
[revised pricing contract](docs/plans/pricing_correctness_and_coverage.md#one-owned-price-and-honest-sort-dates--2026-11-02).
The selected Collection record now drives owned Browse prices and sorting.
Cross-key reconciliation preserves newer source dates, missing-date uncertainty,
invalidation and receipt ordering. Catalog adds and stored-row scan price staging
use the same guard. Sort hints retain individual evidence dates across stale
fallbacks, failures, narrow saves and reopening. The all-card evidence export
includes selected keys and source/receipt dates.

The original legacy-refresh reproduction failed before the fix. Final focused
verification passed **294 / 295 executed**, with one expected skip and zero
failures, including both removed-owner checkpoint regressions and catalog-add
alias retention. A stale grading-key expectation was corrected to include the
existing finish field. Intermediate fixture/compiler failures were corrected
before this final run.

The broader run, with the owner's requested centering-corpus exclusions,
executed 3,016 methods: 19 skipped and 10 failed methods (32 failure reports).
Two refresh methods were repaired and pass in the focused rerun; the grading
expectation also passes. The remaining seven methods reproduce on unchanged
`51b97bc`: three Keychain cases (`-34018` in the unsigned simulator), three
scanner cases, and one SwiftData notification-shape assertion. That baseline
control executed seven methods with the same 28 failure reports. Full-suite and
device/provider/release readiness are not claimed.

UI loop: early 2.5/5-second captures caught the opening overlay; 10-second
captures reached the deterministic `OwnedPriceReview` fixture. Inspected the
production native-card grid, catalog detail and Collection detail: each keeps
$713.30 when the incoming quote is older. Catalog attribution and Collection's
expanded Price details both show the same October 31 source date. The screenshot
matrix continues with newer incoming data and legacy aliases; captures remain
outside the repository under `/private/tmp/pricing-ui/`.

UI loop follow-up: the native incoming-newer case shows $816.38 on all three
surfaces with the newer November 2 source date. The legacy-alias saved-newer
case keeps $713.30 on all three surfaces. Inspected all six new captures; no
clipped price/caption or incorrect loading state was present.

UI loop follow-up: legacy-alias promotion with newer evidence shows $816.38 on
the grid and both details, with the newer source date. All twelve primary
matrix captures are inspected and consistent. Terminal-state and large-text
checks remain for the final visual pass.

UI loop follow-up: failure, unavailable and missing-source-date states all keep
$713.30 without a price spinner. The largest Dynamic Type check exposed caption
truncation; attribution, retention explanations and the history subtitle now
request their full wrapped height. Rebuilding for the final accessibility pass.

Accessibility follow-up: the complete missing-date explanation now wraps at
Accessibility XXXL without an ellipsis, with Retry still reachable. Applied
the same wrapped-height rule to the adjacent history heading; final build and
capture follow. Native pricing behavior remains covered by the green 295-case
focused selection.

Final UI pass: inspected the complete missing-date caption and the two-line
history heading at Accessibility XXXL; neither truncates. Retry is reachable
and retains the saved-price explanation after another check. The simulator is
restored to standard text size for the final capture. HIG gate: **PASS** for
platform patterns, clarity, system typography, tested accessibility semantics,
interaction cost and price/history attribution. No remaining issue in the
changed price presentation; full VoiceOver/device/release certification is not
inferred. Final simulator build, local Markdown links and `git diff --check`
pass. Removed only the clean temporary baseline checkout created for this task;
its native control results remain in the task evidence.

## 2026-11-02 — remaining pricing review gaps on main@9413e90

Confirmed and repaired both medium findings in the
[pricing follow-up](docs/plans/pricing_correctness_and_coverage.md#first-edition-finish-and-stale-detail-follow-up--2026-11-02).
The TCGCSV sort path now checks both cached detail receipt age and source-data
age before preferring that quote. First-edition catalog detail preserves its
physical finish, including an owned Holo finish when catalog metadata is
absent; display and reconciliation use the same selection. Edition-only quotes
cannot price a known physical Holo slot.

All three new regressions failed before the fixes and passed afterward. The
final native affected-suite run executed **298 tests: 297 passed, one expected
skip, zero failures**. The centering corpus was excluded. Native result summary
and stdout agree. Evidence on the external SSD uses stem
`owned-price-followup-final-9413e90-20261102`, with result bundle, summary,
pre-run source patch and manifest of source/app/test hashes. The source patch
was unchanged after the run; SHA-256 is
`ecff788ebabf054588030118ef27d760e07a5ded084432f37500d0518c9d68f7`.
The first result-summary extraction failed to create its tool cache; a temporary
cache allowed extraction from the successful bundle without rerunning tests.

Four inspected simulator captures used that exact tested binary. First-edition
Holo retains $713.30 on the set grid, catalog detail and Collection detail;
newer evidence selects $816.38 on catalog detail with the correct source date.
Captures and hashes are retained with the external evidence. No code or layout
edits followed this run. Markdown links and `git diff --check` pass.

The previous 295-case focused run preceded the final UI wrapping changes; it
did not establish final-tree validation. The new source-bound run includes
those changes. Historical baseline failures remain recorded, and no full-suite,
physical-device, provider, CloudKit or release claim is made. Set-grid fetching
still updates catalog hints; owned valuations reconcile in detail or Collection
refresh. Changes remain local and uncommitted.

## 2026-11-02 — rarity-first portrait sharing

Spent over 15 minutes researching and comparing native SwiftUI design studies
before the first implementation edit (19:25–19:41 UTC). Compared three portrait
ratios and three rarity treatments, including real catalog artwork, small
previews, price/history layouts and long metadata. The resulting source uses a
1080 × 1920 canvas, prominent rarity symbols plus full names, a secondary
finish/edition footer, and natural-width semibold ScanStash text. Grading and
printing facts remain independent; unknown rarities stay neutral and are not
inferred from a finish or number. Existing user pricing/browse edits are intact.

The pre-edit focused baseline passed 25/25 after moving only this task's
generated DebugRemoteLocal artifacts from the full T7 to the other external
drive. After the owner's instruction to skip tests, builds and simulator work,
none of those were run on the implementation. The existing raster-height
expectation was adjusted to 1920; final rendering and native interactions remain
unverified. Source review, relative documentation links and `git diff --check`
are the only post-edit checks. HIG verdict is RISK pending rendered typography,
accessibility and native-sharing acceptance.

Design rationale and sources are in the
[sharing hand-off](docs/plans/card_sharing_handoff.md#rarity-and-portrait-design--2026-11-02);
the [acceptance checklist](references/card_share_rarity_success_checklist.md)
remains open. Research images are local temporary studies, not final-app proof.

## 2026-11-02 — retail Eevee and lenticular Charizard investigation

Completed a bounded public-provider census of all 158 30th Celebration cards,
226 SVP promos and ten adjacent controls (394/394 after retrying 81 HTTP 503s).
Confirmed missing Eevee Cosmos evidence upstream plus the app's Holo-only
30th shortcut; confirmed SVP 196 lenticular jumbo is published upstream but
excluded by both size and unsupported type. Identified 20 identities with
jumbo records affected by the size gate; PAF 007/008 Cosmos are existing controls.
The [investigation](docs/audits/pokemon-retail-variants-2026-11-02.md) retains
price-free evidence, reproduction, identity caveats and ordered repair criteria.
Investigation only: no application/catalog repair or device validation claimed.

The subsequent maintenance goal requires two authoritative sources, batched
checks, milestone testing, catalog-only changes and normal signing. Draft
logic/test changes were withdrawn, preserving earlier user work. The 20-card
[Jumbo review queue](docs/audits/pokemon-retail-variant-review-2026-11-02.json)
records corroboration holds and the verified signing-contract limitation: the
current signed set descriptor cannot transport per-card variant overrides.
SVP 196 has TCGdex plus TCGplayer Jumbo identity evidence; the requested display
label is Jumbo, with lenticular retained only as evidence metadata. No production
catalog, signed revision or pricing binding was changed. Draft test runs did
not establish passing repair evidence. Full English historical coverage remains
unproven and the maintenance goal remains active.

## 2026-11-02 — POP Series 1–9 signed membership data

Corroborated all 153 numbered POP identities across TCGdex and Serebii, then
added nine membership descriptors to production publisher input. All previous
33 input descriptors are preserved. Native publisher validation passed on nine
complete sets and 153 detailed cards; existing production-membership boundary
tests passed 2/2. No app consumer/scanner/portfolio logic, finishes, price
bindings or stored holdings changed. The batch follows the existing protected
new-set signing route and remains unsigned/unpublished. See the
[batch receipt](docs/audits/pokemon-pop-2026-11-02/README.md) for evidence,
normalization corrections, verification scope and remaining runtime gates.
The live scope census observed 205 physical provider sets and 59 absent bundled
checklists; that is not an exhaustive physical-printing coverage certificate.

## 2026-11-02 — English McDonald's membership batch

Added 166 numbered identities across 12 English McDonald's collections to normal
publisher input after TCGdex/Bulbapedia corroboration. Japanese and French-only
tables were explicitly excluded. Preserved all previous 33 production and nine
POP descriptor objects. Combined native publisher validation passed for 21 sets
and 319 cards; existing membership regressions passed 9/9 at this milestone.
No app logic, finish or price mapping changed. All additions remain unsigned
and unpublished, requiring the existing protected new-set signing path. The
[batch receipt](docs/audits/pokemon-mcdonalds-2026-11-02/README.md) records full
evidence, source-language boundaries, 70 identities without provider USD quotes
and the 2022 detailed-finish review lead. Device and live-pricing gates remain
open; full English coverage is not certified.

## 2026-11-02 — Southern Islands and EX Trainer Kit membership

Added five complete two-catalog-corroborated memberships (62 numbered cards,
including six Basic Energy records) to normal publisher input. Preserved all
previous 54 descriptors; current input has 59 descriptors. Native publisher
validation passed the accumulated 26-set / 381-card candidate. No app logic,
finish policy or price binding changed; signing/publication and device gates
remain open. The [batch receipt](docs/audits/pokemon-historical-products-2026-11-02/README.md)
records source hashes, the inspected physical Energy footer, and a systematic
20-half-deck Trainer Kit census. That census found Lycanroc has only 18 of its
declared 30 numbered provider cards; those 12 missing slots were not guessed.
The other 15 unreviewed half decks require a second source before admission.

## 2026-11-02 — remaining Trainer Kit membership review

Corroborated all 16 remaining half-deck tables and admitted the 15 complete
provider sets: 413 numbered identities, including 153 Energy records. All previous
59 descriptors are preserved. Input now contains 74 descriptors; accumulated
new membership data covers 41 sets / 794 identities. Native publisher validation
passed that complete union; existing membership regressions passed 9/9 at this
milestone. Riolu's physical 6/61 footer is authored with independent printing
history and retailer evidence while preserving its provider ID. All 12 missing
Lycanroc slots are independently identified as Fighting Energy; every detail
endpoint returned 404, so the set remains held. See the
[receipt](docs/audits/pokemon-later-trainer-kits-2026-11-02/README.md).
No app logic, finish or price mapping changed. Normal protected signing and
publication, device scanning and exact-price gates remain open.

## 2026-11-02 — residual promo and W-stamp coverage review

Audited the remaining eight unconfigured provider groups and all seven W-stamp
originals, retaining price-free public receipts. Standalone wp/jumbo/sp/rc entries
are empty aggregations; all seven W details exist under original card IDs, and
25 RC identities already exist under bw11. Two W details reuse ordinary product
handles; five lack exact TCGplayer handles. These are pricing-isolation findings,
not an observed device-price result or permission to install guessed products.
The [receipt](docs/audits/pokemon-residual-promos-2026-11-02/README.md) records
the exact findings and corrects the interpretation of non-Pocket directory counts.
No production input, app logic or price binding changed. Requested a scope
decision because signed per-card variant/product overrides require schema and
consumer support forbidden by the current no-logic-change constraint. Earlier
794 memberships remain intact, unsigned and unpublished; the goal is not complete.

## 2026-11-02 — production signature and membership-union preflight

Verified hosted revision 19 with the app's pinned public key using the native
publisher; its immutable release matches the current envelope byte-for-byte.
The shared candidate validator accepted the isolated 794-card batch artifacts.
A read-only native audit validated the full 74-descriptor union, preserving all
33 active descriptors, matching current authoring memberships and classifying
the 41 additions as protected newSet. See the
[receipt](docs/audits/pokemon-signing-preflight-2026-11-02/README.md).
This is not a fresh full-provider candidate or device/pricing acceptance. No
production input, app logic, signed release or deployment changed this turn.
The schema/consumer scope question remains pending; continuation is not approval.

## 2026-11-02 — SVE Basic Energy catalog-only recognition fix

Corroborated all 24 SVE identities across TCGdex and Bulbapedia, inspected the
manufacturer's SVE 001 footer, and registered SVE through the existing signed
rules-2 Energy descriptor. No app consumer/scanner/portfolio logic changed;
all prior 74 descriptors are preserved. Native validation passed the accumulated
42-set / 818-card candidate; signature/contract preflight passed the 75-descriptor
union against active revision 19. Core tests passed 10/10. Focused iOS parser
regressions passed 3/3, with actual test identifiers and counts verified from
the xcresult's legacy reader after a modern-reader cache error. The new test
checks all 24 footers through the registry-update path; the bundled seed remains
unchanged. See the [receipt](docs/audits/pokemon-sve-energy-2026-11-02/README.md).
No signing/publication or physical-camera/paid-pricing acceptance is claimed.
The separate schema-support scope question and global coverage goal remain open.

## 2026-11-02 — authorized Eevee/Jumbo repair and universal detail links

The owner explicitly authorized Jumbo, Eevee Cosmos, minimal signed variant
support, and TCGplayer links across card detail screens; the earlier schema
scope question is resolved. Added protected `additionalVariants` authoring and
signed descriptor support, verified-registry application across scan/cache,
Browse and collection refresh paths, stable Jumbo identity, size-scoped product
binding, and an additive Eevee Cosmos Grand Master projection. Both physical
memberships have two independent sources; Eevee's price binding remains held.
Existing user sharing, pricing and Browse changes were preserved.

Core verification: 85 passed, one opt-in live CDN test skipped, zero failures.
Backend iOS milestone: 50/50 passed. Final link/render milestone: 26/26 passed,
including 18 link cases, six retail integration cases and two native rendering
cases. First iOS attempt failed on test-only fileprivate helper access; corrected
runs passed. Native publisher validated the recorded 384-card two-set cohort.
Signed fixture tests verify protected authority classification and withdrawal;
an unsigned CLI baseline comparison was correctly rejected. Inspected final
catalog/collection captures and exact/search accessibility3 control renders.
Modern attachment export failed on Library/Caches access; legacy export worked.

All card detail entry points now expose an exact-product link when available or
an explicitly labeled TCGplayer search, including loading/failure and recovery.
See the [repair receipt](docs/audits/pokemon-retail-repairs-2026-11-02.md) and
[visual checklist](references/tcgplayer_link_success_checklist.md). Generated
builds/results/screenshots stay on external storage. No production signing,
publication, commit/push, physical-camera, live paid-price or full-live-75-set
acceptance is claimed. PAF 054 alternate-face canonical routing remains open;
the other 19 Jumbo candidates retain their review holds.

## 2026-11-02 — Jumbo cohort, Eevee exact product and full live publisher preflight

Corroborated 19 of the 20 oversized census objects across fresh TCGdex English
records and TCGplayer's own public product metadata, adding 18 reviewed Jumbo
supplements beyond SVP 196. Verified Eevee Cosmos product 717879 separately from
ordinary Holo 714357. Inspected primary marketplace images for Houndstone,
Bloodmoon Ursaluna, Great Tusk and Terapagos & Friends. The latter has no printed
collector number, so its provider `svp-500` identity remains held rather than
inventing a footer. All 21 transient provider 503s recovered in a failure-only
retry; product 791832's explicit HTTP 400 receipt was retained.

Extended the owner's approved minimal signed supplement consumer to require
reviewed stamps and scope an explicit bad-product replacement. Great Tusk's
Paldean Fates stamp must match. Houndstone binds to 596423 while permitting only
the reviewed old handle 791832 to be replaced; its old embedded quote is never
reused. Signed Cosmos bindings now drive exact lookups/links without borrowing
Holo quotes. No scanner recognition algorithm or portfolio calculation changed.

Shared suite: 86 passed, one optional live CDN case skipped, zero failures.
Focused iOS milestone: 70/70 passed, including the 19-Jumbo matrix and wrong-price,
stamp, alias/product isolation, cache/withdrawal and adjacent link regressions.
The normal publisher validated the complete final live candidate against a
freshly fetched, signature-verified production revision 19: revision 20 contains
75 sets, 6,675 numbered cards and all 20 reviewed supplements unchanged. It uses
the protected newSet lane, with authority changes in 30th, sv03 and svp.

See the [cohort receipt](docs/audits/pokemon-jumbo-products-2026-11-02/README.md),
primary-source JSON and hashed live-validation receipt. Five other sets have
raw provider-content fingerprint changes; numbered summary comparison shows no
added/deleted cards and only 40 MEP image URL changes, but cannot prove unchanged
raw finish evidence. That review remains open before publication. Everything is
local, unsigned and unpublished; no commit/push or live paid/camera acceptance
is claimed. PAF 054 canonical alternate-face support and global completeness
remain open.

## 2026-11-02 — provider fingerprint correction and artwork-only input pins

Corrected the preceding report: none of the five content-flagged sets changed
its signed provider fingerprint. All 33 existing fingerprints remain equal;
the descriptor changes are enriched artwork metadata. The contract fingerprint
covers consumed physical finish/edition/stamp/size/language inputs, excluding
publisher artwork enrichment and marketplace handles/prices. The earlier
numbered comparison remains valid, but its raw-content hold was incorrect.

Audited all 194 old thumbnail/high URLs for the 97 mappings omitted by the
earlier candidate: every check returned HTTP 403 here, which is not evidence of
failure on every device. A later normal native live validation recovered the
secondary source and retained all 97 mappings. Pinned the healthy Classic
Collection parent logo/symbol and Phantasmal Flames symbol with existing input
fields; all three returned HTTP 200 PNG. No physical card, supplement, product
binding or app/publisher logic changed in this batch. All 20 supplements remain
unchanged from the prior authoring input.

Collected independent TCGdex/TCGplayer metadata joins for 94 artwork replacement
candidates, and verified all 94 public marketplace images decode. Three BW
objects lack exact product joins in this receipt. No per-card replacement was
installed; full visual identity/quality review and publisher authoring support
remain separate work. See the [receipt](docs/audits/pokemon-artwork-delta-2026-11-02/README.md).

Normal native publisher validation exited zero against verified production
revision 19: unsigned revision 20 has 75 sets, 6,675 numbered cards and 20 reviewed
supplements, with protected newSet classification. Final input/payload/snapshot
hashes are recorded separately from the prior candidate. No app/Core source
changed this turn, so earlier test suites were not repeated. No production
signing, deployment, commit/push, physical-camera or live paid-price acceptance
is claimed; PAF 054 routing and global completeness remain open.

## 2026-11-02 — 54 Sword & Shield Jumbo catalog additions

Audited all 307 English SWSH promo records, finding 73 Jumbo objects, and fetched
all 67 available exact TCGplayer product identities independently. Every request
succeeded. Added 54 corroborated Jumbos through the approved signed supplement
format, preserving all previous input fields and 20 earlier supplements. Five
new entries require exact 25th Celebration or Pokémon GO stamps. The new read-only
family audit utility preserves source receipts and supports failure-only retry.

Held 19 objects: six missing handles, six V-UNION composites and seven conflicts
between provider Holo and marketplace Normal-only evidence. Inspected 11 primary
product images, including the stamp cases and Infernape: its SWSH252 name/footer
resolve the marketplace number attribute's missing H without inventing a new
identity. All 54 admitted Jumbo product IDs are distinct from their corresponding
standard-size IDs. No numeric price or quote success is inferred from handles.

The first full normal publisher run stopped on an unrelated Maximum Belt
endpoint HTTP 502. That endpoint recovered to HTTP 200; a normal retry passed
against freshly fetched, signature-verified production revision 19. The unsigned
revision-20 candidate has 75 sets, 6,675 numbered cards and 74 supplements: 73
Jumbos plus Eevee Cosmos. All 33 existing provider fingerprints remain unchanged.
The overall lane stays protected newSet, with swshp added to protected authority
changes. Secondary artwork ambiguity/HTTP 500 warnings are retained. Input and
candidate hashes, all-row dispositions and provider receipts are in the
[batch report](docs/audits/pokemon-swsh-jumbos-2026-11-02/README.md).

An adjacent MEP 094–101 check found eight provider HTTP 404s; those base-card
gaps were recorded rather than filled with invented provider records. No app,
scanner, portfolio or publisher algorithm changed in this data-only batch, so
prior app/Core tests were not repeated. Native candidate validation is the
current data milestone. No production signature, deployment, commit/push,
physical-camera or paid-pricing acceptance is claimed. The global goal remains
open, including the recorded historical, composite, finish and provider holds.

## 2026-11-02 — broader coverage ledger, ordinary Holo minimums and Energy price exclusion

Expanded the work beyond oversized cards into a nine-dimension coverage ledger.
Complete SVE/MEE reads cover 32 identities and 128 detailed provider rows; all
95 primary product metadata requests succeeded. Confirmed SVE 002's stamped
Cosmos row incorrectly reuses product 651037 for printed SVE 010. Complete XY
reads cover 216 cards; 269 of 271 independent ordinary product metadata requests
succeeded, retaining two HTTP 400 receipts. Exact ordinary matching yields 155
missing-Holo signals, with seven independently corroborated by official Pokémon
foil-product pages. Other signals remain review leads, not blanket corrections.

After explicit owner approval, extended the protected signed correction array
to ordinary Normal/Holo/Reverse minimums and exact physical-object product
exclusions. Authored the seven Holo/product entries and one SVE 002 exclusion;
all previous 74 records and other input fields are preserved. Signed minimums
retain legacy Normal data but require a finish choice and hold Normal pricing
and automatic rekeying for physical review. Exclusions assert no membership,
guess no replacement and block the wrong embedded quote/product/identified-card
link, while leaving SVE 010 and unstamped Cosmos unchanged. Recognition algorithms
and portfolio calculations are unchanged. Current local input has 75 descriptors
and 82 protected records: 81 memberships plus one price-only exclusion.

Core suite: 88 passed, one optional live test skipped, zero failures. Final iOS
milestone: 80/80 passed (13 retail, 40 resolver, 18 link, nine existing finish
evidence), including all seven new ordinary entries, cache/withdrawal, exact
Energy sibling isolation and four persisted Normal provenance cases through
refresh/reopen without holding/ledger changes. The first test build caught
immutable fixture assignments; corrected final tests passed. Synthetic quote
values are not paid-provider acceptance. No UI layout changed.

Normal full live publisher validation passed against freshly fetched and
signature-verified production revision 19, preserving all 33 old provider
fingerprints and all 82 authored records. The candidate remains protected
newSet overall: 75 sets / 6,675 numbered cards. Secondary artwork was unavailable
and 97 prior card-art mappings were omitted; do not treat this candidate as
ready to publish without artwork continuity review. Source hashes, primary
receipts, final result counts and this limitation are recorded in the
[implementation report](docs/audits/pokemon-broad-coverage-2026-11-02/README.md).
The earlier XY/SM Jumbo count of 87 was a provisional inventory match, not an
installable finish cohort; no changes from that unfinished batch were applied.
No production signing, deployment, commit/push, physical-camera or paid-pricing
acceptance is claimed. The full English-printing goal remains active and open.

### 2026-11-02 — complete ordinary 2017 Mythical Collections cohort

Added 13 ordinary XY Holo/product minimums for the complete Volcanion and Magearna
Mythical Collections promo contents. Fresh 13 TCGdex and 13 primary marketplace
reads all succeeded; contemporary primary release reporting independently
corroborates each number and foil finish. The inaccessible manufacturer PDF
(HTTP 403) and uninspected photo gallery are explicit evidence limits, not
counted as extra corroboration. All previous 82 records and other input fields
are preserved. Local authoring now has 75 descriptors and 95 protected records,
including 20 ordinary Holo minimums and one price-only exclusion.

Full normal native live validation passed against signature-verified production
revision 19: 6,675 numbered summaries, all 95 authored corrections carried exactly,
and all 33 prior provider fingerprints unchanged. The secondary source recovered
and all 97 existing card-art mappings survive exactly; the earlier outage
omission does not affect this candidate. Mapping continuity is not global URL
health. [Source, delta and native receipts](docs/audits/pokemon-mythical-collections-2017-2026-11-02/README.md)
retain hashes and scope. No app/Core code changed or build/tests rerun for this
data-only batch; prior mechanism milestone evidence remains 88 shared passes,
one skip and 80 iOS passes. No signing, publication, commit/push, physical-camera
or paid-price acceptance is claimed. Comprehensive coverage remains open.

### 2026-11-03 — Pokéween stamp-family review and concrete support proposal

Reviewed the complete named 2025 Spiritomb and 2026 Zubat/Golbat/Crobat event
cohorts. Four fresh provider reads and nine primary product identity reads all
succeeded. Primary product images were visually inspected for English footer,
exact number and pumpkin/Play! marks; independent retailer listings specify
Reverse Holofoil. Direct manufacturer page access returned challenge wrappers;
indexed official article text supplies the named distribution corroboration.
Raw challenge responses, numeric prices and downloaded artwork are not added
to the repository.

Confirmed three missing 2026 stamped rows and one Spiritomb row/checklist slot
incorrectly typed Normal with no event TCGplayer handle. Preserved Crobat's
legitimate ordinary Non-Holo product and all base variants. The
[review and proposed records](docs/audits/pokemon-pokeween-stamps-2026-11-03/README.md)
are concrete but uninstalled: normal signing needs a small protected-support
extension for stamped records and an exact legacy-object review hold. The
owner's catalog-only constraint requires approval before that extension.
Authoring remains 75 descriptors / 95 records with the prior input hash intact.
No app/Core changes, build/tests, signing, publication or commit/push occurred
in this batch. Comprehensive coverage remains open.

### 2026-11-03 — four ordinary Red & Blue promos corrected

Added ordinary Holo/product minimums for Charizard EX XY121, Blastoise EX XY122,
Venusaur EX XY123 and Pikachu EX XY124 through already-approved signed support.
Four fresh provider and four primary marketplace reads succeeded; independent
official Pokémon/distributor product descriptions corroborate foil promos.
GTS's indexed product text was reviewed, while its direct HTTP 429 is retained
as an access limit without bypass or retry. All previous 95 records and other
authoring fields are preserved. Current input has 75 descriptors and 99 protected
records, including 24 ordinary Holo minimums and one price-only exclusion.

Normal native full live validation passed against signature-verified revision 19:
6,675 numbered summaries, all 99 records carried exactly, all 33 prior provider
fingerprints unchanged and all 97 old card-art mappings retained exactly with
the secondary source available. [Evidence and receipts](docs/audits/pokemon-red-blue-collections-2016-2026-11-03/README.md)
retain input/artifact hashes and limitations. No app/Core code change or
build/tests were needed for this data-only batch; earlier test counts retain
their mechanism scope. No signing, publication, commit/push, physical-camera or
paid-provider acceptance is claimed. The separate four-card Pokéween proposal
remains uninstalled pending support approval; its later installation would bring
the total to 103. Comprehensive coverage remains open.

### 2026-11-03 — full HGSS promo and adjacent tin identity review

Reviewed all 25 HGSS promo identities and 33 detailed provider objects against
38 successful primary marketplace identity reads. All 32 populated handles
match exact numbers and names; the shiny Raikou/Entei/Suicune trio already has
correct Holo coverage. Five prerelease products in the marketplace group belong
to other sets and are not extra HGSS Black Star memberships.

Prepared five uninstalled findings: Finalist's missing product 97704,
Participation's Holo finish label while preserving correct product 90052, and
three already-represented Secret Wonders Cracked Ice objects' separate products
153236 / 153238 / 153235. Six fresh adjacent product reads and independent release
histories confirm ordinary/pattern product separation. Supplemental provider
observations retain product IDs/presence flags only, not numeric quotes. Do not
exclude Participation's correct product solely because its provider type is
Normal. Latias/Latios generic Holo choice semantics remain a separate review lead.

[The retained census and source evidence](docs/audits/pokemon-hgss-promo-family-2026-11-03/README.md)
record the exact support boundary and next application milestone. Current
75-descriptor / 99-record authoring bytes are unchanged. This batch changes
documentation/evidence only; no code, build/tests, new native candidate, signing,
publication, paid-provider request or physical-camera acceptance is claimed.
Comprehensive coverage remains open.

### 2026-11-03 — Energy binding review and existing MEE coverage verified

Refreshed 32 primary SVE/MEE identities / 128 detailed objects and verified all
112 primary product requests successfully. All 32 ordinary Normal handles match
names and numbers; the already reviewed SVE 002 Cosmos Prize Pack association is
the sole number conflict. Corroborated its correct positive product 622936 with
the printed SVE 002/Play! image, preserving the authored 651037 exclusion without
installing an unsupported positive stamped-pattern record.

MEE 009–016 remain absent upstream but are already represented by eight stable
`tcgplayer:` identities and bundled Holo slots. Fresh primary metadata, eight
independent retailer records and all eight printed footers corroborate the
existing coverage. Do not misclassify this as eight missing app cards. Four
existing focused simulator tests pass with zero failures/skips, covering
checklist regeneration, footer rules and representative 013/015 resolution,
refresh and CSV holding roundtrip. All eight source/bundle rows were compared
with fresh products. Build reports zero errors and 41 warnings; no code or tests
were edited and no paid quote or camera acceptance is claimed.

Eight Professor 2024 product identities were matched. Six have consistent Cosmos
evidence, while Fire's pictured pattern and Lightning's Normal-only marketplace
printing remain review holds; identity is not equivalent to finish/listing proof.
Tinsel/bare-Reverse bindings remain separate. [The retained follow-up](docs/audits/pokemon-energy-product-followup-2026-11-03/README.md)
records source hashes, access failures, validation and exact support boundaries.
The discovery index's incomplete SVE inventory and two TCGCSV HTTP 401 responses
are not absence proofs. Authoring remains unchanged at 75 descriptors / 99 records.
No new native candidate, signing, publication or commit/push occurred in this
batch. Comprehensive coverage remains open.

### 2026-11-03 — four XY tin families and two adjacent ordinary promo boxes

Added 13 ordinary Holo corrections through approved signed support: XY41/42,
53–55, 69–73 and 149–151. All 26 fresh primary provider/product reads succeeded;
exact Holo-only products and independent manufacturer/distributor foil
descriptions corroborate each change. Three inspected images distinguish black
XY69, green XY73 and regular XY151; marketplace “Shiny” Zygarde wording does
not create another variant. All prior 99 records and other input fields survive
unchanged. Input now has 75 descriptors / 112 records, including 37 ordinary
Holo minimums. Nine of these 13 belong to the original 155-signal census; four
fall outside its initial matching scope, leaving 122 original signals.

Normal native live validation passes against newly served, signature-verified
revision 20: all 75 fingerprints and 95 active corrections retained, 6,675
numbered summaries and all 112 authoring records carried. The unsigned revision
21 candidate has an independent artwork continuity hold: 67 active mappings
missing, four changed, 167 exact and 28 added. No payload was hand-patched.
[Evidence and hashes](docs/audits/pokemon-xy-tin-families-2026-11-03/README.md)
separate validation success from publication readiness. No app/Core changes,
new build/tests, signing, publication or commit/push occurred. Earlier test
counts remain scoped to their original mechanism runs. Comprehensive coverage
and the separate pending stamped-support proposal remain open.

### 2026-11-03 — full BW promo census and ordinary Legendary EX corrections

Read all 101 BW provider cards: all expose generated Normal evidence with no
detailed product handle. Verified all 148 discovered primary marketplace
products after one retained transient retry; 140 cover 99 distinct BW numbers,
while eight belong to ordinary-set prerelease/staff cards. Conservative exact
matching finds 60 foil-only and 12 Normal-only ordinary products. These remain
finish review leads rather than a blanket Holo correction.

Added ordinary Holo/product/review records for the full BW45/46/47 Legendary EX
Tin family and adjacent Sylveon XY04, corroborated by primary products and
manufacturer foil descriptions. All previous 112 records and other parsed input
values remain exact. Current input has 75 descriptors / 116 records / 41 ordinary
Holo minimums. The original XY signal queue now has 121 remaining exact pairs.
Eight Sylveon Collection Cosmos records are reviewed but uninstalled because
their generated Normal-choice review is outside the current signed contract.
Contemporary independent reports confirm BW77/BW78 were canceled; no physical
exclusion or holdings deletion was implemented. [The full review](docs/audits/pokemon-bw-promo-family-2026-11-03/README.md)
documents concrete support proposals and other named-pattern/stamp leads.

The first native attempt ended on unrelated TCGdex HTTP 503 for sv05-141. One
retry passes against verified revision 20, carrying all 116 records / 6,675
summaries and retaining all 95 active corrections / 75 fingerprints. Artwork
continuity still fails: 12 active McDonald's 2011 mappings missing, 226 exact,
zero changed, 25 added. This differs from the preceding candidate and does not
prove URL health. Publication remains held. No app/Core code, new build/tests,
signing, deployment or commit/push occurred. Comprehensive coverage remains open.

### 2026-11-03 — complete DP promo census and 22 exact product bindings

Read all 56 DP provider cards / 87 detailed objects and 76 discovered primary
products: 66 succeeded, ten explicit HTTP 400 responses were retained without
retry. Successful metadata covers 54 DP numbers in 57 products, plus nine
ordinary-set prerelease/staff products. A separate public identity-only pass
found no detailed product IDs; only DP20 has a flat product identity. Numeric
quotes were not retained and no paid provider was called.

Added 19 exact products for the complete currently reviewed DP LV.X cohort's
existing broad Holo objects, plus three unique Jumbo bindings (DP24/40/50).
Provider identity/stage/finish, primary marketplace number/name/listing and
independent release history corroborate the batch. All three Jumbo product
images were inspected. DP26/27 each have two distinct Jumbo foil objects and
remain unbound. No finish is invented and no Normal hold is added. Existing
ordinary supplement semantics can require explicit finish confirmation even for
an existing Holo object; this is the accuracy/friction tradeoff, not a new
scanner algorithm or complete named-pattern certification.

The [full DP review](docs/audits/pokemon-dp-promo-family-2026-11-03/README.md)
retains language exclusions for French-only DP54/55 and six reviewed uninstalled
Worlds base/staff bindings separately from ranked/number-error and signature
objects. No catalog row or holding was deleted. All prior 116 records and other
parsed input values remain exact. Current input is 75 descriptors / 138 records:
76 Jumbo, Eevee Cosmos, 41 earlier Holo minimums, 19 existing-Holo bindings and
one exclusion. These are not 138 new physical printings.

Normal native validation passes against verified revision 20: all 138 records,
6,675 summaries, all 95 active corrections and all 75 fingerprints preserved.
All 238 active artwork mappings are now retained exactly, with none missing or
changed and 28 added. This clears continuity for the latest candidate; older
failure receipts remain historical and URL health is unproven. No app/Core
changes, new build/tests, signing, deployment or commit/push occurred. Prior
mechanism test counts are not new all-cohort runtime evidence. Comprehensive
English coverage remains open.

### 2026-11-03 — POP Series finish/product census and English-only scope

Resumed after the owner pause with English-language physical cards as the only
catalog scope. Read all nine POP directories, 153 cards and 226 detailed objects.
Of 225 populated handles, 224 match reviewed names/numbers and one points to a
different card. All 162 linked and eleven newly discovered primary products
returned HTTP 200. Discovery inventory contains 160 cards and nine sealed packs;
four correctly matched World Deck products are not false group conflicts.

Added two approved exact-object product exclusions: Stantler POP 7 9 Cosmos
cannot use Kirlia 86467, and Umbreon POP 5 17 Holo cannot use independently
verified English Non-Holo 90153. Serebii plus primary metadata corroborate the
first; exact Pokumon/CardTrader entries plus provider/primary receipts support
the second. Both Normal controls remain exact. These price exclusions do not
remove disputed physical choices or reconcile saved-only historical links.
All prior 138 records and other parsed input values are preserved; current input
is 75 descriptors / 140 records, including three exclusions and 137 positives.

The [POP review](docs/audits/pokemon-pop-finishes-2026-11-03/README.md)
retains all evidence, two inspected adjacent English pattern/stamp products
uninstalled under the current whitelist, and the exact verification boundary.
Native attempt one exited 1 on unrelated XY108 HTTP 503. The one retry produced
the complete final report and three candidate artifacts before pause; its
session handle was missing on resume, so no observed exit code is claimed.
Baseline revision 20 was independently signature-reverified with exit 0.
All 140 authoring records, 95 active corrections, 75 fingerprints and 6,675
summaries are carried exactly.

Latest artwork continuity fails: 228/238 active mappings exact, ten EX Trainer
Kit Latias mappings absent after a secondary card-list HTTP 502, zero changed
and 28 added. Publication remains held; the earlier DP pass is retained for its
own bytes. No app/Core change, new app build/test, signing, deployment or
commit/push. English-only DP54/55 filtering still needs the proposed exact-card
exclusion support. Comprehensive English coverage remains open.

### 2026-11-04 — Conservative production refinement and recovery UI

Implemented the approved November scanner recovery, artwork-request scoping,
live Magic validation, All Games card-set filter, unavailable-checklist progress,
and exact slab-reference fixes. Preserved the pre-existing Browse lifecycle and
catalog authoring work. Release URL settings now live in the existing xcconfig;
publication, real URLs, and the price-feed activation remain owner gates.

Pre-change selected baseline: 369 passed / 3 failed cases (24 assertions).
Final focused verification: 115 passed / 3 skipped / zero failed, including
all 17 recovery-store tests. The Magic request-count test includes a forced
exclusive-write retry. Saved-artwork preservation and shared Magic discovery
validation were corrected after regression tests exposed overly broad changes.
Debug test and final generic Release simulator builds passed.
Full run: 3,077 passed / 19 skipped / 14 failed, including one host
crash; it preceded the final follow-ups. The exact-row merge expectation now
passes, baseline scanner failures recur, and remaining limitations are recorded
in RF-14. Concurrent centering edits arrived after the focused test binary was
built; they are preserved and outside these behavioral claims. Generated data
remains on T7.

Screenshot loop: existing `WholeCardScanner` route plus `recovery-saving` state;
normal recovery list/detail inspected, saving/Clear/Back states verified, another
row's actions remain enabled. Largest accessibility text wraps the new message;
native title truncation is retained, and scrolling at that size is unverified.
No physical-device or VoiceOver acceptance is claimed. See
[RF-14](docs/plans/release_followups.md#rf-14--november-production-refinement-acceptance)
for scope, evidence, and remaining gates. All changes remain uncommitted.

### 2026-11-04 — Centering boundary review and proposed sequence

Reviewed the supplied historical measurement brief against current source,
tests, product/centering contracts and retained November 1 Gengar evidence.
The [proposed sequence](docs/plans/centering-boundary-evidence-plan.md) prioritizes
preserving independent inner lines, explicit reference identity and localized
human review before native refinement. Automatic reporting remains disabled;
production code and existing thresholds were not changed.

Executed the independent annotation validator (10/10 records) and compiled an
unmodified-model geometry probe with artifacts on T7. A 1° synthetic print tilt
had LR/TB positional spreads of 22.657071/15.676128 pp; automatic squaring reduced
both to zero while retaining 50/50 headline ratios. This is geometry evidence,
not a physical accuracy interval. Retained Gengar outputs were inspected, not
rerun; the exact original historical images/scripts were not located. No sealed
holdout was opened, and no new iOS build/test or hardware acceptance is claimed.
The current contract pointer and documentation audit distinguish the proposal
from implemented behavior and preserve the automatic/guided evidence boundary.

### 2026-11-04 — Centering geometry/review slice, visual iteration

Implemented independent proposal geometry and immutable detector confidence,
with separate user review and automatic reporting still disabled. Existing
valid-edit, explicit Square/Undo, rotation and new-input behavior is covered by
the [slice receipt](docs/audits/centering-guided-repair.md#independent-inner-geometry-and-human-review--2026-11-04).
The final core selection passes 142 tests with one expected opt-in skip; the
earlier fixture and obsolete automatic-squaring failures remain recorded.

Screenshot loop 1: `Centering` pending/independent states, dedicated iPhone 17
Pro Simulator. The normal unowned build correctly presents the paid gate.
The first local capture build omitted `LOCAL_ONLY_SIGNING` and trapped while
initializing CloudKit; adding both existing local-only/UI-entitlement flags
restored launch without changing production code. Normal-size pending and
confirmed views, actual one-tap confirmation and the independent-edge PNG pass
inspection. Maximum accessibility text exposed clipped metrics and an oversized
overlay hiding the photo. The next iteration puts the accessibility layout in
a scroll view, wraps variation text and stacks controls; normal-size composition
is retained. Original failing captures remain on T7.

Screenshot loop 2: largest-type labels now wrap, but an actual swipe through
the photo moved a guide instead of scrolling. The accessibility layout now
keeps the zoomable/editable canvas in its own pane and scrolls readings and
controls separately. This preserves visible alignment context and prevents
reading gestures from changing measurements.

Final visual iteration passes: normal-size independent-edge view/export,
maximum-text readings and controls, actual scroll without geometry changes,
Square → Undo restoring variation, and actual Confirm at both sizes. The final
normal PNG is byte-identical to the inspected export. Rebuilt standard Debug
after the last layout change: **142 passed / one expected opt-in skip / zero
failures**, with all 143 selected methods present once in `Final-verified.xcresult`.
REQ-022 upper median 0.519570 s / maximum 0.570662 s remains within 0.8/1.5 s.
Combined current-method coverage is 174 passed / one expected skip across the
broad and final runs, not one full-final-binary suite. Source/binary/input/capture
hashes and reconciliation remain on T7. No detector threshold change, automatic
reporting, native-refinement promotion, holdout evaluation or device/release
acceptance. Documentation links and `git diff --check` pass; no commit or push.

## 2026-11-04 — centering boundary evidence, slice 2

Implementing the second boundary-evidence slice: explicit reference identity,
immutable native-coordinate alternatives and source provenance, and side-only
candidate repair. Unsupported designs require a deliberate reference choice;
that action also confirms reviewed frames. Automatic reporting and native
refinement defaults remain unchanged. Four focused boundary-model tests pass in
`Boundary-v1.xcresult`; expanded regression tests and non-debug compilation are
running. Visual loop targets `Centering` / `CenteringPrecision` with the
[slice checklist](references/centering_boundary_slice2_checklist.md).

Slice 2 visual loop 1: actual reference selection enables the guided ratios and
sharing, but the longer primary label truncates in the normal-size horizontal
control row. Move the unverified guidance above a dedicated action row, wrap the
estimate caveat, and align the metric/help wording with reference selection.
The initial capture remains in `ui-pending`; the seven-suite native run is green
at 179 passes and one expected opt-in skip before this presentation-only repair.

Slice 2 visual loop 2: the complete reference action and estimate caveat now fit;
maximum text wraps and scrolls with the photo in its separate pane. Actual
artwork/printed-reference selection, no-reference abstention, side choice and
Undo work. The final focused run has 147 passes and one expected opt-in skip.
Manual interaction exposed a stale DEBUG receipt: its starting geometry survived
later exports. Refresh export receipts from the matched snapshot and distinguish
synthetic fixtures and user-adjusted guides before the final evidence capture.

Final slice 2 evidence: seven-suite broad pass **179 passed / one expected opt-in
skip / zero failures**; after presentation repair, core suites + Square + latency
**147 passed / one expected skip**; after the DEBUG-only receipt correction,
boundary + export **55/55 passed**. All final selections have exact method
inventories. Combined latest coverage is 180 methods, not one final-binary broad
run. Final latency upper median **0.506341 s**, maximum **0.557617 s**; unchanged
0.8/1.5 s limits pass. Optimized Release compilation passes for final production
code; the last correction is excluded from Release.

The final rendered loop passes: complete normal-size action, maximum-text
reference choice/scrolling, no-reference abstention, alternative-edge controls,
independent lines and labeled PNGs. Actual side choice changes one native line,
leaves seven fixed and retains detector confidence; matched export evidence
confirms the result. Actual Undo restores geometry and provenance exactly.
The DEBUG receipt now describes the exported snapshot and labels synthetic or
user-adjusted geometry honestly. Source/binary/input/capture hashes and original
failed receipts remain on T7. No automatic reporting, threshold tuning, holdout
evaluation, physical-device acceptance, commit or push.

# 2026-11-04 — Centering native research evaluated; promotion withheld

Implemented slice 3's bounded evaluator entirely in the test target, with 36
recorded signal/scale configurations, competing native tracks, omitted-band
stability, per-side abstentions, revision cancellation/cache and process-memory
instrumentation. The existing ten development images produce retained raw
attachments and per-configuration/subgroup summaries. Their failures show that
more precise local fitting does not yet identify the correct reference. No
production detector setting is promoted; the accuracy exit and REQ-040 remain
open, and the user confirmed no additional capture set is currently available.

Final simulator verification: 92 passed, one expected opt-in V2b performance skip,
zero failed across 93 selected methods, with exact inventory reconciliation.
Production upper-median latency is 0.532916 s and maximum 0.585268 s. Research
cost and process-memory observations remain separate from that production gate.
Evidence: T7 `CodexBuilds/CardScanner-CenteringSlice3-20261104`; implementation,
initial failures and limitations are in the
[research receipt](docs/audits/centering-guided-repair.md#bounded-native-research-evaluation--2026-11-04).
Proceeding to independent guided geometry/review slices without changing the
headline ratio convention, opening automatic reporting or reading the holdout.

# 2026-11-04 — Centering common-axis measurement and boundary scenarios

Completed slice 4's model under a prespecified five-position diagnostic contract.
Common-row/column samples, margin variation and actual interior transform checks
are separate from the unchanged endpoint-average headline. Explicit one-edge
alternatives recompute the full transform and both axes; local perturbations
remain separately labeled assumptions. Invalid scenarios remain rejected and
unmatched image evidence becomes unknown after edits.

The final eight-suite centering selection executed 193 methods: 192 passed, one
expected opt-in skip, zero failed, with exact inventory reconciliation. Production
upper median is 0.498864 s and maximum 0.544352 s. Evidence, initial failures and
tested source snapshots are retained on T7; see the
[spatial receipt](docs/audits/centering-guided-repair.md#spatial-measurement-and-explicit-sensitivity--2026-11-04).
No physical-device or automatic-accuracy acceptance follows. Slice 5's narrow
presentation amendment is recorded before implementing its optional review UI.

# 2026-11-04 — Centering optional comparison and qualified reporting

Implemented slice 5: optional original/perspective review, focused current versus
alternative edge inspection with native pixels, recorded support/exclusion bands,
undoable selection and qualified original-photo PNGs. Common-axis variation is
separate from explicit boundary-choice sensitivity and unknown accuracy. Revision
guards retire old comparisons, renders and exports after edits, rotation or new
input. Default confirmation remains the existing reference choice; pending
selection never reveals ratios or upgrades detector certainty.

The final ten-suite centering run has 208 passes, one expected opt-in V2b benchmark
skip, zero failures and exact method reconciliation. Production upper median is
0.502201 s and maximum 0.555615 s. The 36-setting research accuracy summaries
exactly match slice 3's failed exit; no setting is promoted. iPhone/iPad normal
and maximum-text screenshots, actual selection/Undo/reference interaction and
matched PNG receipts are retained on T7. The final iPad comparison uses the
available width; the large-text review puts the edge action before explanatory
copy. See the [review receipt](docs/audits/centering-guided-repair.md#optional-review-and-qualified-reports--2026-11-04)
and [checklist](references/centering_boundary_slice5_checklist.md).
The optimized arm64 Release simulator build also passes with standard Release
conditions; source/binary/input/capture hashes and finalized receipts are retained.

Automatic reporting and production native refinement remain disabled. No
additional capture set is available; REQ-040, independent/calibrated measurements,
physical VoiceOver/device checks and release acceptance remain open. No commit
or push was performed; unrelated user work is preserved.

# 2026-11-04 — Centering display agreement and ordinary review entry verified

Strengthened the existing review test at the actual SwiftUI display surface:
48 synthetic landmarks across three photo rotations, two panel widths and 2×/3×
scale meet the unchanged one-device-pixel/half-point limits (worst 0.857242 pixels
and 0.290788 points). Focused verification has 23 passes, zero skipped/failed and
exact method reconciliation. Production source is unchanged from the previous
208-pass/one-skip regression and passing Release build.

Exercised the ordinary More menu paths without the direct review shortcut.
Perspective review opens/dismisses; Exact Values opens the nested edge comparison,
selection returns to its parent with updated ratios, Undo restores the original,
and Done returns to the card. Supplemental receipts, source snapshot and inspected
screenshots remain on T7; see the [guided repair ledger](docs/audits/centering-guided-repair.md#supplemental-display-and-ordinary-entry-verification).
No new capture set is available. The failed automatic-accuracy exit, REQ-040 and
physical-device/VoiceOver gates remain open; automatic reporting stays disabled.

# 2026-11-05 — Existing-card accuracy made explicit; first detector correction

The owner clarified that accuracy on the current test cards is the immediate
goal and corpus expansion must not block that work. Added a direct production
accuracy test for untouched initial guides, keeping the existing rectified
headline convention, 2 pp limits and annotations. Guided/UI test passes are no
longer the only visible test result for these images.

The first change uses signed border transitions and coherent line scoring only
for identified classic Pokémon backs. Three LR errors fall from 10.72/24.90/14.12
pp to 3.20/0.89/0.94 pp. Two of nine annotated references now pass both ratio
limits; seven still fail. A broader Magic scoring experiment regressed and was
excluded. The no-reference case remains unavailable and automatic reporting is
still disabled. The full printed-frame versus artwork-window reference for
fronts is being clarified; no annotation has been changed.

Focused verification: 139 passed, one expected opt-in skip, one failing accuracy
method (11 axis assertions), exact method inventory. Source snapshots, measured
coordinates, inspected overlays and intermediate failed results are retained on
T7 `CodexBuilds/CardScanner-ExistingCards-20261105`. See the
[current accuracy receipt](docs/audits/centering-guided-repair.md#existing-card-accuracy-first--2026-11-05).
This is unfinished accuracy work, not completion or generalization acceptance.
The separate production latency selector passes: upper median 0.553710 s and
maximum 1.019690 s, within the existing 0.8/1.5 s limits.

# 2026-11-05 — Magic border selection and native reference-angle audit

Classic Magic backs now retain the first supported dark-to-light printed-field
boundary, comparing nearby fits within its sampling width. Both historical
Magic images pass the unchanged 2 pp ratio limits: 0.84/0.88 and 0.40/1.61 pp.
The current set has four ratio passes, five failures and one correct abstention.
All 44 available corpus hashes match the manifest; 34 files remain unannotated
and unscored, including the still-sealed ten-image interim holdout.

The focused simulator run has 140 passed, one expected opt-in skip and one
failed accuracy method (seven assertions), with exact method reconciliation.
Production latency passes at 0.544637 s upper median and 0.621313 s maximum.
Automatic reporting remains disabled; no annotations or tolerances changed.

Overlay review exposed suspect reference identity and angles. The historical
ground-truth rederivation translates seed lines instead of fitting observed
edge points. Added a separate native pixel audit which retains observations,
rejections, hashes and candidate overlays without importing detector output or
promoting ground truth. Four known-pixel tests pass; ten outer and nine inner
audits retain unsupported sides explicitly. See the
[current ledger](docs/audits/centering-guided-repair.md#magic-borders-and-reference-audit--2026-11-05).
Reference adjudication and the remaining detection work are unfinished.

# 2026-11-05 — Front border coherence and all-image determinism

The profile selector now tests earlier peaks for supported straight boundaries
before accepting a stronger interior banner. Local observed points and robust
line consensus preserve independent angles. Zapdos improves from 0.71/26.39 pp
LR/TB error to 0.27/0.94 pp; the historical set now has five ratio passes, four
failures and one correct no-reference result. The wider joint-line experiment
regressed safety and accuracy and was removed; its failed artifacts are retained.

Final focused simulator verification: 142 passed, one expected skip, one failed
accuracy method (six assertions), with exact inventory reconciliation. Latency
passes at 0.522911 s upper median and 0.599924 s maximum. A separate two-test
follow-up passes five-run determinism for each of the ten annotated images and
exact optimized/reference geometry equivalence. All annotations, acceptance
limits and the manual reporting gate are unchanged.

Original-image review now covers the other 24 development files. Two additional
Pokémon backs have independent provisional native line candidates; one Magic
back has a partial proposal. None is promoted to ground truth or counted as a
pass. The [current ledger](docs/audits/centering-guided-repair.md#front-border-coherence--2026-11-05)
records remaining reference concerns, the 44-image scope and retained evidence.

# 2026-11-05 — Bowed printed-border recovery

Clefairy's actual bottom print boundary bows in the photo. A bounded quadratic
support check now recovers it when the straight fit fails, replacing the internal
text-bar fallback. At least 25/31 observations across all five bins are required;
the straight guide retains the real points and their residual. The app explains
the approximation and declines automatic certainty. Human confirmation leaves
that confidence unchanged. Unsuccessful tangential-strip experiments were removed.

The focused simulator run has 145 passed, one expected skip and one failed
historical accuracy method (six assertions), with exact inventory reconciliation.
The new boundary regression, all-ten-image repeated determinism, optimized/reference
equivalence, export and corpus checks pass. Latency upper median is 0.557495 s,
maximum 0.608998 s. Historical ratio acceptance remains 5/9 plus a correct
no-reference result; annotations, tolerances and automatic reporting are unchanged.
The initial broad run's test compile typo was corrected before this result.

Corrected the visibly swapped game categories for IMG_0797 and IMG_0803, recording
the changes in the manifest. All 44 file hashes and holdout assignments remain
unchanged. The [current ledger](docs/audits/centering-guided-repair.md#bowed-printed-borders--2026-11-05)
records the approximation, remaining accuracy gaps and retained evidence.

# 2026-11-11 — Centering review follow-up

The selected panel was 123 pt shorter on the retained angled fixture. Confirm
shares the nudge row at standard text size. The card refit after a guide drag,
confirmation and deselection at fit zoom. The angled-photo warning persisted
after confirmation, and the guide-check-only warning cleared. The cyan end
grips cleared the corner grips.

The first corner capture stacked decimal coordinates at standard text size.
The revised Exact Values sheet shows X and Y side by side at standard size and
stacks them at the largest accessibility size. Simulator accessibility controls
incremented X and Y by 1 px. The tilt captures show 0.03°, under 0.01°, and Square
after the explicit Square action. VoiceOver operation and physical-device
behavior are unverified.

The six requested test classes passed on Centering Review 2026-11-11 with
`TradingCardScanner-ProfileLocal` and `DebugRemoteLocal`, at `7daef56` plus the
working tree. The result bundle records 159 passed, one opt-in native refinement
benchmark skipped, and zero failures. Captures used the existing local
Collector Tools build flag. The build, `Verified.xcresult`, and captures are
under `CodexBuilds/ScanStash-CenteringReviewClosure-20261111` on the external SSD.
See the [centering workflow plan](docs/plans/centering-boundary-evidence-plan.md).

## Card share identity and rarity, 2026-11-18

The bundled One Piece audit found that all 4,153 verified printings across
130 releases embed the code in the collector number. For 3,065 of those
printings, the set title repeats that code too. The same formatting test
covered Pokémon, Magic, Lorcana, and Yu-Gi-Oh!, including reprints with
distinct release and collector-number codes. Retained Bandai card lists
provided exact rarity matches for 3,986 verified One Piece printings.

At `6c4be2ad` plus working changes, 65 selected ProfileLocal tests passed
with no failures or skips on the Share Finish Review iPhone simulator
using DebugRemoteLocal. This included the two EB05 integration tests,
share content and rendering, and forward compatibility. Nine targeted
Python tests passed. The game boundary audit flagged pre-existing
branches in its central services.

The `CardShareReview` route with `buy-one-piece` showed the full set title,
`EB05-061` once, `Secret Rare · Alt Art`, the independent Foil badge, and
the asking price and Share controls within the sheet. The capture uses
fixture artwork and market history. At Accessibility 3, the card metadata
fits in the preview and the asking-price field pushes Share below the
visible sheet. Evidence is on the T7 SSD under
`CodexBuild/card-share-identity-20261118/nami-final/` and
`TradingCardScannerDerivedData/card-share-identity-final-20261118.xcresult`.

## 2026-11-22 — Card Detail copy count

The `OwnedPriceReview` route with `catalog-multi-18-copies` shows the
$0.06 quote and `− 18 +` side by side at small and default text sizes. The
controls move below the price where the tile is too narrow. Inspected six
Dynamic Type sizes on an iPhone 17 Pro simulator. Both digits stayed on
one line and the Finishes heading and chart hint fit at Accessibility 5.

At `251df8ec` plus working changes, ProfileLocal `DebugRemoteLocal` ran
`DetailDeletionRenderTests` and `ViewConstructionSmokeTests` on the iOS 27.0
iPhone 17 Pro simulator. All 17 tests passed with zero skips. Evidence is on
the T7 SSD under `CodexBuild/card-detail-quantity-20261122/verified-screenshots/`
and `TradingCardScannerDerivedData/card-detail-quantity-verified-20261122.xcresult`.

The stacked layout now centers the price and quantity below the finish
name. Accessibility sizes use the stack when both are displayed, and the
price remains slightly larger than the count. The `centered-screenshots/`
captures show the inline row at default size and the centered stack at the
largest standard size and Accessibility 1. At `251df8ec` plus working
changes, the same 17 ProfileLocal tests passed with zero skips on retry
after a simulator launch interruption. The result bundle is
`TradingCardScannerDerivedData/card-detail-centered-quantity-retry-20261122.xcresult`.

The finish price now uses Title 3 for a 20 pt base size. The existing
18-copy fixture showed the larger amount beside the controls at default
size and above them at the largest standard size and Accessibility 1.
Captures are in `price-font-screenshots/` on the T7 SSD. At `251df8ec`
plus working changes, all 15 ProfileLocal `DetailDeletionRenderTests`
passed with zero skips on retry after a simulator launch interruption.
The result bundle is
`TradingCardScannerDerivedData/card-detail-price-font-retry-20261122.xcresult`.

The finish price uses the set name’s expanded bold system typeface at a
28 pt base size, with a green tint and more space above the quantity.
The $0.06 and 18-copy fixture was inspected at default and Accessibility
1–5 on an iPhone 17 Pro simulator. The workspace build hit a ScannerView
type-check error, so verification used `251df8ec` with the Card Detail
changes applied in isolation. ProfileLocal DebugRemoteLocal passed all
15 `DetailDeletionRenderTests` on iOS 27.0. Captures and `matched-tests.xcresult`
are on the T7 SSD under `CodexBuild/card-detail-serif-review-20261122/`.

# 2026-11-22 — Working tree review

Trade Analyzer keeps fractional-cent quotes through quantity calculations and
rounds each side’s subtotal to cents for cash balancing. Review waits for
confirmed scans to resolve and explains why a quote is unavailable. Browse
resumes cancelled price checks after displaying cached quotes, and Card Detail
replays missed catalog changes and keeps its checking state through price fallback.

At `251df8ec` with working changes, ProfileLocal `DebugRemoteLocal` on the
iOS 27.0 iPhone SE (3rd generation) simulator ran 719 selected tests. Of those,
717 passed, one live Yu-Gi-Oh! feed test was skipped, and one Browse pagination
render test reported a duplicate request. The pagination test passed all three
isolated reruns against the same build. Result bundles are
`worktree-review-verified-20261122.xcresult` and
`worktree-review-pagination-retry-20261122.xcresult` under
`/Volumes/T7/TradingCardScannerDerivedData/`.

Inspected Trade Analyzer’s 20-for-1 fixture on the same simulator. The scan
controls and receipt fit outside the card guide. Review showed both cash fields,
the $5.60 difference and the matching balance action at default text size. The
summary stacked at Accessibility 5. Captures are under
`/Volumes/T7/CodexBuild/worktree-review-20261122/`.

# 2026-11-22 — Review Trade usability

Review Trade leads with the estimated difference or quote status. The cash
fields stay aligned as subtotals change and stack at larger text sizes. An
invalid edit has an inline error and can be discarded while keeping the last
valid amount. Undo remains visible after a card is removed.

On `0f08c7c1` with working changes, ProfileLocal `DebugRemoteLocal` ran 157
scanner and view smoke tests on the iOS 27.0 iPhone SE (3rd generation) simulator
with zero failures or skips. The final typography pass ran six focused trade
and view tests with zero failures or skips. Result bundles are
`final-tests.xcresult` and `trade-and-view-final.xcresult` under
`/Volumes/T7/CodexBuild/TradeReview-20261122/`.

Simulator interaction checks covered balancing to the cent, discarding a third
decimal digit while keeping valid cash, changing quantity, moving a card,
undoing a removal, and switching sides at Accessibility 5. Screenshots in the
same directory cover iPhone SE and iPad mini, dark appearance, and French
number formatting with partial quotes.

# 2026-11-25 — Release blocker preparation

Updated the local Bluehost drafts and their Markdown sources for operator-funded
JustTCG pricing and App Check. Checked both HTML route layouts, reciprocal links
and the support email link. The public support route still returns HTTP 404.

On `cf59824f`, the Hosting configuration validator, 10 Hosting restore tests,
35 local pricing-proxy tests, and proxy type checking passed. The production
market feed and catalog pointer still return HTTP 509, and Firebase billing is
disabled. Live page publication, backend deployment, Release configuration, and
TestFlight verification remain open.
