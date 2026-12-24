import Foundation
import XCTest
@testable import WQHDImportCore

final class BatchLockCleanupPlanTests: XCTestCase {
    func testOnlyExplicitTerminalBatchLocksBecomeStaticCandidates() throws {
        let completed = try makeBatch(status: .completed)
        let completedWithIssues = try makeBatch(status: .completedWithIssues)
        let cancelled = try makeBatch(status: .cancelled)
        let failed = try makeBatch(status: .failed)
        let queued = try makeBatch(status: .queued)
        let importing = try makeBatch(status: .importing)
        let interrupted = try makeBatch(status: .interrupted)
        let batches = [completed, completedWithIssues, cancelled, failed, queued, importing, interrupted]
        let names = batches.map(lockName) + [
            lockName(for: UUID()),
            ".wqhd-batch-not-a-uuid.lock",
            ".wqhd-batch-\(UUID().uuidString.uppercased()).lock",
            "ordinary-file.txt"
        ]

        let plan = BatchLockCleanupPlanBuilder.build(
            snapshot: InventorySnapshot(batches: batches),
            directoryEntryNames: names
        )

        XCTAssertEqual(plan.status, .ready)
        XCTAssertNil(plan.blockReason)
        XCTAssertEqual(plan.manifestBatchCount, 7)
        XCTAssertEqual(plan.discoveredLockFileCount, 10)
        XCTAssertEqual(plan.candidateCount, 4)
        XCTAssertEqual(plan.lockActivity, .unprobed)

        let candidates = plan.entries.filter { $0.disposition == .staticCandidateOnly }
        XCTAssertEqual(Set(candidates.compactMap(\.batchID)), Set([
            completed.id, completedWithIssues.id, cancelled.id, failed.id
        ]))

        let retainedReasons = Set(plan.entries
            .filter { $0.disposition == .retained }
            .map(\.reason))
        XCTAssertTrue(retainedReasons.contains(.queuedBatch))
        XCTAssertTrue(retainedReasons.contains(.importingBatch))
        XCTAssertTrue(retainedReasons.contains(.interruptedBatch))
        XCTAssertTrue(retainedReasons.contains(.orphanLockFile))
        XCTAssertTrue(retainedReasons.contains(.malformedLockFilename))
    }

    func testMissingManifestFailsClosedWithNoCandidates() {
        let plan = BatchLockCleanupPlanBuilder.build(
            snapshot: nil,
            unavailableReason: .missing,
            directoryEntryNames: [lockName(for: UUID())]
        )
        XCTAssertEqual(plan.status, .blockedFailClosed)
        XCTAssertEqual(plan.blockReason, .missingManifest)
        XCTAssertEqual(plan.candidateCount, 0)
        XCTAssertEqual(plan.entries.first?.disposition, .retained)
        XCTAssertEqual(plan.entries.first?.reason, .manifestUnavailable)
        XCTAssertEqual(plan.lockActivity, .unprobed)
    }

    func testUnsupportedSchemaAndWriterEpochFailClosed() {
        let schemaPlan = BatchLockCleanupPlanBuilder.build(
            snapshot: InventorySnapshot(schemaVersion: 999),
            directoryEntryNames: [lockName(for: UUID())]
        )
        XCTAssertEqual(schemaPlan.status, .blockedFailClosed)
        XCTAssertEqual(schemaPlan.blockReason, .unsupportedSchema)
        XCTAssertEqual(schemaPlan.candidateCount, 0)

        let epochPlan = BatchLockCleanupPlanBuilder.build(
            snapshot: InventorySnapshot(writerProtocolEpoch: 999),
            directoryEntryNames: [lockName(for: UUID())]
        )
        XCTAssertEqual(epochPlan.status, .blockedFailClosed)
        XCTAssertEqual(epochPlan.blockReason, .unsupportedWriterProtocolEpoch)
        XCTAssertEqual(epochPlan.candidateCount, 0)
    }

    func testInvalidManifestAndDuplicateDirectoryEntriesFailClosed() throws {
        let batch = try makeBatch(status: .completed)
        let invalidPlan = BatchLockCleanupPlanBuilder.build(
            snapshot: InventorySnapshot(batches: [batch, batch]),
            directoryEntryNames: [lockName(for: batch.id)]
        )
        XCTAssertEqual(invalidPlan.status, .blockedFailClosed)
        XCTAssertEqual(invalidPlan.blockReason, .invalidManifest)
        XCTAssertEqual(invalidPlan.candidateCount, 0)

        let duplicateEntryPlan = BatchLockCleanupPlanBuilder.build(
            snapshot: InventorySnapshot(batches: [batch]),
            directoryEntryNames: [lockName(for: batch.id), lockName(for: batch.id)]
        )
        XCTAssertEqual(duplicateEntryPlan.status, .blockedFailClosed)
        XCTAssertEqual(duplicateEntryPlan.blockReason, .duplicateDirectoryEntry)
        XCTAssertEqual(duplicateEntryPlan.candidateCount, 0)
    }

    func testUnreadableAndInvalidManifestReasonsArePreserved() {
        for (reason, expected) in [
            (BatchLockCleanupManifestUnavailableReason.unreadable, BatchLockCleanupPlanBlockReason.unreadableManifest),
            (.invalid, .invalidManifest)
        ] {
            let plan = BatchLockCleanupPlanBuilder.build(
                snapshot: nil, unavailableReason: reason,
                directoryEntryNames: [".wqhd-batch-invalid.lock"]
            )
            XCTAssertEqual(plan.blockReason, expected)
            XCTAssertEqual(plan.candidateCount, 0)
        }
    }

    private func makeBatch(status: ImportBatchStatus) throws -> ImportBatchRecord {
        let id = UUID()
        let generation = UUID()
        let requestID: UUID?
        if case .cancelled = status { requestID = UUID() } else { requestID = nil }
        let outcome: TerminalBatchOutcome?
        switch status {
        case .completed, .completedWithIssues, .cancelled, .failed:
            outcome = try TerminalBatchOutcome(
                status: status, batchID: id, generation: generation,
                requestedItemCount: 0, cancellationRequestID: requestID,
                materials: [], issues: []
            )
        case .queued, .importing, .interrupted:
            outcome = nil
        }
        return ImportBatchRecord(
            id: id, generation: generation, createdAtMilliseconds: 1,
            requestedItemCount: 0, status: status,
            cancellationRequestID: requestID, terminalOutcome: outcome
        )
    }

    private func lockName(for batch: ImportBatchRecord) -> String { lockName(for: batch.id) }
    private func lockName(for id: UUID) -> String {
        ".wqhd-batch-\(id.uuidString.lowercased()).lock"
    }
}
