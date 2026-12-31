import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONSchemaFieldRegistryTests: XCTestCase {
    private let budget = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 32, maximumNodes: 256, maximumStringBytes: 1024, maximumArrayItems: 128)
    func testMatchesFullJSONPointerRatherThanLeafName() {
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/features/0/revision"])
        XCTAssertTrue(registry.isKnown(pointer: "/features/0/revision"))
        XCTAssertFalse(registry.isKnown(pointer: "/features/1/revision"))
    }
    func testUnknownParentIsInventoriedOnceAsOpaqueRawMember() throws {
        let data = Data("{\"unknown\":{\"a\":1,\"b\":2}}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let inventory = try AdaptationJSONSchemaFieldRegistry(knownJSONPointers: []).unknownInventory(in: tree, data: data)
        XCTAssertEqual(inventory.count, 1)
        XCTAssertEqual(inventory[0].pointer, "/unknown")
        XCTAssertEqual(String(decoding: inventory[0].rawMemberBytes, as: UTF8.self), "\"unknown\":{\"a\":1,\"b\":2}")
    }
    func testProfileTupleMismatchIsRejected() throws {
        let data = Data("{\"x\":1}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data, profileID: "p", profileVersion: "1",
            formatID: "f", schemaVersion: "s", profileRevision: 2).tree
        let key = AdaptationJSONSchemaProfileKey(formatID: "f", parserProfileID: "p",
            parserProfileVersion: "1", schemaVersion: "s", profileRevision: 2)
        XCTAssertNoThrow(try AdaptationJSONSchemaFieldRegistry(knownJSONPointers: [], profileKey: key).unknownInventory(in: tree, data: data))
        let wrong = AdaptationJSONSchemaProfileKey(formatID: "f", parserProfileID: "p",
            parserProfileVersion: "1", schemaVersion: "other", profileRevision: 2)
        XCTAssertThrowsError(try AdaptationJSONSchemaFieldRegistry(knownJSONPointers: [], profileKey: wrong).unknownInventory(in: tree, data: data))
    }
    func testStableAndPositionScopedArrayIdentities() throws {
        let data = Data("{\"items\":[{\"id\":\"a\"},{\"id\":\"b\"}]}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let stable = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"],
            arrayPolicies: ["/items": .stableElementKey(memberName: "id")])
        XCTAssertEqual(try stable.arrayIdentities(at: "/items", in: tree), .stableKeys(["s:61","s:62"]))
        let positional = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"],
            arrayPolicies: ["/items": .positionScoped])
        guard case .positions(let before) = try positional.arrayIdentities(at: "/items", in: tree) else {
            return XCTFail("Expected position-scoped identities")
        }
        let changed = try AdaptationJSONScanner(budget: budget).scan(Data("{\"items\":[{\"id\":\"b\"},{\"id\":\"a\"}]}".utf8)).tree
        guard case .positions(let after) = try positional.arrayIdentities(at: "/items", in: changed) else {
            return XCTFail("Expected position-scoped identities")
        }
        XCTAssertNotEqual(before, after)
    }
    func testNumericStableKeysUseRawNumberLexemes() throws {
        let data = Data("{\"items\":[{\"id\":9007199254740993},{\"id\":9007199254740994}]}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"],
            arrayPolicies: ["/items": .stableElementKey(memberName: "id")])
        XCTAssertEqual(try registry.arrayIdentities(at: "/items", in: tree),
            .stableKeys(["n:9007199254740993", "n:9007199254740994"]))
    }
    func testDuplicateStableKeysFailClosedAndDefaultArrayIsOpaque() throws {
        let duplicate = Data("{\"items\":[{\"id\":\"a\"},{\"id\":\"a\"}]}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(duplicate).tree
        let stable = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"],
            arrayPolicies: ["/items": .stableElementKey(memberName: "id")])
        XCTAssertThrowsError(try stable.arrayIdentities(at: "/items", in: tree))
        let missing = Data("{\"items\":[{\"other\":\"a\"}]}".utf8)
        let missingTree = try AdaptationJSONScanner(budget: budget).scan(missing).tree
        XCTAssertThrowsError(try stable.arrayIdentities(at: "/items", in: missingTree))
        let empty = Data("{\"items\":[{\"id\":\"\"}]}".utf8)
        let emptyTree = try AdaptationJSONScanner(budget: budget).scan(empty).tree
        XCTAssertThrowsError(try stable.arrayIdentities(at: "/items", in: emptyTree))
        let opaque = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"])
        XCTAssertEqual(try opaque.arrayIdentities(at: "/items", in: tree), .opaque)
    }
    func testStableKeysAreTypeTaggedAndUnicodeByteExact() throws {
        let mixed = Data("{\"items\":[{\"id\":\"1\"},{\"id\":1}]}".utf8)
        let mixedTree = try AdaptationJSONScanner(budget: budget).scan(mixed).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"],
            arrayPolicies: ["/items": .stableElementKey(memberName: "id")])
        XCTAssertEqual(try registry.arrayIdentities(at: "/items", in: mixedTree), .stableKeys(["s:31", "n:1"]))
        let unicode = Data("{\"items\":[{\"id\":\"\\u00e9\"},{\"id\":\"e\\u0301\"}]}".utf8)
        let unicodeTree = try AdaptationJSONScanner(budget: budget).scan(unicode).tree
        guard case .stableKeys(let keys) = try registry.arrayIdentities(at: "/items", in: unicodeTree) else {
            return XCTFail("Expected stable keys")
        }
        XCTAssertEqual(keys, ["s:c3a9", "s:65cc81"])
    }

    func testEquivalentEscapedStringKeysAreDuplicatesAndInvalidKindsFailClosed() throws {
        let duplicate = Data("{\"items\":[{\"id\":\"a\"},{\"id\":\"\\u0061\"}]}".utf8)
        let duplicateTree = try AdaptationJSONScanner(budget: budget).scan(duplicate).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"],
            arrayPolicies: ["/items": .stableElementKey(memberName: "id")])
        XCTAssertThrowsError(try registry.arrayIdentities(at: "/items", in: duplicateTree))
        for raw in ["true", "null", "{}", "[]"] {
            let data = Data("{\"items\":[{\"id\":\(raw)}]}".utf8)
            let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
            XCTAssertThrowsError(try registry.arrayIdentities(at: "/items", in: tree))
        }
    }

    func testNestedStableArrayUnknownPathsIncludeParentIdentity() throws {
        let data = Data("{\"items\":[{\"id\":\"a\",\"children\":[{\"id\":\"x\",\"extra\":1}]}]}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: [
            "/items", "/items/0/id", "/items/0/children", "/items/0/children/0/id"
        ], arrayPolicies: [
            "/items": .stableElementKey(memberName: "id"),
            "/items/0/children": .stableElementKey(memberName: "id")
        ])
        let inventory = try registry.unknownInventory(in: tree, data: data)
        XCTAssertEqual(inventory.map(\.pointer), ["/items/@s:61/children/@s:78/extra"])
    }

    func testOpaqueNestedArrayInventoryDoesNotLeakDescendants() throws {
        let data = Data("{\"known\":{\"opaque\":[{\"secret\":1}]}}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/known"],
            arrayPolicies: ["/known/opaque": .opaqueArray])
        let inventory = try registry.unknownInventory(in: tree, data: data)
        XCTAssertEqual(inventory.count, 1)
        XCTAssertEqual(inventory[0].pointer, "/known/opaque")
    }

    func testOpaqueArrayInsideStableElementIsInventoriedAsOneOpaqueMember() throws {
        let data = Data("{\"items\":[{\"id\":\"a\",\"opaque\":[{\"secret\":1}]}]}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items", "/items/0/id"],
            arrayPolicies: ["/items": .stableElementKey(memberName: "id"),
                            "/items/0/opaque": .opaqueArray])
        let inventory = try registry.unknownInventory(in: tree, data: data)
        XCTAssertEqual(inventory.count, 1)
        XCTAssertEqual(inventory[0].pointer, "/items/@s:61/opaque")
    }

    func testOpaqueArrayWriterRejectsInsertRemoveAndReorder() throws {
        let data = Data("{\"items\":[1,2]}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"])
        let writer = AdaptationJSONCandidateWriter()
        XCTAssertThrowsError(try writer.write(data, tree: tree,
            edits: [.insertArrayElement(pointer: "/items", index: 1, rawJSON: Data("3".utf8))], registry: registry))
        XCTAssertThrowsError(try writer.write(data, tree: tree,
            edits: [.removeArrayElement(pointer: "/items", index: 0)], registry: registry))
        XCTAssertThrowsError(try writer.write(data, tree: tree,
            edits: [.reorderArray(pointer: "/items", indices: [1, 0])], registry: registry))
    }
}