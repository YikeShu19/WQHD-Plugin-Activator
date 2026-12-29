import Foundation

public struct AdaptationPackageValidator: Sendable {
    public init() {}
    public func validate(_ envelope: AdaptationPackageEnvelope, trustSnapshot: AdaptationTrustSnapshot,
                         scopeID: String, changes: [AdaptationChangeSnapshot] = [],
                         knownDimensions: Set<String> = ["app_version","app_build","os_version","os_build","target_identity","schema","read_logic","format"]) -> AdaptationPackageValidationReport {
        let schemaIssues = AdaptationPackageSchemaValidator().validate(envelope)
        let trust = AdaptationPackageTrustEvaluator().evaluate(trustSnapshot)
        let freshness = AdaptationFreshnessInvalidationEngine().evaluate(scopeID: scopeID,
            knownDimensions: knownDimensions, changes: changes)
        var issues = schemaIssues + trust.issues
        if freshness.state == .stale {
            issues.append(AdaptationValidationIssue(code: "WQADP-FRS-001", status: .blocked,
                path: freshness.invalidatedDimensions.joined(separator: ",")))
        } else if freshness.state == .unknown || freshness.state == .conflict {
            issues.append(AdaptationValidationIssue(code: "WQADP-FRS-002", status: .unknown, path: scopeID))
        }
        issues.sort { ($0.code,$0.path) < ($1.code,$1.path) }
        let status: AdaptationValidationStatus
        if !schemaIssues.isEmpty { status = .fail }
        else if trust.status != .pass { status = trust.status }
        else if freshness.state == .stale { status = .blocked }
        else if freshness.state != .current { status = .unknown }
        else { status = .pass }
        return AdaptationPackageValidationReport(status: status, issues: issues, trust: trust, freshness: freshness)
    }
}
