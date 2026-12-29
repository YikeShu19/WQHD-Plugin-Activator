import Foundation
import XCTest
import WQHDCoreByteViewPrototype
@testable import WQHDImportCore

private struct TestReportDigestFactory: DigestFactory {
    func makeSession() -> any DigestSession { TestReportDigestSession() }
}

private final class TestReportDigestSession: DigestSession {
    private var data = Data()
    func update(_ value: Data) throws { data.append(value) }
    func finalizeHexDigest() throws -> String {
        var output = ""
        for seed in [UInt64(14_695_981_039_346_656_037), 1_099_511_628_211, 7_807_847_782_466_372_322, 3_509_668_684_363_475_028] {
            var hash = seed
            for byte in data {
                hash ^= UInt64(byte)
                hash = hash &* 1_099_511_628_211
            }
            output += String(format: "%016llx", hash)
        }
        return output
    }
}

final class ReportStoreTests: XCTestCase {
    private func makeReport() -> InspectionReport {
        InspectionReport(
            fileName: "sample.dylib",
            byteCount: 4,
            kind: .unknown,
            facts: ["未匹配当前支持的文件签名。"],
            evidenceLevel: "E0"
        )
    }

    private func makeStore(_ root: URL) throws -> ReportStore {
        try ReportStore(
            rootURL: root.appendingPathComponent("reports", isDirectory: true),
            digestFactory: TestReportDigestFactory()
        )
    }

    func testReportStorePublishesAndReadsVerifiedEnvelopeAndPayload() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wqhd-report-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(root)
        let materialID = UUID()
        let batchID = UUID()
        let generation = UUID()
        let objectID = UUID()
        let digest = String(repeating: "a", count: 64)

        let reference = try store.publish(
            report: makeReport(), materialID: materialID, batchID: batchID,
            batchGeneration: generation, stagedObjectID: objectID,
            sourceSHA256: digest, sourceByteCount: 4
        )
        XCTAssertTrue(reference.isStructurallyValid)
        let decoded = try store.read(
            reference: reference, materialID: materialID, batchID: batchID,
            batchGeneration: generation, stagedObjectID: objectID,
            sourceSHA256: digest, sourceByteCount: 4
        )
        XCTAssertEqual(decoded, makeReport())
    }

    func testEnvelopeV1CompatibilityAndV2ObservationTimeValidation() throws {
        let ids = (UUID(), UUID(), UUID(), UUID(), UUID())
        let digest = String(repeating: "a", count: 64)
        let legacy = ReportEnvelope(reportID: ids.0, materialID: ids.1, batchID: ids.2,
            batchGeneration: ids.3, stagedObjectID: ids.4, sourceSHA256: digest,
            sourceByteCount: 4, reportSchemaVersion: 1, payloadByteCount: 10,
            payloadSHA256: digest, inspectorVersion: "legacy", rulesetVersion: "v1",
            createdAtMilliseconds: 100)
        XCTAssertEqual(legacy.envelopeSchemaVersion, 1)
        XCTAssertTrue(legacy.isStructurallyValid)
        let encoded = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(ReportEnvelope.self, from: encoded)
        XCTAssertNil(decoded.evidenceObservedAtMilliseconds)
        XCTAssertTrue(decoded.isStructurallyValid)
        let validV2 = ReportEnvelope(reportID: ids.0, materialID: ids.1, batchID: ids.2,
            batchGeneration: ids.3, stagedObjectID: ids.4, sourceSHA256: digest,
            sourceByteCount: 4, reportSchemaVersion: 1, payloadByteCount: 10,
            payloadSHA256: digest, inspectorVersion: "current", rulesetVersion: "v2",
            evidenceObservedAtMilliseconds: 90, createdAtMilliseconds: 100)
        XCTAssertEqual(validV2.envelopeSchemaVersion, 2)
        XCTAssertTrue(validV2.isStructurallyValid)
        let futureObservation = ReportEnvelope(reportID: ids.0, materialID: ids.1, batchID: ids.2,
            batchGeneration: ids.3, stagedObjectID: ids.4, sourceSHA256: digest,
            sourceByteCount: 4, reportSchemaVersion: 1, payloadByteCount: 10,
            payloadSHA256: digest, inspectorVersion: "current", rulesetVersion: "v2",
            evidenceObservedAtMilliseconds: 101, createdAtMilliseconds: 100)
        XCTAssertFalse(futureObservation.isStructurallyValid)
    }

    func testVerifiedReadKeepsSourceAndPayloadDigestsDistinct() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wqhd-report-verified-read-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(root)
        let materialID = UUID(), batchID = UUID(), generation = UUID(), stagedID = UUID()
        let sourceDigest = String(repeating: "a", count: 64)
        let reference = try store.publish(report: makeReport(), materialID: materialID,
            batchID: batchID, batchGeneration: generation, stagedObjectID: stagedID,
            sourceSHA256: sourceDigest, sourceByteCount: 4, evidenceObservedAtMilliseconds: 10)
        let material = ImportedMaterialRecord(id: materialID, batchID: batchID, selectionIndex: 0,
            createdAtMilliseconds: 1, safeDisplayName: "sample.dylib", declaredExtension: "dylib",
            byteCount: 4, sha256: sourceDigest, stagedObjectID: stagedID,
            transferStatus: .staged, inspectionStatus: .ready,
            reportPersistenceState: .persisted, reportReference: reference)
        let verified = try ReportReadCoordinator.readVerified(
            material: material, batchGeneration: generation, store: store)
        XCTAssertEqual(verified.envelope.sourceSHA256, sourceDigest)
        XCTAssertEqual(verified.reference.payloadSHA256, verified.envelope.payloadSHA256)
        XCTAssertEqual(verified.reference.envelopeSHA256, reference.envelopeSHA256)
        XCTAssertNotEqual(verified.envelope.sourceSHA256, verified.envelope.payloadSHA256)
    }

    func testReportStoreRejectsIdentityMismatchWithoutDeletingObject() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wqhd-report-identity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(root)
        let materialID = UUID()
        let batchID = UUID()
        let generation = UUID()
        let objectID = UUID()
        let digest = String(repeating: "b", count: 64)
        let reference = try store.publish(
            report: makeReport(), materialID: materialID, batchID: batchID,
            batchGeneration: generation, stagedObjectID: objectID,
            sourceSHA256: digest, sourceByteCount: 4
        )

        XCTAssertThrowsError(try store.read(
            reference: reference, materialID: UUID(), batchID: batchID,
            batchGeneration: generation, stagedObjectID: objectID,
            sourceSHA256: digest, sourceByteCount: 4
        )) { error in
            XCTAssertEqual(error as? ReportStoreError, .identityMismatch)
        }
        XCTAssertEqual(try store.recoverOrphans { Set([reference.reportID]) }.removedOrphanCount, 0)
    }

    func testReportStoreRejectsSymlinkPayloadWithoutFollowingTarget() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wqhd-report-symlink-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(root)
        let materialID = UUID()
        let batchID = UUID()
        let generation = UUID()
        let objectID = UUID()
        let digest = String(repeating: "e", count: 64)
        let reference = try store.publish(
            report: makeReport(), materialID: materialID, batchID: batchID,
            batchGeneration: generation, stagedObjectID: objectID,
            sourceSHA256: digest, sourceByteCount: 4
        )
        let outside = root.appendingPathComponent("outside.json")
        try Data("must not be followed".utf8).write(to: outside)
        let payload = root.appendingPathComponent("reports/objects")
            .appendingPathComponent(reference.reportID.uuidString.lowercased())
            .appendingPathComponent("payload.json")
        try FileManager.default.removeItem(at: payload)
        try FileManager.default.createSymbolicLink(at: payload, withDestinationURL: outside)

        XCTAssertThrowsError(try store.read(
            reference: reference, materialID: materialID, batchID: batchID,
            batchGeneration: generation, stagedObjectID: objectID,
            sourceSHA256: digest, sourceByteCount: 4
        )) { error in
            XCTAssertEqual(error as? ReportStoreError, .unsafeFilesystemObject)
        }
        XCTAssertEqual(try Data(contentsOf: outside), Data("must not be followed".utf8))
    }

    func testTerminalSummaryRetainsH2ReportReferenceAfterCurrentMaterialDeletion() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wqhd-report-h2-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(root)
        let materialID = UUID()
        let batchID = UUID()
        let generation = UUID()
        let objectID = UUID()
        let digest = String(repeating: "c", count: 64)
        let reference = try store.publish(
            report: makeReport(), materialID: materialID, batchID: batchID,
            batchGeneration: generation, stagedObjectID: objectID,
            sourceSHA256: digest, sourceByteCount: 4
        )
        let material = ImportedMaterialRecord(
            id: materialID, batchID: batchID, selectionIndex: 0,
            createdAtMilliseconds: 1, safeDisplayName: "sample.dylib",
            declaredExtension: "dylib", byteCount: 4, sha256: digest,
            stagedObjectID: objectID, transferStatus: .staged, inspectionStatus: .ready,
            reportPersistenceState: .persisted, reportReference: reference
        )
        let outcome = try TerminalBatchOutcome(
            status: .completed, batchID: batchID, generation: generation,
            requestedItemCount: 1, cancellationRequestID: nil,
            materials: [material], issues: []
        )
        let historical = try XCTUnwrap(TerminalBatchOutcome.validatedHistoricalMaterials(outcome)?.first)
        XCTAssertEqual(historical.reportReference, reference)

        let snapshot = InventorySnapshot(
            batches: [ImportBatchRecord(
                id: batchID, generation: generation, createdAtMilliseconds: 1,
                requestedItemCount: 1, status: .completed, materialIDs: [materialID],
                issueIDs: [], terminalOutcome: outcome
            )],
            materials: [material],
            issues: []
        )
        let repositoryRoot = root.appendingPathComponent("inventory", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryRoot, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(snapshot).write(to: repositoryRoot.appendingPathComponent("inventory-v1.json"))

        let repository = try JSONInventoryRepository(directoryURL: repositoryRoot)
        let lease = try repository.acquireBatchMaintenanceLease(batchID: batchID)
        _ = try repository.removeMaterial(id: materialID, maintenanceLease: lease)
        lease.release()

        let recovery = try ReportRecoveryCoordinator.recover(store: store, repository: repository)
        XCTAssertFalse(recovery.skippedBecauseReferenceAuditFailed)
        XCTAssertEqual(recovery.removedOrphanCount, 0)
        let retained = try XCTUnwrap(TerminalBatchOutcome.validatedHistoricalMaterials(
            try XCTUnwrap(repository.loadSnapshot().batches.first?.terminalOutcome)
        )?.first)
        XCTAssertEqual(try ReportReadCoordinator.read(
            material: retained, batchGeneration: generation, store: store
        ), makeReport())
    }

    func testEpochThreeInventoryMigrationPreservesTerminalSummaryBytes() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wqhd-report-migration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let batchID = UUID()
        let generation = UUID()
        let outcome = try TerminalBatchOutcome(
            status: .completed, batchID: batchID, generation: generation,
            requestedItemCount: 0, cancellationRequestID: nil, materials: [], issues: []
        )
        let batch = ImportBatchRecord(
            id: batchID, generation: generation, createdAtMilliseconds: 1,
            requestedItemCount: 0, status: .completed, materialIDs: [], issueIDs: [],
            terminalOutcome: outcome
        )
        let old = InventorySnapshot(
            schemaVersion: 2, writerProtocolEpoch: 3,
            batches: [batch], materials: [], issues: []
        )
        let originalSummary = outcome.canonicalSummary
        let originalFingerprint = outcome.summaryFingerprint
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(old).write(to: root.appendingPathComponent("inventory-v1.json"))
        let repository = try JSONInventoryRepository(directoryURL: root)
        let migrated = try XCTUnwrap(repository.loadSnapshot().batches.first?.terminalOutcome)
        XCTAssertEqual(try repository.loadSnapshot().writerProtocolEpoch, 4)
        XCTAssertEqual(migrated.canonicalSummary, originalSummary)
        XCTAssertEqual(migrated.summaryFingerprint, originalFingerprint)
    }

    func testLegacyMaterialJSONDefaultsReportFieldsToNotRequested() throws {
        let id = UUID()
        let batchID = UUID()
        let json = """
        {
          "id": "\(id.uuidString)",
          "batchID": "\(batchID.uuidString)",
          "selectionIndex": 0,
          "createdAtMilliseconds": 1,
          "safeDisplayName": "legacy.dylib",
          "declaredExtension": "dylib",
          "reportedByteCount": 4,
          "byteCount": 4,
          "sha256": "\(String(repeating: "d", count: 64))",
          "stagedObjectID": "\(UUID().uuidString)",
          "transferStatus": "staged",
          "inspectionStatus": "ready"
        }
        """.data(using: .utf8)!
        let material = try JSONDecoder().decode(ImportedMaterialRecord.self, from: json)
        XCTAssertEqual(material.reportPersistenceState, .notRequested)
        XCTAssertNil(material.reportReference)
    }

    func testReadyMaterialWithReportPersistenceFailureDerivesCompletedWithIssues() {
        let outcome = MaterialOutcome(
            transfer: .staged, inspection: .ready, reportPersistenceState: .persistenceFailed
        )
        XCTAssertEqual(
            ImportBatchStateDeriver.derive(
                requestedItemCount: 1, outcomes: [outcome],
                isCancelled: false, isImporting: false
            ),
            .completedWithIssues
        )
    }
}
