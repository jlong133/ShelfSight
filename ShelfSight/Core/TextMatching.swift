import Foundation

/// Pure string normalization, edit-distance fuzzy matching, and deterministic cache key generation.
public enum TextMatching {
    /// Normalizes a title or author for comparison and cache keys:
    /// lowercased, diacritics folded, punctuation stripped, whitespace collapsed.
    public nonisolated static func normalize(_ text: String) -> String {
        let folded = text
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()

        let cleaned = folded.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) {
                return Character(scalar)
            }
            return " "
        }

        return String(cleaned)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// Strips hyphens and spaces from an ISBN and validates 10- or 13-character ISBN format.
    public nonisolated static func normalizeISBN(_ raw: String) -> String? {
        let stripped = raw
            .uppercased()
            .filter { $0.isNumber || $0 == "X" }

        if stripped.count == 13, stripped.allSatisfy(\.isNumber) {
            return stripped
        }
        if stripped.count == 10 {
            let prefix = stripped.dropLast()
            let last = stripped.last!
            if prefix.allSatisfy(\.isNumber) && (last.isNumber || last == "X") {
                return stripped
            }
        }
        return nil
    }

    /// Standard Levenshtein edit distance on normalized strings.
    public nonisolated static func levenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)

        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }

        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)

        for (i, aChar) in a.enumerated() {
            current[0] = i + 1
            for (j, bChar) in b.enumerated() {
                let cost = (aChar == bChar) ? 0 : 1
                current[j + 1] = min(
                    previous[j + 1] + 1,   // deletion
                    current[j] + 1,        // insertion
                    previous[j] + cost     // substitution
                )
            }
            swap(&previous, &current)
        }

        return previous[b.count]
    }

    /// Normalized edit distance in `0.0...1.0` (`0.0` = identical, `1.0` = completely different).
    public nonisolated static func normalizedEditDistance(_ lhs: String, _ rhs: String) -> Double {
        let normA = normalize(lhs)
        let normB = normalize(rhs)

        if normA.isEmpty && normB.isEmpty { return 0.0 }
        let maxLen = max(normA.count, normB.count)
        guard maxLen > 0 else { return 1.0 }

        return Double(levenshteinDistance(normA, normB)) / Double(maxLen)
    }

    /// Similarity score in `0.0...1.0` (`1.0` = exact match after normalization).
    public nonisolated static func similarity(_ lhs: String, _ rhs: String) -> Double {
        max(0.0, 1.0 - normalizedEditDistance(lhs, rhs))
    }

    /// Evaluates whether a catalog candidate matches the recognized book title and author.
    /// Accounts for subtitles (e.g. `"Dune: 40th Anniversary Edition"` matching `"Dune"`).
    public nonisolated static func bookMatchScore(
        queryTitle: String,
        queryAuthor: String?,
        candidateTitle: String,
        candidateAuthor: String?
    ) -> Double {
        let fullTitleSimilarity = similarity(queryTitle, candidateTitle)
        let mainCandidateTitle = candidateTitle.split(separator: ":", maxSplits: 1).first.map(String.init) ?? candidateTitle
        let mainQueryTitle = queryTitle.split(separator: ":", maxSplits: 1).first.map(String.init) ?? queryTitle
        let mainTitleSimilarity = similarity(mainQueryTitle, mainCandidateTitle)
        let titleScore = max(fullTitleSimilarity, mainTitleSimilarity)

        guard let queryAuthor, !normalize(queryAuthor).isEmpty,
              let candidateAuthor, !normalize(candidateAuthor).isEmpty else {
            return titleScore
        }

        let authorScore = authorSimilarity(queryAuthor, candidateAuthor)
        // Weighted blend: title carries primary weight, but a mismatched author drags the score down.
        return (titleScore * 0.65) + (authorScore * 0.35)
    }

    /// Returns `true` only if both title and (when available) author meet the match threshold.
    public nonisolated static func isAcceptableBookMatch(
        queryTitle: String,
        queryAuthor: String?,
        candidateTitle: String,
        candidateAuthor: String?,
        titleThreshold: Double = 0.72,
        authorThreshold: Double = 0.60,
        combinedThreshold: Double = 0.75
    ) -> Bool {
        let fullTitleSim = similarity(queryTitle, candidateTitle)
        let mainCandidateTitle = candidateTitle.split(separator: ":", maxSplits: 1).first.map(String.init) ?? candidateTitle
        let mainQueryTitle = queryTitle.split(separator: ":", maxSplits: 1).first.map(String.init) ?? queryTitle
        let titleSim = max(fullTitleSim, similarity(mainQueryTitle, mainCandidateTitle))

        guard titleSim >= titleThreshold else { return false }

        if let queryAuthor, !normalize(queryAuthor).isEmpty,
           let candidateAuthor, !normalize(candidateAuthor).isEmpty {
            let authorSim = authorSimilarity(queryAuthor, candidateAuthor)
            guard authorSim >= authorThreshold else { return false }
            let combined = (titleSim * 0.65) + (authorSim * 0.35)
            return combined >= combinedThreshold
        }

        return titleSim >= combinedThreshold
    }

    private nonisolated static func authorSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let direct = similarity(lhs, rhs)
        // Handle "Herbert, Frank" vs "Frank Herbert" or initials + matching surname.
        let lhsTokens = normalize(lhs).split(separator: " ").sorted().joined(separator: " ")
        let rhsTokens = normalize(rhs).split(separator: " ").sorted().joined(separator: " ")
        let reordered = similarity(lhsTokens, rhsTokens)
        return max(direct, reordered)
    }
}

/// Deterministic lookup cache keys by ISBN and by normalized title + author.
public enum CacheKeyBuilder {
    public nonisolated static func keys(for detection: Detection) -> [String] {
        switch detection.domain {
        case .book:
            guard let book = detection.book else { return [] }
            return bookKeys(title: book.title, author: book.author, isbn: book.isbn)
        case .food:
            guard let food = detection.food else { return [] }
            var keys: [String] = []
            if let barcode = food.barcode?.trimmingCharacters(in: .whitespacesAndNewlines), !barcode.isEmpty {
                keys.append("food:barcode:\(barcode)")
            }
            let normalizedName = TextMatching.normalize(food.name)
            if !normalizedName.isEmpty {
                keys.append("food:name:\(normalizedName)")
            }
            return keys
        case .none:
            return []
        }
    }

    public nonisolated static func keys(for result: LookupResult) -> [String] {
        switch result.domain {
        case .book:
            return bookKeys(title: result.title, author: result.author, isbn: result.isbn)
        case .food:
            let normalizedName = TextMatching.normalize(result.title)
            return normalizedName.isEmpty ? [] : ["food:name:\(normalizedName)"]
        case .none:
            return []
        }
    }

    private nonisolated static func bookKeys(title: String, author: String?, isbn: String?) -> [String] {
        var keys: [String] = []
        if let rawISBN = isbn, let normalizedISBN = TextMatching.normalizeISBN(rawISBN) {
            keys.append("book:isbn:\(normalizedISBN)")
        }

        let normTitle = TextMatching.normalize(title)
        if !normTitle.isEmpty {
            let normAuthor = author.map(TextMatching.normalize) ?? ""
            keys.append("book:ta:\(normTitle)|\(normAuthor)")
        }
        return keys
    }
}
