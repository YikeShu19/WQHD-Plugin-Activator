import Foundation
import XCTest
import WQHDCoreByteViewPrototype
@testable import WQHDImportCore

private struct MaterialSetTestDigestFactory: DigestFactory {
    func makeSession() -> any DigestSession { MaterialSetTestDigestSession() }
}

private final class MaterialSetTestDigestSession: DigestSession {
    private var data = Data()
    func update(_ value: Data) throws { data.append(value) }
    func finalizeHexDigest() throws -> String {
        var output = ""
        for seed in [UInt64(14_695_981_039_346_656_037), 1_099_511_628_211,
                     7_807_847_782_466_372_322, 3_509_668_684_363_475_028] {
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

private final class MaterialSetSnapshotRepository: InventoryRepository, @unchecked Sendable {
    let snapshot: InventorySnapshot
    init(_ snapshot: InventorySnapshot) { self.snapshot = snapshot }
    func loadSnapshot() throws -> InventorySnapshot { snapshot }
    func beginBatchAndAcquireActivity(_ batch: ImportBatchRecord) throws -> InventoryBatchActivityLease { fatalError("unused") }
    func beginBatchAndAcquireActivity(_ batch: ImportBatchRecord, initialMaterials: [ImportedMaterialRecord]) throws -> InventoryBatchActivityLease { fatalError("unused") }
    func markMaterialReading(materialID: UUID, generation: UUID) throws { fatalError("unused") }
    func reconcileInterruptedBatches() throws -> Int { fatalError("unused") }
    func requestCancellation(batchID: UUID, generation: UUID, requestID: UUID) throws -> CancellationRequestResult { fatalError("unused") }
    func commitOutcome(_ material: ImportedMaterialRecord, issue: ImportIssueRecord?, generation: UUID) throws { fatalError("unused") }
    func commitCancelledOutcome(_ material: ImportedMaterialRecord, generation: UUID) throws { fatalError("unused") }
    func commitTerminalBatch(batchID: UUID, generation: UUID, status: ImportBatchStatus) throws { fatalError("unused") }
    func acquireBatchMaintenanceLease(batchID: UUID) throws -> InventoryBatchMaintenanceLease { fatalError("unused") }
    func removeMaterial(id: UUID, maintenanceLease: InventoryBatchMaintenanceLease) throws -> RemovalResult { fatalError("unused") }
    func removeMaterial(id: UUID) throws -> RemovalResult { fatalError("unused") }
    func referencedStagedObjectIDs() throws -> Set<UUID> { fatalError("unused") }
}

final class MaterialSetAnalysisCoordinatorTests: XCTestCase {
    private func makeReport(_ name: String = "libSample.dylib") -> InspectionReport {
        InspectionReport(fileName: name, byteCount: 4, kind: .unknown,
                         facts: ["未匹配当前支持的文件签名。"], evidenceLevel: "E0")
    }

    private func makeStore(_ root: URL) throws -> ReportStore {
        try ReportStore(rootURL: root.appendingPathComponent("reports", isDirectory: true),
                        digestFactory: MaterialSetTestDigestFactory())
    }

    private func makePersistedMaterial(batchID: UUID, generation: UUID,
                                       store: ReportStore, name: String = "libSample.dylib") throws -> ImportedMaterialRecord {
        let materialID = UUID()
        let objectID = UUID()
        let digest = String(repeating: "a", count: 64)
        let reference = try store.publish(
            report: makeReport(name), materialID: materialID, batchID: batchID,
            batchGeneration: generation, stagedObjectID: objectID,
            sourceSHA256: digest, sourceByteCount: 4
        )
        return ImportedMaterialRecord(
            id: materialID, batchID: batchID, selectionIndex: 0,
            createdAtMilliseconds: 10, safeDisplayName: name, declaredExtension: "dylib",
            byteCount: 4, sha256: digest, stagedObjectID: objectID,
            transferStatus: .staged, inspectionStatus: .ready,
            reportPersistenceState: .persisted, reportReference: reference
        )
    }

    func testInspectionExecutionResultRejectsMismatchedProductionPairs() {
        let report = makeReport()
        XCTAssertTrue(InspectionExecutionResult(
            inspectionStatus: .ready, reportProductionState: .produced, report: report
        ).isConsistent)
        XCTAssertFalse(InspectionExecutionResult(
            inspectionStatus: .ready, reportProductionState: .produced, report: nil
        ).isConsistent)
        XCTAssertFalse(InspectionExecutionResult(
            inspectionStatus: .ready, reportProductionState: .notRequested, report: report
        ).isConsistent)
        XCTAssertFalse(InspectionExecutionResult(
            inspectionStatus: .ready, reportProductionState: .notProduced, report: report
        ).isConsistent)
        XCTAssertTrue(InspectionExecutionResult(
            inspectionStatus: .unsupported, reportProductionState: .notProduced, report: nil
        ).isConsistent)
    }

    func testCoordinatorKeepsReportPersistenceFailureInCoverage() throws {
        let batchID = UUID()
        let generation = UUID()
        let materialID = UUID()
        let material = ImportedMaterialRecord(
            id: materialID, batchID: batchID, selectionIndex: 0,
            createdAtMilliseconds: 1, safeDisplayName: "broken.dylib",
            declaredExtension: "dylib", byteCount: 4, sha256: String(repeating: "b", count: 64),
            stagedObjectID: UUID(), transferStatus: .staged, inspectionStatus: .ready,
            reportPersistenceState: .persistenceFailed
        )
        let batch = ImportBatchRecord(
            id: batchID, generation: generation, createdAtMilliseconds: 1,
            requestedItemCount: 1, status: .completedWithIssues, materialIDs: [materialID]
        )
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(root)
        let repository = MaterialSetSnapshotRepository(InventorySnapshot(batches: [batch], materials: [material]))
        let result = try MaterialSetAnalysisCoordinator.analyzeCurrentBatch(
            batchID: batchID, repository: repository, reportStore: store
        )
        XCTAssertEqual(result.items.first?.coverageState, .reportPersistenceFailed)
        XCTAssertEqual(result.coverage.includedReportCount, 0)
        XCTAssertFalse(result.coverage.isComplete)
        XCTAssertTrue(result.analysis.files.isEmpty)
    }

    func testCurrentAnalysisDoesNotResurrectDeletedMaterialButHistoricalH2Does() throws {
        let batchID = UUID()
        let generation = UUID()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(root)
        let material = try makePersistedMaterial(batchID: batchID, generation: generation, store: store)
        let outcome = try TerminalBatchOutcome(
            status: .completed, batchID: batchID, generation: generation,
            requestedItemCount: 1, cancellationRequestID: nil,
            materials: [material], issues: []
        )
        let batch = ImportBatchRecord(
            id: batchID, generation: generation, createdAtMilliseconds: 1,
            requestedItemCount: 1, status: .completed,
            materialIDs: [], terminalOutcome: outcome
        )
        let repository = MaterialSetSnapshotRepository(InventorySnapshot(batches: [batch], materials: []))
        let current = try MaterialSetAnalysisCoordinator.analyzeCurrentBatch(
            batchID: batchID, repository: repository, reportStore: store
        )
        let historical = try MaterialSetAnalysisCoordinator.analyzeHistoricalBatch(
            batchID: batchID, repository: repository, reportStore: store
        )
        XCTAssertTrue(current.items.isEmpty)
        XCTAssertEqual(current.coverage.missingMaterialCount, 1)
        XCTAssertTrue(current.analysis.files.isEmpty)
        XCTAssertFalse(current.coverage.isComplete)
        XCTAssertEqual(historical.scope, .historicalTerminalSnapshot)
        XCTAssertEqual(historical.analysis.files.count, 1)
        XCTAssertTrue(historical.coverage.isComplete)
    }

    func testCoverageJSONAndMarkdownExportsAreDeterministicAndBounded() throws {
        let batchID = UUID()
        let generation = UUID()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(root)
        let material = try makePersistedMaterial(batchID: batchID, generation: generation,
                                                 store: store, name: "unsafe|name.dylib")
        let batch = ImportBatchRecord(
            id: batchID, generation: generation, createdAtMilliseconds: 1,
            requestedItemCount: 1, status: .completed, materialIDs: [material.id]
        )
        let repository = MaterialSetSnapshotRepository(InventorySnapshot(batches: [batch], materials: [material]))
        let result = try MaterialSetAnalysisCoordinator.analyzeCurrentBatch(
            batchID: batchID, repository: repository, reportStore: store
        )
        let encoded = try InspectionReportExporter.encodeJSON(result)
        XCTAssertEqual(encoded, try InspectionReportExporter.encodeJSON(result))
        XCTAssertEqual(try MaterialSetAnalysisResult.decodeValidatedJSON(encoded), result)
        let markdown = try InspectionReportExporter.renderMarkdown(result)
        XCTAssertTrue(markdown.contains("覆盖完整：是"))
        XCTAssertTrue(markdown.contains("路径来源：displayNameOnly"))
        XCTAssertTrue(markdown.contains("unsafe"))
        XCTAssertTrue(markdown.contains("name"))
        XCTAssertTrue(markdown.contains("dylib"))
        XCTAssertFalse(markdown.contains("unsafe|name.dylib"))
        XCTAssertLessThanOrEqual(markdown.utf8.count, InspectionReportExporter.maximumMaterialSetMarkdownBytes)
    }
    func testOneUnreadableReportDoesNotDiscardOtherMaterials() throws {
        let batchID = UUID()
        let generation = UUID()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try makeStore(root)
        let first = try makePersistedMaterial(batchID: batchID, generation: generation,
                                              store: store, name: "first.dylib")
        let secondBase = try makePersistedMaterial(batchID: batchID, generation: generation,
                                                   store: store, name: "second.dylib")
        let second = ImportedMaterialRecord(
            id: secondBase.id, batchID: batchID, selectionIndex: 1,
            createdAtMilliseconds: secondBase.createdAtMilliseconds,
            safeDisplayName: secondBase.safeDisplayName,
            declaredExtension: secondBase.declaredExtension,
            byteCount: secondBase.byteCount, sha256: secondBase.sha256,
            stagedObjectID: secondBase.stagedObjectID,
            transferStatus: secondBase.transferStatus,
            inspectionStatus: secondBase.inspectionStatus,
            reportPersistenceState: secondBase.reportPersistenceState,
            reportReference: secondBase.reportReference
        )
        let brokenID = try XCTUnwrap(second.reportReference?.reportID)
        let payload = root.appendingPathComponent("reports/objects")
            .appendingPathComponent(brokenID.uuidString.lowercased())
            .appendingPathComponent("payload.json")
        try FileManager.default.removeItem(at: payload)

        let batch = ImportBatchRecord(
            id: batchID, generation: generation, createdAtMilliseconds: 1,
            requestedItemCount: 2, status: .completedWithIssues,
            materialIDs: [first.id, second.id]
        )
        let repository = MaterialSetSnapshotRepository(
            InventorySnapshot(batches: [batch], materials: [first, second])
        )
        let result = try MaterialSetAnalysisCoordinator.analyzeCurrentBatch(
            batchID: batchID, repository: repository, reportStore: store
        )
        XCTAssertEqual(result.analysis.files.count, 1)
        XCTAssertEqual(result.coverage.includedReportCount, 1)
        XCTAssertEqual(result.coverage.excludedMaterialCount, 1)
        XCTAssertFalse(result.coverage.isComplete)
        XCTAssertTrue(result.items.contains { $0.coverageState == .included })
        XCTAssertTrue(result.items.contains { $0.coverageState == .reportReadFailed })
    }

}
