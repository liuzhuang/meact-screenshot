import CoreGraphics
import XCTest
@testable import StitcherKit

/// 约束降采样连通域能找出大面积背景，同时过滤不足最小面积的颜色噪点。
final class AutoRegionBackgroundSegmenterTests: XCTestCase {
    /// 构造两块大色域，验证两者都成为背景线索且边界映射正确。
    func testFindsLargeBackgroundColorRegions() throws {
        let image = try makeImage(width: 100, height: 60) { context in
            context.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
            context.setFillColor(CGColor(red: 0.86, green: 0.87, blue: 0.88, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 60))
        }

        let cues = AutoRegionBackgroundSegmenter(
            maxDimension: 100,
            colorTolerance: 8,
            minimumAreaRatio: 0.05
        ).visualCues(in: image, targetSize: CGSize(width: 100, height: 60))

        XCTAssertTrue(cues.contains { $0.rect.minX <= 1 && $0.rect.maxX >= 30 && $0.rect.height >= 58 })
        XCTAssertTrue(cues.contains { $0.rect.minX <= 34 && $0.rect.maxX >= 98 && $0.rect.height >= 58 })
    }

    /// 创建可精确控制填充颜色的测试位图，避免图片编码引入色差。
    private func makeImage(
        width: Int,
        height: Int,
        draw: (CGContext) -> Void
    ) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        draw(context)
        return try XCTUnwrap(context.makeImage())
    }
}
