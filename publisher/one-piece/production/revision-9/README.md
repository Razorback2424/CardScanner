# One Piece production revision 9 candidate

[The unsigned candidate](candidate.json) builds on the [signed, live revision
8](previous-envelope.json) (envelope SHA-256
`80c169fc4e3ecb42f24781f69b721a06516016a1eaad3edbc7da26072343a846`, payload
`54c4866288a58ba02f490bbb2ed2dd13b748439b3243c6630439c69d222f9c0c`). That is
the pricing-only release described below, published on December 2, 2026 and
fetched from `catalog.scan-stash.com/one-piece/v1/current.json` on December 7.

The candidate SHA-256 is
`40232b12dfb242735e2cbcae25d1787b767d8d8531e0d068da1965f3ff19465e`.

## Renumbered from revision 8 (2026-12-07)

The OP-18 certification pass and the stamped-finish upgrade below were built
on revision 7 and numbered 8 (`812b1b2a…`). Revision 8 was already live as the
pricing-only release, so that candidate would have reused a published revision
number with different content. It is rebuilt here as revision 9, with live
revision 8 as its parent and a past `generatedAt`. Revision 9 differs from it in
`revision` and `generatedAt` only. Its registry, observations, inventories and
indexes are byte-for-byte equal under canonical JSON. Against live revision 8 it
adds the 38 certified printings and 76 stamped-finish upgrades described below,
and it removes or re-identifies nothing.

The publisher's `build` validated the transition from revision 8: 7,031
retained printings, change class `protectedReview`. A signing rehearsal with
a throwaway key, against the live revision 8 envelope, verified the artifact
with no market-mapping invalidations. Nothing was signed with the production key.

```sh
python3 - <<'PY'   # split the reviewed content into build inputs
import json
c = json.load(open("candidate-812b1b2a.json"))
for key in ("registry", "observations", "inventories"):
    json.dump(c[key], open(f"{key}.json", "w"))
PY
one-piece-catalog-publisher build --registry registry.json \
  --observations observations.json --inventories inventories.json \
  --revision 9 --generated-at 2026-12-07T16:50:00Z \
  --previous live-rev8-payload.json --output candidate.json
python3 scripts/catalog_release_preflight.py --game one-piece --payload candidate.json
```

`candidate-812b1b2a.json` is the former revision 8 candidate. It is in the git
history at `publisher/one-piece/production/revision-8/candidate.json`. Everything
is on the SSD in `CodexBuild/OnePiece-rev9/`.

## Revision 8, the live pricing-only release

Revision 8 builds on the [signed revision 7
predecessor](../revision-8/previous-envelope.json). On December 2, 2026, the app's configured
catalog URL, the R2 staging origin, and the Firebase backup served these same
revision 7 bytes. The publisher verified the signature against the app pin.

The TCGCSV build `2026-12-01T20:05:31+0000` supplies 119 exact mappings and
positive captured quotes for the existing OP-18 base printings (81 Normal and
38 Foil). Sleeptids (`OP18-093`) keeps product `733000` because the renamed
listing's image is byte-identical to the retailer image in its revision 7
finish evidence. TCGplayer reused the unqualified name for a different
artwork.

Bandai's post-release checklist lists 40 additional presentations, including
reprints. The pricing step recorded those as Browse discovery entries and
cleared 20 stale family completeness flags.

## OP-18 certification pass (2026-12-02)

A second pass on the same day verified 38 of those 40 presentations and
certified their card families. That candidate had SHA-256
`0c0b56d32f402bbbefbdac109e83b24a44b6dbb25433cd87ed13a91713d65890` and
replaced the pricing-only candidate
(`54c4866288a58ba02f490bbb2ed2dd13b748439b3243c6630439c69d222f9c0c`).
The [stamped-finish upgrade](#stamped-finish-upgrade-2026-12-07) below
replaces it in turn.

- **Printings:** 38 new verified Foil printings, matched to their TCGplayer
  listings in group `24833` by the retail replay. They are 31 OP-18 parallels
  and 7 SP or alternate-art presentations of cards from OP-13, OP-17, ST-24 and
  ST-34. Two titles needed a reviewed rule in the replay:
  "(Alternate Art) (Gold)" is a gold-framed alternate art (Loki `OP17-119_p3`,
  Saint Shamrock `OP18-119_p2`), and "(Holy Knights of God Super-Alt Art)" is
  Saint Gunko's Super Alternate Art (`OP18-065_p2`). A side-by-side photo
  review confirmed each pairing.
- **Certification:** 118 of 119 OP-18 cards are certified complete (92
  before), and 2,682 of 2,969 cards overall (2,650 before). No card lost
  certification. Every certified card's `coverageReviewReference` now names
  this run's certification report. Three base printings gained a retailer
  alias as part of certification.
- **Unchanged:** every existing printing, finish and the 3,066 market
  mappings, including the 119 OP-18 base mappings from the pricing step.
- **Size:** the payload is 37.07 MiB of the 40 MiB cap.

After this pass the exception ledger had 77 open rows (115 before):

- **Sleeptids (`OP18-093_p1`, `_p2`), reason
  `multipleStandardArtworksNeedConvention`.** Bandai prints three Rare
  artworks of this card. TCGplayer sells each as its own Foil product at the
  same price: `733000` (the base, already mapped), `735247` (plain title,
  `_p1`) and `735246` (`_p2`). The photos match unambiguously. The catalog has
  no convention yet for two standard artworks of one card in the same
  release, so the card stays uncertified.
- **75 stamped singles in group `24834`, reason
  `stampAndFinishNeedVerification`.** They remain known-unpriced provisional
  printings, so they do not block certification. TCGplayer now lists a
  Normal-only lane for each, which is the finish evidence OP-16's stamped
  cards were verified with. The event-stamp reconciler skipped printings an
  earlier run added, so it could not yet upgrade these.

## Stamped-finish upgrade (2026-12-07)

The event-stamp reconciler now upgrades a stamped printing that an earlier run
added as known-unpriced once its marketplace group lists one Normal lane. The
card must pass every card-level check a new stamped printing passes; only
known-unpriced provisional printings of the same event and stamp qualify. The
coverage audit applies the result as a finish update. The
upgraded candidate, numbered 8, had SHA-256
`812b1b2a8093d08d9bc34e2dee171f2e9d2ae9f6ae8e19e8c962b0874130b7fa`; revision 9
carries its content.

- **Upgraded:** 76 printings, from provisional with no finish to verified
  Normal. They are the 75 OP-18 4th Anniversary gold-stamped singles in group
  `24834` and Shave (`OP07-094`, 500 Years in the Future Pre-Release), whose
  marketplace photo also matches the base Bandai render. Each now carries a
  new listing observation from the same retained TCGCSV build
  (`2026-12-02T20:05:44+0000`) and a finish evidence entry.
- **Held:** two 1st Anniversary Tournament stamps (`OP05-048`, `OP05-061`)
  still have no price lane, so they stay known-unpriced. The 2022 Super
  Pre-Release `P-001` comes from a different resolver and is out of scope.
- **Unchanged:** every other printing, finish, mapping and certification.
  `catalog_parity.py one-piece` reports only these 76 printings and the
  derived index digest. Certification stays at 2,682 of 2,969 cards, because
  known-unpriced stamps never blocked their families.
- **Size:** the payload is 37.16 MiB of the 40 MiB cap.

The [exception ledger](exceptions.json) now has 2 open rows (77 before), both
for Sleeptids.

## Reproduce the pricing-only candidate

Use the retained TCGCSV group `24833`, Bandai series `569118`, and Sleeptids
artwork captures. The ledger records their hashes and capture times. The
source bytes are retained on the external SSD. Run from the repository root
with `CAPTURES` set to the retained capture directory and `WORK` set to a new
working directory on the SSD.

```sh
BASE=publisher/one-piece/production/revision-7/candidate.json
mkdir -p "$WORK"
PYTHONDONTWRITEBYTECODE=1 python3 scripts/prepare_one_piece_op18_market.py \
  --verified-payload "$BASE" --tcgcsv-capture "$CAPTURES/capture" \
  --bandai-capture "$CAPTURES/bandai" --sleeptids-capture "$CAPTURES/sleeptids" \
  --output "$WORK/inputs"
swift run --package-path OnePieceCatalogCore --scratch-path "$WORK/swift-build" \
  one-piece-catalog-publisher build --registry "$WORK/inputs/registry.json" \
  --observations "$WORK/inputs/observations.json" --inventories "$WORK/inputs/inventories.json" \
  --previous "$BASE" --revision 8 --generated-at 2026-12-02T15:26:24Z \
  --output "$WORK/candidate.json"
python3 scripts/catalog_release_preflight.py --game one-piece --payload "$WORK/candidate.json"
```

The candidate SHA-256 is `54c4866288a58ba02f490bbb2ed2dd13b748439b3243c6630439c69d222f9c0c`.
The protected workflow signs and publishes the candidate from `main`. The
app's price mirror also needs its next successful build with the new One
Piece price scope. Both OP-18 mirror files returned 404 during the review.

## Reproduce the certification pass

Run from the repository root with `W` set to a new working directory on the
SSD. Start from the pricing-only candidate above.

1. Capture a complete TCGCSV category 68 snapshot (every group's products and
   prices, bracketed by `last-updated.txt`) with `TCGCSVSnapshot` from
   `scripts/one_piece_tcgcsv_capture.py` into `$W/TCGCSV-All`. This pass used
   build `2026-12-02T20:05:44+0000`.
2. Capture every Bandai series:
   `python3 scripts/audit_one_piece_coverage.py --capture-root "$W/Bandai" --release "$PRICING" --output "$W/coverage-0.json"`.
3. Replay the OP-18 listings with the [products manifest](op18-retail-products.json):
   `python3 scripts/reconcile_one_piece_retail_printings.py --release "$PRICING" --products publisher/one-piece/production/revision-9/op18-retail-products.json --bandai-captures "$W/Bandai" --artwork-captures "$W/Artwork" --market-captures "$W/TCGCSV-All" --tcgplayer-listings --fetch-missing-artwork --output "$W/retail.json" --evidence-report "$W/retail-evidence.json"`.
4. Apply with `audit_one_piece_coverage.py --offline --discovery-inputs --reviewed-additions "$W/retail.json"`,
   build with `--previous publisher/one-piece/production/revision-7/candidate.json --revision 8 --generated-at 2026-12-02T22:00:00Z`,
   then run `certify_one_piece_coverage.py report` and `certify`, apply the
   certification additions the same way, and build again.
5. `python3 scripts/catalog_release_preflight.py --game one-piece --payload candidate.json`.

The captures, numbered coverage and certification reports, and both
candidates are on the SSD in `OnePieceOP18Certify-20261202/`.

## Reproduce the stamped-finish upgrade

Start from the certification-pass candidate, with `O` set to the
certification pass's SSD directory and `W` to a new one.

1. `python3 scripts/reconcile_one_piece_event_stamps.py --release "$W/candidate-0.json" --rules publisher/one-piece/event-stamp-products.json --bandai-captures "$O/Bandai" --event-captures "$W/EventPages" --artwork-captures "$W/EventArtwork" --market-captures "$O/TCGCSV-All" --output "$W/event-stamps-upgrade.json" --report "$W/event-stamps-upgrade-report.json"`,
   with `EventPages` copied from `$O` and a new `EventArtwork` root.
2. `python3 scripts/audit_one_piece_coverage.py --capture-root "$O/Bandai" --release "$W/candidate-0.json" --output "$W/coverage-1.json" --offline --discovery-inputs "$W/inputs-1" --reviewed-additions "$W/event-stamps-upgrade.json"`.
3. Build from `$W/inputs-1` with `--previous publisher/one-piece/production/revision-7/candidate.json --revision 8 --generated-at 2026-12-07T18:00:00Z`,
   then run the preflight and
   `catalog_parity.py one-piece --before "$W/candidate-0.json" --after "$W/candidate-1.json"`.

Everything is on the SSD in `OnePieceStampUpgrade-20261207/`, including the
reviewed parity allowlist.
