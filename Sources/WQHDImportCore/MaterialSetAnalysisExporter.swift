import Foundation
import WQHDCoreByteViewPrototype

public extension InspectionReportExporter {
    static func encodeJSON(_ result: MaterialSetAnalysisResult) throws -> Data {
        try result.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(result)
        guard data.count <= maximumMaterialSetJSONBytes else {
            throw StaticInspectionError.inputTooLarge(limit: maximumMaterialSetJSONBytes)
        }
        return data
    }

    static func renderMarkdown(_ result: MaterialSetAnalysisResult) throws -> String {
        _ = try encodeJSON(result)
        let coverage = result.coverage
        var lines = [
            "# WQHD材料集分析与覆盖报告", "",
            "- 批次：(result.batchID.uuidString.lowercased())",
            "- 批次代次：(result.batchGeneration.uuidString.lowercased())",
            "- 范围：(result.scope.rawValue)",
            "- 批次状态：(result.batchStatus.rawValue)",
            "- 请求材料数：(coverage.requestedMaterialCount)",
            "- 已观察材料数：(coverage.observedMaterialCount)",
            "- 已纳入报告数：(coverage.includedReportCount)",
            "- 未纳入材料数：(coverage.excludedMaterialCount)",
            "- 缺失材料记录数：(coverage.missingMaterialCount)",
            "- 批次已终态：(coverage.batchIsTerminal ? "是" : "否")",
            "- 覆盖完整：(coverage.isComplete ? "是" : "否")",
            "", "## 材料覆盖状态", ""
        ]
        for item in result.items {
            let name = item.displayName.map(inlineMaterialText) ?? "材料记录缺失"
            lines.append("- (item.materialID.uuidString.lowercased())（(name)）：(item.coverageState.rawValue)(item.reportErrorCode.map { "；(inlineMaterialText($0))" } ?? "")")
        }
        lines += [
            "", "## 多文件依赖关联", "",
            "> 依赖候选仅比较静态报告中的install name字符串、路径来源和Mach-O架构元数据；不执行插件代码或dyld解析，不证明依赖会加载或功能会生效。", ""
        ]
        lines.append(try InspectionReportExporter.renderMarkdown(result.analysis))
        let output = lines.joined(separator: "
") + "
"
        guard output.utf8.count <= maximumMaterialSetMarkdownBytes else {
            throw StaticInspectionError.inputTooLarge(limit: maximumMaterialSetMarkdownBytes)
        }
        return output
    }

    private static func inlineMaterialText(_ value: String) -> String {
        let flattened = value
            .replacingOccurrences(of: "
", with: " ")
            .replacingOccurrences(of: "
", with: " ")
            .replacingOccurrences(of: "", with: " ")
        var result = ""
        let special = "\\`*_{}[]<>()#+-.!|"
        for scalar in flattened.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) { continue }
            if special.unicodeScalars.contains(scalar) { result.append("\\") }
            result.unicodeScalars.append(scalar)
        }
        return result
    }
}
