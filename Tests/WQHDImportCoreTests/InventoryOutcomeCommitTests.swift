import XCTest
@testable import WQHDImportCore

final class InventoryOutcomeCommitTests: XCTestCase {
    func testCommitOutcomeLeavesNoPartialIssueOrMaterialWhenManifestCommitFails() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let committer = FailingCommitNumbersSnapshotCommitter(failingCommitNumbers: [3])
        let repository = try JSONInventoryRepository(directoryURL: root, snapshotCommitter: committer)
        let batch = ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: 1)
        try repository.insertBatchForTesting(batch)

        let materialID = UUID()
        let issue = ImportIssueRecord(
            batchID: batch.id,
            materialID: materialID,
            code: "copy_failed",
            stage: "COPY",
            message: "合成测试失败。",
            retryable: true
        )
        let material = ImportedMaterialRecord(
            id: materialID,
            batchID: batch.id,
            selectionIndex: 0,
            createdAtMilliseconds: 1,
            safeDisplayName: "failed.bin",
            declaredExtension: "bin",
            byteCount: 0,
            sha256: nil,
            stagedObjectID: nil,
            transferStatus: .failed,
            inspectionStatus: .notStarted
        )

        XCTAssertThrowsError(try repository.commitOutcome(material, issue: issue))
        let afterFailure = try repository.loadSnapshot()
        XCTAssertTrue(afterFailure.materials.isEmpty)
        XCTAssertTrue(afterFailure.issues.isEmpty)
        XCTAssertTrue(afterFailure.batches.first?.materialIDs.isEmpty == true)
        XCTAssertTrue(afterFailure.batches.first?.issueIDs.isEmpty == true)

        try repository.commitOutcome(material, issue: issue)
        let afterRetry = try repository.loadSnapshot()
        XCTAssertEqual(afterRetry.materials, [material])
        XCTAssertEqual(afterRetry.issues, [issue])
        XCTAssertEqual(afterRetry.batches.first?.materialIDs, [material.id])
        XCTAssertEqual(afterRetry.batches.first?.issueIDs, [issue.id])
    }

    func testBatchActivityLeasePreventsLiveBatchFromBeingReconciled() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let repository = try JSONInventoryRepository(directoryURL: root)
        let batch = ImportBatchRecord(
            createdAtMilliseconds: 1,
            requestedItemCount: 1,
            status: .importing
        )
        let lease = try repository.beginBatchAndAcquireActivity(batch)
        XCTAssertEqual(try repository.reconcileInterruptedBatches(), 0)
        XCTAssertEqual(try repository.loadSnapshot().batches.first?.status, .importing)

        XCTAssertThrowsError(try repository.beginBatchAndAcquireActivity(batch)) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .batchAlreadyActive)
        }

        lease.release()
        XCTAssertEqual(try repository.reconcileInterruptedBatches(), 1)
        let snapshot = try repository.loadSnapshot()
        XCTAssertEqual(snapshot.batches.first?.status, .interrupted)
        XCTAssertEqual(snapshot.issues.map(\.code), ["import_interrupted"])
        XCTAssertEqual(snapshot.batches.first?.issueIDs, snapshot.issues.map(\.id))
    }

    func testImportManagerRetriesOneTransientFinalBatchManifestFailure() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let committer = FailingCommitNumbersSnapshotCommitter(failingCommitNumbers: [4])
        let repository = try JSONInventoryRepository(
            directoryURL: root.appendingPathComponent("inventory"),
            snapshotCommitter: committer
        )
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let selection = DocumentSelection(
            displayName: "retry-finalize.bin",
            declaredExtension: "bin",
            reportedSize: 4
        )
        let manager = ImportManager(
            sourceAdapter: OutcomeTestSourceAdapter(data: Data([1, 2, 3, 4])),
            stagingStore: store,
            repository: repository,
            inspector: OutcomeTestReadyInspector()
        )

        let result = try await manager.importBatch(
            selections: [selection],
            policy: outcomeTestPolicy
        )
        let snapshot = try repository.loadSnapshot()
        XCTAssertEqual(result.batch.status, .completed)
        XCTAssertEqual(snapshot.batches.first?.status, .completed)
        XCTAssertEqual(snapshot.materials.count, 1)
        XCTAssertEqual(snapshot.materials.first?.transferStatus, .staged)
        XCTAssertEqual(try repository.referencedStagedObjectIDs().count, 1)
    }

    func testRepeatedFinalBatchManifestFailureIsReconciledBeforeNextImport() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let committer = FailingCommitNumbersSnapshotCommitter(failingCommitNumbers: [5, 6])
        let repository = try JSONInventoryRepository(
            directoryURL: root.appendingPathComponent("inventory"),
            snapshotCommitter: committer
        )
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let selection = DocumentSelection(
            displayName: "persistent-finalize-failure.bin",
            declaredExtension: "bin",
            reportedSize: 4
        )
        let firstBatchID = UUID()
        let manager = ImportManager(
            sourceAdapter: OutcomeTestSourceAdapter(data: Data([5, 6, 7, 8])),
            stagingStore: store,
            repository: repository,
            inspector: OutcomeTestReadyInspector()
        )

        do {
            _ = try await manager.importBatch(
                selections: [selection],
                policy: outcomeTestPolicy,
                batchID: firstBatchID
            )
            XCTFail("Expected both terminal manifest attempts to fail")
        } catch {
            XCTAssertEqual(error as? OutcomeTestCommitError, .injected)
        }

        let snapshot = try repository.loadSnapshot()
        XCTAssertEqual(snapshot.batches.first?.status, .importing)
        XCTAssertEqual(snapshot.materials.count, 1)
        XCTAssertEqual(snapshot.materials.first?.transferStatus, .staged)
        let referenced = try repository.referencedStagedObjectIDs()
        XCTAssertEqual(referenced.count, 1)
        XCTAssertEqual(referenced.first, snapshot.materials.first?.stagedObjectID)
        XCTAssertNoThrow(try store.withReadOnlyData(objectID: referenced.first!) { $0 })

        let secondSelection = DocumentSelection(
            displayName: "next-import.bin",
            declaredExtension: "bin",
            reportedSize: 4
        )
        let secondManager = ImportManager(
            sourceAdapter: OutcomeTestSourceAdapter(data: Data([9, 10, 11, 12])),
            stagingStore: store,
            repository: repository,
            inspector: OutcomeTestReadyInspector()
        )
        let secondResult = try await secondManager.importBatch(
            selections: [secondSelection],
            policy: outcomeTestPolicy
        )
        XCTAssertEqual(secondResult.batch.status, .completed)

        let reconciled = try repository.loadSnapshot()
        XCTAssertEqual(reconciled.batches.first(where: { $0.id == firstBatchID })?.status, .completed)
        XCTAssertEqual(reconciled.materials.count, 2)
        XCTAssertEqual(try repository.referencedStagedObjectIDs().count, 2)
    }

    func testPartialInterruptedBatchPreservesCommittedMaterialAndAddsRecoveryIssue() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let repository = try JSONInventoryRepository(directoryURL: root)
        let batch = ImportBatchRecord(
            createdAtMilliseconds: 1,
            requestedItemCount: 2,
            status: .importing
        )
        let lease = try repository.beginBatchAndAcquireActivity(batch)
        let material = ImportedMaterialRecord(
            id: UUID(),
            batchID: batch.id,
            selectionIndex: 0,
            createdAtMilliseconds: 1,
            safeDisplayName: "first-failed.bin",
            declaredExtension: "bin",
            byteCount: 0,
            sha256: nil,
            stagedObjectID: nil,
            transferStatus: .failed,
            inspectionStatus: .notStarted
        )
        try repository.commitOutcome(material, issue: nil)
        lease.release()

        XCTAssertEqual(try repository.reconcileInterruptedBatches(), 1)
        let snapshot = try repository.loadSnapshot()
        XCTAssertEqual(snapshot.batches.first?.status, .interrupted)
        XCTAssertEqual(snapshot.materials, [material])
        XCTAssertEqual(snapshot.batches.first?.materialIDs, [material.id])
        XCTAssertEqual(snapshot.issues.count, 1)
        XCTAssertEqual(snapshot.issues.first?.code, "import_interrupted")
        XCTAssertNil(snapshot.issues.first?.materialID)
    }

    func testCancelBatchIDAtYieldStopsRemainingSelections() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = DocumentSelection(displayName: "first.bin", declaredExtension: "bin", reportedSize: 4)
        let second = DocumentSelection(displayName: "second.bin", declaredExtension: "bin", reportedSize: 4)
        let batchID = UUID()
        let managerReference = OutcomeTestManagerReference()
        let adapter = OutcomeTestTrackingSourceAdapter(sources: [
            first.id: Data([1, 2, 3, 4]),
            second.id: Data([5, 6, 7, 8])
        ])
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: try makeStore(at: root.appendingPathComponent("staging")),
            repository: try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory")),
            inspector: OutcomeTestCancelOnInspectionInspector {
                managerReference.requestCancel(batchID: batchID)
            }
        )
        managerReference.install(manager)

        let result = try await manager.importBatch(
            selections: [first, second],
            policy: outcomeTestPolicy,
            batchID: batchID
        )

        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.map(\.selectionIndex), [0, 1])
        XCTAssertEqual(result.materials.map(\.transferStatus), [.staged, .cancelled])
        XCTAssertEqual(adapter.startedSelectionIDs, [first.id])
        let snapshot = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
            .loadSnapshot()
        XCTAssertEqual(snapshot.batches.first?.status, .cancelled)
        XCTAssertEqual(snapshot.materials.map(\.selectionIndex), [0, 1])
        XCTAssertEqual(snapshot.materials.map(\.transferStatus), [.staged, .cancelled])
        XCTAssertEqual(snapshot.batches.first?.materialIDs, result.materials.map(\.id))
    }

    private var outcomeTestPolicy: ImportPolicy {
        ImportPolicy(
            version: 1,
            maxSingleItemBytes: 128,
            maxBatchItems: 2,
            maxBatchBytes: 128,
            minimumFreeSpaceReserveBytes: 0,
            copyChunkBytes: 4096,
            maxConcurrentCopies: 1
        )
    }

    private func makeStore(at root: URL) throws -> LocalStagingStore {
        try LocalStagingStore(
            rootURL: root,
            capacityProvider: OutcomeTestCapacityProvider(),
            digestFactory: OutcomeTestDigestFactory()
        )
    }
}

private enum OutcomeTestCommitError: Error, Equatable {
    case injected
}

private final class FailingCommitNumbersSnapshotCommitter: InventorySnapshotCommitter, @unchecked Sendable {
    private let lock = NSLock()
    private let failingCommitNumbers: Set<Int>
    private var commitCount = 0

    init(failingCommitNumbers: Set<Int>) {
        self.failingCommitNumbers = failingCommitNumbers
    }

    func commit(_ data: Data, to destinationURL: URL) throws {
        lock.lock()
        commitCount += 1
        let shouldFail = failingCommitNumbers.contains(commitCount)
        lock.unlock()
        if shouldFail { throw OutcomeTestCommitError.injected }
        try AtomicInventorySnapshotCommitter(fileManager: .default).commit(data, to: destinationURL)
    }
}

private struct OutcomeTestCapacityProvider: StorageCapacityProvider {
    func availableBytes() throws -> Int64? { 1_000_000 }
}

private struct OutcomeTestDigestFactory: DigestFactory {
    func makeSession() -> any DigestSession { OutcomeTestDigestSession() }
}

private final class OutcomeTestDigestSession: DigestSession {
    func update(_ data: Data) throws {}
    func finalizeHexDigest() throws -> String { String(repeating: "d", count: 64) }
}

private struct OutcomeTestSourceAdapter: DocumentSourceAdapter {
    let data: Data

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        try body(OutcomeTestByteReader(data: data))
    }
}

private struct OutcomeTestByteReader: CoordinatedByteReader {
    let data: Data
    private let state = OutcomeTestReaderState()

    func read(maxBytes: Int) throws -> Data? {
        state.read(data)
    }
}

private final class OutcomeTestReaderState: @unchecked Sendable {
    private let lock = NSLock()
    private var consumed = false

    func read(_ data: Data) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard !consumed else { return nil }
        consumed = true
        return data
    }
}

private struct OutcomeTestReadyInspector: StagedMaterialInspector {
    func inspect(
        objectID: UUID,
        fileName: String,
        expectedByteCount: Int64,
        expectedSHA256: String
    ) throws -> InspectionStatus {
        .ready
    }
}

private final class OutcomeTestManagerReference: @unchecked Sendable {
    private let lock = NSLock()
    private var storedManager: ImportManager?

    func install(_ manager: ImportManager) {
        lock.lock()
        storedManager = manager
        lock.unlock()
    }

    func requestCancel(batchID: UUID) {
        lock.lock()
        let manager = storedManager
        lock.unlock()
        guard let manager else { return }

        let scheduled = DispatchSemaphore(value: 0)
        Task.detached(priority: .high) {
            scheduled.signal()
            await manager.cancel(batchID: batchID)
        }
        _ = scheduled.wait(timeout: .now() + 2)
    }
}

private struct OutcomeTestCancelOnInspectionInspector: StagedMaterialInspector {
    let onInspection: @Sendable () -> Void

    func inspect(
        objectID: UUID,
        fileName: String,
        expectedByteCount: Int64,
        expectedSHA256: String
    ) throws -> InspectionStatus {
        onInspection()
        return .ready
    }
}

private final class OutcomeTestTrackingSourceAdapter: DocumentSourceAdapter, @unchecked Sendable {
    private let sources: [UUID: Data]
    private let lock = NSLock()
    private var started: [UUID] = []

    init(sources: [UUID: Data]) {
        self.sources = sources
    }

    var startedSelectionIDs: [UUID] {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        lock.lock()
        started.append(selection.id)
        lock.unlock()
        guard let data = sources[selection.id] else {
            throw DocumentSourceAccessError.selectionUnavailable
        }
        return try body(OutcomeTestByteReader(data: data))
    }
}
