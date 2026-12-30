import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONSchemaFieldRegistryTests: XCTestCase {
    func testMatchesFullJSONPointerRatherThanLeafName() {
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/features/0/revision"])
        XCTAssertTrue(registry.isKnown(pointer: "/features/0/revision"))
        XCTAssertFalse(registry.isKnown(pointer: "/features/1/revision"))
    }
}