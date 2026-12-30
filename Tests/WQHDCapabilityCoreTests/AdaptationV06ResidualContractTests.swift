import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class AdaptationV06ResidualContractTests: XCTestCase {
    func testUnknownFieldRoundTripRequiresExactBytesAndExplicitCandidate() {
        let original = Data("a[unknown]z".utf8)
        let candidate = Data("b[unknown]z".utf8)
        let span = AdaptationRawFieldSpan(fieldID: "future", offset: 1, length: 9)
        let result = AdaptationFormatRoundTripVerifier().verify(original: original, candidate: candidate, spans: [span])
        XCTAssertEqual(result.state, .verified)
    }

    func testUnknownFieldRoundTripRejectsChangedBytes() {
        let original = Data("abcdefgh".utf8)
        let candidate = Data("abcdEfgh".utf8)
        let result = AdaptationFormatRoundTripVerifier().verify(original: original, candidate: candidate,
            spans: [.init(fieldID: "future", offset: 4, length: 4)])
        XCTAssertEqual(result.state, .failed)
    }

    func testUnknownFieldRoundTripRejectsOverlappingOrOutOfRangeSpans() {
        let bytes = Data("abcdefgh".utf8)
        let result = AdaptationFormatRoundTripVerifier().verify(original: bytes, candidate: bytes, spans: [
            .init(fieldID: "a", offset: 1, length: 4),
            .init(fieldID: "b", offset: 3, length: 3)
        ])
        XCTAssertEqual(result.state, .failed)
    }

    func testSemanticRulesAreOpaqueAndUnregisteredRulesRemainUnknown() {
        let registry = AdaptationSemanticRuleRegistry(registrations: [])
        let result = registry.evaluate(ruleIDs: ["rule.not.registered"], value: .bool(true),
            schemaVersion: "1", profileRevision: 1, container: "JSON")
        XCTAssertEqual(result.status, .unknown)
        XCTAssertEqual(result.outcomes["rule.not.registered"], .unknown)
    }

    func testSemanticRuleRegistryExecutesOnlyRegisteredApplicationRule() {
        let registry = AdaptationSemanticRuleRegistry(registrations: [
            .init(ruleID: "fixture.rule", implementationVersion: "1",
                  supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], supportedContainers: ["JSON"],
                  evaluator: { value in value.boolValue == true ? .pass : .fail })
        ])
        let result = registry.evaluate(ruleIDs: ["fixture.rule"], value: .bool(true),
            schemaVersion: "1", profileRevision: 1, container: "JSON")
        XCTAssertEqual(result.status, .pass)
    }

    func testDuplicateSemanticRuleRegistrationIsUnknown() {
        let rule = AdaptationSemanticRuleRegistration(ruleID: "duplicate", implementationVersion: "1",
            supportedSchemaVersions: ["1"], supportedProfileRevisions: [1], supportedContainers: ["JSON"], evaluator: { _ in .pass })
        let registry = AdaptationSemanticRuleRegistry(registrations: [rule, rule])
        XCTAssertEqual(registry.evaluate(ruleIDs: ["duplicate"], value: .null,
            schemaVersion: "1", profileRevision: 1, container: "JSON").status, .unknown)
    }

    func testCompressionDeclarationMustMatchInspection() {
        let inspector = AdaptationCompressionEvidenceInspector { _, _ in
            .init(observation: .compressed, basis: "synthetic detector")
        }
        let result = inspector.inspect(Data([1, 2, 3]), container: "JSON")
        XCTAssertEqual(inspector.matchesDeclaredState("NONE", inspection: result), false)
        XCTAssertEqual(inspector.matchesDeclaredState("UNKNOWN", inspection: result), nil)
    }

    func testPathLocationNeverGrantsAccessAndRejectsAbsolutePaths() {
        let relative = AdaptationPathLocation(locationType: .appGroupRelative, relativeLocator: "Library/Preferences")
        XCTAssertTrue(relative.isStructurallyValid)
        XCTAssertFalse(relative.grantsAccess)
        let absolute = AdaptationPathLocation(locationType: .containerRelative, relativeLocator: "/var/mobile")
        XCTAssertFalse(absolute.isStructurallyValid)
        let unknown = AdaptationPathLocation(locationType: .unknownLocation, relativeLocator: nil)
        XCTAssertTrue(unknown.isStructurallyValid)
        XCTAssertFalse(unknown.grantsAccess)
    }

    func testRecommendationPresentationIsStableAndAdvisoryOnly() {
        let source = AdaptationFeatureGraphDefinition(featureID: "feature.z", keys: [],
            recommends: ["feature.b", "feature.a"])
        let mapped = AdaptationRecommendationPresentationMapper.map([source], hasObservationContext: false)
        XCTAssertEqual(mapped.items.map(\.recommendedFeatureID), ["feature.a", "feature.b"])
        XCTAssertTrue(mapped.items.allSatisfy(\.advisory))
        XCTAssertTrue(mapped.isAdvisoryOnly)
        XCTAssertTrue(mapped.items.allSatisfy { $0.state == .contextUnknown })
    }

    func testUnknownFieldRoundTripSupportsRelocatedCandidateSpan() {
        let original = Data("a[unknown]z".utf8)
        let candidate = Data("known-prefix-[unknown]".utf8)
        let result = AdaptationFormatRoundTripVerifier().verify(original: original, candidate: candidate,
            originalSpans: [.init(fieldID: "future", offset: 1, length: 9)],
            candidateSpans: [.init(fieldID: "future", offset: 13, length: 9)])
        XCTAssertEqual(result.state, .verified)
    }

    func testNoRoundTripCandidateNeverProducesVerification() {
        let result = AdaptationFormatRoundTripVerifier().verify(original: Data("x".utf8),
            candidate: Data("x".utf8), spans: [])
        XCTAssertEqual(result.state, .unknown)
    }

    func testProfileEvidenceBindingBlocksDifferentBuild() {
        let scope = TargetScope(targetID: "target", platform: .known("iOS"),
            bundleID: .known("com.example.app"), appVersion: .known("1.0"),
            appBuild: .known("10"), osVersion: .known("27.0"), osBuild: .known("24A"),
            distributionChannel: .appStore, installationMode: .standaloneOfficialApp,
            architecture: .arm64)
        let otherScope = TargetScope(targetID: "target", platform: .known("iOS"),
            bundleID: .known("com.example.app"), appVersion: .known("1.0"),
            appBuild: .known("11"), osVersion: .known("27.0"), osBuild: .known("24A"),
            distributionChannel: .appStore, installationMode: .standaloneOfficialApp,
            architecture: .arm64)
        let record = EvidenceRecord(evidenceID: "format-evidence", evidenceType: .syntheticTest,
            grade: .e3, result: .pass, scope: scope,
            sourceLocator: EvidenceSourceLocator(kind: .syntheticArtifact,
                artifactSHA256: String(repeating: "a", count: 64), methodSummary: "synthetic fixture"),
            observedAt: Date(timeIntervalSince1970: 1), reviewer: "fixture")
        let result = AdaptationFormatEvidenceBindingValidator().validate(
            profileID: "format-1", evidenceRefs: ["format-evidence"],
            packageEvidenceIDs: ["format-evidence"], records: [record],
            acceptedLedgerEvidenceIDs: ["format-evidence"], expectedScope: otherScope)
        XCTAssertEqual(result.status, .blocked)
    }

    func testProfileEvidenceBindingAcceptsExactLedgerScope() {
        let scope = TargetScope(targetID: "target", platform: .known("iOS"),
            bundleID: .known("com.example.app"), appVersion: .known("1.0"),
            appBuild: .known("10"), osVersion: .known("27.0"), osBuild: .known("24A"),
            distributionChannel: .appStore, installationMode: .standaloneOfficialApp,
            architecture: .arm64)
        let record = EvidenceRecord(evidenceID: "format-evidence", evidenceType: .syntheticTest,
            grade: .e3, result: .pass, scope: scope,
            sourceLocator: EvidenceSourceLocator(kind: .syntheticArtifact,
                artifactSHA256: String(repeating: "a", count: 64), methodSummary: "synthetic fixture"),
            observedAt: Date(timeIntervalSince1970: 1), reviewer: "fixture")
        let result = AdaptationFormatEvidenceBindingValidator().validate(
            profileID: "format-1", evidenceRefs: ["format-evidence"],
            packageEvidenceIDs: ["format-evidence"], records: [record],
            acceptedLedgerEvidenceIDs: ["format-evidence"], expectedScope: scope)
        XCTAssertEqual(result.status, .pass)
        XCTAssertEqual(result.boundEvidenceIDs, ["format-evidence"])
    }

    func testSemanticRuleRevisionMismatchRemainsUnknown() {
        let registry = AdaptationSemanticRuleRegistry(registrations: [
            .init(ruleID: "fixture.rule", implementationVersion: "1",
                  supportedSchemaVersions: ["1"], supportedProfileRevisions: [2],
                  supportedContainers: ["JSON"], evaluator: { _ in .pass })
        ])
        let result = registry.evaluate(ruleIDs: ["fixture.rule"], value: .bool(true),
            schemaVersion: "1", profileRevision: 1, container: "JSON")
        XCTAssertEqual(result.status, .unknown)
    }

    func testAllStandardPathLocationKindsAreRepresentableWithoutAccess() {
        XCTAssertEqual(AdaptationPathLocationType.allCases.count, 6)
        for type in AdaptationPathLocationType.allCases where type != .unknownLocation {
            let location = AdaptationPathLocation(locationType: type, relativeLocator: "synthetic/relative")
            XCTAssertTrue(location.isStructurallyValid)
            XCTAssertFalse(location.grantsAccess)
        }
    }

    func testPathLocationRejectsURLHomeAndDrivePaths() {
        for value in ["file:/var/mobile", "https://example.invalid/path", "~/Library", "C:/Windows"] {
            let location = AdaptationPathLocation(locationType: .containerRelative, relativeLocator: value)
            XCTAssertFalse(location.isStructurallyValid)
        }
    }
}
