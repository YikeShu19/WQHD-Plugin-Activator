import Foundation

public enum AdaptationRecommendationPresentationState: String, Codable, Hashable, Sendable {
    case advisory = "ADVISORY"
    case contextUnknown = "CONTEXT_UNKNOWN"
}

public struct AdaptationRecommendationPresentationItem: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let sourceFeatureID: String
    public let recommendedFeatureID: String
    public let state: AdaptationRecommendationPresentationState
    public let advisory: Bool
    public let titleLocalizationKey: String
    public let detailLocalizationKey: String
    public let evidenceReferenceIDs: [String]
}

public struct AdaptationRecommendationPresentation: Codable, Hashable, Sendable {
    public let items: [AdaptationRecommendationPresentationItem]
    public let isAdvisoryOnly: Bool

    public init(items: [AdaptationRecommendationPresentationItem], isAdvisoryOnly: Bool) {
        self.items = items
        self.isAdvisoryOnly = isAdvisoryOnly
    }
}

public enum AdaptationRecommendationPresentationMapper {
    public static func map(_ features: [AdaptationFeatureGraphDefinition],
                           hasObservationContext: Bool) -> AdaptationRecommendationPresentation {
        var rows: [AdaptationRecommendationPresentationItem] = []
        for feature in features.sorted(by: { $0.featureID < $1.featureID }) {
            for target in Set(feature.recommends ?? []).sorted() {
                rows.append(.init(
                    id: feature.featureID + "->" + target,
                    sourceFeatureID: feature.featureID,
                    recommendedFeatureID: target,
                    state: hasObservationContext ? .advisory : .contextUnknown,
                    advisory: true,
                    titleLocalizationKey: "adaptation.recommendation.title",
                    detailLocalizationKey: hasObservationContext
                        ? "adaptation.recommendation.advisoryOnly"
                        : "adaptation.recommendation.contextUnknown",
                    evidenceReferenceIDs: Array(Set(feature.evidenceRefs + feature.keys.flatMap(\.evidenceRefs))).sorted()
                ))
            }
        }
        rows.sort { ($0.sourceFeatureID, $0.recommendedFeatureID) < ($1.sourceFeatureID, $1.recommendedFeatureID) }
        return .init(items: rows, isAdvisoryOnly: true)
    }
}
