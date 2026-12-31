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
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"], supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], encodings: ["UTF-8"])
        ])
        let result = try registry.parse(Data("{\"enabled\":true}".utf8),
            profile: profile("JSON", encoding: "UTF-8"), budget: budget,
            compressionInspector: .init { _, _ in .init(observation: .notCompressed, basis: "synthetic fixture") })
        XCTAssertEqual(result.value.objectValue?["enabled"], .bool(true))
        XCTAssertTrue(result.readOnly)
        XCTAssertEqual(result.verificationState, .unknown)
        XCTAssertEqual(result.roundTripState, .notTested)
        XCTAssertEqual(result.rawBytes, Data("{\"enabled\":true}".utf8))
        let detailed = try registry.parseDetailed(Data("{\"enabled\":true}".utf8),
            profile: profile("JSON", encoding: "UTF-8"), budget: budget,
            compressionInspector: .init { _, _ in .init(observation: .notCompressed, basis: "synthetic fixture") })
        XCTAssertEqual(detailed.rawSyntaxTree?.source, detailed.sample.sourceIdentity)
        XCTAssertEqual(result.sourceIdentity?.formatID, "synthetic")
        XCTAssertEqual(result.sourceIdentity?.schemaVersion, "1")
        XCTAssertEqual(result.sourceIdentity?.profileRevision, 1)
    }
    func testPlistProfileParsesSyntheticPropertyList() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["enabled": true],
            format: .xml, options: 0)
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "plist-v1", supportedVersions: ["1"], containers: ["PLIST"], supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], encodings: ["UTF-8","BINARY"])
        ])
        let result = try registry.parse(data, profile: profile("PLIST", encoding: "UTF-8",
            id: "plist-v1"), budget: budget,
            compressionInspector: .init { _, _ in .init(observation: .notCompressed, basis: "synthetic fixture") })
        XCTAssertEqual(result.value.objectValue?["enabled"], .bool(true))
    }
    func testUnknownProfileAndVersionAreRejected() {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"], supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], encodings: ["UTF-8"])
        ])
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("JSON", encoding: "UTF-8", id: "missing"), budget: budget))
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("JSON", encoding: "UTF-8", version: "2"), budget: budget))
    }
    func testUnsupportedContainerAndEncodingAreRejected() {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"], supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], encodings: ["UTF-8"])
        ])
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("PROTOBUF", encoding: "BINARY"), budget: budget))
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("JSON", encoding: "BINARY"), budget: budget))
    }
    func testBudgetAndDeclaredMaximumLengthAreEnforced() {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"], supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], encodings: ["UTF-8"])
        ])
        XCTAssertThrowsError(try registry.parse(Data("{\"long\":\"123456\"}".utf8),
            profile: profile("JSON", encoding: "UTF-8", maximumLength: 4), budget: budget))
    }
    func testMalformedJSONAndUnknownCompressionFailClosed() {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"], supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], encodings: ["UTF-8"])
        ])
        XCTAssertThrowsError(try registry.parse(Data("{".utf8),
            profile: profile("JSON", encoding: "UTF-8"), budget: budget,
            compressionInspector: .init { _, _ in .init(observation: .notCompressed, basis: "fixture") }))
        let compressed = AdaptationDataFormatProfile(formatID: "synthetic", revision: 1,
            containerFormat: "JSON", encoding: "UTF-8", schemaVersion: "1",
            compressionState: "UNKNOWN", encryptionState: "NONE", parserProfileID: "json-v1",
            parserProfileVersion: "1", duplicateKeyPolicy: "REJECT", unknownFieldPolicy: "REJECT",
            truncationPolicy: "REJECT", roundTripGuarantee: "NOT_TESTED")
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8), profile: compressed, budget: budget))
    }

    func testUnsupportedProfileRevisionIsRejectedSeparately() {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"],
                  supportedSchemaVersions: ["1"], supportedProfileRevisions: [2], encodings: ["UTF-8"])
        ])
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("JSON", encoding: "UTF-8"), budget: budget,
            compressionInspector: .init { _, _ in .init(observation: .notCompressed, basis: "fixture") }))
    }

    func testDuplicateRegistrationIsRejectedInsteadOfFirstWins() {
        let registration = AdaptationFormatParserRegistration(profileID: "duplicate",
            supportedVersions: ["1"], containers: ["JSON"],
            supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], encodings: ["UTF-8"])
        let registry = AdaptationFormatParserRegistry(registrations: [registration, registration])
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("JSON", encoding: "UTF-8", id: "duplicate"), budget: budget,
            compressionInspector: .init { _, _ in .init(observation: .notCompressed, basis: "fixture") }))
    }

    func testParserRegistrationRequiresExactDataSchemaVersion() {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"],
                  supportedSchemaVersions: ["2"], supportedProfileRevisions: [1], encodings: ["UTF-8"])
        ])
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("JSON", encoding: "UTF-8"), budget: budget,
            compressionInspector: .init { _, _ in .init(observation: .notCompressed, basis: "fixture") }))
    }

    func testCompressionMismatchIsRejectedBeforeParsing() {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"],
                  supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], encodings: ["UTF-8"])
        ])
        XCTAssertThrowsError(try registry.parse(Data("{}".utf8),
            profile: profile("JSON", encoding: "UTF-8"), budget: budget,
            compressionInspector: .init { _, _ in .init(observation: .compressed, basis: "fixture detector") }))
    }
    func testJSONAndPlistApplyTheSameGlobalMemberAndTokenBudgets() throws {
        let registry = AdaptationFormatParserRegistry(registrations: [
            .init(profileID: "json-v1", supportedVersions: ["1"], containers: ["JSON"],
                  supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], encodings: ["UTF-8"]),
            .init(profileID: "plist-v1", supportedVersions: ["1"], containers: ["PLIST"],
                  supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], encodings: ["UTF-8"])
        ])
        let json = Data("{\"a\":1,\"b\":2}".utf8)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["a": 1, "b": 2], format: .xml, options: 0)
        let inspector = AdaptationCompressionEvidenceInspector { _, _ in
            .init(observation: .notCompressed, basis: "synthetic fixture")
        }
        let memberLimit = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 8,
            maximumNodes: 128, maximumStringBytes: 512, maximumArrayItems: 64,
            maximumMembers: 1, maximumTokens: 4096, maximumWorkUnits: 384)
        XCTAssertThrowsError(try registry.parse(json, profile: profile("JSON", encoding: "UTF-8"),
            budget: memberLimit, compressionInspector: inspector))
        XCTAssertThrowsError(try registry.parse(plist, profile: profile("PLIST", encoding: "UTF-8",
            id: "plist-v1"), budget: memberLimit, compressionInspector: inspector))
        let tokenLimit = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 8,
            maximumNodes: 128, maximumStringBytes: 512, maximumArrayItems: 64,
            maximumMembers: 2, maximumTokens: 4, maximumWorkUnits: 384)
        XCTAssertThrowsError(try registry.parse(json, profile: profile("JSON", encoding: "UTF-8"),
            budget: tokenLimit, compressionInspector: inspector))
        XCTAssertThrowsError(try registry.parse(plist, profile: profile("PLIST", encoding: "UTF-8",
            id: "plist-v1"), budget: tokenLimit, compressionInspector: inspector))
    }
}
