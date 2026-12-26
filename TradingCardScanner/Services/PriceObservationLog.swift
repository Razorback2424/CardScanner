import Foundation
import SwiftData

/// Versioned rules for deciding which stored price evidence can participate in
/// valuation. The stamp is local because observations are local; it lets a
/// release that changes a read rule reconcile the value transition once rather
/// than silently changing the replay's basis underneath the user.
enum PriceReadabilityRules {
    /// Version 1 is the first stamped release. It covers the treatment-aware
    /// price keys and the legacy aliases that became readable without a new
    /// provider response.
    static let currentVersion = 1
    static let defaultsKey = "priceReadabilityRulesVersion"

    static func lastAppliedVersion(defaults: UserDefaults) -> Int {
        (defaults.object(forKey: defaultsKey) as? NSNumber)?.intValue ?? 0
    }
}

/// The classification rules for the price observation log, as pure functions
/// over value types.
///
/// Deliberately separate from the store so every rule here is testable without
/// a container, and so the *decision* stays at ingestion. Classification needs
/// provider semantics — whether the provider publishes its own clock at all —
/// and that context is gone by the time the portfolio engine walks a timeline.
enum PriceObservationRules {
    /// A provider answer, normalized into the terms the log reasons in.
    struct Candidate: Equatable, Sendable {
        var value: PriceObservationValue
        /// Legacy records can contain a usable amount without preserving the
        /// provider that wrote it. Keep that provenance unknown rather than
        /// inventing a provider merely to make the row backfillable.
        var source: PriceSource?
        /// The provider's "current through" clock, or `nil` where it publishes
        /// none.
        var sourceUpdatedAt: Date?
        var capturedAt: Date? = nil
        var receivedAt: Date
        var priceExpiresAt: Date? = nil

        /// Whether `effectiveAt` will be a real provider claim rather than a
        /// stand-in for the fetch time.
        var isSourceStamped: Bool {
            source?.publishesSourceTimestamp == true && sourceUpdatedAt != nil
        }

        /// What gets stored as `effectiveAt`. Falls back to knowledge time for
        /// providers with no clock, with `isSourceStamped` recording which of
        /// the two it is so nothing downstream mistakes one for the other.
        var effectiveAt: Date { sourceUpdatedAt ?? capturedAt ?? receivedAt }
    }

    /// The newest existing observation for the same instrument.
    struct Previous: Equatable, Sendable {
        var value: PriceObservationValue
        var effectiveAt: Date
        var receivedAt: Date
        var isSourceStamped: Bool
        var kind: PriceObservationKind = .marketUpdate
    }

    enum Decision: Equatable, Sendable {
        /// Append a row of this kind.
        case append(PriceObservationKind)
        /// Nothing value-setting happened. The prior value stands, and the
        /// check is still recorded as coverage.
        case unchanged
        /// A non-finite or unrepresentable provider amount. Not a successful
        /// check and never persisted as value evidence.
        case rejectedInvalidQuote
        /// A response that was already received before an explicit
        /// invalidation. It is not allowed to become newer evidence merely
        /// because a delayed caller wrote it after the invalidation.
        case ignoredAfterInvalidation
        /// A delayed response older than the latest observation. It must not
        /// append history or make the old quote look like a fresh check.
        case ignoredOutOfOrder
    }

    /// Whether a provider answer is value-setting, and if so what it means.
    nonisolated static func decide(candidate: Candidate, previous: Previous?) -> Decision {
        if previous?.kind == .physicalReview || previous?.kind == .unrecognized {
            return .ignoredAfterInvalidation
        }
        if let previous,
           previous.value.amount == nil,
           (previous.receivedAt > candidate.receivedAt
            || (previous.receivedAt == candidate.receivedAt && previous.kind != .eligibilityExpiry)
            || (previous.kind != .eligibilityExpiry
                && candidate.capturedAt.map { previous.receivedAt >= $0 } == true)) {
            return .ignoredAfterInvalidation
        }

        if let previous, candidate.receivedAt < previous.receivedAt {
            return .ignoredOutOfOrder
        }

        // Identical value *and* identical provenance: the app has learned
        // nothing new. Appending here would fill the log with thousands of
        // rows a day that say "still $42, still from the same object".
        if let previous, previous.value == candidate.value {
            return .unchanged
        }

        // A provider or mapping transition changes what the app is pricing.
        // Even if the new object is worth more, that delta is a pricing
        // adjustment, not appreciation.
        if let previous,
           previous.value.sourceRaw != candidate.value.sourceRaw
            || previous.value.sourceVariantID != candidate.value.sourceVariantID
            || previous.value.marketVariantID != candidate.value.marketVariantID {
            return .append(.sourceTransition)
        }

        // A provider that publishes its own clock and hands back a clock at or
        // before the one already recorded is republishing a period it has
        // already reported. That is a restatement of history, not the market
        // moving, and it must not read as performance. Only meaningful when
        // the previous row was itself source-stamped — comparing a provider
        // clock against a fetch time compares two different kinds of moment.
        if let previous,
           previous.isSourceStamped,
           candidate.isSourceStamped,
           candidate.effectiveAt <= previous.effectiveAt {
            return .append(.sourceRestatement)
        }

        // Everything else — including every value from a provider with no
        // clock, such as Scryfall — is a market update unless separate
        // evidence says otherwise.
        return .append(.marketUpdate)
    }
}

/// Reads and appends the price observation log, and records the separate
/// evidence that a check actually succeeded.
///
/// Three provider outcomes, three different sets of writes:
///
/// | Outcome                     | Observation | `PriceCheckDay` | `lastSuccessfulCheckAt` |
/// |-----------------------------|-------------|-----------------|-------------------------|
/// | priced, value changed       | append      | write           | set                     |
/// | priced, value unchanged     | none        | write           | set                     |
/// | unavailable for this variant| none        | write           | set                     |
/// | request failed              | none        | none            | untouched               |
///
/// "Unavailable" writing no observation is the load-bearing part. It is a real,
/// current answer — the app asked and the provider has nothing for this exact
/// physical variant — so it counts as coverage, but it must not remove a price
/// the app legitimately holds. Explicit withdrawals and known eligibility
/// transitions are separate value-setting evidence.
struct PriceObservationLog {
    let context: ModelContext
    let index: PriceRefreshDataIndex?
    private let reconciliationSave: (() throws -> Void)?

    init(context: ModelContext, index: PriceRefreshDataIndex? = nil,
         reconciliationSave: (() throws -> Void)? = nil) {
        self.context = context
        self.index = index
        self.reconciliationSave = reconciliationSave
    }

    /// Observation rows are local-only, so two SwiftData contexts in the same
    /// process can otherwise both observe the same absence and seed it. The
    /// portfolio computation actor is the production owner, while this narrow
    /// process-wide lock keeps a background computation and a foreground retry
    /// from racing during the handoff. The second context fetches again after
    /// the first context saves, so the absence check remains idempotent without
    /// adding a synced schema watermark to `PriceRecord`.
    private static let backfillLock = NSLock()
    /// Reading the log must not be able to establish the portfolio epoch as a
    /// side effect. The epoch owner pins the zone explicitly; this fallback is
    /// only for callers that operate before an epoch exists.
    var timeZone: TimeZone = PortfolioCalendar.pinnedTimeZone() ?? .current

    // MARK: - Reading

    func newestObservation(instrumentKey: String) -> PriceObservation? {
        if let index, index.isUsable {
            return index.newestObservation(forInstrumentKey: instrumentKey)
        }
        var descriptor = FetchDescriptor<PriceObservation>(
            predicate: #Predicate { $0.instrumentKey == instrumentKey },
            sortBy: [
                SortDescriptor(\.receivedAt, order: .reverse),
                SortDescriptor(\.id, order: .reverse)
            ]
        )
        descriptor.fetchLimit = 1
        guard let latest = try? context.fetch(descriptor).first else { return nil }
        let instant = latest.receivedAt
        let ties = FetchDescriptor<PriceObservation>(predicate: #Predicate {
            $0.instrumentKey == instrumentKey && $0.receivedAt == instant
        })
        return (try? context.fetch(ties))?.max { PriceObservation.isNewer($1, than: $0) }
    }

    func observations(instrumentKey: String) -> [PriceObservation] {
        let descriptor = FetchDescriptor<PriceObservation>(
            predicate: #Predicate { $0.instrumentKey == instrumentKey },
            sortBy: [
                SortDescriptor(\.receivedAt, order: .forward),
                SortDescriptor(\.id, order: .forward)
            ]
        )
        return ((try? context.fetch(descriptor)) ?? []).sorted { PriceObservation.isNewer($1, than: $0) }
    }

    func checkDay(instrumentKey: String, day: Date) -> PriceCheckDay? {
        if let index, index.isUsable, index.canReadCheckDay(day) {
            return index.checkDay(instrumentKey: instrumentKey, day: day)
        }
        let descriptor = FetchDescriptor<PriceCheckDay>(
            predicate: #Predicate { $0.instrumentKey == instrumentKey && $0.portfolioDay == day }
        )
        return try? PriceCheckDay.preferred(from: context.fetch(descriptor))
    }

    // MARK: - Writing

    /// Records one successful provider answer: appends an observation if the
    /// answer is value-setting, and always records the coverage evidence.
    @discardableResult
    /// `recordsCoverage` is false for the one value-setting path that is not a
    /// provider check: a CSV import. The value is real and belongs in the log,
    /// but "1,276 of 1,284 repriced today" means a provider answered, and a
    /// spreadsheet did not.
    func ingest(
        _ lookup: PriceLookup,
        instrumentKey: String,
        marketVariantID: String?,
        recordsCoverage: Bool = true,
        receivedAt: Date? = nil,
        at date: Date
    ) -> PriceObservationRules.Decision {
        let decision: PriceObservationRules.Decision
        let source: PriceSource?

        switch lookup {
        case let .price(price):
            guard price.unitMarketPriceUSD.isFinite,
                  price.unitMarketPriceUSD >= 0,
                  let amount = Money(rounding: price.unitMarketPriceUSD) else {
                return .rejectedInvalidQuote
            }
            let candidate = PriceObservationRules.Candidate(
                value: PriceObservationValue(
                    amount: amount,
                    currencyCode: price.currencyCode,
                    sourceRaw: price.source.rawValue,
                    sourceVariantID: price.sourceVariantID,
                    marketVariantID: marketVariantID
                ),
                source: price.source,
                sourceUpdatedAt: price.sourceUpdatedAt,
                capturedAt: price.fetchedAt,
                receivedAt: receivedAt ?? price.fetchedAt,
                priceExpiresAt: price.expiresAt
            )
            decision = PriceObservationRules.decide(
                candidate: candidate,
                previous: previous(forKey: instrumentKey)
            )
            if case let .append(kind) = decision {
                append(candidate: candidate, kind: kind, instrumentKey: instrumentKey)
            }
            source = price.source

        case let .unavailable(unavailableSource):
            // No row. The prior value carries forward and goes stale, which is
            // exactly what `PriceRecord.applyUnavailable` already does on
            // purpose. Writing a `nil` observation here would make `nil` mean
            // two different things in the same column.
            decision = .unchanged
            source = unavailableSource
        }

        if recordsCoverage, decision != .ignoredOutOfOrder,
           decision != .ignoredAfterInvalidation {
            recordSuccessfulCheck(instrumentKey: instrumentKey, source: source, at: date)
        }
        return decision
    }

    /// Withdraws a value the app should never have held — a price discovered to
    /// have been attached to the wrong market variant. Scheduled eligibility
    /// transitions use a separate local kind without mutating source evidence.
    @discardableResult
    func recordInvalidation(
        instrumentKey: String,
        source: PriceSource,
        at date: Date = .now
    ) -> PriceObservation? {
        let record = PriceStore(context: context, index: index).record(forKey: instrumentKey)
        let previous = newestObservation(instrumentKey: instrumentKey)

        // Invalidation is idempotent. This also repairs a record created by an
        // older build that already has the invalidation row but did not mirror
        // the withdrawn state onto PriceRecord.
        if let previous, previous.kind == .explicitInvalidation {
            record?.invalidate(at: previous.receivedAt)
            return previous
        }

        // Backfilled or legacy records may not have an observation yet. They
        // are still valid invalidation targets; requiring a prior log row would
        // leave the collection/detail readers able to show the value forever.
        if let previous, previous.amount == nil { return nil }
        guard previous?.amount != nil
            || record?.effectiveUnitMarketPriceUSD != nil else {
            return nil
        }

        let observation = PriceObservation(
            instrumentKey: instrumentKey,
            kind: .explicitInvalidation,
            amount: nil,
            currencyCode: previous?.currencyCode ?? record?.currencyCode ?? "USD",
            source: source,
            sourceVariantID: previous?.sourceVariantID ?? record?.sourceVariantID,
            marketVariantID: previous?.marketVariantID ?? record?.marketVariantID,
            effectiveAt: date,
            receivedAt: date,
            isSourceStamped: false
        )
        if let record, !record.invalidate(at: date) { return nil }
        context.insert(observation)
        index?.insert(observation)
        return observation
    }

    /// One row per instrument per day, upserted. The timestamp advances so the
    /// day records the *latest* success, but the row's existence is the fact
    /// coverage actually reads.
    func recordSuccessfulCheck(
        instrumentKey: String,
        source: PriceSource?,
        at date: Date
    ) {
        let day = PortfolioCalendar.day(containing: date, in: timeZone)
        if let existing = checkDay(instrumentKey: instrumentKey, day: day) {
            if date > existing.lastSuccessfulCheckAt {
                existing.lastSuccessfulCheckAt = date
                existing.sourceRaw = source?.rawValue ?? existing.sourceRaw
            }
            index?.insert(existing)
            return
        }
        let checkDay = PriceCheckDay(
            instrumentKey: instrumentKey,
            portfolioDay: day,
            lastSuccessfulCheckAt: date,
            source: source
        )
        context.insert(checkDay)
        index?.insert(checkDay)
    }

    /// Discards check days older than the coverage window.
    ///
    /// The counterpart to the window in `coverageIndexThrowing`: bounding the
    /// read alone would leave the rows on disk forever, and this table is the
    /// one that grows with calendar time no matter what the user does. What is
    /// lost is only the ability to *recompute* coverage for those days —
    /// `PortfolioDailyClose` records what it was, and is never pruned.
    ///
    /// Observations are deliberately not pruned here. They are the valuation
    /// history the replay walks, and `PriceObservationRules.decide` already
    /// keeps them from growing on unchanged prices.
    @discardableResult
    func pruneCheckDays(before day: Date) -> Int {
        let descriptor = FetchDescriptor<PriceCheckDay>(
            predicate: #Predicate { $0.portfolioDay < day }
        )
        guard let stale = try? context.fetch(descriptor), !stale.isEmpty else { return 0 }
        for row in stale { context.delete(row) }
        return stale.count
    }

    // MARK: - Synced-record reconciliation

    /// Materialize an elapsed, previously learned deadline before *any* writer
    /// replaces its mutable quote or observation baseline. No provider clock is
    /// backdated: only a locally known future deadline can act at that deadline.
    @discardableResult
    func recordElapsedEligibility(for record: PriceRecord, at date: Date,
                                  previous: PriceObservation? = nil) -> PriceObservation? {
        guard let evidence = record.exactGradedQuoteEvidence,
              evidence.checkedAt <= date,
              record.marketVariantID == evidence.variantID,
              evidence.withdrawsCurrentQuote(at: date) else { return nil }
        let previous = previous ?? newestObservation(instrumentKey: record.key)
        guard previous?.kind.withdrawsValue != true else { return nil }
        if evidence.marketPriceMissing == true, previous == nil, record.unitMarketPriceUSD == nil {
            return nil
        }
        let learnedAt: Date
        if let previous {
            guard previous.receivedAt <= date else { return nil }
            if previous.isReceiptOfSyncedQuote(evidence, record: record),
               let receipt = previous.validatedSyncedGradedQuoteReceipt {
                guard receipt.learnedAt <= date else { return nil }
                learnedAt = receipt.learnedAt
            } else if previous.syncedGradedQuoteEvidenceJSON == nil,
                      previous.matchesStoredExactQuote(evidence, record: record),
                      InventoryLedger.resolveValuation(observation: previous, record: record, at: date).unitPrice == nil {
                // Older builds did not persist deadline receipts. An exact
                // match can repair today's excluded value, but neither clock
                // ordering proves when this device learned a synced deadline.
                // Genuinely newer/ambiguous quotes keep their protections.
                learnedAt = date
            } else {
                return nil
            }
        } else {
            learnedAt = date
        }
        let deadline = evidence.marketPriceMissing != true && evidence.lifecycle.status == "current"
            ? evidence.lifecycle.priceExpiresAt : nil
        let transitionAt: Date
        if previous != nil, let deadline, deadline > learnedAt {
            transitionAt = deadline
        } else {
            // Already-expired evidence, or a synced record with no local
            // knowledge baseline, cannot invent an earlier local interval.
            transitionAt = learnedAt
        }
        let withdrawal = appendWithdrawal(record: record, previous: previous, kind: .eligibilityExpiry,
                                          at: transitionAt, learnedAt: learnedAt)
        if let receipt = previous?.validatedSyncedGradedQuoteReceipt, receipt.matchesWithdrawal(withdrawal) {
            withdrawal.syncedGradedQuoteReceipt = receipt
        }
        return withdrawal
    }

    private func appendWithdrawal(record: PriceRecord, previous: PriceObservation?,
                                  kind: PriceObservationKind, at date: Date, learnedAt: Date) -> PriceObservation {
        let row = PriceObservation(instrumentKey: record.key, kind: kind, amount: nil,
            currencyCode: record.currencyCode, source: record.source ?? previous?.source,
            sourceVariantID: record.sourceVariantID ?? previous?.sourceVariantID,
            marketVariantID: record.marketVariantID ?? previous?.marketVariantID,
            effectiveAt: learnedAt, receivedAt: date, isSourceStamped: false)
        context.insert(row)
        index?.insert(row)
        return row
    }

    /// The provider-write path knows when this device checked the lifecycle.
    /// Store that proof before a later synced record can replace the evidence.
    func recordLocalQuoteReceipt(for record: PriceRecord, learnedAt date: Date) {
        guard record.lastCheckedAt == date,
              let observation = newestObservation(instrumentKey: record.key) else { return }
        recordSyncedQuoteReceipt(on: observation, from: record, learnedAt: date, isLocalCheck: true)
    }

    /// Reconciles the current synced price-record state into this device's
    /// local knowledge history.
    ///
    /// `PriceRecord` overwrites in place, so every valuation this app computed
    /// before the log existed is already gone. What survives is the *current*
    /// value and when it was fetched, and that is enough to open the log
    /// honestly: "as of this moment, this is what the app believed".
    ///
    /// A record can arrive from another device after this device has already
    /// observed an older value. Comparing only for an absent observation — the
    /// old backfill rule — leaves the portfolio walk on that older value. A
    /// materially different current record therefore becomes a new local
    /// observation, with `localKnowledgeTime` as `receivedAt`. The remote
    /// device's `fetchedAt` is never copied into this device's history.
    ///
    /// Explicitly invalidated records are reconciled too, including when this
    /// device has no prior local observation. An invalidation is authoritative
    /// state, not a missing-price fallback.
    ///
    /// A process-local mutex serializes the app's main and computation
    /// contexts, but it cannot deduplicate two devices' local-only observations;
    /// that cross-device limitation is intentional and remains value-neutral.
    @discardableResult
    func backfillFromRecords(
        receivedAt localKnowledgeTime: Date = .now,
        existingObservations: [PriceObservation]? = nil,
        defaults: UserDefaults = .standard
    ) -> Int {
        synchronizeRecords(
            receivedAt: localKnowledgeTime,
            existingObservations: existingObservations,
            defaults: defaults
        ).written
    }

    /// Reconciles changed or invalidated synced records into the local
    /// observation history and returns the materialised rows for replay.
    func reconcileSyncedRecordsAndReturnObservations(
        learnedAt localKnowledgeTime: Date = .now,
        existingObservations: [PriceObservation]? = nil,
        defaults: UserDefaults = .standard
    ) -> [PriceObservation] {
        synchronizeRecords(
            receivedAt: localKnowledgeTime,
            existingObservations: existingObservations,
            defaults: defaults
        ).observations
    }

    /// Returns the records alongside the observations they were reconciled
    /// with. A caller that read the records again could see a price saved in
    /// between, whose transition the returned observations do not contain.
    func reconcileForComputation(
        learnedAt date: Date
    ) -> (records: [PriceRecord], observations: [PriceObservation], succeeded: Bool) {
        let result = synchronizeRecords(receivedAt: date, existingObservations: nil)
        return (result.records, result.observations, result.succeeded)
    }

    #if DEBUG
    /// Test/support seam for a read failure. Production callers use the
    /// context-backed overloads above; this keeps the failure branch
    /// reproducible without manufacturing a corrupt SwiftData store.
    @discardableResult
    func backfillFromRecordsForTesting(
        receivedAt localKnowledgeTime: Date = .now,
        fetchExistingObservations: @escaping () throws -> [PriceObservation],
        defaults: UserDefaults = .standard
    ) -> Int {
        synchronizeRecords(
            receivedAt: localKnowledgeTime,
            existingObservations: nil,
            fetchExistingObservations: fetchExistingObservations,
            defaults: defaults
        ).written
    }
    #endif

    private func synchronizeRecords(
        receivedAt localKnowledgeTime: Date,
        existingObservations: [PriceObservation]?,
        fetchExistingObservations: (() throws -> [PriceObservation])? = nil,
        defaults: UserDefaults = .standard
    ) -> (written: Int, records: [PriceRecord], observations: [PriceObservation], succeeded: Bool) {
        Self.backfillLock.lock()
        defer { Self.backfillLock.unlock() }

        let allRecords: [PriceRecord]
        let reviewCards: [CollectedCard]
        do {
            allRecords = try context.fetch(FetchDescriptor<PriceRecord>())
            reviewCards = try context.fetch(FetchDescriptor<CollectedCard>())
        } catch { return (0, [], [], false) }
        var recordsByKey: [String: PriceRecord] = [:]
        for record in allRecords {
            if let existing = recordsByKey[record.key],
               !PriceStore.isPreferred(record, over: existing) {
                continue
            }
            recordsByKey[record.key] = record
        }
        let records = recordsByKey.values.sorted { $0.key < $1.key }
        // Imported holdings keep their physical and catalog identity. Every
        // readable alias receives the exclusion; no ownership row is rekeyed.
        let reviewKeys = Set(reviewCards.filter(PokemonReviewedPhysicalObjects.requiresReview)
            .flatMap(\.priceLookupKeys))
        var observations: [PriceObservation]
        if let existingObservations {
            observations = existingObservations
        } else {
            do {
                observations = try fetchExistingObservations?()
                    ?? context.fetch(FetchDescriptor<PriceObservation>())
            } catch {
                // An unreadable observation log is not an empty log. Seeding
                // from that unknown baseline would duplicate every priced
                // record while the computation is already reporting the store
                // defect.
                return (0, [], [], false)
            }
        }
        var newestByInstrument: [String: PriceObservation] = [:]
        for observation in observations {
            if let existing = newestByInstrument[observation.instrumentKey] {
                let existingIsNewer = !PriceObservation.isNewer(observation, than: existing)
                if existingIsNewer { continue }
            }
            newestByInstrument[observation.instrumentKey] = observation
        }
        var written = 0
        var receiptMetadataChanged = false

        let previousRulesVersion = PriceReadabilityRules.lastAppliedVersion(defaults: defaults)
        let readabilityTransitionKeys: Set<String>
        if previousRulesVersion < PriceReadabilityRules.currentVersion {
            readabilityTransitionKeys = readRuleTransitionKeys(recordsByKey: recordsByKey)
        } else {
            readabilityTransitionKeys = []
        }

        // A read-rule migration is an app-knowledge transition, not a market
        // update. Force the one new usable value through the existing
        // `.sourceTransition` bucket so the replay can explain it. If the
        // newest observation already carries the same usable value, the
        // current replay has no value delta to reconcile and no duplicate row
        // is warranted.
        for key in readabilityTransitionKeys.sorted() {
            guard let record = recordsByKey[key],
                  let candidate = candidate(for: record, receivedAt: localKnowledgeTime)
            else { continue }
            let previous = newestByInstrument[key]
            if let previous, previous.value == candidate.value {
                continue
            }
            let observation = PriceObservation(
                instrumentKey: key,
                kind: .sourceTransition,
                amount: candidate.value.amount,
                currencyCode: candidate.value.currencyCode,
                source: candidate.source,
                sourceVariantID: candidate.value.sourceVariantID,
                marketVariantID: candidate.value.marketVariantID,
                effectiveAt: candidate.effectiveAt,
                receivedAt: candidate.receivedAt,
                isSourceStamped: candidate.isSourceStamped,
                priceExpiresAt: candidate.priceExpiresAt
            )
            recordSyncedQuoteReceipt(on: observation, from: record, learnedAt: localKnowledgeTime)
            context.insert(observation)
            observations.append(observation)
            newestByInstrument[key] = observation
            written += 1
        }

        for record in records {
            var previous = newestByInstrument[record.key]

            if reviewKeys.contains(record.key) || PokemonReviewedPhysicalObjects.requiresReview(priceKey: record.key) {
                if previous?.kind != .physicalReview {
                    let row = appendWithdrawal(record: record, previous: previous, kind: .physicalReview,
                        at: localKnowledgeTime, learnedAt: localKnowledgeTime)
                    observations.append(row)
                    newestByInstrument[record.key] = row
                    written += 1
                }
                continue
            }

            let supersedesReceivedQuote = previous.map {
                isNewerSyncedQuote(record, than: $0, learnedAt: localKnowledgeTime)
            } ?? false
            let wasOutOfOrder = previous.map { isOutOfOrder(record: record, comparedTo: $0) } ?? false
            let priorReceipt = previous?.validatedSyncedGradedQuoteReceipt ?? previous?.validatedWithdrawnGradedQuoteReceipt
            var materializedReceiptExpiry = false
            if let prior = previous,
               let receipt = prior.validatedSyncedGradedQuoteReceipt,
               receipt.evidence.lifecycle.status == "current",
               let deadline = receipt.evidence.lifecycle.priceExpiresAt,
               deadline > receipt.learnedAt, deadline <= localKnowledgeTime {
                // The mutable record may already contain a replacement, even
                // a non-USD quote. This old, locally known deadline remains
                // valid independently of that replacement's eligibility.
                let row = PriceObservation(instrumentKey: prior.instrumentKey, kind: .eligibilityExpiry, amount: nil,
                    currencyCode: prior.currencyCode, source: prior.source,
                    sourceVariantID: prior.sourceVariantID, marketVariantID: prior.marketVariantID,
                    effectiveAt: receipt.learnedAt, receivedAt: deadline, isSourceStamped: false)
                row.syncedGradedQuoteReceipt = receipt
                context.insert(row)
                index?.insert(row)
                observations.append(row)
                newestByInstrument[record.key] = row
                previous = row
                materializedReceiptExpiry = true
                written += 1
            }

            if !record.isInvalidated, record.exactGradedQuoteIsWithdrawn(at: localKnowledgeTime) {
                let withdrawal: PriceObservation?
                if supersedesReceivedQuote, previous?.kind.withdrawsValue != true {
                    // A replacement first learned after its own expiry cannot
                    // claim that its deadline was known locally any earlier.
                    withdrawal = appendWithdrawal(record: record, previous: previous, kind: .eligibilityExpiry,
                        at: localKnowledgeTime, learnedAt: localKnowledgeTime)
                } else {
                    withdrawal = recordElapsedEligibility(for: record, at: localKnowledgeTime, previous: previous)
                }
                if let row = withdrawal {
                    observations.append(row)
                    newestByInstrument[record.key] = row
                    written += 1
                }
                // The stored historical amount is not a new quote. In
                // particular it must not alternate recovery and withdrawal.
                continue
            }
            if !record.isInvalidated, let previous, previous.kind == .eligibilityExpiry,
               !supersedesReceivedQuote, !materializedReceiptExpiry,
               (record.fetchedAt ?? .distantPast) <= previous.receivedAt { continue }

            if record.isInvalidated {
                guard previous?.kind != .explicitInvalidation else { continue }
                if wasOutOfOrder { continue }
                let observation = PriceObservation(
                    instrumentKey: record.key,
                    kind: .explicitInvalidation,
                    amount: nil,
                    currencyCode: record.currencyCode,
                    source: record.source ?? previous?.source ?? .justTCG,
                    sourceVariantID: record.sourceVariantID ?? previous?.sourceVariantID,
                    marketVariantID: record.marketVariantID ?? previous?.marketVariantID,
                    effectiveAt: localKnowledgeTime,
                    receivedAt: localKnowledgeTime,
                    isSourceStamped: false
                )
                context.insert(observation)
                observations.append(observation)
                newestByInstrument[record.key] = observation
                written += 1
                continue
            }

            if materializedReceiptExpiry || previous?.kind == .eligibilityExpiry, let receipt = priorReceipt,
               record.exactGradedQuoteEvidence == nil,
               record.sourceRaw == receipt.sourceRaw, record.sourceVariantID == receipt.sourceVariantID,
               record.marketVariantID == receipt.marketVariantID, record.currencyCode == receipt.currencyCode {
                // Losing lifecycle metadata cannot make the same elapsed quote
                // current again. A later provider update can establish a new
                // quote; an equal/missing update clock cannot establish one.
                guard let updatedAt = record.sourceUpdatedAt, let knownUpdate = receipt.sourceUpdatedAt,
                      updatedAt > knownUpdate else { continue }
            }

            // Preserve native-currency evidence just as ingestion does. A
            // USD -> non-USD transition withdraws portfolio priceability and
            // must reach replay even though its amount cannot enter the total.
            guard let nativeAmount = record.unitMarketPriceUSD,
                  nativeAmount.isFinite, nativeAmount >= 0,
                  let money = Money(rounding: nativeAmount) else { continue }
            let source = record.source
            if !supersedesReceivedQuote, wasOutOfOrder { continue }

            let candidate = PriceObservationRules.Candidate(
                value: PriceObservationValue(
                    amount: money,
                    currencyCode: record.currencyCode,
                    sourceRaw: source?.rawValue ?? "",
                    sourceVariantID: record.sourceVariantID,
                    marketVariantID: record.marketVariantID
                ),
                source: source,
                sourceUpdatedAt: record.sourceUpdatedAt,
                // A synced PriceRecord's fetchedAt belongs to the device that
                // originally fetched it. This device learned the inherited
                // value now and must not fabricate history by copying that
                // remote timestamp into local knowledge time.
                receivedAt: localKnowledgeTime,
                priceExpiresAt: record.priceExpiresAt
            )
            let decision = PriceObservationRules.decide(
                candidate: candidate,
                previous: previous.map {
                    PriceObservationRules.Previous(
                        value: $0.value,
                        effectiveAt: $0.effectiveAt,
                        receivedAt: $0.receivedAt,
                        isSourceStamped: $0.isSourceStamped,
                        kind: $0.kind
                    )
                }
            )
            if decision == .unchanged, let previous {
                if recordSyncedQuoteReceipt(on: previous, from: record, learnedAt: localKnowledgeTime) {
                    receiptMetadataChanged = true
                }
                continue
            }
            guard case let .append(kind) = decision else { continue }

            let observation = PriceObservation(
                instrumentKey: record.key,
                kind: kind,
                amount: candidate.value.amount,
                currencyCode: candidate.value.currencyCode,
                source: candidate.source,
                sourceVariantID: candidate.value.sourceVariantID,
                marketVariantID: candidate.value.marketVariantID,
                effectiveAt: candidate.effectiveAt,
                receivedAt: candidate.receivedAt,
                isSourceStamped: candidate.isSourceStamped,
                priceExpiresAt: candidate.priceExpiresAt
            )
            recordSyncedQuoteReceipt(on: observation, from: record, learnedAt: localKnowledgeTime)
            context.insert(observation)
            observations.append(observation)
            newestByInstrument[record.key] = observation
            written += 1
        }

        if written > 0 || receiptMetadataChanged {
            do {
                if let reconciliationSave { try reconciliationSave() }
                else { try context.save() }
            } catch {
                // Reconciliation is best effort, but unsaved in-memory
                // observations must not be returned as durable evidence or
                // remain staged for a later unrelated save. The computation
                // actor will retry on its next pass.
                context.rollback()
                index?.reload()
                return (0, [], [], false)
            }
        }
        if previousRulesVersion < PriceReadabilityRules.currentVersion {
            defaults.set(PriceReadabilityRules.currentVersion, forKey: PriceReadabilityRules.defaultsKey)
        }
        return (written, allRecords, observations, true)
    }

    @discardableResult
    private func recordSyncedQuoteReceipt(on observation: PriceObservation, from record: PriceRecord,
                                         learnedAt: Date, isLocalCheck: Bool = false) -> Bool {
        guard let evidence = record.exactGradedQuoteEvidence,
              evidence.checkedAt <= learnedAt, observation.receivedAt <= learnedAt,
              evidence.marketPriceMissing != true,
              evidence.lifecycle.status == "current", let deadline = evidence.lifecycle.priceExpiresAt,
              deadline > learnedAt,
              observation.matchesStoredExactQuoteValue(evidence, record: record) else { return false }
        if observation.isReceiptOfSyncedQuote(evidence, record: record) { return false }
        if let prior = observation.validatedSyncedGradedQuoteReceipt {
            if isLocalCheck {
                guard evidence.checkedAt > prior.evidence.checkedAt, learnedAt >= prior.learnedAt else { return false }
            } else if !isNewerSyncedQuote(record, than: observation, learnedAt: learnedAt) { return false }
        }
        observation.syncedGradedQuoteReceipt = .init(evidence: evidence, learnedAt: learnedAt,
            sourceUpdatedAt: record.sourceUpdatedAt, observation: observation)
        return true
    }

    /// A saved exact receipt supplies the remote check watermark that ordinary
    /// local observations deliberately lack. Compare matching remote clocks;
    /// never compare this newer remote check with the older local receipt.
    private func isNewerSyncedQuote(_ record: PriceRecord, than observation: PriceObservation,
                                   learnedAt: Date) -> Bool {
        guard !record.isInvalidated,
              let prior = observation.validatedSyncedGradedQuoteReceipt ?? observation.validatedWithdrawnGradedQuoteReceipt,
              prior.learnedAt <= learnedAt,
              let evidence = record.exactGradedQuoteEvidence,
              evidence.variantID == prior.evidence.variantID,
              evidence.checkedAt > prior.evidence.checkedAt, evidence.checkedAt <= learnedAt,
              record.key == observation.instrumentKey, record.source == .justTCG,
              record.marketVariantID == evidence.variantID,
              record.sourceVariantID == observation.sourceVariantID,
              record.currencyCode == observation.currencyCode,
              PortfolioPriceEligibility.eligibleUnitPrice(amount: record.unitMarketPriceUSD,
                  currencyCode: record.currencyCode) != nil else { return false }
        if let known = prior.sourceUpdatedAt,
           record.sourceUpdatedAt.map({ $0 >= known }) != true { return false }
        if let known = prior.evidence.sourceUpdatedAt,
           evidence.sourceUpdatedAt.map({ $0 >= known }) != true { return false }
        if let incoming = evidence.lifecycle.lastSaleAt, let known = prior.evidence.lifecycle.lastSaleAt,
           incoming < known { return false }
        return true
    }

    /// Identifies values whose readability changed in the stamped release.
    /// Treatment-qualified records are exact provider identities. The alias
    /// pass covers the separate `priceLookupKeys` change: a treatment row may
    /// now read a real value already stored under its treatment-free identity.
    private func readRuleTransitionKeys(recordsByKey: [String: PriceRecord]) -> Set<String> {
        var keys = Set(
            recordsByKey.keys.filter { key in
                !MagicTreatmentKeyCodec.priceTreatmentIDs(from: key).isEmpty
            }
        )

        guard let cards = try? context.fetch(FetchDescriptor<CollectedCard>()) else {
            return keys
        }
        for card in cards where card.priceLookupKeys.count > 1 {
            let canonicalHasValue = card.priceLookupKeys.first
                .flatMap { recordsByKey[$0] }
                .flatMap { usableAmount(for: $0) } != nil
            guard !canonicalHasValue else { continue }
            for key in card.legacyPriceKeys {
                if let record = recordsByKey[key], usableAmount(for: record) != nil {
                    keys.insert(key)
                }
            }
        }
        return keys
    }

    private func candidate(
        for record: PriceRecord,
        receivedAt: Date
    ) -> PriceObservationRules.Candidate? {
        guard let money = PortfolioPriceEligibility.eligibleUnitPrice(
            amount: record.effectiveUnitMarketPriceUSD,
            currencyCode: record.currencyCode
        ) else { return nil }
        let source = record.source
        return PriceObservationRules.Candidate(
            value: PriceObservationValue(
                amount: money,
                currencyCode: record.currencyCode,
                sourceRaw: source?.rawValue ?? "",
                sourceVariantID: record.sourceVariantID,
                marketVariantID: record.marketVariantID
            ),
            source: source,
            sourceUpdatedAt: record.sourceUpdatedAt,
            receivedAt: receivedAt
        )
    }

    private func usableAmount(for record: PriceRecord) -> Money? {
        PortfolioPriceEligibility.eligibleUnitPrice(
            amount: record.effectiveUnitMarketPriceUSD,
            currencyCode: record.currencyCode
        )
    }

    // MARK: -

    /// A delayed CloudKit row can expose an older remote record after this
    /// device has already learned a newer one. Source-stamped providers can be
    /// compared by their market clock; unstamped providers use the remote
    /// fetch/check watermark conservatively. A local invalidation is exempt so
    /// a genuinely newly learned recovery can restore a value.
    private func isOutOfOrder(record: PriceRecord, comparedTo previous: PriceObservation) -> Bool {
        guard previous.kind != .explicitInvalidation else { return false }
        if let receipt = previous.validatedSyncedGradedQuoteReceipt ?? previous.validatedWithdrawnGradedQuoteReceipt,
           record.source == previous.source, record.marketVariantID == receipt.evidence.variantID,
           let evidence = record.exactGradedQuoteEvidence, evidence.variantID == receipt.evidence.variantID {
            if evidence.checkedAt < receipt.evidence.checkedAt { return true }
            if evidence.checkedAt == receipt.evidence.checkedAt,
               (evidence != receipt.evidence || record.sourceUpdatedAt != receipt.sourceUpdatedAt) { return true }
        }
        let remoteKnowledge = [
            record.fetchedAt,
            record.lastSuccessfulCheckAt,
            record.lastCheckedAt
        ]
        .compactMap { $0 }
        .max() ?? .distantPast

        if let sourceUpdatedAt = record.sourceUpdatedAt,
           record.source?.publishesSourceTimestamp == true,
           previous.isSourceStamped {
            // Once both sides carry the provider's market clock, a delayed
            // response is still newer when its source timestamp is newer. The
            // local receipt watermark is only the fallback for providers that
            // cannot make that claim; comparing it here would discard a real
            // market update merely because it arrived after another device's
            // observation was learned locally. Equality is accepted on
            // purpose: a provider may reuse a coarse timestamp for a changed
            // value, and PriceObservationRules.decide must resolve the
            // unchanged-versus-append policy after this ordering gate.
            return sourceUpdatedAt < previous.effectiveAt
        }
        return remoteKnowledge <= previous.receivedAt
    }

    private func previous(forKey key: String) -> PriceObservationRules.Previous? {
        guard let newest = newestObservation(instrumentKey: key) else { return nil }
        return PriceObservationRules.Previous(
            value: newest.value,
            effectiveAt: newest.effectiveAt,
            receivedAt: newest.receivedAt,
            isSourceStamped: newest.isSourceStamped,
            kind: newest.kind
        )
    }

    private func append(
        candidate: PriceObservationRules.Candidate,
        kind: PriceObservationKind,
        instrumentKey: String
    ) {
        let observation = PriceObservation(
            instrumentKey: instrumentKey,
            kind: kind,
            amount: candidate.value.amount,
            currencyCode: candidate.value.currencyCode,
            source: candidate.source,
            sourceVariantID: candidate.value.sourceVariantID,
            marketVariantID: candidate.value.marketVariantID,
            effectiveAt: candidate.effectiveAt,
            receivedAt: candidate.receivedAt,
            isSourceStamped: candidate.isSourceStamped,
            priceExpiresAt: candidate.priceExpiresAt
        )
        context.insert(observation)
        index?.insert(observation)
    }
}
