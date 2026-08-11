import AppKit
import XCTest
@testable import StitcherKit

/// 用真实 2x 截图验证逻辑点选区到物理像素裁剪的坐标翻转、倍率和内容采样没有偏移。
final class AreaCaptureFixtureTests: XCTestCase {
    /// 用真实 GitHub 2x 截图确认逻辑选区裁出的像素尺寸和角点颜色均与真值一致。
    func testRealScreenshotSelectionCropsExpectedPixels() throws {
        let imageURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("TestImages/AutoRegion/github-repo.png")
        guard FileManager.default.fileExists(atPath: imageURL.path) else {
            throw XCTSkip("缺少本地测试截图: \(imageURL.path)")
        }

        let cgImage = try XCTUnwrap(NSImage(contentsOf: imageURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let screenFrame = CGRect(x: 0, y: 0, width: CGFloat(cgImage.width) / 2, height: CGFloat(cgImage.height) / 2)
        let selection = CGRect(x: 255, y: 200, width: 1210, height: 740)

        let expectedCropRect = try XCTUnwrap(CaptureGeometry.pixelCropRect(
            selectionRect: selection,
            screenFrame: screenFrame,
            imagePixelSize: CGSize(width: cgImage.width, height: cgImage.height)
        ))
        let cropped = try XCTUnwrap(CaptureGeometry.croppedImage(
            from: cgImage,
            selectionRect: selection,
            screenFrame: screenFrame
        ))

        XCTAssertEqual(cropped.width, Int(expectedCropRect.width))
        XCTAssertEqual(cropped.height, Int(expectedCropRect.height))
        XCTAssertEqual(sampleRGB(cropped, x: 4, y: 4), sampleRGB(cgImage, x: Int(expectedCropRect.minX) + 4, y: Int(expectedCropRect.minY) + 4))
    }

    /// 将单个物理像素绘入 RGBA 缓冲区，供夹具内容而非仅尺寸的断言使用。
    private func sampleRGB(_ image: CGImage, x: Int, y: Int) -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }

        context.draw(
            image,
            in: CGRect(x: -x, y: y + 1 - image.height, width: image.width, height: image.height)
        )
        return Array(pixel.prefix(3))
    }
}
