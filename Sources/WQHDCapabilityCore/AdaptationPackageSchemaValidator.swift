import Foundation

public struct AdaptationPackageSchemaValidator: Sendable {
    public init() {}
    public func validate(_ envelope: AdaptationPackageEnvelope) -> [AdaptationValidationIssue] {
        var issues: [AdaptationValidationIssue] = []
        func issue(_ code: String, _ path: String, _ status: AdaptationValidationStatus = .fail) {
            issues.append(AdaptationValidationIssue(code: code, status: status, path: path))
        }
        guard let root = envelope.root.objectValue else { issue("WQADP-SCH-004", "$"); return issues }
        let rawTree = envelope.rawSyntaxTree.flatMap { $0.source.matches(envelope.rawBytes) ? $0 : nil }
        check(root, allowed: ["schema_version","manifest","target","features","evidence"],
              required: ["schema_version","manifest","target","features","evidence"], path: "$", issue: issue)
        guard let version = root["schema_version"]?.stringValue else {
            issue("WQADP-SCH-004", "$.schema_version"); return sorted(issues)
        }
        guard version == "1.0" else { issue("WQADP-SCH-002", "$.schema_version"); return sorted(issues) }
        guard let manifest = root["manifest"]?.objectValue else { issue("WQADP-SCH-004", "$.manifest"); return sorted(issues) }
        check(manifest, allowed: ["manifest_id","package_revision","publisher_id","issued_at","expires_at","content_hash","signature"],
              required: ["manifest_id","package_revision","publisher_id","issued_at","expires_at","content_hash","signature"],
              path: "$.manifest", issue: issue)
        for key in ["manifest_id","publisher_id","issued_at","expires_at","content_hash","signature"] {
            requireString(manifest[key], "$.manifest."+key, issue)
        }
        if !isPositiveInteger(manifest["package_revision"], rawLexeme: rawTree?.numberLexeme(at: "/manifest/package_revision")) { issue("WQADP-SCH-004", "$.manifest.package_revision") }
        if let issued = parseISO8601(manifest["issued_at"]?.stringValue),
           let expires = parseISO8601(manifest["expires_at"]?.stringValue) {
            if issued >= expires { issue("WQADP-TRU-009", "$.manifest.expires_at") }
        } else {
            issue("WQADP-SCH-004", "$.manifest.issued_at/expires_at")
        }
        guard let target = root["target"]?.objectValue else { issue("WQADP-SCH-004", "$.target"); return sorted(issues) }
        check(target, allowed: ["target_id","platform","bundle_id","display_name","distribution_channel","app_version_range","app_build_range","os_version_range","os_build_allowlist","install_mode"],
              required: ["target_id","platform","bundle_id","distribution_channel","app_version_range","app_build_range","os_version_range","os_build_allowlist","install_mode"],
              path: "$.target", issue: issue)
        for key in ["target_id","platform","bundle_id","distribution_channel","app_version_range","install_mode"] {
            requireString(target[key], "$.target."+key, issue)
        }
        if let channel = target["distribution_channel"]?.stringValue,
           !["APP_STORE","TEST_FLIGHT","ENTERPRISE","SIDELOADED","UNKNOWN"].contains(channel) {
            issue("WQADP-SCH-009", "$.target.distribution_channel")
        }
        if let mode = target["install_mode"]?.stringValue,
           !["INDEPENDENT_APP","LIVE_CONTAINER_GUEST","UNKNOWN"].contains(mode) {
            issue("WQADP-SCH-009", "$.target.install_mode")
        }
        requireString(target["os_version_range"], "$.target.os_version_range", issue)
        requireStringArray(target["app_build_range"], "$.target.app_build_range", issue)
        requireStringArray(target["os_build_allowlist"], "$.target.os_build_allowlist", issue)
        guard let features = root["features"]?.arrayValue else { issue("WQADP-SCH-004", "$.features"); return sorted(issues) }
        let declaredTargetID = target["target_id"]?.stringValue
        var featureIDs = Set<String>(), keyIDs = Set<String>(), keyPaths = Set<String>(), formatIDs = Set<String>()
        var referencedFormats = Set<String>()
        for (i, featureValue) in features.enumerated() {
            let path = "$.features[\(i)]"
            guard let feature = featureValue.objectValue else { issue("WQADP-SCH-004", path); continue }
            check(feature, allowed: ["feature_id","revision","title","category","risk_level","lifecycle_status","applicability","key_group","dependencies","conflicts","supersedes","recommends","conditional_on","data_format","read_timing","change_policy","restore_policy","evidence_refs"],
                  required: ["feature_id","revision","title","category","risk_level","lifecycle_status","applicability","key_group","data_format","read_timing","change_policy","restore_policy","evidence_refs"],
                  path: path, issue: issue)
            for key in ["feature_id","title","category","risk_level","lifecycle_status"] { requireString(feature[key], path+"."+key, issue) }
            if let id = feature["feature_id"]?.stringValue, !featureIDs.insert(id).inserted { issue("WQADP-SCH-008", path+".feature_id") }
            if !isPositiveInteger(feature["revision"], rawLexeme: rawTree?.numberLexeme(at: "/features/\(i)/revision")) { issue("WQADP-SCH-004", path+".revision") }
            for objectField in ["applicability","key_group","data_format","read_timing","change_policy","restore_policy"] {
                if feature[objectField]?.objectValue == nil { issue("WQADP-SCH-004", path+"."+objectField) }
            }
            if let applicability = feature["applicability"]?.objectValue {
                check(applicability, allowed: ["target_ref","scope_ref","notes"],
                    required: ["target_ref"], path: path+".applicability", issue: issue)
                requireString(applicability["target_ref"], path+".applicability.target_ref", issue)
                if let targetRef = applicability["target_ref"]?.stringValue,
                   let declaredTargetID, targetRef != declaredTargetID {
                    issue("WQADP-ID-010", path+".applicability.target_ref")
                }
            }
            if let timing = feature["read_timing"]?.objectValue {
                check(timing, allowed: ["type","details"], required: ["type"], path: path+".read_timing", issue: issue)
                requireString(timing["type"], path+".read_timing.type", issue)
            }
            if let policy = feature["change_policy"]?.objectValue {
                check(policy, allowed: ["mode","user_authorization_required"], required: ["mode","user_authorization_required"],
                    path: path+".change_policy", issue: issue)
                requireString(policy["mode"], path+".change_policy.mode", issue)
                if policy["mode"]?.stringValue != "READ_ONLY" ||
                    policy["user_authorization_required"]?.boolValue != true {
                    issue("WQADP-SCH-010", path+".change_policy")
                }
            }
            if let policy = feature["restore_policy"]?.objectValue {
                check(policy, allowed: ["backup_required","restore_original_absence","group_atomicity","verification"],
                    required: ["backup_required","restore_original_absence","group_atomicity","verification"],
                    path: path+".restore_policy", issue: issue)
                for key in ["backup_required","restore_original_absence"] where policy[key]?.boolValue == nil {
                    issue("WQADP-SCH-004", path+".restore_policy."+key)
                }
                for key in ["group_atomicity","verification"] { requireString(policy[key], path+".restore_policy."+key, issue) }
            }
            for listField in ["dependencies","conflicts","supersedes","recommends"] {
                if let value = feature[listField], value.arrayValue == nil { issue("WQADP-SCH-004", path+"."+listField) }
            }
            if feature["evidence_refs"] != nil {
                requireStringArray(feature["evidence_refs"], path+".evidence_refs", issue)
            }
            if let group = feature["key_group"]?.objectValue {
                check(group, allowed: ["completeness","partial_write_allowed","keys"], required: ["completeness","partial_write_allowed","keys"],
                      path: path+".key_group", issue: issue)
                requireString(group["completeness"], path+".key_group.completeness", issue)
                if let completeness = group["completeness"]?.stringValue,
                   !["ALL_REQUIRED", "ANY_REQUIRED"].contains(completeness) {
                    issue("WQADP-SCH-009", path+".key_group.completeness")
                }
                if group["partial_write_allowed"]?.boolValue == nil { issue("WQADP-SCH-004", path+".key_group.partial_write_allowed") }
                guard let keys = group["keys"]?.arrayValue else { issue("WQADP-SCH-004", path+".key_group.keys"); continue }
                var localKeyIDs = Set<String>()
                for (j, keyValue) in keys.enumerated() {
                    let kp = path+".key_group.keys[\(j)]"
                    guard let key = keyValue.objectValue else { issue("WQADP-SCH-004", kp); continue }
                    check(key, allowed: ["key_id","key_path","role","value_type","allowed_values","constraints","default_state","presence_semantics","format_profile_ref","path_location","write_policy","restore_semantics","evidence_refs"],
                          required: ["key_id","role","value_type","presence_semantics","write_policy","evidence_refs"],
                          path: kp, issue: issue)
                    for name in ["key_id","role","value_type","presence_semantics","write_policy"] { requireString(key[name], kp+"."+name, issue) }
                    if let id = key["key_id"]?.stringValue, !localKeyIDs.insert(id).inserted { issue("WQADP-SCH-008", kp+".key_id") }
                    if let role = key["role"]?.stringValue,
                       !["REQUIRED","OPTIONAL","DEPENDENCY","CONFLICT","DERIVED","OBSERVATION_ONLY"].contains(role) {
                        issue("WQADP-SCH-009", kp+".role")
                    }
                    if let id = key["key_id"]?.stringValue, !keyIDs.insert(id).inserted {
                        issue("WQADP-GRP-009", kp+".key_id")
                    }
                    if let keyPath = key["key_path"] {
                        requireString(keyPath, kp+".key_path", issue)
                        if let value = keyPath.stringValue, !value.isEmpty, !keyPaths.insert(value).inserted {
                            issue("WQADP-GRP-009", kp+".key_path")
                        }
                    }
                    if let profileRef = key["format_profile_ref"]?.stringValue { referencedFormats.insert(profileRef) }
                    if let locationValue = key["path_location"] {
                        let locationPath = kp+".path_location"
                        guard let location = locationValue.objectValue else {
                            issue("WQADP-SCH-004", locationPath); continue
                        }
                        check(location, allowed: ["location_type","relative_locator"],
                            required: ["location_type"], path: locationPath, issue: issue)
                        guard let rawType = location["location_type"]?.stringValue,
                              let type = AdaptationPathLocationType(rawValue: rawType) else {
                            issue("WQADP-SCH-009", locationPath+".location_type"); continue
                        }
                        let locator = location["relative_locator"]?.stringValue
                        if location["relative_locator"] != nil && locator == nil {
                            issue("WQADP-SCH-004", locationPath+".relative_locator")
                        } else if !AdaptationPathLocation(locationType: type, relativeLocator: locator).isStructurallyValid {
                            issue("WQADP-SCH-004", locationPath)
                        }
                    }
                    if let values = key["allowed_values"], values.arrayValue == nil { issue("WQADP-SCH-004", kp+".allowed_values") }
                    if key["constraints"] != nil { requireStringArray(key["constraints"], kp+".constraints", issue) }
                    if key["evidence_refs"] != nil { requireStringArray(key["evidence_refs"], kp+".evidence_refs", issue) }
                    if ["DERIVED","OBSERVATION_ONLY"].contains(key["role"]?.stringValue ?? ""),
                       key["write_policy"]?.stringValue != "FORBIDDEN" {
                        issue("WQADP-GRP-007", kp+".write_policy")
                    }
                }
            }
            if let format = feature["data_format"]?.objectValue {
                check(format, allowed: ["format_id","revision","container_format","encoding","schema_version","compression","encryption","parser_profile_id","parser_profile_version","structural_constraints","unknown_field_policy","duplicate_key_policy","truncation_policy","round_trip_guarantee","semantic_validation_rules","evidence_refs"],
                      required: ["format_id","revision","container_format","encoding","schema_version","compression","encryption","parser_profile_id","parser_profile_version","structural_constraints","unknown_field_policy","duplicate_key_policy","truncation_policy","round_trip_guarantee","semantic_validation_rules","evidence_refs"],
                      path: path+".data_format", issue: issue)
                for name in ["format_id","container_format","encoding","schema_version","compression","encryption","parser_profile_id","parser_profile_version","unknown_field_policy","duplicate_key_policy","truncation_policy","round_trip_guarantee"] {
                    requireString(format[name], path+".data_format."+name, issue)
                }
                if let formatID = format["format_id"]?.stringValue, !formatIDs.insert(formatID).inserted {
                    issue("WQADP-SCH-008", path+".data_format.format_id")
                }
                if format["revision"] != nil && !isPositiveInteger(format["revision"], rawLexeme: rawTree?.numberLexeme(at: "/features/\(i)/data_format/revision")) {
                    issue("WQADP-SCH-004", path+".data_format.revision")
                }
                if let constraintsValue = format["structural_constraints"] {
                    if let constraints = constraintsValue.objectValue {
                        check(constraints, allowed: ["maximum_length","maximum_depth","maximum_entries"],
                            required: ["maximum_length","maximum_depth","maximum_entries"],
                            path: path+".data_format.structural_constraints", issue: issue)
                        for name in ["maximum_length","maximum_depth","maximum_entries"] where constraints[name] != nil {
                            if !isPositiveInteger(constraints[name], rawLexeme: rawTree?.numberLexeme(at: "/features/\(i)/data_format/structural_constraints/" + name)) {
                                issue("WQADP-SCH-004", path+".data_format.structural_constraints."+name)
                            }
                        }
                    } else {
                        issue("WQADP-SCH-004", path+".data_format.structural_constraints")
                    }
                }
                let policyValues: [String: Set<String>] = [
                    "unknown_field_policy": ["PRESERVE_READ_ONLY","REJECT","UNKNOWN"],
                    "duplicate_key_policy": ["REJECT","UNKNOWN"],
                    "truncation_policy": ["REJECT","UNKNOWN"],
                    "compression": ["NONE","COMPRESSED","UNKNOWN"],
                    "encryption": ["NONE","ENCRYPTED","UNKNOWN"],
                    "round_trip_guarantee": ["VERIFIED","NOT_TESTED","FAILED","UNKNOWN"]
                ]
                for (name, allowedValues) in policyValues {
                    if let raw = format[name]?.stringValue, !allowedValues.contains(raw) {
                        issue("WQADP-SCH-009", path+".data_format."+name)
                    }
                }
                if format["semantic_validation_rules"] != nil {
                    requireStringArray(format["semantic_validation_rules"], path+".data_format.semantic_validation_rules", issue)
                }
                if format["evidence_refs"] != nil {
                    requireStringArray(format["evidence_refs"], path+".data_format.evidence_refs", issue)
                    let refs = stringValues(format["evidence_refs"])
                    if Set(refs).count != refs.count {
                        issue("WQADP-EVD-009", path+".data_format.evidence_refs")
                    }
                }
                if format["semantic_validation_rules"] != nil {
                    let rules = stringValues(format["semantic_validation_rules"])
                    if Set(rules).count != rules.count {
                        issue("WQADP-SCH-008", path+".data_format.semantic_validation_rules")
                    }
                }
            }
        }
        for (i, featureValue) in features.enumerated() {
            guard let feature = featureValue.objectValue, let raw = feature["conditional_on"] else { continue }
            guard let expression = AdaptationConditionExpression.decode(raw) else {
                issue("WQADP-CND-001", "$.features[\(i)].conditional_on")
                continue
            }
            for keyID in expression.referencedKeyIDs.subtracting(keyIDs).sorted() {
                issue("WQADP-CND-004", "$.features[\(i)].conditional_on.\(keyID)")
            }
        }
        if !referencedFormats.isSubset(of: formatIDs) {
            for missing in referencedFormats.subtracting(formatIDs).sorted() { issue("WQADP-SCH-010", "$.features.format_profile_ref."+missing) }
        }
        guard let evidence = root["evidence"]?.arrayValue else { issue("WQADP-SCH-004", "$.evidence"); return sorted(issues) }
        var evidenceIDs = Set<String>()
        for (i, item) in evidence.enumerated() {
            let path = "$.evidence[\(i)]"
            guard let object = item.objectValue else { issue("WQADP-SCH-004", path); continue }
            check(object, allowed: ["evidence_id","evidence_type","grade","source_uri","source_commit","file_path","blob_sha","target_id","result","limitations","observed_at","expires_at","scope"],
                  required: ["evidence_id","evidence_type","grade","result"], path: path, issue: issue)
            for name in ["evidence_id","evidence_type","grade","result"] { requireString(object[name], path+"."+name, issue) }
            if let id = object["evidence_id"]?.stringValue, !evidenceIDs.insert(id).inserted { issue("WQADP-SCH-008", path+".evidence_id") }
        }
        for (i, featureValue) in features.enumerated() {
            guard let feature = featureValue.objectValue else { continue }
            for ref in stringValues(feature["evidence_refs"]) where !evidenceIDs.contains(ref) {
                issue("WQADP-EVD-009", "$.features[\(i)].evidence_refs."+ref)
            }
            if let group = feature["key_group"]?.objectValue,
               let keys = group["keys"]?.arrayValue {
                for (j, keyValue) in keys.enumerated() {
                    guard let key = keyValue.objectValue else { continue }
                    for ref in stringValues(key["evidence_refs"]) where !evidenceIDs.contains(ref) {
                        issue("WQADP-EVD-009", "$.features[\(i)].key_group.keys[\(j)].evidence_refs."+ref)
                    }
                }
            }
            if let format = feature["data_format"]?.objectValue {
                for ref in stringValues(format["evidence_refs"]) where !evidenceIDs.contains(ref) {
                    issue("WQADP-EVD-009", "$.features[\(i)].data_format.evidence_refs."+ref)
                }
            }
        }
        return sorted(issues)
    }
    private func check(_ object: [String: AdaptationJSONValue], allowed: Set<String>, required: Set<String>,
                       path: String, issue: (String, String, AdaptationValidationStatus) -> Void) {
        for key in required where object[key] == nil || isNull(object[key]) { issue("WQADP-SCH-003", path+"."+key, .fail) }
        for key in object.keys where !allowed.contains(key) { issue("WQADP-SCH-005", path+"."+key, .fail) }
    }
    private func requireString(_ value: AdaptationJSONValue?, _ path: String,
                               _ issue: (String, String, AdaptationValidationStatus) -> Void) {
        guard case .string(let s) = value, !s.isEmpty,
              s == s.trimmingCharacters(in: .whitespacesAndNewlines) else {
            issue("WQADP-SCH-004", path, .fail); return
        }
        if s.utf8.count > 4096 { issue("WQADP-SCH-007", path, .fail) }
    }
    private func requireStringArray(_ value: AdaptationJSONValue?, _ path: String,
                                    _ issue: (String, String, AdaptationValidationStatus) -> Void) {
        guard let array = value?.arrayValue else { issue("WQADP-SCH-004", path, .fail); return }
        if array.contains(where: {
            guard let string = $0.stringValue else { return true }
            return string.isEmpty || string != string.trimmingCharacters(in: .whitespacesAndNewlines) ||
                string.utf8.count > 4096
        }) { issue("WQADP-SCH-004", path, .fail) }
    }
    private func parseISO8601(_ value: String?) -> Date? {
        guard let value else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
    private func isPositiveInteger(_ value: AdaptationJSONValue?, rawLexeme: String?) -> Bool {
        guard case .number = value, let rawLexeme,
              case .integer(let exact) = AdaptationJSONExactIntegerParser.int64(rawLexeme) else { return false }
        return exact > 0
    }
    private func stringValues(_ value: AdaptationJSONValue?) -> [String] {
        value?.arrayValue?.compactMap(\.stringValue) ?? []
    }
    private func isNull(_ value: AdaptationJSONValue?) -> Bool { if case .null = value { return true }; return false }
    private func sorted(_ issues: [AdaptationValidationIssue]) -> [AdaptationValidationIssue] {
        issues.sorted { ($0.code,$0.path) < ($1.code,$1.path) }
    }
}
