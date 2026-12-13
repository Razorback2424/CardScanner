import CryptoKit
import Foundation

/// Magic Browse from the local v2 catalog (Stage 4, PR 4.7). Sets, set pages
/// and name search need no network request. Scryfall still serves prices and
/// images, so a local card carries no price until one is checked.
///
/// Order is explicit because Scryfall documents no tie order within a set:
/// release date, newest first, then collector number in natural order, then
/// Scryfall ID.
struct MagicLocalBrowse: Sendable {
    static let pageSize = 175

    let catalog: MagicCatalogV2

    /// Changes with every revision, so a cursor from another one is refused.
    var generation: String {
        "magic-v2:\(catalog.manifest.payload.revision):\(catalog.manifest.manifestEnvelopeSHA256)"
    }

    /// The Browse-eligible sets. Each carries its tile artwork, so the set grid
    /// never opens a set shard or searches Scryfall for art.
    func sets() async -> [CatalogSet] {
        let artwork = await catalog.artworkBySet()
        return catalog.registry.browseSets.map { set in
            var set = set
            set.artworkFallbackURLs = artwork[set.providerID.lowercased()] ?? []
            return set
        }
    }

    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        let (browseSet, cards) = try await orderedCards(in: set)
        let scope = "set:" + browseSet.providerID.lowercased()
        let position = try position(from: cursor, scope: scope)
        guard position.count == 1, position[0] == 0 || position[0] < cards.count else {
            throw CatalogLookupError.staleCatalog
        }
        let start = position[0], end = min(start + Self.pageSize, cards.count)
        // Only the page's cards become summaries.
        return .init(items: cards[start..<end].map { BrowseCatalog.magicSummary($0, in: browseSet) },
                     nextCursor: end < cards.count ? try encode([end], scope: scope) : nil)
    }

    func allCards(in set: CatalogSet) async throws -> [CatalogCardSummary] {
        let (browseSet, cards) = try await orderedCards(in: set)
        return cards.map { BrowseCatalog.magicSummary($0, in: browseSet) }
    }

    private func orderedCards(in set: CatalogSet) async throws -> (CatalogSet, [ScryfallCard]) {
        guard let browseSet = browseSet(set.providerID) else { throw BrowseCatalogError.unknownSet }
        try Task.checkCancellation()
        return (browseSet, Self.ordered(try await catalog.cards(inSet: browseSet.providerID)))
    }

    /// Card, face and illustrator names containing the normalized query, plus fast
    /// collector-number lookup (`<set> <number>`, `<set>/<number>`, or a bare
    /// number when set filters are active). Ordered with exact collector-number
    /// hits first, then Oracle name hits by name and newest set first. A page
    /// holds at most `pageSize` cards and opens only the sets it shows.
    func search(normalized query: String, rawQuery: String? = nil, setIDs: Set<CatalogSetID>, cursor: String?) async throws
        -> CatalogPage<CatalogCardSummary> {
        let selected = Set(setIDs.filter { $0.game == .magic }.map { $0.providerID.lowercased() })
        let sets = Dictionary(catalog.registry.browseSets.map { ($0.providerID.lowercased(), $0) },
                              uniquingKeysWith: { first, _ in first })
        guard selected.allSatisfy({ sets[$0] != nil }) else { throw BrowseCatalogError.unknownSet }
        let raw = (rawQuery ?? query).trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = "search:" + ([query, raw] + selected.sorted()).map { "\($0.utf8.count):\($0)" }.joined()
        let resumed = try position(from: cursor, scope: scope)
        let numberMatches = try await collectorNumberMatches(rawQuery: raw, sets: sets, selected: selected)
        let numberMatchIDs = Set(numberMatches.map(\.id))
        let hits = await catalog.browseSearch(query)
        let selectedCodes = selected.isEmpty ? Set(sets.keys) : selected
        let artistCodes = await catalog.illustratorSets(matching: query, in: selectedCodes)
            .compactMap { sets[$0] }.sorted(by: Self.newestSetFirst)
        guard cursor == nil || (resumed.count == 3 && (resumed[0] < hits.count
              || resumed[0] == hits.count && resumed[1] < artistCodes.count)) else {
            throw CatalogLookupError.staleCatalog
        }
        // The position is an Oracle hit, one of its sets, and a printing there.
        var hit = resumed[0], setOffset = resumed.count == 3 ? resumed[1] : 0
        var printing = resumed.count == 3 ? resumed[2] : 0
        var items: [CatalogCardSummary] = cursor == nil ? Array(numberMatches.prefix(Self.pageSize)) : []
        while hit < hits.count {
            let codes = hits[hit].setCodes
                .compactMap { sets[$0] }
                .filter { selected.isEmpty || selected.contains($0.providerID.lowercased()) }
                .sorted(by: Self.newestSetFirst)
            while setOffset < codes.count {
                if items.count >= Self.pageSize {
                    return .init(items: items, nextCursor: try encode([hit, setOffset, printing], scope: scope))
                }
                try Task.checkCancellation()
                let set = codes[setOffset]
                let printings = Self.ordered(try await catalog.cards(inSet: set.providerID,
                                                                     oracleID: hits[hit].oracleID))
                guard printing <= printings.count else { throw CatalogLookupError.staleCatalog }
                let end = min(printings.count, printing + Self.pageSize - items.count)
                for card in printings[printing..<end] {
                    let summary = BrowseCatalog.magicSummary(card, in: set)
                    if !numberMatchIDs.contains(summary.id) { items.append(summary) }
                }
                if end < printings.count {
                    printing = end
                } else {
                    printing = 0
                    setOffset += 1
                }
            }
            hit += 1
            setOffset = 0
        }
        while setOffset < artistCodes.count {
            if items.count >= Self.pageSize {
                return .init(items: items, nextCursor: try encode([hits.count, setOffset, printing], scope: scope))
            }
            try Task.checkCancellation()
            let set = artistCodes[setOffset]
            let matches = try await catalog.cards(inSet: set.providerID).filter {
                CatalogIllustrators.matches(query, credits: $0.illustrators) && !$0.matchesCatalogName(query)
            }
            let printings = Self.ordered(matches)
            guard printing <= printings.count else { throw CatalogLookupError.staleCatalog }
            while printing < printings.count, items.count < Self.pageSize {
                let summary = BrowseCatalog.magicSummary(printings[printing], in: set)
                if !numberMatchIDs.contains(summary.id) { items.append(summary) }
                printing += 1
            }
            if printing == printings.count {
                printing = 0
                setOffset += 1
            }
        }
        return .init(items: items, nextCursor: nil)
    }

    /// Fast collector-number lookup without scanning all 600+ set shards:
    /// - `<setCode> <number>`, `<setCode>/<number>`, or `<setCode> #<number>`
    ///   opens only that set shard;
    /// - a bare collector number (with optional leading `#`) opens only the
    ///   selected set filter shard(s).
    private func collectorNumberMatches(
        rawQuery: String,
        sets: [String: CatalogSet],
        selected: Set<String>
    ) async throws -> [CatalogCardSummary] {
        guard !rawQuery.isEmpty else { return [] }
        let tokens = rawQuery.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).map(String.init)
        func cleanedNumber(_ token: String) -> String? {
            let stripped = token.hasPrefix("#") ? String(token.dropFirst()) : token
            guard !stripped.isEmpty, stripped.unicodeScalars.contains(where: { CharacterSet.decimalDigits.contains($0) }) else {
                return nil
            }
            return stripped
        }
        if tokens.count == 2 {
            let code = tokens[0].lowercased()
            if let set = sets[code], selected.isEmpty || selected.contains(code), let number = cleanedNumber(tokens[1]) {
                try Task.checkCancellation()
                let cards = Self.ordered(try await catalog.cards(inSet: code, collectorNumber: number))
                return cards.map { BrowseCatalog.magicSummary($0, in: set) }
            }
        }
        if tokens.count == 1, !selected.isEmpty, let number = cleanedNumber(tokens[0]) {
            let targetSets = selected.compactMap { sets[$0] }.sorted(by: Self.newestSetFirst)
            var summaries: [CatalogCardSummary] = []
            for set in targetSets {
                try Task.checkCancellation()
                let cards = Self.ordered(try await catalog.cards(inSet: set.providerID, collectorNumber: number))
                summaries += cards.map { BrowseCatalog.magicSummary($0, in: set) }
            }
            return summaries
        }
        return []
    }

    /// The local printing behind a summary, for a detail view with no network.
    func card(for summary: CatalogCardSummary) async throws -> ScryfallCard? {
        guard browseSet(summary.setID.providerID) != nil else { return nil }
        return try await catalog.card(id: summary.providerID, inSet: summary.setID.providerID)
    }

    func browseSet(_ providerID: String) -> CatalogSet? {
        catalog.registry.browseSets.first { $0.providerID.caseInsensitiveCompare(providerID) == .orderedSame }
    }

    /// Each release date is parsed once, not on every comparison.
    static func ordered(_ cards: [ScryfallCard]) -> [ScryfallCard] {
        cards.map { ($0.releaseDate ?? .distantPast, $0) }
            .sorted { left, right in
                if left.0 != right.0 { return left.0 > right.0 }
                switch left.1.collectorNumber.compare(right.1.collectorNumber, options: [.numeric]) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: return left.1.id < right.1.id
                }
            }
            .map(\.1)
    }

    private static func newestSetFirst(_ left: CatalogSet, _ right: CatalogSet) -> Bool {
        let leftDate = left.releaseDate ?? .distantPast, rightDate = right.releaseDate ?? .distantPast
        if leftDate != rightDate { return leftDate > rightDate }
        return left.providerID < right.providerID
    }

    // MARK: Cursors

    private struct Cursor: Codable {
        let generation: String
        let scope: String
        let position: [Int]
    }

    private func position(from cursor: String?, scope: String) throws -> [Int] {
        guard let cursor else { return [0] }
        guard cursor.utf8.count <= 512, let bytes = Data(base64Encoded: cursor),
              let decoded = try? JSONDecoder().decode(Cursor.self, from: bytes),
              decoded.generation == generation, decoded.scope == fingerprint(scope),
              (1...3).contains(decoded.position.count), decoded.position.allSatisfy({ $0 >= 0 }) else {
            throw CatalogLookupError.staleCatalog
        }
        return decoded.position
    }

    private func encode(_ position: [Int], scope: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Cursor(generation: generation, scope: fingerprint(scope), position: position))
            .base64EncodedString()
    }

    private func fingerprint(_ scope: String) -> String {
        SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
