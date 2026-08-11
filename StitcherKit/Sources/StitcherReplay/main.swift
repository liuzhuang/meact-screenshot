import AppKit
import StitcherKit

/// 回放命令只读取独立 case 目录，并强制产物写到其外部，避免验证结果污染输入夹具。
enum ReplayError: Error, LocalizedError {
    case missingArgument
    case invalidCaseDirectory
    case artifactDirectoryInsideCase
    case emptyFrames
    case stitchFailed
    case pngFailed

    var errorDescription: String? {
        switch self {
        case .missingArgument:
            return "用法: swift run stitcher-replay <case-dir> <artifact-dir>"
        case .invalidCaseDirectory:
            return "case 目录不存在"
        case .artifactDirectoryInsideCase:
            return "artifact-dir 不能位于 case-dir 内"
        case .emptyFrames:
            return "case 中没有可回放的帧"
        case .stitchFailed:
            return "无法生成拼接结果"
        case .pngFailed:
            return "无法生成 PNG 产物"
        }
    }
}

/// 校验两个独立目录后加载诊断帧、执行视觉回放，并把结果 PNG 写入指定产物目录。
func run() throws {
    guard CommandLine.arguments.count == 3 else {
        throw ReplayError.missingArgument
    }

    let fileManager = FileManager.default
    let caseDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        .standardizedFileURL
        .resolvingSymlinksInPath()
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: caseDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw ReplayError.invalidCaseDirectory
    }

    let artifactDirectory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        .standardizedFileURL
        .resolvingSymlinksInPath()
    let casePath = caseDirectory.path.hasSuffix("/") ? caseDirectory.path : caseDirectory.path + "/"
    let artifactPath = artifactDirectory.path.hasSuffix("/") ? artifactDirectory.path : artifactDirectory.path + "/"
    guard !artifactPath.hasPrefix(casePath) else {
        throw ReplayError.artifactDirectoryInsideCase
    }
    try fileManager.createDirectory(at: artifactDirectory, withIntermediateDirectories: true)

    let record = try? ScrollCaptureDiagnosticsStore.loadRecord(from: caseDirectory)
    let scale = CGFloat(record?.scale ?? 2)
    let frames = try FrameExporter.load(from: caseDirectory)
    guard !frames.isEmpty else { throw ReplayError.emptyFrames }
    guard let image = ImageStitcher.shared.stitch(frames: frames, scale: scale, useVision: true) else {
        throw ReplayError.stitchFailed
    }
    guard let tiff = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff),
          let png = bitmap.representation(using: .png, properties: [:]) else {
        throw ReplayError.pngFailed
    }

    let output = artifactDirectory.appendingPathComponent("replay-result.png")
    try png.write(to: output, options: .atomic)
    print("写入: \(output.path)")
}

do {
    try run()
} catch {
    fputs("\(error.localizedDescription)\n", stderr)
    exit(1)
}
