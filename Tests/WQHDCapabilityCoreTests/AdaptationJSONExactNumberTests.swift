import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONExactNumberTests: XCTestCase {
    func testExactIntegerBoundaries() {
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("9007199254740993"), .integer(9_007_199_254_740_993))
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("9223372036854775807"), .integer(Int64.max))
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("-9223372036854775808"), .integer(Int64.min))
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("9223372036854775808"), .outOfRange)
        XCTAssertEqual(AdaptationJSONExactIntegerParser.uint64("18446744073709551615"), .value(UInt64.max))
        XCTAssertEqual(AdaptationJSONExactIntegerParser.uint64("18446744073709551616"), .outOfRange)
        XCTAssertEqual(AdaptationJSONExactIntegerParser.uint64("-1"), .outOfRange)
    }
    func testDecimalAndExponentExactness() {
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("1.0"), .integer(1))
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("1e0"), .integer(1))
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("10e-1"), .integer(1))
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("100e-2"), .integer(1))
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("1.25"), .notInteger)
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("1e-999999"), .notInteger)
        XCTAssertEqual(AdaptationJSONExactIntegerParser.uint64("1e-999999"), .notInteger)
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("0e-999999"), .integer(0))
        XCTAssertEqual(AdaptationJSONExactIntegerParser.uint64("0e-999999"), .value(0))
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("1e999999"), .outOfRange)
        XCTAssertEqual(AdaptationJSONExactIntegerParser.uint64("1e999999"), .outOfRange)
    }

    func testLongLexemesRemainExactWithoutDigitExpansion() {
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64(String(repeating: "9", count: 100_000)), .outOfRange)
        XCTAssertEqual(AdaptationJSONExactIntegerParser.int64("0." + String(repeating: "0", count: 10_000) + "1e10001"), .integer(1))
        XCTAssertEqual(AdaptationJSONExactIntegerParser.uint64("-0e999999"), .value(0))
    }
}