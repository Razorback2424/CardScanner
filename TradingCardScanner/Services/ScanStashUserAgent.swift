import Foundation

/// The `User-Agent` the app sends to card-data and price providers.
/// Scryfall asks for an agent that is accurate to the app making the request,
/// so it names ScanStash, the installed version and build, and the website.
enum ScanStashUserAgent {
    static let website = "https://scan-stash.com"

    static let value = make(info: Bundle.main.infoDictionary ?? [:])

    static func make(info: [String: Any]) -> String {
        let version = (info["CFBundleShortVersionString"] as? String).flatMap(nonEmpty) ?? "unknown"
        let build = (info["CFBundleVersion"] as? String).flatMap(nonEmpty)
        let buildPart = build.map { "build \($0); " } ?? ""
        return "ScanStash/\(version) (\(buildPart)iOS; +\(website))"
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
