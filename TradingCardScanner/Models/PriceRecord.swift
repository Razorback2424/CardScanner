import Foundation
import SwiftData

/// Where a number came from. Stored so a mapping that later turns out to be
/// wrong can be found and re-evaluated rather than silently living on.
enum PriceSource: String, Codable, Hashable, Sendable {
    case tcgplayer
    case tcgCSV
    case scryfall
    /// Legacy decode-only provenance. New catalog lookups never produce this
    /// source: Cardmarket's native-currency figure is not a USD quote.
    case cardmarket
    /// The product-level fallback, consulted only for cards the catalog cannot
    /// price. Quotes USD.
    case justTCG
    case importedCSV

    var label: String {
        switch self {
        case .tcgplayer: return "TCGplayer"
        case .tcgCSV: return "TCGplayer via TCGCSV"
        case .scryfall: return "Scryfall"
        case .cardmarket: return "Cardmarket"
        case .justTCG: return "JustTCG"
        case .importedCSV: return "Imported CSV"
        }
    }

    /// Whether the provider publishes its own "this data is current through"
    /// timestamp. When it does not, the app may only ever say when *it* checked.
    var publishesSourceTimestamp: Bool {
        switch self {
        case .tcgplayer: return true
        case .tcgCSV: return false
        case .scryfall: return false
        case .cardmarket: return true
        case .justTCG: return true
        case .importedCSV: return true
        }
    }
}

/// The single eligibility rule for a value entering a USD portfolio total.
/// Historical and provider-detail surfaces may retain a source's native
/// currency. Current collection and portfolio valuation requires a USD quote.
enum PortfolioPriceEligibility {
    /// Returns the only value that is allowed to enter the USD portfolio
    /// total. Providers may still publish and store a native-currency amount,
    /// but no caller may treat that amount as dollars without an exchange-rate
    /// policy.
    static func eligibleUnitPrice(amount: Double?, currencyCode: String) -> Money? {
        guard currencyCode.caseInsensitiveCompare("USD") == .orderedSame,
              let amount, amount >= 0 else { return nil }
        return Money(rounding: amount)
    }

    static func participatesInPortfolioValue(
        amount: Double?,
        currencyCode: String
    ) -> Bool {
        eligibleUnitPrice(amount: amount, currencyCode: currencyCode) != nil
    }
}

/// One price observation for one physical variant of one printing.
///
/// Deliberately not a field on the card. A card does not "cost $42 forever"; what
/// is true is that this physical variant's latest known market price was $42 as
/// of a particular moment, from a particular source. That is a mutable
/// observation with its own lifecycle, and it is shared by every copy the user
/// owns — eight copies of one printing are one price to refresh, not eight.
@Model
final class PriceRecord {
    // CloudKit does not support unique constraints, so uniqueness for this key
    // is enforced in code (PriceStore fetches by `key` before every insert)
    // rather than by the store.
    @Attribute var key: String = ""

    var game: String = ""
    var printingID: String = ""
    var variantID: String?
    /// Treatment identity is persisted separately from `variantID`; a Magic
    /// foil can be ordinary foil or a named foil treatment, and those prices
    /// must never collapse onto one record. The default preserves rows written
    /// before treatment identity existed.
    var magicTreatmentIDsRaw: [String] = []

    /// Legacy persisted amount slot. `currencyCode` qualifies the stored value;
    /// despite this property's historical name, old records may contain native
    /// currency observations. Current valuation must use
    /// `effectiveUnitMarketPriceUSD`.
    var unitMarketPriceUSD: Double?
    var currencyCode: String = "USD"

    var sourceRaw: String?
    /// The provider-side listing the number was read from, e.g. `reverse-holofoil`.
    var sourceVariantID: String?
    var catalogPriceIdentity: String?
    /// When the *market data* is current through, per the provider.
    var sourceUpdatedAt: Date?
    /// When this app last retrieved the value it is currently showing.
    var fetchedAt: Date?
    /// Last timestamp established by an actual JustTCG refresh response. A
    /// price imported from Browse may come from a stale catalog cache and
    /// cannot safely authorize a later `updated_after` request.
    var justTCGFetchedAt: Date? = nil
    /// When this app last asked, successfully or not.
    ///
    /// Deliberately not a freshness signal on its own: `recordFailure` sets it
    /// too, so a 3 PM failure would report as "checked at 3 PM" while erasing
    /// any trace of a good 9 AM check. Use `lastSuccessfulCheckAt` for anything
    /// that needs to know the app actually got an answer.
    var lastCheckedAt: Date?
    /// When this app last received a real answer — a price, or an explicit
    /// "nothing for this variant". Untouched by failures, so a later failure
    /// can never overwrite the evidence of an earlier success.
    var lastSuccessfulCheckAt: Date?
    // MARK: - Market metadata
    //
    // All optional, so every record written before these existed keeps working
    // untouched.

    var itemKindRaw: String?
    /// The vendor's stable card UUID this observation came from.
    var canonicalMarketID: String?
    /// The vendor's stable *variant* UUID — the exact object priced.
    var marketVariantID: String?
    /// Finish/edition evidence returned with an exact graded market binding.
    var gradedPrinting: String?
    var marketRegionRaw: String?
    /// The vendor's own "this game was repriced at" clock, distinct from both
    /// when the app checked and when this variant's price last moved. Used to
    /// avoid spending a request on a game that has not been repriced.
    var providerGameUpdatedAt: Date?

    // Reserved summary statistics for a future explicit detail-history request.
    // Current detail screens do not fetch provider history; refreshes omit it.
    var historyObservationCount: Int?
    var periodChangeCount: Int?
    var periodLow: Double?
    var periodHigh: Double?
    var coefficientOfVariation: Double?

    var itemKind: CollectionItemKind? {
        itemKindRaw.flatMap(CollectionItemKind.init(rawValue:))
    }

    /// Set when the most recent attempt failed. Cleared on the next success, so a
    /// stale-but-real price is never replaced by nothing.
    var lastFailureAt: Date?
    /// Stable support-facing diagnosis for rejected data or request failures.
    var lastFailureReasonRaw: String?
    /// A successful graded lookup can confirm that the card is tracked while
    /// its exact grade is absent. Keep a compact summary for collection detail.
    var gradedMarketCoverageJSON: String?

    /// The last time this record's value was explicitly withdrawn because it
    /// was attached to the wrong market variant. The observation log is the
    /// historical source of truth; this synced watermark is the read-path
    /// guard that keeps collection/detail surfaces (which only receive
    /// `PriceRecord`s) from resurrecting the withdrawn amount.
    var invalidatedAt: Date?
    /// Provider deadline carried by an adopted current quote (e.g. JustTCG
    /// fallback). Nil for sources without a quote expiry deadline and older
    /// records.
    var priceExpiresAt: Date? = nil

    init(
        key: String,
        game: CardGame,
        printingID: String,
        variantID: String?,
        magicTreatmentIDs: [String] = []
    ) {
        self.key = key
        self.game = game.rawValue
        self.printingID = printingID
        self.variantID = variantID
        self.magicTreatmentIDsRaw = MagicTreatmentKeyCodec.storedIDs(from: magicTreatmentIDs)
    }

    static func key(
        game: CardGame,
        printingID: String,
        variantID: String?,
        treatmentIDs: [String] = []
    ) -> String {
        let base = "\(game.rawValue):\(printingID):\(variantID ?? "-")"
        guard game == .magic else { return base }
        return MagicTreatmentKeyCodec.appendPriceSuffix(to: base, rawIDs: treatmentIDs)
    }

    var source: PriceSource? {
        sourceRaw.flatMap(PriceSource.init(rawValue:))
    }

    var gradedMarketCoverage: GradedMarketCoverage? {
        get {
            guard let gradedMarketCoverageJSON,
                  let data = gradedMarketCoverageJSON.data(using: .utf8) else { return nil }
            return (try? JSONDecoder().decode(GradedMarketCoverage.self, from: data))
                ?? (try? JSONDecoder().decode(GradedRecordEvidence.self, from: data))?.coverage
        }
        set {
            let envelope = GradedRecordEvidence(coverage: newValue, quote: exactGradedQuoteEvidence)
            guard newValue != nil || envelope.quote != nil,
                  let data = try? JSONEncoder().encode(envelope) else {
                gradedMarketCoverageJSON = nil
                return
            }
            gradedMarketCoverageJSON = String(data: data, encoding: .utf8)
        }
    }

    var exactGradedQuoteEvidence: ExactGradedQuoteEvidence? {
        get {
            guard let data = gradedMarketCoverageJSON?.data(using: .utf8) else { return nil }
            return (try? JSONDecoder().decode(GradedRecordEvidence.self, from: data))?.quote
        }
        set {
            let envelope = GradedRecordEvidence(coverage: gradedMarketCoverage, quote: newValue)
            guard envelope.coverage != nil || newValue != nil,
                  let data = try? JSONEncoder().encode(envelope) else {
                gradedMarketCoverageJSON = nil
                return
            }
            gradedMarketCoverageJSON = String(data: data, encoding: .utf8)
        }
    }

    var exactGradedQuoteIsWithdrawn: Bool {
        exactGradedQuoteIsWithdrawn(at: .now)
    }

    func exactGradedQuoteIsWithdrawn(at date: Date) -> Bool {
        guard let evidence = exactGradedQuoteEvidence, evidence.checkedAt <= date else { return false }
        return evidence.withdrawsCurrentQuote(at: date)
    }

    /// Returns whether a quote predates the value currently stored on this
    /// record. A timestamp more than five minutes ahead of the device clock is
    /// treated as clock skew, so a later quote can repair the record after the
    /// clock is corrected.
    func isStale(_ price: NormalizedPrice, now: Date) -> Bool {
        guard let fetchedAt else { return false }
        return price.fetchedAt < fetchedAt
            && fetchedAt <= now.addingTimeInterval(5 * 60)
    }

    @discardableResult
    func apply(_ price: NormalizedPrice) -> Bool {
        guard price.unitMarketPriceUSD.isFinite, price.unitMarketPriceUSD >= 0 else {
            return false
        }
        // A response learned before an invalidation is stale evidence. It may
        // still be useful in the append-only history, but it must not restore
        // the mutable record's value or clear the invalidation watermark.
        if let invalidatedAt, price.fetchedAt <= invalidatedAt { return false }

        unitMarketPriceUSD = price.unitMarketPriceUSD
        currencyCode = price.currencyCode
        sourceRaw = price.source.rawValue
        sourceVariantID = price.sourceVariantID
        sourceUpdatedAt = price.sourceUpdatedAt
        fetchedAt = price.fetchedAt
        justTCGFetchedAt = nil
        lastCheckedAt = price.fetchedAt
        lastSuccessfulCheckAt = price.fetchedAt
        lastFailureAt = nil
        lastFailureReasonRaw = nil
        gradedMarketCoverageJSON = nil
        self.invalidatedAt = nil
        priceExpiresAt = price.expiresAt
        catalogPriceIdentity = price.catalogIdentity
        return true
    }

    /// Keeps the exact per-variant market value supplied by an import while
    /// leaving the record eligible for an immediate live provider check.
    @discardableResult
    func applyImported(amount: Double, sourceUpdatedAt: Date?, importedAt: Date = .now) -> Bool {
        guard amount.isFinite, amount >= 0 else { return false }
        if let invalidatedAt, importedAt <= invalidatedAt { return false }

        unitMarketPriceUSD = amount
        currencyCode = "USD"
        sourceRaw = PriceSource.importedCSV.rawValue
        sourceVariantID = variantID
        self.sourceUpdatedAt = sourceUpdatedAt
        fetchedAt = importedAt
        justTCGFetchedAt = nil
        // An import is not a provider check. Leaving both check fields empty
        // keeps the row eligible for an immediate live check and keeps the
        // imported value out of today's coverage numbers.
        lastCheckedAt = nil
        lastSuccessfulCheckAt = nil
        lastFailureAt = nil
        lastFailureReasonRaw = nil
        gradedMarketCoverageJSON = nil
        invalidatedAt = nil
        priceExpiresAt = nil
        return true
    }

    /// Withdraws the current amount without pretending that the provider
    /// answered "no price". A later valid observation is allowed to replace
    /// this state through `apply(_:)` or `applyImported`.
    @discardableResult
    func invalidate(at date: Date) -> Bool {
        if let invalidatedAt, invalidatedAt > date { return false }
        if invalidatedAt == nil, let fetchedAt, fetchedAt > date { return false }
        invalidatedAt = date
        unitMarketPriceUSD = nil
        return true
    }

    var isInvalidated: Bool { invalidatedAt != nil }

    /// The amount that a read path may safely expose. Keeping this derived
    /// property next to the mutable record makes the invalidation rule explicit
    /// for services that do not have access to the local observation log.
    var effectiveUnitMarketPriceUSD: Double? {
        effectiveUnitMarketPriceUSD(at: .now)
    }

    /// An exact graded null observation withdraws present value from the
    /// successful check onward. Earlier portfolio knowledge cutoffs retain
    /// their historical quote rather than inheriting today's unavailability.
    func exactGradedNullQuoteIsWithdrawn(at date: Date) -> Bool {
        if let evidence = exactGradedQuoteEvidence, evidence.marketPriceMissing == true {
            return evidence.checkedAt <= date
        }
        guard lastFailureReasonRaw == PricingDiagnosticReason.gradedMarketPriceNull.rawValue else {
            return false
        }
        // An unsuccessful retry advances lastCheckedAt, but does not change
        // the successful null-price observation that withdrew the quote.
        return (lastSuccessfulCheckAt ?? lastCheckedAt).map { $0 <= date } ?? true
    }

    var priceQuoteIsExpired: Bool { priceQuoteIsExpired(at: .now) }

    func priceQuoteIsExpired(at date: Date) -> Bool {
        priceExpiresAt.map { $0 <= date } ?? false
    }

    func effectiveUnitMarketPriceUSD(at date: Date) -> Double? {
        guard !isInvalidated,
              !priceQuoteIsExpired(at: date),
              !exactGradedQuoteIsWithdrawn(at: date),
              !exactGradedNullQuoteIsWithdrawn(at: date),
              !PokemonReviewedPhysicalObjects.requiresReview(priceKey: key),
              currencyCode.caseInsensitiveCompare("USD") == .orderedSame else { return nil }
        return unitMarketPriceUSD
    }

    /// The provider answered and had nothing for this variant. That is a real,
    /// current answer — "unavailable" — not a failure.
    func applyUnavailable(source: PriceSource?, at date: Date) {
        // A provider lacking this exact variant does not invalidate an existing
        // provider observation, including legacy Cardmarket EUR provenance.
        if unitMarketPriceUSD == nil {
            unitMarketPriceUSD = nil
            sourceRaw = source?.rawValue
            sourceVariantID = nil
            sourceUpdatedAt = nil
            fetchedAt = date
            priceExpiresAt = nil
        }
        lastCheckedAt = date
        lastSuccessfulCheckAt = date
        lastFailureAt = nil
    }

    /// The attempt failed. Keep whatever price is already here — and leave
    /// `lastSuccessfulCheckAt` alone, so today's coverage still reflects this
    /// morning's successful check rather than this afternoon's timeout.
    func recordFailure(at date: Date) {
        lastCheckedAt = date
        lastFailureAt = date
    }

    var display: PriceDisplay { display(at: .now) }

    func display(at date: Date) -> PriceDisplay {
        return PriceDisplay(
            // Legacy native-currency observations remain in storage/history,
            // but a current card price must use the portfolio's USD contract.
            amount: effectiveUnitMarketPriceUSD(at: date),
            currencyCode: "USD",
            source: source,
            sourceUpdatedAt: sourceUpdatedAt,
            fetchedAt: fetchedAt,
            lastCheckedAt: lastCheckedAt,
            refreshFailed: lastFailureAt != nil,
            gradedMarketCoverage: gradedMarketCoverage,
            lastKnownGradedAmount: exactGradedNullQuoteIsWithdrawn(at: date)
                ? unitMarketPriceUSD : nil,
            lastKnownGradedAsOf: exactGradedNullQuoteIsWithdrawn(at: date)
                ? sourceUpdatedAt ?? fetchedAt : nil,
            expiresAt: priceExpiresAt
        )
    }
}

/// A price, plus everything needed to say honestly how much it can be trusted.
struct PriceDisplay: Equatable, Sendable {
    enum Freshness: Equatable, Sendable {
        case current
        case stale(days: Int)
        case historical

        var label: String {
            switch self {
            case .current: return String(localized: "Updated today")
            case .stale(days: 1): return String(localized: "Updated 1 day ago · stale")
            case let .stale(days): return String(localized: "Updated \(days) days ago · stale")
            case .historical: return String(localized: "Historical estimate")
            }
        }
    }

    enum State: Equatable, Sendable {
        /// Recent enough to present as the current market price.
        case current
        /// Real, but old enough that the app has to say so.
        case stale
        /// The provider has no price it can attribute to this physical variant.
        case unavailable
        /// Never asked.
        case unknown
    }

    var amount: Double? = nil
    /// The currency `amount` is quoted in. Not decoration: Cardmarket quotes
    /// euros, and formatting a euro figure with a dollar sign would misstate a
    /// number the user makes decisions on.
    var currencyCode: String = "USD"
    var source: PriceSource? = nil
    var sourceUpdatedAt: Date? = nil
    var fetchedAt: Date? = nil
    var lastCheckedAt: Date? = nil
    var refreshFailed: Bool = false
    var gradedMarketCoverage: GradedMarketCoverage? = nil
    /// Preserved for context when the exact slab listing currently has no
    /// market quote. Never contributes to the headline or portfolio total.
    var lastKnownGradedAmount: Double? = nil
    var lastKnownGradedAsOf: Date? = nil
    var expiresAt: Date? = nil

    func isExpired(at date: Date = .now) -> Bool {
        expiresAt.map { $0 <= date } ?? false
    }

    static let unknown = PriceDisplay()

    /// Beyond this, a price is presented as stale rather than current.
    static let staleAfter: TimeInterval = 24 * 60 * 60

    /// The daily TCGCSV market feed publishes once a day (about 20:10 UTC) and
    /// the mirror republishes after it, so a healthy capture is routinely more
    /// than 24 hours old by the next afternoon. Owner-approved 2026-12-09 for
    /// this feed only; every other source keeps `staleAfter`. Measured from the
    /// capture itself: a later check that finds nothing newer never extends it.
    static let dailyMarketFeedStaleAfter: TimeInterval = 36 * 60 * 60

    static func staleAfter(for source: PriceSource?) -> TimeInterval {
        source == .tcgCSV ? dailyMarketFeedStaleAfter : staleAfter
    }

    static func freshness(asOf: Date, now: Date = .now) -> Freshness {
        freshness(asOf: asOf, source: nil, now: now)
    }

    /// Current within the source's own window; historical after 30 days for
    /// every source. Stale ages are still counted in whole 24-hour days.
    static func freshness(asOf: Date, source: PriceSource?, now: Date = .now) -> Freshness {
        let age = now.timeIntervalSince(asOf)
        if age > 30 * staleAfter { return .historical }
        if age > staleAfter(for: source) { return .stale(days: max(1, Int(age / staleAfter))) }
        return .current
    }

    static func datedFreshnessLabel(asOf: Date, source: PriceSource? = nil, now: Date = .now,
                                    calendar: Calendar = .current) -> String {
        let freshness = freshness(asOf: asOf, source: source, now: now)
        let date = asOf.formatted(date: .abbreviated, time: .omitted)
        var label = freshness.label
        if freshness == .current, !calendar.isDate(asOf, inSameDayAs: now) {
            guard isYesterday(asOf, now: now, calendar: calendar) else {
                return String(localized: "Updated \(date)")
            }
            label = String(localized: "Updated yesterday")
        }
        return String(localized: "\(label) · \(date)")
    }

    static func datedFreshnessLabel(asOf: Date, checkedAt: Date?, refreshFailed: Bool = false,
                                    source: PriceSource? = nil,
                                    now: Date = .now, calendar: Calendar = .current) -> String {
        // R7: a check that found nothing newer than a historical (30-day+)
        // capture must still say "Historical estimate", not "Checked today".
        if !refreshFailed, let checkedAt, checkedAt > asOf,
           calendar.isDate(checkedAt, inSameDayAs: now),
           !calendar.isDate(asOf, inSameDayAs: now),
           freshness(asOf: asOf, source: source, now: now) != .historical {
            let hour = calendar.component(.hour, from: checkedAt)
            let checkedPhrase: String
            if hour < 12 {
                checkedPhrase = String(localized: "Checked this morning")
            } else if hour < 17 {
                checkedPhrase = String(localized: "Checked this afternoon")
            } else {
                checkedPhrase = String(localized: "Checked this evening")
            }
            let marketDay = relativeMarketDay(asOf: asOf, now: now, calendar: calendar)
            return String(localized: "\(checkedPhrase) · Market data from \(marketDay)")
        }
        return datedFreshnessLabel(asOf: asOf, source: source, now: now, calendar: calendar)
    }

    static func relativeMarketDay(asOf: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if isYesterday(asOf, now: now, calendar: calendar) { return String(localized: "yesterday") }
        return asOf.formatted(date: .abbreviated, time: .omitted)
    }

    private static func isYesterday(_ asOf: Date, now: Date, calendar: Calendar) -> Bool {
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)) else {
            return false
        }
        return calendar.isDate(asOf, inSameDayAs: yesterday)
    }

    var datedFreshnessLabel: String? {
        guard amount != nil, let effectiveAsOf else { return nil }
        return Self.datedFreshnessLabel(
            asOf: effectiveAsOf,
            checkedAt: lastCheckedAt,
            refreshFailed: refreshFailed,
            source: source
        )
    }

    /// The moment the *market data* is current through, as far as this app can
    /// honestly claim. Falls back to the fetch time only for providers that do
    /// not publish their own timestamp.
    var effectiveAsOf: Date? {
        sourceUpdatedAt ?? fetchedAt
    }

    /// Quote provenance and check attempts are separate facts. A recent check
    /// cannot make an old source quote current, including after a failed fetch.
    var detailAttribution: [String] {
        var lines: [String] = []
        if let source {
            if source == .tcgCSV, let fetchedAt {
                lines.append(String(localized: "TCGplayer daily market snapshot · as of \(fetchedAt.formatted(date: .abbreviated, time: .shortened))"))
            } else if let sourceUpdatedAt {
                lines.append(String(localized: "\(source.label) · price data as of \(sourceUpdatedAt.formatted(date: .abbreviated, time: .shortened))"))
            } else {
                lines.append(String(localized: "\(source.label) · source date unavailable"))
                if let fetchedAt {
                    lines.append(String(localized: "Quote received \(fetchedAt.formatted(date: .abbreviated, time: .shortened))"))
                }
            }
        }
        if let lastCheckedAt {
            lines.append(String(localized: "Last check attempted \(lastCheckedAt.formatted(date: .abbreviated, time: .shortened))"))
        }
        if refreshFailed {
            lines.append(amount == nil
                ? String(localized: "The last price refresh failed.")
                : String(localized: "The last price refresh failed. Showing the previous quote."))
        }
        return lines
    }

    /// The five ways a stored price can stand, decided in one place. `state`
    /// and offline-coverage diagnostics both read this.
    ///
    /// Age is always measured from the provider's own capture (`effectiveAsOf`),
    /// never from when this device downloaded or rechecked it.
    enum Availability: Equatable, Sendable, CaseIterable {
        /// Captured within the last day.
        case current
        /// A real price older than a day, labelled with its date.
        case stale
        /// A real price older than 30 days, shown only as a historical estimate.
        case historical
        /// No check has completed on this device, so nothing is known yet.
        case unchecked
        /// A completed check by the price's own source found no price.
        case confirmedUnavailable
    }

    func availability(now: Date = .now) -> Availability {
        guard lastCheckedAt != nil || fetchedAt != nil else { return .unchecked }
        guard amount != nil, !isExpired(at: now) else { return refreshFailed ? .unchecked : .confirmedUnavailable }
        guard let asOf = effectiveAsOf else { return .stale }
        switch Self.freshness(asOf: asOf, source: source, now: now) {
        case .current: return .current
        case .stale: return .stale
        case .historical: return .historical
        }
    }

    func state(now: Date = .now) -> State {
        switch availability(now: now) {
        case .current: .current
        case .stale, .historical: .stale
        case .unchecked: .unknown
        case .confirmedUnavailable: .unavailable
        }
    }
}

extension PriceDisplay {
    init(_ price: NormalizedPrice, now: Date = .now) {
        self.init(amount: price.isUsableUSD(at: now) ? price.unitMarketPriceUSD : nil,
                  currencyCode: price.currencyCode, source: price.source,
                  sourceUpdatedAt: price.sourceUpdatedAt, fetchedAt: price.fetchedAt,
                  lastCheckedAt: price.fetchedAt, expiresAt: price.expiresAt)
    }
}
