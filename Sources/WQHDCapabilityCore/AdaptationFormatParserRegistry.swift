import Foundation
import CoreFoundation

public struct AdaptationFormatParserRegistration: Sendable, Equatable {
    public let profileID: String
    public let supportedVersions: Set<String>
    public let containers: Set<String>
    public let supportedSchemaVersions: Set<String>
    public let supportedProfileRevisions: Set<Int>
    public let encodings: Set<String>
    public init(profileID: String, supportedVersions: Set<String>, containers: Set<String>,
                supportedSchemaVersions: Set<String> = [], supportedProfileRevisions: Set<Int> = [],
                encodings: Set<String> = []) {
        self.profileID = profileID
        self.supportedVersions = supportedVersions
        self.containers = Set(containers.map { $0.uppercased() })
        self.supportedSchemaVersions = supportedSchemaVersions
        self.supportedProfileRevisions = supportedProfileRevisions
        self.encodings = Set(encodings.map { Self.canonicalEncoding($0) })
    }

    static func canonicalEncoding(_ value: String) -> String {
        switch value.uppercased() {
        case "UTF8": return "UTF-8"
        case "UTF16": return "UTF-16"
        default: return value.uppercased()
        }
    }
}

public enum AdaptationFormatSampleError: Error, Equatable {
    case unknownProfile, duplicateProfile, unsupportedVersion, unsupportedRevision, unsupportedSchemaVersion, unsupportedContainer, invalidBudget
    case tooLarge, malformedSample, resourceLimit, unknownEncoding, encryptedOrCompressed, unsupportedPolicy
    case unknownCompressionEvidence, compressionMismatch
}

public struct AdaptationFormatSampleResult: Codable, Hashable, Sendable, Equatable {
    public let value: AdaptationJSONValue
    public let rawBytes: Data
    public let readOnly: Bool
    public let unknownFieldPolicy: String
    public let verificationState: AdaptationFormatVerificationState
    public let roundTripState: AdaptationRoundTripVerificationState
    public let sourceIdentity: AdaptationJSONSourceIdentity?

    public init(value: AdaptationJSONValue, rawBytes: Data, readOnly: Bool,
                unknownFieldPolicy: String,
                verificationState: AdaptationFormatVerificationState = .unknown,
                roundTripState: AdaptationRoundTripVerificationState = .notTested,
                sourceIdentity: AdaptationJSONSourceIdentity? = nil) {
        self.value = value
        self.rawBytes = rawBytes
        self.readOnly = readOnly
        self.unknownFieldPolicy = unknownFieldPolicy
        self.verificationState = verificationState
        self.roundTripState = roundTripState
        self.sourceIdentity = sourceIdentity
    }

    private enum CodingKeys: String, CodingKey {
        case value, rawBytes, readOnly, unknownFieldPolicy, verificationState, roundTripState, sourceIdentity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            value: try c.decode(AdaptationJSONValue.self, forKey: .value),
            rawBytes: try c.decode(Data.self, forKey: .rawBytes),
            readOnly: try c.decode(Bool.self, forKey: .readOnly),
            unknownFieldPolicy: try c.decode(String.self, forKey: .unknownFieldPolicy),
            verificationState: try c.decodeIfPresent(AdaptationFormatVerificationState.self, forKey: .verificationState) ?? .unknown,
            roundTripState: try c.decodeIfPresent(AdaptationRoundTripVerificationState.self, forKey: .roundTripState) ?? .notTested,
            sourceIdentity: try c.decodeIfPresent(AdaptationJSONSourceIdentity.self, forKey: .sourceIdentity)
        )
    }
}

public struct AdaptationFormatSampleParseResult: Sendable, Equatable {
    public let sample: AdaptationFormatSampleResult
    public let rawSyntaxTree: AdaptationJSONRawSyntaxTree?
}
public struct AdaptationFormatParserRegistry: Sendable {
    private let registrations: [String: AdaptationFormatParserRegistration]
    private let duplicateProfileIDs: Set<String>
    public init(registrations: [AdaptationFormatParserRegistration]) {
        let grouped = Dictionary(grouping: registrations, by: \.profileID)
        self.duplicateProfileIDs = Set(grouped.filter { $0.value.count != 1 }.keys)
        self.registrations = Dictionary(grouped.compactMap { key, values in
            values.count == 1 ? values.first.map { (key, $0) } : nil
        }, uniquingKeysWith: { first, _ in first })
    }

    public func validateCompatibility(_ profile: AdaptationDataFormatProfile) -> AdaptationValidationResult {
        guard !duplicateProfileIDs.contains(profile.parserProfileID),
              let registration = registrations[profile.parserProfileID],
              !registration.profileID.isEmpty, !registration.supportedVersions.isEmpty,
              !registration.supportedProfileRevisions.isEmpty, !registration.supportedSchemaVersions.isEmpty,
              !registration.containers.isEmpty, !registration.encodings.isEmpty else {
            return .init(status: .unknown,
                         issues: [.init(code: "WQADP-FMT-002", status: .unknown, path: profile.formatID)])
        }
        let descriptor = AdaptationFormatProfileCompatibilityDescriptor(
            parserProfileID: registration.profileID,
            supportedParserProfileVersions: registration.supportedVersions,
            supportedProfileRevisions: registration.supportedProfileRevisions,
            schemaVersions: registration.supportedSchemaVersions,
            containers: registration.containers,
            encodings: registration.encodings)
        return AdaptationFormatProfileCompatibilityValidator().validate(profile, against: descriptor)
    }

    public func parse(_ data: Data, profile: AdaptationDataFormatProfile,
                      budget: AdaptationResourceBudget,
                      compressionInspector: AdaptationCompressionEvidenceInspector? = nil) throws -> AdaptationFormatSampleResult {
        try parseDetailed(data, profile: profile, budget: budget,
                          compressionInspector: compressionInspector).sample
    }
    public func parseDetailed(_ data: Data, profile: AdaptationDataFormatProfile,
                      budget: AdaptationResourceBudget,
                      compressionInspector: AdaptationCompressionEvidenceInspector? = nil) throws -> AdaptationFormatSampleParseResult {
        guard budget.isValid else { throw AdaptationFormatSampleError.invalidBudget }
        guard !duplicateProfileIDs.contains(profile.parserProfileID) else {
            throw AdaptationFormatSampleError.duplicateProfile
        }
        guard let registration = registrations[profile.parserProfileID],
              !registration.profileID.isEmpty, !registration.supportedVersions.isEmpty,
              !registration.supportedProfileRevisions.isEmpty, !registration.supportedSchemaVersions.isEmpty,
              !registration.containers.isEmpty, !registration.encodings.isEmpty else {
            throw AdaptationFormatSampleError.unknownProfile
        }
        guard registration.supportedVersions.contains(profile.parserProfileVersion) else {
            throw AdaptationFormatSampleError.unsupportedVersion
        }
        guard registration.supportedProfileRevisions.contains(profile.revision) else {
            throw AdaptationFormatSampleError.unsupportedRevision
        }
        guard registration.supportedSchemaVersions.contains(profile.schemaVersion) else {
            throw AdaptationFormatSampleError.unsupportedSchemaVersion
        }
        let container = profile.containerFormat.uppercased()
        guard registration.containers.contains(container) else {
            throw AdaptationFormatSampleError.unsupportedContainer
        }
        guard registration.encodings.contains(AdaptationFormatParserRegistration.canonicalEncoding(profile.encoding)) else {
            throw AdaptationFormatSampleError.unknownEncoding
        }
        guard data.count <= budget.maximumBytes,
              profile.maximumLength.map({ data.count <= $0 }) ?? true else {
            throw AdaptationFormatSampleError.tooLarge
        }
        guard profile.duplicateKeyPolicy == "REJECT", profile.truncationPolicy == "REJECT",
              ["PRESERVE_READ_ONLY", "REJECT"].contains(profile.unknownFieldPolicy) else {
            throw AdaptationFormatSampleError.unsupportedPolicy
        }
        guard profile.encryptionState == "NONE" else {
            throw AdaptationFormatSampleError.encryptedOrCompressed
        }
        guard let compressionInspector else {
            throw AdaptationFormatSampleError.unknownCompressionEvidence
        }
        let compression = compressionInspector.inspect(data, container: container)
        guard let compressionMatches = compressionInspector.matchesDeclaredState(profile.compressionState,
                                                                                  inspection: compression) else {
            throw AdaptationFormatSampleError.unknownCompressionEvidence
        }
        guard compressionMatches else { throw AdaptationFormatSampleError.compressionMismatch }
        guard profile.compressionState == "NONE" else {
            // Detection is not decompression support. Compressed content remains read-only unsupported.
            throw AdaptationFormatSampleError.encryptedOrCompressed
        }
        let value: AdaptationJSONValue
        var rawSyntaxTree: AdaptationJSONRawSyntaxTree?
        switch container {
        case "JSON":
            guard profile.encoding.uppercased() == "UTF-8" || profile.encoding.uppercased() == "UTF8" else {
                throw AdaptationFormatSampleError.unknownEncoding
            }
            do {
                let scanned = try AdaptationJSONScanner(budget: budget).scan(data,
                    profileID: profile.parserProfileID, profileVersion: profile.parserProfileVersion,
                    formatID: profile.formatID, schemaVersion: profile.schemaVersion,
                    profileRevision: profile.revision)
                rawSyntaxTree = scanned.tree
                value = scanned.tree.semanticProjection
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
        let sample = AdaptationFormatSampleResult(value: value, rawBytes: data,
            readOnly: true, unknownFieldPolicy: profile.unknownFieldPolicy,
            sourceIdentity: rawSyntaxTree?.source)
        return AdaptationFormatSampleParseResult(sample: sample, rawSyntaxTree: rawSyntaxTree)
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
