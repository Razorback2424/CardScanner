import CryptoKit
import Foundation
import PokemonCatalogCore

/// Pokémon delivery through the shared v2 channel (completion plan C3).
///
/// - Shadow validation keeps the signed v1 pointer as authority. Hosted v2
///   revisions are downloaded, reassembled and checked, never installed.
/// - Remote authority replaces the v1 pointer. Launch starts from the last
///   acknowledged revision or the signed bundled seed, and each hosted
///   revision installs through the same checklist staging as v1.
///
/// A revision's inner release revision must increase, so every consumer of
/// `PokemonCatalogCoordinator.revision` keeps its v1 meaning. A revision that
/// changes checklist files or finish certifications is installed for the next
/// launch, when `PokemonCatalogAssets` switches to its files.
struct PokemonCatalogV2Delivery: Sendable {
    let mode: CatalogChannelRolloutMode
    let rootURL: URL
    let endpoint: URL?
    let keys: [String: Curve25519.Signing.PublicKey]
    let requireProductionKey: Bool
    let bundledManifest: VerifiedCatalogManifest
    /// Inflates and reassembles the bundled seed. Called only when no
    /// installed revision matches, so a normal launch never decodes shards.
    let loadBundled: @Sendable () throws -> PokemonCatalogV2.Contents
    var loadBundledMarketMappings: (@Sendable () throws -> [String: PokemonCatalogV2.MarketMapping])?
    /// Where revisions' checklist files are written.
    var assetsBase: URL = PokemonCatalogAssets.defaultBase
    /// The checklist files this launch reads.
    var activeAssets: @Sendable () -> PokemonCatalogAssets.Directory? = { PokemonCatalogAssets.current }
    var cooldown: TimeInterval = 15 * 60
    var shardStore: CatalogShardStore?

    var channelRoot: URL {
        rootURL.appendingPathComponent(mode == .shadowValidation ? "shadow" : "authority", isDirectory: true)
    }

    /// The release already staged for the installed revision.
    struct Installed: Codable, Equatable, Sendable {
        let manifestEnvelopeSHA256: String
        let release: PokemonCatalogRelease
        /// The checklist files the release was installed with.
        let checklistFingerprint: String
    }

    var installedURL: URL { channelRoot.appendingPathComponent("installed-release.json") }

    func loadInstalled() -> Installed? {
        guard let data = try? Data(contentsOf: installedURL) else { return nil }
        return try? PokemonCatalogJSON.decode(Installed.self, from: data)
    }

    func saveInstalled(_ installed: Installed) throws {
        try FileManager.default.createDirectory(at: channelRoot, withIntermediateDirectories: true)
        try PokemonCatalogJSON.encode(installed).write(to: installedURL, options: [.atomic, .completeFileProtection])
    }
}

enum PokemonCatalogV2TransitionError: Error, Equatable, CustomStringConvertible {
    case revisionNotNewer(received: Int, current: Int)
    case rejected(String)

    var description: String {
        switch self {
        case let .revisionNotNewer(received, current):
            return "Pokémon v2 release revision \(received) is not newer than \(current)"
        case let .rejected(message):
            return "Pokémon v2 refresh rejected: \(message)"
        }
    }
}
