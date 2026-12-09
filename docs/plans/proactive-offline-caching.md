# Proactive offline caching

**Status:** current plan, 2026-12-09. Step 0 recorded below; three owner decisions are open. Step 1 is implemented on branch `offline-price-coverage-step1` (not yet merged). Steps 2–3 are not started and are blocked on licensing.

**Goal:** the app becomes more complete offline because it is installed, not because the user opened every card. Prices first; card details and artwork later, under their own limits.

**Constraints that apply to every step:**

- Use the existing price feed, price authority and mapping checks. Prefetching only fills the existing group cache. Prices are still worked out when a card is shown, through the current lookup.
- Prefetching never writes collection prices, saved quotes or portfolio history.
- Use the existing background refresh (`BackgroundPriceRefresh`). No second scheduler.
- Replaceable catalog and price data stays under the 300 MB limit in [`offline-catalog-delivery-plan.md`](offline-catalog-delivery-plan.md). No larger allowance is assumed.
- Kept separate from catalog activation and centering work.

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

## Owner decisions (Step 0)

These decisions belong to the owner. Code cannot settle them, and nothing in Steps 2–3 is enabled until they are made.

1. **TCGCSV-derived feed: retrieval and retention (blocks Step 2).** The documented rule only forbids new *bundled* TCGCSV price snapshots. Downloading and keeping the whole feed on every phone ahead of need is a separate question. Options: allow proactive retrieval of the whole scoped feed; allow it only for sets the user owns; or keep demand-only retrieval.
2. **Scryfall bulk data (blocks Magic in Step 3).** Scryfall's terms on bulk-data use, and its free-access requirement given the app's paid tier. See [`CARDSCANNER_LAUNCH_MONETIZATION.md`](CARDSCANNER_LAUNCH_MONETIZATION.md).
3. **Pokémon feed coverage (blocks complete Pokémon coverage).** Whether the server-side feed may carry more Pokémon groups. The MIT license on TCGdex's price history does not clear rights to TCGplayer-derived prices; see [`browse_pricing_coverage_plan.md`](browse_pricing_coverage_plan.md).
4. **v1 catalog retirement.** Whether an installed app may delete orphaned v1 catalog copies once v2 is authoritative. Reverting the v2 rollout would then use the bundled v1 seed rather than the last downloaded v1 revision.
5. **Details and artwork (Step 3).** Catalog and artwork rights are already an open item in the monetization plan.

## Step 1: implemented (branch `offline-price-coverage-step1`)

- **Five price states in one place.** `PriceDisplay.availability(now:)` returns current, stale, historical, unchecked or confirmed unavailable. Age comes from the provider's capture (`effectiveAsOf`), never from the latest check. `PriceDisplay.state(now:)` now derives from it, with unchanged results.
- **Download age vs display age.** These were already separate: `TCGCSVPriceMirror.maxDownloadAge` (7 days) and `refreshAfter` (6 h) decide when a group is downloaded again, and the displayed age comes from the feed's `sourceFetchedAt`. Step 1 documents this and changes neither.
- **Priority-aware group eviction.** `TCGCSVSnapshotFiles.save(_:as:retention:)` can mark a group `speculative` with an extended attribute on its own file, so nothing is duplicated. Any ordinary read clears the mark. When the cache is full, speculative groups are evicted first. A speculative write gives way rather than evict a protected group, and refreshing a protected group speculatively keeps it protected. No caller writes speculative groups yet; Step 2 will.
- **Offline Availability diagnostics.** Settings → Diagnostics → Offline Availability shows, from local data only:
  - collection prices and saved prices by the five states
  - price groups on the device, including those downloaded ahead of need
  - replaceable storage against the 300 MB limit, by location
  - the last background run

## Step 2: One Piece, Lorcana, Yu-Gi-Oh! prefetch (blocked on decision 1)

Add a final phase to the existing background processing task, after the collection refresh. It runs on Wi-Fi only, yields to the foreground, and resumes where it stopped. It fetches feed groups with `retention: .speculative`; prices are still resolved through `quote(for:)` when shown.

## Step 3: Magic, then details and artwork (blocked on decisions 2 and 5)

Stream Scryfall's bulk file on Wi-Fi and power into a compact USD price table, then discard the file. Measure the table's size before enabling it. Details and thumbnails get their own limit inside the 300 MB budget. Full-size artwork stays on demand.

## Not yet measured

- A real user's phone. All storage figures come from a simulator test state.
- Memory use with the whole feed cached (the app keeps at most 64 groups in memory).
- Whether a full prefetch finishes within one iOS background window.
- The size of the compact Magic table.
