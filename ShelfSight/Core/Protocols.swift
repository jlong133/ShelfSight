import Foundation

/// Connection and streaming lifecycle state of the wearable (or fallback camera) session.
public nonisolated enum SessionState: String, Codable, Sendable, Equatable {
    case disconnected
    case connecting
    case active
    case paused
}

/// A single frame captured from the glasses (or phone camera during development).
public nonisolated struct CapturedFrame: Sendable, Equatable {
    public let jpegData: Data
    public let width: Int
    public let height: Int
    public let capturedAt: Date
    /// Optional pre-computed sharpness score in `0.0...1.0`.
    public let sharpnessScore: Double?

    public init(
        jpegData: Data,
        width: Int,
        height: Int,
        capturedAt: Date = Date(),
        sharpnessScore: Double? = nil
    ) {
        self.jpegData = jpegData
        self.width = width
        self.height = height
        self.capturedAt = capturedAt
        self.sharpnessScore = sharpnessScore
    }
}

/// Errors thrown by module implementations and translated by `ScanCoordinator`
/// into spoken failure messages.
public nonisolated enum ShelfSightError: Error, Sendable, Equatable {
    case glassesNotConnected
    case blurryOrDarkFrame
    case invalidVisionResponse(String)
    case networkTimeout
    case networkFailure(String)
}

/// Module 1: Registration, permissions, session lifecycle, frame capture, audio routing.
public nonisolated protocol GlassesClientProtocol: Sendable {
    var sessionState: SessionState { get async }
    var sessionStateStream: AsyncStream<SessionState> { get }

    func connect() async throws
    func startSession() async throws
    func stopSession() async
    func captureLatestFrame() async throws -> CapturedFrame
}

/// Module 2: Turns a captured frame into a `RecognitionOutput` (barcode first, then vision model).
public nonisolated protocol RecognizerProtocol: Sendable {
    func recognize(frame: CapturedFrame) async throws -> RecognitionOutput
}

/// Module 3: One adapter per domain (`BookLookup` first, `FoodLookup` later).
public nonisolated protocol LookupAdapter: Sendable {
    var supportedDomain: Domain { get }
    /// Returns `nil` when the title/identifier was read cleanly but no catalog entry passed match validation.
    func lookup(_ detection: Detection) async throws -> LookupResult?
}

/// Module 4: Turns a result or failure into a short spoken line played through the glasses.
public nonisolated protocol SpeakerProtocol: Sendable {
    func speak(_ text: String) async
    func stopSpeaking() async
}

/// Module 5: Stores scan history and caches lookup results by ISBN and normalized title + author.
public nonisolated protocol HistoryStoreProtocol: Sendable {
    func save(scan: ScanRecord) async throws
    func recentScans(limit: Int) async throws -> [ScanRecord]
    func cachedLookup(for keys: [String]) async throws -> LookupResult?
    func cacheLookup(_ result: LookupResult, for keys: [String]) async throws
}
