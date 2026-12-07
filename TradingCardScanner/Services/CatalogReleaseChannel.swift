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
    // Legacy acknowledgements locate their signed pointer in one of the two slots.
    var signedPointer: CatalogSignedEnvelope?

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
    private typealias Slot = SignedCatalogReleaseStore<CatalogSignedEnvelope, VerifiedCatalogPointer, VerifiedCatalogManifest>.StoredRelease
    private var acknowledgedSlot: Slot?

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
    private let bundledCapturedAt: Date?
    /// Whether a pointer naming the signed bundled seed may skip its download.
    /// Never in shadow validation, whose job is to fetch and check the hosted release.
    private let skipsDownloadOfBundledRelease: Bool
    private let minimumBaselineRevision: (@Sendable () async -> Int?)?
    private let additionalLegacyV1Anchors: (@Sendable () async -> Set<String>)?
    private let cooldown: TimeInterval
    private let configuration: URLSessionConfiguration
    private let now: @Sendable () -> Date
    private let validateTransition: (@Sendable (CatalogActivatedRelease?, StagedCatalogRelease) async throws -> Void)?
    private let onActivate: @Sendable (CatalogActivatedRelease) async throws -> Bool

    private let slotStore: SignedCatalogReleaseStore<CatalogSignedEnvelope, VerifiedCatalogPointer, VerifiedCatalogManifest>
    private let etagFileURL: URL
    private let ackFileURL: URL

    private var persistedLoad: Task<Void, Never>?
    private var didLaunchRefresh = false
    private var lastCheckedAt: Date?
    private var inFlightRefresh: (task: Task<CatalogChannelRefreshResult, Never>, localOnly: Bool)?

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
        bundledCapturedAt: Date? = nil,
        skipsDownloadOfBundledRelease: Bool = true,
        minimumBaselineRevision: (@Sendable () async -> Int?)? = nil,
        additionalLegacyV1Anchors: (@Sendable () async -> Set<String>)? = nil,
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
        self.bundledCapturedAt = bundledCapturedAt
        self.skipsDownloadOfBundledRelease = skipsDownloadOfBundledRelease && rolloutMode == .remoteAuthority
        self.minimumBaselineRevision = minimumBaselineRevision
        self.additionalLegacyV1Anchors = additionalLegacyV1Anchors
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

    private func newestSlot() async -> Slot? {
        let stored = await slotStore.activeRelease
        guard let acknowledgedSlot else { return stored }
        guard let stored, stored.release.payload.revision > acknowledgedSlot.release.payload.revision else {
            return acknowledgedSlot
        }
        return stored
    }

    func activeRelease() async -> CatalogActivatedRelease? {
        await withActiveRelease { $0 }
    }

    func withActiveRelease<T: Sendable>(
        _ body: @Sendable (CatalogActivatedRelease) async throws -> T
    ) async rethrows -> T? {
        await loadPersistedStateIfNeeded()
        guard let slot = await newestSlot() else { return nil }
        return try await withPinnedSlot(slot, body)
    }

    func withLastAcknowledgedRelease<T: Sendable>(
        _ body: @Sendable (CatalogActivatedRelease) async throws -> T
    ) async rethrows -> T? {
        await loadPersistedStateIfNeeded()
        guard let acknowledgedSlot else { return nil }
        return try await withPinnedSlot(acknowledgedSlot, body)
    }

    func lastAcknowledgedRelease() async -> CatalogActivatedRelease? {
        await withLastAcknowledgedRelease { $0 }
    }

    private func withPinnedSlot<T: Sendable>(
        _ slot: Slot,
        _ body: @Sendable (CatalogActivatedRelease) async throws -> T
    ) async rethrows -> T? {
        let pointer = slot.release
        let manifest = slot.registry
        let readerToken = await shardStore.acquireReaderPin(
            manifestSHA256: manifest.manifestEnvelopeSHA256,
            shardSHA256s: Set(manifest.payload.shards.map(\.sha256))
        )
        guard let shardURLs = await shardStore.verifyLocalArtifactsIntact(for: manifest),
              let manifestURL = try? await shardStore.manifestFileURL(sha256: manifest.manifestEnvelopeSHA256) else {
            await shardStore.releaseReaderPin(readerToken)
            return nil
        }
        let activated = CatalogActivatedRelease(
            pointer: pointer,
            manifest: manifest,
            manifestURL: manifestURL,
            shardURLsByID: shardURLs
        )
        do {
            let result = try await body(activated)
            await shardStore.releaseReaderPin(readerToken)
            return result
        } catch {
            await shardStore.releaseReaderPin(readerToken)
            throw error
        }
    }

    func activeRevision() async -> Int? {
        await loadPersistedStateIfNeeded()
        return await newestSlot()?.release.payload.revision
    }

    func persistedActivationAck() -> CatalogActivationAck? {
        Self.loadAck(from: ackFileURL)
    }

    func hasPendingActivation() async -> Bool {
        await loadPersistedStateIfNeeded()
        guard let slot = await newestSlot() else { return false }
        let ack = Self.loadAck(from: ackFileURL)
        return ack?.matches(slot.release, manifest: slot.registry) != true
    }

    @discardableResult
    func reconcilePendingActivation() async -> CatalogChannelRefreshResult {
        guard rolloutMode == .remoteAuthority else { return .disabled }
        return await runRefresh(force: false, localOnly: true)
    }

    private func reconcileActiveSlot() async -> CatalogChannelRefreshResult {
        await loadPersistedStateIfNeeded()
        guard let slot = await newestSlot() else { return .disabled }
        let pointer = slot.release
        let manifest = slot.registry
        if Self.loadAck(from: ackFileURL)?.matches(pointer, manifest: manifest) == true {
            return .alreadyCurrent(revision: pointer.payload.revision)
        }
        // An unacknowledged active slot must never keep an old conditional ETag.
        clearPersistedETag()
        let previousRevision = acknowledgedSlot?.release.payload.revision
        do {
            let installed = try await withPinnedSlot(slot, onActivate)
            guard installed == true else { return .pendingActivation(revision: pointer.payload.revision) }
            try saveAck(pointer: pointer, manifest: manifest, at: now())
            await syncActiveSlotPins()
            await shardStore.collectGarbage()
            return .activated(revision: pointer.payload.revision, previousRevision: previousRevision)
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
        return await runRefresh(force: force, localOnly: false)
    }

    private func runRefresh(force: Bool, localOnly: Bool) async -> CatalogChannelRefreshResult {
        if let inFlightRefresh {
            let result = await inFlightRefresh.task.value
            if localOnly || !inFlightRefresh.localOnly { return result }
            return await runRefresh(force: force, localOnly: false)
        }
        let task = Task {
            let result = localOnly ? await reconcileActiveSlot() : await performRefresh(force: force)
            inFlightRefresh = nil
            return result
        }
        inFlightRefresh = (task, localOnly)
        return await task.value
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
                return await reconcileActiveSlot()
            }
            return .disabled
        }

        let activeSlot = await newestSlot()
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
                return await reconcileActiveSlot()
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
                    return await reconcileActiveSlot()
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

            let baselineRev = await minimumBaselineRevision?()
            if let baselineRev, verifiedPointer.payload.revision < baselineRev {
                return .rejected("rollback blocked: \(verifiedPointer.payload.revision) < baseline \(baselineRev)")
            }
            let effectiveActiveSlot = activeSlot.flatMap { slot in
                (baselineRev.map { slot.release.payload.revision >= $0 } ?? true) ? slot : nil
            }
            // A signed bundled seed is this exact release: there is nothing to download.
            // Shadow validation still downloads and checks it.
            if skipsDownloadOfBundledRelease, effectiveActiveSlot == nil, !pendingAck,
               let bundledAnchorSHA256,
               verifiedPointer.payload.manifestSHA256 == bundledAnchorSHA256 {
                lastCheckedAt = now()
                return .alreadyCurrent(revision: verifiedPointer.payload.revision)
            }
            if let activeSlot = effectiveActiveSlot {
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
                        try await withPinnedActivatedIfPresent(activeActivated) {
                            try await runShadowValidation(
                                manifest: activeManifest,
                                activeActivated: activeActivated,
                                siteBaseURL: siteBaseURL
                            )
                        }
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

            if let bundledCapturedAt {
                guard let capturedAt = CatalogChannelWire.parseISOUTC(verifiedManifest.payload.capturedAt),
                      capturedAt >= bundledCapturedAt else {
                    return .rejected("remote release is older than bundled seed")
                }
            }

            let extraLegacyAnchors = await additionalLegacyV1Anchors?() ?? []
            guard CatalogChannelWire.canInstallFromAncestry(
                manifest: verifiedManifest,
                activeRevision: effectiveActiveSlot?.release.payload.revision,
                activeManifestSHA256: effectiveActiveSlot?.registry.manifestEnvelopeSHA256,
                bundledAnchorSHA256: bundledAnchorSHA256,
                legacyV1AnchorSHA256: legacyV1AnchorSHA256,
                additionalLegacyV1Anchors: extraLegacyAnchors
            ) else {
                return .rejected("untrusted release ancestry for revision \(verifiedManifest.payload.revision)")
            }

            let activeActivated = try await resolveActiveActivated(for: effectiveActiveSlot, siteBaseURL: siteBaseURL)
            if rolloutMode == .shadowValidation {
                try await withPinnedActivatedIfPresent(activeActivated) {
                    try await runShadowValidation(
                        manifest: verifiedManifest,
                        activeActivated: activeActivated,
                        siteBaseURL: siteBaseURL
                    )
                }
                lastCheckedAt = now()
                return .shadowValidated(revision: verifiedManifest.payload.revision)
            }

            let staged = try await shardStore.stage(
                manifest: verifiedManifest,
                baseURL: siteBaseURL,
                configuration: configuration
            )

            do {
                try await withPinnedActivatedIfPresent(activeActivated) {
                    try await validateTransition?(activeActivated, staged)
                }
                let stored = SignedCatalogReleaseStore<CatalogSignedEnvelope, VerifiedCatalogPointer, VerifiedCatalogManifest>.StoredRelease(
                    envelope: verifiedPointer.envelope,
                    release: verifiedPointer,
                    registry: verifiedManifest
                )
                // Persist the signed fallback from a legacy ack before rotating either slot.
                if let acknowledgedSlot,
                   let ack = Self.loadAck(from: ackFileURL),
                   ack.signedPointer == nil,
                   ack.matches(acknowledgedSlot.release, manifest: acknowledgedSlot.registry) {
                    try saveAck(pointer: acknowledgedSlot.release, manifest: acknowledgedSlot.registry, at: ack.acknowledgedAt)
                }
                let previousRevision: Int?
                switch try await slotStore.activate(stored) {
                case let .activated(_, prev):
                    previousRevision = prev
                case .alreadyCurrent:
                    previousRevision = effectiveActiveSlot?.release.payload.revision
                }
                let updatedPins = await collectAllSlotPins()
                await shardStore.commitStagedRelease(staged, activeReleases: updatedPins)
                // Clear ETag before invoking onActivate so an interrupted ack
                // never leaves an ETag that hides pending reconciliation on retry.
                // Retain any prior revision's ack so offline fallback stays on it
                // until this newer revision is acknowledged.
                clearPersistedETag()
                if Self.loadAck(from: ackFileURL)?.matches(verifiedPointer, manifest: verifiedManifest) == true {
                    clearAck()
                }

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
            let previousRevision = await slotStore.previousSlotRelease?.release.payload.revision
            return await finishActivation(
                activated,
                endpoint: endpoint,
                candidateETag: candidateETag,
                previousRevision: previousRevision,
                at: currentTime
            )
        }

        // Repair missing or corrupt local shards/manifest while holding handoff pin.
        let staged = try await shardStore.stage(
            manifest: activeManifest,
            baseURL: siteBaseURL,
            configuration: configuration
        )
        let pins = await collectAllSlotPins()
        await shardStore.commitStagedRelease(staged, activeReleases: pins)
        clearPersistedETag()
        let activated = CatalogActivatedRelease(
            pointer: pointer,
            manifest: activeManifest,
            manifestURL: staged.manifestURL,
            shardURLsByID: staged.shardURLsByID
        )
        let previousRevision = await slotStore.previousSlotRelease?.release.payload.revision
        return await finishActivation(
            activated,
            endpoint: endpoint,
            candidateETag: candidateETag,
            previousRevision: previousRevision,
            at: currentTime
        )
    }

    private func withPinnedActivatedIfPresent<T: Sendable>(
        _ activated: CatalogActivatedRelease?,
        _ body: () async throws -> T
    ) async throws -> T {
        guard let activated else { return try await body() }
        let token = await shardStore.acquireReaderPin(
            manifestSHA256: activated.manifest.manifestEnvelopeSHA256,
            shardSHA256s: Set(activated.manifest.payload.shards.map(\.sha256))
        )
        do {
            let value = try await body()
            await shardStore.releaseReaderPin(token)
            return value
        } catch {
            await shardStore.releaseReaderPin(token)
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
        let readerToken = await shardStore.acquireReaderPin(
            manifestSHA256: activated.manifest.manifestEnvelopeSHA256,
            shardSHA256s: Set(activated.manifest.payload.shards.map(\.sha256))
        )
        let acknowledged: Bool
        do {
            acknowledged = try await onActivate(activated)
        } catch {
            acknowledged = false
        }
        await shardStore.releaseReaderPin(readerToken)
        guard acknowledged else {
            clearPersistedETag()
            if Self.loadAck(from: ackFileURL)?.matches(activated.pointer, manifest: activated.manifest) == true {
                clearAck()
            }
            return .pendingActivation(revision: rev)
        }
        do {
            try saveAck(pointer: activated.pointer, manifest: activated.manifest, at: currentTime)
        } catch {
            clearPersistedETag()
            return .pendingActivation(revision: rev)
        }
        await syncActiveSlotPins()
        if let candidateETag {
            saveETag(candidateETag, pointer: activated.pointer, endpoint: endpoint)
        }
        await shardStore.collectGarbage()
        lastCheckedAt = currentTime
        return .activated(revision: rev, previousRevision: previousRevision)
    }

    private func loadPersistedStateIfNeeded() async {
        if let persistedLoad { return await persistedLoad.value }
        let task = Task { await self.loadPersistedState() }
        persistedLoad = task
        await task.value
    }

    private func loadPersistedState() async {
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
        let extraLegacyAnchors = await additionalLegacyV1Anchors?() ?? []
        let minimumBundledDate = bundledCapturedAt
        let baselineRev = await minimumBaselineRevision?()

        let decodeSlot: @Sendable (Data) throws -> Slot = { data in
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
            if let baselineRev, verifiedPointer.payload.revision < baselineRev {
                throw CatalogChannelWireError.invalidManifest(
                    "Persisted release revision \(verifiedPointer.payload.revision) is older than baseline \(baselineRev)"
                )
            }
            if let minimumBundledDate {
                guard let capturedAt = CatalogChannelWire.parseISOUTC(verifiedManifest.payload.capturedAt),
                      capturedAt >= minimumBundledDate else {
                    throw CatalogChannelWireError.invalidManifest("Persisted release is older than bundled seed")
                }
            }
            guard CatalogChannelWire.canInstallFromAncestry(
                manifest: verifiedManifest,
                activeRevision: nil,
                activeManifestSHA256: nil,
                bundledAnchorSHA256: bundledAnchor,
                legacyV1AnchorSHA256: legacyAnchor,
                additionalLegacyV1Anchors: extraLegacyAnchors
            ) || verifiedManifest.payload.parentRevision != nil || verifiedManifest.payload.ancestors != nil else {
                throw CatalogChannelWireError.invalidManifest("Recovered release lacks trusted ancestry")
            }
            return .init(envelope: verifiedPointer.envelope, release: verifiedPointer, registry: verifiedManifest)
        }
        await slotStore.load(decodeAndVerify: decodeSlot)
        if let ack = Self.loadAck(from: ackFileURL) {
            let current = await slotStore.currentSlotRelease
            let previous = await slotStore.previousSlotRelease
            if let slot = [current, previous].compactMap({ $0 }).first(where: { ack.matches($0.release, manifest: $0.registry) }) {
                acknowledgedSlot = slot
            } else if let envelope = ack.signedPointer,
                      let bytes = try? CatalogChannelWire.canonicalJSONData(envelope),
                      let slot = try? decodeSlot(bytes), ack.matches(slot.release, manifest: slot.registry) {
                acknowledgedSlot = slot
            } else {
                clearAck()
            }
        }
        if await slotStore.activeRelease == nil, acknowledgedSlot == nil {
            clearPersistedETag()
            clearAck()
        }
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
        if let acknowledgedSlot, pins[acknowledgedSlot.registry.manifestEnvelopeSHA256] == nil {
            pins[acknowledgedSlot.registry.manifestEnvelopeSHA256] = Set(acknowledgedSlot.registry.payload.shards.map(\.sha256))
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

    private func saveAck(pointer: VerifiedCatalogPointer, manifest: VerifiedCatalogManifest, at date: Date) throws {
        let ack = CatalogActivationAck(
            revision: pointer.payload.revision,
            manifestSHA256: manifest.manifestEnvelopeSHA256,
            pointerKeyID: pointer.keyID,
            pointerSignature: pointer.envelope.signature,
            acknowledgedAt: date,
            signedPointer: pointer.envelope
        )
        let bytes = try CatalogChannelWire.canonicalJSONData(ack)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        Self.excludeFromBackup(rootURL)
        try bytes.write(to: ackFileURL, options: .atomic)
        acknowledgedSlot = .init(envelope: pointer.envelope, release: pointer, registry: manifest)
        Self.excludeFromBackup(ackFileURL)
    }

    private func clearAck() {
        acknowledgedSlot = nil
        try? FileManager.default.removeItem(at: ackFileURL)
    }

    private static func loadAck(from url: URL) -> CatalogActivationAck? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let limit = CatalogChannelWire.maximumPointerBytes + 8_192
        guard let bytes = try? handle.read(upToCount: limit + 1),
              bytes.count <= limit,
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
