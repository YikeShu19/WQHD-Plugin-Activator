import Foundation

public struct AdaptationPackageValidator: Sendable {
    public init() {}
    public func validate(_ envelope: AdaptationPackageEnvelope, trustSnapshot: AdaptationTrustSnapshot,
                         scopeID: String, changes: [AdaptationChangeSnapshot] = [],
                         knownDimensions: Set<String> = ["app_version","app_build","os_version","os_build","target_identity","schema","read_logic","format"],
                         context: AdaptationPackageValidationContext? = nil) -> AdaptationPackageValidationReport {
        let schemaIssues = AdaptationPackageSchemaValidator().validate(envelope)
        let semantic = AdaptationPackageSemanticDecoder().validate(envelope, context: context)
        let evaluationDate = context?.evaluatedAt ?? trustSnapshot.evaluatedAt
        let timestampConflict = context?.evaluatedAt != nil && trustSnapshot.evaluatedAt != nil &&
            context!.evaluatedAt != trustSnapshot.evaluatedAt!
        let temporal = AdaptationManifestTemporalValidator().evaluate(envelope,
            evaluatedAt: timestampConflict ? nil : evaluationDate)
        let effectiveTimeState: AdaptationTrustState
        if trustSnapshot.timeState != .verified {
            effectiveTimeState = trustSnapshot.timeState
        } else {
            switch temporal.state {
            case .current: effectiveTimeState = .verified
            case .expired: effectiveTimeState = .expired
            case .notYetValid, .unknown: effectiveTimeState = .unknown
            }
        }
        let effectiveTrustSnapshot = AdaptationTrustSnapshot(snapshotID: trustSnapshot.snapshotID,
            signatureState: trustSnapshot.signatureState, publisherState: trustSnapshot.publisherState,
            digestState: trustSnapshot.digestState, revocationState: trustSnapshot.revocationState,
            timeState: effectiveTimeState, revisionState: trustSnapshot.revisionState,
            evaluatedAt: timestampConflict ? nil : evaluationDate)
        let trust = AdaptationPackageTrustEvaluator().evaluate(effectiveTrustSnapshot)
        let freshness = AdaptationFreshnessInvalidationEngine().evaluate(scopeID: scopeID,
            knownDimensions: knownDimensions, changes: changes)
        var identity: AdaptationIdentityMatchResult?
        var evidenceLedger: AdaptationEvidenceLedgerResult?
        var packageIdentityBindingFailed = false
        var packageIdentityBindingUnknown = false
        var profileEvidenceBindingFailed = false
        var issues = schemaIssues + semantic.issues + trust.issues
        issues += semantic.featureGraphs.flatMap(\.issues)
        issues += semantic.formatProfiles.flatMap(\.issues)
        if let input = context?.identity {
            identity = AdaptationTargetIdentityValidator().validate(snapshot: input.snapshot,
                applicability: input.applicability, evidence: input.evidence, evaluatedAt: input.evaluatedAt)
            if let identity, identity.status != .pass {
                issues.append(.init(code: "WQADP-ID-008", status: identity.status, path: "target_identity"))
            }
            if let target = envelope.root.objectValue?["target"]?.objectValue {
                let targetID = target["target_id"]?.stringValue
                let platform = target["platform"]?.stringValue
                let bundleID = target["bundle_id"]?.stringValue
                let channel = target["distribution_channel"]?.stringValue
                let installMode = target["install_mode"]?.stringValue
                let routeMatches: Bool
                switch installMode {
                case "INDEPENDENT_APP":
                    routeMatches = input.snapshot.executionContext.route == .standaloneOfficialApp &&
                        input.applicability.allowedRoutes.contains(.standaloneOfficialApp)
                case "LIVE_CONTAINER_GUEST":
                    routeMatches = input.snapshot.executionContext.route == .liveContainerGuest &&
                        input.applicability.allowedRoutes.contains(.liveContainerGuest)
                case "UNKNOWN":
                    routeMatches = true
                default:
                    routeMatches = false
                }
                let channelMatches = channel == "UNKNOWN" ||
                    (channel == input.snapshot.distributionChannel.rawValue &&
                     input.applicability.allowedChannels.contains(input.snapshot.distributionChannel))
                let identityFieldsMatch = targetID == input.snapshot.targetID &&
                    targetID == input.applicability.targetID &&
                    platform == input.snapshot.platform && platform == input.applicability.platform &&
                    bundleID == input.snapshot.bundleID && bundleID == input.applicability.bundleID
                if !identityFieldsMatch || !channelMatches || !routeMatches {
                    packageIdentityBindingFailed = true
                    issues.append(.init(code: "WQADP-ID-010", status: .fail, path: "$.target"))
                } else if channel == "UNKNOWN" || installMode == "UNKNOWN" {
                    packageIdentityBindingUnknown = true
                    issues.append(.init(code: "WQADP-ID-008", status: .unknown,
                        path: "$.target.distribution_channel/install_mode"))
                }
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
            let recordsByID = Dictionary(grouping: records, by: \.evidenceID)
            let packageEvidence = envelope.root.objectValue?["evidence"]?.arrayValue ?? []
            let packageEvidenceIDs = Set(packageEvidence.compactMap { $0.objectValue?["evidence_id"]?.stringValue })
            let acceptedEvidenceIDs = Set(evidenceLedger?.evidenceIDs ?? [])
            let features = envelope.root.objectValue?["features"]?.arrayValue ?? []
            for (featureIndex, featureValue) in features.enumerated() {
                guard let feature = featureValue.objectValue,
                      let format = feature["data_format"]?.objectValue,
                      let formatID = format["format_id"]?.stringValue else { continue }
                let refs = format["evidence_refs"]?.arrayValue?.compactMap(\.stringValue) ?? []
                let binding = AdaptationFormatEvidenceBindingValidator().validate(
                    profileID: formatID, evidenceRefs: refs, packageEvidenceIDs: packageEvidenceIDs,
                    records: records, acceptedLedgerEvidenceIDs: acceptedEvidenceIDs, expectedScope: scope)
                if binding.status == .fail { profileEvidenceBindingFailed = true }
                issues += binding.issues.map {
                    .init(code: $0.code, status: $0.status,
                          path: "$.features[\(featureIndex)].data_format.evidence_refs." + $0.path)
                }
            }
            for (index, item) in packageEvidence.enumerated() {
                guard let object = item.objectValue,
                      let evidenceID = object["evidence_id"]?.stringValue else { continue }
                guard let matches = recordsByID[evidenceID], matches.count == 1,
                      let record = matches.first else {
                    issues.append(.init(code: "WQADP-EVD-002", status: .unknown,
                        path: "$.evidence[\(index)].evidence_id"))
                    continue
                }
                if let declaredTargetID = object["target_id"]?.stringValue,
                   declaredTargetID != record.scope.targetID {
                    issues.append(.init(code: "WQADP-EVD-004", status: .blocked,
                        path: "$.evidence[\(index)].target_id"))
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
        let semanticBlocked = semantic.featureGraphs.contains { $0.status == .blocked }
        let semanticUnknown = semantic.featureGraphs.contains { $0.status == .unknown } ||
            semantic.formatProfiles.contains { $0.status == .unknown }
        let status: AdaptationValidationStatus
        if packageIdentityBindingFailed || profileEvidenceBindingFailed ||
            schemaIssues.contains(where: { $0.status == .fail }) ||
            !semantic.issues.isEmpty || semanticFailure {
            status = .fail
        } else if trust.status == .quarantined {
            status = .quarantined
        } else if issues.contains(where: { $0.code == "WQADP-EVD-004" }) || semanticBlocked {
            status = .blocked
        } else if issues.contains(where: { $0.code == "WQADP-EVD-002" }) || packageIdentityBindingUnknown {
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
            freshness: freshness, manifestTemporal: temporal, identity: identity, featureGraphs: semantic.featureGraphs,
            formatProfiles: semantic.formatProfiles, formatSamples: semantic.formatSamples,
            rawFormatSamples: semantic.rawFormatSamples, evidenceLedger: evidenceLedger,
            recommendations: semantic.recommendations)
    }
}
