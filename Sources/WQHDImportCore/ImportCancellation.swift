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

    /// Throttled parser checkpoints avoid a manifest read for every parsed record.
    /// Persistent cancellation is re-read every interval checkpoints.
    public func makeCheckpoint(interval: Int = 64) -> @Sendable () -> Bool {
        let checkpoint = ImportCancellationCheckpoint(cancellation: self, interval: max(1, interval))
        return { checkpoint.shouldCancel() }
    }

    fileprivate var isLocallyCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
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


private final class ImportCancellationCheckpoint: @unchecked Sendable {
    private let lock = NSLock()
    private let cancellation: ImportCancellation
    private let interval: Int
    private var invocationCount = 0
    init(cancellation: ImportCancellation, interval: Int) {
        self.cancellation = cancellation
        self.interval = interval
    }
    func shouldCancel() -> Bool {
        // The in-process flag is cheap and must be observed at every 64KiB read/parser
        // checkpoint. Only the cross-manager repository probe is throttled.
        if cancellation.isLocallyCancelled { return true }
        lock.lock()
        invocationCount += 1
        let shouldPoll = invocationCount == 1 || invocationCount % interval == 0
        lock.unlock()
        return shouldPoll && cancellation.isCancelled
    }
}
