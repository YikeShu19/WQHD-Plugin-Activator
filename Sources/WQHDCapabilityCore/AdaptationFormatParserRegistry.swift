import Foundation
import CoreFoundation

public struct AdaptationFormatParserRegistration: Sendable, Equatable {
    public let profileID: String
    public let supportedVersions: Set<String>
    public let containers: Set<String>
    public init(profileID: String, supportedVersions: Set<String>, containers: Set<String>) {
        self.profileID = profileID
        self.supportedVersions = supportedVersions
        self.containers = Set(containers.map { $0.uppercased() })
    }
}

public enum AdaptationFormatSampleError: Error, Equatable {
    case unknownProfile, unsupportedVersion, unsupportedContainer, invalidBudget
    case tooLarge, malformedSample, resourceLimit, unknownEncoding, encryptedOrCompressed
}

public struct AdaptationFormatSampleResult: Codable, Hashable, Sendable, Equatable {
    public let value: AdaptationJSONValue
    public let rawBytes: Data
    public let readOnly: Bool
    public let unknownFieldPolicy: String
}

public struct AdaptationFormatParserRegistry: Sendable {
    private let registrations: [String: AdaptationFormatParserRegistration]
    public init(registrations: [AdaptationFormatParserRegistration]) {
        self.registrations = Dictionary(registrations.map { ($0.profileID, $0) },
                                        uniquingKeysWith: { first, _ in first })
    }

    public func parse(_ data: Data, profile: AdaptationDataFormatProfile,
                      budget: AdaptationResourceBudget) throws -> AdaptationFormatSampleResult {
        guard budget.isValid else { throw AdaptationFormatSampleError.invalidBudget }
        guard let registration = registrations[profile.parserProfileID] else {
            throw AdaptationFormatSampleError.unknownProfile
        }
        guard registration.supportedVersions.contains(profile.parserProfileVersion) else {
            throw AdaptationFormatSampleError.unsupportedVersion
        }
        let container = profile.containerFormat.uppercased()
        guard registration.containers.contains(container) else {
            throw AdaptationFormatSampleError.unsupportedContainer
        }
        guard data.count <= budget.maximumBytes,
              profile.maximumLength.map({ data.count <= $0 }) ?? true else {
            throw AdaptationFormatSampleError.tooLarge
        }
        guard profile.compressionState == "NONE", profile.encryptionState == "NONE" else {
            throw AdaptationFormatSampleError.encryptedOrCompressed
        }
        let value: AdaptationJSONValue
        switch container {
        case "JSON":
            guard profile.encoding.uppercased() == "UTF-8" || profile.encoding.uppercased() == "UTF8" else {
                throw AdaptationFormatSampleError.unknownEncoding
            }
            do {
                value = try AdaptationPackageEnvelopeParser(budget: budget).parse(data).root
            } catch {
                throw AdaptationFormatSampleError.malformedSample
            }
        case "PLIST":
            guard profile.encoding.uppercased() == "BINARY" || profile.encoding.uppercased() == "UTF-8" ||
                    profile.encoding.uppercased() == "UTF8" else { throw AdaptationFormatSampleError.unknownEncoding }
            do {
                let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                guard let converted = Self.convert(object, depth: 0, budget: budget) else {
                    throw AdaptationFormatSampleError.malformedSample
                }
                value = converted
            } catch let error as AdaptationFormatSampleError { throw error }
            catch { throw AdaptationFormatSampleError.malformedSample }
        default: throw AdaptationFormatSampleError.unsupportedContainer
        }
        var nodes = 0
        guard Self.withinBudget(value, depth: 0, budget: budget, nodes: &nodes),
              profile.maximumDepth.map({ Self.depth(value) <= $0 }) ?? true,
              profile.maximumEntries.map({ nodes <= $0 }) ?? true else {
            throw AdaptationFormatSampleError.resourceLimit
        }
        return AdaptationFormatSampleResult(value: value, rawBytes: data,
            readOnly: true,
            unknownFieldPolicy: profile.unknownFieldPolicy)
    }

    private static func convert(_ value: Any, depth: Int, budget: AdaptationResourceBudget) -> AdaptationJSONValue? {
        guard depth <= budget.maximumDepth else { return nil }
        if let value = value as? String { return value.utf8.count <= budget.maximumStringBytes ? .string(value) : nil }
        if let value = value as? NSNumber {
            if CFGetTypeID(value) == CFBooleanGetTypeID() { return .bool(value.boolValue) }
            let number = value.doubleValue
            return number.isFinite ? .number(number) : nil
        }
        if value is NSNull { return .null }
        if let values = value as? [Any] {
            guard values.count <= budget.maximumArrayItems else { return nil }
            let converted = values.compactMap { convert($0, depth: depth + 1, budget: budget) }
            return converted.count == values.count ? .array(converted) : nil
        }
        if let values = value as? [String: Any] {
            guard values.count <= budget.maximumArrayItems else { return nil }
            var converted: [String: AdaptationJSONValue] = [:]
            for (key, item) in values {
                guard key.utf8.count <= budget.maximumStringBytes,
                      let child = convert(item, depth: depth + 1, budget: budget) else { return nil }
                converted[key] = child
            }
            return .object(converted)
        }
        return nil
    }
    private static func withinBudget(_ value: AdaptationJSONValue, depth: Int,
                                     budget: AdaptationResourceBudget, nodes: inout Int) -> Bool {
        nodes += 1
        guard nodes <= budget.maximumNodes, depth <= budget.maximumDepth else { return false }
        switch value {
        case .string(let s): return s.utf8.count <= budget.maximumStringBytes
        case .array(let values):
            guard values.count <= budget.maximumArrayItems else { return false }
            for item in values where !withinBudget(item, depth: depth + 1, budget: budget, nodes: &nodes) { return false }
            return true
        case .object(let values):
            guard values.count <= budget.maximumArrayItems else { return false }
            for (key, item) in values {
                guard key.utf8.count <= budget.maximumStringBytes,
                      withinBudget(item, depth: depth + 1, budget: budget, nodes: &nodes) else { return false }
            }
            return true
        case .number(let n): return n.isFinite
        case .bool, .null: return true
        }
    }
    private static func depth(_ value: AdaptationJSONValue) -> Int {
        switch value {
        case .array(let values): return 1 + (values.map(depth).max() ?? 0)
        case .object(let values): return 1 + (values.values.map(depth).max() ?? 0)
        default: return 0
        }
    }
}
