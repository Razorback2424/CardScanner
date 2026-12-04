import CryptoKit
import Foundation

enum PokemonTCGCSVError: Error {
    case unsupportedSet, invalidResponse, identityMismatch, retryLater
}

struct PokemonTCGCSVSnapshot: Codable, Sendable {
    let schemaVersion: Int
    let setID: String
    let feedBuild: String
    let fetchedAt: Date
    var validatedAt: Date
    let valuesByCardID: [String: Double]
    var valuesByProductLane: [String: Double]? = nil
    var legacyPositiveOnly: Bool? = nil
    var retainedAfterRefreshFailure: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case schemaVersion, setID, feedBuild, fetchedAt, validatedAt, valuesByCardID, valuesByProductLane, legacyPositiveOnly
    }

    static func productLaneKey(productID: Int, lane: String) -> String { "\(productID)|\(lane)" }

    func quote(cardID: String, variant: PhysicalVariant?, printRun: PokemonPrintRun?, now: Date = .now) -> PriceLookup? {
        guard let mapping = PokemonTCGCSVMapping.entry(cardID: cardID, variant: variant, printRun: printRun) else { return nil }
        return quote(for: mapping, variant: variant, printRun: printRun, now: now)
    }

    func quote(for mapping: PokemonTCGCSVMapping.Entry, variant: PhysicalVariant?,
               printRun: PokemonPrintRun?, now: Date = .now) -> PriceLookup? {
        guard mapping.setID == setID,
              mapping.matches(variant: variant, printRun: printRun),
              fetchedAt <= now else { return nil }
        let amount: Double?
        if let valuesByProductLane {
            amount = valuesByProductLane[Self.productLaneKey(productID: mapping.productID, lane: mapping.lane)]
        } else {
            // Legacy v1 snapshots only recorded Holofoil amounts keyed by card ID.
            guard mapping.lane == "Holofoil" else { return nil }
            amount = valuesByCardID[mapping.cardID]
        }
        let identity = PokemonResolvedMarketMapping.legacySet(mapping).catalogIdentity
        guard let amount else {
            return retainedAfterRefreshFailure != true && legacyPositiveOnly != true && PriceDisplay.freshness(asOf: fetchedAt, now: now) == .current
                ? .unavailable(.tcgCSV, catalogIdentity: identity) : nil
        }
        return .price(NormalizedPrice(
            unitMarketPriceUSD: amount, currencyCode: "USD", source: .tcgCSV,
            sourceVariantID: mapping.sourceVariantID, sourceUpdatedAt: nil, fetchedAt: fetchedAt,
            catalogIdentity: identity,
            retainedAfterRefreshFailure: retainedAfterRefreshFailure
        ))
    }
}

protocol PokemonTCGCSVPriceSource: Sendable {
    func snapshot(setID: String, retry: Bool) async throws -> PokemonTCGCSVSnapshot
}

/// Projects reviewed Pokémon set prices from the same provider groups used by
/// exact product lookups. Prior installations can import positive set quotes.
struct PokemonTCGCSVPriceService: PokemonTCGCSVPriceSource {
    static let shared = PokemonTCGCSVPriceService(transport: .shared)
    private let transport: TCGCSVProductPriceSource
    private let legacyFiles: TCGCSVSnapshotFiles

    init(transport: TCGCSVProductPriceSource, legacyFiles: TCGCSVSnapshotFiles? = nil) {
        self.transport = transport
        self.legacyFiles = legacyFiles ?? .live("TCGCSV-v1", byteLimit: 8 * 1_024 * 1_024)
    }

    init(session: URLSession = TCGCSVPriceMirror.session, baseURL: URL? = TCGCSVPriceMirror.baseURL,
         cacheDirectory: URL? = nil, now: @escaping @Sendable () -> Date = { .now },
         spacing: TimeInterval = 0.1, marker: TCGCSVMirrorBuildMarker? = nil) {
        self.init(transport: TCGCSVProductPriceSource(baseURL: baseURL, session: session,
            cacheDirectory: cacheDirectory, now: now, marker: marker, spacing: spacing),
            legacyFiles: cacheDirectory.map { .init(directory: $0, legacyDirectory: nil, byteLimit: .max) })
    }

    func snapshot(setID: String, retry: Bool = false) async throws -> PokemonTCGCSVSnapshot {
        let key = setID.lowercased()
        guard let groupID = PokemonTCGCSVMapping.groupID(for: key) else {
            throw PokemonTCGCSVError.unsupportedSet
        }
        let name = key + ".json"
        let raw = try await transport.groupSnapshot(category: 3, group: groupID, retry: retry, loadLegacy: {
            loadLegacy(setID: key, groupID: groupID, name: name)
        }, retireLegacy: {
            try? FileManager.default.removeItem(at: legacyFiles.directory.appendingPathComponent(name))
            if let directory = legacyFiles.legacyDirectory {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        })
        try Task.checkCancellation()
        guard let build = raw.sourceBuild else { throw PokemonTCGCSVError.invalidResponse }
        var result = try Self.project(products: raw.products, prices: raw.prices, setID: key, groupID: groupID,
                                      feedBuild: build, fetchedAt: raw.fetchedAt)
        result.validatedAt = raw.validatedAt ?? raw.fetchedAt
        result.legacyPositiveOnly = raw.legacyPositiveOnly
        result.retainedAfterRefreshFailure = raw.retainedAfterRefreshFailure
        return result
    }

    private func loadLegacy(setID: String, groupID: Int, name: String) -> TCGCSVProductPriceSource.Snapshot? {
        guard let saved: PokemonTCGCSVSnapshot = legacyFiles.read(name, maxBytes: 8 * 1_024 * 1_024, validating: {
            $0.schemaVersion == 1 && $0.setID == setID && TCGCSVPriceMirror.timestamp($0.feedBuild) != nil
                && $0.valuesByCardID.allSatisfy { cardID, amount in
                    PokemonTCGCSVMapping.entries.contains {
                        $0.cardID == cardID && $0.groupID == groupID && $0.lane == "Holofoil"
                    } && amount >= 0 && Money(rounding: amount) != nil
                }
        }) else { return nil }
        // The released v1 set reader admitted these fixed Holofoil product bindings.
        // Only its positive Holofoil observations are portable to the shared cache.
        let mappings = PokemonTCGCSVMapping.entries.filter { $0.setID == setID }
        var productIDs = Set<Int>()
        let products = mappings.compactMap { mapping -> TCGCSVProductPriceSource.Product? in
            guard productIDs.insert(mapping.productID).inserted else { return nil }
            return .init(productId: mapping.productID, categoryId: 3, groupId: groupID,
                         name: mapping.productName, extendedData: [.init(name: "Number", value: mapping.printedNumber)])
        }
        let prices = mappings.compactMap { mapping -> TCGCSVProductPriceSource.Price? in
            guard mapping.lane == "Holofoil", let amount = saved.valuesByCardID[mapping.cardID] else { return nil }
            return .init(productId: mapping.productID, subTypeName: "Holofoil", marketPrice: amount)
        }
        return .init(products: products, prices: prices, fetchedAt: saved.fetchedAt,
                     sourceBuild: saved.feedBuild, validatedAt: saved.validatedAt, legacyPositiveOnly: true)
    }

    static func decodeSnapshot(
        products: Data, prices: Data, setID: String, feedBuild: String, fetchedAt: Date
    ) throws -> PokemonTCGCSVSnapshot {
        guard let groupID = PokemonTCGCSVMapping.groupID(for: setID) else {
            throw PokemonTCGCSVError.unsupportedSet
        }
        let productResponse = try JSONDecoder().decode(Response<TCGCSVProductPriceSource.Product>.self, from: products)
        let priceResponse = try JSONDecoder().decode(Response<TCGCSVProductPriceSource.Price>.self, from: prices)
        guard productResponse.success, productResponse.errors.isEmpty,
              priceResponse.success, priceResponse.errors.isEmpty,
              productResponse.totalItems.map({ $0 == productResponse.results.count }) ?? true,
              priceResponse.totalItems.map({ $0 == priceResponse.results.count }) ?? true else {
            throw PokemonTCGCSVError.invalidResponse
        }
        return try project(products: productResponse.results, prices: priceResponse.results, setID: setID,
                           groupID: groupID, feedBuild: feedBuild, fetchedAt: fetchedAt)
    }

    private static func project(products: [TCGCSVProductPriceSource.Product], prices: [TCGCSVProductPriceSource.Price],
                                setID: String, groupID: Int, feedBuild: String, fetchedAt: Date) throws -> PokemonTCGCSVSnapshot {
        try project(
            products: products,
            prices: prices,
            entries: PokemonTCGCSVMapping.entries.filter { $0.setID == setID },
            setID: setID,
            groupID: groupID,
            feedBuild: feedBuild,
            fetchedAt: fetchedAt
        )
    }

    static func project(products: [TCGCSVProductPriceSource.Product], prices: [TCGCSVProductPriceSource.Price],
                        entries: [PokemonTCGCSVMapping.Entry], setID: String, groupID: Int,
                        feedBuild: String, fetchedAt: Date) throws -> PokemonTCGCSVSnapshot {
        let productsByID = Dictionary(grouping: products, by: \.productId)
        let pricesByID = Dictionary(grouping: prices, by: \.productId)
        let matchingEntries = entries.filter { $0.setID == setID }
        let entryCountsByCardID = Dictionary(matchingEntries.map { ($0.cardID, 1) }, uniquingKeysWith: +)
        var values: [String: Double] = [:]
        var laneValues: [String: Double] = [:]
        for mapping in matchingEntries {
            guard let matched = productsByID[mapping.productID], matched.count == 1,
                  let product = matched.first, product.categoryId == 3, product.groupId == groupID,
                  matchesProductName(product.name, mapping: mapping),
                  product.extendedData.filter({ $0.name == "Number" }).count == 1,
                  let number = product.extendedData.first(where: { $0.name == "Number" })?.value,
                  normalizedNumber(number) == normalizedNumber(mapping.printedNumber) else {
                throw PokemonTCGCSVError.identityMismatch
            }
            let rows = (pricesByID[mapping.productID] ?? []).filter { $0.subTypeName == mapping.lane }
            guard rows.count <= 1 else { throw PokemonTCGCSVError.invalidResponse }
            if let amount = rows.first?.marketPrice {
                guard amount.isFinite, amount >= 0 else { throw PokemonTCGCSVError.invalidResponse }
                laneValues[PokemonTCGCSVSnapshot.productLaneKey(productID: mapping.productID, lane: mapping.lane)] = amount
                if mapping.lane == "Holofoil" || entryCountsByCardID[mapping.cardID] == 1 {
                    values[mapping.cardID] = amount
                }
            }
        }
        return PokemonTCGCSVSnapshot(
            schemaVersion: 1, setID: setID, feedBuild: feedBuild,
            fetchedAt: fetchedAt, validatedAt: fetchedAt,
            valuesByCardID: values, valuesByProductLane: laneValues
        )
    }

    private static func matchesProductName(_ name: String, mapping: PokemonTCGCSVMapping.Entry) -> Bool {
        let normalized = normalizedName(name)
        return normalized == normalizedName(mapping.productName)
            || (mapping.cardID == "30th-c-021" && mapping.productID == 716202
                && normalized == normalizedName("N (Supporter)"))
    }

    private static func normalizedName(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "&", with: "and")
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    private static func normalizedNumber(_ value: String) -> String {
        value.split(separator: "/").map { Int($0).map(String.init) ?? String($0) }.joined(separator: "/")
    }

    private struct Response<T: Decodable>: Decodable {
        let success: Bool
        let errors: [String]
        let totalItems: Int?
        let results: [T]
    }
}

/// Exact TCGplayer bindings from the bundled Pokémon product catalogs.
struct PokemonReviewedMarketProduct: Sendable, Equatable {
    let setID: String
    let groupID: Int
    let productID: Int
    let cardName: String
    let marketName: String
    let number: String
    let variant: PhysicalVariant
    let printing: String
    let allowsMissingMarketNumber: Bool

    private struct PrizePackResource: Decodable {
        let schemaVersion: Int
        let groupID: Int
        let entries: [Entry]

        struct Entry: Decodable {
            let cardID: String
            let cardName: String
            let number: String
            let variantID: String
            let productID: Int
            let marketName: String
            let printing: String
        }
    }

    private static let prizePacks: [String: [Self]] = {
        guard let url = Bundle.main.url(forResource: "pokemon-prize-pack-printings", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let resource = try? JSONDecoder().decode(PrizePackResource.self, from: data),
              resource.schemaVersion == 1, resource.groupID == 22880,
              Set(resource.entries.map(\.productID)).count == resource.entries.count else { return [:] }
        var entries: [String: [Self]] = [:]
        for entry in resource.entries {
            guard entry.productID > 0, !entry.marketName.isEmpty,
                  let variant = PokemonCatalogStampVariant.resolving(entry.variantID),
                  variant.id == entry.variantID,
                  let separator = entry.cardID.lastIndex(of: "-"),
                  ["Normal", "Holofoil"].contains(entry.printing),
                  entries[entry.cardID]?.contains(where: { $0.variant.id == variant.id }) != true else { return [:] }
            entries[entry.cardID, default: []].append(Self(entry, variant: variant,
                setID: String(entry.cardID[..<separator]), groupID: resource.groupID))
        }
        return entries
    }()

    static func prizePackVariants(for card: TCGdexCard) -> [PhysicalVariant] {
        (prizePacks[card.id] ?? []).filter {
            $0.setID == card.set.id && $0.matches(name: card.name, number: card.localId)
        }.map(\.variant)
    }

    static let setIDs = PokemonBattleDeckFinishCatalog.setIDs.union([PokemonM26Catalog.setID])
        .union(PokemonDeltaReignCatalog.setIDs)

    static func usesReviewedVariantsOnly(cardID: String, setID: String? = nil) -> Bool {
        setID == PokemonM26Catalog.setID || PokemonM26Catalog.entry(cardID: cardID) != nil
            || PokemonDeltaReignCatalog.card(cardID)?.isPromo == true
    }

    static func entry(cardID: String, variantID: String?) -> Self? {
        if let prizePack = prizePacks[cardID]?.first(where: { $0.variant.id == variantID }) { return prizePack }
        if let m26 = PokemonM26Catalog.entry(cardID: cardID), m26.variant.id == variantID { return .init(m26) }
        if let card = PokemonDeltaReignCatalog.card(cardID) { return .init(card, variantID: variantID) }
        return PokemonBattleDeckFinishCatalog.entry(cardID: cardID, variantID: variantID).map(Self.init)
    }

    static func entry(for summary: CatalogCardSummary, variantID: String? = nil) -> Self? {
        if summary.game == .pokemon, summary.pokemonPrintRun == nil,
           let prizePack = prizePacks[summary.providerID]?.first(where: {
               $0.variant.id == (variantID ?? summary.masterSetVariant?.id)
                   && $0.setID == summary.setID.providerID
                   && $0.matches(name: summary.name, number: summary.collectorNumber)
           }) { return prizePack }
        if let m26 = PokemonM26Catalog.entry(for: summary) { return .init(m26) }
        if let card = PokemonDeltaReignCatalog.card(for: summary) {
            return .init(card, variantID: variantID ?? summary.masterSetVariant?.id)
        }
        return PokemonBattleDeckFinishCatalog.entry(for: summary, variantID: variantID).map(Self.init)
    }

    static func entry(for card: TCGdexCard, variantID: String?) -> Self? {
        if let prizePack = prizePacks[card.id]?.first(where: {
            $0.variant.id == variantID && $0.setID == card.set.id
                && $0.matches(name: card.name, number: card.localId)
        }) { return prizePack }
        if let m26 = PokemonM26Catalog.entry(for: card), m26.variant.id == variantID { return .init(m26) }
        if let delta = PokemonDeltaReignCatalog.card(for: card) { return .init(delta, variantID: variantID) }
        return PokemonBattleDeckFinishCatalog.entries(for: card)
            .first { $0.variant.id == variantID }.map(Self.init)
    }

    static func printing(productID: Int, variantID: String?) -> String? {
        prizePacks.values.lazy.flatMap { $0 }.first { $0.productID == productID && $0.variant.id == variantID }?.printing
            ?? PokemonDeltaReignCatalog.printing(productID: productID, variantID: variantID)?.finish.printing
            ?? PokemonBattleDeckFinishCatalog.entry(productID: productID, variantID: variantID)?.printing.rawValue
    }

    static let allBundledEntries: [(cardID: String, product: Self)] = {
        var result: [(cardID: String, product: Self)] = []
        for (cardID, entries) in prizePacks {
            for product in entries {
                result.append((cardID, product))
            }
        }
        for entry in PokemonM26Catalog.entries {
            result.append((entry.cardID, Self(entry)))
        }
        for card in PokemonDeltaReignCatalog.cards {
            for printing in card.printings {
                if let product = Self(card, variantID: printing.variant.id) {
                    result.append((card.cardID, product))
                }
            }
        }
        for entry in PokemonBattleDeckFinishCatalog.entries + PokemonBattleDeckFinishCatalog.normalEntries {
            result.append((entry.cardID, Self(entry)))
        }
        return result
    }()

    func matches(name: String, number: String) -> Bool {
        CatalogIdentityNormalization.canonicalText(name) == CatalogIdentityNormalization.canonicalText(cardName)
            && ProductCatalogIdentity.numbersMatch(self.number, number)
    }

    private init(_ entry: PrizePackResource.Entry, variant: PhysicalVariant, setID: String, groupID: Int) {
        self.setID = setID
        self.groupID = groupID
        productID = entry.productID
        cardName = entry.cardName
        marketName = entry.marketName
        number = entry.number
        self.variant = variant
        printing = entry.printing
        allowsMissingMarketNumber = false
    }

    private init(_ m26: PokemonM26Catalog.Entry) {
        setID = PokemonM26Catalog.setID
        groupID = PokemonM26Catalog.groupID
        productID = m26.productID
        cardName = m26.name
        marketName = m26.name
        number = m26.number
        variant = m26.variant
        printing = m26.printing.rawValue
        allowsMissingMarketNumber = false
    }

    private init(_ deck: PokemonBattleDeckFinishCatalog.Entry) {
        setID = deck.setID
        groupID = deck.groupID
        productID = deck.productID
        cardName = deck.name
        marketName = deck.marketName
        number = deck.printedNumber
        variant = deck.variant
        printing = deck.printing.rawValue
        allowsMissingMarketNumber = false
    }

    private init?(_ card: PokemonDeltaReignCatalog.Card, variantID: String?) {
        guard let finish = card.printings.first(where: { $0.variant.id == variantID }),
              let productID = finish.productID, let marketName = finish.marketName else { return nil }
        setID = card.setID
        groupID = card.groupID
        self.productID = productID
        cardName = card.name
        self.marketName = marketName
        number = card.number
        variant = finish.variant
        printing = finish.finish.printing
        allowsMissingMarketNumber = finish.marketNumberMayBeMissing == true
    }
}

struct PokemonMarketMappingTable: Sendable, Equatable {
    private struct PrintingKey: Hashable, Sendable {
        let cardID: String
        let printRun: PokemonPrintRun?
    }

    static let empty = Self(revision: nil, digest: nil, entries: [])

    let revision: Int?
    let digest: String?
    let entries: [PokemonCatalogMarketMapping]
    private let byPrinting: [PrintingKey: [String: PokemonCatalogMarketMapping]]
    private let identityByEntry: [PokemonCatalogMarketMapping: String]

    init(revision: Int?, digest: String?, entries: [PokemonCatalogMarketMapping]) {
        self.revision = revision
        self.digest = digest
        let compatible = entries.filter(\.hasCompatibleFinishAndEdition)
        self.entries = compatible
        var indexed: [PrintingKey: [String: PokemonCatalogMarketMapping]] = [:]
        var identities: [PokemonCatalogMarketMapping: String] = [:]
        identities.reserveCapacity(compatible.count)
        for entry in compatible {
            let printRun = entry.printRun.flatMap(PokemonPrintRun.init(rawValue:))
            let key = PrintingKey(cardID: entry.providerCardID.lowercased(), printRun: printRun)
            indexed[key, default: [:]][entry.variantID] = entry
            identities[entry] = PokemonResolvedMarketMapping.signed(entry).catalogIdentity
        }
        self.byPrinting = indexed
        self.identityByEntry = identities
    }

    func catalogIdentity(for entry: PokemonCatalogMarketMapping) -> String {
        identityByEntry[entry] ?? PokemonResolvedMarketMapping.signed(entry).catalogIdentity
    }

    func mapping(cardID: String, variantID: String?, printRun: PokemonPrintRun?) -> PokemonCatalogMarketMapping? {
        guard let variantID else { return nil }
        return byPrinting[PrintingKey(cardID: cardID.lowercased(), printRun: printRun)]?[variantID]
    }

    func variantIDs(cardID: String, printRun: PokemonPrintRun?) -> [String] {
        byPrinting[PrintingKey(cardID: cardID.lowercased(), printRun: printRun)]?.keys.sorted() ?? []
    }
}

enum PokemonResolvedMarketMapping: Sendable, Equatable {
    case signed(PokemonCatalogMarketMapping)
    case reviewedProduct(cardID: String, product: PokemonReviewedMarketProduct)
    case legacySet(PokemonTCGCSVMapping.Entry)

    private struct IdentityDigestPayload: Encodable {
        let kind: String
        let cardID: String
        let variantID: String
        let printRun: String
        let groupID: Int
        let productID: Int
        let lane: String
        let marketName: String?
        let number: String?
    }

    var groupID: Int {
        switch self {
        case let .signed(mapping): return mapping.tcgplayerGroupID
        case let .reviewedProduct(_, product): return product.groupID
        case let .legacySet(entry): return entry.groupID
        }
    }

    var productID: Int {
        switch self {
        case let .signed(mapping): return mapping.tcgplayerProductID
        case let .reviewedProduct(_, product): return product.productID
        case let .legacySet(entry): return entry.productID
        }
    }

    var lane: String {
        switch self {
        case let .signed(mapping): return mapping.lane
        case let .reviewedProduct(_, product): return product.printing
        case let .legacySet(entry): return entry.lane
        }
    }

    var catalogIdentity: String {
        let payload: IdentityDigestPayload
        switch self {
        case let .signed(mapping):
            payload = IdentityDigestPayload(
                kind: "signed",
                cardID: mapping.providerCardID.lowercased(),
                variantID: mapping.variantID,
                printRun: mapping.printRun ?? "",
                groupID: mapping.tcgplayerGroupID,
                productID: mapping.tcgplayerProductID,
                lane: mapping.lane,
                marketName: nil,
                number: nil
            )
        case let .reviewedProduct(cardID, product):
            payload = IdentityDigestPayload(
                kind: "reviewed",
                cardID: cardID.lowercased(),
                variantID: product.variant.id,
                printRun: "",
                groupID: product.groupID,
                productID: product.productID,
                lane: product.printing,
                marketName: product.marketName,
                number: product.number
            )
        case let .legacySet(entry):
            payload = IdentityDigestPayload(
                kind: "legacy",
                cardID: entry.cardID.lowercased(),
                variantID: entry.sourceVariantID,
                printRun: "",
                groupID: entry.groupID,
                productID: entry.productID,
                lane: entry.lane,
                marketName: entry.productName,
                number: entry.printedNumber
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try! encoder.encode(payload)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func resolve(
        cardID: String,
        variant: PhysicalVariant?,
        printRun: PokemonPrintRun?,
        signedMappings: PokemonMarketMappingTable
    ) -> Self? {
        if let signed = signedMappings.mapping(cardID: cardID, variantID: variant?.id, printRun: printRun) {
            return .signed(signed)
        }
        if printRun == nil, let product = PokemonReviewedMarketProduct.entry(cardID: cardID, variantID: variant?.id) {
            return .reviewedProduct(cardID: cardID, product: product)
        }
        if let legacy = PokemonTCGCSVMapping.entry(cardID: cardID, variant: variant, printRun: printRun) {
            return .legacySet(legacy)
        }
        return nil
    }

    static func authorityDescriptors(
        signedMappings: PokemonMarketMappingTable
    ) -> (identityByPriceKey: [String: String], legacySourceVariantIDsByPriceKey: [String: Set<String>]) {
        var identities: [String: String] = [:]
        var legacySourceVariantIDs: [String: Set<String>] = [:]
        var bundledProductLaneByKey: [String: (productID: Int, lane: String, sourceVariantIDs: Set<String>)] = [:]

        for entry in PokemonTCGCSVMapping.entries {
            guard let variantID = entry.variantID else { continue }
            let resolvedIdentity = Self.legacySet(entry).catalogIdentity
            let svids: Set<String> = [entry.sourceVariantID, "tcgplayer:\(entry.productID):\(entry.lane)"]
            for printRun in entry.acceptedPrintRuns {
                let storageID = PriceFallbackQuoteResolver.printingID(for: entry.cardID, pokemonPrintRun: printRun)
                let key = PriceRecord.key(game: .pokemon, printingID: storageID, variantID: variantID)
                identities[key] = resolvedIdentity
                legacySourceVariantIDs[key, default: []].formUnion(svids)
                bundledProductLaneByKey[key] = (entry.productID, entry.lane, svids)
            }
        }

        for item in PokemonReviewedMarketProduct.allBundledEntries {
            let key = PriceRecord.key(game: .pokemon, printingID: item.cardID, variantID: item.product.variant.id)
            let resolved = Self.reviewedProduct(cardID: item.cardID, product: item.product)
            identities[key] = resolved.catalogIdentity
            let svids: Set<String> = ["tcgplayer:\(item.product.productID):\(item.product.printing)"]
            legacySourceVariantIDs[key, default: []].formUnion(svids)
            bundledProductLaneByKey[key] = (item.product.productID, item.product.printing, svids)
        }

        for entry in signedMappings.entries {
            let printRun = entry.printRun.flatMap(PokemonPrintRun.init(rawValue:))
            let storageID = PriceFallbackQuoteResolver.printingID(for: entry.providerCardID, pokemonPrintRun: printRun)
            let key = PriceRecord.key(game: .pokemon, printingID: storageID, variantID: entry.variantID)
            identities[key] = signedMappings.catalogIdentity(for: entry)
            if let bundled = bundledProductLaneByKey[key] {
                if bundled.productID == entry.tcgplayerProductID && bundled.lane == entry.lane {
                    legacySourceVariantIDs[key, default: []].formUnion(bundled.sourceVariantIDs)
                } else {
                    legacySourceVariantIDs.removeValue(forKey: key)
                }
            }
        }

        return (identities, legacySourceVariantIDs)
    }
}

/// Exact-identity fallback policy shared by all price surfaces. No recognition work.
struct PokemonMarketPriceResolver: Sendable {
    let source: any PokemonTCGCSVPriceSource
    let productSource: TCGCSVProductPriceSource
    private let marketMappings: @Sendable () -> PokemonMarketMappingTable

    init(source: any PokemonTCGCSVPriceSource = PokemonTCGCSVPriceService.shared,
         productSource: TCGCSVProductPriceSource = .shared,
         catalogCoordinator: PokemonCatalogCoordinator? = nil,
         marketMappings: (@Sendable () -> PokemonMarketMappingTable)? = nil) {
        self.source = source
        self.productSource = productSource
        if let marketMappings {
            self.marketMappings = marketMappings
        } else if let catalogCoordinator {
            self.marketMappings = { catalogCoordinator.marketMappingsSnapshot }
        } else {
            self.marketMappings = { .empty }
        }
    }

    /// Share one publication check per set for the whole collection pass,
    /// including a second attempt through its fallback lane.
    func forRefresh(retry: Bool) -> Self {
        Self(
            source: PokemonTCGCSVRefreshSource(source: source, retry: retry),
            productSource: productSource,
            marketMappings: marketMappings
        )
    }

    func resolvedMapping(
        cardID: String,
        game: CardGame,
        variant: PhysicalVariant?,
        printRun: PokemonPrintRun?
    ) -> PokemonResolvedMarketMapping? {
        guard game == .pokemon else { return nil }
        return PokemonResolvedMarketMapping.resolve(
            cardID: cardID,
            variant: variant,
            printRun: printRun,
            signedMappings: marketMappings()
        )
    }

    func quote(
        for resolved: PokemonResolvedMarketMapping,
        cardID: String,
        variant: PhysicalVariant?,
        printRun: PokemonPrintRun?,
        minimumFetchedAt: Date? = nil,
        allowsStaleFallback: Bool = true,
        retry: Bool = false
    ) async throws -> PriceLookup? {
        let lookup: PriceLookup?
        switch resolved {
        case let .signed(mapping):
            guard mapping.hasCompatibleFinishAndEdition else { throw PriceQuoteError.identityMismatch }
            lookup = try await productSource.quoteReviewedProduct(
                category: 3,
                group: mapping.tcgplayerGroupID,
                productID: mapping.tcgplayerProductID,
                lane: mapping.lane,
                minimumFetchedAt: minimumFetchedAt,
                allowsStaleFallback: allowsStaleFallback
            )
        case let .reviewedProduct(_, product):
            lookup = try await productSource.quote(
                category: 3,
                group: product.groupID,
                productID: product.productID,
                name: product.marketName,
                number: product.number,
                lane: product.printing,
                minimumFetchedAt: minimumFetchedAt,
                allowsMissingNumber: product.allowsMissingMarketNumber,
                allowsStaleFallback: allowsStaleFallback
            )
        case let .legacySet(mapping):
            let snapshot = try await source.snapshot(setID: mapping.setID, retry: retry)
            try Task.checkCancellation()
            lookup = snapshot.quote(for: mapping, variant: variant, printRun: printRun)
        }
        try Task.checkCancellation()
        guard resolvedMapping(cardID: cardID, game: .pokemon, variant: variant, printRun: printRun) == resolved else {
            throw PriceQuoteError.identityMismatch
        }
        guard let lookup else { return nil }
        return lookup.withCatalogIdentity(resolved.catalogIdentity)
    }

    func fallback(
        cardID: String, game: CardGame, variant: PhysicalVariant?, printRun: PokemonPrintRun?,
        retry: Bool = false, minimumFetchedAt: Date? = nil, allowsStaleFallback: Bool = true
    ) async throws -> PriceLookup? {
        guard let resolved = resolvedMapping(cardID: cardID, game: game, variant: variant, printRun: printRun) else {
            return nil
        }
        return try await quote(
            for: resolved,
            cardID: cardID,
            variant: variant,
            printRun: printRun,
            minimumFetchedAt: minimumFetchedAt,
            allowsStaleFallback: allowsStaleFallback,
            retry: retry
        )
    }

    func quote(for product: PokemonReviewedMarketProduct, cardID: String? = nil,
               minimumFetchedAt: Date? = nil, allowsStaleFallback: Bool = true) async throws -> PriceLookup {
        let raw = try await productSource.quote(category: 3, group: product.groupID, productID: product.productID,
            name: product.marketName, number: product.number, lane: product.printing,
            minimumFetchedAt: minimumFetchedAt, allowsMissingNumber: product.allowsMissingMarketNumber,
            allowsStaleFallback: allowsStaleFallback)
        try Task.checkCancellation()
        guard let resolvedCardID = cardID ?? PokemonReviewedMarketProduct.allBundledEntries.first(where: {
            $0.product == product
        })?.cardID else {
            return raw
        }
        let resolved = resolvedMapping(cardID: resolvedCardID, game: .pokemon, variant: product.variant, printRun: nil)
        if let active = resolved, active != .reviewedProduct(cardID: resolvedCardID, product: product) {
            // If a signed mapping replaced this reviewed product mid-flight, let the signed authority win cleanly.
            guard active.groupID == product.groupID,
                  active.productID == product.productID,
                  active.lane == product.printing else {
                throw PriceQuoteError.identityMismatch
            }
            return raw.withCatalogIdentity(active.catalogIdentity)
        }
        let expected = resolved ?? .reviewedProduct(cardID: resolvedCardID, product: product)
        return raw.withCatalogIdentity(expected.catalogIdentity)
    }

    func price(for card: IdentifiedCard, variant: PhysicalVariant?, printRun: PokemonPrintRun?) async -> PriceLookup {
        let catalog = CardPricing.price(
            for: card, variant: variant, magicTreatments: card.magicTreatments(for: variant), pokemonPrintRun: printRun
        )
        if case let .price(price) = catalog, price.currencyCode == "USD" { return catalog }
        return (try? await fallback(cardID: card.providerID, game: card.game, variant: variant, printRun: printRun)) ?? catalog
    }
}

private actor PokemonTCGCSVRefreshSource: PokemonTCGCSVPriceSource {
    let source: any PokemonTCGCSVPriceSource
    let retry: Bool
    private var tasks: [String: Task<PokemonTCGCSVSnapshot, Error>] = [:]

    init(source: any PokemonTCGCSVPriceSource, retry: Bool) {
        self.source = source
        self.retry = retry
    }

    func snapshot(setID: String, retry: Bool) async throws -> PokemonTCGCSVSnapshot {
        let key = setID.lowercased()
        let task: Task<PokemonTCGCSVSnapshot, Error>
        if let pending = tasks[key] { task = pending }
        else {
            task = Task { try await source.snapshot(setID: key, retry: self.retry) }
            tasks[key] = task
        }
        return try await task.valueForCurrentWaiter()
    }
}
