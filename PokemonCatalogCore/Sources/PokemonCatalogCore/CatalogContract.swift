import CryptoKit
import Foundation

/// The wire contract shared by the iOS client and the publisher.
///
/// This module deliberately has no UIKit or app-target dependency. The app can
/// therefore verify a release in its normal runtime while the macOS publisher
/// and CI use the same bytes and validation rules.
public enum PokemonCatalogCoreContract {
    // Keep additive provider metadata in schema 1. The installed remote-
    // authority client is intentionally strict about the release version, but
    // Codable safely ignores fields it does not know yet.
    public static let releaseSchemaVersion = 1
    public static let snapshotSchemaVersion = 1
    public static let rulesVersion = 2
    public static let catalogKind = "pokemon"
}

public struct PokemonCatalogReleaseEnvelope: Codable, Equatable, Sendable {
    public let keyID: String
    public let payload: String
    public let signature: String

    public init(keyID: String, payload: String, signature: String) {
        self.keyID = keyID
        self.payload = payload
        self.signature = signature
    }
}

public struct PokemonCatalogRelease: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = PokemonCatalogCoreContract.releaseSchemaVersion
    public static let currentCatalogKind = PokemonCatalogCoreContract.catalogKind

    public let schemaVersion: Int
    /// Additive schema-1 domain marker. Legacy releases omit this field and
    /// remain valid; new publisher-generated releases always carry `pokemon`.
    public let catalogKind: String?
    public let revision: Int
    public let generatedAt: Date
    public let sets: [PokemonCatalogSetDescriptor]
    public let englishExclusions: PokemonCatalogEnglishExclusions?
    /// Authenticates the checklist inputs hosted with this immutable revision.
    public let checklistInputSHA256: String?
    /// Authenticates the snapshot's card rarity table. Additive: older apps
    /// ignore both, and releases without it simply carry no rarity.
    public let cardRaritySHA256: String?
    /// Authenticates the snapshot's reviewed TCGplayer market-mapping table.
    /// Additive within schema 1: older apps ignore both the digest and table.
    public let marketMappingsSHA256: String?

    public init(
        schemaVersion: Int = PokemonCatalogRelease.currentSchemaVersion,
        catalogKind: String? = nil,
        revision: Int,
        generatedAt: Date,
        sets: [PokemonCatalogSetDescriptor],
        englishExclusions: PokemonCatalogEnglishExclusions? = nil,
        checklistInputSHA256: String? = nil,
        cardRaritySHA256: String? = nil,
        marketMappingsSHA256: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.catalogKind = catalogKind
        self.revision = revision
        self.generatedAt = generatedAt
        self.sets = sets
        self.englishExclusions = englishExclusions
        self.checklistInputSHA256 = checklistInputSHA256
        self.cardRaritySHA256 = cardRaritySHA256
        self.marketMappingsSHA256 = marketMappingsSHA256
    }
}

/// A provider-backed membership list for a product whose physical printed
/// identities are not represented by the provider's local IDs. The provider
/// card ID remains the stable lookup key; the printed identity is the signed
/// recognition evidence used by the scanner.
public struct PokemonCatalogMembershipRecognition: Codable, Equatable, Hashable, Sendable {
    public struct Member: Codable, Equatable, Hashable, Sendable {
        public let providerCardID: String
        public let canonicalName: String
        public let printedLocalID: String
        public let printedDenominator: Int

        public init(
            providerCardID: String,
            canonicalName: String,
            printedLocalID: String,
            printedDenominator: Int
        ) {
            self.providerCardID = providerCardID
            self.canonicalName = canonicalName
            self.printedLocalID = printedLocalID
            self.printedDenominator = printedDenominator
        }
    }

    public let members: [Member]

    public init(members: [Member]) {
        self.members = members
    }
}

/// Publisher-approved per-card artwork used only when the primary provider's
/// set brief supplies no card image. The local ID is the primary-provider key;
/// the secondary provider's number is deliberately not exposed to the device.
public struct PokemonCatalogCardArtwork: Codable, Equatable, Hashable, Sendable {
    public let localID: String
    public let thumbnailURL: String
    public let imageURL: String

    public init(localID: String, thumbnailURL: String, imageURL: String) {
        self.localID = localID
        self.thumbnailURL = thumbnailURL
        self.imageURL = imageURL
    }
}

/// Publisher-reviewed binding from one physical Pokémon card printing to its
/// exact TCGplayer product and price lane. Additive within schema 1: older
/// clients ignore this field while decoding newer releases, and it grants no
/// scanner authority.
public struct PokemonCatalogMarketMapping: Codable, Equatable, Hashable, Sendable {
    public static let allowedLanes: Set<String> = [
        "Normal",
        "Holofoil",
        "Reverse Holofoil",
        "1st Edition",
        "Unlimited",
        "1st Edition Holofoil",
        "Unlimited Holofoil",
    ]

    public static let allowedPrintRuns: Set<String> = [
        "firstEdition",
        "shadowless",
        "unlimited",
    ]

    public let providerCardID: String
    public let variantID: String
    public let printRun: String?
    public let tcgplayerGroupID: Int
    public let tcgplayerProductID: Int
    public let lane: String

    public init(
        providerCardID: String,
        variantID: String,
        printRun: String? = nil,
        tcgplayerGroupID: Int,
        tcgplayerProductID: Int,
        lane: String
    ) {
        self.providerCardID = providerCardID
        self.variantID = variantID
        self.printRun = printRun
        self.tcgplayerGroupID = tcgplayerGroupID
        self.tcgplayerProductID = tcgplayerProductID
        self.lane = lane
    }

    public var mappingKey: String {
        "\(providerCardID.lowercased()):\(variantID):\(printRun ?? "")"
    }

    /// Ensures the mapping's physical variant, print run, and TCGplayer lane describe
    /// the same physical card edition and finish rather than a mismatched pair.
    public var hasCompatibleFinishAndEdition: Bool {
        guard Self.allowedLanes.contains(lane),
              printRun == nil || Self.allowedPrintRuns.contains(printRun!) else {
            return false
        }
        switch variantID {
        case "normal":
            switch printRun {
            case nil: return lane == "Normal"
            case "firstEdition": return lane == "1st Edition"
            case "unlimited", "shadowless": return lane == "Unlimited" || lane == "Normal"
            default: return false
            }
        case "holo":
            switch printRun {
            case nil: return lane == "Holofoil"
            case "firstEdition": return lane == "1st Edition Holofoil"
            case "unlimited", "shadowless": return lane == "Unlimited Holofoil" || lane == "Holofoil"
            default: return false
            }
        case "reverse":
            return (printRun == nil || printRun == "unlimited") && lane == "Reverse Holofoil"
        default:
            guard printRun == nil else { return false }
            if variantID.hasPrefix("pokemonStamp|") {
                let parts = variantID.split(separator: "|", omittingEmptySubsequences: false)
                guard parts.count == 4, !parts[2].isEmpty, parts[3].isEmpty || parts[3] == "unlimited" else {
                    return false
                }
                return Self.matchesUnqualifiedLane(variantID: String(parts[1]), lane: lane)
            }
            return Self.matchesUnqualifiedLane(variantID: variantID, lane: lane)
        }
    }

    private static func matchesUnqualifiedLane(variantID: String, lane: String) -> Bool {
        switch variantID {
        case "normal": return lane == "Normal"
        case "holo", "jumbo", "pokemonObject|holo|cosmos|": return lane == "Holofoil"
        case "reverse", "pokemonObject|reverse||", "pokemonObject|reverse||peelable-ditto",
             "pokemonObject|reverse|cosmos|": return lane == "Reverse Holofoil"
        // Pattern parallels use dedicated products. TCGplayer may label the
        // foil lane either way on those exact products.
        case "pokeBall", "masterBall", "duskBall", "friendBall", "quickBall", "loveBall",
             "wave", "cosmos", "energy":
            return lane == "Holofoil" || lane == "Reverse Holofoil"
        default:
            return ["Normal", "Holofoil"].contains(lane)
                && variantID.range(of: "^trickOrTrade[0-9]{4}\(lane)$", options: .regularExpression) != nil
        }
    }

    public static func canonicalSort(_ lhs: Self, _ rhs: Self) -> Bool {
        // Compare wire bytes rather than Swift's Unicode-normalized String ordering.
        for (left, right) in [
            (lhs.providerCardID.lowercased(), rhs.providerCardID.lowercased()),
            (lhs.variantID, rhs.variantID),
            (lhs.printRun ?? "", rhs.printRun ?? ""),
            (lhs.providerCardID, rhs.providerCardID),
        ] where !left.utf8.elementsEqual(right.utf8) {
            return left.utf8.lexicographicallyPrecedes(right.utf8)
        }
        let leftKey = (
            lhs.tcgplayerGroupID,
            lhs.tcgplayerProductID,
            lhs.lane
        )
        let rightKey = (
            rhs.tcgplayerGroupID,
            rhs.tcgplayerProductID,
            rhs.lane
        )
        return leftKey < rightKey
    }
}

public enum PokemonCatalogMarketMappings {
    /// Canonical JSON encoding shared byte-for-byte with Python market-feed validation
    /// (sorted keys, UTF-8, unescaped forward slashes, deterministic mapping order).
    public static func encodeCanonical(_ mappings: [PokemonCatalogMarketMapping]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(mappings.sorted(by: PokemonCatalogMarketMapping.canonicalSort))
    }

    public static func digest(_ mappings: [PokemonCatalogMarketMapping]) throws -> String {
        try SHA256.hash(data: encodeCanonical(mappings)).map { String(format: "%02x", $0) }.joined()
    }

    public static func setID(forProviderCardID cardID: String, validSetIDs: Set<String>) -> String? {
        let lowerCardID = cardID.lowercased()
        let normalizedSetIDs = Set(validSetIDs.map { $0.lowercased() })
        return normalizedSetIDs
            .filter { setID in
                let prefix = setID + "-"
                return lowerCardID.hasPrefix(prefix) && lowerCardID.count > prefix.count
            }
            .max { $0.count < $1.count }
    }
}

/// Protected membership or an exact product exclusion for a reviewed object. Source URLs
/// are review receipts, not proof inferred from a provider product handle.
public struct PokemonCatalogAdditionalVariant: Codable, Equatable, Hashable, Sendable {
    public let providerCardID: String
    public let canonicalName: String
    public let variantID: String
    public let providerType: String
    public let tcgplayerProductID: Int?
    public let evidenceURLs: [String]
    public let providerStamps: [String]?
    /// Only these reviewed bad handles may be replaced. Unknown conflicts
    /// remain unresolved, and quotes attached to a replaced handle are not used.
    public let replacesProviderProductIDs: [Int]?
    /// An exclusion corrects a price association without asserting membership.
    public let excludedTCGplayerProductIDs: [Int]?
    public let providerFoil: String?
    /// Retain legacy Normal records, but require physical review before use.
    public let normalNeedsReview: Bool?

    public var addsMembership: Bool { (excludedTCGplayerProductIDs ?? []).isEmpty }

    public var exclusionVariantID: String {
        let base = providerFoil ?? providerType
        let stamps = (providerStamps ?? []).sorted()
        return stamps.isEmpty ? base : "pokemonStamp|\(base)|\(stamps.joined(separator: ","))|"
    }

    public init(providerCardID: String, canonicalName: String, variantID: String, providerType: String,
                tcgplayerProductID: Int? = nil, evidenceURLs: [String],
                providerStamps: [String]? = nil, replacesProviderProductIDs: [Int]? = nil,
                excludedTCGplayerProductIDs: [Int]? = nil, providerFoil: String? = nil,
                normalNeedsReview: Bool? = nil) {
        self.providerCardID = providerCardID
        self.canonicalName = canonicalName
        self.variantID = variantID
        self.providerType = providerType
        self.tcgplayerProductID = tcgplayerProductID
        self.evidenceURLs = evidenceURLs
        self.providerStamps = providerStamps
        self.replacesProviderProductIDs = replacesProviderProductIDs
        self.excludedTCGplayerProductIDs = excludedTCGplayerProductIDs
        self.providerFoil = providerFoil
        self.normalNeedsReview = normalNeedsReview
    }

    public func matchesProviderDetail(type: String?, size: String?, foil: String?, stamp: [String]?,
                                      subtype: String?, languages: [String]?) -> Bool {
        guard type == providerType,
              languages == nil || languages!.contains(where: { $0.lowercased() == "en" }),
              subtype == nil || subtype?.lowercased() == "unlimited",
              (stamp ?? []).map({ $0.lowercased() }).sorted() == (providerStamps ?? []).sorted() else { return false }
        if variantID == "jumbo" {
            return size?.lowercased() == "jumbo" && (foil ?? "").isEmpty
        }
        if !addsMembership {
            return size?.lowercased() == "standard" && (foil ?? "").lowercased() == (providerFoil ?? "")
        }
        if ["normal", "holo", "reverse"].contains(variantID) {
            return size?.lowercased() != "jumbo" && (foil ?? "").isEmpty
        }
        return variantID == "cosmos" && size?.lowercased() != "jumbo" && foil?.lowercased() == "cosmos"
    }
}

public struct PokemonCatalogSetDescriptor: Codable, Equatable, Hashable, Sendable {
    public enum RecognitionKind: String, Codable, Sendable {
        case expansion
        case promo
        case energy
        case notScannable
    }

    public let providerSetID: String
    /// Canonical provider content consumed by the checklist materializer.
    /// `nil` is meaningful: a legacy schema-1 release predates signed
    /// provider fingerprints and must not be treated as an empty target.
    public let providerFingerprint: String?
    /// Changes when the provider's numbered identities or finish evidence change.
    public let providerAcquisitionFingerprint: String?
    /// Optional publisher-resolved artwork relationship. This is protected
    /// configuration, not an automatic provider-content field.
    public let parentProviderSetID: String?
    public let displayName: String?
    public let releaseDate: String?
    public let releaseOrder: Int?
    public let recognitionKind: RecognitionKind

    public let printedCode: String?
    public let officialCount: Int?

    public let printedPrefix: String?
    public let catalogLocalIDPrefix: String?
    public let localIDPadWidth: Int?

    public let scanEnabled: Bool
    public let logoURL: String?
    public let symbolURL: String?
    /// Optional reviewed source identifier for a bundled logo/symbol pair.
    /// This keeps the app's local-artwork availability mapping in signed
    /// catalog data for newly discovered sets while remaining optional for
    /// legacy releases.
    public let bundledArtworkSourceID: String?
    /// Up to three publisher-validated card image URLs used after set artwork
    /// candidates fail. This is presentation metadata, never scanner authority.
    public let artworkFallbackURLs: [String]?
    /// Per-card artwork used only to fill missing primary-provider images.
    /// This remains presentation metadata and never enters recognition indexes.
    public let cardArtwork: [PokemonCatalogCardArtwork]?
    public let rulesVersion: Int
    public let membershipRecognition: PokemonCatalogMembershipRecognition?
    public let additionalVariants: [PokemonCatalogAdditionalVariant]?

    public init(
        providerSetID: String,
        displayName: String?,
        releaseDate: String?,
        releaseOrder: Int?,
        recognitionKind: RecognitionKind,
        printedCode: String?,
        officialCount: Int?,
        printedPrefix: String?,
        catalogLocalIDPrefix: String?,
        localIDPadWidth: Int?,
        scanEnabled: Bool,
        logoURL: String?,
        symbolURL: String?,
        providerFingerprint: String? = nil,
        providerAcquisitionFingerprint: String? = nil,
        parentProviderSetID: String? = nil,
        bundledArtworkSourceID: String? = nil,
        artworkFallbackURLs: [String]? = nil,
        cardArtwork: [PokemonCatalogCardArtwork]? = nil,
        rulesVersion: Int = PokemonCatalogCoreContract.rulesVersion,
        membershipRecognition: PokemonCatalogMembershipRecognition? = nil,
        additionalVariants: [PokemonCatalogAdditionalVariant]? = nil
    ) {
        self.providerSetID = providerSetID
        self.providerFingerprint = providerFingerprint
        self.providerAcquisitionFingerprint = providerAcquisitionFingerprint
        self.parentProviderSetID = parentProviderSetID
        self.displayName = displayName
        self.releaseDate = releaseDate
        self.releaseOrder = releaseOrder
        self.recognitionKind = recognitionKind
        self.printedCode = printedCode
        self.officialCount = officialCount
        self.printedPrefix = printedPrefix
        self.catalogLocalIDPrefix = catalogLocalIDPrefix
        self.localIDPadWidth = localIDPadWidth
        self.scanEnabled = scanEnabled
        self.logoURL = logoURL
        self.symbolURL = symbolURL
        self.bundledArtworkSourceID = bundledArtworkSourceID
        self.artworkFallbackURLs = artworkFallbackURLs
        self.cardArtwork = cardArtwork
        self.rulesVersion = rulesVersion
        self.membershipRecognition = membershipRecognition
        self.additionalVariants = additionalVariants
    }

    private enum CodingKeys: String, CodingKey {
        case providerSetID
        case providerFingerprint
        case providerAcquisitionFingerprint
        case parentProviderSetID
        case displayName
        case releaseDate
        case releaseOrder
        case recognitionKind
        case printedCode
        case officialCount
        case printedPrefix
        case catalogLocalIDPrefix
        case localIDPadWidth
        case scanEnabled
        case logoURL
        case symbolURL
        case bundledArtworkSourceID
        case artworkFallbackURLs
        case cardArtwork
        case rulesVersion
        case membershipRecognition
        case additionalVariants
    }

    /// The optional fingerprint is additive within schema 1. A legacy
    /// descriptor that predates the field decodes with `nil`, which lets the
    /// publisher establish the first baseline without making the installed
    /// schema-1 client reject the release.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        providerSetID = try container.decode(String.self, forKey: .providerSetID)
        providerFingerprint = try container.decodeIfPresent(String.self, forKey: .providerFingerprint)
        providerAcquisitionFingerprint = try container.decodeIfPresent(String.self, forKey: .providerAcquisitionFingerprint)
        parentProviderSetID = try container.decodeIfPresent(String.self, forKey: .parentProviderSetID)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        releaseDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
        releaseOrder = try container.decodeIfPresent(Int.self, forKey: .releaseOrder)
        recognitionKind = try container.decode(
            RecognitionKind.self,
            forKey: .recognitionKind
        )
        printedCode = try container.decodeIfPresent(String.self, forKey: .printedCode)
        officialCount = try container.decodeIfPresent(Int.self, forKey: .officialCount)
        printedPrefix = try container.decodeIfPresent(String.self, forKey: .printedPrefix)
        catalogLocalIDPrefix = try container.decodeIfPresent(
            String.self,
            forKey: .catalogLocalIDPrefix
        )
        localIDPadWidth = try container.decodeIfPresent(Int.self, forKey: .localIDPadWidth)
        scanEnabled = try container.decode(Bool.self, forKey: .scanEnabled)
        logoURL = try container.decodeIfPresent(String.self, forKey: .logoURL)
        symbolURL = try container.decodeIfPresent(String.self, forKey: .symbolURL)
        bundledArtworkSourceID = try container.decodeIfPresent(
            String.self,
            forKey: .bundledArtworkSourceID
        )
        artworkFallbackURLs = try container.decodeIfPresent(
            [String].self,
            forKey: .artworkFallbackURLs
        )
        cardArtwork = try container.decodeIfPresent(
            [PokemonCatalogCardArtwork].self,
            forKey: .cardArtwork
        )
        rulesVersion = try container.decode(Int.self, forKey: .rulesVersion)
        membershipRecognition = try container.decodeIfPresent(
            PokemonCatalogMembershipRecognition.self,
            forKey: .membershipRecognition
        )
        additionalVariants = try container.decodeIfPresent([PokemonCatalogAdditionalVariant].self, forKey: .additionalVariants)
    }

    public func withProviderFingerprint(
        _ providerFingerprint: String?
    ) -> PokemonCatalogSetDescriptor {
        withProviderFingerprint(
            providerFingerprint,
            artworkFallbackURLs: artworkFallbackURLs,
            cardArtwork: cardArtwork
        )
    }

    public func withProviderFingerprint(
        _ providerFingerprint: String?,
        artworkFallbackURLs: [String]?
    ) -> PokemonCatalogSetDescriptor {
        withProviderFingerprint(
            providerFingerprint,
            artworkFallbackURLs: artworkFallbackURLs,
            cardArtwork: cardArtwork
        )
    }

    public func withProviderFingerprint(
        _ providerFingerprint: String?,
        providerAcquisitionFingerprint: String? = nil,
        artworkFallbackURLs: [String]?,
        cardArtwork: [PokemonCatalogCardArtwork]?
    ) -> PokemonCatalogSetDescriptor {
        PokemonCatalogSetDescriptor(
            providerSetID: providerSetID,
            displayName: displayName,
            releaseDate: releaseDate,
            releaseOrder: releaseOrder,
            recognitionKind: recognitionKind,
            printedCode: printedCode,
            officialCount: officialCount,
            printedPrefix: printedPrefix,
            catalogLocalIDPrefix: catalogLocalIDPrefix,
            localIDPadWidth: localIDPadWidth,
            scanEnabled: scanEnabled,
            logoURL: logoURL,
            symbolURL: symbolURL,
            providerFingerprint: providerFingerprint,
            providerAcquisitionFingerprint: providerAcquisitionFingerprint ?? self.providerAcquisitionFingerprint,
            parentProviderSetID: parentProviderSetID,
            bundledArtworkSourceID: bundledArtworkSourceID,
            artworkFallbackURLs: artworkFallbackURLs,
            cardArtwork: cardArtwork,
            rulesVersion: rulesVersion,
            membershipRecognition: membershipRecognition,
            additionalVariants: additionalVariants
        )
    }

    public func catalogLocalID(number: Int) -> String? {
        guard recognitionKind == .promo || recognitionKind == .energy,
              let prefix = catalogLocalIDPrefix,
              let padWidth = localIDPadWidth else { return nil }
        return prefix + String(format: "%0\(padWidth)d", number)
    }
}

public enum PokemonCatalogBase64URL {
    public static func decode(_ string: String) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }

    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public enum PokemonCatalogJSON {
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder().encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder().decode(type, from: data)
    }
}

public enum PokemonCatalogSignatureError: Error, CustomStringConvertible, Sendable {
    case unknownKeyID(String)
    case invalidPayloadEncoding
    case invalidSignatureEncoding
    case signatureVerificationFailed
    case payloadDecodeFailed(String)
    case unsupportedSchemaVersion(Int)
    case wrongCatalogKind(String)
    case revisionNotMonotonic(received: Int, current: Int)
    case futureTimestamp(Date)

    public var description: String {
        switch self {
        case .unknownKeyID(let id): return "Unknown key ID: \(id)"
        case .invalidPayloadEncoding: return "Payload is not valid base64url"
        case .invalidSignatureEncoding: return "Signature is not valid base64url"
        case .signatureVerificationFailed: return "Signature verification failed"
        case .payloadDecodeFailed(let message): return "Payload decode failed: \(message)"
        case .unsupportedSchemaVersion(let version):
            return "Unsupported schema version: \(version)"
        case .wrongCatalogKind(let kind):
            return "Expected Pokémon catalog kind, received: \(kind)"
        case .revisionNotMonotonic(let received, let current):
            return "Revision \(received) is not greater than current \(current)"
        case .futureTimestamp(let date): return "Generated timestamp \(date) is in the future"
        }
    }
}

public enum PokemonCatalogSignatureVerifier {
    public struct PinnedKey: Sendable {
        public let id: String
        public let publicKey: Curve25519.Signing.PublicKey

        public init(id: String, publicKey: Curve25519.Signing.PublicKey) {
            self.id = id
            self.publicKey = publicKey
        }
    }

    public static func verify(
        envelope: PokemonCatalogReleaseEnvelope,
        currentRevision: Int? = nil,
        now: Date = Date(),
        maxFutureSkew: TimeInterval = 3600,
        keys: [PinnedKey],
        allowPreviousSchemaVersion: Bool = false
    ) throws -> PokemonCatalogRelease {
        guard let publicKey = keys.first(where: { $0.id == envelope.keyID })?.publicKey else {
            throw PokemonCatalogSignatureError.unknownKeyID(envelope.keyID)
        }
        guard let payloadData = PokemonCatalogBase64URL.decode(envelope.payload) else {
            throw PokemonCatalogSignatureError.invalidPayloadEncoding
        }
        guard let signatureData = PokemonCatalogBase64URL.decode(envelope.signature) else {
            throw PokemonCatalogSignatureError.invalidSignatureEncoding
        }
        guard publicKey.isValidSignature(signatureData, for: payloadData) else {
            throw PokemonCatalogSignatureError.signatureVerificationFailed
        }

        let release: PokemonCatalogRelease
        do {
            release = try PokemonCatalogJSON.decode(PokemonCatalogRelease.self, from: payloadData)
        } catch {
            throw PokemonCatalogSignatureError.payloadDecodeFailed(String(describing: error))
        }

        let supportsSchema = release.schemaVersion == PokemonCatalogRelease.currentSchemaVersion
            || (allowPreviousSchemaVersion
                && release.schemaVersion == PokemonCatalogRelease.currentSchemaVersion - 1)
        guard supportsSchema else {
            throw PokemonCatalogSignatureError.unsupportedSchemaVersion(release.schemaVersion)
        }
        if let catalogKind = release.catalogKind,
           catalogKind != PokemonCatalogRelease.currentCatalogKind {
            throw PokemonCatalogSignatureError.wrongCatalogKind(catalogKind)
        }
        if let currentRevision {
            guard release.revision > currentRevision else {
                throw PokemonCatalogSignatureError.revisionNotMonotonic(
                    received: release.revision,
                    current: currentRevision
                )
            }
        }
        guard release.generatedAt <= now.addingTimeInterval(maxFutureSkew) else {
            throw PokemonCatalogSignatureError.futureTimestamp(release.generatedAt)
        }

        try PokemonCatalogReleaseValidator.validate(release)
        return release
    }

    public static func sign(
        release: PokemonCatalogRelease,
        privateKey: Curve25519.Signing.PrivateKey,
        keyID: String
    ) throws -> PokemonCatalogReleaseEnvelope {
        let payloadData = try PokemonCatalogJSON.encode(release)
        let signature = try privateKey.signature(for: payloadData)
        return PokemonCatalogReleaseEnvelope(
            keyID: keyID,
            payload: PokemonCatalogBase64URL.encode(payloadData),
            signature: PokemonCatalogBase64URL.encode(signature)
        )
    }
}

public enum PokemonCatalogReleaseValidator {
    public struct ValidationConfiguration: Sendable {
        public let supportedRulesVersion: Int

        public init(
            supportedRulesVersion: Int = PokemonCatalogCoreContract.rulesVersion
        ) {
            self.supportedRulesVersion = supportedRulesVersion
        }
    }

    public enum ValidationError: Error, CustomStringConvertible, Sendable {
        case invalidRevision
        case emptyProviderSetID
        case duplicateProviderSetID(String)
        case duplicatePrintedCode(String)
        case duplicatePrintedPrefix(String)
        case crossNamespaceCollision(String)
        case unsupportedRulesVersion(Int)
        case invalidDescriptor(String)
        case OCRConfusableCodeCollision(first: String, second: String, denominator: Int)

        public var description: String {
            switch self {
            case .invalidRevision: return "Release revision must be positive"
            case .emptyProviderSetID: return "A set descriptor has an empty provider ID"
            case .duplicateProviderSetID(let id): return "Duplicate provider set ID: \(id)"
            case .duplicatePrintedCode(let code): return "Duplicate printed code: \(code)"
            case .duplicatePrintedPrefix(let prefix): return "Duplicate promo prefix: \(prefix)"
            case .crossNamespaceCollision(let value):
                return "Expansion/promo namespace collision: \(value)"
            case .unsupportedRulesVersion(let version):
                return "Unsupported catalog rules version: \(version)"
            case .invalidDescriptor(let reason): return "Invalid catalog descriptor: \(reason)"
            case let .OCRConfusableCodeCollision(first, second, denominator):
                return "OCR-confusable scan codes \(first) and \(second) share denominator \(denominator)"
            }
        }
    }

    public static func validate(
        _ release: PokemonCatalogRelease,
        configuration: ValidationConfiguration = .init()
    ) throws {
        guard release.revision > 0 else { throw ValidationError.invalidRevision }
        if let marketMappingsSHA256 = release.marketMappingsSHA256 {
            guard marketMappingsSHA256.utf8.count == 64,
                  marketMappingsSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw ValidationError.invalidDescriptor("invalid marketMappingsSHA256")
            }
        }
        var providers = Set<String>()
        var expansionCodes = Set<String>()
        var promoPrefixes = Set<String>()

        for descriptor in release.sets {
            let providerID = descriptor.providerSetID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !providerID.isEmpty else { throw ValidationError.emptyProviderSetID }
            let providerKey = providerID.lowercased()
            guard providers.insert(providerKey).inserted else {
                throw ValidationError.duplicateProviderSetID(providerID)
            }
            guard descriptor.rulesVersion <= configuration.supportedRulesVersion else {
                throw ValidationError.unsupportedRulesVersion(descriptor.rulesVersion)
            }
            guard descriptor.releaseOrder == nil || descriptor.releaseOrder! >= 0 else {
                throw ValidationError.invalidDescriptor("release order must be non-negative")
            }
            try validateMembershipRecognition(descriptor.membershipRecognition)
            try validateAdditionalVariants(descriptor.additionalVariants, setID: providerID)

            switch descriptor.recognitionKind {
            case .expansion:
                guard let code = descriptor.printedCode,
                      isValidExpansionCode(code) else {
                    throw ValidationError.invalidDescriptor(
                        "expansions require a three-character printed code"
                    )
                }
                guard let count = descriptor.officialCount, (1...10_000).contains(count) else {
                    throw ValidationError.invalidDescriptor(
                        "expansions require an official count between 1 and 10,000"
                    )
                }
                let normalized = code.uppercased()
                guard expansionCodes.insert(normalized).inserted else {
                    throw ValidationError.duplicatePrintedCode(code)
                }
            case .promo, .energy:
                if descriptor.recognitionKind == .energy, descriptor.rulesVersion < 2 {
                    throw ValidationError.invalidDescriptor("energy numbering requires rules version 2")
                }
                guard let prefix = descriptor.printedPrefix,
                      isValidPromoPrefix(prefix),
                      let width = descriptor.localIDPadWidth,
                      (1...6).contains(width),
                      descriptor.catalogLocalIDPrefix != nil else {
                    throw ValidationError.invalidDescriptor(
                        "promos require a prefix, catalog prefix, and pad width"
                    )
                }
                guard descriptor.officialCount == nil else {
                    throw ValidationError.invalidDescriptor(
                        "promo descriptors must not claim an expansion denominator"
                    )
                }
                if descriptor.recognitionKind == .energy {
                    guard width == 3, descriptor.catalogLocalIDPrefix == "", descriptor.printedCode == nil else {
                        throw ValidationError.invalidDescriptor("energy requires numeric three-digit IDs and a registered prefix")
                    }
                }
                let normalized = prefix.uppercased()
                guard promoPrefixes.insert(normalized).inserted else {
                    throw ValidationError.duplicatePrintedPrefix(prefix)
                }
            case .notScannable:
                guard !descriptor.scanEnabled else {
                    throw ValidationError.invalidDescriptor(
                        "not-scannable descriptors must have scanEnabled=false"
                    )
                }
            }
        }

        for code in expansionCodes where promoPrefixes.contains(code) {
            throw ValidationError.crossNamespaceCollision(code)
        }

        let scanableExpansions = release.sets.compactMap { descriptor -> (String, Int)? in
            guard descriptor.recognitionKind == .expansion,
                  descriptor.scanEnabled,
                  let code = descriptor.printedCode,
                  let count = descriptor.officialCount else { return nil }
            return (code.uppercased(), count)
        }
        for index in scanableExpansions.indices {
            for otherIndex in scanableExpansions.indices where otherIndex > index {
                let first = scanableExpansions[index]
                let second = scanableExpansions[otherIndex]
                guard first.1 == second.1,
                      areOCRConfusable(first.0, second.0) else { continue }
                throw ValidationError.OCRConfusableCodeCollision(
                    first: first.0,
                    second: second.0,
                    denominator: first.1
                )
            }
        }
    }

    public static func isValidExpansionCode(_ value: String) -> Bool {
        let characters = Array(value.uppercased())
        return characters.count == 3
            && characters.allSatisfy { $0.isLetter || $0.isNumber }
    }

    private static func validateAdditionalVariants(_ variants: [PokemonCatalogAdditionalVariant]?, setID: String) throws {
        guard let variants else { return }
        var ids = Set<String>()
        for variant in variants {
            let hosts = Set(variant.evidenceURLs.compactMap { raw -> String? in
                guard let url = URL(string: raw), url.scheme == "https", url.user == nil,
                      url.password == nil, !url.path.isEmpty else { return nil }
                return url.host?.lowercased()
            })
            let ordinary = ["normal", "holo", "reverse"].contains(variant.variantID)
                && variant.variantID == variant.providerType && (variant.providerStamps ?? []).isEmpty
            let membership = variant.addsMembership && variant.providerFoil == nil
                && ((variant.variantID == "jumbo" && ["normal", "holo", "lenticular"].contains(variant.providerType))
                    || (variant.variantID == "cosmos" && variant.providerType == "holo") || ordinary)
            let exclusion = !variant.addsMembership && variant.tcgplayerProductID == nil
                && (variant.replacesProviderProductIDs ?? []).isEmpty
                && variant.normalNeedsReview != true
                && ["normal", "holo", "reverse"].contains(variant.providerType)
                && variant.variantID == variant.exclusionVariantID
                && (variant.providerFoil == nil || variant.providerFoil!.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" })
                && variant.providerFoil != "" && variant.providerFoil == variant.providerFoil?.lowercased()
            guard variant.providerCardID.hasPrefix(setID + "-"),
                  variant.providerCardID.count > setID.count + 1,
                  ids.insert(variant.providerCardID + ":" + variant.variantID).inserted,
                  !PokemonCatalogTextNormalization.canonicalMembershipName(variant.canonicalName).isEmpty,
                  membership || exclusion,
                  variant.normalNeedsReview != true || (ordinary && variant.variantID == "holo" && variant.addsMembership),
                  variant.tcgplayerProductID == nil || variant.tcgplayerProductID! > 0,
                  (variant.providerStamps ?? []).allSatisfy({ !$0.isEmpty && $0 == $0.lowercased()
                    && $0.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) && $0 != "1st-edition" }),
                  Set(variant.providerStamps ?? []).count == (variant.providerStamps ?? []).count,
                  (variant.replacesProviderProductIDs ?? []).allSatisfy({ $0 > 0 && $0 != variant.tcgplayerProductID }),
                  Set(variant.replacesProviderProductIDs ?? []).count == (variant.replacesProviderProductIDs ?? []).count,
                  (variant.replacesProviderProductIDs ?? []).isEmpty || variant.tcgplayerProductID != nil,
                  (variant.excludedTCGplayerProductIDs ?? []).allSatisfy({ $0 > 0 }),
                  Set(variant.excludedTCGplayerProductIDs ?? []).count == (variant.excludedTCGplayerProductIDs ?? []).count,
                  hosts.count >= 2, variant.evidenceURLs.count == hosts.count else {
                throw ValidationError.invalidDescriptor("invalid reviewed physical-variant authorization in \(setID)")
            }
        }
    }

    public static func validateMarketMappings(_ mappings: [PokemonCatalogMarketMapping], validSetIDs: Set<String>) throws {
        guard !mappings.isEmpty,
              mappings == mappings.sorted(by: PokemonCatalogMarketMapping.canonicalSort) else {
            throw ValidationError.invalidDescriptor("market mappings must be non-empty and canonically ordered")
        }
        let normalizedSetIDs = Set(validSetIDs.map { $0.lowercased() })
        var keys = Set<String>()
        var targets = Set<String>()
        for mapping in mappings {
            let trimmedVariant = mapping.variantID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard PokemonCatalogMarketMappings.setID(
                forProviderCardID: mapping.providerCardID,
                validSetIDs: normalizedSetIDs
            ) != nil,
                  !trimmedVariant.isEmpty,
                  trimmedVariant == mapping.variantID,
                  mapping.printRun == nil || PokemonCatalogMarketMapping.allowedPrintRuns.contains(mapping.printRun!),
                  mapping.tcgplayerGroupID > 0,
                  mapping.tcgplayerProductID > 0,
                  mapping.hasCompatibleFinishAndEdition,
                  keys.insert(mapping.mappingKey).inserted,
                  targets.insert("\(mapping.tcgplayerGroupID):\(mapping.tcgplayerProductID):\(mapping.lane)").inserted else {
                throw ValidationError.invalidDescriptor("invalid reviewed market mapping: \(mapping.providerCardID)")
            }
        }
    }

    private static func isValidPromoPrefix(_ value: String) -> Bool {
        let characters = Array(value.uppercased())
        return (2...6).contains(characters.count)
            && characters.allSatisfy { $0.isLetter || $0.isNumber }
    }

    private static func validateMembershipRecognition(
        _ recognition: PokemonCatalogMembershipRecognition?
    ) throws {
        guard let recognition else { return }
        guard !recognition.members.isEmpty else {
            throw ValidationError.invalidDescriptor(
                "membership recognition requires at least one member"
            )
        }

        var providerCardIDs = Set<String>()
        var physicalIdentities = Set<String>()
        for member in recognition.members {
            let providerCardID = member.providerCardID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !providerCardID.isEmpty else {
                throw ValidationError.invalidDescriptor(
                    "membership rows require a provider card ID"
                )
            }
            guard providerCardIDs.insert(providerCardID.lowercased()).inserted else {
                throw ValidationError.invalidDescriptor(
                    "membership rows must have unique provider card IDs"
                )
            }

            let canonicalName = PokemonCatalogTextNormalization.canonicalMembershipName(
                member.canonicalName
            )
            guard !canonicalName.isEmpty else {
                throw ValidationError.invalidDescriptor(
                    "membership rows require a canonical name"
                )
            }
            guard isPrintedLocalID(member.printedLocalID) else {
                throw ValidationError.invalidDescriptor(
                    "membership rows require a printed local ID containing digits"
                )
            }
            guard (1...10_000).contains(member.printedDenominator) else {
                throw ValidationError.invalidDescriptor(
                    "membership rows require a printed denominator between 1 and 10,000"
                )
            }

            let physicalIdentity = "\(canonicalName)|\(canonicalLocalID(member.printedLocalID))/\(member.printedDenominator)"
            guard physicalIdentities.insert(physicalIdentity).inserted else {
                throw ValidationError.invalidDescriptor(
                    "membership rows must have unique canonical name and printed identity pairs"
                )
            }
        }
    }

    private static func isPrintedLocalID(_ value: String) -> Bool {
        let characters = Array(value.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !characters.isEmpty else { return false }
        var index = 0
        while index < characters.count, characters[index].isLetter {
            index += 1
        }
        let digitStart = index
        while index < characters.count, characters[index].isNumber {
            index += 1
        }
        guard index > digitStart else { return false }
        return characters[index...].allSatisfy(\.isLetter)
    }

    private static func canonicalLocalID(_ value: String) -> String {
        let compact = value.uppercased().filter { !$0.isWhitespace }
        let prefix = compact.prefix { $0.isLetter }
        let suffix = compact.dropFirst(prefix.count)
        guard let number = Int(suffix) else { return compact }
        return "\(prefix)\(number)"
    }

    private static func areOCRConfusable(_ first: String, _ second: String) -> Bool {
        let firstCharacters = Array(first)
        let secondCharacters = Array(second)
        guard firstCharacters.count == secondCharacters.count else { return false }
        var differingPairs: [(Character, Character)] = []
        for (lhs, rhs) in zip(firstCharacters, secondCharacters) where lhs != rhs {
            differingPairs.append((lhs, rhs))
        }
        guard differingPairs.count == 1 else { return false }
        let pair = differingPairs[0]
        let confusable: Set<Set<Character>> = [
            ["0", "O"], ["1", "I"], ["1", "L"], ["2", "Z"],
            ["5", "S"], ["6", "G"], ["8", "B"]
        ]
        return confusable.contains { $0.contains(pair.0) && $0.contains(pair.1) }
    }
}
