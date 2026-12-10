# Offline card details and artwork

**Status:** design closeout proposal, 2026-12-09. Measurement and design only; nothing implemented. The original measurements and source review are from `e80991bd`; no new simulator or device validation is claimed. Every prefetch switch stays off. Tracker: [proactive offline caching](proactive-offline-caching.md). Release gate: L5 in [release follow-ups](release_followups.md#commercial-data-use-release-gates).

## Summary

- **The prior source review found local card details for all five games.** Yu-Gi-Oh!, One Piece and Lorcana build Browse details entirely from their local catalogs. Pokémon and Magic show `BrowseCatalog.installedDetails(for:)` from the signed catalog while the live request runs. The only fields the live request adds are prices (covered by the price workstreams and L1–L4) and, for Pokémon, TCGdex `variantsDetailed` stamp hints, which the signed checklist's projected variants already supersede. **Decision: do not build a separate card-details prefetcher unless validation finds a meaningful missing field.** Leave `OFFLINE_PREFETCH_CARD_DETAILS` disabled; confirm existing offline details across all five games in consolidated acceptance.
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
| 2 | Owned-card thumbnails | Deduplicated thumbnail URLs for owned printings, prioritized within available headroom | up to 40 MB |
| 3 | Recently browsed sets | Thumbnails of recently browsed sets, only after owned-card needs | up to 20 MB |
| 4 | Wider coverage | Only for providers cleared under L5 | 0 MB until cleared |
| — | Full-size artwork | On demand only | existing LRU |

The existing 60 MiB artwork-cache cap stays unchanged. The 40 MB and 20 MB figures are provisional ceilings for speculative owned-card and recent-set thumbnails inside that same cache and the shared 300 MB replaceable-storage budget; they are not reserved space or additional allowances. Viewed artwork keeps priority. Prefetch uses only free headroom, evicts no viewed artwork, and stops rather than forcing coverage. A larger artwork cache requires a separate owner decision. One Piece's single-size images are not a thumbnail feed and remain on demand pending rights and a bounded design.

## Licensing (L5)

| Provider | Data | Proposed treatment |
| --- | --- | --- |
| Scryfall (Magic) | small images | Owned and recent sets once L3/L5 confirm image caching is allowed |
| TCGplayer CDN (Yu-Gi-Oh!, some Pokémon, Lorcana) | product images | Owned only, pending L5. L1's accepted-risk disposition (2026-12-10) covers numeric prices only, not artwork |
| TCGdex (Pokémon) | images | Not covered by the database's MIT license; owned only, pending rights |
| Bandai (One Piece) | official card images | Deferred (L5 already says so) |
| Ravensburger (Lorcana) | official card images | Owned only, pending rights |
| CardTrader (Lorcana) | one catalog image | No prefetch until rights established |
| pokemontcg.io and Scrydex (Pokémon) | catalog image URLs | No proactive fetch until source-specific rights and retirement/replacement plan are established |

### Permission and provider-retirement requirements

- L5 applies to all proactive artwork downloads, including owned-card-only prefetch. Clear applicable published license terms or written permission can establish rights; ordinary on-demand access alone cannot. Existing on-demand use is not automatically cleared by this design.
- Record Ravensburger and CardTrader separately for Lorcana, and `images.pokemontcg.io` and `images.scrydex.com` separately for Pokémon. No permission is claimed for any of them here.
- **TCGplayer CDN review, 2026-12-10 (pricing posture guardrail A).** Direct TCGplayer image use remains for Yu-Gi-Oh! (the catalog has no other image source), finish-specific Pokémon printings (`PokemonCatalogSupport`, `PokemonTCGCSVMapping`, the M26 and Delta Reign catalogs; TCGdex images are per card, so they would show the wrong treatment), 45 Lorcana printings whose catalog image is a TCGplayer URL, and the `ArtworkFallbacks` / JustTCG fallbacks. No substitute keeps the same quality and completeness, so nothing was migrated. Prefer catalog or locally captured artwork when a new path is built.
- Inventory pokemontcg.io image dependencies in the existing February 15, 2027 retirement work. Verify Scrydex separately; do not assume it is covered by the pokemontcg.io retirement. Preserve existing printing identities when replacing image sources.

## Cache-first artwork display (implemented)

**Closed, 2026-12-09** ([#220](https://github.com/Razorback2424/CardScanner/pull/220), `e5d4acf5`). The owner approved closing it with Pokémon artwork kept as PNG. Device measurements and the Portfolio thumbnail check moved to the [consolidated acceptance checklist](proactive-offline-caching.md#consolidated-acceptance-checklist). No proactive artwork downloading is planned now.

On-demand artwork only: no speculative downloads, no new cache, the 60 MiB artwork cache and the 300 MB budget unchanged, every switch off.

- **What changed.** `CatalogCachedImage` now gives its loader the remaining remote candidates. Before any network request, `CatalogImageLoader` asks `CatalogImageCache.cachedImage(for:targetPixelSize:)`, a new device-only lookup (memory, then disk; it never starts or joins a network request), for the preferred image and then each alternative in order.
  - Preferred image on the device: shown, no request.
  - Only a lower-preference image on the device (for example the thumbnail of a full-size-first Collection tile): shown at once. The preferred image is downloaded only if the cached one is clearly too small for its slot (under 75% of the slot's rounded-up pixel size). A thumbnail that fills a small tile is kept, so the tile never downloads full size.
  - Upgrade: replaces the image in place when it arrives (no blank, no layout change). If it fails, for example offline, the cached image stays and no failure is reported, so the fallback chain does not advance.
  - Nothing on the device: unchanged. The preferred image is fetched, and a failure advances the fallback chain as before.
  - Cache-first applies only to a fresh source. Resizing an image already on screen keeps the existing derivative path.
- **Portfolio rows** (34 × 46 and 38 × 52 pt) now prefer the provider thumbnail; the Portfolio hero (136 × 190 pt), Collection tiles, card detail and sharing keep full size first.
- **Unchanged:** candidate order and identity (`CatalogCardArtworkSource`), cache keys (source URL), request de-duplication, cancellation, the generation guard against reused views, eviction and the undecodable-entry cleanup (now also applied by the device lookup).
- **Measured** (simulator, local fixtures): with only the thumbnail on disk and a simulated 800 ms network, the first artwork appeared after 800 ms before and 37 ms after (real disk cache). On a stalled connection the old path could wait for the 15 s request timeout. Scrolling performance and memory were not measured on a device; the memory cache and its 48 MiB cost limit are unchanged.
- **Tests:** `CacheFirstArtworkTests` (14): thumbnail only, full only, both, neither, offline with and without a cached image, the upgrade in a large slot and none in a small one, view reuse and a late upgrade, cancellation, the hosted view, the device-only lookup (no network, undecodable entries dropped) and the timing measurement. With `BrowseFeatureTests` (110, the existing loader, fallback, cancellation and cache tests) and `ViewConstructionSmokeTests` (2): all pass. Simulator screenshots of Collection, Portfolio, card detail and Browse showed no regressions.

### Pokémon WebP thumbnails: evaluated, not adopted

Sample of 10 TCGdex cards across eras (two more returned 404 for both formats, so availability matched): `low.webp` is 64% smaller than `low.png` (227 KB vs 631 KB in total), has the same 245 × 337 dimensions and decoded about a third faster on a Mac (2.0 ms vs 3.0 ms). It is lossy (22–33 dB PSNR against the PNG), visually equivalent at thumbnail size. **One of the 10 (Base Set Charizard) has no alpha channel**, so its rounded corners are filled instead of transparent, which would show as pale corners on the app's coloured card backgrounds. That is an image-identity difference, so PNG stays. Revisit only if TCGdex's WebP keeps transparency consistently, and then serve `low.webp` with `low.png` as a fallback so existing cached PNGs keep working through cache-first.

## Implementation steps (follow-up, after review)

1. ~~Cache-first candidate selection in `CatalogCachedImage`~~ — done; see [Cache-first artwork display](#cache-first-artwork-display-implemented). Pokémon `low.webp` was evaluated and **not adopted** (same section).
2. Speculative retention mark and separate prefetched byte limit in `CatalogImageCache`, with tests mirroring `PriceGroupRetentionTests`.
3. Owned-card thumbnail prefetcher behind `.artworkThumbnails`, run after the price steps, building on completed Workstream A network, power, storage and cancellation safeguards. L5 must clear for each provider before activation.
4. Recently browsed sets, after step 3 is measured on a device.

## Not measured

- Real phones, real collection sizes, and decode cost of WebP on device.
- How many owned cards a typical user has (the 2,000 figure is an assumption).
