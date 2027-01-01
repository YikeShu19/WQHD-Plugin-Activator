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

    func testFixedProjectFixtureAndRawJSONRepresentationMatrix() {
        let fixtures: [(String, String)] = [
            ("{\"a\":1,\"b\":2}", "43258cff783fe7036d8a43033f830adfc60ec037382473548ac742b888292777"),
            ("{ \"a\":1,\"b\":2 }", "5478e96fed7f061dc9a1055458a3e98a9454b92b0afbbb6106bb30b76227e80a"),
            ("{\"b\":2,\"a\":1}", "3fb75453225c732a76b7899ea2096dda1455189c89817239732182f73fe5a09f"),
            ("{\"a\":\"\\u0061\"}", "669b3aec264afe90363a47bf933770c334421f727ca8155ff5d8f0fa9c3b443b"),
            ("{\"a\":\"a\"}", "681523631e0f5d3904d881dd163683081e0e45afdad34376ff5bf5fbadada6c7"),
            ("{\"n\":1}", "2bfd14f43d17fc7cea24e0917a8879b4b2f880b8baeec1b9d90fbaad655e71bd"),
            ("{\"n\":1.0}", "3b6b06ecd1c968c8e738e0f11c4bb361fca80a9a694de22fe66a05286afbd081"),
            ("{\"n\":1e0}", "1499d8ce7727c52f249d9b8cd88eae2162f228881be4d8e91720e482848b5153")
        ]
        for (raw, expected) in fixtures {
            XCTAssertEqual(AdaptationJSONSourceIdentity.digest(Data(raw.utf8)), expected, raw)
        }
        let digests = fixtures.map { AdaptationJSONSourceIdentity.digest(Data($0.0.utf8)) }
        XCTAssertEqual(Set(digests).count, fixtures.count)
    }

    func testExpectedDigestAcceptsHexCaseButRejectsMalformedAndWrongValues() throws {
        let data = Data("{\"a\":1}".utf8)
        let digest = AdaptationJSONSourceIdentity.digest(data)
        let parser = AdaptationPackageEnvelopeParser(budget: AdaptationResourceBudget(
            maximumBytes: 1024, maximumDepth: 8, maximumNodes: 32,
            maximumStringBytes: 256, maximumArrayItems: 32))
        XCTAssertNoThrow(try parser.parseDetailed(data, expectedDigest: digest.uppercased()))
        for invalid in ["", "xyz", String(repeating: "0", count: 63), String(repeating: "0", count: 64)] {
            XCTAssertThrowsError(try parser.parseDetailed(data, expectedDigest: invalid), invalid)
        }
    }

}