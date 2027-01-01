import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONRoundTripPipelineTests: XCTestCase {
    private let budget = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 32, maximumNodes: 256, maximumStringBytes: 1024, maximumArrayItems: 128)
    func testUnchangedCandidateRescansWithSameIdentity() throws {
        let data = Data("{\"ok\":true}".utf8)
        let result = try AdaptationJSONRoundTripPipeline(scanner: .init(budget: budget)).verifyUnchanged(data)
        XCTAssertEqual(result.tree.source.sha256, AdaptationJSONSourceIdentity.digest(data))
    }
    func testEvidenceRequiresUnknownAndKnownProjectionPreservation() throws {
        let data = Data("{\"known\":1,\"unknown\":{\"raw\": 2}}".utf8)
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/known"],
            knownValueKinds: ["/known": .number])
        let result = try AdaptationJSONRoundTripPipeline(scanner: .init(budget: budget)).verify(data,
            replacements: ["/known": Data("3".utf8)], registry: registry)
        XCTAssertEqual(result.evidence.state, .verified)
        XCTAssertTrue(result.evidence.sourceReparsed)
        XCTAssertTrue(result.evidence.candidateReparsed)
        XCTAssertTrue(result.evidence.unknownBytesPreserved)
        XCTAssertTrue(result.evidence.knownProjectionPreserved)
        XCTAssertTrue(result.evidence.editedFieldsValidated)
    }
    func testStableArrayReorderKeepsUnknownMemberInventory() throws {
        let data = Data("{\"items\":[{\"id\":\"a\",\"extra\":1},{\"id\":\"b\",\"extra\":2}]}".utf8)
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"],
            arrayPolicies: ["/items": .stableElementKey(memberName: "id")])
        let result = try AdaptationJSONRoundTripPipeline(scanner: .init(budget: budget)).verify(data,
            edits: [.reorderArray(pointer: "/items", indices: [1,0])], registry: registry)
        XCTAssertEqual(result.evidence.state, .verified)
    }

    func testEditedKnownValueMustMatchDeclaredSchemaKind() throws {
        let data = Data("{\"known\":1}".utf8)
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/known"],
            knownValueKinds: ["/known": .number])
        XCTAssertThrowsError(try AdaptationJSONRoundTripPipeline(scanner: .init(budget: budget)).verify(data,
            replacements: ["/known": Data("\"not a number\"".utf8)], registry: registry))
    }

    func testInsertedArrayElementRequiresDeclaredKind() throws {
        let data = Data("{\"items\":[1]}".utf8)
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"],
            arrayPolicies: ["/items": .positionScoped],
            arrayElementKinds: ["/items": [.number]])
        let pipeline = AdaptationJSONRoundTripPipeline(scanner: .init(budget: budget))
        let accepted = try pipeline.verify(data,
            edits: [.insertArrayElement(pointer: "/items", index: 1, rawJSON: Data("2".utf8))],
            registry: registry)
        XCTAssertTrue(accepted.evidence.editedFieldsValidated)
        XCTAssertThrowsError(try pipeline.verify(data,
            edits: [.insertArrayElement(pointer: "/items", index: 1, rawJSON: Data("\"two\"".utf8))],
            registry: registry))
    }
    func testRequiredKnownMemberCannotBeRemoved() throws {
        let data = Data("{\"required\":1}".utf8)
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/required"],
            requiredJSONPointers: ["/required"])
        XCTAssertThrowsError(try AdaptationJSONRoundTripPipeline(scanner: .init(budget: budget)).verify(data,
            edits: [.removeMember(pointer: "/required")], registry: registry))
    }
    func testLegacyCodableEvidenceDecodesButCannotBeTrustedWithoutBindings() throws {
        let data = Data("{\"ok\":true}".utf8)
        let source = try AdaptationJSONScanner(budget: budget).scan(data).tree.source
        let legacy = Data("""
        {"state":"VERIFIED","sourceSHA256":"\(source.sha256)","candidateSHA256":"\(source.sha256)",
         "unknownInventorySHA256":"legacy-unknown","knownProjectionSHA256":"legacy-known",
         "sourceReparsed":true,"candidateReparsed":true,"profileMatched":true,
         "unknownBytesPreserved":true,"knownProjectionPreserved":true,"editedFieldsValidated":true}
        """.utf8)
        let decoded = try JSONDecoder().decode(AdaptationJSONRoundTripEvidence.self, from: legacy)
        XCTAssertEqual(decoded.state, .verified)
        XCTAssertFalse(decoded.validatesBinding(source: source, candidate: data,
            profileKey: nil, edits: []))
    }

    func testEvidenceBindsFullProfileTupleAndNormalizedEditManifestAcrossCodable() throws {
        let data = Data("{\"known\":1,\"other\":2,\"unknown\":3}".utf8)
        let profile = AdaptationJSONSchemaProfileKey(formatID: "fmt.test",
            parserProfileID: "json.strict", parserProfileVersion: "1",
            schemaVersion: "1.0", profileRevision: 7)
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/known", "/other"],
            profileKey: profile, knownValueKinds: ["/known": .number, "/other": .number])
        let edits: [AdaptationJSONCandidateEdit] = [
            .replaceValue(pointer: "/known", rawJSON: Data("4".utf8)),
            .replaceValue(pointer: "/other", rawJSON: Data("5".utf8))
        ]
        let source = try AdaptationJSONScanner(budget: budget).scan(data,
            profileID: profile.parserProfileID, profileVersion: profile.parserProfileVersion,
            formatID: profile.formatID, schemaVersion: profile.schemaVersion,
            profileRevision: profile.profileRevision).tree.source
        let result = try AdaptationJSONRoundTripPipeline(scanner: .init(budget: budget))
            .verify(data, edits: edits, registry: registry)
        XCTAssertTrue(result.evidence.validatesBinding(source: source, candidate: result.candidate,
            profileKey: profile, edits: edits))
        XCTAssertTrue(result.evidence.validatesBinding(source: source, candidate: result.candidate,
            profileKey: profile, edits: Array(edits.reversed())))
        let encoded = try JSONEncoder().encode(result.evidence)
        let decoded = try JSONDecoder().decode(AdaptationJSONRoundTripEvidence.self, from: encoded)
        XCTAssertEqual(decoded, result.evidence)
        XCTAssertTrue(decoded.validatesBinding(source: source, candidate: result.candidate,
            profileKey: profile, edits: edits))
        let wrongProfile = AdaptationJSONSchemaProfileKey(formatID: "fmt.test",
            parserProfileID: "json.strict", parserProfileVersion: "1",
            schemaVersion: "1.0", profileRevision: 8)
        XCTAssertFalse(decoded.validatesBinding(source: source, candidate: result.candidate,
            profileKey: wrongProfile, edits: edits))
        XCTAssertFalse(decoded.validatesBinding(source: source, candidate: result.candidate,
            profileKey: profile, edits: [.replaceValue(pointer: "/known", rawJSON: Data("6".utf8))]))
    }

    func testChangingStableElementKeyFailsWhenUnknownDescendantIdentityChanges() throws {
        let data = Data("{\"items\":[{\"id\":\"a\",\"unknown\":1}]}".utf8)
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items", "/items/0/id"],
            arrayPolicies: ["/items": .stableElementKey(memberName: "id")],
            knownValueKinds: ["/items/0/id": .string])
        XCTAssertThrowsError(try AdaptationJSONRoundTripPipeline(scanner: .init(budget: budget)).verify(data,
            replacements: ["/items/0/id": Data("\"b\"".utf8)], registry: registry))
    }

    func testEditedCandidateHasIndependentDigestAndEvidenceBinding() throws {
        let data = Data("{\"known\":1,\"unknown\":{\"n\":1.0}}".utf8)
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/known"],
            knownValueKinds: ["/known": .number])
        let result = try AdaptationJSONRoundTripPipeline(scanner: .init(budget: budget)).verify(
            data, replacements: ["/known": Data("2".utf8)], registry: registry)
        let source = try AdaptationJSONScanner(budget: budget).scan(data).tree.source
        let sourceDigest = AdaptationJSONSourceIdentity.digest(data)
        let candidateDigest = AdaptationJSONSourceIdentity.digest(result.candidate)
        XCTAssertNotEqual(sourceDigest, candidateDigest)
        XCTAssertEqual(result.evidence.sourceSHA256, sourceDigest)
        XCTAssertEqual(result.evidence.candidateSHA256, candidateDigest)
        XCTAssertTrue(String(decoding: result.candidate, as: UTF8.self).contains("\"n\":1.0"))
        XCTAssertTrue(result.evidence.unknownBytesPreserved)
        XCTAssertTrue(result.evidence.validatesBinding(source: source,
            candidate: result.candidate, profileKey: nil,
            edits: [.replaceValue(pointer: "/known", rawJSON: Data("2".utf8))]))
    }

}
