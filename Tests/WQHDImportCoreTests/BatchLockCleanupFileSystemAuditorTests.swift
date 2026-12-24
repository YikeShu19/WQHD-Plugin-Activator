import Foundation
import XCTest
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import WQHDImportCore

final class BatchLockCleanupFileSystemAuditorTests: XCTestCase {
    func testReadsValidManifestAndDirectoryWithoutMutatingEither() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try JSONEncoder().encode(InventorySnapshot())
        try manifest.write(to: root.appendingPathComponent("inventory-v1.json"))
        let lockName = ".wqhd-batch-\(UUID().uuidString.lowercased()).lock"
        let lockURL = root.appendingPathComponent(lockName)
        XCTAssertTrue(FileManager.default.createFile(atPath: lockURL.path, contents: Data()))

        let before = try Set(FileManager.default.contentsOfDirectory(atPath: root.path))
        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root)
        let after = try Set(FileManager.default.contentsOfDirectory(atPath: root.path))

        XCTAssertNil(result.failure)
        XCTAssertEqual(result.plan.status, .ready)
        XCTAssertEqual(result.plan.candidateCount, 0)
        XCTAssertEqual(result.plan.entries.first?.reason, .orphanLockFile)
        XCTAssertEqual(result.plan.lockActivity, .unprobed)
        XCTAssertEqual(before, after)
    }

    func testMissingManifestFailsClosedWithoutCreatingOne() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let lockName = ".wqhd-batch-\(UUID().uuidString.lowercased()).lock"
        XCTAssertTrue(FileManager.default.createFile(
            atPath: root.appendingPathComponent(lockName).path,
            contents: Data()
        ))

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root)

        XCTAssertEqual(result.failure, .manifestMissing)
        XCTAssertEqual(result.plan.blockReason, .missingManifest)
        XCTAssertEqual(result.plan.candidateCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("inventory-v1.json").path
        ))
    }

    func testSymlinkManifestIsRejectedWithoutFollowingIt() throws {
        let root = try makeTemporaryDirectory()
        let outside = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let outsideManifest = outside.appendingPathComponent("manifest.json")
        try JSONEncoder().encode(InventorySnapshot()).write(to: outsideManifest)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("inventory-v1.json"),
            withDestinationURL: outsideManifest
        )

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root)

        XCTAssertEqual(result.failure, .manifestNotRegular)
        XCTAssertEqual(result.plan.status, .blockedFailClosed)
        XCTAssertEqual(result.plan.candidateCount, 0)
    }

    func testDirectoryManifestIsRejectedAsNonRegular() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("inventory-v1.json"),
            withIntermediateDirectories: false
        )

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root)

        XCTAssertEqual(result.failure, .manifestNotRegular)
        XCTAssertEqual(result.plan.blockReason, .unreadableManifest)
        XCTAssertEqual(result.plan.candidateCount, 0)
    }

    func testInvalidAndOversizedManifestFailClosed() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifestURL = root.appendingPathComponent("inventory-v1.json")

        try Data("{".utf8).write(to: manifestURL)
        let invalid = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root)
        XCTAssertEqual(invalid.failure, .manifestInvalid)
        XCTAssertEqual(invalid.plan.blockReason, .invalidManifest)
        XCTAssertEqual(invalid.plan.candidateCount, 0)

        try Data(repeating: 0x41, count: 128).write(to: manifestURL)
        let oversized = BatchLockCleanupFileSystemAuditor.inspect(
            directoryURL: root,
            maximumManifestBytes: 64
        )
        XCTAssertEqual(oversized.failure, .manifestTooLarge)
        XCTAssertEqual(oversized.plan.blockReason, .unreadableManifest)
        XCTAssertEqual(oversized.plan.candidateCount, 0)
    }

    func testSymlinkRootIsRejected() throws {
        let realRoot = try makeTemporaryDirectory()
        let parent = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: realRoot)
            try? FileManager.default.removeItem(at: parent)
        }
        let link = parent.appendingPathComponent("root-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: realRoot)

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: link)

        XCTAssertEqual(result.failure, .rootUnavailable)
        XCTAssertEqual(result.plan.status, .blockedFailClosed)
        XCTAssertEqual(result.plan.candidateCount, 0)
    }


    func testFIFOManifestIsRejectedWithoutBlocking() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let fifo = root.appendingPathComponent("inventory-v1.json")
        let status = fifo.path.withCString { path in
            mkfifo(path, mode_t(0o600))
        }
        XCTAssertEqual(status, 0)

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root)

        XCTAssertEqual(result.failure, .manifestNotRegular)
        XCTAssertEqual(result.plan.status, .blockedFailClosed)
        XCTAssertEqual(result.plan.candidateCount, 0)
    }

    func testSymlinkLockEntryIsRejectedWithoutFollowingIt() throws {
        let root = try makeTemporaryDirectory()
        let outside = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let outsideFile = outside.appendingPathComponent("external.lock")
        try Data().write(to: outsideFile)
        let link = root.appendingPathComponent(
            ".wqhd-batch-\(UUID().uuidString.lowercased()).lock"
        )
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsideFile)

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root)

        XCTAssertEqual(result.failure, .lockEntryNotRegular)
        XCTAssertEqual(result.plan.status, .blockedFailClosed)
        XCTAssertEqual(result.plan.candidateCount, 0)
    }


    func testIntermediateParentSymlinkIsRejected() throws {
        let outside = try makeTemporaryDirectory()
        let parent = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: outside)
            try? FileManager.default.removeItem(at: parent)
        }
        let realChild = outside.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: realChild, withIntermediateDirectories: false)
        let middleLink = parent.appendingPathComponent("middle")
        try FileManager.default.createSymbolicLink(at: middleLink, withDestinationURL: outside)
        let pathThroughParentLink = middleLink.appendingPathComponent("child", isDirectory: true)

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: pathThroughParentLink)

        XCTAssertEqual(result.failure, .rootUnavailable)
        XCTAssertEqual(result.plan.status, .blockedFailClosed)
        XCTAssertEqual(result.plan.candidateCount, 0)
    }

    func testHardLinkedManifestIsRejected() throws {
        let root = try makeTemporaryDirectory()
        let outside = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let manifest = root.appendingPathComponent("inventory-v1.json")
        let externalLink = outside.appendingPathComponent("manifest-alias.json")
        try JSONEncoder().encode(InventorySnapshot()).write(to: manifest)
        let linkStatus = manifest.path.withCString { source in
            externalLink.path.withCString { destination in link(source, destination) }
        }
        XCTAssertEqual(linkStatus, 0)

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root)

        XCTAssertEqual(result.failure, .manifestHardLinked)
        XCTAssertEqual(result.plan.status, .blockedFailClosed)
        XCTAssertEqual(result.plan.candidateCount, 0)
    }

    func testHardLinkedLockEntryIsRejected() throws {
        let root = try makeTemporaryDirectory()
        let outside = try makeTemporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        try JSONEncoder().encode(InventorySnapshot()).write(to: root.appendingPathComponent("inventory-v1.json"))
        let lockName = ".wqhd-batch-\(UUID().uuidString.lowercased()).lock"
        let lock = root.appendingPathComponent(lockName)
        let externalLink = outside.appendingPathComponent("lock-alias")
        XCTAssertTrue(FileManager.default.createFile(atPath: lock.path, contents: Data()))
        let linkStatus = lock.path.withCString { source in
            externalLink.path.withCString { destination in link(source, destination) }
        }
        XCTAssertEqual(linkStatus, 0)

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root)

        XCTAssertEqual(result.failure, .lockEntryHardLinked)
        XCTAssertEqual(result.plan.status, .blockedFailClosed)
        XCTAssertEqual(result.plan.candidateCount, 0)
    }

    func testRootOpenPermissionFailureCanBeInjectedDeterministically() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let operations = BatchLockCleanupFileSystemAuditor.FileSystemOperations(
            openRoot: { _ in errno = EACCES; return -1 },
            readDirectory: { _ in [] }
        )

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root, operations: operations)

        XCTAssertEqual(result.failure, .rootUnavailable)
        XCTAssertEqual(result.plan.status, .blockedFailClosed)
        XCTAssertEqual(result.plan.candidateCount, 0)
    }

    func testDirectoryEnumerationFailureCanBeInjectedDeterministically() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let operations = BatchLockCleanupFileSystemAuditor.FileSystemOperations(
            openRoot: { _ in open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC) },
            readDirectory: { _ in throw BatchLockCleanupFileSystemAuditFailure.directoryEnumerationFailed }
        )

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root, operations: operations)

        XCTAssertEqual(result.failure, .directoryEnumerationFailed)
        XCTAssertEqual(result.plan.status, .blockedFailClosed)
        XCTAssertEqual(result.plan.candidateCount, 0)
    }

    func testManifestIdentityComparisonRejectsReplacement() {
        var preflight = stat()
        preflight.st_dev = 7
        preflight.st_ino = 11
        preflight.st_mode = mode_t(S_IFREG)
        preflight.st_nlink = 1
        var opened = preflight

        XCTAssertTrue(BatchLockCleanupFileSystemAuditor.hasSameFileIdentity(preflight: preflight, opened: opened))
        opened.st_ino = 12
        XCTAssertFalse(BatchLockCleanupFileSystemAuditor.hasSameFileIdentity(preflight: preflight, opened: opened))
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wqhd-cleanup-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        // Foundation's URL symlink resolver may preserve platform aliases on Darwin.
        // realpath gives this fixture the physical absolute path; production input is
        // still checked component-by-component and is never canonicalized by the auditor.
        guard let physicalPath = url.path.withCString({ realpath($0, nil) }) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { free(physicalPath) }
        return URL(fileURLWithPath: String(cString: physicalPath), isDirectory: true)
    }
}
