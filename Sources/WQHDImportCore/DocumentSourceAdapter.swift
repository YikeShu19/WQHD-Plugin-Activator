import Foundation

/// Opaque, in-memory selection identity. It intentionally contains no URL or path.
public struct DocumentSelection: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let displayName: String
    public let declaredExtension: String?
    public let reportedSize: Int64?

    public init(
        id: UUID = UUID(),
        displayName: String,
        declaredExtension: String?,
        reportedSize: Int64?
    ) {
        self.id = id
        self.displayName = displayName
        self.declaredExtension = declaredExtension
        self.reportedSize = reportedSize
    }
}

public enum DocumentSourceAccessError: Error, Equatable {
    case accessDenied
    case selectionUnavailable
    case coordinationFailed(Int32?)
}

/// The implementation must keep external URL/security scope inside this synchronous call.
/// The reader and its underlying file handle must not escape the body closure.
public protocol DocumentSourceAdapter: Sendable {
    func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result
}
