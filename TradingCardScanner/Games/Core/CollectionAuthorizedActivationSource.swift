import Foundation
import SwiftData

/// An adapter's exact market mappings, indexed by the existing persisted price key.
/// Absence withdraws managed-provider quotes, never user-entered prices.
struct GameCatalogPriceAuthority: Sendable {
    let game: CardGame
    let managedSources: Set<PriceSource>
    private let identities: LoadOnce<[String: String]>
    /// A deferred authority builds this on first read, so binding a game at
    /// launch does not decode the catalog the mappings come from.
    var identityByPriceKey: [String: String] { identities.get() }

    init(game: CardGame, managedSources: Set<PriceSource>, identityByPriceKey: [String: String]) {
        self.game = game
        self.managedSources = managedSources
        identities = LoadOnce(value: identityByPriceKey)
    }

    init(game: CardGame, managedSources: Set<PriceSource>,
         deferredIdentities: @escaping @Sendable () -> [String: String]) {
        self.game = game
        self.managedSources = managedSources
        identities = LoadOnce(deferredIdentities)
    }

    func install(in container: ModelContainer, at date: Date = .now) throws {
        try install(in: container, at: date, beforeSave: nil)
    }

    #if DEBUG
    func install(in container: ModelContainer, at date: Date = .now,
                 beforeSaveForTesting: ((ModelContext) throws -> Void)?) throws {
        try install(in: container, at: date, beforeSave: beforeSaveForTesting)
    }
    #endif

    private func install(in container: ModelContainer, at date: Date,
                         beforeSave: ((ModelContext) throws -> Void)?) throws {
        try CollectionWriteSerializer.perform(container: container,
            timeout: Thread.isMainThread ? .mainThread : .wait) { context in
            try install(in: context, at: date, beforeSave: beforeSave)
        }
    }

    /// The caller owns the serializer through price withdrawal and catalog
    /// publication. Never release it between these two authority changes.
    fileprivate func install(in context: ModelContext, at date: Date = .now,
                             beforeSave: ((ModelContext) throws -> Void)? = nil) throws {
            try withdraw(in: context, at: date)
            if context.hasChanges {
                try beforeSave?(context)
                try context.save()
            }
    }

    /// Marks managed prices this authority no longer vouches for, without
    /// saving, so several authorities can share one transaction.
    fileprivate func withdraw(in context: ModelContext, at date: Date) throws {
            precondition(CollectionWriteSerializer.isHeldByCurrentThread)
            let gameID = game.rawValue
            let records = try context.fetch(FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.game == gameID }))
                .filter { record in record.source.map { managedSources.contains($0) } == true && !record.isInvalidated }
            let quotes = try context.fetch(FetchDescriptor<ReferenceQuote>(predicate: #Predicate { $0.game == gameID }))
                .filter { quote in quote.source.map { managedSources.contains($0) } == true && quote.invalidatedAt == nil }
            // Nothing managed to check: leave a deferred authority unbuilt, so a
            // game the collection has no prices for is never decoded for this.
            guard !records.isEmpty || !quotes.isEmpty else { return }
            let identityByPriceKey = self.identityByPriceKey
            let log = PriceObservationLog(context: context)
            for record in records {
                guard let source = record.source, managedSources.contains(source), !record.isInvalidated,
                      identityByPriceKey[record.key] == nil || record.catalogPriceIdentity != identityByPriceKey[record.key] else { continue }
                let watermark = max(date, record.fetchedAt ?? .distantPast)
                _ = log.recordInvalidation(instrumentKey: record.key, source: source, at: watermark)
                // Also withdraw a checked-but-null record with no prior value/log row.
                _ = record.invalidate(at: watermark)
            }
            for quote in quotes {
                guard let source = quote.source, managedSources.contains(source), quote.invalidatedAt == nil,
                      identityByPriceKey[quote.key] == nil || quote.catalogPriceIdentity != identityByPriceKey[quote.key] else { continue }
                quote.invalidatedAt = max(date, quote.retrievedAt ?? .distantPast)
            }
    }
}

/// Static catalog launch binding uses the same serialized withdrawal as live
/// activation, but performs its store reads/saves on the established background
/// executor. No context or live model leaves the worker.
@ModelActor
actor CatalogPriceAuthorityInstaller: BackgroundModelActor {
    init(modelContainer: ModelContainer, modelExecutor: any ModelExecutor) {
        self.modelContainer = modelContainer
        self.modelExecutor = modelExecutor
    }

    func install(_ authority: GameCatalogPriceAuthority,
                 shouldContinue: @escaping StorageGenerationContinuation) throws {
        try Task.checkCancellation()
        let interval = PerformanceSignpost.beginInterval(
            "Catalog.priceAuthorityInstall", id: PerformanceSignpost.makeID(), authority.game.rawValue
        )
        defer { PerformanceSignpost.endInterval("Catalog.priceAuthorityInstall", interval, authority.game.rawValue) }
        try CollectionWriteSerializer.perform(container: modelContainer, timeout: .wait) { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            try authority.install(in: context, beforeSave: { _ in
                try Task.checkCancellation()
                guard shouldContinue() else { throw CancellationError() }
            })
        }
    }

    /// Installs launch-deferred authorities in one serialized transaction and
    /// reports whether any managed price was withdrawn.
    func install(_ authorities: [GameCatalogPriceAuthority],
                 shouldContinue: @escaping StorageGenerationContinuation) throws -> Bool {
        try Task.checkCancellation()
        guard !authorities.isEmpty else { return false }
        let games = authorities.map(\.game.rawValue).joined(separator: ",")
        let interval = PerformanceSignpost.beginInterval(
            "Catalog.priceAuthorityInstall", id: PerformanceSignpost.makeID(), games
        )
        defer { PerformanceSignpost.endInterval("Catalog.priceAuthorityInstall", interval, games) }
        return try CollectionWriteSerializer.perform(container: modelContainer, timeout: .wait) { context in
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            let date = Date.now
            for authority in authorities {
                try authority.withdraw(in: context, at: date)
            }
            guard context.hasChanges else { return false }
            try Task.checkCancellation()
            guard shouldContinue() else { throw CancellationError() }
            try context.save()
            return true
        }
    }
}

/// Every consumer shares one container-bound publication boundary. SwiftData
/// withdrawal and collection validation authority are installed before yield.
@MainActor
final class CollectionAuthorizedActivationSource: GameCatalogActivationSource {
    nonisolated let game: CardGame
    private let source: any GameCatalogActivationSource
    private let container: ModelContainer
    private let isCurrent: @MainActor @Sendable () -> Bool
    private let capabilities: GameCatalogCapabilityState?
    private var accepted: GameCatalogSnapshot?
    /// Notified inside the ownership lock as each acceptance commits: the
    /// adopted static generation and every activation-stream subscriber.
    private var acceptanceObservers: [UUID: (GameCatalogSnapshot) -> Void] = [:]
    private let bindingObserverID = UUID()
    private var bindingObserverToken: UInt64 = 0
    #if DEBUG
    private var beforeSaveForTesting: ((ModelContext) throws -> Void)?

    func setBeforeSaveForTesting(_ hook: ((ModelContext) throws -> Void)?) {
        beforeSaveForTesting = hook
    }
    #endif

    init(source: any GameCatalogActivationSource, container: ModelContainer,
         isCurrent: @escaping @MainActor @Sendable () -> Bool = { true },
         capabilities: GameCatalogCapabilityState? = nil) {
        self.source = source; self.container = container; game = source.game
        self.isCurrent = isCurrent
        self.capabilities = capabilities
    }

    private func accept(_ snapshot: GameCatalogSnapshot,
                        timeout: CollectionWriteSerializer.Timeout = .mainThread) throws -> GameCatalogSnapshot? {
        guard isCurrent(), snapshot.catalog.game == game, snapshot.revision >= 0,
              snapshot.priceAuthority == nil || snapshot.priceAuthority?.game == game else { return nil }
        if let accepted {
            if snapshot.revision < accepted.revision { return accepted }
            if snapshot.revision == accepted.revision {
                return snapshot.catalog.generation == accepted.catalog.generation ? accepted : nil
            }
        }
        do {
            let installed = try CollectionWriteSerializer.perform(container: container, timeout: timeout) { context in
                guard CollectionStore.canInstallCatalogAdapter(snapshot.catalog, revision: snapshot.revision, for: container) else { return false }
                #if DEBUG
                try snapshot.priceAuthority?.install(in: context, beforeSave: beforeSaveForTesting)
                #else
                try snapshot.priceAuthority?.install(in: context)
                #endif
                guard CollectionStore.installCatalogAdapter(snapshot.catalog, revision: snapshot.revision,
                    priceAuthority: snapshot.priceAuthority, for: container) else { return false }
                if let next = snapshot.capabilities { capabilities?.install(next, for: game) }
                // The single generation switch: price withdrawal and collection
                // authority have committed, and the ownership lock is still
                // held, so no collection write observes a partial switch.
                accepted = snapshot
                for observer in acceptanceObservers.values { observer(snapshot) }
                return true
            }
            guard installed else { return nil }
        }
        catch CollectionStoreError.collectionBusy { throw CollectionStoreError.collectionBusy }
        catch { return nil } // No new authority or UI generation on a failed save.
        return snapshot
    }

    /// Adopts the accepted snapshot and each later one as its acceptance
    /// commits, by whichever path accepts it. Replaces an earlier adoption.
    /// A registration carrying an older binding token than the installed one
    /// arrived late and is ignored, so it can never displace a newer binding.
    func observeAcceptance(binding token: UInt64,
                           _ observer: @escaping @Sendable (GameCatalogSnapshot) -> Void) {
        guard token > bindingObserverToken else { return }
        bindingObserverToken = token
        acceptanceObservers[bindingObserverID] = observer
        if let accepted { observer(accepted) }
    }

    func currentSnapshot() async -> GameCatalogSnapshot? {
        guard isCurrent() else { return nil }
        guard let snapshot = await source.currentSnapshot() else { return accepted }
        return try? accept(snapshot)
    }

    /// Synchronous main-actor acknowledgement seam for PR 3.3+ release channels:
    /// returns `true` only once price authority withdrawal and adapter installation commit.
    func installSnapshot(
        _ snapshot: GameCatalogSnapshot,
        timeout: CollectionWriteSerializer.Timeout = .mainThread
    ) -> Bool {
        (try? accept(snapshot, timeout: timeout)) != nil
    }

    /// Delivers each acceptance that commits after this call begins, by any
    /// path (this stream's events, a launch bind, a consumer's current read or
    /// a retry), at most once per revision and never a lower one. The
    /// subscriber is registered before the first suspension, so no acceptance
    /// can fall between call and return. An acceptance that committed earlier
    /// is not replayed unless a later source event names it.
    func activationSnapshots() async -> AsyncStream<GameCatalogSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: GameCatalogSnapshot.self,
                                                            bufferingPolicy: .bufferingNewest(1))
        final class Revision { var yielded = -1 }
        let revision = Revision(), observerID = UUID()
        let publish = { (installed: GameCatalogSnapshot) in
            guard installed.revision > revision.yielded else { return }
            revision.yielded = installed.revision
            continuation.yield(installed)
        }
        acceptanceObservers[observerID] = publish
        let events = await source.activationSnapshots()
        let task = Task { @MainActor [weak self] in
            defer { self?.acceptanceObservers[observerID] = nil; continuation.finish() }
            for await snapshot in events {
                guard !Task.isCancelled, let self else { break }
                var candidate = snapshot
                while !Task.isCancelled, self.isCurrent() {
                    do {
                        // A commit publishes inside acceptance; an event the
                        // authority already holds still reports it, as before.
                        if let installed = try self.accept(candidate, timeout: .immediate) { publish(installed) }
                        break
                    } catch CollectionStoreError.collectionBusy {
                        // An import or another ownership write may outlast
                        // this event. Retain it until publication is possible,
                        // coalescing to the source's newest durable revision.
                        do { try await Task.sleep(for: .milliseconds(100)) }
                        catch { break }
                        guard !Task.isCancelled, self.isCurrent() else { break }
                        if let latest = await self.source.currentSnapshot() { candidate = latest }
                    } catch { break }
                }
            }
        }
        continuation.onTermination = { [weak self] _ in
            task.cancel()
            Task { @MainActor in self?.acceptanceObservers[observerID] = nil }
        }
        return stream
    }

    #if DEBUG
    var acceptanceObserverCountForTesting: Int { acceptanceObservers.count }
    #endif

    func refreshAtLaunch() async { await source.refreshAtLaunch() }
    func refreshOnForeground() async { await source.refreshOnForeground() }
}
