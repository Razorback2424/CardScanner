# Offline card details and artwork

**Status:** draft design, 2026-12-09. Measurement and design only; nothing implemented. Every prefetch switch stays off. Tracker: [proactive offline caching](proactive-offline-caching.md). Release gate: L5 in [release follow-ups](release_followups.md#commercial-data-use-release-gates--2026-12-09).

## Summary

- **Card details are already offline for all five games.** Yu-Gi-Oh!, One Piece and Lorcana build Browse details entirely from their local catalogs. Pokémon and Magic show `BrowseCatalog.installedDetails(for:)` from the signed catalog while the live request runs. The only fields the live request adds are prices (covered by the price workstreams and L1–L4) and, for Pokémon, TCGdex `variantsDetailed` stamp hints, which the signed checklist's projected variants already supersede. **Recommendation: build no card-details prefetcher.** Leave `OFFLINE_PREFETCH_CARD_DETAILS` unused and close that item after a short offline check of both detail fallbacks.
- **Artwork is the real gap.** One disk cache, `CatalogImageCache` (`Caches/BrowseArtworkCache`, 60 MiB LRU, raw source bytes keyed by URL), holds every image the user has seen. Nothing is fetched ahead of need.
- **Owned-card thumbnails are affordable**: about 14–61 KB each depending on provider, so 2,000 owned cards cost about 30–120 MB. Prefetching every thumbnail in a game is not (for example 46,962 Yu-Gi-Oh! printings × 20 KB ≈ 0.94 GB).

## Measurements

Sources: catalog files in the repository and in an existing simulator test state (not a user's phone), and a spot sample of 3 images per provider and size (bodies discarded, 42 requests). No crawl.

### Catalog coverage

| Game | Printings in catalog | Details source | Thumbnail URL | Full-size URL |
| --- | --- | --- | --- | --- |
| Pokémon | 38,264 browsable (v2) | Signed checklist via `installedDetails`, then TCGdex | TCGdex `…/low.png`; reviewed and mapped printings use TCGplayer `_200w.jpg`; some pokemontcg.io / scrydex | TCGdex `…/high.png`; TCGplayer `_in_1000x1000.jpg` |
| Magic | 108,463 (104,163 with an image stamp) | Local v2 shards via `installedDetails`, then Scryfall | Scryfall `small` | Scryfall `normal` |
| Yu-Gi-Oh! | 46,962 (v1 seed; v2 equivalent) | Local catalog only | TCGplayer `_200w.jpg` | TCGplayer `_in_1000x1000.jpg` |
| One Piece | about 900 printings; 684 discovery previews | Local catalog only | Bandai `en.onepiece-cardgame.com` PNG (same URL as full size) | same |
| Lorcana | 3,602 | Local catalog only | Ravensburger `api.lorcana.ravensburger.com` (3,556), TCGplayer (45), CardTrader (1) | Ravensburger |

### Image sizes (mean of 3)

| Provider / size | Bytes |
| --- | ---: |
| Scryfall small / normal | 14 KB / 96 KB |
| TCGplayer 200w / 400w / 1000×1000 | 20 KB / 43 KB / 63 KB |
| TCGdex low.png / high.png | 61 KB / 317 KB |
| TCGdex low.webp / high.webp | 18 KB / 70 KB |
| Lorcana thumbnail / image | 40 KB / 299 KB |
| One Piece PNG (only size) | 225 KB |
| pokemontcg.io small / hires | 190 KB / 804 KB |

### Storage today

Simulator test state: Magic catalog 47 MB, Pokémon assets 19 MB, Lorcana 15 MB, Browse cache 6 MB, artwork cache 1.4 MB. A populated five-game session earlier recorded 18 MB of artwork. The whole `Caches` folder already counts in `OfflineAvailabilityReport.replaceableLocations` ("Caches (artwork and downloads)"), so prefetched artwork is measured against 300 MB with no new location. URLSession's shared HTTP cache (TCGdex and Scryfall detail JSON) also lives there.

## Findings that shape the design

1. **Collection and Portfolio tiles ask for full size first** (`prefersFullSize: true` in `CollectionView` and `PortfolioView`). Offline, the full-size request fails and the fallback chain then reads the thumbnail from disk. That works, but a cache-first candidate order (use any candidate already on disk before the network) would make it instant and avoid storing both sizes.
2. **The cache keeps source bytes.** A Pokémon PNG thumbnail costs 61 KB where TCGdex's WebP costs 18 KB. Switching Pokémon thumbnails to `low.webp` cuts owned-card thumbnail storage by about 70%.
3. **The 60 MiB LRU has no priority.** Prefetched thumbnails need the same speculative mark the price groups use (#210), so user-viewed artwork evicts prefetched artwork first and a prefetch never evicts viewed artwork.
4. One Piece has no thumbnail size; its only image is 225 KB.

## Design

Reuse `CatalogImageCache`, the `.artworkThumbnails` switch, the background processing phase, the Wi-Fi and Low Power checks, the measured budget (300 MB minus the 20 MB margin) and the run summary in Offline Availability. No new cache, scheduler or storage location.

| Priority | Category | Content | Limit |
| --- | --- | --- | --- |
| 1 | Card details | None needed (catalogs cover it) | 0 MB |
| 2 | Owned-card thumbnails | Thumbnail URL of each owned printing, most valuable first | 40 MB |
| 3 | Recently browsed sets | Thumbnails of the last few sets opened in Browse | 20 MB |
| 4 | Wider coverage | Only for providers cleared under L5 | 0 MB until cleared |
| — | Full-size artwork | On demand only | existing LRU |

The artwork cache cap rises from 60 MiB to 60 MiB of viewed artwork plus at most 60 MB of prefetched thumbnails, both inside the measured 300 MB.

## Licensing (L5)

| Provider | Data | Proposed treatment |
| --- | --- | --- |
| Scryfall (Magic) | small images | Owned and recent sets once L3/L5 confirm image caching is allowed |
| TCGplayer CDN (Yu-Gi-Oh!, some Pokémon, Lorcana) | product images | Owned only, pending L1-style clarification |
| TCGdex (Pokémon) | images | Not covered by the database's MIT license; owned only, pending rights |
| Bandai (One Piece) | official card images | Deferred (L5 already says so) |
| Ravensburger (Lorcana) | official card images | Owned only, pending rights |

### New questions for the owner

1. May any provider's thumbnails be cached ahead of need for owned cards, or does that also need written permission per provider?
2. Lorcana uses Ravensburger's image API and one CardTrader image; neither is listed under L5 today.
3. Some Pokémon checklist entries use `images.pokemontcg.io` and `images.scrydex.com`; are these in scope for L5 or due to be replaced with the pokemontcg.io work by February 15, 2027?

## Implementation steps (follow-up, after review)

1. Cache-first candidate order in `CatalogCachedImage` and the Pokémon `low.webp` thumbnail switch (no prefetch; useful on its own).
2. Speculative retention mark and separate prefetched byte limit in `CatalogImageCache`, with tests mirroring `PriceGroupRetentionTests`.
3. Owned-card thumbnail prefetcher behind `.artworkThumbnails`, run after the price steps, with the activation requirements (Wi-Fi rechecked per request, budget rechecked during the run).
4. Recently browsed sets, after step 3 is measured on a device.

## Not measured

- Real phones, real collection sizes, and decode cost of WebP on device.
- How many owned cards a typical user has (the 2,000 figure is an assumption).
