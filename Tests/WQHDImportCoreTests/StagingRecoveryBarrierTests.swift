import XCTest
@testable import WQHDImportCore

final class StagingRecoveryBarrierTests: XCTestCase {
    func testRecoveryReadsManifestAfterActiveImportTransactionCommits() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let stagingRoot = root.appendingPathComponent("staging", isDirectory: true)
        let inventoryRoot = root.appendingPathComponent("inventory", isDirectory: true)
        let store = try LocalStagingStore(
            rootURL: stagingRoot,
            capacityProvider: BarrierCapacityProvider(),
            digestFactory: BarrierDigestFactory()
        )
        let repository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let policy = ImportPolicy(
            version: 1,
            maxSingleItemBytes: 128,
            maxBatchItems: 1,
            maxBatchBytes: 128,
            minimumFreeSpaceReserveBytes: 0,
            copyChunkBytes: 4096,
            maxConcurrentCopies: 1
        )
        let selection = DocumentSelection(
            displayName: "barrier.bin",
            declaredExtension: "bin",
            reportedSize: 4
        )
        let transaction = try store.beginImportTransaction()
        defer { transaction.release() }

        var budget = try BatchBudget(policy: policy)
        let receipt = try store.stage(
            from: BarrierByteReader(data: Data([1, 2, 3, 4])),
            expectedSourceBytes: 4,
            policy: policy,
            budget: &budget
        )

        let batch = ImportBatchRecord(
            createdAtMilliseconds: 1,
            requestedItemCount: 1,
            status: .importing
        )
        try repository.beginBatch(batch)
        let material = ImportedMaterialRecord(
            batchID: batch.id,
            selectionIndex: 0,
            createdAtMilliseconds: 1,
            safeDisplayName: "barrier.bin",
            declaredExtension: "bin",
            byteCount: receipt.byteCount,
            sha256: receipt.sha256,
            stagedObjectID: receipt.stagedObjectID,
            transferStatus: .staged,
            inspectionStatus: .ready
        )

        let providerStarted = DispatchSemaphore(value: 0)
        let recoveryFinished = DispatchSemaphore(value: 0)
        let recoveryResult = BarrierRecoveryResult()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let summary = try store.recoverOrphanedObjects(
                    referencedIDsProvider: {
                        providerStarted.signal()
                        return try repository.referencedStagedObjectIDs()
                    },
                    minimumOrphanAge: 0
                )
                recoveryResult.set(summary: summary)
            } catch {
                recoveryResult.set(error: String(describing: error))
            }
            recoveryFinished.signal()
        }

        // The provider must not run while the active transaction owns the shared barrier.
        XCTAssertEqual(providerStarted.wait(timeout: .now() + 0.15), .timedOut)

        try repository.commitMaterial(material)
        transaction.release()

        XCTAssertEqual(providerStarted.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(recoveryFinished.wait(timeout: .now() + 3), .success)
        XCTAssertNil(recoveryResult.error)
        XCTAssertEqual(recoveryResult.summary?.removedOrphanCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: stagingRoot.appendingPathComponent(
                "objects/\(receipt.stagedObjectID.uuidString.lowercased())"
            ).path
        ))
        XCTAssertEqual(try repository.referencedStagedObjectIDs(), Set([receipt.stagedObjectID]))
    }
}

private struct BarrierCapacityProvider: StorageCapacityProvider {
    func availableBytes() throws -> Int64? { 1_000_000 }
}

private struct BarrierDigestFactory: DigestFactory {
    func makeSession() -> any DigestSession { BarrierDigestSession() }
}

private final class BarrierDigestSession: DigestSession {
    func update(_ data: Data) throws {}
    func finalizeHexDigest() throws -> String { String(repeating: "b", count: 64) }
}

private struct BarrierByteReader: CoordinatedByteReader {
    let data: Data
    private let state = BarrierByteReaderState()

    func read(maxBytes: Int) throws -> Data? {
        state.read(data)
    }
}

private final class BarrierByteReaderState: @unchecked Sendable {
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

private final class BarrierRecoveryResult: @unchecked Sendable {
    private let lock = NSLock()
    private var storedSummary: RecoverySummary?
    private var storedError: String?

    var summary: RecoverySummary? {
        lock.lock()
        defer { lock.unlock() }
        return storedSummary
    }

    var error: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }

    func set(summary: RecoverySummary) {
        lock.lock()
        storedSummary = summary
        lock.unlock()
    }

    func set(error: String) {
        lock.lock()
        storedError = error
        lock.unlock()
    }
}
