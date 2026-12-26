import PhotosUI
import Charts
import CoreImage
import ImageIO
import Observation
import SwiftData
import SwiftUI
import UIKit

/// A quantity read or saved by this detail belongs to the exact ownership
/// inputs it observed. A newer projection immediately makes that cache stale.
struct CollectionDetailQuantityState {
    struct Input: Hashable {
        let collectionKey: String
        let physicalQuantity: Int
        let logicalQuantity: Int?
        let isLogicalConflict: Bool
        let treatments: [String]

        var displayedQuantity: Int {
            // A sibling-context save can merge the physical rows before the
            // collection projection publishes its new total.
            isLogicalConflict ? max(logicalQuantity ?? physicalQuantity, physicalQuantity) : physicalQuantity
        }
    }

    private var input: Input?
    private var quantity: Int?
    private(set) var revision: UInt = 0

    func savedQuantity(for input: Input) -> Int? {
        self.input == input ? quantity : nil
    }

    func displayedQuantity(for input: Input) -> Int {
        savedQuantity(for: input) ?? input.displayedQuantity
    }

    /// An absolute target belongs to the count visible when the user acted,
    /// including when the first authoritative read has not completed yet.
    func expectedQuantity(for input: Input) -> Int {
        displayedQuantity(for: input)
    }

    func validatedQuantity(for input: Input, observed: Int) throws -> Int? {
        guard let saved = savedQuantity(for: input) else { return nil }
        guard observed == saved else { throw CollectionStoreError.staleQuantity }
        return saved
    }

    @discardableResult
    mutating func update(
        _ quantity: Int?,
        for input: Input,
        expectedRevision: UInt? = nil
    ) -> Bool {
        if let expectedRevision, revision != expectedRevision { return false }
        self.input = input
        self.quantity = quantity
        revision &+= 1
        return true
    }
}

private struct CardDetailFact: Identifiable {
    let id: Int
    let label: String
    let value: String
}

private struct MarketHistoryLoadID: Hashable {
    let request: CardMarketHistoryRequest
    let retry: Int
}

private struct GradedFinishLoadID: Hashable {
    let summary: CatalogCardSummary?
    let retry: Int
}

enum CardDetailMovementDirection: Equatable {
    case positive
    case negative
    case flat
}

struct CollectionCardDetailView: View {
    @Bindable var card: CollectedCard
    let price: PriceDisplay
    @ObservedObject var history: PortfolioHistoryStore
    let unpricedReason: PricingDiagnosticReason?
    let artworkReason: ArtworkDiagnosticReason?
    var logicalQuantity: Int? = nil
    var isLogicalConflict = false
    var instrumentKey: String? = nil
    var personalOnly = false
    let onRemoved: (RemovedCardSnapshot) -> Void

    var body: some View {
        CollectionDetailArtworkSource(collectionKey: card.collectionKey, legacyFilename: card.userArtworkFilename) { filename in
            CollectionCardDetailContent(card: card, price: price, history: history,
                unpricedReason: unpricedReason, artworkReason: artworkReason,
                logicalQuantity: logicalQuantity, isLogicalConflict: isLogicalConflict,
                instrumentKey: instrumentKey, localArtworkFilename: filename, personalOnly: personalOnly,
                onRemoved: onRemoved)
        }
    }

    static func gradedAcquisitionDescriptor(for key: String) -> FetchDescriptor<CollectionActivity> {
        CollectionCardDetailContent.gradedAcquisitionDescriptor(for: key)
    }

    static func rawAcquisitionDescriptor(for key: String) -> FetchDescriptor<CollectionActivity> {
        CollectionCardDetailContent.gradedAcquisitionDescriptor(for: key, itemKind: .rawCard)
    }

    static func ungradedReferenceDescriptor(for card: CollectedCard) -> FetchDescriptor<PriceRecord> {
        CollectionCardDetailContent.ungradedReferenceDescriptor(for: card)
    }

    static func gradedVariantEvidence(for card: CollectedCard) -> VariantEvidence {
        CollectionCardDetailContent.gradedVariantEvidence(for: card)
    }

    static func gradedVariantOptions(for card: CollectedCard) -> [PhysicalVariant] {
        CollectionCardDetailContent.gradedVariantOptions(for: card)
    }

    static func gradedVariantCorrectionOptions(for card: CollectedCard, catalogCard: IdentifiedCard? = nil) -> [PhysicalVariant] {
        CollectionCardDetailContent.gradedVariantCorrectionOptions(for: card, catalogCard: catalogCard)
    }
}

/// The query is recreated from the live key, including a rekey of an already
/// presented card. Its one observed result feeds every detail artwork consumer.
struct CollectionDetailArtworkSource<Content: View>: View {
    @Query private var overrides: [LocalArtworkOverride]
    let legacyFilename: String?
    let content: (String?) -> Content

    init(collectionKey: String, legacyFilename: String?, @ViewBuilder content: @escaping (String?) -> Content) {
        var descriptor = FetchDescriptor<LocalArtworkOverride>(
            predicate: #Predicate { $0.collectionKey == collectionKey },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        descriptor.fetchLimit = 1
        _overrides = Query(descriptor)
        self.legacyFilename = legacyFilename
        self.content = content
    }

    var body: some View {
        content(Self.effectiveFilename(override: overrides.first?.filename, legacy: legacyFilename))
    }

    static func effectiveFilename(override: String?, legacy: String?) -> String? {
        if let override { return override.isEmpty ? nil : override }
        return legacy?.isEmpty == false ? legacy : nil
    }
}

private struct CollectionCardDetailContent: View {
    @Environment(\.cardGameRuntimes) private var runtimes
    @Environment(\.sharedBrowseCatalog) private var sharedBrowseCatalog
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.cardFinishMotionSource) private var cardFinishMotion
    @Bindable var card: CollectedCard
    @Query private var collectionActivities: [CollectionActivity]
    @Query private var ungradedReferenceRecords: [PriceRecord]
    private let primaryPrice: PriceDisplay
    @ObservedObject var history: PortfolioHistoryStore
    let unpricedReason: PricingDiagnosticReason?
    let artworkReason: ArtworkDiagnosticReason?
    let onRemoved: (RemovedCardSnapshot) -> Void
    /// When a route was opened from a logical projection, this is the quantity
    /// users should see rather than the representative physical row's quantity.
    let logicalQuantity: Int?
    /// Duplicate synced rows cannot be edited safely through a single-row API.
    let isLogicalConflict: Bool
    private let priceHistoryInstrumentKey: String
    let localArtworkFilename: String?
    let personalOnly: Bool

    @State private var isConfirmingRemoval = false
    @State private var dispositionTarget: CollectionDispositionTarget?
    @State private var isChoosingArtwork = false
    @State private var selectedArtwork: PhotosPickerItem?
    @State private var errorMessage: String?
    @State private var artworkGeneration = 0
    @State private var pendingArtwork: ArtworkRequest?
    @State private var artworkAccent: ArtworkAccent?
    @State private var quantityState = CollectionDetailQuantityState()
    @State private var isOwnershipWritePending = false
    @State private var isPickingReportLink = false
    @State private var isChoosingReportFinish = false
    @State private var pendingReportLink: PendingReportLink?
    @State private var isSharing = false
    @State private var chartSelection = PriceHistorySelection()
    @State private var marketHistory: [JustTCGHistoryPoint] = []
    @State private var marketChartRange: PortfolioHistoryRange = .threeMonths
    @State private var marketPriceFallback: (request: CardMarketHistoryRequest, display: PriceDisplay)?
    @State private var marketHistoryError: String?
    @State private var marketHistoryRequiresKey = false
    @State private var isLoadingMarketHistory = true
    @State private var marketHistoryIdentity: [String]?
    @State private var marketHistoryRetry = 0
    @State private var gradedCatalogCard: IdentifiedCard?
    /// The catalog printing, fetched for a share when the saved copy has no
    /// rarity of its own.
    @State private var shareCatalogCard: IdentifiedCard?
    @State private var isLoadingGradedFinishes = false
    @State private var gradedFinishLoadFailed = false
    @State private var gradedFinishRetry = 0
    @State private var gradedFinishCorrectionMessage: String?
#if DEBUG
    @State private var isShowingPrintingDetailsRoute = false
#endif

    private struct ArtworkRequest: Identifiable {
        let id: Int
        let item: PhotosPickerItem
    }

    init(
        card: CollectedCard,
        price: PriceDisplay,
        history: PortfolioHistoryStore,
        unpricedReason: PricingDiagnosticReason?,
        artworkReason: ArtworkDiagnosticReason?,
        logicalQuantity: Int? = nil,
        isLogicalConflict: Bool = false,
        instrumentKey: String? = nil,
        localArtworkFilename: String?,
        personalOnly: Bool,
        onRemoved: @escaping (RemovedCardSnapshot) -> Void
    ) {
        let resolvedInstrumentKey = instrumentKey ?? card.priceKey
        self._card = Bindable(card)
        self._ungradedReferenceRecords = Query(Self.ungradedReferenceDescriptor(for: card))
        let resolvedCollectionKey = card.collectionKey
        if card.itemKind == .gradedCard {
            self._collectionActivities = Query(Self.gradedAcquisitionDescriptor(for: resolvedCollectionKey))
        } else if card.itemKind == .rawCard {
            self._collectionActivities = Query(Self.gradedAcquisitionDescriptor(
                for: resolvedCollectionKey, itemKind: .rawCard))
        } else {
            // Sealed products have no finish to correct.
            var descriptor = FetchDescriptor<CollectionActivity>(
                predicate: #Predicate<CollectionActivity> {
                    $0.itemKindRaw == "__graded_detail_query_disabled__"
                }
            )
            descriptor.fetchLimit = 1
            self._collectionActivities = Query(descriptor)
        }
        self.primaryPrice = price
        self.history = history
        self.unpricedReason = unpricedReason
        self.artworkReason = artworkReason
        self.logicalQuantity = logicalQuantity
        self.isLogicalConflict = isLogicalConflict
        self.priceHistoryInstrumentKey = resolvedInstrumentKey
        self.localArtworkFilename = localArtworkFilename
        self.personalOnly = personalOnly
        self.onRemoved = onRemoved
    }

    var body: some View {
        return ZStack {
            AppCardDetailBackdrop(accent: reduceTransparency ? nil : artworkAccent)
                .ignoresSafeArea()

            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        heroSection
                        cardIdentitySection
                        if personalOnly {
                            NavigationLink("Printing details") { printingDetailsDestination }
                                .frame(minHeight: 44)
                        } else {
                            if card.cardGame == .yuGiOh {
                                YuGiOhPricingNotice()
                                    .font(.footnote).foregroundStyle(.secondary).padding()
                            }
                            let historyModel = makePriceHistoryModel()
                            CardDetailValuationView(price: price, selection: chartSelection,
                                latestObservation: marketHistory.last,
                                model: historyModel, range: marketChartRange)
                                .id("card-price-valuation")
                            priceHistorySection(model: historyModel)
                            ownershipSection(model: historyModel)
                                .id("card-ownership")
                            detailsSection(model: historyModel)
                        }

                        if isLogicalConflict {
                            conflictNotice
                                .padding(.horizontal, 16)
                                .padding(.top, 20)
                        }
                    }
                    .padding(.bottom, 24)
                }
                .coordinateSpace(name: "CardDetailScroll")
#if DEBUG
                .task {
                    let arguments = ProcessInfo.processInfo.arguments
                    if let index = arguments.firstIndex(of: "-ui_debug_state"),
                       arguments.indices.contains(index + 1),
                       arguments[index + 1].hasPrefix("price-chart") || arguments[index + 1] == "ownership" {
                        try? await Task.sleep(for: .milliseconds(300))
                        scrollProxy.scrollTo(arguments[index + 1] == "ownership" ? "card-ownership" : "card-price-valuation", anchor: .top)
                    }
                }
#endif
            }
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: primaryPrice) { _, _ in marketPriceFallback = nil }
        .task(id: MarketHistoryLoadID(request: marketHistoryRequest, retry: marketHistoryRetry)) {
            guard !personalOnly else { return }
            await loadMarketHistory()
        }
        .task(id: GradedFinishLoadID(summary: gradedFinishSummary, retry: gradedFinishRetry)) {
            await loadGradedFinishes()
        }
        .task(id: runtimes?.runtime(for: card.cardGame)?.catalog?.generation) {
            guard !personalOnly, marketHistoryRequest.requiresCatalogMapping else { return }
            let source = runtimes?.runtime(for: card.cardGame)?.activationSource
            let events = await source?.activationSnapshots()
            // Subscribe before the authoritative reload, closing a missed-event
            // window between the first load and installing this observer.
            marketHistoryRetry += 1
            guard let events else { return }
            for await _ in events {
                guard !Task.isCancelled else { return }
                marketHistory = []
                marketPriceFallback = nil
                isLoadingMarketHistory = true
                marketHistoryRetry += 1
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // Let the artwork wash run under the bar instead of a hard black band.
        .toolbarBackground(artworkAccent == nil || reduceTransparency ? .visible : .hidden, for: .navigationBar)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        // Artwork actions belong in the navigation chrome so they never cover
        // printed card content in the full-bleed hero.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack {
                    if isOwnershipWritePending {
                        ProgressView().tint(.white).accessibilityLabel("Saving collection change")
                    }
                    shareButton
                    artworkMenu
                }
            }
        }
        // The detail destination is a focused surface. Leaving the collection
        // tab bar visible puts it over the identity block at the hero's resting
        // height, clipping the card name before the user can scroll.
        .toolbar(.hidden, for: .tabBar)
        // Keep the presentation host alive after the toolbar menu dismisses.
        .photosPicker(isPresented: $isChoosingArtwork, selection: $selectedArtwork, matching: .images)
        .sheet(isPresented: $isSharing) { shareSheet }
        .task(id: isSharing ? shareCatalogSummary : nil) { await loadShareCatalogCard() }
        .onChange(of: selectedArtwork) { _, item in
            guard let item else { return }
            artworkGeneration &+= 1
            pendingArtwork = ArtworkRequest(id: artworkGeneration, item: item)
        }
#if DEBUG
        // Capture-only hook for the deterministic details route. Normal
        // launches do not pass this argument, so the destination remains a
        // normal user-driven navigation row.
        .onAppear {
            if CommandLine.arguments.contains("-ui_card_details_route") {
                isShowingPrintingDetailsRoute = true
            }
            if let index = CommandLine.arguments.firstIndex(of: "-ui_debug_state"),
               CommandLine.arguments.indices.contains(index + 1),
               ["record-sale", "record-trade"].contains(CommandLine.arguments[index + 1]) {
                presentDisposition(kind: CommandLine.arguments[index + 1] == "record-trade" ? .traded : .sold)
            }
        }
        .navigationDestination(isPresented: $isShowingPrintingDetailsRoute) {
            printingDetailsDestination
        }
#endif
        .task(id: artworkSourceKey) {
            let localFilename = localArtworkFilename
            let remoteURL = card.highImageURL ?? card.lowImageURL
            artworkAccent = await ArtworkAccentStore.accent(
                localFilename: localFilename,
                remoteURL: remoteURL
            )
        }
        .task(id: card.catalogProviderID ?? card.providerID) {
            guard !personalOnly else { return }
            await loadMarketplaceLinkIfNeeded()
        }
        .task(id: quantityInput) {
            await refreshDisplayedQuantity(for: quantityInput)
        }
        .task(id: pendingArtwork?.id) {
            guard let request = pendingArtwork else { return }
            await saveSelectedArtwork(
                request.item,
                requestID: request.id,
                collectionKey: card.collectionKey
            )
            if pendingArtwork?.id == request.id {
                pendingArtwork = nil
            }
        }
        .onDisappear {
            // `.task` is cancelled automatically when this view disappears;
            // advancing the generation also makes a completion that is already
            // returning from PhotosUI unable to commit after dismissal.
            artworkGeneration &+= 1
            pendingArtwork = nil
        }
        .alert("Collection Change Couldn’t Be Saved", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "Please try again.")
        }
        .sheet(item: $dispositionTarget) { target in
            CollectionDispositionSheet(target: target) { snapshot, _ in
                let remaining = target.quantity - snapshot.quantity
                quantityState.update(remaining, for: quantityInput)
                if remaining == 0 {
                    onRemoved(snapshot)
                    dismiss()
                }
            }
        }
        .confirmationDialog(
            "Remove \(card.name)?",
            isPresented: $isConfirmingRemoval,
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                removeCard()
            }
            .disabled(isOwnershipWritePending)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(removalMessage)
        }
    }

    private var shareButton: some View {
        Button {
            isSharing = true
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.title3.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white)
        }
        .accessibilityLabel(card.itemKind == .sealedProduct ? "Share sealed product" : "Share card")
        .accessibilityHint(card.itemKind == .sealedProduct
            ? "Shares an image of this product, with or without its price."
            : "Shares an image of this card, with or without its finish and price.")
    }

    private var shareSheet: some View {
        CollectionShareSheet(options: [
            CollectionShareOption(collectedCard: card, price: price, localArtworkFilename: localArtworkFilename,
                                  catalogCard: gradedCatalogCard ?? shareCatalogCard)
        ], itemKind: card.itemKind)
    }

    @ViewBuilder
    private var artworkMenu: some View {
        Menu {
            NavigationLink {
                CollectionCardHistoryView(
                    collectionKey: card.collectionKey,
                    cardName: card.name
                )
            } label: {
                Label("Collection History", systemImage: "clock.arrow.circlepath")
            }

            Divider()

            Button {
                isChoosingArtwork = true
            } label: {
                Label(
                    localArtworkFilename == nil ? "Choose Photo" : "Replace Photo",
                    systemImage: "photo.badge.plus"
                )
            }

            if localArtworkFilename != nil {
                Button("Use Catalog Artwork", role: .destructive) {
                    removeUserArtwork()
                }
            }

            if !personalOnly {
                Divider()
                Button("Remove from Collection", role: .destructive) {
                    isConfirmingRemoval = true
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.title3.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white)
        }
        .accessibilityLabel("Card actions")
        .accessibilityHint(personalOnly ? "Open collection history or manage artwork."
            : "Open collection history, manage artwork, or remove this card.")
        .disabled(isOwnershipWritePending)
    }

    /// The printed card's corner. Shared with `CardFinishOverlay` so the sheen
    /// is masked to exactly the shape the artwork is clipped to.
    fileprivate static let cardCornerRadius: CGFloat = 20

    private var heroSection: some View {
        let movementEnabled = !reduceMotion
        return ZStack {
            if let accent = artworkAccent, !reduceTransparency {
                RadialGradient(
                    colors: [
                        accent.color.opacity(0.38),
                        accent.color.opacity(0.10),
                        .clear
                    ],
                    center: .center,
                    startRadius: 12,
                    endRadius: 220
                )
                .frame(width: 370, height: 470)
                .blur(radius: 26)
                .allowsHitTesting(false)
            }

            artwork
                .frame(maxWidth: 315)
                .clipShape(
                    RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
                )
                .overlay {
                    // A printed card has an edge. Bleeding the artwork to the
                    // screen edge with square corners would read as wallpaper.
                    RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.55), radius: 24, x: 0, y: 14)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
            .scrollTransition(.interactive, axis: .vertical) { content, phase in
                content
                    .scaleEffect(!movementEnabled || phase.isIdentity ? 1 : 0.96)
                    .opacity(!movementEnabled || phase.isIdentity ? 1 : 0.94)
            }
            .visualEffect { content, proxy in
                let minY = proxy.frame(in: .named("CardDetailScroll")).minY
                let parallax = movementEnabled ? min(18, max(-18, minY * 0.045)) : 0
                return content.offset(y: parallax)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Artwork for \(card.name)")
    }

    private var cardIdentitySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            let loadedCredits = gradedCatalogCard?.illustrators ?? shareCatalogCard?.illustrators ?? []
            let credits = loadedCredits.isEmpty ? catalogSummary?.illustrators ?? [] : loadedCredits
            CardDetailIdentityHeader(name: card.name, setName: card.setName, designation: printingDesignation,
                rarity: card.rarity, setLinkID: "collection-set-link", accent: artworkAccent, illustrators: credits) {
                setDestination
            }

            if card.hasReport {
                UnverifiedReportStatus(card: card, isWritePending: isOwnershipWritePending,
                                       onUndoLink: undoReportLink,
                                       onLink: { isPickingReportLink = true },
                                       onKeepUnverified: keepReportUnverified)
                    .sheet(isPresented: $isPickingReportLink, onDismiss: presentPendingReportFinishChoice) {
                        reportLinkPicker
                    }
                    .confirmationDialog("Which finish is your card?", isPresented: $isChoosingReportFinish,
                                        titleVisibility: .visible, presenting: pendingReportLink) { pending in
                        ForEach(pending.options) { option in
                            Button(option.label) { confirmReportLink(pending.details, variant: option) }
                        }
                        Button("Cancel", role: .cancel) { pendingReportLink = nil }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 18)
        .padding(.horizontal, 16)
        .padding(.bottom, 22)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var identityStatusRow: some View {
        switch card.itemKind {
        case .sealedProduct:
            identityStatusLine(
                label: card.itemKindLabel,
                dotStyle: nil,
                tint: .secondary,
                rarity: nil
            )
        case .gradedCard:
            identityStatusLine(
                label: conditionLine ?? card.itemKindLabel,
                dotStyle: .flat(.finishGraded),
                tint: .finishGraded,
                rarity: nil
            )
        case .rawCard:
            if let label = detailFinishLabel,
               let status = rawFinishStatus {
                identityStatusLine(
                    label: label,
                    dotStyle: status.style,
                    tint: status.tint,
                    rarity: nil
                )
            }
        }
    }

    private func identityStatusLine(
        label: String,
        dotStyle: CollectionFinishDot.Style?,
        tint: Color,
        rarity: CardRarityToken?
    ) -> some View {
        HStack(spacing: 8) {
            if let dotStyle {
                CollectionFinishDot(style: dotStyle, size: 9)
            }

            Text(label)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)

            if let rarity {
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(rarity.label)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(rarity.tint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var rawFinishStatus: (style: CollectionFinishDot.Style, tint: Color)? {
        if !card.displayedMagicTreatmentEvidence.treatments.isEmpty {
            return (.treatment, .finishTreatment)
        }

        guard let variant = card.variant else { return nil }
        switch variant.id {
        case PhysicalVariant.reverse.id:
            return (.reverse, .finishReverse)
        case PhysicalVariant.foil.id,
             PhysicalVariant.holo.id,
             PhysicalVariant.etched.id:
            return (.foil, .finishFoil)
        case PhysicalVariant.normal.id,
             PhysicalVariant.nonfoil.id:
            return (.plain, .secondary)
        default:
            return (.flat(finishTint(for: variant)), finishTint(for: variant))
        }
    }

    private func finishTint(for variant: PhysicalVariant) -> Color {
        switch variant.id {
        case PhysicalVariant.reverse.id:
            return .finishReverse
        case PhysicalVariant.foil.id,
             PhysicalVariant.holo.id,
             PhysicalVariant.etched.id:
            return .finishFoil
        case PhysicalVariant.pokeBall.id,
             PhysicalVariant.masterBall.id,
             PhysicalVariant.firstEdition.id:
            return .orange
        case PhysicalVariant.normal.id,
             PhysicalVariant.nonfoil.id:
            return .secondary
        default:
            return .secondary
        }
    }

    private var printingDesignation: String {
        var parts: [String] = []

        let designation = [card.setCode, card.displayCardNumber]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if !designation.isEmpty {
            parts.append(designation)
        }

        if let printRun = card.pokemonPrintRun {
            parts.append(printRun.label)
        }
        return parts.joined(separator: " · ")
    }

    /// The most specific true description of this copy, once.
    ///
    /// A treatment whose finish is known subsumes that finish for this compact
    /// row; the details list still keeps both facts. An unclassified treatment
    /// has no such relationship, so it is shown beside the finish rather than
    /// guessed into one.
    private var conditionLine: String? {
        if let company = card.gradingCompany {
            // `CardGrade.display(company:)` already includes the company and
            // qualifier, so do not prepend or append either a second time.
            return card.cardGrade?.display(company: company)
                ?? [company.label, card.gradeRaw].compactMap { $0 }.joined(separator: " ")
        }

        if card.itemKind != .rawCard {
            return card.itemKindLabel
        }

        let treatments = card.displayedMagicTreatmentEvidence.treatments
        guard !treatments.isEmpty else {
            return card.variant?.label
        }

        let subsumesFinish = card.variant != nil && treatments.contains { treatment in
            guard treatment.requiredFinishes.count == 1 else { return false }
            return treatment.requiredFinishes.contains { $0.id == card.variant?.id }
        }
        let names = treatments.map(\.label)
        if subsumesFinish {
            return names.joined(separator: " · ")
        }
        return ([card.variant?.label].compactMap { $0 } + names)
            .joined(separator: " · ")
    }

    /// `conditionLine` is a compact status row for every item kind. Only its
    /// raw-card branch is a printed finish; a slab's condition is its grade and
    /// a sealed product has no finish to claim here.
    private var detailFinishLabel: String? {
        if card.itemKind == .rawCard {
            return conditionLine
        }
        return card.variant?.label
    }

    @ViewBuilder
    private var gradedVariantCorrectionBlock: some View {
        if let activity = latestGradedAcquisition {
            let options = gradedVariantCorrectionOptions
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Printed finish")
                            .font(.subheadline.weight(.semibold))
                        Text(card.variant?.label ?? "Not determined")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if !options.isEmpty {
                        Menu {
                            ForEach(options) { option in
                                Button(option.label) {
                                    correctGradedVariant(option, activity: activity)
                                }
                            }
                        } label: {
                            Label("Fix finish", systemImage: "pencil")
                                .font(.subheadline.weight(.semibold))
                        }
                        .accessibilityLabel("Fix graded card finish")
                        .disabled(isOwnershipWritePending)
                    }
                }
                if card.variant == nil {
                    Text("A printed finish is required to match a reliable graded price. Confirm it with Fix finish, then refresh prices.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !options.isEmpty {
                    Text(card.quantity > activity.remainingQuantity
                        ? "Applies to the \(activity.remainingQuantity == 1 ? "most recently added copy" : "\(activity.remainingQuantity) most recently added copies"). Other copies keep their finish."
                        : "The slab stays the same card; this only corrects its printed finish.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let gradedFinishCorrectionMessage {
                    Text(gradedFinishCorrectionMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if isLoadingGradedFinishes {
                    ProgressView("Loading finish choices…")
                        .font(.caption)
                } else if gradedFinishLoadFailed {
                    Button("Retry finish choices") { gradedFinishRetry += 1 }
                        .font(.subheadline)
                }
            }
            .padding(.vertical, 2)
        }
    }

    static func gradedAcquisitionDescriptor(for collectionKey: String,
                                            itemKind: CollectionItemKind = .gradedCard) -> FetchDescriptor<CollectionActivity> {
        let gradedKind = itemKind.rawValue
        let addedKind = CollectionActivityKind.added.rawValue
        let restoredKind = CollectionActivityKind.restored.rawValue
        var descriptor = FetchDescriptor<CollectionActivity>(
            predicate: #Predicate<CollectionActivity> {
                $0.collectionKey == collectionKey
                    && $0.itemKindRaw == gradedKind
                    && ($0.kindRaw == addedKind || $0.kindRaw == restoredKind)
                    && ($0.deltaQuantity > $0.resolvedQuantity
                        || -$0.deltaQuantity > $0.resolvedQuantity
                        || ($0.deltaQuantity == 0 && $0.kindRaw == addedKind
                            && $0.quantity > $0.resolvedQuantity))
            },
            sortBy: [SortDescriptor(\CollectionActivity.occurredAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        return descriptor
    }

    private var latestGradedAcquisition: CollectionActivity? {
        collectionActivities.first {
            $0.itemKind == .gradedCard
                && $0.kind.hasQuantityClaim
                && $0.remainingQuantity > 0
        }
    }

    /// The finish evidence for an already-owned slab. The catalog id is the
    /// only reliable source for set routing because graded rows persist their
    /// collection namespace in `providerID`.
    static func gradedVariantEvidence(for card: CollectedCard, catalogCard: IdentifiedCard? = nil) -> VariantEvidence {
        let printingID = card.underlyingPrintingID ?? card.providerID
        let exactCatalogCard = catalogCard.flatMap {
            $0.game == card.cardGame && $0.providerID == printingID ? $0 : nil
        }
        var evidence = exactCatalogCard?.variantEvidence ?? VariantEvidence(
            game: card.cardGame,
            setID: printingID.split(separator: "-", maxSplits: 1)
                .first.map(String.init) ?? printingID,
            cardNumber: card.cardNumber,
            catalogVariants: card.variant.map { [$0] } ?? []
        )
        if card.cardGame == .pokemon {
            if exactCatalogCard == nil { evidence = certifiedParallels(of: evidence) }
            evidence = evidence.excludingFirstEditionPseudoFinish()
        }
        return evidence
    }

    /// A certified card skips the finish rules, so a slab known only by its
    /// saved finish would lose the parallels those rules offered: a Prismatic
    /// Evolutions Reverse slab may really be a Poké Ball or Master Ball. Keep
    /// the ones the certificate confirms.
    private static func certifiedParallels(of evidence: VariantEvidence) -> VariantEvidence {
        guard let certified = PokemonFinishCoverage.variants(cardID: evidence.setID + "-" + evidence.cardNumber)
        else { return evidence }
        let ruled = PokemonVariantRules.apply(to: evidence, ignoringCertificate: true).variants
        let parallels = ruled.filter { certified.contains($0) && !evidence.catalogVariants.contains($0) }
        guard !parallels.isEmpty else { return evidence }
        return VariantEvidence(game: evidence.game, setID: evidence.setID, cardNumber: evidence.cardNumber,
            catalogVariants: evidence.catalogVariants + parallels)
    }

    static func gradedVariantOptions(for card: CollectedCard) -> [PhysicalVariant] {
        VariantResolver.options(for: gradedVariantEvidence(for: card))
    }

    static func gradedVariantCorrectionOptions(for card: CollectedCard, catalogCard: IdentifiedCard? = nil) -> [PhysicalVariant] {
        VariantResolver.options(for: gradedVariantEvidence(for: card, catalogCard: catalogCard))
            .filter { $0.id != card.variantID }
    }

    private var gradedVariantCorrectionOptions: [PhysicalVariant] {
        Self.gradedVariantCorrectionOptions(for: card, catalogCard: gradedCatalogCard)
    }

    private var gradedFinishSummary: CatalogCardSummary? {
        card.itemKind == .gradedCard ? catalogSummary : nil
    }

    /// Only needed when neither the saved copy nor an already loaded catalog
    /// card can name the rarity.
    private var shareCatalogSummary: CatalogCardSummary? {
        guard (card.rarity ?? "").trimmingCharacters(in: .whitespaces).isEmpty,
              gradedCatalogCard == nil else { return nil }
        return catalogSummary
    }

    private func loadShareCatalogCard() async {
        guard let summary = shareCatalogSummary, shareCatalogCard == nil else { return }
        let catalog = sharedBrowseCatalog ?? runtimes?.makeBrowseCatalog() ?? BrowseCatalog()
        // Best effort: the card still shares without a rarity.
        guard let details = try? await catalog.details(for: summary),
              !Task.isCancelled, summary == shareCatalogSummary else { return }
        shareCatalogCard = details.card
    }

    /// Pokémon and Magic printings can be addressed from a saved copy; the
    /// other games keep their rarity on the saved copy.
    private var catalogSummary: CatalogCardSummary? {
        guard card.itemKind != .sealedProduct, let printingID = card.underlyingPrintingID,
              card.cardGame == .pokemon || card.cardGame == .magic else { return nil }
        let setID = card.cardGame == .pokemon
            ? printingID.split(separator: "-", maxSplits: 1).first.map(String.init) ?? printingID
            : card.setCode.lowercased()
        return CatalogCardSummary(game: card.cardGame, providerID: printingID,
            setID: CatalogSetID(game: card.cardGame, providerID: setID, pokemonPrintRun: card.pokemonPrintRun),
            setName: card.setName, setCode: card.setCode, name: card.name,
            collectorNumber: card.cardNumber, thumbnailURL: nil, imageURL: nil,
            catalogGeneration: runtimes?.runtime(for: card.cardGame)?.browse?.generation)
    }

    private func loadGradedFinishes() async {
        gradedCatalogCard = nil
        isLoadingGradedFinishes = false
        gradedFinishLoadFailed = false
        guard let summary = gradedFinishSummary else { return }
        isLoadingGradedFinishes = true
        defer { if !Task.isCancelled { isLoadingGradedFinishes = false } }
        let catalog = sharedBrowseCatalog ?? runtimes?.makeBrowseCatalog() ?? BrowseCatalog()
        do {
            let details = try await catalog.details(for: summary)
            guard !Task.isCancelled, summary == gradedFinishSummary else { return }
            gradedCatalogCard = details.card
        } catch {
            guard !Task.isCancelled, summary == gradedFinishSummary else { return }
            gradedFinishLoadFailed = true
        }
    }

    private func correctGradedVariant(
        _ variant: PhysicalVariant,
        activity: CollectionActivity
    ) {
        guard !isOwnershipWritePending, variant != card.variant else { return }
        let collectionKey = card.collectionKey
        let treatments = card.magicTreatmentIDsRaw
        let activityID = activity.id
        let quantity = min(activity.remainingQuantity, card.quantity)
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        isOwnershipWritePending = true
        gradedFinishCorrectionMessage = nil
        Task { @MainActor in
            defer { isOwnershipWritePending = false }
            do {
                let writer = await CollectionDetailWriter.makeBackground(modelContainer: container)
                let mutation = try await CollectionExclusiveWrites.retryingIfRequired {
                    try await writer.correctFinish(collectionKey: collectionKey, treatments: treatments,
                        activityID: activityID, quantity: quantity, variant: variant, shouldContinue: shouldContinue)
                }
                guard generation.isCurrent(token) else { return }
                if let mutation {
                    gradedFinishCorrectionMessage = mutation.collectionKey != collectionKey
                        ? "Corrected \(quantity) \(quantity == 1 ? "copy" : "copies") to \(variant.label). Other copies kept their finish. Refresh Prices to check the graded market."
                        : "Printed finish confirmed as \(variant.label). Refresh Prices to check the graded market."
                }
            } catch is CancellationError {
            } catch {
                guard generation.isCurrent(token) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Everything the app knows about this particular copy, in the order a
    /// collector would ask for it. Facts folded into the glance rows remain
    /// available here without competing with the quick scan.
    private var cardFacts: [CardDetailFact] {
        var raw: [(String, String)] = []

        if !card.setName.isEmpty {
            raw.append(("Set", card.setName))
        }
        if !card.setCode.isEmpty {
            raw.append(("Set code", card.setCode))
        }
        if !card.displayCardNumber.isEmpty {
            raw.append(("Number", card.displayCardNumber))
        }
        if let rarity = card.rarity, !rarity.isEmpty {
            raw.append(("Rarity", rarity.capitalized))
        }
        if let finish = card.variant?.label {
            raw.append(("Finish", finish))
        }

        for treatment in card.displayedMagicTreatmentEvidence.treatments {
            raw.append(("Treatment", treatment.label))
        }
        if let printRun = card.pokemonPrintRun {
            raw.append(("Print run", printRun.label))
        }
        if card.itemKind != .rawCard {
            raw.append(("Type", card.itemKindLabel))
        }

        if let company = card.gradingCompany {
            raw.append(("Grader", company.label))
        }

        if let grade = card.cardGrade {
            var gradeParts = [grade.value].compactMap { $0 }
            if let label = grade.label,
               label.caseInsensitiveCompare(grade.value ?? "") != .orderedSame {
                gradeParts.append(label)
            }
            if !gradeParts.isEmpty {
                raw.append(("Grade", gradeParts.joined(separator: " ")))
            }
        } else if let gradeRaw = card.gradeRaw {
            raw.append(("Grade", gradeRaw))
        }

        if let qualifier = card.gradingQualifier {
            raw.append(("Qualifier", qualifier))
        }

        raw.append((
            "Added",
            card.dateAdded.formatted(date: .abbreviated, time: .omitted)
        ))

        return raw.enumerated().map { index, element in
            CardDetailFact(id: index, label: element.0, value: element.1)
        }
    }

    /// The catalog's uncertainty is useful context for a price, not a made-up
    /// attribute of the card. This mirrors `CardFinishOverlay.isCatalogConfirmed`:
    /// a missing resolution is also unconfirmed, which keeps old/imported rows
    /// from silently disagreeing with the finish overlay.
    private var identityConfidenceNote: String? {
        guard card.variant == nil
                || card.variantResolution == nil
                || card.variantResolution == .catalogSilent
                || card.variantResolution == .imported else { return nil }
        return "Finish unconfirmed. Its price may be for another finish."
    }


    /// What the whole position is worth, as distinct from one copy of it.
    private var holdingTotal: String? {
        guard let amount = price.amount, displayedQuantity > 0 else { return nil }
        return (amount * Double(displayedQuantity))
            .formatted(.currency(code: price.currencyCode).precision(.fractionLength(2)))
    }

    private var printingDetailsDestination: some View {
        CardPrintingDetailsView(
            cardName: card.name,
            facts: cardFacts,
            confidenceNote: identityConfidenceNote,
            setDestination: setDestination
        )
    }

    private var setDestination: some View {
        CollectionSetDestination(
            game: card.cardGame, setName: card.setName, setCode: card.setCode,
            printRun: card.pokemonPrintRun, isSealed: card.itemKind == .sealedProduct
        )
    }

    /// This copy as the same tile the catalog grid uses: its finish, how
    /// many, and a counter. The holder's own result is one quiet line under
    /// it, kept apart from the market change above.
    private func ownershipSection(model: PriceHistoryChartModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(detailFinishLabel ?? "Copies owned")
                        .font(.subheadline.weight(.semibold))
                    if isOwnershipWritePending {
                        ProgressView().controlSize(.mini).accessibilityLabel("Saving collection change")
                    } else if displayedQuantity > 1, let holdingTotal {
                        Text("\(holdingTotal) total")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                CatalogQuantityStepper(
                    quantity: displayedQuantity,
                    variantLabel: detailFinishLabel ?? card.name,
                    canIncrease: card.allowsQuantityAggregation
                        && displayedQuantity < CollectionQuantityLimits.maximum,
                    canDecrease: displayedQuantity > 0,
                    isUpdating: isOwnershipWritePending,
                    onIncrease: { updateQuantity(displayedQuantity + 1) },
                    onDecrease: { updateQuantity(displayedQuantity - 1) }
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(minHeight: 56)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            copyResultLine()
                .padding(.horizontal, 4)

            let movement = history.movementState(for: card.collectionKey)
            if case .recorded = movement {
                let start = history.range.requestedStart(now: .now, calendar: .current, earliest: nil)
                let ownedSince: Date? = (history.range == .all || card.dateAdded >= start) ? card.dateAdded : nil
                NavigationLink {
                    MovementDetailsView(
                        card: card,
                        price: price,
                        history: history,
                        quantity: displayedQuantity
                    )
                } label: {
                    CardDetailPortfolioImpactView(
                        state: movement,
                        range: history.range,
                        ownedSince: ownedSince,
                        showsDisclosure: true
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 28)
    }

    private func copyResultLine() -> some View {
        let added = card.dateAdded.formatted(.dateTime.month(.abbreviated).day())
        return Text("Added \(added)")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    /// Reference material and the one exit action, as a quiet list:
    /// in-app pages push, the marketplace says it leaves with a trailing arrow.
    private func detailsSection(model: PriceHistoryChartModel) -> some View {
        VStack(spacing: 12) {
            CardDetailListGroup {
                NavigationLink {
                    CardPriceDetailsView(
                        attribution: price.detailAttribution,
                        points: marketHistory,
                        currentPrice: model.currentPrice
                    )
                } label: {
                    CardDetailListRow(title: "Price details", systemImage: "chart.xyaxis.line")
                }
                .buttonStyle(.plain)
                CardDetailListDivider()
                NavigationLink {
                    printingDetailsDestination
                } label: {
                    CardDetailListRow(title: "Printing details", systemImage: "list.bullet.rectangle")
                }
                .buttonStyle(.plain)
                if let destination = TCGplayerLinkBuilder.destination(for: card) {
                    CardDetailListDivider()
                    TCGplayerMarketplaceLink(destination: destination.url, accessibilityTitle: destination.accessibilityLabel) {
                        CardDetailListRow(title: destination.title, systemImage: "cart", isExternal: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            CardDetailListGroup {
                Button { presentDisposition() } label: {
                    CardDetailListRow(title: "Record sale or trade", systemImage: "arrow.left.arrow.right",
                                      tint: Color.accentColor, showsDisclosure: false)
                }
                .buttonStyle(.plain)
                .disabled(isOwnershipWritePending || displayedQuantity <= 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
    }

    private func makePriceHistoryModel() -> PriceHistoryChartModel {
        let signpost = PerformanceSignpost.beginInterval("CardDetail.chartModel", id: PerformanceSignpost.makeID(),
                                                         "points=\(marketHistory.count)")
        let model = PriceHistoryChartModel.market(points: marketHistory, range: marketChartRange, currentPrice: price)
        PerformanceSignpost.endInterval("CardDetail.chartModel", signpost, "samples=\(model.samples.count)")
        return model
    }

    private var marketHistoryRequest: CardMarketHistoryRequest { .init(card: card) }

    private var price: PriceDisplay {
        guard PortfolioPriceEligibility.eligibleUnitPrice(amount: primaryPrice.amount,
                  currencyCode: primaryPrice.currencyCode) == nil,
              let fallback = marketPriceFallback, fallback.request == marketHistoryRequest,
              !fallback.display.isExpired() else { return primaryPrice }
        return fallback.display
    }

    @MainActor
    private func loadMarketHistory() async {
        let request = marketHistoryRequest
        let generation = CollectionStorageGeneration.shared
        let token = generation.currentToken()
        isLoadingMarketHistory = true
        marketHistoryError = nil
        let resolved = await request.resolvingMarketMapping(in: runtimes)
        guard !Task.isCancelled, request == marketHistoryRequest else { return }
        if marketHistoryIdentity != resolved.historyIdentity {
            marketHistory = []
            marketPriceFallback = nil
            chartSelection.clear()
            marketHistoryIdentity = resolved.historyIdentity
        }
        let cached = await CardMarketHistoryService.shared.cached(request, runtimes: runtimes)
        guard !Task.isCancelled, request == marketHistoryRequest else { return }
        guard await request.resolvingMarketMapping(in: runtimes) == resolved,
              !Task.isCancelled, request == marketHistoryRequest else { return }
        if !cached.isEmpty { marketHistory = cached }
        defer {
            if !Task.isCancelled, request == marketHistoryRequest {
                isLoadingMarketHistory = false
            }
        }
#if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-ui_debug_state"), arguments.indices.contains(index + 1) {
            let state = arguments[index + 1]
            if state.hasPrefix("price-chart") {
                marketHistoryRequiresKey = state == "price-chart-keyless"
                switch state {
                case "price-chart", "price-chart-refreshing", "price-chart-saved-error":
                    marketHistory = CardMarketHistoryFixture.points
                case "price-chart-portfolio":
                    // A flat provider series must not hide the owned price
                    // change already attributed by the portfolio replay.
                    history.range = .oneDay
                    let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: .now)!
                    marketHistory = [.init(p: price.amount ?? 342, t: yesterday.timeIntervalSince1970)]
                case "price-chart-range-empty":
                    marketHistory = [.init(p: 32, t: Date.now.addingTimeInterval(-400 * 86_400).timeIntervalSince1970)]
                default: marketHistory = []
                }
                marketHistoryError = state == "price-chart-error" || state == "price-chart-saved-error"
                    ? MarketHistoryChartContent.historyLoadFailure(for: CardMarketHistoryService.HistoryError.requestFailed) : nil
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                if state == "price-chart-portfolio" {
                    await history.waitForPendingComputation()
                    guard !Task.isCancelled else { return }
                }
                CardMarketHistoryFixture.markReady()
                if state == "price-chart-loading" || state == "price-chart-refreshing" {
                    try? await Task.sleep(for: .seconds(60))
                }
                return
            }
        }
#endif
        marketHistoryRequiresKey = !PriceVendorCredentials.hasKey
        guard !marketHistoryRequiresKey else { return }
        do {
            let market = try await CardMarketHistoryService.shared.market(for: request, runtimes: runtimes)
            try Task.checkCancellation()
            guard request == marketHistoryRequest else { return }
            guard await request.resolvingMarketMapping(in: runtimes) == resolved,
                  !Task.isCancelled, request == marketHistoryRequest else { return }
            marketHistory = market.points
            guard let quote = market.quote, let token, generation.isCurrent(token),
                  generation.activeSession()?.container === modelContext.container,
                  !isLogicalConflict,
                  PortfolioPriceEligibility.eligibleUnitPrice(amount: price.amount,
                    currencyCode: price.currencyCode) == nil else { return }
            let collectionKey = card.collectionKey
            let writer = await ScannerCollectionWriter.makeBackground(modelContainer: modelContext.container)
            guard !Task.isCancelled, request == marketHistoryRequest, collectionKey == card.collectionKey,
                  await request.resolvingMarketMapping(in: runtimes) == resolved else { return }
            let display = try? await CollectionExclusiveWrites.retryingIfRequired {
                try await writer.fillMissingMarketPrice(quote, request: resolved, collectionKey: collectionKey,
                    shouldContinue: generation.continuation(for: token))
            }
            guard !Task.isCancelled, generation.isCurrent(token), request == marketHistoryRequest,
                  collectionKey == card.collectionKey, let display, display.amount != nil else { return }
            marketPriceFallback = (request, display)
        } catch is CancellationError { return }
        catch CardMarketHistoryService.HistoryError.noListing { return }
        catch JustTCGTransport.TransportError.missingCredentials {
            guard !Task.isCancelled, request == marketHistoryRequest else { return }
            marketHistoryRequiresKey = true
        }
        catch {
            guard !Task.isCancelled, request == marketHistoryRequest else { return }
            marketHistoryError = MarketHistoryChartContent.historyLoadFailure(for: error)
        }
    }

    @ViewBuilder
    private func priceHistorySection(model: PriceHistoryChartModel) -> some View {
        let movement = history.movementState(for: card.collectionKey)
        VStack(spacing: 0) {
            MarketHistoryChartContent(model: model, hasHistory: !marketHistory.isEmpty,
                                      isLoading: isLoadingMarketHistory, error: marketHistoryError,
                                      direction: model.direction, range: $marketChartRange,
                                      selection: chartSelection, requiresAPIKey: marketHistoryRequiresKey,
                                      ownership: PriceHistoryOwnership(since: card.dateAdded,
                                                                       tint: movement.ownedTint,
                                                                       tintRange: history.range),
                                      retry: { marketHistoryRetry += 1 })
                .accessibilityIdentifier("price-history-\(priceHistoryInstrumentKey)")


            if price.refreshFailed {
                Label("Last refresh failed", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }

            if let unpricedReason, price.amount == nil {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Label(unpricedReason.title, systemImage: "exclamationmark.circle")
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 0)
                        UnpricedReasonWhyButton(
                            reason: unpricedReason,
                            coverageText: gradedMarketCoverageText
                        )
                    }
                    if unpricedReason.detailIsActionable {
                        Text(unpricedReason.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if unpricedReason == .gradedMarketPriceNull,
                       let lastKnown = price.lastKnownGradedAmount {
                        let age = price.lastKnownGradedAsOf.map {
                            " · as of \($0.formatted(date: .abbreviated, time: .omitted))"
                        } ?? ""
                        Text("Last known: \(lastKnown.formatted(.currency(code: "USD")))\(age) — not included in current value")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let rawReference = ungradedReferenceRecord,
                       let amount = rawReference.effectiveUnitMarketPriceUSD {
                        // Labelled as ungraded so it never reads as the slab's value.
                        Text("Ungraded: \(amount.formatted(.currency(code: rawReference.currencyCode)))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
        }
        .padding(.top, 28)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Price and market movement")
    }

    private var gradedMarketCoverageText: String? {
        guard unpricedReason == .gradedGradeNotTracked,
              let coverage = price.gradedMarketCoverage,
              !coverage.listedGrades.isEmpty else { return nil }
        let grades = coverage.listedGrades.prefix(6).map { listedGrade in
            let name = [listedGrade.displayName, listedGrade.printing].compactMap { $0 }.joined(separator: " · ")
            guard let amount = listedGrade.marketPriceUSD else {
                return name
            }
            return "\(name) \(amount.formatted(.currency(code: "USD")))"
        }
        return "JustTCG currently lists: \(grades.joined(separator: ", "))"
    }

    static func ungradedReferenceDescriptor(for card: CollectedCard) -> FetchDescriptor<PriceRecord> {
        let rawPrintingID = card.catalogProviderID ?? card.providerID
        let printingID = card.pokemonPrintRun.map { "\(rawPrintingID)@\($0.rawValue)" } ?? rawPrintingID
        let key = card.itemKind == .gradedCard && !rawPrintingID.hasPrefix("graded:")
            ? PriceRecord.key(game: card.cardGame, printingID: printingID, variantID: card.variantID,
                treatmentIDs: card.magicTreatmentIDs(for: card.variant))
            : "__ungraded_reference_disabled__"
        return FetchDescriptor<PriceRecord>(predicate: #Predicate { $0.key == key })
    }

    private var ungradedReferenceRecord: PriceRecord? {
        PriceStore.authoritativeRecord(in: ungradedReferenceRecords)
    }

    private var conflictNotice: some View {
        Label(
            "Multiple synced rows will be merged automatically when this position changes.",
            systemImage: "arrow.triangle.merge"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            reduceTransparency
                ? AnyShapeStyle(Color(uiColor: .secondarySystemBackground))
                : AnyShapeStyle(.thinMaterial),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var artwork: some View {
        Group {
            if let image = CollectionArtworkStore.image(filename: localArtworkFilename) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                let source = CatalogCardArtworkSource(
                    collectedCard: card,
                    prefersFullSize: true
                )
                if source.primaryURL != nil {
                    CatalogCachedImage(
                        url: source.primaryURL,
                        fallbacks: source.fallbacks,
                        placeholderText: artworkReason?.title
                    )
                } else {
                    // AsyncImage with a nil URL remains in .empty forever. End
                    // the state explicitly so an unresolved catalog row is
                    // honest and usable instead of presenting an infinite
                    // spinner.
                    missingArtworkPlaceholder
                }
            }
        }
        .overlay {
            // An overlay follows the fitted artwork's bounds without adding
            // flexible height above and below the printed card.
            CardFinishOverlay(
                variant: card.variant,
                resolution: card.variantResolution,
                treatments: card.displayedMagicTreatmentEvidence.treatments,
                cornerRadius: Self.cardCornerRadius,
                motionSource: cardFinishMotion,
                motionUsage: .detail
            )
        }
    }

    private var missingArtworkPlaceholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo")
            Text(artworkReason?.title ?? "Artwork unavailable")
                .font(.subheadline.weight(.semibold))
            if let artworkReason {
                Text(artworkReason.detail)
                    .font(.caption)
                    .multilineTextAlignment(.center)
            }
        }
        .foregroundStyle(.secondary)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .aspectRatio(0.716, contentMode: .fit)
    }

    @MainActor
    private func saveSelectedArtwork(
        _ item: PhotosPickerItem,
        requestID: Int,
        collectionKey: String
    ) async {
        guard !isOwnershipWritePending else { return }
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        isOwnershipWritePending = true
        defer { isOwnershipWritePending = false }
        let loadedData: Data?
        do {
            loadedData = try await item.loadTransferable(type: Data.self)
        } catch is CancellationError {
            if requestID == artworkGeneration { selectedArtwork = nil }
            return
        } catch {
            guard requestID == artworkGeneration, !Task.isCancelled, generation.isCurrent(token) else { return }
            selectedArtwork = nil
            errorMessage = "The photo couldn't be loaded."
            return
        }
        guard requestID == artworkGeneration, !Task.isCancelled, generation.isCurrent(token) else { return }
        guard let data = loadedData else {
            selectedArtwork = nil
            errorMessage = "The photo couldn't be loaded."
            return
        }
        do {
            let writer = await CollectionDetailWriter.makeBackground(modelContainer: container)
            let filename = try await writer.saveArtwork(data: data, collectionKey: collectionKey,
                shouldContinue: shouldContinue)
            guard requestID == artworkGeneration, !Task.isCancelled, generation.isCurrent(token) else { return }
            selectedArtwork = nil
            if filename == nil {
                errorMessage = "The photo couldn't be prepared."
            }
        } catch is CancellationError {
            if requestID == artworkGeneration { selectedArtwork = nil }
        } catch {
            if requestID == artworkGeneration, !Task.isCancelled, generation.isCurrent(token) {
                errorMessage = error.localizedDescription
                selectedArtwork = nil
            }
        }
    }

    private func removeUserArtwork() {
        guard !isOwnershipWritePending else { return }
        artworkGeneration &+= 1
        pendingArtwork = nil
        selectedArtwork = nil
        let container = modelContext.container
        let collectionKey = card.collectionKey
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        isOwnershipWritePending = true
        Task { @MainActor in
            defer { isOwnershipWritePending = false }
            do {
                let writer = await CollectionDetailWriter.makeBackground(modelContainer: container)
                try await writer.removeArtwork(collectionKey: collectionKey, shouldContinue: shouldContinue)
            } catch is CancellationError {
            } catch {
                guard generation.isCurrent(token) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private var artworkSourceKey: String {
        if let localArtworkFilename {
            return "local:\(localArtworkFilename)"
        }
        if let remoteURL = card.highImageURL ?? card.lowImageURL {
            return "remote:\(remoteURL.absoluteString)"
        }
        return "missing:\(card.collectionKey)"
    }

    private var removalMessage: String {
        if displayedQuantity == 1 {
            return "This removes the card. You can undo it."
        }
        return "This removes all \(displayedQuantity) copies. You can undo it."
    }

    private var displayedQuantity: Int {
        quantityState.displayedQuantity(for: quantityInput)
    }

    private var quantityInput: CollectionDetailQuantityState.Input {
        .init(
            collectionKey: card.collectionKey,
            physicalQuantity: card.quantity,
            logicalQuantity: logicalQuantity,
            isLogicalConflict: isLogicalConflict,
            treatments: card.magicTreatmentIDsRaw
        )
    }

    /// Re-read only when ownership inputs change. Revision checks keep a read
    /// started before a saved edit from replacing that edit's newer receipt.
    private func refreshDisplayedQuantity(for input: CollectionDetailQuantityState.Input) async {
        let revision = quantityState.revision
        let reader = await CollectionDetailQuantityReader.makeBackground(modelContainer: modelContext.container)
        do {
            let liveQuantity = try await reader.logicalQuantity(
                forAnyKey: input.collectionKey,
                magicTreatmentIDsRaw: input.treatments
            )
            guard !Task.isCancelled, quantityInput == input else { return }
            quantityState.update(liveQuantity, for: input, expectedRevision: revision)
        } catch {
            // Keep the last displayed value; a later explicit refresh can retry.
        }
    }

    private func updateQuantity(_ newQuantity: Int) {
        guard !isOwnershipWritePending,
              (0...CollectionQuantityLimits.maximum).contains(newQuantity) else { return }
        if newQuantity == 0 {
            removeCard()
            return
        }
        let input = quantityInput
        let observedQuantity = quantityState.expectedQuantity(for: input)
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        isOwnershipWritePending = true
        // Tap to updated quantity, for the device measurement batch.
        let signpost = PerformanceSignpost.beginInterval("CardDetail.quantityWrite", id: PerformanceSignpost.makeID(),
                                                         "from=\(observedQuantity) to=\(newQuantity)")
        Task { @MainActor in
            defer { isOwnershipWritePending = false }
            var outcome = "superseded"
            defer { PerformanceSignpost.endInterval("CardDetail.quantityWrite", signpost, outcome) }
            do {
                if quantityState.savedQuantity(for: input) == nil {
                    await refreshDisplayedQuantity(for: input)
                    guard generation.isCurrent(token), quantityInput == input else { return }
                }
                guard let expectedCurrent = try quantityState.validatedQuantity(for: input, observed: observedQuantity) else {
                    outcome = "unavailable"
                    errorMessage = "The current quantity could not be loaded. Try again in a moment."
                    return
                }
                let writer = await CollectionDetailWriter.makeBackground(modelContainer: container)
                let savedQuantity = try await CollectionExclusiveWrites.retryingIfRequired {
                    try await writer.setQuantity(newQuantity, collectionKey: input.collectionKey,
                        treatments: input.treatments, expectedCurrent: expectedCurrent, shouldContinue: shouldContinue)
                }
                guard generation.isCurrent(token), quantityInput == input else { return }
                quantityState.update(savedQuantity, for: input)
                outcome = "saved"
            } catch is CancellationError {
                // A canceled or retired-storage action must not publish success.
                outcome = "cancelled"
            } catch {
                outcome = "error"
                guard generation.isCurrent(token) else { return }
                if case CollectionStoreError.staleQuantity = error {
                    outcome = "stale"
                    await refreshDisplayedQuantity(for: input)
                }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func presentDisposition(kind: CollectionDispositionKind = .sold) {
        guard !isOwnershipWritePending, displayedQuantity > 0 else { return }
        dispositionTarget = CollectionDispositionTarget(
            collectionKey: card.collectionKey, treatments: card.magicTreatmentIDsRaw,
            cardName: card.name, quantity: displayedQuantity, kind: kind
        )
    }

    struct PendingReportLink: Identifiable {
        let id = UUID()
        let details: CatalogCardDetails
        let options: [PhysicalVariant]
    }

    private var reportLinkPicker: some View {
        NavigationStack {
            BrowseView(catalog: sharedBrowseCatalog ?? runtimes?.makeBrowseCatalog() ?? BrowseCatalog(),
                       recoveryGame: .pokemon)
                .environment(\.catalogCardSelection, { details, summary in
                    // The row the collector chose names its finish; otherwise ask
                    // when the printing has more than one.
                    let options = VariantResolver.options(for: details.card.variantEvidence)
                    if let chosen = summary.masterSetVariant ?? (options.count == 1 ? options.first : nil) {
                        isPickingReportLink = false
                        confirmReportLink(details, variant: chosen)
                    } else if options.isEmpty {
                        isPickingReportLink = false
                        confirmReportLink(details, variant: nil)
                    } else {
                        pendingReportLink = PendingReportLink(details: details, options: options)
                        isPickingReportLink = false
                    }
                })
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) { isPickingReportLink = false }
                    }
                }
        }
    }

    private func presentPendingReportFinishChoice() {
        if pendingReportLink != nil { isChoosingReportFinish = true }
    }

    /// Links this unverified report to the card the collector chose. The row's
    /// key changes, so this screen closes on success.
    private func confirmReportLink(_ details: CatalogCardDetails, variant: PhysicalVariant?) {
        pendingReportLink = nil
        guard !isOwnershipWritePending, card.isUnverified,
              let json = card.unverifiedReportJSON,
              let token = UnverifiedReportKey.reportToken(in: card.collectionKey),
              let reportID = UUID(uuidString: token) else { return }
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let storageToken = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: storageToken)
        isOwnershipWritePending = true
        Task { @MainActor in
            defer { isOwnershipWritePending = false }
            do {
                let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
                _ = try await writer.confirmReportLink(reportID: reportID, expectedReportJSON: json, to: details.card,
                    variant: variant, setReleaseOrder: details.set.releaseOrder, shouldContinue: shouldContinue)
                guard generation.isCurrent(storageToken) else { return }
                dismiss()
            } catch is CancellationError {
            } catch {
                guard generation.isCurrent(storageToken) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func keepReportUnverified() {
        guard !isOwnershipWritePending, let json = card.unverifiedReportJSON,
              let token = UnverifiedReportKey.reportToken(in: card.collectionKey),
              let reportID = UUID(uuidString: token) else { return }
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let storageToken = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: storageToken)
        isOwnershipWritePending = true
        Task { @MainActor in
            defer { isOwnershipWritePending = false }
            do {
                let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
                try await writer.keepReportUnverified(reportID: reportID, expectedReportJSON: json,
                                                      shouldContinue: shouldContinue)
            } catch is CancellationError {
            } catch {
                guard generation.isCurrent(storageToken) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Puts a linked report back to unverified. The row's key changes, so
    /// this screen closes; the collection shows the row under its report.
    private func undoReportLink() {
        guard !isOwnershipWritePending,
              let token = UnverifiedReportKey.reportToken(in: card.collectionKey),
              let reportID = UUID(uuidString: token) else { return }
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let storageToken = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: storageToken)
        isOwnershipWritePending = true
        Task { @MainActor in
            defer { isOwnershipWritePending = false }
            do {
                let writer = await CollectionDetailWriter.makeBackground(modelContainer: container)
                try await writer.unlinkReport(reportID: reportID, shouldContinue: shouldContinue)
                guard generation.isCurrent(storageToken) else { return }
                dismiss()
            } catch is CancellationError {
            } catch {
                guard generation.isCurrent(storageToken) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func removeCard() {
        // Deleting the row from here is what made removals invisible to
        // history. Ownership changes go through the store, which is the only
        // thing that knows the ledger has to hear about them.
        guard !isOwnershipWritePending else { return }
        let input = quantityInput
        let expectedCurrent = quantityState.expectedQuantity(for: input)
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        isOwnershipWritePending = true
        Task { @MainActor in
            defer { isOwnershipWritePending = false }
            do {
                let writer = await CollectionDetailWriter.makeBackground(modelContainer: container)
                let snapshot = try await CollectionExclusiveWrites.retryingIfRequired {
                    try await writer.remove(collectionKey: input.collectionKey, treatments: input.treatments,
                        expectedCurrent: expectedCurrent, shouldContinue: shouldContinue)
                }
                guard generation.isCurrent(token) else { return }
                onRemoved(snapshot)
                dismiss()
            } catch is CancellationError {
            } catch {
                guard generation.isCurrent(token) else { return }
                if case CollectionStoreError.staleQuantity = error {
                    await refreshDisplayedQuantity(for: input)
                }
                errorMessage = error.localizedDescription
            }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    @MainActor
    private func loadMarketplaceLinkIfNeeded() async {
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        let collectionKey = card.collectionKey
        let game = card.cardGame
        let treatments = card.magicTreatmentIDsRaw
        let hasMarketplaceURL = card.tcgplayerURL != nil
        let providerID = card.catalogProviderID ?? card.providerID
        let variant = card.variant
        guard game == .magic,
              treatments.isEmpty,
              MagicTreatmentKeyCodec.collectionTreatmentIDs(from: collectionKey).isEmpty,
              !hasMarketplaceURL else { return }
        guard !providerID.hasPrefix("csv:") else { return }

        guard let resolved = try? await ScryfallService().fetchCard(id: providerID),
              !Task.isCancelled,
              let url = TCGplayerLinkBuilder.url(for: .magic(resolved), variant: variant) else {
            return
        }
        let writer = await CollectionDetailWriter.makeBackground(modelContainer: container)
        try? await writer.updateMarketplaceLink(url.absoluteString, collectionKey: collectionKey,
            game: game, providerID: providerID, treatments: treatments, shouldContinue: shouldContinue)
    }
}

struct CardDetailIdentityHeader<SetDestination: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var nameSize = 38.0
    let name: String
    let setName: String
    let designation: String
    let rarity: String?
    let setLinkID: String
    /// Colour sampled from the card's artwork. Ties the set name to the card
    /// instead of a fixed app tint; falls back to the app tint while loading.
    var accent: ArtworkAccent? = nil
    var illustrators: [String] = []
    @ViewBuilder let setDestination: () -> SetDestination

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name)
                .font(.system(size: nameSize, weight: .bold))
                .fontWidth(dynamicTypeSize.isAccessibilitySize ? .standard : .expanded)
                .tracking(dynamicTypeSize <= .large ? -0.8 : 0)
                .lineSpacing(-2)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 4)

            if !setName.isEmpty || !designation.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if !setName.isEmpty { setLink }
                        if !setName.isEmpty && !designation.isEmpty {
                            Circle()
                                .fill(.tertiary)
                                .frame(width: 5, height: 5)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 6 }
                                .accessibilityHidden(true)
                        }
                        if !designation.isEmpty { number }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        if !setName.isEmpty { setLink }
                        if !designation.isEmpty { number }
                    }
                }
                .font(.title3.weight(.bold))
                .fontWidth(.expanded)
            }

            if let label = CardRarityToken(raw: rarity)?.label {
                Text(label == label.lowercased() ? label.localizedCapitalized : label)
                    .font(.title3.weight(.bold))
                    .fontWidth(.expanded)
                    .foregroundStyle(.primary)
            }
            if !illustrators.isEmpty {
                Text("Illustrated by \(illustrators.formatted(.list(type: .and)))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var number: some View {
        Text(designation)
            .foregroundStyle(.primary)
            .monospacedDigit()
    }

    private var setTint: Color {
        if let accent, !accent.isNeutral { return accent.ink }
        return colorScheme == .dark ? Color(red: 0.30, green: 0.75, blue: 0.79) : Color.accentColor
    }

    private var setLink: some View {
        NavigationLink(destination: setDestination) {
            Text(setName)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(setTint)
        .animation(.easeOut(duration: 0.35), value: accent)
        .accessibilityHint("View this set")
        .accessibilityIdentifier(setLinkID)
    }
}

/// Classifies the provider value for tinting while preserving the exact label.
enum CardRarityToken: Equatable, Hashable {
    case common(String)
    case uncommon(String)
    case rare(String)
    case mythic(String)
    case unknown(String)

    init?(raw: String?) {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              // Some providers send a placeholder rather than omitting the field.
              !["none", "n/a", "null", "-"].contains(raw.lowercased()) else {
            return nil
        }

        let normalized = raw.lowercased()
        // `uncommon` must be checked before `common` because it contains the
        // latter substring. More specific named families also win over the
        // broader `rare` match (for example, "mythic rare").
        if normalized.contains("mythic") {
            self = .mythic(raw)
        } else if normalized.contains("uncommon") {
            self = .uncommon(raw)
        } else if normalized.contains("common") {
            self = .common(raw)
        } else if normalized.contains("rare") {
            self = .rare(raw)
        } else {
            // An unfamiliar provider value is still a fact. Keep it visible,
            // but let the chip use the neutral styling below.
            self = .unknown(raw)
        }
    }

    var rawLabel: String {
        switch self {
        case let .common(raw), let .uncommon(raw), let .rare(raw),
             let .mythic(raw), let .unknown(raw):
            return raw
        }
    }

    var label: String {
        rawLabel
    }

    var tint: Color {
        switch self {
        case .common(_), .unknown(_):
            return .secondary
        case .uncommon(_):
            return .gray
        case .rare(_):
            return Color(red: 0.68, green: 0.44, blue: 0.08)
        case .mythic(_):
            return Color(red: 0.84, green: 0.28, blue: 0.09)
        }
    }
}

struct RarityChip: View {
    let rarity: CardRarityToken
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Text(rarity.label.uppercased())
            .font(.caption.weight(.bold))
            .tracking(0.5)
            .foregroundStyle(rarity.tint)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background {
                if reduceTransparency {
                    Capsule()
                        .fill(Color(uiColor: .secondarySystemBackground))
                } else {
                    Capsule()
                        .fill(rarity.tint.opacity(0.15))
                }
            }
            .overlay {
                Capsule()
                    .stroke(
                        rarity.tint.opacity(reduceTransparency ? 0.35 : 0.22),
                        lineWidth: 1
                    )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Rarity")
            .accessibilityValue(rarity.label)
    }
}

/// Black, washed from the top with the card's own colour so each detail
/// screen feels made for that card. Fades to pure black well before the
/// price and chart so their colours stay unambiguous.
struct AppCardDetailBackdrop: View {
    let accent: ArtworkAccent?

    var body: some View {
        ZStack {
            Color.black
            // A near-grey sample would only dull the black; skip the wash.
            if let accent, !accent.isNeutral {
                LinearGradient(
                    stops: [
                        .init(color: accent.deep.opacity(0.75), location: 0),
                        .init(color: accent.deep.opacity(0.35), location: 0.45),
                        .init(color: .black, location: 0.85)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.45), value: accent)
    }
}

private struct CardDetailFormattedPrice {
    let leading: String
    let fractional: String?
    let accessibilityValue: String

    init?(amount: Double, currencyCode: String) {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currencyCode
        formatter.maximumFractionDigits = 2
        guard let full = formatter.string(from: NSNumber(value: amount)) else { return nil }

        accessibilityValue = full
        guard let separator = formatter.decimalSeparator,
              let range = full.range(of: separator, options: .backwards) else {
            leading = full
            fractional = nil
            return
        }

        leading = String(full[..<range.lowerBound])
        fractional = String(full[range.lowerBound...])
    }
}

private struct CardDetailValuationView: View {
    @ScaledMetric(relativeTo: .largeTitle) private var priceSize = 56.0
    let price: PriceDisplay
    let selection: PriceHistorySelection
    let latestObservation: JustTCGHistoryPoint?
    let model: PriceHistoryChartModel
    let range: PortfolioHistoryRange

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let sample = selection.sample
            if sample != nil || selection.date != nil {
                Text(sample?.amount.formatted(currencyCode: "USD") ?? "—")
                    .font(.system(size: priceSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(sample?.priceCaption ?? "No market history for this date")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if price.amount == nil, let latestObservation {
                CardMarketLatestObservation(point: latestObservation)
            } else {
                // The headline and today's chart endpoint share this quote.
                CardDetailHeroPrice(price: price)
                CardDetailMarketChange(model: model, range: range)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
        .padding(.horizontal, 16)
    }
}

/// How the market moved across the chart's visible range. The same for every
/// viewer, owned or not; a holder's own result lives in the Your copy row.
struct CardDetailMarketChange: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let model: PriceHistoryChartModel
    let range: PortfolioHistoryRange

    var body: some View {
        if model.samples.count > 1, let first = model.samples.first, let last = model.samples.last {
            let change = last.amount - first.amount
            let tint = PortfolioPalette.direction(change)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if change.isZero {
                    Text("No change")
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: change < .zero ? "arrow.down.right" : "arrow.up.right")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text(changeText(change, from: first.amount))
                        .foregroundStyle(tint)
                        .monospacedDigit()
                }
                Text("· market, \(range.pastPeriodPhrase)")
                    .foregroundStyle(.secondary)
                    .fontWeight(.medium)
            }
            .font(.body.weight(.semibold))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            .minimumScaleFactor(0.8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText(change, from: first.amount))
            .accessibilityIdentifier("card-market-change")
        }
    }

    private func changeText(_ change: Money, from start: Money) -> String {
        let amount = abs(change.doubleValue).formatted(.currency(code: model.currencyCode))
        guard start.doubleValue > 0 else { return amount }
        let percent = abs(change.doubleValue / start.doubleValue)
            .formatted(.percent.precision(.fractionLength(0...1)))
        return "\(amount) (\(percent))"
    }

    private func accessibilityText(_ change: Money, from start: Money) -> String {
        if change.isZero { return "Market price unchanged, \(range.pastPeriodPhrase)" }
        return "Market price \(change < .zero ? "down" : "up") \(changeText(change, from: start)), \(range.pastPeriodPhrase)"
    }
}

private struct CardDetailCompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

private struct CardDetailHeroPrice: View {
    @ScaledMetric(relativeTo: .largeTitle) private var priceSize = 56.0
    @ScaledMetric(relativeTo: .title) private var centsSize = 34.0
    let price: PriceDisplay

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch price.state() {
            case .current:
                formattedAmount
                if let label = price.datedFreshnessLabel {
                    Text(label).font(.subheadline).foregroundStyle(.secondary)
                }
            case .stale:
                // Source and time live in Price details; only an out-of-date
                // quote earns a mark beside the number itself.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        formattedAmount
                        staleTag
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        formattedAmount
                        staleTag
                    }
                }
            case .unavailable:
                Text("Price unavailable")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.secondary)
            case .unknown:
                Text("Not checked yet")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private var formattedAmount: some View {
        if let amount = price.amount,
           let formatted = CardDetailFormattedPrice(
               amount: amount,
               currencyCode: price.currencyCode
           ) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(formatted.leading)
                    .font(.system(size: priceSize, weight: .bold, design: .rounded))
                    .tracking(-1)
                if let fractional = formatted.fractional {
                    Text(fractional)
                        .font(.system(size: centsSize, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
            .monospacedDigit()
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.70)
        } else {
            Text("Price unavailable")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }

    private var staleTag: some View {
        Label {
            Text(price.datedFreshnessLabel ?? String(localized: "Out of date"))
        } icon: {
            Image(systemName: "clock")
        }
        .labelStyle(CardDetailCompactLabelStyle())
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.orange)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var accessibilityText: String {
        guard let amount = price.amount else {
            return price.state() == .unavailable ? "Price unavailable" : "Price not checked yet"
        }
        let value = amount.formatted(.currency(code: price.currencyCode))
        if let label = price.datedFreshnessLabel { return "\(value), \(label)" }
        return price.state() == .stale ? "\(value), out of date" : value
    }
}

/// Uses the exact replay attribution shown by Portfolio's movers, independently
/// of provider history availability and the quantities currently owned.
/// The holder's own result over the chart's range: the replay attribution
/// Portfolio's movers use. Only a recorded movement is shown; an unowned card
/// never reaches this view, and "still recording" is not headline material.
struct CardDetailPortfolioImpactView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let state: PortfolioCardMovementState
    let range: PortfolioHistoryRange
    /// Set only when the chart marks the day the card was added.
    var ownedSince: Date? = nil
    var showsDisclosure = false

    var body: some View {
        if case let .recorded(detail) = state {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(for: detail))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle(for: detail))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    Text(PortfolioHistoryDisplay.signedCurrency(detail.totalImpact))
                        .font(.system(.body, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(PortfolioPalette.direction(detail.totalImpact))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(PortfolioPalette.directionFill(detail.totalImpact), in: Capsule())
                    if showsDisclosure {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText(for: detail))
            .accessibilityIdentifier("card-portfolio-impact")
        }
    }

    private func quantity(of detail: PortfolioContributionDetail) -> Int? {
        detail.hasConsistentQuantity ? detail.affectedQuantities.first : nil
    }

    private func title(for detail: PortfolioContributionDetail) -> String {
        if let quantity = quantity(of: detail), quantity > 1 { return "Your \(quantity) copies" }
        return detail.affectedQuantities.count > 1 ? "Your copies" : "Your copy"
    }

    private func subtitle(for detail: PortfolioContributionDetail) -> String {
        let period: String
        if let ownedSince {
            period = "Portfolio · since \(ownedSince.formatted(.dateTime.month(.abbreviated).day()))"
        } else {
            period = "Portfolio · \(range.pastPeriodPhrase)"
        }
        if let quantity = quantity(of: detail), quantity > 1 {
            return "\(period) · \(PortfolioHistoryDisplay.signedCurrency(detail.cumulativeUnitMovement)) each"
        }
        if detail.affectedQuantities.count > 1 { return "\(period) · quantity varied" }
        return period
    }

    private func accessibilityText(for detail: PortfolioContributionDetail) -> String {
        "\(title(for: detail)), \(subtitle(for: detail)): \(PortfolioHistoryDisplay.signedCurrency(detail.totalImpact))"
    }
}

extension PortfolioCardMovementState {
    /// The owned stretch of the chart is coloured by the holder's own result.
    var ownedTint: Color? {
        guard case let .recorded(detail) = self, !detail.totalImpact.isZero else { return nil }
        return PortfolioPalette.direction(detail.totalImpact)
    }
}

private struct CardDetailRangeSelector: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let selection: PortfolioHistoryRange
    let direction: CardDetailMovementDirection
    let onSelect: (PortfolioHistoryRange) -> Void

    private var selectedTint: Color {
        switch direction {
        case .positive: return PortfolioPalette.gain
        case .negative: return PortfolioPalette.loss
        case .flat: return .secondary
        }
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    rangeButtons
                }
            } else {
                HStack(spacing: 0) { rangeButtons }
            }
        }
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Price history range")
        .accessibilityHint("Choose how much per-card price history to show.")
    }

    private var rangeButtons: some View {
        ForEach(PortfolioHistoryRange.marketChartRanges, id: \.self) { range in
            Button {
                onSelect(range)
            } label: {
                Text(range.rawValue)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selection == range ? selectedTint : .secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(
                        selection == range ? selectedTint.opacity(0.16) : .clear,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(range.accessibilityName)
            .accessibilityAddTraits(selection == range ? .isSelected : [])
        }
    }
}

struct TCGplayerAffiliateDisclosure: View {
    enum Scope { case link, page }

    static let message = String(localized: "ScanStash may earn a commission if you buy through this link.")
    static let pageMessage = String(localized: "ScanStash may earn a commission if you buy through the TCGplayer links on this page.")

    var scope: Scope = .link

    var body: some View {
        Text(scope == .page ? Self.pageMessage : Self.message)
            .font(.body.weight(.semibold))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            // A link's own disclosure is announced as part of the link; a page's is read on its own.
            .accessibilityHidden(scope == .link)
    }

    static func accessibilityLabel(_ title: String, isAffiliate: Bool) -> String {
        isAffiliate ? String(localized: "\(title). \(message)") : title
    }
}

struct TCGplayerMarketplaceLink<Label: View>: View {
    let destination: URL
    let accessibilityTitle: String
    var accessibilityHint: LocalizedStringKey = "Opens TCGplayer in your browser."
    var accessibilityID = "card-detail-tcgplayer-link"
    @ViewBuilder let label: () -> Label

    var body: some View {
        if let outbound = TCGplayerOutboundLink(destination: destination) {
            VStack(alignment: .leading, spacing: 0) {
                if outbound.isAffiliate {
                    TCGplayerAffiliateDisclosure()
                        .padding(.horizontal, 14)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                }
                Link(destination: outbound.url, label: label)
                    .accessibilityLabel(TCGplayerAffiliateDisclosure.accessibilityLabel(
                        accessibilityTitle, isAffiliate: outbound.isAffiliate))
                    .accessibilityHint(accessibilityHint)
                    .accessibilityIdentifier(accessibilityID)
            }
        } else {
            // Not eligible for the affiliate redirect: the ordinary link is unchanged.
            Link(destination: destination, label: label)
                .accessibilityLabel(accessibilityTitle)
                .accessibilityHint(accessibilityHint)
                .accessibilityIdentifier(accessibilityID)
        }
    }
}

struct CardDetailMarketplaceButton: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let destination: TCGplayerLinkBuilder.Destination

    var body: some View {
        // A plain outbound row: it leaves the app, so it reads as a link with
        // an external arrow rather than competing with in-app actions.
        TCGplayerMarketplaceLink(destination: destination.url, accessibilityTitle: destination.accessibilityLabel) {
            HStack(spacing: 12) {
                // At accessibility sizes the brand name needs the whole width
                // or it hyphenates; the icon is decoration and gives way.
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "cart.fill")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                }
                Text(destination.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "arrow.up.right")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 12 : 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

struct CollectionDispositionTarget: Identifiable {
    let id = UUID()
    let collectionKey: String
    let treatments: [String]
    let cardName: String
    let quantity: Int
    let kind: CollectionDispositionKind
}

struct CollectionDispositionSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    let target: CollectionDispositionTarget
    let onRecorded: (RemovedCardSnapshot, CollectionDispositionKind) -> Void
    @State private var kind: CollectionDispositionKind
    @State private var quantity = 1
    @State private var amount = ""
    @State private var note = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(target: CollectionDispositionTarget,
         onRecorded: @escaping (RemovedCardSnapshot, CollectionDispositionKind) -> Void) {
        self.target = target
        self.onRecorded = onRecorded
        _kind = State(initialValue: target.kind)
    }

    private var amountIsValid: Bool {
        kind == .traded || (try? CollectionDisposition.parseSaleTotal(amount)) != nil
            || amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(target.cardName).font(.headline)
                    Picker("Transaction", selection: $kind) {
                        ForEach(CollectionDispositionKind.allCases) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    Stepper("Quantity: \(quantity)", value: $quantity, in: 1...target.quantity)
                } footer: {
                    Text("Saving reduces your owned quantity by \(quantity). The record stays in Collection Activity, even when you own no copies.")
                }

                if kind == .sold {
                    Section {
                        LabeledContent("Total sold for (USD)") {
                            TextField("Optional", text: $amount)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .accessibilityLabel("Total sold for in US dollars, optional")
                        }
                        if !amountIsValid {
                            Text(CollectionDisposition.ValidationError.invalidAmount.localizedDescription)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    } footer: {
                        Text(quantity == 1
                             ? "Enter the total for this copy, before fees. Leave blank if unknown."
                             : "Enter the total for all \(quantity) copies, before fees. Leave blank if unknown.")
                    }
                }

                Section {
                    TextField(kind == .traded ? "What did you receive? (optional)" : "Notes (optional)",
                              text: $note, axis: .vertical)
                        .lineLimit(3...6)
                        .accessibilityLabel(kind == .traded ? "Trade details, optional" : "Sale notes, optional")
                } footer: {
                    Text("Personal records are kept separately from market prices.")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .disabled(isSaving)
            .navigationTitle("Record sale or trade")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(isSaving || !amountIsValid)
                }
                ToolbarItem(placement: .status) {
                    if isSaving { ProgressView().accessibilityLabel("Saving transaction") }
                }
            }
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func save() {
        guard !isSaving, amountIsValid else { return }
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else {
            errorMessage = "Your collection is still loading. Try again in a moment."
            return
        }
        let shouldContinue = generation.continuation(for: token)
        let container = modelContext.container
        isSaving = true
        errorMessage = nil
        Task { @MainActor in
            defer { isSaving = false }
            do {
                let disposition = CollectionDisposition(kind: kind,
                    saleTotal: kind == .sold ? try CollectionDisposition.parseSaleTotal(amount) : nil,
                    note: note)
                let writer = await CollectionDetailWriter.makeBackground(modelContainer: container)
                let snapshot = try await CollectionExclusiveWrites.retryingIfRequired {
                    try await writer.remove(collectionKey: target.collectionKey, treatments: target.treatments,
                        expectedCurrent: target.quantity, quantity: quantity, disposition: disposition,
                        shouldContinue: shouldContinue)
                }
                guard generation.isCurrent(token) else { return }
                dismiss()
                onRecorded(snapshot, disposition.kind)
            } catch is CancellationError {
            } catch {
                guard generation.isCurrent(token) else { return }
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// The grouped surface the card detail's reference rows share.
struct CardDetailListGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct CardDetailListDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(height: 0.5)
            .padding(.leading, 50)
    }
}

struct CardDetailListRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let systemImage: String
    var tint: Color? = nil
    var isExternal = false
    var showsDisclosure = true

    var body: some View {
        HStack(spacing: 12) {
            // At accessibility sizes the title needs the whole width.
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: systemImage)
                    .font(.body)
                    .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                    .frame(width: 24)
            }
            Text(title)
                .font(.body)
                .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
                .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if showsDisclosure {
                Image(systemName: isExternal ? "arrow.up.right" : "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct CardPriceDetailsView: View {
    let attribution: [String]
    let points: [JustTCGHistoryPoint]
    let currentPrice: PriceDisplay?
    var mentionsPortfolioImpact = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(attribution, id: \.self) { Text($0) }
                Text(mentionsPortfolioImpact
                     ? "History uses JustTCG prices. Portfolio impact uses price changes recorded while owned."
                     : "History uses JustTCG prices.")
                MarketHistoryExplanation(points: points, currentPrice: currentPrice)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .contentWidthLimit(.standard)
        }
        .navigationTitle("Price details")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CardPrintingDetailsView<SetDestination: View>: View {
    let cardName: String
    let facts: [CardDetailFact]
    let confidenceNote: String?
    let setDestination: SetDestination

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(cardName)
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)

                ForEach(facts) { fact in
                    if fact.label == "Set" {
                        NavigationLink {
                            setDestination
                        } label: {
                            LabeledContent(fact.label) {
                                Text(fact.value).foregroundStyle(Color.accentColor)
                            }
                            .frame(minHeight: 44)
                        }
                        .font(.callout)
                    } else {
                        LabeledContent(fact.label) {
                            Text(fact.value)
                                .font(.callout.weight(.medium))
                                .multilineTextAlignment(.trailing)
                        }
                        .font(.callout)
                    }
                }

                if let confidenceNote {
                    Label(confidenceNote, systemImage: "questionmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
            .padding(20)
            .contentWidthLimit(.standard)
        }
        .navigationTitle("Printing details")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityLabel("Printing details for \(cardName)")
    }
}

private struct CollectionSetDestination: View {
    @Environment(\.cardGameRuntimes) private var runtimes
    @Environment(\.sharedBrowseCatalog) private var sharedBrowseCatalog
    let game: CardGame
    let setName: String
    let setCode: String
    let printRun: PokemonPrintRun?
    let isSealed: Bool
    @State private var catalog: BrowseCatalog?
    @State private var set: CatalogSet?
    @State private var failure: String?

    var body: some View {
        Group {
            if isSealed {
                SealedProductSetDestination(
                    game: game, setName: setName, gameRegistry: runtimes?.registry ?? .standard
                )
            } else if let set, let catalog {
                CatalogSetCardsView(set: set, catalog: catalog)
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn't load this set", systemImage: "rectangle.stack")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Retry") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView("Loading set…")
            }
        }
        .navigationTitle(setName)
        .navigationBarTitleDisplayMode(.inline)
        .task { if !isSealed, set == nil { await load() } }
    }

    private func load() async {
        failure = nil
        let catalog = catalog ?? sharedBrowseCatalog ?? runtimes?.makeBrowseCatalog() ?? BrowseCatalog()
        self.catalog = catalog
        do {
            let sets = try await catalog.sets(for: game)
            let matches = sets.filter {
                $0.catalogID.pokemonPrintRun == printRun &&
                ((!setCode.isEmpty && $0.code.caseInsensitiveCompare(setCode) == .orderedSame) ||
                 (setCode.isEmpty && $0.name.caseInsensitiveCompare(setName) == .orderedSame))
            }
            let named = matches.filter { $0.name.caseInsensitiveCompare(setName) == .orderedSame }
            set = matches.count == 1 ? matches.first : (named.count == 1 ? named.first : nil)
            if set == nil { failure = "This set isn't available in the card catalog." }
        } catch {
            failure = "The set catalog couldn't load. Please try again."
        }
    }
}

struct CollectionCardHistoryView: View {
    @Query private var activities: [CollectionActivity]
    let cardName: String

    init(collectionKey: String, cardName: String) {
        self.cardName = cardName
        // SwiftData predicates should capture a stable local value. Capturing
        // the initializer parameter directly can leave the dynamic query with
        // an invalid expression when this destination is pushed from a detail
        // route, which was the source of the history-screen crash.
        let key = collectionKey
        self._activities = Query(
            filter: #Predicate<CollectionActivity> { $0.collectionKey == key },
            sort: [SortDescriptor(\CollectionActivity.occurredAt, order: .reverse)]
        )
    }

    var body: some View {
        List {
            if activities.isEmpty {
                ContentUnavailableView(
                    "No history recorded",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Collection changes for this card will appear here.")
                )
            } else {
                ForEach(activities) { activity in
                    NavigationLink {
                        CollectionActivityEditor(activity: activity)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: activity.actionSymbolName)
                                .foregroundStyle(historyColor(for: activity.kind))
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(activity.actionLabel)
                                    .font(.subheadline.weight(.semibold))
                                if let summary = activity.transactionSummary {
                                    Text(summary)
                                        .font(.subheadline)
                                }
                                Text(historyMetadata(for: activity))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(activity.occurredAt, format: .dateTime.month().day().year().hour().minute())
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(signedQuantity(activity.signedQuantity))
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 44)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityLabel("Collection history for \(cardName)")
    }

    private func historyMetadata(for activity: CollectionActivity) -> String {
        [
            activity.magicContentKind == .regular ? nil : activity.magicContentKind.label,
            activity.variantLabel,
            activity.magicTreatmentEvidence.displayLabel
        ]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func signedQuantity(_ quantity: Int) -> String {
        if quantity > 0 { return "+\(quantity)" }
        if quantity < 0 { return "−\(-quantity)" }
        return "—"
    }

    private func historyColor(for kind: CollectionActivityKind) -> Color {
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

struct PriceHistorySample: Identifiable, Equatable {
    let id: String
    let date: Date
    let day: Date
    let amount: Money
    let kind: PriceObservationKind?
    let isObservation: Bool
    /// Today's valuation snapshot, not a new provider observation. Retains the
    /// saved quote's actual source date and freshness, even when it is stale.
    var currentPrice: PriceDisplay? = nil

    var priceCaption: String {
        if let currentPrice {
            let source = currentPrice.source?.label ?? "Saved quote"
            let status = currentPrice.state() == .current ? "Current price" : "Saved price"
            let asOf = currentPrice.effectiveAsOf ?? date
            return "\(source) · \(status) · \(asOf.formatted(date: .abbreviated, time: .omitted))"
        }
        return "JustTCG · \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    var annotationLabel: String? {
        kind?.chartLabel
    }
}

struct PriceHistorySegment: Identifiable, Equatable {
    let id: String
    let samples: [PriceHistorySample]
}

/// Only the cursor, price readouts and accessibility metadata observe the scrub.
@MainActor
@Observable
final class PriceHistorySelection {
    private(set) var date: Date?
    private(set) var sample: PriceHistorySample?

    func select(at date: Date, in model: PriceHistoryChartModel) {
        let sample = model.sample(at: date)
        if self.date != date { self.date = date }
        if self.sample != sample { self.sample = sample }
    }

    func clear() {
        if date != nil { date = nil }
        if sample != nil { sample = nil }
    }
}

/// Earlier provider history keeps its exact samples. When a current quote is
/// supplied, today's presentation uses that shared valuation; the provider
/// cache and portfolio accounting are never rewritten.
struct PriceHistoryChartModel: Equatable {
    let currencyCode: String
    let timeZone: TimeZone
    let rangeStart: Date
    let rangeEnd: Date
    let plotRangeStart: Date
    let plotRangeEnd: Date
    let samples: [PriceHistorySample]
    let segments: [PriceHistorySegment]
    let observationCount: Int
    let checkedDayCount: Int
    var isProviderHistory = false

    var currentPrice: PriceDisplay? { samples.last?.currentPrice }

    var direction: CardDetailMovementDirection {
        guard let first = samples.first, let last = samples.last else { return .flat }
        return last.amount < first.amount ? .negative : (last.amount > first.amount ? .positive : .flat)
    }

    static func market(points: [JustTCGHistoryPoint], range: PortfolioHistoryRange,
                       currentPrice: PriceDisplay? = nil, now: Date = .now,
                       timeZone: TimeZone = .current) -> Self {
        let calendar = PortfolioCalendar.calendar(in: timeZone)
        let today = calendar.startOfDay(for: now)
        let valid = points.filter { $0.p.isFinite && $0.p >= 0 && $0.t.isFinite && $0.t > 0 && $0.t <= now.timeIntervalSince1970 }
            .sorted { $0.t < $1.t }
        let start = range.requestedStart(now: now, calendar: calendar, earliest: valid.first.map { Date(timeIntervalSince1970: $0.t) })
        var samples = valid.compactMap { point -> PriceHistorySample? in
            let date = Date(timeIntervalSince1970: point.t)
            // Today's provider prices may be cached or from another source.
            // Keep them in storage, but never present them as today's valuation,
            // including when the shared quote is unavailable or withdrawn.
            guard date >= start, currentPrice == nil || date < today,
                  let amount = Money(rounding: point.p) else { return nil }
            return PriceHistorySample(id: "market-\(point.t)", date: date, day: calendar.startOfDay(for: date),
                                      amount: amount, kind: nil, isObservation: true)
        }
        if let currentPrice,
           let amount = PortfolioPriceEligibility.eligibleUnitPrice(
               amount: currentPrice.amount, currencyCode: currentPrice.currencyCode) {
            // A stable date keeps body reevaluation during a drag from changing
            // `samples` and immediately clearing the chart's selection.
            let receivedAt = currentPrice.fetchedAt ?? currentPrice.sourceUpdatedAt
            let date = receivedAt.flatMap { $0 >= today && $0 <= now ? $0 : nil } ?? today
            samples.append(PriceHistorySample(id: "current-price", date: date, day: today,
                amount: amount, kind: nil, isObservation: false, currentPrice: currentPrice))
        }
        let lower = samples.first?.date ?? start
        let upper = max(samples.last?.date ?? now, lower.addingTimeInterval(60))
        return Self(currencyCode: "USD", timeZone: timeZone, rangeStart: start, rangeEnd: now,
                    plotRangeStart: lower, plotRangeEnd: upper, samples: samples,
                    segments: samples.isEmpty ? [] : [.init(id: "market", samples: samples)],
                    observationCount: samples.filter(\.isObservation).count, checkedDayCount: 0, isProviderHistory: true)
    }

    var hasGaps: Bool {
        segments.count > 1 && observationCount >= 2
    }

    /// The day ownership began, when it falls strictly inside the plotted
    /// line. Earlier ownership covers the whole line and needs no marker; a
    /// card added on the last plotted day has no owned stretch to draw yet.
    func ownershipMarkerDate(for since: Date) -> Date? {
        guard samples.count > 1, let first = samples.first?.date, let lastDay = samples.last?.day,
              since > first, since < lastDay else { return nil }
        return since
    }

    var plotRange: ClosedRange<Date> {
        plotRangeStart...plotRangeEnd
    }

    var plotRangeSpan: TimeInterval {
        plotRangeEnd.timeIntervalSince(plotRangeStart)
    }

    var isPlotRangeFitted: Bool {
        plotRangeStart != rangeStart || plotRangeEnd != rangeEnd
    }

    static func recommendedXAxisTickCount(
        for span: TimeInterval,
        isAccessibilitySize: Bool
    ) -> Int {
        let daySpan = max(span / (24 * 60 * 60), 1)
        let estimatedCount = Int(ceil(daySpan / 3)) + 1
        let maximumCount = isAccessibilitySize ? 2 : 5
        return min(maximumCount, max(2, estimatedCount))
    }

    static func usesShortXAxisLabels(for span: TimeInterval) -> Bool {
        span < 2 * 24 * 60 * 60
    }

    var yDomain: ClosedRange<Double> {
        let values = samples.map { $0.amount.doubleValue }
        guard let minimum = values.min(), let maximum = values.max() else { return 0...1 }
        let observedSpan = maximum - minimum
        let referencePrice = values.last ?? maximum
        let minimumVisualSpan = max(abs(referencePrice) * 0.02, 0.05)
        // Keep the two-percent floor despite subtraction rounding when the
        // chart is centered around a relatively expensive, nearly flat price.
        let floatingPointGuard = max(minimumVisualSpan * 1e-6, abs(referencePrice).ulp * 8)
        let desiredSpan = max(observedSpan * 1.24, minimumVisualSpan + floatingPointGuard)
        let midpoint = (minimum + maximum) / 2
        var lower = midpoint - desiredSpan / 2
        var upper = midpoint + desiredSpan / 2

        // A price chart cannot claim a negative price. When clamping the lower
        // bound, preserve a nonzero visual envelope so low-priced cards do not
        // collapse into a single line.
        if lower < 0 {
            lower = 0
            upper = max(upper, desiredSpan)
        }
        return lower...upper
    }

    var summary: String {
        if currentPrice != nil {
            return "\(observationCount) historical market prices from JustTCG. Today's value uses the displayed quote."
        }
        if isProviderHistory { return "\(samples.count) historical market prices from JustTCG." }
        let observationLabel = observationCount == 1 ? "1 changed price" : "\(observationCount) changed prices"
        let checkLabel = checkedDayCount == 1 ? "1 checked day" : "\(checkedDayCount) checked days"
        return "\(observationLabel) across \(checkLabel)."
    }

    /// Scrubbing follows the known step within a checked span. A gap never
    /// borrows a distant price, even when that observation is the nearest one.
    func sample(at date: Date) -> PriceHistorySample? {
        if let current = samples.last, current.currentPrice != nil,
           date >= current.day, date <= rangeEnd {
            return current
        }
        guard plotRange.contains(date) else { return nil }
        if isProviderHistory {
            return nearestProviderSample(to: date)
        }
        for segment in segments {
            guard let first = segment.samples.first, let last = segment.samples.last else { continue }
            if date >= first.date && date <= last.date {
                return segment.samples.last(where: { $0.date <= date })
            }
        }
        let calendar = PortfolioCalendar.calendar(in: timeZone)
        return samples.filter { calendar.isDate($0.date, inSameDayAs: date) }.min {
            abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
        }
    }

    private func nearestProviderSample(to date: Date) -> PriceHistorySample? {
        // The model stores provider observations in timestamp order, followed
        // by the optional shared quote, which only applies to today's dates.
        let historyEnd = currentPrice == nil ? samples.endIndex : samples.endIndex - 1
        let next = firstSampleIndex(onOrAfter: date, before: historyEnd)
        if next == samples.startIndex { return next < historyEnd ? samples[next] : nil }
        let previous = samples[next - 1]
        if next < historyEnd,
           samples[next].date.timeIntervalSince(date) < date.timeIntervalSince(previous.date) {
            return samples[next]
        }
        // Keep the earlier observation on a tie, including duplicate times.
        return samples[firstSampleIndex(onOrAfter: previous.date, before: next)]
    }

    private func firstSampleIndex(onOrAfter date: Date, before end: Int) -> Int {
        var lower = samples.startIndex
        var upper = end
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if samples[middle].date < date {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }
}

private extension PriceObservationKind {
    var chartLabel: String? {
        switch self {
        case .marketUpdate: return nil
        case .sourceRestatement: return "Source restatement"
        case .sourceTransition: return "Source changed"
        case .explicitInvalidation: return "Price withdrawn"
        case .eligibilityExpiry: return "Price expired"
        case .physicalReview: return "Physical review required"
        case .unrecognized: return "Price evidence unsupported"
        }
    }
}

/// All surfaces describe the catalog currently supplying quote authority.
struct YuGiOhPricingNotice: View {
    @Environment(\.cardGameRuntimes) private var runtimes
    @State private var notice = YuGiOhCatalog.unavailablePricingNotice

    var body: some View {
        Text(notice)
            .task(id: runtimes?.runtime(for: .yuGiOh)?.catalog?.generation) {
                let source = runtimes?.runtime(for: .yuGiOh)?.activationSource
                let events = await source?.activationSnapshots()
                notice = await YuGiOhCatalog.activePricingNotice(in: runtimes)
                if let events {
                    for await _ in events {
                        guard !Task.isCancelled else { return }
                        notice = await YuGiOhCatalog.activePricingNotice(in: runtimes)
                    }
                }
            }
    }
}

/// Shared by catalog and collection details; no ownership is required.
struct CardMarketHistoryPanel: View {
    @Environment(\.cardGameRuntimes) private var runtimes
    let request: CardMarketHistoryRequest
    var currentPrice: PriceDisplay? = nil
    /// When set, the panel leads with the card's headline price and market
    /// change, so the number and the line that explains it stay together.
    var headlinePrice: PriceDisplay? = nil
    /// False when the host lists Price details with its other reference rows;
    /// it then reads the loaded series through `loadedPoints`.
    var showsDetails = true
    var loadedPoints: Binding<[JustTCGHistoryPoint]>? = nil
    /// The owned layer: when set, the chart marks when this copy was added.
    var ownership: PriceHistoryOwnership? = nil
    @State private var points: [JustTCGHistoryPoint] = []
    @State private var range: PortfolioHistoryRange = .threeMonths
    @State private var selection = PriceHistorySelection()
    @State private var error: String?
    @State private var emptyMessage: LocalizedStringResource?
    @State private var requiresAPIKey = false
    @State private var isLoading = true
    @State private var loadedIdentity: [String]?
    @State private var retryID = 0

    var body: some View {
        let model = PriceHistoryChartModel.market(points: points, range: range, currentPrice: currentPrice)
        let direction = model.direction
        VStack(alignment: .leading, spacing: 12) {
            if let headlinePrice {
                CardDetailValuationView(price: headlinePrice, selection: selection,
                                        latestObservation: points.last, model: model, range: range)
                    .id("card-price-valuation")
                    .padding(.bottom, 18)
            } else {
                if model.currentPrice == nil, selection.date == nil, let latest = points.last {
                    CardMarketLatestObservation(point: latest)
                        .padding(.horizontal, 16)
                }
                CardMarketHistoryReadout(selection: selection)
            }
            MarketHistoryChartContent(model: model, hasHistory: !points.isEmpty, isLoading: isLoading,
                                      error: error, direction: direction, range: $range,
                                      selection: selection, requiresAPIKey: requiresAPIKey,
                                      emptyMessage: emptyMessage,
                                      ownership: ownership,
                                      retry: { retryID += 1 })
            if showsDetails {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.currentPrice?.detailAttribution ?? [], id: \.self) { Text($0) }
                        MarketHistoryExplanation(points: points, currentPrice: model.currentPrice)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                } label: {
                    Text("Price details").frame(minHeight: 44)
                }
                .font(.subheadline).padding(.horizontal, 16)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: points, initial: true) { _, newValue in loadedPoints?.wrappedValue = newValue }
        .task(id: MarketHistoryLoadID(request: request, retry: retryID)) { await load() }
        .task(id: runtimes?.runtime(for: request.game)?.catalog?.generation) {
            guard request.requiresCatalogMapping else { return }
            let source = runtimes?.runtime(for: request.game)?.activationSource
            let events = await source?.activationSnapshots()
            retryID += 1
            guard let events else { return }
            for await _ in events {
                guard !Task.isCancelled else { return }
                points = []
                isLoading = true
                retryID += 1
            }
        }
    }

    @MainActor
    private func load() async {
        isLoading = true
        error = nil
        emptyMessage = nil
        requiresAPIKey = false
#if DEBUG && LOCAL_ONLY_SIGNING
        if let state = YuGiOhHistoryDebugView.state, request.game == .yuGiOh {
            points = state == "chart" ? CardMarketHistoryFixture.points : []
            requiresAPIKey = state == "missing-key"
            if state == "empty" { emptyMessage = Self.noMatchingHistory }
            isLoading = false
            CardMarketHistoryFixture.markReady()
            return
        }
#endif
        let resolved = await request.resolvingMarketMapping(in: runtimes)
        guard !Task.isCancelled else { return }
        if loadedIdentity != resolved.historyIdentity {
            points = []
            selection.clear()
            loadedIdentity = resolved.historyIdentity
        }
        let cached = await CardMarketHistoryService.shared.cached(request, runtimes: runtimes)
        guard !Task.isCancelled else { return }
        guard await request.resolvingMarketMapping(in: runtimes) == resolved, !Task.isCancelled else { return }
        if !cached.isEmpty { points = cached }
        defer { if !Task.isCancelled { isLoading = false } }
        if resolved.requiresCatalogMapping, resolved.exactProductID == nil {
            emptyMessage = Self.noMatchingHistory
            return
        }
        guard resolved.canIdentifySealedHistory else { return }
        requiresAPIKey = !PriceVendorCredentials.hasKey
        guard !requiresAPIKey else { return }
        do {
            let result = try await CardMarketHistoryService.shared.history(for: request, runtimes: runtimes)
            try Task.checkCancellation()
            guard await request.resolvingMarketMapping(in: runtimes) == resolved, !Task.isCancelled else { return }
            points = result
            if result.isEmpty { emptyMessage = "No past prices available." }
        } catch is CancellationError { return }
        catch CardMarketHistoryService.HistoryError.noListing {
            guard await request.resolvingMarketMapping(in: runtimes) == resolved, !Task.isCancelled else { return }
            emptyMessage = Self.noMatchingHistory
        }
        catch JustTCGTransport.TransportError.missingCredentials {
            guard !Task.isCancelled else { return }
            requiresAPIKey = true
        }
        catch {
            guard !Task.isCancelled else { return }
            self.error = MarketHistoryChartContent.historyLoadFailure(for: error)
        }
    }

    private static let noMatchingHistory: LocalizedStringResource = "We couldn’t find this version of the card in our price history."
}

private struct CardMarketLatestObservation: View {
    let point: JustTCGHistoryPoint

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(point.p.formatted(.currency(code: "USD")))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
            Text("Last observed by JustTCG · \(Date(timeIntervalSince1970: point.t).formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CardMarketHistoryReadout: View {
    let selection: PriceHistorySelection

    var body: some View {
        if let sample = selection.sample {
            Text("\(sample.amount.formatted(currencyCode: "USD")) · \(sample.priceCaption)")
                .font(.subheadline.monospacedDigit())
                .padding(.horizontal, 16)
        }
    }
}

#if DEBUG && LOCAL_ONLY_SIGNING
/// Read-only, deterministic presentation fixture for the same catalog panel.
/// Uses a real bundled identity and synthetic history, with no provider calls.
struct YuGiOhHistoryDebugView: View {
    @State private var card: IdentifiedCard?
    @State private var edition: PhysicalVariant = .yugiohFirstEdition

    static var state: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let route = args.firstIndex(of: "-ui_debug_route"), args.indices.contains(route + 1),
              args[route + 1] == "YuGiOhHistoryReview",
              let state = args.firstIndex(of: "-ui_debug_state"), args.indices.contains(state + 1) else { return nil }
        return args[state + 1]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Synthetic history · Read-only QA").font(.caption).foregroundStyle(.secondary)
                    if let card {
                        Text(card.name).font(.title2.bold())
                        Text(card.identifier).font(.subheadline)
                        Picker("History edition", selection: $edition) {
                            ForEach(card.variantEvidence.catalogVariants) { Text($0.label).tag($0) }
                        }
                        CardMarketHistoryPanel(request: .init(card: card, variant: edition, printRun: nil))
                            .id(edition.id)
                    }
                }
                .padding(.vertical, 20)
            }
            .navigationTitle("Yu-Gi-Oh! history")
            .task {
                guard let catalog = try? YuGiOhCatalog.bundled.get(),
                      let p = catalog.printingByID.values.first(where: { $0.productID == 21792 }),
                      let resolved = try? YuGiOhCatalogAdapter(catalog: catalog).resolutionForExistingHolding(p.id) else { return }
                edition = p.editions.first?.variant ?? .yugiohFirstEdition
                card = resolved.card
            }
        }
        .foregroundStyle(.primary)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }
}
#endif

/// Loading, empty and filtered-out history are distinct states. Existing
/// samples always remain usable while a refresh runs or fails.
enum MarketHistoryPresentation: Equatable {
    case chart, singlePrice, outsideRange, loading, unavailable, failed, configurationRequired

    init(model: PriceHistoryChartModel, hasHistory: Bool, isLoading: Bool, error: String?,
         requiresAPIKey: Bool = false) {
        if model.samples.count > 1 { self = .chart }
        else if model.samples.first?.isObservation == true { self = .singlePrice }
        else if hasHistory { self = .outsideRange }
        else if requiresAPIKey { self = .configurationRequired }
        else if isLoading { self = .loading }
        else if error != nil { self = .failed }
        else { self = .unavailable }
    }
}

struct MarketHistoryChartContent: View {
    let model: PriceHistoryChartModel
    let hasHistory: Bool
    let isLoading: Bool
    let error: String?
    let direction: CardDetailMovementDirection
    @Binding var range: PortfolioHistoryRange
    let selection: PriceHistorySelection
    var requiresAPIKey: Bool = false
    var emptyMessage: LocalizedStringResource? = nil
    var ownership: PriceHistoryOwnership? = nil
    let retry: () -> Void

    var body: some View {
        let presentation = MarketHistoryPresentation(model: model, hasHistory: hasHistory,
                                                     isLoading: isLoading, error: error,
                                                     requiresAPIKey: requiresAPIKey)
        let resolvedOwnership = ownership.map { value in
            PriceHistoryOwnership(
                since: value.since,
                tint: (value.tintRange == nil || value.tintRange == range) ? value.tint : nil,
                tintRange: value.tintRange
            )
        }
        VStack(alignment: .leading, spacing: 8) {
            switch presentation {
            case .chart:
                PriceHistoryChartView(model: model, currencyCode: "USD", direction: direction, selection: selection,
                                      ownership: resolvedOwnership)
            case .singlePrice:
                if let sample = model.samples.first {
                    VStack(spacing: 4) {
                        Text("Only one historical price is available.").font(.subheadline)
                        Text("\(sample.amount.formatted(currencyCode: model.currencyCode)) · \(sample.priceCaption)")
                            .font(.caption)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .padding(.horizontal, 16)
                }
            case .loading:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading price history…").font(.subheadline)
                }
                .frame(maxWidth: .infinity, minHeight: 64)
                .accessibilityElement(children: .combine)
            case .outsideRange:
                VStack(spacing: 4) {
                    Text("No prices in this period").font(.subheadline)
                    Button("View all history", action: showAllHistory)
                        .foregroundStyle(.tint)
                        .frame(minHeight: 44)
                }
                .frame(maxWidth: .infinity)
            case .unavailable:
                Text(emptyMessage ?? "No price history available.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .padding(.horizontal, 16)
            case .configurationRequired:
                historyKeyExplanation
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 16)
            case .failed:
                VStack(spacing: 4) {
                    Text(error ?? "We couldn’t download price history from JustTCG.")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                    Button("Retry history", action: retry).foregroundStyle(.tint).frame(minHeight: 44)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
            }

            if hasHistory || model.samples.count > 1 {
                CardDetailRangeSelector(selection: range, direction: direction) {
                    range = $0
                }
                if isLoading {
                    ProgressView().controlSize(.mini).accessibilityLabel("Updating price history")
                        .frame(maxWidth: .infinity)
                }
                if requiresAPIKey {
                    historyKeyExplanation
                        .padding(.horizontal, 16)
                } else if !isLoading, let error {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Showing saved price history.").font(.caption)
                        Text(error).font(.caption)
                        Button("Retry history", action: retry).font(.subheadline).foregroundStyle(.tint).frame(minHeight: 44)
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: range) { _, _ in selection.clear() }
    }

    func showAllHistory() {
        range = .all
    }

    static func historyLoadFailure(for error: Error) -> String {
        switch error {
        case let error as URLError where error.code == .notConnectedToInternet:
            String(localized: "You’re offline. Connect to the internet to update price history.")
        case JustTCGTransport.TransportError.budgetReached:
            String(localized: "You’ve used all your price history checks for today.")
        case JustTCGTransport.TransportError.monthlyBudgetReached:
            String(localized: "You’ve used all your price history checks for this month.")
        case JustTCGTransport.TransportError.rateLimited:
            String(localized: "Too many price history checks. Try again later.")
        default:
            String(localized: "We couldn’t download price history from JustTCG.")
        }
    }

    private var historyKeyExplanation: some View {
        Text("To see price history, set up JustTCG in Settings → Pricing.")
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The provider-level account of a missing price, and the support code a
/// screenshot needs, kept behind Why? so the detail page stays clean.
private struct UnpricedReasonWhyButton: View {
    let reason: PricingDiagnosticReason
    let coverageText: String?
    @State private var isShowing = false

    var body: some View {
        Button("Why?") { isShowing = true }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.borderless)
            .popover(isPresented: $isShowing) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(reason.detail)
                    if let coverageText { Text(coverageText) }
                    Text("Code: \(reason.rawValue)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
                .frame(idealWidth: 320)
                .presentationCompactAdaptation(.popover)
            }
    }
}

private struct MarketHistoryExplanation: View {
    let points: [JustTCGHistoryPoint]
    var currentPrice: PriceDisplay? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let currentPrice {
                Text(currentPrice.state() == .current
                    ? "Today uses the current quote shown above."
                    : "Today shows the saved quote.")
            }
            Text("JustTCG history covers this printing, including prices from before you added the card.")
            if let latest = points.last {
                Text("Latest history point · \(Date(timeIntervalSince1970: latest.t).formatted(date: .abbreviated, time: .shortened))")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
enum CardMarketHistoryFixture {
    static func markReady() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-ui_debug_ready_path"),
              arguments.indices.contains(index + 1) else { return }
        try? Data(#"{"marketHistoryReady":true}"#.utf8)
            .write(to: URL(fileURLWithPath: arguments[index + 1]), options: .atomic)
    }

    static var points: [JustTCGHistoryPoint] {
        let today = Calendar(identifier: .gregorian).startOfDay(for: .now)
        return (0..<365).map { (index: Int) -> JustTCGHistoryPoint in
            let trend: Double = 32.0 - Double(index) * 0.018
            let wave: Double = sin(Double(index) / 15.0) * 2.2
            let timestamp = today.addingTimeInterval(Double(index - 364) * 86_400.0).timeIntervalSince1970
            return JustTCGHistoryPoint(p: trend + wave, t: timestamp)
        }
    }
}
#endif

/// When the viewer has owned this card. `tint` colours the owned stretch by
/// the holder's own result; nil keeps the market colour.
struct PriceHistoryOwnership: Equatable {
    let since: Date
    let tint: Color?
    var tintRange: PortfolioHistoryRange? = nil
}

struct PriceHistoryChartView: View {
    let model: PriceHistoryChartModel
    let currencyCode: String
    let direction: CardDetailMovementDirection
    let selection: PriceHistorySelection
    var ownership: PriceHistoryOwnership? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private struct PlotPoint {
        let date: Date
        let amount: Double
        let floor: Double
        let segmentID: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.isPlotRangeFitted && !model.isProviderHistory {
                Text("Fitted to available data")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .accessibilityLabel(
                        "Chart fitted to available data"
                    )
            }

            if model.samples.isEmpty {
                Label("No market history available", systemImage: "chart.xyaxis.line")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 174)
                Text("Historical prices appear here when JustTCG provides data for this exact printing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 32)
            } else if model.samples.count == 1, let sample = model.samples.first {
                CardDetailSinglePricePoint(
                    sample: sample,
                    currencyCode: currencyCode
                )
            } else {
                let yDomain = model.yDomain
                let plot = model.segments.flatMap { segment -> [PlotPoint] in
                    guard segment.samples.count > 1 else { return [] }
                    return segment.samples.map {
                        PlotPoint(date: $0.date, amount: $0.amount.doubleValue,
                                  floor: yDomain.lowerBound, segmentID: segment.id)
                    }
                }
                let marker = ownership.flatMap { model.ownershipMarkerDate(for: $0.since) }
                let split = Self.split(plot, at: marker)
                // Owned for the whole range: the line is all "yours".
                let ownedThroughout = ownership != nil && marker == nil
                    && (ownership?.since ?? .distantFuture) <= (model.samples.first?.date ?? .distantPast)
                let afterColor = (ownedThroughout || marker != nil) ? (ownership?.tint ?? lineColor) : lineColor
                Chart {
                    if let marker {
                        RectangleMark(
                            xStart: .value("Owned from", marker), xEnd: .value("Today", model.plotRangeEnd),
                            yStart: .value("Floor", yDomain.lowerBound), yEnd: .value("Ceiling", yDomain.upperBound)
                        )
                        .foregroundStyle(afterColor.opacity(0.07))
                    }

                    AreaPlot(
                        split.after, x: .value("Date", \.date), yStart: .value("Floor", \.floor),
                        yEnd: .value("Unit price", \.amount), series: .value("Known span area", \.segmentID)
                    )
                    .interpolationMethod(.linear)
                    .foregroundStyle(Self.areaGradient(afterColor))

                    if !split.before.isEmpty {
                        LinePlot(
                            split.before, x: .value("Date", \.date), y: .value("Unit price", \.amount),
                            series: .value("Before ownership", \.segmentID)
                        )
                        .interpolationMethod(.linear)
                        .foregroundStyle(lineColor.opacity(0.38))
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    }

                    LinePlot(
                        split.after, x: .value("Date", \.date), y: .value("Unit price", \.amount),
                        series: .value("Known span", \.segmentID)
                    )
                    .interpolationMethod(.linear)
                    .foregroundStyle(afterColor)
                    .lineStyle(StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))

                    if let marker, let boundary = split.boundary {
                        RuleMark(x: .value("Added", marker))
                            .foregroundStyle(.white.opacity(0.45))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                            .annotation(position: .top, alignment: .center, spacing: 2,
                                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                                Text("Added \(marker.formatted(.dateTime.month(.abbreviated).day()))")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color(white: 0.17), in: Capsule())
                            }
                        PointMark(x: .value("Added", marker), y: .value("Unit price", boundary))
                            .symbol {
                                Circle()
                                    .fill(.white)
                                    .frame(width: 10, height: 10)
                                    .overlay(Circle().stroke(.black, lineWidth: 2))
                            }
                    }

                    if !model.isProviderHistory {
                        ForEach(model.samples) { sample in
                            PointMark(
                                x: .value("Date", sample.date),
                                y: .value("Unit price", sample.amount.doubleValue)
                            )
                            .foregroundStyle(sample.annotationLabel == nil ? lineColor : .orange)
                            .symbolSize(sample.isObservation ? 18 : 0)
                            .annotation(position: .top, alignment: .leading) {
                                if let label = sample.annotationLabel {
                                    Text(label)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                    }
                }
                .chartXScale(domain: model.plotRange)
                .chartYScale(domain: yDomain)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                            .foregroundStyle(.secondary.opacity(0.15))
                        AxisValueLabel {
                            if let amount = value.as(Double.self) {
                                Text(amount.formatted(.currency(code: currencyCode).precision(.fractionLength(2))))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartXAxis(.hidden)
                .chartLegend(.hidden)
                .chartOverlay { proxy in
                    PriceHistoryScrubber(model: model, proxy: proxy, selection: selection)
                }
                .padding(.horizontal, 16)
                .frame(height: dynamicTypeSize.isAccessibilitySize ? 240 : 196)
                .modifier(PriceHistoryChartAccessibility(model: model, currencyCode: currencyCode, selection: selection))
            }

            if let first = model.samples.first?.date,
               let last = model.samples.last?.date {
                HStack {
                    Text(contextLabel(for: first))
                    Spacer()
                    Text(contextLabel(for: last))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: model.samples) { _, _ in selection.clear() }
        .onDisappear { selection.clear() }
    }

    private var lineColor: Color {
        switch direction {
        case .positive: return PortfolioPalette.gain
        case .negative: return PortfolioPalette.loss
        case .flat: return .secondary
        }
    }

    private static func areaGradient(_ color: Color) -> LinearGradient {
        LinearGradient(
            colors: [
                color.opacity(0.20),
                color.opacity(0.07),
                color.opacity(0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// Splits the plotted line at the ownership date, adding an interpolated
    /// point on both sides so the two strokes meet without a gap.
    private static func split(_ plot: [PlotPoint], at marker: Date?)
        -> (before: [PlotPoint], after: [PlotPoint], boundary: Double?) {
        guard let marker else { return ([], plot, nil) }
        var before: [PlotPoint] = []
        var after: [PlotPoint] = []
        var boundary: Double?
        for (index, point) in plot.enumerated() {
            if point.date < marker {
                before.append(PlotPoint(date: point.date, amount: point.amount, floor: point.floor,
                                        segmentID: point.segmentID + "-before"))
                let next = plot.indices.contains(index + 1) ? plot[index + 1] : nil
                if let next, next.segmentID == point.segmentID, next.date >= marker {
                    let span = next.date.timeIntervalSince(point.date)
                    let fraction = span > 0 ? marker.timeIntervalSince(point.date) / span : 0
                    let amount = point.amount + (next.amount - point.amount) * fraction
                    boundary = amount
                    before.append(PlotPoint(date: marker, amount: amount, floor: point.floor,
                                            segmentID: point.segmentID + "-before"))
                    after.append(PlotPoint(date: marker, amount: amount, floor: point.floor,
                                           segmentID: point.segmentID))
                }
            } else {
                after.append(point)
            }
        }
        return (before, after, boundary)
    }

    private func contextLabel(for date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? "today"
            : date.formatted(date: .abbreviated, time: .omitted)
    }
}

private struct PriceHistoryScrubber: View {
    let model: PriceHistoryChartModel
    let proxy: ChartProxy
    let selection: PriceHistorySelection

    var body: some View {
        GeometryReader { geometry in
            if let anchor = proxy.plotFrame {
                let frame = geometry[anchor]
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .overlay {
                        cursor(in: frame)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .gesture(PriceHistoryPanGesture(onChange: { locationX in
                        guard !frame.isEmpty else { return }
                        let x = min(max(locationX - frame.minX, 0), frame.width)
                        guard let date = proxy.value(atX: x, as: Date.self) else { return }
                        let clampedDate = min(max(date, model.plotRangeStart), model.plotRangeEnd)
                        selection.select(at: clampedDate, in: model)
                    }, onEnd: selection.clear))
            }
        }
    }

    @ViewBuilder
    private func cursor(in frame: CGRect) -> some View {
        if let date = selection.date, let x = proxy.position(forX: date) {
            Path { path in
                path.move(to: CGPoint(x: frame.minX + x, y: frame.minY))
                path.addLine(to: CGPoint(x: frame.minX + x, y: frame.maxY))
            }
            .stroke(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        if let sample = selection.sample,
           let point = proxy.position(for: (x: sample.date, y: sample.amount.doubleValue)) {
            Path(ellipseIn: CGRect(x: frame.minX + point.x - 4.5, y: frame.minY + point.y - 4.5,
                                   width: 9, height: 9))
                .fill(.primary)
        }
    }
}

private struct PriceHistoryPanGesture: UIGestureRecognizerRepresentable {
    let onChange: (CGFloat) -> Void
    let onEnd: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            onChange(context.converter.localLocation.x)
        case .ended, .cancelled:
            onEnd()
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            // Yield vertical drags before recognition so the detail can scroll.
            let translation = pan.translation(in: pan.view)
            return abs(translation.x) > abs(translation.y)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            // The scroll view waits for the chart to accept or yield the drag.
            (other.view as? UIScrollView)?.panGestureRecognizer === other
        }
    }
}

private struct PriceHistoryChartAccessibility: ViewModifier {
    let model: PriceHistoryChartModel
    let currencyCode: String
    let selection: PriceHistorySelection

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Unit price history")
            .accessibilityValue(value)
            .accessibilityHint("Drag horizontally to explore historical market prices. Lines connect provider observations.")
            .accessibilityAdjustableAction { direction in
                let index = selection.date.flatMap { date in model.samples.lastIndex(where: { $0.date <= date }) }
                let next = direction == .increment
                    ? min((index ?? -1) + 1, model.samples.count - 1)
                    : max((index ?? model.samples.count) - 1, 0)
                selection.select(at: model.samples[next].date, in: model)
            }
            .accessibilityAction(named: Text("Show current price")) { selection.clear() }
    }

    private var value: String {
        if let sample = selection.sample {
            return "\(sample.amount.formatted(currencyCode: currencyCode)), \(sample.priceCaption)"
        }
        if let date = selection.date {
            return "Not checked, \(date.formatted(date: .abbreviated, time: .omitted))"
        }
        return model.summary
    }
}

private struct CardDetailSinglePricePoint: View {
    let sample: PriceHistorySample
    let currencyCode: String

    var body: some View {
        VStack(alignment: .center, spacing: 8) {
            HStack(spacing: 10) {
                Circle()
                    .fill(sample.kind?.chartLabel == nil ? PortfolioPalette.money : .orange)
                    .frame(width: 9, height: 9)
                Text(sample.amount.formatted(currencyCode: currencyCode))
                    .font(.title2.weight(.semibold).monospacedDigit())
            }
            .frame(maxWidth: .infinity)
            Text(sample.priceCaption)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let annotationLabel = sample.annotationLabel {
                Text(annotationLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            } else if sample.currentPrice != nil {
                Text("Earlier price history isn’t available for this period.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("JustTCG has one price available for this period.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 174)
        .padding(.horizontal, 16)
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("One recorded unit price")
        .accessibilityValue("\(sample.amount.formatted(currencyCode: currencyCode)), \(sample.priceCaption)")
    }
}

struct MovementDetailsView: View {
    let collectionKey: String
    let cardName: String
    let price: PriceDisplay
    @ObservedObject var history: PortfolioHistoryStore
    private let displayedQuantity: Int
    private let marketplaceDestination: TCGplayerLinkBuilder.Destination?

    init(
        card: CollectedCard,
        price: PriceDisplay,
        history: PortfolioHistoryStore,
        quantity: Int? = nil
    ) {
        self.init(
            collectionKey: card.collectionKey,
            cardName: card.name,
            price: price,
            history: history,
            quantity: quantity ?? card.quantity,
            marketplaceDestination: TCGplayerLinkBuilder.destination(for: card)
        )
    }

    init(
        collectionKey: String,
        cardName: String,
        price: PriceDisplay,
        history: PortfolioHistoryStore,
        quantity: Int,
        marketplaceDestination: TCGplayerLinkBuilder.Destination? = nil
    ) {
        self.collectionKey = collectionKey
        self.cardName = cardName
        self.price = price
        self.history = history
        self.displayedQuantity = quantity
        self.marketplaceDestination = marketplaceDestination
    }

    private var state: PortfolioCardMovementState {
        history.movementState(for: collectionKey)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(cardName)
                        .font(.title2.bold())
                    Text("Market movement · \(history.range.rawValue)")
                        .foregroundStyle(.secondary)
                }

                positionSection
                calculationSection
                guidanceSection
                if let marketplaceDestination {
                    CardDetailMarketplaceButton(destination: marketplaceDestination)
                }
            }
            .padding(20)
            .contentWidthLimit(.standard)
        }
        .navigationTitle("Movement Details")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var positionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Current position")
                .font(.headline)
            LabeledContent("Unit price", value: currentUnitPrice)
            LabeledContent("Quantity", value: "\(displayedQuantity)")
            LabeledContent("Holding value", value: currentHoldingValue)
        }
        .font(.subheadline)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var calculationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Selected period")
                .font(.headline)

            switch state {
            case .historyRecording:
                Text("History is being recorded. Movement details will appear after enough portfolio history is available.")
                    .foregroundStyle(.secondary)
            case .noRecordedMarketMovement:
                Text("No recorded market movement for this card during \(history.range.rawValue).")
                    .foregroundStyle(.secondary)
            case let .recorded(detail):
                LabeledContent("Holding impact", value: signed(detail.totalImpact))
                if detail.hasConsistentQuantity,
                   let quantity = detail.affectedQuantities.first {
                    LabeledContent("Cumulative unit movement", value: signed(detail.cumulativeUnitMovement))
                    LabeledContent("Affected quantity", value: "\(quantity)")
                    Text("\(signed(detail.cumulativeUnitMovement)) each × \(quantity) = \(signed(detail.totalImpact))")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(PortfolioPalette.direction(detail.totalImpact))
                } else if detail.affectedQuantities.count > 1 {
                    Text("Different quantities were affected")
                        .foregroundStyle(.secondary)
                    LabeledContent("Cumulative unit movement", value: signed(detail.cumulativeUnitMovement))
                } else {
                    Text("The total is available, but an exact per-card calculation is not.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .font(.subheadline)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var guidanceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Included movement", systemImage: "checkmark.circle")
                .font(.headline)
            Text("Price changes recorded while this card was owned are included. Additions, removals, corrections, newly priced cards, and re-sourced values are excluded.")
                .foregroundStyle(.secondary)
            Text("Per-card figures cover locally observed updates while owned; they do not claim price history from before tracking began.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var currentUnitPrice: String {
        guard let amount = price.amount else { return "Unavailable" }
        return amount.formatted(.currency(code: price.currencyCode))
    }

    private var currentHoldingValue: String {
        guard let amount = price.amount else { return "Unavailable" }
        return (amount * Double(displayedQuantity)).formatted(.currency(code: price.currencyCode))
    }

    private func signed(_ amount: Money) -> String {
        PortfolioHistoryDisplay.signedCurrency(amount)
    }
}

/// Everything needed to restore a removed row without another catalog request.
/// The value safely outlives the deleted SwiftData model.
struct ArtworkAccent: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    var color: Color {
        Color(red: red, green: green, blue: blue)
    }

    /// True when the artwork has no dominant hue worth tinting with.
    var isNeutral: Bool {
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: red, green: green, blue: blue, alpha: 1).getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        return sat < 0.12
    }

    /// A light, readable version of the accent for text on near-black.
    var ink: Color { adjusted(saturation: 0.48...0.62, brightness: 0.96...1.0) }

    /// A dark, saturated version for large background washes.
    var deep: Color { adjusted(saturation: 0.70...0.90, brightness: 0.30...0.40) }

    private func adjusted(saturation: ClosedRange<CGFloat>, brightness: ClosedRange<CGFloat>) -> Color {
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: red, green: green, blue: blue, alpha: 1)
            .getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        // A near-grey sample has no meaningful hue; keep it neutral.
        let s = sat < 0.12 ? sat : min(max(sat, saturation.lowerBound), saturation.upperBound)
        let b = min(max(bri, brightness.lowerBound), brightness.upperBound)
        return Color(hue: hue, saturation: s, brightness: b)
    }
}

enum ArtworkAccentExtractor {
    private static let context = CIContext()
    private static let gridSize = 48
    private static let hueBins = 36

    /// Reduce the artwork to one stable accent outside of `body`.
    ///
    /// Busy, multicoloured art averages to grey, so the accent is the artwork's
    /// dominant hue instead: saturated, reasonably bright pixels vote into hue
    /// bins (weighted by how vivid they are) and the winning neighbourhood's
    /// mean colour is returned. Only genuinely colourless art falls back to the
    /// area average. The card edge and usual border are cropped first.
    static func make(from image: UIImage) -> ArtworkAccent? {
        guard let cgImage = image.cgImage else { return nil }
        let width = CGFloat(cgImage.width), height = CGFloat(cgImage.height)
        let crop = CGRect(x: 0, y: 0, width: width, height: height).insetBy(dx: width * 0.08, dy: height * 0.08)
        guard !crop.isEmpty, let cropped = cgImage.cropping(to: crop.integral) else { return nil }
        if let dominant = dominantHue(in: cropped) { return dominant }
        return areaAverage(of: cropped)
    }

    private static func dominantHue(in image: CGImage) -> ArtworkAccent? {
        let side = gridSize
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drew = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let bitmap = CGContext(data: buffer.baseAddress, width: side, height: side,
                                         bitsPerComponent: 8, bytesPerRow: side * 4,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            bitmap.interpolationQuality = .medium
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drew else { return nil }

        struct Bin { var weight = 0.0, red = 0.0, green = 0.0, blue = 0.0 }
        var bins = [Bin](repeating: Bin(), count: hueBins)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let red = Double(pixels[index]) / 255
            let green = Double(pixels[index + 1]) / 255
            let blue = Double(pixels[index + 2]) / 255
            let maximum = max(red, green, blue), minimum = min(red, green, blue)
            let value = maximum
            let saturation = maximum > 0 ? (maximum - minimum) / maximum : 0
            guard saturation >= 0.3, value >= 0.3 else { continue }
            let delta = maximum - minimum
            var hue: Double
            if maximum == red { hue = (green - blue) / delta }
            else if maximum == green { hue = 2 + (blue - red) / delta }
            else { hue = 4 + (red - green) / delta }
            hue = (hue / 6).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
            let bin = min(Int(hue * Double(hueBins)), hueBins - 1)
            let weight = saturation * value
            bins[bin].weight += weight
            bins[bin].red += red * weight
            bins[bin].green += green * weight
            bins[bin].blue += blue * weight
        }

        // Pick the strongest neighbourhood of three bins so a hue split across
        // a bin edge is not undercounted.
        var best = -1, bestWeight = 0.0
        for center in 0..<hueBins {
            let total = (-1...1).reduce(0.0) { $0 + bins[(center + $1 + hueBins) % hueBins].weight }
            if total > bestWeight { bestWeight = total; best = center }
        }
        // Too little vivid colour to call: let the caller use the average.
        guard best >= 0, bestWeight >= Double(side * side) * 0.02 else { return nil }
        var red = 0.0, green = 0.0, blue = 0.0
        for offset in -1...1 {
            let bin = bins[(best + offset + hueBins) % hueBins]
            red += bin.red; green += bin.green; blue += bin.blue
        }
        return ArtworkAccent(red: red / bestWeight, green: green / bestWeight, blue: blue / bestWeight)
    }

    private static func areaAverage(of image: CGImage) -> ArtworkAccent? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIAreaAverage") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: input.extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return nil }

        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            output,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        return ArtworkAccent(
            red: Double(pixel[0]) / 255,
            green: Double(pixel[1]) / 255,
            blue: Double(pixel[2]) / 255
        )
    }
}

enum ArtworkAccentStore {
    private static let samplingPixelDimension = 128
    private final class Box: NSObject {
        let value: ArtworkAccent

        init(_ value: ArtworkAccent) {
            self.value = value
        }
    }

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 2_000
        return cache
    }()

    /// Projection can reuse a local accent that was already decoded without
    /// doing asynchronous work while it is flattening the collection. Remote
    /// sources still use `accent(localFilename:remoteURL:)` from the tile or
    /// detail task.
    static func cachedAccent(localFilename: String?) -> ArtworkAccent? {
        guard let localFilename, !localFilename.isEmpty else { return nil }
        let key = "local:\(localFilename)" as NSString
        if let cached = cache.object(forKey: key)?.value {
            return cached
        }
        return nil
    }

    /// The image view keeps its existing `AsyncImage` behavior. This companion
    /// task has a separate, keyed color cache so accent extraction happens once
    /// per artwork source and never as part of a SwiftUI body evaluation.
    static func accent(
        localFilename: String?,
        remoteURL: URL?,
        fallbackRemoteURL: URL? = nil
    ) async -> ArtworkAccent? {
        let effectiveLocalFilename = localFilename?.isEmpty == false ? localFilename : nil
        let localKey = effectiveLocalFilename.map { "local:\($0)" }
        var remoteURLs: [URL] = []
        for url in [remoteURL, fallbackRemoteURL].compactMap({ $0 }) {
            guard !remoteURLs.contains(url) else { continue }
            remoteURLs.append(url)
        }
        let remoteKeys = remoteURLs.map { "remote:\($0.absoluteString)" }

        guard localKey != nil || !remoteURLs.isEmpty else {
            return nil
        }

        var cacheKeys = remoteKeys
        if let localKey {
            cacheKeys.insert(localKey, at: 0)
        }
        for cacheKey in cacheKeys {
            if let cached = cache.object(forKey: cacheKey as NSString)?.value {
                return cached
            }
        }

        var selectedImage: UIImage?
        var selectedKey: String?
        let localImage: UIImage? = if let effectiveLocalFilename {
            await Task.detached(priority: .utility) {
                CollectionArtworkStore.image(
                    filename: effectiveLocalFilename,
                    maximumPixelDimension: samplingPixelDimension
                )
            }.value
        } else { nil }
        if let localImage, let localKey {
            selectedImage = localImage
            selectedKey = localKey
        } else {
            for (url, key) in zip(remoteURLs, remoteKeys) {
                if let remoteImage = try? await CatalogImageCache.shared.image(
                    for: url,
                    targetPixelSize: samplingPixelDimension
                ) {
                    selectedImage = remoteImage
                    selectedKey = key
                    break
                }
            }
        }

        guard let selectedImage, let selectedKey else { return nil }
        let accent = await Task.detached(priority: .utility) {
            ArtworkAccentExtractor.make(from: selectedImage)
        }.value
        if let accent {
            cache.setObject(Box(accent), forKey: selectedKey as NSString)
        }
        return accent
    }
}

enum CollectionArtworkStore {
    /// A detail hero is the largest consumer of a local artwork image. Keeping
    /// the stored derivative below this bound still gives a sharp 3x image on
    /// current iPhones while preventing a camera-roll original from becoming a
    /// multi-hundred-megabyte decoded tile cache entry.
    static let maximumPixelDimension = 1_600

    private static var directory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("CollectionArtwork", isDirectory: true)
    }

    /// Decoded artwork, kept in memory because the collection grid asks for it
    /// from inside `body`: every tile pass was re-reading and re-decompressing
    /// the file on the main thread, and scrolling back over a tile paid for it
    /// again. The ordinary `save` call mints a fresh UUID filename for every
    /// write, so an entry can never go stale under its key. Deterministic
    /// fixtures may pass a filename, which replaces that file and clears the
    /// decoded cache before it is read again. It is bounded by decoded bytes,
    /// not entry count, so small accent-sampling copies do not evict tiles.
    private static let imageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    static func filename(
        for collectionKey: String,
        legacyFilename: String?,
        in context: ModelContext
    ) -> String? {
        do {
            let rows = try context.fetch(
                FetchDescriptor<LocalArtworkOverride>(
                    predicate: #Predicate { $0.collectionKey == collectionKey },
                    sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
                )
            )
            if let row = rows.first {
                return row.filename.isEmpty ? nil : row.filename
            }
            // Legacy values remain readable until launch migration has moved
            // them. Do not cache that fallback because the synced bridge field
            // can be cleared by the caller during the same session.
            if let legacyFilename, !legacyFilename.isEmpty { return legacyFilename }
            return nil
        } catch {
            return legacyFilename
        }
    }

    static func set(filename: String?, for collectionKey: String, in context: ModelContext,
                    suppressLegacyFallback: Bool = false) throws {
        let rows = try context.fetch(
            FetchDescriptor<LocalArtworkOverride>(
                predicate: #Predicate { $0.collectionKey == collectionKey }
            )
        )
        if let filename, !filename.isEmpty {
            let override = rows.first ?? LocalArtworkOverride(collectionKey: collectionKey, filename: filename)
            override.filename = filename
            override.updatedAt = .now
            if rows.isEmpty { context.insert(override) }
        } else if suppressLegacyFallback {
            let override = rows.first ?? LocalArtworkOverride(collectionKey: collectionKey, filename: "")
            override.filename = ""
            override.updatedAt = .now
            if rows.isEmpty { context.insert(override) }
        } else {
            for row in rows { context.delete(row) }
        }
    }

    /// Move legacy synced filenames into the local mapping before any screen
    /// reads them. The old model field remains in the schema only so existing
    /// stores can migrate safely; it is cleared after the local copy exists.
    static func migrateLegacyMappings(in context: ModelContext) throws {
        var legacyDescriptor = FetchDescriptor<CollectedCard>(
            predicate: #Predicate { $0.userArtworkFilename != nil }
        )
        legacyDescriptor.sortBy = [
            SortDescriptor(\CollectedCard.collectionKey, order: .forward),
            SortDescriptor(\CollectedCard.dateAdded, order: .forward)
        ]
        let legacyCards = try context.fetch(legacyDescriptor)
            .filter { $0.userArtworkFilename?.isEmpty == false }
            .sorted {
                if $0.collectionKey != $1.collectionKey { return $0.collectionKey < $1.collectionKey }
                if $0.dateAdded != $1.dateAdded { return $0.dateAdded < $1.dateAdded }
                return ($0.userArtworkFilename ?? "") < ($1.userArtworkFilename ?? "")
            }
        guard !legacyCards.isEmpty else { return }

        let overrides = try context.fetch(FetchDescriptor<LocalArtworkOverride>())
        var keysWithOverrides = Set(overrides.map(\.collectionKey))

        var changed = false
        for card in legacyCards {
            guard CollectionStore(context: context).permitsSyncedMetadataWrite(for: card) else { continue }
            if !keysWithOverrides.contains(card.collectionKey),
               let filename = card.userArtworkFilename,
               !filename.isEmpty {
                context.insert(LocalArtworkOverride(collectionKey: card.collectionKey, filename: filename))
                keysWithOverrides.insert(card.collectionKey)
            }
            card.userArtworkFilename = nil
            changed = true
        }
        guard changed else { return }
        try CollectionStore(context: context).validatePendingGameWrites()
        try context.save()
    }

    static func save(_ data: Data, filename requestedFilename: String? = nil) -> String? {
        let filename = requestedFilename ?? (UUID().uuidString + ".image")
        guard !filename.isEmpty,
              filename != ".",
              filename != "..",
              URL(fileURLWithPath: filename).lastPathComponent == filename,
              let normalized = normalizedData(from: data),
              let directory else { return nil }
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try normalized.write(to: directory.appendingPathComponent(filename), options: .atomic)
            if requestedFilename != nil { imageCache.removeAllObjects() }
            return filename
        } catch {
            return nil
        }
    }

    static func image(
        filename: String?,
        maximumPixelDimension: Int = Self.maximumPixelDimension
    ) -> UIImage? {
        guard let filename, let directory else { return nil }
        let targetPixelSize = min(max(maximumPixelDimension, 1), Self.maximumPixelDimension)
        let cacheKey = "\(filename)#pixel=\(targetPixelSize)" as NSString
        if let cached = imageCache.object(forKey: cacheKey) { return cached }
        let fileURL = directory.appendingPathComponent(filename)
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
              let image = downsampledImage(
                from: source,
                targetPixelSize: targetPixelSize
              ) else { return nil }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height }
            ?? max(Int(image.size.width * image.scale * image.size.height * image.scale * 4), 1)
        imageCache.setObject(image, forKey: cacheKey, cost: cost)
        return image
    }

    private static func normalizedData(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = downsampledImage(from: source) else { return nil }
        return image.pngData()
    }

    private static func downsampledImage(
        from source: CGImageSource,
        targetPixelSize: Int = maximumPixelDimension
    ) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else { return nil }
        return UIImage(cgImage: image)
    }

    static func remove(filename: String?) {
        guard let filename, let directory else { return }
        // The cache is keyed by derivative size. Removing all derivatives for
        // one filename keeps an arbitrary caller-provided size from surviving
        // after the backing file is deleted.
        imageCache.removeAllObjects()
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename))
    }

    /// A partial quantity correction can legitimately map two collection keys
    /// to the same local image. Delete the file only after the row being changed
    /// has been saved and no live or restorable position points at it.
    @discardableResult
    static func removeIfUnreferenced(_ filename: String?, in context: ModelContext) -> Bool {
        guard let filename, !filename.isEmpty else { return true }
        do {
            let references = try context.fetchCount(
                FetchDescriptor<LocalArtworkOverride>(
                    predicate: #Predicate { $0.filename == filename }
                )
            )
            let legacyReferences = try context.fetchCount(
                FetchDescriptor<CollectedCard>(
                    predicate: #Predicate { $0.userArtworkFilename == filename }
                )
            )
            guard references == 0, legacyReferences == 0 else { return true }
            let removed = CollectionActivityKind.removed.rawValue
            let cutoff = Date.now.addingTimeInterval(-CollectionActivity.restoreWindow)
            let recentRemovals = try context.fetch(FetchDescriptor<CollectionActivity>(
                predicate: #Predicate { $0.kindRaw == removed && $0.occurredAt >= cutoff }
            ))
            let decoder = JSONDecoder()
            guard !recentRemovals.contains(where: {
                ArtworkOrphanSweep.removalArtworkFilename(in: $0, decoder: decoder) == filename
            }) else { return true }
            remove(filename: filename)
            return true
        } catch {
            // Keeping an orphan is safer than deleting a file while a reference
            // may still exist. Rekey cleanup retries this after a later save.
            return false
        }
    }

    /// Enumerates the artwork directory without holding the collection writer.
    static func agedFilenames(olderThan cutoff: Date) -> Set<String> {
        guard let directory,
              let urls = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else { return [] }
        return Set(urls.compactMap { url in
            guard let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .contentModificationDateKey]
            ),
                  values.isRegularFile == true,
                  let modifiedAt = values.contentModificationDate,
                  modifiedAt < cutoff else { return nil }
            return url.lastPathComponent
        })
    }

    /// Removes a previously validated set of candidates after the model write
    /// has released `CollectionWriteSerializer`.
    @discardableResult
    static func removeFiles(named filenames: Set<String>) -> Int {
        guard let directory, !filenames.isEmpty else { return 0 }
        imageCache.removeAllObjects()
        return filenames.reduce(into: 0) { removed, filename in
            guard !filename.isEmpty,
                  filename != ".",
                  filename != "..",
                  URL(fileURLWithPath: filename).lastPathComponent == filename else { return }
            do {
                try FileManager.default.removeItem(at: directory.appendingPathComponent(filename))
                removed += 1
            } catch {
                // A failed deletion is safe and will be retried by the next
                // store-ready sweep.
            }
        }
    }
}

extension CollectionShareSheet {
    /// The same finishes the detail hero animates; a still pose stands in for
    /// the live sheen in the shared image.
    static func showsFinishSheen(for card: CollectedCard) -> Bool {
        guard card.itemKind == .rawCard,
              let variant = card.variant,
              let resolution = card.variantResolution,
              resolution != .catalogSilent,
              resolution != .imported else { return false }
        return [PhysicalVariant.holo.id, PhysicalVariant.reverse.id, PhysicalVariant.foil.id].contains(variant.id)
    }
}
