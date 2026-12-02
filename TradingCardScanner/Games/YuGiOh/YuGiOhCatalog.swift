import Foundation

enum YuGiOhEdition: String, CaseIterable, Codable, Sendable {
    case first = "yugioh1stEdition", unlimited = "yugiohUnlimited", limited = "yugiohLimited"
    var tcgplayerSubtype: String {
        switch self { case .first: "1st Edition"; case .unlimited: "Unlimited"; case .limited: "Limited" }
    }
}

struct YuGiOhCatalog: Sendable {
    struct SetInfo: Hashable, Sendable {
        let groupID: Int; let name: String; let abbreviation: String; let releaseDate: Date?
        let referenceID: String?
        var providerID: String {
            if let referenceID { return "yugioh-release:" + referenceID }
            return "tcgplayer-group:\(groupID)"
        }
    }
    struct Card: Hashable, Sendable { let id: UUID; let name: String; let passcodes: Set<Int> }
    struct Printing: Hashable, Sendable {
        /// Printing-family coverage only. Edition membership and coverage stay
        /// independent. This value travels inside the hashed/signed catalog.
        struct FamilyEvidence: Hashable, Decodable, Sendable {
            let rule: String; let url: String; let sha256: String; let count: Int
            let capturedAt: String; let productsSHA256: String
            let groupID: Int; let codePrefix: String; let language: String; let rarities: [String]
            var isReviewed: Bool {
                guard rule == "konami-release-family-v1", count > 0, groupID > 0, language == "en",
                      !rarities.isEmpty, Set(rarities).count == rarities.count, rarities.allSatisfy({ !$0.isEmpty }),
                      codePrefix.range(of: "^[A-Z0-9]{2,4}-(?:EN|E)?$", options: .regularExpression) != nil,
                      [sha256, productsSHA256].allSatisfy({ $0.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }),
                      let source = URLComponents(string: url), source.scheme == "https", source.host == "www.db.yugioh-card.com",
                      source.user == nil, source.password == nil, source.port == nil, source.fragment == nil,
                      source.path == "/yugiohdb/card_search.action" else { return false }
                let queries = source.queryItems ?? []
                guard Set(queries.map(\.name)).count == queries.count else { return false }
                let values = Dictionary(uniqueKeysWithValues: queries.map { ($0.name, $0.value ?? "") })
                return values["ope"] == "1" && values["request_locale"] == "en" && values["rp"] == "99999"
                    && values["pid"]?.range(of: "^[0-9]+$", options: .regularExpression) != nil
            }
        }
        struct Membership: Hashable, Decodable, Sendable {
            let e: YuGiOhEdition; let t: String; let q: Double?; let h: String?; let s: String?; let st: String?
        }
        // Indexes and temporary Browse groupings share a single immutable
        // payload instead of copying every field into each dictionary/array.
        // Keep value-based equality (including every persisted field) so
        // parity and same-generation transition checks retain their meaning.
        private struct Value: Hashable, Sendable {
            let id: UUID
            let code: String
            let set: SetInfo
            let card: Card
            let isReference: Bool
            let rarity: String
            let artLabel: String?
            let productID: Int?
            let productName: String
            let marketGroupID: Int?
            let physicalRarity: String?
            let officialName: String?
            let officialProductName: String?
            let editions: [YuGiOhEdition]
            let coverageVerified: Bool
            let editionEvidence: String?
            let pricedEditions: [YuGiOhEdition]
            let membership: [Membership]
            let identityReason: String?
            let canonicalLinkStatus: String?
            let familyEvidence: FamilyEvidence?
            /// The catalog's one image string. Both URLs are derived from it on
            /// access instead of retaining two URL objects per printing.
            let imageSource: String?
        }

        private final class Storage: Sendable {
            let value: Value
            init(_ value: Value) { self.value = value }
        }

        private let storage: Storage

        init(
            id: UUID, code: String, set: SetInfo, card: Card, isReference: Bool, rarity: String,
            artLabel: String?, productID: Int?, productName: String, marketGroupID: Int?,
            physicalRarity: String?, officialName: String?, officialProductName: String?,
            editions: [YuGiOhEdition], coverageVerified: Bool, editionEvidence: String?,
            pricedEditions: [YuGiOhEdition], membership: [Membership], identityReason: String?,
            canonicalLinkStatus: String?, familyEvidence: FamilyEvidence?, imageSource: String?
        ) {
            storage = Storage(Value(
                id: id, code: code, set: set, card: card, isReference: isReference, rarity: rarity,
                artLabel: artLabel, productID: productID, productName: productName,
                marketGroupID: marketGroupID, physicalRarity: physicalRarity, officialName: officialName,
                officialProductName: officialProductName, editions: editions,
                coverageVerified: coverageVerified, editionEvidence: editionEvidence,
                pricedEditions: pricedEditions, membership: membership, identityReason: identityReason,
                canonicalLinkStatus: canonicalLinkStatus, familyEvidence: familyEvidence,
                imageSource: imageSource
            ))
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.storage === rhs.storage || lhs.storage.value == rhs.storage.value
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(storage.value)
        }

        var id: UUID { storage.value.id }
        var code: String { storage.value.code }
        var set: SetInfo { storage.value.set }
        var card: Card { storage.value.card }
        var isReference: Bool { storage.value.isReference }
        var rarity: String { storage.value.rarity }
        var artLabel: String? { storage.value.artLabel }
        var productID: Int? { storage.value.productID }
        var productName: String { storage.value.productName }
        var marketGroupID: Int? { storage.value.marketGroupID }
        var physicalRarity: String? { storage.value.physicalRarity }
        var officialName: String? { storage.value.officialName }
        var officialProductName: String? { storage.value.officialProductName }
        var editions: [YuGiOhEdition] { storage.value.editions }
        var coverageVerified: Bool { storage.value.coverageVerified }
        var editionEvidence: String? { storage.value.editionEvidence }
        var pricedEditions: [YuGiOhEdition] { storage.value.pricedEditions }
        var membership: [Membership] { storage.value.membership }
        var identityReason: String? { storage.value.identityReason }
        var canonicalLinkStatus: String? { storage.value.canonicalLinkStatus }
        var familyEvidence: FamilyEvidence? { storage.value.familyEvidence }
        var thumbnailURL: URL? { storage.value.imageSource.flatMap(URL.init(string:)) }
        var imageURL: URL? { storage.value.imageSource.flatMap { URL(string: Self.fullSizeImagePath($0)) } }
        static func fullSizeImagePath(_ source: String) -> String {
            source.replacingOccurrences(of: "_200w", with: "_in_1000x1000")
        }
        var explicitSelectionSupported: Bool {
            identityReason == nil && !editions.isEmpty && (coverageVerified || !membership.isEmpty)
        }
        var idString: String { id.uuidString.lowercased() }
        var cardName: String { officialName ?? card.name }
        var browseName: String { officialProductName ?? productName }
        var displayRarity: String { physicalRarity ?? rarity }
        var displayArtLabel: String? { physicalRarity == artLabel ? nil : artLabel }
        var hasDuelTerminalStamp: Bool {
            guard rarity.hasPrefix("Duel Terminal ") else { return false }
            if set.groupID == 179 { return code.hasPrefix("DTP1-EN") }
            return (1327...1333).contains(set.groupID) && code.hasPrefix("DT0\(set.groupID - 1326)-EN")
        }

        func preservesIdentity(of previous: Self) -> Bool {
            guard id == previous.id, card.id == previous.card.id, code == previous.code,
                  set.groupID == previous.set.groupID, set.referenceID == previous.set.referenceID,
                  isReference == previous.isReference, productName == previous.productName,
                  rarity == previous.rarity, artLabel == previous.artLabel else { return false }
            if isReference, previous.productID == nil, productID != nil { return true }
            return productID == previous.productID && marketGroupID == previous.marketGroupID
        }
    }
    enum LoadError: Error { case missingResource, invalidSchema, invalidRow(String) }

    /// Decoded, validated catalog data. Every copy of a catalog shares one
    /// instance, so the bundled seed is decoded at most once per process.
    struct Contents: Sendable {
        let generation: String
        let capturedAt: Date
        private(set) var printingsByCode: [String: [Printing]]
        let printingByID: [UUID: Printing]
        let incompleteCodes: Set<String>
        let autoEligibleCodes: Set<String>
        let setsByGroupID: [Int: SetInfo]

        /// Fail-closed data for a bundled handle whose deferred load failed:
        /// lookups find nothing and collection writes are rejected.
        static let empty = Contents(generation: "", capturedAt: .distantPast, printingsByCode: [:], printingByID: [:],
            incompleteCodes: [], autoEligibleCodes: [], setsByGroupID: [:])

        private struct SharedPrintingRow {
            let id: String
            let c: String
            let g: Int
            let card: Card
            let r: String
            let art: String?
            let p: Int?
            let pn: String
            let pg: Int?
            let e: [YuGiOhEdition]
            let ec: Bool
            let ee: String?
            let pe: [YuGiOhEdition]
            let img: String?
            let m: [Printing.Membership]?
            let ir: String?
            let canonicalLink: String?
            let pf: Printing.FamilyEvidence?
            let vr: String?
            let on: String?
            let dn: String?
        }

        private init(generation: String, capturedAt: Date, printingsByCode: [String: [Printing]],
                     printingByID: [UUID: Printing], incompleteCodes: Set<String>, autoEligibleCodes: Set<String>,
                     setsByGroupID: [Int: SetInfo]) {
            self.generation = generation; self.capturedAt = capturedAt; self.printingsByCode = printingsByCode
            self.printingByID = printingByID; self.incompleteCodes = incompleteCodes
            self.autoEligibleCodes = autoEligibleCodes; self.setsByGroupID = setsByGroupID
        }

        init(data: Data) throws {
            let seed = try JSONDecoder().decode(Seed.self, from: data)
            let iso = Self.makeFractionalISOFormatter()
            let plainISO = ISO8601DateFormatter()
            guard seed.schemaVersion == 1 else { throw LoadError.invalidSchema }
            let header = try Self.validateHeader(
                generation: seed.generation,
                capturedAt: seed.capturedAt,
                incompleteCodes: seed.incompleteCodes,
                autoEligibleCodes: seed.autoEligibleCodes,
                iso: iso,
                plainISO: plainISO
            )
            let (sets, _) = try Self.validateSets(seed.sets, plainISO: plainISO)

            var cards: [Card] = [], cardIDs: Set<UUID> = []
            for row in seed.cards {
                guard let id = UUID(uuidString: row.id), id.uuidString.lowercased() == row.id,
                      cardIDs.insert(id).inserted else { throw LoadError.invalidRow("card") }
                cards.append(.init(id: id, name: row.n, passcodes: Set(row.pc)))
            }

            let rawPrintings = seed.printings + (seed.referencePrintings ?? [])
            self = try Self.buildValidatedContents(
                generation: seed.generation,
                capturedAt: header.date,
                sets: sets,
                incompleteCodes: header.incomplete,
                autoEligibleCodes: header.autoEligible,
                iso: iso,
                plainISO: plainISO
            ) { indexPrinting in
                for (index, row) in rawPrintings.enumerated() {
                    guard cards.indices.contains(row.k) else { throw LoadError.invalidRow(row.id) }
                    let shared = SharedPrintingRow(
                        id: row.id, c: row.c, g: row.g, card: cards[row.k],
                        r: row.r, art: row.art, p: row.p, pn: row.pn, pg: row.pg,
                        e: row.e, ec: row.ec, ee: row.ee, pe: row.pe, img: row.img,
                        m: row.m, ir: row.ir, canonicalLink: row.canonicalLink,
                        pf: row.pf, vr: row.vr, on: row.on, dn: row.dn
                    )
                    try indexPrinting(shared, index >= seed.printings.count)
                }
            }
        }

        /// Decodes and semantically validates a sharded v2 Yu-Gi-Oh! release using
        /// the same global invariants as monolithic v1 seeds.
        init(
            shardedManifest manifest: VerifiedCatalogManifest,
            loadShard: (CatalogShardEntry) throws -> Data
        ) throws {
            let payload = manifest.payload
            guard payload.schemaVersion == 2, payload.game == "yugioh" else {
                throw LoadError.invalidSchema
            }
            let iso = Self.makeFractionalISOFormatter()
            let plainISO = ISO8601DateFormatter()

            var entriesByID: [String: CatalogShardEntry] = [:]
            var setEntries: [CatalogShardEntry] = []
            for entry in payload.shards {
                guard entriesByID[entry.id] == nil else { throw LoadError.invalidSchema }
                entriesByID[entry.id] = entry
                switch entry.kind {
                case .metadata:
                    guard entry.id == "meta" else { throw LoadError.invalidSchema }
                case .cards:
                    guard entry.id == "cards" else { throw LoadError.invalidSchema }
                case .set:
                    setEntries.append(entry)
                case .supplement:
                    throw LoadError.invalidSchema
                }
            }
            guard let metaEntry = entriesByID["meta"], let cardsEntry = entriesByID["cards"] else {
                throw LoadError.invalidSchema
            }

            let meta = try JSONDecoder().decode(V2MetaShard.self, from: try loadShard(metaEntry))
            guard meta.schemaVersion == 2,
                  meta.policyVersion == payload.policyVersion,
                  payload.policyVersion == YuGiOhReleaseWire.policy else {
                throw LoadError.invalidSchema
            }
            let header = try Self.validateHeader(
                generation: payload.generation,
                capturedAt: payload.capturedAt,
                incompleteCodes: meta.incompleteCodes,
                autoEligibleCodes: meta.autoEligibleCodes,
                iso: iso,
                plainISO: plainISO
            )
            let (sets, setDateStrings) = try Self.validateSets(meta.sets, plainISO: plainISO)

            let cardsShard = try JSONDecoder().decode(V2CardsShard.self, from: try loadShard(cardsEntry))
            guard cardsShard.schemaVersion == 2 else { throw LoadError.invalidSchema }
            var cardsByID: [UUID: Card] = [:]
            cardsByID.reserveCapacity(cardsShard.cards.count)
            for row in cardsShard.cards {
                guard let id = UUID(uuidString: row.id), id.uuidString.lowercased() == row.id,
                      cardsByID[id] == nil else { throw LoadError.invalidRow("card") }
                cardsByID[id] = .init(id: id, name: row.n, passcodes: Set(row.pc))
            }

            var normalCount = 0
            var referenceCount = 0

            var contents = try Self.buildValidatedContents(
                generation: payload.generation,
                capturedAt: header.date,
                sets: sets,
                incompleteCodes: header.incomplete,
                autoEligibleCodes: header.autoEligible,
                iso: iso,
                plainISO: plainISO,
                enforceMembershipTimestampBound: true
            ) { indexPrinting in
                for entry in setEntries {
                    try autoreleasepool {
                        let shardData = try loadShard(entry)
                        let shard = try JSONDecoder().decode(V2SetShard.self, from: shardData)
                        guard shard.schemaVersion == 2,
                              let set = sets[shard.g],
                              entry.partitionKey == String(shard.g),
                              shard.ref == set.referenceID,
                              entry.id == (set.referenceID.map { "ref:\($0)" } ?? "set:\(shard.g)") else {
                            throw LoadError.invalidRow("set shard \(entry.id)")
                        }

                        func indexRows(_ source: [V2PrintingRow], isReference: Bool) throws {
                            for row in source {
                                guard row.g == shard.g,
                                      let cid = UUID(uuidString: row.cid),
                                      cid.uuidString.lowercased() == row.cid,
                                      let card = cardsByID[cid] else {
                                    throw LoadError.invalidRow(row.id)
                                }
                                let shared = SharedPrintingRow(
                                    id: row.id, c: row.c, g: row.g, card: card,
                                    r: row.r, art: row.art, p: row.p, pn: row.pn, pg: row.pg,
                                    e: row.e, ec: row.ec, ee: row.ee, pe: row.pe, img: row.img,
                                    m: row.m, ir: row.ir, canonicalLink: row.canonicalLink,
                                    pf: row.pf, vr: row.vr, on: row.on, dn: row.dn
                                )
                                try indexPrinting(shared, isReference)
                            }
                        }

                        let references = shard.referencePrintings ?? []
                        try indexRows(shard.printings, isReference: false)
                        try indexRows(references, isReference: true)
                        normalCount += shard.printings.count
                        referenceCount += references.count
                    }
                }
            }

            if payload.summary["setCount"] != .int(sets.count)
                || payload.summary["cardCount"] != .int(cardsByID.count)
                || payload.summary["printingCount"] != .int(normalCount)
                || payload.summary["referencePrintingCount"] != .int(referenceCount) {
                throw LoadError.invalidSchema
            }

            // Sort code families identically to the canonical reassembled v1 seed
            // (normal printings before reference printings; set release date, rarity, art, productID, UUID).
            let familiesToSort = contents.printingsByCode.compactMap { $0.value.count > 1 ? $0.key : nil }
            for code in familiesToSort {
                contents.printingsByCode[code]?.sort { left, right in
                    if left.isReference != right.isReference { return !left.isReference }
                    let leftDate = setDateStrings[left.set.groupID] ?? ""
                    let rightDate = setDateStrings[right.set.groupID] ?? ""
                    if leftDate != rightDate { return leftDate < rightDate }
                    if left.rarity != right.rarity { return left.rarity < right.rarity }
                    let leftArt = left.artLabel ?? ""
                    let rightArt = right.artLabel ?? ""
                    if leftArt != rightArt { return leftArt < rightArt }
                    let leftProduct = left.productID ?? 0
                    let rightProduct = right.productID ?? 0
                    if leftProduct != rightProduct { return leftProduct < rightProduct }
                    return left.idString < right.idString
                }
            }
            self = contents
        }

        private static func makeFractionalISOFormatter() -> ISO8601DateFormatter {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return iso
        }

        private static func validateHeader(
            generation: String,
            capturedAt: String,
            incompleteCodes: [String],
            autoEligibleCodes: [String],
            iso: ISO8601DateFormatter,
            plainISO: ISO8601DateFormatter
        ) throws -> (date: Date, incomplete: Set<String>, autoEligible: Set<String>) {
            let date = iso.date(from: capturedAt) ?? plainISO.date(from: capturedAt)
            let incompleteSet = Set(incompleteCodes)
            let autoSet = Set(autoEligibleCodes)
            guard generation.hasPrefix("yugioh-en-"), generation.count > 10,
                  let date, incompleteSet.isDisjoint(with: autoSet) else {
                throw LoadError.invalidSchema
            }
            return (date, incompleteSet, autoSet)
        }

        private static func validateSets(
            _ setRows: [SetRow],
            plainISO: ISO8601DateFormatter
        ) throws -> (sets: [Int: SetInfo], dateStrings: [Int: String]) {
            var sets: [Int: SetInfo] = [:], referenceIDs: Set<String> = [], dateStrings: [Int: String] = [:]
            for row in setRows {
                guard sets[row.g] == nil else { throw LoadError.invalidRow("duplicate group") }
                if let reference = row.ref {
                    guard row.g < 0, reference.range(of: "^[a-z0-9-]{1,48}$", options: .regularExpression) != nil,
                          referenceIDs.insert(reference).inserted else { throw LoadError.invalidRow("reference group") }
                }
                sets[row.g] = .init(
                    groupID: row.g,
                    name: row.n,
                    abbreviation: row.a,
                    releaseDate: plainISO.date(from: row.d + "T00:00:00Z"),
                    referenceID: row.ref
                )
                dateStrings[row.g] = row.d
            }
            return (sets, dateStrings)
        }

        private static func buildValidatedContents(
            generation: String,
            capturedAt date: Date,
            sets: [Int: SetInfo],
            incompleteCodes: Set<String>,
            autoEligibleCodes: Set<String>,
            iso: ISO8601DateFormatter,
            plainISO: ISO8601DateFormatter,
            enforceMembershipTimestampBound: Bool = false,
            readRows: (_ indexPrinting: (SharedPrintingRow, Bool) throws -> Void) throws -> Void
        ) throws -> Contents {
            var byID: [UUID: Printing] = [:], byCode: [String: [Printing]] = [:], products: Set<Int> = []
            var validSourceDates: [String: Bool] = [:]
            func isValidSourceDate(_ value: String?) -> Bool {
                guard let value else { return false }
                if let cached = validSourceDates[value] { return cached }
                let parsed = plainISO.date(from: value) ?? iso.date(from: value)
                let valid = parsed.map { !enforceMembershipTimestampBound || $0 <= date } ?? false
                validSourceDates[value] = valid
                return valid
            }
            try readRows { row, isReference in
                let hasScanCode = YuGiOhCatalog.validCode(row.c)
                let unnumberedDisplay = isReference && row.c.isEmpty && row.ir == "unnumberedDisplay" && row.p != nil
                    && row.e.isEmpty && row.pe.isEmpty && !row.ec && (row.m ?? []).isEmpty
                guard let id = UUID(uuidString: row.id), id.uuidString.lowercased() == row.id, byID[id] == nil,
                      let set = sets[row.g],
                      isReference || set.referenceID == nil,
                      (hasScanCode || unnumberedDisplay
                        || (row.ir == "unsupportedCode" && !row.c.isEmpty && row.e.isEmpty)), !row.r.isEmpty, !row.pn.isEmpty,
                      row.vr?.isEmpty != true,
                      (row.on == nil) == (row.dn == nil), row.on?.isEmpty != true, row.dn?.isEmpty != true,
                      Set(row.e).count == row.e.count, Set(row.pe).count == row.pe.count,
                      Set((row.m ?? []).map(\.e)).count == (row.m ?? []).count,
                      row.ec || row.m == nil || Set(row.e) == Set((row.m ?? []).map(\.e)),
                      (row.m ?? []).allSatisfy({ m in
                          row.e.contains(m.e) && ["providerMarket", "providerListing", "independentlyReviewed"].contains(m.t)
                          && m.h.map({ $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }) == true
                          && isValidSourceDate(m.s)
                          && (m.q.map { $0.isFinite && $0 >= 0 } ?? true)
                          && (m.t != "providerListing" || m.q == nil || m.q == 0)
                      }),
                      !row.ec || (!row.e.isEmpty && row.ee?.isEmpty == false) else {
                    throw LoadError.invalidRow(row.id)
                }
                let marketGroupID: Int?
                if let productID = row.p {
                    let group = row.pg ?? row.g
                    guard productID > 0, products.insert(productID).inserted, group > 0,
                          row.pg == nil || isReference,
                          sets[group]?.referenceID == nil, sets[group] != nil else {
                        throw LoadError.invalidRow("market binding")
                    }
                    marketGroupID = group
                } else {
                    guard isReference, row.pg == nil, row.pe.isEmpty, !row.ec, row.pf == nil,
                          Set(row.e) == Set((row.m ?? []).map(\.e)),
                          (row.m ?? []).allSatisfy({ $0.t == "independentlyReviewed" && $0.q == nil }) else {
                        throw LoadError.invalidRow("unpriced reference printing")
                    }
                    marketGroupID = nil
                }
                let printing = Printing(
                    id: id, code: row.c, set: set, card: row.card, isReference: isReference,
                    rarity: row.r, artLabel: row.art,
                    productID: row.p, productName: row.pn, marketGroupID: marketGroupID, physicalRarity: row.vr,
                    officialName: row.on, officialProductName: row.dn,
                    editions: row.e.sorted { YuGiOhCatalog.editionPriority($0) < YuGiOhCatalog.editionPriority($1) },
                    coverageVerified: row.ec, editionEvidence: row.ee, pricedEditions: row.pe,
                    membership: row.m ?? [], identityReason: row.ir, canonicalLinkStatus: row.canonicalLink, familyEvidence: row.pf,
                    imageSource: row.img
                )
                byID[id] = printing
                if hasScanCode { byCode[row.c, default: []].append(printing) }
            }
            for printing in byID.values where printing.familyEvidence != nil {
                guard let authority = printing.familyEvidence, authority.isReviewed,
                      let captured = plainISO.date(from: authority.capturedAt) ?? iso.date(from: authority.capturedAt), captured <= date,
                      printing.set.groupID == authority.groupID, printing.code.hasPrefix(authority.codePrefix), authority.rarities.contains(printing.rarity),
                      printing.artLabel == nil, printing.identityReason == nil, printing.canonicalLinkStatus == "linked",
                      byCode[printing.code]?.count == 1, !incompleteCodes.contains(printing.code) else {
                    throw LoadError.invalidRow("printing family authority")
                }
            }
            for code in autoEligibleCodes {
                guard let family = byCode[code], family.count == 1,
                      family[0].coverageVerified || family[0].familyEvidence != nil, family[0].explicitSelectionSupported,
                      family[0].artLabel == nil else { throw LoadError.invalidRow("automatic eligibility") }
            }
            return Contents(
                generation: generation,
                capturedAt: date,
                printingsByCode: byCode,
                printingByID: byID,
                incompleteCodes: incompleteCodes,
                autoEligibleCodes: autoEligibleCodes,
                setsByGroupID: sets
            )
        }
    }

    private let data: LoadOnce<Result<Contents, any Error>>
    /// Supplied by the per-build launch cache so registering the bundled
    /// catalog never forces a decode just to read its generation.
    private let knownGeneration: String?
    var publicationRevision: Int? = nil

    private var contents: Contents { (try? data.get().get()) ?? .empty }
    var generation: String { knownGeneration ?? contents.generation }
    var capturedAt: Date { contents.capturedAt }
    var printingsByCode: [String: [Printing]] { contents.printingsByCode }
    var printingByID: [UUID: Printing] { contents.printingByID }
    var incompleteCodes: Set<String> { contents.incompleteCodes }
    var autoEligibleCodes: Set<String> { contents.autoEligibleCodes }
    var setsByGroupID: [Int: SetInfo] { contents.setsByGroupID }
    /// Whether the data has been decoded. Only the bundled launch handle can
    /// start unloaded; every other catalog decodes during construction.
    var isLoaded: Bool { data.isLoaded }
    /// Whether a finished load failed. Never starts a load.
    var loadFailed: Bool {
        guard data.isLoaded, case .failure = data.get() else { return false }
        return true
    }

    var historicalPricingNotice: String {
        let source = publicationRevision == nil ? "a bundled snapshot" : "a verified periodic snapshot"
        return "Yu-Gi-Oh! current quotes use \(source) captured \(capturedAt.formatted(date: .abbreviated, time: .omitted)). Prices keep their source dates. Live per-card quote refresh is unavailable."
    }
    static let unavailablePricingNotice = "Yu-Gi-Oh! pricing source is unavailable. Live per-card refresh is unavailable."

    private struct Seed: Decodable {
        let schemaVersion: Int; let generation: String; let capturedAt: String
        let sets: [SetRow]; let cards: [CardRow]; let printings: [PrintingRow]
        let referencePrintings: [PrintingRow]?
        let incompleteCodes: [String]; let autoEligibleCodes: [String]
    }
    private struct SetRow: Decodable { let g: Int; let n: String; let a: String; let d: String; let ref: String? }
    private struct CardRow: Decodable { let id: String; let n: String; let pc: [Int] }
    private struct PrintingRow: Decodable {
        let id: String; let c: String; let g: Int; let k: Int; let r: String; let art: String?
        let p: Int?; let pn: String; let pg: Int?; let e: [YuGiOhEdition]; let ec: Bool; let ee: String?
        let pe: [YuGiOhEdition]; let img: String?
        let m: [Printing.Membership]?; let ir: String?
        let canonicalLink: String?
        let pf: Printing.FamilyEvidence?
        let vr: String?
        let on: String?
        let dn: String?
    }
    private struct V2MetaShard: Decodable {
        let schemaVersion: Int
        let policyVersion: String
        let sets: [SetRow]
        let incompleteCodes: [String]
        let autoEligibleCodes: [String]
    }
    private struct V2CardsShard: Decodable {
        let schemaVersion: Int
        let cards: [CardRow]
    }
    private struct V2SetShard: Decodable {
        let schemaVersion: Int
        let g: Int
        let ref: String?
        let printings: [V2PrintingRow]
        let referencePrintings: [V2PrintingRow]?
    }
    private struct V2PrintingRow: Decodable {
        let id: String; let c: String; let g: Int; let cid: String; let r: String; let art: String?
        let p: Int?; let pn: String; let pg: Int?; let e: [YuGiOhEdition]; let ec: Bool; let ee: String?
        let pe: [YuGiOhEdition]; let img: String?
        let m: [Printing.Membership]?; let ir: String?
        let canonicalLink: String?
        let pf: Printing.FamilyEvidence?
        let vr: String?
        let on: String?
        let dn: String?
    }
    init(data: Data) throws {
        let contents = try Contents(data: data)
        self.data = LoadOnce(value: .success(contents))
        knownGeneration = nil
    }

    init(
        shardedManifest manifest: VerifiedCatalogManifest,
        loadShard: (CatalogShardEntry) throws -> Data,
        publicationRevision: Int? = nil
    ) throws {
        let contents = try Contents(shardedManifest: manifest, loadShard: loadShard)
        self.data = LoadOnce(value: .success(contents))
        knownGeneration = contents.generation
        self.publicationRevision = publicationRevision
    }

    /// A catalog whose data is decoded on first read. `knownGeneration` must
    /// be the generation `load` produces.
    init(knownGeneration: String?, load: @escaping @Sendable () throws -> Contents) {
        data = LoadOnce { Result { try load() } }
        self.knownGeneration = knownGeneration
    }

    /// Returns this catalog after its data has been decoded, or the load error.
    func loaded() throws -> Self {
        _ = try data.get().get()
        return self
    }

    /// Decodes off the caller's thread so a later synchronous read finds the
    /// data ready instead of decoding on, for example, the main thread.
    func warm() async {
        let data = self.data
        await Task.detached(priority: .utility) { _ = data.get() }.value
    }

    static func validateTransition(from old: Self, to new: Self, reviewedSameSnapshot: Bool) throws {
        guard new.capturedAt >= old.capturedAt,
              new.generation == old.generation || new.capturedAt > old.capturedAt || reviewedSameSnapshot else {
            throw YuGiOhCandidateError.invalidTransition
        }
        if new.generation == old.generation {
            guard new.capturedAt == old.capturedAt, new.printingByID == old.printingByID,
                  new.setsByGroupID == old.setsByGroupID,
                  new.autoEligibleCodes == old.autoEligibleCodes, new.incompleteCodes == old.incompleteCodes else {
                throw YuGiOhCandidateError.invalidTransition
            }
        }
        let newPrintings = new.printingByID
        guard old.printingByID.values.allSatisfy({ newPrintings[$0.id]?.preservesIdentity(of: $0) == true }) else {
            throw YuGiOhCandidateError.invalidTransition
        }
    }

    /// Same language as `^[A-Z0-9]{2,4}-(?:(?:EN|E)[A-Z0-9]{3}|[0-9]{3})$`
    /// plus the special-edition, Australian and redemption codes below.
    /// A byte scan instead of a regex because
    /// the bundled seed checks every one of its ~46,000 printings.
    static func validCode(_ code: String) -> Bool {
        if specialCodes.contains(code) { return true }
        let bytes = Array(code.utf8)
        guard let dash = bytes.firstIndex(of: UInt8(ascii: "-")), (2...4).contains(dash),
              bytes[..<dash].allSatisfy(isUpperAlphanumeric) else { return false }
        let suffix = bytes[(dash + 1)...]
        let E = UInt8(ascii: "E"), N = UInt8(ascii: "N")
        switch suffix.count {
        case 3: return suffix.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
        case 4:
            if suffix.first == E { return suffix.dropFirst().allSatisfy(isUpperAlphanumeric) }
            return suffix.first == UInt8(ascii: "A")
                && (code.hasPrefix("LOB-") || code.hasPrefix("SDY-") || code.hasPrefix("SDK-"))
                && suffix.dropFirst().allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
        case 5: return suffix.first == E && suffix.dropFirst().first == N && suffix.dropFirst(2).allSatisfy(isUpperAlphanumeric)
        default: return false
        }
    }
    private static let specialCodes: Set<String> = [
        "IOC-SE1", "IOC-SE2", "IOC-SE3", "IOC-SE4",
        "EEN-EN015K", "EOJ-EN004K", "MDP2-EN001K", "MDP2-EN002K", "MDP2-EN004K",
        "MDP2-EN005K", "MDP2-EN006K", "POTD-EN031K", "TLM-EN035K"
    ]
    private static func isUpperAlphanumeric(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    private static func editionPriority(_ edition: YuGiOhEdition) -> Int {
        switch edition { case .first: 0; case .unlimited: 1; case .limited: 2 }
    }
}
