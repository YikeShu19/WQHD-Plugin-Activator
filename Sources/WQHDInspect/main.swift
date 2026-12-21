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
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        if let size = attributes[.size] as? NSNumber,
           size.intValue > StaticInspector.defaultMaximumInputBytes {
            throw StaticInspectionError.inputTooLarge(limit: StaticInspector.defaultMaximumInputBytes)
        }
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        let report = try StaticInspector().inspect(data: data, fileName: url.lastPathComponent)
        print(report.renderedText)
        return 0
    } catch {
        print("检查失败：\(error)")
        return 1
    }
}

exit(run())
