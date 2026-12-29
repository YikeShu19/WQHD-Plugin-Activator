import Foundation

public struct AdaptationIdentityMatchResult: Codable, Hashable, Sendable {
    public let status: AdaptationValidationStatus
    public let report: TargetIdentityMatchReport
}
public struct AdaptationTargetIdentityValidator: Sendable {
    public init() {}
    public func validate(snapshot: TargetAppIdentitySnapshot, applicability: TargetAppApplicability,
                         evidence: [EvidenceRecord], evaluatedAt: Date) -> AdaptationIdentityMatchResult {
        let report = TargetIdentityMatcher().match(snapshot: snapshot, applicability: applicability,
            evidence: evidence, evaluatedAt: evaluatedAt)
        let status: AdaptationValidationStatus
        switch report.status {
        case .match: status = .pass
        case .mismatch: status = .blocked
        case .unknown: status = .unknown
        case .notApplicable: status = .blocked
        }
        return AdaptationIdentityMatchResult(status: status, report: report)
    }
}
public struct AdaptationEvidenceLedgerResult: Codable, Hashable, Sendable {
    public let status: AdaptationValidationStatus
    public let evidenceIDs: [String]
    public let issues: [AdaptationValidationIssue]
}
public struct AdaptationEvidenceLedgerValidator: Sendable {
    public init() {}
    public func validate(_ records: [EvidenceRecord], expectedScope: TargetScope, evaluatedAt: Date,
                         observedInvalidatingEvents: Set<String> = []) -> AdaptationEvidenceLedgerResult {
        var issues: [AdaptationValidationIssue] = []
        let grouped = Dictionary(grouping: records, by: \.evidenceID)
        for id in grouped.keys.sorted() {
            guard let rows = grouped[id] else { continue }
            if rows.count != 1 {
                issues.append(.init(code: "WQADP-EVD-001", status: .fail, path: id))
                continue
            }
            guard let record = rows.first else { continue }
            if record.scope != expectedScope {
                issues.append(.init(code: "WQADP-EVD-004", status: .blocked, path: id))
                continue
            }
            if !record.sourceLocator.isValid || !record.hasValidGradeTypePairing() ||
                !record.hasCompatibleSourceKind() {
                issues.append(.init(code: "WQADP-EVD-005", status: .fail, path: id))
                continue
            }
            if !record.isUsable(at: evaluatedAt, observedInvalidatingEvents: observedInvalidatingEvents) {
                issues.append(.init(code: "WQADP-EVD-006", status: .unknown, path: id))
            }
        }
        let accepted = records.filter { record in
            grouped[record.evidenceID]?.count == 1 &&
            record.scope == expectedScope &&
            record.sourceLocator.isValid &&
            record.hasValidGradeTypePairing() &&
            record.hasCompatibleSourceKind() &&
            record.isUsable(at: evaluatedAt, observedInvalidatingEvents: observedInvalidatingEvents)
        }.map(\.evidenceID).sorted()
        issues.sort { ($0.code,$0.path) < ($1.code,$1.path) }
        let status: AdaptationValidationStatus = issues.contains(where: { $0.status == .fail }) ? .fail :
            (issues.contains(where: { $0.status == .blocked }) ? .blocked :
             (issues.isEmpty ? .pass : .unknown))
        return AdaptationEvidenceLedgerResult(status: status, evidenceIDs: accepted, issues: issues)
    }
}
