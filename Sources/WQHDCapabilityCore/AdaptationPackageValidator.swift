import Foundation

public struct AdaptationPackageValidator: Sendable {
    public init() {}
    public func validate(_ envelope: AdaptationPackageEnvelope, trustSnapshot: AdaptationTrustSnapshot,
                         scopeID: String, changes: [AdaptationChangeSnapshot] = [],
                         knownDimensions: Set<String> = ["app_version","app_build","os_version","os_build","target_identity","schema","read_logic","format"],
                         context: AdaptationPackageValidationContext? = nil) -> AdaptationPackageValidationReport {
        let schemaIssues = AdaptationPackageSchemaValidator().validate(envelope)
        let semantic = AdaptationPackageSemanticDecoder().validate(envelope)
        let trust = AdaptationPackageTrustEvaluator().evaluate(trustSnapshot)
        let freshness = AdaptationFreshnessInvalidationEngine().evaluate(scopeID: scopeID,
            knownDimensions: knownDimensions, changes: changes)
        var identity: AdaptationIdentityMatchResult?
        var evidenceLedger: AdaptationEvidenceLedgerResult?
        var issues = schemaIssues + semantic.issues + trust.issues
        issues += semantic.featureGraphs.flatMap(\.issues)
        issues += semantic.formatProfiles.flatMap(\.issues)
        if let input = context?.identity {
            identity = AdaptationTargetIdentityValidator().validate(snapshot: input.snapshot,
                applicability: input.applicability, evidence: input.evidence, evaluatedAt: input.evaluatedAt)
            if let identity, identity.status != .pass {
                issues.append(.init(code: "WQADP-ID-008", status: identity.status, path: "target_identity"))
            }
        } else {
            issues.append(.init(code: "WQADP-ID-008", status: .unknown, path: "target_identity"))
        }
        if let records = context?.evidenceRecords, let scope = context?.evidenceScope, let context {
            evidenceLedger = AdaptationEvidenceLedgerValidator().validate(records, expectedScope: scope,
                evaluatedAt: context.evaluatedAt, observedInvalidatingEvents: context.observedInvalidatingEvents)
            if let evidenceLedger, evidenceLedger.status != .pass {
                issues.append(contentsOf: evidenceLedger.issues)
            }
            let recordsByID = Dictionary(grouping: records, by: \\.evidenceID)
            let packageEvidence = envelope.root.objectValue?["evidence"]?.arrayValue ?? []
            for (index, item) in packageEvidence.enumerated() {
                guard let object = item.objectValue,
                      let evidenceID = object["evidence_id"]?.stringValue else { continue }
                guard let matches = recordsByID[evidenceID], matches.count == 1,
                      let record = matches.first else {
                    issues.append(.init(code: "WQADP-EVD-002", status: .unknown,
                        path: "$.evidence[\\(index)].evidence_id"))
                    continue
                }
                if let declaredTargetID = object["target_id"]?.stringValue,
                   declaredTargetID != record.scope.targetID {
                    issues.append(.init(code: "WQADP-EVD-004", status: .blocked,
                        path: "$.evidence[\\(index)].target_id"))
                }
            }
        } else {
            issues.append(.init(code: "WQADP-EVD-001", status: .unknown, path: "evidence_ledger"))
        }
        if freshness.state == .stale {
            issues.append(.init(code: "WQADP-FRS-001", status: .blocked,
                path: freshness.invalidatedDimensions.joined(separator: ",")))
        } else if freshness.state == .unknown || freshness.state == .conflict {
            issues.append(.init(code: "WQADP-FRS-002", status: .unknown, path: scopeID))
        }
        issues.sort { ($0.code,$0.path) < ($1.code,$1.path) }
        let semanticFailure = semantic.featureGraphs.contains { $0.status == .fail } ||
            semantic.formatProfiles.contains { $0.status == .fail }
        let semanticUnknown = semantic.featureGraphs.contains { $0.status == .unknown } ||
            semantic.formatProfiles.contains { $0.status == .unknown }
        let status: AdaptationValidationStatus
        if schemaIssues.contains(where: { $0.status == .fail }) || !semantic.issues.isEmpty || semanticFailure {
            status = .fail
        } else if trust.status == .quarantined {
            status = .quarantined
        } else if issues.contains(where: { $0.code == "WQADP-EVD-004" }) {
            status = .blocked
        } else if issues.contains(where: { $0.code == "WQADP-EVD-002" }) {
            status = .unknown
        } else if freshness.state == .stale {
            status = .blocked
        } else if trust.status != .pass || freshness.state != .current ||
                    identity?.status != .pass || evidenceLedger?.status != .pass || semanticUnknown {
            status = .unknown
        } else {
            status = .pass
        }
        return AdaptationPackageValidationReport(status: status, issues: issues, trust: trust,
            freshness: freshness, identity: identity, featureGraphs: semantic.featureGraphs,
            formatProfiles: semantic.formatProfiles, evidenceLedger: evidenceLedger)
    }
}
