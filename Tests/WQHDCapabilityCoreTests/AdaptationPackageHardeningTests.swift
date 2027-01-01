import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationPackageHardeningTests: XCTestCase {
    private let budget = AdaptationResourceBudget(maximumBytes: 262_144, maximumDepth: 32,
        maximumNodes: 10_000, maximumStringBytes: 16_384, maximumArrayItems: 2_048)

    private func fixture() -> Data {
        Data("""
        {
          "schema_version":"1.0",
          "manifest":{"manifest_id":"synthetic.pack","package_revision":1,"publisher_id":"synthetic.publisher","issued_at":"2026-01-01T00:00:00Z","expires_at":"2027-01-01T00:00:00Z","content_hash":"sha256:synthetic","signature":"synthetic"},
          "target":{"target_id":"synthetic.target","platform":"iOS","bundle_id":"com.example.synthetic","distribution_channel":"APP_STORE","app_version_range":">=1.0,<2.0","app_build_range":["1"],"os_version_range":">=1.0,<2.0","os_build_allowlist":["SYNTHETIC"],"install_mode":"INDEPENDENT_APP"},
          "features":[{"feature_id":"f.synthetic","revision":1,"title":"Synthetic","category":"UI","risk_level":"LOW","lifecycle_status":"ANALYZED","applicability":{"target_ref":"synthetic.target"},"key_group":{"completeness":"ALL_REQUIRED","partial_write_allowed":false,"keys":[{"key_id":"k1","key_path":"synthetic.key","role":"REQUIRED","value_type":"boolean","allowed_values":[true,false],"presence_semantics":"UNKNOWN","write_policy":"FORBIDDEN","evidence_refs":[]}]},"dependencies":[],"conflicts":[],"data_format":{"format_id":"fmt1","revision":1,"container_format":"PLIST","encoding":"BINARY","schema_version":"UNKNOWN","compression":"UNKNOWN","encryption":"UNKNOWN","parser_profile_id":"synthetic-v1","parser_profile_version":"UNKNOWN","structural_constraints":{"maximum_length":1024,"maximum_depth":16,"maximum_entries":1000},"unknown_field_policy":"PRESERVE_READ_ONLY","duplicate_key_policy":"REJECT","truncation_policy":"REJECT","round_trip_guarantee":"NOT_TESTED","semantic_validation_rules":[],"evidence_refs":[]},"read_timing":{"type":"COLD_LAUNCH"},"change_policy":{"mode":"READ_ONLY","user_authorization_required":true},"restore_policy":{"backup_required":true,"restore_original_absence":true,"group_atomicity":"REQUIRED","verification":"NOT_TESTED"},"evidence_refs":[]}],
          "evidence":[]
        }
        """.utf8)
    }

    private func issues(_ data: Data) throws -> [AdaptationValidationIssue] {
        let envelope = try AdaptationPackageEnvelopeParser(budget: budget).parse(data)
        return AdaptationPackageSchemaValidator().validate(envelope)
    }

    func testPackageChangePolicyMustRemainReadOnlyAndRequireUserAuthorization() throws {
        let text = String(decoding: fixture(), as: UTF8.self)
            .replacingOccurrences(of: "\"mode\":\"READ_ONLY\"", with: "\"mode\":\"WRITE\"")
        XCTAssertTrue(try issues(Data(text.utf8)).contains { $0.code == "WQADP-SCH-010" })
    }

    func testManifestIssuedAfterExpiryIsRejected() throws {
        let text = String(decoding: fixture(), as: UTF8.self)
            .replacingOccurrences(of: "\"issued_at\":\"2026-01-01T00:00:00Z\"", with: "\"issued_at\":\"2028-01-01T00:00:00Z\"")
        XCTAssertTrue(try issues(Data(text.utf8)).contains { $0.code == "WQADP-TRU-009" })
    }

    func testMalformedKeyConstraintArrayIsRejectedInsteadOfDiscarded() throws {
        let text = String(decoding: fixture(), as: UTF8.self)
            .replacingOccurrences(of: "\"value_type\":\"boolean\"", with: "\"value_type\":\"boolean\",\"constraints\":[1]")
        XCTAssertTrue(try issues(Data(text.utf8)).contains { $0.code == "WQADP-SCH-004" })
    }

    func testKeyEvidenceReferencesMustResolve() throws {
        let text = String(decoding: fixture(), as: UTF8.self)
            .replacingOccurrences(of: "\"write_policy\":\"FORBIDDEN\",\"evidence_refs\":[]",
                                  with: "\"write_policy\":\"FORBIDDEN\",\"evidence_refs\":[\"missing-evidence\"]")
        XCTAssertTrue(try issues(Data(text.utf8)).contains { $0.code == "WQADP-EVD-009" })
    }

    func testMalformedSupersedesReferenceIsRejectedInsteadOfIgnored() throws {
        let text = String(decoding: fixture(), as: UTF8.self)
            .replacingOccurrences(of: "\"dependencies\":[],\"conflicts\":[]",
                                  with: "\"dependencies\":[],\"conflicts\":[],\"supersedes\":[true]")
        let envelope = try AdaptationPackageEnvelopeParser(budget: budget).parse(Data(text.utf8))
        let semantic = AdaptationPackageSemanticDecoder().validate(envelope)
        XCTAssertTrue(semantic.issues.contains { $0.code == "WQADP-SCH-004" })
    }

    func testNumericOverflowNaNAndInfinityAreRejected() throws {
        let text = String(decoding: fixture(), as: UTF8.self)
        for token in ["1e9999", "NaN", "Infinity"] {
            let invalid = text.replacingOccurrences(
                of: "\"container_format\":\"PLIST\"",
                with: "\"container_format\":\"PLIST\",\"structural_constraints\":{\"maximum_length\":\(token)}"
            )
            XCTAssertThrowsError(
                try AdaptationPackageEnvelopeParser(budget: budget).parse(Data(invalid.utf8)),
                token
            )
        }
    }

    func testOversizedFormatIntegerDoesNotTrapOrBecomeVerified() throws {
        let text = String(decoding: fixture(), as: UTF8.self)
            .replacingOccurrences(of: "\"maximum_length\":1024",
                                  with: "\"maximum_length\":9223372036854775808")
        let envelope = try AdaptationPackageEnvelopeParser(budget: budget).parse(Data(text.utf8))
        let result = AdaptationPackageSemanticDecoder().validate(envelope)
        XCTAssertEqual(result.formatProfiles.first?.status, .fail)
    }

    func testPackageRevisionAboveDoubleExactIntegerRangeRemainsExact() throws {
        let text = String(decoding: fixture(), as: UTF8.self)
            .replacingOccurrences(of: "\"package_revision\":1", with: "\"package_revision\":9007199254740993")
        let envelope = try AdaptationPackageEnvelopeParser(budget: budget).parse(Data(text.utf8))
        let schemaIssues = AdaptationPackageSchemaValidator().validate(envelope)
        XCTAssertFalse(schemaIssues.contains { $0.path == "$.manifest.package_revision" })
        XCTAssertEqual(envelope.rawSyntaxTree?.numberLexeme(at: "/manifest/package_revision"), "9007199254740993")
    }

    func testSemanticDecoderUsesExactFormatRevisionLexeme() throws {
        let text = String(decoding: fixture(), as: UTF8.self)
            .replacingOccurrences(of: "\"format_id\":\"fmt1\",\"revision\":1",
                                  with: "\"format_id\":\"fmt1\",\"revision\":9007199254740993")
        let envelope = try AdaptationPackageEnvelopeParser(budget: budget).parse(Data(text.utf8))
        let result = AdaptationPackageSemanticDecoder().validate(envelope)
        XCTAssertFalse(result.formatProfiles.first?.issues.contains {
            $0.code == "WQADP-FMT-006" && $0.path == "fmt1.revision"
        } ?? false)
    }
    func testSemanticDecoderRejectsDuplicateFormatIDsWhenCalledDirectly() throws {
        let text = String(decoding: fixture(), as: UTF8.self)
        let start = try XCTUnwrap(text.range(of: "\"features\":[" )).upperBound
        let end = try XCTUnwrap(text.range(of: "],\n  \"evidence\"", range: start..<text.endIndex)).lowerBound
        let feature = String(text[start..<end])
        let duplicated = String(text[..<start]) + feature + "," + feature + String(text[end...])
        let envelope = try AdaptationPackageEnvelopeParser(budget: budget).parse(Data(duplicated.utf8))
        let result = AdaptationPackageSemanticDecoder().validate(envelope)
        XCTAssertTrue(result.issues.contains {
            $0.code == "WQADP-SCH-008" && $0.path.hasSuffix(".data_format.format_id")
        })
        XCTAssertEqual(result.formatProfiles.count, 1)
    }


    func testAllFormatIntegerFieldsUseRawLexemesAndRejectOutOfRangeValues() throws {
        let cases: [(String, String, String)] = [
            ("\"revision\":1", "\"revision\":9007199254740993", "/features/0/data_format/revision"),
            ("\"maximum_length\":1024", "\"maximum_length\":9007199254740993", "/features/0/data_format/structural_constraints/maximum_length"),
            ("\"maximum_depth\":16", "\"maximum_depth\":9007199254740993", "/features/0/data_format/structural_constraints/maximum_depth"),
            ("\"maximum_entries\":1000", "\"maximum_entries\":9007199254740993", "/features/0/data_format/structural_constraints/maximum_entries")
        ]
        for (original, replacement, pointer) in cases {
            let text = String(decoding: fixture(), as: UTF8.self).replacingOccurrences(of: original, with: replacement)
            let envelope = try AdaptationPackageEnvelopeParser(budget: budget).parse(Data(text.utf8))
            XCTAssertEqual(envelope.rawSyntaxTree?.numberLexeme(at: pointer), "9007199254740993")
            let semantic = AdaptationPackageSemanticDecoder().validate(envelope)
            let failPaths = semantic.formatProfiles.first?.issues.filter { $0.status == .fail }.map(\.path) ?? []
            XCTAssertFalse(failPaths.contains("fmt1.revision"))
            XCTAssertFalse(failPaths.contains("fmt1.numeric_constraints"))
        }

        let invalidCases: [(String, String, String)] = [
            ("\"revision\":1", "\"revision\":9223372036854775808", "fmt1.revision"),
            ("\"maximum_length\":1024", "\"maximum_length\":9223372036854775808", "fmt1.numeric_constraints"),
            ("\"maximum_depth\":16", "\"maximum_depth\":9223372036854775808", "fmt1.numeric_constraints"),
            ("\"maximum_entries\":1000", "\"maximum_entries\":9223372036854775808", "fmt1.numeric_constraints")
        ]
        for (original, replacement, expectedPath) in invalidCases {
            let text = String(decoding: fixture(), as: UTF8.self).replacingOccurrences(of: original, with: replacement)
            let envelope = try AdaptationPackageEnvelopeParser(budget: budget).parse(Data(text.utf8))
            let semantic = AdaptationPackageSemanticDecoder().validate(envelope)
            XCTAssertTrue(semantic.formatProfiles.first?.issues.contains {
                $0.status == .fail && $0.path == expectedPath
            } ?? false, expectedPath)
        }
    }

}
