import AppKit
import XCTest
@testable import StitcherKit

/// 将 bundled JSON 中的裁剪区和已解析位移还原为帧序列，使回放不依赖现场滚动或 ScreenCaptureKit。
struct ScrollReplayFixtureCase: Decodable {
    struct Frame: Decodable {
        let y: Int
        let height: Int
        let offset: Double
        let allowsOffsetStabilization: Bool?
    }

    let sourceImage: String
    let scale: CGFloat
    let expectedPixelWidth: Int
    let expectedPixelHeight: Int
    let heightTolerance: Int
    let frames: [Frame]

    /// 从测试 bundle 解码指定 JSON case，缺失资源时立即使测试失败。
    static func load(named name: String) throws -> ScrollReplayFixtureCase {
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: name,
            withExtension: "json",
            subdirectory: "TestFrames"
        ))
        return try JSONDecoder().decode(ScrollReplayFixtureCase.self, from: Data(contentsOf: url))
    }

    /// 按 JSON 裁剪真值长图并恢复每帧 offset 与突降保护标记。
    func loadFrames() throws -> [CapturedFrame] {
        let imageURL = try XCTUnwrap(Bundle.module.resourceURL?.appendingPathComponent(sourceImage))
        guard FileManager.default.fileExists(atPath: imageURL.path) else {
            throw XCTSkip("缺少本地长截图 fixture: \(imageURL.path)")
        }
        let cgImage = try XCTUnwrap(NSImage(contentsOf: imageURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil))

        return try frames.map { frame in
            let rect = CGRect(x: 0, y: frame.y, width: cgImage.width, height: frame.height)
            let cropped = try XCTUnwrap(cgImage.cropping(to: rect))
            return CapturedFrame(
                image: NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height)),
                offset: frame.offset,
                allowsOffsetStabilization: frame.allowsOffsetStabilization ?? true
            )
        }
    }
}
