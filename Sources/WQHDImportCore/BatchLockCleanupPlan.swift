import Foundation

public enum BatchLockCleanupPlanStatus: String, Sendable, Codable, Equatable {
    case ready
    case blockedFailClosed
}

public enum BatchLockCleanupManifestUnavailableReason: String, Sendable, Codable, Equatable {
    case missing
    case unreadable
    case invalid
}

public enum BatchLockCleanupPlanBlockReason: String, Sendable, Codable, Equatable {
    case missingManifest
    case unreadableManifest
    case invalidManifest
    case unsupportedSchema
    case unsupportedWriterProtocolEpoch
    case duplicateDirectoryEntry
}

public enum BatchLockCleanupEntryDisposition: String, Sendable, Codable, Equatable {
    case staticCandidateOnly
    case retained
}

public enum BatchLockCleanupEntryReason: String, Sendable, Codable, Equatable, Hashable {
    case terminalBatchStaticCandidate
    case queuedBatch
    case importingBatch
    case interruptedBatch
    case orphanLockFile
    case malformedLockFilename
    case manifestUnavailable
}

public enum BatchLockActivityProbeState: String, Sendable, Codable, Equatable {
    case unprobed
}

public struct BatchLockCleanupPlanEntry: Sendable, Equatable, Codable {
    public let fileName: String
    public let batchID: UUID?
    public let manifestStatus: String?
    public let disposition: BatchLockCleanupEntryDisposition
    public let reason: BatchLockCleanupEntryReason
}

public struct BatchLockCleanupPlan: Sendable, Equatable, Codable {
    public let status: BatchLockCleanupPlanStatus
    public let blockReason: BatchLockCleanupPlanBlockReason?
    public let schemaVersion: Int?
    public let writerProtocolEpoch: Int?
    public let manifestBatchCount: Int?
    public let discoveredLockFileCount: Int
    public let candidateCount: Int
    public let lockActivity: BatchLockActivityProbeState
    public let entries: [BatchLockCleanupPlanEntry]
}

/// Pure planner only: it never opens, creates, locks, changes, or removes filesystem entries.
public enum BatchLockCleanupPlanBuilder {
    private static let filenamePrefix = ".wqhd-batch-"
    private static let filenameSuffix = ".lock"

    public static func build(
        snapshot: InventorySnapshot?,
        unavailableReason: BatchLockCleanupManifestUnavailableReason = .missing,
        directoryEntryNames: [String]
    ) -> BatchLockCleanupPlan {
        let lockLikeNames = directoryEntryNames
            .filter { $0.hasPrefix(filenamePrefix) }
            .sorted()

        var blockReason: BatchLockCleanupPlanBlockReason?
        if snapshot == nil {
            switch unavailableReason {
            case .missing: blockReason = .missingManifest
            case .unreadable: blockReason = .unreadableManifest
            case .invalid: blockReason = .invalidManifest
            }
        } else if let snapshot, snapshot.schemaVersion != InventorySnapshot.currentSchemaVersion {
            blockReason = .unsupportedSchema
        } else if let snapshot, snapshot.writerProtocolEpoch != InventorySnapshot.currentWriterProtocolEpoch {
            blockReason = .unsupportedWriterProtocolEpoch
        } else if Set(lockLikeNames).count != lockLikeNames.count {
            blockReason = .duplicateDirectoryEntry
        } else if let snapshot {
            do {
                try JSONInventoryRepository.validateSnapshotForCleanupAudit(snapshot)
            } catch {
                blockReason = .invalidManifest
            }
        }

        var batchesByID: [UUID: ImportBatchRecord] = [:]
        if blockReason == nil, let snapshot {
            for batch in snapshot.batches {
                guard batchesByID.updateValue(batch, forKey: batch.id) == nil else {
                    blockReason = .invalidManifest
                    batchesByID.removeAll()
                    break
                }
            }
        }

        let entries = lockLikeNames.map { fileName -> BatchLockCleanupPlanEntry in
            guard fileName.hasSuffix(filenameSuffix) else {
                return BatchLockCleanupPlanEntry(
                    fileName: fileName, batchID: nil, manifestStatus: nil,
                    disposition: .retained, reason: .malformedLockFilename
                )
            }

            let rawID = String(
                fileName.dropFirst(filenamePrefix.count).dropLast(filenameSuffix.count)
            )
            guard let batchID = UUID(uuidString: rawID),
                  batchID.uuidString.lowercased() == rawID else {
                return BatchLockCleanupPlanEntry(
                    fileName: fileName, batchID: nil, manifestStatus: nil,
                    disposition: .retained, reason: .malformedLockFilename
                )
            }

            guard blockReason == nil, let batch = batchesByID[batchID] else {
                return BatchLockCleanupPlanEntry(
                    fileName: fileName,
                    batchID: batchID,
                    manifestStatus: batchesByID[batchID].map { String(describing: $0.status) },
                    disposition: .retained,
                    reason: blockReason == nil ? .orphanLockFile : .manifestUnavailable
                )
            }

            let reason: BatchLockCleanupEntryReason
            let disposition: BatchLockCleanupEntryDisposition
            switch batch.status {
            case .completed, .completedWithIssues, .cancelled, .failed:
                reason = .terminalBatchStaticCandidate
                disposition = .staticCandidateOnly
            case .queued:
                reason = .queuedBatch
                disposition = .retained
            case .importing:
                reason = .importingBatch
                disposition = .retained
            case .interrupted:
                reason = .interruptedBatch
                disposition = .retained
            }

            return BatchLockCleanupPlanEntry(
                fileName: fileName,
                batchID: batchID,
                manifestStatus: String(describing: batch.status),
                disposition: disposition,
                reason: reason
            )
        }

        let candidateCount = blockReason == nil
            ? entries.filter { $0.disposition == .staticCandidateOnly }.count
            : 0
        let finalEntries = blockReason == nil ? entries : entries.map { entry in
            guard entry.disposition == .staticCandidateOnly else { return entry }
            return BatchLockCleanupPlanEntry(
                fileName: entry.fileName,
                batchID: entry.batchID,
                manifestStatus: entry.manifestStatus,
                disposition: .retained,
                reason: .manifestUnavailable
            )
        }

        return BatchLockCleanupPlan(
            status: blockReason == nil ? .ready : .blockedFailClosed,
            blockReason: blockReason,
            schemaVersion: snapshot?.schemaVersion,
            writerProtocolEpoch: snapshot?.writerProtocolEpoch,
            manifestBatchCount: snapshot?.batches.count,
            discoveredLockFileCount: lockLikeNames.count,
            candidateCount: candidateCount,
            lockActivity: .unprobed,
            entries: finalEntries
        )
    }
}
