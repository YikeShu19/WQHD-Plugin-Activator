import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationStableCoverageSupplementTests: XCTestCase {
    private let parserBudget = AdaptationResourceBudget(
        maximumBytes: 262_144, maximumDepth: 32, maximumNodes: 10_000,
        maximumStringBytes: 16_384, maximumArrayItems: 2_048
    )

    private func parse(_ json: String, budget: AdaptationResourceBudget? = nil) throws -> AdaptationPackageEnvelope {
        try AdaptationPackageEnvelopeParser(budget: budget ?? parserBudget).parse(Data(json.utf8))
    }

    private func schemaIssues(_ json: String) throws -> [AdaptationValidationIssue] {
        AdaptationPackageSchemaValidator().validate(try parse(json))
    }

    private func minimalRoot(extra: String = "") -> String {
        "{\"schema_version\":\"1.0\",\"manifest\":{},\"target\":{},\"features\":[],\"evidence\":[]" + extra + "}"
    }

    private func key(
        _ id: String,
        role: AdaptationKeyRole = .required,
        path: String? = nil
    ) -> AdaptationFeatureKeyDefinition {
        AdaptationFeatureKeyDefinition(
            keyID: id,
            keyPath: path ?? "synthetic." + id,
            role: role,
            valueType: "boolean",
            allowedValues: [.bool(false), .bool(true)],
            presenceSemantics: .absentIsInvalid,
            writePolicy: .forbidden
        )
    }

    private func formatProfile(
        container: String = "JSON",
        encoding: String = "UTF-8",
        compression: String = "NONE",
        encryption: String = "NONE",
        duplicateKeyPolicy: String = "REJECT",
        roundTrip: String = "VERIFIED"
    ) -> AdaptationDataFormatProfile {
        AdaptationDataFormatProfile(
            formatID: "synthetic.format",
            revision: 1,
            containerFormat: container,
            encoding: encoding,
            schemaVersion: "1",
            compressionState: compression,
            encryptionState: encryption,
            parserProfileID: "synthetic.parser",
            parserProfileVersion: "1",
            maximumLength: 4096,
            maximumDepth: 8,
            maximumEntries: 128,
            duplicateKeyPolicy: duplicateKeyPolicy,
            unknownFieldPolicy: "REJECT",
            truncationPolicy: "REJECT",
            roundTripGuarantee: roundTrip,
            evidenceRefs: ["synthetic.evidence"]
        )
    }

    private func scope() -> TargetScope {
        TargetScope(
            targetID: "synthetic.target",
            platform: .known("iOS"),
            bundleID: .known("com.example.synthetic"),
            appVersion: .known("1.2.0"),
            appBuild: .known("120"),
            osVersion: .known("26.1"),
            osBuild: .known("SYNTHETIC"),
            distributionChannel: .appStore,
            installationMode: .standaloneOfficialApp,
            architecture: .arm64
        )
    }

    private func trust(
        signature: AdaptationTrustState = .verified,
        publisher: AdaptationTrustState = .verified,
        digest: AdaptationTrustState = .verified,
        revocation: AdaptationTrustState = .verified,
        time: AdaptationTrustState = .verified,
        revision: AdaptationTrustState = .verified
    ) -> AdaptationTrustSnapshot {
        AdaptationTrustSnapshot(
            snapshotID: "synthetic.trust",
            signatureState: signature,
            publisherState: publisher,
            digestState: digest,
            revocationState: revocation,
            timeState: time,
            revisionState: revision
        )
    }

    func testParserNodeBudgetIsEnforced() {
        let budget = AdaptationResourceBudget(
            maximumBytes: 128, maximumDepth: 8, maximumNodes: 2,
            maximumStringBytes: 32, maximumArrayItems: 8
        )
        XCTAssertThrowsError(try parse("{\"a\":1,\"b\":2}", budget: budget)) {
            XCTAssertEqual($0 as? AdaptationEnvelopeParserError, .resourceLimit)
        }
    }

    func testParserStringLengthBudgetIsEnforced() {
        let budget = AdaptationResourceBudget(
            maximumBytes: 128, maximumDepth: 8, maximumNodes: 8,
            maximumStringBytes: 4, maximumArrayItems: 8
        )
        XCTAssertThrowsError(try parse("{\"x\":\"12345\"}", budget: budget)) {
            XCTAssertEqual($0 as? AdaptationEnvelopeParserError, .resourceLimit)
        }
    }

    func testParserRejectsTrailingBytesAfterJSONRoot() {
        XCTAssertThrowsError(try parse("{\"a\":1} trailing")) {
            XCTAssertEqual($0 as? AdaptationEnvelopeParserError, .malformedJSON)
        }
    }

    func testMissingSchemaVersionIsRejected() throws {
        let json = "{\"manifest\":{},\"target\":{},\"features\":[],\"evidence\":[]}"
        XCTAssertTrue(try schemaIssues(json).contains {
            $0.code == "WQADP-SCH-003" && $0.path == "$.schema_version"
        })
    }

    func testNullRequiredSchemaFieldIsRejected() throws {
        let json = "{\"schema_version\":null,\"manifest\":{},\"target\":{},\"features\":[],\"evidence\":[]}"
        XCTAssertTrue(try schemaIssues(json).contains {
            $0.code == "WQADP-SCH-003" && $0.path == "$.schema_version"
        })
    }

    func testSchemaRejectsWrongFieldType() throws {
        let json = "{\"schema_version\":\"1.0\",\"manifest\":{},\"target\":{},\"features\":\"not-an-array\",\"evidence\":[]}"
        XCTAssertTrue(try schemaIssues(json).contains {
            $0.code == "WQADP-SCH-004" && $0.path == "$.features"
        })
    }

    func testMissingPackageRevisionIsRejected() throws {
        XCTAssertTrue(try schemaIssues(minimalRoot()).contains {
            $0.code == "WQADP-SCH-003" && $0.path == "$.manifest.package_revision"
        })
    }

    func testOversizedSchemaFieldIsRejected() throws {
        let value = String(repeating: "x", count: 4097)
        let json = "{\"schema_version\":\"1.0\",\"manifest\":{\"manifest_id\":\"" + value + "\"},\"target\":{},\"features\":[],\"evidence\":[]}"
        XCTAssertTrue(try schemaIssues(json).contains {
            $0.code == "WQADP-SCH-007" && $0.path == "$.manifest.manifest_id"
        })
    }

    func testConflictingDuplicateJSONFieldIsRejected() {
        let json = "{\"schema_version\":\"1.0\",\"schema_version\":\"2.0\"}"
        XCTAssertThrowsError(try parse(json)) {
            XCTAssertEqual($0 as? AdaptationEnvelopeParserError, .duplicateObjectKey)
        }
    }

    func testUnsupportedSchemaVersionIsRejected() throws {
        let json = "{\"schema_version\":\"2.0\",\"manifest\":{},\"target\":{},\"features\":[],\"evidence\":[]}"
        XCTAssertTrue(try schemaIssues(json).contains {
            $0.code == "WQADP-SCH-002" && $0.path == "$.schema_version"
        })
    }

    func testUnknownPreferredRouteFieldIsRejected() throws {
        let issues = try schemaIssues(minimalRoot(extra: ",\"preferred_route\":\"WQ\""))
        XCTAssertTrue(issues.contains { $0.code == "WQADP-SCH-005" && $0.path == "$.preferred_route" })
    }

    func testExecutableAndAutomaticActionFieldsAreRejected() throws {
        let fields = [
            "script",
            "dylib",
            "download_execute",
            "auto_write_commands",
            "auto_select_route",
            "auto_authorize"
        ]
        for field in fields {
            let issues = try schemaIssues(minimalRoot(extra: ",\"" + field + "\":true"))
            XCTAssertTrue(
                issues.contains { $0.code == "WQADP-SCH-005" && $0.path == "$." + field },
                "Expected schema rejection for " + field
            )
        }
    }

    func testAppGroupEntitlementGrantFieldIsRejected() throws {
        let issues = try schemaIssues(minimalRoot(extra: ",\"entitlement_grants\":[\"group.synthetic\"]"))
        XCTAssertTrue(issues.contains {
            $0.code == "WQADP-SCH-005" && $0.path == "$.entitlement_grants"
        })
    }

    func testFeatureGraphSameKeyDeclaredWithDifferentRolesFails() {
        let graph = AdaptationFeatureGraphDefinition(
            featureID: "synthetic.feature",
            keys: [
                key("same-key", role: .required, path: "synthetic.required"),
                key("same-key", role: .optional, path: "synthetic.optional")
            ]
        )
        let result = AdaptationFeatureGraphValidator().validate([graph])
        XCTAssertEqual(result.status, .fail)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-GRP-009" })
    }

    func testFeatureGraphThreeNodeDependencyCycleFails() {
        let a = AdaptationFeatureGraphDefinition(featureID: "a", keys: [], requires: ["b"])
        let b = AdaptationFeatureGraphDefinition(featureID: "b", keys: [], requires: ["c"])
        let c = AdaptationFeatureGraphDefinition(featureID: "c", keys: [], requires: ["a"])
        let result = AdaptationFeatureGraphValidator().validate([a, b, c])
        XCTAssertEqual(result.status, .fail)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-GRP-004" })
    }

    func testFeatureGraphIndependentDAGBranchesPass() {
        let a = AdaptationFeatureGraphDefinition(featureID: "a", keys: [], requires: ["b"])
        let b = AdaptationFeatureGraphDefinition(featureID: "b", keys: [])
        let c = AdaptationFeatureGraphDefinition(featureID: "c", keys: [], requires: ["d"])
        let d = AdaptationFeatureGraphDefinition(featureID: "d", keys: [])
        XCTAssertEqual(AdaptationFeatureGraphValidator().validate([a, b, c, d]).status, .pass)
    }

    func testFeatureGraphKeyOrderDoesNotChangeResult() {
        let first = AdaptationFeatureGraphDefinition(featureID: "f", keys: [key("a"), key("b")])
        let reordered = AdaptationFeatureGraphDefinition(featureID: "f", keys: [key("b"), key("a")])
        XCTAssertEqual(
            AdaptationFeatureGraphValidator().validate([first]),
            AdaptationFeatureGraphValidator().validate([reordered])
        )
    }

    func testUnsupportedContainerFormatRemainsUnknown() {
        let result = AdaptationDataFormatProfileValidator().validate(
            formatProfile(container: "UNSUPPORTED_CONTAINER")
        )
        XCTAssertEqual(result.status, .unknown)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-FMT-002" })
    }

    func testUnknownEncodingRemainsUnknown() {
        let result = AdaptationDataFormatProfileValidator().validate(
            formatProfile(encoding: "UNKNOWN_ENCODING")
        )
        XCTAssertEqual(result.status, .unknown)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-FMT-002" })
    }

    func testUnknownDuplicateKeyPolicyRemainsUnknown() {
        let result = AdaptationDataFormatProfileValidator().validate(
            formatProfile(duplicateKeyPolicy: "UNKNOWN")
        )
        XCTAssertEqual(result.status, .unknown)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-FMT-002" })
    }

    func testUnknownEncryptionStateRemainsUnknown() {
        let result = AdaptationDataFormatProfileValidator().validate(
            formatProfile(encryption: "UNKNOWN")
        )
        XCTAssertEqual(result.status, .unknown)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-FMT-009" })
    }

    func testUnverifiedRoundTripRemainsUnknown() {
        let result = AdaptationDataFormatProfileValidator().validate(
            formatProfile(roundTrip: "NOT_TESTED")
        )
        XCTAssertEqual(result.status, .unknown)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-FMT-010" })
    }

    func testE2SourceCodeCannotBeLabeledE4() {
        let target = scope()
        let record = EvidenceRecord(
            evidenceID: "synthetic.e2-as-e4",
            evidenceType: .sourceCode,
            grade: .e4,
            result: .pass,
            scope: target,
            sourceLocator: EvidenceSourceLocator(
                kind: .sourceCode,
                sourceCommit: String(repeating: "a", count: 40),
                filePath: "Sources/Synthetic.swift",
                blobSHA: String(repeating: "b", count: 40)
            ),
            observedAt: Date(timeIntervalSince1970: 1),
            reviewer: "synthetic fixture"
        )
        let result = AdaptationEvidenceLedgerValidator().validate(
            [record],
            expectedScope: target,
            evaluatedAt: Date(timeIntervalSince1970: 10)
        )
        XCTAssertEqual(result.status, .fail)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-EVD-005" })
    }

    func testFreshnessInvalidatesAppVersionChange() {
        let change = AdaptationChangeSnapshot(
            eventID: "app-version-change",
            changedDimensions: ["app_version"],
            scopeID: "scope-a"
        )
        let result = AdaptationFreshnessInvalidationEngine().evaluate(
            scopeID: "scope-a",
            knownDimensions: ["app_version"],
            changes: [change]
        )
        XCTAssertEqual(result.state, .stale)
        XCTAssertEqual(result.invalidatedDimensions, ["app_version"])
    }

    func testFreshnessInvalidatesOSBuildChange() {
        let change = AdaptationChangeSnapshot(
            eventID: "os-build-change",
            changedDimensions: ["os_build"],
            scopeID: "scope-a"
        )
        let result = AdaptationFreshnessInvalidationEngine().evaluate(
            scopeID: "scope-a",
            knownDimensions: ["os_build"],
            changes: [change]
        )
        XCTAssertEqual(result.state, .stale)
        XCTAssertEqual(result.invalidatedDimensions, ["os_build"])
    }

    func testFreshnessInvalidatesInstallModeChange() {
        let change = AdaptationChangeSnapshot(
            eventID: "install-mode-change",
            changedDimensions: ["install_mode"],
            scopeID: "scope-a"
        )
        let result = AdaptationFreshnessInvalidationEngine().evaluate(
            scopeID: "scope-a",
            knownDimensions: ["install_mode"],
            changes: [change]
        )
        XCTAssertEqual(result.state, .stale)
        XCTAssertEqual(result.invalidatedDimensions, ["install_mode"])
    }

    func testFreshnessInvalidatesSchemaChange() {
        let change = AdaptationChangeSnapshot(
            eventID: "schema-change",
            changedDimensions: ["schema"],
            scopeID: "scope-a"
        )
        let result = AdaptationFreshnessInvalidationEngine().evaluate(
            scopeID: "scope-a",
            knownDimensions: ["schema"],
            changes: [change]
        )
        XCTAssertEqual(result.state, .stale)
        XCTAssertEqual(result.invalidatedDimensions, ["schema"])
    }

    func testFreshnessInvalidatesReadLogicChange() {
        let change = AdaptationChangeSnapshot(
            eventID: "read-logic-change",
            changedDimensions: ["read_logic"],
            scopeID: "scope-a"
        )
        let result = AdaptationFreshnessInvalidationEngine().evaluate(
            scopeID: "scope-a",
            knownDimensions: ["read_logic"],
            changes: [change]
        )
        XCTAssertEqual(result.state, .stale)
        XCTAssertEqual(result.invalidatedDimensions, ["read_logic"])
    }

    func testAllVerifiedTrustDimensionsPass() {
        let result = AdaptationPackageTrustEvaluator().evaluate(trust())
        XCTAssertEqual(result.status, .pass)
        XCTAssertTrue(result.issues.isEmpty)
    }

    func testMissingSignatureQuarantines() {
        let result = AdaptationPackageTrustEvaluator().evaluate(trust(signature: .missing))
        XCTAssertEqual(result.status, .quarantined)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-TRU-001" })
    }

    func testInvalidSignatureQuarantines() {
        let result = AdaptationPackageTrustEvaluator().evaluate(trust(signature: .invalid))
        XCTAssertEqual(result.status, .quarantined)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-TRU-002" })
    }

    func testUntrustedPublisherQuarantines() {
        let result = AdaptationPackageTrustEvaluator().evaluate(trust(publisher: .invalid))
        XCTAssertEqual(result.status, .quarantined)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-TRU-003" })
    }

    func testRevokedPublisherKeyQuarantines() {
        let result = AdaptationPackageTrustEvaluator().evaluate(trust(publisher: .revoked))
        XCTAssertEqual(result.status, .quarantined)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-TRU-005" })
    }

    func testDigestMismatchQuarantines() {
        let result = AdaptationPackageTrustEvaluator().evaluate(trust(digest: .invalid))
        XCTAssertEqual(result.status, .quarantined)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-TRU-004" })
    }

    func testRevokedPackageQuarantines() {
        let result = AdaptationPackageTrustEvaluator().evaluate(trust(revocation: .revoked))
        XCTAssertEqual(result.status, .quarantined)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-TRU-006" })
    }

    func testUnknownRevocationSnapshotRemainsUnknown() {
        let result = AdaptationPackageTrustEvaluator().evaluate(trust(revocation: .unknown))
        XCTAssertEqual(result.status, .unknown)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-TRU-007" })
    }

    func testExpiredPackageQuarantines() {
        let result = AdaptationPackageTrustEvaluator().evaluate(trust(time: .expired))
        XCTAssertEqual(result.status, .quarantined)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-TRU-008" })
    }

    func testUnknownTimeSourceRemainsUnknown() {
        let result = AdaptationPackageTrustEvaluator().evaluate(trust(time: .unknown))
        XCTAssertEqual(result.status, .unknown)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-TRU-010" })
    }

    func testSchemaFieldLengthAndCountBudgetsAreEnforced() {
        let stringBudget = AdaptationResourceBudget(maximumBytes: 128, maximumDepth: 4,
            maximumNodes: 10, maximumStringBytes: 4, maximumArrayItems: 10)
        XCTAssertThrowsError(try parse("{\"x\":\"12345\"}", budget: stringBudget))
        let countBudget = AdaptationResourceBudget(maximumBytes: 128, maximumDepth: 4,
            maximumNodes: 10, maximumStringBytes: 128, maximumArrayItems: 1)
        XCTAssertThrowsError(try parse("{\"x\":[1,2]}", budget: countBudget))
    }

    func testClockRollbackQuarantines() {
        let result = AdaptationPackageTrustEvaluator().evaluate(trust(time: .clockRollbackDetected))
        XCTAssertEqual(result.status, .quarantined)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-TRU-012" && $0.path == "time" })
    }

    func testUnknownFeatureKeyRoleIsRejected() throws {
        let json = "{\"schema_version\":\"1.0\",\"manifest\":{},\"target\":{},\"features\":[{\"feature_id\":\"f.synthetic\",\"key_group\":{\"completeness\":\"ALL_REQUIRED\",\"partial_write_allowed\":false,\"keys\":[{\"key_id\":\"k.synthetic\",\"role\":\"ALIEN\",\"value_type\":\"boolean\",\"presence_semantics\":\"UNKNOWN\",\"write_policy\":\"FORBIDDEN\",\"evidence_refs\":[]}]}}],\"evidence\":[]}"
        let issues = try schemaIssues(json)
        XCTAssertTrue(issues.contains {
            $0.code == "WQADP-SCH-009" && $0.path == "$.features[0].key_group.keys[0].role"
        })
    }

}
