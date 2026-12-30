import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONConcurrencyTests: XCTestCase {
    func testConcurrentScansDoNotShareState() async {
        let budget = AdaptationResourceBudget(maximumBytes: 1024, maximumDepth: 8, maximumNodes: 32, maximumStringBytes: 256, maximumArrayItems: 32)
        let scanner = AdaptationJSONScanner(budget: budget)
        let inputs = (0..<32).map { Data("{\"value\":\($0)}".utf8) }
        let results = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for input in inputs { group.addTask { (try? scanner.scan(input)) != nil } }
            var values: [Bool] = []
            for await value in group { values.append(value) }
            return values
        }
        XCTAssertEqual(results.count, inputs.count)
        XCTAssertTrue(results.allSatisfy { $0 })
    }
}