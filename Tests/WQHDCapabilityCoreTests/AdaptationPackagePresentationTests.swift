import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationPackagePresentationTests: XCTestCase {
    private let evaluatedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private func report(status: AdaptationValidationStatus = .pass,
                        time: AdaptationTrustState = .verified,
                        freshness: AdaptationFreshnessState = .current,
                        identityStatus: AdaptationValidationStatus? = .pass,
                        temporal: AdaptationManifestTemporalState? = .current,
                        issues: [AdaptationValidationIssue] = []) -> AdaptationPackageValidationReport {
        let snapshot = AdaptationTrustSnapshot(snapshotID: "snapshot", signatureState: .verified,
            publisherState: .verified, digestState: .verified, revocationState: .verified,
            timeState: time, revisionState: .verified, evaluatedAt: evaluatedAt)
        let trust = AdaptationPackageTrustEvaluator().evaluate(snapshot)
        let identity: AdaptationIdentityMatchResult? = identityStatus.map { value in
            let matchStatus: TargetIdentityMatchStatus = value == .pass ? .match :
                (value == .blocked ? .mismatch : .unknown)
            let match = TargetIdentityMatchReport(status: matchStatus, targetID: "target",
                snapshotID: "snapshot", applicabilityID: "applicability", fieldResults: [],
                reasonCodes: [], evidenceIDs: [], evaluatedAt: evaluatedAt,
                isDirectObservationBacked: value == .pass)
            return AdaptationIdentityMatchResult(status: value, report: match)
        }
        let freshnessResult = AdaptationFreshnessResult(state: freshness,
            invalidatedDimensions: [], retainedHistoryReadOnly: true)
        let temporalResult = temporal.map { AdaptationManifestTemporalResult(state: $0,
            issuedAt: evaluatedAt.addingTimeInterval(-60), expiresAt: evaluatedAt.addingTimeInterval(60),
            evaluatedAt: evaluatedAt) }
        return AdaptationPackageValidationReport(status: status, issues: issues, trust: trust,
            freshness: freshnessResult, manifestTemporal: temporalResult, identity: identity)
    }

    func testReadyOnlyAllowsFeatureAssessmentNeverSwitchEnablement() {
        let value = AdaptationPackagePresentationMapper.map(report())
        XCTAssertEqual(value.status, .readyForAssessment)
        XCTAssertTrue(value.canBeginFeatureAssessment)
        XCTAssertFalse(value.featureSwitchEnabled)
    }

    func testDeterministicPriorityStructureFailureWins() {
        let value = AdaptationPackagePresentationMapper.map(report(status: .fail, time: .expired,
            freshness: .stale, issues: [.init(code: "WQADP-SCH-001", status: .fail, path: "$")]))
        XCTAssertEqual(value.status, .structureInvalid)
    }

    func testClockRollbackWinsOverExpiredAndFreshness() {
        XCTAssertEqual(AdaptationPackagePresentationMapper.map(report(time: .clockRollbackDetected,
            freshness: .stale, temporal: .expired)).status, .clockUntrusted)
    }

    func testExpiredAndNotYetValidAreDistinct() {
        XCTAssertEqual(AdaptationPackagePresentationMapper.map(report(time: .expired,
            temporal: .expired)).status, .expired)
        XCTAssertEqual(AdaptationPackagePresentationMapper.map(report(time: .unknown,
            temporal: .notYetValid)).status, .notYetValid)
    }

    func testIdentityMismatchWinsOverStaleness() {
        XCTAssertEqual(AdaptationPackagePresentationMapper.map(report(freshness: .stale,
            identityStatus: .blocked, issues: [.init(code: "WQADP-ID-010", status: .fail,
            path: "$.target")])).status, .structureInvalid)
        XCTAssertEqual(AdaptationPackagePresentationMapper.map(report(freshness: .stale,
            identityStatus: .blocked)).status, .identityMismatch)
    }

    func testStaleAndConflictAreReadOnly() {
        for state in [AdaptationFreshnessState.stale, .conflict] {
            let value = AdaptationPackagePresentationMapper.map(report(freshness: state))
            XCTAssertEqual(value.status, .staleOrConflict)
            XCTAssertTrue(value.isHistoricalReadOnly)
            XCTAssertFalse(value.canBeginFeatureAssessment)
        }
    }

    func testUnknownTrustAndPendingAreNotReady() {
        XCTAssertEqual(AdaptationPackagePresentationMapper.map(report(time: .unknown,
            temporal: .unknown)).status, .trustUnknown)
        XCTAssertEqual(AdaptationPackagePresentationMapper.map(report(identityStatus: nil,
            temporal: .current)).status, .trustUnknown)
        XCTAssertEqual(AdaptationPackagePresentationMapper.map(report(status: .unknown,
            temporal: .current)).status, .assessmentPending)
    }

    func testIssueCodesAreStableSortedAndUnique() {
        let value = AdaptationPackagePresentationMapper.map(report(issues: [
            .init(code: "WQADP-Z", status: .unknown, path: "z"),
            .init(code: "WQADP-A", status: .unknown, path: "a"),
            .init(code: "WQADP-Z", status: .unknown, path: "again")
        ]))
        XCTAssertEqual(value.issueCodeReferences, ["WQADP-A", "WQADP-Z"])
        XCTAssertEqual(value.titleLocalizationKey, "adaptation.package.ready_for_assessment.title")
    }

    func testHistoricalFlagDoesNotChangeCurrentReadinessDecision() {
        let value = AdaptationPackagePresentationMapper.map(report(), isHistorical: true)
        XCTAssertEqual(value.status, .readyForAssessment)
        XCTAssertTrue(value.isHistoricalReadOnly)
        XCTAssertFalse(value.canBeginFeatureAssessment)
        XCTAssertFalse(value.featureSwitchEnabled)
    }

    func testMissingTemporalEvidenceNeverProducesReadyState() {
        let value = AdaptationPackagePresentationMapper.map(report(temporal: nil))
        XCTAssertEqual(value.status, .trustUnknown)
        XCTAssertFalse(value.canBeginFeatureAssessment)
    }

    func testCapabilityPresentationNeverEnablesSwitch() {
        let scope = TargetScope(targetID: "target", platform: .known("iOS"),
            bundleID: .known("org.example.app"), appVersion: .known("1.0"),
            appBuild: .known("1"), osVersion: .known("27.0"), osBuild: .known("24A1"),
            distributionChannel: .appStore, installationMode: .standaloneOfficialApp,
            architecture: .arm64)
        let decision = CapabilityDecision(featureID: "feature", capabilityStatus: .confirmedAvailable,
            reasonCodes: ["E4_CONFIRMED"], evidenceIDs: ["e4"], evaluatedScope: scope,
            evaluationTimestamp: evaluatedAt)
        let value = AdaptationPackagePresentationMapper.map(decision)
        XCTAssertTrue(value.mayEnterAuthorizationFlow)
        XCTAssertFalse(value.featureSwitchEnabled)

        let incomplete = TargetScope(targetID: "target", platform: .unknown,
            bundleID: .unknown, appVersion: .unknown, appBuild: .unknown,
            osVersion: .unknown, osBuild: .unknown, distributionChannel: .unknown,
            installationMode: .unknown, architecture: .unknown)
        let incompleteDecision = CapabilityDecision(featureID: "feature",
            capabilityStatus: .confirmedAvailable, reasonCodes: ["E4_CONFIRMED"],
            evidenceIDs: ["e4"], evaluatedScope: incomplete, evaluationTimestamp: evaluatedAt)
        XCTAssertFalse(AdaptationPackagePresentationMapper.map(incompleteDecision).mayEnterAuthorizationFlow)
    }

    func testLegacyReportCodableWithoutTemporalFieldDecodes() throws {
        let original = report(temporal: nil)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AdaptationPackageValidationReport.self, from: data)
        XCTAssertNil(decoded.manifestTemporal)
        XCTAssertEqual(decoded.status, .pass)
    }
}
