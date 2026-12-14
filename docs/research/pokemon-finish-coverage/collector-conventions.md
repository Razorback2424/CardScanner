# Pokémon finish coverage: collector conventions

**Status:** current. Decided 2026-11-18 for the batch finish certifier
(`scripts/certify_pokemon_finish_coverage.py report-all` / `certify-all`).
The machine-readable rules are in
[`publisher/pokemon-finish-conventions.json`](../../../publisher/pokemon-finish-conventions.json)
and [`publisher/pokemon-finish-coverage-groups.json`](../../../publisher/pokemon-finish-coverage-groups.json).

## Principle

The owner's rule: follow what collectors expect when they look up the card.
Where references genuinely disagree, give the user more choice. Never present
a guess as certified fact, never show a wrong price, and never slow the app.

In the app this works as follows:
- A **certified** card lists exactly the printings the evidence proves.
- A card that is not certified keeps its projected finishes as selectable
  choices and shows "Finishes not yet confirmed" in card details.

Leaving a card uncertified is therefore the flexible option. It is never a
silent claim.

Every convention below only builds a cited resolution. `certify()` re-checks
that resolution with its unchanged gates. Each certificate records how it
differs from the bundled checklist slots (`slotChanges`).
`testCertifiedFinishCoverageIsCompleteAndConsistent` then checks each
difference against the set's evidence report. That check replaces the earlier
"certificate equals slots" test with a stricter one: nothing differs without
evidence.

## Decisions

### EX Delta Species title suffixes (2026-11-21)

The checklist's trailing `δ` and TCGplayer's trailing `(Delta Species)`
refer to the same designation on the card. For example, the publisher lists
Ampharos at 1 in Dragon Frontiers, TCGplayer titles its 1/101 product
“Ampharos (Delta Species),” and Cardmarket includes both the symbol and the
words. PriceCharting and PSA distinguish the card's holo and reverse foil
under the same set and number.
[Pokémon publisher checklist](https://assets.pokemon.com/assets/cms/pdf/tcg/checklists/dragonfrontiers_checklist.pdf)
[Bulbapedia's printed designation](https://bulbapedia.bulbagarden.net/wiki/Delta_Species_%28TCG%29)
[TCGplayer Ampharos 1/101](https://www.tcgplayer.com/product/83549)
[Cardmarket Ampharos](https://www.cardmarket.com/en/Pokemon/Products/Singles/EX-Dragon-Frontiers/Ampharos-Delta-Species-DF1)
[PriceCharting PSA/CGC index](https://www.pricecharting.com/pop/set/pokemon-dragon-frontiers)
[PSA Dragon Frontiers guide](https://www.psacard.com/priceguide/non-sports-tcg-card-values/2006-poke-mon-ex-dragon-frontiers/4069)

The reviewed title rule pins the exact set and marketplace group ID/name in
five English releases. It requires the two explicit suffixes, the same
base title and collector number, the exact market denominator and one product
at that number. A qualifier such as a promo label or a different number in
the title remains subject to the ordinary title checks. Reports bind the
reviewed title rule to their comparison evidence, and certification replays
the same title check before applying the existing finish requirements.
[Reviewed rule](../../../publisher/pokemon-finish-conventions.json)

| Set | Title matches | Entries fully closed |
| --- | ---: | ---: |
| EX Delta Species | 34 | 67 |
| EX Legend Maker | 1 | 2 |
| EX Holon Phantoms | 45 | 86 |
| EX Crystal Guardians | 12 | 23 |
| EX Dragon Frontiers | 77 | 149 |

Eleven cards retain a finish or stamp exception after their product matches.
For example, Ampharos `ex15-1` still needs exact Tom Roos championship-stamp
evidence. The title rule establishes the main-group match and leaves the
separate championship printing under its own evidence requirements.

### Aquapolis and Skyridge H-numbered titles (2026-11-21)

Aquapolis and Skyridge each have a separate 32-card holo series. TCGplayer
titles Aquapolis Ampharos as “Ampharos (H1)” and carries `H01/H32` in the
structured collector number. Cardmarket and PSA also use `H1`. For
Skyridge Alakazam, the collectors' checklist and PSA/CGC index identify
the holo as `H1`. Its regular-numbered printings belong to the main set.
[TCGplayer Aquapolis](https://www.tcgplayer.com/categories/trading-collectible-card-games/pokemon/price-guides/aquapolis)
[Cardmarket Ampharos](https://www.cardmarket.com/en/Pokemon/Products/Singles/Aquapolis/Ampharos-V1-AQH1)
[PSA Aquapolis guide](https://www.psacard.com/priceguide/non-sports-tcg-card-values/2003-poke-mon-aquapolis/3267)
[Skyridge holo checklist](https://bulbapedia.bulbagarden.net/wiki/Skyridge_%28TCG%29)
[PriceCharting PSA/CGC index](https://www.pricecharting.com/pop/item/pokemon-skyridge/alakazam-h1)

The reviewed rule applies to `ecard2` group 1397 and `ecard3` group 1372.
It requires the exact set name, matching base card name, one product at
the printed number, an exact `/H32` denominator and a sole Holofoil lane.
Only the optional zero padding in the parenthesized repeat may differ.
The retained English TCGdex inventories each match all 32 bundled holo
names and numbers. The app already recognizes `H…/H32` as a separate
numbering scheme for these two sets.
[Reviewed rule](../../../publisher/pokemon-finish-conventions.json)
[TCGdex Aquapolis](https://api.tcgdex.net/v2/en/sets/ecard2)
[TCGdex Skyridge](https://api.tcgdex.net/v2/en/sets/ecard3)

The fresh replay matched 31 Aquapolis and 25 Skyridge holos. Eight other
products lacked a Holofoil lane. Aquapolis Scizor `H21` now has an exact
holo match and retains its separate reverse-finish exception. The older
capture also lacked a Holofoil lane for Skyridge Articuno `H03`.

### Shining Fates Shiny Vault group (2026-11-21)

The expansion and its Shiny Vault share set code `SHF`. The Vault has its own
English collector-number sequence, `SV001/SV122` through `SV122/SV122`, and
TCGplayer files it in group 2781, **Shining Fates: Shiny Vault**. The reviewed
link changes the group for `swsh4.5sv` alone. The printed number distinguishes
the Vault's Rowlet `SV001` from the main expansion's Rowlet `006`.
[Pokémon publisher checklist](https://assets.pokemon.com/assets/cms2/pdf/trading-card-game/checklist/swsh45_web_cardlist_en.pdf)
[TCGplayer Shiny Vault](https://www.tcgplayer.com/categories/trading-and-collectible-card-games/pokemon/price-guides/shining-fates-shiny-vault)
[Bulbapedia](https://bulbapedia.bulbagarden.net/wiki/Shining_Fates_(TCG))
[Cardmarket Vault Rowlet](https://www.cardmarket.com/en/Pokemon/Products/Singles/Shining-Fates/Rowlet-V2-SHFSV1)

The retained publisher PDF labels all 122 cards as Shiny Vault foil. Its
rendered page confirms the printed numbers, including Charizard VMAX
`SV107`. PSA and the PriceCharting grading index independently retain the
same collector-number scheme.
[PSA Charizard VMAX](https://www.psacard.com/cert/64758236/psa)
[PriceCharting PSA/CGC index](https://www.pricecharting.com/pop/set/pokemon-shining-fates)

The fresh TCGCSV capture has one exact product and one `Holofoil` lane for
every Vault number and title. The existing certifier found that all 122
projected `holo` slots agree with its independent source comparison. The
certificate records zero slot changes. The only closed exceptions were 122
unmatched Vault cards and 73 unmatched products from the old comparison to
the main set.
[Reviewed group link](../../../publisher/pokemon-finish-coverage-groups.json)
[Evidence report](captures/swsh4.5sv/2026-11-21/report.json)

### Q1 Finishes beyond the bundled slots (`checklistMissingFinish`)

- **What collectors expect.** Every card except Ultra Rares, Secret Rares and
  full arts has a Reverse Holofoil counterpart. This has held since Legendary
  Collection
  ([Bulbapedia: Holofoil](https://bulbapedia.bulbagarden.net/wiki/Holofoil)).
  Price guides list "Hitmontop [Reverse Holo] Lost Thunder 113" as its own
  printing
  ([PackMagik](https://www.packmagik.com/cards/1742367065209x369973251910796350-reverse-holo)).
  TCGplayer sells it as a Reverse Holofoil lane on the same product
  ([product 178926](https://www.tcgplayer.com/product/178926)).
- **Source data.** The bundled slots come from TCGdex. TCGdex still lists
  Hitmontop SM8 113 as normal only
  ([API](https://api.tcgdex.net/v2/en/cards/sm8-113)), so refreshing from
  TCGdex would not fix the slots.
- **Decision.** A certificate may add a finish the slots omit when either of
  these supports it:
  - market agreement with the retained audited evidence
    (`legacy-finish-evidence.json` or `finish-minimums.json`); or
  - the reviewed `reverse-holo-lane` convention: a Reverse Holofoil lane with
    a positive market price on the card's own set-group product.

  Every addition is recorded in `slotChanges.added`, and the app test checks
  it against the report's market lanes or cited resolution.
- **Excluded sets.** The reverse-lane convention skips sets where a Reverse
  lane does not name a single printing:
  - Expedition, whose holo and non-holo rares share reverses;
  - EX Hidden Legends and FireRed & LeafGreen (energy-pattern reverses);
  - EX Team Rocket Returns through Power Keepers (stamped; see Q3);
  - Ascended Heroes, Black Bolt, White Flare and SV Energy (patterned).

### Q2 Gold and Rainbow secret rares (`rainbow`/`gold` + `holo`)

- **What collectors expect.** One printing. TCGdex itself lists a single
  variant for Kyurem VMAX 197 (type holo, foil rainbow, TCGplayer product
  284152) ([API](https://api.tcgdex.net/v2/en/cards/swsh11-197)). PriceCharting
  has one page for the card
  ([PriceCharting](https://www.pricecharting.com/game/pokemon-SWSH-Lost-Origin/Kyurem-VMAX-197)).
  Retailers name the rarity, not a second finish
  ([CoolStuffInc](https://www.coolstuffinc.com/p/Pokemon/Kyurem+VMAX+%28Rainbow+Rare%29+-+197%2F196)).
- **Decision.** The certificate keeps the priced holo printing and records the
  `gold`/`rainbow` slot in `slotChanges.removed`. This matches the app's
  existing `rarityFinishAliasesHolo`. The set list mirrors
  `PokemonMasterSetDefinition.rarityFinishAliasSetIDs`, and
  `testTreatmentAliasConventionMatchesTheAppAliasSets` keeps them equal.
- **Exception.** 151 Mew 205 stays separate, because its gold slot also names
  the UPC metal card.

### Q3 Stamped parallels

Stamped printings are separate collectibles. TCGplayer and TCGdex list them
as their own products and variants. Three cases are decided:

- **EX-era set-logo reverses** (`ex-set-logo-reverse`). From EX Team Rocket
  Returns through EX Power Keepers, every reverse holo carries the expansion
  logo
  ([Bulbapedia](https://bulbapedia.bulbagarden.net/wiki/EX_Team_Rocket_Returns_(TCG))).
  TCGplayer sells it as the Reverse Holofoil lane
  ([Kingdra 86445](https://www.tcgplayer.com/product/86445)), and retailers
  title it "(Stamped)"
  ([example](https://tcgosaurus.tcgsync.com/products/kingdra-12-109-stamped-ex-team-rocket-returns)).
  That lane is evidence for the card's set-logo stamp finish, not for a second
  plain reverse. This matches the app's `isPackReversePattern`.
- **Modern set-name stamps** (`set-name-stamp`). TCGplayer titles them
  "<card> - <number> (<Set Name> Stamp)" or "(<Set Name> Stamped)" in
  Miscellaneous Cards & Products or the era's promo group
  ([Corviknight 274102](https://www.tcgplayer.com/product/274102),
  [Tyranitar Paldea Evolved Stamp](https://cardlist.io/cards/pokemon/pk-mcap/pk-mcap-tyranitar-paldea-evolved-stamp-135)).
  The stamp must name the card's own set.
- **Not yet decided.** The rest stay open as `parallelFinishNotListed`:
  - Player Rewards, League, Snowflake (holiday calendar), GameStop/EB Games,
    regional championships and Pokémon Day;
  - World Championship deck player stamps.

  For these, TCGplayer's naming varies by product or event, and there is no
  single verifiable title rule. The app keeps these finishes selectable and
  shows them as not yet confirmed.

### Q4 Prize Pack Cosmos

- **What collectors expect.** Every Prize Pack card carries the Play! Pokémon
  stamp. Later series print their foils as Cosmos Holofoil
  ([Series One](https://bulbapedia.bulbagarden.net/wiki/Play!_Pok%C3%A9mon_Prize_Pack_Series_1_(TCG)),
  [Series Seven](https://bulbapedia.bulbagarden.net/wiki/Play!_Pok%C3%A9mon_Prize_Pack_Series_Seven_(TCG))).
  Sellers grade and list them as stamped promos.
- **Decision.** A Prize Pack Cosmos is a separate stamped printing, not
  evidence of plain Cosmos. The `cosmos-holo-exclusives` convention excludes
  Prize Pack, League and Trick or Trade groups. It accepts TCGplayer's three
  spellings ("Cosmos Holo", "Cosmos Holofoil", "Cosmos Foil") in Deck
  Exclusives, Blister Exclusives and Miscellaneous.

### Q5 Sets without a market group

- **Linked.** `bog`: TCGplayer's "Best of Promos" holds the nine 2002 Best of
  Game promos, numbered N/009. Its Winner-stamped copies are separate
  printings and stay open.
- **Left open, with reasons in the links file:**
  - `exu`: the Unown Collection sits inside the EX Unseen Forces group, shared
    with ex10. Its products are titled "Unown (A)" and numbered A/28.
  - `fut2020`: the five Futsal promos sit inside Miscellaneous Cards &
    Products.
  - `xya`: the Yellow A alternates are split across Alternate Art Promos and
    their own set groups.

  Linking any of these needs a group-subset capture format, which the
  single-set certifier does not have yet.

### Historical Normal placeholder (largest remaining reason after Q1)

- **The problem.** `legacy-finish-evidence.json` marks every card in 30 BW, XY
  and SM sets with a Normal placeholder for review. TCGdex lists Ultra Rares
  such as Venusaur & Snivy GX as normal only
  ([API](https://api.tcgdex.net/v2/en/cards/sm12-1)).
- **What collectors expect.** A holo rare is not also sold non-holo.
- **Decision** (`historical-normal-placeholder`). When all three hold, the
  certificate records a Normal review decision of `exclude`:
  - no audited minimum asserts Normal;
  - the card's own TCGplayer products sell no Normal lane;
  - the rest agrees.

  The app already withholds this placeholder
  (`PokemonFinishMinimumCatalog.projectingLegacy`). Cards whose audited minimum
  lists Normal stay open for a person.

### Holo Normal placeholder (`holo-normal-placeholder`, 2026-12-11)

- **The problem.** In seven sets TCGdex gives nearly every card a single
  Normal slot, holo cards included: Noble Victories (`bw3`), Dark Explorers
  (`bw5`), Plasma Blast (`bw10`), Team Up (`sm9`), Unbroken Bonds (`sm10`),
  Unified Minds (`sm11`) and the Hidden Fates Shiny Vault (`sma`). For
  example, TCGdex lists Rowlet & Alolan Exeggutor GX as normal only
  ([API](https://api.tcgdex.net/v2/en/cards/sm11-1)). So does Shiny Vault
  SV1 ([API](https://api.tcgdex.net/v2/en/cards/sma-SV1)). Unlike the historical
  placeholder above, `legacy-finish-evidence.json` holds nothing for these
  sets, so their holo cards were `finishConflict` rows (required Normal, market
  Holofoil).
- **What collectors expect.** Holo Rare, GX, Prism, secret and Shiny Vault
  cards are printed holofoil only. Their non-holo counterpart is the reverse,
  not a Normal print ([Holofoil](https://bulbapedia.bulbagarden.net/wiki/Holofoil)).
  TCGplayer sells Rowlet & Alolan Exeggutor GX with a Holofoil lane only
  ([product](https://www.tcgplayer.com/product/194915)).
- **Decision.** The placeholder is read as the holo printing only when all
  of these hold:
  - the set is pinned;
  - the card's only checklist slot is Normal;
  - no audited minimum, historical evidence or signed finish asserts anything;
  - every one of the card's own set-group products sells a Holofoil lane and
    no Normal lane.

  A theme-deck or other real non-holo print would show as a Normal lane and
  keeps the row open. The rule never implies a reverse: a Reverse Holofoil
  lane still needs the sold lane of `reverse-holo-lane`. HeartGold &
  SoulSilver is left out: its checklist lists real finishes for most cards, so
  a lone Normal there may be a real non-holo print.
- **Added 2026-12-12: `sm3.5`, `sm6`, `sm7.5`.** These checklists also list
  real finishes for most cards and were first left out. The checklist puts a
  lone Normal on only 27 of their cards with Holofoil-only products. All 27 are
  gold or rainbow secret rares (TCGplayer rarity `Secret Rare`, for example
  `Palkia GX (Secret)`), which are printed holo only. The per-card checks keep
  any real non-holo print open.
- **Result** (fresh capture of 2026-12-11). 3,856 → 3,486 open rows; 370 closed
  and none opened, all of them placeholder `finishConflict` rows in the seven
  pinned sets. Unified Minds (`sm11`) is certified, 258 cards: 62 holo only,
  21 holo and reverse, 175 normal and reverse. Five more sets (`sm9`, `sm10`,
  `sma`, `bw3`, `bw5`) are each held only by one to four title mismatches
  (`unmatchedMarket` pairs). TCGplayer writes `Prism Star` where the checklist
  has `◇`, and adds `(Supporter)`, `(Gold)` and `(SV66)` qualifiers. It also
  lists `Fairy Charm L`. Plasma Blast (`bw10`) still has 22 such pairs. The
  next section closes them.

### Market title labels (`market-title-labels`, 2026-12-12)

- **The problem.** TCGplayer adds identity labels that the checklist does not
  carry. The product then matches no checklist card, and the card matches no
  product (`unmatchedMarket` plus `unmatchedMarketProduct`). Each label is
  confined to a few sets:
  - `(Team Plasma)` on Team Plasma cards in Plasma Storm, Plasma Freeze,
    Plasma Blast and Legendary Treasures (`bw8`–`bw11`), for example
    [Volcarona](https://www.tcgplayer.com/product/90405);
  - `(Supporter)` on N in Noble Victories, Dark Explorers and Fates Collide
    (`bw3`, `bw5`, `xy10`) ([product](https://www.tcgplayer.com/product/87675));
  - `(Gold)` on Dark Explorers' gold secret Pokémon Catcher 111/108
    ([product](https://www.tcgplayer.com/product/88212));
  - `Prism Star` spelled out where the checklist prints `◇`, in Ultra Prism
    through Team Up (`sm5`–`sm9`) ([Shaymin](https://www.tcgplayer.com/product/183781));
  - type initials for Unit Energy (`GRW`, `LPM`, `sm5`) and Fairy Charm
    (`G`, `P`, `F`, `O`, `sm8`; `L`, `sm10`)
    ([Unit Energy GRW](https://www.tcgplayer.com/product/157753),
    [Fairy Charm L](https://www.tcgplayer.com/product/189273)).
- **What collectors expect.** Each label names the same printed card, not
  another printing. The Team Plasma banner and the Prism Star symbol are part
  of the printed card ([Team Plasma](https://bulbapedia.bulbagarden.net/wiki/Team_Plasma_(TCG)),
  [Prism Star](https://bulbapedia.bulbagarden.net/wiki/Prism_Star_(TCG))).
  The type label and the initials restate the card's own name.
- **Decision.** For each set the rule pins the TCGplayer group ID and name, and
  lists the labels it may drop and the exact titles it may replace. A label is
  dropped only when:
  - the product is the only product at the card's collector number;
  - the base title, number and denominator then agree;
  - and every finish and stamp check still applies.

  A label outside the list, such as `(Promo)`, keeps the ordinary title check.
  So does a labelled product that shares its number with another product.
  Reports bind the scope into their evidence hash, and `report`,
  `report-all` and `certify` refuse a renamed group.
- **Shiny Vault numbers.** `Lycanroc GX (SV66)` repeats the card's own number,
  like the existing `(99 Full Art)` labels. The number-label check now also
  accepts an `SV` prefix, and the number must still equal the card's.
- **Result** (same 2026-12-11 capture). 3,486 → 3,205 open rows; 281 closed and
  none opened. The 49 `normalNeedsReview` rows among them closed because the
  existing historical Normal placeholder rule now has the matched Holofoil
  product it requires. Eleven sets are certified (34 in all, 1,694 new cards):
  `bw3`, `bw5`, `bw8`, `bw9`, `bw10`, `sm5`, `sm7`, `sm8`, `sm9`, `sm10` and
  `sma`. `bw11`, `sm6`, `sm7.5` and `xy10` closed their title rows but stay
  open on Normal review and finish conflicts.
- **Second pass** (2026-12-12, same capture). The same rule now covers 40
  more sets. Each set lists only the labels seen in its own unmatched pairs:
  - `(Prime)` and LEGEND `(Top)`/`(Bottom)` in HeartGold & SoulSilver through
    Triumphant;
  - `(Shiny)` in Stormfront, Platinum through Arceus and Call of Legends;
  - `(Special)` on the special Darkness and Metal Energy of EX, HGSS and
    Platinum sets;
  - `Star` for the printed `☆` in the EX sets;
  - `LV.X` after the name in Diamond & Pearl through Platinum;
  - Deoxys and Shaymin formes;
  - `(Alpha)`/`(Omega)` Ancient Traits in Primal Clash;
  - `(Alternate Art Secret)` in Battle Styles through Fusion Strike;
  - `(Texture Full Art)` on Crown Zenith's Energy;
  - exact aliases for Blend, Unit and special Energy initials
    ([Blend Energy GFPD](https://www.tcgplayer.com/product/83916)), Team Flare
    Gear, Skyridge's spelled-out Greek letters, `Delta Rainbow Energy`, and
    TCGplayer's `Drowsee` and `Imposter Professor Oak`.

  Matching is case-insensitive for parenthetical labels; `Star` maps only when
  the card prints `☆`; `LV.X` drops only when the checklist name lacks it. Two
  outside additions: the bracketed trainer names now include Cyrus and Professor
  Willow, and number labels also accept `AR` (Arceus `AR1`–`AR9`). Sources:
  [Prime](https://bulbapedia.bulbagarden.net/wiki/Pok%C3%A9mon_Prime_(TCG)),
  [LV.X](https://bulbapedia.bulbagarden.net/wiki/Pok%C3%A9mon_LV.X_(TCG)),
  [Pokémon Star](https://bulbapedia.bulbagarden.net/wiki/Pok%C3%A9mon_Star_(TCG)),
  [LEGEND](https://bulbapedia.bulbagarden.net/wiki/Pok%C3%A9mon_LEGEND_(TCG)),
  [Crown Zenith Metal Energy](https://www.tcgplayer.com/product/478104).
- **Second pass result.** 3,205 → 2,809 open rows; 430 closed and 34 opened.
  Every opened row is a card that was already open as unmatched and now meets
  its real finish or stamp gap. Examples are player-name World Championship
  stamps, Prime cards the checklist also lists as Normal, and Stormfront Shiny
  cards that TCGplayer sells only as Reverse Holofoil. They stay open. Dragons
  Exalted (`bw6`, 128 cards) and Crown Zenith (`swsh12.5`, 160 cards) are
  certified, 36 sets in all.

### Audited Normal placeholder (`audited-normal-placeholder`, 2026-12-12)

- **The problem.** In Dragon Vault (`dv1`), Double Crisis (`dc1`), Rumble
  (`ru1`) and Evolutions (`xy12`), TCGdex gives some holo cards a Normal slot.
  The audited finish minimums (`finish-minimums.json`) already mark that
  Normal for review, with a minimum of holo or holo and reverse. The
  historical placeholder rule does not apply, because the flag comes from the
  audit rather than `legacy-finish-evidence.json`. These 70 cards were the only
  rows holding the four sets.
- **What collectors expect.** Dragon Vault is an all-holo set
  ([Dragon Vault](https://bulbapedia.bulbagarden.net/wiki/Dragon_Vault_(TCG))).
  The other cards involved are holo rares, EX and BREAK cards, which are not
  also printed non-holo. Most Double Crisis and Rumble cards are Normal and are
  not touched: their Normal is sold and unflagged.
- **Decision.** Normal is excluded, with a recorded review decision of
  `exclude`, only when all of these hold:
  - the set is pinned;
  - the audit flags Normal and its minimum lists no Normal;
  - no historical or signed source asserts Normal;
  - the card has matched products, and none of them sells a Normal lane.

  Every remaining finish must still equal the market lanes. Certification
  retires the cards' audited minimum rows, as it already does for every
  certified set.
- **Result** (same 2026-12-11 capture). 2,809 → 2,739 open rows; 70 closed and
  none opened. Double Crisis (34 cards), Dragon Vault (21), Rumble (16) and
  Evolutions (113) are certified; 40 sets in all.
- **Added 2026-12-12: `sm3.5`, `sm6`, `sm7.5`.** Their remaining 87 Normal
  review rows had the same shape: the audit lists a holo minimum and flags
  Normal, and the market sells only holo (and reverse). With these sets in both
  placeholder rules, plus a `(Secret Shining)` title label for Shining Legends
  Mewtwo GX 78, 116 rows closed and none opened (2,739 → 2,623). Shining Legends
  (78 cards), Forbidden Light (146) and Dragon Majesty (78) are certified; 43
  sets in all.

### Radiant Collection subset groups (`subsetGroups`, 2026-12-12)

- **The problem.** Legendary Treasures (`bw11`) and Generations (`g1`) include
  a Radiant Collection numbered `RC1`–`RC25` and `RC1`–`RC32`. TCGdex keeps those
  cards in the main set. TCGplayer sells them in separate groups:
  `Legendary Treasures: Radiant Collection` (1465) and
  `Generations: Radiant Collection` (1729). A certificate compared one group, so
  every RC card had no product.
- **Decision.** `publisher/pokemon-finish-coverage-groups.json` gains reviewed
  `subsetGroups`. Each pins the subset group's exact name and the collector
  number prefix it may supply (`RC`). The rules:
  - only products whose number has that prefix are added;
  - any other product in the subset group is ignored;
  - a number sold in both groups stops the set.

  The report keeps the subset group's products and prices as captured bytes
  next to the main group's. It records the subset groups, and certification
  refuses evidence whose subset groups differ from the reviewed file. The
  certificate records `tcgplayerSubsetGroups`; the app ignores that field.
- **Result** (same 2026-12-11 capture). 2,623 → 2,566 open rows; 57 closed and
  none opened. Legendary Treasures is certified (140 cards); 44 sets in all.
  Generations still has three honest blockers: `28a` and `73a` (no product) and
  a stamped Geodude 43 that the checklist lacks.

### Holo-only evidence (`holo-only-evidence`, 2026-12-12)

- **The problem.** The three Normal placeholder rules (historical, audited and
  holo) removed a card's Normal slot when its TCGplayer products sold no Normal
  lane. A marketplace that does not list a printing is not evidence that the
  printing does not exist. Theme decks, prerelease kits and Deck Exclusives
  carry non-holo copies of many holo rares; for example Emboar (`bw1-19`) has a
  non-holo deck printing sold as `Emboar - 19/114` in Deck Exclusives (1840).
  An audit of all 1,298 Normal exclusions found 85 with such a Deck Exclusives
  match, all of them Holo Rare.
- **Decision.** No placeholder rule removes Normal without positive holo-only
  evidence (`holoOnlyEvidence` in `publisher/pokemon-finish-conventions.json`):
  - every matched product, in the main group and any reviewed subset group,
    carries a reviewed holo-only TCGplayer rarity: Secret Rare, Ultra Rare,
    Rainbow Rare, Shiny Holo Rare, Prism Rare or Rare BREAK. Holo Rare never
    qualifies, and Rare ACE is excluded because ACE SPEC trainers are printed
    non-holo;
  - Deck Exclusives (1840) lists no product at the same number and name,
    unless its title marks it holo (and not non-holo). Side-group printed
    totals are unreliable, so a listing blocks the proof whatever its total.

  The resolution records `holo-only-evidence` among its conventions, and
  certification re-derives every mechanical resolution from the retained
  capture, so a certificate can only cite evidence it carries.
- **Printed totals.** Product matching requires a set's own printed total
  only inside its main group. Side groups (1539, 1840, 2175, 2282, 2374, 22880)
  list wrong or varying totals and are exempt; a reviewed subset group prints
  its own total.
- **Result** (same 2026-12-11 capture). Revalidating every certificate against
  the stricter rules found 29 drifted sets. Their certificates were withdrawn;
  15 sets remain certified, and `sma` and `swsh12.5` re-certified on new
  captures. All eight cards in the owner's review (`xy12-15`, `-25`, `-36`, `-38`,
  `-45`, `-53`, `-62`, `sm6-36`) are open again for a person.

### Reviewed holo-only (`reviewed-holo-only`, 2026-12-12)

- **The problem.** After the deck-exclusive Normal batch, 94 holo rares in the
  nine sets dropped from revision 2 still had a flagged historical Normal. No
  source showed a non-holo print, but "Holo Rare" is not a holo-only rarity,
  and a missing listing is never evidence on its own.
- **Decision.** A reviewed card is holo-only when three independent signals
  agree for its set:
  - Bulbapedia's variant list names no non-holo print;
  - every theme deck, Battle Arena Deck and prerelease kit list, read card by
    card, leaves it out;
  - TCGplayer's Deck Exclusives group, where the set's known non-holo deck
    prints all appear, lists no non-holo copy at the same number and name.
    Certification re-checks this signal against the retained capture.

  Each card is matched by number and name (Beartic in Power Play is bw2-31,
  not 30; Gothitelle in Toxic Tricks is bw2-48, not 47). Its own products must
  sell no Normal lane, and no audited, legacy or signed minimum may name Normal.
- **Scope.** Accepted only where all three signals were checked to high
  confidence: Boundaries Crossed (bw7, 15), BREAKthrough (xy8, 10), Steam Siege
  (xy11, 7) and Shining Legends (sm115, 6). bw1, bw2 and bw4 (25,
  high-medium), sm12 (19) and sm2 (12) are held: their deck lists were not
  itemized or did not load.
- **Result** (same capture). 38 rows close and none open. BREAKthrough,
  Steam Siege and Shining Legends certify; Boundaries Crossed waits only on its
  four ACE SPECs (137 to 140).
- **ACE SPECs** (accepted 2026-12-12, medium-high). The eight ACE SPECs of
  Boundaries Crossed (137 to 140) and Plasma Blast (92 to 95) join the list.
  Bulbapedia treats the foil as part of the ACE SPEC card design (border, name
  strip, rule box and art background) and says ACE SPECs never received
  alternate printings with different rarities. No set table or deck list has
  a variant. TCGplayer rates each "Rare Ace", with only a Holofoil lane, and
  Deck Exclusives has no copy. Where the checklist's only slot is Normal (the
  Plasma Blast four), the reviewed card reads that slot as the holo. The same
  guards apply: number and name, no Normal lane, and no Deck Exclusives
  non-holo copy. Boundaries Crossed certifies.
- **Second batch** (approved by Sean 2026-12-13; research records
  `final-p2-p6`, `p3-*`, `p4-*`, `finish-f3` and `finish-f5`). 419 more cards
  from the three-signal review join the list. That includes the 73 kept
  Normals of bw3, bw5, bw10, sm9, sm10 and sm11 and the held bw1, bw2, bw4,
  sm12 and sm2 cards. With the 118 new deck Normals below, 24 more sets
  certify on the same capture: bw1 to bw6, bw8 to bw10, dc1, dv1, me02, sm2,
  sm5 to sm12, sm7.5, swsh11 and xy12.
- **Other-set look-alikes.** A Deck Exclusives product at the same number and
  name still blocks the proof, unless the card's entry names that exact
  product in `otherSetLookAlikes`, with the number research recorded, and its
  `printedTotal`. The product is skipped only while the capture shows that
  same number and the number's printed total is another set's. Six cards use
  this: sm9-91 (BREAKthrough Zoroark), bw1-6, bw4-14 (two products), sm12-139,
  bw6-40 (Steam Siege Ampharos) and sm7-3 (Furious Fists Victreebel).
- **Unflagged checklist Normal.** Being reviewed holo-only never removes a
  Normal the checklist lists without a review flag. An entry may opt in with
  `removesChecklistNormal` and an `evidence` sentence naming a direct source.
  Even then, the usual guards hold: no minimum, legacy minimum or signed
  finish names Normal; the card's own products exist, sell holo and sell no
  Normal lane; and Deck Exclusives has no non-holo copy. The certificate
  records the removal in `slotChanges`. Twelve cards use it:
  - the six Primes and three LEGEND halves in HeartGold & SoulSilver to
    Call of Legends, whose holo borders, or whole holo card, are part of the
    card design;
  - Milotic ex5-12;
  - Lugia ex sv08.5-082;
  - Hisuian Zoroark swsh11-076.
- **Still open.** These 18 accepted holo-only cards stay open: det1 1, 3, 4,
  7, 8, 14, 15 and 16; xy1-17; xy2-13, 69, 107 and 108; xy4-97 and 98; xy5-149
  and 151; and xy6-46. So do two deck Normals, xy6-52 and xy6-72. None of
  their own TCGplayer products are matched yet (for example "M Charizard EX"),
  so there is no market evidence to check. They close once product matching
  lands.

- Radiant Collection (2026-12-13, Sean's answer at 23:39Z): all 19 flagged
  Legendary Treasures RC cards (bw11 RC1–RC10 and RC12–RC20) and 12 Generations
  RC Uncommons (g1 RC5, RC8, RC10, RC13, RC15, RC16, RC18–RC20, RC22, RC24 and
  RC27) are holo-only. Pokémon's Legendary Treasures announcement and Bulbapedia
  describe a special overcoat and foil patterns. In Generations the split is by
  card, not by set: the RC Commons are non-foil (Elite Fourum) and keep their
  Normal, and the Uncommons are foil. RC cards come only in boosters, and Deck
  Exclusives lists none. Rarity is unchanged, and no global rarity rule changes.
  Research: [research-p4-radiant-collection-20261213.json](research-p4-radiant-collection-20261213.json).

### Reviewed product match (`reviewed-product-match`, 2026-12-13)

- **The problem.** Some TCGplayer titles defeat the name matcher even though
  the product is plainly the card: "Basic Grass Energy - 001" for Grass
  Energy, "Mew Star" for Mew ★, a Delta Species Ditto titled with its
  disguise, or a printed number inside the title.
- **Decision** (approved by Sean 2026-12-13; research U1, U2, U3/F4 and F3).
  A reviewed entry binds one product ID to the card at the same printed
  number in the set's own group. It binds only while the captured title,
  number and exact lane set equal what the reviewer saw. Every lane must be
  Normal, Holofoil or Reverse Holofoil, so a parallel can never stand in for
  a standard finish.
- **Left out:**
  - 19 products with no price rows in the capture (no lane evidence; see
    decision C7);
  - the eight Mega Evolution energies 009 to 016, which the checklist does
    not list;
  - the eight SVE energies 009 to 016, whose Holofoil lane is the Prismatic
    Evolutions print, plus sve-006;
  - the 28 Unseen Forces Unown, which wait on the shared `exu` group decision.
- **Result** (same capture). 76 products bind and 152 rows close. 25 cards
  that were unmatched now show their real gap, mostly a stamped or parallel
  finish with no product. Detective Pikachu (det1) and Primal Clash (xy5)
  certify.

### Reviewed checklist removal and market-lane mislabel (2026-12-13)

These two rules are both opt-in per card and both cite their evidence.

- **Checklist removal** (`reviewed-checklist-removal`). This removes one
  listed finish that was never printed in English:
  - 20 snowflake stamps on HeartGold & SoulSilver and Unleashed cards, which
    exist only in the German Surprise Calendar;
  - 10 cracked-ice parallels on the Rising Rivals RT and Hidden Legends ex
    cards, where the parallel is the card's one foil listed twice.

  A removal applies only while no market lane sells the finish and no
  audited, legacy or signed minimum names it.
- **Market-lane mislabel** (`reviewed-market-lane-mislabel`, decision C8).
  This ignores the Normal lane on the named products of 56 EX-era holo cards
  (EX FireRed & LeafGreen to EX Emerald). TCGplayer prices the same card
  under both lanes (Clefable ex 84350: Normal about $100, Holofoil about
  $96). Bulbapedia shows a holographic print only, and all eight theme decks
  of these sets were read; the era's one non-holo deck print, Wildfire
  Manectric, is its own Deck Exclusives product. The lane is ignored only
  while the checklist and every minimum leave Normal out and no other
  product sells it.
- **Held** (from research F6): 12 basic energies and 2 reverse-lane energies.
- **Result** (same capture). 85 rows close. hgss1-76 now shows its real gap,
  a standard finish with no product.

### Stamp-pass bindings for standard finishes (decision 1, 2026-12-13)

- **The gap.** The stamp replay binds a theme-deck Normal (rule R7, with a
  named deck source) and the Yellow A alternates (Alternate Art Promos), but
  certification read bindings only for stamped and parallel finishes.
- **The change.** A closed binding now proves a standard finish the card's
  own group does not sell:
  - a Normal: R7 deck sources, checked like a reviewed Normal printing;
  - a holo or reverse: Yellow A alternates.

  The binding's lane must be that finish's own lane, and the retained capture
  must still sell it under the reviewed title.
- **Owner decisions 2 to 9** are recorded in
  `pokemon-stamp-decisions-20261213-reconciliation.json` on the stamp branch.
  They are the set-logo rule, the Holiday Calendar and Pokémon Day labels,
  the ex4-24 prerelease, the dp4-6 deck source and the publisher moves.
- **Result.** 37 rows close and nothing reopens. Chaos Rising (me04),
  Pitch Black (me05) and Arceus (pl4) certify (51).

### Holo Rare parallel (`holo-rare-parallel`, 2026-12-12)

- **The problem.** In Dark Explorers, Dragons Exalted, Plasma Blast, Team Up,
  Unbroken Bonds and Unified Minds (bw3, bw5, bw10, sm9, sm10, sm11), TCGdex
  lists many Holo Rares with only a Normal slot. Each set's own TCGplayer group
  sells them as Holofoil and Reverse Holofoil (`finishConflict`).
- **Decision.** Holo is added when the checklist's only slot is Normal and
  every one of the card's own-group products carries the TCGplayer rarity
  "Holo Rare" and sells a Holofoil lane. Reverse is added only by the
  `reverse-holo-lane` convention's sold lane. Normal is kept: a Holo Rare may
  also have a non-holo theme deck print, and "Holo Rare" is not a holo-only
  rarity in `holo-only-evidence`. Normal goes to the deck-list research.
- **Check.** The rule's cards in sm9, sm10 and sm11 match the research list
  exactly (19, 22 and 21; Bulbapedia set lists, TCG Collector for sm11 111-140).
- **Result** (same capture). 94 rows change from `finishConflict` to
  `standardFinishNotListed`, leaving only Normal; none close or open. The four
  bw10 ACE SPECs (92 to 95, rarity "Rare Ace") stay `finishConflict`.

### Deck-exclusive Normal (`deck-exclusive-normal`, 2026-12-12)

- **The problem.** 124 of the cards that took nine sets (bw1, bw2, bw4, bw7,
  sm115, sm12, sm2, xy11, xy8) out of certification have a historical Normal
  slot flagged for review. The set's own TCGplayer group sells only Holofoil
  and Reverse Holofoil for them, but some had a non-holo print in a theme deck,
  prerelease kit or Battle Arena Deck.
- **Decision.** A flagged Normal is kept (`normalReview: include`) when a
  reviewed product in `reviewedNormalPrintings` sells it. The product must be
  in the retained capture with the same exact title and a Normal lane. At
  review, each title must carry the card's own set's printed total and sell
  only a Normal lane; look-alikes from other sets are rejected (bw1-6, bw4-14
  and sm12-139 were rejected in the first batch).
- **Kept Normals** (2026-12-12). The same reviewed products also prove a
  Normal that was kept but is not flagged: Holo Rares where `holo-rare-parallel`
  added holo and Normal stayed. 21 such deck prints were approved in bw3, bw5,
  bw10, sm9, sm10 and sm11, each with its deck named. Name traps: Volcanion
  must match /214; the deck Magnezone is Forbidden Light's, not sm11-60; the
  deck Zeraora is sm10-60, not sm9-52. The 73 proposed holo-only cards in
  those sets are held.
- **Absence is not evidence.** The other direction never follows: a card with
  no Deck Exclusives listing is not holo-only for that reason. Excluding a
  flagged Normal needs a source showing the set's deck and kit product lists
  are complete (`holo-only-evidence`).
- **Result** (same capture). The first research batch closes 26 cards and opens
  none (2,678 → 2,652). 98 cards remain in the nine sets: 94 holo rares and the
  four Boundaries Crossed ACE SPECs. They need the full deck and kit lists.

### Stamp and side-print bindings (`stamp-side-print-binding`, 2026-12-12)

- **The problem.** Most of the remaining `parallelFinishNotListed` rows are
  stamped or side-print finishes: World Championship decks, League,
  Championship and prerelease stamps, store exclusives, Cosmos and Cracked Ice.
  TCGplayer sells them in side groups (1423, 1421, 1453, 1539, 1840, 2155,
  2175, 2282, 2374, 22880), not in the set's own group. The stamp and
  side-print replay (`scripts/reconcile_pokemon_stamp_side_prints.py`, branch
  `reconcile/pokemon-stamp-pass-20261212`) binds each such slot to exactly one
  product and lane, or leaves it open.
- **Decision.** Certification accepts a closed replay binding as market
  evidence for that stamped finish (`publisher/pokemon-stamp-bindings.json`,
  generated from the replay report and pinned to its hash). Three conditions:
  - the binding's product is in the retained capture with the same exact
    title, and sells the bound lane;
  - the finish is not a standard finish (normal, holo or reverse), so a
    deck-exclusive Normal binding never certifies without its own evidence;
  - the binding names this card and this finish. A slot that the replay
    corrected or split (for example Abomasnow `swsh6-10` snowflake to cosmos)
    keys to a finish the checklist does not yet have, and stays open until the
    publisher checklist update.

  The resolution records `stamp-side-print-binding`, and certification
  re-derives it from the retained capture like every other mechanical
  resolution.
- **Result** (same 2026-12-11 capture, replay at `b4240e02`). 453 rows closed
  and none opened (3,130 → 2,677). Base Set 2 (`base4`) and Battle Styles
  (`swsh5`) are certified; 17 sets in all. Ten more sets have one to three rows
  left: `sv10.5w`, `swsh11`, `swsh8`, `ex2`, `sv04.5`, `swsh12`, `swsh6`, `swsh7`,
  `dp2` and `pl4`.

### Reviewed unnumbered Energy (`reviewedUnnumberedEnergy`)

- **The problem.** Sets such as Sword & Shield (`swsh1`), Sun & Moon (`sm1`)
  and Team Up (`sm9`) include basic Energy that has no collector number.
  Those cards already live in `reviewed-unnumbered-energy.json` as their own
  printings, keyed by TCGplayer product. Their presence blocked the whole
  set's numbered certificate.
- **What collectors expect.** Basic Energy is a separate, unnumbered product
  line, filed by TCGplayer as its own product per type and finish. It is not
  part of the set's numbered checklist.
- **Decision.** The numbered certificate covers only the checklist cards.
  Reviewed unnumbered Energy keeps its reviewed finishes and still shows
  "Finishes not yet confirmed". It no longer blocks the set.
  `certify()` refuses a certificate that would include a reviewed Energy card.
- **Result.** `swsh1` was certified (216 cards). `sm1` and `sm9` remain open
  for card-level reasons.

### EX Energy-pattern reverse holo (`ex-energy-reverse`)

- **The problem.** For EX Hidden Legends (`ex5`) and EX FireRed & LeafGreen
  (`ex6`), the checklist lists both a plain reverse and an Energy-pattern
  reverse. TCGplayer sells one Reverse Holofoil lane per card.
- **What collectors expect.** One reverse holo per card, and it carries the
  energy-symbol pattern. Sources: Bulbapedia's
  [Holofoil](https://m.bulbapedia.bulbagarden.net/wiki/Holofoil) page, and
  retailers listing one "Reverse Holo" per card (for example
  [ex6-90](https://facetofacegames.com/products/energy-switch-90112-uncommon-ex6-90-reverse-holo)).
- **Decision.** The Reverse Holofoil lane is evidence for the Energy pattern,
  and the plain reverse slot is the same printing. This matches the app's
  `isPackReversePattern`.
- **Result.** About 70 items closed. Neither set is certified yet: both still
  have World Championship deck stamps, Cracked Ice and extra Normal lanes.

## 8. Celebrations Classic Collection number remap (`celebrations-classic-collection`)

- **Convention ID.** `celebrations-classic-collection` in `numberRemaps`.
- **Observation.** The checklist uses CC numbers (CC001-CC025) while TCGplayer
  group 2931 lists each Classic Collection card under its original expansion
  number (for example Blastoise as 2/102, Charizard as 4/102). All 25 products
  have exactly one Holofoil lane, matching the checklist's holo requirement.
- **Sources.** [TCGCSV group 2931 products](https://tcgcsv.com/tcgplayer/3/2931/products),
  [TCGCSV group 2931 prices](https://tcgcsv.com/tcgplayer/3/2931/prices),
  [Bulbapedia Celebrations](https://bulbapedia.bulbagarden.net/wiki/Celebrations_(TCG)#Classic_Collection).
- **Decision.** A reviewed mapping from each CC number to the original number
  and TCGplayer product ID resolves the mismatch. The mapping is verified
  against the TCGCSV product data: each product ID exists at the stated number
  with a single Holofoil lane. Market product rows from the same group are
  excluded because the remap accounts for them.
- **Result.** 47 items closed (25 CC cards + 22 market products), cel25cc
  certified.

## 9. xy8-146a Professor's Letter alternate art promo (`xy8-146a-alternate-art-promos`)

- **Convention ID.** `xy8-146a-alternate-art-promos` in `numberRemaps`.
- **Observation.** Professor's Letter 146a is an alternate-art print from the
  Premium Trainer's XY Collection. TCGplayer lists it as product 177166 in the
  Alternate Art Promos group (1938) rather than BREAKthrough's own group (1661).
  The product has Normal ($10.12) and Holofoil ($20.15) lanes, matching the
  card's required finishes exactly.
- **Sources.** [TCGCSV group 1938 products](https://tcgcsv.com/tcgplayer/3/1938/products),
  [TCGCSV group 1938 prices](https://tcgcsv.com/tcgplayer/3/1938/prices).
- **Decision.** A narrow number remap maps xy8-146a to product 177166 in the
  Alternate Art Promos group.
- **Result.** 1 item closed, xy8 certified.

## Sources not reachable

Bulbapedia returns HTTP 403 to automated fetches. Its statements above come
from search-index excerpts of the cited pages, not from a direct page read.
PSA and CGC population pages and Cardmarket were searched. They gave no
statement more specific than the sources above, so they are not cited.
