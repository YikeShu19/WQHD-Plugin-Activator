import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationJSONConcurrencyTests: XCTestCase {
    private let budget = AdaptationResourceBudget(maximumBytes: 4096, maximumDepth: 16,
        maximumNodes: 256, maximumStringBytes: 1024, maximumArrayItems: 128)
    private func assertSendable<T: Sendable>(_ type: T.Type) {}

    func testCoreTypesRemainSendableUnderSwift6() {
        assertSendable(AdaptationJSONScanner.self)
        assertSendable(AdaptationJSONScanResult.self)
        assertSendable(AdaptationJSONRawSyntaxTree.self)
        assertSendable(AdaptationJSONSchemaFieldRegistry.self)
        assertSendable(AdaptationJSONCandidateWriter.self)
        assertSendable(AdaptationJSONRoundTripPipeline.self)
        assertSendable(AdaptationResourceBudget.self)
        assertSendable(AdaptationJSONSourceIdentity.self)
    }

    func testConcurrentScansOfSameSnapshotMatchEveryTree() async throws {
        let data = Data("{\"items\":[{\"id\":\"a\",\"value\":1},{\"id\":\"b\",\"value\":2}]}".utf8)
        let scanner = AdaptationJSONScanner(budget: budget)
        let expected = try scanner.scan(data)
        let results = await withTaskGroup(of: AdaptationJSONScanResult?.self) { group in
            for _ in 0..<64 { group.addTask { try? scanner.scan(data) } }
            var values: [AdaptationJSONScanResult?] = []
            for await value in group { values.append(value) }
            return values
        }
        XCTAssertEqual(results.count, 64)
        XCTAssertTrue(results.allSatisfy { $0 == expected })
    }

    func testConcurrentDifferentInputsKeepTheirOwnDigestAndProjection() async {
        let scanner = AdaptationJSONScanner(budget: budget)
        let inputs = (0..<64).map { Data("{\"value\":\($0)}".utf8) }
        let results = await withTaskGroup(of: (Int, AdaptationJSONScanResult?).self) { group in
            for (index, input) in inputs.enumerated() { group.addTask { (index, try? scanner.scan(input)) } }
            var values: [(Int, AdaptationJSONScanResult?)] = []
            for await value in group { values.append(value) }
            return values
        }
        XCTAssertEqual(results.count, inputs.count)
        for (index, result) in results {
            XCTAssertEqual(result?.tree.source.sha256, AdaptationJSONSourceIdentity.digest(inputs[index]))
            XCTAssertEqual(result?.tree.semanticProjection.objectValue?["value"], .number(Double(index)))
        }
    }

    func testConcurrentFailuresDoNotContaminateValidScans() async {
        let scanner = AdaptationJSONScanner(budget: budget)
        let results = await withTaskGroup(of: (Int, String?).self) { group in
            for index in 0..<40 {
                group.addTask {
                    let data = index.isMultiple(of: 2) ? Data("{\"ok\":\(index)}".utf8) : Data("{\"broken\":".utf8)
                    return (index, (try? scanner.scan(data))?.tree.source.sha256)
                }
            }
            var values: [(Int, String?)] = []
            for await value in group { values.append(value) }
            return values
        }
        for (index, digest) in results {
            if index.isMultiple(of: 2) {
                XCTAssertEqual(digest, AdaptationJSONSourceIdentity.digest(Data("{\"ok\":\(index)}".utf8)))
            } else { XCTAssertNil(digest) }
        }
    }

    func testConcurrentRegistryInventoryAndArrayIdentitiesAreDeterministic() async throws {
        let data = Data("{\"items\":[{\"id\":\"a\",\"extra\":1},{\"id\":\"b\",\"extra\":2}]}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/items"],
            arrayPolicies: ["/items": .stableElementKey(memberName: "id")])
        let expectedInventory = try registry.unknownInventory(in: tree, data: data)
        let expectedIdentity = try registry.arrayIdentities(at: "/items", in: tree)
        let results = await withTaskGroup(of: ([AdaptationJSONUnknownField]?, AdaptationJSONArrayIdentityResult?).self) { group in
            for _ in 0..<32 {
                group.addTask {
                    (try? registry.unknownInventory(in: tree, data: data),
                     try? registry.arrayIdentities(at: "/items", in: tree))
                }
            }
            var values: [([AdaptationJSONUnknownField]?, AdaptationJSONArrayIdentityResult?)] = []
            for await value in group { values.append(value) }
            return values
        }
        XCTAssertTrue(results.allSatisfy { $0.0 == expectedInventory && $0.1 == expectedIdentity })
    }

    func testConcurrentWriterProducesIdenticalCandidateBytes() async throws {
        let data = Data("{\"known\":1,\"unknown\":2}".utf8)
        let tree = try AdaptationJSONScanner(budget: budget).scan(data).tree
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/known"])
        let writer = AdaptationJSONCandidateWriter()
        let edits: [AdaptationJSONCandidateEdit] = [.replaceValue(pointer: "/known", rawJSON: Data("9".utf8))]
        let expected = try writer.write(data, tree: tree, edits: edits, registry: registry)
        let results = await withTaskGroup(of: Data?.self) { group in
            for _ in 0..<32 { group.addTask { try? writer.write(data, tree: tree, edits: edits, registry: registry) } }
            var values: [Data?] = []
            for await value in group { values.append(value) }
            return values
        }
        XCTAssertTrue(results.allSatisfy { $0 == expected })
    }

    func testConcurrentRoundTripVerificationProducesIdenticalEvidence() async throws {
        let data = Data("{\"known\":1,\"unknown\":2}".utf8)
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: ["/known"],
            knownValueKinds: ["/known": .number])
        let pipeline = AdaptationJSONRoundTripPipeline(scanner: .init(budget: budget))
        let edits: [AdaptationJSONCandidateEdit] = [.replaceValue(pointer: "/known", rawJSON: Data("7".utf8))]
        let expected = try pipeline.verify(data, edits: edits, registry: registry)
        let results = await withTaskGroup(of: AdaptationJSONRoundTripResult?.self) { group in
            for _ in 0..<32 { group.addTask { try? pipeline.verify(data, edits: edits, registry: registry) } }
            var values: [AdaptationJSONRoundTripResult?] = []
            for await value in group { values.append(value) }
            return values
        }
        XCTAssertTrue(results.allSatisfy { $0 == expected })
    }

    func testDataCopyOnWriteSnapshotKeepsItsOriginalIdentity() throws {
        let snapshot = Data("{\"value\":1}".utf8)
        var editedCopy = snapshot
        let scanned = try AdaptationJSONScanner(budget: budget).scan(snapshot)
        editedCopy.replaceSubrange(editedCopy.startIndex..<editedCopy.endIndex, with: Data("{\"value\":2}".utf8))
        XCTAssertTrue(scanned.tree.source.matches(snapshot))
        XCTAssertFalse(scanned.tree.source.matches(editedCopy))
        XCTAssertEqual(scanned.tree.semanticProjection.objectValue?["value"], .number(1))
    }
}
