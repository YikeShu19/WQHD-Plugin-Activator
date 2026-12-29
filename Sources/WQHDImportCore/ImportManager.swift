import Foundation

struct ImportFailureClassification: Equatable {
    let code: String
    let stage: String
    let message: String
    let retryable: Bool
}

public protocol StagedMaterialInspector: Sendable {
    func inspect(objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String) throws -> InspectionStatus
    func inspect(objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String, cancellationCheck: @escaping @Sendable () -> Bool) throws -> InspectionStatus
    func inspectExecution(
        objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) throws -> InspectionExecutionResult
}

public extension StagedMaterialInspector {
    /// Compatibility path for inspectors that do not emit a structured report.
    func inspectExecution(
        objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) throws -> InspectionExecutionResult {
        let status = try inspect(
            objectID: objectID, fileName: fileName, expectedByteCount: expectedByteCount,
            expectedSHA256: expectedSHA256, cancellationCheck: cancellationCheck
        )
        return InspectionExecutionResult(
            inspectionStatus: status, reportProductionState: .notRequested, report: nil
        )
    }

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
    private let reportStore: ReportStore?
    private var cancellations: [UUID: ImportCancellation] = [:]
    private var hasCompletedStagingRecovery = false

    public init(
        sourceAdapter: any DocumentSourceAdapter,
        stagingStore: LocalStagingStore,
        repository: any InventoryRepository,
        inspector: any StagedMaterialInspector,
        reportStore: ReportStore? = nil
    ) {
        self.sourceAdapter = sourceAdapter
        self.stagingStore = stagingStore
        self.repository = repository
        self.inspector = inspector
        self.reportStore = reportStore ?? (try? ReportStore(rootURL: stagingStore.reportsRootURL, digestFactory: stagingStore.reportDigestFactory))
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

    /// Removes one material row and then safely removes its staged object only when
    /// the post-commit manifest has no remaining references to that object.
    public func removeMaterial(id: UUID) throws -> RemovalResult {
        let snapshot = try repository.loadSnapshot()
        guard let material = snapshot.materials.first(where: { $0.id == id }) else {
            throw InventoryRepositoryError.missingMaterial
        }

        // Try the target batch's activity lock before global interruption reconciliation.
        // A live importer holds the shared activity barrier; reconciling first would wait
        // for that importer instead of promptly rejecting deletion of its active batch.
        let maintenanceLease: InventoryBatchMaintenanceLease
        do {
            maintenanceLease = try repository.acquireBatchMaintenanceLease(batchID: material.batchID)
        } catch InventoryRepositoryError.invalidBatchTransition {
            // No live activity lease exists, so an importing manifest is interrupted state.
            // Reconcile it only after releasing the failed maintenance attempt, then retry.
            _ = try repository.reconcileInterruptedBatches()
            let refreshedSnapshot = try repository.loadSnapshot()
            guard let refreshedMaterial = refreshedSnapshot.materials.first(where: { $0.id == id }) else {
                throw InventoryRepositoryError.missingMaterial
            }
            maintenanceLease = try repository.acquireBatchMaintenanceLease(batchID: refreshedMaterial.batchID)
        }
        defer { maintenanceLease.release() }

        var result = try repository.removeMaterial(id: id, maintenanceLease: maintenanceLease)
        guard let objectID = result.stagedObjectID,
              result.remainingReferenceCount == 0 else {
            return result
        }

        do {
            let cleanup = try stagingStore.removeIfUnreferenced(objectID: objectID) {
                try repository.referencedStagedObjectIDs()
            }
            let disposition: StagedObjectRemovalDisposition
            switch cleanup {
            case .deleted:
                disposition = .deleted
            case .alreadyAbsent:
                disposition = .alreadyAbsent
            case .stillReferenced:
                disposition = .stillReferenced
            }
            result = RemovalResult(
                removedMaterialID: result.removedMaterialID,
                stagedObjectID: result.stagedObjectID,
                remainingReferenceCount: result.remainingReferenceCount,
                objectDisposition: disposition
            )
        } catch {
            // The manifest commit is authoritative. Never reinsert the material row;
            // leave the now-unreferenced object for a safe retry or age-based recovery.
            result = RemovalResult(
                removedMaterialID: result.removedMaterialID,
                stagedObjectID: result.stagedObjectID,
                remainingReferenceCount: result.remainingReferenceCount,
                objectDisposition: .cleanupPending
            )
        }
        return result
    }

    public func importBatch(
        selections: [DocumentSelection],
        policy: ImportPolicy,
        batchID: UUID = UUID(),
        createdAtMilliseconds: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        progress: (@Sendable (ImportProgressEvent) -> Void)? = nil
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
        let initialMaterials = selections.enumerated().map { index, selection in
            ImportedMaterialRecord(
                batchID: batchID, selectionIndex: index, createdAtMilliseconds: createdAtMilliseconds,
                safeDisplayName: SafeDisplayName.normalize(selection.displayName),
                declaredExtension: selection.declaredExtension, reportedByteCount: selection.reportedSize,
                byteCount: 0, sha256: nil, stagedObjectID: nil,
                transferStatus: .queued, inspectionStatus: .notStarted
            )
        }
        let activityLease = try repository.beginBatchAndAcquireActivity(requestedBatch, initialMaterials: initialMaterials)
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
                cancellation: cancellation,
                progress: progress
            )
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func performImportBatch(
        selections: [DocumentSelection],
        policy: ImportPolicy,
        batch initialBatch: ImportBatchRecord,
        cancellation: ImportCancellation,
        progress: (@Sendable (ImportProgressEvent) -> Void)?
    ) async throws -> ImportBatchResult {
        var batch = initialBatch
        var budget = try BatchBudget(policy: policy)

        for (index, selection) in selections.enumerated() {
            if Task.isCancelled { cancellation.cancel() }
            if try hasPersistentCancellation(batchID: batch.id, generation: batch.generation) {
                cancellation.cancel()
            }
            if cancellation.isCancelled { break }

            let materialID = initialBatch.materialIDs[index]
            var unreferencedStagedObjectID: UUID?
            var pendingIssue: ImportIssueRecord?

            do {
                try repository.markMaterialReading(materialID: materialID, generation: batch.generation)
                progress?(ImportProgressEvent(batchID: batch.id, materialID: materialID, selectionIndex: index, status: .reading, expectedBytes: selection.reportedSize))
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
                    // Compensation takes the exclusive recovery barrier. Release this
                    // import's shared transaction first; flock cannot be upgraded in place.
                    importTransaction.release()
                    discardUnreferencedStagedObject(receipt.stagedObjectID)
                    unreferencedStagedObjectID = nil
                    throw StagingStoreError.cancelled
                }

                let execution: InspectionExecutionResult
                do {
                    execution = try inspector.inspectExecution(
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
                        importTransaction.release()
                        discardUnreferencedStagedObject(receipt.stagedObjectID)
                        unreferencedStagedObjectID = nil
                        throw StagingStoreError.cancelled
                    }
                    pendingIssue = Self.inspectionIssue(
                        for: error, batchID: batch.id, materialID: materialID
                    )
                    execution = InspectionExecutionResult(
                        inspectionStatus: .failed, reportProductionState: .notProduced, report: nil
                    )
                }
                let normalizedExecution: InspectionExecutionResult
                if execution.isConsistent {
                    normalizedExecution = execution
                } else {
                    pendingIssue = ImportIssueRecord(
                        batchID: batch.id,
                        materialID: materialID,
                        code: "inspection_report_contract_invalid",
                        stage: "INSPECTION_CONTRACT",
                        message: "静态检查组件返回的报告状态与报告内容不一致；材料仍保留已暂存状态。",
                        retryable: false
                    )
                    normalizedExecution = InspectionExecutionResult(
                        inspectionStatus: .failed,
                        reportProductionState: .notProduced,
                        report: nil
                    )
                }
                let inspection = normalizedExecution.inspectionStatus
                var reportPersistenceState: ReportPersistenceState = .notRequested
                var reportReference: ReportReference?
                var reportTransaction: ReportImportTransaction?
                if normalizedExecution.reportProductionState == .notProduced {
                    reportPersistenceState = .notProduced
                } else if normalizedExecution.reportProductionState == .produced, let report = normalizedExecution.report {
                    reportPersistenceState = .pending
                    do {
                        guard let reportStore else { throw ReportStoreError.unavailable }
                        reportTransaction = try reportStore.beginImportTransaction()
                        reportReference = try reportStore.publish(
                            report: report, materialID: materialID, batchID: batch.id,
                            batchGeneration: batch.generation, stagedObjectID: receipt.stagedObjectID,
                            sourceSHA256: receipt.sha256, sourceByteCount: receipt.byteCount,
                            evidenceObservedAtMilliseconds: normalizedExecution.evidenceObservedAtMilliseconds
                        )
                        reportPersistenceState = .persisted
                    } catch {
                        reportReference = nil
                        reportPersistenceState = .persistenceFailed
                        pendingIssue = Self.reportPersistenceIssue(batchID: batch.id, materialID: materialID)
                        reportTransaction?.release()
                        reportTransaction = nil
                    }
                } else if normalizedExecution.report != nil {
                    reportPersistenceState = .notProduced
                }

                let material = ImportedMaterialRecord(
                    id: materialID,
                    batchID: batch.id,
                    selectionIndex: index,
                    createdAtMilliseconds: batch.createdAtMilliseconds,
                    safeDisplayName: SafeDisplayName.normalize(selection.displayName),
                    declaredExtension: selection.declaredExtension,
                    reportedByteCount: selection.reportedSize,
                    byteCount: receipt.byteCount,
                    sha256: receipt.sha256,
                    stagedObjectID: receipt.stagedObjectID,
                    transferStatus: .staged,
                    inspectionStatus: inspection,
                    reportPersistenceState: reportPersistenceState,
                    reportReference: reportReference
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
                    importTransaction.release()
                    discardUnreferencedStagedObject(receipt.stagedObjectID)
                    unreferencedStagedObjectID = nil
                    throw StagingStoreError.cancelled
                }

                reportTransaction?.release()
                reportTransaction = nil
                unreferencedStagedObjectID = nil
                progress?(ImportProgressEvent(batchID: batch.id, materialID: materialID, selectionIndex: index, status: .staged, completedBytes: receipt.byteCount, expectedBytes: selection.reportedSize))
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
                progress?(ImportProgressEvent(batchID: batch.id, materialID: materialID, selectionIndex: index, status: .cancelled, expectedBytes: selection.reportedSize))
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
                progress?(ImportProgressEvent(batchID: batch.id, materialID: materialID, selectionIndex: index, status: .cancelled, expectedBytes: selection.reportedSize))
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
                    progress?(ImportProgressEvent(batchID: batch.id, materialID: materialID, selectionIndex: index, status: .cancelled, expectedBytes: selection.reportedSize))
                    break
                }

                let classification = Self.failureClassification(for: error)
                let issue = ImportIssueRecord(
                    batchID: batch.id,
                    materialID: materialID,
                    code: classification.code,
                    stage: classification.stage,
                    message: classification.message,
                    retryable: classification.retryable
                )
                let material = ImportedMaterialRecord(
                    id: materialID,
                    batchID: batch.id,
                    selectionIndex: index,
                    createdAtMilliseconds: batch.createdAtMilliseconds,
                    safeDisplayName: SafeDisplayName.normalize(selection.displayName),
                    declaredExtension: selection.declaredExtension,
                    reportedByteCount: selection.reportedSize,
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
                    progress?(ImportProgressEvent(batchID: batch.id, materialID: materialID, selectionIndex: index, status: .cancelled, expectedBytes: selection.reportedSize))
                    break
                }
                progress?(ImportProgressEvent(batchID: batch.id, materialID: materialID, selectionIndex: index, status: .failed, expectedBytes: selection.reportedSize))
            }

            if Task.isCancelled { cancellation.cancel() }
            if cancellation.isCancelled { break }
            await Task.yield()
        }

        let persistentCancellation = try hasPersistentCancellation(batchID: batch.id, generation: batch.generation)
        if cancellation.isCancelled || Task.isCancelled || persistentCancellation {
            cancellation.cancel()
            try ensurePersistentCancellation(batchID: batch.id, generation: batch.generation)
            let remaining = try repository.loadSnapshot().materials.filter { $0.batchID == batch.id && $0.transferStatus == .queued }
            for queued in remaining {
                let cancelled = ImportedMaterialRecord(
                    id: queued.id, batchID: queued.batchID, selectionIndex: queued.selectionIndex,
                    createdAtMilliseconds: queued.createdAtMilliseconds, safeDisplayName: queued.safeDisplayName,
                    declaredExtension: queued.declaredExtension, reportedByteCount: queued.reportedByteCount,
                    byteCount: 0, sha256: nil, stagedObjectID: nil,
                    transferStatus: .cancelled, inspectionStatus: .notStarted
                )
                try repository.commitCancelledOutcome(cancelled, generation: batch.generation)
                progress?(ImportProgressEvent(batchID: batch.id, materialID: queued.id, selectionIndex: queued.selectionIndex, status: .cancelled, expectedBytes: queued.reportedByteCount))
            }
        }

        // The final batch state uses the same cancellation gate as material publication.
        // If cancellation wins before this commit, publish a cancelled state instead.
        let completed: Bool
        do {
            completed = try cancellation.performIfNotCancelled {
                let persistedMaterials = try repository.loadSnapshot().materials.filter { $0.batchID == batch.id }
                batch.status = ImportBatchStateDeriver.derive(
                    requestedItemCount: selections.count,
                    outcomes: persistedMaterials.sorted { $0.selectionIndex < $1.selectionIndex }.map { MaterialOutcome(transfer: $0.transferStatus, inspection: $0.inspectionStatus, reportPersistenceState: $0.reportPersistenceState) },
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
            let snapshot = try repository.loadSnapshot()
            return ImportBatchResult(batch: persisted, materials: snapshot.materials.filter { $0.batchID == batch.id }.sorted { $0.selectionIndex < $1.selectionIndex }, issues: snapshot.issues.filter { $0.batchID == batch.id })
        }
        if !completed {
            try ensurePersistentCancellation(batchID: batch.id, generation: batch.generation)
            batch.status = ImportBatchStatus.cancelled
            try Self.commitTerminalBatchWithSingleRetry(batch, repository: repository)
        }

        let persisted = try repository.loadSnapshot().batches.first(where: { $0.id == batch.id }) ?? batch
        let snapshot = try repository.loadSnapshot()
        return ImportBatchResult(
            batch: persisted,
            materials: snapshot.materials.filter { $0.batchID == batch.id }.sorted { $0.selectionIndex < $1.selectionIndex },
            issues: snapshot.issues.filter { $0.batchID == batch.id }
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
                let snapshot = try repository.loadSnapshot()
                if let existing = snapshot.batches.first(where: { $0.id == batch.id }),
                   existing.generation == batch.generation,
                   existing.status == batch.status,
                   let outcome = existing.terminalOutcome,
                   TerminalBatchOutcome.hasValidFingerprint(outcome) {
                    return
                }
            } catch {
                throw firstError
            }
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
            // A manifest replacement can succeed even when the caller observes an error
            // at the return boundary. Read back before retrying to avoid duplicate writes.
            do {
                let snapshot = try repository.loadSnapshot()
                if let existing = snapshot.materials.first(where: { $0.id == material.id }) {
                    if existing == material {
                        if let issue {
                            guard snapshot.issues.contains(issue) else { throw firstError }
                        }
                        return
                    }
                    // A queued/reading row is the expected pre-commit state after a
                    // failed atomic replacement. Retry the outcome transition once.
                    if existing.transferStatus == .staged ||
                       existing.transferStatus == .failed ||
                       existing.transferStatus == .cancelled {
                        throw firstError
                    }
                }
            } catch {
                throw firstError
            }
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
            _ = try stagingStore.removeIfUnreferenced(objectID: objectID) {
                try repository.referencedStagedObjectIDs()
            }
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
            reportedByteCount: selection.reportedSize,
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
        if let reportStore {
            // Report recovery is advisory to import. If the report root is unavailable or
            // H2 reference auditing cannot complete, preserve every report object and
            // continue; report publication itself will record a nonblocking failure.
            _ = try? ReportRecoveryCoordinator.recover(store: reportStore, repository: repository)
        }
        hasCompletedStagingRecovery = true
    }

    private static func reportPersistenceIssue(batchID: UUID, materialID: UUID) -> ImportIssueRecord {
        ImportIssueRecord(
            batchID: batchID, materialID: materialID,
            code: "report_persistence_failed", stage: "REPORT",
            message: "静态检查已完成，但报告附件保存失败；材料导入结果已保留。",
            retryable: false
        )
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

    static func failureClassification(for error: Error) -> ImportFailureClassification {
        if let sourceError = error as? DocumentSourceAccessError {
            switch sourceError {
            case .accessDenied:
                return ImportFailureClassification(
                    code: "access_denied", stage: "ACCESS",
                    message: "无法访问所选材料，请重新授权文件访问后再导入。",
                    retryable: false
                )
            case .selectionUnavailable:
                return ImportFailureClassification(
                    code: "source_unavailable", stage: "ACCESS",
                    message: "所选材料已不可用，请重新选择该文件。",
                    retryable: false
                )
            case .coordinationFailed(let code):
                return ImportFailureClassification(
                    code: code.map { "coordination_failed_\($0)" } ?? "coordination_failed",
                    stage: "ACCESS",
                    message: "系统未能安全协调材料读取，请稍后重新导入。",
                    retryable: true
                )
            }
        }

        if let budgetError = error as? ImportBudgetError {
            switch budgetError {
            case .singleItemLimitExceeded:
                return ImportFailureClassification(
                    code: "input_too_large", stage: "BUDGET",
                    message: "材料超过当前单文件大小上限，请选择较小的文件。",
                    retryable: false
                )
            case .batchByteLimitExceeded:
                return ImportFailureClassification(
                    code: "batch_size_limit_exceeded", stage: "BUDGET",
                    message: "本批材料总量超过当前上限，请减少本批材料后重试。",
                    retryable: false
                )
            case .batchItemLimitExceeded:
                return ImportFailureClassification(
                    code: "batch_item_limit_exceeded", stage: "BUDGET",
                    message: "本批材料数量超过当前上限，请减少选择数量。",
                    retryable: false
                )
            case .capacityUnavailable:
                return ImportFailureClassification(
                    code: "storage_unavailable", stage: "BUDGET",
                    message: "暂时无法确认可用存储空间，请检查存储状态后重试。",
                    retryable: true
                )
            case .insufficientFreeSpace:
                return ImportFailureClassification(
                    code: "insufficient_free_space", stage: "BUDGET",
                    message: "可用存储空间不足，请释放空间后重试。",
                    retryable: true
                )
            case .invalidByteCount:
                return ImportFailureClassification(
                    code: "invalid_byte_count", stage: "BUDGET",
                    message: "材料长度信息无效，无法继续导入。",
                    retryable: false
                )
            case .arithmeticOverflow:
                return ImportFailureClassification(
                    code: "budget_overflow", stage: "BUDGET",
                    message: "材料容量计算超出安全范围，已停止导入。",
                    retryable: false
                )
            case .itemAlreadyInProgress, .noItemInProgress:
                return ImportFailureClassification(
                    code: "budget_state_invalid", stage: "BUDGET",
                    message: "导入容量状态不一致，已停止当前材料导入。",
                    retryable: false
                )
            }
        }

        if let stagingError = error as? StagingStoreError {
            switch stagingError {
            case .emptyInput:
                return ImportFailureClassification(
                    code: "empty_input", stage: "STAGING",
                    message: "所选材料为空，无法完成导入。",
                    retryable: false
                )
            case .sourceLengthMismatch:
                return ImportFailureClassification(
                    code: "source_length_mismatch", stage: "STAGING",
                    message: "读取到的材料长度与来源信息不一致，请重新选择材料。",
                    retryable: false
                )
            case .readerMadeNoProgress:
                return ImportFailureClassification(
                    code: "reader_no_progress", stage: "STAGING",
                    message: "材料读取未能继续推进，已停止导入。",
                    retryable: false
                )
            case .cancelled:
                return ImportFailureClassification(
                    code: "cancelled", stage: "STAGING",
                    message: "导入已取消。",
                    retryable: false
                )
            case .chunkExceedsRequestedMaximum:
                return ImportFailureClassification(
                    code: "reader_contract_violation", stage: "STAGING",
                    message: "材料读取组件返回了超出请求范围的数据，已停止导入。",
                    retryable: false
                )
            case .digestOutputInvalid:
                return ImportFailureClassification(
                    code: "digest_output_invalid", stage: "STAGING",
                    message: "暂时无法生成有效的材料摘要，请稍后重试。",
                    retryable: true
                )
            case .objectAlreadyExists:
                return ImportFailureClassification(
                    code: "staging_object_collision", stage: "STAGING",
                    message: "暂存对象发生名称冲突，请重新尝试导入。",
                    retryable: true
                )
            case .coordinationFailed:
                return ImportFailureClassification(
                    code: "staging_coordination_failed", stage: "STAGING",
                    message: "暂存目录无法安全协调访问，已停止导入。",
                    retryable: false
                )
            case .invalidOrphanGracePeriod:
                return ImportFailureClassification(
                    code: "invalid_recovery_configuration", stage: "STAGING",
                    message: "暂存恢复参数无效，已停止导入。",
                    retryable: false
                )
            case .unsafeObjectType:
                return ImportFailureClassification(
                    code: "unsafe_staged_object_type", stage: "STAGING",
                    message: "暂存对象类型不符合安全要求，已拒绝文件操作。",
                    retryable: false
                )
            }
        }

        return ImportFailureClassification(
            code: "import_failed", stage: "IMPORT",
            message: "导入过程中发生未分类错误，当前材料未能完成导入。",
            retryable: false
        )
    }
}
