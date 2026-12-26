import Foundation

public enum ArchiveTreeFormat: String, Codable, Equatable, Sendable {
    case zip
    case ar
}

public enum ArchiveTreeNodeKind: String, Codable, Equatable, Sendable {
    case directory
    case file
    case archiveMember
}

public enum ArchiveFileClassificationKind: String, Codable, Equatable, Sendable {
    case dynamicLibraryCandidate
    case propertyListCandidate
    case scriptCandidate
    case nestedArchiveCandidate
    case unknown
}

public enum ArchiveFileClassificationBasis: String, Codable, Equatable, Sendable {
    case pathExtension
    case contentMagic
}

public struct ArchiveFileClassification: Codable, Equatable, Sendable {
    public let kind: ArchiveFileClassificationKind
    public let basis: ArchiveFileClassificationBasis
    public let observedValue: String

    public init(kind: ArchiveFileClassificationKind, basis: ArchiveFileClassificationBasis, observedValue: String) {
        self.kind = kind
        self.basis = basis
        self.observedValue = observedValue
    }

    public static func inferFromPathExtension(_ path: String) -> ArchiveFileClassification {
        let suffix = (path as NSString).pathExtension.lowercased()
        let kind: ArchiveFileClassificationKind
        switch suffix {
        case "dylib", "so", "tbd":
            kind = .dynamicLibraryCandidate
        case "plist":
            kind = .propertyListCandidate
        case "sh", "bash", "zsh", "py", "js", "lua", "pl":
            kind = .scriptCandidate
        case "zip", "ipa", "deb", "tar", "gz", "xz", "bz2", "7z":
            kind = .nestedArchiveCandidate
        default:
            kind = .unknown
        }
        return ArchiveFileClassification(kind: kind, basis: .pathExtension, observedValue: suffix)
    }
}

public struct ArchiveTreeNode: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let path: String
    public let parentPath: String?
    public let kind: ArchiveTreeNodeKind
    public let isImplicit: Bool
    public let sourceIndex: Int?
    public let compressedByteCount: Int?
    public let uncompressedByteCount: Int?
    public let compressionMethod: Int?
    public let isEncrypted: Bool?
    public let fileClassification: ArchiveFileClassification?

    public init(id: String, path: String, parentPath: String?, kind: ArchiveTreeNodeKind,
                isImplicit: Bool, sourceIndex: Int?, compressedByteCount: Int?,
                uncompressedByteCount: Int?, compressionMethod: Int?, isEncrypted: Bool?,
                fileClassification: ArchiveFileClassification? = nil) {
        self.id = id
        self.path = path
        self.parentPath = parentPath
        self.kind = kind
        self.isImplicit = isImplicit
        self.sourceIndex = sourceIndex
        self.compressedByteCount = compressedByteCount
        self.uncompressedByteCount = uncompressedByteCount
        self.compressionMethod = compressionMethod
        self.isEncrypted = isEncrypted
        self.fileClassification = fileClassification
    }
}

public struct ArchiveTree: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let maximumNodeCount = 16_384
    public static let maximumPathBytes = 4_096
    public static let maximumDepth = 256
    public static let maximumAggregatePathBytes = 4 * 1024 * 1024

    public let schemaVersion: Int
    public let format: ArchiveTreeFormat
    public let nodes: [ArchiveTreeNode]
    public let scopeDescription: String

    public init(format: ArchiveTreeFormat, nodes: [ArchiveTreeNode]) throws {
        self.schemaVersion = Self.currentSchemaVersion
        self.format = format
        self.nodes = nodes
        self.scopeDescription = format == .zip
            ? "仅列出ZIP条目结构与中央目录元数据；未解压、未读取条目内容；文件类型仅依据路径后缀推断。"
            : "仅列出ar外层成员与长度；未读取成员内容；文件类型仅依据成员名称后缀推断，未解包control/data归档或执行脚本。"
        try validate()
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion, nodes.count <= Self.maximumNodeCount else {
            throw StaticInspectionError.malformed("归档树Schema版本无效或节点数量超过上限")
        }
        let expectedScope = format == .zip
            ? "仅列出ZIP条目结构与中央目录元数据；未解压、未读取条目内容；文件类型仅依据路径后缀推断。"
            : "仅列出ar外层成员与长度；未读取成员内容；文件类型仅依据成员名称后缀推断，未解包control/data归档或执行脚本。"
        let legacyScope = format == .zip
            ? "仅列出ZIP条目结构与中央目录元数据；未解压、未读取条目内容。"
            : "仅列出ar外层成员与长度；未解包control/data归档或执行任何脚本。"
        guard scopeDescription == expectedScope || scopeDescription == legacyScope else {
            throw StaticInspectionError.malformed("归档树范围说明无效")
        }
        var aggregatePathBytes = 0
        var paths = Set<String>()
        var directories = Set<String>()
        for node in nodes {
            guard !node.path.isEmpty, node.path.utf8.count <= Self.maximumPathBytes,
                  !node.path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  paths.insert(node.path).inserted,
                  node.id == "\(format.rawValue):\(node.path)" else {
                throw StaticInspectionError.malformed("归档树路径、节点ID无效或存在重复路径")
            }
            let addedBytes = node.path.utf8.count + node.id.utf8.count +
                (node.parentPath?.utf8.count ?? 0) + (node.fileClassification?.observedValue.utf8.count ?? 0)
            let total = aggregatePathBytes.addingReportingOverflow(addedBytes)
            guard !total.overflow, total.partialValue <= Self.maximumAggregatePathBytes else {
                throw StaticInspectionError.malformed("归档树累计路径文本超过资源预算")
            }
            aggregatePathBytes = total.partialValue
            if let sourceIndex = node.sourceIndex, sourceIndex < 0 {
                throw StaticInspectionError.malformed("归档树来源顺序索引无效")
            }
            if let classification = node.fileClassification {
                guard node.kind != .directory,
                      classification.basis == .pathExtension,
                      classification.observedValue.utf8.count <= 32,
                      !classification.observedValue.contains("/"),
                      classification == ArchiveFileClassification.inferFromPathExtension(node.path) else {
                    throw StaticInspectionError.malformed("归档文件类型分类证据无效")
                }
            }
            if format == .zip {
                let components = node.path.split(separator: "/", omittingEmptySubsequences: false)
                guard components.count <= Self.maximumDepth,
                      !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
                    throw StaticInspectionError.malformed("归档树路径深度或组件无效")
                }
                if let parent = node.parentPath {
                    guard directories.contains(parent) else {
                        throw StaticInspectionError.malformed("归档树父目录缺失或不是目录")
                    }
                }
                switch node.kind {
                case .directory:
                    guard node.compressedByteCount == nil, node.uncompressedByteCount == nil,
                          node.compressionMethod == nil, node.isEncrypted == nil,
                          node.fileClassification == nil else {
                        throw StaticInspectionError.malformed("ZIP目录节点不应携带文件压缩元数据")
                    }
                    directories.insert(node.path)
                case .file:
                    guard node.sourceIndex != nil,
                          node.compressedByteCount.map({ $0 >= 0 }) == true,
                          node.uncompressedByteCount.map({ $0 >= 0 }) == true,
                          node.compressionMethod.map({ $0 >= 0 }) == true,
                          node.isEncrypted != nil else {
                        throw StaticInspectionError.malformed("ZIP文件节点元数据无效")
                    }
                case .archiveMember:
                    throw StaticInspectionError.malformed("ZIP树不能包含ar成员节点")
                }
            } else {
                guard node.kind == .archiveMember, node.parentPath == nil, !node.isImplicit,
                      node.sourceIndex != nil,
                      node.compressedByteCount == nil,
                      node.uncompressedByteCount.map({ $0 >= 0 }) == true,
                      node.compressionMethod == nil, node.isEncrypted == nil else {
                    throw StaticInspectionError.malformed("ar外层成员节点结构无效")
                }
            }
        }
    }
}

struct ArchiveTreeZIPEntry: Sendable {
    let path: String
    let sourceIndex: Int
    let compressedByteCount: Int
    let uncompressedByteCount: Int
    let compressionMethod: Int
    let isEncrypted: Bool
}

struct ArchiveTreeARMember: Sendable {
    let name: String
    let byteCount: Int
}

enum ArchiveTreeBuilder {
    static func buildZIP(entries: [ArchiveTreeZIPEntry]) throws -> ArchiveTree {
        var nodes: [ArchiveTreeNode] = []
        var indexes: [String: Int] = [:]
        for entry in entries {
            let isDirectory = entry.path.hasSuffix("/")
            let normalized = isDirectory ? String(entry.path.dropLast()) : entry.path
            let components = normalized.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            var parent: String?
            for index in components.indices {
                let path = components[...index].joined(separator: "/")
                let isLeaf = index == components.count - 1
                if !isLeaf || isDirectory {
                    if let existingIndex = indexes[path] {
                        let existing = nodes[existingIndex]
                        guard existing.kind == .directory else {
                            throw StaticInspectionError.malformed("ZIP归档树文件/目录冲突：\(path)")
                        }
                        if isLeaf && isDirectory && existing.isImplicit {
                            nodes[existingIndex] = ArchiveTreeNode(
                                id: existing.id, path: existing.path, parentPath: existing.parentPath,
                                kind: .directory, isImplicit: false, sourceIndex: entry.sourceIndex,
                                compressedByteCount: nil, uncompressedByteCount: nil,
                                compressionMethod: nil, isEncrypted: nil
                            )
                        }
                    } else {
                        guard nodes.count < ArchiveTree.maximumNodeCount else {
                            throw StaticInspectionError.malformed("ZIP归档树节点超过上限")
                        }
                        let node = ArchiveTreeNode(
                            id: "zip:\(path)", path: path, parentPath: parent,
                            kind: .directory, isImplicit: !(isLeaf && isDirectory),
                            sourceIndex: isLeaf && isDirectory ? entry.sourceIndex : nil,
                            compressedByteCount: nil, uncompressedByteCount: nil,
                            compressionMethod: nil, isEncrypted: nil
                        )
                        indexes[path] = nodes.count
                        nodes.append(node)
                    }
                    parent = path
                } else {
                    guard indexes[path] == nil, nodes.count < ArchiveTree.maximumNodeCount else {
                        throw StaticInspectionError.malformed("ZIP归档树文件路径重复或节点超过上限")
                    }
                    let node = ArchiveTreeNode(
                        id: "zip:\(path)", path: path, parentPath: parent,
                        kind: .file, isImplicit: false, sourceIndex: entry.sourceIndex,
                        compressedByteCount: entry.compressedByteCount,
                        uncompressedByteCount: entry.uncompressedByteCount,
                        compressionMethod: entry.compressionMethod, isEncrypted: entry.isEncrypted,
                        fileClassification: Self.classify(path: path)
                    )
                    indexes[path] = nodes.count
                    nodes.append(node)
                }
            }
        }
        return try ArchiveTree(format: .zip, nodes: nodes)
    }

    static func buildAR(members: [ArchiveTreeARMember]) throws -> ArchiveTree {
        guard members.count <= 4_096 else {
            throw StaticInspectionError.malformed("ar归档树成员数量超过4096")
        }
        let nodes = members.enumerated().map { index, member in
            ArchiveTreeNode(
                id: "ar:\(member.name)", path: member.name, parentPath: nil,
                kind: .archiveMember, isImplicit: false, sourceIndex: index,
                compressedByteCount: nil, uncompressedByteCount: member.byteCount,
                compressionMethod: nil, isEncrypted: nil,
                fileClassification: Self.classify(path: member.name)
            )
        }
        return try ArchiveTree(format: .ar, nodes: nodes)
    }

    private static func classify(path: String) -> ArchiveFileClassification {
        ArchiveFileClassification.inferFromPathExtension(path)
    }
}
