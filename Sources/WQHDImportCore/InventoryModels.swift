import Foundation

public enum TransferStatus: String, Sendable, Codable {
    case queued, reading, staged, failed, cancelled
}

public enum InspectionStatus: String, Sendable, Codable {
    case notStarted, ready, unsupported, malformed, truncated, failed
}

public enum ImportBatchStatus: String, Sendable, Codable {
    case queued, importing, completed, completedWithIssues, cancelled, failed, interrupted
}

public struct TerminalBatchOutcome: Sendable, Equatable, Codable {
    public let status: ImportBatchStatus
    public let materialIDs: [UUID]
    public let issueIDs: [UUID]
    public let requestedItemCount: Int
    public let cancellationRequestID: UUID?
    /// Canonical immutable summary payload retained even if individual inventory rows are later deleted.
    public let canonicalSummary: Data
    /// Stable non-cryptographic fingerprint of the complete terminal record summary.
    public let summaryFingerprint: String

    public init(
        status: ImportBatchStatus,
        batchID: UUID,
        generation: UUID,
        requestedItemCount: Int,
        cancellationRequestID: UUID?,
        materials: [ImportedMaterialRecord],
        issues: [ImportIssueRecord]
    ) throws {
        self.status = status
        self.materialIDs = materials.map(\.id).sorted { $0.uuidString < $1.uuidString }
        self.issueIDs = issues.map(\.id).sorted { $0.uuidString < $1.uuidString }
        self.requestedItemCount = requestedItemCount
        self.cancellationRequestID = cancellationRequestID
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let materialData = try encoder.encode(materials.sorted {
            if $0.selectionIndex != $1.selectionIndex { return $0.selectionIndex < $1.selectionIndex }
            return $0.id.uuidString < $1.id.uuidString
        })
        let issueData = try encoder.encode(issues.sorted { $0.id.uuidString < $1.id.uuidString })
        let cancellationID = cancellationRequestID?.uuidString.lowercased() ?? "-"
        var canonical = Data("wqhd-terminal-v1|\(batchID.uuidString.lowercased())|\(generation.uuidString.lowercased())|\(status.rawValue)|\(requestedItemCount)|\(cancellationID)|".utf8)
        canonical.append(materialData)
        canonical.append(0)
        canonical.append(issueData)
        self.canonicalSummary = canonical
        self.summaryFingerprint = Self.fingerprint(canonical)
    }

    public static func hasValidFingerprint(_ outcome: TerminalBatchOutcome) -> Bool {
        outcome.summaryFingerprint == fingerprint(outcome.canonicalSummary)
    }

    private static func fingerprint(_ data: Data) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(format: "%016llx", hash)
    }
}

public enum CancellationRequestResult: Sendable, Equatable {
    case accepted
    case alreadyRequested
    case alreadyTerminal
}

public struct MaterialOutcome: Sendable, Equatable {
    public let transfer: TransferStatus
    public let inspection: InspectionStatus

    public init(transfer: TransferStatus, inspection: InspectionStatus) {
        self.transfer = transfer
        self.inspection = inspection
    }
}

public enum ImportBatchStateDeriver {
    public static func derive(
        requestedItemCount: Int,
        outcomes: [MaterialOutcome],
        isCancelled: Bool,
        isImporting: Bool
    ) -> ImportBatchStatus {
        if isCancelled { return .cancelled }
        if isImporting { return .importing }
        guard requestedItemCount > 0 else { return .cancelled }
        guard outcomes.count == requestedItemCount else { return .importing }

        let staged = outcomes.filter { $0.transfer == .staged }
        if staged.isEmpty {
            let allFailedOrCancelled = outcomes.allSatisfy {
                $0.transfer == .failed || $0.transfer == .cancelled
            }
            return allFailedOrCancelled ? .failed : .importing
        }

        let allClean = outcomes.allSatisfy {
            $0.transfer == .staged && $0.inspection == .ready
        }
        return allClean ? .completed : .completedWithIssues
    }
}

public struct InventorySortKey: Sendable, Equatable {
    public let createdAtMilliseconds: Int64
    public let batchID: String
    public let selectionIndex: Int

    public init(createdAtMilliseconds: Int64, batchID: String, selectionIndex: Int) {
        self.createdAtMilliseconds = createdAtMilliseconds
        self.batchID = batchID
        self.selectionIndex = selectionIndex
    }
}

public enum InventoryOrdering {
    public static func lessThan(_ lhs: InventorySortKey, _ rhs: InventorySortKey) -> Bool {
        if lhs.createdAtMilliseconds != rhs.createdAtMilliseconds {
            return lhs.createdAtMilliseconds < rhs.createdAtMilliseconds
        }
        if lhs.batchID != rhs.batchID {
            return lhs.batchID < rhs.batchID
        }
        return lhs.selectionIndex < rhs.selectionIndex
    }
}

public enum SafeDisplayName {
    private static let bidiControls: Set<UInt32> = Set(
        [0x061C, 0x200E, 0x200F] + Array(0x202A...0x202E) + Array(0x2066...0x2069)
    )

    public static func normalize(_ raw: String, maximumScalars: Int = 256) -> String {
        let normalized = raw.precomposedStringWithCanonicalMapping
        let filtered = normalized.unicodeScalars.filter { scalar in
            (!CharacterSet.controlCharacters.contains(scalar) || scalar.value == 0x200D) &&
            !bidiControls.contains(scalar.value) &&
            scalar != "/" && scalar != "\\"
        }
        let trimmed = String(String.UnicodeScalarView(filtered))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let scalarBudget = max(1, maximumScalars)
        var accepted = ""
        var acceptedScalarCount = 0
        for character in trimmed {
            let characterScalarCount = character.unicodeScalars.count
            guard characterScalarCount <= scalarBudget - acceptedScalarCount else { break }
            accepted.append(character)
            acceptedScalarCount += characterScalarCount
        }
        let bounded = accepted.precomposedStringWithCanonicalMapping
        return bounded.isEmpty ? "未命名文件" : bounded
    }
}
