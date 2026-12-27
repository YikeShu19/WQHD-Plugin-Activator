import Foundation

public enum MachOContainerFormat: String, Codable, Equatable, Sendable {
    case thin
    case universal
}

public enum MachOByteOrder: String, Codable, Equatable, Sendable {
    case littleEndian
    case bigEndian
}

public struct MachOStringLiteral: Codable, Equatable, Sendable {
    public let sectionName: String
    public let sectionIndex: Int
    public let recordIndex: Int
    public let fileOffset: Int
    public let value: String

    public init(sectionName: String, sectionIndex: Int, recordIndex: Int, fileOffset: Int, value: String) {
        self.sectionName = sectionName
        self.sectionIndex = sectionIndex
        self.recordIndex = recordIndex
        self.fileOffset = fileOffset
        self.value = value
    }
}

public struct MachODependency: Codable, Equatable, Sendable {
    public let loadCommand: String
    public let installName: String

    public init(loadCommand: String, installName: String) {
        self.loadCommand = loadCommand
        self.installName = installName
    }
}

public struct MachOSliceAnalysis: Codable, Equatable, Sendable {
    public let cpuType: UInt32
    public let cpuSubtype: UInt32
    public let fileType: UInt32
    public let is64Bit: Bool
    public let byteOrder: MachOByteOrder
    public let loadCommandCount: Int
    public let dependencies: [MachODependency]
    public let runtimeSearchPaths: [String]
    public let symbols: [String]
    public let stringLiterals: [MachOStringLiteral]?
    public let omittedStringLiteralCount: Int?

    public init(cpuType: UInt32, cpuSubtype: UInt32, fileType: UInt32, is64Bit: Bool,
                byteOrder: MachOByteOrder, loadCommandCount: Int,
                dependencies: [MachODependency], runtimeSearchPaths: [String], symbols: [String], stringLiterals: [MachOStringLiteral]? = nil, omittedStringLiteralCount: Int? = nil) {
        self.cpuType = cpuType
        self.cpuSubtype = cpuSubtype
        self.fileType = fileType
        self.is64Bit = is64Bit
        self.byteOrder = byteOrder
        self.loadCommandCount = loadCommandCount
        self.dependencies = dependencies
        self.runtimeSearchPaths = runtimeSearchPaths
        self.symbols = symbols
        self.stringLiterals = stringLiterals
        self.omittedStringLiteralCount = omittedStringLiteralCount
    }
}

public struct MachOAnalysis: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let maximumAggregateStringBytes = 4 * 1024 * 1024
    public let schemaVersion: Int
    public let format: MachOContainerFormat
    public let slices: [MachOSliceAnalysis]

    public init(format: MachOContainerFormat, slices: [MachOSliceAnalysis]) throws {
        self.schemaVersion = Self.currentSchemaVersion
        self.format = format
        self.slices = slices
        try validate()
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion,
              !slices.isEmpty, slices.count <= 64,
              (format == .thin && slices.count == 1) || format == .universal else {
            throw StaticInspectionError.malformed("Mach-O结构化分析Schema或切片数量无效")
        }
        var architectures = Set<String>()
        var aggregateStringBytes = 0
        for slice in slices {
            guard slice.loadCommandCount >= 0, slice.loadCommandCount <= 100_000,
                  slice.dependencies.count <= 64, slice.runtimeSearchPaths.count <= 64,
                  slice.symbols.count <= 64,
                  (slice.stringLiterals?.count ?? 0) <= 256,
                  (slice.omittedStringLiteralCount ?? 0) >= 0,
                  (slice.omittedStringLiteralCount ?? 0) <= 100_000,
                  slice.dependencies.allSatisfy({
                      !$0.loadCommand.isEmpty && $0.loadCommand.utf8.count <= 64 &&
                      !$0.installName.isEmpty && $0.installName.utf8.count <= 4096
                  }),
                  slice.runtimeSearchPaths.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 4096 }),
                  slice.symbols.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 4096 }) else {
                throw StaticInspectionError.malformed("Mach-O结构化分析字段超过资源上限或无效")
            }
            guard architectures.insert("\(slice.cpuType):\(slice.cpuSubtype)").inserted else {
                throw StaticInspectionError.malformed("Mach-O结构化分析包含重复架构声明")
            }
            let strings = slice.dependencies.flatMap { [$0.loadCommand, $0.installName] } +
                slice.runtimeSearchPaths + slice.symbols + (slice.stringLiterals ?? []).map(\.value)
            if let literals = slice.stringLiterals {
                var literalByteCount = 0
                for (recordIndex, literal) in literals.enumerated() {
                    let nextLiteralBytes = literalByteCount.addingReportingOverflow(literal.value.utf8.count)
                    guard literal.sectionName == "__cstring", literal.sectionIndex >= 0, literal.sectionIndex < 4096,
                          literal.recordIndex == recordIndex, literal.fileOffset >= 0,
                          !literal.value.isEmpty, literal.value.utf8.count <= 1024,
                          !nextLiteralBytes.overflow, nextLiteralBytes.partialValue <= 65_536 else {
                        throw StaticInspectionError.malformed("Mach-O字符串常量记录索引、范围或资源预算无效")
                    }
                    literalByteCount = nextLiteralBytes.partialValue
                }
            }
            for value in strings {
                let total = aggregateStringBytes.addingReportingOverflow(value.utf8.count)
                guard !total.overflow, total.partialValue <= Self.maximumAggregateStringBytes else {
                    throw StaticInspectionError.malformed("Mach-O结构化分析累计字符串超过资源预算")
                }
                aggregateStringBytes = total.partialValue
            }
        }
    }
}

struct MachOLoadCommandSummary: Sendable {
    let facts: [String]
    let dependencies: [MachODependency]
    let runtimeSearchPaths: [String]
    let symbols: [String]
    let stringLiterals: [MachOStringLiteral]
    let omittedStringLiteralCount: Int
}
