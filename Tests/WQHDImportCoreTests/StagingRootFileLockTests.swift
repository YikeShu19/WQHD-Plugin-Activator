import Foundation
import XCTest
@testable import WQHDImportCore

final class POSIXDirectoryFileLockTests: XCTestCase {
    func testNonblockingExclusiveLockReportsBusyAndCanBeReacquiredAfterRelease() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let second = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let held = try first.acquire(exclusive: true)
        XCTAssertNil(try second.tryAcquire(exclusive: true))

        held.release()
        let reacquired = try second.tryAcquire(exclusive: true)
        XCTAssertNotNil(reacquired)
        reacquired?.release()
    }

    func testIndependentStoreLocksSerializeExclusiveAccessToSameRoot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let firstCoordinator = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let secondCoordinator = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let firstLease = try firstCoordinator.acquire(exclusive: true)
        let attempted = DispatchSemaphore(value: 0)
        let observedBusy = LockAttemptObservation()
        let finished = DispatchSemaphore(value: 0)

        DispatchQueue.global().async {
            let probe: POSIXFileLockLease?
            do {
                probe = try secondCoordinator.tryAcquire(exclusive: true)
            } catch {
                observedBusy.set(false)
                attempted.signal()
                return
            }
            observedBusy.set(probe == nil)
            probe?.release()
            attempted.signal()

            let lease = try? secondCoordinator.acquire(exclusive: true)
            finished.signal()
            withExtendedLifetime(lease) {}
        }

        XCTAssertEqual(attempted.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(observedBusy.value)
        XCTAssertEqual(finished.wait(timeout: .now() + 0.15), .timedOut)
        firstLease.release()
        XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
    }


    func testDirectoryAtLockFilePathFailsClosedWithPOSIXLockError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let lockPath = root.appendingPathComponent(".wqhd-staging.lock")
        try FileManager.default.createDirectory(at: lockPath, withIntermediateDirectories: false)

        let coordinator = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        XCTAssertThrowsError(try coordinator.acquire(exclusive: true)) { error in
            guard case POSIXDirectoryLockError.openFailed = error else {
                return XCTFail("Expected POSIX open failure, received \(error)")
            }
        }
    }


    #if os(Linux)
    func testActiveImportTransactionBlocksIndependentRecoveryProcess() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let flockPath = "/usr/bin/flock"
        guard FileManager.default.isExecutableFile(atPath: flockPath) else {
            throw XCTSkip("The Linux flock utility is unavailable in this runner.")
        }

        let store = try LocalStagingStore(
            rootURL: root,
            capacityProvider: RecoveryBarrierTestCapacityProvider(),
            digestFactory: RecoveryBarrierTestDigestFactory()
        )
        let transaction = try store.beginImportTransaction()
        let lockPath = root.appendingPathComponent(".wqhd-recovery-barrier.lock").path

        let blockedProcess = Process()
        blockedProcess.executableURL = URL(fileURLWithPath: flockPath)
        blockedProcess.arguments = ["-n", lockPath, "true"]
        try blockedProcess.run()
        blockedProcess.waitUntilExit()
        XCTAssertNotEqual(blockedProcess.terminationStatus, 0)

        transaction.release()

        let availableProcess = Process()
        availableProcess.executableURL = URL(fileURLWithPath: flockPath)
        availableProcess.arguments = ["-n", lockPath, "true"]
        try availableProcess.run()
        availableProcess.waitUntilExit()
        XCTAssertEqual(availableProcess.terminationStatus, 0)
    }

    func testIndependentProcessObservesExclusiveDirectoryLock() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let flockPath = "/usr/bin/flock"
        guard FileManager.default.isExecutableFile(atPath: flockPath) else {
            throw XCTSkip("The Linux flock utility is unavailable in this runner.")
        }

        let coordinator = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let lockPath = root.appendingPathComponent(".wqhd-staging.lock").path
        let lease = try coordinator.acquire(exclusive: true)

        let blockedProcess = Process()
        blockedProcess.executableURL = URL(fileURLWithPath: flockPath)
        blockedProcess.arguments = ["-n", lockPath, "true"]
        try blockedProcess.run()
        blockedProcess.waitUntilExit()
        XCTAssertNotEqual(blockedProcess.terminationStatus, 0)

        lease.release()

        let availableProcess = Process()
        availableProcess.executableURL = URL(fileURLWithPath: flockPath)
        availableProcess.arguments = ["-n", lockPath, "true"]
        try availableProcess.run()
        availableProcess.waitUntilExit()
        XCTAssertEqual(availableProcess.terminationStatus, 0)
    }
    #endif

    func testSharedReadersCanOverlapButExclusiveAccessWaits() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let coordinatorA = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let coordinatorB = try POSIXDirectoryFileLock(rootURL: root, fileManager: .default)
        let readerA = try coordinatorA.acquire(exclusive: false)
        let readerB = try coordinatorB.acquire(exclusive: false)
        let attempted = DispatchSemaphore(value: 0)
        let observedBusy = LockAttemptObservation()
        let finished = DispatchSemaphore(value: 0)

        DispatchQueue.global().async {
            let probe: POSIXFileLockLease?
            do {
                probe = try coordinatorB.tryAcquire(exclusive: true)
            } catch {
                observedBusy.set(false)
                attempted.signal()
                return
            }
            observedBusy.set(probe == nil)
            probe?.release()
            attempted.signal()

            let lease = try? coordinatorB.acquire(exclusive: true)
            finished.signal()
            withExtendedLifetime(lease) {}
        }

        XCTAssertEqual(attempted.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(observedBusy.value)
        XCTAssertEqual(finished.wait(timeout: .now() + 0.15), .timedOut)
        readerA.release()
        XCTAssertEqual(finished.wait(timeout: .now() + 0.15), .timedOut)
        readerB.release()
        XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
    }
}

private struct RecoveryBarrierTestCapacityProvider: StorageCapacityProvider {
    func availableBytes() throws -> Int64? { 1_000_000 }
}

private struct RecoveryBarrierTestDigestFactory: DigestFactory {
    func makeSession() -> any DigestSession { RecoveryBarrierTestDigestSession() }
}

private final class RecoveryBarrierTestDigestSession: DigestSession {
    func update(_ data: Data) throws {}
    func finalizeHexDigest() throws -> String { String(repeating: "c", count: 64) }
}


private final class LockAttemptObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = false

    var value: Bool {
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
