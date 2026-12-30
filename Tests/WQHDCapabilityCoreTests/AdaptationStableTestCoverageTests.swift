import XCTest
@testable import WQHDCapabilityCore

final class AdaptationStableTestCoverageTests: XCTestCase {
    func testAll237StableSpecificationIDsAreMappedExactlyOnce() {
        let entries = AdaptationStableTestCoverage.entries
        XCTAssertEqual(entries.count, 237)
        XCTAssertEqual(Set(entries.map(\.testID)).count, 237)
        XCTAssertEqual(AdaptationStableTestCoverage.p3_5OwnedEntries.count, 194)
        XCTAssertEqual(entries.filter { !$0.p3_5Owned }.count, 43)
    }
    func testStableIDFamilyCountsMatchTheApprovedSpecification() {
        let expected = ["ADP-ID":24,"ADP-GRP":30,"ADP-FMT":30,"ADP-EVD":24,
            "ADP-LC":30,"ADP-RST":18,"ADP-RMT":36,"ADP-ISO":25,"ADP-UNK":20]
        for (family,count) in expected {
            XCTAssertEqual(AdaptationStableTestCoverage.entries.filter {
                $0.testID.hasPrefix(family+"-")
            }.count, count, family)
        }
    }
    func testDirectUnitCoverageReferencesAreExplicitAndBounded() {
        let direct = AdaptationStableTestCoverage.entries.filter { $0.unitCoverage == "DIRECT_UNIT" }
        XCTAssertEqual(direct.count, 116)
        XCTAssertEqual(Set(direct.compactMap(\.testMethodReference)).count, 103)
        XCTAssertTrue(direct.allSatisfy { !($0.testMethodReference ?? "").isEmpty })
        XCTAssertTrue(AdaptationStableTestCoverage.entries.filter { $0.unitCoverage == "NOT_ASSERTED" }
            .allSatisfy { $0.testMethodReference == nil })
    }
}
