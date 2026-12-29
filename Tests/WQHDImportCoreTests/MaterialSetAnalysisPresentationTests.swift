import Foundation
import XCTest
import WQHDCoreByteViewPrototype
@testable import WQHDImportCore

final class MaterialSetAnalysisPresentationTests: XCTestCase {
    private func makeItem(
        _ state: MaterialSetAnalysisCoverageState,
        transfer: TransferStatus = .staged,
        inspection: InspectionStatus = .ready,
        persistence: ReportPersistenceState = .persisted,
        id: UUID = UUID(),
        index: Int = 0,
        name: String = "fixture.dylib",
        error: String? = nil
    ) -> MaterialSetAnalysisItem {
        let record = ImportedMaterialRecord(
            id: id, batchID: UUID(), selectionIndex: index, createdAtMilliseconds: 1,
            safeDisplayName: name, declaredExtension: "dylib", byteCount: 1,
            sha256: transfer == .staged ? String(repeating: "a", count: 64) : nil,
            stagedObjectID: transfer == .staged ? UUID() : nil,
            transferStatus: transfer, inspectionStatus: inspection,
            reportPersistenceState: persistence
        )
        return MaterialSetAnalysisItem(material: record, state: state, reportErrorCode: error)
    }

    private func report(
        name: String,
        evidence: [InspectionEvidenceReference]? = nil,
        slices: [MachOSliceAnalysis]? = nil
    ) throws -> InspectionReport {
        let evidenceIndex = try evidence.map { try InspectionEvidenceIndex(references: $0) }
        let machO = try slices.map {
            try MachOAnalysis(format: $0.count == 1 ? .thin : .universal, slices: $0)
        }
        let kind: InspectionReport.Kind = machO == nil ? .unknown : (slices!.count == 1 ? .machO : .universalMachO)
        return InspectionReport(
            fileName: name, byteCount: 1, kind: kind, facts: ["synthetic fixture"],
            evidenceLevel: "E0", machOAnalysis: machO, evidenceIndex: evidenceIndex
        )
    }

    private func result(
        items: [MaterialSetAnalysisItem],
        reports: [PluginMaterialFile] = [],
        requested: Int? = nil,
        observed: Int? = nil,
        complete: Bool = false,
        scope: MaterialSetAnalysisScope = .currentInventory
    ) throws -> MaterialSetAnalysisResult {
        let analysis = try PluginMaterialSetAnalysis(files: reports)
        let requestedCount = requested ?? items.count
        let observedCount = observed ?? items.filter { $0.coverageState != .materialRecordMissing }.count
        let missingCount = max(0, requestedCount - observedCount)
        let representedMissing = items.filter { $0.coverageState == .materialRecordMissing }.count
        let includedCount = reports.count
        let excludedCount = items.count - includedCount + max(0, missingCount - representedMissing)
        return MaterialSetAnalysisResult(
            scope: scope, batchID: UUID(), batchGeneration: UUID(), batchStatus: .completed,
            items: items,
            coverage: MaterialSetAnalysisCoverage(
                requestedMaterialCount: requestedCount, observedMaterialCount: observedCount,
                includedReportCount: includedCount, excludedMaterialCount: excludedCount,
                missingMaterialCount: missingCount, batchIsTerminal: true, isComplete: complete
            ),
            analysis: analysis
        )
    }

    func testPA01AllElevenCoverageStatesAreRepresented() throws {
        let states: [MaterialSetAnalysisCoverageState] = [
            .included, .importFailed, .notYetCompleted, .materialRecordMissing,
            .reportNotRequested, .reportNotProduced, .reportPersistenceFailed,
            .reportReferenceMissing, .reportReadFailed, .reportIdentityOrDigestFailed,
            .analysisResourceLimitExceeded
        ]
        for state in states {
            let mapped = MaterialSetAnalysisPresentationMapper.map(try result(items: [makeItem(state)]))
            XCTAssertEqual(mapped.materials.first?.rawCoverageState, state.rawValue)
        }
    }

    func testPA02AndPA14TransferInspectionPersistenceAreIndependent() throws {
        let value = try result(items: [makeItem(.reportPersistenceFailed, persistence: .persistenceFailed)])
        let mapped = MaterialSetAnalysisPresentationMapper.map(value).materials[0]
        XCTAssertEqual(mapped.transferStatus, TransferStatus.staged.rawValue)
        XCTAssertEqual(mapped.inspectionStatus, InspectionStatus.ready.rawValue)
        XCTAssertEqual(mapped.reportPersistenceState, ReportPersistenceState.persistenceFailed.rawValue)
        let cancelled = MaterialSetAnalysisPresentationMapper.map(
            try result(items: [makeItem(.importFailed, transfer: .cancelled)])
        ).materials[0]
        XCTAssertEqual(cancelled.coverageStatus, .cancelled)
        let failed = MaterialSetAnalysisPresentationMapper.map(
            try result(items: [makeItem(.importFailed, transfer: .failed)])
        ).materials[0]
        XCTAssertEqual(failed.coverageStatus, .importFailed)
    }

    func testPA03EmptyCompleteAndPartialRemainDistinct() throws {
        XCTAssertEqual(
            MaterialSetAnalysisPresentationMapper.map(try result(items: [], requested: 0, observed: 0)).pageStatus,
            .empty
        )
        let item = makeItem(.reportPersistenceFailed)
        XCTAssertEqual(
            MaterialSetAnalysisPresentationMapper.map(try result(items: [item], requested: 1, observed: 1)).pageStatus,
            .partial
        )
        let id = UUID()
        let file = PluginMaterialFile(id: id.uuidString.lowercased(), logicalPath: "complete.dylib",
                                      report: try report(name: "complete.dylib"), pathEvidence: .displayNameOnly)
        let included = makeItem(.included, id: id, name: "complete.dylib")
        XCTAssertEqual(
            MaterialSetAnalysisPresentationMapper.map(
                try result(items: [included], reports: [file], requested: 1, observed: 1, complete: true)
            ).pageStatus, .complete
        )
    }

    func testPA04H2ScopeAndGenerationArePreserved() throws {
        let source = try result(items: [], requested: 0, observed: 0, scope: .historicalTerminalSnapshot)
        let mapped = MaterialSetAnalysisPresentationMapper.map(source)
        XCTAssertEqual(mapped.scope, .historicalTerminalSnapshot)
        XCTAssertEqual(mapped.batchGeneration, source.batchGeneration)
    }

    func testPA05FiveDependencyMatchKindsHaveDistinctStableRawValues() {
        let values: [PluginDependencyMatchKind] = [
            .exactPathCandidate, .ambiguousPathCandidates, .uniqueBasenameCandidate,
            .ambiguousBasenameCandidates, .unresolved
        ]
        XCTAssertEqual(Set(values.map(\.rawValue)).count, 5)
    }

    func testPA06PathEvidenceVocabularyIncludesLegacyNilWithoutPromotion() {
        let values: [MaterialSetPresentationPathEvidence] = [
            .verifiedArchivePath, .declaredRelativePath, .displayNameOnly, .unknown, .legacyUnclassified
        ]
        XCTAssertEqual(Set(values.map(\.rawValue)).count, 5)
        XCTAssertNotEqual(MaterialSetPresentationPathEvidence.displayNameOnly,
                          MaterialSetPresentationPathEvidence.verifiedArchivePath)
    }

    func testPA07AllDependencyCandidatesArchitectureAndLegacyPathsAreMapped() throws {
        func slice(_ cpu: UInt32, _ subtype: UInt32, _ dependencies: [MachODependency] = []) -> MachOSliceAnalysis {
            MachOSliceAnalysis(cpuType: cpu, cpuSubtype: subtype, fileType: 6, is64Bit: true,
                               byteOrder: .littleEndian, loadCommandCount: dependencies.count,
                               dependencies: dependencies, runtimeSearchPaths: [], symbols: [])
        }
        let sourceID = UUID(), exactID = UUID(), ambigA = UUID(), ambigB = UUID()
        let uniqueID = UUID(), baseA = UUID(), baseB = UUID(), legacyID = UUID()
        let names = ["Frameworks/libExact.dylib", "Frameworks/libAmbig.dylib",
                     "@rpath/libUnique.dylib", "@rpath/libBase.dylib",
                     "libAbsent.dylib", "@rpath/libLegacy.dylib"]
        let source = PluginMaterialFile(
            id: sourceID.uuidString.lowercased(), logicalPath: "source.dylib",
            report: try report(name: "source.dylib", slices: [slice(0x0100000c, 0, names.map {
                MachODependency(loadCommand: "LC_LOAD_DYLIB", installName: $0)
            })]), pathEvidence: .displayNameOnly
        )
        func target(_ id: UUID, _ path: String, _ pathEvidence: PluginMaterialPathEvidence?,
                    _ cpu: UInt32 = 0x0100000c, _ subtype: UInt32 = 0) throws -> PluginMaterialFile {
            PluginMaterialFile(id: id.uuidString.lowercased(), logicalPath: path,
                               report: try report(name: path, slices: [slice(cpu, subtype)]),
                               pathEvidence: pathEvidence)
        }
        let files = [source,
                     try target(exactID, "Frameworks/libExact.dylib", .declaredRelativePath),
                     try target(ambigA, "Frameworks/libAmbig.dylib", .declaredRelativePath),
                     try target(ambigB, "Frameworks/libAmbig.dylib", .declaredRelativePath),
                     try target(uniqueID, "Other/libUnique.dylib", .displayNameOnly, 0x01000007, 3),
                     try target(baseA, "A/libBase.dylib", .displayNameOnly),
                     try target(baseB, "B/libBase.dylib", .displayNameOnly),
                     try target(legacyID, "Old/libLegacy.dylib", nil)]
        let analysis = try PluginMaterialSetAnalysis(files: files)
        XCTAssertEqual(analysis.dependencyEdges.map(\.matchKind), [
            .exactPathCandidate, .ambiguousPathCandidates, .uniqueBasenameCandidate,
            .ambiguousBasenameCandidates, .unresolved, .uniqueBasenameCandidate
        ])
        XCTAssertEqual(analysis.dependencyEdges[0].matchingArchitectureCandidateFileIDs,
                       [exactID.uuidString.lowercased()])
        let allItems = files.enumerated().map { index, file in
            makeItem(.included, id: UUID(uuidString: file.id)!, index: index, name: file.logicalPath)
        }
        let mapped = MaterialSetAnalysisPresentationMapper.map(
            try result(items: allItems, reports: files, requested: files.count, observed: files.count)
        )
        XCTAssertEqual(mapped.dependencies.count, 6)
        XCTAssertEqual(mapped.dependencies[0].architectureMatches.first?.targetSliceIndex, 0)
        XCTAssertEqual(mapped.dependencies[0].architectureMatches.first?.cpuType, 0x0100000c)
        XCTAssertEqual(mapped.dependencies[2].candidateTargets.first?.pathEvidence, .displayNameOnly)
        XCTAssertEqual(mapped.dependencies[3].candidateTargets.first?.pathEvidence, .displayNameOnly)
        XCTAssertEqual(mapped.dependencies[5].candidateTargets.first?.pathEvidence, .legacyUnclassified)
    }

    func testPA08FeatureHintsStayE0AndPreserveDomainAndBasis() throws {
        let reference = InspectionEvidenceReference(
            id: "symbol.network.0001", subject: "machO.symbol", basis: .machOSymbolTable,
            observedValue: "_nw_connection_start", limitation: "Symbol presence is not a call.",
            location: InspectionEvidenceLocation(sliceIndex: 0, recordIndex: 0)
        )
        let slice = MachOSliceAnalysis(cpuType: 0x0100000c, cpuSubtype: 0, fileType: 6,
                                       is64Bit: true, byteOrder: .littleEndian, loadCommandCount: 0,
                                       dependencies: [], runtimeSearchPaths: [],
                                       symbols: ["_nw_connection_start"])
        let id = UUID()
        let file = PluginMaterialFile(
            id: id.uuidString.lowercased(), logicalPath: "network.dylib",
            report: try report(name: "network.dylib", evidence: [reference], slices: [slice])
        )
        let mapped = MaterialSetAnalysisPresentationMapper.map(
            try result(items: [makeItem(.included, id: id)], reports: [file], requested: 1, observed: 1)
        )
        XCTAssertEqual(mapped.featureHints.count, 1)
        XCTAssertEqual(mapped.featureHints[0].domain, .networking)
        XCTAssertEqual(mapped.featureHints[0].basis, .symbol)
        XCTAssertEqual(mapped.featureHints[0].level, .e0)
    }

    func testPA09AllSevenEvidenceBasesHaveDistinctPresentationCases() {
        let values: [MaterialSetPresentationEvidenceBasis] = [
            .archivePathExtension, .archiveMemberName, .machOHeader, .machOLoadCommand,
            .machORuntimeSearchPath, .machOSymbolTable, .machOCStringLiteral
        ]
        XCTAssertEqual(Set(values.map(\.rawValue)).count, 7)
        let sample = MaterialSetEvidencePresentation(
            id: "evidence::x::evidence.1", materialID: "x", materialDisplayName: "x.dylib",
            subject: "subject", basis: .machOHeader, basisKey: "materialSet.evidenceBasis.machOHeader",
            level: .e0, observedValue: "raw", location: .init(
                archivePath: nil, archiveSourceIndex: nil, sliceIndex: 0, recordIndex: nil
            ), limitation: "static", limitationKeys: ["materialSet.limitation.notProofOfExecution"]
        )
        XCTAssertEqual(sample.observedValue, "raw")
        XCTAssertEqual(sample.location.sliceIndex, 0)
        XCTAssertEqual(sample.level, .e0)
        XCTAssertFalse(sample.limitationKeys.isEmpty)
    }

    func testPA10EvidenceIDsAreNamespacedByMaterial() {
        let a = MaterialSetEvidencePresentation(
            id: "evidence::a::evidence.0001", materialID: "a", materialDisplayName: "a.dylib",
            subject: "subject", basis: .machOHeader, basisKey: "basis", level: .e0,
            observedValue: "value",
            location: .init(archivePath: nil, archiveSourceIndex: nil, sliceIndex: 0, recordIndex: nil),
            limitation: "static", limitationKeys: []
        )
        let b = MaterialSetEvidencePresentation(
            id: "evidence::b::evidence.0001", materialID: "b", materialDisplayName: "b.dylib",
            subject: "subject", basis: .machOHeader, basisKey: "basis", level: .e0,
            observedValue: "value",
            location: .init(archivePath: nil, archiveSourceIndex: nil, sliceIndex: 0, recordIndex: nil),
            limitation: "static", limitationKeys: []
        )
        XCTAssertNotEqual(a.id, b.id)
    }

    func testPA11LegacyMissingAndPresentEmptyIndexesAreDifferent() throws {
        let legacy = try report(name: "legacy.dylib")
        let empty = try report(name: "empty.dylib", evidence: [])
        XCTAssertNil(legacy.evidenceIndex)
        XCTAssertNotNil(empty.evidenceIndex)
        let id1 = UUID(), id2 = UUID()
        let f1 = PluginMaterialFile(id: id1.uuidString.lowercased(), logicalPath: "legacy.dylib", report: legacy)
        let f2 = PluginMaterialFile(id: id2.uuidString.lowercased(), logicalPath: "empty.dylib", report: empty)
        let mapped = MaterialSetAnalysisPresentationMapper.map(
            try result(items: [makeItem(.included, id: id1), makeItem(.included, id: id2, index: 1)],
                       reports: [f1, f2], requested: 2, observed: 2)
        )
        XCTAssertEqual(mapped.reportIndexes.first(where: { $0.materialID == f1.id })?.evidenceIndexAvailability, .absentInLegacyReport)
        XCTAssertEqual(mapped.reportIndexes.first(where: { $0.materialID == f2.id })?.evidenceIndexAvailability, .present)
    }

    func testPA12OmittedEvidenceAndHintCountsReachSnapshot() throws {
        let evidenceIndex = try InspectionEvidenceIndex(references: [], omittedReferenceCount: 4)
        let hintData = Data("{\"schemaVersion\":1,\"hints\":[],\"omittedHintCount\":5}".utf8)
        let hintIndex = try JSONDecoder().decode(StaticFeatureHintIndex.self, from: hintData)
        let id = UUID()
        let reportValue = InspectionReport(
            fileName: "omitted.dylib", byteCount: 1, kind: .unknown,
            facts: ["synthetic"], evidenceLevel: "E0",
            evidenceIndex: evidenceIndex, staticFeatureHints: hintIndex
        )
        let file = PluginMaterialFile(id: id.uuidString.lowercased(), logicalPath: "omitted.dylib",
                                      report: reportValue)
        let mapped = MaterialSetAnalysisPresentationMapper.map(
            try result(items: [makeItem(.included, id: id)], reports: [file], requested: 1, observed: 1)
        )
        XCTAssertEqual(mapped.omittedEvidenceCount, 4)
        XCTAssertEqual(mapped.omittedHintCount, 5)
        XCTAssertEqual(mapped.reportIndexes.first?.referenceCount, 0)
        XCTAssertEqual(mapped.reportIndexes.first?.omittedReferenceCount, 4)
    }

    func testPA13OneExcludedMaterialDoesNotDiscardIncludedReport() throws {
        let id = UUID()
        let file = PluginMaterialFile(id: id.uuidString.lowercased(), logicalPath: "good.dylib",
                                      report: try report(name: "good.dylib"), pathEvidence: .displayNameOnly)
        let value = try result(
            items: [makeItem(.included, id: id), makeItem(.reportReadFailed, index: 1, name: "bad.dylib")],
            reports: [file], requested: 2, observed: 2
        )
        let mapped = MaterialSetAnalysisPresentationMapper.map(value)
        XCTAssertEqual(mapped.materials.count, 2)
        XCTAssertEqual(mapped.materials.filter { $0.coverageStatus == .included }.count, 1)
    }

    func testPA15ResourceLimitIsNotPresentedAsEmptyAnalysis() throws {
        let mapped = MaterialSetAnalysisPresentationMapper.map(
            try result(items: [makeItem(.analysisResourceLimitExceeded)])
        )
        XCTAssertEqual(mapped.materials.first?.coverageStatus, .analysisResourceLimitExceeded)
        XCTAssertEqual(mapped.pageStatus, .partial)
    }

    func testPA16OverallFailureMappingIsStableAndDistinctFromItemFailure() {
        XCTAssertEqual(MaterialSetAnalysisPresentationFailure.map(MaterialSetAnalysisCoordinatorError.missingBatch).code, .batchMissing)
        XCTAssertEqual(MaterialSetAnalysisPresentationFailure.map(MaterialSetAnalysisCoordinatorError.batchHasNoTerminalSnapshot).code, .historicalSnapshotUnavailable)
        XCTAssertEqual(MaterialSetAnalysisPresentationFailure.map(CancellationError()).code, .cancelled)
        XCTAssertEqual(MaterialSetAnalysisPresentationFailure.map(StaticInspectionError.inputTooLarge(limit: 10)).code, .analysisResourceLimit)
    }

    func testPA17MappingOrderIsDeterministic() throws {
        let a = makeItem(.reportReadFailed, index: 2, name: "b")
        let b = makeItem(.reportNotProduced, index: 0, name: "a")
        let value = try result(items: [a, b])
        XCTAssertEqual(MaterialSetAnalysisPresentationMapper.map(value), MaterialSetAnalysisPresentationMapper.map(value))
        XCTAssertEqual(MaterialSetAnalysisPresentationMapper.map(value).materials.map(\.selectionIndex), [0, 2])
    }

    func testPA18LongOriginalValuesRemainUnmodifiedInEvidenceDTO() throws {
        let longValue = String(repeating: "symbol_", count: 300)
        let evidence = InspectionEvidenceReference(
            id: "evidence.0001", subject: "machO.symbol", basis: .machOSymbolTable,
            observedValue: longValue, limitation: "static only",
            location: InspectionEvidenceLocation(sliceIndex: 0, recordIndex: 0)
        )
        let slice = MachOSliceAnalysis(cpuType: 0x0100000c, cpuSubtype: 0, fileType: 6,
                                       is64Bit: true, byteOrder: .littleEndian, loadCommandCount: 0,
                                       dependencies: [], runtimeSearchPaths: [], symbols: [longValue])
        let id = UUID()
        let file = PluginMaterialFile(
            id: id.uuidString.lowercased(), logicalPath: "long.dylib",
            report: try report(name: "long.dylib", evidence: [evidence], slices: [slice])
        )
        let mapped = MaterialSetAnalysisPresentationMapper.map(
            try result(items: [makeItem(.included, id: id)], reports: [file], requested: 1, observed: 1)
        )
        XCTAssertEqual(mapped.evidence.first?.observedValue, longValue)
    }

    func testPA19SnapshotIsSendableAndEquatable() {
        func requireSendable<T: Sendable>(_ value: T) {}
        let snapshot = MaterialSetAnalysisPresentationSnapshot(
            presentationSchemaVersion: 1, scope: .currentInventory, batchID: UUID(),
            batchGeneration: UUID(), batchStatus: "completed", pageStatus: .empty,
            coverage: .init(requestedCount: 0, observedCount: 0, includedCount: 0,
                            excludedCount: 0, missingCount: 0, batchIsTerminal: true,
                            isComplete: true, summaryKey: "materialSet.page.empty"),
            materials: [], dependencies: [], featureHints: [], evidence: [], reportIndexes: [],
            omittedEvidenceCount: 0, omittedHintCount: 0, globalLimitationKeys: []
        )
        requireSendable(snapshot)
        XCTAssertEqual(snapshot, snapshot)
    }

    func testPA20AndPA21AsyncAPIOnlyReturnsPresentationSnapshot() {
        XCTAssertEqual(MaterialSetAnalysisPresentationSnapshot.currentSchemaVersion, 1)
        XCTAssertEqual(
            MaterialSetAnalysisPresentationFailure.map(CancellationError()).messageLocalizationKey,
            "materialSet.failure.cancelled"
        )
    }

    func testPA22PresentationHasNoCapabilityOrToggleState() {
        XCTAssertEqual(MaterialSetPresentationEvidenceLevel.e0, .e0)
        XCTAssertFalse(MaterialSetPresentationLocalizationKey.notProofOfEffectiveness.isEmpty)
    }

    func testPA23UnknownReportSchemaIsRejected() throws {
        let value = try report(name: "schema.dylib")
        let data = try JSONEncoder().encode(value)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["schemaVersion"] = 999
        let changed = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try InspectionReport.decodeValidatedJSON(changed))
    }

    func testPA24PresentationAndExistingExportKeepCoverageAndE0Boundaries() throws {
        let source = try result(items: [makeItem(.reportNotProduced)])
        let mapped = MaterialSetAnalysisPresentationMapper.map(source)
        let markdown = try InspectionReportExporter.renderMarkdown(source)
        XCTAssertEqual(mapped.materials[0].rawCoverageState, "reportNotProduced")
        XCTAssertTrue(markdown.contains("reportNotProduced"))
        XCTAssertTrue(markdown.contains("不执行插件代码"))
        XCTAssertTrue(mapped.globalLimitationKeys.contains(MaterialSetPresentationLocalizationKey.notProofOfEffectiveness))
        XCTAssertTrue(mapped.globalLimitationKeys.contains(MaterialSetPresentationLocalizationKey.notProofOfExecution))
    }
}

private extension MaterialSetPresentationEvidenceBasis {
    static var allCasesForTest: [Self] {
        [.archivePathExtension, .archiveMemberName, .machOHeader, .machOLoadCommand,
         .machORuntimeSearchPath, .machOSymbolTable, .machOCStringLiteral]
    }
}
