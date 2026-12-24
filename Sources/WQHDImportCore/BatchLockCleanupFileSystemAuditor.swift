import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum BatchLockCleanupFileSystemAuditFailure: String, Error, Sendable, Codable, Equatable {
    case rootUnavailable
    case manifestMissing
    case manifestOpenFailed
    case manifestNotRegular
    case manifestHardLinked
    case manifestIdentityChanged
    case manifestTooLarge
    case manifestReadFailed
    case manifestInvalid
    case directoryEnumerationFailed
    case directoryEntryLimitExceeded
    case lockEntryInspectionFailed
    case lockEntryNotRegular
    case lockEntryHardLinked
}

public struct BatchLockCleanupFileSystemAuditResult: Sendable, Equatable {
    public let plan: BatchLockCleanupPlan
    public let failure: BatchLockCleanupFileSystemAuditFailure?

    public init(plan: BatchLockCleanupPlan, failure: BatchLockCleanupFileSystemAuditFailure?) {
        self.plan = plan
        self.failure = failure
    }
}

/// Read-only filesystem sampler. It never creates locks, acquires locks, changes metadata,
/// writes files, or removes entries. A successful result is still only a static plan:
/// writer quiescence and lock activity are deliberately not inferred.
public enum BatchLockCleanupFileSystemAuditor {
    struct FileSystemOperations {
        let openRoot: (URL) -> Int32
        let readDirectory: (Int32) throws -> [String]
        static var live: FileSystemOperations {
            FileSystemOperations(
                openRoot: { openDirectoryWithoutSymlinkComponents($0) },
                readDirectory: { try readDirectoryEntryNames(from: $0) }
            )
        }
    }

    public static let manifestFileName = "inventory-v1.json"
    public static let defaultMaximumManifestBytes = 8 * 1024 * 1024
    public static let maximumDirectoryEntries = 100_000

    public static func inspect(
        directoryURL: URL,
        maximumManifestBytes: Int = defaultMaximumManifestBytes
    ) -> BatchLockCleanupFileSystemAuditResult {
        inspect(directoryURL: directoryURL, maximumManifestBytes: maximumManifestBytes, operations: .live)
    }

    static func inspect(
        directoryURL: URL,
        maximumManifestBytes: Int = defaultMaximumManifestBytes,
        operations: FileSystemOperations
    ) -> BatchLockCleanupFileSystemAuditResult {
        guard maximumManifestBytes > 0 else {
            return blocked(.manifestTooLarge, directoryEntryNames: [])
        }

        let rootDescriptor = operations.openRoot(directoryURL)
        guard rootDescriptor >= 0 else {
            return blocked(.rootUnavailable, directoryEntryNames: [])
        }
        defer { _ = close(rootDescriptor) }

        let directoryNames: [String]
        do {
            directoryNames = try operations.readDirectory(rootDescriptor)
        } catch let failure as BatchLockCleanupFileSystemAuditFailure {
            return blocked(failure, directoryEntryNames: [])
        } catch {
            return blocked(.directoryEnumerationFailed, directoryEntryNames: [])
        }

        do {
            try validateLockLikeEntries(directoryNames, in: rootDescriptor)
        } catch let failure as BatchLockCleanupFileSystemAuditFailure {
            return blocked(failure, directoryEntryNames: directoryNames)
        } catch {
            return blocked(.lockEntryInspectionFailed, directoryEntryNames: directoryNames)
        }

        var manifestEntryMetadata = stat()
        let manifestEntryStatus = manifestFileName.withCString { name in
            fstatat(rootDescriptor, name, &manifestEntryMetadata, AT_SYMLINK_NOFOLLOW)
        }
        guard manifestEntryStatus == 0 else {
            if errno == ENOENT {
                return blocked(.manifestMissing, directoryEntryNames: directoryNames)
            }
            return blocked(.manifestOpenFailed, directoryEntryNames: directoryNames)
        }
        guard (manifestEntryMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            return blocked(.manifestNotRegular, directoryEntryNames: directoryNames)
        }
        guard manifestEntryMetadata.st_nlink == 1 else {
            return blocked(.manifestHardLinked, directoryEntryNames: directoryNames)
        }

        // O_NONBLOCK prevents a raced replacement with a FIFO from hanging the audit.
        // It has no blocking effect on a regular file.
        let manifestDescriptor = manifestFileName.withCString { name in
            openat(rootDescriptor, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        }
        guard manifestDescriptor >= 0 else {
            if errno == ENOENT {
                return blocked(.manifestMissing, directoryEntryNames: directoryNames)
            }
            return blocked(.manifestOpenFailed, directoryEntryNames: directoryNames)
        }
        defer { _ = close(manifestDescriptor) }

        var metadata = stat()
        guard fstat(manifestDescriptor, &metadata) == 0 else {
            return blocked(.manifestReadFailed, directoryEntryNames: directoryNames)
        }
        guard (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            return blocked(.manifestNotRegular, directoryEntryNames: directoryNames)
        }
        guard metadata.st_nlink == 1 else {
            return blocked(.manifestHardLinked, directoryEntryNames: directoryNames)
        }
        guard hasSameFileIdentity(preflight: manifestEntryMetadata, opened: metadata) else {
            return blocked(.manifestIdentityChanged, directoryEntryNames: directoryNames)
        }
        guard metadata.st_size >= 0,
              metadata.st_size <= off_t(maximumManifestBytes) else {
            return blocked(.manifestTooLarge, directoryEntryNames: directoryNames)
        }

        let manifestData: Data
        do {
            manifestData = try readAll(
                from: manifestDescriptor,
                maximumBytes: maximumManifestBytes
            )
        } catch let failure as BatchLockCleanupFileSystemAuditFailure {
            return blocked(failure, directoryEntryNames: directoryNames)
        } catch {
            return blocked(.manifestReadFailed, directoryEntryNames: directoryNames)
        }

        let snapshot: InventorySnapshot
        do {
            snapshot = try JSONDecoder().decode(InventorySnapshot.self, from: manifestData)
        } catch {
            return blocked(.manifestInvalid, directoryEntryNames: directoryNames)
        }

        let plan = BatchLockCleanupPlanBuilder.build(
            snapshot: snapshot,
            directoryEntryNames: directoryNames
        )
        return BatchLockCleanupFileSystemAuditResult(plan: plan, failure: nil)
    }

    private static func blocked(
        _ failure: BatchLockCleanupFileSystemAuditFailure,
        directoryEntryNames: [String]
    ) -> BatchLockCleanupFileSystemAuditResult {
        let unavailableReason: BatchLockCleanupManifestUnavailableReason
        switch failure {
        case .manifestMissing:
            unavailableReason = .missing
        case .manifestInvalid:
            unavailableReason = .invalid
        default:
            unavailableReason = .unreadable
        }
        let plan = BatchLockCleanupPlanBuilder.build(
            snapshot: nil,
            unavailableReason: unavailableReason,
            directoryEntryNames: directoryEntryNames
        )
        return BatchLockCleanupFileSystemAuditResult(plan: plan, failure: failure)
    }


    static func hasSameFileIdentity(preflight: stat, opened: stat) -> Bool {
        preflight.st_dev == opened.st_dev
            && preflight.st_ino == opened.st_ino
            && (preflight.st_mode & mode_t(S_IFMT)) == (opened.st_mode & mode_t(S_IFMT))
            && preflight.st_nlink == opened.st_nlink
    }

    private static func openDirectoryWithoutSymlinkComponents(_ directoryURL: URL) -> Int32 {
        let path = directoryURL.path
        guard path.hasPrefix("/"), !path.contains("\0") else { return -1 }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains(where: { $0 == "." || $0 == ".." }) else { return -1 }

        var descriptor = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return -1 }

        for component in components {
            let nextDescriptor = component.withCString { name in
                openat(descriptor, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            }
            _ = close(descriptor)
            guard nextDescriptor >= 0 else { return -1 }
            descriptor = nextDescriptor
        }
        return descriptor
    }

    private static func validateLockLikeEntries(_ names: [String], in descriptor: Int32) throws {
        for name in names where name.hasPrefix(".wqhd-batch-") {
            var metadata = stat()
            let result = name.withCString { entryName in
                fstatat(descriptor, entryName, &metadata, AT_SYMLINK_NOFOLLOW)
            }
            guard result == 0 else {
                throw BatchLockCleanupFileSystemAuditFailure.lockEntryInspectionFailed
            }
            guard (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
                throw BatchLockCleanupFileSystemAuditFailure.lockEntryNotRegular
            }
            guard metadata.st_nlink == 1 else {
                throw BatchLockCleanupFileSystemAuditFailure.lockEntryHardLinked
            }
        }
    }

    private static func readDirectoryEntryNames(from descriptor: Int32) throws -> [String] {
        let duplicateDescriptor = dup(descriptor)
        guard duplicateDescriptor >= 0 else {
            throw BatchLockCleanupFileSystemAuditFailure.directoryEnumerationFailed
        }
        guard let directory = fdopendir(duplicateDescriptor) else {
            _ = close(duplicateDescriptor)
            throw BatchLockCleanupFileSystemAuditFailure.directoryEnumerationFailed
        }
        defer { _ = closedir(directory) }

        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                if errno != 0 {
                    throw BatchLockCleanupFileSystemAuditFailure.directoryEnumerationFailed
                }
                break
            }
            let name = withUnsafePointer(to: entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            names.append(name)
            guard names.count <= maximumDirectoryEntries else {
                throw BatchLockCleanupFileSystemAuditFailure.directoryEntryLimitExceeded
            }
        }
        return names
    }

    private static func readAll(from descriptor: Int32, maximumBytes: Int) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                read(descriptor, bytes.baseAddress, bytes.count)
            }
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw BatchLockCleanupFileSystemAuditFailure.manifestReadFailed
            }
            guard data.count <= maximumBytes - count else {
                throw BatchLockCleanupFileSystemAuditFailure.manifestTooLarge
            }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}
