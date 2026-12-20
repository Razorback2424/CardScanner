import Foundation

/// A collection entry flattened for display, with its price already joined in.
///
/// Filtering and sorting operate on these, never on the network. Changing a chip
/// or a sort order is a local computation over values that are already loaded, so
/// it stays instant at thousands of cards.
struct CollectionRow: Identifiable, Equatable, Sendable {
    let id: String
    let game: CardGame
    let name: String
    let setCode: String
    let setName: String
    let setReleaseOrder: Int
    let cardNumber: String
    let variantID: String?
    let variantLabel: String?
    let quantity: Int
    let dateAdded: Date
    var price: PriceDisplay
    /// The exact instrument used for this logical position's price record and
    /// history. Passing it through the projection keeps detail views from
    /// resolving a key with fetch-all work during rendering.
    var priceStorageKey: String? = nil
    /// The treatment axis is independent from the finish and therefore gets its
    /// own row field. Raw ids preserve forward-compatible values for filtering
    /// and display rather than trying to turn an unknown treatment into a
    /// `PhysicalVariant`.
    var magicTreatmentIDsRaw: [String] = []
    /// Publisher-backed qualifiers stay beside the treatment id so a row can
    /// describe Neon Ink's verified color without turning color into another
    /// finish or another set-completion slot.
    var magicTreatmentQualifiers: [String: String] = [:]
    /// Raw card, graded slab or sealed product. Defaulted so every construction
    /// site that predates the widening keeps compiling and keeps meaning what it
    /// meant.
    var itemKind: CollectionItemKind = .rawCard
    /// What the tile says under the name: `Reverse Holo`, `PSA 10`, `Sealed`.
    var itemKindLabel: String?
    /// Structured slab metadata used by collection filters. Grade remains text
    /// so half grades and non-numeric grades retain their exact identity.
    var gradingCompany: GradingCompany? = nil
    var gradeValue: String? = nil
    /// Tile fields are part of the value snapshot so a price-only update never
    /// faults a live `CollectedCard` for every visible row.
    var lowImageURL: URL? = nil
    var highImageURL: URL? = nil
    var userArtworkFilename: String? = nil
    /// Resolved catalog identity, including imported rows whose ownership key
    /// remains synthetic. Artwork must never infer identity from display text.
    var catalogProviderID: String? = nil
    var pokemonPrintRun: PokemonPrintRun? = nil
    /// Projection-time keys. Search and collector-number sorting read these
    /// values instead of folding or reparsing the same strings on every body
    /// evaluation and every sort comparison.
    var normalizedName: String = ""
    var collectorNumberSortKey: CollectorNumber.SortKey = .empty

    var displayCardNumber: String {
        PokemonFinishMinimumCatalog.displayCollectorNumber(cardNumber, game: game, providerID: catalogProviderID)
    }

    var variant: PhysicalVariant? {
        guard let variantID else { return nil }
        return PhysicalVariant(id: variantID, label: variantLabel ?? variantID.capitalized)
    }

    /// The provenance of the selected finish. The collection tile uses the
    /// same confidence gate as the detail surface before drawing a sheen.
    var variantResolution: VariantResolution? = nil

    var magicTreatments: [MagicTreatment] {
        magicTreatmentIDsRaw.compactMap(MagicTreatment.init(id:))
    }

    var magicTreatmentEvidence: MagicTreatmentEvidence {
        MagicTreatmentEvidence(
            treatments: magicTreatments,
            qualifiers: magicTreatmentQualifiers
        )
    }

    /// Raw rows use the same finish-aware relationship as collection-key
    /// construction. Graded and sealed rows have no raw finish selector, so
    /// their persisted treatment set is already the exact object identity.
    var displayedMagicTreatments: [MagicTreatment] {
        switch itemKind {
        case .rawCard:
            return displayedMagicTreatmentEvidence.treatments
        case .gradedCard, .sealedProduct:
            return magicTreatmentEvidence.treatments
        }
    }

    var displayedMagicTreatmentEvidence: MagicTreatmentEvidence {
        switch itemKind {
        case .rawCard:
            return MagicTreatmentEvidence(
                treatments: magicTreatmentEvidence.applicableTreatments(for: variant),
                qualifiers: magicTreatmentQualifiers
            )
        case .gradedCard, .sealedProduct:
            return magicTreatmentEvidence
        }
    }

    var magicTreatmentDisplayLabel: String? {
        displayedMagicTreatmentEvidence.displayLabel
    }

    /// Current market price of *one* copy. Filtering and sorting deliberately use
    /// the unit price: ten copies of a $2 card are not a $20 card, and "worth
    /// more than $10" should not return them.
    var unitPrice: Double? {
        PortfolioPriceEligibility.eligibleUnitPrice(
            amount: price.amount,
            currencyCode: price.currencyCode
        )?.doubleValue
    }

    var setFilterID: String {
        guard game == .pokemon else { return "\(game.rawValue):\(setCode.uppercased())" }
        if itemKind != .sealedProduct, let id = catalogProviderID?.lowercased(),
           let separator = id.lastIndex(of: "-") {
            let setID = String(id[..<separator])
            if Self.bundledPokemonProviderSetIDs.contains(setID)
                || PokemonCatalogRegistry.bundledSeed.descriptor(forProviderSetID: setID) != nil {
                return CatalogSetID(game: game, providerID: setID, pokemonPrintRun: pokemonPrintRun).id
            }
        }
        let key = Self.pokemonSetNameKey(code: setCode, label: setFilterLabel)
        return Self.bundledPokemonSetIDsByName[key] ?? "\(game.rawValue):name:\(key)"
    }

    private static let bundledPokemonProviderSetIDs = Set(PokemonChecklistSnapshotManifest.bundled?.entries.map(\.providerID) ?? [])

    private static let bundledPokemonSetIDsByName: [String: String] = {
        let entries = PokemonChecklistSnapshotManifest.bundled?.entries ?? []
        let groups = Dictionary(grouping: entries) { pokemonSetNameKey(code: $0.set.code, label: $0.set.name) }
        return groups.compactMapValues { matches in
            Set(matches.map(\.set.catalogID)).count == 1 ? matches.first?.set.id : nil
        }
    }()

    private static func pokemonSetNameKey(code: String, label: String) -> String {
        "\(code.uppercased()):\(CardNameSearch.normalize(label))"
    }

    var setFilterLabel: String {
        guard game == .pokemon, let pokemonPrintRun else { return setName }
        let suffix = " — \(pokemonPrintRun.label)"
        return setName.hasSuffix(suffix) ? setName : setName + suffix
    }

    var finishFilterVariant: PhysicalVariant? {
        guard let variant else { return nil }
        let id = CatalogOwnershipCardSnapshot.catalogFinishID(variant.id, game: game)
        return id == PhysicalVariant.nonfoil.id ? .nonfoil : variant
    }

    /// The badge shown on the tile. Falls back to the raw finish label so a row
    /// written before item kinds existed still reads correctly.
    var displayKindLabel: String {
        itemKindLabel ?? variantLabel ?? "Unknown finish"
    }

    /// Whether the artwork has a finish that can carry the shared specular
    /// overlay. Graded and sealed rows describe an object rather than a raw
    /// surface, so their defining status remains the only visual treatment.
    /// Unknown treatment evidence may stay visible without inventing a finish;
    /// when a finish is known, the existing variant still decides whether the
    /// surface is actually foil-bearing.
    var hasSpecularFinish: Bool {
        guard itemKind == .rawCard, let variant else { return false }

        let specularIDs = [
            PhysicalVariant.reverse.id,
            PhysicalVariant.foil.id,
            PhysicalVariant.holo.id
        ]
        guard specularIDs.contains(variant.id) else { return false }

        let evidence = displayedMagicTreatmentEvidence
        guard !evidence.isEmpty else { return true }
        return evidence.treatments.allSatisfy { treatment in
            treatment.requiredFinishes.isEmpty
                || treatment.requiredFinishes.contains { $0.id == variant.id }
        }
    }

    /// Accent extracted from the artwork source when projection already had a
    /// cached local image. Remote artwork fills this asynchronously in the
    /// tile, but keeping the value on the row lets a cached projection reuse it
    /// without another model lookup.
    var artworkAccent: ArtworkAccent? = nil

    /// Which slot this row occupies for set-completion purposes.
    ///
    /// A raw copy and a graded copy of the same collector number are the same
    /// slot and must count once. Sealed products occupy no slot at all — a
    /// booster box is not a card and cannot complete a set.
    var setCompletionSlot: String? {
        guard itemKind.countsTowardSetCompletion else { return nil }
        return "\(game.rawValue):\(setCode.uppercased()):\(cardNumber)"
    }
}

/// The collection's displayed total uses the same eligibility boundary as the
/// portfolio. A foreign quote may remain visible on a row, but it cannot enter
/// a USD total until the app has an exchange-rate policy.
enum CollectionValuation {
    static func shownValue(for rows: [CollectionRow]) -> Money {
        rows.reduce(Money.zero) { total, row in
            guard let unitPrice = PortfolioPriceEligibility.eligibleUnitPrice(
                amount: row.price.amount,
                currencyCode: row.price.currencyCode
            ),
            let holdingValue = unitPrice.multiplied(by: row.quantity) else {
                return total
            }
            return total + holdingValue
        }
    }
}

/// A price question asked the way collectors ask it. Deliberately bands rather
/// than a slider: card prices are distributed far too unevenly for a slider to
/// land where anyone wants it.
enum PriceBand: Hashable, Identifiable, CaseIterable {
    case underOne
    case oneToFive
    case fiveToTen
    case tenToTwentyFive
    case twentyFiveToFifty
    case fiftyToHundred
    case hundredPlus

    var id: String { label }

    var label: String {
        switch self {
        case .underOne: return "Under $1"
        case .oneToFive: return "$1–5"
        case .fiveToTen: return "$5–10"
        case .tenToTwentyFive: return "$10–25"
        case .twentyFiveToFifty: return "$25–50"
        case .fiftyToHundred: return "$50–100"
        case .hundredPlus: return "$100+"
        }
    }

    var bounds: (min: Double?, max: Double?) {
        switch self {
        case .underOne: return (nil, 1)
        case .oneToFive: return (1, 5)
        case .fiveToTen: return (5, 10)
        case .tenToTwentyFive: return (10, 25)
        case .twentyFiveToFifty: return (25, 50)
        case .fiftyToHundred: return (50, 100)
        case .hundredPlus: return (100, nil)
        }
    }
}

/// Either a band or a hand-entered range. One of the four chips.
enum PriceFilter: Hashable {
    case band(PriceBand)
    case custom(min: Double?, max: Double?)
    /// Rows the app has no price for. The only filter that asks about the
    /// *absence* of a price rather than its size, which is why it is the one
    /// case `matches` answers before looking at any range.
    case unpriced

    var label: String {
        switch self {
        case let .band(band): return band.label
        case .unpriced: return "Unpriced"
        case let .custom(min, max):
            let formatted: (Double) -> String = { $0.formatted(.currency(code: "USD").precision(.fractionLength(0...2))) }
            switch (min, max) {
            case let (min?, max?): return "\(formatted(min))–\(formatted(max))"
            case let (min?, nil): return "\(formatted(min))+"
            case let (nil, max?): return "Under \(formatted(max))"
            case (nil, nil): return "Any"
            }
        }
    }

    var bounds: (min: Double?, max: Double?) {
        switch self {
        case let .band(band): return band.bounds
        case let .custom(min, max): return (min, max)
        // Not a range question. `matches` answers `.unpriced` before it reaches
        // here, so these bounds are never consulted.
        case .unpriced: return (nil, nil)
        }
    }

    /// An unknown price is not a cheap price. A row with no price can never
    /// satisfy a question about how much a card costs, in either direction — it
    /// answers only the question of what is still missing a price.
    func matches(_ price: Double?) -> Bool {
        if case .unpriced = self { return price == nil }
        guard let price else { return false }
        let (lower, upper) = bounds
        if let lower, price < lower { return false }
        guard let upper else { return true }
        // Bands tile, so their upper bound is exclusive and $5.00 lands in $5–10
        // rather than in both bands. A hand-typed maximum is inclusive, because
        // someone who types 25 means to see the $25 card.
        return isBand ? price < upper : price <= upper
    }

    private var isBand: Bool {
        if case .band = self { return true }
        return false
    }
}

struct CollectionFilters: Equatable {
    var game: CardGame?
    var setCodes: Set<String> = []
    var variantIDs: Set<String> = []
    var treatmentIDs: Set<String> = []
    /// `nil` means any owned quantity. A value is the minimum number of copies
    /// an entry must contain to remain visible.
    var minimumQuantity: Int?
    var price: PriceFilter?
    /// Empty means every kind, which is what "All Items" selects.
    var itemKinds: Set<CollectionItemKind> = []
    var gradingCompanies: Set<GradingCompany> = []
    var gradeValues: Set<String> = []

    var isActive: Bool {
        game != nil || !setCodes.isEmpty || !variantIDs.isEmpty || !treatmentIDs.isEmpty
            || minimumQuantity != nil || price != nil || !itemKinds.isEmpty
            || !gradingCompanies.isEmpty || !gradeValues.isEmpty
    }

    static let none = CollectionFilters()

    mutating func toggleItemKind(_ kind: CollectionItemKind) {
        let wasSelected = itemKinds.remove(kind) != nil
        if !wasSelected { itemKinds.insert(kind) }
        if (wasSelected && kind == .gradedCard) || (!itemKinds.isEmpty && !itemKinds.contains(.gradedCard)) {
            gradingCompanies.removeAll()
            gradeValues.removeAll()
        }
    }
}

enum CollectionSort: String, CaseIterable, Identifiable, Equatable {
    case cardNumber
    case setAndCardNumber
    case priceHighToLow
    case priceLowToHigh

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cardNumber: return "Card Number"
        case .setAndCardNumber: return "Set + Card Number"
        case .priceHighToLow: return "Price: High to Low"
        case .priceLowToHigh: return "Price: Low to High"
        }
    }
}

/// Name search, and nothing else.
///
/// The box answers one question — *what card name am I looking for?* — and the
/// chips answer the other — *which version of it do I care about?* Keeping those
/// separate is what makes both predictable, so this deliberately does not match
/// set names, set codes, collector numbers, rarity, finish or price. Typing
/// `OBF` finds nothing unless a card is literally named that.
///
/// Matching is case- and diacritic-insensitive, punctuation-insensitive and
/// substring-based. It is not fuzzy: `Charzard` returns nothing rather than
/// quietly deciding what was meant and mixing unexpected cards into the results.
enum CardNameSearch {
    /// Apostrophes close up (`Urza's` and `Urzas` are the same word); every other
    /// separator becomes a space, so `Ho-Oh` matches `ho oh` and runs of spaces
    /// never matter.
    private static let elidedCharacters: Set<Character> = ["\u{0027}", "\u{2019}", "\u{02BC}", "\u{0060}"]

    static func normalize(_ value: String) -> String {
        let folded = value.folding(
            options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )

        var result = ""
        var pendingSeparator = false
        for character in folded {
            if elidedCharacters.contains(character) { continue }
            if character.isLetter || character.isNumber {
                if pendingSeparator, !result.isEmpty { result.append(" ") }
                pendingSeparator = false
                result.append(character)
            } else {
                pendingSeparator = true
            }
        }
        return result
    }

    private static let sealedApostropheCharacters: Set<Character> = [
        "\u{0027}", "\u{2018}", "\u{2019}", "\u{02BC}", "\u{0060}"
    ]

    /// Provider-safe query normalization for sealed search: folds case/diacritics,
    /// normalizes apostrophe-like characters to ASCII `'`, preserves interior
    /// apostrophes (e.g. `sam’s club` → `sam's club`), and collapses all other
    /// separators into single spaces.
    static func sealedProviderQuery(_ value: String) -> String {
        let folded = value.folding(
            options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )

        var result = ""
        var pendingSeparator = false
        var pendingApostrophe = false
        for character in folded {
            if sealedApostropheCharacters.contains(character) {
                if !pendingSeparator, let last = result.last, last.isLetter || last.isNumber {
                    pendingApostrophe = true
                }
                continue
            }
            if character.isLetter || character.isNumber {
                if pendingSeparator, !result.isEmpty {
                    result.append(" ")
                } else if pendingApostrophe {
                    result.append("'")
                }
                pendingSeparator = false
                pendingApostrophe = false
                result.append(character)
            } else {
                pendingApostrophe = false
                pendingSeparator = true
            }
        }
        return result
    }

    /// An empty query matches everything: the box narrows whatever view is
    /// already there rather than being a mode of its own.
    static func matches(name: String, normalizedQuery: String) -> Bool {
        matches(normalizedName: normalize(name), normalizedQuery: normalizedQuery)
    }

    static func matches(normalizedName: String, normalizedQuery: String) -> Bool {
        guard !normalizedQuery.isEmpty else { return true }
        return normalizedName.contains(normalizedQuery)
    }
}

/// Printed collector evidence supplied by local catalogs that support exact
/// number searches. Other catalogs keep their existing name/number matching.
struct CatalogCardSearchFields: Codable, Hashable, Sendable {
    let collectorNumber: String
    let denominator: String?
    let text: String
    let collectorNumberAliases: [String]?

    init(collectorNumber: String, denominator: String?, text: String, collectorNumberAliases: [String]? = nil) {
        self.collectorNumber = SetCompletionCalculator.canonicalNumber(collectorNumber) ?? ""
        self.denominator = denominator?.lowercased()
        self.text = CardNameSearch.normalize(text)
        self.collectorNumberAliases = collectorNumberAliases
    }
}

struct CatalogCardSearchQuery: Equatable, Sendable {
    private static let fraction = try! NSRegularExpression(
        pattern: "(?<![a-z0-9])([0-9]+[a-z]?)\\s*/\\s*([a-z0-9]+(?:-[a-z0-9]+)*)(?![a-z0-9])"
    )
    let normalized: String
    private let fractions: [String]
    private let terms: [String]

    init(_ query: String) {
        normalized = CardNameSearch.normalize(query)
        let folded = query.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let source = folded as NSString
        let range = NSRange(location: 0, length: source.length)
        let matches = Self.fraction.matches(in: folded, range: range)
        fractions = matches.map { match in
            let number = source.substring(with: match.range(at: 1))
            let denominator = source.substring(with: match.range(at: 2))
            return (SetCompletionCalculator.canonicalNumber(number) ?? number) + "/" + denominator
        }
        let remainder = Self.fraction.stringByReplacingMatches(in: folded, range: range, withTemplate: " ")
        terms = CardNameSearch.normalize(remainder).split(separator: " ").map(String.init)
    }

    var scope: String { (fractions + terms).joined(separator: " ") }

    func matches(_ fields: CatalogCardSearchFields) -> Bool {
        if let aliases = fields.collectorNumberAliases {
            let query = " " + normalized + " "
            for alias in aliases {
                guard let range = query.range(of: " " + alias + " ") else { continue }
                let remainder = (query[..<range.lowerBound] + " " + query[range.upperBound...])
                    .trimmingCharacters(in: .whitespaces)
                return remainder.isEmpty || fields.text.contains(remainder)
            }
            return normalized.isEmpty || fields.text.contains(normalized)
        }
        if !fractions.isEmpty {
            guard let denominator = fields.denominator,
                  fractions.allSatisfy({ $0 == fields.collectorNumber + "/" + denominator }) else { return false }
        }
        if fractions.isEmpty, terms.count == 1, let term = terms.first, term.first?.isNumber == true,
           term.drop(while: \.isNumber).count <= 1 {
            return SetCompletionCalculator.canonicalNumber(term) == fields.collectorNumber
        }
        return terms.allSatisfy { term in
            if term.first?.isNumber == true {
                return SetCompletionCalculator.canonicalNumber(term) == fields.collectorNumber
                    || fields.text.split(separator: " ").contains(Substring(term))
            }
            return fields.text.contains(term)
        }
    }
}

enum CollectionQuery {
    static func filter(
        _ rows: [CollectionRow],
        nameQuery: String = "",
        with filters: CollectionFilters
    ) -> [CollectionRow] {
        // Normalized once, not once per row.
        let normalizedQuery = CardNameSearch.normalize(nameQuery)
        let requestedTreatmentIDs = Set(
            filters.treatmentIDs.compactMap { MagicTreatment(id: $0)?.id }
        )

        return rows.filter { row in
            let normalizedName = row.normalizedName.isEmpty
                ? CardNameSearch.normalize(row.name)
                : row.normalizedName
            guard CardNameSearch.matches(
                normalizedName: normalizedName,
                normalizedQuery: normalizedQuery
            ) else { return false }
            return matchesFilters(
                row,
                filters,
                requestedTreatmentIDs: requestedTreatmentIDs
            )
        }
    }

    private static func matchesFilters(
        _ row: CollectionRow,
        _ filters: CollectionFilters,
        requestedTreatmentIDs: Set<String>
    ) -> Bool {
        if let game = filters.game, row.game != game { return false }
        if !filters.setCodes.isEmpty, !filters.setCodes.contains(row.setFilterID) { return false }
        if !filters.variantIDs.isEmpty {
            guard let variantID = row.finishFilterVariant?.id, filters.variantIDs.contains(variantID) else { return false }
        }
        if !filters.treatmentIDs.isEmpty {
            guard !requestedTreatmentIDs.isEmpty else { return false }
            let rowTreatmentIDs = Set(
                MagicTreatmentKeyCodec.canonicalIDs(from: row.displayedMagicTreatments)
            )
            guard !rowTreatmentIDs.isDisjoint(with: requestedTreatmentIDs) else { return false }
        }
        if let minimumQuantity = filters.minimumQuantity, row.quantity < minimumQuantity {
            return false
        }
        if !filters.itemKinds.isEmpty, !filters.itemKinds.contains(row.itemKind) { return false }
        if !filters.gradingCompanies.isEmpty {
            guard let company = row.gradingCompany, filters.gradingCompanies.contains(company) else { return false }
        }
        if !filters.gradeValues.isEmpty {
            guard let grade = row.gradeValue, filters.gradeValues.contains(grade) else { return false }
        }
        if let price = filters.price, !price.matches(row.unitPrice) { return false }
        return true
    }

    static func sort(_ rows: [CollectionRow], by sort: CollectionSort) -> [CollectionRow] {
        switch sort {
        case .cardNumber:
            return rows.sorted { left, right in
                let byNumber = CollectorNumber.compare(
                    collectorNumberKey(for: left),
                    collectorNumberKey(for: right)
                )
                if byNumber != .orderedSame { return byNumber == .orderedAscending }
                return tieBreak(left, right)
            }

        case .setAndCardNumber:
            // Game first so a Pokémon release index is never weighed against a
            // Magic release date, then newest set first, then binder order.
            let keyedRows = rows.map { (row: $0, id: $0.setFilterID) }
            let releaseOrder = Dictionary(grouping: keyedRows, by: \.id).mapValues { $0.map(\.row.setReleaseOrder).max() ?? 0 }
            return keyedRows.sorted { lhs, rhs in
                let left = lhs.row, right = rhs.row
                if left.game != right.game { return left.game.rawValue < right.game.rawValue }
                let leftOrder = releaseOrder[lhs.id, default: 0], rightOrder = releaseOrder[rhs.id, default: 0]
                if leftOrder != rightOrder { return leftOrder > rightOrder }
                if lhs.id != rhs.id { return lhs.id < rhs.id }
                let byNumber = CollectorNumber.compare(
                    collectorNumberKey(for: left),
                    collectorNumberKey(for: right)
                )
                if byNumber != .orderedSame { return byNumber == .orderedAscending }
                return tieBreak(left, right)
            }.map(\.row)

        case .priceHighToLow:
            return rows.sorted { left, right in
                priceOrder(left, right) { $0 > $1 }
            }

        case .priceLowToHigh:
            return rows.sorted { left, right in
                priceOrder(left, right) { $0 < $1 }
            }
        }
    }

    /// Search, then filters, then sort — all local, against records already
    /// loaded. Changing any of them is arithmetic, never a network request.
    static func apply(
        nameQuery: String = "",
        filters: CollectionFilters,
        sort: CollectionSort,
        to rows: [CollectionRow]
    ) -> [CollectionRow] {
        self.sort(filter(rows, nameQuery: nameQuery, with: filters), by: sort)
    }

    /// Filters normally, but keeps rows that were already visible in their
    /// previous order. A price refresh streams values every second; sorting
    /// on each one would move tiles under the user's finger. Rows that newly
    /// match are sorted and placed after them.
    static func apply(
        nameQuery: String = "",
        filters: CollectionFilters,
        sort: CollectionSort,
        to rows: [CollectionRow],
        keepingOrderOf previousIDs: [String]
    ) -> [CollectionRow] {
        let filtered = filter(rows, nameQuery: nameQuery, with: filters)
        var rank: [String: Int] = [:]
        for (index, id) in previousIDs.enumerated() where rank[id] == nil { rank[id] = index }
        let kept = filtered.filter { rank[$0.id] != nil }.sorted { rank[$0.id]! < rank[$1.id]! }
        let added = self.sort(filtered.filter { rank[$0.id] == nil }, by: sort)
        return kept + added
    }

    /// Unknown is not worthless, so an unpriced card sinks to the bottom of *both*
    /// price sorts rather than sorting as zero.
    private static func priceOrder(
        _ left: CollectionRow,
        _ right: CollectionRow,
        _ compare: (Double, Double) -> Bool
    ) -> Bool {
        switch (left.unitPrice, right.unitPrice) {
        case let (l?, r?):
            return l == r ? tieBreak(left, right) : compare(l, r)
        case (nil, _?): return false
        case (_?, nil): return true
        case (nil, nil): return tieBreak(left, right)
        }
    }

    private static func tieBreak(_ left: CollectionRow, _ right: CollectionRow) -> Bool {
        if left.name != right.name { return left.name < right.name }
        return left.id < right.id
    }

    private static func collectorNumberKey(for row: CollectionRow) -> CollectorNumber.SortKey {
        row.collectorNumberSortKey == .empty
            ? CollectorNumber.key(for: row.cardNumber)
            : row.collectorNumberSortKey
    }
}

/// Collector numbers are not integers. `223`, `0218`, `GG01` and `218a` all
/// appear, so comparison splits a leading number from whatever follows and
/// compares the number numerically — otherwise `100` sorts before `9`.
enum CollectorNumber {
    struct SortKey: Equatable, Sendable {
        let prefix: String
        let number: Int?
        let suffix: String

        static let empty = SortKey(prefix: "", number: nil, suffix: "")
    }

    static func compare(_ left: String, _ right: String) -> ComparisonResult {
        compare(key(for: left), key(for: right))
    }

    static func key(for value: String) -> SortKey {
        let (prefix, number, suffix) = parts(of: value)
        return SortKey(prefix: prefix, number: number, suffix: suffix)
    }

    static func compare(_ left: SortKey, _ right: SortKey) -> ComparisonResult {
        let leftPrefix = left.prefix
        let leftNumber = left.number
        let leftSuffix = left.suffix
        let rightPrefix = right.prefix
        let rightNumber = right.number
        let rightSuffix = right.suffix

        if leftPrefix != rightPrefix {
            return leftPrefix < rightPrefix ? .orderedAscending : .orderedDescending
        }

        switch (leftNumber, rightNumber) {
        case let (l?, r?) where l != r:
            return l < r ? .orderedAscending : .orderedDescending
        case (nil, _?): return .orderedDescending
        case (_?, nil): return .orderedAscending
        default: break
        }

        if leftSuffix != rightSuffix {
            return leftSuffix < rightSuffix ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }

    /// Splits `GG01a` into ("GG", 1, "a").
    private static func parts(of value: String) -> (prefix: String, number: Int?, suffix: String) {
        let scalars = Array(value.uppercased())
        var index = 0

        var prefix = ""
        while index < scalars.count, !scalars[index].isNumber {
            prefix.append(scalars[index])
            index += 1
        }

        var digits = ""
        while index < scalars.count, scalars[index].isNumber {
            digits.append(scalars[index])
            index += 1
        }

        let suffix = String(scalars[index...])
        return (prefix, Int(digits), suffix)
    }
}
