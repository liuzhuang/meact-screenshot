import AppKit

/// 一次长截屏诊断的可持久字段；运行时目录不编码，读取后由所在文件夹重新绑定。
public struct ScrollCaptureDiagnosticRecord: Codable, Identifiable, Equatable {
    public var id: String { directoryName }
    public let directoryName: String
    public let createdAt: Date
    public let frameCount: Int
    public let scale: Double
    public let resultFilename: String
    public let directory: URL

    private enum CodingKeys: String, CodingKey {
        case directoryName
        case createdAt
        case frameCount
        case scale
        case resultFilename
    }

    public init(
        directoryName: String,
        createdAt: Date,
        frameCount: Int,
        scale: Double,
        resultFilename: String,
        directory: URL
    ) {
        self.directoryName = directoryName
        self.createdAt = createdAt
        self.frameCount = frameCount
        self.scale = scale
        self.resultFilename = resultFilename
        self.directory = directory
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        directoryName = try container.decode(String.self, forKey: .directoryName)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        frameCount = try container.decode(Int.self, forKey: .frameCount)
        scale = try container.decode(Double.self, forKey: .scale)
        resultFilename = try container.decode(String.self, forKey: .resultFilename)
        directory = URL(fileURLWithPath: "")
    }

    /// 只编码可迁移元数据，刻意排除由当前文件位置决定的运行时目录 URL。
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(directoryName, forKey: .directoryName)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(frameCount, forKey: .frameCount)
        try container.encode(scale, forKey: .scale)
        try container.encode(resultFilename, forKey: .resultFilename)
    }

    /// 为解码记录绑定实际所在目录，不改变持久字段。
    public func located(at directory: URL) -> ScrollCaptureDiagnosticRecord {
        ScrollCaptureDiagnosticRecord(
            directoryName: directoryName,
            createdAt: createdAt,
            frameCount: frameCount,
            scale: scale,
            resultFilename: resultFilename,
            directory: directory
        )
    }
}

/// 保存最近三次帧、位移清单和结果图；“标记用例”复制到 cases，不受最近记录清理影响。
public enum ScrollCaptureDiagnosticsStore {
    public static let maxRecentRecords = 3

    public static var defaultBaseDirectory: URL {
        FrameExporter.defaultExportURL.deletingLastPathComponent()
    }

    /// 依次写入帧清单、结果图和 capture 元数据，再裁剪最近记录到三条。
    public static func saveRecent(
        frames: [CapturedFrame],
        result: NSImage,
        scale: CGFloat,
        createdAt: Date = Date(),
        baseDirectory: URL = defaultBaseDirectory
    ) throws -> ScrollCaptureDiagnosticRecord {
        let directoryName = timestampString(from: createdAt)
        let directory = try uniqueDirectory(
            named: directoryName,
            inside: recentDirectory(baseDirectory: baseDirectory)
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FrameExporter.export(frames: frames, to: directory)
        try FrameExporter.saveImage(result, named: "result.png", to: directory)

        let record = ScrollCaptureDiagnosticRecord(
            directoryName: directory.lastPathComponent,
            createdAt: createdAt,
            frameCount: frames.count,
            scale: Double(scale),
            resultFilename: "result.png",
            directory: directory
        )
        try write(record, to: directory)
        try pruneRecent(baseDirectory: baseDirectory)
        return record
    }

    /// 读取 recent 子目录中的有效记录，并按创建时间从新到旧返回。
    public static func listRecent(baseDirectory: URL = defaultBaseDirectory) throws -> [ScrollCaptureDiagnosticRecord] {
        try listRecords(in: recentDirectory(baseDirectory: baseDirectory))
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// 把选中的最近记录完整复制到 cases，并用清洗后的标签创建不冲突目录。
    public static func markCase(
        _ record: ScrollCaptureDiagnosticRecord,
        caseName: String,
        baseDirectory: URL = defaultBaseDirectory
    ) throws -> URL {
        let target = try uniqueDirectory(
            named: sanitizedDirectoryName(caseName),
            inside: casesDirectory(baseDirectory: baseDirectory)
        )
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: record.directory, to: target)
        return target
    }

    /// 删除单条最近记录的整个目录；已复制到 cases 的用例不受影响。
    public static func deleteRecent(_ record: ScrollCaptureDiagnosticRecord) throws {
        try FileManager.default.removeItem(at: record.directory)
    }

    /// 仅重建 recent 目录，不触碰 cases 中已标记的回归夹具。
    public static func clearRecent(baseDirectory: URL = defaultBaseDirectory) throws {
        let directory = recentDirectory(baseDirectory: baseDirectory)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    /// 从 capture.json 解码元数据并将传入目录重新附着到记录。
    public static func loadRecord(from directory: URL) throws -> ScrollCaptureDiagnosticRecord {
        let data = try Data(contentsOf: directory.appendingPathComponent("capture.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ScrollCaptureDiagnosticRecord.self, from: data).located(at: directory)
    }

    /// 返回自动轮换的最近诊断目录。
    public static func recentDirectory(baseDirectory: URL = defaultBaseDirectory) -> URL {
        baseDirectory.appendingPathComponent("recent", isDirectory: true)
    }

    /// 返回用户明确标记、不会随 recent 清理的回归用例目录。
    public static func casesDirectory(baseDirectory: URL = defaultBaseDirectory) -> URL {
        baseDirectory.appendingPathComponent("cases", isDirectory: true)
    }

    /// 跳过无法解码的子目录，只把结构完整的诊断记录纳入列表。
    private static func listRecords(in directory: URL) throws -> [ScrollCaptureDiagnosticRecord] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.hasDirectoryPath }
            .compactMap { try? loadRecord(from: $0) }
    }

    /// 按创建时间保留最新三条，删除其余 recent 目录。
    private static func pruneRecent(baseDirectory: URL) throws {
        let records = try listRecent(baseDirectory: baseDirectory)
        for record in records.dropFirst(maxRecentRecords) {
            try? FileManager.default.removeItem(at: record.directory)
        }
    }

    /// 以原子文件写入编码后的 capture.json，避免读取到半份元数据。
    private static func write(_ record: ScrollCaptureDiagnosticRecord, to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(record)
        try data.write(to: directory.appendingPathComponent("capture.json"), options: .atomic)
    }

    /// 通过递增后缀分配目录，既保留可读名称又不覆盖同名记录。
    private static func uniqueDirectory(named name: String, inside parent: URL) throws -> URL {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var candidate = parent.appendingPathComponent(name, isDirectory: true)
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(name)-\(suffix)", isDirectory: true)
            suffix += 1
        }
        return candidate
    }

    /// 生成适合作为目录名前缀的本地时间字符串。
    private static func timestampString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    /// 将用户标签限制为文件名安全字符，并为清洗后空值提供稳定回退名。
    private static func sanitizedDirectoryName(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let sanitized = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return sanitized.isEmpty ? timestampString(from: Date()) : sanitized
    }
}
