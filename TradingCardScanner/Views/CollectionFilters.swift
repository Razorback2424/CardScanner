import SwiftUI

/// A choice with the number of cards behind it, so filtering is never a guess
/// about what is on the other side.
struct FilterOption: Identifiable, Equatable {
    let id: String
    let label: String
    let group: String?
    let count: Int

    static func retainingSelected(
        _ selection: Set<String>, in available: [Self], from allOptions: () -> [Self]
    ) -> [Self] {
        let missing = selection.subtracting(available.map(\.id))
        guard !missing.isEmpty else { return available }
        return available + allOptions().filter { missing.contains($0.id) }.map {
            Self(id: $0.id, label: $0.label, group: $0.group, count: 0)
        }
    }
}

/// One entry point for every collection filter and sort choice. Detailed
/// multi-select dimensions stay nested so the first screen remains scannable.
struct CollectionFilterSheet: View {
    /// Dismissal is a binding rather than `\.dismiss` because this is presented as
    /// an inspector in a wide window, where there is no sheet to dismiss — the
    /// column simply closes.
    @Binding var isPresented: Bool

    @Binding var filters: CollectionFilters
    let ownedGames: Set<CardGame>
    let setOptions: [FilterOption]
    let finishOptions: [FilterOption]
    var treatmentOptions: [FilterOption] = []
    let gradingCompanyOptions: [FilterOption]
    let gradeOptions: [FilterOption]

    var gameOptions: [CardGame] {
        var games = ownedGames
        // A removal can empty the selected game while the filters remain open.
        if let selected = filters.game { games.insert(selected) }
        return games.sorted { left, right in
            let leftOrder = CardGameRegistry.standard.descriptor(for: left)?.sortOrder ?? Int.max
            let rightOrder = CardGameRegistry.standard.descriptor(for: right)?.sortOrder ?? Int.max
            return leftOrder == rightOrder ? left.rawValue < right.rawValue : leftOrder < rightOrder
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Show") {
                    Picker("Game", selection: gameSelection) {
                        Text("All Games").tag(nil as CardGame?)
                        ForEach(gameOptions) { game in
                            Text(game.label).tag(game as CardGame?)
                        }
                    }
                }

                Section("Item Type") {
                    itemKindRow(
                        title: "All Items",
                        symbolName: "square.grid.2x2",
                        isSelected: filters.itemKinds.isEmpty
                    ) {
                        filters.itemKinds.removeAll()
                    }

                    ForEach(CollectionItemKind.allCases, id: \.self) { kind in
                        itemKindRow(
                            title: kind.label,
                            symbolName: kind.symbolName,
                            isSelected: filters.itemKinds.contains(kind)
                        ) {
                            filters.toggleItemKind(kind)
                        }
                    }
                }

                Section("Details") {
                    NavigationLink {
                        MultiSelectFilterView(
                            title: "Sets",
                            options: setOptions,
                            selection: $filters.setCodes
                        )
                    } label: {
                        detailRow("Sets", value: selectionLabel(filters.setCodes, singular: "set"))
                    }
                    NavigationLink {
                        PriceFilterView(selection: $filters.price)
                    } label: {
                        detailRow("Price", value: filters.price?.label ?? "Any")
                    }
                    NavigationLink {
                        MultiSelectFilterView(
                            title: "Finish",
                            options: finishOptions,
                            selection: $filters.variantIDs
                        )
                    } label: {
                        detailRow("Finish", value: selectionLabel(filters.variantIDs, singular: "finish"))
                    }
                    NavigationLink {
                        MultiSelectFilterView(
                            title: "Treatment",
                            options: treatmentOptions,
                            selection: $filters.treatmentIDs
                        )
                    } label: {
                        detailRow(
                            "Treatment",
                            value: selectionLabel(filters.treatmentIDs, singular: "treatment")
                        )
                    }
                    NavigationLink {
                        QuantityFilterView(selection: $filters.minimumQuantity)
                    } label: {
                        detailRow("Quantity", value: minimumQuantityLabel)
                    }
                }

                if filters.itemKinds.isEmpty || filters.itemKinds.contains(.gradedCard) {
                    Section("Graded") {
                        NavigationLink {
                            MultiSelectFilterView(
                                title: "Grading Company",
                                options: gradingCompanyOptions,
                                selection: gradingCompanySelection
                            )
                        } label: {
                            detailRow(
                                "Grading Company",
                                value: selectionLabel(filters.gradingCompanies, singular: "company")
                            )
                        }
                        NavigationLink {
                            MultiSelectFilterView(
                                title: "Grade",
                                options: gradeOptions,
                                selection: $filters.gradeValues
                            )
                        } label: {
                            detailRow(
                                "Grade",
                                value: selectionLabel(filters.gradeValues, singular: "grade")
                            )
                        }
                    }
                }

                if filters.isActive {
                    Section {
                        // Clearing filters removes nothing the person owns; the
                        // destructive role made it read like deletion.
                        Button("Clear All Filters") {
                            filters = .none
                        }
                    }
                }
            }
            .navigationTitle("Filter Collection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { isPresented = false }
                }
            }
        }
        // Honoured when the window is too narrow for an inspector column and the
        // system falls back to a sheet; ignored when it is wide enough not to.
        .presentationDetents([.medium, .large])
        .inspectorColumnWidth(min: 300, ideal: 360, max: 460)
    }

    private var gradingCompanySelection: Binding<Set<String>> {
        Binding(
            get: { Set(filters.gradingCompanies.map(\.rawValue)) },
            set: { values in
                filters.gradingCompanies = Set(values.compactMap(GradingCompany.init(rawValue:)))
            }
        )
    }

    private var minimumQuantityLabel: String {
        guard let minimumQuantity = filters.minimumQuantity, minimumQuantity > 1 else {
            return "Any"
        }
        return "\(minimumQuantity)+ copies"
    }

    var gameSelection: Binding<CardGame?> {
        Binding(
            get: { filters.game },
            set: { game in
                guard filters.game != game else { return }
                filters.game = game
                filters.setCodes.removeAll()
                filters.variantIDs.removeAll()
                filters.treatmentIDs.removeAll()
            }
        )
    }

    private func selectionLabel<Value: Hashable>(_ selection: Set<Value>, singular: String) -> String {
        switch selection.count {
        case 0: return "Any"
        case 1: return "1 \(singular)"
        default: return "\(selection.count) \(singular)s"
        }
    }

    private func itemKindRow(
        title: String,
        symbolName: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: symbolName)
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        // The default list button style tints the whole label, overriding
        // `.primary`; these are choices, not actions, so they match the
        // neighbouring Game and Details rows.
        .buttonStyle(.plain)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
    }

    private func detailRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.primary)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }
}

/// Quantity is a threshold rather than a set of exact values: the useful
/// question is usually "which entries have duplicates?", while the custom
/// field keeps the filter useful for larger holdings too.
struct QuantityFilterView: View {
    @Binding var selection: Int?

    @State private var customMinimum = ""

    private let presets = [2, 3, 5, 10]

    var body: some View {
        List {
            Section {
                row(title: "Any", isSelected: selection == nil) {
                    selection = nil
                }

                ForEach(presets, id: \.self) { minimum in
                    row(
                        title: "\(minimum)+ copies",
                        isSelected: selection == minimum
                    ) {
                        selection = minimum
                        customMinimum = String(minimum)
                    }
                }
            } footer: {
                Text("Only entries with at least this many copies are shown.")
            }

            Section("Custom") {
                HStack {
                    Text("At least")
                    TextField("Any", text: $customMinimum)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }

                Button("Apply minimum") {
                    applyCustomMinimum()
                }
                .disabled(customMinimumValue == nil)
            }
        }
        .navigationTitle("Quantity")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            customMinimum = selection.map(String.init) ?? ""
        }
    }

    private var customMinimumValue: Int? {
        guard let value = Int(customMinimum), value >= 1 else { return nil }
        return value
    }

    private func applyCustomMinimum() {
        guard let value = customMinimumValue else { return }
        // Every persisted collection row represents at least one owned copy,
        // so a threshold of one is the same as clearing the filter.
        selection = value > 1 ? value : nil
    }

    private func row(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

/// Multi-select list used for both Set and Finish. Options come from the
/// collection itself: a set the user owns nothing from is not a choice, and a
/// finish they own none of would only be clutter.
struct MultiSelectFilterView: View {
    let title: String
    let options: [FilterOption]
    @Binding var selection: Set<String>
    /// Catalog filters have no meaningful count before a whole game is loaded.
    var showsCounts = true
    var allowsSearch = false
    @State private var search = ""

    private var visibleOptions: [FilterOption] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? options : options.filter { $0.label.localizedStandardContains(query) }
    }

    private var groups: [String] {
        var seen: [String] = []
        for option in visibleOptions {
            let group = option.group ?? ""
            if !seen.contains(group) { seen.append(group) }
        }
        return seen
    }

    var body: some View {
        Group {
            if allowsSearch {
                optionList.searchable(text: $search, prompt: "Find a finish")
            } else {
                optionList
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Clear") { selection.removeAll() }
                    .disabled(selection.isEmpty)
            }
        }
    }

    private var optionList: some View {
        Group {
            if options.isEmpty {
                ContentUnavailableView(
                    "Nothing to filter yet",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("Add some items to your collection first.")
                )
            } else if visibleOptions.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                List {
                    ForEach(groups, id: \.self) { group in
                        Section {
                            ForEach(visibleOptions.filter { ($0.group ?? "") == group }) { option in
                                row(option)
                            }
                        } header: {
                            if !group.isEmpty { Text(group) }
                        }
                    }
                }
            }
        }
    }

    private func row(_ option: FilterOption) -> some View {
        Button {
            if selection.contains(option.id) {
                selection.remove(option.id)
            } else {
                selection.insert(option.id)
            }
        } label: {
            HStack {
                Image(systemName: selection.contains(option.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selection.contains(option.id) ? Color.accentColor : Color.secondary)
                Text(option.label)
                Spacer()
                if showsCounts {
                    Text("\(option.count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            // A plain button only hits its drawn content; the whole row should toggle.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Bands rather than a slider: card prices are distributed far too unevenly for
/// a slider to land anywhere useful. Custom covers everything else.
struct PriceFilterView: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var selection: PriceFilter?

    @State private var customMin: String = ""
    @State private var customMax: String = ""

    static func decimal(_ text: String, locale: Locale = .current) -> Double? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let separator = locale.decimalSeparator ?? "."
        let parts = text.components(separatedBy: separator)
        guard parts.count <= 2, parts.contains(where: { !$0.isEmpty }),
              parts.allSatisfy({ $0.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) }) else { return nil }
        let normalized = parts.map { $0.compactMap(\.wholeNumberValue).map(String.init).joined() }
            .joined(separator: ".")
        guard let value = Double(normalized), value.isFinite else { return nil }
        return value
    }

    private var rangeIsValid: Bool {
        let minimum = Self.decimal(customMin)
        let maximum = Self.decimal(customMax)
        return (minimum != nil || maximum != nil)
            && (customMin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || minimum != nil)
            && (customMax.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || maximum != nil)
            && (minimum == nil || maximum == nil || minimum! <= maximum!)
    }

    var body: some View {
        List {
            Section {
                row(title: "Any", isSelected: selection == nil) { selection = nil }
                ForEach(PriceBand.allCases) { band in
                    row(title: band.label, isSelected: selection == .band(band)) {
                        selection = .band(band)
                    }
                }
            } footer: {
                Text("Price is the current market price of one copy. Ten copies of a $2 card is still a $2 card.")
            }

            // Its own section because it asks a different question from the
            // bands above: not how much a card is worth, but which cards the
            // app still has no price for.
            Section {
                row(title: "Unpriced", isSelected: selection == .unpriced) {
                    selection = .unpriced
                }
            } footer: {
                Text("Cards no price source covers yet.")
            }

            Section("Custom") {
                HStack {
                    Text("Min")
                    TextField("Any", text: $customMin)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
                HStack {
                    Text("Max")
                    TextField("Any", text: $customMax)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
                Button("Apply range") { applyCustom() }
                    .disabled(!rangeIsValid)
            }
        }
        .navigationTitle("Price")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if case let .custom(min, max) = selection {
                customMin = min.map { $0.formatted(.number.grouping(.never).precision(.fractionLength(0...16))) } ?? ""
                customMax = max.map { $0.formatted(.number.grouping(.never).precision(.fractionLength(0...16))) } ?? ""
            }
        }
    }

    private func applyCustom() {
        // Deliberately no `dismiss()`. Tapping a preset band updates the
        // selection and leaves you here; a custom range doing something
        // different made the same screen behave two ways. Back and Done remain
        // the only ways out.
        guard rangeIsValid else { return }
        selection = .custom(min: Self.decimal(customMin), max: Self.decimal(customMax))
    }

    private func row(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }
}
