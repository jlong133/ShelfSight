import Foundation
import Observation

/// Configuration knobs for `ScanCoordinator`, matching the design doc targets.
public nonisolated struct ScanConfiguration: Sendable, Equatable {
    public let confidenceThreshold: Double
    public let callTimeoutSeconds: Double
    public let maxRetries: Int
    public let minimumSharpnessScore: Double
    public let includeSourceInSpeech: Bool

    public init(
        confidenceThreshold: Double = 0.7,
        callTimeoutSeconds: Double = 4.0,
        maxRetries: Int = 1,
        minimumSharpnessScore: Double = 0.25,
        includeSourceInSpeech: Bool = true
    ) {
        self.confidenceThreshold = confidenceThreshold
        self.callTimeoutSeconds = callTimeoutSeconds
        self.maxRetries = maxRetries
        self.minimumSharpnessScore = minimumSharpnessScore
        self.includeSourceInSpeech = includeSourceInSpeech
    }
}

/// Runs one scan end-to-end: capture -> recognize -> look up -> speak -> save.
/// It is the only module that knows about all five components and records step timings.
@Observable
@MainActor
public final class ScanCoordinator {
    public private(set) var sessionState: SessionState = .disconnected
    public private(set) var isScanning: Bool = false
    public private(set) var lastScan: ScanRecord?

    public var isScanEnabled: Bool {
        sessionState == .active && !isScanning
    }

    private let glassesClient: GlassesClientProtocol
    private let recognizer: RecognizerProtocol
    private let lookupAdapters: [Domain: LookupAdapter]
    private let speaker: SpeakerProtocol
    private let historyStore: HistoryStoreProtocol
    private let config: ScanConfiguration

    private var activeScanTask: Task<ScanRecord, Never>?
    private var sessionMonitorTask: Task<Void, Never>?

    public init(
        glassesClient: GlassesClientProtocol,
        recognizer: RecognizerProtocol,
        lookupAdapters: [LookupAdapter],
        speaker: SpeakerProtocol,
        historyStore: HistoryStoreProtocol,
        config: ScanConfiguration = ScanConfiguration()
    ) {
        self.glassesClient = glassesClient
        self.recognizer = recognizer
        self.lookupAdapters = Dictionary(uniqueKeysWithValues: lookupAdapters.map { ($0.supportedDomain, $0) })
        self.speaker = speaker
        self.historyStore = historyStore
        self.config = config
    }

    /// Starts listening to session state changes from DAT (or the active camera client).
    /// If the session pauses or disconnects during a scan (e.g. hinges closed), any in-flight scan is cancelled.
    public func startMonitoringSession() {
        sessionMonitorTask?.cancel()
        sessionMonitorTask = Task { [weak self] in
            guard let self else { return }
            let initialState = await self.glassesClient.sessionState
            self.sessionState = initialState

            for await state in self.glassesClient.sessionStateStream {
                self.sessionState = state
                if state != .active {
                    self.cancelActiveScan()
                }
            }
        }
    }

    public func stopMonitoringSession() {
        sessionMonitorTask?.cancel()
        sessionMonitorTask = nil
    }

    public func cancelActiveScan() {
        activeScanTask?.cancel()
        activeScanTask = nil
    }

    /// Executes a single scan pipeline and returns the resulting `ScanRecord`.
    @discardableResult
    public func runScan() async -> ScanRecord {
        if let existingTask = activeScanTask {
            return await existingTask.value
        }

        let task = Task<ScanRecord, Never> { [weak self] in
            guard let self else {
                return ScanRecord(
                    spokenText: SpeechFormatter.format(failure: .cancelled),
                    outcome: .failed(.cancelled)
                )
            }
            return await self.executeScanPipeline()
        }

        activeScanTask = task
        isScanning = true
        let record = await task.value
        isScanning = false
        activeScanTask = nil
        lastScan = record
        return record
    }

    private func executeScanPipeline() async -> ScanRecord {
        let clock = ContinuousClock()
        let pipelineStart = clock.now
        var timings = StepTimings()

        // 0. Ensure glasses session is active before capturing.
        let currentState = await glassesClient.sessionState
        sessionState = currentState
        guard currentState == .active else {
            return await finishFailure(
                .glassesDisconnected,
                timings: timings,
                pipelineStart: pipelineStart,
                clock: clock,
                saveToHistory: false
            )
        }

        // 1. Capture latest frame.
        let captureStart = clock.now
        let frame: CapturedFrame
        do {
            frame = try await glassesClient.captureLatestFrame()
            timings.captureMs = elapsedMs(since: captureStart, clock: clock)
        } catch is CancellationError {
            return cancelledRecord(timings: timings, pipelineStart: pipelineStart, clock: clock)
        } catch ShelfSightError.glassesNotConnected {
            return await finishFailure(.glassesDisconnected, timings: timings, pipelineStart: pipelineStart, clock: clock, saveToHistory: false)
        } catch ShelfSightError.blurryOrDarkFrame {
            return await finishFailure(.blurryOrDarkFrame, timings: timings, pipelineStart: pipelineStart, clock: clock, saveToHistory: false)
        } catch {
            return await finishFailure(.glassesDisconnected, timings: timings, pipelineStart: pipelineStart, clock: clock, saveToHistory: false)
        }

        if Task.isCancelled {
            return cancelledRecord(timings: timings, pipelineStart: pipelineStart, clock: clock)
        }

        // Sharpness pre-check before upload.
        if let sharpness = frame.sharpnessScore, sharpness < config.minimumSharpnessScore {
            return await finishFailure(
                .blurryOrDarkFrame,
                thumbnailData: frame.jpegData,
                timings: timings,
                pipelineStart: pipelineStart,
                clock: clock,
                saveToHistory: false
            )
        }

        // 2. Recognize (on-device barcode first, then vision model).
        let recognizeStart = clock.now
        let recognition: RecognitionOutput
        do {
            recognition = try await runWithTimeoutAndRetry {
                try await self.recognizer.recognize(frame: frame)
            }
            timings.recognizeMs = elapsedMs(since: recognizeStart, clock: clock)
        } catch is CancellationError {
            return cancelledRecord(timings: timings, pipelineStart: pipelineStart, clock: clock)
        } catch ShelfSightError.blurryOrDarkFrame {
            return await finishFailure(.blurryOrDarkFrame, thumbnailData: frame.jpegData, timings: timings, pipelineStart: pipelineStart, clock: clock, saveToHistory: false)
        } catch ShelfSightError.invalidVisionResponse {
            return await finishFailure(.invalidModelResponse, thumbnailData: frame.jpegData, timings: timings, pipelineStart: pipelineStart, clock: clock, saveToHistory: false)
        } catch {
            return await finishFailure(.serviceUnavailable, thumbnailData: frame.jpegData, timings: timings, pipelineStart: pipelineStart, clock: clock, saveToHistory: false)
        }

        if Task.isCancelled {
            return cancelledRecord(timings: timings, pipelineStart: pipelineStart, clock: clock)
        }

        let primary = recognition.primary

        // Check domain & confidence threshold before doing any rating lookup.
        if primary.domain == .none {
            return await finishFailure(
                .noObjectInView,
                thumbnailData: frame.jpegData,
                detection: primary,
                timings: timings,
                pipelineStart: pipelineStart,
                clock: clock,
                saveToHistory: false
            )
        }

        if primary.confidence < config.confidenceThreshold {
            let bestGuess = primary.book?.title ?? primary.food?.name
            return await finishFailure(
                .lowConfidence(bestGuess: bestGuess),
                thumbnailData: frame.jpegData,
                detection: primary,
                timings: timings,
                pipelineStart: pipelineStart,
                clock: clock,
                saveToHistory: false
            )
        }

        guard let adapter = lookupAdapters[primary.domain] else {
            return await finishFailure(
                .unsupportedDomain(primary.domain),
                thumbnailData: frame.jpegData,
                detection: primary,
                timings: timings,
                pipelineStart: pipelineStart,
                clock: clock,
                saveToHistory: false
            )
        }

        // 3. Lookup (check cache first, then domain adapter with timeout & retry).
        let lookupStart = clock.now
        let cacheKeys = CacheKeyBuilder.keys(for: primary)
        let lookupResult: LookupResult?
        do {
            if !cacheKeys.isEmpty, let cached = try await historyStore.cachedLookup(for: cacheKeys) {
                lookupResult = cached.markedAsCached()
            } else {
                let fresh = try await runWithTimeoutAndRetry {
                    try await adapter.lookup(primary)
                }
                if let fresh {
                    let keysToStore = Array(Set(cacheKeys + CacheKeyBuilder.keys(for: fresh)))
                    if !keysToStore.isEmpty {
                        try? await historyStore.cacheLookup(fresh, for: keysToStore)
                    }
                }
                lookupResult = fresh
            }
            timings.lookupMs = elapsedMs(since: lookupStart, clock: clock)
        } catch is CancellationError {
            return cancelledRecord(timings: timings, pipelineStart: pipelineStart, clock: clock)
        } catch {
            return await finishFailure(
                .serviceUnavailable,
                thumbnailData: frame.jpegData,
                detection: primary,
                timings: timings,
                pipelineStart: pipelineStart,
                clock: clock,
                saveToHistory: true
            )
        }

        if Task.isCancelled {
            return cancelledRecord(timings: timings, pipelineStart: pipelineStart, clock: clock)
        }

        guard let matched = lookupResult else {
            return await finishFailure(
                .noMatchFound,
                thumbnailData: frame.jpegData,
                detection: primary,
                timings: timings,
                pipelineStart: pipelineStart,
                clock: clock,
                saveToHistory: true
            )
        }

        // 4. Speak result.
        let spokenText = SpeechFormatter.format(result: matched, includeSource: config.includeSourceInSpeech)
        timings.speakStartMs = elapsedMs(since: pipelineStart, clock: clock)
        await speaker.speak(spokenText)

        let outcome: ScanOutcome = (matched.averageRating != nil && matched.ratingsCount > 0)
            ? .matched
            : .matchedNoRatings

        timings.totalMs = elapsedMs(since: pipelineStart, clock: clock)

        let record = ScanRecord(
            imageThumbnailData: frame.jpegData,
            detection: primary,
            lookupResult: matched,
            spokenText: spokenText,
            outcome: outcome,
            timings: timings
        )

        // 5. Save primary scan + any additional objects spotted in the same frame.
        try? await historyStore.save(scan: record)
        await saveSecondaryDetections(recognition.secondary, thumbnailData: frame.jpegData)

        return record
    }

    private func saveSecondaryDetections(_ detections: [Detection], thumbnailData: Data) async {
        for detection in detections where detection.domain != .none && detection.confidence >= config.confidenceThreshold {
            if Task.isCancelled { break }
            let keys = CacheKeyBuilder.keys(for: detection)
            var result: LookupResult?
            if !keys.isEmpty {
                result = try? await historyStore.cachedLookup(for: keys)?.markedAsCached()
            }
            if result == nil, let adapter = lookupAdapters[detection.domain] {
                result = try? await runWithTimeoutAndRetry {
                    try await adapter.lookup(detection)
                }
                if let result {
                    let allKeys = Array(Set(keys + CacheKeyBuilder.keys(for: result)))
                    if !allKeys.isEmpty {
                        try? await historyStore.cacheLookup(result, for: allKeys)
                    }
                }
            }

            let summaryText: String
            let outcome: ScanOutcome
            if let result {
                summaryText = SpeechFormatter.format(result: result, includeSource: config.includeSourceInSpeech)
                outcome = (result.averageRating != nil && result.ratingsCount > 0) ? .matched : .matchedNoRatings
            } else {
                summaryText = SpeechFormatter.format(failure: .noMatchFound)
                outcome = .failed(.noMatchFound)
            }

            let secondaryRecord = ScanRecord(
                imageThumbnailData: thumbnailData,
                detection: detection,
                lookupResult: result,
                spokenText: summaryText,
                outcome: outcome
            )
            try? await historyStore.save(scan: secondaryRecord)
        }
    }

    private func finishFailure(
        _ failure: ScanFailure,
        thumbnailData: Data? = nil,
        detection: Detection? = nil,
        timings: StepTimings,
        pipelineStart: ContinuousClock.Instant,
        clock: ContinuousClock,
        saveToHistory: Bool
    ) async -> ScanRecord {
        var finalTimings = timings
        let spokenText = SpeechFormatter.format(failure: failure)
        finalTimings.speakStartMs = elapsedMs(since: pipelineStart, clock: clock)
        await speaker.speak(spokenText)
        finalTimings.totalMs = elapsedMs(since: pipelineStart, clock: clock)

        let record = ScanRecord(
            imageThumbnailData: thumbnailData,
            detection: detection,
            lookupResult: nil,
            spokenText: spokenText,
            outcome: .failed(failure),
            timings: finalTimings
        )

        if saveToHistory {
            try? await historyStore.save(scan: record)
        }
        return record
    }

    private func cancelledRecord(
        timings: StepTimings,
        pipelineStart: ContinuousClock.Instant,
        clock: ContinuousClock
    ) -> ScanRecord {
        var finalTimings = timings
        finalTimings.totalMs = elapsedMs(since: pipelineStart, clock: clock)
        return ScanRecord(
            spokenText: SpeechFormatter.format(failure: .cancelled),
            outcome: .failed(.cancelled),
            timings: finalTimings
        )
    }

    /// Enforces a per-call timeout and retries transient failures up to `config.maxRetries` times.
    private func runWithTimeoutAndRetry<T: Sendable>(
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        var attempt = 0
        var lastError: Error = ShelfSightError.networkTimeout

        while attempt <= config.maxRetries {
            try Task.checkCancellation()
            do {
                return try await withTimeout(seconds: config.callTimeoutSeconds, operation: operation)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as ShelfSightError {
                lastError = error
                // Do not retry non-transient errors (blurry frame, invalid model schema).
                switch error {
                case .blurryOrDarkFrame, .invalidVisionResponse, .glassesNotConnected:
                    throw error
                case .networkTimeout, .networkFailure:
                    attempt += 1
                }
            } catch {
                lastError = error
                attempt += 1
            }
        }

        throw lastError
    }

    private func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw ShelfSightError.networkTimeout
            }

            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw ShelfSightError.networkTimeout
            }
            return first
        }
    }

    private func elapsedMs(since start: ContinuousClock.Instant, clock: ContinuousClock) -> Int {
        let duration = start.duration(to: clock.now)
        let (seconds, attoseconds) = duration.components
        return Int(seconds * 1_000 + attoseconds / 1_000_000_000_000_000)
    }
}
