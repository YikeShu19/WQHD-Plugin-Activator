import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import WQHDImportCore

#if os(Linux)
@_silgen_name("setxattr")
private func wqhd_setxattr(
    _ path: UnsafePointer<CChar>,
    _ name: UnsafePointer<CChar>,
    _ value: UnsafeRawPointer?,
    _ size: Int,
    _ flags: Int32
) -> Int32
#endif

final class POSIXDirectoryFileLockSecurityTests: XCTestCase {

    func testSharedDirectoryHandleClosesRootDescriptorAfterLastLockReferenceOnce() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let closeCount = POSIXDirectoryLockCloseCallCounter()
        var rootDescriptor: Int32 = -1
        let closeSyscalls = POSIXDirectoryLockCloseSyscalls { descriptor in
            if descriptor == rootDescriptor { closeCount.increment() }
            return .capture { close(descriptor) }
        }
        var handle: POSIXDirectoryHandle? = try POSIXDirectoryHandle(
            rootURL: root,
            closeSyscalls: closeSyscalls
        )
        rootDescriptor = try XCTUnwrap(handle?.descriptor)
        var inventoryLock: POSIXDirectoryFileLock? = try POSIXDirectoryFileLock(
            directoryHandle: XCTUnwrap(handle),
            lockFileName: ".shared-inventory.lock",
            fileManager: .default,
            closeSyscalls: closeSyscalls
        )
        var barrierLock: POSIXDirectoryFileLock? = try POSIXDirectoryFileLock(
            directoryHandle: XCTUnwrap(handle),
            lockFileName: ".shared-barrier.lock",
            fileManager: .default,
            closeSyscalls: closeSyscalls
        )

        handle = nil
        inventoryLock = nil
        XCTAssertEqual(closeCount.value, 0)
        XCTAssertGreaterThanOrEqual(fcntl(rootDescriptor, F_GETFD), 0)

        barrierLock = nil
        XCTAssertEqual(closeCount.value, 1)
        errno = 0
        XCTAssertEqual(fcntl(rootDescriptor, F_GETFD), -1)
        XCTAssertEqual(errno, EBADF)
        withExtendedLifetime((inventoryLock, barrierLock)) {}
    }


    func testSharedDirectoryLocksResolveSameInodeAcrossPAndQButNotRecreatedP() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let originalPath = parent.appendingPathComponent("P")
        let movedPath = parent.appendingPathComponent("Q")
        defer { try? FileManager.default.removeItem(at: parent) }
        try FileManager.default.createDirectory(at: originalPath, withIntermediateDirectories: true)
        let originalHandle = try POSIXDirectoryHandle(rootURL: originalPath)
        try FileManager.default.moveItem(at: originalPath, to: movedPath)
        try FileManager.default.createDirectory(at: originalPath, withIntermediateDirectories: true)
        let movedHandle = try POSIXDirectoryHandle(rootURL: movedPath)
        let recreatedHandle = try POSIXDirectoryHandle(rootURL: originalPath)

        let originalLock = try POSIXDirectoryFileLock(
            directoryHandle: originalHandle,
            lockFileName: ".cross-root-inventory.lock",
            fileManager: .default
        )
        let movedLock = try POSIXDirectoryFileLock(
            directoryHandle: movedHandle,
            lockFileName: ".cross-root-inventory.lock",
            fileManager: .default
        )
        let recreatedLock = try POSIXDirectoryFileLock(
            directoryHandle: recreatedHandle,
            lockFileName: ".cross-root-inventory.lock",
            fileManager: .default
        )

        let held = try originalLock.acquire(exclusive: true)
        XCTAssertNil(try movedLock.tryAcquire(exclusive: true),
                     "P and Q must resolve the same persistent lock inode")
        let separate = try recreatedLock.tryAcquire(exclusive: true)
        XCTAssertNotNil(separate, "Recreated P is a distinct directory object")
        separate?.release()
        held.release()
        let afterRelease = try movedLock.tryAcquire(exclusive: true)
        XCTAssertNotNil(afterRelease)
        afterRelease?.release()
    }

    func testFlockWouldBlockReturnsNilAndClosesDescriptor() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        var observedDescriptor: Int32 = -1
        let syscalls = POSIXDirectoryLockFlockSyscalls { descriptor, _ in
            observedDescriptor = descriptor
            return POSIXDirectoryLockSyscallResult(returnValue: -1, errorCode: EWOULDBLOCK)
        }
        let lock = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default, flockSyscalls: syscalls)
        XCTAssertNil(try lock.tryAcquire(exclusive: true))
        XCTAssertGreaterThanOrEqual(observedDescriptor, 0)
        errno = 0
        XCTAssertEqual(fcntl(observedDescriptor, F_GETFD), -1)
        XCTAssertEqual(errno, EBADF)
    }

    func testFlockUnexpectedErrorPropagatesAndClosesDescriptor() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        var observedDescriptor: Int32 = -1
        let syscalls = POSIXDirectoryLockFlockSyscalls { descriptor, _ in
            observedDescriptor = descriptor
            return POSIXDirectoryLockSyscallResult(returnValue: -1, errorCode: EIO)
        }
        let lock = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default, flockSyscalls: syscalls)
        XCTAssertThrowsError(try lock.tryAcquire(exclusive: true)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .lockFailed(EIO))
        }
        XCTAssertGreaterThanOrEqual(observedDescriptor, 0)
        errno = 0
        XCTAssertEqual(fcntl(observedDescriptor, F_GETFD), -1)
        XCTAssertEqual(errno, EBADF)
    }

    func testFlockInterruptedCallRetriesAndSuccessfulLeaseReleases() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        var operations: [Int32] = []
        let syscalls = POSIXDirectoryLockFlockSyscalls { descriptor, operation in
            operations.append(operation)
            if operations.count == 1 {
                return POSIXDirectoryLockSyscallResult(returnValue: -1, errorCode: EINTR)
            }
            return .capture { flock(descriptor, operation) }
        }
        let lock = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default, flockSyscalls: syscalls)
        let lease = try lock.tryAcquire(exclusive: true)
        XCTAssertNotNil(lease)
        XCTAssertEqual(operations.count, 2)
        XCTAssertEqual(operations[0], LOCK_EX | LOCK_NB)
        XCTAssertEqual(operations[1], LOCK_EX | LOCK_NB)
        lease?.release()
        XCTAssertEqual(operations.last, LOCK_UN)
    }

    func testFlockSuccessFollowedByMetadataRevalidationFailureDiagnosesUnlockFailureAndClosesOnce() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let lockPath = root.appendingPathComponent(".wqhd-staging.lock")
        let diagnostics = POSIXDirectoryLockDiagnosticRecorder()
        let closeCount = POSIXDirectoryLockCloseCallCounter()
        var observedDescriptor: Int32 = -1
        var operations: [Int32] = []
        let flockSyscalls = POSIXDirectoryLockFlockSyscalls { descriptor, operation in
            observedDescriptor = descriptor
            operations.append(operation)
            if operation == LOCK_UN {
                return .init(returnValue: -1, errorCode: EIO)
            }
            let result = POSIXDirectoryLockSyscallResult.capture { flock(descriptor, operation) }
            if result.returnValue == 0 && operation == (LOCK_EX | LOCK_NB) {
                // Mutate metadata only after the kernel has granted the lock.
                let chmodResult = lockPath.path.withCString { chmod($0, mode_t(0o644)) }
                XCTAssertEqual(chmodResult, 0)
            }
            return result
        }
        let closeSyscalls = POSIXDirectoryLockCloseSyscalls { descriptor in
            if descriptor == observedDescriptor { closeCount.increment() }
            return .capture { close(descriptor) }
        }
        let lock = try POSIXDirectoryFileLock(
            rootURL: root,
            fileManager: .default,
            flockSyscalls: flockSyscalls,
            closeSyscalls: closeSyscalls,
            diagnosticHandler: { diagnostics.append($0) }
        )

        XCTAssertThrowsError(try lock.tryAcquire(exclusive: true)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .lockFilePermissionsUnsafe)
        }
        XCTAssertEqual(operations, [LOCK_EX | LOCK_NB, LOCK_UN])
        XCTAssertEqual(diagnostics.values, [POSIXDirectoryLockDiagnostic(
            operation: .acquirePostLockUnlock,
            resource: .lockFileDescriptor,
            errorCode: EIO
        )])
        XCTAssertEqual(closeCount.value, 1)
        XCTAssertGreaterThanOrEqual(observedDescriptor, 0)
        errno = 0
        XCTAssertEqual(fcntl(observedDescriptor, F_GETFD), -1)
        XCTAssertEqual(errno, EBADF)
    }

    func testACLInspectorPropagatesRootAndLockReadFailuresAndCanRetry() throws {
        let cases: [(String, POSIXDirectoryLockError)] = [
            ("root", .aclInspectionFailed(EACCES)),
            ("lock", .aclInspectionFailed(EIO))
        ]
        for (point, expected) in cases {
            let root = makeTemporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
            var invocation = 0
            let inspector = POSIXDirectoryLockACLInspector { _, _ in
                invocation += 1
                if point == "root" && invocation == 1 {
                    return POSIXACLInspectionResult(hasExtendedACL: false, errorCode: EACCES)
                }
                if point == "lock" && invocation > 1 {
                    return POSIXACLInspectionResult(hasExtendedACL: false, errorCode: EIO)
                }
                return POSIXACLInspectionResult(hasExtendedACL: false, errorCode: 0)
            }
            XCTAssertThrowsError(try POSIXDirectoryFileLock(
                rootURL: root, fileManager: .default, aclInspector: inspector
            )) { error in
                XCTAssertEqual(error as? POSIXDirectoryLockError, expected)
            }
            let recovered = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
            let lease = try recovered.tryAcquire(exclusive: true)
            XCTAssertNotNil(lease)
            lease?.release()
        }
    }

    #if os(Linux)
    func testACLInspectorPropagatesDefaultACLReadFailure() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        var seen: [String] = []
        let inspector = POSIXDirectoryLockACLInspector { _, attribute in
            seen.append(attribute)
            return attribute == "default"
                ? POSIXACLInspectionResult(hasExtendedACL: false, errorCode: EACCES)
                : POSIXACLInspectionResult(hasExtendedACL: false, errorCode: 0)
        }
        XCTAssertThrowsError(try POSIXDirectoryFileLock(
            rootURL: root, fileManager: .default, aclInspector: inspector
        )) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .aclInspectionFailed(EACCES))
        }
        XCTAssertEqual(seen, ["access", "default"])
        let recovered = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let lease = try recovered.tryAcquire(exclusive: true)
        XCTAssertNotNil(lease)
        lease?.release()
    }
    #endif
    func testRootDirectoryOpenSyscallFailuresPropagateAndClosePreviousDescriptor() throws {
        let cases: [(String, POSIXDirectoryLockError, Int)] = [
            ("root-open", .rootUnavailable(EACCES), 0),
            ("first-openat", .rootUnavailable(EACCES), 1),
            ("second-openat", .rootUnavailable(EIO), 2)
        ]

        for (failurePoint, expectedError, failingOpenAtCall) in cases {
            let root = makeTemporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

            var rootDescriptor: Int32 = -1
            var intermediateDescriptor: Int32 = -1
            var openAtCalls = 0
            var syscalls = POSIXRootDirectoryOpenSyscalls.live
            let live = POSIXRootDirectoryOpenSyscalls.live
            if failurePoint == "root-open" {
                syscalls.openRootCall = { _ in .init(returnValue: -1, errorCode: EACCES) }
            } else {
                syscalls.openRootCall = { flags in
                    let result = live.openRootCall(flags)
                    rootDescriptor = result.returnValue
                    return result
                }
                syscalls.openatCall = { directory, name, flags in
                    openAtCalls += 1
                    if openAtCalls == failingOpenAtCall {
                        return .init(
                            returnValue: -1,
                            errorCode: failurePoint == "first-openat" ? EACCES : EIO
                        )
                    }
                    let result = live.openatCall(directory, name, flags)
                    if openAtCalls == 1 { intermediateDescriptor = result.returnValue }
                    return result
                }
            }

            XCTAssertThrowsError(try POSIXDirectoryFileLock(
                rootURL: root,
                fileManager: .default,
                rootDirectoryOpenSyscalls: syscalls
            )) { error in
                XCTAssertEqual(error as? POSIXDirectoryLockError, expectedError, "Failure point: \(failurePoint)")
            }

            if rootDescriptor >= 0 {
                XCTAssertEqual(fcntl(rootDescriptor, F_GETFD), -1, "Root descriptor leaked at \(failurePoint)")
                XCTAssertEqual(errno, EBADF)
            }
            if intermediateDescriptor >= 0 {
                XCTAssertEqual(fcntl(intermediateDescriptor, F_GETFD), -1, "Intermediate descriptor leaked at \(failurePoint)")
                XCTAssertEqual(errno, EBADF)
            }
        }
    }

    func testNewLockEntryUsesOwnerOnlyPermissions() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        _ = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let attributes = try FileManager.default.attributesOfItem(
            atPath: root.appendingPathComponent(".wqhd-staging.lock").path
        )
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testRejectsSymlinkLockEntry() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let outside = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        XCTAssertTrue(FileManager.default.createFile(atPath: outside.path, contents: Data(), attributes: [.posixPermissions: 0o600]))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent(".wqhd-staging.lock"), withDestinationURL: outside)
        XCTAssertThrowsError(try POSIXDirectoryFileLock(rootURL: root, fileManager: .default))
    }


    func testRejectsStableFIFOWithoutBlockingOrOpeningItAsALock() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let lock = root.appendingPathComponent(".wqhd-staging.lock")
        let result = lock.path.withCString { mkfifo($0, mode_t(0o600)) }
        XCTAssertEqual(result, 0, "Could not create stable FIFO fixture; errno=\(errno)")

        XCTAssertThrowsError(try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .lockFileNotRegular)
        }
        var metadata = stat()
        XCTAssertEqual(lock.path.withCString { lstat($0, &metadata) }, 0)
        XCTAssertEqual(metadata.st_mode & mode_t(S_IFMT), mode_t(S_IFIFO))
    }

    func testRejectsHardLinkedLockEntry() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let lock = root.appendingPathComponent(".wqhd-staging.lock")
        let outside = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        XCTAssertTrue(FileManager.default.createFile(atPath: lock.path, contents: Data(), attributes: [.posixPermissions: 0o600]))
        XCTAssertEqual(lock.path.withCString { source in outside.path.withCString { destination in link(source, destination) } }, 0)
        XCTAssertThrowsError(try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .lockFileHardLinked)
        }
    }

    func testRejectsExistingLockWithGroupOrOtherPermissionsWithoutRepairingIt() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let lock = root.appendingPathComponent(".wqhd-staging.lock")
        XCTAssertTrue(FileManager.default.createFile(atPath: lock.path, contents: Data(), attributes: [.posixPermissions: 0o644]))
        XCTAssertThrowsError(try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .lockFilePermissionsUnsafe)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: lock.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o644)
    }

    func testAcquireRevalidatesCurrentDirectoryEntryAfterInitialization() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let coordinator = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let lock = root.appendingPathComponent(".wqhd-staging.lock")
        let moved = root.appendingPathComponent(".wqhd-staging.lock.saved")
        try FileManager.default.moveItem(at: lock, to: moved)
        let outside = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        XCTAssertTrue(FileManager.default.createFile(atPath: outside.path, contents: Data(), attributes: [.posixPermissions: 0o600]))
        try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: outside)
        XCTAssertThrowsError(try coordinator.acquire(exclusive: true))
    }

    func testRejectsGroupOrOtherWritableRootDirectory() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = parent.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        XCTAssertEqual(root.path.withCString { chmod($0, mode_t(0o777)) }, 0)
        XCTAssertThrowsError(try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .rootPermissionsUnsafe)
        }
    }

    func testOwnerAndModePoliciesAreExplicitAndTestable() {
        let current = geteuid()
        XCTAssertTrue(POSIXDirectoryFileLock.ownerMatches(current, expected: current))
        XCTAssertFalse(POSIXDirectoryFileLock.ownerMatches(current, expected: current &+ 1))

        XCTAssertTrue(POSIXDirectoryFileLock.rootModeIsSafe(mode_t(0o755)))
        XCTAssertFalse(POSIXDirectoryFileLock.rootModeIsSafe(mode_t(0o775)))
        XCTAssertFalse(POSIXDirectoryFileLock.rootModeIsSafe(mode_t(0o777)))

        XCTAssertTrue(POSIXDirectoryFileLock.lockModeIsPrivate(mode_t(0o600)))
        XCTAssertFalse(POSIXDirectoryFileLock.lockModeIsPrivate(mode_t(0o644)))
        XCTAssertFalse(POSIXDirectoryFileLock.lockModeIsPrivate(mode_t(0o4600)))
    }

    func testFileProtectionResponseParserRequiresExactCompleteBuffer() {
        XCTAssertTrue(POSIXDirectoryFileLock.fileProtectionResponseIsValid(
            totalLength: 8, protectionClass: 1, bufferCapacity: 8, expectedClass: 1
        ))
        XCTAssertFalse(POSIXDirectoryFileLock.fileProtectionResponseIsValid(
            totalLength: 4, protectionClass: 1, bufferCapacity: 8, expectedClass: 1
        ))
        XCTAssertFalse(POSIXDirectoryFileLock.fileProtectionResponseIsValid(
            totalLength: 12, protectionClass: 1, bufferCapacity: 8, expectedClass: 1
        ))
        XCTAssertFalse(POSIXDirectoryFileLock.fileProtectionResponseIsValid(
            totalLength: 8, protectionClass: 2, bufferCapacity: 8, expectedClass: 1
        ))
        XCTAssertFalse(POSIXDirectoryFileLock.fileProtectionResponseIsValid(
            totalLength: 8, protectionClass: 1, bufferCapacity: 7, expectedClass: 1
        ))
    }

    func testRootSymlinkIsResolvedToCanonicalTarget() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = parent.appendingPathComponent("root", isDirectory: true)
        let alias = parent.appendingPathComponent("root-alias", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)

        let coordinator = try POSIXDirectoryFileLock(rootURL: alias, fileManager: .default)
        let lease = try coordinator.acquire(exclusive: true)
        lease.release()
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(".wqhd-staging.lock").path))
    }

    func testAcquireRejectsLockModeChangedAfterInitialization() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let coordinator = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let lockPath = root.appendingPathComponent(".wqhd-staging.lock")
        XCTAssertEqual(lockPath.path.withCString { chmod($0, mode_t(0o644)) }, 0)

        XCTAssertThrowsError(try coordinator.acquire(exclusive: true)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .lockFilePermissionsUnsafe)
        }
    }


    func testOwnerValidationRejectsRootAndLockOwnerMismatch() {
        let current = geteuid()
        let other = current &+ 1
        XCTAssertThrowsError(try POSIXDirectoryFileLock.validateOwner(
            other, expected: current, failure: .rootOwnerMismatch
        )) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .rootOwnerMismatch)
        }
        XCTAssertThrowsError(try POSIXDirectoryFileLock.validateOwner(
            other, expected: current, failure: .lockFileOwnerMismatch
        )) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .lockFileOwnerMismatch)
        }
    }

    func testMetadataChangedWhileBlockingAcquireWaitsIsRejectedAfterFlock() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let plainCoordinator = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let ready = DispatchSemaphore(value: 0)
        let continueToFlock = DispatchSemaphore(value: 0)
        let waitingCoordinator = try POSIXDirectoryFileLock(
            rootURL: root,
            fileManager: .default,
            beforeBlockingLock: {
                ready.signal()
                _ = continueToFlock.wait(timeout: .now() + 5)
            }
        )
        let held = try plainCoordinator.acquire(exclusive: true)
        let finished = DispatchSemaphore(value: 0)
        let observedError = LockAttemptErrorBox()
        DispatchQueue.global().async {
            do {
                let lease = try waitingCoordinator.acquire(exclusive: true)
                lease.release()
            } catch {
                observedError.set(error as? POSIXDirectoryLockError)
            }
            finished.signal()
        }

        XCTAssertEqual(ready.wait(timeout: .now() + 2), .success)
        continueToFlock.signal()
        Thread.sleep(forTimeInterval: 0.15)
        let lockPath = root.appendingPathComponent(".wqhd-staging.lock")
        XCTAssertEqual(lockPath.path.withCString { chmod($0, mode_t(0o644)) }, 0)
        held.release()

        XCTAssertEqual(finished.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(observedError.value, .lockFilePermissionsUnsafe)
    }

    func testInitializationStateRejectsSkippedPhasesAndCannotRecoverAfterFailure() throws {
        var state = POSIXDirectoryLockInitializationState()
        try state.advance(to: .rootOpened)
        XCTAssertThrowsError(try state.advance(to: .lockEntryOpened)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .initializationStateInvalidTransition)
        }
        XCTAssertEqual(state.phase, .rootOpened)
        state.fail()
        XCTAssertEqual(state.phase, .failed)
        XCTAssertThrowsError(try state.advance(to: .ready)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .initializationStateInvalidTransition)
        }
    }

    func testInitializationSyscallBoundaryFailuresFailClosedAndCanRetry() throws {
        let cases: [(POSIXDirectoryLockInitializationSyscall, POSIXDirectoryLockError, Bool)] = [
            (.rootMetadataFstat, .rootUnavailable(EIO), false),
            (.rootACLInspection, .aclInspectionFailed(EIO), false),
            (.lockCreateOpenAt, .openFailed(EIO), false),
            (.lockPermissionFchmod, .openFailed(EIO), true),
            (.lockMetadataFstat, .openFailed(EIO), true),
            (.lockACLInspection, .aclInspectionFailed(EIO), true),
            (.nameIdentityFstatat, .lockFileIdentityChanged, true)
        ]

        for (operation, expectedError, lockEntryExpected) in cases {
            let root = makeTemporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

            XCTAssertThrowsError(try POSIXDirectoryFileLock(
                rootURL: root,
                fileManager: .default,
                initializationFailureAtSyscall: operation
            )) { error in
                XCTAssertEqual(error as? POSIXDirectoryLockError, expectedError, "Injected operation: \(operation)")
            }

            let lockURL = root.appendingPathComponent(".wqhd-staging.lock")
            XCTAssertEqual(
                FileManager.default.fileExists(atPath: lockURL.path),
                lockEntryExpected,
                "Unexpected lock entry state after injected operation: \(operation)"
            )
            if lockEntryExpected {
                var metadata = stat()
                XCTAssertEqual(lockURL.path.withCString { lstat($0, &metadata) }, 0)
                XCTAssertEqual(metadata.st_mode & mode_t(S_IFMT), mode_t(S_IFREG))
            }

            let recovered = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
            let lease = try recovered.tryAcquire(exclusive: true)
            XCTAssertNotNil(lease, "Retry failed after injected operation: \(operation)")
            lease?.release()
        }
    }

    func testInitializationSyscallAdapterPropagatesNativeErrorResultsAndCanRetry() throws {
        enum FailurePoint: Equatable {
            case rootFstat, createOpenAt, chmod, lockFstat, preflightFstatAt, existingOpenAt, identityFstatAt
        }
        let points: [(FailurePoint, POSIXDirectoryLockError, Bool)] = [
            (.rootFstat, .rootUnavailable(EACCES), false),
            (.createOpenAt, .openFailed(EMFILE), false),
            (.chmod, .openFailed(EPERM), true),
            (.lockFstat, .openFailed(EIO), true),
            (.preflightFstatAt, .openFailed(EACCES), true),
            (.existingOpenAt, .openFailed(EMFILE), true),
            (.identityFstatAt, .lockFileIdentityChanged, true)
        ]

        for (point, expectedError, expectsLockEntry) in points {
            let root = makeTemporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
            let lockURL = root.appendingPathComponent(".wqhd-staging.lock")
            if point == .preflightFstatAt || point == .existingOpenAt {
                XCTAssertTrue(FileManager.default.createFile(atPath: lockURL.path, contents: Data(),
                    attributes: [.posixPermissions: 0o600]))
            }

            var calls = 0
            var rootDescriptor: Int32 = -1
            var lockDescriptor: Int32 = -1
            var syscalls = POSIXDirectoryLockSyscalls.live
            let liveFstat = syscalls.fstatCall
            syscalls.fstatCall = { descriptor, metadata in
                if rootDescriptor < 0 { rootDescriptor = descriptor }
                else { lockDescriptor = descriptor }
                return liveFstat(descriptor, metadata)
            }
            switch point {
            case .rootFstat:
                syscalls.fstatCall = { descriptor, _ in
                    rootDescriptor = descriptor
                    return .init(returnValue: -1, errorCode: EACCES)
                }
            case .createOpenAt:
                syscalls.openatCall = { _, _, _, _ in .init(returnValue: -1, errorCode: EMFILE) }
            case .chmod:
                syscalls.fchmodCall = { descriptor, _ in
                    lockDescriptor = descriptor
                    return .init(returnValue: -1, errorCode: EPERM)
                }
            case .lockFstat:
                syscalls.fstatCall = { descriptor, metadata in
                    calls += 1
                    if calls == 1 { rootDescriptor = descriptor }
                    else { lockDescriptor = descriptor }
                    return calls == 1
                        ? .capture { fstat(descriptor, metadata) }
                        : .init(returnValue: -1, errorCode: EIO)
                }
            case .preflightFstatAt:
                syscalls.fstatatCall = { _, _, _, _ in .init(returnValue: -1, errorCode: EACCES) }
            case .existingOpenAt:
                syscalls.openatCall = { _, _, _, _ in
                    calls += 1
                    return calls == 1
                        ? .init(returnValue: -1, errorCode: EEXIST)
                        : .init(returnValue: -1, errorCode: EMFILE)
                }
            case .identityFstatAt:
                syscalls.fstatatCall = { _, _, _, _ in .init(returnValue: -1, errorCode: EIO) }
            }

            XCTAssertThrowsError(try POSIXDirectoryFileLock(
                rootURL: root, fileManager: .default, initializationSyscalls: syscalls
            )) { error in
                XCTAssertEqual(error as? POSIXDirectoryLockError, expectedError, "Failure point: \(point)")
            }

            var metadata = stat()
            let statResult = lockURL.path.withCString { lstat($0, &metadata) }
            if expectsLockEntry {
                XCTAssertEqual(statResult, 0)
                XCTAssertEqual(metadata.st_mode & mode_t(S_IFMT), mode_t(S_IFREG))
                XCTAssertEqual(metadata.st_mode & mode_t(0o7777), mode_t(0o600))
            } else {
                XCTAssertEqual(statResult, -1)
                XCTAssertEqual(errno, ENOENT)
            }

            if rootDescriptor >= 0 {
                XCTAssertEqual(fcntl(rootDescriptor, F_GETFD), -1, "Root descriptor leaked after \(point)")
                XCTAssertEqual(errno, EBADF)
            }
            if lockDescriptor >= 0 {
                XCTAssertEqual(fcntl(lockDescriptor, F_GETFD), -1, "Lock descriptor leaked after \(point)")
                XCTAssertEqual(errno, EBADF)
            }

            let recovered = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
            let lease = try recovered.tryAcquire(exclusive: true)
            XCTAssertNotNil(lease, "Recovery failed after \(point)")
            lease?.release()
        }
    }

    func testInitializationFailureAfterEntryConfigurationRetainsLockAndCanRetry() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        var observedPhases: [POSIXDirectoryLockInitializationPhase] = []

        XCTAssertThrowsError(try POSIXDirectoryFileLock(
            rootURL: root,
            fileManager: .default,
            initializationFailureAtPhase: .entryConfigured,
            initializationPhaseObserver: { observedPhases.append($0) }
        )) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .openFailed(EIO))
        }

        XCTAssertEqual(
            observedPhases,
            [.rootOpened, .rootValidated, .lockEntryOpened, .entryConfigured, .failed]
        )
        let lockPath = root.appendingPathComponent(".wqhd-staging.lock")
        let attributes = try FileManager.default.attributesOfItem(atPath: lockPath.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        // The failure path intentionally retains the configured inode. A later
        // initializer must validate and reuse it rather than unlinking/recreating it.
        let recovered = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let lease = try recovered.tryAcquire(exclusive: true)
        XCTAssertNotNil(lease)
        lease?.release()
    }

    #if os(Linux)
    func testRejectsLinuxAccessACLOnLockFile() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let lock = root.appendingPathComponent(".wqhd-staging.lock")
        XCTAssertTrue(FileManager.default.createFile(atPath: lock.path, contents: Data(), attributes: [.posixPermissions: 0o600]))
        let acl = makeLinuxExtendedACL(ownerPermissions: 6, namedUserPermissions: 4, groupPermissions: 0, maskPermissions: 0, otherPermissions: 0)
        let result = lock.path.withCString { path in
            "system.posix_acl_access".withCString { name in
                acl.withUnsafeBytes { bytes in
                    wqhd_setxattr(path, name, bytes.baseAddress, bytes.count, 0)
                }
            }
        }
        XCTAssertEqual(result, 0, "The temporary filesystem must support POSIX access ACL fixtures; errno=\(errno)")
        XCTAssertThrowsError(try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .nonTrivialACL)
        }
    }

    func testRejectsLinuxDefaultACLOnRootDirectory() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let acl = makeLinuxExtendedACL(ownerPermissions: 7, namedUserPermissions: 4, groupPermissions: 0, maskPermissions: 7, otherPermissions: 0)
        let result = root.path.withCString { path in
            "system.posix_acl_default".withCString { name in
                acl.withUnsafeBytes { bytes in
                    wqhd_setxattr(path, name, bytes.baseAddress, bytes.count, 0)
                }
            }
        }
        XCTAssertEqual(result, 0, "The temporary filesystem must support POSIX default ACL fixtures; errno=\(errno)")
        XCTAssertThrowsError(try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .nonTrivialACL)
        }
    }
    #endif

    #if canImport(Darwin)
    func testRejectsExplicitDarwinExtendedACLOnLockFile() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let lock = root.appendingPathComponent(".wqhd-staging.lock")
        XCTAssertTrue(FileManager.default.createFile(atPath: lock.path, contents: Data(), attributes: [.posixPermissions: 0o600]))
        let descriptor = lock.path.withCString { open($0, O_RDWR | O_CLOEXEC | O_NOFOLLOW) }
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { _ = close(descriptor) }
        // Darwin ACL_TYPE_EXTENDED uses Apple's native ACE text format, not POSIX.1e text.
        // This stable fixture is adapted from libarchive's macOS ACL test data.
        let nativeACLText = """
        !#acl 1
        user:FFFFEEEE-DDDD-CCCC-BBBB-AAAA000000C9:Guest:201:deny:read
        """
        guard let acl = nativeACLText.withCString({ acl_from_text($0) }) else {
            return XCTFail("Could not create the native Darwin extended ACL fixture; errno=\(errno)")
        }
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        XCTAssertEqual(acl_set_fd_np(descriptor, acl, ACL_TYPE_EXTENDED), 0)
        XCTAssertThrowsError(try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .nonTrivialACL)
        }
    }

    func testRejectsExplicitDarwinExtendedACLOnRootDirectory() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let descriptor = root.path.withCString { open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW) }
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { _ = close(descriptor) }

        let nativeACLText = """
        !#acl 1
        user:FFFFEEEE-DDDD-CCCC-BBBB-AAAA000000C9:Guest:201:deny:read
        """
        guard let acl = nativeACLText.withCString({ acl_from_text($0) }) else {
            return XCTFail("Could not create the native Darwin directory ACL fixture; errno=\(errno)")
        }
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        XCTAssertEqual(acl_set_fd_np(descriptor, acl, ACL_TYPE_EXTENDED), 0)
        XCTAssertThrowsError(try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .nonTrivialACL)
        }
    }
    #endif

    private func makeTemporaryDirectory() -> URL {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = parent.appendingPathComponent("root", isDirectory: true)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    func testLeaseConcurrentAndRepeatedReleaseUnlocksAndClosesExactlyOnce() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let lockPath = root.appendingPathComponent("lease-test.lock")
        let descriptor = lockPath.path.withCString {
            open($0, O_RDWR | O_CREAT | O_CLOEXEC, mode_t(0o600))
        }
        XCTAssertGreaterThanOrEqual(descriptor, 0)

        let operationsLock = NSLock()
        var operations: [Int32] = []
        let syscalls = POSIXDirectoryLockFlockSyscalls { fd, operation in
            operationsLock.lock()
            operations.append(operation)
            operationsLock.unlock()
            return .capture { flock(fd, operation) }
        }
        let closeCount = POSIXDirectoryLockCloseCallCounter()
        let closeSyscalls = POSIXDirectoryLockCloseSyscalls { fd in
            closeCount.increment()
            return .capture { close(fd) }
        }
        let lease = POSIXFileLockLease(
            fileDescriptor: descriptor,
            flockSyscalls: syscalls,
            closeSyscalls: closeSyscalls
        )

        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            lease.release()
        }
        lease.release()
        lease.release()

        operationsLock.lock()
        let recordedOperations = operations
        operationsLock.unlock()
        XCTAssertEqual(recordedOperations, [LOCK_UN])
        XCTAssertEqual(closeCount.value, 1, "Concurrent and repeated release must close exactly once")
        errno = 0
        XCTAssertEqual(fcntl(descriptor, F_GETFD), -1)
        XCTAssertEqual(errno, EBADF)
    }


    func testLeaseRecordsUnlockAndCloseErrorsWithoutRetryingClose() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let lockPath = root.appendingPathComponent("lease-diagnostic-test.lock")
        let descriptor = lockPath.path.withCString {
            open($0, O_RDWR | O_CREAT | O_CLOEXEC, mode_t(0o600))
        }
        XCTAssertGreaterThanOrEqual(descriptor, 0)

        let flockSyscalls = POSIXDirectoryLockFlockSyscalls { _, _ in
            .init(returnValue: -1, errorCode: EIO)
        }
        let closeCount = POSIXDirectoryLockCloseCallCounter()
        let closeSyscalls = POSIXDirectoryLockCloseSyscalls { fd in
            closeCount.increment()
            let actualClose = POSIXDirectoryLockSyscallResult.capture { close(fd) }
            XCTAssertEqual(actualClose.returnValue, 0)
            // Synthetic adapter result: the real close above succeeded, while the
            // adapter reports EINTR to verify policy without asserting kernel semantics.
            return .init(returnValue: -1, errorCode: EINTR)
        }
        let diagnostics = POSIXDirectoryLockDiagnosticRecorder()
        let lease = POSIXFileLockLease(
            fileDescriptor: descriptor,
            flockSyscalls: flockSyscalls,
            closeSyscalls: closeSyscalls,
            diagnosticHandler: { diagnostics.append($0) }
        )

        lease.release()
        lease.release()

        XCTAssertEqual(closeCount.value, 1)
        XCTAssertEqual(diagnostics.values, [
            POSIXDirectoryLockDiagnostic(
                operation: .leaseUnlock,
                resource: .lockFileDescriptor,
                errorCode: EIO
            ),
            POSIXDirectoryLockDiagnostic(
                operation: .leaseClose,
                resource: .lockFileDescriptor,
                errorCode: EINTR
            )
        ])
        errno = 0
        XCTAssertEqual(fcntl(descriptor, F_GETFD), -1)
        XCTAssertEqual(errno, EBADF)
    }

    func testInitializationCleanupRecordsLockAndRootCloseErrors() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let diagnostics = POSIXDirectoryLockDiagnosticRecorder()
        let closeCount = POSIXDirectoryLockCloseCallCounter()
        let closeSyscalls = POSIXDirectoryLockCloseSyscalls { descriptor in
            closeCount.increment()
            let actual = POSIXDirectoryLockSyscallResult.capture { close(descriptor) }
            XCTAssertEqual(actual.returnValue, 0, "Each owned descriptor must be closed exactly once")
            return .init(returnValue: -1, errorCode: EINTR)
        }

        XCTAssertThrowsError(try POSIXDirectoryFileLock(
            rootURL: root,
            fileManager: .default,
            initializationFailureAtPhase: .entryConfigured,
            closeSyscalls: closeSyscalls,
            diagnosticHandler: { diagnostics.append($0) }
        )) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .openFailed(EIO))
        }

        let events = diagnostics.values
        XCTAssertTrue(events.contains(POSIXDirectoryLockDiagnostic(
            operation: .initializationLockClose,
            resource: .lockFileDescriptor,
            errorCode: EINTR
        )))
        XCTAssertTrue(events.contains(POSIXDirectoryLockDiagnostic(
            operation: .initializationRootClose,
            resource: .rootDirectoryDescriptor,
            errorCode: EINTR
        )))
        XCTAssertEqual(closeCount.value, events.count)
        XCTAssertGreaterThanOrEqual(closeCount.value, 2)
        XCTAssertFalse(events.contains {
            $0.operation == .coordinatorDeinitClose
        }, "Failed initialization must not close the root descriptor again in deinit")
    }

    func testAcquireBusyAndErrorCleanupRecordCloseDiagnosticsOnce() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let diagnostics = POSIXDirectoryLockDiagnosticRecorder()
        let closeCount = POSIXDirectoryLockCloseCallCounter()
        let closeFailureGate = POSIXDirectoryLockCloseFailureGate()
        let closeSyscalls = POSIXDirectoryLockCloseSyscalls { descriptor in
            if closeFailureGate.isEnabled {
                closeCount.increment()
                let actual = POSIXDirectoryLockSyscallResult.capture { close(descriptor) }
                XCTAssertEqual(actual.returnValue, 0)
                return .init(returnValue: -1, errorCode: EINTR)
            }
            return .capture { close(descriptor) }
        }

        let holder = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let heldLease = try holder.acquire(exclusive: true)
        let contender = try POSIXDirectoryFileLock(
            rootURL: root,
            fileManager: .default,
            closeSyscalls: closeSyscalls,
            diagnosticHandler: { diagnostics.append($0) }
        )
        closeFailureGate.enable()
        XCTAssertNil(try contender.tryAcquire(exclusive: true))
        XCTAssertEqual(diagnostics.values, [POSIXDirectoryLockDiagnostic(
            operation: .acquireBusyClose,
            resource: .lockFileDescriptor,
            errorCode: EINTR
        )])
        XCTAssertEqual(closeCount.value, 1)
        heldLease.release()

        let errorDiagnostics = POSIXDirectoryLockDiagnosticRecorder()
        let errorCloseCount = POSIXDirectoryLockCloseCallCounter()
        let errorGate = POSIXDirectoryLockCloseFailureGate()
        let errorCloseSyscalls = POSIXDirectoryLockCloseSyscalls { descriptor in
            if errorGate.isEnabled {
                errorCloseCount.increment()
                let actual = POSIXDirectoryLockSyscallResult.capture { close(descriptor) }
                XCTAssertEqual(actual.returnValue, 0)
                return .init(returnValue: -1, errorCode: EINTR)
            }
            return .capture { close(descriptor) }
        }
        let failing = try POSIXDirectoryFileLock(
            rootURL: root,
            fileManager: .default,
            flockSyscalls: POSIXDirectoryLockFlockSyscalls { _, _ in
                .init(returnValue: -1, errorCode: EIO)
            },
            closeSyscalls: errorCloseSyscalls,
            diagnosticHandler: { errorDiagnostics.append($0) }
        )
        errorGate.enable()
        XCTAssertThrowsError(try failing.tryAcquire(exclusive: true)) { error in
            XCTAssertEqual(error as? POSIXDirectoryLockError, .lockFailed(EIO))
        }
        XCTAssertEqual(errorCloseCount.value, 1)
        XCTAssertEqual(errorDiagnostics.values, [POSIXDirectoryLockDiagnostic(
            operation: .acquireErrorClose,
            resource: .lockFileDescriptor,
            errorCode: EINTR
        )])
    }

    func testRootTraversalCloseFailuresAreDiagnosedWithoutRetry() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let diagnostics = POSIXDirectoryLockDiagnosticRecorder()
        let closeCount = POSIXDirectoryLockCloseCallCounter()
        let closeSyscalls = POSIXDirectoryLockCloseSyscalls { descriptor in
            closeCount.increment()
            let actual = POSIXDirectoryLockSyscallResult.capture { close(descriptor) }
            XCTAssertEqual(actual.returnValue, 0)
            return .init(returnValue: -1, errorCode: EINTR)
        }

        let coordinator = try POSIXDirectoryFileLock(
            rootURL: root,
            fileManager: .default,
            closeSyscalls: closeSyscalls,
            diagnosticHandler: { diagnostics.append($0) }
        )
        let traversalEvents = diagnostics.values.filter { $0.operation == .rootTraversalClose }
        XCTAssertFalse(traversalEvents.isEmpty)
        XCTAssertTrue(traversalEvents.allSatisfy {
            $0.resource == .rootDirectoryDescriptor && $0.errorCode == EINTR
        })
        XCTAssertEqual(closeCount.value, diagnostics.values.count)
        withExtendedLifetime(coordinator) {}
    }

    func testCoordinatorDeinitializationClosesFinalRootDescriptor() throws {
        let root = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        var finalRootDescriptor: Int32 = -1
        let live = POSIXRootDirectoryOpenSyscalls.live
        var syscalls = live
        syscalls.openRootCall = { flags in
            live.openRootCall(flags)
        }
        syscalls.openatCall = { directory, name, flags in
            let result = live.openatCall(directory, name, flags)
            if result.returnValue >= 0 {
                finalRootDescriptor = result.returnValue
            }
            return result
        }

        var coordinator: POSIXDirectoryFileLock? = try POSIXDirectoryFileLock(
            rootURL: root,
            fileManager: .default,
            rootDirectoryOpenSyscalls: syscalls
        )
        XCTAssertGreaterThanOrEqual(finalRootDescriptor, 0)
        XCTAssertNotEqual(fcntl(finalRootDescriptor, F_GETFD), -1)

        coordinator = nil

        errno = 0
        XCTAssertEqual(fcntl(finalRootDescriptor, F_GETFD), -1)
        XCTAssertEqual(errno, EBADF)
    }

}


private final class POSIXDirectoryLockCloseCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

private final class POSIXDirectoryLockCloseFailureGate: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false

    var isEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return enabled
    }

    func enable() {
        lock.lock()
        enabled = true
        lock.unlock()
    }
}

private final class POSIXDirectoryLockDiagnosticRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [POSIXDirectoryLockDiagnostic] = []

    var values: [POSIXDirectoryLockDiagnostic] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func append(_ diagnostic: POSIXDirectoryLockDiagnostic) {
        lock.lock()
        stored.append(diagnostic)
        lock.unlock()
    }
}

private final class LockAttemptErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: POSIXDirectoryLockError?
    var value: POSIXDirectoryLockError? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    func set(_ error: POSIXDirectoryLockError?) {
        lock.lock()
        stored = error
        lock.unlock()
    }
}

#if os(Linux)
private func makeLinuxExtendedACL(
    ownerPermissions: UInt16,
    namedUserPermissions: UInt16,
    groupPermissions: UInt16,
    maskPermissions: UInt16,
    otherPermissions: UInt16
) -> Data {
    var data = Data()
    func append16(_ value: UInt16) {
        var encoded = value.littleEndian
        withUnsafeBytes(of: &encoded) { data.append(contentsOf: $0) }
    }
    func append32(_ value: UInt32) {
        var encoded = value.littleEndian
        withUnsafeBytes(of: &encoded) { data.append(contentsOf: $0) }
    }
    append32(2)
    append16(0x01); append16(ownerPermissions); append32(UInt32.max)
    append16(0x02); append16(namedUserPermissions); append32(UInt32(geteuid() &+ 1))
    append16(0x04); append16(groupPermissions); append32(UInt32.max)
    append16(0x10); append16(maskPermissions); append32(UInt32.max)
    append16(0x20); append16(otherPermissions); append32(UInt32.max)
    return data
}
#endif
