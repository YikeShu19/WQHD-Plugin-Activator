import Foundation

public struct CapabilityStatusDeriver: Sendable {
    public init() {}

    public func derive(_ request: CapabilityAssessmentRequest, evaluatedAt: Date) -> CapabilityDecision {
        func decision(_ status: CapabilityStatus, _ reasons: [String], _ used: [String] = []) -> CapabilityDecision {
            CapabilityDecision(featureID: request.featureID, capabilityStatus: status, reasonCodes: reasons,
                               evidenceIDs: Array(Set(used)).sorted(), evaluatedScope: request.scope,
                               evaluationTimestamp: evaluatedAt)
        }

        guard !request.featureID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              request.featureID.utf8.count <= 128 else {
            return decision(.pending, ["FEATURE_ID_MISSING_OR_INVALID"])
        }
        guard request.scope.isComplete else { return decision(.pending, ["TARGET_SCOPE_INCOMPLETE"]) }
        guard !request.evidence.isEmpty else { return decision(.pending, ["EVIDENCE_MISSING"]) }
        guard request.evidence.count <= 128,
              request.evidence.reduce(0, { $0 + $1.sourceLocator.totalUTF8Bytes }) <= 65_536,
              request.observedInvalidatingEvents.count <= 64,
              request.observedInvalidatingEvents.allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) &&
                  $0.utf8.count <= 128
              }),
              request.conditions.count <= 32,
              request.conditions.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 512 }) else {
            return decision(.pending, ["ASSESSMENT_RESOURCE_BUDGET_EXCEEDED"])
        }
        guard request.evidence.allSatisfy({ $0.scope == request.scope }) else {
            return decision(.pending, ["EVIDENCE_SCOPE_MISMATCH"])
        }
        guard Set(request.evidence.map(\.evidenceID)).count == request.evidence.count else {
            return decision(.pending, ["DUPLICATE_EVIDENCE_ID"])
        }
        guard request.evidence.allSatisfy({ $0.hasValidGradeTypePairing() }) else {
            return decision(.pending, ["EVIDENCE_GRADE_TYPE_MISMATCH"])
        }
        guard request.evidence.allSatisfy({ $0.hasCompatibleSourceKind() }) else {
            return decision(.pending, ["EVIDENCE_SOURCE_KIND_MISMATCH"])
        }
        guard request.evidence.allSatisfy({ $0.isUsable(at: evaluatedAt, observedInvalidatingEvents: request.observedInvalidatingEvents) }) else {
            return decision(.pending, ["EVIDENCE_UNUSABLE_EXPIRED_INVALIDATED_OR_MALFORMED"])
        }

        let sorted = request.evidence.sorted { $0.evidenceID < $1.evidenceID }
        let passFail = Set(sorted.map(\.result)).isSuperset(of: [.pass, .fail])
        guard !passFail else { return decision(.pending, ["EVIDENCE_CONFLICT_CROSS_SOURCE"]) }

        if let constraint = request.hardConstraint {
            guard constraint.isStructurallyValid, constraint.scope == request.scope,
                  let evidence = sorted.first(where: { $0.evidenceID == constraint.evidenceID }),
                  evidence.grade.rawValue >= EvidenceGrade.e2.rawValue,
                  evidence.result == .pass,
                  evidence.evidenceType == .staticAnalysis || evidence.evidenceType == .sourceCode else {
                return decision(.pending, ["HARD_CONSTRAINT_UNVERIFIED"])
            }
            return decision(.notImplementableInScope, ["HARD_CONSTRAINT_CONFIRMED", constraint.kind.rawValue], [evidence.evidenceID])
        }
        if request.legacyHardConstraintReference != nil {
            return decision(.pending, ["LEGACY_HARD_CONSTRAINT_REFERENCE_REJECTED"])
        }

        let e4Pass = sorted.filter { $0.grade == .e4 && $0.evidenceType == .targetObservation && $0.result == .pass }
        let e4Fail = sorted.filter { $0.grade == .e4 && $0.evidenceType == .targetObservation && $0.result == .fail }
        let e5 = sorted.filter { $0.grade == .e5 && $0.evidenceType == .restoreTest && $0.result == .pass }
        if !e4Pass.isEmpty {
            let used = e4Pass + e5
            if !request.conditions.isEmpty {
                return decision(.conditional, ["TARGET_ACCEPTANCE_REQUIRES_CONDITIONS"], used.map(\.evidenceID))
            }
            return decision(.confirmedAvailable, e5.isEmpty ? ["TARGET_OBSERVATION_CONFIRMED"] : ["TARGET_OBSERVATION_CONFIRMED", "RESTORE_CYCLE_CONFIRMED"], used.map(\.evidenceID))
        }
        if !e4Fail.isEmpty { return decision(.pending, ["TARGET_OBSERVATION_FAILED"], e4Fail.map(\.evidenceID)) }
        if !e5.isEmpty { return decision(.pending, ["E5_REQUIRES_E4"], e5.map(\.evidenceID)) }

        let lower = sorted.filter { $0.grade.rawValue <= EvidenceGrade.e3.rawValue }
        guard !lower.isEmpty else { return decision(.pending, ["NO_DECISIVE_EVIDENCE"]) }
        if !request.conditions.isEmpty { return decision(.conditional, ["CONDITIONS_RECORDED"], lower.map(\.evidenceID)) }
        if let basis = request.reconstructionBasis,
           !basis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           basis.utf8.count <= 1024,
           lower.contains(where: { $0.grade == .e2 || $0.grade == .e3 }) {
            return decision(.reconstructable, ["RECONSTRUCTION_BASIS_PRESENT"], lower.map(\.evidenceID))
        }
        if lower.allSatisfy({ $0.grade == .e0 || $0.grade == .e1 }) {
            return decision(.identifiableOnly, ["STATIC_IDENTIFICATION_ONLY"], lower.map(\.evidenceID))
        }
        return decision(.pending, ["RECONSTRUCTION_BASIS_MISSING"], lower.map(\.evidenceID))
    }
}
