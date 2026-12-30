import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONSHA256Tests: XCTestCase {
    func testStandardVectors() {
        XCTAssertEqual(AdaptationJSONSourceIdentity.digest(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(AdaptationJSONSourceIdentity.digest(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
    func testDigestBindsRawBytes() {
        XCTAssertNotEqual(AdaptationJSONSourceIdentity.digest(Data("{}".utf8)),
                          AdaptationJSONSourceIdentity.digest(Data("{ }".utf8)))
    }
    func testSourceIdentityBindsProfileTuple() {
        let data = Data("{}".utf8)
        let identity = AdaptationJSONSourceIdentity(data: data, profileID: "p", profileVersion: "2",
            formatID: "f", schemaVersion: "s", profileRevision: 3)
        XCTAssertEqual(identity.byteCount, data.count)
        XCTAssertEqual(identity.profileID, "p")
        XCTAssertEqual(identity.formatID, "f")
        XCTAssertEqual(identity.schemaVersion, "s")
        XCTAssertEqual(identity.profileRevision, 3)
        XCTAssertTrue(identity.matches(data))
    }
}