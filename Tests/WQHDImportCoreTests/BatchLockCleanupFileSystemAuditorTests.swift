import Foundation
import XCTest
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


    func testFIFOMManifestIsRejectedWithoutBlocking() throws {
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
            ".wqhd-batch-\\(UUID().uuidString.lowercased()).lock"
        )
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsideFile)

        let result = BatchLockCleanupFileSystemAuditor.inspect(directoryURL: root)

        XCTAssertEqual(result.failure, .lockEntryNotRegular)
        XCTAssertEqual(result.plan.status, .blockedFailClosed)
        XCTAssertEqual(result.plan.candidateCount, 0)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wqhd-cleanup-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
}
