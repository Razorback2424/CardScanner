# Offline catalog delivery · Stage 4 implementation plan (Magic)

**Status** · draft implementation plan, 2026-12-03. **Not approved.** Written against `main` at `55779a92` plus the uncommitted price-refresh and price-authority work reviewed on 2026-12-03. That work's focused simulator suites passed on 2026-12-03 (291 executed, 8 live-network tests skipped, 0 failures); the full suite has not been rerun here. Revise this plan if the Stage 3 exit changes the assumptions below. Parent plan: [five-stage delivery plan](offline-catalog-delivery-plan.md#stage-4-offline-magic-catalog-scryfall-prices-stay). Reconciliation method: [agent runbook, Magic section](../catalog-reconciliation-agent-runbook.md#magic). How each claim below was checked: [verification log](#verification-log).

## Goal

Magic becomes a local, signed catalog of English paper printings that Browse and scan read without a network connection. Scryfall remains the price provider and the image host. The `legacy-live` path stays available until the local catalog's coverage is equal or better and the gates below pass.

**Done means:**
- A fresh install with no network can browse every Browse-eligible Magic set, open any printing, and resolve a scanned modern footer (set code + collector number) to the correct Scryfall printing.
- An existing install upgrades without losing, re-identifying or orphaning any Magic collection row.
- Prices come from Scryfall through the shared price store and freshness model, checked against the requested Scryfall ID. Prices shown offline carry their age and are never presented as current.
- Catalog updates arrive through the shared v2 channel (signed pointer, signed manifest, content-addressed per-set shards) with a dedicated Magic signing key.
- Production configuration uses the local catalog as authority. Deleting `legacy-live` code is Stage 5 work.

## Where Magic is today

| Area | Current behavior | Source |
| --- | --- | --- |
| Set directory | `legacy-live`: live Scryfall `/sets`, filtered by `MagicCatalogPolicy`. A signed v1 set-descriptor release (`MagicCatalogRelease`, schema 1) and a bundled set seed exist, but no Magic release has ever been hosted (pointer 404 on 2026-10-25; absent from the 2026-11-26 origin inventory). | [`BrowseCatalog.magicSets`](../../TradingCardScanner/Services/BrowseCatalog.swift), [`MagicCatalogCoordinator`](../../TradingCardScanner/Services/MagicCatalogCoordinator.swift), [`MagicCatalogCore`](../../MagicCatalogCore/Sources/MagicCatalogCore/CatalogContract.swift) |
| Browse pages and search | Live `/cards/search` with `unique=prints`, `include_variations=true`, `order=released`, `dir=desc`, through `ScryfallRequestPacer`. Each loaded page is cached by set and cursor. Page prices come from the search response. | [`BrowseRequestBuilder.scryfallSearchURL`, `loadMagicPage`, `magicCards`](../../TradingCardScanner/Services/BrowseCatalog.swift) |
| Scan resolution | Live lookup by set, collector number and language. Ambiguous footers use bundled printing families (`MagicCatalogSeed/printing-families.json`), then fetch each family member live. Pre-modern frames use the bundled historical index. Resolved cards persist in `ResolvedMagicCardCache`. | [`MagicCatalogAdapter`](../../TradingCardScanner/Games/Magic/MagicCatalogAdapter.swift), [`MagicPrintingFamily`](../../TradingCardScanner/Services/MagicCatalogRegistry.swift), [`MagicHistoricalIndex`](../../TradingCardScanner/Services/MagicHistoricalIndex.swift) |
| Prices | `MagicPriceAdapter` and collection refresh fetch one card per `/cards/:id` request. A paid-vendor fallback exists for rows Scryfall cannot price, keyed by vendor handles, not by catalog mappings. No catalog price authority is installed for Magic. | [`MagicPriceAdapter`](../../TradingCardScanner/Games/Magic/MagicPriceAdapter.swift), [`PriceRefreshController`](../../TradingCardScanner/Services/PriceRefreshController.swift), [`PriceFallbackQuoteResolver`](../../TradingCardScanner/Services/PriceFallbackQuoteResolver.swift) |
| Pacing | `ScryfallRequestPacer` already spaces the 2-per-second endpoints (`/cards/search`, `/cards/named`, `/cards/random`, `/cards/collection`) at 600 ms and others at above 100 ms, and locks out for 30 s after a 429. | [`ScryfallRequestPacer`](../../TradingCardScanner/Services/ScryfallRequestPacer.swift) |
| Signing | Production pins the temporary Pokémon public key. Magic publication is blocked on owner-controlled setup. | [`MagicCatalogProduction.xcconfig`](../../Config/MagicCatalogProduction.xcconfig), [key handling runbook](magic_catalog_key_handling_runbook.md) |
| Gate tooling | `catalog_parity.py magic` reads a Scryfall `/sets` file and a `default-cards` JSONL; fixture-tested, not in `catalog-coverage-tests.yml`. `catalog_sharding.py` already defines Magic v2 limits (8 MiB manifest, 16 MiB shard, 256 MiB total). `CollectionPrintingBaselineTests` does not cover Magic. No reconciliation ledger. | [`catalog_parity.py`](../../scripts/catalog_parity.py), [`catalog_sharding.py`](../../scripts/catalog_sharding.py), [`CollectionPrintingBaselineTests`](../../TradingCardScannerTests/CollectionPrintingBaselineTests.swift) |

## Size and data estimate

Measured on a retained 2026-11-11 `default-cards` capture (81 MB gzip; Scryfall listed the file at 77.6 MB on 2026-12-03). Local evidence only, not committed. The numbers are for sizing and will change with the first real build.

| Measure | Value |
| --- | ---: |
| Bulk rows | 120,054 |
| English paper printings (after excluding 9,162 digital and 2,660 non-English) | 108,232 |
| Sets with at least one English paper printing / sets in `/sets` | 971 / 1,067 |
| Finishes: nonfoil / foil / etched | 95,054 / 64,635 / 1,148 |
| Printings with no TCGplayer ID / with an etched TCGplayer ID | 5,415 / 1,155 |
| Multi-face printings / with per-face images | 5,164 / 4,138 |
| `reversible_card` printings with no top-level `oracle_id` | 87 |
| Printings with no image at all | 162 |
| Collector numbers that are not purely numeric / contain non-alphanumeric characters | 17,544 / 7,795 |
| Longest set code | 5 characters (for example `plg20`) |
| Compact per-set JSON (identity, finishes, treatments, marketplace IDs, names per printing; no prices or image URLs) | ≈ 35.7 MB |
| Same, deflate level 9 | ≈ 7.4 MB |
| Largest set shard / median set shard | 1.79 MB / 6.7 KB |

The Stage 3.6 `ReleaseLocal` app measured about 270 MB, so the 5% per-stage bundle budget is about 13.5 MB. **An uncompressed bundled seed (≈ 13% growth) does not fit.** See decision D1.

Yu-Gi-Oh! v2 holds 47,956 printings in about 36 MB. Magic has about 2.3 times as many printings, so lazy per-set loading is required from the start. The owner's 2026-11-30 rule applies: no catalog restructuring solely for memory, but the physical-device stability protocol must pass.

## Entry prerequisites

PRs 4.0–4.4 build tools, formats and readers behind flags and can start now. PRs 4.5 onward need all of the following.

| # | Prerequisite | Why |
| --- | --- | --- |
| P1 | Stage 3 pilot exit: PR 3.7 (Yu-Gi-Oh! offline → authority cutover and collection-migration upgrade test) merged, with Yu-Gi-Oh! device acceptance recorded | Magic reuses `CatalogReleaseChannel`, `CatalogShardStore` and the activation acknowledgement. They must be proven in production on one game first. |
| P2 | Stage 2 R2 production cutover complete | Magic v2 objects publish to R2 only. No new Firebase-hosted catalog paths. |
| P3 | Dedicated Magic Ed25519 key provisioned in the Magic publication environments and the Pokémon pin replaced (key handling runbook, signing-key steps; its Firebase secret steps no longer apply after P2) | A catalog that carries card identity must not be signed under another game's key. |
| P4 | 2026-12-03 price-refresh review fixes merged | Stage 4 changes the Magic branch of the same refresh code. |
| P5 | Owner review of Scryfall's published data rules for this use: the data must not be paywalled, must not be "simply" repackaged or republished, and the software must add value for users. The image rules (no cropping of copyright or artist lines, no watermarks) are unchanged by Stage 4. | Stage 4 republishes Scryfall-derived card data inside our signed catalog. Whether that is acceptable is an owner judgment, not an engineering one. The no-paywall rule also bears on any Magic card data placed behind Collector Tools. |

## Owner decisions needed

| ID | Decision | Options | Recommendation |
| --- | --- | --- | --- |
| D1 | How the offline seed ships | (a) bundle all shards deflate-compressed (≈ 7.4 MB); (b) bundle set descriptors plus a recent-set subset and download the rest on first online launch; (c) bundle nothing and download on first launch | **(a).** Within the 5% budget, and the only option that works at a card show with no reception on a fresh install. Compression is a property of the bundled copy only; see [Data format](#data-format). |
| D2 | How prices reach the app | (a) keep live Scryfall prices fetched by the app, batched through `/cards/collection` (75 IDs per request); (b) republish daily bulk prices through the R2 price feed | **(a).** Scryfall's rules bar simply republishing its data, and (b) would add that question. Note that Scryfall asks apps that need to "rapidly look up" many prices to use bulk files; (a) stays within that only if the app avoids whole-set price sweeps (see PR 4.6). |
| D3 | Catalog scope | English paper printings only, or also oversized, tokens, art cards and emblems | Include every English paper printing (tokens and art cards are already routed by `routingKind`; 720 printings are oversized). Keep Browse and scan eligibility as per-set flags, as today. Non-English stays out. |
| D4 | Images | Store each printing's Scryfall image URL, or rebuild it | Scryfall does not document URL derivation, and its image URLs carry a version query that changes when an image is replaced (for example from low-resolution to a full scan). Store a per-printing **image stamp** (that query value) and a per-face flag. The builder rebuilds every URL from ID + stamp and **fails the build** on any printing whose bulk `image_uris` differ from the rebuilt form, so the derivation is checked on every build. The 162 printings without images show the existing placeholder. |
| D5 | Publish cadence | Every Scryfall bulk refresh (Scryfall collects bulk every 12–24 hours), or less often | Check daily and publish only when the change classifier reports a catalog change. Price-only changes never publish, because shards carry no prices. Image-stamp changes do publish, but only the affected set shards change. |
| D6 | Search offline | Local name / set / collector-number search only, or keep the Scryfall query syntax online | Local search is authoritative and works offline. Online Scryfall query syntax is out of scope for Stage 4. |
| D7 | TCGplayer purchase links | Today `tcgplayerPurchaseURI` returns Scryfall's `purchase_uris.tcgplayer`, which shards will not carry. (a) build the link from the TCGplayer product ID; (b) take Scryfall's link from the price batch response and cache it with the price | **(b)**: the price batch already returns it at no extra request, and it keeps Scryfall's link as today. Offline, a link cached with an earlier price is used; with none cached, no link is shown. |
| D8 | Rollout mode names | Add two new modes next to the three existing ones, or repoint the existing `remote-validation-only` and `remote-authority` modes from the never-hosted v1 set release to the v2 local catalog | **Repoint.** No client has ever activated a hosted v1 Magic release, so nothing depends on their old meaning, and five modes would be harder to reason about than three. The v1 code itself is removed in Stage 5, per the parent plan's removal rule. |

## Data format

Reuse the Stage 3 v2 contract in [`catalog_sharding.py`](../../scripts/catalog_sharding.py) and `CatalogChannelWire` **unchanged**, using the Magic limits already defined there.

- **Pointer** `magic/v2/current.json`: Ed25519-signed with the Magic key; names `revision`, `generation`, `policyVersion`, and the manifest digest and size.
- **Manifest** `magic/v2/manifests/<sha256>.json`: signed; bounded ancestry; lists shards with their digest and size.
- **Shards** `magic/v2/shards/<sha256>.json`:
  - `meta` (kind `metadata`): contract and rules versions, the Scryfall bulk `updated_at`, the source hashes, and the set descriptors. The descriptors keep the v1 `MagicCatalogSetDescriptor` fields (`scryfallSetID`, `code`, `displayName`, `releaseDate`, `setType`, `printedSize`, `cardCount`, `iconSVGURL`, `parentSetCode`, `routingKind`, `scanEnabled`, `browseEnabled`).
  - `cards`: one row per Oracle card: Oracle ID, name, face names, layout, and the set codes it is printed in. This shard is the offline name-search index; the set codes let a search open only the sets it needs. A `reversible_card` printing has no top-level Oracle ID (87 printings), so it is keyed by its sorted face Oracle IDs.
  - `set:<code>` (kind `set`): one shard per set. Rows are sorted by Scryfall ID. Each row holds the printing-level fields Browse, scan, treatments and links read today from `ScryfallCard`: `id`, Oracle key, `set`, `collector_number`, `rarity`, `frame`, `frame_effects`, `promo_types`, `variation`, `variation_of`, `finishes`, `released_at`, `oversized`, `tcgplayer_id`, `tcgplayer_etched_id`, the image stamp and per-face image flag (D4).
  - `supplement:printing-families` and `supplement:migrations` (kind `supplement`): the footer families now bundled as `printing-families.json`, so they update with the catalog; and Scryfall card migrations affecting any ID the catalog ever published (see [Removed and merged printings](#removed-and-merged-printings)).
- **Not in shards:** prices and purchase links. Every app path that reads them from a `ScryfallCard` gets them from the price store instead (PR 4.6).
- **Identity.** The canonical card ID (`cid`) **is the Scryfall card UUID**, which is already the collection row's provider ID. No ID mapping table is introduced.
- **Determinism.** No prices and no build times inside shards. Image stamps and source hashes are data: they change only when Scryfall's data changes. An unchanged set produces a byte-identical shard across rebuilds.
- **Bundled compression (D1).** Digests and sizes in the manifest always describe the **decoded** shard bytes, exactly as for other games. The bundled copy stores each shard deflate-compressed; the loader inflates it with the manifest's size as a hard limit, then verifies the digest. Network downloads use ordinary HTTP compression, so the signed wire format and Yu-Gi-Oh!'s reader are untouched. Confirm in PR 4.9 that R2 serves these objects compressed; if not, a full first sync is about 36 MB, while routine updates download only changed sets.

## Removed and merged printings

Scryfall publishes [card migrations](https://scryfall.com/docs/api/migrations): `merge` (an old ID is replaced by a new one) and `delete` (an ID is discarded without replacement). Recent entries are mostly non-English printings, which are out of scope, but the catalog must handle both:

- The builder reads `/migrations` and records every migration whose old ID the catalog has ever published.
- A collection row is **never rewritten** by a catalog update. For a `merge`, the app resolves the old ID through the migration to the new printing for display and pricing, and the row keeps its stored ID. Any change of stored identity would be a separate, user-visible repair with its own design.
- For a `delete`, or any row whose ID is absent from the catalog (for example a pre-Stage-4 import of an out-of-scope printing), the row keeps displaying from its stored fields and `ResolvedMagicCardCache`, is still priced by ID online, and is counted in a diagnostic.
- Parity against the previous revision treats a printing that disappeared without a migration as a failure unless it is allowlisted with a reason.

## PR sequence

Each PR leaves `main` releasable, keeps `legacy-live` as the production default until PR 4.10, and changes no production DNS, hosting workflow or `.xcconfig` production default before then.

### PR 4.0 · Gate tooling first

- **Capture script.** Add `scripts/capture_magic_source.py`:
  - Downloads Scryfall `/sets`, `/migrations` and the `default-cards` bulk file through the bulk metadata endpoint, with the host and size checks in `ScryfallBulkDataMetadata.validated`.
  - Sends an accurate `User-Agent` and an `Accept` header, which Scryfall requires on every API request.
  - Records SHA-256 hashes and `updated_at` in a receipt.
  - Writes to a caller-supplied directory: the SSD locally, a workflow artifact in CI, never the repository.
- **Parity in CI.** Add Magic to the `compare` list in `catalog-coverage-tests.yml`, run on a small checked-in fixture on every PR. The full capture runs in the publish workflow. Extend the reader so it can compare a v2 tree against Scryfall input, not only Scryfall against Scryfall.
- **Collection safety.**
  - Extend `CollectionPrintingBaselineTests` with a Magic fixture. It is a pinned list of Scryfall IDs covering:
    - every finish, every `routingKind`, multi-face, reversible, variations and etched printings;
    - five-character set codes and `★` collector numbers;
    - historical-index printings and legacy "Normal" imports.
  - Add the Stage 4 upgrade test. Open a saved collection store built by the current release, containing Magic rows (including rows whose ID is absent from the catalog) plus rows for every other game. Run the new build and assert:
    - no row is lost, orphaned or re-identified;
    - treatments and variants are unchanged.
- **Tests:** `python3 -m unittest discover -s scripts/tests -p test_catalog_parity.py` and the new capture tests; `xcodebuild … -only-testing:TradingCardScannerTests/CollectionPrintingBaselineTests`.
- **Exit:** Magic parity runs green on the fixture in CI; the upgrade test passes against the current release's store.

### PR 4.1 · Builder: `scripts/build_magic_catalog.py`

- Stream the gzip JSONL line by line, as `catalog_parity.magic` does; never load the whole file.
- **Do not port `MagicCatalogPolicy` to Python.** Take the set descriptors, including eligibility and `routingKind`, from the existing Swift `magic-catalog-publisher` output. The Python builder only adds printings to those sets, so there is one policy implementation.
- Emit the v2 tree through `catalog_sharding.build_manifest_payload` and `build_pointer_payload`. Add `validate_magic_v2_assembled` and `load_and_reassemble_magic_v2`, mirroring `yugioh_catalog_v2.py`.
- Build-time checks:
  - Every printing's rebuilt image URL equals its bulk `image_uris` (D4).
  - The builder rejects unknown `object` values and missing required keys.
- Emit a build report: per-set counts, excluded rows by reason, and printings with no marketplace ID.
- **Tests:**
  - A determinism test: build twice and require byte-identical output.
  - A round trip: build, reassemble, then `catalog_parity.py` against the Scryfall input with zero unexplained differences.
  - Fixtures for multi-face and reversible cards, variations, etched printings, tokens, art cards, five-character set codes, non-alphanumeric collector numbers, printings without images, and a merge and a delete migration.
- **Exit:** a full build from a fresh capture passes strict validation, parity and the image check. Record its size and the size of the `cards` shard in this document.

### PR 4.2 · First Magic reconciliation ledger

- Follow the runbook's proposed first pass. Write a ledger with `catalog_exceptions.row()`, using these reason codes:
  - no marketplace ID;
  - marketplace product disagrees on name, set or number;
  - etched finish without an etched product;
  - set name with no marketplace group;
  - out of scope (recorded, not counted).
- Choose rules by root cause.
- **Exit:** the ledger is checked in with counts, and every open row has a disposition or is explicitly deferred. Scryfall prices are keyed by Scryfall ID and do not depend on these mappings, so the ledger blocks the cutover (PR 4.10), not pricing.

### PR 4.3 · Swift reader

- Add `MagicCatalogV2` in `Games/Magic/`, modeled on the Yu-Gi-Oh! lazy reader (PR 3.4):
  - Read `meta` and `cards` at load.
  - Load a `set:<code>` shard on first access and verify it against the manifest.
  - Keep a bounded set of decoded set shards. Start at 16 and tune on device.
- Produce `ScryfallCard` values with `prices` and `purchaseURIs` left empty, and `imageURIs` rebuilt per D4. Then `catalogVariants`, `magicTreatmentEvidence`, display labels and printing families work unchanged.
- **Tests:**
  - A parity test decodes the same fixture twice: as live `ScryfallCard` JSON and as v2 shards. For every fixture printing it asserts identical:
    - `catalogVariants`, treatments and treatment display labels;
    - `tcgplayerID` and etched IDs;
    - image URLs;
    - printing-family membership.
  - Run the existing `MagicTreatmentTests`, `MagicTreatmentSnapshotTests` and `MagicHistoricalIndexTests` unchanged.
- **Exit:** the parity test passes on a full-build sample of at least one shard per set type.

### PR 4.4 · Bundled seed

- Yu-Gi-Oh!'s seed is generated at build time from its 34 MB v1 seed, kept in the repository. Magic's input is an 81 MB bulk file that will not be committed, so commit the compressed, bundled-status v2 tree itself (≈ 7.4 MB) and its capture receipt.
- Each release's seed must be a **published** revision, so a fresh install passes the channel's fresh-install ancestry checks: publish first (PR 4.9), then bundle that exact revision. Until PR 4.9 exists, the seed is a bundled-status candidate used only in flagged builds.
- The loader verifies every shard against the bundled manifest before use, as in PR 3.6.
- CI validates the committed tree strictly and runs parity against the fixture. Scryfall replaces bulk files every 12–24 hours, so a byte-for-byte rebuild from the original capture is checked by the PR author from the retained capture and recorded in the PR, not in CI.
- Keep the existing bundled v1 set seed until Stage 5, so `legacy-live` keeps working.
- **Measure:**
  - paired `ReleaseLocal` builds with and without the seed, comparing logical app bytes against the 5% budget;
  - cold launch to Portfolio, using the Stage 3.6 method.
- **Exit:** bundle growth ≤ 5%, no cold-launch regression, and the seed passes strict verification and parity.

### PR 4.5 · Channel wiring and rollout modes

- Add `MagicCatalogV2Bootstrap`, mirroring `YuGiOhCatalogV2Bootstrap`:
  - `CatalogReleaseChannel` and `CatalogShardStore` (backup-excluded Application Support, staging, corrupt-shard repair, pin-safe GC);
  - `CollectionAuthorizedActivationSource.accept` as the single generation switch.
- Repoint the existing modes (D8):
  - `remote-validation-only` becomes local shadow. The local catalog loads and answers in the background, live Scryfall stays authoritative, and every disagreement is recorded through `MagicCatalogParitySurface` (scanner, Browse, routing).
  - `remote-authority` becomes local authority. The local catalog answers; live Scryfall is used only for prices and images.
  - `legacy-live` is unchanged.
- Same-revision retry reconciles a pending activation, and the ETag advances only after acknowledgement, as in PR 3.3.
- **Tests:** activation, anti-rollback, skipped revision, interrupted activation, corrupt shard repair and low disk space. Port them from `Stage3YuGiOhDeliveryDrillTests` into a `Stage4MagicDeliveryDrillTests` class.
- **Exit:** all drills pass on the simulator. Shadow mode records zero mismatches on the full-build fixture.

### PR 4.6 · Pricing through the shared system

This PR comes before Browse and scan switch to the local catalog. Local printings carry no embedded prices, so without it every Magic price path would silently report "no price".

- **Price reads.** `CardPricing.price(for: .magic(card), …)`, `CardPricing.highestPublishedUSDPrice(for: .magic(card))` and `ScryfallPrices.amount` read `ScryfallCard.prices` from the live response today.
  - Inventory every Magic call site: Browse pages and sort, card detail, scan result, Price Check, portfolio and collection refresh, and `ScannerSettingsView` diagnostics.
  - Route each one through the shared price store.
  - A local card without a stored quote is "not checked yet", never "no USD price".
- **Batching.** `MagicPriceAdapter` and the Magic branch of `PriceRefreshController` fetch through `/cards/collection` with `id` identifiers, at most 75 per request. `ScryfallRequestPacer` already spaces that endpoint at 600 ms.
  - Match results to requests by returned ID, never by position: Scryfall says positions shift when an identifier is not found.
  - IDs in `not_found` follow [Removed and merged printings](#removed-and-merged-printings).
  - A returned ID that was not requested is an identity failure, not "no price".
- **Freshness.**
  - Scryfall updates prices once a day, so a quote fetched in the last 24 hours is not refetched.
  - Failures never overwrite a price.
  - The cache key does not include the catalog generation.
- **Volume.** Browse never fetches prices for a whole large set at once. The largest set has 5,736 printings, about 77 requests and 46 seconds. Sort-by-price orders by stored quotes and fills the visible range first, as the existing `SortPriceSlot` path does for other games.
- **Etched.** Etched quotes come from `usd_etched`, and only for printings whose finishes include etched.
- **Purchase links** follow D7.
- **No Magic price authority in Stage 4.**
  - Scryfall quotes are fetched and checked by Scryfall ID.
  - The paid-vendor fallback keys on vendor handles, not catalog mappings, so no catalog mapping can change a price's meaning.
  - Installing an authority would add the managed-source withdrawal step and its risk to existing owned prices, for no benefit.
  - Revisit only if catalog-admitted TCGplayer IDs start driving vendor lookups.
- **Tests:**
  - result matching with a `not_found` gap in the middle of a batch;
  - an unrequested returned ID;
  - an outage drill (HTTP 429, 5xx and timeout keep dated prices; a 429 triggers the pacer lockout);
  - no refetch within 24 hours;
  - portfolio continuity across a catalog revision with no price change;
  - the vendor fallback path unchanged;
  - all existing Magic pricing tests pass in `legacy-live`.
- **Exit:** a full refresh of the fixture collection makes at most ⌈N/75⌉ price requests, plus retries.

### PR 4.7 · Browse on the local catalog

- In local authority:
  - `magicSets()` returns the Browse-eligible sets from the `meta` shard.
  - Set pages come from `set:<code>` shards, paginated locally.
  - Search covers name (including face names), set and collector number. It uses the `cards` shard and opens only the sets that hold matches.
- **Order.** The live query sorts by release date descending, and Scryfall documents no tie order within a set. Define an explicit local order: release date descending, then collector number in natural order, then Scryfall ID. Parity tests compare set membership exactly and check the documented order, not Scryfall's tie order.
- Offline Browse no longer depends on cached live pages in this mode. The page cache stays for `legacy-live`.
- **Tests:**
  - membership parity between live and local for fixture sets;
  - offline Browse with no prior network;
  - search for multi-face and reversible names;
  - One Piece, Pokémon and Yu-Gi-Oh! Browse tests unaffected.

### PR 4.8 · Scan on the local catalog

- `MagicCatalogAdapter.resolution(setCode:collectorNumber:language:)` resolves from the local index in local authority.
- Ambiguous footers use the `supplement:printing-families` shard, and their member cards come from local shards instead of live fetches.
- Historical recognition keeps `MagicHistoricalIndex`. The PR 4.0 baseline asserts that every historical-index printing exists in the local catalog.
- `ResolvedMagicCardCache` is consulted only for IDs absent from the catalog. Otherwise it is unchanged, for `legacy-live`, until Stage 5.
- **Tests:**
  - The existing Magic recognition tests run in both modes: `MagicRecognitionProfileTests`, `MagicPhysicalObjectTests`, `MagicContentKindTests` and `MagicTokenPairingSessionTests`.
  - Offline scans of a modern footer, a token, an art card and a historical card.
  - `build_magic_printing_families.py --check` replays against the local catalog.

### PR 4.9 · Publish workflow

- Extend `magic-catalog.yml`:
  1. Run on a daily schedule plus manual dispatch.
  2. Skip when the bulk `updated_at` matches the last build.
  3. Capture (PR 4.0), then the Swift set-descriptor step, then build (PR 4.1).
  4. Classify changes with the existing `CatalogChangeClassification`.
  5. Run `catalog_release_preflight.py` budgets, then parity against the previous revision, with a checked-in allowlist for reviewed differences.
  6. Sign with the Magic key and publish to R2 `magic/v2/` only when something changed.
- Upload new shards and the manifest before the pointer. Never restore or re-download past revisions (the Firebase 509 lesson).
- Keep the capture as a workflow artifact for audit.
- **Exit:**
  - a staging publish produces a pointer a simulator build can follow;
  - a day with no change publishes nothing;
  - R2 response compression is recorded (see [Data format](#data-format)).

### PR 4.10 · Shadow period, cutover and acceptance

1. **Automated shadow comparison.** A CI job resolves every printing in the same-day capture through the local reader: set directory, Browse membership, scan resolution by set and collector number, and routing kind. It compares the results with what the `legacy-live` code derives from the same Scryfall rows. This is the full-coverage evidence and needs no live API traffic.
2. **Device shadow period.** Run local shadow on internal and TestFlight builds for an agreed period, proposed at 7 days.
   - Mismatches are kept only on the device today (`MagicCatalogCoordinator.parityMismatches`), and no analytics SDK is linked.
   - So this PR adds mismatch counts by surface, redacted, to the existing diagnostics export in Scanner settings.
   - Shadow mode compares against live answers the app already fetched, so it adds no network requests.
3. Fix or allowlist every mismatch class, with a root cause.
4. Run the physical-device acceptance protocol from the [parent plan](offline-catalog-delivery-plan.md#stage-3-physical-device-acceptance-owner-decision-november-30), with Magic Browse, search, card detail and scan added to the ten-loop workload. Then run the offline and pending-update drill against a staging Magic revision.
5. With owner approval, switch production configuration to local authority.
6. Record evidence in an `offline-catalog-delivery-stage-4-evidence.md` and a dated `progress.md` entry.

`legacy-live` code, the v1 set-descriptor release path, the live Browse page cache, and `ResolvedMagicCardCache` (once no row needs it) are removed in Stage 5, after old builds age out.

## Gates

| Gate | Required evidence |
| --- | --- |
| Full-catalog parity | `catalog_parity.py magic` against Scryfall's `/sets` and `default-cards` from the same day: no lost sets or printings, no changed IDs, finish and marketplace-mapping coverage equal, every difference allowlisted with a reason. |
| Coverage equal or better than `legacy-live` | Every set and printing Browse and scan reach live today is reachable locally (automated and device shadow mismatches resolved). |
| Collection safety | Magic baseline IDs all resolve; the upgrade test passes; no row lost, orphaned, re-identified or rewritten; rows with merged, deleted or absent IDs still display and price online. |
| Existing Magic tests | Recognition, treatment, historical index, activation, bootstrap and pricing test classes pass in `legacy-live` and local authority. |
| Failure drills | Fresh offline install; upgrade; corrupted download; interrupted activation; low disk space; Scryfall unavailable (429, 5xx, timeout); R2 unavailable. Browse and scan keep working and the previous verified catalog stays active. |
| Budgets | Bundle growth ≤ 5%; replaceable catalog and price data < 300 MB across all games, including peak during a Magic update; no cold-launch regression. |
| Device | Physical-device protocol passed on the lowest-RAM supported iPhone available, or the coverage gap explicitly accepted by the owner. |

Simulator results are labelled as such. None of these gates is claimed from source inspection or simulator-only evidence.

## Risks

| Risk | Mitigation |
| --- | --- |
| Memory: 108k printings is about 2.3 times Yu-Gi-Oh!'s count | Lazy per-set shards, a bounded decoded-set cache, and a name index of Oracle cards rather than printings. Measure in PR 4.3 and on device in PR 4.10. |
| Local cards silently unpriced | PR 4.6 reroutes every Magic price read before Browse or scan switch. A missing stored quote reads "not checked yet". |
| Treatment or variant drift between live JSON and shard rows | The PR 4.3 parity test compares derived behavior (variants, treatments, families, image URLs), not only raw fields. |
| Scryfall changes image URL shape | The builder rebuilds and compares every image URL and fails the publish on a difference. The previous catalog stays live. |
| Scryfall bulk shape changes | The builder rejects unknown `object` values and missing required keys, then fails the publish. The previous catalog stays live. |
| Daily churn | Content-addressed shards mean only changed sets download; price-only days publish nothing. |
| Scryfall rate limits or blocking | The existing pacer, the 30 s lockout after a 429, batched requests, no refetch within 24 h, and no whole-set price sweeps. |
| Scryfall data rules | Owner review in P5 before PR 4.5. |
| Stage 3 slips | PRs 4.0–4.4 have no dependency on the Stage 3 exit and can merge behind flags. |

## Out of scope

- Moving Magic prices to TCGCSV or any provider other than Scryfall.
- Non-English printings.
- Online Scryfall query-syntax search.
- Rewriting a collection row's stored Scryfall ID after a Scryfall merge.
- A Magic catalog price authority (revisit as noted in PR 4.6).
- Deleting `legacy-live` and related code (Stage 5).
- Republishing Scryfall prices through the R2 price feed.

## Verification log

Checked on 2026-12-03.

| Claim | How it was checked |
| --- | --- |
| Rollout modes, production `legacy-live`, Pokémon key pin | `MagicCatalogRollout.swift`, `Config/MagicCatalogProduction.xcconfig` |
| Live Browse query parameters and per-cursor page cache | `BrowseRequestBuilder.scryfallSearchURL`, `CatalogCacheStore.cardPageKey(for:cursor:)` call in `BrowseCatalog.swift` |
| Printing families are bundled; members fetched live | `MagicPrintingFamily` in `MagicCatalogRegistry.swift`; `MagicCatalogAdapter.modernPrintingChoices` |
| One request per printing for refresh | `PriceRefreshController.swift` Magic branch (`scryfall.fetchCard(id:)`) and `MagicPriceAdapter.swift` |
| Vendor fallback keyed on vendor handles; no Magic price authority | `PriceFallbackQuoteResolver.swift` (`hasDirectVendorHandle`); no Magic `GameCatalogPriceAuthority` construction found |
| Pacer spacing and 429 lockout | `ScryfallRequestPacer.swift` |
| Scryfall ID is the collection provider ID | `LegacyResolvedCard.providerID` |
| Magic v2 limits exist | `DEFAULT_LIMITS_BY_GAME["magic"]` in `catalog_sharding.py` |
| Magic parity not in CI | `compare` calls in `.github/workflows/catalog-coverage-tests.yml` |
| No analytics SDK; diagnostics export exists | No analytics or crash SDK imports found in `TradingCardScanner/`; `diagnosticsSection` and `JSONExportDocument` in `ScannerSettingsView.swift` |
| No Magic release hosted | Key handling runbook (pointer 404, 2026-10-25) and the Stage 1 origin inventory (2026-11-26) |
| Size and data edge counts | Streaming measurement of the 2026-11-11 capture; local scripts, not committed |
| `/cards/collection`: POST, max 75 identifiers, `id` supported, `not_found` list, positions shift, 2/s | Scryfall `/docs/api/cards/collection` and `/docs/api/rate-limits`, read 2026-12-03 |
| 429 gives a 30 s limit; prices update once a day; bulk collected every 12–24 h; bulk prices stale after 24 h; Default Cards 77.6 MB | Scryfall `/docs/api/rate-limits` and `/docs/api/bulk-data`, read 2026-12-03 |
| Image URLs carry a version query; images change with `image_status`; derivation not documented | Scryfall `/docs/api/images` and the `/cards/collection` example response |
| Migrations: `merge` and `delete`, old and new IDs | Scryfall `/docs/api/migrations` |
| Data rules: no paywall, no simple republishing, value added, image handling; required `User-Agent` and `Accept` | Scryfall `/docs/api`, "Use of Scryfall Data and Images" and "Required Headers" |
| **Not verified:** R2 serves shard objects compressed; ≈ 36 MB first sync if not | To be recorded in PR 4.9 |
| The app's Scryfall requests send `User-Agent` and `Accept` | `BrowseCatalog.catalogRequest(_:scryfall:)` and `ScryfallService` in `TCGdexService.swift`. The agent string `TradingCardScanner/0.1 (iOS)` is static; whether it is "accurate to your usage context" (for example, carries the app version) is an owner call. |
