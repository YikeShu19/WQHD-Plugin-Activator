import Foundation

public enum StaticFeatureDomain: String, Codable, Equatable, Sendable {
    case networking, fileAccess, preferences, userInterface, runtimeLoading, processInterception, unknown
}

public enum StaticFeatureHintBasis: String, Codable, Equatable, Sendable {
    case dependency, symbol, stringLiteral
}

public enum StaticFeatureHintLevel: String, Codable, Equatable, Sendable {
    case e0 = "E0"
}

public struct StaticFeatureHint: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let domain: StaticFeatureDomain
    public let ruleID: String
    public let basis: StaticFeatureHintBasis
    public let evidenceReferenceIDs: [String]
    public let observedSummary: String
    public let limitation: String
    public let level: StaticFeatureHintLevel

    public init(id: String, domain: StaticFeatureDomain, ruleID: String, basis: StaticFeatureHintBasis,
                evidenceReferenceIDs: [String], observedSummary: String, limitation: String,
                level: StaticFeatureHintLevel = .e0) {
        self.id = id
        self.domain = domain
        self.ruleID = ruleID
        self.basis = basis
        self.evidenceReferenceIDs = evidenceReferenceIDs
        self.observedSummary = observedSummary
        self.limitation = limitation
        self.level = level
    }
}

public struct StaticFeatureHintIndex: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let maximumHintCount = 128
    public static let maximumAggregateStringBytes = 256 * 1024

    public let schemaVersion: Int
    public let hints: [StaticFeatureHint]
    public let omittedHintCount: Int

    private static let rules: [(id: String, domain: StaticFeatureDomain, basis: InspectionEvidenceBasis, matches: [String])] = [
        ("dependency.network.framework.v1", .networking, .machOLoadCommand, ["Network.framework", "CFNetwork.framework"]),
        ("dependency.ui.uikit.v1", .userInterface, .machOLoadCommand, ["UIKit.framework"]),
        ("symbol.network.core.v1", .networking, .machOSymbolTable, ["_nw_connection_start", "_CFNetworkCopySystemProxySettings"]),
        ("symbol.file.posix.v1", .fileAccess, .machOSymbolTable, ["_open", "_openat", "_read", "_write"]),
        ("symbol.preferences.cf.v1", .preferences, .machOSymbolTable, ["_CFPreferencesCopyAppValue", "_CFPreferencesSetAppValue"]),
        ("symbol.ui.application.v1", .userInterface, .machOSymbolTable, ["_UIApplicationMain"]),
        ("symbol.runtime.dyld.v1", .runtimeLoading, .machOSymbolTable, ["_dlopen", "_dlsym"]),
        ("symbol.process.task.v1", .processInterception, .machOSymbolTable, ["_ptrace", "_task_for_pid"]),
        ("string.network.scheme.v1", .networking, .machOCStringLiteral, ["http://", "https://"]),
        ("string.preferences.defaults.v1", .preferences, .machOCStringLiteral, ["NSUserDefaults", "CFPreferences"]),
        ("string.ui.application.v1", .userInterface, .machOCStringLiteral, ["UIApplication"]),
        ("string.runtime.dyld.v1", .runtimeLoading, .machOCStringLiteral, ["dlopen", "dlsym"]),
        ("string.process.task.v1", .processInterception, .machOCStringLiteral, ["ptrace", "task_for_pid"]),
        ("string.file.posix.v1", .fileAccess, .machOCStringLiteral, ["openat("])
    ]

    private init(hints: [StaticFeatureHint], omittedHintCount: Int) {
        self.schemaVersion = Self.currentSchemaVersion
        self.hints = hints
        self.omittedHintCount = omittedHintCount
    }

    public static func build(evidenceIndex: InspectionEvidenceIndex) -> StaticFeatureHintIndex {
        var result: [StaticFeatureHint] = []
        var omitted = 0
        for rule in rules {
            for reference in evidenceIndex.references where reference.basis == rule.basis &&
                rule.matches.contains(where: { reference.observedValue.localizedCaseInsensitiveContains($0) }) {
                guard result.count < maximumHintCount else { omitted += 1; continue }
                let basis: StaticFeatureHintBasis = rule.basis == .machOLoadCommand ? .dependency :
                    (rule.basis == .machOSymbolTable ? .symbol : .stringLiteral)
                result.append(StaticFeatureHint(
                    id: "hint.\(rule.id).\(reference.id)", domain: rule.domain, ruleID: rule.id, basis: basis,
                    evidenceReferenceIDs: [reference.id], observedSummary: reference.observedValue,
                    limitation: reference.limitation
                ))
            }
        }
        return StaticFeatureHintIndex(hints: result, omittedHintCount: omitted)
    }

    public func validate(evidenceIndex: InspectionEvidenceIndex?) throws {
        let allowedRules = Set(Self.rules.map(\.id))
        let referenceMap = Dictionary(uniqueKeysWithValues: (evidenceIndex?.references ?? []).map { ($0.id, $0) })
        guard schemaVersion == Self.currentSchemaVersion, hints.count <= Self.maximumHintCount,
              omittedHintCount >= 0, omittedHintCount <= 100_000,
              Set(hints.map(\.id)).count == hints.count else {
            throw StaticInspectionError.malformed("静态功能线索索引Schema、数量或ID无效")
        }
        var aggregate = 0
        for hint in hints {
            let bytes = hint.id.utf8.count + hint.ruleID.utf8.count + hint.observedSummary.utf8.count +
                hint.limitation.utf8.count + hint.evidenceReferenceIDs.reduce(0) { $0 + $1.utf8.count }
            let total = aggregate.addingReportingOverflow(bytes)
            guard let rule = Self.rules.first(where: { $0.id == hint.ruleID }) else {
                throw StaticInspectionError.malformed("静态功能线索规则ID未知")
            }
            let expectedBasis: StaticFeatureHintBasis = rule.basis == .machOLoadCommand ? .dependency :
                (rule.basis == .machOSymbolTable ? .symbol : .stringLiteral)
            guard !total.overflow, total.partialValue <= Self.maximumAggregateStringBytes,
                  !hint.id.isEmpty, hint.id.utf8.count <= 128, allowedRules.contains(hint.ruleID),
                  hint.domain == rule.domain, hint.basis == expectedBasis,
                  !hint.evidenceReferenceIDs.isEmpty, hint.evidenceReferenceIDs.count <= 32,
                  hint.evidenceReferenceIDs.allSatisfy({ referenceMap[$0] != nil }),
                  hint.evidenceReferenceIDs.allSatisfy({ id in
                      guard let reference = referenceMap[id] else { return false }
                      return reference.basis == rule.basis &&
                          rule.matches.contains(where: { reference.observedValue.localizedCaseInsensitiveContains($0) }) &&
                          reference.observedValue == hint.observedSummary && reference.limitation == hint.limitation
                  }),
                  !hint.observedSummary.isEmpty, hint.observedSummary.utf8.count <= 4096,
                  !hint.limitation.isEmpty, hint.limitation.utf8.count <= 512,
                  hint.level == .e0 else {
                throw StaticInspectionError.malformed("静态功能线索与规则、证据引用不一致或超过资源限制")
            }
            aggregate = total.partialValue
        }
    }
}
