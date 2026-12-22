import Foundation

enum EditorialTopic: String, CaseIterable, Decodable, Hashable, Sendable, Identifiable {
    case guide, release, collecting, spotlight

    var id: Self { self }

    var label: String {
        switch self {
        case .guide: return "Guides"
        case .release: return "Set Releases"
        case .collecting: return "Collecting"
        case .spotlight: return "Spotlights"
        }
    }

    var kicker: String {
        switch self {
        case .guide: return "GUIDE"
        case .release: return "SET RELEASE"
        case .collecting: return "COLLECTING"
        case .spotlight: return "SPOTLIGHT"
        }
    }
}

/// Catalog-verified card printing reference embedded in an editorial article.
/// Prices and owned counts are always resolved live against ScanStash's catalog
/// and ownership index rather than baked into article prose. The finish is
/// required so a row never shows a price without saying what it is for.
struct EditorialCardReference: Decodable, Hashable, Sendable, Identifiable {
    let game: CardGame
    let providerID: String
    let setID: String
    let setCode: String
    let collectorNumber: String
    let name: String
    let setName: String
    let variantID: String
    let finishLabel: String
    let printRun: PokemonPrintRun?
    let artworkURLs: [URL]
    let caption: String?

    var id: String {
        [
            game.rawValue,
            providerID.lowercased(),
            variantID,
            printRun?.rawValue ?? ""
        ].joined(separator: "|")
    }

    var catalogLookup: CatalogDetailLookup {
        CatalogDetailLookup(
            game: game,
            providerID: providerID,
            printRun: printRun,
            name: name,
            setCode: setCode
        )
    }

    var metadataLine: String {
        var parts: [String] = []
        if !setName.isEmpty {
            parts.append(setName)
        } else if !setCode.isEmpty {
            parts.append(setCode.uppercased())
        }
        if !collectorNumber.isEmpty {
            parts.append("#\(collectorNumber)")
        }
        if !finishLabel.isEmpty {
            parts.append(finishLabel)
        }
        return parts.joined(separator: " · ")
    }

    var candidateGroups: [[PokemonArtworkFallbacks.Candidate]] {
        var seen: Set<URL> = []
        var groups: [[PokemonArtworkFallbacks.Candidate]] = []
        for url in artworkURLs {
            guard url.scheme?.lowercased() == "https",
                  url.host != nil else { continue }
            let candidates = BrowseLandingArtwork.highResolutionReleaseCandidates(from: url, game: game)
            guard let first = candidates.first,
                  case let .remote(primary) = first,
                  seen.insert(primary).inserted else { continue }
            groups.append(candidates)
        }
        return groups
    }
}

/// Catalog-verified set reference linked from an article or used to match
/// contextual guides inside `CatalogSetCardsView`.
struct EditorialSetReference: Decodable, Hashable, Sendable, Identifiable {
    let game: CardGame
    let providerSetID: String
    let code: String
    let name: String
    let caption: String?

    var id: String { "\(game.rawValue):\(providerSetID.lowercased())" }

    var catalogSetID: CatalogSetID {
        CatalogSetID(game: game, providerID: providerSetID)
    }
}

struct EditorialComparisonItem: Decodable, Hashable, Sendable, Identifiable {
    let id: String
    let label: String
    let detail: String
}

/// Structured native SwiftUI content blocks.
enum EditorialBlock: Decodable, Hashable, Sendable, Identifiable {
    case heading(id: String, text: String)
    case paragraph(id: String, text: String)
    case callout(id: String, title: String?, text: String)
    case checklist(id: String, title: String?, items: [String])
    case comparison(id: String, title: String?, left: EditorialComparisonItem, right: EditorialComparisonItem)
    case card(id: String, reference: EditorialCardReference)
    case set(id: String, reference: EditorialSetReference)

    var id: String {
        switch self {
        case let .heading(id, _),
             let .paragraph(id, _),
             let .callout(id, _, _),
             let .checklist(id, _, _),
             let .comparison(id, _, _, _),
             let .card(id, _),
             let .set(id, _):
            return id
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, text, title, items, left, right, cardRef, setRef
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "heading":
            self = .heading(id: id, text: try container.decode(String.self, forKey: .text))
        case "paragraph":
            self = .paragraph(id: id, text: try container.decode(String.self, forKey: .text))
        case "callout":
            self = .callout(
                id: id,
                title: try container.decodeIfPresent(String.self, forKey: .title),
                text: try container.decode(String.self, forKey: .text)
            )
        case "checklist":
            self = .checklist(
                id: id,
                title: try container.decodeIfPresent(String.self, forKey: .title),
                items: try container.decode([String].self, forKey: .items)
            )
        case "comparison":
            self = .comparison(
                id: id,
                title: try container.decodeIfPresent(String.self, forKey: .title),
                left: try container.decode(EditorialComparisonItem.self, forKey: .left),
                right: try container.decode(EditorialComparisonItem.self, forKey: .right)
            )
        case "card":
            self = .card(id: id, reference: try container.decode(EditorialCardReference.self, forKey: .cardRef))
        case "set":
            self = .set(id: id, reference: try container.decode(EditorialSetReference.self, forKey: .setRef))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container, debugDescription: "Unknown block type: \(type)")
        }
    }
}

struct EditorialArticleSummary: Decodable, Hashable, Sendable, Identifiable {
    let id: String
    let title: String
    let dek: String
    let topic: EditorialTopic
    let game: CardGame?
    let author: String
    let publishedAt: Date
    let updatedAt: Date?
    let readingMinutes: Int
    let isFeatured: Bool
    let coverCard: EditorialCardReference?
    let coverImageURL: URL?
    let relatedSetIDs: [EditorialSetReference]

    var safeCoverImageURL: URL? {
        guard let coverImageURL, coverImageURL.scheme?.lowercased() == "https", coverImageURL.host != nil else {
            return nil
        }
        return coverImageURL
    }
}

struct EditorialArticle: Decodable, Hashable, Sendable, Identifiable {
    let summary: EditorialArticleSummary
    let blocks: [EditorialBlock]
    let featuredCards: [EditorialCardReference]
    let relatedArticleIDs: [String]

    var id: String { summary.id }
}

/// The guides bundled with the app. They change only with an app release.
struct EditorialFeed: Decodable, Sendable {
    let articles: [EditorialArticle]

    static func bundled() throws -> EditorialFeed {
        guard let url = Bundle.main.url(forResource: "editorial-feed-v1", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(EditorialFeed.self, from: Data(contentsOf: url))
    }
}

enum EditorialRoute: Hashable {
    case feed
    case article(String)
}

/// Pure capability-gating, filtering, and on-device personalization rules for
/// editorial content. Never branches on specific game identities.
enum EditorialFeedFiltering {
    static func supportedArticles(
        _ articles: [EditorialArticle],
        registry: CardGameRegistry
    ) -> [EditorialArticle] {
        articles.filter { article in
            guard let game = article.summary.game else { return true }
            return registry.supports(game, .browse)
        }
    }

    static func filter(
        _ articles: [EditorialArticle],
        topic: EditorialTopic? = nil,
        game: CardGame? = nil,
        savedOnly: Bool = false,
        savedIDs: Set<String> = [],
        registry: CardGameRegistry
    ) -> [EditorialArticle] {
        supportedArticles(articles, registry: registry).filter { article in
            if savedOnly && !savedIDs.contains(article.id) { return false }
            if let topic, article.summary.topic != topic { return false }
            if let game, article.summary.game != game { return false }
            return true
        }
        .sorted { lhs, rhs in
            if lhs.summary.publishedAt != rhs.summary.publishedAt {
                return lhs.summary.publishedAt > rhs.summary.publishedAt
            }
            return lhs.id < rhs.id
        }
    }

    /// Surfaces featured and user-collected game guides first without hiding
    /// cross-game reading.
    static func rankedForBrowse(
        _ articles: [EditorialArticle],
        rankedGames: [CardGame],
        registry: CardGameRegistry
    ) -> [EditorialArticle] {
        let supported = supportedArticles(articles, registry: registry)
        let gameRank = Dictionary(uniqueKeysWithValues: rankedGames.enumerated().map { ($1, $0) })
        return supported.sorted { lhs, rhs in
            if lhs.summary.isFeatured != rhs.summary.isFeatured {
                return lhs.summary.isFeatured && !rhs.summary.isFeatured
            }
            let leftRank = lhs.summary.game.flatMap { gameRank[$0] } ?? rankedGames.count
            let rightRank = rhs.summary.game.flatMap { gameRank[$0] } ?? rankedGames.count
            if leftRank != rightRank {
                return leftRank < rightRank
            }
            if lhs.summary.publishedAt != rhs.summary.publishedAt {
                return lhs.summary.publishedAt > rhs.summary.publishedAt
            }
            return lhs.id < rhs.id
        }
    }

    static func articles(
        matching set: CatalogSet,
        in articles: [EditorialArticle],
        registry: CardGameRegistry
    ) -> [EditorialArticle] {
        supportedArticles(articles, registry: registry).filter { article in
            article.summary.relatedSetIDs.contains { ref in
                guard ref.game == set.game else { return false }
                if !ref.providerSetID.isEmpty {
                    return ref.providerSetID.caseInsensitiveCompare(set.providerID) == .orderedSame
                }
                return set.pokemonPrintRun == nil
                    && !ref.code.isEmpty
                    && !set.code.isEmpty
                    && ref.code.caseInsensitiveCompare(set.code) == .orderedSame
            }
        }
        .sorted { lhs, rhs in
            if lhs.summary.publishedAt != rhs.summary.publishedAt {
                return lhs.summary.publishedAt > rhs.summary.publishedAt
            }
            return lhs.id < rhs.id
        }
    }
}

/// Consistent formatting and accessibility copy for editorial surfaces.
enum EditorialCopy {
    static let freshWindowDays = 14

    static func kicker(for summary: EditorialArticleSummary) -> String {
        if let game = summary.game {
            return "\(summary.topic.kicker) · \(game.label.uppercased())"
        }
        return summary.topic.kicker
    }

    static func isFresh(_ summary: EditorialArticleSummary, now: Date = .now) -> Bool {
        let elapsed = now.timeIntervalSince(summary.publishedAt)
        let maxAge = TimeInterval(freshWindowDays * 24 * 60 * 60)
        return elapsed >= -86_400 && elapsed <= maxAge
    }

    static func readTimeLabel(_ minutes: Int) -> String {
        let clamped = max(1, minutes)
        return "\(clamped) min read"
    }

    static func compactMeta(for summary: EditorialArticleSummary, includeDate: Bool = false) -> String {
        let readTime = readTimeLabel(summary.readingMinutes)
        guard includeDate else { return readTime }
        let dateString = summary.publishedAt.formatted(.dateTime.month(.abbreviated).day())
        return "\(readTime) · \(dateString)"
    }

    static func bylineMeta(for summary: EditorialArticleSummary, calendar: Calendar = .autoupdatingCurrent) -> String {
        var parts = [
            summary.author,
            summary.publishedAt.formatted(.dateTime.month(.abbreviated).day().year()),
            readTimeLabel(summary.readingMinutes)
        ]
        if let updatedAt = summary.updatedAt,
           !calendar.isDate(updatedAt, inSameDayAs: summary.publishedAt),
           updatedAt > summary.publishedAt {
            parts.append("Updated \(updatedAt.formatted(.dateTime.month(.abbreviated).day().year()))")
        }
        return parts.joined(separator: " · ")
    }

    static func cardAccessibilityLabel(
        for summary: EditorialArticleSummary,
        isSaved: Bool,
        isFresh: Bool
    ) -> String {
        var parts: [String] = []
        if isFresh { parts.append("New") }
        parts.append(summary.topic.label)
        if let game = summary.game { parts.append(game.label) }
        parts.append(summary.title)
        parts.append(readTimeLabel(summary.readingMinutes))
        if isSaved { parts.append("Saved") }
        return parts.joined(separator: ", ")
    }
}
