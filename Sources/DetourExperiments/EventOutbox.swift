import Foundation

enum OutboxTransportResult {
    case delivered(rejected: [Int: String])
    case failed(retryable: Bool, error: String, retryAfterMs: Double?)
}

// A 4xx other than 408 and 429 means the payload itself is wrong, so resending cannot help.
func statusIsRetryable(_ status: Int) -> Bool {
    if status == 408 || status == 429 { return true }
    return status < 400 || status >= 500
}

// `Retry-After` is either a number of seconds or an HTTP date. In milliseconds.
func parseRetryAfter(_ header: String?, nowMs: Double = nowInMilliseconds()) -> Double? {
    guard let value = header?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    if let seconds = Double(value), seconds.isFinite { return max(0, seconds * 1000) }
    guard let date = httpDateFormatter.date(from: value) else { return nil }
    return max(0, date.timeIntervalSince1970 * 1000 - nowMs)
}

private let httpDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return formatter
}()

typealias CancelScheduled = () -> Void
typealias OutboxScheduler = @MainActor (_ delayMs: Double, _ run: @escaping @MainActor () -> Void) -> CancelScheduled

func defaultOutboxScheduler(_ delayMs: Double, _ run: @escaping @MainActor () -> Void) -> CancelScheduled {
    let task = Task { @MainActor in
        try? await Task.sleep(nanoseconds: UInt64(max(0, delayMs) * 1_000_000))
        if !Task.isCancelled { run() }
    }
    return { task.cancel() }
}

// Every outbox that has not been stopped, so stored data can be cleared from outside the SDK.
@MainActor
final class LiveOutboxes {
    private var outboxes: [ObjectIdentifier: EventOutbox] = [:]

    func add(_ outbox: EventOutbox) {
        outboxes[ObjectIdentifier(outbox)] = outbox
    }

    func remove(_ outbox: EventOutbox) {
        outboxes[ObjectIdentifier(outbox)] = nil
    }

    func clearAll() {
        for outbox in outboxes.values { outbox.clear() }
    }
}

// A queue of events stored across launches, sent in batches, with backoff on failures.
@MainActor
final class EventOutbox {
    static let maxQueueSize = 500
    // The backend re-dates an event older than this to its arrival time, so it would count as current.
    static let maxEventAgeMs: Double = 7 * 24 * 60 * 60_000
    private static let baseRetryMs: Double = 2_000
    private static let maxRetryMs: Double = 5 * 60_000
    // A `Retry-After` may ask for more than the backoff cap, but not for longer than this.
    private static let maxRetryAfterMs: Double = 60 * 60_000

    private struct Entry {
        let id: Int
        let item: DetourJSON
    }

    private let storageKey: String
    private let storage: ExperimentsStorage?
    private let batchSize: Int
    private let timestampOf: (DetourJSON) -> Double?
    private let transport: ([DetourJSON]) async -> OutboxTransportResult
    private let onError: ((String, DetourJSON) -> Void)?
    private let schedule: OutboxScheduler
    private let now: () -> Double
    private weak var live: LiveOutboxes?

    private var queue: [Entry] = []
    private var nextEntryID = 0
    private var dropped = 0
    private var stopped = false
    private var clears = 0
    private var inFlight: Task<Void, Never>?
    private var consecutiveFailures = 0
    // While a retry is scheduled, nothing else sends: a new event or a foreground only persists.
    private(set) var retryAt: Double?
    private var cancelRetry: CancelScheduled?

    init(
        storageKey: String,
        storage: ExperimentsStorage?,
        batchSize: Int,
        keep: ((DetourJSON) -> Bool)? = nil,
        timestampOf: @escaping (DetourJSON) -> Double? = { _ in nil },
        onError: ((String, DetourJSON) -> Void)? = nil,
        live: LiveOutboxes? = nil,
        schedule: @escaping OutboxScheduler = defaultOutboxScheduler,
        now: @escaping () -> Double = nowInMilliseconds,
        transport: @escaping ([DetourJSON]) async -> OutboxTransportResult
    ) {
        self.storageKey = storageKey
        self.storage = storage
        self.batchSize = batchSize
        self.timestampOf = timestampOf
        self.onError = onError
        self.live = live
        self.schedule = schedule
        self.now = now
        self.transport = transport

        // Corrupt outbox: discarded rather than blocking every future send.
        if case let .array(stored)? = storage?.string(forKey: storageKey).flatMap(DetourJSON.parse) {
            let kept = keep.map { stored.filter($0) } ?? stored
            queue = kept.suffix(Self.maxQueueSize).map(makeEntry)
        }
        dropExpired()
        persist()
        live?.add(self)
    }

    var pendingCount: Int { queue.count }
    var droppedCount: Int { dropped }

    func enqueue(_ item: DetourJSON) {
        guard !stopped else { return }
        queue.append(makeEntry(item))
        if queue.count > Self.maxQueueSize {
            dropped += queue.count - Self.maxQueueSize
            queue = Array(queue.suffix(Self.maxQueueSize))
        }
        persist()
        _ = startFlush()
    }

    func flush() async {
        await startFlush()?.value
    }

    // Cancels the retry and sends nothing more. The stored queue stays for the next launch.
    func stop() {
        guard !stopped else { return }
        stopped = true
        cancelScheduledRetry()
        live?.remove(self)
    }

    func resume() {
        guard stopped else { return }
        stopped = false
        live?.add(self)
    }

    // Drops every pending item, in memory and in storage, and cancels the retry.
    func clear() {
        clears += 1
        queue = []
        consecutiveFailures = 0
        cancelScheduledRetry()
        storage?.removeValue(forKey: storageKey)
    }

    private func makeEntry(_ item: DetourJSON) -> Entry {
        nextEntryID += 1
        return Entry(id: nextEntryID, item: item)
    }

    private func isFresh(_ entry: Entry) -> Bool {
        guard let timestamp = timestampOf(entry.item), timestamp.isFinite else { return true }
        return now() - timestamp <= Self.maxEventAgeMs
    }

    private func dropExpired() {
        let fresh = queue.filter(isFresh)
        guard fresh.count != queue.count else { return }
        dropped += queue.count - fresh.count
        queue = fresh
        persist()
    }

    private func persist() {
        guard let storage, !stopped else { return }
        storage.set(DetourJSON.array(queue.map(\.item)).encodedString(), forKey: storageKey)
    }

    private func cancelScheduledRetry() {
        cancelRetry?()
        cancelRetry = nil
        retryAt = nil
    }

    private func scheduleRetry(retryAfterMs: Double?) {
        cancelScheduledRetry()
        let backoff = min(Self.maxRetryMs, Self.baseRetryMs * pow(2, Double(max(0, consecutiveFailures - 1))))
        let delay = min(max(backoff, retryAfterMs ?? 0), Self.maxRetryAfterMs)
        retryAt = now() + delay
        cancelRetry = schedule(delay) { [weak self] in
            guard let self else { return }
            self.cancelRetry = nil
            self.retryAt = nil
            _ = self.startFlush()
        }
    }

    private func startFlush() -> Task<Void, Never>? {
        guard !stopped else { return nil }
        if let inFlight { return inFlight }
        if let retryAt {
            // The timer may be late after a stay in the background, so a due retry runs now.
            if now() < retryAt { return nil }
            cancelScheduledRetry()
        }
        let task = Task { @MainActor in
            await self.drain()
            self.inFlight = nil
        }
        inFlight = task
        return task
    }

    private func drain() async {
        while !stopped {
            dropExpired()
            if queue.isEmpty { return }
            let batch = Array(queue.prefix(batchSize))
            let clearsAtSend = clears
            let result = await transport(batch.map(\.item))
            if stopped { return }

            // By identity: `clear` or the size limit may have removed items while the batch was out.
            let sent = Set(batch.map(\.id))
            queue.removeAll { sent.contains($0.id) }

            switch result {
            case let .delivered(rejected):
                persist()
                consecutiveFailures = 0
                for (index, entry) in batch.enumerated() {
                    if let error = rejected[index] { onError?(error, entry.item) }
                }
            case let .failed(retryable, error, retryAfterMs):
                for entry in batch { onError?(error, entry.item) }
                guard retryable else {
                    persist()
                    continue
                }
                // Back in front, in the order they were sent, unless the queue was cleared meanwhile.
                if clears == clearsAtSend {
                    queue = Array((batch + queue).suffix(Self.maxQueueSize))
                }
                consecutiveFailures += 1
                persist()
                scheduleRetry(retryAfterMs: retryAfterMs)
                return
            }
        }
    }
}
