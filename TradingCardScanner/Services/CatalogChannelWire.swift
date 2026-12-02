import CryptoKit
import Foundation

enum CatalogChannelPublicationState: String, Codable, Equatable, Sendable {
    case approved = "approved"
    case candidate = "candidate_not_deployed"
    case bundled = "bundled"
}

enum CatalogShardKind: String, Codable, Equatable, Sendable {
    case metadata = "metadata"
    case cards = "cards"
    case supplement = "supplement"
    case set = "set"

    var sortOrder: Int {
        switch self {
        case .metadata: return 0
        case .cards: return 1
        case .supplement: return 2
        case .set: return 3
        }
    }
}

enum CatalogJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([CatalogJSONValue])
    case object([String: CatalogJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int.self) {
            self = .int(int)
        } else if let double = try? container.decode(Double.self) {
            guard double.isFinite else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Non-finite number")
            }
            self = .double(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([CatalogJSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: CatalogJSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case let .bool(value):
            try container.encode(value)
        case let .int(value):
            try container.encode(value)
        case let .double(value):
            guard value.isFinite else {
                throw EncodingError.invalidValue(value, .init(codingPath: encoder.codingPath, debugDescription: "Non-finite float"))
            }
            try container.encode(value)
        case let .string(value):
            try container.encode(value)
        case let .array(value):
            try container.encode(value)
        case let .object(value):
            try container.encode(value)
        }
    }
}

struct CatalogSignedEnvelope: Codable, Equatable, Sendable {
    let keyID: String
    let payload: String
    let signature: String
}

struct CatalogPointerPayload: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let game: String
    let revision: Int
    let status: String
    let generation: String
    let policyVersion: String
    let publishedAt: String
    let manifestPath: String
    let manifestSHA256: String
    let manifestBytes: Int
    var parentRevision: Int?
    var parentManifestSHA256: String?
    var reviewID: String?
}

struct CatalogShardEntry: Codable, Equatable, Sendable {
    let id: String
    let kind: CatalogShardKind
    let path: String
    let sha256: String
    let bytes: Int
    var partitionKey: String?
}

struct CatalogManifestPayload: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let game: String
    let revision: Int
    let status: String
    let generation: String
    let policyVersion: String
    let capturedAt: String
    let totalShardBytes: Int
    let summary: [String: CatalogJSONValue]
    let shards: [CatalogShardEntry]
    var reviewID: String?
    var parentRevision: Int?
    var parentManifestSHA256: String?
    var checkpointBaseSHA256: String?
    var legacyV1AnchorSHA256: String?
    var ancestors: [String: String]?
}

struct VerifiedCatalogPointer: Equatable, Sendable {
    let envelope: CatalogSignedEnvelope
    let payload: CatalogPointerPayload
    let rawBytes: Data
    let keyID: String
}

struct VerifiedCatalogManifest: Equatable, Sendable {
    let envelope: CatalogSignedEnvelope?
    let payload: CatalogManifestPayload
    let rawBytes: Data
    let manifestEnvelopeSHA256: String
    let keyID: String?
}

struct CatalogV2Limits: Equatable, Sendable {
    let maximumPointerBytes: Int
    let maximumManifestBytes: Int
    let maximumShardBytes: Int
    let maximumShardCount: Int
    let maximumTotalCatalogBytes: Int
    let maximumAncestors: Int

    init(
        maximumPointerBytes: Int = CatalogChannelWire.maximumPointerBytes,
        maximumManifestBytes: Int = CatalogChannelWire.maximumManifestBytes,
        maximumShardBytes: Int = CatalogChannelWire.maximumShardBytes,
        maximumShardCount: Int = CatalogChannelWire.maximumShardCount,
        maximumTotalCatalogBytes: Int = CatalogChannelWire.maximumTotalCatalogBytes,
        maximumAncestors: Int = CatalogChannelWire.maximumAncestors
    ) {
        self.maximumPointerBytes = maximumPointerBytes
        self.maximumManifestBytes = maximumManifestBytes
        self.maximumShardBytes = maximumShardBytes
        self.maximumShardCount = maximumShardCount
        self.maximumTotalCatalogBytes = maximumTotalCatalogBytes
        self.maximumAncestors = maximumAncestors
    }

    static func forGame(_ game: String) -> CatalogV2Limits {
        switch game {
        case "yugioh":
            return CatalogV2Limits(maximumTotalCatalogBytes: 64 * 1_024 * 1_024)
        case "lorcana":
            return CatalogV2Limits(
                maximumShardBytes: 16 * 1_024 * 1_024,
                maximumTotalCatalogBytes: 64 * 1_024 * 1_024
            )
        case "one-piece":
            return CatalogV2Limits(
                maximumShardBytes: 16 * 1_024 * 1_024,
                maximumTotalCatalogBytes: 128 * 1_024 * 1_024
            )
        case "pokemon":
            return CatalogV2Limits(maximumTotalCatalogBytes: 128 * 1_024 * 1_024)
        case "magic":
            return CatalogV2Limits(
                maximumManifestBytes: 8 * 1_024 * 1_024,
                maximumShardBytes: 16 * 1_024 * 1_024,
                maximumTotalCatalogBytes: 256 * 1_024 * 1_024
            )
        default:
            return CatalogV2Limits()
        }
    }
}

enum CatalogChannelWireError: Error, Equatable, Sendable {
    case oversized(actual: Int, limit: Int)
    case malformedJSON
    case unsupportedKeys([String])
    case missingRequiredKeys([String])
    case invalidBase64URL
    case invalidSignature
    case untrustedKeyID(String)
    case invalidPointer(String)
    case invalidManifest(String)
    case pairMismatch(String)
}

enum CatalogChannelWire {
    // Shared release-preflight budget constants (`scripts/catalog_release_preflight.py`).
    // Keep each assignment on a single line of decimal / underscored factors.
    static let maximumPointerBytes = 16 * 1_024
    static let maximumManifestBytes = 4 * 1_024 * 1_024
    static let maximumShardBytes = 8 * 1_024 * 1_024
    static let maximumTotalCatalogBytes = 64 * 1_024 * 1_024
    static let maximumEnvelopeOverheadBytes = 256
    static let maximumAncestors = 2_048
    static let maximumShardCount = 4_096

    private static let envelopeKeys: Set<String> = ["keyID", "payload", "signature"]
    private static let pointerRequiredKeys: Set<String> = [
        "schemaVersion", "game", "revision", "status", "generation", "policyVersion",
        "publishedAt", "manifestPath", "manifestSHA256", "manifestBytes",
    ]
    private static let pointerAllowedKeys: Set<String> = pointerRequiredKeys.union([
        "parentRevision", "parentManifestSHA256", "reviewID",
    ])
    private static let manifestRequiredKeys: Set<String> = [
        "schemaVersion", "game", "revision", "status", "generation", "policyVersion",
        "capturedAt", "totalShardBytes", "summary", "shards",
    ]
    private static let manifestAllowedKeys: Set<String> = manifestRequiredKeys.union([
        "reviewID", "parentRevision", "parentManifestSHA256",
        "checkpointBaseSHA256", "legacyV1AnchorSHA256", "ancestors",
    ])
    private static let shardRequiredKeys: Set<String> = ["id", "kind", "path", "sha256", "bytes"]
    private static let shardAllowedKeys: Set<String> = shardRequiredKeys.union(["partitionKey"])

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func encodeURL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeURL(_ value: String) -> Data? {
        guard !value.isEmpty,
              matchesRegex(value, pattern: "^[A-Za-z0-9_-]+$") else {
            return nil
        }
        let remainder = value.count % 4
        let padded = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            + (remainder == 0 ? "" : String(repeating: "=", count: 4 - remainder))
        guard let decoded = Data(base64Encoded: padded),
              encodeURL(decoded) == value else {
            return nil
        }
        return decoded
    }

    static func estimatedSignedEnvelopeBytes(payloadBytes: Int) -> Int {
        guard payloadBytes > 0 else { return maximumEnvelopeOverheadBytes }
        return ((payloadBytes + 2) / 3) * 4 + maximumEnvelopeOverheadBytes
    }

    static func parseISOUTC(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == value else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: value)
    }

    static func canonicalJSONData<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func signEnvelope(
        payload: Data,
        keyID: String,
        privateKey: Curve25519.Signing.PrivateKey
    ) throws -> Data {
        guard matchesRegex(keyID, pattern: "^[a-z0-9][a-z0-9-]{1,63}$") else {
            throw CatalogChannelWireError.untrustedKeyID(keyID)
        }
        let signature = try privateKey.signature(for: payload)
        let envelope = CatalogSignedEnvelope(
            keyID: keyID,
            payload: encodeURL(payload),
            signature: encodeURL(Data(signature))
        )
        return try canonicalJSONData(envelope)
    }

    static func verifyPointerEnvelope(
        _ rawBytes: Data,
        expectedGame: String,
        keys: [String: Curve25519.Signing.PublicKey],
        expectedState: CatalogChannelPublicationState = .approved,
        requireProductionKey: Bool = true,
        limits: CatalogV2Limits? = nil,
        now: Date = .now
    ) throws -> VerifiedCatalogPointer {
        let gameLimits = limits ?? CatalogV2Limits.forGame(expectedGame)
        guard rawBytes.count <= gameLimits.maximumPointerBytes else {
            throw CatalogChannelWireError.oversized(actual: rawBytes.count, limit: gameLimits.maximumPointerBytes)
        }
        let (envelope, payloadData) = try verifySignedEnvelope(
            rawBytes,
            expectedGame: expectedGame,
            keys: keys,
            requireProductionKey: requireProductionKey
        )
        guard payloadData.count <= gameLimits.maximumPointerBytes else {
            throw CatalogChannelWireError.oversized(actual: payloadData.count, limit: gameLimits.maximumPointerBytes)
        }
        guard estimatedSignedEnvelopeBytes(payloadBytes: payloadData.count) <= gameLimits.maximumPointerBytes else {
            throw CatalogChannelWireError.invalidPointer("Pointer exceeds signed envelope byte budget")
        }
        try validateJSONKeys(in: payloadData, required: pointerRequiredKeys, allowed: pointerAllowedKeys)
        let payload = try decodeStrict(CatalogPointerPayload.self, from: payloadData)
        try validatePointerPayload(
            payload,
            expectedGame: expectedGame,
            expectedState: expectedState,
            limits: gameLimits,
            now: now
        )
        return VerifiedCatalogPointer(
            envelope: envelope,
            payload: payload,
            rawBytes: rawBytes,
            keyID: envelope.keyID
        )
    }

    static func verifyManifestEnvelope(
        _ rawBytes: Data,
        pointer: CatalogPointerPayload? = nil,
        expectedGame: String,
        keys: [String: Curve25519.Signing.PublicKey],
        expectedState: CatalogChannelPublicationState = .approved,
        requireProductionKey: Bool = true,
        limits: CatalogV2Limits? = nil,
        now: Date = .now
    ) throws -> VerifiedCatalogManifest {
        let gameLimits = limits ?? CatalogV2Limits.forGame(expectedGame)
        guard rawBytes.count <= gameLimits.maximumManifestBytes else {
            throw CatalogChannelWireError.oversized(actual: rawBytes.count, limit: gameLimits.maximumManifestBytes)
        }
        let (envelope, payloadData) = try verifySignedEnvelope(
            rawBytes,
            expectedGame: expectedGame,
            keys: keys,
            requireProductionKey: requireProductionKey
        )
        guard payloadData.count <= gameLimits.maximumManifestBytes else {
            throw CatalogChannelWireError.oversized(actual: payloadData.count, limit: gameLimits.maximumManifestBytes)
        }
        guard estimatedSignedEnvelopeBytes(payloadBytes: payloadData.count) <= gameLimits.maximumManifestBytes else {
            throw CatalogChannelWireError.invalidManifest("Manifest exceeds signed envelope byte budget")
        }
        try validateManifestJSONStructure(payloadData)
        let payload = try decodeStrict(CatalogManifestPayload.self, from: payloadData)
        try validateManifestPayload(
            payload,
            expectedGame: expectedGame,
            expectedState: expectedState,
            limits: gameLimits,
            now: now
        )
        if let pointer {
            try verifyPointerManifestPair(
                pointer: pointer,
                manifest: payload,
                manifestEnvelopeBytes: rawBytes,
                limits: gameLimits
            )
        }
        return VerifiedCatalogManifest(
            envelope: envelope,
            payload: payload,
            rawBytes: rawBytes,
            manifestEnvelopeSHA256: sha256Hex(rawBytes),
            keyID: envelope.keyID
        )
    }

    static func verifyUnsignedManifest(
        _ rawBytes: Data,
        expectedGame: String,
        expectedState: CatalogChannelPublicationState = .bundled,
        limits: CatalogV2Limits? = nil,
        now: Date? = nil
    ) throws -> VerifiedCatalogManifest {
        let gameLimits = limits ?? CatalogV2Limits.forGame(expectedGame)
        guard rawBytes.count <= gameLimits.maximumManifestBytes else {
            throw CatalogChannelWireError.oversized(actual: rawBytes.count, limit: gameLimits.maximumManifestBytes)
        }
        try validateManifestJSONStructure(rawBytes)
        let payload = try decodeStrict(CatalogManifestPayload.self, from: rawBytes)
        try validateManifestPayload(
            payload,
            expectedGame: expectedGame,
            expectedState: expectedState,
            limits: gameLimits,
            now: now
        )
        return VerifiedCatalogManifest(
            envelope: nil,
            payload: payload,
            rawBytes: rawBytes,
            manifestEnvelopeSHA256: sha256Hex(rawBytes),
            keyID: nil
        )
    }

    static func verifyPointerManifestPair(
        pointer: CatalogPointerPayload,
        manifest: CatalogManifestPayload,
        manifestEnvelopeBytes: Data,
        limits: CatalogV2Limits? = nil
    ) throws {
        let gameLimits = limits ?? CatalogV2Limits.forGame(pointer.game)
        guard manifestEnvelopeBytes.count <= gameLimits.maximumManifestBytes else {
            throw CatalogChannelWireError.oversized(actual: manifestEnvelopeBytes.count, limit: gameLimits.maximumManifestBytes)
        }
        guard manifestEnvelopeBytes.count == pointer.manifestBytes else {
            throw CatalogChannelWireError.pairMismatch("manifestBytes mismatch: \(manifestEnvelopeBytes.count) != \(pointer.manifestBytes)")
        }
        let digest = sha256Hex(manifestEnvelopeBytes)
        guard digest == pointer.manifestSHA256 else {
            throw CatalogChannelWireError.pairMismatch("manifestSHA256 mismatch: \(digest) != \(pointer.manifestSHA256)")
        }
        guard pointer.schemaVersion == manifest.schemaVersion,
              pointer.game == manifest.game,
              pointer.revision == manifest.revision,
              pointer.status == manifest.status,
              pointer.generation == manifest.generation,
              pointer.policyVersion == manifest.policyVersion,
              pointer.reviewID == manifest.reviewID,
              pointer.parentRevision == manifest.parentRevision,
              pointer.parentManifestSHA256 == manifest.parentManifestSHA256 else {
            throw CatalogChannelWireError.pairMismatch("Pointer and manifest header fields do not match")
        }
    }

    static func canInstallFromAncestry(
        manifest: VerifiedCatalogManifest,
        activeRevision: Int?,
        activeManifestSHA256: String?,
        bundledAnchorSHA256: String?,
        legacyV1AnchorSHA256: String? = nil,
        additionalLegacyV1Anchors: Set<String> = []
    ) -> Bool {
        let payload = manifest.payload
        if activeRevision != nil || activeManifestSHA256 != nil {
            guard let activeRev = activeRevision,
                  let activeSHA = activeManifestSHA256 else {
                return false
            }
            if activeRev == payload.revision {
                return activeSHA == manifest.manifestEnvelopeSHA256
            }
            guard payload.revision > activeRev else {
                return false
            }
            if payload.parentRevision == activeRev,
               payload.parentManifestSHA256 == activeSHA {
                return true
            }
            return payload.ancestors?[String(activeRev)] == activeSHA
        }

        // Fresh install or v1 -> v2 migration must prove ancestry against a
        // trusted client anchor; never accept an unanchored hosted release.
        let legacyAnchors = additionalLegacyV1Anchors.union(legacyV1AnchorSHA256.map { [$0] } ?? [])
        guard bundledAnchorSHA256 != nil || !legacyAnchors.isEmpty else {
            return false
        }

        if let bundledAnchorSHA256 {
            if manifest.manifestEnvelopeSHA256 == bundledAnchorSHA256
                || payload.checkpointBaseSHA256 == bundledAnchorSHA256
                || (payload.parentRevision == nil && payload.parentManifestSHA256 == bundledAnchorSHA256)
                || payload.ancestors?.values.contains(bundledAnchorSHA256) == true {
                return true
            }
        }
        for anchor in legacyAnchors {
            if payload.legacyV1AnchorSHA256 == anchor
                || payload.checkpointBaseSHA256 == anchor
                || (payload.parentRevision == nil && payload.parentManifestSHA256 == anchor) {
                return true
            }
        }
        return false
    }

    // MARK: - Private validation helpers

    private static func verifySignedEnvelope(
        _ rawBytes: Data,
        expectedGame: String,
        keys: [String: Curve25519.Signing.PublicKey],
        requireProductionKey: Bool
    ) throws -> (CatalogSignedEnvelope, Data) {
        try validateJSONKeys(in: rawBytes, required: envelopeKeys, allowed: envelopeKeys)
        let envelope = try decodeStrict(CatalogSignedEnvelope.self, from: rawBytes)
        guard matchesRegex(envelope.keyID, pattern: "^[a-z0-9][a-z0-9-]{1,63}$") else {
            throw CatalogChannelWireError.untrustedKeyID(envelope.keyID)
        }
        let expectedPrefix = requireProductionKey ? "\(expectedGame)-production-" : "\(expectedGame)-"
        guard envelope.keyID.hasPrefix(expectedPrefix),
              let publicKey = keys[envelope.keyID] else {
            throw CatalogChannelWireError.untrustedKeyID(envelope.keyID)
        }
        guard envelope.signature.count == 86,
              let signatureBytes = decodeURL(envelope.signature),
              signatureBytes.count == 64,
              let payloadBytes = decodeURL(envelope.payload) else {
            throw CatalogChannelWireError.invalidBase64URL
        }
        guard publicKey.isValidSignature(signatureBytes, for: payloadBytes) else {
            throw CatalogChannelWireError.invalidSignature
        }
        return (envelope, payloadBytes)
    }

    private static func validatePointerPayload(
        _ pointer: CatalogPointerPayload,
        expectedGame: String,
        expectedState: CatalogChannelPublicationState,
        limits: CatalogV2Limits,
        now: Date
    ) throws {
        guard pointer.schemaVersion == 2 else {
            throw CatalogChannelWireError.invalidPointer("Unsupported schemaVersion \(pointer.schemaVersion)")
        }
        try validateHeader(
            game: pointer.game,
            expectedGame: expectedGame,
            revision: pointer.revision,
            status: pointer.status,
            expectedState: expectedState,
            generation: pointer.generation,
            policyVersion: pointer.policyVersion,
            reviewID: pointer.reviewID,
            parentRevision: pointer.parentRevision,
            parentManifestSHA256: pointer.parentManifestSHA256,
            isPointer: true
        )
        guard let publishedAt = parseISOUTC(pointer.publishedAt) else {
            throw CatalogChannelWireError.invalidPointer("Invalid publishedAt timestamp")
        }
        guard now.timeIntervalSince1970.isFinite, publishedAt <= now.addingTimeInterval(300) else {
            throw CatalogChannelWireError.invalidPointer("Pointer publishedAt is in the future")
        }
        guard isValidHex64(pointer.manifestSHA256) else {
            throw CatalogChannelWireError.invalidPointer("Invalid manifestSHA256")
        }
        guard (1...limits.maximumManifestBytes).contains(pointer.manifestBytes) else {
            throw CatalogChannelWireError.invalidPointer("manifestBytes out of allowed range")
        }
        let expectedPath = "\(pointer.game)/v2/manifests/\(pointer.manifestSHA256).json"
        guard pointer.manifestPath == expectedPath else {
            throw CatalogChannelWireError.invalidPointer("Unexpected manifestPath \(pointer.manifestPath)")
        }
    }

    private static func validateManifestPayload(
        _ manifest: CatalogManifestPayload,
        expectedGame: String,
        expectedState: CatalogChannelPublicationState,
        limits: CatalogV2Limits,
        now: Date?
    ) throws {
        guard manifest.schemaVersion == 2 else {
            throw CatalogChannelWireError.invalidManifest("Unsupported schemaVersion \(manifest.schemaVersion)")
        }
        try validateHeader(
            game: manifest.game,
            expectedGame: expectedGame,
            revision: manifest.revision,
            status: manifest.status,
            expectedState: expectedState,
            generation: manifest.generation,
            policyVersion: manifest.policyVersion,
            reviewID: manifest.reviewID,
            parentRevision: manifest.parentRevision,
            parentManifestSHA256: manifest.parentManifestSHA256,
            isPointer: false
        )
        guard let capturedAt = parseISOUTC(manifest.capturedAt) else {
            throw CatalogChannelWireError.invalidManifest("Invalid capturedAt timestamp")
        }
        if let now {
            guard now.timeIntervalSince1970.isFinite, capturedAt <= now.addingTimeInterval(300) else {
                throw CatalogChannelWireError.invalidManifest("Manifest capturedAt is in the future")
            }
        }
        if let checkpoint = manifest.checkpointBaseSHA256, !isValidHex64(checkpoint) {
            throw CatalogChannelWireError.invalidManifest("Invalid checkpointBaseSHA256")
        }
        if let legacyAnchor = manifest.legacyV1AnchorSHA256, !isValidHex64(legacyAnchor) {
            throw CatalogChannelWireError.invalidManifest("Invalid legacyV1AnchorSHA256")
        }
        if let ancestors = manifest.ancestors {
            guard ancestors.count <= limits.maximumAncestors else {
                throw CatalogChannelWireError.invalidManifest("ancestors count exceeds limit \(limits.maximumAncestors)")
            }
            for (revisionKey, digest) in ancestors {
                guard !revisionKey.isEmpty,
                      revisionKey.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let ancestorRev = Int(revisionKey),
                      (1..<manifest.revision).contains(ancestorRev),
                      isValidHex64(digest) else {
                    throw CatalogChannelWireError.invalidManifest("Invalid ancestor entry \(revisionKey)")
                }
            }
            if let parentRev = manifest.parentRevision {
                guard ancestors[String(parentRev)] == manifest.parentManifestSHA256 else {
                    throw CatalogChannelWireError.invalidManifest("ancestors[parentRevision] must equal parentManifestSHA256")
                }
            }
        }
        guard !manifest.summary.isEmpty else {
            throw CatalogChannelWireError.invalidManifest("summary must be non-empty")
        }
        guard (1...limits.maximumShardCount).contains(manifest.shards.count) else {
            throw CatalogChannelWireError.invalidManifest("shards count out of allowed range")
        }

        var seenIDs = Set<String>()
        var seenPaths = Set<String>()
        var seenPartitions = Set<String>()
        var totalBytes = 0

        for index in manifest.shards.indices {
            let shard = manifest.shards[index]
            guard matchesRegex(shard.id, pattern: "^[A-Za-z0-9:._-]{1,128}$"),
                  seenIDs.insert(shard.id).inserted else {
                throw CatalogChannelWireError.invalidManifest("Invalid or duplicate shard id \(shard.id)")
            }
            guard isValidHex64(shard.sha256) else {
                throw CatalogChannelWireError.invalidManifest("Invalid shard sha256 for \(shard.id)")
            }
            guard (1...limits.maximumShardBytes).contains(shard.bytes) else {
                throw CatalogChannelWireError.invalidManifest("Shard bytes out of range for \(shard.id)")
            }
            let expectedPath = "\(manifest.game)/v2/shards/\(shard.sha256).json"
            guard shard.path == expectedPath,
                  seenPaths.insert(shard.path).inserted else {
                throw CatalogChannelWireError.invalidManifest("Invalid or duplicate shard path \(shard.path)")
            }
            if let partitionKey = shard.partitionKey {
                guard !partitionKey.isEmpty else {
                    throw CatalogChannelWireError.invalidManifest("Empty partitionKey for \(shard.id)")
                }
                let uniquePartition = "\(shard.kind.rawValue)\u{0}\(partitionKey)"
                guard seenPartitions.insert(uniquePartition).inserted else {
                    throw CatalogChannelWireError.invalidManifest("Duplicate shard partitionKey \(partitionKey)")
                }
            }
            if index > 0 {
                let previous = manifest.shards[index - 1]
                let ordered = (previous.kind.sortOrder, previous.id) < (shard.kind.sortOrder, shard.id)
                guard ordered else {
                    throw CatalogChannelWireError.invalidManifest("shards not in canonical sorted order")
                }
            }
            let (nextTotal, overflow) = totalBytes.addingReportingOverflow(shard.bytes)
            guard !overflow, nextTotal <= limits.maximumTotalCatalogBytes else {
                throw CatalogChannelWireError.invalidManifest("totalShardBytes exceeds limit \(limits.maximumTotalCatalogBytes)")
            }
            totalBytes = nextTotal
        }
        guard manifest.totalShardBytes == totalBytes else {
            throw CatalogChannelWireError.invalidManifest("totalShardBytes \(manifest.totalShardBytes) != \(totalBytes)")
        }
    }

    private static func validateHeader(
        game: String,
        expectedGame: String,
        revision: Int,
        status: String,
        expectedState: CatalogChannelPublicationState,
        generation: String,
        policyVersion: String,
        reviewID: String?,
        parentRevision: Int?,
        parentManifestSHA256: String?,
        isPointer: Bool
    ) throws {
        func fail(_ message: String) -> Error {
            isPointer
                ? CatalogChannelWireError.invalidPointer(message)
                : CatalogChannelWireError.invalidManifest(message)
        }
        guard matchesRegex(game, pattern: "^[a-z0-9][a-z0-9-]{0,31}$"),
              game == expectedGame else {
            throw fail("Invalid game identifier \(game)")
        }
        guard (1...100_000).contains(revision) else {
            throw fail("Revision out of range \(revision)")
        }
        guard status == expectedState.rawValue else {
            throw fail("Unexpected publication status \(status)")
        }
        guard matchesRegex(generation, pattern: "^[a-z0-9][a-z0-9-]{1,95}$") else {
            throw fail("Invalid generation \(generation)")
        }
        guard !policyVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw fail("Empty policyVersion")
        }
        if status == CatalogChannelPublicationState.approved.rawValue {
            guard let reviewID, matchesRegex(reviewID, pattern: "^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$") else {
                throw fail("Approved release requires valid reviewID")
            }
        } else if let reviewID, !matchesRegex(reviewID, pattern: "^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$") {
            throw fail("Invalid reviewID \(reviewID)")
        }
        if let parentRevision {
            guard (1..<revision).contains(parentRevision) else {
                throw fail("parentRevision \(parentRevision) out of range for revision \(revision)")
            }
            guard parentManifestSHA256 != nil else {
                throw fail("parentManifestSHA256 required when parentRevision is set")
            }
        }
        if let parentManifestSHA256, !isValidHex64(parentManifestSHA256) {
            throw fail("Invalid parentManifestSHA256")
        }
    }

    private static func validateManifestJSONStructure(_ data: Data) throws {
        let obj = try validateJSONKeys(in: data, required: manifestRequiredKeys, allowed: manifestAllowedKeys)
        guard let shards = obj["shards"] as? [Any] else {
            throw CatalogChannelWireError.malformedJSON
        }
        for shardAny in shards {
            guard let shardDict = shardAny as? [String: Any] else {
                throw CatalogChannelWireError.malformedJSON
            }
            try checkKeys(in: shardDict, required: shardRequiredKeys, allowed: shardAllowedKeys)
        }
    }

    @discardableResult
    private static func validateJSONKeys(
        in data: Data,
        required: Set<String>,
        allowed: Set<String>
    ) throws -> [String: Any] {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw CatalogChannelWireError.malformedJSON
        }
        guard let object = parsed as? [String: Any] else {
            throw CatalogChannelWireError.malformedJSON
        }
        try checkKeys(in: object, required: required, allowed: allowed)
        return object
    }

    private static func checkKeys(
        in object: [String: Any],
        required: Set<String>,
        allowed: Set<String>
    ) throws {
        let keys = Set(object.keys)
        let missing = required.subtracting(keys).sorted()
        if !missing.isEmpty {
            throw CatalogChannelWireError.missingRequiredKeys(missing)
        }
        let unsupported = keys.subtracting(allowed).sorted()
        if !unsupported.isEmpty {
            throw CatalogChannelWireError.unsupportedKeys(unsupported)
        }
    }

    private static func decodeStrict<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw CatalogChannelWireError.malformedJSON
        }
    }

    private static func isValidHex64(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    private static func matchesRegex(_ value: String, pattern: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }
}
