import XCTest
@testable import WQHDCapabilityCore

final class AdaptationFormatParserRegistryTests: XCTestCase {
    private let budget = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 8,
        maximumNodes: 128, maximumStringBytes: 512, maximumArrayItems: 64)
    private func profile(_ container: String, encoding: String, id: String = "json-v1",
                         version: String = "1", maximumLength: Int? = 2048) -> AdaptationDataFormatProfile {
        AdaptationDataFormatProfile(formatID: "synthetic", revision: 1, containerFormat: container,
            encoding: encoding, schemaVersion: "1", compressionState: "NONE", encryptionState: "NONE",
            parserProfileID: id, parserProfileVersion: version, maximumLength: maximumLength,
            maximumDepth: 8, maximumEntries: 128, duplicateKeyPolicy: "REJECT",
            unknownFieldPolicy: "PRESERVE_READ_ONLY", truncationPolicy: "REJECT",
            roundTripGuarantee: "NOT_TESTED", evidenceRefs: ["synthetic"])
    }
    func testJSONProfileParsesSyntheticObject() throws {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"])
        ])
        let result = try registry.parse(Data("{\"enabled\":true}".utf8),
            profile: profile("JSON", encoding: "UTF-8"), budget: budget)
        XCTAssertEqual(result.value.objectValue?["enabled"], .bool(true))
        XCTAssertTrue(result.readOnly)
        XCTAssertEqual(result.rawBytes, Data("{\"enabled\":true}".utf8))
    }
    func testPlistProfileParsesSyntheticPropertyList() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["enabled": true],
            format: .xml, options: 0)
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "plist-v1", supportedVersions: ["1"], containers: ["PLIST"])
        ])
        let result = try registry.parse(data, profile: profile("PLIST", encoding: "UTF-8",
            id: "plist-v1"), budget: budget)
        XCTAssertEqual(result.value.objectValue?["enabled"], .bool(true))
    }
    func testUnknownProfileAndVersionAreRejected() {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"])
        ])
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("JSON", encoding: "UTF-8", id: "missing"), budget: budget))
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("JSON", encoding: "UTF-8", version: "2"), budget: budget))
    }
    func testUnsupportedContainerAndEncodingAreRejected() {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"])
        ])
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("PROTOBUF", encoding: "BINARY"), budget: budget))
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("JSON", encoding: "BINARY"), budget: budget))
    }
    func testBudgetAndDeclaredMaximumLengthAreEnforced() {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"])
        ])
        XCTAssertThrowsError(try registry.parse(Data("{\"long\":\"123456\"}".utf8),
            profile: profile("JSON", encoding: "UTF-8", maximumLength: 4), budget: budget))
    }
    func testMalformedJSONAndUnknownCompressionFailClosed() {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"])
        ])
        XCTAssertThrowsError(try registry.parse(Data("{".utf8),
            profile: profile("JSON", encoding: "UTF-8"), budget: budget))
        let compressed = AdaptationDataFormatProfile(formatID: "synthetic", revision: 1,
            containerFormat: "JSON", encoding: "UTF-8", schemaVersion: "1",
            compressionState: "UNKNOWN", encryptionState: "NONE", parserProfileID: "json-v1",
            parserProfileVersion: "1", duplicateKeyPolicy: "REJECT", unknownFieldPolicy: "REJECT",
            truncationPolicy: "REJECT", roundTripGuarantee: "NOT_TESTED")
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8), profile: compressed, budget: budget))
    }
}
