import Foundation

public protocol StagedMaterialInspector: Sendable {
    func inspect(objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String) throws -> InspectionStatus
}

public struct ImportBatchResult: Sendable, Equatable {
    public let batch: ImportBatchRecord
    public let materials: [ImportedMaterialRecord]
    public let issues: [ImportIssueRecord]
}

public enum ImportManagerError: Error, Equatable {
    case emptySelection
    case selectionCountExceeded
}

/// Actor-isolated import coordinator. Shared staging and inventory filesystem operations
/// are synchronous and use their own POSIX directory locks.
public actor ImportManager {
    private let sourceAdapter: any DocumentSourceAdapter
    private let stagingStore: LocalStagingStore
    private let repository: any InventoryRepository
    private let inspector: any StagedMaterialInspector
    private var cancellations: [UUID: ImportCancellation] = [:]
    private var hasCompletedStagingRecovery = false

    public init(
        sourceAdapter: any DocumentSourceAdapter,
        stagingStore: LocalStagingStore,
        repository: any InventoryRepository,
        inspector: any StagedMaterialInspector
    ) {
        self.sourceAdapter = sourceAdapter
        self.stagingStore = stagingStore
        self.repository = repository
        self.inspector = inspector
    }

    public func cancel(batchID: UUID) {
        cancellations[batchID]?.cancel()
    }

    public func importBatch(
        selections: [DocumentSelection],
        policy: ImportPolicy,
        batchID: UUID = UUID(),
        createdAtMilliseconds: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) async throws -> ImportBatchResult {
        try policy.validate()
        guard !selections.isEmpty else { throw ImportManagerError.emptySelection }
        guard selections.count <= policy.maxBatchItems else {
            throw ImportManagerError.selectionCountExceeded
        }

        // ImportManager actor isolation serializes this one-time recovery before any new copy starts.
        try ensureStagingRecoveryCompleted()

        var batch = ImportBatchRecord(
            id: batchID,
            createdAtMilliseconds: createdAtMilliseconds,
            requestedItemCount: selections.count,
            status: .importing
        )
        // Reserve the batch ID atomically before mutating the per-batch cancellation map.
        // A duplicate request must not overwrite an in-flight batch's cancellation handle.
        try repository.beginBatch(batch)

        let cancellation = ImportCancellation()
        cancellations[batchID] = cancellation
        defer { cancellations.removeValue(forKey: batchID) }

        var budget = try BatchBudget(policy: policy)
        var outcomes: [MaterialOutcome] = []
        var committedMaterials: [ImportedMaterialRecord] = []
        var committedIssues: [ImportIssueRecord] = []

        for (index, selection) in selections.enumerated() {
            if Task.isCancelled { cancellation.cancel() }
            if cancellation.isCancelled { break }

            let materialID = UUID()
            do {
                let receipt = try await withTaskCancellationHandler {
                    try sourceAdapter.withCoordinatedRead(selection: selection) { reader in
                        try stagingStore.stage(
                            from: reader,
                            expectedSourceBytes: selection.reportedSize,
                            policy: policy,
                            budget: &budget,
                            cancellation: cancellation
                        )
                    }
                } onCancel: {
                    cancellation.cancel()
                }

                let inspection: InspectionStatus
                do {
                    inspection = try inspector.inspect(
                        objectID: receipt.stagedObjectID,
                        fileName: SafeDisplayName.normalize(selection.displayName),
                        expectedByteCount: receipt.byteCount,
                        expectedSHA256: receipt.sha256
                    )
                } catch {
                    inspection = .failed
                    let issue = ImportIssueRecord(
                        batchID: batchID,
                        materialID: materialID,
                        code: "inspection_failed",
                        stage: "INSPECTION",
                        message: "材料已暂存，但静态检查失败。",
                        retryable: true
                    )
                    try repository.commitIssue(issue)
                    committedIssues.append(issue)
                    batch.issueIDs.append(issue.id)
                }

                let material = ImportedMaterialRecord(
                    id: materialID,
                    batchID: batchID,
                    selectionIndex: index,
                    createdAtMilliseconds: createdAtMilliseconds,
                    safeDisplayName: SafeDisplayName.normalize(selection.displayName),
                    declaredExtension: selection.declaredExtension,
                    byteCount: receipt.byteCount,
                    sha256: receipt.sha256,
                    stagedObjectID: receipt.stagedObjectID,
                    transferStatus: .staged,
                    inspectionStatus: inspection
                )
                try repository.commitMaterial(material)
                committedMaterials.append(material)
                batch.materialIDs.append(material.id)
                outcomes.append(MaterialOutcome(transfer: .staged, inspection: inspection))
            } catch StagingStoreError.cancelled {
                let material = ImportedMaterialRecord(
                    id: materialID,
                    batchID: batchID,
                    selectionIndex: index,
                    createdAtMilliseconds: createdAtMilliseconds,
                    safeDisplayName: SafeDisplayName.normalize(selection.displayName),
                    declaredExtension: selection.declaredExtension,
                    byteCount: 0,
                    sha256: nil,
                    stagedObjectID: nil,
                    transferStatus: .cancelled,
                    inspectionStatus: .notStarted
                )
                try repository.commitMaterial(material)
                committedMaterials.append(material)
                batch.materialIDs.append(material.id)
                outcomes.append(MaterialOutcome(transfer: .cancelled, inspection: .notStarted))
                cancellation.cancel()
                break
            } catch {
                let issue = ImportIssueRecord(
                    batchID: batchID,
                    materialID: materialID,
                    code: Self.issueCode(for: error),
                    stage: Self.issueStage(for: error),
                    message: "该材料未能完成导入；已清理未完成的暂存文件。",
                    retryable: true
                )
                try repository.commitIssue(issue)
                committedIssues.append(issue)
                batch.issueIDs.append(issue.id)

                let material = ImportedMaterialRecord(
                    id: materialID,
                    batchID: batchID,
                    selectionIndex: index,
                    createdAtMilliseconds: createdAtMilliseconds,
                    safeDisplayName: SafeDisplayName.normalize(selection.displayName),
                    declaredExtension: selection.declaredExtension,
                    byteCount: 0,
                    sha256: nil,
                    stagedObjectID: nil,
                    transferStatus: .failed,
                    inspectionStatus: .notStarted
                )
                try repository.commitMaterial(material)
                committedMaterials.append(material)
                batch.materialIDs.append(material.id)
                outcomes.append(MaterialOutcome(transfer: .failed, inspection: .notStarted))
            }

            if Task.isCancelled { cancellation.cancel() }
            if cancellation.isCancelled { break }
            await Task.yield()
        }

        batch.status = ImportBatchStateDeriver.derive(
            requestedItemCount: selections.count,
            outcomes: outcomes,
            isCancelled: cancellation.isCancelled || Task.isCancelled,
            isImporting: false
        )
        try repository.upsertBatch(batch)
        return ImportBatchResult(
            batch: batch,
            materials: committedMaterials,
            issues: committedIssues
        )
    }

    private func ensureStagingRecoveryCompleted() throws {
        guard !hasCompletedStagingRecovery else { return }
        let referencedIDs = try repository.referencedStagedObjectIDs()
        _ = try stagingStore.recoverOrphanedObjects(referencedIDs: referencedIDs)
        // Set the gate only after the complete recovery pass returns successfully.
        // If a removal or repository read fails, the next import retries the idempotent pass.
        hasCompletedStagingRecovery = true
    }

    private static func issueCode(for error: Error) -> String {
        if let sourceError = error as? DocumentSourceAccessError {
            switch sourceError {
            case .accessDenied: return "access_denied"
            case .selectionUnavailable: return "source_unavailable"
            case .coordinationFailed: return "read_failed"
            }
        }
        if let budgetError = error as? ImportBudgetError {
            switch budgetError {
            case .singleItemLimitExceeded, .batchByteLimitExceeded, .batchItemLimitExceeded:
                return "input_too_large"
            case .capacityUnavailable, .insufficientFreeSpace:
                return "storage_unavailable"
            default: return "read_failed"
            }
        }
        if let stagingError = error as? StagingStoreError {
            switch stagingError {
            case .emptyInput: return "empty_input"
            case .sourceLengthMismatch, .digestOutputInvalid: return "integrity_error"
            case .cancelled: return "cancelled"
            default: return "staging_write_failed"
            }
        }
        return "read_failed"
    }

    private static func issueStage(for error: Error) -> String {
        if error is DocumentSourceAccessError { return "ACCESS" }
        if error is ImportBudgetError { return "PREFLIGHT" }
        if error is StagingStoreError { return "STAGING" }
        return "COPY"
    }
}
