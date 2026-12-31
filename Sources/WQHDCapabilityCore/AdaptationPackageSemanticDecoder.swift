import Foundation

public struct AdaptationPackageSemanticValidation: Sendable {
    public let featureGraphs: [AdaptationFeatureGraphResult]
    public let formatProfiles: [AdaptationValidationResult]
    public let formatSamples: [String: AdaptationFormatSampleResult]
    public let rawFormatSamples: [String: Data]
    public let recommendations: AdaptationRecommendationPresentation
    public let issues: [AdaptationValidationIssue]
}
public struct AdaptationPackageSemanticDecoder: Sendable {
    public init() {}
    public func validate(_ envelope: AdaptationPackageEnvelope,
                         context: AdaptationPackageValidationContext? = nil) -> AdaptationPackageSemanticValidation {
        guard let root = envelope.root.objectValue, let features = root["features"]?.arrayValue else {
            return AdaptationPackageSemanticValidation(featureGraphs: [], formatProfiles: [], formatSamples: [:], rawFormatSamples: [:], recommendations: .init(items: [], isAdvisoryOnly: true),
                issues: [.init(code: "WQADP-SCH-004", status: .fail, path: "$.features")])
        }
        let rawTree = envelope.rawSyntaxTree.flatMap { $0.source.matches(envelope.rawBytes) ? $0 : nil }
        var graphDefinitions: [AdaptationFeatureGraphDefinition] = []
        var formats: [AdaptationValidationResult] = []
        var parsedSamples: [String: AdaptationFormatSampleResult] = [:]
        var issues: [AdaptationValidationIssue] = []
        var seenFormatIDs = Set<String>()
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
                guard let constraints = Self.optionalStringArray(object["constraints"]),
                      let evidenceRefs = Self.optionalStringArray(object["evidence_refs"]) else {
                    issues.append(.init(code: "WQADP-SCH-004", status: .fail, path: keyPath))
                    continue
                }
                keys.append(AdaptationFeatureKeyDefinition(keyID: keyID,
                    keyPath: object["key_path"]?.stringValue, role: role, valueType: valueType,
                    allowedValues: object["allowed_values"]?.arrayValue ?? [],
                    constraints: constraints,
                    defaultState: object["default_state"], presenceSemantics: presence,
                    formatProfileRef: object["format_profile_ref"]?.stringValue,
                    evidenceRefs: evidenceRefs,
                    pathLocation: Self.pathLocation(object["path_location"]),
                    writePolicy: write, restoreSemantics: object["restore_semantics"]?.stringValue))
            }
            guard let requires = Self.references(feature["dependencies"]),
                  let recommends = Self.references(feature["recommends"]),
                  let conflicts = Self.references(feature["conflicts"]),
                  let supersedes = Self.references(feature["supersedes"]) else {
                issues.append(.init(code: "WQADP-SCH-004", status: .fail, path: path+".dependencies/conflicts"))
                continue
            }
            let conditionalOn: AdaptationConditionExpression?
            if let rawCondition = feature["conditional_on"] {
                guard let decodedCondition = AdaptationConditionExpression.decode(rawCondition) else {
                    issues.append(.init(code: "WQADP-CND-001", status: .fail, path: path+".conditional_on"))
                    continue
                }
                conditionalOn = decodedCondition
            } else {
                conditionalOn = nil
            }
            graphDefinitions.append(AdaptationFeatureGraphDefinition(featureID: id, keys: keys,
                requires: requires, conflictsWith: conflicts,
                supersedes: supersedes,
                evidenceRefs: Self.optionalStringArray(feature["evidence_refs"]) ?? [],
                recommends: recommends, conditionalOn: conditionalOn,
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
            guard seenFormatIDs.insert(formatID).inserted else {
                issues.append(.init(code: "WQADP-SCH-008", status: .fail,
                    path: path + ".data_format.format_id"))
                continue
            }
            let constraints = format["structural_constraints"]?.objectValue ?? [:]
            guard let semanticRules = Self.optionalStringArray(format["semantic_validation_rules"]),
                  let formatEvidenceRefs = Self.optionalStringArray(format["evidence_refs"]) else {
                issues.append(.init(code: "WQADP-SCH-004", status: .fail, path: path+".data_format"))
                continue
            }
            let revision: Int
            if format["revision"] == nil { revision = 1 }
            else { revision = Self.integer(format["revision"], rawLexeme: rawTree?.numberLexeme(at: "/features/\(index)/data_format/revision")) ?? 0 }
            let maximumLength = Self.integer(constraints["maximum_length"], rawLexeme: rawTree?.numberLexeme(at: "/features/\(index)/data_format/structural_constraints/maximum_length"))
            let maximumDepth = Self.integer(constraints["maximum_depth"], rawLexeme: rawTree?.numberLexeme(at: "/features/\(index)/data_format/structural_constraints/maximum_depth"))
            let maximumEntries = Self.integer(constraints["maximum_entries"], rawLexeme: rawTree?.numberLexeme(at: "/features/\(index)/data_format/structural_constraints/maximum_entries"))
            let profile = AdaptationDataFormatProfile(formatID: formatID,
                revision: revision,
                containerFormat: container, encoding: encoding, schemaVersion: schema,
                compressionState: format["compression"]?.stringValue ?? "UNKNOWN",
                encryptionState: format["encryption"]?.stringValue ?? "UNKNOWN",
                parserProfileID: parser, parserProfileVersion: format["parser_profile_version"]?.stringValue ?? "UNKNOWN",
                maximumLength: maximumLength, maximumDepth: maximumDepth, maximumEntries: maximumEntries,
                duplicateKeyPolicy: format["duplicate_key_policy"]?.stringValue ?? "UNKNOWN",
                unknownFieldPolicy: format["unknown_field_policy"]?.stringValue ?? "UNKNOWN",
                truncationPolicy: format["truncation_policy"]?.stringValue ?? "UNKNOWN",
                roundTripGuarantee: roundTrip,
                semanticValidationRules: semanticRules,
                evidenceRefs: formatEvidenceRefs)
            var profileResult = AdaptationDataFormatProfileValidator().validate(profile)
            if format["revision"] != nil && revision == 0 {
                profileResult = AdaptationValidationResult(status: .fail,
                    issues: profileResult.issues + [.init(code: "WQADP-FMT-006", status: .fail, path: formatID + ".revision")])
            }
            if let registry = context?.formatParserRegistry {
                let compatibility = registry.validateCompatibility(profile)
                if compatibility.status != .pass {
                    profileResult = AdaptationValidationResult(status: compatibility.status,
                        issues: profileResult.issues + compatibility.issues)
                }
            } else {
                profileResult = AdaptationValidationResult(status: .unknown,
                    issues: profileResult.issues + [.init(code: "WQADP-FMT-002", status: .unknown, path: formatID)])
            }
            if let context, let sample = context.formatSamples[formatID], let registry = context.formatParserRegistry {
                do {
                    parsedSamples[formatID] = try registry.parseDetailed(sample, profile: profile,
                        budget: AdaptationResourceBudget(maximumBytes: profile.maximumLength ?? 8_388_608,
                            maximumDepth: profile.maximumDepth ?? 64, maximumNodes: profile.maximumEntries ?? 100_000,
                            maximumStringBytes: 1_048_576, maximumArrayItems: profile.maximumEntries ?? 100_000),
                        compressionInspector: context.compressionInspector).sample
                } catch let error as AdaptationFormatSampleError {
                    let failure: AdaptationValidationStatus
                    let code: String
                    switch error {
                    case .compressionMismatch:
                        failure = .fail; code = "WQADP-FMT-021"
                    case .malformedSample:
                        failure = .fail; code = "WQADP-FMT-012"
                    case .tooLarge, .resourceLimit, .invalidBudget:
                        failure = .fail; code = "WQADP-FMT-006"
                    default:
                        failure = .unknown; code = "WQADP-FMT-012"
                    }
                    profileResult = AdaptationValidationResult(status: failure,
                        issues: profileResult.issues + [.init(code: code, status: failure, path: formatID)])
                } catch {
                    profileResult = AdaptationValidationResult(status: .unknown,
                        issues: profileResult.issues + [.init(code: "WQADP-FMT-012", status: .unknown, path: formatID)])
                }
            } else {
                profileResult = AdaptationValidationResult(status: .unknown,
                    issues: profileResult.issues + [.init(code: "WQADP-FMT-013", status: .unknown, path: formatID)])
            }
            if profile.unknownFieldPolicy != "PRESERVE_READ_ONLY" {
                profileResult = AdaptationValidationResult(status: .unknown,
                    issues: profileResult.issues + [.init(code: "WQADP-FMT-016", status: .unknown, path: formatID)])
            }
            if profile.roundTripGuarantee == "VERIFIED" {
                profileResult = AdaptationValidationResult(status: .unknown,
                    issues: profileResult.issues + [.init(code: "WQADP-FMT-015", status: .unknown, path: formatID)])
            }
            if !semanticRules.isEmpty {
                if let registry = context?.semanticRuleRegistry, let parsed = parsedSamples[formatID] {
                    let evaluation = registry.evaluate(ruleIDs: semanticRules, value: parsed.value,
                        schemaVersion: profile.schemaVersion, profileRevision: profile.revision,
                        container: profile.containerFormat)
                    if evaluation.status != .pass {
                        profileResult = AdaptationValidationResult(status: evaluation.status,
                            issues: profileResult.issues + evaluation.issues)
                    }
                } else {
                    profileResult = AdaptationValidationResult(status: .unknown,
                        issues: profileResult.issues + [.init(code: "WQADP-FMT-014", status: .unknown, path: formatID)])
                }
            }
            if format["revision"] == nil {
                profileResult = AdaptationValidationResult(status: .unknown,
                    issues: profileResult.issues + [.init(code: "WQADP-FMT-006", status: .unknown, path: formatID+".revision")])
            }
            let invalidNumericField =
                (format["revision"] != nil && revision == 0) ||
                (constraints["maximum_length"] != nil && maximumLength == nil) ||
                (constraints["maximum_depth"] != nil && maximumDepth == nil) ||
                (constraints["maximum_entries"] != nil && maximumEntries == nil)
            if invalidNumericField {
                profileResult = AdaptationValidationResult(status: .fail,
                    issues: profileResult.issues + [.init(code: "WQADP-FMT-006", status: .fail, path: formatID + ".numeric_constraints")])
            }
            formats.append(profileResult)
        }
        let graphResult = AdaptationFeatureGraphValidator().validate(graphDefinitions,
            observations: context?.observedKeyStates ?? [:], activeFeatureIDs: context?.activeFeatureIDs)
        issues.sort { ($0.code,$0.path) < ($1.code,$1.path) }
        let recommendationPresentation = AdaptationRecommendationPresentationMapper.map(
            graphDefinitions, hasObservationContext: !(context?.observedKeyStates.isEmpty ?? true))
        return AdaptationPackageSemanticValidation(featureGraphs: graphDefinitions.isEmpty ? [] : [graphResult],
            formatProfiles: formats, formatSamples: parsedSamples,
            rawFormatSamples: context?.formatSamples ?? [:],
            recommendations: recommendationPresentation, issues: issues)
    }
    private static func pathLocation(_ value: AdaptationJSONValue?) -> AdaptationPathLocation? {
        guard let object = value?.objectValue,
              let rawType = object["location_type"]?.stringValue,
              let type = AdaptationPathLocationType(rawValue: rawType) else { return nil }
        return AdaptationPathLocation(locationType: type,
            relativeLocator: object["relative_locator"]?.stringValue)
    }
    private static func stringArray(_ value: AdaptationJSONValue?) -> [String]? {
        guard let values = value?.arrayValue else { return nil }
        let strings = values.compactMap(\.stringValue)
        return strings.count == values.count ? strings : nil
    }
    private static func optionalStringArray(_ value: AdaptationJSONValue?) -> [String]? {
        guard let value else { return [] }
        return stringArray(value)
    }
    private static func integer(_ value: AdaptationJSONValue?, rawLexeme: String?) -> Int? {
        guard let rawLexeme else { return nil }
        guard case .integer(let exact) = AdaptationJSONExactIntegerParser.int64(rawLexeme),
              exact >= Int64(Int.min), exact <= Int64(Int.max) else { return nil }
        return Int(exact)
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
