import AppKit
import StitcherKit

/// 将真值长图按固定重叠裁成帧，运行增量或物理路径后比较高度、平均通道差和最差行误差。
public struct StitcherTestHelper {

    public struct TestResult {
        public let isSuccess: Bool
        public let originalPixelHeight: Int
        public let stitchedPixelHeight: Int
        public let heightError: Int
        public let meanChannelDiff: Double?
        public let maxRowMeanDiff: Double?
        public let message: String
    }

    /// 执行完整的切片 → 拼接 → 验证流程
    /// - Parameters:
    ///   - originalImage: Ground Truth 长图
    ///   - sliceHeight: 每帧的像素高度（物理像素）
    ///   - overlapHeight: 帧间重叠像素数（物理像素）
    ///   - scale: Retina 倍率，默认 2.0
    ///   - tolerance: 允许的高度误差像素数，默认 10
    public static func runTest(
        originalImage: NSImage,
        sliceHeight: Int = 800,
        overlapHeight: Int = 200,
        scale: CGFloat = 2.0,
        useVision: Bool = true,
        tolerance: Int = 10,
        pixelDiffTolerance: Double = 2.0,
        rowDiffTolerance: Double = 6.0
    ) -> TestResult {
        print("[StitcherTest] 开始测试... 原图逻辑尺寸: \(Int(originalImage.size.width))x\(Int(originalImage.size.height))")

        // 1. 获取原图物理像素高度
        guard let tiff = originalImage.tiffRepresentation,
              let originalBitmap = NSBitmapImageRep(data: tiff) else {
            return TestResult(isSuccess: false, originalPixelHeight: 0, stitchedPixelHeight: 0,
                              heightError: 0, meanChannelDiff: nil, maxRowMeanDiff: nil,
                              message: "❌ 无法解析原始图片")
        }
        let originalPixelHeight = originalBitmap.pixelsHigh
        let originalPixelWidth  = originalBitmap.pixelsWide
        print("[StitcherTest] 原图物理像素: \(originalPixelWidth)x\(originalPixelHeight)")

        // 2. 切片
        let slicedFrames = sliceImage(
            cgImage: originalBitmap.cgImage!,
            totalHeight: originalPixelHeight,
            width: originalPixelWidth,
            sliceHeight: sliceHeight,
            overlapHeight: overlapHeight
        )
        print("[StitcherTest] 已切分成 \(slicedFrames.count) 帧")

        // 3. 构造 CapturedFrame 序列
        let frames: [CapturedFrame] = slicedFrames.map { slice in
            CapturedFrame(image: slice.image, offset: slice.offset)
        }

        // 4. 拼接
        let startTime = Date()
        let stitchedImage: NSImage
        if useVision {
            let stitcher = ImageStitcher()
            _ = stitcher.startStitching(with: frames[0].image)
            var acceptedFrames: [CapturedFrame] = [frames[0]]
            for index in 1..<frames.count {
                let outcome = stitcher.addImage(
                    frames[index].image,
                    physicalOffset: frames[index].offset,
                    applySuddenDropProtection: index < frames.count - 1
                )
                guard case .accepted(let result) = outcome else {
                    break
                }
                acceptedFrames.append(
                    CapturedFrame(
                        image: frames[index].image,
                        offset: result.resolvedOffset,
                        allowsOffsetStabilization: frames[index].allowsOffsetStabilization
                    )
                )
            }
            stitchedImage = stitcher.stitchResolved(frames: acceptedFrames, scale: scale)
                ?? frames[0].image
        } else {
            stitchedImage = ImageStitcher.shared.fastStitch(frames: frames, scale: scale, useVision: useVision)
        }
        let duration = Date().timeIntervalSince(startTime)

        // 5. 测量结果高度
        guard let stitchedTiff = stitchedImage.tiffRepresentation,
              let stitchedBitmap = NSBitmapImageRep(data: stitchedTiff) else {
            return TestResult(isSuccess: false, originalPixelHeight: originalPixelHeight,
                              stitchedPixelHeight: 0, heightError: 0, meanChannelDiff: nil, maxRowMeanDiff: nil,
                              message: "❌ 无法解析拼接结果图片")
        }
        let stitchedPixelHeight = stitchedBitmap.pixelsHigh

        // 6. 验证
        let heightError = abs(originalPixelHeight - stitchedPixelHeight)
        let diffMetrics = pixelDiffMetrics(original: originalBitmap, stitched: stitchedBitmap)
        let meanChannelDiff = diffMetrics?.meanChannelDiff
        let maxRowMeanDiff = diffMetrics?.maxRowMeanDiff

        let heightPass = heightError <= tolerance
        let pixelPass = meanChannelDiff.map { $0 <= pixelDiffTolerance } ?? true
        let rowPass = maxRowMeanDiff.map { $0 <= rowDiffTolerance } ?? true
        let isSuccess = heightPass && pixelPass && rowPass

        let msg = isSuccess
            ? "✅ 通过！耗时: \(String(format: "%.3f", duration))s | 原图: \(originalPixelHeight)px | 结果: \(stitchedPixelHeight)px | 高度误差: \(heightError)px | 平均像素差: \(format(meanChannelDiff)) | 最差行均差: \(format(maxRowMeanDiff))"
            : "❌ 失败！原图: \(originalPixelHeight)px | 结果: \(stitchedPixelHeight)px | 高度误差: \(heightError)px (容差: \(tolerance)px) | 平均像素差: \(format(meanChannelDiff)) (容差: \(pixelDiffTolerance)) | 最差行均差: \(format(maxRowMeanDiff)) (容差: \(rowDiffTolerance))"

        return TestResult(
            isSuccess: isSuccess,
            originalPixelHeight: originalPixelHeight,
            stitchedPixelHeight: stitchedPixelHeight,
            heightError: heightError,
            meanChannelDiff: meanChannelDiff,
            maxRowMeanDiff: maxRowMeanDiff,
            message: msg
        )
    }

    // MARK: - 私有切片逻辑

    /// 将可选误差格式化为固定三位小数，缺失时明确显示 n/a。
    private static func format(_ value: Double?) -> String {
        guard let value else { return "n/a" }
        return String(format: "%.3f", value)
    }

    /// 在同尺寸位图上计算平均通道差和最差行平均差，揭示高度正确但内容错位的拼接。
    private static func pixelDiffMetrics(
        original: NSBitmapImageRep,
        stitched: NSBitmapImageRep
    ) -> (meanChannelDiff: Double, maxRowMeanDiff: Double)? {
        guard original.pixelsWide == stitched.pixelsWide,
              original.pixelsHigh == stitched.pixelsHigh,
              let originalData = original.bitmapData,
              let stitchedData = stitched.bitmapData else {
            return nil
        }

        let width = original.pixelsWide
        let height = original.pixelsHigh
        let originalBytesPerRow = original.bytesPerRow
        let stitchedBytesPerRow = stitched.bytesPerRow
        let originalSamples = max(3, original.samplesPerPixel)
        let stitchedSamples = max(3, stitched.samplesPerPixel)

        var totalDiff: Double = 0
        var maxRowMeanDiff: Double = 0
        let channelsCompared = 3

        for y in 0..<height {
            let originalRow = originalData.advanced(by: y * originalBytesPerRow)
            let stitchedRow = stitchedData.advanced(by: y * stitchedBytesPerRow)
            var rowDiff: Double = 0

            for x in 0..<width {
                let originalPixel = originalRow.advanced(by: x * originalSamples)
                let stitchedPixel = stitchedRow.advanced(by: x * stitchedSamples)

                for channel in 0..<channelsCompared {
                    rowDiff += abs(Double(originalPixel[channel]) - Double(stitchedPixel[channel]))
                }
            }

            let rowMeanDiff = rowDiff / Double(width * channelsCompared)
            maxRowMeanDiff = max(maxRowMeanDiff, rowMeanDiff)
            totalDiff += rowDiff
        }

        let meanChannelDiff = totalDiff / Double(width * height * channelsCompared)
        return (meanChannelDiff, maxRowMeanDiff)
    }

    /// 测试专用：暴露切片结果，便于诊断增量拒帧。
    static func sliceFramesForTesting(
        cgImage: CGImage,
        totalHeight: Int,
        width: Int,
        sliceHeight: Int,
        overlapHeight: Int
    ) -> [(image: NSImage, offset: Double)] {
        let step = sliceHeight - overlapHeight
        var slices: [(image: NSImage, offset: Double)] = []
        var y = 0
        var previousY: Int?

        while y < totalHeight {
            let h = min(sliceHeight, totalHeight - y)
            let cropRect = CGRect(x: 0, y: y, width: width, height: h)
            guard let cropped = cgImage.cropping(to: cropRect) else { break }
            let offset: Double = previousY.map { Double(y - $0) } ?? 0
            slices.append((
                image: NSImage(cgImage: cropped, size: NSSize(width: width, height: h)),
                offset: offset
            ))
            previousY = y
            if y + h >= totalHeight { break }
            y += step
        }

        return slices
    }

    private struct SlicedFrame {
        let image: NSImage
        let offset: Double
    }

    /// 将 CGImage 切成带重叠区域的帧序列（NSImage 包装，带正确的逻辑尺寸）
    private static func sliceImage(
        cgImage: CGImage,
        totalHeight: Int,
        width: Int,
        sliceHeight: Int,
        overlapHeight: Int
    ) -> [SlicedFrame] {
        let step = sliceHeight - overlapHeight
        var slices: [SlicedFrame] = []
        var y = 0
        var previousY: Int?

        while y < totalHeight {
            let h = min(sliceHeight, totalHeight - y)
            let cropRect = CGRect(x: 0, y: y, width: width, height: h)
            guard let cropped = cgImage.cropping(to: cropRect) else { break }

            let offset: Double
            if let previousY {
                offset = Double(y - previousY)
            } else {
                offset = 0
            }

            slices.append(
                SlicedFrame(
                    image: NSImage(cgImage: cropped, size: NSSize(width: width, height: h)),
                    offset: offset
                )
            )
            previousY = y

            if y + h >= totalHeight { break }

            y += step
        }

        return slices
    }
}
