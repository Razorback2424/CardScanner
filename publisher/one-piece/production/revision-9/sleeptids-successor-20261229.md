# Sleeptids unsigned One Piece v2 successor

Sean approved these two artworks on December 29, 2026. The reviewed
[artwork evidence](sleeptids-artworks.json) binds `OP18-093_p1` to TCGplayer
product `735247` and `OP18-093_p2` to product `735246`. The original
`OP18-093` artwork retains product `733000`. The retained coverage replay
cleared both exception rows and certified the three-artwork family. The
[parity approvals](sleeptids-successor-parity-20261229.json) bind the exact
reviewed changes to the signed revision 9 content.

The retained unsigned payload `sleeptids-certified-final.json` has SHA-256
`46438e5076284e042a080f5d9acdc969bc7e57a3a43c8432f4d50e9a3f6536ac`.
It is revision 10 in the v1 wire format. Build revision 2 of the v2
channel with the signed v2 revision 1 manifest as its parent.

```sh
python3 scripts/one_piece_catalog_v2.py candidate \
  --payload "$SLEEPTIDS_PAYLOAD" \
  --parent-manifest TradingCardScanner/OnePieceCatalogSeed/hosted-manifest.json \
  --review-id catalog-batch-20261229-sleeptids \
  --output-dir "$ONE_PIECE_UNSIGNED"
python3 scripts/catalog_parity.py one-piece \
  --before publisher/one-piece/production/revision-9/candidate.json \
  --after "$ONE_PIECE_UNSIGNED" \
  --allowlist publisher/one-piece/production/revision-9/sleeptids-successor-parity-20261229.json
python3 scripts/catalog_release_preflight.py --game one-piece-v2 --tree "$ONE_PIECE_UNSIGNED"
```

The unsigned v2 manifest SHA-256 is
`6877f419a69ced5ce64b909e5ece8fab479443ae574f8f7f65e004eef032e67e`.
The parent envelope SHA-256 is
`54fce00455693745f4e18e0b9c361db8f076c783811fdc1b0b03c2fdb65edbe9`.
