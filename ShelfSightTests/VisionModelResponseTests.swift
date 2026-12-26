import XCTest
@testable import ShelfSight

final class VisionModelResponseTests: XCTestCase {
    func testDecodesValidBookResponseFromDesignDoc() throws {
        let json = """
        {
          "domain": "book",
          "confidence": 0.92,
          "book": { "title": "Dune", "author": "Frank Herbert", "isbn": null },
          "reason": "Title and author printed on the cover"
        }
        """

        let output = try VisionModelResponse.decodeAndValidate(from: Data(json.utf8))
        XCTAssertEqual(output.primary.domain, .book)
        XCTAssertEqual(output.primary.confidence, 0.92, accuracy: 0.0001)
        XCTAssertEqual(output.primary.source, .visionModel)
        XCTAssertEqual(output.primary.book?.title, "Dune")
        XCTAssertEqual(output.primary.book?.author, "Frank Herbert")
        XCTAssertNil(output.primary.book?.isbn)
        XCTAssertTrue(output.secondary.isEmpty)
    }

    func testDecodesNoneDomainWithoutPayloads() throws {
        let json = """
        {
          "domain": "none",
          "confidence": 0.95,
          "book": null,
          "reason": "Only a coffee mug is visible"
        }
        """

        let output = try VisionModelResponse.decodeAndValidate(from: Data(json.utf8))
        XCTAssertEqual(output.primary.domain, .none)
        XCTAssertNil(output.primary.book)
        XCTAssertNil(output.primary.food)
    }

    func testSelectsBookNearestCenterWhenMultipleBooksInFrame() throws {
        let json = """
        {
          "domain": "book",
          "confidence": 0.88,
          "book": { "title": "Foundation", "author": "Isaac Asimov", "isbn": null, "center_offset": 0.45 },
          "additional_books": [
            { "title": "Dune", "author": "Frank Herbert", "isbn": "978-0-441-17271-9", "center_offset": 0.08 },
            { "title": "Hyperion", "author": "Dan Simmons", "isbn": null, "center_offset": 0.62 }
          ],
          "reason": "Three book covers visible on shelf"
        }
        """

        let output = try VisionModelResponse.decodeAndValidate(from: Data(json.utf8))
        XCTAssertEqual(output.primary.book?.title, "Dune")
        XCTAssertEqual(output.primary.book?.isbn, "9780441172719")
        XCTAssertEqual(output.secondary.map { $0.book?.title }, ["Foundation", "Hyperion"])
    }

    func testDecodesFoodDomainForFutureAdapter() throws {
        let json = """
        {
          "domain": "food",
          "confidence": 0.91,
          "food": { "name": "Greek Yogurt", "barcode": "0036632026927" },
          "reason": "Nutrition label and product name visible"
        }
        """

        let output = try VisionModelResponse.decodeAndValidate(from: Data(json.utf8))
        XCTAssertEqual(output.primary.domain, .food)
        XCTAssertEqual(output.primary.food?.name, "Greek Yogurt")
        XCTAssertEqual(output.primary.food?.barcode, "0036632026927")
    }

    func testRejectsConfidenceOutOfBounds() {
        let json = """
        {
          "domain": "book",
          "confidence": 1.5,
          "book": { "title": "Dune", "author": "Frank Herbert", "isbn": null },
          "reason": "Clear cover"
        }
        """

        XCTAssertThrowsError(try VisionModelResponse.decodeAndValidate(from: Data(json.utf8))) { error in
            guard case ShelfSightError.invalidVisionResponse = error else {
                return XCTFail("Expected invalidVisionResponse, got \(error)")
            }
        }
    }

    func testRejectsBookDomainMissingBookPayload() {
        let json = """
        {
          "domain": "book",
          "confidence": 0.9,
          "book": null,
          "reason": "Saw a book"
        }
        """

        XCTAssertThrowsError(try VisionModelResponse.decodeAndValidate(from: Data(json.utf8)))
    }

    func testRejectsBlankTitle() {
        let json = """
        {
          "domain": "book",
          "confidence": 0.9,
          "book": { "title": "   ", "author": "Frank Herbert", "isbn": null },
          "reason": "Blurry title"
        }
        """

        XCTAssertThrowsError(try VisionModelResponse.decodeAndValidate(from: Data(json.utf8)))
    }

    func testRejectsNoneDomainWithBookPayload() {
        let json = """
        {
          "domain": "none",
          "confidence": 0.9,
          "book": { "title": "Dune", "author": "Frank Herbert", "isbn": null },
          "reason": "Contradictory payload"
        }
        """

        XCTAssertThrowsError(try VisionModelResponse.decodeAndValidate(from: Data(json.utf8)))
    }

    func testRejectsUnknownDomainAndMalformedJSON() {
        let unknownDomain = """
        {
          "domain": "electronics",
          "confidence": 0.9,
          "reason": "Unknown"
        }
        """
        XCTAssertThrowsError(try VisionModelResponse.decodeAndValidate(from: Data(unknownDomain.utf8)))
        XCTAssertThrowsError(try VisionModelResponse.decodeAndValidate(from: Data("{not json".utf8)))
    }
}
