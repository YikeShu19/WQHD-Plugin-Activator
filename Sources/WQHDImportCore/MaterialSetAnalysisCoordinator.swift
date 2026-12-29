import Foundation
import WQHDCoreByteViewPrototype

public enum MaterialSetAnalysisScope: String, Codable, Sendable {
    case currentInventory
    case historicalTerminalSnapshot
}

public enum MaterialSetAnalysisCoverageState: String, Codable, Sendable {
    case included
    case importFailed
    case notYetCompleted
    case materialRecordMissing
    case reportNotRequested
    case reportNotProduced
    case reportPersistenceFailed
    case reportReferenceMissing
    case reportReadFailed
    case reportIdentityOrDigestFailed
    case analysisResourceLimitExceeded
}

public struct MaterialSetAnalysisItem: Codable, Equatable {
    public let materialID: UUID
    public let selectionIndex: Int?
    public let displayName: String?
    public let transferStatus: TransferStatus?
    public let inspectionStatus: InspectionStatus?
    public let reportPersistenceState: ReportPersistenceState?
    public let coverageState: MaterialSetAnalysisCoverageState
    public let reportErrorCode: String?

    public init(material: ImportedMaterialRecord, state: MaterialSetAnalysisCoverageState,
                reportErrorCode: String? = nil) {
        materialID = material.id
        selectionIndex = material.selectionIndex
        displayName = material.safeDisplayName
        transferStatus = material.transferStatus
        inspectionStatus = material.inspectionStatus
        reportPersistenceState = material.reportPersistenceState
        coverageState = state
        self.reportErrorCode = reportErrorCode
    }

    public init(missingMaterialID: UUID, selectionIndex: Int) {
        materialID = missingMaterialID
        self.selectionIndex = selectionIndex
        displayName = nil
        transferStatus = nil
        inspectionStatus = nil
        reportPersistenceState = nil
        coverageState = .materialRecordMissing
        reportErrorCode = nil
    }
}

public struct MaterialSetAnalysisCoverage: Codable, Equatable {
    public let requestedMaterialCount: Int
    public let observedMaterialCount: Int
    public let includedReportCount: Int
    public let excludedMaterialCount: Int
    public let missingMaterialCount: Int
    public let batchIsTerminal: Bool
    public let isComplete: Bool
}

public struct MaterialSetAnalysisResult: Codable, Equatable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let scope: MaterialSetAnalysisScope
    public let batchID: UUID
    public let batchGeneration: UUID
    public let batchStatus: ImportBatchStatus
    public let items: [MaterialSetAnalysisItem]
    public let coverage: MaterialSetAnalysisCoverage
    public let analysis: PluginMaterialSetAnalysis

    public init(scope: MaterialSetAnalysisScope, batchID: UUID, batchGeneration: UUID,
                batchStatus: ImportBatchStatus, items: [MaterialSetAnalysisItem],
                coverage: MaterialSetAnalysisCoverage, analysis: PluginMaterialSetAnalysis) {
        schemaVersion = Self.currentSchemaVersion
        self.scope = scope
        self.batchID = batchID
        self.batchGeneration = batchGeneration
        self.batchStatus = batchStatus
        self.items = items
        self.coverage = coverage
        self.analysis = analysis
    }

    public static func decodeValidatedJSON(_ data: Data) throws -> MaterialSetAnalysisResult {
        guard data.count <= InspectionReportExporter.maximumMaterialSetJSONBytes else {
            throw StaticInspectionError.inputTooLarge(limit: InspectionReportExporter.maximumMaterialSetJSONBytes)
        }
        let result: MaterialSetAnalysisResult
        do {
            result = try JSONDecoder().decode(MaterialSetAnalysisResult.self, from: data)
        } catch {
            throw StaticInspectionError.malformed("材料集覆盖报告JSON结构无效")
        }
        try result.validate()
        return result
    }

    public func validate() throws {
        let expectedMissing = max(0, coverage.requestedMaterialCount - coverage.observedMaterialCount)
        let representedMissing = items.filter { $0.coverageState == .materialRecordMissing }.count
        let expectedExcluded = items.count - coverage.includedReportCount +
            max(0, expectedMissing - representedMissing)
        let expectedTerminal = batchStatus == .completed || batchStatus == .completedWithIssues ||
            batchStatus == .cancelled || batchStatus == .failed || batchStatus == .interrupted
        let includedIDs = Set(items.filter { $0.coverageState == .included }
            .map { $0.materialID.uuidString.lowercased() })
        let analyzedIDs = Set(analysis.files.map { $0.id })
        guard schemaVersion == Self.currentSchemaVersion,
              items.count <= PluginMaterialSetAnalysis.maximumFileCount,
              coverage.requestedMaterialCount >= 0,
              coverage.requestedMaterialCount <= PluginMaterialSetAnalysis.maximumFileCount,
              coverage.observedMaterialCount >= 0,
              coverage.observedMaterialCount <= coverage.requestedMaterialCount,
              coverage.includedReportCount >= 0,
              coverage.excludedMaterialCount >= 0,
              coverage.missingMaterialCount == expectedMissing,
              coverage.excludedMaterialCount == expectedExcluded,
              coverage.includedReportCount == analysis.files.count,
              includedIDs == analyzedIDs,
              coverage.includedReportCount == items.filter({ $0.coverageState == .included }).count,
              coverage.batchIsTerminal == expectedTerminal,
              coverage.isComplete == (
                expectedTerminal &&
                coverage.observedMaterialCount == coverage.requestedMaterialCount &&
                coverage.missingMaterialCount == 0 &&
                coverage.excludedMaterialCount == 0
              ),
              Set(items.map { $0.materialID }).count == items.count else {
            throw StaticInspectionError.malformed("材料集覆盖报告的Schema、数量或状态无效")
        }
        try analysis.validate()
    }
}

public enum MaterialSetAnalysisCoordinatorError: Error, Equatable {
    case missingBatch
    case batchHasNoTerminalSnapshot
    case invalidHistoricalSnapshot
    case inconsistentInventory
}

/// Reconstructs deterministic material-set results from Inventory and individually verified reports.
/// It never changes import outcomes and never treats display names as verified archive paths.
public enum MaterialSetAnalysisCoordinator {
    public static func analyzeCurrentBatch(batchID: UUID, repository: any InventoryRepository,
                                           reportStore: ReportStore) throws -> MaterialSetAnalysisResult {
        let snapshot = try repository.loadSnapshot()
        guard let batch = snapshot.batches.first(where: { $0.id == batchID }) else {
            throw MaterialSetAnalysisCoordinatorError.missingBatch
        }
        let allowedIDs = Set(batch.materialIDs)
        let materials = snapshot.materials.filter { $0.batchID == batchID }
        guard materials.allSatisfy({ allowedIDs.contains($0.id) }) else {
            throw MaterialSetAnalysisCoordinatorError.inconsistentInventory
        }
        return try build(
            scope: .currentInventory, batchID: batch.id, generation: batch.generation,
            status: batch.status, requestedCount: batch.requestedItemCount,
            expectedMaterialIDs: batch.materialIDs, materials: materials,
            terminal: isTerminal(batch.status), reportStore: reportStore
        )
    }

    public static func analyzeHistoricalBatch(batchID: UUID, repository: any InventoryRepository,
                                              reportStore: ReportStore) throws -> MaterialSetAnalysisResult {
        let snapshot = try repository.loadSnapshot()
        guard let batch = snapshot.batches.first(where: { $0.id == batchID }) else {
            throw MaterialSetAnalysisCoordinatorError.missingBatch
        }
        guard let outcome = batch.terminalOutcome else {
            throw MaterialSetAnalysisCoordinatorError.batchHasNoTerminalSnapshot
        }
        guard outcome.batchID == batch.id, outcome.generation == batch.generation,
              outcome.status == batch.status, isTerminal(outcome.status),
              let materials = TerminalBatchOutcome.validatedHistoricalMaterials(outcome),
              materials.allSatisfy({ $0.batchID == batchID }) else {
            throw MaterialSetAnalysisCoordinatorError.invalidHistoricalSnapshot
        }
        return try build(
            scope: .historicalTerminalSnapshot, batchID: batch.id, generation: outcome.generation,
            status: outcome.status, requestedCount: outcome.requestedItemCount,
            expectedMaterialIDs: outcome.materialIDs, materials: materials,
            terminal: true, reportStore: reportStore
        )
    }

    private static func build(scope: MaterialSetAnalysisScope, batchID: UUID, generation: UUID,
                              status: ImportBatchStatus, requestedCount: Int,
                              expectedMaterialIDs: [UUID], materials: [ImportedMaterialRecord],
                              terminal: Bool, reportStore: ReportStore) throws -> MaterialSetAnalysisResult {
        guard requestedCount >= 0,
              requestedCount <= PluginMaterialSetAnalysis.maximumFileCount,
              expectedMaterialIDs.count <= requestedCount,
              materials.count <= requestedCount,
              materials.count <= PluginMaterialSetAnalysis.maximumFileCount,
              expectedMaterialIDs.count <= PluginMaterialSetAnalysis.maximumFileCount,
              Set(expectedMaterialIDs).count == expectedMaterialIDs.count else {
            throw StaticInspectionError.malformed("材料集数量或材料身份超过允许范围")
        }
        let ordered = materials.sorted {
            if $0.selectionIndex != $1.selectionIndex { return $0.selectionIndex < $1.selectionIndex }
            return $0.id.uuidString < $1.id.uuidString
        }
        var items: [MaterialSetAnalysisItem] = []
        var files: [PluginMaterialFile] = []
        var aggregateReportBytes = 0
        var reportBudgetExhausted = false
        for material in ordered {
            if material.transferStatus != .staged {
                let state: MaterialSetAnalysisCoverageState =
                    (material.transferStatus == .failed || material.transferStatus == .cancelled)
                    ? .importFailed : .notYetCompleted
                items.append(MaterialSetAnalysisItem(material: material, state: state))
                continue
            }
            guard material.reportPersistenceState == .persisted else {
                let state: MaterialSetAnalysisCoverageState
                switch material.reportPersistenceState {
                case .notRequested: state = .reportNotRequested
                case .notProduced: state = .reportNotProduced
                case .pending: state = .notYetCompleted
                case .persistenceFailed: state = .reportPersistenceFailed
                case .persisted: state = .reportReferenceMissing
                }
                items.append(MaterialSetAnalysisItem(material: material, state: state))
                continue
            }
            guard material.reportReference != nil else {
                items.append(MaterialSetAnalysisItem(material: material, state: .reportReferenceMissing))
                continue
            }
            if reportBudgetExhausted {
                items.append(MaterialSetAnalysisItem(
                    material: material, state: .analysisResourceLimitExceeded,
                    reportErrorCode: "material_set_report_budget_exceeded"
                ))
                continue
            }
            do {
                let report = try ReportReadCoordinator.read(
                    material: material, batchGeneration: generation, store: reportStore
                )
                let encodedReport = try InspectionReportExporter.encodeJSON(report)
                let total = aggregateReportBytes.addingReportingOverflow(encodedReport.count)
                guard !total.overflow,
                      total.partialValue <= PluginMaterialSetAnalysis.maximumAggregateReportBytes else {
                    reportBudgetExhausted = true
                    items.append(MaterialSetAnalysisItem(
                        material: material, state: .analysisResourceLimitExceeded,
                        reportErrorCode: "material_set_report_budget_exceeded"
                    ))
                    continue
                }
                aggregateReportBytes = total.partialValue
                files.append(PluginMaterialFile(
                    id: material.id.uuidString.lowercased(),
                    logicalPath: material.safeDisplayName,
                    report: report,
                    pathEvidence: .displayNameOnly
                ))
                items.append(MaterialSetAnalysisItem(material: material, state: .included))
            } catch let error as ReportStoreError {
                let state: MaterialSetAnalysisCoverageState
                switch error {
                case .invalidReference, .invalidEnvelope, .digestMismatch, .identityMismatch, .unsupportedSchema:
                    state = .reportIdentityOrDigestFailed
                default:
                    state = .reportReadFailed
                }
                items.append(MaterialSetAnalysisItem(
                    material: material, state: state, reportErrorCode: stableErrorCode(error)
                ))
            } catch {
                items.append(MaterialSetAnalysisItem(
                    material: material, state: .reportReadFailed, reportErrorCode: "report_read_failed"
                ))
            }
        }

        let presentIDs = Set(ordered.map { $0.id })
        let missingIDs = expectedMaterialIDs.enumerated().compactMap { index, id in
            presentIDs.contains(id) ? nil : (id, index)
        }
        for (id, index) in missingIDs {
            items.append(MaterialSetAnalysisItem(missingMaterialID: id, selectionIndex: index))
        }
        items.sort {
            let left = $0.selectionIndex ?? Int.max
            let right = $1.selectionIndex ?? Int.max
            if left != right { return left < right }
            return $0.materialID.uuidString < $1.materialID.uuidString
        }

        let analysis = try PluginMaterialSetAnalysis(files: files)
        let included = items.filter { $0.coverageState == .included }.count
        let missingCount = requestedCount - ordered.count
        let excluded = items.count - included + max(0, missingCount - missingIDs.count)
        let complete = terminal && ordered.count == requestedCount && missingCount == 0 && excluded == 0
        let result = MaterialSetAnalysisResult(
            scope: scope, batchID: batchID, batchGeneration: generation, batchStatus: status,
            items: items,
            coverage: MaterialSetAnalysisCoverage(
                requestedMaterialCount: requestedCount,
                observedMaterialCount: ordered.count,
                includedReportCount: included,
                excludedMaterialCount: excluded,
                missingMaterialCount: missingCount,
                batchIsTerminal: terminal,
                isComplete: complete
            ),
            analysis: analysis
        )
        try result.validate()
        return result
    }

    private static func stableErrorCode(_ error: ReportStoreError) -> String {
        switch error {
        case .unavailable: return "report_store_unavailable"
        case .invalidIdentity: return "report_identity_invalid"
        case .invalidEnvelope: return "report_envelope_invalid"
        case .invalidReference: return "report_reference_invalid"
        case .payloadTooLarge: return "report_payload_too_large"
        case .digestMismatch: return "report_digest_mismatch"
        case .objectAlreadyExists: return "report_object_collision"
        case .objectMissing: return "report_object_missing"
        case .corruptObject: return "report_object_corrupt"
        case .unsupportedSchema: return "report_schema_unsupported"
        case .identityMismatch: return "report_identity_mismatch"
        case .unsafeFilesystemObject: return "report_object_unsafe"
        }
    }

    private static func isTerminal(_ status: ImportBatchStatus) -> Bool {
        status == .completed || status == .completedWithIssues ||
        status == .cancelled || status == .failed || status == .interrupted
    }
}
