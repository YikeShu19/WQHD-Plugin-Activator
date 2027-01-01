import Foundation
import XCTest
import WQHDCapabilityCore

final class VerifiedTargetEvidenceBridgeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(route: TargetExecutionRoute = .standaloneOfficialApp,
                          host: GuestHostIdentity? = nil, revision: Int = 1,
                          bundleID: String = "com.example.target",
                          evidenceID: String = "identity-e4") -> TargetAppIdentitySnapshot {
        TargetAppIdentitySnapshot(snapshotID: "snapshot-1", identityRevision: revision,
            targetID: "target-1", platform: "iOS", bundleID: bundleID,
            appMarketingVersion: "27.0", appBuild: "27A1", osVersion: "27.0", osBuild: "27A1",
            distributionChannel: .appStore, architecture: .arm64,
            executionContext: TargetExecutionContext(route: route, guestHost: host),
            capturedAt: now.addingTimeInterval(-60),
            identityEvidenceReferences: [IdentityEvidenceReference(evidenceID: evidenceID,
                coveredFields: Set(IdentityField.allCases), role: .directObservation)],
            installationInstanceID: "install-1")
    }

    private func applicability(route: TargetExecutionRoute = .standaloneOfficialApp,
                               guestRequired: Bool = false,
                               bundleID: String = "com.example.target") -> TargetAppApplicability {
        let version = try! NumericDottedVersion("27.0")
        return TargetAppApplicability(applicabilityID: "applicability-1", targetID: "target-1",
            platform: "iOS", bundleID: bundleID,
            appVersionRange: VersionRange(lowerBound: VersionBound(version, inclusive: true),
                                          upperBound: VersionBound(version, inclusive: true)),
            appBuildConstraint: .exact("27A1"),
            osVersionRange: VersionRange(lowerBound: VersionBound(version, inclusive: true),
                                         upperBound: VersionBound(version, inclusive: true)),
            osBuildConstraint: .exact("27A1"), allowedChannels: [.appStore],
            architectureConstraint: .allowList([.arm64]), allowedRoutes: [route],
            requiredIdentityFields: Set(IdentityField.allCases), requiresGuestHostIdentity: guestRequired)
    }

    private func identityEvidence(_ snapshot: TargetAppIdentitySnapshot) -> EvidenceRecord {
        EvidenceRecord(evidenceID: "identity-e4", evidenceType: .targetObservation, grade: .e4,
            result: .pass, scope: snapshot.makeTargetScope(),
            sourceLocator: EvidenceSourceLocator(kind: .targetObservation,
                artifactSHA256: String(repeating: "a", count: 64), methodSummary: "synthetic direct identity observation"),
            observedAt: snapshot.capturedAt!, reviewer: "synthetic-test")
    }

    private func context(route: TargetExecutionRoute = .standaloneOfficialApp,
                         host: GuestHostIdentity? = nil, revision: Int = 1) throws -> VerifiedTargetContext {
        let s = snapshot(route: route, host: host, revision: revision)
        return try VerifiedTargetContext.verify(snapshot: s,
            applicability: applicability(route: route, guestRequired: route == .liveContainerGuest),
            identityEvidence: [identityEvidence(s)], evaluatedAt: now)
    }

    private func staticEvidence(_ id: String, scope: TargetScope, observedAt: Date? = nil) -> EvidenceRecord {
        EvidenceRecord(evidenceID: id, evidenceType: .staticAnalysis, grade: .e0, result: .pass,
            scope: scope,
            sourceLocator: EvidenceSourceLocator(kind: .archiveEntry,
                artifactSHA256: String(repeating: "b", count: 64),
                archivePath: "Payload/Example.dylib", archiveSourceIndex: 0),
            observedAt: observedAt ?? now.addingTimeInterval(-30), reviewer: "synthetic-test")
    }

    private func catalog(_ ids: [String]) -> FeatureCatalog {
        FeatureCatalog(groups: [], features: ids.map {
            FeatureDefinition(featureID: $0, groupID: "group", keyIDs: [])
        }, keys: [], dependencies: [], exclusionGroups: [])
    }

    private func trustedTime() -> EvidenceTimeAssessment {
        EvidenceTimeAssessment(observedAt: now.addingTimeInterval(-30),
            recordedAt: now.addingTimeInterval(-10), evaluatedAt: now,
            source: .trustedExternal, trustState: .verified)
    }

    func testVT01VerifiedContextRequiresDirectMatchedEvidence() throws {
        XCTAssertEqual(try context().matchReport.status, .match)
    }

    func testVT02SnapshotAndApplicabilityMismatchRejected() {
        let s = snapshot(bundleID: "com.other.target")
        XCTAssertThrowsError(try VerifiedTargetContext.verify(snapshot: s,
            applicability: applicability(), identityEvidence: [identityEvidence(s)], evaluatedAt: now))
    }

    func testVT03IdentityRevisionChangesCanonicalScope() throws {
        let a = try context(revision: 1), b = try context(revision: 2)
        XCTAssertNotEqual(a.scope, b.scope)
        XCTAssertNotEqual(a.scope.canonicalScopeID, b.scope.canonicalScopeID)
    }

    func testVT04LegacyScopeCannotEnterVerifiedContext() {
        let legacy = TargetScope(targetID: "legacy", platform: .known("iOS"), bundleID: .known("com.example"),
            appVersion: .known("1"), appBuild: .known("1"), osVersion: .known("27"),
            osBuild: .known("27A1"), distributionChannel: .appStore,
            installationMode: .standaloneOfficialApp, architecture: .arm64)
        XCTAssertTrue(legacy.isComplete)
        XCTAssertFalse(legacy.hasVerifiedIdentityBinding)
    }

    func testVT05GuestAndStandaloneInstancesAreIsolated() throws {
        let hostA = GuestHostIdentity(hostBundleID: "com.livecontainer", hostAppVersion: "3.0",
            hostAppBuild: "300", hostInstanceID: "host-A", guestContainerInstanceID: "guest-A")
        let hostB = GuestHostIdentity(hostBundleID: "com.livecontainer", hostAppVersion: "3.0",
            hostAppBuild: "300", hostInstanceID: "host-B", guestContainerInstanceID: "guest-B")
        let a = try context(route: .liveContainerGuest, host: hostA)
        let b = try context(route: .liveContainerGuest, host: hostB)
        XCTAssertNotEqual(a.scope, b.scope)
        XCTAssertNotEqual(a.scope.canonicalScopeID, b.scope.canonicalScopeID)
        XCTAssertNotEqual(try context().scope.installationMode, a.scope.installationMode)
    }

    func testVT06E0CannotBecomeConfirmedByIdentityMatch() throws {
        let c = try context(), e0 = staticEvidence("static-e0", scope: c.scope)
        let decision = CapabilityStatusDeriver().derive(
            CapabilityAssessmentRequest(featureID: "feature.a", scope: c.scope, evidence: [e0]), evaluatedAt: now)
        XCTAssertEqual(decision.capabilityStatus, .identifiableOnly)
    }

    func testVT07MissingObservationTimeCannotPromote() {
        let time = EvidenceTimeAssessment(observedAt: nil, recordedAt: now, evaluatedAt: now,
            source: .trustedExternal, trustState: .verified)
        XCTAssertFalse(time.isPromotable)
        XCTAssertEqual(time.nonPromotableReason, "EVIDENCE_OBSERVATION_TIME_MISSING")
    }

    func testVT08LocalSystemClockIsAlwaysUnverified() {
        let time = EvidenceTimeAssessment(observedAt: now.addingTimeInterval(-1), recordedAt: now,
            evaluatedAt: now, source: .localSystemClock, trustState: .unverified)
        XCTAssertFalse(time.isPromotable)
        XCTAssertEqual(time.nonPromotableReason, "LOCAL_CLOCK_TIME_UNVERIFIED")
    }

    func testVT09FutureAndConflictingTimesFailClosed() {
        let future = EvidenceTimeAssessment(observedAt: now.addingTimeInterval(1), recordedAt: now,
            evaluatedAt: now, source: .trustedExternal, trustState: .verified)
        let conflict = EvidenceTimeAssessment(observedAt: now.addingTimeInterval(-1), recordedAt: now,
            evaluatedAt: now, source: .trustedExternal, trustState: .conflict)
        XCTAssertFalse(future.isPromotable)
        XCTAssertFalse(conflict.isPromotable)
    }

    func testVT10ExplicitEvaluationTimeMustBeShared() throws {
        let c = try context()
        let mismatch = EvidenceTimeAssessment(observedAt: now.addingTimeInterval(-2), recordedAt: now,
            evaluatedAt: now.addingTimeInterval(1), source: .trustedExternal, trustState: .verified)
        let result = FeatureCapabilityDecisionOrchestrator().derive(catalog: catalog(["feature.a"]),
            bindings: [], evidenceRecords: [], context: c, timeAssessment: mismatch,
            invalidation: .resolve(scopeID: c.scope.canonicalScopeID, knownDimensions: ["app_build"], events: []),
            evaluatedAt: now)
        XCTAssertEqual(result.decisions.first?.reasonCodes, ["EVALUATION_TIME_MISMATCH"])
    }

    func testVT11ObservationAfterRecordTimeIsRejected() {
        let time = EvidenceTimeAssessment(observedAt: now, recordedAt: now.addingTimeInterval(-1),
            evaluatedAt: now, source: .trustedExternal, trustState: .verified)
        XCTAssertFalse(time.isPromotable)
    }

    func testVT12UnknownInvalidationDimensionIsUnknown() throws {
        let c = try context()
        let event = InvalidationEvent(eventID: "event-1", scopeID: c.scope.canonicalScopeID,
            changedDimensions: ["unregistered"], affectedEvidenceIDs: ["e0"], affectedFeatureIDs: ["feature.a"])
        let result = InvalidationResolution.resolve(scopeID: c.scope.canonicalScopeID,
            knownDimensions: ["app_build"], events: [event])
        XCTAssertEqual(result.state, .unknown)
    }

    func testVT13InvalidationScopeMismatchIsUnknown() throws {
        let c = try context()
        let event = InvalidationEvent(eventID: "event-1", scopeID: "other-scope",
            changedDimensions: ["app_build"], affectedEvidenceIDs: ["e0"], affectedFeatureIDs: [])
        XCTAssertEqual(InvalidationResolution.resolve(scopeID: c.scope.canonicalScopeID,
            knownDimensions: ["app_build"], events: [event]).state, .unknown)
    }

    func testVT14DimensionEventMapsToEvidenceAndFeature() throws {
        let c = try context()
        let event = InvalidationEvent(eventID: "event-1", scopeID: c.scope.canonicalScopeID,
            changedDimensions: ["app_build"], affectedEvidenceIDs: ["e0"], affectedFeatureIDs: ["feature.a"])
        let result = InvalidationResolution.resolve(scopeID: c.scope.canonicalScopeID,
            knownDimensions: ["app_build"], events: [event])
        XCTAssertEqual(result.eventIDs(forEvidenceID: "e0"), ["event-1"])
        XCTAssertEqual(result.eventIDs(forFeatureID: "feature.a"), ["event-1"])
    }

    func testVT15EvidenceInvalidationBlocksConsumption() throws {
        let c = try context(), e0 = staticEvidence("e0", scope: c.scope)
        let event = InvalidationEvent(eventID: "event-1", scopeID: c.scope.canonicalScopeID,
            changedDimensions: ["app_build"], affectedEvidenceIDs: ["e0"], affectedFeatureIDs: [])
        let invalidation = InvalidationResolution.resolve(scopeID: c.scope.canonicalScopeID,
            knownDimensions: ["app_build"], events: [event])
        let result = FeatureCapabilityDecisionOrchestrator().derive(catalog: catalog(["feature.a"]),
            bindings: [FeatureEvidenceBinding(featureID: "feature.a", evidenceID: "e0", relation: .supports)],
            evidenceRecords: [e0], context: c, timeAssessment: trustedTime(),
            invalidation: invalidation, evaluatedAt: now)
        XCTAssertEqual(result.decisions.first?.capabilityStatus, .pending)
        XCTAssertEqual(result.decisions.first?.reasonCodes, ["FEATURE_EVIDENCE_INVALIDATED"])
    }

    func testVT16LocalInvalidationDoesNotAffectUnrelatedFeature() throws {
        let c = try context(), a = staticEvidence("e0-a", scope: c.scope), b = staticEvidence("e0-b", scope: c.scope)
        let event = InvalidationEvent(eventID: "event-1", scopeID: c.scope.canonicalScopeID,
            changedDimensions: ["read_logic"], affectedEvidenceIDs: ["e0-a"], affectedFeatureIDs: [])
        let invalidation = InvalidationResolution.resolve(scopeID: c.scope.canonicalScopeID,
            knownDimensions: ["read_logic"], events: [event])
        let result = FeatureCapabilityDecisionOrchestrator().derive(catalog: catalog(["feature.a", "feature.b"]),
            bindings: [
                FeatureEvidenceBinding(featureID: "feature.a", evidenceID: "e0-a", relation: .supports),
                FeatureEvidenceBinding(featureID: "feature.b", evidenceID: "e0-b", relation: .supports)
            ], evidenceRecords: [a,b], context: c, timeAssessment: trustedTime(),
            invalidation: invalidation, evaluatedAt: now)
        let decisions = Dictionary(uniqueKeysWithValues: result.decisions.map { ($0.featureID, $0.capabilityStatus) })
        XCTAssertEqual(decisions["feature.a"], .pending)
        XCTAssertEqual(decisions["feature.b"], .identifiableOnly)
    }

    func testVT17GlobalFeatureInvalidationIsExplicit() throws {
        let c = try context()
        let event = InvalidationEvent(eventID: "event-global", scopeID: c.scope.canonicalScopeID,
            changedDimensions: ["target_identity"], affectedEvidenceIDs: [],
            affectedFeatureIDs: ["feature.a", "feature.b"])
        let result = InvalidationResolution.resolve(scopeID: c.scope.canonicalScopeID,
            knownDimensions: ["target_identity"], events: [event])
        XCTAssertEqual(result.eventIDs(forFeatureID: "feature.a"), ["event-global"])
        XCTAssertEqual(result.eventIDs(forFeatureID: "feature.b"), ["event-global"])
    }

    func testVT18ConflictingDuplicateEventIDFailsClosed() throws {
        let c = try context()
        let a = InvalidationEvent(eventID: "same", scopeID: c.scope.canonicalScopeID,
            changedDimensions: ["app_build"], affectedEvidenceIDs: ["e0"], affectedFeatureIDs: [])
        let b = InvalidationEvent(eventID: "same", scopeID: c.scope.canonicalScopeID,
            changedDimensions: ["os_build"], affectedEvidenceIDs: ["e0"], affectedFeatureIDs: [])
        XCTAssertEqual(InvalidationResolution.resolve(scopeID: c.scope.canonicalScopeID,
            knownDimensions: ["app_build", "os_build"], events: [a,b]).state, .conflict)
    }

    func testVT19UnknownFeatureOrEvidenceBindingIsRejected() throws {
        let c = try context()
        let result = FeatureCapabilityDecisionOrchestrator().derive(catalog: catalog(["feature.a"]),
            bindings: [FeatureEvidenceBinding(featureID: "missing", evidenceID: "missing-evidence", relation: .supports)],
            evidenceRecords: [], context: c, timeAssessment: trustedTime(),
            invalidation: .resolve(scopeID: c.scope.canonicalScopeID, knownDimensions: [], events: []),
            evaluatedAt: now)
        XCTAssertFalse(result.bindingIssues.isEmpty)
        XCTAssertEqual(result.decisions.first?.capabilityStatus, .pending)
    }

    func testVT20FeatureDecisionsConsumeOnlyTheirOwnEvidence() throws {
        let c = try context(), a = staticEvidence("e0-a", scope: c.scope), b = staticEvidence("e0-b", scope: c.scope)
        let result = FeatureCapabilityDecisionOrchestrator().derive(catalog: catalog(["feature.a", "feature.b"]),
            bindings: [FeatureEvidenceBinding(featureID: "feature.a", evidenceID: "e0-a", relation: .supports)],
            evidenceRecords: [a,b], context: c, timeAssessment: trustedTime(),
            invalidation: .resolve(scopeID: c.scope.canonicalScopeID, knownDimensions: [], events: []),
            evaluatedAt: now)
        let decisions = Dictionary(uniqueKeysWithValues: result.decisions.map { ($0.featureID, $0) })
        XCTAssertEqual(decisions["feature.a"]?.evidenceIDs, ["e0-a"])
        XCTAssertEqual(decisions["feature.b"]?.capabilityStatus, .pending)
    }

    func testVT21E4CanConfirmButE5AloneCannot() throws {
        let c = try context()
        let e4 = EvidenceRecord(evidenceID: "target-e4", evidenceType: .targetObservation, grade: .e4,
            result: .pass, scope: c.scope,
            sourceLocator: EvidenceSourceLocator(kind: .targetObservation,
                artifactSHA256: String(repeating: "d", count: 64), methodSummary: "synthetic target observation"),
            observedAt: now.addingTimeInterval(-20), reviewer: "synthetic-test")
        let e5 = EvidenceRecord(evidenceID: "restore-e5", evidenceType: .restoreTest, grade: .e5,
            result: .pass, scope: c.scope,
            sourceLocator: EvidenceSourceLocator(kind: .restoreArtifact,
                artifactSHA256: String(repeating: "c", count: 64), methodSummary: "synthetic restore fixture"),
            observedAt: now.addingTimeInterval(-10), reviewer: "synthetic-test")
        let deriver = CapabilityStatusDeriver()
        XCTAssertEqual(deriver.derive(CapabilityAssessmentRequest(featureID: "feature.a",
            scope: c.scope, evidence: [e4]), evaluatedAt: now).capabilityStatus, .confirmedAvailable)
        XCTAssertEqual(deriver.derive(CapabilityAssessmentRequest(featureID: "feature.a",
            scope: c.scope, evidence: [e5]), evaluatedAt: now).capabilityStatus, .pending)
    }

    func testVT22OldScopeEvidenceCannotBeConsumedByVerifiedScope() throws {
        let c = try context()
        let legacy = TargetScope(targetID: c.scope.targetID, platform: c.scope.platform,
            bundleID: c.scope.bundleID, appVersion: c.scope.appVersion, appBuild: c.scope.appBuild,
            osVersion: c.scope.osVersion, osBuild: c.scope.osBuild,
            distributionChannel: c.scope.distributionChannel, installationMode: c.scope.installationMode,
            architecture: c.scope.architecture)
        let record = staticEvidence("legacy-e0", scope: legacy)
        let decision = CapabilityStatusDeriver().derive(CapabilityAssessmentRequest(featureID: "feature.a",
            scope: c.scope, evidence: [record]), evaluatedAt: now)
        XCTAssertEqual(decision.capabilityStatus, .pending)
    }

    func testVT23LegacyTargetScopeCodableRemainsReadableButUnverified() throws {
        let legacy = TargetScope(targetID: "legacy", platform: .known("iOS"), bundleID: .known("com.example"),
            appVersion: .known("1"), appBuild: .known("1"), osVersion: .known("27"),
            osBuild: .known("27A1"), distributionChannel: .appStore,
            installationMode: .standaloneOfficialApp, architecture: .arm64)
        let decoded = try JSONDecoder().decode(TargetScope.self, from: JSONEncoder().encode(legacy))
        XCTAssertEqual(decoded, legacy)
        XCTAssertFalse(decoded.hasVerifiedIdentityBinding)
    }

    func testVT24CanonicalScopeAndEventOrderingAreDeterministic() throws {
        let c = try context()
        let sameContext = try context()
        let a = InvalidationEvent(eventID: "event-b", scopeID: c.scope.canonicalScopeID,
            changedDimensions: ["os_build"], affectedEvidenceIDs: ["e0"], affectedFeatureIDs: [])
        let b = InvalidationEvent(eventID: "event-a", scopeID: c.scope.canonicalScopeID,
            changedDimensions: ["app_build"], affectedEvidenceIDs: ["e0"], affectedFeatureIDs: [])
        let first = InvalidationResolution.resolve(scopeID: c.scope.canonicalScopeID,
            knownDimensions: ["app_build", "os_build"], events: [a,b])
        let second = InvalidationResolution.resolve(scopeID: c.scope.canonicalScopeID,
            knownDimensions: ["app_build", "os_build"], events: [b,a])
        XCTAssertEqual(c.scope.canonicalScopeID, sameContext.scope.canonicalScopeID)
        XCTAssertEqual(first.events, second.events)
        XCTAssertEqual(first.invalidatedDimensions, ["app_build", "os_build"])
    }
}
