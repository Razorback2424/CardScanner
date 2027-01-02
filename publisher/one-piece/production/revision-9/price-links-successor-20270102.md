# Price links and ST37/ST38, unsigned One Piece v2 successor

Prepared 2027-01-02. **Not signed, not published, and not yet approved.** It builds
on live v2 revision 2 (envelope `415b230d…`) and would be revision 3.

| | Live revision 2 | This candidate |
| --- | ---: | ---: |
| Printings | 7,033 | 7,106 |
| Printings with an exact price link | 3,066 | 6,561 |
| Certified cards | 2,683 | 2,717 |

Nothing is removed, and no existing price link, finish, identity or certification
changes.

- **3,427 price links.** These printings were already verified against one exact
  TCGplayer product (photo, number and sole finish lane), but that product was never
  turned into a price link, so the app showed no price. Most are event-stamped cards,
  promos and booster parallels. [`link_one_piece_verified_products.py`](../../../../scripts/link_one_piece_verified_products.py)
  adds a link only if the product still has the same ID, group, number, title and sole
  lane. 259 stay open: 246 whose evidence names no product, 9 with no lane today and 4
  renamed listings.
- **ST37 and ST38.** The refresh prepared on 2026-12-21 (73 printings, 68 price links)
  was built on revision 9 and was left out when the Sleeptids revision shipped. It is
  merged here unchanged. Its 34 cards now certify. Two of the 73 are provisional EB-06
  release-event prizes (`EB02-017`), announced for January 29 and not collectible yet.

The earlier working rule left promo and event-prize printings unlinked until someone
reviewed them. Approving this candidate replaces that rule with the gates above.

Inputs and outputs are on the SSD in `CodexBuilds/CatalogReconciliation-20270102/`.
The market capture is TCGCSV build `2027-01-01T20:05:48+0000`. The payload
`op-rev11-certified.json` has SHA-256
`2b675a1ef3ba2707725bd701566250aafc75fc2f16befaa90c9f2b4b81f492b7`, and the unsigned
manifest in `op-v2-rev3-certified/` has SHA-256
`f3c0e1f6b6a874e8810995531f84a3147d42eb3db20b41196cea74786e9b0579`. The Swift publisher
validated the payload and the v2 preflight passed.

The payload is 43.8 MiB, over the 40 MiB v1 limit, so it can ship only through v2.
The price feed must publish the wider product scope together with this revision.
