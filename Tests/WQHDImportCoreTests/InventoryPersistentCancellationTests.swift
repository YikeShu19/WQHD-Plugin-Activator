import XCTest
@testable import WQHDImportCore

final class InventoryPersistentCancellationTests: XCTestCase {
    func testCancellationRequestAndTerminalOutcomeAreSharedAcrossRepositories() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try JSONInventoryRepository(directoryURL: root)
        let second = try JSONInventoryRepository(directoryURL: root)
        let lease = try first.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: 1)
        )
        defer { lease.release() }

        let requestID = UUID()
        XCTAssertEqual(
            try second.requestCancellation(
                batchID: lease.batch.id,
                generation: lease.generation,
                requestID: requestID
            ),
            .accepted
        )
        XCTAssertEqual(
            try first.requestCancellation(
                batchID: lease.batch.id,
                generation: lease.generation,
                requestID: UUID()
            ),
            .alreadyRequested
        )

        let cancelled = ImportedMaterialRecord(
            batchID: lease.batch.id,
            selectionIndex: 0,
            createdAtMilliseconds: 1,
            safeDisplayName: "cancelled.bin",
            declaredExtension: "bin",
            byteCount: 0,
            sha256: nil,
            stagedObjectID: nil,
            transferStatus: .cancelled,
            inspectionStatus: .notStarted
        )
        let blocked = ImportedMaterialRecord(
            batchID: lease.batch.id,
            selectionIndex: 0,
            createdAtMilliseconds: 1,
            safeDisplayName: "blocked.bin",
            declaredExtension: "bin",
            byteCount: 0,
            sha256: nil,
            stagedObjectID: nil,
            transferStatus: .failed,
            inspectionStatus: .notStarted
        )
        XCTAssertThrowsError(
            try first.commitOutcome(blocked, issue: nil, generation: lease.generation)
        ) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .cancellationRequested)
        }

        try first.commitCancelledOutcome(cancelled, generation: lease.generation)
        try first.commitTerminalBatch(
            batchID: lease.batch.id,
            generation: lease.generation,
            status: .cancelled
        )

        let snapshot = try second.loadSnapshot()
        let stored = try XCTUnwrap(snapshot.batches.first)
        XCTAssertEqual(stored.status, .cancelled)
        XCTAssertEqual(stored.cancellationRequestID, requestID)
        XCTAssertEqual(stored.terminalOutcome?.materialIDs, [cancelled.id])
        XCTAssertEqual(stored.terminalOutcome?.cancellationRequestID, requestID)
        XCTAssertEqual(stored.terminalOutcome?.summaryFingerprint.count, 16)
        XCTAssertTrue(String(decoding: stored.terminalOutcome!.canonicalSummary, as: UTF8.self).contains("cancelled.bin"))
        let immutableOutcome = stored.terminalOutcome
        lease.release()

        // Removing a user-visible material row must not erase the historical terminal summary.
        _ = try second.removeMaterial(id: cancelled.id)
        XCTAssertEqual(try second.loadSnapshot().batches.first?.terminalOutcome, immutableOutcome)

        // An identical terminal retry is idempotent; a late cancellation cannot
        // change a terminal batch or replace its persisted outcome.
        try first.commitTerminalBatch(
            batchID: lease.batch.id,
            generation: lease.generation,
            status: .cancelled
        )
        XCTAssertEqual(
            try second.requestCancellation(
                batchID: lease.batch.id,
                generation: lease.generation,
                requestID: UUID()
            ),
            .alreadyTerminal
        )

        let reopened = try JSONInventoryRepository(directoryURL: root)
        XCTAssertEqual(try reopened.loadSnapshot().batches.first?.terminalOutcome, stored.terminalOutcome)
    }

    func testPersistentCancellationAlsoBlocksStandaloneIssueCommit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(directoryURL: root)
        let lease = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 8, requestedItemCount: 1)
        )
        defer { lease.release() }
        XCTAssertEqual(
            try repository.requestCancellation(
                batchID: lease.batch.id,
                generation: lease.generation,
                requestID: UUID()
            ),
            .accepted
        )
        let issue = ImportIssueRecord(
            batchID: lease.batch.id,
            materialID: nil,
            code: "late_issue",
            stage: "COPY",
            message: "迟到的独立问题记录不得越过持久取消请求。",
            retryable: true
        )
        let before = try repository.loadSnapshot()
        XCTAssertThrowsError(
            try repository.commitIssue(issue, generation: lease.generation)
        ) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .cancellationRequested)
        }
        XCTAssertEqual(try repository.loadSnapshot(), before)
    }

    func testFailedObjectDeletionAfterManifestRemovalFallsBackToOrphanRecovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stagingRoot = root.appendingPathComponent("staging")
        let inventoryRoot = root.appendingPathComponent("inventory")
        let repository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let fileManager = PersistentFailOnceObjectRemovalFileManager()
        let store = try LocalStagingStore(
            rootURL: stagingRoot,
            capacityProvider: PersistentTestCapacityProvider(),
            digestFactory: PersistentTestDigestFactory(),
            fileManager: fileManager
        )
        let lease = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 9, requestedItemCount: 1)
        )
        defer { lease.release() }

        let bytes = Data([0xcf, 0xfa, 0xed, 0xfe])
        var budget = try BatchBudget(policy: ImportPolicy(
            version: 1,
            maxSingleItemBytes: 100,
            maxBatchItems: 1,
            maxBatchBytes: 100,
            minimumFreeSpaceReserveBytes: 0,
            copyChunkBytes: 4096,
            maxConcurrentCopies: 1
        ))
        let receipt = try store.stage(
            from: PersistentTestByteReader(data: bytes, state: PersistentTestReaderState()),
            expectedSourceBytes: Int64(bytes.count),
            policy: ImportPolicy(
                version: 1,
                maxSingleItemBytes: 100,
                maxBatchItems: 1,
                maxBatchBytes: 100,
                minimumFreeSpaceReserveBytes: 0,
                copyChunkBytes: 4096,
                maxConcurrentCopies: 1
            ),
            budget: &budget
        )
        let material = ImportedMaterialRecord(
            batchID: lease.batch.id,
            selectionIndex: 0,
            createdAtMilliseconds: 9,
            safeDisplayName: "delete-fallback.bin",
            declaredExtension: "bin",
            byteCount: receipt.byteCount,
            sha256: receipt.sha256,
            stagedObjectID: receipt.stagedObjectID,
            transferStatus: .staged,
            inspectionStatus: .ready
        )
        try repository.commitOutcome(material, issue: nil, generation: lease.generation)
        try repository.commitTerminalBatch(
            batchID: lease.batch.id, generation: lease.generation, status: .completed
        )
        lease.release()

        let removal = try repository.removeMaterial(id: material.id)
        XCTAssertEqual(removal.stagedObjectID, receipt.stagedObjectID)
        fileManager.failNextRemoval(of: receipt.stagedObjectID.uuidString.lowercased())
        XCTAssertThrowsError(try store.remove(objectID: receipt.stagedObjectID))
        XCTAssertTrue(fileManager.fileExists(
            atPath: stagingRoot.appendingPathComponent(
                "objects/\(receipt.stagedObjectID.uuidString.lowercased())"
            ).path
        ))
        XCTAssertTrue(try repository.referencedStagedObjectIDs().isEmpty)

        let recovery = try repository.recoverStagingStore(store, minimumOrphanAge: 0)
        XCTAssertEqual(recovery.removedOrphanCount, 1)
        XCTAssertFalse(fileManager.fileExists(
            atPath: stagingRoot.appendingPathComponent(
                "objects/\(receipt.stagedObjectID.uuidString.lowercased())"
            ).path
        ))
    }

    func testTerminalCommitWinningRaceRejectsLateCancellation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try JSONInventoryRepository(directoryURL: root)
        let second = try JSONInventoryRepository(directoryURL: root)
        let lease = try first.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 2, requestedItemCount: 0)
        )
        defer { lease.release() }

        try first.commitTerminalBatch(
            batchID: lease.batch.id,
            generation: lease.generation,
            status: .completed
        )
        XCTAssertEqual(
            try second.requestCancellation(
                batchID: lease.batch.id,
                generation: lease.generation,
                requestID: UUID()
            ),
            .alreadyTerminal
        )
        let stored = try XCTUnwrap(second.loadSnapshot().batches.first)
        XCTAssertEqual(stored.status, .completed)
        XCTAssertNotNil(stored.terminalOutcome)
        XCTAssertNil(stored.cancellationRequestID)
    }

    func testSecondImportManagerCanPersistentlyCancelFirstManager() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stagingRoot = root.appendingPathComponent("staging")
        let inventoryRoot = root.appendingPathComponent("inventory")
        let repositoryA = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let repositoryB = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let storeA = try LocalStagingStore(
            rootURL: stagingRoot,
            capacityProvider: PersistentTestCapacityProvider(),
            digestFactory: PersistentTestDigestFactory()
        )
        let storeB = try LocalStagingStore(
            rootURL: stagingRoot,
            capacityProvider: PersistentTestCapacityProvider(),
            digestFactory: PersistentTestDigestFactory()
        )
        let inspector = PersistentBlockingInspector()
        let selection = DocumentSelection(
            displayName: "cross-manager.bin",
            declaredExtension: "bin",
            reportedSize: 4
        )
        let managerA = ImportManager(
            sourceAdapter: PersistentTestSourceAdapter(data: Data([1, 2, 3, 4])),
            stagingStore: storeA,
            repository: repositoryA,
            inspector: inspector
        )
        let managerB = ImportManager(
            sourceAdapter: PersistentTestSourceAdapter(data: Data([1, 2, 3, 4])),
            stagingStore: storeB,
            repository: repositoryB,
            inspector: PersistentTestNoopInspector()
        )
        let batchID = UUID()
        let task = Task {
            try await managerA.importBatch(
                selections: [selection],
                policy: ImportPolicy(
                    version: 1,
                    maxSingleItemBytes: 100,
                    maxBatchItems: 1,
                    maxBatchBytes: 100,
                    minimumFreeSpaceReserveBytes: 0,
                    copyChunkBytes: 4096,
                    maxConcurrentCopies: 1
                ),
                batchID: batchID
            )
        }

        XCTAssertEqual(inspector.entered.wait(timeout: .now() + 5), .success)
        let cancellationResult = try await managerB.requestCancellation(batchID: batchID)
        XCTAssertEqual(cancellationResult, .accepted)
        inspector.proceed.signal()

        let result = try await task.value
        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertNotNil(result.batch.cancellationRequestID)
        XCTAssertNotNil(result.batch.terminalOutcome)
        XCTAssertEqual(result.materials.map(\.transferStatus), [.cancelled])
        XCTAssertTrue(try repositoryB.referencedStagedObjectIDs().isEmpty)
        let objects = try FileManager.default.contentsOfDirectory(
            atPath: stagingRoot.appendingPathComponent("objects").path
        )
        XCTAssertTrue(objects.isEmpty)
    }

    func testSecondManagerCancellationIsObservedAtCopyChunkBoundary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stagingRoot = root.appendingPathComponent("staging")
        let inventoryRoot = root.appendingPathComponent("inventory")
        let repositoryA = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let repositoryB = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let storeA = try LocalStagingStore(
            rootURL: stagingRoot,
            capacityProvider: PersistentTestCapacityProvider(),
            digestFactory: PersistentTestDigestFactory()
        )
        let storeB = try LocalStagingStore(
            rootURL: stagingRoot,
            capacityProvider: PersistentTestCapacityProvider(),
            digestFactory: PersistentTestDigestFactory()
        )
        let control = PersistentChunkReadControl()
        let managerA = ImportManager(
            sourceAdapter: PersistentChunkBlockingSourceAdapter(control: control),
            stagingStore: storeA,
            repository: repositoryA,
            inspector: PersistentTestNoopInspector()
        )
        let managerB = ImportManager(
            sourceAdapter: PersistentTestSourceAdapter(data: Data([1, 2, 3, 4])),
            stagingStore: storeB,
            repository: repositoryB,
            inspector: PersistentTestNoopInspector()
        )
        let batchID = UUID()
        let task = Task {
            try await managerA.importBatch(
                selections: [DocumentSelection(
                    displayName: "copy-boundary.bin",
                    declaredExtension: "bin",
                    reportedSize: 8
                )],
                policy: ImportPolicy(
                    version: 1,
                    maxSingleItemBytes: 100,
                    maxBatchItems: 1,
                    maxBatchBytes: 100,
                    minimumFreeSpaceReserveBytes: 0,
                    copyChunkBytes: 4096,
                    maxConcurrentCopies: 1
                ),
                batchID: batchID
            )
        }

        XCTAssertEqual(control.entered.wait(timeout: .now() + 5), .success)
        let cancellationResult = try await managerB.requestCancellation(batchID: batchID)
        XCTAssertEqual(cancellationResult, .accepted)
        control.proceed.signal()

        let result = try await task.value
        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.map(\.transferStatus), [.cancelled])
        XCTAssertTrue(try repositoryB.referencedStagedObjectIDs().isEmpty)
        let objects = try FileManager.default.contentsOfDirectory(
            atPath: stagingRoot.appendingPathComponent("objects").path
        )
        XCTAssertTrue(objects.isEmpty)
    }

    func testPersistentCancellationWinsAgainstConcurrentSourceReadFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stagingRoot = root.appendingPathComponent("staging")
        let inventoryRoot = root.appendingPathComponent("inventory")
        let repositoryA = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let repositoryB = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let storeA = try LocalStagingStore(
            rootURL: stagingRoot,
            capacityProvider: PersistentTestCapacityProvider(),
            digestFactory: PersistentTestDigestFactory()
        )
        let storeB = try LocalStagingStore(
            rootURL: stagingRoot,
            capacityProvider: PersistentTestCapacityProvider(),
            digestFactory: PersistentTestDigestFactory()
        )
        let control = PersistentFailingReadControl()
        let managerA = ImportManager(
            sourceAdapter: PersistentFailingSourceAdapter(control: control),
            stagingStore: storeA,
            repository: repositoryA,
            inspector: PersistentTestNoopInspector()
        )
        let managerB = ImportManager(
            sourceAdapter: PersistentTestSourceAdapter(data: Data([1, 2, 3, 4])),
            stagingStore: storeB,
            repository: repositoryB,
            inspector: PersistentTestNoopInspector()
        )
        let batchID = UUID()
        let task = Task {
            try await managerA.importBatch(
                selections: [DocumentSelection(
                    displayName: "read-failure.bin",
                    declaredExtension: "bin",
                    reportedSize: 4
                )],
                policy: ImportPolicy(
                    version: 1,
                    maxSingleItemBytes: 100,
                    maxBatchItems: 1,
                    maxBatchBytes: 100,
                    minimumFreeSpaceReserveBytes: 0,
                    copyChunkBytes: 4096,
                    maxConcurrentCopies: 1
                ),
                batchID: batchID
            )
        }

        XCTAssertEqual(control.entered.wait(timeout: .now() + 5), .success)
        let cancellationResult = try await managerB.requestCancellation(batchID: batchID)
        XCTAssertEqual(cancellationResult, .accepted)
        control.proceed.signal()

        let result = try await task.value
        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.map(\.transferStatus), [.cancelled])
        XCTAssertTrue(try repositoryB.referencedStagedObjectIDs().isEmpty)
    }

    func testPersistedCancellationSurvivesProcessRestartRecovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try JSONInventoryRepository(directoryURL: root)
        let lease = try first.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 6, requestedItemCount: 1)
        )
        let batchID = lease.batch.id
        let generation = lease.generation
        XCTAssertEqual(
            try first.requestCancellation(
                batchID: batchID,
                generation: generation,
                requestID: UUID()
            ),
            .accepted
        )
        lease.release()

        let restarted = try JSONInventoryRepository(directoryURL: root)
        XCTAssertEqual(try restarted.reconcileInterruptedBatches(), 1)
        let recovered = try XCTUnwrap(restarted.loadSnapshot().batches.first)
        XCTAssertEqual(recovered.status, .cancelled)
        XCTAssertNotNil(recovered.cancellationRequestID)
        XCTAssertNotNil(recovered.terminalOutcome)
        XCTAssertEqual(recovered.terminalOutcome?.materialIDs, [])
    }

    func testWriterProtocolEpochMigrationBlocksAnActiveLegacyWriter() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try JSONInventoryRepository(directoryURL: root)
        let lease = try first.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 7, requestedItemCount: 1)
        )
        let active = try first.loadSnapshot()
        let legacy = InventorySnapshot(
            schemaVersion: 2,
            writerProtocolEpoch: 1,
            batches: active.batches,
            materials: active.materials,
            issues: active.issues
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let manifestURL = root.appendingPathComponent("inventory-v1.json")
        try encoder.encode(legacy).write(to: manifestURL)
        let before = try Data(contentsOf: manifestURL)

        XCTAssertThrowsError(try JSONInventoryRepository(directoryURL: root)) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .activeBatchBlocksMigration)
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), before)

        lease.release()
        let migrated = try JSONInventoryRepository(directoryURL: root).loadSnapshot()
        XCTAssertEqual(migrated.batches.first?.status, .interrupted)
        XCTAssertEqual(migrated.issues.first?.code, "writer_protocol_migration_interrupted")
    }

    func testWriterProtocolEpochOneMigratesTerminalSummaries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let completed = ImportBatchRecord(
            createdAtMilliseconds: 4,
            requestedItemCount: 0,
            status: .completed
        )
        let cancelled = ImportBatchRecord(
            createdAtMilliseconds: 5,
            requestedItemCount: 0,
            status: .cancelled
        )
        let legacy = InventorySnapshot(
            schemaVersion: 2,
            writerProtocolEpoch: 1,
            batches: [completed, cancelled]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(legacy).write(
            to: root.appendingPathComponent("inventory-v1.json")
        )

        let repository = try JSONInventoryRepository(directoryURL: root)
        let migrated = try repository.loadSnapshot()
        XCTAssertEqual(migrated.schemaVersion, 2)
        XCTAssertEqual(migrated.writerProtocolEpoch, InventorySnapshot.currentWriterProtocolEpoch)
        XCTAssertEqual(migrated.batches.count, 2)
        XCTAssertTrue(migrated.batches.allSatisfy { $0.terminalOutcome != nil })
        XCTAssertNotNil(migrated.batches.first(where: { $0.id == cancelled.id })?.cancellationRequestID)
        XCTAssertEqual(migrated.batches.first(where: { $0.id == completed.id })?.terminalOutcome?.requestedItemCount, 0)
    }

    func testCancellationRequestRejectsStaleGenerationWithoutChangingManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let repository = try JSONInventoryRepository(directoryURL: root)
        let lease = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 3, requestedItemCount: 0)
        )
        defer { lease.release() }
        let before = try repository.loadSnapshot()

        XCTAssertThrowsError(
            try repository.requestCancellation(
                batchID: lease.batch.id,
                generation: UUID(),
                requestID: UUID()
            )
        ) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .staleGeneration)
        }
        XCTAssertEqual(try repository.loadSnapshot(), before)
    }
}
private struct PersistentTestCapacityProvider: StorageCapacityProvider {
    func availableBytes() throws -> Int64? { 1_000_000 }
}

private struct PersistentTestDigestFactory: DigestFactory {
    func makeSession() -> any DigestSession { PersistentTestDigestSession() }
}

private final class PersistentTestDigestSession: DigestSession {
    func update(_ data: Data) throws {}
    func finalizeHexDigest() throws -> String { String(repeating: "b", count: 64) }
}

private struct PersistentTestSourceAdapter: DocumentSourceAdapter {
    let data: Data

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        try body(PersistentTestByteReader(data: data, state: PersistentTestReaderState()))
    }
}

private struct PersistentTestByteReader: CoordinatedByteReader {
    let data: Data
    let state: PersistentTestReaderState

    func read(maxBytes: Int) throws -> Data? {
        state.read(data: data)
    }
}

private final class PersistentTestReaderState: @unchecked Sendable {
    private let lock = NSLock()
    private var consumed = false

    func read(data: Data) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard !consumed else { return nil }
        consumed = true
        return data
    }
}

private final class PersistentBlockingInspector: StagedMaterialInspector, @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let proceed = DispatchSemaphore(value: 0)

    func inspect(
        objectID: UUID,
        fileName: String,
        expectedByteCount: Int64,
        expectedSHA256: String
    ) throws -> InspectionStatus {
        entered.signal()
        guard proceed.wait(timeout: .now() + 5) == .success else {
            throw StagingStoreError.cancelled
        }
        return .ready
    }
}

private struct PersistentTestNoopInspector: StagedMaterialInspector {
    func inspect(
        objectID: UUID,
        fileName: String,
        expectedByteCount: Int64,
        expectedSHA256: String
    ) throws -> InspectionStatus { .ready }
}

private final class PersistentChunkReadControl: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let proceed = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var readIndex = 0

    func read() throws -> Data? {
        lock.lock()
        let index = readIndex
        readIndex += 1
        lock.unlock()
        switch index {
        case 0:
            return Data([1, 2, 3, 4])
        case 1:
            entered.signal()
            guard proceed.wait(timeout: .now() + 5) == .success else {
                throw StagingStoreError.cancelled
            }
            return Data([5, 6, 7, 8])
        default:
            return nil
        }
    }
}

private struct PersistentChunkBlockingSourceAdapter: DocumentSourceAdapter {
    let control: PersistentChunkReadControl

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        try body(PersistentChunkBlockingByteReader(control: control))
    }
}

private struct PersistentChunkBlockingByteReader: CoordinatedByteReader {
    let control: PersistentChunkReadControl

    func read(maxBytes: Int) throws -> Data? {
        try control.read()
    }
}

private enum PersistentTestSourceError: Error {
    case failed
}

private final class PersistentFailingReadControl: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let proceed = DispatchSemaphore(value: 0)

    func read() throws -> Data? {
        entered.signal()
        guard proceed.wait(timeout: .now() + 5) == .success else {
            throw PersistentTestSourceError.failed
        }
        throw PersistentTestSourceError.failed
    }
}

private struct PersistentFailingSourceAdapter: DocumentSourceAdapter {
    let control: PersistentFailingReadControl

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        try body(PersistentFailingByteReader(control: control))
    }
}

private struct PersistentFailingByteReader: CoordinatedByteReader {
    let control: PersistentFailingReadControl

    func read(maxBytes: Int) throws -> Data? {
        try control.read()
    }
}

private enum PersistentInjectedRemovalError: Error {
    case failed
}

private final class PersistentFailOnceObjectRemovalFileManager: FileManager, @unchecked Sendable {
    private let failureLock = NSLock()
    private var targetName: String?
    private var shouldFail = false

    override init() {
        super.init()
    }

    func failNextRemoval(of name: String) {
        failureLock.lock()
        targetName = name
        shouldFail = true
        failureLock.unlock()
    }

    override func removeItem(at URL: URL) throws {
        failureLock.lock()
        let fail = shouldFail && URL.lastPathComponent == targetName
        if fail { shouldFail = false }
        failureLock.unlock()
        if fail { throw PersistentInjectedRemovalError.failed }
        try super.removeItem(at: URL)
    }
}

