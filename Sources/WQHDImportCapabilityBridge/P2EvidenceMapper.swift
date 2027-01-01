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

        let observedAt = verified.envelope.evidenceObservedAtMilliseconds
        var reasons: [String] = ["VERIFIED_TARGET_CONTEXT_REQUIRED", "EVIDENCE_TIME_ASSESSMENT_REQUIRED"]
        if scope == nil { reasons.append("TARGET_SCOPE_NOT_SUPPLIED") }
        else { reasons.append("LEGACY_SCOPE_CANNOT_PROMOTE_EVIDENCE") }
        if observedAt == nil { reasons.append("EVIDENCE_OBSERVATION_TIME_MISSING") }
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

        }
        let partial = index.omittedReferenceCount > 0
        if partial { reasons.append("EVIDENCE_INDEX_OMITTED_REFERENCES") }
        return P2EvidenceMappingResult(status: partial ? .partial : .candidatesOnly,
            candidates: candidates, evidenceRecords: records, nonPromotableReasons: reasons,
            omittedReferenceCount: index.omittedReferenceCount)
    }

    public static func map(materialID: UUID, batchID: UUID,
                           repository: any InventoryRepository, reportStore: ReportStore,
                           context: VerifiedTargetContext, timeAssessment: EvidenceTimeAssessment,
                           invalidation: InvalidationResolution) throws -> P2EvidenceMappingResult {
        let base = try map(materialID: materialID, batchID: batchID, repository: repository,
                           reportStore: reportStore, scope: nil)
        guard context.scope.isComplete, context.scope.hasVerifiedIdentityBinding else {
            return P2EvidenceMappingResult(status: .candidatesOnly, candidates: base.candidates,
                evidenceRecords: [], nonPromotableReasons: base.nonPromotableReasons + ["VERIFIED_SCOPE_INCOMPLETE"],
                omittedReferenceCount: base.omittedReferenceCount)
        }
        guard timeAssessment.isPromotable else {
            return P2EvidenceMappingResult(status: .candidatesOnly, candidates: base.candidates,
                evidenceRecords: [], nonPromotableReasons: base.nonPromotableReasons + [timeAssessment.nonPromotableReason],
                omittedReferenceCount: base.omittedReferenceCount)
        }
        guard invalidation.scopeID == context.scope.canonicalScopeID,
              invalidation.state != .unknown, invalidation.state != .conflict else {
            return P2EvidenceMappingResult(status: .candidatesOnly, candidates: base.candidates,
                evidenceRecords: [], nonPromotableReasons: base.nonPromotableReasons + ["INVALIDATION_UNKNOWN_OR_SCOPE_MISMATCH"],
                omittedReferenceCount: base.omittedReferenceCount)
        }
        guard let observedAt = timeAssessment.observedAt else {
            return P2EvidenceMappingResult(status: .candidatesOnly, candidates: base.candidates,
                evidenceRecords: [], nonPromotableReasons: base.nonPromotableReasons + ["EVIDENCE_OBSERVATION_TIME_MISSING"],
                omittedReferenceCount: base.omittedReferenceCount)
        }
        var records: [EvidenceRecord] = []
        for candidate in base.candidates {
            let observedMilliseconds = Int64((observedAt.timeIntervalSince1970 * 1_000).rounded())
            let recordedMilliseconds = Int64((timeAssessment.recordedAt.timeIntervalSince1970 * 1_000).rounded())
            guard candidate.link.evidenceObservedAtMilliseconds == observedMilliseconds,
                  candidate.link.reportCreatedAtMilliseconds == recordedMilliseconds,
                  timeAssessment.recordedAt <= timeAssessment.evaluatedAt else {
                throw P2EvidenceMappingError.invalidEvidenceReference
            }
            let events = invalidation.eventIDs(forEvidenceID: candidate.link.evidenceID)
            let record = EvidenceRecord(evidenceID: candidate.link.evidenceID, evidenceType: .staticAnalysis,
                grade: .e0, result: .pass, scope: context.scope, sourceLocator: candidate.sourceLocator,
                observedAt: observedAt, expiresAt: nil, invalidatingEvents: events.sorted(),
                limitations: [candidate.link.limitation], reviewer: "automated:WQHDStaticInspector")
            guard record.isUsable(at: timeAssessment.evaluatedAt) else {
                throw P2EvidenceMappingError.invalidEvidenceReference
            }
            records.append(record)
        }
        let partial = base.omittedReferenceCount > 0
        return P2EvidenceMappingResult(status: partial ? .partial : .complete,
            candidates: base.candidates, evidenceRecords: records,
            nonPromotableReasons: [], omittedReferenceCount: base.omittedReferenceCount)
    }
}
