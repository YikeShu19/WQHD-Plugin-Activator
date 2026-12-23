import Foundation

public struct ImportPolicy: Sendable, Equatable, Codable {
    public static let p1MaximumSingleItemBytes: Int64 = 64 * 1024 * 1024

    public let version: Int
    public let maxSingleItemBytes: Int64
    public let maxBatchItems: Int
    public let maxBatchBytes: Int64
    public let minimumFreeSpaceReserveBytes: Int64
    public let copyChunkBytes: Int
    public let maxConcurrentCopies: Int

    public init(
        version: Int,
        maxSingleItemBytes: Int64,
        maxBatchItems: Int,
        maxBatchBytes: Int64,
        minimumFreeSpaceReserveBytes: Int64,
        copyChunkBytes: Int,
        maxConcurrentCopies: Int
    ) {
        self.version = version
        self.maxSingleItemBytes = maxSingleItemBytes
        self.maxBatchItems = maxBatchItems
        self.maxBatchBytes = maxBatchBytes
        self.minimumFreeSpaceReserveBytes = minimumFreeSpaceReserveBytes
        self.copyChunkBytes = copyChunkBytes
        self.maxConcurrentCopies = maxConcurrentCopies
    }

    // Proposal only: these are not approved product defaults.
    public static let recommendedDraft = ImportPolicy(
        version: 1,
        maxSingleItemBytes: 64 * 1024 * 1024,
        maxBatchItems: 16,
        maxBatchBytes: 256 * 1024 * 1024,
        minimumFreeSpaceReserveBytes: 512 * 1024 * 1024,
        copyChunkBytes: 1024 * 1024,
        maxConcurrentCopies: 1
    )

    public func validate() throws {
        guard version > 0 else { throw ImportPolicyError.invalidVersion }
        guard maxSingleItemBytes > 0,
              maxSingleItemBytes <= Self.p1MaximumSingleItemBytes else {
            throw ImportPolicyError.invalidSingleItemLimit
        }
        guard maxBatchItems > 0 else { throw ImportPolicyError.invalidBatchItemLimit }
        guard maxBatchBytes > 0 else { throw ImportPolicyError.invalidBatchByteLimit }
        guard minimumFreeSpaceReserveBytes >= 0 else {
            throw ImportPolicyError.invalidFreeSpaceReserve
        }
        guard (4 * 1024 ... 4 * 1024 * 1024).contains(copyChunkBytes) else {
            throw ImportPolicyError.invalidChunkSize
        }
        guard maxConcurrentCopies == 1 else {
            throw ImportPolicyError.concurrentCopyMustBeOne
        }
    }
}

public enum ImportPolicyError: Error, Equatable {
    case invalidVersion
    case invalidSingleItemLimit
    case invalidBatchItemLimit
    case invalidBatchByteLimit
    case invalidFreeSpaceReserve
    case invalidChunkSize
    case concurrentCopyMustBeOne
}

public enum ImportBudgetError: Error, Equatable {
    case invalidByteCount
    case batchItemLimitExceeded
    case batchByteLimitExceeded
    case singleItemLimitExceeded
    case itemAlreadyInProgress
    case noItemInProgress
    case capacityUnavailable
    case insufficientFreeSpace
    case arithmeticOverflow
}

public struct BatchBudget: Sendable {
    public let policy: ImportPolicy
    public private(set) var selectedItemCount = 0
    public private(set) var committedBytes: Int64 = 0
    public private(set) var currentItemBytes: Int64?

    public init(policy: ImportPolicy) throws {
        try policy.validate()
        self.policy = policy
    }

    public var totalReservedBatchBytes: Int64 {
        committedBytes + (currentItemBytes ?? 0)
    }

    public mutating func beginItem() throws {
        guard currentItemBytes == nil else { throw ImportBudgetError.itemAlreadyInProgress }
        guard selectedItemCount < policy.maxBatchItems else {
            throw ImportBudgetError.batchItemLimitExceeded
        }
        selectedItemCount += 1
        currentItemBytes = 0
    }

    public mutating func consume(_ byteCount: Int64) throws {
        guard byteCount >= 0 else { throw ImportBudgetError.invalidByteCount }
        guard let current = currentItemBytes else {
            throw ImportBudgetError.noItemInProgress
        }
        let itemSum = current.addingReportingOverflow(byteCount)
        guard !itemSum.overflow else { throw ImportBudgetError.arithmeticOverflow }
        guard itemSum.partialValue <= policy.maxSingleItemBytes else {
            throw ImportBudgetError.singleItemLimitExceeded
        }
        let batchSum = committedBytes.addingReportingOverflow(itemSum.partialValue)
        guard !batchSum.overflow else { throw ImportBudgetError.arithmeticOverflow }
        guard batchSum.partialValue <= policy.maxBatchBytes else {
            throw ImportBudgetError.batchByteLimitExceeded
        }
        currentItemBytes = itemSum.partialValue
    }

    public mutating func finishItem() throws {
        guard let current = currentItemBytes else {
            throw ImportBudgetError.noItemInProgress
        }
        let sum = committedBytes.addingReportingOverflow(current)
        guard !sum.overflow else { throw ImportBudgetError.arithmeticOverflow }
        committedBytes = sum.partialValue
        currentItemBytes = nil
    }

    // The attempted selection still counts toward maxBatchItems.
    // Bytes from an aborted partial object are released from the batch budget.
    public mutating func abortCurrentItem() {
        currentItemBytes = nil
    }
}

public enum StorageCapacityGate {
    public static func validate(
        availableBytes: Int64?,
        expectedWriteBytes: Int64,
        reserveBytes: Int64
    ) throws {
        guard let availableBytes, availableBytes >= 0 else {
            throw ImportBudgetError.capacityUnavailable
        }
        guard expectedWriteBytes >= 0, reserveBytes >= 0 else {
            throw ImportBudgetError.invalidByteCount
        }
        let remaining = availableBytes.subtractingReportingOverflow(expectedWriteBytes)
        guard !remaining.overflow else { throw ImportBudgetError.arithmeticOverflow }
        guard remaining.partialValue >= reserveBytes else {
            throw ImportBudgetError.insufficientFreeSpace
        }
    }
}
