import XCTest
@testable import ShelfSight

@MainActor
final class ScanCoordinatorTests: XCTestCase {
    private func makeDuneDetection(confidence: Double = 0.92, isbn: String? = nil) -> Detection {
        Detection(
            domain: .book,
            confidence: confidence,
            source: isbn == nil ? .visionModel : .barcode,
            book: BookIdentifiers(title: "Dune", author: "Frank Herbert", isbn: isbn)
        )
    }

    private func makeDuneResult(
        rating: Double? = 4.3,
        ratingsCount: Int = 1200,
        source: LookupSource = .openLibrary
    ) -> LookupResult {
        LookupResult(
            domain: .book,
            title: "Dune",
            author: "Frank Herbert",
            isbn: "9780441172719",
            averageRating: rating,
            ratingsCount: ratingsCount,
            source: source
        )
    }

    func testHappyPathCapturesRecognizesLooksUpSpeaksSavesAndCaches() async {
        let glasses = FakeGlassesClient(initialState: .active)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: makeDuneDetection()))
        let lookup = FakeLookupAdapter(result: makeDuneResult())
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.outcome, .matched)
        XCTAssertEqual(record.spokenText, "Dune, Frank Herbert, 4.3 stars from 1,200 ratings on Open Library.")
        XCTAssertNotNil(record.timings.captureMs)
        XCTAssertNotNil(record.timings.recognizeMs)
        XCTAssertNotNil(record.timings.lookupMs)
        XCTAssertNotNil(record.timings.speakStartMs)
        XCTAssertNotNil(record.timings.totalMs)

        let spoken = await speaker.spokenMessages
        XCTAssertEqual(spoken, [record.spokenText])

        let saved = await history.savedScans
        XCTAssertEqual(saved.count, 1)

        let cachedByISBN = await history.cachedValue(for: "book:isbn:9780441172719")
        let cachedByTitleAuthor = await history.cachedValue(for: "book:ta:dune|frank herbert")
        XCTAssertEqual(cachedByISBN?.title, "Dune")
        XCTAssertEqual(cachedByTitleAuthor?.title, "Dune")
    }

    func testCacheHitSkipsLookupAdapter() async {
        let glasses = FakeGlassesClient(initialState: .active)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: makeDuneDetection()))
        let lookup = FakeLookupAdapter(result: makeDuneResult())
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore(initialCache: [
            "book:ta:dune|frank herbert": makeDuneResult(),
        ])

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.outcome, .matched)
        XCTAssertEqual(record.lookupResult?.matchedFromCache, true)
        let lookupCalls = await lookup.callCount
        XCTAssertEqual(lookupCalls, 0)
    }

    func testLowConfidenceNeverCallsLookupAndAsksToHoldCloser() async {
        let glasses = FakeGlassesClient(initialState: .active)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: makeDuneDetection(confidence: 0.65)))
        let lookup = FakeLookupAdapter(result: makeDuneResult())
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.outcome, .failed(.lowConfidence(bestGuess: "Dune")))
        XCTAssertEqual(record.spokenText, "I think this is Dune. Hold it closer to confirm.")
        let lookupCalls = await lookup.callCount
        XCTAssertEqual(lookupCalls, 0)
    }

    func testDisconnectedGlassesSpeaksErrorAndSkipsCapture() async {
        let glasses = FakeGlassesClient(initialState: .disconnected)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: makeDuneDetection()))
        let lookup = FakeLookupAdapter(result: makeDuneResult())
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.outcome, .failed(.glassesDisconnected))
        XCTAssertEqual(record.spokenText, "Glasses aren't connected.")
        let captureCalls = await glasses.captureCallCount
        XCTAssertEqual(captureCalls, 0)
    }

    func testBlurryFrameStopsBeforeUpload() async {
        let blurryFrame = CapturedFrame(
            jpegData: Data([0xFF, 0xD8, 0xFF]),
            width: 1024,
            height: 768,
            sharpnessScore: 0.1
        )
        let glasses = FakeGlassesClient(initialState: .active, frame: blurryFrame)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: makeDuneDetection()))
        let lookup = FakeLookupAdapter(result: makeDuneResult())
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.outcome, .failed(.blurryOrDarkFrame))
        XCTAssertEqual(record.spokenText, "Hold still and try again.")
        let recognizerCalls = await recognizer.callCount
        XCTAssertEqual(recognizerCalls, 0)
    }

    func testNoBookInViewSpeaksMessageAndSkipsLookup() async {
        let noneDetection = Detection(domain: .none, confidence: 0.99, source: .visionModel, reason: "Empty table")
        let glasses = FakeGlassesClient(initialState: .active)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: noneDetection))
        let lookup = FakeLookupAdapter(result: makeDuneResult())
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.outcome, .failed(.noObjectInView))
        XCTAssertEqual(record.spokenText, "I don't see a book.")
        let lookupCalls = await lookup.callCount
        XCTAssertEqual(lookupCalls, 0)
    }

    func testBookFoundWithZeroRatingsSpeaksNoRatingsYet() async {
        let glasses = FakeGlassesClient(initialState: .active)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: makeDuneDetection()))
        let lookup = FakeLookupAdapter(result: makeDuneResult(rating: nil, ratingsCount: 0))
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.outcome, .matchedNoRatings)
        XCTAssertEqual(record.spokenText, "Dune by Frank Herbert. No ratings yet.")
    }

    func testTitleReadNoMatchSpeaksCouldntFindThatBook() async {
        let glasses = FakeGlassesClient(initialState: .active)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: makeDuneDetection()))
        let lookup = FakeLookupAdapter(result: nil)
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.outcome, .failed(.noMatchFound))
        XCTAssertEqual(record.spokenText, "I couldn't find that book.")
    }

    func testTransientLookupFailureRetriesOnceAndSucceeds() async {
        let glasses = FakeGlassesClient(initialState: .active)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: makeDuneDetection()))
        let expected = makeDuneResult()
        let lookup = FakeLookupAdapter { _, attempt in
            if attempt == 1 {
                throw ShelfSightError.networkFailure("Temporary 503")
            }
            return expected
        }
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history,
            config: ScanConfiguration(callTimeoutSeconds: 1.0, maxRetries: 1)
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.outcome, .matched)
        let lookupCalls = await lookup.callCount
        XCTAssertEqual(lookupCalls, 2)
    }

    func testRepeatedTimeoutSpeaksServiceUnavailable() async {
        let glasses = FakeGlassesClient(initialState: .active)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: makeDuneDetection()))
        let lookup = FakeLookupAdapter { _, _ in
            try await Task.sleep(for: .milliseconds(400))
            return nil
        }
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history,
            config: ScanConfiguration(callTimeoutSeconds: 0.05, maxRetries: 1)
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.outcome, .failed(.serviceUnavailable))
        XCTAssertEqual(record.spokenText, "Couldn't reach the book service.")
        let lookupCalls = await lookup.callCount
        XCTAssertEqual(lookupCalls, 2)
    }

    func testSessionPauseMidScanCancelsInFlightNetworkCall() async {
        let glasses = FakeGlassesClient(initialState: .active)
        let recognizer = FakeRecognizer { _, _ in
            try await Task.sleep(for: .seconds(5))
            return RecognitionOutput(primary: Detection(domain: .none, confidence: 1.0, source: .visionModel))
        }
        let lookup = FakeLookupAdapter(result: makeDuneResult())
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history
        )
        coordinator.startMonitoringSession()
        defer { coordinator.stopMonitoringSession() }

        let scanTask = Task { await coordinator.runScan() }
        try? await Task.sleep(for: .milliseconds(50))

        // Simulate hinges closing / glasses removed mid-scan.
        await glasses.emitState(.paused)

        let record = await scanTask.value
        XCTAssertEqual(record.outcome, .failed(.cancelled))
        XCTAssertFalse(coordinator.isScanEnabled)

        let lookupCalls = await lookup.callCount
        XCTAssertEqual(lookupCalls, 0)
    }

    func testMultipleBooksSpeaksCenterPrimaryAndSavesRestToHistory() async {
        let dune = Detection(
            domain: .book,
            confidence: 0.94,
            source: .visionModel,
            book: BookIdentifiers(title: "Dune", author: "Frank Herbert"),
            centerOffset: 0.05
        )
        let foundation = Detection(
            domain: .book,
            confidence: 0.89,
            source: .visionModel,
            book: BookIdentifiers(title: "Foundation", author: "Isaac Asimov"),
            centerOffset: 0.42
        )
        let glasses = FakeGlassesClient(initialState: .active)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: dune, secondary: [foundation]))
        let lookup = FakeLookupAdapter { detection, _ in
            let title = detection.book?.title ?? ""
            return LookupResult(
                domain: .book,
                title: title,
                author: detection.book?.author,
                averageRating: 4.4,
                ratingsCount: 500,
                source: .googleBooks
            )
        }
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [lookup],
            speaker: speaker,
            historyStore: history
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.lookupResult?.title, "Dune")
        let spoken = await speaker.spokenMessages
        XCTAssertEqual(spoken.count, 1)
        XCTAssertTrue(spoken[0].hasPrefix("Dune, Frank Herbert"))

        let saved = await history.savedScans
        XCTAssertEqual(saved.map { $0.lookupResult?.title }, ["Dune", "Foundation"])
    }

    func testRoutesFoodDomainToFoodAdapterWithoutCoordinatorChanges() async {
        let foodDetection = Detection(
            domain: .food,
            confidence: 0.95,
            source: .barcode,
            food: FoodIdentifiers(name: "Greek Yogurt", barcode: "0036632026927")
        )
        let foodResult = LookupResult(
            domain: .food,
            title: "Greek Yogurt",
            averageRating: nil,
            ratingsCount: 0,
            source: .openFoodFacts
        )
        let glasses = FakeGlassesClient(initialState: .active)
        let recognizer = FakeRecognizer(output: RecognitionOutput(primary: foodDetection))
        let bookLookup = FakeLookupAdapter(domain: .book, result: makeDuneResult())
        let foodLookup = FakeLookupAdapter(domain: .food, result: foodResult)
        let speaker = FakeSpeaker()
        let history = FakeHistoryStore()

        let coordinator = ScanCoordinator(
            glassesClient: glasses,
            recognizer: recognizer,
            lookupAdapters: [bookLookup, foodLookup],
            speaker: speaker,
            historyStore: history
        )

        let record = await coordinator.runScan()

        XCTAssertEqual(record.lookupResult?.source, .openFoodFacts)
        let bookCalls = await bookLookup.callCount
        let foodCalls = await foodLookup.callCount
        XCTAssertEqual(bookCalls, 0)
        XCTAssertEqual(foodCalls, 1)
    }
}
