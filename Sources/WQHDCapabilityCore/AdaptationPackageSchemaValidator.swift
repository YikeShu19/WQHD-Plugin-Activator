import Foundation

public struct AdaptationPackageSchemaValidator: Sendable {
    public init() {}
    public func validate(_ envelope: AdaptationPackageEnvelope) -> [AdaptationValidationIssue] {
        var issues: [AdaptationValidationIssue] = []
        func issue(_ code: String, _ path: String, _ status: AdaptationValidationStatus = .fail) {
            issues.append(AdaptationValidationIssue(code: code, status: status, path: path))
        }
        guard let root = envelope.root.objectValue else { issue("WQADP-SCH-004", "$"); return issues }
        let allowedRoot: Set<String> = ["schema_version", "manifest", "target", "features", "evidence"]
        for key in root.keys where !allowedRoot.contains(key) { issue("WQADP-SCH-005", "$."+key) }
        guard let version = root["schema_version"]?.stringValue else { issue("WQADP-SCH-001", "$.schema_version"); return sorted(issues) }
        guard version == "1.0" else { issue("WQADP-SCH-002", "$.schema_version"); return sorted(issues) }
        guard let manifest = root["manifest"]?.objectValue else { issue("WQADP-SCH-003", "$.manifest"); return sorted(issues) }
        check(manifest, allowed: ["manifest_id","package_revision","publisher_id","issued_at","expires_at","content_hash","signature"],
              required: ["manifest_id","package_revision","publisher_id","issued_at","expires_at","content_hash","signature"],
              path: "$.manifest", issue: issue)
        guard let target = root["target"]?.objectValue else { issue("WQADP-SCH-003", "$.target"); return sorted(issues) }
        check(target, allowed: ["target_id","platform","bundle_id","display_name","distribution_channel","app_version_range","app_build_range","os_version_range","os_build_allowlist","install_mode"],
              required: ["target_id","platform","bundle_id","distribution_channel","app_version_range","app_build_range","os_version_range","os_build_allowlist","install_mode"],
              path: "$.target", issue: issue)
        guard let features = root["features"]?.arrayValue else { issue("WQADP-SCH-004", "$.features"); return sorted(issues) }
        for (i, featureValue) in features.enumerated() {
            guard let feature = featureValue.objectValue else { issue("WQADP-SCH-004", "$.features[\(i)]"); continue }
            check(feature, allowed: ["feature_id","revision","title","category","risk_level","lifecycle_status","applicability","key_group","dependencies","conflicts","data_format","read_timing","change_policy","restore_policy","evidence_refs"],
                  required: ["feature_id","revision","title","category","risk_level","lifecycle_status","applicability","key_group","data_format","read_timing","change_policy","restore_policy","evidence_refs"],
                  path: "$.features[\(i)]", issue: issue)
            if let group = feature["key_group"]?.objectValue {
                check(group, allowed: ["completeness","partial_write_allowed","keys"], required: ["completeness","partial_write_allowed","keys"],
                      path: "$.features[\(i)].key_group", issue: issue)
                if let keys = group["keys"]?.arrayValue {
                    for (j, keyValue) in keys.enumerated() {
                        guard let key = keyValue.objectValue else { issue("WQADP-SCH-004", "$.features[\(i)].key_group.keys[\(j)]"); continue }
                        check(key, allowed: ["key_id","key_path","role","value_type","allowed_values","constraints","default_state","presence_semantics","format_profile_ref","write_policy","restore_semantics","evidence_refs"],
                              required: ["key_id","role","value_type","presence_semantics","write_policy","evidence_refs"],
                              path: "$.features[\(i)].key_group.keys[\(j)]", issue: issue)
                        if let role = key["role"]?.stringValue, !["REQUIRED","OPTIONAL","DEPENDENCY","CONFLICT","DERIVED","OBSERVATION_ONLY"].contains(role) {
                            issue("WQADP-SCH-009", "$.features[\(i)].key_group.keys[\(j)].role")
                        }
                        if ["DERIVED","OBSERVATION_ONLY"].contains(key["role"]?.stringValue ?? ""),
                           key["write_policy"]?.stringValue != "FORBIDDEN" {
                            issue("WQADP-GRP-007", "$.features[\(i)].key_group.keys[\(j)].write_policy")
                        }
                    }
                }
            }
            if let format = feature["data_format"]?.objectValue {
                check(format, allowed: ["format_id","container_format","encoding","schema_version","compression","encryption","parser_profile_id","parser_profile_version","structural_constraints","unknown_field_policy","duplicate_key_policy","truncation_policy","round_trip_guarantee","semantic_validation_rules","evidence_refs"],
                      required: ["format_id","container_format","encoding","schema_version","parser_profile_id","round_trip_guarantee"], path: "$.features[\(i)].data_format", issue: issue)
            }
        }
        if let evidence = root["evidence"]?.arrayValue {
            for (i, item) in evidence.enumerated() {
                guard let object = item.objectValue else { issue("WQADP-SCH-004", "$.evidence[\(i)]"); continue }
                check(object, allowed: ["evidence_id","evidence_type","grade","source_uri","source_commit","file_path","blob_sha","target_id","result","limitations","observed_at","expires_at","scope"],
                      required: ["evidence_id","evidence_type","grade","result"], path: "$.evidence[\(i)]", issue: issue)
            }
        } else { issue("WQADP-SCH-003", "$.evidence") }
        return sorted(issues)
    }
    private func check(_ object: [String: AdaptationJSONValue], allowed: Set<String>, required: Set<String>,
                       path: String, issue: (String, String, AdaptationValidationStatus) -> Void) {
        for key in required where object[key] == nil { issue("WQADP-SCH-003", path+"."+key, .fail) }
        for key in object.keys where !allowed.contains(key) { issue("WQADP-SCH-005", path+"."+key, .fail) }
    }
    private func sorted(_ issues: [AdaptationValidationIssue]) -> [AdaptationValidationIssue] {
        issues.sorted { ($0.code, $0.path) < ($1.code, $1.path) }
    }
}
