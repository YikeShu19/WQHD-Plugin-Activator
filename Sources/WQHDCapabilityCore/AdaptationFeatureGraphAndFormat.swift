import Foundation

extension AdaptationJSONValue: Hashable {
    public func hash(into hasher: inout Hasher) {
        switch self {
        case .object(let values):
            hasher.combine(0)
            for key in values.keys.sorted() { hasher.combine(key); hasher.combine(values[key]) }
        case .array(let values): hasher.combine(1); values.forEach { hasher.combine($0) }
        case .string(let value): hasher.combine(2); hasher.combine(value)
        case .number(let value): hasher.combine(3); hasher.combine(value)
        case .bool(let value): hasher.combine(4); hasher.combine(value)
        case .null: hasher.combine(5)
        }
    }
}

public struct AdaptationFeatureGraphDefinition: Codable, Hashable, Sendable {
    public let featureID: String
    public let keys: [AdaptationFeatureKeyDefinition]
    public let requires: [String]
    public let conflictsWith: [String]
    public let supersedes: [String]
    public let recommends: [String]?
    public let conditionalOn: AdaptationConditionExpression?
    public let partialWriteAllowed: Bool
    public init(featureID: String, keys: [AdaptationFeatureKeyDefinition], requires: [String] = [],
                conflictsWith: [String] = [], supersedes: [String] = [], recommends: [String]? = nil,
                conditionalOn: AdaptationConditionExpression? = nil, partialWriteAllowed: Bool = false) {
        self.featureID = featureID; self.keys = keys; self.requires = requires
        self.conflictsWith = conflictsWith; self.supersedes = supersedes
        self.recommends = recommends; self.conditionalOn = conditionalOn
        self.partialWriteAllowed = partialWriteAllowed
    }
}
public struct AdaptationFeatureGraphResult: Codable, Hashable, Sendable {
    public let status: AdaptationValidationStatus
    public let issues: [AdaptationValidationIssue]
}
public struct AdaptationFeatureGraphValidator: Sendable {
    public init() {}
    public func validate(_ features: [AdaptationFeatureGraphDefinition],
                         observations: [String: AdaptationObservedKeyState] = [:],
                         activeFeatureIDs: Set<String>? = nil) -> AdaptationFeatureGraphResult {
        var issues: [AdaptationValidationIssue] = []
        let ids = Set(features.map(\.featureID))
        if ids.count != features.count { issues.append(.init(code: "WQADP-SCH-008", status: .fail, path: "features")) }
        
        for feature in features {
            if feature.partialWriteAllowed { issues.append(.init(code: "WQADP-GRP-012", status: .fail, path: feature.featureID)) }
            var keyIDs = Set<String>(), paths = Set<String>()
            for key in feature.keys {
                let duplicatePath = key.keyPath.map { !paths.insert($0).inserted } ?? false
                if !key.isStructurallyValid || !keyIDs.insert(key.keyID).inserted || duplicatePath {
                    issues.append(.init(code: "WQADP-GRP-009", status: .fail, path: feature.featureID+"."+key.keyID))
                }
                if key.presenceSemantics == .unknown || key.valueType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    issues.append(.init(code: "WQADP-GRP-013", status: .unknown, path: feature.featureID+"."+key.keyID))
                }
                if (key.role == .derived || key.role == .observationOnly) && key.writePolicy != .forbidden {
                    issues.append(.init(code: "WQADP-GRP-007", status: .fail, path: feature.featureID+"."+key.keyID))
                }
            }
            for reference in feature.requires + feature.conflictsWith + feature.supersedes + (feature.recommends ?? []) where !ids.contains(reference) {
                issues.append(.init(code: "WQADP-GRP-006", status: .fail, path: feature.featureID+"."+reference))
            }
            if let condition = feature.conditionalOn {
                switch AdaptationConditionEvaluator().evaluate(condition, observations: observations) {
                case .pass: break
                case .fail: issues.append(.init(code: "WQADP-CND-002", status: .blocked, path: feature.featureID+".conditional_on"))
                case .unknown: issues.append(.init(code: "WQADP-CND-003", status: .unknown, path: feature.featureID+".conditional_on"))
                }
            }
            for reference in Set(feature.requires).intersection(feature.conflictsWith) {
                issues.append(.init(code: "WQADP-GRP-008", status: .fail, path: feature.featureID+"."+reference))
            }
        }
        if hasCycle(features, relation: { $0.requires }) { issues.append(.init(code: "WQADP-GRP-004", status: .fail, path: "requires")) }
        if hasCycle(features, relation: { $0.supersedes }) { issues.append(.init(code: "WQADP-GRP-015", status: .fail, path: "supersedes")) }
        issues.sort { ($0.code,$0.path) < ($1.code,$1.path) }
        return AdaptationFeatureGraphResult(status: issues.contains(where: { $0.status == .fail }) ? .fail :
            (issues.contains(where: { $0.status == .blocked }) ? .blocked : (issues.isEmpty ? .pass : .unknown)), issues: issues)
    }
    private func hasCycle(_ features: [AdaptationFeatureGraphDefinition],
                          relation: (AdaptationFeatureGraphDefinition) -> [String]) -> Bool {
        let map = Dictionary(features.map { ($0.featureID, $0) }, uniquingKeysWith: { first,_ in first })
        var visiting = Set<String>(), visited = Set<String>()
        func visit(_ id: String) -> Bool {
            if visiting.contains(id) { return true }
            if visited.contains(id) { return false }
            visiting.insert(id)
            if let feature = map[id] {
                for next in relation(feature) where map[next] != nil { if visit(next) { return true } }
            }
            visiting.remove(id); visited.insert(id); return false
        }
        return map.keys.sorted().contains(where: visit)
    }
}
public struct AdaptationDataFormatProfileValidator: Sendable {
    public init() {}
    public func validate(_ profile: AdaptationDataFormatProfile) -> AdaptationValidationResult {
        var issues: [AdaptationValidationIssue] = []
        if !profile.isStructurallyValid { issues.append(.init(code: "WQADP-FMT-006", status: .fail, path: profile.formatID)) }
        let supportedContainers: Set<String> = ["PLIST", "JSON", "SQLITE", "PROTOBUF", "CUSTOM_BINARY", "KEY_VALUE"]
        let supportedEncodings: Set<String> = ["UTF-8", "UTF8", "UTF-16", "UTF16", "BINARY"]
        let container = profile.containerFormat.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let encoding = profile.encoding.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !supportedContainers.contains(container) || !supportedEncodings.contains(encoding) ||
            profile.parserProfileVersion == "UNKNOWN" || profile.duplicateKeyPolicy == "UNKNOWN" ||
            profile.unknownFieldPolicy == "UNKNOWN" || profile.truncationPolicy == "UNKNOWN" {
            issues.append(.init(code: "WQADP-FMT-002", status: .unknown, path: profile.formatID))
        }
        if profile.compressionState == "UNKNOWN" || profile.encryptionState == "UNKNOWN" {
            issues.append(.init(code: "WQADP-FMT-009", status: .unknown, path: profile.formatID))
        }
        if profile.maximumLength == nil || profile.maximumDepth == nil || profile.maximumEntries == nil ||
            profile.evidenceRefs.isEmpty {
            issues.append(.init(code: "WQADP-FMT-006", status: .unknown, path: profile.formatID))
        }
        if profile.roundTripGuarantee == "FAILED" {
            issues.append(.init(code: "WQADP-FMT-011", status: .fail, path: profile.formatID))
        } else if profile.roundTripGuarantee != "VERIFIED" {
            issues.append(.init(code: "WQADP-FMT-010", status: .unknown, path: profile.formatID))
        }
        issues.sort { ($0.code,$0.path) < ($1.code,$1.path) }
        return AdaptationValidationResult(status: issues.contains(where: { $0.status == .fail }) ? .fail :
            (issues.isEmpty ? .pass : .unknown), issues: issues)
    }
}
public struct AdaptationValidationResult: Codable, Hashable, Sendable {
    public let status: AdaptationValidationStatus
    public let issues: [AdaptationValidationIssue]
}
