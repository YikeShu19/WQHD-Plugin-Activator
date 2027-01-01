import Foundation
import Crypto

public enum EvidenceTimeSource: String, Codable, Sendable {
    case localSystemClock = "LOCAL_SYSTEM_CLOCK"
    case trustedExternal = "TRUSTED_EXTERNAL"
}

public enum EvidenceTimeTrustState: String, Codable, Sendable {
    case unverified = "UNVERIFIED"
    case verified = "VERIFIED"
    case unknown = "UNKNOWN"
    case conflict = "CONFLICT"
}

public struct EvidenceTimeAssessment: Codable, Hashable, Sendable {
    public let observedAt: Date?
    public let recordedAt: Date
    public let evaluatedAt: Date
    public let source: EvidenceTimeSource
    public let trustState: EvidenceTimeTrustState

    public init(observedAt: Date?, recordedAt: Date, evaluatedAt: Date,
                source: EvidenceTimeSource, trustState: EvidenceTimeTrustState) {
        self.observedAt = observedAt
        self.recordedAt = recordedAt
        self.evaluatedAt = evaluatedAt
        self.source = source
        self.trustState = trustState
    }

    public var isPromotable: Bool {
        guard source == .trustedExternal, trustState == .verified,
              let observedAt, observedAt.timeIntervalSince1970 >= 0,
              recordedAt.timeIntervalSince1970 >= 0, evaluatedAt.timeIntervalSince1970 >= 0 else { return false }
        return observedAt <= recordedAt && recordedAt <= evaluatedAt
    }

    public var nonPromotableReason: String {
        if observedAt == nil { return "EVIDENCE_OBSERVATION_TIME_MISSING" }
        if source == .localSystemClock || trustState == .unverified { return "LOCAL_CLOCK_TIME_UNVERIFIED" }
        if trustState == .conflict { return "EVIDENCE_TIME_CONFLICT" }
        if trustState != .verified { return "EVIDENCE_TIME_TRUST_UNKNOWN" }
        return "EVIDENCE_TIME_ORDER_INVALID"
    }
}

public enum VerifiedTargetContextError: Error, Equatable {
    case invalidEvaluationTime
    case identityNotMatched
    case applicabilityMismatch
    case directObservationRequired
    case incompleteExecutionBinding
}

public struct VerifiedTargetContext: Sendable {
    public let snapshot: TargetAppIdentitySnapshot
    public let applicability: TargetAppApplicability
    public let matchReport: TargetIdentityMatchReport
    public let scope: TargetScope
    public let evaluatedAt: Date

    private init(snapshot: TargetAppIdentitySnapshot, applicability: TargetAppApplicability,
                 matchReport: TargetIdentityMatchReport, scope: TargetScope, evaluatedAt: Date) {
        self.snapshot = snapshot
        self.applicability = applicability
        self.matchReport = matchReport
        self.scope = scope
        self.evaluatedAt = evaluatedAt
    }

    public static func verify(snapshot: TargetAppIdentitySnapshot,
                              applicability: TargetAppApplicability,
                              identityEvidence: [EvidenceRecord],
                              evaluatedAt: Date) throws -> VerifiedTargetContext {
        guard evaluatedAt.timeIntervalSince1970 >= 0 else { throw VerifiedTargetContextError.invalidEvaluationTime }
        guard snapshot.isStructurallyValid, applicability.isStructurallyValid else {
            throw VerifiedTargetContextError.identityNotMatched
        }
        let report = TargetIdentityMatcher().match(snapshot: snapshot, applicability: applicability,
                                                   evidence: identityEvidence, evaluatedAt: evaluatedAt)
        guard report.snapshotID == snapshot.snapshotID, report.targetID == snapshot.targetID,
              report.applicabilityID == applicability.applicabilityID,
              report.evaluatedAt == evaluatedAt else {
            throw VerifiedTargetContextError.applicabilityMismatch
        }
        guard report.status == .match else { throw VerifiedTargetContextError.identityNotMatched }
        guard report.isDirectObservationBacked else { throw VerifiedTargetContextError.directObservationRequired }
        let projected = snapshot.makeTargetScope()
        let scope = TargetScope(targetID: projected.targetID, platform: projected.platform,
            bundleID: projected.bundleID, appVersion: projected.appVersion, appBuild: projected.appBuild,
            osVersion: projected.osVersion, osBuild: projected.osBuild,
            distributionChannel: projected.distributionChannel, installationMode: projected.installationMode,
            architecture: projected.architecture, identitySnapshotID: projected.identitySnapshotID,
            identityRevision: projected.identityRevision, identityApplicabilityID: applicability.applicabilityID,
            guestHostBundleID: projected.guestHostBundleID,
            guestHostAppVersion: projected.guestHostAppVersion, guestHostAppBuild: projected.guestHostAppBuild,
            guestHostInstanceID: projected.guestHostInstanceID,
            guestContainerInstanceID: projected.guestContainerInstanceID)
        guard scope.isComplete, scope.hasVerifiedIdentityBinding else {
            throw VerifiedTargetContextError.incompleteExecutionBinding
        }
        return VerifiedTargetContext(snapshot: snapshot, applicability: applicability,
                                     matchReport: report, scope: scope, evaluatedAt: evaluatedAt)
    }
}

public extension TargetScope {
    var canonicalScopeID: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = (try? encoder.encode(self)) ?? Data()
        let digest = SHA256.hash(data: bytes)
        return "wqhd.scope.v1." + digest.map { String(format: "%02x", $0) }.joined()
    }
}

public enum InvalidationResolutionState: String, Codable, Sendable {
    case current = "CURRENT"
    case stale = "STALE"
    case unknown = "UNKNOWN"
    case conflict = "CONFLICT"
}

public struct InvalidationEvent: Codable, Hashable, Sendable {
    public let eventID: String
    public let scopeID: String
    public let changedDimensions: Set<String>
    public let affectedEvidenceIDs: Set<String>
    public let affectedFeatureIDs: Set<String>

    public init(eventID: String, scopeID: String, changedDimensions: Set<String>,
                affectedEvidenceIDs: Set<String>, affectedFeatureIDs: Set<String>) {
        self.eventID = eventID
        self.scopeID = scopeID
        self.changedDimensions = changedDimensions
        self.affectedEvidenceIDs = affectedEvidenceIDs
        self.affectedFeatureIDs = affectedFeatureIDs
    }

    public var isStructurallyValid: Bool {
        !eventID.isEmpty && eventID == eventID.trimmingCharacters(in: .whitespacesAndNewlines) &&
        eventID.utf8.count <= 128 && !scopeID.isEmpty && scopeID.utf8.count <= 256 &&
        !changedDimensions.isEmpty && changedDimensions.count <= 32 &&
        changedDimensions.allSatisfy { !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) && $0.utf8.count <= 128 } &&
        (!affectedEvidenceIDs.isEmpty || !affectedFeatureIDs.isEmpty) &&
        affectedEvidenceIDs.count <= 1_024 && affectedFeatureIDs.count <= 1_024 &&
        affectedEvidenceIDs.allSatisfy { !$0.isEmpty && $0.utf8.count <= 128 } &&
        affectedFeatureIDs.allSatisfy { !$0.isEmpty && $0.utf8.count <= 128 }
    }
}

public struct InvalidationResolution: Sendable {
    public let scopeID: String
    public let state: InvalidationResolutionState
    public let events: [InvalidationEvent]
    public let invalidatedDimensions: [String]
    public let reasonCodes: [String]

    private init(scopeID: String, state: InvalidationResolutionState, events: [InvalidationEvent],
                 invalidatedDimensions: [String], reasonCodes: [String]) {
        self.scopeID = scopeID
        self.state = state
        self.events = events
        self.invalidatedDimensions = invalidatedDimensions
        self.reasonCodes = reasonCodes
    }

    public static func resolve(scopeID: String, knownDimensions: Set<String>,
                               events: [InvalidationEvent]) -> InvalidationResolution {
        guard !scopeID.isEmpty, scopeID.utf8.count <= 256, events.count <= 2_048,
              knownDimensions.count <= 128,
              knownDimensions.allSatisfy({ !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) && $0.utf8.count <= 128 }) else {
            return InvalidationResolution(scopeID: scopeID, state: .unknown, events: [],
                invalidatedDimensions: [], reasonCodes: ["INVALIDATION_INPUT_BUDGET_OR_SCOPE"])
        }
        guard events.allSatisfy(\.isStructurallyValid) else {
            return InvalidationResolution(scopeID: scopeID, state: .unknown, events: [],
                invalidatedDimensions: [], reasonCodes: ["INVALIDATION_EVENT_INVALID"])
        }
        guard events.allSatisfy({ $0.scopeID == scopeID }) else {
            return InvalidationResolution(scopeID: scopeID, state: .unknown, events: [],
                invalidatedDimensions: [], reasonCodes: ["INVALIDATION_SCOPE_MISMATCH"])
        }
        var unique: [String: InvalidationEvent] = [:]
        for event in events {
            if let prior = unique[event.eventID], prior != event {
                return InvalidationResolution(scopeID: scopeID, state: .conflict, events: [],
                    invalidatedDimensions: [], reasonCodes: ["INVALIDATION_EVENT_ID_CONFLICT"])
            }
            unique[event.eventID] = event
        }
        let ordered = unique.values.sorted { $0.eventID < $1.eventID }
        let dimensions = Set(ordered.flatMap(\.changedDimensions))
        guard dimensions.isSubset(of: knownDimensions) else {
            return InvalidationResolution(scopeID: scopeID, state: .unknown, events: ordered,
                invalidatedDimensions: dimensions.sorted(), reasonCodes: ["INVALIDATION_DIMENSION_UNKNOWN"])
        }
        return InvalidationResolution(scopeID: scopeID, state: ordered.isEmpty ? .current : .stale,
            events: ordered, invalidatedDimensions: dimensions.sorted(), reasonCodes: [])
    }

    public func eventIDs(forEvidenceID id: String) -> Set<String> {
        Set(events.filter { $0.affectedEvidenceIDs.contains(id) }.map(\.eventID))
    }

    public func eventIDs(forFeatureID id: String) -> Set<String> {
        Set(events.filter { $0.affectedFeatureIDs.contains(id) }.map(\.eventID))
    }

    public var allEventIDs: Set<String> { Set(events.map(\.eventID)) }
}

public enum FeatureEvidenceRelation: String, Codable, Sendable {
    case supports = "SUPPORTS"
    case refutes = "REFUTES"
    case contextOnly = "CONTEXT_ONLY"
}

public struct FeatureEvidenceBinding: Codable, Hashable, Sendable {
    public let featureID: String
    public let evidenceID: String
    public let relation: FeatureEvidenceRelation

    public init(featureID: String, evidenceID: String, relation: FeatureEvidenceRelation) {
        self.featureID = featureID
        self.evidenceID = evidenceID
        self.relation = relation
    }

    public var isStructurallyValid: Bool {
        !featureID.isEmpty && featureID == featureID.trimmingCharacters(in: .whitespacesAndNewlines) &&
        featureID.utf8.count <= 128 && !evidenceID.isEmpty &&
        evidenceID == evidenceID.trimmingCharacters(in: .whitespacesAndNewlines) && evidenceID.utf8.count <= 128
    }
}

public struct FeatureCapabilityDecisionBatch: Sendable {
    public let decisions: [CapabilityDecision]
    public let bindingIssues: [String]
}

public struct FeatureCapabilityDecisionOrchestrator: Sendable {
    public init() {}

    public func derive(catalog: FeatureCatalog, bindings: [FeatureEvidenceBinding],
                       evidenceRecords: [EvidenceRecord], context: VerifiedTargetContext,
                       timeAssessment: EvidenceTimeAssessment,
                       invalidation: InvalidationResolution,
                       evaluatedAt: Date) -> FeatureCapabilityDecisionBatch {
        func pending(_ featureID: String, _ reason: String) -> CapabilityDecision {
            CapabilityDecision(featureID: featureID, capabilityStatus: .pending, reasonCodes: [reason],
                evidenceIDs: [], evaluatedScope: context.scope, evaluationTimestamp: evaluatedAt)
        }
        guard evaluatedAt == context.evaluatedAt, evaluatedAt == timeAssessment.evaluatedAt else {
            return FeatureCapabilityDecisionBatch(decisions: catalog.features.map {
                pending($0.featureID, "EVALUATION_TIME_MISMATCH")
            }, bindingIssues: ["EVALUATION_TIME_MISMATCH"])
        }
        guard timeAssessment.isPromotable else {
            return FeatureCapabilityDecisionBatch(decisions: catalog.features.map {
                pending($0.featureID, timeAssessment.nonPromotableReason)
            }, bindingIssues: [timeAssessment.nonPromotableReason])
        }
        guard invalidation.scopeID == context.scope.canonicalScopeID,
              invalidation.state != .unknown, invalidation.state != .conflict else {
            return FeatureCapabilityDecisionBatch(decisions: catalog.features.map {
                pending($0.featureID, "INVALIDATION_UNKNOWN_OR_SCOPE_MISMATCH")
            }, bindingIssues: invalidation.reasonCodes.isEmpty ? ["INVALIDATION_SCOPE_MISMATCH"] : invalidation.reasonCodes)
        }
        guard bindings.count <= 4_096, evidenceRecords.count <= 2_048,
              bindings.allSatisfy(\.isStructurallyValid),
              Set(evidenceRecords.map(\.evidenceID)).count == evidenceRecords.count else {
            return FeatureCapabilityDecisionBatch(decisions: catalog.features.map {
                pending($0.featureID, "FEATURE_EVIDENCE_BINDING_INVALID")
            }, bindingIssues: ["FEATURE_EVIDENCE_BINDING_INVALID"])
        }
        let catalogFeatureIDs = catalog.features.map(\.featureID)
        let featureIDs = Set(catalogFeatureIDs)
        guard featureIDs.count == catalogFeatureIDs.count,
              catalogFeatureIDs.allSatisfy({ !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) && $0.utf8.count <= 128 }) else {
            return FeatureCapabilityDecisionBatch(decisions: catalog.features.map {
                pending($0.featureID, "FEATURE_CATALOG_ID_INVALID_OR_DUPLICATE")
            }, bindingIssues: ["FEATURE_CATALOG_ID_INVALID_OR_DUPLICATE"])
        }
        let records = Dictionary(uniqueKeysWithValues: evidenceRecords.map { ($0.evidenceID, $0) })
        var issues: [String] = []
        var seen = Set<String>()
        for binding in bindings {
            let key = binding.featureID + "|" + binding.evidenceID
            if !featureIDs.contains(binding.featureID) || records[binding.evidenceID] == nil || !seen.insert(key).inserted {
                issues.append("FEATURE_EVIDENCE_BINDING_REFERENCE_INVALID")
            } else if records[binding.evidenceID]?.scope != context.scope {
                issues.append("FEATURE_EVIDENCE_SCOPE_MISMATCH")
            }
        }
        if !issues.isEmpty {
            return FeatureCapabilityDecisionBatch(decisions: catalog.features.map {
                pending($0.featureID, "FEATURE_EVIDENCE_BINDING_REFERENCE_INVALID")
            }, bindingIssues: Array(Set(issues)).sorted())
        }
        let deriver = CapabilityStatusDeriver()
        let decisions = catalog.features.sorted { $0.featureID < $1.featureID }.map { feature -> CapabilityDecision in
            let featureBindings = bindings.filter { $0.featureID == feature.featureID }
            if invalidation.eventIDs(forFeatureID: feature.featureID).isEmpty == false {
                return pending(feature.featureID, "FEATURE_INVALIDATED_REQUIRES_REASSESSMENT")
            }
            var selected: [EvidenceRecord] = []
            var observedEvents = Set<String>()
            for binding in featureBindings where binding.relation != .contextOnly {
                guard let record = records[binding.evidenceID], record.scope == context.scope else {
                    return pending(feature.featureID, "FEATURE_EVIDENCE_SCOPE_MISMATCH")
                }
                if binding.relation == .refutes {
                    return pending(feature.featureID, "FEATURE_REFUTED_BY_EVIDENCE")
                }
                if binding.relation == .supports && record.result != .pass {
                    return pending(feature.featureID, "SUPPORT_BINDING_RESULT_CONFLICT")
                }
                if binding.relation == .refutes && record.result != .fail {
                    return pending(feature.featureID, "REFUTE_BINDING_RESULT_CONFLICT")
                }
                let events = invalidation.eventIDs(forEvidenceID: record.evidenceID)
                observedEvents.formUnion(events)
                let updated = EvidenceRecord(evidenceID: record.evidenceID, evidenceType: record.evidenceType,
                    grade: record.grade, result: record.result, scope: record.scope,
                    sourceLocator: record.sourceLocator, observedAt: record.observedAt, expiresAt: record.expiresAt,
                    invalidatingEvents: Array(Set(record.invalidatingEvents).union(events)).sorted(),
                    limitations: record.limitations, reviewer: record.reviewer)
                selected.append(updated)
            }
            if !observedEvents.isEmpty {
                return pending(feature.featureID, "FEATURE_EVIDENCE_INVALIDATED")
            }
            return deriver.derive(CapabilityAssessmentRequest(featureID: feature.featureID,
                scope: context.scope, evidence: selected, observedInvalidatingEvents: observedEvents),
                evaluatedAt: evaluatedAt)
        }
        return FeatureCapabilityDecisionBatch(decisions: decisions, bindingIssues: [])
    }
}
