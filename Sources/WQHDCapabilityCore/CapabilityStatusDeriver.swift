import Foundation

public struct CapabilityStatusDeriver: Sendable {
    public init() {}

    public func derive(
        _ request: CapabilityAssessmentRequest,
        evaluatedAt: Date
    ) -> CapabilityDecision {
        func decision(_ status: CapabilityStatus, _ reasons: [String], _ used: [String] = []) -> CapabilityDecision {
            CapabilityDecision(
                featureID: request.featureID,
                capabilityStatus: status,
                reasonCodes: reasons,
                evidenceIDs: Array(Set(used)).sorted(),
                evaluatedScope: request.scope,
                evaluationTimestamp: evaluatedAt
            )
        }

        guard !request.featureID.isEmpty else {
            return decision(.pending, ["FEATURE_ID_MISSING"])
        }
        guard request.scope.isComplete else {
            return decision(.pending, ["TARGET_SCOPE_INCOMPLETE"])
        }
        guard !request.evidence.isEmpty else {
            return decision(.pending, ["EVIDENCE_MISSING"])
        }
        guard request.evidence.allSatisfy({ $0.scope == request.scope }) else {
            return decision(.pending, ["EVIDENCE_SCOPE_MISMATCH"])
        }
        guard request.evidence.allSatisfy({ $0.isUsable(at: evaluatedAt) }) else {
            return decision(.pending, ["EVIDENCE_UNUSABLE_OR_EXPIRED"])
        }

        let sorted = request.evidence.sorted {
            if $0.evidenceID != $1.evidenceID { return $0.evidenceID < $1.evidenceID }
            if $0.grade != $1.grade { return $0.grade.rawValue < $1.grade.rawValue }
            return $0.evidenceType.rawValue < $1.evidenceType.rawValue
        }
        let groups = Dictionary(grouping: sorted, by: { "\($0.evidenceType.rawValue)|\($0.grade.rawValue)|\($0.sourceReference)" })
        guard !groups.values.contains(where: { Set($0.map(\.result)).count > 1 }) else {
            return decision(.pending, ["EVIDENCE_CONFLICT"])
        }

        let e4Pass = sorted.filter {
            $0.grade == .e4 && $0.evidenceType == .targetObservation && $0.result == .pass
        }
        let e4Fail = sorted.filter {
            $0.grade == .e4 && $0.evidenceType == .targetObservation && $0.result == .fail
        }
        let e5 = sorted.filter {
            $0.grade == .e5 && $0.evidenceType == .restoreTest && $0.result == .pass
        }

        if let constraintID = request.hardConstraintRecord, !constraintID.isEmpty,
           let constraint = sorted.first(where: { $0.evidenceID == constraintID }),
           constraint.grade.rawValue >= EvidenceGrade.e2.rawValue,
           constraint.result == .pass {
            return decision(.notImplementableInScope, ["HARD_CONSTRAINT_CONFIRMED"], [constraint.evidenceID])
        }

        if !e4Pass.isEmpty {
            let used = e4Pass + e5
            if !request.conditions.isEmpty {
                return decision(.conditional, ["TARGET_ACCEPTANCE_REQUIRES_CONDITIONS"], used.map(\.evidenceID))
            }
            return decision(.confirmedAvailable, e5.isEmpty ? ["TARGET_OBSERVATION_CONFIRMED"] : ["TARGET_OBSERVATION_CONFIRMED", "RESTORE_CYCLE_CONFIRMED"], used.map(\.evidenceID))
        }
        if !e4Fail.isEmpty {
            return decision(.pending, ["TARGET_OBSERVATION_FAILED"], e4Fail.map(\.evidenceID))
        }
        if !e5.isEmpty {
            return decision(.pending, ["E5_REQUIRES_E4"], e5.map(\.evidenceID))
        }

        let lowerEvidence = sorted.filter { $0.grade.rawValue <= EvidenceGrade.e3.rawValue }
        guard !lowerEvidence.isEmpty else {
            return decision(.pending, ["NO_DECISIVE_EVIDENCE"])
        }
        if !request.conditions.isEmpty {
            return decision(.conditional, ["CONDITIONS_RECORDED"], lowerEvidence.map(\.evidenceID))
        }
        if let basis = request.reconstructionBasis, !basis.isEmpty,
           lowerEvidence.contains(where: { $0.grade == .e2 || $0.grade == .e3 }) {
            return decision(.reconstructable, ["RECONSTRUCTION_BASIS_PRESENT"], lowerEvidence.map(\.evidenceID))
        }
        if lowerEvidence.allSatisfy({ $0.grade == .e0 || $0.grade == .e1 }) {
            return decision(.identifiableOnly, ["STATIC_IDENTIFICATION_ONLY"], lowerEvidence.map(\.evidenceID))
        }
        return decision(.pending, ["RECONSTRUCTION_BASIS_MISSING"], lowerEvidence.map(\.evidenceID))
    }
}
