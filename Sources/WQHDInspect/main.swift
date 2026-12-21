import Foundation
import WQHDCore

func run() -> Int32 {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard arguments.count == 1 else {
        print("用法：wqhd-inspect <文件路径>")
        return 2
    }

    let url = URL(fileURLWithPath: arguments[0])
    do {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let readLimit = StaticInspector.defaultMaximumInputBytes + 1
        let data = try handle.read(upToCount: readLimit) ?? Data()
        guard data.count <= StaticInspector.defaultMaximumInputBytes else {
            throw StaticInspectionError.inputTooLarge(limit: StaticInspector.defaultMaximumInputBytes)
        }
        let report = try StaticInspector().inspect(data: data, fileName: url.lastPathComponent)
        print(report.renderedText)
        return 0
    } catch {
        print("检查失败：\(error)")
        return 1
    }
}

exit(run())
