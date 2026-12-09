# Pokémon market mapping expansion — 2026-12-09

**Status:** unsigned candidate and evidence. Nothing here is signed, uploaded or
published. The distributed price feed is unchanged (gate L4).

## What was built

- `publisher/pokemon-market-mappings.json`: 23,628 generated exact
  printing-and-finish → TCGplayer product/lane bindings, produced by
  `scripts/pokemon_market_mapping_expansion.py`.
- An unsigned Pokémon v2 revision 3 candidate built with
  `pokemon_catalog_v2.py candidate --with-market-mappings --mapping-expansion publisher/pokemon-market-mappings.json`.
  Its parent is the live revision 2 (`7114d5fb…`). Only the `finish-evidence`
  shard changes. It carries 23,929 bindings: the 301 reviewed revision 2 rows
  plus the generated rows, across 131 marketplace groups (15,919 products).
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
| Candidate manifest (unsigned) | `ecab1b86…`, `finish-evidence` shard `502cb8bf…` (5.57 MiB of the 8 MiB shard limit) |
| Expansion file | `publisher/pokemon-market-mappings.json` SHA-256 `99a6f8c1…` |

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

38,264 printings were classified: 23,921 mapped, 9,392 ambiguous and 4,951
with no market product.

| Era | Sets | Printings | Mapped | Ambiguous | No product |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mega Evolution (`me*`) | 9 | 2,309 | 1,444 | 819 | 46 |
| Scarlet & Violet (`sv*`, including promos) | 18 | 6,972 | 5,442 | 1,400 | 130 |
| Sword & Shield (`swsh*`) | 23 | 5,950 | 5,319 | 593 | 38 |
| Sun & Moon (`sm*`) | 17 | 4,391 | 2,005 | 1,432 | 954 |
| XY (`xy*`) | 15 | 3,048 | 1,245 | 1,556 | 247 |
| Older, promos and special sets | 136 | 15,594 | 8,466 | 3,592 | 3,536 |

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

## Not verified

- The app has not loaded this candidate. No app code changed. The candidate
  uses the existing `finish-evidence` mapping format, and the same validation
  rules apply in Python and Swift.
- Live prices for the new bindings were not checked against the feed. The
  feed does not carry the new groups until L4 clears.
