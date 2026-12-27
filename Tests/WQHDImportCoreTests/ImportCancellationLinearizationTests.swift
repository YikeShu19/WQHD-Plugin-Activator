import XCTest
@testable import WQHDImportCore

final class ImportCancellationLinearizationTests: XCTestCase {
    func testCancellationGateSkipsPublicationWhenCancellationWins() throws {
        let cancellation = ImportCancellation()
        cancellation.cancel()
        var published = false

        let committed = cancellation.performIfNotCancelled {
            published = true
        }

        XCTAssertFalse(committed)
        XCTAssertFalse(published)
    }

    func testCheckpointObservesLocalCancellationWithoutWaitingForPersistentProbeInterval() {
        let cancellation = ImportCancellation()
        let checkpoint = cancellation.makeCheckpoint(interval: 64)
        XCTAssertFalse(checkpoint())
        cancellation.cancel()
        XCTAssertTrue(checkpoint())
    }

    func testCancellationWaitsForPublicationAlreadyInsideGate() {
        let cancellation = ImportCancellation()
        let publicationEntered = DispatchSemaphore(value: 0)
        let allowPublicationToFinish = DispatchSemaphore(value: 0)
        let cancellationFinished = DispatchSemaphore(value: 0)
        let result = GatePublicationResult()

        DispatchQueue.global(qos: .userInitiated).async {
            let committed = cancellation.performIfNotCancelled {
                publicationEntered.signal()
                _ = allowPublicationToFinish.wait(timeout: .now() + 3)
            }
            result.set(committed)
        }

        XCTAssertEqual(publicationEntered.wait(timeout: .now() + 3), .success)
        DispatchQueue.global(qos: .userInitiated).async {
            cancellation.cancel()
            cancellationFinished.signal()
        }

        // Cancellation cannot pass the gate while publication is in progress.
        XCTAssertEqual(cancellationFinished.wait(timeout: .now() + 0.1), .timedOut)
        allowPublicationToFinish.signal()
        XCTAssertEqual(cancellationFinished.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(result.committed, true)
        XCTAssertTrue(cancellation.isCancelled)
    }

    func testImportCancellationDuringInspectionRemovesUnreferencedObject() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let action = CancellationAction()
        let selection = DocumentSelection(
            displayName: "cancel-during-inspection.bin",
            declaredExtension: "bin",
            reportedSize: 4
        )
        let stagingRoot = root.appendingPathComponent("staging")
        let inventoryRoot = root.appendingPathComponent("inventory")
        let store = try LocalStagingStore(
            rootURL: stagingRoot,
            capacityProvider: FixedCapacityProvider(),
            digestFactory: FixedDigestFactory()
        )
        let repository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let manager = ImportManager(
            sourceAdapter: FixedDocumentSourceAdapter(data: Data([1, 2, 3, 4])),
            stagingStore: store,
            repository: repository,
            inspector: CancellingInspector { action.cancel() }
        )

        let task = Task {
            try await manager.importBatch(
                selections: [selection],
                policy: ImportPolicy(
                    version: 1,
                    maxSingleItemBytes: 100,
                    maxBatchItems: 1,
                    maxBatchBytes: 100,
                    minimumFreeSpaceReserveBytes: 0,
                    copyChunkBytes: 4096,
                    maxConcurrentCopies: 1
                )
            )
        }
        action.install { task.cancel() }

        let result = try await task.value
        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.map(\.transferStatus), [.cancelled])
        XCTAssertNil(result.materials.first?.stagedObjectID)

        let objects = try FileManager.default.contentsOfDirectory(
            atPath: stagingRoot.appendingPathComponent("objects").path
        )
        XCTAssertTrue(objects.isEmpty)

        let snapshot = try repository.loadSnapshot()
        XCTAssertEqual(snapshot.batches.first?.status, .cancelled)
        XCTAssertEqual(snapshot.materials.map(\.transferStatus), [.cancelled])
        XCTAssertTrue(try repository.referencedStagedObjectIDs().isEmpty)
    }
}

private final class CancellationAction: @unchecked Sendable {
    private let condition = NSCondition()
    private var action: (@Sendable () -> Void)?

    func install(_ action: @escaping @Sendable () -> Void) {
        condition.lock()
        self.action = action
        condition.broadcast()
        condition.unlock()
    }

    func cancel() {
        condition.lock()
        while action == nil { condition.wait() }
        let current = action
        condition.unlock()
        current?()
    }
}

private struct FixedCapacityProvider: StorageCapacityProvider {
    func availableBytes() throws -> Int64? { 1_000_000 }
}

private struct FixedDigestFactory: DigestFactory {
    func makeSession() -> any DigestSession { FixedDigestSession() }
}

private final class FixedDigestSession: DigestSession {
    func update(_ data: Data) throws {}
    func finalizeHexDigest() throws -> String { String(repeating: "a", count: 64) }
}

private struct FixedDocumentSourceAdapter: DocumentSourceAdapter {
    let data: Data

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        try body(FixedByteReader(data: data, state: FixedByteReaderState()))
    }
}

private struct FixedByteReader: CoordinatedByteReader {
    let data: Data
    let state: FixedByteReaderState

    func read(maxBytes: Int) throws -> Data? {
        state.read(data: data)
    }
}

private final class FixedByteReaderState: @unchecked Sendable {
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

private struct CancellingInspector: StagedMaterialInspector {
    let onInspect: @Sendable () -> Void

    func inspect(
        objectID: UUID,
        fileName: String,
        expectedByteCount: Int64,
        expectedSHA256: String
    ) throws -> InspectionStatus {
        onInspect()
        return .ready
    }
}

private final class GatePublicationResult: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Bool?

    var committed: Bool? {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func set(_ value: Bool) {
        lock.lock()
        storedValue = value
        lock.unlock()
    }
}
