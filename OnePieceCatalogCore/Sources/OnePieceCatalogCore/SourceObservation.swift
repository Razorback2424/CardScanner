#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

public struct OnePieceSourceAlias: Codable, Hashable, Sendable {
    public let provider: String
    public let sourceID: String
    public init(provider: String, sourceID: String) { self.provider = provider; self.sourceID = sourceID }
}

public struct OnePiecePerceptualHash: Codable, Hashable, Sendable {
    public let algorithm: String
    public let version: Int
    public let value: String
    public init(algorithm: String, version: Int, value: String) {
        self.algorithm = algorithm; self.version = version; self.value = value
    }
}

public enum OnePieceObservationKind: String, Codable, Hashable, Sendable { case catalog, market }

public struct OnePieceSourceObservation: Codable, Hashable, Sendable {
    public static let browseDiscoveryRole = "manufacturer-browse-discovery"
    public let id: String
    public let kind: OnePieceObservationKind
    public let alias: OnePieceSourceAlias
    public let sourceURL: URL
    public let observedAt: String
    public let language: String
    public let payloadSHA256: String
    public let imageSHA256: String?
    public let perceptualHash: OnePiecePerceptualHash?
    public let productEvidence: [String]
    public let printedEvidence: [String: String]

    public var isBrowseDiscovery: Bool { printedEvidence["sourceRole"] == Self.browseDiscoveryRole }

    public init(id: String, kind: OnePieceObservationKind = .catalog, alias: OnePieceSourceAlias, sourceURL: URL, observedAt: String,
                language: String, payloadSHA256: String, imageSHA256: String? = nil,
                perceptualHash: OnePiecePerceptualHash? = nil, productEvidence: [String] = [],
                printedEvidence: [String: String] = [:]) {
        self.id = id; self.kind = kind; self.alias = alias; self.sourceURL = sourceURL; self.observedAt = observedAt
        self.language = language; self.payloadSHA256 = payloadSHA256; self.imageSHA256 = imageSHA256
        self.perceptualHash = perceptualHash; self.productEvidence = productEvidence
        self.printedEvidence = printedEvidence
    }

    public static func sha256(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

/// Shares one `URL` value among observations decoded from the same source URL
/// text. Scoped to one decode: the table is placed in that decoder's
/// `userInfo` and released with it, so nothing outlives the release it built.
public final class OnePieceSourceURLTable: @unchecked Sendable {
    public static let userInfoKey = CodingUserInfoKey(rawValue: "OnePieceSourceURLTable")!
    // Swift String equality normalizes canonically equivalent Unicode. URL
    // decoding can preserve those distinct UTF-8 spellings as different escaped
    // bytes, so only identical source text bytes may share a cached value.
    private var urls: [Data: URL] = [:]
    public init() {}
    var count: Int { urls.count }
    fileprivate func url(for text: String, decode: () throws -> URL) rethrows -> URL {
        let key = Data(text.utf8)
        if let url = urls[key] { return url }
        let url = try decode()
        urls[key] = url
        return url
    }
}

extension OnePieceSourceObservation {
    /// Matches the synthesized decoding key for key. `sourceURL` is decoded by
    /// the standard `URL` decoding the first time its text appears; later
    /// occurrences of the identical text reuse that value. Encoding stays
    /// synthesized, so canonical bytes are unchanged.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(OnePieceObservationKind.self, forKey: .kind)
        alias = try container.decode(OnePieceSourceAlias.self, forKey: .alias)
        if let table = decoder.userInfo[OnePieceSourceURLTable.userInfoKey] as? OnePieceSourceURLTable {
            let text = try container.decode(String.self, forKey: .sourceURL)
            sourceURL = try table.url(for: text) { try container.decode(URL.self, forKey: .sourceURL) }
        } else {
            sourceURL = try container.decode(URL.self, forKey: .sourceURL)
        }
        observedAt = try container.decode(String.self, forKey: .observedAt)
        language = try container.decode(String.self, forKey: .language)
        payloadSHA256 = try container.decode(String.self, forKey: .payloadSHA256)
        imageSHA256 = try container.decodeIfPresent(String.self, forKey: .imageSHA256)
        perceptualHash = try container.decodeIfPresent(OnePiecePerceptualHash.self, forKey: .perceptualHash)
        productEvidence = try container.decode([String].self, forKey: .productEvidence)
        printedEvidence = try container.decode([String: String].self, forKey: .printedEvidence)
    }
}

public struct OnePieceSourceInventory: Codable, Hashable, Sendable {
    public let provider: String
    public let snapshotID: String
    public let paginationComplete: Bool
    public let observationIDs: [String]
    public init(provider: String, snapshotID: String, paginationComplete: Bool, observationIDs: [String]) {
        self.provider = provider; self.snapshotID = snapshotID
        self.paginationComplete = paginationComplete; self.observationIDs = observationIDs
    }
}
