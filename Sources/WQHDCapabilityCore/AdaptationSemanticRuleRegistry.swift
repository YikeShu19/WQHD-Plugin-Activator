import Foundation

public enum AdaptationSemanticRuleOutcome: String, Codable, Hashable, Sendable {
    case pass = "PASS"
    case fail = "FAIL"
    case unknown = "UNKNOWN"
}

public struct AdaptationSemanticRuleRegistration: Sendable {
    public let ruleID: String
    public let implementationVersion: String
    public let supportedSchemaVersions: Set<String>
    public let supportedProfileRevisions: Set<Int>
    public let supportedContainers: Set<String>
    public let maximumNodes: Int
    public let maximumDepth: Int
    private let evaluator: @Sendable (AdaptationJSONValue) -> AdaptationSemanticRuleOutcome

    public init(ruleID: String, implementationVersion: String, supportedSchemaVersions: Set<String>,
                supportedProfileRevisions: Set<Int>, supportedContainers: Set<String>,
                maximumNodes: Int = 100_000, maximumDepth: Int = 64,
                evaluator: @escaping @Sendable (AdaptationJSONValue) -> AdaptationSemanticRuleOutcome) {
        self.ruleID = ruleID
        self.implementationVersion = implementationVersion
        self.supportedSchemaVersions = supportedSchemaVersions
        self.supportedProfileRevisions = supportedProfileRevisions
        self.supportedContainers = Set(supportedContainers.map { $0.uppercased() })
        self.maximumNodes = maximumNodes
        self.maximumDepth = maximumDepth
        self.evaluator = evaluator
    }

    fileprivate func evaluate(_ value: AdaptationJSONValue) -> AdaptationSemanticRuleOutcome {
        evaluator(value)
    }
}

public struct AdaptationSemanticRuleEvaluation: Codable, Hashable, Sendable {
    public let status: AdaptationValidationStatus
    public let outcomes: [String: AdaptationSemanticRuleOutcome]
    public let issues: [AdaptationValidationIssue]
}

public struct AdaptationSemanticRuleRegistry: Sendable {
    private let registrations: [String: AdaptationSemanticRuleRegistration]
    private let duplicateIDs: Set<String>

    public init(registrations: [AdaptationSemanticRuleRegistration]) {
        let grouped = Dictionary(grouping: registrations, by: \.ruleID)
        self.duplicateIDs = Set(grouped.filter { $0.value.count != 1 }.keys)
        self.registrations = Dictionary(grouped.compactMap { key, values in
            values.count == 1 ? values.first.map { (key, $0) } : nil
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Only application-owned registrations are executable. Package content supplies opaque IDs only.
    public func evaluate(ruleIDs: [String], value: AdaptationJSONValue,
                         schemaVersion: String, profileRevision: Int, container: String) -> AdaptationSemanticRuleEvaluation {
        var outcomes: [String: AdaptationSemanticRuleOutcome] = [:]
        var issues: [AdaptationValidationIssue] = []
        if Set(ruleIDs).count != ruleIDs.count {
            issues.append(.init(code: "WQADP-FMT-014", status: .fail, path: "semantic_validation_rules"))
        }
        for id in Set(ruleIDs).sorted() {
            guard !id.isEmpty, id.utf8.count <= 128 else {
                issues.append(.init(code: "WQADP-FMT-014", status: .fail, path: id))
                continue
            }
            guard !duplicateIDs.contains(id), let registration = registrations[id] else {
                outcomes[id] = .unknown
                issues.append(.init(code: "WQADP-FMT-014", status: .unknown, path: id))
                continue
            }
            guard !registration.implementationVersion.isEmpty,
                  registration.implementationVersion.utf8.count <= 128,
                  !registration.supportedSchemaVersions.isEmpty,
                  !registration.supportedProfileRevisions.isEmpty,
                  !registration.supportedContainers.isEmpty,
                  registration.maximumNodes > 0, registration.maximumDepth > 0,
                  registration.supportedSchemaVersions.contains(schemaVersion),
                  registration.supportedProfileRevisions.contains(profileRevision),
                  registration.supportedContainers.contains(container.uppercased()),
                  Self.withinBudget(value, maximumNodes: registration.maximumNodes,
                                    maximumDepth: registration.maximumDepth) else {
                outcomes[id] = .unknown
                issues.append(.init(code: "WQADP-FMT-014", status: .unknown, path: id))
                continue
            }
            let outcome = registration.evaluate(value)
            outcomes[id] = outcome
            switch outcome {
            case .pass: break
            case .fail: issues.append(.init(code: "WQADP-FMT-014", status: .fail, path: id))
            case .unknown: issues.append(.init(code: "WQADP-FMT-014", status: .unknown, path: id))
            }
        }
        issues.sort { ($0.code, $0.path) < ($1.code, $1.path) }
        let status: AdaptationValidationStatus = issues.contains { $0.status == .fail } ? .fail :
            (issues.contains { $0.status == .unknown } ? .unknown : .pass)
        return .init(status: status, outcomes: outcomes, issues: issues)
    }
    private static func withinBudget(_ value: AdaptationJSONValue, maximumNodes: Int,
                                     maximumDepth: Int) -> Bool {
        var nodes = 0
        func visit(_ current: AdaptationJSONValue, depth: Int) -> Bool {
            nodes += 1
            guard nodes <= maximumNodes, depth <= maximumDepth else { return false }
            switch current {
            case .array(let values): return values.allSatisfy { visit($0, depth: depth + 1) }
            case .object(let values): return values.values.allSatisfy { visit($0, depth: depth + 1) }
            case .string(let value): return value.utf8.count <= 1_048_576
            case .number(let value): return value.isFinite
            case .bool, .null: return true
            }
        }
        return visit(value, depth: 0)
    }
}
