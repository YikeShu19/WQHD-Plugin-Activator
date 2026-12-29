import XCTest
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import WQHDImportCore

final class ImportCoreTests: XCTestCase {
    private func policy(
        maxSingle: Int64 = 64,
        maxItems: Int = 3,
        maxBatch: Int64 = 100,
        reserve: Int64 = 10,
        chunk: Int = 4096,
        concurrency: Int = 1
    ) -> ImportPolicy {
        ImportPolicy(
            version: 1,
            maxSingleItemBytes: maxSingle,
            maxBatchItems: maxItems,
            maxBatchBytes: maxBatch,
            minimumFreeSpaceReserveBytes: reserve,
            copyChunkBytes: chunk,
            maxConcurrentCopies: concurrency
        )
    }

    func testRecommendedDraftIsValidButClearlyProposal() throws {
        XCTAssertNoThrow(try ImportPolicy.recommendedDraft.validate())
        XCTAssertEqual(ImportPolicy.recommendedDraft.maxBatchItems, 16)
        XCTAssertEqual(ImportPolicy.recommendedDraft.maxBatchBytes, 256 * 1024 * 1024)
    }

    func testSingleItemLimitCannotExceedP1Limit() {
        let p = policy(maxSingle: ImportPolicy.p1MaximumSingleItemBytes + 1)
        XCTAssertThrowsError(try p.validate()) {
            XCTAssertEqual($0 as? ImportPolicyError, .invalidSingleItemLimit)
        }
    }

    func testChunkSizeMustBeBounded() {
        XCTAssertThrowsError(try policy(chunk: 1024).validate())
        XCTAssertNoThrow(try policy(chunk: 4096).validate())
    }

    func testOnlyOneConcurrentCopyIsAllowed() {
        XCTAssertThrowsError(try policy(concurrency: 2).validate()) {
            XCTAssertEqual($0 as? ImportPolicyError, .concurrentCopyMustBeOne)
        }
    }

    func testBatchBudgetExactLimitsAndCommit() throws {
        var budget = try BatchBudget(policy: policy(maxSingle: 10, maxBatch: 15))
        try budget.beginItem()
        try budget.consume(10)
        try budget.finishItem()
        XCTAssertEqual(budget.committedBytes, 10)
        try budget.beginItem()
        try budget.consume(5)
        try budget.finishItem()
        XCTAssertEqual(budget.committedBytes, 15)
    }

    func testSingleItemLimitExceeded() throws {
        var budget = try BatchBudget(policy: policy(maxSingle: 10, maxBatch: 20))
        try budget.beginItem()
        XCTAssertThrowsError(try budget.consume(11)) {
            XCTAssertEqual($0 as? ImportBudgetError, .singleItemLimitExceeded)
        }
    }

    func testBatchByteLimitExceeded() throws {
        var budget = try BatchBudget(policy: policy(maxSingle: 20, maxBatch: 12))
        try budget.beginItem()
        try budget.consume(8)
        try budget.finishItem()
        try budget.beginItem()
        XCTAssertThrowsError(try budget.consume(5)) {
            XCTAssertEqual($0 as? ImportBudgetError, .batchByteLimitExceeded)
        }
    }

    func testAbortedPartialReleasesBytesButNotSelectionCount() throws {
        var budget = try BatchBudget(policy: policy(maxSingle: 20, maxItems: 2, maxBatch: 20))
        try budget.beginItem()
        try budget.consume(10)
        budget.abortCurrentItem()
        XCTAssertEqual(budget.committedBytes, 0)
        XCTAssertEqual(budget.selectedItemCount, 1)
        try budget.beginItem()
        XCTAssertThrowsError(try budget.beginItem())
    }

    func testConcurrentItemCannotBegin() throws {
        var budget = try BatchBudget(policy: policy())
        try budget.beginItem()
        XCTAssertThrowsError(try budget.beginItem()) {
            XCTAssertEqual($0 as? ImportBudgetError, .itemAlreadyInProgress)
        }
    }

    func testNegativeByteCountsRejected() throws {
        var budget = try BatchBudget(policy: policy())
        try budget.beginItem()
        XCTAssertThrowsError(try budget.consume(-1)) {
            XCTAssertEqual($0 as? ImportBudgetError, .invalidByteCount)
        }
    }

    func testCapacityGateAtExactReserveBoundary() {
        XCTAssertNoThrow(try StorageCapacityGate.validate(
            availableBytes: 100, expectedWriteBytes: 90, reserveBytes: 10
        ))
        XCTAssertThrowsError(try StorageCapacityGate.validate(
            availableBytes: 99, expectedWriteBytes: 90, reserveBytes: 10
        ))
    }

    func testCapacityGateFailsClosedWhenUnavailable() {
        XCTAssertThrowsError(try StorageCapacityGate.validate(
            availableBytes: nil, expectedWriteBytes: 0, reserveBytes: 0
        )) {
            XCTAssertEqual($0 as? ImportBudgetError, .capacityUnavailable)
        }
    }

    func testDisplayNameRemovesControlsSeparatorsAndBidiOverrides() {
        let name = SafeDisplayName.normalize("a/b\\c\u{202E}d\u{0000}")
        XCTAssertEqual(name, "abcd")
    }

    func testDisplayNameBoundsUnicodeScalarsAndHasFallback() {
        XCTAssertEqual(SafeDisplayName.normalize(String(repeating: "界", count: 300)).unicodeScalars.count, 256)
        XCTAssertEqual(SafeDisplayName.normalize("\u{0000}\n"), "未命名文件")
    }

    func testDisplayNameTruncationPreservesCompleteExtendedGraphemeClusters() {
        let familyEmoji = "👩‍👩‍👧‍👦"
        let raw = "A\(familyEmoji)B"
        let exactBudget = 1 + familyEmoji.unicodeScalars.count

        let exact = SafeDisplayName.normalize(raw, maximumScalars: exactBudget)
        XCTAssertEqual(exact, "A\(familyEmoji)")
        XCTAssertEqual(exact.unicodeScalars.count, exactBudget)
        XCTAssertEqual(SafeDisplayName.normalize(exact, maximumScalars: exactBudget), exact)

        let insufficient = SafeDisplayName.normalize(raw, maximumScalars: exactBudget - 1)
        XCTAssertEqual(insufficient, "A")

        let combiningCluster = "a\u{0338}"
        let combined = SafeDisplayName.normalize("X\(combiningCluster)Y", maximumScalars: 3)
        XCTAssertEqual(combined, "X\(combiningCluster)")
        XCTAssertEqual(combined.unicodeScalars.count, 3)

        let decomposed = "e\u{0301}"
        XCTAssertEqual(SafeDisplayName.normalize(decomposed), "é")
        XCTAssertEqual(
            SafeDisplayName.normalize(SafeDisplayName.normalize(decomposed)),
            "é"
        )
    }

    func testBatchStateDerivation() {
        let clean = MaterialOutcome(transfer: .staged, inspection: .ready)
        let unknown = MaterialOutcome(transfer: .staged, inspection: .unsupported)
        let failed = MaterialOutcome(transfer: .failed, inspection: .notStarted)
        XCTAssertEqual(ImportBatchStateDeriver.derive(
            requestedItemCount: 1, outcomes: [clean], isCancelled: false, isImporting: false
        ), .completed)
        XCTAssertEqual(ImportBatchStateDeriver.derive(
            requestedItemCount: 2, outcomes: [clean, unknown], isCancelled: false, isImporting: false
        ), .completedWithIssues)
        XCTAssertEqual(ImportBatchStateDeriver.derive(
            requestedItemCount: 1, outcomes: [failed], isCancelled: false, isImporting: false
        ), .failed)
        XCTAssertEqual(ImportBatchStateDeriver.derive(
            requestedItemCount: 2, outcomes: [clean], isCancelled: false, isImporting: false
        ), .importing)
        XCTAssertEqual(ImportBatchStateDeriver.derive(
            requestedItemCount: 2,
            outcomes: [clean, MaterialOutcome(transfer: .queued, inspection: .notStarted)],
            isCancelled: false, isImporting: false
        ), .importing)
        XCTAssertEqual(ImportBatchStateDeriver.derive(
            requestedItemCount: 1,
            outcomes: [MaterialOutcome(transfer: .reading, inspection: .notStarted)],
            isCancelled: false, isImporting: false
        ), .importing)
        XCTAssertEqual(ImportBatchStateDeriver.derive(
            requestedItemCount: 1, outcomes: [clean], isCancelled: true, isImporting: false
        ), .cancelled)
    }

    func testInventoryOrderingIsDeterministic() {
        let a = InventorySortKey(createdAtMilliseconds: 10, batchID: "a", selectionIndex: 1)
        let b = InventorySortKey(createdAtMilliseconds: 10, batchID: "b", selectionIndex: 0)
        let c = InventorySortKey(createdAtMilliseconds: 10, batchID: "b", selectionIndex: 2)
        XCTAssertTrue(InventoryOrdering.lessThan(a, b))
        XCTAssertTrue(InventoryOrdering.lessThan(b, c))
        XCTAssertFalse(InventoryOrdering.lessThan(c, b))
    }
}

private struct FixedCapacityProvider: StorageCapacityProvider {
    let capacity: Int64?
    func availableBytes() throws -> Int64? { capacity }
}

private final class TestDigestSession: DigestSession {
    private var state: UInt64 = 14_695_981_039_346_656_037
    private var shouldFail: Bool

    init(shouldFail: Bool = false) { self.shouldFail = shouldFail }

    func update(_ data: Data) throws {
        if shouldFail { throw TestFailure.injectedDigestFailure }
        for byte in data {
            state ^= UInt64(byte)
            state = state &* 1_099_511_628_211
        }
    }

    func finalizeHexDigest() throws -> String {
        if shouldFail { throw TestFailure.injectedDigestFailure }
        // Test-only deterministic 64-hex output; not SHA-256.
        return String(repeating: String(format: "%016llx", state), count: 4)
    }
}

private struct TestDigestFactory: DigestFactory {
    let shouldFail: Bool
    func makeSession() -> any DigestSession { TestDigestSession(shouldFail: shouldFail) }
}

private final class FileHandleChunkReader: CoordinatedByteReader {
    private let handle: FileHandle
    init(url: URL) throws { self.handle = try FileHandle(forReadingFrom: url) }
    deinit { try? handle.close() }
    func read(maxBytes: Int) throws -> Data? {
        try handle.read(upToCount: maxBytes)
    }
}

private struct CountingDigestFactory: DigestFactory {
    func makeSession() -> any DigestSession { CountingDigestSession() }
}

private final class ChunkReader: CoordinatedByteReader {
    private let chunks: [Data]
    private var index = 0
    private let failAtIndex: Int?

    init(data: Data, chunkSize: Int, failAtIndex: Int? = nil) {
        self.chunks = stride(from: 0, to: data.count, by: chunkSize).map { offset in
            data.subdata(in: offset..<min(offset + chunkSize, data.count))
        }
        self.failAtIndex = failAtIndex
    }

    func read(maxBytes: Int) throws -> Data? {
        if index == failAtIndex { throw TestFailure.injectedReadFailure }
        guard index < chunks.count else { return nil }
        let chunk = chunks[index]
        index += 1
        return chunk
    }
}


private final class GeneratedChunkReader: CoordinatedByteReader {
    private var remaining: Int64
    private let byte: UInt8

    init(totalBytes: Int64, byte: UInt8 = 0) {
        self.remaining = totalBytes
        self.byte = byte
    }

    func read(maxBytes: Int) throws -> Data? {
        guard remaining > 0 else { return nil }
        let count = Int(min(remaining, Int64(maxBytes)))
        remaining -= Int64(count)
        return Data(repeating: byte, count: count)
    }
}

private final class CountingDigestSession: DigestSession {
    private var total: UInt64 = 0
    func update(_ data: Data) throws { total &+= UInt64(data.count) }
    func finalizeHexDigest() throws -> String {
        String(repeating: String(format: "%016llx", total), count: 4)
    }
}



private final class GeneratedDocumentSourceAdapter: DocumentSourceAdapter, Sendable {
    private let sizes: [UUID: Int64]
    init(sizes: [UUID: Int64]) { self.sizes = sizes }
    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        guard let size = sizes[selection.id] else { throw DocumentSourceAccessError.selectionUnavailable }
        return try body(GeneratedChunkReader(totalBytes: size))
    }
}

private final class ConcurrencyTrackingDocumentSourceAdapter: DocumentSourceAdapter, @unchecked Sendable {
    private let sources: [UUID: Data]
    private let lock = NSLock()
    private var activeReads = 0
    private var maximumActiveReads = 0
    private var startedIDs: [UUID] = []
    private var completedIDs: [UUID] = []

    init(sources: [UUID: Data]) { self.sources = sources }

    var maximumObservedActiveReads: Int {
        lock.lock(); defer { lock.unlock() }
        return maximumActiveReads
    }

    var startedSelectionIDs: [UUID] {
        lock.lock(); defer { lock.unlock() }
        return startedIDs
    }

    var completedSelectionIDs: [UUID] {
        lock.lock(); defer { lock.unlock() }
        return completedIDs
    }

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        guard let data = sources[selection.id] else {
            throw DocumentSourceAccessError.selectionUnavailable
        }
        lock.lock()
        activeReads += 1
        maximumActiveReads = max(maximumActiveReads, activeReads)
        startedIDs.append(selection.id)
        lock.unlock()
        defer {
            lock.lock()
            activeReads -= 1
            completedIDs.append(selection.id)
            lock.unlock()
        }
        return try body(ChunkReader(data: data, chunkSize: 1024))
    }
}

private enum TestFailure: Error, Equatable {
    case injectedDigestFailure
    case injectedReadFailure
    case injectedCommitFailure
    case injectedRecoveryFailure
    case injectedCleanupFailure
}

private final class OversizedChunkReader: CoordinatedByteReader {
    private var emitted = false
    func read(maxBytes: Int) throws -> Data? {
        guard !emitted else { return nil }
        emitted = true
        return Data(repeating: 1, count: maxBytes + 1)
    }
}

extension ImportCoreTests {
    private func makeStore(
        at root: URL,
        capacity: Int64? = 10_000_000,
        digestFailure: Bool = false
    ) throws -> LocalStagingStore {
        try LocalStagingStore(
            rootURL: root,
            capacityProvider: FixedCapacityProvider(capacity: capacity),
            digestFactory: TestDigestFactory(shouldFail: digestFailure)
        )
    }

    private func testPolicy(single: Int64 = 64, batch: Int64 = 100, reserve: Int64 = 10) -> ImportPolicy {
        ImportPolicy(
            version: 1,
            maxSingleItemBytes: single,
            maxBatchItems: 3,
            maxBatchBytes: batch,
            minimumFreeSpaceReserveBytes: reserve,
            copyChunkBytes: 4096,
            maxConcurrentCopies: 1
        )
    }

    func testStagingStoreCopiesChunksAndReturnsOpaqueObjectID() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let data = Data((0..<9000).map { UInt8($0 % 251) })
        let reader = ChunkReader(data: data, chunkSize: 2048)
        var budget = try BatchBudget(policy: testPolicy(single: 12_000, batch: 12_000))

        let receipt = try store.stage(
            from: reader, expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 12_000, batch: 12_000), budget: &budget
        )
        XCTAssertEqual(receipt.byteCount, Int64(data.count))
        XCTAssertEqual(receipt.sha256.count, 64)
        let stored = try store.withReadOnlyData(objectID: receipt.stagedObjectID) { $0 }
        XCTAssertEqual(stored, data)
        XCTAssertEqual(budget.committedBytes, Int64(data.count))
        XCTAssertFalse(root.path.contains(receipt.stagedObjectID.uuidString))
    }

    func testStagingStoreFailsClosedWhenRootPathIsReplacedAfterInitialization() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("P")
        let moved = parent.appendingPathComponent("Q")
        defer { try? FileManager.default.removeItem(at: parent) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try makeStore(at: root)

        try FileManager.default.moveItem(at: root, to: moved)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("tmp"), withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("objects"), withIntermediateDirectories: true
        )

        let data = Data([1, 2, 3, 4])
        let policy = testPolicy(single: 64, batch: 100, reserve: 0)
        var budget = try BatchBudget(policy: policy)
        XCTAssertThrowsError(try store.stage(
            from: ChunkReader(data: data, chunkSize: 2),
            expectedSourceBytes: Int64(data.count),
            policy: policy,
            budget: &budget
        )) {
            XCTAssertEqual($0 as? StagingStoreError, .coordinationFailed(ESTALE))
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("tmp"), includingPropertiesForKeys: nil
        ).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("objects"), includingPropertiesForKeys: nil
        ).isEmpty)

        // Reopening through the moved path pins the original directory and remains usable.
        let reopened = try makeStore(at: moved)
        var reopenedBudget = try BatchBudget(policy: policy)
        let receipt = try reopened.stage(
            from: ChunkReader(data: data, chunkSize: 2),
            expectedSourceBytes: Int64(data.count),
            policy: policy,
            budget: &reopenedBudget
        )
        XCTAssertEqual(
            try reopened.withReadOnlyData(objectID: receipt.stagedObjectID) { $0 },
            data
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(
            at: moved.appendingPathComponent("objects"), includingPropertiesForKeys: nil
        ).count, 1)
    }

    func testStagingStoreFailsClosedWhenTemporaryDirectoryIsReplaced() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("root")
        let moved = parent.appendingPathComponent("tmp-original")
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = try makeStore(at: root)

        try FileManager.default.moveItem(at: root.appendingPathComponent("tmp"), to: moved)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("tmp"), withIntermediateDirectories: false
        )

        let data = Data([1, 2, 3])
        let policy = testPolicy(single: 64, batch: 100, reserve: 0)
        var budget = try BatchBudget(policy: policy)
        XCTAssertThrowsError(try store.stage(
            from: ChunkReader(data: data, chunkSize: 2),
            expectedSourceBytes: Int64(data.count),
            policy: policy,
            budget: &budget
        )) {
            XCTAssertEqual($0 as? StagingStoreError, .coordinationFailed(ESTALE))
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("tmp"), includingPropertiesForKeys: nil
        ).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            at: moved, includingPropertiesForKeys: nil
        ).isEmpty)
    }

    func testStagingStoreFailsClosedWhenObjectsDirectoryIsReplaced() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = parent.appendingPathComponent("root")
        let moved = parent.appendingPathComponent("objects-original")
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = try makeStore(at: root)
        let data = Data([4, 5, 6])
        let policy = testPolicy(single: 64, batch: 100, reserve: 0)
        var budget = try BatchBudget(policy: policy)
        let receipt = try store.stage(
            from: ChunkReader(data: data, chunkSize: 2),
            expectedSourceBytes: Int64(data.count),
            policy: policy,
            budget: &budget
        )

        try FileManager.default.moveItem(at: root.appendingPathComponent("objects"), to: moved)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("objects"), withIntermediateDirectories: false
        )

        XCTAssertThrowsError(try store.withReadOnlyData(objectID: receipt.stagedObjectID) { $0 }) {
            XCTAssertEqual($0 as? StagingStoreError, .coordinationFailed(ESTALE))
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("objects"), includingPropertiesForKeys: nil
        ).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: moved.appendingPathComponent(receipt.stagedObjectID.uuidString.lowercased()).path
        ))
    }

    func testStagingStoreRejectsEmptyInputAndCleansPartial() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        var budget = try BatchBudget(policy: testPolicy())
        XCTAssertThrowsError(try store.stage(
            from: ChunkReader(data: Data(), chunkSize: 4096), expectedSourceBytes: 0,
            policy: testPolicy(), budget: &budget
        ))
        let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tmp").path)
        XCTAssertTrue(files.isEmpty)
        XCTAssertEqual(budget.committedBytes, 0)
        XCTAssertNil(budget.currentItemBytes)
    }

    func testStagingStoreDigestFailureDoesNotCommitObject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root, digestFailure: true)
        let data = Data(repeating: 7, count: 5000)
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        XCTAssertThrowsError(try store.stage(
            from: ChunkReader(data: data, chunkSize: 4096), expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget
        ))
        let objects = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("objects").path)
        let partials = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tmp").path)
        XCTAssertTrue(objects.isEmpty)
        XCTAssertTrue(partials.isEmpty)
        XCTAssertEqual(budget.committedBytes, 0)
    }

    func testStagingStoreSourceLengthMismatchCleansPartial() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let data = Data(repeating: 1, count: 5000)
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        XCTAssertThrowsError(try store.stage(
            from: ChunkReader(data: data, chunkSize: 4096), expectedSourceBytes: 4999,
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget
        ))
        let objects = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("objects").path)
        let partials = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tmp").path)
        XCTAssertTrue(objects.isEmpty)
        XCTAssertTrue(partials.isEmpty)
        XCTAssertEqual(budget.committedBytes, 0)
    }

    func testStagingStoreRejectsReaderChunkLargerThanRequestedMaximum() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        XCTAssertThrowsError(try store.stage(
            from: OversizedChunkReader(), expectedSourceBytes: nil,
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget
        ))
        let partials = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tmp").path)
        XCTAssertTrue(partials.isEmpty)
        XCTAssertEqual(budget.committedBytes, 0)
    }

    func testStagingStorePreflightsKnownFileSizeAgainstReserve() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root, capacity: 100)
        var budget = try BatchBudget(policy: testPolicy(single: 80, batch: 80, reserve: 30))
        XCTAssertThrowsError(try store.stage(
            from: ChunkReader(data: Data(repeating: 1, count: 80), chunkSize: 4096),
            expectedSourceBytes: 80,
            policy: testPolicy(single: 80, batch: 80, reserve: 30), budget: &budget
        ))
        let partials = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tmp").path)
        XCTAssertTrue(partials.isEmpty)
        XCTAssertEqual(budget.selectedItemCount, 0)
    }

    func testStagingStoreFailsClosedOnUnknownCapacity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root, capacity: nil)
        let data = Data(repeating: 2, count: 4096)
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        XCTAssertThrowsError(try store.stage(
            from: ChunkReader(data: data, chunkSize: 4096), expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget
        ))
        let objects = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("objects").path)
        XCTAssertTrue(objects.isEmpty)
    }

    func testStagingStoreStopsAtSingleItemLimit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let data = Data(repeating: 3, count: 100)
        var budget = try BatchBudget(policy: testPolicy(single: 64, batch: 100))
        XCTAssertThrowsError(try store.stage(
            from: ChunkReader(data: data, chunkSize: 32), expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 64, batch: 100), budget: &budget
        ))
        let objects = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("objects").path)
        let partials = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tmp").path)
        XCTAssertTrue(objects.isEmpty)
        XCTAssertTrue(partials.isEmpty)
    }

    func testRecoveryRemovesPartialsAndUnreferencedObjects() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let data = Data(repeating: 4, count: 4096)
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        let receipt = try store.stage(
            from: ChunkReader(data: data, chunkSize: 4096), expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget
        )
        let tempID = UUID()
        let temp = root.appendingPathComponent("tmp").appendingPathComponent(tempID.uuidString.lowercased() + ".partial")
        XCTAssertTrue(FileManager.default.createFile(atPath: temp.path, contents: Data([1])))
        let orphanID = UUID()
        let orphan = root.appendingPathComponent("objects").appendingPathComponent(orphanID.uuidString.lowercased())
        XCTAssertTrue(FileManager.default.createFile(atPath: orphan.path, contents: Data([2])))

        let summary = try store.recoverOrphanedObjects(referencedIDsProvider: { Set([receipt.stagedObjectID]) }, minimumOrphanAge: 0)
        XCTAssertEqual(summary.removedPartialCount, 1)
        XCTAssertEqual(summary.removedOrphanCount, 1)
        let stored = try store.withReadOnlyData(objectID: receipt.stagedObjectID) { $0 }
        XCTAssertEqual(stored, data)
    }

    func testStagingStoreReadInterruptionCleansPartialAndReleasesBudget() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let data = Data(repeating: 9, count: 9000)
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        XCTAssertThrowsError(try store.stage(
            from: ChunkReader(data: data, chunkSize: 4096, failAtIndex: 1),
            expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget
        ))
        let objects = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("objects").path)
        let partials = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tmp").path)
        XCTAssertTrue(objects.isEmpty)
        XCTAssertTrue(partials.isEmpty)
        XCTAssertEqual(budget.committedBytes, 0)
        XCTAssertNil(budget.currentItemBytes)
    }

    func testRemoveOnlyDeletesSelectedStagedObject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let data = Data(repeating: 5, count: 4096)
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        let receipt = try store.stage(
            from: ChunkReader(data: data, chunkSize: 4096), expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget
        )
        try store.remove(objectID: receipt.stagedObjectID)
        XCTAssertThrowsError(try store.withReadOnlyData(objectID: receipt.stagedObjectID) { $0 })
        XCTAssertNoThrow(try store.remove(objectID: receipt.stagedObjectID))
    }
}


private enum CoordinatedReadLifecycleBehavior {
    case coordinationFailure
    case readerFailure
    case taskCancellation
}

private final class CoordinatedReadLifecycleAdapter: DocumentSourceAdapter, @unchecked Sendable {
    private let behavior: CoordinatedReadLifecycleBehavior
    private let lock = NSLock()
    private var trace: [String] = []

    init(behavior: CoordinatedReadLifecycleBehavior) { self.behavior = behavior }

    var events: [String] {
        lock.lock(); defer { lock.unlock() }
        return trace
    }

    private func record(_ event: String) {
        lock.lock(); trace.append(event); lock.unlock()
    }

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        record("scope.begin")
        defer { record("scope.end") }

        if case .coordinationFailure = behavior {
            record("coordination.throw")
            throw DocumentSourceAccessError.coordinationFailed(nil)
        }

        record("body.enter")
        let reader = LifecycleTracingReader(behavior: behavior) { [weak self] event in
            self?.record(event)
        }
        return try body(reader)
    }
}

private final class LifecycleTracingReader: CoordinatedByteReader {
    private let behavior: CoordinatedReadLifecycleBehavior
    private let record: (String) -> Void
    private var emitted = false

    init(
        behavior: CoordinatedReadLifecycleBehavior,
        record: @escaping (String) -> Void
    ) {
        self.behavior = behavior
        self.record = record
    }

    func read(maxBytes: Int) throws -> Data? {
        record("reader.read")
        guard !emitted else { return nil }
        emitted = true
        switch behavior {
        case .coordinationFailure:
            return nil
        case .readerFailure:
            throw TestFailure.injectedReadFailure
        case .taskCancellation:
            withUnsafeCurrentTask { $0?.cancel() }
            return Data([0x41, 0x42, 0x43, 0x44])
        }
    }
}

private final class FailOncePartialRemovalFileManager: FileManager, @unchecked Sendable {
    private let failureLock = NSLock()
    private var shouldFail = true

    override init() {
        super.init()
    }

    override func removeItem(at URL: URL) throws {
        failureLock.lock()
        let fail = shouldFail && URL.lastPathComponent.hasSuffix(".partial")
        if fail { shouldFail = false }
        failureLock.unlock()

        if fail { throw TestFailure.injectedRecoveryFailure }
        try super.removeItem(at: URL)
    }
}

private final class FakeDocumentSourceAdapter: DocumentSourceAdapter, @unchecked Sendable {
    private let sources: [UUID: Data]
    private let accessAllowed: Bool
    private let lock = NSLock()
    private var starts = 0
    private var stops = 0
    var startCount: Int { lock.lock(); defer { lock.unlock() }; return starts }
    var stopCount: Int { lock.lock(); defer { lock.unlock() }; return stops }

    init(sources: [UUID: Data], accessAllowed: Bool = true) {
        self.sources = sources
        self.accessAllowed = accessAllowed
    }

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        guard accessAllowed else { throw DocumentSourceAccessError.accessDenied }
        guard let data = sources[selection.id] else {
            throw DocumentSourceAccessError.selectionUnavailable
        }
        lock.lock(); starts += 1; lock.unlock()
        defer { lock.lock(); stops += 1; lock.unlock() }
        return try body(ChunkReader(data: data, chunkSize: 1024))
    }
}

extension ImportCoreTests {
    func testDocumentSourceAdapterReleasesScopeWhenBodySucceeds() throws {
        let selection = DocumentSelection(displayName: "plugin.dylib", declaredExtension: "dylib", reportedSize: 4)
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data([1, 2, 3, 4])])
        let count = try adapter.withCoordinatedRead(selection: selection) { reader in
            var total = 0
            while let data = try reader.read(maxBytes: 2) { total += data.count }
            return total
        }
        XCTAssertEqual(count, 4)
        XCTAssertEqual(adapter.startCount, 1)
        XCTAssertEqual(adapter.stopCount, 1)
    }

    func testDocumentSourceAdapterReleasesScopeWhenBodyThrows() {
        let selection = DocumentSelection(displayName: "plugin.dylib", declaredExtension: "dylib", reportedSize: 4)
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data([1, 2, 3, 4])])
        XCTAssertThrowsError(try adapter.withCoordinatedRead(selection: selection) { _ in
            throw TestFailure.injectedReadFailure
        })
        XCTAssertEqual(adapter.startCount, 1)
        XCTAssertEqual(adapter.stopCount, 1)
    }

    func testImportManagerClosesCoordinatedReadScopeAfterCoordinationFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let selection = DocumentSelection(displayName: "coordination-failure.bin", declaredExtension: "bin", reportedSize: nil)
        let adapter = CoordinatedReadLifecycleAdapter(behavior: .coordinationFailure)
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: try makeStore(at: root.appendingPathComponent("staging")),
            repository: try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory")),
            inspector: ReadyInspector()
        )

        let result = try await manager.importBatch(
            selections: [selection], policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.batch.status, .failed)
        XCTAssertEqual(result.materials.first?.transferStatus, .failed)
        XCTAssertEqual(adapter.events, ["scope.begin", "coordination.throw", "scope.end"])
    }

    func testImportManagerClosesCoordinatedReadScopeAfterReaderThrows() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let selection = DocumentSelection(displayName: "reader-failure.bin", declaredExtension: "bin", reportedSize: nil)
        let adapter = CoordinatedReadLifecycleAdapter(behavior: .readerFailure)
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: try makeStore(at: root.appendingPathComponent("staging")),
            repository: try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory")),
            inspector: ReadyInspector()
        )

        let result = try await manager.importBatch(
            selections: [selection], policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.batch.status, .failed)
        XCTAssertEqual(result.materials.first?.transferStatus, .failed)
        XCTAssertEqual(adapter.events, ["scope.begin", "body.enter", "reader.read", "scope.end"])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("staging/tmp").path
        ).isEmpty)
    }

    func testImportManagerClosesCoordinatedReadScopeAfterTaskCancellation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let selection = DocumentSelection(displayName: "cancelled.bin", declaredExtension: "bin", reportedSize: nil)
        let adapter = CoordinatedReadLifecycleAdapter(behavior: .taskCancellation)
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: try makeStore(at: root.appendingPathComponent("staging")),
            repository: try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory")),
            inspector: ReadyInspector()
        )

        let result = try await manager.importBatch(
            selections: [selection], policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.first?.transferStatus, .cancelled)
        XCTAssertEqual(adapter.events, ["scope.begin", "body.enter", "reader.read", "scope.end"])
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("staging/tmp").path
        ).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("staging/objects").path
        ).isEmpty)
    }

    func testDocumentSourceAdapterDenialDoesNotOpenScope() {
        let selection = DocumentSelection(displayName: "plugin.dylib", declaredExtension: "dylib", reportedSize: 4)
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data([1, 2, 3, 4])], accessAllowed: false)
        XCTAssertThrowsError(try adapter.withCoordinatedRead(selection: selection) { _ in true })
        XCTAssertEqual(adapter.startCount, 0)
        XCTAssertEqual(adapter.stopCount, 0)
    }

    func testJSONInventoryRepositoryPersistsAndReloadsSnapshot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(directoryURL: root)
        let batch = ImportBatchRecord(createdAtMilliseconds: 10, requestedItemCount: 1)
        try repository.insertBatchForTesting(batch)
        let material = ImportedMaterialRecord(
            batchID: batch.id, selectionIndex: 0, createdAtMilliseconds: 11,
            safeDisplayName: "demo.dylib", declaredExtension: "dylib", byteCount: 4,
            sha256: String(repeating: "a", count: 64), stagedObjectID: UUID(),
            transferStatus: .staged, inspectionStatus: .notStarted
        )
        try repository.commitMaterial(material)
        let reopened = try JSONInventoryRepository(directoryURL: root)
        let snapshot = try reopened.loadSnapshot()
        XCTAssertEqual(snapshot.batches.count, 1)
        XCTAssertEqual(snapshot.materials, [material])
        XCTAssertEqual(snapshot.batches[0].materialIDs, [material.id])
    }

    func testJSONInventoryRepositoryRejectsUnsupportedSchemaWithoutOverwriting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(directoryURL: root)
        let manifest = root.appendingPathComponent("inventory-v1.json")
        let unsupported = Data("{\"schemaVersion\":999,\"batches\":[],\"materials\":[],\"issues\":[]}".utf8)
        try unsupported.write(to: manifest, options: [.atomic])
        XCTAssertThrowsError(try repository.loadSnapshot()) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .unsupportedSchema(999))
        }
        XCTAssertEqual(try Data(contentsOf: manifest), unsupported)
    }

    func testJSONInventoryRepositoryRejectsStagedMaterialWithoutDigestOrObject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(directoryURL: root)
        let batch = ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: 1)
        try repository.insertBatchForTesting(batch)
        let invalid = ImportedMaterialRecord(
            batchID: batch.id, selectionIndex: 0, createdAtMilliseconds: 2,
            safeDisplayName: "bad.bin", declaredExtension: nil, byteCount: 3,
            sha256: nil, stagedObjectID: nil, transferStatus: .staged, inspectionStatus: .notStarted
        )
        XCTAssertThrowsError(try repository.commitMaterial(invalid)) {
            XCTAssertEqual($0 as? InventoryRepositoryError, .invalidMaterialRecord)
        }
        XCTAssertTrue(try repository.loadSnapshot().materials.isEmpty)
    }

    func testJSONInventoryRepositoryRemovalReturnsObjectIDAndDropsReference() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(directoryURL: root)
        let batch = ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: 1)
        try repository.insertBatchForTesting(batch)
        let objectID = UUID()
        let material = ImportedMaterialRecord(
            batchID: batch.id, selectionIndex: 0, createdAtMilliseconds: 2,
            safeDisplayName: "remove.bin", declaredExtension: nil, byteCount: 1,
            sha256: String(repeating: "b", count: 64), stagedObjectID: objectID,
            transferStatus: .staged, inspectionStatus: .notStarted
        )
        try repository.commitMaterial(material)
        try repository.commitTerminalBatch(
            batchID: batch.id, generation: batch.generation, status: .completed
        )
        let removed = try repository.removeMaterial(id: material.id)
        XCTAssertEqual(removed.stagedObjectID, objectID)
        XCTAssertFalse(try repository.referencedStagedObjectIDs().contains(objectID))
    }

    func testJSONInventoryRepositorySortsMaterialsDeterministically() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(directoryURL: root)
        let batch = ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: 2)
        try repository.insertBatchForTesting(batch)
        func material(_ index: Int) -> ImportedMaterialRecord {
            ImportedMaterialRecord(
                batchID: batch.id, selectionIndex: index, createdAtMilliseconds: 2,
                safeDisplayName: "item\(index)", declaredExtension: nil, byteCount: 1,
                sha256: String(repeating: "c", count: 64), stagedObjectID: UUID(),
                transferStatus: .staged, inspectionStatus: .notStarted
            )
        }
        let second = material(1)
        let first = material(0)
        try repository.commitMaterial(second)
        try repository.commitMaterial(first)
        XCTAssertEqual(try repository.loadSnapshot().materials.map(\.selectionIndex), [0, 1])
    }
}

private final class CancellingChunkReader: CoordinatedByteReader {
    private let cancellation: ImportCancellation
    private var emitted = false
    init(cancellation: ImportCancellation) { self.cancellation = cancellation }
    func read(maxBytes: Int) throws -> Data? {
        guard !emitted else { return nil }
        emitted = true
        cancellation.cancel()
        return Data(repeating: 8, count: min(maxBytes, 1024))
    }
}

extension ImportCoreTests {
    func testStagingStoreCancellationCleansCurrentPartial() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let cancellation = ImportCancellation()
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        XCTAssertThrowsError(try store.stage(
            from: CancellingChunkReader(cancellation: cancellation), expectedSourceBytes: nil,
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget,
            cancellation: cancellation
        )) { XCTAssertEqual($0 as? StagingStoreError, .cancelled) }
        let partials = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tmp").path)
        let objects = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("objects").path)
        XCTAssertTrue(partials.isEmpty)
        XCTAssertTrue(objects.isEmpty)
        XCTAssertEqual(budget.committedBytes, 0)
        XCTAssertNil(budget.currentItemBytes)
    }

    func testInventoryRepositoryRecoveryKeepsReferencedObjectAndRemovesOrphan() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let data = Data(repeating: 6, count: 4096)
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        let receipt = try store.stage(
            from: ChunkReader(data: data, chunkSize: 4096), expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget
        )
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let batch = ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: 1)
        try repository.insertBatchForTesting(batch)
        let material = ImportedMaterialRecord(
            batchID: batch.id, selectionIndex: 0, createdAtMilliseconds: 2,
            safeDisplayName: "keep.bin", declaredExtension: nil, byteCount: receipt.byteCount,
            sha256: receipt.sha256, stagedObjectID: receipt.stagedObjectID,
            transferStatus: .staged, inspectionStatus: .notStarted
        )
        try repository.commitMaterial(material)
        let orphanID = UUID()
        let orphanURL = root.appendingPathComponent("staging/objects").appendingPathComponent(orphanID.uuidString.lowercased())
        XCTAssertTrue(FileManager.default.createFile(atPath: orphanURL.path, contents: Data([1])))

        let recovery = try repository.recoverStagingStore(store, minimumOrphanAge: 0)
        XCTAssertEqual(recovery.removedOrphanCount, 1)
        XCTAssertEqual(try store.withReadOnlyData(objectID: receipt.stagedObjectID) { $0 }, data)
    }
}

private struct CancellationAwareBlockingInspector: StagedMaterialInspector, Sendable {
    let entered: DispatchSemaphore
    let resume: DispatchSemaphore
    func inspect(objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String) throws -> InspectionStatus { .ready }
    func inspect(objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String, cancellationCheck: @escaping @Sendable () -> Bool) throws -> InspectionStatus {
        entered.signal()
        guard resume.wait(timeout: .now() + 5) == .success else { throw TestFailure.injectedReadFailure }
        if cancellationCheck() { throw StagingStoreError.cancelled }
        return .ready
    }
}

private struct ReadyInspector: StagedMaterialInspector, Sendable {
    func inspect(objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String) throws -> InspectionStatus { .ready }
}

private final class SlowChunkReader: CoordinatedByteReader {
    private let onFirstRead: @Sendable () -> Void
    private var emitted = false

    init(onFirstRead: @escaping @Sendable () -> Void) {
        self.onFirstRead = onFirstRead
    }

    func read(maxBytes: Int) throws -> Data? {
        guard !emitted else { return nil }
        emitted = true
        onFirstRead()
        Thread.sleep(forTimeInterval: 0.15)
        return Data(repeating: 3, count: min(maxBytes, 1024))
    }
}

private struct SlowDocumentSourceAdapter: DocumentSourceAdapter {
    let onFirstRead: @Sendable () -> Void

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        try body(SlowChunkReader(onFirstRead: onFirstRead))
    }
}

extension ImportCoreTests {
    func testImportManagerRunsStagingRecoveryBeforeFirstImportAndPreservesReferencedObjects() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stagingRoot = root.appendingPathComponent("staging")
        let store = try makeStore(at: stagingRoot)
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))

        let oldBatch = ImportBatchRecord(createdAtMilliseconds: 1, requestedItemCount: 1)
        try repository.insertBatchForTesting(oldBatch)
        let retainedBytes = Data([0xcf, 0xfa, 0xed, 0xfe, 0x01])
        var budget = try BatchBudget(policy: testPolicy(single: 100, batch: 100))
        let retainedReceipt = try store.stage(
            from: ChunkReader(data: retainedBytes, chunkSize: 4096),
            expectedSourceBytes: Int64(retainedBytes.count),
            policy: testPolicy(single: 100, batch: 100),
            budget: &budget
        )
        try repository.commitMaterial(ImportedMaterialRecord(
            batchID: oldBatch.id,
            selectionIndex: 0,
            createdAtMilliseconds: 2,
            safeDisplayName: "retained.bin",
            declaredExtension: "bin",
            byteCount: retainedReceipt.byteCount,
            sha256: retainedReceipt.sha256,
            stagedObjectID: retainedReceipt.stagedObjectID,
            transferStatus: .staged,
            inspectionStatus: .notStarted
        ))

        let orphanID = UUID()
        let orphanURL = stagingRoot.appendingPathComponent("objects")
            .appendingPathComponent(orphanID.uuidString.lowercased())
        XCTAssertTrue(FileManager.default.createFile(atPath: orphanURL.path, contents: Data([9])))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -48 * 60 * 60)],
            ofItemAtPath: orphanURL.path
        )
        let partialID = UUID()
        let partialURL = stagingRoot.appendingPathComponent("tmp")
            .appendingPathComponent(partialID.uuidString.lowercased() + ".partial")
        XCTAssertTrue(FileManager.default.createFile(atPath: partialURL.path, contents: Data([8])))

        let selection = DocumentSelection(displayName: "new.bin", declaredExtension: "bin", reportedSize: 4)
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data([1, 2, 3, 4])])
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: store,
            repository: repository,
            inspector: ReadyInspector()
        )
        let result = try await manager.importBatch(
            selections: [selection], policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.materials.first?.transferStatus, .staged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialURL.path))
        XCTAssertEqual(
            try store.withReadOnlyData(objectID: retainedReceipt.stagedObjectID) { $0 },
            retainedBytes
        )
        XCTAssertEqual(adapter.startCount, 1)
        XCTAssertEqual(adapter.stopCount, 1)
    }

    func testImportManagerRetriesStagingRecoveryAfterRemovalFailureBeforeOpeningSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fileManager = FailOncePartialRemovalFileManager()
        let stagingRoot = root.appendingPathComponent("staging")
        let store = try LocalStagingStore(
            rootURL: stagingRoot,
            capacityProvider: FixedCapacityProvider(capacity: 100_000),
            digestFactory: TestDigestFactory(shouldFail: false),
            fileManager: fileManager
        )
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let partialID = UUID()
        let partialURL = stagingRoot.appendingPathComponent("tmp")
            .appendingPathComponent(partialID.uuidString.lowercased() + ".partial")
        XCTAssertTrue(fileManager.createFile(atPath: partialURL.path, contents: Data([7])))

        let selection = DocumentSelection(displayName: "retry.bin", declaredExtension: "bin", reportedSize: 4)
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data([1, 2, 3, 4])])
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: store,
            repository: repository,
            inspector: ReadyInspector()
        )
        let policy = testPolicy(single: 100, batch: 100)

        do {
            _ = try await manager.importBatch(selections: [selection], policy: policy)
            XCTFail("Expected first recovery pass to fail")
        } catch {
            XCTAssertTrue(error is TestFailure)
        }
        XCTAssertEqual(adapter.startCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: partialURL.path))
        XCTAssertTrue(try repository.loadSnapshot().batches.isEmpty)

        let result = try await manager.importBatch(selections: [selection], policy: policy)
        XCTAssertEqual(result.materials.first?.transferStatus, .staged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialURL.path))
        XCTAssertEqual(adapter.startCount, 1)
        XCTAssertEqual(adapter.stopCount, 1)
    }
}

extension ImportCoreTests {
    func testImportManagerCompletesSerialBatchAndPersistsInventory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let selection = DocumentSelection(displayName: "plugin.dylib", declaredExtension: "dylib", reportedSize: 4096)
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data(repeating: 1, count: 4096)])
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: ReadyInspector())
        let policy = testPolicy(single: 10_000, batch: 10_000)

        let result = try await manager.importBatch(selections: [selection], policy: policy)
        XCTAssertEqual(result.batch.status, .completed)
        XCTAssertEqual(result.materials.count, 1)
        XCTAssertEqual(result.materials[0].transferStatus, .staged)
        XCTAssertEqual(adapter.startCount, 1)
        XCTAssertEqual(adapter.stopCount, 1)
        XCTAssertEqual(try repository.loadSnapshot().materials.count, 1)
    }

    func testImportManagerPreservesSelectionOrderAndSingleActiveCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let selections = [
            DocumentSelection(displayName: "first.dylib", declaredExtension: "dylib", reportedSize: 4),
            DocumentSelection(displayName: "second.dylib", declaredExtension: "dylib", reportedSize: 4),
            DocumentSelection(displayName: "third.dylib", declaredExtension: "dylib", reportedSize: 4)
        ]
        let adapter = ConcurrencyTrackingDocumentSourceAdapter(
            sources: Dictionary(uniqueKeysWithValues: selections.enumerated().map {
                ($0.element.id, Data(repeating: UInt8($0.offset + 1), count: 4))
            })
        )
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(
            sourceAdapter: adapter, stagingStore: store,
            repository: repository, inspector: ReadyInspector()
        )

        let result = try await manager.importBatch(
            selections: selections, policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.batch.status, .completed)
        XCTAssertEqual(result.materials.map(\.selectionIndex), [0, 1, 2])
        XCTAssertEqual(adapter.startedSelectionIDs, selections.map(\.id))
        XCTAssertEqual(adapter.completedSelectionIDs, selections.map(\.id))
        XCTAssertEqual(adapter.maximumObservedActiveReads, 1)
    }

    func testConcurrentImportBatchesShareSingleActiveCopyLimit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = DocumentSelection(displayName: "batch-one.dylib", declaredExtension: "dylib", reportedSize: 4)
        let second = DocumentSelection(displayName: "batch-two.dylib", declaredExtension: "dylib", reportedSize: 4)
        let adapter = ConcurrencyTrackingDocumentSourceAdapter(sources: [
            first.id: Data(repeating: 1, count: 4),
            second.id: Data(repeating: 2, count: 4)
        ])
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(
            sourceAdapter: adapter, stagingStore: store,
            repository: repository, inspector: ReadyInspector()
        )
        let policy = testPolicy(single: 100, batch: 100)

        async let firstResult = manager.importBatch(selections: [first], policy: policy)
        async let secondResult = manager.importBatch(selections: [second], policy: policy)
        let results = try await (firstResult, secondResult)

        XCTAssertEqual(results.0.batch.status, .completed)
        XCTAssertEqual(results.1.batch.status, .completed)
        XCTAssertEqual(adapter.maximumObservedActiveReads, 1)
        XCTAssertEqual(adapter.startedSelectionIDs.count, 2)
        XCTAssertEqual(adapter.completedSelectionIDs.count, 2)
    }

    func testImportManagerPreservesSuccessfulItemWhenNextSelectionFails() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = DocumentSelection(displayName: "one.dylib", declaredExtension: "dylib", reportedSize: 4096)
        let missing = DocumentSelection(displayName: "two.dylib", declaredExtension: "dylib", reportedSize: 4096)
        let adapter = FakeDocumentSourceAdapter(sources: [first.id: Data(repeating: 2, count: 4096)])
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: ReadyInspector())
        let result = try await manager.importBatch(
            selections: [first, missing], policy: testPolicy(single: 10_000, batch: 10_000)
        )
        XCTAssertEqual(result.batch.status, .completedWithIssues)
        XCTAssertEqual(result.materials.filter { $0.transferStatus == .staged }.count, 1)
        XCTAssertEqual(result.materials.filter { $0.transferStatus == .failed }.count, 1)
        XCTAssertEqual(result.issues.count, 1)
        XCTAssertEqual(result.issues[0].code, "source_unavailable")
    }

    func testImportManagerTaskCancellationStopsCurrentPartialCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let selection = DocumentSelection(displayName: "slow.dylib", declaredExtension: "dylib", reportedSize: nil)
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let firstReadStarted = DispatchSemaphore(value: 0)
        let manager = ImportManager(
            sourceAdapter: SlowDocumentSourceAdapter(onFirstRead: { firstReadStarted.signal() }),
            stagingStore: store,
            repository: repository,
            inspector: ReadyInspector()
        )
        let policy = testPolicy(single: 10_000, batch: 10_000)
        let task = Task {
            try await manager.importBatch(selections: [selection], policy: policy)
        }
        XCTAssertEqual(firstReadStarted.wait(timeout: .now() + 3), .success)
        task.cancel()
        let result = try await task.value
        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.first?.transferStatus, .cancelled)
        let partials = try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("staging/tmp").path
        )
        let objects = try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("staging/objects").path
        )
        XCTAssertTrue(partials.isEmpty)
        XCTAssertTrue(objects.isEmpty)
    }
}

#if canImport(CryptoKit)
import CryptoKit

extension ImportCoreTests {
    func testCryptoKitSHA256KnownVector() throws {
        let digest = SHA256DigestFactory().makeSession()
        try digest.update(Data("abc".utf8))
        XCTAssertEqual(
            try digest.finalizeHexDigest(),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }
}
#endif


private enum InjectedIntegrityFailure: Sendable {
    case objectMissing
    case invalidExpectedByteCount
    case byteCountLimitExceeded
    case byteCountMismatch
    case digestMismatch
    case digestOutputInvalid

    var error: StagedObjectIntegrityError {
        switch self {
        case .objectMissing:
            return .objectMissing
        case .invalidExpectedByteCount:
            return .invalidExpectedByteCount
        case .byteCountLimitExceeded:
            return .byteCountLimitExceeded(limit: 64, actual: 65)
        case .byteCountMismatch:
            return .byteCountMismatch(expected: 4, actual: 3)
        case .digestMismatch:
            return .digestMismatch
        case .digestOutputInvalid:
            return .digestOutputInvalid
        }
    }
}

private struct IntegrityFailingInspector: StagedMaterialInspector {
    let failure: InjectedIntegrityFailure

    func inspect(
        objectID: UUID,
        fileName: String,
        expectedByteCount: Int64,
        expectedSHA256: String
    ) throws -> InspectionStatus {
        throw failure.error
    }
}

private struct FailingInspector: StagedMaterialInspector {
    func inspect(objectID: UUID, fileName: String, expectedByteCount: Int64, expectedSHA256: String) throws -> InspectionStatus {
        throw TestFailure.injectedReadFailure
    }
}

extension ImportCoreTests {
    private func minimalMachO64Fixture() -> Data {
        var bytes: [UInt8] = [0xcf, 0xfa, 0xed, 0xfe]
        for value: UInt32 in [0x0100000c, 0, 2, 0, 0, 0, 0] {
            bytes += [
                UInt8(value & 0xff), UInt8((value >> 8) & 0xff),
                UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)
            ]
        }
        return Data(bytes)
    }

    func testStagedObjectInspectorReportsReadyForMachO() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let data = minimalMachO64Fixture()
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        let receipt = try store.stage(
            from: ChunkReader(data: data, chunkSize: 4096), expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget
        )
        let inspector = StagedObjectInspector(stagingStore: store)
        XCTAssertEqual(try inspector.inspect(objectID: receipt.stagedObjectID, fileName: "test.dylib", expectedByteCount: receipt.byteCount, expectedSHA256: receipt.sha256), .ready)
        XCTAssertEqual(try inspector.inspectReport(objectID: receipt.stagedObjectID, fileName: "test.dylib", expectedByteCount: receipt.byteCount, expectedSHA256: receipt.sha256).byteCount, data.count)
    }

    func testStagedObjectInspectorReportsUnsupportedWithoutChangingTransfer() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let data = Data([1, 2, 3, 4, 5])
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        let receipt = try store.stage(
            from: ChunkReader(data: data, chunkSize: 4096), expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget
        )
        let inspector = StagedObjectInspector(stagingStore: store)
        XCTAssertEqual(try inspector.inspect(objectID: receipt.stagedObjectID, fileName: "unknown.bin", expectedByteCount: receipt.byteCount, expectedSHA256: receipt.sha256), .unsupported)
        XCTAssertEqual(try store.withReadOnlyData(objectID: receipt.stagedObjectID) { $0 }, data)
    }

    func testStagedObjectInspectorReportsTruncatedMachO() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let data = Data([0xcf, 0xfa, 0xed, 0xfe])
        var budget = try BatchBudget(policy: testPolicy(single: 10_000, batch: 10_000))
        let receipt = try store.stage(
            from: ChunkReader(data: data, chunkSize: 4096), expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 10_000, batch: 10_000), budget: &budget
        )
        let inspector = StagedObjectInspector(stagingStore: store)
        XCTAssertEqual(try inspector.inspect(objectID: receipt.stagedObjectID, fileName: "truncated.dylib", expectedByteCount: receipt.byteCount, expectedSHA256: receipt.sha256), .truncated)
    }

    func testMalformedAndTruncatedInspectionStatusesPersistAcrossRepositoryReopen() async throws {
        var malformedBytes = [UInt8](repeating: 0, count: 40)
        malformedBytes[0...3] = [0xcf, 0xfa, 0xed, 0xfe]
        malformedBytes[16...19] = [1, 0, 0, 0]
        malformedBytes[20...23] = [8, 0, 0, 0]
        malformedBytes[32...35] = [1, 0, 0, 0]
        malformedBytes[36...39] = [4, 0, 0, 0]

        let fixtures: [(String, Data, InspectionStatus)] = [
            ("malformed.dylib", Data(malformedBytes), .malformed),
            ("truncated.dylib", Data([0xcf, 0xfa, 0xed, 0xfe]), .truncated)
        ]

        for (fileName, input, expectedStatus) in fixtures {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let stagingRoot = root.appendingPathComponent("staging")
            let inventoryRoot = root.appendingPathComponent("inventory")
            let selection = DocumentSelection(
                displayName: fileName, declaredExtension: "dylib", reportedSize: Int64(input.count)
            )
            let adapter = FakeDocumentSourceAdapter(sources: [selection.id: input])
            let store = try makeStore(at: stagingRoot)
            let repository = try JSONInventoryRepository(directoryURL: inventoryRoot)
            let manager = ImportManager(
                sourceAdapter: adapter, stagingStore: store,
                repository: repository, inspector: StagedObjectInspector(stagingStore: store)
            )

            let result = try await manager.importBatch(
                selections: [selection], policy: testPolicy(single: 10_000, batch: 10_000)
            )
            XCTAssertEqual(result.batch.status, .completedWithIssues)
            let material = try XCTUnwrap(result.materials.first)
            XCTAssertEqual(material.transferStatus, .staged)
            XCTAssertEqual(material.inspectionStatus, expectedStatus)
            XCTAssertEqual(material.byteCount, Int64(input.count))
            let stagedObjectID = try XCTUnwrap(material.stagedObjectID)
            let digest = try XCTUnwrap(material.sha256)

            let reopenedRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
            let reopenedStore = try makeStore(at: stagingRoot)
            let snapshot = try reopenedRepository.loadSnapshot()
            let persistedMaterial = try XCTUnwrap(snapshot.materials.first)

            XCTAssertEqual(persistedMaterial.id, material.id)
            XCTAssertEqual(persistedMaterial.batchID, material.batchID)
            XCTAssertEqual(persistedMaterial.selectionIndex, 0)
            XCTAssertEqual(persistedMaterial.byteCount, Int64(input.count))
            XCTAssertEqual(persistedMaterial.sha256, digest)
            XCTAssertEqual(persistedMaterial.stagedObjectID, stagedObjectID)
            XCTAssertEqual(persistedMaterial.transferStatus, .staged)
            XCTAssertEqual(persistedMaterial.inspectionStatus, expectedStatus)
            XCTAssertEqual(snapshot.batches.first?.status, .completedWithIssues)
            XCTAssertEqual(
                try reopenedStore.withReadOnlyData(objectID: stagedObjectID) { $0 },
                input
            )
        }
    }

    func testImportManagerKeepsTransferStagedWhenInspectionFails() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let selection = DocumentSelection(displayName: "valid.dylib", declaredExtension: "dylib", reportedSize: 4096)
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data(repeating: 4, count: 4096)])
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: FailingInspector())
        let result = try await manager.importBatch(
            selections: [selection], policy: testPolicy(single: 10_000, batch: 10_000)
        )
        XCTAssertEqual(result.batch.status, .completedWithIssues)
        XCTAssertEqual(result.materials.first?.transferStatus, .staged)
        XCTAssertEqual(result.materials.first?.inspectionStatus, .failed)
        XCTAssertEqual(result.issues.first?.code, "inspection_failed")
        XCTAssertEqual(result.issues.first?.stage, "INSPECTION")
        XCTAssertEqual(result.issues.first?.retryable, true)
        XCTAssertNotNil(result.materials.first?.stagedObjectID)
    }

    func testImportManagerPersistsSpecificStagedObjectIntegrityIssues() async throws {
        let cases: [(InjectedIntegrityFailure, String, Bool)] = [
            (.objectMissing, "staged_object_missing", false),
            (.invalidExpectedByteCount, "invalid_expected_byte_count", false),
            (.byteCountLimitExceeded, "staged_object_too_large", false),
            (.byteCountMismatch, "staged_object_length_mismatch", false),
            (.digestMismatch, "staged_object_digest_mismatch", false),
            (.digestOutputInvalid, "digest_output_invalid", true)
        ]

        for (failure, expectedCode, expectedRetryable) in cases {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }

            let input = Data([1, 2, 3, 4])
            let selection = DocumentSelection(
                displayName: "integrity-case.bin",
                declaredExtension: "bin",
                reportedSize: Int64(input.count)
            )
            let adapter = FakeDocumentSourceAdapter(sources: [selection.id: input])
            let store = try makeStore(at: root.appendingPathComponent("staging"))
            let inventoryURL = root.appendingPathComponent("inventory")
            let repository = try JSONInventoryRepository(directoryURL: inventoryURL)
            let manager = ImportManager(
                sourceAdapter: adapter,
                stagingStore: store,
                repository: repository,
                inspector: IntegrityFailingInspector(failure: failure)
            )

            let result = try await manager.importBatch(
                selections: [selection],
                policy: testPolicy(single: 10_000, batch: 10_000)
            )

            XCTAssertEqual(result.batch.status, .completedWithIssues)
            XCTAssertEqual(result.materials.first?.transferStatus, .staged)
            XCTAssertEqual(result.materials.first?.inspectionStatus, .failed)
            XCTAssertNotNil(result.materials.first?.stagedObjectID)

            let issue = try XCTUnwrap(result.issues.first)
            XCTAssertEqual(issue.code, expectedCode)
            XCTAssertEqual(issue.stage, "INTEGRITY")
            XCTAssertEqual(issue.retryable, expectedRetryable)
            XCTAssertFalse(issue.message.isEmpty)

            let reopened = try JSONInventoryRepository(directoryURL: inventoryURL)
            let persisted = try XCTUnwrap(reopened.loadSnapshot().issues.first)
            XCTAssertEqual(persisted, issue)
        }
    }
}

extension ImportCoreTests {
    func testStagingStoreAcceptsExact64MiBBoundary() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let limit = ImportPolicy.p1MaximumSingleItemBytes
        let policy = ImportPolicy(
            version: 1, maxSingleItemBytes: limit, maxBatchItems: 1,
            maxBatchBytes: limit, minimumFreeSpaceReserveBytes: 1,
            copyChunkBytes: 1024 * 1024, maxConcurrentCopies: 1
        )
        let store = try makeStore(at: root, capacity: 2 * 1024 * 1024 * 1024)
        var budget = try BatchBudget(policy: policy)
        let receipt = try store.stage(
            from: GeneratedChunkReader(totalBytes: limit), expectedSourceBytes: limit,
            policy: policy, budget: &budget
        )
        XCTAssertEqual(receipt.byteCount, limit)
        XCTAssertEqual(budget.committedBytes, limit)
        let objectURL = root.appendingPathComponent("objects").appendingPathComponent(
            receipt.stagedObjectID.uuidString.lowercased()
        )
        let attributes = try FileManager.default.attributesOfItem(atPath: objectURL.path)
        XCTAssertEqual((attributes[.size] as? NSNumber)?.int64Value, limit)
    }

    func testStagingStoreRejects64MiBPlusOneAndCleansPartial() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let limit = ImportPolicy.p1MaximumSingleItemBytes
        let policy = ImportPolicy(
            version: 1, maxSingleItemBytes: limit, maxBatchItems: 1,
            maxBatchBytes: limit + 1, minimumFreeSpaceReserveBytes: 1,
            copyChunkBytes: 1024 * 1024, maxConcurrentCopies: 1
        )
        let store = try makeStore(at: root, capacity: 2 * 1024 * 1024 * 1024)
        var budget = try BatchBudget(policy: policy)
        XCTAssertThrowsError(try store.stage(
            from: GeneratedChunkReader(totalBytes: limit + 1), expectedSourceBytes: nil,
            policy: policy, budget: &budget
        )) { XCTAssertEqual($0 as? ImportBudgetError, .singleItemLimitExceeded) }
        let partials = try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("tmp").path
        )
        let objects = try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("objects").path
        )
        XCTAssertTrue(partials.isEmpty)
        XCTAssertTrue(objects.isEmpty)
        XCTAssertEqual(budget.committedBytes, 0)
        XCTAssertNil(budget.currentItemBytes)
    }
}

extension ImportCoreTests {
    private func stageIntegrityFixture(at root: URL) throws -> (LocalStagingStore, StagingReceipt) {
        let store = try makeStore(at: root)
        let data = Data([0xcf, 0xfa, 0xed, 0xfe, 1, 2, 3, 4])
        var budget = try BatchBudget(policy: testPolicy(single: 100, batch: 100))
        let receipt = try store.stage(
            from: ChunkReader(data: data, chunkSize: 4), expectedSourceBytes: Int64(data.count),
            policy: testPolicy(single: 100, batch: 100), budget: &budget
        )
        return (store, receipt)
    }

    func testStagedObjectInspectorDetectsMissingObject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, receipt) = try stageIntegrityFixture(at: root)
        try store.remove(objectID: receipt.stagedObjectID)
        let inspector = StagedObjectInspector(stagingStore: store)
        XCTAssertThrowsError(try inspector.inspect(
            objectID: receipt.stagedObjectID, fileName: "missing.bin",
            expectedByteCount: receipt.byteCount, expectedSHA256: receipt.sha256
        )) { XCTAssertEqual($0 as? StagedObjectIntegrityError, .objectMissing) }
    }

    func testStagedObjectInspectorDetectsLengthChange() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, receipt) = try stageIntegrityFixture(at: root)
        let objectURL = root.appendingPathComponent("objects").appendingPathComponent(receipt.stagedObjectID.uuidString.lowercased())
        let handle = try FileHandle(forWritingTo: objectURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([9]))
        try handle.close()
        let inspector = StagedObjectInspector(stagingStore: store)
        XCTAssertThrowsError(try inspector.inspect(
            objectID: receipt.stagedObjectID, fileName: "changed-length.bin",
            expectedByteCount: receipt.byteCount, expectedSHA256: receipt.sha256
        )) {
            guard case StagedObjectIntegrityError.byteCountMismatch = $0 else {
                return XCTFail("Expected byteCountMismatch, got \($0)")
            }
        }
    }

    func testStagedObjectInspectorDetectsSameLengthContentMutation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, receipt) = try stageIntegrityFixture(at: root)
        let objectURL = root.appendingPathComponent("objects").appendingPathComponent(receipt.stagedObjectID.uuidString.lowercased())
        try Data([0xcf, 0xfa, 0xed, 0xfe, 1, 2, 3, 5]).write(to: objectURL, options: .atomic)
        let inspector = StagedObjectInspector(stagingStore: store)
        XCTAssertThrowsError(try inspector.inspect(
            objectID: receipt.stagedObjectID, fileName: "mutated.bin",
            expectedByteCount: receipt.byteCount, expectedSHA256: receipt.sha256
        )) { XCTAssertEqual($0 as? StagedObjectIntegrityError, .digestMismatch) }
    }
}

private final class SequencedCapacityProvider: StorageCapacityProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64?]
    private var lastValue: Int64?

    init(_ values: [Int64?]) {
        self.values = values
        self.lastValue = values.last ?? nil
    }

    func availableBytes() throws -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        if !values.isEmpty { return values.removeFirst() }
        return lastValue
    }
}

extension ImportCoreTests {
    func testImportManagerKeepsSameNameDifferentContentAsIndependentMaterials() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = DocumentSelection(displayName: "same.dylib", declaredExtension: "dylib", reportedSize: 4)
        let second = DocumentSelection(displayName: "same.dylib", declaredExtension: "dylib", reportedSize: 4)
        let adapter = FakeDocumentSourceAdapter(sources: [
            first.id: Data([1, 2, 3, 4]), second.id: Data([4, 3, 2, 1])
        ])
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: ReadyInspector())

        let result = try await manager.importBatch(
            selections: [first, second], policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.batch.status, .completed)
        XCTAssertEqual(result.materials.count, 2)
        XCTAssertEqual(result.materials.map(\.safeDisplayName), ["same.dylib", "same.dylib"])
        XCTAssertNotEqual(result.materials[0].id, result.materials[1].id)
        XCTAssertNotEqual(result.materials[0].stagedObjectID, result.materials[1].stagedObjectID)
        XCTAssertNotEqual(result.materials[0].sha256, result.materials[1].sha256)
        XCTAssertEqual(try repository.loadSnapshot().materials.count, 2)
    }

    func testImportManagerKeepsIdenticalContentAsTwoIndependentMaterials() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data([9, 8, 7, 6, 5])
        let first = DocumentSelection(displayName: "copy-a.dylib", declaredExtension: "dylib", reportedSize: Int64(bytes.count))
        let second = DocumentSelection(displayName: "copy-b.dylib", declaredExtension: "dylib", reportedSize: Int64(bytes.count))
        let adapter = FakeDocumentSourceAdapter(sources: [first.id: bytes, second.id: bytes])
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: ReadyInspector())

        let result = try await manager.importBatch(
            selections: [first, second], policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.materials.count, 2)
        XCTAssertEqual(result.materials[0].sha256, result.materials[1].sha256)
        XCTAssertNotEqual(result.materials[0].id, result.materials[1].id)
        XCTAssertNotEqual(result.materials[0].stagedObjectID, result.materials[1].stagedObjectID)
        XCTAssertEqual(try repository.loadSnapshot().materials.count, 2)
    }

    func testImportManagerDetectsMachOByContentWhenExtensionClaimsText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = minimalMachO64Fixture()
        let selection = DocumentSelection(
            displayName: "not-a-plugin.txt", declaredExtension: "txt", reportedSize: Int64(bytes.count)
        )
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: bytes])
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let inspector = StagedObjectInspector(stagingStore: store)
        let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: inspector)

        let result = try await manager.importBatch(
            selections: [selection], policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.materials.count, 1)
        XCTAssertEqual(result.materials[0].declaredExtension, "txt")
        XCTAssertEqual(result.materials[0].inspectionStatus, .ready)
        XCTAssertEqual(result.materials[0].transferStatus, .staged)
        let report = try inspector.inspectReport(
            objectID: try XCTUnwrap(result.materials[0].stagedObjectID),
            fileName: result.materials[0].safeDisplayName,
            expectedByteCount: result.materials[0].byteCount,
            expectedSHA256: try XCTUnwrap(result.materials[0].sha256)
        )
        XCTAssertEqual(report.kind, .machO)
    }

    func testStagingStoreCleansPartialAndRollsBackBudgetWhenCapacityDropsDuringCopy() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStagingStore(
            rootURL: root,
            capacityProvider: SequencedCapacityProvider([100_000, 0]),
            digestFactory: TestDigestFactory(shouldFail: false)
        )
        let bytes = Data(repeating: 0x5a, count: 8192)
        let p = testPolicy(single: 20_000, batch: 20_000, reserve: 10)
        var budget = try BatchBudget(policy: p)

        XCTAssertThrowsError(try store.stage(
            from: ChunkReader(data: bytes, chunkSize: 4096), expectedSourceBytes: nil,
            policy: p, budget: &budget
        ))
        XCTAssertEqual(budget.committedBytes, 0)
        XCTAssertNil(budget.currentItemBytes)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tmp").path).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("objects").path).isEmpty)
    }
}

private final class SelfCancellingChunkReader: CoordinatedByteReader {
    private var emitted = false
    func read(maxBytes: Int) throws -> Data? {
        guard !emitted else { return nil }
        emitted = true
        withUnsafeCurrentTask { $0?.cancel() }
        return Data([0x41, 0x42, 0x43, 0x44])
    }
}

private final class BatchCancellationAdapter: DocumentSourceAdapter, @unchecked Sendable {
    private let firstID: UUID
    private let secondID: UUID
    private let firstData: Data
    private let lock = NSLock()
    private var started: [UUID] = []

    init(firstID: UUID, secondID: UUID, firstData: Data) {
        self.firstID = firstID
        self.secondID = secondID
        self.firstData = firstData
    }

    var startedIDs: [UUID] {
        lock.lock(); defer { lock.unlock() }
        return started
    }

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        lock.lock(); started.append(selection.id); lock.unlock()
        if selection.id == firstID {
            return try body(ChunkReader(data: firstData, chunkSize: 4096))
        }
        if selection.id == secondID {
            return try body(SelfCancellingChunkReader())
        }
        throw DocumentSourceAccessError.selectionUnavailable
    }
}

extension ImportCoreTests {
    func testImportManagerCancelsSecondItemKeepsFirstAndNeverStartsThird() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = DocumentSelection(displayName: "first.dylib", declaredExtension: "dylib", reportedSize: 4)
        let second = DocumentSelection(displayName: "second.dylib", declaredExtension: "dylib", reportedSize: nil)
        let third = DocumentSelection(displayName: "third.dylib", declaredExtension: "dylib", reportedSize: 4)
        let adapter = BatchCancellationAdapter(firstID: first.id, secondID: second.id, firstData: Data([1, 2, 3, 4]))
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: ReadyInspector())

        let result = try await manager.importBatch(
            selections: [first, second, third], policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.count, 3)
        XCTAssertEqual(result.materials.map(\.transferStatus), [.staged, .cancelled, .cancelled])
        XCTAssertEqual(result.materials.map(\.selectionIndex), [0, 1, 2])
        XCTAssertEqual(adapter.startedIDs, [first.id, second.id])
        XCTAssertEqual(try repository.loadSnapshot().materials.count, 3)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("staging/tmp").path).isEmpty)
    }

    func testImportManagerRejectsSeventeenItemsBeforeOpeningAnySource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let selections = (0..<17).map { index in
            DocumentSelection(displayName: "item-\(index).dylib", declaredExtension: "dylib", reportedSize: 1)
        }
        let adapter = FakeDocumentSourceAdapter(sources: [:])
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: ReadyInspector())

        do {
            _ = try await manager.importBatch(selections: selections, policy: .recommendedDraft)
            XCTFail("Expected selectionCountExceeded")
        } catch {
            XCTAssertEqual(error as? ImportManagerError, .selectionCountExceeded)
        }
        XCTAssertEqual(adapter.startCount, 0)
        XCTAssertTrue(try repository.loadSnapshot().batches.isEmpty)
        XCTAssertTrue(try repository.loadSnapshot().materials.isEmpty)
    }
}

private struct FailingStagingObjectCommitter: StagingObjectCommitter {
    func moveItem(from sourceURL: URL, to destinationURL: URL) throws {
        throw TestFailure.injectedCommitFailure
    }
}

private enum SnapshotCommitFailurePoint: Equatable {
    case none
    case attributes
    case replace
}

private final class RecordingSnapshotCommitOperations: InventorySnapshotCommitOperations, @unchecked Sendable {
    private let failurePoint: SnapshotCommitFailurePoint
    private let base: FileManagerInventorySnapshotCommitOperations
    private let lock = NSLock()
    private var attributeCount = 0
    private var replaceCount = 0
    private var eventStorage: [String] = []
    private var attributeURLStorage: [URL] = []
    private var replacementStorage: [(URL, URL)] = []

    init(
        failurePoint: SnapshotCommitFailurePoint = .none,
        fileManager: FileManager = .default
    ) {
        self.failurePoint = failurePoint
        self.base = FileManagerInventorySnapshotCommitOperations(fileManager: fileManager)
    }

    var events: [String] {
        lock.lock(); defer { lock.unlock() }
        return eventStorage
    }

    var attributeURLs: [URL] {
        lock.lock(); defer { lock.unlock() }
        return attributeURLStorage
    }

    var replacements: [(URL, URL)] {
        lock.lock(); defer { lock.unlock() }
        return replacementStorage
    }

    func resetEvents() {
        lock.lock()
        eventStorage.removeAll()
        attributeURLStorage.removeAll()
        replacementStorage.removeAll()
        lock.unlock()
    }

    func applyRequiredAttributes(to stagedURL: URL) throws {
        lock.lock()
        attributeCount += 1
        let current = attributeCount
        eventStorage.append("attributes")
        attributeURLStorage.append(stagedURL)
        lock.unlock()

        if failurePoint == .attributes && current == 2 {
            throw TestFailure.injectedCommitFailure
        }
        try base.applyRequiredAttributes(to: stagedURL)
    }

    func atomicallyReplace(stagedURL: URL, destinationURL: URL) throws {
        lock.lock()
        replaceCount += 1
        let current = replaceCount
        eventStorage.append("replace")
        replacementStorage.append((stagedURL, destinationURL))
        lock.unlock()

        if failurePoint == .replace && current == 2 {
            throw TestFailure.injectedCommitFailure
        }
        try base.atomicallyReplace(stagedURL: stagedURL, destinationURL: destinationURL)
    }
}

private final class FailingPartialCleanupFileManager: FileManager, @unchecked Sendable {
    override init() {
        super.init()
    }

    override func removeItem(at URL: URL) throws {
        if URL.lastPathComponent.hasSuffix(".partial") {
            throw TestFailure.injectedCleanupFailure
        }
        try super.removeItem(at: URL)
    }
}

private final class FailingAfterInitialSnapshotCommitter: InventorySnapshotCommitter, @unchecked Sendable {
    private let lock = NSLock()
    private var commitCount = 0

    func commit(_ data: Data, to destinationURL: URL) throws {
        lock.lock()
        commitCount += 1
        let current = commitCount
        lock.unlock()
        guard current == 1 else { throw TestFailure.injectedCommitFailure }
        try data.write(to: destinationURL, options: [.atomic])
    }
}

extension ImportCoreTests {
    private func assertSnapshotCommitFailurePreservesOldManifest(
        at root: URL,
        failurePoint: SnapshotCommitFailurePoint
    ) throws {
        let operations = RecordingSnapshotCommitOperations(failurePoint: failurePoint)
        let repository = try JSONInventoryRepository(
            directoryURL: root,
            snapshotCommitter: AtomicInventorySnapshotCommitter(
                fileManager: .default,
                operations: operations
            )
        )
        let manifestURL = root.appendingPathComponent("inventory-v1.json")
        let oldBytes = try Data(contentsOf: manifestURL)

        XCTAssertThrowsError(try repository.insertBatchForTesting(
            ImportBatchRecord(createdAtMilliseconds: 10, requestedItemCount: 1)
        ))
        XCTAssertEqual(try Data(contentsOf: manifestURL), oldBytes)

        let reopened = try JSONInventoryRepository(directoryURL: root)
        let snapshot = try reopened.loadSnapshot()
        XCTAssertTrue(snapshot.batches.isEmpty)
        XCTAssertTrue(snapshot.materials.isEmpty)
        XCTAssertTrue(snapshot.issues.isEmpty)

        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: root.path
        ).filter { $0.hasSuffix(".partial") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testAtomicSnapshotCommitAttributeFailurePreservesPreviousManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try assertSnapshotCommitFailurePreservesOldManifest(at: root, failurePoint: .attributes)
    }

    func testAtomicSnapshotCommitCleanupFailureDoesNotReplaceOriginalCommitError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let operations = RecordingSnapshotCommitOperations(failurePoint: .attributes)
        let committer = AtomicInventorySnapshotCommitter(
            fileManager: FailingPartialCleanupFileManager(),
            operations: operations
        )
        let repository = try JSONInventoryRepository(
            directoryURL: root,
            snapshotCommitter: committer
        )
        let manifestURL = root.appendingPathComponent("inventory-v1.json")
        let oldBytes = try Data(contentsOf: manifestURL)

        do {
            try repository.insertBatchForTesting(
                ImportBatchRecord(createdAtMilliseconds: 30, requestedItemCount: 1)
            )
            XCTFail("Expected injected attribute failure")
        } catch {
            XCTAssertEqual(error as? TestFailure, .injectedCommitFailure)
        }

        XCTAssertEqual(try Data(contentsOf: manifestURL), oldBytes)
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: root.path
        ).filter { $0.hasSuffix(".partial") }
        XCTAssertEqual(leftovers.count, 1)
    }

    func testAtomicSnapshotCommitReplaceFailurePreservesPreviousManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try assertSnapshotCommitFailurePreservesOldManifest(at: root, failurePoint: .replace)
    }

    func testAtomicSnapshotCommitAppliesAttributesBeforeAtomicReplaceWithoutPostPublishWork() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let operations = RecordingSnapshotCommitOperations()
        let repository = try JSONInventoryRepository(
            directoryURL: root,
            snapshotCommitter: AtomicInventorySnapshotCommitter(
                fileManager: .default,
                operations: operations
            )
        )
        operations.resetEvents()

        let batch = ImportBatchRecord(createdAtMilliseconds: 20, requestedItemCount: 1)
        try repository.insertBatchForTesting(batch)

        XCTAssertEqual(operations.events, ["attributes", "replace"])
        let attributeURL = try XCTUnwrap(operations.attributeURLs.last)
        let replacement = try XCTUnwrap(operations.replacements.last)
        let manifestURL = root.appendingPathComponent("inventory-v1.json")
        XCTAssertNotEqual(attributeURL, manifestURL)
        XCTAssertEqual(attributeURL.deletingLastPathComponent(), manifestURL.deletingLastPathComponent())
        XCTAssertEqual(replacement.0, attributeURL)
        XCTAssertEqual(replacement.1, manifestURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: attributeURL.path))
        XCTAssertEqual(try repository.loadSnapshot().batches.map(\.id), [batch.id])
    }
}

extension ImportCoreTests {
    func testStagingStoreCommitFailureCleansPartialAndRollsBackBudget() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStagingStore(
            rootURL: root,
            capacityProvider: FixedCapacityProvider(capacity: 100_000),
            digestFactory: TestDigestFactory(shouldFail: false),
            objectCommitter: FailingStagingObjectCommitter()
        )
        let bytes = Data([1, 2, 3, 4])
        let p = testPolicy(single: 100, batch: 100)
        var budget = try BatchBudget(policy: p)

        XCTAssertThrowsError(try store.stage(
            from: ChunkReader(data: bytes, chunkSize: 4096), expectedSourceBytes: Int64(bytes.count),
            policy: p, budget: &budget
        ))
        XCTAssertEqual(budget.committedBytes, 0)
        XCTAssertNil(budget.currentItemBytes)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("tmp").path).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("objects").path).isEmpty)
    }

    func testInventoryRepositorySnapshotCommitFailurePreservesPreviousManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(
            directoryURL: root,
            snapshotCommitter: FailingAfterInitialSnapshotCommitter()
        )
        let batch = ImportBatchRecord(createdAtMilliseconds: 10, requestedItemCount: 1)

        XCTAssertThrowsError(try repository.insertBatchForTesting(batch))
        let reopened = try JSONInventoryRepository(directoryURL: root)
        let snapshot = try reopened.loadSnapshot()
        XCTAssertTrue(snapshot.batches.isEmpty)
        XCTAssertTrue(snapshot.materials.isEmpty)
        XCTAssertTrue(snapshot.issues.isEmpty)
    }
}

private final class MixedOutcomeBatchAdapter: DocumentSourceAdapter, @unchecked Sendable {
    let successID: UUID
    let failedID: UUID
    let cancelledID: UUID
    let successBytes: Data
    private let lock = NSLock()
    private var started: [UUID] = []

    init(successID: UUID, failedID: UUID, cancelledID: UUID, successBytes: Data) {
        self.successID = successID
        self.failedID = failedID
        self.cancelledID = cancelledID
        self.successBytes = successBytes
    }

    var startedIDs: [UUID] {
        lock.lock(); defer { lock.unlock() }
        return started
    }

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        lock.lock(); started.append(selection.id); lock.unlock()
        if selection.id == successID {
            return try body(ChunkReader(data: successBytes, chunkSize: 4096))
        }
        if selection.id == failedID {
            throw DocumentSourceAccessError.selectionUnavailable
        }
        if selection.id == cancelledID {
            return try body(SelfCancellingChunkReader())
        }
        throw DocumentSourceAccessError.selectionUnavailable
    }
}

extension ImportCoreTests {
    func testImportManagerPersistsMixedSuccessFailureAndCancellationOutcomes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let success = DocumentSelection(displayName: "success.dylib", declaredExtension: "dylib", reportedSize: 4)
        let failed = DocumentSelection(displayName: "failed.dylib", declaredExtension: "dylib", reportedSize: 4)
        let cancelled = DocumentSelection(displayName: "cancelled.dylib", declaredExtension: "dylib", reportedSize: nil)
        let adapter = MixedOutcomeBatchAdapter(
            successID: success.id, failedID: failed.id, cancelledID: cancelled.id,
            successBytes: Data([1, 2, 3, 4])
        )
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: ReadyInspector())

        let result = try await manager.importBatch(
            selections: [success, failed, cancelled], policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.count, 3)
        XCTAssertEqual(result.materials.map(\.transferStatus), [.staged, .failed, .cancelled])
        XCTAssertEqual(result.issues.count, 1)
        XCTAssertEqual(result.issues[0].code, "source_unavailable")
        XCTAssertEqual(adapter.startedIDs, [success.id, failed.id, cancelled.id])
        let snapshot = try repository.loadSnapshot()
        XCTAssertEqual(snapshot.materials.count, 3)
        XCTAssertEqual(snapshot.issues.count, 1)
        XCTAssertEqual(snapshot.batches.first?.materialIDs.count, 3)
    }

    func testInventoryRecoveryMatrixPreservesReferencedObjectsAndDoesNotInventMissingOnes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stagingRoot = root.appendingPathComponent("staging")
        let store = try makeStore(at: stagingRoot)
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let batch = ImportBatchRecord(createdAtMilliseconds: 10, requestedItemCount: 2)
        try repository.insertBatchForTesting(batch)

        let validBytes = Data([0xcf, 0xfa, 0xed, 0xfe])
        var budget = try BatchBudget(policy: testPolicy(single: 100, batch: 100))
        let receipt = try store.stage(
            from: ChunkReader(data: validBytes, chunkSize: 4096), expectedSourceBytes: Int64(validBytes.count),
            policy: testPolicy(single: 100, batch: 100), budget: &budget
        )
        let missingID = UUID()
        let validMaterial = ImportedMaterialRecord(
            batchID: batch.id, selectionIndex: 0, createdAtMilliseconds: 11,
            safeDisplayName: "valid.bin", declaredExtension: "bin", byteCount: receipt.byteCount,
            sha256: receipt.sha256, stagedObjectID: receipt.stagedObjectID,
            transferStatus: .staged, inspectionStatus: .notStarted
        )
        let missingMaterial = ImportedMaterialRecord(
            batchID: batch.id, selectionIndex: 1, createdAtMilliseconds: 12,
            safeDisplayName: "missing.bin", declaredExtension: "bin", byteCount: 4,
            sha256: String(repeating: "a", count: 64), stagedObjectID: missingID,
            transferStatus: .staged, inspectionStatus: .notStarted
        )
        try repository.commitMaterial(validMaterial)
        try repository.commitMaterial(missingMaterial)
        let orphanID = UUID()
        let orphanURL = stagingRoot.appendingPathComponent("objects").appendingPathComponent(orphanID.uuidString.lowercased())
        XCTAssertTrue(FileManager.default.createFile(atPath: orphanURL.path, contents: Data([0x99])))

        let recovery = try repository.recoverStagingStore(store, minimumOrphanAge: 0)
        XCTAssertEqual(recovery.removedOrphanCount, 1)
        XCTAssertNoThrow(try store.withReadOnlyData(objectID: receipt.stagedObjectID) { $0 })
        XCTAssertThrowsError(try store.withReadOnlyData(objectID: missingID) { $0 })
        XCTAssertThrowsError(try store.withReadOnlyData(objectID: orphanID) { $0 })
        let snapshot = try repository.loadSnapshot()
        XCTAssertEqual(snapshot.materials.count, 2)
        XCTAssertEqual(try repository.referencedStagedObjectIDs(), [receipt.stagedObjectID, missingID])
    }
}

extension ImportCoreTests {
    func testBatchBudgetAccepts256MiBAndRejectsOneAdditionalByte() throws {
        let singleLimit: Int64 = 64 * 1024 * 1024
        let batchLimit: Int64 = 256 * 1024 * 1024
        let p = ImportPolicy(
            version: 1,
            maxSingleItemBytes: singleLimit,
            maxBatchItems: 16,
            maxBatchBytes: batchLimit,
            minimumFreeSpaceReserveBytes: 0,
            copyChunkBytes: 4096,
            maxConcurrentCopies: 1
        )
        var budget = try BatchBudget(policy: p)
        for _ in 0..<4 {
            try budget.beginItem()
            try budget.consume(singleLimit)
            try budget.finishItem()
        }
        XCTAssertEqual(budget.committedBytes, batchLimit)
        try budget.beginItem()
        XCTAssertThrowsError(try budget.consume(1)) {
            XCTAssertEqual($0 as? ImportBudgetError, .batchByteLimitExceeded)
        }
        budget.abortCurrentItem()
        XCTAssertEqual(budget.committedBytes, batchLimit)
        XCTAssertNil(budget.currentItemBytes)
    }
}


extension ImportCoreTests {
    func testImportManagerEnforces256MiBPlusOneThroughStreamingCopyEndToEnd() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let singleLimit: Int64 = 64 * 1024 * 1024
        let batchLimit: Int64 = 256 * 1024 * 1024
        let selections = (0..<5).map { index in
            DocumentSelection(
                displayName: "generated-\(index).bin",
                declaredExtension: "bin",
                reportedSize: index == 4 ? 1 : singleLimit
            )
        }
        let adapter = GeneratedDocumentSourceAdapter(
            sizes: Dictionary(uniqueKeysWithValues: zip(selections.map(\.id), selections.map { $0.reportedSize! }))
        )
        let staging = try LocalStagingStore(
            rootURL: root.appendingPathComponent("staging"),
            capacityProvider: FixedCapacityProvider(capacity: 512 * 1024 * 1024),
            digestFactory: CountingDigestFactory()
        )
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(
            sourceAdapter: adapter, stagingStore: staging,
            repository: repository, inspector: ReadyInspector()
        )
        let policy = ImportPolicy(
            version: 1,
            maxSingleItemBytes: singleLimit,
            maxBatchItems: 5,
            maxBatchBytes: batchLimit,
            minimumFreeSpaceReserveBytes: 0,
            copyChunkBytes: 1024 * 1024,
            maxConcurrentCopies: 1
        )

        let result = try await manager.importBatch(selections: selections, policy: policy)
        XCTAssertEqual(result.batch.status, .completedWithIssues)
        XCTAssertEqual(result.materials.map(\.transferStatus), [.staged, .staged, .staged, .staged, .failed])
        XCTAssertEqual(result.materials.prefix(4).reduce(Int64(0)) { $0 + $1.byteCount }, batchLimit)
        XCTAssertEqual(result.materials.last?.byteCount, 0)
        XCTAssertEqual(result.issues.count, 1)
        XCTAssertEqual(result.issues[0].code, "batch_size_limit_exceeded")
        XCTAssertEqual(result.issues[0].stage, "BUDGET")
        XCTAssertFalse(result.issues[0].retryable)
        XCTAssertEqual(try repository.loadSnapshot().issues.first, result.issues[0])
        XCTAssertEqual(try repository.loadSnapshot().materials.count, 5)
        XCTAssertEqual(try repository.referencedStagedObjectIDs().count, 4)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("staging/tmp").path
        ).count, 0)
    }

    func testCrashPointRecoveryMatrixAcrossReopenedRepositoryAndStoreInstances() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stagingRoot = root.appendingPathComponent("staging")
        let inventoryRoot = root.appendingPathComponent("inventory")
        let fm = FileManager.default

        // Crash point A: partial exists before object publication; next process removes it.
        try fm.createDirectory(at: stagingRoot.appendingPathComponent("tmp"), withIntermediateDirectories: true)
        try fm.createDirectory(at: stagingRoot.appendingPathComponent("objects"), withIntermediateDirectories: true)
        let partialID = UUID()
        let partial = stagingRoot.appendingPathComponent("tmp").appendingPathComponent(partialID.uuidString.lowercased() + ".partial")
        XCTAssertTrue(fm.createFile(atPath: partial.path, contents: Data([1, 2, 3])))
        let firstRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let firstStore = try makeStore(at: stagingRoot)
        let firstRecovery = try firstRepository.recoverStagingStore(firstStore)
        XCTAssertEqual(firstRecovery.removedPartialCount, 1)

        // Crash point B: object move completed but manifest reference not committed.
        let orphanID = UUID()
        let orphan = stagingRoot.appendingPathComponent("objects/\(orphanID.uuidString.lowercased())")
        XCTAssertTrue(fm.createFile(atPath: orphan.path, contents: Data([4, 5, 6])))
        let secondRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let secondStore = try makeStore(at: stagingRoot)
        let secondRecovery = try secondRepository.recoverStagingStore(secondStore, minimumOrphanAge: 0)
        XCTAssertEqual(secondRecovery.removedOrphanCount, 1)
        XCTAssertFalse(fm.fileExists(atPath: orphan.path))

        // Crash point C: manifest committed; a reopened process preserves the referenced object.
        let batch = ImportBatchRecord(createdAtMilliseconds: 10, requestedItemCount: 1)
        try secondRepository.insertBatchForTesting(batch)
        let validBytes = Data([0xcf, 0xfa, 0xed, 0xfe])
        var budget = try BatchBudget(policy: testPolicy(single: 100, batch: 100))
        let receipt = try secondStore.stage(
            from: ChunkReader(data: validBytes, chunkSize: 4096),
            expectedSourceBytes: Int64(validBytes.count),
            policy: testPolicy(single: 100, batch: 100), budget: &budget
        )
        let validMaterial = ImportedMaterialRecord(
            batchID: batch.id, selectionIndex: 0, createdAtMilliseconds: 11,
            safeDisplayName: "committed.bin", declaredExtension: "bin",
            byteCount: receipt.byteCount, sha256: receipt.sha256,
            stagedObjectID: receipt.stagedObjectID,
            transferStatus: .staged, inspectionStatus: .notStarted
        )
        try secondRepository.commitMaterial(validMaterial)
        try secondRepository.commitTerminalBatch(
            batchID: batch.id, generation: batch.generation, status: .completed
        )
        let thirdRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let thirdStore = try makeStore(at: stagingRoot)
        let thirdRecovery = try thirdRepository.recoverStagingStore(thirdStore)
        XCTAssertEqual(thirdRecovery.removedOrphanCount, 0)
        XCTAssertNoThrow(try thirdStore.withReadOnlyData(objectID: receipt.stagedObjectID) { $0 })

        // Crash point D: manifest reference removed, object deletion not yet run.
        _ = try thirdRepository.removeMaterial(id: validMaterial.id)
        let fourthRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let fourthStore = try makeStore(at: stagingRoot)
        let fourthRecovery = try fourthRepository.recoverStagingStore(fourthStore, minimumOrphanAge: 0)
        XCTAssertEqual(fourthRecovery.removedOrphanCount, 1)
        XCTAssertThrowsError(try fourthStore.withReadOnlyData(objectID: receipt.stagedObjectID) { $0 })

        // Crash point E: metadata references an object that is already missing; recovery never fabricates it.
        let missingBatch = ImportBatchRecord(createdAtMilliseconds: 12, requestedItemCount: 1)
        try fourthRepository.insertBatchForTesting(missingBatch)
        let missingID = UUID()
        let missingMaterial = ImportedMaterialRecord(
            batchID: missingBatch.id, selectionIndex: 0, createdAtMilliseconds: 12,
            safeDisplayName: "missing.bin", declaredExtension: "bin", byteCount: 4,
            sha256: String(repeating: "a", count: 64), stagedObjectID: missingID,
            transferStatus: .staged, inspectionStatus: .notStarted
        )
        try fourthRepository.commitMaterial(missingMaterial)
        try fourthRepository.commitTerminalBatch(
            batchID: missingBatch.id, generation: missingBatch.generation, status: .completed
        )
        let fifthRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let fifthStore = try makeStore(at: stagingRoot)
        _ = try fifthRepository.recoverStagingStore(fifthStore)
        XCTAssertEqual(try fifthRepository.loadSnapshot().materials, [missingMaterial])
        XCTAssertThrowsError(try fifthStore.withReadOnlyData(objectID: missingID) { $0 })
    }

    func testDiagnosticLogWhitelistDropsPathsURLsTokensAndRawMaterial() throws {
        let marker = "PRIVATE-SECRET-MARKER"
        let record = try ImportDiagnosticLogRecord.sanitize([
            "event_code": "input_too_large",
            "stage": "PREFLIGHT",
            "retryable": "false",
            "byte_count": "268435457",
            "item_count": "5",
            "file_url": "file:///private/\(marker)",
            "file_path": "/Users/example/\(marker)",
            "token": marker,
            "raw_content": marker,
            "selection_name": marker,
            "message": marker
        ])
        let json = String(decoding: try record.encodedJSON(), as: UTF8.self)
        XCTAssertTrue(json.contains("input_too_large"))
        XCTAssertTrue(json.contains("268435457"))
        XCTAssertFalse(json.contains(marker))
        XCTAssertFalse(json.contains("file_url"))
        XCTAssertFalse(json.contains("file_path"))
        XCTAssertFalse(json.contains("token"))
        XCTAssertFalse(json.contains("raw_content"))
        XCTAssertFalse(json.contains("selection_name"))
        XCTAssertFalse(json.contains("message"))
    }

    func testDiagnosticLogRejectsFreeFormAndNegativeValues() {
        XCTAssertThrowsError(try ImportDiagnosticLogRecord(
            eventCode: "path=/private/secret", stage: "COPY", retryable: false
        ))
        XCTAssertThrowsError(try ImportDiagnosticLogRecord.sanitize([
            "event_code": "read_failed", "stage": "COPY", "retryable": "true", "byte_count": "-1"
        ]))
    }

    func testImportCoreHasNoForbiddenExternalSideEffectCallSites() throws {
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/WQHDImportCore")
        let enumerator = FileManager.default.enumerator(
            at: sourceRoot, includingPropertiesForKeys: nil
        )!
        let forbidden = [
            // Network, process launch, and arbitrary code loading.
            "URLSession", "NWConnection", "Process()", "posix_spawn(", "execve(", "dlopen(", "dlsym(",
            // App/device automation and cross-process notification.
            "UIApplication.shared", "UIApplication.open(", "UIDevice.current", "NSWorkspace.shared",
            "NotificationCenter.default.post", "DistributedNotificationCenter",
            // Preferences/keychain mutation and external sandbox/token routes.
            "UserDefaults.standard.set(", "CFPreferencesSetAppValue", "SecItemAdd(", "SecItemUpdate(",
            "sandbox_extension_consume", "WQAccess", "HotdogAccess", "WorseQuery", "Hotdog",
            "MobileGestalt", "GestaltX", "targetApp.write", "targetApp.apply",
            // Dynamic runtime mutation / injection entry points.
            "method_exchangeImplementations(", "class_replaceMethod(", "MSHookFunction(",
            "MSHookMessageEx(", "substrate.h", "fishhook"
        ]
        var scannedFiles = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            scannedFiles += 1
            let source = try String(contentsOf: url, encoding: .utf8)
            for token in forbidden {
                XCTAssertFalse(source.contains(token), "Forbidden side-effect symbol \(token) found in \(url.lastPathComponent)")
            }
        }
        XCTAssertGreaterThan(scannedFiles, 0)
    }
}


extension ImportCoreTests {
    func testDiagnosticLogCodableRoundTripPreservesValidatedFields() throws {
        let original = try ImportDiagnosticLogRecord(
            eventCode: "copy_failed",
            stage: "STAGING",
            retryable: true,
            byteCount: 4096,
            itemCount: 2
        )
        let encoded = try original.encodedJSON()
        let decoded = try JSONDecoder().decode(ImportDiagnosticLogRecord.self, from: encoded)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(try decoded.encodedJSON(), encoded)
    }

    func testDiagnosticLogDecodingRejectsInvalidIdentifiers() throws {
        let payloads = [
            #"{"eventCode":"../private","stage":"COPY","retryable":false}"#,
            #"{"eventCode":"copy_failed","stage":"COPY\nPRIVATE","retryable":false}"#
        ]
        for payload in payloads {
            XCTAssertThrowsError(
                try JSONDecoder().decode(
                    ImportDiagnosticLogRecord.self,
                    from: Data(payload.utf8)
                )
            )
        }
    }

    func testDiagnosticLogDecodingRejectsNegativeCounts() throws {
        let payloads = [
            #"{"eventCode":"copy_failed","stage":"COPY","retryable":false,"byteCount":-1}"#,
            #"{"eventCode":"copy_failed","stage":"COPY","retryable":false,"itemCount":-1}"#
        ]
        for payload in payloads {
            XCTAssertThrowsError(
                try JSONDecoder().decode(
                    ImportDiagnosticLogRecord.self,
                    from: Data(payload.utf8)
                )
            )
        }
    }

    func testDiagnosticLogDecodingDropsUnknownSensitiveJSONFields() throws {
        let marker = "PRIVATE-LOG-MARKER"
        let payload = """
        {
          "eventCode": "copy_failed",
          "stage": "COPY",
          "retryable": false,
          "token": "\(marker)",
          "path": "/private/\(marker)",
          "message": "\(marker)"
        }
        """
        let decoded = try JSONDecoder().decode(
            ImportDiagnosticLogRecord.self,
            from: Data(payload.utf8)
        )
        let encoded = String(decoding: try decoded.encodedJSON(), as: UTF8.self)
        XCTAssertTrue(encoded.contains("copy_failed"))
        XCTAssertFalse(encoded.contains(marker))
        XCTAssertFalse(encoded.contains("token"))
        XCTAssertFalse(encoded.contains("path"))
        XCTAssertFalse(encoded.contains("message"))
    }
}


extension ImportCoreTests {
    func testStagingRecoveryIsIdempotentAcrossRepeatedRuns() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let bytes = Data([0xcf, 0xfa, 0xed, 0xfe])
        var budget = try BatchBudget(policy: testPolicy(single: 100, batch: 100))
        let receipt = try store.stage(
            from: ChunkReader(data: bytes, chunkSize: 4096),
            expectedSourceBytes: Int64(bytes.count),
            policy: testPolicy(single: 100, batch: 100),
            budget: &budget
        )

        let orphanID = UUID()
        let orphanURL = root.appendingPathComponent("objects")
            .appendingPathComponent(orphanID.uuidString.lowercased())
        XCTAssertTrue(FileManager.default.createFile(atPath: orphanURL.path, contents: Data([9])))

        let partialID = UUID()
        let partialURL = root.appendingPathComponent("tmp")
            .appendingPathComponent(partialID.uuidString.lowercased() + ".partial")
        XCTAssertTrue(FileManager.default.createFile(atPath: partialURL.path, contents: Data([8])))

        let first = try store.recoverOrphanedObjects(referencedIDsProvider: { Set([receipt.stagedObjectID]) }, minimumOrphanAge: 0)
        XCTAssertEqual(first.removedPartialCount, 1)
        XCTAssertEqual(first.removedOrphanCount, 1)

        let second = try store.recoverOrphanedObjects(referencedIDsProvider: { Set([receipt.stagedObjectID]) }, minimumOrphanAge: 0)
        XCTAssertEqual(second.removedPartialCount, 0)
        XCTAssertEqual(second.removedOrphanCount, 0)
        XCTAssertEqual(try store.withReadOnlyData(objectID: receipt.stagedObjectID) { $0 }, bytes)
    }

    func testStagingRecoveryPreservesUnknownPartialNamesAndRemovesNonCanonicalUUIDObjects() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)

        let unknownPartial = root.appendingPathComponent("tmp/crash.partial")
        XCTAssertTrue(FileManager.default.createFile(
            atPath: unknownPartial.path,
            contents: Data([1])
        ))

        let referencedID = UUID()
        let nonCanonicalObject = root.appendingPathComponent("objects")
            .appendingPathComponent(referencedID.uuidString)
        XCTAssertTrue(FileManager.default.createFile(
            atPath: nonCanonicalObject.path,
            contents: Data([2])
        ))

        let summary = try store.recoverOrphanedObjects(referencedIDsProvider: { Set([referencedID]) }, minimumOrphanAge: 0)
        XCTAssertEqual(summary.removedPartialCount, 0)
        XCTAssertEqual(summary.removedOrphanCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknownPartial.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: nonCanonicalObject.path))
        XCTAssertThrowsError(try store.withReadOnlyData(objectID: referencedID) { $0 })
    }
}


extension ImportCoreTests {
    func testStagingRecoveryRetainsRecentOrphanUntilGracePeriodExpires() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let orphanID = UUID()
        let orphanURL = root.appendingPathComponent("objects")
            .appendingPathComponent(orphanID.uuidString.lowercased())
        XCTAssertTrue(FileManager.default.createFile(atPath: orphanURL.path, contents: Data([7])))

        let first = try store.recoverOrphanedObjects(referencedIDsProvider: { Set<UUID>() })
        XCTAssertEqual(first.removedOrphanCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))

        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -48 * 60 * 60)],
            ofItemAtPath: orphanURL.path
        )
        let second = try store.recoverOrphanedObjects(referencedIDsProvider: { Set<UUID>() })
        XCTAssertEqual(second.removedOrphanCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
    }
}


extension ImportCoreTests {
    func testJSONInventoryRepositorySerializesMutationsAcrossInstances() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let repositories = try (0..<8).map { _ in
            try JSONInventoryRepository(directoryURL: root)
        }
        let batches = (0..<8).map { index in
            ImportBatchRecord(createdAtMilliseconds: Int64(index + 1), requestedItemCount: 1)
        }

        DispatchQueue.concurrentPerform(iterations: repositories.count) { index in
            try? repositories[index].beginBatch(batches[index])
        }

        let reopened = try JSONInventoryRepository(directoryURL: root)
        let snapshot = try reopened.loadSnapshot()
        XCTAssertEqual(snapshot.batches.count, batches.count)
        XCTAssertEqual(Set(snapshot.batches.map(\.id)), Set(batches.map(\.id)))
    }

    func testInventoryRepositoryReopenCleansOnlyCanonicalManifestPartials() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try JSONInventoryRepository(directoryURL: root)

        let validPartial = root.appendingPathComponent(
            ".inventory-v1.json.\(UUID().uuidString.lowercased()).partial"
        )
        let unknownPartial = root.appendingPathComponent(".inventory-v1.json.not-a-uuid.partial")
        XCTAssertTrue(FileManager.default.createFile(atPath: validPartial.path, contents: Data([1])))
        XCTAssertTrue(FileManager.default.createFile(atPath: unknownPartial.path, contents: Data([2])))

        _ = try JSONInventoryRepository(directoryURL: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: validPartial.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknownPartial.path))
    }
}


extension ImportCoreTests {
    func testInventoryRepositoryAtomicallyRejectsConcurrentDuplicateBatchIDs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repositories = try (0..<2).map { _ in
            try JSONInventoryRepository(directoryURL: root)
        }
        let batch = ImportBatchRecord(
            id: UUID(),
            createdAtMilliseconds: 10,
            requestedItemCount: 1
        )
        let successes = LockedInteger()
        let duplicates = LockedInteger()
        let failures = LockedInteger()

        DispatchQueue.concurrentPerform(iterations: repositories.count) { index in
            do {
                try repositories[index].beginBatch(batch)
                successes.increment()
            } catch InventoryRepositoryError.duplicateBatchID {
                duplicates.increment()
            } catch {
                failures.increment()
            }
        }

        XCTAssertEqual(successes.value, 1)
        XCTAssertEqual(duplicates.value, 1)
        XCTAssertEqual(failures.value, 0)
        let snapshot = try repositories[0].loadSnapshot()
        XCTAssertEqual(snapshot.batches.map(\.id), [batch.id])
    }

    func testImportManagerRejectsReusedBatchIDBeforeOpeningSecondSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = DocumentSelection(displayName: "first.bin", declaredExtension: "bin", reportedSize: 4)
        let second = DocumentSelection(displayName: "second.bin", declaredExtension: "bin", reportedSize: 4)
        let adapter = FakeDocumentSourceAdapter(sources: [
            first.id: Data([1, 2, 3, 4]),
            second.id: Data([5, 6, 7, 8])
        ])
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: try makeStore(at: root.appendingPathComponent("staging")),
            repository: repository,
            inspector: ReadyInspector()
        )
        let batchID = UUID()

        let firstResult = try await manager.importBatch(
            selections: [first],
            policy: testPolicy(single: 100, batch: 100),
            batchID: batchID
        )
        XCTAssertEqual(firstResult.batch.status, .completed)

        do {
            _ = try await manager.importBatch(
                selections: [second],
                policy: testPolicy(single: 100, batch: 100),
                batchID: batchID
            )
            XCTFail("Expected duplicateBatchID")
        } catch {
            XCTAssertEqual(error as? InventoryRepositoryError, .duplicateBatchID)
        }

        XCTAssertEqual(adapter.startCount, 1)
        let snapshot = try repository.loadSnapshot()
        XCTAssertEqual(snapshot.batches.count, 1)
        XCTAssertEqual(snapshot.batches.first?.materialIDs, firstResult.materials.map(\.id))
        XCTAssertEqual(snapshot.materials.count, 1)
    }
}



extension ImportCoreTests {
    func testIndependentImportManagersPreserveConcurrentDistinctBatches() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let firstSelection = DocumentSelection(
            displayName: "manager-one.bin", declaredExtension: "bin", reportedSize: 4
        )
        let secondSelection = DocumentSelection(
            displayName: "manager-two.bin", declaredExtension: "bin", reportedSize: 4
        )
        let firstAdapter = FakeDocumentSourceAdapter(sources: [
            firstSelection.id: Data([1, 2, 3, 4])
        ])
        let secondAdapter = FakeDocumentSourceAdapter(sources: [
            secondSelection.id: Data([5, 6, 7, 8])
        ])
        let stagingRoot = root.appendingPathComponent("staging")
        let inventoryRoot = root.appendingPathComponent("inventory")
        let firstRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let secondRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let firstManager = ImportManager(
            sourceAdapter: firstAdapter,
            stagingStore: try makeStore(at: stagingRoot),
            repository: firstRepository,
            inspector: ReadyInspector()
        )
        let secondManager = ImportManager(
            sourceAdapter: secondAdapter,
            stagingStore: try makeStore(at: stagingRoot),
            repository: secondRepository,
            inspector: ReadyInspector()
        )

        let policy = testPolicy(single: 100, batch: 100)
        async let firstResult = firstManager.importBatch(
            selections: [firstSelection],
            policy: policy
        )
        async let secondResult = secondManager.importBatch(
            selections: [secondSelection],
            policy: policy
        )
        let (first, second) = try await (firstResult, secondResult)

        XCTAssertEqual(first.batch.status, .completed)
        XCTAssertEqual(second.batch.status, .completed)
        XCTAssertEqual(firstAdapter.startCount, 1)
        XCTAssertEqual(secondAdapter.startCount, 1)

        let snapshot = try firstRepository.loadSnapshot()
        XCTAssertEqual(snapshot.batches.count, 2)
        XCTAssertEqual(snapshot.materials.count, 2)
        let batchMaterials = Dictionary(
            uniqueKeysWithValues: snapshot.batches.map { ($0.id, $0.materialIDs) }
        )
        XCTAssertEqual(batchMaterials[first.batch.id], first.materials.map(\.id))
        XCTAssertEqual(batchMaterials[second.batch.id], second.materials.map(\.id))
        XCTAssertEqual(try firstRepository.referencedStagedObjectIDs().count, 2)
    }
}


private final class LockedInteger: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func increment() {
        lock.lock()
        storage += 1
        lock.unlock()
    }
}

private enum SyntheticImportFixtures {
    static func machODylib() -> Data {
        var bytes: [UInt8] = [0xcf, 0xfa, 0xed, 0xfe]
        append32(0x0100000c, to: &bytes) // CPU_TYPE_ARM64
        append32(0, to: &bytes)
        append32(6, to: &bytes) // MH_DYLIB
        append32(1, to: &bytes)
        append32(40, to: &bytes)
        append32(0x4, to: &bytes)
        append32(0, to: &bytes)

        var command: [UInt8] = []
        append32(0x0000000d, to: &command) // LC_ID_DYLIB
        append32(40, to: &command)
        append32(24, to: &command)
        append32(0, to: &command)
        append32(0x00010000, to: &command)
        append32(0x00010000, to: &command)
        command += Array("@rpath/F.dylib".utf8)
        command.append(0)
        while command.count < 40 { command.append(0) }
        bytes += command
        precondition(bytes.count == 72)
        return Data(bytes)
    }

    static func zipBundle(pathTraversal: Bool = false) -> Data {
        if pathTraversal {
            return makeZIP(entries: [("../escape.txt", Data("synthetic".utf8))])
        }
        return makeZIP(entries: [
            ("bundle/", Data()),
            ("bundle/Info.plist", Data("synthetic plist fixture".utf8))
        ])
    }

    static func debArchive() -> Data {
        let controlTar = makeTar(entries: [
            ("./control", Data("Package: wqhd-fixture\nVersion: 1.0\nArchitecture: iphoneos-arm\nDescription: synthetic fixture\n".utf8)),
            ("./postinst", Data("#!/bin/sh\n# synthetic fixture only; never executed\nexit 0\n".utf8))
        ])
        let dataTar = makeTar(entries: [
            ("./usr/share/wqhd-fixture.txt", Data("synthetic package payload\n".utf8))
        ])

        var bytes = Array("!<arch>\n".utf8)
        bytes += makeARMember(name: "debian-binary", payload: Data("2.0\n".utf8))
        bytes += makeARMember(name: "control.tar", payload: controlTar)
        bytes += makeARMember(name: "data.tar", payload: dataTar)
        return Data(bytes)
    }

    private static func makeZIP(entries: [(String, Data)]) -> Data {
        var local: [UInt8] = []
        var central: [UInt8] = []

        for (name, payload) in entries {
            let nameBytes = Array(name.utf8)
            let crc = crc32(payload)
            let offset = UInt32(local.count)
            let size = UInt32(payload.count)

            append32(0x04034b50, to: &local)
            append16(20, to: &local)
            append16(0, to: &local) // flags
            append16(0, to: &local) // stored
            append16(0, to: &local)
            append16(0, to: &local)
            append32(crc, to: &local)
            append32(size, to: &local)
            append32(size, to: &local)
            append16(UInt16(nameBytes.count), to: &local)
            append16(0, to: &local)
            local += nameBytes
            local += payload

            append32(0x02014b50, to: &central)
            append16(20, to: &central)
            append16(20, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append32(crc, to: &central)
            append32(size, to: &central)
            append32(size, to: &central)
            append16(UInt16(nameBytes.count), to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append32(name.hasSuffix("/") ? 0x10 : 0, to: &central)
            append32(offset, to: &central)
            central += nameBytes
        }

        let centralOffset = UInt32(local.count)
        let centralSize = UInt32(central.count)
        var bytes = local
        bytes += central
        append32(0x06054b50, to: &bytes)
        append16(0, to: &bytes)
        append16(0, to: &bytes)
        append16(UInt16(entries.count), to: &bytes)
        append16(UInt16(entries.count), to: &bytes)
        append32(centralSize, to: &bytes)
        append32(centralOffset, to: &bytes)
        append16(0, to: &bytes)
        return Data(bytes)
    }

    private static func makeARMember(name: String, payload: Data) -> [UInt8] {
        var bytes: [UInt8] = []
        appendField(name + "/", width: 16, to: &bytes)
        appendField("0", width: 12, to: &bytes)
        appendField("0", width: 6, to: &bytes)
        appendField("0", width: 6, to: &bytes)
        appendField("100644", width: 8, to: &bytes)
        appendField(String(payload.count), width: 10, to: &bytes)
        bytes += [0x60, 0x0a]
        bytes += payload
        if payload.count % 2 == 1 { bytes.append(0x0a) }
        precondition(bytes.count >= 60)
        return bytes
    }

    private static func makeTar(entries: [(String, Data)]) -> Data {
        var archive: [UInt8] = []
        for (name, payload) in entries {
            var header = [UInt8](repeating: 0, count: 512)
            writeASCII(name, into: &header, offset: 0, width: 100)
            writeASCII("0000644\u{0}", into: &header, offset: 100, width: 8)
            writeASCII("0000000\u{0}", into: &header, offset: 108, width: 8)
            writeASCII("0000000\u{0}", into: &header, offset: 116, width: 8)
            writeASCII(String(format: "%011o", payload.count) + "\u{0}", into: &header, offset: 124, width: 12)
            writeASCII("00000000000\u{0}", into: &header, offset: 136, width: 12)
            for index in 148..<156 { header[index] = 0x20 }
            header[156] = UInt8(ascii: "0")
            writeASCII("ustar\u{0}", into: &header, offset: 257, width: 6)
            writeASCII("00", into: &header, offset: 263, width: 2)

            let checksum = header.reduce(UInt64(0)) { $0 + UInt64($1) }
            writeASCII(String(format: "%06o", checksum) + "\u{0} ", into: &header, offset: 148, width: 8)

            archive += header
            archive += payload
            let remainder = payload.count % 512
            if remainder != 0 {
                archive += [UInt8](repeating: 0, count: 512 - remainder)
            }
        }
        archive += [UInt8](repeating: 0, count: 1024)
        return Data(archive)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
            }
        }
        return crc ^ 0xffff_ffff
    }

    private static func append16(_ value: UInt16, to bytes: inout [UInt8]) {
        bytes += [UInt8(value & 0xff), UInt8((value >> 8) & 0xff)]
    }

    private static func append32(_ value: UInt32, to bytes: inout [UInt8]) {
        bytes += [
            UInt8(value & 0xff), UInt8((value >> 8) & 0xff),
            UInt8((value >> 16) & 0xff), UInt8((value >> 24) & 0xff)
        ]
    }

    private static func appendField(_ value: String, width: Int, to bytes: inout [UInt8]) {
        let valueBytes = Array(value.utf8.prefix(width))
        bytes += valueBytes
        if valueBytes.count < width {
            bytes += [UInt8](repeating: 0x20, count: width - valueBytes.count)
        }
    }

    private static func writeASCII(_ value: String, into bytes: inout [UInt8], offset: Int, width: Int) {
        let valueBytes = Array(value.utf8.prefix(width))
        for index in 0..<width {
            bytes[offset + index] = index < valueBytes.count ? valueBytes[index] : 0
        }
    }
}


extension ImportCoreTests {
    func testImportManagerStagesMachOZIPAndDebFixturesWithoutUnpacking() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let fixtures = [
            SyntheticImportFixtures.machODylib(),
            SyntheticImportFixtures.zipBundle(),
            SyntheticImportFixtures.debArchive()
        ]
        let selections = [
            DocumentSelection(displayName: "synthetic.dylib", declaredExtension: "dylib", reportedSize: Int64(fixtures[0].count)),
            DocumentSelection(displayName: "bundle.txt", declaredExtension: "txt", reportedSize: Int64(fixtures[1].count)),
            DocumentSelection(displayName: "synthetic.deb", declaredExtension: "deb", reportedSize: Int64(fixtures[2].count))
        ]
        let adapter = FakeDocumentSourceAdapter(
            sources: Dictionary(uniqueKeysWithValues: zip(selections.map(\.id), fixtures))
        )
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let inspector = StagedObjectInspector(stagingStore: store)
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: store,
            repository: repository,
            inspector: inspector
        )

        let result = try await manager.importBatch(
            selections: selections,
            policy: testPolicy(single: 100_000, batch: 100_000)
        )

        XCTAssertEqual(result.materials.count, 3)
        XCTAssertEqual(result.materials.map(\.selectionIndex), [0, 1, 2])
        XCTAssertEqual(result.materials.map(\.transferStatus), [.staged, .staged, .staged])
        XCTAssertEqual(result.materials.map(\.inspectionStatus), [.ready, .ready, .ready])
        XCTAssertEqual(adapter.startCount, 3)
        XCTAssertEqual(adapter.stopCount, 3)

        let macho = try inspector.inspectReport(
            objectID: try XCTUnwrap(result.materials[0].stagedObjectID),
            fileName: result.materials[0].safeDisplayName,
            expectedByteCount: result.materials[0].byteCount,
            expectedSHA256: try XCTUnwrap(result.materials[0].sha256)
        )
        XCTAssertEqual(macho.kind, .machO)
        XCTAssertTrue(macho.facts.contains("位数：64-bit"))
        XCTAssertTrue(macho.facts.contains("CPU类型：0x0100000C"))
        XCTAssertTrue(macho.facts.contains("文件类型：0x00000006"))
        XCTAssertTrue(macho.facts.joined(separator: "\n").contains("LC_ID_DYLIB：@rpath/F.dylib"))

        let zip = try inspector.inspectReport(
            objectID: try XCTUnwrap(result.materials[1].stagedObjectID),
            fileName: result.materials[1].safeDisplayName,
            expectedByteCount: result.materials[1].byteCount,
            expectedSHA256: try XCTUnwrap(result.materials[1].sha256)
        )
        XCTAssertEqual(zip.kind, .zipArchive)
        XCTAssertTrue(zip.facts.contains("ZIP条目数量：2"))
        XCTAssertTrue(zip.facts.contains(where: { $0.contains("bundle/Info.plist") }))

        let deb = try inspector.inspectReport(
            objectID: try XCTUnwrap(result.materials[2].stagedObjectID),
            fileName: result.materials[2].safeDisplayName,
            expectedByteCount: result.materials[2].byteCount,
            expectedSHA256: try XCTUnwrap(result.materials[2].sha256)
        )
        XCTAssertEqual(deb.kind, .arArchive)
        XCTAssertTrue(deb.facts.contains(where: { $0.contains("debian-binary") }))
        XCTAssertTrue(deb.facts.contains(where: { $0.contains("control.tar") }))
        XCTAssertTrue(deb.facts.contains(where: { $0.contains("data.tar") }))
        XCTAssertTrue(deb.facts.contains(where: { $0.contains("Deb结构候选：匹配") }))

        for index in fixtures.indices {
            let material = result.materials[index]
            let stored = try store.withReadOnlyData(
                objectID: try XCTUnwrap(material.stagedObjectID)
            ) { $0 }
            XCTAssertEqual(stored, fixtures[index], "staged bytes changed for fixture \(index)")
        }

        let objectNames = try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("staging/objects").path
        )
        XCTAssertEqual(objectNames.count, 3)
        XCTAssertTrue(objectNames.allSatisfy {
            guard let id = UUID(uuidString: $0) else { return false }
            return id.uuidString.lowercased() == $0
        })
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("staging/tmp").path
        ).isEmpty)
    }

    func testImportManagerStagesButDoesNotExtractPathTraversalZIPFixture() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = SyntheticImportFixtures.zipBundle(pathTraversal: true)
        let selection = DocumentSelection(
            displayName: "malicious-looking.txt",
            declaredExtension: "txt",
            reportedSize: Int64(bytes.count)
        )
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: bytes])
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let inspector = StagedObjectInspector(stagingStore: store)
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: store,
            repository: try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory")),
            inspector: inspector
        )

        let result = try await manager.importBatch(
            selections: [selection], policy: testPolicy(single: 100_000, batch: 100_000)
        )

        let material = try XCTUnwrap(result.materials.first)
        XCTAssertEqual(material.transferStatus, .staged)
        XCTAssertEqual(material.inspectionStatus, .malformed)
        let stored = try store.withReadOnlyData(
            objectID: try XCTUnwrap(material.stagedObjectID)
        ) { $0 }
        XCTAssertEqual(stored, bytes)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("staging/objects").path
        ).count == 1)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("staging/tmp").path
        ).isEmpty)
    }
}


extension ImportCoreTests {
    func testRecoveryReferenceSnapshotFailureLeavesStoreUntouchedAndReleasesBarrier() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let partialID = UUID()
        let partialURL = root.appendingPathComponent("tmp")
            .appendingPathComponent(partialID.uuidString.lowercased() + ".partial")
        let orphanID = UUID()
        let orphanURL = root.appendingPathComponent("objects")
            .appendingPathComponent(orphanID.uuidString.lowercased())
        XCTAssertTrue(FileManager.default.createFile(atPath: partialURL.path, contents: Data([1])))
        XCTAssertTrue(FileManager.default.createFile(atPath: orphanURL.path, contents: Data([2])))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -48 * 60 * 60)],
            ofItemAtPath: orphanURL.path
        )

        XCTAssertThrowsError(try store.recoverOrphanedObjects(
            referencedIDsProvider: { throw TestFailure.injectedReadFailure },
            minimumOrphanAge: 0
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: partialURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))

        let recovered = try store.recoverOrphanedObjects(
            referencedIDsProvider: { Set<UUID>() },
            minimumOrphanAge: 0
        )
        XCTAssertEqual(recovered.removedPartialCount, 1)
        XCTAssertEqual(recovered.removedOrphanCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
    }

    func testRecoveryRejectsInvalidOrphanGracePeriodsWithoutMutation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let orphanID = UUID()
        let orphanURL = root.appendingPathComponent("objects")
            .appendingPathComponent(orphanID.uuidString.lowercased())
        XCTAssertTrue(FileManager.default.createFile(atPath: orphanURL.path, contents: Data([3])))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -48 * 60 * 60)],
            ofItemAtPath: orphanURL.path
        )

        for invalidAge in [-1, Double.infinity, Double.nan] {
            XCTAssertThrowsError(try store.recoverOrphanedObjects(
                referencedIDsProvider: { Set<UUID>() },
                minimumOrphanAge: invalidAge
            )) {
                XCTAssertEqual($0 as? StagingStoreError, .invalidOrphanGracePeriod)
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))
        }

        let recovered = try store.recoverOrphanedObjects(
            referencedIDsProvider: { Set<UUID>() },
            minimumOrphanAge: 0
        )
        XCTAssertEqual(recovered.removedOrphanCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
    }
}


extension ImportCoreTests {
    func testRecoveryFailsClosedWhenOrphanModificationDateIsUnavailable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let orphanID = UUID()
        let orphanURL = root.appendingPathComponent("objects")
            .appendingPathComponent(orphanID.uuidString.lowercased())
        try FileManager.default.createDirectory(
            at: orphanURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        XCTAssertTrue(FileManager.default.createFile(atPath: orphanURL.path, contents: Data([4])))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -48 * 60 * 60)],
            ofItemAtPath: orphanURL.path
        )

        let attributesProvider: (String) throws -> [FileAttributeKey: Any] = { path in
            var attributes = try FileManager.default.attributesOfItem(atPath: path)
            attributes.removeValue(forKey: .modificationDate)
            return attributes
        }
        let injectedAttributes = try attributesProvider(orphanURL.path)
        XCTAssertNil(injectedAttributes[.modificationDate])

        let guardedStore = try LocalStagingStore(
            rootURL: root,
            capacityProvider: FixedCapacityProvider(capacity: 10_000),
            digestFactory: TestDigestFactory(shouldFail: false)
        )
        let guarded = try guardedStore.recoverOrphanedObjects(
            referencedIDsProvider: { Set<UUID>() },
            minimumOrphanAge: 0,
            attributesProvider: attributesProvider
        )
        XCTAssertEqual(guarded.removedOrphanCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphanURL.path))

        let retryStore = try makeStore(at: root)
        let retried = try retryStore.recoverOrphanedObjects(
            referencedIDsProvider: { Set<UUID>() },
            minimumOrphanAge: 0
        )
        XCTAssertEqual(retried.removedOrphanCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
    }

    func testRecoveryRemovalFailureLeavesOrphanForNextPass() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let orphanID = UUID()
        let orphanURL = root.appendingPathComponent("objects")
            .appendingPathComponent(orphanID.uuidString.lowercased())
        let fileManager = FailOnceOrphanRemovalFileManager(
            targetName: orphanURL.lastPathComponent
        )
        try fileManager.createDirectory(
            at: orphanURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        XCTAssertTrue(fileManager.createFile(atPath: orphanURL.path, contents: Data([5])))
        try fileManager.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -48 * 60 * 60)],
            ofItemAtPath: orphanURL.path
        )
        let store = try LocalStagingStore(
            rootURL: root,
            capacityProvider: FixedCapacityProvider(capacity: 10_000),
            digestFactory: TestDigestFactory(shouldFail: false),
            fileManager: fileManager
        )

        XCTAssertThrowsError(try store.recoverOrphanedObjects(
            referencedIDsProvider: { Set<UUID>() },
            minimumOrphanAge: 0
        ))
        XCTAssertTrue(fileManager.fileExists(atPath: orphanURL.path))

        let retried = try store.recoverOrphanedObjects(
            referencedIDsProvider: { Set<UUID>() },
            minimumOrphanAge: 0
        )
        XCTAssertEqual(retried.removedOrphanCount, 1)
        XCTAssertFalse(fileManager.fileExists(atPath: orphanURL.path))
    }
}

private final class MissingModificationDateFileManager: FileManager, @unchecked Sendable {
    private let targetPath: String

    init(targetPath: String) {
        self.targetPath = targetPath
        super.init()
    }

    override func attributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
        var attributes = try super.attributesOfItem(atPath: path)
        if path == targetPath {
            attributes.removeValue(forKey: .modificationDate)
        }
        return attributes
    }
}

private final class FailOnceOrphanRemovalFileManager: FileManager, @unchecked Sendable {
    private let failureLock = NSLock()
    private let targetName: String
    private var shouldFail = true

    init(targetName: String) {
        self.targetName = targetName
        super.init()
    }

    override func removeItem(at URL: URL) throws {
        failureLock.lock()
        let fail = shouldFail && URL.lastPathComponent == targetName
        if fail { shouldFail = false }
        failureLock.unlock()
        if fail { throw TestFailure.injectedRecoveryFailure }
        try super.removeItem(at: URL)
    }
}


extension ImportCoreTests {
    func testPersistentCancellationCommitFailureDoesNotPublishAcceptanceAndCanRetry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(
            directoryURL: root,
            snapshotCommitter: FailOnceSnapshotCommitter(failingCommitIndex: 3)
        )
        let lease = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 50, requestedItemCount: 1)
        )
        defer { lease.release() }
        let manifestURL = root.appendingPathComponent("inventory-v1.json")
        let before = try Data(contentsOf: manifestURL)
        let requestID = UUID()

        XCTAssertThrowsError(try repository.requestCancellation(
            batchID: lease.batch.id,
            generation: lease.generation,
            requestID: requestID
        )) {
            XCTAssertEqual($0 as? TestFailure, .injectedCommitFailure)
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), before)

        let afterFailure = try JSONInventoryRepository(directoryURL: root)
        let persistedBeforeRetry = try afterFailure.loadSnapshot()
        XCTAssertNil(persistedBeforeRetry.batches.first?.cancellationRequestID)

        let retryRepository = try JSONInventoryRepository(directoryURL: root)
        XCTAssertEqual(try retryRepository.requestCancellation(
            batchID: lease.batch.id,
            generation: lease.generation,
            requestID: requestID
        ), .accepted)
        XCTAssertEqual(
            try retryRepository.loadSnapshot().batches.first?.cancellationRequestID,
            requestID
        )
    }
}


private final class FailOnceSnapshotCommitter: InventorySnapshotCommitter, @unchecked Sendable {
    private let lock = NSLock()
    private let failingCommitIndex: Int
    private var commitCount = 0

    init(failingCommitIndex: Int) {
        self.failingCommitIndex = failingCommitIndex
    }

    func commit(_ data: Data, to destinationURL: URL) throws {
        lock.lock()
        commitCount += 1
        let current = commitCount
        lock.unlock()
        if current == failingCommitIndex {
            throw TestFailure.injectedCommitFailure
        }
        try data.write(to: destinationURL, options: [.atomic])
    }
}


extension ImportCoreTests {
    func testCancelledOutcomeCommitFailurePreservesRequestWithoutPartialMaterialAndCanRetry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(
            directoryURL: root,
            snapshotCommitter: FailOnceSnapshotCommitter(failingCommitIndex: 4)
        )
        let lease = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 60, requestedItemCount: 1)
        )
        defer { lease.release() }
        let requestID = UUID()
        XCTAssertEqual(
            try repository.requestCancellation(
                batchID: lease.batch.id,
                generation: lease.generation,
                requestID: requestID
            ),
            .accepted
        )
        let manifestURL = root.appendingPathComponent("inventory-v1.json")
        let beforeCancelledMaterial = try Data(contentsOf: manifestURL)
        let cancelled = ImportedMaterialRecord(
            batchID: lease.batch.id,
            selectionIndex: 0,
            createdAtMilliseconds: 60,
            safeDisplayName: "cancelled-commit.bin",
            declaredExtension: "bin",
            byteCount: 0,
            sha256: nil,
            stagedObjectID: nil,
            transferStatus: .cancelled,
            inspectionStatus: .notStarted
        )

        XCTAssertThrowsError(try repository.commitCancelledOutcome(
            cancelled,
            generation: lease.generation
        )) {
            XCTAssertEqual($0 as? TestFailure, .injectedCommitFailure)
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), beforeCancelledMaterial)

        let afterFailure = try JSONInventoryRepository(directoryURL: root)
        let failedSnapshot = try afterFailure.loadSnapshot()
        XCTAssertEqual(failedSnapshot.batches.first?.status, .importing)
        XCTAssertEqual(failedSnapshot.batches.first?.cancellationRequestID, requestID)
        XCTAssertTrue(failedSnapshot.materials.isEmpty)

        let retryRepository = try JSONInventoryRepository(directoryURL: root)
        try retryRepository.commitCancelledOutcome(cancelled, generation: lease.generation)
        try retryRepository.commitTerminalBatch(
            batchID: lease.batch.id,
            generation: lease.generation,
            status: .cancelled
        )
        let completed = try retryRepository.loadSnapshot()
        XCTAssertEqual(completed.materials, [cancelled])
        XCTAssertEqual(completed.batches.first?.status, .cancelled)
        XCTAssertEqual(completed.batches.first?.terminalOutcome?.cancellationRequestID, requestID)
    }
}


extension ImportCoreTests {
    func testCancelledTerminalCommitFailurePreservesImportingStateAndCanRetry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(
            directoryURL: root,
            snapshotCommitter: FailOnceSnapshotCommitter(failingCommitIndex: 5)
        )
        let lease = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 70, requestedItemCount: 1)
        )
        defer { lease.release() }
        let requestID = UUID()
        XCTAssertEqual(
            try repository.requestCancellation(
                batchID: lease.batch.id,
                generation: lease.generation,
                requestID: requestID
            ),
            .accepted
        )
        let cancelled = ImportedMaterialRecord(
            batchID: lease.batch.id,
            selectionIndex: 0,
            createdAtMilliseconds: 70,
            safeDisplayName: "cancelled-terminal.bin",
            declaredExtension: "bin",
            byteCount: 0,
            sha256: nil,
            stagedObjectID: nil,
            transferStatus: .cancelled,
            inspectionStatus: .notStarted
        )
        try repository.commitCancelledOutcome(cancelled, generation: lease.generation)
        let manifestURL = root.appendingPathComponent("inventory-v1.json")
        let beforeTerminal = try Data(contentsOf: manifestURL)

        XCTAssertThrowsError(try repository.commitTerminalBatch(
            batchID: lease.batch.id,
            generation: lease.generation,
            status: .cancelled
        )) {
            XCTAssertEqual($0 as? TestFailure, .injectedCommitFailure)
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), beforeTerminal)

        let afterFailure = try JSONInventoryRepository(directoryURL: root)
        let failedSnapshot = try afterFailure.loadSnapshot()
        XCTAssertEqual(failedSnapshot.batches.first?.status, .importing)
        XCTAssertEqual(failedSnapshot.batches.first?.cancellationRequestID, requestID)
        XCTAssertNil(failedSnapshot.batches.first?.terminalOutcome)
        XCTAssertEqual(failedSnapshot.materials, [cancelled])

        let retryRepository = try JSONInventoryRepository(directoryURL: root)
        try retryRepository.commitTerminalBatch(
            batchID: lease.batch.id,
            generation: lease.generation,
            status: .cancelled
        )
        let completed = try retryRepository.loadSnapshot()
        XCTAssertEqual(completed.batches.first?.status, .cancelled)
        XCTAssertEqual(completed.batches.first?.terminalOutcome?.cancellationRequestID, requestID)
        XCTAssertEqual(completed.batches.first?.terminalOutcome?.materialIDs, [cancelled.id])
    }
}


extension ImportCoreTests {
    func testCommitOutcomeManifestFailurePreservesSnapshotAndCanRetry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(
            directoryURL: root,
            snapshotCommitter: FailOnceSnapshotCommitter(failingCommitIndex: 3)
        )
        let lease = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(createdAtMilliseconds: 80, requestedItemCount: 1)
        )
        defer { lease.release() }
        let material = ImportedMaterialRecord(
            batchID: lease.batch.id,
            selectionIndex: 0,
            createdAtMilliseconds: 80,
            safeDisplayName: "outcome-retry.bin",
            declaredExtension: "bin",
            byteCount: 1,
            sha256: String(repeating: "c", count: 64),
            stagedObjectID: UUID(),
            transferStatus: .staged,
            inspectionStatus: .ready
        )
        let issue = ImportIssueRecord(
            batchID: lease.batch.id,
            materialID: material.id,
            code: "inspection_warning",
            stage: "INSPECTION",
            message: "Synthetic issue for atomic outcome publication.",
            retryable: true
        )
        let manifestURL = root.appendingPathComponent("inventory-v1.json")
        let before = try Data(contentsOf: manifestURL)

        XCTAssertThrowsError(try repository.commitOutcome(
            material, issue: issue, generation: lease.generation
        )) {
            XCTAssertEqual($0 as? TestFailure, .injectedCommitFailure)
        }
        XCTAssertEqual(try Data(contentsOf: manifestURL), before)

        let afterFailure = try JSONInventoryRepository(directoryURL: root)
        let failedSnapshot = try afterFailure.loadSnapshot()
        XCTAssertTrue(failedSnapshot.materials.isEmpty)
        XCTAssertTrue(failedSnapshot.issues.isEmpty)
        XCTAssertTrue(failedSnapshot.batches.first?.materialIDs.isEmpty == true)
        XCTAssertTrue(failedSnapshot.batches.first?.issueIDs.isEmpty == true)

        let retryRepository = try JSONInventoryRepository(directoryURL: root)
        try retryRepository.commitOutcome(material, issue: issue, generation: lease.generation)
        let completed = try retryRepository.loadSnapshot()
        XCTAssertEqual(completed.materials, [material])
        XCTAssertEqual(completed.issues, [issue])
        XCTAssertEqual(completed.batches.first?.materialIDs, [material.id])
        XCTAssertEqual(completed.batches.first?.issueIDs, [issue.id])
    }

    func testImportManagerRetriesTransientOutcomeManifestFailureWithoutDowngradingMaterial() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let selection = DocumentSelection(
            displayName: "retry-staged.bin",
            declaredExtension: "bin",
            reportedSize: 4
        )
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data([1, 2, 3, 4])])
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let repository = try JSONInventoryRepository(
            directoryURL: root.appendingPathComponent("inventory"),
            snapshotCommitter: FailOnceSnapshotCommitter(failingCommitIndex: 4)
        )
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: store,
            repository: repository,
            inspector: ReadyInspector()
        )

        let result = try await manager.importBatch(
            selections: [selection],
            policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.batch.status, .completed)
        XCTAssertEqual(result.materials.count, 1)
        XCTAssertEqual(result.materials.first?.transferStatus, .staged)
        XCTAssertEqual(result.materials.first?.inspectionStatus, .ready)
        XCTAssertEqual(try repository.loadSnapshot().materials, result.materials)
        XCTAssertEqual(adapter.startCount, 1)
        XCTAssertEqual(adapter.stopCount, 1)
        XCTAssertEqual(
            try store.withReadOnlyData(objectID: try XCTUnwrap(result.materials.first?.stagedObjectID)) { $0 },
            Data([1, 2, 3, 4])
        )
    }
}


private final class OutcomeSignallingInventoryRepository: InventoryRepository, @unchecked Sendable {
    private let base: any InventoryRepository
    private let onOutcomeCommitted: @Sendable () -> Void

    init(
        base: any InventoryRepository,
        onOutcomeCommitted: @escaping @Sendable () -> Void
    ) {
        self.base = base
        self.onOutcomeCommitted = onOutcomeCommitted
    }

    func loadSnapshot() throws -> InventorySnapshot {
        try base.loadSnapshot()
    }

    func beginBatchAndAcquireActivity(_ batch: ImportBatchRecord) throws -> InventoryBatchActivityLease {
        try base.beginBatchAndAcquireActivity(batch)
    }

    func beginBatchAndAcquireActivity(_ batch: ImportBatchRecord, initialMaterials: [ImportedMaterialRecord]) throws -> InventoryBatchActivityLease {
        try base.beginBatchAndAcquireActivity(batch, initialMaterials: initialMaterials)
    }

    func markMaterialReading(materialID: UUID, generation: UUID) throws {
        try base.markMaterialReading(materialID: materialID, generation: generation)
    }

    func reconcileInterruptedBatches() throws -> Int {
        try base.reconcileInterruptedBatches()
    }

    func requestCancellation(
        batchID: UUID,
        generation: UUID,
        requestID: UUID
    ) throws -> CancellationRequestResult {
        try base.requestCancellation(batchID: batchID, generation: generation, requestID: requestID)
    }

    func commitOutcome(
        _ material: ImportedMaterialRecord,
        issue: ImportIssueRecord?,
        generation: UUID
    ) throws {
        try base.commitOutcome(material, issue: issue, generation: generation)
        onOutcomeCommitted()
    }

    func commitCancelledOutcome(_ material: ImportedMaterialRecord, generation: UUID) throws {
        try base.commitCancelledOutcome(material, generation: generation)
    }

    func commitTerminalBatch(
        batchID: UUID,
        generation: UUID,
        status: ImportBatchStatus
    ) throws {
        try base.commitTerminalBatch(batchID: batchID, generation: generation, status: status)
    }

    func acquireBatchMaintenanceLease(batchID: UUID) throws -> InventoryBatchMaintenanceLease {
        try base.acquireBatchMaintenanceLease(batchID: batchID)
    }

    func removeMaterial(
        id: UUID,
        maintenanceLease: InventoryBatchMaintenanceLease
    ) throws -> RemovalResult {
        try base.removeMaterial(id: id, maintenanceLease: maintenanceLease)
    }

    func removeMaterial(id: UUID) throws -> RemovalResult {
        try base.removeMaterial(id: id)
    }

    func referencedStagedObjectIDs() throws -> Set<UUID> {
        try base.referencedStagedObjectIDs()
    }
}

extension ImportCoreTests {
    func testImportManagerCancellationAfterLastMaterialPublicationWinsFinalTerminalGate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let batchID = UUID()
        let selection = DocumentSelection(
            displayName: "final-gate.bin",
            declaredExtension: "bin",
            reportedSize: 4
        )
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data([4, 3, 2, 1])])
        let store = try makeStore(at: root.appendingPathComponent("staging"))
        let baseRepository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let outcomeCommitted = DispatchSemaphore(value: 0)
        let repository = OutcomeSignallingInventoryRepository(
            base: baseRepository,
            onOutcomeCommitted: { outcomeCommitted.signal() }
        )
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: store,
            repository: repository,
            inspector: ReadyInspector()
        )
        let importPolicy = testPolicy(single: 100, batch: 100)
        let task = Task {
            try await manager.importBatch(
                selections: [selection],
                policy: importPolicy,
                batchID: batchID
            )
        }

        XCTAssertEqual(outcomeCommitted.wait(timeout: .now() + 3), .success)
        await manager.cancel(batchID: batchID)
        let result = try await task.value

        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.count, 1)
        XCTAssertEqual(result.materials.first?.transferStatus, .staged)
        XCTAssertNotNil(result.batch.cancellationRequestID)
        XCTAssertEqual(result.batch.terminalOutcome?.status, .cancelled)
        XCTAssertEqual(result.batch.terminalOutcome?.materialIDs, result.materials.map(\.id))
        XCTAssertEqual(try baseRepository.loadSnapshot().materials, result.materials)
        XCTAssertEqual(
            try store.withReadOnlyData(objectID: try XCTUnwrap(result.materials.first?.stagedObjectID)) { $0 },
            Data([4, 3, 2, 1])
        )
    }
}


private final class FailTwiceSnapshotCommitter: InventorySnapshotCommitter, @unchecked Sendable {
    private let lock = NSLock()
    private var commitCount = 0

    func commit(_ data: Data, to destinationURL: URL) throws {
        lock.lock()
        commitCount += 1
        let current = commitCount
        lock.unlock()
        if current == 4 || current == 5 {
            throw TestFailure.injectedCommitFailure
        }
        try data.write(to: destinationURL, options: [.atomic])
    }
}

private final class FailOnceStagedObjectUnlinker: @unchecked Sendable {
    private let failureLock = NSLock()
    private var shouldFail = true

    func call(_ directory: Int32, _ name: UnsafePointer<CChar>, _ flags: Int32) -> POSIXDirectoryLockSyscallResult {
        failureLock.lock()
        let fail = shouldFail
        shouldFail = false
        failureLock.unlock()
        if fail {
            return POSIXDirectoryLockSyscallResult(returnValue: -1, errorCode: EIO)
        }
        return POSIXDirectoryLockSyscallResult.capture { unlinkat(directory, name, flags) }
    }
}

extension ImportCoreTests {
    func testImportManagerExceptionCleanupFailureLeavesRecoverableUnreferencedObject() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stagingRoot = root.appendingPathComponent("staging")
        let inventoryRoot = root.appendingPathComponent("inventory")
        let unlinker = FailOnceStagedObjectUnlinker()
        let store = try LocalStagingStore(
            rootURL: stagingRoot,
            capacityProvider: FixedCapacityProvider(capacity: 10_000),
            digestFactory: TestDigestFactory(shouldFail: false),
            removalSyscalls: StagingObjectRemovalSyscalls(unlinkAtCall: unlinker.call)
        )
        let repository = try JSONInventoryRepository(
            directoryURL: inventoryRoot,
            snapshotCommitter: FailTwiceSnapshotCommitter()
        )
        let selection = DocumentSelection(
            displayName: "exception-cleanup.bin",
            declaredExtension: "bin",
            reportedSize: 4
        )
        let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data([9, 8, 7, 6])])
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: store,
            repository: repository,
            inspector: ReadyInspector()
        )

        let result = try await manager.importBatch(
            selections: [selection],
            policy: testPolicy(single: 100, batch: 100)
        )

        XCTAssertEqual(result.batch.status, .failed)
        XCTAssertEqual(result.materials.first?.transferStatus, .failed)
        XCTAssertNil(result.materials.first?.stagedObjectID)
        let objectFiles = try FileManager.default.contentsOfDirectory(
            at: stagingRoot.appendingPathComponent("objects"),
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(objectFiles.count, 1)
        let orphanURL = try XCTUnwrap(objectFiles.first)
        let orphanID = try XCTUnwrap(UUID(uuidString: orphanURL.lastPathComponent))
        XCTAssertFalse(try repository.referencedStagedObjectIDs().contains(orphanID))

        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -48 * 60 * 60)],
            ofItemAtPath: orphanURL.path
        )
        let recovered = try store.recoverOrphanedObjects(
            referencedIDsProvider: { try repository.referencedStagedObjectIDs() },
            minimumOrphanAge: 0
        )
        XCTAssertEqual(recovered.removedOrphanCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
    }
}


private final class URLScopeSpy: SecurityScopedURLAccessing, @unchecked Sendable {
    let allowsStart: Bool
    private(set) var starts = 0
    private(set) var stops = 0
    init(allowsStart: Bool = true) { self.allowsStart = allowsStart }
    func startAccessing(_ url: URL) -> Bool { starts += 1; return allowsStart }
    func stopAccessing(_ url: URL) { stops += 1 }
}

private final class URLCoordinatorSpy: SynchronousFileReadCoordinating, @unchecked Sendable {
    enum Behavior { case invoke, skip, fail(Int) }
    let behavior: Behavior
    private(set) var calls = 0
    init(_ behavior: Behavior) { self.behavior = behavior }
    func coordinateRead(at url: URL, accessor: (URL) -> Void) throws -> Bool {
        calls += 1
        switch behavior {
        case .invoke:
            accessor(url)
            return true
        case .skip:
            return false
        case .fail(let code):
            throw NSError(domain: "private-test-domain", code: code, userInfo: [NSLocalizedDescriptionKey: "PRIVATE PATH / SECRET"])
        }
    }
}

extension ImportCoreTests {
    private func makeURLAdapter(
        selection: DocumentSelection,
        scope: URLScopeSpy,
        coordinator: URLCoordinatorSpy,
        reader: @escaping (URL) throws -> any CoordinatedByteReader = { _ in ChunkReader(data: Data([1, 2, 3]), chunkSize: 2) }
    ) -> URLDocumentSourceAdapter {
        URLDocumentSourceAdapter(
            selections: [selection.id: URL(fileURLWithPath: "/synthetic/private-source")],
            securityScope: scope,
            coordinator: coordinator,
            makeReader: reader
        )
    }

    func testURLAdapterStartFailureSkipsCoordinatorAndReader() {
        let selection = DocumentSelection(displayName: "synthetic.bin", declaredExtension: "bin", reportedSize: nil)
        let scope = URLScopeSpy(allowsStart: false)
        let coordinator = URLCoordinatorSpy(.invoke)
        var readerCalls = 0
        let adapter = makeURLAdapter(selection: selection, scope: scope, coordinator: coordinator) { _ in
            readerCalls += 1
            return ChunkReader(data: Data([1]), chunkSize: 1)
        }
        XCTAssertThrowsError(try adapter.withCoordinatedRead(selection: selection) { _ in true }) {
            XCTAssertEqual($0 as? DocumentSourceAccessError, .accessDenied)
        }
        XCTAssertEqual(scope.starts, 1)
        XCTAssertEqual(scope.stops, 0)
        XCTAssertEqual(coordinator.calls, 0)
        XCTAssertEqual(readerCalls, 0)
    }

    func testURLAdapterCoordinationFailurePreservesOnlyNumericCodeAndStopsScope() {
        let selection = DocumentSelection(displayName: "synthetic.bin", declaredExtension: nil, reportedSize: nil)
        let scope = URLScopeSpy()
        let coordinator = URLCoordinatorSpy(.fail(731))
        let adapter = makeURLAdapter(selection: selection, scope: scope, coordinator: coordinator)
        XCTAssertThrowsError(try adapter.withCoordinatedRead(selection: selection) { _ in true }) {
            XCTAssertEqual($0 as? DocumentSourceAccessError, .coordinationFailed(731))
            XCTAssertFalse(String(describing: $0).contains("PRIVATE PATH"))
        }
        XCTAssertEqual(scope.stops, 1)
    }

    func testURLAdapterAccessorNotInvokedFailsClosedAndStopsScope() {
        let selection = DocumentSelection(displayName: "synthetic.bin", declaredExtension: nil, reportedSize: nil)
        let scope = URLScopeSpy()
        let coordinator = URLCoordinatorSpy(.skip)
        var readerCalls = 0
        let adapter = makeURLAdapter(selection: selection, scope: scope, coordinator: coordinator) { _ in
            readerCalls += 1
            return ChunkReader(data: Data([1]), chunkSize: 1)
        }
        XCTAssertThrowsError(try adapter.withCoordinatedRead(selection: selection) { _ in true }) {
            XCTAssertEqual($0 as? DocumentSourceAccessError, .coordinationFailed(nil))
        }
        XCTAssertEqual(readerCalls, 0)
        XCTAssertEqual(scope.stops, 1)
    }

    func testURLAdapterReaderBodySuccessAndFailureBothCloseScope() throws {
        let selection = DocumentSelection(displayName: "synthetic.bin", declaredExtension: nil, reportedSize: nil)
        let successScope = URLScopeSpy()
        let success = makeURLAdapter(selection: selection, scope: successScope, coordinator: URLCoordinatorSpy(.invoke))
        let byteCount = try success.withCoordinatedRead(selection: selection) { reader in
            var count = 0
            while let data = try reader.read(maxBytes: 2) { count += data.count }
            return count
        }
        XCTAssertEqual(byteCount, 3)
        XCTAssertEqual(successScope.stops, 1)

        let failureScope = URLScopeSpy()
        let failure = makeURLAdapter(selection: selection, scope: failureScope, coordinator: URLCoordinatorSpy(.invoke))
        XCTAssertThrowsError(try failure.withCoordinatedRead(selection: selection) { _ in
            throw TestFailure.injectedReadFailure
        }) { XCTAssertEqual($0 as? TestFailure, .injectedReadFailure) }
        XCTAssertEqual(failureScope.stops, 1)
    }

    func testURLAdapterRepeatedReadsAcquireAndReleaseIndependentScopes() throws {
        let selection = DocumentSelection(displayName: "synthetic.bin", declaredExtension: nil, reportedSize: nil)
        let scope = URLScopeSpy()
        let coordinator = URLCoordinatorSpy(.invoke)
        let adapter = makeURLAdapter(selection: selection, scope: scope, coordinator: coordinator)
        for _ in 0..<2 {
            _ = try adapter.withCoordinatedRead(selection: selection) { try $0.read(maxBytes: 8)?.count ?? 0 }
        }
        XCTAssertEqual(scope.starts, 2)
        XCTAssertEqual(scope.stops, 2)
        XCTAssertEqual(coordinator.calls, 2)
    }

    func testURLAdapterMissingSelectionDoesNotStartSecurityScope() {
        let selection = DocumentSelection(displayName: "not-mapped.bin", declaredExtension: nil, reportedSize: nil)
        let scope = URLScopeSpy()
        let adapter = URLDocumentSourceAdapter(
            selections: [:], securityScope: scope, coordinator: URLCoordinatorSpy(.invoke),
            makeReader: { _ in ChunkReader(data: Data(), chunkSize: 1) }
        )
        XCTAssertThrowsError(try adapter.withCoordinatedRead(selection: selection) { _ in true }) {
            XCTAssertEqual($0 as? DocumentSourceAccessError, .selectionUnavailable)
        }
        XCTAssertEqual(scope.starts, 0)
        XCTAssertEqual(scope.stops, 0)
    }
}

extension ImportCoreTests {
    func testURLAdapterCancellationThrownFromSynchronousBodyStillReleasesScope() async {
        let selection = DocumentSelection(displayName: "synthetic.bin", declaredExtension: nil, reportedSize: nil)
        let scope = URLScopeSpy()
        let adapter = makeURLAdapter(selection: selection, scope: scope, coordinator: URLCoordinatorSpy(.invoke))
        let task = Task {
            try adapter.withCoordinatedRead(selection: selection) { _ -> Bool in
                withUnsafeCurrentTask { $0?.cancel() }
                throw CancellationError()
            }
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected: synchronous accessor unwinds before the security scope is stopped.
        } catch {
            XCTFail("Unexpected error: \\(error)")
        }
        XCTAssertEqual(scope.starts, 1)
        XCTAssertEqual(scope.stops, 1)
    }
}

extension ImportCoreTests {
    func testImportManagerPersistsOnlyNumericCoordinationCodeForPickerSourceFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let selection = DocumentSelection(displayName: "private-name.bin", declaredExtension: "bin", reportedSize: nil)
        let scope = URLScopeSpy()
        let coordinator = URLCoordinatorSpy(.fail(731))
        let adapter = makeURLAdapter(selection: selection, scope: scope, coordinator: coordinator)
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: try makeStore(at: root.appendingPathComponent("staging")),
            repository: repository,
            inspector: ReadyInspector()
        )
        let result = try await manager.importBatch(
            selections: [selection], policy: testPolicy(single: 100, batch: 100)
        )
        XCTAssertEqual(result.issues.first?.code, "coordination_failed_731")
        let issue = try XCTUnwrap(result.issues.first)
        let diagnostic = try ImportDiagnosticLogRecord(
            eventCode: issue.code, stage: issue.stage, retryable: issue.retryable
        )
        let encoded = String(decoding: try diagnostic.encodedJSON(), as: UTF8.self)
        XCTAssertFalse(encoded.contains("private-source"))
        XCTAssertFalse(encoded.contains("PRIVATE PATH"))
        XCTAssertFalse(encoded.contains("private-test-domain"))
        XCTAssertFalse(encoded.contains("private-name.bin"))
        XCTAssertEqual(scope.stops, 1)
    }
}


/// A deterministic gate used to issue a persistent cancellation from a second
/// ImportManager while the first manager is inside a synchronous source read.
private final class CrossManagerCancellationReader: CoordinatedByteReader, @unchecked Sendable {
    private let entered: DispatchSemaphore
    private let resume: DispatchSemaphore
    private var emitted = false

    init(entered: DispatchSemaphore, resume: DispatchSemaphore) {
        self.entered = entered
        self.resume = resume
    }

    func read(maxBytes: Int) throws -> Data? {
        guard !emitted else { return nil }
        emitted = true
        entered.signal()
        guard resume.wait(timeout: .now() + 5) == .success else {
            throw TestFailure.injectedReadFailure
        }
        return Data([0x51, 0x52, 0x53, 0x54])
    }
}

private final class CrossManagerCancellationAdapter: DocumentSourceAdapter, @unchecked Sendable {
    private let reader: any CoordinatedByteReader

    init(reader: any CoordinatedByteReader) {
        self.reader = reader
    }

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        try body(reader)
    }
}

extension ImportCoreTests {
    func testIndependentImportManagerCanCancelAnotherManagerDuringSourceRead() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let selection = DocumentSelection(
            displayName: "cross-manager-read.bin",
            declaredExtension: "bin",
            reportedSize: 4
        )
        let batchID = UUID()
        let enteredRead = DispatchSemaphore(value: 0)
        let resumeRead = DispatchSemaphore(value: 0)
        defer { resumeRead.signal() }

        let adapter = CrossManagerCancellationAdapter(
            reader: CrossManagerCancellationReader(entered: enteredRead, resume: resumeRead)
        )
        let stagingRoot = root.appendingPathComponent("staging")
        let inventoryRoot = root.appendingPathComponent("inventory")
        let firstRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let secondRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let firstManager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: try makeStore(at: stagingRoot),
            repository: firstRepository,
            inspector: ReadyInspector()
        )
        let secondManager = ImportManager(
            sourceAdapter: FakeDocumentSourceAdapter(sources: [:]),
            stagingStore: try makeStore(at: stagingRoot),
            repository: secondRepository,
            inspector: ReadyInspector()
        )

        let importPolicy = testPolicy(single: 100, batch: 100)
        let task = Task {
            try await firstManager.importBatch(
                selections: [selection],
                policy: importPolicy,
                batchID: batchID
            )
        }

        XCTAssertEqual(enteredRead.wait(timeout: .now() + 3), .success)
        _ = try await secondManager.requestCancellation(batchID: batchID)
        XCTAssertNotNil(try secondRepository.loadSnapshot().batches.first?.cancellationRequestID)
        resumeRead.signal()

        let result = try await task.value
        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.count, 1)
        XCTAssertEqual(result.materials.first?.transferStatus, .cancelled)
        XCTAssertNil(result.materials.first?.stagedObjectID)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            atPath: stagingRoot.appendingPathComponent("tmp").path
        ).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            atPath: stagingRoot.appendingPathComponent("objects").path
        ).isEmpty)
        XCTAssertEqual(try firstRepository.loadSnapshot().batches.first?.terminalOutcome?.status, .cancelled)
    }

    func testIndependentImportManagerCanCancelAnotherDuringStaticInspection() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let selection = DocumentSelection(displayName: "inspection-cancel.bin", declaredExtension: "bin", reportedSize: 4)
        let batchID = UUID()
        let enteredInspection = DispatchSemaphore(value: 0)
        let resumeInspection = DispatchSemaphore(value: 0)
        defer { resumeInspection.signal() }
        let stagingRoot = root.appendingPathComponent("staging")
        let inventoryRoot = root.appendingPathComponent("inventory")
        let firstRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let secondRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let firstManager = ImportManager(
            sourceAdapter: FakeDocumentSourceAdapter(sources: [selection.id: Data([1, 2, 3, 4])]),
            stagingStore: try makeStore(at: stagingRoot),
            repository: firstRepository,
            inspector: CancellationAwareBlockingInspector(entered: enteredInspection, resume: resumeInspection)
        )
        let secondManager = ImportManager(
            sourceAdapter: FakeDocumentSourceAdapter(sources: [:]),
            stagingStore: try makeStore(at: stagingRoot),
            repository: secondRepository,
            inspector: ReadyInspector()
        )
        let policy = testPolicy(single: 100, batch: 100)
        let task = Task {
            try await firstManager.importBatch(selections: [selection], policy: policy, batchID: batchID)
        }
        XCTAssertEqual(enteredInspection.wait(timeout: .now() + 3), .success)
        _ = try await secondManager.requestCancellation(batchID: batchID)
        resumeInspection.signal()
        let result = try await task.value
        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.count, 1)
        XCTAssertEqual(result.materials.first?.transferStatus, .cancelled)
        XCTAssertNil(result.materials.first?.stagedObjectID)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.appendingPathComponent("objects").path).isEmpty)
    }

    func testIndependentImportManagerCanCancelAnotherAfterMaterialPublication() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let selection = DocumentSelection(
            displayName: "cross-manager-terminal.bin",
            declaredExtension: "bin",
            reportedSize: 4
        )
        let batchID = UUID()
        let outcomeCommitted = DispatchSemaphore(value: 0)
        let releaseOutcome = DispatchSemaphore(value: 0)
        defer { releaseOutcome.signal() }

        let stagingRoot = root.appendingPathComponent("staging")
        let inventoryRoot = root.appendingPathComponent("inventory")
        let baseRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let secondRepository = try JSONInventoryRepository(directoryURL: inventoryRoot)
        let firstRepository = OutcomeSignallingInventoryRepository(
            base: baseRepository,
            onOutcomeCommitted: {
                outcomeCommitted.signal()
                _ = releaseOutcome.wait(timeout: .now() + 5)
            }
        )
        let firstManager = ImportManager(
            sourceAdapter: FakeDocumentSourceAdapter(sources: [selection.id: Data([1, 3, 5, 7])]),
            stagingStore: try makeStore(at: stagingRoot),
            repository: firstRepository,
            inspector: ReadyInspector()
        )
        let secondManager = ImportManager(
            sourceAdapter: FakeDocumentSourceAdapter(sources: [:]),
            stagingStore: try makeStore(at: stagingRoot),
            repository: secondRepository,
            inspector: ReadyInspector()
        )

        let importPolicy = testPolicy(single: 100, batch: 100)
        let task = Task {
            try await firstManager.importBatch(
                selections: [selection],
                policy: importPolicy,
                batchID: batchID
            )
        }

        XCTAssertEqual(outcomeCommitted.wait(timeout: .now() + 3), .success)
        _ = try await secondManager.requestCancellation(batchID: batchID)
        XCTAssertNotNil(try secondRepository.loadSnapshot().batches.first?.cancellationRequestID)
        releaseOutcome.signal()

        let result = try await task.value
        XCTAssertEqual(result.batch.status, .cancelled)
        XCTAssertEqual(result.materials.count, 1)
        XCTAssertEqual(result.materials.first?.transferStatus, .staged)
        XCTAssertNotNil(result.batch.cancellationRequestID)
        XCTAssertEqual(result.batch.terminalOutcome?.status, .cancelled)
        XCTAssertEqual(
            result.batch.terminalOutcome?.materialIDs,
            result.materials.map(\.id)
        )
        XCTAssertEqual(try baseRepository.loadSnapshot().materials, result.materials)
        XCTAssertEqual(
            try baseRepository.referencedStagedObjectIDs(),
            Set(result.materials.compactMap(\.stagedObjectID))
        )
    }
}


extension ImportCoreTests {
    func testRepresentative64MiBFixture() throws {
        guard let fixturePath = ProcessInfo.processInfo.environment["WQHD_BENCHMARK_FIXTURE"] else {
            throw XCTSkip("Set WQHD_BENCHMARK_FIXTURE to run the isolated 64MiB diagnostic fixture.")
        }
        let fixtureURL = URL(fileURLWithPath: fixturePath)
        let attributes = try FileManager.default.attributesOfItem(atPath: fixtureURL.path)
        let byteCount = (attributes[.size] as? NSNumber)?.int64Value
        XCTAssertEqual(byteCount, ImportPolicy.p1MaximumSingleItemBytes)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LocalStagingStore(
            rootURL: root,
            capacityProvider: FixedCapacityProvider(capacity: 256 * 1024 * 1024),
            digestFactory: CountingDigestFactory()
        )
        let policy = ImportPolicy(
            version: 1,
            maxSingleItemBytes: ImportPolicy.p1MaximumSingleItemBytes,
            maxBatchItems: 1,
            maxBatchBytes: ImportPolicy.p1MaximumSingleItemBytes,
            minimumFreeSpaceReserveBytes: 0,
            copyChunkBytes: 1024 * 1024,
            maxConcurrentCopies: 1
        )
        var budget = try BatchBudget(policy: policy)
        let receipt = try store.stage(
            from: FileHandleChunkReader(url: fixtureURL),
            expectedSourceBytes: ImportPolicy.p1MaximumSingleItemBytes,
            policy: policy,
            budget: &budget
        )
        let inspector = StagedObjectInspector(stagingStore: store)
        let report = try inspector.inspectReport(
            objectID: receipt.stagedObjectID,
            fileName: fixtureURL.lastPathComponent,
            expectedByteCount: receipt.byteCount,
            expectedSHA256: receipt.sha256
        )
        switch fixtureURL.pathExtension {
        case "zip":
            XCTAssertEqual(report.kind, .zipArchive)
        case "deb":
            XCTAssertEqual(report.kind, .arArchive)
        case "dylib":
            XCTAssertEqual(report.kind, .machO)
        default:
            XCTFail("Unexpected benchmark fixture extension: \(fixtureURL.pathExtension)")
        }
        print("WQHD_64MIB_FIXTURE format=\(fixtureURL.lastPathComponent) bytes=\(receipt.byteCount) result=\(report.kind)")
    }

    func testVerifiedReadRejectsNegativeExpectedByteCountBeforeOpeningObject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        XCTAssertThrowsError(try store.withVerifiedReadOnlyData(
            objectID: UUID(), expectedByteCount: -1,
            expectedSHA256: String(repeating: "0", count: 64)
        ) { $0 }) {
            XCTAssertEqual($0 as? StagedObjectIntegrityError, .invalidExpectedByteCount)
        }
    }

    func testReadOnlyDataRejectsObjectAbove64MiBFromFstatBeforeReading() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let objectID = UUID()
        let objectURL = root.appendingPathComponent("objects", isDirectory: true)
            .appendingPathComponent(objectID.uuidString.lowercased())
        let descriptor = objectURL.path.withCString {
            open($0, O_CREAT | O_WRONLY | O_CLOEXEC, mode_t(0o600))
        }
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        let excessive = ImportPolicy.p1MaximumSingleItemBytes + 1
        let truncateResult = ftruncate(descriptor, off_t(excessive))
        _ = close(descriptor)
        XCTAssertEqual(truncateResult, 0)
        XCTAssertThrowsError(try store.withReadOnlyData(objectID: objectID) { $0 }) {
            XCTAssertEqual($0 as? StagedObjectIntegrityError, .byteCountLimitExceeded(
                limit: ImportPolicy.p1MaximumSingleItemBytes, actual: excessive
            ))
        }
    }

    func testVerifiedReadRejectsExpectedByteCountAbove64MiBBeforeOpeningObject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let excessive = ImportPolicy.p1MaximumSingleItemBytes + 1
        XCTAssertThrowsError(try store.withVerifiedReadOnlyData(
            objectID: UUID(), expectedByteCount: excessive,
            expectedSHA256: String(repeating: "0", count: 64)
        ) { $0 }) {
            XCTAssertEqual($0 as? StagedObjectIntegrityError, .byteCountLimitExceeded(
                limit: ImportPolicy.p1MaximumSingleItemBytes, actual: excessive
            ))
        }
    }

    func testVerifiedReadRejectsFstatLengthMismatchBeforeDigesting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let source = Data(repeating: 0x5a, count: 96 * 1024)
        var budget = try BatchBudget(policy: testPolicy(single: 128 * 1024, batch: 128 * 1024, reserve: 0))
        let receipt = try store.stage(
            from: ChunkReader(data: source, chunkSize: 4096),
            expectedSourceBytes: Int64(source.count),
            policy: testPolicy(single: 128 * 1024, batch: 128 * 1024, reserve: 0),
            budget: &budget
        )
        XCTAssertThrowsError(try store.withVerifiedReadOnlyData(
            objectID: receipt.stagedObjectID,
            expectedByteCount: Int64(source.count - 1),
            expectedSHA256: receipt.sha256
        ) { _ in XCTFail("Body must not run when fstat length differs") }) {
            XCTAssertEqual($0 as? StagedObjectIntegrityError, .byteCountMismatch(
                expected: Int64(source.count - 1), actual: Int64(source.count)
            ))
        }
    }

    func testVerifiedReadChecksCancellationBetween64KiBChunks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let source = Data(repeating: 0x37, count: 256 * 1024)
        var budget = try BatchBudget(policy: testPolicy(single: 300 * 1024, batch: 300 * 1024, reserve: 0))
        let receipt = try store.stage(
            from: ChunkReader(data: source, chunkSize: 4096),
            expectedSourceBytes: Int64(source.count),
            policy: testPolicy(single: 300 * 1024, batch: 300 * 1024, reserve: 0),
            budget: &budget
        )
        var checkpoints = 0
        XCTAssertThrowsError(try store.withVerifiedReadOnlyData(
            objectID: receipt.stagedObjectID,
            expectedByteCount: receipt.byteCount,
            expectedSHA256: receipt.sha256,
            cancellationCheck: {
                checkpoints += 1
                return checkpoints >= 3
            }
        ) { _ in XCTFail("Body must not run after read cancellation") }) {
            XCTAssertEqual($0 as? StagingStoreError, .cancelled)
        }
        XCTAssertGreaterThanOrEqual(checkpoints, 3)
    }

    func testVerifiedReadUpdatesDigestIncrementallyAndAcceptsMatchingDigest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let source = Data((0..<180_000).map { UInt8($0 % 239) })
        var budget = try BatchBudget(policy: testPolicy(single: 200_000, batch: 200_000, reserve: 0))
        let receipt = try store.stage(
            from: ChunkReader(data: source, chunkSize: 4096),
            expectedSourceBytes: Int64(source.count),
            policy: testPolicy(single: 200_000, batch: 200_000, reserve: 0),
            budget: &budget
        )
        let verified = try store.withVerifiedReadOnlyData(
            objectID: receipt.stagedObjectID,
            expectedByteCount: receipt.byteCount,
            expectedSHA256: receipt.sha256
        ) { $0 }
        XCTAssertEqual(verified, source)
    }

    func testVerifiedReadPropagatesIncrementalDigestUpdateFailure() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stagingStore = try makeStore(at: root)
        let source = Data(repeating: 0x4d, count: 96 * 1024)
        var budget = try BatchBudget(policy: testPolicy(single: 128 * 1024, batch: 128 * 1024, reserve: 0))
        let receipt = try stagingStore.stage(
            from: ChunkReader(data: source, chunkSize: 4096),
            expectedSourceBytes: Int64(source.count),
            policy: testPolicy(single: 128 * 1024, batch: 128 * 1024, reserve: 0),
            budget: &budget
        )
        let failingStore = try makeStore(at: root, digestFailure: true)
        XCTAssertThrowsError(try failingStore.withVerifiedReadOnlyData(
            objectID: receipt.stagedObjectID,
            expectedByteCount: receipt.byteCount,
            expectedSHA256: receipt.sha256
        ) { _ in XCTFail("Body must not run when digest update fails") }) {
            XCTAssertEqual($0 as? TestFailure, .injectedDigestFailure)
        }
    }

    func testVerifiedReadRejectsDigestMismatchAfterIncrementalRead() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let source = Data(repeating: 0x6c, count: 128 * 1024)
        var budget = try BatchBudget(policy: testPolicy(single: 160 * 1024, batch: 160 * 1024, reserve: 0))
        let receipt = try store.stage(
            from: ChunkReader(data: source, chunkSize: 4096),
            expectedSourceBytes: Int64(source.count),
            policy: testPolicy(single: 160 * 1024, batch: 160 * 1024, reserve: 0),
            budget: &budget
        )
        XCTAssertThrowsError(try store.withVerifiedReadOnlyData(
            objectID: receipt.stagedObjectID,
            expectedByteCount: receipt.byteCount,
            expectedSHA256: String(repeating: "0", count: 64)
        ) { _ in XCTFail("Body must not run when digest mismatches") }) {
            XCTAssertEqual($0 as? StagedObjectIntegrityError, .digestMismatch)
        }
    }

    func testReadOnlyDataRejectsSymlinkObjectEntry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let outsideURL = root.appendingPathComponent("outside.bin")
        XCTAssertTrue(FileManager.default.createFile(atPath: outsideURL.path, contents: Data([1, 2, 3])))
        let objectID = UUID()
        let objectURL = root.appendingPathComponent("objects", isDirectory: true)
            .appendingPathComponent(objectID.uuidString.lowercased())
        XCTAssertEqual(symlink(outsideURL.path, objectURL.path), 0)

        XCTAssertThrowsError(try store.withReadOnlyData(objectID: objectID) { $0 }) {
            XCTAssertEqual($0 as? StagingStoreError, .coordinationFailed(ELOOP))
        }
    }

    func testVerifiedReadOnlyDataRejectsSymlinkObjectEntry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let outsideURL = root.appendingPathComponent("outside.bin")
        XCTAssertTrue(FileManager.default.createFile(atPath: outsideURL.path, contents: Data([4, 5, 6])))
        let objectID = UUID()
        let objectURL = root.appendingPathComponent("objects", isDirectory: true)
            .appendingPathComponent(objectID.uuidString.lowercased())
        XCTAssertEqual(symlink(outsideURL.path, objectURL.path), 0)

        XCTAssertThrowsError(try store.withVerifiedReadOnlyData(
            objectID: objectID,
            expectedByteCount: 3,
            expectedSHA256: String(repeating: "0", count: 64)
        ) { $0 }) {
            XCTAssertEqual($0 as? StagingStoreError, .coordinationFailed(ELOOP))
        }
    }
}


extension ImportCoreTests {
    func testReadOnlyDataRejectsFIFOObjectEntryWithoutBlocking() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let objectID = UUID()
        let objectURL = root.appendingPathComponent("objects", isDirectory: true)
            .appendingPathComponent(objectID.uuidString.lowercased())
        XCTAssertEqual(mkfifo(objectURL.path, mode_t(0o600)), 0)

        XCTAssertThrowsError(try store.withReadOnlyData(objectID: objectID) { $0 }) {
            XCTAssertEqual($0 as? StagingStoreError, .coordinationFailed(EINVAL))
        }
    }
}

extension ImportCoreTests {
    func testStagingStoreRejectsSymlinkSubstitutionForTemporaryDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let temporaryURL = root.appendingPathComponent("tmp", isDirectory: true)
        let originalURL = root.appendingPathComponent("tmp-original", isDirectory: true)

        try FileManager.default.moveItem(at: temporaryURL, to: originalURL)
        XCTAssertEqual(symlink(originalURL.path, temporaryURL.path), 0)

        XCTAssertThrowsError(try store.withReadOnlyData(objectID: UUID()) { $0 }) {
            XCTAssertEqual($0 as? StagingStoreError, .coordinationFailed(ESTALE))
        }
    }

    func testStagingStoreRejectsSymlinkSubstitutionForObjectsDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(at: root)
        let objectsURL = root.appendingPathComponent("objects", isDirectory: true)
        let originalURL = root.appendingPathComponent("objects-original", isDirectory: true)

        try FileManager.default.moveItem(at: objectsURL, to: originalURL)
        XCTAssertEqual(symlink(originalURL.path, objectsURL.path), 0)

        XCTAssertThrowsError(try store.withReadOnlyData(objectID: UUID()) { $0 }) {
            XCTAssertEqual($0 as? StagingStoreError, .coordinationFailed(ESTALE))
        }
    }
}

extension ImportCoreTests {
    func testImportFailureClassificationCoversSourceBudgetAndStagingErrors() {
        let cases: [(Error, String, String, Bool)] = [
            (DocumentSourceAccessError.accessDenied, "access_denied", "ACCESS", false),
            (DocumentSourceAccessError.selectionUnavailable, "source_unavailable", "ACCESS", false),
            (DocumentSourceAccessError.coordinationFailed(731), "coordination_failed_731", "ACCESS", true),
            (ImportBudgetError.invalidByteCount, "invalid_byte_count", "BUDGET", false),
            (ImportBudgetError.batchItemLimitExceeded, "batch_item_limit_exceeded", "BUDGET", false),
            (ImportBudgetError.batchByteLimitExceeded, "batch_size_limit_exceeded", "BUDGET", false),
            (ImportBudgetError.singleItemLimitExceeded, "input_too_large", "BUDGET", false),
            (ImportBudgetError.itemAlreadyInProgress, "budget_state_invalid", "BUDGET", false),
            (ImportBudgetError.noItemInProgress, "budget_state_invalid", "BUDGET", false),
            (ImportBudgetError.capacityUnavailable, "storage_unavailable", "BUDGET", true),
            (ImportBudgetError.insufficientFreeSpace, "insufficient_free_space", "BUDGET", true),
            (ImportBudgetError.arithmeticOverflow, "budget_overflow", "BUDGET", false),
            (StagingStoreError.emptyInput, "empty_input", "STAGING", false),
            (StagingStoreError.sourceLengthMismatch(expected: 4, actual: 3), "source_length_mismatch", "STAGING", false),
            (StagingStoreError.readerMadeNoProgress, "reader_no_progress", "STAGING", false),
            (StagingStoreError.cancelled, "cancelled", "STAGING", false),
            (StagingStoreError.chunkExceedsRequestedMaximum, "reader_contract_violation", "STAGING", false),
            (StagingStoreError.digestOutputInvalid, "digest_output_invalid", "STAGING", true),
            (StagingStoreError.objectAlreadyExists, "staging_object_collision", "STAGING", true),
            (StagingStoreError.coordinationFailed(ESTALE), "staging_coordination_failed", "STAGING", false),
            (StagingStoreError.invalidOrphanGracePeriod, "invalid_recovery_configuration", "STAGING", false),
            (TestFailure.injectedReadFailure, "import_failed", "IMPORT", false)
        ]

        for (error, expectedCode, expectedStage, expectedRetryable) in cases {
            let result = ImportManager.failureClassification(for: error)
            XCTAssertEqual(result.code, expectedCode)
            XCTAssertEqual(result.stage, expectedStage)
            XCTAssertEqual(result.retryable, expectedRetryable)
            XCTAssertFalse(result.message.isEmpty)
        }
    }

    func testImportManagerPersistsNonRetryableBudgetAccessAndStagingFailures() async throws {
        // A declared size beyond policy is rejected before the source is opened.
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let selection = DocumentSelection(displayName: "oversized.bin", declaredExtension: "bin", reportedSize: 65)
            let adapter = GeneratedDocumentSourceAdapter(sizes: [selection.id: 65])
            let store = try makeStore(at: root.appendingPathComponent("staging"))
            let inventoryURL = root.appendingPathComponent("inventory")
            let repository = try JSONInventoryRepository(directoryURL: inventoryURL)
            let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: ReadyInspector())
            let result = try await manager.importBatch(
                selections: [selection], policy: testPolicy(single: 64, batch: 100)
            )
            let issue = try XCTUnwrap(result.issues.first)
            XCTAssertEqual(result.batch.status, .failed)
            XCTAssertEqual(result.materials.first?.transferStatus, .failed)
            XCTAssertEqual(issue.code, "input_too_large")
            XCTAssertEqual(issue.stage, "BUDGET")
            XCTAssertFalse(issue.retryable)
            let reopened = try JSONInventoryRepository(directoryURL: inventoryURL)
            XCTAssertEqual(try reopened.loadSnapshot().issues.first, issue)
        }

        // A permission denial requires a new authorization/selection, not a blind retry.
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let selection = DocumentSelection(displayName: "locked.bin", declaredExtension: "bin", reportedSize: 4)
            let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data([1, 2, 3, 4])], accessAllowed: false)
            let store = try makeStore(at: root.appendingPathComponent("staging"))
            let inventoryURL = root.appendingPathComponent("inventory")
            let repository = try JSONInventoryRepository(directoryURL: inventoryURL)
            let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: ReadyInspector())
            let result = try await manager.importBatch(
                selections: [selection], policy: testPolicy(single: 64, batch: 100)
            )
            let issue = try XCTUnwrap(result.issues.first)
            XCTAssertEqual(result.batch.status, .failed)
            XCTAssertEqual(issue.code, "access_denied")
            XCTAssertEqual(issue.stage, "ACCESS")
            XCTAssertFalse(issue.retryable)
            let reopened = try JSONInventoryRepository(directoryURL: inventoryURL)
            XCTAssertEqual(try reopened.loadSnapshot().issues.first, issue)
        }

        // An empty source is a material problem; retrying the same selected object cannot fix it.
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let selection = DocumentSelection(displayName: "empty.bin", declaredExtension: "bin", reportedSize: 0)
            let adapter = FakeDocumentSourceAdapter(sources: [selection.id: Data()])
            let store = try makeStore(at: root.appendingPathComponent("staging"))
            let inventoryURL = root.appendingPathComponent("inventory")
            let repository = try JSONInventoryRepository(directoryURL: inventoryURL)
            let manager = ImportManager(sourceAdapter: adapter, stagingStore: store, repository: repository, inspector: ReadyInspector())
            let result = try await manager.importBatch(
                selections: [selection], policy: testPolicy(single: 64, batch: 100)
            )
            let issue = try XCTUnwrap(result.issues.first)
            XCTAssertEqual(result.batch.status, .failed)
            XCTAssertEqual(issue.code, "empty_input")
            XCTAssertEqual(issue.stage, "STAGING")
            XCTAssertFalse(issue.retryable)
            let reopened = try JSONInventoryRepository(directoryURL: inventoryURL)
            XCTAssertEqual(try reopened.loadSnapshot().issues.first, issue)
        }
    }
}

extension ImportCoreTests {
    func testImportManagerPersistsStableSelectionIDsAndTerminalStatuses() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = DocumentSelection(displayName: "first.deb", declaredExtension: "deb", reportedSize: 4)
        let second = DocumentSelection(displayName: "second.dylib", declaredExtension: "dylib", reportedSize: 3)
        let adapter = FakeDocumentSourceAdapter(sources: [first.id: Data([1, 2, 3, 4]), second.id: Data([5, 6, 7])])
        let repository = try JSONInventoryRepository(directoryURL: root.appendingPathComponent("inventory"))
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: try makeStore(at: root.appendingPathComponent("staging")),
            repository: repository,
            inspector: ReadyInspector()
        )
        let result = try await manager.importBatch(
            selections: [first, second], policy: testPolicy(single: 64, batch: 100)
        )
        XCTAssertEqual(result.batch.status, .completed)
        XCTAssertEqual(result.materials.count, 2)
        XCTAssertEqual(result.materials.map(\.selectionIndex), [0, 1])
        XCTAssertEqual(result.materials.map(\.transferStatus), [.staged, .staged])
        XCTAssertEqual(result.batch.materialIDs, result.materials.map(\.id))
        XCTAssertEqual(try repository.loadSnapshot().materials, result.materials)
    }

    func testBatchCreationAtomicallyPersistsCompleteQueuedSelectionManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(directoryURL: root)
        let batchID = UUID()
        let selections = [
            DocumentSelection(displayName: "first.deb", declaredExtension: "deb", reportedSize: 123),
            DocumentSelection(displayName: "second.dylib", declaredExtension: "dylib", reportedSize: nil)
        ]
        let materials = selections.enumerated().map { index, selection in
            ImportedMaterialRecord(
                batchID: batchID, selectionIndex: index, createdAtMilliseconds: 10,
                safeDisplayName: SafeDisplayName.normalize(selection.displayName),
                declaredExtension: selection.declaredExtension, reportedByteCount: selection.reportedSize,
                byteCount: 0, sha256: nil, stagedObjectID: nil,
                transferStatus: .queued, inspectionStatus: .notStarted
            )
        }
        let lease = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(id: batchID, createdAtMilliseconds: 10, requestedItemCount: 2, status: .importing),
            initialMaterials: materials
        )
        defer { lease.release() }
        let snapshot = try repository.loadSnapshot()
        XCTAssertEqual(snapshot.materials.map(\.id), materials.map(\.id))
        XCTAssertEqual(snapshot.materials.map(\.selectionIndex), [0, 1])
        XCTAssertEqual(snapshot.batches.first?.materialIDs, materials.map(\.id))
        XCTAssertEqual(snapshot.materials.map(\.transferStatus), [.queued, .queued])
        XCTAssertEqual(snapshot.materials[0].reportedByteCount, 123)
        XCTAssertNil(snapshot.materials[1].reportedByteCount)
    }

    func testQueuedMaterialTransitionsToReadingThenStagedWithoutDuplicateRow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(directoryURL: root)
        let batchID = UUID()
        let material = ImportedMaterialRecord(
            batchID: batchID, selectionIndex: 0, createdAtMilliseconds: 20,
            safeDisplayName: "sample.dylib", declaredExtension: "dylib", reportedByteCount: 4,
            byteCount: 0, sha256: nil, stagedObjectID: nil,
            transferStatus: .queued, inspectionStatus: .notStarted
        )
        let lease = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(id: batchID, createdAtMilliseconds: 20, requestedItemCount: 1, status: .importing),
            initialMaterials: [material]
        )
        defer { lease.release() }
        try repository.markMaterialReading(materialID: material.id, generation: lease.generation)
        XCTAssertEqual(try repository.loadSnapshot().materials.first?.transferStatus, .reading)
        let staged = ImportedMaterialRecord(
            id: material.id, batchID: batchID, selectionIndex: 0, createdAtMilliseconds: 20,
            safeDisplayName: material.safeDisplayName, declaredExtension: "dylib", reportedByteCount: 4,
            byteCount: 4, sha256: String(repeating: "a", count: 64), stagedObjectID: UUID(),
            transferStatus: .staged, inspectionStatus: .ready
        )
        try repository.commitOutcome(staged, issue: nil, generation: lease.generation)
        let snapshot = try repository.loadSnapshot()
        XCTAssertEqual(snapshot.materials.count, 1)
        XCTAssertEqual(snapshot.materials.first, staged)
        XCTAssertEqual(snapshot.batches.first?.materialIDs, [material.id])
    }

    func testCancellationReplacesQueuedSelectionsAndPersistsCompleteManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try JSONInventoryRepository(directoryURL: root)
        let batchID = UUID()
        let queued = (0..<2).map { index in
            ImportedMaterialRecord(
                batchID: batchID, selectionIndex: index, createdAtMilliseconds: 30,
                safeDisplayName: "item-\(index).deb", declaredExtension: "deb", reportedByteCount: nil,
                byteCount: 0, sha256: nil, stagedObjectID: nil,
                transferStatus: .queued, inspectionStatus: .notStarted
            )
        }
        let lease = try repository.beginBatchAndAcquireActivity(
            ImportBatchRecord(id: batchID, createdAtMilliseconds: 30, requestedItemCount: 2, status: .importing),
            initialMaterials: queued
        )
        defer { lease.release() }
        _ = try repository.requestCancellation(batchID: batchID, generation: lease.generation, requestID: UUID())
        for item in queued {
            let cancelled = ImportedMaterialRecord(
                id: item.id, batchID: batchID, selectionIndex: item.selectionIndex,
                createdAtMilliseconds: item.createdAtMilliseconds, safeDisplayName: item.safeDisplayName,
                declaredExtension: item.declaredExtension, reportedByteCount: item.reportedByteCount,
                byteCount: 0, sha256: nil, stagedObjectID: nil,
                transferStatus: .cancelled, inspectionStatus: .notStarted
            )
            try repository.commitCancelledOutcome(cancelled, generation: lease.generation)
        }
        try repository.commitTerminalBatch(batchID: batchID, generation: lease.generation, status: .cancelled)
        let snapshot = try repository.loadSnapshot()
        XCTAssertEqual(snapshot.materials.map(\.transferStatus), [.cancelled, .cancelled])
        XCTAssertEqual(snapshot.batches.first?.materialIDs, queued.map(\.id))
        XCTAssertEqual(snapshot.batches.first?.terminalOutcome?.materialIDs.count, 2)
    }

    func testEpochTwoImportingBatchMigratesToEpochFourAsInterrupted() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let batch = ImportBatchRecord(
            id: UUID(), generation: UUID(), createdAtMilliseconds: 40,
            requestedItemCount: 1, status: .importing
        )
        let legacy = InventorySnapshot(
            schemaVersion: InventorySnapshot.currentSchemaVersion,
            writerProtocolEpoch: 2, batches: [batch], materials: [], issues: []
        )
        let data = try JSONEncoder().encode(legacy)
        try data.write(to: root.appendingPathComponent("inventory-v1.json"), options: [])
        let repository = try JSONInventoryRepository(directoryURL: root)
        let migrated = try repository.loadSnapshot()
        XCTAssertEqual(migrated.writerProtocolEpoch, InventorySnapshot.currentWriterProtocolEpoch)
        XCTAssertEqual(migrated.batches.first?.status, .interrupted)
        XCTAssertTrue(migrated.issues.contains(where: { $0.code == "writer_protocol_migration_interrupted" }))
    }
}

extension ImportCoreTests {
    func testEpochTwoMigrationHonorsPersistedCancellationRequest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let requestID = UUID()
        let batch = ImportBatchRecord(
            id: UUID(), generation: UUID(), createdAtMilliseconds: 41,
            requestedItemCount: 2, status: .importing, cancellationRequestID: requestID
        )
        let legacy = InventorySnapshot(
            schemaVersion: InventorySnapshot.currentSchemaVersion,
            writerProtocolEpoch: 2, batches: [batch], materials: [], issues: []
        )
        try JSONEncoder().encode(legacy).write(to: root.appendingPathComponent("inventory-v1.json"), options: [])
        let repository = try JSONInventoryRepository(directoryURL: root)
        let migrated = try repository.loadSnapshot()
        XCTAssertEqual(migrated.batches.first?.status, .cancelled)
        XCTAssertEqual(migrated.batches.first?.cancellationRequestID, requestID)
        XCTAssertEqual(migrated.batches.first?.terminalOutcome?.status, .cancelled)
        XCTAssertTrue(migrated.issues.contains(where: { $0.code == "writer_protocol_migration_cancelled" && !$0.retryable }))
    }
}
