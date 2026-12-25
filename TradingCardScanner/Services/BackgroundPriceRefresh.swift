import BackgroundTasks
import Foundation
import OSLog
import SwiftData
import UIKit

/// Schedules and runs the best-effort overnight price refresh.
///
/// Background Tasks decides when the work runs. The processing request asks for
/// a charging-and-network window; the app refresh request is intentionally a
/// small top-up for nights when the device is not charging.
enum BackgroundPriceRefresh {
    enum Kind: String, Codable, Sendable, Equatable {
        case processing
        case appRefresh

        var label: String {
            switch self {
            case .processing: return "Charging refresh"
            case .appRefresh: return "Short refresh"
            }
        }
    }

    struct RunRecord: Codable, Sendable, Equatable, Identifiable {
        enum Outcome: String, Codable, Sendable, Equatable {
            case running
            case completed
            case noTargets
            case expired
            case preempted
            case skippedForeground
            case skippedUnavailableStore
            case skippedUnverifiedStore
            case failed

            var label: String {
                switch self {
                case .running: return "In progress"
                case .completed: return "Completed"
                case .noTargets: return "Up to date"
                case .expired: return "Expired"
                case .preempted: return "Handed off to app"
                case .skippedForeground: return "Skipped (app open)"
                case .skippedUnavailableStore: return "Skipped (store unavailable)"
                case .skippedUnverifiedStore: return "Skipped (awaiting verification)"
                case .failed: return "Failed"
                }
            }
        }

        let id: UUID
        let kind: Kind
        let startedAt: Date
        var finishedAt: Date?
        var outcome: Outcome
        var checkedCount: Int
        var pricedCount: Int
        var changedPrices: Bool
        var failedCount: Int
        var ranPortfolioHistory: Bool
        /// Which step failed, ran out of time or refused to open the collection, for Settings diagnostics and
        /// backups. Optional so older records still decode.
        var failedStep: String? = nil

        var summaryText: String {
            switch outcome {
            case .completed:
                if changedPrices {
                    return "Checked \(checkedCount) · Updated prices"
                }
                if failedCount > 0 {
                    return "Checked \(checkedCount) · \(failedCount) failed"
                }
                return "Checked \(checkedCount) · No newer prices"
            case .noTargets:
                return "All prices were already current"
            case .expired where checkedCount > 0:
                return "\(outcome.label) · Checked \(checkedCount)"
            default:
                return outcome.label
            }
        }
    }

    /// Persistent on-device log of recent iOS background refresh launches so
    /// overnight issues can be distinguished as missed wakes, expirations, or
    /// completed checks with no newer provider quotes.
    final class HistoryStore: @unchecked Sendable {
        static let shared = HistoryStore()
        static let defaultStorageKey = "backgroundPriceRefresh.history.v1"
        private static let maximumRecords = 20

        private let defaults: UserDefaults
        private let key: String
        private let lock = NSLock()

        init(defaults: UserDefaults = .standard, key: String = defaultStorageKey) {
            self.defaults = defaults
            self.key = key
        }

        func records() -> [RunRecord] {
            lock.lock()
            defer { lock.unlock() }
            return loadLocked()
        }

        func latestRecord() -> RunRecord? {
            records().first
        }

        func latestCompletedProcessingDate() -> Date? {
            records().first(where: {
                $0.kind == .processing && ($0.outcome == .completed || $0.outcome == .noTargets)
            }).map { $0.finishedAt ?? $0.startedAt }
        }

        func recordStart(id: UUID, kind: Kind, startedAt: Date = .now) {
            lock.lock()
            defer { lock.unlock() }
            var current = loadLocked()
            if current.contains(where: { $0.id == id }) { return }
            let record = RunRecord(
                id: id,
                kind: kind,
                startedAt: startedAt,
                finishedAt: nil,
                outcome: .running,
                checkedCount: 0,
                pricedCount: 0,
                changedPrices: false,
                failedCount: 0,
                ranPortfolioHistory: false
            )
            current.insert(record, at: 0)
            saveLocked(current)
        }

        /// Notes the step a run is on, so one that iOS stops says where.
        func recordStep(id: UUID, _ step: String) {
            lock.lock()
            defer { lock.unlock() }
            var current = loadLocked()
            guard let index = current.firstIndex(where: { $0.id == id }),
                  current[index].outcome == .running else { return }
            current[index].failedStep = step
            saveLocked(current)
        }

        func recordFinish(
            id: UUID,
            kind: Kind,
            startedAt: Date,
            finishedAt: Date = .now,
            outcome: RunRecord.Outcome,
            checkedCount: Int = 0,
            pricedCount: Int = 0,
            changedPrices: Bool = false,
            failedCount: Int = 0,
            ranPortfolioHistory: Bool = false,
            failedStep: String? = nil
        ) {
            lock.lock()
            defer { lock.unlock() }
            var current = loadLocked()
            if let index = current.firstIndex(where: { $0.id == id }) {
                // Expiration is terminal: a late finish adds only what the run
                // managed to do, never a different outcome.
                if current[index].outcome != .expired {
                    current[index].finishedAt = finishedAt
                    current[index].outcome = outcome
                    current[index].failedStep = failedStep
                }
                current[index].checkedCount = checkedCount
                current[index].pricedCount = pricedCount
                current[index].changedPrices = changedPrices
                current[index].failedCount = failedCount
                current[index].ranPortfolioHistory = ranPortfolioHistory
            } else {
                current.insert(
                    RunRecord(
                        id: id,
                        kind: kind,
                        startedAt: startedAt,
                        finishedAt: finishedAt,
                        outcome: outcome,
                        checkedCount: checkedCount,
                        pricedCount: pricedCount,
                        changedPrices: changedPrices,
                        failedCount: failedCount,
                        ranPortfolioHistory: ranPortfolioHistory,
                        failedStep: failedStep
                    ),
                    at: 0
                )
            }
            saveLocked(current)
        }

        func markExpiredIfUnfinished(id: UUID, expiredAt: Date = .now) {
            lock.lock()
            defer { lock.unlock() }
            var current = loadLocked()
            guard let index = current.firstIndex(where: { $0.id == id }),
                  current[index].outcome == .running else { return }
            current[index].finishedAt = expiredAt
            current[index].outcome = .expired
            saveLocked(current)
        }

        func clear() {
            lock.lock()
            defer { lock.unlock() }
            defaults.removeObject(forKey: key)
        }

        private func loadLocked() -> [RunRecord] {
            guard let data = defaults.data(forKey: key),
                  let decoded = try? JSONDecoder().decode([RunRecord].self, from: data) else {
                return []
            }
            return decoded
        }

        private func saveLocked(_ records: [RunRecord]) {
            let trimmed = Array(records.prefix(Self.maximumRecords))
            guard let data = try? JSONEncoder().encode(trimmed) else { return }
            defaults.set(data, forKey: key)
        }
    }

    /// The one background-work setting a person can change. Scheduler errors
    /// are still best-effort, but this keeps the common system-wide block from
    /// looking like a price-refresh failure.
    enum Availability {
        case available
        case denied
        case restricted

        var label: String {
            switch self {
            case .available: return "On"
            case .denied: return "Off"
            case .restricted: return "Restricted"
            }
        }

        var detail: String? {
            switch self {
            case .available:
                return nil
            case .denied:
                return "Turn on Background App Refresh in iOS Settings to allow overnight price updates."
            case .restricted:
                return "This device restricts Background App Refresh, so overnight price updates can’t run."
            }
        }
    }

    /// Derived from the bundle id, and the `Info.plist` entries are derived
    /// from the same build setting. `BGTaskScheduler.register` throws when an
    /// identifier is absent from `BGTaskSchedulerPermittedIdentifiers`, and a
    /// scheduled request for an unpermitted identifier simply never fires — so
    /// a bundle rename that updated three of the four hard-coded strings would
    /// have disabled overnight price refresh with no error anywhere. One
    /// source now, in the project settings.
    private static let identifierPrefix =
        Bundle.main.bundleIdentifier ?? "com.seankeller.CardScanner"
    static let processingIdentifier = "\(identifierPrefix).priceRefresh.processing"
    static let appRefreshIdentifier = "\(identifierPrefix).priceRefresh.appRefresh"

    /// Bounded batch for opportunistic app-refresh windows (~30 s wall clock)
    /// now that portfolio replay and history rebuild stay in `.processing` or
    /// foreground launches.
    private static let appRefreshTargetLimit = 10
    static let overdueProcessingDelay: TimeInterval = 15 * 60
    static let retryProcessingDelay: TimeInterval = 60 * 60
    /// How long an expired run may take to save what it already fetched.
    private static let expirationGrace: TimeInterval = 2
    private static let logger = Logger(subsystem: identifierPrefix, category: "BackgroundPriceRefresh")
    private static var hasRegistered = false
    @MainActor private static var activeRuns: [UUID: Task<Bool, Never>] = [:]

    /// Stops the headless phase as well as the price queue when foreground
    /// startup takes ownership. The local migration phase can otherwise hold
    /// the shared migration gate before the refresh controller knows about it.
    @MainActor
    static func preemptActiveRunForForeground() async -> Bool {
        let runs = activeRuns
        guard !runs.isEmpty else { return false }
        await preemptBackgroundRunsForForeground(tasks: Array(runs.values), refreshController: .shared)
        for id in runs.keys { activeRuns[id] = nil }
        return true
    }

#if DEBUG
    @MainActor
    static func registerActiveRunForTesting(id: UUID, task: Task<Bool, Never>) {
        activeRuns[id] = task
    }

    @MainActor
    static func hasActiveRunForTesting(id: UUID) -> Bool {
        activeRuns[id] != nil
    }

    @MainActor
    static func clearActiveRunForTesting(id: UUID) {
        activeRuns[id] = nil
    }
#endif

    @MainActor
    static func preemptBackgroundRunsForForeground(
        tasks: [Task<Bool, Never>],
        refreshController: PriceRefreshController
    ) async {
        for task in tasks { task.cancel() }
        // The controller queue is an unstructured child. Cancelling only the
        // BG task does not cancel that queue, so stop it before awaiting the
        // enclosing run or foreground startup can still wait for the whole
        // provider pass.
        _ = await refreshController.preemptBackgroundPass()
        for task in tasks { _ = await task.value }
    }

    @MainActor
    static var availability: Availability {
        switch UIApplication.shared.backgroundRefreshStatus {
        case .available: return .available
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .restricted
        }
    }

    static func register() {
        guard !hasRegistered else { return }
        hasRegistered = true

        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: processingIdentifier,
            using: .main
        ) { task in
            MainActor.assumeIsolated { handle(task, kind: .processing) }
        }
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: appRefreshIdentifier,
            using: .main
        ) { task in
            MainActor.assumeIsolated { handle(task, kind: .appRefresh) }
        }
    }

    /// Preserve a pending request's eligibility when the app is opened and
    /// closed again. Submitting the same identifier would reset its window,
    /// except when an existing charging request is scheduled much later than
    /// when prices are actually due.
    static func schedule(
        hasOverduePrices: Bool = false,
        history: HistoryStore = .shared
    ) {
        let now = Date.now
        let desiredProcessingDate = nextProcessingWindow(
            now: now,
            lastCompletedAt: history.latestCompletedProcessingDate(),
            hasOverduePrices: hasOverduePrices
        )
        BGTaskScheduler.shared.getPendingTaskRequests { pending in
            let existingProcessing = pending.first(where: { $0.identifier == processingIdentifier })
            let shouldSubmitProcessing: Bool = if let existingDate = existingProcessing?.earliestBeginDate {
                // Only replace a pending charging request if it is pushed
                // materially later than the due window (e.g. a prior overnight
                // schedule when prices are already due now).
                existingDate.timeIntervalSince(desiredProcessingDate) > 60 * 60
            } else {
                existingProcessing == nil
            }
            if shouldSubmitProcessing {
                scheduleProcessing(earliestBeginDate: desiredProcessingDate)
            }
            if !pending.contains(where: { $0.identifier == appRefreshIdentifier }) {
                scheduleAppRefresh()
            }
        }
    }

    private static func scheduleProcessing(earliestBeginDate: Date) {
        let request = BGProcessingTaskRequest(identifier: processingIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = true
        request.earliestBeginDate = earliestBeginDate
        submit(request)
    }

    private static func scheduleAppRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: appRefreshIdentifier)
        // An hour is a floor, not a promise. It gives iOS room to choose a
        // low-impact window without competing with the full charging task.
        request.earliestBeginDate = Date.now.addingTimeInterval(60 * 60)
        submit(request)
    }

    private static func submit(_ request: BGTaskRequest) {
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            logger.notice("Could not schedule \(request.identifier, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Computes when the charging-and-network task should next become eligible.
    /// Instead of deferring until a fixed 2:30 a.m. slot, become eligible as
    /// soon as prices are due so any charging window can catch up.
    static func nextProcessingWindow(
        now: Date = .now,
        lastCompletedAt: Date? = nil,
        hasOverduePrices: Bool = false
    ) -> Date {
        let soonest = now.addingTimeInterval(overdueProcessingDelay)
        if hasOverduePrices || lastCompletedAt == nil {
            return soonest
        }
        guard let lastCompletedAt else { return soonest }
        let nextDue = lastCompletedAt.addingTimeInterval(PriceRefreshController.automaticRefreshInterval)
        return max(soonest, nextDue)
    }

    @MainActor
    private static func handle(_ task: BGTask, kind: Kind) {
        let runID = UUID()
        let startedAt = Date.now
        HistoryStore.shared.recordStart(id: runID, kind: kind, startedAt: startedAt)

        // Re-arm the request iOS consumed without moving the other window.
        // Use a conservative interval up front so a killed task is still armed
        // without spinning back-to-back while charging.
        switch kind {
        case .processing:
            scheduleProcessing(
                earliestBeginDate: startedAt.addingTimeInterval(PriceRefreshController.automaticRefreshInterval)
            )
        case .appRefresh:
            scheduleAppRefresh()
        }

        let completion = TaskCompletion(task)
        let work = Task { @MainActor in
            await run(kind, runID: runID, startedAt: startedAt, history: .shared)
        }
        // Register synchronously before the main actor can start or preempt work.
        activeRuns[runID] = work
        Task { @MainActor in
            let success = await work.value
            activeRuns[runID] = nil
            completion.finish(success: success)
        }
        task.expirationHandler = {
            work.cancel()
            HistoryStore.shared.markExpiredIfUnfinished(id: runID, expiredAt: .now)
            if kind == .processing {
                scheduleProcessing(earliestBeginDate: Date.now.addingTimeInterval(retryProcessingDelay))
            }
            // Completing the task lets iOS suspend the app, so let the cancelled
            // run save the prices it already fetched; it completes the task when
            // it ends. The deadline keeps an occupied run from being recorded as
            // abandoned.
            DispatchQueue.global().asyncAfter(deadline: .now() + expirationGrace) {
                completion.finish(success: false)
            }
            Task { @MainActor in
                // The controller owns an unstructured refresh task, so
                // cancelling only the enclosing background task is insufficient.
                PriceRefreshController.shared.cancelRefresh(onlyIfOwnedBy: .background, runID: runID)
            }
        }
    }

    /// The single headless refresh path. `allowsForeground` exists only for the
    /// debug settings action that exercises the same work without a scheduler.
    @MainActor
    static func run(
        _ kind: Kind,
        allowsForeground: Bool = false,
        storageDependencies: CollectionStorageHeadlessPreflightDependencies? = nil,
        prepareRuntimes: @Sendable (Set<CardGame>) async -> CardGameRuntimeContainer = {
            await CardGameRuntimeContainer.preparedAppDefaults(games: $0)
        },
        refreshController: PriceRefreshController? = nil,
        runID: UUID = UUID(),
        startedAt: Date = .now,
        history: HistoryStore = .shared
    ) async -> Bool {
        func finish(
            _ success: Bool,
            outcome: RunRecord.Outcome,
            checkedCount: Int = 0,
            pricedCount: Int = 0,
            changedPrices: Bool = false,
            failedCount: Int = 0,
            ranPortfolioHistory: Bool = false,
            failedStep: String? = nil
        ) -> Bool {
            history.recordFinish(
                id: runID,
                kind: kind,
                startedAt: startedAt,
                finishedAt: .now,
                outcome: outcome,
                checkedCount: checkedCount,
                pricedCount: pricedCount,
                changedPrices: changedPrices,
                failedCount: failedCount,
                ranPortfolioHistory: ranPortfolioHistory,
                failedStep: outcome == .failed || outcome == .skippedUnavailableStore ? failedStep : nil
            )
            return success
        }

        guard !Task.isCancelled else { return finish(false, outcome: .preempted) }
        guard allowsForeground || UIApplication.shared.applicationState == .background else {
            return finish(true, outcome: .skippedForeground)
        }
        history.recordStep(id: runID, "collection")
        var unavailableReason: String?
        guard let storage = await CollectionStorageHeadlessPreflight.prepare(
            dependencies: storageDependencies ?? .production(),
            onUnavailable: { unavailableReason = $0 }
        ) else {
            // A fresh background process may not run the foreground bootstrap.
            // Without a previously proven manifest/checkpoint/store tuple, the
            // task must remain a no-op rather than minting or attaching data.
            logger.info("Skipped scheduled price refresh because the collection store was unavailable: \(unavailableReason ?? "unknown", privacy: .public)")
            return finish(true, outcome: .skippedUnavailableStore, failedStep: unavailableReason)
        }
        guard storage.isAuthoritative else {
            // A cached populated checkpoint is last-known state only. It must
            // not authorize price writes or portfolio-close publication until
            // a fresh foreground restoration proof establishes current state.
            logger.info("Skipped scheduled price refresh while collection storage was awaiting verification")
            return finish(true, outcome: .skippedUnverifiedStore)
        }
        let shouldContinue = storage.continuation
        let container = storage.container
        let context = container.mainContext
        let refreshController = refreshController ?? .shared
        guard !Task.isCancelled, shouldContinue() else {
            return finish(false, outcome: .preempted)
        }
        // A scheduler launch may never construct the foreground app root.
        // Bind the owned games to this proven store before building price
        // targets, including their catalog-owned quote authority. An open app
        // has already bound every game, and may do so while this run prepares.
        if !refreshController.hasOpenedAppPricing(for: container) {
            history.recordStep(id: runID, "catalogs")
            let canBind: @MainActor @Sendable () -> Bool = {
                !Task.isCancelled && shouldContinue() && !refreshController.hasOpenedAppPricing(for: container)
            }
            do {
                let games = try await PriceRefreshTargetModelActor.makeBackground(modelContainer: container).ownedGames()
                guard canBind() else { return finish(false, outcome: .preempted) }
                let runtimes = await prepareRuntimes(games)
                guard canBind() else { return finish(false, outcome: .preempted) }
                let bound = try await runtimes.bound(to: container, configurePricing: false, isCurrent: canBind)
                guard canBind() else { return finish(false, outcome: .preempted) }
                refreshController.configureGamePricing(bound.makePriceQuoteService())
            } catch {
                guard canBind() else { return finish(false, outcome: .preempted) }
                logger.error("Background refresh could not bind catalogs: \(String(describing: type(of: error)), privacy: .public)")
                return finish(false, outcome: .failed, failedStep: "catalogs")
            }
        }
        history.recordStep(id: runID, "prices")
        let migration = MagicTreatmentMigrationCoordinator.shared
        // Background Tasks has a small, non-renewable budget, and a scheduled
        // launch is normally a *fresh process* — so deferred Scryfall
        // enrichment has never run here and would consume the whole window
        // before any pricing happened. Skip that phase rather than skipping the
        // refresh: holding the gate is what makes the pass safe, and a row that
        // has not been enriched yet is priced under its current key, exactly as
        // it would be if no migration were pending at all.
        let refreshResult = await migration.withPriceRefresh(
            in: context,
            runsNetworkMigration: false,
            storageToken: storage.token,
            shouldContinue: shouldContinue,
            operation: { permit in
                guard shouldContinue() else {
                    return PriceRefreshResult(
                        didRun: false,
                        targetBuildFailed: false,
                        wasPreempted: true
                    )
                }
                let usesPriceFallback = UserDefaults.standard.bool(forKey: "usesPriceFallback")
                let request = PriceRefreshRequest(
                    usesPriceFallback: usesPriceFallback,
                    includeImported: true,
                    forceUnsupportedRetry: false,
                    sortOldestFirst: true,
                    maximumTargetCount: kind == .appRefresh ? appRefreshTargetLimit : nil,
                    markRecentlyCheckedIfEmpty: false,
                    gradedOnly: false
                )
                return await refreshController.refresh(
                    request,
                    container: context.container,
                    shouldContinue: shouldContinue,
                    owner: .background,
                    ownerRunID: runID,
                    identityRewritePermit: permit
                )
            }
        )
        guard let refreshResult else {
            return finish(false, outcome: Task.isCancelled || !shouldContinue() ? .preempted : .failed,
                          failedStep: "migration")
        }
        guard !refreshResult.targetBuildFailed,
              !refreshResult.wasPreempted,
              !Task.isCancelled,
              shouldContinue() else {
            let outcome: RunRecord.Outcome = refreshResult.wasPreempted || Task.isCancelled || !shouldContinue()
                ? .preempted
                : .failed
            return finish(
                false,
                outcome: outcome,
                checkedCount: refreshResult.checkedCount,
                pricedCount: refreshResult.pricedCount,
                changedPrices: refreshResult.changedPrices,
                failedCount: refreshResult.failedCount,
                failedStep: "price targets"
            )
        }

        // Keep short app-refresh wakes focused on fetching prices so they
        // finish well inside iOS's ~30 s budget. Portfolio replay and history
        // publication run in the charging window or when the app opens.
        var ranPortfolioHistory = false
        if kind == .processing {
            history.recordStep(id: runID, "portfolio history")
            // Do not call `start`: a background launch must never establish a new
            // portfolio epoch. It may only publish a close from an epoch the person
            // has already opened in the app.
            let portfolio = PortfolioEngine(
                launchSnapshots: .shared,
                launchPresentations: .shared,
                headlessSession: storage
            )
            await portfolio.recomputeAndWait(context: context)
            guard !Task.isCancelled, shouldContinue() else {
                return finish(
                    false,
                    outcome: .preempted,
                    checkedCount: refreshResult.checkedCount,
                    pricedCount: refreshResult.pricedCount,
                    changedPrices: refreshResult.changedPrices,
                    failedCount: refreshResult.failedCount
                )
            }
            if let summary = portfolio.replaySummary, summary.isAuthoritative,
               summary.defects.isEmpty, (summary.copyCount ?? 0) > 0 {
                let historyStore = PortfolioHistoryStore()
                historyStore.recompute(
                    context: context, summary: summary,
                    factors: portfolio.performanceFactors, contributions: portfolio.contributionIndex
                )
                await historyStore.waitForPendingComputation()
                guard !Task.isCancelled, shouldContinue() else {
                    return finish(
                        false,
                        outcome: .preempted,
                        checkedCount: refreshResult.checkedCount,
                        pricedCount: refreshResult.pricedCount,
                        changedPrices: refreshResult.changedPrices,
                        failedCount: refreshResult.failedCount
                    )
                }
                portfolio.recordLaunchPresentation(history: historyStore.activeResult)
                await PortfolioLaunchPresentationStore.shared.waitForPendingWrites()
                ranPortfolioHistory = true
            }
            // Last and best effort: only after the collection is priced. Off
            // unless the build enables it; it yields to the app and resumes
            // next window. Its result never changes this run's outcome.
            // The Magic table goes first: it keeps about 2.8 MB, while price
            // groups may fill the rest of the budget and leave no room for
            // its temporary bulk download.
            if OfflinePrefetchSource.magicBulkPrices.isEnabled(), !Task.isCancelled, shouldContinue() {
                await MagicBulkPricePrefetcher.run(shouldContinue: shouldContinue)
                    .save(key: OfflinePrefetchRunSummary.magicBulkDefaultsKey)
            }
            if OfflinePrefetchSource.priceFeedGroups.isEnabled(), !Task.isCancelled, shouldContinue() {
                await OfflinePriceFeedPrefetcher.run(shouldContinue: shouldContinue).save()
            }
        }
        let succeeded = !Task.isCancelled && shouldContinue()
        let outcome: RunRecord.Outcome = if !succeeded {
            .preempted
        } else if refreshResult.didRun {
            .completed
        } else {
            .noTargets
        }
        return finish(
            succeeded,
            outcome: outcome,
            checkedCount: refreshResult.checkedCount,
            pricedCount: refreshResult.pricedCount,
            changedPrices: refreshResult.changedPrices,
            failedCount: refreshResult.failedCount,
            ranPortfolioHistory: ranPortfolioHistory
        )
    }
}

/// `BGTask` completion can race its expiration handler. Complete exactly once
/// so a late success cannot overwrite an expiration failure.
private final class TaskCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private let task: BGTask
    private var hasCompleted = false

    init(_ task: BGTask) { self.task = task }

    func finish(success: Bool) {
        lock.lock()
        guard !hasCompleted else {
            lock.unlock()
            return
        }
        hasCompleted = true
        lock.unlock()
        task.setTaskCompleted(success: success)
    }
}
