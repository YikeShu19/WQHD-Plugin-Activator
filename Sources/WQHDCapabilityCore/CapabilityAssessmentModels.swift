import Foundation

public enum CapabilityStatus: String, Codable, CaseIterable, Sendable {
    case confirmedAvailable = "CONFIRMED_AVAILABLE"
    case reconstructable = "RECONSTRUCTABLE"
    case conditional = "CONDITIONAL"
    case identifiableOnly = "IDENTIFIABLE_ONLY"
    case notImplementableInScope = "NOT_IMPLEMENTABLE_IN_SCOPE"
    case pending = "PENDING"
}

public enum ScopeValue: Codable, Hashable, Sendable {
    case known(String)
    case unknown

    public var resolvedValue: String? {
        guard case let .known(value) = self else { return nil }
        return value.isEmpty ? nil : value
    }
}

public enum DistributionChannel: String, Codable, Sendable {
    case appStore = "APP_STORE"
    case enterprise = "ENTERPRISE"
    case testFlight = "TEST_FLIGHT"
    case unknown = "UNKNOWN"
}

public enum InstallationMode: String, Codable, Sendable {
    case standaloneOfficialApp = "STANDALONE_OFFICIAL_APP"
    case liveContainerGuest = "LIVE_CONTAINER_GUEST"
    case unknown = "UNKNOWN"
}

public enum TargetArchitecture: String, Codable, Sendable {
    case arm64
    case arm64e
    case x86_64
    case unknown = "UNKNOWN"
}

public struct TargetScope: Codable, Hashable, Sendable {
    public let targetID: String
    public let platform: ScopeValue
    public let bundleID: ScopeValue
    public let appVersion: ScopeValue
    public let appBuild: ScopeValue
    public let osVersion: ScopeValue
    public let osBuild: ScopeValue
    public let distributionChannel: DistributionChannel
    public let installationMode: InstallationMode
    public let architecture: TargetArchitecture

    public init(
        targetID: String,
        platform: ScopeValue,
        bundleID: ScopeValue,
        appVersion: ScopeValue,
        appBuild: ScopeValue,
        osVersion: ScopeValue,
        osBuild: ScopeValue,
        distributionChannel: DistributionChannel,
        installationMode: InstallationMode,
        architecture: TargetArchitecture
    ) {
        self.targetID = targetID
        self.platform = platform
        self.bundleID = bundleID
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.distributionChannel = distributionChannel
        self.installationMode = installationMode
        self.architecture = architecture
    }

    public var isComplete: Bool {
        !targetID.isEmpty &&
        platform.resolvedValue != nil &&
        bundleID.resolvedValue != nil &&
        appVersion.resolvedValue != nil &&
        appBuild.resolvedValue != nil &&
        osVersion.resolvedValue != nil &&
        osBuild.resolvedValue != nil &&
        distributionChannel != .unknown &&
        installationMode != .unknown &&
        architecture != .unknown
    }
}

public enum EvidenceGrade: Int, Codable, CaseIterable, Sendable {
    case e0 = 0
    case e1 = 1
    case e2 = 2
    case e3 = 3
    case e4 = 4
    case e5 = 5
}

public enum EvidenceType: String, Codable, Sendable {
    case sourceDoc = "SOURCE_DOC"
    case sourceCode = "SOURCE_CODE"
    case staticAnalysis = "STATIC_ANALYSIS"
    case syntheticTest = "SYNTHETIC_TEST"
    case targetObservation = "TARGET_OBSERVATION"
    case restoreTest = "RESTORE_TEST"
}

public enum EvidenceResult: String, Codable, Sendable {
    case pass = "PASS"
    case fail = "FAIL"
    case unknown = "UNKNOWN"
    case notApplicable = "NOT_APPLICABLE"
}

public struct EvidenceRecord: Codable, Hashable, Sendable {
    public let evidenceID: String
    public let evidenceType: EvidenceType
    public let grade: EvidenceGrade
    public let result: EvidenceResult
    public let scope: TargetScope
    public let sourceReference: String
    public let observedAt: Date
    public let expiresAt: Date?
    public let invalidatingEvents: [String]
    public let limitations: [String]
    public let reviewer: String

    public init(
        evidenceID: String,
        evidenceType: EvidenceType,
        grade: EvidenceGrade,
        result: EvidenceResult,
        scope: TargetScope,
        sourceReference: String,
        observedAt: Date,
        expiresAt: Date? = nil,
        invalidatingEvents: [String] = [],
        limitations: [String] = [],
        reviewer: String
    ) {
        self.evidenceID = evidenceID
        self.evidenceType = evidenceType
        self.grade = grade
        self.result = result
        self.scope = scope
        self.sourceReference = sourceReference
        self.observedAt = observedAt
        self.expiresAt = expiresAt
        self.invalidatingEvents = invalidatingEvents
        self.limitations = limitations
        self.reviewer = reviewer
    }

    public func isUsable(at date: Date) -> Bool {
        !evidenceID.isEmpty &&
        !sourceReference.isEmpty &&
        !reviewer.isEmpty &&
        (expiresAt.map { $0 > date } ?? true) &&
        result != .unknown &&
        result != .notApplicable
    }
}

public struct CapabilityAssessmentRequest: Sendable {
    public let featureID: String
    public let scope: TargetScope
    public let evidence: [EvidenceRecord]
    public let reconstructionBasis: String?
    public let conditions: [String]
    public let hardConstraintRecord: String?

    public init(
        featureID: String,
        scope: TargetScope,
        evidence: [EvidenceRecord],
        reconstructionBasis: String? = nil,
        conditions: [String] = [],
        hardConstraintRecord: String? = nil
    ) {
        self.featureID = featureID
        self.scope = scope
        self.evidence = evidence
        self.reconstructionBasis = reconstructionBasis
        self.conditions = conditions
        self.hardConstraintRecord = hardConstraintRecord
    }
}

public struct CapabilityDecision: Codable, Hashable, Sendable {
    public let featureID: String
    public let capabilityStatus: CapabilityStatus
    public let reasonCodes: [String]
    public let evidenceIDs: [String]
    public let evaluatedScope: TargetScope
    public let evaluationTimestamp: Date

    public init(
        featureID: String,
        capabilityStatus: CapabilityStatus,
        reasonCodes: [String],
        evidenceIDs: [String],
        evaluatedScope: TargetScope,
        evaluationTimestamp: Date
    ) {
        self.featureID = featureID
        self.capabilityStatus = capabilityStatus
        self.reasonCodes = reasonCodes
        self.evidenceIDs = evidenceIDs
        self.evaluatedScope = evaluatedScope
        self.evaluationTimestamp = evaluationTimestamp
    }
}
