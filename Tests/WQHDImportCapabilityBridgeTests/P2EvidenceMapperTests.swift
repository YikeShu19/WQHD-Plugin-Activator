import Foundation
import XCTest
import WQHDCoreByteViewPrototype
import WQHDImportCore
import WQHDCapabilityCore
@testable import WQHDImportCapabilityBridge

private struct BridgeDigestFactory: DigestFactory {
    func makeSession() -> any DigestSession { BridgeDigestSession() }
}
private final class BridgeDigestSession: DigestSession {
    private var data = Data()
    func update(_ value: Data) throws { data.append(value) }
    func finalizeHexDigest() throws -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in data { hash ^= UInt64(byte); hash = hash &* 1_099_511_628_211 }
        return String(repeating: String(format: "%016llx", hash), count: 4)
    }
}
final class P2EvidenceMapperTests: XCTestCase {
    private func report() throws -> InspectionReport {
        let slice = MachOSliceAnalysis(cpuType: 0x0100000c, cpuSubtype: 0, fileType: 6,
            is64Bit: true, byteOrder: .littleEndian, loadCommandCount: 1,
            dependencies: [MachODependency(loadCommand: "LC_LOAD_DYLIB", installName: "libExample.dylib")],
            runtimeSearchPaths: [], symbols: [])
        return InspectionReport(fileName: "sample.dylib", byteCount: 4, kind: .machO,
            facts: ["synthetic static observation"], evidenceLevel: "E0",
            machOAnalysis: try MachOAnalysis(format: .thin, slices: [slice]))
    }
    private func scope() -> TargetScope {
        TargetScope(targetID: "synthetic", platform: .known("iOS"),
            bundleID: .known("example.synthetic"), appVersion: .known("1"),
            appBuild: .known("1"), osVersion: .known("27"), osBuild: .known("27A1"),
            distributionChannel: .appStore, installationMode: .standaloneOfficialApp,
            architecture: .arm64)
    }
    private func fixture(removeCurrent: Bool = false) throws -> (URL, JSONInventoryRepository, ReportStore, UUID, UUID) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wqhd-p2-bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try ReportStore(rootURL: root.appendingPathComponent("reports"), digestFactory: BridgeDigestFactory())
        let materialID = UUID(), batchID = UUID(), generation = UUID(), stagedID = UUID()
        let digest = String(repeating: "a", count: 64)
        let observedAt = Int64(Date().timeIntervalSince1970 * 1000) - 100
        let ref = try store.publish(report: report(), materialID: materialID, batchID: batchID,
            batchGeneration: generation, stagedObjectID: stagedID, sourceSHA256: digest,
            sourceByteCount: 4, evidenceObservedAtMilliseconds: observedAt)
        let material = ImportedMaterialRecord(id: materialID, batchID: batchID, selectionIndex: 0,
            createdAtMilliseconds: 1, safeDisplayName: "sample.dylib", declaredExtension: "dylib",
            byteCount: 4, sha256: digest, stagedObjectID: stagedID, transferStatus: .staged,
            inspectionStatus: .ready, reportPersistenceState: .persisted, reportReference: ref)
        let outcome = try TerminalBatchOutcome(status: .completed, batchID: batchID,
            generation: generation, requestedItemCount: 1, cancellationRequestID: nil,
            materials: [material], issues: [])
        let batch = ImportBatchRecord(id: batchID, generation: generation, createdAtMilliseconds: 1,
            requestedItemCount: 1, status: .completed, materialIDs: [materialID],
            issueIDs: [], terminalOutcome: outcome)
        let snapshot = InventorySnapshot(batches: [batch], materials: [material], issues: [])
        let inventoryURL = root.appendingPathComponent("inventory")
        try FileManager.default.createDirectory(at: inventoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(snapshot).write(to: inventoryURL.appendingPathComponent("inventory-v1.json"))
        let repository = try JSONInventoryRepository(directoryURL: inventoryURL)
        if removeCurrent {
            let lease = try repository.acquireBatchMaintenanceLease(batchID: batchID)
            _ = try repository.removeMaterial(id: materialID, maintenanceLease: lease)
            lease.release()
        }
        return (root, repository, store, materialID, batchID)
    }
    func testScopedE0StaticEvidenceOnlyIdentifies() throws {
        let (root, repo, store, material, batch) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try P2EvidenceMapper.map(materialID: material, batchID: batch,
            repository: repo, reportStore: store, scope: scope())
        XCTAssertFalse(result.candidates.isEmpty)
        XCTAssertTrue(result.evidenceRecords.isEmpty)
        XCTAssertEqual(result.status, .candidatesOnly)
        XCTAssertTrue(result.nonPromotableReasons.contains("VERIFIED_TARGET_CONTEXT_REQUIRED"))
    }
    func testMissingScopeLeavesCandidatesUnpromoted() throws {
        let (root, repo, store, material, batch) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try P2EvidenceMapper.map(materialID: material, batchID: batch,
            repository: repo, reportStore: store)
        XCTAssertFalse(result.candidates.isEmpty)
        XCTAssertTrue(result.evidenceRecords.isEmpty)
        XCTAssertEqual(result.status, .candidatesOnly)
    }
    func testH2HistoryMapsAfterCurrentMaterialDeletion() throws {
        let (root, repo, store, material, batch) = try fixture(removeCurrent: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = try P2EvidenceMapper.map(materialID: material, batchID: batch,
            repository: repo, reportStore: store, scope: scope())
        XCTAssertFalse(result.candidates.isEmpty)
        XCTAssertTrue(result.evidenceRecords.isEmpty)
        XCTAssertEqual(result.status, .candidatesOnly)
    }
    func testStableIDsAndLosslessObservationFields() throws {
        let (root, repo, store, material, batch) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try P2EvidenceMapper.map(materialID: material, batchID: batch, repository: repo, reportStore: store)
        let b = try P2EvidenceMapper.map(materialID: material, batchID: batch, repository: repo, reportStore: store)
        XCTAssertEqual(a.candidates.map { $0.link.evidenceID }, b.candidates.map { $0.link.evidenceID })
        XCTAssertTrue(a.candidates.allSatisfy { !$0.link.subject.isEmpty && !$0.link.observedValue.isEmpty && !$0.link.limitation.isEmpty })
    }
    func testP2MapperRequiresVerifiedTimeAssessmentAndLeavesLocalClockAsCandidate() throws {
        let (root, repo, store, material, batch) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let version = try NumericDottedVersion("27.0")
        let snapshot = TargetAppIdentitySnapshot(snapshotID: "bridge-snapshot", identityRevision: 1,
            targetID: "synthetic", platform: "iOS", bundleID: "example.synthetic",
            appMarketingVersion: "27.0", appBuild: "27A1", osVersion: "27.0", osBuild: "27A1",
            distributionChannel: .appStore, architecture: .arm64,
            executionContext: TargetExecutionContext(route: .standaloneOfficialApp),
            capturedAt: now.addingTimeInterval(-60),
            identityEvidenceReferences: [IdentityEvidenceReference(evidenceID: "identity-direct",
                coveredFields: Set(IdentityField.allCases), role: .directObservation)],
            installationInstanceID: "install-1")
        let identityRecord = EvidenceRecord(evidenceID: "identity-direct", evidenceType: .targetObservation,
            grade: .e4, result: .pass, scope: snapshot.makeTargetScope(),
            sourceLocator: EvidenceSourceLocator(kind: .targetObservation,
                artifactSHA256: String(repeating: "d", count: 64), methodSummary: "synthetic direct observation"),
            observedAt: snapshot.capturedAt!, reviewer: "synthetic-test")
        let applicability = TargetAppApplicability(applicabilityID: "synthetic-applicability",
            targetID: "synthetic", platform: "iOS", bundleID: "example.synthetic",
            appVersionRange: VersionRange(lowerBound: VersionBound(version, inclusive: true),
                upperBound: VersionBound(version, inclusive: true)),
            appBuildConstraint: .exact("27A1"),
            osVersionRange: VersionRange(lowerBound: VersionBound(version, inclusive: true),
                upperBound: VersionBound(version, inclusive: true)),
            osBuildConstraint: .exact("27A1"), allowedChannels: [.appStore],
            architectureConstraint: .allowList([.arm64]), allowedRoutes: [.standaloneOfficialApp],
            requiredIdentityFields: Set(IdentityField.allCases))
        let context = try VerifiedTargetContext.verify(snapshot: snapshot, applicability: applicability,
            identityEvidence: [identityRecord], evaluatedAt: now)
        let time = EvidenceTimeAssessment(observedAt: now.addingTimeInterval(-5), recordedAt: now,
            evaluatedAt: now, source: .localSystemClock, trustState: .unverified)
        let invalidation = InvalidationResolution.resolve(scopeID: context.scope.canonicalScopeID,
            knownDimensions: [], events: [])
        let result = try P2EvidenceMapper.map(materialID: material, batchID: batch,
            repository: repo, reportStore: store, context: context,
            timeAssessment: time, invalidation: invalidation)
        XCTAssertFalse(result.candidates.isEmpty)
        XCTAssertTrue(result.evidenceRecords.isEmpty)
        XCTAssertTrue(result.nonPromotableReasons.contains("LOCAL_CLOCK_TIME_UNVERIFIED"))

        let link = try XCTUnwrap(result.candidates.first?.link)
        let trusted = EvidenceTimeAssessment(
            observedAt: Date(timeIntervalSince1970: Double(try XCTUnwrap(link.evidenceObservedAtMilliseconds)) / 1_000),
            recordedAt: Date(timeIntervalSince1970: Double(try XCTUnwrap(link.reportCreatedAtMilliseconds)) / 1_000),
            evaluatedAt: now, source: .trustedExternal, trustState: .verified)
        let promoted = try P2EvidenceMapper.map(materialID: material, batchID: batch,
            repository: repo, reportStore: store, context: context,
            timeAssessment: trusted, invalidation: invalidation)
        XCTAssertEqual(promoted.evidenceRecords.count, promoted.candidates.count)
        XCTAssertTrue(promoted.evidenceRecords.allSatisfy {
            $0.grade == EvidenceGrade.e0 && $0.scope.identityApplicabilityID == applicability.applicabilityID
        })
        let decision = CapabilityStatusDeriver().derive(
            CapabilityAssessmentRequest(featureID: "synthetic.feature", scope: context.scope,
                evidence: promoted.evidenceRecords), evaluatedAt: now)
        XCTAssertEqual(decision.capabilityStatus, CapabilityStatus.identifiableOnly)
    }

}
