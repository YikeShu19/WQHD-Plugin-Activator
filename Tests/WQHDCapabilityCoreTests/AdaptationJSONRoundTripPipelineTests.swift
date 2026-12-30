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
}
