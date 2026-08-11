import AppKit
import Vision

/// 长截屏拼接引擎：运行时用多级像素搜索和 Vision 交叉确认帧间位移，物理滚动量只缩小搜索范围。
/// 证据不足时拒绝该帧；最终输出按采集阶段已记录的位移在全分辨率图片上重新合成。
public class ImageStitcher {
    typealias PreviewComposer = (NSImage, NSImage, Int) -> NSImage?

    public static let shared = ImageStitcher()

    private enum StitchTuning {
        static let minimumUsableOffsetPixels: Double = 8
        static let maximumOffsetRatio: Double = 1.0
        static let fallbackToleranceFloor: Double = 48
        static let fallbackToleranceRatio: Double = 0.2
        static let localSearchWindowRatio: Double = 0.14
        static let localSearchMinWindowPixels: Double = 48
        static let localSearchMaxWindowPixels: Double = 160
        static let localSearchMaxScore: Double = 20
        static let localSearchMinScoreGap: Double = 0.9
        static let suddenDropRatio: Double = 0.72
        static let stabilizedOffsetRatio: Double = 0.82
        static let strongVisualScore: Double = 6.0
        static let registrationBandInsetRatio: Double = 0.08
        static let overlapSearchImageWidth = 96
        static let overlapSearchImageHeight = 160
        static let overlapSearchHorizontalInsetRatio: Double = 0.08
        static let overlapSearchMinOverlapRatio: Double = 0.18
        static let templateSearchBandRatio: Double = 0.24
        static let overlapSearchRowStep = 2
        static let overlapSearchColumnStep = 2
        static let overlapSearchMaxScore: Double = 18
        static let overlapSearchMinScoreGap: Double = 1.2
        static let rowEnergyThresholdFloor: Double = 6
        static let rowEnergyThresholdCeiling: Double = 28
        static let rowEnergyMeanMultiplier: Double = 1.6
        static let rowEnergyPeakRatio: Double = 0.18
        static let minimumActiveRows: Int = 5
        static let rowEnergySearchMaxScore: Double = 40
        static let rowEnergySearchMinScoreGap: Double = 0.2
        static let duplicateMaxMeanDifference: Double = 1
        static let duplicateMaxChangedPixelRatio: Double = 0.01
        static let halfStepSubpixelFactor: Double = 0.8
        static let heuristicPhysicalDeviationTolerance: Double = 1
    }

    private enum OffsetSource: String {
        case vision = "Vision"
        case physical = "Physical"
    }

    private struct OffsetDecision {
        let pixels: Double
        let source: OffsetSource
        let logMessage: String
        let score: Double?
        let scoreGap: Double?
    }

    private struct OverlapMatch {
        let offset: Double
        let score: Double
        let scoreGap: Double
    }

    private let previewComposer: PreviewComposer?

    public init() {
        previewComposer = nil
    }

    init(previewComposer: @escaping PreviewComposer) {
        self.previewComposer = previewComposer
    }

    // MARK: - 增量式拼接 API（参照 ScrollSnap）

    private var runningStitchedImage: NSImage?
    private var previousImage: NSImage?
    private var recentResolvedOffsets: [Double] = []
    private var previewMaximumPixelWidth: Int?
    private var previewPixelRatio: Double = 1

    /// 初始化增量式拼接（第一帧）
    @discardableResult
    /// 重置增量状态并以首帧建立预览；预览可缩小，但内部上一帧始终保留原始像素供位移识别。
    public func startStitching(
        with initialImage: NSImage,
        previewMaximumPixelWidth: Int? = nil
    ) -> NSImage {
        self.previewMaximumPixelWidth = previewMaximumPixelWidth
        previousImage = initialImage
        recentResolvedOffsets = []
        runningStitchedImage = scaledPreviewImage(
            from: initialImage,
            maximumPixelWidth: previewMaximumPixelWidth
        ) ?? initialImage
        return runningStitchedImage ?? initialImage
    }

    /// 增量拼接一帧（每帧到达时调用）
    /// - Parameters:
    ///   - image: 新截取的帧
    ///   - physicalOffset: 物理滚动量（仅作搜索先验）
    @discardableResult
    /// 解析当前帧相对上一接受帧的视觉位移；只有可信结果才推进序列状态并追加预览。
    public func addImage(
        _ image: NSImage,
        physicalOffset: Double = 0,
        applySuddenDropProtection: Bool = true
    ) -> IncrementalStitchOutcome {
        guard let baseStitchedImage = runningStitchedImage,
              let prevImage = previousImage else {
            let previewImage = startStitching(
                with: image,
                previewMaximumPixelWidth: previewMaximumPixelWidth
            )
            return .accepted(IncrementalStitchResult(resolvedOffset: 0, previewImage: previewImage))
        }

        guard let currentCG = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let previousCG = prevImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .rejected(.imageConversionFailed)
        }

        guard let decision = resolveOffsetDecision(
            currentImage: currentCG,
            previousImage: previousCG,
            physicalOffset: physicalOffset,
            sequencePrior: recentResolvedOffsets.last,
            useVision: true,
            frameIndex: nil,
            allowPhysicalFallback: false
        ) else {
            return .rejected(.physicalOnlyFallback)
        }

        if decision.source == .physical {
            return .rejected(.physicalOnlyFallback)
        }

        let stabilizedDecision = stabilizeOffsetDecision(
            decision,
            recentOffsets: recentResolvedOffsets,
            frameIndex: nil,
            isEnabled: applySuddenDropProtection
        )

        if stabilizedDecision.pixels != decision.pixels {
            if decision.score == nil || decision.score! > StitchTuning.strongVisualScore {
                return .rejected(.insufficientOverlap)
            }
        }

        let appendPixels = appendedContentHeight(
            currentHeight: Double(currentCG.height),
            previousHeight: Double(previousCG.height),
            offset: stabilizedDecision.pixels
        )

        if appendPixels > 0 {
            recentResolvedOffsets.append(stabilizedDecision.pixels)
            if recentResolvedOffsets.count > 4 {
                recentResolvedOffsets.removeFirst(recentResolvedOffsets.count - 4)
            }
            previousImage = image
        }

        guard appendPixels > 0 else {
            return .accepted(
                IncrementalStitchResult(
                    resolvedOffset: stabilizedDecision.pixels,
                    previewImage: baseStitchedImage
                )
            )
        }

        let stitched: NSImage?
        if previewMaximumPixelWidth != nil {
            let scaledFrame = scaledImage(from: currentCG, ratio: previewPixelRatio)
            stitched = scaledFrame.flatMap {
                let appendPreviewPixels = Int(round(appendPixels * previewPixelRatio))
                if let previewComposer {
                    return previewComposer(baseStitchedImage, $0, appendPreviewPixels)
                }
                return compositePreview(
                    baseImage: baseStitchedImage,
                    newImage: $0,
                    appendPixels: appendPreviewPixels
                )
            }
        } else {
            let scale: CGFloat = image.size.height > 0 ? CGFloat(currentCG.height) / image.size.height : 2.0
            stitched = composite(
                baseImage: baseStitchedImage,
                newImage: image,
                offset: CGFloat(appendPixels) / scale
            )
        }

        guard let stitched else {
            return .accepted(
                IncrementalStitchResult(
                    resolvedOffset: stabilizedDecision.pixels,
                    previewImage: baseStitchedImage
                )
            )
        }
        runningStitchedImage = stitched
        return .accepted(
            IncrementalStitchResult(
                resolvedOffset: stabilizedDecision.pixels,
                previewImage: stitched
            )
        )
    }

    /// 估算当前帧相对于上一帧的可信位移，供采集阶段修正导出 offset。
    public func estimateRelativeOffset(
        currentImage: NSImage,
        previousImage: NSImage,
        physicalOffset: Double = 0,
        sequencePrior: Double? = nil,
        useVision: Bool = true,
        applySuddenDropProtection: Bool = true
    ) -> Double? {
        guard let currentCG = currentImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let previousCG = previousImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let decision = resolveOffsetDecision(
                currentImage: currentCG,
                previousImage: previousCG,
                physicalOffset: physicalOffset,
                sequencePrior: sequencePrior,
                useVision: useVision,
                frameIndex: nil,
                allowPhysicalFallback: !useVision
              ) else {
            return nil
        }
        return stabilizeOffsetDecision(
            decision,
            recentOffsets: recentResolvedOffsets,
            frameIndex: nil,
            isEnabled: applySuddenDropProtection
        ).pixels
    }

    /// 完成拼接，返回最终图像并清理状态
    public func finishStitching() -> NSImage? {
        let result = runningStitchedImage
        runningStitchedImage = nil
        previousImage = nil
        recentResolvedOffsets = []
        previewMaximumPixelWidth = nil
        previewPixelRatio = 1
        return result
    }

    // MARK: - 批量拼接 API（用于离线测试回放）

    /// 批量拼接（从导出的帧中回放）
    /// - Parameters:
    ///   - frames: 帧序列
    ///   - scale: Retina 倍率
    ///   - useVision: 是否使用 Vision（设 false 用于纯物理测试）
    public func fastStitch(frames: [CapturedFrame], scale: CGFloat = 2.0, useVision: Bool = true) -> NSImage {
        stitch(frames: frames, scale: scale, useVision: useVision) ?? {
            guard let first = frames.first else { return NSImage() }
            return first.image
        }()
    }

    /// 使用采集阶段已经确认的物理像素位移合成结果，不再重复执行视觉识别或位移稳定。
    public func fastStitchResolved(frames: [CapturedFrame], scale: CGFloat = 2.0) -> NSImage {
        stitchResolved(frames: frames, scale: scale) ?? frames.first?.image ?? NSImage()
    }

    /// 使用 `CapturedFrame.offset` 直接合成结果。
    public func stitchResolved(frames: [CapturedFrame], scale: CGFloat = 2.0) -> NSImage? {
        guard !frames.isEmpty else { return nil }
        if frames.count == 1 { return frames[0].image }

        let cgImages = frames.compactMap { $0.image.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        guard cgImages.count == frames.count else { return nil }

        var appendedHeights: [Double] = [0]
        for index in 1..<frames.count {
            appendedHeights.append(
                appendedContentHeight(
                    currentHeight: Double(cgImages[index].height),
                    previousHeight: Double(cgImages[index - 1].height),
                    offset: max(0, frames[index].offset)
                )
            )
        }

        return render(cgImages: cgImages, appendedHeights: appendedHeights, scale: scale)
    }

    /// 离线批量拼接帧；启用 Vision 时重新估计位移，关闭时按记录的物理几何直接合成。
    public func stitch(frames: [CapturedFrame], scale: CGFloat = 2.0, useVision: Bool = true) -> NSImage? {
        guard !frames.isEmpty else { return nil }
        if frames.count == 1 { return frames[0].image }

        let cgImages = frames.compactMap { $0.image.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        guard cgImages.count == frames.count else { return nil }

        var appendedHeights: [Double] = [0.0]
        var recentOffsets: [Double] = []

        for i in 1..<frames.count {
            let prevCG = cgImages[i - 1]
            let currCG = cgImages[i]
            let geoDelta = frames[i].offset

            if let decision = resolveOffsetDecision(
                currentImage: currCG,
                previousImage: prevCG,
                physicalOffset: geoDelta,
                sequencePrior: recentOffsets.last,
                useVision: useVision,
                frameIndex: i,
                allowPhysicalFallback: !useVision
            ) {
                let stabilizedDecision = stabilizeOffsetDecision(
                    decision,
                    recentOffsets: recentOffsets,
                    frameIndex: i,
                    isEnabled: frames[i].allowsOffsetStabilization
                )
                appendedHeights.append(
                    appendedContentHeight(
                        currentHeight: Double(currCG.height),
                        previousHeight: Double(prevCG.height),
                        offset: stabilizedDecision.pixels
                    )
                )
                recentOffsets.append(stabilizedDecision.pixels)
                if recentOffsets.count > 4 {
                    recentOffsets.removeFirst(recentOffsets.count - 4)
                }
            } else {
                appendedHeights.append(0.0)
            }
        }

        return render(cgImages: cgImages, appendedHeights: appendedHeights, scale: scale)
    }

    /// 按每帧实际新增高度自上而下绘制全分辨率位图，零新增帧不会重复内容。
    private func render(cgImages: [CGImage], appendedHeights: [Double], scale: CGFloat) -> NSImage? {
        guard let firstImage = cgImages.first,
              cgImages.count == appendedHeights.count else {
            return nil
        }

        let pixelWidth = firstImage.width
        let totalHeight = Double(firstImage.height) + appendedHeights.dropFirst().reduce(0.0, +)
        let contextHeight = Int(ceil(totalHeight))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: pixelWidth,
                height: contextHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
              ) else {
            return nil
        }

        var currentY = Double(contextHeight) - Double(firstImage.height)
        ctx.draw(firstImage, in: CGRect(x: 0, y: currentY, width: Double(pixelWidth), height: Double(firstImage.height)))

        for i in 1..<cgImages.count {
            let img = cgImages[i]
            let appendPixels = Int(round(appendedHeights[i]))
            guard appendPixels > 0 else { continue }

            let clampedAppendPixels = min(appendPixels, img.height)
            currentY -= Double(clampedAppendPixels)

            let sourceRect = CGRect(
                x: 0,
                y: img.height - clampedAppendPixels,
                width: img.width,
                height: clampedAppendPixels
            )
            guard let appendedRegion = img.cropping(to: sourceRect) else { continue }

            ctx.draw(
                appendedRegion,
                in: CGRect(x: 0, y: currentY, width: Double(pixelWidth), height: Double(clampedAppendPixels))
            )
        }

        guard let outputCG = ctx.makeImage() else { return nil }
        let logicalSize = NSSize(
            width: CGFloat(pixelWidth) / scale,
            height: CGFloat(totalHeight) / scale
        )
        return NSImage(cgImage: outputCG, size: logicalSize)
    }

    // MARK: - 增量 Composite（参照 ScrollSnap）

    /// 在不放大源图的前提下生成预览宽度副本，未设置上限时保留原尺寸。
    private func scaledPreviewImage(from image: NSImage, maximumPixelWidth: Int?) -> NSImage? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        guard let maximumPixelWidth, maximumPixelWidth > 0 else {
            previewPixelRatio = 1
            return image
        }

        previewPixelRatio = min(1, Double(maximumPixelWidth) / Double(cgImage.width))
        return scaledImage(from: cgImage, ratio: previewPixelRatio)
    }

    /// 使用给定比例缩放 CGImage 并返回像素尺寸一致的 NSImage。
    private func scaledImage(from image: CGImage, ratio: Double) -> NSImage? {
        let width = max(1, Int(round(Double(image.width) * ratio)))
        let height = max(1, Int(round(Double(image.height) * ratio)))
        guard let context = makeBitmapContext(width: width, height: height) else {
            return nil
        }

        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaledImage = context.makeImage() else { return nil }
        return NSImage(cgImage: scaledImage, size: NSSize(width: width, height: height))
    }

    /// 只把新帧底部 `appendPixels` 行接到现有预览，保持预览与已接受 offsets 同步。
    private func compositePreview(baseImage: NSImage, newImage: NSImage, appendPixels: Int) -> NSImage? {
        guard appendPixels > 0,
              let baseCG = baseImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let newCG = newImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return appendPixels > 0 ? nil : baseImage
        }

        let clampedAppendPixels = min(appendPixels, newCG.height)
        let outputHeight = baseCG.height + clampedAppendPixels
        guard let context = makeBitmapContext(width: baseCG.width, height: outputHeight) else {
            return nil
        }

        context.draw(
            baseCG,
            in: CGRect(
                x: 0,
                y: clampedAppendPixels,
                width: baseCG.width,
                height: baseCG.height
            )
        )
        let sourceRect = CGRect(
            x: 0,
            y: newCG.height - clampedAppendPixels,
            width: newCG.width,
            height: clampedAppendPixels
        )
        guard let appendedRegion = newCG.cropping(to: sourceRect) else { return nil }
        context.draw(
            appendedRegion,
            in: CGRect(x: 0, y: 0, width: baseCG.width, height: clampedAppendPixels)
        )

        guard let output = context.makeImage() else { return nil }
        return NSImage(
            cgImage: output,
            size: NSSize(width: baseCG.width, height: outputHeight)
        )
    }

    /// 创建统一 sRGB、8-bit premultiplied RGBA 位图上下文供缩放与合成使用。
    private func makeBitmapContext(width: Int, height: Int) -> CGContext? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        )
    }

    /// 将新帧按已确认物理像素位移追加到底部，主要用于批量几何拼接路径。
    private func composite(baseImage: NSImage, newImage: NSImage, offset: CGFloat) -> NSImage? {
        let baseSize = baseImage.size
        let newSize = newImage.size
        let appendHeight = min(max(offset, 0), newSize.height)
        guard appendHeight > 0 else { return baseImage }

        // 总高度 = 底图高度 + 新内容（滚动量）
        let totalHeight = baseSize.height + appendHeight
        let outputSize = NSSize(width: baseSize.width, height: totalHeight)

        let outputImage = NSImage(size: outputSize)
        outputImage.lockFocus()

        // AppKit 坐标系：原点在左下角
        // 1. 底图画在顶部
        let baseRect = CGRect(x: 0, y: totalHeight - baseSize.height, width: baseSize.width, height: baseSize.height)
        baseImage.draw(in: baseRect)

        // 2. 只把新帧中新增的底部内容画到底部，避免重复覆盖重叠区域
        let newRect = CGRect(x: 0, y: 0, width: newSize.width, height: appendHeight)
        let sourceRect = CGRect(x: 0, y: newSize.height - appendHeight, width: newSize.width, height: appendHeight)
        newImage.draw(in: newRect, from: sourceRect, operation: .copy, fraction: 1.0)

        outputImage.unlockFocus()
        return outputImage
    }

    // MARK: - Vision 偏移计算

    /// 统一位移决策入口：无 Vision 时可接受物理量，运行时 Vision 路径则要求像素证据。
    private func resolveOffsetDecision(
        currentImage: CGImage,
        previousImage: CGImage,
        physicalOffset: Double,
        sequencePrior: Double? = nil,
        useVision: Bool,
        frameIndex: Int?,
        allowPhysicalFallback: Bool
    ) -> OffsetDecision? {
        guard let decision = resolveVisualOffsetDecision(
            currentImage: currentImage,
            previousImage: previousImage,
            physicalOffset: physicalOffset,
            sequencePrior: sequencePrior,
            useVision: useVision,
            frameIndex: frameIndex,
            allowPhysicalFallback: allowPhysicalFallback
        ) else {
            return nil
        }

        guard allowPhysicalFallback else {
            return decision
        }

        let physicalCandidate = clampOffset(
            physicalOffset,
            maxOffset: maxUsableOffset(for: currentImage)
        )
        guard decision.pixels >= StitchTuning.minimumUsableOffsetPixels,
              physicalCandidate >= StitchTuning.minimumUsableOffsetPixels else {
            return decision
        }
        let deviation = abs(decision.pixels - physicalCandidate)
        let tolerance = max(
            StitchTuning.fallbackToleranceFloor,
            physicalCandidate * StitchTuning.fallbackToleranceRatio
        )
        let followsStaleSequence = sequencePrior.map {
            $0 >= StitchTuning.minimumUsableOffsetPixels
                && abs(decision.pixels - $0) <= StitchTuning.heuristicPhysicalDeviationTolerance
                && abs(physicalCandidate - $0) > StitchTuning.heuristicPhysicalDeviationTolerance
        } ?? false
        guard deviation <= StitchTuning.heuristicPhysicalDeviationTolerance
                || deviation > tolerance
                || followsStaleSequence else {
            return decision
        }
        return OffsetDecision(
            pixels: physicalCandidate,
            source: .physical,
            logMessage: "\(decision.logMessage)；吸附到物理值 \(String(format: "%.1f", physicalCandidate))px",
            score: decision.score,
            scoreGap: decision.scoreGap
        )
    }

    /// 按重复帧、局部精确、全局精确、模板、重叠、行能量和 Vision 的顺序寻找可信位移。
    private func resolveVisualOffsetDecision(
        currentImage: CGImage,
        previousImage: CGImage,
        physicalOffset: Double,
        sequencePrior: Double? = nil,
        useVision: Bool,
        frameIndex: Int?,
        allowPhysicalFallback: Bool
    ) -> OffsetDecision? {
        let prefix = frameIndex.map { "[Stitcher V9] 帧 \($0)" } ?? "[Stitcher V9]"
        let maxReasonableOffset = maxUsableOffset(for: currentImage)
        let physicalCandidate = clampOffset(physicalOffset, maxOffset: maxReasonableOffset)
        if useVision, isVisuallyDuplicate(currentImage, previousImage) {
            return OffsetDecision(
                pixels: 0,
                source: .vision,
                logMessage: "\(prefix) 重复帧跳过: 0.0px (物理: \(Int(physicalOffset)))",
                score: 0,
                scoreGap: nil
            )
        }

        let searchPrior = physicalCandidate >= StitchTuning.minimumUsableOffsetPixels
            ? physicalCandidate
            : (sequencePrior ?? 0)
        if useVision,
           searchPrior >= StitchTuning.minimumUsableOffsetPixels,
           let preciseMatch = findPreciseOffset(
                around: searchPrior,
                searchRadius: max(8, searchPrior * 0.03),
                from: currentImage,
                to: previousImage
           ),
           preciseMatch.score <= StitchTuning.localSearchMaxScore,
           preciseMatch.scoreGap >= StitchTuning.localSearchMinScoreGap {
            let resolvedMatch: OverlapMatch
            if sequencePrior != nil,
               let unfilteredMatch = findUnfilteredPreciseOffset(
                    around: preciseMatch.offset,
                    searchRadius: 4,
                    from: currentImage,
                    to: previousImage
               ),
               unfilteredMatch.scoreGap >= StitchTuning.rowEnergySearchMinScoreGap {
                resolvedMatch = unfilteredMatch
            } else {
                resolvedMatch = preciseMatch
            }
            return OffsetDecision(
                pixels: resolvedMatch.offset,
                source: .vision,
                logMessage: "\(prefix) Precise local 采用: \(String(format: "%.1f", resolvedMatch.offset))px (score: \(String(format: "%.2f", resolvedMatch.score)), 先验: \(String(format: "%.1f", searchPrior)))",
                score: resolvedMatch.score,
                scoreGap: resolvedMatch.scoreGap
            )
        }

        if useVision,
           let broadMatch = findBroadPreciseOffset(from: currentImage, to: previousImage),
           let validatedOffset = validateSequenceOffset(
               broadMatch.offset,
               against: sequencePrior,
               score: broadMatch.score
           ) {
            return OffsetDecision(
                pixels: clampOffset(validatedOffset, maxOffset: maxReasonableOffset),
                source: .vision,
                logMessage: "\(prefix) Broad precise 采用: \(String(format: "%.1f", validatedOffset))px (score: \(String(format: "%.2f", broadMatch.score)))",
                score: broadMatch.score,
                scoreGap: broadMatch.scoreGap
            )
        }

        if useVision,
           let templateMatch = findTemplateOffset(
                from: currentImage,
                to: previousImage
           ) {
            if templateMatch.score <= StitchTuning.overlapSearchMaxScore,
               templateMatch.scoreGap >= StitchTuning.overlapSearchMinScoreGap {
                let resolvedMatch = refineCoarseVisualMatch(
                    templateMatch,
                    from: currentImage,
                    to: previousImage
                )
                if
               let physicalValidatedOffset = validateVisionOffset(
                    clampOffset(resolvedMatch.offset, maxOffset: maxReasonableOffset),
                    againstPhysicalOffset: physicalCandidate
               ),
               let validatedOffset = validateSequenceOffset(
                    physicalValidatedOffset,
                    against: sequencePrior,
                    score: resolvedMatch.score
               ) {
                    return OffsetDecision(
                        pixels: validatedOffset,
                        source: .vision,
                        logMessage: "\(prefix) Template 采用: \(String(format: "%.1f", validatedOffset))px (score: \(String(format: "%.2f", resolvedMatch.score)), 物理: \(Int(physicalOffset)))",
                        score: resolvedMatch.score,
                        scoreGap: resolvedMatch.scoreGap
                    )
                }
            }
        }

        if useVision,
           let overlapMatch = findOverlapOffset(
                from: currentImage,
                to: previousImage
           ) {
            if overlapMatch.score <= StitchTuning.overlapSearchMaxScore,
               overlapMatch.scoreGap >= StitchTuning.overlapSearchMinScoreGap {
                let resolvedMatch = refineCoarseVisualMatch(
                    overlapMatch,
                    from: currentImage,
                    to: previousImage
                )
                if
               let physicalValidatedOffset = validateVisionOffset(
                    clampOffset(resolvedMatch.offset, maxOffset: maxReasonableOffset),
                    againstPhysicalOffset: physicalCandidate
               ),
               let validatedOffset = validateSequenceOffset(
                    physicalValidatedOffset,
                    against: sequencePrior,
                    score: resolvedMatch.score
               ) {
                    return OffsetDecision(
                        pixels: validatedOffset,
                        source: .vision,
                        logMessage: "\(prefix) Overlap 采用: \(String(format: "%.1f", validatedOffset))px (score: \(String(format: "%.2f", resolvedMatch.score)), 物理: \(Int(physicalOffset)))",
                        score: resolvedMatch.score,
                        scoreGap: resolvedMatch.scoreGap
                    )
                }
            }
        }

        if useVision,
           let rowEnergyMatch = findRowEnergyOffset(
                around: physicalCandidate,
                from: currentImage,
                to: previousImage
           ),
           rowEnergyMatch.score <= StitchTuning.rowEnergySearchMaxScore,
           rowEnergyMatch.scoreGap >= StitchTuning.rowEnergySearchMinScoreGap,
           let validatedOffset = validateSequenceOffset(
                rowEnergyMatch.offset,
                against: sequencePrior,
                score: rowEnergyMatch.score
           ) {
            return OffsetDecision(
                pixels: clampOffset(validatedOffset, maxOffset: maxReasonableOffset),
                source: .vision,
                logMessage: "\(prefix) RowEnergy 采用: \(String(format: "%.1f", validatedOffset))px (score: \(String(format: "%.2f", rowEnergyMatch.score)), 物理: \(Int(physicalOffset)))",
                score: rowEnergyMatch.score,
                scoreGap: rowEnergyMatch.scoreGap
            )
        }

        if useVision,
           physicalCandidate >= StitchTuning.minimumUsableOffsetPixels,
           let localMatch = findLocalOffset(
                around: physicalCandidate,
                from: currentImage,
                to: previousImage
           ),
           localMatch.score <= StitchTuning.localSearchMaxScore,
           localMatch.scoreGap >= StitchTuning.localSearchMinScoreGap,
           let validatedOffset = validateSequenceOffset(
                localMatch.offset,
                against: sequencePrior,
                score: localMatch.score
           ) {
            return OffsetDecision(
                pixels: clampOffset(validatedOffset, maxOffset: maxReasonableOffset),
                source: .vision,
                logMessage: "\(prefix) Local refine 采用: \(String(format: "%.1f", localMatch.offset))px (score: \(String(format: "%.2f", localMatch.score)), 物理: \(Int(physicalOffset)))",
                score: localMatch.score,
                scoreGap: localMatch.scoreGap
            )
        }

        if useVision,
           let visionOffset = findVisualOffset(from: currentImage, to: previousImage) {
            let clampedVisionOffset = clampOffset(visionOffset, maxOffset: maxReasonableOffset)
            if clampedVisionOffset >= StitchTuning.minimumUsableOffsetPixels {
                if let validated = validateVisionOffset(
                    clampedVisionOffset,
                    againstPhysicalOffset: physicalCandidate
                ).flatMap({
                    validateSequenceOffset($0, against: sequencePrior, score: nil)
                }) {
                    return OffsetDecision(
                        pixels: validated,
                        source: .vision,
                        logMessage: "\(prefix) Vision 采用: \(String(format: "%.1f", validated))px (物理: \(Int(physicalOffset)))",
                        score: nil,
                        scoreGap: nil
                    )
                }
            }
        }

        if let sequencePrior,
           sequencePrior >= StitchTuning.minimumUsableOffsetPixels {
            let shortMatch = findUnfilteredOffset(
                before: sequencePrior * StitchTuning.suddenDropRatio,
                from: currentImage,
                to: previousImage
            )
            if let shortMatch,
            shortMatch.score <= StitchTuning.overlapSearchMaxScore,
            shortMatch.scoreGap >= StitchTuning.overlapSearchMinScoreGap {
                let resolvedMatch = refineCoarseVisualMatch(
                    shortMatch,
                    from: currentImage,
                    to: previousImage
                )
                return OffsetDecision(
                    pixels: resolvedMatch.offset,
                    source: .vision,
                    logMessage: "\(prefix) 序列回退前采用短位移: \(String(format: "%.1f", resolvedMatch.offset))px (score: \(String(format: "%.2f", resolvedMatch.score)), 先验: \(String(format: "%.1f", sequencePrior)))",
                    score: resolvedMatch.score,
                    scoreGap: resolvedMatch.scoreGap
                )
            }
            if allowPhysicalFallback {
                return OffsetDecision(
                    pixels: clampOffset(sequencePrior, maxOffset: maxReasonableOffset),
                    source: .physical,
                    logMessage: "\(prefix) 视觉匹配不稳定，回退序列先验: \(String(format: "%.1f", sequencePrior))px",
                    score: nil,
                    scoreGap: nil
                )
            }
        }

        if allowPhysicalFallback,
           physicalCandidate >= StitchTuning.minimumUsableOffsetPixels {
            let reason = useVision ? "视觉匹配不稳定，回退物理值" : "纯物理模式"
            return OffsetDecision(
                pixels: physicalCandidate,
                source: .physical,
                logMessage: "\(prefix) \(reason): \(String(format: "%.1f", physicalCandidate))px",
                score: nil,
                scoreGap: nil
            )
        }

        return nil
    }

    /// 在较宽位移范围做精确像素搜索，作为局部先验搜索失败后的高成本兜底。
    private func findBroadPreciseOffset(from currentImage: CGImage, to previousImage: CGImage) -> OverlapMatch? {
        guard let coarse = findUnfilteredOffset(
            before: Double(currentImage.height) * 0.82,
            from: currentImage,
            to: previousImage
        ),
        coarse.score <= StitchTuning.overlapSearchMaxScore * 1.7 else {
            return nil
        }

        if let refined = findUnfilteredPreciseOffset(
                around: coarse.offset,
                searchRadius: 4,
                from: currentImage,
                to: previousImage
        ),
        refined.score <= StitchTuning.strongVisualScore,
        refined.scoreGap >= StitchTuning.rowEnergySearchMinScoreGap * 0.25 {
            return refined
        }

        guard let broad = findPreciseOffset(
            around: coarse.offset,
            searchRadius: max(80, Double(currentImage.height) * 0.1),
            from: currentImage,
            to: previousImage
        ),
        broad.score <= StitchTuning.rowEnergySearchMaxScore,
        let refined = findUnfilteredPreciseOffset(
            around: broad.offset,
            searchRadius: 4,
            from: currentImage,
            to: previousImage
        ),
        refined.score <= StitchTuning.localSearchMaxScore,
        refined.scoreGap >= StitchTuning.rowEnergySearchMinScoreGap * 0.25 else {
            return nil
        }
        return refined
    }


    /// 对突然显著低于近期中位数的常规位移做保护；尾帧可显式关闭以保留真实短移动。
    private func stabilizeOffsetDecision(
        _ decision: OffsetDecision,
        recentOffsets: [Double],
        frameIndex: Int?,
        isEnabled: Bool
    ) -> OffsetDecision {
        guard isEnabled else { return decision }
        guard recentOffsets.count >= 2 else { return decision }
        let medianOffset = rollingMedian(recentOffsets)
        guard medianOffset > 0,
              decision.pixels < medianOffset * StitchTuning.suddenDropRatio else {
            return decision
        }

        // 如果视觉匹配分数非常好，则保留小位移；否则把它抬回到近期常见区间，优先避免丢内容。
        if let score = decision.score, score <= StitchTuning.strongVisualScore {
            return decision
        }

        let adjustedOffset = max(decision.pixels, medianOffset * StitchTuning.stabilizedOffsetRatio)
        let prefix = frameIndex.map { "[Stitcher V9] 帧 \($0)" } ?? "[Stitcher V9]"
        return OffsetDecision(
            pixels: adjustedOffset,
            source: decision.source,
            logMessage: "\(prefix) 位移突降保护: \(String(format: "%.1f", decision.pixels))px -> \(String(format: "%.1f", adjustedOffset))px",
            score: decision.score,
            scoreGap: decision.scoreGap
        )
    }

    /// 返回近期已接受位移的中位数，避免单个异常帧改变突降基线。
    private func rollingMedian(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }

    /// 验证视觉位移与本次物理滚动先验是否在自适应容差内，过大分歧直接拒绝。
    private func validateVisionOffset(_ visionOffset: Double, againstPhysicalOffset physicalOffset: Double) -> Double? {
        guard physicalOffset >= StitchTuning.minimumUsableOffsetPixels else {
            return visionOffset
        }

        let tolerance = max(
            StitchTuning.fallbackToleranceFloor,
            physicalOffset * StitchTuning.fallbackToleranceRatio
        )
        return abs(visionOffset - physicalOffset) <= tolerance ? visionOffset : nil
    }

    /// 将候选与上一已接受视觉位移比较，同时允许有强像素证据的短尾突破旧序列先验。
    private func validateSequenceOffset(
        _ visionOffset: Double,
        against sequencePrior: Double?,
        score: Double?
    ) -> Double? {
        guard let sequencePrior,
              sequencePrior >= StitchTuning.minimumUsableOffsetPixels else {
            return visionOffset
        }
        if let score, score <= StitchTuning.strongVisualScore {
            return visionOffset
        }
        if score == nil, visionOffset < sequencePrior * StitchTuning.suddenDropRatio {
            return visionOffset
        }
        let tolerance = max(
            StitchTuning.minimumUsableOffsetPixels,
            sequencePrior * 0.05
        )
        return abs(visionOffset - sequencePrior) <= tolerance ? visionOffset : nil
    }

    /// 单帧最多只能新增自身高度，返回该物理像素上界。
    private func maxUsableOffset(for image: CGImage) -> Double {
        Double(image.height) * StitchTuning.maximumOffsetRatio
    }

    /// 把有限位移夹到零和单帧可用高度之间。
    private func clampOffset(_ offset: Double, maxOffset: Double) -> Double {
        max(0, min(offset, maxOffset))
    }

    /// 通过边缘平均差和变化像素比例识别未滚动帧，并容忍瞬时鼠标指针等小区域变化。
    private func isVisuallyDuplicate(_ currentImage: CGImage, _ previousImage: CGImage) -> Bool {
        guard currentImage.width == previousImage.width,
              currentImage.height == previousImage.height,
              let currentSample = makeOverlapSearchImage(from: currentImage),
              let previousSample = makeOverlapSearchImage(from: previousImage),
              currentSample.width == previousSample.width,
              currentSample.height == previousSample.height,
              currentSample.pixels.count == previousSample.pixels.count,
              !currentSample.pixels.isEmpty else {
            return false
        }

        var totalDifference = 0
        var changedPixels = 0
        for index in currentSample.pixels.indices {
            let difference = abs(Int(currentSample.pixels[index]) - Int(previousSample.pixels[index]))
            totalDifference += difference
            if difference > 2 {
                changedPixels += 1
            }
        }

        let meanDifference = Double(totalDifference) / Double(currentSample.pixels.count)
        let changedRatio = Double(changedPixels) / Double(currentSample.pixels.count)
        return meanDifference <= StitchTuning.duplicateMaxMeanDifference
            && changedRatio <= StitchTuning.duplicateMaxChangedPixelRatio
    }

    /// 将位移换算为当前帧实际新增高度，同时处理前后帧高度不一致。
    private func appendedContentHeight(currentHeight: Double, previousHeight: Double, offset: Double) -> Double {
        let overlap = max(0, previousHeight - offset)
        let appended = currentHeight - overlap
        return max(0, min(currentHeight, appended))
    }

    /// 在边缘图上搜索上一帧底部与当前帧顶部的重叠，并返回最佳及次佳分差。
    private func findOverlapOffset(from currentImage: CGImage, to previousImage: CGImage) -> OverlapMatch? {
        guard let currentSample = makeOverlapSearchImage(from: currentImage),
              let previousSample = makeOverlapSearchImage(from: previousImage),
              currentSample.width == previousSample.width,
              currentSample.height == previousSample.height,
              currentSample.width > 0,
              currentSample.height > 0 else {
            return nil
        }

        let height = currentSample.height
        let minOverlapRows = max(12, Int(Double(height) * StitchTuning.overlapSearchMinOverlapRatio))
        let minOffset = max(1, height - (height - minOverlapRows))
        let maxOffset = max(minOffset, height - minOverlapRows)
        guard minOffset <= maxOffset else { return nil }

        guard let best = findBestOverlapMatch(
            currentSample: currentSample,
            previousSample: previousSample,
            offsetRange: minOffset...maxOffset,
            minOverlapRows: minOverlapRows
        ) else { return nil }
        let scale = Double(currentImage.height) / Double(currentSample.height)
        return OverlapMatch(
            offset: Double(best.offset) * scale,
            score: best.score,
            scoreGap: best.scoreGap
        )
    }

    /// 在注册图上执行无物理先验的粗搜索，用于序列信息不可用时的兜底。
    private func findUnfilteredOffset(
        before maximumOffset: Double,
        from currentImage: CGImage,
        to previousImage: CGImage
    ) -> OverlapMatch? {
        guard let currentSample = makeOverlapSearchImage(from: currentImage),
              let previousSample = makeOverlapSearchImage(from: previousImage),
              currentSample.width == previousSample.width,
              currentSample.height == previousSample.height else {
            return nil
        }

        let scale = Double(currentImage.height) / Double(currentSample.height)
        let minimumOverlap = max(12, Int(Double(currentSample.height) * StitchTuning.overlapSearchMinOverlapRatio))
        let maximumSampleOffset = min(
            currentSample.height - minimumOverlap,
            Int(floor(maximumOffset / scale))
        )
        guard maximumSampleOffset >= 1,
              let best = findBestUnfilteredMatch(
                currentSample: currentSample,
                previousSample: previousSample,
                offsetRange: 1...maximumSampleOffset
              ) else {
            return nil
        }

        return OverlapMatch(
            offset: Double(best.offset) * scale,
            score: best.score,
            scoreGap: best.scoreGap
        )
    }

    /// 在原始灰度像素上执行全范围精确搜索，成本更高但可处理稀疏内容。
    private func findUnfilteredPreciseOffset(
        around offset: Double,
        searchRadius: Int,
        from currentImage: CGImage,
        to previousImage: CGImage
    ) -> OverlapMatch? {
        guard let currentSample = makeOverlapSearchImage(from: currentImage, targetHeight: currentImage.height),
              let previousSample = makeOverlapSearchImage(from: previousImage, targetHeight: previousImage.height),
              currentSample.width == previousSample.width,
              currentSample.height == previousSample.height else {
            return nil
        }
        let minimumOverlap = max(12, Int(Double(currentSample.height) * StitchTuning.overlapSearchMinOverlapRatio))
        let maximumOffset = currentSample.height - minimumOverlap
        let center = Int(round(offset))
        let lowerBound = max(1, center - searchRadius)
        let upperBound = min(maximumOffset, center + searchRadius)
        guard lowerBound <= upperBound,
              let best = findBestUnfilteredMatch(
                currentSample: currentSample,
                previousSample: previousSample,
                offsetRange: lowerBound...upperBound
              ) else {
            return nil
        }
        return OverlapMatch(
            offset: best.offset,
            score: best.score,
            scoreGap: best.scoreGap
        )
    }

    /// 遍历候选位移并维护最佳/次佳分数，分差不足时由上层判为多解。
    private func findBestUnfilteredMatch(
        currentSample: OverlapSearchImage,
        previousSample: OverlapSearchImage,
        offsetRange: ClosedRange<Int>
    ) -> (offset: Double, score: Double, scoreGap: Double)? {
        var bestOffset = offsetRange.lowerBound
        var bestScore = Double.greatestFiniteMagnitude
        var secondBestScore = Double.greatestFiniteMagnitude
        var scores: [Int: Double] = [:]
        // ponytail: exhaustive low-resolution scan is fallback-only; narrow the range if capture throughput regresses.
        for offset in offsetRange {
            let overlapRows = currentSample.height - offset
            var difference = 0.0
            var sampleCount = 0
            for row in stride(from: 0, to: overlapRows, by: StitchTuning.overlapSearchRowStep) {
                let currentRow = row * currentSample.width
                let previousRow = (row + offset) * previousSample.width
                for column in stride(from: 0, to: currentSample.width, by: StitchTuning.overlapSearchColumnStep) {
                    difference += abs(
                        Double(currentSample.pixels[currentRow + column])
                            - Double(previousSample.pixels[previousRow + column])
                    )
                    sampleCount += 1
                }
            }
            let score = difference / Double(sampleCount)
            scores[offset] = score
            if score < bestScore {
                secondBestScore = bestScore
                bestScore = score
                bestOffset = offset
            } else if score < secondBestScore {
                secondBestScore = score
            }
        }
        guard bestScore.isFinite else { return nil }
        var resolvedOffset = Double(bestOffset)
        if currentSample.height.isMultiple(of: 2) == false,
           abs(bestOffset * 2 - currentSample.height) <= 2,
           let left = scores[bestOffset - 1],
           let right = scores[bestOffset + 1] {
            let denominator = left - 2 * bestScore + right
            if denominator > 0 {
                let delta = max(-0.5, min(0.5, 0.5 * (left - right) / denominator))
                resolvedOffset += delta * StitchTuning.halfStepSubpixelFactor
            }
        }
        return (
            offset: resolvedOffset,
            score: bestScore,
            scoreGap: secondBestScore - bestScore
        )
    }

    /// 围绕粗匹配位移进行逐像素细化，避免降采样搜索的量化误差。
    private func refineCoarseVisualMatch(
        _ coarseMatch: OverlapMatch,
        from currentImage: CGImage,
        to previousImage: CGImage
    ) -> OverlapMatch {
        let coarseResolution = Double(currentImage.height) / Double(StitchTuning.overlapSearchImageHeight)
        guard let preciseMatch = findPreciseOffset(
            around: coarseMatch.offset,
            searchRadius: ceil(coarseResolution) + 1,
            from: currentImage,
            to: previousImage
        ),
        preciseMatch.score <= StitchTuning.localSearchMaxScore,
        preciseMatch.scoreGap >= StitchTuning.localSearchMinScoreGap else {
            return coarseMatch
        }
        return preciseMatch
    }

    /// 在指定物理像素范围直接比较注册带，返回精确最佳位移及可判别分差。
    private func findPreciseOffset(
        around offset: Double,
        searchRadius: Double,
        from currentImage: CGImage,
        to previousImage: CGImage
    ) -> OverlapMatch? {
        guard currentImage.height == previousImage.height,
              let currentSample = makeOverlapSearchImage(
                from: currentImage,
                targetHeight: currentImage.height
              ),
              let previousSample = makeOverlapSearchImage(
                from: previousImage,
                targetHeight: previousImage.height
              ),
              currentSample.width == previousSample.width,
              currentSample.height == previousSample.height else {
            return nil
        }

        let minOverlapRows = max(
            12,
            Int(Double(currentSample.height) * StitchTuning.overlapSearchMinOverlapRatio)
        )
        let maxOffset = currentSample.height - minOverlapRows
        let center = Int(round(offset))
        let radius = max(1, Int(ceil(searchRadius)))
        let lowerBound = max(1, center - radius)
        let upperBound = min(maxOffset, center + radius)
        guard lowerBound <= upperBound,
              let best = findBestOverlapMatch(
                currentSample: currentSample,
                previousSample: previousSample,
                offsetRange: lowerBound...upperBound,
                minOverlapRows: minOverlapRows
              ) else {
            return nil
        }

        return OverlapMatch(
            offset: Double(best.offset),
            score: best.score,
            scoreGap: best.scoreGap
        )
    }

    /// 以物理滚动量为中心限制搜索窗口，在正常连续滚动中优先获得低成本精确匹配。
    private func findLocalOffset(around physicalOffset: Double, from currentImage: CGImage, to previousImage: CGImage) -> OverlapMatch? {
        guard let currentSample = makeOverlapSearchImage(from: currentImage),
              let previousSample = makeOverlapSearchImage(from: previousImage),
              currentSample.width == previousSample.width,
              currentSample.height == previousSample.height,
              currentSample.width > 0,
              currentSample.height > 0 else {
            return nil
        }

        let sampleHeight = currentSample.height
        let scale = Double(currentImage.height) / Double(sampleHeight)
        guard scale > 0 else { return nil }

        let minOverlapRows = max(12, Int(Double(sampleHeight) * StitchTuning.overlapSearchMinOverlapRatio))
        let minOffset = max(1, minOverlapRows)
        let maxOffset = max(minOffset, sampleHeight - minOverlapRows)
        guard minOffset <= maxOffset else { return nil }

        let sampleOffset = Int(round(physicalOffset / scale))
        let searchWindowPixels = min(
            StitchTuning.localSearchMaxWindowPixels,
            max(StitchTuning.localSearchMinWindowPixels, physicalOffset * StitchTuning.localSearchWindowRatio)
        )
        let searchWindow = max(4, Int(round(searchWindowPixels / scale)))
        let boundedMin = max(minOffset, sampleOffset - searchWindow)
        let boundedMax = min(maxOffset, sampleOffset + searchWindow)
        guard boundedMin <= boundedMax else { return nil }

        guard let best = findBestOverlapMatch(
            currentSample: currentSample,
            previousSample: previousSample,
            offsetRange: boundedMin...boundedMax,
            minOverlapRows: minOverlapRows
        ) else { return nil }

        return OverlapMatch(
            offset: Double(best.offset) * scale,
            score: best.score,
            scoreGap: best.scoreGap
        )
    }

    /// 用横向边缘能量序列匹配位移，补充文字稀疏但行结构稳定的页面。
    private func findRowEnergyOffset(
        around physicalOffset: Double,
        from currentImage: CGImage,
        to previousImage: CGImage
    ) -> OverlapMatch? {
        guard let currentSample = makeOverlapSearchImage(from: currentImage),
              let previousSample = makeOverlapSearchImage(from: previousImage),
              currentSample.width == previousSample.width,
              currentSample.height == previousSample.height,
              currentSample.height > 0 else {
            return nil
        }

        let sampleHeight = currentSample.height
        let scale = Double(currentImage.height) / Double(sampleHeight)
        guard scale > 0 else { return nil }

        let minOverlapRows = max(12, Int(Double(sampleHeight) * StitchTuning.overlapSearchMinOverlapRatio))
        let minOffset = max(1, minOverlapRows)
        let maxOffset = max(minOffset, sampleHeight - minOverlapRows)
        guard minOffset <= maxOffset else { return nil }

        let sampleOffset = Int(round(physicalOffset / scale))
        let searchWindowPixels = min(
            StitchTuning.localSearchMaxWindowPixels,
            max(StitchTuning.localSearchMinWindowPixels, physicalOffset * StitchTuning.localSearchWindowRatio)
        )
        let searchWindow = max(6, Int(round(searchWindowPixels / scale)))
        let boundedMin = max(minOffset, sampleOffset - searchWindow)
        let boundedMax = min(maxOffset, sampleOffset + searchWindow)
        guard boundedMin <= boundedMax else { return nil }

        let currentRowThreshold = rowEnergyThreshold(for: currentSample.rowEnergy)
        let previousRowThreshold = rowEnergyThreshold(for: previousSample.rowEnergy)
        var bestOffset = boundedMin
        var bestScore = Double.greatestFiniteMagnitude
        var secondBestScore = Double.greatestFiniteMagnitude

        for offset in boundedMin...boundedMax {
            let overlapRows = min(previousSample.height - offset, currentSample.height)
            if overlapRows < minOverlapRows { continue }
            let minimumActiveRows = minActiveRows(requiredRows: overlapRows)

            var totalDifference = 0.0
            var activeRows = 0
            var row = 0
            while row < overlapRows {
                let currentEnergy = currentSample.rowEnergy[row]
                let previousEnergy = previousSample.rowEnergy[row + offset]
                guard shouldCompareRow(
                    currentEnergy: currentEnergy,
                    previousEnergy: previousEnergy,
                    currentThreshold: currentRowThreshold,
                    previousThreshold: previousRowThreshold
                ) else {
                    row += StitchTuning.overlapSearchRowStep
                    continue
                }

                totalDifference += abs(previousEnergy - currentEnergy)
                activeRows += 1
                row += StitchTuning.overlapSearchRowStep
            }

            guard activeRows >= minimumActiveRows else { continue }
            let score = totalDifference / Double(activeRows)
            if score < bestScore {
                secondBestScore = bestScore
                bestScore = score
                bestOffset = offset
            } else if score < secondBestScore {
                secondBestScore = score
            }
        }

        guard bestScore < Double.greatestFiniteMagnitude else { return nil }
        return OverlapMatch(
            offset: Double(bestOffset) * scale,
            score: bestScore,
            scoreGap: secondBestScore.isFinite ? secondBestScore - bestScore : bestScore
        )
    }

    /// 从上一帧底部取模板，在当前帧中寻找对应位置，作为直接重叠搜索的独立证据。
    private func findTemplateOffset(from currentImage: CGImage, to previousImage: CGImage) -> OverlapMatch? {
        guard let currentSample = makeOverlapSearchImage(from: currentImage),
              let previousSample = makeOverlapSearchImage(from: previousImage),
              currentSample.width == previousSample.width,
              currentSample.height == previousSample.height,
              currentSample.width > 0,
              currentSample.height > 0 else {
            return nil
        }

        let width = currentSample.width
        let height = currentSample.height
        let bandHeight = max(16, Int(Double(height) * StitchTuning.templateSearchBandRatio))
        let minOffset = 1
        let maxOffset = max(minOffset, height - bandHeight)
        let currentRowThreshold = rowEnergyThreshold(for: currentSample.rowEnergy)
        let previousRowThreshold = rowEnergyThreshold(for: previousSample.rowEnergy)
        let minimumActiveRows = minActiveRows(requiredRows: bandHeight)

        var bestOffset = minOffset
        var bestScore = Double.greatestFiniteMagnitude
        var secondBestScore = Double.greatestFiniteMagnitude

        for offset in minOffset...maxOffset {
            var totalDifference = 0.0
            var sampleCount = 0
            var activeRows = 0

            var row = 0
            while row < bandHeight {
                guard shouldCompareRow(
                    currentEnergy: currentSample.rowEnergy[row],
                    previousEnergy: previousSample.rowEnergy[row + offset],
                    currentThreshold: currentRowThreshold,
                    previousThreshold: previousRowThreshold
                ) else {
                    row += StitchTuning.overlapSearchRowStep
                    continue
                }
                activeRows += 1
                let previousRow = (row + offset) * width
                let currentRow = row * width

                var column = 0
                while column < width {
                    let previousValue = Double(previousSample.pixels[previousRow + column])
                    let currentValue = Double(currentSample.pixels[currentRow + column])
                    totalDifference += abs(previousValue - currentValue)
                    sampleCount += 1
                    column += StitchTuning.overlapSearchColumnStep
                }

                row += StitchTuning.overlapSearchRowStep
            }

            guard sampleCount > 0, activeRows >= minimumActiveRows else { continue }
            let score = totalDifference / Double(sampleCount)
            if score < bestScore {
                secondBestScore = bestScore
                bestScore = score
                bestOffset = offset
            } else if score < secondBestScore {
                secondBestScore = score
            }
        }

        guard bestScore < Double.greatestFiniteMagnitude else { return nil }
        let scale = Double(currentImage.height) / Double(currentSample.height)
        return OverlapMatch(
            offset: Double(bestOffset) * scale,
            score: bestScore,
            scoreGap: secondBestScore.isFinite ? secondBestScore - bestScore : bestScore
        )
    }

    /// 对重叠高度候选计算采样差异，并同时记录最佳与次佳以识别重复纹理歧义。
    private func findBestOverlapMatch(
        currentSample: OverlapSearchImage,
        previousSample: OverlapSearchImage,
        offsetRange: ClosedRange<Int>,
        minOverlapRows: Int
    ) -> (offset: Int, score: Double, scoreGap: Double)? {
        let width = currentSample.width
        let currentRowThreshold = rowEnergyThreshold(for: currentSample.rowEnergy)
        let previousRowThreshold = rowEnergyThreshold(for: previousSample.rowEnergy)
        var bestOffset = offsetRange.lowerBound
        var bestScore = Double.greatestFiniteMagnitude
        var secondBestScore = Double.greatestFiniteMagnitude

        for offset in offsetRange {
            let overlapRows = min(previousSample.height - offset, currentSample.height)
            if overlapRows < minOverlapRows { continue }
            let minimumActiveRows = minActiveRows(requiredRows: overlapRows)

            var totalDifference = 0.0
            var sampleCount = 0
            var activeRows = 0

            var row = 0
            while row < overlapRows {
                guard shouldCompareRow(
                    currentEnergy: currentSample.rowEnergy[row],
                    previousEnergy: previousSample.rowEnergy[row + offset],
                    currentThreshold: currentRowThreshold,
                    previousThreshold: previousRowThreshold
                ) else {
                    row += StitchTuning.overlapSearchRowStep
                    continue
                }
                activeRows += 1
                let previousRow = (row + offset) * width
                let currentRow = row * width

                var column = 0
                while column < width {
                    let previousValue = Double(previousSample.pixels[previousRow + column])
                    let currentValue = Double(currentSample.pixels[currentRow + column])
                    totalDifference += abs(previousValue - currentValue)
                    sampleCount += 1
                    column += StitchTuning.overlapSearchColumnStep
                }

                row += StitchTuning.overlapSearchRowStep
            }

            guard sampleCount > 0, activeRows >= minimumActiveRows else { continue }
            let score = totalDifference / Double(sampleCount)
            if score < bestScore {
                secondBestScore = bestScore
                bestScore = score
                bestOffset = offset
            } else if score < secondBestScore {
                secondBestScore = score
            }
        }

        guard bestScore < Double.greatestFiniteMagnitude else { return nil }
        return (
            offset: bestOffset,
            score: bestScore,
            scoreGap: secondBestScore.isFinite ? secondBestScore - bestScore : bestScore
        )
    }

    private struct OverlapSearchImage {
        let pixels: [UInt8]
        let rowEnergy: [Double]
        let width: Int
        let height: Int
    }

    /// 将图片裁到中央注册带并缩小到受控尺寸，降低页面侧栏和高分辨率对搜索的影响。
    private func makeOverlapSearchImage(
        from image: CGImage,
        targetHeight: Int = StitchTuning.overlapSearchImageHeight
    ) -> OverlapSearchImage? {
        let fullWidth = image.width
        let horizontalInset = Int(Double(fullWidth) * StitchTuning.overlapSearchHorizontalInsetRatio)
        let croppedWidth = fullWidth - horizontalInset * 2
        guard croppedWidth > 32 else { return nil }

        let cropRect = CGRect(
            x: horizontalInset,
            y: 0,
            width: croppedWidth,
            height: image.height
        )
        guard let cropped = image.cropping(to: cropRect) else { return nil }

        let targetWidth = StitchTuning.overlapSearchImageWidth
        guard targetHeight > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: targetWidth * targetHeight)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
              let context = CGContext(
                data: &pixels,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: targetWidth,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
              ) else {
            return nil
        }

        context.interpolationQuality = .low
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        let edgePixels = makeEdgeMap(from: pixels, width: targetWidth, height: targetHeight)
        return OverlapSearchImage(
            pixels: edgePixels,
            rowEnergy: makeRowEnergyMap(from: edgePixels, width: targetWidth, height: targetHeight),
            width: targetWidth,
            height: targetHeight
        )
    }

    /// 从灰度像素生成简单梯度边缘图，使颜色变化不影响结构匹配。
    private func makeEdgeMap(from grayscalePixels: [UInt8], width: Int, height: Int) -> [UInt8] {
        guard width > 2, height > 2 else { return grayscalePixels }

        var edgePixels = [UInt8](repeating: 0, count: grayscalePixels.count)
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let index = y * width + x
                let gx = abs(Int(grayscalePixels[index + 1]) - Int(grayscalePixels[index - 1]))
                let gy = abs(Int(grayscalePixels[index + width]) - Int(grayscalePixels[index - width]))
                edgePixels[index] = UInt8(min(255, gx + gy))
            }
        }
        return edgePixels
    }

    /// 将每一行的边缘强度汇总为能量序列，供一维行结构匹配。
    private func makeRowEnergyMap(from pixels: [UInt8], width: Int, height: Int) -> [Double] {
        guard width > 0, height > 0 else { return [] }
        var rowEnergy = [Double](repeating: 0, count: height)
        for y in 0..<height {
            let rowStart = y * width
            var sum = 0
            for x in 0..<width {
                sum += Int(pixels[rowStart + x])
            }
            rowEnergy[y] = Double(sum) / Double(width)
        }
        return rowEnergy
    }

    /// 根据能量分布自适应选择活跃行阈值，并夹在调优上下限内。
    private func rowEnergyThreshold(for energies: [Double]) -> Double {
        guard !energies.isEmpty else { return StitchTuning.rowEnergyThresholdFloor }
        let peak = energies.max() ?? 0
        let mean = energies.reduce(0, +) / Double(energies.count)
        let adaptiveThreshold = max(
            StitchTuning.rowEnergyThresholdFloor,
            max(
                mean * StitchTuning.rowEnergyMeanMultiplier,
                peak * StitchTuning.rowEnergyPeakRatio
            )
        )
        return min(StitchTuning.rowEnergyThresholdCeiling, adaptiveThreshold)
    }

    /// 只比较任一侧具有足够结构能量的行，跳过大面积纯色背景。
    private func shouldCompareRow(
        currentEnergy: Double,
        previousEnergy: Double,
        currentThreshold: Double,
        previousThreshold: Double
    ) -> Bool {
        currentEnergy >= currentThreshold || previousEnergy >= previousThreshold
    }

    /// 按比较窗口规模计算最低有效行数，避免少数特征产生虚假高分。
    private func minActiveRows(requiredRows: Int) -> Int {
        max(
            StitchTuning.minimumActiveRows,
            Int(ceil(Double(requiredRows) * 0.14))
        )
    }

    /// Vision 亚像素位移计算
    public func findVisualOffset(from currentImage: CGImage, to previousImage: CGImage) -> Double? {
        let sourceCurrent = registrationImage(from: currentImage) ?? currentImage
        let sourcePrevious = registrationImage(from: previousImage) ?? previousImage
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: sourcePrevious)
        let handler = VNImageRequestHandler(cgImage: sourceCurrent, options: [:])

        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let observation = request.results?.first as? VNImageTranslationAlignmentObservation else {
            return nil
        }

        return -Double(observation.alignmentTransform.ty)
    }

    /// 裁取排除左右边缘的中央注册带，减少固定侧栏和滚动条对位移判断的干扰。
    private func registrationImage(from image: CGImage) -> CGImage? {
        let insetRatio = StitchTuning.registrationBandInsetRatio
        let insetY = Int(round(Double(image.height) * insetRatio))
        let croppedHeight = image.height - insetY * 2
        guard croppedHeight > 32 else { return nil }

        let cropRect = CGRect(
            x: 0,
            y: insetY,
            width: image.width,
            height: croppedHeight
        )
        return image.cropping(to: cropRect)
    }
}
