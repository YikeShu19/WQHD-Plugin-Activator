import Foundationimport Foundation

public enum InspectionEvidenceBasis: String, Codable, Equatable, Sendable {
    case archivePathExtension
    case archiveMemberName
    case machOHeader
    case machOLoadCommand
    case machORuntimeSearchPath
    case machOSymbolTable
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

    public init(references: [InspectionEvidenceReference], omittedReferenceCount: Int = 0) throws {
        self.schemaVersion = Self.currentSchemaVersion
        self.references = references
        self.omittedReferenceCount = omittedReferenceCount
        try validate(archiveTree: nil, machOAnalysis: nil, validateSources: false)
    }

    static func build(archiveTree: ArchiveTree?, machOAnalysis: MachOAnalysis?) -> InspectionEvidenceIndex {
        var references: [InspectionEvidenceReference] = []
        var omitted = 0

        func append(subject: String, basis: InspectionEvidenceBasis, observedValue: String,
                    limitation: String, location: InspectionEvidenceLocation) {
            guard references.count < maximumReferenceCount else {
                omitted += 1
                return
            }
            references.append(InspectionEvidenceReference(
                id: String(format: "evidence.%04d", references.count + 1),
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
                if let classification = node.fileClassification {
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
                let headerValue = "cpuType=\(slice.cpuType);cpuSubtype=\(slice.cpuSubtype);fileType=\(slice.fileType);bits=\(slice.is64Bit ? 64 : 32);byteOrder=\(slice.byteOrder.rawValue);loadCommands=\(slice.loadCommandCount)"
                append(
                    subject: "machO.sliceHeader",
                    basis: .machOHeader,
                    observedValue: headerValue,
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
            }
        }
        return try! InspectionEvidenceIndex(references: references, omittedReferenceCount: omitted)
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
                  !reference.limitation.isEmpty, reference.limitation.utf8.count <= 512 else {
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
                        guard node.fileClassification?.observedValue == reference.observedValue,
                              node.fileClassification?.basis == .pathExtension else {
                            throw StaticInspectionError.malformed("路径后缀证据与归档分类不一致")
                        }
                    } else {
                        guard node.kind == .archiveMember && node.path == reference.observedValue else {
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
                    guard let analysis = machOAnalysis, analysis.slices.indices.contains(sliceIndex) else {
                        throw StaticInspectionError.malformed("Mach-O头部证据引用不存在的切片")
                    }
                }
            case .machOLoadCommand, .machORuntimeSearchPath, .machOSymbolTable:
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
                        sourceValue = slice.dependencies.indices.contains(recordIndex) ? slice.dependencies[recordIndex].installName : nil
                    case .machORuntimeSearchPath:
                        sourceValue = slice.runtimeSearchPaths.indices.contains(recordIndex) ? slice.runtimeSearchPaths[recordIndex] : nil
                    case .machOSymbolTable:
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


public enum StaticInspectionError: Error, Equatable, CustomStringConvertible {
    case inputTooLarge(limit: Int)
    case truncated(String)
    case malformed(String)
    case unsupported(String)

    public var code: String {
        switch self {
        case .inputTooLarge: return "input_too_large"
        case .truncated: return "truncated"
        case .malformed: return "malformed"
        case .unsupported: return "unsupported"
        }
    }

    public var description: String {
        switch self {
        case .inputTooLarge(let limit): return "输入超过限制（\(limit) 字节）"
        case .truncated(let reason): return "文件被截断：\(reason)"
        case .malformed(let reason): return "文件结构异常：\(reason)"
        case .unsupported(let reason): return "暂不支持：\(reason)"
        }
    }
}

public struct InspectionFinding: Codable, Equatable, Identifiable {
    public let id: String
    public let category: String
    public let message: String

    public init(id: String, category: String, message: String) {
        self.id = id
        self.category = category
        self.message = message
    }
}

public struct InspectionReport: Codable, Equatable {
    public enum Kind: String, Codable {
        case machO = "Mach-O"
        case universalMachO = "Universal Mach-O"
        case arArchive = "ar归档（Deb容器候选）"
        case zipArchive = "ZIP归档"
        case unknown = "未知格式"

        public var code: String {
            switch self {
            case .machO: return "macho"
            case .universalMachO: return "universal_macho"
            case .arArchive: return "ar"
            case .zipArchive: return "zip"
            case .unknown: return "unknown"
            }
        }
    }

    public static let currentSchemaVersion = 1

    /// Decodes a machine-readable report only when its schema is explicitly supported.
    /// Unknown older or newer versions are rejected rather than silently interpreted lossily.
    public static func decodeValidatedJSON(_ data: Data) throws -> InspectionReport {
        guard data.count <= 8 * 1024 * 1024 else {
            throw StaticInspectionError.inputTooLarge(limit: 8 * 1024 * 1024)
        }

        var depth = 0
        var maximumDepth = 0
        var insideString = false
        var escaped = false
        for byte in data {
            if insideString {
                if escaped {
                    escaped = false
                } else if byte == 0x5c {
                    escaped = true
                } else if byte == 0x22 {
                    insideString = false
                }
                continue
            }
            if byte == 0x22 {
                insideString = true
            } else if byte == 0x7b || byte == 0x5b {
                depth += 1
                maximumDepth = max(maximumDepth, depth)
                guard maximumDepth <= 32 else {
                    throw StaticInspectionError.malformed("报告JSON嵌套深度超过32层")
                }
            } else if byte == 0x7d || byte == 0x5d {
                depth = max(0, depth - 1)
            }
        }

        let report: InspectionReport
        do {
            report = try JSONDecoder().decode(InspectionReport.self, from: data)
        } catch {
            throw StaticInspectionError.malformed("报告JSON结构无效")
        }
        guard report.schemaVersion == currentSchemaVersion else {
            throw StaticInspectionError.unsupported("不支持的报告Schema版本：\(report.schemaVersion)")
        }
        try report.validateResourceLimits()
        return report
    }

    private func validateResourceLimits() throws {
        guard byteCount >= 0,
              !fileName.isEmpty,
              !fileName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !evidenceLevel.isEmpty,
              fileName.unicodeScalars.count <= 256,
              evidenceLevel.unicodeScalars.count <= 16,
              facts.count <= 256,
              findings.count <= 256,
              facts.allSatisfy({ $0.unicodeScalars.count <= 4096 }),
              findings.allSatisfy({
                  !$0.id.isEmpty && $0.id.unicodeScalars.count <= 128 &&
                  !$0.category.isEmpty && $0.category.unicodeScalars.count <= 64 &&
                  !$0.message.isEmpty && $0.message.unicodeScalars.count <= 4096
              }) else {
            throw StaticInspectionError.malformed("报告字段超过资源限制或包含无效值")
        }
        if let archiveTree {
            try archiveTree.validate()
            guard (kind == .zipArchive && archiveTree.format == .zip) ||
                  (kind == .arArchive && archiveTree.format == .ar) else {
                throw StaticInspectionError.malformed("报告归档树格式与文件类型不一致")
            }
        }
        if let machOAnalysis {
            try machOAnalysis.validate()
            guard kind == .machO || kind == .universalMachO,
                  (kind == .machO && machOAnalysis.format == .thin) ||
                  (kind == .universalMachO && machOAnalysis.format == .universal) else {
                throw StaticInspectionError.malformed("报告Mach-O结构化分析与文件类型不一致")
            }
        }
        if let evidenceIndex {
            try evidenceIndex.validate(archiveTree: archiveTree, machOAnalysis: machOAnalysis)
        }
        guard Set(findings.map(\.id)).count == findings.count,
              findings.count == facts.count,
              zip(findings, facts).allSatisfy({ pair in
                  pair.0.category == kind.code && pair.0.message == pair.1
              }) else {
            throw StaticInspectionError.malformed("报告facts与findings不一致或Finding ID重复")
        }
    }

    public let schemaVersion: Int
    public let fileName: String
    public let byteCount: Int
    public let kind: Kind
    public let facts: [String]
    public let findings: [InspectionFinding]
    public let evidenceLevel: String
    public let archiveTree: ArchiveTree?
    public let machOAnalysis: MachOAnalysis?
    public let evidenceIndex: InspectionEvidenceIndex?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, fileName, byteCount, kind, facts, findings, evidenceLevel, archiveTree, machOAnalysis, evidenceIndex
    }

    public init(fileName: String, byteCount: Int, kind: Kind, facts: [String], evidenceLevel: String, archiveTree: ArchiveTree? = nil, machOAnalysis: MachOAnalysis? = nil, evidenceIndex: InspectionEvidenceIndex? = nil) {
        self.schemaVersion = Self.currentSchemaVersion
        self.fileName = String(fileName.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }.prefix(256))
        self.byteCount = byteCount
        self.kind = kind
        self.facts = facts
        self.evidenceLevel = evidenceLevel
        self.archiveTree = archiveTree
        self.machOAnalysis = machOAnalysis
        self.evidenceIndex = evidenceIndex ?? InspectionEvidenceIndex.build(archiveTree: archiveTree, machOAnalysis: machOAnalysis)
        self.findings = facts.enumerated().map { index, message in
            InspectionFinding(
                id: String(format: "%@.observation.%03d", kind.code, index + 1),
                category: kind.code,
                message: message
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        try validateResourceLimits()
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(fileName, forKey: .fileName)
        try container.encode(byteCount, forKey: .byteCount)
        try container.encode(kind, forKey: .kind)
        try container.encode(facts, forKey: .facts)
        try container.encode(findings, forKey: .findings)
        try container.encode(evidenceLevel, forKey: .evidenceLevel)
        try container.encodeIfPresent(archiveTree, forKey: .archiveTree)
        try container.encodeIfPresent(machOAnalysis, forKey: .machOAnalysis)
        try container.encodeIfPresent(evidenceIndex, forKey: .evidenceIndex)
    }

    public var renderedText: String {
        var lines = [
            "WQHD离线静态检查报告",
            "文件：\(fileName)",
            "大小：\(byteCount) 字节",
            "格式：\(kind.rawValue)",
            "证据等级：\(evidenceLevel)",
            "",
            "观察结果："
        ]
        lines += facts.map { "• \($0)" }
        lines += ["", "说明：本报告仅记录静态字节与结构线索；未执行、加载或安装输入内容，不能证明目标App会接受或启用该插件。"]
        return lines.joined(separator: "\n")
    }
}

private struct ZIPPathTrie {
    private enum EntryKind: Equatable { case file, directory }
    private struct Node {
        var children: [String: Int] = [:]
        var kind: EntryKind?
    }

    private var nodes: [Node] = [Node()]

    mutating func insert(_ path: String) throws {
        let isDirectory = path.hasSuffix("/")
        let normalized = isDirectory ? String(path.dropLast()) : path
        let components = normalized.split(separator: "/", omittingEmptySubsequences: false)
        var current = 0

        for componentSlice in components {
            let component = String(componentSlice)
            guard !component.isEmpty else {
                throw StaticInspectionError.malformed("ZIP条目路径包含空组件")
            }
            guard nodes[current].kind != .file else {
                throw StaticInspectionError.malformed("ZIP文件路径不能作为其他条目的目录")
            }
            if let existing = nodes[current].children[component] {
                current = existing
            } else {
                guard nodes.count < 65_536 else {
                    throw StaticInspectionError.malformed("ZIP路径Trie节点超过65536个")
                }
                let next = nodes.count
                nodes.append(Node())
                nodes[current].children[component] = next
                current = next
            }
        }

        guard nodes[current].kind == nil else {
            throw StaticInspectionError.malformed("ZIP存在重复路径或文件/目录类型冲突：\(path)")
        }
        if !isDirectory && !nodes[current].children.isEmpty {
            throw StaticInspectionError.malformed("ZIP文件路径不能包含子条目：\(path)")
        }
        nodes[current].kind = isDirectory ? .directory : .file
    }
}

private struct ByteView: RandomAccessCollection {
    typealias Index = Int
    typealias Element = UInt8
    typealias SubSequence = ByteView

    private let storage: UnsafeRawBufferPointer
    private let offset: Int
    private let length: Int

    init(_ storage: UnsafeRawBufferPointer) {
        self.storage = storage
        self.offset = 0
        self.length = storage.count
    }

    private init(storage: UnsafeRawBufferPointer, offset: Int, length: Int) {
        self.storage = storage
        self.offset = offset
        self.length = length
    }

    var startIndex: Int { 0 }
    var endIndex: Int { length }

    subscript(position: Int) -> UInt8 {
        precondition(position >= 0 && position < length)
        return storage[offset + position]
    }

    subscript(bounds: Range<Int>) -> ByteView {
        precondition(bounds.lowerBound >= 0 && bounds.upperBound <= length)
        return ByteView(
            storage: storage,
            offset: offset + bounds.lowerBound,
            length: bounds.count
        )
    }

    func index(after index: Int) -> Int { index + 1 }
    func index(before index: Int) -> Int { index - 1 }
    func distance(from start: Int, to end: Int) -> Int { end - start }
    func index(_ index: Int, offsetBy distance: Int) -> Int { index + distance }
}

public struct StaticInspector: Sendable {
    public static let defaultMaximumInputBytes = 64 * 1024 * 1024
    private let maximumInputBytes: Int
    private let maximumArchiveEntries = 4096
    private let maximumPathBytes = 4096

    public init(maximumInputBytes: Int = StaticInspector.defaultMaximumInputBytes) {
        self.maximumInputBytes = max(0, min(maximumInputBytes, 256 * 1024 * 1024))
    }

    public func inspect(data: Data, fileName: String) throws -> InspectionReport {
        guard data.count <= maximumInputBytes else {
            throw StaticInspectionError.inputTooLarge(limit: maximumInputBytes)
        }

        // The view is valid only inside this closure. No full [UInt8](data) copy is made.
        return try data.withUnsafeBytes { rawBuffer in
            let bytes = ByteView(rawBuffer)
            let kind = Self.detectKind(bytes)
            let facts: [String]
            var archiveTree: ArchiveTree?
            var machOAnalysis: MachOAnalysis?

            switch kind {
            case .machO:
                let result = try inspectThinMachO(bytes)
                facts = result.facts
                machOAnalysis = try MachOAnalysis(format: .thin, slices: [result.analysis])
            case .universalMachO:
                let result = try inspectUniversalMachO(bytes)
                facts = result.facts
                machOAnalysis = result.analysis
            case .arArchive:
                let result = try inspectAR(bytes)
                facts = result.facts
                archiveTree = result.tree
            case .zipArchive:
                let result = try inspectZIP(bytes)
                facts = result.facts
                archiveTree = result.tree
            case .unknown:
                facts = ["未匹配当前支持的Mach-O、ar/Deb或ZIP签名。"]
            }

            return InspectionReport(
                fileName: fileName,
                byteCount: data.count,
                kind: kind,
                facts: facts,
                evidenceLevel: "E0",
                archiveTree: archiveTree,
                machOAnalysis: machOAnalysis
            )
        }
    }

    private static func detectKind(_ b: ByteView) -> InspectionReport.Kind {
        guard b.count >= 4 else { return .unknown }
        if b.starts(with: [0x7f, 0x45, 0x4c, 0x46]) { return .unknown }
        if b.starts(with: Array("!<arch>\n".utf8)) { return .arArchive }
        if b.starts(with: [0x50, 0x4b, 0x03, 0x04]) ||
            b.starts(with: [0x50, 0x4b, 0x05, 0x06]) ||
            b.starts(with: [0x50, 0x4b, 0x07, 0x08]) { return .zipArchive }

        let magic = Array(b.prefix(4))
        if magic == [0xce, 0xfa, 0xed, 0xfe] ||
            magic == [0xcf, 0xfa, 0xed, 0xfe] ||
            magic == [0xfe, 0xed, 0xfa, 0xce] ||
            magic == [0xfe, 0xed, 0xfa, 0xcf] { return .machO }

        if magic == [0xca, 0xfe, 0xba, 0xbe] ||
            magic == [0xbe, 0xba, 0xfe, 0xca] ||
            magic == [0xca, 0xfe, 0xba, 0xbf] ||
            magic == [0xbf, 0xba, 0xfe, 0xca] { return .universalMachO }

        return .unknown
    }

    private func readUInt32(_ b: ByteView, _ offset: Int, littleEndian: Bool) throws -> UInt32 {
        guard offset >= 0, offset <= b.count - 4 else {
            throw StaticInspectionError.truncated("32位字段越过文件边界")
        }
        let value = UInt32(b[offset]) | (UInt32(b[offset + 1]) << 8) |
            (UInt32(b[offset + 2]) << 16) | (UInt32(b[offset + 3]) << 24)
        return littleEndian ? value : value.byteSwapped
    }

    private func readUInt64(_ b: ByteView, _ offset: Int, littleEndian: Bool) throws -> UInt64 {
        guard offset >= 0, offset <= b.count - 8 else {
            throw StaticInspectionError.truncated("64位字段越过文件边界")
        }
        var value: UInt64 = 0
        for index in 0..<8 {
            let shift = littleEndian ? index * 8 : (7 - index) * 8
            value |= UInt64(b[offset + index]) << UInt64(shift)
        }
        return value
    }

    private func checkedEnd(_ start: Int, _ length: Int, label: String) throws -> Int {
        guard start >= 0, length >= 0 else {
            throw StaticInspectionError.malformed("\(label)出现负偏移或长度")
        }
        let end = start.addingReportingOverflow(length)
        guard !end.overflow else { throw StaticInspectionError.malformed("\(label)整数溢出") }
        return end.partialValue
    }

    private func readCString(_ bytes: ByteView, start: Int, limit: Int, label: String, maximumBytes: Int = 4096) throws -> String {
        guard start >= 0, limit >= start, limit <= bytes.count, maximumBytes >= 0 else {
            throw StaticInspectionError.malformed("\(label)字符串范围无效")
        }
        let available = limit - start
        let scanCount = maximumBytes == Int.max ? available : min(available, maximumBytes + 1)
        let scanEnd = start + scanCount
        guard let relativeTerminator = bytes[start..<scanEnd].firstIndex(of: 0) else {
            if available > maximumBytes {
                throw StaticInspectionError.malformed("\(label)字符串超过\(maximumBytes)字节上限")
            }
            throw StaticInspectionError.malformed("\(label)字符串缺少NUL终止符")
        }
        // ByteView slices are rebased to zero, so translate the result back to the root view.
        let terminator = start + relativeTerminator
        guard terminator > start else {
            throw StaticInspectionError.malformed("\(label)字符串为空")
        }
        guard let value = String(bytes: bytes[start..<terminator], encoding: .utf8) else {
            throw StaticInspectionError.malformed("\(label)字符串不是有效UTF-8")
        }
        guard !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw StaticInspectionError.malformed("\(label)字符串包含控制字符")
        }
        return value
    }

    private func inspectMachOLoadCommands(
        _ b: ByteView, headerSize: Int, commandCount: Int, commandEnd: Int,
        littleEndian: Bool, is64Bit: Bool
    ) throws -> MachOLoadCommandSummary {
        let dylibCommands: [UInt32: String] = [
            0x0000000c: "LC_LOAD_DYLIB",
            0x0000000d: "LC_ID_DYLIB",
            0x00000020: "LC_LAZY_LOAD_DYLIB",
            0x80000018: "LC_LOAD_WEAK_DYLIB",
            0x8000001f: "LC_REEXPORT_DYLIB",
            0x80000023: "LC_LOAD_UPWARD_DYLIB"
        ]
        let simpleCommands: [UInt32: String] = [
            0x00000001: "LC_SEGMENT", 0x00000002: "LC_SYMTAB",
            0x00000004: "LC_THREAD", 0x00000005: "LC_UNIXTHREAD",
            0x0000000e: "LC_LOAD_DYLINKER", 0x0000000f: "LC_ID_DYLINKER",
            0x00000019: "LC_SEGMENT_64", 0x0000001b: "LC_UUID",
            0x0000001d: "LC_CODE_SIGNATURE", 0x00000022: "LC_DYLD_INFO",
            0x80000022: "LC_DYLD_INFO_ONLY", 0x00000024: "LC_VERSION_MIN_MACOSX",
            0x00000025: "LC_VERSION_MIN_IPHONEOS", 0x00000026: "LC_FUNCTION_STARTS",
            0x00000029: "LC_DATA_IN_CODE", 0x0000002a: "LC_SOURCE_VERSION",
            0x0000002c: "LC_LINKER_OPTIMIZATION_HINT", 0x00000032: "LC_BUILD_VERSION",
            0x8000001c: "LC_RPATH", 0x80000028: "LC_MAIN",
            0x80000033: "LC_DYLD_EXPORTS_TRIE", 0x80000034: "LC_DYLD_CHAINED_FIXUPS"
        ]

        var cursor = headerSize
        var commandNames: [String] = []
        var omittedCommandCount = 0
        var dependencies: [MachODependency] = []
        var runtimePaths: [String] = []
        var symbolFacts: [String] = []
        var seenSymtab = false
        let maximumRenderedCommands = 128
        let maximumRenderedDependencies = 64
        let maximumRenderedSymbols = 64
        let maximumSymbolRecords = 100_000
        let maximumStringTableBytes = 8 * 1024 * 1024

        for index in 0..<commandCount {
            guard cursor >= headerSize, cursor <= commandEnd - 8 else {
                throw StaticInspectionError.truncated("第\(index)条Load Command头部不完整")
            }
            let command = try readUInt32(b, cursor, littleEndian: littleEndian)
            let size = Int(try readUInt32(b, cursor + 4, littleEndian: littleEndian))
            let commandAlignment = is64Bit ? 8 : 4
            guard size >= 8, size % commandAlignment == 0 else {
                throw StaticInspectionError.malformed("第\(index)条Load Command长度或对齐无效")
            }
            let commandRangeEnd = try checkedEnd(cursor, size, label: "Load Command")
            guard commandRangeEnd <= commandEnd else {
                throw StaticInspectionError.truncated("第\(index)条Load Command越过声明区域")
            }
            let name = dylibCommands[command] ?? simpleCommands[command] ?? String(format: "UNKNOWN(0x%08X)", command)
            if commandNames.count < maximumRenderedCommands {
                commandNames.append(name)
            } else {
                omittedCommandCount += 1
            }

            if let dylibName = dylibCommands[command] {
                guard size >= 24 else {
                    throw StaticInspectionError.malformed("\(dylibName)结构长度不足")
                }
                let nameOffset = Int(try readUInt32(b, cursor + 8, littleEndian: littleEndian))
                guard nameOffset >= 24, nameOffset < size else {
                    throw StaticInspectionError.malformed("\(dylibName)名称偏移无效")
                }
                let value = try readCString(b, start: cursor + nameOffset, limit: commandRangeEnd, label: dylibName)
                if dependencies.count < maximumRenderedDependencies {
                    dependencies.append(MachODependency(loadCommand: dylibName, installName: value))
                }
            } else if command == 0x8000001c {
                guard size >= 12 else { throw StaticInspectionError.malformed("LC_RPATH结构长度不足") }
                let pathOffset = Int(try readUInt32(b, cursor + 8, littleEndian: littleEndian))
                guard pathOffset >= 12, pathOffset < size else {
                    throw StaticInspectionError.malformed("LC_RPATH路径偏移无效")
                }
                let value = try readCString(b, start: cursor + pathOffset, limit: commandRangeEnd, label: "LC_RPATH")
                if runtimePaths.count < maximumRenderedDependencies { runtimePaths.append(value) }
            } else if command == 0x0000000e || command == 0x0000000f {
                guard size >= 12 else { throw StaticInspectionError.malformed("\(name)结构长度不足") }
                let nameOffset = Int(try readUInt32(b, cursor + 8, littleEndian: littleEndian))
                guard nameOffset >= 12, nameOffset < size else {
                    throw StaticInspectionError.malformed("\(name)名称偏移无效")
                }
                let value = try readCString(b, start: cursor + nameOffset, limit: commandRangeEnd, label: name)
                if dependencies.count < maximumRenderedDependencies {
                    dependencies.append(MachODependency(loadCommand: name, installName: value))
                }
            } else if command == 0x00000002 {
                guard !seenSymtab else { throw StaticInspectionError.malformed("Mach-O包含重复LC_SYMTAB") }
                seenSymtab = true
                guard size == 24 else { throw StaticInspectionError.malformed("LC_SYMTAB长度必须为24字节") }
                let symbolOffset = Int(try readUInt32(b, cursor + 8, littleEndian: littleEndian))
                let symbolCount = Int(try readUInt32(b, cursor + 12, littleEndian: littleEndian))
                let stringOffset = Int(try readUInt32(b, cursor + 16, littleEndian: littleEndian))
                let stringSize = Int(try readUInt32(b, cursor + 20, littleEndian: littleEndian))
                let entrySize = is64Bit ? 16 : 12
                guard symbolCount <= maximumSymbolRecords, stringSize <= maximumStringTableBytes else {
                    throw StaticInspectionError.malformed("符号表或字符串表超过静态分析资源上限")
                }
                let symbolBytes = symbolCount.multipliedReportingOverflow(by: entrySize)
                guard !symbolBytes.overflow else { throw StaticInspectionError.malformed("符号表长度溢出") }
                let symbolEnd = try checkedEnd(symbolOffset, symbolBytes.partialValue, label: "符号表")
                let stringEnd = try checkedEnd(stringOffset, stringSize, label: "符号字符串表")
                if symbolBytes.partialValue > 0 && stringSize > 0 &&
                   symbolOffset < stringEnd && stringOffset < symbolEnd {
                    throw StaticInspectionError.malformed("符号表与符号字符串表范围重叠")
                }
                guard (symbolBytes.partialValue == 0 || symbolOffset >= commandEnd),
                      (stringSize == 0 || stringOffset >= commandEnd),
                      symbolEnd <= b.count, stringEnd <= b.count else {
                    throw StaticInspectionError.truncated("符号表或字符串表越过文件边界/Load Commands区域")
                }
                if symbolCount > 0 && stringSize > 0 {
                    for symbolIndex in 0..<symbolCount where symbolFacts.count < maximumRenderedSymbols {
                        let entry = symbolOffset + symbolIndex * entrySize
                        let stringIndex = Int(try readUInt32(b, entry, littleEndian: littleEndian))
                        let typeOffset = entry + 4
                        let symbolType = b[typeOffset]
                        if stringIndex == 0 || (symbolType & 0xe0) != 0 { continue }
                        guard stringIndex < stringSize else {
                            throw StaticInspectionError.malformed("第\(symbolIndex)个符号的字符串索引越界")
                        }
                        let symbolName = try readCString(
                            b, start: stringOffset + stringIndex, limit: stringEnd, label: "符号名称"
                        )
                        symbolFacts.append(symbolName)
                    }
                }
            }
            cursor = commandRangeEnd
        }
        guard cursor == commandEnd else {
            throw StaticInspectionError.malformed("Load Commands实际长度与头部声明不一致")
        }

        var commandSummary = commandNames.isEmpty ? "无" : commandNames.joined(separator: "、")
        if omittedCommandCount > 0 {
            commandSummary += "（另有\(omittedCommandCount)条命令未展示）"
        }
        var facts = [
            "Load Commands识别：\(commandCount)条；\(commandSummary)。"
        ]
        facts.append("动态库/动态链接器名称线索：\(dependencies.isEmpty ? "无" : dependencies.map { "\($0.loadCommand)：\($0.installName)" }.joined(separator: "；"))。")
        facts.append("运行时搜索路径（LC_RPATH）：\(runtimePaths.isEmpty ? "无" : runtimePaths.joined(separator: "；"))。")
        facts.append("符号表线索：\(symbolFacts.isEmpty ? (seenSymtab ? "存在符号表，但未提取到可显示名称" : "无LC_SYMTAB") : symbolFacts.joined(separator: "、"))。")
        facts.append("符号名称最多展示\(maximumRenderedSymbols)项；仅读取受边界约束的符号字符串表，不执行二进制。")
        return MachOLoadCommandSummary(
            facts: facts, dependencies: dependencies,
            runtimeSearchPaths: runtimePaths, symbols: symbolFacts
        )
    }

    private func inspectThinMachO(_ b: ByteView) throws -> (facts: [String], analysis: MachOSliceAnalysis) {
        guard b.count >= 28 else { throw StaticInspectionError.truncated("Mach-O头部不足") }
        let littleEndian = b[0] == 0xce || b[0] == 0xcf
        let is64Bit = b[0] == 0xcf || b[3] == 0xcf
        let headerSize = is64Bit ? 32 : 28
        guard b.count >= headerSize else { throw StaticInspectionError.truncated("Mach-O头部字段不足") }

        let cpu = try readUInt32(b, 4, littleEndian: littleEndian)
        let subtype = try readUInt32(b, 8, littleEndian: littleEndian)
        let fileType = try readUInt32(b, 12, littleEndian: littleEndian)
        let commandCount = try readUInt32(b, 16, littleEndian: littleEndian)
        let commandBytes = try readUInt32(b, 20, littleEndian: littleEndian)

        guard commandCount <= 100_000, Int(commandBytes) <= maximumInputBytes else {
            throw StaticInspectionError.malformed("Load Commands数量或总长度超出安全限制")
        }
        let commandEnd = try checkedEnd(headerSize, Int(commandBytes), label: "Load Commands")
        guard commandEnd <= b.count else {
            throw StaticInspectionError.truncated("Load Commands区域超出文件边界")
        }

        let commandSummary = try inspectMachOLoadCommands(
            b, headerSize: headerSize, commandCount: Int(commandCount),
            commandEnd: commandEnd, littleEndian: littleEndian, is64Bit: is64Bit
        )
        let analysis = MachOSliceAnalysis(
            cpuType: cpu, cpuSubtype: subtype, fileType: fileType,
            is64Bit: is64Bit, byteOrder: littleEndian ? .littleEndian : .bigEndian,
            loadCommandCount: Int(commandCount), dependencies: commandSummary.dependencies,
            runtimeSearchPaths: commandSummary.runtimeSearchPaths, symbols: commandSummary.symbols
        )
        return ([
            "位数：\(is64Bit ? 64 : 32)-bit",
            "字节序：\(littleEndian ? "Little Endian" : "Big Endian")",
            String(format: "CPU类型：0x%08X", cpu),
            String(format: "CPU子类型：0x%08X", subtype),
            String(format: "文件类型：0x%08X", fileType)
        ] + commandSummary.facts, analysis)
    }


    private func inspectUniversalMachO(_ b: ByteView) throws -> (facts: [String], analysis: MachOAnalysis) {
        guard b.count >= 8 else { throw StaticInspectionError.truncated("Universal Mach-O头部不足") }
        let magic = Array(b.prefix(4))
        let isLittle = magic == [0xbe, 0xba, 0xfe, 0xca] || magic == [0xbf, 0xba, 0xfe, 0xca]
        let is64 = magic == [0xca, 0xfe, 0xba, 0xbf] || magic == [0xbf, 0xba, 0xfe, 0xca]
        guard magic == [0xca, 0xfe, 0xba, 0xbe] || magic == [0xbe, 0xba, 0xfe, 0xca] ||
              magic == [0xca, 0xfe, 0xba, 0xbf] || magic == [0xbf, 0xba, 0xfe, 0xca] else {
            throw StaticInspectionError.malformed("Universal Mach-O magic无效")
        }
        let count = Int(try readUInt32(b, 4, littleEndian: isLittle))
        guard count > 0, count <= 64 else {
            throw StaticInspectionError.malformed("Universal Mach-O架构数量无效或超过64")
        }
        let entrySize = is64 ? 32 : 20
        let tableBytes = count.multipliedReportingOverflow(by: entrySize)
        guard !tableBytes.overflow else { throw StaticInspectionError.malformed("架构表长度溢出") }
        let tableEnd = try checkedEnd(8, tableBytes.partialValue, label: "架构表")
        guard tableEnd <= b.count else { throw StaticInspectionError.truncated("Universal Mach-O架构表不完整") }

        var slices: [(start: Int, end: Int, cpu: UInt32, subtype: UInt32, align: UInt32, name: String)] = []
        var architectureKeys = Set<String>()
        for index in 0..<count {
            let base = 8 + index * entrySize
            let cpu = try readUInt32(b, base, littleEndian: isLittle)
            let subtype = try readUInt32(b, base + 4, littleEndian: isLittle)
            let architectureKey = "\(cpu):\(subtype)"
            guard architectureKeys.insert(architectureKey).inserted else {
                throw StaticInspectionError.malformed("Universal Mach-O存在重复CPU架构声明")
            }
            let offset: UInt64
            let size: UInt64
            let align: UInt32
            if is64 {
                offset = try readUInt64(b, base + 8, littleEndian: isLittle)
                size = try readUInt64(b, base + 16, littleEndian: isLittle)
                align = try readUInt32(b, base + 24, littleEndian: isLittle)
                let reserved = try readUInt32(b, base + 28, littleEndian: isLittle)
                guard reserved == 0 else { throw StaticInspectionError.malformed("第\(index)个fat_arch_64保留字段非零") }
            } else {
                offset = UInt64(try readUInt32(b, base + 8, littleEndian: isLittle))
                size = UInt64(try readUInt32(b, base + 12, littleEndian: isLittle))
                align = try readUInt32(b, base + 16, littleEndian: isLittle)
            }
            guard offset <= UInt64(Int.max), size > 0, size <= UInt64(Int.max) else {
                throw StaticInspectionError.malformed("第\(index)个架构切片偏移或长度无效")
            }
            guard align <= 31 else { throw StaticInspectionError.malformed("第\(index)个架构切片对齐指数超过安全上限") }
            let start = Int(offset), length = Int(size)
            let end = try checkedEnd(start, length, label: "架构切片")
            guard start >= tableEnd, end <= b.count else {
                throw StaticInspectionError.truncated("第\(index)个架构切片越过文件边界或架构表")
            }
            let alignment = UInt64(1) << UInt64(align)
            guard offset % alignment == 0 else {
                throw StaticInspectionError.malformed("第\(index)个架构切片未满足声明对齐")
            }
            guard length >= 28 else { throw StaticInspectionError.malformed("第\(index)个架构切片长度不足以容纳Mach-O头部") }
            let sliceMagic = Array(b[start..<(start + 4)])
            let isThin = [[0xce, 0xfa, 0xed, 0xfe], [0xcf, 0xfa, 0xed, 0xfe],
                          [0xfe, 0xed, 0xfa, 0xce], [0xfe, 0xed, 0xfa, 0xcf]].contains(sliceMagic)
            let sliceIs64 = sliceMagic[0] == 0xcf || sliceMagic[3] == 0xcf
            guard length >= (sliceIs64 ? 32 : 28), isThin else {
                throw StaticInspectionError.malformed("第\(index)个切片不是完整可识别的thin Mach-O")
            }
            let sliceLittle = sliceMagic[0] == 0xce || sliceMagic[0] == 0xcf
            let innerCPU = try readUInt32(b, start + 4, littleEndian: sliceLittle)
            let innerSubtype = try readUInt32(b, start + 8, littleEndian: sliceLittle)
            guard innerCPU == cpu && innerSubtype == subtype else {
                throw StaticInspectionError.malformed("第\(index)个切片CPU信息与fat架构表不一致")
            }
            slices.append((start, end, cpu, subtype, align, "切片\(index + 1)"))
        }
        let sorted = slices.sorted { $0.start < $1.start }
        for pair in zip(sorted, sorted.dropFirst()) where pair.0.end > pair.1.start {
            throw StaticInspectionError.malformed("Universal Mach-O架构切片存在重叠")
        }
        // Validate every slice only after all ranges are proven disjoint. This prevents
        // hostile fat tables from making the same large byte range be copied repeatedly.
        var sliceAnalyses: [MachOSliceAnalysis] = []
        for slice in slices {
            let result = try inspectThinMachO(b[slice.start..<slice.end])
            sliceAnalyses.append(result.analysis)
        }
        let facts = ["架构切片数量：\(count)"] + slices.map {
            "\($0.name)：CPU \(String(format: "0x%08X", $0.cpu))，子类型\(String(format: "0x%08X", $0.subtype))，偏移\($0.start)，长度\($0.end - $0.start)，对齐指数\($0.align)"
        } + ["已验证架构表、切片范围、CPU一致性、对齐与非重叠；未加载或执行切片。"]
        return (facts, try MachOAnalysis(format: .universal, slices: sliceAnalyses))
    }

    

    private func inspectAR(_ b: ByteView) throws -> (facts: [String], tree: ArchiveTree) {
        guard b.count >= 8, Array(b[0..<8]) == Array("!<arch>\n".utf8) else {
            throw StaticInspectionError.truncated("ar全局头部不完整")
        }
        var offset = 8
        var rawMembers: [(name: String, payloadStart: Int, payloadSize: Int)] = []
        var gnuNameTable: [UInt8] = []
        var gnuNameTableSeen = false
        let maximumGNUNameTableBytes = 1 * 1024 * 1024
        let maximumARNameBytes = 4096
        var memberCount = 0
        while offset < b.count {
            guard memberCount < maximumArchiveEntries else {
                throw StaticInspectionError.malformed("ar成员数量超过\(maximumArchiveEntries)")
            }
            guard b.count - offset >= 60 else { throw StaticInspectionError.truncated("ar成员头部不完整") }
            memberCount += 1
            let header = Array(b[offset..<(offset + 60)])
            guard header[58] == 0x60 && header[59] == 0x0a else {
                throw StaticInspectionError.malformed("ar成员结束标记无效")
            }
            let sizeText = String(decoding: header[48..<58], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard !sizeText.isEmpty, sizeText.allSatisfy({ $0.isNumber }), let storedSize = Int(sizeText) else {
                throw StaticInspectionError.malformed("ar成员长度字段无效")
            }
            let rawNameField = header[0..<16]
            guard let decodedNameField = String(bytes: rawNameField, encoding: .utf8),
                  !decodedNameField.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw StaticInspectionError.malformed("ar成员名称不是有效UTF-8或含控制字符")
            }
            let nameField = decodedNameField.trimmingCharacters(in: .whitespaces)
            let dataStart = try checkedEnd(offset, 60, label: "ar成员头部")
            let dataEnd = try checkedEnd(dataStart, storedSize, label: "ar成员数据")
            guard dataEnd <= b.count else { throw StaticInspectionError.truncated("ar成员数据超出文件边界") }

            var name = nameField
            var payloadStart = dataStart
            var payloadSize = storedSize
            if nameField == "//" {
                guard !gnuNameTableSeen, storedSize <= maximumGNUNameTableBytes else {
                    throw StaticInspectionError.malformed("GNU ar名称表重复或超过1MiB安全上限")
                }
                gnuNameTableSeen = true
                gnuNameTable = Array(b[dataStart..<dataEnd])
                name = "//"
            } else if nameField.hasPrefix("#1/") {
                let lengthText = String(nameField.dropFirst(3))
                guard let nameLength = Int(lengthText), nameLength > 0, nameLength <= storedSize else {
                    throw StaticInspectionError.malformed("BSD扩展ar文件名长度无效")
                }
                let nameEnd = try checkedEnd(dataStart, nameLength, label: "BSD ar文件名")
                let nameBytes = b[dataStart..<nameEnd]
                guard nameBytes.count <= maximumARNameBytes,
                      let decodedName = String(bytes: nameBytes, encoding: .utf8),
                      !decodedName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    throw StaticInspectionError.malformed("BSD ar成员名称超长、无效UTF-8或含控制字符")
                }
                name = decodedName
                payloadStart = nameEnd
                payloadSize = storedSize - nameLength
            } else if nameField == "/SYM64/" {
                name = "/SYM64/"
            } else if nameField.hasPrefix("/"), nameField != "/" && nameField != "//" {
                let number = String(nameField.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                guard let nameOffset = Int(number), nameOffset >= 0, nameOffset < gnuNameTable.count else {
                    throw StaticInspectionError.malformed("GNU ar长文件名偏移无效")
                }
                var end = nameOffset
                while end < gnuNameTable.count && gnuNameTable[end] != 0x0a && gnuNameTable[end] != 0 { end += 1 }
                guard end < gnuNameTable.count else {
                    throw StaticInspectionError.malformed("GNU ar长文件名缺少终止符")
                }
                guard end > nameOffset else { throw StaticInspectionError.malformed("GNU ar长文件名为空") }
                let nameBytes = gnuNameTable[nameOffset..<end]
                guard nameBytes.count <= maximumARNameBytes,
                      let decodedName = String(bytes: nameBytes, encoding: .utf8),
                      !decodedName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    throw StaticInspectionError.malformed("GNU ar成员名称超长、无效UTF-8或含控制字符")
                }
                name = decodedName
                if name.hasSuffix("/") { name.removeLast() }
            } else if name.hasSuffix("/") {
                name.removeLast()
            }
            guard name.utf8.count <= maximumARNameBytes else {
                throw StaticInspectionError.malformed("ar成员名称超过4096字节")
            }
            if nameField != "/" && nameField != "//" && nameField != "/SYM64/" && !name.isEmpty {
                rawMembers.append((name, payloadStart, payloadSize))
            }
            let paddedEnd = try checkedEnd(dataEnd, storedSize % 2, label: "ar成员填充")
            guard paddedEnd <= b.count else { throw StaticInspectionError.truncated("ar成员偶数字节填充缺失") }
            if storedSize % 2 == 1 && b[dataEnd] != 0x0a {
                throw StaticInspectionError.malformed("ar成员奇数字节填充标记异常")
            }
            offset = paddedEnd
        }
        var seen = Set<String>()
        for member in rawMembers {
            guard seen.insert(member.name).inserted else {
                throw StaticInspectionError.malformed("ar存在重复成员名称：\(member.name)")
            }
        }
        let names = rawMembers.map(\.name)
        let hasDebianBinary = names.contains("debian-binary")
        let hasControl = names.contains(where: { $0.hasPrefix("control.tar") })
        let hasData = names.contains(where: { $0.hasPrefix("data.tar") })
        let tree = try ArchiveTreeBuilder.buildAR(members: rawMembers.map {
            ArchiveTreeARMember(name: $0.name, byteCount: $0.payloadSize)
        })
        return (facts: [
            "ar成员数量：\(memberCount)（含GNU符号表/名称表）",
            "可见成员名称：\(names.isEmpty ? "无" : names.prefix(128).joined(separator: "、"))\(names.count > 128 ? "（另有\(names.count - 128)项未展示）" : "")",
            "Deb结构候选：\(hasDebianBinary && hasControl && hasData ? "匹配（debian-binary + control.tar + data.tar）" : "未完整匹配")",
            "已识别GNU名称表与BSD内嵌长文件名；只读取成员头部和边界，未解压control/data内容。"
        ], tree: tree)
    }

    

    private func inspectZIP(_ b: ByteView) throws -> (facts: [String], tree: ArchiveTree) {
        guard b.count >= 22 else { throw StaticInspectionError.truncated("ZIP文件过短，缺少EOCD") }
        let lowerBound = max(0, b.count - 22 - 65_535)
        var eocd: Int?
        if b.count >= 22 {
            for candidate in stride(from: b.count - 22, through: lowerBound, by: -1) {
                if b[candidate] == 0x50 && b[candidate + 1] == 0x4b &&
                   b[candidate + 2] == 0x05 && b[candidate + 3] == 0x06 {
                    let comment = Int(try readUInt16(b, candidate + 20, littleEndian: true))
                    if candidate + 22 + comment == b.count { eocd = candidate; break }
                }
            }
        }
        guard let endRecord = eocd else { throw StaticInspectionError.malformed("找不到与文件尾部注释长度一致的ZIP EOCD") }
        if endRecord >= 20 && Array(b[(endRecord - 20)..<(endRecord - 16)]) == [0x50, 0x4b, 0x06, 0x07] {
            throw StaticInspectionError.unsupported("检测到ZIP64结束定位记录，当前版本安全拒绝")
        }
        let disk = Int(try readUInt16(b, endRecord + 4, littleEndian: true))
        let centralDisk = Int(try readUInt16(b, endRecord + 6, littleEndian: true))
        let diskEntries = Int(try readUInt16(b, endRecord + 8, littleEndian: true))
        let totalEntries = Int(try readUInt16(b, endRecord + 10, littleEndian: true))
        let centralSize32 = try readUInt32(b, endRecord + 12, littleEndian: true)
        let centralOffset32 = try readUInt32(b, endRecord + 16, littleEndian: true)
        guard disk == 0 && centralDisk == 0 && diskEntries == totalEntries else {
            throw StaticInspectionError.unsupported("不支持分卷ZIP")
        }
        guard totalEntries != 0xffff && centralSize32 != UInt32.max && centralOffset32 != UInt32.max else {
            throw StaticInspectionError.unsupported("ZIP64尚未实现，已安全拒绝")
        }
        guard totalEntries <= maximumArchiveEntries else {
            throw StaticInspectionError.malformed("ZIP条目数量超过\(maximumArchiveEntries)")
        }
        let centralOffset = Int(centralOffset32), centralSize = Int(centralSize32)
        let centralEnd = try checkedEnd(centralOffset, centralSize, label: "ZIP中央目录")
        guard centralOffset >= 0, centralEnd == endRecord else {
            throw StaticInspectionError.malformed("ZIP中央目录范围与EOCD不连续或越界")
        }

        var cursor = centralOffset
        var names: [String] = []
        var pathTrie = ZIPPathTrie()
        var compressedTotal = 0
        var uncompressedTotal = 0
        var localRanges: [(start: Int, end: Int, name: String)] = []
        var archiveEntries: [ArchiveTreeZIPEntry] = []
        var encryptedCount = 0
        var compressionMethods = Set<Int>()
        for index in 0..<totalEntries {
            guard cursor <= centralEnd - 46 else { throw StaticInspectionError.truncated("ZIP第\(index)条中央目录头部不完整") }
            guard Array(b[cursor..<(cursor + 4)]) == [0x50, 0x4b, 0x01, 0x02] else {
                throw StaticInspectionError.malformed("ZIP中央目录签名无效")
            }
            let flags = Int(try readUInt16(b, cursor + 8, littleEndian: true))
            let method = Int(try readUInt16(b, cursor + 10, littleEndian: true))
            compressionMethods.insert(method)
            let centralCRC = try readUInt32(b, cursor + 16, littleEndian: true)
            let compressed32 = try readUInt32(b, cursor + 20, littleEndian: true)
            let uncompressed32 = try readUInt32(b, cursor + 24, littleEndian: true)
            let nameLength = Int(try readUInt16(b, cursor + 28, littleEndian: true))
            let extraLength = Int(try readUInt16(b, cursor + 30, littleEndian: true))
            let commentLength = Int(try readUInt16(b, cursor + 32, littleEndian: true))
            let diskStart = Int(try readUInt16(b, cursor + 34, littleEndian: true))
            let localOffset32 = try readUInt32(b, cursor + 42, littleEndian: true)
            guard diskStart == 0 else { throw StaticInspectionError.unsupported("ZIP条目引用其他磁盘") }
            guard nameLength > 0 && nameLength <= maximumPathBytes else {
                throw StaticInspectionError.malformed("ZIP条目文件名为空或超长")
            }
            let variable1 = nameLength.addingReportingOverflow(extraLength)
            guard !variable1.overflow else { throw StaticInspectionError.malformed("ZIP文件名与扩展区长度溢出") }
            let variable2 = variable1.partialValue.addingReportingOverflow(commentLength)
            guard !variable2.overflow else { throw StaticInspectionError.malformed("ZIP条目注释长度溢出") }
            let entryEnd = try checkedEnd(cursor + 46, variable2.partialValue, label: "ZIP中央目录条目")
            guard entryEnd <= centralEnd else { throw StaticInspectionError.truncated("ZIP中央目录条目越界") }
            let extraStart = cursor + 46 + nameLength
            var extraCursor = extraStart
            let extraEnd = extraStart + extraLength
            while extraCursor < extraEnd {
                guard extraEnd - extraCursor >= 4 else { throw StaticInspectionError.malformed("ZIP扩展字段头部不完整") }
                let fieldID = Int(try readUInt16(b, extraCursor, littleEndian: true))
                let fieldSize = Int(try readUInt16(b, extraCursor + 2, littleEndian: true))
                let fieldEnd = try checkedEnd(extraCursor + 4, fieldSize, label: "ZIP扩展字段")
                guard fieldEnd <= extraEnd else { throw StaticInspectionError.malformed("ZIP扩展字段越界") }
                if fieldID == 0x0001 { throw StaticInspectionError.unsupported("检测到ZIP64扩展字段，当前版本安全拒绝") }
                extraCursor = fieldEnd
            }
            guard compressed32 != UInt32.max && uncompressed32 != UInt32.max && localOffset32 != UInt32.max else {
                throw StaticInspectionError.unsupported("ZIP64条目尚未实现，已安全拒绝")
            }
            let compressed = Int(compressed32), uncompressed = Int(uncompressed32)
            compressedTotal = try checkedEnd(compressedTotal, compressed, label: "ZIP压缩数据总量")
            uncompressedTotal = try checkedEnd(uncompressedTotal, uncompressed, label: "ZIP声明解压总量")
            let expandedLimitResult = maximumInputBytes.multipliedReportingOverflow(by: 4)
            let expandedLimit = expandedLimitResult.overflow ? Int.max : expandedLimitResult.partialValue
            guard uncompressedTotal <= expandedLimit else {
                throw StaticInspectionError.malformed("ZIP声明解压总量超过安全预算")
            }
            let nameBytes = Array(b[(cursor + 46)..<(cursor + 46 + nameLength)])
            guard !nameBytes.contains(0), let name = String(bytes: nameBytes, encoding: .utf8) else {
                throw StaticInspectionError.malformed("ZIP条目文件名包含NUL或不是有效UTF-8")
            }
            try validateArchivePath(name)
            try pathTrie.insert(name)

            let localOffset = Int(localOffset32)
            guard localOffset >= 0, localOffset <= centralOffset - 30 else {
                throw StaticInspectionError.truncated("ZIP本地文件头偏移越界")
            }
            guard Array(b[localOffset..<(localOffset + 4)]) == [0x50, 0x4b, 0x03, 0x04] else {
                throw StaticInspectionError.malformed("ZIP本地文件头签名无效")
            }
            let localFlags = Int(try readUInt16(b, localOffset + 6, littleEndian: true))
            let localMethod = Int(try readUInt16(b, localOffset + 8, littleEndian: true))
            let localCRC = try readUInt32(b, localOffset + 14, littleEndian: true)
            let localCompressed = try readUInt32(b, localOffset + 18, littleEndian: true)
            let localUncompressed = try readUInt32(b, localOffset + 22, littleEndian: true)
            let localNameLength = Int(try readUInt16(b, localOffset + 26, littleEndian: true))
            let localExtraLength = Int(try readUInt16(b, localOffset + 28, littleEndian: true))
            guard localFlags == flags && localMethod == method && localNameLength == nameLength else {
                throw StaticInspectionError.malformed("ZIP本地头与中央目录标志、方法或文件名长度不一致")
            }
            let localNameStart = localOffset + 30
            let localNameEnd = try checkedEnd(localNameStart, localNameLength, label: "ZIP本地文件名")
            let dataStart = try checkedEnd(localNameEnd, localExtraLength, label: "ZIP本地扩展区")
            let localExtraEnd = dataStart
            var localExtraCursor = localNameEnd
            while localExtraCursor < localExtraEnd {
                guard localExtraEnd - localExtraCursor >= 4 else { throw StaticInspectionError.malformed("ZIP本地扩展字段头部不完整") }
                let fieldID = Int(try readUInt16(b, localExtraCursor, littleEndian: true))
                let fieldSize = Int(try readUInt16(b, localExtraCursor + 2, littleEndian: true))
                let fieldEnd = try checkedEnd(localExtraCursor + 4, fieldSize, label: "ZIP本地扩展字段")
                guard fieldEnd <= localExtraEnd else { throw StaticInspectionError.malformed("ZIP本地扩展字段越界") }
                if fieldID == 0x0001 { throw StaticInspectionError.unsupported("检测到ZIP本地ZIP64扩展字段，当前版本安全拒绝") }
                localExtraCursor = fieldEnd
            }
            let dataEnd = try checkedEnd(dataStart, compressed, label: "ZIP压缩数据")
            guard localNameEnd <= centralOffset && dataStart <= centralOffset && dataEnd <= centralOffset else {
                throw StaticInspectionError.truncated("ZIP本地条目数据越过中央目录")
            }
            guard Array(b[localNameStart..<localNameEnd]) == nameBytes else {
                throw StaticInspectionError.malformed("ZIP本地与中央目录文件名不一致")
            }
            let usesDescriptor = flags & 0x0008 != 0
            if !usesDescriptor {
                guard localCRC == centralCRC && localCompressed == compressed32 && localUncompressed == uncompressed32 else {
                    throw StaticInspectionError.malformed("ZIP本地头CRC/长度与中央目录不一致")
                }
            } else if dataEnd <= centralOffset {
                guard localCRC == 0 && localCompressed == 0 && localUncompressed == 0 else {
                    throw StaticInspectionError.malformed("ZIP bit3置位时本地CRC和压缩/解压长度必须全为0")
                }
                let descriptorStart = dataEnd
                let remaining = centralOffset - descriptorStart
                let hasOptionalSignature = remaining >= 4 &&
                    Array(b[descriptorStart..<(descriptorStart + 4)]) == [0x50, 0x4b, 0x07, 0x08]

                // The optional signature has the same 32-bit value space as CRC32.
                // Validate both layouts against the central directory instead of
                // consuming the prefix unconditionally.
                var matchingEnds: [Int] = []
                if remaining >= 12 {
                    let crc = try readUInt32(b, descriptorStart, littleEndian: true)
                    let compressedSize = try readUInt32(b, descriptorStart + 4, littleEndian: true)
                    let uncompressedSize = try readUInt32(b, descriptorStart + 8, littleEndian: true)
                    if crc == centralCRC && compressedSize == compressed32 &&
                       uncompressedSize == uncompressed32 {
                        matchingEnds.append(descriptorStart + 12)
                    }
                }
                if hasOptionalSignature && remaining >= 16 {
                    let signedStart = descriptorStart + 4
                    let crc = try readUInt32(b, signedStart, littleEndian: true)
                    let compressedSize = try readUInt32(b, signedStart + 4, littleEndian: true)
                    let uncompressedSize = try readUInt32(b, signedStart + 8, littleEndian: true)
                    if crc == centralCRC && compressedSize == compressed32 &&
                       uncompressedSize == uncompressed32 {
                        matchingEnds.append(signedStart + 12)
                    }
                }

                guard matchingEnds.count == 1, let descriptorEnd = matchingEnds.first else {
                    if remaining < 12 || (hasOptionalSignature && remaining < 16 && matchingEnds.isEmpty) {
                        throw StaticInspectionError.truncated("ZIP数据描述符不完整")
                    }
                    if matchingEnds.count > 1 {
                        throw StaticInspectionError.malformed("ZIP数据描述符签名与CRC布局存在歧义")
                    }
                    throw StaticInspectionError.malformed("ZIP数据描述符与中央目录不一致")
                }
                localRanges.append((localOffset, descriptorEnd, name))
            }
            if !usesDescriptor { localRanges.append((localOffset, dataEnd, name)) }
            let encrypted = flags & 0x0001 != 0 || flags & 0x0040 != 0
            archiveEntries.append(ArchiveTreeZIPEntry(
                path: name, sourceIndex: index, compressedByteCount: compressed,
                uncompressedByteCount: uncompressed, compressionMethod: method,
                isEncrypted: encrypted
            ))
            if encrypted { encryptedCount += 1 }
            if names.count < 128 { names.append(name + (encrypted ? "（加密）" : "")) }
            cursor = entryEnd
        }
        guard cursor == centralEnd else { throw StaticInspectionError.malformed("ZIP中央目录存在未解析的尾随数据") }
        let sortedRanges = localRanges.sorted { $0.start < $1.start }
        for pair in zip(sortedRanges, sortedRanges.dropFirst()) where pair.0.end > pair.1.start {
            throw StaticInspectionError.malformed("ZIP本地条目范围重叠：\(pair.0.name) 与 \(pair.1.name)")
        }
        let tree = try ArchiveTreeBuilder.buildZIP(entries: archiveEntries)
        return (facts: [
            "ZIP条目数量：\(totalEntries)",
            "条目名称：\(names.isEmpty ? "无" : names.joined(separator: "、"))\(totalEntries > names.count ? "（另有\(totalEntries - names.count)项未展示）" : "")",
            "加密条目：\(encryptedCount)（仅标记，不解密）",
            "压缩方法编号：\(compressionMethods.sorted().map(String.init).joined(separator: "、"))",
            "声明压缩数据总量：\(compressedTotal) 字节",
            "声明解压总量：\(uncompressedTotal) 字节",
            "中央目录、本地文件头、路径与数据边界检查通过；未解压、未执行任何条目。"
        ], tree: tree)
    }

    

    private func readUInt16(_ b: ByteView, _ offset: Int, littleEndian: Bool) throws -> UInt16 {
        guard offset >= 0, offset <= b.count - 2 else {
            throw StaticInspectionError.truncated("16位字段越过文件边界")
        }
        let value = UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
        return littleEndian ? value : value.byteSwapped
    }

    private func validateArchivePath(_ path: String) throws {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("\\"),
              !path.contains("\\") else {
            throw StaticInspectionError.malformed("ZIP条目路径为空、绝对路径或包含反斜杠")
        }
        if path.count >= 2, path[path.index(after: path.startIndex)] == ":" {
            throw StaticInspectionError.malformed("ZIP条目包含磁盘绝对路径")
        }
        let normalized = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard !normalized.isEmpty, !normalized.hasSuffix("/") else {
            throw StaticInspectionError.malformed("ZIP条目路径包含空组件或多个尾斜杠")
        }
        let components = normalized.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            throw StaticInspectionError.malformed("ZIP条目包含空组件或路径穿越组件")
        }
        guard !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw StaticInspectionError.malformed("ZIP条目路径包含控制字符")
        }
        guard path.utf8.count <= maximumPathBytes else {
            throw StaticInspectionError.malformed("ZIP条目路径超长")
        }
        guard components.count <= 256 else {
            throw StaticInspectionError.malformed("ZIP条目路径深度超过256层")
        }
    }
}
