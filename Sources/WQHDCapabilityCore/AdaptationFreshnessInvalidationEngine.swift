import Foundation

public struct AdaptationFreshnessInvalidationEngine: Sendable {
    public init() {}
    public func evaluate(scopeID: String, knownDimensions: Set<String>,
                         changes: [AdaptationChangeSnapshot]) -> AdaptationFreshnessResult {
        guard !scopeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return AdaptationFreshnessResult(state: .unknown, invalidatedDimensions: [], retainedHistoryReadOnly: true)
        }
        let relevant = changes.filter { $0.scopeID == scopeID }
        if relevant.contains(where: {
            $0.eventID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0.changedDimensions.isEmpty
        }) {
            return AdaptationFreshnessResult(state: .unknown, invalidatedDimensions: [], retainedHistoryReadOnly: true)
        }
        var unique: [String: AdaptationChangeSnapshot] = [:]
        for event in relevant {
            if let prior = unique[event.eventID], prior != event {
                return AdaptationFreshnessResult(state: .conflict, invalidatedDimensions: [], retainedHistoryReadOnly: true)
            }
            unique[event.eventID] = event
        }
        let allDimensions = Set(unique.values.flatMap(\.changedDimensions))
        guard allDimensions.isSubset(of: knownDimensions) else {
            return AdaptationFreshnessResult(state: .unknown, invalidatedDimensions: allDimensions.sorted(),
                retainedHistoryReadOnly: true)
        }
        let dimensions = allDimensions.sorted()
        return AdaptationFreshnessResult(state: dimensions.isEmpty ? .current : .stale,
            invalidatedDimensions: dimensions, retainedHistoryReadOnly: true)
    }
}
