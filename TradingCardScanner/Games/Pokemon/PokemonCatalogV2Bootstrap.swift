import CryptoKit
import Foundation
import OSLog

/// Chooses Pokémon v2 delivery from build configuration (completion plan C3).
///
/// Off unless `POKEMON_CATALOG_V2_ROLLOUT_MODE` names `shadowValidation` or
/// `remoteAuthority`. Either mode needs the dedicated v2 production pin in
/// `POKEMON_CATALOG_V2_PINNED_KEYS`: `pokemon-production-v2-…` IDs only, never
/// the v1 production key. Authority also needs a signed bundled seed, which
/// carries the migration baseline. A misconfigured build keeps the v1 pointer.
enum PokemonCatalogV2Bootstrap {
    enum ConfigurationError: Error, Equatable {
        case missingKeys, invalidKeys, reusedKey, invalidOrigin, unsignedSeed
    }

    static let keyPrefix = "pokemon-production-v2-"
    static let productionHost = "catalog.scan-stash.com"

    static func mode(_ raw: String?) -> CatalogChannelRolloutMode {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.contains("$("),
              let mode = CatalogChannelRolloutMode(rawValue: raw) else { return .disabled }
        return mode
    }

    static func keys(_ raw: String?, forbidden: Set<Data>) throws -> [String: Curve25519.Signing.PublicKey] {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty, !raw.contains("$(") else {
            throw ConfigurationError.missingKeys
        }
        var keys: [String: Curve25519.Signing.PublicKey] = [:]
        for entry in raw.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = entry.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw ConfigurationError.invalidKeys }
            let id = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard id.hasPrefix(keyPrefix), id.count > keyPrefix.count, keys[id] == nil,
                  let bytes = Base64URL.decode(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)),
                  bytes.count == 32 else { throw ConfigurationError.invalidKeys }
            guard !forbidden.contains(bytes) else { throw ConfigurationError.reusedKey }
            keys[id] = try Curve25519.Signing.PublicKey(rawRepresentation: bytes)
        }
        return keys
    }

    /// The v2 pointer, on the production catalog host only.
    static func endpoint(_ raw: String?) throws -> URL {
        guard let raw, let url = URL(string: raw), url.scheme == "https", url.host == productionHost,
              url.port == nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { throw ConfigurationError.invalidOrigin }
        return URL(string: "https://\(productionHost)/pokemon/v2/current.json")!
    }

    static func delivery(
        bundle: Bundle = .main,
        rootURL: URL? = nil,
        v1Keys: [PokemonCatalogSignatureVerifier.PinnedKey] = PokemonCatalogSignatureVerifier.pinnedKeys
    ) throws -> PokemonCatalogV2Delivery? {
        let mode = mode(bundle.object(forInfoDictionaryKey: "POKEMON_CATALOG_V2_ROLLOUT_MODE") as? String)
        guard mode != .disabled else { return nil }
        let keys = try keys(bundle.object(forInfoDictionaryKey: "POKEMON_CATALOG_V2_PINNED_KEYS") as? String,
                            forbidden: Set(v1Keys.map(\.publicKey.rawRepresentation)))
        let endpoint = try endpoint(bundle.object(forInfoDictionaryKey: "POKEMON_CATALOG_BASE_URL") as? String)
        let manifest = try PokemonCatalogV2.bundledManifest(bundle: bundle, keys: keys).manifest
        if mode == .remoteAuthority, manifest.envelope == nil { throw ConfigurationError.unsignedSeed }
        return PokemonCatalogV2Delivery(
            mode: mode, rootURL: rootURL ?? CatalogShardStore.defaultRoot(game: PokemonCatalogV2.game),
            endpoint: endpoint, keys: keys, requireProductionKey: true, bundledManifest: manifest,
            loadBundled: { try PokemonCatalogV2.bundledContents(bundle: bundle, keys: keys) },
            loadBundledMarketMappings: { try PokemonCatalogV2.bundledMarketMappings(bundle: bundle, keys: keys) })
    }

    /// The configured delivery, or nil (v1) with the reason logged.
    static func configured(bundle: Bundle = .main) -> PokemonCatalogV2Delivery? {
        do {
            return try delivery(bundle: bundle)
        } catch {
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
                .error("Pokémon v2 is configured but unavailable: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
