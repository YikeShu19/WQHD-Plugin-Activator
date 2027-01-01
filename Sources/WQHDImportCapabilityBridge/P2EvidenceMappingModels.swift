import Foundation
import WQHDCoreByteViewPrototype
import WQHDImportCore
import WQHDCapabilityCore

public enum P2EvidenceMappingError: Error, Equatable {
    case missingBatch, missingMaterial, duplicateMaterialIdentity
    case invalidHistoricalSnapshot, historicalIdentityMismatch
    case reportUnavailable, missingEvidenceIndex, invalidEvidenceReference
    case resourceBudgetExceeded
}
public enum P2EvidenceMappingStatus: String, Codable, Sendable {
    case complete, partial, candidatesOnly
}
public struct P2EvidenceLink: Codable, Equatable, Sendable {
    public let mappingSchemaVersion: Int
    public let evidenceID: String
    public let materialID: UUID
    public let batchID: UUID
    public let batchGeneration: UUID
    public let stagedObjectID: UUID
    public let sourceSHA256: String
    public let sourceByteCount: Int64
    public let reportID: UUID
    public let reportEnvelopeSchemaVersion: Int
    public let reportSchemaVersion: Int
    public let payloadSHA256: String
    public let envelopeSHA256: String
    public let inspectorVersion: String
    public let rulesetVersion: String
    public let inspectionEvidenceReferenceID: String
    public let subject: String
    public let basis: InspectionEvidenceBasis
    public let level: InspectionEvidenceLevel
    public let observedValue: String
    public let limitation: String
    public let location: InspectionEvidenceLocation
    public let evidenceObservedAtMilliseconds: Int64?
    public let reportCreatedAtMilliseconds: Int64?
    public let reviewerKind: String

    public init(materialID: UUID, batchID: UUID, batchGeneration: UUID, stagedObjectID: UUID,
                sourceSHA256: String, sourceByteCount: Int64, verified: VerifiedInspectionReport,
                reference: InspectionEvidenceReference) throws {
        let id = "p2.\(materialID.uuidString.lowercased()).\(verified.envelope.reportID.uuidString.lowercased()).\(reference.id)"
        guard id.utf8.count <= 128,
              reference.id == reference.id.trimmingCharacters(in: .whitespacesAndNewlines),
              !reference.id.isEmpty, reference.id.utf8.count <= 64,
              !reference.subject.isEmpty, reference.subject.utf8.count <= 128,
              !reference.observedValue.isEmpty, reference.observedValue.utf8.count <= 4096,
              !reference.limitation.isEmpty, reference.limitation.utf8.count <= 512,
              sourceSHA256 == sourceSHA256.lowercased(), sourceSHA256.count == 64,
              sourceSHA256.allSatisfy({ $0.isHexDigit }), sourceByteCount > 0 else {
            throw P2EvidenceMappingError.invalidEvidenceReference
        }
        mappingSchemaVersion = 1; evidenceID = id; self.materialID = materialID
        self.batchID = batchID; self.batchGeneration = batchGeneration; self.stagedObjectID = stagedObjectID
        self.sourceSHA256 = sourceSHA256; self.sourceByteCount = sourceByteCount
        reportID = verified.envelope.reportID
        reportEnvelopeSchemaVersion = verified.envelope.envelopeSchemaVersion
        reportSchemaVersion = verified.envelope.reportSchemaVersion
        payloadSHA256 = verified.envelope.payloadSHA256
        envelopeSHA256 = verified.reference.envelopeSHA256
        inspectorVersion = verified.envelope.inspectorVersion
        rulesetVersion = verified.envelope.rulesetVersion
        inspectionEvidenceReferenceID = reference.id; subject = reference.subject
        basis = reference.basis; level = reference.level; observedValue = reference.observedValue
        limitation = reference.limitation; location = reference.location
        evidenceObservedAtMilliseconds = verified.envelope.evidenceObservedAtMilliseconds
        reportCreatedAtMilliseconds = verified.envelope.createdAtMilliseconds
        reviewerKind = "automatedProducer"
    }
}
public struct ArtifactEvidenceCandidate: Codable, Equatable, Sendable {
    public let link: P2EvidenceLink
    public let sourceLocator: EvidenceSourceLocator
    public init(link: P2EvidenceLink, sourceLocator: EvidenceSourceLocator) {
        self.link = link; self.sourceLocator = sourceLocator
    }
}
public struct P2EvidenceMappingResult: Sendable {
    public let status: P2EvidenceMappingStatus
    public let candidates: [ArtifactEvidenceCandidate]
    public let evidenceRecords: [EvidenceRecord]
    public let nonPromotableReasons: [String]
    public let omittedReferenceCount: Int
    public var isComplete: Bool { status == .complete }
}
