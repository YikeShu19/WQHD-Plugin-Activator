import XCTest
@testable import WQHDCapabilityCore

final class AdaptationIdentityAndEvidenceTests: XCTestCase {
    private func scope() -> TargetScope {
        TargetScope(targetID: "synthetic.target", platform: .known("iOS"), bundleID: .known("com.example.synthetic"),
            appVersion: .known("1.2.0"), appBuild: .known("120"), osVersion: .known("26.1"),
            osBuild: .known("SYNTHETIC"), distributionChannel: .appStore,
            installationMode: .standaloneOfficialApp, architecture: .arm64)
    }
    func testEvidenceLedgerRejectsScopeMismatch() {
        let expected = scope()
        let other = TargetScope(targetID: "other", platform: .known("iOS"), bundleID: .known("com.example.synthetic"),
            appVersion: .known("1.2.0"), appBuild: .known("120"), osVersion: .known("26.1"),
            osBuild: .known("SYNTHETIC"), distributionChannel: .appStore,
            installationMode: .standaloneOfficialApp, architecture: .arm64)
        let record = EvidenceRecord(evidenceID: "e1", evidenceType: .syntheticTest, grade: .e3,
            result: .pass, scope: other, sourceLocator: EvidenceSourceLocator(kind: .syntheticArtifact, artifactSHA256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", methodSummary: "synthetic fixture"),
            observedAt: Date(timeIntervalSince1970: 1), reviewer: "fixture")
        let result = AdaptationEvidenceLedgerValidator().validate([record], expectedScope: expected,
            evaluatedAt: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(result.status, .blocked)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-EVD-004" })
    }
    func testEvidenceLedgerKeepsSyntheticEvidenceAtItsDeclaredGrade() {
        let s = scope()
        let record = EvidenceRecord(evidenceID: "e1", evidenceType: .syntheticTest, grade: .e3,
            result: .pass, scope: s, sourceLocator: EvidenceSourceLocator(kind: .syntheticArtifact, artifactSHA256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", methodSummary: "synthetic fixture"),
            observedAt: Date(timeIntervalSince1970: 1), reviewer: "fixture")
        let result = AdaptationEvidenceLedgerValidator().validate([record], expectedScope: s,
            evaluatedAt: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(result.status, .pass)
        XCTAssertEqual(result.evidenceIDs, ["e1"])
        XCTAssertEqual(record.grade, .e3)
    }
    func testDuplicateEvidenceIDsAreRejected() {
        let s = scope()
        let a = EvidenceRecord(evidenceID: "e1", evidenceType: .syntheticTest, grade: .e3,
            result: .pass, scope: s, sourceLocator: EvidenceSourceLocator(kind: .syntheticArtifact, artifactSHA256: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", methodSummary: "synthetic fixture a"),
            observedAt: Date(timeIntervalSince1970: 1), reviewer: "fixture")
        let b = EvidenceRecord(evidenceID: "e1", evidenceType: .syntheticTest, grade: .e3,
            result: .pass, scope: s, sourceLocator: EvidenceSourceLocator(kind: .syntheticArtifact, artifactSHA256: "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc", methodSummary: "synthetic fixture b"),
            observedAt: Date(timeIntervalSince1970: 1), reviewer: "fixture")
        XCTAssertEqual(AdaptationEvidenceLedgerValidator().validate([a,b], expectedScope: s,
            evaluatedAt: Date(timeIntervalSince1970: 10)).status, .fail)
    }
    func testInvalidGradeTypePairingIsNeverAccepted() {
        let s = scope()
        let record = EvidenceRecord(evidenceID: "e-invalid", evidenceType: .sourceDoc, grade: .e4,
            result: .pass, scope: s, sourceLocator: EvidenceSourceLocator(kind: .sourceDocument,
                uri: "synthetic://source"), observedAt: Date(timeIntervalSince1970: 1), reviewer: "fixture")
        let result = AdaptationEvidenceLedgerValidator().validate([record], expectedScope: s,
            evaluatedAt: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(result.status, .fail)
        XCTAssertTrue(result.evidenceIDs.isEmpty)
    }
    func testInvalidatingEventMakesEvidenceUnknown() {
        let s = scope()
        let record = EvidenceRecord(evidenceID: "e1", evidenceType: .syntheticTest, grade: .e3,
            result: .pass, scope: s, sourceLocator: EvidenceSourceLocator(kind: .syntheticArtifact, artifactSHA256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", methodSummary: "synthetic fixture"),
            observedAt: Date(timeIntervalSince1970: 1), invalidatingEvents: ["os-build-change"], reviewer: "fixture")
        let result = AdaptationEvidenceLedgerValidator().validate([record], expectedScope: s,
            evaluatedAt: Date(timeIntervalSince1970: 10), observedInvalidatingEvents: ["os-build-change"])
        XCTAssertEqual(result.status, .unknown)
    }
}
