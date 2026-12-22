import SwiftData
import SwiftUI

/// Loads the graded variants of one card.
@MainActor
final class GradedVariantModel: ObservableObject {
    @Published private(set) var variants: [GradedVariant] = []
    @Published private(set) var isLoading = false
    @Published private(set) var canRetry = false
    @Published var errorMessage: String?

    private let client: JustTCGV2GradedClient
    /// Nil keeps the live production gate; tests can avoid OS credential state.
    private let credentialsAvailable: Bool?

    init(transport: JustTCGTransport, credentialsAvailable: Bool? = nil) {
        self.client = JustTCGV2GradedClient(transport: transport,
            magicCardLoader: JustTCGV2GradedClient.loadMagicCard)
        self.credentialsAvailable = credentialsAvailable
    }

    var isConfigured: Bool { credentialsAvailable ?? PriceVendorCredentials.hasKey }

    /// Grouped grader-first, which is also how the picker navigates: choosing a
    /// grader then a grade keeps each screen to a handful of 44pt rows rather
    /// than presenting a hundred permutations in one dialog.
    var byCompany: [(company: GradingCompany, variants: [GradedVariant])] {
        Dictionary(grouping: variants, by: \.company)
            .map { (company: $0.key, variants: $0.value.sorted(by: Self.gradeOrder)) }
            .sorted { $0.company.label < $1.company.label }
    }

    /// Highest numeric grade first; non-numeric labels such as Authentic sort to
    /// the end rather than being treated as a zero.
    private static func gradeOrder(_ lhs: GradedVariant, _ rhs: GradedVariant) -> Bool {
        switch (lhs.grade.value.flatMap(Double.init), rhs.grade.value.flatMap(Double.init)) {
        case let (left?, right?): return left > right
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return lhs.displayName < rhs.displayName
        }
    }

    func load(identity: GradedCardIdentity, game: CardGame) async {
        guard isConfigured, !isLoading else { return }
        isLoading = true
        canRetry = false
        errorMessage = nil
        defer { isLoading = false }
        do {
            let result = try await client.lookup(identity: identity, game: game)
            try Task.checkCancellation()
            switch result {
            case let .matched(values):
                variants = values
                errorMessage = nil
            case .cardFoundWithoutGradedVariants:
                variants = []
                errorMessage = "No graded prices are published for this card yet."
            case .noProductMatch:
                variants = []
                errorMessage = "Couldn't find this card at the pricing vendor."
            case .incompleteSearch:
                variants = []
                errorMessage = "The pricing search is incomplete. Try again later."
                canRetry = true
            case .localIdentityUnresolved:
                variants = []
                errorMessage = "Confirm the card’s set and print run before checking graded prices."
            }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = SealedBrowseModel.message(for: error)
            canRetry = true
        }
    }
}

/// Every grade each grader actually issues, independent of what the market
/// has listed. The vendor only publishes a slab after that exact slab has
/// sold, so its list can never be the menu: a PSA 10 with no recorded sale is
/// still a PSA 10. Scales checked 2026-12-17 against CGC's and TAG's published
/// scales and GemRate's per-grader grade catalog (PSA, Beckett, BCCG, SGC).
enum GradedGradeScale {
    static let companies: [GradingCompany] = [.psa, .cgc, .bgs, .sgc, .tag, .bvg, .bccg]

    static func grades(for company: GradingCompany) -> [CardGrade] {
        let authentic = CardGrade(value: nil, label: "Authentic")
        switch company {
        case .psa:
            // Half grades 1.5–8.5; PSA deliberately issues no 9.5.
            return [grade("10")] + ladder(from: 9, halvesBelow: 9) + [authentic]
        case .bgs:
            return [grade("10", "Black Label"), grade("10", "Pristine")] + ladder(from: 9.5, halvesBelow: 10)
        case .bvg:
            // Beckett's vintage line shares the BGS scale; Black Label is a
            // subgrade designation of modern BGS slabs.
            return [grade("10", "Pristine")] + ladder(from: 9.5, halvesBelow: 10)
        case .cgc:
            // Perfect 10 is retired but keeps its status on existing slabs.
            return [grade("10", "Perfect"), grade("10", "Pristine"), grade("10")]
                + ladder(from: 9.5, halvesBelow: 10)
                + [authentic, CardGrade(value: nil, label: "Authentic Altered")]
        case .sgc:
            return [grade("10", "Pristine"), grade("10")] + ladder(from: 9.5, halvesBelow: 10) + [authentic]
        case .tag:
            // Half points except between 9 and 10; Pristine is the 990–1000
            // score band within grade 10.
            return [grade("10", "Pristine"), grade("10")] + ladder(from: 9, halvesBelow: 9)
        case .bccg:
            // Whole grades 5–10 only, with no Pristine or Black tier.
            return stride(from: 10, through: 5, by: -1).map { grade(String($0)) }
        }
    }

    private static func grade(_ value: String, _ label: String? = nil) -> CardGrade {
        CardGrade(value: value, label: label)
    }

    /// Descending from `top` to 1, with half steps only below `halvesBelow`.
    private static func ladder(from top: Double, halvesBelow: Double) -> [CardGrade] {
        stride(from: top, through: 1, by: -0.5).compactMap { value in
            let whole = value == value.rounded()
            guard whole || value < halvesBelow else { return nil }
            return grade(whole ? String(Int(value)) : String(value))
        }
    }
}

/// Grader, then grade. Both lists are local, so they appear immediately; the
/// market lookup only decorates grades it can price.
struct GradedVariantPickerView: View {
    let card: IdentifiedCard
    let setReleaseOrder: Int?
    let pokemonPrintRun: PokemonPrintRun?
    let finishes: [PhysicalVariant]

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: GradedVariantModel
    @State private var retry = 0
    @State private var finish: PhysicalVariant?

    init(
        card: IdentifiedCard,
        setReleaseOrder: Int?,
        pokemonPrintRun: PokemonPrintRun? = nil,
        finishes: [PhysicalVariant] = [],
        selectedFinish: PhysicalVariant? = nil,
        transport: JustTCGTransport
    ) {
        self.card = card
        self.setReleaseOrder = setReleaseOrder
        self.pokemonPrintRun = pokemonPrintRun
        self.finishes = finishes
        _finish = State(initialValue: selectedFinish ?? finishes.first)
        _model = StateObject(wrappedValue: GradedVariantModel(transport: transport))
    }

    var body: some View {
        NavigationStack {
            List {
                if finishes.count > 1 {
                    Section {
                        Picker("Finish", selection: $finish) {
                            ForEach(finishes, id: \.self) { Text($0.label).tag(Optional($0)) }
                        }
                    }
                }
                Section {
                    ForEach(GradedGradeScale.companies, id: \.self) { company in
                        NavigationLink(company.label) { gradeList(for: company) }
                            .frame(minHeight: 44)
                    }
                } header: {
                    Text("Grader")
                } footer: {
                    marketStatus
                }
            }
            .navigationTitle("Add Graded Copy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task(id: retry) {
                await model.load(
                    identity: GradedCardIdentity(card, pokemonPrintRun: pokemonPrintRun),
                    game: card.game
                )
            }
        }
    }

    @ViewBuilder
    private var marketStatus: some View {
        if !model.isConfigured {
            Text("Add a pricing API key in Settings to see graded prices. You can still add slabs.")
        } else if model.isLoading {
            Text("Checking graded sales…")
        } else if model.canRetry, let message = model.errorMessage {
            VStack(alignment: .leading, spacing: 6) {
                Text(message)
                Button("Retry") { retry += 1 }.font(.footnote.weight(.semibold))
            }
        }
    }

    private func gradeList(for company: GradingCompany) -> some View {
        GradedGradeListView(model: model, company: company, card: card, finish: finish,
            setReleaseOrder: setReleaseOrder, pokemonPrintRun: pokemonPrintRun, onAdded: { dismiss() })
    }
}

/// Observes the market lookup itself, so a price that arrives after the user
/// opened this list appears in place.
struct GradedGradeListView: View {
    @ObservedObject var model: GradedVariantModel
    let company: GradingCompany
    let card: IdentifiedCard
    let finish: PhysicalVariant?
    let setReleaseOrder: Int?
    let pokemonPrintRun: PokemonPrintRun?
    let onAdded: () -> Void

    var body: some View {
        List {
            Section {
                ForEach(GradedGradeScale.grades(for: company), id: \.self) { grade in
                    let choice = choice(grade: grade)
                    NavigationLink {
                        GradedSlabConfirmationView(
                            card: card, choice: choice, setReleaseOrder: setReleaseOrder,
                            pokemonPrintRun: pokemonPrintRun, onAdded: { _ in onAdded() }
                        )
                    } label: {
                        gradeRow(choice)
                    }
                }
            } footer: {
                Text("Prices come from recorded sales of that exact slab. Grades without a recent sale can still be added and are priced once one is recorded.")
            }
        }
        .navigationTitle(company.label)
        .navigationBarTitleDisplayMode(.inline)
    }

    static func choice(
        for card: IdentifiedCard,
        company: GradingCompany,
        grade: CardGrade,
        finish: PhysicalVariant?,
        pokemonPrintRun: PokemonPrintRun?,
        variants: [GradedVariant]
    ) -> GradedSlabChoice {
        let slab = GradedSlabEvidence(
            company: company, grade: grade, certificationNumber: nil,
            labelCardText: [], printedFinish: finish, printedPrintRun: pokemonPrintRun
        )
        let identity = GradedCardIdentity(
            name: card.name, setName: card.setName, collectorNumber: card.cardNumber,
            catalogID: card.providerID, pokemonPrintRun: pokemonPrintRun, finish: finish
        )
        let isJapanese = identity.vendorGame(for: card.game) == .pokemonJapan
        let variant = ScannedGradedResolver.matchingVariant(
            in: variants, for: slab, finish: finish,
            printRun: pokemonPrintRun, isJapanese: isJapanese, catalogID: card.providerID
        )
        return GradedSlabChoice(company: company, grade: grade, finish: finish, variant: variant)
    }

    private func choice(grade: CardGrade) -> GradedSlabChoice {
        Self.choice(
            for: card, company: company, grade: grade, finish: finish,
            pokemonPrintRun: pokemonPrintRun, variants: model.variants
        )
    }

    private func gradeRow(_ choice: GradedSlabChoice) -> some View {
        HStack {
            Text(choice.displayName)
            Spacer()
            if let price = choice.variant?.marketPriceUSD {
                Text(price, format: .currency(code: "USD"))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else if let last = choice.lastSale {
                Text("Last sale \(last.amount.formatted(.currency(code: "USD")))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if model.isLoading {
                ProgressView().controlSize(.small)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

/// What the user picked: always a grader and grade, plus the market's exact
/// slab when one is listed for this finish.
struct GradedSlabChoice: Hashable {
    let company: GradingCompany
    let grade: CardGrade
    let finish: PhysicalVariant?
    let variant: GradedVariant?

    var displayName: String { variant?.displayName ?? grade.display(company: company) }

    /// An expired graded quote keeps its last sale. It is shown as a dated
    /// sale, never as the current market price, and never enters a total.
    var lastSale: (amount: Double, date: Date?)? {
        guard variant?.marketPriceUSD == nil, let lifecycle = variant?.quoteLifecycle,
              let amount = lifecycle.lastPrice else { return nil }
        return (amount, lifecycle.lastSaleAt)
    }
}

/// The last step: review the price, optionally record a certificate, add.
struct GradedSlabConfirmationView: View {
    let card: IdentifiedCard
    let choice: GradedSlabChoice
    let setReleaseOrder: Int?
    let pokemonPrintRun: PokemonPrintRun?
    let onAdded: (String) -> Void

    @Environment(\.modelContext) private var modelContext
    @State private var certificationNumber = ""
    @State private var addFailure: String?
    @State private var isAdding = false

    init(
        card: IdentifiedCard,
        choice: GradedSlabChoice,
        setReleaseOrder: Int?,
        pokemonPrintRun: PokemonPrintRun? = nil,
        onAdded: @escaping (String) -> Void
    ) {
        self.card = card
        self.choice = choice
        self.setReleaseOrder = setReleaseOrder
        self.pokemonPrintRun = pokemonPrintRun
        self.onAdded = onAdded
    }

    init(
        card: IdentifiedCard,
        variant: GradedVariant,
        setReleaseOrder: Int?,
        pokemonPrintRun: PokemonPrintRun? = nil,
        onAdded: @escaping (String) -> Void
    ) {
        self.init(card: card, choice: GradedSlabChoice(company: variant.company, grade: variant.grade,
            finish: nil, variant: variant), setReleaseOrder: setReleaseOrder,
            pokemonPrintRun: pokemonPrintRun, onAdded: onAdded)
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Card", value: card.name)
                LabeledContent("Grade", value: choice.displayName)
                if let printing = choice.variant?.printing ?? choice.finish?.label {
                    LabeledContent("Printed finish", value: printing)
                }
                if let price = choice.variant?.marketPriceUSD {
                    LabeledContent("Market price") {
                        Text(price, format: .currency(code: "USD")).monospacedDigit()
                    }
                    if let updatedAt = choice.variant?.updatedAt {
                        LabeledContent(
                            "Price as of",
                            value: updatedAt.formatted(date: .abbreviated, time: .shortened)
                        )
                    }
                } else if let last = choice.lastSale {
                    LabeledContent("Last sale") {
                        Text(last.amount, format: .currency(code: "USD")).monospacedDigit()
                    }
                    if let date = last.date {
                        LabeledContent("Sold", value: date.formatted(date: .abbreviated, time: .omitted))
                    }
                } else {
                    LabeledContent("Market price", value: "No recent sales")
                }
            } footer: {
                Text(choice.variant?.marketPriceUSD != nil
                    ? "Beta graded pricing from recorded sales."
                    : "No current price for this slab. It is added now and priced when a sale is recorded.")
            }

            Section {
                TextField("Certification number (optional)", text: $certificationNumber)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .disabled(isAdding)
            } footer: {
                Text("A slab with a certificate number is tracked as its own copy rather than stacking with identical grades.")
            }

            Section {
                Button {
                    guard !isAdding else { return }
                    isAdding = true
                } label: {
                    HStack {
                        if isAdding { ProgressView().accessibilityLabel("Adding slab") }
                        Label(isAdding ? "Adding…" : "Add Slab", systemImage: "plus.circle.fill")
                    }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isAdding)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        .navigationTitle(choice.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: isAdding) {
            guard isAdding else { return }
            await add()
        }
        .alert(
            "Couldn't add this slab",
            isPresented: Binding(
                get: { addFailure != nil },
                set: { if !$0 { addFailure = nil } }
            ),
            presenting: addFailure
        ) { _ in
            Button("OK", role: .cancel) { addFailure = nil }
        } message: { detail in
            Text(detail)
        }
    }

    @MainActor
    private func add() async {
        defer { isAdding = false }
        let trimmed = certificationNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let container = modelContext.container
        let generation = CollectionStorageGeneration.shared
        guard let token = generation.currentToken() else { return }
        let shouldContinue = generation.continuation(for: token)
        do {
            // `onAdded` dismisses the picker and is the only confirmation there
            // is. Returning silently on a throw left the sheet sitting there
            // looking untouched, with the slab not in the collection.
            let writer = await ScannerCollectionWriter.makeBackground(modelContainer: container)
            let certificate = trimmed.isEmpty ? nil : trimmed
            _ = try await CollectionExclusiveWrites.retryingIfRequired {
                if let variant = choice.variant {
                    try await writer.addGradedSelection(underlying: card, variant: variant,
                        finish: choice.finish, certificationNumber: certificate,
                        setReleaseOrder: setReleaseOrder, pokemonPrintRun: pokemonPrintRun,
                        shouldContinue: shouldContinue)
                } else {
                    try await writer.addManualGradedSelection(underlying: card, company: choice.company,
                        grade: choice.grade, finish: choice.finish, certificationNumber: certificate,
                        setReleaseOrder: setReleaseOrder, pokemonPrintRun: pokemonPrintRun,
                        shouldContinue: shouldContinue)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, generation.isCurrent(token) else { return }
            addFailure = error.localizedDescription
            return
        }
        guard !Task.isCancelled, generation.isCurrent(token) else { return }
        onAdded(choice.displayName)
    }
}
