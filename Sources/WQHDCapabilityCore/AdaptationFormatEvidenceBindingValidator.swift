import Foundation

public struct AdaptationFormatEvidenceBindingResult: Codable, Hashable, Sendable {
    public let status: AdaptationValidationStatus
    public let boundEvidenceIDs: [String]
    public let issues: [AdaptationValidationIssue]
}

public struct AdaptationFormatEvidenceBindingValidator: Sendable {
    public init() {}

    public func validate(profileID: String, evidenceRefs: [String], packageEvidenceIDs: Set<String>,
                         records: [EvidenceRecord]?, acceptedLedgerEvidenceIDs: Set<String>?,
                         expectedScope: TargetScope?) -> AdaptationFormatEvidenceBindingResult {
        var issues: [AdaptationValidationIssue] = []
        guard let records, let acceptedLedgerEvidenceIDs, let expectedScope else {
            return .init(status: .unknown, boundEvidenceIDs: [],
                         issues: [.init(code: "WQADP-EVD-002", status: .unknown, path: profileID)])
        }
        let grouped = Dictionary(grouping: records, by: \.evidenceID)
        if Set(evidenceRefs).count != evidenceRefs.count {
            issues.append(.init(code: "WQADP-EVD-009", status: .fail, path: profileID))
        }
        var bound: [String] = []
        for id in Set(evidenceRefs).sorted() {
            guard packageEvidenceIDs.contains(id), let matches = grouped[id], matches.count == 1,
                  let record = matches.first else {
                issues.append(.init(code: "WQADP-EVD-002", status: .unknown, path: profileID+"."+id))
                continue
            }
            guard expectedScope.isComplete else {
                issues.append(.init(code: "WQADP-EVD-002", status: .unknown, path: profileID+"."+id))
                continue
            }
            guard record.scope == expectedScope else {
                issues.append(.init(code: "WQADP-EVD-004", status: .blocked, path: profileID+"."+id))
                continue
            }
            guard acceptedLedgerEvidenceIDs.contains(id) else {
                issues.append(.init(code: "WQADP-EVD-006", status: .unknown, path: profileID+"."+id))
                continue
            }
            bound.append(id)
        }
        if evidenceRefs.isEmpty {
            issues.append(.init(code: "WQADP-EVD-002", status: .unknown, path: profileID))
        }
        issues.sort { ($0.code, $0.path) < ($1.code, $1.path) }
        let status: AdaptationValidationStatus = issues.contains { $0.status == .fail } ? .fail :
            (issues.contains { $0.status == .blocked } ? .blocked :
             (issues.isEmpty ? .pass : .unknown))
        return .init(status: status, boundEvidenceIDs: bound, issues: issues)
    }
}
