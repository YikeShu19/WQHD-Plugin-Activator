import Foundation

public enum IdentityField: String, Codable, CaseIterable, Hashable, Sendable {
    case targetID = "TARGET_ID", platform = "PLATFORM", bundleID = "BUNDLE_ID"
    case appMarketingVersion = "APP_MARKETING_VERSION", appBuild = "APP_BUILD"
    case osVersion = "OS_VERSION", osBuild = "OS_BUILD"
    case distributionChannel = "DISTRIBUTION_CHANNEL", architecture = "ARCHITECTURE"
    case executionRoute = "EXECUTION_ROUTE", guestHostBundleID = "GUEST_HOST_BUNDLE_ID"
    case guestHostAppVersion = "GUEST_HOST_APP_VERSION", guestHostAppBuild = "GUEST_HOST_APP_BUILD"
    case installationInstanceID = "INSTALLATION_INSTANCE_ID"
}

public enum IdentityEvidenceRole: String, Codable, CaseIterable, Hashable, Sendable {
    case packageDeclared = "PACKAGE_DECLARED", sourceDocumented = "SOURCE_DOCUMENTED"
    case directObservation = "DIRECT_OBSERVATION", userDeclared = "USER_DECLARED"
    case syntheticFixture = "SYNTHETIC_FIXTURE"
}

public struct IdentityEvidenceReference: Codable, Hashable, Sendable {
    public let evidenceID: String
    public let coveredFields: Set<IdentityField>
    public let role: IdentityEvidenceRole
    public init(evidenceID: String, coveredFields: Set<IdentityField>, role: IdentityEvidenceRole) {
        self.evidenceID = evidenceID; self.coveredFields = coveredFields; self.role = role
    }
    public var isStructurallyValid: Bool {
        !evidenceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        evidenceID == evidenceID.trimmingCharacters(in: .whitespacesAndNewlines) &&
        evidenceID.utf8.count <= 128 && !coveredFields.isEmpty &&
        coveredFields.count <= IdentityField.allCases.count
    }
}

public enum TargetExecutionRoute: String, Codable, CaseIterable, Hashable, Sendable {
    case standaloneOfficialApp = "STANDALONE_OFFICIAL_APP"
    case liveContainerGuest = "LIVE_CONTAINER_GUEST"
    case unknown = "UNKNOWN"
}

public struct GuestHostIdentity: Codable, Hashable, Sendable {
    public let hostBundleID: String?
    public let hostAppVersion: String?
    public let hostAppBuild: String?
    public let hostInstanceID: String?
    public let guestContainerInstanceID: String?
    public init(hostBundleID: String?, hostAppVersion: String?, hostAppBuild: String?,
                hostInstanceID: String? = nil, guestContainerInstanceID: String? = nil) {
        self.hostBundleID = hostBundleID; self.hostAppVersion = hostAppVersion
        self.hostAppBuild = hostAppBuild; self.hostInstanceID = hostInstanceID
        self.guestContainerInstanceID = guestContainerInstanceID
    }
    public var hasRequiredHostIdentity: Bool {
        [hostBundleID, hostAppVersion, hostAppBuild].allSatisfy {
            guard let value = $0 else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
    public var isStructurallyValid: Bool {
        [hostBundleID, hostAppVersion, hostAppBuild, hostInstanceID, guestContainerInstanceID]
            .compactMap { $0 }.allSatisfy {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 256
            }
    }
}

public struct TargetExecutionContext: Codable, Hashable, Sendable {
    public let route: TargetExecutionRoute
    public let guestHost: GuestHostIdentity?
    public init(route: TargetExecutionRoute, guestHost: GuestHostIdentity? = nil) {
        self.route = route; self.guestHost = guestHost
    }
}

public enum TargetIdentityModelError: Error, Equatable { case invalidVersion, identityMatchNotConfirmed, identityReportMismatch }

public struct NumericDottedVersion: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public let components: [UInt32]
    public init(_ rawValue: String) throws {
        guard rawValue.utf8.count <= 64, !rawValue.isEmpty,
              rawValue == rawValue.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw TargetIdentityModelError.invalidVersion
        }
        let parts = rawValue.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 8 else { throw TargetIdentityModelError.invalidVersion }
        var values: [UInt32] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  !(part.count > 1 && part.first == "0"),
                  let value = UInt32(String(part)) else { throw TargetIdentityModelError.invalidVersion }
            values.append(value)
        }
        while values.count > 1 && values.last == 0 { values.removeLast() }
        components = values
    }
    private enum CodingKeys: String, CodingKey { case components }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try container.decode([UInt32].self, forKey: .components)
        guard !decoded.isEmpty, decoded.count <= 8 else {
            throw DecodingError.dataCorruptedError(forKey: .components, in: container,
                                                   debugDescription: "Version component count is outside the supported range.")
        }
        var canonical = decoded
        while canonical.count > 1 && canonical.last == 0 { canonical.removeLast() }
        components = canonical
    }
    public var description: String { components.map(String.init).joined(separator: ".") }
    public static func < (lhs: Self, rhs: Self) -> Bool {
        for index in 0..<max(lhs.components.count, rhs.components.count) {
            let a = index < lhs.components.count ? lhs.components[index] : 0
            let b = index < rhs.components.count ? rhs.components[index] : 0
            if a != b { return a < b }
        }
        return false
    }
}

public struct VersionBound: Codable, Hashable, Sendable {
    public let version: NumericDottedVersion
    public let inclusive: Bool
    public init(_ version: NumericDottedVersion, inclusive: Bool) {
        self.version = version; self.inclusive = inclusive
    }
}

public struct VersionRange: Codable, Hashable, Sendable {
    public let lowerBound: VersionBound?
    public let upperBound: VersionBound?
    public init(lowerBound: VersionBound? = nil, upperBound: VersionBound? = nil) {
        self.lowerBound = lowerBound; self.upperBound = upperBound
    }
    public var isValid: Bool {
        guard lowerBound != nil || upperBound != nil else { return false }
        guard let lowerBound, let upperBound else { return true }
        if lowerBound.version < upperBound.version { return true }
        if upperBound.version < lowerBound.version { return false }
        return lowerBound.inclusive && upperBound.inclusive
    }
    public func contains(_ value: NumericDottedVersion) -> Bool {
        guard isValid else { return false }
        if let lowerBound, (value < lowerBound.version || (value == lowerBound.version && !lowerBound.inclusive)) { return false }
        if let upperBound, (upperBound.version < value || (value == upperBound.version && !upperBound.inclusive)) { return false }
        return true
    }
}

public enum AppBuildConstraint: Codable, Hashable, Sendable {
    case exact(String), allowList([String]), unknown
    public var isValid: Bool {
        switch self {
        case .exact(let value): return Self.validToken(value)
        case .allowList(let values):
            return !values.isEmpty && values.count <= 128 && Set(values).count == values.count && values.allSatisfy(Self.validToken)
        case .unknown: return true
        }
    }
    public func matches(_ value: String?) -> Bool? {
        guard let value, Self.validToken(value) else { return nil }
        switch self { case .exact(let expected): return value == expected
        case .allowList(let values): return values.contains(value); case .unknown: return nil }
    }
    static func validToken(_ value: String) -> Bool {
        !value.isEmpty && value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
        value.utf8.count <= 128 && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}

public enum OSBuildConstraint: Codable, Hashable, Sendable {
    case exact(String), allowList([String]), explicitlyNotRequired, unknown
    public var isValid: Bool {
        switch self {
        case .exact(let value): return AppBuildConstraint.validToken(value)
        case .allowList(let values):
            return !values.isEmpty && values.count <= 128 && Set(values).count == values.count && values.allSatisfy(AppBuildConstraint.validToken)
        case .explicitlyNotRequired, .unknown: return true
        }
    }
    public func matches(_ value: String?) -> Bool? {
        switch self {
        case .explicitlyNotRequired, .unknown: return nil
        case .exact(let expected):
            guard let value, AppBuildConstraint.validToken(value) else { return nil }; return value == expected
        case .allowList(let values):
            guard let value, AppBuildConstraint.validToken(value) else { return nil }; return values.contains(value)
        }
    }
}

public enum TargetArchitectureConstraint: Codable, Hashable, Sendable {
    case allowList(Set<TargetArchitecture>), explicitlyNotRequired, unknown
    public var isValid: Bool {
        switch self { case .allowList(let values): return !values.isEmpty && !values.contains(.unknown)
        case .explicitlyNotRequired, .unknown: return true }
    }
}

public enum InstallationInstanceConstraint: Codable, Hashable, Sendable {
    case exact(String), notRequired, unknown
    public var isValid: Bool {
        switch self { case .exact(let value): return AppBuildConstraint.validToken(value)
        case .notRequired, .unknown: return true }
    }
}

public struct TargetAppIdentitySnapshot: Codable, Hashable, Sendable {
    public let snapshotID: String
    public let identityRevision: Int
    public let targetID: String
    public let platform: String?
    public let bundleID: String?
    public let displayName: String?
    public let publisherTeamHint: String?
    public let appMarketingVersion: String?
    public let appBuild: String?
    public let osVersion: String?
    public let osBuild: String?
    public let distributionChannel: DistributionChannel
    public let architecture: TargetArchitecture
    public let executionContext: TargetExecutionContext
    public let capturedAt: Date?
    public let identityEvidenceReferences: [IdentityEvidenceReference]
    public let installationInstanceID: String?

    public init(snapshotID: String = UUID().uuidString.lowercased(), identityRevision: Int = 1,
                targetID: String, platform: String?, bundleID: String?, displayName: String? = nil,
                publisherTeamHint: String? = nil, appMarketingVersion: String?, appBuild: String?,
                osVersion: String?, osBuild: String?, distributionChannel: DistributionChannel,
                architecture: TargetArchitecture, executionContext: TargetExecutionContext,
                capturedAt: Date?, identityEvidenceReferences: [IdentityEvidenceReference],
                installationInstanceID: String? = nil) {
        self.snapshotID = snapshotID; self.identityRevision = identityRevision; self.targetID = targetID
        self.platform = platform; self.bundleID = bundleID; self.displayName = displayName
        self.publisherTeamHint = publisherTeamHint; self.appMarketingVersion = appMarketingVersion
        self.appBuild = appBuild; self.osVersion = osVersion; self.osBuild = osBuild
        self.distributionChannel = distributionChannel; self.architecture = architecture
        self.executionContext = executionContext; self.capturedAt = capturedAt
        self.identityEvidenceReferences = identityEvidenceReferences
        self.installationInstanceID = installationInstanceID
    }

    public func makeTargetScope() -> TargetScope {
        func value(_ raw: String?) -> ScopeValue {
            guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .unknown }
            return .known(raw)
        }
        let mode: InstallationMode
        switch executionContext.route {
        case .standaloneOfficialApp: mode = .standaloneOfficialApp
        case .liveContainerGuest: mode = .liveContainerGuest
        case .unknown: mode = .unknown
        }
        return TargetScope(targetID: targetID, platform: value(platform), bundleID: value(bundleID),
            appVersion: value(appMarketingVersion), appBuild: value(appBuild), osVersion: value(osVersion),
            osBuild: value(osBuild), distributionChannel: distributionChannel, installationMode: mode,
            architecture: architecture, identitySnapshotID: snapshotID, identityRevision: identityRevision,
            guestHostBundleID: executionContext.guestHost?.hostBundleID,
            guestHostAppVersion: executionContext.guestHost?.hostAppVersion,
            guestHostAppBuild: executionContext.guestHost?.hostAppBuild,
            guestHostInstanceID: executionContext.guestHost?.hostInstanceID,
            guestContainerInstanceID: executionContext.guestHost?.guestContainerInstanceID)
    }

    /// Projects the snapshot into the legacy assessment scope. This is a data projection only;
    /// callers must not treat it as proof of a real target observation.
    public func makeVerifiedTargetScope(using report: TargetIdentityMatchReport) throws -> TargetScope {
        guard report.snapshotID == snapshotID && report.targetID == targetID else {
            throw TargetIdentityModelError.identityReportMismatch
        }
        guard report.status == .match && report.isDirectObservationBacked else {
            throw TargetIdentityModelError.identityMatchNotConfirmed
        }
        return makeTargetScope()
    }

    public var isStructurallyValid: Bool {
        func valid(_ value: String?, _ limit: Int) -> Bool {
            guard let value else { return true }
            return !value.isEmpty && value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
                value.utf8.count <= limit && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }
        return AppBuildConstraint.validToken(snapshotID) && identityRevision > 0 &&
            AppBuildConstraint.validToken(targetID) &&
            [platform, bundleID, displayName, publisherTeamHint, appMarketingVersion, appBuild,
             osVersion, osBuild, installationInstanceID].allSatisfy { valid($0, 256) } &&
            identityEvidenceReferences.count <= 32 && identityEvidenceReferences.allSatisfy(\.isStructurallyValid) &&
            (executionContext.guestHost.map(\.isStructurallyValid) ?? true)
    }
}

public struct TargetAppApplicability: Codable, Hashable, Sendable {
    public let applicabilityID: String
    public let schemaVersion: Int
    public let targetID: String
    public let platform: String
    public let bundleID: String
    public let appVersionRange: VersionRange
    public let appBuildConstraint: AppBuildConstraint
    public let osVersionRange: VersionRange
    public let osBuildConstraint: OSBuildConstraint
    public let allowedChannels: Set<DistributionChannel>
    public let architectureConstraint: TargetArchitectureConstraint
    public let allowedRoutes: Set<TargetExecutionRoute>
    public let installationInstanceConstraint: InstallationInstanceConstraint
    public let requiredIdentityFields: Set<IdentityField>
    public let requiresGuestHostIdentity: Bool

    public init(applicabilityID: String, schemaVersion: Int = 1, targetID: String, platform: String,
                bundleID: String, appVersionRange: VersionRange, appBuildConstraint: AppBuildConstraint,
                osVersionRange: VersionRange, osBuildConstraint: OSBuildConstraint,
                allowedChannels: Set<DistributionChannel>, architectureConstraint: TargetArchitectureConstraint,
                allowedRoutes: Set<TargetExecutionRoute>,
                installationInstanceConstraint: InstallationInstanceConstraint = .notRequired,
                requiredIdentityFields: Set<IdentityField> = [.targetID, .platform, .bundleID,
                    .appMarketingVersion, .appBuild, .osVersion, .distributionChannel, .executionRoute],
                requiresGuestHostIdentity: Bool = false) {
        self.applicabilityID = applicabilityID; self.schemaVersion = schemaVersion; self.targetID = targetID
        self.platform = platform; self.bundleID = bundleID; self.appVersionRange = appVersionRange
        self.appBuildConstraint = appBuildConstraint; self.osVersionRange = osVersionRange
        self.osBuildConstraint = osBuildConstraint; self.allowedChannels = allowedChannels
        self.architectureConstraint = architectureConstraint; self.allowedRoutes = allowedRoutes
        self.installationInstanceConstraint = installationInstanceConstraint
        self.requiredIdentityFields = requiredIdentityFields; self.requiresGuestHostIdentity = requiresGuestHostIdentity
    }

    public var isStructurallyValid: Bool {
        schemaVersion == 1 && AppBuildConstraint.validToken(applicabilityID) &&
        AppBuildConstraint.validToken(targetID) && AppBuildConstraint.validToken(platform) &&
        AppBuildConstraint.validToken(bundleID) && appVersionRange.isValid && osVersionRange.isValid &&
        appBuildConstraint.isValid && osBuildConstraint.isValid && !allowedChannels.isEmpty &&
        !allowedChannels.contains(.unknown) && architectureConstraint.isValid &&
        !allowedRoutes.isEmpty && !allowedRoutes.contains(.unknown) && installationInstanceConstraint.isValid &&
        !requiredIdentityFields.isEmpty && requiredIdentityFields.count <= IdentityField.allCases.count
    }
}

public enum TargetIdentityMatchStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case match = "MATCH", mismatch = "MISMATCH", unknown = "UNKNOWN", notApplicable = "NOT_APPLICABLE"
}
public enum IdentityFieldMatchStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case match = "MATCH", mismatch = "MISMATCH", unknown = "UNKNOWN", notApplicable = "NOT_APPLICABLE"
}
public enum TargetIdentityReasonCode: String, Codable, CaseIterable, Hashable, Sendable {
    case targetIDMissing = "TARGET_ID_MISSING", targetIDMismatch = "TARGET_ID_MISMATCH"
    case platformUnknown = "PLATFORM_UNKNOWN", platformMismatch = "PLATFORM_MISMATCH"
    case bundleIDUnknown = "BUNDLE_ID_UNKNOWN", bundleIDMismatch = "BUNDLE_ID_MISMATCH"
    case appVersionUnknown = "APP_VERSION_UNKNOWN", appVersionInvalid = "APP_VERSION_INVALID"
    case appVersionOutOfRange = "APP_VERSION_OUT_OF_RANGE", appBuildUnknown = "APP_BUILD_UNKNOWN"
    case appBuildMismatch = "APP_BUILD_MISMATCH", osVersionUnknown = "OS_VERSION_UNKNOWN"
    case osVersionInvalid = "OS_VERSION_INVALID", osVersionOutOfRange = "OS_VERSION_OUT_OF_RANGE"
    case osBuildUnknown = "OS_BUILD_UNKNOWN", osBuildMismatch = "OS_BUILD_MISMATCH"
    case distributionChannelUnknown = "DISTRIBUTION_CHANNEL_UNKNOWN"
    case distributionChannelMismatch = "DISTRIBUTION_CHANNEL_MISMATCH"
    case architectureUnknown = "ARCHITECTURE_UNKNOWN", architectureMismatch = "ARCHITECTURE_MISMATCH"
    case executionRouteUnknown = "EXECUTION_ROUTE_UNKNOWN", executionRouteMismatch = "EXECUTION_ROUTE_MISMATCH"
    case guestHostIdentityMissing = "GUEST_HOST_IDENTITY_MISSING", guestContextConflict = "GUEST_CONTEXT_CONFLICT"
    case installationInstanceUnknown = "INSTALLATION_INSTANCE_UNKNOWN"
    case installationInstanceMismatch = "INSTALLATION_INSTANCE_MISMATCH"
    case identityEvidenceMissing = "IDENTITY_EVIDENCE_MISSING"
    case identityEvidenceIncomplete = "IDENTITY_EVIDENCE_INCOMPLETE"
    case identityEvidenceConflict = "IDENTITY_EVIDENCE_CONFLICT"
    case identityEvidenceStale = "IDENTITY_EVIDENCE_STALE"
    case captureTimeMissing = "CAPTURE_TIME_MISSING", captureTimeInvalid = "CAPTURE_TIME_INVALID"
    case applicabilityConstraintInvalid = "APPLICABILITY_CONSTRAINT_INVALID"
}

public struct IdentityFieldMatchResult: Codable, Hashable, Sendable {
    public let field: IdentityField
    public let status: IdentityFieldMatchStatus
    public let reasonCode: TargetIdentityReasonCode?
    public init(field: IdentityField, status: IdentityFieldMatchStatus, reasonCode: TargetIdentityReasonCode? = nil) {
        self.field = field; self.status = status; self.reasonCode = reasonCode
    }
}

public struct TargetIdentityMatchReport: Codable, Hashable, Sendable {
    public let status: TargetIdentityMatchStatus
    public let targetID: String
    public let snapshotID: String
    public let applicabilityID: String
    public let fieldResults: [IdentityFieldMatchResult]
    public let reasonCodes: [TargetIdentityReasonCode]
    public let evidenceIDs: [String]
    public let evaluatedAt: Date
    public let isDirectObservationBacked: Bool
    public init(status: TargetIdentityMatchStatus, targetID: String, snapshotID: String,
                applicabilityID: String, fieldResults: [IdentityFieldMatchResult],
                reasonCodes: [TargetIdentityReasonCode], evidenceIDs: [String],
                evaluatedAt: Date, isDirectObservationBacked: Bool) {
        self.status = status; self.targetID = targetID; self.snapshotID = snapshotID
        self.applicabilityID = applicabilityID; self.fieldResults = fieldResults
        self.reasonCodes = reasonCodes; self.evidenceIDs = evidenceIDs
        self.evaluatedAt = evaluatedAt; self.isDirectObservationBacked = isDirectObservationBacked
    }
}
