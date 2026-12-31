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

public struct AdaptationJSONSourceIdentity: Codable, Sendable, Equatable, Hashable {
    public let byteCount: Int
    public let sha256: String
    public let profileID: String
    public let profileVersion: String
    public let formatID: String?
    public let schemaVersion: String?
    public let profileRevision: Int?
    public init(data: Data, profileID: String = "json.strict", profileVersion: String = "1",
                formatID: String? = nil, schemaVersion: String? = nil, profileRevision: Int? = nil) {
        self.byteCount = data.count
        self.sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        self.profileID = profileID; self.profileVersion = profileVersion
        self.formatID = formatID; self.schemaVersion = schemaVersion; self.profileRevision = profileRevision
    }
    public func matches(_ data: Data) -> Bool {
        byteCount == data.count && sha256 == Self.digest(data)
    }
    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public enum AdaptationJSONNodeKind: String, Sendable, Equatable, Hashable {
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
    public let colonSpan: AdaptationJSONByteRange
    public let valueSpan: AdaptationJSONByteRange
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
    private let nodeIDsByPointer: [String: Int]
    init(source: AdaptationJSONSourceIdentity, nodes: [AdaptationJSONRawNode],
         members: [AdaptationJSONRawMember], rootNodeID: Int,
         semanticProjection: AdaptationJSONValue) {
        self.source = source; self.nodes = nodes; self.members = members
        self.rootNodeID = rootNodeID; self.semanticProjection = semanticProjection
        self.nodeIDsByPointer = Dictionary(uniqueKeysWithValues: nodes.map { ($0.pointer, $0.id) })
    }
    public func node(id: Int) -> AdaptationJSONRawNode? {
        guard nodes.indices.contains(id), nodes[id].id == id else { return nil }
        return nodes[id]
    }
    public func numberLexeme(at pointer: String) -> String? {
        guard let id = nodeIDsByPointer[pointer] else { return nil }
        return node(id: id)?.numberLexeme
    }
    public func stableScalarIdentity(at pointer: String) -> String? {
        guard let id = nodeIDsByPointer[pointer], let node = node(id: id) else { return nil }
        switch node.kind {
        case .string:
            guard let value = stringValue(at: pointer), !value.isEmpty else { return nil }
            return "s:" + value.utf8.map { String(format: "%02x", $0) }.joined()
        case .number:
            guard let lexeme = node.numberLexeme else { return nil }
            return "n:" + lexeme
        default: return nil
        }
    }
    public func validateInvariants(data: Data) throws {
        guard source.matches(data), nodes.indices.contains(rootNodeID), rootNodeID == 0 else {
            throw AdaptationJSONScannerError.invalidSpan
        }
        for (index, node) in nodes.enumerated() {
            guard node.id == index, node.span.upperBound <= data.count,
                  node.childIDs.count == Set(node.childIDs).count else {
                throw AdaptationJSONScannerError.invalidSpan
            }
            for childID in node.childIDs {
                guard let child = self.node(id: childID),
                      child.span.lowerBound >= node.span.lowerBound,
                      child.span.upperBound <= node.span.upperBound else {
                    throw AdaptationJSONScannerError.invalidSpan
                }
            }
        }
        let membersByParent = Dictionary(grouping: members, by: \.parentObjectID)
        for (parentID, siblings) in membersByParent {
            guard let parent = self.node(id: parentID), parent.kind == .object else {
                throw AdaptationJSONScannerError.invalidSpan
            }
            let ordered = siblings.sorted { $0.memberSpan.lowerBound < $1.memberSpan.lowerBound }
            let childIDs = Set(parent.childIDs)
            for (index, member) in ordered.enumerated() {
                guard let valueNode = self.node(id: member.valueNodeID),
                      childIDs.contains(member.valueNodeID),
                      member.memberSpan.lowerBound == member.keySpan.lowerBound,
                      member.keySpan.upperBound <= member.colonSpan.lowerBound,
                      member.colonSpan.count == 1,
                      member.colonSpan.upperBound <= member.valueSpan.lowerBound,
                      member.valueSpan == valueNode.span,
                      member.memberSpan.upperBound == valueNode.span.upperBound,
                      member.pointer == valueNode.pointer,
                      member.memberSpan.lowerBound >= parent.span.lowerBound,
                      member.memberSpan.upperBound <= parent.span.upperBound else {
                    throw AdaptationJSONScannerError.invalidSpan
                }
                if index > 0 && ordered[index - 1].memberSpan.upperBound > member.memberSpan.lowerBound {
                    throw AdaptationJSONScannerError.invalidSpan
                }
            }
            guard Set(ordered.map(\.valueNodeID)) == Set(parent.childIDs) else {
                throw AdaptationJSONScannerError.invalidSpan
            }
        }
        for node in nodes where node.kind == .number {
            guard let lexeme = node.numberLexeme,
                  String(decoding: data[node.span.lowerBound..<node.span.upperBound], as: UTF8.self) == lexeme else {
                throw AdaptationJSONScannerError.invalidSpan
            }
        }
    }
    public func stringValue(at pointer: String) -> String? {
        func resolve(_ value: AdaptationJSONValue, components: [Substring]) -> AdaptationJSONValue? {
            guard let first = components.first else { return value }
            let key = String(first).replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            switch value {
            case .object(let object): return object[key].flatMap { resolve($0, components: Array(components.dropFirst())) }
            case .array(let array):
                guard let index = Int(first), array.indices.contains(index) else { return nil }
                return resolve(array[index], components: Array(components.dropFirst()))
            default: return nil
            }
        }
        return resolve(semanticProjection, components: pointer.split(separator: "/", omittingEmptySubsequences: true))?.stringValue
    }
}
public struct AdaptationJSONScanResult: Sendable, Equatable {
    public let tree: AdaptationJSONRawSyntaxTree
}
public enum AdaptationJSONScannerError: Error, Equatable {
    case emptyInput, invalidUTF8, byteOrderMark, malformedJSON, duplicateObjectKey, digestMismatch
    case resourceLimit, invalidSpan, numberNotRepresentableInLegacyProjection
}
public struct AdaptationJSONScanner: Sendable {
    public let budget: AdaptationResourceBudget
    public init(budget: AdaptationResourceBudget) { self.budget = budget }
    public func scan(_ data: Data, profileID: String = "json.strict",
                     profileVersion: String = "1", formatID: String? = nil,
                     schemaVersion: String? = nil, profileRevision: Int? = nil) throws -> AdaptationJSONScanResult {
        guard budget.isValid else { throw AdaptationEnvelopeParserError.invalidBudget }
        guard !data.isEmpty else { throw AdaptationJSONScannerError.emptyInput }
        guard data.count <= budget.maximumBytes else { throw AdaptationJSONScannerError.resourceLimit }
        guard String(data: data, encoding: .utf8) != nil else { throw AdaptationJSONScannerError.invalidUTF8 }
        let bytes = Array(data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { throw AdaptationJSONScannerError.byteOrderMark }
        var parser = Parser(bytes: bytes, budget: budget)
        let value = try parser.parse()
        let identity = AdaptationJSONSourceIdentity(data: data, profileID: profileID, profileVersion: profileVersion,
            formatID: formatID, schemaVersion: schemaVersion, profileRevision: profileRevision)
        let tree = AdaptationJSONRawSyntaxTree(source: identity, nodes: parser.nodes,
            members: parser.members.sorted { $0.memberSpan.lowerBound < $1.memberSpan.lowerBound }, rootNodeID: 0, semanticProjection: value)
        return AdaptationJSONScanResult(tree: tree)
    }

    private struct Parser {
        let bytes: [UInt8]
        let budget: AdaptationResourceBudget
        var index = 0
        var nodes: [AdaptationJSONRawNode] = []
        var members: [AdaptationJSONRawMember] = []
        var objectMemberCount = 0
        var tokenCount = 0
        var workUnitCount = 0
        init(bytes: [UInt8], budget: AdaptationResourceBudget) { self.bytes = bytes; self.budget = budget }

        mutating func consumeToken() throws {
            guard tokenCount < budget.maximumTokens else { throw AdaptationJSONScannerError.resourceLimit }
            tokenCount += 1
        }
        mutating func consumeWorkUnit() throws {
            guard workUnitCount < budget.maximumWorkUnits else { throw AdaptationJSONScannerError.resourceLimit }
            workUnitCount += 1
        }
        mutating func registerObjectMember() throws {
            guard objectMemberCount < budget.maximumMembers else { throw AdaptationJSONScannerError.resourceLimit }
            try consumeWorkUnit()
            objectMemberCount += 1
        }
        mutating func registerArrayMember() throws { try consumeWorkUnit() }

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
            try consumeToken()
            try consumeWorkUnit()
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
                        guard object.count < budget.maximumArrayItems,
                              objectMemberCount < budget.maximumMembers else { throw AdaptationJSONScannerError.resourceLimit }
                        skipWhitespace()
                        let keyStart = index
                        let key = try parseString()
                        let keyEnd = index
                        try consumeToken()
                        try consumeWorkUnit()
                        guard object[key] == nil else { throw AdaptationJSONScannerError.duplicateObjectKey }
                        skipWhitespace()
                        let colonStart = index
                        guard take(58) else { throw AdaptationJSONScannerError.malformedJSON }
                        try registerObjectMember()
                        let childPointer = pointer + "/" + Self.escapePointer(key)
                        let childID = nodes.count
                        let child = try parseValue(depth: depth + 1, pointer: childPointer)
                        object[key] = child; children.append(childID)
                        let memberEnd = index
                        guard nodes.indices.contains(childID), nodes[childID].id == childID else {
                            throw AdaptationJSONScannerError.invalidSpan
                        }
                        let childNode = nodes[childID]
                        let member = AdaptationJSONRawMember(parentObjectID: id, decodedName: key,
                            keySpan: try AdaptationJSONByteRange(lowerBound: keyStart, upperBound: keyEnd),
                            colonSpan: try AdaptationJSONByteRange(lowerBound: colonStart, upperBound: colonStart + 1),
                            valueSpan: childNode.span, valueNodeID: childID,
                            memberSpan: try AdaptationJSONByteRange(lowerBound: keyStart, upperBound: memberEnd),
                            pointer: pointer + "/" + Self.escapePointer(key))
                        members.append(member)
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
                        try registerArrayMember()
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
                let exponentIndex = token.firstIndex(where: { $0 == "e" || $0 == "E" }) ?? token.endIndex
                let mantissa = token[..<exponentIndex]
                let hasNonzeroCoefficient = mantissa.utf8.contains(where: { (49...57).contains($0) })
                guard let number = Double(token), number.isFinite,
                      !(number == 0 && hasNonzeroCoefficient) else {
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
                        let first = try readHexCodeUnit()
                        if (0xD800...0xDBFF).contains(first) {
                            guard index + 2 <= bytes.count, bytes[index] == 92, bytes[index + 1] == 117 else {
                                throw AdaptationJSONScannerError.malformedJSON
                            }
                            index += 2
                            let second = try readHexCodeUnit()
                            guard (0xDC00...0xDFFF).contains(second) else { throw AdaptationJSONScannerError.malformedJSON }
                        } else if (0xDC00...0xDFFF).contains(first) {
                            throw AdaptationJSONScannerError.malformedJSON
                        }
                    } else if ![34,92,47,98,102,110,114,116].contains(e) {
                        throw AdaptationJSONScannerError.malformedJSON
                    }
                }
            }
            throw AdaptationJSONScannerError.malformedJSON
        }
        mutating func readHexCodeUnit() throws -> UInt16 {
            var value: UInt16 = 0
            for _ in 0..<4 {
                guard index < bytes.count, Self.isHex(bytes[index]) else { throw AdaptationJSONScannerError.malformedJSON }
                value = (value << 4) | UInt16(Self.hexValue(bytes[index]))
                index += 1
            }
            return value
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
        static func hexValue(_ byte: UInt8) -> UInt8 {
            if (48...57).contains(byte) { return byte - 48 }
            if (65...70).contains(byte) { return byte - 55 }
            return byte - 87
        }
        static func escapePointer(_ value: String) -> String { value.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1") }
    }
}

public enum AdaptationJSONExactIntegerResult: Sendable, Equatable {
    case integer(Int64), notInteger, outOfRange, invalid
}
public enum AdaptationJSONExactIntegerParser {
    private enum MagnitudeResult {
        case value(UInt64, negative: Bool)
        case notInteger
        case outOfRange
        case invalid
    }

    // Parses the original decimal lexeme without materializing a byte or digit array.
    // Time is O(n); auxiliary storage is O(1), independent of lexeme length.
    private static func magnitude(_ lexeme: String, limit: UInt64) -> MagnitudeResult {
        let bytes = lexeme.utf8
        let count = bytes.count
        guard count > 0 else { return .invalid }
        func byte(_ offset: Int) -> UInt8 {
            bytes[bytes.index(bytes.startIndex, offsetBy: offset)]
        }
        func isDigit(_ value: UInt8) -> Bool { value >= 48 && value <= 57 }

        var index = 0
        var negative = false
        if byte(index) == 45 { negative = true; index += 1 }
        guard index < count else { return .invalid }

        let integerStart = index
        if byte(index) == 48 {
            index += 1
            if index < count && isDigit(byte(index)) { return .invalid }
        } else if byte(index) >= 49 && byte(index) <= 57 {
            index += 1
            while index < count && isDigit(byte(index)) { index += 1 }
        } else {
            return .invalid
        }
        let integerCount = index - integerStart

        var fractionStart = index
        var fractionCount = 0
        if index < count && byte(index) == 46 {
            index += 1
            fractionStart = index
            while index < count && isDigit(byte(index)) { index += 1 }
            fractionCount = index - fractionStart
            guard fractionCount > 0 else { return .invalid }
        }

        var exponentNegative = false
        var exponentMagnitude = 0
        if index < count && (byte(index) == 101 || byte(index) == 69) {
            index += 1
            if index < count && (byte(index) == 43 || byte(index) == 45) {
                exponentNegative = byte(index) == 45
                index += 1
            }
            let exponentStart = index
            // Keep enough headroom to distinguish an exponent that exceeds
            // the coefficient length plus the largest supported integer width.
            // Saturate without overflowing while scanning arbitrarily long exponents.
            let cap = count > Int.max - 21 ? Int.max : count + 21
            while index < count && isDigit(byte(index)) {
                let digit = Int(byte(index) - 48)
                if exponentMagnitude < cap {
                    if exponentMagnitude > (cap - digit) / 10 {
                        exponentMagnitude = cap
                    } else {
                        exponentMagnitude = exponentMagnitude * 10 + digit
                    }
                }
                index += 1
            }
            guard index > exponentStart else { return .invalid }
        }
        guard index == count else { return .invalid }

        let totalDigits = integerCount + fractionCount
        func coefficientDigit(_ offset: Int) -> UInt8 {
            offset < integerCount
                ? byte(integerStart + offset)
                : byte(fractionStart + offset - integerCount)
        }

        var firstNonzero = totalDigits
        var lastNonzero = -1
        for offset in 0..<totalDigits {
            if coefficientDigit(offset) != 48 {
                if firstNonzero == totalDigits { firstNonzero = offset }
                lastNonzero = offset
            }
        }
        if lastNonzero < 0 { return .value(0, negative: false) }

        let shift: Int
        if exponentNegative {
            guard exponentMagnitude <= Int.max - fractionCount else { return .notInteger }
            shift = -(exponentMagnitude + fractionCount)
        } else {
            shift = exponentMagnitude - fractionCount
        }
        var digitEnd = totalDigits
        if shift < 0 {
            let removeCount = -shift
            let trailingZeroCount = totalDigits - 1 - lastNonzero
            guard removeCount <= trailingZeroCount else { return .notInteger }
            digitEnd -= removeCount
        }

        let appendedZeros = max(0, shift)
        let significantDigits = digitEnd - firstNonzero
        guard significantDigits <= Int.max - appendedZeros else { return .outOfRange }
        let resultDigitCount = significantDigits + appendedZeros
        let maximumDigits = limit == UInt64.max ? 20 : 19
        guard resultDigitCount <= maximumDigits else { return .outOfRange }

        var value: UInt64 = 0
        if firstNonzero < digitEnd {
            for offset in firstNonzero..<digitEnd {
                let digit = UInt64(coefficientDigit(offset) - 48)
                guard value <= (limit - digit) / 10 else { return .outOfRange }
                value = value * 10 + digit
            }
        }
        if appendedZeros > 0 {
            for _ in 0..<appendedZeros {
                guard value <= limit / 10 else { return .outOfRange }
                value *= 10
            }
        }
        return .value(value, negative: negative)
    }

    public static func int64(_ lexeme: String) -> AdaptationJSONExactIntegerResult {
        let limit: UInt64 = 9_223_372_036_854_775_807
        let negativeLimit = limit + 1
        switch magnitude(lexeme, limit: lexeme.first == "-" ? negativeLimit : limit) {
        case .value(let value, let negative):
            if negative {
                if value == negativeLimit { return .integer(Int64.min) }
                return .integer(-Int64(value))
            }
            return .integer(Int64(value))
        case .notInteger: return .notInteger
        case .outOfRange: return .outOfRange
        case .invalid: return .invalid
        }
    }

    public static func uint64(_ lexeme: String) -> AdaptationJSONUInt64Result {
        switch magnitude(lexeme, limit: UInt64.max) {
        case .value(let value, let negative):
            return negative && value != 0 ? .outOfRange : .value(value)
        case .notInteger: return .notInteger
        case .outOfRange: return .outOfRange
        case .invalid: return .invalid
        }
    }
}
public enum AdaptationJSONUInt64Result: Sendable, Equatable {
    case value(UInt64), notInteger, outOfRange, invalid
}

public struct AdaptationJSONSchemaProfileKey: Sendable, Equatable, Hashable {
    public let formatID: String
    public let parserProfileID: String
    public let parserProfileVersion: String
    public let schemaVersion: String
    public let profileRevision: Int
    public init(formatID: String, parserProfileID: String, parserProfileVersion: String,
                schemaVersion: String, profileRevision: Int) {
        self.formatID = formatID; self.parserProfileID = parserProfileID
        self.parserProfileVersion = parserProfileVersion; self.schemaVersion = schemaVersion
        self.profileRevision = profileRevision
    }
}
public enum AdaptationJSONArrayIdentityPolicy: Sendable, Equatable {
    case stableElementKey(memberName: String)
    case positionScoped
    case opaqueArray
}
public enum AdaptationJSONArrayIdentityResult: Sendable, Equatable {
    case stableKeys([String])
    case positions([String])
    case opaque
}
public struct AdaptationJSONUnknownField: Sendable, Equatable {
    public let pointer: String
    public let rawMemberBytes: Data
}
public struct AdaptationJSONSchemaFieldRegistry: Sendable {
    public let profileKey: AdaptationJSONSchemaProfileKey?
    private let knownPaths: Set<String>
    private let opaquePaths: Set<String>
    private let arrayPolicies: [String: AdaptationJSONArrayIdentityPolicy]
    private let knownValueKinds: [String: AdaptationJSONNodeKind]
    private let requiredPaths: Set<String>
    private let arrayElementKinds: [String: Set<AdaptationJSONNodeKind>]
    public init(knownJSONPointers: Set<String>, opaqueJSONPointers: Set<String> = [],
                profileKey: AdaptationJSONSchemaProfileKey? = nil,
                arrayPolicies: [String: AdaptationJSONArrayIdentityPolicy] = [:],
                knownValueKinds: [String: AdaptationJSONNodeKind] = [:],
                requiredJSONPointers: Set<String> = [],
                arrayElementKinds: [String: Set<AdaptationJSONNodeKind>] = [:]) {
        self.knownPaths = knownJSONPointers; self.opaquePaths = opaqueJSONPointers
        self.profileKey = profileKey; self.arrayPolicies = arrayPolicies
        self.knownValueKinds = knownValueKinds; self.requiredPaths = requiredJSONPointers
        self.arrayElementKinds = arrayElementKinds
    }
    public func isKnown(pointer: String) -> Bool { knownPaths.contains(pointer) }
    public func isProfileCompatible(with tree: AdaptationJSONRawSyntaxTree) -> Bool {
        guard let profileKey else { return true }
        return !profileKey.formatID.isEmpty && !profileKey.parserProfileID.isEmpty &&
            !profileKey.parserProfileVersion.isEmpty && !profileKey.schemaVersion.isEmpty &&
            profileKey.profileRevision > 0 &&
            tree.source.profileID == profileKey.parserProfileID &&
            tree.source.profileVersion == profileKey.parserProfileVersion &&
            tree.source.formatID == profileKey.formatID &&
            tree.source.schemaVersion == profileKey.schemaVersion &&
            tree.source.profileRevision == profileKey.profileRevision
    }
    public func canEdit(pointer: String, tree: AdaptationJSONRawSyntaxTree) -> Bool {
        guard knownPaths.contains(pointer), isProfileCompatible(with: tree) else { return false }
        let ancestors = tree.members.map(\.pointer).filter {
            pointer.hasPrefix($0 + "/") && !knownPaths.contains($0)
        }
        let opaqueArrayAncestor = tree.nodes.contains { node in
            guard node.kind == .array,
                  pointer == node.pointer || pointer.hasPrefix(node.pointer + "/") else { return false }
            if case .opaqueArray = arrayPolicies[node.pointer] ?? .opaqueArray { return true }
            return false
        }
        return ancestors.isEmpty && !opaqueArrayAncestor &&
            !opaquePaths.contains(where: { pointer == $0 || pointer.hasPrefix($0 + "/") })
    }
    public func unknownInventory(in tree: AdaptationJSONRawSyntaxTree, data: Data) throws -> [AdaptationJSONUnknownField] {
        try tree.validateInvariants(data: data)
        guard isProfileCompatible(with: tree) else {
            throw AdaptationJSONScannerError.invalidSpan
        }
        let opaqueArrayPointers = Set(tree.nodes.filter { $0.kind == .array }.compactMap { node -> String? in
            if case .opaqueArray = arrayPolicies[node.pointer] ?? .opaqueArray { return node.pointer }
            return nil
        })
        var stableKeysByArray: [String: [String]] = [:]
        for (path, policy) in arrayPolicies {
            if case .stableElementKey = policy,
               case .stableKeys(let keys) = try arrayIdentities(at: path, in: tree) {
                stableKeysByArray[path] = keys
            }
        }
        let candidates = tree.members.filter {
            !knownPaths.contains($0.pointer) || opaquePaths.contains($0.pointer) || opaqueArrayPointers.contains($0.pointer)
        }
            .sorted { lhs, rhs in
                let ld = lhs.pointer.split(separator: "/").count
                let rd = rhs.pointer.split(separator: "/").count
                return ld == rd ? lhs.memberSpan.lowerBound < rhs.memberSpan.lowerBound : ld < rd
            }
        var selected: [AdaptationJSONRawMember] = []
        var selectedPointers = Set<String>()
        for member in candidates {
            let components = member.pointer.split(separator: "/")
            var parentComponents = Array(components.dropLast())
            var isUnderOpaque = false
            while !parentComponents.isEmpty {
                let parent = "/" + parentComponents.joined(separator: "/")
                if selectedPointers.contains(parent) || opaquePaths.contains(parent) || opaqueArrayPointers.contains(parent) {
                    isUnderOpaque = true
                    break
                }
                parentComponents.removeLast()
            }
            if !isUnderOpaque {
                selected.append(member)
                selectedPointers.insert(member.pointer)
            }
        }
        return try selected.map { member in
            guard member.memberSpan.upperBound <= data.count else { throw AdaptationJSONScannerError.invalidSpan }
            return AdaptationJSONUnknownField(pointer: canonicalPointer(member.pointer, stableKeysByArray: stableKeysByArray),
                rawMemberBytes: data.subdata(in: member.memberSpan.lowerBound..<member.memberSpan.upperBound))
        }.sorted { $0.pointer < $1.pointer }
    }
    private func canonicalPointer(_ pointer: String, stableKeysByArray: [String: [String]]) -> String {
        let originalComponents = pointer.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var components = originalComponents
        for (arrayPointer, keys) in stableKeysByArray.sorted(by: {
            $0.key.split(separator: "/").count < $1.key.split(separator: "/").count
        }) {
            let arrayComponents = arrayPointer.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard originalComponents.count > arrayComponents.count,
                  Array(originalComponents.prefix(arrayComponents.count)) == arrayComponents,
                  let index = Int(originalComponents[arrayComponents.count]), keys.indices.contains(index) else { continue }
            components[arrayComponents.count] = "@" + keys[index]
        }
        return components.reduce(into: "") { result, component in
            result += "/" + component.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
        }
    }
    public func validates(edits: [AdaptationJSONCandidateEdit],
                          candidateTree: AdaptationJSONRawSyntaxTree) -> Bool {
        guard isProfileCompatible(with: candidateTree) else { return false }
        for edit in edits {
            switch edit {
            case .replaceValue(let pointer, _):
                guard let expected = knownValueKinds[pointer],
                      let member = candidateTree.members.first(where: { $0.pointer == pointer }),
                      let node = candidateTree.node(id: member.valueNodeID), node.kind == expected else { return false }
            case .insertMember(let parent, let key, _):
                let pointer = (parent.isEmpty ? "" : parent) + "/" +
                    key.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
                guard let expected = knownValueKinds[pointer],
                      let member = candidateTree.members.first(where: { $0.pointer == pointer }),
                      let node = candidateTree.node(id: member.valueNodeID), node.kind == expected else { return false }
            case .removeMember(let pointer):
                if requiredPaths.contains(pointer) { return false }
            case .insertArrayElement(let pointer, let index, _):
                guard let allowed = arrayElementKinds[pointer],
                      let array = candidateTree.nodes.first(where: { $0.pointer == pointer && $0.kind == .array }),
                      array.childIDs.indices.contains(index),
                      let node = candidateTree.node(id: array.childIDs[index]), allowed.contains(node.kind) else { return false }
            case .removeArrayElement, .reorderArray:
                break
            }
        }
        return true
    }
    public var configuredArrayPointers: [String] { arrayPolicies.keys.sorted() }
    public func validateArrayPolicies(in tree: AdaptationJSONRawSyntaxTree) throws {
        for pointer in configuredArrayPointers { _ = try arrayIdentities(at: pointer, in: tree) }
    }
    public func arrayIdentities(at pointer: String, in tree: AdaptationJSONRawSyntaxTree) throws -> AdaptationJSONArrayIdentityResult {
        guard isProfileCompatible(with: tree),
              let node = tree.nodes.first(where: { $0.pointer == pointer && $0.kind == .array }) else {
            throw AdaptationJSONScannerError.invalidSpan
        }
        switch arrayPolicies[pointer] ?? .opaqueArray {
        case .opaqueArray: return .opaque
        case .positionScoped:
            return .positions(node.childIDs.enumerated().map { "\(tree.source.sha256)#\($0.offset)" })
        case .stableElementKey(let memberName):
            guard !memberName.isEmpty else { throw AdaptationJSONScannerError.invalidSpan }
            var keys: [String] = []
            let membersByParent = Dictionary(grouping: tree.members, by: \.parentObjectID)
            for childID in node.childIDs {
                let keyMembers = (membersByParent[childID] ?? []).filter { $0.decodedName == memberName }
                guard keyMembers.count == 1,
                      let keyNode = tree.node(id: keyMembers[0].valueNodeID),
                      (keyNode.kind == .string || keyNode.kind == .number),
                      let key = tree.stableScalarIdentity(at: keyMembers[0].pointer),
                      !key.isEmpty else { throw AdaptationJSONScannerError.invalidSpan }
                keys.append(key)
            }
            guard Set(keys).count == keys.count else { throw AdaptationJSONScannerError.duplicateObjectKey }
            return .stableKeys(keys)
        }
    }
}
public enum AdaptationJSONCandidateEdit: Sendable, Equatable {
    case replaceValue(pointer: String, rawJSON: Data)
    case removeMember(pointer: String)
    case insertMember(parentPointer: String, key: String, rawJSON: Data)
    case reorderArray(pointer: String, indices: [Int])
    case insertArrayElement(pointer: String, index: Int, rawJSON: Data)
    case removeArrayElement(pointer: String, index: Int)
}
public enum AdaptationJSONRoundTripEvidenceState: String, Codable, Sendable, Equatable {
    case verified = "VERIFIED"
    case notVerified = "NOT_VERIFIED"
}
public struct AdaptationJSONRoundTripEvidence: Codable, Sendable, Equatable {
    public let state: AdaptationJSONRoundTripEvidenceState
    public let sourceSHA256: String
    public let candidateSHA256: String
    public let unknownInventorySHA256: String
    public let knownProjectionSHA256: String
    // Optional for backward-compatible decoding; legacy evidence without these
    // bindings cannot pass validatesBinding.
    public let parserProfileID: String?
    public let parserProfileVersion: String?
    public let formatID: String?
    public let schemaVersion: String?
    public let profileRevision: Int?
    public let editManifestSHA256: String?
    public let sourceReparsed: Bool
    public let candidateReparsed: Bool
    public let profileMatched: Bool
    public let unknownBytesPreserved: Bool
    public let knownProjectionPreserved: Bool
    public let editedFieldsValidated: Bool

    public func validatesBinding(source: AdaptationJSONSourceIdentity, candidate: Data,
                                 profileKey: AdaptationJSONSchemaProfileKey?,
                                 edits: [AdaptationJSONCandidateEdit]) -> Bool {
        let expectedProfileID = profileKey?.parserProfileID ?? "json.strict"
        let expectedProfileVersion = profileKey?.parserProfileVersion ?? "1"
        guard state == .verified, sourceReparsed, candidateReparsed, profileMatched,
              unknownBytesPreserved, knownProjectionPreserved, editedFieldsValidated,
              sourceSHA256 == source.sha256,
              candidateSHA256 == AdaptationJSONSourceIdentity.digest(candidate),
              parserProfileID == expectedProfileID,
              parserProfileVersion == expectedProfileVersion,
              source.profileID == expectedProfileID,
              source.profileVersion == expectedProfileVersion,
              formatID == profileKey?.formatID, source.formatID == profileKey?.formatID,
              schemaVersion == profileKey?.schemaVersion, source.schemaVersion == profileKey?.schemaVersion,
              profileRevision == profileKey?.profileRevision, source.profileRevision == profileKey?.profileRevision,
              editManifestSHA256 == Self.editManifestDigest(edits) else { return false }
        return true
    }

    fileprivate static func editManifestDigest(_ edits: [AdaptationJSONCandidateEdit]) -> String {
        let records: [[String]] = edits.map { edit in
            switch edit {
            case .replaceValue(let pointer, let raw):
                return ["replace", pointer, raw.base64EncodedString()]
            case .removeMember(let pointer):
                return ["remove", pointer]
            case .insertMember(let parent, let key, let raw):
                return ["insert-member", parent, key, raw.base64EncodedString()]
            case .reorderArray(let pointer, let indices):
                return ["reorder", pointer, indices.map { String($0) }.joined(separator: ",")]
            case .insertArrayElement(let pointer, let index, let raw):
                return ["insert-array", pointer, String(index), raw.base64EncodedString()]
            case .removeArrayElement(let pointer, let index):
                return ["remove-array", pointer, String(index)]
            }
        }
        let encodedRecords = records.map { fields -> Data in
            var record = Data()
            for field in fields {
                let encoded = Data(field.utf8)
                record.append(Data("\(encoded.count):".utf8))
                record.append(encoded)
            }
            return record
        }.sorted { $0.lexicographicallyPrecedes($1) }
        var manifest = Data()
        for record in encodedRecords {
            manifest.append(Data("\(record.count):".utf8))
            manifest.append(record)
        }
        return AdaptationJSONSourceIdentity.digest(manifest)
    }
}
public struct AdaptationJSONCandidateWriter: Sendable {
    public init() {}
    public func write(_ data: Data, tree: AdaptationJSONRawSyntaxTree,
                      replacements: [String: Data],
                      registry: AdaptationJSONSchemaFieldRegistry) throws -> Data {
        try write(data, tree: tree,
            edits: replacements.map { .replaceValue(pointer: $0.key, rawJSON: $0.value) },
            registry: registry)
    }
    public func write(_ data: Data, tree: AdaptationJSONRawSyntaxTree,
                      edits requestedEdits: [AdaptationJSONCandidateEdit],
                      registry: AdaptationJSONSchemaFieldRegistry) throws -> Data {
        try tree.validateInvariants(data: data)
        guard registry.isProfileCompatible(with: tree) else {
            throw AdaptationJSONScannerError.invalidSpan
        }
        var edits: [(Range<Int>, Data)] = []
        let membersByPointer = Dictionary(uniqueKeysWithValues: tree.members.map { ($0.pointer, $0) })
        for edit in requestedEdits {
            switch edit {
            case .replaceValue(let pointer, let rawJSON):
                guard registry.canEdit(pointer: pointer, tree: tree),
                      let member = membersByPointer[pointer], let node = tree.node(id: member.valueNodeID),
                      node.span.upperBound <= data.count else { throw AdaptationJSONScannerError.invalidSpan }
                edits.append((node.span.lowerBound..<node.span.upperBound, rawJSON))
            case .removeMember(let pointer):
                guard registry.canEdit(pointer: pointer, tree: tree),
                      let member = membersByPointer[pointer],
                      let range = Self.removalRange(for: member, members: tree.members) else {
                    throw AdaptationJSONScannerError.invalidSpan
                }
                edits.append((range, Data()))
            case .insertMember(let parentPointer, let key, let rawJSON):
                guard !key.isEmpty,
                      let parent = tree.nodes.first(where: { $0.pointer == parentPointer && $0.kind == .object }),
                      registry.canEdit(pointer: parentPointer.isEmpty ? "/" + key : parentPointer + "/" + Self.escapePointer(key), tree: tree),
                      !tree.members.contains(where: { $0.parentObjectID == parent.id && $0.decodedName == key }) else {
                    throw AdaptationJSONScannerError.invalidSpan
                }
                let keyData = try JSONEncoder().encode(key)
                let siblings = tree.members.filter { $0.parentObjectID == parent.id }
                let prefix = siblings.isEmpty ? Data() : Data(",".utf8)
                var insertion = prefix; insertion.append(keyData); insertion.append(Data(":".utf8)); insertion.append(rawJSON)
                let offset = parent.span.upperBound - 1
                edits.append((offset..<offset, insertion))
            case .insertArrayElement(let pointer, let index, let rawJSON):
                let identity = try registry.arrayIdentities(at: pointer, in: tree)
                guard registry.isKnown(pointer: pointer), !isOpaque(identity),
                      let array = tree.nodes.first(where: { $0.pointer == pointer && $0.kind == .array }),
                      index >= 0, index <= array.childIDs.count else { throw AdaptationJSONScannerError.invalidSpan }
                let range: Range<Int>
                var insertion = Data()
                if array.childIDs.isEmpty {
                    range = (array.span.lowerBound + 1)..<(array.span.lowerBound + 1)
                    insertion = rawJSON
                } else if index < array.childIDs.count {
                    guard let next = tree.node(id: array.childIDs[index]) else { throw AdaptationJSONScannerError.invalidSpan }
                    range = next.span.lowerBound..<next.span.lowerBound
                    insertion.append(rawJSON); insertion.append(Data(",".utf8))
                } else {
                    guard let lastID = array.childIDs.last, let last = tree.node(id: lastID) else { throw AdaptationJSONScannerError.invalidSpan }
                    range = last.span.upperBound..<last.span.upperBound
                    insertion.append(Data(",".utf8)); insertion.append(rawJSON)
                }
                edits.append((range, insertion))
            case .removeArrayElement(let pointer, let index):
                let identity = try registry.arrayIdentities(at: pointer, in: tree)
                guard registry.isKnown(pointer: pointer), !isOpaque(identity),
                      let array = tree.nodes.first(where: { $0.pointer == pointer && $0.kind == .array }),
                      array.childIDs.indices.contains(index),
                      let current = tree.node(id: array.childIDs[index]) else { throw AdaptationJSONScannerError.invalidSpan }
                let range: Range<Int>
                if array.childIDs.count == 1 { range = current.span.lowerBound..<current.span.upperBound }
                else if index < array.childIDs.count - 1 {
                    guard let next = tree.node(id: array.childIDs[index + 1]) else { throw AdaptationJSONScannerError.invalidSpan }
                    range = current.span.lowerBound..<next.span.lowerBound
                } else {
                    guard let previous = tree.node(id: array.childIDs[index - 1]) else { throw AdaptationJSONScannerError.invalidSpan }
                    range = previous.span.upperBound..<current.span.upperBound
                }
                edits.append((range, Data()))
            case .reorderArray(let pointer, let indices):
                let identity = try registry.arrayIdentities(at: pointer, in: tree)
                guard registry.isKnown(pointer: pointer), registry.isProfileCompatible(with: tree),
                      !isOpaque(identity),
                      let array = tree.nodes.first(where: { $0.pointer == pointer && $0.kind == .array }),
                      indices.count == array.childIDs.count,
                      Set(indices).count == indices.count,
                      indices.allSatisfy({ array.childIDs.indices.contains($0) }) else {
                    throw AdaptationJSONScannerError.invalidSpan
                }
                let parts = try indices.map { index -> Data in
                    guard let node = tree.node(id: array.childIDs[index]) else { throw AdaptationJSONScannerError.invalidSpan }
                    return data.subdata(in: node.span.lowerBound..<node.span.upperBound)
                }
                edits.append(((array.span.lowerBound + 1)..<(array.span.upperBound - 1),
                              Data(parts.map { String(decoding: $0, as: UTF8.self) }.joined(separator: ",").utf8)))
            }
        }
        edits.sort { $0.0.lowerBound == $1.0.lowerBound ? $0.0.upperBound < $1.0.upperBound : $0.0.lowerBound < $1.0.lowerBound }
        for pair in zip(edits, edits.dropFirst()) where
            pair.0.0.upperBound > pair.1.0.lowerBound ||
            pair.0.0.lowerBound == pair.1.0.lowerBound {
            throw AdaptationJSONScannerError.invalidSpan
        }
        var result = data
        for (range, replacement) in edits.reversed() { result.replaceSubrange(range, with: replacement) }
        return result
    }
    public func preserveOriginal(_ data: Data, tree: AdaptationJSONRawSyntaxTree) throws -> Data {
        try tree.validateInvariants(data: data)
        return data
    }
    private func isOpaque(_ identity: AdaptationJSONArrayIdentityResult) -> Bool {
        if case .opaque = identity { return true }
        return false
    }
    private static func removalRange(for member: AdaptationJSONRawMember,
                                     members: [AdaptationJSONRawMember]) -> Range<Int>? {
        let siblings = members.filter { $0.parentObjectID == member.parentObjectID }.sorted { $0.memberSpan.lowerBound < $1.memberSpan.lowerBound }
        guard let index = siblings.firstIndex(of: member) else { return nil }
        if siblings.count == 1 { return member.memberSpan.lowerBound..<member.memberSpan.upperBound }
        if index < siblings.count - 1 {
            return member.memberSpan.lowerBound..<siblings[index + 1].memberSpan.lowerBound
        }
        return siblings[index - 1].memberSpan.upperBound..<member.memberSpan.upperBound
    }
    private static func escapePointer(_ value: String) -> String {
        value.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
    }
}
public struct AdaptationJSONRoundTripResult: Sendable, Equatable {
    public let candidate: Data
    public let candidateTree: AdaptationJSONRawSyntaxTree
    public let unknownFields: [AdaptationJSONUnknownField]
    public let evidence: AdaptationJSONRoundTripEvidence
}
public struct AdaptationJSONRoundTripPipeline: Sendable {
    public let scanner: AdaptationJSONScanner
    public init(scanner: AdaptationJSONScanner) { self.scanner = scanner }
    public func verify(_ data: Data, replacements: [String: Data] = [:],
                       registry: AdaptationJSONSchemaFieldRegistry) throws -> AdaptationJSONRoundTripResult {
        try verify(data, edits: replacements.map { .replaceValue(pointer: $0.key, rawJSON: $0.value) },
                   registry: registry)
    }
    public func verify(_ data: Data, edits: [AdaptationJSONCandidateEdit],
                       registry: AdaptationJSONSchemaFieldRegistry) throws -> AdaptationJSONRoundTripResult {
        let original = try scanner.scan(data, profileID: registry.profileKey?.parserProfileID ?? "json.strict",
            profileVersion: registry.profileKey?.parserProfileVersion ?? "1",
            formatID: registry.profileKey?.formatID, schemaVersion: registry.profileKey?.schemaVersion,
            profileRevision: registry.profileKey?.profileRevision).tree
        try registry.validateArrayPolicies(in: original)
        let originalUnknown = try registry.unknownInventory(in: original, data: data)
        let candidate = try AdaptationJSONCandidateWriter().write(data, tree: original, edits: edits, registry: registry)
        let reparsed = try scanner.scan(candidate, profileID: registry.profileKey?.parserProfileID ?? "json.strict",
            profileVersion: registry.profileKey?.parserProfileVersion ?? "1",
            formatID: registry.profileKey?.formatID, schemaVersion: registry.profileKey?.schemaVersion,
            profileRevision: registry.profileKey?.profileRevision).tree
        try registry.validateArrayPolicies(in: reparsed)
        let candidateUnknown = try registry.unknownInventory(in: reparsed, data: candidate)
        let editedFieldsValidated = registry.validates(edits: edits, candidateTree: reparsed)
        guard editedFieldsValidated else { throw AdaptationJSONScannerError.invalidSpan }
        let unknownPreserved = originalUnknown == candidateUnknown
        guard unknownPreserved else { throw AdaptationJSONScannerError.invalidSpan }
        let ignored = Set(edits.compactMap { edit -> String? in
            switch edit {
            case .replaceValue(let pointer, _), .removeMember(let pointer), .reorderArray(let pointer, _),
                 .insertArrayElement(let pointer, _, _), .removeArrayElement(let pointer, _): return pointer
            case .insertMember(let parent, let key, _): return (parent.isEmpty ? "" : parent) + "/" + Self.escapePointer(key)
            }
        })
        let originalKnown = Self.knownValueInventory(tree: original, data: data, registry: registry, excluding: ignored)
        let candidateKnown = Self.knownValueInventory(tree: reparsed, data: candidate, registry: registry, excluding: ignored)
        let knownPreserved = originalKnown == candidateKnown
        guard knownPreserved else { throw AdaptationJSONScannerError.invalidSpan }
        let unknownDigest = Self.digest(originalUnknown)
        let knownDigest = Self.digest(originalKnown)
        let evidence = AdaptationJSONRoundTripEvidence(state: .verified,
            sourceSHA256: original.source.sha256, candidateSHA256: reparsed.source.sha256,
            unknownInventorySHA256: unknownDigest, knownProjectionSHA256: knownDigest,
            parserProfileID: registry.profileKey?.parserProfileID ?? "json.strict",
            parserProfileVersion: registry.profileKey?.parserProfileVersion ?? "1",
            formatID: registry.profileKey?.formatID, schemaVersion: registry.profileKey?.schemaVersion,
            profileRevision: registry.profileKey?.profileRevision,
            editManifestSHA256: AdaptationJSONRoundTripEvidence.editManifestDigest(edits),
            sourceReparsed: true, candidateReparsed: true,
            profileMatched: registry.isProfileCompatible(with: reparsed),
            unknownBytesPreserved: unknownPreserved, knownProjectionPreserved: knownPreserved,
            editedFieldsValidated: editedFieldsValidated)
        return AdaptationJSONRoundTripResult(candidate: candidate, candidateTree: reparsed,
            unknownFields: candidateUnknown, evidence: evidence)
    }
    public func verifyUnchanged(_ data: Data) throws -> AdaptationJSONScanResult {
        let registry = AdaptationJSONSchemaFieldRegistry(knownJSONPointers: [])
        let result = try verify(data, registry: registry)
        return AdaptationJSONScanResult(tree: result.candidateTree)
    }
    private func isOpaque(_ identity: AdaptationJSONArrayIdentityResult) -> Bool {
        if case .opaque = identity { return true }
        return false
    }
    private static func knownValueInventory(tree: AdaptationJSONRawSyntaxTree, data: Data,
        registry: AdaptationJSONSchemaFieldRegistry, excluding: Set<String>) -> [String: Data] {
        var values: [String: Data] = [:]
        for member in tree.members where registry.isKnown(pointer: member.pointer) &&
            !excluding.contains(where: { member.pointer == $0 || member.pointer.hasPrefix($0 + "/") }) {
            guard let node = tree.node(id: member.valueNodeID), node.span.upperBound <= data.count else { continue }
            values[member.pointer] = data.subdata(in: node.span.lowerBound..<node.span.upperBound)
        }
        return values
    }
    private static func digest(_ fields: [AdaptationJSONUnknownField]) -> String {
        var bytes = Data()
        for field in fields.sorted(by: { $0.pointer < $1.pointer }) {
            bytes.append(Data(field.pointer.utf8)); bytes.append(0); bytes.append(field.rawMemberBytes); bytes.append(0)
        }
        return AdaptationJSONSourceIdentity.digest(bytes)
    }
    private static func digest(_ fields: [String: Data]) -> String {
        var bytes = Data()
        for key in fields.keys.sorted() { bytes.append(Data(key.utf8)); bytes.append(0); bytes.append(fields[key] ?? Data()); bytes.append(0) }
        return AdaptationJSONSourceIdentity.digest(bytes)
    }
    private static func escapePointer(_ value: String) -> String {
        value.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
    }
}

