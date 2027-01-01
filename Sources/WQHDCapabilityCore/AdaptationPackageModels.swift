import Foundation

public enum AdaptationValidationStatus: String, Codable, Hashable, Sendable {
    case pass = "PASS", fail = "FAIL", unknown = "UNKNOWN", quarantined = "QUARANTINED", blocked = "BLOCKED"
}
public enum AdaptationTrustState: String, Codable, Hashable, Sendable {
    case verified = "VERIFIED", missing = "MISSING", invalid = "INVALID", unknown = "UNKNOWN", revoked = "REVOKED", expired = "EXPIRED", clockRollbackDetected = "CLOCK_ROLLBACK_DETECTED"
}
public enum AdaptationFreshnessState: String, Codable, Hashable, Sendable {
    case current = "CURRENT", stale = "STALE", unknown = "UNKNOWN", conflict = "CONFLICT"
}
public enum AdaptationJSONValue: Codable, Equatable, Sendable {
    case object([String: AdaptationJSONValue]), array([AdaptationJSONValue]), string(String)
    case number(Double), bool(Bool), null
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([AdaptationJSONValue].self) { self = .array(v) }
        else if let v = try? c.decode([String: AdaptationJSONValue].self) { self = .object(v) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value.") }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    public var objectValue: [String: AdaptationJSONValue]? { if case .object(let v) = self { return v }; return nil }
    public var arrayValue: [AdaptationJSONValue]? { if case .array(let v) = self { return v }; return nil }
    public var stringValue: String? { if case .string(let v) = self { return v }; return nil }
    public var boolValue: Bool? { if case .bool(let v) = self { return v }; return nil }
}
public struct AdaptationResourceBudget: Sendable, Equatable {
    public let maximumBytes: Int
    public let maximumDepth: Int
    public let maximumNodes: Int
    public let maximumStringBytes: Int
    public let maximumArrayItems: Int
    public let maximumMembers: Int
    public let maximumTokens: Int
    public let maximumWorkUnits: Int

    public init(maximumBytes: Int, maximumDepth: Int, maximumNodes: Int,
                maximumStringBytes: Int, maximumArrayItems: Int) {
        self.maximumBytes = maximumBytes
        self.maximumDepth = maximumDepth
        self.maximumNodes = maximumNodes
        self.maximumStringBytes = maximumStringBytes
        self.maximumArrayItems = maximumArrayItems
        self.maximumMembers = min(max(0, maximumArrayItems), max(0, maximumNodes))
        self.maximumTokens = max(0, maximumBytes)
        let nodeLimit = max(0, maximumNodes)
        let memberLimit = min(max(0, maximumArrayItems), nodeLimit)
        let tokenLimit = max(0, maximumBytes)
        let (nodeAndMember, firstOverflow) = nodeLimit.addingReportingOverflow(memberLimit)
        let (totalWork, secondOverflow) = nodeAndMember.addingReportingOverflow(tokenLimit)
        self.maximumWorkUnits = firstOverflow || secondOverflow ? Int.max : totalWork
    }

    public init(maximumBytes: Int, maximumDepth: Int, maximumNodes: Int,
                maximumStringBytes: Int, maximumArrayItems: Int,
                maximumMembers: Int, maximumTokens: Int, maximumWorkUnits: Int) {
        self.maximumBytes = maximumBytes
        self.maximumDepth = maximumDepth
        self.maximumNodes = maximumNodes
        self.maximumStringBytes = maximumStringBytes
        self.maximumArrayItems = maximumArrayItems
        self.maximumMembers = maximumMembers
        self.maximumTokens = maximumTokens
        self.maximumWorkUnits = maximumWorkUnits
    }

    public var isValid: Bool {
        maximumBytes > 0 && maximumDepth > 0 && maximumNodes > 0 &&
        maximumStringBytes > 0 && maximumArrayItems > 0 &&
        maximumMembers > 0 && maximumMembers <= maximumArrayItems &&
        maximumMembers <= maximumNodes &&
        maximumTokens > 0 && maximumTokens <= maximumBytes &&
        maximumWorkUnits > 0
    }
}
public struct AdaptationPackageEnvelope: Sendable, Equatable {
    public let rawBytes: Data
    public let rawSHA256: String?
    public let root: AdaptationJSONValue
    public let parserVersion: String
    public let rawSyntaxTree: AdaptationJSONRawSyntaxTree?
    public init(rawBytes: Data, rawSHA256: String?, root: AdaptationJSONValue,
                parserVersion: String = "1", rawSyntaxTree: AdaptationJSONRawSyntaxTree? = nil) {
        self.rawBytes = rawBytes; self.rawSHA256 = rawSHA256; self.root = root
        self.parserVersion = parserVersion; self.rawSyntaxTree = rawSyntaxTree
    }
}
public struct AdaptationValidationIssue: Codable, Hashable, Sendable {
    public let code: String
    public let status: AdaptationValidationStatus
    public let path: String
    public init(code: String, status: AdaptationValidationStatus, path: String) {
        self.code = code; self.status = status; self.path = path
    }
}
public struct AdaptationTrustSnapshot: Codable, Hashable, Sendable {
    public let snapshotID: String
    public let signatureState: AdaptationTrustState
    public let publisherState: AdaptationTrustState
    public let digestState: AdaptationTrustState
    public let revocationState: AdaptationTrustState
    public let timeState: AdaptationTrustState
    public let revisionState: AdaptationTrustState
    public let evaluatedAt: Date?
    public init(snapshotID: String, signatureState: AdaptationTrustState = .unknown,
                publisherState: AdaptationTrustState = .unknown, digestState: AdaptationTrustState = .unknown,
                revocationState: AdaptationTrustState = .unknown, timeState: AdaptationTrustState = .unknown,
                revisionState: AdaptationTrustState = .unknown, evaluatedAt: Date? = nil) {
        self.snapshotID = snapshotID; self.signatureState = signatureState; self.publisherState = publisherState
        self.digestState = digestState; self.revocationState = revocationState; self.timeState = timeState
        self.revisionState = revisionState; self.evaluatedAt = evaluatedAt
    }
}
public struct AdaptationTrustResult: Codable, Hashable, Sendable {
    public let status: AdaptationValidationStatus
    public let states: AdaptationTrustSnapshot
    public let issues: [AdaptationValidationIssue]
}
public struct AdaptationChangeSnapshot: Codable, Hashable, Sendable {
    public let eventID: String
    public let changedDimensions: Set<String>
    public let scopeID: String
    public init(eventID: String, changedDimensions: Set<String>, scopeID: String) {
        self.eventID = eventID; self.changedDimensions = changedDimensions; self.scopeID = scopeID
    }
}
public struct AdaptationFreshnessResult: Codable, Hashable, Sendable {
    public let state: AdaptationFreshnessState
    public let invalidatedDimensions: [String]
    public let retainedHistoryReadOnly: Bool
}
public struct AdaptationIdentityValidationInput: Sendable {
    public let snapshot: TargetAppIdentitySnapshot
    public let applicability: TargetAppApplicability
    public let evidence: [EvidenceRecord]
    public let evaluatedAt: Date
    public init(snapshot: TargetAppIdentitySnapshot, applicability: TargetAppApplicability,
                evidence: [EvidenceRecord], evaluatedAt: Date) {
        self.snapshot = snapshot; self.applicability = applicability
        self.evidence = evidence; self.evaluatedAt = evaluatedAt
    }
}
public struct AdaptationPackageValidationContext: Sendable {
    public let identity: AdaptationIdentityValidationInput?
    public let evidenceRecords: [EvidenceRecord]?
    public let evidenceScope: TargetScope?
    public let evaluatedAt: Date
    public let observedInvalidatingEvents: Set<String>
    public let observedKeyStates: [String: AdaptationObservedKeyState]
    public let activeFeatureIDs: Set<String>?
    public let formatSamples: [String: Data]
    public let formatParserRegistry: AdaptationFormatParserRegistry?
    public let compressionInspector: AdaptationCompressionEvidenceInspector?
    public let semanticRuleRegistry: AdaptationSemanticRuleRegistry?
    public init(identity: AdaptationIdentityValidationInput? = nil, evidenceRecords: [EvidenceRecord]? = nil,
                evidenceScope: TargetScope? = nil, evaluatedAt: Date,
                observedInvalidatingEvents: Set<String> = [],
                observedKeyStates: [String: AdaptationObservedKeyState] = [:],
                activeFeatureIDs: Set<String>? = nil, formatSamples: [String: Data] = [:],
                formatParserRegistry: AdaptationFormatParserRegistry? = nil,
                compressionInspector: AdaptationCompressionEvidenceInspector? = nil,
                semanticRuleRegistry: AdaptationSemanticRuleRegistry? = nil) {
        self.identity = identity; self.evidenceRecords = evidenceRecords; self.evidenceScope = evidenceScope
        self.evaluatedAt = evaluatedAt; self.observedInvalidatingEvents = observedInvalidatingEvents
        self.observedKeyStates = observedKeyStates; self.activeFeatureIDs = activeFeatureIDs
        self.formatSamples = formatSamples; self.formatParserRegistry = formatParserRegistry
        self.compressionInspector = compressionInspector; self.semanticRuleRegistry = semanticRuleRegistry
    }
}
public struct AdaptationPackageValidationReport: Codable, Hashable, Sendable {
    public let status: AdaptationValidationStatus
    public let issues: [AdaptationValidationIssue]
    public let trust: AdaptationTrustResult
    public let freshness: AdaptationFreshnessResult
    public let manifestTemporal: AdaptationManifestTemporalResult?\n    public let identity: AdaptationIdentityMatchResult?
    public let featureGraphs: [AdaptationFeatureGraphResult]
    public let formatProfiles: [AdaptationValidationResult]
    public let formatSamples: [String: AdaptationFormatSampleResult]
    public let rawFormatSamples: [String: Data]
    public let evidenceLedger: AdaptationEvidenceLedgerResult?
    public let recommendations: AdaptationRecommendationPresentation?
    public init(status: AdaptationValidationStatus, issues: [AdaptationValidationIssue],
                trust: AdaptationTrustResult, freshness: AdaptationFreshnessResult,
                manifestTemporal: AdaptationManifestTemporalResult? = nil,\n                identity: AdaptationIdentityMatchResult? = nil,
                featureGraphs: [AdaptationFeatureGraphResult] = [],
                formatProfiles: [AdaptationValidationResult] = [],
                formatSamples: [String: AdaptationFormatSampleResult] = [:],
                rawFormatSamples: [String: Data] = [:], evidenceLedger: AdaptationEvidenceLedgerResult? = nil,
                recommendations: AdaptationRecommendationPresentation? = .init(items: [], isAdvisoryOnly: true)) {
        self.status = status; self.issues = issues; self.trust = trust; self.freshness = freshness
        self.manifestTemporal = manifestTemporal; self.identity = identity; self.featureGraphs = featureGraphs
        self.formatProfiles = formatProfiles; self.formatSamples = formatSamples
        self.rawFormatSamples = rawFormatSamples; self.evidenceLedger = evidenceLedger
        self.recommendations = recommendations
    }
}
public enum AdaptationKeyRole: String, Codable, Hashable, CaseIterable, Sendable {
    case required = "REQUIRED", optional = "OPTIONAL", dependency = "DEPENDENCY"
    case conflict = "CONFLICT", derived = "DERIVED", observationOnly = "OBSERVATION_ONLY"
}
public enum AdaptationPresenceSemantics: String, Codable, Hashable, CaseIterable, Sendable {
    case absentIsDefault = "ABSENT_IS_DEFAULT", absentIsDisabled = "ABSENT_IS_DISABLED"
    case absentIsInvalid = "ABSENT_IS_INVALID", unknown = "UNKNOWN"
}
public enum AdaptationWritePolicy: String, Codable, Hashable, CaseIterable, Sendable {
    case forbidden = "FORBIDDEN", readOnly = "READ_ONLY", allowed = "ALLOWED", unknown = "UNKNOWN"
}
public struct AdaptationFeatureKeyDefinition: Codable, Hashable, Sendable {
    public let keyID: String
    public let keyPath: String?
    public let role: AdaptationKeyRole
    public let valueType: String
    public let allowedValues: [AdaptationJSONValue]
    public let constraints: [String]
    public let defaultState: AdaptationJSONValue?
    public let presenceSemantics: AdaptationPresenceSemantics
    public let formatProfileRef: String?
    public let evidenceRefs: [String]
    public let pathLocation: AdaptationPathLocation?
    public let writePolicy: AdaptationWritePolicy
    public let restoreSemantics: String?
    public init(keyID: String, keyPath: String? = nil, role: AdaptationKeyRole, valueType: String,
                allowedValues: [AdaptationJSONValue] = [], constraints: [String] = [],
                defaultState: AdaptationJSONValue? = nil, presenceSemantics: AdaptationPresenceSemantics,
                formatProfileRef: String? = nil, evidenceRefs: [String] = [],
                pathLocation: AdaptationPathLocation? = nil,
                writePolicy: AdaptationWritePolicy = .forbidden, restoreSemantics: String? = nil) {
        self.keyID = keyID; self.keyPath = keyPath; self.role = role; self.valueType = valueType
        self.allowedValues = allowedValues; self.constraints = constraints; self.defaultState = defaultState
        self.presenceSemantics = presenceSemantics; self.formatProfileRef = formatProfileRef
        self.evidenceRefs = evidenceRefs; self.pathLocation = pathLocation
        self.writePolicy = writePolicy; self.restoreSemantics = restoreSemantics
    }
    public var isStructurallyValid: Bool {
        !keyID.isEmpty && keyID.utf8.count <= 128 && (keyPath.map { $0.utf8.count <= 1024 } ?? true) &&
        !valueType.isEmpty && valueType.utf8.count <= 64 && allowedValues.count <= 256 &&
        constraints.count <= 64 && evidenceRefs.count <= 128 &&
        (role != .derived && role != .observationOnly || writePolicy == .forbidden)
    }
}
public struct AdaptationDataFormatProfile: Codable, Hashable, Sendable {
    public let formatID: String
    public let revision: Int
    public let containerFormat: String
    public let encoding: String
    public let schemaVersion: String
    public let compressionState: String
    public let encryptionState: String
    public let parserProfileID: String
    public let parserProfileVersion: String
    public let maximumLength: Int?
    public let maximumDepth: Int?
    public let maximumEntries: Int?
    public let duplicateKeyPolicy: String
    public let unknownFieldPolicy: String
    public let truncationPolicy: String
    public let roundTripGuarantee: String
    public let semanticValidationRules: [String]
    public let evidenceRefs: [String]
    public init(formatID: String, revision: Int, containerFormat: String, encoding: String,
                schemaVersion: String, compressionState: String = "UNKNOWN", encryptionState: String = "UNKNOWN",
                parserProfileID: String, parserProfileVersion: String = "UNKNOWN",
                maximumLength: Int? = nil, maximumDepth: Int? = nil, maximumEntries: Int? = nil,
                duplicateKeyPolicy: String = "UNKNOWN", unknownFieldPolicy: String = "UNKNOWN",
                truncationPolicy: String = "UNKNOWN", roundTripGuarantee: String,
                semanticValidationRules: [String] = [], evidenceRefs: [String] = []) {
        self.formatID = formatID; self.revision = revision; self.containerFormat = containerFormat
        self.encoding = encoding; self.schemaVersion = schemaVersion; self.compressionState = compressionState
        self.encryptionState = encryptionState; self.parserProfileID = parserProfileID
        self.parserProfileVersion = parserProfileVersion; self.maximumLength = maximumLength
        self.maximumDepth = maximumDepth; self.maximumEntries = maximumEntries
        self.duplicateKeyPolicy = duplicateKeyPolicy; self.unknownFieldPolicy = unknownFieldPolicy
        self.truncationPolicy = truncationPolicy; self.roundTripGuarantee = roundTripGuarantee
        self.semanticValidationRules = semanticValidationRules; self.evidenceRefs = evidenceRefs
    }
    public var isStructurallyValid: Bool {
        func token(_ value: String, limit: Int = 128) -> Bool {
            !value.isEmpty && value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
            value.utf8.count <= limit && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
        return token(formatID) && revision > 0 && token(containerFormat) && token(encoding) &&
            token(schemaVersion) && token(parserProfileID) && token(parserProfileVersion) &&
            (maximumLength.map { $0 > 0 } ?? true) &&
            (maximumDepth.map { $0 > 0 } ?? true) && (maximumEntries.map { $0 > 0 } ?? true) &&
            semanticValidationRules.count <= 128 && semanticValidationRules.allSatisfy { token($0) } &&
            evidenceRefs.count <= 128 && evidenceRefs.allSatisfy { token($0) }
    }
}
