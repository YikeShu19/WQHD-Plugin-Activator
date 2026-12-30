import Foundation

public enum AdaptationConditionOperator: String, Codable, Hashable, Equatable, Sendable {
    case and, or, not, eq, ne, gt, gte, lt, lte
}

public indirect enum AdaptationConditionExpression: Codable, Hashable, Sendable, Equatable {
    case and([AdaptationConditionExpression])
    case or([AdaptationConditionExpression])
    case not(AdaptationConditionExpression)
    case compare(AdaptationConditionOperator, keyID: String, literal: AdaptationJSONValue)

    public var referencedKeyIDs: Set<String> {
        switch self {
        case .and(let items), .or(let items): return items.reduce(into: Set<String>()) { $0.formUnion($1.referencedKeyIDs) }
        case .not(let item): return item.referencedKeyIDs
        case .compare(_, let keyID, _): return [keyID]
        }
    }

    public static func decode(_ value: AdaptationJSONValue, maximumDepth: Int = 16,
                              maximumNodes: Int = 128) -> AdaptationConditionExpression? {
        var nodes = 0
        func parse(_ value: AdaptationJSONValue, depth: Int) -> AdaptationConditionExpression? {
            nodes += 1
            guard depth <= maximumDepth, nodes <= maximumNodes,
                  let object = value.objectValue, object.count == 1,
                  let pair = object.first, let body = pair.value.objectValue else { return nil }
            switch pair.key {
            case "and", "or":
                guard body.count == 1, let items = body["items"]?.arrayValue,
                      !items.isEmpty, items.count <= 32 else { return nil }
                let children = items.compactMap { parse($0, depth: depth + 1) }
                guard children.count == items.count else { return nil }
                return pair.key == "and" ? .and(children) : .or(children)
            case "not":
                guard body.count == 1, let item = body["item"],
                      let child = parse(item, depth: depth + 1) else { return nil }
                return .not(child)
            case "eq", "ne", "gt", "gte", "lt", "lte":
                guard body.count == 2, let key = body["key"]?.stringValue,
                      !key.isEmpty, key.utf8.count <= 128, let literal = body["value"],
                      literal != .null else { return nil }
                let op = AdaptationConditionOperator(rawValue: pair.key)!
                if op == .gt || op == .gte || op == .lt || op == .lte {
                    guard case .number = literal else { return nil }
                }
                return .compare(op, keyID: key, literal: literal)
            default: return nil
            }
        }
        return parse(value, depth: 0)
    }
}

public enum AdaptationConditionResult: String, Equatable, Sendable { case pass = "PASS", fail = "FAIL", unknown = "UNKNOWN" }

public struct AdaptationConditionEvaluator: Sendable {
    public init() {}
    public func evaluate(_ expression: AdaptationConditionExpression,
                         observations: [String: AdaptationObservedKeyState]) -> AdaptationConditionResult {
        switch expression {
        case .and(let items):
            var unknown = false
            for item in items {
                switch evaluate(item, observations: observations) {
                case .fail: return .fail
                case .unknown: unknown = true
                case .pass: break
                }
            }
            return unknown ? .unknown : .pass
        case .or(let items):
            var unknown = false
            for item in items {
                switch evaluate(item, observations: observations) {
                case .pass: return .pass
                case .unknown: unknown = true
                case .fail: break
                }
            }
            return unknown ? .unknown : .fail
        case .not(let item):
            switch evaluate(item, observations: observations) {
            case .pass: return .fail
            case .fail: return .pass
            case .unknown: return .unknown
            }
        case .compare(let op, let keyID, let literal):
            guard let state = observations[keyID] else { return .unknown }
            guard case .present(let actual) = state else { return .unknown }
            switch op {
            case .eq: return actual == literal ? .pass : .fail
            case .ne: return actual == literal ? .fail : .pass
            case .gt, .gte, .lt, .lte:
                guard case .number(let lhs) = actual, case .number(let rhs) = literal,
                      lhs.isFinite, rhs.isFinite else { return .unknown }
                let result: Bool
                switch op { case .gt: result = lhs > rhs; case .gte: result = lhs >= rhs
                case .lt: result = lhs < rhs; default: result = lhs <= rhs }
                return result ? .pass : .fail
            default: return .unknown
            }
        }
    }
}
