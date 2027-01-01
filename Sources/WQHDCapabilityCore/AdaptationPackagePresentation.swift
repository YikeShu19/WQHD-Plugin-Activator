import Foundation

public enum AdaptationPackagePresentationStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case readyForAssessment = "READY_FOR_ASSESSMENT"
    case expired = "EXPIRED"
    case notYetValid = "NOT_YET_VALID"
    case clockUntrusted = "CLOCK_UNTRUSTED"
    case trustUnknown = "TRUST_UNKNOWN"
    case identityMismatch = "IDENTITY_MISMATCH"
    case staleOrConflict = "STALE_OR_CONFLICT"
    case structureInvalid = "STRUCTURE_INVALID"
    case assessmentPending = "ASSESSMENT_PENDING"
}

public struct AdaptationPackagePresentation: Codable, Hashable, Sendable {
    public let status: AdaptationPackagePresentationStatus
    public let titleLocalizationKey: String
    public let detailLocalizationKey: String
    public let issueCodeReferences: [String]
    public let isHistoricalReadOnly: Bool
    public let canBeginFeatureAssessment: Bool
    public let featureSwitchEnabled: Bool

    public init(status: AdaptationPackagePresentationStatus, titleLocalizationKey: String,
                detailLocalizationKey: String, issueCodeReferences: [String],
                isHistoricalReadOnly: Bool, canBeginFeatureAssessment: Bool,
                featureSwitchEnabled: Bool = false) {
        self.status = status
        self.titleLocalizationKey = titleLocalizationKey
        self.detailLocalizationKey = detailLocalizationKey
        self.issueCodeReferences = Array(Set(issueCodeReferences)).sorted()
        self.isHistoricalReadOnly = isHistoricalReadOnly
        self.canBeginFeatureAssessment = canBeginFeatureAssessment
        self.featureSwitchEnabled = false
    }
}

public enum AdaptationCapabilityPresentationStatus: String, Codable, Hashable, Sendable {
    case confirmedAvailable = "CONFIRMED_AVAILABLE"
    case reconstructable = "RECONSTRUCTABLE"
    case conditional = "CONDITIONAL"
    case identifiableOnly = "IDENTIFIABLE_ONLY"
    case notImplementableInScope = "NOT_IMPLEMENTABLE_IN_SCOPE"
    case pending = "PENDING"
}

public struct AdaptationCapabilityPresentation: Codable, Hashable, Sendable {
    public let featureID: String
    public let status: AdaptationCapabilityPresentationStatus
    public let reasonCodeReferences: [String]
    public let evidenceReferences: [String]
    public let mayEnterAuthorizationFlow: Bool
    public let featureSwitchEnabled: Bool

    public init(featureID: String, status: AdaptationCapabilityPresentationStatus,
                reasonCodeReferences: [String], evidenceReferences: [String],
                mayEnterAuthorizationFlow: Bool, featureSwitchEnabled: Bool = false) {
        self.featureID = featureID
        self.status = status
        self.reasonCodeReferences = Array(Set(reasonCodeReferences)).sorted()
        self.evidenceReferences = Array(Set(evidenceReferences)).sorted()
        self.mayEnterAuthorizationFlow = mayEnterAuthorizationFlow && status == .confirmedAvailable
        self.featureSwitchEnabled = false
    }
}

public enum AdaptationPackagePresentationMapper {
    public static func map(_ report: AdaptationPackageValidationReport,
                           isHistorical: Bool = false) -> AdaptationPackagePresentation {
        let codes = Array(Set(report.issues.map { $0.code } + report.trust.issues.map { $0.code })).sorted()
        let status: AdaptationPackagePresentationStatus
        if report.issues.contains(where: { $0.status == .fail }) || report.status == .fail {
            status = .structureInvalid
        } else if report.trust.states.timeState == .clockRollbackDetected {
            status = .clockUntrusted
        } else if report.trust.states.timeState == .expired ||
                    report.manifestTemporal?.state == .expired {
            status = .expired
        } else if report.manifestTemporal?.state == .notYetValid {
            status = .notYetValid
        } else if report.identity?.status == .blocked ||
                    codes.contains("WQADP-ID-010") {
            status = .identityMismatch
        } else if report.freshness.state == .stale || report.freshness.state == .conflict {
            status = .staleOrConflict
        } else if report.trust.status != .pass ||
                    report.manifestTemporal?.state != .current ||
                    report.identity == nil || report.identity?.status == .unknown ||
                    report.freshness.state == .unknown {
            status = .trustUnknown
        } else if report.status == .pass && report.trust.status == .pass &&
                    report.freshness.state == .current && report.identity?.status == .pass {
            status = .readyForAssessment
        } else {
            status = .assessmentPending
        }

        let key = "adaptation.package.\(status.rawValue.lowercased())"
        let historical = isHistorical || status == .expired || status == .staleOrConflict ||
            status == .clockUntrusted || status == .identityMismatch
        return AdaptationPackagePresentation(status: status,
            titleLocalizationKey: key + ".title", detailLocalizationKey: key + ".detail",
            issueCodeReferences: codes, isHistoricalReadOnly: historical,
            canBeginFeatureAssessment: status == .readyForAssessment && !isHistorical,
            featureSwitchEnabled: false)
    }

    public static func map(_ decision: CapabilityDecision) -> AdaptationCapabilityPresentation {
        let status = AdaptationCapabilityPresentationStatus(rawValue: decision.capabilityStatus.rawValue) ?? .pending
        return AdaptationCapabilityPresentation(featureID: decision.featureID, status: status,
            reasonCodeReferences: decision.reasonCodes, evidenceReferences: decision.evidenceIDs,
            mayEnterAuthorizationFlow: status == .confirmedAvailable && decision.evaluatedScope.isComplete &&
                !decision.evidenceIDs.isEmpty, featureSwitchEnabled: false)
    }
}
