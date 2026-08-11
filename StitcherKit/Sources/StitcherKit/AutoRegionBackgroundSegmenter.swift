import CoreGraphics
import Foundation

/// 在降采样图上按颜色相似度做连通域扩张，只输出足够大的背景分区，供候选边界吸附而非直接选区。
public struct AutoRegionBackgroundSegmenter {
    private struct Sample {
        let red: Int
        let green: Int
        let blue: Int
    }

    private struct Component {
        let rect: CGRect
        let area: Int
        let seed: Sample
        let sampleBounds: CGRect
    }

    private let maxDimension: Int
    private let colorToleranceSquared: Int
    private let minimumAreaRatio: CGFloat

    public init(
        maxDimension: Int = 110,
        colorTolerance: Int = 18,
        minimumAreaRatio: CGFloat = 0.012
    ) {
        self.maxDimension = maxDimension
        self.colorToleranceSquared = colorTolerance * colorTolerance
        self.minimumAreaRatio = minimumAreaRatio
    }

    /// 在受控采样尺寸上提取颜色连通域，再把合格区域映射回目标坐标并按面积降序输出背景线索。
    public func visualCues(in image: CGImage, targetSize: CGSize) -> [AutoRegionVisualCue] {
        visualCuesWithDiagnostics(in: image, targetSize: targetSize).cues
    }

    /// 与 `visualCues` 共享同一计算，并附带连通域过滤统计供诊断。
    public func visualCuesWithDiagnostics(
        in image: CGImage,
        targetSize: CGSize
    ) -> AutoRegionBackgroundSegmentResult {
        let started = CFAbsoluteTimeGetCurrent()
        var diagnostics = AutoRegionBackgroundDiagnostics()
        guard image.width > 0, image.height > 0, targetSize.width > 0, targetSize.height > 0 else {
            diagnostics.durationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
            return AutoRegionBackgroundSegmentResult(cues: [], diagnostics: diagnostics)
        }

        let sampleSize = self.sampleSize(for: image)
        diagnostics.sampleWidth = sampleSize.width
        diagnostics.sampleHeight = sampleSize.height
        guard let samples = samples(from: image, width: sampleSize.width, height: sampleSize.height) else {
            diagnostics.durationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
            return AutoRegionBackgroundSegmentResult(cues: [], diagnostics: diagnostics)
        }

        let width = sampleSize.width
        let height = sampleSize.height
        var visited = Array(repeating: false, count: width * height)
        let minimumArea = max(6, Int(CGFloat(width * height) * minimumAreaRatio))
        diagnostics.minimumArea = minimumArea
        var components: [Component] = []
        var connectedCount = 0
        var filteredByArea = 0
        var filteredByMappedSize = 0

        for y in 0..<height {
            for x in 0..<width {
                let start = y * width + x
                guard !visited[start] else { continue }

                let seed = samples[start]
                var queue = [start]
                var index = 0
                visited[start] = true
                var minX = x
                var maxX = x
                var minY = y
                var maxY = y

                while index < queue.count {
                    let current = queue[index]
                    index += 1

                    let cx = current % width
                    let cy = current / width
                    minX = min(minX, cx)
                    maxX = max(maxX, cx)
                    minY = min(minY, cy)
                    maxY = max(maxY, cy)

                    for next in neighbors(x: cx, y: cy, width: width, height: height) where !visited[next] {
                        guard colorDistanceSquared(seed, samples[next]) <= colorToleranceSquared else {
                            continue
                        }
                        visited[next] = true
                        queue.append(next)
                    }
                }

                connectedCount += 1
                guard queue.count >= minimumArea else {
                    filteredByArea += 1
                    continue
                }
                let rect = CGRect(
                    x: CGFloat(minX) / CGFloat(width) * targetSize.width,
                    y: CGFloat(minY) / CGFloat(height) * targetSize.height,
                    width: CGFloat(maxX - minX + 1) / CGFloat(width) * targetSize.width,
                    height: CGFloat(maxY - minY + 1) / CGFloat(height) * targetSize.height
                )
                guard rect.width >= targetSize.width * 0.08 || rect.height >= targetSize.height * 0.08 else {
                    filteredByMappedSize += 1
                    continue
                }
                components.append(
                    Component(
                        rect: rect,
                        area: queue.count,
                        seed: seed,
                        sampleBounds: CGRect(
                            x: minX,
                            y: minY,
                            width: maxX - minX + 1,
                            height: maxY - minY + 1
                        )
                    )
                )
            }
        }

        let sorted = components.sorted { $0.area > $1.area }
        diagnostics.connectedComponentCount = connectedCount
        diagnostics.filteredByAreaCount = filteredByArea
        diagnostics.filteredByMappedSizeCount = filteredByMappedSize
        diagnostics.qualifiedBeforeTop12 = sorted.count
        let top12 = Array(sorted.prefix(12))
        let sizedTop12 = top12.filter { $0.rect.width >= 20 && $0.rect.height >= 20 }
        let finalComponents = Array(sizedTop12.prefix(8))
        let finalRects = finalComponents.map(\.rect)
        let cues = top12.map {
            AutoRegionVisualCue(rect: $0.rect, weight: 0.12, kind: .background)
        }
        diagnostics.filteredByMappedSizeCount += top12.count - sizedTop12.count
        diagnostics.top12 = top12.enumerated().map { index, component in
            AutoRegionBackgroundComponentDiag(
                componentID: String(format: "B%03d", index + 1),
                pixelCount: component.area,
                sampleBounds: AutoRegionDiagRect(component.sampleBounds, space: .imagePhysicalTopLeft),
                mappedRect: AutoRegionDiagRect(component.rect, space: .analysisLocalLogicalBottomLeft),
                seedRGB: [component.seed.red, component.seed.green, component.seed.blue],
                usedInTop8: finalRects.contains(component.rect)
            )
        }
        diagnostics.finalCueCount = finalComponents.count
        diagnostics.durationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
        return AutoRegionBackgroundSegmentResult(cues: cues, diagnostics: diagnostics)
    }

    /// 等比限制采样图最长边，避免 flood fill 的像素数随原始 Retina 分辨率增长。
    private func sampleSize(for image: CGImage) -> (width: Int, height: Int) {
        let scale = CGFloat(maxDimension) / CGFloat(max(image.width, image.height))
        guard scale < 1 else { return (image.width, image.height) }
        return (
            max(1, Int(CGFloat(image.width) * scale)),
            max(1, Int(CGFloat(image.height) * scale))
        )
    }

    /// 通过 8-bit RGBA 位图上下文得到稳定的 RGB 样本，屏蔽源图片像素布局差异。
    private func samples(from image: CGImage, width: Int, height: Int) -> [Sample]? {
        var bytes = Array(repeating: UInt8(0), count: width * height * 4)
        let didDraw = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }

            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard didDraw else { return nil }

        return stride(from: 0, to: bytes.count, by: 4).map {
            Sample(red: Int(bytes[$0]), green: Int(bytes[$0 + 1]), blue: Int(bytes[$0 + 2]))
        }
    }

    /// 返回不越界的四邻域索引，确保对角接触的颜色块不会被错误合并。
    private func neighbors(x: Int, y: Int, width: Int, height: Int) -> [Int] {
        var result: [Int] = []
        if x > 0 { result.append(y * width + x - 1) }
        if x + 1 < width { result.append(y * width + x + 1) }
        if y > 0 { result.append((y - 1) * width + x) }
        if y + 1 < height { result.append((y + 1) * width + x) }
        return result
    }

    /// 使用 RGB 欧氏距离平方比较颜色，避免 flood fill 内层循环反复开方。
    private func colorDistanceSquared(_ lhs: Sample, _ rhs: Sample) -> Int {
        let dr = lhs.red - rhs.red
        let dg = lhs.green - rhs.green
        let db = lhs.blue - rhs.blue
        return dr * dr + dg * dg + db * db
    }
}
