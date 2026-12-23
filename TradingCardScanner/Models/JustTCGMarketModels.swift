import Foundation

// MARK: - Batch lookup

/// One item inside a `POST /v1/cards` batch.
///
/// Modelled as an enum because the vendor requires **exactly one** identifier per
/// item and states a precedence between them. A struct with six optionals would
/// let a caller send two, or none, and find out at runtime; this cannot express
/// either mistake.
///
/// Precedence, vendor's own order, fastest first:
///
///     variantId > tcgplayerSkuId > tcgplayerId > mtgjsonId > scryfallId > cardId
///
/// Once a `variantId` is known it is always the right choice — it identifies the
/// exact printing *and* finish, which is the same granularity the app prices at.
enum JustTCGBatchLookup: Hashable, Sendable {
    case variantID(String)
    case tcgplayerSKUID(String)
    case tcgplayerID(String)
    case mtgjsonID(String)
    case scryfallID(String)
    case cardID(String)

    /// Lower sorts first. Used to pick the best available identifier for a card
    /// rather than whichever one happened to be checked first.
    var precedence: Int {
        switch self {
        case .variantID: return 0
        case .tcgplayerSKUID: return 1
        case .tcgplayerID: return 2
        case .mtgjsonID: return 3
        case .scryfallID: return 4
        case .cardID: return 5
        }
    }

    var wireKey: String {
        switch self {
        case .variantID: return "variantId"
        case .tcgplayerSKUID: return "tcgplayerSkuId"
        case .tcgplayerID: return "tcgplayerId"
        case .mtgjsonID: return "mtgjsonId"
        case .scryfallID: return "scryfallId"
        case .cardID: return "cardId"
        }
    }

    var value: String {
        switch self {
        case let .variantID(v), let .tcgplayerSKUID(v), let .tcgplayerID(v),
             let .mtgjsonID(v), let .scryfallID(v), let .cardID(v):
            return v
        }
    }

    /// The best identifier available, by the vendor's precedence.
    static func best(from candidates: [JustTCGBatchLookup]) -> JustTCGBatchLookup? {
        candidates.min { $0.precedence < $1.precedence }
    }
}

extension JustTCGBatchLookup: Encodable {
    private struct DynamicKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicKey.self)
        guard let key = DynamicKey(stringValue: wireKey) else { return }
        try container.encode(value, forKey: key)
    }
}

/// The body of a batch price request.
struct JustTCGBatchRequest: Encodable, Sendable {
    let items: [JustTCGBatchLookup]
    /// Routine collection pricing never asks for history. History is an order of
    /// magnitude more data. Detail screens request history separately.
    let includePriceHistory: Bool
    /// Only variants the vendor has repriced since this moment. A delta.
    let updatedAfter: Date?

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        for item in items { try container.encode(item) }
    }

    /// The query parameters that accompany the POST body.
    var queryItems: [(String, String)] {
        var query: [(String, String)] = [
            ("include_price_history", includePriceHistory ? "true" : "false")
        ]
        if let updatedAfter {
            query.append(("updated_after", String(Int(updatedAfter.timeIntervalSince1970))))
        }
        return query
    }
}

// MARK: - Responses

struct JustTCGBatchResponse: Decodable, Sendable {
    let data: [JustTCGCard]
    /// Present on every response; the vendor's own view of the allowance.
    let metadata: JustTCGQuotaMetadata?

    enum CodingKeys: String, CodingKey {
        case data
        case metadata = "_metadata"
    }

    /// Every returned variant, flattened and keyed by its stable variant id, so
    /// the coordinator can correlate results back to what it asked for without
    /// relying on array order.
    var variantsByID: [String: (card: JustTCGCard, variant: JustTCGVariant)] {
        var result: [String: (JustTCGCard, JustTCGVariant)] = [:]
        for card in data {
            for variant in card.variants ?? [] {
                guard let id = variant.variantId else { continue }
                result[id] = (card, variant)
            }
        }
        return result
    }
}

/// The small common surface needed to verify a card returned by either API
/// version before accepting one of its variants.
protocol JustTCGCardIdentityFields: Sendable {
    var identityName: String? { get }
    var identityGameID: String? { get }
    var identitySetID: String? { get }
    var identitySetName: String? { get }
    var identityPrintedNumber: String? { get }
}

struct JustTCGCard: Decodable, Sendable, JustTCGCardIdentityFields {
    /// Human-readable slug, e.g. `pokemon-arceus-charizard-holo-rare`.
    let id: String?
    /// The stable UUID. This is what the vendor recommends as a primary key and
    /// what survives their slug changes, so it is what the app persists.
    let uuid: String?
    let name: String?
    let game: String?
    /// The set's slug, e.g. `arceus-pokemon`.
    let set: String?
    /// The set's display name, e.g. `Arceus`.
    let setName: String?
    /// Printed number, e.g. `1/99`. Sealed products carry the literal `N/A`.
    let number: String?
    let rarity: String?
    let tcgplayerId: String?
    let mtgjsonId: String?
    let scryfallId: String?
    let variants: [JustTCGVariant]?

    /// `N/A` is the vendor's way of saying a product has no collector number —
    /// treating it as one would make every sealed product look identically
    /// numbered.
    var printedNumber: String? {
        guard let number, number.caseInsensitiveCompare("N/A") != .orderedSame else { return nil }
        return number
    }

    var identityName: String? { name }
    var identityGameID: String? { game }
    var identitySetID: String? { self.set }
    var identitySetName: String? { setName }
    var identityPrintedNumber: String? { printedNumber }

    /// Identifiers this card can be batched by, best-first.
    var lookupCandidates: [JustTCGBatchLookup] {
        var candidates: [JustTCGBatchLookup] = []
        if let tcgplayerId { candidates.append(.tcgplayerID(tcgplayerId)) }
        if let mtgjsonId { candidates.append(.mtgjsonID(mtgjsonId)) }
        if let scryfallId { candidates.append(.scryfallID(scryfallId)) }
        if let uuid { candidates.append(.cardID(uuid)) }
        return candidates
    }

    private enum CodingKeys: String, CodingKey {
        case id, uuid, name, game, set, number, rarity, variants
        case tcgplayerId, mtgjsonId, scryfallId
        case setName = "set_name"
        case setNameCamelCase = "setName"
        case tcgplayerIdSnakeCase = "tcgplayer_id"
        case mtgjsonIdSnakeCase = "mtgjson_id"
        case scryfallIdSnakeCase = "scryfall_id"
    }

    /// Decoded by hand because this one object mixes key conventions: `set_name`
    /// is snake_case while `tcgplayerSkuId` on the nested variant is camelCase,
    /// both pinned from live responses. Nothing pins the marketplace ids either
    /// way, and getting the spelling wrong is silent — the field decodes as nil,
    /// the card simply has no marketplace id, and sealed products fall back to a
    /// placeholder box instead of showing artwork. Accepting both spellings
    /// removes the guess.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        uuid = try container.decodeIfPresent(String.self, forKey: .uuid)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        game = try container.decodeIfPresent(String.self, forKey: .game)
        set = try container.decodeIfPresent(String.self, forKey: .set)
        number = try container.decodeIfPresent(String.self, forKey: .number)
        rarity = try container.decodeIfPresent(String.self, forKey: .rarity)
        variants = try container.decodeIfPresent([JustTCGVariant].self, forKey: .variants)
        setName = try container.decodeIfPresent(String.self, forKey: .setName)
            ?? container.decodeIfPresent(String.self, forKey: .setNameCamelCase)
        // Published as a number on some rows and a string on others.
        tcgplayerId = Self.identifier(in: container, .tcgplayerId, .tcgplayerIdSnakeCase)
        mtgjsonId = Self.identifier(in: container, .mtgjsonId, .mtgjsonIdSnakeCase)
        scryfallId = Self.identifier(in: container, .scryfallId, .scryfallIdSnakeCase)
    }

    /// Non-throwing on purpose: a marketplace id published as a number under one
    /// spelling must not abort the decode of a card that also carries it as a
    /// string under the other.
    private static func identifier(
        in container: KeyedDecodingContainer<CodingKeys>,
        _ keys: CodingKeys...
    ) -> String? {
        for key in keys {
            if let value = try? container.decodeIfPresent(String.self, forKey: key),
               !value.isEmpty {
                return value
            }
            if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
                return String(value)
            }
        }
        return nil
    }
}

/// `/v2/cards` has its own card schema: `id` is the UUID and both `game` and
/// `set` are objects. Keeping it separate from the v1 model prevents one API
/// version's wire format from breaking the other.
struct JustTCGV2Card: Decodable, Sendable, JustTCGCardIdentityFields {
    let id: String?
    let uuid: String?
    let slug: String?
    let name: String?
    let game: JustTCGV2Game?
    let set: JustTCGV2Set?
    let number: String?
    let rarity: String?
    let externalIDs: JustTCGV2ExternalIDs?
    let variants: [JustTCGVariant]?

    enum CodingKeys: String, CodingKey {
        case id, uuid, slug, name, game, set, number, rarity, variants
        case externalIDs = "external_ids"
    }

    var printedNumber: String? {
        guard let number, number.caseInsensitiveCompare("N/A") != .orderedSame else { return nil }
        return number
    }

    var identityName: String? { name }
    var identityGameID: String? { game?.id ?? game?.name }
    var identitySetID: String? { self.set?.id }
    var identitySetName: String? { self.set?.name }
    var identityPrintedNumber: String? { printedNumber }
}

struct JustTCGV2ExternalIDs: Decodable, Sendable {
    let tcgplayer: String?
    let scryfall: String?

    private enum CodingKeys: String, CodingKey { case tcgplayer, scryfall }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let value = try? container.decode(String.self, forKey: .tcgplayer) {
            tcgplayer = value
        } else {
            tcgplayer = try container.decodeIfPresent(Int.self, forKey: .tcgplayer).map(String.init)
        }
        scryfall = try container.decodeIfPresent(String.self, forKey: .scryfall)
    }
}

struct JustTCGV2Game: Decodable, Sendable {
    let id: String?
    let name: String?
}

struct JustTCGV2Set: Decodable, Sendable {
    let id: String?
    let name: String?
}

struct JustTCGV2CardsResponse: Decodable, Sendable {
    let data: [JustTCGV2Card]
}

extension CodingUserInfoKey {
    /// Set by `PricingProxy.decoder(for:)` while decoding a stale proxy answer.
    static let justTCGStaleAsOf = CodingUserInfoKey(rawValue: "justTCGStaleAsOf")!
}

struct JustTCGVariant: Decodable, Sendable {
    /// When the pricing proxy last fetched this listing, if the answer was past
    /// its freshness window; nil for a fresh answer. A stale listing is shown
    /// and saved under this date, never as checked just now.
    let staleAsOf: Date?
    /// Human-readable slug, e.g. `..._near-mint_holofoil`.
    let id: String?
    /// The stable UUID. **This is the identifier batches are built from** — the
    /// field is `uuid`, not `variantId`, which is worth stating because the
    /// documentation's parameter name is `variantId` and the response's field
    /// name is not.
    let uuid: String?
    /// The API discriminator. Graded lookup must use this stated contract
    /// rather than inferring kind from the optional grading payload.
    let type: String?
    let condition: String?
    let printing: String?
    let language: String?
    /// Second in the vendor's lookup precedence, and it lives on the variant
    /// rather than the card because a SKU is condition- and finish-specific.
    let tcgplayerSkuId: String?
    /// `null` is a real answer meaning "no reliable market price", and is
    /// distinct from the field being absent.
    ///
    /// v1 only. v2 moves the number into `markets` — read `marketPriceUSD`
    /// rather than this, which is nil for every v2 response.
    let price: Double?
    let priceStatus: String?
    let lastKnownPrice: Double?
    let priceExpiresAt: Double?
    /// v2 only. Per-region market blocks.
    let markets: [JustTCGMarket]?
    let currency: String?
    let lastUpdated: Double?
    /// Present only on `/v2/cards` results for graded slabs.
    let grading: JustTCGGrading?
    let priceHistory: [JustTCGHistoryPoint]?

    var historyUSD: [JustTCGHistoryPoint] {
        if let priceHistory, currency == nil || currency?.uppercased() == "USD" {
            return priceHistory
        }
        return usdMarket?.priceHistory ?? []
    }

    // Rolling statistics, returned alongside the price. Populated on every
    // response, so they cost nothing extra and can back a "limited market
    // history" indicator without a second request.
    let priceChange24hr: Double?
    let priceChange7d: Double?
    let minPrice7d: Double?
    let maxPrice7d: Double?
    let covPrice7d: Double?
    let priceChangesCount7d: Int?

    /// What the app sends to identify this exact object.
    var variantId: String? { uuid ?? id }

    /// The market quote, preserving the currency published by the vendor.
    ///
    /// The graded path decodes v2 responses into this type, and v2 nests the
    /// number inside `markets` rather than publishing a flat `price`. Reading
    /// only the flat field meant every graded variant came back with no price
    /// at all — the picker showed grades with nothing beside them and no slab
    /// could ever contribute to a total.
    var marketPrice: (amount: Double, currency: String)? {
        marketPrice(at: .now)
    }

    private func marketPrice(at date: Date) -> (amount: Double, currency: String)? {
        if let status = quoteLifecycle?.status, status != "current" { return nil }
        guard quoteLifecycle?.withdrawsCurrentQuote(at: date) != true,
              quoteLifecycle?.priceExpiresAt.map({ $0 > date }) ?? true else { return nil }
        if let price {
            // v1 normally omits `currency` because its flat price is USD. If
            // it is present, however, it is authoritative and must not be
            // relabeled by the caller.
            return (price, currency ?? "USD")
        }
        guard let market = usdMarket, let amount = market.price else { return nil }
        // v2 market blocks are USD when the provider omits the currency key;
        // unlike the old fallback, this never accepts an explicitly foreign
        // currency.
        return (amount, market.currency ?? "USD")
    }

    /// The USD market price, whichever schema published it. Foreign-currency
    /// quotes are intentionally rejected rather than silently converted.
    var marketPriceUSD: Double? {
        marketPriceUSD(at: .now)
    }

    func marketPriceUSD(at date: Date) -> Double? {
        guard let quote = marketPrice(at: date),
              quote.currency.caseInsensitiveCompare("USD") == .orderedSame else {
            return nil
        }
        return quote.amount
    }

    var updatedAt: Date? {
        if price != nil,
           currency == nil || currency?.caseInsensitiveCompare("USD") == .orderedSame {
            if let lastUpdated { return Date(timeIntervalSince1970: lastUpdated) }
        }
        return usdMarket?.updatedAt.map { Date(timeIntervalSince1970: $0) }
    }

    var quoteLifecycle: JustTCGQuoteLifecycle? {
        let value: JustTCGQuoteLifecycle
        if priceStatus != nil || lastKnownPrice != nil || priceExpiresAt != nil {
            value = .init(status: priceStatus, lastPrice: lastKnownPrice, lastSaleAt: nil,
                priceExpiresAt: priceExpiresAt.flatMap(Self.providerDate))
        } else if let market = usdMarket {
            value = .init(status: market.priceStatus, lastPrice: market.lastPrice,
                lastSaleAt: market.lastSaleAt.flatMap(Self.providerDate),
                priceExpiresAt: market.priceExpiresAt.flatMap(Self.providerDate))
        } else { return nil }
        return value.hasEvidence ? value : nil
    }

    private static func providerDate(_ value: Double) -> Date? {
        value.isFinite ? Date(timeIntervalSince1970: value) : nil
    }

    private var usdMarket: JustTCGMarket? {
        markets?.first {
            guard let currency = $0.currency else { return true }
            return currency.caseInsensitiveCompare("USD") == .orderedSame
        }
    }

    /// Sealed products are priced through the same variant infrastructure as
    /// singles, distinguished by this condition value.
    var isSealed: Bool {
        condition?.caseInsensitiveCompare("Sealed") == .orderedSame
            || condition?.caseInsensitiveCompare("S") == .orderedSame
    }

    enum CodingKeys: String, CodingKey {
        case id, uuid, type, condition, printing, language, tcgplayerSkuId
        case price, currency, lastUpdated, grading, markets, priceHistory, priceStatus, lastKnownPrice, priceExpiresAt
        case priceChange24hr, priceChange7d, minPrice7d, maxPrice7d
        case covPrice7d, priceChangesCount7d
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        staleAsOf = decoder.userInfo[.justTCGStaleAsOf] as? Date
        id = try values.decodeIfPresent(String.self, forKey: .id)
        uuid = try values.decodeIfPresent(String.self, forKey: .uuid)
        type = try values.decodeIfPresent(String.self, forKey: .type)
        condition = try values.decodeIfPresent(String.self, forKey: .condition)
        printing = try values.decodeIfPresent(String.self, forKey: .printing)
        language = try values.decodeIfPresent(String.self, forKey: .language)
        tcgplayerSkuId = try values.decodeIfPresent(String.self, forKey: .tcgplayerSkuId)
        price = try values.decodeIfPresent(Double.self, forKey: .price)
        priceStatus = try values.decodeIfPresent(String.self, forKey: .priceStatus)
        lastKnownPrice = try values.decodeIfPresent(Double.self, forKey: .lastKnownPrice)
        priceExpiresAt = try values.decodeIfPresent(Double.self, forKey: .priceExpiresAt)
        markets = try values.decodeIfPresent([JustTCGMarket].self, forKey: .markets)
        currency = try values.decodeIfPresent(String.self, forKey: .currency)
        lastUpdated = try values.decodeIfPresent(Double.self, forKey: .lastUpdated)
        grading = try values.decodeIfPresent(JustTCGGrading.self, forKey: .grading)
        priceHistory = try values.decodeIfPresent([JustTCGHistoryPoint].self, forKey: .priceHistory)
        priceChange24hr = try values.decodeIfPresent(Double.self, forKey: .priceChange24hr)
        priceChange7d = try values.decodeIfPresent(Double.self, forKey: .priceChange7d)
        minPrice7d = try values.decodeIfPresent(Double.self, forKey: .minPrice7d)
        maxPrice7d = try values.decodeIfPresent(Double.self, forKey: .maxPrice7d)
        covPrice7d = try values.decodeIfPresent(Double.self, forKey: .covPrice7d)
        priceChangesCount7d = try values.decodeIfPresent(Int.self, forKey: .priceChangesCount7d)
    }
}

/// One region's market block on a v2 variant.
struct JustTCGMarket: Decodable, Sendable {
    let region: String?
    let currency: String?
    let price: Double?
    let updatedAt: Double?
    let priceHistory: [JustTCGHistoryPoint]?
    let priceStatus: String?
    let lastPrice: Double?
    let lastSaleAt: Double?
    let priceExpiresAt: Double?

    enum CodingKeys: String, CodingKey {
        case region, currency, price
        case updatedAt = "updated_at"
        case priceHistory = "price_history"
        case priceStatus = "price_status"
        case lastPrice = "last_price"
        case lastSaleAt = "last_sale_at"
        case priceExpiresAt = "price_expires_at"
    }
}

/// Provider lifecycle evidence is separate from the quote amount. Historical
/// `last_price` is never a current value and an HTTP failure creates no evidence.
struct JustTCGQuoteLifecycle: Codable, Hashable, Sendable {
    let status: String?
    let lastPrice: Double?
    let lastSaleAt: Date?
    let priceExpiresAt: Date?

    var hasEvidence: Bool { status != nil || lastPrice != nil || lastSaleAt != nil || priceExpiresAt != nil }
    func isExpired(at date: Date) -> Bool {
        status == "expired" || (status == "current" && priceExpiresAt.map { $0 <= date } == true)
    }
    var wasNeverPriced: Bool { status == "unpriced" }
    func withdrawsCurrentQuote(at date: Date) -> Bool { isExpired(at: date) || wasNeverPriced }
}

struct ExactGradedQuoteEvidence: Codable, Equatable, Sendable {
    let variantID: String
    let lifecycle: JustTCGQuoteLifecycle
    let checkedAt: Date
    let sourceUpdatedAt: Date?
    let marketPriceMissing: Bool?

    init(variantID: String, lifecycle: JustTCGQuoteLifecycle, checkedAt: Date,
         sourceUpdatedAt: Date? = nil, marketPriceMissing: Bool? = nil) {
        self.variantID = variantID
        self.lifecycle = lifecycle
        self.checkedAt = checkedAt
        self.sourceUpdatedAt = sourceUpdatedAt
        self.marketPriceMissing = marketPriceMissing
    }

    func withdrawsCurrentQuote(at date: Date) -> Bool {
        marketPriceMissing == true || lifecycle.withdrawsCurrentQuote(at: date)
    }
}

/// Backward-compatible contents of the existing graded metadata JSON column.
/// Legacy coverage objects still decode; no persistent model field is added.
struct GradedRecordEvidence: Codable {
    var version = 1
    var coverage: GradedMarketCoverage?
    var quote: ExactGradedQuoteEvidence?
}

/// Provider timestamps, never the time the app happened to check a price.
struct JustTCGHistoryPoint: Codable, Equatable, Sendable {
    let p: Double
    let t: Double
}

/// The grading block on a v2 variant.
struct JustTCGGrading: Decodable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case company, grade, qualifier, canonical
        case label
        case gradeLabel = "grade_label"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        company = try container.decodeIfPresent(String.self, forKey: .company)
        grade = try container.decodeIfPresent(Double.self, forKey: .grade)
        qualifier = try container.decodeIfPresent(String.self, forKey: .qualifier)
        canonical = try container.decodeIfPresent(String.self, forKey: .canonical)
        // v2 publishes `grade_label`; the flat `label` spelling is kept so a
        // change back does not silently drop the label again.
        label = try container.decodeIfPresent(String.self, forKey: .label)
            ?? container.decodeIfPresent(String.self, forKey: .gradeLabel)
    }

    let company: String?
    /// Numeric for most slabs; `null` for Authentic, which the vendor models
    /// deliberately rather than inventing a number.
    let grade: Double?
    /// The vendor's ready-to-display grading string, including the company.
    /// It is also the fallback for non-numeric grades such as Authentic.
    let canonical: String?
    let label: String?
    let qualifier: String?

    var gradingCompany: GradingCompany? {
        company.flatMap(GradingCompany.named)
    }

    /// Formatted without a trailing `.0`, so a 10 reads as `10` and a 9.5 as
    /// `9.5`.
    var gradeText: String? {
        guard let grade else { return nil }
        if grade == grade.rounded(), let integer = Int(exactly: grade) {
            return String(integer)
        }
        return String(grade)
    }

    var cardGrade: CardGrade {
        CardGrade(
            value: gradeText,
            label: label ?? (grade == nil ? canonicalLabel : nil),
            qualifier: qualifier
        )
    }

    /// CardGrade stores the company separately, so remove that prefix before
    /// using `canonical` as its non-numeric label. `CGC Authentic` therefore
    /// becomes `CGC Authentic` when displayed, rather than the bare `CGC`.
    private var canonicalLabel: String? {
        guard let canonical = canonical?.trimmingCharacters(in: .whitespacesAndNewlines),
              !canonical.isEmpty else { return nil }
        guard let company = gradingCompany else { return canonical }
        let prefix = company.label
        guard canonical.count >= prefix.count,
              canonical.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame else {
            return canonical
        }
        let suffixStart = canonical.index(canonical.startIndex, offsetBy: prefix.count)
        let suffix = canonical[suffixStart...].trimmingCharacters(in: .whitespacesAndNewlines)
        return suffix.isEmpty ? nil : String(suffix)
    }
}

// MARK: - Discovery

/// One page of market-catalogue results.
///
/// Named apart from Browse's `CatalogPage`, which is cursor-based and belongs to
/// the TCGdex/Scryfall directory. This one is the vendor's, and offset-based.
///
/// Offset-based, because that is what the vendor publishes: `meta` carries
/// `{ total, limit, offset, hasMore }`. There is no cursor.
struct MarketCatalogPage<Element: Sendable>: Sendable {
    let items: [Element]
    let total: Int
    let offset: Int
    let limit: Int
    let hasMore: Bool

    var nextOffset: Int? { hasMore ? offset + limit : nil }
}

/// The `meta` block on a list response.
struct JustTCGListMeta: Decodable, Sendable {
    let total: Int?
    let limit: Int?
    let offset: Int?
    let hasMore: Bool?
}

/// The `_metadata` block, present on every response.
///
/// The vendor reports the live state of the plan's allowance with each reply.
/// That is authoritative in a way a local counter never is — it survives
/// reinstalls, it accounts for requests made from anywhere else, and it cannot
/// drift. Daily usage can correct the ledger's matching UTC daily allowance.
/// Monthly usage belongs to the provider's billing period, not the app's local
/// calendar-month spending budget; metadata supplies no reset-period identity.
struct JustTCGQuotaMetadata: Decodable, Sendable, Equatable {
    let apiPlan: String?
    let apiDailyLimit: Int?
    let apiDailyRequestsUsed: Int?
    let apiDailyRequestsRemaining: Int?
    let apiRequestLimit: Int?
    let apiRequestsUsed: Int?
    let apiRequestsRemaining: Int?

    /// The batch size this plan allows. Free is 20; paid tiers are 100.
    var batchSize: Int {
        guard let limit = apiDailyLimit else { return JustTCGQuota.batchSize }
        return limit <= 100 ? 20 : 100
    }
}

/// A sealed product as it appears in a browse grid.
///
/// Deliberately narrow. The vendor does not document UPC, MSRP, pack counts or
/// product taxonomy, so this type does not carry fields the UI would then be
/// tempted to display as fact.
struct SealedProductSummary: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let name: String
    let setName: String?
    let variantID: String?
    let marketPriceUSD: Double?
    let updatedAt: Date?
    /// Canonical product artwork when it can be resolved from a provider-backed
    /// marketplace ID; otherwise the UI uses a product placeholder.
    let imageURL: URL?
    /// TCGplayer's product identifier. Already known here — the artwork URL is
    /// derived from it — and carried through so an added product can link to
    /// the marketplace without waiting for a refresh to resolve it again.
    var tcgplayerProductID: String? = nil
    /// Original provider retrieval, preserved when a saved Browse page is replayed.
    var retrievedAt: Date? = .now
    var releaseDate: Date? = nil
}

/// A set as the vendor groups it, with its sealed inventory count.
///
/// Sealed browse uses the vendor's own set directory rather than TCGdex's or
/// Scryfall's, because mapping between the two groupings is unreliable and a
/// wrong mapping would show the wrong products.
struct SealedSetSummary: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let name: String
    let sealedCount: Int
    let game: CardGame
    /// The provider's release date, when published. Older cached directories
    /// decode with this left nil and sort after dated sets.
    let releaseDate: Date?
}

enum SealedSetOrdering {
    static func newestFirst(_ sets: [SealedSetSummary]) -> [SealedSetSummary] {
        sets.sorted { lhs, rhs in
            switch (lhs.releaseDate, rhs.releaseDate) {
            case let (left?, right?):
                if left != right { return left > right }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }

            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }
}

/// One purchasable graded variant of a card.
struct GradedVariant: Identifiable, Hashable, Sendable {
    let id: String
    /// The vendor's card handle this variant hangs off, stored on the row so a
    /// refresh can re-find the slab without resolving the card again.
    var cardID: String? = nil
    let company: GradingCompany
    let grade: CardGrade
    /// Exact provider display when available, e.g. `CGC Authentic`.
    let canonical: String?
    let printing: String?
    /// v2 separates language from its bare printing name. Keep that evidence
    /// until binding; losing it can reject Japanese or accept a foreign lane.
    let language: String?
    /// Only populated after an exact reviewed product response passes the
    /// card and physical-variant checks. It is not an imported marketplace ID.
    let verifiedProductID: String?
    private let quotedMarketPriceUSD: Double?
    let updatedAt: Date?
    let quoteLifecycle: JustTCGQuoteLifecycle?
    /// See `JustTCGVariant.staleAsOf`.
    let staleAsOf: Date?

    init(
        id: String,
        cardID: String? = nil,
        company: GradingCompany,
        grade: CardGrade,
        canonical: String? = nil,
        printing: String? = nil,
        language: String? = nil,
        verifiedProductID: String? = nil,
        marketPriceUSD: Double?,
        updatedAt: Date?,
        quoteLifecycle: JustTCGQuoteLifecycle? = nil,
        staleAsOf: Date? = nil
    ) {
        self.id = id
        self.cardID = cardID
        self.company = company
        self.grade = grade
        self.canonical = canonical
        self.printing = printing
        self.language = language
        self.verifiedProductID = verifiedProductID
        self.quotedMarketPriceUSD = marketPriceUSD
        self.updatedAt = updatedAt
        self.quoteLifecycle = quoteLifecycle
        self.staleAsOf = staleAsOf
    }

    var marketPriceUSD: Double? { marketPriceUSD(at: .now) }

    var hasMarketPrice: Bool { quotedMarketPriceUSD != nil }

    func marketPriceUSD(at date: Date) -> Double? {
        guard quoteLifecycle?.withdrawsCurrentQuote(at: date) != true else { return nil }
        return quotedMarketPriceUSD
    }

    /// The existing persisted finish field uses the v1 language-qualified
    /// spelling. Preserve equivalent Japanese evidence without a model change.
    var persistedPrinting: String? {
        guard let printing, let language,
              GradedCardIdentity.matchesLanguage(language, isJapanese: true, requireExplicit: true)
        else { return printing }
        return printing.hasSuffix(" - Japanese") ? printing : printing + " - Japanese"
    }

    var displayName: String {
        if let canonical {
            let trimmed = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return grade.display(company: company)
    }
}

/// Why a successful card-level graded lookup did not produce the exact slab
/// variant the collection owns.
enum GradedMarketCoverageStatus: String, Codable, Equatable, Sendable {
    case cardNotTracked
    case noGradedListings
    case gradeNotListed

    var diagnosticReasonRawValue: String {
        switch self {
        case .cardNotTracked: return "graded_card_not_tracked"
        case .noGradedListings: return "graded_card_no_prices"
        case .gradeNotListed: return "graded_grade_not_tracked"
        }
    }
}

/// A compact, safe-to-sync summary of the graded rows returned for one card.
/// It is context only: callers still bind and price the exact requested grade.
struct GradedMarketCoverage: Codable, Equatable, Sendable {
    struct ListedGrade: Codable, Equatable, Sendable {
        let company: GradingCompany
        let grade: CardGrade
        let canonical: String?
        let marketPriceUSD: Double?
        var printing: String? = nil

        var displayName: String {
            if let canonical, !canonical.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return canonical
            }
            return grade.display(company: company)
        }
    }

    static let maximumListedGrades = 8

    let status: GradedMarketCoverageStatus
    let listedGrades: [ListedGrade]

    init(
        status: GradedMarketCoverageStatus,
        variants: [GradedVariant] = [],
        targetCompany: GradingCompany? = nil,
        targetGrade: CardGrade? = nil
    ) {
        self.status = status
        let targetValue = targetGrade?.value.flatMap(Double.init)
        let ordered = variants.map {
            ListedGrade(
                company: $0.company,
                grade: $0.grade,
                canonical: $0.canonical,
                marketPriceUSD: $0.marketPriceUSD,
                printing: $0.printing
            )
        }.sorted { lhs, rhs in
            let lhsDistance = lhs.grade.value.flatMap(Double.init).map { abs($0 - (targetValue ?? $0)) }
            let rhsDistance = rhs.grade.value.flatMap(Double.init).map { abs($0 - (targetValue ?? $0)) }
            switch (lhsDistance, rhsDistance) {
            case let (left?, right?) where left != right:
                return left < right
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                let lhsCompanyMatch = lhs.company == targetCompany
                let rhsCompanyMatch = rhs.company == targetCompany
                if lhsCompanyMatch != rhsCompanyMatch { return lhsCompanyMatch }
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
        }
        listedGrades = Array(ordered.prefix(Self.maximumListedGrades))
    }
}

// MARK: - Sync checkpoints

/// Where synchronisation with the vendor stands, per game and API version.
///
/// `updated_after` is only safe once a *complete* pass has succeeded. Using it
/// before that would silently skip variants the app has never fetched, and their
/// absence from a delta response is indistinguishable from "unchanged".
struct JustTCGSyncCheckpoint: Codable, Hashable, Sendable {
    let game: String
    let apiVersion: String
    /// The vendor's own "this game was repriced at" clock.
    var providerLastUpdated: Date?
    /// Only set after every batch in a pass succeeded.
    var lastCompleteSyncAt: Date?

    /// Whether a delta request is safe.
    var supportsDeltaSync: Bool { lastCompleteSyncAt != nil }
}

/// How current a stored price is considered.
enum MarketFreshness: Sendable {
    /// The vendor reprices roughly every six to seven hours per game, so asking
    /// more often than that returns the same number and spends quota to do it.
    static let threshold: TimeInterval = 6 * 60 * 60

    /// Whether a price needs refetching.
    ///
    /// A missing price is always eligible: it is the case the fallback exists
    /// for, and no provider clock should hold it back.
    static func needsRefresh(
        amount: Double?,
        checkedAt: Date?,
        providerUpdatedAt: Date?,
        now: Date = .now
    ) -> Bool {
        guard amount != nil, let checkedAt else { return true }
        guard now.timeIntervalSince(checkedAt) >= threshold else { return false }
        // Past the threshold, defer to the provider's clock when it publishes
        // one: if the game has not been repriced since the last check, another
        // request buys the same number.
        guard let providerUpdatedAt else { return true }
        return providerUpdatedAt > checkedAt
    }
}
