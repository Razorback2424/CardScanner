import Foundation

/// The label evidence read from a graded slab.
///
/// This is deliberately evidence rather than card identity. The card's own
/// footer still has to resolve through the normal catalog path before a scan
/// can be committed. Keeping the two pieces separate also lets an unreadable
/// label degrade to the existing raw-card scanner behavior.
struct GradedSlabEvidence: Equatable, Hashable, Sendable, Codable {
    let company: GradingCompany
    let grade: CardGrade
    let certificationNumber: String?
    let labelCardText: [String]
    /// Optional physical evidence read from leftover label text. Slab
    /// identity does not depend on either field.
    let printedFinish: PhysicalVariant?
    let printedPrintRun: PokemonPrintRun?

    init(
        company: GradingCompany,
        grade: CardGrade,
        certificationNumber: String?,
        labelCardText: [String],
        printedFinish: PhysicalVariant? = nil,
        printedPrintRun: PokemonPrintRun? = nil
    ) {
        self.company = company
        self.grade = grade
        self.certificationNumber = certificationNumber
        self.labelCardText = labelCardText
        self.printedFinish = printedFinish
        self.printedPrintRun = printedPrintRun
    }

    /// Stable enough to carry through confirmation and suppression, while
    /// retaining the distinction between an unread certificate and a known
    /// certificate.
    var suppressionFragment: String {
        [
            company.rawValue,
            grade.identityFragment,
            "cert=\(certificationNumber ?? "?")"
        ].joined(separator: "|")
    }

    /// An unread value or certificate cannot establish a different physical
    /// slab. Known conflicting values remain distinct, especially two known
    /// certificates for otherwise identical copies.
    func matchesKnownIdentity(of other: GradedSlabEvidence) -> Bool {
        company == other.company
            && grade.label == other.grade.label
            && grade.qualifier == other.grade.qualifier
            && (grade.value == nil || other.grade.value == nil || grade.value == other.grade.value)
            && (certificationNumber == nil || other.certificationNumber == nil
                || certificationNumber == other.certificationNumber)
    }
}

/// Whether a printed number normally appears before or after the grade word.
/// It is a tie-breaker only; both forms are accepted by the parser.
enum GradingNumberPosition: Sendable {
    case beforeWord
    case afterWord
}

private struct GradedGradeWord: Sendable {
    let tokens: [String]
    let label: String
    let numericRange: ClosedRange<Double>?

    init(_ tokens: [String], label: String, grades: ClosedRange<Double>? = nil) {
        self.tokens = tokens
        self.label = label
        self.numericRange = grades
    }
}

/// The small amount of per-grader knowledge the OCR parser needs.
///
/// The table is intentionally data, not a switch tree. Adding a new label
/// spelling should not change the parsing algorithm or create a new path that
/// can accidentally outrank an existing grader.
private struct GradingLabelSpec: Sendable {
    let company: GradingCompany
    let companyTokens: [[String]]
    let gradeWords: [GradedGradeWord]
    /// A bare number in these labels is usually the card's collector number.
    /// TAG is the deliberate exception because its label may expose only a
    /// numeric grade.
    let requiresGradeWord: Bool
    let numberPosition: GradingNumberPosition
    let certDigits: ClosedRange<Int>
    let qualifierTokens: [String]
}

enum GradedLabelParser {
    private struct LabelToken: Hashable, Sendable {
        let text: String
        let slashAdjacent: Bool
        let hashPrefixed: Bool
    }

    private struct TokenPosition: Hashable, Sendable {
        let lineIndex: Int
        let tokenIndex: Int
    }

    private struct LocatedToken: Hashable, Sendable {
        let token: LabelToken
        let position: TokenPosition
    }

    private struct LocatedPhrase: Hashable, Sendable {
        let lineIndex: Int
        let startTokenIndex: Int
        let endLineIndex: Int
        let endTokenIndex: Int
        let tokenPositions: [TokenPosition]

        var position: TokenPosition {
            TokenPosition(lineIndex: lineIndex, tokenIndex: startTokenIndex)
        }

        init(lineIndex: Int, startTokenIndex: Int, endTokenIndex: Int) {
            self.lineIndex = lineIndex
            self.startTokenIndex = startTokenIndex
            self.endLineIndex = lineIndex
            self.endTokenIndex = endTokenIndex
            self.tokenPositions = (startTokenIndex...endTokenIndex).map {
                TokenPosition(lineIndex: lineIndex, tokenIndex: $0)
            }
        }

        init(
            lineIndex: Int,
            startTokenIndex: Int,
            endLineIndex: Int,
            endTokenIndex: Int,
            tokenPositions: [TokenPosition]
        ) {
            self.lineIndex = lineIndex
            self.startTokenIndex = startTokenIndex
            self.endLineIndex = endLineIndex
            self.endTokenIndex = endTokenIndex
            self.tokenPositions = tokenPositions
        }
    }

    private struct ParsedLine: Sendable {
        let original: String
        let tokens: [LabelToken]
        let boundingBox: CGRect?
    }

    /// Grades 8.5 and below mean the same thing at every grader on this scale,
    /// printed either abbreviated or spelled out.
    private static let ordinaryGradeWords: [GradedGradeWord] = [
        GradedGradeWord(["NM", "MT"], label: "NM-MT", grades: 8...8.5),
        GradedGradeWord(["NEAR", "MINT"], label: "NM", grades: 7...7.5),
        GradedGradeWord(["NM"], label: "NM", grades: 7...7.5),
        GradedGradeWord(["EX", "MT"], label: "EX-MT", grades: 6...6.5),
        GradedGradeWord(["EX", "NM"], label: "EX/NM", grades: 6...6.5),
        GradedGradeWord(["EXCELLENT"], label: "EX", grades: 5...5.5),
        GradedGradeWord(["EX"], label: "EX", grades: 5...5.5),
        GradedGradeWord(["VG", "EX"], label: "VG-EX", grades: 4...4.5),
        GradedGradeWord(["VERY", "GOOD"], label: "VG", grades: 3...3.5),
        GradedGradeWord(["VG"], label: "VG", grades: 3...3.5),
        GradedGradeWord(["GOOD"], label: "Good", grades: 2...2.5),
        GradedGradeWord(["FAIR"], label: "Fair", grades: 1.5...1.5),
        GradedGradeWord(["FR"], label: "Fair", grades: 1.5...1.5),
        GradedGradeWord(["POOR"], label: "Poor", grades: 1...1),
        GradedGradeWord(["PR"], label: "PR", grades: 1...1)
    ]

    /// Single words that also occur in card names and set text, so they count
    /// as a grade only beside a grade number.
    private static let ambiguousNameTokens: Set<String> = [
        "EX", "NM", "VG", "EXCELLENT", "GOOD", "FAIR", "FR", "POOR", "PR", "PERFECT"
    ]

    /// Longest grade phrases come first. This prevents `GEM MINT` from being
    /// reduced to the shorter `MINT` match when both are present.
    private static let specs: [GradingLabelSpec] = [
        GradingLabelSpec(
            company: .psa,
            companyTokens: [["PSA"], ["PROFESSIONAL", "SPORTS", "AUTHENTICATOR"]],
            gradeWords: [
                GradedGradeWord(["AUTHENTIC"], label: "Authentic"),
                GradedGradeWord(["GEM", "MT"], label: "Gem Mint", grades: 10...10),
                GradedGradeWord(["MINT"], label: "Mint", grades: 9...9)
            ] + ordinaryGradeWords,
            requiresGradeWord: true,
            numberPosition: .afterWord,
            certDigits: 8...9,
            qualifierTokens: ["OC", "ST", "MK", "PD", "MC"]
        ),
        GradingLabelSpec(
            company: .bgs,
            companyTokens: [["BGS"], ["BECKETT"]],
            gradeWords: [
                GradedGradeWord(["BLACK", "LABEL"], label: "Black Label", grades: 10...10),
                GradedGradeWord(["GEM", "MINT"], label: "Gem Mint", grades: 9.5...9.5),
                GradedGradeWord(["GEM", "MT"], label: "Gem Mint", grades: 9.5...9.5),
                GradedGradeWord(["PRISTINE"], label: "Pristine", grades: 10...10),
                GradedGradeWord(["MINT"], label: "Mint", grades: 9...9)
            ] + ordinaryGradeWords,
            requiresGradeWord: true,
            numberPosition: .beforeWord,
            certDigits: 10...10,
            qualifierTokens: []
        ),
        GradingLabelSpec(
            company: .cgc,
            companyTokens: [["CGC"], ["CERTIFIED", "GUARANTY", "COMPANY"]],
            gradeWords: [
                GradedGradeWord(["AUTHENTIC", "ALTERED"], label: "Authentic Altered"),
                GradedGradeWord(["AUTHENTIC"], label: "Authentic"),
                GradedGradeWord(["PERFECT"], label: "Perfect", grades: 10...10),
                GradedGradeWord(["PRISTINE"], label: "Pristine", grades: 10...10),
                // Both the older blue 9.5 and current 10 say Gem Mint.
                GradedGradeWord(["GEM", "MINT"], label: "Gem Mint", grades: 9.5...10),
                GradedGradeWord(["NM", "MINT"], label: "NM/Mint", grades: 8...8.5),
                GradedGradeWord(["MINT+"], label: "Mint+", grades: 9.5...9.5),
                GradedGradeWord(["MINT"], label: "Mint", grades: 9...9)
            ] + ordinaryGradeWords,
            requiresGradeWord: true,
            numberPosition: .afterWord,
            certDigits: 9...10,
            qualifierTokens: []
        ),
        GradingLabelSpec(
            company: .sgc,
            companyTokens: [["SGC"], ["SPORTSCARD", "GUARANTY"]],
            gradeWords: [
                GradedGradeWord(["AUTHENTIC"], label: "Authentic"),
                GradedGradeWord(["PRISTINE"], label: "Pristine", grades: 10...10),
                GradedGradeWord(["GEM"], label: "Gem", grades: 10...10),
                GradedGradeWord(["MT+"], label: "MT+", grades: 9.5...9.5),
                GradedGradeWord(["MT"], label: "MT", grades: 9...9),
                GradedGradeWord(["MINT"], label: "Mint", grades: 9...9.5)
            ] + ordinaryGradeWords,
            requiresGradeWord: true,
            numberPosition: .beforeWord,
            certDigits: 9...10,
            qualifierTokens: []
        ),
        GradingLabelSpec(
            company: .bccg,
            companyTokens: [["BCCG"]],
            gradeWords: [
                GradedGradeWord(["NEAR", "MINT"], label: "NM", grades: 9...9),
                GradedGradeWord(["MINT"], label: "Mint", grades: 10...10),
                GradedGradeWord(["NM", "MT"], label: "NM-MT", grades: 9...9),
                GradedGradeWord(["NM"], label: "NM", grades: 9...9)
            ],
            requiresGradeWord: true,
            numberPosition: .beforeWord,
            certDigits: 9...10,
            qualifierTokens: []
        ),
        GradingLabelSpec(
            company: .bvg,
            companyTokens: [["BVG"]],
            gradeWords: [
                GradedGradeWord(["PRISTINE"], label: "Pristine", grades: 10...10),
                GradedGradeWord(["GEM", "MINT"], label: "Gem Mint", grades: 9.5...9.5),
                GradedGradeWord(["MINT"], label: "Mint", grades: 9...9)
            ] + ordinaryGradeWords,
            requiresGradeWord: true,
            numberPosition: .beforeWord,
            certDigits: 9...10,
            qualifierTokens: []
        ),
        GradingLabelSpec(
            company: .tag,
            companyTokens: [["TAG"]],
            gradeWords: [
                GradedGradeWord(["PRISTINE"], label: "Pristine", grades: 10...10)
            ],
            requiresGradeWord: false,
            numberPosition: .beforeWord,
            // TAG's certificate format has changed across label revisions. A
            // broad range is intentional until device captures calibrate it.
            certDigits: 6...12,
            qualifierTokens: []
        )
    ]

    /// Vocabulary passed to Vision for the low-frequency label request. The
    /// parser remains authoritative; these words only make the OCR candidate
    /// list less likely to lose short grader tokens such as `PSA` or `TAG`.
    static var visionCustomWords: [String] {
        let graderWords = specs.flatMap { spec in
            spec.companyTokens.flatMap { $0 } + spec.gradeWords.flatMap { $0.tokens }
        }
        return (graderWords + [
            "HOLO", "HOLOFOIL", "REVERSE", "REV", "1ST", "FIRST",
            "EDITION", "SHADOWLESS", "UNLIMITED"
        ]).uniqued()
    }

    /// Bootstrap-only evidence for the provisional camera guide. A company
    /// match is intentionally weaker than a parsed slab and never activates
    /// slab identity on its own.
    static func company(in lines: [RecognizedLine]) -> GradingCompany? {
        let parsedLines = lines.compactMap { line -> ParsedLine? in
            let original = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !original.isEmpty else { return nil }
            return ParsedLine(original: original, tokens: tokenize(original), boundingBox: line.boundingBox)
        }
        let matches = specs.compactMap { spec -> GradingCompany? in
            companyMatches(spec, in: parsedLines).isEmpty ? nil : spec.company
        }
        let companies = Set(matches)
        return companies.count == 1 ? companies.first : nil
    }

    /// Parses a label band conservatively. A company by itself is never enough
    /// to claim a slab, and evidence from two different graders is rejected as
    /// ambiguous rather than ranked.
    static func parse(_ lines: [RecognizedLine]) -> GradedSlabEvidence? {
        let parsedLines = lines.compactMap { line -> ParsedLine? in
            let original = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !original.isEmpty else { return nil }
            return ParsedLine(original: original, tokens: tokenize(original), boundingBox: line.boundingBox)
        }
        guard !parsedLines.isEmpty else { return nil }

        let companySpecMatches = specs.compactMap { spec -> (GradingLabelSpec, [LocatedPhrase])? in
            let matches = companyMatches(spec, in: parsedLines)
            return matches.isEmpty ? nil : (spec, matches)
        }
        let companies = Set(companySpecMatches.map { $0.0.company })
        let spec: GradingLabelSpec
        let companyLocations: [LocatedPhrase]
        if companies.count == 1, let match = companySpecMatches.first {
            spec = match.0
            companyLocations = match.1
        } else if companies.isEmpty,
                  let psaSpec = specs.first(where: { $0.company == .psa }),
                  let inferredPSAAnchor = inferredModernPSAAnchor(in: parsedLines) {
            // Modern PSA logos are often read as "PA" or skipped entirely.
            // Only infer PSA from the structured modern label layout when
            // geometry ties a right-column grade to its number and cert.
            spec = psaSpec
            companyLocations = [inferredPSAAnchor]
        } else {
            return nil
        }

        // OCR may drop a printed plus. Keep valid half grades with the base
        // word, but an explicit plus must agree with the upper half-step.
        let gradeWords = spec.gradeWords.flatMap { word -> [GradedGradeWord] in
            guard let range = word.numericRange,
                  range.lowerBound.rounded() == range.lowerBound,
                  range.upperBound == range.lowerBound + 0.5 else { return [word] }
            var plusTokens = word.tokens
            plusTokens[plusTokens.count - 1] += "+"
            return [word, GradedGradeWord(plusTokens, label: word.label,
                                         grades: range.upperBound...range.upperBound)]
        }
        let wordMatches = gradeWords.enumerated().flatMap { wordIndex, word in
            phraseMatches([word.tokens], in: parsedLines).map {
                (wordIndex: wordIndex, word: word, location: $0)
            }
        }
        let nearbyWordMatches = wordMatches.filter {
            (spec.company == .psa
                ? isPSAGradeWord($0.location, companyLocations: companyLocations, in: parsedLines)
                : isNear($0.location, companyLocations))
                || (spec.company == .cgc
                    && isCGCGradeWord($0.location, companyLocations: companyLocations, in: parsedLines))
        }

        let numericCandidates = locatedTokens(in: parsedLines).compactMap { located -> (LocatedToken, String, Double)? in
            guard let number = gradeNumber(located.token),
                  !isSubgradeValue(located.position, in: parsedLines),
                  (isNear(located.position, companyLocations)
                    || (spec.company == .psa && nearbyWordMatches.contains {
                        isPSANumber(located.position, near: $0.location, in: parsedLines)
                    })
                    || (spec.company == .cgc && nearbyWordMatches.contains {
                        isCGCNumber(located.position, near: $0.location, in: parsedLines)
                    }))
            else { return nil }
            return (located, number.text, number.value)
        }

        let selectedWord = nearbyWordMatches.sorted { lhs, rhs in
            // A numbered grade outranks "Authentic", which a label can also
            // print about the card or its autograph.
            if (lhs.word.numericRange == nil) != (rhs.word.numericRange == nil) {
                return lhs.word.numericRange != nil
            }
            let lhsHasAdjacentNumber = numericCandidates.contains {
                gradeNumberBelongsToWord(
                    $0.0.position, word: lhs.location, spec: spec, in: parsedLines
                )
            }
            let rhsHasAdjacentNumber = numericCandidates.contains {
                gradeNumberBelongsToWord(
                    $0.0.position, word: rhs.location, spec: spec, in: parsedLines
                )
            }
            if lhsHasAdjacentNumber != rhsHasAdjacentNumber {
                return lhsHasAdjacentNumber
            }
            if lhs.word.tokens.count != rhs.word.tokens.count {
                return lhs.word.tokens.count > rhs.word.tokens.count
            }
            if spec.company == .cgc,
               let lhsBox = boundingBox(for: lhs.location, in: parsedLines),
               let rhsBox = boundingBox(for: rhs.location, in: parsedLines),
               lhsBox.midX != rhsBox.midX {
                return lhsBox.midX > rhsBox.midX
            }
            return proximity(lhs.location, to: companyLocations)
                < proximity(rhs.location, to: companyLocations)
        }.first { match in
            let isAmbiguousNameToken = match.word.tokens.count == 1
                && ambiguousNameTokens.contains(match.word.tokens[0])
            return !isAmbiguousNameToken || numericCandidates.contains {
                gradeNumberBelongsToWord(
                    $0.0.position, word: match.location, spec: spec, in: parsedLines
                )
            }
        }
        let gradeNumberCandidates = numericCandidates.filter { candidate in
            if let selectedWord {
                switch spec.company {
                case .cgc:
                    return isCGCNumber(candidate.0.position, near: selectedWord.location, in: parsedLines)
                case .psa:
                    return isPSANumber(candidate.0.position, near: selectedWord.location, in: parsedLines)
                default:
                    return isNear(selectedWord.location, candidate.0.position)
                }
            }
            return true
        }

        // "Authentic" is a complete nonnumeric grade, so a number near it is
        // something else on the label.
        let isAuthentic = selectedWord.map { $0.word.numericRange == nil } ?? false
        let selectedNumber = isAuthentic ? nil : gradeNumberCandidates.sorted { lhs, rhs in
            gradeNumberScore(
                lhs.0, companyLocations: companyLocations,
                wordLocation: selectedWord?.location, spec: spec, in: parsedLines
            ) < gradeNumberScore(
                rhs.0, companyLocations: companyLocations,
                wordLocation: selectedWord?.location, spec: spec, in: parsedLines
            )
        }.first

        guard selectedWord != nil || selectedNumber != nil else { return nil }
        guard !spec.requiresGradeWord || selectedWord != nil else { return nil }
        // Other supported grade words need their printed number before they can identify or price a
        // slab; glare over that number must not save an incomplete grade.
        guard selectedNumber != nil || isAuthentic else { return nil }
        // Reject contradictory evidence after selection. Filtering numbers by
        // the word first could silently substitute a collector/subgrade value.
        if let range = selectedWord?.word.numericRange,
           let selectedNumber, !range.contains(selectedNumber.2) {
            return nil
        }

        let qualifiers = locatedTokens(in: parsedLines)
            .filter { located in
                spec.qualifierTokens.contains(located.token.text)
                    && isNear(located.position, companyLocations)
            }
            .map(\.token.text)
            .uniqued()
        let qualifier = qualifiers.count == 1 ? qualifiers.first : nil

        let certificationCandidates = locatedTokens(in: parsedLines).compactMap { located -> String? in
            guard !located.token.slashAdjacent,
                  !located.token.hashPrefixed,
                  let digits = normalizedDigitString(located.token.text),
                  spec.certDigits.contains(digits.count),
                  !isGradeToken(located.token.text)
            else { return nil }
            return digits
        }
        let certificationValues = certificationCandidates.uniqued()
        let certificationNumber = certificationValues.count == 1 ? certificationValues.first : nil

        guard spec.company != .tag || certificationNumber != nil else { return nil }

        let recognizedPositions = recognizedTokenPositions(
            parsedLines: parsedLines,
            companyLocations: companyLocations,
            wordMatches: wordMatches,
            selectedWordLocation: selectedWord?.location,
            selectedNumber: selectedNumber?.0,
            qualifierTokens: spec.qualifierTokens,
            certificationCandidates: certificationCandidates
        )

        let labelCardText = parsedLines.enumerated().compactMap { lineIndex, line -> String? in
            let hasCardText = line.tokens.enumerated().contains { tokenIndex, token in
                let position = TokenPosition(lineIndex: lineIndex, tokenIndex: tokenIndex)
                return !recognizedPositions.contains(position)
                    && !labelOnlyTokens.contains(token.text)
            }
            return hasCardText ? line.original : nil
        }
        let printedEvidence = printedEvidence(from: labelCardText)

        return GradedSlabEvidence(
            company: spec.company,
            grade: CardGrade(
                value: selectedNumber.map { canonicalGradeValue($0.2) },
                label: selectedWord?.word.label,
                qualifier: qualifier
            ),
            certificationNumber: certificationNumber,
            labelCardText: labelCardText,
            printedFinish: printedEvidence.finish,
            printedPrintRun: printedEvidence.printRun
        )
    }

    private static func companyMatches(
        _ spec: GradingLabelSpec,
        in lines: [ParsedLine]
    ) -> [LocatedPhrase] {
        let matches = phraseMatches(spec.companyTokens, in: lines)
        if spec.company == .cgc {
            // The CGC wordmark can fuse with its left-side logo mark in OCR.
            let fusedLogoMatches = lines.enumerated().flatMap { lineIndex, line in
                line.tokens.enumerated().compactMap { tokenIndex, token -> LocatedPhrase? in
                    guard (4...5).contains(token.text.count), token.text.hasSuffix("CGC") else {
                        return nil
                    }
                    return LocatedPhrase(
                        lineIndex: lineIndex,
                        startTokenIndex: tokenIndex,
                        endTokenIndex: tokenIndex
                    )
                }
            }
            return (matches + fusedLogoMatches).uniqued()
        }
        guard spec.company == .tag else { return matches }

        let rawTagCardWords: Set<String> = ["TEAM", "BOLT", "ALL", "GX"]
        return matches.filter { match in
            let nextPosition: TokenPosition?
            if match.endTokenIndex + 1 < lines[match.endLineIndex].tokens.count {
                nextPosition = TokenPosition(
                    lineIndex: match.endLineIndex,
                    tokenIndex: match.endTokenIndex + 1
                )
            } else if match.endLineIndex + 1 < lines.count,
                      !lines[match.endLineIndex + 1].tokens.isEmpty {
                nextPosition = TokenPosition(lineIndex: match.endLineIndex + 1, tokenIndex: 0)
            } else {
                nextPosition = nil
            }
            guard let nextPosition else { return true }
            return !rawTagCardWords.contains(lines[nextPosition.lineIndex].tokens[nextPosition.tokenIndex].text)
        }
    }

    /// Modern PSA labels place card metadata in a left column and the collector
    /// number on the right above the grade, with the grade number and PSA cert
    /// below it. This layout-based fallback handles logo OCR failures
    /// without treating any generic grade word or bare number as PSA evidence.
    private static func inferredModernPSAAnchor(in lines: [ParsedLine]) -> LocatedPhrase? {
        guard let psaSpec = specs.first(where: { $0.company == .psa }) else { return nil }

        let hasLeftColumnMetadata = lines.contains { line in
            guard let box = line.boundingBox, box.midX < 0.55 else { return false }
            return line.tokens.count >= 2
        }
        let collectorNumberBoxes = lines.compactMap { line -> CGRect? in
            guard let box = line.boundingBox,
                  line.original.range(
                    of: #"#\s*[A-Z]{0,5}\d{1,4}[A-Z]?\b"#,
                    options: [.regularExpression, .caseInsensitive]
                  ) != nil
            else { return nil }
            return box
        }
        guard hasLeftColumnMetadata, !collectorNumberBoxes.isEmpty else { return nil }

        let tokens = locatedTokens(in: lines)
        let certs = tokens.filter { located in
            guard !located.token.slashAdjacent,
                  let digits = normalizedDigitString(located.token.text),
                  psaSpec.certDigits.contains(digits.count),
                  let box = lines[located.position.lineIndex].boundingBox
            else { return false }
            return box.midX >= 0.45
        }
        guard certs.count == 1 else { return nil }

        let gradeWords = removingContainedMatches(psaSpec.gradeWords.flatMap { word in
            phraseMatches([word.tokens], in: lines)
        }).filter { word in
            guard let wordBox = boundingBox(for: word, in: lines),
                  isPSARightColumn(wordBox),
                  let certBox = lines[certs[0].position.lineIndex].boundingBox
            else { return false }
            let collectorNumberIsAboveGrade = collectorNumberBoxes.contains { box in
                box.midX >= 0.55
                    && box.midY > wordBox.midY
                    && box.midY - wordBox.midY <= 0.30
                    && isPSARightColumnAligned(box.midX, with: wordBox)
            }
            return collectorNumberIsAboveGrade
                && isPSARightColumnAligned(certBox.midX, with: wordBox)
        }

        let gradeWordsWithNumbers = gradeWords.filter { word in
            tokens.contains { number in
                gradeNumber(number.token) != nil
                    && isPSANumber(number.position, near: word, in: lines)
            }
        }
        return gradeWordsWithNumbers.count == 1 ? gradeWordsWithNumbers.first : nil
    }

    private static func removingContainedMatches(_ matches: [LocatedPhrase]) -> [LocatedPhrase] {
        matches.filter { candidate in
            let candidatePositions = Set(candidate.tokenPositions)
            return !matches.contains { other in
                candidatePositions.count < other.tokenPositions.count
                    && candidatePositions.isSubset(of: Set(other.tokenPositions))
            }
        }
    }

    private static func boundingBox(for phrase: LocatedPhrase, in lines: [ParsedLine]) -> CGRect? {
        let boxes = (phrase.lineIndex...phrase.endLineIndex).compactMap { lines[$0].boundingBox }
        guard let first = boxes.first else { return nil }
        return boxes.dropFirst().reduce(first) { $0.union($1) }
    }

    /// Modern CGC labels put grade text in a separate right-hand column. OCR
    /// interleaves it with card text from the left, so line distance from the
    /// logo is not meaningful when Vision supplies geometry.
    private static func isCGCGradeWord(
        _ word: LocatedPhrase,
        companyLocations: [LocatedPhrase],
        in lines: [ParsedLine]
    ) -> Bool {
        if let box = boundingBox(for: word, in: lines) {
            return box.midX >= 0.55
        }
        return companyLocations.contains { lineDistance(word, $0) <= 6 }
    }

    /// Modern PSA grades occupy a separate right-hand column, so OCR line
    /// ordering cannot measure their distance from the logo reliably.
    private static func isPSAGradeWord(
        _ word: LocatedPhrase,
        companyLocations: [LocatedPhrase],
        in lines: [ParsedLine]
    ) -> Bool {
        if let box = boundingBox(for: word, in: lines) {
            return isPSARightColumn(box)
        }
        return companyLocations.contains { lineDistance(word, $0) <= 6 }
    }

    /// A merged left/right OCR row can center near the middle of the label
    /// even when its grade phrase extends into PSA's right-hand column.
    private static func isPSARightColumn(_ box: CGRect) -> Bool {
        box.midX >= 0.55 || (box.minX < 0.45 && box.maxX >= 0.75)
    }

    private static func isPSARightColumnAligned(_ x: CGFloat, with box: CGRect) -> Bool {
        if box.midX >= 0.55 {
            return abs(x - box.midX) <= 0.22
        }
        return box.minX < 0.45
            && box.maxX >= 0.75
            && x >= box.midX
            && x <= box.maxX + 0.05
    }

    private static func isPSANumber(
        _ number: TokenPosition,
        near word: LocatedPhrase,
        in lines: [ParsedLine]
    ) -> Bool {
        if let numberBox = lines[number.lineIndex].boundingBox,
           let wordBox = boundingBox(for: word, in: lines) {
            return isPSARightColumnAligned(numberBox.midX, with: wordBox)
                && numberBox.midY <= wordBox.midY + 0.02
                && abs(numberBox.midY - wordBox.midY) <= 0.30
        }
        return lineDistance(number, word) <= 3
    }

    private static func isCGCNumber(
        _ number: TokenPosition,
        near word: LocatedPhrase,
        in lines: [ParsedLine]
    ) -> Bool {
        if let numberBox = lines[number.lineIndex].boundingBox,
           let wordBox = boundingBox(for: word, in: lines) {
            return abs(numberBox.midX - wordBox.midX) <= 0.22
                && abs(numberBox.midY - wordBox.midY) <= 0.30
        }
        return lineDistance(number, word) <= 3
    }

    private static func gradeNumberBelongsToWord(
        _ number: TokenPosition,
        word: LocatedPhrase,
        spec: GradingLabelSpec,
        in lines: [ParsedLine]
    ) -> Bool {
        switch spec.company {
        case .cgc:
            return isCGCNumber(number, near: word, in: lines)
        case .psa:
            return isPSANumber(number, near: word, in: lines)
        default:
            break
        }
        return isGradeNumberAdjacent(number, to: word, position: spec.numberPosition, in: lines)
    }

    private static func gradeNumberScore(
        _ number: LocatedToken,
        companyLocations: [LocatedPhrase],
        wordLocation: LocatedPhrase?,
        spec: GradingLabelSpec,
        in lines: [ParsedLine]
    ) -> Int {
        if (spec.company == .cgc || spec.company == .psa), let wordLocation {
            if let numberBox = lines[number.position.lineIndex].boundingBox,
               let wordBox = boundingBox(for: wordLocation, in: lines) {
                return Int((abs(numberBox.midX - wordBox.midX) * 2
                    + abs(numberBox.midY - wordBox.midY)) * 1_000)
            }
            return lineDistance(number.position, wordLocation) * 20
                + abs(number.position.tokenIndex - wordLocation.startTokenIndex)
        }
        return numberScore(
            number,
            companyLocations: companyLocations,
            wordLocation: wordLocation,
            position: spec.numberPosition
        )
    }

    private static func isGradeNumberAdjacent(
        _ number: TokenPosition,
        to word: LocatedPhrase,
        position: GradingNumberPosition,
        in lines: [ParsedLine]
    ) -> Bool {
        let adjacent: TokenPosition?
        switch position {
        case .beforeWord:
            if word.startTokenIndex > 0 {
                adjacent = TokenPosition(lineIndex: word.lineIndex, tokenIndex: word.startTokenIndex - 1)
            } else if word.lineIndex > 0,
                      let lastIndex = lines[word.lineIndex - 1].tokens.indices.last {
                adjacent = TokenPosition(lineIndex: word.lineIndex - 1, tokenIndex: lastIndex)
            } else {
                adjacent = nil
            }
        case .afterWord:
            if word.endTokenIndex + 1 < lines[word.endLineIndex].tokens.count {
                adjacent = TokenPosition(lineIndex: word.endLineIndex, tokenIndex: word.endTokenIndex + 1)
            } else if word.endLineIndex + 1 < lines.count,
                      !lines[word.endLineIndex + 1].tokens.isEmpty {
                adjacent = TokenPosition(lineIndex: word.endLineIndex + 1, tokenIndex: 0)
            } else {
                adjacent = nil
            }
        }
        return adjacent == number
    }

    private static func printedEvidence(
        from lines: [String]
    ) -> (finish: PhysicalVariant?, printRun: PokemonPrintRun?) {
        // Keep phrases on their source line. Flattening all leftover text lets
        // unrelated label rows combine into a finish or print-run assertion.
        let tokenLines = lines.map { tokenize($0).map(\.text) }

        func contains(_ phrase: [String]) -> Bool {
            tokenLines.contains { tokens in
                guard !phrase.isEmpty, tokens.count >= phrase.count else { return false }
                return (0...(tokens.count - phrase.count)).contains { start in
                    Array(tokens[start..<(start + phrase.count)]) == phrase
                }
            }
        }

        // A negated phrase is not positive finish evidence. Leave the finish
        // unresolved so the catalog/user correction path, rather than a parser
        // guess, owns the answer.
        let negatesHolo = contains(["NON", "HOLO"])
            || contains(["NON", "HOLOFOIL"])
            || contains(["NON", "REVERSE", "HOLO"])
        let negatesFoil = contains(["NON", "FOIL"])

        let finish: PhysicalVariant?
        if !negatesHolo && !negatesFoil
            && (contains(["REVERSE", "HOLO"]) || contains(["REV", "HOLO"])) {
            finish = .reverse
        } else if !negatesHolo && !negatesFoil
                    && tokenLines.contains(where: { $0.contains("HOLO") || $0.contains("HOLOFOIL") }) {
            finish = .holo
        } else {
            finish = nil
        }

        let printRuns: [PokemonPrintRun] = [
            (contains(["1ST", "EDITION"]) || contains(["FIRST", "EDITION"])) ? .firstEdition : nil,
            tokenLines.contains(where: { $0.contains("SHADOWLESS") }) ? .shadowless : nil,
            tokenLines.contains(where: { $0.contains("UNLIMITED") }) ? .unlimited : nil
        ].compactMap { $0 }
        let printRun = Set(printRuns).count == 1 ? printRuns.first : nil
        return (finish, printRun)
    }

    private static let subgradeHeadings: Set<String> = [
        "CENTERING", "CORNERS", "EDGES", "SURFACE"
    ]

    private static let labelOnlyTokens: Set<String> = subgradeHeadings.union([
        "SUBGRADES",
        "FINAL", "GRADE", "REPORT", "QR"
    ])

    private static func isSubgradeValue(_ position: TokenPosition, in lines: [ParsedLine]) -> Bool {
        guard lines.indices.contains(position.lineIndex),
              lines[position.lineIndex].tokens.indices.contains(position.tokenIndex)
        else { return false }

        let numberLine = lines[position.lineIndex]
        if numberLine.tokens[..<position.tokenIndex].contains(where: { subgradeHeadings.contains($0.text) }) {
            return true
        }

        guard let numberBox = numberLine.boundingBox else { return false }
        return lines.contains { headingLine in
            guard headingLine.tokens.contains(where: { subgradeHeadings.contains($0.text) }),
                  let headingBox = headingLine.boundingBox else { return false }
            let verticalDistance = headingBox.midY - numberBox.midY
            return numberBox.midX >= headingBox.minX - 0.03
                && numberBox.midX <= headingBox.maxX + 0.03
                && verticalDistance > 0
                && verticalDistance <= 0.12
        }
    }

    private static func tokenize(_ text: String) -> [LabelToken] {
        var tokens: [LabelToken] = []
        var current = ""
        var slashBeforeCurrent = false
        var pendingSlash = false
        var hashBeforeCurrent = false
        var pendingHash = false

        for scalar in text.uppercased().unicodeScalars {
            let isASCIIAlphaNumeric = (48...57).contains(scalar.value)
                || (65...90).contains(scalar.value)
            let isDecimalPoint = scalar == "."
                && current.unicodeScalars.last.map({ (48...57).contains($0.value) }) == true
            let isGradePunctuation = scalar == "+" && !current.isEmpty

            if isASCIIAlphaNumeric || isDecimalPoint || isGradePunctuation {
                if current.isEmpty {
                    slashBeforeCurrent = pendingSlash
                    hashBeforeCurrent = pendingHash
                    pendingSlash = false
                    pendingHash = false
                }
                current.unicodeScalars.append(scalar)
            } else {
                if !current.isEmpty {
                    tokens.append(
                        LabelToken(
                            text: current,
                            slashAdjacent: slashBeforeCurrent || scalar == "/",
                            hashPrefixed: hashBeforeCurrent
                        )
                    )
                    current.removeAll(keepingCapacity: true)
                    slashBeforeCurrent = false
                }
                pendingSlash = scalar == "/"
                if scalar == "#" {
                    pendingHash = true
                } else if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                    pendingHash = false
                }
            }
        }

        if !current.isEmpty {
            tokens.append(
                LabelToken(
                    text: current,
                    slashAdjacent: slashBeforeCurrent,
                    hashPrefixed: hashBeforeCurrent
                )
            )
        }
        return tokens
    }

    private static func phraseMatches(
        _ phrases: [[String]],
        in lines: [ParsedLine]
    ) -> [LocatedPhrase] {
        var matches: [LocatedPhrase] = []
        for phrase in phrases where !phrase.isEmpty {
            for (lineIndex, line) in lines.enumerated() {
                guard line.tokens.count >= phrase.count else { continue }
                for start in 0...(line.tokens.count - phrase.count) {
                    let matchesPhrase = zip(phrase, line.tokens[start..<(start + phrase.count)])
                        .allSatisfy { expected, actual in expected == actual.text }
                    guard matchesPhrase else { continue }
                    matches.append(
                        LocatedPhrase(
                            lineIndex: lineIndex,
                            startTokenIndex: start,
                            endTokenIndex: start + phrase.count - 1
                        )
                    )
                }
            }

            // Some real labels wrap a two-token grade at the line boundary,
            // e.g. GEM at the end of one OCR line and MT at the start of the
            // next. Keep this exact and adjacent; line proximity is widened
            // separately by `isNear`.
            guard phrase.count > 1, lines.count > 1 else { continue }
            for lineIndex in 0..<(lines.count - 1) {
                let line = lines[lineIndex]
                let nextLine = lines[lineIndex + 1]
                for split in 1..<phrase.count {
                    let leftCount = split
                    let rightCount = phrase.count - split
                    guard line.tokens.count >= leftCount,
                          nextLine.tokens.count >= rightCount else { continue }

                    let leftStart = line.tokens.count - leftCount
                    let leftTokens = line.tokens[leftStart...]
                    let rightTokens = nextLine.tokens[..<rightCount]
                    guard zip(phrase[..<split], leftTokens).allSatisfy({ expected, actual in
                        expected == actual.text
                    }), zip(phrase[split...], rightTokens).allSatisfy({ expected, actual in
                        expected == actual.text
                    }) else { continue }

                    let positions = leftTokens.enumerated().map { offset, _ in
                        TokenPosition(lineIndex: lineIndex, tokenIndex: leftStart + offset)
                    } + rightTokens.enumerated().map { offset, _ in
                        TokenPosition(lineIndex: lineIndex + 1, tokenIndex: offset)
                    }
                    matches.append(
                        LocatedPhrase(
                            lineIndex: lineIndex,
                            startTokenIndex: leftStart,
                            endLineIndex: lineIndex + 1,
                            endTokenIndex: rightCount - 1,
                            tokenPositions: positions
                        )
                    )
                }
            }
        }
        return matches
    }

    private static func locatedTokens(in lines: [ParsedLine]) -> [LocatedToken] {
        lines.enumerated().flatMap { lineIndex, line in
            line.tokens.enumerated().map { tokenIndex, token in
                LocatedToken(
                    token: token,
                    position: TokenPosition(lineIndex: lineIndex, tokenIndex: tokenIndex)
                )
            }
        }
    }

    private static func isNear(
        _ location: LocatedPhrase,
        _ otherLocations: [LocatedPhrase]
    ) -> Bool {
        otherLocations.contains { other in
            lineDistance(location, other) <= 2
                && (location.lineIndex != other.lineIndex
                    || location.startTokenIndex <= other.endTokenIndex + 4
                    && other.startTokenIndex <= location.endTokenIndex + 4)
        }
    }

    private static func isNear(
        _ position: TokenPosition,
        _ otherLocations: [LocatedPhrase]
    ) -> Bool {
        otherLocations.contains { other in
            lineDistance(position, other) <= 2
                && (position.lineIndex != other.lineIndex
                    || position.tokenIndex >= other.startTokenIndex - 4
                    && position.tokenIndex <= other.endTokenIndex + 4)
        }
    }

    private static func isNear(
        _ location: LocatedPhrase,
        _ position: TokenPosition
    ) -> Bool {
        lineDistance(position, location) <= 2
            && (location.lineIndex != position.lineIndex
                || position.tokenIndex >= location.startTokenIndex - 4
                && position.tokenIndex <= location.endTokenIndex + 4)
    }

    private static func lineDistance(_ lhs: LocatedPhrase, _ rhs: LocatedPhrase) -> Int {
        if lhs.endLineIndex < rhs.lineIndex { return rhs.lineIndex - lhs.endLineIndex }
        if rhs.endLineIndex < lhs.lineIndex { return lhs.lineIndex - rhs.endLineIndex }
        return 0
    }

    private static func lineDistance(_ position: TokenPosition, _ phrase: LocatedPhrase) -> Int {
        if position.lineIndex < phrase.lineIndex { return phrase.lineIndex - position.lineIndex }
        if position.lineIndex > phrase.endLineIndex { return position.lineIndex - phrase.endLineIndex }
        return 0
    }

    private static func proximity(
        _ location: LocatedPhrase,
        to otherLocations: [LocatedPhrase]
    ) -> Int {
        otherLocations.map { other in
            lineDistance(location, other) * 10
                + abs(location.startTokenIndex - other.startTokenIndex)
        }.min() ?? Int.max
    }

    private static func numberScore(
        _ number: LocatedToken,
        companyLocations: [LocatedPhrase],
        wordLocation: LocatedPhrase?,
        position: GradingNumberPosition
    ) -> Int {
        var score = companyLocations.map { company in
            lineDistance(number.position, company) * 10
                + abs(number.position.tokenIndex - company.startTokenIndex)
        }.min() ?? Int.max / 2

        if let wordLocation {
            let expectedTokenIndex: Int
            switch position {
            case .beforeWord:
                expectedTokenIndex = wordLocation.startTokenIndex - 1
            case .afterWord:
                expectedTokenIndex = wordLocation.endTokenIndex + 1
            }
            score += lineDistance(number.position, wordLocation) * 20
                + abs(number.position.tokenIndex - expectedTokenIndex)
        }
        return score
    }

    private static func normalizedNumericText(_ text: String) -> String? {
        let mapped = text.uppercased().map { character -> Character in
            switch character {
            case "O": return "0"
            case "I", "L": return "1"
            default: return character
            }
        }
        let result = String(mapped)
        guard !result.isEmpty,
              result.filter({ $0 == "." }).count <= 1,
              result.allSatisfy({ $0.isNumber || $0 == "." })
        else { return nil }

        if result.contains(".") {
            return Double(result).map { String($0) }
        }
        // Keep the project's deliberately narrow OCR confusion policy in one
        // place for integer readings as well.
        guard ScanText.normalizedInteger(result) != nil else { return nil }
        return result
    }

    private static func normalizedDigitString(_ text: String) -> String? {
        let mapped = text.uppercased().map { character -> Character in
            switch character {
            case "O": return "0"
            case "I", "L": return "1"
            default: return character
            }
        }
        let result = String(mapped)
        guard !result.isEmpty,
              result.allSatisfy(\.isNumber),
              ScanText.normalizedInteger(result) != nil
        else { return nil }
        return result
    }

    private static func gradeNumber(_ token: LabelToken) -> (text: String, value: Double)? {
        guard !token.slashAdjacent,
              !token.hashPrefixed,
              let text = normalizedNumericText(token.text),
              let value = Double(text),
              (1...10).contains(value),
              isHalfStep(value)
        else { return nil }
        return (text, value)
    }

    private static func isGradeToken(_ text: String) -> Bool {
        let tokens = tokenize(text)
        guard tokens.count == 1, let token = tokens.first else { return false }
        return gradeNumber(token) != nil
    }

    private static func isHalfStep(_ value: Double) -> Bool {
        abs((value * 2).rounded() - value * 2) < 0.0001
    }

    private static func canonicalGradeValue(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    private static func recognizedTokenPositions(
        parsedLines: [ParsedLine],
        companyLocations: [LocatedPhrase],
        wordMatches: [(wordIndex: Int, word: GradedGradeWord, location: LocatedPhrase)],
        selectedWordLocation: LocatedPhrase?,
        selectedNumber: LocatedToken?,
        qualifierTokens: [String],
        certificationCandidates: [String]
    ) -> Set<TokenPosition> {
        var recognized = Set<TokenPosition>()

        for phrase in companyLocations {
            mark(phrase, in: &recognized)
        }
        if let selectedWordLocation {
            mark(selectedWordLocation, in: &recognized)
        }
        for match in wordMatches where isNear(match.location, companyLocations) {
            mark(match.location, in: &recognized)
        }
        if let selectedNumber {
            recognized.insert(selectedNumber.position)
        }
        for located in locatedTokens(in: parsedLines)
            where qualifierTokens.contains(located.token.text)
            && isNear(located.position, companyLocations) {
            recognized.insert(located.position)
        }
        // Certificate candidates are already reduced to strings. Mark any
        // matching token so a cert-only line does not leak into card text.
        for located in locatedTokens(in: parsedLines) {
            guard let digits = normalizedDigitString(located.token.text),
                  certificationCandidates.contains(digits)
            else { continue }
            recognized.insert(located.position)
        }
        return recognized
    }

    private static func mark(
        _ phrase: LocatedPhrase,
        in positions: inout Set<TokenPosition>
    ) {
        positions.formUnion(phrase.tokenPositions)
    }
}

/// A slab label must agree across multiple label passes before it can change
/// framing or become part of a physical-object identity.
struct SlabEvidenceConfirmationWindow: Equatable, Sendable {
    let matchesRequired: Int
    let windowSize: Int
    private var observations: [GradedSlabEvidence?] = []

    init(matchesRequired: Int = 2, windowSize: Int = 4) {
        self.matchesRequired = max(1, matchesRequired)
        self.windowSize = max(windowSize, self.matchesRequired)
    }

    mutating func observe(_ evidence: GradedSlabEvidence?) -> GradedSlabEvidence? {
        observations.append(evidence)
        if observations.count > windowSize {
            observations.removeFirst(observations.count - windowSize)
        }
        guard let evidence else { return nil }
        let matchingObservations = observations.compactMap { observation -> GradedSlabEvidence? in
            guard let observation, matches(observation, evidence) else { return nil }
            return observation
        }
        guard matchingObservations.count >= matchesRequired else { return nil }

        let mostComplete = matchingObservations.max {
            Self.completeness(of: $0) < Self.completeness(of: $1)
        }
        reset()
        return mostComplete
    }

    mutating func reset() {
        observations.removeAll(keepingCapacity: true)
    }

    static func isCertificateRefinement(
        from previous: GradedSlabEvidence,
        to updated: GradedSlabEvidence
    ) -> Bool {
        previous.certificationNumber == nil
            && updated.certificationNumber != nil
            && previous.company == updated.company
            && previous.grade == updated.grade
    }

    /// A different certificate on the same confirmed footer key identifies a
    /// second physical copy. Grade OCR must remain exact so a missing or
    /// flickering grade cannot turn one held slab into another collection row.
    static func isDistinctCertifiedCopy(
        from previous: GradedSlabEvidence,
        to updated: GradedSlabEvidence
    ) -> Bool {
        guard let previousCertificate = previous.certificationNumber,
              let updatedCertificate = updated.certificationNumber else { return false }
        return previousCertificate != updatedCertificate
            && previous.company == updated.company
            && previous.grade == updated.grade
    }

    private func matches(_ lhs: GradedSlabEvidence, _ rhs: GradedSlabEvidence) -> Bool {
        guard lhs.company == rhs.company,
              normalized(lhs.grade.label) == normalized(rhs.grade.label),
              lhs.grade.qualifier == rhs.grade.qualifier,
              optionalValuesAgree(lhs.grade.value, rhs.grade.value),
              optionalValuesAgree(lhs.certificationNumber, rhs.certificationNumber)
        else { return false }
        return true
    }

    private func optionalValuesAgree(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return true }
        return normalized(lhs) == normalized(rhs)
    }

    private func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return normalized.isEmpty ? nil : normalized
    }

    private static func completeness(of evidence: GradedSlabEvidence) -> Int {
        (evidence.certificationNumber == nil ? 0 : 10_000)
            + (evidence.grade.value == nil ? 0 : 1_000)
            + (evidence.grade.label == nil ? 0 : 100)
            + (evidence.grade.qualifier == nil ? 0 : 10)
            + (evidence.labelCardText.filter { !$0.isEmpty }.count * 4)
            + (evidence.printedFinish == nil ? 0 : 2)
            + (evidence.printedPrintRun == nil ? 0 : 1)
    }

}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
