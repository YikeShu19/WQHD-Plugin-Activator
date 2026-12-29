import Foundation

public struct AdaptationFreshnessInvalidationEngine: Sendable {
    public init() {}
    public func evaluate(scopeID: String, knownDimensions: Set<String>,
                         changes: [AdaptationChangeSnapshot]) -> AdaptationFreshnessResult {
        let relevant = changes.filter { $0.scopeID == scopeID }
        if relevant.contains(where: { $0.eventID.isEmpty }) {
            return AdaptationFreshnessResult(state: .unknown, invalidatedDimensions: [], retainedHistoryReadOnly: true)
        }
        let dimensions = Set(relevant.flatMap(\.changedDimensions)).intersection(knownDimensions)
        let duplicateEvent = Set(relevant.map(\.eventID)).count != relevant.count
        return AdaptationFreshnessResult(
            state: duplicateEvent ? .conflict : (dimensions.isEmpty ? .current : .stale),
            invalidatedDimensions: dimensions.sorted(), retainedHistoryReadOnly: true)
    }
}
