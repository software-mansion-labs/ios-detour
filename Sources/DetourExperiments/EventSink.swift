import Foundation

// Copy of the backend schema; change both together.
private let maxOutcomeStep = 50

private let isoFormatter: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
}()

// Fields are copied one by one, so nothing but the outcome itself reaches the event.
func buildOutcomeEvent(
    metric rawMetric: String,
    value: Double?,
    step: Int?,
    experimentKey: String,
    variant: String,
    source: DetourAssignmentSource,
    timestamp: Date
) -> DetourOutcomeEvent? {
    let metric = rawMetric.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !metric.isEmpty else { return nil }
    var problem: String?
    if let value, !value.isFinite {
        problem = "value must be a finite number (received \(value))"
    } else if let step, !(1...maxOutcomeStep).contains(step) {
        problem = "step must be an integer from 1 to \(maxOutcomeStep) (received \(step))"
    }
    if let problem {
        if ExperimentsLogger.isDevBuild { ExperimentsLogger.warn("Outcome \"\(metric)\" dropped: \(problem).") }
        return nil
    }
    return DetourOutcomeEvent(
        experimentKey: experimentKey,
        variant: variant,
        source: source,
        timestamp: timestamp,
        metric: metric,
        value: value,
        step: step,
        isDev: nil
    )
}

// Older builds of the React Native SDK queued "override" for an override. Only an override may
// have no config version.
func isSendableExposure(_ stored: DetourJSON) -> Bool {
    guard case let .object(object) = stored, object["flagKey"] == nil,
          object["id"]?.stringValue != nil,
          object["experimentKey"]?.stringValue != nil,
          object["variant"]?.stringValue != nil
    else { return false }
    if object["configVersion"]?.numberValue != nil { return true }
    let source = object["source"]?.stringValue
    return source == "devOverride" || source == "override"
}

@MainActor
final class EventSink {
    static let exposureBatchSize = 50
    static let appEventBatchSize = 100

    private let headers: [String: String]
    private let sendsDevEvents: Bool
    private let isDevBuild: Bool
    private let attributes: () -> DeviceAttributes
    private let exposures: EventOutbox
    private let outcomes: EventOutbox

    init(
        apiKey: String?,
        appID: String?,
        devEvents: Bool,
        isDevBuild: Bool,
        storage: ExperimentsStorage,
        session: URLSession,
        live: LiveOutboxes?,
        deviceID: @escaping @MainActor () -> String,
        attributes: @escaping () -> DeviceAttributes,
        schedule: @escaping OutboxScheduler = defaultOutboxScheduler,
        now: @escaping () -> Double = nowInMilliseconds
    ) {
        let headers = ExperimentsConstants.headers(apiKey: apiKey, appID: appID)
        self.headers = headers
        self.sendsDevEvents = devEvents
        self.isDevBuild = isDevBuild
        self.attributes = attributes
        if !devEvents {
            ExperimentsLogger.warnOnceInDev(
                "dev-events-off",
                "Development events are off: overrides and forced variants show no data. Detour's own events still send."
            )
        }

        let logRejection: (String, DetourJSON) -> Void = { error, _ in
            if isDevBuild { ExperimentsLogger.warn("An event was not accepted: \(error)") }
        }

        exposures = EventOutbox(
            storageKey: ExperimentsConstants.exposureOutboxKey,
            storage: storage,
            batchSize: Self.exposureBatchSize,
            keep: isSendableExposure,
            timestampOf: { $0["timestamp"]?.numberValue },
            onError: logRejection,
            live: live,
            schedule: schedule,
            now: now,
            transport: { events in
                let id = deviceID()
                let withID = events.map { event -> DetourJSON in
                    guard case var .object(object) = event else { return event }
                    object["deviceId"] = .string(id)
                    return .object(object)
                }
                return await postBatch(session: session, url: ExperimentsConstants.exposuresURL, headers: headers, events: withID)
            }
        )

        outcomes = EventOutbox(
            storageKey: ExperimentsConstants.outcomeOutboxKey,
            storage: storage,
            batchSize: Self.appEventBatchSize,
            timestampOf: { $0["event"]?["timestamp"]?.numberValue },
            onError: logRejection,
            live: live,
            schedule: schedule,
            now: now,
            transport: { items in
                let id = deviceID()
                let events = items.map { item -> DetourJSON in
                    guard case var .object(appEvent)? = item["appEvent"] else { return .null }
                    appEvent["device_id"] = .string(id)
                    return .object(appEvent)
                }
                return await postBatch(session: session, url: ExperimentsConstants.appEventsURL, headers: headers, events: events)
            }
        )
    }

    var pendingCount: Int { exposures.pendingCount + outcomes.pendingCount }
    var droppedCount: Int { exposures.droppedCount + outcomes.droppedCount }

    func log(_ event: DetourExperimentEvent) {
        switch event {
        case let .exposure(exposure):
            let isDev = exposure.isDev ?? isDevBuild
            if isDev, !sendsDevEvents { return }
            var item = attributes().json
            item["type"] = .string("exposure")
            item["experimentKey"] = .string(exposure.experimentKey)
            item["variant"] = .string(exposure.variant)
            item["source"] = .string(exposure.source.rawValue)
            if let configVersion = exposure.configVersion { item["configVersion"] = .number(configVersion) }
            item["timestamp"] = .number(milliseconds(exposure.timestamp))
            if isDev { item["isDev"] = .bool(true) }
            item["id"] = .string(generateUUID())
            exposures.enqueue(.object(item))
        case let .outcome(outcome):
            let isDev = outcome.isDev ?? isDevBuild
            if isDev, !sendsDevEvents { return }
            enqueue(outcome, isDev: isDev)
        }
    }

    func flush() async {
        async let sentExposures: Void = exposures.flush()
        async let sentOutcomes: Void = outcomes.flush()
        _ = await (sentExposures, sentOutcomes)
    }

    func stop() {
        exposures.stop()
        outcomes.stop()
    }

    func resume() {
        exposures.resume()
        outcomes.resume()
    }

    private func enqueue(_ outcome: DetourOutcomeEvent, isDev: Bool) {
        // Checked before queueing: the server refuses such a name, and a retry would not help.
        if let problem = EventNames.problem(outcome.metric) {
            if isDevBuild {
                ExperimentsLogger.error(
                    "Outcome \"\(outcome.metric)\" dropped: outcomes are App Events, and \(problem)."
                )
            }
            return
        }

        var data: [String: DetourJSON] = [
            "experimentKey": .string(outcome.experimentKey),
            "variant": .string(outcome.variant),
        ]
        if let value = outcome.value { data["value"] = .number(value) }
        if let step = outcome.step { data["step"] = .number(Double(step)) }
        if isDev { data["isDev"] = .bool(true) }

        // `event_id` is minted here, not at send time, so a retried batch is deduplicated.
        let appEvent: [String: DetourJSON] = [
            "event_id": .string(generateUUID()),
            "event_name": .string(outcome.metric),
            "timestamp": .string(isoFormatter.string(from: outcome.timestamp)),
            "platform": .string("ios"),
            "data": .object(data),
        ]

        var event: [String: DetourJSON] = [
            "type": .string("outcome"),
            "experimentKey": .string(outcome.experimentKey),
            "variant": .string(outcome.variant),
            "source": .string(outcome.source.rawValue),
            "timestamp": .number(milliseconds(outcome.timestamp)),
            "metric": .string(outcome.metric),
        ]
        if let value = outcome.value { event["value"] = .number(value) }
        if let step = outcome.step { event["step"] = .number(Double(step)) }
        if isDev { event["isDev"] = .bool(true) }

        outcomes.enqueue(.object(["appEvent": .object(appEvent), "event": .object(event)]))
    }
}

private func milliseconds(_ date: Date) -> Double {
    (date.timeIntervalSince1970 * 1000).rounded(.down)
}

// A 2xx whose body is missing or malformed still means the batch arrived.
func postBatch(session: URLSession, url: URL, headers: [String: String], events: [DetourJSON]) async -> OutboxTransportResult {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (field, value) in headers {
        request.setValue(value, forHTTPHeaderField: field)
    }
    request.httpBody = DetourJSON.object(["events": .array(events)]).encoded()

    do {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            return .failed(retryable: true, error: "No HTTP response", retryAfterMs: nil)
        }
        if (200..<300).contains(http.statusCode) {
            return .delivered(rejected: readRejections(data))
        }
        return .failed(
            retryable: statusIsRetryable(http.statusCode),
            error: "Failed with status \(http.statusCode)",
            retryAfterMs: parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"))
        )
    } catch {
        return .failed(retryable: true, error: error.localizedDescription, retryAfterMs: nil)
    }
}

private func readRejections(_ data: Data) -> [Int: String] {
    guard case let .array(rejected)? = DetourJSON.parse(data)?["rejected"] else { return [:] }
    var rejections: [Int: String] = [:]
    for item in rejected {
        // `Int(_:)` traps on a number that is too large, so one that is not an integer is skipped.
        guard let number = item["index"]?.numberValue, let index = Int(exactly: number),
              let error = item["error"]?.stringValue
        else { continue }
        rejections[index] = error
    }
    return rejections
}
