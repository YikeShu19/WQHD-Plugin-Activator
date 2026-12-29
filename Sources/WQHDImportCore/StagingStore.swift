import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public protocol CoordinatedByteReader {
    func read(maxBytes: Int) throws -> Data?
}

public protocol DigestSession: AnyObject {
    func update(_ data: Data) throws
    func finalizeHexDigest() throws -> String
}

public protocol DigestFactory: Sendable {
    func makeSession() -> any DigestSession
}

public protocol StorageCapacityProvider: Sendable {
    func availableBytes() throws -> Int64?
}

/// Testable commit boundary for atomically publishing a completed staged object.
public protocol StagingObjectCommitter: Sendable {
    func moveItem(from sourceURL: URL, to destinationURL: URL) throws
}

private struct FileManagerStagingObjectCommitter: StagingObjectCommitter, @unchecked Sendable {
    let fileManager: FileManager
    func moveItem(from sourceURL: URL, to destinationURL: URL) throws {
        try fileManager.moveItem(at: sourceURL, to: destinationURL)
    }
}

public struct StagingReceipt: Sendable, Equatable, Codable {
    public let stagedObjectID: UUID
    public let byteCount: Int64
    public let sha256: String

    public init(stagedObjectID: UUID, byteCount: Int64, sha256: String) {
        self.stagedObjectID = stagedObjectID
        self.byteCount = byteCount
        self.sha256 = sha256
    }
}

public enum StagedObjectIntegrityError: Error, Equatable {
    case objectMissing
    case invalidExpectedByteCount
    case byteCountLimitExceeded(limit: Int64, actual: Int64)
    case byteCountMismatch(expected: Int64, actual: Int64)
    case digestMismatch
    case digestOutputInvalid
}

public enum StagingStoreError: Error, Equatable {
    case emptyInput
    case sourceLengthMismatch(expected: Int64, actual: Int64)
    case readerMadeNoProgress
    case cancelled
    case chunkExceedsRequestedMaximum
    case digestOutputInvalid
    case objectAlreadyExists
    case coordinationFailed(Int32)
    case invalidOrphanGracePeriod
    case unsafeObjectType
}

public struct RecoverySummary: Sendable, Equatable {
    public let removedPartialCount: Int
    public let removedOrphanCount: Int
}

public enum StagingObjectRemovalResult: Sendable, Equatable {
    case deleted
    case alreadyAbsent
    case stillReferenced
}

/// Narrow syscall seam for deterministic cleanup-failure tests.
struct StagingObjectRemovalSyscalls: @unchecked Sendable {
    var unlinkAtCall: (Int32, UnsafePointer<CChar>, Int32) -> POSIXDirectoryLockSyscallResult

    static let live = StagingObjectRemovalSyscalls { directory, name, flags in
        .capture { unlinkat(directory, name, flags) }
    }
}

/// Holds the staging recovery barrier from object creation through manifest publication.
/// Do not suspend or await while this transaction is held.
public final class StagingImportTransaction: @unchecked Sendable {
    private let lease: POSIXFileLockLease

    fileprivate init(lease: POSIXFileLockLease) {
        self.lease = lease
    }

    public func release() {
        lease.release()
    }
}

#if canImport(CryptoKit)
import CryptoKit

public struct SHA256DigestFactory: DigestFactory {
    public init() {}
    public func makeSession() -> any DigestSession { SHA256DigestSession() }
}

private final class SHA256DigestSession: DigestSession {
    private var hasher = SHA256()

    func update(_ data: Data) throws {
        hasher.update(data: data)
    }

    func finalizeHexDigest() throws -> String {
        hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
#endif

public final class LocalStagingStore: @unchecked Sendable {
    /// Sibling directory reserved for immutable inspection-report objects.
    public var reportsRootURL: URL { rootURL.appendingPathComponent("reports", isDirectory: true) }
    /// Report payloads use the same SHA-256 implementation as staged source objects.
    public var reportDigestFactory: any DigestFactory { digestFactory }
    private let rootURL: URL
    private let temporaryURL: URL
    private let objectsURL: URL
    private let capacityProvider: any StorageCapacityProvider
    private let digestFactory: any DigestFactory
    private let fileManager: FileManager
    private let objectCommitter: any StagingObjectCommitter
    private let rootDirectoryHandle: POSIXDirectoryHandle
    private let temporaryDirectoryHandle: POSIXDirectoryHandle
    private let objectsDirectoryHandle: POSIXDirectoryHandle
    private let rootLock: POSIXDirectoryFileLock
    private let recoveryBarrierLock: POSIXDirectoryFileLock
    private let removalSyscalls: StagingObjectRemovalSyscalls

    public convenience init(
        rootURL: URL,
        capacityProvider: any StorageCapacityProvider,
        digestFactory: any DigestFactory,
        fileManager: FileManager = .default,
        objectCommitter: (any StagingObjectCommitter)? = nil
    ) throws {
        try self.init(
            rootURL: rootURL,
            capacityProvider: capacityProvider,
            digestFactory: digestFactory,
            fileManager: fileManager,
            objectCommitter: objectCommitter,
            removalSyscalls: .live
        )
    }

    init(
        rootURL: URL,
        capacityProvider: any StorageCapacityProvider,
        digestFactory: any DigestFactory,
        fileManager: FileManager = .default,
        objectCommitter: (any StagingObjectCommitter)? = nil,
        removalSyscalls: StagingObjectRemovalSyscalls
    ) throws {
        self.rootURL = rootURL
        self.temporaryURL = rootURL.appendingPathComponent("tmp", isDirectory: true)
        self.objectsURL = rootURL.appendingPathComponent("objects", isDirectory: true)
        self.capacityProvider = capacityProvider
        self.digestFactory = digestFactory
        self.fileManager = fileManager
        self.objectCommitter = objectCommitter ?? FileManagerStagingObjectCommitter(fileManager: fileManager)
        self.removalSyscalls = removalSyscalls
        try fileManager.createDirectory(at: temporaryURL, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: objectsURL, withIntermediateDirectories: true)
        let directoryHandle = try POSIXDirectoryHandle(rootURL: rootURL)
        self.rootDirectoryHandle = directoryHandle
        self.temporaryDirectoryHandle = try POSIXDirectoryHandle(
            parentDirectoryHandle: directoryHandle,
            childName: "tmp"
        )
        self.objectsDirectoryHandle = try POSIXDirectoryHandle(
            parentDirectoryHandle: directoryHandle,
            childName: "objects"
        )
        self.rootLock = try POSIXDirectoryFileLock(
            directoryHandle: directoryHandle,
            lockFileName: ".wqhd-staging.lock",
            fileManager: fileManager
        )
        self.recoveryBarrierLock = try POSIXDirectoryFileLock(
            directoryHandle: directoryHandle,
            lockFileName: ".wqhd-recovery-barrier.lock",
            fileManager: fileManager
        )
        try validateRootPathIdentity()
    }

    public func stage(
        from reader: any CoordinatedByteReader,
        expectedSourceBytes: Int64?,
        policy: ImportPolicy,
        budget: inout BatchBudget,
        cancellation: ImportCancellation? = nil
    ) throws -> StagingReceipt {
        try policy.validate()
        let recoveryLease = try acquireRecoveryBarrier(exclusive: false)
        defer { recoveryLease.release() }
        let rootLease = try acquireRootLock(exclusive: true)
        defer { rootLease.release() }
        try validateRootPathIdentity()
        var handle: FileHandle?
        let temporaryID = UUID()
        let partialURL = temporaryURL.appendingPathComponent(temporaryID.uuidString.lowercased() + ".partial")
        let stagedID = UUID()
        let finalURL = objectsURL.appendingPathComponent(stagedID.uuidString.lowercased())
        var committed = false
        var itemStarted = false
        var totalBytes: Int64 = 0
        let digest = digestFactory.makeSession()

        do {
            if let expectedSourceBytes {
                guard expectedSourceBytes >= 0 else { throw ImportBudgetError.invalidByteCount }
                guard expectedSourceBytes <= policy.maxSingleItemBytes else {
                    throw ImportBudgetError.singleItemLimitExceeded
                }
            }
            if let expectedSourceBytes, expectedSourceBytes > 0 {
                try StorageCapacityGate.validate(
                    availableBytes: try capacityProvider.availableBytes(),
                    expectedWriteBytes: expectedSourceBytes,
                    reserveBytes: policy.minimumFreeSpaceReserveBytes
                )
            }
            try budget.beginItem()
            itemStarted = true
            #if os(iOS)
            let fileAttributes: [FileAttributeKey: Any] = [
                .protectionKey: FileProtectionType.complete,
                .posixPermissions: 0o600
            ]
            #else
            let fileAttributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            #endif
            guard fileManager.createFile(atPath: partialURL.path, contents: nil, attributes: fileAttributes) else {
                throw CocoaError(.fileWriteUnknown)
            }
            handle = try FileHandle(forWritingTo: partialURL)

            while true {
                if cancellation?.isCancelled == true { throw StagingStoreError.cancelled }
                guard let chunk = try reader.read(maxBytes: policy.copyChunkBytes) else { break }
                if chunk.isEmpty { throw StagingStoreError.readerMadeNoProgress }
                guard chunk.count <= policy.copyChunkBytes else {
                    throw StagingStoreError.chunkExceedsRequestedMaximum
                }
                let count = Int64(chunk.count)
                try budget.consume(count)
                if cancellation?.isCancelled == true { throw StagingStoreError.cancelled }
                let available = try capacityProvider.availableBytes()
                try StorageCapacityGate.validate(
                    availableBytes: available,
                    expectedWriteBytes: count,
                    reserveBytes: policy.minimumFreeSpaceReserveBytes
                )
                guard let handle else { throw CocoaError(.fileWriteUnknown) }
                try handle.write(contentsOf: chunk)
                try digest.update(chunk)
                let sum = totalBytes.addingReportingOverflow(count)
                guard !sum.overflow else { throw ImportBudgetError.arithmeticOverflow }
                totalBytes = sum.partialValue
            }

            if cancellation?.isCancelled == true { throw StagingStoreError.cancelled }
            guard totalBytes > 0 else { throw StagingStoreError.emptyInput }
            if let expectedSourceBytes, expectedSourceBytes != totalBytes {
                throw StagingStoreError.sourceLengthMismatch(expected: expectedSourceBytes, actual: totalBytes)
            }
            let hex = try digest.finalizeHexDigest().lowercased()
            guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else {
                throw StagingStoreError.digestOutputInvalid
            }
            try handle?.synchronize()
            try handle?.close()
            handle = nil

            // Recheck after the potentially long copy before resolving either display path.
            try validateRootPathIdentity()
            guard !fileManager.fileExists(atPath: finalURL.path) else {
                throw StagingStoreError.objectAlreadyExists
            }
            // Both directories are children of the same root volume. The final name is an opaque UUID.
            try objectCommitter.moveItem(from: partialURL, to: finalURL)
            try validateRootPathIdentity()
            committed = true
            try budget.finishItem()
            itemStarted = false
            return StagingReceipt(stagedObjectID: stagedID, byteCount: totalBytes, sha256: hex)
        } catch {
            try? handle?.close()
            // Never clean up through a path that now names a different directory object.
            // A concurrent hostile rename remains outside the trusted-ancestor namespace
            // contract; this detects a completed rename/replacement.
            if (try? validateRootPathIdentity()) != nil {
                if committed { try? fileManager.removeItem(at: finalURL) }
                else { try? fileManager.removeItem(at: partialURL) }
            }
            if itemStarted { budget.abortCurrentItem() }
            throw error
        }
    }

    public func withReadOnlyData<Result>(
        objectID: UUID,
        body: (Data) throws -> Result
    ) throws -> Result {
        let rootLease = try acquireRootLock(exclusive: false)
        defer { rootLease.release() }
        try validateRootPathIdentity()
        let data = try readObjectData(
            objectID: objectID,
            expectedByteCount: nil,
            cancellationCheck: { false },
            digest: nil
        )
        return try body(data)
    }

    public func withVerifiedReadOnlyData<Result>(
        objectID: UUID,
        expectedByteCount: Int64,
        expectedSHA256: String,
        cancellationCheck: () -> Bool = { false },
        body: (Data) throws -> Result
    ) throws -> Result {
        guard expectedByteCount >= 0 else {
            throw StagedObjectIntegrityError.invalidExpectedByteCount
        }
        guard expectedByteCount <= ImportPolicy.p1MaximumSingleItemBytes else {
            throw StagedObjectIntegrityError.byteCountLimitExceeded(
                limit: ImportPolicy.p1MaximumSingleItemBytes,
                actual: expectedByteCount
            )
        }
        let rootLease = try rootLock.acquire(exclusive: false)
        defer { rootLease.release() }
        try validateRootPathIdentity()
        let digest = digestFactory.makeSession()
        let data = try readObjectData(
            objectID: objectID,
            expectedByteCount: expectedByteCount,
            cancellationCheck: cancellationCheck,
            digest: digest
        )
        let actualDigest = try digest.finalizeHexDigest().lowercased()
        guard actualDigest.count == 64, actualDigest.allSatisfy({ $0.isHexDigit }) else {
            throw StagedObjectIntegrityError.digestOutputInvalid
        }
        guard actualDigest == expectedSHA256.lowercased() else {
            throw StagedObjectIntegrityError.digestMismatch
        }
        return try body(data)
    }

    /// Removes an object only after taking the exclusive recovery barrier and reading
    /// the current manifest references inside that barrier. Lock order is:
    /// recovery barrier -> inventory reference read -> staging root lock.
    public func removeIfUnreferenced(
        objectID: UUID,
        referencedIDsProvider: () throws -> Set<UUID>
    ) throws -> StagingObjectRemovalResult {
        let recoveryLease = try acquireRecoveryBarrier(exclusive: true)
        defer { recoveryLease.release() }

        let referencedIDs = try referencedIDsProvider()
        guard !referencedIDs.contains(objectID) else { return .stillReferenced }

        let rootLease = try acquireRootLock(exclusive: true)
        defer { rootLease.release() }
        try validateRootPathIdentity()

        let name = objectID.uuidString.lowercased()
        var namedMetadata = stat()
        let statResult = name.withCString {
            fstatat(objectsDirectoryHandle.descriptor, $0, &namedMetadata, AT_SYMLINK_NOFOLLOW)
        }
        guard statResult == 0 else {
            let code = errno
            if code == ENOENT { return .alreadyAbsent }
            throw StagingStoreError.coordinationFailed(code)
        }
        guard (namedMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw StagingStoreError.unsafeObjectType
        }

        // Pin the exact regular file without following a substituted symlink. O_NONBLOCK
        // ensures a hostile FIFO cannot stall this validation path.
        let descriptor = name.withCString {
            openat(
                objectsDirectoryHandle.descriptor,
                $0,
                O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW,
                mode_t(0)
            )
        }
        guard descriptor >= 0 else {
            let code = errno
            if code == ENOENT { return .alreadyAbsent }
            throw StagingStoreError.coordinationFailed(code)
        }
        defer { _ = close(descriptor) }

        var openedMetadata = stat()
        guard fstat(descriptor, &openedMetadata) == 0 else {
            throw StagingStoreError.coordinationFailed(errno)
        }
        guard (openedMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw StagingStoreError.unsafeObjectType
        }
        guard openedMetadata.st_dev == namedMetadata.st_dev,
              openedMetadata.st_ino == namedMetadata.st_ino else {
            throw StagingStoreError.coordinationFailed(ESTALE)
        }

        let unlinkResult = name.withCString {
            removalSyscalls.unlinkAtCall(objectsDirectoryHandle.descriptor, $0, 0)
        }
        guard unlinkResult.returnValue == 0 else {
            let code = unlinkResult.errorCode
            if code == ENOENT { return .alreadyAbsent }
            throw StagingStoreError.coordinationFailed(code)
        }
        return .deleted
    }

    /// Legacy low-level deletion. New product flows must use removeIfUnreferenced.
    @available(*, deprecated, message: "Use removeIfUnreferenced(objectID:referencedIDsProvider:).")
    public func remove(objectID: UUID) throws {
        let rootLease = try rootLock.acquire(exclusive: true)
        defer { rootLease.release() }
        try validateRootPathIdentity()
        let url = objectURL(objectID)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    /// Acquires a shared recovery barrier for one stage/inspect/manifest-commit transaction.
    /// The caller must release it after manifest-reference publication succeeds. This barrier
/// provides ordering, not a cross-resource atomic commit or fsync/power-loss guarantee.
    public func beginImportTransaction() throws -> StagingImportTransaction {
        StagingImportTransaction(lease: try acquireRecoveryBarrier(exclusive: false))
    }

    /// Compatibility entry point for callers that already captured the reference set.
    /// ImportManager and repository recovery should use the provider overload so the
    /// manifest is read only after the exclusive recovery barrier has been acquired.
    @available(*, deprecated, message: "Use referencedIDsProvider: to read the manifest after acquiring the recovery barrier.")
    public func recoverOrphanedObjects(
        referencedIDs: Set<UUID>,
        minimumOrphanAge: TimeInterval = 24 * 60 * 60
    ) throws -> RecoverySummary {
        try recoverOrphanedObjects(
            referencedIDsProvider: { referencedIDs },
            minimumOrphanAge: minimumOrphanAge
        )
    }

    /// Serializes recovery against every active import transaction. The reference set
    /// is deliberately loaded after acquiring the exclusive barrier, preventing a stale
    /// pre-transaction manifest read from deleting an object committed while recovery waited.
    public func recoverOrphanedObjects(
        referencedIDsProvider: () throws -> Set<UUID>,
        minimumOrphanAge: TimeInterval = 24 * 60 * 60
    ) throws -> RecoverySummary {
        try recoverOrphanedObjects(
            referencedIDsProvider: referencedIDsProvider,
            minimumOrphanAge: minimumOrphanAge,
            attributesProvider: { try fileManager.attributesOfItem(atPath: $0) }
        )
    }

    /// Internal injection seam for deterministic recovery-metadata tests.
    func recoverOrphanedObjects(
        referencedIDsProvider: () throws -> Set<UUID>,
        minimumOrphanAge: TimeInterval,
        attributesProvider: (String) throws -> [FileAttributeKey: Any]
    ) throws -> RecoverySummary {
        guard minimumOrphanAge.isFinite, minimumOrphanAge >= 0 else {
            throw StagingStoreError.invalidOrphanGracePeriod
        }
        let recoveryLease = try acquireRecoveryBarrier(exclusive: true)
        defer { recoveryLease.release() }
        let referencedIDs = try referencedIDsProvider()
        let rootLease = try acquireRootLock(exclusive: true)
        defer { rootLease.release() }
        try validateRootPathIdentity()
        let partials = try fileManager.contentsOfDirectory(at: temporaryURL, includingPropertiesForKeys: nil)
        var removedPartial = 0
        for url in partials {
            let name = url.lastPathComponent
            guard name.hasSuffix(".partial") else { continue }
            let identifier = String(name.dropLast(".partial".count))
            guard let id = UUID(uuidString: identifier),
                  id.uuidString.lowercased() == identifier else {
                // Only remove partials created by this store's UUID naming scheme.
                continue
            }
            try validateRootPathIdentity()
            try fileManager.removeItem(at: url)
            removedPartial += 1
        }

        let objects = try fileManager.contentsOfDirectory(at: objectsURL, includingPropertiesForKeys: nil)
        let recoveryTime = Date()
        var removedOrphans = 0
        for url in objects {
            let name = url.lastPathComponent
            guard let id = UUID(uuidString: name),
                  id.uuidString.lowercased() == name else {
                // Non-canonical names cannot be addressed by objectURL(_:); remove them as invalid store entries.
                try validateRootPathIdentity()
                try fileManager.removeItem(at: url)
                removedOrphans += 1
                continue
            }
            if !referencedIDs.contains(id) {
                let attributes = try attributesProvider(url.path)
                guard let modifiedAt = attributes[.modificationDate] as? Date else {
                    // Missing metadata is not proof that the object is old enough to delete.
                    continue
                }
                guard recoveryTime.timeIntervalSince(modifiedAt) >= minimumOrphanAge else {
                    continue
                }
                try validateRootPathIdentity()
                try fileManager.removeItem(at: url)
                removedOrphans += 1
            }
        }
        return RecoverySummary(removedPartialCount: removedPartial, removedOrphanCount: removedOrphans)
    }

    /// Path-based staging operations are allowed only while rootURL still resolves to
    /// the directory object pinned by the shared lock handle. This detects a completed
    /// rename/replacement but does not eliminate a concurrent namespace TOCTOU, which
    /// remains outside the trusted-ancestor namespace contract.
    private func validateRootPathIdentity() throws {
        try validateDirectoryPathIdentity(rootURL, handle: rootDirectoryHandle)
        try validateDirectoryPathIdentity(temporaryURL, handle: temporaryDirectoryHandle)
        try validateDirectoryPathIdentity(objectsURL, handle: objectsDirectoryHandle)
    }

    /// Rejects completed replacement of a pinned staging directory before any path-based
    /// operation. This narrows stale-path exposure but does not eliminate a concurrent
    /// rename between stat and the subsequent FileManager operation.
    private func validateDirectoryPathIdentity(
        _ url: URL,
        handle: POSIXDirectoryHandle
    ) throws {
        var held = stat()
        guard fstat(handle.descriptor, &held) == 0 else {
            throw StagingStoreError.coordinationFailed(errno)
        }
        // lstat rejects a symlink substituted at the pinned directory's final path
        // component. stat would follow that symlink and could report the original inode,
        // incorrectly treating the substituted namespace entry as unchanged.
        var named = stat()
        let result = url.path.withCString { lstat($0, &named) }
        guard result == 0 else {
            throw StagingStoreError.coordinationFailed(errno)
        }
        guard (named.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              named.st_dev == held.st_dev,
              named.st_ino == held.st_ino else {
            throw StagingStoreError.coordinationFailed(ESTALE)
        }
    }

    private func acquireRecoveryBarrier(exclusive: Bool) throws -> POSIXFileLockLease {
        do {
            return try recoveryBarrierLock.acquire(exclusive: exclusive)
        } catch POSIXDirectoryLockError.openFailed(let code) {
            throw StagingStoreError.coordinationFailed(code)
        } catch POSIXDirectoryLockError.lockFailed(let code) {
            throw StagingStoreError.coordinationFailed(code)
        }
    }

    private func acquireRootLock(exclusive: Bool) throws -> POSIXFileLockLease {
        do {
            return try rootLock.acquire(exclusive: exclusive)
        } catch POSIXDirectoryLockError.openFailed(let code) {
            throw StagingStoreError.coordinationFailed(code)
        } catch POSIXDirectoryLockError.lockFailed(let code) {
            throw StagingStoreError.coordinationFailed(code)
        }
    }

    /// Reads an object through the pinned objects directory descriptor. The entry is
    /// opened without following symlinks, then all bytes are read from that same fd;
    /// replacing the directory entry after open cannot redirect this read.
    private func readObjectData(
        objectID: UUID,
        expectedByteCount: Int64?,
        cancellationCheck: () -> Bool,
        digest: (any DigestSession)?
    ) throws -> Data {
        let maximumBytes = ImportPolicy.p1MaximumSingleItemBytes
        if let expectedByteCount {
            guard expectedByteCount >= 0 else {
                throw StagedObjectIntegrityError.invalidExpectedByteCount
            }
            guard expectedByteCount <= maximumBytes else {
                throw StagedObjectIntegrityError.byteCountLimitExceeded(
                    limit: maximumBytes, actual: expectedByteCount
                )
            }
        }
        if cancellationCheck() { throw StagingStoreError.cancelled }

        let name = objectID.uuidString.lowercased()
        let descriptor = name.withCString {
            openat(objectsDirectoryHandle.descriptor, $0, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, mode_t(0))
        }
        guard descriptor >= 0 else {
            let code = errno
            if code == ENOENT { throw StagedObjectIntegrityError.objectMissing }
            throw StagingStoreError.coordinationFailed(code)
        }
        defer { _ = close(descriptor) }

        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0 else {
            throw StagingStoreError.coordinationFailed(errno)
        }
        guard (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw StagingStoreError.coordinationFailed(EINVAL)
        }
        guard metadata.st_size >= 0 else {
            throw StagedObjectIntegrityError.invalidExpectedByteCount
        }
        let initialSize = Int64(metadata.st_size)
        guard initialSize <= maximumBytes else {
            throw StagedObjectIntegrityError.byteCountLimitExceeded(
                limit: maximumBytes, actual: initialSize
            )
        }
        if let expectedByteCount, initialSize != expectedByteCount {
            throw StagedObjectIntegrityError.byteCountMismatch(
                expected: expectedByteCount, actual: initialSize
            )
        }

        var data = Data()
        data.reserveCapacity(Int(initialSize))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var totalBytes: Int64 = 0
        while true {
            if cancellationCheck() { throw StagingStoreError.cancelled }
            let count = buffer.withUnsafeMutableBytes {
                read(descriptor, $0.baseAddress, $0.count)
            }
            if count == 0 { break }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                throw StagingStoreError.coordinationFailed(code)
            }
            let chunkCount = Int64(count)
            let sum = totalBytes.addingReportingOverflow(chunkCount)
            guard !sum.overflow else {
                throw StagedObjectIntegrityError.byteCountLimitExceeded(
                    limit: maximumBytes, actual: Int64.max
                )
            }
            guard sum.partialValue <= maximumBytes else {
                throw StagedObjectIntegrityError.byteCountLimitExceeded(
                    limit: maximumBytes, actual: sum.partialValue
                )
            }
            if let expectedByteCount, sum.partialValue > expectedByteCount {
                throw StagedObjectIntegrityError.byteCountMismatch(
                    expected: expectedByteCount, actual: sum.partialValue
                )
            }
            let chunk = Data(buffer.prefix(Int(count)))
            data.append(chunk)
            try digest?.update(chunk)
            totalBytes = sum.partialValue
        }
        if cancellationCheck() { throw StagingStoreError.cancelled }
        if let expectedByteCount, totalBytes != expectedByteCount {
            throw StagedObjectIntegrityError.byteCountMismatch(
                expected: expectedByteCount, actual: totalBytes
            )
        }
        return data
    }

    private func objectURL(_ id: UUID) -> URL {
        objectsURL.appendingPathComponent(id.uuidString.lowercased())
    }
}
