import Foundation
import WQHDCoreByteViewPrototype
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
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
        (1...ReportEnvelope.currentSchemaVersion).contains(envelopeSchemaVersion) &&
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
    public static let currentSchemaVersion = 2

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
    public let evidenceObservedAtMilliseconds: Int64?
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
        evidenceObservedAtMilliseconds: Int64? = nil,
        createdAtMilliseconds: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.envelopeSchemaVersion = evidenceObservedAtMilliseconds == nil ? 1 : Self.currentSchemaVersion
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
        self.evidenceObservedAtMilliseconds = evidenceObservedAtMilliseconds
        self.contentType = "application/vnd.wqhd.inspection-report+json"
    }

    public var isStructurallyValid: Bool {
        (envelopeSchemaVersion == 1 || envelopeSchemaVersion == 2) &&
        (envelopeSchemaVersion == 1 ? evidenceObservedAtMilliseconds == nil : (evidenceObservedAtMilliseconds.map { $0 >= 0 && $0 <= createdAtMilliseconds } ?? false)) &&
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
    public let evidenceObservedAtMilliseconds: Int64?

    public init(
        inspectionStatus: InspectionStatus,
        reportProductionState: InspectionReportProductionState,
        report: InspectionReport?,
        evidenceObservedAtMilliseconds: Int64? = nil
    ) {
        self.inspectionStatus = inspectionStatus
        self.reportProductionState = reportProductionState
        self.report = report
        self.evidenceObservedAtMilliseconds = evidenceObservedAtMilliseconds
    }

    public var isConsistent: Bool {
        let timestampValid = evidenceObservedAtMilliseconds.map { $0 >= 0 } ?? true
        switch reportProductionState {
        case .produced: return report != nil && timestampValid
        case .notRequested, .notProduced: return report == nil && evidenceObservedAtMilliseconds == nil
        }
    }
}

public struct VerifiedInspectionReport {
    public let report: InspectionReport
    public let envelope: ReportEnvelope
    public let reference: ReportReference
    public init(report: InspectionReport, envelope: ReportEnvelope, reference: ReportReference) {
        self.report = report; self.envelope = envelope; self.reference = reference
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
    private let digestFactory: any DigestFactory
    private let directoryHandle: POSIXDirectoryHandle
    private let temporaryDirectoryHandle: POSIXDirectoryHandle
    private let objectsDirectoryHandle: POSIXDirectoryHandle
    private let rootLock: POSIXDirectoryFileLock
    private let recoveryBarrier: POSIXDirectoryFileLock

    public init(
        rootURL: URL,
        digestFactory: any DigestFactory,
        fileManager: FileManager = .default
    ) throws {
        self.rootURL = rootURL
        self.temporaryURL = rootURL.appendingPathComponent("tmp", isDirectory: true)
        self.objectsURL = rootURL.appendingPathComponent("objects", isDirectory: true)
        self.fileManager = fileManager
        self.digestFactory = digestFactory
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
            let temporaryHandle = try POSIXDirectoryHandle(parentDirectoryHandle: handle, childName: "tmp")
            let objectsHandle = try POSIXDirectoryHandle(parentDirectoryHandle: handle, childName: "objects")
            self.directoryHandle = handle
            self.temporaryDirectoryHandle = temporaryHandle
            self.objectsDirectoryHandle = objectsHandle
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
        rulesetVersion: String = "default-v1",
        evidenceObservedAtMilliseconds: Int64? = nil
    ) throws -> ReportReference {
        guard sourceByteCount > 0, report.byteCount == sourceByteCount,
              ReportReference.isDigest(sourceSHA256) else {
            throw ReportStoreError.invalidIdentity
        }
        let payload: Data
        do { payload = try InspectionReportExporter.encodeJSON(report) }
        catch { throw ReportStoreError.payloadTooLarge }
        guard !payload.isEmpty, payload.count <= Self.maximumPayloadBytes else {
            throw ReportStoreError.payloadTooLarge
        }
        let reportID = UUID()
        let payloadDigest = try sha256(payload)
        let envelope = ReportEnvelope(
            reportID: reportID, materialID: materialID, batchID: batchID,
            batchGeneration: batchGeneration, stagedObjectID: stagedObjectID,
            sourceSHA256: sourceSHA256, sourceByteCount: sourceByteCount,
            reportSchemaVersion: report.schemaVersion, payloadByteCount: Int64(payload.count),
            payloadSHA256: payloadDigest, inspectorVersion: inspectorVersion,
            rulesetVersion: rulesetVersion,
            evidenceObservedAtMilliseconds: evidenceObservedAtMilliseconds
        )
        guard envelope.isStructurallyValid else { throw ReportStoreError.invalidEnvelope }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let envelopeData = try encoder.encode(envelope)
        guard envelopeData.count <= Self.maximumEnvelopeBytes else { throw ReportStoreError.invalidEnvelope }
        let reference = ReportReference(
            reportID: reportID, envelopeSchemaVersion: envelope.envelopeSchemaVersion,
            reportSchemaVersion: report.schemaVersion, envelopeByteCount: Int64(envelopeData.count),
            envelopeSHA256: try sha256(envelopeData), payloadByteCount: Int64(payload.count),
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
        let partialName = name + ".partial"
        let partial = temporaryURL.appendingPathComponent(partialName, isDirectory: true)
        let final = objectsURL.appendingPathComponent(name, isDirectory: true)
        let created = partialName.withCString {
            mkdirat(temporaryDirectoryHandle.descriptor, $0, mode_t(0o700))
        }
        guard created == 0 else {
            if errno == EEXIST { throw ReportStoreError.objectAlreadyExists }
            throw ReportStoreError.unavailable
        }
        do {
            let partialHandle = try POSIXDirectoryHandle(
                parentDirectoryHandle: temporaryDirectoryHandle, childName: partialName
            )
            try writeRegularFile("payload.json", data: payload, in: partialHandle)
            try writeRegularFile("envelope.json", data: envelopeData, in: partialHandle)
            #if os(iOS)
            try fileManager.setAttributes([.protectionKey: FileProtectionType.complete],
                                          ofItemAtPath: partial.appendingPathComponent("payload.json").path)
            try fileManager.setAttributes([.protectionKey: FileProtectionType.complete],
                                          ofItemAtPath: partial.appendingPathComponent("envelope.json").path)
            #endif
            let verifiedPayload = try readRegularFile(
                "payload.json", in: partialHandle, maximumBytes: Self.maximumPayloadBytes
            )
            let verifiedEnvelope = try readRegularFile(
                "envelope.json", in: partialHandle, maximumBytes: Self.maximumEnvelopeBytes
            )
            guard verifiedPayload.count == payload.count,
                  try sha256(verifiedPayload) == payloadDigest,
                  verifiedEnvelope == envelopeData,
                  try sha256(verifiedEnvelope) == reference.envelopeSHA256 else {
                throw ReportStoreError.digestMismatch
            }
            let moved = partialName.withCString { source in
                name.withCString { destination in
                    renameat(temporaryDirectoryHandle.descriptor, source,
                             objectsDirectoryHandle.descriptor, destination)
                }
            }
            guard moved == 0 else {
                if errno == EEXIST { throw ReportStoreError.objectAlreadyExists }
                throw ReportStoreError.unavailable
            }
            _ = try POSIXDirectoryHandle(
                parentDirectoryHandle: objectsDirectoryHandle, childName: name
            )
            return reference
        } catch let error as ReportStoreError {
            throw error
        } catch {
            throw ReportStoreError.unavailable
        }
    }

    public func read(
        reference: ReportReference, materialID: UUID, batchID: UUID, batchGeneration: UUID,
        stagedObjectID: UUID, sourceSHA256: String, sourceByteCount: Int64
    ) throws -> InspectionReport {
        try readVerified(reference: reference, materialID: materialID, batchID: batchID,
                         batchGeneration: batchGeneration, stagedObjectID: stagedObjectID,
                         sourceSHA256: sourceSHA256, sourceByteCount: sourceByteCount).report
    }

    public func readVerified(
        reference: ReportReference,
        materialID: UUID,
        batchID: UUID,
        batchGeneration: UUID,
        stagedObjectID: UUID,
        sourceSHA256: String,
        sourceByteCount: Int64
    ) throws -> VerifiedInspectionReport {
        guard reference.isStructurallyValid else { throw ReportStoreError.invalidReference }
        let barrier: POSIXFileLockLease
        do { barrier = try recoveryBarrier.acquire(exclusive: false) }
        catch { throw ReportStoreError.unavailable }
        defer { barrier.release() }
        let rootLease: POSIXFileLockLease
        do { rootLease = try rootLock.acquire(exclusive: false) }
        catch { throw ReportStoreError.unavailable }
        defer { rootLease.release() }

        do {
            let objectHandle = try POSIXDirectoryHandle(
                parentDirectoryHandle: objectsDirectoryHandle,
                childName: reference.reportID.uuidString.lowercased()
            )
            let envelopeData = try readRegularFile(
                "envelope.json", in: objectHandle, maximumBytes: Self.maximumEnvelopeBytes
            )
            let payload = try readRegularFile(
                "payload.json", in: objectHandle, maximumBytes: Self.maximumPayloadBytes
            )
            guard Int64(envelopeData.count) == reference.envelopeByteCount,
                  try sha256(envelopeData) == reference.envelopeSHA256,
                  Int64(payload.count) == reference.payloadByteCount,
                  try sha256(payload) == reference.payloadSHA256 else {
                throw ReportStoreError.digestMismatch
            }
            let envelope = try JSONDecoder().decode(ReportEnvelope.self, from: envelopeData)
            guard envelope.isStructurallyValid else { throw ReportStoreError.invalidEnvelope }
            guard envelope.envelopeSchemaVersion == reference.envelopeSchemaVersion,
                  envelope.reportID == reference.reportID,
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
            let report = try InspectionReport.decodeValidatedJSON(payload)
            return VerifiedInspectionReport(report: report, envelope: envelope, reference: reference)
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
        try validateRootPathIdentity()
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
        try validateRootPathIdentity()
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

    private func writeRegularFile(
        _ name: String,
        data: Data,
        in directory: POSIXDirectoryHandle
    ) throws {
        let descriptor = name.withCString {
            openat(directory.descriptor, $0,
                   O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
                   mode_t(0o600))
        }
        guard descriptor >= 0 else { throw ReportStoreError.unavailable }
        defer { _ = close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              metadata.st_uid == geteuid(),
              metadata.st_nlink == 1,
              (metadata.st_mode & mode_t(0o7777)) == mode_t(0o600) else {
            throw ReportStoreError.unsafeFilesystemObject
        }
        var offset = 0
        while offset < data.count {
            let written = data.withUnsafeBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return -1 }
                #if canImport(Darwin)
                return Darwin.write(descriptor, base.advanced(by: offset), data.count - offset)
                #elseif canImport(Glibc)
                return Glibc.write(descriptor, base.advanced(by: offset), data.count - offset)
                #else
                return -1
                #endif
            }
            if written < 0 && errno == EINTR { continue }
            guard written > 0 else { throw ReportStoreError.unavailable }
            offset += written
        }
    }

    private func readRegularFile(
        _ name: String,
        in directory: POSIXDirectoryHandle,
        maximumBytes: Int
    ) throws -> Data {
        let descriptor = name.withCString {
            openat(directory.descriptor, $0,
                   O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, mode_t(0))
        }
        guard descriptor >= 0 else {
            if errno == ENOENT { throw ReportStoreError.objectMissing }
            throw ReportStoreError.unsafeFilesystemObject
        }
        defer { _ = close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              metadata.st_uid == geteuid(),
              metadata.st_nlink == 1,
              (metadata.st_mode & mode_t(0o7777)) == mode_t(0o600),
              metadata.st_size > 0,
              metadata.st_size <= Int64(maximumBytes) else {
            throw ReportStoreError.unsafeFilesystemObject
        }
        var result = Data()
        result.reserveCapacity(Int(metadata.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                #if canImport(Darwin)
                return Darwin.read(descriptor, bytes.baseAddress, bytes.count)
                #elseif canImport(Glibc)
                return Glibc.read(descriptor, bytes.baseAddress, bytes.count)
                #else
                return -1
                #endif
            }
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw ReportStoreError.corruptObject
            }
            guard result.count <= maximumBytes - count else { throw ReportStoreError.payloadTooLarge }
            result.append(contentsOf: buffer.prefix(count))
        }
        guard result.count == Int(metadata.st_size) else { throw ReportStoreError.corruptObject }
        return result
    }

    private func validateRootPathIdentity() throws {
        var held = stat()
        guard fstat(directoryHandle.descriptor, &held) == 0 else {
            throw ReportStoreError.unavailable
        }
        var named = stat()
        let result = rootURL.path.withCString { lstat($0, &named) }
        guard result == 0,
              (named.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              named.st_dev == held.st_dev,
              named.st_ino == held.st_ino else {
            throw ReportStoreError.unsafeFilesystemObject
        }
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

    private func sha256(_ data: Data) throws -> String {
        let session = digestFactory.makeSession()
        try session.update(data)
        let digest = try session.finalizeHexDigest().lowercased()
        guard ReportReference.isDigest(digest) else { throw ReportStoreError.digestMismatch }
        return digest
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

    public static func readVerified(material: ImportedMaterialRecord, batchGeneration: UUID,
                                    store: ReportStore) throws -> VerifiedInspectionReport {
        guard material.reportPersistenceState == .persisted,
              let reference = material.reportReference,
              let stagedObjectID = material.stagedObjectID,
              let sourceSHA256 = material.sha256 else { throw ReportStoreError.invalidReference }
        return try store.readVerified(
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
