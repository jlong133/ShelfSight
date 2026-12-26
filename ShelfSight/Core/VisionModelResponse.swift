import Foundation

/// Strict decoder and validator for the vision model's JSON response schema.
/// Any response that fails schema validation counts as a failed recognition, never a guess.
public nonisolated struct VisionModelResponse: Codable, Sendable, Equatable {
    public nonisolated struct BookPayload: Codable, Sendable, Equatable {
        public let title: String
        public let author: String?
        public let isbn: String?
        public let centerOffset: Double?

        enum CodingKeys: String, CodingKey {
            case title
            case author
            case isbn
            case centerOffset = "center_offset"
        }

        public init(title: String, author: String? = nil, isbn: String? = nil, centerOffset: Double? = nil) {
            self.title = title
            self.author = author
            self.isbn = isbn
            self.centerOffset = centerOffset
        }
    }

    public nonisolated struct FoodPayload: Codable, Sendable, Equatable {
        public let name: String
        public let barcode: String?

        public init(name: String, barcode: String? = nil) {
            self.name = name
            self.barcode = barcode
        }
    }

    public let domain: Domain
    public let confidence: Double
    public let book: BookPayload?
    public let additionalBooks: [BookPayload]?
    public let food: FoodPayload?
    public let reason: String

    enum CodingKeys: String, CodingKey {
        case domain
        case confidence
        case book
        case additionalBooks = "additional_books"
        case food
        case reason
    }

    public init(
        domain: Domain,
        confidence: Double,
        book: BookPayload? = nil,
        additionalBooks: [BookPayload]? = nil,
        food: FoodPayload? = nil,
        reason: String
    ) {
        self.domain = domain
        self.confidence = confidence
        self.book = book
        self.additionalBooks = additionalBooks
        self.food = food
        self.reason = reason
    }

    /// Decodes raw JSON data and enforces every schema invariant.
    public nonisolated static func decodeAndValidate(from data: Data) throws -> RecognitionOutput {
        let decoded: VisionModelResponse
        do {
            decoded = try JSONDecoder().decode(VisionModelResponse.self, from: data)
        } catch {
            throw ShelfSightError.invalidVisionResponse("JSON decoding failed: \(error.localizedDescription)")
        }

        return try decoded.toRecognitionOutput()
    }

    public nonisolated func toRecognitionOutput() throws -> RecognitionOutput {
        guard confidence.isFinite, (0.0...1.0).contains(confidence) else {
            throw ShelfSightError.invalidVisionResponse("Confidence must be within 0...1")
        }

        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedReason.isEmpty else {
            throw ShelfSightError.invalidVisionResponse("Reason must be non-empty")
        }

        switch domain {
        case .none:
            guard book == nil, food == nil, (additionalBooks ?? []).isEmpty else {
                throw ShelfSightError.invalidVisionResponse("Domain 'none' must not include book or food payloads")
            }
            return RecognitionOutput(
                primary: Detection(
                    domain: .none,
                    confidence: confidence,
                    source: .visionModel,
                    reason: trimmedReason
                )
            )

        case .book:
            guard let book else {
                throw ShelfSightError.invalidVisionResponse("Domain 'book' requires a 'book' object")
            }
            guard food == nil else {
                throw ShelfSightError.invalidVisionResponse("Domain 'book' must not include a 'food' object")
            }
            let primaryDetection = try makeBookDetection(from: book, reason: trimmedReason)
            let extraDetections = try (additionalBooks ?? []).map {
                try makeBookDetection(from: $0, reason: trimmedReason)
            }

            let all = [primaryDetection] + extraDetections
            guard let output = RecognitionOutput.prioritizingCenter(from: all) else {
                throw ShelfSightError.invalidVisionResponse("No valid book detections")
            }
            return output

        case .food:
            guard let food else {
                throw ShelfSightError.invalidVisionResponse("Domain 'food' requires a 'food' object")
            }
            guard book == nil else {
                throw ShelfSightError.invalidVisionResponse("Domain 'food' must not include a 'book' object")
            }
            let trimmedName = food.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                throw ShelfSightError.invalidVisionResponse("Food name must be non-empty")
            }
            let detection = Detection(
                domain: .food,
                confidence: confidence,
                source: .visionModel,
                food: FoodIdentifiers(
                    name: trimmedName,
                    barcode: food.barcode?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ),
                reason: trimmedReason
            )
            return RecognitionOutput(primary: detection)
        }
    }

    private nonisolated func makeBookDetection(from payload: BookPayload, reason: String) throws -> Detection {
        let trimmedTitle = payload.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw ShelfSightError.invalidVisionResponse("Book title must be non-empty")
        }

        if let offset = payload.centerOffset, (!offset.isFinite || offset < 0) {
            throw ShelfSightError.invalidVisionResponse("center_offset must be non-negative and finite")
        }

        let cleanAuthor = payload.author?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let cleanISBN = payload.isbn.flatMap { TextMatching.normalizeISBN($0) }

        return Detection(
            domain: .book,
            confidence: confidence,
            source: .visionModel,
            book: BookIdentifiers(title: trimmedTitle, author: cleanAuthor, isbn: cleanISBN),
            reason: reason,
            centerOffset: payload.centerOffset
        )
    }
}

private extension String {
    nonisolated var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
