import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONCandidateWriterTests: XCTestCase {
    private let budget = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 32, maximumNodes: 256, maximumStringBytes: 1024, maximumArrayItems: 128)
    func testKnownReplacementPreservesUnknownMemberBytes() throws {
        let data = Data("{ \"known\" : 1, \"unknown\" : 2 }".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/known"])
        let before = try registry.unknownInventory(in: tree, data: data)
        let candidate = try AdaptationJSONCandidateWriter().write(data, tree: tree,
            replacements: ["/known": Data("3".utf8)], registry: registry)
        let afterTree = try AdaptationJSONScanner(budget: budget).scan(candidate).tree
        XCTAssertEqual(before, try registry.unknownInventory(in: afterTree, data: candidate))
        XCTAssertTrue(String(decoding: candidate, as: UTF8.self).contains("\"unknown\" : 2"))
    }
    func testInsertAndRemoveKnownMembers() throws {
        let data = Data("{\"known\":1}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/known", "/added"])
        let writer = AdaptationJSONCandidateWriter()
        let inserted = try writer.write(data, tree: tree,
            edits: [.insertMember(parentPointer: "", key: "added", rawJSON: Data("2".utf8))], registry: registry)
        XCTAssertEqual(try AdaptationJSONScanner(budget: budget).scan(inserted).tree.semanticProjection.objectValue?["added"], .number(2))
        let insertedTree = try AdaptationJSONScanner(budget: budget).scan(inserted).tree
        let removed = try writer.write(inserted, tree: insertedTree,
            edits: [.removeMember(pointer: "/known")], registry: registry)
        XCTAssertNil(try AdaptationJSONScanner(budget: budget).scan(removed).tree.semanticProjection.objectValue?["known"])
    }
    func testStableKeyArrayReorderPreservesElementBytes() throws {
        let data = Data("{\"items\":[{\"id\":\"a\",\"x\":1},{\"id\":\"b\",\"x\":2}]}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"],
            arrayPolicies: ["/items": .stableElementKey(memberName: "id")])
        let candidate = try AdaptationJSONCandidateWriter().write(data, tree: tree,
            edits: [.reorderArray(pointer: "/items", indices: [1,0])], registry: registry)
        XCTAssertEqual(try registry.arrayIdentities(at: "/items", in: AdaptationJSONScanner(budget: budget).scan(candidate).tree), .stableKeys(["s:62","s:61"]))
    }
    func testArrayElementInsertRemoveAndOpaquePolicyBoundary() throws {
        let data = Data("{\"items\":[1,2]}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"],
            arrayPolicies: ["/items": .positionScoped])
        let writer = AdaptationJSONCandidateWriter()
        let inserted = try writer.write(data, tree: tree,
            edits: [.insertArrayElement(pointer: "/items", index: 1, rawJSON: Data("3".utf8))],
            registry: registry)
        let insertedTree = try AdaptationJSONScanner(budget: budget).scan(inserted).tree
        XCTAssertEqual(insertedTree.semanticProjection.objectValue?["items"]?.arrayValue?.count, 3)
        let removed = try writer.write(inserted, tree: insertedTree,
            edits: [.removeArrayElement(pointer: "/items", index: 0)], registry: registry)
        XCTAssertEqual(try AdaptationJSONScanner(budget: budget).scan(removed).tree.semanticProjection.objectValue?["items"]?.arrayValue?.count, 2)
        let opaque = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"])
        XCTAssertThrowsError(try writer.write(data, tree: tree,
            edits: [.removeArrayElement(pointer: "/items", index: 0)], registry: opaque))
    }
    func testStaleSourceAndUnknownAncestorEditsAreRejected() throws {
        let data = Data("{\"unknown\":{\"known\":1}}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/unknown/known"])
        XCTAssertThrowsError(try AdaptationJSONCandidateWriter().preserveOriginal(Data("{}".utf8), tree: tree))
        XCTAssertThrowsError(try AdaptationJSONCandidateWriter().write(data, tree: tree,
            replacements: ["/unknown/known": Data("2".utf8)], registry: registry))
    }
}