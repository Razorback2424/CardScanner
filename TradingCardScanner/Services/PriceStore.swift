import Foundation
import OSLog
import SwiftData

/// Signposts for the measurements the remediation plan's slice 1 gates its
/// later slices on. `OSSignposter` costs a predicate check when no profiler is
/// attached, so these stay compiled in: the numbers that matter come from a
/// real device with a store that has aged, and an instrument you have to add
/// before you can measure is an instrument nobody adds.
enum PerformanceSignpost {
    private static let launchLogger = Logger(subsystem: "TradingCardScanner", category: "Startup")

    /// Console-visible timing for synchronous startup work, including optimized
    /// device builds. A main=true interval measures work without an async hop;
    /// its duration can be correlated with the device's detected hang.
    static func measureLaunch<T>(_ name: StaticString, _ operation: () throws -> T) rethrows -> T {
        let id = makeID()
        let interval = beginInterval(name, id: id, "main=\(currentThreadIsMain)")
        let start = ContinuousClock.now
        let main = currentThreadIsMain
        let stage = String(describing: name)
        launchLogger.notice("phase=begin stage=\(stage, privacy: .public) main=\(main)")
        defer {
            let elapsed = start.duration(to: ContinuousClock.now).components
            let milliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
            endInterval(name, interval, "elapsed_ms=\(milliseconds) main=\(main)")
            launchLogger.notice("phase=end stage=\(stage, privacy: .public) elapsed_ms=\(milliseconds) main=\(main)")
        }
        return try operation()
    }

    static let signposter = OSSignposter(
        subsystem: "TradingCardScanner",
        category: "Performance"
    )

    static func makeID() -> OSSignpostID {
        signposter.makeSignpostID()
    }

    /// Synchronous diagnostic query, also usable from async instrumentation.
    static var currentThreadIsMain: Bool { Thread.isMainThread }

    @discardableResult
    static func beginInterval(
        _ name: StaticString,
        id: OSSignpostID,
        _ metadata: String
    ) -> OSSignpostIntervalState {
        signposter.beginInterval(name, id: id, "\(metadata, privacy: .public)")
    }

    static func endInterval(
        _ name: StaticString,
        _ state: OSSignpostIntervalState,
        _ metadata: String
    ) {
        signposter.endInterval(name, state, "\(metadata, privacy: .public)")
    }

    static func emitEvent(_ name: StaticString, _ argument: String) {
        signposter.emitEvent(name, "\(argument, privacy: .public)")
    }
}

/// A stable diagnosis for an owned item that has no exact market price.
///
/// The raw value is intentionally support-friendly: it is written to diagnostic
/// CSVs and shown in the detail UI, so a screenshot and an export describe the
/// same state without someone having to infer it from a blank price.
enum PricingDiagnosticReason: String, Equatable, Sendable {
    case notChecked = "not_checked"
    case identityResolvedAfterFailedCheck = "identity_resolved_after_failed_check"
    case sealedProductPendingMatch = "sealed_product_match_pending"
    case sealedProductUnmatched = "sealed_product_unmatched"
    case noExactVariantPrice = "no_exact_variant_price"
    case gradedVariantUnavailable = "graded_variant_unavailable"
    case providerRequestFailed = "provider_request_failed"
    case gradedMarketPriceNull = "graded_market_price_null"
    case gradedFinishUnresolved = "graded_finish_unresolved"
    case gradedCardNotTracked = "graded_card_not_tracked"
    case gradedCardHasNoPrices = "graded_card_no_prices"
    case gradedGradeNotTracked = "graded_grade_not_tracked"
    case justTCGVariantUnresolved = "justtcg_variant_unresolved"
    case invalidProviderQuote = "invalid_provider_quote"
    case noSupportedProvider = "no_supported_provider"
    case missingMarketMapping = "missing_market_mapping"
    case otherCurrency = "excluded_non_usd_quote"
    case physicalIdentityReview = "physical_identity_review_needed"
    case gradedSearchIncomplete = "graded_search_incomplete"
    case gradedIdentityUnresolved = "graded_local_identity_unresolved"
    case gradedMarketPriceExpired = "graded_market_price_expired"
    case gradedMarketNeverPriced = "graded_market_never_priced"

    /// A few plain words for a tile or a detail heading. The provider-level
    /// account is `detail`; the support code is the raw value.
    var title: String {
        switch self {
        case .notChecked: return "Not priced yet"
        case .identityResolvedAfterFailedCheck: return "Ready to price"
        case .sealedProductPendingMatch: return "Finding this product"
        case .sealedProductUnmatched: return "No product match"
        case .noExactVariantPrice: return "No price for this finish"
        case .gradedVariantUnavailable: return "No price for this grade"
        case .providerRequestFailed: return "Couldn’t update price"
        case .gradedMarketPriceNull: return "No current graded price"
        case .gradedFinishUnresolved: return "Confirm printed finish"
        case .gradedCardNotTracked: return "No graded price found"
        case .gradedCardHasNoPrices: return "No graded sales yet"
        case .gradedGradeNotTracked: return "No price for this grade"
        case .justTCGVariantUnresolved: return "Finish not matched"
        case .invalidProviderQuote: return "Price rejected"
        case .noSupportedProvider: return "No price source"
        case .missingMarketMapping: return "No price yet"
        case .otherCurrency: return "Non-USD price only"
        case .physicalIdentityReview: return "Check this card"
        case .gradedSearchIncomplete: return "Graded search unfinished"
        case .gradedIdentityUnresolved: return "Graded identity not matched"
        case .gradedMarketPriceExpired: return "Graded price expired"
        case .gradedMarketNeverPriced: return "No recorded sale for this slab"
        }
    }

    /// Whether `detail` tells the person something to do. Only those reasons
    /// show it inline; the rest keep it one tap away.
    var detailIsActionable: Bool {
        switch self {
        case .notChecked, .identityResolvedAfterFailedCheck, .providerRequestFailed,
             .physicalIdentityReview, .gradedFinishUnresolved:
            return true
        default:
            return false
        }
    }

    var detail: String {
        switch self {
        case .notChecked:
            return "Refresh prices to check this item."
        case .identityResolvedAfterFailedCheck:
            return "The catalog identity was resolved after the last failed price check. Refresh prices to try again."
        case .sealedProductPendingMatch:
            return "The imported sealed product has not completed a marketplace match yet."
        case .sealedProductUnmatched:
            return "The sealed marketplace catalog was searched, but no unambiguous product matched this imported row. It will not retry automatically until matching rules improve."
        case .noExactVariantPrice:
            return "No eligible USD quote was resolved for this exact physical variant."
        case .gradedVariantUnavailable:
            return "No exact marketplace variant matches this grader and grade."
        case .providerRequestFailed:
            return "The last provider request failed. A later refresh can try again."
        case .gradedMarketPriceNull:
            return "The exact graded listing exists, but its latest published market price is unavailable. Any previous amount remains in history and is excluded from current portfolio value."
        case .gradedFinishUnresolved:
            return "The slab was saved, but its printed finish was not established. Open its details, confirm the printed finish, then refresh graded prices."
        case .gradedCardNotTracked:
            return "JustTCG returned no graded card matching this name, set, and collector number. The app will check again next week."
        case .gradedCardHasNoPrices:
            return "JustTCG recognizes this card but has no graded listings for it yet. The app will check again next week."
        case .gradedGradeNotTracked:
            return "JustTCG has graded listings for this card, but no unambiguous match for this finish, grader, grade and label. Other listings are context only; they are never used as this slab’s value. The app will check again next week."
        case .justTCGVariantUnresolved:
            return "The marketplace card was identified, but its exact physical variant was not."
        case .invalidProviderQuote:
            return "The provider returned a non-finite or unrepresentable amount. The quote was rejected and the prior value was kept."
        case .noSupportedProvider:
            return "This item has no provider that can answer its exact identity. It will be retried occasionally rather than on every refresh."
        case .missingMarketMapping:
            return "The catalog has no approved marketplace mapping for this exact printing and finish. This does not mean a market price is unavailable."
        case .otherCurrency:
            return "A native-currency quote is retained for reference. USD totals exclude it; the latest check does not refresh that older quote."
        case .physicalIdentityReview:
            return "Compare the card’s printed set, number, stamp and foil pattern. Use History → Correct finish for a confirmed finish change. A different printed set or number needs a card identity review; no price from another printing is substituted."
        case .gradedSearchIncomplete:
            return "The bounded provider search did not finish. This is not evidence that the card or grade is absent. A later refresh can retry."
        case .gradedIdentityUnresolved:
            return "The app could not verify the set, language or physical printing needed for this graded identity. Provider coverage remains unverified."
        case .gradedMarketPriceExpired:
            return "The provider withdrew the current price after the slab's recent-sale window expired. Its historical sale is retained for reference and excluded from current value."
        case .gradedMarketNeverPriced:
            return "The exact slab variant exists, but the provider reports no recorded sale for it. Other grades and historical amounts are never substituted."
        }
    }

    var isGradedCoverageResult: Bool {
        switch self {
        case .gradedCardNotTracked, .gradedCardHasNoPrices, .gradedGradeNotTracked:
            return true
        default:
            return false
        }
    }
}

enum PricingDiagnostics {
    /// A retained quote's valuation eligibility is independent of the latest
    /// refresh attempt. Keep the general diagnostic's attempt-first precedence.
    static func valuationExclusionReason(for card: CollectedCard, record: PriceRecord?) -> PricingDiagnosticReason? {
        if PokemonReviewedPhysicalObjects.requiresReview(card) { return .physicalIdentityReview }
        if let lifecycle = record?.exactGradedQuoteEvidence?.lifecycle {
            if lifecycle.isExpired(at: .now) { return .gradedMarketPriceExpired }
            if lifecycle.wasNeverPriced { return .gradedMarketNeverPriced }
        }
        guard record?.effectiveUnitMarketPriceUSD == nil else { return nil }
        if let record, record.unitMarketPriceUSD != nil,
           record.currencyCode.caseInsensitiveCompare("USD") != .orderedSame {
            return .otherCurrency
        }
        return unpricedReason(for: card, record: record)
    }

    static func unpricedReason(
        for card: CollectedCard,
        record: PriceRecord?
    ) -> PricingDiagnosticReason {
        if PokemonReviewedPhysicalObjects.requiresReview(card) { return .physicalIdentityReview }
        if let record, record.lastFailureAt != nil {
            if record.lastFailureReasonRaw == PricingDiagnosticReason.invalidProviderQuote.rawValue { return .invalidProviderQuote }
            if card.itemKind == .rawCard, card.catalogProviderID != nil,
               let checkedAt = record.lastCheckedAt,
               let metadataCheckedAt = card.catalogMetadataCheckedAt, metadataCheckedAt > checkedAt,
               card.variant.map({ PokemonVariantRules.requiresPhysicalReview(
                   cardID: card.catalogProviderID ?? card.providerID, variant: $0) }) != true {
                return .identityResolvedAfterFailedCheck
            }
            return .providerRequestFailed
        }
        if let lifecycle = record?.exactGradedQuoteEvidence?.lifecycle {
            if lifecycle.isExpired(at: .now) { return .gradedMarketPriceExpired }
            if lifecycle.wasNeverPriced { return .gradedMarketNeverPriced }
        }
        if record?.exactGradedNullQuoteIsWithdrawn(at: .now) == true { return .gradedMarketPriceNull }
        if let reason = record?.lastFailureReasonRaw.flatMap(PricingDiagnosticReason.init(rawValue:)),
           reason == .gradedSearchIncomplete || reason == .gradedIdentityUnresolved
            || reason == .gradedFinishUnresolved || reason == .gradedMarketPriceNull { return reason }
        if let id = card.variantID,
           PokemonVariantRules.requiresPhysicalReview(cardID: card.catalogProviderID ?? card.providerID,
               variant: PhysicalVariant.resolving(id)) { return .physicalIdentityReview }
        if record?.lastFailureReasonRaw == PricingDiagnosticReason.missingMarketMapping.rawValue {
            return .missingMarketMapping
        }
        if let coverageReason = record?.lastFailureReasonRaw.flatMap(PricingDiagnosticReason.init(rawValue:)),
           coverageReason.isGradedCoverageResult {
            return coverageReason
        }
        if record?.lastFailureReasonRaw == PricingDiagnosticReason.noSupportedProvider.rawValue {
            return .noSupportedProvider
        }
        if record?.lastFailureReasonRaw == PricingDiagnosticReason.invalidProviderQuote.rawValue {
            return .invalidProviderQuote
        }
        if card.itemKind == .sealedProduct, card.justTCGVariantID == nil {
            if card.justTCGCardID != nil { return .noExactVariantPrice }
            return CollectionCatalogNormalizer.isDefinitiveSealedMiss(card)
                ? .sealedProductUnmatched
                : .sealedProductPendingMatch
        }

        if card.itemKind == .gradedCard, card.justTCGVariantID == nil {
            return .gradedVariantUnavailable
        }

        if let record, record.unitMarketPriceUSD != nil,
           record.currencyCode.caseInsensitiveCompare("USD") != .orderedSame { return .otherCurrency }
        guard let record, record.lastCheckedAt != nil else { return .notChecked }

        switch card.itemKind {
        case .sealedProduct:
            return .noExactVariantPrice
        case .gradedCard:
            return .gradedMarketPriceNull
        case .rawCard:
            if card.justTCGVariantID == nil, card.justTCGCardID != nil {
                return .justTCGVariantUnresolved
            }
            return .noExactVariantPrice
        }
    }

}

/// Why an owned item still has no artwork. Kept separate from price diagnostics
/// because a provider can publish either fact without publishing the other.
enum ArtworkDiagnosticReason: String, Equatable, Sendable {
    case lookupPending = "artwork_lookup_pending"
    case productNotMatched = "catalog_identity_not_resolved"
    case providerHasNoArtwork = "provider_has_no_artwork"

    var title: String {
        switch self {
        case .lookupPending: return "Artwork lookup pending"
        case .productNotMatched: return "Product artwork not matched"
        case .providerHasNoArtwork: return "Provider has no artwork"
        }
    }

    var detail: String {
        switch self {
        case .lookupPending:
            return "The next eligible refresh will ask the marketplace for this product image."
        case .productNotMatched:
            return "This imported product has not been matched unambiguously to a marketplace listing."
        case .providerHasNoArtwork:
            return "The marketplace listing was checked but does not publish a usable product image. You can add your own photo."
        }
    }
}

enum ArtworkDiagnostics {
    static func reason(
        for card: CollectedCard,
        hasLocalOverride: Bool = false
    ) -> ArtworkDiagnosticReason? {
        guard !hasLocalOverride, card.userArtworkFilename == nil, card.imageURL == nil else {
            return nil
        }

        if card.itemKind == .sealedProduct {
            if CollectionCatalogNormalizer.isDefinitiveSealedMiss(card) {
                return .productNotMatched
            }
            if card.justTCGVariantID == nil { return .productNotMatched }
            return shouldRetrySealedArtwork(for: card)
                ? .lookupPending
                : .providerHasNoArtwork
        }

        if card.catalogMetadataCheckedAt == nil { return .lookupPending }
        return card.catalogProviderID == nil ? .productNotMatched : .providerHasNoArtwork
    }

    /// Existing rows and rows last checked by older matching rules receive one
    /// marketplace backfill. A current-version response with no image is a
    /// terminal provider fact and must not consume quota forever.
    static func shouldRetrySealedArtwork(for card: CollectedCard) -> Bool {
        guard card.itemKind == .sealedProduct,
              card.imageURL == nil,
              card.justTCGVariantID != nil else {
            return false
        }
        return card.catalogMetadataCheckedAt == nil
            || card.catalogMetadataVersion != CollectionCatalogNormalizer.metadataVersion
    }
}

/// The record-backed instrument-selection rule shared by the collection
/// projection and portfolio replay. The observation log still supplies the
/// valuation for whichever instrument is selected; it does not change which
/// legacy or canonical record-backed instrument the UI attributes the position
/// to.
struct PriceRecordKeySelection: Sendable {
    private let existingKeys: Set<String>
    private let valuedKeys: Set<String>
    private let invalidatedKeys: Set<String>

    static let empty = PriceRecordKeySelection(
        existingKeys: [],
        valuedKeys: [],
        invalidatedKeys: []
    )

    init(records: [PriceRecord], at date: Date = .now) {
        self.init(
            existingKeys: Set(records.map(\.key)),
            valuedKeys: Set(
                records
                    .filter { $0.effectiveUnitMarketPriceUSD(at: date) != nil }
                    .map(\.key)
            ),
            invalidatedKeys: Set(records.filter {
                $0.isInvalidated || $0.priceQuoteIsExpired(at: date)
                    || $0.exactGradedQuoteIsWithdrawn(at: date)
                    || $0.exactGradedNullQuoteIsWithdrawn(at: date)
            }.map(\.key))
        )
    }

    private init(
        existingKeys: Set<String>,
        valuedKeys: Set<String>,
        invalidatedKeys: Set<String>
    ) {
        self.existingKeys = existingKeys
        self.valuedKeys = valuedKeys
        self.invalidatedKeys = invalidatedKeys
    }

    func priceStorageKey(for card: CollectedCard) -> String {
        let keys = card.priceLookupKeys
        guard let primaryKey = keys.first(where: existingKeys.contains) else {
            return keys.first ?? card.priceKey
        }
        if invalidatedKeys.contains(primaryKey) { return primaryKey }
        return keys.first(where: valuedKeys.contains) ?? primaryKey
    }
}

/// The refresh pipeline owns one of these for its isolated context. It replaces
/// the three per-instrument predicate scans with one materialization per pass,
/// while keeping the scalar store APIs best-effort when no pass index is used.
/// This type is context-owned rather than `@MainActor`: callers must create and
/// use it on the executor that owns its `ModelContext`, just like `PriceStore`
/// and `CollectionStore`. The foreground refresh currently owns both on the
/// main actor, but the type does not impose that policy on other context owners.
final class PriceRefreshDataIndex {
    struct CheckDayKey: Hashable {
        let instrumentKey: String
        let portfolioDay: Date
    }

    private var context: ModelContext
    private let instrumentKeys: [String]?
    private let refreshContextOnReload: Bool
    private(set) var recordsByKey: [String: [PriceRecord]]
    /// Refresh decisions only need the newest observation for each instrument.
    /// Keeping the full append-only history here made a multi-minute refresh
    /// retain every observation ever recorded on the device.
    ///
    /// For an unscoped index this is filled lazily, one indexed
    /// `(instrumentKey, receivedAt)` read per instrument. Materializing the
    /// whole append-only table on every refresh start (and again after each
    /// failed save) grew with collection age. A stored `nil` means the
    /// instrument was read and has no observation.
    private var newestObservationsByInstrumentKey: [String: PriceObservation?]
    private(set) var checkDaysByKey: [CheckDayKey: PriceCheckDay]
    private(set) var indexedPortfolioDays: Set<Date>
    private(set) var loadedSuccessfully: Bool

    init(
        context: ModelContext, instrumentKeys: [String]? = nil,
        refreshContextOnReload: Bool = false
    ) {
        self.context = context
        self.instrumentKeys = instrumentKeys
        self.refreshContextOnReload = refreshContextOnReload
        let signpostState = PerformanceSignpost.signposter.beginInterval("PriceRefreshDataIndex.init")
        defer { PerformanceSignpost.signposter.endInterval("PriceRefreshDataIndex.init", signpostState) }
        self.recordsByKey = [:]
        self.newestObservationsByInstrumentKey = [:]
        self.checkDaysByKey = [:]
        self.indexedPortfolioDays = []
        self.loadedSuccessfully = false
        reload()
    }

    /// Rebuilds all materialized reads after a context rollback. Model objects
    /// inserted or deleted before a failed save are not safe cache entries for
    /// the next provider response.
    func reload() {
        if refreshContextOnReload {
            context = ModelContext(context.container)
            context.autosaveEnabled = false
        }
        do {
            let keys = instrumentKeys ?? []
            let records = try context.fetch(FetchDescriptor<PriceRecord>(
                predicate: instrumentKeys == nil ? nil : #Predicate { keys.contains($0.key) }
            ))
            // A scoped index (the serialized checkpoint write) stays eager so
            // its `isUsable` still vouches for every observation it will read.
            let observations = try instrumentKeys == nil ? [] : context.fetch(FetchDescriptor<PriceObservation>(
                predicate: #Predicate { keys.contains($0.instrumentKey) }
            ))
            let indexedDay = PortfolioCalendar.day(
                containing: .now,
                in: PortfolioCalendar.pinnedTimeZone() ?? .current
            )
            let checkDays = try context.fetch(
                FetchDescriptor<PriceCheckDay>(
                    predicate: instrumentKeys == nil
                        ? #Predicate { $0.portfolioDay == indexedDay }
                        : #Predicate { $0.portfolioDay == indexedDay && keys.contains($0.instrumentKey) }
                )
            )
            self.recordsByKey = Dictionary(grouping: records, by: \.key)
            var newestByInstrumentKey: [String: PriceObservation?] = [:]
            if let instrumentKeys {
                for key in instrumentKeys { newestByInstrumentKey[key] = .some(nil) }
            }
            for observation in observations {
                guard let incumbent = newestByInstrumentKey[observation.instrumentKey] ?? nil else {
                    newestByInstrumentKey[observation.instrumentKey] = observation
                    continue
                }
                if Self.isNewer(observation, than: incumbent) {
                    newestByInstrumentKey[observation.instrumentKey] = observation
                }
            }
            self.newestObservationsByInstrumentKey = newestByInstrumentKey
            self.checkDaysByKey = Dictionary(
                grouping: checkDays,
                by: { CheckDayKey(instrumentKey: $0.instrumentKey, portfolioDay: $0.portfolioDay) }
            ).compactMapValues { PriceCheckDay.preferred(from: $0) }
            self.indexedPortfolioDays = [indexedDay]
            self.loadedSuccessfully = true
        } catch {
            self.recordsByKey = [:]
            self.newestObservationsByInstrumentKey = [:]
            self.checkDaysByKey = [:]
            self.indexedPortfolioDays = []
            self.loadedSuccessfully = false
        }
    }

    var isUsable: Bool { loadedSuccessfully }

    func records(forKey key: String) -> [PriceRecord] {
        recordsByKey[key] ?? []
    }

    func allRecords() -> [PriceRecord] {
        recordsByKey.values.flatMap { $0 }
    }

    func setRecords(_ records: [PriceRecord], forKey key: String) {
        if records.isEmpty { recordsByKey.removeValue(forKey: key) }
        else { recordsByKey[key] = records }
    }

    func insert(_ record: PriceRecord) {
        recordsByKey[record.key, default: []].append(record)
    }

    func newestObservation(forInstrumentKey key: String) -> PriceObservation? {
        if let known = newestObservationsByInstrumentKey[key] { return known }
        guard instrumentKeys == nil else { return nil }
        guard let loaded = loadNewestObservation(instrumentKey: key) else { return nil }
        newestObservationsByInstrumentKey[key] = .some(loaded)
        return loaded
    }

    func insert(_ observation: PriceObservation) {
        // Resolve the stored incumbent first; a lazily unread instrument may
        // already hold a newer row than the one being inserted.
        guard let incumbent = newestObservation(forInstrumentKey: observation.instrumentKey) else {
            newestObservationsByInstrumentKey[observation.instrumentKey] = observation
            return
        }
        if Self.isNewer(observation, than: incumbent) {
            newestObservationsByInstrumentKey[observation.instrumentKey] = observation
        }
    }

    func checkDay(instrumentKey: String, day: Date) -> PriceCheckDay? {
        checkDaysByKey[CheckDayKey(instrumentKey: instrumentKey, portfolioDay: day)]
    }

    func canReadCheckDay(_ day: Date) -> Bool {
        indexedPortfolioDays.contains(day)
    }

    func insert(_ checkDay: PriceCheckDay) {
        let key = CheckDayKey(instrumentKey: checkDay.instrumentKey, portfolioDay: checkDay.portfolioDay)
        if let existing = checkDaysByKey[key],
           let preferred = PriceCheckDay.preferred(from: [existing, checkDay]) {
            checkDaysByKey[key] = preferred
        } else {
            checkDaysByKey[key] = checkDay
        }
        // One row does not make its day fully loaded. Treating it as loaded hid
        // every other card's stored row for an earlier day, and each refresh
        // then added a duplicate.
    }

    /// The newest stored row for one instrument, using the same ordering as
    /// `PriceObservation.isNewer`. Returns `.some(nil)` when the instrument has
    /// no observation and `nil` when the read failed, so a failure is retried
    /// rather than remembered as "no history".
    private func loadNewestObservation(instrumentKey: String) -> PriceObservation?? {
        var descriptor = FetchDescriptor<PriceObservation>(
            predicate: #Predicate { $0.instrumentKey == instrumentKey },
            sortBy: [SortDescriptor(\.receivedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        do {
            guard let latest = try context.fetch(descriptor).first else { return .some(nil) }
            let instant = latest.receivedAt
            let ties = try context.fetch(FetchDescriptor<PriceObservation>(predicate: #Predicate {
                $0.instrumentKey == instrumentKey && $0.receivedAt == instant
            }))
            return .some(ties.max { Self.isNewer($1, than: $0) } ?? latest)
        } catch {
            return nil
        }
    }

    private static func isNewer(
        _ candidate: PriceObservation,
        than incumbent: PriceObservation
    ) -> Bool {
        PriceObservation.isNewer(candidate, than: incumbent)
    }
}

/// Moves one local price identity to its canonical vendor identity while the
/// owning collection mutation is still in the same SwiftData transaction.
///
/// A vendor bind changes more than the mutable `PriceRecord` key: local price
/// observations, coverage rows, and synced ledger events all name the old
/// instrument explicitly. Moving only the current record leaves replay and
/// historical attribution split across two instruments. This helper keeps the
/// four stores together and fails closed when any source table is unreadable.
enum PriceIdentityLineageMigration {
    /// Promotes an unbound non-raw row to a vendor variant identity.
    /// Callers must invoke this before assigning the vendor id to the row so
    /// `card.priceKey` still names the complete source identity.
    static func promoteUnboundPriceIdentity(
        for card: CollectedCard,
        toMarketVariantID marketVariantID: String,
        apiVersion: String,
        in context: ModelContext,
        index: PriceRefreshDataIndex? = nil
    ) throws {
        guard card.itemKind != .rawCard,
              card.justTCGVariantID == nil,
              !marketVariantID.isEmpty else { return }
        try PriceIdentityRewritePermit.requireForSerializedOwnershipWrite()

        let oldKey = card.priceKey
        let printingID = "justtcg:\(apiVersion):\(marketVariantID)"
        let newKey = PriceRecord.key(
            game: card.cardGame,
            printingID: printingID,
            variantID: card.variantID,
            treatmentIDs: card.priceTreatmentIDs
        )
        try migrate(
            from: oldKey,
            to: newKey,
            game: card.cardGame,
            printingID: printingID,
            variantID: card.variantID,
            treatmentIDs: card.priceTreatmentIDs,
            in: context,
            index: index
        )
    }

    /// Retargets every persisted reference to one price instrument. The
    /// canonical record wins by the same authority rule used by refresh and
    /// display; duplicate coverage rows are reduced to their monotonic
    /// preferred row after retargeting.
    @discardableResult
    static func migrate(
        from oldKey: String,
        to newKey: String,
        game: CardGame,
        printingID: String,
        variantID: String?,
        treatmentIDs: [String],
        in context: ModelContext,
        index: PriceRefreshDataIndex? = nil
    ) throws -> Bool {
        let didChange = try migratePriceSide(
            from: oldKey,
            to: newKey,
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: treatmentIDs,
            in: context,
            index: index
        )
        guard didChange else { return false }

        // InventoryEvent is part of the ownership ledger, so callers that
        // change it must run inside CollectionWriteSerializer, including the
        // refresh checkpoint that commits the row's market binding.
        let events = try context.fetch(
            FetchDescriptor<InventoryEvent>(
                predicate: #Predicate { $0.priceStorageKey == oldKey }
            )
        )
        for event in events { event.priceStorageKey = newKey }
        return true
    }

    /// Price-side portion of the complete identity migration above.
    @discardableResult
    static func migratePriceSide(
        from oldKey: String,
        to newKey: String,
        game: CardGame,
        printingID: String,
        variantID: String?,
        treatmentIDs: [String],
        in context: ModelContext,
        index: PriceRefreshDataIndex? = nil
    ) throws -> Bool {
        guard oldKey != newKey else { return false }

        let oldRecords = try context.fetch(
            FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.key == oldKey })
        )
        let newRecords = try context.fetch(
            FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.key == newKey })
        )
        let records = oldRecords + newRecords
        if let authoritative = PriceStore.authoritativeRecord(in: records) {
            let marketVariantID = records.compactMap(\.marketVariantID).first
            let canonicalMarketID = records.compactMap(\.canonicalMarketID).first
            let itemKindRaw = records.compactMap(\.itemKindRaw).first

            for record in records where record !== authoritative {
                context.delete(record)
            }
            authoritative.key = newKey
            authoritative.game = game.rawValue
            authoritative.printingID = printingID
            authoritative.variantID = variantID
            authoritative.magicTreatmentIDsRaw = MagicTreatmentKeyCodec.storedIDs(
                from: treatmentIDs
            )
            if authoritative.marketVariantID == nil {
                authoritative.marketVariantID = marketVariantID
            }
            if authoritative.canonicalMarketID == nil {
                authoritative.canonicalMarketID = canonicalMarketID
            }
            if authoritative.itemKindRaw == nil {
                authoritative.itemKindRaw = itemKindRaw
            }
        }

        let observations = try context.fetch(
            FetchDescriptor<PriceObservation>(
                predicate: #Predicate { $0.instrumentKey == oldKey }
            )
        )
        for observation in observations {
            observation.instrumentKey = newKey
        }

        let oldCheckDays = try context.fetch(
            FetchDescriptor<PriceCheckDay>(
                predicate: #Predicate { $0.instrumentKey == oldKey }
            )
        )
        let newCheckDays = try context.fetch(
            FetchDescriptor<PriceCheckDay>(
                predicate: #Predicate { $0.instrumentKey == newKey }
            )
        )
        for checkDay in oldCheckDays {
            checkDay.instrumentKey = newKey
        }
        for rows in Dictionary(grouping: oldCheckDays + newCheckDays, by: \.portfolioDay).values
            where rows.count > 1 {
            guard let preferred = PriceCheckDay.preferred(from: rows) else { continue }
            for duplicate in rows where duplicate !== preferred {
                context.delete(duplicate)
            }
        }

        // A refresh index may have been materialised before the binding
        // response arrived. Do not let it resurrect the old record or miss the
        // observations just moved into the canonical key.
        index?.reload()
        return true
    }
}

/// Reads and writes `PriceRecord`s.
///
/// Prices are keyed by printing plus variant, never by collection row, so eight
/// owned copies of one printing are one record to fetch, one to refresh and one
/// to keep fresh.
struct PriceStore {
    let context: ModelContext
    let index: PriceRefreshDataIndex?
    private let checkpoint: Checkpoint?

    /// Refresh stages value-only operations, then reevaluates them against
    /// current rows in one fresh serialized transaction. Its read context is
    /// never saved, including when a sibling changes a price during an await.
    private final class Checkpoint {
        var keys: Set<String> = []
        var writes: [(PriceStore) throws -> Void] = []
    }

    private enum CheckpointError: Error { case writeFailed }
    struct CheckpointWriteError: Error {}

    /// Binding and every instrument reference commit together. The owner is
    /// checked again after network I/O, inside the fresh serialized checkpoint.
    func enqueueGradedBinding(_ variant: GradedVariant, collectionKey: String,
                              expectedPriceKey: String, expectedVariantID: String?,
                              expectedMarketVariantID: String?, game: CardGame,
                              treatmentIDs: [String], at date: Date) -> Bool {
        let printingID = "justtcg:v2:\(variant.id)"
        let newKey = PriceRecord.key(game: game, printingID: printingID,
            variantID: expectedVariantID, treatmentIDs: treatmentIDs)
        return enqueue(keys: [expectedPriceKey, newKey]) { fresh in
            let rows = try fresh.context.fetch(FetchDescriptor<CollectedCard>(
                predicate: #Predicate { $0.collectionKey == collectionKey }))
            let owners = rows.filter {
                $0.itemKind == .gradedCard && $0.priceKey == expectedPriceKey
                    && $0.variantID == expectedVariantID && $0.justTCGVariantID == expectedMarketVariantID
            }
            // A removed/corrected owner cannot authorize moving its history.
            if !owners.isEmpty {
                try PriceIdentityLineageMigration.migrate(from: expectedPriceKey, to: newKey,
                    game: game, printingID: printingID, variantID: expectedVariantID,
                    treatmentIDs: treatmentIDs, in: fresh.context, index: fresh.index)
                for row in owners {
                    row.justTCGVariantID = variant.id
                    row.justTCGCardID = variant.cardID ?? row.justTCGCardID
                    row.justTCGAPIVersion = JustTCGV2GradedClient.apiVersion
                    row.tcgplayerProductID = variant.verifiedProductID ?? row.tcgplayerProductID
                }
            }
            let receipt = GradedVariantBinding.storeUnboundVariantQuote(variant, game: game,
                variantID: expectedVariantID, treatmentIDs: treatmentIDs, store: fresh, at: date)
            guard receipt.wasAccepted else { throw CheckpointError.writeFailed }
        }
    }

    /// Keep this decision identical for canonical writes and alias promotion.
    static func retainsNewerMarketData(existing record: PriceRecord, incoming price: NormalizedPrice,
                                       now: Date = .now) -> Bool {
        record.game == CardGame.pokemon.rawValue && price.source == .tcgplayer && price.isUsableUSD
            && !record.isInvalidated
            && !(record.fetchedAt.map { $0 > now.addingTimeInterval(5 * 60) } ?? false)
            && record.source != .importedCSV
            && PortfolioPriceEligibility.eligibleUnitPrice(amount: record.unitMarketPriceUSD,
                currencyCode: record.currencyCode) != nil
            && (record.sourceUpdatedAt ?? record.fetchedAt).map {
                price.effectiveAsOf < $0 || (record.sourceUpdatedAt != nil && price.sourceUpdatedAt == nil)
            } == true
    }

    static func ownedPriceRetentionReason(existing: PriceRecord?, incoming: PriceLookup,
                                          now: Date = .now) -> OwnedPriceRetentionReason? {
        guard case let .price(price) = incoming else { return .unavailable }
        guard let existing else { return nil }
        if let invalidatedAt = existing.invalidatedAt, price.fetchedAt <= invalidatedAt { return .invalidated }
        if !existing.isInvalidated, existing.isStale(price, now: now) { return .laterReceipt }
        guard retainsNewerMarketData(existing: existing, incoming: price, now: now) else { return nil }
        guard let date = price.sourceUpdatedAt else { return .missingSourceDate(price.source) }
        return .olderSourceDate(price.source, date)
    }

    func selectedRecord(for card: CollectedCard) throws -> PriceRecord? {
        let keys = card.priceLookupKeys
        let records = try context.fetch(FetchDescriptor<PriceRecord>(predicate: #Predicate { keys.contains($0.key) }))
        return Self.record(for: card, in: Dictionary(grouping: records, by: \.key)
            .compactMapValues(Self.authoritativeRecord(in:)))
    }

    /// The complete selected-record decision is replayed inside the fresh
    /// checkpoint. A sibling invalidation during a network await must still win.
    @discardableResult
    func storeOwnedPrice(_ lookup: PriceLookup, collectionKey: String,
                         fallback: (game: CardGame, printingID: String, variantID: String?, treatmentIDs: [String])? = nil,
                         at date: Date = .now, marketVariantID: String? = nil,
                         refreshCheckedAt: Date? = nil) -> Bool {
        storeOwnedPrice(
            lookup,
            collectionKey: collectionKey,
            fallback: fallback,
            at: date,
            marketVariantID: marketVariantID,
            refreshCheckedAt: refreshCheckedAt,
            suppressIntentionalRejectionFailure: false
        )
    }

    private func storeOwnedPrice(
        _ lookup: PriceLookup,
        collectionKey: String,
        fallback: (game: CardGame, printingID: String, variantID: String?, treatmentIDs: [String])? = nil,
        at date: Date = .now,
        marketVariantID: String? = nil,
        refreshCheckedAt: Date? = nil,
        suppressIntentionalRejectionFailure: Bool
    ) -> Bool {
        let card: CollectedCard?
        do {
            card = try context.fetch(FetchDescriptor<CollectedCard>(
                predicate: #Predicate { $0.collectionKey == collectionKey })).first
        } catch { return false }
        guard let card else {
            // Refresh still checkpoints exact quote/history evidence when the
            // last owner was removed during the fetch; it never recreates ownership.
            guard let fallback else { return true }
            let destKey = PriceRecord.key(
                game: fallback.game,
                printingID: fallback.printingID,
                variantID: fallback.variantID,
                treatmentIDs: fallback.treatmentIDs
            )
            let accepted = store(lookup, game: fallback.game, printingID: fallback.printingID,
                variantID: fallback.variantID, marketVariantID: marketVariantID,
                at: date, treatmentIDs: fallback.treatmentIDs, refreshCheckedAt: refreshCheckedAt)
            if !accepted, suppressIntentionalRejectionFailure,
               isIntentionalPriceRejection(lookup, game: fallback.game, key: destKey) {
                return true
            }
            return accepted
        }
        let fallback = fallback ?? (card.cardGame, card.priceStorageID, card.variantID, card.priceTreatmentIDs)
        if enqueue(keys: card.priceLookupKeys, { fresh in
            guard fresh.storeOwnedPrice(lookup, collectionKey: collectionKey, fallback: fallback,
                at: .now, marketVariantID: marketVariantID, refreshCheckedAt: refreshCheckedAt,
                suppressIntentionalRejectionFailure: true) else {
                throw CheckpointError.writeFailed
            }
        }) { return true }
        guard !PokemonReviewedPhysicalObjects.requiresReview(card) else { return true }
        let selected: PriceRecord?
        do { selected = try selectedRecord(for: card) }
        catch { return false }
        if let selected, Self.ownedPriceRetentionReason(existing: selected, incoming: lookup, now: date) != nil {
            // Reject delayed pre-correction evidence without creating another
            // key that lacks the correction's invalidation watermark.
            if case let .price(price) = lookup, let invalidatedAt = selected.invalidatedAt,
               price.fetchedAt <= invalidatedAt { return true }
            let accepted = store(lookup, game: card.cardGame, printingID: selected.printingID,
                         variantID: selected.variantID, marketVariantID: marketVariantID,
                         at: date, treatmentIDs: selected.magicTreatmentIDsRaw, refreshCheckedAt: refreshCheckedAt)
            if !accepted, suppressIntentionalRejectionFailure,
               isIntentionalPriceRejection(lookup, game: card.cardGame, key: selected.key) {
                return true
            }
            return accepted
        }
        let accepted = store(lookup, game: card.cardGame, printingID: card.priceStorageID,
                     variantID: card.variantID, marketVariantID: marketVariantID,
                     at: date, treatmentIDs: card.priceTreatmentIDs, refreshCheckedAt: refreshCheckedAt)
        if !accepted, suppressIntentionalRejectionFailure,
           isIntentionalPriceRejection(lookup, game: card.cardGame, key: card.priceKey) {
            return true
        }
        return accepted
    }

    private func isIntentionalPriceRejection(_ lookup: PriceLookup, game: CardGame, key: String) -> Bool {
        guard case let .price(price) = lookup else { return false }
        if !CollectionStore.acceptsCatalogPrice(price, game: game, key: key, in: context.container) {
            return true
        }
        if price.unitMarketPriceUSD < 0 || Money(rounding: price.unitMarketPriceUSD) == nil {
            return true
        }
        if let invalidatedAt = record(forKey: key)?.invalidatedAt, invalidatedAt >= price.fetchedAt {
            return true
        }
        if let latest = index?.newestObservation(forInstrumentKey: key),
           latest.amount == nil, latest.receivedAt >= price.fetchedAt {
            return true
        }
        return false
    }

    init(
        context: ModelContext,
        index: PriceRefreshDataIndex? = nil,
        checkpointsInFreshContext: Bool = false
    ) {
        self.context = context
        self.index = index
        self.checkpoint = checkpointsInFreshContext ? Checkpoint() : nil
    }

    private func enqueue(
        keys: [String],
        _ write: @escaping (PriceStore) throws -> Void
    ) -> Bool {
        guard let checkpoint else { return false }
        checkpoint.keys.formUnion(keys)
        checkpoint.writes.append(write)
        return true
    }

    func updateRecordMetadata(forKey key: String, _ update: @escaping (PriceRecord) -> Void) {
        if enqueue(keys: [key], { $0.updateRecordMetadata(forKey: key, update) }) { return }
        if let record = record(forKey: key) { update(record) }
    }

    /// Preserve the entire exact-quote decision at the fresh checkpoint, not
    /// just its individual mutations. Intervening lifecycle evidence must be
    /// reevaluated before a queued positive amount can erase it.
    func enqueueGradedQuote(_ variant: GradedVariant, game: CardGame, printingID: String,
                            variantID: String?, treatmentIDs: [String], at date: Date) -> Bool {
        let key = PriceRecord.key(game: game, printingID: printingID, variantID: variantID,
                                  treatmentIDs: treatmentIDs)
        return enqueue(keys: [key]) { fresh in
            _ = GradedVariantBinding.storeVariantQuote(variant, game: game, printingID: printingID,
                variantID: variantID, treatmentIDs: treatmentIDs, store: fresh, at: date)
        }
    }

    func recordExactGradedQuoteEvidence(_ evidence: ExactGradedQuoteEvidence, forKey key: String) {
        if enqueue(keys: [key], { $0.recordExactGradedQuoteEvidence(evidence, forKey: key) }) { return }
        guard let record = record(forKey: key), record.marketVariantID == evidence.variantID,
              record.lastCheckedAt == evidence.checkedAt else { return }
        PriceObservationLog(context: context, index: index).recordElapsedEligibility(for: record, at: evidence.checkedAt)
        if evidence.withdrawsCurrentQuote(at: evidence.checkedAt) {
            // A price-observation clock and a most-recent-sale clock describe
            // different facts. Only matching clock fields can establish stale
            // evidence; same-sale expiry may have a later update timestamp.
            let prior = record.exactGradedQuoteEvidence
            if let incomingSale = evidence.lifecycle.lastSaleAt,
               let knownSale = prior?.lifecycle.lastSaleAt, incomingSale < knownSale { return }
            let observation = PriceObservationLog(context: context, index: index).newestObservation(instrumentKey: key)
            let observedUpdate = observation.flatMap { value -> Date? in
                guard value.isSourceStamped,
                      InventoryLedger.matchesExactGradedObservation(value, variantID: evidence.variantID, recordKey: key)
                else { return nil }
                return value.effectiveAt
            }
            let knownUpdate = [record.source == .justTCG ? record.sourceUpdatedAt : nil,
                prior?.sourceUpdatedAt, observedUpdate].compactMap { $0 }.max()
            if let incomingUpdate = evidence.sourceUpdatedAt,
               let knownUpdate, incomingUpdate < knownUpdate { return }
            if evidence.marketPriceMissing != true {
                PriceObservationLog(context: context, index: index).recordInvalidation(
                    instrumentKey: key, source: .justTCG, at: evidence.checkedAt)
            }
        }
        record.exactGradedQuoteEvidence = evidence
        if evidence.marketPriceMissing == true {
            PriceObservationLog(context: context, index: index)
                .recordElapsedEligibility(for: record, at: evidence.checkedAt)
        }
        PriceObservationLog(context: context, index: index)
            .recordLocalQuoteReceipt(for: record, learnedAt: evidence.checkedAt)
    }

    func discardPendingWrites() {
        checkpoint?.writes.removeAll()
        checkpoint?.keys.removeAll()
    }

    func record(forKey key: String) -> PriceRecord? {
        if let index, index.isUsable {
            let indexedMatches = index.records(forKey: key)
            if !indexedMatches.isEmpty {
                return Self.authoritativeRecord(in: indexedMatches)
            }

            // The refresh index predates writes made through a sibling
            // context. Recheck an indexed miss before treating the instrument
            // as unknown; the same stale window that can duplicate a write can
            // otherwise make an unchanged price look like a new one.
            let fetchedMatches = (try? context.fetch(
                FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.key == key })
            )) ?? []
            if !fetchedMatches.isEmpty {
                index.setRecords(fetchedMatches, forKey: key)
            }
            return Self.authoritativeRecord(in: fetchedMatches)
        }

        let matches = (try? context.fetch(
            FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.key == key })
        )) ?? []
        return Self.authoritativeRecord(in: matches)
    }

    /// The CloudKit schema has no unique constraint, so a concurrent first
    /// write can deliver more than one row for one instrument. Reads must not
    /// depend on SwiftData's fetch order while a repair is pending.
    static func authoritativeRecord(in records: [PriceRecord]) -> PriceRecord? {
        records.reduce(nil) { current, candidate in
            guard let current else { return candidate }
            return isPreferred(candidate, over: current) ? candidate : current
        }
    }

    /// Selects the row with the newest knowledge/invalidation watermark. An
    /// invalidation wins ties so a duplicate cannot resurrect a withdrawn
    /// value. The remaining fingerprint is only a deterministic tie-breaker;
    /// price magnitude is deliberately not part of the preference rule.
    static func isPreferred(_ candidate: PriceRecord, over incumbent: PriceRecord) -> Bool {
        let candidateDate = knowledgeDate(for: candidate)
        let incumbentDate = knowledgeDate(for: incumbent)
        if candidateDate != incumbentDate { return candidateDate > incumbentDate }
        if candidate.isInvalidated != incumbent.isInvalidated {
            return candidate.isInvalidated
        }
        return fingerprint(for: candidate) > fingerprint(for: incumbent)
    }

    /// Repairs all duplicate keys visible in this context before a refresh.
    /// The returned count is the number of redundant rows removed, so callers
    /// can report a repair only after the surrounding save succeeds.
    @discardableResult
    func reconcileDuplicateRecords() -> Int {
        let recordsByKey = Dictionary(grouping: allRecords(), by: \.key)
        let duplicateKeys = recordsByKey.filter { $0.value.count > 1 }.map(\.key)
        if !duplicateKeys.isEmpty,
           enqueue(keys: duplicateKeys, { _ = $0.reconcileDuplicateRecords() }) {
            return duplicateKeys.reduce(0) { $0 + (recordsByKey[$1]?.count ?? 1) - 1 }
        }
        var removed = 0
        for records in recordsByKey.values where records.count > 1 {
            guard let authoritative = Self.authoritativeRecord(in: records) else { continue }
            for duplicate in records where duplicate !== authoritative {
                context.delete(duplicate)
                removed += 1
            }
            index?.setRecords([authoritative], forKey: authoritative.key)
        }
        return removed
    }

    private static func knowledgeDate(for record: PriceRecord) -> Date {
        [
            record.invalidatedAt,
            record.lastSuccessfulCheckAt,
            record.fetchedAt
        ]
        .compactMap { $0 }
        .max() ?? .distantPast
    }

    private static func fingerprint(for record: PriceRecord) -> String {
        [
            record.isInvalidated ? "1" : "0",
            record.sourceRaw ?? "",
            record.sourceVariantID ?? "",
            record.marketVariantID ?? "",
            record.currencyCode,
            record.unitMarketPriceUSD.map { String($0) } ?? "",
            record.sourceUpdatedAt?.timeIntervalSince1970.description ?? "",
            record.fetchedAt?.timeIntervalSince1970.description ?? ""
        ].joined(separator: "\u{1F}  ")
    }

    /// Resolves the record for a write without treating an unreadable store as
    /// an absent record. A failed lookup must not create a second price row, and
    /// duplicate rows must not be silently updated through an arbitrary first
    /// match. The public read helper remains best-effort because UI callers use
    /// `nil` to mean that no display value is available.
    private func recordForWrite(
        key: String,
        game: CardGame,
        printingID: String,
        variantID: String?,
        treatmentIDs: [String] = []
    ) -> PriceRecord? {
        do {
            let matches: [PriceRecord]
            if let index, index.isUsable {
                let indexedMatches = index.records(forKey: key)
                // The refresh index predates writes made through a sibling
                // context. Recheck the store before creating a row so a scan
                // that saved this instrument after the index was built cannot
                // cause a duplicate PriceRecord.
                matches = indexedMatches.isEmpty
                    ? try context.fetch(
                        FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.key == key })
                    )
                    : indexedMatches
            } else {
                matches = try context.fetch(
                    FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.key == key })
                )
            }
            if matches.count > 1,
               let authoritative = Self.authoritativeRecord(in: matches) {
                for duplicate in matches where duplicate !== authoritative {
                    context.delete(duplicate)
                }
                index?.setRecords([authoritative], forKey: key)
                return authoritative
            }
            if let existing = matches.first {
                if existing.magicTreatmentIDsRaw.isEmpty, !treatmentIDs.isEmpty {
                    existing.magicTreatmentIDsRaw = MagicTreatmentKeyCodec.storedIDs(
                        from: treatmentIDs
                    )
                }
                return existing
            }

            let created = PriceRecord(
                key: key,
                game: game,
                printingID: printingID,
                variantID: variantID,
                magicTreatmentIDs: treatmentIDs
            )
            context.insert(created)
            index?.insert(created)
            return created
        } catch {
            return nil
        }
    }

    func allRecords() -> [PriceRecord] {
        if let index, index.isUsable { return index.allRecords() }
        return (try? context.fetch(FetchDescriptor<PriceRecord>())) ?? []
    }

    nonisolated static func record(
        for card: CollectedCard,
        in recordsByKey: [String: PriceRecord]
    ) -> PriceRecord? {
        let candidates = card.priceLookupKeys.compactMap { recordsByKey[$0] }
        guard let primary = candidates.first else { return nil }

        // The canonical record is authoritative once it has explicitly been
        // invalidated. Falling through to a legacy key in that state would
        // resurrect the very value the invalidation withdrew.
        if primary.isInvalidated || primary.priceQuoteIsExpired
            || primary.exactGradedQuoteIsWithdrawn
            || primary.exactGradedNullQuoteIsWithdrawn(at: .now) {
            return primary
        }

        // Prefer a real record value over an empty canonical placeholder. The
        // legacy value is for the same exact object and remains better evidence
        // until the new key receives its own price.
        return candidates.first(where: { $0.effectiveUnitMarketPriceUSD != nil }) ?? primary
    }

    /// The key of the record `record(for:in:)` would choose.
    ///
    /// A position's instrument and the price shown for that position must be one
    /// decision, not two rules that drift. The bulk form is record-backed so it
    /// can be shared by the portfolio without observation-log fetches from a
    /// view's `body`.
    nonisolated static func priceStorageKey(
        for card: CollectedCard,
        in recordsByKey: [String: PriceRecord]
    ) -> String {
        PriceRecordKeySelection(records: Array(recordsByKey.values))
            .priceStorageKey(for: card)
    }

    func importedCardsByProviderID() -> [String: [CollectedCard]] {
        let cards = (try? context.fetch(FetchDescriptor<CollectedCard>())) ?? []
        return Dictionary(
            grouping: cards.filter { $0.providerID.hasPrefix("csv:") },
            by: \.providerID
        )
    }

    /// Records what a provider said about one variant, creating the record if
    /// this is the first time the app has asked.
    ///
    /// This is also where the append-only observation log is written. Both
    /// successful outcomes — a price, and an explicit "nothing for this
    /// variant" — funnel through here, while failures go through
    /// `recordFailure`, so the three outcomes stay cleanly separable without
    /// any caller having to know the log exists.
    ///
    /// `marketVariantID` is passed in rather than read back off the record
    /// because provenance is part of what is being observed: a vendor remapping
    /// a card from one variant object to another worth the same $42 has changed
    /// what is priced, and the record still holds the *old* id at this point.
    @discardableResult
    func store(
        _ lookup: PriceLookup,
        game: CardGame,
        printingID: String,
        variantID: String?,
        marketVariantID: String? = nil,
        at date: Date = .now,
        treatmentIDs: [String] = [],
        refreshCheckedAt: Date? = nil
    ) -> Bool {
        // `.unavailable(nil)` means the catalog identity was resolved without
        // asking any pricing provider. Treat it as a successful no-op so it
        // cannot create a false failure record or price-history observation.
        guard lookup.hasObservation else { return true }
        let key = PriceRecord.key(
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: treatmentIDs
        )
        if enqueue(keys: [key], { fresh in
            // Catalog activation can replace the mapping before a staged
            // receipt commits, even if there was no previous price to withdraw.
            if case let .price(price) = lookup,
               !CollectionStore.acceptsCatalogPrice(price, game: game, key: key, in: fresh.context.container) {
                return
            }
            // Quote provenance stays in fetchedAt. At a delayed checkpoint,
            // compare clock skew against the actual write time, not an older
            // retrieval time that would make a valid newer row look future-dated.
            let writeDate: Date
            if case .price = lookup { writeDate = .now }
            else { writeDate = date }
            let accepted = fresh.store(
                lookup, game: game, printingID: printingID, variantID: variantID,
                marketVariantID: marketVariantID, at: writeDate, treatmentIDs: treatmentIDs,
                refreshCheckedAt: refreshCheckedAt
            )
            guard !accepted else { return }
            if fresh.isIntentionalPriceRejection(lookup, game: game, key: key) { return }
            throw CheckpointError.writeFailed
        }) {
            if case let .price(price) = lookup {
                return price.unitMarketPriceUSD >= 0 && Money(rounding: price.unitMarketPriceUSD) != nil
            }
            return true
        }
        // Catalog activation can replace the mapping before a direct or
        // checkpointed write commits, even with no prior price to withdraw.
        if case let .price(price) = lookup,
           !CollectionStore.acceptsCatalogPrice(price, game: game, key: key, in: context.container) {
            return false
        }
        guard let record = recordForWrite(
            key: key,
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: treatmentIDs
        ) else { return false }

        // The mirror can confirm an unchanged publication while returning the
        // original quote capture. That is a successful check of the current
        // publication: it counts toward today's coverage and keeps the refresh
        // cooldown, but never advances quote provenance (`fetchedAt`), so
        // freshness still ages from the capture, and never appends a price
        // observation. Only a record that already held exactly this quote
        // before the write qualifies; a newly applied quote keeps its own
        // coverage rules, and a quote retained after a failure never counts.
        let priorCheck = record.lastCheckedAt.flatMap { $0 <= date ? $0 : nil }
        let confirmsUnchangedPublication = Self.matchesConfirmedTCGCSVQuote(
            record: record, lookup: lookup, refreshCheckedAt: refreshCheckedAt
        )
        defer {
            if let refreshCheckedAt, case let .price(price) = lookup,
               Self.matchesConfirmedTCGCSVQuote(record: record, lookup: lookup,
                                                refreshCheckedAt: refreshCheckedAt) {
                record.lastCheckedAt = max(refreshCheckedAt, priorCheck ?? .distantPast,
                                           record.lastCheckedAt ?? .distantPast)
                if confirmsUnchangedPublication,
                   refreshCheckedAt <= date.addingTimeInterval(5 * 60),
                   record.lastSuccessfulCheckAt.map({ refreshCheckedAt > $0 }) ?? true {
                    record.lastSuccessfulCheckAt = refreshCheckedAt
                    PriceObservationLog(context: context, index: index).recordSuccessfulCheck(
                        instrumentKey: key, source: price.source, at: refreshCheckedAt
                    )
                }
            }
        }

        let coverageDate: Date
        let observationReceivedAt: Date
        let isNewTCGCSVCapture: Bool
        let isClockRollbackRepair: Bool
        if case let .price(price) = lookup {
            if let invalidatedAt = record.invalidatedAt, price.fetchedAt <= invalidatedAt {
                return false
            }
            // A delayed catalog/provider result cannot replace newer mutable
            // state or leave a false observation/coverage stamp behind.
            // A shared daily TCGCSV quote may predate a later catalog miss.
            // That miss supplies no value to supersede: allow the cached quote
            // to fill the gap, retaining its original retrieval/coverage date.
            // Existing amounts and explicit invalidations keep their guards.
            let fillsCachedTCGCSVGap = price.source == .tcgCSV
                && record.unitMarketPriceUSD == nil
            if !record.isInvalidated, !fillsCachedTCGCSVGap,
               record.isStale(price, now: date) { return true }
            isNewTCGCSVCapture = price.source == .tcgCSV
                && price.retainedAfterRefreshFailure != true
                && (record.source != .tcgCSV
                    || record.fetchedAt != price.fetchedAt
                    || record.unitMarketPriceUSD == nil)
            let isNewStaleCachedQuote = price.source == .justTCG
                && price.retainedAfterRefreshFailure != true
                && price.fetchedAt < date
                && (record.source != .justTCG
                    || record.fetchedAt != price.fetchedAt
                    || record.unitMarketPriceUSD == nil)
            var resolvedReceivedAt = price.fetchedAt
            if isNewTCGCSVCapture || isNewStaleCachedQuote {
                let learnedAt = refreshCheckedAt ?? date
                if learnedAt > price.fetchedAt && learnedAt <= date.addingTimeInterval(5 * 60) {
                    resolvedReceivedAt = learnedAt
                }
            }
            observationReceivedAt = resolvedReceivedAt
            if isNewTCGCSVCapture,
               let checkedAt = refreshCheckedAt,
               checkedAt > price.fetchedAt,
               checkedAt <= date.addingTimeInterval(5 * 60) {
                coverageDate = checkedAt
            } else {
                coverageDate = price.fetchedAt
            }
            isClockRollbackRepair = !record.isInvalidated
                && record.fetchedAt.map { $0 > date.addingTimeInterval(5 * 60) } == true
            // TCGdex can freshly download an older upstream snapshot. Keep the
            // newer raw Pokémon quote, just as Price Check does. Equal source
            // dates still allow restatements; invalidations, imported values,
            // clock repairs and exact vendor bindings retain their own rules.
            if Self.retainsNewerMarketData(existing: record, incoming: price, now: date) {
                if record.lastCheckedAt.map({ coverageDate >= $0 }) ?? true {
                    PriceObservationLog(context: context, index: index).recordSuccessfulCheck(
                        instrumentKey: key, source: price.source, at: coverageDate
                    )
                    record.lastCheckedAt = coverageDate
                    record.lastSuccessfulCheckAt = coverageDate
                    record.lastFailureAt = nil
                    record.lastFailureReasonRaw = nil
                }
                return true
            }
        } else {
            if let checkedAt = record.lastCheckedAt, checkedAt > date { return true }
            coverageDate = date
            observationReceivedAt = date
            isNewTCGCSVCapture = false
            isClockRollbackRepair = false
        }

        let log = PriceObservationLog(context: context, index: index)
        log.recordElapsedEligibility(for: record, at: coverageDate)
        let observationDecision = log.ingest(
            lookup,
            instrumentKey: key,
            marketVariantID: marketVariantID ?? record.marketVariantID,
            receivedAt: observationReceivedAt,
            at: coverageDate
        )

        if observationDecision == .rejectedInvalidQuote {
            record.recordFailure(at: date)
            record.lastFailureReasonRaw = PricingDiagnosticReason.invalidProviderQuote.rawValue
            return false
        }
        if observationDecision == .ignoredAfterInvalidation {
            return false
        }
        if observationDecision == .ignoredOutOfOrder {
            // The local clock may have moved backwards since the last check.
            // The record's future watermark is then untrustworthy, so accept
            // the current quote as the mutable value without appending an
            // observation whose timestamp would sort behind that watermark.
            if isClockRollbackRepair, case let .price(price) = lookup {
                guard record.apply(price) else { return false }
                record.lastFailureReasonRaw = nil
                if let marketVariantID {
                    record.marketVariantID = marketVariantID
                    record.gradedMarketCoverageJSON = nil
                }
            }
            return true
        }

        switch lookup {
        case let .price(price):
            guard record.apply(price) else { return false }
            if isNewTCGCSVCapture,
               let checkedAt = refreshCheckedAt,
               checkedAt > price.fetchedAt,
               checkedAt <= date.addingTimeInterval(5 * 60) {
                record.lastCheckedAt = max(checkedAt, priorCheck ?? .distantPast, record.lastCheckedAt ?? .distantPast)
                record.lastSuccessfulCheckAt = max(checkedAt, record.lastSuccessfulCheckAt ?? .distantPast)
            }
            record.lastFailureReasonRaw = nil
        case let .unavailable(source):
            record.applyUnavailable(source: source, at: date)
            // A real amount clears every prior diagnosis. "The provider had
            // nothing for this variant" does not: it is the same answer the
            // capability stamp already records, and the scanner writes it on
            // every commit of a treatment-qualified Magic card. Clearing here
            // let one scan withdraw the 30-day terminal state and put the card
            // back into the refresh queue it was just taken out of.
            if record.lastFailureReasonRaw != PricingDiagnosticReason.noSupportedProvider.rawValue {
                record.lastFailureReasonRaw = nil
            }
        }

        if let marketVariantID {
            record.marketVariantID = marketVariantID
            record.gradedMarketCoverage = nil
        }
        return true
    }

    func storeImported(
        amount: Double,
        sourceUpdatedAt: Date?,
        game: CardGame,
        printingID: String,
        variantID: String?,
        at importedAt: Date = .now,
        treatmentIDs: [String] = []
    ) {
        guard Money(rounding: amount) != nil else { return }
        let key = PriceRecord.key(
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: treatmentIDs
        )
        guard let record = recordForWrite(
            key: key,
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: treatmentIDs
        ) else { return }
        guard record.effectiveUnitMarketPriceUSD == nil else { return }

        // Value-setting, so it belongs in the observation log — without a row
        // here an entire imported collection would be invisible to the close
        // engine and its whole value would surface as unexplained. But an
        // import is not a provider check, so it writes no `PriceCheckDay`:
        // coverage means "a provider answered today", and a CSV did not.
        PriceObservationLog(context: context, index: index).ingest(
            .price(
                NormalizedPrice(
                    unitMarketPriceUSD: amount,
                    currencyCode: "USD",
                    source: .importedCSV,
                    sourceVariantID: variantID ?? key,
                    sourceUpdatedAt: sourceUpdatedAt,
                    fetchedAt: importedAt
                )
            ),
            instrumentKey: key,
            marketVariantID: record.marketVariantID,
            recordsCoverage: false,
            at: importedAt
        )

        _ = record.applyImported(amount: amount, sourceUpdatedAt: sourceUpdatedAt, importedAt: importedAt)
    }

    /// A refresh attempt that never reached an answer. The previous price stays
    /// exactly where it was — an offline phone should show yesterday's price
    /// labelled as yesterday's, not nothing at all.
    @discardableResult
    func recordFailure(
        game: CardGame,
        printingID: String,
        variantID: String?,
        at date: Date = .now,
        treatmentIDs: [String] = []
    ) -> Bool {
        let key = PriceRecord.key(
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: treatmentIDs
        )
        if enqueue(keys: [key], {
            guard $0.recordFailure(
                game: game, printingID: printingID, variantID: variantID,
                at: date, treatmentIDs: treatmentIDs
            ) else { throw CheckpointError.writeFailed }
        }) { return true }
        guard let record = recordForWrite(
            key: key,
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: treatmentIDs
        ) else { return false }
        if let checkedAt = record.lastCheckedAt, checkedAt > date { return true }
        record.recordFailure(at: date)
        // A target can become supported after a catalog/schema/provider update.
        // Once that target is actually attempted, the old capability stamp must
        // not continue to suppress it for the long terminal retry interval.
        if record.lastFailureReasonRaw == PricingDiagnosticReason.noSupportedProvider.rawValue
            || record.lastFailureReasonRaw == PricingDiagnosticReason.invalidProviderQuote.rawValue {
            record.lastFailureReasonRaw = nil
        }
        return true
    }

    /// Local resolution and bounded-search outcomes are attempts, never
    /// authoritative negative coverage or successful quote observations.
    @discardableResult
    /// The stored record already holds exactly this TCGCSV quote: same source,
    /// capture, variant and amount, with no invalidation, recorded failure or
    /// failure-retained quote. Used only to recognise an unchanged publication.
    static func matchesConfirmedTCGCSVQuote(record: PriceRecord, lookup: PriceLookup,
                                            refreshCheckedAt: Date?) -> Bool {
        guard refreshCheckedAt != nil, case let .price(price) = lookup else { return false }
        return price.source == .tcgCSV && price.retainedAfterRefreshFailure != true
            && !record.isInvalidated && record.lastFailureAt == nil
            && record.source == price.source && record.fetchedAt == price.fetchedAt
            && record.sourceVariantID == price.sourceVariantID
            && record.unitMarketPriceUSD == price.unitMarketPriceUSD
    }

    func recordLookupStatus(
        _ reason: PricingDiagnosticReason, game: CardGame, printingID: String,
        variantID: String?, at date: Date = .now, treatmentIDs: [String] = []
    ) -> Bool {
        let key = PriceRecord.key(game: game, printingID: printingID, variantID: variantID, treatmentIDs: treatmentIDs)
        if enqueue(keys: [key], {
            guard $0.recordLookupStatus(reason, game: game, printingID: printingID, variantID: variantID,
                at: date, treatmentIDs: treatmentIDs) else { throw CheckpointError.writeFailed }
        }) { return true }
        guard let record = recordForWrite(key: key, game: game, printingID: printingID,
            variantID: variantID, treatmentIDs: treatmentIDs) else { return false }
        if let checked = record.lastCheckedAt, checked > date { return true }
        record.lastCheckedAt = date
        record.lastFailureAt = nil
        record.lastFailureReasonRaw = reason.rawValue
        return true
    }

    /// Stamps a capability gap rather than a provider failure. This is used for
    /// identities the live catalog cannot represent at all (for example a
    /// treatment-qualified Magic card or a graded row without a vendor handle).
    /// It intentionally writes no observation and no coverage row: no provider
    /// answered the question.
    @discardableResult
    func recordUnsupportedProvider(
        game: CardGame,
        printingID: String,
        variantID: String?,
        at date: Date = .now,
        treatmentIDs: [String] = []
    ) -> Bool {
        let key = PriceRecord.key(
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: treatmentIDs
        )
        if enqueue(keys: [key], {
            guard $0.recordUnsupportedProvider(
                game: game, printingID: printingID, variantID: variantID,
                at: date, treatmentIDs: treatmentIDs
            ) else { throw CheckpointError.writeFailed }
        }) { return true }
        guard let record = recordForWrite(
            key: key,
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: treatmentIDs
        ) else { return false }
        if let checkedAt = record.lastCheckedAt, checkedAt > date { return true }
        record.lastCheckedAt = date
        record.lastFailureReasonRaw = PricingDiagnosticReason.noSupportedProvider.rawValue
        record.lastFailureAt = nil
        return true
    }

    /// Records catalog coverage without inventing a provider observation or
    /// a failed request. Existing quotes and ownership remain untouched.
    @discardableResult
    func recordMissingMapping(
        game: CardGame, printingID: String, variantID: String?, at date: Date = .now,
        treatmentIDs: [String] = []
    ) -> Bool {
        let key = PriceRecord.key(game: game, printingID: printingID, variantID: variantID, treatmentIDs: treatmentIDs)
        if enqueue(keys: [key], {
            guard $0.recordMissingMapping(game: game, printingID: printingID, variantID: variantID,
                                          at: date, treatmentIDs: treatmentIDs) else { throw CheckpointError.writeFailed }
        }) { return true }
        guard let record = recordForWrite(key: key, game: game, printingID: printingID,
                                         variantID: variantID, treatmentIDs: treatmentIDs) else { return false }
        if let checkedAt = record.lastCheckedAt, checkedAt > date { return true }
        record.lastCheckedAt = date
        record.lastFailureReasonRaw = PricingDiagnosticReason.missingMarketMapping.rawValue
        record.lastFailureAt = nil
        return true
    }

    /// Stores an authoritative card-level graded lookup result without
    /// fabricating a price observation. This keeps data coverage distinct from
    /// a capability gap or a failed network request.
    @discardableResult
    func recordGradedMarketCoverage(
        _ coverage: GradedMarketCoverage,
        game: CardGame,
        printingID: String,
        variantID: String?,
        at date: Date = .now,
        treatmentIDs: [String] = []
    ) -> Bool {
        let key = PriceRecord.key(
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: treatmentIDs
        )
        if enqueue(keys: [key], {
            guard $0.recordGradedMarketCoverage(
                coverage, game: game, printingID: printingID, variantID: variantID,
                at: date, treatmentIDs: treatmentIDs
            ) else { throw CheckpointError.writeFailed }
        }) { return true }
        guard let record = recordForWrite(
            key: key,
            game: game,
            printingID: printingID,
            variantID: variantID,
            treatmentIDs: treatmentIDs
        ) else { return false }
        if let checkedAt = record.lastCheckedAt, checkedAt > date { return true }
        guard record.effectiveUnitMarketPriceUSD == nil else {
            record.gradedMarketCoverage = nil
            if let reason = record.lastFailureReasonRaw.flatMap(PricingDiagnosticReason.init(rawValue:)),
               reason.isGradedCoverageResult {
                record.lastFailureReasonRaw = nil
            }
            return true
        }

        record.gradedMarketCoverage = coverage
        record.lastCheckedAt = date
        record.lastSuccessfulCheckAt = date
        record.lastFailureAt = nil
        record.lastFailureReasonRaw = coverage.status.diagnosticReasonRawValue
        return true
    }

    /// Saves only this store's context. A failed save is rolled back immediately
    /// so a later caller cannot inherit a half-staged price write and commit it
    /// together with unrelated work. Production refreshes use a dedicated
    /// context as an additional isolation boundary.
    @discardableResult
    func save(shouldContinue: () -> Bool = { true }) -> Bool {
        if let checkpoint {
            guard !checkpoint.writes.isEmpty else { return true }
            defer { discardPendingWrites() }
            do {
                try CollectionWriteSerializer.perform(
                    container: context.container,
                    timeout: Thread.isMainThread ? .mainThread : .wait
                ) { freshContext in
                    let freshIndex = PriceRefreshDataIndex(
                        context: freshContext, instrumentKeys: Array(checkpoint.keys)
                    )
                    guard freshIndex.isUsable else { throw CheckpointError.writeFailed }
                    let fresh = PriceStore(context: freshContext, index: freshIndex)
                    for write in checkpoint.writes { try write(fresh) }
                    guard shouldContinue() else { throw CancellationError() }
                    try freshContext.save()
                    // Keep the planning/display cache current without retaining
                    // checkpoint contexts or saving these read-side copies.
                    for key in checkpoint.keys {
                        guard let index else { continue }
                        guard let source = fresh.record(forKey: key) else {
                            index.setRecords([], forKey: key)
                            continue
                        }
                        let copy = PriceRecord(
                            key: key, game: CardGame(rawValue: source.game),
                            printingID: source.printingID, variantID: source.variantID
                        )
                        Self.copyReadState(from: source, to: copy)
                        index.setRecords([copy], forKey: key)
                    }
                }
                return true
            } catch {
                return false
            }
        }
        guard context.hasChanges else { return true }
        let saveState = PerformanceSignpost.beginInterval(
            "PriceStore.save",
            id: PerformanceSignpost.makeID(),
            "changed=true"
        )
        var outcome = "failed"
        defer {
            PerformanceSignpost.endInterval(
                "PriceStore.save",
                saveState,
                "outcome=\(outcome)"
            )
        }
        do {
            guard shouldContinue() else { throw CancellationError() }
            try context.save()
            outcome = "saved"
            return true
        } catch {
            context.rollback()
            index?.reload()
            return false
        }
    }

    private static func copyReadState(from source: PriceRecord, to copy: PriceRecord) {
        copy.game = source.game
        copy.printingID = source.printingID
        copy.variantID = source.variantID
        copy.magicTreatmentIDsRaw = source.magicTreatmentIDsRaw
        copy.unitMarketPriceUSD = source.unitMarketPriceUSD
        copy.currencyCode = source.currencyCode
        copy.sourceRaw = source.sourceRaw
        copy.sourceVariantID = source.sourceVariantID
        copy.sourceUpdatedAt = source.sourceUpdatedAt
        copy.fetchedAt = source.fetchedAt
        copy.justTCGFetchedAt = source.justTCGFetchedAt
        copy.lastCheckedAt = source.lastCheckedAt
        copy.lastSuccessfulCheckAt = source.lastSuccessfulCheckAt
        copy.lastFailureAt = source.lastFailureAt
        copy.lastFailureReasonRaw = source.lastFailureReasonRaw
        copy.invalidatedAt = source.invalidatedAt
        copy.catalogPriceIdentity = source.catalogPriceIdentity
        copy.gradedMarketCoverageJSON = source.gradedMarketCoverageJSON
        copy.itemKindRaw = source.itemKindRaw
        copy.canonicalMarketID = source.canonicalMarketID
        copy.marketVariantID = source.marketVariantID
        copy.gradedPrinting = source.gradedPrinting
        copy.marketRegionRaw = source.marketRegionRaw
        copy.providerGameUpdatedAt = source.providerGameUpdatedAt
        copy.historyObservationCount = source.historyObservationCount
        copy.periodChangeCount = source.periodChangeCount
        copy.periodLow = source.periodLow
        copy.periodHigh = source.periodHigh
        copy.coefficientOfVariation = source.coefficientOfVariation
    }
}
