import CryptoKit
import Foundation

/// Production key and origin checks shared by the v2 bootstrap and the
/// bundled seed. The v1 delivery coordinator was removed in D2.
enum YuGiOhCatalogBootstrap {
    enum ConfigurationError: Error { case keys, origin }

    static func productionKeys(_ text: String?) throws -> [String: Curve25519.Signing.PublicKey] {
        guard let text, !text.isEmpty else { throw ConfigurationError.keys }
        var result: [String: Curve25519.Signing.PublicKey] = [:]
        let publicTestVector = Data([0xd7,0x5a,0x98,0x01,0x82,0xb1,0x0a,0xb7,0xd5,0x4b,0xfe,0xd3,0xc9,0x64,0x07,0x3a,
                                    0x0e,0xe1,0x72,0xf3,0xda,0xa6,0x23,0x25,0xaf,0x02,0x1a,0x68,0xf7,0x07,0x51,0x1a])
        for entry in text.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = entry.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw ConfigurationError.keys }
            let id = String(parts[0])
            guard id.range(of: "^yugioh-production-[a-z0-9][a-z0-9-]{0,40}$", options: .regularExpression) != nil,
                  result[id] == nil, let bytes = Data(base64Encoded: String(parts[1])), bytes.count == 32,
                  bytes != publicTestVector else { throw ConfigurationError.keys }
            result[id] = try .init(rawRepresentation: bytes)
        }
        guard Set(result.values.map(\.rawRepresentation)).count == result.count else { throw ConfigurationError.keys }
        return result
    }
    /// The canonical catalog site root.
    static func productionOrigin(_ text: String?) throws -> URL {
        guard let text, let base = URL(string: text), base.scheme == "https",
              ["scanstash-catalog-prod.web.app", "catalog.scan-stash.com"].contains(base.host ?? ""),
              base.port == nil, base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              base.path.isEmpty || base.path == "/" else { throw ConfigurationError.origin }
        return URL(string: "https://\(base.host!)/")!
    }
}
