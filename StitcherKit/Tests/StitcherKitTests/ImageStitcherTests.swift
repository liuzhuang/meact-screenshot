import XCTest
import AppKit
@testable import StitcherKit

/// 用合成稠密/稀疏帧覆盖增量与最终合成：位移必须有视觉证据，重复帧不增长，真实尾帧不被突降保护放大。
final class ImageStitcherTests: XCTestCase {

    // MARK: - 辅助

    /// 创建测试用渐变图，直接以物理像素为单位（scale=1 的位图，无 Retina 缩放歧义）
    private func makeBitmapImage(pixelWidth: Int, pixelHeight: Int) -> NSImage {
        // 用 NSBitmapImageRep 直接创建物理像素位图，避免 lockFocus 的 Retina 2x 问题
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSImage(size: NSSize(width: pixelWidth, height: pixelHeight))
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

        for y in 0..<pixelHeight {
            let ratio = CGFloat(y) / CGFloat(pixelHeight)
            let hue = (ratio * 0.8) + 0.05
            NSColor(hue: hue, saturation: 0.7, brightness: 0.9, alpha: 1.0).setFill()
            NSRect(x: 0, y: CGFloat(y), width: CGFloat(pixelWidth), height: 1).fill()
        }

        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: NSSize(width: pixelWidth, height: pixelHeight))
        image.addRepresentation(bitmap)
        return image
    }

    /// 获取 NSImage 实际物理像素高度
    private func pixelHeight(of image: NSImage) -> Int? {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.pixelsHigh
    }

    /// 构造带少量稳定几何特征和大面积空白的长图，用于检验稀疏页面位移。
    private func makeSparseFeatureImage(pixelWidth: Int, pixelHeight: Int) -> NSImage {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSImage(size: NSSize(width: pixelWidth, height: pixelHeight))
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight).fill()

        let accent = NSColor(calibratedRed: 0.37, green: 0.43, blue: 0.88, alpha: 1)
        let secondary = NSColor(calibratedWhite: 0.24, alpha: 1)
        let subtle = NSColor(calibratedWhite: 0.82, alpha: 1)

        accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: 44, y: 1040, width: 320, height: 28), xRadius: 10, yRadius: 10).fill()
        NSBezierPath(roundedRect: NSRect(x: 44, y: 760, width: 280, height: 28), xRadius: 10, yRadius: 10).fill()
        NSBezierPath(roundedRect: NSRect(x: 44, y: 440, width: 260, height: 28), xRadius: 10, yRadius: 10).fill()

        subtle.setFill()
        NSBezierPath(roundedRect: NSRect(x: 44, y: 940, width: 540, height: 116), xRadius: 16, yRadius: 16).fill()
        NSBezierPath(roundedRect: NSRect(x: 44, y: 660, width: 540, height: 116), xRadius: 16, yRadius: 16).fill()
        NSBezierPath(roundedRect: NSRect(x: 44, y: 340, width: 540, height: 116), xRadius: 16, yRadius: 16).fill()

        secondary.setFill()
        let diamond = NSBezierPath()
        diamond.move(to: NSPoint(x: 120, y: 990))
        diamond.line(to: NSPoint(x: 170, y: 1040))
        diamond.line(to: NSPoint(x: 220, y: 990))
        diamond.line(to: NSPoint(x: 170, y: 940))
        diamond.close()
        diamond.fill()

        let lowerDiamond = NSBezierPath()
        lowerDiamond.move(to: NSPoint(x: 120, y: 710))
        lowerDiamond.line(to: NSPoint(x: 170, y: 760))
        lowerDiamond.line(to: NSPoint(x: 220, y: 710))
        lowerDiamond.line(to: NSPoint(x: 170, y: 660))
        lowerDiamond.close()
        lowerDiamond.fill()

        accent.setFill()
        for x in stride(from: 380, through: 520, by: 70) {
            NSBezierPath(roundedRect: NSRect(x: x, y: 620, width: 36, height: 36), xRadius: 8, yRadius: 8).fill()
        }

        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: NSSize(width: pixelWidth, height: pixelHeight))
        image.addRepresentation(bitmap)
        return image
    }

    /// 按物理像素 Y 范围从真值图裁帧，避免 NSImage 逻辑尺寸参与夹具生成。
    private func cropImage(_ image: NSImage, y: Int, height: Int) -> NSImage {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let cgImage = bitmap.cgImage,
              let cropped = cgImage.cropping(to: CGRect(x: 0, y: y, width: cgImage.width, height: height)) else {
            return NSImage(size: .zero)
        }
        return NSImage(cgImage: cropped, size: NSSize(width: cgImage.width, height: height))
    }

    /// 在相同页面帧上加入小面积黑色光标变化，模拟未滚动时的瞬时前景。
    private func imageByDrawingTransientCursor(on image: NSImage) -> NSImage {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: cgImage.width,
                height: cgImage.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return image
        }
        context.interpolationQuality = .none
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        context.setFillColor(NSColor.black.cgColor)
        context.fillEllipse(in: CGRect(x: 304, y: 188, width: 18, height: 18))
        guard let result = context.makeImage() else { return image }
        return NSImage(cgImage: result, size: image.size)
    }

    // MARK: - 纯物理几何拼接测试（关闭 Vision）

    /// 无重叠：3 帧 × 400px = 1200px，结果应精确匹配
    func testGeometry_NoOverlap_3Frames() throws {
        let W = 400, H = 1200, sliceH = 400
        let original = makeBitmapImage(pixelWidth: W, pixelHeight: H)
        guard let origPxH = pixelHeight(of: original) else { return XCTFail("无法读取原图") }

        print("[Test] 原图物理像素高度: \(origPxH)")
        XCTAssertEqual(origPxH, H, "makeGradientImage 物理高度应为 \(H)")

        let result = StitcherTestHelper.runTest(
            originalImage: original,
            sliceHeight: sliceH,
            overlapHeight: 0,
            scale: 1.0,
            useVision: false,
            tolerance: 2
        )
        print(result.message)
        XCTAssertTrue(result.isSuccess, result.message)
    }

    /// 带重叠 150px：step=350
    func testGeometry_WithOverlap_150px() {
        let W = 400, H = 1500, sliceH = 500, overlapH = 150
        let original = makeBitmapImage(pixelWidth: W, pixelHeight: H)

        let result = StitcherTestHelper.runTest(
            originalImage: original,
            sliceHeight: sliceH,
            overlapHeight: overlapH,
            scale: 1.0,
            useVision: false,
            tolerance: 5
        )
        print(result.message)
        XCTAssertTrue(result.isSuccess, result.message)
    }

    /// 两帧大重叠（50%）
    func testGeometry_TwoFrames_HeavyOverlap() {
        let W = 300, H = 700, sliceH = 500, overlapH = 300
        let original = makeBitmapImage(pixelWidth: W, pixelHeight: H)

        let result = StitcherTestHelper.runTest(
            originalImage: original,
            sliceHeight: sliceH,
            overlapHeight: overlapH,
            scale: 1.0,
            useVision: false,
            tolerance: 5
        )
        print(result.message)
        XCTAssertTrue(result.isSuccess, result.message)
    }

    /// 单帧直接透传
    func testSingleFrame_Passthrough() {
        let original = makeBitmapImage(pixelWidth: 400, pixelHeight: 800)
        guard let origH = pixelHeight(of: original) else { return XCTFail("") }

        let frame = CapturedFrame(image: original, offset: 0.0)
        let result = ImageStitcher.shared.fastStitch(frames: [frame], scale: 1.0, useVision: false)

        guard let resultH = pixelHeight(of: result) else { return XCTFail("无法读取结果图") }
        XCTAssertEqual(resultH, origH, "单帧应直接返回原图，高度不变")
        print("✅ 单帧透传: \(resultH)px")
    }

    /// 最终 resolved 路径应严格按已记录 offsets 恢复真值高度，不重新调用 Vision。
    func testResolvedStitching_UsesStoredOffsetsWithoutVision() throws {
        let original = makeBitmapImage(pixelWidth: 400, pixelHeight: 900)
        let frames = [
            CapturedFrame(image: cropImage(original, y: 500, height: 400), offset: 0),
            CapturedFrame(image: cropImage(original, y: 250, height: 400), offset: 250),
            CapturedFrame(image: cropImage(original, y: 0, height: 400), offset: 250)
        ]

        let image = try XCTUnwrap(ImageStitcher().stitchResolved(frames: frames, scale: 1))

        XCTAssertEqual(pixelHeight(of: image), 900)
    }

    /// 已解析为零位移的重复帧不得增加最终输出高度。
    func testResolvedStitching_ZeroOffsetDoesNotAppendDuplicateFrame() throws {
        let frame = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 412)
        let frames = [
            CapturedFrame(image: frame, offset: 0),
            CapturedFrame(image: frame, offset: 0)
        ]

        let image = try XCTUnwrap(ImageStitcher().stitchResolved(frames: frames, scale: 1))

        XCTAssertEqual(pixelHeight(of: image), 412)
    }

    /// 关闭突降保护的短尾必须按精确记录位移追加。
    func testResolvedStitching_TinyTailUsesExactStoredOffset() throws {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 1200)
        let frameHeight = 360
        let frames = [
            CapturedFrame(image: cropImage(original, y: 840, height: frameHeight), offset: 0),
            CapturedFrame(image: cropImage(original, y: 620, height: frameHeight), offset: 220),
            CapturedFrame(image: cropImage(original, y: 400, height: frameHeight), offset: 220),
            CapturedFrame(
                image: cropImage(original, y: 380, height: frameHeight),
                offset: 20,
                allowsOffsetStabilization: false
            )
        ]

        let image = try XCTUnwrap(ImageStitcher().stitchResolved(frames: frames, scale: 1))

        XCTAssertEqual(pixelHeight(of: image), frameHeight + 220 + 220 + 20)
    }

    /// 采集阶段记录的稀疏视觉 offsets 在最终 resolved 合成中应复现同一高度。
    func testResolvedStitching_MatchesVisionResultForRecordedSparseOffsets() throws {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 1200)
        let frameHeight = 360
        let images = [
            cropImage(original, y: 840, height: frameHeight),
            cropImage(original, y: 620, height: frameHeight),
            cropImage(original, y: 400, height: frameHeight),
            cropImage(original, y: 380, height: frameHeight)
        ]
        let physicalOffsets = [0.0, 220, 220, 20]
        let stabilization = [true, true, true, false]
        let captureStitcher = ImageStitcher()
        _ = captureStitcher.startStitching(with: images[0], previewMaximumPixelWidth: 320)
        var frames = [CapturedFrame(image: images[0], offset: 0)]

        for index in 1..<images.count {
            let outcome = try XCTUnwrap(
                captureStitcher.addImage(
                    images[index],
                    physicalOffset: physicalOffsets[index],
                    applySuddenDropProtection: stabilization[index]
                )
            )
            guard case .accepted(let result) = outcome else {
                return XCTFail("Expected accepted outcome for sparse offsets fixture")
            }
            frames.append(
                CapturedFrame(
                    image: images[index],
                    offset: result.resolvedOffset,
                    allowsOffsetStabilization: stabilization[index]
                )
            )
        }

        let visionImage = try XCTUnwrap(ImageStitcher().stitch(frames: frames, scale: 1, useVision: true))
        let resolvedImage = try XCTUnwrap(ImageStitcher().stitchResolved(frames: frames, scale: 1))

        XCTAssertEqual(pixelHeight(of: resolvedImage), pixelHeight(of: visionImage))
        XCTAssertEqual(resolvedImage.size.width, visionImage.size.width)
    }

    /// 增量结果应返回可信位移，且预览宽度被限制到请求的 320 物理像素。
    func testIncrementalPreview_ReturnsResolvedOffsetAndCapsPixelWidth() throws {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 1320)
        let previous = cropImage(original, y: 700, height: 412)
        let current = cropImage(original, y: 528, height: 412)
        let stitcher = ImageStitcher()

        let initialPreview = stitcher.startStitching(
            with: previous,
            previewMaximumPixelWidth: 320
        )
        let outcome = try XCTUnwrap(stitcher.addImage(current, physicalOffset: 212))
        guard case .accepted(let result) = outcome else {
            return XCTFail("Expected accepted outcome")
        }
        let initialCG = try XCTUnwrap(initialPreview.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let previewCG = try XCTUnwrap(result.previewImage.cgImage(forProposedRect: nil, context: nil, hints: nil))

        XCTAssertEqual(initialCG.width, 320)
        XCTAssertEqual(previewCG.width, 320)
        XCTAssertEqual(result.resolvedOffset, 172, accuracy: 12)
        XCTAssertEqual(
            previewCG.height,
            Int(round(Double(412) * 320 / 620)) + Int(round(result.resolvedOffset * 320 / 620)),
            accuracy: 3
        )
    }

    /// 重复帧被接受为零位移时，预览高度保持不变。
    func testIncrementalPreview_DuplicateFrameKeepsCurrentHeight() throws {
        let frame = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 412)
        let stitcher = ImageStitcher()
        let initialPreview = stitcher.startStitching(with: frame, previewMaximumPixelWidth: 320)

        let outcome = try XCTUnwrap(stitcher.addImage(frame, physicalOffset: 180))
        guard case .accepted(let result) = outcome else {
            return XCTFail("Expected accepted duplicate outcome")
        }
        let initialCG = try XCTUnwrap(initialPreview.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let previewCG = try XCTUnwrap(result.previewImage.cgImage(forProposedRect: nil, context: nil, hints: nil))

        XCTAssertEqual(result.resolvedOffset, 0)
        XCTAssertEqual(previewCG.height, initialCG.height)
    }

    /// 预览合成失败不能丢失已解析位移，返回值应保留上一张可用预览。
    func testIncrementalPreview_CompositionFailureKeepsResolvedOffsetAndLastPreview() throws {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 1320)
        let previous = cropImage(original, y: 700, height: 412)
        let current = cropImage(original, y: 528, height: 412)
        let stitcher = ImageStitcher(previewComposer: { _, _, _ in nil })
        let initialPreview = stitcher.startStitching(
            with: previous,
            previewMaximumPixelWidth: 320
        )

        let outcome = try XCTUnwrap(stitcher.addImage(current, physicalOffset: 212))
        guard case .accepted(let result) = outcome else {
            return XCTFail("Expected accepted outcome")
        }
        let initialCG = try XCTUnwrap(initialPreview.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let previewCG = try XCTUnwrap(result.previewImage.cgImage(forProposedRect: nil, context: nil, hints: nil))

        XCTAssertEqual(result.resolvedOffset, 172, accuracy: 12)
        XCTAssertEqual(previewCG.width, initialCG.width)
        XCTAssertEqual(previewCG.height, initialCG.height)
    }

    /// 稀疏页面的视觉匹配应把有噪声的物理先验修正到真实 172 像素。
    func testVision_CorrectsSparseContentOffset() {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 1320)
        let previous = cropImage(original, y: 700, height: 412)
        let current = cropImage(original, y: 528, height: 412)
        let actualOffset = 172.0
        let noisyPhysicalOffset = 212.0

        let offset = ImageStitcher.shared.estimateRelativeOffset(
            currentImage: current,
            previousImage: previous,
            physicalOffset: noisyPhysicalOffset,
            useVision: true
        )

        XCTAssertNotNil(offset, "稀疏内容场景应该能得到可信位移")
        XCTAssertEqual(offset ?? 0, actualOffset, accuracy: 1)
    }

    /// 物理先验与像素证据严重冲突时必须返回 nil，而不是强行按滚动量拼接。
    func testPhysicalOffsetRejectsWildVisualMismatch() throws {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 1800)
        let previous = cropImage(original, y: 700, height: 900)
        let current = cropImage(original, y: 381, height: 900)

        let offset = ImageStitcher().estimateRelativeOffset(
            currentImage: current,
            previousImage: previous,
            physicalOffset: 800,
            sequencePrior: 800,
            useVision: true,
            applySuddenDropProtection: false
        )

        XCTAssertNil(offset)
    }

    /// 物理量和旧序列先验都无法被视觉证实时，不能任选其一作为位移。
    func testPhysicalOffsetOverridesStaleSequencePrior() throws {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 4000)
        let previous = cropImage(original, y: 2000, height: 1600)
        let current = cropImage(original, y: 800, height: 1600)

        let offset = ImageStitcher().estimateRelativeOffset(
            currentImage: current,
            previousImage: previous,
            physicalOffset: 1062,
            sequencePrior: 1200,
            useVision: true,
            applySuddenDropProtection: false
        )

        XCTAssertNil(offset)
    }

    /// 只有光标变化的同一页面应识别为零位移重复帧。
    func testVision_DuplicatePageWithTransientCursorResolvesToZero() throws {
        let frame = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 412)
        let frameWithCursor = imageByDrawingTransientCursor(on: frame)

        let offset = ImageStitcher().estimateRelativeOffset(
            currentImage: frameWithCursor,
            previousImage: frame,
            physicalOffset: 180,
            useVision: true,
            applySuddenDropProtection: false
        )

        XCTAssertEqual(try XCTUnwrap(offset), 0, accuracy: 1)
    }

    /// 恰好达到最低可用位移的八像素滚动不能被重复帧容差吞掉。
    func testVision_EightPixelScrollIsNotClassifiedAsDuplicate() throws {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 1320)
        let previous = cropImage(original, y: 700, height: 412)
        let current = cropImage(original, y: 692, height: 412)

        let offset = ImageStitcher().estimateRelativeOffset(
            currentImage: current,
            previousImage: previous,
            physicalOffset: 8,
            useVision: true,
            applySuddenDropProtection: false
        )

        XCTAssertEqual(try XCTUnwrap(offset), 8, accuracy: 1)
    }

    /// 强视觉证据支持的 87 像素尾部可突破此前 361 像素序列先验。
    func testVision_ShortTailCanOverrideSequencePrior() throws {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 1800)
        let previous = cropImage(original, y: 700, height: 900)
        let current = cropImage(original, y: 613, height: 900)

        let offset = ImageStitcher().estimateRelativeOffset(
            currentImage: current,
            previousImage: previous,
            sequencePrior: 361,
            useVision: true,
            applySuddenDropProtection: false
        )

        XCTAssertEqual(try XCTUnwrap(offset), 87, accuracy: 1)
    }

    /// 批量视觉拼接同样不能为重复帧追加重复内容。
    func testStitching_DuplicateFrameDoesNotAppendContent() {
        let frame = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 412)
        let frames = [
            CapturedFrame(image: frame, offset: 0),
            CapturedFrame(image: frame, offset: 180)
        ]

        guard let image = ImageStitcher.shared.stitch(frames: frames, scale: 1.0, useVision: true) else {
            return XCTFail("Expected duplicate frames to produce a stitched image")
        }

        XCTAssertEqual(pixelHeight(of: image), 412, "A visually identical frame means the page did not advance and should not add repeated content")
    }

    /// 显式关闭保护的尾帧只追加真实 20 像素，不被稳定到常规 220 像素。
    func testStitching_TinyTailFrameIsNotExpandedBySuddenDropProtection() {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 1200)
        let frameHeight = 360
        let first = cropImage(original, y: 840, height: frameHeight)
        let second = cropImage(original, y: 620, height: frameHeight)
        let third = cropImage(original, y: 400, height: frameHeight)
        let tail = cropImage(original, y: 380, height: frameHeight)
        let frames = [
            CapturedFrame(image: first, offset: 0),
            CapturedFrame(image: second, offset: 220),
            CapturedFrame(image: third, offset: 220),
            CapturedFrame(image: tail, offset: 20, allowsOffsetStabilization: false)
        ]

        guard let image = ImageStitcher.shared.stitch(frames: frames, scale: 1.0, useVision: false) else {
            return XCTFail("Expected tail frames to produce a stitched image")
        }

        XCTAssertEqual(pixelHeight(of: image), frameHeight + 220 + 220 + 20, "A tiny tail frame should only append the actual tail movement")
    }

    /// 同一逻辑选区在 1x、2x、3x 图片上应按比例得到向外取整的像素框。
    func testCaptureGeometry_PixelCropRect_RemainsAlignedAcrossScales() {
        let screenFrame = CGRect(x: 0, y: 0, width: 300, height: 200)
        let selectionRect = CGRect(x: 20.25, y: 30.25, width: 50.5, height: 40.25)
        let expectations: [(CGSize, CGRect)] = [
            (CGSize(width: 300, height: 200), CGRect(x: 20, y: 129, width: 51, height: 41)),
            (CGSize(width: 600, height: 400), CGRect(x: 40, y: 259, width: 102, height: 81)),
            (CGSize(width: 900, height: 600), CGRect(x: 60, y: 388, width: 153, height: 122))
        ]

        for (pixelSize, expectedRect) in expectations {
            let cropRect = CaptureGeometry.pixelCropRect(
                selectionRect: selectionRect,
                screenFrame: screenFrame,
                imagePixelSize: pixelSize
            )

            XCTAssertEqual(cropRect?.origin.x, expectedRect.origin.x)
            XCTAssertEqual(cropRect?.origin.y, expectedRect.origin.y)
            XCTAssertEqual(cropRect?.size.width, expectedRect.size.width)
            XCTAssertEqual(cropRect?.size.height, expectedRect.size.height)
        }
    }

    /// planner 只消费正的记录位移，且记录值不能超过物理滚动先验。
    func testCaptureGeometry_SafeConsumedOffset_PrefersRecordedButNeverOverConsumes() {
        XCTAssertEqual(CaptureGeometry.safeConsumedOffset(recordedOffset: 132, physicalOffset: 180), 132)
        XCTAssertEqual(CaptureGeometry.safeConsumedOffset(recordedOffset: 220, physicalOffset: 180), 180)
        XCTAssertEqual(CaptureGeometry.safeConsumedOffset(recordedOffset: nil, physicalOffset: 180), 0)
        XCTAssertEqual(CaptureGeometry.safeConsumedOffset(recordedOffset: 0, physicalOffset: 180), 0)
    }

    /// 运行时增量路径若只剩物理兜底必须返回 rejected，而非污染接受帧集。
    func testIncrementalAddImage_RejectsWhenOnlyPhysicalFallbackWouldApply() throws {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 1800)
        let previous = cropImage(original, y: 700, height: 900)
        let current = cropImage(original, y: 381, height: 900)
        let stitcher = ImageStitcher()
        _ = stitcher.startStitching(with: previous, previewMaximumPixelWidth: 320)

        let outcome = stitcher.addImage(
            current,
            physicalOffset: 800,
            applySuddenDropProtection: false
        )

        guard case .rejected = outcome else {
            return XCTFail("Expected rejected outcome when visual evidence is insufficient")
        }
    }

    /// 普通构建中长截屏预览仍应存在并完整落在副屏 frame 内。
    func testScrollCaptureOverlayLayout_KeepsPreviewVisibleOutsideDebugMode() {
        let screenFrame = CGRect(x: 1440, y: -120, width: 1512, height: 982)
        let selection = CGRect(x: 1840, y: 120, width: 520, height: 520)

        let layout = ScrollCaptureOverlayLayout.frames(
            selectionInScreen: selection,
            screenFrame: screenFrame
        )

        XCTAssertNotNil(layout.preview)
        XCTAssertTrue(screenFrame.contains(layout.indicator))
        XCTAssertTrue(screenFrame.contains(layout.preview!))
    }

    /// 预览包含复制按钮，因此其窗口必须允许鼠标事件。
    func testScrollCaptureOverlayLayout_PreviewAcceptsMouseEventsForCopyAction() {
        let screenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let selection = CGRect(x: 460, y: 240, width: 480, height: 420)

        let layout = ScrollCaptureOverlayLayout.frames(
            selectionInScreen: selection,
            screenFrame: screenFrame
        )

        XCTAssertTrue(layout.previewAcceptsMouseEvents, "The preview contains a copy button, so its window must receive mouse events.")
    }

    /// 右侧空间不足且会盖住选区时，预览应翻到左侧并完全避让。
    func testScrollCaptureOverlayLayout_PreviewMovesLeftWhenRightSideWouldOverlapSelection() throws {
        let screenFrame = CGRect(x: 0, y: 0, width: 800, height: 700)
        let selection = CGRect(x: 500, y: 160, width: 260, height: 360)

        let layout = ScrollCaptureOverlayLayout.frames(
            selectionInScreen: selection,
            screenFrame: screenFrame
        )

        let preview = try XCTUnwrap(layout.preview)
        XCTAssertLessThanOrEqual(preview.maxX, selection.minX - ScrollCaptureOverlayLayout.margin)
        XCTAssertFalse(preview.intersects(selection), "The long-screenshot preview accepts mouse events and should avoid covering the selected scroll region when a side has room.")
    }



    /// 负原点副屏上的工具栏应夹在该屏可见区域，并在选区上方回退。
    func testCaptureToolbarLayout_ClampsWithinSecondaryDisplayWithNegativeOrigin() {
        let visibleFrame = CGRect(x: -1512, y: 48, width: 1512, height: 944)
        let selection = CGRect(x: -1488, y: 72, width: 220, height: 140)
        let toolbarSize = CGSize(width: 260, height: 44)

        let frame = CaptureToolbarLayout.frame(
            selectionInScreen: selection,
            visibleFrame: visibleFrame,
            toolbarSize: toolbarSize
        )

        XCTAssertTrue(visibleFrame.contains(frame))
        XCTAssertEqual(frame.minX, visibleFrame.minX + CaptureToolbarLayout.sideInset)
        XCTAssertGreaterThan(frame.minY, selection.maxY)
    }

    /// 工具栏宽于可见区域时应收缩宽度而不是越出屏幕。
    func testCaptureToolbarLayout_FitsOversizedToolbarInsideVisibleFrame() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 180, height: 120)
        let selection = CGRect(x: 70, y: 30, width: 40, height: 24)
        let toolbarSize = CGSize(width: 260, height: 44)

        let frame = CaptureToolbarLayout.frame(
            selectionInScreen: selection,
            visibleFrame: visibleFrame,
            toolbarSize: toolbarSize
        )

        XCTAssertTrue(visibleFrame.contains(frame))
        XCTAssertEqual(frame.width, visibleFrame.width - CaptureToolbarLayout.sideInset * 2)
        XCTAssertEqual(frame.height, toolbarSize.height)
    }

    /// 可见区域小于全部内边距时，工具栏直接退化为该区域 frame。
    func testCaptureToolbarLayout_RemainsInsideTinyVisibleFrame() {
        let visibleFrame = CGRect(x: 40, y: -20, width: 8, height: 8)
        let selection = CGRect(x: 42, y: -18, width: 2, height: 2)
        let toolbarSize = CGSize(width: 260, height: 44)

        let frame = CaptureToolbarLayout.frame(
            selectionInScreen: selection,
            visibleFrame: visibleFrame,
            toolbarSize: toolbarSize
        )

        XCTAssertTrue(visibleFrame.contains(frame))
        XCTAssertEqual(frame.origin, visibleFrame.origin)
        XCTAssertEqual(frame.size, visibleFrame.size)
    }

    /// 工具栏内点击保留会话，外部点击才触发取消。
    func testCaptureToolbarOutsideClickPolicy_DismissesOnlyWhenClickLeavesToolbar() {
        let toolbarFrame = CGRect(x: 100, y: 100, width: 240, height: 44)

        XCTAssertEqual(
            CaptureToolbarOutsideClickPolicy.action(toolbarFrame: toolbarFrame, clickLocation: CGPoint(x: 120, y: 120)),
            .keepToolbar
        )
        XCTAssertEqual(
            CaptureToolbarOutsideClickPolicy.action(toolbarFrame: toolbarFrame, clickLocation: CGPoint(x: 40, y: 120)),
            .dismissCapture
        )
    }

    /// 面板既能成为 key window，又必须高于 `.screenSaver` 遮罩接收首击。
    func testCaptureToolbarPanel_StaysAboveScreenSaverCaptureOverlay() {
        let panel = CaptureToolbarWindowConfiguration.makePanel()

        XCTAssertTrue(
            panel.canBecomeKey,
            "The toolbar must become key so SwiftUI buttons receive their first click."
        )
        XCTAssertGreaterThan(
            panel.level.rawValue,
            NSWindow.Level.screenSaver.rawValue,
            "The toolbar must stay above the full-screen capture overlay so its buttons receive clicks."
        )
    }

    /// 连续菜单点击或热键不能叠加会话，结束后才恢复可启动状态。
    func testCaptureSessionGate_AllowsOnlyOneActiveCaptureUntilEnded() {
        var gate = CaptureSessionGate()

        XCTAssertTrue(gate.begin())
        XCTAssertFalse(gate.begin(), "Repeated menu clicks or hotkeys must not queue duplicate capture sessions.")

        gate.end()

        XCTAssertTrue(gate.begin())
    }

    /// 默认展示字符串必须与实际注册的 Control-A 配置一致。
    func testCaptureHotkeyPreferences_DefaultDisplayMatchesRegisteredShortcut() {
        XCTAssertEqual(CaptureHotkeyPreferences.defaultDisplayString, "⌃A")
    }

    /// Command-Option-C 应按 macOS 符号顺序格式化为可读设置文案。
    func testCaptureHotkeyPreferences_FormatsRecordedShortcuts() {
        let display = CaptureHotkeyPreferences.displayString(
            modifiers: CaptureHotkeyPreferences.commandModifier | CaptureHotkeyPreferences.optionModifier,
            keyCode: 8
        )

        XCTAssertEqual(display, "⌥⌘C")
    }

    /// 较早菜单栏提示的计时器不能清除后来显示的错误图标。
    func testTransientStatusState_OnlyLatestTokenCanReset() {
        var state = TransientStatusState(defaultSymbolName: "camera.viewfinder")

        let first = state.show(symbolName: "doc.on.clipboard.fill")
        let second = state.show(symbolName: "exclamationmark.triangle.fill")

        XCTAssertFalse(state.shouldReset(token: first), "Older transient status timers must not clear newer menu bar feedback.")
        XCTAssertEqual(state.currentSymbolName, "exclamationmark.triangle.fill")
        XCTAssertTrue(state.shouldReset(token: second))
        XCTAssertEqual(state.currentSymbolName, "camera.viewfinder")
    }

    /// 较早复制反馈的 Token 不能关闭后来再次触发的成功状态。
    func testTransientFlagState_OnlyLatestTokenCanReset() {
        var state = TransientFlagState()

        let first = state.show()
        let second = state.show()

        XCTAssertTrue(state.isActive)
        XCTAssertFalse(state.shouldReset(token: first), "Older timers must not clear newer transient UI feedback.")
        XCTAssertTrue(state.isActive)
        XCTAssertTrue(state.shouldReset(token: second))
        XCTAssertFalse(state.isActive)
    }

    /// 设置窗口保持固定尺寸、原生样式、autosave 名称和关闭后复用策略。
    func testSettingsWindowConfiguration_UsesStableAutosaveNameAndNativeStyle() {
        let configuration = SettingsWindowConfiguration.default

        XCTAssertEqual(configuration.title, "截屏助手设置")
        XCTAssertEqual(configuration.contentSize, NSSize(width: 520, height: 560))
        XCTAssertEqual(configuration.frameAutosaveName, "MeactShotNote.SettingsWindow")
        XCTAssertTrue(configuration.styleMask.contains(.titled))
        XCTAssertTrue(configuration.styleMask.contains(.closable))
        XCTAssertTrue(configuration.styleMask.contains(.miniaturizable))
        XCTAssertFalse(configuration.releasesWhenClosed)
    }

    /// 已授权无提示，等待授权与拒绝分别映射到不同图标和文案。
    func testScreenCapturePermissionPresentation_MapsPromptedAndDeniedStatuses() {
        XCTAssertNil(ScreenCapturePermissionPresentation.statusFeedback(for: .granted))

        let prompted = ScreenCapturePermissionPresentation.statusFeedback(for: .prompted)
        XCTAssertEqual(prompted?.symbolName, "hourglass")
        XCTAssertEqual(prompted?.description, "等待屏幕录制授权")

        let denied = ScreenCapturePermissionPresentation.statusFeedback(for: .denied)
        XCTAssertEqual(denied?.symbolName, "exclamationmark.triangle.fill")
        XCTAssertEqual(denied?.description, "需要屏幕录制权限")
    }

    /// multipart 请求体必须包含三个字段、正确 CRLF 和闭合 boundary。
    func testMultipartFormDataBuilder_BuildsUploadBodyWithoutForceUnwraps() throws {
        let body = MultipartFormDataBuilder.screenshotUploadBody(
            imageData: Data("PNG".utf8),
            type: "area",
            timestampMilliseconds: 123456,
            filename: "screenshot.png",
            boundary: "Boundary-Test"
        )

        let text = try XCTUnwrap(String(data: body, encoding: .utf8))
        XCTAssertTrue(text.contains("--Boundary-Test\r\n"))
        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"image\"; filename=\"screenshot.png\"\r\n"))
        XCTAssertTrue(text.contains("Content-Type: image/png\r\n\r\n"))
        XCTAssertTrue(text.contains("PNG\r\n"))
        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"type\"\r\n\r\narea\r\n"))
        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"timestamp\"\r\n\r\n123456\r\n"))
        XCTAssertTrue(text.hasSuffix("--Boundary-Test--\r\n"))
    }

    /// 2x 预览采集下的稀疏帧全部接受后，最终全分辨率高度应落在真值范围。
    func testVision_SparseContentStitchesAccuratelyAt2x() throws {
        let original = makeSparseFeatureImage(pixelWidth: 620, pixelHeight: 1320)
        let frameHeight = 360
        let images = [
            cropImage(original, y: 840, height: frameHeight),
            cropImage(original, y: 620, height: frameHeight),
            cropImage(original, y: 400, height: frameHeight),
            cropImage(original, y: 380, height: frameHeight)
        ]
        let physicalOffsets = [0.0, 220.0, 220.0, 20.0]
        let stabilization = [true, true, true, false]
        let stitcher = ImageStitcher()
        _ = stitcher.startStitching(with: images[0], previewMaximumPixelWidth: 640)
        var acceptedFrames = [CapturedFrame(image: images[0], offset: 0)]

        for index in 1..<images.count {
            let outcome = stitcher.addImage(
                images[index],
                physicalOffset: physicalOffsets[index],
                applySuddenDropProtection: stabilization[index]
            )
            guard case .accepted(let result) = outcome else {
                return XCTFail("Expected sparse incremental frame \(index) to be accepted")
            }
            acceptedFrames.append(
                CapturedFrame(
                    image: images[index],
                    offset: result.resolvedOffset,
                    allowsOffsetStabilization: stabilization[index]
                )
            )
        }

        let image = try XCTUnwrap(stitcher.stitchResolved(frames: acceptedFrames, scale: 2))
        let resolvedHeight = try XCTUnwrap(pixelHeight(of: image))
        XCTAssertGreaterThanOrEqual(resolvedHeight, frameHeight + 220 + 220)
        XCTAssertLessThanOrEqual(resolvedHeight, 1320)
    }

    /// bundled 真实式滚动夹具按记录 offsets 合成后必须匹配声明高度容差。
    func testVision_RealScrollImage() throws {
        let fixture = try ScrollReplayFixtureCase.load(named: "test-scroll-replay")
        let frames = try fixture.loadFrames()

        let resolved = try XCTUnwrap(
            ImageStitcher.shared.stitchResolved(frames: frames, scale: fixture.scale)
        )
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(resolved.tiffRepresentation)))
        XCTAssertEqual(bitmap.pixelsHigh, fixture.expectedPixelHeight, accuracy: fixture.heightTolerance)
    }
}
