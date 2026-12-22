import XCTest
@testable import TradingCardScanner

final class EditorialFeatureTests: XCTestCase {
    func testBundledGuidesDecodeAndCrossReferencesAreValid() throws {
        let articles = try EditorialFeed.bundled().articles
        XCTAssertGreaterThanOrEqual(articles.count, 5)

        let ids = articles.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "Editorial article IDs must be unique")

        for article in articles {
            XCTAssertFalse(article.id.isEmpty)
            XCTAssertFalse(article.summary.title.isEmpty)
            XCTAssertFalse(article.summary.dek.isEmpty)
            XCTAssertGreaterThan(article.summary.readingMinutes, 0)
            XCTAssertFalse(article.blocks.isEmpty)
            XCTAssertEqual(Set(article.blocks.map(\.id)).count, article.blocks.count)

            for card in cards(in: article) {
                XCTAssertFalse(card.finishLabel.isEmpty, "\(card.name) must name its finish")
                XCTAssertFalse(card.candidateGroups.isEmpty, "\(card.name) has no usable artwork")
            }
            for relatedID in article.relatedArticleIDs {
                XCTAssertTrue(ids.contains(relatedID), "Missing related article ID: \(relatedID)")
                XCTAssertNotEqual(relatedID, article.id)
            }
        }
    }

    /// Every card and set a guide names must exist in the app's own catalogs
    /// under that exact identity, or its row shows no price, count or page.
    func testBundledGuideReferencesResolveInTheCatalog() async throws {
        let catalog = await CardGameRuntimeContainer.preparedAppDefaults().makeBrowseCatalog()
        let articles = try EditorialFeed.bundled().articles

        for article in articles {
            for card in cards(in: article) {
                let label = "\(article.id): \(card.name)"
                let setID = CatalogSetID(game: card.game, providerID: card.setID, pokemonPrintRun: card.printRun)
                let resolved = try? await card.catalogLookup.summary(in: catalog, setIDs: [setID])
                let summary = try XCTUnwrap(resolved, "\(label) is not in the catalog")
                XCTAssertEqual(summary.setID, setID, label)
                XCTAssertEqual(summary.name, card.name, label)
                XCTAssertEqual(summary.collectorNumber, card.collectorNumber, label)

                let set = try await catalog.sets(for: card.game).first { $0.catalogID == setID }
                let slots = try await catalog.completeLocalCards(in: XCTUnwrap(set, label)) ?? []
                let finishes = slots
                    .filter { $0.providerID.caseInsensitiveCompare(card.providerID) == .orderedSame }
                    .flatMap { slot in
                        [slot.masterSetVariant?.id].compactMap { $0 }
                            + (slot.verifiedBrowseFinishes?.map(\.id) ?? []) + (slot.magicFinishIDs ?? [])
                    }
                XCTAssertTrue(finishes.contains(card.variantID), "\(label) has \(finishes), not \(card.variantID)")
            }
            for reference in setReferences(in: article) {
                let sets = try await catalog.sets(for: reference.game)
                let set = try XCTUnwrap(sets.first { $0.catalogID == reference.catalogSetID },
                                        "\(article.id): no set \(reference.id)")
                if article.summary.relatedSetIDs.contains(reference) {
                    XCTAssertTrue(EditorialFeedFiltering.articles(matching: set, in: articles,
                        registry: catalog.gameRegistry).contains { $0.id == article.id })
                }
            }
        }
    }

    /// Release builds launch Lorcana from the v2 seed, not the catalog above.
    func testLorcanaGuideReferencesResolveInTheV2Seed() async throws {
        let catalog = try LorcanaCatalogV2Seed.load().catalog
        let cards = try EditorialFeed.bundled().articles.flatMap(cards(in:)).filter { $0.game == .lorcana }
        XCTAssertFalse(cards.isEmpty)
        for card in cards {
            let set = try await catalog.sets().first { $0.providerID == card.setID }
            let rows = try await catalog.completeLocalCards(in: XCTUnwrap(set)) ?? []
            let row = try XCTUnwrap(rows.first { $0.providerID == card.providerID }, card.name)
            XCTAssertEqual(row.name, card.name)
            XCTAssertEqual(row.verifiedBrowseFinishes?.contains { $0.id == card.variantID }, true, card.name)
        }
    }

    func testCapabilityGatingAndPersonalizedRanking() {
        let baseDate = Date(timeIntervalSince1970: 1_797_700_000)
        let pokemonArticle = makeArticle(id: "pkm-1", topic: .guide, game: .pokemon, publishedAt: baseDate)
        let magicArticle = makeArticle(id: "mtg-1", topic: .guide, game: .magic, publishedAt: baseDate.addingTimeInterval(60))
        let crossGame = makeArticle(id: "all-1", topic: .collecting, game: nil, publishedAt: baseDate.addingTimeInterval(120))
        let featuredOld = makeArticle(id: "pkm-feat", topic: .release, game: .pokemon, publishedAt: baseDate.addingTimeInterval(-3600), isFeatured: true)
        let all = [pokemonArticle, magicArticle, crossGame, featuredOld]

        let browsePokemonOnly = CardGameRegistry(descriptors: [
            CardGameDescriptor(
                game: .pokemon,
                displayName: "Pokémon",
                sortOrder: 0,
                capabilities: [.browse]
            )
        ])

        let supported = EditorialFeedFiltering.supportedArticles(all, registry: browsePokemonOnly)
        XCTAssertEqual(Set(supported.map(\.id)), ["pkm-1", "all-1", "pkm-feat"])

        let savedOnly = EditorialFeedFiltering.filter(
            all,
            savedOnly: true,
            savedIDs: ["all-1", "mtg-1"],
            registry: browsePokemonOnly
        )
        XCTAssertEqual(savedOnly.map(\.id), ["all-1"])

        let fullRegistry = CardGameRegistry(descriptors: [
            CardGameDescriptor(game: .pokemon, displayName: "Pokémon", sortOrder: 0, capabilities: [.browse]),
            CardGameDescriptor(game: .magic, displayName: "Magic", sortOrder: 1, capabilities: [.browse])
        ])
        let ranked = EditorialFeedFiltering.rankedForBrowse(
            all,
            rankedGames: [.magic, .pokemon],
            registry: fullRegistry
        )
        XCTAssertEqual(ranked.map(\.id), ["pkm-feat", "mtg-1", "pkm-1", "all-1"])
    }

    func testSetMatchingResolvesRelatedEditorialGuides() throws {
        let articles = try EditorialFeed.bundled().articles
        let registry = CardGameRegistry(descriptors: [
            CardGameDescriptor(game: .pokemon, displayName: "Pokémon", sortOrder: 0, capabilities: [.browse]),
            CardGameDescriptor(game: .magic, displayName: "Magic", sortOrder: 1, capabilities: [.browse])
        ])
        let set151 = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "sv03.5"),
            name: "151",
            code: "MEW",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 165,
            releaseDate: nil,
            sortRank: 0
        )
        let matching = EditorialFeedFiltering.articles(matching: set151, in: articles, registry: registry)
        XCTAssertEqual(matching.map(\.id), ["how-to-spot-a-cosmos-holo"])

        let wrongGameSameCode = CatalogSet(
            catalogID: CatalogSetID(game: .magic, providerID: "mew"),
            name: "Other",
            code: "MEW",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 1,
            releaseDate: nil,
            sortRank: 0
        )
        XCTAssertTrue(
            EditorialFeedFiltering.articles(matching: wrongGameSameCode, in: articles, registry: registry).isEmpty
        )
    }

    func testBookmarkStorePersistsAcrossInstances() {
        let suiteName = "EditorialFeatureTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storeA = EditorialBookmarkStore(defaults: defaults)
        XCTAssertTrue(storeA.load().isEmpty)
        storeA.save(["guide-b", "guide-a"])

        let storeB = EditorialBookmarkStore(defaults: defaults)
        XCTAssertEqual(storeB.load(), ["guide-a", "guide-b"])
    }

    @MainActor
    func testStoreLoadsBundledGuidesAndTogglesSaved() async {
        let suiteName = "EditorialStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = EditorialStore(bookmarks: EditorialBookmarkStore(defaults: defaults))
        XCTAssertTrue(store.articles.isEmpty)
        await store.loadIfNeeded()
        XCTAssertGreaterThanOrEqual(store.articles.count, 5)

        store.toggleSaved("guide-a")
        XCTAssertTrue(store.isSaved("guide-a"))
        XCTAssertEqual(EditorialBookmarkStore(defaults: defaults).load(), ["guide-a"])
        store.toggleSaved("guide-a")
        XCTAssertTrue(EditorialBookmarkStore(defaults: defaults).load().isEmpty)
    }

    func testSetMatchingDoesNotFalseMatchDifferentProviderSetIDWithSameCode() throws {
        let articles = try EditorialFeed.bundled().articles
        let registry = CardGameRegistry(descriptors: [
            CardGameDescriptor(game: .pokemon, displayName: "Pokémon", sortOrder: 0, capabilities: [.browse])
        ])
        let unrelatedSubset = CatalogSet(
            catalogID: CatalogSetID(game: .pokemon, providerID: "sv03.5-promo"),
            name: "151 Promo Subset",
            code: "MEW",
            logoURL: nil,
            symbolURL: nil,
            cardCount: 10,
            releaseDate: nil,
            sortRank: 0
        )
        XCTAssertTrue(
            EditorialFeedFiltering.articles(matching: unrelatedSubset, in: articles, registry: registry).isEmpty
        )
    }

    func testEditorialCopyFormattingAndFreshness() {
        let now = Date(timeIntervalSince1970: 1_797_700_000)
        let fresh = makeArticle(id: "fresh", topic: .guide, game: .pokemon, publishedAt: now.addingTimeInterval(-3 * 86_400)).summary
        let old = makeArticle(
            id: "old",
            topic: .collecting,
            game: nil,
            publishedAt: now.addingTimeInterval(-30 * 86_400),
            updatedAt: now.addingTimeInterval(-2 * 86_400)
        ).summary

        XCTAssertTrue(EditorialCopy.isFresh(fresh, now: now))
        XCTAssertFalse(EditorialCopy.isFresh(old, now: now))
        XCTAssertEqual(EditorialCopy.kicker(for: fresh), "GUIDE · POKÉMON")
        XCTAssertEqual(EditorialCopy.kicker(for: old), "COLLECTING")
        XCTAssertTrue(EditorialCopy.bylineMeta(for: old).contains("Updated "))
        XCTAssertFalse(EditorialCopy.bylineMeta(for: fresh).contains("Updated "))
    }

    private func cards(in article: EditorialArticle) -> [EditorialCardReference] {
        let embedded = article.blocks.compactMap { block -> EditorialCardReference? in
            if case let .card(_, reference) = block { reference } else { nil }
        }
        return [article.summary.coverCard].compactMap { $0 } + embedded + article.featuredCards
    }

    private func setReferences(in article: EditorialArticle) -> [EditorialSetReference] {
        article.summary.relatedSetIDs + article.blocks.compactMap { block in
            if case let .set(_, reference) = block { reference } else { nil }
        }
    }

    private func makeArticle(
        id: String,
        topic: EditorialTopic,
        game: CardGame?,
        publishedAt: Date,
        updatedAt: Date? = nil,
        isFeatured: Bool = false
    ) -> EditorialArticle {
        EditorialArticle(
            summary: EditorialArticleSummary(
                id: id,
                title: "Title \(id)",
                dek: "Summary \(id)",
                topic: topic,
                game: game,
                author: "ScanStash Editorial",
                publishedAt: publishedAt,
                updatedAt: updatedAt,
                readingMinutes: 4,
                isFeatured: isFeatured,
                coverCard: nil,
                coverImageURL: nil,
                relatedSetIDs: []
            ),
            blocks: [.paragraph(id: "p1", text: "Body")],
            featuredCards: [],
            relatedArticleIDs: []
        )
    }
}
