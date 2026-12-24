import Foundation

/// Thread-safe cancellation state with a synchronous commit gate.
/// The gate gives cancellation and manifest publication a single linearization order.
public final class ImportCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var cancellationProbe: (@Sendable () -> Bool)?

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public func installCancellationProbe(_ probe: @escaping @Sendable () -> Bool) {
        lock.lock()
        cancellationProbe = probe
        lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock()
        let localCancellation = cancelled
        let probe = cancellationProbe
        lock.unlock()
        // Never hold the local cancellation lock while reading the shared repository.
        return localCancellation || (probe?() ?? false)
    }

    /// Runs a short synchronous commit only if cancellation has not won the race.
    /// The lock remains held through the operation, so cancel() either precedes
    /// the operation (which is skipped) or follows its completed publication.
    @discardableResult
    public func performIfNotCancelled(_ operation: () throws -> Void) rethrows -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        try operation()
        return true
    }
}
