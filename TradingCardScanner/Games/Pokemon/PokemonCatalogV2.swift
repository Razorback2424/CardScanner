import CryptoKit
import Foundation
import PokemonCatalogCore

/// Reassembles the shared channel's verified Pokémon shards into the three
/// inputs the v1 app already consumes: the release, the signed snapshot and
/// the checklist directory (`scripts/pokemon_catalog_v2.py` is the writer).
///
/// Every record moves through the shards unchanged, so the existing release
/// validation, checklist-input digests and finish evidence apply as before.
enum PokemonCatalogV2 {
    static let game = "pokemon"
    static let policyVersion = "pokemon-checklist-1"
    static let seedDirectory = "PokemonCatalogV2Seed"
    /// The signed v1 release the seed anchors, kept for v1 authority and rollback.
    static let legacyReleaseFile = "legacy-v1-release.json"
    /// Checklist-wide finish evidence and the finish certifications. They travel
    /// in the channel, so a catalog update can change any of them.
    static let finishFiles: Set<String> = [
        "finish-coverage-variants.json", "finish-coverage.json", "finish-minimums.json",
        "legacy-finish-evidence.json", "reviewed-artwork-printings.json", "reviewed-unnumbered-energy.json",
        "pokemon-battle-deck-finishes.json", "pokemon-deck-exclusive-normals.json",
        "pokemon-delta-reign-printings.json", "pokemon-mcdonalds-2026.json", "pokemon-prize-pack-printings.json",
    ]

    enum LoadError: Error, Equatable {
        case invalidManifest
        case missingSeed
        case invalidShard(String)
        case missingShard(String)
    }

    struct MarketMapping: Decodable, Hashable, Sendable {
        let cardID: String
        let setID: String
        let variantID: String
        let groupID: Int
        let productID: Int
        let lane: String
        let number: String
        let marketName: String
        let allowsMissingMarketNumber: Bool

        var priceKey: String { PriceRecord.key(game: .pokemon, printingID: cardID, variantID: variantID) }
        var catalogIdentity: String {
            [setID, variantID, String(groupID), String(productID), lane, number, marketName,
             String(allowsMissingMarketNumber)].map { "\($0.utf8.count):\($0)" }.joined()
        }

        var legacySetMapping: PokemonTCGCSVMapping.Entry? {
            guard let legacy = PokemonTCGCSVMapping.byCardID[cardID], legacy.setID == setID,
                  legacy.groupID == groupID, legacy.productID == productID, legacy.productName == marketName,
                  legacy.printedNumber == number, variantID == "holo", lane == "Holofoil",
                  !allowsMissingMarketNumber else { return nil }
            return legacy
        }

        var equivalentLegacyVariantID: String? {
            if legacySetMapping != nil { return "holofoil" }
            guard let legacy = PokemonReviewedMarketProduct.entry(cardID: cardID, variantID: variantID),
                  legacy.setID == setID, legacy.groupID == groupID, legacy.productID == productID,
                  legacy.marketName == marketName, legacy.number == number, legacy.printing == lane,
                  legacy.allowsMissingMarketNumber == allowsMissingMarketNumber else { return nil }
            return "tcgplayer:\(productID):\(lane)"
        }
    }

    /// One verified revision, reassembled.
    struct Contents: Sendable {
        let manifest: VerifiedCatalogManifest
        let release: PokemonCatalogRelease
        /// `pokemon-catalog-snapshot.json`, re-encoded from the shards.
        let snapshot: Data
        /// The checklist directory: `manifest.json`, `sets/*.json` and the finish files.
        let checklistFiles: [String: Data]
        /// Identifies the checklist directory and finish files independently of the signed release.
        let checklistFingerprint: String
        let marketMappings: [String: MarketMapping]

        var revision: Int { manifest.payload.revision }

        func checklistInputs() throws -> [String: PokemonCatalogChecklistInput] {
            try PokemonCatalogUpdateClient.checklistInputs(from: snapshot, for: release)
        }

        func registry() -> PokemonCatalogRegistry {
            PokemonCatalogRegistry(release: release, includingBundledReviewedSets: true)
        }
    }

    // MARK: - Bundled seed

    /// Verifies only the bundled manifest, so shadow validation and launch
    /// can name the fresh-install anchor without inflating any shard.
    static func bundledManifest(bundle: Bundle = .main, keys: [String: Curve25519.Signing.PublicKey] = [:]) throws
        -> (manifest: VerifiedCatalogManifest, root: URL) {
        guard let root = bundle.url(forResource: seedDirectory, withExtension: nil) else {
            throw LoadError.missingSeed
        }
        let manifestBytes = try read(root.appendingPathComponent("manifest.json"),
                                     limit: CatalogV2Limits.forGame(game).maximumManifestBytes)
        if manifestBytes.starts(with: Data(#"{"keyID":""#.utf8)) {
            return (try CatalogChannelWire.verifyManifestEnvelope(manifestBytes, expectedGame: game, keys: keys,
                                                                  now: .distantFuture), root)
        }
        return (try CatalogChannelWire.verifyUnsignedManifest(manifestBytes, expectedGame: game), root)
    }

    static func bundledContents(bundle: Bundle = .main, keys: [String: Curve25519.Signing.PublicKey] = [:]) throws
        -> Contents {
        let (manifest, root) = try bundledManifest(bundle: bundle, keys: keys)
        return try seedContents(manifest: manifest, root: root)
    }

    /// The seed as packaged, for reading its checklist files whatever the rollout
    /// mode. The app's code signature covers the bundle, so a signed seed is read
    /// without the v2 key; its shards still match the manifest by SHA-256 and its
    /// release must still authenticate the checklist inputs.
    static func packagedManifest(bundle: Bundle = .main) throws -> VerifiedCatalogManifest {
        guard let root = bundle.url(forResource: seedDirectory, withExtension: nil) else { throw LoadError.missingSeed }
        let raw = try read(root.appendingPathComponent("manifest.json"),
                           limit: CatalogV2Limits.forGame(game).maximumManifestBytes)
        guard let envelope = try? JSONDecoder().decode(CatalogSignedEnvelope.self, from: raw) else {
            return try CatalogChannelWire.verifyUnsignedManifest(raw, expectedGame: game)
        }
        guard let payload = CatalogChannelWire.decodeURL(envelope.payload) else { throw LoadError.invalidManifest }
        let manifest = try CatalogChannelWire.verifyUnsignedManifest(payload, expectedGame: game,
                                                                    expectedState: .approved)
        return VerifiedCatalogManifest(envelope: envelope, payload: manifest.payload, rawBytes: raw,
                                       manifestEnvelopeSHA256: CatalogChannelWire.sha256Hex(raw),
                                       keyID: envelope.keyID)
    }

    static func packagedContents(bundle: Bundle = .main) throws -> Contents {
        guard let root = bundle.url(forResource: seedDirectory, withExtension: nil) else { throw LoadError.missingSeed }
        return try seedContents(manifest: packagedManifest(bundle: bundle), root: root)
    }

    /// The signed v1 release envelope the seed names as `legacyV1AnchorSHA256`.
    static func packagedLegacyRelease(bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: legacyReleaseFile, withExtension: nil, subdirectory: seedDirectory)
    }

    private static func seedContents(manifest: VerifiedCatalogManifest, root: URL) throws -> Contents {
        try contents(manifest: manifest) { entry in
            let compressed = try read(root.appendingPathComponent(entry.path + ".deflate"),
                                      limit: entry.bytes + entry.bytes / 100 + 64)
            return try MagicCatalogV2Seed.inflateShard(compressed, expectedSize: entry.bytes)
        }
    }

    static func contents(manifest: VerifiedCatalogManifest, files: [String: URL]) throws -> Contents {
        try contents(manifest: manifest) { entry in
            guard let url = files[entry.id] else { throw LoadError.missingShard(entry.id) }
            return try Data(contentsOf: url, options: .mappedIfSafe)
        }
    }

    static func installedMarketMappings(manifest: VerifiedCatalogManifest, files: [String: URL]) throws
        -> [String: MarketMapping] {
        try verifiedMarketMappings(manifest: manifest) { entry in
            guard let url = files[entry.id] else { throw LoadError.missingShard(entry.id) }
            return try read(url, limit: entry.bytes)
        }
    }

    static func bundledMarketMappings(bundle: Bundle, keys: [String: Curve25519.Signing.PublicKey]) throws
        -> [String: MarketMapping] {
        let (manifest, root) = try bundledManifest(bundle: bundle, keys: keys)
        return try verifiedMarketMappings(manifest: manifest) { entry in
            let data = try read(root.appendingPathComponent(entry.path + ".deflate"),
                                limit: entry.bytes + entry.bytes / 100 + 64)
            return try MagicCatalogV2Seed.inflateShard(data, expectedSize: entry.bytes)
        }
    }

    private static func verifiedMarketMappings(manifest: VerifiedCatalogManifest,
                                                loadShard: (CatalogShardEntry) throws -> Data) throws
        -> [String: MarketMapping] {
        guard let entry = manifest.payload.shards.first(where: { $0.id == "finish-evidence" }),
              entry.kind == .supplement else { throw LoadError.invalidManifest }
        let raw = try loadShard(entry)
        guard raw.count == entry.bytes, CatalogChannelWire.sha256Hex(raw) == entry.sha256,
              let finish = (try? JSONSerialization.jsonObject(with: raw)) as? Object,
              finish["schemaVersion"] as? Int == 1 else { throw LoadError.invalidShard(entry.id) }
        return try decodeMarketMappings(finish)
    }

    private static func read(_ url: URL, limit: Int) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let bytes = try file.read(upToCount: limit + 1), !bytes.isEmpty, bytes.count <= limit else {
            throw LoadError.missingSeed
        }
        return bytes
    }

    // MARK: - Reassembly

    private typealias Object = [String: Any]

    static func contents(
        manifest: VerifiedCatalogManifest,
        loadShard: (CatalogShardEntry) throws -> Data
    ) throws -> Contents {
        let payload = manifest.payload
        guard payload.game == game, payload.policyVersion == policyVersion else { throw LoadError.invalidManifest }

        func decode(_ entry: CatalogShardEntry) throws -> Object {
            let bytes = try loadShard(entry)
            guard bytes.count == entry.bytes, CatalogChannelWire.sha256Hex(bytes) == entry.sha256,
                  var document = (try? JSONSerialization.jsonObject(with: bytes)) as? Object,
                  (document.removeValue(forKey: "schemaVersion") as? Int) == 1 else {
                throw LoadError.invalidShard(entry.id)
            }
            document["__id"] = entry.id
            return document
        }
        var entries = Dictionary(payload.shards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard entries.count == payload.shards.count else { throw LoadError.invalidManifest }
        func fixed(_ id: String, kind: CatalogShardKind) throws -> Object {
            guard let entry = entries.removeValue(forKey: id) else { throw LoadError.missingShard(id) }
            guard entry.kind == kind, entry.partitionKey == nil else { throw LoadError.invalidShard(id) }
            return try decode(entry)
        }
        let meta = try fixed("meta", kind: .metadata)
        let finish = try fixed("finish-evidence", kind: .supplement)
        let marketMappings = try decodeMarketMappings(finish)
        let unassigned = try fixed("unassigned-rarities", kind: .supplement)

        var sets: [Object] = []
        for entry in entries.values.sorted(by: { $0.id < $1.id }) {
            guard entry.kind == .set, let provider = entry.partitionKey, !provider.isEmpty,
                  entry.id == "set:" + provider else { throw LoadError.invalidShard(entry.id) }
            let set = try decode(entry)
            guard set["providerID"] as? String == provider else { throw LoadError.invalidShard(entry.id) }
            sets.append(set)
        }

        /// Rows of one field across the set shards, restored to their published order.
        func ordered(_ field: String, value: String) throws -> [Any] {
            var rows: [(Int, Any)] = []
            for set in sets {
                let id = set["__id"] as? String ?? field
                let group: [Any]
                switch set[field] {
                case let list as [Any]: group = list
                case let one as Object: group = [one]
                case is NSNull, nil: group = []
                default: throw LoadError.invalidShard(id)
                }
                for element in group {
                    guard let row = element as? Object, let position = row["position"] as? Int,
                          let item = row[value] else { throw LoadError.invalidShard(id) }
                    rows.append((position, item))
                }
            }
            rows.sort { $0.0 < $1.0 }
            guard rows.map(\.0) == Array(rows.indices) else { throw LoadError.invalidManifest }
            return rows.map(\.1)
        }

        guard var release = meta["release"] as? Object, var snapshot = meta["snapshot"] as? Object,
              var checklist = meta["checklist"] as? Object,
              let finishFilesObject = finish["files"] as? [String: String],
              var rarities = unassigned["rarities"] as? Object else { throw LoadError.invalidShard("meta") }
        release["sets"] = try ordered("signedSet", value: "row")

        var inputs: Object = [:], checklists: Object = [:], resources: [String: String] = [:]
        for set in sets {
            let id = set["__id"] as? String ?? ""
            guard let provider = set["providerID"] as? String,
                  let setRarities = set["rarities"] as? Object,
                  let rows = set["checklistFiles"] as? [String: String] else { throw LoadError.invalidShard(id) }
            if let input = set["signedInput"] as? Object { inputs[provider] = input }
            if let signed = set["signedChecklist"], !(signed is NSNull) { checklists[provider] = signed }
            for (card, rarity) in setRarities {
                guard rarities.updateValue(rarity, forKey: card) == nil else { throw LoadError.invalidShard(id) }
            }
            for (name, value) in rows {
                guard Self.isChecklistResource(name), resources.updateValue(value, forKey: name) == nil else {
                    throw LoadError.invalidShard(id)
                }
            }
        }
        snapshot["entries"] = try ordered("snapshotEntry", value: "row")
        snapshot["checklistInputs"] = inputs
        snapshot["checklists"] = checklists
        snapshot["cardRarities"] = rarities
        let checklistEntries = try ordered("checklistEntries", value: "entry")
        checklist["entries"] = checklistEntries

        guard Set(finishFilesObject.keys) == finishFiles else { throw LoadError.invalidShard("finish-evidence") }
        let named = checklistEntries.compactMap { ($0 as? Object)?["resource"] as? String }
        guard named.count == checklistEntries.count, Set(named).count == named.count,
              Set(named) == Set(resources.keys) else { throw LoadError.invalidManifest }

        let decodedRelease: PokemonCatalogRelease
        do {
            decodedRelease = try PokemonCatalogJSON.decode(PokemonCatalogRelease.self, from: try json(release))
            try PokemonCatalogRegistry.validate(decodedRelease)
        } catch {
            throw LoadError.invalidShard("meta")
        }
        // The publisher counts printings; recounting would decode every file again.
        guard payload.capturedAt == release["generatedAt"] as? String,
              payload.summary.count == 4, payload.summary["printings"] != nil,
              payload.summary["checklistSets"] == .int(checklistEntries.count),
              payload.summary["signedSets"] == .int(decodedRelease.sets.count),
              payload.summary["v1Revision"] == .int(decodedRelease.revision) else {
            throw LoadError.invalidManifest
        }

        // Checklist and finish files travel as their exact text: finish evidence
        // pins the SHA-256 of specific checklist files' bytes.
        var files: [String: Data] = ["manifest.json": try json(checklist)]
        for (name, text) in resources { files[name] = Data(text.utf8) }
        for (name, text) in finishFilesObject { files[name] = Data(text.utf8) }
        let contents = Contents(manifest: manifest, release: decodedRelease, snapshot: try json(snapshot),
                                checklistFiles: files,
                                checklistFingerprint: try fingerprint(checklist: checklist, resources: resources,
                                                                      finish: finishFilesObject),
                                marketMappings: marketMappings)
        // The release must still authenticate the reassembled checklist inputs and rarities.
        _ = try contents.checklistInputs()
        return contents
    }

    private static func decodeMarketMappings(_ finish: Object) throws -> [String: MarketMapping] {
        guard let raw = finish["marketMappings"] else { return [:] }
        let mappings = try PokemonCatalogJSON.decode([MarketMapping].self, from: try json(raw))
        guard !mappings.isEmpty else { throw LoadError.invalidShard("finish-evidence") }
        var byKey: [String: MarketMapping] = [:]
        for item in mappings {
            guard [item.cardID, item.setID, item.variantID, item.number, item.marketName]
                .allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                (1...Int(Int32.max)).contains(item.groupID), (1...Int(Int32.max)).contains(item.productID),
                ["Normal", "Holofoil", "Reverse Holofoil"].contains(item.lane),
                byKey.updateValue(item, forKey: item.priceKey) == nil else {
                throw LoadError.invalidShard("finish-evidence")
            }
        }
        return byKey
    }

    /// Checklist rows live under `sets/` as one flat JSON file each.
    static func isChecklistResource(_ name: String) -> Bool {
        guard name.hasPrefix("sets/"), name.hasSuffix(".json") else { return false }
        let file = name.dropFirst("sets/".count)
        return !file.isEmpty && !file.contains("/") && !file.hasPrefix(".")
    }

    // MARK: - Checklist directory identity

    private static func fingerprint(checklist: Object, resources: [String: String],
                                    finish: [String: String]) throws -> String {
        CatalogChannelWire.sha256Hex(try json(["checklist": checklist, "resources": resources, "finish": finish]))
    }

    private static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed,
                                                                    .withoutEscapingSlashes])
    }
}
