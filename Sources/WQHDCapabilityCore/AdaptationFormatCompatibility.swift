import Foundation

public enum AdaptationFormatVerificationState: String, Codable, Hashable, Sendable {
    case verified = "FORMAT_VERIFIED"
    case unknown = "UNKNOWN"
    case invalid = "INVALID"
}

public enum AdaptationRoundTripVerificationState: String, Codable, Hashable, Sendable {
    case notTested = "NOT_TESTED"
    case verified = "VERIFIED"
    case failed = "FAILED"
    case unknown = "UNKNOWN"
}

public struct AdaptationRawFieldSpan: Codable, Hashable, Sendable {
    public let fieldID: String
    public let offset: Int
    public let length: Int

    public init(fieldID: String, offset: Int, length: Int) {
        self.fieldID = fieldID
        self.offset = offset
        self.length = length
    }

    public func isValid(for byteCount: Int) -> Bool {
        guard !fieldID.isEmpty, fieldID.utf8.count <= 256, offset >= 0, length > 0 else { return false }
        let end = offset.addingReportingOverflow(length)
        return !end.overflow && end.partialValue <= byteCount
    }
}

public struct AdaptationRawFieldSpanVerification: Codable, Hashable, Sendable {
    public let state: AdaptationRoundTripVerificationState
    public let verifiedFieldIDs: [String]
    public let issues: [AdaptationValidationIssue]
}

public struct AdaptationFormatRoundTripVerifier: Sendable {
    public init() {}

    /// Compares the exact original byte spans against a separately produced candidate byte stream.
    /// It does not serialize parsed values and cannot itself create a candidate stream.
    public func verify(original: Data, candidate: Data, spans: [AdaptationRawFieldSpan]) -> AdaptationRawFieldSpanVerification {
        verify(original: original, candidate: candidate, originalSpans: spans, candidateSpans: spans)
    }

    /// Allows offsets to move when known fields change length, while requiring each unknown
    /// field's exact original byte sequence to appear at its separately located candidate span.
    public func verify(original: Data, candidate: Data,
                       originalSpans: [AdaptationRawFieldSpan],
                       candidateSpans: [AdaptationRawFieldSpan]) -> AdaptationRawFieldSpanVerification {
        guard !originalSpans.isEmpty, originalSpans.count == candidateSpans.count else {
            return .init(state: .unknown, verifiedFieldIDs: [],
                         issues: [.init(code: "WQADP-FMT-015", status: .unknown, path: "unknown_fields")])
        }
        func validNonOverlapping(_ spans: [AdaptationRawFieldSpan], byteCount: Int) -> Bool {
            let sorted = spans.sorted { ($0.offset, $0.length, $0.fieldID) < ($1.offset, $1.length, $1.fieldID) }
            var previousEnd = 0
            var ids = Set<String>()
            for span in sorted {
                guard span.isValid(for: byteCount), span.offset >= previousEnd,
                      ids.insert(span.fieldID).inserted else { return false }
                previousEnd = span.offset + span.length
            }
            return true
        }
        guard validNonOverlapping(originalSpans, byteCount: original.count),
              validNonOverlapping(candidateSpans, byteCount: candidate.count) else {
            return .init(state: .failed, verifiedFieldIDs: [],
                         issues: [.init(code: "WQADP-FMT-014", status: .fail, path: "unknown_fields")])
        }
        let originals = Dictionary(uniqueKeysWithValues: originalSpans.map { ($0.fieldID, $0) })
        let candidates = Dictionary(uniqueKeysWithValues: candidateSpans.map { ($0.fieldID, $0) })
        guard Set(originals.keys) == Set(candidates.keys) else {
            return .init(state: .failed, verifiedFieldIDs: [],
                         issues: [.init(code: "WQADP-FMT-014", status: .fail, path: "unknown_fields")])
        }
        for id in originals.keys.sorted() {
            guard let source = originals[id], let target = candidates[id],
                  source.length == target.length,
                  original.subdata(in: source.offset..<(source.offset + source.length)) ==
                    candidate.subdata(in: target.offset..<(target.offset + target.length)) else {
                return .init(state: .failed, verifiedFieldIDs: [],
                             issues: [.init(code: "WQADP-FMT-014", status: .fail, path: id)])
            }
        }
        return .init(state: .verified, verifiedFieldIDs: originals.keys.sorted(),
                     issues: [.init(code: "WQADP-FMT-015", status: .pass, path: "unknown_fields")])
    }
}

public struct AdaptationFormatProfileCompatibilityDescriptor: Sendable, Equatable {
    public let parserProfileID: String
    public let supportedParserProfileVersions: Set<String>
    public let supportedProfileRevisions: Set<Int>
    public let schemaVersions: Set<String>
    public let containers: Set<String>
    public let encodings: Set<String>

    public init(parserProfileID: String, supportedParserProfileVersions: Set<String>,
                supportedProfileRevisions: Set<Int>, schemaVersions: Set<String>,
                containers: Set<String>, encodings: Set<String>) {
        self.parserProfileID = parserProfileID
        self.supportedParserProfileVersions = supportedParserProfileVersions
        self.supportedProfileRevisions = supportedProfileRevisions
        self.schemaVersions = schemaVersions
        self.containers = Set(containers.map { $0.uppercased() })
        self.encodings = Set(encodings.map { AdaptationFormatParserRegistration.canonicalEncoding($0) })
    }

    public func supports(_ profile: AdaptationDataFormatProfile) -> Bool {
        parserProfileID == profile.parserProfileID &&
        supportedParserProfileVersions.contains(profile.parserProfileVersion) &&
        supportedProfileRevisions.contains(profile.revision) &&
        schemaVersions.contains(profile.schemaVersion) &&
        containers.contains(profile.containerFormat.uppercased()) &&
        encodings.contains(AdaptationFormatParserRegistration.canonicalEncoding(profile.encoding))
    }
}

public struct AdaptationFormatProfileCompatibilityValidator: Sendable {
    public init() {}

    public func validate(_ profile: AdaptationDataFormatProfile,
                         against descriptor: AdaptationFormatProfileCompatibilityDescriptor?) -> AdaptationValidationResult {
        guard let descriptor else {
            return .init(status: .unknown, issues: [
                .init(code: "WQADP-FMT-002", status: .unknown, path: profile.formatID)
            ])
        }
        guard !profile.formatID.isEmpty, profile.revision > 0,
              !profile.schemaVersion.isEmpty, profile.schemaVersion.utf8.count <= 128,
              !profile.parserProfileID.isEmpty, profile.parserProfileVersion != "UNKNOWN" else {
            return .init(status: .fail, issues: [
                .init(code: "WQADP-FMT-006", status: .fail, path: profile.formatID)
            ])
        }
        guard descriptor.supports(profile) else {
            return .init(status: .unknown, issues: [
                .init(code: "WQADP-FMT-002", status: .unknown, path: profile.formatID)
            ])
        }
        return .init(status: .pass, issues: [])
    }
}
