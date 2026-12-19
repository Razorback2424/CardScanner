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
    /// Off for Browse's "More" sheet, whose filter bar already offers sets and finishes.
    var showsSetAndFinishPickers = true
    /// Cards or sealed, for the Browse root's "More" sheet.
    var resultKind: Binding<CatalogResultKind?>? = nil

    private var hasMoreFilters: Bool {
        filters.ownership != .all || filters.price != nil || !filters.pokemonPrintRuns.isEmpty || filters.illustrator != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if let resultKind {
                    Section("Results") { BrowseResultKindPicker(selection: resultKind) }
                }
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
                    if allowsSetSelection, showsSetAndFinishPickers {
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
                    if showsSetAndFinishPickers, !finishOptions.isEmpty {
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
                    if showsSetAndFinishPickers, !treatmentOptions.isEmpty {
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

                if showsSetAndFinishPickers, filters.isActive {
                    Section {
                        Button("Clear All Filters", role: .destructive) { filters = .none }
                    }
                } else if !showsSetAndFinishPickers, hasMoreFilters {
                    Section {
                        Button("Clear These Filters", role: .destructive) {
                            filters.ownership = .all
                            filters.price = nil
                            filters.pokemonPrintRuns = []
                            filters.illustrator = nil
                        }
                    }
                }
            }
            .navigationTitle(showsSetAndFinishPickers ? "Filter \(game.label)" : "More Filters")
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

// MARK: - Browse filter bar

/// One pill in Browse's filter bar. An inactive pill names a filter you can
/// add; an active pill names one chosen value and can be removed on its own.
struct BrowseFilterPill: Identifiable {
    let id: String
    let label: String
    var isActive = false
    var systemImage: String?
    let open: () -> Void
    var remove: (() -> Void)?
}

/// The few filters a collector reaches for, one tap each, with every chosen
/// value surfaced as its own removable pill.
struct BrowseFilterBar: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let pills: [BrowseFilterPill]
    var onClearAll: (() -> Void)?

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            CatalogVariantChipWrap(horizontalSpacing: 8, verticalSpacing: 4) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { content }
            }
            .scrollClipDisabled()
        }
    }

    @ViewBuilder private var content: some View {
        ForEach(pills) { BrowseFilterPillView(pill: $0) }
        if let onClearAll {
            Button("Clear", action: onClearAll)
                .font(.subheadline.weight(.medium))
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .contentShape(Capsule())
                .appPillGlass(interactive: true)
                .frame(minHeight: 44)
                .accessibilityLabel("Clear all filters")
        }
    }
}

private struct BrowseFilterPillView: View {
    let pill: BrowseFilterPill

    var body: some View {
        HStack(spacing: 0) {
            Button(action: pill.open) {
                HStack(spacing: 5) {
                    if let systemImage = pill.systemImage {
                        Image(systemName: systemImage).font(.caption.weight(.semibold))
                    }
                    Text(pill.label).lineLimit(1)
                    if !pill.isActive {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, pill.remove == nil ? 14 : 4)
                .frame(minHeight: 40)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint(pill.isActive ? "Changes this filter" : "Adds a filter")
            if let remove = pill.remove {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .padding(.leading, 4)
                        .padding(.trailing, 14)
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove filter \(pill.label)")
            }
        }
        .font(.subheadline.weight(.medium))
        // The same glass capsule as the toolbar's sort and filter buttons; a
        // chosen filter is marked the way they mark one, in the accent colour.
        .foregroundStyle(pill.isActive ? Color("RefreshAccent") : Color.primary)
        .appPillGlass(interactive: true)
        .frame(minHeight: 44)
    }
}

struct BrowseResultKindPicker: View {
    @Binding var selection: CatalogResultKind?

    var body: some View {
        Picker("Show", selection: $selection) {
            Text("All").tag(nil as CatalogResultKind?)
            Text("Cards").tag(CatalogResultKind.card as CatalogResultKind?)
            Text("Sealed").tag(CatalogResultKind.sealed as CatalogResultKind?)
        }
        .pickerStyle(.segmented)
    }
}

/// One game, chosen with one tap.
struct BrowseGamePicker: View {
    @Environment(\.dismiss) private var dismiss
    let games: [CardGame]
    @Binding var game: CardGame?

    var body: some View {
        NavigationStack {
            List {
                row("All Games", value: nil)
                ForEach(games) { row($0.label, value: $0) }
            }
            .navigationTitle("Game")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ label: String, value: CardGame?) -> some View {
        Button {
            game = value
            dismiss()
        } label: {
            HStack {
                Text(label)
                Spacer()
                if game == value { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(game == value ? .isSelected : [])
    }
}

/// Finishes and treatments in one searchable list. Each game has its own, so
/// without a game it asks for one first rather than sending you elsewhere.
struct BrowseFinishPicker: View {
    @Environment(\.dismiss) private var dismiss
    let games: [CardGame]
    @Binding var game: CardGame?
    let finishes: [PhysicalVariant]
    let treatments: [MagicTreatment]
    @Binding var variantIDs: Set<String>
    @Binding var treatmentIDs: Set<String>
    @State private var search = ""

    private var hasSelection: Bool { !variantIDs.isEmpty || !treatmentIDs.isEmpty }

    var body: some View {
        NavigationStack {
            Group {
                if let game { finishList(for: game) } else { gameList }
            }
            .navigationTitle(game.map { $0 == .yuGiOh ? "Edition" : "\($0.label) Finish" } ?? "Finish for Which Game?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if game != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Clear") {
                            variantIDs.removeAll()
                            treatmentIDs.removeAll()
                        }
                        .disabled(!hasSelection)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var gameList: some View {
        List(games) { option in
            Button { game = option } label: {
                HStack {
                    Text(option.label)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func finishList(for game: CardGame) -> some View {
        let query = CardNameSearch.normalize(search)
        // Without a search, picks show once, under Selected.
        let shownFinishes = finishes.filter {
            query.isEmpty ? !variantIDs.contains($0.id) : CardNameSearch.normalize($0.label).contains(query)
        }
        let shownTreatments = treatments.filter {
            query.isEmpty ? !treatmentIDs.contains($0.id) : CardNameSearch.normalize($0.label).contains(query)
        }
        let chosen = finishes.filter { variantIDs.contains($0.id) }.map { ($0.id, $0.label, false) }
            + treatments.filter { treatmentIDs.contains($0.id) }.map { ($0.id, $0.label, true) }
        return List {
            // Picks stay in view while the search narrows the rest.
            if !chosen.isEmpty, query.isEmpty {
                Section("Selected") {
                    ForEach(chosen, id: \.0) { id, label, isTreatment in
                        row(label, selected: true) {
                            if isTreatment { treatmentIDs.remove(id) } else { variantIDs.remove(id) }
                        }
                    }
                }
            }
            if !shownFinishes.isEmpty {
                Section {
                    ForEach(shownFinishes, id: \.id) { finish in
                        row(finish.label, selected: variantIDs.contains(finish.id)) {
                            if variantIDs.contains(finish.id) { variantIDs.remove(finish.id) } else { variantIDs.insert(finish.id) }
                        }
                    }
                } header: {
                    if !shownTreatments.isEmpty { Text("Finish") }
                }
            }
            if !shownTreatments.isEmpty {
                Section("Treatment") {
                    ForEach(shownTreatments, id: \.id) { treatment in
                        row(treatment.label, selected: treatmentIDs.contains(treatment.id)) {
                            if treatmentIDs.contains(treatment.id) {
                                treatmentIDs.remove(treatment.id)
                            } else {
                                treatmentIDs.insert(treatment.id)
                            }
                        }
                    }
                }
            }
            if shownFinishes.isEmpty, shownTreatments.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a finish")
    }

    private func row(_ label: String, selected: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                Text(label)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Cards or sealed, before a game is chosen; the rest of "More" needs a game.
struct BrowseResultKindSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var resultKind: CatalogResultKind?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    BrowseResultKindPicker(selection: $resultKind)
                } header: {
                    Text("Results")
                } footer: {
                    Text("Choose a game to filter by owned, price, print run, or illustrator.")
                }
            }
            .navigationTitle("More Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium])
    }
}
