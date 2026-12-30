import Foundation

/// A read-only observation of one key in a synthetic or imported adaptation snapshot.
/// Missing dictionary entries are UNKNOWN, not ABSENT: absence must be explicitly observed.
public enum AdaptationObservedKeyState: Codable, Hashable, Sendable {
    case present(AdaptationJSONValue)
    case absent
    case unknown
}

public struct AdaptationFeatureKeySnapshot: Codable, Hashable, Sendable {
    public let states: [String: AdaptationObservedKeyState]

    public init(states: [String: AdaptationObservedKeyState]) {
        self.states = states
    }

    public func state(for keyID: String) -> AdaptationObservedKeyState {
        states[keyID] ?? .unknown
    }
}

public enum AdaptationFeatureKeyGroupStatus: String, Codable, Hashable, Sendable {
    case pass = "PASS"
    case blocked = "BLOCKED"
    case unknown = "UNKNOWN"
    case conflict = "CONFLICT"
    case fail = "FAIL"
}

public struct AdaptationFeatureKeyGroupResult: Codable, Hashable, Sendable {
    public let featureID: String
    public let status: AdaptationFeatureKeyGroupStatus
    public let missingRequiredKeyIDs: [String]
    public let missingDependencyKeyIDs: [String]
    public let invalidKeyIDs: [String]
    public let unknownKeyIDs: [String]
    public let conflictingKeyIDs: [String]
    public let missingRequiredFeatureIDs: [String]
    public let conflictingFeatureIDs: [String]

    public init(featureID: String, status: AdaptationFeatureKeyGroupStatus,
                missingRequiredKeyIDs: [String], missingDependencyKeyIDs: [String],
                invalidKeyIDs: [String], unknownKeyIDs: [String], conflictingKeyIDs: [String],
                missingRequiredFeatureIDs: [String], conflictingFeatureIDs: [String]) {
        self.featureID = featureID
        self.status = status
        self.missingRequiredKeyIDs = missingRequiredKeyIDs
        self.missingDependencyKeyIDs = missingDependencyKeyIDs
        self.invalidKeyIDs = invalidKeyIDs
        self.unknownKeyIDs = unknownKeyIDs
        self.conflictingKeyIDs = conflictingKeyIDs
        self.missingRequiredFeatureIDs = missingRequiredFeatureIDs
        self.conflictingFeatureIDs = conflictingFeatureIDs
    }
}

/// Evaluates only explicit, read-only key observations. It never writes values or executes
/// the free-form strings in AdaptationFeatureKeyDefinition.constraints.
public struct AdaptationFeatureKeyGroupEvaluator: Sendable {
    public init() {}

    public func evaluate(_ feature: AdaptationFeatureGraphDefinition,
                         snapshot: AdaptationFeatureKeySnapshot,
                         activeFeatureIDs: Set<String>? = nil) -> AdaptationFeatureKeyGroupResult {
        var missingRequired = [String]()
        var missingDependency = [String]()
        var invalid = [String]()
        var unknown = [String]()
        var conflictingKeys = [String]()
        var missingFeatures = [String]()
        var conflictingFeatures = [String]()
        var hasStructuralFailure = feature.partialWriteAllowed

        for key in feature.keys {
            switch key.role {
            case .required:
                evaluateRequiredKey(key, state: snapshot.state(for: key.keyID),
                                    missing: &missingRequired, invalid: &invalid, unknown: &unknown)
            case .optional:
                evaluateOptionalKey(key, state: snapshot.state(for: key.keyID),
                                    invalid: &invalid, unknown: &unknown)
            case .dependency:
                evaluateDependencyKey(key, state: snapshot.state(for: key.keyID),
                                      missing: &missingDependency, invalid: &invalid, unknown: &unknown)
            case .conflict:
                evaluateConflictKey(key, state: snapshot.state(for: key.keyID),
                                    conflicting: &conflictingKeys, invalid: &invalid, unknown: &unknown)
            case .derived, .observationOnly:
                if key.writePolicy != .forbidden { hasStructuralFailure = true }
            }
        }

        if let activeFeatureIDs, activeFeatureIDs.contains(feature.featureID) {
            missingFeatures = feature.requires.filter { !activeFeatureIDs.contains($0) }
            conflictingFeatures = feature.conflictsWith.filter { activeFeatureIDs.contains($0) }
        }

        let status: AdaptationFeatureKeyGroupStatus
        if hasStructuralFailure {
            status = .fail
        } else if !conflictingKeys.isEmpty || !conflictingFeatures.isEmpty {
            status = .conflict
        } else if !missingRequired.isEmpty || !missingDependency.isEmpty || !invalid.isEmpty || !missingFeatures.isEmpty {
            status = .blocked
        } else if !unknown.isEmpty {
            status = .unknown
        } else {
            status = .pass
        }

        return AdaptationFeatureKeyGroupResult(
            featureID: feature.featureID,
            status: status,
            missingRequiredKeyIDs: missingRequired.sorted(),
            missingDependencyKeyIDs: missingDependency.sorted(),
            invalidKeyIDs: invalid.sorted(),
            unknownKeyIDs: unknown.sorted(),
            conflictingKeyIDs: conflictingKeys.sorted(),
            missingRequiredFeatureIDs: missingFeatures.sorted(),
            conflictingFeatureIDs: conflictingFeatures.sorted()
        )
    }

    private func evaluateRequiredKey(_ key: AdaptationFeatureKeyDefinition,
                                     state: AdaptationObservedKeyState,
                                     missing: inout [String], invalid: inout [String], unknown: inout [String]) {
        switch state {
        case .absent: missing.append(key.keyID)
        case .unknown: unknown.append(key.keyID)
        case .present(let value): recordValidation(value, for: key, invalid: &invalid, unknown: &unknown)
        }
    }

    private func evaluateOptionalKey(_ key: AdaptationFeatureKeyDefinition,
                                     state: AdaptationObservedKeyState,
                                     invalid: inout [String], unknown: inout [String]) {
        switch state {
        case .absent:
            switch key.presenceSemantics {
            case .absentIsDefault, .absentIsDisabled: break
            case .absentIsInvalid: invalid.append(key.keyID)
            case .unknown: unknown.append(key.keyID)
            }
        case .unknown: unknown.append(key.keyID)
        case .present(let value): recordValidation(value, for: key, invalid: &invalid, unknown: &unknown)
        }
    }

    private func evaluateDependencyKey(_ key: AdaptationFeatureKeyDefinition,
                                       state: AdaptationObservedKeyState,
                                       missing: inout [String], invalid: inout [String], unknown: inout [String]) {
        switch state {
        case .absent: missing.append(key.keyID)
        case .unknown: unknown.append(key.keyID)
        case .present(let value): recordValidation(value, for: key, invalid: &invalid, unknown: &unknown)
        }
    }

    private func evaluateConflictKey(_ key: AdaptationFeatureKeyDefinition,
                                     state: AdaptationObservedKeyState,
                                     conflicting: inout [String], invalid: inout [String], unknown: inout [String]) {
        switch state {
        case .absent: break
        case .unknown: unknown.append(key.keyID)
        case .present(let value):
            switch validate(value, for: key) {
            case .valid:
                if case .bool(let enabled) = value {
                    if enabled { conflicting.append(key.keyID) }
                } else {
                    unknown.append(key.keyID)
                }
            case .invalid: invalid.append(key.keyID)
            case .undetermined: unknown.append(key.keyID)
            }
        }
    }

    private enum ValueValidation { case valid, invalid, undetermined }

    private func recordValidation(_ value: AdaptationJSONValue, for key: AdaptationFeatureKeyDefinition,
                                  invalid: inout [String], unknown: inout [String]) {
        switch validate(value, for: key) {
        case .valid: break
        case .invalid: invalid.append(key.keyID)
        case .undetermined: unknown.append(key.keyID)
        }
    }

    private func validate(_ value: AdaptationJSONValue, for key: AdaptationFeatureKeyDefinition) -> ValueValidation {
        let type = key.valueType.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let matches: Bool
        switch type {
        case "BOOL", "BOOLEAN":
            if case .bool = value { matches = true } else { matches = false }
        case "INT", "INTEGER":
            if case .number(let number) = value { matches = number.isFinite && number.rounded(.towardZero) == number } else { matches = false }
        case "NUMBER", "DOUBLE", "FLOAT":
            if case .number(let number) = value { matches = number.isFinite } else { matches = false }
        case "STRING":
            if case .string = value { matches = true } else { matches = false }
        case "ARRAY":
            if case .array = value { matches = true } else { matches = false }
        case "OBJECT", "DICTIONARY":
            if case .object = value { matches = true } else { matches = false }
        default:
            return .undetermined
        }
        guard matches else { return .invalid }
        if !key.allowedValues.isEmpty && !key.allowedValues.contains(value) { return .invalid }
        // Constraint strings have no standardized executable grammar yet; never infer PASS.
        if !key.constraints.isEmpty { return .undetermined }
        return .valid
    }
}
