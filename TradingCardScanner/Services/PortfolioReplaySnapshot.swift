import Foundation
import OSLog
import SwiftData

/// The storage boundary for portfolio replay.
///
/// Everything SwiftData-shaped happens here, once, and comes out as `Sendable`
/// values. `PortfolioReplayEngine` never sees a `ModelContext`, a
/// `FetchDescriptor` or an actor — which is what makes a whole year of
/// accounting testable from literal arrays, and what will let the replay move
/// off the main actor without touching its logic.
///
/// The rule this type exists to enforce: **fetch once, in bulk**. The engine it
/// replaces asked SwiftData for a `PriceCheckDay` row per held instrument per
/// day, twice — 1,284 instruments over 180 days is over 460,000 fetch
/// opportunities before any arithmetic happens. Coverage is now one query and a
/// dictionary.
/// Current price evidence for every instrument, resolved once.
///
/// The same lesson as the coverage index, learned twice. Asking
/// `InventoryLedger.valuation(forPriceKey:)` per position is one fetch per
/// position against the whole observation log — fine when recording a single
/// event, ruinous when valuing a collection. Two thousand positions against a
/// year of observations took 52 seconds this way while the replay itself took
/// two.
struct InstrumentValuationIndex: Sendable {
    private let byInstrument: [String: InventoryValuation]
    private let recordKeySelection: PriceRecordKeySelection

    init(
        byInstrument: [String: InventoryValuation],
        recordKeySelection: PriceRecordKeySelection = .empty
    ) {
        self.byInstrument = byInstrument
        self.recordKeySelection = recordKeySelection
    }

    func valuation(for instrument: String) -> InventoryValuation {
        byInstrument[instrument] ?? .unpriced
    }

    /// The key a card is valued through. This deliberately follows the same
    /// record-backed selection as the collection grid and detail view. Once the
    /// instrument is selected, its valuation still comes from the observation-
    /// aware bulk evidence index.
    func priceStorageKey(for card: CollectedCard) -> String {
        recordKeySelection.priceStorageKey(for: card)
    }
}

enum PortfolioReplaySnapshotBuilder {

    struct Snapshot {
        var input: PortfolioReplayInput
        var valuations: InstrumentValuationIndex
        /// Instruments holding a real price in a currency the total has no rate
        /// to convert from. Excluded and counted separately, never converted.
        var otherCurrencyInstruments: Set<String>
        /// Straight from the ledger read plus the projection: whether anything
        /// derived from this snapshot may be published as history.
        var isAuthoritative: Bool
        var defects: [LedgerIntegrityDefect]
        var projection: LogicalCollectionProjection
        /// Device-local artwork is resolved with the rest of the computation so
        /// the dashboard never asks SwiftData for an override from `body`.
        var artworkFilenameByCollectionKey: [String: String]
    }

    /// The computation as it crosses back to the UI: fully `Sendable`, with no
    /// SwiftData model anywhere in it.
    struct Computation: Sendable {
        var valuation: PortfolioEngine.CurrentValuation
        var defects: [LedgerIntegrityDefect]
        var isAuthoritative: Bool
        var replay: PortfolioReplayResult
        var coverage: PortfolioCoverageIndex
        var holdings: [PortfolioHoldingSnapshot]
    }

    /// Everything expensive, in one place, off the main actor.
    static func compute(
        context: ModelContext,
        epoch: Date,
        through: Date,
        timeZone: TimeZone,
        existingRecords: [PriceRecord]? = nil,
        existingObservations: [PriceObservation]? = nil
    ) -> Computation {
        let snapshot = make(
            context: context,
            epoch: epoch,
            through: through,
            timeZone: timeZone,
            existingRecords: existingRecords,
            existingObservations: existingObservations
        )
        let valuation = PortfolioEngine.currentValuation(
            projection: snapshot.projection,
            valuations: snapshot.valuations,
            otherCurrencyInstruments: snapshot.otherCurrencyInstruments
        )
        let replay = PortfolioReplayEngine.replay(snapshot.input)
        var defects = snapshot.defects
            + PortfolioEngine.reconcile(
                projection: snapshot.projection,
                events: snapshot.input.events
            )
        if valuation.hasArithmeticOverflow || replay.hasArithmeticOverflow {
            defects.append(
                LedgerIntegrityDefect(
                    reason: .moneyArithmeticOverflow,
                    collectionKey: "portfolio",
                    detail: "At least one portfolio calculation exceeded Int64's safe money range.",
                    canRepairQuantity: false
                )
            )
        }
        return Computation(
            valuation: valuation,
            defects: defects,
            isAuthoritative: snapshot.isAuthoritative && defects.isEmpty,
            replay: replay,
            coverage: snapshot.input.coverage,
            holdings: holdingSnapshots(
                projection: snapshot.projection,
                valuations: snapshot.valuations,
                artworkFilenameByCollectionKey: snapshot.artworkFilenameByCollectionKey
            )
        )
    }

    private static func holdingSnapshots(
        projection: LogicalCollectionProjection,
        valuations: InstrumentValuationIndex,
        artworkFilenameByCollectionKey: [String: String]
    ) -> [PortfolioHoldingSnapshot] {
        let holdings: [PortfolioHoldingSnapshot] = projection.positions.compactMap { position -> PortfolioHoldingSnapshot? in
            guard position.quantity > 0 else { return nil }
            let card = position.representative
            let price = valuations.valuation(for: position.priceStorageKey).unitPrice
            let detailParts = [card.setName, card.variantLabel ?? card.itemKindLabel]
                .filter { !$0.isEmpty }
            let artworkURL = card.highImageURL
            let artworkFallbackURL = card.lowImageURL == artworkURL ? nil : card.lowImageURL
            return PortfolioHoldingSnapshot(
                collectionKey: position.collectionKey,
                name: card.name,
                detail: detailParts.joined(separator: " · "),
                userArtworkFilename: artworkFilenameByCollectionKey[card.collectionKey]
                    ?? card.userArtworkFilename,
                artworkURL: artworkURL,
                artworkFallbackURL: artworkFallbackURL,
                quantity: position.quantity,
                unitPrice: price,
                holdingValue: price?.multiplied(by: position.quantity),
                priceStorageKey: position.priceStorageKey,
                artworkGame: card.cardGame,
                artworkSetCode: card.setCode,
                artworkCollectorNumber: card.cardNumber,
                artworkProviderID: card.underlyingPrintingID,
                isSealed: card.itemKind == .sealedProduct
            )
        }

        // The dashboard's most-valuable-cards section only needs the first five.
        // Publish the expensive ordering with the snapshot so SwiftUI does not
        // sort the entire portfolio every time an unrelated state change redraws
        // the screen. Ranking is by one-card price, not the combined position
        // value, so duplicate copies never pollute the ordering.
        return PortfolioHoldingSnapshot.rankedByUnitPrice(holdings)
    }

    static func make(
        context: ModelContext,
        epoch: Date,
        through: Date,
        timeZone: TimeZone,
        existingRecords: [PriceRecord]? = nil,
        existingObservations: [PriceObservation]? = nil
    ) -> Snapshot {
        let ledger = InventoryLedger(context: context)
        let reading = ledger.read()
        var defects = reading.defects
        let cards: [CollectedCard]
        do {
            cards = try context.fetch(FetchDescriptor<CollectedCard>())
        } catch {
            cards = []
            defects.append(Self.unreadableDefect(for: "CollectedCard", error: error))
        }
        let activities: [CollectionActivity]
        do {
            activities = try context.fetch(FetchDescriptor<CollectionActivity>())
        } catch {
            activities = []
            defects.append(Self.unreadableDefect(for: "CollectionActivity", error: error))
        }

        let artworkFilenameByCollectionKey: [String: String]
        do {
            let overrides = try context.fetch(FetchDescriptor<LocalArtworkOverride>())
            artworkFilenameByCollectionKey = Dictionary(grouping: overrides, by: \.collectionKey)
                .compactMapValues { rows in
                    guard let row = rows.max(
                        by: {
                            if $0.updatedAt != $1.updatedAt {
                                return $0.updatedAt < $1.updatedAt
                            }
                            return $0.filename < $1.filename
                        }
                    ), !row.filename.isEmpty else { return nil }
                    return row.filename
                }
        } catch {
            // Artwork is presentation metadata. A failed local override read
            // must not make an otherwise valid portfolio computation unusable;
            // holding snapshots fall back to the legacy card field below.
            artworkFilenameByCollectionKey = [:]
        }

        // Records before observations. A price check can save between the two
        // reads: an observation newer than its record still explains the value,
        // while a record newer than its observation is an unexplained change.
        let records: [PriceRecord]
        if let existingRecords {
            records = existingRecords
        } else {
            do {
                records = try context.fetch(FetchDescriptor<PriceRecord>())
            } catch {
                records = []
                defects.append(Self.unreadableDefect(for: "PriceRecord", error: error))
            }
        }

        // One materialisation of each table, reused. Fetching the observation
        // log twice — once to replay and once to value the collection — doubled
        // the dominant cost of the whole recomputation.
        let rows: [PriceObservation]
        if let existingObservations {
            rows = existingObservations
        } else {
            do {
                rows = try context.fetch(
                    FetchDescriptor<PriceObservation>(
                        sortBy: [SortDescriptor(\.receivedAt, order: .forward)]
                    )
                )
            } catch {
                rows = []
                defects.append(Self.unreadableDefect(for: "PriceObservation", error: error))
            }
        }
        if rows.contains(where: { $0.kind == .unrecognized }) {
            defects.append(LedgerIntegrityDefect(reason: .unreadableStore,
                collectionKey: "price-observations", detail: "Stored price observation semantics are unsupported.",
                canRepairQuantity: false))
        }
        let valuations = valuationIndex(
            observations: rows,
            records: records,
            asOf: through,
            reviewCards: cards
        )
        let otherCurrencyInstruments = Set(
            recordsForValuation(
                records: records,
                observations: rows,
                asOf: through
            )
                .filter { record in
                    guard !record.isInvalidated,
                          let nativeAmount = record.unitMarketPriceUSD else {
                        return false
                    }
                    return !PortfolioPriceEligibility.participatesInPortfolioValue(
                        amount: nativeAmount,
                        currencyCode: record.currencyCode
                    )
                }
                .map(\.key)
        )
        let projection = LogicalCollection.project(cards: cards) {
            valuations.priceStorageKey(for: $0)
        }
        // A newer device can rekey treatment-qualified ledger rows before an
        // older device receives the matching collection-row migration. Treat
        // that canonical event key as an alias of the still-present legacy
        // position until the next write heals the physical row.
        let collectionKeyAliases = LogicalCollection.readThroughAliases(
            projection: projection,
            eventKeys: Set(reading.events.map(\.collectionKey))
        )
        let recordedAtByEventID = Dictionary(
            reading.events.map { ($0.eventID, $0.recordedAt) },
            uniquingKeysWith: { first, _ in first }
        )
        var events = rebaseDelayedInitialBalances(reading.events.map { event -> LedgerEntry in
            var entry = PortfolioEngine.entry(from: event)
            entry.collectionKey = collectionKeyAliases[entry.collectionKey] ?? entry.collectionKey
            return entry
        })
        let priceIdentityAliases = priceIdentityAliases(
            for: projection,
            rebasedEvents: events,
            recordedAtByEventID: recordedAtByEventID,
            through: through,
            timeZone: timeZone
        )
        let catalogPriceKeys = Set(projection.positions.compactMap { $0.representative.resolvedCatalogPriceKey })
        let recordsByKey = Dictionary(grouping: records, by: \.key)
            .compactMapValues(PriceStore.authoritativeRecord(in:))
        let firstObservedAt = rows.reduce(into: [String: Date]()) { first, row in
            first[row.instrumentKey] = min(first[row.instrumentKey] ?? row.receivedAt, row.receivedAt)
        }
        for index in events.indices {
            events[index].priceStorageKey = priceIdentityAliases[events[index].priceStorageKey]
                ?? events[index].priceStorageKey
        }
        let observations = rows.map { row -> ObservationEntry in
            var entry = PortfolioEngine.observationEntry(from: row)
            let selectedKey = priceIdentityAliases[entry.instrumentKey] ?? entry.instrumentKey
            // Once an owned record first supplies the selected price (or withdraws
            // it), later shared catalog quotes cannot supersede that record.
            // Earlier quotes still explain the acquisition and market history.
            if selectedKey != entry.instrumentKey, catalogPriceKeys.contains(entry.instrumentKey),
               let record = recordsByKey[selectedKey],
               let cutoff = [firstObservedAt[selectedKey], record.invalidatedAt ?? record.fetchedAt].compactMap { $0 }.min(),
               entry.receivedAt >= cutoff {
                return entry
            }
            entry.instrumentKey = selectedKey
            return entry
        }
        let activityDefects = CollectionActivity.integrityDefects(
            activities: activities,
            events: reading.events,
            collectionKeyAliases: collectionKeyAliases
        )

        let epochDay = PortfolioCalendar.day(containing: epoch, in: timeZone)
        let coverage: PortfolioCoverageIndex
        do {
            let newestClose = try newestPublishedClose(in: context)
            // Backdated events written after the newest close change days that close
            // already covered; recompute coverage from the earliest of them.
            let earliestEditedDay = newestClose.flatMap { close in
                reading.events.lazy.filter { $0.recordedAt > close.computedAt }
                    .map { PortfolioCalendar.day(containing: $0.occurredAt, in: timeZone) }.min()
            }
            coverage = try coverageIndexThrowing(
                context: context,
                from: epochDay,
                through: through,
                timeZone: timeZone,
                newestClose: newestClose,
                earliestEditedDay: earliestEditedDay
            )
        } catch {
            coverage = PortfolioCoverageIndex(checkedByDay: [:])
            defects.append(Self.unreadableDefect(for: "PriceCheckDay", error: error))
        }

        return Snapshot(
            input: PortfolioReplayInput(
                events: events,
                observations: observations,
                coverage: coverage,
                epoch: epoch,
                through: through,
                timeZoneIdentifier: timeZone.identifier
            ),
            valuations: valuations,
            otherCurrencyInstruments: otherCurrencyInstruments,
            isAuthoritative: reading.isAuthoritative
                && defects.isEmpty
                && projection.defects.isEmpty
                && activityDefects.isEmpty,
            defects: defects + projection.defects + activityDefects,
            projection: projection,
            artworkFilenameByCollectionKey: artworkFilenameByCollectionKey
        )
    }

    /// A CloudKit-backed collection can arrive before the ownership event that
    /// explains it. If the bounded sync wait expires, `PortfolioEpoch` writes
    /// an initial balance for the visible quantity. When the older ownership
    /// event arrives later, replay must treat that baseline as provisional for
    /// the portion already explained by the delayed event; otherwise the same
    /// holding is counted once by the baseline and once by the acquisition (or
    /// disposal).
    ///
    /// This stays in the value-only replay boundary instead of mutating the
    /// append-only ledger. Events dated after the baseline are genuine later
    /// activity and remain untouched. Arithmetic overflow leaves the input
    /// unchanged so the normal integrity diagnostics can report it.
    static func rebaseDelayedInitialBalances(_ events: [LedgerEntry]) -> [LedgerEntry] {
        var rebased = events
        var eventsByCollectionKey: [String: [LedgerEntry]] = [:]
        eventsByCollectionKey.reserveCapacity(events.count)
        for event in events {
            eventsByCollectionKey[event.collectionKey, default: []].append(event)
        }

        for index in rebased.indices {
            let baseline = rebased[index]
            guard baseline.kind == .initialBalance,
                  baseline.reversesEventID == nil else { continue }
            guard let collectionEvents = eventsByCollectionKey[baseline.collectionKey] else {
                continue
            }

            var delayedNet = 0
            for event in collectionEvents where
                !(event.kind == .initialBalance && event.reversesEventID == nil)
                && event.occurredAt <= baseline.occurredAt {
                let (sum, overflow) = delayedNet.addingReportingOverflow(event.deltaQuantity)
                guard !overflow else { return events }
                delayedNet = sum
            }

            let (adjustedDelta, overflow) = baseline.deltaQuantity.subtractingReportingOverflow(delayedNet)
            guard !overflow else { return events }
            rebased[index].deltaQuantity = adjustedDelta
        }

        return rebased
    }

    /// A position can retain a local or legacy price key while exact catalog
    /// quotes arrive under its resolved identity. Treatment migrations can also
    /// change the selected price key after ownership events were written.
    /// Replay must use the same logical instrument as the collection display
    /// or a valid current price appears as an unexplained portfolio change.
    ///
    /// The alias is only safe when every position that claims a price key
    /// resolves to the same current instrument. Two treatment-qualified rows
    /// sharing one legacy key are genuinely ambiguous and must remain visible
    /// to the existing integrity diagnostics rather than being guessed.
    private static func priceIdentityAliases(
        for projection: LogicalCollectionProjection,
        rebasedEvents: [LedgerEntry],
        recordedAtByEventID: [UUID: Date],
        through: Date,
        timeZone: TimeZone
    ) -> [String: String] {
        let conflictedPositions = Set(
            projection.defects
                .filter { $0.reason == .duplicatePositionPricingConflict }
                .map(\.collectionKey)
        )
        let heldPositionKeys = Set(projection.positions.map(\.collectionKey))
        var targetsByKey: [String: Set<String>] = [:]

        for position in projection.positions where !conflictedPositions.contains(position.collectionKey) {
            let target = position.priceStorageKey
            for key in position.representative.priceLookupKeys {
                targetsByKey[key, default: []].insert(target)
            }
        }

        // Preserve key-promotion aliases for fully disposed positions within
        // each contiguous ownership lifecycle. Grouping across separate acquire ->
        // dispose cycles would merge distinct instruments onto the latest cycle's
        // key and retroactively rewrite earlier published closes.
        let disposedEntries = rebasedEvents.filter {
            !heldPositionKeys.contains($0.collectionKey) && $0.occurredAt <= through
        }
        let entryByID = Dictionary(
            disposedEntries.map { ($0.eventID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var collapsed: Set<UUID> = []
        for reversal in disposedEntries {
            guard let originalID = reversal.reversesEventID,
                  let original = entryByID[originalID],
                  PortfolioCalendar.day(containing: original.occurredAt, in: timeZone)
                    == PortfolioCalendar.day(containing: reversal.occurredAt, in: timeZone)
            else { continue }
            collapsed.insert(originalID)
            collapsed.insert(reversal.eventID)
        }

        let disposedEntriesByPosition = Dictionary(
            grouping: disposedEntries.filter { !collapsed.contains($0.eventID) },
            by: \.collectionKey
        )
        let legRank: (InventoryCorrectionLeg?) -> Int = { leg in
            switch leg {
            case .none: return 0
            case .from: return 1
            case .to: return 2
            }
        }
        let comesBefore: ((Date, Date, String), (Date, Date, String)) -> Bool = { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            return lhs.2 < rhs.2
        }

        for positionEntries in disposedEntriesByPosition.values {
            let operationGroups = Dictionary(grouping: positionEntries, by: \.operationID)
            var operations: [(order: (Date, Date, String), legs: [LedgerEntry])] = []
            operations.reserveCapacity(operationGroups.count)
            for legs in operationGroups.values {
                let orderedLegs = legs.sorted { lhs, rhs in
                    if lhs.leg != rhs.leg {
                        return legRank(lhs.leg) < legRank(rhs.leg)
                    }
                    return lhs.eventID.uuidString < rhs.eventID.uuidString
                }
                guard let firstLeg = orderedLegs.first else { continue }
                let earliestRecordedAt = orderedLegs
                    .map { recordedAtByEventID[$0.eventID] ?? $0.recordedAt }
                    .min() ?? firstLeg.recordedAt
                operations.append((
                    order: (firstLeg.occurredAt, earliestRecordedAt, firstLeg.eventID.uuidString),
                    legs: orderedLegs
                ))
            }
            operations.sort { comesBefore($0.order, $1.order) }

            var runningQuantity = 0
            var currentKeys: Set<String> = []
            var latestKey: String?
            var latestOrder: (Date, Date, String)?
            var completedLifecycles: [(keys: Set<String>, target: String)] = []
            var isValid = true

            for operation in operations {
                var operationDelta = 0
                for leg in operation.legs {
                    let (sum, overflow) = operationDelta.addingReportingOverflow(leg.deltaQuantity)
                    guard !overflow else {
                        isValid = false
                        break
                    }
                    operationDelta = sum
                }
                guard isValid else { break }
                if operationDelta == 0 && runningQuantity == 0 {
                    continue
                }
                let (nextQuantity, overflow) = runningQuantity.addingReportingOverflow(operationDelta)
                guard !overflow, nextQuantity >= 0 else {
                    isValid = false
                    break
                }
                for leg in operation.legs {
                    currentKeys.insert(leg.priceStorageKey)
                    let legOrderKey = (
                        leg.occurredAt,
                        recordedAtByEventID[leg.eventID] ?? leg.recordedAt,
                        leg.eventID.uuidString
                    )
                    if latestOrder.map({ comesBefore($0, legOrderKey) }) ?? true {
                        latestOrder = legOrderKey
                        latestKey = leg.priceStorageKey
                    }
                }
                runningQuantity = nextQuantity
                if runningQuantity == 0, !currentKeys.isEmpty, let targetKey = latestKey {
                    completedLifecycles.append((keys: currentKeys, target: targetKey))
                    currentKeys.removeAll(keepingCapacity: true)
                    latestKey = nil
                    latestOrder = nil
                }
            }

            guard isValid, runningQuantity == 0 else { continue }
            for lifecycle in completedLifecycles {
                for key in lifecycle.keys {
                    targetsByKey[key, default: []].insert(lifecycle.target)
                }
            }
        }

        return targetsByKey.compactMapValues { targets in
            guard targets.count == 1 else { return nil }
            return targets.first
        }
    }

    private static func unreadableDefect(for table: String, error: Error) -> LedgerIntegrityDefect {
        LedgerIntegrityDefect(
            reason: .unreadableStore,
            collectionKey: "store:\(table)",
            detail: "\(table) rows could not be read: \(error)",
            canRepairQuantity: false
        )
    }

    /// Current value per instrument, from two bulk reads.
    ///
    /// The observation log and mutable records are resolved by one shared
    /// precedence rule. A newer current record can supersede an observation,
    /// including a transition to a non-USD or invalidated state; an explicit
    /// invalidation remains authoritative. The evidence-resolution rule lives
    /// in `InventoryLedger` and is shared with scalar reads; instrument key
    /// selection separately follows `PriceStore` so portfolio and grid agree.
    static func valuationIndex(
        observations: [PriceObservation],
        records: [PriceRecord],
        asOf: Date? = nil,
        reviewCards: [CollectedCard] = []
    ) -> InstrumentValuationIndex {
        let valuationDate = asOf ?? .now
        let observationsForValuation: [PriceObservation]
        if let asOf {
            observationsForValuation = observations.filter { $0.receivedAt <= asOf }
        } else {
            observationsForValuation = observations
        }
        let eligibleRecords = recordsForValuation(
            records: records,
            observations: observations,
            asOf: asOf
        )

        var newest: [String: PriceObservation] = [:]
        for observation in observationsForValuation {
            if let existing = newest[observation.instrumentKey],
               !isNewer(observation, than: existing) { continue }
            newest[observation.instrumentKey] = observation
        }

        var recordsByKey: [String: PriceRecord] = [:]
        for record in eligibleRecords {
            if let existing = recordsByKey[record.key],
               !PriceStore.isPreferred(record, over: existing) {
                continue
            }
            recordsByKey[record.key] = record
        }

        var index: [String: InventoryValuation] = [:]
        for key in Set(newest.keys).union(recordsByKey.keys) {
            index[key] = InventoryLedger.resolveValuation(
                observation: newest[key],
                record: recordsByKey[key],
                at: valuationDate,
                appliesCurrentReviewRules: asOf == nil
            )
        }
        // A future withdrawal excludes a mutable record's amount, not its
        // identity. Keep an alias with legitimate earlier observations
        // selectable so historical holdings do not silently switch keys.
        let selectionRecords = records.filter { recordsByKey[$0.key] != nil || newest[$0.key] != nil }
        let selection = PriceRecordKeySelection(records: selectionRecords, at: valuationDate)
        for card in reviewCards where asOf == nil && PokemonReviewedPhysicalObjects.requiresReview(card) {
            index[selection.priceStorageKey(for: card)] = .unpriced
        }

        return InstrumentValuationIndex(
            byInstrument: index,
            recordKeySelection: selection
        )
    }

    private static func recordsForValuation(
        records: [PriceRecord],
        observations: [PriceObservation],
        asOf: Date?
    ) -> [PriceRecord] {
        guard let asOf else { return records }
        let futureObservationKeys = Set(
            observations
                .filter { $0.receivedAt > asOf }
                .map(\.instrumentKey)
        )
        return records.filter { record in
            // PriceRecord is mutable. Once a refresh writes a newer value in
            // place, its old amount cannot be reconstructed from that row, so
            // it is not evidence for an earlier replay cutoff.
            guard record.fetchedAt.map({ $0 <= asOf }) ?? true else { return false }
            // An invalidation also mutates the row in place. If it happened
            // after the cutoff, let an older observation (if any) represent the
            // earlier state instead of treating today's nil as already
            // withdrawn.
            guard record.invalidatedAt.map({ $0 <= asOf }) ?? true else { return false }
            // A backfill or refresh can append an observation after the replay
            // cutoff while the mutable record still carries an older watermark.
            // Do not let that record reintroduce a value the replay is
            // intentionally not allowed to see.
            return !futureObservationKeys.contains(record.key)
        }
    }

    private static func isNewer(
        _ candidate: PriceObservation,
        than incumbent: PriceObservation
    ) -> Bool {
        PriceObservation.isNewer(candidate, than: incumbent)
    }

    /// One query for the whole range, reduced in memory.
    ///
    /// Deliberately not a loop over dates issuing a query per day: the entire
    /// point of the replay rewrite is to stop multiplying queries by history
    /// length.
    static func coverageIndex(
        context: ModelContext,
        from start: Date,
        through end: Date,
        timeZone: TimeZone
    ) -> PortfolioCoverageIndex {
        (try? coverageIndexThrowing(
            context: context,
            from: start,
            through: end,
            timeZone: timeZone,
            newestClose: newestPublishedClose(in: context)
        )) ?? PortfolioCoverageIndex(checkedByDay: [:])
    }

    /// Retention and pruning horizon for check-day evidence, and the maximum
    /// coverage read window. Published closes normally narrow the read to a
    /// recent recompute margin.
    ///
    /// `PriceCheckDay` gains one row per instrument per checked day and nothing
    /// pruned it, so this read grew with calendar time whether or not the
    /// collection did: measured at ~13.8 µs per row, a 1,500-instrument
    /// collection one year old put roughly seven seconds inside every
    /// recompute. 400 days is the longest range the picker offers (`1Y`) plus
    /// enough margin that a device idle for a month still recomputes every day
    /// its chart can show. `ALL` still renders: `PortfolioDailyClose` stores
    /// each day's coverage counts and is never pruned.
    static let coverageRetentionDays = 400
    static let coverageRecomputeMarginDays = 7

    static func coverageWindowStart(
        endingAt end: Date,
        timeZone: TimeZone
    ) -> Date {
        PortfolioCalendar.day(
            containing: end.addingTimeInterval(-Double(coverageRetentionDays) * 86_400),
            in: timeZone
        )
    }

    private static func newestPublishedClose(in context: ModelContext) throws -> PortfolioDailyClose? {
        var newestClose = FetchDescriptor<PortfolioDailyClose>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        newestClose.fetchLimit = 1
        return try context.fetch(newestClose).first
    }

    private static func coverageIndexThrowing(
        context: ModelContext,
        from start: Date,
        through end: Date,
        timeZone: TimeZone,
        newestClose: PortfolioDailyClose?,
        earliestEditedDay: Date? = nil
    ) throws -> PortfolioCoverageIndex {
        let signpostState = PerformanceSignpost.signposter.beginInterval("coverageIndex")
        defer { PerformanceSignpost.signposter.endInterval("coverageIndex", signpostState) }
        // The last day the replay can close is the one containing `end`, so the
        // index has to reach that day's start.
        let lastDay = PortfolioCalendar.day(containing: end, in: timeZone)
        // Bounded below by the retention window as well as by the epoch, so the
        // read stops growing once the window fills. A store younger than the
        // window is unaffected: `start` still wins.
        let retentionStart = coverageWindowStart(endingAt: end, timeZone: timeZone)
        var windowStart = max(start, retentionStart)
        // Published closes retain coverage outside the recent margin unless
        // a newly recorded ownership event changes an earlier day.
        if let newest = newestClose?.date {
            let recomputeFrom = PortfolioCalendar.day(
                containing: newest.addingTimeInterval(-Double(coverageRecomputeMarginDays) * 86_400), in: timeZone)
            windowStart = min(max(windowStart, min(recomputeFrom, earliestEditedDay ?? recomputeFrom)), lastDay)
        }
        let descriptor = FetchDescriptor<PriceCheckDay>(
            predicate: #Predicate { $0.portfolioDay >= windowStart && $0.portfolioDay <= lastDay }
        )
        let checks = try context.fetch(descriptor)

        var checkedByDay: [Date: Set<String>] = [:]
        for check in checks {
            checkedByDay[check.portfolioDay, default: []].insert(check.instrumentKey)
        }
        return PortfolioCoverageIndex(
            checkedByDay: checkedByDay,
            // Only a window narrower than what was asked for constrains the
            // answer. Reporting one otherwise would make the publisher defer to
            // stored closes on days the index can perfectly well recompute.
            windowStart: windowStart > start ? windowStart : nil
        )
    }
}

/// Owns a private `ModelContext` so fetching and flattening the portfolio's
/// inputs happens away from the UI.
///
/// Moving only the pure replay off the main actor would have moved the cheap
/// part: measured end to end, the replay is roughly 0.3s of a 2.5s
/// recomputation and the rest is SwiftData materialising observation and
/// check-day rows. That is the work that has to leave.
@ModelActor
actor PortfolioComputationActor: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    /// Computes live portfolio state only.
    ///
    /// `liveInstant` is the current instant captured by the live caller. A
    /// future value is honored; a past value is unsupported and is advanced to
    /// the current instant after reconciliation so newly learned live prices
    /// are included in the same pass. Historical replay must call
    /// `PortfolioReplaySnapshotBuilder.compute(through:)` directly. Its
    /// day-boundary logic, rather than this live-only parameter, enforces
    /// no-lookahead for past days.
    func compute(
        epoch: Date,
        liveInstant: Date,
        timeZoneIdentifier: String,
        reconciliationSave: (@Sendable () throws -> Void)? = nil
    ) -> PortfolioReplaySnapshotBuilder.Computation {
        let signpostState = PerformanceSignpost.signposter
            .beginInterval("PortfolioComputationActor.compute")
        defer {
            PerformanceSignpost.signposter
                .endInterval("PortfolioComputationActor.compute", signpostState)
        }
        // Seed observations for any instrument that has a usable price but no
        // local observation, before the replay reads them.
        //
        // Observations are device-local by design while `PriceRecord`s sync, so
        // a record arriving from another device values the collection — the
        // valuation index falls back to the record — while contributing no
        // price transition to the walk. The difference then surfaces as
        // Unexplained, which is a true statement about the walk but a false one
        // about the portfolio. Launch-time backfill alone left that gap open
        // for the whole session; running it here closes it on the pass that
        // would otherwise report the gap, and off the main actor, which is the
        // reason this type exists.
        // The log performs its absence check and initial fetch while holding a
        // process-wide backfill lock. That lock must cover the fetch itself;
        // fetching here first would let a second context carry a stale empty
        // snapshot into the critical section.
        let log = PriceObservationLog(context: modelContext, reconciliationSave: reconciliationSave)

        // Retention runs here rather than at launch: this actor already owns a
        // context off the main actor, and a recompute is exactly when the rows
        // are about to be read. Steady state is one day's rows per day, and a
        // failed save costs nothing — the rows are simply pruned on the next
        // pass. Deliberately before the replay, so the read below is bounded by
        // the same window the rows now are.
        let timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .current
        let retentionStart = PortfolioReplaySnapshotBuilder.coverageWindowStart(
            endingAt: liveInstant,
            timeZone: timeZone
        )
        // Never prunes into history the books themselves have not reached.
        if retentionStart > epoch, log.pruneCheckDays(before: retentionStart) > 0 {
            try? modelContext.save()
        }

        let reconciliation = log.reconcileForComputation(learnedAt: max(liveInstant, .now))
        let observations = reconciliation.observations
        // Reconciliation may append a device-local observation after the
        // caller captured `liveInstant`. This actor is live-only, so establish
        // one coherent cutoff after that write rather than filtering the newly
        // learned value out of the same pass. A caller-supplied future instant
        // remains authoritative; past instants are unsupported and are
        // advanced to now. Historical no-lookahead belongs to the builder's
        // day-boundary logic, not this parameter.
        let effectiveThrough = max(liveInstant, Date.now)
        if !reconciliation.succeeded {
            var result = PortfolioReplaySnapshotBuilder.compute(context: modelContext, epoch: epoch,
                through: effectiveThrough, timeZone: timeZone)
            result.isAuthoritative = false
            result.defects.append(LedgerIntegrityDefect(reason: .unreadableStore, collectionKey: "price-observations",
                detail: "Eligibility reconciliation could not be durably saved.", canRepairQuantity: false))
            return result
        }
        if observations.isEmpty {
            // An empty result may be a genuinely empty log or an unreadable
            // table. Let the builder perform its normal fetch so the latter is
            // surfaced as an `.unreadableStore` defect rather than hidden by an
            // explicitly supplied empty array.
            return PortfolioReplaySnapshotBuilder.compute(
                context: modelContext,
                epoch: epoch,
                through: effectiveThrough,
                timeZone: timeZone
            )
        }

        return PortfolioReplaySnapshotBuilder.compute(
            context: modelContext,
            epoch: epoch,
            through: effectiveThrough,
            timeZone: timeZone,
            existingRecords: reconciliation.records,
            existingObservations: observations
        )
    }
}
