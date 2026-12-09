import Foundation
import XCTest
@testable import DetourExperiments

final class InMemoryStorage: ExperimentsStorage {
    private(set) var values: [String: String] = [:]
    private(set) var writes: [String] = []
    private(set) var reads: [String] = []

    init(_ values: [String: String] = [:]) {
        self.values = values
    }

    func string(forKey key: String) -> String? {
        reads.append(key)
        return values[key]
    }

    func set(_ value: String, forKey key: String) {
        values[key] = value
        writes.append(key)
    }

    func removeValue(forKey key: String) {
        values[key] = nil
    }
}

// Answers the requests of a session made by `StubURLProtocol.session()`, so tests never reach the API.
final class StubURLProtocol: URLProtocol {
    struct Reply {
        var status: Int = 200
        var body: String = "{}"
        var headers: [String: String] = [:]
        var delay: TimeInterval = 0
        var failure: URLError.Code?
    }

    struct Recorded {
        let path: String
        let method: String
        let headers: [String: String]
        let body: DetourJSON?
    }

    private static let lock = NSLock()
    private static var replies: [String: [Reply]] = [:]
    private static var recorded: [Recorded] = []

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    // Replies are used in order; the last one repeats.
    static func reply(to url: URL, with replies: Reply...) {
        lock.lock()
        defer { lock.unlock() }
        self.replies[url.path] = replies
    }

    static func requests(to url: URL) -> [Recorded] {
        lock.lock()
        defer { lock.unlock() }
        return recorded.filter { $0.path == url.path }
    }

    static var allRequests: [Recorded] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        replies = [:]
        recorded = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }

        Self.lock.lock()
        Self.recorded.append(Recorded(
            path: url.path,
            method: request.httpMethod ?? "GET",
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.body(of: request).flatMap(DetourJSON.parse)
        ))
        var queue = Self.replies[url.path] ?? [Reply()]
        let reply = queue.count > 1 ? queue.removeFirst() : queue[0]
        Self.replies[url.path] = queue
        Self.lock.unlock()

        let respond = { [weak self] in
            guard let self else { return }
            if let failure = reply.failure {
                self.client?.urlProtocol(self, didFailWithError: URLError(failure))
                return
            }
            let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if reply.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay, execute: respond)
        } else {
            respond()
        }
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

// Runs scheduled retries only when a test says so.
@MainActor
final class ManualScheduler {
    private(set) var delays: [Double] = []
    private var runs: [(id: Int, run: @MainActor () -> Void)] = []
    private var nextID = 0

    var scheduler: OutboxScheduler {
        { [unowned self] delayMs, run in
            self.nextID += 1
            let id = self.nextID
            self.delays.append(delayMs)
            self.runs.append((id, run))
            return { [weak self] in self?.runs.removeAll { $0.id == id } }
        }
    }

    var scheduledCount: Int { runs.count }

    func runAll() {
        let current = runs
        runs = []
        current.forEach { $0.run() }
    }
}

final class TestClock {
    var nowMs: Double = 1_800_000_000_000

    func advance(byMs ms: Double) {
        nowMs += ms
    }
}

enum Fixtures {
    static func json(_ name: String) throws -> DetourJSON {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try XCTUnwrap(DetourJSON.parse(Data(contentsOf: url)))
    }
}

func remoteConfigJSON(
    version: Double = 1,
    experiments: [String: DetourJSON] = [:],
    flags: [String: DetourJSON] = [:]
) -> String {
    DetourJSON.object([
        "version": .number(version),
        "updatedAt": .string("2026-11-17T00:00:00.000Z"),
        "experiments": .object(experiments),
        "flags": .object(flags),
    ]).encodedString()
}

func ruleJSON(
    enabled: Bool = true,
    rolloutPercent: Double = 100,
    variants: [String] = ["A", "B"],
    weights: [String: Double]? = nil,
    winner: String? = nil,
    payloads: [String: DetourJSON]? = nil
) -> DetourJSON {
    var rule: [String: DetourJSON] = [
        "status": .string("running"),
        "enabled": .bool(enabled),
        "rolloutPercent": .number(rolloutPercent),
        "variants": .array(variants.map(DetourJSON.string)),
        "winner": winner.map(DetourJSON.string) ?? .null,
    ]
    if let weights { rule["variantWeights"] = .object(weights.mapValues(DetourJSON.number)) }
    if let payloads { rule["payloads"] = .object(payloads) }
    return .object(rule)
}

@MainActor
func waitFor(timeout: TimeInterval = 3, _ condition: @escaping () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}
