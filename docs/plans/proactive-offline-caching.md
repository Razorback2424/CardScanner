# Proactive offline caching

**Status:** current plan, 2026-12-09. All engineering workstreams so far are merged into `main`: shared infrastructure (#210), the Magic price table (#211), the unsigned Pokémon mapping candidate with its scope cap (#212), the details and artwork design (#214), prefetch activation readiness (#217), display-only offline Magic pricing in Scanner and Price Check (#218) and cache-first display of on-demand artwork (#220). **This initiative is closed for engineering (owner, 2026-12-09):** no further proactive artwork downloading or wider offline caching is planned now. Every prefetch switch and the L4 scope control are off. Nothing has been signed or published. What remains before activation is listed in [Remaining before activation](#remaining-before-activation): mainly commercial permissions, plus device validation. Public use waits on the [commercial data-use release gates](release_followups.md#commercial-data-use-release-gates).

**Goal:** the app becomes more complete offline because it is installed, not because the user opened every card. Prices first; card details and artwork later, under their own limits.

**Constraints that apply to every step:**

- Use the existing price feed, price authority and mapping checks. Prefetching only fills the existing group cache. Prices are still worked out when a card is shown, through the current lookup.
- Prefetching never writes collection prices, saved quotes or portfolio history.
- Use the existing background refresh (`BackgroundPriceRefresh`). No second scheduler.
- Replaceable catalog and price data stays under the 300 MB limit in [`offline-catalog-delivery-plan.md`](offline-catalog-delivery-plan.md). No larger allowance is assumed.
- Kept separate from catalog activation and centering work.

## Workstreams

This plan is the tracker. Each workstream updates its own row and builds on the shared infrastructure merged in #210: the per-provider switches, protected eviction, the prefetch budget and diagnostics. None may add a second cache or a second price authority.

| Workstream | Branch / PR | State | Gate |
| --- | --- | --- | --- |
| Shared infrastructure | [#210](https://github.com/Razorback2424/CardScanner/pull/210), merged 2026-12-09 (`78295de8`) | Done; all switches off. [Activation requirements](#before-any-prefetch-switch-is-turned-on) met by Workstream A | — |
| Prefetch activation readiness (A) | [#217](https://github.com/Razorback2424/CardScanner/pull/217), merged 2026-12-09 (`86741185`) | The three [activation requirements](#before-any-prefetch-switch-is-turned-on) done and tested for the price-feed and Magic bulk prefetchers through one shared `OfflinePrefetchRunGuard`; all switches stay off | L1 closed for v1.0 (residual risk accepted, 2026-12-10); L2–L5 unchanged; licensing is now the remaining activation dependency |
| Magic compact offline price table | [#211](https://github.com/Razorback2424/CardScanner/pull/211), merged 2026-12-09 (`37904776`) | Done; switch off; display-only. Activation requirements met by Workstream A (see below). Real-catalog table measured at 2.8 MB (see [below](#magic-compact-price-table-built-off)) | L3 before release |
| Offline Magic pricing in Scanner and Price Check (B) | [#218](https://github.com/Razorback2424/CardScanner/pull/218), merged 2026-12-09 (`8524ae93`) | Done, display-only. Scanner receipts and Price Check show an eligible table price while the live check runs; nothing saves it. Inert while the #211 switch is off. See [below](#offline-magic-pricing-in-scanner-and-price-check-display-only) | L3 before release |
| Pokémon mapping expansion (unsigned candidate, scope stays capped) | [#212](https://github.com/Razorback2424/CardScanner/pull/212), merged 2026-12-09 (`caba9730`) | Tooling merged; unsigned revision 3 candidate built (manifest `1fd3ce80…`, parent revision 2): 23,917 exact bindings (301 reviewed + 23,616 generated) across 131 marketplace groups. Of 38,264 browsable printings, 23,909 are mapped, 9,404 ambiguous and 4,951 have no market product ([report](../research/pokemon-market-mapping-coverage/2026-12-09/README.md)). `publisher/pokemon-price-scope.json` holds the distributed scope at the 301 reviewed lanes in 7 groups. Not signed or published | L4 before the feed widens; owner signature for revision 3 |
| Card details and thumbnails (C) | [Design](offline-card-details-artwork.md), [#214](https://github.com/Razorback2424/CardScanner/pull/214), merged 2026-12-09 (`ff005271`) | Design done; no separate detail prefetcher unless offline validation finds a gap. [Cache-first display](offline-card-details-artwork.md#cache-first-artwork-display-implemented) of on-demand artwork merged in [#220](https://github.com/Razorback2424/CardScanner/pull/220) (`e5d4acf5`); workstream closed. Pokémon artwork stays PNG (WebP evaluated, not adopted). No thumbnail prefetcher built or planned now | L5; Workstream A safeguards before proactive downloads |
| Live price-feed prefetch | #210 switch `OFFLINE_PREFETCH_PRICE_FEED` | Off | L2 |
| v1 catalog copy removal | — | Deferred to the January 5, 2027 review | — |

## Remaining before activation

Engineering for the price-feed and Magic prefetchers is complete and tested on the simulator with local fixtures. Turning any switch on still needs:

| Kind | What | Applies to |
| --- | --- | --- |
| Commercial decision | L2 (L1, the R2 mirror itself, closed for v1.0 with residual risk accepted on 2026-12-10; that does not decide L2) | Price-feed prefetch |
| Commercial permission | L3 | Magic table, offline Magic pricing |
| Commercial permission | L4, plus the owner's signature for Pokémon revision 3 | Wider Pokémon price distribution |
| Commercial permission | L5, per provider and data type | Any proactive artwork download |
| Device validation | Background-window completion, memory with the whole feed cached, and Magic ingestion time and memory on a phone (see [Not yet measured](#not-yet-measured)) | Each switch, before it is turned on |
| Acceptance | The [consolidated acceptance checklist](#consolidated-acceptance-checklist) below | Consolidated offline caching acceptance session |
| Not engineering-ready | Artwork thumbnail prefetcher (not built) | `OFFLINE_PREFETCH_THUMBNAILS` |

Device validation is not required while every switch stays off.

### Consolidated acceptance checklist

Deferred from #211, #214, #218 and #220 by owner decision, 2026-12-09. None of these blocks a merge or is needed while every switch stays off. Run them together in one acceptance session, on a phone where noted.

| # | Check | From | Where |
| --- | --- | --- | --- |
| 1 | Browse card detail: Magic table price fallback (with a table installed) | #211 | Simulator |
| 2 | Settings → Diagnostics → Offline Availability: switch rows, last prefetch runs, storage | #210, #211 | Simulator |
| 3 | Scanner receipts: "Offline price · checking", "Offline price" and "Offline · last known" | #218 | Simulator |
| 4 | Price Check: the "Offline · " provenance and its explanation | #218 | Simulator |
| 5 | Portfolio row thumbnails (34 × 46 and 38 × 52 pt): sharp enough at thumbnail size, no blank or flicker | #220 | Simulator, then phone |
| 6 | Cache-first artwork on a phone: time to first artwork, scrolling in Collection and Browse, memory | #220 | Phone |
| 7 | Card details offline for all five games (no detail field missing) | #214 | Phone, airplane mode |
| 8 | Before each switch is turned on: background-window completion, memory with the whole feed cached, Magic ingestion time and memory | #210, #211, #217 | Phone |

## Step 0: measurements (2026-12-08, read-only)

Feed build `0a26814a…` (source build `2026-12-08T20:09:21Z`), measured from its file list without downloading the groups.

| What | Result |
| --- | --- |
| Whole R2 price feed | 692 groups, 13.5 MB raw. About 1.4 MB over the network (three sampled files compressed to about 10%) |
| By game | Yu-Gi-Oh! 613 groups / 11.7 MB · One Piece 52 / 0.7 MB · Lorcana 20 / 1.0 MB · Pokémon 7 / 0.1 MB |
| Stored on the phone | About 0.91× raw (26 saved groups compared), so about 12 MB for the whole feed |
| Group cache limit | 128 MiB, least-recently-used first. The whole feed uses under 10% |
| Full refresh cost | 1,384 requests at the existing 0.1 s spacing, about 2.5 minutes |
| Saved quote row | About 530 bytes (local-only portfolio store) |
| Magic | 108,460 printings. Scryfall's `default_cards` file is 81 MB compressed; batched collection requests would take about 1,447 calls |
| Pokémon | The feed carries only the 7 groups behind the 301 reviewed mappings in Pokémon v2 revision 2. Other printings price from TCGdex per card. The Browse set-level price path uses pokemontcg.io |

**Storage.** A simulator test state (not a user's phone) held about 300 MB of replaceable data before any prefetch. Price groups were 0.7 MB of it. The largest single item was the One Piece v1 catalog: two full copies (current and previous), 98 MB.

**v1 catalog copies after v2 (source check on `main` `b7922de3`).** One Piece, Lorcana, Pokémon and Yu-Gi-Oh! all run v2 in `remoteAuthority` mode. Under v2, `OnePieceCatalogBootstrap` builds the v2 coordinator and never constructs `OnePieceCatalogReleaseStore`, and no code deletes its slot files (`BrowseCatalogCache/OnePieceCatalogReleases/`). An install that ran One Piece v1 before upgrading keeps about 100 MB it no longer reads. Pokémon still constructs its v1 release store through `PokemonCatalogCoordinator`, so its copies may still be in use. Retiring orphaned v1 copies is catalog work. It is the main source of storage headroom, and it needs the rollback question answered first (see decision 3).

**Conclusion.** Caching every price is feasible for One Piece, Lorcana and Yu-Gi-Oh! (about 12 MB, no prioritization needed at today's feed size). Magic is feasible with a compact on-device table built from Scryfall's bulk file. Complete Pokémon coverage is not feasible from the phone today.

## Owner decisions (2026-12-09)

The owner split these into engineering approvals, which apply now, and commercial data-use permissions, which are release gates. **Approving an engineering change does not grant permission from a data provider.**

| Area | Engineering: approved now | Commercial: release gate |
| --- | --- | --- |
| 1. Whole TCGCSV-derived feed on phones | Build and validate comprehensive caching with authorized test data (local fixtures). Keep public prefetch off. | L2 (whole-feed retention). L1 (the existing R2 mirror itself) was closed for v1.0 with residual risk accepted on 2026-12-10 ([decision](../release/launch-contract.md#tcgcsv-pricing-posture-for-v10--owner-decision-2026-12-10)); written clarification from TCGplayer is now a post-launch milestone, not a gate. |
| 2. Scryfall bulk data (Magic) | Bulk-file ingestion into a compact local price table. | L3. Card information, current prices and offline access stay free. Offline access is not exclusive to subscribers. |
| 3. Pokémon price coverage | Comprehensive mapping work inside the signed v2 authority, keeping exact printing and finish validation. | L4. Rights for any Pokémon groups added to the distributed feed. JustTCG is a candidate commercial source that fits the existing architecture. |
| 4. Old v1 catalog copies | Remove downloaded v1 catalogs after the January 5, 2027 rollback review, once v2 recovery and collection compatibility are confirmed. Keep the active v2 catalog, required recovery catalogs, signed server history and all user data. | None |
| 5. Card details and artwork | Provider-aware caching, in this order: details; thumbnails for owned cards; thumbnails for recently browsed sets; wider thumbnails where authorized. Full-size artwork stays on demand. | L5, per provider and data type. |

**v1 copies (decision 4):** the bundled v1 catalog can be much older than the last downloaded v1 revision. A rollback to it could lose newer sets, printings and mappings. Removal therefore waits until v2 recovery is shown to work on its own.

### Monetization boundary (decision 2)

Charge for features we built ourselves, never for access to third-party card data.

| Feature | Tier |
| --- | --- |
| Card browsing and information, current prices, offline card information | Free |
| Advanced portfolio analytics, advanced centering, advanced collection tools, custom reports and exports | Possibly Pro |

This makes compliance easier to defend, but it does not by itself prove that every paid feature meets each provider's policy.

## Step 1: implemented (merged in #210)

- **Five price states in one place.** `PriceDisplay.availability(now:)` returns current, stale, historical, unchecked or confirmed unavailable. Age comes from the provider's capture (`effectiveAsOf`), never from the latest check. `PriceDisplay.state(now:)` now derives from it, with unchanged results.
- **Download age vs display age.** These were already separate: `TCGCSVPriceMirror.maxDownloadAge` (7 days) and `refreshAfter` (6 h) decide when a group is downloaded again, and the displayed age comes from the feed's `sourceFetchedAt`. Step 1 documents this and changes neither.
- **Priority-aware group eviction.** `TCGCSVSnapshotFiles.save(_:as:retention:)` can mark a group `speculative` with an extended attribute on its own file, so nothing is duplicated. Any ordinary read clears the mark.
  - **Protected writes** (a collection refresh or a screen the user opened) are the only writes that evict. They remove speculative groups first, then protected groups least-recently-used first.
  - **Speculative writes evict nothing**, speculative groups included. Before writing, a speculative save checks that it fits in free group-cache space; if not, it is refused and the existing file, including a protected group it would have refreshed, stays as it was.
  - **Refreshing a protected group speculatively** keeps it protected.
  - Tests: `PriceGroupRetentionTests`.
- **Offline Availability diagnostics.** Settings → Diagnostics → Offline Availability shows, from local data only:
  - collection prices and saved prices by the five states
  - price groups on the device, including those downloaded ahead of need
  - replaceable storage against the 300 MB limit, by location
  - the last background run

## Shared prefetch infrastructure: implemented, off (merged in #210)

- **Per-provider switches** (`OfflinePrefetchSource`): price feed groups, Magic bulk prices, card details and artwork thumbnails. A switch is on only when the build sets its Info.plist value to `enabled`. No configuration sets one. Settings → Diagnostics → Offline Availability shows each switch and the last prefetch run.
- **Price-feed prefetch** (`OfflinePriceFeedPrefetcher`):
  - **Where it runs:** at the end of the existing background processing task, only after the collection refresh and portfolio work. No new scheduler.
  - **When:** Wi-Fi only. It skips cellular, constrained networks and Low Power Mode.
  - **Yields:** it stops when the app comes forward or the task is cancelled.
  - **Storage:** the starting figure is measured on disk and includes every catalog and cache location. Each group is charged twice its raw size (the stored group plus a possible copy in the shared HTTP cache). The run stops before the total would pass 300 MB minus a 20 MB margin, which also covers one atomic write's temporary file. The 128 MiB group-cache cap applies as well.
  - **Integrity:** it downloads only groups listed in a verified v2 manifest, checking each file's hash, and stops if the feed publishes a new build mid-run.
  - **Writes:** groups are stored as speculative. It never touches the in-memory working set, collection prices, saved quotes or portfolio history.
  - **Recovery:** each group is saved atomically. The next run skips groups already at the current build, so an interrupted run resumes.
- **Price lookup:** unchanged. A prefetched group is read through `quote(...)` with the existing mapping and authority checks. The first read protects the group from eviction.
- **Not done:** the switch stays off until L1 and L2 close. Nothing has run against the live feed.

### Before any prefetch switch is turned on

From the owner's #210 review (2026-12-09). Done for both the price-feed prefetcher and the Magic bulk prefetcher by Workstream A ([#217](https://github.com/Razorback2424/CardScanner/pull/217)), through one shared safeguard, `OfflinePrefetchRunGuard` in `OfflinePrefetch.swift`. A future prefetcher (for example artwork thumbnails, [Step 3](#step-3-card-details-and-artwork)) reuses the same guard. These requirements do not replace the licensing gates.

1. **Wi-Fi stays enforced for the whole run.** Done. Each check requires a Wi-Fi interface (`NWPath.usesInterfaceType(.wifi)`), so a cellular path the system does not mark expensive is refused, and also refuses expensive and constrained networks and Low Power Mode. A failed check stops the run with `.conditions`. Groups already stored, the download's resume data and a downloaded bulk file are kept, so the next run resumes. Checks run at fixed points, not continuously:
   - Price feed: before every group download. A group already downloading (at most 16 MB) finishes; the next one is not started. The group requests themselves do not refuse cellular.
   - Magic: at the start, every 5 s during the bulk download and ingestion, and before ingestion starts. A change is noticed within about 5 s, and the download is cancelled with its resume data kept. Between checks, the download request itself refuses expensive and constrained networks, but not an inexpensive cellular path or Low Power Mode.
2. **The storage budget is rechecked during the run.** Done. Replaceable storage is measured on disk again every 10 s during price-feed groups, every 5 s during the Magic download and ingestion, and once more before the Magic table is replaced. Bytes the run stored since the last measurement count on top of it. Each check reserves what the next step may still add, temporary files included:
   - price-feed group: twice its raw size (the stored copy, whose atomic-write temporary becomes that copy, plus a possible HTTP-cache copy);
   - Magic download: twice the bulk file (the system's in-progress download file is outside measured storage) plus the 8 MB table reserve;
   - Magic ingestion: the table reserve;
   - Magic replace: twice the new table (its atomic-write temporary, then the replaced table while a reader maps it).
   The run stops with `.storageBudget` before passing 300 MB minus the 20 MB margin.
3. **A superseded build never overwrites newer data.** Done.
   - Price feed: after a group downloads and before it is saved, the source asks the host for the published build again. If it is no longer the manifest's build, the group is discarded and the run stops with the new `.superseded` reason ("Stopped: newer prices exist"); the next run starts from the newer manifest.
   - Magic: a Scryfall snapshot older than the table on disk is not downloaded, and the atomic replace itself (`MagicOfflinePriceTable.install`) refuses to replace a table with a newer `updated_at` (compared at the table's millisecond precision).
- **Tests (local fixtures only):** `OfflinePriceFeedPrefetchTests` and `MagicOfflinePriceTableTests` cover each requirement on each prefetcher: a network or power change mid-run, storage growth mid-run (and an exact fit allowed), and a newer build or snapshot. Counts are in `progress.md`.
- **Not done:** nothing ran against the live feed or Scryfall, and nothing was tested on a device. Every switch stays off.

## Magic compact price table: built, off

Merged in #211. Switch `OFFLINE_PREFETCH_MAGIC_BULK` stays off in every configuration.

- **Measured, 2026-12-09:** one manual download of Scryfall's `default_cards` file (`updated_at` 2026-12-09T10:07:24Z, 81.4 MB compressed), kept in the session scratchpad and not committed.

  | What | Result |
  | --- | --- |
  | English paper printings in the file | 108,466 |
  | Printings with at least one USD price (table rows) | 101,215 |
  | Table on disk | 2,834,052 bytes (2.8 MB); 28 bytes a row plus a 32-byte header |
  | Ingestion time | 9.1 s on the iOS 27.0 simulator (Mac CPU); not measured on a phone |

- **What is stored** (`MagicOfflinePriceTable`, Application Support/`MagicOfflinePrices`, excluded from backup and counted as replaceable storage): Scryfall printing ID, `usd`, `usd_foil` and `usd_etched` in whole cents, and the bulk `updated_at` as the capture time. A printing without any USD price has no row.
- **How it is built** (`MagicBulkPricePrefetcher`): a step of the existing price-feed prefetch phase, at the end of the background processing task and before the price-feed groups, because the groups could otherwise use the room the temporary download needs.
  - Wi-Fi only, with no Low Power Mode. The processing task already requires external power. The download request also refuses expensive and constrained networks.
  - It streams the file with `GzipLineReader` and the same English paper filter as `ScryfallBulkCardIndex`. A damaged file, repeated printing or unreadable record fails the build and leaves the earlier table.
  - It yields to `shouldContinue` during the download and every 2,000 records.
  - **Resume:** an interrupted download keeps its resume data, and a downloaded file that has not been ingested yet is ingested on the next run without another download. Both belong to one `updated_at`; a newer file discards them. A table already at the current `updated_at` is not downloaded again.
  - **Budget:** the same accounting as the price feed: measured replaceable bytes, 300 MB minus the 20 MB margin. The download is charged twice its size, because the system's in-progress download file is outside measured storage, plus 8 MB for the table.
  - The bulk file is deleted once the table is built. The run summary is saved like the price feed's and shown in Settings → Diagnostics → Offline Availability.
- **How it is read:** only through `MagicPriceAdapter.offlineQuote`. It follows the local-authority merge rule (a merged printing is priced through the printing it merged into) and uses `CardPricing` for the finish, so treatment handling matches a live card. The price is dated by `updated_at`, so the displayed age is the provider's capture. A finish without an amount returns nothing, not "unavailable".
  - **Display only:** Browse card detail shows it in the headline when no live quote exists. It never reaches collection prices, saved quotes or portfolio history: the scanner's price writes, Price Check and the collection refresh do not call it.
- **Peak storage:** use above the measured start is at most the bulk file C (in the system's temporary folder while downloading, then in the work folder), plus the new table T while its atomic write's temporary copy exists, plus the replaced table while a reader still maps it: C + 2T. The charge is 2C + 8 MB (T is 2.8 MB). A fixture test samples the footprint during a replacement and checks it against the charge, and checks that a charge one byte short is refused.
- **Tests (local fixtures only):**
  - `MagicOfflinePriceTableTests` (in `BrowseFeatureTests.swift`):
    - finish-specific pricing, including a treated printing
    - an unchanged snapshot is neither downloaded nor ingested again
    - a failed, short, damaged or interrupted update keeps the previous table
    - peak storage
    - an opt-in real-catalog measurement
  - `Stage4MagicDeliveryDrillTests.testOfflineTableFollowsMergesOnlyInLocalAuthority`: merged printings.
- **Against "Before any prefetch switch is turned on" (above):** met by Workstream A.
  - *Wi-Fi:* a Wi-Fi interface, no expensive or constrained network and no Low Power Mode are rechecked every 5 s during the download and ingestion; a change stops the run within about 5 s and keeps its resume data or downloaded file.
  - *Storage:* re-measured during the download and ingestion and before the replace, counting the in-progress download and the atomic-write temporary.
  - *Superseded data:* an older snapshot is never downloaded over a newer table, and the replace refuses one.
- **Not done:** the switch stays off until L3 is cleared. Nothing ran against Scryfall from the app, and nothing was tested on a device.
- **Deferred, not a merge blocker:** the visual check of the Browse price fallback and the diagnostics rows moves to the consolidated offline caching acceptance session (owner decision, 2026-12-09).

### Offline Magic pricing in Scanner and Price Check: display-only

Scanner receipts and Price Check now show the #211 table's price, read only through `MagicPriceAdapter.offlineQuote` (via `PriceQuoteService.offlineQuote`). It shows while no usable quote exists, including while the live check runs. There is no new cache, no new price authority and no read-API change. With the switch off there is no table, so both screens behave exactly as before.

- **Display-only by construction.** The table price sits beside the result's price, never in it: `PriceCheckResult.onDevicePrice` and `RecentScan` / `ScanReceipt.onDevicePrice`.
  - The Price Check refresh and its reference-quote write, `reconcileOwnedPrice`, the scanner's `storeCatalogPrice` and the session's known value read only the live answer.
  - Tests check that no `PriceRecord`, `ReferenceQuote`, `PriceObservation` or `PriceCheckDay` row is written. They also check that no primary quote reaches ownership reconcile.
- **Eligibility.** The price is used only for a raw (ungraded) card whose result has no usable quote. It must pass the current pricing authority (`acceptsStoredPrice`). It is not used when:
  - newer local evidence exists for the same quote key (`QuoteEvidenceOrdering`)
  - a confirmed miss for that key was recorded after the table's capture (`ReferenceQuote.hasConfirmedMiss(for:)`)
- **Live answers win.**
  - Price Check: a live quote replaces the table price. A live "no exact price" newer than the capture removes it and refuses a late arrival.
  - Scanner: the table price is attached only while the live check is in flight. An attributed live "no price" removes it, and a catalog "no price" fetched after the capture blocks it. A transport failure keeps the dated table price.
- **Unchanged:** the provider capture time (bulk `updated_at`), exact printing identity, finish rules (treatments and merges, as in #211), `PriceDisplay.availability` freshness, confirmed-miss handling and the authority and local-authority merge rules.
- **Copy:** receipts say "Offline price · checking", "Offline price" or "Offline · last known". Price Check prefixes the provenance with "Offline · " and says the amount comes from this device's offline price data.
- **Known limit:** a confirmed miss is stored only on an existing reference quote row (`QuoteCache.recordConfirmedMiss` never creates one). If a card has no saved quote, a live miss lasts only for that result. When the card is shown again, the dated table price can return until the next check removes it.
- **Not done:** no device test. The simulator screenshot is deferred to the consolidated offline caching acceptance session. L3 still applies before release.

#### Future enhancement: saving validated table prices (not approved, not built)

A later workstream could let a validated table price become a saved collection price. It would need all of these safeguards:

1. **Capture-time ordering.** Save only if the table's `updated_at` is newer than every saved price for the key (`QuoteEvidenceOrdering`), and newer than any confirmed miss from the same source. A table price must never overwrite a newer live quote or reopen a newer miss. The table replace already refuses an older Scryfall snapshot ([#217](https://github.com/Razorback2424/CardScanner/pull/217)).
2. **Provenance.** Tag the price as coming from the bulk table, for example a distinct source or variant marker carried on `PriceRecord` and `ReferenceQuote`. Collection, Portfolio and share views could then label it, and a later live check could always replace it. This is a persisted-schema change (Models guide).
3. **Portfolio history (Services contract 8).** Decide whether a table price records a `PriceObservation`. If it does, the observation carries its real capture time and provenance, and is never backfilled as a live observation. Otherwise it is explicitly excluded, and Portfolio says the value is an offline estimate.
4. **Exact identity and finish.** Use the same exact printing, merge and finish rules as `offlineQuote`. Keep the authority identity check before any write (`CollectionStore.acceptsCatalogPrice`). Never use a name or set search, and never take a price from another finish.
5. **L3.** Scryfall-derived prices and offline access to them stay free to all users. Saving them must not create a paid-only path.

## Step 2: next engineering work

- Magic: a compact Scryfall bulk price table: built, off (see above). L3 applies before release.
- Pokémon: comprehensive mappings in the signed v2 catalog (approved; L4 applies to feed distribution). An unsigned candidate exists; see the Workstreams row and the [coverage report](../research/pokemon-market-mapping-coverage/2026-12-09/README.md).
- v1 catalog retirement after January 5, 2027 (decision 4).

## Step 3: card details and artwork

The [provider-specific design](offline-card-details-artwork.md) records the prior source review and sampled image sizes. No separate card-detail prefetcher is planned unless consolidated offline checks show a meaningful gap. Keep all switches disabled. Cache-first display is implemented and Pokémon WebP was evaluated and not adopted ([details](offline-card-details-artwork.md#cache-first-artwork-display-implemented)); no broad downloads. Owned-card and recent-set thumbnail ceilings (40 MB and 20 MB) share the existing 60 MiB artwork cache and the 300 MB overall budget, with viewed artwork protected and no increase authorized. Complete Workstream A safeguards before any proactive artwork implementation; L5 applies per provider and data type, including owned-card thumbnails. Full-size artwork remains on demand.

## Not yet measured

- A real user's phone. All storage figures come from a simulator test state.
- Memory use with the whole feed cached (the app keeps at most 64 groups in memory).
- Whether a full prefetch finishes within one iOS background window.
- The Magic table's ingestion time and memory use on a phone (2.8 MB on disk and 9.1 s on the simulator).
