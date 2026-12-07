import Foundation
import OnePieceCatalogCore

/// Reassembles the shared channel's verified shards into the existing One Piece catalog contract.
enum OnePieceCatalogV2 {
    static let game = "one-piece"

    enum LoadError: Error, Equatable {
        case invalidManifest
        case invalidShard(String)
        case missingShard(String)
    }

    private protocol Shard: Decodable {
        var schemaVersion: Int { get }
    }

    private struct Meta: Shard {
        struct Header: Decodable {
            let catalogKind: String
            let generatedAt: String
            let revision: Int
            let rulesVersion: Int
            let schemaVersion: Int
        }
        struct Registry: Decodable {
            let schemaVersion: Int
            let products: [OnePieceProduct]
            let variants: [OnePieceVariantDescriptor]
            let appearances: [OnePieceProductAppearance]
            let corrections: [OnePieceRegistryCorrection]
        }
        let schemaVersion: Int
        let header: Header
        let registry: Registry
    }

    private struct Cards: Shard {
        let schemaVersion: Int
        let canonicalCards: [OnePieceCanonicalCard]
    }

    private struct Indexes: Shard {
        let schemaVersion: Int
        let indexes: OnePieceCatalogIndexes
    }

    private struct Inventories: Shard {
        let schemaVersion: Int
        let inventories: [OnePieceSourceInventory]
    }

    private struct Observations: Shard {
        let schemaVersion: Int
        let observations: [OnePieceSourceObservation]
    }

    private struct SetShard: Shard {
        let schemaVersion: Int
        let setCode: String
        let printings: [OnePiecePhysicalPrinting]
        let artworks: [OnePieceArtwork]
        let observations: [OnePieceSourceObservation]
    }

    static func release(
        manifest: VerifiedCatalogManifest,
        loadShard: (CatalogShardEntry) throws -> Data
    ) throws -> OnePieceCatalogRelease {
        let payload = manifest.payload
        guard payload.game == game, payload.policyVersion == "one-piece-registry-1" else {
            throw LoadError.invalidManifest
        }
        var entries = Dictionary(uniqueKeysWithValues: payload.shards.map { ($0.id, $0) })
        let decoder = JSONDecoder()
        func decode<T: Shard>(_ type: T.Type, entry: CatalogShardEntry) throws -> T {
            let bytes = try loadShard(entry)
            guard bytes.count == entry.bytes, CatalogChannelWire.sha256Hex(bytes) == entry.sha256,
                  let shard = try? decoder.decode(type, from: bytes), shard.schemaVersion == 1 else {
                throw LoadError.invalidShard(entry.id)
            }
            return shard
        }
        func fixed<T: Shard>(_ type: T.Type, id: String, kind: CatalogShardKind) throws -> T {
            guard let entry = entries.removeValue(forKey: id) else { throw LoadError.missingShard(id) }
            guard entry.kind == kind, entry.partitionKey == nil else { throw LoadError.invalidShard(id) }
            return try decode(type, entry: entry)
        }
        let meta = try fixed(Meta.self, id: "meta", kind: .metadata)
        let cards = try fixed(Cards.self, id: "cards", kind: .cards).canonicalCards
        let indexes = try fixed(Indexes.self, id: "indexes", kind: .supplement).indexes
        let inventories = try fixed(Inventories.self, id: "inventories", kind: .supplement).inventories
        var observations = try fixed(Observations.self, id: "unnumbered-observations", kind: .supplement).observations
        guard observations.allSatisfy({ ($0.printedEvidence["number"] ?? "").isEmpty }) else {
            throw LoadError.invalidShard("unnumbered-observations")
        }
        var printings: [OnePiecePhysicalPrinting] = []
        var artworks: [OnePieceArtwork] = []
        for entry in entries.values {
            guard entry.kind == .set, let code = entry.partitionKey, !code.isEmpty, entry.id == "set:" + code else {
                throw LoadError.invalidShard(entry.id)
            }
            let set = try decode(SetShard.self, entry: entry)
            guard set.setCode == code,
                  set.printings.allSatisfy({ $0.canonicalCardID.split(separator: ":").last?.hasPrefix(code + "-") == true }),
                  set.observations.allSatisfy({ $0.printedEvidence["number"]?.hasPrefix(code + "-") == true }),
                  Set(set.printings.map(\.artworkID)) == Set(set.artworks.map(\.id)) else {
                throw LoadError.invalidShard(entry.id)
            }
            printings.append(contentsOf: set.printings)
            artworks.append(contentsOf: set.artworks)
            observations.append(contentsOf: set.observations)
        }
        let header = meta.header
        guard header.catalogKind == game, header.generatedAt == payload.capturedAt,
              payload.summary == ["canonicalCards": .int(cards.count), "printings": .int(printings.count),
                                  "sets": .int(entries.count), "v1Revision": .int(header.revision)] else {
            throw LoadError.invalidManifest
        }
        let registry = OnePieceRegistryDocument(schemaVersion: meta.registry.schemaVersion,
            canonicalCards: cards, artworks: artworks.sorted { $0.id.uuidString < $1.id.uuidString },
            printings: printings.sorted { $0.id.uuidString < $1.id.uuidString }, variants: meta.registry.variants,
            products: meta.registry.products, appearances: meta.registry.appearances, corrections: meta.registry.corrections)
        let release = OnePieceCatalogRelease(schemaVersion: header.schemaVersion, rulesVersion: header.rulesVersion,
            catalogKind: header.catalogKind, revision: header.revision, generatedAt: header.generatedAt,
            registry: registry, observations: observations.sorted { $0.id < $1.id },
            inventories: inventories, indexes: indexes)
        try OnePieceCatalogCandidateValidator.validate(release)
        return release
    }
}
