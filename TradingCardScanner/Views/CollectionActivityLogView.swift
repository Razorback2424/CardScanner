import SwiftData
import SwiftUI

@MainActor
struct CollectionActivityLogReadState {
    struct Index {
        let quantitiesByCollectionKey: [String: Int]
        let lineage: CollectionStore.LineageIndex
        let eventsByCollectionKey: [String: [InventoryEvent]]
    }

    struct Snapshot {
        let activities: [CollectionActivity]
        let index: Index
        let hasMoreActivities: Bool
        let kind: CollectionActivityKind?
    }

    private(set) var snapshot: Snapshot?
    private(set) var errorMessage: String?
    var permitsActions: Bool { snapshot != nil && errorMessage == nil }

    static func withHistoryLoading(
        requestID: [UInt], currentRequestID: () -> [UInt],
        setLoading: (Bool) -> Void, generation: CollectionStorageGeneration,
        operation: (StorageGenerationToken) async -> Void
    ) async {
        setLoading(true)
        defer {
            if requestID == currentRequestID() { setLoading(false) }
        }
        guard let token = generation.currentToken() else { return }
        await operation(token)
    }

    mutating func recordFailure(_ error: Error) {
        errorMessage = error.localizedDescription
    }

    mutating func reload(context: ModelContext, kind: CollectionActivityKind?, limit: Int) {
        do {
            let activities = try context.fetch(CollectionActivityLogView.activityDescriptor(kind: kind, limit: limit + 1))
            let scope = CollectionActivityReadScope(activities: Array(activities.prefix(limit)))
            reload(activities: { activities }, cards: { try scope.cards(in: context) },
                inventoryEvents: { try scope.events(in: context) }, kind: kind, limit: limit)
        } catch {
            recordFailure(error)
        }
    }

    mutating func reload(
        activities: () throws -> [CollectionActivity],
        cards: () throws -> [CollectedCard],
        inventoryEvents: () throws -> [InventoryEvent],
        kind: CollectionActivityKind?,
        limit: Int
    ) {
        do {
            let fetchedActivities = try activities()
            let fetchedCards = try cards()
            let fetchedEvents = try inventoryEvents()
            let projection = LogicalCollection.project(cards: fetchedCards) { $0.priceKey }
            let replacement = Snapshot(
                activities: Array(fetchedActivities.prefix(limit)),
                index: Index(quantitiesByCollectionKey: projection.quantities,
                             lineage: CollectionStore.LineageIndex(events: fetchedEvents),
                             eventsByCollectionKey: Dictionary(grouping: fetchedEvents, by: \.collectionKey)),
                hasMoreActivities: fetchedActivities.count > limit,
                kind: kind
            )
            snapshot = replacement
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct CollectionActivityLogView: View {
    private static let activityPageSize = 300
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var revisionStore: StoreRevisionStore
    @State private var readState = CollectionActivityLogReadState()
    @State private var activityLimit = Self.activityPageSize
    @State private var selectedKind: CollectionActivityKind?
    @State private var pendingRemovalID: UUID?
    @State private var errorMessage: String?
    @State private var reloadRetry: UInt = 0
    @State private var isLoadingHistory = false
    @State private var isActionPending = false

    private var permitsActions: Bool { readState.permitsActions && !isLoadingHistory && !isActionPending }

    private typealias ActivityIndex = CollectionActivityLogReadState.Index
    private var index: ActivityIndex? { readState.snapshot?.index }
    private var activities: [CollectionActivity] { readState.snapshot?.activities ?? [] }
    private var hasMoreActivities: Bool { readState.snapshot?.hasMoreActivities ?? false }

    var body: some View {
        Group {
            if let index {
                if visibleActivities.isEmpty {
                    ContentUnavailableView(
                        "No Activity Yet",
                        systemImage: "clock.arrow.circlepath",
                        description: Text(
                            readState.snapshot?.kind == nil
                                ? "New scans, imports, and collection changes will appear here."
                                : "No \(readState.snapshot?.kind?.label.lowercased() ?? "matching") history yet."
                        )
                    )
                } else {
                    List {
                        ForEach(visibleActivities) { activity in
                            HStack(spacing: 8) {
                                NavigationLink {
                                    CollectionActivityEditor(activity: activity)
                                } label: {
                                    activityRow(activity)
                                }
                                .disabled(!permitsActions)
                                activityActions(for: activity, using: index)
                                    .disabled(!permitsActions)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if canRemove(activity, using: index) {
                                    Button("Remove", role: .destructive) {
                                        pendingRemovalID = activity.id
                                    }
                                }
                                if canRestore(activity, using: index) {
                                    Button("Restore") {
                                        restore(activity)
                                    }
                                    .tint(.green)
                                }
                            }
                        }

                        if hasMoreActivities {
                            Button("Show more history") {
                                activityLimit += Self.activityPageSize
                                reload()
                            }
                            .disabled(isLoadingHistory || isActionPending)
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            } else if let error = readState.errorMessage {
                VStack {
                    ContentUnavailableView("Couldn't Load History", systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                    Button("Retry") { reload() }
                        .buttonStyle(.borderedProminent)
                        .padding(.bottom)
                }
            } else {
                ProgressView("Loading history…")
            }
        }
        .navigationTitle("Collection Activity")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) {
            if let error = readState.errorMessage, let snapshot = readState.snapshot {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Couldn't Refresh History", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                    Text("Showing previously loaded \(snapshot.kind?.label.lowercased() ?? "all") history. Actions are paused until a successful retry.")
                        .font(.footnote)
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button("Retry") { reload() }.buttonStyle(.bordered)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if isActionPending || isLoadingHistory {
                    ProgressView().accessibilityLabel(isActionPending ? "Saving history change" : "Loading history")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                kindFilter
            }
        }
        .confirmationDialog(
            "Remove \(pendingRemoval?.name ?? "copies")?",
            isPresented: removalDialogBinding,
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let pendingRemoval { remove(pendingRemoval) }
            }
            .disabled(!permitsActions)
            Button("Cancel", role: .cancel) { pendingRemovalID = nil }
        } message: {
            Text("Only the copies claimed by this history entry will be removed.")
        }
        .task(id: [revisionStore.revision, reloadRetry]) {
            await loadHistory()
        }
        .alert("History Action Couldn’t Be Saved", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "Please try again.")
        }
    }

    private var visibleActivities: [CollectionActivity] {
        activities
    }

    private var pendingRemoval: CollectionActivity? {
        guard let pendingRemovalID else { return nil }
        return activities.first { $0.id == pendingRemovalID }
    }

    private var removalDialogBinding: Binding<Bool> {
        Binding(
            get: { pendingRemovalID != nil },
            set: { if !$0 { pendingRemovalID = nil } }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func reload() {
        isLoadingHistory = true
        reloadRetry &+= 1
    }

    private func loadHistory() async {
        let requestID = [revisionStore.revision, reloadRetry]
        let generation = CollectionStorageGeneration.shared
        await CollectionActivityLogReadState.withHistoryLoading(
            requestID: requestID,
            currentRequestID: { [revisionStore.revision, reloadRetry] },
            setLoading: { isLoadingHistory = $0 }, generation: generation
        ) { token in
            let shouldContinue = generation.continuation(for: token)
            do {
                let writer = await CollectionActivityWriter.makeBackground(modelContainer: modelContext.container)
                try await CollectionExclusiveWrites.retryingIfRequired {
                    try await writer.backfill(shouldContinue: shouldContinue)
                }
                // Sibling-context saves merge asynchronously. Read the SwiftUI
                // context after that merge turn instead of immediately observing
                // its pre-write snapshot.
                await Task.yield()
                guard !Task.isCancelled, generation.isCurrent(token),
                      requestID == [revisionStore.revision, reloadRetry] else { return }
                reloadSnapshot()
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, generation.isCurrent(token),
                      requestID == [revisionStore.revision, reloadRetry] else { return }
                readState.recordFailure(error)
                pendingRemovalID = nil
            }
        }
    }

    private func reloadSnapshot() {
        readState.reload(context: modelContext, kind: selectedKind, limit: activityLimit)
        if !readState.permitsActions { pendingRemovalID = nil }
    }

    static func activityDescriptor(
        kind: CollectionActivityKind?, limit: Int
    ) -> FetchDescriptor<CollectionActivity> {
        let rawKind = kind?.rawValue
        var descriptor = FetchDescriptor<CollectionActivity>(
            predicate: rawKind.map { value in #Predicate { $0.kindRaw == value } },
            sortBy: [SortDescriptor(\CollectionActivity.occurredAt, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        return descriptor
    }

    private func selectKind(_ kind: CollectionActivityKind?) {
        selectedKind = kind
        activityLimit = Self.activityPageSize
        reload()
    }

    private var kindFilter: some View {
        Menu {
            Button {
                selectKind(nil)
            } label: {
                filterLabel("All", selected: selectedKind == nil)
            }
            ForEach(CollectionActivityKind.allCases) { kind in
                Button {
                    selectKind(kind)
                } label: {
                    filterLabel(kind.label, selected: selectedKind == kind)
                }
            }
        } label: {
            Image(systemName: selectedKind == nil
                  ? "line.3.horizontal.decrease.circle"
                  : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel(
            selectedKind.map { "Filter history: \($0.label)" } ?? "Filter history"
        )
    }

    @ViewBuilder
    private func filterLabel(_ label: String, selected: Bool) -> some View {
        if selected {
            Label(label, systemImage: "checkmark")
        } else {
            Text(label)
        }
    }

    private func activityRow(_ activity: CollectionActivity) -> some View {
        HStack(spacing: 12) {
            Image(systemName: activity.actionSymbolName)
                .foregroundStyle(color(for: activity.kind))
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 3) {
                Text(activity.actionLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color(for: activity.kind))
                Text(activity.name)
                    .font(.headline)
                    .lineLimit(1)
                if let summary = activity.transactionSummary {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Text(metadataLine(activity))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(activity.occurredAt, format: .dateTime.month().day().year().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            Text(signedQuantity(activity.signedQuantity))
                .font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func activityActions(
        for activity: CollectionActivity,
        using index: ActivityIndex
    ) -> some View {
        Menu {
            if canCorrect(activity, using: index) {
                NavigationLink {
                    CollectionActivityEditor(activity: activity)
                } label: {
                    Label("Correct finish…", systemImage: "pencil")
                }
            } else {
                Button("Correct finish…", systemImage: "pencil") {}
                    .disabled(true)
                Text(actionReason(activity, action: .correct, using: index))
                    .font(.caption)
            }

            if canRemove(activity, using: index) {
                Button("Remove copies…", systemImage: "minus.circle") {
                    pendingRemovalID = activity.id
                }
            } else {
                Button("Remove copies…", systemImage: "minus.circle") {}
                    .disabled(true)
                Text(actionReason(activity, action: .remove, using: index))
                    .font(.caption)
            }

            if canRestore(activity, using: index) {
                Button("Restore", systemImage: "arrow.uturn.backward") {
                    restore(activity)
                }
            } else if activity.kind == .removed {
                Button("Restore", systemImage: "arrow.uturn.backward") {}
                    .disabled(true)
                Text(actionReason(activity, action: .restore, using: index))
                    .font(.caption)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
        }
        .accessibilityLabel("Actions for \(activity.name)")
    }

    private func metadataLine(_ activity: CollectionActivity) -> String {
        let finish = activity.variantLabel ?? activity.itemKind.label
        return [
            activity.source.label,
            activity.setName,
            activity.cardNumber,
            activity.pokemonPrintRun?.label,
            activity.magicContentKind == .regular ? nil : activity.magicContentKind.label,
            finish,
            treatmentLabel(for: activity)
        ]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func treatmentLabel(for activity: CollectionActivity) -> String? {
        activity.magicTreatmentEvidence.displayLabel
    }

    private enum Action {
        case correct
        case remove
        case restore
    }

    private func canCorrect(_ activity: CollectionActivity, using index: ActivityIndex) -> Bool {
        permitsActions && activity.kind.hasQuantityClaim
            && activity.signedQuantity > 0
            && activity.itemKind == .rawCard
            && activity.remainingQuantity > 0
            && activity.variantID != nil
            && (index.quantitiesByCollectionKey[activity.collectionKey] ?? 0) >= activity.remainingQuantity
            && CollectionStore.hasValidLineage(
                activity.ledgerOperationIDs,
                for: activity.collectionKey,
                quantity: activity.remainingQuantity,
                using: index.lineage
            )
    }

    private func canRemove(_ activity: CollectionActivity, using index: ActivityIndex) -> Bool {
        permitsActions && activity.kind.hasQuantityClaim
            && activity.signedQuantity > 0
            && activity.remainingQuantity > 0
            && CollectionStore.hasValidLineage(
                activity.ledgerOperationIDs,
                for: activity.collectionKey,
                quantity: activity.claimedQuantity,
                using: index.lineage
            )
            && (index.quantitiesByCollectionKey[activity.collectionKey] ?? 0) >= activity.remainingQuantity
    }

    private func canRestore(_ activity: CollectionActivity, using index: ActivityIndex) -> Bool {
        guard permitsActions, activity.kind == .removed,
              activity.remainingQuantity > 0,
              activity.removalSnapshotData != nil,
              Date.now.timeIntervalSince(activity.occurredAt) <= CollectionActivity.restoreWindow,
              CollectionStore.hasValidRemovalLineage(activity, using: index.lineage)
        else { return false }

        return !positionWasReacquired(activity, using: index)
    }

    private func actionReason(
        _ activity: CollectionActivity,
        action: Action,
        using index: ActivityIndex
    ) -> String {
        switch action {
        case .correct:
            if activity.kind != .added && activity.kind != .restored {
                return "Only added or restored entries can be corrected."
            }
            if activity.signedQuantity <= 0 { return "This entry didn’t add copies to your collection." }
            if activity.remainingQuantity == 0 { return "This entry has already been acted on." }
            if activity.itemKind != .rawCard { return "Only raw card finishes can be corrected." }
            if activity.remainingQuantity < activity.claimedQuantity {
                return "Finish correction is unavailable after some copies from this entry have been removed."
            }
            if activity.variantID == nil { return "This entry has no known finish." }
            if (index.quantitiesByCollectionKey[activity.collectionKey] ?? 0) < activity.remainingQuantity {
                return "Fewer copies remain in your collection than this entry recorded."
            }
            if !CollectionStore.hasValidLineage(
                activity.ledgerOperationIDs,
                for: activity.collectionKey,
                quantity: activity.claimedQuantity,
                using: index.lineage
            ) {
                return "This change can no longer be modified because a later edit replaced it."
            }
            return "This card is no longer in your collection."
        case .remove:
            if !activity.kind.hasQuantityClaim { return "This entry didn’t add copies to your collection." }
            if activity.signedQuantity <= 0 { return "This entry didn’t add copies to your collection." }
            if activity.remainingQuantity == 0 { return "This entry has already been acted on." }
            if (index.quantitiesByCollectionKey[activity.collectionKey] ?? 0) < activity.remainingQuantity {
                return "Fewer copies remain in your collection than this entry recorded."
            }
            if !CollectionStore.hasValidLineage(
                activity.ledgerOperationIDs,
                for: activity.collectionKey,
                quantity: activity.claimedQuantity,
                using: index.lineage
            ) {
                return "This change can no longer be modified because a later edit replaced it."
            }
            return "Fewer copies remain in your collection than this entry recorded."
        case .restore:
            if activity.removalSnapshotData == nil { return "This removal cannot be restored." }
            if activity.remainingQuantity == 0 { return "This removal has already been restored." }
            if !CollectionStore.hasValidRemovalLineage(activity, using: index.lineage) {
                return "This removal can no longer be restored because a later edit replaced it."
            }
            if positionWasReacquired(activity, using: index) { return "This card was added again after it was removed." }
            if Date.now.timeIntervalSince(activity.occurredAt) > CollectionActivity.restoreWindow {
                return "This removal is outside the restore window."
            }
            return "This removal has already been restored."
        }
    }

    /// A surviving row is not automatically a re-acquisition: a per-entry
    /// removal can leave sibling copies in that same quantity row. The disposal
    /// history must also be checked when a later acquisition has left no row.
    private func positionWasReacquired(
        _ activity: CollectionActivity,
        using index: ActivityIndex
    ) -> Bool {
        guard let data = activity.removalSnapshotData,
              let snapshot = try? JSONDecoder().decode(RemovedCardSnapshot.self, from: data),
              let operationID = snapshot.operationID else { return true }
        let removalRecordedAt = index.lineage.eventsByOperationID[operationID]?
            .map(\.recordedAt)
            .max()
        guard let removalRecordedAt else { return true }
        return CollectionStore.positionWasReacquired(
            events: index.eventsByCollectionKey[activity.collectionKey] ?? [], since: removalRecordedAt)
    }

    private func remove(_ activity: CollectionActivity) {
        guard permitsActions else { return }
        pendingRemovalID = nil
        let activityID = activity.id
        let quantity = activity.remainingQuantity
        performHistoryAction { writer, shouldContinue in
            try await writer.remove(activityID: activityID, quantity: quantity, shouldContinue: shouldContinue)
        }
    }

    private func restore(_ activity: CollectionActivity) {
        guard permitsActions else { return }
        let activityID = activity.id
        performHistoryAction { writer, shouldContinue in
            try await writer.restore(activityID: activityID, shouldContinue: shouldContinue)
        }
    }

    private func performHistoryAction(
        _ operation: @escaping @MainActor (CollectionActivityWriter, StorageGenerationContinuation) async throws -> Void
    ) {
        guard !isActionPending else { return }
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        isActionPending = true
        Task { @MainActor in
            defer { isActionPending = false }
            do {
                let writer = await CollectionActivityWriter.makeBackground(modelContainer: container)
                try await CollectionExclusiveWrites.retryingIfRequired {
                    try await operation(writer, shouldContinue)
                }
                guard generation.isCurrent(token) else { return }
                reload()
            } catch is CancellationError {
            } catch {
                guard generation.isCurrent(token) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func signedQuantity(_ quantity: Int) -> String {
        if quantity > 0 { return "+\(quantity)" }
        if quantity < 0 { return "−\(-quantity)" }
        return "—"
    }

    private func color(for kind: CollectionActivityKind) -> Color {
        switch kind {
        case .added: return .green
        case .removed: return .red
        case .restored: return .mint
        case .corrected: return .orange
        case .quantityAdjusted: return Color.accentColor
        case .undone: return .purple
        }
    }
}

struct CollectionActivityEditor: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.cardGameRuntimes) private var gameRuntimes
    @Environment(\.sharedBrowseCatalog) private var sharedBrowseCatalog
    @Environment(\.dismiss) private var dismiss
    @Bindable var activity: CollectionActivity
    private let onCorrected: () -> Void
    private let catalogOverride: (any BrowseCatalogProviding)?

    @State private var variantID: String?
    @State private var errorMessage: String?
    @State private var fallbackQuoteTask: Task<Void, Never>?
    @State private var isSaving = false
    @State private var didSaveCorrection = false
    @State private var catalogCard: IdentifiedCard?
    @State private var isLoadingFinishes = false
    @State private var finishLoadFailed = false
    @State private var finishLoadGeneration = 0

    init(activity: CollectionActivity, catalog: (any BrowseCatalogProviding)? = nil,
         onCorrected: @escaping () -> Void = {}) {
        self.activity = activity
        self.catalogOverride = catalog
        self.onCorrected = onCorrected
        _variantID = State(initialValue: activity.variantID)
    }

    var body: some View {
        Form {
            Section("Recorded") {
                LabeledContent("Action", value: activity.actionLabel)
                LabeledContent("Source", value: activity.source.label)
                LabeledContent(
                    "When",
                    value: activity.occurredAt.formatted(date: .abbreviated, time: .shortened)
                )
                LabeledContent("Game", value: gameRegistry.descriptor(for: activity.game)?.displayName ?? activity.game.label)
                LabeledContent("Item Type", value: activity.itemKind.label)
                LabeledContent("Quantity", value: signedQuantity(activity.signedQuantity))
                LabeledContent("Entry status", value: activity.isResolved ? "Resolved" : "Open")
                if let correctedAt = activity.correctedAt {
                    LabeledContent(
                        "Last Corrected",
                        value: correctedAt.formatted(date: .abbreviated, time: .shortened)
                    )
                }
            }

            if let disposition = activity.dispositionKind {
                Section(disposition == .sold ? "Sale" : "Trade") {
                    if disposition == .sold {
                        LabeledContent("Total sold for (USD)", value: activity.saleTotal?.formatted() ?? "Not recorded")
                    }
                    if let note = activity.dispositionNote, !note.isEmpty {
                        LabeledContent(disposition == .traded ? "Received / notes" : "Notes") {
                            Text(note)
                        }
                    }
                    if activity.isResolved {
                        Text("This removal was restored. The original transaction details are retained for history.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if activity.kind.hasQuantityClaim, activity.itemKind == .rawCard {
                Section {
                    Picker("Finish", selection: $variantID) {
                        if !correctionOptions.contains(where: { $0.id == activity.variantID }) {
                            Text(activity.variantLabel ?? "Unknown finish")
                                .tag(activity.variantID)
                                .disabled(true)
                        }
                        ForEach(correctionOptions) { variant in
                            Text(
                                activity.magicTreatmentEvidence.displayLabel(with: variant)
                                    ?? variant.label
                            )
                            .tag(variant.id as String?)
                        }
                    }
                    .disabled(isLoadingFinishes || catalogCard == nil)
                    if isLoadingFinishes {
                        ProgressView("Loading card finishes…")
                    } else if finishLoadFailed {
                        Text("Couldn’t load this card’s finishes.")
                            .foregroundStyle(.secondary)
                        Button("Retry") { Task { await loadFinishes() } }
                    }
                } header: {
                    Text("Correct Finish")
                } footer: {
                    Text("Compare the physical card’s set, number, stamp and foil pattern before saving. A finish correction keeps the printed card identity and applies to the copies claimed by this entry.")
                }
                .disabled(!canCorrect || isSaving)
            } else {
                Section {
                    Text("This history entry records a completed collection action. It cannot be corrected again.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Review Entry")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(!canSave || isSaving)
            }
            ToolbarItem(placement: .topBarLeading) {
                if isSaving { ProgressView().accessibilityLabel("Saving history correction") }
            }
        }
        .alert("History Action Couldn’t Be Saved", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "Please try again.")
        }
        .onDisappear {
            if didSaveCorrection { onCorrected() }
        }
        .task(id: correctionSummary) { await loadFinishes() }
    }

    private var canSave: Bool {
        canCorrect
            && catalogCard != nil
            && !isLoadingFinishes
            && variantID != activity.variantID
            && correctionOptions.contains(where: { $0.id == variantID })
    }

    private var canCorrect: Bool {
        gameRegistry.supports(activity.game, .collectionWrite)
            && activity.kind.hasQuantityClaim
            && activity.itemKind == .rawCard
            && activity.remainingQuantity > 0
            && Self.hasEnoughCopies(for: activity, in: modelContext)
            && CollectionStore(context: modelContext).hasValidLineage(
                activity.ledgerOperationIDs,
                for: activity.collectionKey,
                quantity: activity.remainingQuantity
            )
    }

    private var gameRegistry: CardGameRegistry { gameRuntimes?.registry ?? .standard }

    private var correctionOptions: [PhysicalVariant] {
        guard let card = collectionCard else { return [] }
        return Self.correctionOptions(for: card, catalogCard: catalogCard, registry: gameRegistry)
    }

    static func correctionOptions(for card: CollectedCard, catalogCard: IdentifiedCard?,
                                  registry: CardGameRegistry = .standard) -> [PhysicalVariant] {
        var options: [PhysicalVariant] = []
        if let catalogCard, catalogCard.game == card.cardGame,
           catalogCard.providerID == (card.catalogProviderID ?? card.providerID) {
            options = registry.variantPolicy(for: card.cardGame)?
                .correctionOptions(for: catalogCard.variantEvidence) ?? []
        }
        // A legacy/unsupported current value remains visible, but can never
        // authorize that finish for another printing or a later save.
        if let current = card.variant, !options.contains(where: { $0.id == current.id }) {
            options.append(current)
        }
        return options
    }

    private var correctionSummary: CatalogCardSummary? {
        guard activity.itemKind == .rawCard, let card = collectionCard else { return nil }
        return Self.correctionSummary(for: card,
            catalogGeneration: gameRuntimes?.runtime(for: card.cardGame)?.browse?.generation)
    }

    static func correctionSummary(for card: CollectedCard, catalogGeneration: String? = nil) -> CatalogCardSummary {
        let printingID = card.catalogProviderID ?? card.providerID
        let setID = card.cardGame == .pokemon
            ? printingID.lastIndex(of: "-").map { String(printingID[..<$0]) } ?? printingID
            : card.setCode.lowercased()
        return CatalogCardSummary(game: card.cardGame, providerID: printingID,
            setID: .init(game: card.cardGame, providerID: setID, pokemonPrintRun: card.pokemonPrintRun),
            setName: card.setName, setCode: card.setCode, name: card.name,
            collectorNumber: card.cardNumber, thumbnailURL: nil, imageURL: nil,
            catalogGeneration: catalogGeneration)
    }

    private func loadFinishes() async {
        finishLoadGeneration += 1
        let generation = finishLoadGeneration
        catalogCard = nil
        finishLoadFailed = false
        isLoadingFinishes = false
        guard let summary = correctionSummary else { return }
        isLoadingFinishes = true
        defer {
            if !Task.isCancelled, generation == finishLoadGeneration { isLoadingFinishes = false }
        }
        let catalog: any BrowseCatalogProviding = catalogOverride
            ?? sharedBrowseCatalog ?? gameRuntimes?.makeBrowseCatalog() ?? BrowseCatalog()
        do {
            let details = try await Self.correctionDetails(for: summary, in: catalog)
            guard !Task.isCancelled, generation == finishLoadGeneration, summary == correctionSummary else { return }
            guard details.card.game == summary.game, details.card.providerID == summary.providerID,
                  details.collectionWriteUnavailableReason == nil else {
                throw CatalogLookupError.invalidPrintingChoice
            }
            catalogCard = details.card
        } catch {
            guard !Task.isCancelled, generation == finishLoadGeneration, summary == correctionSummary else { return }
            finishLoadFailed = true
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    // Adapter catalogs require their exact current row, including release
    // membership and finish evidence that ownership records don't carry.
    static func correctionDetails(for summary: CatalogCardSummary,
                                  in catalog: any BrowseCatalogProviding) async throws -> CatalogCardDetails {
        guard summary.catalogGeneration != nil else { return try await catalog.details(for: summary) }
        let sets = try await catalog.sets(for: summary.game)
        for set in sets where set.physicalPrintingIDs?.contains(summary.providerID) == true {
            try Task.checkCancellation()
            if let row = try await catalog.completeLocalCards(in: set)?.first(where: {
                $0.game == summary.game && $0.providerID == summary.providerID && $0.setID == set.catalogID
            }) {
                return try await catalog.details(for: row)
            }
        }
        throw CatalogLookupError.invalidPrintingChoice
    }

    static func hasEnoughCopies(for activity: CollectionActivity, in context: ModelContext) -> Bool {
        guard let quantity = try? CollectionStore(context: context).logicalQuantity(
            forAnyKey: activity.collectionKey, magicTreatmentIDsRaw: activity.magicTreatmentIDsRaw
        ) else { return false }
        return quantity >= activity.remainingQuantity
    }

    private var collectionCard: CollectedCard? {
        CollectionStore(context: modelContext).card(forKey: activity.collectionKey)
    }

    private func save() {
        guard !isSaving, canSave else { return }
        guard let catalogCard,
              let variant = correctionOptions.first(where: { $0.id == variantID }) else {
            errorMessage = "The collection entry is no longer available."
            return
        }
        let collectionKey = activity.collectionKey
        let treatmentIDs = activity.magicTreatmentIDsRaw
        let activityID = activity.id
        let quantity = activity.remainingQuantity
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        isSaving = true
        Task { @MainActor in
            defer { isSaving = false }
            do {
                let writer = await CollectionActivityWriter.makeBackground(modelContainer: container)
                let result = try await CollectionExclusiveWrites.retryingIfRequired {
                    try await writer.correct(collectionKey: collectionKey, treatments: treatmentIDs,
                        activityID: activityID, quantity: quantity, variant: variant,
                        catalogCard: catalogCard, shouldContinue: shouldContinue)
                }
                guard generation.isCurrent(token) else { return }
                guard let result else {
                    errorMessage = "This entry could not be corrected."
                    return
                }
                queueFallbackPrice(input: result.input, priceKey: result.priceKey,
                                   collectionKey: result.collectionKey, shouldContinue: shouldContinue)
                didSaveCorrection = true
                dismiss()
            } catch is CancellationError {
            } catch {
                guard generation.isCurrent(token) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func queueFallbackPrice(
        input: PriceFallbackCardInput,
        priceKey: String,
        collectionKey: String,
        shouldContinue: @escaping StorageGenerationContinuation
    ) {
        // A correction can land on a destination row that already has a valid
        // observation. Leave it alone; the normal stale-target gate owns later
        // refreshes for that exact printing and finish.
        let prices = PriceStore(context: modelContext)
        let existing = prices.record(forKey: priceKey)
        let usesFallback = UserDefaults.standard.bool(forKey: "usesPriceFallback")
        let hasFinishedPrice = input.game == .pokemon
            ? PriceRefreshController.hasFinishedPokemonPrice(
                amount: existing?.effectiveUnitMarketPriceUSD,
                currencyCode: existing?.currencyCode
            )
            : PriceRefreshController.hasFinishedPrice(
                amount: existing?.effectiveUnitMarketPriceUSD,
                currencyCode: existing?.currencyCode,
                usesFallback: usesFallback
            )
        guard !hasFinishedPrice, usesFallback, PriceVendorCredentials.hasKey else { return }

        fallbackQuoteTask?.cancel()
        let container = modelContext.container
        let fallbackContext = ModelContext(container)
        let resolver = PriceFallbackQuoteResolver(context: fallbackContext, shouldContinue: shouldContinue)
        fallbackQuoteTask = Task { @MainActor in
            switch await resolver.resolve(input) {
            case let .lookup(quote):
                guard !Task.isCancelled else { return }
                let identityKey = ProductIdentity.key(
                    game: input.game,
                    printingID: input.printingID,
                    variantID: input.variant?.id,
                    treatmentIDs: input.treatmentIDs
                )
                let marketVariantID = ProductIdentityStore(context: fallbackContext)
                    .cachedVariantID(forKey: identityKey)
                let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
                _ = try? await writer.storeCatalogPrice(quote, game: input.game, printingID: input.printingID,
                    variantID: input.variant?.id, treatments: input.treatmentIDs,
                    marketVariantID: marketVariantID, collectionKey: collectionKey, shouldContinue: shouldContinue)
            case .failed:
                break
            }
        }
    }

    private func signedQuantity(_ quantity: Int) -> String {
        if quantity > 0 { return "+\(quantity)" }
        if quantity < 0 { return "−\(-quantity)" }
        return "—"
    }
}
