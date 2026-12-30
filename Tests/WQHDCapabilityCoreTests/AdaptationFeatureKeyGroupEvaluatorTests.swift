import XCTest
@testable import WQHDCapabilityCore

final class AdaptationFeatureKeyGroupEvaluatorTests: XCTestCase {
    private func key(_ id: String, role: AdaptationKeyRole = .required,
                     presence: AdaptationPresenceSemantics = .absentIsInvalid,
                     values: [AdaptationJSONValue] = [.bool(false), .bool(true)]) -> AdaptationFeatureKeyDefinition {
        AdaptationFeatureKeyDefinition(keyID: id, role: role, valueType: "boolean",
            allowedValues: values, presenceSemantics: presence, writePolicy: .forbidden)
    }

    private func evaluate(_ keys: [AdaptationFeatureKeyDefinition],
                          states: [String: AdaptationObservedKeyState],
                          requires: [String] = [], conflictsWith: [String] = [],
                          active: Set<String>? = nil) -> AdaptationFeatureKeyGroupResult {
        let feature = AdaptationFeatureGraphDefinition(featureID: "feature.synthetic", keys: keys,
            requires: requires, conflictsWith: conflictsWith)
        return AdaptationFeatureKeyGroupEvaluator().evaluate(feature,
            snapshot: AdaptationFeatureKeySnapshot(states: states), activeFeatureIDs: active)
    }

    func testAllRequiredKeysPresentAndValidPass() {
        let result = evaluate([key("a"), key("b")], states: ["a": .present(.bool(true)), "b": .present(.bool(false))])
        XCTAssertEqual(result.status, .pass)
    }

    func testOneMissingRequiredKeyBlocksGroup() {
        let result = evaluate([key("a"), key("b")], states: ["a": .present(.bool(true)), "b": .absent])
        XCTAssertEqual(result.status, .blocked)
        XCTAssertEqual(result.missingRequiredKeyIDs, ["b"])
    }

    func testMultipleMissingRequiredKeysAreAllReported() {
        let result = evaluate([key("a"), key("b"), key("c")], states: ["a": .absent, "b": .absent, "c": .present(.bool(true))])
        XCTAssertEqual(result.status, .blocked)
        XCTAssertEqual(result.missingRequiredKeyIDs, ["a", "b"])
    }

    func testOptionalAbsentWithConfirmedDisabledSemanticsDoesNotBlock() {
        let optional = key("optional", role: .optional, presence: .absentIsDisabled)
        let result = evaluate([key("required"), optional],
            states: ["required": .present(.bool(true)), "optional": .absent])
        XCTAssertEqual(result.status, .pass)
    }

    func testMissingDependencyKeyBlocksGroup() {
        let result = evaluate([key("dependency", role: .dependency)], states: ["dependency": .absent])
        XCTAssertEqual(result.status, .blocked)
        XCTAssertEqual(result.missingDependencyKeyIDs, ["dependency"])
    }

    func testDependencyValueOutsideAllowedValuesBlocksGroup() {
        let dependency = key("dependency", role: .dependency, values: [.bool(true)])
        let result = evaluate([dependency], states: ["dependency": .present(.bool(false))])
        XCTAssertEqual(result.status, .blocked)
        XCTAssertEqual(result.invalidKeyIDs, ["dependency"])
    }

    func testConflictKeyEnabledProducesConflict() {
        let conflict = key("conflict", role: .conflict)
        let result = evaluate([key("required"), conflict],
            states: ["required": .present(.bool(true)), "conflict": .present(.bool(true))])
        XCTAssertEqual(result.status, .conflict)
        XCTAssertEqual(result.conflictingKeyIDs, ["conflict"])
    }

    func testConflictKeyOutsideAllowedValuesBlocksGroup() {
        let conflict = key("conflict", role: .conflict, values: [.bool(false)])
        let result = evaluate([key("required"), conflict],
            states: ["required": .present(.bool(true)), "conflict": .present(.bool(true))])
        XCTAssertEqual(result.status, .blocked)
        XCTAssertEqual(result.invalidKeyIDs, ["conflict"])
    }

    func testInactiveMutuallyExclusiveFeatureDoesNotBlock() {
        let result = evaluate([key("required")], states: ["required": .present(.bool(true))],
            conflictsWith: ["other.feature"], active: ["feature.synthetic"])
        XCTAssertEqual(result.status, .pass)
    }

    func testActiveMutuallyExclusiveFeatureConflicts() {
        let result = evaluate([key("required")], states: ["required": .present(.bool(true))],
            conflictsWith: ["other.feature"], active: ["feature.synthetic", "other.feature"])
        XCTAssertEqual(result.status, .conflict)
        XCTAssertEqual(result.conflictingFeatureIDs, ["other.feature"])
    }

    func testAnyInvalidKeyBlocksEntireGroupWithoutPartialPass() {
        let result = evaluate([key("valid"), key("invalid")],
            states: ["valid": .present(.bool(true)), "invalid": .present(.string("wrong-type"))])
        XCTAssertEqual(result.status, .blocked)
        XCTAssertEqual(result.invalidKeyIDs, ["invalid"])
    }
}
