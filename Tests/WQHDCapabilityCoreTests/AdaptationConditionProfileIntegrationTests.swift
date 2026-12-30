import XCTest
@testable import WQHDCapabilityCore

final class AdaptationConditionProfileIntegrationTests: XCTestCase {
    func testConditionalUnknownDoesNotBecomePass() {
        let condition = AdaptationConditionExpression.compare(.eq, keyID: "observed", literal: .bool(true))
        let feature = AdaptationFeatureGraphDefinition(featureID: "feature", keys: [], conditionalOn: condition)
        let result = AdaptationFeatureGraphValidator().validate([feature])
        XCTAssertEqual(result.status, .unknown)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-CND-003" && $0.status == .unknown })
    }

    func testConditionalFailureBlocksFeatureActivation() {
        let condition = AdaptationConditionExpression.compare(.eq, keyID: "observed", literal: .bool(true))
        let feature = AdaptationFeatureGraphDefinition(featureID: "feature", keys: [], conditionalOn: condition)
        let result = AdaptationFeatureGraphValidator().validate(
            [feature], observations: ["observed": .present(.bool(false))])
        XCTAssertEqual(result.status, .blocked)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-CND-002" && $0.status == .blocked })
    }

    func testRecommendationsRemainAdvisoryWhenReferenceExists() {
        let recommended = AdaptationFeatureGraphDefinition(featureID: "recommended", keys: [])
        let feature = AdaptationFeatureGraphDefinition(featureID: "feature", keys: [], recommends: ["recommended"])
        let result = AdaptationFeatureGraphValidator().validate([feature, recommended])
        XCTAssertEqual(result.status, .pass)
    }

    func testUndocumentedKeyConstraintRemainsUnknown() {
        let key = AdaptationFeatureKeyDefinition(keyID: "flag", role: .required, valueType: "BOOL",
            constraints: ["opaque-rule"], presenceSemantics: .absentIsInvalid, writePolicy: .forbidden)
        let feature = AdaptationFeatureGraphDefinition(featureID: "feature", keys: [key])
        let result = AdaptationFeatureKeyGroupEvaluator().evaluate(feature,
            snapshot: AdaptationFeatureKeySnapshot(states: ["flag": .present(.bool(true))]))
        XCTAssertEqual(result.status, .unknown)
    }

    func testFormatParserRetainsOriginalBytesAndNeverEnablesWrites() throws {
        let bytes = Data("{\"flag\":true}".utf8)
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "synthetic-json", supportedVersions: ["1"], containers: ["JSON"],
                  supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], encodings: ["UTF-8"])
        ])
        let profile = AdaptationDataFormatProfile(
            formatID: "synthetic-profile", revision: 1, containerFormat: "JSON", encoding: "UTF-8",
            schemaVersion: "1", compressionState: "NONE", encryptionState: "NONE",
            parserProfileID: "synthetic-json", parserProfileVersion: "1",
            maximumLength: 4096, maximumDepth: 8, maximumEntries: 32,
            duplicateKeyPolicy: "REJECT", unknownFieldPolicy: "PRESERVE_READ_ONLY",
            truncationPolicy: "REJECT", roundTripGuarantee: "UNKNOWN")
        let parsed = try registry.parse(bytes, profile: profile,
            budget: AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 8,
                maximumNodes: 32, maximumStringBytes: 256, maximumArrayItems: 32),
            compressionInspector: .init { _, _ in .init(observation: .notCompressed, basis: "synthetic fixture") })
        XCTAssertEqual(parsed.rawBytes, bytes)
        XCTAssertTrue(parsed.readOnly)
        XCTAssertEqual(parsed.value.objectValue?["flag"], .bool(true))
    }
}
