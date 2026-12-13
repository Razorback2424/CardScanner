import CryptoKit
import Foundation
import MagicCatalogCore
import zlib

/// One verified revision. Set shards are opened on demand and decoded values
/// are held only for the most recently used sets.
actor MagicCatalogV2 {
    enum LoadError: Error, Equatable {
        case invalidCatalog
        case invalidShard(String)
        case invalidSeed
    }

    struct Artwork: Decodable, Sendable {
        let id: String
        let face: String
        let stamp: String

        var url: URL? { Self.imageURL(id: id, size: "art_crop", face: face, stamp: stamp) }

        static func imageURL(id: String, size: String, face: String, stamp: String) -> URL? {
            guard UUID(uuidString: id)?.uuidString.lowercased() == id,
                  face == "front" || face == "back",
                  !stamp.isEmpty, stamp.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return URL(string: "https://cards.scryfall.io/\(size)/\(face)/\(id.prefix(1))/\(id.dropFirst().prefix(1))/\(id).jpg?\(stamp)")
        }
    }

    private struct SetMetadata: Decodable, Sendable {
        let descriptor: MagicCatalogSetDescriptor
        let artwork: [Artwork]
        let illustrators: [String]?

        private enum CodingKeys: String, CodingKey { case tileArtwork, illustrators }

        init(from decoder: Decoder) throws {
            descriptor = try MagicCatalogSetDescriptor(from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            artwork = try container.decode([Artwork].self, forKey: .tileArtwork)
            illustrators = try container.decodeIfPresent([String].self, forKey: .illustrators)
        }
    }

    private struct Metadata: Decodable, Sendable {
        let schemaVersion: Int
        let policyVersion: String
        let sets: [SetMetadata]
    }

    private struct OracleCard: Decodable, Sendable {
        let id: String
        let name: String
        let layout: String
        let faceNames: [String]?
        let setCodes: [String]
    }

    private struct Printing: Decodable, Sendable {
        let id: String
        let set: String
        let oracleKey: String
        let collectorNumber: String
        let layout: String
        let rarity: String
        let frame: String
        let variation: Bool
        let finishes: [String]
        let releasedAt: String
        let oversized: Bool
        let frameEffects: [String]?
        let promoTypes: [String]?
        let variationOf: String?
        let tcgplayerID: Int?
        let tcgplayerEtchedID: Int?
        let imageStamp: String?
        let faceImageStamps: [String?]?
        let illustratorCredits: [String]?

        private enum CodingKeys: String, CodingKey {
            case id, set, oracleKey, layout, rarity, frame, variation, finishes, oversized, imageStamp, faceImageStamps
            case illustratorCredits
            case collectorNumber = "collector_number"
            case releasedAt = "released_at"
            case frameEffects = "frame_effects"
            case promoTypes = "promo_types"
            case variationOf = "variation_of"
            case tcgplayerID = "tcgplayer_id"
            case tcgplayerEtchedID = "tcgplayer_etched_id"
        }

        func card(oracle: OracleCard, descriptor: MagicCatalogSetDescriptor) throws -> ScryfallCard {
            let faceNames = oracle.faceNames ?? []
            guard UUID(uuidString: id)?.uuidString.lowercased() == id, !collectorNumber.isEmpty,
                  layout == oracle.layout, !finishes.isEmpty,
                  finishes.allSatisfy({ ["nonfoil", "foil", "etched"].contains($0) }),
                  faceImageStamps.map({ $0.count == faceNames.count && $0.count <= 2 }) ?? true
            else { throw LoadError.invalidShard("set:\(set)") }
            let faces = try faceNames.enumerated().map { index, name in
                ScryfallCardFace(name: name, imageURIs: try images(
                    faceImageStamps?[index], face: index == 0 ? "front" : "back"
                ))
            }
            return ScryfallCard(
                object: "card", id: id, oracleID: layout == "reversible_card" && oracleKey.contains(":") ? nil : oracleKey,
                setID: descriptor.scryfallSetID, games: ["paper"], oversized: oversized,
                name: oracle.name, setCode: set, setName: descriptor.displayName, collectorNumber: collectorNumber,
                language: "en", digital: false, frame: frame, layout: layout, rarity: rarity, promoTypes: promoTypes,
                frameEffects: frameEffects, variation: variation, variationOf: variationOf, finishes: finishes,
                releasedAt: releasedAt, prices: nil, imageURIs: try images(imageStamp, face: "front"),
                cardFaces: faces.isEmpty ? nil : faces, purchaseURIs: nil, tcgplayerID: tcgplayerID,
                tcgplayerEtchedID: tcgplayerEtchedID,
                catalogIllustratorCredits: illustratorCredits
            )
        }

        private func images(_ stamp: String?, face: String) throws -> ScryfallImageURIs? {
            guard let stamp else { return nil }
            guard let small = Artwork.imageURL(id: id, size: "small", face: face, stamp: stamp),
                  let normal = Artwork.imageURL(id: id, size: "normal", face: face, stamp: stamp),
                  let artCrop = Artwork.imageURL(id: id, size: "art_crop", face: face, stamp: stamp)
            else { throw LoadError.invalidShard("set:\(set)") }
            return ScryfallImageURIs(small: small, normal: normal, artCrop: artCrop)
        }
    }

    private struct SetContents: Sendable {
        let cards: [ScryfallCard]
        let byID: [String: ScryfallCard]
        let byNumber: [String: [ScryfallCard]]
        let byOracle: [String: [ScryfallCard]]
    }

    private struct PrintingFamilies: Decodable, Sendable {
        let families: [String: MagicPrintingFamily]
    }

    private struct Migrations: Decodable, Sendable {
        struct Entry: Decodable, Sendable {
            enum Strategy: String, Decodable, Sendable { case merge, delete }
            let strategy: Strategy
            let target: String?
        }
        let migrations: [String: Entry]
    }

    nonisolated let manifest: VerifiedCatalogManifest
    nonisolated let registry: MagicCatalogRegistry
    private let sets: [String: SetMetadata]
    private let oracles: [String: OracleCard]
    private let entries: [String: CatalogShardEntry]
    private let families: [String: MagicPrintingFamily]
    nonisolated private let migrations: [String: Migrations.Entry]
    private let loadShard: @Sendable (CatalogShardEntry) throws -> Data
    private let cacheCapacity: Int
    private var cache: [String: SetContents] = [:]
    private var recent: [String] = []
    /// Normalized card and face titles to Oracle keys, built on first name search.
    private var titleIndex: [String: [String]]?
    /// Browse search text for every Oracle card, ordered by name, built on
    /// first Browse search.
    private var browseSearchIndex: [BrowseSearchRow]?

    /// An Oracle card whose card or face name holds a Browse query.
    struct BrowseSearchHit: Sendable, Equatable {
        let oracleID: String
        let setCodes: [String]
    }

    private struct BrowseSearchRow: Sendable {
        let oracleID: String
        let text: String
    }

    init(
        manifest: VerifiedCatalogManifest,
        cacheCapacity: Int = 16,
        loadShard: @escaping @Sendable (CatalogShardEntry) throws -> Data
    ) throws {
        let policy = "magic-catalog-1"
        guard manifest.payload.game == "magic", manifest.payload.policyVersion == policy,
              cacheCapacity > 0 else { throw LoadError.invalidCatalog }
        let entries = Dictionary(uniqueKeysWithValues: manifest.payload.shards.map { ($0.id, $0) })
        func read<T: Decodable>(_ type: T.Type, id: String, kind: CatalogShardKind) throws -> T {
            guard let entry = entries[id], entry.kind == kind else { throw LoadError.invalidShard(id) }
            return try Self.decode(type, entry: entry, loadShard: loadShard)
        }
        let meta = try read(Metadata.self, id: "meta", kind: .metadata)
        guard meta.schemaVersion == 1, meta.policyVersion == policy else { throw LoadError.invalidCatalog }
        let release = MagicCatalogRelease(revision: manifest.payload.revision, generatedAt: manifest.payload.capturedAt,
                                          sets: meta.sets.map(\.descriptor))
        try MagicCatalogCore.MagicCatalogReleaseValidator.validate(release)
        let sets = Dictionary(uniqueKeysWithValues: meta.sets.map { ($0.descriptor.code.lowercased(), $0) })
        let required = Set(["meta", "cards", "supplement:printing-families", "supplement:migrations"])
        let setEntries = entries.filter { !required.contains($0.key) }
        guard setEntries.allSatisfy({ id, entry in
            id.hasPrefix("set:") && entry.kind == .set && sets[String(id.dropFirst(4))] != nil
        }), meta.sets.allSatisfy({ $0.artwork.count <= 3 && $0.artwork.allSatisfy { $0.url != nil } })
        else { throw LoadError.invalidCatalog }
        let rows = try read([OracleCard].self, id: "cards", kind: .cards)
        var oracles: [String: OracleCard] = [:]
        for row in rows {
            guard !row.name.isEmpty, !row.setCodes.isEmpty, Set(row.setCodes).count == row.setCodes.count,
                  row.setCodes.allSatisfy({ setEntries["set:\($0)"] != nil }),
                  oracles.updateValue(row, forKey: row.id) == nil else { throw LoadError.invalidShard("cards") }
        }
        self.manifest = manifest
        self.registry = MagicCatalogRegistry(release: release)
        self.sets = sets
        self.entries = entries
        self.oracles = oracles
        self.loadShard = loadShard
        self.cacheCapacity = cacheCapacity
        self.families = try read(PrintingFamilies.self, id: "supplement:printing-families", kind: .supplement).families
        self.migrations = try read(Migrations.self, id: "supplement:migrations", kind: .supplement).migrations
    }

    /// Every published ID this revision records as merged or deleted. A later
    /// revision must keep that history so saved rows keep resolving.
    nonisolated var migratedPublishedIDs: Set<String> { Set(migrations.keys) }

    /// How many set shards are decoded right now (tests and diagnostics).
    var decodedSetCount: Int { cache.count }

    /// Tile artwork for every set, keyed by lowercased set code.
    func artworkBySet() -> [String: [URL]] {
        sets.mapValues { $0.artwork.compactMap(\.url) }
    }

    func artwork(forSet code: String) -> [URL] {
        sets[code.lowercased()]?.artwork.compactMap(\.url) ?? []
    }

    func cards(inSet code: String) throws -> [ScryfallCard] {
        try contents(for: code.lowercased())?.cards ?? []
    }

    /// The index holds provider numbers, whose O, I and L are data. Try the
    /// number as given first, then the OCR-corrected reading of a scanned footer.
    func cards(inSet code: String, collectorNumber: String) throws -> [ScryfallCard] {
        guard let contents = try contents(for: code.lowercased()) else { return [] }
        let exact = ScryfallService.canonicalProviderCollectorNumber(collectorNumber)
        if let cards = contents.byNumber[exact] { return cards }
        return contents.byNumber[ScryfallService.canonicalScannedCollectorNumber(collectorNumber)] ?? []
    }

    func card(id: String, inSet code: String) throws -> ScryfallCard? {
        try contents(for: code.lowercased())?.byID[id.lowercased()]
    }

    func printingFamily(setCode: String, collectorNumber: String) -> MagicPrintingFamily? {
        let number = ScryfallService.canonicalScannedCollectorNumber(collectorNumber)
        return families["\(setCode.lowercased())/\(number)"]
    }

    /// Follows a printing's Scryfall migrations to the ID it now has: itself
    /// when it never migrated, nil when it was deleted.
    nonisolated func migratedID(for originalID: String) throws -> String? {
        var id = originalID.lowercased()
        var visited = Set<String>()
        while let migration = migrations[id] {
            guard visited.insert(id).inserted else { throw LoadError.invalidShard("supplement:migrations") }
            switch migration.strategy {
            case .delete: return nil
            case .merge:
                guard let target = migration.target, UUID(uuidString: target)?.uuidString.lowercased() == target
                else { throw LoadError.invalidShard("supplement:migrations") }
                id = target
            }
        }
        return id
    }

    /// Every printing family, keyed `set/number` as the bundled artifact is.
    var printingFamilies: [String: MagicPrintingFamily] { families }

    /// The printings whose card or face title is `name`. With `releasedBefore`
    /// (a `yyyy-MM-dd` day), sets released on or after it are never opened and
    /// later printings are dropped. That is safe because the build rejects a
    /// set dated on or after the historical cutoff that holds an earlier printing.
    func cards(named name: String, releasedBefore cutoff: String? = nil) throws -> [ScryfallCard] {
        let index = titleIndex ?? buildTitleIndex()
        let wanted = index[MagicHistoricalTitleVocabulary.normalizedTitle(name)] ?? []
        let keys = wanted.compactMap { oracles[$0] }
        let codes = Set(keys.flatMap(\.setCodes)).sorted().filter { code in
            guard let cutoff, let released = sets[code]?.descriptor.releaseDate else { return true }
            return released < cutoff
        }
        let printings = try codes.flatMap { code in
            guard let contents = try contents(for: code) else { return [ScryfallCard]() }
            return wanted.flatMap { contents.byOracle[$0] ?? [] }
        }
        guard let cutoff else { return printings }
        return printings.filter { ($0.releasedAt ?? "") < cutoff }
    }

    /// Oracle cards whose card or face name contains `query`, by name. The
    /// query must already be `CardNameSearch`-normalized. No set shard opens.
    func browseSearch(_ query: String) -> [BrowseSearchHit] {
        guard !query.isEmpty else { return [] }
        let index = browseSearchIndex ?? buildBrowseSearchIndex()
        return index.compactMap { row in
            guard row.text.contains(query), let oracle = oracles[row.oracleID] else { return nil }
            return BrowseSearchHit(oracleID: oracle.id, setCodes: oracle.setCodes)
        }
    }

    /// The printings of one Oracle card in one set.
    func cards(inSet code: String, oracleID: String) throws -> [ScryfallCard] {
        try contents(for: code.lowercased())?.byOracle[oracleID] ?? []
    }

    func illustratorSets(matching query: String, in setCodes: Set<String>) -> Set<String> {
        let indexed = Set(setCodes.filter { sets[$0]?.illustrators != nil })
        let legacy = CatalogIllustrators.bundled(for: .magic)?.matchingSets(query, in: setCodes.subtracting(indexed)) ?? []
        return legacy.union(indexed.filter { CatalogIllustrators.matches(query, credits: sets[$0]?.illustrators ?? []) })
    }

    func illustratorNames(in setCodes: Set<String>) -> [String] {
        let legacy = Set(setCodes.filter { sets[$0]?.illustrators == nil })
        let bundled = CatalogIllustrators.bundled(for: .magic)?.names(in: legacy) ?? []
        return setCodes.reduce(into: Set(bundled)) { names, code in
            names.formUnion(sets[code]?.illustrators ?? [])
        }.sorted()
    }

    private func buildBrowseSearchIndex() -> [BrowseSearchRow] {
        let rows = oracles.values
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            .map { oracle in
                // A normalized query never holds "|", so it never matches
                // across the end of one face name and the start of the next.
                BrowseSearchRow(oracleID: oracle.id, text: ([oracle.name] + (oracle.faceNames ?? []))
                    .map(CardNameSearch.normalize).joined(separator: " | "))
            }
        browseSearchIndex = rows
        return rows
    }

    private func buildTitleIndex() -> [String: [String]] {
        var index: [String: Set<String>] = [:]
        for oracle in oracles.values {
            for title in Set(([oracle.name] + (oracle.faceNames ?? [])).map(MagicHistoricalTitleVocabulary.normalizedTitle)) {
                index[title, default: []].insert(oracle.id)
            }
        }
        let sorted = index.mapValues { $0.sorted() }
        titleIndex = sorted
        return sorted
    }

    private func contents(for code: String) throws -> SetContents? {
        if let hit = cache[code] {
            recent.removeAll { $0 == code }
            recent.append(code)
            return hit
        }
        guard let metadata = sets[code], let entry = entries["set:\(code)"] else { return nil }
        let rows = try Self.decode([Printing].self, entry: entry, loadShard: loadShard)
        var byID: [String: ScryfallCard] = [:]
        var cards: [ScryfallCard] = []
        var byOracle: [String: [ScryfallCard]] = [:]
        for row in rows {
            guard row.set == code, let oracle = oracles[row.oracleKey], oracle.setCodes.contains(code)
            else { throw LoadError.invalidShard(entry.id) }
            let card = try row.card(oracle: oracle, descriptor: metadata.descriptor)
            guard byID.updateValue(card, forKey: card.id) == nil else { throw LoadError.invalidShard(entry.id) }
            cards.append(card)
            byOracle[row.oracleKey, default: []].append(card)
        }
        guard !cards.isEmpty else { throw LoadError.invalidShard(entry.id) }
        let byNumber = Dictionary(grouping: cards) {
            ScryfallService.canonicalProviderCollectorNumber($0.collectorNumber)
        }
        let result = SetContents(cards: cards, byID: byID, byNumber: byNumber, byOracle: byOracle)
        if recent.count == cacheCapacity { cache.removeValue(forKey: recent.removeFirst()) }
        recent.append(code)
        cache[code] = result
        return result
    }

    private static func decode<T: Decodable>(
        _ type: T.Type, entry: CatalogShardEntry, loadShard: (CatalogShardEntry) throws -> Data
    ) throws -> T {
        let bytes = try loadShard(entry)
        guard bytes.count == entry.bytes, CatalogChannelWire.sha256Hex(bytes) == entry.sha256
        else { throw LoadError.invalidShard(entry.id) }
        return try JSONDecoder().decode(type, from: bytes)
    }
}

enum MagicCatalogV2Seed {
    static func load(
        directory: URL,
        keys: [String: Curve25519.Signing.PublicKey],
        allowUnsignedTestSeed: Bool = false
    ) throws -> MagicCatalogV2 {
        let limits = CatalogV2Limits.forGame("magic")
        let data = try read(directory.appendingPathComponent("manifest.json"), limit: limits.maximumManifestBytes)
        let manifest: VerifiedCatalogManifest
        if allowUnsignedTestSeed, let unsigned = try? CatalogChannelWire.verifyUnsignedManifest(data, expectedGame: "magic") {
            manifest = unsigned
        } else {
            manifest = try CatalogChannelWire.verifyManifestEnvelope(
                data, expectedGame: "magic", keys: keys, now: .distantFuture
            )
        }
        return try MagicCatalogV2(manifest: manifest) { entry in
            let file = directory.appendingPathComponent(entry.path + ".deflate")
            // Allow raw DEFLATE overhead for incompressible payloads.
            let compressed = try read(file, limit: entry.bytes + entry.bytes / 100 + 64)
            return try inflateShard(compressed, expectedSize: entry.bytes)
        }
    }

    private static func read(_ url: URL, limit: Int) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let bytes = try file.read(upToCount: limit + 1), !bytes.isEmpty, bytes.count <= limit else {
            throw MagicCatalogV2.LoadError.invalidSeed
        }
        return bytes
    }

    /// zlib's raw DEFLATE mode reports both consumed input and decoded bytes,
    /// so truncation and trailing data fail along with size overruns.
    static func inflateShard(_ bytes: Data, expectedSize: Int) throws -> Data {
        guard !bytes.isEmpty, expectedSize > 0, expectedSize <= CatalogV2Limits.forGame("magic").maximumShardBytes,
              bytes.count <= expectedSize + expectedSize / 100 + 64 else { throw MagicCatalogV2.LoadError.invalidSeed }
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw MagicCatalogV2.LoadError.invalidSeed }
        defer { inflateEnd(&stream) }
        var decoded = Data(count: expectedSize)
        let code = bytes.withUnsafeBytes { source in
            decoded.withUnsafeMutableBytes { destination in
                stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = UInt32(source.count)
                stream.next_out = destination.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = UInt32(destination.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard code == Z_STREAM_END, stream.total_out == expectedSize, stream.avail_in == 0
        else { throw MagicCatalogV2.LoadError.invalidSeed }
        return decoded
    }
}
