import Foundation
import OSLog
import SwiftData

/// How much of what is held was actually repriced today.
///
/// Reported, never assumed. "1,276 of 1,284 repriced today · 8 carried forward"
/// is a claim the app can defend from persisted evidence; "prices updated" is
/// not.
struct PortfolioCoverage: Equatable, Sendable {
    var refreshed: Int = 0
    var carriedForward: Int = 0
    var state: PortfolioCoverageState = .unknown

    var total: Int { refreshed + carriedForward }
}

/// One priced holding's contribution to the total and when its price turns
/// stale, so the headline can weigh staleness by value instead of by the
/// single oldest card.
struct PortfolioPriceAge: Equatable, Sendable {
    var asOf: Date
    var staleDeadline: Date
    var value: Money
}

/// Everything the Today card needs, derived once.
struct PortfolioSummary: Equatable, Sendable {
    var currentValue: Money = .zero
    var oldestPriceAsOf: Date?
    /// The earliest moment any priced holding turns stale under its own
    /// source's window (`PriceDisplay.staleAfter(for:)`).
    var priceStaleDeadline: Date?
    /// Every priced holding's age and value. Empty when unknown, in which case
    /// freshness falls back to the oldest price alone.
    var priceAges: [PortfolioPriceAge] = []
    var copyCount: Int?
    /// Absent on the first day of tracking, which genuinely has no yesterday.
    var attribution: PortfolioClose.Attribution?
    /// The day whose close `attribution` is measured from.
    var closeDate: Date?
    var coverage = PortfolioCoverage()
    /// Copies held but excluded from the total, with their existing separate
    /// meanings kept apart.
    var unpricedCount: Int = 0
    var otherCurrencyCount: Int = 0
    var isMigrationDay: Bool = false
    /// Set when the close being shown was revised — "reconciled after another
    /// device synced".
    var revisionNote: String?
    /// Ledger-versus-collection disagreements found on this pass. The most
    /// valuable instrument in the whole feature: it is what proves the ledger
    /// is complete.
    var defects: [LedgerIntegrityDefect] = []
    /// Whether derived history can be trusted right now.
    ///
    /// When false the collection's current value is still shown — the cards are
    /// still owned — but attribution and history are paused and no close is
    /// published or revised. A system that knows its ledger is incomplete must
    /// not simultaneously publish a supposedly trustworthy close; doing so is
    /// what turns an integrity diagnostic into an ornament.
    var isAuthoritative = true
    /// The last known value from a previous launch, shown while this launch's
    /// first replay runs. Always non-authoritative, but not a defect: it does
    /// not ask for attention, only for the replay that replaces it.
    var isProvisional = false

    /// The live total's freshness: historical once the oldest price is 30+
    /// days old, stale once any holding passes its own source's window.
    ///
    /// Judged by value: a few old prices on cheap cards do not make the total
    /// stale. The headline qualifies the total only once at least
    /// `materialShare` of it rests on stale (or 30+ day) prices; each card
    /// still shows its own age where it is listed.
    func priceFreshness(now: Date = .now) -> PriceDisplay.Freshness? {
        guard let oldestPriceAsOf else { return nil }
        if !priceAges.isEmpty {
            let total = priceAges.reduce(0.0) { $0 + Double($1.value.tenThousandths) }
            guard total > 0 else { return .current }
            func share(_ isIncluded: (PortfolioPriceAge) -> Bool) -> Double {
                priceAges.filter(isIncluded).reduce(0.0) { $0 + Double($1.value.tenThousandths) } / total
            }
            let historical = { (age: PortfolioPriceAge) in
                if case .historical = PriceDisplay.freshness(asOf: age.asOf, now: now) { return true }
                return false
            }
            if share(historical) >= Self.materialShare { return .historical }
            let stale = priceAges.filter { now > $0.staleDeadline }
            guard share({ now > $0.staleDeadline }) >= Self.materialShare,
                  let oldest = stale.map(\.asOf).min() else { return .current }
            return PriceDisplay.freshness(asOf: oldest, now: now)
        }
        if case .historical = PriceDisplay.freshness(asOf: oldestPriceAsOf, now: now) { return .historical }
        let deadline = priceStaleDeadline ?? oldestPriceAsOf.addingTimeInterval(PriceDisplay.staleAfter)
        guard now > deadline else { return .current }
        // Some holding is past a window of at least 24 h, so the oldest price
        // is too: its plain freshness reports the stale age in whole days.
        return PriceDisplay.freshness(asOf: oldestPriceAsOf, now: now)
    }

    /// The share of the total that must rest on old prices before the
    /// headline says so.
    static let materialShare = 0.10
}

/// Current, authoritative presentation metadata for a logical owned position.
/// Historical contribution keys that do not resolve here are deliberately not
/// named by inference in the UI.
struct PortfolioHoldingSnapshot: Identifiable, Equatable, Sendable {
    var collectionKey: String
    var name: String
    var detail: String
    /// A local visual override, shared with Collection. Its filename is only
    /// meaningful on the device that stores the underlying artwork.
    var userArtworkFilename: String?
    /// The preferred catalog artwork URL for a compact Portfolio thumbnail.
    var artworkURL: URL?
    /// Retried only when the preferred artwork cannot load.
    var artworkFallbackURL: URL?
    var quantity: Int
    /// The current market price for one copy. This is the ranking value used
    /// by the dashboard's "Most valuable cards owned" section.
    var unitPrice: Money?
    /// The current market value of the whole position (`unitPrice × quantity`).
    /// This remains the value shown on the row and contributes to portfolio
    /// totals; it must never be used to rank positions by card price.
    var holdingValue: Money?
    /// The exact price instrument used for live revaluation during a refresh.
    var priceStorageKey: String

    /// Card identity is retained so the portfolio can use the same derived
    /// artwork fallback as Browse and Collection without rebuilding a model
    /// object from SwiftData during rendering.
    var artworkGame: CardGame? = nil
    var artworkSetCode: String? = nil
    var artworkCollectorNumber: String? = nil
    var artworkProviderID: String? = nil
    /// A sealed product rather than a card. Its movement is per item, not
    /// per card, and the Showcase can be set to leave it out.
    var isSealed: Bool = false

    var id: String { collectionKey }

    /// How one copy's price movement is described.
    var unitMovementSuffix: String { isSealed ? "each" : "per card" }

    /// Stable dashboard ordering: the most expensive individual card first,
    /// then unpriced positions, with a deterministic key tie-breaker.
    static func rankedByUnitPrice(_ holdings: [Self]) -> [Self] {
        holdings.sorted { lhs, rhs in
            switch (lhs.unitPrice, rhs.unitPrice) {
            case let (lhsPrice?, rhsPrice?):
                if lhsPrice != rhsPrice { return lhsPrice > rhsPrice }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                break
            }
            return lhs.collectionKey < rhs.collectionKey
        }
    }
}

/// Injectable boundary around the expensive replay. The app uses the default
/// actor-backed implementation; tests can pause a computation deterministically
/// to exercise cancellation and trailing-recompute behavior.
typealias PortfolioComputationProvider = @Sendable (
    ModelContainer,
    Date,
    Date,
    String
) async -> PortfolioReplaySnapshotBuilder.Computation

/// Owns portfolio computation.
///
/// A status enum as the presentation contract, matching
/// `PriceRefreshController`. Recomputation is triggered by collection changes,
/// refresh completion and day rollover — never from `body`. The collection
/// snapshot is already O(n) per render, and a close recomputed on every layout
/// pass would be both slow and, worse, a number that moves while being read.
@MainActor
final class PortfolioEngine: ObservableObject {
    private let computationProvider: PortfolioComputationProvider?
    private let launchSnapshots: PortfolioLaunchSnapshotStore?
    /// The rest of the dashboard as last published, beside `launchSnapshots`.
    private let launchPresentations: PortfolioLaunchPresentationStore?
    private let headlessSession: HeadlessCollectionStorageSession?
    /// The store the running replay reads, when it is the active session.
    private var launchSnapshotStoreID: UUID?
    /// The chart/movers result the previous launch last showed, for the
    /// history store to display until this launch's history replaces it.
    private(set) var launchHistory: PortfolioHistoryResult?

    init(
        computationProvider: PortfolioComputationProvider? = nil,
        launchSnapshots: PortfolioLaunchSnapshotStore? = nil,
        launchPresentations: PortfolioLaunchPresentationStore? = nil,
        launchStoreID: UUID? = nil,
        headlessSession: HeadlessCollectionStorageSession? = nil
    ) {
        self.computationProvider = computationProvider
        self.launchSnapshots = launchSnapshots
        self.launchPresentations = launchPresentations
        self.headlessSession = headlessSession
        // Open on the last value this store published so launch never shows a
        // blank calculating screen. It is provisional and deliberately not a
        // `lastUsableSummary`: an unreadable first replay must still say
        // "Value unavailable" rather than vouch for a cached number.
        if let snapshot = launchSnapshots?.load(storeID: launchStoreID) {
            status = .ready(snapshot.provisionalSummary)
            // The Showcase and movers open on the same publication's holdings.
            // The first replay replaces them wholesale.
            if let presentation = launchPresentations?.load(storeID: launchStoreID) {
                holdings = presentation.holdingSnapshots
                launchHistory = presentation.history?.result
            }
        }
    }

    /// Remembers the dashboard as it stands so the next launch opens on it.
    /// Only an authoritative, defect-free publication of this launch counts;
    /// a provisional screen never records itself.
    func recordLaunchPresentation(history result: PortfolioHistoryResult?) {
        guard let launchPresentations, let storeID = launchSnapshotStoreID,
              let summary = replaySummary, summary.isAuthoritative,
              !summary.isProvisional, summary.defects.isEmpty,
              summary.copyCount ?? 0 > 0 else { return }
        launchPresentations.record(PortfolioLaunchPresentation(
            storeID: storeID,
            savedAt: .now,
            holdings: holdings,
            history: result
        ))
    }

    enum Status: Equatable {
        case idle
        case computing
        case ready(PortfolioSummary)
    }

    @Published private(set) var status: Status = .idle
    /// A replay is running or one more replay is queued behind it. This is
    /// presentation state only: unlike `isAuthoritative`, it says nothing about
    /// whether the derived history is safe to publish.
    @Published private(set) var isRecomputing = false
    /// Monotonic signal for consumers whose derived inputs may change without
    /// changing the visible summary values (for example, a close revision or
    /// two offsetting market updates).
    @Published private(set) var inputRevision: UInt = 0
    /// Live price movement is deliberately separate from `inputRevision`: a
    /// refresh may update today's headline without asking the historical writer
    /// to replay and persist closes at every checkpoint.
    @Published private(set) var livePriceRevision: UInt = 0
    /// Time-weighted factors from the same replay that produced the summary, so
    /// the history card never runs a second pass.
    @Published private(set) var performanceFactors = PortfolioPerformanceFactors()
    /// One sparse value snapshot published per completed replay, never a
    /// nested observable that changes while SwiftUI is rendering it.
    @Published private(set) var contributionIndex = PortfolioContributionIndex()
    @Published private(set) var holdings: [PortfolioHoldingSnapshot] = []
    /// Integrity defects from the latest computation, including defects found
    /// before a usable summary can be produced. This stays separate from the
    /// summary so a first-launch unreadable store does not become a fabricated
    /// zero-valued portfolio.
    @Published private(set) var integrityDefects: [LedgerIntegrityDefect] = []

    /// Kept separately from `status` because recomputation moves status through
    /// `.computing` before its result arrives. A failed read can therefore
    /// retain the last usable summary without making `summary` appear ready
    /// while work is still in flight.
    private var lastUsableSummary: PortfolioSummary?
    /// Matches the attribution, contributions and closes from the last replay.
    /// Live price deltas update the headline separately until the next replay.
    private(set) var replaySummary: PortfolioSummary?
    private var lastComputedDay: Date?
    private var computationTask: Task<Void, Never>?
    /// Input changes can arrive in bursts while a refresh checkpoints its
    /// answers. Keep only the newest request and replay once more after the
    /// current pass publishes, rather than repeatedly cancelling work that was
    /// about to update the value.
    /// A context does not own its container, so retain the queued store too.
    private var pendingRecompute: (
        context: ModelContext,
        container: ModelContainer,
        now: Date,
        intervalState: OSSignpostIntervalState,
        intervalMetadata: String
    )?
    private var activeRecomputeIntervalState: OSSignpostIntervalState?
    private var activeRecomputeIntervalMetadata: String?
    /// Price refresh checkpoints are durability events, not portfolio input
    /// events. Hold the replay request until the controller reaches a terminal
    /// state, then settle it exactly once.
    private var priceRefreshInFlight = false
    private var priceRefreshReplayOwed = false
#if DEBUG
    var isPriceRefreshInFlightForTesting: Bool { priceRefreshInFlight }
#endif

    var summary: PortfolioSummary? {
        if case let .ready(summary) = status { return summary }
        return nil
    }

    /// Set when `establishIfNeeded` could not open the books yet. `start` runs
    /// once per launch, so without a retry a deferred or failed baseline would
    /// stay unwritten for the whole session.
    private var needsEpochRetry = false

    /// Opens the books if they are not open, seeds the observation log from
    /// whatever prices already exist, and computes today.
    func start(context: ModelContext, now: Date = .now) {
        // The computation task establishes the epoch before replaying history.
        // Neither its writer-lock wait nor its baseline writes run on the UI.
        needsEpochRetry = true
        recompute(context: context, now: now)
    }

    /// Whether the portfolio day has rolled over since the last computation.
    /// Cheap enough to ask on every foreground.
    func needsRecomputeForNewDay(now: Date = .now) -> Bool {
        guard !needsEpochRetry, let lastComputedDay else { return true }
        let timeZone = PortfolioCalendar.pinnedTimeZone() ?? .current
        return PortfolioCalendar.day(containing: now, in: timeZone) != lastComputedDay
    }

    /// Called by the app-scoped refresh controller before its model actor starts
    /// a queue. Deferred recomputations accrue a replay while the gate is held;
    /// the controller also requests one when a worker may have written changes.
    func beginPriceRefresh() {
        priceRefreshInFlight = true
    }

    /// Ends the refresh gate for every terminal outcome. The controller owns
    /// the call so failure and cancellation cannot strand a deferred replay.
    func endPriceRefresh(context: ModelContext, requiresReplay: Bool = true) {
        guard priceRefreshInFlight else { return }
        priceRefreshInFlight = false
        // Live deltas kept the visible order still; rank once, now.
        let ranked = PortfolioHoldingSnapshot.rankedByUnitPrice(holdings)
        if ranked != holdings { holdings = ranked }
        guard priceRefreshReplayOwed || requiresReplay else { return }
        priceRefreshReplayOwed = false
        recompute(context: context)
    }

    /// Drops a refresh gate whose storage generation is no longer current.
    /// The old model context must not trigger a replay into the newly installed
    /// collection; the new session owns its own first authoritative replay.
    func cancelPriceRefresh() {
        priceRefreshInFlight = false
        priceRefreshReplayOwed = false
    }

    /// Applies committed refresh deltas to already-projected holdings. This is
    /// the cheap Σ(quantity × price) path; the next terminal replay remains the
    /// authority for coverage, attribution and historical closes.
    func applyPriceDeltas(_ deltas: [PriceDelta]) {
        guard !deltas.isEmpty, var summary = lastUsableSummary else { return }
        let byKey = Dictionary(deltas.map { ($0.key, $0.display) },
                               uniquingKeysWith: { _, newest in newest })
        var total = summary.currentValue
        var changed = false
        let updatedHoldings = holdings.map { holding in
            guard let display = byKey[holding.priceStorageKey] else { return holding }
            let oldValue = holding.holdingValue
            // The portfolio has no FX rate. Keep the incremental path aligned
            // with authoritative replay: unsupported currencies remove the
            // live USD valuation instead of treating a foreign amount as
            // dollars (or inventing a conversion).
            let newUnitPrice = PortfolioPriceEligibility.eligibleUnitPrice(
                amount: display.amount,
                currencyCode: display.currencyCode
            )
            let newValue = newUnitPrice?.multiplied(by: holding.quantity)
            if oldValue != newValue {
                total -= oldValue ?? .zero
                total += newValue ?? .zero
                changed = true
            }
            if holding.unitPrice != newUnitPrice {
                changed = true
            }
            var updated = holding
            updated.unitPrice = newUnitPrice
            updated.holdingValue = newValue
            return updated
        }
        guard changed else { return }
        // While a refresh pass streams values, keep rows where the user is
        // looking; `endPriceRefresh` re-ranks once the pass settles.
        holdings = priceRefreshInFlight
            ? updatedHoldings
            : PortfolioHoldingSnapshot.rankedByUnitPrice(updatedHoldings)
        // This is intentionally only the live headline/holding valuation. The
        // authoritative terminal replay still owns attribution, coverage,
        // unpriced counts, historical closes, and their persistence; changing
        // those here would make a partial delta look like a completed replay.
        summary.currentValue = total
        lastUsableSummary = summary
        status = .ready(summary)
        livePriceRevision &+= 1
    }

    /// Starts a recomputation. Returns immediately; the result is published
    /// when the background computation finishes.
    ///
    /// Everything expensive — fetching and flattening the ledger, the
    /// observation log and the check-day rows, then replaying them — happens on
    /// `PortfolioComputationActor`. Epoch and daily-close persistence also run
    /// off-main; only the presentation values are published here.
    func recompute(context: ModelContext, now: Date = .now, bypassPriceRefreshGate: Bool = false) {
        let intervalMetadata = "api=recompute"
        let intervalState = PerformanceSignpost.beginInterval(
            "portfolio.recompute",
            id: PerformanceSignpost.makeID(),
            intervalMetadata
        )
        recompute(
            context: context,
            now: now,
            bypassPriceRefreshGate: bypassPriceRefreshGate,
            intervalState: intervalState,
            intervalMetadata: intervalMetadata
        )
    }

    private func recompute(
        context: ModelContext,
        now: Date,
        bypassPriceRefreshGate: Bool,
        intervalState: OSSignpostIntervalState,
        intervalMetadata: String
    ) {
        if priceRefreshInFlight, !bypassPriceRefreshGate {
            priceRefreshReplayOwed = true
            PerformanceSignpost.endInterval(
                "portfolio.recompute",
                intervalState,
                "\(intervalMetadata),outcome=deferred-price-refresh"
            )
            return
        }
        guard computationTask == nil else {
            if let pendingRecompute {
                PerformanceSignpost.endInterval(
                    "portfolio.recompute",
                    pendingRecompute.intervalState,
                    "\(pendingRecompute.intervalMetadata),outcome=coalesced"
                )
            }
            pendingRecompute = (
                context,
                context.container,
                now,
                intervalState,
                intervalMetadata
            )
            return
        }

        startRecompute(
            context: context,
            container: context.container,
            now: now,
            intervalState: intervalState,
            intervalMetadata: intervalMetadata
        )
    }

    /// Cancels only the computation currently in flight. A newer request that
    /// arrived while it was running remains queued and is started by the
    /// cancellation completion path.
    func cancelRecompute() {
        computationTask?.cancel()
    }

    private func startRecompute(
        context: ModelContext,
        container: ModelContainer,
        now: Date,
        intervalState: OSSignpostIntervalState,
        intervalMetadata: String
    ) {
        activeRecomputeIntervalState = intervalState
        activeRecomputeIntervalMetadata = intervalMetadata
        // Counted for the same reason as `makeCachedProjection`: the question
        // R3 asks is how many replays one refresh pass buys.
        PerformanceSignpost.signposter.emitEvent("startRecompute")
        isRecomputing = true
        // A retained summary remains the display value while its replacement is
        // calculated. Only a genuine cold start has no honest value to show.
        // A provisional launch value stays up for the same reason.
        if lastUsableSummary == nil, summary?.isProvisional != true {
            status = .computing
        }

        let shouldContinue: StorageGenerationContinuation
        if let headlessSession {
            launchSnapshotStoreID = headlessSession.storeID
            if headlessSession.container === container, headlessSession.isAuthoritative {
                shouldContinue = headlessSession.continuation
            } else {
                shouldContinue = { false }
            }
        } else {
            let storage = CollectionStorageGeneration.shared
            let token = storage.activeSession()?.container === container ? storage.currentToken() : nil
            launchSnapshotStoreID = token?.storeID
            if let token {
                shouldContinue = storage.continuation(for: token)
            } else {
                shouldContinue = { true }
            }
        }
        let computationProvider = self.computationProvider
        computationTask = Task { @MainActor [weak self] in
            // Publication still uses the context after the background read ends.
            defer { withExtendedLifetime(container) {} }
            await self?.retryEpochIfNeeded(container: container, now: now, shouldContinue: shouldContinue)
            guard !Task.isCancelled, shouldContinue() else {
                self?.finishCancelledComputation()
                return
            }
            let timeZone = PortfolioCalendar.pinnedTimeZone() ?? .current
            let epoch = PortfolioEpoch.startedAt() ?? now
            let computation: PortfolioReplaySnapshotBuilder.Computation
            if let computationProvider {
                computation = await computationProvider(
                    container,
                    epoch,
                    now,
                    timeZone.identifier
                )
            } else {
                let actor = await PortfolioComputationActor.makeBackground(modelContainer: container)
                computation = await actor.compute(
                    epoch: epoch,
                    liveInstant: now,
                    timeZoneIdentifier: timeZone.identifier
                )
            }
            guard let self else { return }
            guard !Task.isCancelled, shouldContinue() else {
                self.finishCancelledComputation()
                return
            }
            await self.apply(
                computation,
                now: now,
                timeZone: timeZone,
                context: context,
                shouldContinue: shouldContinue
            )
        }
    }

    private func retryEpochIfNeeded(container: ModelContainer, now: Date,
                                    shouldContinue: @escaping StorageGenerationContinuation) async {
        guard needsEpochRetry else { return }
        // Every launch after the first finds the books already open. That path
        // of `establishIfNeeded` only pins the time zone and rewrites the same
        // date, so do exactly that here instead of waiting for the write lock.
        if PortfolioEpoch.startedAt() != nil {
            _ = PortfolioCalendar.timeZone()
            needsEpochRetry = false
            return
        }
        do {
            let worker = await PortfolioPersistenceActor.makeBackground(modelContainer: container)
            try await worker.establishEpoch(
                now: now, isCloudSyncing: TradingCardScannerApp.activeStorageMode.isCloudSyncing,
                shouldContinue: shouldContinue
            )
            needsEpochRetry = false
        } catch {
            // Still waiting, or still failing. Either way the recomputation
            // below proceeds and shows the collection's current value.
        }
    }

    /// Recomputes and waits. Tests and any caller that needs the result before
    /// continuing use this; the app uses `recompute`.
    func recomputeAndWait(context: ModelContext, now: Date = .now) async {
        let wasAlreadyRecomputing = computationTask != nil
        let intervalMetadata = "api=recomputeAndWait"
        let intervalState = PerformanceSignpost.beginInterval(
            "portfolio.recompute",
            id: PerformanceSignpost.makeID(),
            intervalMetadata
        )
        // Tests and the headless background path explicitly ask for the result;
        // preserve that contract even if a foreground controller has a pass in
        // flight elsewhere in the process.
        recompute(
            context: context,
            now: now,
            bypassPriceRefreshGate: true,
            intervalState: intervalState,
            intervalMetadata: intervalMetadata
        )
        // When a pass was already in flight, this request became its one
        // trailing replay. Await both; work requested after that belongs to a
        // later input change and must not keep a background caller waiting.
        let task = computationTask
        if headlessSession != nil {
            // Cancellation of the BackgroundTasks callback must reach the
            // replay before it publishes closes or replaces the launch value.
            await withTaskCancellationHandler {
                await task?.value
            } onCancel: {
                task?.cancel()
            }
        } else {
            await task?.value
        }
        guard wasAlreadyRecomputing else { return }
        await computationTask?.value
    }

    private func apply(
        _ computation: PortfolioReplaySnapshotBuilder.Computation,
        now: Date,
        timeZone: TimeZone,
        context: ModelContext,
        shouldContinue: @escaping StorageGenerationContinuation
    ) async {
        defer { finishAppliedComputation() }

        // A failed read must never replace a known-good summary with a
        // fabricated zero. Keep the last usable values visible, mark them
        // non-authoritative, and leave the day eligible for a later retry.
        if computation.defects.contains(where: { $0.reason == .unreadableStore }) {
            integrityDefects = computation.defects

            if var retained = lastUsableSummary {
                retained.defects = computation.defects
                retained.isAuthoritative = false
                lastUsableSummary = retained
                if var replay = replaySummary {
                    replay.defects = computation.defects
                    replay.isAuthoritative = false
                    replaySummary = replay
                }
                status = .ready(retained)
            } else {
                // There is no trustworthy value to retain on first launch.
                // Keep summary nil so the UI can honestly render “Value
                // unavailable” while still surfacing the read failure.
                status = .idle
            }
            return
        }

        let today = PortfolioCalendar.day(containing: now, in: timeZone)
        let valuation = computation.valuation

        var summary = PortfolioSummary(
            currentValue: valuation.value,
            oldestPriceAsOf: valuation.oldestPriceAsOf,
            priceStaleDeadline: valuation.priceStaleDeadline,
            priceAges: valuation.priceAges,
            copyCount: valuation.copiesHeld,
            unpricedCount: valuation.unpricedCount,
            otherCurrencyCount: valuation.otherCurrencyCount
        )
        summary.defects = computation.defects
        summary.isAuthoritative = computation.isAuthoritative && summary.defects.isEmpty

        let replay = computation.replay
        guard let epoch = PortfolioEpoch.startedAt() else {
            publishPresentation(computation, summary: summary, now: now, timeZone: timeZone)
            return
        }

        summary.isMigrationDay = PortfolioEpoch.isMigrationDay(now, epoch: epoch, timeZone: timeZone)

        summary.coverage = replay.live?.coverageToday(
            index: computation.coverage,
            heldInstruments: Set(valuation.instrumentsHeld),
            day: today
        ) ?? PortfolioCoverage(state: .complete)

        // Migration day has no yesterday, so there is nothing to attribute
        // against and nothing is invented. The first legitimate close forms at
        // the first midnight boundary.
        if !summary.isMigrationDay, summary.isAuthoritative {
            summary.closeDate = PortfolioCalendar.day(
                containing: today.addingTimeInterval(-1),
                in: timeZone
            )
            if var attribution = replay.live?.attribution {
                // Current value is still measured independently, from the
                // collection itself. Feeding the replay's own ending value back
                // in would make the residual vacuous.
                attribution.currentValue = valuation.value
                summary.attribution = attribution

                if let defect = Self.unattributedValueChangeDefect(
                    attribution: attribution,
                    periodStart: summary.closeDate ?? epoch,
                    periodEnd: now
                ) {
                    summary.defects.append(defect)
                    summary.isAuthoritative = false
                }
            }

            // Replay closes must agree with independently measured current
            // value before they can become durable accounting evidence.
            if summary.isAuthoritative {
                // Show the replay now. Saving every close waits for the write
                // lock and touches each replayed day; the dashboard does not
                // need to wait for that. Observers that read the saved closes
                // (history) still only hear `inputRevision` once they exist.
                publishPresentation(
                    computation, summary: summary, now: now, timeZone: timeZone,
                    commitsPublication: false
                )
                let startingPriceRevision = livePriceRevision
                let worker = await PortfolioPersistenceActor.makeBackground(modelContainer: context.container)
                summary.revisionNote = await worker.publish(
                    replay.days, timeZoneIdentifier: timeZone.identifier,
                    coverageWindowStart: computation.coverage.windowStart,
                    shouldContinue: shouldContinue
                )
                guard !Task.isCancelled, shouldContinue() else { return }
                // A live price delta can arrive while the durable closes save.
                // Preserve that newer headline and queue an authoritative replay.
                guard livePriceRevision == startingPriceRevision else {
                    recompute(context: context, now: now)
                    return
                }
            }
        }

        publishPresentation(computation, summary: summary, now: now, timeZone: timeZone)
    }

    private func publishPresentation(
        _ computation: PortfolioReplaySnapshotBuilder.Computation,
        summary: PortfolioSummary,
        now: Date,
        timeZone: TimeZone,
        commitsPublication: Bool = true
    ) {
        lastComputedDay = PortfolioCalendar.day(containing: now, in: timeZone)
        // An early presentation is followed by the committed one with the same
        // replay; skip identical reassignments so views do not redraw twice.
        if contributionIndex != computation.replay.contributionIndex {
            contributionIndex = computation.replay.contributionIndex
        }
        if holdings != computation.holdings { holdings = computation.holdings }
        performanceFactors = PortfolioPerformanceFactors(
            daily: Dictionary(
                computation.replay.days.compactMap { day in
                    day.performanceFactor.map { (day.displayDay, $0) }
                }, uniquingKeysWith: { _, latest in latest }
            ), live: computation.replay.live?.performanceFactor
        )
        integrityDefects = summary.defects

#if DEBUG
        if !summary.defects.isEmpty {
            print("🚨 PORTFOLIO RECONCILIATION FAILED")
            print("Defect count: \(summary.defects.count)")

            for defect in summary.defects {
                print("""
                ---
                Reason: \(defect.reason.rawValue)
                Collection key: \(defect.collectionKey)
                Detail: \(defect.detail)
                """)
            }
        }
#endif

        // Retain the fully decorated value. A later unreadable pass republishes
        // this snapshot, so capturing it before coverage and attribution are
        // filled in would make the fallback look mysteriously incomplete.
        lastUsableSummary = summary
        replaySummary = summary
        if status != .ready(summary) { status = .ready(summary) }
        guard commitsPublication else { return }
        launchSnapshots?.record(summary, storeID: launchSnapshotStoreID)
        // Observers see this only after both persistence and presentation settle.
        inputRevision &+= 1
    }

    private func finishAppliedComputation() {
        finishRecomputeInterval(outcome: "completed")
        computationTask = nil
        isRecomputing = false

        guard let pendingRecompute else { return }
        self.pendingRecompute = nil
        startRecompute(
            context: pendingRecompute.context,
            container: pendingRecompute.container,
            now: pendingRecompute.now,
            intervalState: pendingRecompute.intervalState,
            intervalMetadata: pendingRecompute.intervalMetadata
        )
    }

    private func finishCancelledComputation() {
        finishRecomputeInterval(outcome: "cancelled")
        computationTask = nil
        isRecomputing = false

        guard let pendingRecompute else { return }
        self.pendingRecompute = nil
        startRecompute(
            context: pendingRecompute.context,
            container: pendingRecompute.container,
            now: pendingRecompute.now,
            intervalState: pendingRecompute.intervalState,
            intervalMetadata: pendingRecompute.intervalMetadata
        )
    }

    private func finishRecomputeInterval(outcome: String) {
        guard let activeRecomputeIntervalState else { return }
        PerformanceSignpost.endInterval(
            "portfolio.recompute",
            activeRecomputeIntervalState,
            "\(activeRecomputeIntervalMetadata ?? "api=unknown"),outcome=\(outcome)"
        )
        self.activeRecomputeIntervalState = nil
        activeRecomputeIntervalMetadata = nil
    }

    // MARK: - Current value, measured independently of the walk

    struct CurrentValuation: Sendable {
        var value: Money = .zero
        var oldestPriceAsOf: Date?
        /// Earliest `asOf + staleAfter(for: source)` across priced holdings.
        var priceStaleDeadline: Date?
        var priceAges: [PortfolioPriceAge] = []
        /// Nil when the count overflows; a display count never affects value.
        var copiesHeld: Int? = 0
        var unpricedCount: Int = 0
        var otherCurrencyCount: Int = 0
        var instrumentsHeld: [String] = []
        var hasArithmeticOverflow = false
    }

    /// The collection's value right now, taken from the collection itself.
    ///
    /// Deliberately not the replay's ending state: the residual only means
    /// something if the two sides are measured independently. Prices come from
    /// the bulk index — one fetch per position would be one fetch per position
    /// against the whole observation log.
    nonisolated static func currentValuation(
        projection: LogicalCollectionProjection,
        valuations: InstrumentValuationIndex,
        otherCurrencyInstruments: Set<String>
    ) -> CurrentValuation {
        var valuation = CurrentValuation()
        var instruments: Set<String> = []

        for position in projection.positions {
            let quantity = position.quantity
            guard quantity != 0 else { continue }
            if quantity > 0, let held = valuation.copiesHeld {
                let (copies, overflow) = held.addingReportingOverflow(quantity)
                valuation.copiesHeld = overflow ? nil : copies
            }
            let instrumentKey = position.priceStorageKey
            instruments.insert(instrumentKey)

            let quote = valuations.valuation(for: instrumentKey)
            guard let price = quote.unitPrice else {
                // Two different absences, kept apart because they mean
                // different things to the person reading the total.
                let isOtherCurrency = otherCurrencyInstruments.contains(instrumentKey)
                let count = isOtherCurrency ? valuation.otherCurrencyCount : valuation.unpricedCount
                let (sum, overflow) = count.addingReportingOverflow(quantity)
                if overflow {
                    valuation.hasArithmeticOverflow = true
                } else if isOtherCurrency {
                    valuation.otherCurrencyCount = sum
                } else {
                    valuation.unpricedCount = sum
                }
                continue
            }
            guard let positionValue = price.multiplied(by: quantity),
                  let total = valuation.value.adding(positionValue) else {
                valuation.hasArithmeticOverflow = true
                continue
            }
            valuation.value = total
            if !positionValue.isZero, let date = quote.effectiveAt ?? quote.receivedAt {
                if valuation.oldestPriceAsOf.map({ date < $0 }) ?? true {
                    valuation.oldestPriceAsOf = date
                }
                let deadline = date.addingTimeInterval(PriceDisplay.staleAfter(for: quote.source))
                if valuation.priceStaleDeadline.map({ deadline < $0 }) ?? true {
                    valuation.priceStaleDeadline = deadline
                }
                valuation.priceAges.append(.init(asOf: date, staleDeadline: deadline, value: positionValue))
            }
        }

        valuation.instrumentsHeld = Array(instruments)
        return valuation
    }

    /// Turns an independently measured replay residual into the same defect
    /// vocabulary used for ledger disagreements. The residual is never
    /// absorbed into market movement: a nonzero value is evidence that a
    /// mechanism changed the portfolio without emitting an attributable row.
    nonisolated static func unattributedValueChangeDefect(
        attribution: PortfolioClose.Attribution,
        periodStart: Date,
        periodEnd: Date,
        detectedAt: Date = .now
    ) -> LedgerIntegrityDefect? {
        let amount = attribution.unexplained
        guard !amount.isZero else { return nil }
        return LedgerIntegrityDefect(
            reason: .unattributedValueChange,
            collectionKey: "portfolio",
            detail: "Unexplained value change of \(amount.formatted()) between \(periodStart.formatted(date: .abbreviated, time: .omitted)) and \(periodEnd.formatted(date: .abbreviated, time: .omitted)).",
            detectedAt: detectedAt,
            canRepairQuantity: false,
            amount: amount,
            periodStart: periodStart,
            periodEnd: periodEnd
        )
    }

    // MARK: - The ledger/projection assertion

    /// Compares quantities derived from the ledger against the collection.
    ///
    /// A mismatch is a reconciliation defect, surfaced and never silently
    /// repaired. Repairing it would hide the only evidence that a mutation
    /// somewhere is not writing its event — which is the failure mode this
    /// whole phase is built to catch.
    nonisolated static func reconcile(
        projection: LogicalCollectionProjection,
        events: [LedgerEntry],
        collectionKeyAliases: [String: String] = [:]
    ) -> [LedgerIntegrityDefect] {
        var ledgerQuantities: [String: Int] = [:]
        for event in events {
            let key = collectionKeyAliases[event.collectionKey] ?? event.collectionKey
            ledgerQuantities[key, default: 0] += event.deltaQuantity
        }
        let collectionQuantities = projection.quantities

        var defects: [LedgerIntegrityDefect] = []
        for key in Set(ledgerQuantities.keys).union(collectionQuantities.keys) {
            let fromLedger = ledgerQuantities[key] ?? 0
            let fromCollection = collectionQuantities[key] ?? 0
            guard fromLedger != fromCollection else { continue }
            defects.append(
                LedgerIntegrityDefect(
                    reason: .quantityMismatch,
                    collectionKey: key,
                    detail: "ledger \(fromLedger), collection \(fromCollection)"
                )
            )
        }

        return defects.sorted { $0.collectionKey < $1.collectionKey }
    }

    // MARK: - Publishing closes

    /// Writes or revises closes from replay output, and returns the most recent
    /// one so the card can explain a revision.
    ///
    /// Revision is decided by comparing the derived payload against what is
    /// stored, not by an input fingerprint alone: changing how the replay is
    /// computed should not manufacture a revision on every historical day.
    @discardableResult
    nonisolated static func publish(
        _ days: [PortfolioReplayDay],
        timeZone: TimeZone,
        /// The first day the coverage index could answer for. Days before it
        /// keep the coverage their published close already records — see
        /// `resolvedCoverage`. `nil` means the index covered everything.
        coverageWindowStart: Date? = nil,
        context: ModelContext,
        beforeSave: () throws -> Void = {}
    ) -> PortfolioDailyClose? {
        guard !days.isEmpty else { return nil }

        // One fetch for every stored close, grouped once. The publisher used to
        // query per day inside a loop over the whole history. A failed read is
        // not an empty history: returning nil keeps the caller from publishing
        // revision numbers derived from an incomplete view of the store.
        let storedCloses: [PortfolioDailyClose]
        do {
            storedCloses = try allCloses(in: context)
        } catch {
            return nil
        }
        let stored = Dictionary(grouping: storedCloses, by: \.date)
            .compactMapValues { $0.max { $0.revision < $1.revision } }
        let revisionCandidates = days.compactMap { day -> LateInventoryTruthCandidate? in
            guard let existing = stored[day.displayDay] else { return nil }
            let coverage = resolvedCoverage(
                for: day,
                existing: existing,
                windowStart: coverageWindowStart
            )
            guard !matches(existing, day, coverage: coverage),
                  existing.publishedAt != nil else { return nil }
            return LateInventoryTruthCandidate(
                day: day.displayDay,
                cutoff: PortfolioCalendar.boundary(afterDay: day.displayDay, in: timeZone),
                existing: existing
            )
        }
        let lateInventoryTruthDays = lateInventoryTruthDays(
            for: revisionCandidates,
            timeZone: timeZone,
            context: context
        )
        let publicationInstant = Date.now

        var latest: PortfolioDailyClose?
        var insertedCloses: [PortfolioDailyClose] = []

        for day in days {
            let existing = stored[day.displayDay]
            let coverage = resolvedCoverage(
                for: day,
                existing: existing,
                windowStart: coverageWindowStart
            )
            if let existing, matches(existing, day, coverage: coverage) {
                latest = existing
                continue
            }

            let close = PortfolioDailyClose(
                date: day.displayDay,
                revision: (existing?.revision ?? 0) + 1,
                timeZoneIdentifier: timeZone.identifier,
                closeValue: day.closeValue,
                market: day.market,
                flow: day.flow,
                corrections: day.corrections,
                newlyAddedValue: day.newlyAddedValue,
                pricingAdjustment: day.pricingAdjustment,
                carriedForwardValue: coverage.carriedForwardValue,
                coverage: coverage.state,
                refreshedInstrumentCount: coverage.refreshed,
                carriedForwardInstrumentCount: coverage.carriedForward,
                pricedPositionCount: day.pricedPositionCount,
                excludedCount: day.excludedQuantity,
                inputsFingerprint: "",
                revisionReason: existing == nil
                    ? nil
                    : lateInventoryTruthDays.contains(day.displayDay)
                        ? .lateInventoryTruth
                        : .recomputed,
                publishedAt: publicationInstant,
                added: day.added,
                removed: day.removed
            )
            context.insert(close)
            insertedCloses.append(close)
            latest = close
        }

        if !insertedCloses.isEmpty {
            do {
                try beforeSave()
                try context.save()
            } catch {
                // Delete only the objects this publisher inserted. A rollback
                // could discard unrelated work the caller staged in the same
                // context.
                for close in insertedCloses {
                    context.delete(close)
                }
                return nil
            }
        }
        return latest
    }

    private struct LateInventoryTruthCandidate {
        let day: Date
        let cutoff: Date
        let existing: PortfolioDailyClose
    }

    /// Fetch only events that can belong to at least one close currently being
    /// revised. A normal replay that produces no close changes performs no
    /// InventoryEvent fetch at all; a revision pass performs one date-bounded
    /// fetch instead of materializing the whole ledger table.
    nonisolated private static func lateInventoryTruthDays(
        for candidates: [LateInventoryTruthCandidate],
        timeZone: TimeZone,
        context: ModelContext
    ) -> Set<Date> {
        let candidateDays = candidates.map {
            PortfolioCalendar.day(containing: $0.day, in: timeZone)
        }
        guard let earliestDay = candidateDays.min(),
              let latestCutoff = candidates.map(\.cutoff).max(),
              let earliestPublication = candidates.compactMap({ $0.existing.publishedAt }).min()
        else { return [] }

        let descriptor = FetchDescriptor<InventoryEvent>(
            predicate: #Predicate {
                $0.occurredAt >= earliestDay
                    && $0.occurredAt < latestCutoff
                    && $0.recordedAt > earliestPublication
            }
        )
        guard let inventoryEvents = try? context.fetch(descriptor) else { return [] }

        return Set(candidates.compactMap { candidate in
            hasLateInventoryTruth(
                for: candidate.day,
                timeZone: timeZone,
                existing: candidate.existing,
                inventoryEvents: inventoryEvents
            ) ? candidate.day : nil
        })
    }

    nonisolated private static func hasLateInventoryTruth(
        for day: Date,
        timeZone: TimeZone,
        existing: PortfolioDailyClose,
        inventoryEvents: [InventoryEvent]
    ) -> Bool {
        guard let publishedAt = existing.publishedAt else {
            // A legacy close has no publication instant. Do not guess from its
            // accounting day or computedAt and misclassify an ordinary retry.
            return false
        }
        let dayStart = PortfolioCalendar.day(containing: day, in: timeZone)
        let cutoff = PortfolioCalendar.boundary(afterDay: day, in: timeZone)
        return inventoryEvents.contains { event in
            event.occurredAt >= dayStart
                && event.occurredAt < cutoff
                && event.recordedAt > publishedAt
        }
    }

    /// What a day's coverage should be published as.
    ///
    /// Inside the coverage window the replay recomputed it from `PriceCheckDay`
    /// rows. Outside the window those rows are pruned, so a recomputed answer
    /// would report every held instrument as carried forward and revise every
    /// historical day to say the app checked nothing that day. The close
    /// already published is the record of what coverage actually was, so
    /// outside the window it is the answer.
    ///
    /// The consequence, stated rather than discovered: a pruned day that a late
    /// inventory event revises keeps its original coverage counts, which were
    /// measured against the holdings known at the time. Value, market and flow
    /// are unaffected — they replay from events and observations, neither of
    /// which is pruned.
    private struct ResolvedCoverage {
        var state: PortfolioCoverageState
        var refreshed: Int
        var carriedForward: Int
        var carriedForwardValue: Money
    }

    nonisolated private static func resolvedCoverage(
        for day: PortfolioReplayDay,
        existing: PortfolioDailyClose?,
        windowStart: Date?
    ) -> ResolvedCoverage {
        if let windowStart, day.displayDay < windowStart, let existing {
            return ResolvedCoverage(
                state: existing.coverageState,
                refreshed: existing.refreshedInstrumentCount,
                carriedForward: existing.carriedForwardInstrumentCount,
                carriedForwardValue: existing.carriedForwardValue
            )
        }
        return ResolvedCoverage(
            state: day.coverage.state,
            refreshed: day.coverage.refreshed,
            carriedForward: day.coverage.carriedForward,
            carriedForwardValue: day.carriedForwardValue
        )
    }

    /// Whether a stored close already says exactly what the replay derived.
    nonisolated private static func matches(
        _ stored: PortfolioDailyClose,
        _ day: PortfolioReplayDay,
        coverage: ResolvedCoverage
    ) -> Bool {
        stored.closeValue == day.closeValue
            && stored.marketContribution == day.market
            && stored.flowContribution == day.flow
            && stored.addedContribution == day.added
            && stored.removedContribution == day.removed
            && stored.correctionContribution == day.corrections
            && stored.newlyAddedValue == day.newlyAddedValue
            && stored.pricingAdjustment == day.pricingAdjustment
            && stored.carriedForwardValue == coverage.carriedForwardValue
            && stored.coverageState == coverage.state
            && stored.refreshedInstrumentCount == coverage.refreshed
            && stored.carriedForwardInstrumentCount == coverage.carriedForward
            && stored.pricedPositionCount == day.pricedPositionCount
            && stored.excludedCount == day.excludedQuantity
    }

    nonisolated static func allCloses(in context: ModelContext) throws -> [PortfolioDailyClose] {
        let descriptor = FetchDescriptor<PortfolioDailyClose>(
            sortBy: [SortDescriptor(\.date, order: .forward), SortDescriptor(\.revision, order: .forward)]
        )
        return try context.fetch(descriptor)
    }

    nonisolated static func entry(from event: InventoryEvent) -> LedgerEntry {
        LedgerEntry(
            eventID: event.eventID,
            operationID: event.operationID,
            leg: event.leg,
            kind: event.kind,
            occurredAt: event.occurredAt,
            recordedAt: event.recordedAt,
            reversesEventID: event.reversesEventID,
            collectionKey: event.collectionKey,
            priceStorageKey: event.priceStorageKey,
            deltaQuantity: event.deltaQuantity,
            unitPrice: event.unitPrice,
            priceReceivedAtEvent: event.priceReceivedAtEvent
        )
    }

    static func observations(in context: ModelContext) throws -> [ObservationEntry] {
        let descriptor = FetchDescriptor<PriceObservation>(
            sortBy: [SortDescriptor(\.receivedAt, order: .forward)]
        )
        return try context.fetch(descriptor)
            .sorted { PriceObservation.isNewer($1, than: $0) }
            .map(observationEntry(from:))
    }

    nonisolated static func observationEntry(from row: PriceObservation) -> ObservationEntry {
        let eligibleAmount = row.effectiveUSDAmount
        return ObservationEntry(
            id: row.id,
            instrumentKey: row.instrumentKey,
            kind: row.kind,
            // Non-USD is normalised away here rather than deep in the walk, so
            // exactly one place in the app decides what "not in the total"
            // means.
            amount: eligibleAmount,
            currencyCode: row.currencyCode,
            receivedAt: row.receivedAt,
        )
    }
}

/// Owns epoch and daily-close transactions away from the UI. Only value results
/// leave this worker; fetched models never leave their transaction context.
@ModelActor
actor PortfolioPersistenceActor: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    func establishEpoch(now: Date, isCloudSyncing: Bool,
                        shouldContinue: @escaping StorageGenerationContinuation = { true }) throws {
        let interval = PerformanceSignpost.beginInterval(
            "Launch.portfolioEpoch", id: PerformanceSignpost.makeID(), "main=\(Thread.isMainThread)"
        )
        defer { PerformanceSignpost.endInterval("Launch.portfolioEpoch", interval, "") }
        try CollectionWriteSerializer.perform(container: modelContainer, timeout: .wait) { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            try PortfolioEpoch.establishIfNeeded(
                context: context, at: now, isCloudSyncing: isCloudSyncing,
                save: { context in
                    try Task.checkCancellation()
                    guard shouldContinue() else { throw CancellationError() }
                    try context.save()
                }
            )
        }
    }

    func publish(_ days: [PortfolioReplayDay], timeZoneIdentifier: String,
                 coverageWindowStart: Date?,
                 shouldContinue: @escaping StorageGenerationContinuation = { true }) -> String? {
        let interval = PerformanceSignpost.beginInterval(
            "Portfolio.persistCloses", id: PerformanceSignpost.makeID(),
            "days=\(days.count) main=\(Thread.isMainThread)"
        )
        defer { PerformanceSignpost.endInterval("Portfolio.persistCloses", interval, "") }
        return try? CollectionWriteSerializer.perform(container: modelContainer, timeout: .wait) { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            let note = PortfolioEngine.publish(
                days, timeZone: TimeZone(identifier: timeZoneIdentifier) ?? .current,
                coverageWindowStart: coverageWindowStart, context: context,
                beforeSave: {
                    try Task.checkCancellation()
                    guard shouldContinue() else { throw CancellationError() }
                }
            )?.revisionNote
            // A failed/cancelled close save may leave staged deletions of its
            // temporary rows. This fresh context owns no unrelated changes.
            if context.hasChanges { context.rollback() }
            return note
        }
    }
}
