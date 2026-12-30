import Foundation

public enum AdaptationCompressionObservation: String, Codable, Hashable, Sendable {
    case compressed = "COMPRESSED"
    case notCompressed = "NOT_COMPRESSED"
    case unknown = "UNKNOWN"
}

public struct AdaptationCompressionInspection: Codable, Hashable, Sendable {
    public let observation: AdaptationCompressionObservation
    public let basis: String
    public init(observation: AdaptationCompressionObservation, basis: String) {
        self.observation = observation
        self.basis = basis
    }
}

public struct AdaptationCompressionEvidenceInspector: Sendable {
    private let inspectBody: @Sendable (Data, String) -> AdaptationCompressionInspection

    /// The caller must provide a format-specific, bounded, read-only inspector.
    public init(inspect: @escaping @Sendable (Data, String) -> AdaptationCompressionInspection) {
        self.inspectBody = inspect
    }

    public func inspect(_ data: Data, container: String) -> AdaptationCompressionInspection {
        let result = inspectBody(data, container.uppercased())
        guard !result.basis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              result.basis.utf8.count <= 512 else {
            return .init(observation: .unknown, basis: "")
        }
        return result
    }

    public func matchesDeclaredState(_ declaredState: String, inspection: AdaptationCompressionInspection) -> Bool? {
        switch (declaredState, inspection.observation) {
        case ("NONE", .notCompressed): return true
        case ("NONE", .compressed): return false
        case ("COMPRESSED", .compressed): return true
        case ("COMPRESSED", .notCompressed): return false
        default: return nil
        }
    }
}
