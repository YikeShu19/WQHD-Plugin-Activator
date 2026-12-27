import Foundation
import XCTest
@testable import WQHDCoreByteViewPrototype

final class PluginMaterialSetAnalysisTests: XCTestCase {
    private func report(fileName: String, slices: [MachOSliceAnalysis],
                        format: MachOContainerFormat = .thin) throws -> InspectionReport {
        let analysis = try MachOAnalysis(format: format, slices: slices)
        return InspectionReport(
            fileName: fileName,
            byteCount: 128,
            kind: format == .thin ? .machO : .universalMachO,
            facts: [],
            evidenceLevel: "E0",
            machOAnalysis: analysis
        )
    }

    private func slice(cpuType: UInt32 = 0x0100000c, subtype: UInt32 = 0,
                       dependencies: [String] = []) -> MachOSliceAnalysis {
        MachOSliceAnalysis(
            cpuType: cpuType,
            cpuSubtype: subtype,
            fileType: 6,
            is64Bit: true,
            byteOrder: .littleEndian,
            loadCommandCount: dependencies.count,
            dependencies: dependencies.map {
                MachODependency(loadCommand: "LC_LOAD_DYLIB", installName: $0)
            },
            runtimeSearchPaths: [],
            symbols: []
        )
    }

    func testUniqueBasenameCandidateAndArchitectureAreAssociatedWithoutRuntimeClaim() throws {
        let source = try report(fileName: "libMain.dylib", slices: [
            slice(dependencies: ["@rpath/libSupport.dylib"])
        ])
        let target = try report(fileName: "libSupport.dylib", slices: [slice()])
        let result = try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "main", logicalPath: "Library/libMain.dylib", report: source),
            PluginMaterialFile(id: "support", logicalPath: "Frameworks/libSupport.dylib", report: target)
        ])

        XCTAssertEqual(result.dependencyEdges.count, 1)
        let edge = try XCTUnwrap(result.dependencyEdges.first)
        XCTAssertEqual(edge.matchKind, .uniqueBasenameCandidate)
        XCTAssertEqual(edge.candidateTargetFileIDs, ["support"])
        XCTAssertEqual(edge.matchingArchitectureCandidateFileIDs, ["support"])
        XCTAssertEqual(edge.sourceEvidenceReferenceID, "evidence.0002")
    }

    func testDuplicateBasenameProducesAmbiguousCandidates() throws {
        let source = try report(fileName: "main.dylib", slices: [
            slice(dependencies: ["@rpath/libCommon.dylib"])
        ])
        let first = try report(fileName: "libCommon.dylib", slices: [slice()])
        let second = try report(fileName: "libCommon.dylib", slices: [slice()])
        let result = try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "main", logicalPath: "A/main.dylib", report: source),
            PluginMaterialFile(id: "one", logicalPath: "A/libCommon.dylib", report: first),
            PluginMaterialFile(id: "two", logicalPath: "B/libCommon.dylib", report: second)
        ])

        let edge = try XCTUnwrap(result.dependencyEdges.first)
        XCTAssertEqual(edge.matchKind, .ambiguousBasenameCandidates)
        XCTAssertEqual(edge.candidateTargetFileIDs, ["one", "two"])
        XCTAssertEqual(edge.matchingArchitectureCandidateFileIDs, ["one", "two"])
    }

    func testExactLogicalPathMatchTakesPrecedenceOverBasename() throws {
        let source = try report(fileName: "main.dylib", slices: [
            slice(dependencies: ["Frameworks/libSame.dylib"])
        ])
        let exact = try report(fileName: "libSame.dylib", slices: [slice()])
        let other = try report(fileName: "libSame.dylib", slices: [slice()])
        let result = try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "main", logicalPath: "App/main.dylib", report: source),
            PluginMaterialFile(id: "exact", logicalPath: "Frameworks/libSame.dylib", report: exact),
            PluginMaterialFile(id: "other", logicalPath: "Other/libSame.dylib", report: other)
        ])

        let edge = try XCTUnwrap(result.dependencyEdges.first)
        XCTAssertEqual(edge.matchKind, .exactPathCandidate)
        XCTAssertEqual(edge.candidateTargetFileIDs, ["exact"])
    }

    func testUnresolvedDependencyDoesNotInventTarget() throws {
        let source = try report(fileName: "main.dylib", slices: [
            slice(dependencies: ["/usr/lib/libSystem.B.dylib"])
        ])
        let result = try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "main", logicalPath: "main.dylib", report: source)
        ])

        let edge = try XCTUnwrap(result.dependencyEdges.first)
        XCTAssertEqual(edge.matchKind, .unresolved)
        XCTAssertTrue(edge.candidateTargetFileIDs.isEmpty)
        XCTAssertTrue(edge.matchingArchitectureCandidateFileIDs.isEmpty)
    }

    func testUniversalSourceCreatesIndependentPerSliceEdges() throws {
        let source = try report(fileName: "universal.dylib", slices: [
            slice(cpuType: 0x0100000c, dependencies: ["@rpath/libShared.dylib"]),
            slice(cpuType: 0x01000007, dependencies: ["@rpath/libShared.dylib"])
        ], format: .universal)
        let target = try report(fileName: "libShared.dylib", slices: [
            slice(cpuType: 0x0100000c)
        ])
        let result = try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "universal", logicalPath: "Universal/universal.dylib", report: source),
            PluginMaterialFile(id: "shared", logicalPath: "Frameworks/libShared.dylib", report: target)
        ])

        XCTAssertEqual(result.dependencyEdges.count, 2)
        XCTAssertEqual(result.dependencyEdges.map(\.sourceSliceIndex), [0, 1])
        XCTAssertEqual(result.dependencyEdges[0].matchingArchitectureCandidateFileIDs, ["shared"])
        XCTAssertTrue(result.dependencyEdges[1].matchingArchitectureCandidateFileIDs.isEmpty)
    }

    func testValidatedJSONRoundTripAndRejectsForgedTargetReference() throws {
        let source = try report(fileName: "main.dylib", slices: [
            slice(dependencies: ["@rpath/libSupport.dylib"])
        ])
        let target = try report(fileName: "libSupport.dylib", slices: [slice()])
        let result = try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "main", logicalPath: "main.dylib", report: source),
            PluginMaterialFile(id: "support", logicalPath: "libSupport.dylib", report: target)
        ])
        let encoded = try JSONEncoder().encode(result)
        XCTAssertEqual(try PluginMaterialSetAnalysis.decodeValidatedJSON(encoded), result)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var edges = try XCTUnwrap(object["dependencyEdges"] as? [[String: Any]])
        edges[0]["candidateTargetFileIDs"] = ["missing"]
        object["dependencyEdges"] = edges
        let forged = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try PluginMaterialSetAnalysis.decodeValidatedJSON(forged))
    }

    func testValidatedJSONRejectsOmittedDependencyEdge() throws {
        let source = try report(fileName: "main.dylib", slices: [
            slice(dependencies: ["@rpath/libSupport.dylib"])
        ])
        let target = try report(fileName: "libSupport.dylib", slices: [slice()])
        let result = try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "main", logicalPath: "main.dylib", report: source),
            PluginMaterialFile(id: "support", logicalPath: "libSupport.dylib", report: target)
        ])
        let encoded = try JSONEncoder().encode(result)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["dependencyEdges"] = [[String: Any]]()
        let forged = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try PluginMaterialSetAnalysis.decodeValidatedJSON(forged))
    }

    func testRejectsDuplicateMaterialIDs() throws {
        let first = try report(fileName: "a.dylib", slices: [slice()])
        let second = try report(fileName: "b.dylib", slices: [slice()])
        XCTAssertThrowsError(try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "duplicate", logicalPath: "a.dylib", report: first),
            PluginMaterialFile(id: "duplicate", logicalPath: "b.dylib", report: second)
        ]))
    }
}
