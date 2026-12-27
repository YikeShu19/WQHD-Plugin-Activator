import Foundation

/// Deterministic, offline export for validated single-file and multi-file inspection reports.
public enum InspectionReportExporter {
    public static let maximumSingleReportJSONBytes = 8 * 1024 * 1024
    public static let maximumMaterialSetJSONBytes = 16 * 1024 * 1024
    public static let maximumSingleReportMarkdownBytes = 8 * 1024 * 1024
    public static let maximumMaterialSetMarkdownBytes = 16 * 1024 * 1024
    public static let maximumRenderedArchiveNodes = 256

    public static func encodeJSON(_ report: InspectionReport) throws -> Data {
        let data = try makeEncoder().encode(report)
        guard data.count <= maximumSingleReportJSONBytes else {
            throw StaticInspectionError.inputTooLarge(limit: maximumSingleReportJSONBytes)
        }
        return data
    }

    public static func encodeJSON(_ analysis: PluginMaterialSetAnalysis) throws -> Data {
        try analysis.validate()
        let data = try makeEncoder().encode(analysis)
        guard data.count <= maximumMaterialSetJSONBytes else {
            throw StaticInspectionError.inputTooLarge(limit: maximumMaterialSetJSONBytes)
        }
        return data
    }

    public static func renderMarkdown(_ report: InspectionReport) throws -> String {
        _ = try encodeJSON(report)
        var lines = [
            "# WQHD离线静态分析报告",
            "",
            "- 文件：\(inline(report.fileName))",
            "- 输入大小：\(report.byteCount) 字节",
            "- 格式：\(inline(report.kind.rawValue))",
            "- 报告Schema：\(report.schemaVersion)",
            "- 证据等级：\(inline(report.evidenceLevel))",
            "",
            "> 本报告只描述离线静态观察。它不证明插件已加载、代码已执行、目标App已接受插件，或任何功能已在当前设备生效。",
            "",
            "## 静态观察",
            ""
        ]

        if report.findings.isEmpty {
            lines.append("- 无观察项。")
        } else {
            for finding in report.findings {
                lines.append("- [\(inline(finding.id))] \(inline(finding.message))")
            }
        }

        if let tree = report.archiveTree {
            let directories = tree.nodes.filter { $0.kind == .directory }.count
            let files = tree.nodes.filter { $0.kind == .file }.count
            let members = tree.nodes.filter { $0.kind == .archiveMember }.count
            lines += [
                "",
                "## 归档结构",
                "",
                "- 容器：\(tree.format.rawValue)",
                "- 目录节点：\(directories)",
                "- 文件节点：\(files)",
                "- ar外层成员：\(members)",
                "- 检查范围：\(inline(tree.scopeDescription))"
            ]
            for node in tree.nodes.prefix(maximumRenderedArchiveNodes) {
                let classification = node.fileClassification.map {
                    "；类型候选：\($0.kind.rawValue)，依据：\($0.basis.rawValue)，观察值：\(inline($0.observedValue))"
                } ?? ""
                lines.append("- \(inline(node.path))（\(node.kind.rawValue)\(node.isImplicit ? "，隐式目录" : "")\(classification)）")
            }
            let omittedNodes = max(0, tree.nodes.count - maximumRenderedArchiveNodes)
            if omittedNodes > 0 {
                lines.append("- 另有\(omittedNodes)个归档节点未在Markdown中展开；完整节点数据保留在JSON报告中。")
            }
        }

        if let analysis = report.machOAnalysis {
            lines += ["", "## Mach-O结构", "", "- 容器类型：\(analysis.format.rawValue)", "- 架构切片：\(analysis.slices.count)"]
            for (index, slice) in analysis.slices.enumerated() {
                lines += [
                    "",
                    "### 切片 \(index)",
                    "",
                    "- CPU类型：\(String(format: "0x%08X", slice.cpuType))",
                    "- CPU子类型：\(String(format: "0x%08X", slice.cpuSubtype))",
                    "- 文件类型：\(slice.fileType)",
                    "- 位数：\(slice.is64Bit ? 64 : 32)",
                    "- 字节序：\(slice.byteOrder.rawValue)",
                    "- Load Command数量：\(slice.loadCommandCount)",
                    "- 依赖声明：\(slice.dependencies.count)",
                    "- RPATH：\(slice.runtimeSearchPaths.count)",
                    "- 符号名称：\(slice.symbols.count)",
                    "- 已提取字符串：\(slice.stringLiterals?.count ?? 0)",
                    "- 字符串省略数量：\(slice.omittedStringLiteralCount ?? 0)"
                ]
            }
        }

        if let index = report.evidenceIndex {
            lines += ["", "## 证据索引", "", "- Schema：\(index.schemaVersion)", "- 已记录引用：\(index.references.count)", "- 省略引用：\(index.omittedReferenceCount)"]
            for reference in index.references {
                lines += [
                    "",
                    "### \(inline(reference.id))",
                    "",
                    "- 主题：\(inline(reference.subject))",
                    "- 依据：\(reference.basis.rawValue)",
                    "- 等级：\(reference.level.rawValue)",
                    "- 观察值：\(inline(reference.observedValue))",
                    "- 位置：\(inline(location(reference.location)))",
                    "- 限制：\(inline(reference.limitation))"
                ]
            }
        } else {
            lines += ["", "## 证据索引", "", "- 此旧版报告未包含结构化证据索引。"]
        }

        if let hints = report.staticFeatureHints {
            lines += ["", "## 静态功能候选线索", "", "> 所有线索均为E0启发式观察，不是功能确认、调用链证明或可生效结论。", "", "- 线索数量：\(hints.hints.count)", "- 省略数量：\(hints.omittedHintCount)"]
            for hint in hints.hints {
                lines += [
                    "",
                    "### \(inline(hint.id))",
                    "",
                    "- 功能领域：\(hint.domain.rawValue)",
                    "- 规则：\(inline(hint.ruleID))",
                    "- 依据：\(hint.basis.rawValue)",
                    "- 证据引用：\(hint.evidenceReferenceIDs.map(inline).joined(separator: "、"))",
                    "- 观察摘要：\(inline(hint.observedSummary))",
                    "- 限制：\(inline(hint.limitation))",
                    "- 等级：\(hint.level.rawValue)"
                ]
            }
        } else {
            lines += ["", "## 静态功能候选线索", "", "- 此旧版报告未包含功能线索索引。"]
        }

        lines += [
            "",
            "## 未覆盖与能力边界",
            "",
            "- 本阶段不反汇编、不构建控制流图、不证明符号调用或代码路径可达。",
            "- 不验证运行时加载、进程注入、目标App接受度或实际行为。",
            "- 文件扩展名分类仅是候选提示，不等于内容格式确认。",
            "- 设备/iOS/目标App兼容性与逐功能生效能力尚需后续独立判定。",
            "",
            "## 报告完整性说明",
            "",
            "- 本Markdown为便于阅读的摘要视图；被折叠的归档节点及全部结构化字段以配套JSON报告为准。",
            "- 报告不执行输入文件中的代码、脚本或安装操作。"
        ]
        return try boundedMarkdown(lines, limit: maximumSingleReportMarkdownBytes)
    }

    public static func renderMarkdown(_ analysis: PluginMaterialSetAnalysis) throws -> String {
        _ = try encodeJSON(analysis)
        var lines = [
            "# WQHD插件材料集离线分析报告",
            "",
            "- 报告Schema：\(analysis.schemaVersion)",
            "- 材料文件数：\(analysis.files.count)",
            "- 依赖关联边数：\(analysis.dependencyEdges.count)",
            "",
            "> 多文件关联只比较导入材料中的逻辑路径、install name字符串与Mach-O架构元数据；不执行dyld解析，不证明依赖会被加载或功能会生效。",
            "",
            "## 材料清单",
            ""
        ]

        for file in analysis.files {
            lines += [
                "## 材料 \(inline(file.id))",
                "",
                "- 逻辑路径：\(inline(file.logicalPath))",
                "- 文件名：\(inline(file.report.fileName))",
                "- 格式：\(inline(file.report.kind.rawValue))",
                "- 输入大小：\(file.report.byteCount) 字节",
                "",
                "### 单文件报告",
                ""
            ]
            let nested = try renderMarkdown(file.report)
            for line in nested.split(separator: "\n", omittingEmptySubsequences: false) {
                let value = String(line)
                if value.hasPrefix("## ") {
                    lines.append("##### " + String(value.dropFirst(3)))
                } else if value.hasPrefix("# ") {
                    lines.append("#### " + String(value.dropFirst(2)))
                } else {
                    lines.append(value)
                }
            }
        }

        lines += ["", "## 多文件依赖关联", ""]
        if analysis.dependencyEdges.isEmpty {
            lines.append("- 未观察到Mach-O依赖声明。")
        } else {
            for edge in analysis.dependencyEdges {
                lines += [
                    "",
                    "### \(inline(edge.id))",
                    "",
                    "- 来源材料：\(inline(edge.sourceFileID))",
                    "- 来源切片/依赖序号：\(edge.sourceSliceIndex) / \(edge.dependencyIndex)",
                    "- install name：\(inline(edge.installName))",
                    "- 匹配类型：\(edge.matchKind.rawValue)",
                    "- 候选目标材料：\(edge.candidateTargetFileIDs.map(inline).joined(separator: "、").isEmpty ? "无" : edge.candidateTargetFileIDs.map(inline).joined(separator: "、"))",
                    "- 架构匹配候选：\(edge.matchingArchitectureCandidateFileIDs.map(inline).joined(separator: "、").isEmpty ? "无" : edge.matchingArchitectureCandidateFileIDs.map(inline).joined(separator: "、"))",
                    "- 来源证据引用：\(edge.sourceEvidenceReferenceID.map(inline) ?? "无")"
                ]
            }
        }
        lines += [
            "",
            "## 解释限制",
            "",
            "- 精确路径/文件名候选和架构匹配仅是材料集合内部的静态比较。",
            "- 未确认系统动态链接器搜索路径、签名/沙盒权限、目标App加载策略或运行时可达性。",
            "- 不将候选关联表述为依赖解析成功或插件可生效。"
        ]
        return try boundedMarkdown(lines, limit: maximumMaterialSetMarkdownBytes)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func boundedMarkdown(_ lines: [String], limit: Int) throws -> String {
        let result = lines.joined(separator: "\n") + "\n"
        guard result.utf8.count <= limit else {
            throw StaticInspectionError.inputTooLarge(limit: limit)
        }
        return result
    }

    private static func inline(_ value: String) -> String {
        let flattened = value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        var result = ""
        let special = "\\`*_{}[]<>()#+-.!|"
        for scalar in flattened.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) { continue }
            if special.unicodeScalars.contains(scalar) { result.append("\\") }
            result.unicodeScalars.append(scalar)
        }
        return result
    }

    private static func location(_ value: InspectionEvidenceLocation) -> String {
        var parts: [String] = []
        if let path = value.archivePath { parts.append("归档路径=\(path)") }
        if let sourceIndex = value.archiveSourceIndex { parts.append("归档来源序号=\(sourceIndex)") }
        if let sliceIndex = value.sliceIndex { parts.append("切片=\(sliceIndex)") }
        if let recordIndex = value.recordIndex { parts.append("记录序号=\(recordIndex)") }
        return parts.isEmpty ? "未提供" : parts.joined(separator: "；")
    }
}
