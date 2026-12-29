import Foundation
import WQHDCoreByteViewPrototype
import WQHDImportCore
import WQHDCapabilityCore

public enum P2EvidenceMapper {
    public static let maximumMappedReferences = 1_024
    public static let maximumAggregateLinkBytes = 1 * 1024 * 1024

    public static func map(materialID: UUID, batchID: UUID,
                           repository: any InventoryRepository, reportStore: ReportStore,
                           scope: TargetScope? = nil) throws -> P2EvidenceMappingResult {
        let snapshot = try repository.loadSnapshot()
        guard let batch = snapshot.batches.first(where: { $0.id == batchID }) else {
            throw P2EvidenceMappingError.missingBatch
        }
        let current = snapshot.materials.filter { $0.id == materialID }
        guard current.count <= 1 else { throw P2EvidenceMappingError.duplicateMaterialIdentity }
        let terminal = batch.status == .completed || batch.status == .completedWithIssues ||
            batch.status == .cancelled || batch.status == .failed || batch.status == .interrupted
        if terminal && batch.terminalOutcome == nil {
            throw P2EvidenceMappingError.invalidHistoricalSnapshot
        }
        var historical: [ImportedMaterialRecord] = []
        if let outcome = batch.terminalOutcome {
            guard outcome.batchID == batch.id, outcome.generation == batch.generation,
                  outcome.status == batch.status,
                  let rows = TerminalBatchOutcome.validatedHistoricalMaterials(outcome) else {
                throw P2EvidenceMappingError.invalidHistoricalSnapshot
            }
            historical = rows.filter { $0.id == materialID }
        } else if current.isEmpty {
            throw P2EvidenceMappingError.missingMaterial
        }
        guard historical.count <= 1 else { throw P2EvidenceMappingError.duplicateMaterialIdentity }
        if let c = current.first, let h = historical.first, c != h {
            throw P2EvidenceMappingError.historicalIdentityMismatch
        }
        guard let material = current.first ?? historical.first,
              material.batchID == batch.id, material.transferStatus == .staged,
              material.reportPersistenceState == .persisted,
              let sourceSHA = material.sha256, let stagedID = material.stagedObjectID else {
            throw P2EvidenceMappingError.missingMaterial
        }
        let verified: VerifiedInspectionReport
        do {
            verified = try ReportReadCoordinator.readVerified(
                material: material, batchGeneration: batch.generation, store: reportStore
            )
        } catch { throw P2EvidenceMappingError.reportUnavailable }
        guard verified.envelope.materialID == material.id,
              verified.envelope.batchID == batch.id,
              verified.envelope.batchGeneration == batch.generation,
              verified.envelope.stagedObjectID == stagedID,
              verified.envelope.sourceSHA256 == sourceSHA.lowercased(),
              verified.envelope.sourceByteCount == material.byteCount,
              verified.reference.payloadSHA256 == verified.envelope.payloadSHA256,
              verified.reference.envelopeSchemaVersion == verified.envelope.envelopeSchemaVersion else {
            throw P2EvidenceMappingError.historicalIdentityMismatch
        }
        guard let index = verified.report.evidenceIndex else { throw P2EvidenceMappingError.missingEvidenceIndex }
        guard index.references.count <= maximumMappedReferences else {
            throw P2EvidenceMappingError.resourceBudgetExceeded
        }

        let targetScope = scope.flatMap { $0.isComplete ? $0 : nil }
        let observedAt = verified.envelope.evidenceObservedAtMilliseconds
        var reasons: [String] = []
        if scope == nil { reasons.append("TARGET_SCOPE_NOT_SUPPLIED") }
        else if targetScope == nil { reasons.append("TARGET_SCOPE_INCOMPLETE") }
        if observedAt == nil { reasons.append("TRUSTED_OBSERVATION_TIME_MISSING") }
        var candidates: [ArtifactEvidenceCandidate] = []
        var records: [EvidenceRecord] = []
        var aggregate = 0

        for reference in index.references {
            guard reference.level == .e0 else { throw P2EvidenceMappingError.invalidEvidenceReference }
            let locator: EvidenceSourceLocator
            switch reference.basis {
            case .archivePathExtension, .archiveMemberName:
                guard let path = reference.location.archivePath,
                      let sourceIndex = reference.location.archiveSourceIndex,
                      !path.isEmpty, sourceIndex >= 0,
                      reference.location.sliceIndex == nil, reference.location.recordIndex == nil else {
                    throw P2EvidenceMappingError.invalidEvidenceReference
                }
                locator = EvidenceSourceLocator(kind: .archiveEntry, artifactSHA256: sourceSHA,
                    artifactID: material.id.uuidString.lowercased(),
                    archivePath: path, archiveSourceIndex: sourceIndex)
            case .machOHeader, .machOLoadCommand, .machORuntimeSearchPath,
                 .machOSymbolTable, .machOCStringLiteral:
                guard let slice = reference.location.sliceIndex, slice >= 0,
                      reference.location.archivePath == nil,
                      reference.location.archiveSourceIndex == nil else {
                    throw P2EvidenceMappingError.invalidEvidenceReference
                }
                locator = EvidenceSourceLocator(kind: .machoSlice, artifactSHA256: sourceSHA,
                    artifactID: material.id.uuidString.lowercased(),
                    sliceIndex: slice, recordIndex: reference.location.recordIndex)
            }
            guard locator.isValid else { throw P2EvidenceMappingError.invalidEvidenceReference }
            let link = try P2EvidenceLink(materialID: material.id, batchID: batch.id,
                batchGeneration: batch.generation, stagedObjectID: stagedID,
                sourceSHA256: sourceSHA.lowercased(), sourceByteCount: material.byteCount,
                verified: verified, reference: reference)
            let bytes = link.evidenceID.utf8.count + link.subject.utf8.count +
                link.basis.rawValue.utf8.count + link.observedValue.utf8.count +
                link.limitation.utf8.count + (link.location.archivePath?.utf8.count ?? 0)
            let total = aggregate.addingReportingOverflow(bytes)
            guard !total.overflow, total.partialValue <= maximumAggregateLinkBytes else {
                throw P2EvidenceMappingError.resourceBudgetExceeded
            }
            aggregate = total.partialValue
            candidates.append(ArtifactEvidenceCandidate(link: link, sourceLocator: locator))
            if let targetScope, let observedAt, observedAt >= 0 {
                let observedDate = Date(timeIntervalSince1970: Double(observedAt) / 1000.0)
                let record = EvidenceRecord(evidenceID: link.evidenceID, evidenceType: .staticAnalysis,
                    grade: .e0, result: .pass, scope: targetScope, sourceLocator: locator,
                    observedAt: observedDate, expiresAt: nil, invalidatingEvents: [],
                    limitations: [reference.limitation], reviewer: "automated:WQHDStaticInspector")
                guard record.isUsable(at: Date()) else {
                    throw P2EvidenceMappingError.invalidEvidenceReference
                }
                records.append(record)
            }
        }
        let partial = index.omittedReferenceCount > 0
        if partial { reasons.append("EVIDENCE_INDEX_OMITTED_REFERENCES") }
        let promoted = records.count == candidates.count && targetScope != nil && observedAt != nil
        return P2EvidenceMappingResult(status: partial ? .partial : (promoted ? .complete : .candidatesOnly),
            candidates: candidates, evidenceRecords: records, nonPromotableReasons: reasons,
            omittedReferenceCount: index.omittedReferenceCount)
    }
}
