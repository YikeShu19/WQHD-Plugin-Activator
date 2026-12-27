import Foundation

public enum InspectionEvidenceBasis: String, Codable, Equatable, Sendable {
    case archivePathExtension
    case archiveMemberName
    case machOHeader
    case machOLoadCommand
    case machORuntimeSearchPath
    case machOSymbolTable
    case machOCStringLiteral
}

public enum InspectionEvidenceLevel: String, Codable, Equatable, Sendable {
    case e0 = "E0"
}

public struct InspectionEvidenceLocation: Codable, Equatable, Sendable {
    public let archivePath: String?
    public let archiveSourceIndex: Int?
    public let sliceIndex: Int?
    public let recordIndex: Int?

    public init(archivePath: String? = nil, archiveSourceIndex: Int? = nil,
                sliceIndex: Int? = nil, recordIndex: Int? = nil) {
        self.archivePath = archivePath
        self.archiveSourceIndex = archiveSourceIndex
        self.sliceIndex = sliceIndex
        self.recordIndex = recordIndex
    }
}

public struct InspectionEvidenceReference: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let subject: String
    public let basis: InspectionEvidenceBasis
    public let level: InspectionEvidenceLevel
    public let observedValue: String
    public let limitation: String
    public let location: InspectionEvidenceLocation

    public init(id: String, subject: String, basis: InspectionEvidenceBasis,
                level: InspectionEvidenceLevel = .e0, observedValue: String,
                limitation: String, location: InspectionEvidenceLocation) {
        self.id = id
        self.subject = subject
        self.basis = basis
        self.level = level
        self.observedValue = observedValue
        self.limitation = limitation
        self.location = location
    }
}

public struct InspectionEvidenceIndex: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let maximumReferenceCount = 1_024
    public static let maximumAggregateStringBytes = 1 * 1024 * 1024

    public let schemaVersion: Int
    public let references: [InspectionEvidenceReference]
    public let omittedReferenceCount: Int

    private init(uncheckedReferences references: [InspectionEvidenceReference], omittedReferenceCount: Int) {
        self.schemaVersion = Self.currentSchemaVersion
        self.references = references
        self.omittedReferenceCount = omittedReferenceCount
    }

    public init(references: [InspectionEvidenceReference], omittedReferenceCount: Int = 0) throws {
        self.init(uncheckedReferences: references, omittedReferenceCount: omittedReferenceCount)
        try validate(archiveTree: nil, machOAnalysis: nil, validateSources: false)
    }

    private static func headerValue(_ slice: MachOSliceAnalysis) -> String {
        "cpuType=\(slice.cpuType);cpuSubtype=\(slice.cpuSubtype);fileType=\(slice.fileType);bits=\(slice.is64Bit ? 64 : 32);byteOrder=\(slice.byteOrder.rawValue);loadCommands=\(slice.loadCommandCount)"
    }

    static func build(archiveTree: ArchiveTree?, machOAnalysis: MachOAnalysis?) -> InspectionEvidenceIndex {
        var references: [InspectionEvidenceReference] = []
        var omitted = 0
        var aggregateStringBytes = 0

        func append(subject: String, basis: InspectionEvidenceBasis, observedValue: String,
                    limitation: String, location: InspectionEvidenceLocation) {
            let identifier = String(format: "evidence.%04d", references.count + 1)
            let addedBytes = identifier.utf8.count + subject.utf8.count + observedValue.utf8.count +
                limitation.utf8.count + (location.archivePath?.utf8.count ?? 0)
            let total = aggregateStringBytes.addingReportingOverflow(addedBytes)
            guard references.count < maximumReferenceCount, !total.overflow,
                  total.partialValue <= maximumAggregateStringBytes else {
                omitted += 1
                return
            }
            aggregateStringBytes = total.partialValue
            references.append(InspectionEvidenceReference(
                id: identifier,
                subject: subject,
                basis: basis,
                observedValue: observedValue,
                limitation: limitation,
                location: location
            ))
        }

        if let archiveTree {
            for node in archiveTree.nodes {
                guard let sourceIndex = node.sourceIndex else { continue }
                if let classification = node.fileClassification, !classification.observedValue.isEmpty {
                    append(
                        subject: "archive.fileClassification",
                        basis: .archivePathExtension,
                        observedValue: classification.observedValue,
                        limitation: "仅依据归档路径/成员名称扩展名推断；未读取条目内容，不代表内容格式或可执行性。",
                        location: InspectionEvidenceLocation(archivePath: node.path, archiveSourceIndex: sourceIndex)
                    )
                } else if node.kind == .archiveMember {
                    append(
                        subject: "archive.memberName",
                        basis: .archiveMemberName,
                        observedValue: node.path,
                        limitation: "仅观察到ar外层成员名称和声明长度；未读取或解包成员内容。",
                        location: InspectionEvidenceLocation(archivePath: node.path, archiveSourceIndex: sourceIndex)
                    )
                }
            }
        }

        if let machOAnalysis {
            for (sliceIndex, slice) in machOAnalysis.slices.enumerated() {
                append(
                    subject: "machO.sliceHeader",
                    basis: .machOHeader,
                    observedValue: Self.headerValue(slice),
                    limitation: "仅为静态Mach-O头部与切片元数据；不证明目标进程加载或执行该切片。",
                    location: InspectionEvidenceLocation(sliceIndex: sliceIndex)
                )
                for (recordIndex, dependency) in slice.dependencies.enumerated() {
                    append(
                        subject: "machO.dependency",
                        basis: .machOLoadCommand,
                        observedValue: dependency.installName,
                        limitation: "来自静态Load Command名称字段；不证明依赖存在、解析成功或运行时加载。",
                        location: InspectionEvidenceLocation(sliceIndex: sliceIndex, recordIndex: recordIndex)
                    )
                }
                for (recordIndex, path) in slice.runtimeSearchPaths.enumerated() {
                    append(
                        subject: "machO.runtimeSearchPath",
                        basis: .machORuntimeSearchPath,
                        observedValue: path,
                        limitation: "来自静态LC_RPATH字段；不证明该路径可访问或运行时解析结果。",
                        location: InspectionEvidenceLocation(sliceIndex: sliceIndex, recordIndex: recordIndex)
                    )
                }
                for (recordIndex, symbol) in slice.symbols.enumerated() {
                    append(
                        subject: "machO.symbol",
                        basis: .machOSymbolTable,
                        observedValue: symbol,
                        limitation: "仅为静态符号表名称线索；不证明符号被调用、可达或对应特定功能。",
                        location: InspectionEvidenceLocation(sliceIndex: sliceIndex, recordIndex: recordIndex)
                    )
                }
                for (letRecordIndex, literal) in (slice.stringLiterals ?? []).enumerated() {
                    append(
                        subject: "machO.cStringLiteral",
                        basis: .machOCStringLiteral,
                        observedValue: literal.value,
                        limitation: "仅为__cstring区段中的静态可打印字符串；不证明该常量被引用、调用或用于运行时行为。",
                        location: InspectionEvidenceLocation(sliceIndex: sliceIndex, recordIndex: letRecordIndex)
                    )
                }
            }
        }
        return InspectionEvidenceIndex(uncheckedReferences: references, omittedReferenceCount: omitted)
    }

    public func validate(archiveTree: ArchiveTree?, machOAnalysis: MachOAnalysis?) throws {
        try validate(archiveTree: archiveTree, machOAnalysis: machOAnalysis, validateSources: true)
    }

    private func validate(archiveTree: ArchiveTree?, machOAnalysis: MachOAnalysis?, validateSources: Bool) throws {
        guard schemaVersion == Self.currentSchemaVersion,
              references.count <= Self.maximumReferenceCount,
              omittedReferenceCount >= 0,
              omittedReferenceCount <= 100_000,
              Set(references.map(\.id)).count == references.count else {
            throw StaticInspectionError.malformed("证据索引Schema、数量或ID无效")
        }
        var aggregate = 0
        for reference in references {
            let location = reference.location
            guard !reference.id.isEmpty, reference.id.utf8.count <= 64,
                  !reference.subject.isEmpty, reference.subject.utf8.count <= 128,
                  !reference.observedValue.isEmpty, reference.observedValue.utf8.count <= 4096,
                  !reference.limitation.isEmpty, reference.limitation.utf8.count <= 512,
                  (location.archivePath?.utf8.count ?? 0) <= 4096 else {
                throw StaticInspectionError.malformed("证据索引字符串字段无效或超过上限")
            }
            let bytes = reference.id.utf8.count + reference.subject.utf8.count +
                reference.observedValue.utf8.count + reference.limitation.utf8.count +
                (location.archivePath?.utf8.count ?? 0)
            let total = aggregate.addingReportingOverflow(bytes)
            guard !total.overflow, total.partialValue <= Self.maximumAggregateStringBytes else {
                throw StaticInspectionError.malformed("证据索引累计字符串超过资源预算")
            }
            aggregate = total.partialValue

            switch reference.basis {
            case .archivePathExtension, .archiveMemberName:
                guard let path = location.archivePath, !path.isEmpty,
                      let sourceIndex = location.archiveSourceIndex, sourceIndex >= 0,
                      location.sliceIndex == nil, location.recordIndex == nil else {
                    throw StaticInspectionError.malformed("归档证据来源定位无效")
                }
                if validateSources {
                    guard let node = archiveTree?.nodes.first(where: {
                        $0.path == path && $0.sourceIndex == sourceIndex
                    }) else {
                        throw StaticInspectionError.malformed("证据索引引用不存在的归档条目")
                    }
                    if reference.basis == .archivePathExtension {
                        guard reference.subject == "archive.fileClassification",
                              node.fileClassification?.observedValue == reference.observedValue,
                              node.fileClassification?.basis == .pathExtension else {
                            throw StaticInspectionError.malformed("路径后缀证据与归档分类不一致")
                        }
                    } else {
                        guard reference.subject == "archive.memberName",
                              node.kind == .archiveMember && node.path == reference.observedValue else {
                            throw StaticInspectionError.malformed("ar成员名称证据与来源不一致")
                        }
                    }
                }
            case .machOHeader:
                guard let sliceIndex = location.sliceIndex, sliceIndex >= 0,
                      location.archivePath == nil, location.archiveSourceIndex == nil,
                      location.recordIndex == nil else {
                    throw StaticInspectionError.malformed("Mach-O头部证据来源定位无效")
                }
                if validateSources {
                    guard let analysis = machOAnalysis, analysis.slices.indices.contains(sliceIndex),
                          reference.subject == "machO.sliceHeader",
                          reference.observedValue == Self.headerValue(analysis.slices[sliceIndex]) else {
                        throw StaticInspectionError.malformed("Mach-O头部证据与结构化切片不一致")
                    }
                }
            case .machOLoadCommand, .machORuntimeSearchPath, .machOSymbolTable, .machOCStringLiteral:
                guard let sliceIndex = location.sliceIndex, sliceIndex >= 0,
                      let recordIndex = location.recordIndex, recordIndex >= 0,
                      location.archivePath == nil, location.archiveSourceIndex == nil else {
                    throw StaticInspectionError.malformed("Mach-O记录证据来源定位无效")
                }
                if validateSources {
                    guard let analysis = machOAnalysis, analysis.slices.indices.contains(sliceIndex) else {
                        throw StaticInspectionError.malformed("Mach-O记录证据引用不存在的切片")
                    }
                    let slice = analysis.slices[sliceIndex]
                    let sourceValue: String?
                    switch reference.basis {
                    case .machOLoadCommand:
                        guard reference.subject == "machO.dependency" else {
                            throw StaticInspectionError.malformed("Mach-O依赖证据主题无效")
                        }
                        sourceValue = slice.dependencies.indices.contains(recordIndex) ? slice.dependencies[recordIndex].installName : nil
                    case .machORuntimeSearchPath:
                        guard reference.subject == "machO.runtimeSearchPath" else {
                            throw StaticInspectionError.malformed("Mach-O RPATH证据主题无效")
                        }
                        sourceValue = slice.runtimeSearchPaths.indices.contains(recordIndex) ? slice.runtimeSearchPaths[recordIndex] : nil
                    case .machOCStringLiteral:
                        guard reference.subject == "machO.cStringLiteral" else {
                            throw StaticInspectionError.malformed("Mach-O字符串常量证据主题无效")
                        }
                        sourceValue = slice.stringLiterals?.indices.contains(recordIndex) == true ?
                            slice.stringLiterals?[recordIndex].value : nil
                    case .machOSymbolTable:
                        guard reference.subject == "machO.symbol" else {
                            throw StaticInspectionError.malformed("Mach-O符号证据主题无效")
                        }
                        sourceValue = slice.symbols.indices.contains(recordIndex) ? slice.symbols[recordIndex] : nil
                    default:
                        sourceValue = nil
                    }
                    guard sourceValue == reference.observedValue else {
                        throw StaticInspectionError.malformed("Mach-O证据记录与结构化来源不一致")
                    }
                }
            }
        }
    }
}
