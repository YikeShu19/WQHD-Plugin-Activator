import Foundation

public enum PluginMaterialPathEvidence: String, Codable, Equatable {
    case verifiedArchivePath
    case declaredRelativePath
    case displayNameOnly
    case unknown
}

public struct PluginMaterialFile: Codable, Equatable {
    public let id: String
    /// Path-like metadata within the supplied material set; never a runtime filesystem path.
    public let logicalPath: String
    /// Optional for compatibility with existing schema-v1 material-set documents.
    public let pathEvidence: PluginMaterialPathEvidence?
    public let report: InspectionReport

    public init(id: String, logicalPath: String, report: InspectionReport,
                pathEvidence: PluginMaterialPathEvidence? = .declaredRelativePath) {
        self.id = id
        self.logicalPath = logicalPath
        self.pathEvidence = pathEvidence
        self.report = report
    }
}

public enum PluginDependencyMatchKind: String, Codable, Equatable {
    case exactPathCandidate
    case ambiguousPathCandidates
    case uniqueBasenameCandidate
    case ambiguousBasenameCandidates
    case unresolved
}

public struct PluginDependencyEdge: Codable, Equatable, Identifiable {
    public let id: String
    public let sourceFileID: String
    public let sourceSliceIndex: Int
    public let dependencyIndex: Int
    public let installName: String
    public let matchKind: PluginDependencyMatchKind
    public let candidateTargetFileIDs: [String]
    /// Exact CPU type/subtype matches among candidates; this is not a runtime loadability claim.
    public let matchingArchitectureCandidateFileIDs: [String]
    public let sourceEvidenceReferenceID: String?

    public init(id: String, sourceFileID: String, sourceSliceIndex: Int, dependencyIndex: Int,
                installName: String, matchKind: PluginDependencyMatchKind,
                candidateTargetFileIDs: [String], matchingArchitectureCandidateFileIDs: [String],
                sourceEvidenceReferenceID: String?) {
        self.id = id
        self.sourceFileID = sourceFileID
        self.sourceSliceIndex = sourceSliceIndex
        self.dependencyIndex = dependencyIndex
        self.installName = installName
        self.matchKind = matchKind
        self.candidateTargetFileIDs = candidateTargetFileIDs
        self.matchingArchitectureCandidateFileIDs = matchingArchitectureCandidateFileIDs
        self.sourceEvidenceReferenceID = sourceEvidenceReferenceID
    }
}

/// A deterministic, offline relationship graph for separately supplied material reports.
/// It compares install-name strings and architecture metadata only; it does not resolve dyld paths.
public struct PluginMaterialSetAnalysis: Codable, Equatable {
    public static let currentSchemaVersion = 1
    public static let maximumFileCount = 4_096
    public static let maximumDependencyEdgeCount = 65_536
    public static let maximumAggregateStringBytes = 4 * 1024 * 1024
    public static let maximumAggregateReportBytes = 16 * 1024 * 1024
    public static let maximumIdentifierBytes = 128
    public static let maximumPathBytes = 4_096

    public let schemaVersion: Int
    public let files: [PluginMaterialFile]
    public let dependencyEdges: [PluginDependencyEdge]

    public init(files: [PluginMaterialFile]) throws {
        let edges = try Self.buildEdges(files: files)
        self.schemaVersion = Self.currentSchemaVersion
        self.files = files
        self.dependencyEdges = edges
        try validate()
    }

    public static func decodeValidatedJSON(_ data: Data) throws -> PluginMaterialSetAnalysis {
        guard data.count <= 16 * 1024 * 1024 else {
            throw StaticInspectionError.inputTooLarge(limit: 16 * 1024 * 1024)
        }
        let decoded: PluginMaterialSetAnalysis
        do {
            decoded = try JSONDecoder().decode(PluginMaterialSetAnalysis.self, from: data)
        } catch {
            throw StaticInspectionError.malformed("多文件关联报告JSON结构无效")
        }
        try decoded.validate()
        return decoded
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion,
              files.count <= Self.maximumFileCount,
              dependencyEdges.count <= Self.maximumDependencyEdgeCount,
              Set(files.map(\.id)).count == files.count,
              Set(dependencyEdges.map(\.id)).count == dependencyEdges.count else {
            throw StaticInspectionError.malformed("多文件关联报告Schema、数量或ID无效")
        }

        var fileByID: [String: PluginMaterialFile] = [:]
        var aggregateBytes = 0
        var aggregateReportBytes = 0
        var expectedEdgeCount = 0
        let encoder = JSONEncoder()
        func add(_ value: String) throws {
            let total = aggregateBytes.addingReportingOverflow(value.utf8.count)
            guard !total.overflow, total.partialValue <= Self.maximumAggregateStringBytes else {
                throw StaticInspectionError.malformed("多文件关联报告累计字符串超过资源预算")
            }
            aggregateBytes = total.partialValue
        }

        for file in files {
            guard !file.id.isEmpty, file.id.utf8.count <= Self.maximumIdentifierBytes,
                  !file.logicalPath.isEmpty, file.logicalPath.utf8.count <= Self.maximumPathBytes,
                  !file.id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  !file.logicalPath.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw StaticInspectionError.malformed("多文件关联材料身份或逻辑路径无效")
            }
            try add(file.id)
            try add(file.logicalPath)
            if let pathEvidence = file.pathEvidence {
                try add(pathEvidence.rawValue)
                if pathEvidence == .verifiedArchivePath || pathEvidence == .declaredRelativePath {
                    let components = file.logicalPath.split(separator: "/", omittingEmptySubsequences: false)
                    guard !file.logicalPath.hasPrefix("/"),
                          !file.logicalPath.contains("\\"),
                          components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                        throw StaticInspectionError.malformed("材料集相对路径未规范化或越界")
                    }
                }
            }
            let encodedReport = try encoder.encode(file.report)
            let reportBytes = aggregateReportBytes.addingReportingOverflow(encodedReport.count)
            guard !reportBytes.overflow, reportBytes.partialValue <= Self.maximumAggregateReportBytes else {
                throw StaticInspectionError.malformed("多文件关联报告累计嵌套报告超过资源预算")
            }
            aggregateReportBytes = reportBytes.partialValue
            let validatedReport = try InspectionReport.decodeValidatedJSON(encodedReport)
            guard validatedReport == file.report else {
                throw StaticInspectionError.malformed("多文件关联材料报告未通过完整校验")
            }
            if let analysis = file.report.machOAnalysis {
                try analysis.validate()
                for slice in analysis.slices {
                    let totalEdges = expectedEdgeCount.addingReportingOverflow(slice.dependencies.count)
                    guard !totalEdges.overflow, totalEdges.partialValue <= Self.maximumDependencyEdgeCount else {
                        throw StaticInspectionError.malformed("多文件依赖边数量超过上限")
                    }
                    expectedEdgeCount = totalEdges.partialValue
                }
                guard (file.report.kind == .machO && analysis.format == .thin) ||
                      (file.report.kind == .universalMachO && analysis.format == .universal) else {
                    throw StaticInspectionError.malformed("材料报告Mach-O类型与切片模型不一致")
                }
            }
            fileByID[file.id] = file
        }
        guard expectedEdgeCount == dependencyEdges.count else {
            throw StaticInspectionError.malformed("多文件依赖边未完整覆盖所有Mach-O依赖记录")
        }
        var seenDependencyLocations = Set<String>()

        for edge in dependencyEdges {
            guard !edge.id.isEmpty, edge.id.utf8.count <= Self.maximumIdentifierBytes,
                  !edge.sourceFileID.isEmpty, !edge.installName.isEmpty,
                  edge.installName.utf8.count <= Self.maximumPathBytes,
                  edge.sourceSliceIndex >= 0, edge.dependencyIndex >= 0,
                  let source = fileByID[edge.sourceFileID],
                  let sourceAnalysis = source.report.machOAnalysis,
                  sourceAnalysis.slices.indices.contains(edge.sourceSliceIndex),
                  sourceAnalysis.slices[edge.sourceSliceIndex].dependencies.indices.contains(edge.dependencyIndex),
                  sourceAnalysis.slices[edge.sourceSliceIndex].dependencies[edge.dependencyIndex].installName == edge.installName,
                  Set(edge.candidateTargetFileIDs).count == edge.candidateTargetFileIDs.count,
                  Set(edge.matchingArchitectureCandidateFileIDs).count == edge.matchingArchitectureCandidateFileIDs.count,
                  edge.candidateTargetFileIDs.allSatisfy({ fileByID[$0] != nil && $0 != edge.sourceFileID }),
                  edge.matchingArchitectureCandidateFileIDs.allSatisfy({ edge.candidateTargetFileIDs.contains($0) }) else {
                throw StaticInspectionError.malformed("多文件依赖边引用了无效材料、切片或依赖记录")
            }
            let expected = Self.candidates(for: edge.installName, excluding: edge.sourceFileID, files: files)
            guard expected.kind == edge.matchKind,
                  expected.fileIDs == edge.candidateTargetFileIDs else {
                throw StaticInspectionError.malformed("多文件依赖候选与install name匹配结果不一致")
            }
            let locationKey = "\(edge.sourceFileID):\(edge.sourceSliceIndex):\(edge.dependencyIndex)"
            guard seenDependencyLocations.insert(locationKey).inserted else {
                throw StaticInspectionError.malformed("多文件依赖边重复引用同一依赖记录")
            }
            let sourceSlice = sourceAnalysis.slices[edge.sourceSliceIndex]
            let expectedArchitectureMatches = expected.fileIDs.filter { candidateID in
                guard let targetAnalysis = fileByID[candidateID]?.report.machOAnalysis else { return false }
                return targetAnalysis.slices.contains {
                    $0.cpuType == sourceSlice.cpuType && $0.cpuSubtype == sourceSlice.cpuSubtype
                }
            }
            guard expectedArchitectureMatches == edge.matchingArchitectureCandidateFileIDs else {
                throw StaticInspectionError.malformed("多文件依赖架构候选与Mach-O切片不一致")
            }
            if let evidenceID = edge.sourceEvidenceReferenceID {
                guard source.report.evidenceIndex?.references.contains(where: {
                    $0.id == evidenceID && $0.basis == .machOLoadCommand &&
                    $0.location.sliceIndex == edge.sourceSliceIndex &&
                    $0.location.recordIndex == edge.dependencyIndex &&
                    $0.observedValue == edge.installName
                }) == true else {
                    throw StaticInspectionError.malformed("多文件依赖边的来源证据引用无效")
                }
                try add(evidenceID)
            }
            try add(edge.id)
            try add(edge.sourceFileID)
            try add(edge.installName)
            for candidateID in edge.candidateTargetFileIDs { try add(candidateID) }
            for candidateID in edge.matchingArchitectureCandidateFileIDs { try add(candidateID) }
        }
    }

    private static func basename(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    private static func candidates(for installName: String, excluding sourceID: String,
                                   files: [PluginMaterialFile]) -> (kind: PluginDependencyMatchKind, fileIDs: [String]) {
        let exact = files.filter {
            $0.id != sourceID &&
            $0.logicalPath == installName &&
            $0.pathEvidence != .displayNameOnly &&
            $0.pathEvidence != .unknown
        }.map { $0.id }.sorted()
        if !exact.isEmpty {
            return (exact.count == 1 ? .exactPathCandidate : .ambiguousPathCandidates, exact)
        }

        let name = basename(installName)
        guard !name.isEmpty, name != ".", name != "/" else { return (.unresolved, []) }
        let matches = files.filter {
            $0.id != sourceID && basename($0.logicalPath) == name
        }.map(\.id).sorted()
        switch matches.count {
        case 0: return (.unresolved, [])
        case 1: return (.uniqueBasenameCandidate, matches)
        default: return (.ambiguousBasenameCandidates, matches)
        }
    }

    private static func buildEdges(files: [PluginMaterialFile]) throws -> [PluginDependencyEdge] {
        guard files.count <= maximumFileCount,
              Set(files.map(\.id)).count == files.count else {
            throw StaticInspectionError.malformed("多文件材料数量超过上限或材料ID重复")
        }

        var edges: [PluginDependencyEdge] = []
        for source in files {
            guard let analysis = source.report.machOAnalysis else { continue }
            for (sliceIndex, slice) in analysis.slices.enumerated() {
                for (dependencyIndex, dependency) in slice.dependencies.enumerated() {
                    guard edges.count < maximumDependencyEdgeCount else {
                        throw StaticInspectionError.malformed("多文件依赖边数量超过上限")
                    }
                    let match = candidates(for: dependency.installName, excluding: source.id, files: files)
                    let architectureMatches = match.fileIDs.filter { candidateID in
                        guard let target = files.first(where: { $0.id == candidateID })?.report.machOAnalysis else {
                            return false
                        }
                        return target.slices.contains {
                            $0.cpuType == slice.cpuType && $0.cpuSubtype == slice.cpuSubtype
                        }
                    }
                    let evidenceID = source.report.evidenceIndex?.references.first(where: {
                        $0.basis == .machOLoadCommand &&
                        $0.location.sliceIndex == sliceIndex &&
                        $0.location.recordIndex == dependencyIndex &&
                        $0.observedValue == dependency.installName
                    })?.id
                    edges.append(PluginDependencyEdge(
                        id: String(format: "dependency.%06d", edges.count + 1),
                        sourceFileID: source.id,
                        sourceSliceIndex: sliceIndex,
                        dependencyIndex: dependencyIndex,
                        installName: dependency.installName,
                        matchKind: match.kind,
                        candidateTargetFileIDs: match.fileIDs,
                        matchingArchitectureCandidateFileIDs: architectureMatches,
                        sourceEvidenceReferenceID: evidenceID
                    ))
                }
            }
        }
        return edges
    }
}
