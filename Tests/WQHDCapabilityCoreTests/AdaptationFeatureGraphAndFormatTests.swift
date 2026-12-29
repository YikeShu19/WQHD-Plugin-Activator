import XCTest
@testable import WQHDCapabilityCore

final class AdaptationFeatureGraphAndFormatTests: XCTestCase {
    private func key(_ id: String, role: AdaptationKeyRole = .required,
                     presence: AdaptationPresenceSemantics = .absentIsInvalid,
                     write: AdaptationWritePolicy = .forbidden) -> AdaptationFeatureKeyDefinition {
        AdaptationFeatureKeyDefinition(keyID: id, keyPath: "synthetic."+id, role: role,
            valueType: "boolean", allowedValues: [.bool(false), .bool(true)],
            presenceSemantics: presence, writePolicy: write)
    }
    func testSixKeyRolesAreRepresentable() { XCTAssertEqual(Set(AdaptationKeyRole.allCases).count, 6) }
    func testDerivedAndObservationOnlyMustRemainForbidden() {
        let graph = AdaptationFeatureGraphDefinition(featureID: "f1",
            keys: [key("derived", role: .derived, write: .allowed), key("observed", role: .observationOnly, write: .readOnly)])
        let result = AdaptationFeatureGraphValidator().validate([graph])
        XCTAssertEqual(result.status, .fail)
        XCTAssertEqual(result.issues.filter { $0.code == "WQADP-GRP-007" }.count, 2)
    }
    func testOptionalUnknownPresenceIsUnknownNotPass() {
        let graph = AdaptationFeatureGraphDefinition(featureID: "f1", keys: [key("optional", role: .optional, presence: .unknown)])
        XCTAssertEqual(AdaptationFeatureGraphValidator().validate([graph]).status, .unknown)
    }
    func testPartialWriteIsRejected() {
        let graph = AdaptationFeatureGraphDefinition(featureID: "f1", keys: [key("k1")], partialWriteAllowed: true)
        XCTAssertTrue(AdaptationFeatureGraphValidator().validate([graph]).issues.contains { $0.code == "WQADP-GRP-012" })
    }
    func testDependencyCycleIsRejected() {
        let a = AdaptationFeatureGraphDefinition(featureID: "a", keys: [], requires: ["b"])
        let b = AdaptationFeatureGraphDefinition(featureID: "b", keys: [], requires: ["a"])
        XCTAssertTrue(AdaptationFeatureGraphValidator().validate([a,b]).issues.contains { $0.code == "WQADP-GRP-004" })
    }
    func testMissingFeatureReferenceIsRejected() {
        let a = AdaptationFeatureGraphDefinition(featureID: "a", keys: [], requires: ["missing"])
        XCTAssertTrue(AdaptationFeatureGraphValidator().validate([a]).issues.contains { $0.code == "WQADP-GRP-006" })
    }
    func testRequiresAndConflictsOnSameFeatureReferenceFail() {
        let a = AdaptationFeatureGraphDefinition(featureID: "a", keys: [],
            requires: ["b"], conflictsWith: ["b"])
        let b = AdaptationFeatureGraphDefinition(featureID: "b", keys: [])
        let result = AdaptationFeatureGraphValidator().validate([a,b])
        XCTAssertEqual(result.status, .fail)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-GRP-008" })
    }
    func testDataFormatProfileUnknownsRemainUnknown() {
        let p = AdaptationDataFormatProfile(formatID: "fmt", revision: 1, containerFormat: "PLIST",
            encoding: "BINARY", schemaVersion: "UNKNOWN", parserProfileID: "plist-v1", roundTripGuarantee: "NOT_TESTED")
        XCTAssertEqual(AdaptationDataFormatProfileValidator().validate(p).status, .unknown)
    }
    func testFailedRoundTripIsFailNotUnknown() {
        let p = AdaptationDataFormatProfile(formatID: "fmt", revision: 1, containerFormat: "PLIST",
            encoding: "BINARY", schemaVersion: "1", compressionState: "NONE", encryptionState: "NONE",
            parserProfileID: "plist-v1", parserProfileVersion: "1", duplicateKeyPolicy: "REJECT",
            unknownFieldPolicy: "REJECT", truncationPolicy: "REJECT", roundTripGuarantee: "FAILED")
        let result = AdaptationDataFormatProfileValidator().validate(p)
        XCTAssertEqual(result.status, .fail)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-FMT-011" })
    }
    func testVerifiedFormatProfilePassesOnlyWhenRequiredFactsArePresent() {
        let p = AdaptationDataFormatProfile(formatID: "fmt", revision: 1, containerFormat: "PLIST",
            encoding: "BINARY", schemaVersion: "1", compressionState: "NONE", encryptionState: "NONE",
            parserProfileID: "plist-v1", parserProfileVersion: "1", maximumLength: 4096,
            maximumDepth: 8, maximumEntries: 128, duplicateKeyPolicy: "REJECT",
            unknownFieldPolicy: "REJECT", truncationPolicy: "REJECT", roundTripGuarantee: "VERIFIED",
            evidenceRefs: ["synthetic-format-evidence"])
        XCTAssertEqual(AdaptationDataFormatProfileValidator().validate(p).status, .pass)
    }
}
