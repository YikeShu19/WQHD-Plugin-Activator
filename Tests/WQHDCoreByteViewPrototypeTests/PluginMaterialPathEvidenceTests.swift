import Foundation
import XCTest
@testable import WQHDCoreByteViewPrototype

final class PluginMaterialPathEvidenceTests: XCTestCase {
    private func report(_ name: String, dependencies: [String] = []) throws -> InspectionReport {
        let slice = MachOSliceAnalysis(
            cpuType: 0x0100000c, cpuSubtype: 0, fileType: 6, is64Bit: true,
            byteOrder: .littleEndian, loadCommandCount: dependencies.count,
            dependencies: dependencies.map {
                MachODependency(loadCommand: "LC_LOAD_DYLIB", installName: $0)
            },
            runtimeSearchPaths: [], symbols: []
        )
        let analysis = try MachOAnalysis(format: .thin, slices: [slice])
        return InspectionReport(
            fileName: name, byteCount: 128, kind: .machO, facts: [], evidenceLevel: "E0",
            machOAnalysis: analysis
        )
    }

    func testDisplayNameOnlyUsesBasenameCandidateInsteadOfExactPath() throws {
        let source = try report("main.dylib", dependencies: ["libSupport.dylib"])
        let target = try report("libSupport.dylib")
        let result = try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "main", logicalPath: "main.dylib", report: source,
                               pathEvidence: .displayNameOnly),
            PluginMaterialFile(id: "support", logicalPath: "libSupport.dylib", report: target,
                               pathEvidence: .displayNameOnly)
        ])
        XCTAssertEqual(result.dependencyEdges.first?.matchKind, .uniqueBasenameCandidate)
    }

    func testUnknownPathEvidenceCannotProduceExactPathCandidate() throws {
        let source = try report("main.dylib", dependencies: ["Frameworks/libSupport.dylib"])
        let target = try report("libSupport.dylib")
        let result = try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "main", logicalPath: "main.dylib", report: source,
                               pathEvidence: .unknown),
            PluginMaterialFile(id: "support", logicalPath: "Frameworks/libSupport.dylib", report: target,
                               pathEvidence: .unknown)
        ])
        XCTAssertEqual(result.dependencyEdges.first?.matchKind, .uniqueBasenameCandidate)
    }

    func testDeclaredRelativePathMustBeNormalizedAndRelative() throws {
        let target = try report("libSupport.dylib")
        XCTAssertThrowsError(try PluginMaterialSetAnalysis(files: [
            PluginMaterialFile(id: "target", logicalPath: "../libSupport.dylib", report: target,
                               pathEvidence: .declaredRelativePath)
        ]))
    }
}
