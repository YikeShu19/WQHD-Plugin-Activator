import Foundation
import XCTest
import WQHDCoreByteViewPrototype
@testable import WQHDImportCore

private struct ReportIntegrationDigestFactory: DigestFactory {
    func makeSession() -> any DigestSession { ReportIntegrationDigestSession() }
}

private final class ReportIntegrationDigestSession: DigestSession {
    private var bytes = Data()

    func update(_ data: Data) throws {
        bytes.append(data)
    }

    func finalizeHexDigest() throws -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        let word = String(format: "%016llx", hash)
        return String(repeating: word, count: 4)
    }
}

private struct ReportIntegrationCapacityProvider: StorageCapacityProvider {
    let capacity: Int64
    func availableBytes() throws -> Int64? { capacity }
}

private final class ReportIntegrationReader: CoordinatedByteReader {
    private let data: Data
    private var offset = 0

    init(data: Data) { self.data = data }

    func read(maxBytes: Int) throws -> Data? {
        guard offset < data.count else { return nil }
        let end = min(data.count, offset + maxBytes)
        let chunk = data.subdata(in: offset..<end)
        offset = end
        return chunk
    }
}

private struct ReportIntegrationSourceAdapter: DocumentSourceAdapter {
    let sources: [UUID: Data]

    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        guard let data = sources[selection.id] else {
            throw DocumentSourceAccessError.selectionUnavailable
        }
        return try body(ReportIntegrationReader(data: data))
    }
}

final class ImportManagerReportIntegrationTests: XCTestCase {
    private func makeMachO64Fixture() -> Data {
        var bytes: [UInt8] = [0xcf, 0xfa, 0xed, 0xfe]
        for value: UInt32 in [0x0100000c, 0, 2, 0, 0, 0, 0] {
            bytes += [
                UInt8(value & 0xff),
                UInt8((value >> 8) & 0xff),
                UInt8((value >> 16) & 0xff),
                UInt8((value >> 24) & 0xff)
            ]
        }
        return Data(bytes)
    }

    private func makePolicy() -> ImportPolicy {
        ImportPolicy(
            version: 1,
            maxSingleItemBytes: 64 * 1024,
            maxBatchItems: 4,
            maxBatchBytes: 128 * 1024,
            minimumFreeSpaceReserveBytes: 0,
            copyChunkBytes: 4096,
            maxConcurrentCopies: 1
        )
    }

    private func makeStore(at root: URL) throws -> LocalStagingStore {
        try LocalStagingStore(
            rootURL: root,
            capacityProvider: ReportIntegrationCapacityProvider(capacity: 10 * 1024 * 1024),
            digestFactory: ReportIntegrationDigestFactory()
        )
    }

    func testImportPersistsReportAndMaterialSetCanReadExportAndRetainHistoricalReport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let stagingStore = try makeStore(at: root.appendingPathComponent("staging"))
        let reportStore = try ReportStore(
            rootURL: stagingStore.reportsRootURL,
            digestFactory: stagingStore.reportDigestFactory
        )
        let inventoryURL = root.appendingPathComponent("inventory")
        let repository = try JSONInventoryRepository(directoryURL: inventoryURL)
        let bytes = makeMachO64Fixture()
        let selection = DocumentSelection(
            displayName: "integration.dylib",
            declaredExtension: "dylib",
            reportedSize: Int64(bytes.count)
        )
        let adapter = ReportIntegrationSourceAdapter(sources: [selection.id: bytes])
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: stagingStore,
            repository: repository,
            inspector: StagedObjectInspector(stagingStore: stagingStore),
            reportStore: reportStore
        )

        let imported = try await manager.importBatch(
            selections: [selection],
            policy: makePolicy()
        )
        let material = try XCTUnwrap(imported.materials.first)
        XCTAssertEqual(imported.batch.status, .completed)
        XCTAssertEqual(material.transferStatus, .staged)
        XCTAssertEqual(material.inspectionStatus, .ready)
        XCTAssertEqual(material.reportPersistenceState, .persisted)
        XCTAssertNotNil(material.reportReference)

        let reopenedRepository = try JSONInventoryRepository(directoryURL: inventoryURL)
        let persisted = try XCTUnwrap(
            reopenedRepository.loadSnapshot().materials.first(where: { $0.id == material.id })
        )
        XCTAssertEqual(persisted.reportPersistenceState, .persisted)
        XCTAssertEqual(persisted.reportReference, material.reportReference)

        // Reopen the report store to verify the persisted envelope survives a process-style restart.
        let reopenedReportStore = try ReportStore(
            rootURL: stagingStore.reportsRootURL,
            digestFactory: stagingStore.reportDigestFactory
        )
        let verifiedReport = try ReportReadCoordinator.readVerified(
            material: persisted,
            batchGeneration: imported.batch.generation,
            store: reopenedReportStore
        )
        let report = verifiedReport.report
        XCTAssertNotNil(verifiedReport.envelope.evidenceObservedAtMilliseconds)
        XCTAssertEqual(verifiedReport.envelope.sourceSHA256, persisted.sha256)
        XCTAssertEqual(verifiedReport.reference.payloadSHA256, verifiedReport.envelope.payloadSHA256)
        XCTAssertEqual(report.fileName, "integration.dylib")
        XCTAssertEqual(report.byteCount, bytes.count)
        XCTAssertEqual(report.kind, .machO)

        let analysis = try MaterialSetAnalysisCoordinator.analyzeCurrentBatch(
            batchID: imported.batch.id,
            repository: reopenedRepository,
            reportStore: reopenedReportStore
        )
        XCTAssertEqual(analysis.coverage.includedReportCount, 1)
        XCTAssertTrue(analysis.coverage.isComplete)
        XCTAssertEqual(analysis.analysis.files.count, 1)

        let encoded = try InspectionReportExporter.encodeJSON(analysis)
        XCTAssertEqual(try MaterialSetAnalysisResult.decodeValidatedJSON(encoded), analysis)
        let markdown = try InspectionReportExporter.renderMarkdown(analysis)
        XCTAssertTrue(markdown.contains("# WQHD材料集分析与覆盖报告"))
        XCTAssertTrue(markdown.contains("# WQHD离线静态分析报告"))

        let removal = try await manager.removeMaterial(id: material.id)
        XCTAssertEqual(removal.objectDisposition, .deleted)

        let current = try MaterialSetAnalysisCoordinator.analyzeCurrentBatch(
            batchID: imported.batch.id,
            repository: reopenedRepository,
            reportStore: reopenedReportStore
        )
        XCTAssertTrue(current.analysis.files.isEmpty)
        XCTAssertEqual(current.coverage.missingMaterialCount, 1)

        let historical = try MaterialSetAnalysisCoordinator.analyzeHistoricalBatch(
            batchID: imported.batch.id,
            repository: reopenedRepository,
            reportStore: reopenedReportStore
        )
        XCTAssertEqual(historical.scope, .historicalTerminalSnapshot)
        XCTAssertEqual(historical.analysis.files.count, 1)
        XCTAssertTrue(historical.coverage.isComplete)
    }

    func testUnavailableReportStoreDoesNotBlockStagingOrBatchCompletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let stagingStore = try makeStore(at: root.appendingPathComponent("staging"))
        // A regular file at the report root makes the optional ReportStore unavailable.
        // ImportManager must still preserve the staged material and complete with an issue.
        XCTAssertTrue(FileManager.default.createFile(
            atPath: stagingStore.reportsRootURL.path,
            contents: Data([0x01])
        ))

        let inventoryURL = root.appendingPathComponent("inventory")
        let repository = try JSONInventoryRepository(directoryURL: inventoryURL)
        let bytes = makeMachO64Fixture()
        let selection = DocumentSelection(
            displayName: "report-unavailable.dylib",
            declaredExtension: "dylib",
            reportedSize: Int64(bytes.count)
        )
        let adapter = ReportIntegrationSourceAdapter(sources: [selection.id: bytes])
        let manager = ImportManager(
            sourceAdapter: adapter,
            stagingStore: stagingStore,
            repository: repository,
            inspector: StagedObjectInspector(stagingStore: stagingStore)
        )

        let imported = try await manager.importBatch(
            selections: [selection],
            policy: makePolicy()
        )
        let material = try XCTUnwrap(imported.materials.first)

        XCTAssertEqual(imported.batch.status, .completedWithIssues)
        XCTAssertEqual(material.transferStatus, .staged)
        XCTAssertEqual(material.inspectionStatus, .ready)
        XCTAssertEqual(material.reportPersistenceState, .persistenceFailed)
        XCTAssertNil(material.reportReference)
        XCTAssertEqual(imported.issues.map(\.code), ["report_persistence_failed"])

        let reopened = try JSONInventoryRepository(directoryURL: inventoryURL)
        let persisted = try XCTUnwrap(
            reopened.loadSnapshot().materials.first(where: { $0.id == material.id })
        )
        XCTAssertEqual(persisted.transferStatus, .staged)
        XCTAssertEqual(persisted.inspectionStatus, .ready)
        XCTAssertEqual(persisted.reportPersistenceState, .persistenceFailed)
        XCTAssertEqual(try reopened.loadSnapshot().batches.first?.status, .completedWithIssues)
        XCTAssertEqual(
            try stagingStore.withReadOnlyData(objectID: try XCTUnwrap(persisted.stagedObjectID)) { $0 },
            bytes
        )
    }
}
