import Foundation

protocol SealedBrowseProviding: Sendable {
    func searchSealedProducts(
        game: CardGame,
        setID: String?,
        query: String?,
        offset: Int
    ) async throws -> MarketCatalogPage<SealedProductSummary>

    func sealedSets(game: CardGame) async throws -> [SealedSetSummary]
}

/// The stable v1 API: raw singles, sealed products, and batch pricing.
///
/// Sealed products are not a separate endpoint. They live in the same `/cards`
/// dataset with `condition: "Sealed"`, which is why one batch path serves both
/// and why a booster box refreshes through exactly the machinery a single does.
struct JustTCGV1Client: Sendable, SealedBrowseProviding {
    static let apiVersion = "v1"

    private struct SealedFallbackKey: Hashable, Sendable {
        let game: CardGame
        let query: String
    }

    private final class SealedFallbackState: @unchecked Sendable {
        private let lock = NSLock()
        private var anchors: [SealedFallbackKey: String] = [:]

        func anchor(for key: SealedFallbackKey) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return anchors[key]
        }

        func setAnchor(_ anchor: String?, for key: SealedFallbackKey) {
            lock.lock()
            defer { lock.unlock() }
            if let anchor {
                anchors[key] = anchor
            } else {
                anchors.removeValue(forKey: key)
            }
        }
    }

    private let transport: JustTCGTransport
    private let lorcanaSealedProvider: @Sendable () async throws -> any SealedBrowseProviding
    private let fallbackState = SealedFallbackState()

    init(
        transport: JustTCGTransport,
        lorcanaSealedProvider: @escaping @Sendable () async throws -> any SealedBrowseProviding = JustTCGV1Client.defaultLorcanaSealedProvider
    ) {
        self.transport = transport
        self.lorcanaSealedProvider = lorcanaSealedProvider
    }

    static func defaultLorcanaSealedProvider() async throws -> any SealedBrowseProviding {
        try resolveLorcanaSealedProvider()
    }

    static func resolveLorcanaSealedProvider(
        v2Seed: () throws -> LorcanaDiscoveryCatalog = { try LorcanaCatalogV2Seed.main.get().catalog },
        legacyBundled: () throws -> LorcanaDiscoveryCatalog = { try LorcanaDiscoveryCatalog.bundled.get() }
    ) throws -> any SealedBrowseProviding {
        do {
            return try v2Seed()
        } catch {
            return try legacyBundled()
        }
    }

    // MARK: - Batch pricing

    /// Price many variants with one HTTP request.
    ///
    /// This is the whole point of the refactor: a batch of twenty costs one
    /// request against the daily allowance, not twenty. Callers must chunk to
    /// `JustTCGQuota.batchSize` — this asserts rather than silently truncating,
    /// because a silently dropped tail becomes prices that never refresh.
    func batchCards(
        _ lookups: [JustTCGBatchLookup],
        updatedAfter: Date? = nil,
        includePriceHistory: Bool = false,
        lane: JustTCGRequestLane = .background
    ) async throws -> JustTCGBatchResponse {
        precondition(
            lookups.count <= JustTCGQuota.batchSize,
            "Batch of \(lookups.count) exceeds the plan's \(JustTCGQuota.batchSize)-item limit"
        )
        guard !lookups.isEmpty else { return JustTCGBatchResponse(data: [], metadata: nil) }

        let request = JustTCGBatchRequest(
            items: lookups,
            includePriceHistory: includePriceHistory,
            updatedAfter: updatedAfter
        )
        return try await transport.post(
            "v1/cards",
            query: request.queryItems,
            body: request,
            lane: lane,
            as: JustTCGBatchResponse.self
        )
    }

    // MARK: - Sealed discovery

    func searchSealedProducts(
        game: CardGame,
        setID: String?,
        query: String?,
        offset: Int
    ) async throws -> MarketCatalogPage<SealedProductSummary> {
        try await searchSealedProducts(
            game: game,
            setID: setID,
            query: query,
            offset: offset,
            limit: JustTCGQuota.maximumPageSize
        )
    }

    /// Sets that actually contain sealed inventory.
    ///
    /// Filtered on the vendor's own `sealed_count`, and grouped the vendor's own
    /// way. Mapping their set groupings onto TCGdex or Scryfall set identities
    /// is unreliable, and a wrong mapping shows the user the wrong products —
    /// so sealed browse deliberately uses their directory as published.
    func sealedSets(game: CardGame) async throws -> [SealedSetSummary] {
        if game == .lorcana { return try await lorcanaSealedProvider().sealedSets(game: game) }
        let response: SetsResponse = try await transport.get(
            "v1/sets",
            query: [("game", try Self.gameSlug(for: game))],
            lane: .interactive
        )
        return response.data.compactMap { set in
            guard let id = set.id, let count = set.sealedCount, count > 0 else { return nil }
            return SealedSetSummary(
                id: id,
                name: set.name ?? id,
                sealedCount: count,
                game: game,
                releaseDate: set.releaseDate
            )
        }
    }

    /// Sealed products, by set or by free text.
    ///
    /// Interactive lane: this only ever runs because someone opened a set or
    /// pressed Search, and it should not be blocked by a background refresh
    /// having spent the day's allowance.
    func searchSealedProducts(
        game: CardGame,
        setID: String? = nil,
        query: String? = nil,
        offset: Int = 0,
        limit: Int = JustTCGQuota.maximumPageSize
    ) async throws -> MarketCatalogPage<SealedProductSummary> {
        if game == .lorcana {
            return try await lorcanaSealedProvider().searchSealedProducts(
                game: game, setID: setID, query: query, offset: offset)
        }
        guard setID == nil, let query else {
            return try await sealedProductPage(game: game, setID: setID, query: query, offset: offset, limit: limit)
        }
        let normalized = CardNameSearch.normalize(query)
        let fallbackKey = SealedFallbackKey(game: game, query: query)
        if offset > 0, let anchor = fallbackState.anchor(for: fallbackKey) {
            return try await fallbackSealedPage(
                game: game,
                fallbackKey: fallbackKey,
                anchor: anchor,
                normalized: normalized,
                startOffset: offset,
                limit: limit,
                emptyFallback: nil
            )
        }
        let page = try await sealedProductPage(game: game, setID: nil, query: query, offset: offset, limit: limit)
        guard offset == 0 else { return page }
        fallbackState.setAnchor(nil, for: fallbackKey)
        guard let anchor = Self.sealedSearchAnchor(
            for: query,
            normalized: normalized,
            primaryIsEmpty: page.items.isEmpty
        ) else {
            return page
        }

        // Recover punctuation misses while keeping the fallback query and its
        // continuation together across pages. Apply the full-query filter to
        // every fallback page and retain the empty primary page if the first
        // fallback request fails.
        return try await fallbackSealedPage(
            game: game,
            fallbackKey: fallbackKey,
            anchor: anchor,
            normalized: normalized,
            startOffset: 0,
            limit: limit,
            emptyFallback: page
        )
    }

    private func fallbackSealedPage(
        game: CardGame,
        fallbackKey: SealedFallbackKey,
        anchor: String,
        normalized: String,
        startOffset: Int,
        limit: Int,
        emptyFallback: MarketCatalogPage<SealedProductSummary>?
    ) async throws -> MarketCatalogPage<SealedProductSummary> {
        let maxFallbackPages = 10
        var currentOffset = startOffset
        var matches: [SealedProductSummary] = []
        var seen: Set<String> = []
        var lastHasMore = false
        var lastNextOffset = startOffset
        var pagesFetched = 0

        while pagesFetched < maxFallbackPages {
            let supplemental: MarketCatalogPage<SealedProductSummary>
            do {
                supplemental = try await sealedProductPage(
                    game: game, setID: nil, query: anchor, offset: currentOffset, limit: limit
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw error
            } catch {
                if pagesFetched == 0 {
                    if let emptyFallback { return emptyFallback }
                    throw error
                }
                lastHasMore = false
                break
            }
            try Task.checkCancellation()
            pagesFetched += 1
            for item in supplemental.items where
                CardNameSearch.matches(name: item.name, normalizedQuery: normalized) && seen.insert(item.id).inserted {
                matches.append(item)
            }
            let (nextOffset, overflow) = supplemental.offset.addingReportingOverflow(supplemental.limit)
            let canAdvance = supplemental.hasMore && !overflow && supplemental.limit > 0 && nextOffset > currentOffset
            lastHasMore = canAdvance
            lastNextOffset = canAdvance ? nextOffset : currentOffset
            if !matches.isEmpty || !canAdvance { break }
            currentOffset = nextOffset
        }

        fallbackState.setAnchor(lastHasMore ? anchor : nil, for: fallbackKey)
        if matches.isEmpty, let emptyFallback, !lastHasMore {
            return emptyFallback
        }
        let baseTotal = emptyFallback?.total ?? 0
        let resultLimit = lastHasMore ? max(lastNextOffset - startOffset, 1) : max(emptyFallback?.limit ?? limit, 1)
        return MarketCatalogPage(
            items: matches,
            total: max(baseTotal, matches.count),
            offset: startOffset,
            limit: resultLimit,
            hasMore: lastHasMore
        )
    }

    private static func sealedSearchAnchor(
        for query: String,
        normalized: String,
        primaryIsEmpty: Bool
    ) -> String? {
        guard primaryIsEmpty else { return nil }
        let words = normalized.split(separator: " ")
        // A trailing s may be a possessive with the apostrophe omitted.
        if !query.contains("'"),
           let index = words.firstIndex(where: { $0.count >= 2 && $0.allSatisfy(\.isLetter) && $0.hasSuffix("s") }) {
            var rewritten = words.map(String.init)
            rewritten[index] = String(words[index].dropLast()) + "'s"
            return rewritten.joined(separator: " ")
        }
        // A comma, dash or similar separator may interrupt the provider's
        // phrase search. Try one word and verify the whole phrase locally.
        guard words.count > 1 else { return nil }
        let alphabetic = words.filter { $0.count >= 3 && $0.allSatisfy(\.isLetter) }
        return alphabetic.max(by: { $0.count < $1.count }).map(String.init)
    }

    private func sealedProductPage(
        game: CardGame, setID: String?, query: String?, offset: Int, limit: Int
    ) async throws -> MarketCatalogPage<SealedProductSummary> {
        var parameters: [(String, String)] = [
            ("game", try Self.gameSlug(for: game)),
            // Verified against the live API: this genuinely filters, and the
            // returned variants carry condition "Sealed" and nothing else.
            ("condition", "Sealed"),
            ("limit", String(limit)),
            ("offset", String(offset))
        ]
        if let setID { parameters.append(("set", setID)) }
        if let query, !query.isEmpty { parameters.append(("q", query)) }

        let response: CardsResponse = try await transport.get(
            "v1/cards",
            query: parameters,
            lane: .interactive
        )

        let items = response.data.compactMap { card -> SealedProductSummary? in
            guard let id = card.uuid ?? card.id else { return nil }
            guard let sealed = (card.variants ?? []).first(where: \.isSealed) else {
                return nil
            }
            return SealedProductSummary(
                id: id,
                name: card.name ?? id,
                // The display name, not the slug — `Legendary Treasures`
                // rather than `legendary-treasures-pokemon`.
                setName: card.setName ?? card.set,
                variantID: sealed.variantId,
                // Dollars. Verified: fractional sealed prices exist, so these
                // are not cents.
                marketPriceUSD: sealed.marketPriceUSD,
                updatedAt: sealed.updatedAt,
                // JustTCG already supplies the canonical TCGplayer product ID.
                // Keep the CDN convention isolated here so a provider-supplied
                // image URL can replace it without touching models or views.
                imageURL: Self.productImageURL(tcgplayerID: card.tcgplayerId),
                tcgplayerProductID: card.tcgplayerId,
                retrievedAt: sealed.staleAsOf ?? .now
            )
        }
        return MarketCatalogPage(
            items: items,
            total: response.meta?.total ?? items.count,
            offset: response.meta?.offset ?? offset,
            limit: response.meta?.limit ?? limit,
            hasMore: response.meta?.hasMore ?? false
        )
    }

    static func productImageURL(tcgplayerID: String?) -> URL? {
        guard let id = tcgplayerID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty,
              id.allSatisfy({ $0.isNumber }) else { return nil }
        // TCGplayer's canonical product CDN. The 400-point asset is large enough
        // for the collection/detail surfaces without making a scrolling grid
        // decode many 1000px gateway responses at once.
        return URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/\(id)_400w.jpg")
    }

    /// Rewrites the gateway URL used by older app builds to the direct CDN.
    /// This is intentionally local: an existing sealed collection should not
    /// spend a metered API request merely to repair a URL whose product id it
    /// already contains.
    static func migratedProductImageURL(from storedURL: String?) -> URL? {
        guard let storedURL,
              let legacy = URL(string: storedURL),
              legacy.host?.lowercased() == "product-images.tcgplayer.com" else {
            return nil
        }
        let filename = legacy.deletingPathExtension().lastPathComponent
        return productImageURL(tcgplayerID: filename)
    }

    // MARK: - Games

    /// The vendor's game slugs, verified against their live `/games` listing.
    static func gameSlug(for game: CardGame) throws -> String {
        switch game {
        case .pokemon: return "pokemon"
        case .magic: return "magic-the-gathering"
        case .onePiece: return "one-piece-card-game"
        default: throw CardGameSupportError.unsupportedGame(game)
        }
    }

    /// Japanese printings are a separate product line rather than a locale.
    static func gameSlug(for game: CardGame, isJapanese: Bool) throws -> String {
        if game == .pokemon, isJapanese { return "pokemon-japan" }
        return try gameSlug(for: game)
    }

    // MARK: - Wire format

    private struct SetsResponse: Decodable {
        let data: [SetPayload]
        let metadata: JustTCGQuotaMetadata?

        enum CodingKeys: String, CodingKey {
            case data
            case metadata = "_metadata"
        }
    }

    private struct SetPayload: Decodable {
        let id: String?
        let name: String?
        let sealedCount: Int?
        let releaseDate: Date?

        enum CodingKeys: String, CodingKey {
            case id, name
            case sealedCount = "sealed_count"
            case releaseDate = "release_date"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(String.self, forKey: .id)
            name = try container.decodeIfPresent(String.self, forKey: .name)
            sealedCount = try container.decodeIfPresent(Int.self, forKey: .sealedCount)
            releaseDate = Self.parseDate(
                try container.decodeIfPresent(String.self, forKey: .releaseDate)
            )
        }

        private static func parseDate(_ value: String?) -> Date? {
            guard let value, !value.isEmpty else { return nil }

            let isoFormatter = ISO8601DateFormatter()
            isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = isoFormatter.date(from: value) { return date }

            isoFormatter.formatOptions = [.withInternetDateTime]
            if let date = isoFormatter.date(from: value) { return date }

            let dayFormatter = DateFormatter()
            dayFormatter.calendar = Calendar(identifier: .gregorian)
            dayFormatter.locale = Locale(identifier: "en_US_POSIX")
            dayFormatter.timeZone = TimeZone(secondsFromGMT: 0)
            dayFormatter.dateFormat = "yyyy-MM-dd"
            return dayFormatter.date(from: value)
        }
    }

    private struct CardsResponse: Decodable {
        let data: [JustTCGCard]
        let meta: JustTCGListMeta?
        let metadata: JustTCGQuotaMetadata?

        enum CodingKeys: String, CodingKey {
            case data, meta
            case metadata = "_metadata"
        }
    }
}
