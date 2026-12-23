import SwiftUI
import SwiftData
import OSLog

struct ContentView: View {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.seankeller.CardScanner",
        category: "CollectionBackfill"
    )

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var scanSummaryStore: ScanSessionSummaryStore

    /// Collection is not a tab: it is pushed from Portfolio, the screen people
    /// read their collection through. The second tab lands directly on Browse.
    private enum Tab: Hashable {
        case portfolio
        case browse
        case scan
        case pro
    }

    @State private var selectedTab: Tab
    /// These services are owned by the root but deliberately not observed here.
    /// Their child views subscribe only to the fields they render, so a price
    /// checkpoint cannot re-evaluate the complete tab tree.
    @State private var portfolio: PortfolioEngine
    @State private var priceSnapshot = PriceSnapshotStore()
    @State private var projectionStore = CollectionProjectionStore()
    @State private var setCompletionStore = CatalogSetCompletionStore()
    @State private var revisionStore = StoreRevisionStore()
    /// The root passes this app-scoped service to the small views that observe
    /// the fields they render. It must remain a plain reference here: refresh
    /// progress publishes on a one-second cadence, and observing it at the root
    /// would rebuild the whole tab tree and repeat collection projection work.
    private let refresh = PriceRefreshController.shared
    @State private var history: PortfolioHistoryStore
    @State private var writeCoordinator = DerivedStateWriteCoordinator()
    @State private var refreshCompletionSignal = PriceRefreshCompletionSignal()
    /// One catalog actor is shared by every Collection/Browse route in this
    /// app session. Its protected checklist and in-memory caches therefore do
    /// not reset when the user pushes into a set and returns.
    @State private var browseCatalog: BrowseCatalog
    /// App-scoped so a Collection push does not start another catalog pass.
    /// Held, not observed: nothing at the root renders its status.
    @State private var collectionNormalizer: CollectionCatalogNormalizer
    private let runtimes: CardGameRuntimeContainer?
    @AppStorage("usesPriceFallback") private var usesPriceFallback = false
    @State private var collectionSort: CollectionSort = .priceHighToLow
    /// The mutation observer can start before the separate launch task. Keep it
    /// behind portfolio initialization so it cannot replay a populated
    /// collection before `PortfolioEpoch` has written its baseline.
    @State private var hasStartedPortfolio = false
    @State private var refreshStatusTask: Task<Void, Never>?
    @State private var foregroundActivationTask: Task<Void, Never>?
    @State private var foregroundPriceCatchUpTask: Task<Void, Never>?
    /// Debug detail routes target the exact fixture they seed. Without this
    /// key, an existing fixture from a previous state can win the snapshot's
    /// sort order and make the screenshot appear to validate the wrong state.
    @State private var debugCardDetailCollectionKey: String?
#if DEBUG || CARD_FINISH_PERF_HARNESS
    private let debugRoute: String?
#endif

    init(
        catalogCoordinator: PokemonCatalogCoordinator,
        magicCatalogCoordinator: MagicCatalogCoordinator = MagicCatalogCoordinator()
    ) {
        self.init(browseCatalog: BrowseCatalog(catalogCoordinator: catalogCoordinator,
                                             magicCatalogCoordinator: magicCatalogCoordinator))
    }

    init(runtimes: CardGameRuntimeContainer) {
        self.init(browseCatalog: runtimes.makeBrowseCatalog(), runtimes: runtimes)
    }

    private init(browseCatalog: BrowseCatalog, runtimes: CardGameRuntimeContainer? = nil) {
        self.runtimes = runtimes
        _browseCatalog = State(initialValue: browseCatalog)
        _collectionNormalizer = State(
            initialValue: runtimes?.makeCollectionNormalizer() ?? CollectionCatalogNormalizer()
        )
#if DEBUG || CARD_FINISH_PERF_HARNESS
        let arguments = ProcessInfo.processInfo.arguments
        let routeIndex = arguments.firstIndex(of: "-ui_debug_route")
        let route = routeIndex.flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        #if DEBUG
        debugRoute = route
        #else
        // The opt-in Release harness must expose only its own route. Keeping
        // the other DEBUG routes unreachable prevents a profiling binary from
        // seeding a user's persistent collection.
        debugRoute = route == "CollectionFinishPerformance" ? route : nil
        #endif
        let initialTab: Tab
        switch debugRoute {
        case "Browse": initialTab = .browse
        // Collection routes (`collectionDebugRoutes`) also land on Portfolio,
        // which pushes Collection on launch.
        case "PortfolioToday", "PortfolioPhase3", "PortfolioMostValuable", "PortfolioContributors", "PortfolioHistory": initialTab = .portfolio
        case "WholeCardScanner", "PriceCheck", "TradeAnalyzer", "ScanChoiceCancellation", "TrustScanReceipt", "GradedLabelCapture": initialTab = .scan
        case "Pro", "ListingPhotos", "Centering", "CenteringStart", "CenteringExpanded", "CenteringOuterControls", "CenteringInnerControls", "CenteringRotation", "CenteringPrecision": initialTab = .pro
        default: initialTab = .portfolio
        }
        _selectedTab = State(initialValue: initialTab)
        // Debug routes seed exact fixtures; a last-known value from another
        // run would make their captures depend on history.
        let usesLaunchSnapshot = debugRoute == nil
#else
        _selectedTab = State(initialValue: .portfolio)
        let usesLaunchSnapshot = true
#endif
        let portfolio = PortfolioEngine(
            launchSnapshots: usesLaunchSnapshot ? .shared : nil,
            launchPresentations: usesLaunchSnapshot ? .shared : nil,
            launchStoreID: CollectionStorageGeneration.shared.currentToken()?.storeID
        )
        _portfolio = State(initialValue: portfolio)
        _history = State(initialValue: PortfolioHistoryStore(launchResult: portfolio.launchHistory))
    }

#if DEBUG && LOCAL_ONLY_SIGNING
    private func markSettingsReviewReady() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-ui_debug_ready_path"),
              arguments.indices.contains(index + 1) else { return }
        try? Data(#"{"settingsReviewReady":true}"#.utf8)
            .write(to: URL(fileURLWithPath: arguments[index + 1]), options: .atomic)
    }
#endif

    var body: some View {
        TabView(selection: $selectedTab) {
            PortfolioView(
                portfolio: portfolio,
                refresh: refresh,
                history: history,
                onRefresh: { _ = await refreshAllPrices() },
                onOpenCollectionSortedByPrice: { collectionSort = .priceHighToLow },
                onOpenScanner: { selectedTab = .scan },
                collectionDestination: { path in AnyView(collectionView(path: path)) },
                opensCollectionOnLaunch: isCollectionDebugRoute
            )
                .tabItem {
                    Label("Portfolio", systemImage: "chart.line.uptrend.xyaxis")
                }
                .tag(Tab.portfolio)

            NavigationStack {
                BrowseView(catalog: browseCatalog, releaseRailCache: .standard)
            }
                .tabItem {
                    Label("Browse", systemImage: "square.grid.2x2")
                }
                .tag(Tab.browse)

            ScannerView(browseCatalog: browseCatalog, onOpenBrowse: { selectedTab = .browse })
                // The scanner is always a camera screen; a light tab bar
                // would be the brightest thing on it.
                .toolbarColorScheme(.dark, for: .tabBar)
                .tabItem {
                    Label("Scan", systemImage: "viewfinder")
                }
                .tag(Tab.scan)

            ProView()
                .tabItem {
                    Label("Pro", systemImage: "wand.and.stars")
                }
                .tag(Tab.pro)
        }
        .environmentObject(priceSnapshot)
        .environment(\.cardGameRuntimes, runtimes)
        .environment(\.sharedBrowseCatalog, browseCatalog)
        .environment(\.catalogCopyHistory, history)
        .environment(\.sharedPortfolioEngine, portfolio)
        .environmentObject(projectionStore)
        .environmentObject(setCompletionStore)
        .environmentObject(revisionStore)
        .environment(\.cardFinishPerformancePolicy, cardFinishPerformancePolicy)
        .background(AppOpeningReadinessReporter(
            portfolio: portfolio,
            skipsPortfolio: selectedTab != .portfolio,
            holdsOpening: holdsOpeningDebugRoute
        ))
        .overlay(alignment: .top) {
            ScanSessionSummaryBanner()
                .environmentObject(scanSummaryStore)
        }
#if DEBUG || CARD_FINISH_PERF_HARNESS
        .overlay(alignment: .topLeading) {
            if isCardFinishPerformanceDebugRoute {
                CardFinishPerformanceHUD()
            }
        }
#endif
#if DEBUG
        .overlay {
            if debugRoute == "CardShareReview" {
                CardShareReviewView()
            }
#if LOCAL_ONLY_SIGNING
            if debugRoute == "PricingSettingsReview" {
                NavigationStack {
                    Form { PriceFallbackSettingsSection() }
                        .navigationTitle("Pricing Settings")
                        .navigationBarTitleDisplayMode(.inline)
                }
                .environment(\.dynamicTypeSize, ProcessInfo.processInfo.arguments.contains("large-text") ? .accessibility2 : .large)
                .onAppear { markSettingsReviewReady() }
            }
            if debugRoute == "StorageSettingsReview" {
                Group {
                    if ProcessInfo.processInfo.arguments.contains("settings") {
                        SettingsView()
                    } else {
                        NavigationStack { PrivacyAndSupportSettingsView() }
                    }
                }
                    .environment(\.dynamicTypeSize, ProcessInfo.processInfo.arguments.contains("large-text") ? .accessibility2 : .large)
                    .onAppear { markSettingsReviewReady() }
            }
            if debugRoute == "YuGiOhHistoryReview" {
                YuGiOhHistoryDebugView()
            }
            if debugRoute == "SealedAcceptance" {
                SealedBrowseAcceptanceView(runtimes: runtimes)
                    .environmentObject(projectionStore)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemBackground))
            }
#endif
            if debugRoute == "OwnedPriceReview" {
                OwnedPriceReviewView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemBackground))
            } else if debugRoute == "MagicTreatmentSlice4" {
                MagicTreatmentSlice4DebugView()
                    .environmentObject(projectionStore)
                    .environmentObject(setCompletionStore)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemBackground))
                    .ignoresSafeArea()
            } else if debugRoute == "PrintingChoice" {
                PrintingChoiceDebugView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if debugRoute == "CardCorrection" {
                CardCorrectionDebugView(catalog: browseCatalog)
            }
        }
#endif
        .task {
            guard let storageToken = launchStorageToken else { return }
            await browseCatalog.setQuoteStoreProvider(generation: {
                await CollectionStorageGeneration.shared.currentToken()
            }) { token in
                await ReferenceQuoteStore.forActiveSession(expectedToken: token)
            }
#if DEBUG || CARD_FINISH_PERF_HARNESS
            await seedDebugRouteFixtures()
#endif
            await runLaunchSequence(storageToken: storageToken)
        }
        .task {
            guard let runtimes else { return }
            await runtimes.observeCollectionCatalogActivations(for: modelContext.container)
        }
        .task {
            guard launchStorageToken != nil else { return }
            refresh.registerPortfolio(portfolio)
            refresh.registerPriceSnapshotStore(priceSnapshot)
            refresh.registerRevisionStore(revisionStore)
            refresh.registerCompletionSignal(refreshCompletionSignal)
            await priceSnapshot.bootstrap(container: modelContext.container)
        }
        .task(id: hasStartedPortfolio) {
            guard hasStartedPortfolio else { return }
            let storageGeneration = CollectionStorageGeneration.shared
            guard let storageToken = launchStorageToken else { return }
            let shouldContinue = storageGeneration.continuation(for: storageToken)
            await projectionStore.rebuild(container: modelContext.container)
            guard !Task.isCancelled, shouldContinue() else { return }
#if DEBUG && LOCAL_ONLY_SIGNING
            // Let launch migrations and the initial projection settle before
            // the acceptance route starts a scanner bulk-write interval.
            if OnePieceCatalogBootstrap.isAcceptanceLaunch() || LorcanaReviewLaunch.isEnabled() || YuGiOhAcceptanceLaunch.enabled { selectedTab = .scan }
#endif
            let report = await MagicTreatmentMigrationCoordinator.shared.runNetwork(
                in: modelContext,
                storageToken: storageToken,
                shouldContinue: shouldContinue
            )
            guard !Task.isCancelled, shouldContinue() else { return }
            // Network enrichment can add treatments or rekey rows after the
            // initial portfolio snapshot. Recompute only after the migration
            // has finished so the user never sees a half-applied result.
            if report.didChange {
                portfolio.recompute(context: modelContext)
            }
        }
        // Portfolio truth is app-scoped: scanning or importing must recompute it
        // even if Collection has never been selected in this app session. This
        // lives in its own view rather than here because deciding whether the
        // inputs changed means walking every row of several tables, and this view
        // re-renders for reasons that have nothing to do with them — most of
        // all a running refresh, which publishes progress while it runs. Down
        // there it observes only what it actually reacts to.
        .background(
            StoreRevisionMonitor(
                portfolio: portfolio,
                projectionStore: projectionStore,
                priceSnapshot: priceSnapshot,
                revisionStore: revisionStore,
                refresh: refresh,
                storageGeneration: CollectionStorageGeneration.shared,
                hasStartedPortfolio: hasStartedPortfolio,
                completionSignal: refreshCompletionSignal
            )
        )
        .background(UnverifiedReportReconciliationMonitor(coordinator: runtimes?.pokemonCatalogCoordinator))
        .background(
            StoreRevisionHistoryMonitor(
                portfolio: portfolio,
                history: history,
                hasStartedPortfolio: hasStartedPortfolio
            )
        )
        .task { await recomputeAtDayRollover() }
        .background(BrowseCatalogPreparation(catalog: browseCatalog))
        .task(id: fallbackAvailabilityTaskID) {
            guard scenePhase == .active, hasStartedPortfolio else { return }
            // This value only controls settings/status affordances. Let the
            // scene settle before projecting the collection for its count, and
            // cancel the work when a rapid phase or preference change supersedes
            // it.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, scenePhase == .active, hasStartedPortfolio else { return }
            await updateFallbackAvailability()
        }
        .onChange(of: scenePhase) { _, phase in
            PerformanceSignpost.emitEvent("App.scenePhase", "phase=\(String(describing: phase))")
            if phase == .background {
                let hadActiveRefresh = refresh.isPassInFlight
                foregroundActivationTask?.cancel()
                foregroundPriceCatchUpTask?.cancel()
                // Stop an active foreground pass before iOS suspends open
                // sockets and turns normal backgrounding into a false
                // "catalog unreachable" error. Checkpointed cards stay saved
                // and remaining overdue cards resume in background or on open.
                refresh.cancelRefresh(onlyIfOwnedBy: .foreground)
                BackgroundPriceRefresh.schedule(hasOverduePrices: hadActiveRefresh)
                return
            }
            guard phase == .active else { return }
            if portfolio.needsRecomputeForNewDay() {
                portfolio.recompute(context: modelContext)
            }
            if hasStartedPortfolio,
               let storageToken = launchStorageToken {
                foregroundActivationTask?.cancel()
                foregroundActivationTask = Task { @MainActor in
                    await handleWarmForegroundActivation(storageToken: storageToken)
                }
            }
        }
        .onDisappear {
            refreshStatusTask?.cancel()
            foregroundActivationTask?.cancel()
            foregroundPriceCatchUpTask?.cancel()
            // Real abandonment, which is the only thing that should stop a
            // pass. The `task(id:)` above deliberately does not: its identity
            // is derived from the price records the refresh itself writes.
            refresh.cancelRefresh(onlyIfOwnedBy: .foreground)
        }
        // Keep the coordinator in the outer environment so the background
        // monitor receives it as well as the tab content above it.
        .environmentObject(writeCoordinator)
    }

    private func collectionView(path: Binding<NavigationPath>) -> CollectionView {
        CollectionView(
            catalog: browseCatalog,
            runtimes: runtimes,
            history: history,
            refresh: refresh,
            completionSignal: refreshCompletionSignal,
            catalogNormalizer: collectionNormalizer,
            opensMovementDetailsOnLaunch: isMovementDebugRoute,
            opensCardDetailOnLaunch: isCardDetailDebugRoute || isCardFinishPerformanceDetailRoute,
            opensCardDetailForCollectionKey: debugCardDetailCollectionKey,
            waitsForCardDetailCollectionKey: isTrustCardDetailDebugRoute,
            onOpenScanner: { selectedTab = .scan },
            onOpenBrowse: { selectedTab = .browse },
            onRefresh: { await refreshAllPrices() },
            sort: $collectionSort,
            navigationPath: path
        )
    }

    @MainActor
    private func updateFallbackAvailability() async {
        let pending = await refresh.pendingCount(
            container: modelContext.container,
            usesPriceFallback: usesPriceFallback,
            includeImported: true
        )
        await refresh.updateFallbackAvailability(pending: pending)
    }

    private var fallbackAvailabilityTaskID: String {
        "\(scenePhase)-\(hasStartedPortfolio)-\(usesPriceFallback)"
    }

#if DEBUG || CARD_FINISH_PERF_HARNESS
    /// Routes whose screenshots inspect Collection or a card pushed from it.
    private static let collectionDebugRoutes: Set<String> = [
        "SealedArtwork", "CardMovement", "CardDetail", "TrustCardDetail", "CollectionTiles",
        "CollectionTilesLongContent", "CollectionFinishPerformance", "MagicTreatmentSlice4",
        "OwnedPriceReview",
    ]
#endif

    private var isCollectionDebugRoute: Bool {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        return Self.collectionDebugRoutes.contains(debugRoute ?? "")
#else
        return false
#endif
    }

    private var holdsOpeningDebugRoute: Bool {
#if DEBUG
        debugRoute == "Startup"
#else
        false
#endif
    }

    private var isMovementDebugRoute: Bool {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        return debugRoute == "CardMovement"
#else
        return false
#endif
    }

    private var isCardDetailDebugRoute: Bool {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        return debugRoute == "CardDetail" || debugRoute == "TrustCardDetail"
#else
        return false
#endif
    }

    private var isTrustCardDetailDebugRoute: Bool {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        return debugRoute == "TrustCardDetail"
#else
        return false
#endif
    }

    private var isCardFinishPerformanceDebugRoute: Bool {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        return debugRoute == "CollectionFinishPerformance"
#else
        return false
#endif
    }

    private var isCardFinishPerformanceDetailRoute: Bool {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        guard isCardFinishPerformanceDebugRoute else { return false }
        switch PortfolioDebugFixtures.cardFinishPerformanceScenario() {
        case .gridWithDetail, .singleDetail, .singleDetailControl:
            return true
        case .gridOnly, .nonfoilControl:
            return false
        }
#else
        return false
#endif
    }

    private var cardFinishPerformancePolicy: CardFinishPerformancePolicy {
#if DEBUG || CARD_FINISH_PERF_HARNESS
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-card-finish-policy"),
              arguments.indices.contains(index + 1) else { return .live }
        switch arguments[index + 1] {
        case "staticCollection": return .staticCollection
        case "staticAll": return .staticAll
        case "disabled": return .disabled
        default: return .live
        }
#else
        return .live
#endif
    }

    @MainActor
    private func refreshAllPrices() async -> CollectionRefreshOutcome {
        refreshStatusTask?.cancel()
        let storageGeneration = CollectionStorageGeneration.shared
        guard let storageToken = storageGeneration.currentToken() else { return .idle }
        let shouldContinue = storageGeneration.continuation(for: storageToken)
        guard let result = await MagicTreatmentMigrationCoordinator.shared.withPriceRefresh(
            in: modelContext,
            runsNetworkMigration: false,
            storageToken: storageToken,
            shouldContinue: shouldContinue,
            operation: { permit in
                let request = PriceRefreshRequest(
                    usesPriceFallback: usesPriceFallback,
                    includeImported: true,
                    forceUnsupportedRetry: false,
                    sortOldestFirst: false,
                    maximumTargetCount: nil,
                    markRecentlyCheckedIfEmpty: true,
                    gradedOnly: false,
                    intent: .manual
                )
                return await refresh.refresh(
                    request,
                    container: modelContext.container,
                    shouldContinue: shouldContinue,
                    identityRewritePermit: permit
                )
            }
        ) else {
            return .idle
        }
        guard shouldContinue() else { return .idle }

        if result.wasQueuedDuringSuspension {
            _ = await refresh.waitForQueuedRefreshesToFinish()
        }
        guard shouldContinue() else { return .idle }

        // Capture the controller's terminal facts before the root applies its
        // existing Portfolio cleanup. Collection uses this value to distinguish
        // updated, already-current, and unresolved refresh outcomes.
        let outcome = CollectionRefreshOutcome(
            status: refresh.status,
            fallbackStatus: refresh.fallbackStatus
        )
        dismissRefreshStatusLater()
        return outcome
    }

    /// Success fades; an unresolved failure does not.
    private func dismissRefreshStatusLater() {
        refreshStatusTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            refresh.dismissTransientSuccessSummary()
        }
    }

#if DEBUG || CARD_FINISH_PERF_HARNESS
    @MainActor
    private func seedDebugRouteFixtures() async {
        switch debugRoute {
        case "CollectionTiles":
            PortfolioDebugFixtures.seedTodayIfNeeded(in: modelContext)
        case "CollectionTilesLongContent":
            PortfolioDebugFixtures.seedCollectionFooter4aIfNeeded(in: modelContext)
        case "SealedArtwork":
            await seedSealedArtworkQA()
        case "CardMovement":
            PortfolioDebugFixtures.seedMovementIfNeeded(in: modelContext)
            history.range = .oneMonth
        case "CardDetail":
            PortfolioDebugFixtures.seedTodayIfNeeded(in: modelContext)
            PortfolioDebugFixtures.seedCardPriceChartIfRequested(in: modelContext)
            history.range = .oneMonth
        case "CollectionFinishPerformance":
            debugCardDetailCollectionKey = PortfolioDebugFixtures.seedCardFinishPerformance(
                in: modelContext
            )
            history.range = .oneMonth
        case "TrustCardDetail":
            debugCardDetailCollectionKey = PortfolioDebugFixtures.seedTrustProvenanceIfNeeded(
                in: modelContext,
                resolution: PortfolioDebugFixtures.debugResolution()
            )
            history.range = .oneMonth
        case "PortfolioToday", "PortfolioPhase3", "PortfolioMostValuable", "PortfolioContributors":
            PortfolioDebugFixtures.seedTodayIfNeeded(in: modelContext)
            history.range = .oneWeek
        case "PortfolioHistory":
            PortfolioDebugFixtures.seedHistoryIfNeeded(in: modelContext)
            history.range = .all
        case "PortfolioAdditions":
            PortfolioDebugFixtures.seedTodayIfNeeded(in: modelContext)
            PortfolioDebugFixtures.seedAdditionsIfNeeded(in: modelContext)
            history.range = .oneDay
        default:
            break
        }
    }
#endif

    @MainActor
    private var launchStorageToken: StorageGenerationToken? {
        let storage = CollectionStorageGeneration.shared
        guard !Task.isCancelled, storage.activeSession()?.container === modelContext.container else { return nil }
        return storage.currentToken()
    }

    private func runLaunchSequence(storageToken: StorageGenerationToken) async {
        let shouldContinue = CollectionStorageGeneration.shared.continuation(for: storageToken)
        guard !Task.isCancelled, shouldContinue() else { return }
        await backfillExistingCollectionAtLaunch(shouldContinue: shouldContinue)
        guard !Task.isCancelled, shouldContinue() else { return }
        _ = await BackgroundPriceRefresh.preemptActiveRunForForeground()
        guard !Task.isCancelled, shouldContinue() else { return }
        await refresh.preemptBackgroundPass()
        guard !Task.isCancelled, shouldContinue() else { return }
        let magicInterval = PerformanceSignpost.beginInterval("Launch.magicLocal", id: PerformanceSignpost.makeID(), "")
        _ = await MagicTreatmentMigrationCoordinator.shared.runLocal(
            in: modelContext,
            storageToken: storageToken,
            shouldContinue: shouldContinue
        )
        PerformanceSignpost.endInterval("Launch.magicLocal", magicInterval, "")
        guard !Task.isCancelled, shouldContinue() else { return }
        refresh.registerPortfolio(portfolio)
        refresh.registerPriceSnapshotStore(priceSnapshot)
        refresh.registerRevisionStore(revisionStore)
        refresh.registerCompletionSignal(refreshCompletionSignal)
        portfolio.start(context: modelContext)
        hasStartedPortfolio = true
        await installDeferredPriceAuthorities(storageToken: storageToken)
        guard !Task.isCancelled, shouldContinue() else { return }
        scheduleForegroundPriceCatchUp(storageToken: storageToken)
    }

    /// Preempts any in-flight background refresh before scheduling foreground
    /// catch-up when returning to the active scene on a warm session.
    @MainActor
    private func handleWarmForegroundActivation(storageToken: StorageGenerationToken) async {
        let shouldContinue = CollectionStorageGeneration.shared.continuation(for: storageToken)
        guard !Task.isCancelled, scenePhase == .active, shouldContinue() else { return }
        _ = await BackgroundPriceRefresh.preemptActiveRunForForeground()
        guard !Task.isCancelled, scenePhase == .active, shouldContinue() else { return }
        await refresh.preemptBackgroundPass()
        guard !Task.isCancelled, scenePhase == .active, shouldContinue() else { return }
        scheduleForegroundPriceCatchUp(storageToken: storageToken)
    }

    /// Triggers an overdue foreground price check directly once storage and
    /// pricing authorities are ready, without waiting for the revision monitor
    /// debounce or full projection rebuild.
    @MainActor
    private func scheduleForegroundPriceCatchUp(storageToken: StorageGenerationToken) {
        guard scenePhase == .active,
              !writeCoordinator.isBulkWriteInFlight,
              !refresh.isPassInFlight else { return }
        let storageGeneration = CollectionStorageGeneration.shared
        guard storageGeneration.isCurrent(storageToken) else { return }
        foregroundPriceCatchUpTask?.cancel()
        let container = modelContext.container
        let usesFallback = usesPriceFallback
        foregroundPriceCatchUpTask = Task { @MainActor in
            guard let hasStaleTargets = await refresh.hasStaleTargets(
                container: container,
                usesPriceFallback: usesFallback
            ), hasStaleTargets,
                  !Task.isCancelled,
                  scenePhase == .active,
                  !writeCoordinator.isBulkWriteInFlight,
                  !refresh.isPassInFlight,
                  storageGeneration.isCurrent(storageToken) else { return }

            let shouldContinue = storageGeneration.continuation(for: storageToken)
            let result = await MagicTreatmentMigrationCoordinator.shared.withPriceRefresh(
                in: modelContext,
                runsNetworkMigration: false,
                storageToken: storageToken,
                shouldContinue: shouldContinue,
                operation: { permit in
                    guard self.scenePhase == .active,
                          storageGeneration.isCurrent(storageToken),
                          !Task.isCancelled else {
                        return PriceRefreshResult(didRun: false, targetBuildFailed: false)
                    }
                    let request = PriceRefreshRequest(
                        usesPriceFallback: usesFallback,
                        includeImported: true,
                        forceUnsupportedRetry: false,
                        sortOldestFirst: true,
                        maximumTargetCount: nil,
                        markRecentlyCheckedIfEmpty: false,
                        gradedOnly: false
                    )
                    return await refresh.refresh(
                        request,
                        container: container,
                        shouldContinue: shouldContinue,
                        owner: .foreground,
                        identityRewritePermit: permit
                    )
                }
            )
            if let result, result.didRun, storageGeneration.isCurrent(storageToken) {
                refresh.dismissTransientSuccessSummary()
            }
        }
    }

    /// The launch history backfill must finish before portfolio replay begins.
    /// Wait on a detached task so a long ownership write cannot block the main
    /// thread, and report persistent store failures instead of silently
    /// skipping this one-time migration.
    @MainActor
    private func backfillExistingCollectionAtLaunch(shouldContinue: @escaping StorageGenerationContinuation) async {
        let container = modelContext.container
        runtimes?.configureCollectionAuthority(for: container)
        // Portfolio startup waits on this check, so it is launch-critical work
        // rather than background maintenance.
        let interval = PerformanceSignpost.beginInterval("Launch.backfill", id: PerformanceSignpost.makeID(), "")
        defer { PerformanceSignpost.endInterval("Launch.backfill", interval, "") }
        do {
            let backfill = Task.detached(priority: .userInitiated) {
                // Almost every launch has nothing to backfill. Answer that from
                // a read context so launch never queues for the write lock
                // behind an unrelated writer just to learn it had no work.
                let readContext = ModelContext(container)
                if (try? CollectionStore(context: readContext).existingCollectionBackfillIsCurrent()) == true {
                    return
                }
                try CollectionWriteSerializer.perform(
                    container: container,
                    timeout: .wait
                ) { context in
                    guard !Task.isCancelled, shouldContinue() else { throw CancellationError() }
                    try CollectionStore(context: context).backfillExistingCollectionIfNeeded {
                        !Task.isCancelled && shouldContinue()
                    }
                }
            }
            try await withTaskCancellationHandler {
                try await backfill.value
            } onCancel: {
                backfill.cancel()
            }
        } catch is CancellationError {
            return
        } catch {
            Self.logger.error(
                "Launch collection-history backfill failed: \(error.localizedDescription, privacy: .private)"
            )
        }
    }

    /// Launch binding leaves static catalog price withdrawal to this point so
    /// the collection opens sooner. Apply it now, and recompute if it withdrew
    /// a price the first summary could have counted. A lazily registered
    /// catalog is decoded here, off the main thread, only when the collection
    /// holds managed prices for that game.
    @MainActor
    private func installDeferredPriceAuthorities(storageToken: StorageGenerationToken) async {
        guard let runtimes, !runtimes.deferredPriceAuthorities.isEmpty else { return }
        let shouldContinue = CollectionStorageGeneration.shared.continuation(for: storageToken)
        do {
            let withdrew = try await runtimes.installDeferredPriceAuthorities(
                container: modelContext.container,
                shouldContinue: shouldContinue
            )
            guard withdrew, !Task.isCancelled, shouldContinue() else { return }
            portfolio.recompute(context: modelContext)
        } catch is CancellationError {
            return
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap").error(
                "Deferred catalog price withdrawal failed: \(error.localizedDescription, privacy: .private)"
            )
        }
    }

    @MainActor
    private func recomputeAtDayRollover() async {
        while !Task.isCancelled {
            let timeZone = PortfolioCalendar.pinnedTimeZone() ?? .current
            let today = PortfolioCalendar.day(containing: .now, in: timeZone)
            let next = PortfolioCalendar.boundary(afterDay: today, in: timeZone)
            try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow + 0.5)))
            guard !Task.isCancelled else { return }
            portfolio.recompute(context: modelContext)
        }
    }

#if DEBUG || CARD_FINISH_PERF_HARNESS
    @MainActor
    private func seedSealedArtworkQA() async {
        let container = modelContext.container
        let artworkURL = URL(
            string: "https://tcgplayer-cdn.tcgplayer.com/product/98580_400w.jpg"
        )
        try? await CollectionExclusiveWrites.withPriceIdentityExclusivity {
            try CollectionWriteSerializer.perform(
                container: container,
                timeout: .mainThread
            ) { context in
                let store = CollectionStore(context: context)
                _ = try store.addSealed(
                    SealedProductSummary(
                        id: "ui-artwork-product",
                        name: "Legendary Treasures Booster Box",
                        setName: "Legendary Treasures",
                        variantID: "ui-artwork-variant",
                        marketPriceUSD: 18_750,
                        updatedAt: .now,
                        imageURL: artworkURL
                    ),
                    game: .pokemon
                )

                let unavailable = try store.addSealed(
                    SealedProductSummary(
                        id: "ui-no-artwork-product",
                        name: "Provider Artwork Missing",
                        setName: "Artwork Diagnostics",
                        variantID: "ui-no-artwork-variant",
                        marketPriceUSD: 25,
                        updatedAt: .now,
                        imageURL: nil
                    ),
                    game: .pokemon
                )
                guard let row = store.card(forKey: unavailable.collectionKey) else { return }
                CollectionCatalogNormalizer.recordCatalogMetadataCheck(on: row, at: .now)
                try context.save()
            }
        }
    }
#endif
}

/// Prepares the browse catalogs once the opening has handed off, so their
/// decoding does not compete with the launch path. Content cannot be touched
/// before the handoff, and a fallback releases preparation if it never comes.
/// Only this small view observes the opening model.
private struct BrowseCatalogPreparation: View {
    @EnvironmentObject private var opening: AppOpeningModel
    @Environment(\.scenePhase) private var scenePhase
    let catalog: BrowseCatalog
    @State private var released = false

    var body: some View {
        Color.clear
            .onChange(of: opening.handoff, initial: true) { _, handoff in
                if handoff { released = true }
            }
            .task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                released = true
            }
            .task(id: "\(scenePhase)-\(released)") {
                if scenePhase == .active {
                    guard released else { return }
                    await catalog.prepareCatalog()
                } else {
                    await catalog.suspendCatalogRefresh()
                }
            }
    }
}

/// Legacy input-observer implementation removed in favour of the single
/// store-driven `StoreRevisionMonitor` in `Services/StoreRevisionMonitor.swift`.
