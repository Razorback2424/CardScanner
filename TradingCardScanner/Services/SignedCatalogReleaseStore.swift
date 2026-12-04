import Foundation

enum SignedCatalogActivationResult: Equatable, Sendable {
    case activated(revision: Int, previousRevision: Int?)
    case alreadyCurrent
}

enum SignedCatalogStoreError: Error { case revisionCollision, revisionRollback }

/// Shared two-slot mechanics. Domains retain their signed wire contract,
/// decoder/trust policy, revision policy, paths and bundled fallback.
actor SignedCatalogReleaseStore<Envelope: Codable & Equatable & Sendable, Release: Sendable, Registry: Sendable> {
    struct StoredRelease: Sendable {
        let envelope: Envelope
        let release: Release
        let registry: Registry
    }
    enum RevisionPolicy: Sendable { case currentSlot, activeRelease }
    enum Slot: Sendable { case current, previous }

    private let root: URL
    private let currentName: String
    private let previousName: String
    private let revisionPolicy: RevisionPolicy
    private let strictRevisionContent: Bool
    private let rejectLowerRevision: Bool
    private let validateRecovery: Bool
    private let fallback: StoredRelease?
    private let revision: @Sendable (Release) -> Int
    private let encode: @Sendable (Envelope) throws -> Data
    private let sameRevisionContent: @Sendable (StoredRelease, StoredRelease) -> Bool
    private let validateTransition: @Sendable (StoredRelease?, StoredRelease) throws -> Void
    private let validateRecoveryTransition: @Sendable (StoredRelease?, StoredRelease) throws -> Void
    private let readData: @Sendable (URL) throws -> Data
    private let writeData: @Sendable (Data, URL) throws -> Void
    private var current: StoredRelease?
    private var currentBytes: Data?
    private var previous: StoredRelease?
    private var didLoad = false

    init(root: URL, currentName: String, previousName: String,
         revisionPolicy: RevisionPolicy, strictRevisionContent: Bool = false,
         rejectLowerRevision: Bool = false,
         validateRecovery: Bool = false,
         fallback: StoredRelease? = nil,
         revision: @escaping @Sendable (Release) -> Int,
         encode: @escaping @Sendable (Envelope) throws -> Data,
         sameRevisionContent: @escaping @Sendable (StoredRelease, StoredRelease) -> Bool = { $0.envelope == $1.envelope },
         validateTransition: @escaping @Sendable (StoredRelease?, StoredRelease) throws -> Void = { _, _ in },
         validateRecoveryTransition: (@Sendable (StoredRelease?, StoredRelease) throws -> Void)? = nil,
         readData: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) },
         writeData: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.root = root; self.currentName = currentName; self.previousName = previousName
        self.revisionPolicy = revisionPolicy; self.strictRevisionContent = strictRevisionContent
        self.rejectLowerRevision = rejectLowerRevision
        self.validateRecovery = validateRecovery
        self.fallback = fallback; self.revision = revision; self.encode = encode
        self.sameRevisionContent = sameRevisionContent
        self.validateTransition = validateTransition; self.readData = readData; self.writeData = writeData
        self.validateRecoveryTransition = validateRecoveryTransition ?? validateTransition
    }

    var activeRelease: StoredRelease? { current ?? previous ?? fallback }
    var activeRevision: Int? { activeRelease.map { revision($0.release) } }
    var activeRegistry: Registry? { activeRelease?.registry }
    var currentSlotRelease: StoredRelease? { current }
    var previousSlotRelease: StoredRelease? { previous }

    func load(decodeAndVerify: @Sendable (Data) throws -> StoredRelease,
              rejectedSlot: @Sendable (String) -> Void = { _ in }) {
        guard !didLoad else { return }
        didLoad = true
        func read(_ slot: Slot) -> (StoredRelease, Data)? {
            let file = url(slot)
            do {
                let bytes = try readData(file)
                return (try decodeAndVerify(bytes), bytes)
            } catch {
                if FileManager.default.fileExists(atPath: file.path) { rejectedSlot(file.lastPathComponent) }
                return nil
            }
        }
        if validateRecovery {
            // Opt-in domains protect a recovered head against the independently
            // verified predecessor (or seed), including revision and UUID rules.
            func accepts(_ loaded: StoredRelease, after prior: StoredRelease?, slot: Slot) -> Bool {
                do {
                    if let prior {
                        let nextRevision = revision(loaded.release), priorRevision = revision(prior.release)
                        guard nextRevision >= priorRevision else { throw SignedCatalogStoreError.revisionRollback }
                        if nextRevision == priorRevision {
                            guard sameRevisionContent(loaded, prior) else { throw SignedCatalogStoreError.revisionCollision }
                        } else { try validateRecoveryTransition(prior, loaded) }
                    }
                    return true
                } catch { rejectedSlot(url(slot).lastPathComponent); return false }
            }
            if let loaded = read(.previous), accepts(loaded.0, after: fallback, slot: .previous) { previous = loaded.0 }
            if let loaded = read(.current), accepts(loaded.0, after: previous ?? fallback, slot: .current) {
                current = loaded.0; currentBytes = loaded.1
            }
        } else if let loaded = read(.current) {
            current = loaded.0; currentBytes = loaded.1
        } else {
            previous = read(.previous)?.0
        }
    }

    func activate(
        _ next: StoredRelease,
        commit: @Sendable (_ persist: () throws -> Void) throws -> Void = { try $0() },
        canRetainCurrent: @Sendable (Release) -> Bool = { _ in true }
    ) throws -> SignedCatalogActivationResult {
        let comparison = revisionPolicy == .currentSlot ? current : activeRelease
        let previousRevision = comparison.map { revision($0.release) }
        let nextRevision = revision(next.release)
        if let previousRevision, nextRevision <= previousRevision {
            if rejectLowerRevision && nextRevision < previousRevision { throw SignedCatalogStoreError.revisionRollback }
            if strictRevisionContent, nextRevision == previousRevision, let comparison,
               !sameRevisionContent(comparison, next) {
                throw SignedCatalogStoreError.revisionCollision
            }
            return .alreadyCurrent
        }
        // Runs inside this actor's non-suspending transaction. A concurrent
        // activation cannot validate corrections against a stale predecessor.
        try validateTransition(activeRelease, next)
        let nextBytes = try encode(next.envelope)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let currentURL = url(.current)
        let previousURL = url(.previous)
        let retainCurrent = current.map { canRetainCurrent($0.release) } ?? false
        let priorPrevious = previous
        let priorPreviousBytes = retainCurrent ? (try? readData(previousURL)) : nil
        var didPersistPrevious = false
        var didPersistCurrent = false
        do {
            try commit {
                if retainCurrent, let current, let currentBytes {
                    // Keep a verified predecessor even if the current file has
                    // been damaged by an external cache operation.
                    try writeConfirmingCommit(currentBytes, to: previousURL)
                    previous = current
                    didPersistPrevious = true
                }
                try writeConfirmingCommit(nextBytes, to: currentURL)
                didPersistCurrent = true
            }
        } catch {
            // Best-effort restore of both slots. The commit failure is the
            // actionable error, so a restore failure never replaces it.
            if didPersistCurrent {
                if let currentBytes {
                    try? writeConfirmingCommit(currentBytes, to: currentURL)
                } else {
                    try? FileManager.default.removeItem(at: currentURL)
                }
            }
            // With no earlier backup on disk, keep the one just written: a
            // failed current write may have damaged current.json, and this
            // verified copy is then the only recovery point.
            if didPersistPrevious, let priorPreviousBytes {
                try? writeConfirmingCommit(priorPreviousBytes, to: previousURL)
                previous = priorPrevious
            }
            throw error
        }
        current = next; currentBytes = nextBytes
        return .activated(revision: nextRevision, previousRevision: previousRevision)
    }

    func diskUsageBytes() -> Int {
        [Slot.current, .previous].reduce(0) { result, slot in
            let attributes = try? FileManager.default.attributesOfItem(atPath: url(slot).path)
            return result + ((attributes?[.size] as? NSNumber)?.intValue ?? 0)
        }
    }
    func slotFileExists(_ slot: Slot) -> Bool { FileManager.default.fileExists(atPath: url(slot).path) }

    #if DEBUG
    func reset() {
        current = nil; currentBytes = nil; previous = nil; didLoad = false
        for slot in [Slot.current, .previous] { try? FileManager.default.removeItem(at: url(slot)) }
    }
    #endif

    private func url(_ slot: Slot) -> URL {
        root.appendingPathComponent(slot == .current ? currentName : previousName)
    }
    private func writeConfirmingCommit(_ bytes: Data, to url: URL) throws {
        do { try writeData(bytes, url) }
        catch {
            // A writer that committed then reported an error is reconciled
            // only through exact persisted bytes, never by assuming success.
            guard (try? readData(url)) == bytes else { throw error }
        }
    }
}
