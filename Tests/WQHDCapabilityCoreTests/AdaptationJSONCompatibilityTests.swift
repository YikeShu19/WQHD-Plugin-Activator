import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONCompatibilityTests: XCTestCase {
    func testLegacyDigestArgumentCannotReplaceComputedDigest() throws {
        let data = Data("{\"x\":1}".utf8)
        let budget = AdaptationResourceBudget(maximumBytes: 1024, maximumDepth: 8, maximumNodes: 32, maximumStringBytes: 256, maximumArrayItems: 32)
        let envelope = try AdaptationPackageEnvelopeParser(budget: budget).parse(data, digest: "forged")
        XCTAssertEqual(envelope.rawSHA256, AdaptationJSONSourceIdentity.digest(data))
    }
}