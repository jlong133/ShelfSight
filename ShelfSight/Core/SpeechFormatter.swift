import Foundation

/// Maps scan results and failure modes to concise spoken lines for the glasses speakers.
public enum SpeechFormatter {
    /// Formats a successful lookup into a short spoken sentence.
    /// Examples:
    /// - `"Dune, Frank Herbert, 4.3 stars from 1,200 ratings on Google Books."`
    /// - `"Dune by Frank Herbert. No ratings yet."`
    public nonisolated static func format(result: LookupResult, includeSource: Bool = true) -> String {
        let title = result.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = result.author?.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let rating = result.averageRating, result.ratingsCount > 0 else {
            if let author, !author.isEmpty {
                return "\(title) by \(author). No ratings yet."
            }
            return "\(title). No ratings yet."
        }

        let formattedRating = String(format: "%.1f", rating)
        let formattedCount = formatInteger(result.ratingsCount)
        let ratingsWord = result.ratingsCount == 1 ? "rating" : "ratings"

        let header: String
        if let author, !author.isEmpty {
            header = "\(title), \(author)"
        } else {
            header = title
        }

        if includeSource {
            return "\(header), \(formattedRating) stars from \(formattedCount) \(ratingsWord) on \(result.source.displayName)."
        } else {
            return "\(header), \(formattedRating) stars from \(formattedCount) \(ratingsWord)."
        }
    }

    /// Formats every failure mode into a short, non-silent spoken line matching the design doc.
    public nonisolated static func format(failure: ScanFailure) -> String {
        switch failure {
        case .glassesDisconnected:
            return "Glasses aren't connected."
        case .blurryOrDarkFrame:
            return "Hold still and try again."
        case .noObjectInView, .invalidModelResponse:
            return "I don't see a book."
        case .lowConfidence(let bestGuess):
            if let bestGuess, !bestGuess.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "I think this is \(bestGuess). Hold it closer to confirm."
            }
            return "I'm not sure what book that is. Hold it closer to confirm."
        case .noMatchFound:
            return "I couldn't find that book."
        case .serviceUnavailable:
            return "Couldn't reach the book service."
        case .unsupportedDomain:
            return "That item type isn't supported yet."
        case .cancelled:
            return "Scan cancelled."
        }
    }

    private nonisolated static func formatInteger(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}
