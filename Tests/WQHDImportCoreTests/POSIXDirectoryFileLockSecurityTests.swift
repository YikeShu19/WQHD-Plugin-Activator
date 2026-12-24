import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import WQHDImportCore

final class POSIXDirectoryFileLockSecurityTests: XCTestCase {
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

    private func makeTemporaryDirectory() -> URL {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = parent.appendingPathComponent("root", isDirectory: true)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
