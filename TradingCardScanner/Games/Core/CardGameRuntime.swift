import Foundation
import SwiftUI
import SwiftData
import OSLog

private struct CardGameRuntimesKey: EnvironmentKey {
    static let defaultValue: CardGameRuntimeContainer? = nil
}

extension EnvironmentValues {
    var cardGameRuntimes: CardGameRuntimeContainer? {
        get { self[CardGameRuntimesKey.self] }
        set { self[CardGameRuntimesKey.self] = newValue }
    }
}

/// Existing coordinator bindings are isolated here during adapter extraction.
/// New games add catalog/browse adapters, not additional legacy binding fields.
struct LegacyCatalogBindings: Sendable {
    let pokemon: PokemonCatalogCoordinator?
    let magic: MagicCatalogCoordinator?

    init(pokemon: PokemonCatalogCoordinator? = nil, magic: MagicCatalogCoordinator? = nil) {
        self.pokemon = pokemon
        self.magic = magic
    }
}

struct CardGameRuntime: Sendable {
    let descriptor: CardGameDescriptor
    let variantPolicy: any GameVariantPolicy
    let pricing: (any GamePriceAdapter)?
    let recognizer: (any GameRecognitionAdapter)?
    let catalog: (any GameCatalogAdapter)?
    let browse: (any GameBrowseAdapter)?
    let importer: (any GameImportAdapter)?
    let priceAuthority: GameCatalogPriceAuthority?
    let activationSource: (any GameCatalogActivationSource)?
    /// Optional rollout modules may be omitted if their collection authority cannot be prepared.
    let requiresLaunchActivation: Bool
    let legacyCatalogBindings: LegacyCatalogBindings

    init(descriptor: CardGameDescriptor, variantPolicy: any GameVariantPolicy,
         pricing: (any GamePriceAdapter)? = nil,
         recognizer: (any GameRecognitionAdapter)? = nil,
         catalog: (any GameCatalogAdapter)? = nil,
         browse: (any GameBrowseAdapter)? = nil,
         importer: (any GameImportAdapter)? = nil,
         priceAuthority: GameCatalogPriceAuthority? = nil,
         activationSource: (any GameCatalogActivationSource)? = nil,
         requiresLaunchActivation: Bool = true,
         legacyCatalogBindings: LegacyCatalogBindings = .init()) {
        self.descriptor = descriptor
        self.variantPolicy = variantPolicy
        self.pricing = pricing
        self.recognizer = recognizer
        self.catalog = catalog
        self.browse = browse
        self.importer = importer
        self.priceAuthority = priceAuthority
        self.activationSource = activationSource
        self.requiresLaunchActivation = requiresLaunchActivation
        self.legacyCatalogBindings = legacyCatalogBindings
    }
}

struct CardGameRuntimeContainer: Sendable {
    enum RegistrationError: Error, Equatable {
        case duplicateGame(CardGame)
        case duplicateLegacyBinding
        case pricingGameMismatch(CardGame)
        case catalogGameMismatch(CardGame)
        case browseGameMismatch(CardGame)
        case importGameMismatch(CardGame)
        case recognitionGameMismatch(CardGame)
        case activationGameMismatch(CardGame)
    }
    private let runtimes: [CardGame: CardGameRuntime]
    let registry: CardGameRegistry
    /// Configured modules that failed preparation, distinct from disabled games.
    let unavailableGames: [CardGameDescriptor]
    /// Static price authorities that `bound(to:deferringPriceAuthorityInstall:)`
    /// left for `installDeferredPriceAuthorities` to apply after launch.
    let deferredPriceAuthorities: [GameCatalogPriceAuthority]
    private let legacyBindings: LegacyCatalogBindings
    private let pricingAdapters: GamePriceAdapterRegistry
    private let catalogAdapters: GameCatalogAdapterRegistry
    private let recognitionAdapters: GameRecognitionRegistry

    init(runtimes: [CardGameRuntime], unavailableGames: [CardGameDescriptor] = [],
         capabilityState: GameCatalogCapabilityState? = nil,
         deferredPriceAuthorities: [GameCatalogPriceAuthority] = []) throws {
        var values: [CardGame: CardGameRuntime] = [:]
        for runtime in runtimes {
            let game = runtime.descriptor.game
            guard values[game] == nil else { throw RegistrationError.duplicateGame(game) }
            guard runtime.pricing == nil || runtime.pricing?.game == game else {
                throw RegistrationError.pricingGameMismatch(game)
            }
            guard runtime.catalog == nil || runtime.catalog?.game == game else {
                throw RegistrationError.catalogGameMismatch(game)
            }
            guard runtime.browse == nil || runtime.browse?.game == game else {
                throw RegistrationError.browseGameMismatch(game)
            }
            guard runtime.importer == nil || runtime.importer?.game == game else {
                throw RegistrationError.importGameMismatch(game)
            }
            guard runtime.recognizer == nil || runtime.recognizer?.game == game else {
                throw RegistrationError.recognitionGameMismatch(game)
            }
            guard runtime.activationSource == nil || runtime.activationSource?.game == game else {
                throw RegistrationError.activationGameMismatch(game)
            }
            values[game] = runtime
        }
        let pokemonBindings = runtimes.compactMap { $0.legacyCatalogBindings.pokemon }
        let magicBindings = runtimes.compactMap { $0.legacyCatalogBindings.magic }
        guard pokemonBindings.count <= 1, magicBindings.count <= 1 else {
            throw RegistrationError.duplicateLegacyBinding
        }
        self.runtimes = values
        self.deferredPriceAuthorities = deferredPriceAuthorities
        self.unavailableGames = unavailableGames.filter { values[$0.game] == nil }
            .sorted { $0.sortOrder < $1.sortOrder }
        self.pricingAdapters = try GamePriceAdapterRegistry(adapters: runtimes.compactMap(\.pricing))
        self.catalogAdapters = try GameCatalogAdapterRegistry(adapters: runtimes.compactMap(\.catalog))
        self.recognitionAdapters = try GameRecognitionRegistry(recognizers: runtimes
            .filter { $0.descriptor.capabilities.contains(.scan) }.compactMap(\.recognizer))
        self.legacyBindings = .init(pokemon: pokemonBindings.first, magic: magicBindings.first)
        self.registry = CardGameRegistry(
            descriptors: runtimes.map(\.descriptor),
            variantPolicies: Dictionary(uniqueKeysWithValues: runtimes.map { ($0.descriptor.game, $0.variantPolicy) }),
            capabilityState: capabilityState
        )
    }

    func runtime(for game: CardGame) -> CardGameRuntime? { runtimes[game] }

    /// Bind once per authoritative storage session, before constructing consumers.
    ///
    /// With `deferringPriceAuthorityInstall`, static price-authority withdrawal
    /// is left out of binding so launch does not wait on it; the caller must
    /// then run `installDeferredPriceAuthorities` and recompute derived values
    /// if it withdrew anything.
    @MainActor
    func bound(to container: ModelContainer,
               recovering previous: Self? = nil,
               configurePricing: Bool = true,
               deferringPriceAuthorityInstall: Bool = false,
               isCurrent: @escaping @MainActor @Sendable () -> Bool = { true }) async throws -> Self {
        let interval = PerformanceSignpost.beginInterval("Launch.bind", id: PerformanceSignpost.makeID(), "")
        defer { PerformanceSignpost.endInterval("Launch.bind", interval, "") }
        guard isCurrent() else { throw PriceQuoteError.providerUnavailable }
        let storageGeneration = CollectionStorageGeneration.shared
        let token = storageGeneration.activeSession()?.container === container
            ? storageGeneration.currentToken() : nil
        let shouldContinue: StorageGenerationContinuation = token.map { storageGeneration.continuation(for: $0) } ?? { true }
        if previous == nil { configureCollectionAuthority(for: container, configurePricing: false) }
        var modules: [CardGameRuntime] = []
        var unavailable = unavailableGames
        var deferred: [GameCatalogPriceAuthority] = []
        let capabilities = previous?.registry.capabilityState ?? GameCatalogCapabilityState()
        for runtime in runtimes.values {
            guard isCurrent() else { throw CancellationError() }
            // Magic local authority accepts hosted revisions only into the
            // collection bound here, including after a storage switch.
            await runtime.legacyCatalogBindings.magic?.bindCollection(isCurrent: isCurrent,
                                                                       storageIsCurrent: shouldContinue)
            // Existing consumers retain their authorities on a retry. Only an
            // omitted module needs activation and storage binding again.
            if let existing = previous?.runtime(for: runtime.descriptor.game) {
                modules.append(existing)
                continue
            }
            let source = runtime.activationSource.map {
                CollectionAuthorizedActivationSource(source: $0, container: container, isCurrent: isCurrent,
                                                     storageIsCurrent: shouldContinue, capabilities: capabilities)
            }
            let authority: GameCatalogPriceAuthority?
            if let existing = runtime.priceAuthority {
                authority = existing
            } else if let pokemon = runtime.legacyCatalogBindings.pokemon {
                authority = await pokemon.marketPriceAuthority()
            } else {
                authority = nil
            }
            if let source, let rawSource = runtime.activationSource {
                await rawSource.bindAuthorizedSource(source)
            }
            do {
                if let source {
                    guard await source.currentSnapshot() != nil else { throw PriceQuoteError.providerUnavailable }
                } else if let authority, deferringPriceAuthorityInstall {
                    deferred.append(authority)
                } else if let authority {
                    let installer = await CatalogPriceAuthorityInstaller.makeBackground(modelContainer: container)
                    do {
                        try await installer.install(authority, shouldContinue: shouldContinue)
                    } catch CollectionStoreError.collectionBusy where runtime.requiresLaunchActivation {
                        // A busy collection must not make a required game unavailable.
                        // Its price withdrawal waits for the deferred install instead.
                        deferred.append(authority)
                    }
                    try Task.checkCancellation()
                    guard isCurrent() else { throw CancellationError() }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard isCurrent(), !runtime.requiresLaunchActivation else { throw error }
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                    .error("Optional catalog activation failed; existing games remain available")
                unavailable.append(runtime.descriptor)
                continue
            }
            let pricing: (any GamePriceAdapter)?
            if let adapter = runtime.pricing, source != nil || authority != nil {
                pricing = ActivatedGamePriceAdapter(adapter: adapter, source: source, container: container)
            } else { pricing = runtime.pricing }
            modules.append(.init(descriptor: runtime.descriptor, variantPolicy: runtime.variantPolicy,
                pricing: pricing, recognizer: runtime.recognizer, catalog: runtime.catalog, browse: runtime.browse,
                importer: runtime.importer, priceAuthority: authority, activationSource: source,
                requiresLaunchActivation: runtime.requiresLaunchActivation,
                legacyCatalogBindings: runtime.legacyCatalogBindings))
        }
        guard isCurrent() else { throw PriceQuoteError.providerUnavailable }
        let bound = try Self(runtimes: modules, unavailableGames: unavailable, capabilityState: capabilities,
                             deferredPriceAuthorities: deferred)
        if let previous, previous.registry.games(supporting: []) == bound.registry.games(supporting: []) {
            return previous
        }
        bound.configureCollectionAuthority(for: container, configurePricing: configurePricing)
        return bound
    }

    /// Applies the withdrawals binding deferred, in one serialized transaction.
    /// Returns whether any managed price was withdrawn.
    func installDeferredPriceAuthorities(container: ModelContainer,
                                         shouldContinue: @escaping StorageGenerationContinuation) async throws -> Bool {
        guard !deferredPriceAuthorities.isEmpty else { return false }
        let installer = await CatalogPriceAuthorityInstaller.makeBackground(modelContainer: container)
        return try await installer.install(deferredPriceAuthorities, shouldContinue: shouldContinue)
    }

    /// Keep listening to omitted modules so a later verified release can
    /// trigger storage binding again without requiring an app relaunch.
    func optionalCatalogRecoveryEvents(for games: Set<CardGame>) -> AsyncStream<Void> {
        let sources = runtimes.values.filter {
            games.contains($0.descriptor.game) && !$0.requiresLaunchActivation
        }.compactMap(\.activationSource)
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    for source in sources {
                        group.addTask {
                            let events = await source.activationSnapshots()
                            // Subscribe before reading to close the launch/update race.
                            if await source.currentSnapshot() != nil { continuation.yield(()) }
                            for await _ in events {
                                guard !Task.isCancelled else { break }
                                continuation.yield(())
                            }
                        }
                    }
                    await group.waitForAll()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private var legacyCollectionCorrectionGames: Set<CardGame> {
        Set(runtimes.values.filter {
            $0.legacyCatalogBindings.pokemon != nil || $0.legacyCatalogBindings.magic != nil
        }.map { $0.descriptor.game })
    }

    @MainActor
    func configureCollectionAuthority(for container: ModelContainer, configurePricing: Bool = true) {
        if configurePricing { PriceRefreshController.shared.configureGamePricing(makePriceQuoteService(), openedApp: container) }
        CollectionStore.configureGames(registry, for: container)
        CollectionStore.configureCatalogAdapters(
            catalogAdapters,
            legacyCorrectionGames: legacyCollectionCorrectionGames,
            pokemonCatalogCoordinator: legacyBindings.pokemon,
            staticPriceAuthorities: runtimes.values.filter { $0.legacyCatalogBindings.pokemon != nil }.compactMap(\.priceAuthority),
            for: container
        )
    }

    /// Keep finish-correction authority current even while the scanner is not
    /// visible. Each release revision is installed monotonically per game.
    var pokemonCatalogCoordinator: PokemonCatalogCoordinator? { legacyBindings.pokemon }

    func observeCollectionCatalogActivations(for container: ModelContainer) async {
        let sources = runtimes.values
            .filter { $0.descriptor.capabilities.contains(.collectionWrite) }
            .compactMap(\.activationSource)
        await withTaskGroup(of: Void.self) { group in
            for source in sources {
                group.addTask {
                    let updates = await source.activationSnapshots()
                    if let snapshot = await source.currentSnapshot(), snapshot.catalog.game == source.game {
                        CollectionStore.installCatalogAdapter(
                            snapshot.catalog, revision: snapshot.revision, for: container
                        )
                    }
                    for await snapshot in updates {
                        guard !Task.isCancelled else { break }
                        guard snapshot.catalog.game == source.game else { continue }
                        CollectionStore.installCatalogAdapter(
                            snapshot.catalog, revision: snapshot.revision, for: container
                        )
                    }
                }
            }
            await group.waitForAll()
        }
    }

    func makeImportAdapters() -> GameImportAdapterRegistry {
        try! .init(adapters: runtimes.values.compactMap(\.importer))
    }

    @MainActor
    func makeCollectionNormalizer() -> CollectionCatalogNormalizer {
        CollectionCatalogNormalizer(gameRegistry: registry, gameImportAdapters: makeImportAdapters(),
                                    gameActivationSources: runtimes.values.compactMap(\.activationSource),
                                    pokemonRegistry: { [coordinator = legacyBindings.pokemon] in
                                        guard let coordinator else { return .bundledSeed }
                                        await coordinator.loadPersistedOrBundled()
                                        return await coordinator.registry
                                    })
    }

    func currentImportAdapters() async -> GameImportAdapterRegistry {
        var adapters = makeImportAdapters()
        for runtime in runtimes.values {
            if let source = runtime.activationSource,
               let snapshot = await source.currentSnapshot(),
               let adapter = snapshot.importer, adapter.game == runtime.descriptor.game {
                adapters = adapters.replacing(adapter)
            }
        }
        return adapters
    }

    /// Compile-time registration occurs once for the app session. A background
    /// run names the games it needs, so it never decodes the other catalogs.
    static func preparedAppDefaults(games: Set<CardGame>? = nil) async -> Self {
        func includes(_ game: CardGame) -> Bool { games?.contains(game) ?? true }
        // Decode the independent bundled seeds side by side. `appDefaults()`
        // then finds each ready, or waits only for the one it needs next.
        // Lorcana remote authority launches from its v2 seed; decode only that.
        if includes(.lorcana) {
            #if DEBUG
            if LorcanaCatalogV2Bootstrap.launchesFromSeed() {
                Task.detached(priority: .userInitiated) { _ = LorcanaCatalogV2Seed.main }
            } else {
                Task.detached(priority: .userInitiated) { _ = LorcanaDiscoveryCatalog.bundledMarket }
            }
            #else
            Task.detached(priority: .userInitiated) { _ = LorcanaCatalogV2Seed.main }
            #endif
        }
        if includes(.yuGiOh), YuGiOhCatalogV2Bootstrap.isEnabled()
            || YuGiOhBundledLaunch.cachedManifest() == nil {
            Task.detached(priority: .userInitiated) { _ = try? YuGiOhCatalog.bundledHandle.loaded() }
        }
        // One Piece verifies a signed release of tens of megabytes, the
        // slowest seed by far. Prepare it beside the other games instead of
        // after them; registration order below is unchanged.
        var onePiece: Task<Result<CardGameRuntime?, Error>, Never>?
#if DEBUG && LOCAL_ONLY_SIGNING
        let preparesOnePieceEarly = !OnePieceCatalogBootstrap.isLocalReviewLaunch
#else
        let preparesOnePieceEarly = true
#endif
        if includes(.onePiece), preparesOnePieceEarly {
            onePiece = Task.detached(priority: .userInitiated) {
                Result { try measured(.onePiece) { try OnePieceCatalogBootstrap.configuredRuntime() } }
            }
        }
        let base = await Task.detached(priority: .userInitiated) { baseAppDefaults(games: games) }.value
        guard includes(.onePiece) else {
            return try! Self(runtimes: base.modules, unavailableGames: base.unavailable)
        }
        guard let prepared = await onePiece?.value else { return withOnePiece(base) }
        return withOnePiece(base, configuredRuntime: { try prepared.get() })
    }

    private static func measured<T>(_ game: CardGame, _ body: () throws -> T) rethrows -> T {
        let interval = PerformanceSignpost.beginInterval(
            "Launch.catalogPrepare", id: PerformanceSignpost.makeID(), "game=\(game.rawValue)"
        )
        defer { PerformanceSignpost.endInterval("Launch.catalogPrepare", interval, "game=\(game.rawValue)") }
        return try body()
    }

    static func appDefaults() -> Self {
        withOnePiece(baseAppDefaults())
    }

    /// Every requested bundled game except One Piece, in registration order.
    private static func baseAppDefaults(
        games: Set<CardGame>? = nil
    ) -> (modules: [CardGameRuntime], unavailable: [CardGameDescriptor]) {
        func includes(_ game: CardGame) -> Bool { games?.contains(game) ?? true }
        var modules: [CardGameRuntime] = []
        var unavailable: [CardGameDescriptor] = []
        if includes(.pokemon) { modules.append(measured(.pokemon) { PokemonGameRuntime().runtime }) }
        if includes(.magic) { modules.append(measured(.magic) { MagicGameRuntime().runtime }) }
        if includes(.lorcana) { registerLorcana(&modules, &unavailable) }
        if includes(.yuGiOh) { registerYuGiOh(&modules, &unavailable) }
        return (modules, unavailable)
    }

    private static func registerLorcana(_ modules: inout [CardGameRuntime], _ unavailable: inout [CardGameDescriptor]) {
        do {
            modules.append(try measured(.lorcana) {
                #if DEBUG
                try LorcanaCatalogV2Bootstrap.configuredRuntime() ?? LorcanaDiscoveryCatalog.bundledMarket.get().runtime
                #else
                guard let runtime = LorcanaCatalogV2Bootstrap.configuredRuntime() else {
                    throw LorcanaCatalogV2.LoadError.missingSeed
                }
                return runtime
                #endif
            })
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                .error("Lorcana discovery seed rejected; existing games remain available")
            unavailable.append(LorcanaDiscoveryCatalog.descriptor)
        }
    }

    private static func registerYuGiOh(_ modules: inout [CardGameRuntime], _ unavailable: inout [CardGameDescriptor]) {
        // A failed bundled Yu-Gi-Oh! load is cached with its handle; drop it so
        // this preparation (launch or an explicit retry) reads the seed again.
        YuGiOhCatalog.bundledStore.discardFailedLoad()
        do {
            let runtime = try measured(.yuGiOh) { () throws -> CardGameRuntime in
                if YuGiOhCatalogV2Bootstrap.isEnabled() {
                    let catalog = try YuGiOhCatalog.bundled.get()
                    do {
                        if let v2Runtime = try YuGiOhCatalogV2Bootstrap.configuredRuntime(bundled: catalog) {
                            return v2Runtime
                        }
                    } catch {
                        Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                            .error("Yu-Gi-Oh v2 delivery configuration rejected; falling back to the bundled catalog: \(String(describing: error), privacy: .public)")
                    }
                }
                // A normal launch registers the bundled catalog without
                // decoding it; see `YuGiOhBundledLaunch`.
                return try YuGiOhBundledLaunch.runtime()
            }
            if runtime.descriptor.capabilities.isEmpty {
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                    .error("Yu-Gi-Oh! catalog loaded with no usable capabilities; existing games remain available")
                unavailable.append(YuGiOhGameRuntime.descriptor)
            } else {
                modules.append(runtime)
            }
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                .error("Yu-Gi-Oh! seed rejected; existing games remain available: \(String(describing: error), privacy: .public)")
            unavailable.append(YuGiOhGameRuntime.descriptor)
        }
    }

    /// Appends One Piece after the base games. `configuredRuntime` defaults to
    /// preparing it here; launch passes the result it prepared concurrently.
    private static func withOnePiece(
        _ base: (modules: [CardGameRuntime], unavailable: [CardGameDescriptor]),
        configuredRuntime: () throws -> CardGameRuntime? = { try OnePieceCatalogBootstrap.configuredRuntime() }
    ) -> Self {
        var (modules, unavailable) = base
#if DEBUG && LOCAL_ONLY_SIGNING
        let arguments = ProcessInfo.processInfo.arguments
        if let route = arguments.firstIndex(of: "-ui_debug_route"), arguments.indices.contains(route + 1),
           arguments[route + 1] == "CatalogUnavailable",
           let descriptor = CardGameRegistry.standard.descriptor(for: .onePiece) {
            return try! Self(runtimes: modules, unavailableGames: [descriptor])
        }
#endif
        do {
#if DEBUG && LOCAL_ONLY_SIGNING
            if OnePieceCatalogBootstrap.isLocalReviewLaunch {
                if let module = try OnePieceCatalogBootstrap.localReviewRuntime() { modules.append(module) }
                return try! Self(runtimes: modules, unavailableGames: unavailable)
            }
#endif
            let configured = try configuredRuntime()
#if LOCAL_ONLY_SIGNING
            let module = try configured ?? OnePieceCatalogBootstrap.ownerRuntime()
#else
            let module = configured
#endif
            if let module { modules.append(module) }
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                .error("One Piece catalog configuration or seed rejected; existing games remain available")
            if let descriptor = CardGameRegistry.standard.descriptor(for: .onePiece) {
                unavailable.append(descriptor)
            }
        }
        return try! Self(runtimes: modules, unavailableGames: unavailable)
    }

    func refreshCatalogsAtLaunch(onlyGames: Set<CardGame>? = nil) async {
        await withTaskGroup(of: Void.self) { group in
            for runtime in runtimes.values {
                if let onlyGames, !onlyGames.contains(runtime.descriptor.game) { continue }
                if let source = runtime.activationSource {
                    group.addTask { await source.refreshAtLaunch() }
                }
                if let magic = runtime.legacyCatalogBindings.magic {
                    group.addTask { await magic.refreshAtLaunch() }
                }
            }
        }
    }

    func refreshCatalogsOnForeground(onlyGames: Set<CardGame>? = nil) async {
        await withTaskGroup(of: Void.self) { group in
            for runtime in runtimes.values {
                if let onlyGames, !onlyGames.contains(runtime.descriptor.game) { continue }
                if let source = runtime.activationSource {
                    group.addTask { await source.refreshOnForeground() }
                }
                if let magic = runtime.legacyCatalogBindings.magic {
                    group.addTask { await magic.refreshOnForeground() }
                }
            }
        }
    }

    @MainActor
    func makeScannerModel() -> ScannerViewModel {
        let interval = PerformanceSignpost.beginInterval("Launch.scannerModel", id: PerformanceSignpost.makeID(), "")
        defer { PerformanceSignpost.endInterval("Launch.scannerModel", interval, "") }
        let scanner = PerformanceSignpost.measureLaunch("Launch.scannerCore") { CardScanner() }
        scanner.useAdditionalRecognitionAdapters(recognitionAdapters)
        var reviewRecovery: UnresolvedScanStore?
#if DEBUG && LOCAL_ONLY_SIGNING
        if let directory = YuGiOhAcceptanceLaunch.enabled ? YuGiOhAcceptanceLaunch.storageDirectory : LorcanaReviewLaunch.isEnabled() ? LorcanaReviewLaunch.storageDirectory
            : OnePieceCatalogBootstrap.developerStorageDirectory(),
           let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            reviewRecovery = UnresolvedScanStore(fileURL: support
                .appendingPathComponent(directory).appendingPathComponent("Scanner/unresolved-scans.json"))
        }
#endif
        let model = PerformanceSignpost.measureLaunch("Launch.scannerViewModel") {
            ScannerViewModel(
                scanner: scanner,
                gameRegistry: registry,
                priceQuoteService: makePriceQuoteService(),
                catalog: makeCardCatalog(),
                gradedResolver: ScannedGradedResolver(gameRegistry: registry),
                catalogCoordinator: legacyBindings.pokemon,
                magicCatalogCoordinator: legacyBindings.magic,
                unresolvedScanStore: reviewRecovery ?? .shared
            )
        }
        model.observeCatalogActivations(runtimes.values
            .filter { $0.descriptor.capabilities.contains(.scan) }.compactMap(\.activationSource))
        return model
    }

    func makeBrowseCatalog() -> BrowseCatalog {
        BrowseCatalog(catalogCoordinator: legacyBindings.pokemon,
                      magicCatalogCoordinator: legacyBindings.magic, gameRegistry: registry,
                      gameBrowseAdapters: try! .init(adapters: runtimes.values.compactMap(\.browse)),
                      priceQuoteService: makePriceQuoteService(),
                      gameActivationSources: runtimes.values.filter {
                          $0.descriptor.capabilities.contains(.browse)
                      }.compactMap(\.activationSource))
    }

    func makePriceQuoteService() -> PriceQuoteService {
        PriceQuoteService(registry: registry, adapters: pricingAdapters, pokemonCatalogCoordinator: legacyBindings.pokemon)
    }

    func makeCardCatalog() -> CardCatalog {
        CardCatalog(magicCatalogCoordinator: legacyBindings.magic, gameCatalogAdapters: catalogAdapters)
    }
}
