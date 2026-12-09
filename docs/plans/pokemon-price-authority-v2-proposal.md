# Pokémon price authority under v2 — proposal

**Status — 2026-12-09.** The owner approved implementation and local validation
of the unsigned candidate. Catalog signing and publication require review of
the completed candidate and evidence.

The candidate carries 301 exact printing-and-finish bindings across seven
legacy price groups in the existing `finish-evidence` shard. The signed v2
manifest will bind the shard by size and SHA-256. The other 202 shards, inner
release 26, checklist bytes and finish certifications retain their values.
The outer revision advances to 2. The scope reader verifies the pinned pointer
and manifest signatures and the shard hash. The offline publication pipeline
reproduces the exact R2 price build for Firebase while retaining the legacy
price lanes.

The app switches mapping generations at launch through its existing catalog
asset activation. For mapped printings it checks the mirror first and retains
the existing provider fallback for eligible variants. Collection and quote
storage keep equivalent legacy mirror observations, with their original
timestamps, and check the approved mapping identity before committing a price.
The archived implementation supplied the pricing and authority behavior.
The v2 release and price-build formats supply its distribution and trust chain.

## Original proposal and source history

Source of the work: branch `integration/pokemon-price-authority-and-scanner-band`.
Its independent scanner-band commit (`5f2bea41`) reached main through
[#177](https://github.com/Razorback2424/CardScanner/pull/177). The original
price-authority work spans five commits.

| Commit | What it does |
| --- | --- |
| `4ad4a946` | Adds signed market mappings (Pokémon printing → TCGplayer product and price lane) and `marketMappingsSHA256` to **v1** catalog releases (PokemonCatalogCore builder, validator and publisher) |
| `cb6e0070` | Price workflow derives the Pokémon price scope from the live signed v1 release (Ed25519 check against the pinned keys), records a scope receipt and requires it before R2 publication |
| `a02ce635` | App prices Pokémon from the signed mirror first, using the signed mappings. Lookups carry the identity of the catalog that produced them, so an owned price from a superseded catalog cannot overwrite or revive a current one (37 files, ~5k lines) |
| `2d9777a4` | Rolls back catalog activation when the mapping companion save fails |
| `3c247de8` | Checks the price authority before writing a price |

## What main does today

- **App:** for most printings, `PokemonPriceAdapter` uses the TCGdex
  single-card response (TCGdex's embedded TCGplayer price). It falls back to
  our own price mirror only when TCGdex fails or is stale, and only for cards
  in two app-code tables:
  - `PokemonTCGCSVMapping` (196 holofoil cards);
  - `PokemonReviewedMarketProduct` (prize packs and the other reviewed
    finish files).
- **Price workflow:** `market_price_feeds.py` builds the Pokémon scope from
  those same repository files (the Swift mapping table plus the
  `publisher/pokemon-*.json` finish files). It does not read a signed catalog.

## What would be lost without this work

1. **Our own signed mirror as the primary Pokémon price source.** It would
   cover every mapped printing, not 196 cards plus reviewed finishes, and
   main's dependence on TCGdex's live per-card price would drop. TCGdex is a
   third-party host and is rate-limited behind a circuit breaker, and the
   [price gap plan](pokemon_usd_price_gap_plan.md) records whole sets it does
   not price.
2. **Mapping changes without an app release.** Today a new or corrected
   TCGplayer binding needs a new app build. Signed mappings would change with
   the catalog.
3. **Price authority bound to the catalog.** A price or "unavailable" result
   is accepted for an owned card only while the catalog that produced it is
   still the authority. This closes a class of stale-overwrite bugs after
   catalog updates.
4. **A signed price scope.** The publisher would price exactly what the
   signed catalog maps, and refuse to publish otherwise, instead of trusting
   repository files.

## Why v2 does not carry the mappings

- **v1 never shipped them.** The live signed Pokémon v1 release (revision
  26, generated 2026-11-19) has no `marketMappingsSHA256`. Commit `4ad4a946`
  was never used for a signed publication.
- **v2 was built as a lossless copy of what v1 shipped.**
  `scripts/pokemon_catalog_v2.py` carries the v1 release, snapshot,
  checklists and finish files byte for byte. It says that marketplace
  mappings "live in app code and publisher inputs". Since v1 carried none,
  v2 has none to carry.
- **The branch has the machinery but no mapping data.** Mappings enter a
  build only from per-set `marketMappings` overrides in
  `publisher/catalog-input.json`, or by carry-forward from the active signed
  snapshot. The branch's input has 77 sets and **0** mappings, and nothing
  has been published to carry forward. Even signed as-is, the branch would
  have published an empty table. The 196-entry Swift table was never moved
  into it.
- **Its trust anchor is now the wrong format.** `cb6e0070` verifies the v1
  envelope and the v1 `marketMappingsSHA256`. Under v2, the authority is the
  v2 manifest and its shards.

## Recommended approach (simplest durable)

Carry the mappings as data in the signed **v2** catalog, and port only the
app and workflow behavior that has no v2 equivalent. Do not revive the v1
format change.

1. **Data (unsigned work first).**
   - Add a `market-mappings` supplement shard to the Pokémon v2 format, or a
     `marketMappings` list inside each `set:<id>` shard. Each entry is
     printing ID, TCGplayer group, product ID and price lane (subtype).
   - Seed it from what main already trusts: the 196-entry
     `PokemonTCGCSVMapping` and the `PokemonReviewedMarketProduct` bindings.
     Then extend coverage set by set with a reviewed generator. Exact match
     on set, number and finish only, with ambiguous rows left unmapped,
     following the One Piece mapping repair pattern.
   - `pokemon_catalog_v2.py check` keeps proving the round trip. Mapping
     validation also requires that each mapping names a card in that set's
     checklist, which the branch's builder already enforces.
2. **Price workflow.**
   - Add `capture-r2-scopes --pokemon-v2`, the same pattern as One Piece
     and Yu-Gi-Oh!: read the R2 v2 pointer, then the manifest, then the
     mapping shard(s), and project the scope from them.
   - Verify the Ed25519 signature here, not only hashes. This is the N2 fix,
     shared with Yu-Gi-Oh!. Because the mappings are a small shard, this does
     not need the full-catalog download that N3 describes.
   - The scope-before-pointer ordering (A4) applies unchanged.
   - Replaces the v1 receipt in `cb6e0070`.
3. **App.**
   - Read mappings from the active verified v2 contents, which the
     coordinator already verifies, instead of a v1 companion file. This
     removes the companion save that `2d9777a4` had to roll back.
   - Port `PokemonLivePriceSelection` (mirror first, TCGdex as fallback)
     and the catalog-identity authority from `a02ce635`/`3c247de8`, as a
     separate, reviewable change against current main. The branch versions
     conflict with main's `PriceRefreshController` and
     `SignedCatalogReleaseStore`.
   - Keep the app-code tables as the fallback for bundled installs until
     the signed table covers them.
4. **One signed publication.** Pokémon v2 revision 2 adds the mapping data.
   It is signed only after the unsigned candidate, price-scope projection
   and app tests pass, and with the owner's approval as usual.

Effort and order: data generator and shard format, then the workflow scope,
then the app port. Each is its own PR. The signed revision comes last.

Alternatives considered:
- **Revive v1 mappings** (ship `4ad4a946` and sign a v1 revision). Rejected:
  it extends v1 just before its retirement, needs v1 key operations, and
  still has no mapping data.
- **Keep mappings in app code and only port the authority and mirror-first
  logic.** This is the smallest change, and it delivers items 1 and 3 for
  the 196 mapped cards. It keeps the release-coupled mappings and the
  unsigned scope. It is a reasonable first step if the owner wants no
  signed publication soon, and it does not block the recommended approach.

## Publication review

- Review the unsigned revision 2 and the app and publisher verification
  before signing or publishing it.
- The original branch remains recoverable through the
  [archive inventory](consolidation-archive-inventory.md).
