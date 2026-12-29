import XCTest
@testable import WQHDImportCore

final class InventorySchemaV2Tests: XCTestCase {
    func testRepositoryManifestAndLocksStayWithRenamedRootWhenOldPathIsRecreated() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let originalPath = parent.appendingPathComponent("P")
        let movedPath = parent.appendingPathComponent("Q")
        defer { try? FileManager.default.removeItem(at: parent) }
        try FileManager.default.createDirectory(at: originalPath, withIntermediateDirectories: true)

        let originalRepository = try JSONInventoryRepository(directoryURL: originalPath)
        let batchID = UUID()
        try originalRepository.beginBatch(
            ImportBatchRecord(id: batchID, createdAtMilliseconds: 10, requestedItemCount: 1)
        )

        try FileManager.default.moveItem(at: originalPath, to: movedPath)
        try FileManager.default.createDirectory(at: originalPath, withIntermediateDirectories: true)
        let foreignPartial = originalPath.appendingPathComponent(
            ".inventory-v1.json.\(UUID().uuidString.lowercased()).partial"
        )
        let foreignPartialBytes = Data("must-remain-in-recreated-directory".utf8)
        try foreignPartialBytes.write(to: foreignPartial)

        // The already-opened repository continues to use the original directory object D.
        try originalRepository.beginBatch(
            ImportBatchRecord(createdAtMilliseconds: 20, requestedItemCount: 1)
        )
        let repositoryAtQ = try JSONInventoryRepository(directoryURL: movedPath)
        let snapshotAtQ = try repositoryAtQ.loadSnapshot()
        XCTAssertTrue(snapshotAtQ.batches.contains { $0.id == batchID })
        XCTAssertEqual(snapshotAtQ.batches.count, 2)
        XCTAssertEqual(try Data(contentsOf: foreignPartial), foreignPartialBytes,
                       "Path-based partial cleanup must fail closed when P names D2")

        // A new repository opened at the recreated P sees D2, not the old repository's data.
        let repositoryAtRecreatedP = try JSONInventoryRepository(directoryURL: originalPath)
        XCTAssertTrue(try repositoryAtRecreatedP.loadSnapshot().batches.isEmpty)
    }


    func testFDRelativeCommitFailurePreservesTargetAndLeavesPartialForLaterRecovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("manifest.json")
        let marker = destination.appendingPathComponent("keep.txt")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let original = Data("preserve-existing-directory-content".utf8)
        try original.write(to: marker)

        let handle = try POSIXDirectoryHandle(rootURL: root)
        let committer = AtomicInventorySnapshotCommitter(fileManager: .default)
        XCTAssertThrowsError(try committer.commit(
            Data("replacement".utf8),
            directoryHandle: handle,
            destinationName: "manifest.json"
        ))
        XCTAssertEqual(try Data(contentsOf: marker), original)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.hasPrefix(".manifest.json.") && $0.hasSuffix(".partial") }
        XCTAssertEqual(leftovers.count, 1,
                       "The fd-relative failure path must not add unlink/unlinkat cleanup")
    }

    func testV1ImportingBatchMigratesOnceToV2AndBecomesInterrupted() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try JSONInventoryRepository(directoryURL: root)
        let batchID = UUID()
        let legacy = """
        {"schemaVersion":1,"batches":[{"id":"\(batchID.uuidString)","createdAtMilliseconds":10,"requestedItemCount":2,"status":"importing","materialIDs":[],"issueIDs":[]}],"materials":[],"issues":[]}
        """
        try Data(legacy.utf8).write(to: root.appendingPathComponent("inventory-v1.json"), options: .atomic)
        let migratedRepository = try JSONInventoryRepository(directoryURL: root)
        let migrated = try migratedRepository.loadSnapshot()
        XCTAssertEqual(migrated.schemaVersion, 2)
        XCTAssertEqual(migrated.writerProtocolEpoch, InventorySnapshot.currentWriterProtocolEpoch)
        XCTAssertEqual(migrated.batches.count, 1)
        XCTAssertEqual(migrated.batches[0].id, batchID)
        XCTAssertEqual(migrated.batches[0].status, .interrupted)
        XCTAssertEqual(migrated.issues.map(\.code), ["schema_migration_interrupted"])
        let generation = try XCTUnwrap(migrated.batches.first?.generation)
        let committedBytes = try Data(contentsOf: root.appendingPathComponent("inventory-v1.json"))
        let reopened = try JSONInventoryRepository(directoryURL: root)
        XCTAssertEqual(try reopened.loadSnapshot().batches.first?.generation, generation)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("inventory-v1.json")), committedBytes)
    }

    func testActiveLegacyWriterBlocksMigrationWithoutChangingV1Manifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let batchID = UUID()
        let repository = try JSONInventoryRepository(directoryURL: root)
        let active = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(id: batchID, createdAtMilliseconds: 1, requestedItemCount: 1)
        )
        let legacy = """
        {"schemaVersion":1,"batches":[{"id":"\(batchID.uuidString)","createdAtMilliseconds":10,"requestedItemCount":1,"status":"importing","materialIDs":[],"issueIDs":[]}],"materials":[],"issues":[]}
        """
        let manifest = root.appendingPathComponent("inventory-v1.json")
        try Data(legacy.utf8).write(to: manifest, options: .atomic)
        let before = try Data(contentsOf: manifest)
        XCTAssertThrowsError(try JSONInventoryRepository(directoryURL: root)) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .activeBatchBlocksMigration)
        }
        XCTAssertEqual(try Data(contentsOf: manifest), before)
        active.release()
    }

    func testGenerationMismatchAndTerminalBatchRejectLateMaterialCommit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(directoryURL: root)
        let batch = ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: 1)
        let queued = ImportedMaterialRecord(
            batchID: batch.id, selectionIndex: 0, createdAtMilliseconds: 2,
            safeDisplayName: "late.bin", declaredExtension: "bin", byteCount: 0,
            sha256: nil, stagedObjectID: nil, transferStatus: .queued, inspectionStatus: .notStarted
        )
        let lease = try repository.beginBatchAndAcquireActivity(batch, initialMaterials: [queued])
        let activeBatch = lease.batch
        let material = ImportedMaterialRecord(
            id: queued.id, batchID: activeBatch.id, selectionIndex: 0, createdAtMilliseconds: 2,
            safeDisplayName: "late.bin", declaredExtension: "bin", byteCount: 0,
            sha256: nil, stagedObjectID: nil, transferStatus: .failed, inspectionStatus: .notStarted
        )
        XCTAssertThrowsError(try repository.commitOutcome(material, issue: nil, generation: UUID())) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .staleGeneration)
        }
        XCTAssertEqual(
            try repository.requestCancellation(
                batchID: activeBatch.id,
                generation: activeBatch.generation,
                requestID: UUID()
            ),
            .accepted
        )
        let cancelled = ImportedMaterialRecord(
            id: queued.id, batchID: activeBatch.id, selectionIndex: 0, createdAtMilliseconds: 2,
            safeDisplayName: "late.bin", declaredExtension: "bin", byteCount: 0,
            sha256: nil, stagedObjectID: nil, transferStatus: .cancelled, inspectionStatus: .notStarted
        )
        try repository.commitCancelledOutcome(cancelled, generation: activeBatch.generation)
        try repository.commitTerminalBatch(batchID: activeBatch.id, generation: activeBatch.generation, status: .cancelled)
        XCTAssertThrowsError(try repository.commitOutcome(material, issue: nil, generation: activeBatch.generation)) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .invalidBatchTransition)
        }
        XCTAssertThrowsError(try repository.commitTerminalBatch(batchID: activeBatch.id, generation: activeBatch.generation, status: .completed)) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .terminalBatchConflict)
        }
        lease.release()
        XCTAssertThrowsError(try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(
                id: activeBatch.id,
                createdAtMilliseconds: activeBatch.createdAtMilliseconds,
                requestedItemCount: activeBatch.requestedItemCount
            )
        )) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .duplicateBatchID)
        }
    }
}
