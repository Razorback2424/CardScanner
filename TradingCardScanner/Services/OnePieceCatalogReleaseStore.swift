import CryptoKit
import Foundation
import OnePieceCatalogCore

/// Compact identity of a verified signed envelope. Retained in place of the
/// envelope: its base64 payload text is tens of megabytes per generation.
/// Equal identity means equal key ID, signature and payload text (SHA-256 over
/// the exact payload UTF-8), so it preserves envelope equality for revision
/// collision checks, already-current detection and conditional HTTP state.
struct OnePieceCatalogEnvelopeIdentity: Codable, Equatable, Sendable {
    let keyID: String
    let signature: String
    let payloadSHA256: String

    init(_ envelope: OnePieceCatalogReleaseEnvelope) {
        keyID = envelope.keyID
        signature = envelope.signature
        // Hash the payload's contiguous UTF-8 in place; copying tens of
        // megabytes into Data first would add launch time and peak memory.
        var payload = envelope.payload
        payloadSHA256 = payload.withUTF8 { SHA256.hash(data: UnsafeRawBufferPointer($0)) }
            .map { String(format: "%02x", $0) }.joined()
    }
}

actor OnePieceCatalogReleaseStore {
    enum Slot: String, CaseIterable {
        case current = "one-piece-catalog-release-current.json"
        case previous = "one-piece-catalog-release-previous.json"
    }
    typealias Core = SignedCatalogReleaseStore<OnePieceCatalogEnvelopeIdentity, OnePieceVerifiedCatalogRelease, OnePieceCatalogRegistry>
    /// Identity metadata cannot be re-encoded; activation always supplies the
    /// exact signed bytes of the full envelope instead.
    enum StoreError: Error { case signedBytesRequired }
    typealias StoredRelease = Core.StoredRelease
    typealias ActivationResult = SignedCatalogActivationResult
    private let core: Core
    private let keys: [String: Curve25519.Signing.PublicKey]
    nonisolated let bundledRegistry: OnePieceCatalogRegistry?
    nonisolated let conditionalStateURL: URL

    init(root: URL? = nil, keys: [String: Curve25519.Signing.PublicKey],
         bundledEnvelope: OnePieceCatalogReleaseEnvelope? = nil, now: Date = .now,
         writeData: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) throws {
        self.keys = keys
        let fallback = try bundledEnvelope.map { try Self.stored(envelope: $0, keys: keys, now: now) }
        bundledRegistry = fallback?.registry
        let root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("BrowseCatalogCache/OnePieceCatalogReleases", isDirectory: true)
        conditionalStateURL = root.appendingPathComponent("verified-http-validator.json")
        core = Core(root: root, currentName: Slot.current.rawValue, previousName: Slot.previous.rawValue,
            revisionPolicy: .activeRelease, strictRevisionContent: true, rejectLowerRevision: true,
            validateRecovery: true, fallback: fallback,
            revision: { $0.release.revision }, encode: { _ in throw StoreError.signedBytesRequired },
            validateTransition: { previous, next in
                if let previous {
                    try OnePieceCatalogCandidateValidator.validate(next.release.release, previous: previous.release.release)
                }
            }, validateRecoveryTransition: { previous, next in
                if let previous {
                    try OnePieceCatalogCandidateValidator.validate(next.release.release,
                        previous: previous.release.release, allowingRetainedAliasChains: true)
                }
            }, readData: { url in
                let maximum = OnePieceCatalogSignature.maximumEnvelopeBytes
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: maximum + 1) ?? Data()
                guard data.count <= maximum else { throw OnePieceCatalogSignatureError.oversizedPayload }
                return data
            }, writeData: writeData)
    }

    var activeRelease: StoredRelease? { get async { await core.activeRelease } }
    var activeRevision: Int? { get async { await core.activeRevision } }
    var activeRegistry: OnePieceCatalogRegistry? { get async { await core.activeRegistry } }

    func load(now: Date = .now) async {
        let keys = keys
        await core.load(decodeAndVerify: { data in
            let envelope = try JSONDecoder().decode(OnePieceCatalogReleaseEnvelope.self, from: data)
            return try Self.stored(envelope: envelope, keys: keys, now: now)
        })
    }

    var activeIdentity: OnePieceCatalogEnvelopeIdentity? { get async { await core.activeRelease?.envelope } }

    func activate(_ envelope: OnePieceCatalogReleaseEnvelope, now: Date = .now) async throws -> ActivationResult {
        await load(now: now)
        let identity = OnePieceCatalogEnvelopeIdentity(envelope)
        if let current = await core.activeRelease, now >= current.release.verifiedAt,
           current.envelope == identity { return .alreadyCurrent }
        let next = try Self.stored(envelope: envelope, identity: identity, keys: keys, now: now)
        return try await core.activate(next, encodedEnvelope: { try Self.encode(envelope) })
    }

    func diskUsageBytes() async -> Int { await core.diskUsageBytes() }

    func validateEnvelope(_ envelope: OnePieceCatalogReleaseEnvelope, now: Date = .now) async throws -> Int {
        await load(now: now)
        let identity = OnePieceCatalogEnvelopeIdentity(envelope)
        if let previous = await core.activeRelease, now >= previous.release.verifiedAt,
           previous.envelope == identity {
            return previous.release.release.revision
        }
        let next = try Self.stored(envelope: envelope, identity: identity, keys: keys, now: now)
        if let previous = await core.activeRelease {
            guard next.release.release.revision >= previous.release.release.revision else {
                throw SignedCatalogStoreError.revisionRollback
            }
            if next.release.release.revision == previous.release.release.revision {
                guard next.envelope == previous.envelope else { throw SignedCatalogStoreError.revisionCollision }
            } else {
                try OnePieceCatalogCandidateValidator.validate(next.release.release, previous: previous.release.release)
            }
        }
        return next.release.release.revision
    }

    private static func encode(_ envelope: OnePieceCatalogReleaseEnvelope) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(envelope)
    }

    private static func stored(envelope: OnePieceCatalogReleaseEnvelope,
                               identity: OnePieceCatalogEnvelopeIdentity? = nil,
                               keys: [String: Curve25519.Signing.PublicKey], now: Date) throws -> StoredRelease {
        let verified = try OnePieceCatalogSignature.verify(envelope, trustedKeys: keys, now: now)
        // Local installs keep the same exact Bandai artwork as the owner catalog
        // when switching to the production update path.
#if LOCAL_ONLY_SIGNING
        let registry = OnePieceCatalogRegistry(verifiedRelease: verified, includeRecordedArtwork: true)
#else
        let registry = OnePieceCatalogRegistry(verifiedRelease: verified)
#endif
        return .init(envelope: identity ?? .init(envelope), release: verified, registry: registry)
    }
}
