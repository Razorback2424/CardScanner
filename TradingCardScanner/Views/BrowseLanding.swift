import SwiftUI
import UIKit

/// Visual tokens and responsive geometry for the editorial Browse landing screen.
/// Colors stay local to the landing components so destinations and sheets keep
/// their native system appearance.
struct BrowseLandingStyle {
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast
    let displayScale: CGFloat

    var isDark: Bool { colorScheme == .dark }
    var isHighContrast: Bool { contrast == .increased }

    var canvas: Color {
        isDark
            ? Color(red: 0x0D / 255, green: 0x0D / 255, blue: 0x0F / 255)
            : Color(red: 0xFA / 255, green: 0xF7 / 255, blue: 0xF1 / 255)
    }

    var displaySerif: Color {
        isDark
            ? Color(red: 0xF7 / 255, green: 0xF0 / 255, blue: 0xE4 / 255)
            : Color(red: 0x19 / 255, green: 0x19 / 255, blue: 0x18 / 255)
    }

    var primaryText: Color {
        isDark
            ? Color(red: 0xF2 / 255, green: 0xF2 / 255, blue: 0xF4 / 255)
            : Color(red: 0x19 / 255, green: 0x19 / 255, blue: 0x18 / 255)
    }

    var secondaryText: Color {
        if isDark {
            return isHighContrast
                ? Color(red: 0xCE / 255, green: 0xCE / 255, blue: 0xD4 / 255)
                : Color(red: 0xB0 / 255, green: 0xB0 / 255, blue: 0xB7 / 255)
        }
        return isHighContrast
            ? Color(red: 0x3F / 255, green: 0x3E / 255, blue: 0x42 / 255)
            : Color(red: 0x5E / 255, green: 0x5D / 255, blue: 0x60 / 255)
    }

    var gearTint: Color {
        if isDark {
            return isHighContrast
                ? Color(red: 0xD2 / 255, green: 0xD2 / 255, blue: 0xD6 / 255)
                : Color(red: 0xB8 / 255, green: 0xB8 / 255, blue: 0xBC / 255)
        }
        return secondaryText
    }

    var searchBackground: Color {
        isDark
            ? Color(red: 0x20 / 255, green: 0x20 / 255, blue: 0x23 / 255)
            : Color(red: 0xEB / 255, green: 0xE8 / 255, blue: 0xE3 / 255)
    }

    var searchBorder: Color {
        if isDark {
            return .white.opacity(isHighContrast ? 0.22 : 0.08)
        }
        return isHighContrast
            ? Color(red: 0xA8 / 255, green: 0xA3 / 255, blue: 0x9C / 255)
            : Color(red: 0xD8 / 255, green: 0xD4 / 255, blue: 0xCE / 255)
    }

    var searchPrompt: Color {
        if isDark {
            return isHighContrast
                ? Color(red: 0xD4 / 255, green: 0xD4 / 255, blue: 0xDA / 255)
                : Color(red: 0xB9 / 255, green: 0xB9 / 255, blue: 0xBF / 255)
        }
        return secondaryText
    }

    var searchTypedText: Color {
        isDark
            ? Color(red: 0xF3 / 255, green: 0xF3 / 255, blue: 0xF5 / 255)
            : primaryText
    }

    var separatorColor: Color {
        if isDark {
            return .white.opacity(isHighContrast ? 0.28 : 0.16)
        }
        return isHighContrast
            ? Color(red: 0xB4 / 255, green: 0xAF / 255, blue: 0xA8 / 255)
            : Color(red: 0xD8 / 255, green: 0xD4 / 255, blue: 0xCE / 255)
    }

    var separatorThickness: CGFloat {
        1.0 / max(displayScale, 1.0)
    }

    var newReleaseDot: Color {
        Color(red: 0xBE / 255, green: 0x50 / 255, blue: 0x36 / 255)
    }

    var activeIndicator: Color { displaySerif }

    var inactiveIndicator: Color {
        isDark
            ? .white.opacity(isHighContrast ? 0.42 : 0.28)
            : .black.opacity(isHighContrast ? 0.36 : 0.20)
    }

    var progressTrack: Color {
        isDark ? .white.opacity(0.14) : .black.opacity(0.10)
    }

    var progressFill: Color {
        displaySerif.opacity(isDark ? 0.72 : 0.78)
    }

    var skeletonFill: Color {
        isDark
            ? Color(red: 0x1A / 255, green: 0x1A / 255, blue: 0x1D / 255)
            : Color(red: 0xEE / 255, green: 0xEA / 255, blue: 0xE4 / 255)
    }

    var cardSilhouetteFill: Color {
        isDark
            ? Color(red: 0x1B / 255, green: 0x1B / 255, blue: 0x1F / 255)
            : Color(red: 0xE3 / 255, green: 0xDF / 255, blue: 0xD8 / 255)
    }

    var cardSilhouetteBorder: Color {
        isDark
            ? .white.opacity(isHighContrast ? 0.22 : 0.09)
            : .black.opacity(isHighContrast ? 0.20 : 0.08)
    }

    var editorialCardBackground: Color {
        isDark
            ? Color(red: 0x15 / 255, green: 0x15 / 255, blue: 0x18 / 255)
            : Color(red: 0xF3 / 255, green: 0xEF / 255, blue: 0xE7 / 255)
    }

    var editorialCardBorder: Color {
        if isDark {
            return .white.opacity(isHighContrast ? 0.22 : 0.10)
        }
        return isHighContrast
            ? Color(red: 0xB4 / 255, green: 0xAF / 255, blue: 0xA8 / 255)
            : Color(red: 0xDD / 255, green: 0xD8 / 255, blue: 0xCF / 255)
    }

    var calloutBackground: Color {
        isDark
            ? Color(red: 0x18 / 255, green: 0x18 / 255, blue: 0x1C / 255)
            : Color(red: 0xEF / 255, green: 0xEA / 255, blue: 0xE0 / 255)
    }

    func mountBackground(for game: CardGame?) -> Color {
        guard let game else {
            return isDark
                ? Color(red: 0x24 / 255, green: 0x24 / 255, blue: 0x26 / 255)
                : Color(red: 0xE8 / 255, green: 0xE7 / 255, blue: 0xE4 / 255)
        }
        return mountBackground(for: game)
    }

    func mountBackground(for game: CardGame) -> Color {
        if isDark {
            switch game {
            case .magic:
                return Color(red: 0x2B / 255, green: 0x24 / 255, blue: 0x21 / 255)
            case .pokemon:
                return Color(red: 0x21 / 255, green: 0x25 / 255, blue: 0x2A / 255)
            case .onePiece:
                return Color(red: 0x29 / 255, green: 0x26 / 255, blue: 0x23 / 255)
            case .lorcana:
                return Color(red: 0x26 / 255, green: 0x24 / 255, blue: 0x2A / 255)
            case .yuGiOh:
                return Color(red: 0x22 / 255, green: 0x28 / 255, blue: 0x27 / 255)
            default:
                return Color(red: 0x24 / 255, green: 0x24 / 255, blue: 0x26 / 255)
            }
        }
        switch game {
        case .magic:
            return Color(red: 0xEC / 255, green: 0xE6 / 255, blue: 0xE1 / 255)
        case .pokemon:
            return Color(red: 0xE4 / 255, green: 0xE8 / 255, blue: 0xED / 255)
        case .onePiece:
            return Color(red: 0xEB / 255, green: 0xE7 / 255, blue: 0xE2 / 255)
        case .lorcana:
            return Color(red: 0xE8 / 255, green: 0xE5 / 255, blue: 0xEC / 255)
        case .yuGiOh:
            return Color(red: 0xE3 / 255, green: 0xE9 / 255, blue: 0xE7 / 255)
        default:
            return Color(red: 0xE8 / 255, green: 0xE7 / 255, blue: 0xE4 / 255)
        }
    }

    static func horizontalInset(forContainerWidth width: CGFloat) -> CGFloat {
        width > 0 && width < 375 ? 18 : 24
    }

    static func galleryColumnCount(usableWidth: CGFloat, dynamicTypeSize: DynamicTypeSize) -> Int {
        if usableWidth < 320 || dynamicTypeSize.isAccessibilitySize {
            return 1
        }
        if usableWidth >= 600 {
            return 3
        }
        return 2
    }

    static func stacksHeroVertically(usableWidth: CGFloat, dynamicTypeSize: DynamicTypeSize) -> Bool {
        usableWidth < 320 || dynamicTypeSize.isAccessibilitySize
    }
}

/// Pure, single-pass game ranking for the Browse gallery.
enum BrowseLandingRanking {
    static func rankedGames(_ games: [CardGame], rows: [CollectionRow]) -> [CardGame] {
        var quantities: [CardGame: Int] = [:]
        for row in rows where row.quantity > 0 && row.itemKind.countsTowardSetCompletion {
            quantities[row.game, default: 0] += row.quantity
        }
        return games.enumerated().sorted { lhs, rhs in
            let leftQty = quantities[lhs.element, default: 0]
            let rightQty = quantities[rhs.element, default: 0]
            if leftQty != rightQty {
                return leftQty > rightQty
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}

/// Preserves the user's currently visible release page across directory updates.
enum BrowseLandingSelection {
    static func reconcile(selectedID: String?, sets: [CatalogSet]) -> String? {
        if let selectedID, sets.contains(where: { $0.id == selectedID }) {
            return selectedID
        }
        return sets.first?.id
    }
}

/// Pure formatting and accessibility copy for the Browse landing screen.
enum BrowseLandingCopy {
    static func releaseMetadata(for set: CatalogSet) -> String? {
        let codePart: String? = (set.game == .magic || set.code.isEmpty) ? nil : set.code
        let countPart: String? = set.cardCount.map { countLabel($0, singular: "card", plural: "cards") }
        let parts = [codePart, countPart].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func releaseProgressText(for completion: SetCompletion) -> String? {
        guard completion.owned > 0 else { return nil }
        if let total = completion.total {
            return "\(completion.owned) of \(total) \(completion.unit)"
        }
        return "\(completion.owned) owned"
    }

    static func gameCompactCount(setCount: Int, ownedQuantity: Int) -> String {
        let setsText = "\(setCount.formatted(.number)) \(setCount == 1 ? "set" : "sets")"
        let ownedText = "\(ownedQuantity.formatted(.number)) owned"
        return "\(setsText) · \(ownedText)"
    }

    static func gameFallbackInitial(for game: CardGame) -> String {
        game.label.trimmingCharacters(in: .whitespacesAndNewlines)
            .first
            .map { String($0).uppercased() } ?? ""
    }

    static func releaseAccessibilityLabel(
        set: CatalogSet,
        completion: SetCompletion,
        showsNewBadge: Bool,
        isArtworkUnavailable: Bool,
        pageIndex: Int,
        pageCount: Int
    ) -> String {
        var parts: [String] = []
        parts.append(showsNewBadge ? "New release" : "Recent set")
        parts.append(set.name)
        parts.append(set.game.label)
        if set.game != .magic, !set.code.isEmpty {
            parts.append("set code \(set.code)")
        }
        if let count = set.cardCount {
            parts.append(countLabel(count, singular: "card", plural: "cards"))
        }
        if let notice = set.collectionAvailabilityNotice, !notice.isEmpty {
            parts.append(notice)
        }
        if set.physicalPrintingIDs?.isEmpty != true, completion.owned > 0 {
            if let total = completion.total {
                parts.append("\(completion.owned) of \(total) \(completion.unit) collected")
            } else {
                parts.append("\(completion.owned) collected")
            }
        }
        if isArtworkUnavailable {
            parts.append("artwork unavailable")
        }
        if pageCount > 1 {
            parts.append("page \(pageIndex + 1) of \(pageCount)")
        }
        return parts.joined(separator: ", ")
    }
}

/// Pure artwork resolution for the Browse landing hero and game tiles.
/// Deriving full-card Scryfall URLs opens zero shards and makes zero network requests.
enum BrowseLandingArtwork {
    static let gameTileCardAngle = 7.0

    /// The largest tilted card that fits its mount whole. Scryfall's image
    /// terms forbid cropping off the artist and copyright line at the bottom.
    static func gameTileCardSize(mountHeight: CGFloat) -> CGSize {
        let angle = gameTileCardAngle * .pi / 180
        let aspect: CGFloat = 0.727
        let width = mountHeight * 0.88 / (sin(angle) + cos(angle) / aspect)
        return CGSize(width: width, height: width / aspect)
    }

    /// Converts trusted local-format Scryfall `art_crop` hints into `normal`
    /// full-card URLs, leaving existing full-card URLs intact and rejecting
    /// malformed crop inputs.
    static func magicFullCardURL(from url: URL) -> URL? {
        let components = url.pathComponents
        let isArtCropPath = (components.count > 1 && components[1] == "art_crop") || components.contains("art_crop")
        guard isArtCropPath else {
            return url
        }

        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "cards.scryfall.io",
              url.port == nil,
              url.user == nil,
              url.password == nil,
              url.fragment == nil,
              components.count == 6,
              components[1] == "art_crop" else {
            return nil
        }

        let face = components[2]
        let first = components[3]
        let second = components[4]
        let filename = components[5]
        guard filename.hasSuffix(".jpg") else { return nil }
        let id = String(filename.dropLast(4))
        guard first == String(id.prefix(1)),
              second == String(id.dropFirst().prefix(1)),
              let stamp = url.query,
              let expectedCrop = MagicCatalogV2.Artwork.imageURL(id: id, size: "art_crop", face: face, stamp: stamp),
              expectedCrop == url else {
            return nil
        }
        return MagicCatalogV2.Artwork.imageURL(id: id, size: "normal", face: face, stamp: stamp)
    }

    /// Upgrades low-resolution thumbnail hints to sharper full-card images
    /// while retaining the original hint as an automatic fallback.
    static func highResolutionReleaseCandidates(
        from rawURL: URL,
        game: CardGame
    ) -> [PokemonArtworkFallbacks.Candidate] {
        if game == .magic {
            return magicFullCardURL(from: rawURL).map { [.remote($0)] } ?? []
        }

        if rawURL.host?.lowercased() == "tcgplayer-cdn.tcgplayer.com",
           rawURL.absoluteString.contains("_200w.jpg"),
           let upgraded = URL(string: rawURL.absoluteString.replacingOccurrences(of: "_200w.jpg", with: "_in_1000x1000.jpg")) {
            return [.remote(upgraded), .remote(rawURL)]
        }

        if rawURL.host?.lowercased() == "assets.tcgdex.net" {
            let last = rawURL.lastPathComponent
            if last == "low.png" || last == "low.webp",
               let upgraded = URL(string: rawURL.absoluteString.replacingOccurrences(of: "/low.", with: "/high.")) {
                return [.remote(upgraded), .remote(rawURL)]
            }
        }

        return [.remote(rawURL)]
    }

    /// Member-only candidate chains for one release set. Never falls back to logos,
    /// symbols, or unrelated owned cards.
    static func releaseCandidateGroups(
        for set: CatalogSet,
        magicCardURLs: [URL] = []
    ) -> [[PokemonArtworkFallbacks.Candidate]] {
        var groups: [[PokemonArtworkFallbacks.Candidate]] = []
        var seenPrimaryURLs: Set<URL> = []

        func appendURL(_ rawURL: URL) {
            let candidates = highResolutionReleaseCandidates(from: rawURL, game: set.game)
            guard let first = candidates.first,
                  case let .remote(primaryURL) = first,
                  seenPrimaryURLs.insert(primaryURL).inserted else { return }
            groups.append(candidates)
        }

        if let hints = set.artworkFallbackURLs, !hints.isEmpty {
            for hint in hints {
                appendURL(hint)
            }
        }

        if groups.isEmpty, set.game == .magic {
            for url in magicCardURLs {
                appendURL(url)
            }
        }

        if groups.isEmpty, set.game == .pokemon, let cardArtwork = set.cardArtwork {
            for key in cardArtwork.keys.sorted() {
                guard groups.count < 3 else { break }
                guard let entry = cardArtwork[key] else { continue }
                var cardChain: [PokemonArtworkFallbacks.Candidate] = []
                for raw in [entry.imageURL, entry.thumbnailURL] {
                    guard let url = URL(string: raw), seenPrimaryURLs.insert(url).inserted else { continue }
                    cardChain.append(.remote(url))
                }
                if !cardChain.isEmpty {
                    groups.append(cardChain)
                }
            }
        }

        return groups
    }

    struct CuratedGameCard: Equatable, Sendable {
        let game: CardGame
        let providerID: String
        let setID: String
        let collectorNumber: String
        let name: String
        let candidateURLs: [URL]

        var candidates: [PokemonArtworkFallbacks.Candidate] {
            candidateURLs.map { .remote($0) }
        }
    }

    /// Explicitly curated, priority-ordered English signature card pools resolved
    /// to internal catalog identifiers.
    static let curatedPools: [CardGame: [CuratedGameCard]] = [
        .pokemon: [
            CuratedGameCard(
                game: .pokemon,
                providerID: "sv03.5-025",
                setID: "sv03.5",
                collectorNumber: "025",
                name: "Pikachu",
                candidateURLs: [
                    URL(string: "https://assets.tcgdex.net/en/sv/sv03.5/025/high.png")!,
                    URL(string: "https://assets.tcgdex.net/en/sv/sv03.5/025/low.png")!
                ]
            ),
            CuratedGameCard(
                game: .pokemon,
                providerID: "sv03.5-199",
                setID: "sv03.5",
                collectorNumber: "199",
                name: "Charizard ex",
                candidateURLs: [
                    URL(string: "https://assets.tcgdex.net/en/sv/sv03.5/199/high.png")!,
                    URL(string: "https://assets.tcgdex.net/en/sv/sv03.5/199/low.png")!
                ]
            ),
            CuratedGameCard(
                game: .pokemon,
                providerID: "sv03.5-170",
                setID: "sv03.5",
                collectorNumber: "170",
                name: "Squirtle",
                candidateURLs: [
                    URL(string: "https://assets.tcgdex.net/en/sv/sv03.5/170/high.png")!,
                    URL(string: "https://assets.tcgdex.net/en/sv/sv03.5/170/low.png")!
                ]
            )
        ],
        .magic: [
            CuratedGameCard(
                game: .magic,
                providerID: "7b78eb49-bd68-47e6-90a3-83ec2eeb4312",
                setID: "dmr",
                collectorNumber: "135",
                name: "Shivan Dragon",
                candidateURLs: [
                    MagicCatalogV2.Artwork.imageURL(
                        id: "7b78eb49-bd68-47e6-90a3-83ec2eeb4312",
                        size: "normal",
                        face: "front",
                        stamp: "1783918456"
                    )!
                ]
            ),
            CuratedGameCard(
                game: .magic,
                providerID: "4a2e428c-dd25-484c-bbc8-2d6ce10ef42c",
                setID: "2ed",
                collectorNumber: "233",
                name: "Black Lotus",
                candidateURLs: [
                    MagicCatalogV2.Artwork.imageURL(
                        id: "4a2e428c-dd25-484c-bbc8-2d6ce10ef42c",
                        size: "normal",
                        face: "front",
                        stamp: "1783948539"
                    )!
                ]
            ),
            CuratedGameCard(
                game: .magic,
                providerID: "b56b9131-4f7e-4912-ba47-63ed82f21d1b",
                setID: "dom",
                collectorNumber: "33",
                name: "Serra Angel",
                candidateURLs: [
                    MagicCatalogV2.Artwork.imageURL(
                        id: "b56b9131-4f7e-4912-ba47-63ed82f21d1b",
                        size: "normal",
                        face: "front",
                        stamp: "1783935034"
                    )!
                ]
            )
        ],
        .onePiece: [
            CuratedGameCard(
                game: .onePiece,
                providerID: "6199D312-F474-583D-B107-80CD56FC74BE",
                setID: "product:op01-romance-dawn-2022",
                collectorNumber: "OP01-016",
                name: "Nami",
                candidateURLs: [
                    URL(string: "https://en.onepiece-cardgame.com/images/cardlist/card/OP01-016_p1.png?261016")!
                ]
            ),
            CuratedGameCard(
                game: .onePiece,
                providerID: "CBE11463-8088-55DC-8CA7-5272112B6219",
                setID: "product:op01-romance-dawn-2022",
                collectorNumber: "OP01-024",
                name: "Monkey.D.Luffy",
                candidateURLs: [
                    URL(string: "https://en.onepiece-cardgame.com/images/cardlist/card/OP01-024_p1.png?261016")!
                ]
            ),
            CuratedGameCard(
                game: .onePiece,
                providerID: "2E2BAADB-6A42-513B-8CD3-DFB014EFCD16",
                setID: "product:op01-romance-dawn-2022",
                collectorNumber: "OP01-025",
                name: "Roronoa Zoro",
                candidateURLs: [
                    URL(string: "https://en.onepiece-cardgame.com/images/cardlist/card/OP01-025_p1.png?261016")!
                ]
            )
        ],
        .yuGiOh: [
            CuratedGameCard(
                game: .yuGiOh,
                providerID: "9d0cdee1-2136-3fd9-885e-2f8fd2dbc7ac",
                setID: "lob",
                collectorNumber: "LOB-001",
                name: "Blue-Eyes White Dragon",
                candidateURLs: [
                    URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/21792_in_1000x1000.jpg")!,
                    URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/21792_200w.jpg")!
                ]
            ),
            CuratedGameCard(
                game: .yuGiOh,
                providerID: "9606e7db-23a4-34de-8044-cdf31a6e17bc",
                setID: "lob",
                collectorNumber: "LOB-005",
                name: "Dark Magician",
                candidateURLs: [
                    URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/21876_in_1000x1000.jpg")!,
                    URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/21876_200w.jpg")!
                ]
            ),
            CuratedGameCard(
                game: .yuGiOh,
                providerID: "f2e06c83-07a8-3add-85b5-031eebc19408",
                setID: "lob",
                collectorNumber: "LOB-070",
                name: "Red-Eyes B. Dragon",
                candidateURLs: [
                    URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/22341_in_1000x1000.jpg")!,
                    URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/22341_200w.jpg")!
                ]
            )
        ],
        .lorcana: [
            CuratedGameCard(
                game: .lorcana,
                providerID: "lorcanajson:en:115",
                setID: "1",
                collectorNumber: "115",
                name: "Mickey Mouse - Brave Little Tailor",
                candidateURLs: [
                    URL(string: "https://api.lorcana.ravensburger.com/images/en/set1/115_f65680bc6fbc8461a090d81a4e60f3080aa2bca8.jpg")!
                ]
            ),
            CuratedGameCard(
                game: .lorcana,
                providerID: "lorcanajson:en:207",
                setID: "1",
                collectorNumber: "207",
                name: "Elsa - Spirit of Winter",
                candidateURLs: [
                    URL(string: "https://api.lorcana.ravensburger.com/images/en/set1/207_f7f97a6f31c8a2bdcf13a332f37aed5d45cde3ba.jpg")!
                ]
            ),
            CuratedGameCard(
                game: .lorcana,
                providerID: "lorcanajson:en:206",
                setID: "1",
                collectorNumber: "206",
                name: "Stitch - Carefree Surfer",
                candidateURLs: [
                    URL(string: "https://api.lorcana.ravensburger.com/images/en/set1/206_c4f0836a59df166d34c1464971e6736c8678c784.jpg")!
                ]
            )
        ]
    ]

    /// Deterministic daily rotation across each game's curated pool, anchored on
    /// 2026-12-13 so the signature first card leads on day 0 and rotates once
    /// per calendar day with fallbacks strictly inside the approved pool.
    static func curatedGameCandidateGroups(
        for game: CardGame,
        on date: Date = .now,
        calendar: Calendar = .current
    ) -> [[PokemonArtworkFallbacks.Candidate]] {
        guard let pool = curatedPools[game], !pool.isEmpty else { return [] }
        let anchorComponents = DateComponents(year: 2026, month: 12, day: 13)
        let anchorDate = calendar.date(from: anchorComponents) ?? date
        let anchorDayStart = calendar.startOfDay(for: anchorDate)
        let targetDayStart = calendar.startOfDay(for: date)
        let dayOffset = calendar.dateComponents([.day], from: anchorDayStart, to: targetDayStart).day ?? 0
        let startIndex = ((dayOffset % pool.count) + pool.count) % pool.count
        return (0..<pool.count).map { offset in
            pool[(startIndex + offset) % pool.count].candidates
        }
    }
}

/// Deterministic serif size selector that guarantees at most two lines without
/// mid-word breaks or truncation before falling back to 26 pt wrapping.
enum BrowseReleaseTitleSizing {
    struct Variant: Equatable {
        let baseSize: CGFloat
        let lineLimit: Int?
    }

    private static let candidateSizes: [CGFloat] = [38, 33, 28]
    static let fallbackSize: CGFloat = 26

    static func selectFontSize(
        for title: String,
        availableWidth: CGFloat,
        scaleFactor: CGFloat = 1.0
    ) -> Variant {
        guard availableWidth > 20, !title.isEmpty else {
            return Variant(baseSize: fallbackSize, lineLimit: nil)
        }
        let scale = max(scaleFactor, 0.5)
        for baseSize in candidateSizes {
            let scaledSize = baseSize * scale
            if fitsTwoLinesWithoutTruncation(
                title: title,
                fontSize: scaledSize,
                tracking: -1.0,
                availableWidth: availableWidth
            ) {
                return Variant(baseSize: baseSize, lineLimit: 2)
            }
        }
        return Variant(baseSize: fallbackSize, lineLimit: nil)
    }

    static func serifFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = base.fontDescriptor.withDesign(.serif) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return base
    }

    private static func fitsTwoLinesWithoutTruncation(
        title: String,
        fontSize: CGFloat,
        tracking: CGFloat,
        availableWidth: CGFloat
    ) -> Bool {
        let font = serifFont(size: fontSize, weight: .heavy)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineHeightMultiple = 0.90

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: tracking,
            .paragraphStyle: paragraph
        ]

        // Reject any candidate whose single longest word exceeds the available width.
        let words = title.split(whereSeparator: { $0.isWhitespace })
        for word in words {
            let wordWidth = ceil((String(word) as NSString).size(withAttributes: attributes).width)
            if wordWidth > availableWidth - 0.5 {
                return false
            }
        }

        let bounding = (title as NSString).boundingRect(
            with: CGSize(width: availableWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes,
            context: nil
        )
        let twoLineCeiling = ceil(font.lineHeight * 2.08)
        return ceil(bounding.height) <= twoLineCeiling
    }
}

/// Displays one physical card's candidate chain at a time, advancing to the next
/// card only when the current card terminally fails, and rendering a neutral
/// printed-card silhouette while loading or when unavailable.
struct BrowseCardImage: View {
    let candidateGroups: [[PokemonArtworkFallbacks.Candidate]]
    let fallbackLabel: String
    let style: BrowseLandingStyle
    var onAvailabilityChange: ((Bool) -> Void)? = nil

    @State private var groupIndex = 0
    @State private var phase: CatalogImageLoadPhase = .idle

    private var currentCandidates: [PokemonArtworkFallbacks.Candidate] {
        guard candidateGroups.indices.contains(groupIndex) else { return [] }
        return candidateGroups[groupIndex]
    }

    private var isExhausted: Bool {
        candidateGroups.isEmpty || groupIndex >= candidateGroups.count
    }

    private var isLoaded: Bool {
        !currentCandidates.isEmpty && phase == .loaded
    }

    var body: some View {
        ZStack {
            PrintedCardShape()
                .fill(style.cardSilhouetteFill)
                .overlay {
                    PrintedCardShape()
                        .stroke(style.cardSilhouetteBorder, lineWidth: 0.75)
                }
                .opacity(isLoaded ? 0 : 1)

            if isExhausted {
                if !fallbackLabel.isEmpty {
                    Text(fallbackLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(style.secondaryText.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 8)
                }
            } else {
                CatalogCachedImage(
                    candidates: currentCandidates,
                    targetPixelSize: 720,
                    showsPlaceholder: false,
                    contentMode: .fit,
                    onPhaseChange: handlePhaseChange
                )
                .clipShape(PrintedCardShape())
                .opacity(isLoaded ? 1 : 0)
            }
        }
        .aspectRatio(0.727, contentMode: .fit)
        .onChange(of: candidateGroups) { old, new in
            // Later fallbacks may arrive after the image on screen has loaded.
            // Its own chain is unchanged, so it would never report loaded again.
            if old.indices.contains(groupIndex), new.indices.contains(groupIndex),
               old[groupIndex] == new[groupIndex] { return }
            groupIndex = 0
            phase = .idle
            reportAvailability()
        }
        .onAppear {
            reportAvailability()
        }
    }

    private func handlePhaseChange(_ newPhase: CatalogImageLoadPhase) {
        phase = newPhase
        if newPhase == .failed {
            if groupIndex + 1 < candidateGroups.count {
                groupIndex += 1
                phase = .idle
            } else {
                groupIndex = candidateGroups.count
            }
        }
        reportAvailability()
    }

    private func reportAvailability() {
        onAvailabilityChange?(!isExhausted)
    }
}

/// Horizontal paged hero showcase for up to three eligible releases.
struct BrowseReleasePager: View {
    let sets: [CatalogSet]
    let showsNewBadges: Bool
    let catalog: any BrowseCatalogProviding
    let catalogRevision: Int
    let completionForSet: (CatalogSet) -> SetCompletion
    let usableWidth: CGFloat
    let style: BrowseLandingStyle
    @Binding var selectedSetID: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unavailableSetIDs: Set<String> = []
    @State private var magicArtworkBySet: [CatalogSetID: [URL]] = [:]

    var body: some View {
        let activeID = BrowseLandingSelection.reconcile(selectedID: selectedSetID, sets: sets)
        if sets.count <= 1, let single = sets.first {
            pageView(for: single, index: 0, isActive: true)
                .onAppear { syncSelection(with: sets) }
                .onChange(of: sets.map(\.id)) { _, _ in syncSelection(with: sets) }
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(sets.enumerated()), id: \.element.id) { index, set in
                        let isActive = set.id == activeID
                        pageView(for: set, index: index, isActive: isActive)
                            .containerRelativeFrame(.horizontal)
                            .id(set.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $selectedSetID)
            .onAppear { syncSelection(with: sets) }
            .onChange(of: sets.map(\.id)) { _, _ in syncSelection(with: sets) }
        }
    }

    @ViewBuilder
    private func pageView(for set: CatalogSet, index: Int, isActive: Bool) -> some View {
        let completion = completionForSet(set)
        let isUnavailable = unavailableSetIDs.contains(set.id)
        let magicURLs = magicArtworkBySet[set.catalogID] ?? []
        let candidateGroups = BrowseLandingArtwork.releaseCandidateGroups(for: set, magicCardURLs: magicURLs)
        let needsMagicArtwork = set.game == .magic && (set.artworkFallbackURLs ?? []).isEmpty

        NavigationLink(value: set) {
            BrowseReleasePage(
                set: set,
                completion: completion,
                showsNewBadge: showsNewBadges,
                candidateGroups: candidateGroups,
                pageIndex: index,
                pageCount: sets.count,
                usableWidth: usableWidth,
                style: style,
                onAvailabilityChange: { available in
                    if available {
                        unavailableSetIDs.remove(set.id)
                    } else {
                        unavailableSetIDs.insert(set.id)
                    }
                }
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(!isActive)
        .accessibilityLabel(
            BrowseLandingCopy.releaseAccessibilityLabel(
                set: set,
                completion: completion,
                showsNewBadge: showsNewBadges,
                isArtworkUnavailable: isUnavailable,
                pageIndex: index,
                pageCount: sets.count
            )
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAdjustableAction { direction in
            guard sets.count > 1 else { return }
            let targetIndex: Int
            switch direction {
            case .increment:
                targetIndex = min(index + 1, sets.count - 1)
            case .decrement:
                targetIndex = max(index - 1, 0)
            @unknown default:
                return
            }
            let targetID = sets[targetIndex].id
            if reduceMotion {
                selectedSetID = targetID
            } else {
                withAnimation(.easeInOut(duration: 0.25)) {
                    selectedSetID = targetID
                }
            }
        }
        .task(id: ReleaseArtworkTaskID(setID: set.catalogID, revision: catalogRevision, enabled: needsMagicArtwork)) {
            guard needsMagicArtwork else { return }
            let urls = (try? await catalog.artwork(for: set).cardURLs) ?? []
            guard !Task.isCancelled, !urls.isEmpty else { return }
            magicArtworkBySet[set.catalogID] = urls
        }
    }

    private func syncSelection(with currentSets: [CatalogSet]) {
        let reconciled = BrowseLandingSelection.reconcile(selectedID: selectedSetID, sets: currentSets)
        if selectedSetID != reconciled {
            selectedSetID = reconciled
        }
    }

    private struct ReleaseArtworkTaskID: Equatable {
        let setID: CatalogSetID
        let revision: Int
        let enabled: Bool
    }
}

/// One editorial hero page: left-aligned serif copy paired with a +7° physical card.
struct BrowseReleasePage: View {
    let set: CatalogSet
    let completion: SetCompletion
    let showsNewBadge: Bool
    let candidateGroups: [[PokemonArtworkFallbacks.Candidate]]
    let pageIndex: Int
    let pageCount: Int
    let usableWidth: CGFloat
    let style: BrowseLandingStyle
    let onAvailabilityChange: (Bool) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var serifScaleMetric: CGFloat = 38
    @ScaledMetric(relativeTo: .caption2) private var eyebrowSize: CGFloat = 10.5
    @ScaledMetric(relativeTo: .body) private var gameLabelSize: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var metadataSize: CGFloat = 13

    private var serifScaleFactor: CGFloat {
        serifScaleMetric / 38.0
    }

    private var stacksVertically: Bool {
        BrowseLandingStyle.stacksHeroVertically(usableWidth: usableWidth, dynamicTypeSize: dynamicTypeSize)
    }

    private var cardWidth: CGFloat {
        if stacksVertically {
            return min(usableWidth * 0.44, 140)
        }
        return min(usableWidth * 0.355, 156)
    }

    private var cardHeight: CGFloat {
        cardWidth / 0.727
    }

    /// Bounding box for a card of `(cardWidth, cardHeight)` rotated by +7°.
    private var rotatedCardSize: CGSize {
        let angle = 7.0 * .pi / 180.0
        let cosA = cos(angle)
        let sinA = sin(angle)
        return CGSize(
            width: ceil(cardWidth * cosA + cardHeight * sinA),
            height: ceil(cardWidth * sinA + cardHeight * cosA)
        )
    }

    private var copyAvailableWidth: CGFloat {
        if stacksVertically {
            return max(usableWidth, 120)
        }
        let reservedForCard = rotatedCardSize.width + 20 // 12 pt min gap + 8 pt right shadow breathing room
        return max(usableWidth - reservedForCard, 120)
    }

    var body: some View {
        if stacksVertically {
            VStack(alignment: .leading, spacing: 18) {
                copyColumn
                cardView
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .center, spacing: 12) {
                copyColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
                cardView
                    .padding(.trailing, 8)
                    .padding(.vertical, 6)
            }
            .frame(minHeight: 196, alignment: .center)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var copyColumn: some View {
        let titleVariant = BrowseReleaseTitleSizing.selectFontSize(
            for: set.name,
            availableWidth: copyAvailableWidth,
            scaleFactor: serifScaleFactor
        )
        let titleFontSize = titleVariant.baseSize * serifScaleFactor
        let metadata = BrowseLandingCopy.releaseMetadata(for: set)
        let progressText = set.physicalPrintingIDs?.isEmpty == true
            ? nil
            : BrowseLandingCopy.releaseProgressText(for: completion)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                if showsNewBadge {
                    Circle()
                        .fill(style.newReleaseDot)
                        .frame(width: 7, height: 7)
                }
                Text(showsNewBadge ? "NEW RELEASE" : "RECENT SET")
                    .font(.system(size: eyebrowSize, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(1)
            }

            Spacer().frame(height: 10)

            Text(set.name)
                .font(.system(size: titleFontSize, weight: .heavy, design: .serif))
                .tracking(-1.0)
                .lineSpacing(-round(titleFontSize * 0.21))
                .foregroundStyle(style.displaySerif)
                .multilineTextAlignment(.leading)
                .lineLimit(titleVariant.lineLimit)
                .fixedSize(horizontal: false, vertical: true)

            Spacer().frame(height: 9)

            Text(set.game.label)
                .font(.system(size: gameLabelSize, weight: .medium))
                .foregroundStyle(style.primaryText)
                .lineLimit(1)

            if let metadata {
                Spacer().frame(height: 4)
                Text(metadata)
                    .font(.system(size: metadataSize, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(2)
            }

            if let notice = set.collectionAvailabilityNotice, !notice.isEmpty {
                Spacer().frame(height: 4)
                Text(notice)
                    .font(.system(size: metadataSize, weight: .regular))
                    .foregroundStyle(style.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let progressText {
                Spacer().frame(height: 6)
                VStack(alignment: .leading, spacing: 4) {
                    Text(progressText)
                        .font(.system(size: metadataSize, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(style.secondaryText)
                    if let fraction = completion.fraction {
                        GeometryReader { proxy in
                            let clamped = min(max(fraction, 0), 1)
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(style.progressTrack)
                                Capsule()
                                    .fill(style.progressFill)
                                    .frame(width: proxy.size.width * clamped)
                            }
                        }
                        .frame(maxWidth: 150)
                        .frame(height: 2.5)
                    }
                }
            }

            if pageCount > 1 {
                Spacer().frame(height: 16)
                HStack(spacing: 8) {
                    ForEach(0..<pageCount, id: \.self) { index in
                        if index == pageIndex {
                            Capsule()
                                .fill(style.activeIndicator)
                                .frame(width: 16, height: 5)
                        } else {
                            Circle()
                                .fill(style.inactiveIndicator)
                                .frame(width: 5, height: 5)
                        }
                    }
                }
                .accessibilityHidden(true)
            }
        }
    }

    private var cardView: some View {
        let bounds = rotatedCardSize
        return BrowseCardImage(
            candidateGroups: candidateGroups,
            fallbackLabel: set.code.isEmpty ? BrowseLandingCopy.gameFallbackInitial(for: set.game) : set.code,
            style: style,
            onAvailabilityChange: onAvailabilityChange
        )
        .frame(width: cardWidth, height: cardHeight)
        .rotationEffect(.degrees(7))
        .shadow(color: .black.opacity(style.isDark ? 0.32 : 0.18), radius: 6, x: 0, y: 5)
        .frame(width: bounds.width, height: bounds.height)
        .accessibilityHidden(true)
    }
}

/// Same-size matte skeleton shown while directories are still loading with no cache.
struct BrowseReleaseSkeleton: View {
    let usableWidth: CGFloat
    let style: BrowseLandingStyle

    private var cardWidth: CGFloat { min(usableWidth * 0.355, 156) }
    private var cardHeight: CGFloat { cardWidth / 0.727 }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Capsule()
                    .fill(style.skeletonFill)
                    .frame(width: 96, height: 10)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(style.skeletonFill)
                    .frame(width: min(usableWidth * 0.42, 168), height: 34)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(style.skeletonFill)
                    .frame(width: min(usableWidth * 0.34, 136), height: 34)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(style.skeletonFill)
                    .frame(width: 112, height: 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            PrintedCardShape()
                .fill(style.skeletonFill)
                .frame(width: cardWidth, height: cardHeight)
                .rotationEffect(.degrees(7))
                .padding(.trailing, 8)
                .padding(.vertical, 6)
        }
        .frame(minHeight: 196, alignment: .center)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading recent sets")
    }
}

/// Two-column (or responsive) editorial game gallery tile.
struct BrowseGameTile: View {
    let summary: CatalogGameSummary
    let style: BrowseLandingStyle

    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var subtitleSize: CGFloat = 13

    @State private var isArtworkAvailable = true

    private var candidateGroups: [[PokemonArtworkFallbacks.Candidate]] {
        BrowseLandingArtwork.curatedGameCandidateGroups(for: summary.game)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            mountView
            Spacer().frame(height: 6)
            Text(summary.game.label)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
            Spacer().frame(height: 3)
            Text(BrowseLandingCopy.gameCompactCount(
                setCount: summary.setCount,
                ownedQuantity: summary.ownedCardQuantity
            ))
            .font(.system(size: subtitleSize, weight: .regular))
            .monospacedDigit()
            .foregroundStyle(style.secondaryText)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
    }

    private var mountView: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(style.mountBackground(for: summary.game))
            .aspectRatio(1.0 / 0.94, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let mountWidth = proxy.size.width
                    let mountHeight = proxy.size.height
                    let cardSize = BrowseLandingArtwork.gameTileCardSize(mountHeight: mountHeight)

                    BrowseCardImage(
                        candidateGroups: candidateGroups,
                        fallbackLabel: BrowseLandingCopy.gameFallbackInitial(for: summary.game),
                        style: style,
                        onAvailabilityChange: { isArtworkAvailable = $0 }
                    )
                    .frame(width: cardSize.width, height: cardSize.height)
                    .rotationEffect(.degrees(BrowseLandingArtwork.gameTileCardAngle))
                    .shadow(color: .black.opacity(style.isDark ? 0.34 : 0.16), radius: 7, x: 0, y: 4)
                    .position(x: mountWidth * 0.5, y: mountHeight * 0.5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .accessibilityHidden(true)
    }

    private var accessibilityLabel: String {
        let availability = isArtworkAvailable ? "" : ", artwork unavailable"
        return "\(summary.game.label), \(summary.subtitle)\(availability)"
    }
}

/// Geometry-matched loading tile for a game whose set directory is still loading.
struct BrowseGameLoadingTile: View {
    let game: CardGame
    let style: BrowseLandingStyle

    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var subtitleSize: CGFloat = 13

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(style.mountBackground(for: game))
                .aspectRatio(1.0 / 0.94, contentMode: .fit)
                .overlay {
                    ProgressView()
                        .tint(style.secondaryText)
                }
            Spacer().frame(height: 6)
            Text(game.label)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
            Spacer().frame(height: 3)
            Text("Loading sets…")
                .font(.system(size: subtitleSize, weight: .regular))
                .foregroundStyle(style.secondaryText)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Geometry-matched error tile preserving retry for a failed game directory.
struct BrowseGameErrorTile: View {
    let game: CardGame
    let error: String
    let style: BrowseLandingStyle
    let onRetry: () -> Void

    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .footnote) private var subtitleSize: CGFloat = 13

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(style.mountBackground(for: game))
                .aspectRatio(1.0 / 0.94, contentMode: .fit)
                .overlay {
                    VStack(spacing: 8) {
                        Text(error)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(style.secondaryText)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 12)
                        Button("Retry", action: onRetry)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(style.displaySerif)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 32)
                            .background(style.searchBackground, in: Capsule())
                    }
                }
            Spacer().frame(height: 6)
            Text("Couldn't load \(game.label) sets")
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(style.primaryText)
                .lineLimit(2)
            Spacer().frame(height: 3)
            Text("Tap retry to reload")
                .font(.system(size: subtitleSize, weight: .regular))
                .foregroundStyle(style.secondaryText)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
