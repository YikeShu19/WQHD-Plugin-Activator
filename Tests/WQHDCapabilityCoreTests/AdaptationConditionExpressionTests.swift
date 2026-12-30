import XCTest
@testable import WQHDCapabilityCore

final class AdaptationConditionExpressionTests: XCTestCase {
    private func comparison(_ op: String = "eq", key: String = "k", value: AdaptationJSONValue = .bool(true)) -> AdaptationJSONValue {
        .object([op: .object(["key": .string(key), "value": value])])
    }
    func testWhitelistedComparisonParsesAndEvaluates() {
        let expression = AdaptationConditionExpression.decode(comparison())
        XCTAssertNotNil(expression)
        XCTAssertEqual(AdaptationConditionEvaluator().evaluate(expression!, observations: ["k": .present(.bool(true))]), .pass)
    }
    func testUnknownObservationPropagatesUnknown() {
        let expression = AdaptationConditionExpression.decode(comparison())
        XCTAssertEqual(AdaptationConditionEvaluator().evaluate(expression!, observations: [:]), .unknown)
    }
    func testAndShortCircuitsKnownFailureOverUnknown() {
        let value = AdaptationJSONValue.object(["and": .object(["items": .array([
            comparison("eq", value: .bool(false)), comparison("eq", key: "missing")
        ])])])
        let expression = AdaptationConditionExpression.decode(value)!
        XCTAssertEqual(AdaptationConditionEvaluator().evaluate(expression, observations: ["k": .present(.bool(true))]), .fail)
    }
    func testOrPassesWhenAnyBranchPasses() {
        let value = AdaptationJSONValue.object(["or": .object(["items": .array([
            comparison("eq", value: .bool(false)), comparison()
        ])])])
        let expression = AdaptationConditionExpression.decode(value)!
        XCTAssertEqual(AdaptationConditionEvaluator().evaluate(expression, observations: ["k": .present(.bool(true))]), .pass)
    }
    func testUnknownOperatorAndExtraFieldsAreRejected() {
        XCTAssertNil(AdaptationConditionExpression.decode(.object(["script": .string("run()")])))
        XCTAssertNil(AdaptationConditionExpression.decode(.object(["eq": .object(["key": .string("k"), "value": .bool(true), "call": .string("x")])])))
    }
    func testDepthAndNodeBudgetsAreEnforced() {
        let value = AdaptationJSONValue.object(["not": .object(["item": .object(["not": .object(["item": comparison()])])])])
        XCTAssertNil(AdaptationConditionExpression.decode(value, maximumDepth: 1))
    }
    func testNumericComparisonRequiresNumbers() {
        XCTAssertNil(AdaptationConditionExpression.decode(comparison("gt", value: .string("2"))))
        let expression = AdaptationConditionExpression.decode(comparison("gte", value: .number(2)))!
        XCTAssertEqual(AdaptationConditionEvaluator().evaluate(expression, observations: ["k": .present(.number(2))]), .pass)
    }
    func testNotPreservesUnknown() {
        let value = AdaptationJSONValue.object(["not": .object(["item": comparison("eq", key: "missing")])])
        let expression = AdaptationConditionExpression.decode(value)!
        XCTAssertEqual(AdaptationConditionEvaluator().evaluate(expression, observations: [:]), .unknown)
    }
}
