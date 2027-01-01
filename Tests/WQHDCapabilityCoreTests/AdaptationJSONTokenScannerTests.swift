import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONTokenScannerTests: XCTestCase {
    private let budget = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 32, maximumNodes: 256, maximumStringBytes: 1024, maximumArrayItems: 128)
    func testStrictScanProducesByteBoundNodesAndMembers() throws {
        let data = Data("{\"a\":[1,true],\"nested\":{\"b\":2}}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        XCTAssertEqual(tree.rootNodeID, 0)
        XCTAssertEqual(tree.source.byteCount, data.count)
        XCTAssertEqual(tree.members.first?.decodedName, "a")
        XCTAssertEqual(tree.members.first?.colonSpan.count, 1)
        XCTAssertEqual(tree.members.first?.valueSpan, tree.node(id: tree.members.first!.valueNodeID)?.span)
        XCTAssertEqual(tree.members.map(\.decodedName), ["a", "nested", "b"])
        XCTAssertTrue(tree.members.allSatisfy { member in
            tree.node(id: member.valueNodeID)?.span == member.valueSpan
        })
        XCTAssertEqual(tree.numberLexeme(at: "/nested/b"), "2")
        XCTAssertEqual(tree.numberLexeme(at: "/a/0"), "1")
        XCTAssertTrue(tree.nodes.allSatisfy { $0.span.upperBound <= data.count })
        XCTAssertNoThrow(try tree.validateInvariants(data: data))
        XCTAssertThrowsError(try tree.validateInvariants(data: Data("{}".utf8)))
    }
    func testRejectsLeadingZeroAndDuplicateDecodedKeys() {
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(Data("{\"n\":01}".utf8)))
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(Data("{\"a\":1,\"\\u0061\":2}".utf8)))
    }
    func testRejectsMalformedNumberAndTrailingComma() {
        for source in ["[1.]", "[1e]", "[+1]", "[01]", "[1,]", "{\"x\":1,}"] {
            XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(Data(source.utf8)), source)
        }
    }
    func testRejectsInvalidSurrogatesAndBOM() throws {
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(Data("\"\\uD800\"".utf8)))
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(Data("\"\\uDC00\"".utf8)))
        let paired = try AdaptationJSONScanner(budget: budget).scan(Data("\"\\uD83D\\uDE00\"".utf8))
        XCTAssertEqual(paired.tree.semanticProjection.stringValue, "😀")
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(Data([0xEF,0xBB,0xBF,0x7B,0x7D])))
    }
    func testOnlyJSONWhitespaceIsAccepted() {
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(Data("[1,\u{000B}2]".utf8)))
    }
    func testValidHugeFiniteProjectionBoundaryIsFailClosed() {
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(Data("[1e400]".utf8)))
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(Data("[1e-400]".utf8)))
        XCTAssertNoThrow(try AdaptationJSONScanner(budget: budget).scan(Data("[0e-400]".utf8)))
    }

    func testIncrementalDepthNodeStringAndContainerBudgets() {
        let depth = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 1, maximumNodes: 20, maximumStringBytes: 100, maximumArrayItems: 10)
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: depth).scan(Data("{\"a\":{\"b\":1}}".utf8)))
        let nodes = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 10, maximumNodes: 2, maximumStringBytes: 100, maximumArrayItems: 10)
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: nodes).scan(Data("[1,2]".utf8)))
        let strings = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 10, maximumNodes: 20, maximumStringBytes: 2, maximumArrayItems: 10)
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: strings).scan(Data("\"abc\"".utf8)))
        let items = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 10, maximumNodes: 20, maximumStringBytes: 100, maximumArrayItems: 1)
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: items).scan(Data("[1,2]".utf8)))
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: items).scan(Data("{\"a\":1,\"b\":2}".utf8)))
    }
    func testValidateInvariantsRejectsDuplicateArrayChildIDs() throws {
        let data = Data("{\"items\":[1,2]}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        var nodes = tree.nodes
        let arrayIndex = try XCTUnwrap(nodes.firstIndex { $0.kind == .array })
        let array = nodes[arrayIndex]
        XCTAssertEqual(array.childIDs.count, 2)
        nodes[arrayIndex] = AdaptationJSONRawNode(id: array.id, kind: array.kind,
            span: array.span, pointer: array.pointer, numberLexeme: array.numberLexeme,
            childIDs: [array.childIDs[0], array.childIDs[0]])
        let damaged = AdaptationJSONRawSyntaxTree(source: tree.source, nodes: nodes,
            members: tree.members, rootNodeID: tree.rootNodeID,
            semanticProjection: tree.semanticProjection)
        XCTAssertThrowsError(try damaged.validateInvariants(data: data))
    }

    func testLegacyBudgetInitializerDerivesLimitsAndSaturatesOverflow() {
        let budget = AdaptationResourceBudget(maximumBytes: 1024, maximumDepth: 64,
            maximumNodes: 100, maximumStringBytes: 256, maximumArrayItems: 20)
        XCTAssertTrue(budget.isValid)
        XCTAssertEqual(budget.maximumMembers, 20)
        XCTAssertEqual(budget.maximumTokens, 1024)
        XCTAssertEqual(budget.maximumWorkUnits, 1144)
        let huge = AdaptationResourceBudget(maximumBytes: Int.max, maximumDepth: 64,
            maximumNodes: Int.max, maximumStringBytes: Int.max, maximumArrayItems: Int.max)
        XCTAssertEqual(huge.maximumWorkUnits, Int.max)
        XCTAssertTrue(huge.isValid)
    }

    func testExplicitBudgetRelationshipsAreValidated() {
        XCTAssertFalse(AdaptationResourceBudget(maximumBytes: 100, maximumDepth: 8,
            maximumNodes: 10, maximumStringBytes: 20, maximumArrayItems: 5,
            maximumMembers: 6, maximumTokens: 100, maximumWorkUnits: 30).isValid)
        XCTAssertFalse(AdaptationResourceBudget(maximumBytes: 100, maximumDepth: 8,
            maximumNodes: 10, maximumStringBytes: 20, maximumArrayItems: 5,
            maximumMembers: 5, maximumTokens: 101, maximumWorkUnits: 30).isValid)
        XCTAssertFalse(AdaptationResourceBudget(maximumBytes: 100, maximumDepth: 8,
            maximumNodes: 10, maximumStringBytes: 20, maximumArrayItems: 5,
            maximumMembers: 5, maximumTokens: 100, maximumWorkUnits: 0).isValid)
    }

    func testTokenMemberAndWorkBudgetsHaveExactBoundaries() throws {
        let data = Data("{\"a\":1}".utf8)
        let exact = AdaptationResourceBudget(maximumBytes: data.count, maximumDepth: 1,
            maximumNodes: 2, maximumStringBytes: 8, maximumArrayItems: 2,
            maximumMembers: 1, maximumTokens: 3, maximumWorkUnits: 4)
        XCTAssertNoThrow(try AdaptationJSONScanner(budget: exact).scan(data))
        let tokenLimit = AdaptationResourceBudget(maximumBytes: data.count, maximumDepth: 1,
            maximumNodes: 2, maximumStringBytes: 8, maximumArrayItems: 2,
            maximumMembers: 1, maximumTokens: 2, maximumWorkUnits: 4)
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: tokenLimit).scan(data))
        let memberLimit = AdaptationResourceBudget(maximumBytes: 64, maximumDepth: 1,
            maximumNodes: 3, maximumStringBytes: 8, maximumArrayItems: 2,
            maximumMembers: 1, maximumTokens: 5, maximumWorkUnits: 7)
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: memberLimit).scan(Data("{\"a\":1,\"b\":2}".utf8)))
        let workLimit = AdaptationResourceBudget(maximumBytes: data.count, maximumDepth: 1,
            maximumNodes: 2, maximumStringBytes: 8, maximumArrayItems: 2,
            maximumMembers: 1, maximumTokens: 3, maximumWorkUnits: 3)
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: workLimit).scan(data))
    }

    func testDepthBoundaryAllowsSixtyFourAndRejectsSixtyFive() throws {
        let accepted = Data((String(repeating: "[", count: 64) + "0" + String(repeating: "]", count: 64)).utf8)
        let rejected = Data((String(repeating: "[", count: 65) + "0" + String(repeating: "]", count: 65)).utf8)
        let budget = AdaptationResourceBudget(maximumBytes: 1024, maximumDepth: 64,
            maximumNodes: 256, maximumStringBytes: 32, maximumArrayItems: 2)
        XCTAssertNoThrow(try AdaptationJSONScanner(budget: budget).scan(accepted))
        XCTAssertThrowsError(try AdaptationJSONScanner(budget: budget).scan(rejected))
    }

    func testNumberLexemesAndDigestsRemainDistinctIncludingNegativeZero() throws {
        let lexemes = ["0", "-0", "1", "1.0", "1e0"]
        var digests = Set<String>()
        for lexeme in lexemes {
            let data = Data("{\"n\":\(lexeme)}".utf8)
            let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
            XCTAssertEqual(tree.numberLexeme(at: "/n"), lexeme)
            XCTAssertNoThrow(try tree.validateInvariants(data: data))
            digests.insert(tree.source.sha256)
            if lexeme == "-0" {
                guard case .number(let value)? = tree.semanticProjection.objectValue?["n"] else {
                    return XCTFail("Expected numeric legacy projection")
                }
                XCTAssertEqual(value, 0)
                XCTAssertEqual(value.sign, .minus)
            }
        }
        XCTAssertEqual(digests.count, lexemes.count)
    }

}
