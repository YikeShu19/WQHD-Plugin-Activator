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
