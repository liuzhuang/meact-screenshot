import AppKit
import XCTest
@testable import StitcherKit

/// 生产分析管线的 smoke 测试，确认真实首页截图无需鼠标锚点也只返回 0/1 个合格主体。
final class AutoRegionProductionAnalyzerTests: XCTestCase {
    /// 生产分析路径 smoke：首页多帖截图在无鼠标契约下返回 0/1 个合格主体。
    /// 具体短帖定位不再依赖旧鼠标锚点矩形；详情页 Top-1 由 AutoRegionImageTests 硬验收。
    func testProductionAnalyzerPicksFixtureRegion() throws {
        let imageURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("TestImages/AutoRegion/x-home-yetone-short.png")
        guard FileManager.default.fileExists(atPath: imageURL.path) else {
            throw XCTSkip("缺少本地测试截图: \(imageURL.path)")
        }
        let cgImage = try XCTUnwrap(NSImage(contentsOf: imageURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
        let candidates = try AutoRegionEngine.candidates(
            cgImage: cgImage,
            targetSize: imageSize,
            limit: AutoRegionEngine.defaultLimit
        )

        XCTAssertLessThanOrEqual(candidates.count, 1)
        let result = try XCTUnwrap(candidates.first)
        XCTAssertGreaterThan(result.rect.width, imageSize.width * 0.20)
        XCTAssertGreaterThan(result.rect.height, 80)
        XCTAssertLessThan(result.rect.height, imageSize.height * 0.55)
        XCTAssertGreaterThan(result.rect.minX, imageSize.width * 0.20)
        XCTAssertLessThan(result.rect.maxX, imageSize.width * 0.95)
    }
}
