import XCTest
@testable import ShelfSight

final class TextMatchingTests: XCTestCase {
    func testNormalizeStripsDiacriticsPunctuationAndExtraSpaces() {
        XCTAssertEqual(TextMatching.normalize("  Les Misérables: (Deluxe Edition)! "), "les miserables deluxe edition")
        XCTAssertEqual(TextMatching.normalize("Dune"), "dune")
    }

    func testNormalizeISBNValidatesISBN10AndISBN13() {
        XCTAssertEqual(TextMatching.normalizeISBN("978-0-441-17271-9"), "9780441172719")
        XCTAssertEqual(TextMatching.normalizeISBN("0-306-40615-2"), "0306406152")
        XCTAssertEqual(TextMatching.normalizeISBN("0-8044-2957-x"), "080442957X")
        XCTAssertNil(TextMatching.normalizeISBN("12345"))
        XCTAssertNil(TextMatching.normalizeISBN("978044117271X"))
    }

    func testNormalizedEditDistanceAndSimilarity() {
        XCTAssertEqual(TextMatching.normalizedEditDistance("Dune", "Dune"), 0.0, accuracy: 0.0001)
        XCTAssertEqual(TextMatching.similarity("Dune", "DUNE!"), 1.0, accuracy: 0.0001)
        XCTAssertLessThan(TextMatching.normalizedEditDistance("Project Hail Mary", "Project Hail Mry"), 0.15)
        XCTAssertGreaterThan(TextMatching.normalizedEditDistance("Dune", "The Great Gatsby"), 0.7)
    }

    func testBookMatchAcceptsExactSubtitleAndReorderedAuthor() {
        XCTAssertTrue(TextMatching.isAcceptableBookMatch(
            queryTitle: "Dune",
            queryAuthor: "Frank Herbert",
            candidateTitle: "Dune: 40th Anniversary Edition",
            candidateAuthor: "Herbert, Frank"
        ))

        XCTAssertTrue(TextMatching.isAcceptableBookMatch(
            queryTitle: "Project Hail Mry",
            queryAuthor: "Andy Weir",
            candidateTitle: "Project Hail Mary",
            candidateAuthor: "Andy Weir"
        ))
    }

    func testBookMatchRejectsWrongTitleOrWrongAuthor() {
        XCTAssertFalse(TextMatching.isAcceptableBookMatch(
            queryTitle: "Dune",
            queryAuthor: "Frank Herbert",
            candidateTitle: "Dune",
            candidateAuthor: "Brandon Sanderson"
        ))

        XCTAssertFalse(TextMatching.isAcceptableBookMatch(
            queryTitle: "Dune",
            queryAuthor: "Frank Herbert",
            candidateTitle: "The Martian",
            candidateAuthor: "Andy Weir"
        ))
    }

    func testCacheKeysIncludeISBNAndNormalizedTitleAuthor() {
        let detection = Detection(
            domain: .book,
            confidence: 0.99,
            source: .barcode,
            book: BookIdentifiers(title: "Dune!", author: "Frank Herbert", isbn: "978-0-441-17271-9")
        )

        let keys = CacheKeyBuilder.keys(for: detection)
        XCTAssertEqual(keys, [
            "book:isbn:9780441172719",
            "book:ta:dune|frank herbert",
        ])
    }
}
