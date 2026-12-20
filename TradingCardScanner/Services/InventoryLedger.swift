import Foundation
import SwiftData

/// A stable diagnosis for a ledger that does not add up.
///
/// Deliberately shaped like `PricingDiagnosticReason`: the raw value is
/// support-friendly, so a screenshot and an export describe the same state.
/// None of these are ever repaired silently. A ledger that quietly fixes itself
/// is a ledger whose totals cannot be defended, which is the one thing this
/// whole feature exists to avoid.
enum LedgerIntegrityReason: String, Equatable, Sendable {
    case conflictingPayloadForIdempotencyKey = "conflicting_payload_for_idempotency_key"
    case quantityMismatch = "ledger_quantity_mismatch"
    case orphanedCorrectionLeg = "orphaned_correction_leg"
    case duplicatePositionPricingConflict = "duplicate_position_pricing_conflict"
    case unreadableStore = "unreadable_store"
    case moneyArithmeticOverflow = "money_arithmetic_overflow"
    case unattributedValueChange = "unattributed_value_change"

    var title: String {
        switch self {
        case .conflictingPayloadForIdempotencyKey: return "Conflicting ledger rows"
        case .quantityMismatch: return "Ledger and collection disagree"
        case .orphanedCorrectionLeg: return "Incomplete correction"
        case .duplicatePositionPricingConflict: return "Duplicate rows disagree"
        case .unreadableStore: return "Stored data unavailable"
        case .moneyArithmeticOverflow: return "Value exceeds safe range"
        case .unattributedValueChange: return "Unexplained portfolio change"
        }
    }

    var detail: String {
        switch self {
        case .conflictingPayloadForIdempotencyKey:
            return "Two ledger rows share one identity but describe different changes. Neither was discarded; the portfolio total may be affected until this is resolved."
        case .quantityMismatch:
            return "The quantity derived from the ledger does not match the collection. The ledger is missing an event, or an event was written that the collection never applied."
        case .orphanedCorrectionLeg:
            return "A correction recorded only one of its two halves. The two legs must be present together or the ledger does not balance."
        case .duplicatePositionPricingConflict:
            return "More than one stored row claims this position, and they are priced through different instruments. Which one is right decides the position's value, so neither was chosen."
        case .unreadableStore:
            return "The app could not read one of its stored data sets. The current portfolio is not authoritative until the data can be read again."
        case .moneyArithmeticOverflow:
            return "A price multiplied by the stored quantity exceeded the safe accounting range. The affected total is withheld until the provider quote or collection quantity is corrected."
        case .unattributedValueChange:
            return "The portfolio value changed without a matching market, inventory, correction, or pricing-adjustment record. The current value remains visible while the missing pricing evidence is rebuilt."
        }
    }
}

struct LedgerIntegrityDefect: Identifiable, Equatable, Sendable {
    var id = UUID()
    var reason: LedgerIntegrityReason
    var collectionKey: String
    /// Short, concrete, and safe to put on screen — "ledger 3, collection 2".
    var detail: String
    var detectedAt: Date = .now
    /// Activity/ledger projection disagreements are diagnostic-only. The
    /// quantity repair action can correct the collection against the ledger,
    /// but it cannot safely reconstruct a missing or altered history row.
    var canRepairQuantity: Bool = true
    /// Value-attribution defects carry the residual and the period they cover
    /// as data, so support and tests never need to parse display text.
    var amount: Money?
    var periodStart: Date?
    var periodEnd: Date?
}

/// Reads and appends the ownership ledger.
///
/// Every mutation of the collection writes its event here, in the same
/// transaction as the mutation itself. That is deliberately not a new
/// synchronous chokepoint — nothing queues, nothing coordinates; each existing
/// write simply also states what it did.
struct InventoryLedger {
    let context: ModelContext

    enum WriteOutcome: Equatable {
        /// A new row.
        case appended(InventoryEvent)
        /// This exact leg was already recorded. A retry, not a second event.
        case duplicate(InventoryEvent)
        /// The same leg identity, describing something different. Surfaced,
        /// never resolved by arbitrarily picking one.
        case conflict(LedgerIntegrityDefect)
        /// The ledger could not be read far enough to decide whether this
        /// operation already exists. Nothing is inserted in this case.
        case unreadableStore(LedgerIntegrityDefect)

        var event: InventoryEvent? {
            switch self {
            case let .appended(event), let .duplicate(event): return event
            case .conflict, .unreadableStore: return nil
            }
        }
    }

    // MARK: - Reading

    /// What the ledger can currently be read to say, and whether that reading
    /// is safe to publish accounting from.
    ///
    /// Retries of one leg collapse harmlessly — that is what the idempotency
    /// key is for. But two rows sharing a leg identity while describing
    /// *different* changes cannot both be true, and choosing between them by
    /// UUID order decides someone's portfolio history by an implementation
    /// detail. The contract is that a conflict is surfaced and never resolved
    /// arbitrarily, so neither row is counted and the whole reading stops being
    /// authoritative.
    struct LedgerReadResult {
        var events: [InventoryEvent]
        var defects: [LedgerIntegrityDefect]

        /// False when something in the ledger makes derived history untrustworthy.
        /// The current collection value is still real — the cards are still
        /// owned — but no close may be published or revised from this reading.
        var isAuthoritative: Bool { defects.isEmpty }
    }

    /// Convenience for callers that only need the rows and do not publish
    /// accounting from them.
    func allEvents() -> [InventoryEvent] { read().events }

    func allEventsThrowing() throws -> [InventoryEvent] {
        try context.fetch(FetchDescriptor<InventoryEvent>())
    }

    /// Strict event lookup for transactional operations. The presentation
    /// reader intentionally tolerates an unreadable store; undo cannot, since
    /// treating a missing operation as an empty operation would create a
    /// collection change with no ledger inverse.
    func events(forOperationID operationID: UUID) throws -> [InventoryEvent] {
        let descriptor = FetchDescriptor<InventoryEvent>(
            predicate: #Predicate { $0.operationID == operationID }
        )
        return try context.fetch(descriptor)
    }

    /// Whether an event has already been inverted. A fresh inverse operation ID
    /// is deliberately used for every undo, so idempotency alone cannot detect
    /// a stale second tap.
    func reversalEvents(forEventID eventID: UUID) throws -> [InventoryEvent] {
        let descriptor = FetchDescriptor<InventoryEvent>(
            predicate: #Predicate { $0.reversesEventID == eventID }
        )
        return try context.fetch(descriptor)
    }

    func read() -> LedgerReadResult {
        let descriptor = FetchDescriptor<InventoryEvent>(
            sortBy: [SortDescriptor(\.occurredAt, order: .forward)]
        )
        let rows: [InventoryEvent]
        do {
            rows = try context.fetch(descriptor)
        } catch {
            return LedgerReadResult(
                events: [],
                defects: [
                    LedgerIntegrityDefect(
                        reason: .unreadableStore,
                        collectionKey: "store:InventoryEvent",
                        detail: "Inventory events could not be read: \(error)",
                        canRepairQuantity: false
                    )
                ]
            )
        }
        var canonical: [InventoryEvent] = []
        var defects: [LedgerIntegrityDefect] = []

        for (_, duplicates) in Dictionary(grouping: rows, by: {
            $0.idempotencyKey.isEmpty ? "legacy:\($0.eventID.uuidString)" : $0.idempotencyKey
        }) {
            let ordered = duplicates.sorted { $0.eventID.uuidString < $1.eventID.uuidString }
            guard let stable = ordered.first else { continue }

            let equivalent = ordered.filter { stable.isLogicallyEquivalent(to: $0) }

            // A genuine conflict. Counting `stable` and reporting the rest
            // would still be picking a story: the total would silently reflect
            // whichever row sorted first. Drop the whole group and say so.
            guard equivalent.count == ordered.count else {
                defects.append(
                    LedgerIntegrityDefect(
                        reason: .conflictingPayloadForIdempotencyKey,
                        collectionKey: stable.collectionKey,
                        detail: "\(stable.idempotencyKey): \(ordered.count) rows share this leg identity and describe different changes; none was counted"
                    )
                )
                continue
            }

            // Equivalent retries collapse. Initial baselines from two offline
            // devices intentionally ignore their device-local timestamp when
            // deciding equivalence, so the canonical row must still take the
            // earliest such time — choosing by row id could otherwise move an
            // already-published close forward by a day after sync.
            let chosen: InventoryEvent
            if stable.kind == .initialBalance {
                chosen = equivalent.min {
                    if $0.occurredAt != $1.occurredAt { return $0.occurredAt < $1.occurredAt }
                    return $0.eventID.uuidString < $1.eventID.uuidString
                } ?? stable
            } else {
                chosen = stable
            }
            canonical.append(chosen)
        }

        // Corrections are deliberately two rows with one operation id. CloudKit
        // can deliver those rows independently, so never replay a partial
        // operation as if it were a valid quantity change.
        for (operationID, operationEvents) in Dictionary(grouping: canonical, by: \.operationID)
        where operationEvents.contains(where: { $0.kind == .correction }) {
            let corrections = operationEvents.filter { $0.kind == .correction }
            let fromCount = corrections.filter { $0.leg == .from }.count
            let toCount = corrections.filter { $0.leg == .to }.count
            guard operationEvents.count == 2,
                  corrections.count == 2,
                  fromCount == 1,
                  toCount == 1 else {
                let key = operationEvents.first?.collectionKey ?? "store:correction"
                defects.append(
                    LedgerIntegrityDefect(
                        reason: .orphanedCorrectionLeg,
                        collectionKey: key,
                        detail: "Correction operation \(operationID.uuidString) does not contain exactly one from leg and one to leg.",
                        canRepairQuantity: false
                    )
                )
                canonical.removeAll { $0.operationID == operationID }
                continue
            }
        }

        return LedgerReadResult(
            events: canonical.sorted {
                if $0.occurredAt != $1.occurredAt { return $0.occurredAt < $1.occurredAt }
                return $0.eventID.uuidString < $1.eventID.uuidString
            },
            defects: defects
        )
    }

    func events(collectionKey: String) throws -> [InventoryEvent] {
        let descriptor = FetchDescriptor<InventoryEvent>(
            predicate: #Predicate { $0.collectionKey == collectionKey }
        )
        return try context.fetch(descriptor)
    }

    /// Strict because this check controls whether portfolio bootstrap is
    /// allowed to create a baseline. Treating an unreadable ledger as empty
    /// would let the next launch establish a false epoch and make the
    /// resulting history impossible to defend.
    func hasAnyEvent() throws -> Bool {
        var descriptor = FetchDescriptor<InventoryEvent>()
        descriptor.fetchLimit = 1
        return (try context.fetch(descriptor).first) != nil
    }

    /// Quantity per position derived purely from the ledger.
    nonisolated static func quantities(from events: [InventoryEvent]) -> [String: Int] {
        var quantities: [String: Int] = [:]
        for event in events {
            let current = quantities[event.collectionKey, default: 0]
            quantities[event.collectionKey] = CollectionQuantityLimits.saturatingAdd(
                current,
                event.deltaQuantity
            )
        }
        // A negative net is an invalid ownership projection, not an owned
        // quantity. Keep it out of the public quantity map so a malformed or
        // partially repaired ledger cannot manufacture negative inventory.
        return quantities.filter { $0.value > 0 }
    }

    // MARK: - Valuation

    /// The price key this position is valued through. An explicit invalidation
    /// is authoritative even when a legacy alias still has a usable amount;
    /// otherwise the ledger can attribute the position to the value the
    /// invalidation withdrew.
    func priceStorageKey(for card: CollectedCard) -> String {
        let keys = card.priceLookupKeys
        let prices = PriceStore(context: context)
        let observations = PriceObservationLog(context: context)
        for key in keys {
            let isExplicitlyInvalidated =
                prices.record(forKey: key)?.isInvalidated == true
                || observations.newestObservation(instrumentKey: key)?.kind.withdrawsValue == true
            if isExplicitlyInvalidated || usableValue(forPriceKey: key) != nil {
                return key
            }
        }
        return keys.first ?? card.priceKey
    }

    /// The price evidence in force right now for one instrument.
    ///
    /// Resolves the append-only observation against the mutable current record.
    /// An observation remains authoritative until a record with newer source
    /// chronology (or a newer conservative receipt watermark) supersedes it.
    /// That matters for transitions the observation log intentionally does not
    /// append, such as USD -> EUR. An explicit invalidation is the one
    /// observation that always blocks the record fallback.
    func valuation(forPriceKey key: String) -> InventoryValuation {
        Self.resolveValuation(
            observation: PriceObservationLog(context: context)
                .newestObservation(instrumentKey: key),
            record: PriceStore(context: context).record(forKey: key)
        )
    }

    /// Resolves one instrument's current evidence for both scalar reads and
    /// bulk reads.
    ///
    /// An explicit invalidation is the only observation that unconditionally
    /// blocks the mutable record: it deliberately withdraws a value. A newer
    /// current record can also supersede an older observation, including when
    /// that record becomes ineligible for a USD total. Keeping the precedence
    /// here prevents scalar and bulk paths from making different choices about
    /// the same evidence.
    static func resolveValuation(
        observation: PriceObservation?,
        record: PriceRecord?,
        at date: Date = .now,
        appliesCurrentReviewRules: Bool = true
    ) -> InventoryValuation {
        if appliesCurrentReviewRules, [record?.key, observation?.instrumentKey].compactMap({ $0 })
            .contains(where: PokemonReviewedPhysicalObjects.requiresReview(priceKey:)) {
            return .unpriced
        }
        if let record, record.priceQuoteIsExpired(at: date) {
            guard let observation, !observation.kind.withdrawsValue, !observation.isExpired(at: date),
                  observation.receivedAt > (record.fetchedAt ?? .distantPast),
                  let amount = observation.effectiveUSDAmount else { return .unpriced }
            return InventoryValuation(
                unitPrice: amount,
                source: observation.source,
                effectiveAt: observation.effectiveAt,
                receivedAt: observation.receivedAt,
                observationID: observation.id
            )
        }
        if let record, record.exactGradedQuoteIsWithdrawn(at: date) {
            // A lifecycle describes the exact quote known at checkedAt. A
            // later validated price observation may arrive before its mutable
            // record; the older lifecycle cannot withdraw that newer evidence.
            guard let evidence = record.exactGradedQuoteEvidence,
                  let observation,
                  matchesExactGradedObservation(observation, variantID: evidence.variantID, recordKey: record.key),
                  let amount = observation.effectiveUSDAmount else { return .unpriced }
            // Observation.effectiveAt is a provider price-update clock, not
            // the separate last_sale_at lifecycle field.
            let knownUpdate = [evidence.sourceUpdatedAt,
                record.source == .justTCG ? record.sourceUpdatedAt : nil].compactMap { $0 }.max()
            if observation.syncedGradedQuoteEvidenceJSON != nil {
                // A local receipt is not a new remote check. Even without a
                // provider price clock, its saved check must actually follow
                // the withdrawn quote. Corrupt/unsupported receipts establish
                // neither a recovery nor an earlier expiry interval.
                guard let receipt = observation.validatedSyncedGradedQuoteReceipt,
                      receipt.learnedAt <= date,
                      receipt.evidence.checkedAt > evidence.checkedAt,
                      record.invalidatedAt.map({ receipt.learnedAt > $0 }) ?? true,
                      !receipt.evidence.withdrawsCurrentQuote(at: date) else { return .unpriced }
                if let knownUpdate, receipt.sourceUpdatedAt.map({ $0 >= knownUpdate }) != true { return .unpriced }
                if let incomingSale = receipt.evidence.lifecycle.lastSaleAt,
                   let knownSale = evidence.lifecycle.lastSaleAt, incomingSale < knownSale { return .unpriced }
            } else {
                guard observation.receivedAt > evidence.checkedAt, observation.receivedAt <= date,
                      record.invalidatedAt.map({ observation.receivedAt > $0 }) ?? true else { return .unpriced }
                if observation.isSourceStamped, let knownUpdate, observation.effectiveAt <= knownUpdate {
                    return .unpriced
                }
            }
            return InventoryValuation(unitPrice: amount, source: observation.source,
                effectiveAt: observation.effectiveAt, receivedAt: observation.receivedAt,
                observationID: observation.id)
        }
        if let observation {
            // An invalidation is authoritative. Falling through to the mutable
            // PriceRecord would resurrect exactly the price the log withdrew.
            if observation.kind.withdrawsValue { return .unpriced }
            // CloudKit can deliver the observation and its mutable record in
            // separate transactions. A valid observation newer than the
            // record's watermark is therefore allowed to become authoritative;
            // only evidence at or before the withdrawal remains blocked.
            if let invalidatedAt = record?.invalidatedAt,
               observation.receivedAt <= invalidatedAt {
                return .unpriced
            }
            // PriceRecord is the mutable current-state projection while the
            // observation is the append-only local knowledge history. A
            // record can legitimately be newer than the latest local
            // observation (including a USD -> EUR transition before local
            // reconciliation appends it). Let its current
            // state win when the same source chronology says it supersedes
            // the observation; otherwise an old USD observation would keep a
            // newly ineligible record in the portfolio total.
            if let record,
               !record.isInvalidated,
               Self.recordSupersedes(record, observation: observation) {
                return Self.valuation(for: record, at: date) ?? .unpriced
            }
            if let amount = observation.effectiveUSDAmount {
                if observation.isExpired(at: date) { return .unpriced }
                return InventoryValuation(
                    unitPrice: amount,
                    source: observation.source,
                    effectiveAt: observation.effectiveAt,
                    receivedAt: observation.receivedAt,
                    observationID: observation.id
                )
            }
        }

        // With no newer usable observation, the synced watermark still blocks
        // the legacy record from resurrecting a withdrawn amount.
        if record?.isInvalidated == true { return .unpriced }

        guard let record,
              let valuation = Self.valuation(for: record, at: date) else {
            // Non-USD is unpriced *for portfolio purposes* on purpose: there is
            // no live exchange rate here, and the collection total already
            // excludes those copies and says so.
            return .unpriced
        }
        return valuation
    }

    static func matchesExactGradedObservation(_ observation: PriceObservation,
                                             variantID: String, recordKey: String) -> Bool {
        !observation.kind.withdrawsValue
            && observation.instrumentKey == recordKey
            && observation.source == .justTCG
            && observation.marketVariantID == variantID
            && (observation.sourceVariantID.map { $0 == variantID } ?? true)
            && observation.effectiveUSDAmount != nil
    }

    private static func valuation(for record: PriceRecord, at date: Date) -> InventoryValuation? {
        guard let money = PortfolioPriceEligibility.eligibleUnitPrice(
            amount: record.effectiveUnitMarketPriceUSD(at: date),
            currencyCode: record.currencyCode
        ) else { return nil }
        return InventoryValuation(
            unitPrice: money,
            source: record.source,
            effectiveAt: record.sourceUpdatedAt ?? record.fetchedAt,
            receivedAt: record.fetchedAt,
            observationID: nil
        )
    }

    /// Mirrors the observation log's ordering gate for the mutable current
    /// record. Source-stamped values compare provider clocks, including equal
    /// clocks; unstamped values use the conservative local knowledge watermark.
    private static func recordSupersedes(
        _ record: PriceRecord,
        observation: PriceObservation
    ) -> Bool {
        guard let sourceUpdatedAt = record.sourceUpdatedAt,
              record.source?.publishesSourceTimestamp == true,
              observation.isSourceStamped else {
            let remoteKnowledge = [
                record.fetchedAt,
                record.lastSuccessfulCheckAt,
                record.lastCheckedAt
            ]
            .compactMap { $0 }
            .max() ?? .distantPast
            return remoteKnowledge > observation.receivedAt
        }
        return sourceUpdatedAt >= observation.effectiveAt
    }

    private func usableValue(forPriceKey key: String) -> Money? {
        valuation(forPriceKey: key).unitPrice
    }

    // MARK: - Writing

    /// Appends one leg.
    ///
    /// Idempotent per leg, not per operation: retrying a correction must
    /// re-create whichever of its two halves is missing without dropping the
    /// other.
    @discardableResult
    func record(
        _ card: CollectedCard,
        kind: InventoryEventKind,
        source: CollectionActivitySource,
        deltaQuantity: Int,
        operationID: UUID = UUID(),
        leg: InventoryCorrectionLeg? = nil,
        occurredAt: Date = .now,
        acquiredAt: Date? = nil,
        reversesEventID: UUID? = nil
    ) -> WriteOutcome {
        let key = priceStorageKey(for: card)
        return record(
            collectionKey: card.collectionKey,
            priceStorageKey: key,
            valuation: valuation(forPriceKey: key),
            kind: kind,
            source: source,
            deltaQuantity: deltaQuantity,
            operationID: operationID,
            leg: leg,
            occurredAt: occurredAt,
            acquiredAt: acquiredAt,
            reversesEventID: reversesEventID
        )
    }

    /// The form used where the position no longer has a `CollectedCard` — a row
    /// that was just deleted, or one being corrected away from.
    @discardableResult
    func record(
        collectionKey: String,
        priceStorageKey: String,
        valuation: InventoryValuation,
        kind: InventoryEventKind,
        source: CollectionActivitySource,
        deltaQuantity: Int,
        operationID: UUID = UUID(),
        leg: InventoryCorrectionLeg? = nil,
        occurredAt: Date = .now,
        acquiredAt: Date? = nil,
        reversesEventID: UUID? = nil
    ) -> WriteOutcome {
        let idempotencyKey = InventoryEvent.idempotencyKey(operationID: operationID, leg: leg)
        let candidate = InventoryEventPayload(
            kindRaw: kind.rawValue,
            sourceRaw: source.rawValue,
            collectionKey: collectionKey,
            priceStorageKey: priceStorageKey,
            deltaQuantity: deltaQuantity,
            occurredAt: occurredAt,
            unitPriceUSDTenThousandths: valuation.unitPrice?.tenThousandths,
            reversesEventID: reversesEventID
        )

        let existing: [InventoryEvent]
        do {
            existing = try context.fetch(
                FetchDescriptor<InventoryEvent>(
                    predicate: #Predicate { $0.idempotencyKey == idempotencyKey }
                )
            )
        } catch {
            return .unreadableStore(
                LedgerIntegrityDefect(
                    reason: .unreadableStore,
                    collectionKey: collectionKey,
                    detail: "Inventory event idempotency lookup failed: \(error)",
                    canRepairQuantity: false
                )
            )
        }

        if !existing.isEmpty {
            let ordered = existing.sorted { $0.eventID.uuidString < $1.eventID.uuidString }
            let equivalent: (InventoryEvent) -> Bool = { event in
                kind == .initialBalance && event.kind == .initialBalance
                    ? event.collectionKey == collectionKey
                        && event.priceStorageKey == priceStorageKey
                        && event.deltaQuantity == deltaQuantity
                    : event.payload == candidate
            }
            guard ordered.allSatisfy(equivalent) else {
                let first = ordered[0]
                let defect = LedgerIntegrityDefect(
                    reason: .conflictingPayloadForIdempotencyKey,
                    collectionKey: collectionKey,
                    detail: "\(idempotencyKey): stored rows disagree (first recorded \(first.deltaQuantity) of \(first.collectionKey)), attempted \(deltaQuantity) of \(collectionKey)"
                )
                // Returned rather than published from here: the write path is
                // no longer main-actor isolated, and the next recomputation's
                // ledger read finds the same conflict anyway.
                return .conflict(defect)
            }
            let chosen = kind == .initialBalance
                ? ordered.min {
                    if $0.occurredAt != $1.occurredAt {
                        return $0.occurredAt < $1.occurredAt
                    }
                    return $0.eventID.uuidString < $1.eventID.uuidString
                } ?? ordered[0]
                : ordered[0]
            return .duplicate(chosen)
        }

        let event = InventoryEvent(
            operationID: operationID,
            leg: leg,
            kind: kind,
            source: source,
            collectionKey: collectionKey,
            priceStorageKey: priceStorageKey,
            deltaQuantity: deltaQuantity,
            occurredAt: occurredAt,
            valuation: valuation,
            acquiredAt: acquiredAt,
            reversesEventID: reversesEventID
        )
        context.insert(event)
        return .appended(event)
    }

    /// Both halves of a correction, sharing one `operationID` and written
    /// together. A correction is a copy moving between identities, so later
    /// price movement follows the new identity automatically.
    @discardableResult
    func recordCorrection(
        fromCollectionKey: String,
        fromPriceStorageKey: String,
        toCard: CollectedCard,
        source: CollectionActivitySource = .correction,
        quantity: Int = 1,
        occurredAt: Date = .now,
        operationID: UUID = UUID()
    ) -> (from: WriteOutcome, to: WriteOutcome) {
        let toKey = priceStorageKey(for: toCard)
        let from = record(
            collectionKey: fromCollectionKey,
            priceStorageKey: fromPriceStorageKey,
            valuation: valuation(forPriceKey: fromPriceStorageKey),
            kind: .correction,
            source: source,
            deltaQuantity: -quantity,
            operationID: operationID,
            leg: .from,
            occurredAt: occurredAt
        )
        let to = record(
            collectionKey: toCard.collectionKey,
            priceStorageKey: toKey,
            valuation: valuation(forPriceKey: toKey),
            kind: .correction,
            source: source,
            deltaQuantity: quantity,
            operationID: operationID,
            leg: .to,
            occurredAt: occurredAt
        )
        return (from, to)
    }

    /// Takes an event back by writing its inverse.
    ///
    /// Same kind, negated quantity — so undoing an acquisition retracts it from
    /// "Added" rather than reporting it as a sale. Valued at the price in force
    /// *now*, like every other flow: valuing it at the original price would
    /// leave behind exactly the market movement that accrued while the copy was
    /// held, as an unexplained residual.
    @discardableResult
    func reverse(
        _ event: InventoryEvent,
        source: CollectionActivitySource? = nil,
        occurredAt: Date = .now,
        operationID: UUID = UUID()
    ) -> WriteOutcome {
        record(
            collectionKey: event.collectionKey,
            priceStorageKey: event.priceStorageKey,
            valuation: valuation(forPriceKey: event.priceStorageKey),
            kind: event.kind,
            source: source ?? event.source,
            deltaQuantity: -event.deltaQuantity,
            operationID: operationID,
            leg: event.leg,
            occurredAt: occurredAt,
            reversesEventID: event.eventID
        )
    }

    /// Inverts every leg of an operation together, so a correction can never be
    /// half-undone.
    @discardableResult
    func reverseOperation(
        _ operationID: UUID,
        at date: Date = .now,
        inverseOperationID: UUID = UUID()
    ) throws -> [WriteOutcome] {
        let descriptor = FetchDescriptor<InventoryEvent>(
            predicate: #Predicate { $0.operationID == operationID }
        )
        let legs = try context.fetch(descriptor)
        // `read()` collapses equivalent CloudKit retries before replaying them.
        // Undo must apply the same rule: reversing every physical duplicate
        // would double the inverse quantity while still reporting success.
        var canonical: [InventoryEvent] = []
        for (_, duplicates) in Dictionary(grouping: legs, by: {
            $0.idempotencyKey.isEmpty ? "legacy:\($0.eventID.uuidString)" : $0.idempotencyKey
        }) {
            let ordered = duplicates.sorted { $0.eventID.uuidString < $1.eventID.uuidString }
            guard let stable = ordered.first else { continue }
            guard ordered.allSatisfy({ stable.isLogicallyEquivalent(to: $0) }) else {
                throw CollectionStoreError.ledgerConflict(
                    "\(stable.idempotencyKey): duplicate operation legs disagree"
                )
            }
            let chosen: InventoryEvent
            if stable.kind == .initialBalance {
                chosen = ordered.min {
                    if $0.occurredAt != $1.occurredAt { return $0.occurredAt < $1.occurredAt }
                    return $0.eventID.uuidString < $1.eventID.uuidString
                } ?? stable
            } else {
                chosen = stable
            }
            canonical.append(chosen)
        }
        return canonical.map {
            reverse($0, occurredAt: date, operationID: inverseOperationID)
        }
    }
}
