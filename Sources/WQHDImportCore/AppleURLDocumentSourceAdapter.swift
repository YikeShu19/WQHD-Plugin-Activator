import Foundation

/// Synchronous seams keep security-scope and file coordination lifetimes testable.
public protocol SecurityScopedURLAccessing: Sendable {
    func startAccessing(_ url: URL) -> Bool
    func stopAccessing(_ url: URL)
}

public protocol SynchronousFileReadCoordinating: Sendable {
    /// Returns true only when the accessor ran before this method returned.
    func coordinateRead(at url: URL, accessor: (URL) -> Void) throws -> Bool
}

/// Maps opaque selection IDs to picker-provided URLs only in memory.
/// It never writes or exposes those URLs through DocumentSelection or diagnostics.
public final class URLDocumentSourceAdapter: DocumentSourceAdapter, @unchecked Sendable {
    private let urlsBySelectionID: [UUID: URL]
    private let securityScope: any SecurityScopedURLAccessing
    private let coordinator: any SynchronousFileReadCoordinating
    private let makeReader: (URL) throws -> any CoordinatedByteReader
    private let closeReader: (any CoordinatedByteReader) -> Void

    public init(
        selections: [UUID: URL],
        securityScope: any SecurityScopedURLAccessing,
        coordinator: any SynchronousFileReadCoordinating,
        makeReader: @escaping (URL) throws -> any CoordinatedByteReader,
        closeReader: @escaping (any CoordinatedByteReader) -> Void = { _ in }
    ) {
        self.urlsBySelectionID = selections
        self.securityScope = securityScope
        self.coordinator = coordinator
        self.makeReader = makeReader
        self.closeReader = closeReader
    }

    public func withCoordinatedRead<Result>(
        selection: DocumentSelection,
        body: (any CoordinatedByteReader) throws -> Result
    ) throws -> Result {
        guard let sourceURL = urlsBySelectionID[selection.id] else {
            throw DocumentSourceAccessError.selectionUnavailable
        }
        guard securityScope.startAccessing(sourceURL) else {
            throw DocumentSourceAccessError.accessDenied
        }
        defer { securityScope.stopAccessing(sourceURL) }

        var bodyResult: Swift.Result<Result, Error>?
        let accessorRan: Bool
        do {
            accessorRan = try coordinator.coordinateRead(at: sourceURL) { coordinatedURL in
                // Ignore a misbehaving coordinator that invokes its accessor more than once.
                guard bodyResult == nil else { return }
                do {
                    let reader = try self.makeReader(coordinatedURL)
                    defer { self.closeReader(reader) }
                    bodyResult = .success(try body(reader))
                } catch {
                    bodyResult = .failure(error)
                }
            }
        } catch {
            // A coordinator failure always wins, even if a broken implementation
            // invoked its accessor before reporting the failure.
            throw DocumentSourceAccessError.coordinationFailed((error as NSError).code)
        }

        guard accessorRan, let bodyResult else {
            throw DocumentSourceAccessError.coordinationFailed(nil)
        }
        return try bodyResult.get()
    }
}

#if canImport(Darwin)
private struct SystemSecurityScopedURLAccess: SecurityScopedURLAccessing {
    func startAccessing(_ url: URL) -> Bool { url.startAccessingSecurityScopedResource() }
    func stopAccessing(_ url: URL) { url.stopAccessingSecurityScopedResource() }
}

private struct NSFileCoordinatorReadAdapter: SynchronousFileReadCoordinating {
    func coordinateRead(at url: URL, accessor: (URL) -> Void) throws -> Bool {
        let fileCoordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var accessorRan = false
        fileCoordinator.coordinate(
            readingItemAt: url,
            options: [],
            error: &coordinationError
        ) { coordinatedURL in
            accessorRan = true
            accessor(coordinatedURL)
        }
        if let coordinationError { throw coordinationError }
        return accessorRan
    }
}

private final class FileHandleCoordinatedByteReader: CoordinatedByteReader {
    private let handle: FileHandle
    init(url: URL) throws { handle = try FileHandle(forReadingFrom: url) }
    func read(maxBytes: Int) throws -> Data? {
        guard maxBytes > 0 else { return Data() }
        let data = try handle.read(upToCount: maxBytes) ?? Data()
        return data.isEmpty ? nil : data
    }
    func close() { try? handle.close() }
    deinit { close() }
}

/// Production Apple-platform adapter. The caller supplies URLs obtained from
/// the system document picker; this type does not enumerate files or persist bookmarks.
public extension URLDocumentSourceAdapter {
    static func applePickerBacked(selections: [UUID: URL]) -> URLDocumentSourceAdapter {
        URLDocumentSourceAdapter(
            selections: selections,
            securityScope: SystemSecurityScopedURLAccess(),
            coordinator: NSFileCoordinatorReadAdapter(),
            makeReader: { try FileHandleCoordinatedByteReader(url: $0) },
            closeReader: { ($0 as? FileHandleCoordinatedByteReader)?.close() }
        )
    }
}
#endif
