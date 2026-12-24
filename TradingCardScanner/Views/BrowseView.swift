import Combine
import ImageIO
import OSLog
import SwiftData
import SwiftUI
import UIKit

private struct CatalogSetNavigationKey: EnvironmentKey {
    static let defaultValue: (CatalogSet) -> Void = { _ in }
}

private extension EnvironmentValues {
    var openCatalogSet: (CatalogSet) -> Void {
        get { self[CatalogSetNavigationKey.self] }
        set { self[CatalogSetNavigationKey.self] = newValue }
    }
}

struct CatalogSealedSearchMatch: Identifiable, Equatable {
    let game: CardGame
    let product: SealedProductSummary

    var id: String { "\(game.rawValue):\(product.id):\(product.variantID ?? "")" }
}

@MainActor
final class BrowseViewModel: ObservableObject {
    struct Lane {
        var cards: [CatalogCardSummary] = []
        var cursor: String?
        var isLoading = false
        var error: String?
        var paginationRevision: UInt = 0
        var visitedCursors: Set<String> = []

        var paginationKey: String { "\(paginationRevision)|\(cursor ?? "")" }
    }

    @Published var searchText = "" { didSet { scheduleSearch() } }
    @Published var selectedGame: CardGame? { didSet { scheduleSearch() } }
    @Published var selectedSets: Set<CatalogSetID> = [] { didSet { scheduleSearch() } }
    @Published var selectedResultKind: CatalogResultKind? { didSet { scheduleSearch() } }
    @Published private(set) var sets: [CardGame: [CatalogSet]] = [:]
    @Published private(set) var catalogRevision = 0
    @Published private(set) var setErrors: [CardGame: String] = [:]
    @Published private(set) var lanes: [CardGame: Lane] = [:]
    @Published private(set) var searchResults: [CatalogSearchResult] = []
    @Published private(set) var isLoadingSearchFirstPages = false

    let catalog: any BrowseCatalogProviding
    var gameRegistry: CardGameRegistry { catalog.gameRegistry }
    let sealedModel: SealedBrowseModel
    private let includesSealedProducts: Bool
    private var searchTask: Task<Void, Never>?
    private var searchResultsRefreshTask: Task<Void, Never>?
    private var searchIsSuspended = false
    private var needsSearchOnResume = false
    private var cardGamesToResume: [CardGame]?
    private var generation = UUID()
    private var setLoadIDs: [CardGame: UUID] = [:]
    private var catalogUpdateSequence: UInt64?
    private var sealedModelCancellable: AnyCancellable? = nil
    private let releaseRailCache: CatalogReleaseRailCache?
    /// The rail last shown with complete directories, read once so the next
    /// visit can present it before the directories finish rebuilding.
    private(set) var cachedReleaseRailSets: [CatalogSet]

    init(
        catalog: any BrowseCatalogProviding = BrowseCatalog(),
        sealedModel: SealedBrowseModel? = nil,
        initialGame: CardGame? = nil,
        includesSealedProducts: Bool = true,
        releaseRailCache: CatalogReleaseRailCache? = nil
    ) {
        self.catalog = catalog
        self.includesSealedProducts = includesSealedProducts
        self.releaseRailCache = releaseRailCache
        cachedReleaseRailSets = releaseRailCache?.load() ?? []
        let sealedModel = sealedModel ?? SealedBrowseModel(transport: JustTCGTransport.shared, gameRegistry: catalog.gameRegistry)
        self.sealedModel = sealedModel
        self.selectedGame = initialGame
        self.sealedModelCancellable = sealedModel.objectWillChange.sink { [weak self] _ in
            guard let self else { return }
            self.objectWillChange.send()
            self.scheduleSearchResultsRefresh()
        }
        recomputeSearchResults()
    }

    var normalizedQuery: String { CardNameSearch.normalize(searchText) }
    private var providerQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isSearching: Bool { !normalizedQuery.isEmpty }
    var canSearch: Bool { normalizedQuery.count >= 2 || !queryCardGames.isEmpty }

    var searchGames: [CardGame] {
        selectedGame.map { [$0] } ?? gameRegistry.games(supporting: .browse)
    }

    var cardSearchGames: [CardGame] {
        guard selectedResultKind != .sealed else { return [] }
        guard selectedGame == nil, !selectedSets.isEmpty else { return searchGames }
        return searchGames.filter { game in selectedSets.contains { $0.game == game } }
    }

    var matchingSets: [CatalogSet] {
        let query = normalizedQuery
        guard selectedResultKind != .sealed, query.count >= 2 else { return [] }
        let candidateSets = cardSearchGames.flatMap { game -> [CatalogSet] in
            let gameSets = sets[game] ?? []
            let selectedForGame = effectiveSetIDs(for: game)
            guard !selectedForGame.isEmpty else { return gameSets }
            return gameSets.filter { selectedForGame.contains($0.catalogID) }
        }
        return CatalogSetOrdering.newestFirst(candidateSets).filter {
            CardNameSearch.normalize($0.name).contains(query)
                || CardNameSearch.normalize($0.code) == query
        }
    }

    var matchingSealedProducts: [CatalogSealedSearchMatch] {
        guard selectedResultKind != .card, includesSealedProducts, normalizedQuery.count >= 2 else {
            return []
        }
        return searchGames.filter { sealedLaneIsRequested(for: $0) }.flatMap { game in
            (sealedModel.searchLanes[game]?.products ?? []).map {
                CatalogSealedSearchMatch(game: game, product: $0)
            }
        }
    }

    var orderedCardSearchSummaries: [CatalogCardSummary] {
        let laneCards = cardSearchGames.compactMap { game -> [CatalogCardSummary]? in
            let cards = lanes[game]?.cards ?? []
            return cards.isEmpty ? nil : cards
        }
        guard !laneCards.isEmpty else { return [] }
        if laneCards.count == 1 {
            return deduplicated(laneCards[0])
        }
        let query = normalizedQuery
        struct RankedSummary {
            let bucket: Int
            let gameOrderIndex: Int
            let laneIndex: Int
            let card: CatalogCardSummary
        }
        let ranked = laneCards.enumerated().flatMap { laneIndex, cards in
            cards.enumerated().map { gameOrderIndex, card in
                RankedSummary(
                    bucket: CatalogSearchResultRanking.relevance(of: card.name, query: query),
                    gameOrderIndex: gameOrderIndex,
                    laneIndex: laneIndex,
                    card: card
                )
            }
        }.sorted { lhs, rhs in
            if lhs.bucket != rhs.bucket { return lhs.bucket < rhs.bucket }
            if lhs.gameOrderIndex != rhs.gameOrderIndex { return lhs.gameOrderIndex < rhs.gameOrderIndex }
            return lhs.laneIndex < rhs.laneIndex
        }
        return deduplicated(ranked.map(\.card))
    }

    private var queryCardGames: [CardGame] {
        let query = normalizedQuery
        return cardSearchGames.filter { CatalogCardSearchQuery.isEligible(query, for: $0) }
    }

    /// A single deterministic stream assembled from the independently paged
    /// card and sealed lanes. It is refreshed when either lane family changes,
    /// so a render does not sort the same provider pages more than once.
    private func recomputeSearchResults() {
        let cardResults = cardSearchGames.flatMap { game in
            (lanes[game]?.cards ?? []).map(CatalogSearchResult.card)
        }
        let sealedResults = searchGames.filter { sealedLaneIsRequested(for: $0) }.flatMap { game in
            (sealedModel.searchLanes[game]?.products ?? []).map {
                CatalogSearchResult.sealed(game: game, product: $0)
            }
        }
        let updated = CatalogSearchResultRanking.sorted(
            cardResults + sealedResults,
            query: normalizedQuery
        )
        if searchResults != updated {
            searchResults = updated
        }
    }

    private func scheduleSearchResultsRefresh() {
        searchResultsRefreshTask?.cancel()
        guard !searchIsSuspended else { return }
        searchResultsRefreshTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            self.recomputeSearchResults()
        }
    }

    var searchState: CatalogSearchState {
        guard canSearch else { return .idle }
        let games = searchGames
        var statuses: [CatalogSearchLaneStatus] = queryCardGames.map { game in
            guard let lane = lanes[game] else {
                return CatalogSearchLaneStatus(isLoading: true)
            }
            return CatalogSearchLaneStatus(
                isLoading: lane.isLoading,
                error: lane.error
            )
        }

        let sealedWasSkipped = selectedResultKind != .card && normalizedQuery.count >= 2
            && includesSealedProducts && games.contains {
            gameRegistry.supports($0, .sealed) && !sealedModel.isConfigured(for: $0)
                && !sealedLaneIsRequested(for: $0)
        }
        for game in games where sealedLaneIsRequested(for: game) {
            if let lane = sealedModel.searchLanes[game] {
                statuses.append(
                    CatalogSearchLaneStatus(
                        isLoading: lane.isLoading,
                        error: lane.error
                    )
                )
            } else {
                statuses.append(CatalogSearchLaneStatus(isLoading: true))
            }
        }

        return CatalogSearchState.reduce(
            resultCount: searchResults.count,
            lanes: statuses,
            sealedWasSkippedForMissingCredentials: sealedWasSkipped,
            hasContinuation: hasSearchPagination
        )
    }

    var hasSearchPagination: Bool {
        guard canSearch else { return false }
        return searchGames.contains { game in
            if cardSearchGames.contains(game), let lane = lanes[game], lane.cursor != nil, lane.error == nil {
                return true
            }
            if sealedLaneIsRequested(for: game),
               let lane = sealedModel.searchLanes[game],
               lane.nextOffset != nil,
               lane.error == nil {
                return true
            }
            return false
        }
    }

    /// Preserve completed results across a detail push or tab change, while
    /// preventing hidden searches from retaining the screen and spending quota.
    func suspendSearch() {
        guard !searchIsSuspended else { return }
        searchIsSuspended = true
        needsSearchOnResume = searchTask != nil && canSearch
        cardGamesToResume = needsSearchOnResume
            ? queryCardGames.filter { lanes[$0]?.isLoading != false }
            : nil
        searchTask?.cancel()
        searchTask = nil
        isLoadingSearchFirstPages = false
        searchResultsRefreshTask?.cancel()
        generation = UUID()
        for (game, var lane) in lanes where lane.isLoading {
            lane.isLoading = false
            lanes[game] = lane
        }
        sealedModel.cancelSearchRequests()
        recomputeSearchResults()
    }

    func resumeSearch() {
        searchIsSuspended = false
        guard needsSearchOnResume else { return }
        needsSearchOnResume = false
        guard canSearch else { return }
        let query = providerQuery
        let token = generation
        let cardGames = (cardGamesToResume ?? queryCardGames).filter { queryCardGames.contains($0) }
        cardGamesToResume = nil
        for game in cardGames { lanes[game] = Lane(isLoading: true) }
        isLoadingSearchFirstPages = true
        searchTask = Task { [weak self] in
            guard !Task.isCancelled, let self, self.generation == token else { return }
            await self.runSearch(query: query, token: token, cardGames: cardGames)
            self.finishFirstPages(token)
        }
    }

    /// Records the live rail only when it differs from what was cached, so an
    /// unchanged catalog costs no write. The returned task completes after
    /// the background cache write.
    @discardableResult
    func rememberReleaseRail(_ rail: [CatalogSet]) -> Task<Void, Never>? {
        guard let releaseRailCache, rail != cachedReleaseRailSets else { return nil }
        cachedReleaseRailSets = rail
        return Task.detached(priority: .utility) { releaseRailCache.store(rail) }
    }

    var availableCompletionSets: [CatalogSet] {
        gameRegistry.games(supporting: .browse).flatMap { sets[$0] ?? [] }
    }

    func loadSets() async {
        await loadSetDirectories(gameRegistry.games(supporting: .browse).filter { sets[$0] == nil })
    }

    private func loadSetDirectories(_ games: [CardGame]) async {
        let requests = games.map { game in
            let id = UUID()
            setLoadIDs[game] = id
            setErrors[game] = nil
            return (game, id)
        }
        await withTaskGroup(of: (CardGame, UUID, [CatalogSet]?, String?).self) { group in
            for (game, id) in requests {
                group.addTask { [catalog] in
                    let interval = PerformanceSignpost.beginInterval("Browse.directory", id: PerformanceSignpost.makeID(), game.rawValue)
                    defer { PerformanceSignpost.endInterval("Browse.directory", interval, game.rawValue) }
                    do { return (game, id, try await catalog.sets(for: game), nil) }
                    catch is CancellationError { return (game, id, nil, nil) }
                    catch { return (game, id, nil, error.localizedDescription) }
                }
            }
            for await (game, id, directory, error) in group {
                guard !Task.isCancelled else { group.cancelAll(); return }
                guard setLoadIDs[game] == id else { continue }
                if let directory { sets[game] = directory }
                setErrors[game] = error
            }
        }
    }

    func observeCatalogUpdates() async {
        let (updates, baseline) = await catalog.catalogUpdates(after: catalogUpdateSequence)
        guard !Task.isCancelled else { return }
        if catalogUpdateSequence == nil { catalogUpdateSequence = baseline }
        for await update in updates {
            guard !Task.isCancelled else { return }
            let affectedGames = gameRegistry.games(supporting: .browse).filter { update.affects(game: $0) }
            guard !affectedGames.isEmpty else {
                catalogUpdateSequence = update.sequence ?? catalogUpdateSequence
                continue
            }
            let previousDirectories = sets
            await loadSetDirectories(affectedGames)
            guard !Task.isCancelled else { return }
            catalogRevision += 1
            let available = Set(sets.values.flatMap { $0.map(\.catalogID) })
            let retainedSelection = selectedSets.intersection(available)
            if retainedSelection != selectedSets {
                selectedSets = retainedSelection
            } else if queryCardGames.contains(where: { game in
                affectedGames.contains(game) && shouldRestartSearch(for: update, game: game,
                    previousDirectory: previousDirectories[game] ?? [])
            }) {
                // Invalidate previous-generation rows/cursors even when the query
                // and selected sets did not change. Existing debounce coalesces
                // successive checklist/catalog publications.
                scheduleSearch()
            } else {
                recomputeSearchResults()
            }
            catalogUpdateSequence = update.sequence ?? catalogUpdateSequence
        }
    }

    private func shouldRestartSearch(
        for update: BrowseCatalogUpdate, game: CardGame, previousDirectory: [CatalogSet]
    ) -> Bool {
        guard update.providerSetID != nil else { return true }
        let selected = effectiveSetIDs(for: game)
        if !selected.isEmpty {
            return selected.contains { update.affects(game: game, providerSetID: $0.providerID) }
        }
        let previousIDs = Set(previousDirectory.map(\.catalogID))
        let currentIDs = Set((sets[game] ?? []).map(\.catalogID))
        // A checklist can gain a match without changing the directory. Its
        // new matches can also move the boundary of an existing offset page.
        let changedPokemonChecklist = game == .pokemon && (previousIDs.union(currentIDs)).contains {
            update.affects(game: game, providerSetID: $0.providerID)
        }
        return previousIDs != currentIDs || changedPokemonChecklist || lanes[game]?.isLoading == true
            || lanes[game]?.cards.contains { update.affects(game: game, providerSetID: $0.setID.providerID) } == true
    }

    func retrySets(_ game: CardGame) async {
        await loadSetDirectories([game])
    }

    func loadMore(_ game: CardGame) async {
        let requestedQuery = providerQuery
        let requestedGeneration = generation
        let requestedSetIDs = effectiveSetIDs(for: game)
        guard !Task.isCancelled, !searchIsSuspended, queryCardGames.contains(game),
              var lane = lanes[game],
              let cursor = lane.cursor,
              !lane.isLoading, lane.error == nil else { return }
        lane.isLoading = true
        lanes[game] = lane
        defer {
            if generation == requestedGeneration,
               var currentLane = lanes[game] {
                currentLane.isLoading = false
                // Wake a replacement footer that appeared while cancellation
                // was still settling; the cancelled page keeps its cursor.
                if Task.isCancelled { currentLane.paginationRevision &+= 1 }
                lanes[game] = currentLane
            }
        }
        do {
            let page = try await catalog.searchCards(
                named: requestedQuery,
                game: game,
                setIDs: requestedSetIDs,
                cursor: cursor
            )
            guard !Task.isCancelled, generation == requestedGeneration,
                  providerQuery == requestedQuery,
                  var currentLane = lanes[game],
                  currentLane.cursor == cursor else { return }
            currentLane.visitedCursors.insert(cursor)
            if let next = page.nextCursor, currentLane.visitedCursors.contains(next) {
                throw BrowseCatalogError.badResponse
            }
            currentLane.cards = deduplicated(currentLane.cards + page.items)
            currentLane.cursor = page.nextCursor
            currentLane.error = nil
            lanes[game] = currentLane
            recomputeSearchResults()
        } catch {
            guard generation == requestedGeneration,
                  providerQuery == requestedQuery,
                  var currentLane = lanes[game],
                  currentLane.cursor == cursor else { return }
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                return
            }
            currentLane.error = error.localizedDescription
            lanes[game] = currentLane
            return
        }
    }

    func loadMoreSealed(_ game: CardGame) async {
        guard !Task.isCancelled, !searchIsSuspended,
              searchGames.contains(game), sealedLaneIsRequested(for: game),
              sealedModel.searchLanes[game]?.error == nil else { return }
        await sealedModel.loadMoreSearch(game: game, query: providerQuery)
    }

    func retrySearch() {
        scheduleSearch()
    }

    func continueSearch() async {
        let token = generation
        for game in searchGames {
            guard !Task.isCancelled, generation == token else { return }
            await loadMore(game)
            guard !Task.isCancelled, generation == token else { return }
            await loadMoreSealed(game)
        }
    }

    /// The automatic footer may be unwinding a cancelled fetch when the user
    /// switches to an explicit full sort. Let it release the lane first.
    func waitForSearchPagination() async throws {
        let token = generation
        while generation == token, !searchIsSuspended, searchGames.contains(where: { game in
            (lanes[game]?.cursor != nil && lanes[game]?.isLoading == true)
                || (sealedLaneIsRequested(for: game) && sealedModel.searchLanes[game]?.nextOffset != nil
                    && sealedModel.searchLanes[game]?.isLoading == true)
        }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard generation == token, !searchIsSuspended else { throw CancellationError() }
    }

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = nil
        cardGamesToResume = nil
        needsSearchOnResume = false
        generation = UUID()
        let token = generation
        let query = providerQuery
        isLoadingSearchFirstPages = canSearch && !searchIsSuspended
        guard canSearch else {
            lanes = [:]
            sealedModel.clearSearch()
            recomputeSearchResults()
            return
        }
        // A new query, game, or card-set filter invalidates both result
        // families immediately. The debounce then repopulates only the lanes
        // for the current selection.
        lanes = [:]
        sealedModel.clearSearch()
        recomputeSearchResults()
        needsSearchOnResume = searchIsSuspended
        guard !searchIsSuspended else { return }
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, self.generation == token else { return }
            await self.runSearch(query: query, token: token)
            self.finishFirstPages(token)
        }
    }

    private func finishFirstPages(_ token: UUID) {
        guard generation == token else { return }
        searchTask = nil
        isLoadingSearchFirstPages = false
    }

    private func runSearch(query: String, token: UUID, cardGames: [CardGame]? = nil) async {
        let selectedGames = searchGames
        let eligible = queryCardGames
        let games = (cardGames ?? eligible).filter { eligible.contains($0) }
        for game in games { lanes[game] = Lane(isLoading: true) }
        for game in gameRegistry.games(supporting: .browse) where !cardSearchGames.contains(game) { lanes[game] = nil }
        recomputeSearchResults()

        // Own and join the workers explicitly. Device Browse crashes reached
        // AsyncTask.completeFuture while the nested search groups completed;
        // keep their lifetimes independent of an async-let stack frame.
        let cardSearch = Task { await searchCardLanes(games: games, query: query, token: token) }
        await withTaskCancellationHandler {
            if selectedResultKind != .card && includesSealedProducts && normalizedQuery.count >= 2 {
                await sealedModel.search(query: query,
                                         games: selectedGames.filter { gameRegistry.supports($0, .sealed) })
            }
            await cardSearch.value
        } onCancel: {
            cardSearch.cancel()
        }
    }

    private func sealedLaneIsRequested(for game: CardGame) -> Bool {
        selectedResultKind != .card && normalizedQuery.count >= 2 && includesSealedProducts && gameRegistry.supports(game, .sealed)
            && (sealedModel.isConfigured(for: game) || !(sealedModel.searchLanes[game]?.products.isEmpty ?? true))
    }

    private func searchCardLanes(games: [CardGame], query: String, token: UUID) async {
        let tasks = games.map { game in
            let catalog = catalog
            let setIDs = effectiveSetIDs(for: game)
            return Task { @MainActor [weak self] in
                guard !Task.isCancelled else { return }
                let result: Result<CatalogPage<CatalogCardSummary>, Error>
                do {
                    result = .success(try await catalog.searchCards(
                        named: query, game: game, setIDs: setIDs, cursor: nil
                    ))
                } catch {
                    result = .failure(error)
                }
                guard !Task.isCancelled, let self, self.generation == token else { return }
                switch result {
                case let .success(page):
                    self.lanes[game] = Lane(cards: self.deduplicated(page.items), cursor: page.nextCursor)
                case let .failure(error):
                    self.lanes[game] = Lane(error: error.localizedDescription)
                }
                self.recomputeSearchResults()
            }
        }
        await withTaskCancellationHandler {
            for task in tasks { await task.value }
        } onCancel: {
            for task in tasks { task.cancel() }
        }
    }

    private func effectiveSetIDs(for game: CardGame) -> Set<CatalogSetID> {
        Set(selectedSets.filter { $0.game == game })
    }

    private func deduplicated(_ cards: [CatalogCardSummary]) -> [CatalogCardSummary] {
        var seen: Set<String> = []
        return cards.filter { seen.insert($0.id).inserted }
    }
}

struct BrowseView: View {
    private static let pokemonReleaseOrderBackfillVersionKey =
        "browse.pokemonReleaseOrderBackfillVersion"
    private static let pokemonReleaseOrderBackfillVersion = 1

    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.displayScale) private var displayScale
    @EnvironmentObject private var projectionStore: CollectionProjectionStore
    @EnvironmentObject private var setCompletionStore: CatalogSetCompletionStore
    let catalog: any BrowseCatalogProviding
    private let recoveryGame: CardGame?
    @StateObject private var model: BrowseViewModel
    @StateObject private var editorialStore: EditorialStore
    private struct SettingsPresentation: Identifiable {
        let id = UUID()
        let category: SettingsCategory?
    }

    @State private var showsSetFilter = false
    /// Finish, treatment, print run, illustrator, ownership and price filters
    /// for one chosen game. Sets stay in the model's `selectedSets`.
    @State private var rootCardFilters = CatalogBrowseFilters.none
    @State private var showsRootCardFilters = false
    @State private var showsGamePicker = false
    @State private var showsFinishPicker = false
    @State private var filteredSetDestination: CatalogSet?
    @State private var showsResultKindSheet = false
    @State private var rootFacets = CatalogBrowseFacets()
    @State private var rootChecklistFinishes: [PhysicalVariant] = []
    @State private var settingsPresentation: SettingsPresentation?
    @State private var selectedSearchSet: CatalogSet?
    @State private var rootSort = CatalogBrowseSort.recommended
    @State private var rootQuotes: [String: CatalogBrowseQuote] = [:]
    @State private var rootPriceCandidates: [CatalogCardSummary] = []
    @State private var rootPriceQueue = CatalogVisiblePriceQueue()
    @State private var rootPriceScope = UUID()
    @State private var rootPriceRevision = 0
    @State private var rootPriceRetry = 0
    @State private var isLoadingRootPrices = false
    @State private var activeRootPriceLoad: UUID?
    @State private var rootResultRows: [CatalogBrowsePresentation.Row] = []
    @State private var rootPresentedCards: [CatalogCardSummary] = []
    @State private var rootPresentedSort = CatalogBrowseSort.recommended
    @State private var rootPresentedPriceRevision = 0
    @State private var gameQueries: [CardGame: CatalogGameBrowseQuery] = [:]
    @State private var selectedReleaseSetID: String?
    @State private var frozenGameOrder: [CardGame]?
    @State private var containerWidth: CGFloat = 402
    @FocusState private var searchFocused: Bool
    @AppStorage("pokemonMasterSetTier") private var masterSetTier: PokemonMasterSetTier = .standard
    @ScaledMetric(relativeTo: .largeTitle) private var mastheadTitleSize: CGFloat = 32
    @ScaledMetric(relativeTo: .title) private var gamesHeadingSize: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var searchFontSize: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var searchIconSize: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var scaledBarIconSize: CGFloat = 20
    /// Like the system's bar buttons, these stop growing before they outgrow
    /// their 48 pt targets and overlap.
    private var gearIconSize: CGFloat { min(scaledBarIconSize, 28) }

    init(
        catalog: any BrowseCatalogProviding = BrowseCatalog(),
        recoveryGame: CardGame? = nil,
        releaseRailCache: CatalogReleaseRailCache? = nil,
        editorialStore: EditorialStore = .shared
    ) {
        var selectedCatalog = catalog
        var selectedRailCache = releaseRailCache
#if DEBUG
        if Self.isMissingArtworkReview {
            selectedCatalog = BrowseMissingArtworkCatalog()
            selectedRailCache = nil
        }
#endif
        self.catalog = selectedCatalog
        self.recoveryGame = recoveryGame
        _editorialStore = StateObject(wrappedValue: editorialStore)
        _model = StateObject(wrappedValue: BrowseViewModel(catalog: selectedCatalog,
                                                         initialGame: recoveryGame,
                                                         includesSealedProducts: recoveryGame == nil,
                                                         releaseRailCache: selectedRailCache))
    }

#if DEBUG
    private static var isMissingArtworkReview: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-ui_debug_state"), arguments.indices.contains(index + 1)
        else { return false }
        return arguments[index + 1] == "ArtworkUnavailable"
    }
#endif

    private var landingStyle: BrowseLandingStyle {
        BrowseLandingStyle(
            colorScheme: colorScheme,
            contrast: colorSchemeContrast,
            displayScale: displayScale
        )
    }

    /// The masthead stands in for the bar. At regular width an empty bar stays:
    /// iPadOS drops the tab bar's space when a page that hides its bar
    /// reappears, which moved the page up after every visit to a set.
    private var hidesNavigationBar: Bool {
        recoveryGame == nil && horizontalSizeClass != .regular
    }

    private var eligibleGames: [CardGame] {
        recoveryGame.map { [$0] } ?? model.gameRegistry.games(supporting: .browse)
    }

    private var horizontalInset: CGFloat {
        BrowseLandingStyle.horizontalInset(forContainerWidth: containerWidth)
    }

    private var usableContentWidth: CGFloat {
        let cappedWidth = min(containerWidth, ContentWidthLimit.standard.points)
        return max(cappedWidth - horizontalInset * 2, 160)
    }

    private var orderedGames: [CardGame] {
        let eligible = eligibleGames
        guard let frozen = frozenGameOrder else {
            return eligible
        }
        let eligibleSet = Set(eligible)
        let kept = frozen.filter { eligibleSet.contains($0) }
        let missing = eligible.filter { !kept.contains($0) }
        return kept + missing
    }

    private var visibleBrowseArticles: [EditorialArticle] {
        EditorialFeedFiltering.rankedForBrowse(
            editorialStore.articles,
            rankedGames: orderedGames,
            registry: model.gameRegistry
        )
    }

    private var isReleaseSectionVisible: Bool {
        if let releaseRail = displayedReleaseRail, !releaseRail.sets.isEmpty {
            return true
        }
        return isRailPending
    }

    var body: some View {
        let presentationRequest = rootPresentationRequest
        let priceRequest = RootPriceRequest(
            scope: rootPriceScope,
            retry: rootPriceRetry,
            pricesAllCandidates: pricesAllRootCandidates,
            hasPending: !needsMoreRootMatchesToSort && hasPendingRootPriceSlots
        )
        let style = landingStyle
        ZStack {
            if model.isSearching, usesRootGameCardSearch, let game = rootFilterGame {
                // Finish and treatment questions need each card's finish rows,
                // which the single-game search already expands and pages.
                CatalogGameCardsView(
                    game: game,
                    sets: rootGameSets,
                    catalog: model.catalog,
                    search: $model.searchText,
                    filters: rootGameFilters.wrappedValue,
                    sort: rootSort,
                    onCancelSort: { rootSort = .recommended },
                    onClearFilters: clearRootCardFilters,
                    onCardsLoaded: { rootFacets.record($0) }
                ) {
                    CatalogGameSearchMatches(
                        sets: model.matchingSets,
                        catalog: model.catalog,
                        sealedMatches: model.selectedResultKind == .card ? [] : sortedSealedMatches
                    )
                }
                .safeAreaPadding(.bottom, 24)
            } else if model.isSearching {
                ScrollView {
                    LazyVStack {
                        searchBody
                    }
                }
                .safeAreaPadding(.bottom, 24)
            } else if showsFilteredSetList {
                BrowseFilteredSetList(
                    sets: filteredSetListSets,
                    summary: rootFilterSummary,
                    choosesGame: rootFilterGame == nil && model.selectedResultKind != .sealed,
                    onOpen: { filteredSetDestination = $0 }
                )
                .padding(.horizontal, recoveryGame == nil ? horizontalInset : 16)
                .contentWidthLimit(.standard)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if isReleaseSectionVisible {
                            Spacer().frame(height: 20)
                            recentlyReleasedRail
                            Spacer().frame(height: 24)
                            Rectangle()
                                .fill(style.separatorColor)
                                .frame(maxWidth: .infinity)
                                .frame(height: style.separatorThickness)
                            Spacer().frame(height: 18)
                        } else {
                            Spacer().frame(height: 16)
                        }

                        if recoveryGame == nil, !visibleBrowseArticles.isEmpty {
                            BrowseEditorialShelf(
                                articles: visibleBrowseArticles,
                                savedArticleIDs: editorialStore.savedArticleIDs,
                                usableWidth: usableContentWidth,
                                style: style
                            )
                            Spacer().frame(height: 24)
                            Rectangle()
                                .fill(style.separatorColor)
                                .frame(maxWidth: .infinity)
                                .frame(height: style.separatorThickness)
                            Spacer().frame(height: 18)
                        }

                        gameChooser
                    }
                    .padding(.horizontal, horizontalInset)
                    .contentWidthLimit(.standard)
                    .safeAreaPadding(.bottom, 24)
                }
            }
        }
        .background {
            style.canvas.ignoresSafeArea()
        }
        .overlay(alignment: .bottom) {
            if recoveryGame == nil {
                LinearGradient(
                    stops: [
                        .init(color: style.canvas.opacity(0), location: 0.0),
                        .init(color: style.canvas.opacity(style.isDark ? 0.55 : 0.48), location: 0.45),
                        .init(color: style.canvas.opacity(style.isDark ? 0.88 : 0.84), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 112)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            if width > 0, abs(containerWidth - width) > 0.5 {
                containerWidth = width
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if recoveryGame == nil {
                    mastheadView(style: style)
                    Spacer().frame(height: 12)
                }
                editorialSearchField(style: style)
                if showsRootFilterBar {
                    BrowseFilterBar(pills: visibleRootFilterPills, onClearAll: hasActiveRootFilters ? clearRootFilters : nil)
                        .padding(.top, 8)
                        .background(style.canvas)
                }
            }
            .padding(.horizontal, recoveryGame == nil ? horizontalInset : 16)
            .padding(.top, recoveryGame == nil ? 0 : 12)
            .padding(.bottom, model.isSearching ? 10 : 12)
            .contentWidthLimit(.standard)
            .background(style.canvas)
        }
        .onAppear {
            model.resumeSearch()
            freezeGameOrderIfReady()
        }
        .onDisappear {
            model.suspendSearch()
            frozenGameOrder = nil
        }
        .onChange(of: model.isSearching) { _, searching in
            if !searching { rootSort = .recommended }
        }
        .onChange(of: model.searchText) { _, _ in resetRootSortWork() }
        .onChange(of: model.selectedGame) { _, _ in
            // Finish and treatment ids belong to one game.
            rootCardFilters = .none
            rootFacets = CatalogBrowseFacets()
            resetRootSortWork()
        }
        .onChange(of: model.selectedSets) { _, _ in resetRootSortWork() }
        .onChange(of: model.selectedResultKind) { _, kind in
            rootSort = .recommended
            if kind == .sealed { rootCardFilters = .none }
            resetRootSortWork()
        }
        .task(id: rootFilterGame) {
            guard rootFilterGame == .pokemon else { return }
            let options = await PokemonBrowseFinishCatalog.bundled.value
            guard !Task.isCancelled else { return }
            rootChecklistFinishes = options
        }
        .modifier(CollectionFilterPresentation(
            isPresented: $showsRootCardFilters,
            filters: CatalogBrowseFilterSheet(
                isPresented: $showsRootCardFilters,
                filters: rootGameFilters,
                game: rootFilterGame ?? .pokemon,
                sets: rootGameSets,
                finishOptions: rootFinishOptions,
                treatmentOptions: rootFacets.treatmentOptions(for: rootFilterGame ?? .pokemon),
                catalog: model.catalog,
                showsSetAndFinishPickers: false,
                resultKind: recoveryGame == nil ? $model.selectedResultKind : nil
            )
        ))
        .sheet(isPresented: $showsResultKindSheet) {
            BrowseResultKindSheet(resultKind: $model.selectedResultKind)
        }
        .sheet(isPresented: $showsGamePicker) {
            BrowseGamePicker(games: model.gameRegistry.games(supporting: .browse), game: $model.selectedGame)
        }
        .sheet(isPresented: $showsFinishPicker) {
            BrowseFinishPicker(
                games: model.gameRegistry.games(supporting: .browse),
                game: recoveryGame == nil ? $model.selectedGame : .constant(recoveryGame),
                finishes: rootFinishOptions,
                treatments: rootFacets.treatmentOptions(for: rootFilterGame ?? .pokemon),
                variantIDs: $rootCardFilters.variantIDs,
                treatmentIDs: $rootCardFilters.magicTreatmentIDs
            )
        }
        .navigationDestination(item: $filteredSetDestination) { set in
            CatalogSetCardsView(set: set, catalog: model.catalog, initialFilters: filtersCarriedIntoSet)
        }
        .onChange(of: model.catalogRevision) { _, _ in resetRootSortWork() }
        .task(id: presentationRequest) {
            await prepareRootPresentation(presentationRequest, ownership: ownership)
        }
        .task(id: priceRequest) {
            await loadRootResultPrices(request: priceRequest)
        }
        .task(id: rootSortRequest) {
            if let rootSortRequest { await finishRootSort(rootSortRequest) }
        }
        .navigationTitle("Browse")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: recoveryGame == nil ? .title : nil)
        .toolbarBackground(recoveryGame == nil ? .hidden : .automatic, for: .navigationBar)
        .toolbar(hidesNavigationBar ? .hidden : .visible, for: .navigationBar)
        .toolbar {
            if recoveryGame != nil {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if model.isSearching {
                        CatalogToolbarSortMenu(
                            title: "Sort results",
                            selection: $rootSort,
                            options: CatalogBrowseSort.allCases,
                            label: \.label,
                            isDefault: rootSort == .recommended
                        )
                    } else {
                        Button("Settings", systemImage: "gearshape") {
                            settingsPresentation = SettingsPresentation(category: nil)
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("Settings")
                    }
                }
            }
        }
        .sheet(item: $settingsPresentation) { presentation in
            SettingsView(initialCategory: presentation.category)
        }
        .task {
            await model.loadSets()
            await backfillPokemonReleaseOrder()
            requestSetCompletionRebuild()
        }
        .task {
            await editorialStore.loadIfNeeded()
        }
        .navigationDestination(for: CatalogSet.self) { set in
            CatalogSetCardsView(set: set, catalog: model.catalog)
        }
        .navigationDestination(for: EditorialRoute.self) { route in
            switch route {
            case .feed:
                EditorialFeedView(
                    editorialStore: editorialStore,
                    catalog: model.catalog,
                    rankedGames: orderedGames
                )
            case let .article(id):
                if let article = editorialStore.article(id: id) {
                    EditorialArticleView(
                        article: article,
                        editorialStore: editorialStore,
                        catalog: model.catalog
                    )
                } else {
                    ContentUnavailableView(
                        "Article unavailable",
                        systemImage: "doc.text",
                        description: Text("This guide could not be found in the current feed.")
                    )
                }
            }
        }
        .environment(\.editorialStore, editorialStore)
        .navigationDestination(item: $selectedSearchSet) { set in
            CatalogSetCardsView(set: set, catalog: model.catalog)
        }
        .environment(\.openCatalogSet) { selectedSearchSet = $0 }
        .task {
            await model.observeCatalogUpdates()
        }
        .onChange(of: projectionStore.revision) { _, _ in
            requestSetCompletionRebuild()
            freezeGameOrderIfReady()
        }
        .onChange(of: model.sets) { _, _ in
            requestSetCompletionRebuild()
            if isCatalogLoadedForRail { model.rememberReleaseRail(releaseRail.sets) }
            reconcileSelectedReleaseSetID()
        }
        .onChange(of: model.catalogRevision) { _, _ in
            requestSetCompletionRebuild(invalidateCatalog: true)
        }
        .onChange(of: masterSetTier) { _, _ in
            requestSetCompletionRebuild()
        }
        .sheet(isPresented: $showsSetFilter) {
            CatalogSetFilterSheet(
                sets: model.gameRegistry.games(supporting: .browse).flatMap { model.sets[$0] ?? [] },
                selectedGame: model.selectedGame,
                selection: $model.selectedSets
            )
        }
    }

    private func mastheadView(style: BrowseLandingStyle) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Browse")
                .font(.system(size: mastheadTitleSize, weight: .bold, design: .serif))
                .tracking(-0.8)
                .foregroundStyle(style.displaySerif)
                .lineLimit(1)
            Spacer(minLength: 8)
            // One glass capsule, like the toolbar group on a set's page.
            HStack(spacing: 0) {
                if model.isSearching {
                    Menu {
                        Picker("Sort results", selection: $rootSort) {
                            ForEach(CatalogBrowseSort.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: gearIconSize, weight: .medium))
                            .foregroundStyle(rootSort == .recommended ? Color.primary : Color("RefreshAccent"))
                            .frame(width: 48, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Sort results")
                    .accessibilityValue(rootSort.label)
                    .accessibilityIdentifier("catalog-browse-sort")
                }
                rootFilterMenu
                Button {
                    settingsPresentation = SettingsPresentation(category: nil)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: gearIconSize, weight: .medium))
                        .foregroundStyle(Color.primary)
                        .frame(width: 48, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
            }
            .padding(.horizontal, 4)
            .appBarPillGlass()
        }
        .frame(minHeight: 44)
    }

    /// The set page's filter button, holding the root's filters: game, set,
    /// finish and the rest. Accent-coloured with a count once any is chosen.
    private var rootFilterMenu: some View {
        let activeCount = rootFilterPills.filter(\.isActive).count
        return Menu {
            Button(model.selectedGame.map { "Game: \($0.label)" } ?? "Game", systemImage: "square.grid.2x2") {
                showsGamePicker = true
            }
            if model.selectedResultKind != .sealed {
                Button("Set", systemImage: "square.stack") { showsSetFilter = true }
                Button("Finish", systemImage: "sparkles") { showsFinishPicker = true }
            }
            Button("More Filters", systemImage: "slider.horizontal.3", action: openMoreFilters)
            if hasActiveRootFilters {
                Divider()
                Button("Clear All Filters", systemImage: "xmark.circle", role: .destructive, action: clearRootFilters)
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: gearIconSize, weight: .medium))
                .foregroundStyle(activeCount > 0 ? Color("RefreshAccent") : Color.primary)
                .overlay(alignment: .topTrailing) {
                    if activeCount > 0 {
                        Text("\(activeCount)")
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Color("RefreshAccent"), in: Capsule())
                            .offset(x: 10, y: -8)
                    }
                }
                .frame(width: 48, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(activeCount > 0 ? "Filters, \(activeCount) active" : "Filters")
        .accessibilityIdentifier("catalog-browse-filter")
    }

    private func freezeGameOrderIfReady() {
        guard frozenGameOrder == nil, let snapshot = projectionStore.snapshot else { return }
#if DEBUG
        let rows = Self.isMissingArtworkReview ? [] : snapshot.rows
#else
        let rows = snapshot.rows
#endif
        frozenGameOrder = BrowseLandingRanking.rankedGames(eligibleGames, rows: rows)
    }

    private func reconcileSelectedReleaseSetID() {
        let currentSets = displayedReleaseRail?.sets ?? []
        selectedReleaseSetID = BrowseLandingSelection.reconcile(selectedID: selectedReleaseSetID, sets: currentSets)
    }

    @MainActor
    private func backfillPokemonReleaseOrder() async {
        guard UserDefaults.standard.integer(
            forKey: Self.pokemonReleaseOrderBackfillVersionKey
        ) < Self.pokemonReleaseOrderBackfillVersion else { return }
        guard let sets = model.sets[.pokemon], !sets.isEmpty else { return }

        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        do {
            let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
            try await CollectionExclusiveWrites.withPriceIdentityExclusivity {
                try await writer.backfillPokemonReleaseOrder(sets, shouldContinue: shouldContinue)
            }
            guard !Task.isCancelled, generation.isCurrent(token) else { return }
            UserDefaults.standard.set(
                Self.pokemonReleaseOrderBackfillVersion,
                forKey: Self.pokemonReleaseOrderBackfillVersionKey
            )
        } catch {
            // Leave the watermark untouched so a transient store failure can
            // retry on the next Browse appearance.
        }
    }

    private var searchPrompt: String {
        recoveryGame.map { "Search \($0.label) cards" } ?? "Search the catalog"
    }

    private func editorialSearchField(style: BrowseLandingStyle) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: searchIconSize, weight: .regular))
                .foregroundStyle(style.searchPrompt)
            TextField(
                "",
                text: $model.searchText,
                prompt: Text(searchPrompt).foregroundStyle(style.searchPrompt)
            )
            .font(.system(size: searchFontSize, weight: .regular))
            .foregroundStyle(style.searchTypedText)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($searchFocused)
            .submitLabel(.done)
            .onSubmit { searchFocused = false }
            .accessibilityLabel(searchPrompt)
            Button("Clear search", systemImage: "xmark.circle.fill") { model.searchText = "" }
                .labelStyle(.iconOnly)
                .foregroundStyle(style.searchPrompt)
                .frame(minWidth: 44, minHeight: 44)
                .opacity(model.searchText.isEmpty ? 0 : 1)
                .disabled(model.searchText.isEmpty)
                .accessibilityHidden(model.searchText.isEmpty)
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(minHeight: 44)
        .background(style.searchBackground, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(style.searchBorder, lineWidth: 0.5)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            if searchFocused { searchFocused = false }
        }
        .onDisappear { searchFocused = false }
    }

    private var hasActiveRootFilters: Bool {
        (recoveryGame == nil && model.selectedGame != nil)
            || (model.selectedResultKind != .sealed && activeSetCount > 0)
            || (recoveryGame == nil && model.selectedResultKind != nil)
            || (rootFilterGame != nil && rootCardFilters.isActive)
    }

    /// The game whose cards the full filter sheet can narrow.
    private var rootFilterGame: CardGame? {
        model.selectedResultKind == .sealed ? nil : model.selectedGame
    }

    private var usesRootGameCardSearch: Bool { rootFilterGame != nil && rootCardFilters.isActive }

    /// The filters live behind the header's filter button. The row under the
    /// search field appears only to hold what was chosen, each removable.
    private var showsRootFilterBar: Bool { recoveryGame != nil || hasActiveRootFilters }

    private var visibleRootFilterPills: [BrowseFilterPill] {
        recoveryGame != nil ? rootFilterPills : rootFilterPills.filter(\.isActive)
    }

    /// With filters but no card name, there is nothing to search yet: offer
    /// the sets the filters point at, each opening with the filters applied.
    private var showsFilteredSetList: Bool {
        guard model.selectedResultKind != .sealed else { return false }
        let chosenGame = recoveryGame == nil && model.selectedGame != nil
        return chosenGame || activeSetCount > 0 || (rootFilterGame != nil && rootCardFilters.isActive)
    }

    private var filteredSetListSets: [CatalogSet] {
        let scoped = model.selectedSets.filter { model.selectedGame == nil || $0.game == model.selectedGame }
        if !scoped.isEmpty {
            let chosen = model.gameRegistry.games(supporting: .browse).flatMap { model.sets[$0] ?? [] }
                .filter { scoped.contains($0.catalogID) }
            return CatalogSetOrdering.newestFirst(chosen)
        }
        return rootGameSets
    }

    /// Finish, treatment, and the "More" choices; a set page is already one set.
    private var filtersCarriedIntoSet: CatalogBrowseFilters {
        var filters = rootCardFilters
        filters.setIDs = []
        return filters
    }

    private var rootFilterSummary: String? {
        let labels = rootFinishPills.map(\.label)
        return labels.isEmpty ? nil : ListFormatter.localizedString(byJoining: labels)
    }

    private var rootFinishPills: [BrowseFilterPill] {
        guard rootFilterGame != nil else { return [] }
        let finishes = rootCardFilters.variantIDs.sorted().map { id in
            BrowseFilterPill(id: "finish-\(id)",
                label: rootFinishOptions.first { $0.id == id }?.label ?? PhysicalVariant.resolving(id).label,
                isActive: true, open: { showsFinishPicker = true },
                remove: { rootCardFilters.variantIDs.remove(id) })
        }
        let treatments = rootCardFilters.magicTreatmentIDs.sorted().map { id in
            BrowseFilterPill(id: "treatment-\(id)", label: MagicTreatment(id: id)?.label ?? id,
                isActive: true, open: { showsFinishPicker = true },
                remove: { rootCardFilters.magicTreatmentIDs.remove(id) })
        }
        return finishes + treatments
    }

    /// Game, Set, Finish, More: the order a collector narrows in. Each chosen
    /// value takes its filter's place as its own removable pill, so the bar
    /// never reorders under your thumb.
    private var rootFilterPills: [BrowseFilterPill] {
        var pills: [BrowseFilterPill] = []
        let sealedOnly = model.selectedResultKind == .sealed
        if recoveryGame == nil {
            if let game = model.selectedGame {
                pills.append(BrowseFilterPill(id: "game", label: game.label, isActive: true,
                    open: { showsGamePicker = true }, remove: { model.selectedGame = nil }))
            } else {
                pills.append(BrowseFilterPill(id: "game", label: "Game", open: { showsGamePicker = true }))
            }
        }
        if !sealedOnly {
            let chosenSets = filteredSetListSets.filter { model.selectedSets.contains($0.catalogID) }
            if chosenSets.isEmpty {
                pills.append(BrowseFilterPill(id: "sets", label: "Set", open: { showsSetFilter = true }))
            } else if chosenSets.count > 2 {
                pills.append(BrowseFilterPill(id: "sets", label: "\(chosenSets.count) sets", isActive: true,
                    open: { showsSetFilter = true }, remove: { clearSelectedSetsForScope() }))
            } else {
                for set in chosenSets {
                    pills.append(BrowseFilterPill(id: "set-\(set.catalogID.id)", label: set.name, isActive: true,
                        open: { showsSetFilter = true }, remove: { model.selectedSets.remove(set.catalogID) }))
                }
            }
            let finishes = rootFinishPills
            if finishes.isEmpty {
                pills.append(BrowseFilterPill(id: "finish", label: "Finish", open: { showsFinishPicker = true }))
            } else {
                pills += finishes
            }
        }
        if recoveryGame == nil, let kind = model.selectedResultKind {
            pills.append(BrowseFilterPill(id: "kind", label: kind == .card ? "Cards" : "Sealed", isActive: true,
                open: openMoreFilters, remove: { model.selectedResultKind = nil }))
        }
        if rootFilterGame != nil {
            if rootCardFilters.ownership != .all {
                pills.append(BrowseFilterPill(id: "ownership", label: rootCardFilters.ownership.label, isActive: true,
                    open: openMoreFilters, remove: { rootCardFilters.ownership = .all }))
            }
            if let price = rootCardFilters.price {
                pills.append(BrowseFilterPill(id: "price", label: price.label, isActive: true,
                    open: openMoreFilters, remove: { rootCardFilters.price = nil }))
            }
            for run in rootCardFilters.pokemonPrintRuns.sorted(by: { $0.rawValue < $1.rawValue }) {
                pills.append(BrowseFilterPill(id: "run-\(run.rawValue)", label: run.label, isActive: true,
                    open: openMoreFilters, remove: { rootCardFilters.pokemonPrintRuns.remove(run) }))
            }
            if let illustrator = rootCardFilters.illustrator {
                pills.append(BrowseFilterPill(id: "illustrator", label: illustrator, isActive: true,
                    open: openMoreFilters, remove: { rootCardFilters.illustrator = nil }))
            }
        }
        pills.append(BrowseFilterPill(id: "more", label: "More", systemImage: "slider.horizontal.3",
            open: openMoreFilters))
        return pills
    }

    private func openMoreFilters() {
        if rootFilterGame != nil { showsRootCardFilters = true } else { showsResultKindSheet = true }
    }

    private var rootGameSets: [CatalogSet] {
        rootFilterGame.map { CatalogSetOrdering.newestFirst(model.sets[$0] ?? []) } ?? []
    }

    private var rootFinishOptions: [PhysicalVariant] {
        guard let game = rootFilterGame else { return [] }
        return rootFacets.finishOptions(base: PhysicalVariant.selectable(for: game, registry: model.gameRegistry),
                                        catalog: rootChecklistFinishes, for: game)
    }

    /// The sheet's set choices read and write the model's set filter, so the
    /// root keeps one set selection for every game.
    private var rootGameFilters: Binding<CatalogBrowseFilters> {
        Binding {
            var filters = rootCardFilters
            if let game = rootFilterGame { filters.setIDs = model.selectedSets.filter { $0.game == game } }
            return filters
        } set: { updated in
            var rest = updated
            rest.setIDs = []
            rootCardFilters = rest
            guard let game = rootFilterGame else { return }
            let current = model.selectedSets.filter { $0.game == game }
            if updated.setIDs != current {
                model.selectedSets = model.selectedSets.filter { $0.game != game }.union(updated.setIDs)
            }
        }
    }

    private func clearRootCardFilters() {
        rootCardFilters = .none
        clearSelectedSetsForScope()
    }

    private func clearSelectedSetsForScope() {
        if let game = model.selectedGame {
            model.selectedSets = model.selectedSets.filter { $0.game != game }
        } else {
            model.selectedSets.removeAll()
        }
    }

    private func clearRootFilters() {
        rootCardFilters = .none
        if recoveryGame == nil {
            model.selectedGame = nil
            model.selectedResultKind = nil
        }
        model.selectedSets.removeAll()
    }

    private struct RootPresentationRequest: Equatable {
        let cards: [CatalogCardSummary]
        let sets: [CatalogSet]
        let sort: CatalogBrowseSort
        let ownershipRevision: UInt?
        let priceScope: UUID
        let priceRevision: Int
    }

    private struct RootPriceRequest: Equatable {
        let scope: UUID
        let retry: Int
        let pricesAllCandidates: Bool
        let hasPending: Bool
    }

    private struct RootSortRequest: Equatable {
        let scope: UUID
        let sort: CatalogBrowseSort
    }

    private var allLoadedSets: [CatalogSet] {
        CatalogSetOrdering.newestFirst(model.searchGames.flatMap { model.sets[$0] ?? [] })
    }

    private var needsMoreRootMatchesToSort: Bool {
        rootSort != .recommended && (model.isLoadingSearchFirstPages || model.hasSearchPagination)
    }

    private var rootPresentationCards: [CatalogCardSummary] {
        guard model.isSearching, model.selectedResultKind != .sealed, !needsMoreRootMatchesToSort else { return [] }
        return model.orderedCardSearchSummaries
    }

    private var rootPresentationRequest: RootPresentationRequest {
        RootPresentationRequest(
            cards: rootPresentationCards,
            sets: allLoadedSets,
            sort: rootSort,
            ownershipRevision: projectionStore.revision,
            priceScope: rootPriceScope,
            priceRevision: rootPriceRevision
        )
    }

    private var pricesAllRootCandidates: Bool {
        rootSort.needsPrices && model.selectedResultKind != .sealed
    }

    private var hasPendingRootPriceSlots: Bool {
        rootPriceQueue.hasPending(from: pricesAllRootCandidates ? rootPriceCandidates : nil)
    }

    private func nextRootPriceBatch() -> [CatalogCardSummary] {
        rootPriceQueue.batch(from: pricesAllRootCandidates ? rootPriceCandidates : nil)
    }

    private var hasUnattemptedRootPriceCandidates: Bool {
        rootPriceQueue.hasPending(from: rootPriceCandidates)
    }

    private var rootSortRequest: RootSortRequest? {
        guard rootSort != .recommended, !model.isLoadingSearchFirstPages, model.hasSearchPagination else { return nil }
        return RootSortRequest(scope: rootPriceScope, sort: rootSort)
    }

    private func resetRootSortWork() {
        rootPriceScope = UUID()
        rootPriceCandidates = []
        rootPriceQueue = CatalogVisiblePriceQueue()
        rootResultRows = []
        rootPresentedCards = []
        rootPresentedSort = .recommended
        rootPresentedPriceRevision = 0
        rootQuotes = [:]
        rootPriceRevision = 0
        isLoadingRootPrices = false
        activeRootPriceLoad = nil
    }

    private func prepareRootPresentation(_ request: RootPresentationRequest, ownership: CatalogOwnershipIndex) async {
        let quoteSnapshot = rootQuotes
        let projection = Task.detached(priority: .userInitiated) {
            let candidates = CatalogBrowsePresentation.candidates(
                request.cards,
                filters: .none,
                ownership: ownership
            )
            guard !Task.isCancelled else { return (candidates, [CatalogBrowsePresentation.Row]()) }
            let rows = CatalogBrowsePresentation.rows(
                candidates,
                filters: .none,
                sort: request.sort,
                sets: request.sets,
                quotes: quoteSnapshot,
                ownership: ownership,
                groupPokemonPrintRuns: true
            )
            return (candidates, rows)
        }
        let result = await withTaskCancellationHandler { await projection.value } onCancel: { projection.cancel() }
        guard !Task.isCancelled, request.priceScope == rootPriceScope,
              request.cards == rootPresentationCards else { return }
        if rootPriceCandidates != result.0 { rootPriceCandidates = result.0 }
        rootResultRows = result.1
        rootPresentedCards = request.cards
        rootPresentedSort = request.sort
        rootPresentedPriceRevision = request.priceRevision
    }

    private func loadRootResultPrices(request: RootPriceRequest) async {
        guard request.scope == rootPriceScope, request.hasPending else { return }
        let load = UUID()
        activeRootPriceLoad = load
        isLoadingRootPrices = true
        defer {
            if activeRootPriceLoad == load {
                activeRootPriceLoad = nil
                isLoadingRootPrices = false
            }
        }
        while !Task.isCancelled, request.scope == rootPriceScope {
            let batch = nextRootPriceBatch()
            guard !batch.isEmpty else { return }
            for await update in catalog.sortPriceUpdates(for: batch) {
                guard !Task.isCancelled, request.scope == rootPriceScope else { return }
                var changed = false
                for card in batch {
                    let previous = rootQuotes[card.id]
                    let merged = CatalogBrowseQuote.merging(update, id: card.id, previous: previous)
                    guard merged != previous else { continue }
                    rootQuotes[card.id] = merged
                    changed = true
                }
                if changed { rootPriceRevision += 1 }
            }
            guard !Task.isCancelled, request.scope == rootPriceScope else { return }
            var changed = false
            for card in batch where rootQuotes[card.id] == nil || rootQuotes[card.id]?.status == .pending {
                rootQuotes[card.id] = .failed
                changed = true
            }
            rootPriceQueue.markChecked(batch.map(\.id))
            if changed { rootPriceRevision += 1 }
            await Task.yield()
        }
    }

    private func requestRootPricesForTile(_ group: CatalogCardDisplayGroup) {
        rootPriceQueue.show(group.summaries)
    }

    private func showRootCachedPrices(_ group: CatalogCardDisplayGroup) {
        let cards = rootPriceQueue.takeCacheReads(group.summaries)
        guard !cards.isEmpty else { return }
        let scope = rootPriceScope
        Task {
            let update = await catalog.cachedSortPriceUpdate(for: cards)
            guard scope == rootPriceScope else { return }
            var changed = false
            for card in cards {
                let previous = rootQuotes[card.id]
                let merged = CatalogBrowseQuote.merging(update, id: card.id, previous: previous)
                guard merged != previous else { continue }
                rootQuotes[card.id] = merged
                changed = true
            }
            if changed { rootPriceRevision += 1 }
        }
    }

    private func retryRootPrices() async {
        let scope = rootPriceScope
        let ids = rootQuotes.filter { $0.value.canRetry }.map(\.key)
        await catalog.resetPriceResolution(for: ids)
        guard scope == rootPriceScope else { return }
        rootPriceQueue.reopen(ids)
        rootPriceRetry += 1
    }

    private var sortedSealedMatches: [CatalogSealedSearchMatch] {
        let matches = model.matchingSealedProducts
        guard rootSort != .recommended else { return matches }
        return rootSort.ordered(
            matches,
            price: { $0.product.marketPriceUSD },
            date: { $0.product.releaseDate },
            name: { $0.product.name },
            tie: { $0.id < $1.id }
        )
    }

    private var rootPaginationSignature: [String] {
        model.searchGames.flatMap { game in
            [model.lanes[game]?.cursor ?? "", model.sealedModel.searchLanes[game]?.nextOffset.map(String.init) ?? ""]
        }
    }

    private func finishRootSort(_ request: RootSortRequest) async {
        while rootSortRequest == request, !Task.isCancelled, model.hasSearchPagination {
            do { try await model.waitForSearchPagination() } catch { return }
            guard rootSortRequest == request, !Task.isCancelled else { return }
            let previous = rootPaginationSignature
            await model.continueSearch()
            if previous == rootPaginationSignature { return }
            await Task.yield()
        }
    }

    private var activeSetCount: Int {
        guard let game = model.selectedGame else { return model.selectedSets.count }
        return model.selectedSets.filter { $0.game == game }.count
    }

    private var isCatalogLoadedForRail: Bool {
        model.gameRegistry.games(supporting: .browse).allSatisfy { model.sets[$0] != nil }
    }

    /// While any directory is still in flight the rail's final contents are
    /// unknown, but its slot is almost always filled. Reserve it so the game
    /// rows below do not jump down under the user's finger when it arrives.
    private var isRailPending: Bool {
        model.gameRegistry.games(supporting: .browse).contains {
            model.sets[$0] == nil && model.setErrors[$0] == nil
        }
    }

    private var releaseRail: CatalogReleaseRail {
        CatalogSetOrdering.releaseRail(from: model.sets.filter { recoveryGame == nil || $0.key == recoveryGame })
    }

    private var ownership: CatalogOwnershipIndex {
        projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: [])
    }

    private func requestSetCompletionRebuild(invalidateCatalog: Bool = false) {
        // Each returned directory is complete for that game. Prepare it now;
        // an unrelated provider can remain unavailable or pending indefinitely.
        setCompletionStore.requestRebuild(sets: model.availableCompletionSets, ownership: ownership,
            tier: masterSetTier, invalidateCatalog: invalidateCatalog,
            ownershipRevision: projectionStore.revision)
    }

    /// The live rail once every directory has loaded; until then, the rail
    /// from the previous visit. Both are keyed by set id, so when the live
    /// rail matches the cached one the swap changes nothing on screen.
    private var displayedReleaseRail: CatalogReleaseRail? {
        if isCatalogLoadedForRail { return releaseRail }
        guard isRailPending else { return nil }
        let games = Set(recoveryGame.map { [$0] } ?? model.gameRegistry.games(supporting: .browse))
        let cached = model.cachedReleaseRailSets.filter { games.contains($0.game) }
        guard !cached.isEmpty else { return nil }
        return CatalogSetOrdering.releaseRail(from: Dictionary(grouping: cached, by: \.game))
    }

    @ViewBuilder
    private var recentlyReleasedRail: some View {
        if let releaseRail = displayedReleaseRail, !releaseRail.sets.isEmpty {
            BrowseReleasePager(
                sets: releaseRail.sets,
                showsNewBadges: releaseRail.showsNewBadges,
                catalog: model.catalog,
                catalogRevision: model.catalogRevision,
                completionForSet: { set in
                    setCompletionStore.currentIndex(ownershipRevision: projectionStore.revision)?.completion(
                        for: set,
                        tier: masterSetTier
                    ) ?? ownership.directoryProgress(for: set)
                },
                usableWidth: usableContentWidth,
                style: landingStyle,
                selectedSetID: $selectedReleaseSetID
            )
        } else if isRailPending {
            BrowseReleaseSkeleton(usableWidth: usableContentWidth, style: landingStyle)
        }
    }

    @ViewBuilder private var gameChooser: some View {
#if DEBUG
        let rows = Self.isMissingArtworkReview ? [] : projectionStore.snapshot?.rows ?? []
#else
        let rows = projectionStore.snapshot?.rows ?? []
#endif
        let style = landingStyle
        let columnCount = BrowseLandingStyle.galleryColumnCount(
            usableWidth: usableContentWidth,
            dynamicTypeSize: dynamicTypeSize
        )
        let columns = Array(
            repeating: GridItem(.flexible(minimum: 80), spacing: 12, alignment: .top),
            count: columnCount
        )

        Text("Games")
            .font(.system(size: gamesHeadingSize, weight: .bold, design: .serif))
            .tracking(-0.6)
            .foregroundStyle(style.displaySerif)

        Spacer().frame(height: 14)

        LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
            ForEach(orderedGames) { game in
                if let sets = model.sets[game] {
                    let summary = CatalogGameSummary(game: game, sets: sets, rows: rows)
                    NavigationLink {
                        CatalogGameBrowseView(
                            game: game,
                            sets: sets,
                            catalog: model.catalog,
                            sealedModel: model.sealedModel,
                            onOpenSettings: { settingsPresentation = SettingsPresentation(category: .pricing) },
                            query: Binding(
                                get: { gameQueries[game] ?? .init() },
                                set: { gameQueries[game] = $0 }
                            )
                        )
                    } label: {
                        BrowseGameTile(
                            summary: summary,
                            style: style
                        )
                    }
                    .buttonStyle(.plain)
                } else if let error = model.setErrors[game] {
                    BrowseGameErrorTile(game: game, error: error, style: style) {
                        Task { await model.retrySets(game) }
                    }
                } else {
                    BrowseGameLoadingTile(game: game, style: style)
                }
            }
        }
    }

    @ViewBuilder private var searchBody: some View {
        let cards = rootPresentationCards
        if !model.canSearch {
            ContentUnavailableView(
                "Keep typing",
                systemImage: "text.cursor",
                description: Text("Enter at least two characters.")
            )
            .padding(.top, 40)
        } else if needsMoreRootMatchesToSort {
            CatalogSearchSortProgress { rootSort = .recommended }
        } else {
            switch model.searchState {
            case .results where rootSort.needsPrices && model.selectedResultKind != .sealed && !cards.isEmpty
                && (rootPresentedCards != cards || isLoadingRootPrices || hasUnattemptedRootPriceCandidates
                    || rootPresentedPriceRevision != rootPriceRevision):
                CatalogSearchSortProgress(title: "Checking market prices…") { rootSort = .recommended }
            case let .results(hasFailures):
                if hasFailures {
                    searchPartialFailureBanner
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .contentWidthLimit(.wide)
                }
                if model.selectedResultKind == .sealed {
                    let matches = sortedSealedMatches
                    if matches.isEmpty {
                        ContentUnavailableView(
                            "No sealed results",
                            systemImage: "shippingbox",
                            description: Text("Try another product name.")
                        )
                        .padding(.top, 40)
                    } else {
                        let columns = [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)]
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                            ForEach(matches) { match in
                                NavigationLink {
                                    SealedProductDetailView(game: match.game, product: match.product)
                                        .toolbar(.visible, for: .navigationBar)
                                } label: {
                                    SealedProductTile(product: match.product)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(12)
                        .contentWidthLimit(.wide)
                    }
                } else {
                    let sealedMatches = model.selectedResultKind == .card ? [] : sortedSealedMatches
                    if !cards.isEmpty,
                       !rootSort.needsPrices || (!isLoadingRootPrices && !hasUnattemptedRootPriceCandidates),
                       rootQuotes.values.contains(where: \.canRetry) {
                        Button("Retry Prices") { Task { await retryRootPrices() } }
                            .font(.footnote)
                            .padding(.top, 4)
                    }
                    CatalogGameSearchMatches(
                        sets: model.matchingSets,
                        catalog: model.catalog,
                        sealedMatches: sealedMatches,
                        showsCardsHeader: !rootResultRows.isEmpty
                    )
                    if !rootResultRows.isEmpty {
                        CatalogCardGrid(
                            groups: rootResultRows.map(\.group),
                            catalog: model.catalog,
                            owned: ownership,
                            browseRows: rootResultRows,
                            showsReleaseDate: rootSort.usesReleaseDate,
                            onTileShown: showRootCachedPrices,
                            onTileVisible: requestRootPricesForTile
                        )
                        .padding(12)
                        .contentWidthLimit(.wide)
                    } else if !cards.isEmpty && rootPresentedCards.isEmpty {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("Searching…")
                                .font(.headline)
                        }
                        .padding(.top, 80)
                    }
                }
                if model.hasSearchPagination, rootSort == .recommended,
                   !rootResultRows.isEmpty || cards.isEmpty || model.selectedResultKind == .sealed {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background {
                            // One visible footer, with independent task identities:
                            // a newly ready lane can start without cancelling peers.
                            ForEach(model.cardSearchGames, id: \.self) { game in
                                Color.clear.frame(width: 0, height: 0)
                                    .task(id: model.lanes[game]?.paginationKey) {
                                        await model.loadMore(game)
                                    }
                            }
                            ForEach(model.searchGames, id: \.self) { game in
                                Color.clear.frame(width: 0, height: 0)
                                    .task(id: model.sealedModel.searchLanes[game]?.paginationKey) {
                                        await model.loadMoreSealed(game)
                                    }
                            }
                        }
                }
            case .loading:
                if model.selectedResultKind != .sealed && !model.matchingSets.isEmpty {
                    CatalogGameSearchMatches(
                        sets: model.matchingSets,
                        catalog: model.catalog,
                        sealedMatches: [],
                        showsCardsHeader: false
                    )
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Searching…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 24)
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Searching…")
                            .font(.headline)
                    }
                    .padding(.top, 80)
                }
            case .idle:
                EmptyView()
            case let .canContinue(hasFailures):
                if hasFailures {
                    searchPartialFailureBanner
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .contentWidthLimit(.wide)
                }
                if model.selectedResultKind != .sealed && !model.matchingSets.isEmpty {
                    CatalogGameSearchMatches(
                        sets: model.matchingSets,
                        catalog: model.catalog,
                        sealedMatches: [],
                        showsCardsHeader: false
                    )
                }
                Button("Continue search") { Task { await model.continueSearch() } }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 16)
            case .failed:
                if model.selectedResultKind != .sealed && !model.matchingSets.isEmpty {
                    searchPartialFailureBanner
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .contentWidthLimit(.wide)
                    CatalogGameSearchMatches(
                        sets: model.matchingSets,
                        catalog: model.catalog,
                        sealedMatches: [],
                        showsCardsHeader: false
                    )
                } else {
                    ContentUnavailableView(
                        "Search failed",
                        systemImage: "wifi.exclamationmark",
                        description: Text("Some catalog providers could not be reached.")
                    )
                    .padding(.top, 40)
                    Button("Retry") { model.retrySearch() }
                        .buttonStyle(.borderedProminent)
                }
            case let .empty(needsSealedSetup):
                if !model.matchingSets.isEmpty {
                    CatalogGameSearchMatches(
                        sets: model.matchingSets,
                        catalog: model.catalog,
                        sealedMatches: [],
                        showsCardsHeader: false
                    )
                } else {
                    ContentUnavailableView(
                        "No catalog results",
                        systemImage: "magnifyingglass",
                        description: Text("Try another card or product name.")
                    )
                    .padding(.top, 40)
                    if needsSealedSetup {
                        Button("Set up sealed browsing", systemImage: "key") {
                            settingsPresentation = SettingsPresentation(category: .pricing)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
    }

    private var searchPartialFailureBanner: some View {
        HStack(spacing: 10) {
            Label("Some results could not load", systemImage: "exclamationmark.triangle")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.orange)
            Spacer(minLength: 8)
            Button("Retry") { model.retrySearch() }
                .font(.footnote.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

enum CatalogSetOrdering {
    static let newReleaseWindow: TimeInterval = 45 * 86_400
    static let minimumRailCardCount = 10
    static let releaseRailLimit = 3
    static let railPerGameFallbackLimit = 2

    static func newestFirst(_ sets: [CatalogSet]) -> [CatalogSet] {
        sets.sorted {
            let leftDate = $0.releaseDate ?? .distantPast
            let rightDate = $1.releaseDate ?? .distantPast
            if leftDate != rightDate {
                return leftDate > rightDate
            }
            if $0.releaseOrder != $1.releaseOrder {
                return $0.releaseOrder > $1.releaseOrder
            }
            return $0.id < $1.id
        }
    }

    static func oldestFirst(_ sets: [CatalogSet]) -> [CatalogSet] {
        sets.sorted {
            switch ($0.releaseDate, $1.releaseDate) {
            case let (left?, right?) where left != right: return left < right
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            if $0.releaseOrder != $1.releaseOrder {
                return $0.releaseOrder < $1.releaseOrder
            }
            return $0.id < $1.id
        }
    }

    static func ordered(
        _ sets: [CatalogSet],
        by sort: CatalogSetListSort,
        ownership: CatalogOwnershipIndex,
        completions: CatalogSetCompletionIndex? = nil,
        tier: PokemonMasterSetTier = .standard
    ) -> [CatalogSet] {
        switch sort {
        case .newestFirst:
            return newestFirst(sets)
        case .oldestFirst:
            return oldestFirst(sets)
        case .nameAToZ:
            return sets.sorted {
                let comparison = $0.name.localizedCaseInsensitiveCompare($1.name)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return $0.id < $1.id
            }
        case .mostComplete:
            return sets
                .map {
                    let completion = completions?.completion(for: $0, tier: tier)
                        ?? ownership.directoryProgress(for: $0)
                    return (set: $0, fraction: completion.fraction ?? -1)
                }
                .sorted {
                    if $0.fraction != $1.fraction { return $0.fraction > $1.fraction }
                    return isNewer($0.set, than: $1.set)
                }
                .map(\.set)
        }
    }

    private static func isNewer(_ lhs: CatalogSet, than rhs: CatalogSet) -> Bool {
        if lhs.releaseOrder != rhs.releaseOrder {
            return lhs.releaseOrder > rhs.releaseOrder
        }
        return lhs.id < rhs.id
    }

    static func releaseRail(
        from setsByGame: [CardGame: [CatalogSet]],
        now: Date = .now
    ) -> CatalogReleaseRail {
        let eligibleByGame = Dictionary(uniqueKeysWithValues: setsByGame.keys.sorted(by: { $0.rawValue < $1.rawValue }).map { game in
            (
                game,
                (setsByGame[game] ?? []).filter { set in
                    guard let cardCount = set.cardCount else { return true }
                    return cardCount >= minimumRailCardCount
                }
            )
        })
        let eligible = eligibleByGame.values.flatMap { $0 }
        let datedRecent = eligible
            .filter { isNew($0, now: now, window: newReleaseWindow) }
            .sorted {
                guard let left = $0.releaseDate, let right = $1.releaseDate else {
                    return $0.id < $1.id
                }
                if left != right { return left > right }
                return $0.id < $1.id
            }

        if !datedRecent.isEmpty {
            return CatalogReleaseRail(
                title: "Just released",
                sets: Array(datedRecent.prefix(releaseRailLimit)),
                showsNewBadges: true
            )
        }

        let fallback = setsByGame.keys.sorted(by: { $0.rawValue < $1.rawValue }).flatMap { game in
            newestFirst(eligibleByGame[game] ?? []).prefix(railPerGameFallbackLimit)
        }
        return CatalogReleaseRail(
            title: "Recent sets",
            sets: Array(newestFirst(fallback).prefix(releaseRailLimit)),
            showsNewBadges: false
        )
    }

    static func isNew(
        _ set: CatalogSet,
        now: Date = .now,
        window: TimeInterval = newReleaseWindow
    ) -> Bool {
        guard let releaseDate = set.releaseDate,
              releaseDate <= now else { return false }
        return now.timeIntervalSince(releaseDate) <= window
    }
}

private struct CatalogGameBrowseQuery {
    var search = ""
    var filters = CatalogBrowseFilters.none
    var sort = CatalogBrowseSort.recommended
    var setSort = CatalogSetListSort.newestFirst
    var setFilter = CatalogSetListFilter.all
}

struct CatalogBrowseSortMenu: View {
    @Binding var sort: CatalogBrowseSort

    var body: some View {
        Menu {
            Picker("Sort", selection: $sort) {
                ForEach(CatalogBrowseSort.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
        } label: {
            Label(sort == .recommended ? "Sort" : sort.label, systemImage: "arrow.up.arrow.down")
                .frame(minHeight: 44)
        }
        .accessibilityLabel("Sort")
        .accessibilityValue(sort.label)
        .accessibilityIdentifier("catalog-browse-sort")
    }
}

/// A price stream may outlive the page that requested it. Keep the two pieces
/// of identity together so every incremental emission is rejected when either
/// the card content or the owning request has changed.
struct CatalogPriceRequestIdentity: Equatable, Sendable {
    let contentGeneration: UUID
    let requestID: UUID

    func matches(
        contentGeneration: UUID,
        requestID: UUID?,
        isCancelled: Bool
    ) -> Bool {
        !isCancelled
            && self.contentGeneration == contentGeneration
            && self.requestID == requestID
    }
}

/// State owned by one set-screen price request. Keeping the lifecycle in a
/// value type makes the content-invalidation rule explicit: a late completion
/// from an old page cannot turn a new page back into a loaded state.
struct CatalogPriceLoadState: Equatable, Sendable {
    private(set) var requestID: UUID?
    private(set) var isLoading = false
    private(set) var hasLoadedPrices = false

    mutating func begin(requestID: UUID) {
        self.requestID = requestID
        isLoading = true
        hasLoadedPrices = false
    }

    mutating func invalidate() {
        requestID = nil
        isLoading = false
        hasLoadedPrices = false
    }

    mutating func finish(requestID: UUID, loaded: Bool) {
        guard self.requestID == requestID else { return }
        self.requestID = nil
        isLoading = false
        hasLoadedPrices = loaded
    }
}

/// Keep catalog search in the screen's layout. Navigation-bar search controllers
/// survive pushes in this shared stack and can leave stale scroll insets or a
/// search presentation intercepting touches after a pop.
private struct CatalogSearchField: View {
    @Binding var text: String
    let prompt: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isFocused)
                .submitLabel(.done)
                .onSubmit { isFocused = false }
                .accessibilityLabel(prompt)
            // Reserve the clear target while empty so the first/last character
            // doesn't resize the native text input during keyboard layout.
            Button("Clear search", systemImage: "xmark.circle.fill") { text = "" }
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .opacity(text.isEmpty ? 0 : 1)
                .disabled(text.isEmpty)
                .accessibilityHidden(text.isEmpty)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(Color(uiColor: .systemBackground))
        .onChange(of: isFocused) { _, focused in
            PerformanceSignpost.emitEvent("Browse.searchFocus", "focused=\(focused)")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            // End the input session before UIKit prepares the background scene
            // snapshot. Keep the query, but don't carry a live search keyboard
            // through the snapshot's trait/layout overrides.
            if isFocused { isFocused = false }
        }
        .onDisappear { isFocused = false }
    }
}

/// A game's landing page: its sets, the sealed products entry, and one search
/// for cards and sealed. Sort and Filter always sit in the toolbar and act on
/// what is on screen: sets while browsing, cards while searching.
private struct CatalogGameBrowseView: View {
    @Environment(\.catalogCardSelection) private var catalogCardSelection
    let game: CardGame
    let sets: [CatalogSet]
    let catalog: any BrowseCatalogProviding
    @ObservedObject var sealedModel: SealedBrowseModel
    let onOpenSettings: () -> Void
    @Binding var query: CatalogGameBrowseQuery

    @State private var isShowingFilters = false
    @State private var isChoosingIllustrator = false
    @State private var facets = CatalogBrowseFacets()
    @State private var checklistFinishes: [PhysicalVariant] = []
    @State private var selectedSet: CatalogSet?

    private var orderedSets: [CatalogSet] { CatalogSetOrdering.newestFirst(sets) }
    private var finishOptions: [PhysicalVariant] {
        facets.finishOptions(base: PhysicalVariant.selectable(for: game, registry: catalog.gameRegistry),
                             catalog: checklistFinishes, for: game)
    }
    private var normalizedSearch: String { CardNameSearch.normalize(query.search) }
    private var isSearching: Bool { !normalizedSearch.isEmpty || query.filters.illustrator != nil }
    /// Sealed products come from a separate vendor catalog. Offer them only
    /// where this build can actually load them, and never while picking a card.
    private var showsSealed: Bool {
        catalogCardSelection == nil && catalog.gameRegistry.supports(game, .sealed)
            && sealedModel.isConfigured(for: game)
    }
    private var searchPrompt: String {
        if CatalogIllustrators.supports(game), !showsSealed { return "Name, number, or illustrator" }
        return showsSealed ? "Search \(game.label) cards and sealed" : "Search \(game.label) cards"
    }
    private var sealedSearchKey: String {
        showsSealed && normalizedSearch.count >= 2 ? CardNameSearch.sealedProviderQuery(query.search) : ""
    }

    var body: some View {
        // A container, not a Group: Group applies the modifiers below to each
        // branch, which would rebuild the search field (and drop the keyboard)
        // when the first character swaps sets for results.
        ZStack {
            if isSearching {
                CatalogGameCardsView(
                    game: game,
                    sets: sets,
                    catalog: catalog,
                    search: $query.search,
                    filters: query.filters,
                    sort: query.sort,
                    onCancelSort: { query.sort = .recommended },
                    onClearFilters: { query.filters = .none },
                    onCardsLoaded: { facets.record($0) }
                ) {
                    CatalogGameSearchMatches(
                        sets: matchingSets,
                        catalog: catalog,
                        sealedMatches: (showsSealed ? sealedModel.searchLanes[game]?.products ?? [] : []).map {
                            CatalogSealedSearchMatch(game: game, product: $0)
                        }
                    )
                }
            } else {
                CatalogSetDirectoryContent(
                    game: game,
                    sets: sets,
                    catalog: catalog,
                    sort: query.setSort,
                    filter: query.setFilter
                ) {
                    if showsSealed { sealedEntry }
                }
            }
        }
        .navigationTitle(game.label)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: isSearching) { _, searching in
            if !searching {
                isShowingFilters = false
                query.filters = .none
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                CatalogSearchField(text: $query.search, prompt: searchPrompt)
                if isSearching, query.filters.isActive {
                    CatalogBrowseFilterChips(filters: $query.filters, sets: orderedSets, finishOptions: finishOptions)
                }
            }
        }
        .modifier(CollectionFilterPresentation(
            isPresented: $isShowingFilters,
            filters: CatalogBrowseFilterSheet(
                isPresented: $isShowingFilters,
                filters: $query.filters,
                game: game,
                sets: orderedSets,
                finishOptions: finishOptions,
                treatmentOptions: facets.treatmentOptions(for: game),
                catalog: catalog
            )
        ))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if isSearching {
                    CatalogToolbarSortMenu(
                        title: "Sort cards", selection: $query.sort,
                        options: CatalogBrowseSort.allCases, label: \.label,
                        isDefault: query.sort == .recommended
                    )
                    CatalogBrowseFilterButton(activeCount: query.filters.activeCount) { isShowingFilters = true }
                } else {
                    CatalogToolbarSortMenu(
                        title: "Sort sets", selection: $query.setSort,
                        options: CatalogSetListSort.allCases, label: \.label,
                        isDefault: query.setSort == .newestFirst
                    )
                    Menu {
                        Picker("Show", selection: $query.setFilter) {
                            ForEach(CatalogSetListFilter.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        if CatalogIllustrators.supports(game) {
                            Button("Filter Cards by Illustrator", systemImage: "paintbrush") {
                                isChoosingIllustrator = true
                            }
                        }
                    } label: {
                        Label("Filters", systemImage: "line.3.horizontal.decrease")
                            .foregroundStyle(query.setFilter == .all ? Color.primary : Color("RefreshAccent"))
                    }
                    .accessibilityLabel("Filter sets")
                    .accessibilityValue(query.setFilter.label)
                    .accessibilityIdentifier("catalog-set-filter")
                }
            }
        }
        .navigationDestination(item: $selectedSet) { set in
            CatalogSetCardsView(set: set, catalog: catalog)
        }
        .sheet(isPresented: $isChoosingIllustrator) {
            NavigationStack {
                CatalogIllustratorPicker(game: game, sets: orderedSets, catalog: catalog,
                    selection: $query.filters.illustrator)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { isChoosingIllustrator = false }
                        }
                    }
            }
        }
        .environment(\.openCatalogSet) { selectedSet = $0 }
        .task(id: sealedSearchKey) {
            guard !sealedSearchKey.isEmpty else {
                sealedModel.clearSearch()
                return
            }
            // Debounce typing; the card lane debounces on its own.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await sealedModel.search(query: sealedSearchKey, games: [game])
        }
        .onDisappear { sealedModel.cancelSearchRequests() }
        .task {
            guard game == .pokemon else { return }
            let options = await PokemonBrowseFinishCatalog.bundled.value
            guard !Task.isCancelled else { return }
            checklistFinishes = options
        }
    }

    /// Sets whose name or code matches the query, so typing a set name still
    /// gets you to the set.
    private var matchingSets: [CatalogSet] {
        let query = normalizedSearch
        guard query.count >= 2 else { return [] }
        return orderedSets.filter {
            CardNameSearch.normalize($0.name).contains(query) || CardNameSearch.normalize($0.code) == query
        }
    }

    private var sealedEntry: some View {
        NavigationLink {
            SealedSetDirectoryView(game: game, model: sealedModel)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "shippingbox")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sealed products").font(.headline)
                    Text("Booster boxes, bundles and packs")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("catalog-game-sealed-entry")
    }
}

/// Icon-only sort control for the navigation bar. It takes the accent colour
/// when the order differs from the default, as Filters does with its count.
private struct CatalogToolbarSortMenu<Option: Hashable & Identifiable>: View {
    let title: String
    @Binding var selection: Option
    let options: [Option]
    let label: KeyPath<Option, String>
    let isDefault: Bool

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options) { option in
                    Text(option[keyPath: label]).tag(option)
                }
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
                .foregroundStyle(isDefault ? Color.primary : Color("RefreshAccent"))
        }
        .accessibilityLabel(title)
        .accessibilityValue(selection[keyPath: label])
        .accessibilityIdentifier("catalog-browse-sort")
    }
}

/// Set and sealed matches shown above card results while searching.
private struct CatalogGameSearchMatches: View {
    @EnvironmentObject private var projectionStore: CollectionProjectionStore
    @EnvironmentObject private var setCompletionStore: CatalogSetCompletionStore
    @Environment(\.openCatalogSet) private var openCatalogSet
    @AppStorage("pokemonMasterSetTier") private var masterSetTier: PokemonMasterSetTier = .standard
    let sets: [CatalogSet]
    let catalog: any BrowseCatalogProviding
    let sealedMatches: [CatalogSealedSearchMatch]
    var showsCardsHeader: Bool = true

    var body: some View {
        if !sets.isEmpty || !sealedMatches.isEmpty {
            VStack(alignment: .leading, spacing: 18) {
                if !sets.isEmpty { setMatches }
                if !sealedMatches.isEmpty { sealedRail }
                if showsCardsHeader { Text("Cards").font(.headline) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentWidthLimit(.wide)
        }
    }

    private var setMatches: some View {
        let owned = projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: [])
        let completions = setCompletionStore.currentIndex(ownershipRevision: projectionStore.revision)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Sets").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(sets) { set in
                        Button { openCatalogSet(set) } label: {
                            CatalogSetTile(
                                set: set,
                                completion: completions?.completion(for: set, tier: masterSetTier)
                                    ?? owned.directoryProgress(for: set),
                                layout: .rail,
                                catalog: catalog
                            )
                        }
                        .buttonStyle(.plain)
                        .containerRelativeFrame(.horizontal) { width, _ in min(max(width * 0.72, 220), 300) }
                    }
                }
                .padding(.vertical, 1)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var sealedRail: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sealed").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(sealedMatches) { match in
                        NavigationLink {
                            SealedProductDetailView(game: match.game, product: match.product)
                                .toolbar(.visible, for: .navigationBar)
                        } label: {
                            SealedProductTile(product: match.product).frame(width: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 1)
            }
            .scrollIndicators(.hidden)
        }
        .accessibilityIdentifier("catalog-game-sealed-matches")
    }
}

/// A new cursor waits for layout before requesting its page.
/// Lazy-container prefetch alone doesn't establish that the footer is visible.
private struct CatalogPaginationFooter: View {
    let requestID: String
    let viewport: CGRect
    let load: () async -> Void
    @State private var isVisible = false

    var body: some View {
        indicator
            .id("catalog-pagination-footer")
            .task(id: "\(requestID)-\(isVisible)") {
                // Allow the newly appended grid to move the footer out of the
                // viewport before starting another request.
                try? await Task.sleep(for: .milliseconds(30))
                guard !Task.isCancelled, isVisible else { return }
                await load()
            }
    }

    @ViewBuilder
    private var indicator: some View {
        let viewport = viewport
        if #available(iOS 18.0, *) {
            ProgressView().padding()
                .onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
        } else {
            ProgressView().padding()
                .onGeometryChange(for: Bool.self) { proxy in
                    let frame = proxy.frame(in: .global)
                    return !viewport.isEmpty && !frame.isEmpty && viewport.intersects(frame)
                } action: { isVisible = $0 }
        }
    }
}

/// The rectangle is needed only by the iOS 17 pagination fallback. On newer
/// systems scroll visibility drives pagination directly; observing geometry
/// there would invalidate the entire card screen for every keyboard frame.
private struct CatalogPaginationViewport: ViewModifier {
    @Binding var viewport: CGRect

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
        } else {
            content.onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { viewport = $0 }
        }
    }
}

private struct CatalogSearchSortProgress: View {
    var title: LocalizedStringKey = "Sorting all matches…"
    let cancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(title)
            if let cancel { Button("Cancel", action: cancel) }
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .accessibilityIdentifier("catalog-search-sorting")
    }
}

struct CatalogGameCardsView<Header: View>: View {
    @EnvironmentObject private var projectionStore: CollectionProjectionStore
    let game: CardGame
    let sets: [CatalogSet]
    let catalog: any BrowseCatalogProviding
    @Binding var search: String
    var filters: CatalogBrowseFilters = .none
    var sort: CatalogBrowseSort = .recommended
    var onCancelSort: (() -> Void)?
    var onClearFilters: () -> Void = {}
    /// Every page the grid receives, so the owner can learn which finishes exist.
    var onCardsLoaded: ([CatalogCardSummary]) -> Void = { _ in }
    /// Shown above search results, for matches that are not cards.
    let header: Header

    @State private var searchStoppedAtLimit = false
    @State private var refreshedSets: [CatalogSet]?
    @State private var directoryNeedsReload = false
    @State private var viewport = CGRect.zero
    @State private var searchCards: [CatalogCardSummary] = []
    @State private var searchCursor: String?
    @State private var searchPageTask: Task<Void, Never>?
    @State private var searchIsLoading = false
    @State private var searchError: String?
    @State private var searchRevision = 0
    @State private var searchRequestKey: UUID?
    @State private var visitedSearchPositions: Set<CatalogSearchPosition> = []
    @State private var isVisible = false
    @State private var ownershipRevision: UInt?
    @State private var resultRows: [CatalogBrowsePresentation.Row] = []
    @State private var presentedCards: [CatalogCardSummary] = []
    @State private var presentedSort = CatalogBrowseSort.recommended
    @State private var presentedPriceRevision = 0
    @State private var searchScrollPosition = ScrollPosition(idType: String.self)
    @State private var priceCandidates: [CatalogCardSummary] = []
    @State private var priceQueue = CatalogVisiblePriceQueue()
    @State private var quotes: [String: CatalogBrowseQuote] = [:]
    @State private var priceScope = UUID()
    @State private var priceRevision = 0
    @State private var priceRetry = 0
    @State private var isLoadingPrices = false
    @State private var activePriceLoad: UUID?
    @State private var sortRetry = 0
    @State private var paginationRevision = 0
    @State private var activeSearchQuery: String?
    @State private var catalogUpdateSequence: UInt64?

    private struct PresentationRequest: Equatable {
        let cards: [CatalogCardSummary]
        let sets: [CatalogSet]
        let filters: CatalogBrowseFilters
        let sort: CatalogBrowseSort
        let ownershipRevision: UInt?
        let priceScope: UUID
        let priceRevision: Int
    }

    /// Deliberately excludes the card list: a newly visible tile or page must
    /// join the running loader rather than cancel its in-flight provider batch.
    private struct PriceRequest: Equatable {
        let scope: UUID
        let retry: Int
        let pricesAllCandidates: Bool
        let hasPending: Bool
    }

    private struct SortRequest: Equatable {
        let search: UUID
        let sort: CatalogBrowseSort
        let retry: Int
    }

    init(
        game: CardGame,
        sets: [CatalogSet],
        catalog: any BrowseCatalogProviding,
        search: Binding<String>,
        filters: CatalogBrowseFilters = .none,
        sort: CatalogBrowseSort = .recommended,
        onCancelSort: (() -> Void)? = nil,
        onClearFilters: @escaping () -> Void = {},
        onCardsLoaded: @escaping ([CatalogCardSummary]) -> Void = { _ in },
        @ViewBuilder header: () -> Header = { EmptyView() }
    ) {
        self.game = game
        self.sets = sets
        self.catalog = catalog
        self._search = search
        self.filters = filters
        self.sort = sort
        self.onCancelSort = onCancelSort
        self.onClearFilters = onClearFilters
        self.onCardsLoaded = onCardsLoaded
        self.header = header()
    }

    private var pricesAllCandidates: Bool { sort.needsPrices || filters.needsPrices }

    private var hasPendingPriceSlots: Bool {
        priceQueue.hasPending(from: pricesAllCandidates ? priceCandidates : nil)
    }

    private func nextPriceBatch() -> [CatalogCardSummary] {
        priceQueue.batch(from: pricesAllCandidates ? priceCandidates : nil)
    }

    private var hasUnattemptedPriceCandidates: Bool {
        priceQueue.hasPending(from: priceCandidates)
    }

    private var orderedSets: [CatalogSet] {
        CatalogSetOrdering.newestFirst(refreshedSets ?? sets)
    }

    private var filteredSets: [CatalogSet] { filters.restrictedSets(orderedSets) }

    private var ownershipIndex: CatalogOwnershipIndex {
        projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: [])
    }

    private var providerSearch: String {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? filters.illustrator ?? "" : text
    }

    private var isSearchQuery: Bool { CatalogCardSearchQuery.isEligible(CardNameSearch.normalize(providerSearch), for: game) }

    private var needsMoreMatchesToSort: Bool { sort != .recommended && searchCursor != nil }

    private var completeSortRequest: SortRequest? {
        guard needsMoreMatchesToSort, activeSearchQuery == providerSearch, let searchRequestKey else { return nil }
        return SortRequest(search: searchRequestKey, sort: sort, retry: sortRetry)
    }

    var body: some View {
        let owned = projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: [])
        let request = PresentationRequest(cards: needsMoreMatchesToSort ? [] : searchCards, sets: orderedSets,
            filters: filters, sort: sort, ownershipRevision: projectionStore.revision, priceScope: priceScope,
            priceRevision: priceRevision)
        let priceRequest = PriceRequest(scope: priceScope, retry: priceRetry,
                                        pricesAllCandidates: pricesAllCandidates,
                                        hasPending: !needsMoreMatchesToSort && hasPendingPriceSlots)
        return ScrollView {
            LazyVStack {
                header
                resultStatus
                searchContent(owned: owned)
            }
        }
        .modifier(CatalogPaginationViewport(viewport: $viewport))
        .scrollPosition($searchScrollPosition, anchor: .top)
        .task(id: request) { await preparePresentation(request, ownership: owned) }
        .task(id: priceRequest) { await loadResultPrices(request: priceRequest) }
        .task(id: completeSortRequest) {
            if let completeSortRequest { await completeSort(completeSortRequest) }
        }
        .onChange(of: sort) { _, _ in searchScrollPosition.scrollTo(edge: .top) }
        .onAppear {
            isVisible = true
            refreshOwnershipFilter()
        }
        .onDisappear {
            isVisible = false
            searchPageTask?.cancel()
            searchPageTask = nil
            searchRequestKey = nil
            searchIsLoading = false
        }
        .onChange(of: projectionStore.cardOwnershipRevision) { _, _ in refreshOwnershipFilter() }
        .onChange(of: sets) { oldSets, newSets in
            guard newSets != refreshedSets else { return }
            let previous = refreshedSets ?? oldSets
            refreshedSets = nil
            if directoryNeedsReload {
                directoryNeedsReload = false
                resetSearchContent()
            } else {
                updateVisibleContent(from: previous, to: newSets, publication: nil)
            }
        }
        .task { await observeCatalogUpdates() }
        .task(id: "\(providerSearch)-\(searchRevision)") {
            guard isSearchQuery else {
                clearSearchResults()
                return
            }
            let query = providerSearch
            if activeSearchQuery == query, !searchCards.isEmpty {
                if searchRequestKey == nil { searchRequestKey = UUID() }
                return
            }
            clearSearchResults()
            activeSearchQuery = query
            let requestKey = UUID()
            searchRequestKey = requestKey
            searchIsLoading = true
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await loadSearchPage(query: query, requestKey: requestKey, cursor: nil)
        }
        .onChange(of: filters) { _, _ in
            ownershipRevision = projectionStore.cardOwnershipRevision
            resetSearchContent()
        }
        .safeAreaPadding(.bottom, 24)
    }

    private func preparePresentation(_ request: PresentationRequest, ownership: CatalogOwnershipIndex) async {
        let quoteSnapshot = quotes
        let projection = Task.detached(priority: .userInitiated) {
            let candidates = CatalogBrowsePresentation.candidates(request.cards, filters: request.filters, ownership: ownership)
            guard !Task.isCancelled else { return (candidates, [CatalogBrowsePresentation.Row]()) }
            let rows = CatalogBrowsePresentation.rows(candidates, filters: request.filters, sort: request.sort,
                sets: request.sets, quotes: quoteSnapshot, ownership: ownership, groupPokemonPrintRuns: true)
            return (candidates, rows)
        }
        let result = await withTaskCancellationHandler { await projection.value } onCancel: { projection.cancel() }
        guard !Task.isCancelled, request.priceScope == priceScope,
              request.cards == searchCards else { return }
        if priceCandidates != result.0 { priceCandidates = result.0 }
        resultRows = result.1
        presentedCards = request.cards
        presentedSort = request.sort
        presentedPriceRevision = request.priceRevision
    }

    private func resetResultPrices() {
        priceScope = UUID()
        priceCandidates = []
        priceQueue = CatalogVisiblePriceQueue()
        resultRows = []
        presentedCards = []
        searchScrollPosition.scrollTo(edge: .top)
        quotes = [:]
        isLoadingPrices = false
        activePriceLoad = nil
    }

    private func loadResultPrices(request: PriceRequest) async {
        guard request.scope == priceScope, request.hasPending else { return }
        let load = UUID()
        activePriceLoad = load
        isLoadingPrices = true
        defer {
            if activePriceLoad == load {
                activePriceLoad = nil
                isLoadingPrices = false
            }
        }
        // Re-read the queue per batch so tiles or pages that arrived meanwhile
        // are picked up without restarting this task.
        while !Task.isCancelled, request.scope == priceScope {
            let batch = nextPriceBatch()
            guard !batch.isEmpty else { return }
            for await update in catalog.sortPriceUpdates(for: batch) {
                guard !Task.isCancelled, request.scope == priceScope else { return }
                var changed = false
                for card in batch {
                    let previous = quotes[card.id]
                    let merged = CatalogBrowseQuote.merging(update, id: card.id, previous: previous)
                    guard merged != previous else { continue }
                    quotes[card.id] = merged
                    changed = true
                }
                if changed { priceRevision += 1 }
            }
            guard !Task.isCancelled, request.scope == priceScope else { return }
            var changed = false
            for card in batch where quotes[card.id] == nil || quotes[card.id]?.status == .pending {
                quotes[card.id] = .failed
                changed = true
            }
            priceQueue.markChecked(batch.map(\.id))
            if changed { priceRevision += 1 }
            await Task.yield()
        }
    }

    private var isCheckingFilterPrices: Bool {
        filters.needsPrices && (isLoadingPrices || hasUnattemptedPriceCandidates)
    }

    private var hasFailedFilterPrices: Bool {
        filters.needsPrices && quotes.values.contains { $0.status == .failed }
    }

    @ViewBuilder private var resultStatus: some View {
        if !searchCards.isEmpty, !needsMoreMatchesToSort {
            if !sort.needsPrices, pricesAllCandidates, isLoadingPrices || hasUnattemptedPriceCandidates {
                Label("Checking market prices…", systemImage: "clock")
                    .font(.footnote)
            } else if !sort.needsPrices || (!isLoadingPrices && !hasUnattemptedPriceCandidates),
                      quotes.values.contains(where: \.canRetry) {
                Button("Retry Prices") {
                    Task {
                        let scope = priceScope
                        let ids = quotes.filter { $0.value.canRetry }.map(\.key)
                        await catalog.resetPriceResolution(for: ids)
                        guard scope == priceScope else { return }
                        priceQueue.reopen(ids)
                        priceRetry += 1
                    }
                }
                .font(.footnote)
            }
        }
    }

    private func completeSort(_ request: SortRequest) async {
        // The first page or a cancelled scroll footer may still own the cursor.
        while searchIsLoading, completeSortRequest == request {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        while !Task.isCancelled, completeSortRequest == request, searchError == nil {
            let previous = searchCursor
            await loadMoreSearch(query: providerSearch)
            if searchError != nil || searchCursor == previous { return }
            await Task.yield()
        }
    }

    private func refreshOwnershipFilter() {
        guard isVisible else { return }
        let previous = ownershipRevision
        ownershipRevision = projectionStore.cardOwnershipRevision
        if filters.ownership != .all, let previous, previous != ownershipRevision {
            resetSearchContent()
        }
    }

    @ViewBuilder
    private func searchContent(owned: CatalogOwnershipIndex) -> some View {
        if !isSearchQuery {
            ContentUnavailableView(
                "Keep typing",
                systemImage: "text.cursor",
                description: Text("Enter at least two characters.")
            )
        } else if needsMoreMatchesToSort {
            if let message = searchError {
                ContentUnavailableView("Couldn’t sort all matches", systemImage: "wifi.exclamationmark",
                                       description: Text(message))
                Button("Retry") {
                    searchError = nil
                    sortRetry += 1
                }
                .buttonStyle(.borderedProminent)
            } else {
                CatalogSearchSortProgress(cancel: onCancelSort)
            }
        } else if sort.needsPrices, !searchCards.isEmpty,
                  presentedCards != searchCards || isLoadingPrices || hasUnattemptedPriceCandidates
                    || presentedPriceRevision != priceRevision {
            CatalogSearchSortProgress(title: "Checking market prices…", cancel: onCancelSort)
        } else if (searchCards.isEmpty && searchIsLoading)
                    || (!searchCards.isEmpty && (presentedCards.isEmpty || presentedSort != sort)) {
            VStack(spacing: 12) {
                ProgressView()
                Text("Searching…")
                    .font(.headline)
            }
            .padding(.top, 80)
        } else if searchCards.isEmpty, let searchError {
            ContentUnavailableView(
                "Search failed",
                systemImage: "wifi.exclamationmark",
                description: Text(searchError)
            )
            Button("Retry") {
                if searchCursor != nil {
                    Task { await loadMoreSearch(query: providerSearch) }
                } else {
                    searchRevision += 1
                }
            }
                .buttonStyle(.borderedProminent)
        } else if searchCards.isEmpty, searchCursor != nil {
            Button("Continue search") { Task { await loadMoreSearch(query: providerSearch) } }
                .buttonStyle(.borderedProminent)
        } else if resultRows.isEmpty, filters.isActive, searchCursor == nil, searchError == nil,
                  !isLoadingPrices, (searchCards.isEmpty || !priceCandidates.isEmpty && !hasUnattemptedPriceCandidates) {
            ContentUnavailableView(
                hasFailedFilterPrices ? "Some prices couldn’t be checked" : "No matching cards",
                systemImage: "line.3.horizontal.decrease.circle",
                description: Text(hasFailedFilterPrices ? "Retry prices to check more cards against this filter."
                    : "Nothing matches this search with your filters.")
            )
            Button("Clear Filters", action: onClearFilters)
                .buttonStyle(.bordered)
        } else if searchCards.isEmpty {
            ContentUnavailableView(
                "No matching cards",
                systemImage: "magnifyingglass",
                description: Text(game == .pokemon ? "Try a card name or collector number." : "Try another card name.")
            )
        } else {
            if !resultRows.isEmpty {
                CatalogCardGrid(
                    groups: resultRows.map(\.group), catalog: catalog, owned: owned,
                    browseRows: resultRows, showsReleaseDate: sort.usesReleaseDate,
                    onTileShown: showCachedPrices,
                    onTileVisible: requestPricesForTile
                )
                .padding(12)
                .contentWidthLimit(.wide)
            }
            if let searchError {
                Text(searchError).font(.footnote).foregroundStyle(.secondary)
                Button("Retry") { Task { await loadMoreSearch(query: providerSearch) } }
                    .buttonStyle(.bordered)
            } else if searchCursor != nil,
                      filters.needsPrices && resultRows.isEmpty && isCheckingFilterPrices {
                EmptyView()
            } else if searchCursor != nil,
                      searchStoppedAtLimit || (filters.needsPrices && resultRows.isEmpty) {
                Button("Keep Searching") { Task { await loadMoreSearch(query: providerSearch) } }
                    .buttonStyle(.bordered)
            } else if searchCursor != nil, presentedCards == searchCards {
                CatalogPaginationFooter(
                    requestID: "\(searchRequestKey?.uuidString ?? "")-\(searchCursor ?? "")-\(paginationRevision)", viewport: viewport
                ) { requestVisibleSearchPage() }
            }
        }
    }

    private func searchStep(query: String, cursor: String?, isCurrent: () -> Bool) async
        -> CatalogFilteredPager.Fill<CatalogSearchPosition>? {
        let catalog = catalog
        let game = game
        let filters = filters
        let expands = game == .pokemon
        let requiresFinishEvidence = CatalogSearchFinishExpansion.needsExpansion(game: game, filters: filters)
            || filters.needsPrices
        let eligibleSets = expands || !filters.pokemonPrintRuns.isEmpty ? filteredSets : []
        let setsByID = Dictionary(eligibleSets.map { ($0.catalogID, $0) }, uniquingKeysWith: { first, _ in first })
        let searchSetIDs = filters.pokemonPrintRuns.isEmpty ? filters.setIDs : Set(setsByID.keys)
        if !filters.pokemonPrintRuns.isEmpty, searchSetIDs.isEmpty {
            return .init()
        }
        let owned = ownershipIndex
        let capturedOwnershipRevision = projectionStore.cardOwnershipRevision
        var expansion = CatalogSearchFinishExpansion()
        var discoveryFilters = filters
        discoveryFilters.price = nil
        return await CatalogFilteredPager.fill(
            from: CatalogSearchPosition(cursor: cursor),
            filters: discoveryFilters,
            limits: filters.isActive ? .init() : .init(targetMatchCount: 1, maxPagesPerFill: 1),
            expandFinishes: true,
            visitedPositions: visitedSearchPositions,
            existingIDs: Set(searchCards.map(\.id)),
            loadPage: CatalogFilteredPager.searchLoader { cursor in
                let page = try await catalog.searchCards(
                    named: query, game: game, setIDs: searchSetIDs, cursor: cursor
                )
                guard expands else { return page }
                let items = try await expansion.expand(page.items, setsByID: setsByID) { set in
                    if let slots = try? await catalog.completeLocalCards(in: set) { return slots }
                    guard requiresFinishEvidence else { return [] }
                    return try await Self.allCards(in: set, catalog: catalog)
                }
                return CatalogPage(items: items, nextCursor: page.nextCursor)
            },
            isOwned: { owned.owns($0) },
            resolvePrices: { _ in [:] },
            isCurrent: {
                isCurrent() && (filters.ownership == .all || projectionStore.cardOwnershipRevision == capturedOwnershipRevision)
            }
        )
    }

    /// A Pokémon set page is local and normally one page; follow any cursor anyway.
    private static func allCards(in set: CatalogSet, catalog: any BrowseCatalogProviding) async throws -> [CatalogCardSummary] {
        let result = await CatalogSetPageLoader.collect(from: nil, limit: nil) { cursor in
            try await catalog.cards(in: set, cursor: cursor)
        }
        if let error = result.error { throw error }
        return result.items
    }

    private func resetSearchContent() {
        clearSearchResults()
        searchRevision += 1
    }

    private func clearSearchResults() {
        searchPageTask?.cancel()
        searchPageTask = nil
        searchRequestKey = nil
        activeSearchQuery = nil
        resetResultPrices()
        searchCards = []
        searchCursor = nil
        visitedSearchPositions = []
        searchError = nil
        searchIsLoading = false
        searchStoppedAtLimit = false
    }

    private func updateVisibleContent(
        from oldDirectory: [CatalogSet], to newDirectory: [CatalogSet], publication: BrowseCatalogUpdate?
    ) {
        let oldOrder = CatalogSetOrdering.newestFirst(oldDirectory)
        let newOrder = CatalogSetOrdering.newestFirst(newDirectory)
        let oldScope = filters.isActive ? filters.restrictedSets(oldOrder) : oldOrder
        let newScope = filters.isActive ? filters.restrictedSets(newOrder) : newOrder
        let oldIDs = Set(oldScope.map(\.catalogID))
        let newIDs = Set(newScope.map(\.catalogID))
        let affectsSearchScope = newIDs.contains { id in
            publication?.affects(game: game, providerSetID: id.providerID) == true
        }
        let canGainMatches = isSearchQuery && (game == .pokemon || filters.isActive || searchCards.isEmpty)
            && affectsSearchScope
        if oldIDs != newIDs || (affectsSearchScope && searchIsLoading)
            || canGainMatches
            || searchCards.contains(where: { publication?.affects(game: game, providerSetID: $0.setID.providerID) == true }) {
            resetSearchContent()
        }
    }

    private func observeCatalogUpdates() async {
        let (updates, baseline) = await catalog.catalogUpdates(after: catalogUpdateSequence)
        guard !Task.isCancelled else { return }
        if catalogUpdateSequence == nil { catalogUpdateSequence = baseline }
        for await update in updates {
            guard !Task.isCancelled else { return }
            if update.affects(game: game) {
                if update.providerSetID != nil, !directoryNeedsReload {
                    let directory = try? await catalog.sets(for: game)
                    guard !Task.isCancelled else { return }
                    let previous = orderedSets
                    if let directory { refreshedSets = directory }
                    updateVisibleContent(from: previous, to: directory ?? previous, publication: update)
                } else {
                    // Clear old-generation rows before awaiting the new directory.
                    refreshedSets = []
                    directoryNeedsReload = true
                    resetSearchContent()
                }
            }
            catalogUpdateSequence = update.sequence ?? catalogUpdateSequence
        }
    }

    // Visibility starts a page, but the search owns it. A lazy footer can
    // disappear while the provider is still returning that same cursor.
    private func requestVisibleSearchPage() {
        guard !searchIsLoading, searchPageTask == nil,
              let cursor = searchCursor, let key = searchRequestKey else { return }
        let query = providerSearch
        searchPageTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            defer { if searchRequestKey == key { searchPageTask = nil } }
            guard searchRequestKey == key, searchCursor == cursor else { return }
            await loadMoreSearch(query: query)
        }
    }

    private func loadMoreSearch(query: String) async {
        guard !searchIsLoading, let cursor = searchCursor, let requestKey = searchRequestKey else { return }
        await loadSearchPage(query: query, requestKey: requestKey, cursor: cursor)
    }

    private func loadSearchPage(query: String, requestKey: UUID, cursor: String?) async {
        let isCurrent = { isVisible && providerSearch == query && searchRequestKey == requestKey }
        guard isCurrent() else { return }
        searchIsLoading = true
        searchError = nil
        defer {
            if searchRequestKey == requestKey {
                searchIsLoading = false
                if Task.isCancelled, cursor != nil { paginationRevision += 1 }
            }
        }
        guard let fill = await searchStep(query: query, cursor: cursor, isCurrent: isCurrent),
              !Task.isCancelled, isCurrent() else { return }
        searchCards += fill.matches
        onCardsLoaded(fill.matches)
        searchCursor = fill.position?.cursor
        visitedSearchPositions = fill.visitedPositions
        searchStoppedAtLimit = fill.stoppedAtPageLimit && filters.isActive
        searchError = fill.error?.localizedDescription
    }

    private func requestPricesForTile(_ group: CatalogCardDisplayGroup) {
        priceQueue.show(group.summaries)
    }

    /// Saved prices appear as soon as a tile does; no provider request.
    private func showCachedPrices(_ group: CatalogCardDisplayGroup) {
        let cards = priceQueue.takeCacheReads(group.summaries)
        guard !cards.isEmpty else { return }
        let scope = priceScope
        Task {
            let update = await catalog.cachedSortPriceUpdate(for: cards)
            guard scope == priceScope else { return }
            var changed = false
            for card in cards {
                let previous = quotes[card.id]
                let merged = CatalogBrowseQuote.merging(update, id: card.id, previous: previous)
                guard merged != previous else { continue }
                quotes[card.id] = merged
                changed = true
            }
            if changed { priceRevision += 1 }
        }
    }
}

/// A game's sets, grouped by release year when sorted by date. The owner
/// supplies sort and filter from its toolbar and handles opening a set.
private struct CatalogSetDirectoryContent<Leading: View>: View {
    @EnvironmentObject private var projectionStore: CollectionProjectionStore
    @EnvironmentObject private var setCompletionStore: CatalogSetCompletionStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let game: CardGame
    let sets: [CatalogSet]
    let catalog: any BrowseCatalogProviding
    let sort: CatalogSetListSort
    let filter: CatalogSetListFilter
    /// Shown above the sets, such as the sealed products entry.
    @ViewBuilder var leading: () -> Leading
    @AppStorage("pokemonMasterSetTier") private var masterSetTier: PokemonMasterSetTier = .standard

    private var columns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: 16, alignment: .top)]
        }
        return [
            GridItem(.flexible(), spacing: 16, alignment: .top),
            GridItem(.flexible(), spacing: 16, alignment: .top)
        ]
    }

    private var isChronological: Bool {
        sort == .newestFirst || sort == .oldestFirst
    }

    private func makeVisibleSets(owned: CatalogOwnershipIndex) -> [CatalogSet] {
        let filtered = sets.filter {
            filter.includes(
                $0, ownership: owned, completions: setCompletionStore.currentIndex(ownershipRevision: projectionStore.revision), tier: masterSetTier
            )
        }
        return CatalogSetOrdering.ordered(
            filtered,
            by: sort,
            ownership: owned,
            completions: setCompletionStore.currentIndex(ownershipRevision: projectionStore.revision),
            tier: masterSetTier
        )
    }

    var body: some View {
        let owned = projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: [])
        let visibleSets = makeVisibleSets(owned: owned)
        let groups = CatalogSetListGrouping.groups(for: visibleSets, sort: sort)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                leading()

                if visibleSets.isEmpty {
                    ContentUnavailableView(
                        filter == .started ? "No started sets" : "No matching sets",
                        systemImage: "square.stack.3d.up.slash",
                        description: Text(
                            filter == .started
                                ? "Add a card from this game to see its progress here."
                                : "No sets are available for this game yet."
                        )
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                } else if isChronological {
                    ForEach(groups) { group in
                        CatalogSetGroupSection(
                            group: group,
                            columns: columns,
                            catalog: catalog,
                            owned: owned,
                            completions: setCompletionStore.currentIndex(ownershipRevision: projectionStore.revision),
                            tier: masterSetTier
                        )
                    }
                } else {
                    CatalogSetGrid(
                        sets: visibleSets,
                        columns: columns,
                        catalog: catalog,
                        owned: owned,
                        completions: setCompletionStore.currentIndex(ownershipRevision: projectionStore.revision),
                        tier: masterSetTier
                    )
                }
            }
            .padding(16)
            .contentWidthLimit(.standard)
        }
        .safeAreaPadding(.bottom, 24)
    }
}

extension CatalogSetListFilter {
    func includes(
        _ set: CatalogSet,
        ownership: CatalogOwnershipIndex,
        completions: CatalogSetCompletionIndex? = nil,
        tier: PokemonMasterSetTier = .standard
    ) -> Bool {
        switch self {
        case .all:
            return true
        case .started:
            return (completions?.completion(for: set, tier: tier)
                ?? ownership.directoryProgress(for: set)).owned > 0
        }
    }
}

struct CatalogSetYearGroup: Identifiable {
    let title: String?
    let sets: [CatalogSet]

    var id: String { title ?? "all" }
}

enum CatalogSetListGrouping {
    static func groups(
        for orderedSets: [CatalogSet],
        sort: CatalogSetListSort
    ) -> [CatalogSetYearGroup] {
        guard !orderedSets.isEmpty else { return [] }

        guard sort == .newestFirst || sort == .oldestFirst else {
            return [CatalogSetYearGroup(title: nil, sets: orderedSets)]
        }

        var setsByYear: [Int: [CatalogSet]] = [:]
        var undated: [CatalogSet] = []
        let calendar = Calendar.current

        for set in orderedSets {
            guard let releaseDate = set.releaseDate else {
                undated.append(set)
                continue
            }
            let year = calendar.component(.year, from: releaseDate)
            setsByYear[year, default: []].append(set)
        }

        let years = setsByYear.keys.sorted {
            if sort == .oldestFirst { return $0 < $1 }
            return $0 > $1
        }
        var groups = years.compactMap { year -> CatalogSetYearGroup? in
            guard let sets = setsByYear[year], !sets.isEmpty else { return nil }
            return CatalogSetYearGroup(title: String(year), sets: sets)
        }
        if !undated.isEmpty {
            groups.append(CatalogSetYearGroup(title: "Release Date Unknown", sets: undated))
        }
        return groups
    }
}

private struct CatalogSetGroupSection: View {
    let group: CatalogSetYearGroup
    let columns: [GridItem]
    let catalog: any BrowseCatalogProviding
    let owned: CatalogOwnershipIndex
    let completions: CatalogSetCompletionIndex?
    let tier: PokemonMasterSetTier

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = group.title {
                Text(title.uppercased())
                    .font(.footnote.weight(.semibold))
                    .tracking(0.5)
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                    .padding(.top, 2)
            }

            CatalogSetGrid(
                sets: group.sets,
                columns: columns,
                catalog: catalog,
                owned: owned,
                completions: completions,
                tier: tier
            )
        }
    }
}

private struct CatalogSetGrid: View {
    @Environment(\.openCatalogSet) private var openCatalogSet
    let sets: [CatalogSet]
    let columns: [GridItem]
    let catalog: any BrowseCatalogProviding
    let owned: CatalogOwnershipIndex
    let completions: CatalogSetCompletionIndex?
    let tier: PokemonMasterSetTier

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
            ForEach(sets) { set in
                Button {
                    openCatalogSet(set)
                } label: {
                    CatalogSetTile(
                        set: set,
                        completion: completions?.completion(for: set, tier: tier)
                            ?? owned.directoryProgress(for: set),
                        catalog: catalog
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct CatalogSetCardsView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var projectionStore: CollectionProjectionStore
    @EnvironmentObject private var setCompletionStore: CatalogSetCompletionStore
    private let initialSet: CatalogSet
    @State private var refreshedSet: CatalogSet?
    private var set: CatalogSet { refreshedSet ?? initialSet }
    let catalog: any BrowseCatalogProviding
    @State private var cards: [CatalogCardSummary] = []
    @State private var cursor: String?
    @State private var isLoading = false
    @State private var error: String?
    @State private var search = ""
    @State private var sort: CatalogSetSort = .numberLowToHigh
    @State private var setFilters = CatalogBrowseFilters.none
    @State private var showsFilters = false
    @State private var browseQuotes: [String: CatalogBrowseQuote] = [:]
    /// The tier is a statement about what the user counts as a master set, not
    /// a per-set preference, so it should not reset every time a set is opened.
    @AppStorage("pokemonMasterSetTier") private var masterSetTier: PokemonMasterSetTier = .standard
    @State private var priceLoadState = CatalogPriceLoadState()
    @State private var explicitPriceScope: [CatalogCardSummary]?
    @State private var priceQueue = CatalogVisiblePriceQueue()
    @State private var contentGeneration = UUID()
    @StateObject private var presentation = CatalogSetPresentationStore()
    @State private var entryInterval: OSSignpostIntervalState?
    private var visibleGroups: [CatalogCardDisplayGroup] { presentation.groups }
    private var needsPrices: Bool { sort.needsPrices || setFilters.needsPrices }
    private var usesBrowsePresentation: Bool { sort.browseSort != .recommended || setFilters.isActive }
    private var finishOptions: [PhysicalVariant] {
        Array(Set(cards.flatMap(CatalogBrowseFilters.finishes))).sorted { $0.label < $1.label }
    }
    @State private var setProgress = SetCompletion(owned: 0, total: nil)
    @State private var priceLoadTask: Task<Void, Never>?
    @State private var isVisible = false
    @State private var viewport = CGRect.zero
    @State private var reloadAfterCurrentLoad = false
    @State private var isReloadingCatalog = false
    @State private var catalogUpdateSequence: UInt64?
    @State private var loadedPageCount = 0
    @State private var visitedPageCursors: Set<String> = []
    @State private var retryEntireSort = false
    @State private var paginationRevision = 0
    @State private var completeSortRequested = false
    @State private var isLoadingAllCards = false
    @State private var priceReloadAfterCurrentLoad = false
    @State private var queuedPricePriority: TaskPriority = .utility
    /// Cards whose tiles have stayed on screen. Without a price sort or
    /// filter, only these are priced: each price can cost a request.
    @State private var seenPriceTask: Task<Void, Never>?
    @State private var isScrolledPastTitle = false
    @ScaledMetric(relativeTo: .title) private var setTitleSize: CGFloat = 26

    private var headerSubtitle: String {
        [
            set.code.isEmpty ? nil : set.code.uppercased(),
            setProgress.total.map { "\($0) \(setProgress.unit)" },
            set.game.label
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    private struct PriceScopeInputs: Equatable {
        let search: String
        let tier: PokemonMasterSetTier
        let filters: CatalogBrowseFilters
        let ownershipRevision: UInt?
    }

    private var priceScopeInputs: PriceScopeInputs? {
        guard needsPrices else { return nil }
        return .init(search: search, tier: masterSetTier, filters: setFilters,
            ownershipRevision: setFilters.ownership == .all ? nil : projectionStore.cardOwnershipRevision)
    }

    init(set: CatalogSet, catalog: any BrowseCatalogProviding, initialFilters: CatalogBrowseFilters = .none) {
        self.initialSet = set
        self.catalog = catalog
        _setFilters = State(initialValue: initialFilters)
    }

    private func refreshVisibleGroups() {
        guard isVisible else { return }
        let owned = projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: [])
        presentation.update(.init(setID: set.catalogID, contentGeneration: contentGeneration,
            cards: cards, search: search, sort: sort, ownership: .all,
            ownershipRevision: projectionStore.revision, tier: masterSetTier, prices: displayPrices,
            officialCollectorCount: set.officialCollectorCount,
            browseFilters: usesBrowsePresentation ? setFilters : nil,
            browseQuotes: usesBrowsePresentation ? browseQuotes : [:], browseSet: set), owned: owned)
    }

    private var displayPrices: [String: Double] {
        OwnedCatalogPrice.displayPrices(for: cards, catalogPrices: browseQuotes.compactMapValues(\.amount),
            ownership: projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: []))
    }

    private var masterSetSlots: [CatalogCardSummary] {
        guard set.game == .pokemon, masterSetTier == .standard else { return cards }
        return cards.filter { !$0.isExpandedMasterSetVariant }
    }

    private var completionInputs: CatalogSetCompletionInputs {
        let isFullyLoaded = cursor == nil && !cards.isEmpty
        return CatalogSetCompletionInputs(
            set: set, slots: masterSetSlots, isFullyLoaded: isFullyLoaded,
            ownershipRevision: projectionStore.revision,
            completions: set.game == .pokemon && isFullyLoaded ? nil
                : setCompletionStore.currentIndex(ownershipRevision: projectionStore.revision),
            tier: masterSetTier
        )
    }

    var body: some View {
        let owned = projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: [])
        return ScrollView {
            // Only the card grid needs lazy layout. Keep the header's identity
            // and origin stable when a short loading state becomes a long grid.
            VStack {
                if (cards.isEmpty && isLoading) || (visibleGroups.isEmpty && presentation.isProjecting) {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Loading cards…")
                            .font(.headline)
                    }
                    .padding(.horizontal, 32)
                    .padding(.top, 80)
                    .accessibilityElement(children: .combine)
                }
                else if cards.isEmpty, let error {
                    ContentUnavailableView("Couldn't load this set", systemImage: "wifi.exclamationmark", description: Text(error))
                    Button("Retry") { Task { await load(reset: true) } }.buttonStyle(.borderedProminent)
                } else {
                    if set.physicalPrintingIDs?.isEmpty != true {
                        completionHeader
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                            .contentWidthLimit(.standard)
                    }
                    SetEditorialBanner(set: set, catalog: catalog)
                    sortScopeBanner
                    priceStatusBanner
                    if visibleGroups.isEmpty {
                        ContentUnavailableView(
                            "No matching cards",
                            systemImage: "magnifyingglass",
                            description: Text("Try another search or ownership filter.")
                        )
                        .padding(.top, 60)
                    } else {
                        CatalogCardGrid(
                            groups: visibleGroups,
                            catalog: catalog,
                            owned: owned,
                            showsReleaseDate: sort.browseSort.usesReleaseDate,
                            rowResolver: { group in
                                CatalogBrowsePresentation.displayRow(
                                    for: group,
                                    setDate: set.releaseDate,
                                    quotes: browseQuotes,
                                    ownership: owned
                                )
                            },
                            priceTriggerRevision: paginationRevision,
                            onTileShown: showCachedPrices,
                            onTileVisible: markTileSeen
                        )
                            .padding(12)
                            .contentWidthLimit(.wide)
                    }
                    if let error, !retryEntireSort {
                        Text(error).font(.footnote).foregroundStyle(.secondary)
                        Button("Retry") { Task { await load(reset: false) } }
                            .buttonStyle(.bordered)
                    } else if error == nil, cursor != nil, !isLoadingAllCards {
                        CatalogPaginationFooter(
                            requestID: "\(paginationRevision)-\(cursor ?? "")", viewport: viewport
                        ) { await load(reset: false) }
                    }
                }
            }
        }
        .modifier(CatalogPaginationViewport(viewport: $viewport))
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, scrolledDistance in
            if !isScrolledPastTitle, scrolledDistance > 56 {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isScrolledPastTitle = true
                }
            } else if isScrolledPastTitle, scrolledDistance <= 8 {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isScrolledPastTitle = false
                }
            }
        }
        .navigationTitle(set.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .safeAreaPadding(.bottom, 24)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if !isScrolledPastTitle {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(set.name)
                            .font(.system(size: setTitleSize, weight: .bold))
                            .tracking(-0.3)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.82)
                            .fixedSize(horizontal: false, vertical: true)
                        if !headerSubtitle.isEmpty {
                            Text(headerSubtitle)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 4)
                    .background(Color(uiColor: .systemBackground))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("catalog-set-header")
                }
                CatalogSearchField(text: $search,
                    prompt: CatalogIllustrators.supports(set.game) ? "Name, number, or illustrator" : "Name or number")
                if setFilters.isActive {
                    CatalogBrowseFilterChips(filters: $setFilters, sets: [set], finishOptions: finishOptions)
                }
            }
        }
        .modifier(CollectionFilterPresentation(isPresented: $showsFilters,
            filters: CatalogBrowseFilterSheet(isPresented: $showsFilters, filters: $setFilters, game: set.game,
                sets: [set], finishOptions: finishOptions,
                treatmentOptions: CatalogBrowseFacets().treatmentOptions(for: set.game), catalog: catalog,
                allowsSetSelection: false,
                knownIllustrators: Set(cards.flatMap { $0.illustratorCredits ?? [] }))))
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(set.name)
                    .font(.headline)
                    .lineLimit(1)
                    .opacity(isScrolledPastTitle ? 1 : 0)
                    .accessibilityHidden(!isScrolledPastTitle)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $sort) {
                        ForEach(CatalogSetSort.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort cards, \(sort.label)")

                CatalogBrowseFilterButton(activeCount: setFilters.activeCount) { showsFilters = true }
            }
        }
        .task(id: isVisible) {
            guard isVisible else { return }
            if reloadAfterCurrentLoad {
                await requestReload()
            } else if cards.isEmpty {
                await load(reset: true)
            } else if needsPrices || (shouldPrefetchPrices && hasDueShownPrices) {
                startPriceLoading(
                    for: contentGeneration,
                    whileLoadingCards: false,
                    priority: needsPrices ? .userInitiated : .utility,
                    queueIfBusy: false
                )
            }
        }
        .onAppear {
            isVisible = true
            entryInterval = PerformanceSignpost.beginInterval("Browse.firstUsable",
                id: PerformanceSignpost.makeID(), "state=pending")
            if !visibleGroups.isEmpty { endEntryInterval(displayed: true) }
            refreshVisibleGroups()
            if !cards.isEmpty, needsPrices || (shouldPrefetchPrices && hasDueShownPrices) {
                startPriceLoading(
                    for: contentGeneration,
                    whileLoadingCards: false,
                    priority: needsPrices ? .userInitiated : .utility,
                    queueIfBusy: false
                )
            }
        }
        .onDisappear {
            isVisible = false
            presentation.cancel()
            seenPriceTask?.cancel()
            seenPriceTask = nil
            endEntryInterval()
            if isLoading {
                if isReloadingCatalog { reloadAfterCurrentLoad = true }
                isReloadingCatalog = false
                contentGeneration = UUID()
                isLoading = false
            }
            isLoadingAllCards = false
            completeSortRequested = false
            priceLoadTask?.cancel()
            priceLoadTask = nil
            if priceLoadState.isLoading { priceLoadState.invalidate() }
            priceReloadAfterCurrentLoad = false
        }
        .onChange(of: cards) { _, _ in refreshVisibleGroups() }
        .onChange(of: visibleGroups) { _, groups in
            if !groups.isEmpty { endEntryInterval(displayed: true) }
        }
        .onChange(of: completionInputs, initial: true) { _, inputs in
            let owned = projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: [])
            setProgress = inputs.progress(ownership: owned)
        }
        .onChange(of: search) { _, _ in
            PerformanceSignpost.emitEvent("Browse.typing", "queryLength=\(search.count)")
            refreshVisibleGroups()
        }
        .onChange(of: setFilters) { _, _ in
            refreshVisibleGroups()
        }
        .onChange(of: priceScopeInputs) { _, scope in
            startPriceLoading(for: contentGeneration, whileLoadingCards: false,
                priority: scope == nil ? .utility : .userInitiated)
        }
        .onChange(of: browseQuotes) { _, _ in if usesBrowsePresentation { refreshVisibleGroups() } }
        .onChange(of: masterSetTier) { _, _ in refreshVisibleGroups() }
        .onChange(of: projectionStore.revision) { _, _ in refreshVisibleGroups() }
        .onChange(of: sort) { _, _ in
            refreshVisibleGroups()
            if !isLoadingAllCards, cursor != nil || isLoading {
                requestCompleteSort()
            }
        }
        .onChange(of: isLoading) { _, loading in
            if !loading, completeSortRequested { requestCompleteSort() }
        }
        .task(id: set.id) {
            let (updates, baseline) = await catalog.catalogUpdates(after: catalogUpdateSequence)
            guard !Task.isCancelled else { return }
            if catalogUpdateSequence == nil { catalogUpdateSequence = baseline }
            for await update in updates {
                guard !Task.isCancelled else { return }
                if update.affects(game: set.game, providerSetID: set.providerID) {
                    await requestReload()
                    guard !Task.isCancelled else { return }
                }
                catalogUpdateSequence = update.sequence ?? catalogUpdateSequence
            }
        }
    }

    private func endEntryInterval(displayed: Bool = false) {
        guard let entryInterval else { return }
        PerformanceSignpost.endInterval("Browse.firstUsable", entryInterval,
            displayed ? "state=displayed" : "state=cancelled")
        self.entryInterval = nil
    }

    @ViewBuilder
    private var sortScopeBanner: some View {
        if cursor != nil {
            VStack(alignment: .leading, spacing: 6) {
                if isLoadingAllCards {
                    Label("Loading remaining cards for sorting…", systemImage: "arrow.down.circle")
                } else {
                    Text("Sorting \(cards.count) loaded cards. More cards are available in this set.")
                    if retryEntireSort, let error { Text(error) }
                    Button(retryEntireSort ? "Retry Full Sort" : "Sort Entire Set", action: requestCompleteSort)
                        .disabled(isLoading)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .contentWidthLimit(.standard)
        }
    }

    private func requestCompleteSort() {
        completeSortRequested = true
        Task {
            guard isVisible, completeSortRequested, !isLoading else { return }
            completeSortRequested = false
            if cursor != nil { await load(reset: false, allRemainingPages: true) }
        }
    }

    @ViewBuilder
    private var priceStatusBanner: some View {
        if needsPrices {
            let ownership = projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: [])
            let slots = explicitPriceScope ?? []
            let effectiveQuotes = slots.map {
                CatalogBrowsePresentation.effectiveQuote($0, quoted: browseQuotes[$0.id], ownership: ownership)
            }
            let retryCount = slots.filter {
                browseQuotes[$0.id]?.canRetry == true && ownership.matchingRows(for: $0).isEmpty
            }.count
            let noQuoteCount = effectiveQuotes.filter { $0.status == .noQuote }.count
            let missingMappingCount = effectiveQuotes.filter { $0.status == .mappingPending }.count
            if priceLoadState.isLoading, !priceLoadState.hasLoadedPrices {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("\(effectiveQuotes.filter { $0.amount != nil }.count) of \(slots.count) matching finishes priced")
                    Spacer(minLength: 0)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 12)
            } else if !priceLoadState.isLoading,
                      retryCount > 0 || noQuoteCount > 0 || missingMappingCount > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    if missingMappingCount > 0 {
                        Label("Price mappings pending for \(missingMappingCount) finishes", systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if retryCount > 0 {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Label(
                                "Couldn't refresh prices for \(retryCount) finishes",
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Button("Retry") { retryPrices() }
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    if noQuoteCount > 0 {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Label(
                                "No USD quote for \(noQuoteCount) finishes",
                                systemImage: "info.circle"
                            )
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.top, 12)
                .accessibilityElement(children: .contain)
            }
        }
    }

    /// Magic sets showed completion in the set list and then nothing at all on
    /// the set screen. Same header, without the Pokémon-only tier control.
    private var completionHeader: some View {
        let title = set.game == .pokemon ? "\(masterSetTier.label) Set Progress" : "Set Progress"
        let fraction = setProgress.fraction ?? 0
        let ringTrim = max(fraction, setProgress.owned > 0 ? 0.03 : 0)

        // The ring only repeats the bar below it, so large text gets its room.
        let isLarge = dynamicTypeSize.isAccessibilitySize
        let countLayout = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 5))

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title.uppercased())
                        .font(.caption2.weight(.semibold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)

                    countLayout {
                        Text("\(setProgress.owned)")
                            .font(.title2.bold().monospacedDigit())
                            .foregroundStyle(.primary)
                            .contentTransition(.numericText())

                        Text(setProgress.total.map { "/ \($0) \(setProgress.unit)" } ?? "/ — \(setProgress.unit)")
                            .font(.subheadline.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)

                        if let total = setProgress.total, total > setProgress.owned {
                            Text("· \(total - setProgress.owned) left")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary.opacity(0.8))
                                .lineLimit(isLarge ? nil : 1)
                        }
                    }
                }

                Spacer(minLength: 0)

                if !isLarge, let percent = setProgress.fraction {
                    ZStack {
                        Circle()
                            .stroke(Color.primary.opacity(0.10), lineWidth: 3.5)
                        Circle()
                            .trim(from: 0, to: ringTrim)
                            .stroke(
                                Color.green,
                                style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                        Text(percent, format: .percent.precision(.fractionLength(0)))
                            .font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(setProgress.owned > 0 ? Color.green : Color.secondary)
                    }
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                }
            }

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                    if fraction > 0 || setProgress.owned > 0 {
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [.green, .mint],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(proxy.size.width * fraction, setProgress.owned > 0 ? 6 : 0))
                    }
                }
            }
            .frame(height: 5)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(setProgress.label)

            // Grand Master is only a choice when it adds slots to this set's checklist.
            // Use the full loaded checklist so search and ownership filters cannot hide the choice.
            if set.game == .pokemon, cards.contains(where: \.isExpandedMasterSetVariant) {
                Picker("Master set definition", selection: $masterSetTier) {
                    ForEach(PokemonMasterSetTier.allCases) { tier in
                        Text(tier.label).tag(tier)
                    }
                }
                .pickerStyle(.segmented)

                Text(masterSetTier.explanation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.thinMaterial)
                RadialGradient(
                    colors: [Color.green.opacity(0.14), .clear],
                    center: .topTrailing,
                    startRadius: 8,
                    endRadius: 180
                )
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(.quaternary, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }

    private func load(reset: Bool, preservingLoadedPages: Bool = false, allRemainingPages: Bool = false) async {
        guard !isLoading else { return }
        guard !allRemainingPages || cursor != nil else { return }
        let pagesToLoad = reset && preservingLoadedPages ? max(1, loadedPageCount) : 1
        let requestID = UUID()
        contentGeneration = requestID
        presentation.cancel()
        // A page load changes the card set even before its response arrives.
        // Invalidate any sort request for the previous set so its result cannot
        // strand the new page in a loading state or mark it fully priced.
        priceLoadTask?.cancel()
        priceLoadTask = nil
        priceLoadState.invalidate()
        priceReloadAfterCurrentLoad = false
        if reset {
            seenPriceTask?.cancel()
            seenPriceTask = nil
            browseQuotes.removeAll()
            explicitPriceScope = nil
            priceQueue = CatalogVisiblePriceQueue()
        }
        isLoading = true
        isReloadingCatalog = reset && preservingLoadedPages
        isLoadingAllCards = allRemainingPages
        defer {
            if contentGeneration == requestID {
                isLoading = false
                isReloadingCatalog = false
                isLoadingAllCards = false
                if reloadAfterCurrentLoad {
                    Task { await requestReload() }
                } else if !Task.isCancelled, priceLoadState.requestID == nil, !cards.isEmpty,
                          (priceReloadAfterCurrentLoad || (shouldPrefetchPrices && hasDueShownPrices)) {
                    let priority = queuedPricePriority
                    priceReloadAfterCurrentLoad = false
                    startPriceLoading(
                        for: requestID,
                        whileLoadingCards: false,
                        priority: priority
                    )
                }
            }
        }
        error = nil
        retryEntireSort = false
        do {
            if reset {
                let current = try await catalog.currentSet(for: set)
                guard contentGeneration == requestID, !Task.isCancelled else { return }
                refreshedSet = current
            }
            let result: CatalogSetPageLoader.Result
            if reset, let localCards = try await catalog.completeLocalCards(in: set) {
                result = .init(items: localCards, count: 1)
            } else {
                let requestedSet = set
                result = await CatalogSetPageLoader.collect(
                    from: reset ? nil : cursor, limit: allRemainingPages ? nil : pagesToLoad,
                    visitedCursors: reset ? [] : visitedPageCursors
                ) { cursor in
                    guard contentGeneration == requestID else { throw CancellationError() }
                    return try await catalog.cards(in: requestedSet, cursor: cursor)
                }
            }
            guard contentGeneration == requestID, !Task.isCancelled else { return }
            if let failure = result.error {
                if reset || result.count == 0 { throw failure }
                if let catalogError = failure as? BrowseCatalogError, case .unknownSet = catalogError { throw failure }
                error = failure.localizedDescription
                retryEntireSort = allRemainingPages
            }
            cards = deduplicated(reset ? result.items : cards + result.items)
            loadedPageCount = reset ? result.count : loadedPageCount + result.count
            if reset { paginationRevision += 1 }
            cursor = result.nextCursor
            visitedPageCursors = result.visitedCursors
            PerformanceSignpost.emitEvent("Browse.cardsPublished", "cards=\(cards.count) complete=\(cursor == nil)")
            refreshVisibleGroups()
            if completeSortRequested, cursor != nil { return }
            if needsPrices {
                startPriceLoading(
                    for: requestID,
                    whileLoadingCards: true,
                    priority: .userInitiated
                )
            } else if shouldPrefetchPrices {
                startPriceLoading(
                    for: requestID,
                    whileLoadingCards: true,
                    priority: .utility
                )
            }
        } catch {
            guard contentGeneration == requestID, !Task.isCancelled else { return }
            if let catalogError = error as? BrowseCatalogError, case .unknownSet = catalogError {
                // A withdrawn set must not retain selectable old-generation rows.
                cards = []
                cursor = nil
                loadedPageCount = 0
                visitedPageCursors = []
                refreshVisibleGroups()
            }
            self.error = error.localizedDescription
            retryEntireSort = allRemainingPages && cursor != nil
            if needsPrices, !cards.isEmpty {
                startPriceLoading(for: requestID, whileLoadingCards: true, priority: .userInitiated)
            }
        }
    }

    private func requestReload() async {
        guard isVisible, !isLoading else {
            reloadAfterCurrentLoad = true
            return
        }
        reloadAfterCurrentLoad = false
        await load(reset: true, preservingLoadedPages: true)
    }

    private var shouldPrefetchPrices: Bool {
        !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// Every price slot (each card and its explicit finishes) on this screen.
    private var allPriceSlots: [CatalogCardSummary] {
        deduplicated(cards + cards.flatMap(CatalogBrowseFilters.explicitFinishes))
    }

    /// Slots belonging to tiles that have been on screen.
    private var shownPriceCandidates: [CatalogCardSummary] {
        allPriceSlots.filter { priceQueue.wasShown($0) }
    }

    private var hasDueShownPrices: Bool {
        let now = Date.now
        return priceQueue.hasPending(from: shownPriceCandidates, isDue: { isPriceCheckDue($0, now: now) })
    }

    /// Unchecked slots are due; finished checks age out so the catalog can
    /// revalidate old prices and negative answers.
    private func isPriceCheckDue(_ card: CatalogCardSummary, now: Date) -> Bool {
        guard let checkedAt = priceQueue.checkedAt(card.id) else { return true }
        let age = now.timeIntervalSince(checkedAt)
        let maxAge: TimeInterval = browseQuotes[card.id]?.amount == nil ? 6 * 3600 : 24 * 3600
        return age < 0 || age >= maxAge
    }

    /// A tile's slots, including finishes the display group folds together.
    private func priceSlots(for group: CatalogCardDisplayGroup) -> [CatalogCardSummary] {
        let providerIDs = Set(group.summaries.map(\.providerID))
        return allPriceSlots.filter { providerIDs.contains($0.providerID) }
    }

    /// Saved prices appear as soon as a tile does; no provider request.
    private func showCachedPrices(_ group: CatalogCardDisplayGroup) {
        let slots = priceQueue.takeCacheReads(priceSlots(for: group))
        guard !slots.isEmpty else { return }
        let generation = contentGeneration
        Task {
            let update = await catalog.cachedSortPriceUpdate(for: slots)
            guard generation == contentGeneration else { return }
            for card in slots {
                browseQuotes[card.id] = CatalogBrowseQuote.merging(update, id: card.id, previous: browseQuotes[card.id])
            }
        }
    }

    private func markTileSeen(_ group: CatalogCardDisplayGroup) {
        let now = Date.now
        let isDue = priceQueue.show(priceSlots(for: group), isDue: { isPriceCheckDue($0, now: now) })
        guard isDue, !needsPrices, seenPriceTask == nil else { return }
        // Tiles that settle together go out as one request.
        seenPriceTask = Task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            seenPriceTask = nil
            if priceLoadState.requestID != nil {
                priceReloadAfterCurrentLoad = true
                queuedPricePriority = .utility
                return
            }
            startPriceLoading(for: contentGeneration, whileLoadingCards: false, priority: .utility)
        }
    }

    private func startPriceLoading(
        for expectedContentGeneration: UUID,
        whileLoadingCards: Bool,
        priority: TaskPriority,
        queueIfBusy: Bool = true
    ) {
        // Pagination owns the card-content transition. A sort-change task must
        // not snapshot the old card set while that transition is in flight;
        // the page load will start the price request after its page is applied.
        guard isVisible, !cards.isEmpty,
              expectedContentGeneration == contentGeneration else { return }

        guard needsPrices || shouldPrefetchPrices else {
            priceLoadTask?.cancel()
            priceLoadTask = nil
            priceLoadState.invalidate()
            explicitPriceScope = nil
            return
        }

        if !whileLoadingCards && isLoading {
            guard queueIfBusy else { return }
            priceReloadAfterCurrentLoad = true
            queuedPricePriority = priority
            return
        }

        let scope = needsPrices ? CatalogBrowsePresentation.setPriceCandidates(cards, in: set, search: search,
            tier: masterSetTier, filters: setFilters,
            ownership: projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: [])) : nil
        if priceLoadState.requestID != nil {
            guard explicitPriceScope != scope else { return }
            priceLoadTask?.cancel()
            priceLoadTask = nil
            priceLoadState.invalidate()
        }
        explicitPriceScope = scope
        let now = Date.now
        let requestedCards = priceQueue.batch(from: scope ?? shownPriceCandidates, limit: .max,
                                              isDue: { isPriceCheckDue($0, now: now) })
        priceReloadAfterCurrentLoad = false
        guard !requestedCards.isEmpty else { return }
        let requestID = UUID()
        priceLoadState.begin(requestID: requestID)
        priceLoadTask = Task(priority: priority) {
            await loadPrices(
                for: expectedContentGeneration,
                requestID: requestID,
                cards: requestedCards,
                whileLoadingCards: whileLoadingCards
            )
        }
    }

    private func loadPrices(
        for expectedContentGeneration: UUID,
        requestID: UUID,
        cards requestedCards: [CatalogCardSummary],
        whileLoadingCards: Bool
    ) async {
        var didComplete = false
        defer {
            if priceLoadState.requestID == requestID {
                self.priceLoadState.finish(
                    requestID: requestID,
                    loaded: didComplete
                )
                self.priceLoadTask = nil
                if didComplete,
                   priceReloadAfterCurrentLoad,
                   !isLoading,
                   needsPrices || shouldPrefetchPrices {
                    let priority = queuedPricePriority
                    priceReloadAfterCurrentLoad = false
                    startPriceLoading(
                        for: expectedContentGeneration,
                        whileLoadingCards: false,
                        priority: priority
                    )
                }
            }
        }
        guard !requestedCards.isEmpty,
              whileLoadingCards || !isLoading else { return }
        let requestIdentity = CatalogPriceRequestIdentity(
            contentGeneration: expectedContentGeneration,
            requestID: requestID
        )
        guard requestIdentity.matches(
            contentGeneration: contentGeneration,
            requestID: priceLoadState.requestID,
            isCancelled: Task.isCancelled
        ) else { return }
        for await update in catalog.sortPriceUpdates(for: requestedCards) {
            guard requestIdentity.matches(
                contentGeneration: contentGeneration,
                requestID: priceLoadState.requestID,
                isCancelled: Task.isCancelled
            ) else { return }
            for card in requestedCards {
                browseQuotes[card.id] = CatalogBrowseQuote.merging(update, id: card.id, previous: browseQuotes[card.id])
            }
        }
        guard requestIdentity.matches(
            contentGeneration: contentGeneration,
            requestID: priceLoadState.requestID,
            isCancelled: Task.isCancelled
        ) else { return }
        for card in requestedCards where browseQuotes[card.id] == nil {
            browseQuotes[card.id] = .failed
        }
        let checkedAt = Date.now
        priceQueue.markChecked(requestedCards.map(\.id), at: checkedAt)
        // Completion means the ordering stream drained. A slot can resolve to
        // no USD price (or be a virtual print-run slot), so price-map coverage
        // is not a valid definition of whether loading finished.
        didComplete = true
    }

    private func retryPrices() {
        guard needsPrices, !cards.isEmpty else { return }
        let ownership = projectionStore.snapshot?.ownership ?? CatalogOwnershipIndex(rows: [])
        let retryIDs = (explicitPriceScope ?? []).filter {
            browseQuotes[$0.id]?.canRetry == true && ownership.matchingRows(for: $0).isEmpty
        }.map(\.id)
        guard !retryIDs.isEmpty else { return }
        let generation = contentGeneration
        priceLoadTask?.cancel()
        priceLoadTask = nil
        priceReloadAfterCurrentLoad = false
        priceLoadState.invalidate()
        Task { @MainActor in
            await catalog.resetPriceResolution(for: retryIDs)
            guard !Task.isCancelled, generation == contentGeneration else { return }
            priceQueue.reopen(retryIDs)
            startPriceLoading(
                for: generation,
                whileLoadingCards: false,
                priority: .userInitiated
            )
        }
    }

    private func deduplicated(_ values: [CatalogCardSummary]) -> [CatalogCardSummary] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0.id).inserted }
    }
}

/// Which cards Browse should check prices for. Shared by the game page and
/// the set screen so both follow one rule: seeing a tile queues its cards,
/// and only a finished check removes them. A check cut short by leaving the
/// screen stays due, so returning tiles ask again.
struct CatalogVisiblePriceQueue: Equatable {
    private var shown: [String: CatalogCardSummary] = [:]
    /// First-appearance order, so the most recently shown tiles price first.
    private var order: [String] = []
    private var checked: [String: Date] = [:]
    private var cacheRead: Set<String> = []

    /// Records tiles on screen. True when any of them still needs a check.
    @discardableResult
    mutating func show(_ cards: [CatalogCardSummary], isDue: ((CatalogCardSummary) -> Bool)? = nil) -> Bool {
        for card in cards where shown[card.id] != card {
            if shown[card.id] == nil { order.append(card.id) }
            shown[card.id] = card
        }
        return cards.contains { isDue?($0) ?? (checked[$0.id] == nil) }
    }

    /// The next cards to check: every due candidate when a price sort or
    /// filter needs them all, otherwise due tiles that have been on screen.
    func batch(from candidates: [CatalogCardSummary]?, limit: Int = 24,
               isDue: ((CatalogCardSummary) -> Bool)? = nil) -> [CatalogCardSummary] {
        let due = { (card: CatalogCardSummary) in isDue?(card) ?? (checked[card.id] == nil) }
        if let candidates { return Array(candidates.lazy.filter(due).prefix(limit)) }
        return Array(order.reversed().lazy.compactMap { shown[$0] }.filter(due).prefix(limit))
    }

    func hasPending(from candidates: [CatalogCardSummary]?, isDue: ((CatalogCardSummary) -> Bool)? = nil) -> Bool {
        !batch(from: candidates, limit: 1, isDue: isDue).isEmpty
    }

    func wasShown(_ card: CatalogCardSummary) -> Bool { shown[card.id] != nil }
    func checkedAt(_ id: String) -> Date? { checked[id] }

    mutating func markChecked<S: Sequence>(_ ids: S, at date: Date = .now) where S.Element == String {
        for id in ids { checked[id] = date }
    }

    mutating func reopen<S: Sequence>(_ ids: S) where S.Element == String {
        for id in ids { checked[id] = nil }
    }

    /// Cards whose saved prices have not been read yet. Reading them costs
    /// no provider request, so it happens as soon as a tile appears.
    mutating func takeCacheReads(_ cards: [CatalogCardSummary]) -> [CatalogCardSummary] {
        cards.filter { cacheRead.insert($0.id).inserted }
    }
}

/// Reports a tile to its screen: at once for saved prices, and again once it
/// has stayed in the viewport long enough to justify a provider request, so
/// a fast scroll past hundreds of cards sends none.
private struct CatalogTilePriceTrigger: ViewModifier {
    let group: CatalogCardDisplayGroup
    let revision: Int
    let onShown: (CatalogCardDisplayGroup) -> Void
    let onSettled: (CatalogCardDisplayGroup) -> Void
    @State private var isOnScreen = false

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange(threshold: 0.2) { isOnScreen = $0 }
            .task(id: TriggerID(group: group.id, revision: revision, isOnScreen: isOnScreen)) {
                guard isOnScreen else { return }
                onShown(group)
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                onSettled(group)
            }
    }

    private struct TriggerID: Equatable {
        let group: CatalogCardDisplayGroup.ID
        let revision: Int
        let isOnScreen: Bool
    }
}

private struct CatalogCardGrid: View {
    let groups: [CatalogCardDisplayGroup]
    let catalog: any BrowseCatalogProviding
    let owned: CatalogOwnershipIndex
    let prices: [String: Double]
    let browseRows: [String: CatalogBrowsePresentation.Row]
    let showsReleaseDate: Bool
    let rowResolver: ((CatalogCardDisplayGroup) -> CatalogBrowsePresentation.Row)?
    let priceTriggerRevision: Int
    let onTileShown: (CatalogCardDisplayGroup) -> Void
    let onTileVisible: (CatalogCardDisplayGroup) -> Void
    /// Adaptive so the catalog gains columns with the window instead of stretching
    /// two of them across a thirteen-inch iPad. Top alignment locks neighboring
    /// cards across each row regardless of title or finish-list height.
    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 12, alignment: .top)]

    init(
        groups: [CatalogCardDisplayGroup],
        catalog: any BrowseCatalogProviding,
        owned: CatalogOwnershipIndex,
        prices: [String: Double] = [:],
        browseRows: [CatalogBrowsePresentation.Row] = [],
        showsReleaseDate: Bool = false,
        rowResolver: ((CatalogCardDisplayGroup) -> CatalogBrowsePresentation.Row)? = nil,
        priceTriggerRevision: Int = 0,
        onTileShown: @escaping (CatalogCardDisplayGroup) -> Void = { _ in },
        onTileVisible: @escaping (CatalogCardDisplayGroup) -> Void = { _ in }
    ) {
        self.groups = groups
        self.catalog = catalog
        self.owned = owned
        self.prices = prices
        self.browseRows = Dictionary(browseRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.showsReleaseDate = showsReleaseDate
        self.rowResolver = rowResolver
        self.priceTriggerRevision = priceTriggerRevision
        self.onTileShown = onTileShown
        self.onTileVisible = onTileVisible
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(groups) { group in
                let resolvedRow = browseRows[group.id] ?? rowResolver?(group)
                let displayGroup = resolvedRow?.group ?? group
                CatalogCardDisplayGroupTile(
                    group: displayGroup,
                    catalog: catalog,
                    owned: owned,
                    prices: prices,
                    browseRow: resolvedRow,
                    showsReleaseDate: showsReleaseDate
                )
                .modifier(CatalogTilePriceTrigger(group: displayGroup, revision: priceTriggerRevision, onShown: onTileShown,
                                                  onSettled: onTileVisible))
            }
        }
        .scrollTargetLayout()
    }
}

private struct CatalogCardDisplayGroupTile: View {
    @Environment(\.colorScheme) private var colorScheme
    let group: CatalogCardDisplayGroup
    let catalog: any BrowseCatalogProviding
    let owned: CatalogOwnershipIndex
    let prices: [String: Double]
    let browseRow: CatalogBrowsePresentation.Row?
    let showsReleaseDate: Bool
    @State private var recoveredArtwork: (id: String, url: URL?, productID: String?)?
    @State private var failedArtworkID: String?

    private var preferred: CatalogCardSummary { group.preferredSummary }

    private var tileImageURL: URL? {
        (recoveredArtwork?.id == preferred.id ? recoveredArtwork?.url : nil) ?? preferred.imageURL
    }

    private var catalogArtworkIsMissing: Bool {
        CatalogCardArtworkSource(
            game: preferred.game, setCode: preferred.setCode, collectorNumber: preferred.collectorNumber,
            thumbnailURL: preferred.thumbnailURL, imageURL: preferred.imageURL, prefersFullSize: false,
            limitlessArtworkAuthorized: preferred.limitlessArtworkAuthorized,
            providerID: preferred.providerID, providerSetID: preferred.setID.providerID
        ).primaryURL == nil
    }

    private var artworkRecoveryID: String? {
        catalogArtworkIsMissing || failedArtworkID == preferred.id ? preferred.id : nil
    }

    /// True once nothing is left to try: recovered, or answered with nothing
    /// better. False only when the details request itself failed.
    @discardableResult
    private func recoverArtwork(for summary: CatalogCardSummary) async -> Bool {
        guard recoveredArtwork?.id != summary.id else { return true }
        guard let details = try? await catalog.details(for: summary) else { return false }
        guard !Task.isCancelled else { return true }
        let displayURL = details.card.displayImageURL
        let url = displayURL == summary.imageURL || displayURL == summary.thumbnailURL ? nil : displayURL
        let variants = details.card.variantEvidence.catalogVariants
        let variant = summary.masterSetVariant ?? (variants.count == 1 ? variants.first : nil)
        let productID = TCGplayerLinkBuilder.destination(
            for: details.card, variant: variant, pokemonPrintRun: summary.pokemonPrintRun
        )?.productID
        guard url != nil || productID != nil else { return true }
        recoveredArtwork = (summary.id, url, productID)
        return true
    }

    private var openingSummary: CatalogCardSummary {
        browseRow?.representative ?? preferred
    }

    private var releaseLabel: String? {
        guard showsReleaseDate, let browseRow else { return nil }
        guard let date = browseRow.releaseDate else { return "Release date unknown" }
        return "\(browseRow.usesSetDate ? "Set release" : "Released") \(CatalogBrowseSort.releaseDateLabel(date))"
    }

    private var cardSurface: Color {
        colorScheme == .dark
            ? Color(red: 0.085, green: 0.09, blue: 0.11)
            : Color(uiColor: .secondarySystemGroupedBackground)
    }

    var body: some View {
        let ownedCounts = Dictionary(
            group.summaries.map { ($0.id, owned.quantity(of: $0)) },
            uniquingKeysWith: { first, _ in first }
        )
        let totalOwned = ownedCounts.values.reduce(0, +)
        let rows = CatalogFinishLedgerItem.rows(
            for: group,
            browseRow: browseRow,
            fallbackPrices: prices,
            ownedCounts: ownedCounts
        )
        return VStack(alignment: .leading, spacing: 0) {
            NavigationLink {
                CatalogCardDetailView(
                    summary: openingSummary, catalog: catalog, openingFinishID: openingSummary.masterSetVariant?.id
                )
                .toolbar(.visible, for: .navigationBar)
            } label: {
                cardMainContent(totalOwnedQuantity: totalOwned)
            }
            .buttonStyle(.plain)

            if !rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        NavigationLink {
                            CatalogCardDetailView(
                                summary: row.summary,
                                catalog: catalog,
                                openingFinishID: row.summary.masterSetVariant?.id
                            )
                            .toolbar(.visible, for: .navigationBar)
                        } label: {
                            CatalogFinishLedgerRow(
                                label: row.label,
                                style: row.style,
                                amount: row.amount,
                                statusLabel: row.statusLabel,
                                staleAlertLabel: row.staleAlertLabel,
                                freshnessLabel: row.freshnessLabel,
                                ownedCount: row.ownedCount
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.quaternary, lineWidth: 1)
        }
    }

    private func cardMainContent(totalOwnedQuantity: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CatalogArtworkView(
                thumbnailURL: preferred.thumbnailURL,
                imageURL: tileImageURL,
                game: preferred.game,
                setCode: preferred.setCode,
                collectorNumber: preferred.collectorNumber,
                limitlessArtworkAuthorized: preferred.limitlessArtworkAuthorized,
                providerID: preferred.providerID,
                providerSetID: preferred.setID.providerID,
                marketProductID: recoveredArtwork?.id == preferred.id ? recoveredArtwork?.productID : nil,
                onPhaseChange: { if $0 == .failed { failedArtworkID = preferred.id } }
            )
            .task(id: artworkRecoveryID) {
                guard artworkRecoveryID != nil else { return }
                // Same dwell as prices, through the same shared detail cache,
                // so a fast scroll recovers no artwork. A temporary failure
                // retries twice, then waits for the tile to return.
                for delay in [350, 3_000, 15_000] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled else { return }
                    if await recoverArtwork(for: preferred) { return }
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(0.727, contentMode: .fit)
            .background(Color.black.opacity(colorScheme == .dark ? 0.28 : 0.04))
            .overlay(alignment: .topTrailing) {
                if totalOwnedQuantity > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.green)
                        Text("\(totalOwnedQuantity)")
                            .font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay {
                        Capsule()
                            .stroke(Color.green.opacity(0.45), lineWidth: 1)
                    }
                    .padding(7)
                    .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(preferred.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if let notice = preferred.collectionAvailabilityNotice {
                    Text(notice)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if let releaseLabel {
                    Text(releaseLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(preferred.setAndCollectorLabel)
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.top, 9)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("catalog-card-tile-main")
        .accessibilityLabel(
            CatalogFinishLedgerItem.cardAccessibilityLabel(
                for: group,
                browseRow: browseRow,
                fallbackPrices: prices,
                totalOwnedQuantity: totalOwnedQuantity,
                releaseLabel: releaseLabel
            )
        )
    }
}

private struct CatalogFinishLedgerRow: View {
    let label: String
    let style: CatalogFinishVisualStyle
    let amount: Double?
    let statusLabel: String?
    let staleAlertLabel: String?
    let freshnessLabel: String?
    let ownedCount: Int

    private var symbolName: String {
        switch style {
        case .specialTreatment, .foil: return "sparkles"
        case .etched: return "diamond.fill"
        case .reverse: return "sparkle"
        case .pokeBall, .masterBall: return "circle.inset.filled"
        case .matte: return "square"
        }
    }

    private var accentColor: Color {
        switch style {
        case .specialTreatment: return .orange
        case .foil: return .indigo
        case .etched: return .teal
        case .reverse: return .cyan
        case .pokeBall: return .pink
        case .masterBall: return .purple
        case .matte: return .secondary
        }
    }

    private var labelColor: Color {
        switch style {
        case .specialTreatment: return .orange
        case .foil: return Color(red: 0.80, green: 0.76, blue: 1.0)
        case .etched: return Color(red: 0.65, green: 0.94, blue: 0.90)
        case .reverse: return Color(red: 0.70, green: 0.90, blue: 1.0)
        case .pokeBall: return Color(red: 1.0, green: 0.78, blue: 0.84)
        case .masterBall: return Color(red: 0.89, green: 0.76, blue: 1.0)
        case .matte: return .secondary
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    private var effectiveAccentColor: Color {
        if colorScheme == .dark, style == .foil {
            return Color(red: 0.65, green: 0.55, blue: 0.98)
        }
        return accentColor
    }

    private var effectiveLabelColor: Color {
        guard colorScheme == .dark else {
            return style.isMatte ? .secondary : accentColor
        }
        return labelColor
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.primary.opacity(0.06))
                .frame(height: 0.5)

            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: symbolName)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(effectiveAccentColor.opacity(style.isMatte ? 0.75 : 1))
                        Text(label)
                            .font(.caption.weight(style.isMatte ? .medium : .semibold))
                            .foregroundStyle(effectiveLabelColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .allowsTightening(true)
                    }

                    Spacer(minLength: 4)

                    if let amount {
                        HStack(spacing: 2) {
                            if ownedCount > 0 {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            Text(amount, format: .currency(code: "USD"))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .lineLimit(1)
                        }
                        .foregroundStyle(ownedCount > 0 ? Color.green : (style.isMatte ? Color.primary.opacity(0.88) : Color.primary))
                        .fixedSize(horizontal: true, vertical: false)
                    } else if let statusLabel {
                        HStack(spacing: 3) {
                            if ownedCount > 0 {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.green)
                            }
                            Text(statusLabel)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    } else if ownedCount > 0 {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.green)
                    }
                }

                if let staleAlertLabel {
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text(staleAlertLabel)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.orange)
                }
            }
            .padding(.leading, 10.5)
            .padding(.trailing, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    if style.isMatte {
                        Color.primary.opacity(0.015)
                    } else {
                        LinearGradient(
                            colors: [effectiveAccentColor.opacity(0.13), effectiveAccentColor.opacity(0.015)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                    if ownedCount > 0 {
                        Color.green.opacity(0.07)
                    }
                }
            }
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(effectiveAccentColor.opacity(style.isMatte ? 0.35 : 0.9))
                    .frame(width: 2.5)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .accessibilityIdentifier("catalog-finish-ledger-row")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        let ownership = ownedCount > 0 ? ", Owned quantity \(ownedCount)" : ", Not owned"
        let price = amount.map { ", price \($0.formatted(.currency(code: "USD")))" }
            ?? statusLabel.map { ", \($0)" } ?? ""
        let freshness = freshnessLabel.map { ", \($0)" }
            ?? staleAlertLabel.map { ", price alert \($0)" } ?? ""
        return "\(label)\(ownership)\(price)\(freshness)"
    }
}

struct CatalogVariantChipWrap: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        layoutFrames(width: proposal.width ?? .greatestFiniteMagnitude, subviews: subviews).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let result = layoutFrames(width: bounds.width, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func layoutFrames(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        let availableWidth = max(width, 1)
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var contentWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(
                ProposedViewSize(width: availableWidth, height: nil)
            )
            if x > 0, x + size.width > availableWidth {
                contentWidth = max(contentWidth, x - horizontalSpacing)
                y += lineHeight + verticalSpacing
                x = 0
                lineHeight = 0
            }
            frames.append(CGRect(x: x, y: y, width: size.width, height: size.height))
            x += size.width + horizontalSpacing
            lineHeight = max(lineHeight, size.height)
            contentWidth = max(contentWidth, x - horizontalSpacing)
        }

        return (
            frames,
            CGSize(width: min(contentWidth, availableWidth), height: y + lineHeight)
        )
    }
}

struct CatalogArtworkView: View {
    let thumbnailURL: URL?
    let imageURL: URL?
    var prefersFullSize = false
    var game: CardGame? = nil
    var setCode: String? = nil
    var collectorNumber: String? = nil
    var limitlessArtworkAuthorized: Bool? = nil
    var providerID: String? = nil
    var providerSetID: String? = nil
    /// The exact marketplace product, pictured only after every catalog source.
    var marketProductID: String? = nil
    var onPhaseChange: ((CatalogImageLoadPhase) -> Void)? = nil

    private var artworkSource: CatalogCardArtworkSource {
        CatalogCardArtworkSource(
            game: game,
            setCode: setCode,
            collectorNumber: collectorNumber,
            thumbnailURL: thumbnailURL,
            imageURL: imageURL,
            prefersFullSize: prefersFullSize,
            limitlessArtworkAuthorized: limitlessArtworkAuthorized,
            providerID: providerID,
            providerSetID: providerSetID,
            marketProductID: marketProductID
        )
    }

    var body: some View {
        CatalogCachedImage(
            url: artworkSource.primaryURL,
            fallbacks: artworkSource.fallbacks,
            onPhaseChange: onPhaseChange
        )
        // Clip the fitted picture, not the frame around it: a product photo
        // is slightly narrower than the frame, so a frame clip misses its
        // white JPEG corners.
        .clipShape(PrintedCardShape())
        .aspectRatio(0.727, contentMode: .fit)
    }
}

/// A printed card's own corner, about 5% of its width (measured on TCGplayer
/// product photos, whose JPEG corners are white rather than transparent). A
/// fixed radius under-rounds large artwork and leaves those corners showing.
struct PrintedCardShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: rect.width * 0.055)
    }
}

#if DEBUG
/// Repeatable visual QA for missing provider artwork, without touching collection data.
private struct BrowseMissingArtworkCatalog: BrowseCatalogProviding {
    let gameRegistry = CardGameRegistry(descriptors: [
        .init(game: .pokemon, displayName: "Pokémon", sortOrder: 0, capabilities: [.browse]),
        .init(game: .magic, displayName: "Magic", sortOrder: 1, capabilities: [.browse]),
        .init(game: .onePiece, displayName: "One Piece", sortOrder: 2, capabilities: [.browse])
    ])

    func sets(for game: CardGame) async throws -> [CatalogSet] {
        [.init(catalogID: .init(game: game, providerID: "artwork-qa"),
               name: game == .magic ? "Reality Fracture" : game == .pokemon ? "Prismatic Evolutions" : "Emperors in the New World",
               code: game == .magic ? "FRA" : game == .pokemon ? "PRE" : "OP09",
               logoURL: nil, symbolURL: nil, cardCount: 103, releaseDate: .now, sortRank: 1)]
    }

    func cards(in set: CatalogSet, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [], nextCursor: nil)
    }
    func searchCards(named query: String, game: CardGame, setIDs: Set<CatalogSetID>, cursor: String?) async throws -> CatalogPage<CatalogCardSummary> {
        .init(items: [], nextCursor: nil)
    }
    func details(for summary: CatalogCardSummary) async throws -> CatalogCardDetails {
        throw BrowseCatalogError.unknownSet
    }
    func sortPrices(for cards: [CatalogCardSummary]) -> AsyncStream<[String: Double]> {
        AsyncStream { $0.finish() }
    }
}
#endif

/// Small, app-owned remote artwork view. The corresponding disk cache lives in
/// Caches (not Application Support), so iOS may reclaim it under pressure and
/// it never becomes synced collection data.
struct CatalogCachedImage: View {
    let candidates: [PokemonArtworkFallbacks.Candidate]
    /// An explicit maximum decoded dimension is useful for callers that know
    /// their drawing size. Most callers leave this nil and the view measures
    /// its laid-out bounds so the cache can keep separate derivatives for a
    /// grid tile, a portfolio thumbnail, and a detail hero.
    var targetPixelSize: Int? = nil
    var reloadToken: Int = 0
    var placeholderSymbol = "photo"
    var placeholderText: String? = nil
    var showsPlaceholder = true
    var contentMode: ContentMode = .fit
    var onPhaseChange: ((CatalogImageLoadPhase) -> Void)? = nil
    private var recursionTier: Int = 0
    @StateObject private var loader = CatalogImageLoader()
    @Environment(\.displayScale) private var displayScale
    @State private var measuredTargetPixelSize: Int?
    @State private var didReportBundledLoaded = false

    private struct LoadID: Equatable {
        let candidate: PokemonArtworkFallbacks.Candidate?
        let alternatives: [URL]
        let targetPixelSize: Int?
        let reloadToken: Int
    }

    init(
        candidates: [PokemonArtworkFallbacks.Candidate],
        targetPixelSize: Int? = nil,
        reloadToken: Int = 0,
        placeholderSymbol: String = "photo",
        placeholderText: String? = nil,
        showsPlaceholder: Bool = true,
        contentMode: ContentMode = .fit,
        onPhaseChange: ((CatalogImageLoadPhase) -> Void)? = nil,
        imageLoader: CatalogImageLoader? = nil
    ) {
        self.candidates = candidates
        self.targetPixelSize = targetPixelSize
        self.reloadToken = reloadToken
        self.placeholderSymbol = placeholderSymbol
        self.placeholderText = placeholderText
        self.showsPlaceholder = showsPlaceholder
        self.contentMode = contentMode
        self.onPhaseChange = onPhaseChange
        self._loader = StateObject(wrappedValue: imageLoader ?? CatalogImageLoader())
    }

    /// Compatibility initializer for card artwork and older callers. Set
    /// artwork uses the typed candidate initializer above; the legacy order is
    /// preserved here so card artwork keeps its existing provider preference.
    init(
        url: URL?,
        fallbacks: [URL] = [],
        targetPixelSize: Int? = nil,
        reloadToken: Int = 0,
        placeholderSymbol: String = "photo",
        placeholderText: String? = nil,
        localAssetName: String? = nil,
        localFallbackAssetNames: [String] = [],
        onPhaseChange: ((CatalogImageLoadPhase) -> Void)? = nil
    ) {
        self.init(
            candidates: Self.legacyCandidates(
                url: url,
                fallbacks: fallbacks,
                localAssetName: localAssetName,
                localFallbackAssetNames: localFallbackAssetNames
            ),
            targetPixelSize: targetPixelSize,
            reloadToken: reloadToken,
            placeholderSymbol: placeholderSymbol,
            placeholderText: placeholderText,
            onPhaseChange: onPhaseChange
        )
    }

    private init(
        candidates: [PokemonArtworkFallbacks.Candidate],
        targetPixelSize: Int?,
        reloadToken: Int,
        placeholderSymbol: String,
        placeholderText: String?,
        showsPlaceholder: Bool,
        contentMode: ContentMode,
        onPhaseChange: ((CatalogImageLoadPhase) -> Void)?,
        recursionTier: Int
    ) {
        self.init(
            candidates: candidates,
            targetPixelSize: targetPixelSize,
            reloadToken: reloadToken,
            placeholderSymbol: placeholderSymbol,
            placeholderText: placeholderText,
            showsPlaceholder: showsPlaceholder,
            contentMode: contentMode,
            onPhaseChange: onPhaseChange
        )
        self.recursionTier = recursionTier
    }

    var body: some View {
        Group {
            if loader.matchesSource(remoteURL, reloadToken: reloadToken), let image = loader.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if loader.matchesSource(remoteURL, reloadToken: reloadToken), loader.failed, hasRemainingCandidate {
                CatalogCachedImage(
                    candidates: Array(resolvedCandidates.dropFirst()),
                    targetPixelSize: targetPixelSize,
                    reloadToken: reloadToken,
                    placeholderSymbol: placeholderSymbol,
                    placeholderText: placeholderText,
                    showsPlaceholder: showsPlaceholder,
                    contentMode: contentMode,
                    onPhaseChange: onPhaseChange,
                    recursionTier: recursionTier + 1
                )
            } else if let localAssetImage {
                Image(uiImage: localAssetImage)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if let bundledLoadingImage {
                Image(uiImage: bundledLoadingImage)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                if showsPlaceholder { placeholder } else { Color.clear }
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { updateMeasuredTarget(for: proxy.size) }
                    .onChange(of: proxy.size) { _, size in
                        updateMeasuredTarget(for: size)
                    }
            }
        }
        .task(id: LoadID(
            candidate: activeCandidate,
            alternatives: cachedAlternatives,
            targetPixelSize: resolvedTargetPixelSize,
            reloadToken: reloadToken
        )) {
            guard !Task.isCancelled, let resolvedTargetPixelSize else { return }
            guard let remoteURL else {
                loader.cancel()
                return
            }
            loader.load(remoteURL, targetPixelSize: resolvedTargetPixelSize, reloadToken: reloadToken,
                        cachedAlternatives: cachedAlternatives)
        }
        .onAppear {
            guard localAssetImage != nil || bundledLoadingImage != nil, !didReportBundledLoaded else { return }
            didReportBundledLoaded = true
            onPhaseChange?(.loaded)
        }
        .onChange(of: loader.phase) { _, phase in
            guard loader.matchesSource(remoteURL, reloadToken: reloadToken) else { return }
            if phase == .loaded || phase == .failed {
                CatalogArtworkLog.log(
                    phase: phase,
                    tier: recursionTier,
                    url: remoteURL
                )
            }
            // A URL may fail while a fallback or local asset is still
            // available. The caller only sees the terminal state from the
            // innermost loader.
            guard !(phase == .failed && (hasRemainingCandidate || localAssetImage != nil)) else {
                return
            }
            onPhaseChange?(phase)
        }
        .onDisappear { loader.cancel() }
    }

    private var resolvedCandidates: [PokemonArtworkFallbacks.Candidate] {
        Self.candidatesSkippingMissingBundledAssets(candidates)
    }

    static func candidatesSkippingMissingBundledAssets(
        _ candidates: [PokemonArtworkFallbacks.Candidate]
    ) -> [PokemonArtworkFallbacks.Candidate] {
        // Every missing bundled candidate is dropped, not only a leading run:
        // `hasRemainingCandidate` decides whether a terminal `.failed` phase is
        // suppressed, so a trailing unloadable asset would otherwise swallow the
        // missing-art signal the tile depends on.
        candidates.filter { candidate in
            guard case let .bundled(name) = candidate else { return true }
            return UIImage(named: name) != nil
        }
    }

    private var activeCandidate: PokemonArtworkFallbacks.Candidate? {
        resolvedCandidates.first
    }

    private var hasRemainingCandidate: Bool {
        resolvedCandidates.count > 1
    }

    /// The remaining remote candidates, in preference order. The loader shows
    /// one that is already on the device before going to the network.
    private var cachedAlternatives: [URL] {
        resolvedCandidates.dropFirst().compactMap { candidate in
            guard case let .remote(url) = candidate else { return nil }
            return url
        }
    }

    private var remoteURL: URL? {
        guard case let .remote(url) = activeCandidate else { return nil }
        return url
    }

    private var localAssetImage: UIImage? {
        guard case let .bundled(name) = activeCandidate else { return nil }
        return UIImage(named: name)
    }

    private var bundledLoadingImage: UIImage? {
        guard remoteURL != nil, !loader.failed else { return nil }
        for candidate in resolvedCandidates {
            if case let .bundled(name) = candidate,
               let image = UIImage(named: name) { return image }
        }
        return nil
    }

    private static func legacyCandidates(
        url: URL?,
        fallbacks: [URL],
        localAssetName: String?,
        localFallbackAssetNames: [String]
    ) -> [PokemonArtworkFallbacks.Candidate] {
        let remote = ([url] + fallbacks.map(Optional.some))
            .compactMap { $0 }
            .map(PokemonArtworkFallbacks.Candidate.remote)
        let bundled = ([localAssetName].compactMap { $0 } + localFallbackAssetNames)
            .map(PokemonArtworkFallbacks.Candidate.bundled)
        var result: [PokemonArtworkFallbacks.Candidate] = []
        for candidate in remote + bundled where !result.contains(candidate) {
            result.append(candidate)
        }
        return result
    }

    private var resolvedTargetPixelSize: Int? {
        targetPixelSize.map(Self.quantizedPixelSize)
            ?? measuredTargetPixelSize.map(Self.quantizedPixelSize)
    }

    private static func quantizedPixelSize(_ size: Int) -> Int {
        let clamped = min(max(size, 128), 4_096)
        return min(((clamped + 127) / 128) * 128, 4_096)
    }

    private func updateMeasuredTarget(for size: CGSize) {
        guard targetPixelSize == nil else { return }
        let maximumPointDimension = max(size.width, size.height)
        guard maximumPointDimension.isFinite, maximumPointDimension > 1 else { return }
        let measured = Int(ceil(maximumPointDimension * displayScale))
        let bucket = Self.quantizedPixelSize(measured)
        guard bucket != measuredTargetPixelSize else { return }
        measuredTargetPixelSize = bucket
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(.quaternary)
            .overlay {
                if loader.isLoading {
                    ProgressView()
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: placeholderSymbol)
                        if let placeholderText {
                            Text(placeholderText)
                                .font(.caption)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 8)
                        }
                    }
                    .foregroundStyle(.secondary)
                }
            }
    }
}

enum CatalogImageLoadPhase: Equatable {
    case idle
    case loading
    case loaded
    case failed
}

private enum CatalogArtworkLog {
    static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "TradingCardScanner",
        category: "CatalogArtwork"
    )

    static func log(phase: CatalogImageLoadPhase, tier: Int, url: URL?) {
        let phaseName: String
        switch phase {
        case .idle: phaseName = "idle"
        case .loading: phaseName = "loading"
        case .loaded: phaseName = "loaded"
        case .failed: phaseName = "failed"
        }
        logger.debug(
            "phase=\(phaseName, privacy: .public) tier=\(tier, privacy: .public) source=\((url?.absoluteString ?? "none"), privacy: .public)"
        )
    }
}

@MainActor
final class CatalogImageLoader: ObservableObject {
    @Published var image: UIImage?
    @Published var isLoading = false
    @Published var failed = false
    @Published var phase: CatalogImageLoadPhase = .idle
    private var task: Task<Void, Never>?
    private struct Request {
        let url: URL?
        let reloadToken: Int
        let targetPixelSize: Int?
        var alternatives: [URL] = []

        func matchesSource(of other: Request) -> Bool {
            url == other.url && reloadToken == other.reloadToken
        }

        func containsArtwork(from source: URL) -> Bool {
            url == source || alternatives.contains(source)
        }
    }
    private var request: Request?
    /// Completed artwork belongs to its source even after pending work is
    /// cancelled when the view disappears.
    private var displayedRequest: Request?
    private var displayedURL: URL?
    private var generation = 0
    private let fetch: @Sendable (URL, Int?) async throws -> UIImage
    /// Device-only lookup (memory, then disk). Never touches the network.
    private let cachedLookup: @Sendable (URL, Int?) async -> UIImage?

    init(
        fetch: @escaping @Sendable (URL, Int?) async throws -> UIImage = { url, size in
            try await CatalogImageCache.shared.image(for: url, targetPixelSize: size)
        },
        cachedLookup: @escaping @Sendable (URL, Int?) async -> UIImage? = { url, size in
            await CatalogImageCache.shared.cachedImage(for: url, targetPixelSize: size)
        }
    ) {
        self.fetch = fetch
        self.cachedLookup = cachedLookup
    }

    /// A cached lower-preference image is upgraded only when it is clearly
    /// smaller than the slot it fills. A thumbnail that already fills a small
    /// tile is kept, so the tile never downloads full-size artwork. The target
    /// is the measured slot rounded up to a 128 px bucket, so it can overstate
    /// the slot; 75% keeps a 204 px Scryfall thumbnail in a 256 px bucket.
    nonisolated static func needsUpgrade(_ image: UIImage, targetPixelSize: Int?) -> Bool {
        let target = Double(targetPixelSize ?? 1_024)
        let pixels = image.cgImage.map { Double(max($0.width, $0.height)) }
            ?? Double(max(image.size.width, image.size.height) * image.scale)
        return pixels < target * 0.75
    }

    deinit { task?.cancel() }

    func matchesSource(_ url: URL?, reloadToken: Int) -> Bool {
        let source = image == nil ? request : displayedRequest
        return source?.url == url && source?.reloadToken == reloadToken
    }

    func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
        request = nil
        isLoading = false
    }

    /// Loads `url`, the preferred artwork. `cachedAlternatives` are the
    /// remaining remote candidates in preference order. When the preferred
    /// image is not on the device but an alternative is, the alternative shows
    /// at once with no network request, and the preferred image is fetched
    /// only if the alternative is too small for the slot. A failed upgrade
    /// keeps the alternative visible and never reports failure, so the view's
    /// fallback chain does not advance.
    func load(_ url: URL?, targetPixelSize: Int?, reloadToken: Int = 0, cachedAlternatives: [URL] = []) {
        let next = Request(url: url, reloadToken: reloadToken, targetPixelSize: targetPixelSize,
                           alternatives: cachedAlternatives.filter { $0 != url })
        let retainsArtwork = displayedRequest?.matchesSource(of: next) == true
            && displayedURL.map(next.containsArtwork) == true
        if let request, request.matchesSource(of: next), request.targetPixelSize == targetPixelSize {
            // Added choices can be used by the recursive fallback without
            // replacing a usable image or replaying this tier's request.
            if failed || (!isLoading && retainsArtwork)
                || request.alternatives.allSatisfy(next.alternatives.contains) { return }
        }
        request = next
        generation &+= 1
        let expectedGeneration = generation
        task?.cancel()
        task = nil
        if !retainsArtwork {
            image = nil
            displayedRequest = nil
            displayedURL = nil
        }
        failed = false
        phase = .idle
        if retainsArtwork, displayedRequest?.targetPixelSize == targetPixelSize {
            isLoading = false
            phase = .loaded
            return
        }
        guard let url else {
            isLoading = false
            return
        }
        isLoading = true
        phase = image == nil ? .loading : .loaded
        let fetch = fetch
        let cachedLookup = cachedLookup
        let alternatives = next.alternatives
        // Cache-first applies only to a fresh source. A size change of an
        // image already on screen keeps today's derivative path.
        let checksDevice = !alternatives.isEmpty && image == nil
        task = Task { [weak self] in
            if checksDevice {
                if let preferred = await cachedLookup(url, targetPixelSize) {
                    guard !Task.isCancelled, self?.generation == expectedGeneration else { return }
                    self?.displayedRequest = next
                    self?.displayedURL = url
                    self?.image = preferred
                    self?.phase = .loaded
                    self?.isLoading = false
                    return
                }
                for (index, alternative) in alternatives.enumerated() {
                    guard !Task.isCancelled, self?.generation == expectedGeneration else { return }
                    guard let cached = await cachedLookup(alternative, targetPixelSize) else { continue }
                    guard !Task.isCancelled, self?.generation == expectedGeneration else { return }
                    self?.displayedRequest = next
                    self?.displayedURL = alternative
                    self?.image = cached
                    self?.phase = .loaded
                    if Self.needsUpgrade(cached, targetPixelSize: targetPixelSize) {
                        for better in [url] + alternatives.prefix(index) {
                            guard !Task.isCancelled, self?.generation == expectedGeneration else { return }
                            guard let upgraded = try? await fetch(better, targetPixelSize) else { continue }
                            guard !Task.isCancelled, self?.generation == expectedGeneration else { return }
                            self?.displayedURL = better
                            self?.image = upgraded
                            break
                        }
                    }
                    if !Task.isCancelled, self?.generation == expectedGeneration { self?.isLoading = false }
                    return
                }
            }
            do {
                let image = try await fetch(url, targetPixelSize)
                guard !Task.isCancelled, self?.generation == expectedGeneration else { return }
                self?.displayedRequest = next
                self?.displayedURL = url
                self?.image = image
                self?.phase = .loaded
            } catch {
                if !Task.isCancelled, self?.generation == expectedGeneration {
                    // A failed size derivative is not a failed source when
                    // its previous derivative is still usable.
                    let hasArtwork = self?.image != nil
                    self?.failed = !hasArtwork
                    self?.phase = hasArtwork ? .loaded : .failed
                }
            }
            if !Task.isCancelled, self?.generation == expectedGeneration { self?.isLoading = false }
        }
    }
}

/// A 60 MiB LRU disk cache for provider artwork. It deliberately persists only
/// source-URL keyed image bytes, never collection photos or provider responses.
actor CatalogImageCache {
    static let shared = CatalogImageCache()
    typealias HTTPResponseLoader = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private static let maximumBytes = 60 * 1_024 * 1_024
    private static let maximumAssetBytes = 5 * 1_024 * 1_024
    private static let trimThresholdBytes = 10 * 1_024 * 1_024
    private static let touchInterval: TimeInterval = 60
    private static let maximumTouchEntries = 512
    /// A short-lived fallback for non-view consumers such as accent sampling.
    /// `CatalogCachedImage` normally replaces this with its measured bounds.
    private static let defaultTargetPixelSize = 1_024
    private static let maximumTargetPixelSize = 4_096

    private let directory: URL
    private let responseDataLoader: @Sendable (URLRequest) async throws -> Data
    /// Bounded by decoded bytes, not entry count: small accent-sampling copies
    /// must not evict the full-size tiles a grid scrolls back to.
    private let memoryCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 48 * 1_024 * 1_024
        return cache
    }()
    private struct InFlight {
        let id: UUID
        let task: Task<Data, Error>
    }
    private struct CachedDataResponse {
        enum Source {
            case disk
            case network(UUID)
        }

        let data: Data
        let source: Source
    }
    private var inFlight: [URL: InFlight] = [:]
    private var persistenceInProgress: [URL: UUID] = [:]
    private var lastTouchAt: [URL: Date] = [:]
    private var bytesSinceTrim = 0
    private var didTrimAtStartup = false

    init(
        directory: URL? = nil,
        responseDataLoader: @escaping @Sendable (URLRequest) async throws -> Data = { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                throw BrowseCatalogError.badResponse
            }
            guard let contentType = http.value(forHTTPHeaderField: "Content-Type")?
                .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
                  contentType.hasPrefix("image/") else {
                throw BrowseCatalogError.badResponse
            }
            return data
        }
    ) {
        self.directory = directory ?? FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent("BrowseArtworkCache", isDirectory: true)
        self.responseDataLoader = responseDataLoader
    }

    /// Test and transport seam that retains HTTP metadata long enough to reject
    /// HTML guidance responses before they reach ImageIO. The production
    /// initializer above uses the same status/MIME policy with URLSession.
    init(
        directory: URL? = nil,
        responseLoader: @escaping HTTPResponseLoader
    ) {
        self.init(directory: directory, responseDataLoader: { request in
            let (data, response) = try await responseLoader(request)
            guard (200..<300).contains(response.statusCode),
                  let contentType = response.value(forHTTPHeaderField: "Content-Type")?
                    .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
                    .first?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased(),
                  contentType.hasPrefix("image/") else {
                throw BrowseCatalogError.badResponse
            }
            return data
        })
    }

    func image(for url: URL, targetPixelSize: Int? = nil) async throws -> UIImage {
        let targetPixelSize = Self.normalizedTargetPixelSize(targetPixelSize)
        let cacheKey = Self.memoryKey(for: url, targetPixelSize: targetPixelSize)
        if let cached = memoryCache.object(forKey: cacheKey) {
            return cached
        }

        var response = try await data(for: url)
        var image = await Self.downsampledImageAsync(
            from: response.data,
            targetPixelSize: targetPixelSize
        )

        if image == nil, case .disk = response.source {
            // Older app versions persisted every successful HTTP body before
            // attempting image decoding. Evict those undecodable entries and
            // make one network attempt so a prior HTML response cannot poison
            // this URL's disk-cache slot forever.
            let file = directory.appendingPathComponent(Self.cacheFilename(for: url))
            await removeCachedData(at: file, for: url)
            response = try await data(for: url)
            image = await Self.downsampledImageAsync(
                from: response.data,
                targetPixelSize: targetPixelSize
            )
        }

        guard let image else {
            if case let .network(requestID) = response.source {
                finishRejectedResponse(for: url, requestID: requestID)
            }
            throw BrowseCatalogError.badResponse
        }

        switch response.source {
        case .disk:
            let file = directory.appendingPathComponent(Self.cacheFilename(for: url))
            await touchIfNeeded(file, for: url)
        case let .network(requestID):
            await persistDecodedResponse(response.data, for: url, requestID: requestID)
        }

        memoryCache.setObject(image, forKey: cacheKey, cost: Self.memoryCost(of: image))
        return image
    }

    /// The artwork already on this device for `url`: from memory, else from
    /// the disk cache. Never starts a network request and never joins one in
    /// flight, so it answers immediately when offline. An undecodable disk
    /// entry is removed and reported as absent.
    func cachedImage(for url: URL, targetPixelSize: Int? = nil) async -> UIImage? {
        let targetPixelSize = Self.normalizedTargetPixelSize(targetPixelSize)
        let cacheKey = Self.memoryKey(for: url, targetPixelSize: targetPixelSize)
        if let cached = memoryCache.object(forKey: cacheKey) { return cached }
        await trimAtStartupIfNeeded()
        let file = directory.appendingPathComponent(Self.cacheFilename(for: url))
        guard let data = try? await Self.readData(from: file) else { return nil }
        guard let image = await Self.downsampledImageAsync(from: data, targetPixelSize: targetPixelSize) else {
            await removeCachedData(at: file, for: url)
            return nil
        }
        await touchIfNeeded(file, for: url)
        memoryCache.setObject(image, forKey: cacheKey, cost: Self.memoryCost(of: image))
        return image
    }

    private static func memoryCost(of image: UIImage) -> Int {
        image.cgImage.map { $0.bytesPerRow * $0.height }
            ?? max(Int(image.size.width * image.scale * image.size.height * image.scale * 4), 1)
    }

    private static func downsampledImageAsync(
        from data: Data,
        targetPixelSize: Int
    ) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            Self.downsampledImage(from: data, targetPixelSize: targetPixelSize)
        }.value
    }

    private static func normalizedTargetPixelSize(_ targetPixelSize: Int?) -> Int {
        min(
            max(targetPixelSize ?? defaultTargetPixelSize, 1),
            maximumTargetPixelSize
        )
    }

    private static func memoryKey(for url: URL, targetPixelSize: Int) -> NSString {
        "\(url.absoluteString)#pixel=\(targetPixelSize)" as NSString
    }

    private static func downsampledImage(
        from data: Data,
        targetPixelSize: Int
    ) -> UIImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            sourceOptions as CFDictionary
        ) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else {
            return nil
        }
        return UIImage(cgImage: image)
    }

    private func data(for url: URL) async throws -> CachedDataResponse {
        await trimAtStartupIfNeeded()
        let file = directory.appendingPathComponent(Self.cacheFilename(for: url))
        if let cached = try? await Self.readData(from: file) {
            return CachedDataResponse(data: cached, source: .disk)
        }

        if let existing = inFlight[url] {
            // A cancelled image owner must not cancel a request another cell is
            // already waiting for. The shared task is intentionally unstructured
            // and is persisted only after a waiter confirms successful decoding.
            do {
                let data = try await existing.task.value
                return CachedDataResponse(data: data, source: .network(existing.id))
            } catch {
                if inFlight[url]?.id == existing.id {
                    inFlight[url] = nil
                }
                throw error
            }
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let requestID = UUID()
        let responseDataLoader = self.responseDataLoader
        let task = Task<Data, Error> {
            try await responseDataLoader(request)
        }

        inFlight[url] = InFlight(id: requestID, task: task)
        do {
            let data = try await task.value
            return CachedDataResponse(data: data, source: .network(requestID))
        } catch {
            if inFlight[url]?.id == requestID {
                inFlight[url] = nil
            }
            throw error
        }
    }

    private func persistDecodedResponse(
        _ data: Data,
        for url: URL,
        requestID: UUID
    ) async {
        guard inFlight[url]?.id == requestID else { return }
        guard data.count <= Self.maximumAssetBytes else {
            inFlight[url] = nil
            return
        }
        // Keep the completed fetch coalesced across the disk-write await. The
        // actor is re-entrant there, so track the writer separately to prevent
        // another waiter from writing the same response a second time.
        guard persistenceInProgress[url] != requestID else { return }
        persistenceInProgress[url] = requestID

        let file = directory.appendingPathComponent(Self.cacheFilename(for: url))
        await Self.writeData(data, to: file, directory: directory)
        guard persistenceInProgress[url] == requestID else { return }
        persistenceInProgress[url] = nil
        if inFlight[url]?.id == requestID {
            inFlight[url] = nil
        }
        bytesSinceTrim += data.count
        if bytesSinceTrim >= Self.trimThresholdBytes {
            bytesSinceTrim = 0
            await trimOffActor()
        }
    }

    private func finishRejectedResponse(for url: URL, requestID: UUID) {
        guard inFlight[url]?.id == requestID,
              persistenceInProgress[url] != requestID else { return }
        inFlight[url] = nil
    }

    private func removeCachedData(at file: URL, for sourceURL: URL) async {
        lastTouchAt.removeValue(forKey: sourceURL)
        await Self.removeData(from: file)
    }

    private func touchIfNeeded(_ file: URL, for sourceURL: URL) async {
        let now = Date.now
        guard now.timeIntervalSince(lastTouchAt[sourceURL] ?? .distantPast) >= Self.touchInterval else {
            return
        }
        if lastTouchAt[sourceURL] == nil,
           lastTouchAt.count >= Self.maximumTouchEntries,
           let oldest = lastTouchAt.min(by: { $0.value < $1.value })?.key {
            lastTouchAt.removeValue(forKey: oldest)
        }
        lastTouchAt[sourceURL] = now
        await Self.touch(file: file, at: now)
    }

    private func trimAtStartupIfNeeded() async {
        guard !didTrimAtStartup else { return }
        didTrimAtStartup = true
        // A previous process may have left the disk cache at its ceiling. One
        // lazy startup trim restores the limit without enumerating the entire
        // directory on every image download.
        await trimOffActor()
    }

    private func trimOffActor() async {
        let directory = self.directory
        await Task.detached(priority: .utility) {
            Self.trim(directory: directory)
        }.value
    }

    private static func readData(from file: URL) async throws -> Data {
        try await Task.detached(priority: .utility) {
            try Data(contentsOf: file)
        }.value
    }

    private static func writeData(_ data: Data, to file: URL, directory: URL) async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try? data.write(to: file, options: .atomic)
        }.value
    }

    private static func removeData(from file: URL) async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: file)
        }.value
    }

    private static func touch(file: URL, at date: Date) async {
        await Task.detached(priority: .utility) {
            try? FileManager.default.setAttributes(
                [.modificationDate: date],
                ofItemAtPath: file.path
            )
        }.value
    }

    private static func trim(directory: URL) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return }
        let files = urls.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var total = files.reduce(0) { $0 + $1.1 }
        for (url, size, _) in files where total > Self.maximumBytes {
            guard (try? FileManager.default.removeItem(at: url)) != nil else { continue }
            total -= size
        }
    }

    static func cacheFilename(for url: URL) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in url.absoluteString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16) + ".image"
    }
}

private struct CatalogSetFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    let sets: [CatalogSet]
    let selectedGame: CardGame?
    @Binding var selection: Set<CatalogSetID>
    @State private var search = ""

    private var visible: [CatalogSet] {
        let query = CardNameSearch.normalize(search)
        let filtered = sets.filter { set in
            (selectedGame == nil || set.game == selectedGame)
                && (
                    query.isEmpty
                        || CardNameSearch.normalize(set.name + " " + set.code).contains(query)
                )
        }
        return CatalogSetOrdering.newestFirst(filtered)
    }

    var body: some View {
        NavigationStack {
            List {
                // Picks stay in view while the search narrows the rest.
                let chosen = CatalogSetOrdering.newestFirst(sets.filter { selection.contains($0.catalogID) })
                if !chosen.isEmpty, search.isEmpty {
                    Section("Selected") { ForEach(chosen) { row($0) } }
                }
                ForEach(Set(sets.map(\.game)).sorted(by: { $0.rawValue < $1.rawValue })) { game in
                    let gameSets = visible.filter { $0.game == game && (!search.isEmpty || !selection.contains($0.catalogID)) }
                    if !gameSets.isEmpty {
                        Section(game.label) {
                            ForEach(gameSets) { row($0) }
                        }
                    }
                }
            }
            .navigationTitle(selectedGame.map { "\($0.label) Sets" } ?? "Sets")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Search sets")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Clear") { selection.removeAll() }.disabled(selection.isEmpty) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func row(_ set: CatalogSet) -> some View {
        let selected = selection.contains(set.catalogID)
        return Button {
            if selected { selection.remove(set.catalogID) } else { selection.insert(set.catalogID) }
        } label: {
            HStack {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                Text(set.name)
                Spacer()
                Text(set.code).foregroundStyle(.secondary)
            }
            // A plain button only hits its drawn content; the whole row should toggle.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(set.name), \(set.code)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Filters chosen without a card name: the sets they apply to, each opening
/// with those filters already on.
private struct BrowseFilteredSetList: View {
    let sets: [CatalogSet]
    let summary: String?
    let choosesGame: Bool
    let onOpen: (CatalogSet) -> Void

    var body: some View {
        if choosesGame {
            ContentUnavailableView("Type a card name",
                systemImage: "magnifyingglass",
                description: Text("Or choose a game to browse its sets with these filters."))
        } else {
            List {
                Section {
                    ForEach(sets) { set in
                        Button { onOpen(set) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(set.name).foregroundStyle(.primary)
                                    Text(set.code).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                } header: {
                    Text(summary.map { "Open a set to see its \($0) cards" } ?? "Open a set, or type a card name")
                        .textCase(nil)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}
