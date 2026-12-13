import SwiftUI

/// Filter choices for one game's Browse grid.
struct CatalogBrowseFilterSheet: View {
    /// A binding rather than `\.dismiss`: in a wide window this is an inspector
    /// column, not a sheet.
    @Binding var isPresented: Bool
    @Binding var filters: CatalogBrowseFilters
    let game: CardGame
    let sets: [CatalogSet]
    let finishOptions: [PhysicalVariant]
    let treatmentOptions: [MagicTreatment]
    let catalog: any BrowseCatalogProviding
    var allowsSetSelection = true
    var knownIllustrators: Set<String> = []

    var body: some View {
        NavigationStack {
            Form {
                Section("Show") {
                    Picker("Ownership", selection: $filters.ownership) {
                        ForEach(CatalogOwnershipFilter.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Details") {
                    NavigationLink {
                        PriceFilterView(selection: $filters.price)
                    } label: {
                        detailRow("Market Price", value: filters.price?.label ?? "Any")
                    }
                    if allowsSetSelection {
                        NavigationLink {
                            MultiSelectFilterView(
                                title: "Sets", options: setOptions, selection: setSelection, showsCounts: false
                            )
                        } label: {
                            detailRow("Sets", value: selectionLabel(filters.setIDs.count, singular: "set"))
                        }
                    }
                    if allowsSetSelection, !printRunOptions.isEmpty {
                        NavigationLink {
                            MultiSelectFilterView(title: "Print Run", options: printRunOptions,
                                                  selection: printRunSelection, showsCounts: false)
                        } label: {
                            detailRow("Print Run", value: selectionLabel(filters.pokemonPrintRuns.count, singular: "print run"))
                        }
                    }
                    if !finishOptions.isEmpty {
                        let title = game == .yuGiOh ? "Edition" : "Finish"
                        NavigationLink {
                            MultiSelectFilterView(
                                title: title,
                                options: finishOptions.map {
                                    FilterOption(id: $0.id, label: $0.label, group: nil, count: 0)
                                },
                                selection: $filters.variantIDs,
                                showsCounts: false,
                                allowsSearch: game == .pokemon
                            )
                        } label: {
                            detailRow(title, value: selectionLabel(filters.variantIDs.count, singular: title.lowercased()))
                        }
                    }
                    if !treatmentOptions.isEmpty {
                        NavigationLink {
                            MultiSelectFilterView(
                                title: "Treatment",
                                options: treatmentOptions.map {
                                    FilterOption(id: $0.id, label: $0.label, group: nil, count: 0)
                                },
                                selection: $filters.magicTreatmentIDs,
                                showsCounts: false
                            )
                        } label: {
                            detailRow(
                                "Treatment",
                                value: selectionLabel(filters.magicTreatmentIDs.count, singular: "treatment")
                            )
                        }
                    }
                    if CatalogIllustrators.supports(game) {
                        NavigationLink {
                            CatalogIllustratorPicker(game: game, sets: illustratorSets,
                                catalog: catalog, knownIllustrators: knownIllustrators, selection: $filters.illustrator)
                        } label: {
                            detailRow("Illustrator", value: filters.illustrator ?? "Any")
                        }
                    }
                }

                if filters.isActive {
                    Section {
                        Button("Clear All Filters", role: .destructive) { filters = .none }
                    }
                }
            }
            .navigationTitle("Filter \(game.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { isPresented = false }
                }
            }
        }
    }

    /// Newest first, grouped by release year so a long directory stays scannable.
    private var setOptions: [FilterOption] {
        sets.map { set in
            let year = set.releaseDate.map { String(Calendar.current.component(.year, from: $0)) }
            return FilterOption(id: set.catalogID.id, label: set.name, group: year ?? "Other", count: 0)
        }
    }

    private var setSelection: Binding<Set<String>> {
        Binding(
            get: { Set(filters.setIDs.map(\.id)) },
            set: { ids in
                filters.setIDs = Set(sets.lazy.map(\.catalogID).filter { ids.contains($0.id) })
            }
        )
    }

    private var printRunOptions: [FilterOption] {
        let available = Set(sets.compactMap(\.pokemonPrintRun)).union(filters.pokemonPrintRuns)
        return [PokemonPrintRun.firstEdition, .shadowless, .unlimited].filter { available.contains($0) }.map {
            FilterOption(id: $0.rawValue, label: $0.label, group: nil, count: 0)
        }
    }

    private var illustratorSets: [CatalogSet] {
        sets.filter { filters.includesSet($0.catalogID) }
    }

    private var printRunSelection: Binding<Set<String>> {
        Binding(
            get: { Set(filters.pokemonPrintRuns.map(\.rawValue)) },
            set: { filters.pokemonPrintRuns = Set($0.compactMap(PokemonPrintRun.init(rawValue:))) }
        )
    }

    private func detailRow(_ title: String, value: String) -> some View {
        LabeledContent(title, value: value)
    }

    private func selectionLabel(_ count: Int, singular: String) -> String {
        switch count {
        case 0: return "Any"
        case 1: return "1 \(singular)"
        default: return "\(count) \(singular == "finish" ? "finishes" : singular + "s")"
        }
    }
}

struct CatalogIllustratorPicker: View {
    @Environment(\.dismiss) private var dismiss
    let game: CardGame
    let sets: [CatalogSet]
    let catalog: any BrowseCatalogProviding
    var knownIllustrators: Set<String> = []
    @Binding var selection: String?
    @State private var names: [String]?
    @State private var search = ""

    private var setIDs: Set<String> { Set(sets.map(\.providerID)) }

    var body: some View {
        let query = CardNameSearch.normalize(search)
        List {
            if query.isEmpty {
                option("Any Illustrator", value: nil)
            }
            if let names {
                let matches = names.filter { query.isEmpty || CardNameSearch.normalize($0).contains(query) }
                if matches.isEmpty {
                    Text(query.isEmpty ? "No illustrator credits available" : "No matching illustrators")
                        .foregroundStyle(.secondary)
                }
                ForEach(matches, id: \.self) { option($0, value: $0) }
            } else {
                ProgressView("Loading illustrators")
            }
        }
        .navigationTitle("Illustrator")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Find an illustrator")
        .task(id: setIDs) {
            let game = game
            let setIDs = setIDs
            let knownIllustrators = knownIllustrators
            let available = await catalog.illustratorNames(for: game, setIDs: setIDs)
            guard !Task.isCancelled else { return }
            self.names = CatalogIllustrators.cleaned(available + knownIllustrators.sorted()).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
        }
    }

    private func option(_ label: String, value: String?) -> some View {
        let selected = selection.map(CardNameSearch.normalize) == value.map(CardNameSearch.normalize)
        return Button {
            selection = value
            dismiss()
        } label: {
            HStack {
                Text(label)
                Spacer()
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
        }
        .foregroundStyle(.primary)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One removable chip per active filter, under the search field, so a short
/// grid always explains itself.
struct CatalogBrowseFilterChips: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var filters: CatalogBrowseFilters
    let sets: [CatalogSet]
    var finishOptions: [PhysicalVariant] = []

    private struct Chip: Identifiable {
        let id: String
        let label: String
        let remove: (inout CatalogBrowseFilters) -> Void
    }

    private var chips: [Chip] {
        var chips: [Chip] = []
        if filters.ownership != .all {
            chips.append(Chip(id: "ownership", label: filters.ownership.label) { $0.ownership = .all })
        }
        if filters.setIDs.count > 2 {
            chips.append(Chip(id: "sets", label: "\(filters.setIDs.count) sets") { $0.setIDs.removeAll() })
        } else {
            for set in sets where filters.setIDs.contains(set.catalogID) {
                chips.append(Chip(id: "set-\(set.catalogID.id)", label: set.name) { $0.setIDs.remove(set.catalogID) })
            }
        }
        for run in filters.pokemonPrintRuns.sorted(by: { $0.rawValue < $1.rawValue }) {
            chips.append(Chip(id: "run-\(run.rawValue)", label: run.label) { $0.pokemonPrintRuns.remove(run) })
        }
        for id in filters.variantIDs.sorted() {
            let finish = finishOptions.first { $0.id == id } ?? PhysicalVariant.resolving(id)
            chips.append(Chip(id: "finish-\(id)", label: finish.label) { $0.variantIDs.remove(id) })
        }
        for id in filters.magicTreatmentIDs.sorted() {
            chips.append(Chip(id: "treatment-\(id)", label: MagicTreatment(id: id)?.label ?? id) {
                $0.magicTreatmentIDs.remove(id)
            })
        }
        if let illustrator = filters.illustrator {
            chips.append(Chip(id: "illustrator", label: illustrator) { $0.illustrator = nil })
        }
        if let price = filters.price {
            chips.append(Chip(id: "price", label: price.label) { $0.price = nil })
        }
        return chips
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                CatalogVariantChipWrap(horizontalSpacing: 8, verticalSpacing: 0) { chipButtons }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { chipButtons }
                        .padding(.horizontal, 16)
                }
            }
        }
        .padding(.bottom, 4)
        .background(Color(uiColor: .systemBackground))
    }

    @ViewBuilder private var chipButtons: some View {
        ForEach(chips) { chip in
            Button {
                chip.remove(&filters)
            } label: {
                HStack(spacing: 4) {
                    Text(chip.label).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    Image(systemName: "xmark").font(.caption2.weight(.bold))
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(Color("RefreshAccent").opacity(0.18), in: Capsule())
            }
            .buttonStyle(.plain)
            .frame(minHeight: 44)
            .accessibilityLabel("Remove filter \(chip.label)")
        }
        Button("Clear") { filters = .none }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 44)
            .accessibilityLabel("Clear filters")
    }
}

/// The toolbar control. The badge counts filter groups, matching the label.
struct CatalogBrowseFilterButton: View {
    let activeCount: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Filters", systemImage: "line.3.horizontal.decrease")
                .foregroundStyle(activeCount > 0 ? Color("RefreshAccent") : .primary)
                .overlay(alignment: .topTrailing) {
                    if activeCount > 0 {
                        Text("\(activeCount)")
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Color("RefreshAccent"), in: Capsule())
                            .offset(x: 8, y: -6)
                    }
                }
        }
        .accessibilityLabel(activeCount > 0 ? "Filters, \(activeCount) active" : "Filters")
    }
}
