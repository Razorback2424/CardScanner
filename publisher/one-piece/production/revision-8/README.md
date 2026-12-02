# One Piece production revision 8 candidate

[The unsigned candidate](candidate.json) builds on the [signed revision 7
predecessor](previous-envelope.json). On December 2, 2026, the app's configured
catalog URL, the R2 staging origin, and the Firebase backup served these same
revision 7 bytes. The publisher verified the signature against the app pin.

The TCGCSV build `2026-12-01T20:05:31+0000` supplies 119 exact mappings and
positive captured quotes for the existing OP-18 base printings (81 Normal and
38 Foil). Sleeptids (`OP18-093`) keeps product `733000` because the renamed
listing's image is byte-identical to the retailer image in its revision 7
finish evidence. TCGplayer reused the unqualified name for a different
artwork.

Bandai's post-release checklist lists 40 additional presentations, including
reprints. The candidate records those as Browse discovery entries and clears
20 stale family completeness flags. The 75 stamped singles in TCGCSV group
`24834` now have Normal price lanes. The only published image in that group
is for the sealed pack, so the singles still lack the printing evidence
needed to verify their finishes. See the [exception ledger](exceptions.json).

## Reproduce the candidate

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
