import Foundation
import WQHDCoreByteViewPrototype

public enum MaterialSetPageStatus: String, Sendable, Equatable { case empty, complete, partial }
public enum MaterialSetPresentationScope: String, Sendable, Equatable { case currentInventory, historicalTerminalSnapshot }
public enum MaterialSetPresentationCoverageStatus: String, Sendable, Equatable {
    case included, importFailed, cancelled, notYetCompleted, materialRecordMissing
    case reportNotRequested, reportNotProduced, reportPersistenceFailed, reportReferenceMissing
    case reportReadFailed, reportIdentityOrDigestFailed, analysisResourceLimitExceeded
}
public enum MaterialSetPresentationDependencyMatchKind: String, Sendable, Equatable {
    case exactPathCandidate, ambiguousPathCandidates, uniqueBasenameCandidate, ambiguousBasenameCandidates, unresolved
}
public enum MaterialSetPresentationPathEvidence: String, Sendable, Equatable {
    case verifiedArchivePath, declaredRelativePath, displayNameOnly, unknown, legacyUnclassified
}
public enum MaterialSetPresentationEvidenceBasis: String, Sendable, Equatable {
    case archivePathExtension, archiveMemberName, machOHeader, machOLoadCommand
    case machORuntimeSearchPath, machOSymbolTable, machOCStringLiteral
}
public enum MaterialSetPresentationFeatureDomain: String, Sendable, Equatable {
    case networking, fileAccess, preferences, userInterface, runtimeLoading, processInterception, unknown
}
public enum MaterialSetPresentationHintBasis: String, Sendable, Equatable { case dependency, symbol, stringLiteral }
public enum MaterialSetPresentationEvidenceAvailability: String, Sendable, Equatable { case present, absentInLegacyReport }
public enum MaterialSetPresentationEvidenceLevel: String, Sendable, Equatable { case e0 }

public enum MaterialSetPresentationLocalizationKey {
    public static let notProofOfLoad = "materialSet.limitation.notProofOfLoad"
    public static let notProofOfExecution = "materialSet.limitation.notProofOfExecution"
    public static let notProofOfCompatibility = "materialSet.limitation.notProofOfCompatibility"
    public static let notProofOfEffectiveness = "materialSet.limitation.notProofOfEffectiveness"
}

public struct MaterialSetCoveragePresentation: Sendable, Equatable {
    public let requestedCount: Int
    public let observedCount: Int
    public let includedCount: Int
    public let excludedCount: Int
    public let missingCount: Int
    public let batchIsTerminal: Bool
    public let isComplete: Bool
    public let summaryKey: String
}
public struct MaterialSetMaterialPresentation: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let selectionIndex: Int?
    public let displayName: String?
    public let transferStatus: String?
    public let inspectionStatus: String?
    public let reportPersistenceState: String?
    public let coverageStatus: MaterialSetPresentationCoverageStatus
    public let rawCoverageState: String
    public let titleKey: String
    public let detailKey: String
    public let accessibilityKey: String
    public let stableErrorCode: String?
}
public struct MaterialSetCandidateTargetPresentation: Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let pathEvidence: MaterialSetPresentationPathEvidence
    public let pathEvidenceKey: String
}
public struct MaterialSetArchitectureMatchPresentation: Sendable, Equatable, Identifiable {
    public let id: String
    public let targetSliceIndex: Int
    public let cpuType: UInt32
    public let cpuSubtype: UInt32
    public let explanationKey: String
}
public struct MaterialSetDependencyPresentation: Sendable, Equatable, Identifiable {
    public let id: String
    public let sourceMaterialID: String
    public let sourceDisplayName: String
    public let sourceSliceIndex: Int
    public let dependencyIndex: Int
    public let installName: String
    public let matchKind: MaterialSetPresentationDependencyMatchKind
    public let matchKey: String
    public let candidateTargets: [MaterialSetCandidateTargetPresentation]
    public let sourceCPUType: UInt32?
    public let sourceCPUSubtype: UInt32?
    public let architectureMatches: [MaterialSetArchitectureMatchPresentation]
    public let sourceEvidencePresentationID: String?
    public let limitationKeys: [String]
}
public struct MaterialSetEvidenceLocationPresentation: Sendable, Equatable {
    public let archivePath: String?
    public let archiveSourceIndex: Int?
    public let sliceIndex: Int?
    public let recordIndex: Int?
}
public struct MaterialSetEvidencePresentation: Sendable, Equatable, Identifiable {
    public let id: String
    public let materialID: String
    public let materialDisplayName: String
    public let subject: String
    public let basis: MaterialSetPresentationEvidenceBasis
    public let basisKey: String
    public let level: MaterialSetPresentationEvidenceLevel
    public let observedValue: String
    public let location: MaterialSetEvidenceLocationPresentation
    public let limitation: String
    public let limitationKeys: [String]
}
public struct MaterialSetFeatureHintPresentation: Sendable, Equatable, Identifiable {
    public let id: String
    public let materialID: String
    public let materialDisplayName: String
    public let domain: MaterialSetPresentationFeatureDomain
    public let domainKey: String
    public let ruleID: String
    public let basis: MaterialSetPresentationHintBasis
    public let evidencePresentationIDs: [String]
    public let observedSummary: String
    public let limitation: String
    public let level: MaterialSetPresentationEvidenceLevel
    public let titleKey: String
    public let detailKey: String
}
public struct MaterialSetReportIndexAvailabilityPresentation: Sendable, Equatable {
    public let materialID: String
    public let evidenceIndexAvailability: MaterialSetPresentationEvidenceAvailability
    public let featureHintsAvailability: MaterialSetPresentationEvidenceAvailability
    public let referenceCount: Int
    public let omittedReferenceCount: Int
    public let hintCount: Int
    public let omittedHintCount: Int
}
public struct MaterialSetAnalysisPresentationSnapshot: Sendable, Equatable {
    public static let currentSchemaVersion = 1
    public let presentationSchemaVersion: Int
    public let scope: MaterialSetPresentationScope
    public let batchID: UUID
    public let batchGeneration: UUID
    public let batchStatus: String
    public let pageStatus: MaterialSetPageStatus
    public let coverage: MaterialSetCoveragePresentation
    public let materials: [MaterialSetMaterialPresentation]
    public let dependencies: [MaterialSetDependencyPresentation]
    public let featureHints: [MaterialSetFeatureHintPresentation]
    public let evidence: [MaterialSetEvidencePresentation]
    public let reportIndexes: [MaterialSetReportIndexAvailabilityPresentation]
    public let omittedEvidenceCount: Int
    public let omittedHintCount: Int
    public let globalLimitationKeys: [String]
}

public enum MaterialSetAnalysisPresentationFailureCode: String, Sendable, Equatable {
    case batchMissing, historicalSnapshotUnavailable, historicalSnapshotInvalid
    case inventoryInconsistent, analysisResourceLimit, analysisInputInvalid, cancelled, unknown
}
public struct MaterialSetAnalysisPresentationFailure: Error, Sendable, Equatable {
    public let code: MaterialSetAnalysisPresentationFailureCode
    public let messageLocalizationKey: String
    public init(code: MaterialSetAnalysisPresentationFailureCode) {
        self.code = code
        self.messageLocalizationKey = "materialSet.failure.\(code.rawValue)"
    }
    public static func map(_ error: any Error) -> Self {
        if error is CancellationError { return .init(code: .cancelled) }
        if let error = error as? MaterialSetAnalysisCoordinatorError {
            switch error {
            case .missingBatch: return .init(code: .batchMissing)
            case .batchHasNoTerminalSnapshot: return .init(code: .historicalSnapshotUnavailable)
            case .invalidHistoricalSnapshot: return .init(code: .historicalSnapshotInvalid)
            case .inconsistentInventory: return .init(code: .inventoryInconsistent)
            }
        }
        if let error = error as? StaticInspectionError {
            switch error {
            case .cancelled: return .init(code: .cancelled)
            case .inputTooLarge: return .init(code: .analysisResourceLimit)
            case .malformed, .truncated, .unsupported: return .init(code: .analysisInputInvalid)
            }
        }
        return .init(code: .unknown)
    }
}

public enum MaterialSetAnalysisPresentationMapper {
    public static func map(_ result: MaterialSetAnalysisResult) -> MaterialSetAnalysisPresentationSnapshot {
        let files = Dictionary(uniqueKeysWithValues: result.analysis.files.map { ($0.id, $0) })
        var evidence: [MaterialSetEvidencePresentation] = []
        var hints: [MaterialSetFeatureHintPresentation] = []
        var indexes: [MaterialSetReportIndexAvailabilityPresentation] = []
        var evidenceIDs: [String: String] = [:]
        for file in result.analysis.files.sorted(by: { $0.id < $1.id }) {
            let mid = file.id
            if let index = file.report.evidenceIndex {
                for ref in index.references.sorted(by: { $0.id < $1.id }) {
                    let eid = makeEvidenceID(mid, ref.id)
                    evidenceIDs["\(mid)::\(ref.id)"] = eid
                    evidence.append(.init(
                        id: eid, materialID: mid, materialDisplayName: file.logicalPath,
                        subject: ref.subject, basis: mapBasis(ref.basis),
                        basisKey: "materialSet.evidenceBasis.\(ref.basis.rawValue)",
                        level: .e0, observedValue: ref.observedValue,
                        location: .init(archivePath: ref.location.archivePath,
                                        archiveSourceIndex: ref.location.archiveSourceIndex,
                                        sliceIndex: ref.location.sliceIndex,
                                        recordIndex: ref.location.recordIndex),
                        limitation: ref.limitation,
                        limitationKeys: [MaterialSetPresentationLocalizationKey.notProofOfExecution,
                                         MaterialSetPresentationLocalizationKey.notProofOfEffectiveness]
                    ))
                }
            }
            if let hintIndex = file.report.staticFeatureHints {
                for hint in hintIndex.hints.sorted(by: { $0.id < $1.id }) {
                    hints.append(.init(
                        id: "hint::\(mid)::\(hint.id)", materialID: mid,
                        materialDisplayName: file.logicalPath, domain: mapDomain(hint.domain),
                        domainKey: "materialSet.featureDomain.\(hint.domain.rawValue)",
                        ruleID: hint.ruleID, basis: mapHintBasis(hint.basis),
                        evidencePresentationIDs: hint.evidenceReferenceIDs.map {
                            evidenceIDs["\(mid)::\($0)"] ?? makeEvidenceID(mid, $0)
                        }.sorted(),
                        observedSummary: hint.observedSummary, limitation: hint.limitation,
                        level: .e0, titleKey: "materialSet.featureHint.title",
                        detailKey: "materialSet.featureHint.detail"
                    ))
                }
            }
            let ei = file.report.evidenceIndex
            let hi = file.report.staticFeatureHints
            indexes.append(.init(
                materialID: mid,
                evidenceIndexAvailability: ei == nil ? .absentInLegacyReport : .present,
                featureHintsAvailability: hi == nil ? .absentInLegacyReport : .present,
                referenceCount: ei?.references.count ?? 0,
                omittedReferenceCount: ei?.omittedReferenceCount ?? 0,
                hintCount: hi?.hints.count ?? 0,
                omittedHintCount: hi?.omittedHintCount ?? 0
            ))
        }

        let dependencies = result.analysis.dependencyEdges.sorted { $0.id < $1.id }.map { edge in
            let source = files[edge.sourceFileID]
            let sourceSlice = source?.report.machOAnalysis?.slices[safe: edge.sourceSliceIndex]
            let targets = edge.candidateTargetFileIDs.compactMap { files[$0] }.sorted { $0.id < $1.id }.map { file in
                let path = mapPath(file.pathEvidence)
                return MaterialSetCandidateTargetPresentation(
                    id: file.id, displayName: file.logicalPath, pathEvidence: path,
                    pathEvidenceKey: "materialSet.path.\(path.rawValue)"
                )
            }
            var matches: [MaterialSetArchitectureMatchPresentation] = []
            if let sourceSlice {
                for candidateID in edge.matchingArchitectureCandidateFileIDs.sorted() {
                    guard let slices = files[candidateID]?.report.machOAnalysis?.slices else { continue }
                    for (index, slice) in slices.enumerated()
                    where slice.cpuType == sourceSlice.cpuType && slice.cpuSubtype == sourceSlice.cpuSubtype {
                        matches.append(.init(
                            id: "\(candidateID)::slice:\(index)", targetSliceIndex: index,
                            cpuType: slice.cpuType, cpuSubtype: slice.cpuSubtype,
                            explanationKey: "materialSet.architecture.cpuFieldsMatchCandidate"
                        ))
                    }
                }
            }
            let kind = mapMatch(edge.matchKind)
            let sourceEvidence = edge.sourceEvidenceReferenceID.flatMap {
                evidenceIDs["\(edge.sourceFileID)::\($0)"]
            }
            return MaterialSetDependencyPresentation(
                id: edge.id, sourceMaterialID: edge.sourceFileID,
                sourceDisplayName: source?.logicalPath ?? edge.sourceFileID,
                sourceSliceIndex: edge.sourceSliceIndex, dependencyIndex: edge.dependencyIndex,
                installName: edge.installName, matchKind: kind,
                matchKey: "materialSet.dependency.\(kind.rawValue)", candidateTargets: targets,
                sourceCPUType: sourceSlice?.cpuType, sourceCPUSubtype: sourceSlice?.cpuSubtype,
                architectureMatches: matches.sorted { $0.id < $1.id },
                sourceEvidencePresentationID: sourceEvidence,
                limitationKeys: [MaterialSetPresentationLocalizationKey.notProofOfLoad,
                                 MaterialSetPresentationLocalizationKey.notProofOfCompatibility,
                                 MaterialSetPresentationLocalizationKey.notProofOfEffectiveness]
            )
        }
        let materials = result.items.sorted {
            let a = $0.selectionIndex ?? Int.max, b = $1.selectionIndex ?? Int.max
            return a == b ? $0.materialID.uuidString < $1.materialID.uuidString : a < b
        }.map { item -> MaterialSetMaterialPresentation in
            let status = mapCoverage(item)
            return .init(
                id: item.materialID, selectionIndex: item.selectionIndex,
                displayName: item.displayName, transferStatus: item.transferStatus?.rawValue,
                inspectionStatus: item.inspectionStatus?.rawValue,
                reportPersistenceState: item.reportPersistenceState?.rawValue,
                coverageStatus: status, rawCoverageState: item.coverageState.rawValue,
                titleKey: "materialSet.coverage.\(status.rawValue)",
                detailKey: "materialSet.coverage.detail.\(status.rawValue)",
                accessibilityKey: "materialSet.coverage.accessibility.\(status.rawValue)",
                stableErrorCode: item.reportErrorCode
            )
        }
        let page = pageStatus(result)
        let coverage = MaterialSetCoveragePresentation(
            requestedCount: result.coverage.requestedMaterialCount,
            observedCount: result.coverage.observedMaterialCount,
            includedCount: result.coverage.includedReportCount,
            excludedCount: result.coverage.excludedMaterialCount,
            missingCount: result.coverage.missingMaterialCount,
            batchIsTerminal: result.coverage.batchIsTerminal,
            isComplete: result.coverage.isComplete,
            summaryKey: "materialSet.page.\(page.rawValue)"
        )
        return .init(
            presentationSchemaVersion: MaterialSetAnalysisPresentationSnapshot.currentSchemaVersion,
            scope: result.scope == .currentInventory ? .currentInventory : .historicalTerminalSnapshot,
            batchID: result.batchID, batchGeneration: result.batchGeneration,
            batchStatus: result.batchStatus.rawValue, pageStatus: page, coverage: coverage,
            materials: materials, dependencies: dependencies,
            featureHints: hints.sorted { $0.id < $1.id }, evidence: evidence.sorted { $0.id < $1.id },
            reportIndexes: indexes.sorted { $0.materialID < $1.materialID },
            omittedEvidenceCount: indexes.reduce(0) { $0 + $1.omittedReferenceCount },
            omittedHintCount: indexes.reduce(0) { $0 + $1.omittedHintCount },
            globalLimitationKeys: [MaterialSetPresentationLocalizationKey.notProofOfLoad,
                                   MaterialSetPresentationLocalizationKey.notProofOfExecution,
                                   MaterialSetPresentationLocalizationKey.notProofOfCompatibility,
                                   MaterialSetPresentationLocalizationKey.notProofOfEffectiveness]
        )
    }

    private static func pageStatus(_ r: MaterialSetAnalysisResult) -> MaterialSetPageStatus {
        if r.coverage.requestedMaterialCount == 0 && r.coverage.observedMaterialCount == 0 { return .empty }
        return r.coverage.isComplete ? .complete : .partial
    }
    private static func mapCoverage(_ item: MaterialSetAnalysisItem) -> MaterialSetPresentationCoverageStatus {
        switch item.coverageState {
        case .included: return .included
        case .importFailed: return item.transferStatus == .cancelled ? .cancelled : .importFailed
        case .notYetCompleted: return .notYetCompleted
        case .materialRecordMissing: return .materialRecordMissing
        case .reportNotRequested: return .reportNotRequested
        case .reportNotProduced: return .reportNotProduced
        case .reportPersistenceFailed: return .reportPersistenceFailed
        case .reportReferenceMissing: return .reportReferenceMissing
        case .reportReadFailed: return .reportReadFailed
        case .reportIdentityOrDigestFailed: return .reportIdentityOrDigestFailed
        case .analysisResourceLimitExceeded: return .analysisResourceLimitExceeded
        }
    }
    private static func mapMatch(_ v: PluginDependencyMatchKind) -> MaterialSetPresentationDependencyMatchKind {
        switch v {
        case .exactPathCandidate: return .exactPathCandidate
        case .ambiguousPathCandidates: return .ambiguousPathCandidates
        case .uniqueBasenameCandidate: return .uniqueBasenameCandidate
        case .ambiguousBasenameCandidates: return .ambiguousBasenameCandidates
        case .unresolved: return .unresolved
        }
    }
    private static func mapPath(_ v: PluginMaterialPathEvidence?) -> MaterialSetPresentationPathEvidence {
        guard let v else { return .legacyUnclassified }
        switch v {
        case .verifiedArchivePath: return .verifiedArchivePath
        case .declaredRelativePath: return .declaredRelativePath
        case .displayNameOnly: return .displayNameOnly
        case .unknown: return .unknown
        }
    }
    private static func mapBasis(_ v: InspectionEvidenceBasis) -> MaterialSetPresentationEvidenceBasis {
        switch v {
        case .archivePathExtension: return .archivePathExtension
        case .archiveMemberName: return .archiveMemberName
        case .machOHeader: return .machOHeader
        case .machOLoadCommand: return .machOLoadCommand
        case .machORuntimeSearchPath: return .machORuntimeSearchPath
        case .machOSymbolTable: return .machOSymbolTable
        case .machOCStringLiteral: return .machOCStringLiteral
        }
    }
    private static func mapDomain(_ v: StaticFeatureDomain) -> MaterialSetPresentationFeatureDomain {
        switch v {
        case .networking: return .networking
        case .fileAccess: return .fileAccess
        case .preferences: return .preferences
        case .userInterface: return .userInterface
        case .runtimeLoading: return .runtimeLoading
        case .processInterception: return .processInterception
        case .unknown: return .unknown
        }
    }
    private static func mapHintBasis(_ v: StaticFeatureHintBasis) -> MaterialSetPresentationHintBasis {
        switch v {
        case .dependency: return .dependency
        case .symbol: return .symbol
        case .stringLiteral: return .stringLiteral
        }
    }
    private static func makeEvidenceID(_ materialID: String, _ localID: String) -> String {
        "evidence::\(materialID)::\(localID)"
    }
}

private extension Collection {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}

public enum MaterialSetAnalysisPresentationService {
    public static func loadCurrentBatch(
        batchID: UUID, repository: any InventoryRepository, reportStore: ReportStore
    ) async throws -> MaterialSetAnalysisPresentationSnapshot {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            let result = try MaterialSetAnalysisCoordinator.analyzeCurrentBatch(
                batchID: batchID, repository: repository, reportStore: reportStore
            )
            try Task.checkCancellation()
            return MaterialSetAnalysisPresentationMapper.map(result)
        }
        return try await withTaskCancellationHandler {
            let value = try await worker.value
            try Task.checkCancellation()
            return value
        } onCancel: {
            worker.cancel()
        }
    }
    public static func loadHistoricalBatch(
        batchID: UUID, repository: any InventoryRepository, reportStore: ReportStore
    ) async throws -> MaterialSetAnalysisPresentationSnapshot {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            let result = try MaterialSetAnalysisCoordinator.analyzeHistoricalBatch(
                batchID: batchID, repository: repository, reportStore: reportStore
            )
            try Task.checkCancellation()
            return MaterialSetAnalysisPresentationMapper.map(result)
        }
        return try await withTaskCancellationHandler {
            let value = try await worker.value
            try Task.checkCancellation()
            return value
        } onCancel: {
            worker.cancel()
        }
    }
}
