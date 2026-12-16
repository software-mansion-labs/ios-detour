import Foundation

/// When an exposure is logged for a declaration.
public enum DetourExposureMode: Sendable {
    /// The first time the result is read, and again whenever its variant changes.
    case auto
    /// Only when `logExposure()` is called.
    case manual
}

/// An experiment or a feature flag the app reads.
public protocol DetourDeclaration: Sendable {
    var key: String { get }
}

/// An A/B/n experiment. `A` is the control variant.
public struct DetourExperiment: DetourDeclaration, Hashable {
    public let key: String
    public let variants: [String]
    public let exposure: DetourExposureMode
    /// The outcome metrics the experiment reports. The SDK does not send or check them.
    public let metrics: [String]
    public let payloads: [String: [String: DetourJSON]]

    public init(
        key: String,
        variants: [String] = ["A", "B"],
        exposure: DetourExposureMode = .auto,
        metrics: [String] = [],
        payloads: [String: [String: DetourJSON]] = [:]
    ) {
        self.key = key
        self.variants = variants
        self.exposure = exposure
        self.metrics = metrics
        self.payloads = payloads
    }
}

/// A feature flag. `A` is the flag off, any other variant is it on.
public struct DetourFlag: DetourDeclaration, Hashable {
    public let key: String
    public let variants: [String]
    public let defaultVariant: String
    public let exposure: DetourExposureMode
    public let payloads: [String: [String: DetourJSON]]

    public init(
        key: String,
        variants: [String] = ["A", "B"],
        defaultVariant: String = "A",
        exposure: DetourExposureMode = .auto,
        payloads: [String: [String: DetourJSON]] = [:]
    ) {
        self.key = key
        self.variants = variants
        self.defaultVariant = defaultVariant
        self.exposure = exposure
        self.payloads = payloads
    }
}

/// Why a device got its variant.
public enum DetourAssignmentSource: String, Sendable, Codable {
    case devOverride
    case remote
    case paused
    case untargeted
    case notEnrolled
    case remoteWinner
    case undeclared
    case `default`

    /// Only these sources mean the device is in a variant group. Counting the others would inflate a group.
    var sendsExposure: Bool {
        self == .remote || self == .devOverride
    }
}

public struct DetourExposureEvent: Sendable, Equatable {
    public let experimentKey: String
    public let variant: String
    public let source: DetourAssignmentSource
    public let configVersion: Double?
    public let timestamp: Date
    public let isDev: Bool?
}

public struct DetourOutcomeEvent: Sendable, Equatable {
    public let experimentKey: String
    public let variant: String
    public let source: DetourAssignmentSource
    public let timestamp: Date
    public let metric: String
    public let value: Double?
    public let step: Int?
    public let isDev: Bool?
}

public enum DetourExperimentEvent: Sendable, Equatable {
    case exposure(DetourExposureEvent)
    case outcome(DetourOutcomeEvent)
}

// A payload from the remote config wins when it is an object. Otherwise the declared one is used.
func resolvePayload(declared: [String: DetourJSON]?, remote: DetourJSON?) -> [String: DetourJSON]? {
    if let remoteObject = remote?.objectValue { return remoteObject }
    return declared
}
