import Foundation

public struct TargetIdentityMatcher: Sendable {
    public init() {}

    public func match(snapshot: TargetAppIdentitySnapshot, applicability: TargetAppApplicability,
                      evidence: [EvidenceRecord], evaluatedAt: Date) -> TargetIdentityMatchReport {
        var fields: [IdentityFieldMatchResult] = []
        var reasons = Set<TargetIdentityReasonCode>()
        func add(_ field: IdentityField, _ status: IdentityFieldMatchStatus,
                 _ reason: TargetIdentityReasonCode? = nil) {
            fields.append(IdentityFieldMatchResult(field: field, status: status, reasonCode: reason))
            if let reason { reasons.insert(reason) }
        }
        guard snapshot.isStructurallyValid else {
            add(.targetID, .unknown, .identityEvidenceIncomplete)
            return makeReport(.unknown, snapshot, applicability, fields, reasons, [], evaluatedAt, false)
        }
        guard applicability.isStructurallyValid else {
            add(.targetID, .unknown, .applicabilityConstraintInvalid)
            return makeReport(.unknown, snapshot, applicability, fields, reasons, [], evaluatedAt, false)
        }

        if !AppBuildConstraint.validToken(snapshot.targetID) {
            add(.targetID, .unknown, .targetIDMissing)
        } else {
            let ok = snapshot.targetID == applicability.targetID
            add(.targetID, ok ? .match : .mismatch, ok ? nil : .targetIDMismatch)
        }
        compareString(snapshot.platform, applicability.platform, .platform, .platformUnknown, .platformMismatch, add)
        compareString(snapshot.bundleID, applicability.bundleID, .bundleID, .bundleIDUnknown, .bundleIDMismatch, add)
        compareVersion(snapshot.appMarketingVersion, applicability.appVersionRange, .appMarketingVersion,
                       .appVersionUnknown, .appVersionInvalid, .appVersionOutOfRange, add)
        compareBuild(snapshot.appBuild, applicability.appBuildConstraint, .appBuild,
                     .appBuildUnknown, .appBuildMismatch, add)
        compareVersion(snapshot.osVersion, applicability.osVersionRange, .osVersion,
                       .osVersionUnknown, .osVersionInvalid, .osVersionOutOfRange, add)

        switch applicability.osBuildConstraint.matches(snapshot.osBuild) {
        case .some(true): add(.osBuild, .match)
        case .some(false): add(.osBuild, .mismatch, .osBuildMismatch)
        case .none:
            if case .explicitlyNotRequired = applicability.osBuildConstraint { add(.osBuild, .notApplicable) }
            else { add(.osBuild, .unknown, .osBuildUnknown) }
        }

        if snapshot.distributionChannel == .unknown {
            add(.distributionChannel, .unknown, .distributionChannelUnknown)
        } else if applicability.allowedChannels.contains(snapshot.distributionChannel) {
            add(.distributionChannel, .match)
        } else { add(.distributionChannel, .mismatch, .distributionChannelMismatch) }

        switch applicability.architectureConstraint {
        case .explicitlyNotRequired: add(.architecture, .notApplicable)
        case .unknown: add(.architecture, .unknown, .architectureUnknown)
        case .allowList(let values):
            if snapshot.architecture == .unknown { add(.architecture, .unknown, .architectureUnknown) }
            else if values.contains(snapshot.architecture) { add(.architecture, .match) }
            else { add(.architecture, .mismatch, .architectureMismatch) }
        }

        if snapshot.executionContext.route == .unknown {
            add(.executionRoute, .unknown, .executionRouteUnknown)
        } else if applicability.allowedRoutes.contains(snapshot.executionContext.route) {
            add(.executionRoute, .match)
        } else { add(.executionRoute, .mismatch, .executionRouteMismatch) }

        switch snapshot.executionContext.route {
        case .liveContainerGuest:
            guard let guest = snapshot.executionContext.guestHost else {
                add(.guestHostBundleID, applicability.requiresGuestHostIdentity ? .unknown : .notApplicable,
                    applicability.requiresGuestHostIdentity ? .guestHostIdentityMissing : nil)
                break
            }
            if !guest.isStructurallyValid { add(.guestHostBundleID, .unknown, .guestContextConflict) }
            else if applicability.requiresGuestHostIdentity && !guest.hasRequiredHostIdentity {
                add(.guestHostBundleID, .unknown, .guestHostIdentityMissing)
            } else { add(.guestHostBundleID, .match) }
        case .standaloneOfficialApp:
            if snapshot.executionContext.guestHost != nil {
                add(.guestHostBundleID, .unknown, .guestContextConflict)
            } else { add(.guestHostBundleID, .notApplicable) }
        case .unknown: add(.guestHostBundleID, .unknown, .executionRouteUnknown)
        }

        switch applicability.installationInstanceConstraint {
        case .notRequired: add(.installationInstanceID, .notApplicable)
        case .unknown: add(.installationInstanceID, .unknown, .installationInstanceUnknown)
        case .exact(let expected):
            guard let actual = snapshot.installationInstanceID, AppBuildConstraint.validToken(actual) else {
                add(.installationInstanceID, .unknown, .installationInstanceUnknown)
                break
            }
            let ok = actual == expected
            add(.installationInstanceID, ok ? .match : .mismatch, ok ? nil : .installationInstanceMismatch)
        }

        var evidenceFields = applicability.requiredIdentityFields
        if case .explicitlyNotRequired = applicability.osBuildConstraint {} else { evidenceFields.insert(.osBuild) }
        if case .explicitlyNotRequired = applicability.architectureConstraint {} else { evidenceFields.insert(.architecture) }
        if case .exact = applicability.installationInstanceConstraint { evidenceFields.insert(.installationInstanceID) }
        if applicability.requiresGuestHostIdentity { evidenceFields.insert(.guestHostBundleID) }
        let validation = validateEvidence(snapshot, evidenceFields, evidence, evaluatedAt)
        reasons.formUnion(validation.reasons)
        if validation.status == .unknown {
            add(.targetID, .unknown,
                validation.reasons.sorted { $0.rawValue < $1.rawValue }.first ?? .identityEvidenceIncomplete)
        }
        if snapshot.capturedAt == nil { add(.targetID, .unknown, .captureTimeMissing) }
        else if let date = snapshot.capturedAt, date.timeIntervalSince1970 < 0 || date > evaluatedAt {
            add(.targetID, .unknown, .captureTimeInvalid)
        }

        fields.sort {
            if $0.field.rawValue != $1.field.rawValue { return $0.field.rawValue < $1.field.rawValue }
            return ($0.reasonCode?.rawValue ?? "") < ($1.reasonCode?.rawValue ?? "")
        }
        let status: TargetIdentityMatchStatus
        if reasons.contains(.identityEvidenceConflict) || reasons.contains(.guestContextConflict) {
            status = .unknown
        } else if fields.contains(where: { $0.status == .mismatch }) {
            status = .mismatch
        } else if fields.contains(where: { $0.status == .unknown }) || validation.status == .unknown {
            status = .unknown
        } else { status = .match }

        return makeReport(status, snapshot, applicability, fields, reasons,
                          validation.evidenceIDs, evaluatedAt, validation.directObservationBacked)
    }

    private func makeReport(_ status: TargetIdentityMatchStatus, _ snapshot: TargetAppIdentitySnapshot,
                            _ applicability: TargetAppApplicability, _ fields: [IdentityFieldMatchResult],
                            _ reasons: Set<TargetIdentityReasonCode>, _ ids: [String],
                            _ date: Date, _ direct: Bool) -> TargetIdentityMatchReport {
        TargetIdentityMatchReport(status: status, targetID: snapshot.targetID, snapshotID: snapshot.snapshotID,
            applicabilityID: applicability.applicabilityID,
            fieldResults: fields.sorted { $0.field.rawValue < $1.field.rawValue },
            reasonCodes: reasons.sorted { $0.rawValue < $1.rawValue }, evidenceIDs: ids.sorted(),
            evaluatedAt: date, isDirectObservationBacked: direct)
    }

    private func compareString(_ actual: String?, _ expected: String, _ field: IdentityField,
                               _ unknown: TargetIdentityReasonCode, _ mismatch: TargetIdentityReasonCode,
                               _ add: (IdentityField, IdentityFieldMatchStatus, TargetIdentityReasonCode?) -> Void) {
        guard let actual, AppBuildConstraint.validToken(actual) else { add(field, .unknown, unknown); return }
        let ok = actual == expected
        add(field, ok ? .match : .mismatch, ok ? nil : mismatch)
    }

    private func compareVersion(_ actual: String?, _ range: VersionRange, _ field: IdentityField,
                                _ missing: TargetIdentityReasonCode, _ invalid: TargetIdentityReasonCode,
                                _ outOfRange: TargetIdentityReasonCode,
                                _ add: (IdentityField, IdentityFieldMatchStatus, TargetIdentityReasonCode?) -> Void) {
        guard let actual, AppBuildConstraint.validToken(actual) else { add(field, .unknown, missing); return }
        guard let parsed = try? NumericDottedVersion(actual) else { add(field, .unknown, invalid); return }
        let ok = range.contains(parsed)
        add(field, ok ? .match : .mismatch, ok ? nil : outOfRange)
    }

    private func compareBuild(_ actual: String?, _ constraint: AppBuildConstraint, _ field: IdentityField,
                              _ unknown: TargetIdentityReasonCode, _ mismatch: TargetIdentityReasonCode,
                              _ add: (IdentityField, IdentityFieldMatchStatus, TargetIdentityReasonCode?) -> Void) {
        switch constraint.matches(actual) {
        case .some(true): add(field, .match, nil)
        case .some(false): add(field, .mismatch, mismatch)
        case .none: add(field, .unknown, unknown)
        }
    }

    private func validateEvidence(_ snapshot: TargetAppIdentitySnapshot, _ required: Set<IdentityField>,
                                  _ evidence: [EvidenceRecord], _ evaluatedAt: Date)
        -> (status: IdentityFieldMatchStatus, reasons: Set<TargetIdentityReasonCode>,
            evidenceIDs: [String], directObservationBacked: Bool) {
        let refs = snapshot.identityEvidenceReferences
        guard !refs.isEmpty else { return (.unknown, [.identityEvidenceMissing], [], false) }
        guard refs.count <= 32, refs.allSatisfy(\.isStructurallyValid) else {
            return (.unknown, [.identityEvidenceIncomplete], [], false)
        }
        let ids = refs.map(\.evidenceID)
        guard Set(ids).count == ids.count else { return (.unknown, [.identityEvidenceConflict], [], false) }

        let grouped = Dictionary(grouping: evidence, by: \.evidenceID)
        let expectedScope = snapshot.makeTargetScope()
        var covered = Set<IdentityField>()
        var directCovered = Set<IdentityField>()
        var accepted: [String] = []
        var reasons = Set<TargetIdentityReasonCode>()

        for ref in refs {
            guard let rows = grouped[ref.evidenceID], rows.count == 1, let record = rows.first else {
                reasons.insert(.identityEvidenceIncomplete); continue
            }
            guard record.scope == expectedScope else { reasons.insert(.identityEvidenceConflict); continue }
            guard record.isUsable(at: evaluatedAt) else { reasons.insert(.identityEvidenceStale); continue }
            let roleOK: Bool
            switch ref.role {
            case .packageDeclared, .sourceDocumented, .userDeclared:
                roleOK = record.evidenceType == .sourceDoc || record.evidenceType == .sourceCode ||
                    record.evidenceType == .staticAnalysis
            case .directObservation: roleOK = record.evidenceType == .targetObservation && record.grade == .e4
            case .syntheticFixture: roleOK = record.evidenceType == .syntheticTest && record.grade == .e3
            }
            guard roleOK else { reasons.insert(.identityEvidenceIncomplete); continue }
            if let captured = snapshot.capturedAt, record.observedAt > captured {
                reasons.insert(.identityEvidenceConflict); continue
            }
            covered.formUnion(ref.coveredFields)
            if ref.role == .directObservation { directCovered.formUnion(ref.coveredFields) }
            accepted.append(record.evidenceID)
        }
        if !required.isSubset(of: covered) { reasons.insert(.identityEvidenceIncomplete) }
        if !reasons.isEmpty { return (.unknown, reasons, accepted, false) }
        return (.match, [], accepted, required.isSubset(of: directCovered))
    }
}
