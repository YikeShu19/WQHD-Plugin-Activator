import Foundation

public struct AdaptationPackageSemanticValidation: Sendable {
    public let featureGraphs: [AdaptationFeatureGraphResult]
    public let formatProfiles: [AdaptationValidationResult]
    public let issues: [AdaptationValidationIssue]
}
public struct AdaptationPackageSemanticDecoder: Sendable {
    public init() {}
    public func validate(_ envelope: AdaptationPackageEnvelope) -> AdaptationPackageSemanticValidation {
        guard let root = envelope.root.objectValue, let features = root["features"]?.arrayValue else {
            return AdaptationPackageSemanticValidation(featureGraphs: [], formatProfiles: [],
                issues: [.init(code: "WQADP-SCH-004", status: .fail, path: "$.features")])
        }
        var graphDefinitions: [AdaptationFeatureGraphDefinition] = []
        var formats: [AdaptationValidationResult] = []
        var issues: [AdaptationValidationIssue] = []
        for (index, item) in features.enumerated() {
            let path = "$.features[\(index)]"
            guard let feature = item.objectValue else {
                issues.append(.init(code: "WQADP-SCH-004", status: .fail, path: path)); continue
            }
            guard let id = feature["feature_id"]?.stringValue,
                  let group = feature["key_group"]?.objectValue,
                  let keyValues = group["keys"]?.arrayValue else {
                issues.append(.init(code: "WQADP-SCH-003", status: .fail, path: path+".key_group")); continue
            }
            var keys: [AdaptationFeatureKeyDefinition] = []
            for (keyIndex, value) in keyValues.enumerated() {
                let keyPath = path+".key_group.keys[\(keyIndex)]"
                guard let object = value.objectValue,
                      let keyID = object["key_id"]?.stringValue,
                      let roleRaw = object["role"]?.stringValue,
                      let role = AdaptationKeyRole(rawValue: roleRaw),
                      let valueType = object["value_type"]?.stringValue,
                      let presenceRaw = object["presence_semantics"]?.stringValue,
                      let presence = AdaptationPresenceSemantics(rawValue: presenceRaw),
                      let writeRaw = object["write_policy"]?.stringValue,
                      let write = AdaptationWritePolicy(rawValue: writeRaw) else {
                    issues.append(.init(code: "WQADP-SCH-004", status: .fail, path: keyPath)); continue
                }
                keys.append(AdaptationFeatureKeyDefinition(keyID: keyID,
                    keyPath: object["key_path"]?.stringValue, role: role, valueType: valueType,
                    allowedValues: object["allowed_values"]?.arrayValue ?? [],
                    constraints: Self.stringArray(object["constraints"]) ?? [],
                    defaultState: object["default_state"], presenceSemantics: presence,
                    formatProfileRef: object["format_profile_ref"]?.stringValue,
                    evidenceRefs: Self.stringArray(object["evidence_refs"]) ?? [],
                    writePolicy: write, restoreSemantics: object["restore_semantics"]?.stringValue))
            }
            guard let requires = Self.references(feature["dependencies"]),
                  let conflicts = Self.references(feature["conflicts"]) else {
                issues.append(.init(code: "WQADP-SCH-004", status: .fail, path: path+".dependencies/conflicts"))
                continue
            }
            graphDefinitions.append(AdaptationFeatureGraphDefinition(featureID: id, keys: keys,
                requires: requires, conflictsWith: conflicts,
                supersedes: Self.references(feature["supersedes"]) ?? [],
                partialWriteAllowed: group["partial_write_allowed"]?.boolValue ?? false))
            guard let format = feature["data_format"]?.objectValue,
                  let formatID = format["format_id"]?.stringValue,
                  let container = format["container_format"]?.stringValue,
                  let encoding = format["encoding"]?.stringValue,
                  let schema = format["schema_version"]?.stringValue,
                  let parser = format["parser_profile_id"]?.stringValue,
                  let roundTrip = format["round_trip_guarantee"]?.stringValue else {
                issues.append(.init(code: "WQADP-SCH-003", status: .fail, path: path+".data_format")); continue
            }
            let constraints = format["structural_constraints"]?.objectValue ?? [:]
            let profile = AdaptationDataFormatProfile(formatID: formatID, revision: 1,
                containerFormat: container, encoding: encoding, schemaVersion: schema,
                compressionState: format["compression"]?.stringValue ?? "UNKNOWN",
                encryptionState: format["encryption"]?.stringValue ?? "UNKNOWN",
                parserProfileID: parser, parserProfileVersion: format["parser_profile_version"]?.stringValue ?? "UNKNOWN",
                maximumLength: Self.integer(constraints["maximum_length"]),
                maximumDepth: Self.integer(constraints["maximum_depth"]),
                maximumEntries: Self.integer(constraints["maximum_entries"]),
                duplicateKeyPolicy: format["duplicate_key_policy"]?.stringValue ?? "UNKNOWN",
                unknownFieldPolicy: format["unknown_field_policy"]?.stringValue ?? "UNKNOWN",
                truncationPolicy: format["truncation_policy"]?.stringValue ?? "UNKNOWN",
                roundTripGuarantee: roundTrip,
                semanticValidationRules: Self.stringArray(format["semantic_validation_rules"]) ?? [],
                evidenceRefs: Self.stringArray(format["evidence_refs"]) ?? [])
            formats.append(AdaptationDataFormatProfileValidator().validate(profile))
        }
        let graphResult = AdaptationFeatureGraphValidator().validate(graphDefinitions)
        issues.sort { ($0.code,$0.path) < ($1.code,$1.path) }
        return AdaptationPackageSemanticValidation(featureGraphs: graphDefinitions.isEmpty ? [] : [graphResult],
            formatProfiles: formats, issues: issues)
    }
    private static func stringArray(_ value: AdaptationJSONValue?) -> [String]? {
        guard let values = value?.arrayValue else { return nil }
        let strings = values.compactMap(\.stringValue)
        return strings.count == values.count ? strings : nil
    }
    private static func integer(_ value: AdaptationJSONValue?) -> Int? {
        guard case .number(let number) = value, number.isFinite,
              number.rounded(.towardZero) == number,
              number >= Double(Int.min), number <= Double(Int.max) else { return nil }
        return Int(number)
    }
    private static func references(_ value: AdaptationJSONValue?) -> [String]? {
        guard let values = value?.arrayValue else { return value == nil ? [] : nil }
        var result: [String] = []
        for item in values {
            if let string = item.stringValue { result.append(string); continue }
            guard let object = item.objectValue,
                  let ref = object["feature_id"]?.stringValue ?? object["feature_ref"]?.stringValue else { return nil }
            result.append(ref)
        }
        return result
    }
}
