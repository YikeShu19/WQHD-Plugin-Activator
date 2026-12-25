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

        // The already-opened repository continues to use the original directory object D.
        try originalRepository.beginBatch(
            ImportBatchRecord(createdAtMilliseconds: 20, requestedItemCount: 1)
        )
        let repositoryAtQ = try JSONInventoryRepository(directoryURL: movedPath)
        let snapshotAtQ = try repositoryAtQ.loadSnapshot()
        XCTAssertTrue(snapshotAtQ.batches.contains { $0.id == batchID })
        XCTAssertEqual(snapshotAtQ.batches.count, 2)

        // A new repository opened at the recreated P sees D2, not the old repository's data.
        let repositoryAtRecreatedP = try JSONInventoryRepository(directoryURL: originalPath)
        XCTAssertTrue(try repositoryAtRecreatedP.loadSnapshot().batches.isEmpty)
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
        XCTAssertEqual(migrated.writerProtocolEpoch, 2)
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
        let lease = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: 1)
        )
        let batch = lease.batch
        let material = ImportedMaterialRecord(
            batchID: batch.id, selectionIndex: 0, createdAtMilliseconds: 2,
            safeDisplayName: "late.bin", declaredExtension: "bin", byteCount: 0,
            sha256: nil, stagedObjectID: nil, transferStatus: .failed, inspectionStatus: .notStarted
        )
        XCTAssertThrowsError(try repository.commitOutcome(material, issue: nil, generation: UUID())) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .staleGeneration)
        }
        XCTAssertEqual(
            try repository.requestCancellation(
                batchID: batch.id,
                generation: batch.generation,
                requestID: UUID()
            ),
            .accepted
        )
        try repository.commitTerminalBatch(batchID: batch.id, generation: batch.generation, status: .cancelled)
        XCTAssertThrowsError(try repository.commitOutcome(material, issue: nil, generation: batch.generation)) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .invalidBatchTransition)
        }
        XCTAssertThrowsError(try repository.commitTerminalBatch(batchID: batch.id, generation: batch.generation, status: .completed)) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .terminalBatchConflict)
        }
        lease.release()
        XCTAssertThrowsError(try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(
                id: batch.id,
                createdAtMilliseconds: batch.createdAtMilliseconds,
                requestedItemCount: batch.requestedItemCount
            )
        )) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .duplicateBatchID)
        }
    }
}
