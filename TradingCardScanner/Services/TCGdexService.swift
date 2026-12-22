import Foundation
import PokemonCatalogCore

enum TCGdexError: LocalizedError, Sendable {
    case invalidURL
    case cardNotFound
    case badResponse
    case identityMismatch
    /// TCGdex was skipped (circuit open) or failed, and no fallback supplied
    /// the card. Nothing authoritative says the card is missing.
    case providerUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Could not build the TCGdex request."
        case .cardNotFound: return "That identifier did not match a card in TCGdex."
        case .badResponse: return "TCGdex returned an unexpected response."
        case .identityMismatch: return "TCGdex returned a different card identity."
        case .providerUnavailable: return "The card catalog is temporarily unavailable."
        }
    }
}

/// Which TCGdex language edition a request is addressed to.
///
/// Japanese-exclusive sets exist only under `ja`, and are 404 on `en`. That
/// edition carries full identity — names, numbering, artwork — and may include
/// a non-USD marketplace field, but no TCGplayer pricing, since these
/// printings are not TCGplayer products. The app's USD pricing path treats
/// that marketplace field as unavailable rather than presenting it as dollars.
enum TCGdexLocale: String, Sendable {
    case en
    case ja
}

/// The TCGdex catalog reads used by import normalization and price checks.
/// Keeping the provider boundary injectable lets tests use recorded catalog
/// responses without depending on URL loading or the provider's availability.
protocol TCGdexCatalogSource: Sendable {
    func fetchSetDirectory(locale: TCGdexLocale) async throws -> [CatalogSetReference]
    func fetchSet(id: String, locale: TCGdexLocale) async throws -> TCGdexSetCatalog
    func fetchCard(
        setID: String,
        localID: String,
        locale: TCGdexLocale,
        ignoringCache: Bool
    ) async throws -> TCGdexCard
}

struct TCGdexService: TCGdexCatalogSource, Sendable {
    private let session: URLSession
    private let artworkRecovery: TCGdexArtworkRecovery

    init() {
        session = .shared
        artworkRecovery = .shared
    }

    init(session: URLSession) {
        self.session = session
        artworkRecovery = TCGdexArtworkRecovery(session: session)
    }

    func fetchSetDirectory(locale: TCGdexLocale = .en) async throws -> [CatalogSetReference] {
        guard let url = URL(string: "https://api.tcgdex.net/v2/\(locale.rawValue)/sets") else {
            throw TCGdexError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw TCGdexError.badResponse
        }
        return try JSONDecoder().decode([CatalogSetReference].self, from: data)
    }

    func fetchCard(
        setID: String,
        localID: String,
        locale: TCGdexLocale = .en,
        ignoringCache: Bool = false
    ) async throws -> TCGdexCard {
        try await fetchCard(setID: setID, localID: localID, locale: locale,
            ignoringCache: ignoringCache, recoversArtwork: true)
    }

    func fetchCard(
        setID: String,
        localID: String,
        locale: TCGdexLocale = .en,
        ignoringCache: Bool = false,
        recoversArtwork: Bool
    ) async throws -> TCGdexCard {
        if locale == .en, setID == PokemonM26Catalog.setID {
            guard let entry = PokemonM26Catalog.entry(localID: localID), let card = PokemonM26Catalog.card(for: entry) else {
                throw TCGdexError.cardNotFound
            }
            return card
        }
        if locale == .en, let reviewed = PokemonReviewedEnergyCatalog.card(setID: setID, localID: localID) {
            return reviewed
        }
        if locale == .en, setID == PokemonDeltaReignCatalog.promoSetID,
           let reviewed = PokemonDeltaReignCatalog.promoPayload(cardID: "\(setID)-\(localID)") {
            return reviewed
        }
        guard let encodedSetID = setID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let encodedLocalID = localID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://api.tcgdex.net/v2/\(locale.rawValue)/sets/\(encodedSetID)/\(encodedLocalID)") else {
            throw TCGdexError.invalidURL
        }
        return try await fetch(url, expectedID: setID + "-" + localID,
                               locale: locale, ignoringCache: ignoringCache, recoversArtwork: recoversArtwork)
    }

    func fetchSet(id: String, locale: TCGdexLocale = .en) async throws -> TCGdexSetCatalog {
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://api.tcgdex.net/v2/\(locale.rawValue)/sets/\(encoded)") else {
            throw TCGdexError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            throw TCGdexError.badResponse
        }
        return try JSONDecoder().decode(TCGdexSetCatalog.self, from: data)
    }

    /// Direct lookup by catalog id, used when refreshing a card the collection
    /// already owns. There is no identifier to re-validate in that case — the
    /// record is the thing being refreshed.
    func fetchCard(
        id: String,
        locale: TCGdexLocale = .en,
        ignoringCache: Bool = false,
        timeout: TimeInterval = 8,
        recoversArtwork: Bool = true
    ) async throws -> TCGdexCard {
        if locale == .en, let reviewed = PokemonM26Catalog.card(providerID: id)
            ?? PokemonDeltaReignCatalog.promoPayload(cardID: id)
            ?? PokemonReviewedEnergyCatalog.card(providerID: id) {
            return reviewed
        }
        if locale == .en, id.hasPrefix("tcgplayer:"), let reviewed = PokemonReviewedArtworkCatalog.card(providerID: id) {
            return reviewed
        }
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://api.tcgdex.net/v2/\(locale.rawValue)/cards/\(encoded)") else {
            throw TCGdexError.invalidURL
        }
        return try await fetch(url, expectedID: id, locale: locale,
                               ignoringCache: ignoringCache, timeout: timeout, recoversArtwork: recoversArtwork)
    }

    private static let cardFetchRetryBackoff: [Duration] = [
        .milliseconds(350),
        .milliseconds(1_000)
    ]

    private static func isRetryableTransportError(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost:
            return true
        default:
            return false
        }
    }

    private func fetch(
        _ url: URL,
        expectedID: String,
        locale: TCGdexLocale,
        ignoringCache: Bool = false,
        timeout: TimeInterval = 8,
        recoversArtwork: Bool
    ) async throws -> TCGdexCard {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout

        // Respect normal HTTP cache validation. Unlike returnCacheDataElseLoad,
        // this allows mutable pricing data to refresh when the server says it should.
        // An explicit price refresh skips the cache entirely: telling the user the
        // prices were checked means they were actually checked.
        request.cachePolicy = ignoringCache ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy

        let data: Data
        var attempt = 0
        while true {
            do {
                let (body, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw TCGdexError.badResponse
                }

                if http.statusCode == 404 {
                    throw TCGdexError.cardNotFound
                }

                if http.statusCode == 429 || (500..<600).contains(http.statusCode) {
                    if attempt < Self.cardFetchRetryBackoff.count {
                        let delay = Self.cardFetchRetryBackoff[attempt]
                        attempt += 1
                        try await Task.sleep(for: delay)
                        continue
                    }
                    throw TCGdexError.badResponse
                }

                guard (200..<300).contains(http.statusCode) else {
                    throw TCGdexError.badResponse
                }
                data = body
                break
            } catch let error as URLError where Self.isRetryableTransportError(error) {
                if attempt < Self.cardFetchRetryBackoff.count, !Task.isCancelled {
                    let delay = Self.cardFetchRetryBackoff[attempt]
                    attempt += 1
                    try await Task.sleep(for: delay)
                    continue
                }
                throw error
            }
        }

        let card = try JSONDecoder().decode(TCGdexCard.self, from: data)
        guard card.id.caseInsensitiveCompare(expectedID) == .orderedSame else {
            throw TCGdexError.identityMismatch
        }
        return recoversArtwork ? await recoveringArtwork(for: card, locale: locale) : card
    }

    func recoveringArtwork(for source: TCGdexCard, locale: TCGdexLocale = .en) async -> TCGdexCard {
        var card = source
        if card.storedArtworkURL == nil, !Task.isCancelled {
            card.recoveredArtwork = await artworkRecovery.artwork(for: card, locale: locale)
        }
        return card
    }
}

/// Coalesces missing-artwork work across scans, Browse, imports, and refreshes.
/// Misses expire quickly so a provider/CDN outage never becomes permanent.
actor TCGdexArtworkRecovery {
    static let shared = TCGdexArtworkRecovery(session: .shared)
    private struct Memo<Value: Sendable> {
        let expiresAt: Date
        let task: Task<Value?, Never>
    }
    private let session: URLSession
    private let resolver: PokemonCatalogTCGdexCardArtworkResolver
    private var sets = BoundedCache<String, Memo<TCGdexSetCatalog>>(capacity: 64)
    private var cards = BoundedCache<String, Memo<PokemonCatalogResolvedCardArtwork>>(capacity: 512)

    init(session: URLSession) {
        self.session = session
        resolver = .init { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw URLError(.badServerResponse)
            }
            return (data, http)
        }
    }

    func artwork(for card: TCGdexCard, locale: TCGdexLocale) async -> PokemonCatalogResolvedCardArtwork? {
        let key = locale.rawValue + ":" + card.id
        if let memo = cards[key], memo.expiresAt > .now { return await memo.task.value }
        let resolver = resolver
        let task = Task<PokemonCatalogResolvedCardArtwork?, Never> {
            guard let set = await self.set(id: card.set.id, locale: locale),
                  set.id == card.set.id,
                  let seriesID = set.serie?.id,
                  set.cards.contains(where: {
                      $0.id == card.id && $0.localId == card.localId
                          && PokemonCatalogTextNormalization.canonicalMembershipName($0.name)
                            == PokemonCatalogTextNormalization.canonicalMembershipName(card.name)
                  }) else { return nil }
            return await resolver.resolve(language: locale.rawValue, seriesID: seriesID,
                setID: set.id, cardID: card.id, localID: card.localId)
        }
        cards[key] = Memo(expiresAt: .now.addingTimeInterval(60), task: task)
        let result = await task.value
        if result != nil {
            cards[key] = Memo(expiresAt: .now.addingTimeInterval(8 * 60 * 60), task: task)
        }
        return result
    }

    private func set(id: String, locale: TCGdexLocale) async -> TCGdexSetCatalog? {
        let key = locale.rawValue + ":" + id
        if let memo = sets[key], memo.expiresAt > .now { return await memo.task.value }
        let session = session
        let task = Task<TCGdexSetCatalog?, Never> {
            let url = URL(string: "https://api.tcgdex.net/v2")!
                .appendingPathComponent(locale.rawValue).appendingPathComponent("sets")
                .appendingPathComponent(id)
            var request = URLRequest(url: url)
            request.timeoutInterval = 3
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let set = try? JSONDecoder().decode(TCGdexSetCatalog.self, from: data),
                  set.id == id else { return nil }
            return set
        }
        sets[key] = Memo(expiresAt: .now.addingTimeInterval(60), task: task)
        let result = await task.value
        if result != nil {
            sets[key] = Memo(expiresAt: .now.addingTimeInterval(8 * 60 * 60), task: task)
        }
        return result
    }
}

/// The Browse pricing seam is separate from the card/artwork seam so tests can
/// keep their recorded TCGdex transport while exercising the exact bulk-price
/// behavior without touching the network.
protocol PokemonBulkPriceSource: Sendable {
    func fetchBulkPrices(
        tcgdexSetID: String,
        secondarySetID: String
    ) async throws -> PokemonBulkPriceMap
}

protocol PokemonSecondarySetSource: Sendable {
    func fetchSecondarySets() async throws -> [PokemonCatalogSecondarySet]
}

/// Small secondary Pokémon catalog client. Exact set/number lookup is used only
/// by the scanner when TCGdex is unavailable; artwork lookup remains limited to
/// records whose identity was already established elsewhere. Browse also uses
/// its already-authorized host for one set-wide price query.
struct PokemonTCGAPIService: PokemonBulkPriceSource, PokemonSecondarySetSource, Sendable {
    private static let bulkPageSize = 250
    /// Deprecation milestone: new pokemontcg.io registrations are closed and
    /// existing API keys stop functioning on 2027-03-01. TCGdex remains the
    /// evaluated candidate only while Phase 6.0 proves a bounded bulk path;
    /// this comment deliberately does not declare a successor provider.
    static let defaultBaseURL = URL(string: "https://api.pokemontcg.io/v2")!

    private let session: URLSession
    private let baseURL: URL

    init(
        session: URLSession = .shared,
        baseURL: URL = PokemonTCGAPIService.defaultBaseURL
    ) {
        self.session = session
        self.baseURL = baseURL
    }

    func fetchSecondarySets() async throws -> [PokemonCatalogSecondarySet] {
        try await PokemonCatalogSecondaryProviderClient(
            session: session,
            baseURL: baseURL
        ).fetchSets()
    }

    func fetchBulkPrices(
        tcgdexSetID: String,
        secondarySetID: String
    ) async throws -> PokemonBulkPriceMap {
        var page = 1
        var valuesByCanonicalKey: [String: [String: Double]] = [:]
        var providerUpdatedAtByCanonicalKey: [String: Date] = [:]

        while true {
            ProviderRequestLog.record("setlist.page")
            let cardsURL = baseURL.appendingPathComponent("cards")
            guard var components = URLComponents(
                url: cardsURL,
                resolvingAgainstBaseURL: false
            ) else {
                throw TCGdexError.invalidURL
            }
            components.queryItems = [
                URLQueryItem(name: "q", value: "set.id:\(secondarySetID)"),
                URLQueryItem(name: "pageSize", value: String(Self.bulkPageSize)),
                URLQueryItem(name: "page", value: String(page)),
                URLQueryItem(name: "select", value: "id,number,tcgplayer")
            ]
            guard let url = components.url else { throw TCGdexError.invalidURL }

            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            request.setValue(ScanStashUserAgent.value, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            guard let data = try await dataRetryingTransientFailures(for: request) else {
                throw TCGdexError.cardNotFound
            }
            let decoded = try JSONDecoder().decode(PokemonTCGBulkPriceResponse.self, from: data)
            for card in decoded.data {
                let prices = Dictionary<String, Double>(
                    (card.tcgplayer?.prices ?? [:]).compactMap { key, point in
                        guard let market = point.market, market.isFinite, market >= 0 else { return nil }
                        return (key.lowercased(), market)
                    },
                    uniquingKeysWith: { _, newest in newest }
                )
                guard let number = card.number, !number.isEmpty else { continue }
                let key = PokemonBulkPriceMap.canonicalKey(
                    tcgdexSetID: tcgdexSetID,
                    cardNumber: number
                )
                valuesByCanonicalKey[key] = prices
                if let updatedAt = card.tcgplayer?.updatedAt,
                   let resolved = BrowsePriceObservationDayResolver
                    .pokemonTCGIO(updatedAt: updatedAt) {
                    providerUpdatedAtByCanonicalKey[key] = resolved
                }
            }

            let receivedAllKnownCards: Bool
            if let totalCount = decoded.totalCount {
                receivedAllKnownCards = page * Self.bulkPageSize >= totalCount
            } else {
                receivedAllKnownCards = decoded.data.count < Self.bulkPageSize
            }
            guard !decoded.data.isEmpty, !receivedAllKnownCards else { break }
            page += 1
            // A provider count that keeps changing must not turn a catalog
            // screen into an unbounded request loop.
            guard page <= 100 else { break }
        }

        return PokemonBulkPriceMap(
            valuesByCanonicalKey: valuesByCanonicalKey,
            providerUpdatedAtByCanonicalKey: providerUpdatedAtByCanonicalKey
        )
    }

    /// Exact set/number lookup used when TCGdex is unavailable. The response is
    /// still validated by the scanner before it becomes an identified card; this
    /// service only narrows the secondary provider's result set.
    func fetchCard(
        setID: String,
        cardNumber: String,
        timeout: TimeInterval = 4
    ) async throws -> PokemonTCGAPICard? {
        let number = CatalogIdentityNormalization.localNumber(cardNumber)
        let providerID = Self.providerID(setID: setID, cardNumber: cardNumber)
        guard let encodedID = providerID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw TCGdexError.invalidURL
        }
        let url = baseURL
            .appendingPathComponent("cards")
            .appendingPathComponent(encodedID)
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(ScanStashUserAgent.value, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let data = try await dataRetryingTransientFailures(for: request) else {
            return nil
        }
        let card = try JSONDecoder().decode(PokemonTCGAPISingleResponse.self, from: data).data
        guard CatalogIdentityNormalization.localNumber(card.number) == number,
              card.set.id?.caseInsensitiveCompare(setID) == .orderedSame else {
            return nil
        }
        return card
    }

    /// This provider's card ids use the *unpadded* local number: `me1-25` is a
    /// card and `me1-025` is a 404.
    ///
    /// TCGdex hands modern cards a zero-padded `localId`, and the scanner passes
    /// that straight through. Building the id from the printed number therefore
    /// asked for a record that cannot exist, so the fallback silently never
    /// fired for exactly the cards most likely to be scanned.
    static func providerID(setID: String, cardNumber: String) -> String {
        "\(setID)-\(CatalogIdentityNormalization.localNumber(cardNumber))"
    }

    /// Attempt budget for one fallback lookup. This provider returned 5xx on
    /// roughly two of every five requests when measured, and the same id
    /// alternated 200 and 500 seconds apart — so one attempt throws away a
    /// provider that usually works on the next try. Three attempts and short
    /// backoffs keep the worst case inside a few seconds, because the fallback
    /// runs while someone is holding a card in front of the camera.
    private static let retryBackoff: [Duration] = [.milliseconds(250), .milliseconds(750)]

    /// The response body, or `nil` when the provider says 404.
    ///
    /// 404 is terminal and never retried: a definitive "this provider does not
    /// have that card" must not be churned into a looser answer. Only 5xx and
    /// transport errors are worth a second look.
    private func dataRetryingTransientFailures(
        for request: URLRequest
    ) async throws -> Data? {
        var lastError: Error = TCGdexError.badResponse

        for attempt in 0...Self.retryBackoff.count {
            if attempt > 0 {
                try await Task.sleep(for: Self.retryBackoff[attempt - 1])
            }
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw TCGdexError.badResponse
                }
                if http.statusCode == 404 { return nil }
                guard (200..<300).contains(http.statusCode) else {
                    throw TCGdexError.badResponse
                }
                return data
            } catch {
                // Cancellation is the caller withdrawing the question, not the
                // provider failing to answer it.
                if error is CancellationError { throw error }
                if Task.isCancelled { throw error }
                lastError = error
            }
        }

        throw lastError
    }

    func fetchArtwork(
        name: String,
        setName: String,
        cardNumber: String
    ) async throws -> PokemonTCGAPICard? {
        guard var components = URLComponents(
            url: baseURL.appendingPathComponent("cards"),
            resolvingAgainstBaseURL: false
        ) else {
            throw TCGdexError.invalidURL
        }
        let escapedName = name.replacingOccurrences(of: "\"", with: "\\\"")
        let escapedSet = setName.replacingOccurrences(of: "\"", with: "\\\"")
        let number = CatalogIdentityNormalization.localNumber(cardNumber)
        components.queryItems = [
            URLQueryItem(
                name: "q",
                value: "name:\"\(escapedName)\" set.name:\"\(escapedSet)\" number:\"\(number)\""
            ),
            URLQueryItem(name: "pageSize", value: "20"),
            URLQueryItem(name: "select", value: "id,name,number,set,images")
        ]
        guard let url = components.url else { throw TCGdexError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(ScanStashUserAgent.value, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { throw TCGdexError.badResponse }
        let cards = try JSONDecoder().decode(PokemonTCGAPIResponse.self, from: data).data
        let matches = cards.filter {
            CatalogIdentityNormalization.localNumber($0.number) == number
                && CatalogIdentityNormalization.namesMatch(imported: name, catalog: $0.name)
                && CatalogIdentityNormalization.canonicalSetName($0.set.name, game: .pokemon)
                    == CatalogIdentityNormalization.canonicalSetName(setName, game: .pokemon)
        }
        return matches.count == 1 ? matches[0] : nil
    }
}

enum ScryfallError: LocalizedError {
    case invalidURL
    case cardNotFound
    /// The provider answered, but the requested non-card endpoint does not
    /// exist. Keeping this distinct lets card endpoints translate the same HTTP
    /// status into catalog evidence while directory/collection endpoints fail
    /// closed as provider availability, rather than falling into JSON decoding
    /// and scanner retry logic.
    case endpointNotFound
    case badResponse
    case rateLimited(retryAfter: TimeInterval?)
    case providerUnavailable
    case unsupportedPrinting
    case identityMismatch

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Could not build the Scryfall request."
        case .cardNotFound: return "That identifier did not match a Magic card in Scryfall."
        case .endpointNotFound: return "Scryfall did not provide the requested endpoint."
        case .badResponse: return "Scryfall returned an unexpected response."
        case let .rateLimited(retryAfter):
            if let retryAfter, retryAfter.isFinite, retryAfter >= 0,
               let seconds = Int(exactly: retryAfter.rounded(.up)) {
                return "Scryfall asked us to wait \(seconds) seconds."
            }
            return "Scryfall asked us to wait before trying again."
        case .providerUnavailable: return "Scryfall is temporarily unavailable."
        case .unsupportedPrinting: return "This printing is not one the scanner supports yet."
        case .identityMismatch: return "Scryfall returned a different card identity."
        }
    }
}

private struct ScryfallHistoricalSearchPage: Decodable {
    let object: String
    let hasMore: Bool
    let totalCards: Int
    let nextPage: URL?
    let warnings: [String]?
    let data: [ScryfallCard]
    enum CodingKeys: String, CodingKey {
        case object, data, warnings
        case hasMore = "has_more"
        case totalCards = "total_cards"
        case nextPage = "next_page"
    }
}

struct ScryfallService: Sendable {
    private static let childSetCache = ScryfallChildSetCache()
    private let breaker: TCGdexCircuitBreaker
    private let session: URLSession
    private let pacer: ScryfallRequestPacer

    init(breaker: TCGdexCircuitBreaker = .scryfallShared, session: URLSession = .shared,
         pacer: ScryfallRequestPacer = .shared) {
        self.breaker = breaker
        self.session = session
        self.pacer = pacer
    }
    /// Magic 2015 introduced the printed collector-number footer this scanner
    /// reads. Before it there is no printed identifier to have read, so an older
    /// printing cannot be what is in front of the camera.
    private static let modernFooterStart = "2014-07-18"

    /// Scryfall groups things that are not collectible card faces under their own
    /// set codes. None of these are ever printed in a card footer, and every one
    /// of them added to the OCR vocabulary is another chance for a false match.
    private static let unprintedSetTypes: Set<String> = [
        "token", "memorabilia", "minigame", "art_series"
    ]

    /// Layouts that are not a single scannable card. Denied rather than allowed,
    /// so a layout Scryfall adds later is supported by default instead of being
    /// silently rejected.
    static let unsupportedLayouts: Set<String> = [
        "token", "double_faced_token", "emblem", "art_series",
        "vanguard", "scheme", "planar", "augment", "host"
    ]

    func fetchSupportedSets() async throws -> [MagicSetDefinition] {
        guard let url = URL(string: "https://api.scryfall.com/sets") else {
            throw ScryfallError.invalidURL
        }
        let (data, _) = try await requestData(for: request(for: url))

        let directory = try JSONDecoder().decode(ScryfallSetDirectory.self, from: data)
        return directory.data.compactMap { set in
            let code = set.code.uppercased()
            // Three characters is the common printed footer code, but Mystery
            // Booster playtest cards also use CMB1/CMB2. Provider codes such as
            // PLST do not establish physical footer coverage: many List cards
            // retain the original printing's code and need reviewed alias-family
            // evidence. The set-type filter excludes internal token/art codes.
            guard !set.digital,
                  (set.releasedAt ?? "") >= Self.modernFooterStart,
                  !Self.unprintedSetTypes.contains(set.setType ?? ""),
                  (3...4).contains(code.count),
                  code.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) else {
                return nil
            }
            return MagicSetDefinition(code: code, printedSize: set.printedSize)
        }
        .sorted { $0.code < $1.code }
    }

    /// Every set that holds tokens or art cards, keyed by the parent code the
    /// cards actually print.
    ///
    /// Deliberately derived from the directory rather than from a naming rule.
    /// `"t" + parent` is right for 188 of 206 token sets, but the 18 exceptions
    /// are Substitute Cards and regional promo tokens — different products that
    /// a prefix rule would happily return instead.
    func fetchChildSets() async throws -> [String: [MagicChildSet]] {
        try await Self.childSetCache.value {
            try await self.fetchChildSetsFromNetwork()
        }
    }

    private func fetchChildSetsFromNetwork() async throws -> [String: [MagicChildSet]] {
        guard let url = URL(string: "https://api.scryfall.com/sets") else {
            throw ScryfallError.invalidURL
        }
        let (data, _) = try await requestData(for: request(for: url))

        let directory = try JSONDecoder().decode(ScryfallSetDirectory.self, from: data)
        var result: [String: [MagicChildSet]] = [:]
        for set in directory.data {
            guard !set.digital,
                  let parent = set.parentSetCode?.uppercased(),
                  let setType = set.setType else { continue }
            // Art series sets are `memorabilia`, not `art_series` — that string
            // is a card *layout* and is not a set type at all. Matching on it
            // would return nothing, which is exactly what the old exclusion list
            // has been doing.
            let kind: MagicContentKind
            switch setType {
            case "token": kind = .token
            case "memorabilia" where set.name.localizedCaseInsensitiveContains("Art Series"):
                kind = .artCard
            default: continue
            }
            result[parent, default: []].append(
                MagicChildSet(
                    code: set.code.uppercased(),
                    name: set.name,
                    parentCode: parent,
                    setType: setType,
                    contentKind: kind
                )
            )
        }
        return result
    }

    /// The child set a printed marker resolves to, or nil when it cannot be
    /// decided.
    ///
    /// Where a parent has several children of one kind, the main set is
    /// preferred: the alternatives are Substitute Cards (`S*`) and Japanese or
    /// Southeast Asia promo tokens (`W*`, `PT*`), which are separate products a
    /// booster-pack scan is not. Preferring the main set serves the common case
    /// without ever silently returning a promo set in its place.
    nonisolated static func childSet(
        for kind: MagicContentKind,
        parentCode: String,
        in directory: [String: [MagicChildSet]]
    ) -> MagicChildSet? {
        let candidates = (directory[parentCode.uppercased()] ?? [])
            .filter { $0.contentKind == kind }
        if candidates.count == 1 { return candidates[0] }
        guard candidates.count > 1 else { return nil }
        // The main token set is conventionally the parent code prefixed with T.
        // Used only to break a tie between known children, never to invent a
        // set code that the directory has not confirmed exists.
        return candidates.first { $0.code == "T" + parentCode.uppercased() }
    }

    func fetchSetDirectory() async throws -> [CatalogSetReference] {
        guard let url = URL(string: "https://api.scryfall.com/sets") else {
            throw ScryfallError.invalidURL
        }
        let (data, _) = try await requestData(for: request(for: url))
        let directory = try JSONDecoder().decode(ScryfallSetDirectory.self, from: data)
        return directory.data.compactMap { set in
            guard !set.digital else { return nil }
            return CatalogSetReference(id: set.code, name: set.name, cardCount: nil)
        }
    }

    func fetchCards(identifiers: [ScryfallCardIdentifier]) async throws -> [ScryfallCard] {
        try await fetchCollection(identifiers: identifiers).cards
    }

    /// One `/cards/collection` request of at most 75 identifiers. The result
    /// keeps Scryfall's `not_found` list, so a card Scryfall no longer has is
    /// told apart from a response that leaves a requested card unaccounted for.
    func fetchCollection(identifiers: [ScryfallCardIdentifier]) async throws -> ScryfallCollectionResult {
        guard !identifiers.isEmpty,
              identifiers.count <= 75,
              let url = URL(string: "https://api.scryfall.com/cards/collection") else {
            throw ScryfallError.invalidURL
        }
        var request = request(for: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(ScryfallCollectionRequest(identifiers: identifiers))
        let (data, _) = try await requestData(for: request)
        let response = try JSONDecoder().decode(ScryfallCollectionResponse.self, from: data)
        return ScryfallCollectionResult(
            cards: response.data,
            // An entry with no ID matches no ID request, so it is kept as an
            // empty ID that a batch classifier refuses.
            notFoundIDs: response.notFound.map { $0.map { $0.id?.lowercased() ?? "" } }
        )
    }

    /// One bounded, complete all-era English/paper name search. It runs only
    /// during catalog lookup/save, never while processing camera frames.
    func hasCurrentHistoricalUniverse(title: String, collectorNumber: String, expectedIDs: Set<String>) async throws -> Bool {
        guard !title.contains("\""), !title.contains("\\"), !title.contains("\n") else { return false }
        var components = URLComponents(string: "https://api.scryfall.com/cards/search")!
        components.queryItems = [.init(name: "q", value: "!\"\(title)\" lang:en game:paper"),
                                .init(name: "unique", value: "prints"), .init(name: "include_extras", value: "true"),
                                .init(name: "include_variations", value: "true")]
        guard let url = components.url else { return false }
        var bounded = request(for: url, ignoringCache: true)
        bounded.timeoutInterval = 8
        let (data, _) = try await requestData(for: bounded)
        let page = try JSONDecoder().decode(ScryfallHistoricalSearchPage.self, from: data)
        guard page.object == "list", !page.hasMore, page.nextPage == nil,
              page.warnings?.isEmpty != false, page.totalCards == page.data.count,
              Set(page.data.map(\.id)).count == page.data.count,
              page.data.allSatisfy({ $0.object == "card" && UUID(uuidString: $0.id) != nil && $0.language == "en"
                  && !$0.digital && $0.games?.contains("paper") == true
                  && MagicHistoricalEvidenceKey.canonicalTitle($0.name) == MagicHistoricalEvidenceKey.canonicalTitle(title) }) else { return false }
        let matches = page.data.filter {
            $0.collectorNumber == collectorNumber
                && MagicHistoricalEvidenceKey.canonicalTitle($0.name) == MagicHistoricalEvidenceKey.canonicalTitle(title)
        }
        return Set(matches.map(\.id)) == expectedIDs
    }

    /// Complete historical printing family, independent of a corpus or local index.
    /// Bounded pages and an overall deadline prevent partial search authority.
    func historicalPrintings(title: String) async throws -> [ScryfallCard] {
        guard title.count >= 3, title.count <= 100, !title.contains("\\"),
              !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ScryfallError.identityMismatch
        }
        var components = URLComponents(string: "https://api.scryfall.com/cards/search")!
        // Scryfall exact-name search ignores quote punctuation. Backslash-escaped
        // embedded quotes produce warnings, so omit them only from the query;
        // every returned root/face name must still match the complete title below.
        let searchTitle = title.replacingOccurrences(of: "\"", with: "")
        components.queryItems = [.init(name: "q", value: "!\"\(searchTitle)\" lang:en game:paper date<2014-07-18"),
            .init(name: "unique", value: "prints"), .init(name: "include_extras", value: "true"),
            .init(name: "include_variations", value: "true")]
        var next = components.url
        let deadline = Date.now.addingTimeInterval(8)
        var visited = Set<URL>(), ids = Set<String>(), result: [ScryfallCard] = []
        var expectedTotal: Int?
        while let url = next {
            guard visited.count < 10, visited.insert(url).inserted, url.scheme == "https",
                  url.host == "api.scryfall.com", url.path == "/cards/search", url.user == nil, url.password == nil,
                  deadline.timeIntervalSinceNow > 0 else { throw CatalogLookupError.catalogIncomplete(nil) }
            var bounded = request(for: url, ignoringCache: true)
            bounded.timeoutInterval = deadline.timeIntervalSinceNow
            let data: Data
            do { (data, _) = try await requestData(for: bounded) }
            catch ScryfallError.endpointNotFound { throw ScryfallError.cardNotFound }
            let page = try JSONDecoder().decode(ScryfallHistoricalSearchPage.self, from: data)
            guard page.object == "list", page.warnings?.isEmpty != false, !page.data.isEmpty,
                  page.totalCards <= 1750, page.totalCards > 0,
                  expectedTotal == nil || expectedTotal == page.totalCards else { throw CatalogLookupError.catalogIncomplete(nil) }
            expectedTotal = page.totalCards
            for card in page.data {
                let names = [card.name] + (card.cardFaces ?? []).compactMap(\.name)
                guard card.object == "card", UUID(uuidString: card.id) != nil, ids.insert(card.id).inserted,
                      card.language == "en", !card.digital, card.games?.contains("paper") == true,
                      names.contains(where: { MagicHistoricalTitleVocabulary.normalizedTitle($0) == MagicHistoricalTitleVocabulary.normalizedTitle(title) }) else {
                    throw CatalogLookupError.catalogIncomplete(nil)
                }
                result.append(card)
            }
            guard page.hasMore == (page.nextPage != nil) else { throw CatalogLookupError.catalogIncomplete(nil) }
            next = page.nextPage
        }
        guard result.count == expectedTotal, deadline.timeIntervalSinceNow >= 0 else {
            throw CatalogLookupError.catalogIncomplete(nil)
        }
        return result
    }

    /// Direct lookup by Scryfall id, for refreshing an owned printing.
    func fetchCard(id: String, ignoringCache: Bool = false) async throws -> ScryfallCard {
        guard let encoded = Self.encodedPathSegment(id),
              let url = URL(string: "https://api.scryfall.com/cards/\(encoded)") else {
            throw ScryfallError.invalidURL
        }
        do {
            let (data, _) = try await requestData(
                for: request(for: url, ignoringCache: ignoringCache)
            )
            let card = try JSONDecoder().decode(ScryfallCard.self, from: data)
            guard card.id.caseInsensitiveCompare(id) == .orderedSame else {
                throw ScryfallError.identityMismatch
            }
            return card
        } catch ScryfallError.endpointNotFound {
            throw ScryfallError.cardNotFound
        }
    }

    func fetchCard(
        setCode: String,
        collectorNumber: String,
        language: String,
        ignoringCache: Bool = false,
        requiresScannableCard: Bool = true
    ) async throws -> ScryfallCard {
        let normalizedSet = setCode.lowercased()
        let normalizedLanguage = language.lowercased()
        guard let url = Self.cardLookupURL(
            setCode: normalizedSet,
            collectorNumber: collectorNumber,
            language: normalizedLanguage
        ) else {
            throw ScryfallError.invalidURL
        }
        let data: Data
        do {
            (data, _) = try await requestData(
                for: request(for: url, ignoringCache: ignoringCache)
            )
        } catch ScryfallError.endpointNotFound {
            throw ScryfallError.cardNotFound
        }

        let card = try JSONDecoder().decode(ScryfallCard.self, from: data)
        try validate(card, setCode: normalizedSet, collectorNumber: collectorNumber,
            language: normalizedLanguage, requiresScannableCard: requiresScannableCard)
        return card
    }

    /// Disk hits must pass the same identity and supported-printing checks as
    /// a fresh provider response, including when those rules change later.
    func validate(_ card: ScryfallCard, setCode: String, collectorNumber: String,
                  language: String, requiresScannableCard: Bool = true) throws {
        guard card.setCode.lowercased() == setCode.lowercased(),
              Self.canonicalProviderCollectorNumber(card.collectorNumber)
                == Self.canonicalScannedCollectorNumber(collectorNumber),
              card.language.lowercased() == language.lowercased(),
              !card.digital else {
            throw ScryfallError.identityMismatch
        }
        if requiresScannableCard {
            try validateSupported(card)
        }
    }

    /// A single guarded transport seam keeps every Scryfall endpoint behind the
    /// same circuit. A 429 uses the server's Retry-After value when present;
    /// 5xx and transport failures use the exponential provider breaker.
    private func requestData(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard await breaker.permitsRequest() else {
            throw ScryfallError.providerUnavailable
        }
        // Shared with Browse and the Catalog Health export: Scryfall counts
        // every request from this device against the same per-endpoint limit.
        if let url = request.url { try await pacer.acquire(for: url) }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                await breaker.recordFailure(.unreachable)
                throw ScryfallError.providerUnavailable
            }
            await pacer.record(http)
            // A missing card is definitive catalog evidence, but a missing
            // directory/collection endpoint is provider availability trouble
            // from the caller's point of view. The two card endpoints translate
            // this shared transport error to `cardNotFound`; every other
            // endpoint keeps `endpointNotFound` so it cannot become a decoding
            // error and re-enter scanner retry logic.
            if http.statusCode == 404 {
                await breaker.recordSuccess()
                throw ScryfallError.endpointNotFound
            }
            if http.statusCode == 429 {
                let serverRetryAfter = Self.retryAfter(
                    from: http.value(forHTTPHeaderField: "Retry-After"),
                    now: .now
                )
                // A zero/expired header is still a rate-limit signal. Keep a
                // small provider-specific floor so a fleet of newly presented
                // cards cannot turn that response into a tight retry loop.
                let retryAfter = max(
                    serverRetryAfter ?? TCGdexCircuitBreaker.Failure.rateLimited.base,
                    TCGdexCircuitBreaker.Failure.rateLimited.base
                )
                await breaker.recordFailure(
                    .rateLimited,
                    cooldownOverride: retryAfter
                )
                throw ScryfallError.rateLimited(retryAfter: retryAfter)
            }
            guard (200..<300).contains(http.statusCode) else {
                await breaker.recordFailure(.serverError)
                throw ScryfallError.providerUnavailable
            }
            await breaker.recordSuccess()
            return (data, http)
        } catch let error as ScryfallError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            await breaker.recordFailure(.unreachable)
            throw ScryfallError.providerUnavailable
        }
    }

    static let maxRetryAfter: TimeInterval = 24 * 60 * 60

    nonisolated static func retryAfter(from value: String?, now: Date) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value), seconds.isFinite, seconds >= 0 {
            return min(seconds, Self.maxRetryAfter)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map {
            min(max($0.timeIntervalSince(now), 0), Self.maxRetryAfter)
        }
    }

    /// What the scanner is prepared to record, stated explicitly.
    ///
    /// This used to be `frame == "2015"`, which rejected any printing whose frame
    /// metadata differed — including retro-frame reprints and other modern
    /// treatments that carry exactly the printed footer the scanner just read.
    /// Rejecting a card the scanner correctly identified, because of a cosmetic
    /// field, is not accuracy. What actually matters is that the printing has the
    /// modern collector-number footer and is a real single card.
    func validateSupported(_ card: ScryfallCard) throws {
        guard let released = card.releasedAt, released >= Self.modernFooterStart,
              let date = FlexibleDate.parse(released), date <= .now,
              let layout = card.layout, !Self.unsupportedLayouts.contains(layout),
              card.oversized != true else {
            throw ScryfallError.unsupportedPrinting
        }
    }

    private func request(for url: URL, ignoringCache: Bool = false) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.cachePolicy = ignoringCache ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy
        request.setValue(ScanStashUserAgent.value, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        return request
    }

    /// Constructs a lookup URL from path segments rather than interpolating
    /// collector text into a raw URL. This matters for literal Scryfall values
    /// such as `★`, spaces inserted by OCR, and any future collector-number
    /// punctuation that must not become a second path segment.
    static func cardLookupURL(
        setCode: String,
        collectorNumber: String,
        language: String
    ) -> URL? {
        guard let set = encodedPathSegment(setCode.lowercased()),
              let number = encodedPathSegment(collectorNumber),
              let language = encodedPathSegment(language.lowercased()) else {
            return nil
        }
        return URL(string: "https://api.scryfall.com/cards/\(set)/\(number)/\(language)")
    }

    private static func encodedPathSegment(_ value: String) -> String? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(
            CharacterSet(charactersIn: "/?#")
        )
        return value.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    /// Canonicalises text produced by OCR. O/I/L are the known numeric
    /// confusions, so they are corrected only on this side of the identity
    /// comparison.
    static func canonicalScannedCollectorNumber(_ value: String) -> String {
        canonicalNumber(value, correctingOCR: true)
    }

    /// Canonicalises Scryfall's authoritative collector number without applying
    /// OCR corrections. Leading zeroes and case are presentation differences;
    /// O/I/L in the provider value are data and must remain data.
    static func canonicalProviderCollectorNumber(_ value: String) -> String {
        canonicalNumber(value, correctingOCR: false)
    }

    private static func canonicalNumber(_ value: String, correctingOCR: Bool) -> String {
        let compact = value.filter { !$0.isWhitespace }
        guard !compact.isEmpty else { return compact }

        let numericCharacters = correctingOCR
            ? Set("0123456789OILoil")
            : Set("0123456789")
        var numericText = ""
        for character in compact {
            guard numericCharacters.contains(character) else { break }
            numericText.append(character)
        }
        guard !numericText.isEmpty else {
            return compact.lowercased()
        }

        let numeric = correctingOCR
            ? ScanText.normalizedInteger(numericText.uppercased())
            : Int(numericText)
        guard let numeric else { return compact.lowercased() }
        return String(numeric) + compact.dropFirst(numericText.count).lowercased()
    }
}

/// Session-scoped, coalescing cache for Scryfall's relatively static set
/// directory. The actor prevents a burst of token/art-card scans from starting
/// one `/sets` request per identifier.
private actor ScryfallChildSetCache {
    private let lifetime: TimeInterval = 60 * 60
    private var cached: [String: [MagicChildSet]]?
    private var fetchedAt: Date?
    private var inFlight: Task<[String: [MagicChildSet]], Error>?

    func value(
        loader: @escaping @Sendable () async throws -> [String: [MagicChildSet]]
    ) async throws -> [String: [MagicChildSet]] {
        if let cached, let fetchedAt, fetchedAt.isFresh(within: lifetime, at: .now) {
            return cached
        }
        if let inFlight { return try await inFlight.value }

        let task = Task { try await loader() }
        inFlight = task
        defer { inFlight = nil }
        let value = try await task.value
        cached = value
        fetchedAt = .now
        return value
    }
}

struct CatalogSetReference: Decodable, Sendable {
    let id: String
    let name: String
    /// Present in TCGdex's set directory and absent in Scryfall's. Existing
    /// name-based consumers deliberately ignore it; historical scan candidacy
    /// uses `official` because that is the denominator printed on the card.
    let cardCount: TCGdexCardCount?
}

struct PokemonCatalogCardIdentity: Equatable, Hashable, Sendable {
    let providerID: String
    let setID: String
    let setName: String
    let localID: String
    let name: String
    /// Presentation metadata for the one-tap printing picker. It is not part
    /// of catalog identity: providers may revise a release date without
    /// changing which card record the user selected.
    let releaseYear: Int?
    let thumbnailURL: URL?

    init(
        providerID: String,
        setID: String,
        setName: String,
        localID: String,
        name: String,
        releaseYear: Int? = nil,
        thumbnailURL: URL? = nil
    ) {
        self.providerID = providerID
        self.setID = setID
        self.setName = setName
        self.localID = localID
        self.name = name
        self.releaseYear = releaseYear
        self.thumbnailURL = thumbnailURL
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.providerID == rhs.providerID
            && lhs.setID == rhs.setID
            && lhs.setName == rhs.setName
            && lhs.localID == rhs.localID
            && lhs.name == rhs.name
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(providerID)
        hasher.combine(setID)
        hasher.combine(setName)
        hasher.combine(localID)
        hasher.combine(name)
    }

    /// Short, collector-facing copy for the identity choice bar. Full set
    /// names remain on the resolved card; this label only has to make two
    /// legitimate printings easy to distinguish under a thumb.
    var choiceLabel: String {
        let conciseName = Self.conciseSetName(setName)
        if let label = PokemonReviewedArtworkCatalog.printingLabel(for: providerID, setID: setID) {
            return "\(conciseName) · \(label)"
        }
        guard let releaseYear else { return conciseName }
        return "\(conciseName) · \(releaseYear)"
    }

    private static func conciseSetName(_ raw: String) -> String {
        let suffixes = [
            " Celebration Classic Collection",
            " Celebrations Classic Collection",
            " Classic Collection"
        ]
        let lowercased = raw.lowercased()
        for suffix in suffixes {
            guard lowercased.hasSuffix(suffix.lowercased()) else { continue }
            let prefix = String(raw.dropLast(suffix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty {
                return "\(prefix) Classic"
            }
        }
        return raw
    }
}

enum PokemonHistoricalIdentityResolution: Equatable, Sendable {
    case unique(PokemonCatalogCardIdentity)
    case ambiguous([PokemonCatalogCardIdentity])
    case unsupported
}

/// Pure, strict historical matching policy. Network and caching live outside
/// this type so every collision can be tested with deterministic fixtures.
enum PokemonHistoricalIdentityResolver {
    // Each reviewed Celebrations reprint shares its footer with this exact
    // original. Incomplete or contradictory catalog data cannot establish a
    // unique reprint; both automatic paths must require an explicit choice.
    private static let reviewedReprintOriginalIDs: [String: String] = [
        "cel25cc-cc001": "base1-2",
        "cel25cc-cc002": "base1-4",
        "cel25cc-cc003": "base1-15",
        "cel25cc-cc004": "base1-73",
        "cel25cc-cc005": "base5-8",
        "cel25cc-cc006": "base5-15",
        "cel25cc-cc007": "gym2-15",
        "cel25cc-cc009": "neo1-20",
        "cel25cc-cc010": "neo3-66",
        "cel25cc-cc011": "ex4-9",
        "cel25cc-cc012": "ex7-86",
        "cel25cc-cc013": "ex12-88",
        "cel25cc-cc014": "ex15-93",
        "cel25cc-cc015": "pop5-17",
        "cel25cc-cc016": "dp4-15",
        "cel25cc-cc017": "pl2-109",
        "cel25cc-cc018": "pl3-145",
        "cel25cc-cc019": "hgss1-107",
        "cel25cc-cc020": "bw1-113",
        "cel25cc-cc021": "bw1-114",
        "cel25cc-cc022": "bw4-54",
        "cel25cc-cc023": "xy1-97",
        "cel25cc-cc024": "xy6-76",
        "cel25cc-cc025": "sm2-60"
    ]

    static func reviewedOriginalProviderID(forReprintID providerID: String) -> String? {
        reviewedReprintOriginalIDs[providerID.lowercased()]
    }

    /// Subset denominators describe a gallery or holo sequence rather than the
    /// containing set. They therefore cannot be derived from `cardCount` and
    /// remain an explicit numbering-scheme mapping.
    private static let subsetCandidateSets: [String: [Int: [String]]] = [
        "H": [32: ["ecard2", "ecard3"]],
        "TG": [30: ["swsh9tg", "swsh10tg", "swsh11tg", "swsh12tg"]],
        "GG": [70: ["swsh12.5gg"]],
        "RC": [25: ["bw11"], 32: ["g1"]],
        // Shiny Vault: Hidden Fates `SV1/SV94`, Shining Fates `SV001/SV122`.
        "SV": [94: ["sma"], 122: ["swsh4.5sv"]]
    ]

    private static let standaloneSets: [String: String] = {
        var sets = ["ONE": "hgss1", "TWO": "hgss2", "THREE": "hgss3", "FOUR": "hgss4"]
        let families = [
            ("AR", 1...9, "pl4"), ("SH", 1...3, "dp7"), ("SH", 4...6, "pl1"),
            ("SH", 7...9, "pl3"), ("SH", 10...12, "pl4"), ("RT", 1...6, "pl2"),
            ("SL", 1...11, "col1")
        ]
        for (prefix, numbers, setID) in families {
            for number in numbers { sets["\(prefix)\(number)"] = setID }
        }
        return sets
    }()

    static func standaloneSetID(for localID: String) -> String? {
        standaloneSets[localID.uppercased()]
    }

    /// Whether the printed numbering shape is one this resolver understands.
    /// Ordinary denominators remain open-ended; the live directory decides
    /// whether any sets actually publish that official count.
    static func canAttempt(_ number: PokemonPrintedNumberEvidence) -> Bool {
        switch number.scheme {
        case .officialSet:
            return number.denominator.map { $0 > 0 } ?? false
        case let .subset(prefix):
            return number.denominator.flatMap { subsetCandidateSets[prefix]?[$0] } != nil
        case .standalone:
            return standaloneSetID(for: number.localID) != nil
        }
    }

    static func candidateSetIDs(
        for evidence: PokemonHistoricalScanEvidence,
        in directory: [CatalogSetReference]
    ) -> [String] {
        candidateSetIDs(for: evidence.number, in: directory)
    }

    /// Membership descriptors are an additional source of candidate
    /// identities. They are intentionally unioned with the live provider
    /// directory instead of taking precedence over it: a shared printed
    /// number is a real collision, and uniqueness is decided only after both
    /// candidate pools have been merged.
    static func candidateSetIDs(
        for evidence: PokemonHistoricalScanEvidence,
        in directory: [CatalogSetReference],
        registry: PokemonCatalogRegistry
    ) -> [String] {
        Array(
            Set(
                candidateSetIDs(for: evidence, in: directory)
                    .filter { !registry.isScanDisabled(forProviderSetID: $0) }
                    + membershipSetIDs(for: evidence, in: registry)
            )
        )
        .map { $0.lowercased() }
        .sorted()
    }

    static func membershipSetIDs(
        for evidence: PokemonHistoricalScanEvidence,
        in registry: PokemonCatalogRegistry
    ) -> [String] {
        guard case .officialSet = evidence.number.scheme else { return [] }
        return Array(
            Set(membershipIdentities(for: evidence, in: registry).map { $0.setID.lowercased() })
        ).sorted()
    }

    static func membershipIdentities(
        for evidence: PokemonHistoricalScanEvidence,
        in registry: PokemonCatalogRegistry
    ) -> [PokemonCatalogCardIdentity] {
        let numberedMembers = membershipIdentities(for: evidence.number, in: registry)
        let matchingIndices = PokemonNameMatcher.matches(
            numberedMembers.map(\.name),
            readings: evidence.titleCandidates
        )
        return matchingIndices.map { numberedMembers[$0] }
    }

    static func membershipIdentities(
        for number: PokemonPrintedNumberEvidence,
        in registry: PokemonCatalogRegistry
    ) -> [PokemonCatalogCardIdentity] {
        guard case .officialSet = number.scheme else { return [] }
        let localID = canonicalLocalID(number.localID)
        var numberedMembers: [PokemonCatalogCardIdentity] = []
        for descriptor in registry.membershipDescriptors {
            guard let recognition = descriptor.membershipRecognition else { continue }
            for member in recognition.members {
                guard member.printedDenominator == number.denominator,
                      canonicalLocalID(member.printedLocalID) == localID else {
                    continue
                }
                numberedMembers.append(
                    PokemonCatalogCardIdentity(
                        providerID: member.providerCardID,
                        setID: descriptor.providerSetID,
                        setName: descriptor.displayName ?? descriptor.providerSetID,
                        localID: member.printedLocalID,
                        name: member.canonicalName,
                        releaseYear: descriptor.releaseDate.flatMap(FlexibleDate.parse).map {
                            Calendar(identifier: .gregorian).component(.year, from: $0)
                        }
                    )
                )
            }
        }
        var seenProviderIDs: Set<String> = []
        return numberedMembers.filter { identity in
            seenProviderIDs.insert(identity.providerID.lowercased()).inserted
        }
    }

    static func isMembershipIdentity(
        _ identity: PokemonCatalogCardIdentity,
        for number: PokemonPrintedNumberEvidence,
        in registry: PokemonCatalogRegistry
    ) -> Bool {
        membershipIdentities(for: number, in: registry).contains { member in
            member.providerID.caseInsensitiveCompare(identity.providerID) == .orderedSame
                && member.setID.caseInsensitiveCompare(identity.setID) == .orderedSame
                && canonicalLocalID(member.localID) == canonicalLocalID(identity.localID)
                && CatalogIdentityNormalization.canonicalText(member.name)
                    == CatalogIdentityNormalization.canonicalText(identity.name)
        }
    }

    static func candidateSetIDs(
        for number: PokemonPrintedNumberEvidence,
        in directory: [CatalogSetReference]
    ) -> [String] {
        let ids: [String]
        switch number.scheme {
        case .officialSet:
            guard let denominator = number.denominator, denominator > 0 else { return [] }
            ids = directory.compactMap { set in
                set.cardCount?.official == denominator ? set.id : nil
            }
        case let .subset(prefix):
            ids = number.denominator.flatMap { subsetCandidateSets[prefix]?[$0] } ?? []
        case .standalone:
            ids = standaloneSetID(for: number.localID).map { [$0] } ?? []
        }
        return Array(Set(ids.map { $0.lowercased() })).sorted()
    }

    static func resolve(
        _ evidence: PokemonHistoricalScanEvidence,
        candidateSetIDs: [String],
        in cards: [PokemonCatalogCardIdentity]
    ) -> PokemonHistoricalIdentityResolution {
        let setIDs = Set(candidateSetIDs.map { $0.lowercased() })
        guard !setIDs.isEmpty else { return .unsupported }

        let localID = canonicalLocalID(evidence.number.localID)
        let numberedCandidates = cards.filter { card in
            setIDs.contains(card.setID.lowercased())
                && canonicalLocalID(card.localID) == localID
                && !PokemonFinishMinimumCatalog.isUnnumbered(cardID: card.providerID)
        }
        let matchingIndices = PokemonNameMatcher.matches(
            numberedCandidates.map(\.name),
            readings: evidence.titleCandidates
        )
        let matches = matchingIndices.map { numberedCandidates[$0] }
        let unique = Dictionary(
            matches.map { ($0.providerID.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        ).values.sorted {
            if $0.setID != $1.setID { return $0.setID < $1.setID }
            return $0.providerID < $1.providerID
        }

        switch unique.count {
        case 1: return .unique(unique[0])
        case 2...: return .ambiguous(unique)
        default: return .unsupported
        }
    }

    static func identities(in catalogs: [TCGdexSetCatalog]) -> [PokemonCatalogCardIdentity] {
        catalogs.flatMap { set in
            set.cards.map { card in
                PokemonCatalogCardIdentity(
                    providerID: card.id,
                    setID: set.id,
                    setName: set.name,
                    localID: card.localId,
                    name: card.name,
                    releaseYear: set.releaseDate.flatMap(FlexibleDate.parse).map {
                        Calendar(identifier: .gregorian).component(.year, from: $0)
                    }
                )
            }
        }
    }

    static func canonicalLocalID(_ raw: String) -> String {
        let compact = raw.uppercased().filter { !$0.isWhitespace }
        let prefix = compact.prefix { $0.isLetter }
        let suffix = compact.dropFirst(prefix.count)
        guard let number = Int(suffix) else { return compact }
        return "\(prefix)\(number)"
    }
}

/// One entry in a Scryfall `/cards/collection` request.
///
/// Scryfall accepts `set` + `collector_number`, `set` + `name`, or an exact ID.
/// A name response does not establish a complete physical-printing family.
/// PLST imports require a composite collector such as `MM2-48` or an exact
/// UUID; ULST has its own numeric collectors and uses exact set/number lookup.
struct ScryfallCardIdentifier: Encodable, Hashable, Sendable {
    /// Scryfall's collection endpoint accepts an exact card id as well as the
    /// set/collector-number form. Exact ids are the only safe identifier for
    /// the treatment migration: set plus number can still name more than one
    /// printing across Magic's history.
    let id: String?
    let set: String?
    let collectorNumber: String?
    let name: String?

    init(set: String, collectorNumber: String) {
        self.id = nil
        self.set = set
        self.collectorNumber = collectorNumber
        self.name = nil
    }

    init(set: String, name: String) {
        self.id = nil
        self.set = set
        self.collectorNumber = nil
        self.name = name
    }

    init(id: String) {
        self.id = id
        self.set = nil
        self.collectorNumber = nil
        self.name = nil
    }

    enum CodingKeys: String, CodingKey {
        case id
        case set
        case collectorNumber = "collector_number"
        case name
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let id {
            try container.encode(id, forKey: .id)
            return
        }
        guard let set else {
            throw EncodingError.invalidValue(
                self,
                EncodingError.Context(
                    codingPath: encoder.codingPath,
                    debugDescription: "A Scryfall collection identifier needs an id or set"
                )
            )
        }
        try container.encode(set, forKey: .set)
        try container.encodeIfPresent(collectorNumber, forKey: .collectorNumber)
        try container.encodeIfPresent(name, forKey: .name)
    }
}

private struct ScryfallCollectionRequest: Encodable {
    let identifiers: [ScryfallCardIdentifier]
}

/// A `/cards/collection` answer: the cards found, and the IDs Scryfall
/// reports in `not_found`, lowercased, in order. Nil when the response has no
/// `not_found` list, so it cannot account for an omitted card.
struct ScryfallCollectionResult: Sendable {
    let cards: [ScryfallCard]
    let notFoundIDs: [String]?
}

private struct ScryfallCollectionResponse: Decodable {
    let data: [ScryfallCard]
    let notFound: [NotFoundIdentifier]?

    /// Scryfall echoes each unmatched identifier as it was sent. Only exact
    /// IDs are matched back to requests.
    struct NotFoundIdentifier: Decodable {
        let id: String?
    }

    enum CodingKeys: String, CodingKey {
        case data
        case notFound = "not_found"
    }
}

private struct ScryfallSetDirectory: Decodable {
    let data: [ScryfallSet]
}

private struct ScryfallSet: Decodable {
    let code: String
    let name: String
    let digital: Bool
    let setType: String?
    let releasedAt: String?
    let printedSize: Int?
    /// The set whose footer is printed on these cards.
    ///
    /// Tokens and art cards never print their own Scryfall code. A Clue token
    /// from Marvel Super Heroes reads `T 0017 MSH EN` — the *parent's* code —
    /// while Scryfall files it under `tmsh`. Without this field there is no way
    /// to get from what is printed to what is stored.
    let parentSetCode: String?

    enum CodingKeys: String, CodingKey {
        case code, name, digital
        case setType = "set_type"
        case releasedAt = "released_at"
        case printedSize = "printed_size"
        case parentSetCode = "parent_set_code"
    }
}

/// One Scryfall set that holds tokens or art cards for a parent set.
///
/// Built from the same directory response the scanner already fetches, so
/// supporting tokens costs no extra request.
struct MagicChildSet: Equatable, Sendable {
    let code: String
    let name: String
    let parentCode: String
    let setType: String
    let contentKind: MagicContentKind
}
