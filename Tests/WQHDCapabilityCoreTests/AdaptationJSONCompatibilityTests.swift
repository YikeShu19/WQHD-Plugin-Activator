import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONCompatibilityTests: XCTestCase {
    func testLegacyDigestIsCheckedRatherThanTrusted() throws {
        let data = Data("{\"x\":1}".utf8)
        let budget = AdaptationResourceBudget(maximumBytes: 1024, maximumDepth: 8, maximumNodes: 32, maximumStringBytes: 256, maximumArrayItems: 32)
        let parser = AdaptationPackageEnvelopeParser(budget: budget)
        let envelope = try parser.parse(data, digest: AdaptationJSONSourceIdentity.digest(data))
        XCTAssertEqual(envelope.rawSHA256, AdaptationJSONSourceIdentity.digest(data))
        XCTAssertThrowsError(try parser.parse(data, digest: "forged"))
    }
    func testDetailedEnvelopeCarriesSingleScanTree() throws {
        let data = Data("{\"n\":9007199254740993}".utf8)
        let budget = AdaptationResourceBudget(maximumBytes: 1024, maximumDepth: 8, maximumNodes: 32, maximumStringBytes: 256, maximumArrayItems: 32)
        let result = try AdaptationPackageEnvelopeParser(budget: budget).parseDetailed(data)
        XCTAssertEqual(result.envelope.rawSyntaxTree, result.rawSyntaxTree)
        XCTAssertEqual(result.rawSyntaxTree.numberLexeme(at: "/n"), "9007199254740993")
    }
    func testOldSampleCodableDefaultsRemainUnknown() throws {
        let data = Data("{\"value\":{\"x\":1},\"rawBytes\":\"e30=\",\"readOnly\":true,\"unknownFieldPolicy\":\"PRESERVE_READ_ONLY\"}".utf8)
        let sample = try JSONDecoder().decode(AdaptationFormatSampleResult.self, from: data)
        XCTAssertEqual(sample.verificationState, .unknown)
        XCTAssertEqual(sample.roundTripState, .notTested)
        XCTAssertNil(sample.sourceIdentity)
    }
}