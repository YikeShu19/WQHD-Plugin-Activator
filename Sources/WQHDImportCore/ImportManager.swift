import Foundation

public protocol StagedMaterialInspector: Sendable {
    func inspect(objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String) throws -> InspectionStatus
    func inspect(objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String, cancellationCheck: @escaping @Sendable () -> Bool) throws -> InspectionStatus
}

public extension StagedMaterialInspector {
    /// Compatibility path for inspectors without mid-operation cancellation support.
    func inspect(objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String, cancellationCheck: @escaping @Sendable () -> Bool) throws -> InspectionStatus {
        if cancellationCheck() { throw StagingStoreError.cancelled }
        return try inspect(objectID: objectID, fileName: fileName, expectedByteCount: expectedByteCount, expectedSHA256: expectedSHA256)
    }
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
        // Preserve immediate in-process cancellation even if persistence is temporarily unavailable.
        cancellations[batchID]?.cancel()
        _ = try? requestCancellation(batchID: batchID)
    }

    @discardableResult
    public func requestCancellation(batchID: UUID) throws -> CancellationRequestResult {
        let snapshot = try repository.loadSnapshot()
        guard let batch = snapshot.batches.first(where: { $0.id == batchID }) else {
            throw InventoryRepositoryError.missingBatch
        }
        let result = try repository.requestCancellation(
            batchID: batchID,
            generation: batch.generation,
            requestID: UUID()
        )
        cancellations[batchID]?.cancel()
        return result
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

        // Reconcile only batches whose process-visible activity lease has been released.
        _ = try repository.reconcileInterruptedBatches()
        // ImportManager actor isolation serializes this one-time staging recovery before any new copy starts.
        try ensureStagingRecoveryCompleted()

        let requestedBatch = ImportBatchRecord(
            id: batchID,
            createdAtMilliseconds: createdAtMilliseconds,
            requestedItemCount: selections.count,
            status: .importing
        )
        // The repository creates and persists the generation in the same exclusive snapshot
        // transaction that changes the batch to importing.
        let activityLease = try repository.beginBatchAndAcquireActivity(requestedBatch)
        let batch = activityLease.batch
        defer { activityLease.release() }

        let cancellation = ImportCancellation()
        cancellation.installCancellationProbe { [repository = self.repository, batchID, generation = batch.generation] in
            guard let current = try? repository.loadSnapshot().batches.first(where: { $0.id == batchID }) else {
                return true
            }
            return current.generation != generation || current.cancellationRequestID != nil
        }
        cancellations[batchID] = cancellation
        defer { cancellations.removeValue(forKey: batchID) }

        // Keep cancellation handling active through inspection, material publication,
        // Task.yield reentrancy, and final batch-state publication—not only the copy.
        return try await withTaskCancellationHandler {
            try await performImportBatch(
                selections: selections,
                policy: policy,
                batch: batch,
                cancellation: cancellation
            )
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func performImportBatch(
        selections: [DocumentSelection],
        policy: ImportPolicy,
        batch initialBatch: ImportBatchRecord,
        cancellation: ImportCancellation
    ) async throws -> ImportBatchResult {
        var batch = initialBatch
        var budget = try BatchBudget(policy: policy)
        var outcomes: [MaterialOutcome] = []
        var committedMaterials: [ImportedMaterialRecord] = []
        var committedIssues: [ImportIssueRecord] = []

        for (index, selection) in selections.enumerated() {
            if Task.isCancelled { cancellation.cancel() }
            if try hasPersistentCancellation(batchID: batch.id, generation: batch.generation) {
                cancellation.cancel()
            }
            if cancellation.isCancelled { break }

            let materialID = UUID()
            var unreferencedStagedObjectID: UUID?
            var pendingIssue: ImportIssueRecord?

            do {
                // Hold a shared recovery barrier from staging through inspection and
                // manifest publication. Recovery cannot observe an in-flight orphan.
                let importTransaction = try stagingStore.beginImportTransaction()
                defer { importTransaction.release() }

                let receipt = try sourceAdapter.withCoordinatedRead(selection: selection) { reader in
                    try stagingStore.stage(
                        from: reader,
                        expectedSourceBytes: selection.reportedSize,
                        policy: policy,
                        budget: &budget,
                        cancellation: cancellation
                    )
                }
                unreferencedStagedObjectID = receipt.stagedObjectID

                // A cancellation that wins after object rename but before inspection
                // removes the unreferenced object rather than publishing a stale material.
                let cancellationWasPersisted = try hasPersistentCancellation(
                    batchID: batch.id, generation: batch.generation
                )
                if cancellation.isCancelled || Task.isCancelled || cancellationWasPersisted {
                    cancellation.cancel()
                    discardUnreferencedStagedObject(receipt.stagedObjectID)
                    unreferencedStagedObjectID = nil
                    throw StagingStoreError.cancelled
                }

                let inspection: InspectionStatus
                do {
                    inspection = try inspector.inspect(
                        objectID: receipt.stagedObjectID,
                        fileName: SafeDisplayName.normalize(selection.displayName),
                        expectedByteCount: receipt.byteCount,
                        expectedSHA256: receipt.sha256,
                        cancellationCheck: cancellation.makeCheckpoint(interval: 64)
                    )
                } catch {
                    let cancellationWasPersisted = try hasPersistentCancellation(
                        batchID: batch.id, generation: batch.generation
                    )
                    if cancellation.isCancelled || Task.isCancelled || cancellationWasPersisted {
                        cancellation.cancel()
                        discardUnreferencedStagedObject(receipt.stagedObjectID)
                        unreferencedStagedObjectID = nil
                        throw StagingStoreError.cancelled
                    }
                    inspection = .failed
                    pendingIssue = Self.inspectionIssue(
                        for: error,
                        batchID: batch.id,
                        materialID: materialID
                    )
                }

                let material = ImportedMaterialRecord(
                    id: materialID,
                    batchID: batch.id,
                    selectionIndex: index,
                    createdAtMilliseconds: batch.createdAtMilliseconds,
                    safeDisplayName: SafeDisplayName.normalize(selection.displayName),
                    declaredExtension: selection.declaredExtension,
                    byteCount: receipt.byteCount,
                    sha256: receipt.sha256,
                    stagedObjectID: receipt.stagedObjectID,
                    transferStatus: .staged,
                    inspectionStatus: inspection
                )

                // Cancellation and manifest reference publication are serialized by
                // ImportCancellation's gate. If cancellation wins, remove the object.
                let published = try cancellation.performIfNotCancelled {
                    try Self.commitOutcomeWithSingleRetry(
                        material,
                        issue: pendingIssue,
                        generation: batch.generation,
                        repository: repository
                    )
                }
                guard published else {
                    discardUnreferencedStagedObject(receipt.stagedObjectID)
                    unreferencedStagedObjectID = nil
                    throw StagingStoreError.cancelled
                }

                unreferencedStagedObjectID = nil
                if let pendingIssue {
                    committedIssues.append(pendingIssue)
                    batch.issueIDs.append(pendingIssue.id)
                }
                committedMaterials.append(material)
                batch.materialIDs.append(material.id)
                outcomes.append(MaterialOutcome(transfer: .staged, inspection: inspection))
            } catch InventoryRepositoryError.cancellationRequested {
                cancellation.cancel()
                if let objectID = unreferencedStagedObjectID {
                    discardUnreferencedStagedObject(objectID)
                    unreferencedStagedObjectID = nil
                }
                try ensurePersistentCancellation(batchID: batch.id, generation: batch.generation)
                let material = cancelledMaterial(
                    id: materialID, batchID: batch.id, index: index,
                    createdAtMilliseconds: batch.createdAtMilliseconds,
                    selection: selection
                )
                try repository.commitCancelledOutcome(material, generation: batch.generation)
                committedMaterials.append(material)
                batch.materialIDs.append(material.id)
                outcomes.append(MaterialOutcome(transfer: .cancelled, inspection: .notStarted))
                break
            } catch StagingStoreError.cancelled {
                if let objectID = unreferencedStagedObjectID {
                    discardUnreferencedStagedObject(objectID)
                }
                try ensurePersistentCancellation(batchID: batch.id, generation: batch.generation)
                let material = cancelledMaterial(
                    id: materialID, batchID: batch.id, index: index,
                    createdAtMilliseconds: batch.createdAtMilliseconds,
                    selection: selection
                )
                try repository.commitCancelledOutcome(material, generation: batch.generation)
                committedMaterials.append(material)
                batch.materialIDs.append(material.id)
                outcomes.append(MaterialOutcome(transfer: .cancelled, inspection: .notStarted))
                cancellation.cancel()
                break
            } catch {
                if let objectID = unreferencedStagedObjectID {
                    discardUnreferencedStagedObject(objectID)
                }
                let cancellationWasPersisted = try hasPersistentCancellation(
                    batchID: batch.id, generation: batch.generation
                )
                if cancellation.isCancelled || Task.isCancelled || cancellationWasPersisted {
                    cancellation.cancel()
                    try ensurePersistentCancellation(batchID: batch.id, generation: batch.generation)
                    let material = cancelledMaterial(
                        id: materialID, batchID: batch.id, index: index,
                        createdAtMilliseconds: batch.createdAtMilliseconds,
                        selection: selection
                    )
                    try repository.commitCancelledOutcome(material, generation: batch.generation)
                    committedMaterials.append(material)
                    batch.materialIDs.append(material.id)
                    outcomes.append(MaterialOutcome(transfer: .cancelled, inspection: .notStarted))
                    break
                }

                let issue = ImportIssueRecord(
                    batchID: batch.id,
                    materialID: materialID,
                    code: Self.issueCode(for: error),
                    stage: Self.issueStage(for: error),
                    message: "该材料未能完成导入；已清理未完成的暂存文件。",
                    retryable: true
                )
                let material = ImportedMaterialRecord(
                    id: materialID,
                    batchID: batch.id,
                    selectionIndex: index,
                    createdAtMilliseconds: batch.createdAtMilliseconds,
                    safeDisplayName: SafeDisplayName.normalize(selection.displayName),
                    declaredExtension: selection.declaredExtension,
                    byteCount: 0,
                    sha256: nil,
                    stagedObjectID: nil,
                    transferStatus: .failed,
                    inspectionStatus: .notStarted
                )
                do {
                    try repository.commitOutcome(material, issue: issue, generation: batch.generation)
                } catch InventoryRepositoryError.cancellationRequested {
                    cancellation.cancel()
                    try ensurePersistentCancellation(batchID: batch.id, generation: batch.generation)
                    let cancelled = cancelledMaterial(
                        id: materialID, batchID: batch.id, index: index,
                        createdAtMilliseconds: batch.createdAtMilliseconds,
                        selection: selection
                    )
                    try repository.commitCancelledOutcome(cancelled, generation: batch.generation)
                    committedMaterials.append(cancelled)
                    batch.materialIDs.append(cancelled.id)
                    outcomes.append(MaterialOutcome(transfer: .cancelled, inspection: .notStarted))
                    break
                }
                committedIssues.append(issue)
                batch.issueIDs.append(issue.id)
                committedMaterials.append(material)
                batch.materialIDs.append(material.id)
                outcomes.append(MaterialOutcome(transfer: .failed, inspection: .notStarted))
            }

            if Task.isCancelled { cancellation.cancel() }
            if cancellation.isCancelled { break }
            await Task.yield()
        }

        // The final batch state uses the same cancellation gate as material publication.
        // If cancellation wins before this commit, publish a cancelled state instead.
        let completed: Bool
        do {
            completed = try cancellation.performIfNotCancelled {
                batch.status = ImportBatchStateDeriver.derive(
                    requestedItemCount: selections.count,
                    outcomes: outcomes,
                    isCancelled: false,
                    isImporting: false
                )
                try Self.commitTerminalBatchWithSingleRetry(batch, repository: repository)
            }
        } catch InventoryRepositoryError.cancellationRequested {
            cancellation.cancel()
            try ensurePersistentCancellation(batchID: batch.id, generation: batch.generation)
            batch.status = .cancelled
            try Self.commitTerminalBatchWithSingleRetry(batch, repository: repository)
            let persisted = try repository.loadSnapshot().batches.first(where: { $0.id == batch.id }) ?? batch
            return ImportBatchResult(batch: persisted, materials: committedMaterials, issues: committedIssues)
        }
        if !completed {
            try ensurePersistentCancellation(batchID: batch.id, generation: batch.generation)
            batch.status = ImportBatchStatus.cancelled
            try Self.commitTerminalBatchWithSingleRetry(batch, repository: repository)
        }

        let persisted = try repository.loadSnapshot().batches.first(where: { $0.id == batch.id }) ?? batch
        return ImportBatchResult(
            batch: persisted,
            materials: committedMaterials,
            issues: committedIssues
        )
    }

    private static func commitTerminalBatchWithSingleRetry(
        _ batch: ImportBatchRecord,
        repository: any InventoryRepository
    ) throws {
        do {
            try repository.commitTerminalBatch(
                batchID: batch.id, generation: batch.generation, status: batch.status
            )
        } catch {
            let firstError = error
            do {
                try repository.commitTerminalBatch(
                    batchID: batch.id, generation: batch.generation, status: batch.status
                )
            } catch {
                throw firstError
            }
        }
    }

    private static func commitOutcomeWithSingleRetry(
        _ material: ImportedMaterialRecord,
        issue: ImportIssueRecord?,
        generation: UUID,
        repository: any InventoryRepository
    ) throws {
        do {
            try repository.commitOutcome(material, issue: issue, generation: generation)
        } catch {
            let firstError = error
            do {
                try repository.commitOutcome(material, issue: issue, generation: generation)
            } catch {
                throw firstError
            }
        }
    }

    /// Best-effort compensation for an object that has not been published.
    /// Re-read manifest references before deletion: a failed/ambiguous commit may
    /// have published the object even when the caller observed an error.
    /// If either the reference read or deletion fails, leave the object for orphan recovery.
    private func discardUnreferencedStagedObject(_ objectID: UUID) {
        do {
            let referencedIDs = try repository.referencedStagedObjectIDs()
            guard !referencedIDs.contains(objectID) else { return }
            try stagingStore.remove(objectID: objectID)
        } catch {
            // Fail closed. The recovery pass will re-check manifest references and age.
        }
    }

    private func hasPersistentCancellation(batchID: UUID, generation: UUID) throws -> Bool {
        let snapshot = try repository.loadSnapshot()
        guard let batch = snapshot.batches.first(where: { $0.id == batchID }) else {
            throw InventoryRepositoryError.missingBatch
        }
        guard batch.generation == generation else { throw InventoryRepositoryError.staleGeneration }
        return batch.cancellationRequestID != nil
    }

    private func ensurePersistentCancellation(batchID: UUID, generation: UUID) throws {
        _ = try repository.requestCancellation(
            batchID: batchID, generation: generation, requestID: UUID()
        )
    }

    private func cancelledMaterial(
        id: UUID,
        batchID: UUID,
        index: Int,
        createdAtMilliseconds: Int64,
        selection: DocumentSelection
    ) -> ImportedMaterialRecord {
        ImportedMaterialRecord(
            id: id,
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
    }

    private func ensureStagingRecoveryCompleted() throws {
        guard !hasCompletedStagingRecovery else { return }
        _ = try stagingStore.recoverOrphanedObjects(
            referencedIDsProvider: { try repository.referencedStagedObjectIDs() }
        )
        // Set the gate only after the complete recovery pass returns successfully.
        // If a removal or repository read fails, the next import retries the idempotent pass.
        hasCompletedStagingRecovery = true
    }

    private static func inspectionIssue(
        for error: Error,
        batchID: UUID,
        materialID: UUID
    ) -> ImportIssueRecord {
        let code: String
        let stage: String
        let message: String
        let retryable: Bool

        if let integrityError = error as? StagedObjectIntegrityError {
            stage = "INTEGRITY"
            switch integrityError {
            case .objectMissing:
                code = "staged_object_missing"
                message = "暂存对象已不存在，请重新导入该材料。"
                retryable = false
            case .invalidExpectedByteCount:
                code = "invalid_expected_byte_count"
                message = "导入记录中的材料长度无效，无法完成完整性检查。"
                retryable = false
            case .byteCountLimitExceeded:
                code = "staged_object_too_large"
                message = "暂存对象超过当前允许的单文件大小上限。"
                retryable = false
            case .byteCountMismatch:
                code = "staged_object_length_mismatch"
                message = "暂存对象长度与导入记录不一致，请重新导入该材料。"
                retryable = false
            case .digestMismatch:
                code = "staged_object_digest_mismatch"
                message = "暂存对象摘要与导入记录不一致，请重新导入该材料。"
                retryable = false
            case .digestOutputInvalid:
                code = "digest_output_invalid"
                message = "完整性校验未能生成有效摘要，请重试检查。"
                retryable = true
            }
        } else {
            code = "inspection_failed"
            stage = "INSPECTION"
            message = "材料已暂存，但静态检查失败。"
            retryable = true
        }

        return ImportIssueRecord(
            batchID: batchID,
            materialID: materialID,
            code: code,
            stage: stage,
            message: message,
            retryable: retryable
        )
    }

    private static func issueCode(for error: Error) -> String {
        if let sourceError = error as? DocumentSourceAccessError {
            switch sourceError {
            case .accessDenied: return "access_denied"
            case .selectionUnavailable: return "source_unavailable"
            case .coordinationFailed(let code): return code.map { "coordination_failed_\($0)" } ?? "coordination_failed"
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
        return "persistence_failed"
    }

    private static func issueStage(for error: Error) -> String {
        if error is DocumentSourceAccessError { return "ACCESS" }
        if error is ImportBudgetError { return "PREFLIGHT" }
        if error is StagingStoreError { return "STAGING" }
        return "PERSISTENCE"
    }
}
