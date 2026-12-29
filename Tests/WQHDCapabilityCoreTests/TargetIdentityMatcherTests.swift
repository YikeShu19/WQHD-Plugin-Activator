import XCTest
@testable import WQHDCapabilityCore

final class TargetIdentityMatcherTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var required: Set<IdentityField> {
        [.targetID, .platform, .bundleID, .appMarketingVersion, .appBuild, .osVersion, .osBuild,
         .distributionChannel, .architecture, .executionRoute, .guestHostBundleID, .installationInstanceID]
    }
    private func v(_ raw: String) -> NumericDottedVersion { try! NumericDottedVersion(raw) }
    private func range(_ low: String = "27.0", _ high: String = "28.0",
                       lowInclusive: Bool = true, highInclusive: Bool = false) -> VersionRange {
        VersionRange(lowerBound: VersionBound(v(low), inclusive: lowInclusive),
                     upperBound: VersionBound(v(high), inclusive: highInclusive))
    }
    private func snapshot(app: String? = "27.0.1", build: String? = "24A100",
                          os: String? = "27.0", osBuild: String? = "24A446",
                          channel: DistributionChannel = .appStore, arch: TargetArchitecture = .arm64,
                          route: TargetExecutionRoute = .standaloneOfficialApp,
                          host: GuestHostIdentity? = nil, display: String? = "Synthetic",
                          instance: String? = "install-1", captured: Date? = nil,
                          refs: [IdentityEvidenceReference]? = nil,
                          id: String = "00000000-0000-0000-0000-000000000001",
                          revision: Int = 1, bundle: String? = "com.example.target",
                          platform: String? = "iOS") -> TargetAppIdentitySnapshot {
        TargetAppIdentitySnapshot(snapshotID: id, identityRevision: revision, targetID: "target.example",
            platform: platform, bundleID: bundle, displayName: display,
            appMarketingVersion: app, appBuild: build, osVersion: os, osBuild: osBuild,
            distributionChannel: channel, architecture: arch,
            executionContext: TargetExecutionContext(route: route, guestHost: host),
            capturedAt: captured ?? now.addingTimeInterval(-60),
            identityEvidenceReferences: refs ?? [
                IdentityEvidenceReference(evidenceID: "identity-fixture-001", coveredFields: required, role: .syntheticFixture)
            ], installationInstanceID: instance)
    }
    private func applicability(appRange: VersionRange? = nil, appBuild: AppBuildConstraint = .exact("24A100"),
                               osRange: VersionRange? = nil, osBuild: OSBuildConstraint = .exact("24A446"),
                               channels: Set<DistributionChannel> = [.appStore],
                               arch: TargetArchitectureConstraint = .allowList([.arm64]),
                               routes: Set<TargetExecutionRoute> = [.standaloneOfficialApp],
                               instance: InstallationInstanceConstraint = .notRequired,
                               guestRequired: Bool = false, requiredFields: Set<IdentityField>? = nil,
                               schema: Int = 1) -> TargetAppApplicability {
        TargetAppApplicability(applicabilityID: "applicability.example", schemaVersion: schema,
            targetID: "target.example", platform: "iOS", bundleID: "com.example.target",
            appVersionRange: appRange ?? range(), appBuildConstraint: appBuild,
            osVersionRange: osRange ?? range(), osBuildConstraint: osBuild,
            allowedChannels: channels, architectureConstraint: arch, allowedRoutes: routes,
            installationInstanceConstraint: instance, requiredIdentityFields: requiredFields ?? required,
            requiresGuestHostIdentity: guestRequired)
    }
    private func evidence(_ s: TargetAppIdentitySnapshot, role: IdentityEvidenceRole = .syntheticFixture,
                         id: String = "identity-fixture-001", expires: Date? = nil) -> EvidenceRecord {
        let type: EvidenceType
        let grade: EvidenceGrade
        let locator: EvidenceSourceLocator
        switch role {
        case .directObservation:
            type = .targetObservation; grade = .e4
            locator = EvidenceSourceLocator(kind: .targetObservation, artifactSHA256: String(repeating: "b", count: 64),
                                            methodSummary: "synthetic observation fixture")
        case .syntheticFixture:
            type = .syntheticTest; grade = .e3
            locator = EvidenceSourceLocator(kind: .testArtifact, artifactSHA256: String(repeating: "a", count: 64),
                                            methodSummary: "synthetic identity fixture")
        case .packageDeclared, .sourceDocumented, .userDeclared:
            type = .sourceDoc; grade = .e0
            locator = EvidenceSourceLocator(kind: .sourceDocument, uri: "https://example.invalid/identity-fixture")
        }
        return EvidenceRecord(evidenceID: id, evidenceType: type, grade: grade, result: .pass,
            scope: s.makeTargetScope(), sourceLocator: locator,
            observedAt: s.capturedAt ?? now.addingTimeInterval(-60), expiresAt: expires, reviewer: "synthetic-test")
    }
    private func evaluate(_ s: TargetAppIdentitySnapshot, _ a: TargetAppApplicability? = nil,
                          records: [EvidenceRecord]? = nil) -> TargetIdentityMatchReport {
        let supplied = records ?? s.identityEvidenceReferences.map { evidence(s, role: $0.role, id: $0.evidenceID) }
        return TargetIdentityMatcher().match(snapshot: s, applicability: a ?? applicability(),
                                             evidence: supplied, evaluatedAt: now)
    }

    func testADPID001CompleteExactIdentityMatches() { XCTAssertEqual(evaluate(snapshot()).status, .match) }
    func testADPID002DifferentBundleIDMismatches() { XCTAssertEqual(evaluate(snapshot(bundle: "com.other.app")).status, .mismatch) }
    func testADPID003BundleIDCaseDifferenceMismatches() { XCTAssertEqual(evaluate(snapshot(bundle: "Com.Example.Target")).status, .mismatch) }
    func testADPID004BundleIDPrefixOrSuffixVariantMismatches() {
        XCTAssertEqual(evaluate(snapshot(bundle: "com.example.target.extra")).status, .mismatch)
        XCTAssertEqual(evaluate(snapshot(bundle: "prefix.com.example.target")).status, .mismatch)
    }
    func testADPID005AppVersionBelowLowerBoundMismatches() {
        XCTAssertEqual(evaluate(snapshot(app: "26.9.9")).status, .mismatch)
    }
    func testADPID006InclusiveLowerBoundMatches() { XCTAssertEqual(evaluate(snapshot(app: "27.0")).status, .match) }
    func testADPID007ExclusiveUpperBoundMismatches() { XCTAssertEqual(evaluate(snapshot(app: "28.0")).status, .mismatch) }
    func testADPID008InvalidAppVersionIsUnknown() {
        let r = evaluate(snapshot(app: "27.latest")); XCTAssertEqual(r.status, .unknown)
        XCTAssertTrue(r.reasonCodes.contains(.appVersionInvalid))
    }
    func testADPID009AppBuildIsComparedSeparately() {
        let r = evaluate(snapshot(build: "24A101")); XCTAssertEqual(r.status, .mismatch)
        XCTAssertTrue(r.reasonCodes.contains(.appBuildMismatch))
    }
    func testADPID010UnknownAppBuildDoesNotMatch() {
        let r = evaluate(snapshot(build: nil)); XCTAssertEqual(r.status, .unknown)
        XCTAssertTrue(r.reasonCodes.contains(.appBuildUnknown))
    }
    func testADPID011AppBuildAllowListDoesNotUseVersionAsFallback() {
        XCTAssertEqual(evaluate(snapshot(build: "24A999"),
            applicability(appBuild: .allowList(["24A100", "24A101"]))).status, .mismatch)
    }
    func testADPID012OSBuildOutsideAllowListMismatches() {
        let r = evaluate(snapshot(osBuild: "24A447"), applicability(osBuild: .allowList(["24A446"])))
        XCTAssertEqual(r.status, .mismatch); XCTAssertTrue(r.reasonCodes.contains(.osBuildMismatch))
    }
    func testADPID013UnknownRequiredOSBuildIsUnknown() {
        let r = evaluate(snapshot(osBuild: nil), applicability(osBuild: .allowList(["24A446"])))
        XCTAssertEqual(r.status, .unknown); XCTAssertTrue(r.reasonCodes.contains(.osBuildUnknown))
    }
    func testADPID014ExactOSBuildMatchesAndNotRequiredIsExplicit() {
        XCTAssertEqual(evaluate(snapshot(), applicability(osBuild: .exact("24A446"))).status, .match)
        let r = evaluate(snapshot(osBuild: nil), applicability(osBuild: .explicitlyNotRequired))
        XCTAssertEqual(r.status, .match)
        XCTAssertTrue(r.fieldResults.contains { $0.field == .osBuild && $0.status == .notApplicable })
    }
    func testADPID015DistributionChannelIsIndependent() {
        XCTAssertEqual(evaluate(snapshot(channel: .testFlight)).status, .mismatch)
        XCTAssertEqual(evaluate(snapshot(channel: .sideloaded), applicability(channels: [.sideloaded])).status, .match)
    }
    func testADPID016UnknownDistributionChannelIsUnknown() { XCTAssertEqual(evaluate(snapshot(channel: .unknown)).status, .unknown) }
    func testADPID017StandaloneApplicabilityRejectsGuestRoute() {
        let s = snapshot(route: .liveContainerGuest,
            host: GuestHostIdentity(hostBundleID: "com.example.host", hostAppVersion: "3.0", hostAppBuild: "300"))
        XCTAssertEqual(evaluate(s).status, .mismatch)
    }
    func testADPID018GuestApplicabilityRejectsStandaloneRoute() {
        XCTAssertEqual(evaluate(snapshot(), applicability(routes: [.liveContainerGuest], guestRequired: true)).status, .mismatch)
    }
    func testADPID019RequiredArchitectureUnknownIsUnknown() { XCTAssertEqual(evaluate(snapshot(arch: .unknown)).status, .unknown) }
    func testADPID020DisplayNameDoesNotAffectIdentity() { XCTAssertEqual(evaluate(snapshot(display: "Other label")).status, .match) }
    func testADPID021InstallationInstanceChangeMismatches() {
        let r = evaluate(snapshot(instance: "install-2"), applicability(instance: .exact("install-1")))
        XCTAssertEqual(r.status, .mismatch); XCTAssertTrue(r.reasonCodes.contains(.installationInstanceMismatch))
    }
    func testADPID022MissingIdentityEvidenceIsUnknown() {
        let r = evaluate(snapshot(refs: []), records: [])
        XCTAssertEqual(r.status, .unknown); XCTAssertTrue(r.reasonCodes.contains(.identityEvidenceMissing))
    }
    func testADPID023ConflictingEvidenceScopeFailsClosed() {
        let s = snapshot(), other = snapshot(id: "00000000-0000-0000-0000-000000000002")
        let r = evaluate(s, records: [evidence(other)])
        XCTAssertEqual(r.status, .unknown); XCTAssertTrue(r.reasonCodes.contains(.identityEvidenceConflict))
    }
    func testADPID024AmbiguousVersionRangeIsRejected() {
        let invalid = VersionRange(lowerBound: VersionBound(v("28.0"), inclusive: true),
                                   upperBound: VersionBound(v("27.0"), inclusive: true))
        let r = evaluate(snapshot(), applicability(appRange: invalid))
        XCTAssertEqual(r.status, .unknown); XCTAssertTrue(r.reasonCodes.contains(.applicabilityConstraintInvalid))
        XCTAssertThrowsError(try NumericDottedVersion("latest"))
    }

    func testGuestHostContextIsSeparateFromGuestTargetIdentity() {
        let host = GuestHostIdentity(hostBundleID: "com.example.livecontainer", hostAppVersion: "3.0",
            hostAppBuild: "300", hostInstanceID: "host-1", guestContainerInstanceID: "guest-1")
        let s = snapshot(route: .liveContainerGuest, host: host)
        XCTAssertEqual(s.bundleID, "com.example.target")
        XCTAssertEqual(s.executionContext.guestHost?.hostBundleID, "com.example.livecontainer")
        XCTAssertEqual(evaluate(s, applicability(routes: [.liveContainerGuest], guestRequired: true)).status, .match)
    }
    func testGuestHostMissingWhenRequiredIsUnknown() {
        let r = evaluate(snapshot(route: .liveContainerGuest),
                         applicability(routes: [.liveContainerGuest], guestRequired: true))
        XCTAssertEqual(r.status, .unknown); XCTAssertTrue(r.reasonCodes.contains(.guestHostIdentityMissing))
    }
    func testStandaloneWithGuestHostContextIsConflict() {
        let s = snapshot(host: GuestHostIdentity(hostBundleID: "com.example.host", hostAppVersion: "1.0", hostAppBuild: "100"))
        let r = evaluate(s); XCTAssertEqual(r.status, .unknown); XCTAssertTrue(r.reasonCodes.contains(.guestContextConflict))
    }
    func testDirectObservationBackingIsReportedSeparately() {
        let s = snapshot(refs: [IdentityEvidenceReference(evidenceID: "direct-001", coveredFields: required, role: .directObservation)])
        let r = evaluate(s); XCTAssertEqual(r.status, .match); XCTAssertTrue(r.isDirectObservationBacked)
    }
    func testSyntheticMatchDoesNotClaimDirectObservation() {
        let r = evaluate(snapshot()); XCTAssertEqual(r.status, .match); XCTAssertFalse(r.isDirectObservationBacked)
    }
    func testIdentitySnapshotRevisionFlowsIntoTargetScope() {
        let a = snapshot(id: "00000000-0000-0000-0000-000000000001", revision: 1)
        let b = snapshot(id: "00000000-0000-0000-0000-000000000002", revision: 2)
        XCTAssertNotEqual(a.makeTargetScope(), b.makeTargetScope())
        XCTAssertEqual(a.makeTargetScope().identitySnapshotID, a.snapshotID)
        XCTAssertEqual(a.makeTargetScope().identityRevision, 1)
    }
    func testLegacyTargetScopeInitializerRemainsAvailable() {
        let scope = TargetScope(targetID: "legacy", platform: .known("iOS"), bundleID: .known("com.example.legacy"),
            appVersion: .known("1.0"), appBuild: .known("100"), osVersion: .known("27.0"), osBuild: .known("24A446"),
            distributionChannel: .appStore, installationMode: .standaloneOfficialApp, architecture: .arm64)
        XCTAssertTrue(scope.isComplete); XCTAssertNil(scope.identitySnapshotID); XCTAssertNil(scope.identityRevision)
    }
    func testE0StaticEvidenceCannotBePromotedByIdentityMatch() {
        let target = snapshot()
        let e0 = EvidenceRecord(evidenceID: "static-e0-001", evidenceType: .staticAnalysis, grade: .e0,
            result: .pass, scope: target.makeTargetScope(),
            sourceLocator: EvidenceSourceLocator(kind: .archiveEntry, artifactSHA256: String(repeating: "c", count: 64),
                archivePath: "Payload/Synthetic.dylib", archiveSourceIndex: 0),
            observedAt: target.capturedAt!, reviewer: "synthetic-test")
        let s = snapshot(refs: [IdentityEvidenceReference(evidenceID: e0.evidenceID,
            coveredFields: required, role: .sourceDocumented)])
        let r = evaluate(s, records: [e0])
        XCTAssertEqual(r.status, .match); XCTAssertFalse(r.isDirectObservationBacked)
        let request = CapabilityAssessmentRequest(featureID: "synthetic.feature", scope: s.makeTargetScope(), evidence: [e0])
        XCTAssertEqual(CapabilityStatusDeriver().derive(request, evaluatedAt: now).capabilityStatus, .identifiableOnly)
    }
    func testExpiredIdentityEvidenceIsUnknown() {
        let s = snapshot(), stale = evidence(snapshot(), expires: now.addingTimeInterval(-1))
        let r = evaluate(s, records: [stale]); XCTAssertEqual(r.status, .unknown)
        XCTAssertTrue(r.reasonCodes.contains(.identityEvidenceStale))
    }
    func testFutureCaptureTimeIsUnknown() {
        let r = evaluate(snapshot(captured: now.addingTimeInterval(60)))
        XCTAssertEqual(r.status, .unknown); XCTAssertTrue(r.reasonCodes.contains(.captureTimeInvalid))
    }
    func testDuplicateIdentityEvidenceReferencesAreConflict() {
        let ref = IdentityEvidenceReference(evidenceID: "identity-fixture-001", coveredFields: required, role: .syntheticFixture)
        let r = evaluate(snapshot(refs: [ref, ref]))
        XCTAssertEqual(r.status, .unknown); XCTAssertTrue(r.reasonCodes.contains(.identityEvidenceConflict))
    }
    func testEvidenceCoverageMustIncludeRequiredIdentityFields() {
        let ref = IdentityEvidenceReference(evidenceID: "identity-fixture-001", coveredFields: [.bundleID], role: .syntheticFixture)
        let r = evaluate(snapshot(refs: [ref]))
        XCTAssertEqual(r.status, .unknown); XCTAssertTrue(r.reasonCodes.contains(.identityEvidenceIncomplete))
    }
    func testNumericVersionComparisonIsNotLexicographic() {
        XCTAssertLessThan(v("2.9"), v("2.10")); XCTAssertEqual(v("27.0"), v("27.0.0"))
    }
    func testInvalidApplicabilitySchemaFailsClosed() {
        XCTAssertEqual(evaluate(snapshot(), applicability(schema: 2)).status, .unknown)
    }

    func testVerifiedTargetScopeRequiresDirectObservation() {
        let synthetic = snapshot()
        let syntheticReport = evaluate(synthetic)
        XCTAssertThrowsError(try synthetic.makeVerifiedTargetScope(using: syntheticReport))

        let observed = snapshot(refs: [
            IdentityEvidenceReference(evidenceID: "direct-verified-001", coveredFields: required, role: .directObservation)
        ])
        let report = evaluate(observed)
        XCTAssertNoThrow(try observed.makeVerifiedTargetScope(using: report))
    }

    func testVerifiedTargetScopeRejectsReportForAnotherSnapshot() {
        let observed = snapshot(refs: [
            IdentityEvidenceReference(evidenceID: "direct-verified-002", coveredFields: required, role: .directObservation)
        ])
        let report = evaluate(observed)
        let other = snapshot(id: "00000000-0000-0000-0000-000000000099")
        XCTAssertThrowsError(try other.makeVerifiedTargetScope(using: report))
    }

    func testNumericVersionCodableRejectsEmptyComponents() {
        let data = Data("{\"components\":[]}".utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(NumericDottedVersion.self, from: data))
    }


    func testLegacyEvidenceRecordCodableShapeRemainsReadable() throws {
        let legacyScope = TargetScope(
            targetID: "legacy-target", platform: .known("iOS"), bundleID: .known("com.example.legacy"),
            appVersion: .known("1.0"), appBuild: .known("100"), osVersion: .known("27.0"),
            osBuild: .known("24A446"), distributionChannel: .appStore,
            installationMode: .standaloneOfficialApp, architecture: .arm64
        )
        let original = EvidenceRecord(
            evidenceID: "legacy-evidence-001", evidenceType: .sourceDoc, grade: .e0,
            result: .pass, scope: legacyScope,
            sourceLocator: EvidenceSourceLocator(kind: .sourceDocument, uri: "https://example.invalid/legacy"),
            observedAt: now, reviewer: "synthetic-test"
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(EvidenceRecord.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertNil(decoded.scope.identitySnapshotID)
        XCTAssertNil(decoded.scope.identityRevision)
    }

}
