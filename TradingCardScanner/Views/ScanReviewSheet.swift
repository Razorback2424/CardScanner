import SwiftUI

/// The way back into one record without leaving the session.
///
/// There is no "Add to Collection" button here because the card is already in
/// the collection — that decision was made the moment identity and variant were
/// both known. This sheet exists for the rarer, more useful question: is the
/// variant right, and what is it worth.
struct ScanReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: ScannerViewModel
    @Environment(\.sharedBrowseCatalog) private var browseCatalog
    @Environment(\.cardGameRuntimes) private var runtimes

    let scan: RecentScan
    let onCorrect: (PhysicalVariant) async -> ScanCorrectionOutcome
    let onDelete: () async -> Bool

    @State private var variant: PhysicalVariant?
    @State private var resolution: VariantResolution
    @State private var isConfirmingDelete = false
    @State private var isUndoing = false
    @State private var undoFailed = false
    @State private var correctionFailure: String?
    @State private var isUpdatingCorrection = false
    @State private var isReportingVariant = false
    @State private var didReportVariant = false
    @State private var isFixingMatch = false
    @State private var didReplaceCard = false
    @State private var marketDestination: TCGplayerLinkBuilder.Destination?

    init(
        scan: RecentScan,
        onCorrect: @escaping (PhysicalVariant) async -> ScanCorrectionOutcome,
        onDelete: @escaping () async -> Bool
    ) {
        self.scan = scan
        self.onCorrect = onCorrect
        self.onDelete = onDelete
        _variant = State(initialValue: scan.resolved.variant)
        _resolution = State(initialValue: scan.resolved.resolution)
        _marketDestination = State(initialValue: TCGplayerLinkBuilder.destination(
            for: scan.card, variant: scan.resolved.variant, pokemonPrintRun: scan.pokemonPrintRun))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    let artwork = CatalogCardArtworkSource(identifiedCard: scan.card,
                        thumbnailURL: scan.thumbnailURL, imageURL: scan.displayImageURL,
                        prefersFullSize: true, marketProductID: marketDestination?.productID)
                    Group {
                        if artwork.primaryURL != nil {
                            CatalogCachedImage(url: artwork.primaryURL, fallbacks: artwork.fallbacks)
                                .clipShape(PrintedCardShape())
                                .aspectRatio(0.727, contentMode: .fit)
                        } else {
                            ContentUnavailableView("Image unavailable", systemImage: "photo")
                                .frame(height: 380)
                        }
                    }
                    .frame(maxHeight: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    identity
                    if canFixMatch {
                        Button("Not this card?", systemImage: "arrow.triangle.2.circlepath") {
                            isFixingMatch = true
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .disabled(isUpdatingCorrection)
                        .accessibilityHint("Search for the right card and swap it in")
                        .accessibilityIdentifier("scan-fix-match")
                    }
                    if scan.subject.slab == nil {
                        variantSection
                        if canReportVariant {
                            Button("Not listed? Report a different variant", systemImage: "questionmark.diamond") {
                                isReportingVariant = true
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                            .disabled(isUpdatingCorrection)
                            .accessibilityIdentifier("scan-report-variant")
                        }
                    }
                    scanPrice
                    if let marketDestination {
                        CardDetailMarketplaceButton(destination: marketDestination)
                    }

                    if let correctionFailure {
                        Label(correctionFailure, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel("Correction error: \(correctionFailure)")
                    }

                }
                .padding(20)
                .contentWidthLimit(.standard)
            }
            .disabled(isUndoing)
            .interactiveDismissDisabled(isUndoing)
            .alert("Couldn’t Undo Scan", isPresented: $undoFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check your collection before trying again.")
            }
            .task(id: variant?.id) {
                // A checklist-resolved card carries no market handle; recover
                // the exact product so the price can be checked and pictured.
                marketDestination = TCGplayerLinkBuilder.destination(
                    for: scan.card, variant: variant, pokemonPrintRun: scan.pokemonPrintRun)
                guard marketDestination == nil else { return }
                let recovered = await PokemonMarketProductRecovery.shared.destination(
                    for: scan.card, variant: variant, pokemonPrintRun: scan.pokemonPrintRun)
                guard !Task.isCancelled else { return }
                marketDestination = recovered
            }
            .navigationTitle("Scanned")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .destructiveAction) {
                    Button(role: .destructive) {
                        isConfirmingDelete = true
                    } label: {
                        Label("Undo Scan", systemImage: "arrow.uturn.backward")
                    }
                    .disabled(isUpdatingCorrection || isUndoing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(isUndoing)
                }
            }
            .sheet(isPresented: $isFixingMatch, onDismiss: {
                // This sheet shows the card it opened with; after a swap the
                // receipt and thumbnail show the new card instead.
                if didReplaceCard { dismiss() }
            }) {
                if let browseCatalog {
                    CardCorrectionPicker(catalog: browseCatalog,
                                         request: .replacing(currentScan, runtimes: runtimes)) { pick in
                        let outcome = await model.replace(scanID: scan.id, with: pick.details,
                            variant: pick.variant, pokemonPrintRun: pick.printRun)
                        switch outcome {
                        case .saved:
                            didReplaceCard = true
                            return nil
                        case .sourceMissing:
                            return ScanCorrectionOutcome.sourceMissing.failureMessage
                        case .failed:
                            return "Couldn't change card. Try again."
                        }
                    }
                }
            }
            .sheet(isPresented: $isReportingVariant, onDismiss: {
                if didReportVariant { dismiss() }
            }) {
                UnverifiedReportForm(mode: .knownCard(baseProviderID: scan.card.providerID, cardName: scan.card.name),
                                     allowsQuantity: false) { report, _ in
                    let failure = await model.reportDifferentVariant(scanID: scan.id, report: report)
                    if failure == nil { didReportVariant = true }
                    return failure
                }
            }
            .confirmationDialog(
                "Undo this scan?",
                isPresented: $isConfirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Undo Scan", role: .destructive) {
                    guard !isUpdatingCorrection, !isUndoing else { return }
                    isUndoing = true
                    Task { @MainActor in
                        defer { isUndoing = false }
                        if await onDelete() {
                            dismiss()
                        } else {
                            undoFailed = true
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    /// Moving the copy needs its own acquisition; a duplicate-copy receipt
    /// without one keeps using the ordinary finish correction.
    private var canReportVariant: Bool {
        UnverifiedReportsFeature.isEnabled && scan.card.game == .pokemon && scan.mutation.activityID != nil
    }

    /// Slabs are left out of version 1: their cert, label and graded quote
    /// make a swap much harder to get right. Remove and rescan instead.
    private var canFixMatch: Bool {
        scan.subject.slab == nil && browseCatalog != nil
            && model.sessionScans.contains { $0.id == scan.id }
    }

    private var currentScan: RecentScan {
        model.sessionScans.first(where: { $0.id == scan.id }) ?? scan
    }

    private var identity: some View {
        VStack(spacing: 6) {
            Text(scan.card.name)
                .font(.title2.bold())
                .multilineTextAlignment(.center)

            Text(scan.displaySetName)
                .foregroundStyle(.secondary)

            Text(scan.displayIdentifier)
                .font(.headline.monospacedDigit())

            if let slab = scan.subject.slab {
                Text(slab.grade.display(company: slab.company))
                    .font(.subheadline.weight(.semibold))
                if let certificationNumber = slab.certificationNumber {
                    Text("Cert \(certificationNumber)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let printRun = scan.pokemonPrintRun {
                Text(printRun.label)
                    .font(.subheadline.weight(.semibold))
            }

            if let rarity = scan.card.rarity {
                Text(rarity)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var variantSection: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Finish")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                // Identity and finish are two different facts with two different
                // sources, so the record says where each one came from.
                Text(resolution.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if scan.options.count > 1 {
                Picker("Finish", selection: Binding<PhysicalVariant?>(
                    get: { variant },
                    set: { newValue in
                        guard let newValue,
                              newValue != variant,
                              !isUpdatingCorrection, !isUndoing else { return }
                        isUpdatingCorrection = true
                        Task { @MainActor in
                            let outcome = await onCorrect(newValue)
                            isUpdatingCorrection = false
                            guard case .saved = outcome else {
                                correctionFailure = outcome.failureMessage
                                return
                            }
                            correctionFailure = nil
                            variant = newValue
                            resolution = .userConfirmed
                        }
                    }
                )) {
                    ForEach(scan.options) { option in
                        Text(option.label).tag(Optional(option))
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isUpdatingCorrection)
                if isUpdatingCorrection {
                    ProgressView("Saving correction…")
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack {
                    Text(variant?.label ?? "Unknown finish")
                        .font(.body.weight(.medium))
                    Spacer()
                }
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
    }

    private var scanPrice: some View {
        let latest = currentScan
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label("Unit price", systemImage: "tag")
                    .font(.headline)
                Spacer(minLength: 12)
                ScanPriceValue(lookup: latest.price, style: .review,
                    isGradedPricePending: latest.isGradedPricePending,
                    isPricePending: latest.isPricePending, isGraded: latest.subject.slab != nil,
                    onDevicePrice: latest.displayedOnDevicePrice)
            }

            if latest.isGradedPricePending || latest.isPricePending {
                Text("Your card is saved. The price check is still in progress.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                switch latest.price {
                case let .price(price):
                    if let sourceUpdatedAt = price.sourceUpdatedAt {
                        Text("\(price.source.label) · price data as of \(sourceUpdatedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(price.source.label) · received \(price.fetchedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case let .unavailable(source):
                    Text(source == nil
                        ? "Your card is saved. A price check could not be completed."
                        : "No price was returned for this printing and finish.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
    }
}

/// The complete history for one visit to the scanner. The camera keeps only a
/// compact five-card rail; this sheet is deliberately fed by the uncapped
/// session projection so older successful scans remain correctable and undoable.
struct ScanSessionReviewSheet: View {
    @EnvironmentObject private var model: ScannerViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedScan: RecentScan?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    sessionSummary
                }

                Section("This session") {
                    ForEach(model.sessionScans) { scan in
                        Button {
                            selectedScan = scan
                        } label: {
                            SessionScanRow(scan: scan)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Undo", role: .destructive) {
                                Task { @MainActor in
                                    _ = await model.undoScan(scanID: scan.id)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Review session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $selectedScan) { scan in
                ScanReviewSheet(
                    scan: scan,
                    onCorrect: { variant in
                        await model.correct(scanID: scan.id, to: variant)
                    },
                    onDelete: {
                        await model.undoScan(scanID: scan.id)
                    }
                )
            }
        }
    }

    private var sessionSummary: some View {
        let value = model.sessionKnownValue
        let knownValue = value.total
        let unpricedCount = model.sessionScans.count - value.pricedCount

        return VStack(alignment: .leading, spacing: 4) {
            Text("\(model.sessionScans.count) card\(model.sessionScans.count == 1 ? "" : "s") added")
                .font(.headline)
            if unpricedCount == model.sessionScans.count, !model.sessionScans.isEmpty {
                Text("Value unavailable")
                    .foregroundStyle(.secondary)
            } else {
                Text("\(knownValue.formatted()) known value\(unpricedCount > 0 ? " · \(unpricedCount) unpriced" : "")")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct SessionScanRow: View {
    let scan: RecentScan

    private var variantLabel: String {
        if let slab = scan.subject.slab {
            return slab.grade.display(company: slab.company)
        }
        return [
            scan.pokemonPrintRun?.label,
            scan.card.finishAndTreatmentDisplayLabel(for: scan.resolved.variant)
        ]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            CardThumbnail(artwork: scan.artwork(prefersFullSize: false), width: 42)

            VStack(alignment: .leading, spacing: 3) {
                Text(scan.card.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(scan.displayIdentifier)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(variantLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)
            ScanPriceValue(lookup: scan.price, style: .review,
                isGradedPricePending: scan.isGradedPricePending,
                isPricePending: scan.isPricePending, isGraded: scan.subject.slab != nil,
                onDevicePrice: scan.displayedOnDevicePrice)
                .scaleEffect(0.72, anchor: .trailing)
                .fixedSize(horizontal: true, vertical: false)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(scan.card.name), \(scan.displayIdentifier)")
    }
}
