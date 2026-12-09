# Pokémon Browse finishes missing from the signed checklist — open investigation

**Status:** open. This is a catalog-consistency question, separate from the
market mapping expansion in [`README.md`](README.md). Nothing here changes a
catalog, and the mapping generator does not add these finishes. Raised
2026-12-09.

## Question

Browse offers 5,284 finishes that the signed v2 checklist directory does not list as
slots. For each one, which source is right: the Browse finish or the signed checklist?

Until that is answered, these printings stay unmapped with reason
`notSignedChecklistSlot`. Mapping them would attach a signed price to a finish that the
signed checklist does not say exists. An unavailable price is better than that.

## What is known

Inputs: the app inventory for signed v1 revision 26, the signed v2 revision 2
checklist, and TCGCSV build `2026-12-08T20:09:21+0000`. The ledger rows are in
`unmapped-ledger.json` on the build SSD under
`CodexBuilds/PokemonMappingExpansion-20261209/expansion/`, with reason
`notSignedChecklistSlot`.

- Every one of the 5,284 has exactly one marketplace product and lane that
  passes the exact mapping rule. The checklist slot is the only thing
  missing.
- By finish: 3,021 reverse holo, 1,888 holo and 375 normal.
- By era: XY 1,547, Sun & Moon 1,396, Black & White 1,093, other and special
  sets 512, Mega Evolution 271, Sword & Shield 247, Scarlet & Violet 127,
  WotC 41, Diamond & Pearl 28 and HeartGold SoulSilver 22.
- 62 sets are involved. The largest are `sm12` (293), `sm8` (246), `swshp`
  (246), `me06` (219), `sm7` (198), `sm2` (184), `xy5` (181) and `xy8` (180).
- The pattern is concentrated in XY, Sun & Moon and Black & White reverse
  holos, and in Sword & Shield and Scarlet & Violet promo holos.

## A related identity split (the 8 extra mappings)

The revision 3 candidate carries 23,917 mappings, but the coverage report counts
23,909 mapped Browse printings. The 8-row difference is a second consistency
finding of the same kind:

- The reviewed revision 2 rows `tcgplayer:713248` to `tcgplayer:713255` (set
  `mee`, holo, group 24461) are the eight 30th Celebration basic Energy cards.
  They are signed checklist slots and priced today through the reviewed
  `PokemonTCGCSVMapping` table.
- The Browse inventory does not list those IDs. It lists the same physical cards
  as `mee-009` to `mee-016` holo, which name the same products (713248 to 713255,
  "Basic X Energy - 0NN (30th Celebration)").
- The generator classifies `mee-009` to `mee-016` as `treatmentListing`
  because of the parenthesized treatment, so neither identity is double-mapped.

The question here is which identity Browse, collection rows and the price
key should use for these eight cards. That is a decision for the catalog
reconciliation work, not for this mapping change.

Reconciliation: 23,917 mappings = 23,909 mapped Browse printings + 8
reviewed `tcgplayer:7132xx` rows that Browse does not list.

## Suggested approach (not started)

1. Sample each era and finish from the ledger and compare three sources: the
   physical card list (set checklist or scans), TCGdex variants, and the
   TCGplayer product. Begin with XY, Sun & Moon and Black & White reverse
   holos.
2. If the checklist is wrong, fix it through a reviewed, signed checklist revision
   (see [`automatic_pokemon_catalog_updates_plan.md`](../../../plans/automatic_pokemon_catalog_updates_plan.md)),
   not through the mapping generator.
3. If Browse is wrong, remove the finish from Browse through the same
   reviewed path.
4. Rerun `pokemon_market_mapping_expansion.py generate`. The slot rule maps
   the fixed slots automatically.

Follow the edge-case policy: where collectors disagree, favor user flexibility,
but never at the cost of trust, speed or accuracy.
