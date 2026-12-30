import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONTokenScannerTests: XCTestCase {
    private let budget = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 32, maximumNodes: 256, maximumStringBytes: 1024, maximumArrayItems: 128)
    func testStrictScanProducesByteBoundNodesAndMembers() throws {
        let data = Data("{\"a\":[1,true]}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        XCTAssertEqual(tree.rootNodeID, 0)
        XCTAssertEqual(tree.source.byteCount, data.count)
        XCTAssertEqual(tree.members.first?.decodedName, "a")
        XCTAssertEqual(tree.numberLexeme(at: "/a/0"), "1")
        XCTAssertTrue(tree.nodes.allSatisfy { $0.span.upperBound <= data.count })
    }
    func testRejectsLeadingZeroAndDuplicateDecodedKeys() {
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(Data("{\"n\":01}".utf8)))
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(Data("{\"a\":1,\"\\u0061\":2}".utf8)))
    }
}