import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum POSIXDirectoryLockError: Error, Equatable {
    case openFailed(Int32)
    case lockFailed(Int32)
}

/// Advisory directory lock shared by cooperating repository/store instances.
/// The lock file is deliberately persistent: unlinking it could split waiters across inodes.
final class POSIXDirectoryFileLock: @unchecked Sendable {
    private let lockURL: URL

    init(rootURL: URL, lockFileName: String = ".wqhd-staging.lock", fileManager: FileManager) throws {
        let canonicalRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        self.lockURL = canonicalRoot.appendingPathComponent(lockFileName)
        if !fileManager.fileExists(atPath: lockURL.path) {
            #if os(iOS)
            let attributes: [FileAttributeKey: Any] = [
                .protectionKey: FileProtectionType.complete,
                .posixPermissions: 0o600
            ]
            #else
            let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            #endif
            _ = fileManager.createFile(atPath: lockURL.path, contents: nil, attributes: attributes)
        }
        guard fileManager.fileExists(atPath: lockURL.path) else {
            throw POSIXDirectoryLockError.openFailed(errno)
        }
        #if os(iOS)
        try fileManager.setAttributes(
            [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o600],
            ofItemAtPath: lockURL.path
        )
        #else
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockURL.path)
        #endif
    }

    func tryAcquire(exclusive: Bool) throws -> POSIXFileLockLease? {
        let descriptor = lockURL.path.withCString { path in
            open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        }
        guard descriptor >= 0 else {
            throw POSIXDirectoryLockError.openFailed(errno)
        }

        let operation = (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB
        while true {
            if flock(descriptor, operation) == 0 {
                return POSIXFileLockLease(fileDescriptor: descriptor)
            }
            if errno == EINTR { continue }
            let failure = errno
            _ = close(descriptor)
            if failure == EWOULDBLOCK || failure == EAGAIN { return nil }
            throw POSIXDirectoryLockError.lockFailed(failure)
        }
    }

    func acquire(exclusive: Bool) throws -> POSIXFileLockLease {
        let descriptor = lockURL.path.withCString { path in
            open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        }
        guard descriptor >= 0 else {
            throw POSIXDirectoryLockError.openFailed(errno)
        }

        let operation = exclusive ? LOCK_EX : LOCK_SH
        while true {
            if flock(descriptor, operation) == 0 {
                return POSIXFileLockLease(fileDescriptor: descriptor)
            }
            if errno == EINTR { continue }
            let failure = errno
            _ = close(descriptor)
            throw POSIXDirectoryLockError.lockFailed(failure)
        }
    }
}

final class POSIXFileLockLease: @unchecked Sendable {
    private let stateLock = NSLock()
    private var fileDescriptor: Int32

    init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
    }

    func release() {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard fileDescriptor >= 0 else { return }
        _ = flock(fileDescriptor, LOCK_UN)
        _ = close(fileDescriptor)
        fileDescriptor = -1
    }

    deinit {
        release()
    }
}
