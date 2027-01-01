import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationManifestTemporalValidatorTests: XCTestCase {
    private func envelope(issued: String = "2026-01-01T00:00:00Z",
                          expires: String = "2027-01-01T00:00:00Z") -> AdaptationPackageEnvelope {
        AdaptationPackageEnvelope(rawBytes: Data(), rawSHA256: nil,
            root: .object(["manifest": .object([
                "issued_at": .string(issued),
                "expires_at": .string(expires)
            ])]))
    }

    private func verifiedTime(_ date: Date? = nil) -> AdaptationTrustSnapshot {
        AdaptationTrustSnapshot(snapshotID: "synthetic-time", signatureState: .verified,
            publisherState: .verified, digestState: .verified, revocationState: .verified,
            timeState: .verified, revisionState: .verified, evaluatedAt: date)
    }

    func testStrictTimestampAcceptsUTCFractionAndExplicitOffset() throws {
        let utc = try XCTUnwrap(AdaptationISO8601Timestamp.parse("2026-01-01T00:00:00Z"))
        let fractional = try XCTUnwrap(AdaptationISO8601Timestamp.parse("2026-01-01T00:00:00.125Z"))
        let offset = try XCTUnwrap(AdaptationISO8601Timestamp.parse("2026-01-01T01:00:00+01:00"))
        XCTAssertEqual(offset, utc)
        XCTAssertEqual(fractional.timeIntervalSince(utc), 0.125, accuracy: 0.000001)
    }

    func testStrictTimestampRejectsInvalidCalendarAndAmbiguousZoneValues() {
        for value in [
            "2026-02-29T00:00:00Z", "2026-13-01T00:00:00Z",
            "2026-01-01T24:00:00Z", "2026-01-01T00:00:60Z",
            "2026-01-01T00:00:00", "2026-01-01T00:00:00-00:00",
            "2026-01-01T00:00:00z", " 2026-01-01T00:00:00Z"
        ] {
            XCTAssertNil(AdaptationISO8601Timestamp.parse(value), value)
        }
        XCTAssertNotNil(AdaptationISO8601Timestamp.parse("2024-02-29T23:59:59Z"))
    }

    func testValidityUsesHalfOpenIssuedAndExpiryWindow() throws {
        let issued = try XCTUnwrap(AdaptationISO8601Timestamp.parse("2026-01-01T00:00:00Z"))
        let expires = try XCTUnwrap(AdaptationISO8601Timestamp.parse("2027-01-01T00:00:00Z"))
        let validator = AdaptationManifestTemporalValidator()
        XCTAssertEqual(validator.evaluate(envelope(), evaluatedAt: issued).state, .current)
        XCTAssertEqual(validator.evaluate(envelope(), evaluatedAt: expires.addingTimeInterval(-0.001)).state, .current)
        XCTAssertEqual(validator.evaluate(envelope(), evaluatedAt: expires).state, .expired)
        XCTAssertEqual(validator.evaluate(envelope(), evaluatedAt: expires.addingTimeInterval(1)).state, .expired)
        XCTAssertEqual(validator.evaluate(envelope(), evaluatedAt: issued.addingTimeInterval(-0.001)).state, .notYetValid)
        XCTAssertEqual(validator.evaluate(envelope(), evaluatedAt: nil).state, .unknown)
    }

    func testExpiredManifestOverridesExternallyVerifiedTimeState() throws {
        let expiry = try XCTUnwrap(AdaptationISO8601Timestamp.parse("2027-01-01T00:00:00Z"))
        let context = AdaptationPackageValidationContext(evaluatedAt: expiry)
        let report = AdaptationPackageValidator().validate(envelope(), trustSnapshot: verifiedTime(),
            scopeID: "scope-a", context: context)
        XCTAssertEqual(report.trust.states.timeState, .expired)
        XCTAssertEqual(report.trust.states.evaluatedAt, expiry)
        XCTAssertEqual(report.trust.status, .quarantined)
        XCTAssertTrue(report.trust.issues.contains { $0.code == "WQADP-TRU-008" })
    }

    func testFutureIssuedManifestCannotPassTrustedTimeCheck() throws {
        let beforeIssue = try XCTUnwrap(AdaptationISO8601Timestamp.parse("2025-12-31T23:59:59Z"))
        let context = AdaptationPackageValidationContext(evaluatedAt: beforeIssue)
        let report = AdaptationPackageValidator().validate(envelope(), trustSnapshot: verifiedTime(),
            scopeID: "scope-a", context: context)
        XCTAssertEqual(report.trust.states.timeState, .unknown)
        XCTAssertEqual(report.trust.status, .unknown)
        XCTAssertTrue(report.trust.issues.contains { $0.code == "WQADP-TRU-010" })
    }

    func testUntrustedClockDoesNotClaimManifestExpired() throws {
        let expiry = try XCTUnwrap(AdaptationISO8601Timestamp.parse("2027-01-01T00:00:00Z"))
        let context = AdaptationPackageValidationContext(evaluatedAt: expiry)
        let snapshot = AdaptationTrustSnapshot(snapshotID: "untrusted",
            signatureState: .verified, publisherState: .verified, digestState: .verified,
            revocationState: .verified, timeState: .unknown, revisionState: .verified)
        let report = AdaptationPackageValidator().validate(envelope(), trustSnapshot: snapshot,
            scopeID: "scope-a", context: context)
        XCTAssertEqual(report.trust.states.timeState, .unknown)
        XCTAssertFalse(report.trust.issues.contains { $0.code == "WQADP-TRU-008" })
    }

    func testMissingEvaluationTimeDowngradesVerifiedTimeToUnknown() {
        let report = AdaptationPackageValidator().validate(envelope(), trustSnapshot: verifiedTime(),
            scopeID: "scope-a")
        XCTAssertEqual(report.trust.states.timeState, .unknown)
        XCTAssertNil(report.trust.states.evaluatedAt)
        XCTAssertTrue(report.trust.issues.contains { $0.code == "WQADP-TRU-010" })
    }

    func testClockRollbackEvidenceIsPreserved() throws {
        let issued = try XCTUnwrap(AdaptationISO8601Timestamp.parse("2026-06-01T00:00:00Z"))
        let context = AdaptationPackageValidationContext(evaluatedAt: issued)
        let snapshot = AdaptationTrustSnapshot(snapshotID: "rollback",
            signatureState: .verified, publisherState: .verified, digestState: .verified,
            revocationState: .verified, timeState: .clockRollbackDetected, revisionState: .verified)
        let report = AdaptationPackageValidator().validate(envelope(), trustSnapshot: snapshot,
            scopeID: "scope-a", context: context)
        XCTAssertEqual(report.trust.states.timeState, .clockRollbackDetected)
        XCTAssertTrue(report.trust.issues.contains { $0.code == "WQADP-TRU-012" })
    }

    func testLegacyTrustSnapshotCodableWithoutEvaluationTimeRemainsReadable() throws {
        let data = Data("""
        {"snapshotID":"legacy","signatureState":"VERIFIED","publisherState":"VERIFIED",
         "digestState":"VERIFIED","revocationState":"VERIFIED","timeState":"UNKNOWN","revisionState":"VERIFIED"}
        """.utf8)
        let decoded = try JSONDecoder().decode(AdaptationTrustSnapshot.self, from: data)
        XCTAssertNil(decoded.evaluatedAt)
    }

    func testConflictingEvaluationTimestampsFailClosedToUnknown() throws {
        let contextDate = try XCTUnwrap(AdaptationISO8601Timestamp.parse("2026-06-01T00:00:00Z"))
        let snapshotDate = contextDate.addingTimeInterval(1)
        let context = AdaptationPackageValidationContext(evaluatedAt: contextDate)
        let report = AdaptationPackageValidator().validate(envelope(), trustSnapshot: verifiedTime(snapshotDate),
            scopeID: "scope-a", context: context)
        XCTAssertEqual(report.trust.states.timeState, .unknown)
        XCTAssertTrue(report.trust.issues.contains { $0.code == "WQADP-TRU-010" })
    }
}
