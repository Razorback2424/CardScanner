# Catalog research brief: all five games

Written 2026-12-12 by the local agent. It gives the research agent everything
it needs to keep working without the local checkouts, covering Pokémon,
Yu-Gi-Oh!, Magic, Lorcana and One Piece. When the local agent is back, it
applies only records in the format in section 2 that Sean has approved.

**Attached row lists** (one CSV per game, with every open row):
- **Pokémon:** `pokemon-open-rows-20261212.csv`, 2,577 rows from the
  certification ledger. Columns: set, card, name, reason, kind, missing,
  extraInMarket, ownGroup, ownGroupProducts, whatClearsIt. Rows with
  `kind = structural` are local work, so skip them.
- **Yu-Gi-Oh!:** `yugioh-open-rows-estimate-20261121.csv`, 3,590 rows. This
  is an estimate: the rows still open after all four 2026-11-21 passes. A
  combined replay hasn't been run.
- **Magic:** `magic-open-rows-20261203.csv`, 8,556 rows. The `status` column
  says which rows research can help with.
- **Lorcana:** `lorcana-open-rows-20261118.csv`, 26 rows.
- **One Piece:** 2 rows, both listed below (no file).

## 1. Rules for every game

### Roles and approval
- **Research agent:** finds evidence and proposes. It never applies anything.
- **Sean:** approves or holds. Only a message that says "Sean approved …" is
  an approval. "I suggest approving" is a proposal.
- **Local agent:** checks each approved record against that game's retained
  capture, applies it, replays, revalidates, tests, records, commits and
  pushes. It never signs, publishes or merges.
- **Keep the recommendation and the apply prompt separate.** Write the prompt
  only after Sean's yes.

### Evidence rules (never loosened)
1. **A missing listing is not evidence.** A marketplace not listing a printing
   never proves it doesn't exist. Removing a printing or finish needs a source
   that names it directly (a set list, a card page, a grading label, a
   publisher checklist), or a product list shown to be complete.
2. **Variants are different products.** Stamped and unstamped, foil and
   nonfoil, etched, serialized, oversized, and each separate artwork are each
   their own printing. Evidence for one never proves another.
3. **Match on the printed identifier:** the card number and printed total, or
   the set code; name alone is never enough. Rule out look-alikes and name
   them.
4. **Product ids must be in that game's capture** (table below). If evidence
   lives in a newer build or a group that wasn't captured, mark it
   `needsCapture:<group or product>`. The local agent recaptures and
   revalidates the whole game before applying.
5. **English prints only.**
6. **Accuracy beats coverage.** When unsure, hold. The collector principle:
   follow collector consensus. Where collectors disagree, choose what gives
   users flexibility, never at the cost of trust, speed or accuracy.

### Captures the local agent checks against
| Game | Capture |
| --- | --- |
| Pokémon | `79dba24dddd03ea39918`, TCGCSV build 2026-12-11T20:06:12Z |
| Yu-Gi-Oh! | Retained 2026-11-19 to 2026-11-21 capture (YGOPRODeck, TCGCSV category 2, Konami checklists in `konami/`). Anything newer: `needsCapture` |
| Magic | Scryfall `default-cards` updated 2026-12-03T22:06:58Z; TCGCSV build 2026-12-03T20:06:15Z (459 groups) |
| Lorcana | TCGCSV category 71 snapshot of 2026-11-18; LorcanaJSON as of that pass |
| One Piece | Bandai card list and TCGCSV build 2026-12-02T20:05:44Z (groups 24833, 24834) |

## 2. Report format (every game)

Send one JSON document per batch, with the prose recommendation separate.

```json
{
  "game": "pokemon | yugioh | magic | lorcana | one-piece",
  "batch": "research label",
  "capture": "capture id from the table above",
  "records": [
    {
      "type": "see the game's record types below",
      "identity": "the id exactly as in the CSV (card id, printed code, Scryfall id, TCGplayer product id)",
      "name": "card name",
      "printed": "number/total, set code or footer exactly as printed",
      "slot": "finish or rarity the record is about",
      "product": {"group": 0, "id": 0, "title": "exact TCGplayer title", "lane": "price lane"},
      "captureCheck": "yes | no:<why> | needsCapture:<group or product>",
      "change": "what should change, from -> to",
      "sources": ["Site, page title: short quote under 15 words"],
      "confidence": "high | medium-high | medium",
      "recommend": "apply | hold",
      "nameTraps": "look-alikes ruled out, with their identifiers"
    }
  ],
  "expected": {"rowsClosing": ["identity"], "setsCompleting": ["set"], "nothingElseChanges": true}
}
```

Rules for records:
- **One record per row or slot.**
- **Use the identifiers from the CSVs exactly.**
- **Never omit `captureCheck`.**
- **Put held items in the same document** with `"recommend": "hold"` and a
  reason.
- **Counts must add up.** List any difference from the CSV, item by item.
- **Leave out fields that don't apply to the game.**

## 3. Pokémon

### Where Pokémon stands (2026-12-12)

- **22 sets certified**, with no drift on revalidation. The latest additions:
  - Base Set 2 and Battle Styles (stamp link)
  - EX Sandstorm (Multi Energy plain holo removed)
  - BREAKthrough, Steam Siege and Shining Legends (reviewed holo-only)
  - Boundaries Crossed (ACE SPECs)
- **The certification ledger has 2,577 open rows.** Two kinds of rows aren't
  research problems; they're structural, and fixing them is local work:
  - **848 `multiplePrintRuns`:** deferred until after rev3; a schema change.
  - **131 `artworkFamily`:** all xy1.
  The rest need evidence: 456 `normalNeedsReview`, 292
  `parallelFinishNotListed`, 271 `standardFinishNotListed` and smaller
  groups.
- **Stamp replay:** 1,239 of 1,397 slots closed.
- **Rev3 is not signed.** Sean wants more certified first.


### Pokémon queue, in priority order

#### P1. Sets one to four rows from certification

Each row below is the whole remaining gap for its set. Close every row in a
set and the set certifies.

| Set | Card | Reason | Missing finish | Own-group products |
| --- | --- | --- | --- | --- |
| sv10.5w | sv10.5w-051 Archeops | parallelFinishNotListed | ['pokemonStamp\|holo\|fossil-museum\|'] | [642163, 642333, 642405] |
| swsh11 | swsh11-076 Hisuian Zoroark | standardFinishNotListed | normal | [283957] |
| swsh8 | swsh8-84 Snom | parallelFinishNotListed | ['pokemonStamp\|normal\|snowflake\|'] | [253238] |
| sv04.5 | sv04.5-038 Fidough | parallelFinishNotListed | cosmos | [534184] |
| sv04.5 | sv04.5-062 Maschiff | parallelFinishNotListed | cosmos | [534424] |
| swsh12 | swsh12-049 Pikachu | standardFinishNotListed | holo | [451703] |
| swsh12 | swsh12-131 Dragonite | standardFinishNotListed | normal | [451784] |
| swsh6 | swsh6-10 Abomasnow | parallelFinishNotListed | ['pokemonStamp\|normal\|snowflake\|'] | [241659] |
| swsh6 | swsh6-32 Delibird | parallelFinishNotListed | ['pokemonStamp\|normal\|snowflake\|'] | [241685] |
| swsh7 | swsh7-16 Eldegoss | standardFinishNotListed | normal | [246831] |
| swsh7 | swsh7-43 Cryogonal | standardFinishNotListed | holo | [246865] |
| swsh9 | swsh9-056 Mewtwo | parallelFinishNotListed | ['pokemonStamp\|reverse\|set-logo\|'] | [263772] |
| swsh9 | swsh9-132 Boss's Orders | parallelFinishNotListed | ['pokemonStamp\|holo\|regional-championships\|'] | [263855] |
| dp2 | dp2-52 Happiny | parallelFinishNotListed | ['pokemonStamp\|normal\|set-logo\|'] | [86006] |
| dp2 | dp2-94 Pikachu | parallelFinishNotListed | ['pokemonStamp\|normal\|set-logo\|'] | [88086] |
| dp2 | dp2-124 Time-Space Distortion | standardFinishNotListed | normal | [89920] |
| pl4 | pl4-10 Tangrowth | standardFinishNotListed | normal | [89753] |
| pl4 | pl4-5 Luxray | standardFinishNotListed | normal | [86949] |
| pl4 | pl4-9 Swalot | standardFinishNotListed | normal | [89674] |
| dp4 | dp4-16 Dialga | parallelFinishNotListed | ['pokemonStamp\|normal\|platinum\|'] | [84799] |
| dp4 | dp4-15 Claydol | standardFinishNotListed | holo | [84337] |
| dp4 | dp4-6 Porygon-Z | standardFinishNotListed | normal | [88315] |
| dp4 | dp4-98 Felicity's Drawing | standardFinishNotListed | holo | [85408] |
| ex3 | ex3-100 Charizard | parallelFinishNotListed | ['pokemonStamp\|holo\|national-championships\|'] | [84187] |
| ex3 | ex3-32 Gyarados | parallelFinishNotListed | ['pokemonStamp\|normal\|pre-release\|'] | [85990] |
| ex3 | ex3-88 TV Reporter | standardFinishNotListed | ['reverse'] | [90083] |
| ex3 | ex3-97 Rayquaza ex | standardFinishNotListed | normal | [88642] |
| ex4 | ex4-24 Team Aqua's Cacnea | parallelFinishNotListed | ['pokemonStamp\|normal\|pre-release\|'] | [89774] |
| ex4 | ex4-53 Team Aqua's Electrike | parallelFinishNotListed | ['pokemonStamp\|normal\|chris-fulop\|'] | [89787] |
| ex4 | ex4-3 Team Aqua's Kyogre | standardFinishNotListed | normal | [89788] |
| ex4 | ex4-9 Team Magma's Groudon | standardFinishNotListed | normal | [89827] |
| me02 | me02-014 Moltres | standardFinishNotListed | normal | [662201] |
| me02 | me02-045 Zacian | standardFinishNotListed | normal | [662244] |
| me02 | me02-053 Flygon | standardFinishNotListed | normal | [662159] |
| me02 | me02-068 Toxtricity | standardFinishNotListed | normal | [660409] |
| me02.5 | me02.5-039 Psyduck | parallelFinishNotListed | cosmos | [675851, 676884, 677024] |
| me02.5 | me02.5-183 Boss's Orders | parallelFinishNotListed | cosmos | [675995] |
| me02.5 | me02.5-185 Canari | parallelFinishNotListed | cosmos | [675997] |
| me02.5 | me02.5-086 Mismagius | standardFinishNotListed | normal | [675898, 676919, 677059] |
| sv08.5 | sv08.5-040 Sylveon | parallelFinishNotListed | ['pokemonStamp\|holo\|30th-pokeday\|'] | [610395, 610563, 610664] |
| sv08.5 | sv08.5-074 Eevee | parallelFinishNotListed | cosmos | [610429, 610590, 610691] |
| sv08.5 | sv08.5-076 Snorlax ex | parallelFinishNotListed | ['pokemonStamp\|holo\|set-logo\|'] | [610431] |
| sv08.5 | sv08.5-082 Lugia ex | standardFinishNotListed | normal | [610437] |
| swsh10 | swsh10-052 Hisuian Typhlosion | parallelFinishNotListed | ['pokemonStamp\|holo\|set-logo\|'] | [272253] |
| swsh10 | swsh10-084 Hisuian Decidueye VSTAR | parallelFinishNotListed | ['pokemonStamp\|holo\|set-logo\|'] | [272285] |
| swsh10 | swsh10-150 Roxanne | parallelFinishNotListed | ['pokemonStamp\|normal\|regional-championships\|'] | [272402] |
| swsh10 | swsh10-125 Stantler | standardFinishNotListed | holo | [272362] |
| swsh4 | swsh4-185 Pokémon Center Lady | finishConflict | normal | [226545] |
| swsh4 | swsh4-121 Dialga | standardFinishNotListed | normal | [226575] |
| swsh4 | swsh4-25 Charizard | standardFinishNotListed | holo | [226395] |
| swsh4 | swsh4-39 Drednaw | standardFinishNotListed | holo | [226424] |

Notes:
- **Snowflake slots** (swsh6-10, swsh6-32, swsh8-84) are already settled:
  they were corrected to cosmos and are waiting on the publisher checklist
  update. No research needed.
- **Set-logo slots** (dp2-52, dp2-94, swsh9-056, swsh10-052, swsh10-084,
  sv08.5-076) are part of P4.
- **swsh11-076, swsh12-131 and the other "missing normal" rows** need either
  a named non-holo print (a deck, kit or box) or a complete product list
  showing the card is holo-only.
- **"Missing holo" rows** (swsh7-43, swsh12-049, swsh10-125, swsh4-25,
  swsh4-39, dp4-15, dp4-98) need evidence the holo exists, such as a named
  product, or evidence the checklist's holo is wrong.
- **ru1 Rumble** (1, 7, 9): are only the logos foil? This needs a scan.

#### P2. The 73 held holo-only cards (bw3, bw5, bw10, sm9, sm10, sm11)

These are the only rows between six sets and certification. Every one is a
Holo Rare whose checklist Normal is kept, but which no source shows as
non-holo. To raise one to "high" (the bar the four accepted sets met), all
three signals must agree:
- Bulbapedia's variant list names no non-holo print.
- **Every** deck, Battle Arena Deck, League Battle Deck, Build & Battle Box and
  prerelease kit list for that set, read card by card **with numbers**, leaves
  it out.
- TCGplayer Deck Exclusives (group 1840) has no non-holo copy at that number
  and name. The local agent re-checks this against the capture.

Watch the name traps: the deck Magnezone is Forbidden Light's, not sm11-60;
the deck Zeraora is sm10-60, not sm9-52.

- **bw3** (9): bw3-13 Virizion, bw3-14 Victini, bw3-34 Kyurem, bw3-64 Conkeldurr, bw3-73 Terrakion, bw3-74 Landorus, bw3-79 Hydreigon, bw3-82 Bisharp, bw3-88 Haxorus
- **bw5** (6): bw5-3 Venusaur, bw5-17 Blaziken, bw5-22 Volcarona, bw5-47 Eelektross, bw5-77 Klinklang, bw5-89 Haxorus
- **bw10** (8): bw10-33 Eelektross, bw10-37 Mesprit, bw10-41 Sigilyph, bw10-49 Machamp, bw10-56 Houndoom, bw10-64 Salamence, bw10-69 Haxorus, bw10-74 Porygon-Z
- **sm9** (16): sm9-19 Moltres, sm9-30 Gyarados, sm9-32 Articuno, sm9-39 Electrode, sm9-52 Zeraora, sm9-76 Omastar, sm9-85 Tyranitar, sm9-88 Absol, sm9-91 Zoroark, sm9-95 Yveltal, sm9-109 Aegislash, sm9-111 Alolan Ninetales, sm9-119 Dragonite, sm9-131 Lugia, sm9-132 Zangoose, sm9-133 Bill’s Analysis
- **sm10** (18): sm10-8 Vileplume, sm10-19 Kartana, sm10-22 Arcanine, sm10-43 Slowbro, sm10-50 Kyurem, sm10-59 Vikavolt, sm10-66 Crobat, sm10-81 Marshadow, sm10-89 Golem, sm10-103 Landorus, sm10-106 Stakataka, sm10-112 Spiritomb, sm10-117 Greninja, sm10-119 Malamar, sm10-129 Melmetal, sm10-138 Togekiss, sm10-157 Porygon-Z, sm10-158 Snorlax
- **sm11** (16): sm11-4 Celebi, sm11-19 Tsareena, sm11-26 Victini, sm11-30 Chandelure, sm11-51 Golisopod, sm11-57 Alolan Raichu, sm11-60 Magnezone, sm11-69 Tapu Koko, sm11-83 Uxie, sm11-86 Giratina, sm11-95 Aegislash, sm11-122 Terrakion, sm11-139 Yveltal, sm11-156 Haxorus, sm11-163 Kangaskhan, sm11-170 Slaking

#### P3. Held dropped sets (bw1, bw2, bw4, sm12, sm2): 56 flagged Normals

The same three-signal test applies. For sm12 and sm2, the deck lists weren't
itemized or wouldn't load.

- **bw1** (8): bw1-6 Serperior, bw1-20 Emboar, bw1-26 Reshiram, bw1-32 Samurott, bw1-47 Zekrom, bw1-57 Reuniclus, bw1-65 Krookodile, bw1-76 Klinklang
- **bw2** (10): bw2-17 Virizion, bw2-30 Beartic, bw2-35 Thundurus, bw2-47 Gothitelle, bw2-56 Excadrill, bw2-63 Terrakion, bw2-67 Zoroark, bw2-77 Cobalion, bw2-88 Braviary, bw2-89 Tornadus
- **bw4** (7): bw4-14 Moltres, bw4-27 Articuno, bw4-33 Vanilluxe, bw4-41 Zapdos, bw4-57 Gardevoir, bw4-64 Lucario, bw4-85 Cinccino
- **sm12** (19): sm12-20 Decidueye, sm12-21 Buzzwole, sm12-30 Victini, sm12-61 Black Kyurem, sm12-62 Wishiwashi, sm12-69 Magneton, sm12-82 Gallade, sm12-102 Lunala, sm12-104 Blacephalon, sm12-115 Excadrill, sm12-124 Lycanroc, sm12-136 Guzzlord, sm12-139 Steelix, sm12-142 Solgaleo, sm12-145 Alolan Ninetales, sm12-152 Florges, sm12-163 Kommo-o, sm12-164 Ultra Necrozma, sm12-176 Stoutland
- **sm2** (12): sm2-9 Golisopod, sm2-10 Victini, sm2-13 Chandelure, sm2-25 Politoed, sm2-42 Alolan Golem, sm2-65 Machamp, sm2-77 Minior, sm2-81 Absol, sm2-93 Comfey, sm2-96 Goodra, sm2-97 Drampa, sm2-102 Blissey

#### P4. Set-logo reconciliation (blocking: the set-logo proposal is unconfirmed)

The local replay closed only 3 of the slots the research described, which
points to different source data. Please send:
1. The files and capture you used.
2. Your full slot list, as `card/variant` keys, diffed against these 42
   set-logo finishes open in certification: col1-33 dp1-6 dp1-9 dp1-35 dp1-49 dp1-56 dp1-58 dp1-76 dp1-93 dp1-98 dp1-103 dp2-52 dp2-94 me01-064 sv02-105 sv03-086 sv03.5-001 sv04-028 sv04-107 sv05-012 sv05-034 sv05-096 sv05-118 sv05-119 sv07-022 sv07-102 sv07-107 sv07-111 sv08-076 sv08.5-076 sv09-024 sv09-117 sv09-136 sv10-034 sv10-049 sv10-051 sv10-087 sv10-096 swsh10-052 swsh10-084 swsh2-91 swsh9-056.
3. One record per closure (format in section 6), with the product id checked
   to be in capture `79dba24dddd03ea39918`.

Known from the capture:
- **Clean stamped products, priced:** sv07-107 Archaludon 588382,
  sv08.5-076 Snorlax ex 663405, sv10-051 Team Rocket's Articuno 635484.
- **One stamped product each, sold as Holofoil while the slot is
  normal/reverse:** Xerneas me01-064 655977, Great Tusk sv05-096 666604,
  Iron Treads sv05-118 666602, Reshiram sv07-022 664136, Meltan sv07-102
  664144, Mewtwo swsh9-056 277678.
- **The dp1 and dp2 Burger King slots:** their group isn't captured, so mark
  them `needsCapture`.

#### P5. Prize Pack cosmos (35 rows, plus Eevee Pokémon Day and Victini Black Bolt)

Decision: R8 will **not** accept group 22880 for a plain cosmos slot. A slot
is relabeled to the Play! Pokémon stamped cosmos only with a per-card source
showing the cosmos was printed **only** in Prize Packs. Otherwise the plain
slot stays open. For each card, send that source and the 22880 product id.

#### P6. Six R7 slots that need a named deck

bw11-15, dp4-6, sv09-055 (Kilowattrel: the source names the Journey Together
Build & Battle Box but not the finish), sv09-128, swsh4-121, xy7-12. Each needs
a source naming the deck **and** that the deck print is non-holo.

#### P7. Needs a scan (record only; no local action until there's evidence)

- Archeops sv10.5w-051 (Fossil Museum): sells only as Normal, but the
  checklist says holo.
- Rumble ru1-1, ru1-7, ru1-9.
- Paldean Fates sv04.5-038 and sv04.5-062: their cosmos is not on a community
  list.
- Professor Oak's New Theory hgss1-101 and Dual Ball hgss2-72: possible
  stamp moves.

#### Capture gaps (need a fresh capture; local work)

- TCGplayer SV Energies group: 24 energy cosmos rows.
- The DP Burger King group: 12 set-logo reverse holos.

When you have evidence for these, mark the records `needsCapture` with the
group name. The local agent will take a new capture and revalidate every set
before applying.


### How Pokémon records apply

| Type | What it does locally | Evidence bar |
| --- | --- | --- |
| `deckNormal` | Keeps or proves a Normal through a Deck Exclusives product (exact product, title, Normal lane) | A named deck, plus the product at the card's own number and printed total |
| `holoOnly` | Excludes a flagged or kept Normal, or reads a lone Normal slot as holo | Three signals (P2), or a direct statement about the card's design (as for the ACE SPECs) |
| `single` | Binds one stamped or side-print slot to one product | A source names the print; the product title carries the stamp or tag |
| `laneOverride` | Lets a single bind to a lane other than the physical finish's | The title identifies the finish; TCGplayer files it under another lane |
| `finishCorrection` | Relabels a slot's finish or adds a stamp (the checklist follows in the publisher update) | A direct source for the physical finish |
| `checklistRemoval` | Removes a printing in the certificate, with citation | A direct source that the printing never existed (like the ex2-93 set list and PSA label) |
| `deckSource` | Lets an R7 deck-exclusive slot close whose title names no deck | A source naming the deck that holds the non-holo print |


**Record types:**
- `deckNormal`
- `holoOnly`
- `single`: key `card/stampOrTag`, with product [group, id, lane, tag]
- `laneOverride`
- `finishCorrection`: relabel or addStamp
- `checklistRemoval`
- `deckSource`

## 4. Yu-Gi-Oh!

### Where Yu-Gi-Oh! stands
- **Open rows:** about 3,590 (estimate; see the CSV).
  - 1,142 `unreviewedCorrespondence`
  - 1,098 `rarityShortfall`
  - 822 `nameMismatch`
  - 370 `printingCorrespondenceGap`
  - 158 `printingShortfall`
- **Spread:** 215 releases, 102 of which have three rows or fewer.
- **What an open code means:** it only holds back automatic scan selection.
  Every printing can still be chosen by hand.
- **What makes more codes scan automatically:** a reviewed Konami release
  inventory (one per release).
- **What the reasons mean:**
  - `nameMismatch`: TCGplayer's and YGOPRODeck's names differ for one printed
    code.
  - `rarityShortfall`: the code's rarities don't line up between the two
    sources.
  - `unreviewedCorrespondence`: no reviewed mapping yet.
  - `printingShortfall` and `printingCorrespondenceGap`: a printing is
    missing from one side.

### Yu-Gi-Oh! queue
1. **Speed Duel codes (1,101 rows):** Battle City Finals `SBC2` (220
   codes), Duelists of Tomorrow/Midterm Destruction `SGX4` (112) and
   Tournament Pack 7 `STP7` (35). The retained YGOPRODeck snapshot lacks
   exact rows for these. For each code, give the exact English printed code,
   name, rarity and any alternate rarities or artworks from the Konami
   checklist, plus the matching TCGplayer product ids. `TP7` and `OP07` are
   separate releases.
2. **Same three-reason pattern, one row per reason per code:** SBC1 (25),
   DUAD (54), TKN3 (9), TKN4 (37), TKN5 (55), YGLD (7), TN23 (6). Konami
   checklists solve these the same way.
3. **Identity problems:**
   - **MAMO-EN013,** Odd-Eyes Pendulum Dragon (four TCGplayer products):
     which canonical card each product is.
   - **MZTM-EN046:** YGOPRODeck has Buzzsaw Shark; Konami and TCGplayer have
     Cutter Shark. Settle it with the official checklist.
   - **KC01-EN033** and the **L5DD tokens** (ENS04–ENS06): exact numbered
     identity.
   - **GENF-EN044,** Tiras, Keeper of Genesis: the oversized listing's
     distribution and image.
   - **HAC1,** 27 rows: the Duel Terminal "Technology" names. Yugipedia
     blocks automated fetches, so use another source or a manual read.
4. **Reprint rarities in old sets:** LOB (126), SDK (50), SDY (50). Are the
   rarity labels on these products reprint variants (for example, 25th
   Anniversary or LDB), or the original print? Give the printed code and
   rarity for each TCGplayer product.
5. **Collections with several printings per code:** LART (247), MAMA (46),
   JUSH (39), GLD2 (34), BLGG (30), WCPP (30), TBC1 (28), L26D (27), DTP1
   (24), 25LP (22). Give Konami's printing list per code.
6. **More Konami release inventories,** the only way to raise automatic
   scanning. Rank releases by clean correspondence and single-print,
   single-art families, and give the official checklist URL for each.

**Record types:**
- `codeIdentity`: code, name, Konami source, and the YGOPRODeck and TCGplayer
  ids.
- `rarityMap`: code, each TCGplayer product and the printed rarity it is.
- `releaseAlias`: a TCGplayer group name and the Konami release it belongs
  to.
- `releaseInventory`: a release, its official checklist URL, and every code
  with its rarities.
- `hold`.

## 5. Magic

### Where Magic stands
- **Ledger:** 8,556 rows (2026-12-03). Only two reasons are open work that
  research can help with:
  - **`marketplaceProductDisagrees` (910):** Scryfall's `tcgplayer_id` points
    at a product whose collector number differs from Scryfall's, or that
    isn't in the capture. These are vendor holds, and the app shows no price.
    Biggest sets:
    - all 127, ulst 59, 4ed 54, pmei 49, ice 46
    - plst 24, tc14 24, sld 22, hho 21, tc15 21
    - pidw 16, pw26 16, tc16 16, tmed 16, ced 15, cei 15
  - **`noMarketplaceGroup` (604, one row per set):** no reviewed TCGplayer
    group for the Scryfall set. Many are Art Series, Scene Boxes, tokens and
    promos.
- **Not research work:**
  - **`noMarketplaceID` (5,476):** policy: a product is admitted only through
    Scryfall's own `tcgplayer_id`, so these wait on Scryfall.
  - **`marketplaceListingDiffers` (1,566):** already accepted.
  - **Non-English (2,650) and digital (9,169) printings:** out of scope.

### Magic queue
1. **Vendor holds.** Settle the correct collector number, from a
   photograph, the official card image or the printed card list.
   - **If Scryfall is right and TCGplayer's title is wrong:** it's a
     `vendorNumberAccepted`. The product and card are the same physical
     card, so the number difference is only TCGplayer's title.
   - **If the Scryfall link points at another card:** it's a
     `vendorMismatch`, and the hold stays.
   - **Start with:** basic lands in 4ed, ice, all and 3ed (art variants
     numbered differently), then The List (`plst`) and Unstable (`ulst`).
2. **Group matches.** For each set name in `noMarketplaceGroup`, give the
   TCGplayer group id and name. Or give `outOfScope` with a reason
   (for example, an Art Series is a non-playable card that ships in
   boosters), or `noGroup` if TCGplayer has none.

**Record types:**
- `vendorNumberAccepted`: Scryfall id, product id, both numbers, and the
  source.
- `vendorMismatch`.
- `groupMatch`: Scryfall set code and name, plus the TCGplayer group id and
  name.
- `outOfScope`.
- `hold`.

## 6. Lorcana

### Where Lorcana stands
26 rows, all waiting on outside data:
- **marketOnly (15):** a TCGplayer product with no publisher card.
  - 10 are Challenge or promo products with no confirmed printed footer.
  - 5 are P2 15–17 and C3 Challenge promos that LorcanaJSON doesn't have
    yet.
- **noFooter (8):** Quest components and oversized cards. No action is
  possible: they have no collector number.
- **heldSerialized (3):** serialized Hades, held by policy.

### Lorcana queue
1. **For each marketOnly product:** a photo or listing that shows the
   printed footer (number/set • EN • set number), and whether the card is
   on the publisher's gallery.
2. **Has LorcanaJSON added P2 15–17 and C3?** If so, give the entry ids.

**Record types:**
- `footerEvidence`: product id, the exact footer, the photo source and the
  finish.
- `sourceAdded`: LorcanaJSON id and the product id.
- `hold`.

## 7. One Piece

### Where One Piece stands
- **Revision 9 is live.** OP-18 has 118 of 119 cards certified.
- **2 open rows:** `multipleStandardArtworksNeedConvention` for Sleeptids
  `OP18-093`. It has three Rare artworks, each its own TCGplayer product in
  group 24833:
  - 733000 "Sleeptids (...That Terrifies the Children Most!!!)", the
    printing already in the catalog.
  - 735246 "Sleeptids (These Things Are a Vision of the World...)", open.
  - 735247 "Sleeptids", open.
  TCGplayer names them by the card's speech-bubble quote.

### One Piece queue
1. **Sleeptids:** for each artwork, give the exact TCGplayer title and
   product id, the Bandai card-list image ids (`_p1`, `_p2` and so on), how
   it's distributed, and what collectors call it. The local agent decides
   the convention; research supplies the facts.
2. **Open owner decision: are premium-collection and anniversary reissues
   that share base art the same printing?** Give the collector consensus with
   sources, and a list of the affected cards and products. Sean decides.

**Record types:**
- `artworkFacts`: card, product id, title, Bandai image id, distribution.
- `collectorConsensus`: the question, the position, sources, and the cards
  affected.
- `hold`.

## 8. Suggested order
1. **Pokémon P1 and P2:** these finish sets fastest and feed rev3.
2. **One Piece Sleeptids:** two rows finish OP-18.
3. **Yu-Gi-Oh! Speed Duel and identity problems,** then Konami inventories.
4. **Magic vendor holds,** basic lands first.
5. **Pokémon P3–P7.**
6. **Lorcana and the Magic group matches,** when blocked on everything else.
