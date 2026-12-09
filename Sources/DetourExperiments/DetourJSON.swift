import Foundation

/// A JSON value: a payload of a variant, or any other value the remote config carries.
public enum DetourJSON: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([DetourJSON])
    case object([String: DetourJSON])

    public subscript(key: String) -> DetourJSON? {
        if case let .object(object) = self { return object[key] }
        return nil
    }

    public var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    public var numberValue: Double? {
        if case let .number(value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    public var arrayValue: [DetourJSON]? {
        if case let .array(value) = self { return value }
        return nil
    }

    public var objectValue: [String: DetourJSON]? {
        if case let .object(value) = self { return value }
        return nil
    }

    static func parse(_ data: Data) -> DetourJSON? {
        try? JSONDecoder().decode(DetourJSON.self, from: data)
    }

    static func parse(_ string: String) -> DetourJSON? {
        parse(Data(string.utf8))
    }

    func encoded() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data("null".utf8)
    }

    func encodedString() -> String {
        String(decoding: encoded(), as: UTF8.self)
    }
}

extension DetourJSON: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([DetourJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: DetourJSON].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case let .bool(value):
            try container.encode(value)
        case let .number(value):
            // Whole numbers are written without a fraction, as JavaScript writes them.
            if value.rounded() == value, abs(value) <= 9_007_199_254_740_992 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case let .string(value):
            try container.encode(value)
        case let .array(value):
            try container.encode(value)
        case let .object(value):
            try container.encode(value)
        }
    }
}
