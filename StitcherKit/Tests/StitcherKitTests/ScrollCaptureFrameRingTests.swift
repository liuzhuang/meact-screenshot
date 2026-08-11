import CoreGraphics
import XCTest
@testable import StitcherKit

/// 约束帧 ring 只保留最新容量、只取更新序列，并且已提交序列号只能单调前进。
final class ScrollCaptureFrameRingTests: XCTestCase {
    /// 超出容量后淘汰最旧帧，同时 latest 仍返回最大序列。
    func testAppendKeepsBoundedCapacityAndLatest() throws {
        let ring = ScrollCaptureFrameRing(capacity: 2)
        let first = try makeFrame(sequence: 1)
        let second = try makeFrame(sequence: 2)
        let third = try makeFrame(sequence: 3)

        ring.append(first)
        ring.append(second)
        ring.append(third)

        XCTAssertEqual(ring.frames.map(\.sequenceNumber), [2, 3])
        XCTAssertEqual(ring.latest?.sequenceNumber, 3)
    }

    /// 查询只返回严格晚于已提交水位的帧，水位追上后返回 nil。
    func testLatestFrameAfterCommittedSequence() throws {
        let ring = ScrollCaptureFrameRing(capacity: 4)
        ring.append(try makeFrame(sequence: 1))
        ring.append(try makeFrame(sequence: 2))
        ring.append(try makeFrame(sequence: 3))
        ring.markCommitted(sequenceNumber: 2)

        XCTAssertEqual(ring.latestFrame(after: ring.lastCommittedSequenceNumber)?.sequenceNumber, 3)
        XCTAssertNil(ring.latestFrame(after: 3))
    }

    /// 创建共享一像素图片但序列不同的轻量流帧。
    private func makeFrame(sequence: Int) throws -> ScrollStreamFrame {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 4,
                height: 4,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let image = try XCTUnwrap(context.makeImage())
        return ScrollStreamFrame(sequenceNumber: sequence, image: image, capturedAt: Double(sequence))
    }
}
