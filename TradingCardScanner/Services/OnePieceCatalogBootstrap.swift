import CryptoKit
import Foundation
import OnePieceCatalogCore
import OSLog

struct OnePieceCatalogBootstrapConfiguration: Sendable {
    enum ConfigurationError: Error { case missingKeys, invalidKeys, reusedKey, invalidOrigin, missingSeed }
    let mode: OnePieceCatalogRolloutMode
    let keys: [String: Curve25519.Signing.PublicKey]
    let endpoint: URL?
    let collectionWrites: Bool

    init(mode: OnePieceCatalogRolloutMode, pinnedKeys: String?, baseURL: String?,
         forbiddenPublicKeys: Set<Data> = [], collectionWrites: Bool = false) throws {
        self.mode = mode
        self.collectionWrites = mode == .remoteAuthority && collectionWrites
        guard mode != .disabled else { keys = [:]; endpoint = nil; return }
        guard let pinnedKeys, !pinnedKeys.isEmpty else { throw ConfigurationError.missingKeys }
        var keys: [String: Curve25519.Signing.PublicKey] = [:]
        for entry in pinnedKeys.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = entry.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw ConfigurationError.invalidKeys }
            let id = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard id.hasPrefix("one-piece-"), id.count > "one-piece-".count, keys[id] == nil,
                  let bytes = Self.keyBytes(String(parts[1])), bytes.count == 32 else { throw ConfigurationError.invalidKeys }
            guard !forbiddenPublicKeys.contains(bytes) else { throw ConfigurationError.reusedKey }
            keys[id] = try Curve25519.Signing.PublicKey(rawRepresentation: bytes)
        }
        guard let baseURL, let url = URL(string: baseURL),
              url.scheme == "https", ["scanstash-catalog-prod.web.app", "catalog.scan-stash.com"].contains(url.host ?? ""), url.port == nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { throw ConfigurationError.invalidOrigin }
        self.keys = keys
        endpoint = url.appendingPathComponent("one-piece/v1/current.json")
    }

    static func configured(bundle: Bundle) throws -> Self {
        let mode = OnePieceCatalogRolloutMode.from(rawValue: bundle.object(forInfoDictionaryKey: "ONE_PIECE_CATALOG_ROLLOUT_MODE") as? String)
        let legacyKeys = ["POKEMON_CATALOG_PINNED_KEYS", "MAGIC_CATALOG_PINNED_KEYS"].compactMap {
            bundle.object(forInfoDictionaryKey: $0) as? String
        }.flatMap { $0.split(separator: ",") }.compactMap { entry -> Data? in
            guard let encoded = entry.split(separator: ":").last else { return nil }
            return keyBytes(String(encoded))
        }
        return try .init(mode: mode, pinnedKeys: bundle.object(forInfoDictionaryKey: "ONE_PIECE_CATALOG_PINNED_KEYS") as? String,
            baseURL: bundle.object(forInfoDictionaryKey: "ONE_PIECE_CATALOG_BASE_URL") as? String,
            forbiddenPublicKeys: Set(legacyKeys),
            collectionWrites: (bundle.object(forInfoDictionaryKey: "ONE_PIECE_COLLECTION_WRITES") as? String)?.lowercased() == "yes")
    }

    private static func keyBytes(_ value: String) -> Data? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4))
    }
}

enum OnePieceCatalogBootstrap {
    /// Review launches are available only in a debug binary with no CloudKit
    /// entitlement. They use a separate persistent store and never fetch updates.
    static var isLocalReviewLaunch: Bool {
#if DEBUG && LOCAL_ONLY_SIGNING
        localReviewLaunchArguments(arguments: ProcessInfo.processInfo.arguments,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            publicKey: Bundle.main.object(forInfoDictionaryKey: "ONE_PIECE_LOCAL_REVIEW_PUBLIC_KEY") as? String,
            reviewEnabled: Bundle.main.object(forInfoDictionaryKey: "ONE_PIECE_LOCAL_REVIEW_ENABLED") as? Bool == true)
            .contains("-one_piece_local_review")
#else
        false
#endif
    }

#if DEBUG && LOCAL_ONLY_SIGNING
    /// Deterministic UI acceptance uses the verified bundled corpus, real
    /// scanner callbacks and its own persistent collection/recovery stores.
    static func isAcceptanceLaunch(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard let index = arguments.firstIndex(of: "-ui_debug_route"),
              arguments.indices.contains(index + 1) else { return false }
        return arguments[index + 1] == "OnePieceAcceptance"
    }

    static func acceptanceNumber(arguments: [String] = ProcessInfo.processInfo.arguments) -> String {
        let index = arguments.firstIndex(of: "-ui_debug_state")
        let state = index.flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        switch state {
        case "starter": return "ST01-003"
        case "booster": return "OP01-120"
        case "unmapped": return "P-001"
        case "unknown": return "OP01-999"
        default: return "ST11-003"
        }
    }

    static func developerStorageDirectory(arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
        if let index = arguments.firstIndex(of: "-ui_debug_route"), arguments.indices.contains(index + 1),
           arguments[index + 1] == "SealedAcceptance" { return "SealedBrowseAcceptance" }
        if isAcceptanceLaunch(arguments: arguments) { return "OnePieceAcceptance" }
        let review = localReviewLaunchArguments(arguments: arguments, bundleIdentifier: Bundle.main.bundleIdentifier,
            publicKey: Bundle.main.object(forInfoDictionaryKey: "ONE_PIECE_LOCAL_REVIEW_PUBLIC_KEY") as? String,
            reviewEnabled: Bundle.main.object(forInfoDictionaryKey: "ONE_PIECE_LOCAL_REVIEW_ENABLED") as? Bool == true)
        return review.contains("-one_piece_local_review") ? "OnePieceLocalReview" : nil
    }

#endif

#if LOCAL_ONLY_SIGNING
    /// Available in both Debug and ReleaseLocal so profiling installs retain
    /// the same games as ordinary local installs.
    /// The owner's installed app can use a signed local catalog with its normal
    /// collection. This does not select the isolated review storage paths.
    static func ownerRuntime(bundle: Bundle = .main, seedURL: URL? = nil, preferences: UserDefaults = .standard,
                             now: Date = .now) throws -> CardGameRuntime? {
        guard bundle.bundleIdentifier == "com.seankeller.CardScanner" else { return nil }
        // Ordinary Xcode installs must work on their first launch, without a
        // previous custom install, Documents copy, or saved bootstrap preference.
        if seedURL == nil,
           let bundledSeed = bundle.url(forResource: "one-piece-owner-catalog", withExtension: "json", subdirectory: "OnePieceOwnerCatalog"),
           let pinsURL = bundle.url(forResource: "public-keys", withExtension: "json", subdirectory: "OnePieceOwnerCatalog") {
            let pins = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: pinsURL))
            guard let pin = pins["one-piece-local-review"] else {
                throw OnePieceCatalogBootstrapConfiguration.ConfigurationError.missingKeys
            }
            return try localReviewRuntime(arguments: ["-one_piece_local_review", "-one_piece_review_seed", bundledSeed.path,
                                                      "-one_piece_review_public_key", pin], bundle: bundle, now: now,
                includeRecordedArtwork: true, pinnedReviewKeys: pins)
        }
        let configured = bundle.object(forInfoDictionaryKey: "ONE_PIECE_OWNER_CATALOG_ENABLED") as? Bool == true
        guard configured || preferences.bool(forKey: "onePieceOwnerCatalogEnabled") else { return nil }
        let publicKey = configured
            ? bundle.object(forInfoDictionaryKey: "ONE_PIECE_OWNER_CATALOG_PUBLIC_KEY") as? String
            : preferences.string(forKey: "onePieceOwnerCatalogPublicKey")
        guard let publicKey,
              !publicKey.isEmpty else { throw OnePieceCatalogBootstrapConfiguration.ConfigurationError.missingKeys }
        let url = seedURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("one-piece-owner-catalog.json")
        let runtime = try localReviewRuntime(arguments: ["-one_piece_local_review", "-one_piece_review_seed", url.path,
                                                  "-one_piece_review_public_key", publicKey], bundle: bundle, now: now,
                                             includeRecordedArtwork: true)
        // Retain only the successfully verified public authority so the owner's
        // subsequent ordinary app builds keep One Piece without custom flags.
        preferences.set(publicKey, forKey: "onePieceOwnerCatalogPublicKey")
        preferences.set(true, forKey: "onePieceOwnerCatalogEnabled")
        return runtime
    }

    /// A signed debug review configuration can reopen from the Home Screen.
    /// Reusing the ordinary app identity requires an explicit review opt-in.
    static func localReviewLaunchArguments(arguments: [String], bundleIdentifier: String?, publicKey: String?,
                                          reviewEnabled: Bool = false) -> [String] {
        guard !arguments.contains("-one_piece_local_review"),
              bundleIdentifier == "com.seankeller.CardScanner.OnePieceReview"
                || (bundleIdentifier == "com.seankeller.CardScanner" && reviewEnabled),
              let publicKey, !publicKey.isEmpty else { return arguments }
        return arguments + ["-one_piece_local_review", "-one_piece_review_seed", "Documents/one-piece-local-review.json",
                            "-one_piece_review_public_key", publicKey]
    }

    static func localReviewRuntime(arguments: [String] = ProcessInfo.processInfo.arguments,
                                   bundle: Bundle = .main,
                                   now: Date = .now,
                                   includeRecordedArtwork: Bool = false,
                                   pinnedReviewKeys: [String: String]? = nil) throws -> CardGameRuntime? {
        let arguments = localReviewLaunchArguments(arguments: arguments, bundleIdentifier: bundle.bundleIdentifier,
            publicKey: bundle.object(forInfoDictionaryKey: "ONE_PIECE_LOCAL_REVIEW_PUBLIC_KEY") as? String,
            reviewEnabled: bundle.object(forInfoDictionaryKey: "ONE_PIECE_LOCAL_REVIEW_ENABLED") as? Bool == true)
        guard arguments.contains("-one_piece_local_review") else { return nil }
        func value(_ flag: String) throws -> String {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
                throw OnePieceCatalogBootstrapConfiguration.ConfigurationError.missingSeed
            }
            return arguments[index + 1]
        }
        let seedPath = try value("-one_piece_review_seed")
        let seedURL: URL
        if seedPath == "Documents/one-piece-local-review.json" {
            seedURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("one-piece-local-review.json")
        } else { seedURL = URL(fileURLWithPath: seedPath) }
        let encodedPins: String
        if let pinnedReviewKeys {
            encodedPins = pinnedReviewKeys.sorted(by: { $0.key < $1.key })
                .map { "\($0.key):\($0.value)" }.joined(separator: ",")
        } else {
            encodedPins = "one-piece-local-review:\(try value("-one_piece_review_public_key"))"
        }
        let configuration = try OnePieceCatalogBootstrapConfiguration(mode: .remoteAuthority,
            pinnedKeys: encodedPins,
            baseURL: "https://catalog.scan-stash.com")
        let handle = try FileHandle(forReadingFrom: seedURL)
        defer { try? handle.close() }
        let seed = try handle.read(upToCount: OnePieceCatalogSignature.maximumEnvelopeBytes + 1) ?? Data()
        guard seed.count <= OnePieceCatalogSignature.maximumEnvelopeBytes else { throw OnePieceCatalogSignatureError.oversizedPayload }
        let envelope = try JSONDecoder().decode(OnePieceCatalogReleaseEnvelope.self, from: seed)
        let verified = try OnePieceCatalogSignature.verify(envelope, trustedKeys: configuration.keys, now: now)
        return OnePieceGameRuntime(registry: .init(verifiedRelease: verified, includeRecordedArtwork: includeRecordedArtwork),
            capabilities: [.scan, .browse, .collectionWrite, .pricing, .sealed]).runtime
    }
#endif

    /// - Parameter preloadsPersistedRelease: start verifying the stored
    ///   release slots now, in the background. Binding to storage waits on
    ///   that same load (`loadPersistedOrBundled` runs once), so launch
    ///   overlaps it with the rest of preparation instead of paying it later.
    static func runtime(configuration: OnePieceCatalogBootstrapConfiguration, seed: Data?,
                        root: URL? = nil, now: Date = .now,
                        preloadsPersistedRelease: Bool = false) throws -> CardGameRuntime? {
        guard configuration.mode != .disabled else { return nil }
        guard let seed, seed.count <= OnePieceCatalogSignature.maximumEnvelopeBytes else {
            throw OnePieceCatalogBootstrapConfiguration.ConfigurationError.missingSeed
        }
        let started = Date()
        let envelope = try JSONDecoder().decode(OnePieceCatalogReleaseEnvelope.self, from: seed)
        let decoded = Date()
        let store = try OnePieceCatalogReleaseStore(root: root, keys: configuration.keys, bundledEnvelope: envelope, now: now)
        let indexed = Date()
        Logger(subsystem: Bundle.main.bundleIdentifier ?? "CardScanner", category: "CatalogBootstrap")
            .info("One Piece seed bytes=\(seed.count, privacy: .public) envelope_decode_ms=\(decoded.timeIntervalSince(started) * 1_000, privacy: .public) verify_index_ms=\(indexed.timeIntervalSince(decoded) * 1_000, privacy: .public)")
        guard let registry = store.bundledRegistry else {
            throw OnePieceCatalogBootstrapConfiguration.ConfigurationError.missingSeed
        }
        let client = try configuration.endpoint.map {
            try OnePieceCatalogUpdateClient(endpoint: $0, conditionalStateURL: store.conditionalStateURL)
        }
        let coordinator = OnePieceCatalogCoordinator(store: store, client: client, rolloutMode: configuration.mode)
        if preloadsPersistedRelease {
            Task(priority: .userInitiated) { _ = await coordinator.currentSnapshot() }
        }
        // The store has already verified and indexed this bundled envelope.
        var module = OnePieceGameRuntime(registry: registry, coordinator: coordinator)
        if configuration.mode == .remoteValidationOnly { module.capabilities = [] }
        if configuration.collectionWrites { module.capabilities.insert(.collectionWrite) }
        return module.runtime
    }

    static func configuredRuntime(bundle: Bundle = .main) throws -> CardGameRuntime? {
        let configuration = try OnePieceCatalogBootstrapConfiguration.configured(bundle: bundle)
        guard configuration.mode != .disabled else { return nil }
        if let rawMode = bundle.object(forInfoDictionaryKey: "ONE_PIECE_CATALOG_V2_ROLLOUT_MODE") as? String,
           let mode = CatalogChannelRolloutMode(rawValue: rawMode), mode != .disabled {
            return try v2Runtime(bundle: bundle, legacy: configuration, mode: mode)
        }
        return try configuredV1Runtime(bundle: bundle, configuration: configuration)
    }

    private static func requireRuntime(_ runtime: CardGameRuntime?) throws -> CardGameRuntime {
        guard let runtime else { throw OnePieceCatalogBootstrapConfiguration.ConfigurationError.missingSeed }
        return runtime
    }

    private static func configuredV1Runtime(bundle: Bundle, configuration: OnePieceCatalogBootstrapConfiguration)
        throws -> CardGameRuntime? {
        guard let url = bundle.url(forResource: "one-piece-catalog-release", withExtension: "json") else {
            throw OnePieceCatalogBootstrapConfiguration.ConfigurationError.missingSeed
        }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        return try runtime(
            configuration: configuration,
            seed: handle.read(upToCount: OnePieceCatalogSignature.maximumEnvelopeBytes + 1),
            preloadsPersistedRelease: true
        )
    }

    static func v2Runtime(bundle: Bundle, legacy: OnePieceCatalogBootstrapConfiguration,
                          mode: CatalogChannelRolloutMode, root: URL? = nil,
                          configuration: URLSessionConfiguration = .ephemeral) throws -> CardGameRuntime {
        let config = try OnePieceCatalogBootstrapConfiguration(mode: .remoteAuthority,
            pinnedKeys: bundle.object(forInfoDictionaryKey: "ONE_PIECE_CATALOG_V2_PINNED_KEYS") as? String,
            baseURL: bundle.object(forInfoDictionaryKey: "ONE_PIECE_CATALOG_BASE_URL") as? String,
            forbiddenPublicKeys: Set(legacy.keys.values.map(\.rawRepresentation)),
            collectionWrites: legacy.collectionWrites)
        guard config.keys.keys.allSatisfy({ $0.hasPrefix("one-piece-production-v2-") }),
              let host = config.endpoint?.host, host == "catalog.scan-stash.com" else {
            throw OnePieceCatalogBootstrapConfiguration.ConfigurationError.invalidOrigin
        }
        let legacyRuntime: CardGameRuntime?
        let bundledManifest: VerifiedCatalogManifest
        let registry: OnePieceCatalogRegistry
        if mode == .shadowValidation {
            // The v1 catalog stays authority. Its registry is the transition
            // baseline, so launch decodes one catalog rather than both.
            let v1 = try requireRuntime(configuredV1Runtime(bundle: bundle, configuration: legacy))
            guard let baseline = (v1.catalog as? OnePieceCatalogAdapter)?.registry else {
                throw OnePieceCatalogBootstrapConfiguration.ConfigurationError.missingSeed
            }
            legacyRuntime = v1
            bundledManifest = try OnePieceCatalogV2.bundledManifest(bundle: bundle, keys: config.keys).manifest
            registry = baseline
        } else {
            let bundled = try OnePieceCatalogV2.bundledRelease(bundle: bundle, keys: config.keys)
            // Authority begins only with a signed seed carrying the migration baseline.
            guard bundled.manifest.envelope != nil else { throw OnePieceCatalogV2.LoadError.invalidManifest }
            legacyRuntime = nil
            bundledManifest = bundled.manifest
            registry = OnePieceCatalogV2.registry(release: bundled.release, manifest: bundled.manifest)
        }
        var module = OnePieceGameRuntime(registry: registry)
        if config.collectionWrites { module.capabilities.insert(.collectionWrite) }
        let root = (root ?? CatalogShardStore.defaultRoot(game: OnePieceCatalogV2.game))
            .appendingPathComponent(mode == .shadowValidation ? "shadow" : "authority", isDirectory: true)
        let endpoint = URL(string: "https://catalog.scan-stash.com/one-piece/v2/current.json")!
        let coordinator = OnePieceCatalogV2Coordinator(root: root, endpoint: endpoint,
            keys: config.keys, mode: mode, bundledManifest: bundledManifest, baseline: registry,
            capabilities: module.capabilities, legacySource: legacyRuntime?.activationSource,
            configuration: configuration)
        let base = legacyRuntime ?? module.runtime
        let price = mode == .remoteAuthority && module.capabilities.contains(.pricing)
            ? OnePiecePriceAdapter(registry: registry, v2Coordinator: coordinator) : nil
        return CardGameRuntime(descriptor: base.descriptor, variantPolicy: base.variantPolicy,
            pricing: price ?? base.pricing, recognizer: base.recognizer, catalog: base.catalog, browse: base.browse,
            importer: base.importer, priceAuthority: base.priceAuthority, activationSource: coordinator,
            requiresLaunchActivation: base.requiresLaunchActivation)
    }
}
