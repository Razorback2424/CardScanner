import Foundation

/// Display metadata keyed by the exact provider printing. The bundled index
/// backfills installed catalogs and never supplies card identity or authority.
struct CatalogIllustrators: Decodable, Sendable {
    private let names: [String]
    private let sets: [String: [String: [Int]]]

    private static let pokemon = load("pokemon")
    private static let magic = load("magic")

    static func supports(_ game: CardGame) -> Bool {
        game == .pokemon || game == .magic
    }

    static func bundled(for game: CardGame) -> Self? {
        switch game {
        case .pokemon: pokemon
        case .magic: magic
        default: nil
        }
    }

    static func names(for game: CardGame, in setIDs: Set<String>,
                      loadPokemonNames: @Sendable () async -> [String],
                      loadMagic: @Sendable () async -> MagicCatalogV2?) async -> [String] {
        if game == .magic, let catalog = await loadMagic() {
            return await catalog.illustratorNames(in: setIDs)
        }
        let bundledNames = bundled(for: game)?.names(in: setIDs) ?? []
        return game == .pokemon ? bundledNames + (await loadPokemonNames()) : bundledNames
    }

    func credits(providerID: String, setID: String) -> [String] {
        (sets[setID.lowercased()]?[providerID.lowercased()] ?? []).compactMap {
            names.indices.contains($0) ? names[$0] : nil
        }
    }

    func names(in setIDs: Set<String>) -> [String] {
        var indices: Set<Int> = []
        for setID in setIDs {
            guard let cards = sets[setID.lowercased()] else { continue }
            for credits in cards.values { indices.formUnion(credits) }
        }
        return indices.compactMap { names.indices.contains($0) ? names[$0] : nil }.sorted {
            let order = $0.localizedStandardCompare($1)
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
    }

    /// Search only the sets with an artist match, keeping Magic's printing
    /// shards lazy even for a catalog-wide query.
    func matchingSets(_ normalizedQuery: String, in setIDs: Set<String>) -> Set<String> {
        guard !normalizedQuery.isEmpty else { return [] }
        let matchingNames = Set(names.indices.filter { CardNameSearch.normalize(names[$0]).contains(normalizedQuery) })
        guard !matchingNames.isEmpty else { return [] }
        return Set(setIDs.filter { id in
            sets[id]?.values.contains { credits in credits.contains(where: matchingNames.contains) } == true
        })
    }

    static func cleaned(_ credits: [String?]) -> [String] {
        var seen: Set<String> = []
        return credits.compactMap { raw in
            guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, seen.insert(CardNameSearch.normalize(value)).inserted else { return nil }
            return value
        }
    }

    static func matches(_ normalizedQuery: String, credits: [String]) -> Bool {
        normalizedQuery.count >= 2 && credits.contains { CardNameSearch.normalize($0).contains(normalizedQuery) }
    }

    static func scryfallNames(_ artist: String?, artistIDs: [String]?) -> [String] {
        guard let artist else { return [] }
        let parts = artist.components(separatedBy: " & ")
        let individualNames = cleaned(parts.map(Optional.some))
        return individualNames.count == artistIDs?.count ? individualNames : cleaned([artist])
    }

    private static func load(_ game: String) -> Self? {
        guard let url = Bundle.main.url(forResource: game, withExtension: "deflate", subdirectory: "CatalogIllustrators"),
              let bytes = try? Data(contentsOf: url), bytes.count > 4 else { return nil }
        let size = bytes.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...16_000_000).contains(size),
              let decoded = try? MagicCatalogV2Seed.inflateShard(Data(bytes.dropFirst(4)), expectedSize: size) else {
            return nil
        }
        return try? JSONDecoder().decode(Self.self, from: decoded)
    }
}
