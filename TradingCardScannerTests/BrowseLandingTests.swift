import XCTest
@testable import TradingCardScanner

final class BrowseLandingTests: XCTestCase {
    func testGameRankingOrdersByOwnedQuantityPreservesTiesExcludesNonEligibleAndRanksPending() {
        let registryOrder: [CardGame] = [.pokemon, .magic, .onePiece, .lorcana, .yuGiOh]
        let now = Date(timeIntervalSince1970: 10_000)
        let rows = [
            makeRow(id: "m1", game: .magic, quantity: 3, dateAdded: now),
            makeRow(id: "m2", game: .magic, quantity: 2, dateAdded: now),
            makeRow(id: "p1", game: .pokemon, quantity: 2, dateAdded: now),
            makeRow(id: "p-sealed", game: .pokemon, quantity: 50, dateAdded: now, itemKind: .sealedProduct),
            makeRow(id: "p-zero", game: .pokemon, quantity: 0, dateAdded: now),
            makeRow(id: "l1", game: .lorcana, quantity: 2, dateAdded: now),
            makeRow(id: "y1", game: .yuGiOh, quantity: 10, dateAdded: now)
        ]

        // Yu-Gi-Oh! (10) > Magic (5) > Pokemon (2, tie before Lorcana) > Lorcana (2) > One Piece (0)
        // Pending/failed games still participate in the same single-pass snapshot ranking.
        let ranked = BrowseLandingRanking.rankedGames(registryOrder, rows: rows)
        XCTAssertEqual(ranked, [.yuGiOh, .magic, .pokemon, .lorcana, .onePiece])
    }

    func testReleaseSelectionRetentionAndRemovalFallback() {
        let first = makeSet(game: .yuGiOh, id: "glvi", name: "Glorious Victors", code: "GLVI")
        let second = makeSet(game: .magic, id: "ecl", name: "Lorwyn Eclipsed", code: "ECL")
        let third = makeSet(game: .pokemon, id: "me03", name: "Mega Evolution", code: "ME3")

        // Retains active selection when cache-to-live replacement still includes it.
        XCTAssertEqual(
            BrowseLandingSelection.reconcile(selectedID: second.id, sets: [first, second, third]),
            second.id
        )

        // Falls back to first valid set when previous selection is removed.
        XCTAssertEqual(
            BrowseLandingSelection.reconcile(selectedID: "magic:old", sets: [first, third]),
            first.id
        )

        // Nil when settled with zero displayable sets.
        XCTAssertNil(BrowseLandingSelection.reconcile(selectedID: first.id, sets: []))
    }

    /// Scryfall forbids cropping the artist and copyright line off a card image.
    func testGameTileShowsTheWholeTiltedCard() {
        for mountWidth: CGFloat in [120, 172, 260] {
            let mountHeight = mountWidth * 0.94
            let card = BrowseLandingArtwork.gameTileCardSize(mountHeight: mountHeight)
            let bounds = CGRect(origin: .zero, size: card)
                .applying(CGAffineTransform(rotationAngle: BrowseLandingArtwork.gameTileCardAngle * .pi / 180))
            XCTAssertLessThan(bounds.height, mountHeight)
            XCTAssertLessThan(bounds.width, mountWidth)
        }
    }

    func testReleaseAndGameCopyRules() {
        let magicSet = makeSet(game: .magic, id: "ecl", name: "Lorwyn Eclipsed", code: "ECL", cardCount: 1)
        XCTAssertEqual(BrowseLandingCopy.releaseMetadata(for: magicSet), "1 card")

        let yugiohSet = makeSet(game: .yuGiOh, id: "glvi", name: "Glorious Victors", code: "GLVI", cardCount: 103)
        XCTAssertEqual(BrowseLandingCopy.releaseMetadata(for: yugiohSet), "GLVI · 103 cards")

        let unknownCountMagic = makeSet(game: .magic, id: "unk", name: "Unknown", code: "UNK", cardCount: nil)
        XCTAssertNil(BrowseLandingCopy.releaseMetadata(for: unknownCountMagic))

        XCTAssertNil(BrowseLandingCopy.releaseProgressText(for: SetCompletion(owned: 0, total: 103)))
        XCTAssertEqual(
            BrowseLandingCopy.releaseProgressText(for: SetCompletion(owned: 12, total: 103, unit: "cards")),
            "12 of 103 cards"
        )
        XCTAssertEqual(
            BrowseLandingCopy.releaseProgressText(for: SetCompletion(owned: 7, total: nil)),
            "7 owned"
        )

        let formattedSingle = BrowseLandingCopy.gameCompactCount(setCount: 1, ownedQuantity: 0)
        XCTAssertEqual(formattedSingle, "1 set · 0 owned")
        let formattedLarge = BrowseLandingCopy.gameCompactCount(setCount: 673, ownedQuantity: 2486)
        XCTAssertTrue(formattedLarge.contains("673 sets"))
        XCTAssertTrue(formattedLarge.contains("owned"))

        let noticedSet = CatalogSet(
            catalogID: .init(game: .pokemon, providerID: "sv08"),
            name: "Surging Sparks",
            code: "SSP",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 252,
            releaseDate: .now,
            sortRank: 1,
            collectionAvailabilityNotice: "Some cards are browse only"
        )
        let label = BrowseLandingCopy.releaseAccessibilityLabel(
            set: noticedSet,
            completion: SetCompletion(owned: 4, total: 252),
            showsNewBadge: false,
            isArtworkUnavailable: true,
            pageIndex: 1,
            pageCount: 3
        )
        XCTAssertTrue(label.contains("Recent set"))
        XCTAssertTrue(label.contains("Surging Sparks"))
        XCTAssertTrue(label.contains("set code SSP"))
        XCTAssertTrue(label.contains("252 cards"))
        XCTAssertTrue(label.contains("Some cards are browse only"))
        XCTAssertTrue(label.contains("4 of 252 cards collected"))
        XCTAssertTrue(label.contains("artwork unavailable"))
        XCTAssertTrue(label.contains("page 2 of 3"))
    }

    func testMagicArtCropConversionValidationAndRejection() throws {
        let uuid = "a1b2c3d4-e5f6-4789-abcd-ef0123456789"
        let frontCrop = try XCTUnwrap(URL(string: "https://cards.scryfall.io/art_crop/front/a/1/\(uuid).jpg?1700000000"))
        let backCrop = try XCTUnwrap(URL(string: "https://cards.scryfall.io/art_crop/back/a/1/\(uuid).jpg?1700000001"))

        XCTAssertEqual(
            BrowseLandingArtwork.magicFullCardURL(from: frontCrop),
            URL(string: "https://cards.scryfall.io/normal/front/a/1/\(uuid).jpg?1700000000")
        )
        XCTAssertEqual(
            BrowseLandingArtwork.magicFullCardURL(from: backCrop),
            URL(string: "https://cards.scryfall.io/normal/back/a/1/\(uuid).jpg?1700000001")
        )

        // Existing full-card scans remain unchanged.
        let normalScan = try XCTUnwrap(URL(string: "https://cards.scryfall.io/normal/front/a/1/\(uuid).jpg?1700000000"))
        let largeScan = try XCTUnwrap(URL(string: "https://cards.scryfall.io/large/front/a/1/\(uuid).jpg?1700000000"))
        let otherFullScan = try XCTUnwrap(URL(string: "https://example.com/cards/shivan.jpg"))
        XCTAssertEqual(BrowseLandingArtwork.magicFullCardURL(from: normalScan), normalScan)
        XCTAssertEqual(BrowseLandingArtwork.magicFullCardURL(from: largeScan), largeScan)
        XCTAssertEqual(BrowseLandingArtwork.magicFullCardURL(from: otherFullScan), otherFullScan)

        // Invalid art_crop URLs must be rejected (nil).
        let invalidInputs = [
            "http://cards.scryfall.io/art_crop/front/a/1/\(uuid).jpg?1700000000", // http
            "https://evil.example.com/art_crop/front/a/1/\(uuid).jpg?1700000000", // changed host
            "https://cards.scryfall.io:8443/art_crop/front/a/1/\(uuid).jpg?1700000000", // port
            "https://cards.scryfall.io/art_crop/front/a/1/\(uuid).jpg?1700000000#frag", // fragment
            "https://cards.scryfall.io/art_crop/front/a/1/\(uuid.uppercased()).jpg?1700000000", // uppercase UUID
            "https://cards.scryfall.io/art_crop/front/a/1/not-a-uuid.jpg?1700000000", // malformed ID
            "https://cards.scryfall.io/art_crop/front/x/1/\(uuid).jpg?1700000000", // wrong first prefix
            "https://cards.scryfall.io/art_crop/front/a/y/\(uuid).jpg?1700000000", // wrong second prefix
            "https://cards.scryfall.io/art_crop/side/a/1/\(uuid).jpg?1700000000", // invalid face
            "https://cards.scryfall.io/art_crop/front/a/1/\(uuid).jpg", // missing stamp
            "https://cards.scryfall.io/art_crop/front/a/1/\(uuid).jpg?abc", // non-numeric stamp
            "https://cards.scryfall.io/art_crop/front/a/1/\(uuid).png?1700000000", // wrong extension
            "https://cards.scryfall.io/art_crop/front/a/\(uuid).jpg?1700000000" // missing prefix dir
        ]
        for raw in invalidInputs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertNil(BrowseLandingArtwork.magicFullCardURL(from: url), "Should reject invalid crop: \(raw)")
        }
    }

    func testReleaseCandidateGroupsMemberOnlyAndPokemonSignedOrder() throws {
        let logoURL = URL(string: "https://assets.tcgdex.net/en/sv/sv08/logo.png")
        let symbolURL = URL(string: "https://assets.tcgdex.net/en/sv/sv08/symbol.png")

        // Pokemon with signed cardArtwork in unsorted dictionary order must use stable key order, bounded to 3.
        let pokemonSet = CatalogSet(
            catalogID: .init(game: .pokemon, providerID: "sv08"),
            name: "Surging Sparks",
            code: "SSP",
            logoURL: logoURL,
            symbolURL: symbolURL,
            cardCount: 252,
            releaseDate: .now,
            sortRank: 1,
            cardArtwork: [
                "010": CatalogCardArtwork(localID: "010", thumbnailURL: "https://cdn.example/10-low.jpg", imageURL: "https://cdn.example/10-high.jpg"),
                "002": CatalogCardArtwork(localID: "002", thumbnailURL: "https://cdn.example/02-low.jpg", imageURL: "https://cdn.example/02-high.jpg"),
                "001": CatalogCardArtwork(localID: "001", thumbnailURL: "https://cdn.example/01-low.jpg", imageURL: "https://cdn.example/01-high.jpg"),
                "099": CatalogCardArtwork(localID: "099", thumbnailURL: "https://cdn.example/99-low.jpg", imageURL: "https://cdn.example/99-high.jpg")
            ]
        )
        let groups = BrowseLandingArtwork.releaseCandidateGroups(for: pokemonSet)
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups[0], [.remote(URL(string: "https://cdn.example/01-high.jpg")!), .remote(URL(string: "https://cdn.example/01-low.jpg")!)])
        XCTAssertEqual(groups[1], [.remote(URL(string: "https://cdn.example/02-high.jpg")!), .remote(URL(string: "https://cdn.example/02-low.jpg")!)])
        XCTAssertEqual(groups[2], [.remote(URL(string: "https://cdn.example/10-high.jpg")!), .remote(URL(string: "https://cdn.example/10-low.jpg")!)])

        // Set with only logo/symbol and no member artwork must produce zero candidates (never logo/symbol).
        let logoOnlySet = makeSet(game: .pokemon, id: "empty", name: "Empty", code: "EMP", logoURL: logoURL, symbolURL: symbolURL)
        XCTAssertTrue(BrowseLandingArtwork.releaseCandidateGroups(for: logoOnlySet).isEmpty)

        // Magic converts local art_crop hints to normal scans without touching full scans.
        let uuid = "12345678-1234-4123-8123-1234567890ab"
        let magicSet = CatalogSet(
            catalogID: .init(game: .magic, providerID: "m21"),
            name: "Core Set 2021",
            code: "M21",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 274,
            releaseDate: .now,
            sortRank: 1,
            artworkFallbackURLs: [
                URL(string: "https://cards.scryfall.io/art_crop/front/1/2/\(uuid).jpg?1590000000")!
            ]
        )
        XCTAssertEqual(
            BrowseLandingArtwork.releaseCandidateGroups(for: magicSet),
            [[.remote(URL(string: "https://cards.scryfall.io/normal/front/1/2/\(uuid).jpg?1590000000")!)]]
        )

        // TCGplayer _200w.jpg upgrades to _in_1000x1000.jpg with _200w fallback.
        let ygoSet = CatalogSet(
            catalogID: .init(game: .yuGiOh, providerID: "glvi"),
            name: "Glorious Victors",
            code: "GLVI",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 103,
            releaseDate: .now,
            sortRank: 1,
            artworkFallbackURLs: [
                URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/99999_200w.jpg")!
            ]
        )
        XCTAssertEqual(
            BrowseLandingArtwork.releaseCandidateGroups(for: ygoSet),
            [[
                .remote(URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/99999_in_1000x1000.jpg")!),
                .remote(URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/99999_200w.jpg")!)
            ]]
        )

        // TCGdex /low.png upgrades to /high.png with /low.png fallback.
        let tcgdexHintSet = CatalogSet(
            catalogID: .init(game: .pokemon, providerID: "sv09"),
            name: "Journey Together",
            code: "JTG",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 180,
            releaseDate: .now,
            sortRank: 1,
            artworkFallbackURLs: [
                URL(string: "https://assets.tcgdex.net/en/sv/sv09/001/low.png")!
            ]
        )
        XCTAssertEqual(
            BrowseLandingArtwork.releaseCandidateGroups(for: tcgdexHintSet),
            [[
                .remote(URL(string: "https://assets.tcgdex.net/en/sv/sv09/001/high.png")!),
                .remote(URL(string: "https://assets.tcgdex.net/en/sv/sv09/001/low.png")!)
            ]]
        )
    }

    func testCuratedGamePoolsIdentityOrderAndDeterministicDailyRotation() throws {
        let expectedGames: [CardGame] = [.pokemon, .magic, .onePiece, .yuGiOh, .lorcana]
        for game in expectedGames {
            let pool = try XCTUnwrap(BrowseLandingArtwork.curatedPools[game])
            XCTAssertEqual(pool.count, 3, "\(game) must have 3 curated cards")
            for card in pool {
                XCTAssertEqual(card.game, game)
                XCTAssertFalse(card.providerID.isEmpty)
                XCTAssertFalse(card.candidateURLs.isEmpty)
                for url in card.candidateURLs {
                    XCTAssertEqual(url.scheme, "https")
                }
            }
        }

        // Exact priority order of curated signature cards.
        XCTAssertEqual(BrowseLandingArtwork.curatedPools[.pokemon]?.map(\.providerID), ["sv03.5-025", "sv03.5-199", "sv03.5-170"])
        XCTAssertEqual(BrowseLandingArtwork.curatedPools[.magic]?.map(\.setID), ["dmr", "2ed", "dom"])
        XCTAssertEqual(BrowseLandingArtwork.curatedPools[.magic]?.map(\.collectorNumber), ["135", "233", "33"])
        XCTAssertEqual(BrowseLandingArtwork.curatedPools[.onePiece]?.map(\.collectorNumber), ["OP01-016", "OP01-024", "OP01-025"])
        XCTAssertEqual(BrowseLandingArtwork.curatedPools[.yuGiOh]?.map(\.collectorNumber), ["LOB-001", "LOB-005", "LOB-070"])
        XCTAssertEqual(BrowseLandingArtwork.curatedPools[.lorcana]?.map(\.collectorNumber), ["115", "207", "206"])

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))

        let day0Morning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 8)))
        let day0Evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 23)))
        let day1 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 9)))
        let day2 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 9)))
        let day3 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 9)))

        for game in expectedGames {
            let pool = try XCTUnwrap(BrowseLandingArtwork.curatedPools[game])
            let morningGroups = BrowseLandingArtwork.curatedGameCandidateGroups(for: game, on: day0Morning, calendar: calendar)
            let eveningGroups = BrowseLandingArtwork.curatedGameCandidateGroups(for: game, on: day0Evening, calendar: calendar)
            XCTAssertEqual(morningGroups, eveningGroups, "\(game) must remain stable all day")
            XCTAssertEqual(morningGroups, [pool[0].candidates, pool[1].candidates, pool[2].candidates])

            let day1Groups = BrowseLandingArtwork.curatedGameCandidateGroups(for: game, on: day1, calendar: calendar)
            XCTAssertEqual(day1Groups, [pool[1].candidates, pool[2].candidates, pool[0].candidates])

            let day2Groups = BrowseLandingArtwork.curatedGameCandidateGroups(for: game, on: day2, calendar: calendar)
            XCTAssertEqual(day2Groups, [pool[2].candidates, pool[0].candidates, pool[1].candidates])

            let day3Groups = BrowseLandingArtwork.curatedGameCandidateGroups(for: game, on: day3, calendar: calendar)
            XCTAssertEqual(day3Groups, morningGroups)
        }
    }

    func testReleaseTitleSizingSteppedVariantsWithoutTruncation() {
        // 402 pt viewport, 24 pt margins -> 354 pt usable; ~170 pt copy width
        let twoWord = BrowseReleaseTitleSizing.selectFontSize(for: "Glorious Victors", availableWidth: 170)
        XCTAssertEqual(twoWord, .init(baseSize: 38, lineLimit: 2))

        let longer = BrowseReleaseTitleSizing.selectFontSize(for: "Prismatic Evolutions Super", availableWidth: 168)
        XCTAssertTrue([33, 28].contains(longer.baseSize) || longer.baseSize == 26)

        let extreme = BrowseReleaseTitleSizing.selectFontSize(
            for: "Universes Beyond Commander Anthology Chronicles Edition",
            availableWidth: 168
        )
        XCTAssertEqual(extreme.baseSize, BrowseReleaseTitleSizing.fallbackSize)
        XCTAssertNil(extreme.lineLimit)
    }

    private func makeSet(
        game: CardGame,
        id: String,
        name: String,
        code: String,
        cardCount: Int? = 100,
        logoURL: URL? = nil,
        symbolURL: URL? = nil
    ) -> CatalogSet {
        CatalogSet(
            catalogID: CatalogSetID(game: game, providerID: id),
            name: name,
            code: code,
            logoURL: logoURL,
            symbolURL: symbolURL,
            cardCount: cardCount,
            releaseDate: .now,
            sortRank: 1
        )
    }

    private func makeRow(
        id: String,
        game: CardGame,
        quantity: Int,
        dateAdded: Date,
        itemKind: CollectionItemKind = .rawCard,
        highImageURL: URL? = nil
    ) -> CollectionRow {
        CollectionRow(
            id: id,
            game: game,
            name: id,
            setCode: "SET",
            setName: "Set",
            setReleaseOrder: 1,
            cardNumber: "1",
            variantID: nil,
            variantLabel: nil,
            quantity: quantity,
            dateAdded: dateAdded,
            price: .unknown,
            itemKind: itemKind,
            highImageURL: highImageURL
        )
    }
}
