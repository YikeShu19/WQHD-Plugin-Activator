import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class CapabilityStatusDeriverTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let deriver = CapabilityStatusDeriver()

    private func scope(version: ScopeValue = .known("1.2"), targetID: String = "target.synthetic",
                       appBuild: ScopeValue = .known("120"),
                       installationMode: TargetExecutionRoute = .standaloneOfficialApp) -> TargetScope {
        TargetScope(targetID: targetID, platform: .known("iOS"), bundleID: .known("org.example.synthetic"),
                    appVersion: version, appBuild: appBuild, osVersion: .known("18.0"),
                    osBuild: .known("24A100"), distributionChannel: .appStore,
                    installationMode: installationMode, architecture: .arm64)
    }

    private func pair(_ grade: EvidenceGrade) -> EvidenceType {
        switch grade {
        case .e0: return .sourceDoc
        case .e1: return .sourceCode
        case .e2: return .staticAnalysis
        case .e3: return .syntheticTest
        case .e4: return .targetObservation
        case .e5: return .restoreTest
        }
    }

    private func evidence(_ id: String, grade: EvidenceGrade, result: EvidenceResult = .pass,
                          scope: TargetScope? = nil, source: String? = nil,
                          observedAt: Date? = nil, expiresAt: Date? = nil,
                          invalidatingEvents: [String] = [], type: EvidenceType? = nil) -> EvidenceRecord {
        let sourceKind: EvidenceSourceKind
        switch grade {
        case .e0: sourceKind = .sourceDocument
        case .e1: sourceKind = .sourceCode
        case .e2: sourceKind = .sourceCode
        case .e3: sourceKind = .syntheticArtifact
        case .e4: sourceKind = .targetObservation
        case .e5: sourceKind = .restoreArtifact
        }
        let isArtifact = sourceKind == .syntheticArtifact || sourceKind == .targetObservation || sourceKind == .restoreArtifact
        let locator = EvidenceSourceLocator(
            kind: sourceKind,
            uri: source ?? "synthetic://\(id)",
            sourceCommit: sourceKind == .sourceCode ? String(repeating: "a", count: 40) : nil,
            filePath: sourceKind == .sourceCode ? "Sources/\(id).swift" : nil,
            blobSHA: sourceKind == .sourceCode ? String(repeating: "b", count: 40) : nil,
            artifactSHA256: isArtifact ? String(repeating: "c", count: 64) : nil,
            methodSummary: isArtifact ? "Synthetic fixture generated for unit testing" : nil
        )
        return EvidenceRecord(evidenceID: id, evidenceType: type ?? pair(grade), grade: grade, result: result,
                       scope: scope ?? self.scope(), sourceLocator: locator,
                       observedAt: observedAt ?? now.addingTimeInterval(-60), expiresAt: expiresAt,
                       invalidatingEvents: invalidatingEvents, reviewer: "synthetic-reviewer")
    }

    private func assess(_ records: [EvidenceRecord], scope: TargetScope? = nil, basis: String? = nil,
                        conditions: [String] = [], hardConstraint: HardConstraintRecord? = nil,
                        observedEvents: Set<String> = [], legacyConstraint: String? = nil) -> CapabilityDecision {
        deriver.derive(CapabilityAssessmentRequest(featureID: "feature.synthetic", scope: scope ?? self.scope(),
                      evidence: records, reconstructionBasis: basis, conditions: conditions,
                      hardConstraint: hardConstraint, observedInvalidatingEvents: observedEvents,
                      hardConstraintRecord: legacyConstraint), evaluatedAt: now)
    }

    func testMissingEvidenceIsPending() { XCTAssertEqual(assess([]).capabilityStatus, .pending) }
    func testE0IsIdentifiableOnly() { XCTAssertEqual(assess([evidence("e0", grade: .e0)]).capabilityStatus, .identifiableOnly) }
    func testE1IsIdentifiableOnly() { XCTAssertEqual(assess([evidence("e1", grade: .e1)]).capabilityStatus, .identifiableOnly) }
    func testE2WithBasisIsReconstructable() { XCTAssertEqual(assess([evidence("e2", grade: .e2)], basis: "synthetic basis").capabilityStatus, .reconstructable) }
    func testE3CannotConfirmTargetAcceptance() { XCTAssertNotEqual(assess([evidence("e3", grade: .e3)]).capabilityStatus, .confirmedAvailable) }
    func testConditionsProduceConditionalDecision() { XCTAssertEqual(assess([evidence("e2", grade: .e2)], conditions: ["synthetic condition"]).capabilityStatus, .conditional) }
    func testE4PassConfirmsAvailability() { XCTAssertEqual(assess([evidence("e4", grade: .e4)]).capabilityStatus, .confirmedAvailable) }
    func testE4EvidenceFromDifferentBuildIsNotReused() {
        let otherBuild = evidence("e4-other-build", grade: .e4, scope: scope(appBuild: .known("119")))
        XCTAssertEqual(assess([otherBuild]).capabilityStatus, .pending)
    }
    func testE4EvidenceFromGuestIsNotReusedByStandaloneTarget() {
        let guest = evidence("e4-guest", grade: .e4, scope: scope(installationMode: .liveContainerGuest))
        XCTAssertEqual(assess([guest]).capabilityStatus, .pending)
    }
    func testE4EvidenceIsLimitedToExactVersionScope() {
        let otherVersion = evidence("e4-other-version", grade: .e4, scope: scope(version: .known("1.3")))
        XCTAssertEqual(assess([otherVersion]).capabilityStatus, .pending)
    }
    func testE5WithoutE4RemainsPending() { XCTAssertEqual(assess([evidence("e5", grade: .e5)]).capabilityStatus, .pending) }
    func testE4AndE5RetainBothIDs() {
        let result = assess([evidence("e5", grade: .e5), evidence("e4", grade: .e4)])
        XCTAssertEqual(result.capabilityStatus, .confirmedAvailable); XCTAssertEqual(result.evidenceIDs, ["e4", "e5"])
    }
    func testScopeMismatchIsPending() { XCTAssertEqual(assess([evidence("e2", grade: .e2, scope: scope(version: .known("1.3")))], basis: "basis").capabilityStatus, .pending) }
    func testWhitespaceScopeIsIncomplete() { XCTAssertFalse(scope(version: .known("   ")).isComplete); XCTAssertFalse(scope(targetID: "  ").isComplete) }
    func testExpiredEvidenceIsPending() { XCTAssertEqual(assess([evidence("old", grade: .e4, expiresAt: now.addingTimeInterval(-1))]).capabilityStatus, .pending) }
    func testFutureObservationIsPending() { XCTAssertEqual(assess([evidence("future", grade: .e4, observedAt: now.addingTimeInterval(1))]).capabilityStatus, .pending) }
    func testExpiryMustFollowObservation() {
        XCTAssertEqual(assess([evidence("bad-time", grade: .e4, observedAt: now.addingTimeInterval(-30), expiresAt: now.addingTimeInterval(-40))]).capabilityStatus, .pending)
    }
    func testCrossSourcePassFailConflictIsPending() {
        let a = evidence("a", grade: .e2, source: "synthetic://source-a")
        let b = evidence("b", grade: .e2, result: .fail, source: "synthetic://source-b")
        XCTAssertEqual(assess([a, b]).reasonCodes, ["EVIDENCE_CONFLICT_CROSS_SOURCE"])
    }
    func testDuplicateEvidenceIDsAreRejected() {
        let a = evidence("same", grade: .e2)
        let b = evidence("same", grade: .e2, source: "synthetic://other")
        XCTAssertEqual(assess([a, b]).reasonCodes, ["DUPLICATE_EVIDENCE_ID"])
    }
    func testGradeTypeMismatchIsRejected() {
        XCTAssertEqual(assess([evidence("wrong", grade: .e2, type: .targetObservation)]).reasonCodes, ["EVIDENCE_GRADE_TYPE_MISMATCH"])
    }
    func testE4FailDoesNotDeclareImpossible() { XCTAssertEqual(assess([evidence("e4fail", grade: .e4, result: .fail)]).capabilityStatus, .pending) }
    func testHardConstraintRequiresTypedRecord() {
        let record = evidence("constraint-evidence", grade: .e2)
        let constraint = HardConstraintRecord(constraintID: "hc-1", evidenceID: record.evidenceID,
                    kind: .platformRestriction, rationale: "Synthetic platform restriction", scope: record.scope)
        XCTAssertEqual(assess([record], hardConstraint: constraint).capabilityStatus, .notImplementableInScope)
    }
    func testOrdinaryEvidenceCannotBePromotedByLegacyID() {
        XCTAssertEqual(assess([evidence("e2", grade: .e2)], legacyConstraint: "e2").capabilityStatus, .pending)
    }
    func testHardConstraintScopeMismatchIsRejected() {
        let record = evidence("constraint", grade: .e2)
        let constraint = HardConstraintRecord(constraintID: "hc", evidenceID: "constraint", kind: .signingRestriction,
                    rationale: "Synthetic constraint", scope: scope(version: .known("2.0")))
        XCTAssertEqual(assess([record], hardConstraint: constraint).capabilityStatus, .pending)
    }
    func testObservedInvalidatingEventInvalidatesEvidence() {
        let record = evidence("e4", grade: .e4, invalidatingEvents: ["app-build-changed"])
        XCTAssertEqual(assess([record], observedEvents: ["app-build-changed"]).capabilityStatus, .pending)
    }
    func testUnobservedInvalidatingEventRemainsMetadata() {
        let record = evidence("e4", grade: .e4, invalidatingEvents: ["app-build-changed"])
        XCTAssertEqual(assess([record]).capabilityStatus, .confirmedAvailable)
    }
    func testMalformedSourceLocatorIsRejected() {
        let bad = EvidenceSourceLocator(kind: .sourceCode, sourceCommit: "not-a-commit", filePath: " ")
        let record = EvidenceRecord(evidenceID: "bad-source", evidenceType: .sourceCode, grade: .e1, result: .pass,
                    scope: scope(), sourceLocator: bad, observedAt: now.addingTimeInterval(-1), reviewer: "reviewer")
        XCTAssertEqual(assess([record]).capabilityStatus, .pending)
    }
    func testSourceLocatorEnforcesAggregateBudget() {
        let long = String(repeating: "x", count: 5000)
        let locator = EvidenceSourceLocator(kind: .syntheticArtifact, uri: "synthetic://ok", methodSummary: long)
        XCTAssertFalse(locator.isValid)
    }
    func testSourceLocatorRequiresKindSpecificFields() {
        XCTAssertFalse(EvidenceSourceLocator(kind: .sourceCode, uri: "https://example.test/file.swift").isValid)
        XCTAssertFalse(EvidenceSourceLocator(kind: .sourceCode, sourceCommit: String(repeating: "a", count: 40), filePath: "Sources/A.swift").isValid)
        XCTAssertFalse(EvidenceSourceLocator(kind: .archiveEntry, archivePath: "plugin.deb").isValid)
        XCTAssertFalse(EvidenceSourceLocator(kind: .machoSlice, filePath: "Payload/App").isValid)
        XCTAssertFalse(EvidenceSourceLocator(kind: .syntheticArtifact, uri: "synthetic://fixture").isValid)
        XCTAssertFalse(EvidenceSourceLocator(kind: .testArtifact, artifactSHA256: String(repeating: "a", count: 64)).isValid)
        XCTAssertFalse(EvidenceSourceLocator(kind: .targetObservation, artifactSHA256: String(repeating: "a", count: 64)).isValid)
        XCTAssertFalse(EvidenceSourceLocator(kind: .restoreArtifact, methodSummary: "restore run").isValid)
    }

    func testSourceLocatorAcceptsCompleteKindSpecificFields() {
        XCTAssertTrue(EvidenceSourceLocator(kind: .sourceDocument, uri: "https://example.test/spec").isValid)
        XCTAssertTrue(EvidenceSourceLocator(kind: .sourceCode, sourceCommit: String(repeating: "a", count: 40),
                                            filePath: "Sources/A.swift", blobSHA: String(repeating: "b", count: 40)).isValid)
        XCTAssertTrue(EvidenceSourceLocator(kind: .archiveEntry, artifactSHA256: String(repeating: "d", count: 64),
                                            archivePath: "plugin.deb", archiveSourceIndex: 0).isValid)
        XCTAssertTrue(EvidenceSourceLocator(kind: .machoSlice, filePath: "Payload/App",
                                            artifactSHA256: String(repeating: "e", count: 64), sliceIndex: 0).isValid)
        for kind in [EvidenceSourceKind.syntheticArtifact, .testArtifact, .targetObservation, .restoreArtifact] {
            XCTAssertTrue(EvidenceSourceLocator(kind: kind, artifactSHA256: String(repeating: "c", count: 64),
                                                 methodSummary: "Synthetic evidence method").isValid)
        }
    }

    func testObservedInvalidatingEventsMustBeValidIdentifiers() {
        let record = evidence("e4", grade: .e4)
        XCTAssertEqual(assess([record], observedEvents: [" "]).reasonCodes,
                       ["ASSESSMENT_RESOURCE_BUDGET_EXCEEDED"])
    }

    func testHardConstraintRequiresE2SourceEvidence() {
        let record = evidence("constraint-e1", grade: .e1)
        let constraint = HardConstraintRecord(constraintID: "hc-e1", evidenceID: record.evidenceID,
                    kind: .signingRestriction, rationale: "Synthetic signing restriction", scope: record.scope)
        XCTAssertEqual(assess([record], hardConstraint: constraint).capabilityStatus, .pending)
    }

    func testInvalidatingEventIdentifiersMustBeCanonicalAndUnique() {
        let padded = evidence("padded-event", grade: .e4, invalidatingEvents: [" app-build-changed "])
        let duplicate = evidence("duplicate-event", grade: .e4,
                                 invalidatingEvents: ["app-build-changed", "app-build-changed"])
        XCTAssertEqual(assess([padded]).capabilityStatus, .pending)
        XCTAssertEqual(assess([duplicate]).capabilityStatus, .pending)
    }

    func testHardConstraintIdentifiersAreBounded() {
        let record = evidence("constraint", grade: .e2)
        let constraint = HardConstraintRecord(
            constraintID: String(repeating: "x", count: 129), evidenceID: record.evidenceID,
            kind: .platformRestriction, rationale: "Synthetic restriction", scope: record.scope
        )
        XCTAssertEqual(assess([record], hardConstraint: constraint).capabilityStatus, .pending)
    }

    func testArchiveAndMachOSliceLocatorsRequireArtifactDigest() {
        XCTAssertFalse(EvidenceSourceLocator(kind: .archiveEntry, archivePath: "plugin.deb",
                                              archiveSourceIndex: 0).isValid)
        XCTAssertFalse(EvidenceSourceLocator(kind: .machoSlice, filePath: "Payload/App",
                                              sliceIndex: 0).isValid)
    }

    func testEvidenceAndConstraintIdentifiersRejectSurroundingWhitespace() {
        let paddedEvidence = evidence(" padded ", grade: .e2)
        XCTAssertEqual(assess([paddedEvidence], basis: "basis").capabilityStatus, .pending)
        let record = evidence("constraint", grade: .e2)
        let constraint = HardConstraintRecord(
            constraintID: " hc ", evidenceID: record.evidenceID, kind: .platformRestriction,
            rationale: "Synthetic restriction", scope: record.scope
        )
        XCTAssertEqual(assess([record], hardConstraint: constraint).capabilityStatus, .pending)
    }

    func testAssessmentEvidenceCountBudgetIsEnforced() {
        let records = (0..<129).map { evidence("e\($0)", grade: .e2) }
        XCTAssertEqual(assess(records).reasonCodes, ["ASSESSMENT_RESOURCE_BUDGET_EXCEEDED"])
    }
    func testSourceKindMustMatchEvidenceType() {
        let record = EvidenceRecord(evidenceID: "wrong-kind", evidenceType: .targetObservation, grade: .e4,
                    result: .pass, scope: scope(),
                    sourceLocator: EvidenceSourceLocator(kind: .syntheticArtifact, uri: "synthetic://wrong-kind"),
                    observedAt: now.addingTimeInterval(-1), reviewer: "reviewer")
        XCTAssertEqual(assess([record]).reasonCodes, ["EVIDENCE_SOURCE_KIND_MISMATCH"])
    }
    func testDecisionIsDeterministicAndIDsSorted() {
        let a = [evidence("z", grade: .e2), evidence("a", grade: .e2)]
        let first = assess(a, basis: "basis"), second = assess(Array(a.reversed()), basis: "basis")
        XCTAssertEqual(first, second); XCTAssertEqual(first.evidenceIDs, ["a", "z"])
    }
    func testScopeCodableRoundTrip() throws {
        let value = scope()
        XCTAssertEqual(try JSONDecoder().decode(TargetScope.self, from: JSONEncoder().encode(value)), value)
    }
    func testDecisionCodableRoundTrip() throws {
        let value = assess([evidence("e4", grade: .e4)])
        XCTAssertEqual(try JSONDecoder().decode(CapabilityDecision.self, from: JSONEncoder().encode(value)), value)
    }
    func testFeatureIDMustBePresent() {
        let request = CapabilityAssessmentRequest(featureID: " ", scope: scope(), evidence: [evidence("e4", grade: .e4)])
        XCTAssertEqual(deriver.derive(request, evaluatedAt: now).capabilityStatus, .pending)
    }
}
