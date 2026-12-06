import Foundation

enum MagicCatalogRolloutMode: String, Equatable, Sendable {
    case legacyLive = "legacy-live"
    case remoteValidationOnly = "remote-validation-only"
    case remoteAuthority = "remote-authority"

    static let infoPlistKey = "MAGIC_CATALOG_ROLLOUT_MODE"

    static var configured: Self {
        from(rawValue: Bundle.main.object(forInfoDictionaryKey: infoPlistKey) as? String)
    }

    static func from(rawValue: String?) -> Self {
        guard let rawValue else { return .legacyLive }
        let normalized = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        return Self(rawValue: normalized) ?? .legacyLive
    }
}

enum MagicCatalogParitySurface: String, CaseIterable, Sendable {
    case scanner
    case browse
    case routing
    case cardPages = "card-pages"
    case search
    case scanResolution = "scan-resolution"
}

struct MagicCatalogParityMismatch: Equatable, Sendable {
    let surface: MagicCatalogParitySurface
    let details: String
}

/// Shadow-mode agreement between the local catalog and live Scryfall, counted
/// per surface so the cutover review sees how often they disagreed, not only
/// the latest disagreement.
struct MagicCatalogParityLedger: Equatable, Sendable {
    struct Surface: Equatable, Sendable {
        var comparisons = 0
        var mismatches = 0
        /// Distinct recent details, oldest first.
        var recentExamples: [String] = []
    }

    static let exampleLimit = 8
    static let exampleLength = 240

    private(set) var surfaces: [MagicCatalogParitySurface: Surface] = [:]

    subscript(surface: MagicCatalogParitySurface) -> Surface { surfaces[surface] ?? Surface() }

    var totalMismatches: Int { surfaces.values.reduce(0) { $0 + $1.mismatches } }

    /// Counts one comparison for each surface in `compared`. A mismatch for a
    /// surface that was not compared is ignored.
    mutating func record(_ mismatches: [MagicCatalogParityMismatch], comparing compared: Set<MagicCatalogParitySurface>) {
        for surface in compared {
            var entry = self[surface]
            entry.comparisons += 1
            for mismatch in mismatches where mismatch.surface == surface {
                entry.mismatches += 1
                let example = String(mismatch.details.prefix(Self.exampleLength))
                entry.recentExamples.removeAll { $0 == example }
                entry.recentExamples.append(example)
            }
            entry.recentExamples = Array(entry.recentExamples.suffix(Self.exampleLimit))
            surfaces[surface] = entry
        }
    }
}

/// Redacted Magic shadow-mode parity summary included in the Settings
/// diagnostics export (Stage 4, PR 4.10). Contains only per-surface counts,
/// catalog metadata, and bounded set/printing mismatch examples — never search
/// queries or user collection data.
struct MagicCatalogShadowDiagnostics: Codable, Equatable, Sendable {
    struct SurfaceCount: Codable, Equatable, Sendable {
        var comparisons: Int
        var mismatches: Int
        var recentExamples: [String]
    }

    var rolloutMode: String
    var localShadowConfigured: Bool
    var localCatalogRevision: Int?
    var totalMismatches: Int
    var surfaces: [String: SurfaceCount]
}
