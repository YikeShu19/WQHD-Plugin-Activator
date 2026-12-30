import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONCandidateWriterTests: XCTestCase {
    func testKnownReplacementPreservesUnknownMemberBytes() throws {
        let data = Data("{ \"known\" : 1, \"unknown\" : 2 }".utf8)
        let budget = AdaptationResourceBudget(maximumBytes: 1024, maximumDepth: 8, maximumNodes: 32, maximumStringBytes: 256, maximumArrayItems: 32)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/known"])
        let before = try registry.unknownInventory(in: tree, data: data)
        let candidate = try AdaptationJSONCandidateWriter().write(data, tree: tree,
            replacements: ["/known": Data("3".utf8)], registry: registry)
        let afterTree = try AdaptationJSONScanner(budget: budget).scan(candidate).tree
        XCTAssertEqual(before, try registry.unknownInventory(in: afterTree, data: candidate))
        XCTAssertTrue(String(decoding: candidate, as: UTF8.self).contains("\"unknown\" : 2"))
    }
    func testOriginalBytesAreBoundToScannerIdentity() throws {
        let data = Data("{ \"unknown\" : 1 }".utf8)
        let budget = AdaptationResourceBudget(maximumBytes: 1024, maximumDepth: 8, maximumNodes: 32, maximumStringBytes: 256, maximumArrayItems: 32)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        XCTAssertEqual(try AdaptationJSONCandidateWriter().preserveOriginal(data, tree: tree), data)
        XCTAssertThrowsError(try AdaptationJSONCandidateWriter().preserveOriginal(Data("{}".utf8), tree: tree))
    }
}