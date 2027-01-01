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
        return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
    }
}

public enum DistributionChannel: String, Codable, Hashable, CaseIterable, Sendable {
    case appStore = "APP_STORE"
    case enterprise = "ENTERPRISE"
    case testFlight = "TEST_FLIGHT"
    case sideloaded = "SIDELOADED"
    case unknown = "UNKNOWN"
}

public enum InstallationMode: String, Codable, Sendable {
    case standaloneOfficialApp = "STANDALONE_OFFICIAL_APP"
    case liveContainerGuest = "LIVE_CONTAINER_GUEST"
    case unknown = "UNKNOWN"
}

public enum TargetArchitecture: String, Codable, Hashable, CaseIterable, Sendable {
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
    public let identitySnapshotID: String?
    public let identityRevision: Int?
    public let identityApplicabilityID: String?
    public let guestHostBundleID: String?
    public let guestHostAppVersion: String?
    public let guestHostAppBuild: String?
    public let guestHostInstanceID: String?
    public let guestContainerInstanceID: String?

    public init(targetID: String, platform: ScopeValue, bundleID: ScopeValue, appVersion: ScopeValue,
                appBuild: ScopeValue, osVersion: ScopeValue, osBuild: ScopeValue,
                distributionChannel: DistributionChannel, installationMode: InstallationMode,
                architecture: TargetArchitecture, identitySnapshotID: String? = nil,
                identityRevision: Int? = nil, identityApplicabilityID: String? = nil,
                guestHostBundleID: String? = nil, guestHostAppVersion: String? = nil,
                guestHostAppBuild: String? = nil, guestHostInstanceID: String? = nil,
                guestContainerInstanceID: String? = nil) {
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
        self.identitySnapshotID = identitySnapshotID
        self.identityRevision = identityRevision
        self.identityApplicabilityID = identityApplicabilityID
        self.guestHostBundleID = guestHostBundleID
        self.guestHostAppVersion = guestHostAppVersion
        self.guestHostAppBuild = guestHostAppBuild
        self.guestHostInstanceID = guestHostInstanceID
        self.guestContainerInstanceID = guestContainerInstanceID
    }

    public var hasVerifiedIdentityBinding: Bool {
        guard identitySnapshotID.map({ !$0.isEmpty }) == true, (identityRevision ?? 0) > 0,
              identityApplicabilityID.map({ !$0.isEmpty }) == true else { return false }
        switch installationMode {
        case .standaloneOfficialApp:
            return guestHostBundleID == nil && guestHostAppVersion == nil && guestHostAppBuild == nil &&
                guestHostInstanceID == nil && guestContainerInstanceID == nil
        case .liveContainerGuest:
            return [guestHostBundleID, guestHostAppVersion, guestHostAppBuild,
                    guestHostInstanceID, guestContainerInstanceID].allSatisfy {
                guard let value = $0 else { return false }
                return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        case .unknown: return false
        }
    }

    public var isComplete: Bool {
        !targetID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        platform.resolvedValue != nil && bundleID.resolvedValue != nil &&
        appVersion.resolvedValue != nil && appBuild.resolvedValue != nil &&
        osVersion.resolvedValue != nil && osBuild.resolvedValue != nil &&
        distributionChannel != .unknown && installationMode != .unknown &&
        architecture != .unknown
    }
}

public enum EvidenceGrade: Int, Codable, CaseIterable, Sendable {
    case e0 = 0, e1 = 1, e2 = 2, e3 = 3, e4 = 4, e5 = 5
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
    case pass = "PASS", fail = "FAIL", unknown = "UNKNOWN", notApplicable = "NOT_APPLICABLE"
}

public enum EvidenceSourceKind: String, Codable, Sendable {
    case sourceDocument = "SOURCE_DOCUMENT"
    case sourceCode = "SOURCE_CODE"
    case archiveEntry = "ARCHIVE_ENTRY"
    case machoSlice = "MACHO_SLICE"
    case syntheticArtifact = "SYNTHETIC_ARTIFACT"
    case testArtifact = "TEST_ARTIFACT"
    case targetObservation = "TARGET_OBSERVATION"
    case restoreArtifact = "RESTORE_ARTIFACT"
}

public struct EvidenceSourceLocator: Codable, Hashable, Sendable {
    public let kind: EvidenceSourceKind
    public let uri: String?
    public let sourceCommit: String?
    public let filePath: String?
    public let blobSHA: String?
    public let artifactSHA256: String?
    public let artifactID: String?
    public let methodSummary: String?
    public let archivePath: String?
    public let archiveSourceIndex: Int?
    public let sliceIndex: Int?
    public let recordIndex: Int?
    public let byteOffset: Int?
    public let byteLength: Int?

    public init(kind: EvidenceSourceKind, uri: String? = nil, sourceCommit: String? = nil, filePath: String? = nil, blobSHA: String? = nil, artifactSHA256: String? = nil, artifactID: String? = nil, methodSummary: String? = nil, archivePath: String? = nil, archiveSourceIndex: Int? = nil, sliceIndex: Int? = nil, recordIndex: Int? = nil, byteOffset: Int? = nil, byteLength: Int? = nil) {
        self.kind = kind
        self.uri = uri
        self.sourceCommit = sourceCommit
        self.filePath = filePath
        self.blobSHA = blobSHA
        self.artifactSHA256 = artifactSHA256
        self.artifactID = artifactID
        self.methodSummary = methodSummary
        self.archivePath = archivePath
        self.archiveSourceIndex = archiveSourceIndex
        self.sliceIndex = sliceIndex
        self.recordIndex = recordIndex
        self.byteOffset = byteOffset
        self.byteLength = byteLength
    }

    public var isValid: Bool {
        func bounded(_ value: String?, _ limit: Int) -> Bool {
            guard let value else { return true }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= limit
        }
        func hex(_ value: String?, count: Int) -> Bool {
            guard let value else { return true }
            return value.count == count && value.allSatisfy { $0.isHexDigit }
        }
        let uriHasScheme = uri.map { URLComponents(string: $0)?.scheme != nil } ?? true
        let pathPresent = filePath.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let archivePresent = archivePath.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let summaryPresent = methodSummary.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let requiredFieldsValid: Bool
        switch kind {
        case .sourceDocument:
            requiredFieldsValid = uri != nil
        case .sourceCode:
            requiredFieldsValid = sourceCommit != nil && pathPresent && blobSHA != nil
        case .archiveEntry:
            requiredFieldsValid = archivePresent && archiveSourceIndex != nil && artifactSHA256 != nil
        case .machoSlice:
            requiredFieldsValid = sliceIndex != nil && artifactSHA256 != nil && (pathPresent || (archivePresent && archiveSourceIndex != nil) || artifactID != nil)
        case .syntheticArtifact, .testArtifact, .targetObservation, .restoreArtifact:
            requiredFieldsValid = artifactSHA256 != nil && summaryPresent
        }
        let artifactIDValid = artifactID.map { value in
            guard let uuid = UUID(uuidString: value) else { return false }
            return uuid.uuidString.lowercased() == value
        } ?? true
        let numbers = [archiveSourceIndex, sliceIndex, recordIndex, byteOffset, byteLength].compactMap { $0 }
        return requiredFieldsValid && artifactIDValid && uriHasScheme &&
            bounded(uri, 2048) && bounded(filePath, 1024) && bounded(methodSummary, 2048) &&
            bounded(archivePath, 1024) &&
            hex(sourceCommit, count: 40) && hex(blobSHA, count: 40) && hex(artifactSHA256, count: 64) &&
            numbers.allSatisfy { $0 >= 0 } &&
            (byteOffset == nil || byteLength != nil) &&
            (byteLength == nil || byteOffset != nil) &&
            totalUTF8Bytes <= 8192
    }

    public var totalUTF8Bytes: Int {
        [uri, sourceCommit, filePath, blobSHA, artifactSHA256, artifactID, methodSummary, archivePath]
            .compactMap { $0 }.reduce(0) { $0 + $1.utf8.count }
    }

    public static func legacyURI(_ value: String) -> EvidenceSourceLocator {
        EvidenceSourceLocator(kind: .syntheticArtifact, uri: value)
    }
}

public struct EvidenceRecord: Codable, Hashable, Sendable {
    public let evidenceID: String
    public let evidenceType: EvidenceType
    public let grade: EvidenceGrade
    public let result: EvidenceResult
    public let scope: TargetScope
    public let sourceLocator: EvidenceSourceLocator
    public let observedAt: Date
    public let expiresAt: Date?
    public let invalidatingEvents: [String]
    public let limitations: [String]
    public let reviewer: String

    public var sourceReference: String { sourceLocator.uri ?? sourceLocator.filePath ?? sourceLocator.archivePath ?? sourceLocator.artifactSHA256 ?? "" }

    public init(evidenceID: String, evidenceType: EvidenceType, grade: EvidenceGrade, result: EvidenceResult, scope: TargetScope, sourceReference: String, observedAt: Date, expiresAt: Date? = nil, invalidatingEvents: [String] = [], limitations: [String] = [], reviewer: String) {
        self.evidenceID = evidenceID
        self.evidenceType = evidenceType
        self.grade = grade
        self.result = result
        self.scope = scope
        self.sourceLocator = .legacyURI(sourceReference)
        self.observedAt = observedAt
        self.expiresAt = expiresAt
        self.invalidatingEvents = invalidatingEvents
        self.limitations = limitations
        self.reviewer = reviewer
    }

    public init(evidenceID: String, evidenceType: EvidenceType, grade: EvidenceGrade, result: EvidenceResult, scope: TargetScope, sourceLocator: EvidenceSourceLocator, observedAt: Date, expiresAt: Date? = nil, invalidatingEvents: [String] = [], limitations: [String] = [], reviewer: String) {
        self.evidenceID = evidenceID
        self.evidenceType = evidenceType
        self.grade = grade
        self.result = result
        self.scope = scope
        self.sourceLocator = sourceLocator
        self.observedAt = observedAt
        self.expiresAt = expiresAt
        self.invalidatingEvents = invalidatingEvents
        self.limitations = limitations
        self.reviewer = reviewer
    }

    public func hasValidGradeTypePairing() -> Bool {
        switch (grade, evidenceType) {
        case (.e0, .sourceDoc), (.e0, .staticAnalysis), (.e1, .sourceCode),
             (.e2, .sourceCode), (.e2, .staticAnalysis),
             (.e3, .syntheticTest), (.e4, .targetObservation), (.e5, .restoreTest):
            return true
        default:
            return false
        }
    }

    public func hasCompatibleSourceKind() -> Bool {
        switch evidenceType {
        case .sourceDoc:
            return sourceLocator.kind == .sourceDocument || sourceLocator.kind == .archiveEntry
        case .sourceCode:
            return sourceLocator.kind == .sourceCode
        case .staticAnalysis:
            return sourceLocator.kind == .sourceCode || sourceLocator.kind == .archiveEntry || sourceLocator.kind == .machoSlice
        case .syntheticTest:
            return sourceLocator.kind == .syntheticArtifact || sourceLocator.kind == .testArtifact
        case .targetObservation:
            return sourceLocator.kind == .targetObservation
        case .restoreTest:
            return sourceLocator.kind == .restoreArtifact
        }
    }

    public func isUsable(at date: Date, observedInvalidatingEvents: Set<String> = []) -> Bool {
        let trimmedEvidenceID = evidenceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifierValid = !trimmedEvidenceID.isEmpty && evidenceID == trimmedEvidenceID && evidenceID.utf8.count <= 128
        let reviewerValid = !reviewer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && reviewer.utf8.count <= 128
        let eventsValid = invalidatingEvents.count <= 32 &&
            Set(invalidatingEvents).count == invalidatingEvents.count &&
            invalidatingEvents.allSatisfy {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) &&
                $0.utf8.count <= 128
            }
        let limitationsValid = limitations.count <= 32 && limitations.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 512 }
        return identifierValid && reviewerValid && eventsValid && limitationsValid &&
            sourceLocator.isValid && hasValidGradeTypePairing() && hasCompatibleSourceKind() &&
            observedAt <= date && (expiresAt.map { $0 > observedAt && $0 > date } ?? true) &&
            Set(invalidatingEvents).isDisjoint(with: observedInvalidatingEvents) &&
            result != .unknown && result != .notApplicable
    }
}

public enum HardConstraintKind: String, Codable, Sendable {
    case platformRestriction = "PLATFORM_RESTRICTION"
    case signingRestriction = "SIGNING_RESTRICTION"
    case entitlementRestriction = "ENTITLEMENT_RESTRICTION"
    case unavailableRuntime = "UNAVAILABLE_RUNTIME"
    case explicitProductScopeExclusion = "EXPLICIT_PRODUCT_SCOPE_EXCLUSION"
}

public struct HardConstraintRecord: Codable, Hashable, Sendable {
    public let constraintID: String
    public let evidenceID: String
    public let kind: HardConstraintKind
    public let rationale: String
    public let scope: TargetScope

    public init(constraintID: String, evidenceID: String, kind: HardConstraintKind, rationale: String, scope: TargetScope) {
        self.constraintID = constraintID
        self.evidenceID = evidenceID
        self.kind = kind
        self.rationale = rationale
        self.scope = scope
    }

    public var isStructurallyValid: Bool {
        !constraintID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        constraintID == constraintID.trimmingCharacters(in: .whitespacesAndNewlines) &&
        constraintID.utf8.count <= 128 &&
        !evidenceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        evidenceID == evidenceID.trimmingCharacters(in: .whitespacesAndNewlines) &&
        evidenceID.utf8.count <= 128 &&
        !rationale.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        rationale.utf8.count <= 1024
    }
}

public struct CapabilityAssessmentRequest: Sendable {
    public let featureID: String
    public let scope: TargetScope
    public let evidence: [EvidenceRecord]
    public let reconstructionBasis: String?
    public let conditions: [String]
    public let hardConstraint: HardConstraintRecord?
    public let observedInvalidatingEvents: Set<String>
    public let legacyHardConstraintReference: String?

    public init(featureID: String, scope: TargetScope, evidence: [EvidenceRecord], reconstructionBasis: String? = nil, conditions: [String] = [], hardConstraint: HardConstraintRecord? = nil, observedInvalidatingEvents: Set<String> = [], hardConstraintRecord: String? = nil) {
        self.featureID = featureID
        self.scope = scope
        self.evidence = evidence
        self.reconstructionBasis = reconstructionBasis
        self.conditions = conditions
        self.hardConstraint = hardConstraint
        self.observedInvalidatingEvents = observedInvalidatingEvents
        self.legacyHardConstraintReference = hardConstraintRecord
    }
}

public struct CapabilityDecision: Codable, Hashable, Sendable {
    public let featureID: String
    public let capabilityStatus: CapabilityStatus
    public let reasonCodes: [String]
    public let evidenceIDs: [String]
    public let evaluatedScope: TargetScope
    public let evaluationTimestamp: Date

    public init(featureID: String, capabilityStatus: CapabilityStatus, reasonCodes: [String], evidenceIDs: [String], evaluatedScope: TargetScope, evaluationTimestamp: Date) {
        self.featureID = featureID
        self.capabilityStatus = capabilityStatus
        self.reasonCodes = reasonCodes
        self.evidenceIDs = evidenceIDs
        self.evaluatedScope = evaluatedScope
        self.evaluationTimestamp = evaluationTimestamp
    }
}
