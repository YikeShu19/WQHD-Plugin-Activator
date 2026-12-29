import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class CapabilityStatusDeriverTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let deriver = CapabilityStatusDeriver()

    private func scope(
        version: ScopeValue = .known("1.2"),
        build: ScopeValue = .known("120"),
        osBuild: ScopeValue = .known("24A100"),
        mode: InstallationMode = .standaloneOfficialApp,
        architecture: TargetArchitecture = .arm64
    ) -> TargetScope {
        TargetScope(
            targetID: "target.synthetic",
            platform: .known("iOS"),
            bundleID: .known("org.example.synthetic"),
            appVersion: version,
            appBuild: build,
            osVersion: .known("18.0"),
            osBuild: osBuild,
            distributionChannel: .appStore,
            installationMode: mode,
            architecture: architecture
        )
    }

    private func evidence(
        _ id: String,
        grade: EvidenceGrade,
        type: EvidenceType? = nil,
        result: EvidenceResult = .pass,
        scope: TargetScope? = nil,
        expiresAt: Date? = nil,
        invalidatingEvents: [String] = []
    ) -> EvidenceRecord {
        EvidenceRecord(
            evidenceID: id,
            evidenceType: type ?? (grade == .e4 ? .targetObservation : (grade == .e5 ? .restoreTest : .staticAnalysis)),
            grade: grade,
            result: result,
            scope: scope ?? self.scope(),
            sourceReference: "synthetic://\(id)",
            observedAt: now.addingTimeInterval(-60),
            expiresAt: expiresAt,
            invalidatingEvents: invalidatingEvents,
            reviewer: "synthetic-reviewer"
        )
    }

    private func assess(
        _ evidence: [EvidenceRecord],
        scope: TargetScope? = nil,
        basis: String? = nil,
        conditions: [String] = [],
        constraint: String? = nil
    ) -> CapabilityDecision {
        deriver.derive(
            CapabilityAssessmentRequest(
                featureID: "feature.synthetic",
                scope: scope ?? self.scope(),
                evidence: evidence,
                reconstructionBasis: basis,
                conditions: conditions,
                hardConstraintRecord: constraint
            ),
            evaluatedAt: now
        )
    }

    func testMissingEvidenceIsPending() {
        XCTAssertEqual(assess([]).capabilityStatus, .pending)
    }
    func testE0IsIdentifiableOnly() {
        XCTAssertEqual(assess([evidence("e0", grade: .e0)]).capabilityStatus, .identifiableOnly)
    }
    func testE1IsIdentifiableOnly() {
        XCTAssertEqual(assess([evidence("e1", grade: .e1)]).capabilityStatus, .identifiableOnly)
    }
    func testE2WithReconstructionBasisIsReconstructable() {
        XCTAssertEqual(assess([evidence("e2", grade: .e2)], basis: "documented alternative").capabilityStatus, .reconstructable)
    }
    func testE3CannotConfirmTargetAcceptance() {
        XCTAssertNotEqual(assess([evidence("e3", grade: .e3)]).capabilityStatus, .confirmedAvailable)
    }
    func testConditionsProduceConditionalDecision() {
        XCTAssertEqual(assess([evidence("e2", grade: .e2)], conditions: ["requires supported host"]).capabilityStatus, .conditional)
    }
    func testSameScopeE4PassConfirmsAvailability() {
        XCTAssertEqual(assess([evidence("e4", grade: .e4)]).capabilityStatus, .confirmedAvailable)
    }
    func testE5WithoutE4RemainsPending() {
        XCTAssertEqual(assess([evidence("e5", grade: .e5)]).capabilityStatus, .pending)
    }
    func testE4AndE5ConfirmAndRetainBothEvidenceIDs() {
        let result = assess([evidence("e5", grade: .e5), evidence("e4", grade: .e4)])
        XCTAssertEqual(result.capabilityStatus, .confirmedAvailable)
        XCTAssertEqual(result.evidenceIDs, ["e4", "e5"])
    }
    func testAppVersionMismatchIsPending() {
        XCTAssertEqual(assess([evidence("e2", grade: .e2, scope: scope(version: .known("1.3")))], basis: "basis").capabilityStatus, .pending)
    }
    func testAppBuildMismatchIsPending() {
        XCTAssertEqual(assess([evidence("e2", grade: .e2, scope: scope(build: .known("121")))], basis: "basis").capabilityStatus, .pending)
    }
    func testOSBuildMismatchIsPending() {
        XCTAssertEqual(assess([evidence("e2", grade: .e2, scope: scope(osBuild: .known("24A101")))], basis: "basis").capabilityStatus, .pending)
    }
    func testStandaloneEvidenceCannotApplyToGuest() {
        XCTAssertEqual(assess([evidence("e4", grade: .e4)], scope: scope(mode: .liveContainerGuest)).capabilityStatus, .pending)
    }
    func testExpiredEvidenceIsPending() {
        XCTAssertEqual(assess([evidence("old", grade: .e4, expiresAt: now.addingTimeInterval(-1))]).capabilityStatus, .pending)
    }
    func testConflictingEvidenceIsPending() {
        let a = evidence("a", grade: .e2)
        let b = EvidenceRecord(evidenceID: "b", evidenceType: a.evidenceType, grade: a.grade, result: .fail,
            scope: a.scope, sourceReference: a.sourceReference, observedAt: now, reviewer: "synthetic-reviewer")
        XCTAssertEqual(assess([a, b]).capabilityStatus, .pending)
    }
    func testNoHardConstraintCannotDeclareNotImplementable() {
        XCTAssertNotEqual(assess([evidence("e2", grade: .e2)]).capabilityStatus, .notImplementableInScope)
    }
    func testE2HardConstraintCanDeclareNotImplementableInScope() {
        XCTAssertEqual(assess([evidence("constraint-evidence", grade: .e2)], constraint: "constraint-evidence").capabilityStatus, .notImplementableInScope)
    }
    func testUnmatchedConstraintReferenceCannotDeclareNotImplementable() {
        XCTAssertNotEqual(assess([evidence("e2", grade: .e2)], constraint: "other-evidence").capabilityStatus, .notImplementableInScope)
    }
    func testE4FailAloneDoesNotDeclareNotImplementable() {
        XCTAssertEqual(assess([evidence("e4fail", grade: .e4, result: .fail)]).capabilityStatus, .pending)
    }
    func testIncompleteScopeCannotConfirmAvailability() {
        XCTAssertEqual(assess([evidence("e4", grade: .e4)], scope: scope(version: .unknown)).capabilityStatus, .pending)
    }
    func testDecisionIsDeterministicAndEvidenceIDsSorted() {
        let input = [evidence("z", grade: .e2), evidence("a", grade: .e2)]
        let first = assess(input, basis: "basis")
        let second = assess(Array(input.reversed()), basis: "basis")
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.evidenceIDs, ["a", "z"])
    }
    func testScopeCodableRoundTrip() throws {
        let original = scope()
        XCTAssertEqual(try JSONDecoder().decode(TargetScope.self, from: JSONEncoder().encode(original)), original)
    }
    func testDecisionCodableRoundTrip() throws {
        let original = assess([evidence("e4", grade: .e4)])
        XCTAssertEqual(try JSONDecoder().decode(CapabilityDecision.self, from: JSONEncoder().encode(original)), original)
    }
    func testUnknownInstallationModeBlocksConfirmation() {
        XCTAssertEqual(assess([evidence("e4", grade: .e4)], scope: scope(mode: .unknown)).capabilityStatus, .pending)
    }
    func testUnknownArchitectureBlocksConfirmation() {
        XCTAssertEqual(assess([evidence("e4", grade: .e4)], scope: scope(architecture: .unknown)).capabilityStatus, .pending)
    }
    func testFeatureIDMustBePresent() {
        let request = CapabilityAssessmentRequest(featureID: "", scope: scope(), evidence: [evidence("e4", grade: .e4)])
        XCTAssertEqual(deriver.derive(request, evaluatedAt: now).capabilityStatus, .pending)
    }
    func testInvalidatingEventsAreMetadataUntilAnEventIsObserved() {
        XCTAssertEqual(assess([evidence("e4", grade: .e4, invalidatingEvents: ["app build changed"])]).capabilityStatus, .confirmedAvailable)
    }
}
