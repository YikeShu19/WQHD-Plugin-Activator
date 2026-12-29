import XCTest
@testable import WQHDCapabilityCore

final class AdaptationFeatureGraphBoundaryTests: XCTestCase {
    private func key(_ id: String, path: String? = nil) -> AdaptationFeatureKeyDefinition {
        AdaptationFeatureKeyDefinition(
            keyID: id,
            keyPath: path ?? "synthetic."+id,
            role: .required,
            valueType: "boolean",
            allowedValues: [.bool(false), .bool(true)],
            presenceSemantics: .absentIsInvalid,
            writePolicy: .forbidden
        )
    }

    func testDuplicateFeatureIdentifiersFailClosed() {
        let first = AdaptationFeatureGraphDefinition(featureID: "same", keys: [key("a")])
        let second = AdaptationFeatureGraphDefinition(featureID: "same", keys: [key("b")])
        let result = AdaptationFeatureGraphValidator().validate([first, second])
        XCTAssertEqual(result.status, .fail)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-SCH-008" })
    }

    func testDuplicateKeyIdentifiersWithinFeatureFailClosed() {
        let graph = AdaptationFeatureGraphDefinition(featureID: "f", keys: [key("same", path: "p.a"), key("same", path: "p.b")])
        let result = AdaptationFeatureGraphValidator().validate([graph])
        XCTAssertEqual(result.status, .fail)
        XCTAssertEqual(result.issues.filter { $0.code == "WQADP-GRP-009" }.count, 1)
    }

    func testDuplicateKeyPathsWithinFeatureFailClosed() {
        let graph = AdaptationFeatureGraphDefinition(featureID: "f", keys: [key("a", path: "p.same"), key("b", path: "p.same")])
        let result = AdaptationFeatureGraphValidator().validate([graph])
        XCTAssertEqual(result.status, .fail)
        XCTAssertEqual(result.issues.filter { $0.code == "WQADP-GRP-009" }.count, 1)
    }

    func testSupersedesCycleIsRejectedIndependentlyOfRequiresCycle() {
        let a = AdaptationFeatureGraphDefinition(featureID: "a", keys: [], supersedes: ["b"])
        let b = AdaptationFeatureGraphDefinition(featureID: "b", keys: [], supersedes: ["a"])
        let result = AdaptationFeatureGraphValidator().validate([a, b])
        XCTAssertEqual(result.status, .fail)
        XCTAssertTrue(result.issues.contains { $0.code == "WQADP-GRP-015" })
        XCTAssertFalse(result.issues.contains { $0.code == "WQADP-GRP-004" })
    }
}
