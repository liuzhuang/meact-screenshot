import XCTest
import AppKit
@testable import StitcherKit

/// 显式传入外部诊断 case 时才运行，比较真实帧回放产物与可选真值图的高度、像素和逐行误差。
final class RealFrameStitchTests: XCTestCase {
    /// 对显式外部 case 重新执行视觉拼接，并将产物与可选真值图片比较。
    func testReplayRealFrames() throws {
        let framesDir = try requiredFramesDirectory()
        let artifactDir = try requiredArtifactDirectory(caseDirectory: framesDir)

        let frames = try FrameExporter.load(from: framesDir)
        XCTAssertGreaterThan(frames.count, 1, "至少需要 2 帧才能测试拼接")
        let scale = CGFloat((try? ScrollCaptureDiagnosticsStore.loadRecord(from: framesDir).scale) ?? 2)

        guard let stitched = ImageStitcher.shared.stitch(frames: frames, scale: scale, useVision: true) else {
            XCTFail("无法生成拼接结果")
            return
        }

        let resultPath = artifactDir.appendingPathComponent("replay-result.png")
        let bitmap = try savePNG(stitched, to: resultPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: resultPath.path))
        try assertMatchesExpectedIfPresent(actual: bitmap, in: framesDir)
        print("拼接完成: \(resultPath.path), 尺寸: \(bitmap.pixelsWide)x\(bitmap.pixelsHigh)")
    }

    /// 对同一外部 case 运行纯记录位移路径，区分视觉算法与夹具几何问题。
    func testReplayRealFrames_NoVision() throws {
        let framesDir = try requiredFramesDirectory()
        let artifactDir = try requiredArtifactDirectory(caseDirectory: framesDir)

        let frames = try FrameExporter.load(from: framesDir)
        XCTAssertGreaterThan(frames.count, 1, "至少需要 2 帧才能测试拼接")
        let scale = CGFloat((try? ScrollCaptureDiagnosticsStore.loadRecord(from: framesDir).scale) ?? 2)

        let stitched = ImageStitcher.shared.fastStitch(
            frames: frames,
            scale: scale,
            useVision: false
        )
        let noVisionPath = artifactDir.appendingPathComponent("replay-result-no-vision.png")
        let bitmap = try savePNG(stitched, to: noVisionPath)

        XCTAssertTrue(FileManager.default.fileExists(atPath: noVisionPath.path))
        print("纯物理拼接完成: \(noVisionPath.path), 尺寸: \(bitmap.pixelsWide)x\(bitmap.pixelsHigh)")
    }

    /// 保存回放结果并返回其位图表示，供后续像素误差比较复用。
    private func savePNG(_ image: NSImage, to url: URL) throws -> NSBitmapImageRep {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "RealFrameStitchTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法将图片转为 PNG"])
        }
        try pngData.write(to: url)
        return bitmap
    }

    /// 只接受通过环境变量显式传入的 case；普通测试运行按设计跳过外部数据。
    private func requiredFramesDirectory() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["MEACT_SCROLL_REPLAY_CASE"],
              !path.isEmpty else {
            throw XCTSkip("未设置 MEACT_SCROLL_REPLAY_CASE；请通过 scripts/run_stitcher_test.sh replay <case-dir> 运行")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.path) else {
            throw NSError(
                domain: "RealFrameStitchTests",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "回放 case 不存在：\(directory.path)"]
            )
        }
        return directory
    }

    /// 要求产物目录独立于输入 case，防止测试输出改变下一次回放输入。
    private func requiredArtifactDirectory(caseDirectory: URL) throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["MEACT_SCROLL_REPLAY_ARTIFACT_DIR"],
              !path.isEmpty else {
            throw NSError(
                domain: "RealFrameStitchTests",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "未设置 MEACT_SCROLL_REPLAY_ARTIFACT_DIR"]
            )
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let casePath = caseDirectory.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let artifactPath = directory.path + "/"
        guard !artifactPath.hasPrefix(casePath) else {
            throw NSError(
                domain: "RealFrameStitchTests",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "回放产物目录不能位于 case 目录内"]
            )
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 仅在 case 提供 expected.png 时比较高度、平均通道差和最差行差，否则按显式策略处理缺失真值。
    private func assertMatchesExpectedIfPresent(actual: NSBitmapImageRep, in directory: URL) throws {
        let expectedURL = directory.appendingPathComponent("expected.png")
        guard FileManager.default.fileExists(atPath: expectedURL.path) else {
            if ProcessInfo.processInfo.environment["MEACT_SCROLL_REPLAY_ALLOW_MISSING_EXPECTED"] == "1" {
                print("诊断回放未提供 expected.png，仅生成回放结果")
                return
            }
            throw NSError(
                domain: "RealFrameStitchTests",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "缺少长截屏真值：\(expectedURL.path)"]
            )
        }

        let expected = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: expectedURL)))
        XCTAssertEqual(actual.pixelsWide, expected.pixelsWide, "回放结果宽度与 expected.png 不一致")
        XCTAssertEqual(actual.pixelsHigh, expected.pixelsHigh, "回放结果高度与 expected.png 不一致")
        guard actual.pixelsWide == expected.pixelsWide,
              actual.pixelsHigh == expected.pixelsHigh,
              actual.samplesPerPixel >= 3,
              expected.samplesPerPixel >= 3,
              let actualData = actual.bitmapData,
              let expectedData = expected.bitmapData else { return }

        var totalDiff = 0.0
        var maxRowMeanDiff = 0.0
        for y in 0..<actual.pixelsHigh {
            let actualRow = actualData.advanced(by: y * actual.bytesPerRow)
            let expectedRow = expectedData.advanced(by: y * expected.bytesPerRow)
            var rowDiff = 0.0
            for x in 0..<actual.pixelsWide {
                for channel in 0..<3 {
                    rowDiff += abs(
                        Double(actualRow[x * actual.samplesPerPixel + channel])
                            - Double(expectedRow[x * expected.samplesPerPixel + channel])
                    )
                }
            }
            totalDiff += rowDiff
            maxRowMeanDiff = max(maxRowMeanDiff, rowDiff / Double(actual.pixelsWide * 3))
        }

        let meanChannelDiff = totalDiff / Double(actual.pixelsWide * actual.pixelsHigh * 3)
        print("expected.png 对比：mean=\(meanChannelDiff), maxRowMean=\(maxRowMeanDiff)")
        XCTAssertLessThanOrEqual(meanChannelDiff, 4, "平均通道差超过门槛")
        XCTAssertLessThanOrEqual(maxRowMeanDiff, 16, "最差行均差超过门槛")
    }
}
