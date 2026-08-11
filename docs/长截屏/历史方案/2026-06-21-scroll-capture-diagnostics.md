# 长截屏诊断实现计划

> 文档类型：历史方案
>
> 本文保留当时的设计与实施步骤。文中的 Agent 指令和复选框均已失效，不得直接作为新的编码计划。当前行为以[当前实现](../正式文档/当前实现.md)和代码为准。

> **给智能体执行者：** 必须使用子技能：`superpowers:subagent-driven-development`（推荐）或 `superpowers:executing-plans`，按任务逐步实现本计划。步骤使用复选框（`- [ ]`）跟踪进度。

**目标：** 增加设置页诊断流程，保留最近 3 次长截屏，允许用户把错误结果标记为本地 case，并提供 CLI 回放 case。

**架构：** 文件存储和 case 管理放在 `StitcherKit`，这样不依赖 macOS app target 也能测试。macOS app 只在长截屏完成后调用存储模块，并在设置页渲染最近记录。回放 CLI 是一个很薄的 SwiftPM executable，复用同一个存储模块和 `ImageStitcher`。

**技术栈：** Swift 5.9、SwiftUI/AppKit、XCTest、Swift Package executable target、现有 `FrameExporter` 和 `ImageStitcher`。

---

## 文件结构

- 新建 `StitcherKit/Sources/StitcherKit/ScrollCaptureDiagnosticsStore.swift`
  - 负责 `recent/`、`cases/`、`capture.json`、裁剪旧记录、标记 case、删除记录和清空最近记录。
- 新建 `StitcherKit/Tests/StitcherKitTests/ScrollCaptureDiagnosticsStoreTests.swift`
  - 测试元数据写入、保留 3 条记录、标记 case、清空最近记录。
- 修改 `macosApp/ScreenshotApp/ScreenshotApp/CaptureWindowController.swift`
  - 长截屏拼接成功后保存最近诊断记录。
- 新建 `macosApp/ScreenshotApp/ScreenshotApp/ScrollCaptureDiagnosticsView.swift`
  - 在设置页展示最近记录和操作按钮。
- 修改 `macosApp/ScreenshotApp/ScreenshotApp/SettingsView.swift`
  - 增加诊断区块。
- 修改 `StitcherKit/Sources/StitcherKit/SettingsWindowConfiguration.swift`
  - 增加设置窗口高度，容纳新区块。
- 修改 `StitcherKit/Package.swift`
  - 增加 `stitcher-replay` executable product 和 target。
- 新建 `StitcherKit/Sources/StitcherReplay/main.swift`
  - 实现 `swift run stitcher-replay <case-dir>`。

---

### 任务 1：诊断存储

**文件：**
- 新建：`StitcherKit/Sources/StitcherKit/ScrollCaptureDiagnosticsStore.swift`
- 测试：`StitcherKit/Tests/StitcherKitTests/ScrollCaptureDiagnosticsStoreTests.swift`

- [ ] **步骤 1：编写失败的存储测试**

```swift
import XCTest
import AppKit
@testable import StitcherKit

final class ScrollCaptureDiagnosticsStoreTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testSaveRecentWritesCaptureMetadataAndResult() throws {
        let frames = [
            CapturedFrame(image: makeImage(color: .red), offset: 0),
            CapturedFrame(image: makeImage(color: .blue), offset: 24)
        ]

        let record = try ScrollCaptureDiagnosticsStore.saveRecent(
            frames: frames,
            result: makeImage(color: .green),
            scale: 2,
            createdAt: date(second: 0),
            baseDirectory: tempRoot
        )

        XCTAssertEqual(record.frameCount, 2)
        XCTAssertEqual(record.scale, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.directory.appendingPathComponent("capture.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.directory.appendingPathComponent("result.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.directory.appendingPathComponent("manifest.json").path))
    }

    func testSaveRecentPrunesToThreeNewestRecords() throws {
        for index in 0..<4 {
            _ = try ScrollCaptureDiagnosticsStore.saveRecent(
                frames: [CapturedFrame(image: makeImage(color: .red), offset: 0)],
                result: makeImage(color: .green),
                scale: 2,
                createdAt: date(second: index),
                baseDirectory: tempRoot
            )
        }

        let records = try ScrollCaptureDiagnosticsStore.listRecent(baseDirectory: tempRoot)
        XCTAssertEqual(records.count, 3)
        XCTAssertEqual(records.map(\.directoryName), [
            "20260621-090003",
            "20260621-090002",
            "20260621-090001"
        ])
    }

    func testMarkCaseCopiesRecentRecordWithoutDeletingIt() throws {
        let recent = try ScrollCaptureDiagnosticsStore.saveRecent(
            frames: [CapturedFrame(image: makeImage(color: .red), offset: 0)],
            result: makeImage(color: .green),
            scale: 2,
            createdAt: date(second: 0),
            baseDirectory: tempRoot
        )

        let caseURL = try ScrollCaptureDiagnosticsStore.markCase(
            recent,
            caseName: "20260621-0900-web-gap",
            baseDirectory: tempRoot
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: caseURL.appendingPathComponent("capture.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: caseURL.appendingPathComponent("result.png").path))
    }

    func testClearRecentDeletesOnlyRecentRecords() throws {
        let recent = try ScrollCaptureDiagnosticsStore.saveRecent(
            frames: [CapturedFrame(image: makeImage(color: .red), offset: 0)],
            result: makeImage(color: .green),
            scale: 2,
            createdAt: date(second: 0),
            baseDirectory: tempRoot
        )
        _ = try ScrollCaptureDiagnosticsStore.markCase(
            recent,
            caseName: "20260621-0900-web-gap",
            baseDirectory: tempRoot
        )

        try ScrollCaptureDiagnosticsStore.clearRecent(baseDirectory: tempRoot)

        XCTAssertTrue(try ScrollCaptureDiagnosticsStore.listRecent(baseDirectory: tempRoot).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("cases/20260621-0900-web-gap").path))
    }

    private func makeImage(color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12))
        image.lockFocus()
        color.setFill()
        NSRect(x: 0, y: 0, width: 12, height: 12).fill()
        image.unlockFocus()
        return image
    }

    private func date(second: Int) -> Date {
        DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: .current,
            year: 2026,
            month: 6,
            day: 21,
            hour: 9,
            minute: 0,
            second: second
        ).date!
    }
}
```

- [ ] **步骤 2：运行测试，确认测试失败**

运行：

```bash
cd StitcherKit
swift test --filter ScrollCaptureDiagnosticsStoreTests
```

预期：失败，因为 `ScrollCaptureDiagnosticsStore` 还不存在。

- [ ] **步骤 3：实现存储模块**

```swift
import AppKit

public struct ScrollCaptureDiagnosticRecord: Codable, Identifiable, Equatable {
    public var id: String { directoryName }
    public let directoryName: String
    public let createdAt: Date
    public let frameCount: Int
    public let scale: Double
    public let resultFilename: String
    public let directory: URL

    enum CodingKeys: String, CodingKey {
        case directoryName
        case createdAt
        case frameCount
        case scale
        case resultFilename
    }

    public init(directoryName: String, createdAt: Date, frameCount: Int, scale: Double, resultFilename: String, directory: URL) {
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

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(directoryName, forKey: .directoryName)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(frameCount, forKey: .frameCount)
        try container.encode(scale, forKey: .scale)
        try container.encode(resultFilename, forKey: .resultFilename)
    }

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

public enum ScrollCaptureDiagnosticsStore {
    public static let maxRecentRecords = 3

    public static var defaultBaseDirectory: URL {
        FrameExporter.defaultExportURL.deletingLastPathComponent()
    }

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

    public static func listRecent(baseDirectory: URL = defaultBaseDirectory) throws -> [ScrollCaptureDiagnosticRecord] {
        try listRecords(in: recentDirectory(baseDirectory: baseDirectory))
            .sorted { $0.createdAt > $1.createdAt }
    }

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

    public static func deleteRecent(_ record: ScrollCaptureDiagnosticRecord) throws {
        try FileManager.default.removeItem(at: record.directory)
    }

    public static func clearRecent(baseDirectory: URL = defaultBaseDirectory) throws {
        let directory = recentDirectory(baseDirectory: baseDirectory)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    public static func loadRecord(from directory: URL) throws -> ScrollCaptureDiagnosticRecord {
        let data = try Data(contentsOf: directory.appendingPathComponent("capture.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ScrollCaptureDiagnosticRecord.self, from: data).located(at: directory)
    }

    public static func recentDirectory(baseDirectory: URL = defaultBaseDirectory) -> URL {
        baseDirectory.appendingPathComponent("recent", isDirectory: true)
    }

    public static func casesDirectory(baseDirectory: URL = defaultBaseDirectory) -> URL {
        baseDirectory.appendingPathComponent("cases", isDirectory: true)
    }

    private static func listRecords(in directory: URL) throws -> [ScrollCaptureDiagnosticRecord] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.hasDirectoryPath }
            .compactMap { try? loadRecord(from: $0) }
    }

    private static func pruneRecent(baseDirectory: URL) throws {
        let records = try listRecent(baseDirectory: baseDirectory)
        for record in records.dropFirst(maxRecentRecords) {
            try? FileManager.default.removeItem(at: record.directory)
        }
    }

    private static func write(_ record: ScrollCaptureDiagnosticRecord, to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(record)
        try data.write(to: directory.appendingPathComponent("capture.json"), options: .atomic)
    }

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

    private static func timestampString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    private static func sanitizedDirectoryName(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let sanitized = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return sanitized.isEmpty ? timestampString(from: Date()) : sanitized
    }
}
```

- [ ] **步骤 4：运行测试，确认测试通过**

运行：

```bash
cd StitcherKit
swift test --filter ScrollCaptureDiagnosticsStoreTests
```

预期：通过。

- [ ] **步骤 5：提交**

```bash
git add StitcherKit/Sources/StitcherKit/ScrollCaptureDiagnosticsStore.swift StitcherKit/Tests/StitcherKitTests/ScrollCaptureDiagnosticsStoreTests.swift
git commit -m "新增长截屏诊断存储"
```

---

### 任务 2：长截屏完成后保存最近记录

**文件：**
- 修改：`macosApp/ScreenshotApp/ScreenshotApp/CaptureWindowController.swift`

- [ ] **步骤 1：修改完成路径**

在 `completeScrollCapture()` 中，拿到 `finalImage` 后、reset 前保存诊断记录：

```swift
if let image = finalImage {
    try? ScrollCaptureDiagnosticsStore.saveRecent(
        frames: frames,
        result: image,
        scale: self.activeScrollCaptureScale
    )

    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([image])

    if let data = finalData {
        UploadManager.shared.upload(imageData: data, type: "scroll")
    }
}
```

- [ ] **步骤 2：运行 package 测试**

运行：

```bash
scripts/run_stitcher_test.sh
```

预期：现有 StitcherKit 测试通过。

- [ ] **步骤 3：提交**

```bash
git add macosApp/ScreenshotApp/ScreenshotApp/CaptureWindowController.swift
git commit -m "保存最近长截屏诊断记录"
```

---

### 任务 3：设置页诊断 UI

**文件：**
- 新建：`macosApp/ScreenshotApp/ScreenshotApp/ScrollCaptureDiagnosticsView.swift`
- 修改：`macosApp/ScreenshotApp/ScreenshotApp/SettingsView.swift`
- 修改：`StitcherKit/Sources/StitcherKit/SettingsWindowConfiguration.swift`

- [ ] **步骤 1：创建诊断视图**

```swift
import SwiftUI
import AppKit
import StitcherKit

struct ScrollCaptureDiagnosticsView: View {
    @State private var records: [ScrollCaptureDiagnosticRecord] = []
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("长截屏诊断")
                    .font(.headline)
                Spacer()
                Button("清空最近记录") {
                    clearRecent()
                }
                .disabled(records.isEmpty)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            if records.isEmpty {
                Text("最近没有长截屏记录")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                ForEach(records) { record in
                    HStack(spacing: 10) {
                        thumbnail(for: record)
                            .frame(width: 72, height: 54)
                            .background(Color.secondary.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 6))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.directoryName)
                                .font(.subheadline)
                            Text("\(record.frameCount) 帧 · \(String(format: "%.0fx", record.scale)) · \(cacheSizeText(for: record))")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Button("Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([record.directory])
                        }

                        Button("标记问题") {
                            markCase(record)
                        }

                        Button("删除") {
                            delete(record)
                        }
                    }
                }
            }
        }
        .onAppear(perform: reload)
    }

    private func thumbnail(for record: ScrollCaptureDiagnosticRecord) -> some View {
        let url = record.directory.appendingPathComponent(record.resultFilename)
        return Group {
            if let image = NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.clear
            }
        }
    }

    private func reload() {
        do {
            records = try ScrollCaptureDiagnosticsStore.listRecent()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func markCase(_ record: ScrollCaptureDiagnosticRecord) {
        let alert = NSAlert()
        alert.messageText = "标记为问题 case"
        alert.informativeText = "请输入 case 目录名"
        let field = NSTextField(string: "\(record.directoryName)-scroll-issue")
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            _ = try ScrollCaptureDiagnosticsStore.markCase(record, caseName: field.stringValue)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func delete(_ record: ScrollCaptureDiagnosticRecord) {
        do {
            try ScrollCaptureDiagnosticsStore.deleteRecent(record)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func clearRecent() {
        do {
            try ScrollCaptureDiagnosticsStore.clearRecent()
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func cacheSizeText(for record: ScrollCaptureDiagnosticRecord) -> String {
        guard let enumerator = FileManager.default.enumerator(at: record.directory, includingPropertiesForKeys: [.fileSizeKey]) else {
            return "0 MB"
        }
        let bytes = enumerator.compactMap { item -> Int64? in
            guard let url = item as? URL,
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey]) else { return nil }
            return Int64(values.fileSize ?? 0)
        }.reduce(0, +)
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
```

- [ ] **步骤 2：把视图加入设置页**

在 `SettingsView` 中，在快捷键区块前增加一个新的 `Section`：

```swift
Section {
    ScrollCaptureDiagnosticsView()
}
```

- [ ] **步骤 3：增加设置窗口高度**

在 `SettingsWindowConfiguration.default` 中改为：

```swift
contentSize: NSSize(width: 520, height: 680),
```

在 `SettingsView.body` 中改为：

```swift
.frame(width: 520, height: 680)
```

- [ ] **步骤 4：构建 macOS app**

运行：

```bash
xcodebuild -project macosApp/ScreenshotApp/ScreenshotApp.xcodeproj -scheme ScreenshotApp -configuration Debug build
```

预期：构建成功。

- [ ] **步骤 5：提交**

```bash
git add macosApp/ScreenshotApp/ScreenshotApp/ScrollCaptureDiagnosticsView.swift macosApp/ScreenshotApp/ScreenshotApp/SettingsView.swift StitcherKit/Sources/StitcherKit/SettingsWindowConfiguration.swift
git commit -m "新增长截屏诊断设置入口"
```

---

### 任务 4：回放 CLI

**文件：**
- 修改：`StitcherKit/Package.swift`
- 新建：`StitcherKit/Sources/StitcherReplay/main.swift`

- [ ] **步骤 1：增加 executable target**

在 `Package.swift` 中增加这个 product：

```swift
.executable(name: "stitcher-replay", targets: ["StitcherReplay"]),
```

增加这个 target：

```swift
.executableTarget(
    name: "StitcherReplay",
    dependencies: ["StitcherKit"],
    path: "Sources/StitcherReplay"
),
```

- [ ] **步骤 2：创建 CLI main**

```swift
import AppKit
import StitcherKit

enum ReplayError: Error, LocalizedError {
    case missingArgument
    case emptyFrames
    case stitchFailed
    case pngFailed

    var errorDescription: String? {
        switch self {
        case .missingArgument:
            return "用法: swift run stitcher-replay <case-dir>"
        case .emptyFrames:
            return "case 中没有可回放的帧"
        case .stitchFailed:
            return "无法生成拼接结果"
        case .pngFailed:
            return "无法写入 result.png"
        }
    }
}

func run() throws {
    guard CommandLine.arguments.count == 2 else {
        throw ReplayError.missingArgument
    }

    let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let record = try? ScrollCaptureDiagnosticsStore.loadRecord(from: directory)
    let scale = CGFloat(record?.scale ?? 2)
    let frames = try FrameExporter.load(from: directory)
    guard !frames.isEmpty else { throw ReplayError.emptyFrames }
    guard let image = ImageStitcher.shared.stitch(frames: frames, scale: scale, useVision: true) else {
        throw ReplayError.stitchFailed
    }
    guard let tiff = image.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff),
          let png = bitmap.representation(using: .png, properties: [:]) else {
        throw ReplayError.pngFailed
    }

    let output = directory.appendingPathComponent("result.png")
    try png.write(to: output, options: .atomic)
    print("写入: \(output.path)")
}

do {
    try run()
} catch {
    fputs("\(error.localizedDescription)\n", stderr)
    exit(1)
}
```

- [ ] **步骤 3：不带参数运行 CLI**

运行：

```bash
cd StitcherKit
swift run stitcher-replay
```

预期：以非 0 状态退出，并打印用法。

- [ ] **步骤 4：运行测试**

运行：

```bash
cd StitcherKit
swift test
```

预期：通过。

- [ ] **步骤 5：提交**

```bash
git add StitcherKit/Package.swift StitcherKit/Sources/StitcherReplay/main.swift
git commit -m "新增长截屏回放命令"
```

---

## 自检

规格覆盖：
- 最近 3 条记录：任务 1 存储 + 任务 2 保存 + 任务 3 UI。
- 本地标记错误 case：任务 1 `markCase` + 任务 3 按钮。
- 用户友好的设置入口：任务 3。
- 回放 case：任务 4。
- 隐私清理：任务 1 清空/删除 + 任务 3 按钮。
- scale 元数据：任务 1 `capture.json` + 任务 4 读取 scale。
- 回放失败非 0：任务 4 显式错误。

占位检查：
- 没有占位标记或含糊的实现说明。
- 每个代码改动步骤都包含具体代码。

类型一致性：
- `ScrollCaptureDiagnosticRecord`、`ScrollCaptureDiagnosticsStore`、`saveRecent`、`listRecent`、`markCase`、`deleteRecent`、`clearRecent` 和 `loadRecord` 都先定义，再被 UI 和 CLI 使用。
