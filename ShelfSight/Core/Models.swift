import Foundation

/// Supported recognition and lookup domains.
/// Keeping `domain` in the core schema from day one allows food (`FoodLookup`)
/// to plug in later with no changes to the coordinator.
public nonisolated enum Domain: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case book
    case food
    case none
}

/// How an object was identified from a captured frame.
public nonisolated enum DetectionSource: String, Codable, Sendable, Equatable {
    case barcode
    case ocr
    case visionModel
}

public nonisolated struct BookIdentifiers: Codable, Sendable, Equatable, Hashable {
    public let title: String
    public let author: String?
    public let isbn: String?

    public init(title: String, author: String? = nil, isbn: String? = nil) {
        self.title = title
        self.author = author
        self.isbn = isbn
    }
}

public nonisolated struct FoodIdentifiers: Codable, Sendable, Equatable, Hashable {
    public let name: String
    public let barcode: String?

    public init(name: String, barcode: String? = nil) {
        self.name = name
        self.barcode = barcode
    }
}

/// Output of the recognition step before external data lookup.
public nonisolated struct Detection: Codable, Sendable, Equatable, Hashable {
    public let domain: Domain
    public let confidence: Double
    public let source: DetectionSource
    public let book: BookIdentifiers?
    public let food: FoodIdentifiers?
    public let reason: String?
    /// Normalized distance from frame center (`0.0` = dead center). Used when multiple
    /// objects appear in one frame to pick the primary item.
    public let centerOffset: Double?

    public init(
        domain: Domain,
        confidence: Double,
        source: DetectionSource,
        book: BookIdentifiers? = nil,
        food: FoodIdentifiers? = nil,
        reason: String? = nil,
        centerOffset: Double? = nil
    ) {
        self.domain = domain
        self.confidence = confidence
        self.source = source
        self.book = book
        self.food = food
        self.reason = reason
        self.centerOffset = centerOffset
    }
}

/// The recognizer can identify one primary object plus any additional objects in the same frame.
public nonisolated struct RecognitionOutput: Sendable, Equatable {
    public let primary: Detection
    public let secondary: [Detection]

    public init(primary: Detection, secondary: [Detection] = []) {
        self.primary = primary
        self.secondary = secondary
    }

    /// Selects the detection closest to the frame center as `primary` and keeps the rest in `secondary`.
    public static func prioritizingCenter(from detections: [Detection]) -> RecognitionOutput? {
        guard !detections.isEmpty else { return nil }
        if detections.count == 1 {
            return RecognitionOutput(primary: detections[0])
        }

        let indexed = detections.enumerated()
        let bestIndex = indexed.min { lhs, rhs in
            let leftOffset = lhs.element.centerOffset ?? Double.greatestFiniteMagnitude
            let rightOffset = rhs.element.centerOffset ?? Double.greatestFiniteMagnitude
            if leftOffset == rightOffset {
                return lhs.offset < rhs.offset
            }
            return leftOffset < rightOffset
        }?.offset ?? 0

        let primary = detections[bestIndex]
        let secondary = detections.enumerated().compactMap { index, detection in
            index == bestIndex ? nil : detection
        }
        return RecognitionOutput(primary: primary, secondary: secondary)
    }
}

public nonisolated enum LookupSource: String, Codable, Sendable, Equatable {
    case googleBooks
    case openLibrary
    case openFoodFacts
    case usdaFoodDataCentral

    public var displayName: String {
        switch self {
        case .googleBooks: "Google Books"
        case .openLibrary: "Open Library"
        case .openFoodFacts: "Open Food Facts"
        case .usdaFoodDataCentral: "USDA FoodData Central"
        }
    }
}

/// Output of a domain lookup adapter.
public nonisolated struct LookupResult: Codable, Sendable, Equatable {
    public let domain: Domain
    public let title: String
    public let author: String?
    public let isbn: String?
    public let averageRating: Double?
    public let ratingsCount: Int
    public let source: LookupSource
    public let infoURL: URL?
    public let coverURL: URL?
    public let matchedFromCache: Bool

    public init(
        domain: Domain,
        title: String,
        author: String? = nil,
        isbn: String? = nil,
        averageRating: Double? = nil,
        ratingsCount: Int = 0,
        source: LookupSource,
        infoURL: URL? = nil,
        coverURL: URL? = nil,
        matchedFromCache: Bool = false
    ) {
        self.domain = domain
        self.title = title
        self.author = author
        self.isbn = isbn
        self.averageRating = averageRating
        self.ratingsCount = ratingsCount
        self.source = source
        self.infoURL = infoURL
        self.coverURL = coverURL
        self.matchedFromCache = matchedFromCache
    }

    public func markedAsCached() -> LookupResult {
        LookupResult(
            domain: domain,
            title: title,
            author: author,
            isbn: isbn,
            averageRating: averageRating,
            ratingsCount: ratingsCount,
            source: source,
            infoURL: infoURL,
            coverURL: coverURL,
            matchedFromCache: true
        )
    }
}

/// Millisecond timings captured by `ScanCoordinator` to track against the 3-second p90 budget.
public nonisolated struct StepTimings: Codable, Sendable, Equatable {
    public var captureMs: Int?
    public var recognizeMs: Int?
    public var lookupMs: Int?
    public var speakStartMs: Int?
    public var totalMs: Int?

    public init(
        captureMs: Int? = nil,
        recognizeMs: Int? = nil,
        lookupMs: Int? = nil,
        speakStartMs: Int? = nil,
        totalMs: Int? = nil
    ) {
        self.captureMs = captureMs
        self.recognizeMs = recognizeMs
        self.lookupMs = lookupMs
        self.speakStartMs = speakStartMs
        self.totalMs = totalMs
    }
}

public nonisolated enum ScanFailure: Error, Codable, Sendable, Equatable {
    case glassesDisconnected
    case blurryOrDarkFrame
    case noObjectInView
    case invalidModelResponse
    case lowConfidence(bestGuess: String?)
    case noMatchFound
    case serviceUnavailable
    case unsupportedDomain(Domain)
    case cancelled
}

public nonisolated enum ScanOutcome: Codable, Sendable, Equatable {
    case matched
    case matchedNoRatings
    case failed(ScanFailure)
}

/// Domain record persisted in `History` for each completed scan.
public nonisolated struct ScanRecord: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let imageThumbnailData: Data?
    public let detection: Detection?
    public let lookupResult: LookupResult?
    public let spokenText: String
    public let outcome: ScanOutcome
    public let timings: StepTimings

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        imageThumbnailData: Data? = nil,
        detection: Detection? = nil,
        lookupResult: LookupResult? = nil,
        spokenText: String,
        outcome: ScanOutcome,
        timings: StepTimings = StepTimings()
    ) {
        self.id = id
        self.timestamp = timestamp
        self.imageThumbnailData = imageThumbnailData
        self.detection = detection
        self.lookupResult = lookupResult
        self.spokenText = spokenText
        self.outcome = outcome
        self.timings = timings
    }
}
