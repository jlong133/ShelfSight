import Foundation
@testable import ShelfSight

actor FakeGlassesClient: GlassesClientProtocol {
    private var state: SessionState
    private let continuation: AsyncStream<SessionState>.Continuation
    let sessionStateStream: AsyncStream<SessionState>

    var frameToReturn: CapturedFrame
    var captureError: Error?
    var captureDelay: Duration = .zero
    private(set) var captureCallCount: Int = 0

    init(
        initialState: SessionState = .active,
        frame: CapturedFrame = CapturedFrame(
            jpegData: Data([0xFF, 0xD8, 0xFF]),
            width: 1024,
            height: 768,
            sharpnessScore: 0.9
        )
    ) {
        self.state = initialState
        self.frameToReturn = frame
        var capturedContinuation: AsyncStream<SessionState>.Continuation!
        self.sessionStateStream = AsyncStream { continuation in
            capturedContinuation = continuation
        }
        self.continuation = capturedContinuation
    }

    var sessionState: SessionState {
        state
    }

    func emitState(_ newState: SessionState) {
        state = newState
        continuation.yield(newState)
    }

    func finishStream() {
        continuation.finish()
    }

    func connect() async throws {
        emitState(.connecting)
    }

    func startSession() async throws {
        emitState(.active)
    }

    func stopSession() async {
        emitState(.disconnected)
    }

    func captureLatestFrame() async throws -> CapturedFrame {
        captureCallCount += 1
        if captureDelay > .zero {
            try await Task.sleep(for: captureDelay)
        }
        if let captureError {
            throw captureError
        }
        return frameToReturn
    }

    func setCaptureError(_ error: Error?) {
        captureError = error
    }

    func setFrame(_ frame: CapturedFrame) {
        frameToReturn = frame
    }
}

actor FakeRecognizer: RecognizerProtocol {
    typealias Handler = @Sendable (CapturedFrame, Int) async throws -> RecognitionOutput

    private var handler: Handler
    private(set) var callCount: Int = 0

    init(output: RecognitionOutput) {
        self.handler = { _, _ in output }
    }

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func recognize(frame: CapturedFrame) async throws -> RecognitionOutput {
        callCount += 1
        let attempt = callCount
        return try await handler(frame, attempt)
    }
}

actor FakeLookupAdapter: LookupAdapter {
    typealias Handler = @Sendable (Detection, Int) async throws -> LookupResult?

    nonisolated let supportedDomain: Domain
    private var handler: Handler
    private(set) var callCount: Int = 0
    private(set) var receivedDetections: [Detection] = []

    init(domain: Domain = .book, result: LookupResult?) {
        self.supportedDomain = domain
        self.handler = { _, _ in result }
    }

    init(domain: Domain = .book, handler: @escaping Handler) {
        self.supportedDomain = domain
        self.handler = handler
    }

    func lookup(_ detection: Detection) async throws -> LookupResult? {
        callCount += 1
        let attempt = callCount
        receivedDetections.append(detection)
        return try await handler(detection, attempt)
    }
}

actor FakeSpeaker: SpeakerProtocol {
    private(set) var spokenMessages: [String] = []
    private(set) var stopCount: Int = 0

    func speak(_ text: String) async {
        spokenMessages.append(text)
    }

    func stopSpeaking() async {
        stopCount += 1
    }
}

actor FakeHistoryStore: HistoryStoreProtocol {
    private(set) var savedScans: [ScanRecord] = []
    private var cache: [String: LookupResult] = [:]

    init(initialCache: [String: LookupResult] = [:]) {
        self.cache = initialCache
    }

    func save(scan: ScanRecord) async throws {
        savedScans.append(scan)
    }

    func recentScans(limit: Int) async throws -> [ScanRecord] {
        Array(savedScans.suffix(limit).reversed())
    }

    func cachedLookup(for keys: [String]) async throws -> LookupResult? {
        for key in keys {
            if let hit = cache[key] {
                return hit
            }
        }
        return nil
    }

    func cacheLookup(_ result: LookupResult, for keys: [String]) async throws {
        for key in keys {
            cache[key] = result
        }
    }

    func cachedValue(for key: String) -> LookupResult? {
        cache[key]
    }
}
