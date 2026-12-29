import Foundation

/// Conservative OCR/name agreement for Pokémon cards. Every comparison starts
/// with the same normalization used by catalog identity checks; fuzzy matches
/// are deliberately limited to names long enough to carry useful evidence.
enum PokemonNameMatcher {
    static func agrees(cardName: String, readings: [String]) -> Bool {
        !matches([cardName], readings: readings).isEmpty
    }

    /// Returns matching name indices. Any exact or punctuation/spacing variant
    /// of a name with at least three characters suppresses fuzzy matches, so a
    /// near spelling cannot compete with a name that OCR read exactly.
    static func matches(_ names: [String], readings: [String]) -> [Int] {
        let printedNames = names.map(Self.printedNames)
        let normalizedReadings = readings
            .map(normalizedName)
            .filter { !$0.isEmpty }

        let compactReadings = normalizedReadings.map(compact)
        let exact = printedNames.indices.filter { index in
            printedNames[index].contains { compactReadings.contains(compact($0)) }
                || namesBothLegendPokemon(printedNames[index], compactReadings: compactReadings)
        }
        // A one- or two-letter title (`N`, `AZ`) can also be stray OCR from a
        // different card. It may identify that card, but it must not suppress
        // a longer name OCR read approximately: keep both so the result stays
        // ambiguous instead of silently choosing the short title.
        if exact.contains(where: { compact(printedNames[$0][0]).count >= 3 }) { return exact }
        let matches = Array(Set(exact + fuzzyMatches(printedNames, readings: normalizedReadings))).sorted()
        guard matches.isEmpty, normalizedReadings.contains(energyHeader) else { return matches }
        return printedNames.indices.filter { index in
            printedNames[index].contains { $0.range(of: energyCardName, options: .regularExpression) != nil }
        }
    }

    /// The only text in an Energy card's title band. Basic Energy prints no
    /// other name; a special Energy prints its own below the art. The header
    /// therefore agrees with every Energy sharing the number, and only when no
    /// name was read, so a shared number stays ambiguous instead of guessed.
    static let energyHeader = "energy"
    private static let energyCardName = #"\S energy(?: (?:ff|gl|wp))?$|^(?:blend|unit) energy "#

    /// Two-Pokémon LEGEND titles wrap over two lines, and the top half prints
    /// its title sideways with only "with the other half of Kyogre & Groudon
    /// LEGEND" readable. Seeing both names in any order identifies the title.
    private static func namesBothLegendPokemon(_ printedNames: [String], compactReadings: [String]) -> Bool {
        guard let title = printedNames.first, title.hasSuffix(" legend") else { return false }
        let pokemon = title.dropLast(" legend".count).components(separatedBy: " and ").map(compact)
        return pokemon.count == 2 && pokemon.allSatisfy { name in
            compactReadings.contains { $0.contains(name) }
        }
    }

    /// The catalog name, then the title without a parenthesized qualifier:
    /// "Professor's Research (Professor Magnolia)" prints the professor
    /// separately in small type, which OCR may miss.
    private static func printedNames(_ raw: String) -> [String] {
        var titles = [raw]
        if raw.hasSuffix(")"), let qualifier = raw.firstIndex(of: "(") { titles.append(String(raw[..<qualifier])) }
        return titles.map(normalizedName).filter { !$0.isEmpty }
    }

    private static func fuzzyMatches(_ printedNames: [[String]], readings normalizedReadings: [String]) -> [Int] {
        printedNames.indices.filter { index in
            printedNames[index].map(compact).contains { name in
                guard name.count >= 5 else { return false }
                let maximumDistance = name.count <= 7 ? 1 : 2
                return normalizedReadings.contains { reading in
                    let reading = compact(reading)
                    guard reading.count >= 5 else { return false }
                    return damerauLevenshteinDistance(name, reading, limit: maximumDistance)
                        <= maximumDistance
                }
            }
        }
    }

    private static func normalizedName(_ raw: String) -> String {
        let canonical = CatalogIdentityNormalization.canonicalText(raw)
            .replacingOccurrences(of: printedLevel, with: "", options: .regularExpression)
        // Providers append the Delta Species symbol to original titles but
        // omit it on Classic reprints. It cannot distinguish those printings:
        // both carry the same title and collector-number footer.
        if canonical.hasSuffix(" δ") {
            return String(canonical.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        return reviewedEquivalents[canonical] ?? canonical
    }

    /// Diamond & Pearl and Platinum cards print a level beside the name
    /// (`Palkia LV.X`, `Blaziken LV.47`). Providers omit it from most names,
    /// and the footer already separates the printings, so it is not name
    /// evidence. Vision reads the small `LV.X` as `lv x`, `iv z` or `i x`.
    private static let printedLevel = #"(?<=\S) (?:[li1][vyu]? ?[xz]|[li1][vyu] ?[0-9]{1,3})$"#

    /// Reviewed spellings that cannot distinguish two printings sharing one
    /// footer. Providers name the Celebrations reprint of Base Set `73/102`
    /// "Imposter"; the original is "Impostor". Either OCR reading must offer both.
    private static let reviewedEquivalents = [
        "imposter professor oak": "impostor professor oak"
    ]

    private static func compact(_ canonical: String) -> String {
        canonical.filter { !$0.isWhitespace }
    }

    /// Unrestricted Damerau–Levenshtein distance. Card names are short, and
    /// callers only ask whether the result is at most two.
    private static func damerauLevenshteinDistance(
        _ lhs: String,
        _ rhs: String,
        limit: Int
    ) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        let leftCount = left.count
        let rightCount = right.count
        if leftCount == 0 { return rightCount }
        if rightCount == 0 { return leftCount }
        if abs(leftCount - rightCount) > limit { return limit + 1 }

        let maximumDistance = leftCount + rightCount
        var matrix = Array(
            repeating: Array(repeating: 0, count: rightCount + 2),
            count: leftCount + 2
        )
        matrix[0][0] = maximumDistance
        for i in 0...leftCount {
            matrix[i + 1][0] = maximumDistance
            matrix[i + 1][1] = i
        }
        for j in 0...rightCount {
            matrix[0][j + 1] = maximumDistance
            matrix[1][j + 1] = j
        }

        var lastRowForCharacter: [Character: Int] = [:]
        for i in 1...leftCount {
            var lastMatchingColumn = 0
            for j in 1...rightCount {
                let previousMatchingRow = lastRowForCharacter[right[j - 1], default: 0]
                let previousMatchingColumn = lastMatchingColumn
                let substitutionCost: Int
                if left[i - 1] == right[j - 1] {
                    substitutionCost = 0
                    lastMatchingColumn = j
                } else {
                    substitutionCost = 1
                }

                let transpositionDistance = matrix[previousMatchingRow][previousMatchingColumn]
                    + (i - previousMatchingRow - 1)
                    + 1
                    + (j - previousMatchingColumn - 1)
                matrix[i + 1][j + 1] = min(
                    min(
                        matrix[i][j] + substitutionCost,
                        matrix[i + 1][j] + 1,
                        matrix[i][j + 1] + 1
                    ),
                    transpositionDistance
                )
            }
            lastRowForCharacter[left[i - 1]] = i
        }
        return matrix[leftCount + 1][rightCount + 1]
    }
}
