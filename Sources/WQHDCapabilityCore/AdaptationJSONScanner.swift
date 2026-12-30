import Foundation
import Crypto

public struct AdaptationJSONByteRange: Sendable, Equatable, Hashable {
    public let lowerBound: Int
    public let upperBound: Int
    public init(lowerBound: Int, upperBound: Int) throws {
        guard lowerBound >= 0, upperBound >= lowerBound else { throw AdaptationJSONScannerError.invalidSpan }
        self.lowerBound = lowerBound; self.upperBound = upperBound
    }
    public var count: Int { upperBound - lowerBound }
}

public struct AdaptationJSONSourceIdentity: Sendable, Equatable, Hashable {
    public let byteCount: Int
    public let sha256: String
    public let profileID: String
    public let profileVersion: String
    public init(data: Data, profileID: String = "json.strict", profileVersion: String = "1") {
        self.byteCount = data.count
        self.sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        self.profileID = profileID
        self.profileVersion = profileVersion
    }
    public func matches(_ data: Data) -> Bool {
        byteCount == data.count && sha256 == Self.digest(data)
    }
    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public enum AdaptationJSONNodeKind: String, Sendable, Equatable {
    case object, array, string, number, boolean, null
}
public struct AdaptationJSONRawNode: Sendable, Equatable {
    public let id: Int
    public let kind: AdaptationJSONNodeKind
    public let span: AdaptationJSONByteRange
    public let pointer: String
    public let numberLexeme: String?
    public let childIDs: [Int]
    public init(id: Int, kind: AdaptationJSONNodeKind, span: AdaptationJSONByteRange,
                pointer: String, numberLexeme: String? = nil, childIDs: [Int] = []) {
        self.id = id; self.kind = kind; self.span = span; self.pointer = pointer
        self.numberLexeme = numberLexeme; self.childIDs = childIDs
    }
}
public struct AdaptationJSONRawMember: Sendable, Equatable {
    public let parentObjectID: Int
    public let decodedName: String
    public let keySpan: AdaptationJSONByteRange
    public let valueNodeID: Int
    public let memberSpan: AdaptationJSONByteRange
    public let pointer: String
}
public struct AdaptationJSONRawSyntaxTree: Sendable, Equatable {
    public let source: AdaptationJSONSourceIdentity
    public let nodes: [AdaptationJSONRawNode]
    public let members: [AdaptationJSONRawMember]
    public let rootNodeID: Int
    public let semanticProjection: AdaptationJSONValue
    public func node(id: Int) -> AdaptationJSONRawNode? { nodes.first { $0.id == id } }
    public func numberLexeme(at pointer: String) -> String? {
        nodes.first { $0.pointer == pointer }?.numberLexeme
    }
}
public struct AdaptationJSONScanResult: Sendable, Equatable {
    public let tree: AdaptationJSONRawSyntaxTree
}
public enum AdaptationJSONScannerError: Error, Equatable {
    case emptyInput, invalidUTF8, byteOrderMark, malformedJSON, duplicateObjectKey
    case resourceLimit, invalidSpan, numberNotRepresentableInLegacyProjection
}
public struct AdaptationJSONScanner: Sendable {
    public let budget: AdaptationResourceBudget
    public init(budget: AdaptationResourceBudget) { self.budget = budget }
    public func scan(_ data: Data, profileID: String = "json.strict",
                     profileVersion: String = "1") throws -> AdaptationJSONScanResult {
        guard budget.isValid else { throw AdaptationEnvelopeParserError.invalidBudget }
        guard !data.isEmpty else { throw AdaptationJSONScannerError.emptyInput }
        guard data.count <= budget.maximumBytes else { throw AdaptationJSONScannerError.resourceLimit }
        guard String(data: data, encoding: .utf8) != nil else { throw AdaptationJSONScannerError.invalidUTF8 }
        let bytes = Array(data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { throw AdaptationJSONScannerError.byteOrderMark }
        var parser = Parser(bytes: bytes, budget: budget)
        let value = try parser.parse()
        let identity = AdaptationJSONSourceIdentity(data: data, profileID: profileID, profileVersion: profileVersion)
        let tree = AdaptationJSONRawSyntaxTree(source: identity, nodes: parser.nodes,
            members: parser.members, rootNodeID: 0, semanticProjection: value)
        return AdaptationJSONScanResult(tree: tree)
    }

    private struct Parser {
        let bytes: [UInt8]
        let budget: AdaptationResourceBudget
        var index = 0
        var nodes: [AdaptationJSONRawNode] = []
        var members: [AdaptationJSONRawMember] = []
        init(bytes: [UInt8], budget: AdaptationResourceBudget) { self.bytes = bytes; self.budget = budget }

        mutating func parse() throws -> AdaptationJSONValue {
            skipWhitespace()
            let value = try parseValue(depth: 0, pointer: "")
            skipWhitespace()
            guard index == bytes.count else { throw AdaptationJSONScannerError.malformedJSON }
            return value
        }
        mutating func parseValue(depth: Int, pointer: String) throws -> AdaptationJSONValue {
            guard depth <= budget.maximumDepth, nodes.count < budget.maximumNodes, index < bytes.count else {
                throw AdaptationJSONScannerError.resourceLimit
            }
            skipWhitespace()
            let start = index
            let id = nodes.count
            nodes.append(AdaptationJSONRawNode(id: id, kind: .null,
                span: try AdaptationJSONByteRange(lowerBound: start, upperBound: start), pointer: pointer))
            let value: AdaptationJSONValue
            let kind: AdaptationJSONNodeKind
            var children: [Int] = []
            var lexeme: String?
            switch bytes[index] {
            case 123:
                kind = .object; index += 1; skipWhitespace()
                var object: [String: AdaptationJSONValue] = [:]
                if !take(125) {
                    while true {
                        guard object.count < budget.maximumArrayItems else { throw AdaptationJSONScannerError.resourceLimit }
                        skipWhitespace()
                        let keyStart = index
                        let key = try parseString()
                        let keyEnd = index
                        guard object[key] == nil else { throw AdaptationJSONScannerError.duplicateObjectKey }
                        skipWhitespace(); guard take(58) else { throw AdaptationJSONScannerError.malformedJSON }
                        let memberValueStart = index
                        let childPointer = pointer + "/" + Self.escapePointer(key)
                        let childID = nodes.count
                        let child = try parseValue(depth: depth + 1, pointer: childPointer)
                        object[key] = child; children.append(childID)
                        let memberEnd = index
                        let member = AdaptationJSONRawMember(parentObjectID: id, decodedName: key,
                            keySpan: try AdaptationJSONByteRange(lowerBound: keyStart, upperBound: keyEnd),
                            valueNodeID: childID,
                            memberSpan: try AdaptationJSONByteRange(lowerBound: keyStart, upperBound: memberEnd),
                            pointer: pointer + "/" + Self.escapePointer(key))
                        members.append(member)
                        _ = memberValueStart
                        skipWhitespace()
                        if take(125) { break }
                        guard take(44) else { throw AdaptationJSONScannerError.malformedJSON }
                    }
                }
                value = .object(object)
            case 91:
                kind = .array; index += 1; skipWhitespace()
                var array: [AdaptationJSONValue] = []
                if !take(93) {
                    while true {
                        guard array.count < budget.maximumArrayItems else { throw AdaptationJSONScannerError.resourceLimit }
                        let childPointer = pointer + "/" + String(array.count)
                        let childID = nodes.count
                        let child = try parseValue(depth: depth + 1, pointer: childPointer)
                        children.append(childID); array.append(child); skipWhitespace()
                        if take(93) { break }
                        guard take(44) else { throw AdaptationJSONScannerError.malformedJSON }
                    }
                }
                value = .array(array)
            case 34:
                kind = .string; value = .string(try parseString())
            case 116: kind = .boolean; try literal("true"); value = .bool(true)
            case 102: kind = .boolean; try literal("false"); value = .bool(false)
            case 110: kind = .null; try literal("null"); value = .null
            case 45, 48...57:
                kind = .number
                let token = try parseNumber()
                lexeme = token
                guard let number = Double(token), number.isFinite else {
                    throw AdaptationJSONScannerError.numberNotRepresentableInLegacyProjection
                }
                value = .number(number)
            default: throw AdaptationJSONScannerError.malformedJSON
            }
            let node = AdaptationJSONRawNode(id: id, kind: kind,
                span: try AdaptationJSONByteRange(lowerBound: start, upperBound: index),
                pointer: pointer, numberLexeme: lexeme, childIDs: children)
            nodes[id] = node
            return value
        }
        mutating func parseString() throws -> String {
            let start = index
            guard take(34) else { throw AdaptationJSONScannerError.malformedJSON }
            while index < bytes.count {
                let b = bytes[index]; index += 1
                if b == 34 {
                    let data = Data(bytes[start..<index])
                    guard let value = try? JSONDecoder().decode(String.self, from: data),
                          value.utf8.count <= budget.maximumStringBytes else { throw AdaptationJSONScannerError.resourceLimit }
                    return value
                }
                if b < 0x20 { throw AdaptationJSONScannerError.malformedJSON }
                if b == 92 {
                    guard index < bytes.count else { throw AdaptationJSONScannerError.malformedJSON }
                    let e = bytes[index]; index += 1
                    if e == 117 {
                        for _ in 0..<4 {
                            guard index < bytes.count, Self.isHex(bytes[index]) else { throw AdaptationJSONScannerError.malformedJSON }
                            index += 1
                        }
                    } else if ![34,92,47,98,102,110,114,116].contains(e) {
                        throw AdaptationJSONScannerError.malformedJSON
                    }
                }
            }
            throw AdaptationJSONScannerError.malformedJSON
        }
        mutating func parseNumber() throws -> String {
            let start = index
            _ = take(45)
            if take(48) {
                if index < bytes.count, (48...57).contains(bytes[index]) { throw AdaptationJSONScannerError.malformedJSON }
            } else {
                guard index < bytes.count, (49...57).contains(bytes[index]) else { throw AdaptationJSONScannerError.malformedJSON }
                while index < bytes.count, (48...57).contains(bytes[index]) { index += 1 }
            }
            if take(46) {
                guard index < bytes.count, (48...57).contains(bytes[index]) else { throw AdaptationJSONScannerError.malformedJSON }
                while index < bytes.count, (48...57).contains(bytes[index]) { index += 1 }
            }
            if index < bytes.count && (bytes[index] == 101 || bytes[index] == 69) {
                index += 1
                if index < bytes.count && (bytes[index] == 43 || bytes[index] == 45) { index += 1 }
                guard index < bytes.count, (48...57).contains(bytes[index]) else { throw AdaptationJSONScannerError.malformedJSON }
                while index < bytes.count, (48...57).contains(bytes[index]) { index += 1 }
            }
            guard index - start <= budget.maximumBytes else { throw AdaptationJSONScannerError.resourceLimit }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }
        mutating func literal(_ text: String) throws {
            let expected = Array(text.utf8)
            guard index + expected.count <= bytes.count,
                  Array(bytes[index..<(index + expected.count)]) == expected else {
                throw AdaptationJSONScannerError.malformedJSON
            }
            index += expected.count
        }
        mutating func skipWhitespace() { while index < bytes.count && [9,10,13,32].contains(bytes[index]) { index += 1 } }
        mutating func take(_ byte: UInt8) -> Bool {
            guard index < bytes.count, bytes[index] == byte else { return false }
            index += 1; return true
        }
        static func isHex(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte) }
        static func escapePointer(_ value: String) -> String { value.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1") }
    }
}

public enum AdaptationJSONExactIntegerResult: Sendable, Equatable {
    case integer(Int64), notInteger, outOfRange, invalid
}
public enum AdaptationJSONExactIntegerParser {
    public static func int64(_ lexeme: String) -> AdaptationJSONExactIntegerResult {
        let bytes = Array(lexeme.utf8)
        guard !bytes.isEmpty else { return .invalid }
        var i = 0; var negative = false
        if bytes[i] == 45 { negative = true; i += 1 }
        guard i < bytes.count else { return .invalid }
        let integerStart = i
        if bytes[i] == 48 { i += 1 }
        else if (49...57).contains(bytes[i]) { while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 } }
        else { return .invalid }
        var digits = Array(bytes[integerStart..<i])
        var fractionCount = 0
        if i < bytes.count && bytes[i] == 46 {
            i += 1; let start = i
            while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 }
            guard i > start else { return .invalid }
            digits += bytes[start..<i]; fractionCount = i - start
        }
        var exponent = 0
        if i < bytes.count && (bytes[i] == 101 || bytes[i] == 69) {
            i += 1; var expNegative = false
            if i < bytes.count && (bytes[i] == 43 || bytes[i] == 45) { expNegative = bytes[i] == 45; i += 1 }
            let start = i
            while i < bytes.count && (48...57).contains(bytes[i]) {
                let d = Int(bytes[i] - 48)
                exponent = min(1_000_000, exponent * 10 + d); i += 1
            }
            guard i > start else { return .invalid }
            if expNegative { exponent = -exponent }
        }
        guard i == bytes.count else { return .invalid }
        var shift = exponent - fractionCount
        if digits.allSatisfy({ $0 == 48 }) { return .integer(0) }
        var leadingZeroCount = 0
        while leadingZeroCount < digits.count - 1 && digits[leadingZeroCount] == 48 {
            leadingZeroCount += 1
        }
        if leadingZeroCount > 0 { digits = Array(digits.dropFirst(leadingZeroCount)) }
        if shift < 0 {
            let remove = -shift
            guard remove < digits.count else { return .notInteger }
            for b in digits.suffix(remove) where b != 48 { return .notInteger }
            digits.removeLast(remove); shift = 0
        }
        while digits.last == 48 && digits.count > 1 && shift < 0 { digits.removeLast() }
        let significantCount = digits.count + max(0, shift)
        if significantCount > 19 { return .outOfRange }
        let limit: UInt64 = negative ? 9_223_372_036_854_775_808 : 9_223_372_036_854_775_807
        var value: UInt64 = 0
        for b in digits {
            let d = UInt64(b - 48)
            if value > (limit - d) / 10 { return .outOfRange }
            value = value * 10 + d
        }
        if shift > 0 {
            for _ in 0..<shift {
                if value > limit / 10 { return .outOfRange }
                value *= 10
            }
        }
        if negative {
            if value == 9_223_372_036_854_775_808 { return .integer(Int64.min) }
            return .integer(-Int64(value))
        }
        return .integer(Int64(value))
    }

    public static func uint64(_ lexeme: String) -> AdaptationJSONUInt64Result {
        let bytes = Array(lexeme.utf8)
        guard !bytes.isEmpty else { return .invalid }
        var i = 0
        var negative = false
        if bytes[i] == 45 { negative = true; i += 1 }
        guard i < bytes.count else { return .invalid }
        let start = i
        if bytes[i] == 48 { i += 1 }
        else if (49...57).contains(bytes[i]) { while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 } }
        else { return .invalid }
        var digits = Array(bytes[start..<i])
        var fraction = 0
        if i < bytes.count && bytes[i] == 46 {
            i += 1; let f = i
            while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 }
            guard i > f else { return .invalid }
            digits += bytes[f..<i]; fraction = i - f
        }
        var exponent = 0
        if i < bytes.count && (bytes[i] == 101 || bytes[i] == 69) {
            i += 1; var expNegative = false
            if i < bytes.count && (bytes[i] == 43 || bytes[i] == 45) { expNegative = bytes[i] == 45; i += 1 }
            let e = i
            while i < bytes.count && (48...57).contains(bytes[i]) {
                exponent = min(1_000_000, exponent * 10 + Int(bytes[i] - 48)); i += 1
            }
            guard i > e else { return .invalid }
            if expNegative { exponent = -exponent }
        }
        guard i == bytes.count else { return .invalid }
        var shift = exponent - fraction
        if digits.allSatisfy({ $0 == 48 }) { return .value(0) }
        var leading = 0
        while leading < digits.count - 1 && digits[leading] == 48 { leading += 1 }
        if leading > 0 { digits = Array(digits.dropFirst(leading)) }
        if shift < 0 {
            let remove = -shift
            guard remove < digits.count else { return .notInteger }
            for digit in digits.suffix(remove) where digit != 48 { return .notInteger }
            digits.removeLast(remove); shift = 0
        }
        if digits.count + max(0, shift) > 20 { return .outOfRange }
        var value: UInt64 = 0
        for digit in digits {
            let d = UInt64(digit - 48)
            if value > (UInt64.max - d) / 10 { return .outOfRange }
            value = value * 10 + d
        }
        if shift > 0 {
            for _ in 0..<shift {
                if value > UInt64.max / 10 { return .outOfRange }
                value *= 10
            }
        }
        if negative && value != 0 { return .outOfRange }
        return .value(value)
    }
}
public enum AdaptationJSONUInt64Result: Sendable, Equatable {
    case value(UInt64), notInteger, outOfRange, invalid
}

public struct AdaptationJSONUnknownField: Sendable, Equatable {
    public let pointer: String
    public let rawMemberBytes: Data
}
public struct AdaptationJSONSchemaFieldRegistry: Sendable {
    private let knownPaths: Set<String>
    private let opaquePaths: Set<String>
    public init(knownJSONPointers: Set<String>, opaqueJSONPointers: Set<String> = []) {
        self.knownPaths = knownJSONPointers
        self.opaquePaths = opaqueJSONPointers
    }
    public func isKnown(pointer: String) -> Bool { knownPaths.contains(pointer) }
    public func unknownInventory(in tree: AdaptationJSONRawSyntaxTree, data: Data) throws -> [AdaptationJSONUnknownField] {
        guard tree.source.matches(data) else { throw AdaptationJSONScannerError.invalidSpan }
        let opaqueMembers = tree.members.filter { opaquePaths.contains($0.pointer) }
        let opaqueRoots = opaqueMembers.map(\.pointer)
        let members = tree.members.filter { member in
            !knownPaths.contains(member.pointer) &&
            !opaqueRoots.contains(where: { member.pointer != $0 && member.pointer.hasPrefix($0 + "/") })
        }
        return try members.map { member in
            guard member.memberSpan.upperBound <= data.count else { throw AdaptationJSONScannerError.invalidSpan }
            return AdaptationJSONUnknownField(pointer: member.pointer,
                rawMemberBytes: data.subdata(in: member.memberSpan.lowerBound..<member.memberSpan.upperBound))
        }.sorted { $0.pointer < $1.pointer }
    }
}
public struct AdaptationJSONCandidateWriter: Sendable {
    public init() {}
    public func write(_ data: Data, tree: AdaptationJSONRawSyntaxTree,
                      replacements: [String: Data],
                      registry: AdaptationJSONSchemaFieldRegistry) throws -> Data {
        guard tree.source.matches(data) else { throw AdaptationJSONScannerError.invalidSpan }
        let membersByPointer = Dictionary(uniqueKeysWithValues: tree.members.map { ($0.pointer, $0) })
        var edits: [(Range<Int>, Data)] = []
        for (pointer, replacement) in replacements {
            guard registry.isKnown(pointer: pointer), let member = membersByPointer[pointer],
                  let node = tree.node(id: member.valueNodeID),
                  node.span.upperBound <= data.count else { throw AdaptationJSONScannerError.invalidSpan }
            edits.append((node.span.lowerBound..<node.span.upperBound, replacement))
        }
        edits.sort { $0.0.lowerBound < $1.0.lowerBound }
        for pair in zip(edits, edits.dropFirst()) where pair.0.0.upperBound > pair.1.0.lowerBound {
            throw AdaptationJSONScannerError.invalidSpan
        }
        var result = data
        for (range, replacement) in edits.reversed() {
            result.replaceSubrange(range, with: replacement)
        }
        return result
    }
    public func preserveOriginal(_ data: Data, tree: AdaptationJSONRawSyntaxTree) throws -> Data {
        guard tree.source.matches(data) else { throw AdaptationJSONScannerError.invalidSpan }
        return data
    }
}
public struct AdaptationJSONRoundTripResult: Sendable, Equatable {
    public let candidate: Data
    public let candidateTree: AdaptationJSONRawSyntaxTree
    public let unknownFields: [AdaptationJSONUnknownField]
}
public struct AdaptationJSONRoundTripPipeline: Sendable {
    public let scanner: AdaptationJSONScanner
    public init(scanner: AdaptationJSONScanner) { self.scanner = scanner }
    public func verify(_ data: Data, replacements: [String: Data] = [:],
                       registry: AdaptationJSONSchemaFieldRegistry) throws -> AdaptationJSONRoundTripResult {
        let original = try scanner.scan(data).tree
        let originalUnknown = try registry.unknownInventory(in: original, data: data)
        let candidate = try AdaptationJSONCandidateWriter().write(data, tree: original,
            replacements: replacements, registry: registry)
        let reparsed = try scanner.scan(candidate).tree
        let candidateUnknown = try registry.unknownInventory(in: reparsed, data: candidate)
        guard originalUnknown == candidateUnknown else { throw AdaptationJSONScannerError.invalidSpan }
        return AdaptationJSONRoundTripResult(candidate: candidate, candidateTree: reparsed,
            unknownFields: candidateUnknown)
    }
    public func verifyUnchanged(_ data: Data) throws -> AdaptationJSONScanResult {
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: [])
        let result = try verify(data, registry: registry)
        return AdaptationJSONScanResult(tree: result.candidateTree)
    }
}
