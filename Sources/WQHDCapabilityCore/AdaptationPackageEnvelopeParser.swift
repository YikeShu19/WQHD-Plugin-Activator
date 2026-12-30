import Foundation

public enum AdaptationEnvelopeParserError: Error, Equatable {
    case invalidBudget, emptyInput, tooLarge, invalidUTF8, byteOrderMark, malformedJSON, duplicateObjectKey, resourceLimit, digestMismatch
}
public struct AdaptationPackageEnvelopeParseResult: Sendable, Equatable {
    public let envelope: AdaptationPackageEnvelope
    public let rawSyntaxTree: AdaptationJSONRawSyntaxTree
}
public struct AdaptationPackageEnvelopeParser: Sendable {
    public let budget: AdaptationResourceBudget
    public init(budget: AdaptationResourceBudget) { self.budget = budget }
    public func parse(_ data: Data, digest: String? = nil) throws -> AdaptationPackageEnvelope {
        try parseDetailed(data, expectedDigest: digest).envelope
    }
    public func parseDetailed(_ data: Data, expectedDigest: String? = nil) throws -> AdaptationPackageEnvelopeParseResult {
        guard budget.isValid else { throw AdaptationEnvelopeParserError.invalidBudget }
        guard !data.isEmpty else { throw AdaptationEnvelopeParserError.emptyInput }
        guard data.count <= budget.maximumBytes else { throw AdaptationEnvelopeParserError.tooLarge }
        do {
            let scanned = try AdaptationJSONScanner(budget: budget).scan(data)
            let root = scanned.tree.semanticProjection
            guard root.objectValue != nil else { throw AdaptationEnvelopeParserError.malformedJSON }
            if let expectedDigest, expectedDigest.lowercased() != scanned.tree.source.sha256 {
                throw AdaptationJSONScannerError.digestMismatch
            }
            let envelope = AdaptationPackageEnvelope(rawBytes: data,
                rawSHA256: scanned.tree.source.sha256, root: root, rawSyntaxTree: scanned.tree)
            return AdaptationPackageEnvelopeParseResult(envelope: envelope, rawSyntaxTree: scanned.tree)
        } catch AdaptationJSONScannerError.duplicateObjectKey {
            throw AdaptationEnvelopeParserError.duplicateObjectKey
        } catch AdaptationJSONScannerError.resourceLimit {
            throw AdaptationEnvelopeParserError.resourceLimit
        } catch AdaptationJSONScannerError.invalidUTF8 {
            throw AdaptationEnvelopeParserError.invalidUTF8
        } catch AdaptationJSONScannerError.byteOrderMark {
            throw AdaptationEnvelopeParserError.byteOrderMark
        } catch AdaptationJSONScannerError.digestMismatch {
            throw AdaptationEnvelopeParserError.digestMismatch
        } catch {
            throw AdaptationEnvelopeParserError.malformedJSON
        }
    }
}
