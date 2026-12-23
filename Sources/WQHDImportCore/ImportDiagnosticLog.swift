import Foundation

/// A deliberately narrow diagnostic projection. Free-form names, URLs, paths,
/// tokens, source bytes, and arbitrary messages have no representation here.
public struct ImportDiagnosticLogRecord: Sendable, Equatable, Codable {
    public let eventCode: String
    public let stage: String
    public let retryable: Bool
    public let byteCount: Int64?
    public let itemCount: Int?

    public init(
        eventCode: String,
        stage: String,
        retryable: Bool,
        byteCount: Int64? = nil,
        itemCount: Int? = nil
    ) throws {
        guard Self.isSafeIdentifier(eventCode, maximumUTF8Bytes: 64),
              Self.isSafeIdentifier(stage, maximumUTF8Bytes: 32),
              byteCount.map({ $0 >= 0 }) ?? true,
              itemCount.map({ $0 >= 0 }) ?? true else {
            throw ImportDiagnosticLogError.invalidRecord
        }
        self.eventCode = eventCode
        self.stage = stage
        self.retryable = retryable
        self.byteCount = byteCount
        self.itemCount = itemCount
    }

    /// Only these five keys can cross the diagnostic boundary. Unknown input
    /// fields are dropped rather than copied into a log payload.
    public static func sanitize(_ untrusted: [String: String]) throws -> ImportDiagnosticLogRecord {
        guard let eventCode = untrusted["event_code"],
              let stage = untrusted["stage"],
              let retryableText = untrusted["retryable"],
              let retryable = Bool(retryableText) else {
            throw ImportDiagnosticLogError.invalidRecord
        }
        let byteCount = try parseOptionalNonnegativeInt64(untrusted["byte_count"])
        let itemCount64 = try parseOptionalNonnegativeInt64(untrusted["item_count"])
        guard itemCount64 == nil || itemCount64! <= Int64(Int.max) else {
            throw ImportDiagnosticLogError.invalidRecord
        }
        return try ImportDiagnosticLogRecord(
            eventCode: eventCode,
            stage: stage,
            retryable: retryable,
            byteCount: byteCount,
            itemCount: itemCount64.map(Int.init)
        )
    }

    public func encodedJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    
    private enum CodingKeys: String, CodingKey {
        case eventCode
        case stage
        case retryable
        case byteCount
        case itemCount
    }

    /// Decoding uses the same validation path as ordinary construction.
    /// Unknown keys are ignored and are never represented by this model.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            eventCode: container.decode(String.self, forKey: .eventCode),
            stage: container.decode(String.self, forKey: .stage),
            retryable: container.decode(Bool.self, forKey: .retryable),
            byteCount: container.decodeIfPresent(Int64.self, forKey: .byteCount),
            itemCount: container.decodeIfPresent(Int.self, forKey: .itemCount)
        )
    }

    private static func isSafeIdentifier(_ value: String, maximumUTF8Bytes: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= maximumUTF8Bytes &&
        value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) ||
            (scalar.value >= 65 && scalar.value <= 90) ||
            (scalar.value >= 97 && scalar.value <= 122) || scalar == "_" || scalar == "-"
        }
    }

    private static func parseOptionalNonnegativeInt64(_ value: String?) throws -> Int64? {
        guard let value else { return nil }
        guard let parsed = Int64(value), parsed >= 0 else {
            throw ImportDiagnosticLogError.invalidRecord
        }
        return parsed
    }
}

public enum ImportDiagnosticLogError: Error, Equatable {
    case invalidRecord
}
