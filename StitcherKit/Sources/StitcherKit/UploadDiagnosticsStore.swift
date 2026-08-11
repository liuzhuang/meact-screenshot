import Foundation

/// 上传诊断记录的生命周期；开始即落盘，网络回调再写入成功或失败终态。
public enum UploadDiagnosticStatus: String, Codable, Equatable {
    case uploading
    case succeeded
    case failed
}

/// 一次截图上传的脱敏诊断信息，不包含图片、完整 URL 或服务端响应正文。
public struct UploadDiagnosticRecord: Codable, Identifiable, Equatable {
    public let id: UUID
    public let startedAt: Date
    public var completedAt: Date?
    public let type: String
    public let byteCount: Int
    public let endpoint: String?
    public var status: UploadDiagnosticStatus
    public var durationMilliseconds: Int?
    public var httpStatus: Int?
    public var errorDomain: String?
    public var errorCode: Int?
    public var errorDescription: String?
}

/// 以单个原子 JSON 文件保存最近上传结果，供设置页展示和用户排障。
public enum UploadDiagnosticsStore {
    public static let maximumRecordCount = 100
    private static let maximumErrorDescriptionLength = 500

    public static let defaultBaseDirectory: URL = {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return root.appendingPathComponent("MeactShotNote", isDirectory: true)
    }()

    private static let lock = NSLock()

    /// 在请求发出前写入 uploading 记录；URL 只提取 scheme、host 和 port。
    @discardableResult
    public static func begin(
        id: UUID = UUID(),
        startedAt: Date = Date(),
        type: String,
        byteCount: Int,
        endpoint: URL?,
        baseDirectory: URL = defaultBaseDirectory
    ) throws -> UploadDiagnosticRecord {
        try synchronized {
            let record = UploadDiagnosticRecord(
                id: id,
                startedAt: startedAt,
                completedAt: nil,
                type: type,
                byteCount: byteCount,
                endpoint: sanitizedEndpoint(endpoint),
                status: .uploading,
                durationMilliseconds: nil,
                httpStatus: nil,
                errorDomain: nil,
                errorCode: nil,
                errorDescription: nil
            )
            var records = try load(from: baseDirectory)
            records.append(record)
            let retained = Array(
                records.sorted { $0.startedAt > $1.startedAt }.prefix(maximumRecordCount)
            )
            try write(retained, to: baseDirectory)
            return record
        }
    }

    /// 用同一 id 将 uploading 记录更新为网络请求的最终结果；记录已被裁剪时返回 nil。
    @discardableResult
    public static func complete(
        id: UUID,
        status: UploadDiagnosticStatus,
        completedAt: Date = Date(),
        httpStatus: Int? = nil,
        error: NSError? = nil,
        baseDirectory: URL = defaultBaseDirectory
    ) throws -> UploadDiagnosticRecord? {
        try synchronized {
            var records = try load(from: baseDirectory)
            guard let index = records.firstIndex(where: { $0.id == id }) else { return nil }

            records[index].completedAt = completedAt
            records[index].status = status
            records[index].durationMilliseconds = max(
                0,
                Int((completedAt.timeIntervalSince(records[index].startedAt) * 1_000).rounded())
            )
            records[index].httpStatus = httpStatus
            records[index].errorDomain = error?.domain
            records[index].errorCode = error?.code
            records[index].errorDescription = error.map {
                sanitizedErrorDescription($0.localizedDescription)
            }
            let completedRecord = records[index]
            try write(records.sorted { $0.startedAt > $1.startedAt }, to: baseDirectory)
            return completedRecord
        }
    }

    /// 按开始时间从新到旧读取全部上传记录；文件尚不存在时返回空列表。
    public static func list(baseDirectory: URL = defaultBaseDirectory) throws -> [UploadDiagnosticRecord] {
        try synchronized {
            try load(from: baseDirectory).sorted { $0.startedAt > $1.startedAt }
        }
    }

    /// 删除上传历史文件；目录中的其他诊断内容不受影响。
    public static func clear(baseDirectory: URL = defaultBaseDirectory) throws {
        try synchronized {
            let url = logFileURL(baseDirectory: baseDirectory)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            try FileManager.default.removeItem(at: url)
        }
    }

    /// 返回日志文件位置，供设置页展示或在 Finder 中定位。
    public static func logFileURL(baseDirectory: URL = defaultBaseDirectory) -> URL {
        baseDirectory.appendingPathComponent("upload-history.json")
    }

    private static func load(from baseDirectory: URL) throws -> [UploadDiagnosticRecord] {
        let url = logFileURL(baseDirectory: baseDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([UploadDiagnosticRecord].self, from: Data(contentsOf: url))
    }

    private static func write(_ records: [UploadDiagnosticRecord], to baseDirectory: URL) throws {
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(records).write(to: logFileURL(baseDirectory: baseDirectory), options: .atomic)
    }

    private static func sanitizedEndpoint(_ endpoint: URL?) -> String? {
        guard let endpoint,
              let scheme = endpoint.scheme,
              let host = endpoint.host else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = endpoint.port
        return components.string
    }

    /// 错误文案可读但不可信：移除其中 URL 的路径/查询，并限制单条日志体积。
    private static func sanitizedErrorDescription(_ description: String) -> String {
        var value = description
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let range = NSRange(value.startIndex..., in: value)
            for match in detector.matches(in: value, range: range).reversed() {
                guard let url = match.url,
                      let swiftRange = Range(match.range, in: value) else { continue }
                value.replaceSubrange(swiftRange, with: sanitizedEndpoint(url) ?? "<URL>")
            }
        }
        return String(value.prefix(maximumErrorDescriptionLength))
    }

    private static func synchronized<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
