import Foundation

public struct AdaptationPackageTrustEvaluator: Sendable {
    public init() {}
    public func evaluate(_ snapshot: AdaptationTrustSnapshot) -> AdaptationTrustResult {
        let states = [snapshot.signatureState, snapshot.publisherState, snapshot.digestState,
                      snapshot.revocationState, snapshot.timeState, snapshot.revisionState]
        var issues: [AdaptationValidationIssue] = []
        let names = ["signature","publisher","digest","revocation","time","revision"]
        for (name, state) in zip(names, states) where state != .verified {
            let code: String
            switch (name, state) {
            case ("signature", .missing): code = "WQADP-TRU-001"
            case ("signature", .invalid): code = "WQADP-TRU-002"
            case ("publisher", .invalid): code = "WQADP-TRU-003"
            case ("digest", .invalid): code = "WQADP-TRU-004"
            case ("publisher", .revoked): code = "WQADP-TRU-005"
            case ("revocation", .revoked): code = "WQADP-TRU-006"
            case ("revocation", .unknown): code = "WQADP-TRU-007"
            case ("time", .expired): code = "WQADP-TRU-008"
            case ("time", .unknown): code = "WQADP-TRU-010"
            case ("time", .clockRollbackDetected): code = "WQADP-TRU-012"
            case ("revision", .invalid): code = "WQADP-TRU-011"
            default: code = "WQADP-TRU-014"
            }
            issues.append(AdaptationValidationIssue(code: code, status: state == .unknown ? .unknown : .quarantined, path: name))
        }
        let status: AdaptationValidationStatus = issues.isEmpty ? .pass :
            (states.contains(.missing) || states.contains(.invalid) || states.contains(.revoked) || states.contains(.expired) || states.contains(.clockRollbackDetected) ? .quarantined : .unknown)
        return AdaptationTrustResult(status: status, states: snapshot,
                                     issues: issues.sorted { ($0.code,$0.path) < ($1.code,$1.path) })
    }
}
