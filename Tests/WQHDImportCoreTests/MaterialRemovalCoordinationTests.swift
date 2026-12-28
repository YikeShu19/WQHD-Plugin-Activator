import Foundation
import XCTest
@testable import WQHDImportCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

final class MaterialRemovalCoordinationTests: XCTestCase {
    func testTerminalRemovalPreservesImmutableOutcomeAndDeletesUnreferencedObject() async throws {
        let fixture = try makeFixture(materialCount: 1)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let objectID = UUID()
        let material = try makeStagedMaterial(batchID: fixture.batch.id, index: 0, objectID: objectID, id: fixture.queued[0].id)
        try FileManager.default.createDirectory(at: fixture.storeRoot.appendingPathComponent("objects"), withIntermediateDirectories: true)
        try Data([1, 2, 3, 4]).write(to: fixture.storeRoot.appendingPathComponent("objects/\(objectID.uuidString.lowercased())"))
        try fixture.repository.commitOutcome(material, issue: nil, generation: fixture.batch.generation)
        try fixture.repository.commitTerminalBatch(batchID: fixture.batch.id, generation: fixture.batch.generation, status: .completed)
        fixture.lease.release()
        let before = try XCTUnwrap(fixture.repository.loadSnapshot().batches.first?.terminalOutcome)
        let manager = makeManager(repository: fixture.repository, store: fixture.store)
        let result = try await manager.removeMaterial(id: material.id)
        let afterSnapshot = try fixture.repository.loadSnapshot()
        let after = try XCTUnwrap(afterSnapshot.batches.first?.terminalOutcome)
        XCTAssertEqual(result.objectDisposition, .deleted)
        XCTAssertEqual(after, before)
        XCTAssertTrue(afterSnapshot.materials.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: objectURL(fixture.storeRoot, objectID).path))
    }

    func testSharedObjectIsRetainedUntilLastMaterialReferenceIsRemoved() async throws {
        let fixture = try makeFixture(materialCount: 2)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let objectID = UUID()
        let first = try makeStagedMaterial(batchID: fixture.batch.id, index: 0, objectID: objectID, id: fixture.queued[0].id)
        let second = try makeStagedMaterial(batchID: fixture.batch.id, index: 1, objectID: objectID, id: fixture.queued[1].id)
        try Data([8, 7, 6, 5]).write(to: objectURL(fixture.storeRoot, objectID))
        try fixture.repository.commitOutcome(first, issue: nil, generation: fixture.batch.generation)
        try fixture.repository.commitOutcome(second, issue: nil, generation: fixture.batch.generation)
        try fixture.repository.commitTerminalBatch(batchID: fixture.batch.id, generation: fixture.batch.generation, status: .completed)
        fixture.lease.release()
        let manager = makeManager(repository: fixture.repository, store: fixture.store)

        let firstResult = try await manager.removeMaterial(id: first.id)
        XCTAssertEqual(firstResult.objectDisposition, .stillReferenced)
        XCTAssertTrue(FileManager.default.fileExists(atPath: objectURL(fixture.storeRoot, objectID).path))

        let secondResult = try await manager.removeMaterial(id: second.id)
        XCTAssertEqual(secondResult.objectDisposition, .deleted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: objectURL(fixture.storeRoot, objectID).path))
    }

    func testActiveBatchCannotBeRemoved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let store = try makeStore(root.appendingPathComponent("staging"))
        let batch = ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: 1, status: .importing)
        let queued = ImportedMaterialRecord(batchID: batch.id, selectionIndex: 0, createdAtMilliseconds: 1,
            safeDisplayName: "queued.bin", declaredExtension: "bin", byteCount: 0, sha256: nil,
            stagedObjectID: nil, transferStatus: .queued, inspectionStatus: .notStarted)
        let lease = try repository.beginBatchAndAcquireActivity(batch, initialMaterials: [queued])
        defer { lease.release() }
        let manager = makeManager(repository: repository, store: store)
        do {
            _ = try await manager.removeMaterial(id: queued.id)
            XCTFail("An active batch must reject material removal")
        } catch {
            XCTAssertEqual(error as? InventoryRepositoryError, .batchAlreadyActive)
        }
        XCTAssertEqual(try repository.loadSnapshot().materials, [queued])
    }

    func testManifestCommitFailureLeavesMaterialAndObjectUntouched() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let committer = RemovalFailingCommitter(failingCommitNumbers: [])
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"), snapshotCommitter: committer)
        let storeRoot = root.appendingPathComponent("staging", isDirectory: true)
        let store = try makeStore(storeRoot)
        let batch = ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: 1)
        let queued = ImportedMaterialRecord(batchID: batch.id, selectionIndex: 0, createdAtMilliseconds: 1,
            safeDisplayName: "file.bin", declaredExtension: "bin", byteCount: 0, sha256: nil,
            stagedObjectID: nil, transferStatus: .queued, inspectionStatus: .notStarted)
        let lease = try repository.beginBatchAndAcquireActivity(batch, initialMaterials: [queued])
        let objectID = UUID()
        let material = try makeStagedMaterial(batchID: batch.id, index: 0, objectID: objectID, id: queued.id)
        try Data([1, 2, 3]).write(to: objectURL(storeRoot, objectID))
        try repository.commitOutcome(material, issue: nil, generation: lease.generation)
        try repository.commitTerminalBatch(batchID: batch.id, generation: lease.generation, status: .completed)
        lease.release()
        // Commits: initial manifest, batch begin, material outcome, terminal outcome.
        // Fail the next commit, which is the material-row removal.
        committer.failNextCommit()
        let manager = makeManager(repository: repository, store: store)
        do {
            _ = try await manager.removeMaterial(id: material.id)
            XCTFail("Expected injected manifest commit failure")
        } catch {
            XCTAssertEqual(error as? RemovalCommitError, .injected)
        }
        XCTAssertEqual(try repository.loadSnapshot().materials, [material])
        XCTAssertTrue(FileManager.default.fileExists(atPath: objectURL(storeRoot, objectID).path))
    }

    func testUnsafeObjectTypeLeavesManifestRemovalCommittedAndReportsCleanupPending() async throws {
        let fixture = try makeFixture(materialCount: 1)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let objectID = UUID()
        let material = try makeStagedMaterial(
            batchID: fixture.batch.id, index: 0, objectID: objectID, id: fixture.queued[0].id
        )
        let fifoPath = objectURL(fixture.storeRoot, objectID).path
        XCTAssertEqual(fifoPath.withCString { mkfifo($0, mode_t(0o600)) }, 0)
        try fixture.repository.commitOutcome(material, issue: nil, generation: fixture.batch.generation)
        try fixture.repository.commitTerminalBatch(batchID: fixture.batch.id, generation: fixture.batch.generation, status: .completed)
        fixture.lease.release()

        let manager = makeManager(repository: fixture.repository, store: fixture.store)
        let result = try await manager.removeMaterial(id: material.id)
        XCTAssertEqual(result.objectDisposition, .cleanupPending)
        XCTAssertTrue(try fixture.repository.loadSnapshot().materials.isEmpty)
        var metadata = stat()
        XCTAssertEqual(fifoPath.withCString { lstat($0, &metadata) }, 0)
        XCTAssertEqual(metadata.st_mode & mode_t(S_IFMT), mode_t(S_IFIFO))
    }

    func testRecoveryBarrierBlocksObjectRemovalUntilImportTransactionEnds() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let storeRoot = root.appendingPathComponent("staging", isDirectory: true)
        let store = try makeStore(storeRoot)
        let objectID = UUID()
        try Data([4, 3, 2, 1]).write(to: objectURL(storeRoot, objectID))
        let transaction = try store.beginImportTransaction()
        let removalStarted = DispatchSemaphore(value: 0)
        let removalFinished = DispatchSemaphore(value: 0)
        let outcome = RemovalAsyncOutcome()
        DispatchQueue.global(qos: .userInitiated).async {
            removalStarted.signal()
            do {
                let result = try store.removeIfUnreferenced(objectID: objectID) { [] }
                outcome.set(result)
            } catch {
                outcome.set(error: String(describing: error))
            }
            removalFinished.signal()
        }
        XCTAssertEqual(removalStarted.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(removalFinished.wait(timeout: .now() + 0.15), .timedOut)
        transaction.release()
        XCTAssertEqual(removalFinished.wait(timeout: .now() + 3), .success)
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.result, .deleted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: objectURL(storeRoot, objectID).path))
    }

    func testSymlinkAndFIFOObjectsAreRejectedWithoutFollowingOrDeletingTargets() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let storeRoot = root.appendingPathComponent("staging", isDirectory: true)
        let store = try makeStore(storeRoot)
        let target = root.appendingPathComponent("target.bin")
        try Data([9, 9, 9]).write(to: target)
        let symlinkID = UUID()
        try FileManager.default.createSymbolicLink(at: objectURL(storeRoot, symlinkID), withDestinationURL: target)
        XCTAssertThrowsError(try store.removeIfUnreferenced(objectID: symlinkID) { [] })
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue((try FileManager.default.destinationOfSymbolicLink(atPath: objectURL(storeRoot, symlinkID).path)).isEmpty == false)

        let fifoID = UUID()
        let fifoPath = objectURL(storeRoot, fifoID).path
        let fifoResult = fifoPath.withCString { mkfifo($0, mode_t(0o600)) }
        XCTAssertEqual(fifoResult, 0)
        XCTAssertThrowsError(try store.removeIfUnreferenced(objectID: fifoID) { [] })
        var metadata = stat()
        XCTAssertEqual(fifoPath.withCString { lstat($0, &metadata) }, 0)
        XCTAssertEqual(metadata.st_mode & mode_t(S_IFMT), mode_t(S_IFIFO))
    }

    private func makeFixture(materialCount: Int) throws -> (
        root: URL, storeRoot: URL, store: LocalStagingStore, repository: JSONInventoryRepository,
        batch: ImportBatchRecord, queued: [ImportedMaterialRecord], lease: InventoryBatchActivityLease
    ) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let storeRoot = root.appendingPathComponent("staging", isDirectory: true)
        let store = try makeStore(storeRoot)
        let batch = ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: materialCount)
        let queued = (0..<materialCount).map { index in
            ImportedMaterialRecord(batchID: batch.id, selectionIndex: index, createdAtMilliseconds: 1,
                safeDisplayName: "file\(index).bin", declaredExtension: "bin", byteCount: 0, sha256: nil,
                stagedObjectID: nil, transferStatus: .queued, inspectionStatus: .notStarted)
        }
        let lease = try repository.beginBatchAndAcquireActivity(batch, initialMaterials: queued)
        return (root, storeRoot, store, repository, lease.batch, queued, lease)
    }

    private func makeStagedMaterial(batchID: UUID, index: Int, objectID: UUID, id: UUID = UUID()) throws -> ImportedMaterialRecord {
        ImportedMaterialRecord(id: id, batchID: batchID, selectionIndex: index, createdAtMilliseconds: 1,
            safeDisplayName: "staged\(index).bin", declaredExtension: "bin", byteCount: 4,
            sha256: String(repeating: "a", count: 64), stagedObjectID: objectID,
            transferStatus: .staged, inspectionStatus: .ready)
    }

    private func makeStore(_ root: URL) throws -> LocalStagingStore {
        try LocalStagingStore(rootURL: root, capacityProvider: RemovalCapacityProvider(), digestFactory: RemovalDigestFactory())
    }

    private func makeManager(repository: JSONInventoryRepository, store: LocalStagingStore) -> ImportManager {
        ImportManager(sourceAdapter: RemovalSourceAdapter(), stagingStore: store, repository: repository, inspector: RemovalInspector())
    }

    private func objectURL(_ root: URL, _ id: UUID) -> URL {
        root.appendingPathComponent("objects/\(id.uuidString.lowercased())")
    }
}

private enum RemovalCommitError: Error { case injected }

private final class RemovalFailingCommitter: InventorySnapshotCommitter, @unchecked Sendable {
    private let lock = NSLock()
    private var commitCount = 0
    private var failNumbers: Set<Int>
    init(failingCommitNumbers: Set<Int>) { failNumbers = failingCommitNumbers }
    func failNextCommit() {
        lock.lock(); failNumbers.insert(commitCount + 1); lock.unlock()
    }
    func commit(_ data: Data, to destinationURL: URL) throws {
        lock.lock(); commitCount += 1
        let shouldFail = failNumbers.contains(commitCount)
        lock.unlock()
        if shouldFail { throw RemovalCommitError.injected }
        try AtomicInventorySnapshotCommitter(fileManager: .default).commit(data, to: destinationURL)
    }
}

private struct RemovalCapacityProvider: StorageCapacityProvider {
    func availableBytes() throws -> Int64? { 1_000_000 }
}
private struct RemovalDigestFactory: DigestFactory {
    func makeSession() -> any DigestSession { RemovalDigestSession() }
}
private final class RemovalDigestSession: DigestSession {
    func update(_ data: Data) throws {}
    func finalizeHexDigest() throws -> String { String(repeating: "a", count: 64) }
}
private struct RemovalSourceAdapter: DocumentSourceAdapter {
    func withCoordinatedRead<Result>(selection: DocumentSelection, body: (any CoordinatedByteReader) throws -> Result) throws -> Result {
        try body(RemovalByteReader())
    }
}
private struct RemovalByteReader: CoordinatedByteReader {
    func read(maxBytes: Int) throws -> Data? { nil }
}
private struct RemovalInspector: StagedMaterialInspector {
    func inspect(objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String) throws -> InspectionStatus { .ready }
}
private final class RemovalAsyncOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var storedResult: StagingObjectRemovalResult?
    private var storedError: String?
    var result: StagingObjectRemovalResult? { lock.lock(); defer { lock.unlock() }; return storedResult }
    var error: String? { lock.lock(); defer { lock.unlock() }; return storedError }
    func set(_ value: StagingObjectRemovalResult) { lock.lock(); storedResult = value; lock.unlock() }
    func set(error: String) { lock.lock(); storedError = error; lock.unlock() }
}
