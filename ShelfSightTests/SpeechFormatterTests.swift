import XCTest
@testable import ShelfSight

final class SpeechFormatterTests: XCTestCase {
    func testFormatsMatchedBookWithRatingAndSource() {
        let result = LookupResult(
            domain: .book,
            title: "Dune",
            author: "Frank Herbert",
            averageRating: 4.32,
            ratingsCount: 1200,
            source: .openLibrary
        )

        XCTAssertEqual(
            SpeechFormatter.format(result: result, includeSource: true),
            "Dune, Frank Herbert, 4.3 stars from 1,200 ratings on Open Library."
        )
        XCTAssertEqual(
            SpeechFormatter.format(result: result, includeSource: false),
            "Dune, Frank Herbert, 4.3 stars from 1,200 ratings."
        )
    }

    func testFormatsSingularRatingCorrectly() {
        let result = LookupResult(
            domain: .book,
            title: "Dune",
            author: "Frank Herbert",
            averageRating: 5.0,
            ratingsCount: 1,
            source: .googleBooks
        )

        XCTAssertEqual(
            SpeechFormatter.format(result: result, includeSource: true),
            "Dune, Frank Herbert, 5.0 stars from 1 rating on Google Books."
        )
    }

    func testFormatsBookWithNoRatings() {
        let result = LookupResult(
            domain: .book,
            title: "Obscure Monograph",
            author: "Jane Doe",
            averageRating: nil,
            ratingsCount: 0,
            source: .googleBooks
        )

        XCTAssertEqual(
            SpeechFormatter.format(result: result),
            "Obscure Monograph by Jane Doe. No ratings yet."
        )
    }

    func testFormatsAllFailureMessagesFromDesignDoc() {
        XCTAssertEqual(SpeechFormatter.format(failure: .glassesDisconnected), "Glasses aren't connected.")
        XCTAssertEqual(SpeechFormatter.format(failure: .blurryOrDarkFrame), "Hold still and try again.")
        XCTAssertEqual(SpeechFormatter.format(failure: .noObjectInView), "I don't see a book.")
        XCTAssertEqual(
            SpeechFormatter.format(failure: .lowConfidence(bestGuess: "Dune")),
            "I think this is Dune. Hold it closer to confirm."
        )
        XCTAssertEqual(SpeechFormatter.format(failure: .noMatchFound), "I couldn't find that book.")
        XCTAssertEqual(SpeechFormatter.format(failure: .serviceUnavailable), "Couldn't reach the book service.")
    }
}
