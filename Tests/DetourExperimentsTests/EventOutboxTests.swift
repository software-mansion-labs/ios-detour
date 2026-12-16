import XCTest
@testable import DetourExperiments

@MainActor
final class EventOutboxTests: XCTestCase {
    private var storage: InMemoryStorage!
    private var scheduler: ManualScheduler!
    private var clock: TestClock!
    private var sent: [[DetourJSON]] = []
    private var replies: [OutboxTransportResult] = []

    override func setUp() {
        super.setUp()
        storage = InMemoryStorage()
        scheduler = ManualScheduler()
        clock = TestClock()
        sent = []
        replies = []
    }

    private func item(_ id: Int, timestamp: Double? = nil) -> DetourJSON {
        var object: [String: DetourJSON] = ["id": .number(Double(id))]
        if let timestamp { object["timestamp"] = .number(timestamp) }
        return .object(object)
    }

    private func makeOutbox(batchSize: Int = 50, live: LiveOutboxes? = nil) -> EventOutbox {
        EventOutbox(
            storageKey: "outbox",
            storage: storage,
            batchSize: batchSize,
            timestampOf: { $0["timestamp"]?.numberValue },
            live: live,
            schedule: scheduler.scheduler,
            now: { [clock] in clock!.nowMs },
            transport: { [unowned self] items in
                self.sent.append(items)
                return self.replies.isEmpty ? .delivered(rejected: [:]) : self.replies.removeFirst()
            }
        )
    }

    private var stored: DetourJSON? {
        storage.values["outbox"].flatMap(DetourJSON.parse)
    }

    func testSendsAnEventAndEmptiesTheStoredQueue() async {
        let outbox = makeOutbox()
        outbox.enqueue(item(1))
        await outbox.flush()

        XCTAssertEqual(sent, [[item(1)]])
        XCTAssertEqual(outbox.pendingCount, 0)
        XCTAssertEqual(stored, .array([]))
    }

    func testReadsTheStoredBacklogBackBeforeItSends() async {
        storage.set(DetourJSON.array([item(1), item(2)]).encodedString(), forKey: "outbox")
        let outbox = makeOutbox()
        outbox.enqueue(item(3))
        await outbox.flush()

        XCTAssertEqual(sent, [[item(1), item(2), item(3)]])
    }

    func testSendsInBatches() async {
        let outbox = makeOutbox(batchSize: 2)
        for id in 1...5 { outbox.enqueue(item(id)) }
        await outbox.flush()
        await outbox.flush()

        XCTAssertEqual(sent.flatMap { $0 }, (1...5).map { item($0) })
        XCTAssertTrue(sent.allSatisfy { $0.count <= 2 })
    }

    func testA4xxAnswerDropsTheBatchAndA5xxAnswerKeepsIt() async {
        let outbox = makeOutbox()
        replies = [.failed(retryable: statusIsRetryable(400), error: "400", retryAfterMs: nil)]
        outbox.enqueue(item(1))
        await outbox.flush()
        XCTAssertEqual(outbox.pendingCount, 0)
        XCTAssertEqual(scheduler.scheduledCount, 0)

        replies = [.failed(retryable: statusIsRetryable(503), error: "503", retryAfterMs: nil)]
        outbox.enqueue(item(2))
        await outbox.flush()
        XCTAssertEqual(outbox.pendingCount, 1)
        XCTAssertEqual(scheduler.scheduledCount, 1)
        XCTAssertEqual(stored, .array([item(2)]))
    }

    func testStatusesThatAreRetried() {
        XCTAssertTrue(statusIsRetryable(408))
        XCTAssertTrue(statusIsRetryable(429))
        XCTAssertTrue(statusIsRetryable(500))
        XCTAssertFalse(statusIsRetryable(400))
        XCTAssertFalse(statusIsRetryable(413))
    }

    func testANewEventOrAFlushOnlyPersistsWhileARetryIsScheduled() async {
        let outbox = makeOutbox()
        replies = [.failed(retryable: true, error: "503", retryAfterMs: nil)]
        outbox.enqueue(item(1))
        await outbox.flush()
        XCTAssertEqual(sent.count, 1)

        outbox.enqueue(item(2))
        await outbox.flush()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(stored, .array([item(1), item(2)]))

        scheduler.runAll()
        await outbox.flush()
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.last, [item(1), item(2)])
        XCTAssertEqual(outbox.pendingCount, 0)
    }

    func testBacksOffExponentially() async {
        let outbox = makeOutbox()
        replies = Array(repeating: .failed(retryable: true, error: "503", retryAfterMs: nil), count: 3)
        outbox.enqueue(item(1))
        await outbox.flush()
        scheduler.runAll()
        await outbox.flush()
        scheduler.runAll()
        await outbox.flush()

        XCTAssertEqual(scheduler.delays, [2_000, 4_000, 8_000])
    }

    func testWaitsAtLeastAsLongAsRetryAfterAsks() async {
        let outbox = makeOutbox()
        replies = [.failed(retryable: true, error: "429", retryAfterMs: parseRetryAfter("90"))]
        outbox.enqueue(item(1))
        await outbox.flush()

        XCTAssertEqual(scheduler.delays, [90_000])
    }

    func testReadsRetryAfterAsSecondsOrAnHTTPDate() {
        let now = 1_800_000_000_000.0
        XCTAssertEqual(parseRetryAfter("1.5", nowMs: now), 1_500)
        XCTAssertEqual(parseRetryAfter("0", nowMs: now), 0)
        XCTAssertEqual(parseRetryAfter("-3", nowMs: now), 0)
        XCTAssertNil(parseRetryAfter("", nowMs: now))
        XCTAssertNil(parseRetryAfter("soon", nowMs: now))
        // Wed, 21 Oct 2015 07:28:00 GMT is 1445412480 s after the epoch.
        let dateNow = (1_445_412_480.0 - 30) * 1000
        XCTAssertEqual(parseRetryAfter("Wed, 21 Oct 2015 07:28:00 GMT", nowMs: dateNow), 30_000)
        XCTAssertEqual(parseRetryAfter("Wed, 21 Oct 2015 07:28:00 GMT", nowMs: dateNow + 60_000), 0)
    }

    func testCapsTheRetryAfterAtAnHour() async {
        let outbox = makeOutbox()
        let hourMs: Double = 3_600_000
        replies = [.failed(retryable: true, error: "429", retryAfterMs: 5 * hourMs)]
        outbox.enqueue(item(1))
        await outbox.flush()

        XCTAssertEqual(scheduler.delays, [hourMs])
    }

    func testARetryThatIsDueRunsOnTheNextFlush() async {
        let outbox = makeOutbox()
        replies = [.failed(retryable: true, error: "503", retryAfterMs: nil)]
        outbox.enqueue(item(1))
        await outbox.flush()

        clock.advance(byMs: 2_000)
        await outbox.flush()

        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(scheduler.scheduledCount, 0)
    }

    func testStopCancelsTheRetryAndSendsNothingMore() async {
        let outbox = makeOutbox()
        replies = [.failed(retryable: true, error: "503", retryAfterMs: nil)]
        outbox.enqueue(item(1))
        await outbox.flush()

        outbox.stop()
        XCTAssertEqual(scheduler.scheduledCount, 0)
        outbox.enqueue(item(2))
        clock.advance(byMs: 60_000)
        await outbox.flush()

        XCTAssertEqual(sent.count, 1)
        // The stored queue stays for the next launch.
        XCTAssertEqual(stored, .array([item(1)]))
    }

    func testClearDropsTheQueueInMemoryAndInStorage() async {
        let live = LiveOutboxes()
        let outbox = makeOutbox(live: live)
        replies = [.failed(retryable: true, error: "503", retryAfterMs: nil)]
        outbox.enqueue(item(1))
        await outbox.flush()

        live.clearAll()

        XCTAssertEqual(outbox.pendingCount, 0)
        XCTAssertNil(storage.values["outbox"])
        XCTAssertEqual(scheduler.scheduledCount, 0)
    }

    func testDropsAnEventOlderThanSevenDays() async {
        let outbox = makeOutbox()
        outbox.enqueue(item(1, timestamp: clock.nowMs))
        replies = [.failed(retryable: true, error: "503", retryAfterMs: nil)]
        await outbox.flush()

        clock.advance(byMs: EventOutbox.maxEventAgeMs + 1)
        scheduler.runAll()
        await outbox.flush()

        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(outbox.pendingCount, 0)
        XCTAssertEqual(outbox.droppedCount, 1)
    }

    func testDropsExpiredEventsWhenTheStoredQueueIsRead() {
        storage.set(DetourJSON.array([item(1, timestamp: clock.nowMs - EventOutbox.maxEventAgeMs - 1), item(2, timestamp: clock.nowMs)]).encodedString(), forKey: "outbox")
        let outbox = makeOutbox()

        XCTAssertEqual(outbox.pendingCount, 1)
        XCTAssertEqual(outbox.droppedCount, 1)
    }

    func testSkipsARejectionWhoseIndexIsNotAnInteger() async {
        StubURLProtocol.reset()
        defer { StubURLProtocol.reset() }
        StubURLProtocol.reply(to: ExperimentsConstants.exposuresURL, with: .init(body: """
        {"rejected":[{"index":1e300,"error":"too big"},{"index":0.5,"error":"a fraction"},{"index":1,"error":"bad variant"}]}
        """))

        let result = await postBatch(
            session: StubURLProtocol.session(),
            url: ExperimentsConstants.exposuresURL,
            headers: [:],
            events: [item(1), item(2)]
        )

        guard case let .delivered(rejected) = result else { return XCTFail("The batch was not delivered.") }
        XCTAssertEqual(rejected, [1: "bad variant"])
    }

    func testKeepsTheNewestFiveHundredEvents() async {
        let outbox = makeOutbox()
        replies = [.failed(retryable: true, error: "503", retryAfterMs: nil)]
        outbox.enqueue(item(0))
        await outbox.flush()
        // A retry is scheduled, so these only persist.
        for id in 1...EventOutbox.maxQueueSize + 2 { outbox.enqueue(item(id)) }

        XCTAssertEqual(outbox.pendingCount, EventOutbox.maxQueueSize)
        XCTAssertEqual(outbox.droppedCount, 3)
        XCTAssertEqual(stored?.arrayValue?.first, item(3))
    }
}
