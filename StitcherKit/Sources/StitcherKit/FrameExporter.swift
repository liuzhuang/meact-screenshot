import AppKit

/// 将真实采集帧及其视觉/物理位移写成 PNG + manifest，供回放器在脱离 UI 的情况下复现一次拼接。
public struct FrameExporter {

    /// 默认写入应用沙盒可访问的 Documents，避免诊断导出额外触发文件系统授权。
    public static let defaultExportURL: URL = {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("meact-screenshot/latest", isDirectory: true)
    }()

    /// 开始一轮新导出：先移除旧帧，再创建空 manifest，避免新旧会话混合。
    public static func prepareDirectory(_ url: URL = defaultExportURL) throws {
        let fm = FileManager.default

        // latest 目录代表单次回放输入，保留旧帧会让 manifest 索引与图片错配。
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }

        // 中间目录可能尚未创建，尤其是应用首次导出诊断时。
        try fm.createDirectory(at: url, withIntermediateDirectories: true)

        // 先落空清单，使中途失败也不会把旧清单解释为本轮帧。
        let emptyManifest: [[String: Any]] = []
        let jsonData = try JSONSerialization.data(withJSONObject: emptyManifest)
        try jsonData.write(to: url.appendingPathComponent("manifest.json"), options: .atomic)
    }

    /// 追加一帧及其相对前帧的已解析位移，同时保留物理滚动量用于独立评测。
    public static func appendFrame(
        _ frame: CapturedFrame,
        index: Int,
        to directory: URL = defaultExportURL
    ) throws {
        let fm = FileManager.default

        // 安全检查：确保目录存在（防止 prepareDirectory 之后被意外删除或 Sandbox 限制）
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let filename = String(format: "frame_%03d.png", index)
        let fileURL = directory.appendingPathComponent(filename)

        // 1. 保存图片
        guard let tiff = frame.image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "FrameExporter", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法转换帧 \(index) 为 PNG"])
        }
        try pngData.write(to: fileURL, options: .atomic)

        // 2. 更新 manifest.json
        let manifestURL = directory.appendingPathComponent("manifest.json")
        var manifest: [[String: Any]] = []

        if fm.fileExists(atPath: manifestURL.path) {
            let data = try Data(contentsOf: manifestURL)
            if let existing = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                manifest = existing
            }
        }

        let manifestEntry: [String: Any] = [
            "index": index,
            "filename": filename,
            "offset": frame.offset,
            "physicalOffset": frame.physicalOffset,
            "allowsOffsetStabilization": frame.allowsOffsetStabilization,
            "width": bitmap.pixelsWide,
            "height": bitmap.pixelsHigh
        ]
        manifest.append(manifestEntry)

        let jsonData = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try jsonData.write(to: manifestURL, options: .atomic)
    }


    /// 现有的批量导出方法
    /// 重建目标目录后按稳定索引导出整组帧，适合生成一次完整回放 case。
    public static func export(frames: [CapturedFrame], to directory: URL) throws {
        try prepareDirectory(directory)
        for (i, frame) in frames.enumerated() {
            try appendFrame(frame, index: i, to: directory)
        }
    }

    /// 保存任意 PNG 图片到导出目录
    /// 将独立结果图编码为 PNG；无法获得位图或 PNG representation 时抛出明确错误。
    public static func saveImage(
        _ image: NSImage,
        named filename: String,
        to directory: URL = defaultExportURL
    ) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "FrameExporter", code: 3, userInfo: [NSLocalizedDescriptionKey: "无法转换图片 \(filename) 为 PNG"])
        }

        try pngData.write(to: directory.appendingPathComponent(filename), options: .atomic)
    }


    /// 从目录加载之前导出的帧序列
    /// 按 manifest 顺序恢复图片与位移，并兼容只有旧 `offset` 字段的历史诊断数据。
    public static func load(from directory: URL) throws -> [CapturedFrame] {
        let manifestURL = directory.appendingPathComponent("manifest.json")
        let jsonData = try Data(contentsOf: manifestURL)

        guard let manifest = try JSONSerialization.jsonObject(with: jsonData) as? [[String: Any]] else {
            throw NSError(domain: "FrameExporter", code: 1, userInfo: [NSLocalizedDescriptionKey: "manifest.json 格式错误"])
        }

        let sorted = manifest.sorted { ($0["index"] as? Int ?? 0) < ($1["index"] as? Int ?? 0) }

        var frames: [CapturedFrame] = []
        for (position, entry) in sorted.enumerated() {
            guard let filename = entry["filename"] as? String,
                  let offset = entry["offset"] as? Double else {
                throw NSError(
                    domain: "FrameExporter",
                    code: 4,
                    userInfo: [NSLocalizedDescriptionKey: "manifest.json 第 \(position + 1) 项缺少 filename 或 offset"]
                )
            }
            let allowsOffsetStabilization = entry["allowsOffsetStabilization"] as? Bool ?? true
            let physicalOffset = entry["physicalOffset"] as? Double ?? offset

            let fileURL = directory.appendingPathComponent(filename)
            guard let image = NSImage(contentsOf: fileURL) else {
                throw NSError(
                    domain: "FrameExporter",
                    code: 5,
                    userInfo: [NSLocalizedDescriptionKey: "缺少或无法读取帧：\(fileURL.path)"]
                )
            }
            frames.append(
                CapturedFrame(
                    image: image,
                    offset: offset,
                    physicalOffset: physicalOffset,
                    allowsOffsetStabilization: allowsOffsetStabilization
                )
            )
        }

        return frames
    }
}
