import Foundation
import WQHDCoreByteViewPrototype

/// Connects a private staged object to the ByteView-based P1 parser.
/// The staged file is exposed only as a read-only Data value inside the synchronous closure.
public struct StagedObjectInspector: StagedMaterialInspector, Sendable {
    private let stagingStore: LocalStagingStore
    private let parser: StaticInspector

    public init(stagingStore: LocalStagingStore, parser: StaticInspector = StaticInspector()) {
        self.stagingStore = stagingStore
        self.parser = parser
    }

    public func inspectReport(
        objectID: UUID,
        fileName: String,
        expectedByteCount: Int64,
        expectedSHA256: String,
        cancellationCheck: @escaping @Sendable () -> Bool = { false }
    ) throws -> InspectionReport {
        try stagingStore.withVerifiedReadOnlyData(
            objectID: objectID,
            expectedByteCount: expectedByteCount,
            expectedSHA256: expectedSHA256,
            cancellationCheck: cancellationCheck
        ) { data in
            try parser.inspect(data: data, fileName: fileName, cancellationCheck: cancellationCheck)
        }
    }

    public func inspectExecution(
        objectID: UUID,
        fileName: String,
        expectedByteCount: Int64,
        expectedSHA256: String,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) throws -> InspectionExecutionResult {
        do {
            let report = try inspectReport(
                objectID: objectID, fileName: fileName,
                expectedByteCount: expectedByteCount, expectedSHA256: expectedSHA256,
                cancellationCheck: cancellationCheck
            )
            let observedAt = Int64(Date().timeIntervalSince1970 * 1000)
            return InspectionExecutionResult(
                inspectionStatus: report.kind == .unknown ? .unsupported : .ready,
                reportProductionState: .produced, report: report,
                evidenceObservedAtMilliseconds: observedAt
            )
        } catch let error as StaticInspectionError {
            switch error {
            case .truncated:
                return InspectionExecutionResult(inspectionStatus: .truncated, reportProductionState: .notProduced, report: nil)
            case .malformed:
                return InspectionExecutionResult(inspectionStatus: .malformed, reportProductionState: .notProduced, report: nil)
            case .unsupported:
                return InspectionExecutionResult(inspectionStatus: .unsupported, reportProductionState: .notProduced, report: nil)
            case .inputTooLarge:
                return InspectionExecutionResult(inspectionStatus: .failed, reportProductionState: .notProduced, report: nil)
            case .cancelled:
                throw StagingStoreError.cancelled
            }
        }
    }

    public func inspect(
        objectID: UUID,
        fileName: String,
        expectedByteCount: Int64,
        expectedSHA256: String
    ) throws -> InspectionStatus {
        try inspect(objectID: objectID, fileName: fileName, expectedByteCount: expectedByteCount, expectedSHA256: expectedSHA256, cancellationCheck: { false })
    }

    public func inspect(
        objectID: UUID,
        fileName: String,
        expectedByteCount: Int64,
        expectedSHA256: String,
        cancellationCheck: @escaping @Sendable () -> Bool
    ) throws -> InspectionStatus {
        do {
            let report = try inspectReport(
                objectID: objectID,
                fileName: fileName,
                expectedByteCount: expectedByteCount,
                expectedSHA256: expectedSHA256,
                cancellationCheck: cancellationCheck
            )
            return report.kind == .unknown ? .unsupported : .ready
        } catch let error as StaticInspectionError {
            switch error {
            case .truncated: return .truncated
            case .malformed: return .malformed
            case .unsupported: return .unsupported
            case .inputTooLarge: return .failed
            case .cancelled: throw StagingStoreError.cancelled
            }
        }
    }
}
