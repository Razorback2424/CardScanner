import CryptoKit
import Foundation

enum CatalogChannelRolloutMode: String, Codable, Equatable, Sendable {
    case disabled
    case shadowValidation
    case remoteAuthority
}

struct CatalogActivatedRelease: Equatable, Sendable {
    let pointer: VerifiedCatalogPointer
    let manifest: VerifiedCatalogManifest
    let manifestURL: URL
    let shardURLsByID: [String: URL]
}

struct CatalogActivationAck: Codable, Equatable, Sendable {
    let revision: Int
    let manifestSHA256: String
    let pointerKeyID: String
    let pointerSignature: String
    let acknowledgedAt: Date

    func matches(_ pointer: VerifiedCatalogPointer, manifest: VerifiedCatalogManifest) -> Bool {
        revision == pointer.payload.revision
            && manifestSHA256 == manifest.manifestEnvelopeSHA256
            && pointerKeyID == pointer.keyID
            && pointerSignature == pointer.envelope.signature
    }
}

enum CatalogChannelRefreshResult: Equatable, Sendable {
    case disabled
    case throttled
    case notModified
    case alreadyCurrent(revision: Int)
    case shadowValidated(revision: Int)
    case activated(revision: Int, previousRevision: Int?)
    case pendingActivation(revision: Int)
    case rejected(String)
}

/// Shared v2 catalog release channel built on `SignedCatalogReleaseStore`,
/// `CatalogChannelWire`, `BoundedCatalogDownloader`, `CatalogShardStore`, and `VerifiedCatalogETag`.
///
/// Guarantees:
/// - Conditional ETags advance ONLY after `onActivate` acknowledges collection-authority installation.
/// - Same-revision retries reconcile pending activation or corrupt local shards rather than short-circuiting.
/// - Startup/restart reconciliation detects unacknowledged active releases and omits `If-None-Match` until acked.
actor CatalogReleaseChannel {
    private struct ActiveReleaseRecord: Sendable {
        let pointer: VerifiedCatalogPointer
        let manifest: VerifiedCatalogManifest
    }

    let game: String
    let rootURL: URL
    let endpoint: URL?
    let siteBaseURL: URL?
    let rolloutMode: CatalogChannelRolloutMode
    let shardStore: CatalogShardStore

    private let keys: [String: Curve25519.Signing.PublicKey]
    private let requireProductionKey: Bool
    private let limits: CatalogV2Limits
    private let bundledAnchorSHA256: String?
    private let legacyV1AnchorSHA256: String?
    private let cooldown: TimeInterval
    private let configuration: URLSessionConfiguration
    private let now: @Sendable () -> Date
    private let validateTransition: (@Sendable (CatalogActivatedRelease?, StagedCatalogRelease) async throws -> Void)?
    private let onActivate: @Sendable (CatalogActivatedRelease) async throws -> Bool

    private let slotStore: SignedCatalogReleaseStore<CatalogSignedEnvelope, VerifiedCatalogPointer, VerifiedCatalogManifest>
    private let etagFileURL: URL
    private let ackFileURL: URL

    private var didLoadPersisted = false
    private var didLaunchRefresh = false
    private var lastCheckedAt: Date?
    private var inFlightRefresh: Task<CatalogChannelRefreshResult, Never>?

    init(
        game: String,
        rootURL: URL,
        endpoint: URL?,
        siteBaseURL: URL? = nil,
        keys: [String: Curve25519.Signing.PublicKey],
        requireProductionKey: Bool = true,
        limits: CatalogV2Limits? = nil,
        rolloutMode: CatalogChannelRolloutMode = .remoteAuthority,
        bundledAnchorSHA256: String? = nil,
        legacyV1AnchorSHA256: String? = nil,
        cooldown: TimeInterval = 15 * 60,
        configuration: URLSessionConfiguration = .ephemeral,
        shardStore: CatalogShardStore? = nil,
        now: @escaping @Sendable () -> Date = { .now },
        validateTransition: (@Sendable (CatalogActivatedRelease?, StagedCatalogRelease) async throws -> Void)? = nil,
        onActivate: @escaping @Sendable (CatalogActivatedRelease) async throws -> Bool = { _ in true }
    ) {
        self.game = game
        self.rootURL = rootURL
        self.endpoint = endpoint
        self.siteBaseURL = siteBaseURL ?? endpoint.flatMap { Self.deriveSiteBaseURL(from: $0, game: game) }
        self.keys = keys
        self.requireProductionKey = requireProductionKey
        self.limits = limits ?? CatalogV2Limits.forGame(game)
        self.rolloutMode = rolloutMode
        self.bundledAnchorSHA256 = bundledAnchorSHA256
        self.legacyV1AnchorSHA256 = legacyV1AnchorSHA256
        self.cooldown = cooldown
        self.configuration = configuration.copy() as! URLSessionConfiguration
        let resolvedShardStore = shardStore ?? CatalogShardStore(rootURL: rootURL)
        self.shardStore = resolvedShardStore
        self.now = now
        self.validateTransition = validateTransition
        self.onActivate = onActivate

        self.etagFileURL = rootURL.appendingPathComponent("pointer-etag.json", isDirectory: false)
        self.ackFileURL = rootURL.appendingPathComponent("activation-ack.json", isDirectory: false)

        self.slotStore = SignedCatalogReleaseStore(
            root: rootURL.appendingPathComponent("slots", isDirectory: true),
            currentName: "current.json",
            previousName: "previous.json",
            revisionPolicy: .currentSlot,
            strictRevisionContent: true,
            rejectLowerRevision: true,
            validateRecovery: true,
            fallback: nil,
            revision: { $0.payload.revision },
            encode: { try CatalogChannelWire.canonicalJSONData($0) },
            sameRevisionContent: {
                $0.registry.manifestEnvelopeSHA256 == $1.registry.manifestEnvelopeSHA256
                    || $0.envelope == $1.envelope
            },
            validateTransition: { _, _ in },
            validateRecoveryTransition: { prior, next in
                if let prior {
                    guard CatalogChannelWire.canInstallFromAncestry(
                        manifest: next.registry,
                        activeRevision: prior.release.payload.revision,
                        activeManifestSHA256: prior.registry.manifestEnvelopeSHA256,
                        bundledAnchorSHA256: bundledAnchorSHA256,
                        legacyV1AnchorSHA256: legacyV1AnchorSHA256
                    ) else {
                        throw CatalogChannelWireError.invalidManifest("Recovery transition failed ancestry verification")
                    }
                }
            },
            writeData: { bytes, destination in
                let directory = destination.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                Self.excludeFromBackup(directory)
                try bytes.write(to: destination, options: .atomic)
                Self.excludeFromBackup(destination)
            }
        )
    }

    func activeRelease() async -> CatalogActivatedRelease? {
        await loadPersistedStateIfNeeded()
        guard let slot = await slotStore.activeRelease else { return nil }
        let pointer = slot.release
        let manifest = slot.registry
        guard let shardURLs = await shardStore.verifyLocalArtifactsIntact(for: manifest),
              let manifestURL = try? await shardStore.manifestFileURL(sha256: manifest.manifestEnvelopeSHA256) else {
            return nil
        }
        return CatalogActivatedRelease(
            pointer: pointer,
            manifest: manifest,
            manifestURL: manifestURL,
            shardURLsByID: shardURLs
        )
    }

    func activeRevision() async -> Int? {
        await loadPersistedStateIfNeeded()
        return await slotStore.activeRevision
    }

    func persistedActivationAck() -> CatalogActivationAck? {
        Self.loadAck(from: ackFileURL)
    }

    func hasPendingActivation() async -> Bool {
        await loadPersistedStateIfNeeded()
        guard let slot = await slotStore.activeRelease else { return false }
        let ack = Self.loadAck(from: ackFileURL)
        return ack?.matches(slot.release, manifest: slot.registry) != true
    }

    @discardableResult
    func reconcilePendingActivation() async -> CatalogChannelRefreshResult {
        guard rolloutMode == .remoteAuthority else { return .disabled }
        await loadPersistedStateIfNeeded()
        guard let slot = await slotStore.activeRelease else { return .disabled }
        let pointer = slot.release
        let manifest = slot.registry
        if Self.loadAck(from: ackFileURL)?.matches(pointer, manifest: manifest) == true {
            return .alreadyCurrent(revision: pointer.payload.revision)
        }
        // An unacknowledged active slot must never keep an old conditional ETag.
        clearPersistedETag()
        guard let shardURLs = await shardStore.verifyLocalArtifactsIntact(for: manifest),
              let manifestURL = try? await shardStore.manifestFileURL(sha256: manifest.manifestEnvelopeSHA256) else {
            return .pendingActivation(revision: pointer.payload.revision)
        }
        let activated = CatalogActivatedRelease(
            pointer: pointer,
            manifest: manifest,
            manifestURL: manifestURL,
            shardURLsByID: shardURLs
        )
        do {
            let acked = try await onActivate(activated)
            if acked {
                saveAck(pointer: pointer, manifest: manifest, at: now())
                await syncActiveSlotPins()
                return .activated(revision: pointer.payload.revision, previousRevision: nil)
            }
            return .pendingActivation(revision: pointer.payload.revision)
        } catch {
            return .pendingActivation(revision: pointer.payload.revision)
        }
    }

    func refreshAtLaunch() async -> CatalogChannelRefreshResult {
        guard !didLaunchRefresh else {
            return await refresh(force: false)
        }
        didLaunchRefresh = true
        return await refresh(force: true)
    }

    func refreshOnForeground() async -> CatalogChannelRefreshResult {
        await refresh(force: false)
    }

    func refresh(force: Bool = false) async -> CatalogChannelRefreshResult {
        guard rolloutMode != .disabled else { return .disabled }
        if let inFlightRefresh {
            return await inFlightRefresh.value
        }
        let task = Task {
            await self.performRefresh(force: force)
        }
        inFlightRefresh = task
        let result = await task.value
        inFlightRefresh = nil
        return result
    }

    // MARK: - Private workflow

    private func performRefresh(force: Bool) async -> CatalogChannelRefreshResult {
        await loadPersistedStateIfNeeded()

        let currentTime = now()
        let pendingAck = (rolloutMode == .remoteAuthority) ? (await hasPendingActivation()) : false
        if !force, !pendingAck, let lastCheckedAt {
            let elapsed = currentTime.timeIntervalSince(lastCheckedAt)
            if elapsed >= 0, elapsed < cooldown {
                return .throttled
            }
        }

        guard let endpoint, let siteBaseURL, Self.isPermittedHTTPSURL(endpoint) else {
            if pendingAck {
                return await reconcilePendingActivation()
            }
            return .disabled
        }

        let activeSlot = await slotStore.activeRelease
        let sentETag: String?
        if rolloutMode == .remoteAuthority,
           !pendingAck,
           let activeSlot {
            let shardIntact = await shardStore.verifyLocalArtifactsIntact(for: activeSlot.registry) != nil
            if shardIntact {
                sentETag = VerifiedCatalogETag.load(
                    from: etagFileURL,
                    endpoint: endpoint,
                    keyID: activeSlot.release.keyID,
                    signature: activeSlot.release.envelope.signature
                )
            } else {
                sentETag = nil
                clearPersistedETag()
            }
        } else {
            sentETag = nil
            if pendingAck {
                clearPersistedETag()
            }
        }

        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let sentETag {
            request.setValue(sentETag, forHTTPHeaderField: "If-None-Match")
        }

        let pointerBytes: Data
        let rawResponse: URLResponse
        do {
            (pointerBytes, rawResponse) = try await BoundedCatalogDownloader.read(
                request,
                configuration: configuration,
                maximumBytes: limits.maximumPointerBytes
            )
        } catch {
            if pendingAck {
                return await reconcilePendingActivation()
            }
            return .rejected(String(describing: error))
        }

        do {
            guard let http = rawResponse as? HTTPURLResponse, http.url == endpoint else {
                return .rejected("invalid pointer response")
            }
            if http.statusCode == 304 {
                guard sentETag != nil, !pendingAck else {
                    clearPersistedETag()
                    return .rejected("unexpected 304 not modified")
                }
                lastCheckedAt = now()
                return .notModified
            }
            guard (200..<300).contains(http.statusCode) else {
                if pendingAck, http.statusCode == 429 || (500...599).contains(http.statusCode) {
                    return await reconcilePendingActivation()
                }
                return .rejected("pointer HTTP \(http.statusCode)")
            }

            let candidateETag = http.value(forHTTPHeaderField: "ETag")
            let verifiedPointer = try CatalogChannelWire.verifyPointerEnvelope(
                pointerBytes,
                expectedGame: game,
                keys: keys,
                expectedState: .approved,
                requireProductionKey: requireProductionKey,
                limits: limits,
                now: currentTime
            )

            if let activeSlot {
                let activePointer = activeSlot.release
                let activeManifest = activeSlot.registry
                let activeRev = activePointer.payload.revision
                if verifiedPointer.payload.revision < activeRev {
                    return .rejected("rollback blocked: \(verifiedPointer.payload.revision) < \(activeRev)")
                }
                if verifiedPointer.payload.revision == activeRev {
                    guard verifiedPointer.payload.manifestSHA256 == activeManifest.manifestEnvelopeSHA256 else {
                        return .rejected("same-revision manifest hash mismatch")
                    }
                    if rolloutMode == .shadowValidation {
                        let activeActivated = try await resolveActiveActivated(for: activeSlot, siteBaseURL: siteBaseURL)
                        try await runShadowValidation(
                            manifest: activeManifest,
                            activeActivated: activeActivated,
                            siteBaseURL: siteBaseURL
                        )
                        lastCheckedAt = now()
                        return .shadowValidated(revision: activeRev)
                    }
                    return try await handleSameRevision(
                        pointer: verifiedPointer,
                        activeManifest: activeManifest,
                        siteBaseURL: siteBaseURL,
                        candidateETag: candidateETag,
                        endpoint: endpoint,
                        at: currentTime
                    )
                }
            }

            // Newer revision: download signed manifest envelope bounded by pointer.manifestBytes and limits.maximumManifestBytes.
            guard let manifestURL = Self.resolveURL(base: siteBaseURL, relativePath: verifiedPointer.payload.manifestPath) else {
                return .rejected("invalid manifest URL")
            }
            var manifestReq = URLRequest(url: manifestURL)
            manifestReq.timeoutInterval = 20
            manifestReq.cachePolicy = .reloadIgnoringLocalCacheData
            let manifestCap = min(verifiedPointer.payload.manifestBytes, limits.maximumManifestBytes)
            let (manifestBytes, rawManifestResponse) = try await BoundedCatalogDownloader.read(
                manifestReq,
                configuration: configuration,
                maximumBytes: manifestCap
            )
            guard let manifestHTTP = rawManifestResponse as? HTTPURLResponse,
                  manifestHTTP.url == manifestURL,
                  (200..<300).contains(manifestHTTP.statusCode) else {
                return .rejected("manifest fetch failed")
            }

            let verifiedManifest = try CatalogChannelWire.verifyManifestEnvelope(
                manifestBytes,
                pointer: verifiedPointer.payload,
                expectedGame: game,
                keys: keys,
                expectedState: .approved,
                requireProductionKey: requireProductionKey,
                limits: limits,
                now: currentTime
            )

            guard CatalogChannelWire.canInstallFromAncestry(
                manifest: verifiedManifest,
                activeRevision: activeSlot?.release.payload.revision,
                activeManifestSHA256: activeSlot?.registry.manifestEnvelopeSHA256,
                bundledAnchorSHA256: bundledAnchorSHA256,
                legacyV1AnchorSHA256: legacyV1AnchorSHA256
            ) else {
                return .rejected("untrusted release ancestry for revision \(verifiedManifest.payload.revision)")
            }

            let activeActivated = try await resolveActiveActivated(for: activeSlot, siteBaseURL: siteBaseURL)
            if rolloutMode == .shadowValidation {
                try await runShadowValidation(
                    manifest: verifiedManifest,
                    activeActivated: activeActivated,
                    siteBaseURL: siteBaseURL
                )
                lastCheckedAt = now()
                return .shadowValidated(revision: verifiedManifest.payload.revision)
            }

            let staged = try await shardStore.stage(
                manifest: verifiedManifest,
                baseURL: siteBaseURL,
                configuration: configuration
            )

            do {
                try await validateTransition?(activeActivated, staged)
                let stored = SignedCatalogReleaseStore<CatalogSignedEnvelope, VerifiedCatalogPointer, VerifiedCatalogManifest>.StoredRelease(
                    envelope: verifiedPointer.envelope,
                    release: verifiedPointer,
                    registry: verifiedManifest
                )
                let previousRevision: Int?
                switch try await slotStore.activate(stored) {
                case let .activated(_, prev):
                    previousRevision = prev
                case .alreadyCurrent:
                    previousRevision = activeSlot?.release.payload.revision
                }
                let updatedPins = await collectAllSlotPins()
                await shardStore.commitStagedRelease(staged, activeReleases: updatedPins)
                // Clear both ack and ETag before invoking onActivate so an interrupted
                // ack never leaves an ETag that hides pending reconciliation on retry.
                clearPersistedETag()
                clearAck()

                let activated = CatalogActivatedRelease(
                    pointer: verifiedPointer,
                    manifest: verifiedManifest,
                    manifestURL: staged.manifestURL,
                    shardURLsByID: staged.shardURLsByID
                )
                return await finishActivation(
                    activated,
                    endpoint: endpoint,
                    candidateETag: candidateETag,
                    previousRevision: previousRevision,
                    at: currentTime
                )
            } catch {
                await shardStore.abandonStagedRelease(staged)
                return .rejected(String(describing: error))
            }
        } catch {
            return .rejected(String(describing: error))
        }
    }

    private func resolveActiveActivated(
        for activeSlot: SignedCatalogReleaseStore<CatalogSignedEnvelope, VerifiedCatalogPointer, VerifiedCatalogManifest>.StoredRelease?,
        siteBaseURL: URL
    ) async throws -> CatalogActivatedRelease? {
        guard let activeSlot else { return nil }
        if let intact = await activeRelease() {
            return intact
        }
        let repaired = try await shardStore.stage(
            manifest: activeSlot.registry,
            baseURL: siteBaseURL,
            configuration: configuration
        )
        let pins = await collectAllSlotPins()
        await shardStore.commitStagedRelease(repaired, activeReleases: pins)
        return CatalogActivatedRelease(
            pointer: activeSlot.release,
            manifest: activeSlot.registry,
            manifestURL: repaired.manifestURL,
            shardURLsByID: repaired.shardURLsByID
        )
    }

    private func runShadowValidation(
        manifest: VerifiedCatalogManifest,
        activeActivated: CatalogActivatedRelease?,
        siteBaseURL: URL
    ) async throws {
        let staged = try await shardStore.stage(
            manifest: manifest,
            baseURL: siteBaseURL,
            configuration: configuration
        )
        do {
            try await validateTransition?(activeActivated, staged)
            await shardStore.abandonStagedRelease(staged)
            await shardStore.collectGarbage()
        } catch {
            await shardStore.abandonStagedRelease(staged)
            await shardStore.collectGarbage()
            throw error
        }
    }

    private func handleSameRevision(
        pointer: VerifiedCatalogPointer,
        activeManifest: VerifiedCatalogManifest,
        siteBaseURL: URL,
        candidateETag: String?,
        endpoint: URL,
        at currentTime: Date
    ) async throws -> CatalogChannelRefreshResult {
        let rev = pointer.payload.revision
        if let intactURLs = await shardStore.verifyLocalArtifactsIntact(for: activeManifest),
           let manifestURL = try? await shardStore.manifestFileURL(sha256: activeManifest.manifestEnvelopeSHA256) {
            if Self.loadAck(from: ackFileURL)?.matches(pointer, manifest: activeManifest) == true {
                if let candidateETag {
                    saveETag(candidateETag, pointer: pointer, endpoint: endpoint)
                }
                lastCheckedAt = currentTime
                return .alreadyCurrent(revision: rev)
            }
            let activated = CatalogActivatedRelease(
                pointer: pointer,
                manifest: activeManifest,
                manifestURL: manifestURL,
                shardURLsByID: intactURLs
            )
            return await finishActivation(
                activated,
                endpoint: endpoint,
                candidateETag: candidateETag,
                previousRevision: nil,
                at: currentTime
            )
        }

        // Repair missing or corrupt local shards/manifest while holding handoff pin.
        let staged = try await shardStore.stage(
            manifest: activeManifest,
            baseURL: siteBaseURL,
            configuration: configuration
        )
        do {
            let pins = await collectAllSlotPins()
            await shardStore.commitStagedRelease(staged, activeReleases: pins)
            clearPersistedETag()
            let activated = CatalogActivatedRelease(
                pointer: pointer,
                manifest: activeManifest,
                manifestURL: staged.manifestURL,
                shardURLsByID: staged.shardURLsByID
            )
            return await finishActivation(
                activated,
                endpoint: endpoint,
                candidateETag: candidateETag,
                previousRevision: nil,
                at: currentTime
            )
        } catch {
            await shardStore.abandonStagedRelease(staged)
            throw error
        }
    }

    private func finishActivation(
        _ activated: CatalogActivatedRelease,
        endpoint: URL,
        candidateETag: String?,
        previousRevision: Int?,
        at currentTime: Date
    ) async -> CatalogChannelRefreshResult {
        let rev = activated.pointer.payload.revision
        let acknowledged: Bool
        do {
            acknowledged = try await onActivate(activated)
        } catch {
            acknowledged = false
        }
        guard acknowledged else {
            clearPersistedETag()
            clearAck()
            return .pendingActivation(revision: rev)
        }
        saveAck(pointer: activated.pointer, manifest: activated.manifest, at: currentTime)
        if let candidateETag {
            saveETag(candidateETag, pointer: activated.pointer, endpoint: endpoint)
        }
        await shardStore.collectGarbage()
        lastCheckedAt = currentTime
        return .activated(revision: rev, previousRevision: previousRevision)
    }

    private func loadPersistedStateIfNeeded() async {
        guard !didLoadPersisted else { return }
        didLoadPersisted = true
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        Self.excludeFromBackup(rootURL)
        try? await shardStore.prepareDirectories()

        let shardRoot = await shardStore.rootURL
        let expectedGame = game
        let trustedKeys = keys
        let requireProd = requireProductionKey
        let configuredLimits = limits
        let clock = now
        let bundledAnchor = bundledAnchorSHA256
        let legacyAnchor = legacyV1AnchorSHA256

        await slotStore.load(decodeAndVerify: { data in
            let envelope = try JSONDecoder().decode(CatalogSignedEnvelope.self, from: data)
            let verifiedPointer = try CatalogChannelWire.verifyPointerEnvelope(
                data,
                expectedGame: expectedGame,
                keys: trustedKeys,
                expectedState: .approved,
                requireProductionKey: requireProd,
                limits: configuredLimits,
                now: clock()
            )
            let manifestBytes = try CatalogShardStore.readVerifiedManifestFile(
                in: shardRoot,
                sha256: verifiedPointer.payload.manifestSHA256,
                maximumBytes: verifiedPointer.payload.manifestBytes
            )
            let verifiedManifest = try CatalogChannelWire.verifyManifestEnvelope(
                manifestBytes,
                pointer: verifiedPointer.payload,
                expectedGame: expectedGame,
                keys: trustedKeys,
                expectedState: .approved,
                requireProductionKey: requireProd,
                limits: configuredLimits,
                now: clock()
            )
            guard CatalogChannelWire.canInstallFromAncestry(
                manifest: verifiedManifest,
                activeRevision: nil,
                activeManifestSHA256: nil,
                bundledAnchorSHA256: bundledAnchor,
                legacyV1AnchorSHA256: legacyAnchor
            ) || verifiedManifest.payload.parentRevision != nil || verifiedManifest.payload.ancestors != nil else {
                throw CatalogChannelWireError.invalidManifest("Recovered release lacks trusted ancestry")
            }
            return .init(envelope: envelope, release: verifiedPointer, registry: verifiedManifest)
        })
        await syncActiveSlotPins()
    }

    private func collectAllSlotPins() async -> [String: Set<String>] {
        var pins: [String: Set<String>] = [:]
        if let current = await slotStore.currentSlotRelease {
            pins[current.registry.manifestEnvelopeSHA256] = Set(current.registry.payload.shards.map(\.sha256))
        }
        if let previous = await slotStore.previousSlotRelease {
            pins[previous.registry.manifestEnvelopeSHA256] = Set(previous.registry.payload.shards.map(\.sha256))
        }
        return pins
    }

    private func syncActiveSlotPins() async {
        let pins = await collectAllSlotPins()
        await shardStore.setPinnedActiveReleases(pins)
    }

    private func saveETag(_ etag: String, pointer: VerifiedCatalogPointer, endpoint: URL) {
        VerifiedCatalogETag(
            endpoint: endpoint,
            keyID: pointer.keyID,
            signature: pointer.envelope.signature,
            etag: etag
        ).save(to: etagFileURL)
        Self.excludeFromBackup(etagFileURL)
    }

    private func clearPersistedETag() {
        try? FileManager.default.removeItem(at: etagFileURL)
    }

    private func saveAck(pointer: VerifiedCatalogPointer, manifest: VerifiedCatalogManifest, at date: Date) {
        let ack = CatalogActivationAck(
            revision: pointer.payload.revision,
            manifestSHA256: manifest.manifestEnvelopeSHA256,
            pointerKeyID: pointer.keyID,
            pointerSignature: pointer.envelope.signature,
            acknowledgedAt: date
        )
        guard let bytes = try? CatalogChannelWire.canonicalJSONData(ack) else { return }
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        Self.excludeFromBackup(rootURL)
        try? bytes.write(to: ackFileURL, options: .atomic)
        Self.excludeFromBackup(ackFileURL)
    }

    private func clearAck() {
        try? FileManager.default.removeItem(at: ackFileURL)
    }

    private static func loadAck(from url: URL) -> CatalogActivationAck? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 8_193),
              bytes.count <= 8_192,
              let ack = try? JSONDecoder().decode(CatalogActivationAck.self, from: bytes) else {
            return nil
        }
        return ack
    }

    private static func deriveSiteBaseURL(from endpoint: URL, game: String) -> URL? {
        guard isPermittedHTTPSURL(endpoint) else { return nil }
        let suffix = "/\(game)/v2/current.json"
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        if endpoint.path.hasSuffix(suffix) {
            let trimmed = String(endpoint.path.dropLast(suffix.count))
            components?.path = trimmed.isEmpty ? "/" : trimmed
            return components?.url
        }
        return endpoint.deletingLastPathComponent()
    }

    private static func resolveURL(base: URL, relativePath: String) -> URL? {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        let prefix = base.path.hasSuffix("/") ? String(base.path.dropLast()) : base.path
        components?.path = prefix + "/" + relativePath
        guard let url = components?.url, isPermittedHTTPSURL(url) else { return nil }
        return url
    }

    private static func isPermittedHTTPSURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https"
            && url.host != nil
            && url.port == nil
            && url.user == nil
            && url.password == nil
            && url.query == nil
            && url.fragment == nil
    }

    private static func excludeFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }
}
