# Pokémon market mapping expansion — 2026-12-09

**Status:** unsigned candidate and evidence. Nothing here is signed, uploaded or
published. The distributed price feed is unchanged (gate L4).

## What was built

- `publisher/pokemon-market-mappings.json`: 23,616 generated exact
  printing-and-finish → TCGplayer product/lane bindings, produced by
  `scripts/pokemon_market_mapping_expansion.py`.
- An unsigned Pokémon v2 revision 3 candidate built with
  `pokemon_catalog_v2.py candidate --with-market-mappings --mapping-expansion publisher/pokemon-market-mappings.json`.
  Its parent is the live revision 2 (`7114d5fb…`). Only the `finish-evidence`
  shard changes. It carries 23,917 bindings: the 301 reviewed revision 2 rows
  plus the generated rows, across 131 marketplace groups (15,913 products).
- A default-off publisher control for gate L4,
  `publisher/pokemon-price-scope.json`. While `distributionCleared` is false,
  `market_price_feeds.pokemon_v2_scope` limits the distributed Pokémon price
  scope to the 301 revision 2 lanes in 7 groups. That holds even after a wider
  signed revision goes live. Mapped printings outside the scope keep today's
  path: mirror first, then TCGdex.
- [`coverage.md`](coverage.md) and [`coverage.json`](coverage.json): per-set
  mapped, ambiguous and no-market-product counts with reason codes.

## Inputs

| Input | Identity |
| --- | --- |
| TCGCSV capture | Build `2026-12-08T20:09:21+0000`, 222 groups and 33,111 products, captured by `audit_pokemon_tcgcsv.py run` at its normal pacing |
| App inventory | Scan and Browse export (`testExportPokemonTCGCSVAuditInventoryWhenRequested`), signed v1 revision 26, ProfileLocal on a dedicated iPhone 17 / iOS 27.0 simulator |
| Candidate manifest (unsigned) | `1fd3ce80…`, `finish-evidence` shard `e3a61877…` (5.57 MiB of the 8 MiB shard limit) |
| Expansion file | `publisher/pokemon-market-mappings.json` SHA-256 `01b3a021…` |

The capture, inventory, unsigned tree and the full ledger of every unmapped
printing (`unmapped-ledger.json`, `catalog_exceptions` format, one reason per
row) are retained on the build SSD under
`CodexBuilds/PokemonMappingExpansion-20261209/`. The ledger is not committed
because of its size (3.9 MB).

## Mapping rule

A printing is **mapped** only if all of these hold:

- It is a standard finish (`normal`, `holo` or `reverse`) with no print run.
- It is a slot in the signed checklist directory.
- Exactly one single-card product in a marketplace group bound to the set has
  the card's number, the same printed total (when both state one) and the same
  name after normalization. A bracketed or parenthesized disambiguator in the
  marketplace title (for example "(Full Art)" or "(64)") is ignored when
  comparing names.
- That product lists the finish's price lane.
- The product's number passes the app's own `ProductCatalogIdentity.numbersMatch`
  check against the printing's number. The app rejects a mapped printing that
  fails it, with no fallback, so such a row is held as `appNumberCheckFails`.
- No other printing claims that product lane.
- TCGdex's own product link agrees, when TCGdex has one.

A marketplace group is bound to a set by one of these, and never by similarity:

- the exact group name, or `Series: Name`
- `Series - Name`, but only when exactly one set has that name
- the set code
- the existing promo table
- the reviewed `tcgplayerGroupID` in `finish-coverage.json`

Reviewed exceptions stay authoritative: generated rows never reuse a reviewed
price key, marketplace lane or card.

## Results

38,264 printings were classified: 23,909 mapped, 9,404 ambiguous and 4,951
with no market product.

| Era | Sets | Printings | Mapped | Ambiguous | No product |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mega Evolution (`me*`) | 9 | 2,309 | 1,444 | 819 | 46 |
| Scarlet & Violet (`sv*`, including promos) | 18 | 6,972 | 5,442 | 1,400 | 130 |
| Sword & Shield (`swsh*`) | 23 | 5,950 | 5,319 | 593 | 38 |
| Sun & Moon (`sm*`) | 17 | 4,391 | 2,005 | 1,432 | 954 |
| XY (`xy*`) | 15 | 3,048 | 1,245 | 1,556 | 247 |
| Older, promos and special sets | 125 | 15,594 | 8,454 | 3,604 | 3,536 |

The largest groups left unmapped:

- `notSignedChecklistSlot` (5,284): Browse offers the finish, but the signed
  checklist does not list it as a slot. Checklist work, not mapping work.
- `treatmentNeedsReviewedException` (3,707): stamps, Cosmos, ball patterns and
  other treatments. These need reviewed exception files, like the existing
  Prize Pack and Battle Deck files.
- `printRunLane` (2,136): 1st Edition and Unlimited lanes. The signed mapping
  format allows only Normal, Holofoil and Reverse Holofoil.
- `laneNotListed`, `noMarketGroup` and `noMatchingProduct` (2,815 together):
  no marketplace product or lane matches exactly.

Reconciliation: the candidate has 23,917 mappings and Browse has 23,909 mapped
printings. The 8 extra are reviewed revision 2 rows `tcgplayer:713248` to
`tcgplayer:713255` (the 30th Celebration basic Energy cards in `mee`). They
are signed checklist slots, but Browse lists the same cards as `mee-009` to
`mee-016`. That identity split, and the 5,284 `notSignedChecklistSlot`
finishes, are tracked separately in
[`checklist-consistency-investigation.md`](checklist-consistency-investigation.md).
Neither is resolved in this change.

## Pre-merge checks (2026-12-09)

### Accuracy review

- **Automated pass over all 23,616 generated rows.** Each row's number and set
  pass the app's exact `ProductCatalogIdentity.numbersMatch` and set check
  against its printing. No product is claimed by two cards, and no lane is
  missing from the capture. The pass found no disagreement on name, number or
  rarity. It also caught 12 e-Card `050a`-style rows that Python accepted but
  the app would reject without a fallback. Those rows are now held as
  `appNumberCheckFails`.
- **Stratified manual sample.** I read 233 rows: up to 6 seeded rows from each
  of the 39 era × subset × finish strata (WotC through Mega Evolution; main
  sets, Trainer Gallery, Galarian Gallery and Shiny Vault; normal, holo and
  reverse). In every row the app card, marketplace product, number, rarity
  and lane agreed. Examples include the Legend top and bottom halves, Full Art
  and Secret numbering past the set total, Lv.X, the e-Card letter-suffixed
  numbers, and Delta Species Ditto forms. There was no stamp, Prerelease,
  Staff or Cosmos listing.
- **Gaps.** No promo set is mapped; promos stay unmapped. Sun & Moon and XY
  subsets map little, because most of their finishes fall under
  `notSignedChecklistSlot`. The review compared catalog identity only, not
  live price values. Script: `review/review_mappings.py` on the build SSD.

### Loaded through the Swift reader

`PokemonCatalogV2CandidateTests` (opt-in, `TEST_RUNNER_POKEMON_V2_CANDIDATE_ROOT`)
re-signs the unsigned candidate with the fixture test key, never the
production key, and loads it through `PokemonCatalogV2.contents` and
`installedMarketMappings`. It confirms these:

- The parent is the live revision 2 (`7114d5fb…`), and only `finish-evidence`
  changed.
- 23,917 mappings decode, and the full reader and launch-time mapping reader
  agree exactly.
- Every one of the 301 revision 2 keys keeps the identical catalog price
  identity and legacy equivalence. Installing revision 3 therefore withdraws
  no price that revision 2 vouches for.

### Cost against revision 2 (iPhone 17 / iOS 27.0 simulator)

Each revision was measured in its own test process; medians are shown.

| | Revision 2 | Revision 3 candidate | Change |
| --- | ---: | ---: | ---: |
| `finish-evidence` shard | 1,314,122 B | 5,836,576 B | +4.3 MiB |
| Same shard, bundled (deflate) | 66,958 B | 397,549 B | +323 KiB |
| App seed directory | 1.45 MiB | 1.76 MiB | +323 KiB |
| Hosted revision total | 21.15 MiB | 25.46 MiB | +4.3 MiB (one shard to download) |
| Mapping decode (launch price path) | 8.2 ms | 267.9 ms | +260 ms |
| Full reader (install validation) | 716 ms | 894 ms | +178 ms |
| Resident mapping table | 2.8 MiB | 29.1 MiB | +26 MiB |
| Test-process peak footprint | 819 MiB | 1,026 MiB | +207 MiB (harness peak, includes fixture) |

The mapping decode and its resident table are the costs to weigh before
activation. They are fine for an unsigned candidate. Before signing, consider
decoding the mapping table lazily or into a compact form.

### Gate L4 off: pricing and fallback

Production Pokémon runs v2 in `remoteAuthority` mode, so installing revision 3
would make the app use these mappings. With L4 off, the feed still publishes
only the 7 reviewed groups. For a newly mapped printing:

- **Identity.** The app's set and number check passes for every generated row
  (see the accuracy review). A failing row would have thrown with no fallback.
- **Mirror.** `TCGCSVProductPriceSource` looks up the group in the verified
  build manifest before any request. An unpublished group fails as
  `providerUnavailable` with no network request, and it is cached as a
  failure for 15 minutes.
  `testV2GroupOutsideThePublishedScopeNeverReachesTheNetwork` covers this: no
  `tcgplayer/3/…` or v1 request, and no cache file.
- **Fallback.** `PokemonPriceAdapter` then uses the TCGdex quote, the same
  request it makes today for an unmapped printing. Today's later
  `marketPrices.fallback` step can only price reviewed products and
  `PokemonTCGCSVMapping` entries. All of those sit in the 7 reviewed groups,
  which the generator never maps, so nothing is lost.
- **Collection prices.** Revision 2 already withdraws mirror prices for every
  key outside its 301. Revision 3 keeps those 301 identities unchanged and
  only adds keys, so no valid collection price is withdrawn. TCGdex prices
  are not managed by the authority and are untouched.
- **Prefetch** downloads only groups the verified build manifest publishes, so
  the scope cap also bounds it.
- **Edge case.** If the v2 price index is missing and the app falls back to the
  legacy v1 mirror (no manifest), an unpublished group would be requested
  once from our own mirror. That request gets a 404 and is then held for
  15 minutes. It never goes upstream to TCGplayer.

## Not verified

- No device run. Simulator measurements only.
- Live prices for the new bindings were not checked against the feed. The
  feed does not carry the new groups until L4 clears.
- The adapter step from a mirror miss on a mapped printing to TCGdex
  (`PokemonPriceAdapter.refresh`) was traced in source only. No test covers
  it, and it was not exercised with the revision 3 table installed. A
  revision 3 activation PR should add that test.
