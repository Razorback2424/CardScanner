import Foundation
import OnePieceCatalogCore

enum OnePieceLanguageConfirmation: Sendable { case unconfirmed, userConfirmedEnglish }

extension ScanIdentifier {
    var needsOnePieceEnglishConfirmation: Bool {
        game == .onePiece && namespace == "numbered-card" &&
            !(fields.contains(.init(key: "language", value: "en")) &&
              fields.contains(.init(key: "languageConfirmation", value: "user-confirmed")))
    }

    func confirmingOnePieceEnglish() throws -> Self {
        guard game == .onePiece, namespace == "numbered-card",
              fields.first(where: { $0.key == "language" }).map({ ["unknown", "en"].contains($0.value) }) ?? true,
              fields.first(where: { $0.key == "languageConfirmation" })
                  .map({ ["unconfirmed", "user-confirmed"].contains($0.value) }) ?? true else {
            throw CatalogLookupError.invalidAdapterOutcome
        }
        return try .init(game: game, namespace: namespace,
            fields: fields.filter { $0.key != "language" && $0.key != "languageConfirmation" } +
                [.init(key: "language", value: "en"), .init(key: "languageConfirmation", value: "user-confirmed")],
            displayIdentifier: displayIdentifier, suppressionIdentity: suppressionIdentity,
            catalogGeneration: catalogGeneration)
    }
}

struct OnePieceScanProfile: Sendable {
    let generation: String
    let customWords: [String]
    private let expression: NSRegularExpression
    /// Prefixes by look-alike shape, so `OPO1` and `0P0I` still read as `OP01`.
    private let prefixesByShape: [String: [String]]
    private let languageConfirmation: OnePieceLanguageConfirmation

    init(registry: OnePieceCatalogRegistry, languageConfirmation: OnePieceLanguageConfirmation = .unconfirmed) {
        generation = registry.generation
        customWords = registry.recognitionPrefixes
        self.languageConfirmation = languageConfirmation
        prefixesByShape = Dictionary(grouping: customWords, by: ScanText.codeShape)
        let glyphs: [Character: String] = ["0": "[0O]", "1": "[1IL]", "5": "[5S]", "8": "[8B]", "2": "[2Z]"]
        let prefixes = prefixesByShape.keys.sorted { ($1.count, $0) < ($0.count, $1) }.map { shape in
            let pattern = shape.map { glyphs[$0] ?? NSRegularExpression.escapedPattern(for: String($0)) }
            // Vision can put a space before the two-digit series (`ST 18`).
            return pattern.count > 2
                ? pattern.dropLast(2).joined() + "[\\t ]?" + pattern.suffix(2).joined()
                : pattern.joined()
        }.joined(separator: "|")
        // The hyphen can read as a colon, and the rarity printed beside the
        // number can be glued to it (`ST17-003E`); only another digit cannot.
        expression = try! NSRegularExpression(pattern: prefixes.isEmpty ? "(?!)" :
            "(?<![A-Z0-9])(" + prefixes + ")[\\t ]*[-‐‑–—:][\\t ]*([0-9OIL]{3})(?![0-9])")
    }

    func identify(_ lines: [RecognizedLine]) -> GameRecognitionOutcome {
        var found: Set<String> = []
        for line in lines {
            // Production observations are already restricted to the footer ROI.
            // Reject invalid/out-of-band geometry; text-only tests use nil.
            if let bounds = line.boundingBox {
                guard bounds.minX.isFinite, bounds.minY.isFinite, bounds.width.isFinite, bounds.height.isFinite,
                      bounds.width > 0, bounds.height > 0,
                      CGRect(x: 0, y: 0, width: 1, height: 1).contains(bounds) else { continue }
            }
            let text = line.text.uppercased()
            let nsText = text as NSString
            for match in expression.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
                let printed = nsText.substring(with: match.range(at: 1))
                    .filter { !$0.isWhitespace }
                let known = prefixesByShape[ScanText.codeShape(printed)] ?? []
                guard let prefix = known.contains(printed) ? printed : known.count == 1 ? known[0] : nil else { continue }
                let numeric = nsText.substring(with: match.range(at: 2))
                    .replacingOccurrences(of: "O", with: "0")
                    .replacingOccurrences(of: "I", with: "1")
                    .replacingOccurrences(of: "L", with: "1")
                let number = "\(prefix)-\(numeric)"
                // Catalog coverage is a later stage. An uncataloged number in
                // a supported series still counts toward frame ambiguity and
                // can be retained as an incomplete, recoverable scan.
                found.insert(number)
            }
        }
        guard found.count <= 1 else { return .ambiguous }
        guard let number = found.first else { return .nothing }
        let confirmed = languageConfirmation == .userConfirmedEnglish
        guard let identifier = try? ScanIdentifier(
            game: .onePiece, namespace: "numbered-card",
            fields: [.init(key: "number", value: number),
                     .init(key: "language", value: confirmed ? "en" : "unknown"),
                     .init(key: "languageConfirmation", value: confirmed ? "user-confirmed" : "unconfirmed")],
            displayIdentifier: number, suppressionIdentity: "number:\(number)", catalogGeneration: generation
        ) else { return .nothing }
        return .identified(ScanSubject(identifier: identifier))
    }
}
