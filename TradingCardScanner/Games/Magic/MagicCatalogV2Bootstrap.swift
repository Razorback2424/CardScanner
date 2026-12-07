import CryptoKit
import Foundation
import OSLog

/// Builds the local Magic v2 catalog for the existing rollout modes (Stage 4,
/// PR 4.5, D8).
///
/// Off unless `MAGIC_CATALOG_V2_ENABLED` is set. With it on,
/// `remote-validation-only` becomes local shadow: the local catalog follows
/// hosted revisions and is compared with live Scryfall, which stays
/// authoritative. `remote-authority` becomes local authority for Browse
/// (PR 4.7) and scan (PR 4.8), and no revision installs until the collection
/// binds.
enum MagicCatalogV2Bootstrap {
    static let enabledKey = "MAGIC_CATALOG_V2_ENABLED"
    /// The signed, approved envelope of a published revision (PR 4.4).
    static let signedSeedDirectory = "MagicCatalogV2Seed"
    /// An unsigned local candidate. It can never anchor a hosted update, so a
    /// catalog loaded from it never asks the network for one. Release builds
    /// exclude this folder.
    static let testSeedDirectory = "MagicCatalogV2TestSeed"

    struct Seed {
        let catalog: MagicCatalogV2
        let isSigned: Bool
    }

    static func isEnabled(bundle: Bundle = .main) -> Bool {
        if let flag = bundle.object(forInfoDictionaryKey: enabledKey) as? Bool { return flag }
        guard let text = bundle.object(forInfoDictionaryKey: enabledKey) as? String else { return false }
        return ["1", "true", "yes"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func keys(_ pinned: [MagicCatalogSignatureVerifier.PinnedKey]) -> [String: Curve25519.Signing.PublicKey] {
        Dictionary(pinned.map { ($0.id, $0.publicKey) }, uniquingKeysWith: { first, _ in first })
    }

    /// Prefers a signed seed. Only debug and local-signing builds fall back
    /// to the unsigned test seed: a Release build can never load one, even if
    /// the folder were bundled by mistake.
    static func loadSeed(bundle: Bundle = .main, keys: [String: Curve25519.Signing.PublicKey]) throws -> Seed? {
        if let signed = bundle.url(forResource: signedSeedDirectory, withExtension: nil) {
            return Seed(catalog: try MagicCatalogV2Seed.load(directory: signed, keys: keys), isSigned: true)
        }
        #if DEBUG || LOCAL_ONLY_SIGNING
        if let unsigned = bundle.url(forResource: testSeedDirectory, withExtension: nil) {
            return Seed(
                catalog: try MagicCatalogV2Seed.load(directory: unsigned, keys: [:], allowUnsignedTestSeed: true),
                isSigned: false
            )
        }
        #endif
        return nil
    }

    static let stagingBaseURL = URL(string: "https://catalog-staging.scan-stash.com")!

    /// The site the v2 pointer is read from. Local-signing builds may point at
    /// staging, as Yu-Gi-Oh! does; every other value means production.
    static func originBase(_ raw: String?, allowsStaging: Bool) -> URL {
        if allowsStaging, let raw,
           [stagingBaseURL.absoluteString, stagingBaseURL.absoluteString + "/"].contains(raw) {
            return stagingBaseURL
        }
        if let raw, let url = URL(string: raw), MagicCatalogUpdateClient.isAllowedOrigin(url) {
            return url
        }
        return MagicCatalogUpdateClient.productionBaseURL
    }

    static func originBase(bundle: Bundle) -> URL {
        #if LOCAL_ONLY_SIGNING
        let allowsStaging = true
        #else
        let allowsStaging = false
        #endif
        return originBase(bundle.object(forInfoDictionaryKey: "MAGIC_CATALOG_BASE_URL") as? String,
                          allowsStaging: allowsStaging)
    }

    static func pointerURL(base: URL) -> URL {
        base.appendingPathComponent("magic/v2/current.json", isDirectory: false)
    }

    static func localCatalog(
        rolloutMode: MagicCatalogRolloutMode,
        bundle: Bundle = .main,
        pinnedKeys: [MagicCatalogSignatureVerifier.PinnedKey] = MagicCatalogSignatureVerifier.pinnedKeys,
        applicationSupportURL: URL? = nil
    ) -> MagicCatalogV2Coordinator? {
        let mode: MagicCatalogV2Coordinator.Mode
        switch rolloutMode {
        case .remoteValidationOnly: mode = .localShadow
        case .remoteAuthority: mode = .localAuthority
        case .legacyLive: return nil
        }
        guard isEnabled(bundle: bundle) else { return nil }
        let keys = keys(pinnedKeys)
        let seed: Seed
        do {
            guard let loaded = try loadSeed(bundle: bundle, keys: keys) else {
                logger.error("Magic v2 is enabled but no seed is bundled")
                return nil
            }
            seed = loaded
        } catch {
            logger.error("Magic v2 seed rejected: \(String(describing: error), privacy: .public)")
            return nil
        }
        return MagicCatalogV2Coordinator(
            rootURL: applicationSupportURL?.appendingPathComponent("MagicCatalogV2", isDirectory: true)
                ?? CatalogShardStore.defaultRoot(game: "magic"),
            endpoint: seed.isSigned ? pointerURL(base: originBase(bundle: bundle)) : nil,
            keys: keys,
            mode: mode,
            bundled: seed.catalog
        )
    }

    /// The Magic coordinator the app runs. The local catalog is built on first
    /// use, so a flagged launch does not inflate the seed before Portfolio.
    static func configuredCoordinator(bundle: Bundle = .main) -> MagicCatalogCoordinator {
        #if DEBUG
        let mode = MagicCatalogRolloutMode.configured
        guard isEnabled(bundle: bundle), mode != .legacyLive else {
            return MagicCatalogCoordinator(rolloutMode: mode)
        }
        #else
        let mode = MagicCatalogRolloutMode.remoteAuthority
        #endif
        return MagicCatalogCoordinator(rolloutMode: mode, localCatalog: {
            localCatalog(rolloutMode: mode, bundle: bundle)
        })
    }

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner",
                                       category: "CatalogBootstrap")
}
