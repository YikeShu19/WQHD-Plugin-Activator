import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
@_silgen_name("fgetxattr")
private func wqhd_fgetxattr(
    _ descriptor: Int32,
    _ attributeName: UnsafePointer<CChar>,
    _ value: UnsafeMutableRawPointer?,
    _ size: Int
) -> Int
#endif

enum POSIXDirectoryLockError: Error, Equatable {
    case openFailed(Int32)
    case lockFailed(Int32)
    case invalidLockFileName
    case rootUnavailable(Int32)
    case rootNotDirectory
    case rootOwnerMismatch
    case rootPermissionsUnsafe
    case lockFileNotRegular
    case lockFileOwnerMismatch
    case lockFilePermissionsUnsafe
    case lockFileHardLinked
    case lockFileIdentityChanged
    case aclInspectionFailed(Int32)
    case nonTrivialACL
    case fileProtectionFailed(Int32)
    case fileProtectionMismatch
    case initializationStateInvalidTransition
}


struct POSIXDirectoryLockSyscallResult {
    let returnValue: Int32
    let errorCode: Int32

    static func capture(_ operation: () -> Int32) -> Self {
        let result = operation()
        return Self(returnValue: result, errorCode: result < 0 ? errno : 0)
    }
}

/// Narrow initialization-only syscall seam. Production uses native POSIX calls;
/// tests can return a syscall result and errno without mutating process-global errno.
struct POSIXDirectoryLockSyscalls: @unchecked Sendable {
    var fstatCall: (Int32, UnsafeMutablePointer<stat>) -> POSIXDirectoryLockSyscallResult
    var fchmodCall: (Int32, mode_t) -> POSIXDirectoryLockSyscallResult
    var openatCall: (Int32, UnsafePointer<CChar>, Int32, mode_t) -> POSIXDirectoryLockSyscallResult
    var fstatatCall: (Int32, UnsafePointer<CChar>, UnsafeMutablePointer<stat>, Int32) -> POSIXDirectoryLockSyscallResult

    static let live = POSIXDirectoryLockSyscalls(
        fstatCall: { descriptor, metadata in
            .capture { fstat(descriptor, metadata) }
        },
        fchmodCall: { descriptor, mode in
            .capture { fchmod(descriptor, mode) }
        },
        openatCall: { directory, name, flags, mode in
            .capture { openat(directory, name, flags, mode) }
        },
        fstatatCall: { directory, name, metadata, flags in
            .capture { fstatat(directory, name, metadata, flags) }
        }
    )
}

struct POSIXACLInspectionResult {
    let hasExtendedACL: Bool
    let errorCode: Int32
}

/// Narrow seam for platform ACL metadata reads. The inspector is invoked synchronously
/// during lock initialization and is not retained by the lock after initialization.
struct POSIXDirectoryLockACLInspector: @unchecked Sendable {
    var inspectCall: (Int32, String) -> POSIXACLInspectionResult

    static let live = POSIXDirectoryLockACLInspector { descriptor, attribute in
        #if canImport(Darwin)
        guard let acl = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else {
            let failure = errno
            return POSIXACLInspectionResult(hasExtendedACL: false, errorCode: failure == ENOENT ? 0 : failure)
        }
        _ = acl_free(UnsafeMutableRawPointer(acl))
        return POSIXACLInspectionResult(hasExtendedACL: true, errorCode: 0)
        #elseif canImport(Glibc)
        let name = attribute == "default" ? "system.posix_acl_default" : "system.posix_acl_access"
        let length = name.withCString { wqhd_fgetxattr(descriptor, $0, nil, 0) }
        if length >= 0 { return POSIXACLInspectionResult(hasExtendedACL: true, errorCode: 0) }
        let failure = errno
        return POSIXACLInspectionResult(hasExtendedACL: false, errorCode: failure == ENODATA ? 0 : failure)
        #else
        return POSIXACLInspectionResult(hasExtendedACL: false, errorCode: ENOTSUP)
        #endif
    }
}
/// Narrow lock-operation seam. Results carry errno explicitly and avoid process-global errno in tests.
struct POSIXDirectoryLockFlockSyscalls: @unchecked Sendable {
    var flockCall: (Int32, Int32) -> POSIXDirectoryLockSyscallResult

    static let live = POSIXDirectoryLockFlockSyscalls { descriptor, operation in
        .capture { flock(descriptor, operation) }
    }
}

struct POSIXDirectoryLockCloseSyscalls: @unchecked Sendable {
    var closeCall: (Int32) -> POSIXDirectoryLockSyscallResult

    static let live = POSIXDirectoryLockCloseSyscalls { descriptor in
        .capture { close(descriptor) }
    }
}

enum POSIXDirectoryLockDiagnosticOperation: Equatable, Sendable {
    case leaseUnlock
    case acquirePostLockUnlock
    case leaseClose
    case rootTraversalClose
    case initializationLockClose
    case initializationRootClose
    case acquireBusyClose
    case acquireErrorClose
    case coordinatorDeinitClose
    case directoryHandleDeinitClose
}

enum POSIXDirectoryLockDiagnosticResource: Equatable, Sendable {
    case lockFileDescriptor
    case rootDirectoryDescriptor
}

struct POSIXDirectoryLockDiagnostic: Equatable, Sendable {
    let operation: POSIXDirectoryLockDiagnosticOperation
    let resource: POSIXDirectoryLockDiagnosticResource
    let errorCode: Int32
}

/// Receives synchronous, non-throwing diagnostics for POSIX directory-lock cleanup failures.
///
/// The handler may be invoked on the calling thread during root traversal, failed initialization,
/// failed acquisition cleanup, lease release, or coordinator/lease deinitialization. A callback
/// can therefore occur before initialization returns or while an object is being destroyed.
///
/// Because the handler is `@Sendable`, its captured state must be safe for concurrent access.
/// Keep it fast and non-blocking. Do not call back into the lock/lease, acquire or re-enter
/// external locks that may already be held by the caller, or depend on an object whose
/// initialization or destruction is in progress. Lease-release callbacks are invoked only
/// after the lease's internal state lock has been released; this does not imply that callers
/// hold no unrelated locks.
///
/// Passing `nil` (the default) discards diagnostic events; no default logging or user-visible
/// observability is provided. Handler behavior must not throw, block, or change the original
/// operation's error propagation or cleanup sequence.
typealias POSIXDirectoryLockDiagnosticHandler = @Sendable (POSIXDirectoryLockDiagnostic) -> Void

struct POSIXRootDirectoryOpenSyscalls: @unchecked Sendable {
    var openRootCall: (Int32) -> POSIXDirectoryLockSyscallResult
    var openatCall: (Int32, UnsafePointer<CChar>, Int32) -> POSIXDirectoryLockSyscallResult

    static let live = POSIXRootDirectoryOpenSyscalls(
        openRootCall: { flags in .capture { open("/", flags) } },
        openatCall: { directory, name, flags in
            .capture { openat(directory, name, flags, mode_t(0)) }
        }
    )
}

enum POSIXDirectoryLockInitializationSyscall: Equatable {
    case rootMetadataFstat
    case rootACLInspection
    case lockCreateOpenAt
    case lockPermissionFchmod
    case lockMetadataFstat
    case lockACLInspection
    case nameIdentityFstatat
}

enum POSIXDirectoryLockInitializationPhase: Int {
    case started = 0
    case rootOpened
    case rootValidated
    case lockEntryOpened
    case entryConfigured
    case lockMetadataValidated
    case nameIdentityValidated
    case protectionVerified
    case ready
    case failed = 100
}

struct POSIXDirectoryLockInitializationState {
    private(set) var phase: POSIXDirectoryLockInitializationPhase = .started

    mutating func advance(to next: POSIXDirectoryLockInitializationPhase) throws {
        let valid: Bool
        switch (phase, next) {
        case (.started, .rootOpened),
             (.rootOpened, .rootValidated),
             (.rootValidated, .lockEntryOpened),
             (.lockEntryOpened, .entryConfigured),
             (.lockEntryOpened, .lockMetadataValidated),
             (.entryConfigured, .lockMetadataValidated),
             (.lockMetadataValidated, .nameIdentityValidated),
             (.nameIdentityValidated, .protectionVerified),
             (.nameIdentityValidated, .ready),
             (.protectionVerified, .ready):
            valid = true
        default:
            valid = false
        }
        guard valid else {
            throw POSIXDirectoryLockError.initializationStateInvalidTransition
        }
        phase = next
    }

    mutating func fail() {
        guard phase != .ready else { return }
        phase = .failed
    }
}


/// Shared capability for one already-opened repository directory.
/// The descriptor has one owner; lock coordinators borrow this object and never close its fd.
final class POSIXDirectoryHandle: @unchecked Sendable {
    private var descriptorStorage: Int32
    var descriptor: Int32 { descriptorStorage }
    private let closeSyscalls: POSIXDirectoryLockCloseSyscalls
    private let diagnosticHandler: POSIXDirectoryLockDiagnosticHandler?

    init(
        rootURL: URL,
        closeSyscalls: POSIXDirectoryLockCloseSyscalls = .live,
        diagnosticHandler: POSIXDirectoryLockDiagnosticHandler? = nil
    ) throws {
        let opened = POSIXDirectoryFileLock.openRootDirectory(
            rootURL,
            syscalls: .live,
            closeSyscalls: closeSyscalls,
            diagnosticHandler: diagnosticHandler
        )
        guard opened.returnValue >= 0 else {
            throw POSIXDirectoryLockError.rootUnavailable(opened.errorCode)
        }
        descriptorStorage = opened.returnValue
        self.closeSyscalls = closeSyscalls
        self.diagnosticHandler = diagnosticHandler
        do {
            try POSIXDirectoryFileLock.validateRootDirectory(descriptor)
        } catch {
            closeOwnedDescriptor(operation: .initializationRootClose)
            throw error
        }
    }

    /// Opens one trusted child directory relative to an already-pinned parent directory.
    /// The component is deliberately restricted to a single name; symlink traversal is refused.
    init(
        parentDirectoryHandle: POSIXDirectoryHandle,
        childName: String,
        closeSyscalls: POSIXDirectoryLockCloseSyscalls = .live,
        diagnosticHandler: POSIXDirectoryLockDiagnosticHandler? = nil
    ) throws {
        guard !childName.isEmpty,
              childName != ".",
              childName != "..",
              !childName.contains("/"),
              !childName.contains("\\"),
              !childName.utf8.contains(0) else {
            throw POSIXDirectoryLockError.invalidLockFileName
        }
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        let opened = childName.withCString { openat(parentDirectoryHandle.descriptor, $0, flags, mode_t(0)) }
        guard opened >= 0 else {
            throw POSIXDirectoryLockError.rootUnavailable(errno)
        }
        descriptorStorage = opened
        self.closeSyscalls = closeSyscalls
        self.diagnosticHandler = diagnosticHandler
        do {
            try POSIXDirectoryFileLock.validateRootDirectory(descriptor)
        } catch {
            closeOwnedDescriptor(operation: .initializationRootClose)
            throw error
        }
    }

    private func closeOwnedDescriptor(operation: POSIXDirectoryLockDiagnosticOperation) {
        guard descriptorStorage >= 0 else { return }
        let owned = descriptorStorage
        descriptorStorage = -1
        POSIXDirectoryFileLock.closeDescriptor(
            owned,
            operation: operation,
            resource: .rootDirectoryDescriptor,
            closeSyscalls: closeSyscalls,
            diagnosticHandler: diagnosticHandler
        )
    }

    deinit {
        closeOwnedDescriptor(operation: .directoryHandleDeinitClose)
    }
}

/// Advisory lock whose directory and lock entry are always resolved through file descriptors.
/// The lock file is deliberately persistent: unlinking it could split waiters across inodes.
final class POSIXDirectoryFileLock: @unchecked Sendable {
    private var rootDescriptor: Int32
    private let sharedDirectoryHandle: POSIXDirectoryHandle?
    private var directoryDescriptor: Int32 { sharedDirectoryHandle?.descriptor ?? rootDescriptor }
    private let lockFileName: String
    private let beforeBlockingLock: (@Sendable () -> Void)?
    private let flockSyscalls: POSIXDirectoryLockFlockSyscalls
    private let closeSyscalls: POSIXDirectoryLockCloseSyscalls
    private let diagnosticHandler: POSIXDirectoryLockDiagnosticHandler?

    init(
        rootURL: URL,
        lockFileName: String = ".wqhd-staging.lock",
        fileManager: FileManager,
        beforeBlockingLock: (@Sendable () -> Void)? = nil,
        initializationFailureAtPhase: POSIXDirectoryLockInitializationPhase? = nil,
        initializationFailureAtSyscall: POSIXDirectoryLockInitializationSyscall? = nil,
        initializationSyscalls: POSIXDirectoryLockSyscalls = .live,
        rootDirectoryOpenSyscalls: POSIXRootDirectoryOpenSyscalls = .live,
        aclInspector: POSIXDirectoryLockACLInspector = .live,
        flockSyscalls: POSIXDirectoryLockFlockSyscalls = .live,
        closeSyscalls: POSIXDirectoryLockCloseSyscalls = .live,
        diagnosticHandler: POSIXDirectoryLockDiagnosticHandler? = nil,
        initializationPhaseObserver: ((POSIXDirectoryLockInitializationPhase) -> Void)? = nil
    ) throws {
        _ = fileManager // Kept for source compatibility; no path-based metadata operation is used.
        guard Self.isSinglePathComponent(lockFileName) else {
            throw POSIXDirectoryLockError.invalidLockFileName
        }

        var initializationState = POSIXDirectoryLockInitializationState()
        let rootOpenResult = Self.openRootDirectory(
            rootURL,
            syscalls: rootDirectoryOpenSyscalls,
            closeSyscalls: closeSyscalls,
            diagnosticHandler: diagnosticHandler
        )
        guard rootOpenResult.returnValue >= 0 else {
            initializationState.fail()
            initializationPhaseObserver?(.failed)
            throw POSIXDirectoryLockError.rootUnavailable(rootOpenResult.errorCode)
        }
        let descriptor = rootOpenResult.returnValue
        self.rootDescriptor = descriptor
        self.sharedDirectoryHandle = nil
        self.lockFileName = lockFileName
        self.beforeBlockingLock = beforeBlockingLock
        self.flockSyscalls = flockSyscalls
        self.closeSyscalls = closeSyscalls
        self.diagnosticHandler = diagnosticHandler

        func advanceInitialization(to phase: POSIXDirectoryLockInitializationPhase) throws {
            try initializationState.advance(to: phase)
            initializationPhaseObserver?(phase)
            if initializationFailureAtPhase == phase {
                throw POSIXDirectoryLockError.openFailed(EIO)
            }
        }

        do {
            try advanceInitialization(to: .rootOpened)
            try Self.validateRootDirectory(descriptor, injectedFailureAt: initializationFailureAtSyscall, syscalls: initializationSyscalls, aclInspector: aclInspector)
            try advanceInitialization(to: .rootValidated)

            let (lockDescriptor, created) = try openLockFile(
                createIfMissing: true,
                injectedFailureAt: initializationFailureAtSyscall,
                syscalls: initializationSyscalls
            )
            defer {
                Self.closeDescriptor(
                    lockDescriptor,
                    operation: .initializationLockClose,
                    resource: .lockFileDescriptor,
                    closeSyscalls: closeSyscalls,
                    diagnosticHandler: diagnosticHandler
                )
            }
            try advanceInitialization(to: .lockEntryOpened)
            if created {
                if initializationFailureAtSyscall == .lockPermissionFchmod {
                    throw POSIXDirectoryLockError.openFailed(EIO)
                }
                let chmodResult = initializationSyscalls.fchmodCall(lockDescriptor, mode_t(0o600))
                guard chmodResult.returnValue == 0 else {
                    throw POSIXDirectoryLockError.openFailed(chmodResult.errorCode)
                }
                #if os(iOS)
                try Self.setCompleteProtection(on: lockDescriptor)
                #endif
                try advanceInitialization(to: .entryConfigured)
            }
            try Self.validateLockDescriptor(lockDescriptor, injectedFailureAt: initializationFailureAtSyscall, syscalls: initializationSyscalls, aclInspector: aclInspector)
            try advanceInitialization(to: .lockMetadataValidated)
            try Self.validateNameStillReferences(
                lockDescriptor,
                name: lockFileName,
                in: descriptor,
                injectedFailureAt: initializationFailureAtSyscall,
                syscalls: initializationSyscalls
            )
            try advanceInitialization(to: .nameIdentityValidated)
            #if os(iOS)
            try Self.verifyCompleteProtection(on: lockDescriptor)
            try advanceInitialization(to: .protectionVerified)
            #endif
            try advanceInitialization(to: .ready)
        } catch {
            initializationState.fail()
            initializationPhaseObserver?(.failed)
            // The stored root descriptor is already owned by self. Mark it released before
            // closing so failed initialization cannot close the same descriptor again in deinit.
            rootDescriptor = -1
            Self.closeDescriptor(
                descriptor,
                operation: .initializationRootClose,
                resource: .rootDirectoryDescriptor,
                closeSyscalls: closeSyscalls,
                diagnosticHandler: diagnosticHandler
            )
            throw error
        }
    }

    /// Creates a coordinator borrowing the repository's shared directory capability.
    init(
        directoryHandle: POSIXDirectoryHandle,
        lockFileName: String,
        fileManager: FileManager,
        beforeBlockingLock: (@Sendable () -> Void)? = nil,
        flockSyscalls: POSIXDirectoryLockFlockSyscalls = .live,
        closeSyscalls: POSIXDirectoryLockCloseSyscalls = .live,
        diagnosticHandler: POSIXDirectoryLockDiagnosticHandler? = nil
    ) throws {
        _ = fileManager
        guard Self.isSinglePathComponent(lockFileName) else {
            throw POSIXDirectoryLockError.invalidLockFileName
        }
        self.rootDescriptor = -1
        self.sharedDirectoryHandle = directoryHandle
        self.lockFileName = lockFileName
        self.beforeBlockingLock = beforeBlockingLock
        self.flockSyscalls = flockSyscalls
        self.closeSyscalls = closeSyscalls
        self.diagnosticHandler = diagnosticHandler

        try Self.validateRootDirectory(directoryHandle.descriptor)
        let (lockDescriptor, created) = try openLockFile(createIfMissing: true)
        defer {
            Self.closeDescriptor(
                lockDescriptor,
                operation: .initializationLockClose,
                resource: .lockFileDescriptor,
                closeSyscalls: closeSyscalls,
                diagnosticHandler: diagnosticHandler
            )
        }
        if created {
            let chmodResult = POSIXDirectoryLockSyscallResult.capture {
                fchmod(lockDescriptor, mode_t(0o600))
            }
            guard chmodResult.returnValue == 0 else {
                throw POSIXDirectoryLockError.openFailed(chmodResult.errorCode)
            }
            #if os(iOS)
            try Self.setCompleteProtection(on: lockDescriptor)
            #endif
        }
        try Self.validateLockDescriptor(lockDescriptor)
        try Self.validateNameStillReferences(
            lockDescriptor,
            name: lockFileName,
            in: directoryHandle.descriptor
        )
        #if os(iOS)
        try Self.verifyCompleteProtection(on: lockDescriptor)
        #endif
    }

    deinit {
        guard rootDescriptor >= 0 else { return }
        Self.closeDescriptor(
            rootDescriptor,
            operation: .coordinatorDeinitClose,
            resource: .rootDirectoryDescriptor,
            closeSyscalls: closeSyscalls,
            diagnosticHandler: diagnosticHandler
        )
        rootDescriptor = -1
    }

    func tryAcquire(exclusive: Bool) throws -> POSIXFileLockLease? {
        try acquireLock(exclusive: exclusive, nonblocking: true)
    }

    func acquire(exclusive: Bool) throws -> POSIXFileLockLease {
        guard let lease = try acquireLock(exclusive: exclusive, nonblocking: false) else {
            throw POSIXDirectoryLockError.lockFailed(EWOULDBLOCK)
        }
        return lease
    }

    private func acquireLock(exclusive: Bool, nonblocking: Bool) throws -> POSIXFileLockLease? {
        try Self.validateRootDirectory(directoryDescriptor)
        let descriptor = try openLockFile(createIfMissing: false).descriptor
        do {
            try Self.validateLockDescriptor(descriptor)
            try Self.validateNameStillReferences(descriptor, name: lockFileName, in: directoryDescriptor)
            #if os(iOS)
            try Self.verifyCompleteProtection(on: descriptor)
            #endif

            let operation = (exclusive ? LOCK_EX : LOCK_SH) | (nonblocking ? LOCK_NB : 0)
            if !nonblocking { beforeBlockingLock?() }
            while true {
                let lockResult = flockSyscalls.flockCall(descriptor, operation)
                if lockResult.returnValue == 0 {
                    do {
                        // Recheck the directory entry after locking to avoid returning a lease
                        // for an inode that has already been replaced at the lock-file name.
                        // Revalidate metadata after flock succeeds: a waiter must not
                        // receive a lease based only on checks performed before waiting.
                        try Self.validateLockDescriptor(descriptor)
                        try Self.validateNameStillReferences(descriptor, name: lockFileName, in: directoryDescriptor)
                        return POSIXFileLockLease(
                            fileDescriptor: descriptor,
                            flockSyscalls: flockSyscalls,
                            closeSyscalls: closeSyscalls,
                            diagnosticHandler: diagnosticHandler
                        )
                    } catch {
                        let unlockResult = flockSyscalls.flockCall(descriptor, LOCK_UN)
                        if unlockResult.returnValue != 0 {
                            diagnosticHandler?(POSIXDirectoryLockDiagnostic(
                                operation: .acquirePostLockUnlock,
                                resource: .lockFileDescriptor,
                                errorCode: unlockResult.errorCode
                            ))
                        }
                        // Preserve the metadata-validation error. The outer catch owns
                        // the descriptor and performs its single close attempt.
                        throw error
                    }
                }
                if lockResult.errorCode == EINTR { continue }
                let failure = lockResult.errorCode
                if nonblocking && (failure == EWOULDBLOCK || failure == EAGAIN) {
                    Self.closeDescriptor(
                        descriptor,
                        operation: .acquireBusyClose,
                        resource: .lockFileDescriptor,
                        closeSyscalls: closeSyscalls,
                        diagnosticHandler: diagnosticHandler
                    )
                    return nil
                }
                throw POSIXDirectoryLockError.lockFailed(failure)
            }
        } catch {
            Self.closeDescriptor(
                descriptor,
                operation: .acquireErrorClose,
                resource: .lockFileDescriptor,
                closeSyscalls: closeSyscalls,
                diagnosticHandler: diagnosticHandler
            )
            throw error
        }
    }

    private func openLockFile(
        createIfMissing: Bool,
        injectedFailureAt: POSIXDirectoryLockInitializationSyscall? = nil,
        syscalls: POSIXDirectoryLockSyscalls = .live
    ) throws -> (descriptor: Int32, created: Bool) {
        let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        if createIfMissing {
            if injectedFailureAt == .lockCreateOpenAt {
                throw POSIXDirectoryLockError.openFailed(EIO)
            }
            let createResult = lockFileName.withCString { name in
                syscalls.openatCall(directoryDescriptor, name, flags | O_CREAT | O_EXCL, mode_t(0o600))
            }
            if createResult.returnValue >= 0 {
                return (createResult.returnValue, true)
            }
            let failure = createResult.errorCode
            guard failure == EEXIST else {
                throw POSIXDirectoryLockError.openFailed(failure)
            }
        }

        // Best-effort special-file preflight only: fstatat(AT_SYMLINK_NOFOLLOW) and the
        // following openat are separate operations. O_NONBLOCK prevents FIFO hangs, but it
        // does not make opening a raced-in device node side-effect-free or bind the opened
        // descriptor's type atomically to the preflight result.
        //
        // Security boundary: the caller must supply a trusted lock directory whose namespace
        // cannot be modified concurrently by an untrusted same-UID process. Post-open and
        // post-flock inode/metadata checks detect replacement before a lease is returned, but
        // they do not eliminate every side effect in the preflight-to-open window.
        try Self.validateNamedEntryBeforeOpen(lockFileName, in: directoryDescriptor, syscalls: syscalls)
        let openResult = lockFileName.withCString { name in
            syscalls.openatCall(directoryDescriptor, name, flags, mode_t(0))
        }
        guard openResult.returnValue >= 0 else {
            throw POSIXDirectoryLockError.openFailed(openResult.errorCode)
        }
        return (openResult.returnValue, false)
    }

    static func ownerMatches(_ actual: uid_t, expected: uid_t) -> Bool {
        actual == expected
    }

    static func validateOwner(
        _ actual: uid_t,
        expected: uid_t,
        failure: POSIXDirectoryLockError
    ) throws {
        guard ownerMatches(actual, expected: expected) else { throw failure }
    }

    static func rootModeIsSafe(_ mode: mode_t) -> Bool {
        (mode & mode_t(0o022)) == 0
    }

    static func lockModeIsPrivate(_ mode: mode_t) -> Bool {
        (mode & mode_t(0o7777)) == mode_t(0o600)
    }

    static func fileProtectionResponseIsValid(
        totalLength: UInt32,
        protectionClass: UInt32,
        bufferCapacity: Int,
        expectedClass: UInt32
    ) -> Bool {
        totalLength == UInt32(MemoryLayout<UInt32>.size * 2)
            && Int(totalLength) <= bufferCapacity
            && protectionClass == expectedClass
    }

    private static func isSinglePathComponent(_ value: String) -> Bool {
        !value.isEmpty
            && value != "."
            && value != ".."
            && !value.contains("/")
            && !value.contains("\0")
    }

    fileprivate static func openRootDirectory(
        _ rootURL: URL,
        syscalls: POSIXRootDirectoryOpenSyscalls,
        closeSyscalls: POSIXDirectoryLockCloseSyscalls,
        diagnosticHandler: POSIXDirectoryLockDiagnosticHandler?
    ) -> POSIXDirectoryLockSyscallResult {
        // realpath removes platform aliases such as /var -> /private/var. The resulting
        // physical path is still opened component-by-component with O_NOFOLLOW.
        // This walk pins each component only after its openat succeeds; realpath does not
        // atomically pin the canonical path. The caller must trust the entire not-yet-opened
        // ancestor namespace against concurrent mutation by an untrusted same-UID actor.
        // Final-root owner/mode checks do not authenticate every ancestor. Once opened, each
        // directory descriptor remains anchored even if its pathname is later renamed.
        guard let physicalPath = rootURL.path.withCString({ realpath($0, nil) }) else {
            return .init(returnValue: -1, errorCode: errno)
        }
        defer { free(physicalPath) }
        let path = String(cString: physicalPath)
        guard path.hasPrefix("/"), !path.contains("\0") else {
            return .init(returnValue: -1, errorCode: EINVAL)
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains(where: { $0 == "." || $0 == ".." }) else {
            return .init(returnValue: -1, errorCode: EINVAL)
        }

        var descriptor = syscalls.openRootCall(O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor.returnValue >= 0 else { return descriptor }
        for component in components {
            let next = component.withCString { name in
                syscalls.openatCall(descriptor.returnValue, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            }
            closeDescriptor(
                descriptor.returnValue,
                operation: .rootTraversalClose,
                resource: .rootDirectoryDescriptor,
                closeSyscalls: closeSyscalls,
                diagnosticHandler: diagnosticHandler
            )
            guard next.returnValue >= 0 else { return next }
            descriptor = next
        }
        return descriptor
    }

    fileprivate static func closeDescriptor(
        _ descriptor: Int32,
        operation: POSIXDirectoryLockDiagnosticOperation,
        resource: POSIXDirectoryLockDiagnosticResource,
        closeSyscalls: POSIXDirectoryLockCloseSyscalls,
        diagnosticHandler: POSIXDirectoryLockDiagnosticHandler?
    ) {
        let result = closeSyscalls.closeCall(descriptor)
        guard result.returnValue < 0 else { return }
        diagnosticHandler?(POSIXDirectoryLockDiagnostic(
            operation: operation,
            resource: resource,
            errorCode: result.errorCode
        ))
    }

    fileprivate static func validateRootDirectory(
        _ descriptor: Int32,
        injectedFailureAt: POSIXDirectoryLockInitializationSyscall? = nil,
        syscalls: POSIXDirectoryLockSyscalls = .live,
        aclInspector: POSIXDirectoryLockACLInspector = .live
    ) throws {
        if injectedFailureAt == .rootMetadataFstat {
            throw POSIXDirectoryLockError.rootUnavailable(EIO)
        }
        var metadata = stat()
        let result = syscalls.fstatCall(descriptor, &metadata)
        guard result.returnValue == 0 else {
            throw POSIXDirectoryLockError.rootUnavailable(result.errorCode)
        }
        guard (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            throw POSIXDirectoryLockError.rootNotDirectory
        }
        try validateOwner(metadata.st_uid, expected: geteuid(), failure: .rootOwnerMismatch)
        // Read/execute for other users may be normal for app-support directories. Writes
        // by group/other users are not acceptable for a lock namespace.
        guard rootModeIsSafe(metadata.st_mode) else {
            throw POSIXDirectoryLockError.rootPermissionsUnsafe
        }
        try validateACL(
            descriptor,
            isDirectory: true,
            injectedFailureAt: injectedFailureAt == .rootACLInspection ? .rootACLInspection : nil,
            inspector: aclInspector
        )
    }

    private static func validateLockDescriptor(
        _ descriptor: Int32,
        injectedFailureAt: POSIXDirectoryLockInitializationSyscall? = nil,
        syscalls: POSIXDirectoryLockSyscalls = .live,
        aclInspector: POSIXDirectoryLockACLInspector = .live
    ) throws {
        if injectedFailureAt == .lockMetadataFstat {
            throw POSIXDirectoryLockError.openFailed(EIO)
        }
        var metadata = stat()
        let result = syscalls.fstatCall(descriptor, &metadata)
        guard result.returnValue == 0 else {
            throw POSIXDirectoryLockError.openFailed(result.errorCode)
        }
        guard (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw POSIXDirectoryLockError.lockFileNotRegular
        }
        try validateOwner(metadata.st_uid, expected: geteuid(), failure: .lockFileOwnerMismatch)
        guard metadata.st_nlink == 1 else {
            throw POSIXDirectoryLockError.lockFileHardLinked
        }
        guard lockModeIsPrivate(metadata.st_mode) else {
            // Existing files are never silently repaired: unsafe metadata is a hard failure.
            throw POSIXDirectoryLockError.lockFilePermissionsUnsafe
        }
        try validateACL(
            descriptor,
            isDirectory: false,
            injectedFailureAt: injectedFailureAt == .lockACLInspection ? .lockACLInspection : nil,
            inspector: aclInspector
        )
    }

    private static func validateNamedEntryBeforeOpen(
        _ name: String,
        in rootDescriptor: Int32,
        syscalls: POSIXDirectoryLockSyscalls = .live
    ) throws {
        var metadata = stat()
        let result = name.withCString {
            syscalls.fstatatCall(rootDescriptor, $0, &metadata, AT_SYMLINK_NOFOLLOW)
        }
        guard result.returnValue == 0 else {
            throw POSIXDirectoryLockError.openFailed(result.errorCode)
        }
        guard (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw POSIXDirectoryLockError.lockFileNotRegular
        }
        try validateOwner(metadata.st_uid, expected: geteuid(), failure: .lockFileOwnerMismatch)
        guard metadata.st_nlink == 1 else {
            throw POSIXDirectoryLockError.lockFileHardLinked
        }
        guard lockModeIsPrivate(metadata.st_mode) else {
            throw POSIXDirectoryLockError.lockFilePermissionsUnsafe
        }
    }

    private static func validateNameStillReferences(
        _ descriptor: Int32,
        name: String,
        in rootDescriptor: Int32,
        injectedFailureAt: POSIXDirectoryLockInitializationSyscall? = nil,
        syscalls: POSIXDirectoryLockSyscalls = .live
    ) throws {
        if injectedFailureAt == .nameIdentityFstatat {
            throw POSIXDirectoryLockError.lockFileIdentityChanged
        }
        var namedMetadata = stat()
        let namedResult = name.withCString {
            syscalls.fstatatCall(rootDescriptor, $0, &namedMetadata, AT_SYMLINK_NOFOLLOW)
        }
        guard namedResult.returnValue == 0 else {
            throw POSIXDirectoryLockError.lockFileIdentityChanged
        }
        var openedMetadata = stat()
        let openedResult = syscalls.fstatCall(descriptor, &openedMetadata)
        guard openedResult.returnValue == 0 else {
            throw POSIXDirectoryLockError.openFailed(openedResult.errorCode)
        }
        guard (namedMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              namedMetadata.st_dev == openedMetadata.st_dev,
              namedMetadata.st_ino == openedMetadata.st_ino,
              namedMetadata.st_nlink == openedMetadata.st_nlink,
              namedMetadata.st_nlink == 1 else {
            throw POSIXDirectoryLockError.lockFileIdentityChanged
        }
    }

    private static func validateACL(
        _ descriptor: Int32,
        isDirectory: Bool,
        injectedFailureAt: POSIXDirectoryLockInitializationSyscall? = nil,
        inspector: POSIXDirectoryLockACLInspector = .live
    ) throws {
        if injectedFailureAt != nil { throw POSIXDirectoryLockError.aclInspectionFailed(EIO) }
        let access = inspector.inspectCall(descriptor, "access")
        guard access.errorCode == 0 else { throw POSIXDirectoryLockError.aclInspectionFailed(access.errorCode) }
        guard !access.hasExtendedACL else { throw POSIXDirectoryLockError.nonTrivialACL }
        #if canImport(Glibc)
        if isDirectory {
            let defaults = inspector.inspectCall(descriptor, "default")
            guard defaults.errorCode == 0 else { throw POSIXDirectoryLockError.aclInspectionFailed(defaults.errorCode) }
            guard !defaults.hasExtendedACL else { throw POSIXDirectoryLockError.nonTrivialACL }
        }
        #endif
    }

    #if os(iOS)
    private static let completeProtectionClass: UInt32 = 1 // PROTECTION_CLASS_A

    private static func setCompleteProtection(on descriptor: Int32) throws {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_DATA_PROTECT_FLAGS)
        var protectionClass = completeProtectionClass
        let result = fsetattrlist(
            descriptor,
            &attributes,
            &protectionClass,
            MemoryLayout<UInt32>.size,
            0
        )
        guard result == 0 else {
            throw POSIXDirectoryLockError.fileProtectionFailed(errno)
        }
    }

    private static func verifyCompleteProtection(on descriptor: Int32) throws {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_DATA_PROTECT_FLAGS)
        var values: [UInt32] = [0, 0]
        let result = values.withUnsafeMutableBytes { buffer in
            fgetattrlist(
                descriptor,
                &attributes,
                buffer.baseAddress,
                buffer.count,
                0
            )
        }
        guard result == 0 else {
            throw POSIXDirectoryLockError.fileProtectionFailed(errno)
        }
        guard fileProtectionResponseIsValid(
            totalLength: values[0],
            protectionClass: values[1],
            bufferCapacity: buffer.count,
            expectedClass: completeProtectionClass
        ) else {
            throw POSIXDirectoryLockError.fileProtectionMismatch
        }
    }
    #endif
}

final class POSIXFileLockLease: @unchecked Sendable {
    private let stateLock = NSLock()
    private var fileDescriptor: Int32
    private let flockSyscalls: POSIXDirectoryLockFlockSyscalls
    private let closeSyscalls: POSIXDirectoryLockCloseSyscalls
    private let diagnosticHandler: POSIXDirectoryLockDiagnosticHandler?

    init(
        fileDescriptor: Int32,
        flockSyscalls: POSIXDirectoryLockFlockSyscalls = .live,
        closeSyscalls: POSIXDirectoryLockCloseSyscalls = .live,
        diagnosticHandler: POSIXDirectoryLockDiagnosticHandler? = nil
    ) {
        self.fileDescriptor = fileDescriptor
        self.flockSyscalls = flockSyscalls
        self.closeSyscalls = closeSyscalls
        self.diagnosticHandler = diagnosticHandler
    }

    func release() {
        var diagnostics: [POSIXDirectoryLockDiagnostic] = []
        stateLock.lock()
        guard fileDescriptor >= 0 else {
            stateLock.unlock()
            return
        }

        let descriptor = fileDescriptor
        let unlockResult = flockSyscalls.flockCall(descriptor, LOCK_UN)
        if unlockResult.returnValue < 0 {
            diagnostics.append(POSIXDirectoryLockDiagnostic(
                operation: .leaseUnlock,
                resource: .lockFileDescriptor,
                errorCode: unlockResult.errorCode
            ))
        }

        // close is deliberately invoked exactly once. Its error does not establish
        // whether the descriptor remains open on every supported platform.
        let closeResult = closeSyscalls.closeCall(descriptor)
        if closeResult.returnValue < 0 {
            diagnostics.append(POSIXDirectoryLockDiagnostic(
                operation: .leaseClose,
                resource: .lockFileDescriptor,
                errorCode: closeResult.errorCode
            ))
        }
        fileDescriptor = -1
        stateLock.unlock()

        // Do not call external diagnostics while holding the lease state lock.
        for diagnostic in diagnostics {
            diagnosticHandler?(diagnostic)
        }
    }

    deinit {
        release()
    }
}
