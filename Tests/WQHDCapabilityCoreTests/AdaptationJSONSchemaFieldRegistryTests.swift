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
        XCTAssertEqual(try stable.arrayIdentities(at: "/items", in: tree), .stableKeys(["a","b"]))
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
            .stableKeys(["9007199254740993", "9007199254740994"]))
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
}