import Foundation
import WQHDCore

private enum CLIExitCode {
    static let success: Int32 = 0
    static let usage: Int32 = 2
    static let input: Int32 = 3
    static let inspection: Int32 = 4
    static let encoding: Int32 = 5
}

private func writeError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private enum OutputFormat {
    case text
    case json
}

private struct CLIOptions {
    let format: OutputFormat
    let path: String

    static func parse(_ arguments: [String]) -> CLIOptions? {
        guard !arguments.isEmpty else { return nil }
        var format = OutputFormat.text
        var formatWasSet = false
        var path: String?
        var index = 0
        var optionsEnded = false

        while index < arguments.count {
            let argument = arguments[index]
            if optionsEnded {
                guard path == nil, !argument.isEmpty else { return nil }
                path = argument
            } else if argument == "--" {
                optionsEnded = true
            } else if argument == "--text" || argument == "--json" {
                guard !formatWasSet, path == nil else { return nil }
                format = argument == "--json" ? .json : .text
                formatWasSet = true
            } else if argument.hasPrefix("-") {
                return nil
            } else {
                guard path == nil, !argument.isEmpty else { return nil }
                path = argument
            }
            index += 1
        }
        guard let path, !path.isEmpty else { return nil }
        return CLIOptions(format: format, path: path)
    }
}

func run(arguments: [String] = Array(CommandLine.arguments.dropFirst())) -> Int32 {
    guard let options = CLIOptions.parse(arguments) else {
        writeError("用法：wqhd-inspect [--text|--json] <文件路径>")
        return CLIExitCode.usage
    }

    let url = URL(fileURLWithPath: options.path)
    let data: Data
    do {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let maximumBytes = StaticInspector.defaultMaximumInputBytes
        var accumulated = Data()
        while accumulated.count <= maximumBytes {
            let remaining = maximumBytes + 1 - accumulated.count
            let chunk = try handle.read(upToCount: min(64 * 1024, remaining)) ?? Data()
            if chunk.isEmpty { break }
            accumulated.append(chunk)
        }
        guard accumulated.count <= maximumBytes else {
            writeError("检查失败：输入超过限制（\(maximumBytes) 字节）")
            return CLIExitCode.input
        }
        data = accumulated
    } catch {
        writeError("读取失败：\(error)")
        return CLIExitCode.input
    }

    let report: InspectionReport
    do {
        report = try StaticInspector().inspect(data: data, fileName: url.lastPathComponent)
    } catch {
        writeError("检查失败：\(error)")
        return CLIExitCode.inspection
    }

    switch options.format {
    case .text:
        print(report.renderedText)
    case .json:
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            let encoded = try encoder.encode(report)
            guard let output = String(data: encoded, encoding: .utf8) else {
                writeError("输出失败：JSON不是有效UTF-8")
                return CLIExitCode.encoding
            }
            print(output)
        } catch {
            writeError("输出失败：\(error)")
            return CLIExitCode.encoding
        }
    }
    return CLIExitCode.success
}

exit(run())
