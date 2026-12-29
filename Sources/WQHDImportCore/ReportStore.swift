import Foundation
import WQHDCoreByteViewPrototype
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

public struct ReportReference: Sendable, Equatable, Codable {
    public let reportID: UUID
    public let envelopeSchemaVersion: Int
    public let reportSchemaVersion: Int
    public let envelopeByteCount: Int64
    public let envelopeSHA256: String
    public let payloadByteCount: Int64
    public let payloadSHA256: String

    public init(
        reportID: UUID,
        envelopeSchemaVersion: Int,
        reportSchemaVersion: Int,
        envelopeByteCount: Int64,
        envelopeSHA256: String,
        payloadByteCount: Int64,
        payloadSHA256: String
    ) {
        self.reportID = reportID
        self.envelopeSchemaVersion = envelopeSchemaVersion
        self.reportSchemaVersion = reportSchemaVersion
        self.envelopeByteCount = envelopeByteCount
        self.envelopeSHA256 = envelopeSHA256.lowercased()
        self.payloadByteCount = payloadByteCount
        self.payloadSHA256 = payloadSHA256.lowercased()
    }

    public var isStructurallyValid: Bool {
        envelopeSchemaVersion == ReportEnvelope.currentSchemaVersion &&
        reportSchemaVersion == 1 &&
        envelopeByteCount > 0 && envelopeByteCount <= 64 * 1024 &&
        payloadByteCount > 0 && payloadByteCount <= 8 * 1024 * 1024 &&
        Self.isDigest(envelopeSHA256) && Self.isDigest(payloadSHA256)
    }

    fileprivate static func isDigest(_ value: String) -> Bool {
        value.count == 64 && value == value.lowercased() &&
        value.allSatisfy { $0.isHexDigit }
    }
}

public struct ReportEnvelope: Sendable, Equatable, Codable {
    public static let currentSchemaVersion = 1

    public let envelopeSchemaVersion: Int
    public let reportID: UUID
    public let materialID: UUID
    public let batchID: UUID
    public let batchGeneration: UUID
    public let stagedObjectID: UUID
    public let sourceSHA256: String
    public let sourceByteCount: Int64
    public let reportSchemaVersion: Int
    public let payloadByteCount: Int64
    public let payloadSHA256: String
    public let inspectorVersion: String
    public let rulesetVersion: String
    public let createdAtMilliseconds: Int64
    public let contentType: String

    public init(
        reportID: UUID,
        materialID: UUID,
        batchID: UUID,
        batchGeneration: UUID,
        stagedObjectID: UUID,
        sourceSHA256: String,
        sourceByteCount: Int64,
        reportSchemaVersion: Int,
        payloadByteCount: Int64,
        payloadSHA256: String,
        inspectorVersion: String,
        rulesetVersion: String,
        createdAtMilliseconds: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.envelopeSchemaVersion = Self.currentSchemaVersion
        self.reportID = reportID
        self.materialID = materialID
        self.batchID = batchID
        self.batchGeneration = batchGeneration
        self.stagedObjectID = stagedObjectID
        self.sourceSHA256 = sourceSHA256.lowercased()
        self.sourceByteCount = sourceByteCount
        self.reportSchemaVersion = reportSchemaVersion
        self.payloadByteCount = payloadByteCount
        self.payloadSHA256 = payloadSHA256.lowercased()
        self.inspectorVersion = inspectorVersion
        self.rulesetVersion = rulesetVersion
        self.createdAtMilliseconds = createdAtMilliseconds
        self.contentType = "application/vnd.wqhd.inspection-report+json"
    }

    public var isStructurallyValid: Bool {
        envelopeSchemaVersion == Self.currentSchemaVersion &&
        sourceByteCount > 0 && payloadByteCount > 0 &&
        ReportReference.isDigest(sourceSHA256) &&
        ReportReference.isDigest(payloadSHA256) &&
        reportSchemaVersion == 1 &&
        inspectorVersion.utf8.count <= 64 &&
        rulesetVersion.utf8.count <= 64 &&
        createdAtMilliseconds >= 0 &&
        contentType == "application/vnd.wqhd.inspection-report+json"
    }
}

public enum InspectionReportProductionState: String, Sendable, Codable {
    case notRequested, notProduced, produced
}

public struct InspectionExecutionResult: Equatable {
    public let inspectionStatus: InspectionStatus
    public let reportProductionState: InspectionReportProductionState
    public let report: InspectionReport?

    public init(
        inspectionStatus: InspectionStatus,
        reportProductionState: InspectionReportProductionState,
        report: InspectionReport?
    ) {
        self.inspectionStatus = inspectionStatus
        self.reportProductionState = reportProductionState
        self.report = report
    }
}

public enum ReportStoreError: Error, Equatable {
    case unavailable
    case invalidIdentity
    case invalidEnvelope
    case invalidReference
    case payloadTooLarge
    case digestMismatch
    case objectAlreadyExists
    case objectMissing
    case corruptObject
    case unsupportedSchema
    case identityMismatch
    case unsafeFilesystemObject
}

public struct ReportRecoverySummary: Sendable, Equatable {
    public let removedPartialCount: Int
    public let removedOrphanCount: Int
    public let skippedBecauseReferenceAuditFailed: Bool
}

public final class ReportImportTransaction: @unchecked Sendable {
    private let lease: POSIXFileLockLease
    fileprivate init(lease: POSIXFileLockLease) { self.lease = lease }
    public func release() { lease.release() }
}

/// Stores immutable, bounded JSON inspection reports. Published report directories are
/// never modified in place; Inventory references are committed separately by ImportManager.
public final class ReportStore: @unchecked Sendable {
    public static let maximumPayloadBytes = 8 * 1024 * 1024
    public static let maximumEnvelopeBytes = 64 * 1024

    private let rootURL: URL
    private let temporaryURL: URL
    private let objectsURL: URL
    private let fileManager: FileManager
    private let directoryHandle: POSIXDirectoryHandle
    private let rootLock: POSIXDirectoryFileLock
    private let recoveryBarrier: POSIXDirectoryFileLock

    public init(rootURL: URL, fileManager: FileManager = .default) throws {
        self.rootURL = rootURL
        self.temporaryURL = rootURL.appendingPathComponent("tmp", isDirectory: true)
        self.objectsURL = rootURL.appendingPathComponent("objects", isDirectory: true)
        self.fileManager = fileManager
        do {
            try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: temporaryURL, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: objectsURL, withIntermediateDirectories: true)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootURL.path)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temporaryURL.path)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: objectsURL.path)
            #if os(iOS)
            try fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: rootURL.path)
            try fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: temporaryURL.path)
            try fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: objectsURL.path)
            #endif
            let handle = try POSIXDirectoryHandle(rootURL: rootURL)
            self.directoryHandle = handle
            self.rootLock = try POSIXDirectoryFileLock(
                directoryHandle: handle, lockFileName: ".wqhd-report-root.lock", fileManager: fileManager
            )
            self.recoveryBarrier = try POSIXDirectoryFileLock(
                directoryHandle: handle, lockFileName: ".wqhd-report-recovery.lock", fileManager: fileManager
            )
            _ = try POSIXDirectoryHandle(parentDirectoryHandle: handle, childName: "tmp")
            _ = try POSIXDirectoryHandle(parentDirectoryHandle: handle, childName: "objects")
        } catch {
            throw ReportStoreError.unavailable
        }
    }

    public func beginImportTransaction() throws -> ReportImportTransaction {
        do { return ReportImportTransaction(lease: try recoveryBarrier.acquire(exclusive: false)) }
        catch { throw ReportStoreError.unavailable }
    }

    public func publish(
        report: InspectionReport,
        materialID: UUID,
        batchID: UUID,
        batchGeneration: UUID,
        stagedObjectID: UUID,
        sourceSHA256: String,
        sourceByteCount: Int64,
        inspectorVersion: String = "static-inspector-v1",
        rulesetVersion: String = "default-v1"
    ) throws -> ReportReference {
        guard sourceByteCount > 0, ReportReference.isDigest(sourceSHA256) else {
            throw ReportStoreError.invalidIdentity
        }
        let payload: Data
        do { payload = try InspectionReportExporter.encodeJSON(report) }
        catch { throw ReportStoreError.payloadTooLarge }
        guard !payload.isEmpty, payload.count <= Self.maximumPayloadBytes else {
            throw ReportStoreError.payloadTooLarge
        }
        let reportID = UUID()
        let payloadDigest = Self.sha256(payload)
        let envelope = ReportEnvelope(
            reportID: reportID, materialID: materialID, batchID: batchID,
            batchGeneration: batchGeneration, stagedObjectID: stagedObjectID,
            sourceSHA256: sourceSHA256, sourceByteCount: sourceByteCount,
            reportSchemaVersion: report.schemaVersion, payloadByteCount: Int64(payload.count),
            payloadSHA256: payloadDigest, inspectorVersion: inspectorVersion,
            rulesetVersion: rulesetVersion
        )
        guard envelope.isStructurallyValid else { throw ReportStoreError.invalidEnvelope }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let envelopeData = try encoder.encode(envelope)
        guard envelopeData.count <= Self.maximumEnvelopeBytes else { throw ReportStoreError.invalidEnvelope }
        let reference = ReportReference(
            reportID: reportID, envelopeSchemaVersion: envelope.envelopeSchemaVersion,
            reportSchemaVersion: report.schemaVersion, envelopeByteCount: Int64(envelopeData.count),
            envelopeSHA256: Self.sha256(envelopeData), payloadByteCount: Int64(payload.count),
            payloadSHA256: payloadDigest
        )
        guard reference.isStructurallyValid else { throw ReportStoreError.invalidReference }

        let rootLease: POSIXFileLockLease
        do { rootLease = try rootLock.acquire(exclusive: true) }
        catch { throw ReportStoreError.unavailable }
        defer { rootLease.release() }
        try validateDirectory(rootURL)
        try validateDirectory(temporaryURL)
        try validateDirectory(objectsURL)

        let name = reportID.uuidString.lowercased()
        let partial = temporaryURL.appendingPathComponent(name + ".partial", isDirectory: true)
        let final = objectsURL.appendingPathComponent(name, isDirectory: true)
        guard !fileManager.fileExists(atPath: partial.path), !fileManager.fileExists(atPath: final.path) else {
            throw ReportStoreError.objectAlreadyExists
        }
        do {
            try fileManager.createDirectory(at: partial, withIntermediateDirectories: false)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: partial.path)
            let payloadURL = partial.appendingPathComponent("payload.json")
            let envelopeURL = partial.appendingPathComponent("envelope.json")
            try payload.write(to: payloadURL, options: [])
            try envelopeData.write(to: envelopeURL, options: [])
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: payloadURL.path)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: envelopeURL.path)
            #if os(iOS)
            try fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: payloadURL.path)
            try fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: envelopeURL.path)
            #endif
            let verifiedPayload = try Data(contentsOf: payloadURL, options: [.mappedIfSafe])
            let verifiedEnvelope = try Data(contentsOf: envelopeURL, options: [.mappedIfSafe])
            guard verifiedPayload.count == payload.count,
                  Self.sha256(verifiedPayload) == payloadDigest,
                  verifiedEnvelope == envelopeData,
                  Self.sha256(verifiedEnvelope) == reference.envelopeSHA256 else {
                throw ReportStoreError.digestMismatch
            }
            try fileManager.moveItem(at: partial, to: final)
            try validateDirectory(final)
            return reference
        } catch let error as ReportStoreError {
            throw error
        } catch {
            throw ReportStoreError.unavailable
        }
    }

    public func read(
        reference: ReportReference,
        materialID: UUID,
        batchID: UUID,
        batchGeneration: UUID,
        stagedObjectID: UUID,
        sourceSHA256: String,
        sourceByteCount: Int64
    ) throws -> InspectionReport {
        guard reference.isStructurallyValid else { throw ReportStoreError.invalidReference }
        let barrier: POSIXFileLockLease
        do { barrier = try recoveryBarrier.acquire(exclusive: false) }
        catch { throw ReportStoreError.unavailable }
        defer { barrier.release() }
        let rootLease: POSIXFileLockLease
        do { rootLease = try rootLock.acquire(exclusive: false) }
        catch { throw ReportStoreError.unavailable }
        defer { rootLease.release() }

        let folder = objectsURL.appendingPathComponent(reference.reportID.uuidString.lowercased(), isDirectory: true)
        do {
            try validateDirectory(folder)
            let envelopeData = try Data(contentsOf: folder.appendingPathComponent("envelope.json"), options: [.mappedIfSafe])
            let payload = try Data(contentsOf: folder.appendingPathComponent("payload.json"), options: [.mappedIfSafe])
            guard Int64(envelopeData.count) == reference.envelopeByteCount,
                  Self.sha256(envelopeData) == reference.envelopeSHA256,
                  Int64(payload.count) == reference.payloadByteCount,
                  Self.sha256(payload) == reference.payloadSHA256 else {
                throw ReportStoreError.digestMismatch
            }
            let envelope = try JSONDecoder().decode(ReportEnvelope.self, from: envelopeData)
            guard envelope.isStructurallyValid else { throw ReportStoreError.invalidEnvelope }
            guard envelope.reportID == reference.reportID,
                  envelope.materialID == materialID,
                  envelope.batchID == batchID,
                  envelope.batchGeneration == batchGeneration,
                  envelope.stagedObjectID == stagedObjectID,
                  envelope.sourceSHA256 == sourceSHA256.lowercased(),
                  envelope.sourceByteCount == sourceByteCount,
                  envelope.reportSchemaVersion == reference.reportSchemaVersion,
                  envelope.payloadByteCount == reference.payloadByteCount,
                  envelope.payloadSHA256 == reference.payloadSHA256 else {
                throw ReportStoreError.identityMismatch
            }
            return try InspectionReport.decodeValidatedJSON(payload)
        } catch let error as ReportStoreError {
            throw error
        } catch {
            throw ReportStoreError.corruptObject
        }
    }

    /// The reference provider is evaluated only after the exclusive recovery barrier is held.
    /// Returning nil means the caller could not fully audit H2 history; no object is removed.
    public func recoverOrphans(
        referencedIDsProvider: () throws -> Set<UUID>?
    ) throws -> ReportRecoverySummary {
        let barrier: POSIXFileLockLease
        do { barrier = try recoveryBarrier.acquire(exclusive: true) }
        catch { throw ReportStoreError.unavailable }
        defer { barrier.release() }
        guard let referencedIDs = try referencedIDsProvider() else {
            return ReportRecoverySummary(
                removedPartialCount: 0, removedOrphanCount: 0,
                skippedBecauseReferenceAuditFailed: true
            )
        }
        let rootLease: POSIXFileLockLease
        do { rootLease = try rootLock.acquire(exclusive: true) }
        catch { throw ReportStoreError.unavailable }
        defer { rootLease.release() }
        try validateDirectory(temporaryURL)
        try validateDirectory(objectsURL)
        var partialCount = 0
        var orphanCount = 0
        for url in try fileManager.contentsOfDirectory(at: temporaryURL, includingPropertiesForKeys: nil) {
            let name = url.lastPathComponent
            guard name.hasSuffix(".partial") else { continue }
            let idText = String(name.dropLast(".partial".count))
            guard let id = UUID(uuidString: idText), id.uuidString.lowercased() == idText else { continue }
            try validateDirectory(url)
            try fileManager.removeItem(at: url)
            partialCount += 1
        }
        for url in try fileManager.contentsOfDirectory(at: objectsURL, includingPropertiesForKeys: nil) {
            let name = url.lastPathComponent
            guard let id = UUID(uuidString: name), id.uuidString.lowercased() == name,
                  !referencedIDs.contains(id) else { continue }
            try validateDirectory(url)
            try fileManager.removeItem(at: url)
            orphanCount += 1
        }
        return ReportRecoverySummary(
            removedPartialCount: partialCount, removedOrphanCount: orphanCount,
            skippedBecauseReferenceAuditFailed: false
        )
    }

    private func validateDirectory(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw ReportStoreError.unsafeFilesystemObject
        }
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        guard (attributes[.type] as? FileAttributeType) == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o022 == 0 else {
            throw ReportStoreError.unsafeFilesystemObject
        }
    }

    private static func sha256(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        return ""
        #endif
    }
}

public enum ReportReadCoordinator {
    public static func read(
        material: ImportedMaterialRecord,
        batchGeneration: UUID,
        store: ReportStore
    ) throws -> InspectionReport {
        guard material.reportPersistenceState == .persisted,
              let reference = material.reportReference,
              let stagedObjectID = material.stagedObjectID,
              let sourceSHA256 = material.sha256 else {
            throw ReportStoreError.invalidReference
        }
        return try store.read(
            reference: reference, materialID: material.id, batchID: material.batchID,
            batchGeneration: batchGeneration, stagedObjectID: stagedObjectID,
            sourceSHA256: sourceSHA256, sourceByteCount: material.byteCount
        )
    }
}

public enum ReportRecoveryCoordinator {
    public static func recover(
        store: ReportStore,
        repository: any InventoryRepository
    ) throws -> ReportRecoverySummary {
        try store.recoverOrphans {
            let snapshot = try repository.loadSnapshot()
            var references: [UUID: ReportReference] = [:]
            func add(_ material: ImportedMaterialRecord) -> Bool {
                guard let reference = material.reportReference else {
                    return material.reportPersistenceState != .persisted
                }
                guard reference.isStructurallyValid else { return false }
                if let existing = references[reference.reportID], existing != reference { return false }
                references[reference.reportID] = reference
                return material.reportPersistenceState == .persisted
            }
            for material in snapshot.materials where !add(material) { return nil }
            for batch in snapshot.batches {
                guard let outcome = batch.terminalOutcome else { continue }
                guard let materials = TerminalBatchOutcome.validatedHistoricalMaterials(outcome) else {
                    return nil
                }
                for material in materials where !add(material) { return nil }
            }
            return Set(references.keys)
        }
    }
}
