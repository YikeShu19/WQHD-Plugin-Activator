import Foundation
import XCTest
@testable import WQHDCapabilityCore

final class FeatureCatalogValidatorTests: XCTestCase {
    private func key(_ id: String, _ path: String? = nil,
                     timing: FeatureReadTiming = .applicationLaunch) -> FeatureKeyDefinition {
        FeatureKeyDefinition(keyID: id, keyPath: path ?? id, dataFormat: .propertyListXML,
            storageDomain: .userDefaults, valueKind: .boolean, readTiming: timing)
    }
    private func base() -> FeatureCatalog {
        let keys = [key("k1"), key("k2"), key("k3")]
        let dependency = FeatureKeyDependency(dependencyID: "dep1", featureID: "f1",
            requiredKeyIDs: ["k1", "k2"], policy: .allRequired, rationale: "Both keys are required.")
        let exclusion = FeatureKeyExclusionGroup(exclusionGroupID: "ex1",
            keyIDs: ["k2", "k3"], rationale: "The settings are mutually exclusive.")
        return FeatureCatalog(
            groups: [FeatureGroupDefinition(groupID: "g1", displayName: "Display", featureIDs: ["f1"])],
            features: [FeatureDefinition(featureID: "f1", groupID: "g1", keyIDs: ["k1", "k2", "k3"],
                dependencyIDs: ["dep1"], exclusionGroupIDs: ["ex1"])],
            keys: keys, dependencies: [dependency], exclusionGroups: [exclusion])
    }

    func testValidCatalogAcceptsMultiKeyAllRequiredDependencyAndExclusion() {
        XCTAssertTrue(FeatureCatalogValidator().validate(base()).isValid)
    }
    func testAnyRequiredDependencyIsRepresentable() {
        let d = FeatureKeyDependency(dependencyID: "dep1", featureID: "f1",
            requiredKeyIDs: ["k1", "k3"], policy: .anyRequired, rationale: "Either key is sufficient.")
        let c = FeatureCatalog(
            groups: [FeatureGroupDefinition(groupID: "g1", displayName: "Display", featureIDs: ["f1"])],
            features: [FeatureDefinition(featureID: "f1", groupID: "g1", keyIDs: ["k1", "k3"], dependencyIDs: ["dep1"])],
            keys: [key("k1"), key("k3")], dependencies: [d], exclusionGroups: [])
        XCTAssertTrue(FeatureCatalogValidator().validate(c).isValid)
    }
    func testUnsupportedSchemaFailsClosed() {
        let c = base()
        let invalid = FeatureCatalog(schemaVersion: 2, groups: c.groups, features: c.features,
            keys: c.keys, dependencies: c.dependencies, exclusionGroups: c.exclusionGroups)
        XCTAssertEqual(FeatureCatalogValidator().validate(invalid).issues.map(\.code), [.unsupportedSchema])
    }
    func testDuplicateKeyIDRejected() {
        let c = base()
        let invalid = FeatureCatalog(groups: c.groups, features: c.features,
            keys: c.keys + [key("k1")], dependencies: c.dependencies, exclusionGroups: c.exclusionGroups)
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .duplicateIdentifier })
    }
    func testMissingFeatureKeyReferenceRejected() {
        let c = base()
        let invalid = FeatureCatalog(groups: c.groups,
            features: [FeatureDefinition(featureID: "f1", groupID: "g1", keyIDs: ["missing"])],
            keys: c.keys, dependencies: [], exclusionGroups: [])
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .missingReference })
    }
    func testGroupMembershipMustBeBidirectional() {
        let c = base()
        let invalid = FeatureCatalog(groups: [FeatureGroupDefinition(groupID: "g1", displayName: "Display", featureIDs: [])],
            features: c.features, keys: c.keys, dependencies: c.dependencies, exclusionGroups: c.exclusionGroups)
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .invalidGroup })
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .inconsistentGroupMembership })
    }
    func testDuplicateFeatureMembershipRejected() {
        let c = base()
        let invalid = FeatureCatalog(groups: [FeatureGroupDefinition(groupID: "g1", displayName: "Display", featureIDs: ["f1", "f1"])],
            features: c.features, keys: c.keys, dependencies: c.dependencies, exclusionGroups: c.exclusionGroups)
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .invalidGroup })
    }
    func testDependencyRequiresUniqueKeys() {
        let c = base()
        let d = FeatureKeyDependency(dependencyID: "dep1", featureID: "f1",
            requiredKeyIDs: ["k1", "k1"], policy: .allRequired, rationale: "Duplicate.")
        let invalid = FeatureCatalog(groups: c.groups, features: c.features, keys: c.keys,
            dependencies: [d], exclusionGroups: c.exclusionGroups)
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .invalidDependency })
    }
    func testDependencyMustBeReferencedByItsFeature() {
        let c = base()
        let f = FeatureDefinition(featureID: "f1", groupID: "g1", keyIDs: c.features[0].keyIDs)
        let invalid = FeatureCatalog(groups: c.groups, features: [f], keys: c.keys,
            dependencies: c.dependencies, exclusionGroups: c.exclusionGroups)
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .invalidDependency })
    }
    func testExclusionRequiresAtLeastTwoUniqueKeys() {
        let c = base()
        let x = FeatureKeyExclusionGroup(exclusionGroupID: "ex1", keyIDs: ["k1"], rationale: "Only one.")
        let invalid = FeatureCatalog(groups: c.groups, features: c.features, keys: c.keys,
            dependencies: c.dependencies, exclusionGroups: [x])
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .invalidExclusionGroup })
    }
    func testExclusionKeysMustExistAndBelongToFeature() {
        let c = base()
        let x = FeatureKeyExclusionGroup(exclusionGroupID: "ex1", keyIDs: ["k1", "missing"], rationale: "Conflict.")
        let invalid = FeatureCatalog(groups: c.groups, features: c.features, keys: c.keys,
            dependencies: c.dependencies, exclusionGroups: [x])
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .invalidExclusionGroup })
    }
    func testUnknownReadTimingIsInvalid() {
        let c = base()
        let invalid = FeatureCatalog(groups: c.groups, features: c.features,
            keys: [key("k1", timing: .unknown), c.keys[1], c.keys[2]],
            dependencies: c.dependencies, exclusionGroups: c.exclusionGroups)
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .invalidKey })
    }
    func testUnknownFormatStorageAndValueKindAreInvalid() {
        let bad = FeatureKeyDefinition(keyID: "k1", keyPath: "path", dataFormat: .unknown,
            storageDomain: .unknown, valueKind: .unknown, readTiming: .unknown)
        let c = FeatureCatalog(groups: [FeatureGroupDefinition(groupID: "g1", displayName: "Display", featureIDs: ["f1"])],
            features: [FeatureDefinition(featureID: "f1", groupID: "g1", keyIDs: ["k1"])],
            keys: [bad], dependencies: [], exclusionGroups: [])
        XCTAssertTrue(FeatureCatalogValidator().validate(c).issues.contains { $0.code == .invalidKey })
    }
    func testFeatureAndGroupIDsMustMatch() {
        let c = base()
        let invalid = FeatureCatalog(groups: c.groups,
            features: [FeatureDefinition(featureID: "f1", groupID: "missing", keyIDs: ["k1"])],
            keys: c.keys, dependencies: [], exclusionGroups: [])
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .invalidFeature })
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .inconsistentGroupMembership })
    }
    func testDependencyReferenceMustExist() {
        let invalid = FeatureCatalog(
            groups: [FeatureGroupDefinition(groupID: "g1", displayName: "Display", featureIDs: ["f1"])],
            features: [FeatureDefinition(featureID: "f1", groupID: "g1", keyIDs: ["k1"], dependencyIDs: ["missing"])],
            keys: [key("k1")], dependencies: [], exclusionGroups: [])
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .missingReference })
    }
    func testFeatureMustReferenceExistingExclusionGroup() {
        let invalid = FeatureCatalog(
            groups: [FeatureGroupDefinition(groupID: "g1", displayName: "Display", featureIDs: ["f1"])],
            features: [FeatureDefinition(featureID: "f1", groupID: "g1", keyIDs: ["k1"], exclusionGroupIDs: ["missing"])],
            keys: [key("k1")], dependencies: [], exclusionGroups: [])
        XCTAssertTrue(FeatureCatalogValidator().validate(invalid).issues.contains { $0.code == .missingReference })
    }
    func testCatalogRoundTripsCodable() throws {
        let c = base()
        XCTAssertEqual(try JSONDecoder().decode(FeatureCatalog.self, from: JSONEncoder().encode(c)), c)
    }
    func testIssueOrderingIsDeterministic() {
        let c = FeatureCatalog(schemaVersion: 99, groups: [], features: [], keys: [], dependencies: [], exclusionGroups: [])
        XCTAssertEqual(FeatureCatalogValidator().validate(c).issues, FeatureCatalogValidator().validate(c).issues)
    }
    func testLargeCatalogFailsResourceBudget() {
        let keys = (0..<2049).map { key("k\($0)") }
        let c = FeatureCatalog(groups: [], features: [], keys: keys, dependencies: [], exclusionGroups: [])
        XCTAssertTrue(FeatureCatalogValidator().validate(c).issues.contains { $0.code == .resourceBudgetExceeded })
    }
    func testReadTimingAndDataFormatAreIndependent() {
        let a = key("k1", timing: .processLaunch)
        let b = FeatureKeyDefinition(keyID: "k1", keyPath: "k1", dataFormat: .json,
            storageDomain: .file, valueKind: .dictionary, readTiming: .onDemand)
        XCTAssertNotEqual(a.dataFormat, b.dataFormat)
        XCTAssertNotEqual(a.readTiming, b.readTiming)
    }
    func testDeclarativeCatalogDoesNotPromoteCapabilityStatus() {
        let c = base()
        let scope = TargetScope(targetID: "t", platform: .known("iOS"), bundleID: .known("com.example.app"),
            appVersion: .known("1"), appBuild: .known("1"), osVersion: .known("1"), osBuild: .known("1"),
            distributionChannel: .appStore, installationMode: .standaloneOfficialApp, architecture: .arm64)
        let decision = CapabilityStatusDeriver().derive(
            CapabilityAssessmentRequest(featureID: "f1", scope: scope, evidence: []), evaluatedAt: Date())
        XCTAssertTrue(FeatureCatalogValidator().validate(c).isValid)
        XCTAssertEqual(decision.capabilityStatus, .pending)
    }
}
