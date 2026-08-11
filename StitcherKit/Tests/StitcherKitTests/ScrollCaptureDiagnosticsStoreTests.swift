import XCTest
import AppKit
@testable import StitcherKit

/// 在临时目录验证最近记录保留上限、运行时目录回填、标记用例复制和清理范围互不串扰。
final class ScrollCaptureDiagnosticsStoreTests: XCTestCase {
    private var tempRoot: URL!

    /// 每个用例创建独立临时根目录，避免 retention 与复制测试互相污染。
    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    /// 用例结束后移除完整临时诊断树。
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    /// 保存一次诊断应同时生成帧、manifest、result.png 和可重新定位的 capture.json。
    func testSaveRecentWritesCaptureMetadataAndResult() throws {
        let frames = [
            CapturedFrame(image: makeImage(color: .red), offset: 0),
            CapturedFrame(image: makeImage(color: .blue), offset: 24, physicalOffset: 30)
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

        let loadedFrames = try FrameExporter.load(from: record.directory)
        XCTAssertEqual(loadedFrames.map(\.physicalOffset), [0, 30])
    }

    /// 连续保存四次后只保留创建时间最新的三条记录。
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

    /// 标记用例复制完整目录，并保留原 recent 记录供设置页继续查看。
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

    /// 清空最近记录不得删除 cases 中已标记的副本。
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

    /// 创建单色小图，降低诊断落盘测试的编码成本和不确定性。
    private func makeImage(color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12))
        image.lockFocus()
        color.setFill()
        NSRect(x: 0, y: 0, width: 12, height: 12).fill()
        image.unlockFocus()
        return image
    }

    /// 生成只差秒数的稳定日期，明确控制 retention 排序。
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
