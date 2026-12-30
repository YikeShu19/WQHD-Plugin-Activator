import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationPackageValidatorTests: XCTestCase {
    private let budget = AdaptationResourceBudget(maximumBytes: 262_144, maximumDepth: 32,
        maximumNodes: 10_000, maximumStringBytes: 16_384, maximumArrayItems: 2_048)
    private func json(_ extra: String = "") -> Data {
        Data("""
        {
          "schema_version":"1.0",
          "manifest":{"manifest_id":"synthetic.pack","package_revision":1,"publisher_id":"synthetic.publisher","issued_at":"2026-01-01T00:00:00Z","expires_at":"2027-01-01T00:00:00Z","content_hash":"sha256:synthetic","signature":"synthetic"},
          "target":{"target_id":"synthetic.target","platform":"iOS","bundle_id":"com.example.synthetic","distribution_channel":"APP_STORE","app_version_range":">=1.0,<2.0","app_build_range":["1"],"os_version_range":">=1.0,<2.0","os_build_allowlist":["SYNTHETIC"],"install_mode":"INDEPENDENT_APP"},
          "features":[{"feature_id":"f.synthetic","revision":1,"title":"Synthetic","category":"UI","risk_level":"LOW","lifecycle_status":"ANALYZED","applicability":{"target_ref":"synthetic.target"},"key_group":{"completeness":"ALL_REQUIRED","partial_write_allowed":false,"keys":[{"key_id":"k1","key_path":"synthetic.key","role":"REQUIRED","value_type":"boolean","allowed_values":[true,false],"presence_semantics":"UNKNOWN","write_policy":"FORBIDDEN","evidence_refs":[]}]},"dependencies":[],"conflicts":[],"data_format":{"format_id":"fmt1","revision":1,"container_format":"PLIST","encoding":"BINARY","schema_version":"UNKNOWN","compression":"UNKNOWN","encryption":"UNKNOWN","parser_profile_id":"synthetic-v1","parser_profile_version":"UNKNOWN","structural_constraints":{"maximum_length":1024,"maximum_depth":16,"maximum_entries":1000},"unknown_field_policy":"PRESERVE_READ_ONLY","duplicate_key_policy":"REJECT","truncation_policy":"REJECT","round_trip_guarantee":"NOT_TESTED","semantic_validation_rules":[],"evidence_refs":[]},"read_timing":{"type":"COLD_LAUNCH"},"change_policy":{"mode":"READ_ONLY","user_authorization_required":true},"restore_policy":{"backup_required":true,"restore_original_absence":true,"group_atomicity":"REQUIRED","verification":"NOT_TESTED"},"evidence_refs":[]}],
          "evidence":[]
          \(extra)
        }
        """.utf8)
    }
    private func parsed(_ data: Data? = nil) throws -> AdaptationPackageEnvelope {
        try AdaptationPackageEnvelopeParser(budget: budget).parse(data ?? json())
    }
    private func trusted() -> AdaptationTrustSnapshot {
        AdaptationTrustSnapshot(snapshotID: "synthetic-trust", signatureState: .verified,
            publisherState: .verified, digestState: .verified, revocationState: .verified,
            timeState: .verified, revisionState: .verified)
    }
    func testParsesUTF8JSONAndPreservesRawBytes() throws {
        let data = json(); let envelope = try parsed(data)
        XCTAssertEqual(envelope.rawBytes, data)
        XCTAssertEqual(envelope.root.objectValue?["schema_version"]?.stringValue, "1.0")
    }
    func testRejectsEmptyAndOversizedInput() {
        XCTAssertThrowsError(try AdaptationPackageEnvelopeParser(budget: budget).parse(Data()))
        let small = AdaptationResourceBudget(maximumBytes: 4, maximumDepth: 4, maximumNodes: 10, maximumStringBytes: 4, maximumArrayItems: 4)
        XCTAssertThrowsError(try AdaptationPackageEnvelopeParser(budget: small).parse(Data("12345".utf8)))
    }
    func testRemotePackageOversizeAndEncodingFailuresAreRejected() {
        let small = AdaptationResourceBudget(maximumBytes: 4, maximumDepth: 4,
            maximumNodes: 10, maximumStringBytes: 4, maximumArrayItems: 4)
        XCTAssertThrowsError(try AdaptationPackageEnvelopeParser(budget: small).parse(Data("12345".utf8)))
        XCTAssertThrowsError(try AdaptationPackageEnvelopeParser(budget: budget).parse(Data([0xFF, 0xFE])))
    }

    func testRejectsInvalidUTF8AndBOM() {
        XCTAssertThrowsError(try AdaptationPackageEnvelopeParser(budget: budget).parse(Data([0xFF,0xFE])))
        XCTAssertThrowsError(try AdaptationPackageEnvelopeParser(budget: budget).parse(Data([0xEF,0xBB,0xBF,0x7B,0x7D])))
    }
    func testRejectsDuplicateObjectKeys() {
        XCTAssertThrowsError(try parsed(Data("{\"a\":1,\"a\":2}".utf8)))
    }
    func testRejectsMalformedJSONAndNonObjectRoot() {
        XCTAssertThrowsError(try parsed(Data("{".utf8)))
        XCTAssertThrowsError(try parsed(Data("[1,2]".utf8)))
    }
    func testRejectsExcessiveDepth() {
        let b = AdaptationResourceBudget(maximumBytes: 100, maximumDepth: 1, maximumNodes: 10, maximumStringBytes: 10, maximumArrayItems: 10)
        XCTAssertThrowsError(try AdaptationPackageEnvelopeParser(budget: b).parse(Data("{\"a\":{\"b\":1}}".utf8)))
    }
    func testSchemaAcceptsSyntheticV1Fixture() throws {
        XCTAssertTrue(AdaptationPackageSchemaValidator().validate(try parsed()).isEmpty)
    }
    func testUnknownSchemaAndUnknownFieldsFailClosed() throws {
        let e = try parsed(Data("{\"schema_version\":\"2.0\",\"unexpected\":true}".utf8))
        XCTAssertTrue(AdaptationPackageSchemaValidator().validate(e).contains { $0.code == "WQADP-SCH-002" })
        XCTAssertTrue(AdaptationPackageSchemaValidator().validate(e).contains { $0.code == "WQADP-SCH-005" })
    }
    func testFeatureApplicabilityMustReferenceDeclaredPackageTarget() throws {
        let text = String(decoding: json(), as: UTF8.self)
            .replacingOccurrences(of: "\"target_ref\":\"synthetic.target\"",
                                  with: "\"target_ref\":\"another.target\"")
        let result = AdaptationPackageSchemaValidator().validate(try parsed(Data(text.utf8)))
        XCTAssertTrue(result.contains { $0.code == "WQADP-ID-010" })
    }
    func testPackageTargetMustBindToExternalIdentityContext() throws {
        let lower = try NumericDottedVersion("1.0")
        let upper = try NumericDottedVersion("2.0")
        let range = VersionRange(lowerBound: VersionBound(lower, inclusive: true),
            upperBound: VersionBound(upper, inclusive: false))
        let snapshot = TargetAppIdentitySnapshot(snapshotID: "identity-snapshot", identityRevision: 1,
            targetID: "other.target", platform: "iOS", bundleID: "com.example.synthetic",
            appMarketingVersion: "1.2.0", appBuild: "120", osVersion: "26.1", osBuild: "SYNTHETIC",
            distributionChannel: .appStore, architecture: .arm64,
            executionContext: TargetExecutionContext(route: .standaloneOfficialApp),
            capturedAt: Date(timeIntervalSince1970: 1), identityEvidenceReferences: [])
        let applicability = TargetAppApplicability(applicabilityID: "identity-applicability",
            targetID: "other.target", platform: "iOS", bundleID: "com.example.synthetic",
            appVersionRange: range, appBuildConstraint: .exact("120"),
            osVersionRange: range, osBuildConstraint: .exact("SYNTHETIC"),
            allowedChannels: [.appStore], architectureConstraint: .allowList([.arm64]),
            allowedRoutes: [.standaloneOfficialApp], requiredIdentityFields: [.targetID])
        let identity = AdaptationIdentityValidationInput(snapshot: snapshot, applicability: applicability,
            evidence: [], evaluatedAt: Date(timeIntervalSince1970: 10))
        let context = AdaptationPackageValidationContext(identity: identity,
            evaluatedAt: Date(timeIntervalSince1970: 10))
        let report = AdaptationPackageValidator().validate(try parsed(), trustSnapshot: trusted(),
            scopeID: "scope-a", context: context)
        XCTAssertTrue(report.issues.contains { $0.code == "WQADP-ID-010" })
        XCTAssertEqual(report.status, .fail)
    }
    func testUnknownTargetChannelAndInstallModeAreRejected() throws {
        let text = String(decoding: json(), as: UTF8.self)
            .replacingOccurrences(of: "\"distribution_channel\":\"APP_STORE\"",
                                  with: "\"distribution_channel\":\"UNRECOGNIZED\"")
            .replacingOccurrences(of: "\"install_mode\":\"INDEPENDENT_APP\"",
                                  with: "\"install_mode\":\"AUTO_INJECT\"")
        let result = AdaptationPackageSchemaValidator().validate(try parsed(Data(text.utf8)))
        XCTAssertEqual(result.filter { $0.code == "WQADP-SCH-009" }.count, 2)
    }
    func testUnknownDeclaredTargetChannelAndModeRemainUnknownWithIdentityContext() throws {
        let lower = try NumericDottedVersion("1.0")
        let upper = try NumericDottedVersion("2.0")
        let range = VersionRange(lowerBound: VersionBound(lower, inclusive: true),
            upperBound: VersionBound(upper, inclusive: false))
        let snapshot = TargetAppIdentitySnapshot(snapshotID: "unknown-identity", identityRevision: 1,
            targetID: "synthetic.target", platform: "iOS", bundleID: "com.example.synthetic",
            appMarketingVersion: "1.2.0", appBuild: "120", osVersion: "26.1", osBuild: "SYNTHETIC",
            distributionChannel: .unknown, architecture: .arm64,
            executionContext: TargetExecutionContext(route: .unknown),
            capturedAt: Date(timeIntervalSince1970: 1), identityEvidenceReferences: [])
        let applicability = TargetAppApplicability(applicabilityID: "unknown-applicability",
            targetID: "synthetic.target", platform: "iOS", bundleID: "com.example.synthetic",
            appVersionRange: range, appBuildConstraint: .exact("120"),
            osVersionRange: range, osBuildConstraint: .exact("SYNTHETIC"),
            allowedChannels: [.unknown], architectureConstraint: .allowList([.arm64]),
            allowedRoutes: [.unknown], requiredIdentityFields: [.targetID])
        let identity = AdaptationIdentityValidationInput(snapshot: snapshot, applicability: applicability,
            evidence: [], evaluatedAt: Date(timeIntervalSince1970: 10))
        let context = AdaptationPackageValidationContext(identity: identity,
            evaluatedAt: Date(timeIntervalSince1970: 10))
        let text = String(decoding: json(), as: UTF8.self)
            .replacingOccurrences(of: "\"distribution_channel\":\"APP_STORE\"",
                                  with: "\"distribution_channel\":\"UNKNOWN\"")
            .replacingOccurrences(of: "\"install_mode\":\"INDEPENDENT_APP\"",
                                  with: "\"install_mode\":\"UNKNOWN\"")
        let report = AdaptationPackageValidator().validate(try parsed(Data(text.utf8)),
            trustSnapshot: trusted(), scopeID: "scope-a", context: context)
        XCTAssertFalse(report.issues.contains { $0.code == "WQADP-ID-010" })
        XCTAssertEqual(report.status, .unknown)
    }
    func testMalformedFeatureEvidenceReferencesFailClosed() throws {
        let text = String(decoding: json(), as: UTF8.self)
            .replacingOccurrences(of: "\"evidence_refs\":[]", with: "\"evidence_refs\":[true]")
        let result = AdaptationPackageSchemaValidator().validate(try parsed(Data(text.utf8)))
        XCTAssertTrue(result.contains { $0.code == "WQADP-SCH-004" })
    }
    func testDerivedAndObservationOnlyCannotBeWritable() throws {
        let text = String(decoding: json(), as: UTF8.self).replacingOccurrences(of: "\"REQUIRED\"", with: "\"DERIVED\"")
            .replacingOccurrences(of: "\"FORBIDDEN\"", with: "\"ALLOWED\"")
        let e = try parsed(Data(text.utf8))
        XCTAssertTrue(AdaptationPackageSchemaValidator().validate(e).contains { $0.code == "WQADP-GRP-007" })
    }
    func testTrustUnknownNeverPasses() {
        let result = AdaptationPackageTrustEvaluator().evaluate(AdaptationTrustSnapshot(snapshotID: "missing"))
        XCTAssertEqual(result.status, .unknown)
        XCTAssertFalse(result.issues.isEmpty)
    }
    func testTrustDimensionsAreIndependent() {
        let s = AdaptationTrustSnapshot(snapshotID: "partial", signatureState: .verified,
            publisherState: .verified, digestState: .verified, revocationState: .unknown,
            timeState: .verified, revisionState: .verified)
        XCTAssertEqual(AdaptationPackageTrustEvaluator().evaluate(s).status, .unknown)
    }
    func testRevocationAndInvalidSignatureQuarantine() {
        let s = AdaptationTrustSnapshot(snapshotID: "revoked", signatureState: .invalid,
            publisherState: .verified, digestState: .verified, revocationState: .revoked,
            timeState: .verified, revisionState: .verified)
        XCTAssertEqual(AdaptationPackageTrustEvaluator().evaluate(s).status, .quarantined)
    }
    func testFreshnessOnlyInvalidatesMatchingScope() {
        let change = AdaptationChangeSnapshot(eventID: "event1", changedDimensions: ["os_build"], scopeID: "scope-a")
        let engine = AdaptationFreshnessInvalidationEngine()
        XCTAssertEqual(engine.evaluate(scopeID: "scope-b", knownDimensions: ["os_build"], changes: [change]).state, .current)
        let result = engine.evaluate(scopeID: "scope-a", knownDimensions: ["os_build"], changes: [change])
        XCTAssertEqual(result.state, .stale)
        XCTAssertEqual(result.invalidatedDimensions, ["os_build"])
        XCTAssertTrue(result.retainedHistoryReadOnly)
    }
    func testRepeatedIdenticalInvalidationEventIsIdempotent() {
        let change = AdaptationChangeSnapshot(eventID: "event1", changedDimensions: ["schema"], scopeID: "scope-a")
        let engine = AdaptationFreshnessInvalidationEngine()
        let once = engine.evaluate(scopeID: "scope-a", knownDimensions: ["schema"], changes: [change])
        let repeated = engine.evaluate(scopeID: "scope-a", knownDimensions: ["schema"], changes: [change,change])
        XCTAssertEqual(once, repeated)
        XCTAssertEqual(repeated.state, .stale)
    }
    func testConflictingPayloadForSameInvalidationIDIsConflict() {
        let first = AdaptationChangeSnapshot(eventID: "event1", changedDimensions: ["schema"], scopeID: "scope-a")
        let second = AdaptationChangeSnapshot(eventID: "event1", changedDimensions: ["os_build"], scopeID: "scope-a")
        XCTAssertEqual(AdaptationFreshnessInvalidationEngine().evaluate(scopeID: "scope-a",
            knownDimensions: ["schema","os_build"], changes: [first,second]).state, .conflict)
    }
    func testUnknownInvalidationDimensionDoesNotDisappearAsCurrent() {
        let change = AdaptationChangeSnapshot(eventID: "event1", changedDimensions: ["new_security_dimension"], scopeID: "scope-a")
        XCTAssertEqual(AdaptationFreshnessInvalidationEngine().evaluate(scopeID: "scope-a",
            knownDimensions: ["schema"], changes: [change]).state, .unknown)
    }
    func testValidationRequiresSchemaTrustAndFreshness() throws {
        let report = AdaptationPackageValidator().validate(try parsed(), trustSnapshot: trusted(), scopeID: "scope-a")
        XCTAssertEqual(report.status, .unknown)
        let unknown = AdaptationPackageValidator().validate(try parsed(),
            trustSnapshot: AdaptationTrustSnapshot(snapshotID: "unknown"), scopeID: "scope-a")
        XCTAssertEqual(unknown.status, .unknown)
    }
    func testRequiredIdentityAndEvidenceContextsAreFailClosed() throws {
        let report = AdaptationPackageValidator().validate(try parsed(), trustSnapshot: trusted(), scopeID: "scope-a")
        XCTAssertEqual(report.status, .unknown)
        XCTAssertTrue(report.issues.contains { $0.code == "WQADP-ID-008" })
        XCTAssertTrue(report.issues.contains { $0.code == "WQADP-EVD-001" })
    }
    func testPackageEvidenceMustBindToSuppliedEvidenceLedger() throws {
        let text = String(decoding: json(), as: UTF8.self)
            .replacingOccurrences(of: "\"evidence\":[]",
                                  with: "\"evidence\":[{\"evidence_id\":\"missing-evidence\",\"evidence_type\":\"SYNTHETIC_TEST\",\"grade\":\"E3\",\"result\":\"PASS\",\"target_id\":\"synthetic.target\"}]")
        let scope = TargetScope(targetID: "synthetic.target", platform: .known("iOS"),
            bundleID: .known("com.example.synthetic"), appVersion: .known("1.2.0"),
            appBuild: .known("120"), osVersion: .known("26.1"), osBuild: .known("SYNTHETIC"),
            distributionChannel: .appStore, installationMode: .standaloneOfficialApp, architecture: .arm64)
        let context = AdaptationPackageValidationContext(evidenceRecords: [], evidenceScope: scope,
            evaluatedAt: Date(timeIntervalSince1970: 10))
        let report = AdaptationPackageValidator().validate(try parsed(Data(text.utf8)),
            trustSnapshot: trusted(), scopeID: "scope-a", context: context)
        XCTAssertTrue(report.issues.contains { $0.code == "WQADP-EVD-002" })
        XCTAssertEqual(report.status, .unknown)
    }
    func testPackageEvidenceTargetMustMatchItsBackingRecordScope() throws {
        let text = String(decoding: json(), as: UTF8.self)
            .replacingOccurrences(of: "\"evidence\":[]",
                                  with: "\"evidence\":[{\"evidence_id\":\"e1\",\"evidence_type\":\"SYNTHETIC_TEST\",\"grade\":\"E3\",\"result\":\"PASS\",\"target_id\":\"synthetic.target\"}]")
        let scope = TargetScope(targetID: "other.target", platform: .known("iOS"),
            bundleID: .known("com.example.other"), appVersion: .known("1.2.0"),
            appBuild: .known("120"), osVersion: .known("26.1"), osBuild: .known("SYNTHETIC"),
            distributionChannel: .appStore, installationMode: .standaloneOfficialApp, architecture: .arm64)
        let record = EvidenceRecord(evidenceID: "e1", evidenceType: .syntheticTest, grade: .e3,
            result: .pass, scope: scope,
            sourceLocator: EvidenceSourceLocator(kind: .syntheticArtifact,
                artifactSHA256: String(repeating: "a", count: 64), methodSummary: "synthetic fixture"),
            observedAt: Date(timeIntervalSince1970: 1), reviewer: "fixture")
        let context = AdaptationPackageValidationContext(evidenceRecords: [record], evidenceScope: scope,
            evaluatedAt: Date(timeIntervalSince1970: 10))
        let report = AdaptationPackageValidator().validate(try parsed(Data(text.utf8)),
            trustSnapshot: trusted(), scopeID: "scope-a", context: context)
        XCTAssertTrue(report.issues.contains { $0.code == "WQADP-EVD-004" })
        XCTAssertEqual(report.status, .blocked)
    }
    func testSemanticDecoderRunsFeatureAndFormatValidators() throws {
        let result = AdaptationPackageSemanticDecoder().validate(try parsed())
        XCTAssertEqual(result.featureGraphs.count, 1)
        XCTAssertEqual(result.featureGraphs.first?.status, .unknown)
        XCTAssertEqual(result.formatProfiles.count, 1)
        XCTAssertEqual(result.formatProfiles.first?.status, .unknown)
    }
    func testStaleReportRetainsHistoryButBlocksCurrentUse() throws {
        let change = AdaptationChangeSnapshot(eventID: "change", changedDimensions: ["app_build"], scopeID: "scope-a")
        let report = AdaptationPackageValidator().validate(try parsed(), trustSnapshot: trusted(),
            scopeID: "scope-a", changes: [change])
        XCTAssertEqual(report.status, .blocked)
        XCTAssertTrue(report.freshness.retainedHistoryReadOnly)
    }

    func testPositiveIntegerValidationUsesExactRawLexeme() throws {
        let text = String(decoding: json(), as: UTF8.self)
            .replacingOccurrences(of: "\"package_revision\":1", with: "\"package_revision\":9007199254740993")
        let envelope = try parsed(Data(text.utf8))
        let issues = AdaptationPackageSchemaValidator().validate(envelope)
        XCTAssertFalse(issues.contains { $0.path == "$.manifest.package_revision" })
    }
}
