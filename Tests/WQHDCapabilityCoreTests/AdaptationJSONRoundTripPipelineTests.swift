import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONRoundTripPipelineTests: XCTestCase {
    func testUnchangedCandidateRescansWithSameIdentity() throws {
        let budget = AdaptationResourceBudget(maximumBytes: 1024, maximumDepth: 8, maximumNodes: 32, maximumStringBytes: 256, maximumArrayItems: 32)
        let data = Data("{\"ok\":true}".utf8)
        let result = try AdaptationJSONRoundTripPipeline(scanner: .init(budget: budget)).verifyUnchanged(data)
        XCTAssertEqual(result.tree.source.sha256, AdaptationJSONSourceIdentity.digest(data))
    }
}