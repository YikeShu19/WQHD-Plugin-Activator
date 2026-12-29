import Foundation

public enum FeatureDataFormat: String, Codable, CaseIterable, Sendable {
    case propertyListXML = "PROPERTY_LIST_XML"
    case propertyListBinary = "PROPERTY_LIST_BINARY"
    case json = "JSON"
    case sqlite = "SQLITE"
    case opaque = "OPAQUE"
    case unknown = "UNKNOWN"
}

public enum FeatureStorageDomain: String, Codable, CaseIterable, Sendable {
    case userDefaults = "USER_DEFAULTS"
    case appGroupDefaults = "APP_GROUP_DEFAULTS"
    case file = "FILE"
    case keychain = "KEYCHAIN"
    case unknown = "UNKNOWN"
}

public enum FeatureValueKind: String, Codable, CaseIterable, Sendable {
    case boolean = "BOOLEAN", integer = "INTEGER", number = "NUMBER", string = "STRING"
    case array = "ARRAY", dictionary = "DICTIONARY", data = "DATA", unknown = "UNKNOWN"
}

public enum FeatureReadTiming: String, Codable, CaseIterable, Sendable {
    case processLaunch = "PROCESS_LAUNCH"
    case applicationLaunch = "APPLICATION_LAUNCH"
    case firstAccess = "FIRST_ACCESS"
    case onDemand = "ON_DEMAND"
    case periodic = "PERIODIC"
    case notificationDriven = "NOTIFICATION_DRIVEN"
    case unknown = "UNKNOWN"
}

public struct FeatureKeyDefinition: Codable, Hashable, Sendable {
    public let keyID: String
    public let keyPath: String
    public let dataFormat: FeatureDataFormat
    public let storageDomain: FeatureStorageDomain
    public let valueKind: FeatureValueKind
    public let readTiming: FeatureReadTiming

    public init(keyID: String, keyPath: String, dataFormat: FeatureDataFormat,
                storageDomain: FeatureStorageDomain, valueKind: FeatureValueKind,
                readTiming: FeatureReadTiming) {
        self.keyID = keyID; self.keyPath = keyPath; self.dataFormat = dataFormat
        self.storageDomain = storageDomain; self.valueKind = valueKind; self.readTiming = readTiming
    }

    public var isStructurallyValid: Bool {
        Self.validToken(keyID, limit: 128) && Self.validToken(keyPath, limit: 1024) &&
        dataFormat != .unknown && storageDomain != .unknown && valueKind != .unknown && readTiming != .unknown
    }

    static func validToken(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
        value.utf8.count <= limit
    }
}

public enum FeatureKeyDependencyPolicy: String, Codable, Sendable {
    case allRequired = "ALL_REQUIRED"
    case anyRequired = "ANY_REQUIRED"
}

public struct FeatureKeyDependency: Codable, Hashable, Sendable {
    public let dependencyID: String
    public let featureID: String
    public let requiredKeyIDs: [String]
    public let policy: FeatureKeyDependencyPolicy
    public let rationale: String

    public init(dependencyID: String, featureID: String, requiredKeyIDs: [String],
                policy: FeatureKeyDependencyPolicy, rationale: String) {
        self.dependencyID = dependencyID; self.featureID = featureID
        self.requiredKeyIDs = requiredKeyIDs; self.policy = policy; self.rationale = rationale
    }

    public var isStructurallyValid: Bool {
        FeatureKeyDefinition.validToken(dependencyID, limit: 128) &&
        FeatureKeyDefinition.validToken(featureID, limit: 128) &&
        !requiredKeyIDs.isEmpty && requiredKeyIDs.count <= 64 &&
        Set(requiredKeyIDs).count == requiredKeyIDs.count &&
        requiredKeyIDs.allSatisfy { FeatureKeyDefinition.validToken($0, limit: 128) } &&
        FeatureKeyDefinition.validToken(rationale, limit: 1024)
    }
}

public struct FeatureKeyExclusionGroup: Codable, Hashable, Sendable {
    public let exclusionGroupID: String
    public let keyIDs: [String]
    public let rationale: String

    public init(exclusionGroupID: String, keyIDs: [String], rationale: String) {
        self.exclusionGroupID = exclusionGroupID; self.keyIDs = keyIDs; self.rationale = rationale
    }

    public var isStructurallyValid: Bool {
        FeatureKeyDefinition.validToken(exclusionGroupID, limit: 128) &&
        keyIDs.count >= 2 && keyIDs.count <= 64 && Set(keyIDs).count == keyIDs.count &&
        keyIDs.allSatisfy { FeatureKeyDefinition.validToken($0, limit: 128) } &&
        FeatureKeyDefinition.validToken(rationale, limit: 1024)
    }
}

public struct FeatureDefinition: Codable, Hashable, Sendable {
    public let featureID: String
    public let groupID: String
    public let keyIDs: [String]
    public let dependencyIDs: [String]
    public let exclusionGroupIDs: [String]

    public init(featureID: String, groupID: String, keyIDs: [String],
                dependencyIDs: [String] = [], exclusionGroupIDs: [String] = []) {
        self.featureID = featureID; self.groupID = groupID; self.keyIDs = keyIDs
        self.dependencyIDs = dependencyIDs; self.exclusionGroupIDs = exclusionGroupIDs
    }
}

public struct FeatureGroupDefinition: Codable, Hashable, Sendable {
    public let groupID: String
    public let displayName: String
    public let featureIDs: [String]

    public init(groupID: String, displayName: String, featureIDs: [String]) {
        self.groupID = groupID; self.displayName = displayName; self.featureIDs = featureIDs
    }
}

public struct FeatureCatalog: Codable, Hashable, Sendable {
    public let schemaVersion: Int
    public let groups: [FeatureGroupDefinition]
    public let features: [FeatureDefinition]
    public let keys: [FeatureKeyDefinition]
    public let dependencies: [FeatureKeyDependency]
    public let exclusionGroups: [FeatureKeyExclusionGroup]

    public init(schemaVersion: Int = 1, groups: [FeatureGroupDefinition],
                features: [FeatureDefinition], keys: [FeatureKeyDefinition],
                dependencies: [FeatureKeyDependency], exclusionGroups: [FeatureKeyExclusionGroup]) {
        self.schemaVersion = schemaVersion; self.groups = groups; self.features = features
        self.keys = keys; self.dependencies = dependencies; self.exclusionGroups = exclusionGroups
    }
}

public enum FeatureCatalogIssueCode: String, Codable, CaseIterable, Sendable {
    case unsupportedSchema = "UNSUPPORTED_SCHEMA"
    case resourceBudgetExceeded = "RESOURCE_BUDGET_EXCEEDED"
    case duplicateIdentifier = "DUPLICATE_IDENTIFIER"
    case invalidKey = "INVALID_KEY"
    case invalidGroup = "INVALID_GROUP"
    case invalidFeature = "INVALID_FEATURE"
    case missingReference = "MISSING_REFERENCE"
    case inconsistentGroupMembership = "INCONSISTENT_GROUP_MEMBERSHIP"
    case invalidDependency = "INVALID_DEPENDENCY"
    case invalidExclusionGroup = "INVALID_EXCLUSION_GROUP"
}

public struct FeatureCatalogIssue: Codable, Hashable, Sendable {
    public let code: FeatureCatalogIssueCode
    public let subjectID: String
    public init(code: FeatureCatalogIssueCode, subjectID: String) {
        self.code = code; self.subjectID = subjectID
    }
}

public struct FeatureCatalogValidationReport: Codable, Hashable, Sendable {
    public let isValid: Bool
    public let issues: [FeatureCatalogIssue]
    public init(issues: [FeatureCatalogIssue]) {
        self.issues = issues; self.isValid = issues.isEmpty
    }
}

public struct FeatureCatalogValidator: Sendable {
    public init() {}

    public func validate(_ catalog: FeatureCatalog) -> FeatureCatalogValidationReport {
        var issues = Set<FeatureCatalogIssue>()
        func add(_ code: FeatureCatalogIssueCode, _ id: String) {
            issues.insert(FeatureCatalogIssue(code: code, subjectID: id))
        }
        func report() -> FeatureCatalogValidationReport {
            FeatureCatalogValidationReport(issues: issues.sorted {
                if $0.code.rawValue != $1.code.rawValue { return $0.code.rawValue < $1.code.rawValue }
                return $0.subjectID < $1.subjectID
            })
        }
        guard catalog.schemaVersion == 1 else { add(.unsupportedSchema, "schemaVersion"); return report() }
        let total = catalog.groups.count + catalog.features.count + catalog.keys.count +
            catalog.dependencies.count + catalog.exclusionGroups.count
        let bytes = catalog.keys.reduce(0) { $0 + $1.keyID.utf8.count + $1.keyPath.utf8.count } +
            catalog.groups.reduce(0) { $0 + $1.groupID.utf8.count + $1.displayName.utf8.count } +
            catalog.features.reduce(0) { $0 + $1.featureID.utf8.count + $1.groupID.utf8.count } +
            catalog.dependencies.reduce(0) { $0 + $1.rationale.utf8.count } +
            catalog.exclusionGroups.reduce(0) { $0 + $1.rationale.utf8.count }
        guard total <= 2048, catalog.groups.count <= 256, catalog.features.count <= 1024,
              catalog.keys.count <= 2048, catalog.dependencies.count <= 2048,
              catalog.exclusionGroups.count <= 512, bytes <= 262_144 else {
            add(.resourceBudgetExceeded, "catalog"); return report()
        }
        func duplicates(_ values: [String]) -> Set<String> {
            var seen = Set<String>(), repeated = Set<String>()
            for value in values where !seen.insert(value).inserted { repeated.insert(value) }
            return repeated
        }
        let groupIDs = Set(catalog.groups.map(\.groupID))
        let featureIDs = Set(catalog.features.map(\.featureID))
        let keyIDs = Set(catalog.keys.map(\.keyID))
        let dependencyIDs = Set(catalog.dependencies.map(\.dependencyID))
        let exclusionIDs = Set(catalog.exclusionGroups.map(\.exclusionGroupID))
        let repeatedIDs = duplicates(catalog.groups.map(\.groupID))
            .union(duplicates(catalog.features.map(\.featureID)))
            .union(duplicates(catalog.keys.map(\.keyID)))
            .union(duplicates(catalog.dependencies.map(\.dependencyID)))
            .union(duplicates(catalog.exclusionGroups.map(\.exclusionGroupID)))
        for id in repeatedIDs { add(.duplicateIdentifier, id) }
        for key in catalog.keys where !key.isStructurallyValid { add(.invalidKey, key.keyID) }
        for group in catalog.groups {
            if !FeatureKeyDefinition.validToken(group.groupID, limit: 128) ||
                !FeatureKeyDefinition.validToken(group.displayName, limit: 256) ||
                group.featureIDs.isEmpty || Set(group.featureIDs).count != group.featureIDs.count {
                add(.invalidGroup, group.groupID)
            }
            for featureID in group.featureIDs where !featureIDs.contains(featureID) { add(.missingReference, featureID) }
        }
        for feature in catalog.features {
            if !FeatureKeyDefinition.validToken(feature.featureID, limit: 128) ||
                !groupIDs.contains(feature.groupID) || Set(feature.keyIDs).count != feature.keyIDs.count ||
                Set(feature.dependencyIDs).count != feature.dependencyIDs.count ||
                Set(feature.exclusionGroupIDs).count != feature.exclusionGroupIDs.count {
                add(.invalidFeature, feature.featureID)
            }
            for keyID in feature.keyIDs where !keyIDs.contains(keyID) { add(.missingReference, keyID) }
            for dependencyID in feature.dependencyIDs where !dependencyIDs.contains(dependencyID) { add(.missingReference, dependencyID) }
            for exclusionID in feature.exclusionGroupIDs where !exclusionIDs.contains(exclusionID) { add(.missingReference, exclusionID) }
            if catalog.groups.first(where: { $0.groupID == feature.groupID })?.featureIDs.contains(feature.featureID) != true {
                add(.inconsistentGroupMembership, feature.featureID)
            }
        }
        for group in catalog.groups {
            for featureID in group.featureIDs {
                if catalog.features.first(where: { $0.featureID == featureID })?.groupID != group.groupID {
                    add(.inconsistentGroupMembership, featureID)
                }
            }
        }
        for dependency in catalog.dependencies {
            if !dependency.isStructurallyValid || !featureIDs.contains(dependency.featureID) ||
                !dependency.requiredKeyIDs.allSatisfy(keyIDs.contains) ||
                catalog.features.first(where: { $0.featureID == dependency.featureID })?.dependencyIDs.contains(dependency.dependencyID) != true {
                add(.invalidDependency, dependency.dependencyID)
            }
        }
        for group in catalog.exclusionGroups {
            if !group.isStructurallyValid || !group.keyIDs.allSatisfy(keyIDs.contains) {
                add(.invalidExclusionGroup, group.exclusionGroupID)
            }
            for feature in catalog.features where feature.exclusionGroupIDs.contains(group.exclusionGroupID) {
                if !Set(group.keyIDs).isSubset(of: Set(feature.keyIDs)) { add(.invalidExclusionGroup, group.exclusionGroupID) }
            }
        }
        return report()
    }
}
