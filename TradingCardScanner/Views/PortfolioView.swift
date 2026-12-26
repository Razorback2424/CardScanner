import SwiftUI
import SwiftData
import UIKit

/// One meaning per colour.
///
/// Green stopped meaning "gain" the moment it also meant "this is the
/// portfolio": a red loss beside a green current value reads as two facts of
/// the same kind, and the eye has to be told which green is which. So value is
/// neutral, direction is green/red, and orange is reserved for things a person
/// can actually act on.
enum PortfolioPalette {
    /// Positive market or performance movement, and nothing else.
    static let gain = Color(red: 0.118, green: 0.557, blue: 0.243)
    /// Negative movement, and nothing else.
    static let loss = Color(red: 0.788, green: 0.231, blue: 0.192)
    /// An actionable integrity or provider problem. Never decoration.
    static let attention = Color(uiColor: .systemOrange)
    /// The valuation itself. Deliberately not a signal colour — it is the
    /// subject of the screen, not a judgement about it.
    static let value = Color.primary
    /// The money/refresh accent shared by collection and portfolio controls,
    /// distinct from the neutral value text and from gain/loss direction.
    static let money = Color(red: 0.18, green: 0.55, blue: 0.34)

    static func direction(_ amount: Money) -> Color {
        if amount.isZero { return .secondary }
        return amount < .zero ? loss : gain
    }

    static func directionFill(_ amount: Money) -> Color {
        if amount.isZero { return Color(uiColor: .systemGray).opacity(0.12) }
        return amount < .zero
            ? Color(uiColor: .systemRed).opacity(0.12)
            : Color(uiColor: .systemGreen).opacity(0.14)
    }
}

func portfolioPriceRefreshMessage(_ result: PriceRefreshController.Summary) -> String {
    let finishText = portfolioFinishUpdateText(result)
    let baseMessage: String
    if result.wasCancelled {
        baseMessage = "Refresh stopped"
    } else if result.targetBuildFailed {
        baseMessage = "Prices could not be read. Try again."
    } else if result.providerUnreachable {
        baseMessage = "The card catalog is unreachable. Check your connection and try again."
    } else if result.persistenceFailed {
        baseMessage = "Some price updates could not be saved. Try again."
    } else if result.gradedTransportFailures > 0 {
        baseMessage = "Some graded price checks could not be completed. Try again."
    } else if result.gradedUnresolvedIdentities > 0 {
        baseMessage = "Some graded identities couldn’t be resolved. Coverage remains unverified."
    } else if result.gradedIncompleteChecks > 0 {
        baseMessage = "Some graded price checks are incomplete. Try again."
    } else if result.gradedLookupMisses > 0 {
        baseMessage = "Prices checked; no graded listing was found for \(result.gradedLookupMisses) owned \(result.gradedLookupMisses == 1 ? "slab" : "slabs")."
    } else if result.reconciledDuplicateRecords > 0 {
        baseMessage = "Prices checked; repaired \(result.reconciledDuplicateRecords) duplicate price rows."
    } else if result.failed > 0 {
        baseMessage = "Prices updated with some issues"
    } else if finishText.isEmpty {
        let checkedTime = result.checkedAt.formatted(date: .omitted, time: .shortened)
        if result.foundNothingNewer,
           let sourceUpdate = result.latestSourceUpdate,
           !Calendar.autoupdatingCurrent.isDate(sourceUpdate, inSameDayAs: result.checkedAt) {
            let marketDay = PriceDisplay.relativeMarketDay(
                asOf: sourceUpdate,
                now: result.checkedAt,
                calendar: .autoupdatingCurrent
            )
            baseMessage = "Checked \(checkedTime) · Market data from \(marketDay)."
        } else {
            baseMessage = "Prices checked \(checkedTime)."
        }
    } else {
        baseMessage = ""
    }

    if finishText.isEmpty { return baseMessage }
    if baseMessage.isEmpty { return finishText }
    return "\(baseMessage) · \(finishText)"
}

private func portfolioFinishUpdateText(_ result: PriceRefreshController.Summary) -> String {
    var finishUpdates: [String] = []
    if result.repairedFinishes > 0 {
        finishUpdates.append(
            "Catalog corrected \(result.repairedFinishes) card \(result.repairedFinishes == 1 ? "finish" : "finishes")"
        )
    }
    if result.backfilledFinishes > 0 {
        finishUpdates.append(
            "Finish added to \(result.backfilledFinishes) \(result.backfilledFinishes == 1 ? "card" : "cards")"
        )
    }
    return finishUpdates.joined(separator: " · ")
}

private func portfolioFallbackMessage(
    _ message: String,
    status: PriceRefreshController.Status
) -> String {
    guard case let .finished(result) = status else { return message }
    let finishText = portfolioFinishUpdateText(result)
    return finishText.isEmpty ? message : "\(message) · \(finishText)"
}

private let portfolioMoversExplanation = "Movers reflect market price changes while you owned these holdings. Added, removed, corrected, newly priced, and re-sourced values are excluded."

struct PortfolioInfoButton<Content: View>: View {
    let label: String
    private let content: () -> Content
    @State private var isPresented = false

    init(label: String, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.content = content
    }

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "info.circle")
                .imageScale(.small)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .popover(isPresented: $isPresented) {
            content()
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// A screen Portfolio pushes with a snapshot of its input. Identity is the
/// push, not the snapshot, so a refreshed value keeps the screen open.
private struct PortfolioPush<Snapshot>: Identifiable, Hashable {
    let id = UUID()
    let snapshot: Snapshot

    init(_ snapshot: Snapshot) {
        self.snapshot = snapshot
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

private struct PortfolioDetailsSnapshot {
    let summary: PortfolioSummary
    let historyResult: PortfolioHistoryResult?
}

/// The collection's home screen. It presents the value and accounting already
/// produced by `PortfolioEngine`; it never recomputes or replays history itself.
/// Screens Portfolio pushes by value. Collection lives here rather than in a
/// tab of its own: it is the full list behind Portfolio's summary.
enum PortfolioRoute: Hashable {
    case collection
}

struct PortfolioView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var portfolio: PortfolioEngine
    /// Deliberately unobserved. A running refresh publishes progress on a
    /// one-second cadence, and observing it here re-evaluated the hero, the chart, the
    /// movers and every holding row on each publication. The two places that
    /// actually read it are child views below — the same isolation the
    /// app-scoped `StoreRevisionMonitor` applies in `ContentView`.
    let refresh: PriceRefreshController
    @ObservedObject var history: PortfolioHistoryStore
    let onRefresh: @MainActor () async -> CollectionRefreshOutcome
    /// Lets the owner of the collection sort pick price order before "See all"
    /// pushes Collection.
    let onOpenCollectionSortedByPrice: @MainActor () -> Void
    var onOpenScanner: @MainActor () -> Void = {}
    /// Builds Collection for this stack. The root owns Collection's services,
    /// so Portfolio only supplies the path it pushes onto.
    var collectionDestination: @MainActor (Binding<NavigationPath>) -> AnyView = { _ in AnyView(EmptyView()) }
    /// Debug routes that land in Collection push it once on launch.
    var opensCollectionOnLaunch = false
    @State private var path = NavigationPath()
    @State private var isShowingSettings = false
    /// What the last tap on Refresh did. Collection reports its own the same way.
    @State private var refreshFeedback: CollectionRefreshStatusPresentation?
    @State private var refreshFeedbackTask: Task<Void, Never>?
    @AppStorage(PortfolioShowcasePreference.cardsOnlyKey) private var showcaseCardsOnly = false
    @State private var contributorContext: PortfolioContributorContext?
    @State private var detailsDestination: PortfolioPush<PortfolioDetailsSnapshot>?
    @State private var pendingRemoval: RemovedCardSnapshot?
    @State private var restoringRemovalID: UUID?
    @State private var removalErrorMessage: String?
    @State private var isShowingQuantityRepairConfirmation = false
    @State private var quantityRepairError: String?
    @State private var isRepairingQuantities = false
    @State private var isRebuildingPortfolioEvidence = false
    @State private var historyScrubSelection = PortfolioHistoryScrubSelection()

    private var historyRange: PortfolioHistoryRange {
        get { history.range }
        nonmutating set { history.range = newValue }
    }

    /// Present one completed period at a time. The chart, totals, movers and
    /// selected chip all retain this result's range until its replacement is
    /// ready, avoiding an empty frame or old totals under a new period label.
    private var activeHistoryResult: PortfolioHistoryResult? {
        history.result
    }

    /// Reports the result, then steps aside. A lasting problem keeps its own
    /// marker on the Settings button.
    private func refreshAndReport() async {
        refreshFeedbackTask?.cancel()
        refreshFeedback = nil
        let outcome = await onRefresh()
        guard let presentation = CollectionRefreshStatusResolver.presentation(for: outcome) else { return }
        withAnimation(.easeIn(duration: 0.18)) { refreshFeedback = presentation }
        UIAccessibility.post(notification: .announcement, argument: presentation.message)
        refreshFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) { refreshFeedback = nil }
        }
    }

    private var isStartingCollection: Bool {
        guard let summary = portfolio.summary, summary.isAuthoritative,
              summary.copyCount == 0 else { return false }
        // Wait for history to load before calling an empty collection new.
        // The history engine retains an anchor even outside the chosen range.
        return history.result?.isEmpty == true
    }

    /// Scrub values are resolved from the result for the active range. This
    /// keeps an in-flight range change or history refresh from showing an old
    /// point that only existed in a previous result.
    private var selectedHistoryPoint: PortfolioHistoryPoint? {
        historyScrubSelection.selectedPoint(in: activeHistoryResult)
    }

    private var portfolioHeadlineValue: Money? {
        historyScrubSelection.headlineValue(
            in: activeHistoryResult,
            currentValue: portfolio.summary?.currentValue
        )
    }

    private var startsAtPhase3DebugSection: Bool {
#if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-ui_debug_route"),
              arguments.indices.contains(index + 1) else { return false }
        return arguments[index + 1] == "PortfolioPhase3"
#else
        return false
#endif
    }

    private var opensContributorsDebugScreen: Bool {
#if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-ui_debug_route"),
              arguments.indices.contains(index + 1) else { return false }
        return arguments[index + 1] == "PortfolioContributors"
#else
        return false
#endif
    }

    private var startsAtMostValuableCardsDebugSection: Bool {
#if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-ui_debug_route"),
              arguments.indices.contains(index + 1) else { return false }
        return arguments[index + 1] == "PortfolioMostValuable"
#else
        return false
#endif
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { proxy in
                ScrollView {
                    // Generous section spacing lets the hero, chart,
                    // Showcase, and movers each read as their own block.
                    LazyVStack(alignment: .leading, spacing: 36) {
                        if isStartingCollection {
                            ContentUnavailableView {
                                Label("Start your collection", systemImage: "rectangle.stack.badge.plus")
                            } description: {
                                Text("Scan your first card to track your collection and its market value.")
                            } actions: {
                                Button("Scan your first card", systemImage: "camera", action: onOpenScanner)
                                    .buttonStyle(.borderedProminent)
                            }
                            .frame(minHeight: 320)
                            .padding(.horizontal, 16)
                        } else {
                            portfolioHero
                                .padding(.horizontal, 16)
                        }
                        if let summary = portfolio.summary {
                            if showsIntegrityWarning(summary.defects) {
                                integrityWarning(summary.defects)
                                    .padding(.horizontal, 16)
                            }

                            if showsDashboard(summary), !isStartingCollection {
                                VStack(alignment: .leading, spacing: 14) {
                                    PortfolioHistoryView(
                                        history: history,
                                        selection: $historyScrubSelection
                                    )
                                    periodControl
                                        .padding(.horizontal, 16)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                bestCardsRail
                                    .id("most-valuable-cards-owned")

                                biggestMovers { result in
                                    // Data details describe this launch's
                                    // replay; the launch screen has none yet.
                                    guard !summary.isProvisional else { return }
                                    detailsDestination = PortfolioPush(PortfolioDetailsSnapshot(
                                        summary: summary,
                                        historyResult: result
                                    ))
                                }
                                .padding(.horizontal, 16)
                                .id("phase3-movers")
                            }

                        } else if showsIntegrityWarning(portfolio.integrityDefects) {
                            integrityWarning(portfolio.integrityDefects)
                                .padding(.horizontal, 16)
                        } else {
                            ProgressView("Calculating portfolio…")
                                .frame(maxWidth: .infinity, minHeight: 140)
                        }
                    }
                    .padding(.bottom, 8)
                    .contentWidthLimit(.wide)
                }
                .task(id: portfolio.inputRevision) {
                    guard startsAtMostValuableCardsDebugSection else { return }
                    try? await Task.sleep(for: .milliseconds(250))
                    proxy.scrollTo("most-valuable-cards-owned", anchor: .top)
                }
                .task {
                    guard startsAtPhase3DebugSection else { return }
                    try? await Task.sleep(for: .milliseconds(250))
                    proxy.scrollTo("phase3-movers", anchor: .top)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    PortfolioRefreshButton(refresh: refresh, onRefresh: refreshAndReport)
                        .disabled(isStartingCollection)

                    Button("Collection", systemImage: "rectangle.stack", action: openCollection)
                        .labelStyle(.iconOnly)
                        .accessibilityHint("Opens your full collection")

                    // Pricing & Data lives in Settings; the attention dot
                    // follows it so a problem is still visible from here.
                    Button("Settings", systemImage: "gearshape") {
                        isShowingSettings = true
                    }
                    .labelStyle(.iconOnly)
                    .modifier(
                        PortfolioAttentionBadge(
                            refresh: refresh,
                            needsAttentionFromPortfolio: needsAttentionFromPortfolio,
                            accessibilityLabel: "Settings"
                        )
                    )
                }
            }
            .navigationBarTitleDisplayMode(.inline)
#if DEBUG
            .task(id: activeHistoryResult) {
                guard ProcessInfo.processInfo.arguments.contains("PortfolioAdditions"),
                      let summary = portfolio.summary, let result = activeHistoryResult else { return }
                detailsDestination = PortfolioPush(PortfolioDetailsSnapshot(summary: summary, historyResult: result))
            }
#endif
            .task {
                // Debug routes only. On iPad a push made while the opening
                // screen hands off, or an initial non-empty path, is shown as
                // the root; wait for the stack to settle first.
                guard opensCollectionOnLaunch else { return }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, path.isEmpty else { return }
                openCollection()
            }
            .navigationDestination(for: PortfolioRoute.self) { route in
                switch route {
                case .collection:
                    collectionDestination($path)
                }
            }
            .navigationDestination(item: $detailsDestination) { destination in
                PortfolioDetailsView(
                    portfolio: portfolio,
                    history: history,
                    fallbackSummary: destination.snapshot.summary,
                    refresh: refresh,
                    snapshotHistoryResult: destination.snapshot.historyResult,
                    onRemoved: presentUndo(for:)
                )
            }
            .navigationDestination(item: $contributorContext) { context in
                PortfolioContributorsView(
                    fallbackContext: context,
                    holdings: portfolio.holdings,
                    history: history,
                    onRemoved: presentUndo(for:)
                )
            }
            .task(id: portfolio.inputRevision) {
                guard opensContributorsDebugScreen,
                      let attribution = portfolio.summary?.attribution else { return }
                contributorContext = todayContext(attribution)
            }
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView(onRemovedCard: presentUndo(for:))
        }
        .alert(
            "Reconciliation failed",
            isPresented: Binding(
                get: { quantityRepairError != nil },
                set: { if !$0 { quantityRepairError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { quantityRepairError = nil }
        } message: {
            Text(quantityRepairError ?? "Try again.")
        }
        .safeAreaInset(edge: .bottom) {
            if let pendingRemoval {
                removalUndoBanner(pendingRemoval).contentWidthLimit(.standard)
            }
        }
        .alert("Removal Couldn’t Be Restored", isPresented: removalErrorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(removalErrorMessage ?? "Please try again.")
        }
    }

    /// The half of "needs attention" that does not read the refresh
    /// controller. `PortfolioAttentionBadge` adds the other half, so this view
    /// never has to observe a four-times-a-second publisher to draw a dot.
    private var needsAttentionFromPortfolio: Bool {
        PortfolioAttentionState.needsAttentionFromPortfolio(
            summary: portfolio.summary,
            integrityDefects: portfolio.integrityDefects,
            historyResult: activeHistoryResult
        )
    }

    private var isScrubbingMidnightAnchor: Bool {
        guard let selected = selectedHistoryPoint, !selected.isLive,
              let active = activeHistoryResult,
              PortfolioHistoryDisplay.isMidnightAnchoredOneDay(active) else { return false }
        return selected.id == active.points.first?.id
    }

    private var portfolioValueAccessibilityLabel: String {
        PortfolioHeadlineAccessibility.label(
            selectedPoint: selectedHistoryPoint,
            currentValue: portfolio.summary?.currentValue,
            isRecomputing: portfolio.isRecomputing
                || (portfolio.summary == nil && portfolio.integrityDefects.isEmpty),
            isMidnightAnchor: isScrubbingMidnightAnchor
        )
    }

    private var canRepairQuantityDefects: Bool {
        let defects = portfolio.summary?.defects ?? portfolio.integrityDefects
        guard !defects.isEmpty else { return false }
        return defects.allSatisfy {
            $0.reason == .quantityMismatch && $0.canRepairQuantity
        }
    }

    /// An unexplained value change found while the portfolio is still
    /// recalculating is usually the half-applied state that recalculation is
    /// about to settle. Raise it only if it survives the recalculation.
    private func showsIntegrityWarning(_ defects: [LedgerIntegrityDefect]) -> Bool {
        guard !defects.isEmpty else { return false }
        return !(portfolio.isRecomputing && defects.allSatisfy { $0.reason == .unattributedValueChange })
    }

    private var hasAttributionDefect: Bool {
        let defects = portfolio.summary?.defects ?? portfolio.integrityDefects
        return defects.contains { $0.reason == .unattributedValueChange }
    }

    private var integrityWarningTitle: String {
        let defects = portfolio.summary?.defects ?? portfolio.integrityDefects
        if defects.isEmpty {
            return "History is paused while portfolio data reconciles."
        }
        if defects.allSatisfy({ $0.reason == .unattributedValueChange }) {
            return "A portfolio change needs pricing reconciliation."
        }
        if defects.allSatisfy({ $0.reason == .quantityMismatch && $0.canRepairQuantity }) {
            return "History is paused until the collection records reconcile."
        }
        return "History is paused until portfolio data reconciles."
    }

    private var periodControl: some View {
        PortfolioPeriodControl(
            displayedRange: history.displayedRange,
            activeChange: activeHistoryResult?.accounting?.market ?? .zero
        ) { range in
            historyRange = range
        }
    }

    /// The chart, Showcase and movers render for an authoritative summary, and
    /// at launch for the provisional one when the previous launch's dashboard
    /// was cached with it. Without that cache a provisional value stands
    /// alone rather than above a chart claiming history is being recorded.
    private func showsDashboard(_ summary: PortfolioSummary) -> Bool {
        if summary.isAuthoritative { return true }
        return summary.isProvisional && history.isShowingLaunchResult
    }

    /// The valuation, and nothing that depends on a period.
    ///
    /// The decorative sparkline is gone: there is one authoritative trend
    /// display, and it is the chart a person can actually scrub.
    private var portfolioHero: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    if let currentValue = portfolioHeadlineValue {
                        let parts = currentValue.heroParts()
                        Text(parts.whole)
                            .font(.system(size: 54, weight: .bold, design: .rounded))
                            .foregroundStyle(PortfolioPalette.value)
                        if !parts.fraction.isEmpty {
                            Text(parts.fraction)
                                // Between .secondary and .tertiary: the cents
                                // recede without dropping out of the number.
                                .font(.system(size: 34, weight: .bold, design: .rounded))
                                .foregroundStyle(.secondary.opacity(0.75))
                        }
                    } else {
                        Text(portfolio.integrityDefects.isEmpty ? "—" : "Value unavailable")
                            .font(.system(size: 54, weight: .bold, design: .rounded))
                            .foregroundStyle(PortfolioPalette.value)
                    }
                }
                .monospacedDigit()
                // −0.02em at 54pt. Tabular figures set loose at display size;
                // the mockup pulls them back together.
                .tracking(-1.08)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .contentTransition(.numericText())
                .animation(.snappy, value: portfolioHeadlineValue)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(portfolioValueAccessibilityLabel)
            }

            if selectedHistoryPoint?.isLive != false, let freshness = portfolio.summary?.priceFreshness() {
                switch freshness {
                case .historical:
                    Text("Includes historical price estimates").font(.caption).foregroundStyle(.secondary)
                case .stale:
                    Text("Includes stale prices").font(.caption).foregroundStyle(.secondary)
                case .current:
                    EmptyView()
                }
            }

            if let selectedHistoryPoint {
                Text(
                    selectedHistoryPoint.isLive
                        ? "Today"
                        : isScrubbingMidnightAnchor
                            ? "Midnight"
                            : selectedHistoryPoint.displayDay.formatted(PortfolioCalendar.dayFormat(date: .abbreviated))
                )
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.12), in: Capsule())
                .accessibilityHidden(true)
            } else if let summary = portfolio.summary, showsDashboard(summary),
                      let active = activeHistoryResult,
                      let accounting = active.accounting {
                let periodLabel = PortfolioHistoryDisplay.heroPeriodLabel(for: active)
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 4) {
                            PortfolioAmountPill(
                                amount: accounting.market,
                                showsArrow: true
                            )
                            Text(periodLabel)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        HStack(spacing: 8) {
                            PortfolioAmountPill(
                                amount: accounting.market,
                                showsArrow: true
                            )
                            // Name the period beside the number so the change reads
                            // without a glance down to the range control.
                            Text(periodLabel)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                }
                .accessibilityElement(children: .combine)

            }

            PriceRefreshActivityRow(
                refresh: refresh,
                isRecomputing: portfolio.isRecomputing
            )

            if let refreshFeedback {
                Text(refreshFeedback.message)
                    .font(.subheadline)
                    .foregroundStyle(refreshFeedback.isWarning ? PortfolioPalette.attention : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                    .accessibilityIdentifier("portfolio-refresh-feedback")
            }

            if portfolio.summary?.isMigrationDay == true {
                Text("Tracking started today")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    private func integrityWarning(_ defects: [LedgerIntegrityDefect]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(
                integrityWarningTitle,
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(PortfolioPalette.attention)

            Text("\(defects.count) \(defects.count == 1 ? "issue needs" : "issues need") reconciliation.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            ForEach(Array(defects.prefix(3))) { defect in
                Text(integrityDefectDescription(defect))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if defects.count > 3 {
                Text("And \(defects.count - 3) more. See Pricing & Data for details.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Button("View data details") {
                detailsDestination = PortfolioPush(PortfolioDetailsSnapshot(
                    summary: portfolio.summary ?? PortfolioSummary(defects: defects, isAuthoritative: false),
                    historyResult: nil
                ))
            }
            .font(.subheadline.weight(.semibold))

            if canRepairQuantityDefects {
                Button {
                    isShowingQuantityRepairConfirmation = true
                } label: {
                    HStack {
                        if isRepairingQuantities { ProgressView().accessibilityLabel("Reconciling quantities") }
                        Text("Reconcile with Collection")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(PortfolioPalette.attention)
                .disabled(isRepairingQuantities)
                .accessibilityHint("Records append-only quantity corrections without changing collection contents")
                .confirmationDialog(
                    "Reconcile with Collection",
                    isPresented: $isShowingQuantityRepairConfirmation,
                    titleVisibility: .visible
                ) {
                    Button("Reconcile") {
                        repairQuantityMismatches()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your collection contents will remain unchanged. Append-only quantity correction events will be recorded for the mismatched positions.")
                }
            }

            if hasAttributionDefect {
                Button {
                    rebuildPortfolioEvidence()
                } label: {
                    if isRebuildingPortfolioEvidence {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Retry reconciliation")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .disabled(isRebuildingPortfolioEvidence)
                .accessibilityHint("Re-reads stored collection and pricing data and recalculates the portfolio")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            PortfolioPalette.attention.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private func integrityDefectDescription(_ defect: LedgerIntegrityDefect) -> String {
        if defect.reason == .quantityMismatch,
           let holding = portfolio.holdings.first(where: { $0.collectionKey == defect.collectionKey }) {
            return "\(holding.name): collection records disagree about the quantity."
        }
        return defect.reason.title
    }

    private func repairQuantityMismatches() {
        guard !isRepairingQuantities else { return }
        let defects = portfolio.summary?.defects ?? portfolio.integrityDefects
        guard !defects.isEmpty else { return }
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        isRepairingQuantities = true
        Task { @MainActor in
            defer { isRepairingQuantities = false }
            do {
                let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
                try await writer.repairQuantities(defects, shouldContinue: shouldContinue)
                guard generation.isCurrent(token) else { return }
                await Task.yield()
                guard generation.isCurrent(token) else { return }
                portfolio.recompute(context: modelContext, bypassPriceRefreshGate: true)
            } catch is CancellationError {
            } catch {
                guard generation.isCurrent(token) else { return }
                quantityRepairError = "No changes were saved. The repair can be retried after the records are available."
            }
        }
    }

    private func rebuildPortfolioEvidence() {
        guard !isRebuildingPortfolioEvidence else { return }
        isRebuildingPortfolioEvidence = true
        Task { @MainActor in
            await portfolio.recomputeAndWait(context: modelContext)
            isRebuildingPortfolioEvidence = false
        }
    }

    @ViewBuilder
    private func biggestMovers(
        _ onOpenDetails: @escaping (PortfolioHistoryResult) -> Void
    ) -> some View {
        if let active = activeHistoryResult {
            let total = active.accounting?.market ?? .zero
            let heading = Text(PortfolioHistoryDisplay.moversHeading(for: active))
                .font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            let explanation = PortfolioInfoButton(label: "About market movers") {
                PortfolioMoversInfoPopover(result: active, onOpenDetails: onOpenDetails)
            }
            .imageScale(.small)
            let seeAll = Button("See all") {
                contributorContext = PortfolioContributorContext.historical(from: active)
            }
            .font(.subheadline.weight(.semibold))
            VStack(alignment: .leading, spacing: 12) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        heading.fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 16) {
                            explanation
                            seeAll
                        }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        HStack(spacing: 6) {
                            heading
                            explanation
                        }
                        Spacer(minLength: 8)
                        seeAll
                    }
                }

                Text(PortfolioHistoryDisplay.signedCurrency(total))
                    .font(.title2.bold().monospacedDigit())
                    .foregroundStyle(PortfolioPalette.direction(total))

                if !active.hasEligibleMarketMovement {
                    Label("No market movement in \(active.range.rawValue)", systemImage: "minus.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    PortfolioContributorPreview(
                        contributions: active.contributions,
                        total: total,
                        holdings: portfolio.holdings,
                        movementDetails: active.movementDetails,
                        history: history,
                        onRemoved: presentUndo(for:)
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // Recomputing for a newly chosen period. Say nothing rather than
            // claim the market was flat.
            EmptyView()
        }
    }

    private func openCollection() {
        path.append(PortfolioRoute.collection)
    }

    @ViewBuilder
    private var bestCardsRail: some View {
        // The publisher orders priced holdings before unpriced holdings, so
        // stop at the first missing value instead of allocating a filtered
        // copy of the entire holdings array on every body evaluation.
        let priced = portfolio.holdings.prefix(while: { $0.holdingValue != nil })
        let ranked = showcaseCardsOnly ? Array(priced.filter { !$0.isSealed }) : Array(priced)
        // Resolve each tile's period movement here, in the dashboard body, and
        // make it part of the ForEach data. A lazy stack only re-renders a
        // cell when its element changes; reading the history result inside
        // the cell closure left a tile stuck on a movement-less frame when
        // the period's result landed after the rail first appeared.
        let tiles = ranked.prefix(5).map { holding in
            PortfolioShowcaseTileModel(
                holding: holding,
                unitMovement: activeHistoryResult?
                    .movement(for: holding.collectionKey)?
                    .cumulativeUnitMovement
            )
        }

        if !ranked.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Showcase")
                        .font(.title3.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("See all") {
                        onOpenCollectionSortedByPrice()
                        openCollection()
                    }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHint("Opens your collection sorted by price, highest first")
                }
                // The rail scrolls edge to edge; its heading keeps the page margin.
                .padding(.horizontal, 16)
                .accessibilityElement(children: .combine)

                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(tiles) { tile in
                            NavigationLink {
                                PortfolioOwnedCardDestination(
                                    collectionKey: tile.holding.collectionKey,
                                    holding: tile.holding,
                                    history: history,
                                    onRemoved: presentUndo(for:)
                                )
                            } label: {
                                PortfolioBestCardTile(
                                    holding: tile.holding,
                                    unitMovement: tile.unitMovement
                                )
                            }
                            .buttonStyle(.plain)
                            .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in
                                dynamicTypeSize.isAccessibilitySize ? width : 136
                            }
                        }
                    }
                }
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .contentMargins(.bottom, 4, for: .scrollContent)
            }
        }
    }

    // MARK: - Removal undo

    private func presentUndo(for removed: RemovedCardSnapshot) {
        pendingRemoval = removed
    }

    private func undoRemoval(_ removed: RemovedCardSnapshot) {
        guard restoringRemovalID == nil, pendingRemoval?.id == removed.id else { return }
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        restoringRemovalID = removed.id
        Task { @MainActor in
            defer { restoringRemovalID = nil }
            do {
                let writer = await CollectionActivityWriter.makeBackground(modelContainer: container)
                try await CollectionExclusiveWrites.retryingIfRequired {
                    try await writer.restore(snapshot: removed, shouldContinue: shouldContinue)
                }
                // Another removal can replace the banner while this write waits.
                guard generation.isCurrent(token), pendingRemoval?.id == removed.id else { return }
                pendingRemoval = nil
            } catch is CancellationError {
            } catch {
                guard generation.isCurrent(token), pendingRemoval?.id == removed.id else { return }
                removalErrorMessage = error.localizedDescription
            }
        }
    }

    private var removalErrorBinding: Binding<Bool> {
        Binding(
            get: { removalErrorMessage != nil },
            set: { if !$0 { removalErrorMessage = nil } }
        )
    }

    @ViewBuilder
    private func removalUndoBanner(_ removed: RemovedCardSnapshot) -> some View {
        if let expiresAt = removed.restoreExpiresAt {
            RemovalUndoBanner(
                name: removed.name,
                expiresAt: expiresAt,
                isRestoring: restoringRemovalID == removed.id,
                onUndo: { undoRemoval(removed) },
                onDismiss: { pendingRemoval = nil }
            )
            .disabled(restoringRemovalID != nil)
        }
    }

    private func todayContext(_ attribution: PortfolioClose.Attribution) -> PortfolioContributorContext {
        let today = PortfolioCalendar.day(
            containing: .now,
            in: PortfolioCalendar.pinnedTimeZone() ?? .current
        )
        return PortfolioContributorContext(
            id: "today-\(today.timeIntervalSinceReferenceDate)",
            title: "Today’s market movement",
            total: attribution.market,
            contributions: portfolio.contributionIndex.byDay[today, default: [:]],
            movementDetails: portfolio.contributionIndex.detailsByDay[today, default: [:]],
            hasEligibleMarketMovement: portfolio.contributionIndex.daysWithEligibleMarketMovement.contains(today),
            coverageDescription: todayCoverageDescription(portfolio.summary?.coverage)
        )
    }

    private func todayCoverageDescription(_ coverage: PortfolioCoverage?) -> String? {
        guard let coverage else { return nil }
        return "\(coverage.refreshed) of \(coverage.total) holdings checked today"
    }

}

private struct PortfolioExcludedCopiesDisclosure: View {
    let summary: PortfolioSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if summary.unpricedCount > 0 {
                Text("\(summary.unpricedCount) \(summary.unpricedCount == 1 ? "copy is" : "copies are") unpriced, not included in the total.")
            }
            if summary.otherCurrencyCount > 0 {
                Text("\(summary.otherCurrencyCount) \(summary.otherCurrencyCount == 1 ? "copy is" : "copies are") priced in another currency, not included in the total.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct PortfolioMoversInfoPopover: View {
    let result: PortfolioHistoryResult
    let onOpenDetails: (PortfolioHistoryResult) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(portfolioMoversExplanation)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Button("View market movement details") {
                dismiss()
                onOpenDetails(result)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(PortfolioPalette.money)
            .buttonStyle(.plain)
        }
        .frame(width: 280, alignment: .leading)
        .padding(16)
    }
}

private struct PortfolioPeriodControl: View {
    @ScaledMetric(relativeTo: .subheadline) private var periodMinimumWidth: CGFloat = 44
    let displayedRange: PortfolioHistoryRange
    let activeChange: Money
    var accessibilityHint: String = "Choose the period used for the portfolio summary, chart, and movers."
    let onSelect: (PortfolioHistoryRange) -> Void

    var body: some View {
        let ranges = PortfolioHistoryRange.allCases
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                ForEach(Array(ranges.enumerated()), id: \.element) { index, range in
                    periodButton(range)
                    if index < ranges.count - 1 { Spacer(minLength: 0) }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: periodMinimumWidth))], spacing: 4) {
                ForEach(ranges, id: \.self) { range in
                    periodButton(range)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .accessibilityHint(accessibilityHint)
    }

    private func periodButton(_ range: PortfolioHistoryRange) -> some View {
        let isSelected = range == displayedRange
        return Button {
            onSelect(range)
        } label: {
            Text(range.rawValue)
                .font(.subheadline.weight(.semibold))
                .fixedSize()
                .foregroundStyle(isSelected ? PortfolioPalette.direction(activeChange) : .secondary)
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(isSelected ? PortfolioPalette.directionFill(activeChange) : .clear, in: Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(range.accessibilityName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct PortfolioContributorContext: Identifiable, Hashable {
    let id: String
    let title: String
    let total: Money
    let contributions: [String: Money]
    let movementDetails: [String: PortfolioContributionDetail]
    let hasEligibleMarketMovement: Bool
    let coverageDescription: String?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    static func historical(from result: PortfolioHistoryResult) -> PortfolioContributorContext {
        PortfolioContributorContext(
            id: "history-\(result.range.rawValue)-\(result.accountingInterval?.anchorDate.timeIntervalSinceReferenceDate ?? 0)",
            title: "Contributors · \(result.range.rawValue)",
            total: result.accounting?.market ?? .zero,
            contributions: result.contributions,
            movementDetails: result.movementDetails,
            hasEligibleMarketMovement: result.hasEligibleMarketMovement,
            coverageDescription: coverageDescription(for: result.coverage)
        )
    }

    static func coverageDescription(for coverage: PortfolioHistoryCoverage) -> String {
        var text = "Coverage: \(coverage.completeDays) complete · \(coverage.partialDays) partial · \(coverage.unknownDays) unknown days"
        if let live = coverage.live {
            text += "\nToday: \(live.refreshed) checked · \(live.carriedForward) carried forward"
        }
        return text
    }

    static func resolve(
        historyResult: PortfolioHistoryResult?,
        fallback: PortfolioContributorContext
    ) -> PortfolioContributorContext {
        guard let historyResult else { return fallback }
        return .historical(from: historyResult)
    }
}

private struct PortfolioContributionRowModel: Identifiable {
    enum Kind {
        case holding(PortfolioHoldingSnapshot)
        case previouslyOwned
        case otherHoldings
    }

    let kind: Kind
    let amount: Money
    let movementDetail: PortfolioContributionDetail?

    var id: String {
        switch kind {
        case let .holding(holding): return holding.collectionKey
        case .previouslyOwned: return "previously-owned"
        case .otherHoldings: return "other-holdings"
        }
    }

    var collectionKey: String? {
        if case let .holding(holding) = kind { return holding.collectionKey }
        return nil
    }

    var title: String {
        switch kind {
        case let .holding(holding): return holding.name
        case .previouslyOwned: return "Former or unmatched holdings"
        case .otherHoldings: return "Remaining contributors"
        }
    }

    var detail: String? {
        switch kind {
        case let .holding(holding):
            return holding.detail
        case .previouslyOwned, .otherHoldings: return nil
        }
    }

    var holding: PortfolioHoldingSnapshot? {
        if case let .holding(holding) = kind { return holding }
        return nil
    }
}

private enum PortfolioContributionOrder: String, CaseIterable, Identifiable {
    case impact = "Impact"
    case gainers = "Gainers"
    case losers = "Losers"

    var id: String { rawValue }
}

private enum PortfolioContributionPresentation {
    static func rows(
        contributions: [String: Money],
        holdings: [PortfolioHoldingSnapshot],
        movementDetails: [String: PortfolioContributionDetail] = [:]
    ) -> [PortfolioContributionRowModel] {
        let byKey = Dictionary(holdings.map { ($0.collectionKey, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [PortfolioContributionRowModel] = []
        var unknown = Money.zero
        for (key, amount) in contributions where !amount.isZero {
            if let holding = byKey[key] {
                result.append(
                    PortfolioContributionRowModel(
                        kind: .holding(holding),
                        amount: amount,
                        movementDetail: movementDetails[key]
                    )
                )
            } else {
                unknown += amount
            }
        }
        if !unknown.isZero {
            result.append(
                PortfolioContributionRowModel(
                    kind: .previouslyOwned,
                    amount: unknown,
                    movementDetail: nil
                )
            )
        }
        return result
    }

    static func sorted(
        _ rows: [PortfolioContributionRowModel],
        order: PortfolioContributionOrder
    ) -> [PortfolioContributionRowModel] {
        let filtered: [PortfolioContributionRowModel]
        switch order {
        case .impact: filtered = rows
        case .gainers: filtered = rows.filter { $0.amount.tenThousandths > 0 }
        case .losers: filtered = rows.filter { $0.amount.tenThousandths < 0 }
        }
        return filtered.sorted { lhs, rhs in
            comesBefore(lhs, rhs, order: order)
        }
    }

    /// Selects the leading rows without sorting the entire contribution list.
    /// The preview only renders three rows, while the full contributor sheet
    /// still uses `sorted` when it needs the complete order.
    static func top(
        _ rows: [PortfolioContributionRowModel],
        order: PortfolioContributionOrder,
        limit: Int
    ) -> [PortfolioContributionRowModel] {
        guard limit > 0 else { return [] }
        let filtered: [PortfolioContributionRowModel]
        switch order {
        case .impact: filtered = rows
        case .gainers: filtered = rows.filter { $0.amount.tenThousandths > 0 }
        case .losers: filtered = rows.filter { $0.amount.tenThousandths < 0 }
        }

        var selected: [PortfolioContributionRowModel] = []
        selected.reserveCapacity(min(limit, filtered.count))
        for row in filtered {
            let insertionIndex = selected.firstIndex {
                comesBefore(row, $0, order: order)
            }
            if let insertionIndex {
                selected.insert(row, at: insertionIndex)
            } else {
                selected.append(row)
            }
            if selected.count > limit { selected.removeLast() }
        }
        return selected
    }

    private static func comesBefore(
        _ lhs: PortfolioContributionRowModel,
        _ rhs: PortfolioContributionRowModel,
        order: PortfolioContributionOrder
    ) -> Bool {
        switch order {
        case .impact:
            if lhs.amount.magnitude != rhs.amount.magnitude { return lhs.amount.magnitude > rhs.amount.magnitude }
            if lhs.amount != rhs.amount { return lhs.amount > rhs.amount }
        case .gainers:
            if lhs.amount != rhs.amount { return lhs.amount > rhs.amount }
        case .losers:
            if lhs.amount != rhs.amount { return lhs.amount < rhs.amount }
        }
        return lhs.id < rhs.id
    }

    static func signed(_ amount: Money) -> String {
        PortfolioHistoryDisplay.signedCurrency(amount)
    }

    static func color(_ amount: Money) -> Color { PortfolioPalette.direction(amount) }

    static func movementBreakdownText(for row: PortfolioContributionRowModel) -> String? {
        guard row.holding != nil else { return nil }
        guard let detail = row.movementDetail,
              detail.totalImpact == row.amount,
              detail.hasConsistentQuantity,
              let quantity = detail.affectedQuantities.first,
              quantity > 0,
              !detail.cumulativeUnitMovement.isZero else {
            if row.movementDetail?.affectedQuantities.count ?? 0 > 1 {
                return "Quantity varied · per-card movement unavailable"
            }
            return nil
        }

        let unit = row.holding?.unitMovementSuffix ?? "per card"
        if quantity == 1 {
            return "\(signed(detail.cumulativeUnitMovement)) \(unit)"
        }
        let copyLabel = "copies"
        return "\(quantity) \(copyLabel) × \(signed(detail.cumulativeUnitMovement)) \(unit)"
    }

    static func shareOfCurrentHolding(_ row: PortfolioContributionRowModel) -> Double? {
        guard let value = row.holding?.holdingValue,
              value.isValid,
              !value.isZero,
              row.amount.isValid else { return nil }
        let share = row.amount.magnitude.doubleValue / value.doubleValue
        return share.isFinite ? share : nil
    }
}

private struct PortfolioContributorPreview: View {
    let contributions: [String: Money]
    let total: Money
    let holdings: [PortfolioHoldingSnapshot]
    let movementDetails: [String: PortfolioContributionDetail]
    let history: PortfolioHistoryStore
    let onRemoved: (RemovedCardSnapshot) -> Void

    private var previewRows: [PortfolioContributionRowModel] {
        let all = PortfolioContributionPresentation.rows(
            contributions: contributions,
            holdings: holdings,
            movementDetails: movementDetails
        )
        let displayed = PortfolioContributionPresentation.top(
            all,
            order: .impact,
            limit: 3
        )
        let residual = total - displayed.map(\.amount).sum()
        var previewRows = displayed
        if all.count > displayed.count {
            previewRows.append(
                PortfolioContributionRowModel(
                    kind: .otherHoldings,
                    amount: residual,
                    movementDetail: nil
                )
            )
        }
        return previewRows
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(previewRows.enumerated()), id: \.element.id) { index, row in
                previewRow(row)
                    .padding(.vertical, 8)

                if index < previewRows.count - 1 {
                    Color(uiColor: .quaternaryLabel)
                        .frame(maxWidth: .infinity)
                        .frame(height: 0.5)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func previewRow(_ row: PortfolioContributionRowModel) -> some View {
        if let key = row.collectionKey {
            NavigationLink {
                PortfolioOwnedCardDestination(
                    collectionKey: key,
                    holding: row.holding,
                    history: history,
                    onRemoved: onRemoved
                )
            } label: {
                PortfolioContributionRow(
                    row: row,
                    showsHoldingShare: false,
                    style: .mover
                )
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens this holding")
        } else {
            PortfolioContributionRow(
                row: row,
                showsHoldingShare: false,
                style: .mover
            )
        }
    }
}

struct PortfolioContributorsView: View {
    let fallbackContext: PortfolioContributorContext
    let holdings: [PortfolioHoldingSnapshot]
    @ObservedObject var history: PortfolioHistoryStore
    let onRemoved: (RemovedCardSnapshot) -> Void
    @State private var order: PortfolioContributionOrder = .impact

    private var displayContext: PortfolioContributorContext {
        PortfolioContributorContext.resolve(
            historyResult: history.result,
            fallback: fallbackContext
        )
    }

    var body: some View {
        let context = displayContext
        let rows = PortfolioContributionPresentation.sorted(
            PortfolioContributionPresentation.rows(
                contributions: context.contributions,
                holdings: holdings,
                movementDetails: context.movementDetails
            ),
            order: order
        )
        List {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.title)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text(PortfolioContributionPresentation.signed(context.total))
                            .font(.title2.bold().monospacedDigit())
                            .foregroundStyle(PortfolioContributionPresentation.color(context.total))
                            .contentTransition(.numericText())
                    }
                    Spacer(minLength: 8)
                    PortfolioInfoButton(label: "About market movers") {
                        Text(portfolioMoversExplanation)
                            .font(.body)
                            .frame(maxWidth: 280, alignment: .leading)
                            .padding()
                    }
                }
                .padding(.vertical, 4)

                PortfolioPeriodControl(
                    displayedRange: history.displayedRange,
                    activeChange: context.total,
                    accessibilityHint: "Choose the period used for portfolio contributors."
                ) { range in
                    history.range = range
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
            }

            Section {
                Picker("Contributor order", selection: $order) {
                    ForEach(PortfolioContributionOrder.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }

            if rows.isEmpty {
                Section {
                    Text(context.hasEligibleMarketMovement
                         ? "Market updates offset to no net contributor impact."
                         : "No market movement during this period")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section(order.rawValue) {
                    ForEach(rows) { row in
                        if let key = row.collectionKey {
                            NavigationLink {
                                PortfolioOwnedCardDestination(
                                    collectionKey: key,
                                    holding: row.holding,
                                    history: history,
                                    onRemoved: onRemoved
                                )
                            } label: {
                                PortfolioContributionRow(
                                    row: row,
                                    showsHoldingShare: true
                                )
                            }
                        } else {
                            PortfolioContributionRow(
                                row: row,
                                showsHoldingShare: true
                            )
                        }
                    }
                }
            }

            if let coverage = context.coverageDescription {
                Section {
                    Text(coverage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Contributors")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PortfolioContributionRow: View {
    enum Style: Equatable {
        case standard
        case mover

        var artworkWidth: CGFloat { self == .mover ? 38 : 34 }
        var artworkHeight: CGFloat { self == .mover ? 52 : 46 }
        var artworkCornerRadius: CGFloat { 5 }
        var horizontalSpacing: CGFloat { self == .mover ? 12 : 10 }
        var minHeight: CGFloat { self == .mover ? 56 : 44 }
        var titleFont: Font? {
            self == .mover
                ? .system(size: 16, weight: .regular)
                : nil
        }
        /// Monospaced *digits*, not a monospaced face: the subtitle carries
        /// set names and finishes as often as it carries figures.
        var subtitleFont: Font {
            self == .mover
                ? .system(size: 12, weight: .regular).monospacedDigit()
                : .caption
        }
        var placeholderFont: Font? {
            self == .mover
                ? .system(size: 20, weight: .regular)
                : nil
        }
        var titleLineLimit: Int? { self == .mover ? 1 : nil }
    }

    let row: PortfolioContributionRowModel
    let showsHoldingShare: Bool
    let style: Style

    init(
        row: PortfolioContributionRowModel,
        showsHoldingShare: Bool,
        style: Style = .standard
    ) {
        self.row = row
        self.showsHoldingShare = showsHoldingShare
        self.style = style
    }

    var body: some View {
        HStack(spacing: style.horizontalSpacing) {
            if let holding = row.holding {
                PortfolioArtwork(
                    holding: holding,
                    width: style.artworkWidth,
                    height: style.artworkHeight,
                    cornerRadius: style.artworkCornerRadius
                )
            } else {
                Image(systemName: "clock.arrow.circlepath")
                    .font(style.placeholderFont)
                    .foregroundStyle(.secondary)
                    .frame(width: style.artworkWidth, height: style.artworkHeight)
            }
            VStack(alignment: .leading, spacing: style == .mover ? 1 : 2) {
                Text(row.title)
                    .font(style.titleFont)
                    .foregroundStyle(.primary)
                    .lineLimit(style.titleLineLimit)
                if let subtitle = PortfolioContributionPresentation.movementBreakdownText(for: row) ?? row.detail,
                   !subtitle.isEmpty {
                    Text(subtitle)
                        .font(style.subtitleFont)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                PortfolioAmountPill(amount: row.amount)
                if showsHoldingShare,
                   let share = PortfolioContributionPresentation.shareOfCurrentHolding(row) {
                    Text("\(share.formatted(.percent.precision(.fractionLength(1)))) of current value")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(minHeight: style.minHeight)
        .accessibilityElement(children: .combine)
    }
}

/// One Showcase tile's inputs. Equatable so a changed period movement is a
/// changed element, which is what makes the lazy rail redraw that tile.
/// Whether the Showcase rail leaves sealed products out. A personal
/// preference, set in Settings.
enum PortfolioShowcasePreference {
    static let cardsOnlyKey = "portfolio.showcaseCardsOnly"
}

private struct PortfolioShowcaseTileModel: Identifiable, Equatable {
    let holding: PortfolioHoldingSnapshot
    let unitMovement: Money?

    var id: PortfolioHoldingSnapshot.ID { holding.id }
}

private struct PortfolioBestCardTile: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let holding: PortfolioHoldingSnapshot
    /// Per-copy market movement for the active period, when known. Omitted
    /// (not zero-filled) when there's nothing to say — never fabricate a
    /// number the ledger hasn't actually produced.
    let unitMovement: Money?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PortfolioArtwork(holding: holding, width: 136, height: 190, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(holding.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let value = holding.holdingValue {
                        Text(value.formatted())
                            .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                    }
                    if holding.quantity > 1 {
                        Text("×\(holding.quantity)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                if let unitMovement, !unitMovement.isZero {
                    Text("\(PortfolioContributionPresentation.signed(unitMovement)) \(holding.unitMovementSuffix)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(PortfolioPalette.direction(unitMovement))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [
                holding.name,
                holding.holdingValue.map {
                    "\($0.formatted())\(holding.quantity > 1 ? " total" : "")"
                },
                holding.quantity > 1 ? "quantity \(holding.quantity)" : nil,
                unitMovement.flatMap {
                    $0.isZero ? nil : "\(PortfolioContributionPresentation.signed($0)) \(holding.unitMovementSuffix)"
                }
            ]
            .compactMap { $0 }
            .joined(separator: ", ")
        )
    }
}

private struct PortfolioAmountPill: View {
    let amount: Money
    var showsArrow: Bool = false

    private var arrowReplacesSign: Bool {
        showsArrow && !amount.isZero
    }

    private var visibleAmountText: String {
        arrowReplacesSign
            ? amount.magnitude.formatted()
            : PortfolioContributionPresentation.signed(amount)
    }

    private var spokenLabel: String {
        let amountLabel = visibleAmountText
        if arrowReplacesSign {
            let direction = amount < .zero ? "down" : "up"
            return "\(direction) \(amountLabel)"
        }
        return amountLabel
    }

    var body: some View {
        HStack(spacing: 3) {
            if arrowReplacesSign {
                Image(systemName: amount < .zero ? "arrow.down" : "arrow.up")
                    .font(.system(size: 15, weight: .semibold))
            }
            Text(visibleAmountText)
        }
        .font(.system(size: 14, weight: .semibold).monospacedDigit())
        .foregroundStyle(PortfolioPalette.direction(amount))
        // Asymmetric on purpose: the arrow's own side bearing already reads as
        // space, so the leading inset is tighter than the trailing one.
        .padding(.leading, arrowReplacesSign ? 7 : 9)
        .padding(.trailing, arrowReplacesSign ? 10 : 9)
        .padding(.vertical, 4)
        .background(PortfolioPalette.directionFill(amount), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
    }
}

private struct PortfolioArtwork: View {
    let holding: PortfolioHoldingSnapshot
    var width: CGFloat = 34
    var height: CGFloat = 46
    var cornerRadius: CGFloat = 5

    private var artworkSource: CatalogCardArtworkSource {
        // A row thumbnail (34 x 46 pt) is already filled by the provider
        // thumbnail, so full-size artwork is only its fallback. The larger
        // hero keeps full size first.
        CatalogCardArtworkSource(
            portfolioHolding: holding,
            prefersFullSize: max(width, height) > 96
        )
    }

    var body: some View {
        Group {
            if let image = CollectionArtworkStore.image(
                filename: holding.userArtworkFilename,
                maximumPixelDimension: 512
            ) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                CatalogCachedImage(
                    url: artworkSource.primaryURL,
                    fallbacks: artworkSource.fallbacks,
                    placeholderSymbol: "rectangle.stack"
                )
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// A historical acquisition may outlive its ownership row. Use its retained,
/// exact catalog identity instead of requiring a current portfolio position.
/// Never guess a printing from its display name or a synthetic import key.
enum PortfolioCardCatalogRouting {
    static func lookup(for row: CollectionRow?) -> CatalogDetailLookup? {
        guard let row, row.itemKind == .rawCard,
              !UnverifiedReportKey.isUnverified(row.id),
              let providerID = row.catalogProviderID, !providerID.isEmpty,
              !providerID.hasPrefix("csv:") else { return nil }
        return CatalogDetailLookup(
            game: row.game, providerID: providerID, printRun: row.pokemonPrintRun,
            name: row.name, setCode: row.setCode
        )
    }
}

private struct PortfolioOwnedCardDestination: View {
    @EnvironmentObject private var priceSnapshot: PriceSnapshotStore
    @EnvironmentObject private var projectionStore: CollectionProjectionStore
    @Environment(\.sharedBrowseCatalog) private var sharedBrowseCatalog
    @Environment(\.cardGameRuntimes) private var runtimes
    @Query private var cards: [CollectedCard]
    let collectionKey: String
    let holding: PortfolioHoldingSnapshot?
    let historicalRow: CollectionRow?
    @ObservedObject var history: PortfolioHistoryStore
    let onRemoved: (RemovedCardSnapshot) -> Void

    init(
        collectionKey: String,
        holding: PortfolioHoldingSnapshot? = nil,
        historicalRow: CollectionRow? = nil,
        history: PortfolioHistoryStore,
        onRemoved: @escaping (RemovedCardSnapshot) -> Void
    ) {
        self.collectionKey = collectionKey
        self.holding = holding
        self.historicalRow = historicalRow
        self.history = history
        self.onRemoved = onRemoved
        self._cards = Query(
            filter: #Predicate<CollectedCard> { $0.collectionKey == collectionKey },
            sort: [SortDescriptor(\CollectedCard.dateAdded, order: .forward)]
        )
    }

    var body: some View {
        // Current ownership is authoritative when it exists. A historical
        // addition can still open Browse's unified detail after a sale or removal,
        // using the exact printing retained in its removal snapshot.
        let row = projectionStore.snapshot?.rowsByCollectionKey[collectionKey] ?? historicalRow
        if let row, let lookup = PortfolioCardCatalogRouting.lookup(for: row) {
            let catalog = sharedBrowseCatalog ?? runtimes?.makeBrowseCatalog() ?? BrowseCatalog()
            if catalog.gameRegistry.supports(row.game, .browse) {
                CollectionCatalogDestination(
                    lookup: lookup,
                    openingFinishID: CatalogOwnershipCardSnapshot.catalogFinishID(row.variantID, game: row.game),
                    catalog: catalog
                ) { copyDestination }
            } else {
                copyDestination
            }
        } else {
            copyDestination
        }
    }

    @ViewBuilder
    private var copyDestination: some View {
        if let card = cards.first {
            // Historical contributor rows do not always carry a live holding.
            // Use the same resolved instrument the collection projection used;
            // falling back directly to `card.priceKey` can disagree when a
            // legacy alias or observation-only invalidation is involved.
            let resolvedInstrumentKey = holding?.priceStorageKey
                ?? projectionStore.snapshot?.rowsByCollectionKey[collectionKey]?.priceStorageKey
            if let instrumentKey = resolvedInstrumentKey {
                let diagnostics = priceSnapshot.diagnosticsByCollectionKey[collectionKey]
                let price = priceSnapshot.display(for: instrumentKey) ?? .unknown
                CollectionCardDetailView(
                    card: card,
                    price: price,
                    history: history,
                    unpricedReason: price.amount == nil ? diagnostics?.unpricedReason : nil,
                    artworkReason: diagnostics?.artworkReason,
                    logicalQuantity: holding?.quantity ?? cards.reduce(0) { $0 + $1.quantity },
                    isLogicalConflict: cards.count > 1,
                    instrumentKey: instrumentKey,
                    onRemoved: onRemoved
                )
            } else {
                ProgressView("Loading price…")
            }
        } else if historicalRow != nil {
            ContentUnavailableView(
                "Card details unavailable",
                systemImage: "rectangle.stack.badge.questionmark",
                description: Text("This historical card is no longer owned, and its exact catalog details could not be loaded.")
            )
        } else {
            ContentUnavailableView(
                "Holding unavailable",
                systemImage: "rectangle.stack.badge.questionmark",
                description: Text("This holding is no longer in the current collection.")
            )
        }
    }
}

struct PortfolioDetailsView: View {
    @ObservedObject var portfolio: PortfolioEngine
    @ObservedObject var history: PortfolioHistoryStore
    let fallbackSummary: PortfolioSummary
    @ObservedObject var refresh: PriceRefreshController
    let snapshotHistoryResult: PortfolioHistoryResult?
    let onRemoved: (RemovedCardSnapshot) -> Void
    @ScaledMetric(relativeTo: .body) private var breakdownIndent: CGFloat = 16
#if DEBUG
    @State private var showsAdditionsDebugScreen = false
#endif

    private var summary: PortfolioSummary { portfolio.summary ?? fallbackSummary }
    private var historyResult: PortfolioHistoryResult? {
        snapshotHistoryResult?.updatedForSamePeriod(from: history.result) ?? history.activeResult
    }

    var body: some View {
        List {
            Section("Pricing coverage") {
                LabeledContent("Checked today", value: "\(summary.coverage.refreshed) of \(summary.coverage.total)")
                if summary.coverage.carriedForward > 0 {
                    Text("\(summary.coverage.carriedForward) prices are carried forward from an earlier check.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                refreshStatus
                PortfolioExcludedCopiesDisclosure(summary: summary)
                if portfolio.holdings.contains(where: { $0.collectionKey.hasPrefix("yu-gi-oh:") }) {
                    YuGiOhPricingNotice()
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if !summary.defects.isEmpty {
                Section("Data issues") {
                    ForEach(summary.defects) { defect in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(defect.reason.title).font(.subheadline.weight(.semibold))
                            Text(defect.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                        .textSelection(.enabled)
                    }
                }
            }

            Section("Portfolio") {
                if summary.isMigrationDay {
                    Text("Portfolio tracking started today. The first daily close forms at midnight.")
                } else if let started = PortfolioEpoch.startedAt() {
                    LabeledContent("Tracking since", value: started.formatted(date: .abbreviated, time: .omitted))
                }

                if let revisionNote = summary.revisionNote {
                    Text(revisionNote.capitalized)
                        .foregroundStyle(.secondary)
                }

                if !summary.isAuthoritative {
                    Text("History resumes after reconciliation.")
                        .foregroundStyle(PortfolioPalette.attention)
                }
            }

            if let historyResult {
                periodEvidence(historyResult)
            }
        }
        .navigationTitle("Pricing & Data")
        .navigationBarTitleDisplayMode(.inline)
#if DEBUG
        .navigationDestination(isPresented: $showsAdditionsDebugScreen) {
            if let result = historyResult {
                PortfolioAdditionsView(
                    snapshotResult: result, holdings: portfolio.holdings,
                    history: history, onRemoved: onRemoved
                )
            }
        }
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            showsAdditionsDebugScreen = arguments.contains("PortfolioAdditions") && arguments.contains("cards")
        }
#endif
    }

    @ViewBuilder
    private func periodEvidence(_ result: PortfolioHistoryResult) -> some View {
        Section("\(result.range.rawValue) details") {
            if let accounting = result.accounting {
                LabeledContent(PortfolioHistoryDisplay.startingValueLabel(for: result), value: accounting.anchorValue.formatted())
                LabeledContent("Current portfolio value", value: accounting.endValue.formatted())
                LabeledContent("Portfolio value change", value: signed(accounting.totalChange))
                if PortfolioHistoryDisplay.hasBreakdown(accounting) {
                    NavigationLink {
                        PortfolioAdditionsView(
                            snapshotResult: result, holdings: portfolio.holdings,
                            history: history, onRemoved: onRemoved
                        )
                    } label: {
                        LabeledContent(
                            "Cards added",
                            value: signed(accounting.added + accounting.newlyAddedValue)
                        )
                    }
                    .accessibilityHint("Shows the cards and values that make up this amount")
                    .padding(.leading, breakdownIndent)
                    LabeledContent("Cards removed", value: signed(-accounting.removed))
                        .padding(.leading, breakdownIndent)
                    LabeledContent("Market movement", value: signed(accounting.market))
                        .padding(.leading, breakdownIndent)
                    if !accounting.corrections.isZero {
                        LabeledContent("Corrections", value: signed(accounting.corrections))
                            .padding(.leading, breakdownIndent)
                    }
                    if !accounting.pricingAdjustments.isZero {
                        LabeledContent("Pricing adjustments", value: signed(accounting.pricingAdjustments))
                            .padding(.leading, breakdownIndent)
                    }
                    if !accounting.unexplained.isZero {
                        LabeledContent("Unexplained", value: signed(accounting.unexplained))
                            .foregroundStyle(PortfolioPalette.attention)
                            .padding(.leading, breakdownIndent)
                    }
                } else {
                    LabeledContent("Market movement", value: signed(accounting.market))
                }
            }

            coverageEvidence(result.coverage)

            if !result.revisions.isEmpty {
                DisclosureGroup("Reconciled days (\(result.revisions.count))") {
                    ForEach(result.revisions, id: \.date) { revision in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(revision.date.formatted(PortfolioCalendar.dayFormat(date: .abbreviated)))
                                .font(.subheadline.weight(.semibold))
                            Text("Original \(revision.original.closeValue.formatted()) · Latest \(revision.latest.closeValue.formatted())")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if let note = revision.latest.revisionNote {
                                Text(note).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func coverageEvidence(_ coverage: PortfolioHistoryCoverage) -> some View {
        if coverage.partialDays > 0 || coverage.unknownDays > 0 {
            Text([coverage.partialDays > 0 ? "\(coverage.partialDays) partial day\(coverage.partialDays == 1 ? "" : "s")" : nil,
                  coverage.unknownDays > 0 ? "\(coverage.unknownDays) unknown day\(coverage.unknownDays == 1 ? "" : "s")" : nil]
                .compactMap { $0 }
                .joined(separator: " · "))
                .foregroundStyle(.secondary)
        } else if coverage.completeDays > 0 {
            LabeledContent("Completed-day coverage", value: "\(coverage.completeDays) complete")
        }
        if let live = coverage.live, live.carriedForward > 0 {
            Text("Today: \(live.refreshed) checked · \(live.carriedForward) carried forward")
                .foregroundStyle(.secondary)
        }
    }

    private func signed(_ amount: Money) -> String {
        PortfolioHistoryDisplay.signedCurrency(amount)
    }

    @ViewBuilder
    private var refreshStatus: some View {
        switch refresh.fallbackStatus {
        case let .budgetReached(pending, resetAt):
            Text(
                portfolioFallbackMessage(
                    "JustTCG price checks reached their limit. \(pending) \(pending == 1 ? "check remains" : "checks remain"); resumes \(fallbackResumeTime(resetAt)).",
                    status: refresh.status
                )
            )
            .font(.subheadline)
            .foregroundStyle(PortfolioPalette.attention)
        case let .rateLimited(pending, retryAt):
            Text(
                portfolioFallbackMessage(
                    "JustTCG price checks are paused. \(pending) \(pending == 1 ? "check remains" : "checks remain"); retries \(fallbackResumeTime(retryAt)).",
                    status: refresh.status
                )
            )
            .font(.subheadline)
            .foregroundStyle(PortfolioPalette.attention)
        case .idle, .disabled, .unconfigured, .available, .running, .finished:
            switch refresh.status {
            case let .refreshing(completed, total):
                LabeledContent("Checking prices", value: "\(completed) of \(total)")
            case let .reconciling(completed, total):
                LabeledContent("Reconciling finishes", value: "\(completed) of \(total)")
            case let .finished(result):
                Text(portfolioPriceRefreshMessage(result))
                    .font(.subheadline)
                    .foregroundStyle(
                        result.wasCancelled
                            || result.targetBuildFailed
                            || result.providerUnreachable
                            || result.failed > 0
                            || result.persistenceFailed
                            || result.gradedTransportFailures > 0
                            || result.gradedIncompleteChecks > 0
                            || result.gradedUnresolvedIdentities > 0
                            || result.gradedLookupMisses > 0
                            || result.reconciledDuplicateRecords > 0
                            ? PortfolioPalette.attention
                            : .secondary
                    )
            case .recentlyChecked:
                Text("Prices were checked recently.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case .idle:
                EmptyView()
            }
        }
    }

    private func fallbackResumeTime(_ date: Date) -> String {
        Calendar.autoupdatingCurrent.isDate(date, inSameDayAs: .now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Uses replay values for the selected period, including prices learned while
/// this screen is open. Current market prices cannot explain acquisition value.
struct PortfolioAdditionsView: View {
    let snapshotResult: PortfolioHistoryResult
    let holdings: [PortfolioHoldingSnapshot]
    @ObservedObject var history: PortfolioHistoryStore
    let onRemoved: (RemovedCardSnapshot) -> Void
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var projectionStore: CollectionProjectionStore
    @State private var historicalRows: [String: CollectionRow] = [:]
    @State private var additionDates: [String: Date] = [:]
    @State private var historyLoadFailed = false
    @State private var sort: SortOrder = .newestFirst
    @State private var searchText = ""
    @ScaledMetric(relativeTo: .largeTitle) private var totalFontSize: CGFloat = 42
    @ScaledMetric(relativeTo: .title2) private var fractionFontSize: CGFloat = 27

    private var result: PortfolioHistoryResult {
        snapshotResult.updatedForSamePeriod(from: history.result)
    }

    private enum SortOrder: String, CaseIterable, Identifiable {
        case newestFirst, oldestFirst, priceHighToLow, priceLowToHigh

        var id: String { rawValue }

        var label: String {
            switch self {
            case .newestFirst: return "Newest scan to oldest"
            case .oldestFirst: return "Oldest scan to newest"
            case .priceHighToLow: return "Highest price per card to lowest"
            case .priceLowToHigh: return "Lowest price per card to highest"
            }
        }

        var shortLabel: String {
            switch self {
            case .newestFirst: return "Newest"
            case .oldestFirst: return "Oldest"
            case .priceHighToLow, .priceLowToHigh: return "Price"
            }
        }

        var directionSymbol: String {
            switch self {
            case .newestFirst, .priceHighToLow: return "arrow.down"
            case .oldestFirst, .priceLowToHigh: return "arrow.up"
            }
        }
    }

    private struct AddedCard: Identifiable {
        let row: CollectionRow
        let value: Money
        let addedQuantity: Int
        let addedAt: Date?

        var id: String { row.id }
        var unitAmount: Double? {
            PortfolioAdditionDisplay(total: value, quantity: addedQuantity).unitAmount
        }
    }

    private var total: Money {
        guard let accounting = result.accounting else { return .zero }
        return accounting.added + accounting.newlyAddedValue
    }

    private var unitemizedValue: Money {
        total - result.additions.values.reduce(.zero, +)
    }

    private var columns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), alignment: .top)]
        }
        return [GridItem(.adaptive(minimum: 165), spacing: 16, alignment: .top)]
    }

    private var cards: [AddedCard] {
        let liveRows = projectionStore.snapshot?.rowsByCollectionKey ?? [:]
        let holdingsByKey = Dictionary(holdings.map { ($0.collectionKey, $0) }, uniquingKeysWith: { first, _ in first })
        return result.additions.map { key, value in
            let holding = holdingsByKey[key]
            var row = liveRows[key] ?? historicalRows[key] ?? fallbackRow(key: key, holding: holding)
            if liveRows[key] == nil {
                row.lowImageURL = row.lowImageURL ?? holding?.artworkFallbackURL
                row.highImageURL = row.highImageURL ?? holding?.artworkURL
                row.userArtworkFilename = row.userArtworkFilename ?? holding?.userArtworkFilename
            }
            return AddedCard(
                row: row,
                value: value,
                addedQuantity: result.addedQuantities[key] ?? 0,
                addedAt: additionDates[key] ?? (row.dateAdded == .distantPast ? nil : row.dateAdded)
            )
        }.sorted { lhs, rhs in
            switch sort {
            case .newestFirst, .oldestFirst:
                switch (lhs.addedAt, rhs.addedAt) {
                case let (left?, right?) where left != right:
                    return sort == .newestFirst ? left > right : left < right
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            case .priceHighToLow, .priceLowToHigh:
                switch (lhs.unitAmount, rhs.unitAmount) {
                case let (left?, right?) where left != right:
                    return sort == .priceHighToLow ? left > right : left < right
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
            }
            let names = lhs.row.name.localizedStandardCompare(rhs.row.name)
            return names == .orderedSame ? lhs.id < rhs.id : names == .orderedAscending
        }
    }

    var body: some View {
        let periodCards = self.cards
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let cards = periodCards.filter { card in
            let searchableText = [
                card.row.name, card.row.setName, card.row.setCode,
                card.row.cardNumber, card.row.variantLabel ?? ""
            ].joined(separator: " ")
            return terms.allSatisfy { searchableText.localizedStandardContains($0) }
        }
        let totalParts = total.heroParts()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(totalParts.whole)
                            .font(.system(size: totalFontSize, weight: .bold, design: .rounded))
                            .foregroundStyle(PortfolioPalette.value)
                        if !totalParts.fraction.isEmpty {
                            Text(totalParts.fraction)
                                .font(.system(size: fractionFontSize, weight: .bold, design: .rounded))
                                .foregroundStyle(.secondary.opacity(0.75))
                        }
                    }
                    .monospacedDigit()
                    .tracking(-0.84)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Cards added value, \(total.formatted())")

                    Text("\(result.range.rawValue) added value")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Card prices are per copy, averaged across additions this period. Each subtitle shows the added quantity and total value, including first prices learned later. Market movement is excluded.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 2)

                HStack {
                    Text(query.isEmpty
                         ? "\(cards.count) \(cards.count == 1 ? "card" : "cards")"
                         : "\(cards.count) of \(periodCards.count) cards")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    sortMenu
                }

                if !query.isEmpty && cards.isEmpty {
                    ContentUnavailableView(
                        "No Matching Cards",
                        systemImage: "magnifyingglass",
                        description: Text("No cards in this period match your search.")
                    )
                } else if cards.isEmpty && unitemizedValue.isZero {
                    ContentUnavailableView(
                        "No Cards Added",
                        systemImage: "rectangle.stack",
                        description: Text("No cards contributed added value during this period.")
                    )
                } else {
                    LazyVGrid(columns: columns, spacing: 28) {
                        ForEach(cards) { card in
                            NavigationLink {
                                PortfolioOwnedCardDestination(
                                    collectionKey: card.id,
                                    historicalRow: card.row,
                                    history: history,
                                    onRemoved: onRemoved
                                )
                            } label: {
                                CollectionCardTile(
                                    row: card.row,
                                    unpricedReason: nil,
                                    artworkReason: nil,
                                    addedValue: card.value,
                                    addedQuantity: card.addedQuantity
                                )
                                .contentShape(.rect)
                            }
                            .buttonStyle(CollectionTileButtonStyle())
                            .contentShape(.rect)
                            .accessibilityHint("Opens card details")
                        }
                    }
                    .padding(.top, 2)
                }

                if !unitemizedValue.isZero {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Unitemized value", value: PortfolioHistoryDisplay.signedCurrency(unitemizedValue))
                        Text("The recorded total includes value whose card details are unavailable in this device’s replay history.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 12)
                }
                if historyLoadFailed {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Some historical card details couldn’t be loaded.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("Retry") { loadHistoricalRows() }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .contentWidthLimit(.wide)
        }
        .navigationTitle("Cards Added")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search cards in this period"
        )
        .scrollDismissesKeyboard(.interactively)
        .task(id: result) { loadHistoricalRows() }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(SortOrder.allCases) { option in
                Button {
                    sort = option
                } label: {
                    if sort == option {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 18, weight: .medium))
                Text(sort.shortLabel)
                    .font(.subheadline.weight(.semibold))
                Image(systemName: sort.directionSymbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .tint(.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sort cards added: \(sort.label)")
    }

    private func fallbackRow(key: String, holding: PortfolioHoldingSnapshot?) -> CollectionRow {
        CollectionRow(
            id: key,
            game: holding?.artworkGame ?? .pokemon,
            name: holding?.name ?? "Card details unavailable",
            setCode: holding?.artworkSetCode ?? "",
            setName: holding?.detail ?? "",
            setReleaseOrder: 0,
            cardNumber: holding?.artworkCollectorNumber ?? "",
            variantID: nil,
            variantLabel: nil,
            quantity: 1,
            dateAdded: .distantPast,
            price: .unknown,
            lowImageURL: holding?.artworkFallbackURL,
            highImageURL: holding?.artworkURL,
            userArtworkFilename: holding?.userArtworkFilename,
            catalogProviderID: holding?.artworkProviderID
        )
    }

    private func loadHistoricalRows() {
        let keys = Array(result.additions.keys)
        let asOf = result.points.last?.instant ?? .now
        do {
            let activities = try modelContext.fetch(FetchDescriptor<CollectionActivity>(
                predicate: #Predicate { keys.contains($0.collectionKey) },
                sortBy: [SortDescriptor(\CollectionActivity.occurredAt, order: .reverse)]
            ))
            var snapshots: [String: RemovedCardSnapshot] = [:]
            var dates: [String: Date] = [:]
            for activity in activities {
                if dates[activity.collectionKey] == nil,
                   activity.kind.hasQuantityClaim, activity.signedQuantity > 0, activity.occurredAt <= asOf {
                    dates[activity.collectionKey] = activity.occurredAt
                }
                if snapshots[activity.collectionKey] == nil,
                   let data = activity.removalSnapshotData,
                   let snapshot = try? JSONDecoder().decode(RemovedCardSnapshot.self, from: data),
                   snapshot.collectionKey == activity.collectionKey {
                    snapshots[activity.collectionKey] = snapshot
                }
            }
            var rows: [String: CollectionRow] = [:]
            for activity in activities where rows[activity.collectionKey] == nil {
                let snapshot = snapshots[activity.collectionKey]
                let grade = [snapshot?.gradingCompanyRaw?.uppercased(), snapshot?.gradeRaw]
                    .compactMap { $0 }.joined(separator: " ")
                rows[activity.collectionKey] = CollectionRow(
                    id: activity.collectionKey,
                    game: activity.game,
                    name: activity.name,
                    setCode: activity.setCode,
                    setName: activity.setName,
                    setReleaseOrder: snapshot?.setReleaseOrder ?? 0,
                    cardNumber: activity.cardNumber,
                    variantID: activity.variantID,
                    variantLabel: activity.variantLabel,
                    quantity: 1,
                    dateAdded: dates[activity.collectionKey] ?? snapshot?.dateAdded ?? .distantPast,
                    price: .unknown,
                    magicTreatmentIDsRaw: activity.magicTreatmentIDsRaw,
                    magicTreatmentQualifiers: activity.magicTreatmentQualifiers,
                    itemKind: activity.itemKind,
                    itemKindLabel: activity.itemKind == .rawCard ? activity.variantLabel
                        : (grade.isEmpty ? activity.itemKind.label : grade),
                    lowImageURL: snapshot?.thumbnailURL.flatMap { URL(string: $0) },
                    highImageURL: snapshot?.imageURL.flatMap { URL(string: $0) },
                    userArtworkFilename: snapshot?.userArtworkFilename,
                    catalogProviderID: snapshot.map { $0.catalogProviderID ?? $0.providerID },
                    pokemonPrintRun: snapshot?.pokemonPrintRunRaw.flatMap(PokemonPrintRun.init(rawValue:))
                        ?? activity.pokemonPrintRun,
                    variantResolution: snapshot?.variantResolution
                )
            }
            historicalRows = rows
            additionDates = dates
            historyLoadFailed = false
        } catch {
            historyLoadFailed = true
        }
    }
}


/// The toolbar's refresh button, isolated so the four-times-a-second progress
/// publisher invalidates one control rather than the whole Portfolio tree.
/// Styled by the toolbar like its neighbours; a spinner stands in while a
/// refresh runs.
private struct PortfolioRefreshButton: View {
    @ObservedObject var refresh: PriceRefreshController
    let onRefresh: @MainActor () async -> Void

    private var isRefreshing: Bool {
        if case .refreshing = refresh.status { return true }
        if case .reconciling = refresh.status { return true }
        return false
    }

    var body: some View {
        Button {
            Task { await onRefresh() }
        } label: {
            if isRefreshing {
                ProgressView()
            } else {
                Label("Refresh Prices", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
        }
        .disabled(isRefreshing)
        .accessibilityLabel(isRefreshing ? "Refreshing prices" : "Refresh prices")
        .accessibilityHint("Checks the latest market prices for your collection")
    }
}

extension EnvironmentValues {
    @Entry var sharedPortfolioEngine: PortfolioEngine? = nil
}

enum PortfolioAttentionState {
    static func needsAttentionFromPortfolio(
        summary: PortfolioSummary?,
        integrityDefects: [LedgerIntegrityDefect],
        historyResult: PortfolioHistoryResult?
    ) -> Bool {
        guard let summary else {
            return !integrityDefects.isEmpty
        }
        if summary.isProvisional { return false }
        if !summary.isAuthoritative || !summary.defects.isEmpty { return true }
        return !(historyResult?.accounting?.unexplained ?? .zero).isZero
    }

    @MainActor
    static func needsAttention(
        refresh: PriceRefreshController,
        needsAttentionFromPortfolio: Bool
    ) -> Bool {
        switch refresh.fallbackStatus {
        case .budgetReached, .rateLimited:
            return true
        case .idle, .disabled, .unconfigured, .available, .running, .finished:
            break
        }
        if needsAttentionFromPortfolio { return true }
        if case let .finished(result) = refresh.status {
            return result.wasCancelled
                || result.targetBuildFailed
                || result.providerUnreachable
                || result.failed > 0
                || result.persistenceFailed
                || result.gradedTransportFailures > 0
                || result.gradedIncompleteChecks > 0
                || result.gradedUnresolvedIdentities > 0
                || result.gradedLookupMisses > 0
                || result.reconciledDuplicateRecords > 0
        }
        return false
    }
}

/// The attention dot, isolated for the same reason as the button. The half of
/// the predicate that reads the portfolio arrives already decided, so this view
/// observes the refresh controller and nothing else.
struct PortfolioAttentionBadge: ViewModifier {
    @ObservedObject var refresh: PriceRefreshController
    let needsAttentionFromPortfolio: Bool
    /// The control's name; nil leaves the content's accessibility label untouched.
    let accessibilityLabel: String?

    private var needsAttention: Bool {
        PortfolioAttentionState.needsAttention(
            refresh: refresh,
            needsAttentionFromPortfolio: needsAttentionFromPortfolio
        )
    }

    func body(content: Content) -> some View {
        labeled(content)
            .overlay(alignment: .topTrailing) {
                if needsAttention {
                    Circle()
                        .fill(PortfolioPalette.attention)
                        .frame(width: 8, height: 8)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    Color(uiColor: .systemBackground),
                                    lineWidth: 1.5
                                )
                        )
                        .accessibilityHidden(true)
                }
            }
    }

    @ViewBuilder
    private func labeled(_ content: Content) -> some View {
        if let accessibilityLabel {
            content.accessibilityLabel(
                needsAttention
                    ? "\(accessibilityLabel), pricing and data need attention"
                    : accessibilityLabel
            )
        } else if needsAttention {
            content.accessibilityValue("Needs attention")
        } else {
            content
        }
    }
}

/// One statement of what a running refresh looks like, shared by Portfolio and
/// Collection so the screen a refresh is started from and the screen reporting
/// it cannot describe the same pass differently.
///
/// Internal rather than private: this is the only view outside Portfolio that
/// is allowed to observe the refresh controller.
struct PriceRefreshActivityRow: View {
    @ObservedObject var refresh: PriceRefreshController
    /// Portfolio has a second, longer-running phase to report. Collection has
    /// nothing to say there, so it says nothing.
    var isRecomputing: Bool = false

    var body: some View {
        switch refresh.status {
        case let .refreshing(completed, total):
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(total > 0 ? "Checking \(completed) of \(total)" : "Checking prices…")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityLabel(total > 0 ? "Checking prices \(completed) of \(total)" : "Checking prices")
        case let .reconciling(completed, total):
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Reconciling finishes \(completed) of \(total)")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Reconciling card finishes \(completed) of \(total)")
        case .idle, .recentlyChecked, .finished:
            if isRecomputing {
                Label("Recalculating portfolio value", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Recalculating portfolio value")
            } else {
                EmptyView()
            }
        }
    }
}
