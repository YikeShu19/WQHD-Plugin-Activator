import Foundation

public enum AdaptationPathLocationType: String, Codable, CaseIterable, Hashable, Sendable {
    case containerRelative = "CONTAINER_RELATIVE"
    case appGroupRelative = "APP_GROUP_RELATIVE"
    case preferenceDomain = "PREFERENCE_DOMAIN"
    case fileProviderRelative = "FILE_PROVIDER_RELATIVE"
    case userSelectedBookmark = "USER_SELECTED_BOOKMARK"
    case unknownLocation = "UNKNOWN_LOCATION"
}

public struct AdaptationPathLocation: Codable, Hashable, Sendable {
    public let locationType: AdaptationPathLocationType
    public let relativeLocator: String?

    public init(locationType: AdaptationPathLocationType, relativeLocator: String?) {
        self.locationType = locationType
        self.relativeLocator = relativeLocator
    }

    /// A pure descriptor. Validation never resolves a URL, bookmark, entitlement, or filesystem path.
    public var isStructurallyValid: Bool {
        guard let locator = relativeLocator else { return locationType == .unknownLocation }
        guard !locator.isEmpty, locator.utf8.count <= 1024,
              locator == locator.trimmingCharacters(in: .whitespacesAndNewlines),
              !locator.hasPrefix("/"), !locator.hasPrefix("~"),
              !locator.contains("\\"), !locator.contains("://"),
              !locator.lowercased().hasPrefix("file:"), !Self.hasDrivePrefix(locator) else { return false }
        let components = locator.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains(where: { $0 == "." || $0 == ".." }) else { return false }
        if locationType == .unknownLocation { return false }
        return true
    }

    private static func hasDrivePrefix(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return bytes.count >= 2 && ((65...90).contains(bytes[0]) || (97...122).contains(bytes[0])) && bytes[1] == 58
    }

    public var grantsAccess: Bool { false }
}
