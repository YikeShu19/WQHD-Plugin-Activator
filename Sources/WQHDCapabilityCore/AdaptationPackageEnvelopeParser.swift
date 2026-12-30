import Foundation

public enum AdaptationEnvelopeParserError: Error, Equatable {
    case invalidBudget, emptyInput, tooLarge, invalidUTF8, byteOrderMark, malformedJSON, duplicateObjectKey, resourceLimit
}
public struct AdaptationPackageEnvelopeParser: Sendable {
    public let budget: AdaptationResourceBudget
    public init(budget: AdaptationResourceBudget) { self.budget = budget }
    public func parse(_ data: Data, digest: String? = nil) throws -> AdaptationPackageEnvelope {
        guard budget.isValid else { throw AdaptationEnvelopeParserError.invalidBudget }
        guard !data.isEmpty else { throw AdaptationEnvelopeParserError.emptyInput }
        guard data.count <= budget.maximumBytes else { throw AdaptationEnvelopeParserError.tooLarge }
        do {
            let scanned = try AdaptationJSONScanner(budget: budget).scan(data)
            let root = scanned.tree.semanticProjection
            guard root.objectValue != nil else { throw AdaptationEnvelopeParserError.malformedJSON }
            _ = digest
            return AdaptationPackageEnvelope(rawBytes: data,
                rawSHA256: scanned.tree.source.sha256, root: root)
        } catch AdaptationJSONScannerError.duplicateObjectKey {
            throw AdaptationEnvelopeParserError.duplicateObjectKey
        } catch AdaptationJSONScannerError.resourceLimit {
            throw AdaptationEnvelopeParserError.resourceLimit
        } catch AdaptationJSONScannerError.invalidUTF8 {
            throw AdaptationEnvelopeParserError.invalidUTF8
        } catch AdaptationJSONScannerError.byteOrderMark {
            throw AdaptationEnvelopeParserError.byteOrderMark
        } catch {
            throw AdaptationEnvelopeParserError.malformedJSON
        }
    }
    private static func measure(_ value: AdaptationJSONValue, depth: Int, budget: AdaptationResourceBudget, nodes: inout Int) throws {
        nodes += 1
        guard nodes <= budget.maximumNodes, depth <= budget.maximumDepth else { throw AdaptationEnvelopeParserError.resourceLimit }
        switch value {
        case .string(let s):
            guard s.utf8.count <= budget.maximumStringBytes else { throw AdaptationEnvelopeParserError.resourceLimit }
        case .array(let a):
            guard a.count <= budget.maximumArrayItems else { throw AdaptationEnvelopeParserError.resourceLimit }
            for item in a { try measure(item, depth: depth + 1, budget: budget, nodes: &nodes) }
        case .object(let o):
            guard o.count <= budget.maximumArrayItems else { throw AdaptationEnvelopeParserError.resourceLimit }
            for (k,v) in o {
                guard k.utf8.count <= budget.maximumStringBytes else { throw AdaptationEnvelopeParserError.resourceLimit }
                try measure(v, depth: depth + 1, budget: budget, nodes: &nodes)
            }
        case .number, .bool, .null: break
        }
    }
}
private struct DuplicateKeyScanner {
    let bytes: [UInt8]
    var index = 0
    init(_ bytes: [UInt8]) { self.bytes = bytes }
    mutating func validate() throws {
        skipWhitespace()
        try value(depth: 0)
        skipWhitespace()
        guard index == bytes.count else { throw AdaptationEnvelopeParserError.malformedJSON }
    }
    mutating func value(depth: Int) throws {
        guard depth <= 128, index < bytes.count else { throw AdaptationEnvelopeParserError.malformedJSON }
        skipWhitespace()
        guard index < bytes.count else { throw AdaptationEnvelopeParserError.malformedJSON }
        switch bytes[index] {
        case 123: try object(depth: depth + 1)
        case 91: try array(depth: depth + 1)
        case 34: _ = try stringToken()
        case 116: try literal(Array("true".utf8))
        case 102: try literal(Array("false".utf8))
        case 110: try literal(Array("null".utf8))
        case 45, 48...57: try number()
        default: throw AdaptationEnvelopeParserError.malformedJSON
        }
    }
    mutating func object(depth: Int) throws {
        index += 1; skipWhitespace()
        if take(125) { return }
        var keys = Set<String>()
        while true {
            skipWhitespace()
            guard index < bytes.count, bytes[index] == 34 else { throw AdaptationEnvelopeParserError.malformedJSON }
            let key = try stringToken()
            guard keys.insert(key).inserted else { throw AdaptationEnvelopeParserError.duplicateObjectKey }
            skipWhitespace(); guard take(58) else { throw AdaptationEnvelopeParserError.malformedJSON }
            try value(depth: depth); skipWhitespace()
            if take(125) { return }
            guard take(44) else { throw AdaptationEnvelopeParserError.malformedJSON }
        }
    }
    mutating func array(depth: Int) throws {
        index += 1; skipWhitespace()
        if take(93) { return }
        while true {
            try value(depth: depth); skipWhitespace()
            if take(93) { return }
            guard take(44) else { throw AdaptationEnvelopeParserError.malformedJSON }
        }
    }
    mutating func stringToken() throws -> String {
        let start = index; index += 1
        var escaped = false
        while index < bytes.count {
            let b = bytes[index]; index += 1
            if escaped { escaped = false; continue }
            if b == 92 { escaped = true; continue }
            if b == 34 {
                let d = Data(bytes[start..<index])
                guard let decoded = try? JSONDecoder().decode(String.self, from: d) else { throw AdaptationEnvelopeParserError.malformedJSON }
                return decoded
            }
            if b < 0x20 { throw AdaptationEnvelopeParserError.malformedJSON }
        }
        throw AdaptationEnvelopeParserError.malformedJSON
    }
    mutating func number() throws {
        let start = index
        while index < bytes.count && (bytes[index] == 45 || bytes[index] == 43 || bytes[index] == 46 ||
            bytes[index] == 101 || bytes[index] == 69 || (48...57).contains(bytes[index])) { index += 1 }
        guard start < index, let number = Double(String(decoding: bytes[start..<index], as: UTF8.self)), number.isFinite else {
            throw AdaptationEnvelopeParserError.malformedJSON
        }
    }
    mutating func literal(_ expected: [UInt8]) throws {
        guard index + expected.count <= bytes.count, Array(bytes[index..<(index + expected.count)]) == expected else {
            throw AdaptationEnvelopeParserError.malformedJSON
        }
        index += expected.count
    }
    mutating func skipWhitespace() { while index < bytes.count && [9,10,13,32].contains(bytes[index]) { index += 1 } }
    mutating func take(_ byte: UInt8) -> Bool { guard index < bytes.count, bytes[index] == byte else { return false }; index += 1; return true }
}
