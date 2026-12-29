import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct ImportBatchRecord: Sendable, Equatable, Codable, Identifiable {
    public let id: UUID
    public let generation: UUID
    public let createdAtMilliseconds: Int64
    public let requestedItemCount: Int
    public var status: ImportBatchStatus
    public var materialIDs: [UUID]
    public var issueIDs: [UUID]
    public var cancellationRequestID: UUID?
    public var terminalOutcome: TerminalBatchOutcome?

    public init(
        id: UUID = UUID(),
        generation: UUID = UUID(),
        createdAtMilliseconds: Int64,
        requestedItemCount: Int,
        status: ImportBatchStatus = .queued,
        materialIDs: [UUID] = [],
        issueIDs: [UUID] = [],
        cancellationRequestID: UUID? = nil,
        terminalOutcome: TerminalBatchOutcome? = nil
    ) {
        self.id = id
        self.generation = generation
        self.createdAtMilliseconds = createdAtMilliseconds
        self.requestedItemCount = requestedItemCount
        self.status = status
        self.materialIDs = materialIDs
        self.issueIDs = issueIDs
        self.cancellationRequestID = cancellationRequestID
        self.terminalOutcome = terminalOutcome
    }
}

public struct ImportedMaterialRecord: Sendable, Equatable, Codable, Identifiable {
    public let id: UUID
    public let batchID: UUID
    public let selectionIndex: Int
    public let createdAtMilliseconds: Int64
    public let safeDisplayName: String
    public let declaredExtension: String?
    public let reportedByteCount: Int64?
    public let byteCount: Int64
    public let sha256: String?
    public let stagedObjectID: UUID?
    public let transferStatus: TransferStatus
    public let inspectionStatus: InspectionStatus
    public let reportPersistenceState: ReportPersistenceState
    public let reportReference: ReportReference?

    private enum CodingKeys: String, CodingKey {
        case id, batchID, selectionIndex, createdAtMilliseconds, safeDisplayName
        case declaredExtension, reportedByteCount, byteCount, sha256, stagedObjectID
        case transferStatus, inspectionStatus, reportPersistenceState, reportReference
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        batchID = try values.decode(UUID.self, forKey: .batchID)
        selectionIndex = try values.decode(Int.self, forKey: .selectionIndex)
        createdAtMilliseconds = try values.decode(Int64.self, forKey: .createdAtMilliseconds)
        safeDisplayName = try values.decode(String.self, forKey: .safeDisplayName)
        declaredExtension = try values.decodeIfPresent(String.self, forKey: .declaredExtension)
        reportedByteCount = try values.decodeIfPresent(Int64.self, forKey: .reportedByteCount)
        byteCount = try values.decode(Int64.self, forKey: .byteCount)
        sha256 = try values.decodeIfPresent(String.self, forKey: .sha256)
        stagedObjectID = try values.decodeIfPresent(UUID.self, forKey: .stagedObjectID)
        transferStatus = try values.decode(TransferStatus.self, forKey: .transferStatus)
        inspectionStatus = try values.decode(InspectionStatus.self, forKey: .inspectionStatus)
        reportPersistenceState = try values.decodeIfPresent(ReportPersistenceState.self, forKey: .reportPersistenceState) ?? .notRequested
        reportReference = try values.decodeIfPresent(ReportReference.self, forKey: .reportReference)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(batchID, forKey: .batchID)
        try values.encode(selectionIndex, forKey: .selectionIndex)
        try values.encode(createdAtMilliseconds, forKey: .createdAtMilliseconds)
        try values.encode(safeDisplayName, forKey: .safeDisplayName)
        try values.encodeIfPresent(declaredExtension, forKey: .declaredExtension)
        try values.encodeIfPresent(reportedByteCount, forKey: .reportedByteCount)
        try values.encode(byteCount, forKey: .byteCount)
        try values.encodeIfPresent(sha256, forKey: .sha256)
        try values.encodeIfPresent(stagedObjectID, forKey: .stagedObjectID)
        try values.encode(transferStatus, forKey: .transferStatus)
        try values.encode(inspectionStatus, forKey: .inspectionStatus)
        try values.encode(reportPersistenceState, forKey: .reportPersistenceState)
        try values.encodeIfPresent(reportReference, forKey: .reportReference)
    }

    public init(
        id: UUID = UUID(),
        batchID: UUID,
        selectionIndex: Int,
        createdAtMilliseconds: Int64,
        safeDisplayName: String,
        declaredExtension: String?,
        reportedByteCount: Int64? = nil,
        byteCount: Int64,
        sha256: String?,
        stagedObjectID: UUID?,
        transferStatus: TransferStatus,
        inspectionStatus: InspectionStatus,
        reportPersistenceState: ReportPersistenceState = .notRequested,
        reportReference: ReportReference? = nil
    ) {
        self.id = id
        self.batchID = batchID
        self.selectionIndex = selectionIndex
        self.createdAtMilliseconds = createdAtMilliseconds
        self.safeDisplayName = safeDisplayName
        self.declaredExtension = declaredExtension
        self.reportedByteCount = reportedByteCount
        self.byteCount = byteCount
        self.sha256 = sha256
        self.stagedObjectID = stagedObjectID
        self.transferStatus = transferStatus
        self.inspectionStatus = inspectionStatus
        self.reportPersistenceState = reportPersistenceState
        self.reportReference = reportReference
    }
}

public struct ImportIssueRecord: Sendable, Equatable, Codable, Identifiable {
    public let id: UUID
    public let batchID: UUID
    public let materialID: UUID?
    public let code: String
    public let stage: String
    public let message: String
    public let retryable: Bool

    public init(
        id: UUID = UUID(),
        batchID: UUID,
        materialID: UUID?,
        code: String,
        stage: String,
        message: String,
        retryable: Bool
    ) {
        self.id = id
        self.batchID = batchID
        self.materialID = materialID
        self.code = code
        self.stage = stage
        self.message = message
        self.retryable = retryable
    }
}

public struct InventorySnapshot: Sendable, Equatable, Codable {
    public static let currentSchemaVersion = 2
    public static let currentWriterProtocolEpoch = 4
    public let schemaVersion: Int
    public let writerProtocolEpoch: Int
    public var batches: [ImportBatchRecord]
    public var materials: [ImportedMaterialRecord]
    public var issues: [ImportIssueRecord]

    public init(
        schemaVersion: Int = currentSchemaVersion,
        writerProtocolEpoch: Int = currentWriterProtocolEpoch,
        batches: [ImportBatchRecord] = [],
        materials: [ImportedMaterialRecord] = [],
        issues: [ImportIssueRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.writerProtocolEpoch = writerProtocolEpoch
        self.batches = batches
        self.materials = materials
        self.issues = issues
    }
}

private struct InventorySnapshotHeader: Decodable {
    let schemaVersion: Int
    let writerProtocolEpoch: Int?
}

private struct LegacyV1BatchRecord: Decodable {
    let id: UUID
    let createdAtMilliseconds: Int64
    let requestedItemCount: Int
    let status: ImportBatchStatus
    let materialIDs: [UUID]
    let issueIDs: [UUID]
}

private struct LegacyV1InventorySnapshot: Decodable {
    let schemaVersion: Int
    let batches: [LegacyV1BatchRecord]
    let materials: [ImportedMaterialRecord]
    let issues: [ImportIssueRecord]
}

public struct ImportProgressEvent: Sendable, Equatable {
    public let batchID: UUID
    public let materialID: UUID
    public let selectionIndex: Int
    public let status: TransferStatus
    public let completedBytes: Int64
    public let expectedBytes: Int64?

    public init(batchID: UUID, materialID: UUID, selectionIndex: Int, status: TransferStatus, completedBytes: Int64 = 0, expectedBytes: Int64? = nil) {
        self.batchID = batchID
        self.materialID = materialID
        self.selectionIndex = selectionIndex
        self.status = status
        self.completedBytes = completedBytes
        self.expectedBytes = expectedBytes
    }
}

public enum StagedObjectRemovalDisposition: String, Sendable, Equatable {
    case notApplicable
    case stillReferenced
    case deleted
    case alreadyAbsent
    case cleanupPending
}

/// Result of a completed manifest removal and its separate staging-object cleanup.
public struct RemovalResult: Sendable, Equatable {
    public let removedMaterialID: UUID
    public let stagedObjectID: UUID?
    public let remainingReferenceCount: Int
    public let objectDisposition: StagedObjectRemovalDisposition

    public init(
        removedMaterialID: UUID,
        stagedObjectID: UUID?,
        remainingReferenceCount: Int = 0,
        objectDisposition: StagedObjectRemovalDisposition = .cleanupPending
    ) {
        self.removedMaterialID = removedMaterialID
        self.stagedObjectID = stagedObjectID
        self.remainingReferenceCount = remainingReferenceCount
        self.objectDisposition = objectDisposition
    }
}

/// Keeps a non-active batch exclusively reserved while a material-maintenance operation runs.
public final class InventoryBatchMaintenanceLease: @unchecked Sendable {
    private let lease: POSIXFileLockLease
    public let batchID: UUID
    public let generation: UUID

    fileprivate init(lease: POSIXFileLockLease, batchID: UUID, generation: UUID) {
        self.lease = lease
        self.batchID = batchID
        self.generation = generation
    }

    public func release() {
        lease.release()
    }
}

/// Keeps a batch marked as importing while its ImportManager operation is alive.
public final class InventoryBatchActivityLease: @unchecked Sendable {
    private let lease: POSIXFileLockLease
    public let batch: ImportBatchRecord
    public var generation: UUID { batch.generation }

    fileprivate init(lease: POSIXFileLockLease, batch: ImportBatchRecord) {
        self.lease = lease
        self.batch = batch
    }

    public func release() {
        lease.release()
    }
}

public enum InventoryRepositoryError: Error, Equatable {
    case unsupportedSchema(Int)
    case duplicateBatchID
    case duplicateMaterialID
    case duplicateIssueID
    case missingBatch
    case invalidBatchCount
    case invalidMaterialRecord
    case invalidIssueRecord
    case inconsistentReferences
    case missingMaterial
    case batchAlreadyActive
    case invalidBatchTransition
    case staleGeneration
    case terminalBatchConflict
    case cancellationRequested
    case cancellationNotRequested
    case activeBatchBlocksMigration
    case migrationSnapshotChanged
    case unsupportedWriterProtocolEpoch(Int)
}

/// Atomic snapshot replacement boundary. Implementations must leave the previous manifest intact on failure.
public protocol InventorySnapshotCommitter: Sendable {
    func commit(_ data: Data, to destinationURL: URL) throws
}

enum InventorySnapshotCommitError: Error, Equatable {
    case atomicReplaceFailed(Int32)
    case differentParentDirectory
}

/// Internal two-phase boundary: all fallible preparation happens before publication.
protocol InventorySnapshotCommitOperations: Sendable {
    func applyRequiredAttributes(to stagedURL: URL) throws
    func atomicallyReplace(stagedURL: URL, destinationURL: URL) throws
}

struct FileManagerInventorySnapshotCommitOperations: InventorySnapshotCommitOperations, @unchecked Sendable {
    let fileManager: FileManager

    func applyRequiredAttributes(to stagedURL: URL) throws {
        #if os(iOS)
        try fileManager.setAttributes(
            [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o600],
            ofItemAtPath: stagedURL.path
        )
        #else
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stagedURL.path)
        #endif
    }

    func atomicallyReplace(stagedURL: URL, destinationURL: URL) throws {
        guard stagedURL.deletingLastPathComponent().standardizedFileURL ==
                destinationURL.deletingLastPathComponent().standardizedFileURL else {
            throw InventorySnapshotCommitError.differentParentDirectory
        }

        let result: Int32 = stagedURL.path.withCString { sourcePath in
            destinationURL.path.withCString { destinationPath in
                #if canImport(Darwin)
                return Darwin.rename(sourcePath, destinationPath)
                #elseif canImport(Glibc)
                return Glibc.rename(sourcePath, destinationPath)
                #else
                return -1
                #endif
            }
        }
        guard result == 0 else {
            #if canImport(Darwin) || canImport(Glibc)
            throw InventorySnapshotCommitError.atomicReplaceFailed(errno)
            #else
            throw InventorySnapshotCommitError.atomicReplaceFailed(-1)
            #endif
        }
    }
}

/// Publishes a fully written and protected sibling file with one atomic POSIX rename.
/// A thrown error before rename leaves the previous destination bytes untouched.
struct AtomicInventorySnapshotCommitter: InventorySnapshotCommitter, @unchecked Sendable {
    let fileManager: FileManager
    let operations: any InventorySnapshotCommitOperations

    init(
        fileManager: FileManager,
        operations: (any InventorySnapshotCommitOperations)? = nil
    ) {
        self.fileManager = fileManager
        self.operations = operations ?? FileManagerInventorySnapshotCommitOperations(fileManager: fileManager)
    }


    /// Publishes a sibling partial relative to the already-opened directory capability.
    /// Returns false for injected/custom operations so the legacy URL contract remains usable.
    func commit(
        _ data: Data,
        directoryHandle: POSIXDirectoryHandle,
        destinationName: String
    ) throws -> Bool {
        guard operations is FileManagerInventorySnapshotCommitOperations else { return false }
        guard !destinationName.isEmpty,
              destinationName != ".",
              destinationName != "..",
              !destinationName.contains("/"),
              !destinationName.contains("\0") else {
            throw InventorySnapshotCommitError.differentParentDirectory
        }

        let partialName = ".\(destinationName).\(UUID().uuidString.lowercased()).partial"
        let descriptor = partialName.withCString { name in
            openat(
                directoryHandle.descriptor,
                name,
                O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
                mode_t(0o600)
            )
        }
        guard descriptor >= 0 else {
            throw InventorySnapshotCommitError.atomicReplaceFailed(errno)
        }
        defer { _ = close(descriptor) }

        try data.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, baseAddress.advanced(by: offset), buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw InventorySnapshotCommitError.atomicReplaceFailed(errno)
                }
                guard written > 0 else {
                    throw InventorySnapshotCommitError.atomicReplaceFailed(EIO)
                }
                offset += written
            }
        }

        let chmodResult = fchmod(descriptor, mode_t(0o600))
        guard chmodResult == 0 else {
            throw InventorySnapshotCommitError.atomicReplaceFailed(errno)
        }
        #if os(iOS)
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_DATA_PROTECT_FLAGS)
        var protectionClass: UInt32 = 1 // PROTECTION_CLASS_A / complete protection.
        let protectionResult = fsetattrlist(
            descriptor,
            &attributes,
            &protectionClass,
            MemoryLayout<UInt32>.size,
            0
        )
        guard protectionResult == 0 else {
            throw InventorySnapshotCommitError.atomicReplaceFailed(errno)
        }
        #endif

        let replaceResult = partialName.withCString { sourceName in
            destinationName.withCString { targetName in
                renameat(directoryHandle.descriptor, sourceName, directoryHandle.descriptor, targetName)
            }
        }
        guard replaceResult == 0 else {
            throw InventorySnapshotCommitError.atomicReplaceFailed(errno)
        }
        // The rename is the publication point. No throwing filesystem work follows it.
        return true
    }

    func commit(_ data: Data, to destinationURL: URL) throws {
        let stagedURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                ".\(destinationURL.lastPathComponent).\(UUID().uuidString.lowercased()).partial"
            )
        var published = false
        defer {
            if !published {
                // Cleanup is best-effort and must never replace the original commit error.
                try? fileManager.removeItem(at: stagedURL)
            }
        }

        // This is a new sibling path; do not atomically write over the live manifest.
        try data.write(to: stagedURL, options: [])
        try operations.applyRequiredAttributes(to: stagedURL)
        try operations.atomicallyReplace(stagedURL: stagedURL, destinationURL: destinationURL)
        // No throwing filesystem work is performed after publication.
        published = true
    }
}

public protocol InventoryRepository: Sendable {
    func loadSnapshot() throws -> InventorySnapshot
    /// Starts a queued batch and returns the generation committed with its importing state.
    func beginBatchAndAcquireActivity(_ batch: ImportBatchRecord) throws -> InventoryBatchActivityLease
    func beginBatchAndAcquireActivity(_ batch: ImportBatchRecord, initialMaterials: [ImportedMaterialRecord]) throws -> InventoryBatchActivityLease
    func markMaterialReading(materialID: UUID, generation: UUID) throws
    func reconcileInterruptedBatches() throws -> Int
    func requestCancellation(batchID: UUID, generation: UUID, requestID: UUID) throws -> CancellationRequestResult
    func commitOutcome(_ material: ImportedMaterialRecord, issue: ImportIssueRecord?, generation: UUID) throws
    func commitCancelledOutcome(_ material: ImportedMaterialRecord, generation: UUID) throws
    func commitTerminalBatch(batchID: UUID, generation: UUID, status: ImportBatchStatus) throws
    func acquireBatchMaintenanceLease(batchID: UUID) throws -> InventoryBatchMaintenanceLease
    func removeMaterial(id: UUID, maintenanceLease: InventoryBatchMaintenanceLease) throws -> RemovalResult
    func removeMaterial(id: UUID) throws -> RemovalResult
    func referencedStagedObjectIDs() throws -> Set<UUID>
}

/// Synchronous JSON repository. Its persistent inventory-root lock serializes mutations across cooperating instances.
public final class JSONInventoryRepository: InventoryRepository, @unchecked Sendable {
    private let directoryURL: URL
    private let manifestURL: URL
    private let directoryHandle: POSIXDirectoryHandle
    private let fileManager: FileManager
    private let snapshotCommitter: any InventorySnapshotCommitter
    private let directoryLock: POSIXDirectoryFileLock
    private let batchActivityBarrierLock: POSIXDirectoryFileLock

    public init(
        directoryURL: URL,
        fileManager: FileManager = .default,
        snapshotCommitter: (any InventorySnapshotCommitter)? = nil
    ) throws {
        self.directoryURL = directoryURL
        self.manifestURL = directoryURL.appendingPathComponent("inventory-v1.json")
        self.fileManager = fileManager
        self.snapshotCommitter = snapshotCommitter ?? AtomicInventorySnapshotCommitter(fileManager: fileManager)
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let directoryHandle = try POSIXDirectoryHandle(rootURL: directoryURL)
        self.directoryHandle = directoryHandle
        self.directoryLock = try POSIXDirectoryFileLock(
            directoryHandle: directoryHandle,
            lockFileName: ".wqhd-inventory.lock",
            fileManager: fileManager
        )
        self.batchActivityBarrierLock = try POSIXDirectoryFileLock(
            directoryHandle: directoryHandle,
            lockFileName: ".wqhd-batch-activity.lock",
            fileManager: fileManager
        )
        let barrierLease = try batchActivityBarrierLock.acquire(exclusive: true)
        defer { barrierLease.release() }
        if try manifestExists() == false {
            let lease = try directoryLock.acquire(exclusive: true)
            defer { lease.release() }
            try? cleanupManifestPartials()
            if try manifestExists() == false {
                try write(InventorySnapshot(), to: manifestURL)
            }
        } else {
            try migrateManifestWithBarrierExclusive()
        }
    }

    public func loadSnapshot() throws -> InventorySnapshot {
        let lease = try directoryLock.acquire(exclusive: false)
        defer { lease.release() }
        return try loadSnapshotUnlocked()
    }

    private func loadSnapshotUnlocked() throws -> InventorySnapshot {
        let data = try readManifestData()
        let header = try JSONDecoder().decode(InventorySnapshotHeader.self, from: data)
        guard header.schemaVersion == InventorySnapshot.currentSchemaVersion else {
            throw InventoryRepositoryError.unsupportedSchema(header.schemaVersion)
        }
        let snapshot = try JSONDecoder().decode(InventorySnapshot.self, from: data)
        guard snapshot.writerProtocolEpoch == InventorySnapshot.currentWriterProtocolEpoch else {
            throw InventoryRepositoryError.unsupportedWriterProtocolEpoch(snapshot.writerProtocolEpoch)
        }
        try Self.validate(snapshot)
        return snapshot
    }

    /// Migration lock order is barrier -> importing batch locks -> inventory lock.
    /// This prevents a live legacy writer holding a batch lock while waiting for the inventory lock.
    private func migrateManifestWithBarrierExclusive() throws {
        let initialData = try readManifestData()
        let initialHeader = try JSONDecoder().decode(InventorySnapshotHeader.self, from: initialData)
        guard initialHeader.schemaVersion == 1 || initialHeader.schemaVersion == InventorySnapshot.currentSchemaVersion else {
            throw InventoryRepositoryError.unsupportedSchema(initialHeader.schemaVersion)
        }
        if initialHeader.schemaVersion == InventorySnapshot.currentSchemaVersion {
            let initialSnapshot = try JSONDecoder().decode(InventorySnapshot.self, from: initialData)
            if initialSnapshot.writerProtocolEpoch == InventorySnapshot.currentWriterProtocolEpoch {
                let inventoryLease = try directoryLock.acquire(exclusive: true)
                defer { inventoryLease.release() }
                try? cleanupManifestPartials()
                try Self.validate(try loadSnapshotUnlocked())
                return
            }
            guard initialSnapshot.writerProtocolEpoch == 1 || initialSnapshot.writerProtocolEpoch == 2 || initialSnapshot.writerProtocolEpoch == 3 else {
                throw InventoryRepositoryError.unsupportedWriterProtocolEpoch(initialSnapshot.writerProtocolEpoch)
            }

            // Protocol-epoch migration must not overlap a writer from the previous epoch.
            let importingIDs = initialSnapshot.batches.filter { $0.status == .importing }.map(\.id)
            var activityLeases: [POSIXFileLockLease] = []
            activityLeases.reserveCapacity(importingIDs.count)
            defer { activityLeases.forEach { $0.release() } }
            for batchID in importingIDs {
                let activityLock = try batchActivityLock(for: batchID)
                guard let activityLease = try activityLock.tryAcquire(exclusive: true) else {
                    throw InventoryRepositoryError.activeBatchBlocksMigration
                }
                activityLeases.append(activityLease)
            }

            let inventoryLease = try directoryLock.acquire(exclusive: true)
            defer { inventoryLease.release() }
            try? cleanupManifestPartials()
            let currentData = try readManifestData()
            let current = try JSONDecoder().decode(InventorySnapshot.self, from: currentData)
            if current.writerProtocolEpoch == InventorySnapshot.currentWriterProtocolEpoch {
                try Self.validate(current)
                return
            }
            guard current.writerProtocolEpoch == 1 || current.writerProtocolEpoch == 2 || current.writerProtocolEpoch == 3 else {
                throw InventoryRepositoryError.unsupportedWriterProtocolEpoch(current.writerProtocolEpoch)
            }
            try writeValidated(current.writerProtocolEpoch == 3 ? Self.migrateProtocolV3Snapshot(current) : Self.migrateProtocolV1Snapshot(current), to: manifestURL)
            return
        }

        let initialLegacy = try JSONDecoder().decode(LegacyV1InventorySnapshot.self, from: initialData)
        let importingIDs = initialLegacy.batches.filter { $0.status == .importing }.map(\.id)
        var activityLeases: [POSIXFileLockLease] = []
        activityLeases.reserveCapacity(importingIDs.count)
        defer { activityLeases.forEach { $0.release() } }

        for batchID in importingIDs {
            let activityLock = try batchActivityLock(for: batchID)
            guard let activityLease = try activityLock.tryAcquire(exclusive: true) else {
                throw InventoryRepositoryError.activeBatchBlocksMigration
            }
            activityLeases.append(activityLease)
        }

        let inventoryLease = try directoryLock.acquire(exclusive: true)
        defer { inventoryLease.release() }
        let currentData = try readManifestData()
        let currentHeader = try JSONDecoder().decode(InventorySnapshotHeader.self, from: currentData)
        guard currentHeader.schemaVersion == 1 || currentHeader.schemaVersion == InventorySnapshot.currentSchemaVersion else {
            throw InventoryRepositoryError.unsupportedSchema(currentHeader.schemaVersion)
        }
        if currentHeader.schemaVersion == InventorySnapshot.currentSchemaVersion {
            try? cleanupManifestPartials()
            let current = try JSONDecoder().decode(InventorySnapshot.self, from: currentData)
            if current.writerProtocolEpoch == InventorySnapshot.currentWriterProtocolEpoch {
                try Self.validate(current)
            } else if current.writerProtocolEpoch == 1 || current.writerProtocolEpoch == 2 || current.writerProtocolEpoch == 3 {
                let migrated: InventorySnapshot
                if current.writerProtocolEpoch == 3 {
                    migrated = try Self.migrateProtocolV3Snapshot(current)
                } else {
                    migrated = try Self.migrateProtocolV1Snapshot(current)
                }
                try writeValidated(migrated, to: manifestURL)
            } else {
                throw InventoryRepositoryError.unsupportedWriterProtocolEpoch(current.writerProtocolEpoch)
            }
            return
        }

        let legacy = try JSONDecoder().decode(LegacyV1InventorySnapshot.self, from: currentData)
        let lockedIDs = Set(importingIDs)
        guard legacy.batches.filter({ $0.status == .importing }).allSatisfy({ lockedIDs.contains($0.id) }) else {
            throw InventoryRepositoryError.migrationSnapshotChanged
        }

        var issues = legacy.issues
        var batches: [ImportBatchRecord] = []
        batches.reserveCapacity(legacy.batches.count)
        for old in legacy.batches {
            var status = old.status
            var issueIDs = old.issueIDs
            if status == .importing {
                status = .interrupted
                let recoveryIssue = ImportIssueRecord(
                    batchID: old.id,
                    materialID: nil,
                    code: "schema_migration_interrupted",
                    stage: "MIGRATION",
                    message: "升级前导入任务未完成；旧任务已隔离为中断状态。",
                    retryable: true
                )
                issues.append(recoveryIssue)
                issueIDs.append(recoveryIssue.id)
            }
            batches.append(ImportBatchRecord(
                id: old.id,
                generation: UUID(),
                createdAtMilliseconds: old.createdAtMilliseconds,
                requestedItemCount: old.requestedItemCount,
                status: status,
                materialIDs: old.materialIDs,
                issueIDs: issueIDs
            ))
        }
        let terminalized = try Self.addTerminalSummaries(
            to: batches, materials: legacy.materials, issues: issues
        )
        let migrated = InventorySnapshot(
            schemaVersion: InventorySnapshot.currentSchemaVersion,
            writerProtocolEpoch: InventorySnapshot.currentWriterProtocolEpoch,
            batches: terminalized,
            materials: legacy.materials,
            issues: issues
        )
        try? cleanupManifestPartials()
        try writeValidated(migrated, to: manifestURL)
    }

    func beginBatch(_ batch: ImportBatchRecord) throws {
        guard batch.status == .queued else { throw InventoryRepositoryError.invalidBatchTransition }
        let lease = try directoryLock.acquire(exclusive: true)
        defer { lease.release() }
        var snapshot = try loadSnapshotUnlocked()
        guard batch.requestedItemCount >= 0, batch.createdAtMilliseconds >= 0 else {
            throw InventoryRepositoryError.invalidBatchCount
        }
        guard !snapshot.batches.contains(where: { $0.id == batch.id }) else {
            throw InventoryRepositoryError.duplicateBatchID
        }
        snapshot.batches.append(batch)
        try writeValidated(snapshot, to: manifestURL)
    }

    // Internal fixture insertion for @testable recovery/failure tests; production imports never use this path.
    func insertBatchForTesting(_ batch: ImportBatchRecord) throws {
        let lease = try directoryLock.acquire(exclusive: true)
        defer { lease.release() }
        var snapshot = try loadSnapshotUnlocked()
        guard !snapshot.batches.contains(where: { $0.id == batch.id }) else {
            throw InventoryRepositoryError.duplicateBatchID
        }
        let importing = ImportBatchRecord(
            id: batch.id, generation: batch.generation,
            createdAtMilliseconds: batch.createdAtMilliseconds,
            requestedItemCount: batch.requestedItemCount,
            status: .importing, materialIDs: batch.materialIDs, issueIDs: batch.issueIDs
        )
        snapshot.batches.append(importing)
        try writeValidated(snapshot, to: manifestURL)
    }

    public func beginBatchAndAcquireActivity(
        _ batch: ImportBatchRecord
    ) throws -> InventoryBatchActivityLease {
        try beginBatchAndAcquireActivity(batch, initialMaterials: [])
    }

    public func beginBatchAndAcquireActivity(
        _ batch: ImportBatchRecord,
        initialMaterials: [ImportedMaterialRecord]
    ) throws -> InventoryBatchActivityLease {
        let barrierLease = try batchActivityBarrierLock.acquire(exclusive: false)
        defer { barrierLease.release() }

        let activityLock = try batchActivityLock(for: batch.id)
        guard let activityLease = try activityLock.tryAcquire(exclusive: true) else {
            throw InventoryRepositoryError.batchAlreadyActive
        }
        do {
            let inventoryLease = try directoryLock.acquire(exclusive: true)
            defer { inventoryLease.release() }
            var snapshot = try loadSnapshotUnlocked()
            guard batch.requestedItemCount >= 0, batch.createdAtMilliseconds >= 0 else {
                throw InventoryRepositoryError.invalidBatchCount
            }
            guard initialMaterials.isEmpty || initialMaterials.count == batch.requestedItemCount,
                  initialMaterials.allSatisfy({ $0.batchID == batch.id && $0.transferStatus == .queued && $0.inspectionStatus == .notStarted && $0.byteCount == 0 && $0.sha256 == nil && $0.stagedObjectID == nil }),
                  Set(initialMaterials.map(\.id)).count == initialMaterials.count,
                  initialMaterials.map(\.selectionIndex).sorted() == Array(0..<initialMaterials.count) else {
                throw InventoryRepositoryError.invalidMaterialRecord
            }
            let orderedMaterials = initialMaterials.sorted { $0.selectionIndex < $1.selectionIndex }
            let active = ImportBatchRecord(
                id: batch.id, generation: UUID(),
                createdAtMilliseconds: batch.createdAtMilliseconds,
                requestedItemCount: batch.requestedItemCount,
                status: .importing,
                materialIDs: orderedMaterials.map(\.id)
            )
            if let index = snapshot.batches.firstIndex(where: { $0.id == batch.id }) {
                guard snapshot.batches[index].status == .queued,
                      snapshot.batches[index].requestedItemCount == batch.requestedItemCount else {
                    throw InventoryRepositoryError.duplicateBatchID
                }
                snapshot.batches[index] = active
            } else {
                snapshot.batches.append(active)
            }
            for material in orderedMaterials {
                try Self.validate(material)
                guard !snapshot.materials.contains(where: { $0.id == material.id }) else {
                    throw InventoryRepositoryError.duplicateMaterialID
                }
            }
            snapshot.materials.append(contentsOf: orderedMaterials)
            try writeValidated(snapshot, to: manifestURL)
            return InventoryBatchActivityLease(lease: activityLease, batch: active)
        } catch {
            activityLease.release()
            throw error
        }
    }

    public func markMaterialReading(materialID: UUID, generation: UUID) throws {
        let lease = try directoryLock.acquire(exclusive: true)
        defer { lease.release() }
        var snapshot = try loadSnapshotUnlocked()
        guard let index = snapshot.materials.firstIndex(where: { $0.id == materialID }) else { throw InventoryRepositoryError.inconsistentReferences }
        let current = snapshot.materials[index]
        guard let batch = snapshot.batches.first(where: { $0.id == current.batchID }) else { throw InventoryRepositoryError.missingBatch }
        guard batch.generation == generation else { throw InventoryRepositoryError.staleGeneration }
        guard batch.status == .importing, batch.cancellationRequestID == nil, current.transferStatus == .queued else { throw InventoryRepositoryError.invalidBatchTransition }
        snapshot.materials[index] = Self.replacing(current, transfer: .reading, inspection: .notStarted)
        try writeValidated(snapshot, to: manifestURL)
    }

    public func reconcileInterruptedBatches() throws -> Int {
        let barrierLease = try batchActivityBarrierLock.acquire(exclusive: true)
        defer { barrierLease.release() }

        let candidateIDs = try loadSnapshot().batches
            .filter { $0.status == .importing }
            .map(\.id)
        var reconciledCount = 0

        for batchID in candidateIDs {
            let activityLock = try batchActivityLock(for: batchID)
            guard let activityLease = try activityLock.tryAcquire(exclusive: true) else {
                continue
            }

            do {
                defer { activityLease.release() }
                let inventoryLease = try directoryLock.acquire(exclusive: true)
                defer { inventoryLease.release() }

                var snapshot = try loadSnapshotUnlocked()
                guard let batchIndex = snapshot.batches.firstIndex(where: { $0.id == batchID }),
                      snapshot.batches[batchIndex].status == .importing else {
                    continue
                }

                let batch = snapshot.batches[batchIndex]
                if batch.cancellationRequestID != nil {
                    for i in snapshot.materials.indices where snapshot.materials[i].batchID == batchID && (snapshot.materials[i].transferStatus == .queued || snapshot.materials[i].transferStatus == .reading) {
                        snapshot.materials[i] = Self.replacing(snapshot.materials[i], transfer: .cancelled, inspection: .notStarted)
                    }
                } else {
                    for i in snapshot.materials.indices where snapshot.materials[i].batchID == batchID && snapshot.materials[i].transferStatus == .reading {
                        let current = snapshot.materials[i]
                        snapshot.materials[i] = Self.replacing(current, transfer: .failed, inspection: .notStarted)
                        let issue = ImportIssueRecord(batchID: batchID, materialID: current.id, code: "import_interrupted", stage: "RECOVERY", message: "导入进程中断；当前材料需要重新选择并导入。", retryable: true)
                        snapshot.issues.append(issue)
                        snapshot.batches[batchIndex].issueIDs.append(issue.id)
                    }
                }
                let materials = snapshot.materials.filter { $0.batchID == batchID }.sorted { $0.selectionIndex < $1.selectionIndex }
                let outcomes = materials.map {
                    MaterialOutcome(transfer: $0.transferStatus, inspection: $0.inspectionStatus)
                }
                var recoveredStatus = batch.cancellationRequestID != nil
                    ? ImportBatchStatus.cancelled
                    : ImportBatchStateDeriver.derive(
                        requestedItemCount: batch.requestedItemCount,
                        outcomes: outcomes,
                        isCancelled: outcomes.contains { $0.transfer == .cancelled },
                        isImporting: false
                    )

                if batch.cancellationRequestID == nil &&
                    (materials.count != batch.requestedItemCount || recoveredStatus == .importing) {
                    recoveredStatus = .interrupted
                    let issue = ImportIssueRecord(
                        batchID: batchID,
                        materialID: nil,
                        code: "import_interrupted",
                        stage: "RECOVERY",
                        message: "导入进程中断，部分材料结果未完成持久化；未完成材料需要重新导入。",
                        retryable: true
                    )
                    snapshot.issues.append(issue)
                    snapshot.batches[batchIndex].issueIDs.append(issue.id)
                }

                snapshot.batches[batchIndex].status = recoveredStatus
                if recoveredStatus == .cancelled && snapshot.batches[batchIndex].cancellationRequestID == nil {
                    snapshot.batches[batchIndex].cancellationRequestID = UUID()
                }
                if [.completed, .completedWithIssues, .cancelled, .failed].contains(recoveredStatus) {
                    let terminalMaterials = snapshot.materials.filter { $0.batchID == batchID }
                    let terminalIssues = snapshot.issues.filter { $0.batchID == batchID }
                    snapshot.batches[batchIndex].terminalOutcome = try TerminalBatchOutcome(
                        status: recoveredStatus,
                        batchID: batchID,
                        generation: batch.generation,
                        requestedItemCount: batch.requestedItemCount,
                        cancellationRequestID: snapshot.batches[batchIndex].cancellationRequestID,
                        materials: terminalMaterials,
                        issues: terminalIssues
                    )
                }
                try writeValidated(snapshot, to: manifestURL)
                reconciledCount += 1
            }
        }
        return reconciledCount
    }

    private static func replacing(_ current: ImportedMaterialRecord, transfer: TransferStatus, inspection: InspectionStatus) -> ImportedMaterialRecord {
        ImportedMaterialRecord(id: current.id, batchID: current.batchID, selectionIndex: current.selectionIndex,
            createdAtMilliseconds: current.createdAtMilliseconds, safeDisplayName: current.safeDisplayName,
            declaredExtension: current.declaredExtension, reportedByteCount: current.reportedByteCount,
            byteCount: transfer == .staged ? current.byteCount : 0,
            sha256: transfer == .staged ? current.sha256 : nil,
            stagedObjectID: transfer == .staged ? current.stagedObjectID : nil,
            transferStatus: transfer, inspectionStatus: inspection)
    }

    private func activeGeneration(for batchID: UUID) throws -> UUID {
        let snapshot = try loadSnapshot()
        guard let batch = snapshot.batches.first(where: { $0.id == batchID }) else {
            throw InventoryRepositoryError.missingBatch
        }
        guard batch.status == .importing else { throw InventoryRepositoryError.invalidBatchTransition }
        return batch.generation
    }

    func commitMaterial(_ material: ImportedMaterialRecord) throws {
        try commitMaterial(material, generation: activeGeneration(for: material.batchID))
    }

    public func commitMaterial(_ material: ImportedMaterialRecord, generation: UUID) throws {
        guard material.transferStatus != .cancelled else {
            throw InventoryRepositoryError.cancellationNotRequested
        }
        let lease = try directoryLock.acquire(exclusive: true)
        defer { lease.release() }
        var snapshot = try loadSnapshotUnlocked()
        guard let batch = snapshot.batches.first(where: { $0.id == material.batchID }) else {
            throw InventoryRepositoryError.missingBatch
        }
        guard batch.generation == generation else { throw InventoryRepositoryError.staleGeneration }
        guard batch.status == .importing else { throw InventoryRepositoryError.invalidBatchTransition }
        guard batch.cancellationRequestID == nil else { throw InventoryRepositoryError.cancellationRequested }
        guard !snapshot.materials.contains(where: { $0.id == material.id }) else {
            throw InventoryRepositoryError.duplicateMaterialID
        }
        try Self.validate(material)
        snapshot.materials.append(material)
        if let index = snapshot.batches.firstIndex(where: { $0.id == material.batchID }) {
            snapshot.batches[index].materialIDs.append(material.id)
        }
        try writeValidated(snapshot, to: manifestURL)
    }

    func commitOutcome(_ material: ImportedMaterialRecord, issue: ImportIssueRecord?) throws {
        try commitOutcome(material, issue: issue, generation: activeGeneration(for: material.batchID))
    }

    public func commitOutcome(
        _ material: ImportedMaterialRecord,
        issue: ImportIssueRecord?,
        generation: UUID
    ) throws {
        guard material.transferStatus != .cancelled else { throw InventoryRepositoryError.cancellationNotRequested }
        let lease = try directoryLock.acquire(exclusive: true)
        defer { lease.release() }
        var snapshot = try loadSnapshotUnlocked()
        guard let batchIndex = snapshot.batches.firstIndex(where: { $0.id == material.batchID }) else { throw InventoryRepositoryError.missingBatch }
        let batch = snapshot.batches[batchIndex]
        guard batch.generation == generation else { throw InventoryRepositoryError.staleGeneration }
        guard batch.status == .importing else { throw InventoryRepositoryError.invalidBatchTransition }
        guard batch.cancellationRequestID == nil else { throw InventoryRepositoryError.cancellationRequested }
        try Self.validate(material)

        if let issue {
            guard issue.batchID == material.batchID, issue.materialID == material.id else { throw InventoryRepositoryError.inconsistentReferences }
            guard !snapshot.issues.contains(where: { $0.id == issue.id }) else { throw InventoryRepositoryError.duplicateIssueID }
            guard !issue.code.isEmpty, issue.code.utf8.count <= 128,
                  !issue.stage.isEmpty, issue.stage.utf8.count <= 32,
                  !issue.message.isEmpty, issue.message.unicodeScalars.count <= 512 else {
                throw InventoryRepositoryError.invalidIssueRecord
            }
        }

        if let existingIndex = snapshot.materials.firstIndex(where: { $0.id == material.id }) {
            let existing = snapshot.materials[existingIndex]
            guard existing.batchID == material.batchID, existing.selectionIndex == material.selectionIndex,
                  existing.transferStatus == .queued || existing.transferStatus == .reading else {
                throw InventoryRepositoryError.invalidBatchTransition
            }
            snapshot.materials[existingIndex] = material
        } else {
            snapshot.materials.append(material)
            snapshot.batches[batchIndex].materialIDs.append(material.id)
        }

        if let issue {
            snapshot.issues.append(issue)
            snapshot.batches[batchIndex].issueIDs.append(issue.id)
        }
        try writeValidated(snapshot, to: manifestURL)
    }

    public func requestCancellation(
        batchID: UUID,
        generation: UUID,
        requestID: UUID
    ) throws -> CancellationRequestResult {
        let lease = try directoryLock.acquire(exclusive: true)
        defer { lease.release() }
        var snapshot = try loadSnapshotUnlocked()
        guard let index = snapshot.batches.firstIndex(where: { $0.id == batchID }) else {
            throw InventoryRepositoryError.missingBatch
        }
        let batch = snapshot.batches[index]
        guard batch.generation == generation else { throw InventoryRepositoryError.staleGeneration }
        guard batch.status == .importing else {
            if [.completed, .completedWithIssues, .cancelled, .failed].contains(batch.status) {
                return .alreadyTerminal
            }
            throw InventoryRepositoryError.invalidBatchTransition
        }
        if batch.cancellationRequestID != nil { return .alreadyRequested }
        snapshot.batches[index].cancellationRequestID = requestID
        try writeValidated(snapshot, to: manifestURL)
        return .accepted
    }

    public func commitCancelledOutcome(
        _ material: ImportedMaterialRecord,
        generation: UUID
    ) throws {
        guard material.transferStatus == .cancelled, material.inspectionStatus == .notStarted,
              material.stagedObjectID == nil, material.byteCount == 0, material.sha256 == nil else {
            throw InventoryRepositoryError.invalidMaterialRecord
        }
        let lease = try directoryLock.acquire(exclusive: true)
        defer { lease.release() }
        var snapshot = try loadSnapshotUnlocked()
        guard let batchIndex = snapshot.batches.firstIndex(where: { $0.id == material.batchID }) else { throw InventoryRepositoryError.missingBatch }
        let batch = snapshot.batches[batchIndex]
        guard batch.generation == generation else { throw InventoryRepositoryError.staleGeneration }
        guard batch.status == .importing else { throw InventoryRepositoryError.invalidBatchTransition }
        guard batch.cancellationRequestID != nil else { throw InventoryRepositoryError.cancellationNotRequested }
        try Self.validate(material)
        if let existingIndex = snapshot.materials.firstIndex(where: { $0.id == material.id }) {
            let existing = snapshot.materials[existingIndex]
            guard existing.batchID == material.batchID, existing.selectionIndex == material.selectionIndex,
                  existing.transferStatus == .queued || existing.transferStatus == .reading else {
                throw InventoryRepositoryError.invalidBatchTransition
            }
            snapshot.materials[existingIndex] = material
        } else {
            snapshot.materials.append(material)
            snapshot.batches[batchIndex].materialIDs.append(material.id)
        }
        try writeValidated(snapshot, to: manifestURL)
    }

    func commitIssue(_ issue: ImportIssueRecord) throws {
        try commitIssue(issue, generation: activeGeneration(for: issue.batchID))
    }

    public func commitIssue(_ issue: ImportIssueRecord, generation: UUID) throws {
        let lease = try directoryLock.acquire(exclusive: true)
        defer { lease.release() }
        var snapshot = try loadSnapshotUnlocked()
        guard let batch = snapshot.batches.first(where: { $0.id == issue.batchID }) else {
            throw InventoryRepositoryError.missingBatch
        }
        guard batch.generation == generation else { throw InventoryRepositoryError.staleGeneration }
        guard batch.status == .importing else { throw InventoryRepositoryError.invalidBatchTransition }
        guard batch.cancellationRequestID == nil else { throw InventoryRepositoryError.cancellationRequested }
        guard !snapshot.issues.contains(where: { $0.id == issue.id }) else {
            throw InventoryRepositoryError.duplicateIssueID
        }
        guard !issue.code.isEmpty, issue.code.utf8.count <= 128,
              !issue.stage.isEmpty, issue.stage.utf8.count <= 32,
              !issue.message.isEmpty, issue.message.unicodeScalars.count <= 512 else {
            throw InventoryRepositoryError.invalidIssueRecord
        }
        snapshot.issues.append(issue)
        if let index = snapshot.batches.firstIndex(where: { $0.id == issue.batchID }) {
            snapshot.batches[index].issueIDs.append(issue.id)
        }
        try writeValidated(snapshot, to: manifestURL)
    }

    public func commitTerminalBatch(
        batchID: UUID,
        generation: UUID,
        status: ImportBatchStatus
    ) throws {
        guard [.completed, .completedWithIssues, .cancelled, .failed].contains(status) else {
            throw InventoryRepositoryError.invalidBatchTransition
        }
        let lease = try directoryLock.acquire(exclusive: true)
        defer { lease.release() }
        var snapshot = try loadSnapshotUnlocked()
        guard let index = snapshot.batches.firstIndex(where: { $0.id == batchID }) else {
            throw InventoryRepositoryError.missingBatch
        }
        let current = snapshot.batches[index]
        guard current.generation == generation else { throw InventoryRepositoryError.staleGeneration }
        if current.status == status {
            guard current.terminalOutcome?.status == status else {
                throw InventoryRepositoryError.terminalBatchConflict
            }
            return
        }
        guard current.status == .importing else {
            throw InventoryRepositoryError.terminalBatchConflict
        }
        if current.cancellationRequestID != nil && status != .cancelled {
            throw InventoryRepositoryError.cancellationRequested
        }
        if status == .cancelled && current.cancellationRequestID == nil {
            throw InventoryRepositoryError.cancellationNotRequested
        }
        let materials = snapshot.materials.filter { $0.batchID == batchID }
        guard materials.count == current.requestedItemCount,
              materials.allSatisfy({ $0.transferStatus == .staged || $0.transferStatus == .failed || $0.transferStatus == .cancelled }) else {
            throw InventoryRepositoryError.invalidBatchTransition
        }
        let issues = snapshot.issues.filter { $0.batchID == batchID }
        let outcome = try TerminalBatchOutcome(
            status: status, batchID: batchID, generation: generation,
            requestedItemCount: current.requestedItemCount,
            cancellationRequestID: current.cancellationRequestID,
            materials: materials, issues: issues
        )
        snapshot.batches[index].status = status
        snapshot.batches[index].terminalOutcome = outcome
        try writeValidated(snapshot, to: manifestURL)
    }

    /// Reserves a batch for maintenance without waiting on a live importer.
    /// Lock order: batch-activity barrier (shared) -> per-batch activity lock (try only).
    /// The barrier is released before any staging recovery barrier or inventory lock is awaited.
    public func acquireBatchMaintenanceLease(batchID: UUID) throws -> InventoryBatchMaintenanceLease {
        let barrierLease = try batchActivityBarrierLock.acquire(exclusive: false)
        defer { barrierLease.release() }

        let activityLock = try batchActivityLock(for: batchID)
        guard let activityLease = try activityLock.tryAcquire(exclusive: true) else {
            throw InventoryRepositoryError.batchAlreadyActive
        }
        do {
            let inventoryLease = try directoryLock.acquire(exclusive: false)
            defer { inventoryLease.release() }
            let snapshot = try loadSnapshotUnlocked()
            guard let batch = snapshot.batches.first(where: { $0.id == batchID }) else {
                throw InventoryRepositoryError.missingBatch
            }
            // An importing manifest without a live activity lock is stale/interrupted state.
            // Reconciliation owns that transition; deletion must not silently rewrite it.
            guard batch.status != .importing else {
                throw InventoryRepositoryError.invalidBatchTransition
            }
            return InventoryBatchMaintenanceLease(
                lease: activityLease, batchID: batchID, generation: batch.generation
            )
        } catch {
            activityLease.release()
            throw error
        }
    }

    /// Commits only the manifest half of deletion. The caller must hold the matching
    /// maintenance lease and must perform physical cleanup through LocalStagingStore.
    public func removeMaterial(
        id: UUID,
        maintenanceLease: InventoryBatchMaintenanceLease
    ) throws -> RemovalResult {
        let lease = try directoryLock.acquire(exclusive: true)
        defer { lease.release() }
        var snapshot = try loadSnapshotUnlocked()
        guard let index = snapshot.materials.firstIndex(where: { $0.id == id }) else {
            throw InventoryRepositoryError.missingMaterial
        }
        let material = snapshot.materials[index]
        guard material.batchID == maintenanceLease.batchID else {
            throw InventoryRepositoryError.inconsistentReferences
        }
        guard let batchIndex = snapshot.batches.firstIndex(where: { $0.id == material.batchID }) else {
            throw InventoryRepositoryError.missingBatch
        }
        let batch = snapshot.batches[batchIndex]
        guard batch.generation == maintenanceLease.generation else {
            throw InventoryRepositoryError.staleGeneration
        }
        guard batch.status != .importing else {
            throw InventoryRepositoryError.invalidBatchTransition
        }
        snapshot.materials.remove(at: index)
        snapshot.batches[batchIndex].materialIDs.removeAll { $0 == id }

        // TerminalBatchOutcome is an immutable historical snapshot. Do not rebuild it
        // when the current material list is edited.
        let remainingReferences: Int
        if let objectID = material.stagedObjectID {
            remainingReferences = snapshot.materials.filter {
                $0.transferStatus == .staged && $0.stagedObjectID == objectID
            }.count
        } else {
            remainingReferences = 0
        }
        try writeValidated(snapshot, to: manifestURL)
        let disposition: StagedObjectRemovalDisposition
        if material.stagedObjectID == nil {
            disposition = .notApplicable
        } else if remainingReferences > 0 {
            disposition = .stillReferenced
        } else {
            disposition = .cleanupPending
        }
        return RemovalResult(
            removedMaterialID: id,
            stagedObjectID: material.stagedObjectID,
            remainingReferenceCount: remainingReferences,
            objectDisposition: disposition
        )
    }

    /// Compatibility manifest-only removal. It now reserves the batch against live import,
    /// but intentionally leaves staging cleanup to orphan recovery; new callers use ImportManager.
    @available(*, deprecated, message: "Use ImportManager.removeMaterial(id:) for coordinated object cleanup.")
    public func removeMaterial(id: UUID) throws -> RemovalResult {
        let snapshot = try loadSnapshot()
        guard let material = snapshot.materials.first(where: { $0.id == id }) else {
            throw InventoryRepositoryError.missingMaterial
        }
        let maintenanceLease = try acquireBatchMaintenanceLease(batchID: material.batchID)
        defer { maintenanceLease.release() }
        return try removeMaterial(id: id, maintenanceLease: maintenanceLease)
    }

    public func referencedStagedObjectIDs() throws -> Set<UUID> {
        let lease = try directoryLock.acquire(exclusive: false)
        defer { lease.release() }
        return Set(try loadSnapshotUnlocked().materials.compactMap { material in
            material.transferStatus == .staged ? material.stagedObjectID : nil
        })
    }

    public func recoverStagingStore(
        _ store: LocalStagingStore,
        minimumOrphanAge: TimeInterval = 24 * 60 * 60
    ) throws -> RecoverySummary {
        try store.recoverOrphanedObjects(
            referencedIDsProvider: { try referencedStagedObjectIDs() },
            minimumOrphanAge: minimumOrphanAge
        )
    }

    private func batchActivityLock(for batchID: UUID) throws -> POSIXDirectoryFileLock {
        try POSIXDirectoryFileLock(
            directoryHandle: directoryHandle,
            lockFileName: ".wqhd-batch-\(batchID.uuidString.lowercased()).lock",
            fileManager: fileManager
        )
    }

    /// Epoch 3 already contains immutable terminal summaries. Preserve their exact
    /// canonical bytes and fingerprints; absent report fields decode as notRequested.
    private static func migrateProtocolV3Snapshot(_ old: InventorySnapshot) throws -> InventorySnapshot {
        guard old.schemaVersion == InventorySnapshot.currentSchemaVersion,
              old.writerProtocolEpoch == 3 else {
            throw InventoryRepositoryError.unsupportedWriterProtocolEpoch(old.writerProtocolEpoch)
        }
        return InventorySnapshot(
            schemaVersion: old.schemaVersion,
            writerProtocolEpoch: InventorySnapshot.currentWriterProtocolEpoch,
            batches: old.batches,
            materials: old.materials,
            issues: old.issues
        )
    }

    private static func migrateProtocolV1Snapshot(_ old: InventorySnapshot) throws -> InventorySnapshot {
        guard old.schemaVersion == InventorySnapshot.currentSchemaVersion,
              (old.writerProtocolEpoch == 1 || old.writerProtocolEpoch == 2) else {
            throw InventoryRepositoryError.unsupportedWriterProtocolEpoch(old.writerProtocolEpoch)
        }
        var migratedIssues = old.issues
        var migratedBatches: [ImportBatchRecord] = []
        migratedBatches.reserveCapacity(old.batches.count)
        for original in old.batches {
            var batch = original
            if batch.status == .importing {
                let cancellationWasRequested = batch.cancellationRequestID != nil
                batch.status = cancellationWasRequested ? .cancelled : .interrupted
                let issue = ImportIssueRecord(
                    batchID: batch.id,
                    materialID: nil,
                    code: cancellationWasRequested ? "writer_protocol_migration_cancelled" : "writer_protocol_migration_interrupted",
                    stage: "MIGRATION",
                    message: cancellationWasRequested
                        ? "升级前已收到取消请求；旧任务已按取消状态隔离。"
                        : "旧写入协议下的导入任务已停止；任务被隔离为中断状态。",
                    retryable: !cancellationWasRequested
                )
                migratedIssues.append(issue)
                batch.issueIDs.append(issue.id)
            }
            migratedBatches.append(batch)
        }
        let batches = try addTerminalSummaries(
            to: migratedBatches, materials: old.materials, issues: migratedIssues
        )
        return InventorySnapshot(
            schemaVersion: InventorySnapshot.currentSchemaVersion,
            writerProtocolEpoch: InventorySnapshot.currentWriterProtocolEpoch,
            batches: batches,
            materials: old.materials,
            issues: migratedIssues
        )
    }

    private static func addTerminalSummaries(
        to source: [ImportBatchRecord],
        materials: [ImportedMaterialRecord],
        issues: [ImportIssueRecord]
    ) throws -> [ImportBatchRecord] {
        try source.map { original in
            var batch = original
            guard [.completed, .completedWithIssues, .cancelled, .failed].contains(batch.status) else {
                batch.terminalOutcome = nil
                return batch
            }
            if batch.status == .cancelled && batch.cancellationRequestID == nil {
                batch.cancellationRequestID = UUID()
            }
            let batchMaterials = materials.filter { $0.batchID == batch.id }
            let batchIssues = issues.filter { $0.batchID == batch.id }
            batch.terminalOutcome = try TerminalBatchOutcome(
                status: batch.status, batchID: batch.id, generation: batch.generation,
                requestedItemCount: batch.requestedItemCount,
                cancellationRequestID: batch.cancellationRequestID,
                materials: batchMaterials, issues: batchIssues
            )
            return batch
        }
    }

    private static func validate(_ material: ImportedMaterialRecord) throws {
        guard material.selectionIndex >= 0,
              material.createdAtMilliseconds >= 0,
              !material.safeDisplayName.isEmpty,
              material.safeDisplayName.unicodeScalars.count <= 256,
              material.byteCount >= 0,
              material.reportedByteCount.map({ $0 >= 0 }) ?? true else {
            throw InventoryRepositoryError.invalidMaterialRecord
        }
        if material.transferStatus == .staged {
            guard material.byteCount > 0,
                  let digest = material.sha256,
                  digest.count == 64,
                  digest.allSatisfy({ $0.isHexDigit }),
                  material.stagedObjectID != nil else {
                throw InventoryRepositoryError.invalidMaterialRecord
            }
        } else if material.stagedObjectID != nil {
            throw InventoryRepositoryError.invalidMaterialRecord
        }
        switch material.reportPersistenceState {
        case .pending:
            throw InventoryRepositoryError.invalidMaterialRecord
        case .persisted:
            guard material.transferStatus == .staged,
                  material.inspectionStatus == .ready || material.inspectionStatus == .unsupported,
                  let reference = material.reportReference,
                  reference.isStructurallyValid else {
                throw InventoryRepositoryError.invalidMaterialRecord
            }
        case .notRequested, .notProduced, .persistenceFailed:
            guard material.reportReference == nil else {
                throw InventoryRepositoryError.invalidMaterialRecord
            }
            if material.reportPersistenceState == .notProduced,
               material.inspectionStatus == .ready {
                throw InventoryRepositoryError.invalidMaterialRecord
            }
            if material.reportPersistenceState == .persistenceFailed {
                guard material.transferStatus == .staged,
                      material.inspectionStatus == .ready || material.inspectionStatus == .unsupported else {
                    throw InventoryRepositoryError.invalidMaterialRecord
                }
            }
        }
    }

    static func validateSnapshotForCleanupAudit(_ snapshot: InventorySnapshot) throws {
        try validate(snapshot)
    }

    private static func validate(_ snapshot: InventorySnapshot) throws {
        guard snapshot.schemaVersion == InventorySnapshot.currentSchemaVersion else {
            throw InventoryRepositoryError.unsupportedSchema(snapshot.schemaVersion)
        }
        guard snapshot.writerProtocolEpoch == InventorySnapshot.currentWriterProtocolEpoch else {
            throw InventoryRepositoryError.unsupportedWriterProtocolEpoch(snapshot.writerProtocolEpoch)
        }
        guard Set(snapshot.batches.map(\.generation)).count == snapshot.batches.count else {
            throw InventoryRepositoryError.inconsistentReferences
        }
        guard Set(snapshot.batches.map(\.id)).count == snapshot.batches.count else {
            throw InventoryRepositoryError.duplicateBatchID
        }
        guard Set(snapshot.materials.map(\.id)).count == snapshot.materials.count else {
            throw InventoryRepositoryError.duplicateMaterialID
        }
        guard Set(snapshot.issues.map(\.id)).count == snapshot.issues.count else {
            throw InventoryRepositoryError.duplicateIssueID
        }
        let batchIDs = Set(snapshot.batches.map(\.id))
        guard snapshot.materials.allSatisfy({ batchIDs.contains($0.batchID) }),
              snapshot.issues.allSatisfy({ batchIDs.contains($0.batchID) }) else {
            throw InventoryRepositoryError.missingBatch
        }
        for material in snapshot.materials { try validate(material) }
        guard snapshot.issues.allSatisfy({
            !$0.code.isEmpty && $0.code.utf8.count <= 128 &&
            !$0.stage.isEmpty && $0.stage.utf8.count <= 32 &&
            !$0.message.isEmpty && $0.message.unicodeScalars.count <= 512
        }) else { throw InventoryRepositoryError.invalidIssueRecord }
        let materialByID = Dictionary(uniqueKeysWithValues: snapshot.materials.map { ($0.id, $0) })
        let issueByID = Dictionary(uniqueKeysWithValues: snapshot.issues.map { ($0.id, $0) })
        for batch in snapshot.batches {
            let isTerminal = [.completed, .completedWithIssues, .cancelled, .failed].contains(batch.status)
            guard (isTerminal == (batch.terminalOutcome != nil)),
                  (batch.status != .cancelled || batch.cancellationRequestID != nil),
                  (batch.cancellationRequestID == nil || batch.status == .importing || batch.status == .cancelled),
                  batch.requestedItemCount >= 0, batch.createdAtMilliseconds >= 0,
                  Set(batch.materialIDs).count == batch.materialIDs.count,
                  Set(batch.issueIDs).count == batch.issueIDs.count,
                  batch.materialIDs.allSatisfy({ materialByID[$0]?.batchID == batch.id }),
                  batch.issueIDs.allSatisfy({ issueByID[$0]?.batchID == batch.id }) else {
                throw InventoryRepositoryError.inconsistentReferences
            }
        }
        guard snapshot.materials.allSatisfy({ material in
            snapshot.batches.first(where: { $0.id == material.batchID })?.materialIDs.contains(material.id) == true
        }), snapshot.issues.allSatisfy({ issue in
            snapshot.batches.first(where: { $0.id == issue.batchID })?.issueIDs.contains(issue.id) == true
        }) else {
            throw InventoryRepositoryError.inconsistentReferences
        }
        for batch in snapshot.batches where [.completed, .completedWithIssues, .cancelled, .failed].contains(batch.status) {
            guard let outcome = batch.terminalOutcome,
                  outcome.batchID == batch.id,
                  outcome.generation == batch.generation,
                  outcome.status == batch.status,
                  outcome.requestedItemCount == batch.requestedItemCount,
                  outcome.cancellationRequestID == batch.cancellationRequestID,
                  Set(outcome.materialIDs).count == outcome.materialIDs.count,
                  Set(outcome.issueIDs).count == outcome.issueIDs.count,
                  TerminalBatchOutcome.hasValidFingerprint(outcome) else {
                throw InventoryRepositoryError.terminalBatchConflict
            }
        }
    }


    private func manifestExists() throws -> Bool {
        var metadata = stat()
        let result = manifestURL.lastPathComponent.withCString {
            fstatat(directoryHandle.descriptor, $0, &metadata, AT_SYMLINK_NOFOLLOW)
        }
        if result < 0 {
            let failure = errno
            if failure == ENOENT { return false }
            throw POSIXDirectoryLockError.openFailed(failure)
        }
        guard (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw POSIXDirectoryLockError.lockFileNotRegular
        }
        try POSIXDirectoryFileLock.validateOwner(
            metadata.st_uid,
            expected: geteuid(),
            failure: .lockFileOwnerMismatch
        )
        guard metadata.st_nlink == 1 else { throw POSIXDirectoryLockError.lockFileHardLinked }
        return true
    }

    private func readManifestData() throws -> Data {
        guard try manifestExists() else { throw POSIXDirectoryLockError.openFailed(ENOENT) }
        let descriptor = manifestURL.lastPathComponent.withCString {
            openat(
                directoryHandle.descriptor,
                $0,
                O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
                mode_t(0)
            )
        }
        guard descriptor >= 0 else { throw POSIXDirectoryLockError.openFailed(errno) }
        defer { _ = close(descriptor) }

        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0 else {
            throw POSIXDirectoryLockError.openFailed(errno)
        }
        guard (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw POSIXDirectoryLockError.lockFileNotRegular
        }
        try POSIXDirectoryFileLock.validateOwner(
            metadata.st_uid,
            expected: geteuid(),
            failure: .lockFileOwnerMismatch
        )
        guard metadata.st_nlink == 1 else { throw POSIXDirectoryLockError.lockFileHardLinked }

        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                read(descriptor, bytes.baseAddress, bytes.count)
            }
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXDirectoryLockError.openFailed(errno)
            }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }

    /// Path-based partial cleanup is retained only while the display path still names
    /// the exact directory object held by the repository capability. If it does not,
    /// cleanup is skipped by callers' existing best-effort boundary; no other directory
    /// is enumerated or modified. Concurrent hostile namespace mutation remains outside
    /// the trusted-ancestor namespace contract.
    private func validateDirectoryPathIdentityForCleanup() throws {
        var held = stat()
        guard fstat(directoryHandle.descriptor, &held) == 0 else {
            throw POSIXDirectoryLockError.rootUnavailable(errno)
        }
        var named = stat()
        let pathResult = directoryURL.path.withCString { stat($0, &named) }
        guard pathResult == 0,
              (named.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              named.st_dev == held.st_dev,
              named.st_ino == held.st_ino else {
            throw POSIXDirectoryLockError.rootUnavailable(ESTALE)
        }
    }

    private func cleanupManifestPartials() throws {
        try validateDirectoryPathIdentityForCleanup()
        let entries = try fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil
        )
        let prefix = ".\(manifestURL.lastPathComponent)."
        let suffix = ".partial"
        for url in entries {
            let name = url.lastPathComponent
            guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { continue }
            let identifier = String(name.dropFirst(prefix.count).dropLast(suffix.count))
            guard let id = UUID(uuidString: identifier),
                  id.uuidString.lowercased() == identifier else {
                continue
            }
            try fileManager.removeItem(at: url)
        }
    }

    private func writeValidated(_ snapshot: InventorySnapshot, to url: URL) throws {
        try Self.validate(snapshot)
        var ordered = snapshot
        ordered.batches.sort {
            if $0.createdAtMilliseconds != $1.createdAtMilliseconds {
                return $0.createdAtMilliseconds < $1.createdAtMilliseconds
            }
            return $0.id.uuidString < $1.id.uuidString
        }
        ordered.materials.sort {
            if $0.createdAtMilliseconds != $1.createdAtMilliseconds {
                return $0.createdAtMilliseconds < $1.createdAtMilliseconds
            }
            if $0.batchID != $1.batchID {
                return $0.batchID.uuidString < $1.batchID.uuidString
            }
            return $0.selectionIndex < $1.selectionIndex
        }
        ordered.issues.sort { $0.id.uuidString < $1.id.uuidString }
        try write(ordered, to: url)
    }

    private func write(_ snapshot: InventorySnapshot, to url: URL) throws {
        // The caller holds the inventory-root exclusive lock; stale sibling partials
        // from a previous failed/crashed commit are safe to remove before a new write.
        try? cleanupManifestPartials()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(snapshot)
        if url.standardizedFileURL == manifestURL.standardizedFileURL {
            if let atomicCommitter = snapshotCommitter as? AtomicInventorySnapshotCommitter,
               try atomicCommitter.commit(
                    data,
                    directoryHandle: directoryHandle,
                    destinationName: manifestURL.lastPathComponent
               ) {
                return
            }
            // URL-only custom committers remain source-compatible, but cannot claim
            // protection against a concurrent root-path replacement.
            try validateDirectoryPathIdentityForCleanup()
        }
        try snapshotCommitter.commit(data, to: url)
    }
}
