import AppKit
import CoreVideo
import Foundation
import Vision

/// 一次图片分析的原始线索；坐标已经统一到 `targetSize`，选择器无需理解 Vision 归一化坐标。
public struct AutoRegionImageAnalysis {
    public let textBoxes: [AutoRegionTextBox]
    public let visualCues: [AutoRegionVisualCue]

    public init(textBoxes: [AutoRegionTextBox], visualCues: [AutoRegionVisualCue]) {
        self.textBoxes = textBoxes
        self.visualCues = visualCues
    }
}

/// OCR 与视觉线索并行执行；视觉分支可超时降级，但准确 OCR 仍必须完成后才返回。
public struct AutoRegionImageAnalyzer {
    private let visualCueTimeout: TimeInterval?

    public init(visualCueTimeout: TimeInterval? = nil) {
        self.visualCueTimeout = visualCueTimeout
    }

    /// 并行启动视觉请求并同步完成准确 OCR；到达视觉超时后返回当时已完成的视觉结果。
    public func analyze(cgImage: CGImage, targetSize: CGSize) throws -> AutoRegionImageAnalysis {
        try analyzeWithDiagnostics(cgImage: cgImage, targetSize: targetSize).analysis
    }

    /// 与 `analyze` 共享同一计算，并返回分阶段诊断统计。
    public func analyzeWithDiagnostics(
        cgImage: CGImage,
        targetSize: CGSize
    ) throws -> AutoRegionImageAnalysisPackage {
        var diagnostics = AutoRegionAnalysisDiagnostics()
        let visualGroup = DispatchGroup()
        let visualLock = NSLock()
        var visualResult: [AutoRegionVisualCue] = []
        var visualDiagnostics = AutoRegionAnalysisDiagnostics()
        let visualStartedElapsed = 0.0
        let monotonicStart = CFAbsoluteTimeGetCurrent()

        visualGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let package = self.visualCuesWithDiagnostics(in: cgImage, targetSize: targetSize)
            visualLock.lock()
            visualResult = package.cues
            visualDiagnostics = package.diagnostics
            visualLock.unlock()
            visualGroup.leave()
        }

        let ocrStarted = CFAbsoluteTimeGetCurrent()
        let request = VNRecognizeTextRequest()
        configureTextRequest(request)
        try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])

        let rawObservations = request.results ?? []
        var emptyFiltered = 0
        var boxes: [AutoRegionTextBox] = []
        var boxDiags: [AutoRegionOCRBoxDiag] = []
        for (index, observation) in rawObservations.enumerated() {
            guard let candidate = observation.topCandidates(1).first else {
                emptyFiltered += 1
                continue
            }
            let text = candidate.string
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyFiltered += 1
                continue
            }
            let rect = rect(from: observation.boundingBox, targetSize: targetSize)
            boxes.append(AutoRegionTextBox(text: text, rect: rect))
            boxDiags.append(
                AutoRegionOCRBoxDiag(
                    boxID: String(format: "T%03d", index + 1),
                    rect: AutoRegionDiagRect(rect, space: .analysisLocalLogicalBottomLeft),
                    characterCount: text.count,
                    confidence: Double(candidate.confidence)
                )
            )
        }

        let ocrCompletedElapsed = (CFAbsoluteTimeGetCurrent() - monotonicStart) * 1000
        diagnostics.ocr = AutoRegionOCRDiagnostics(
            durationMs: (CFAbsoluteTimeGetCurrent() - ocrStarted) * 1000,
            rawObservationCount: rawObservations.count,
            emptyTextFilteredCount: emptyFiltered,
            textBoxCount: boxes.count,
            boxes: boxDiags,
            error: nil
        )

        let waitStarted = CFAbsoluteTimeGetCurrent()
        let waitStartedElapsed = (waitStarted - monotonicStart) * 1000
        var completedBeforeDeadline = true
        if let visualCueTimeout {
            let waitResult = visualGroup.wait(timeout: .now() + visualCueTimeout)
            completedBeforeDeadline = waitResult == .success
        } else {
            visualGroup.wait()
        }
        let waitDurationMs = (CFAbsoluteTimeGetCurrent() - waitStarted) * 1000

        visualLock.lock()
        let cuesResult = visualResult
        let collectedVisual = visualDiagnostics
        visualLock.unlock()

        diagnostics.background = collectedVisual.background
        let backgroundRects = cuesResult
            .filter { $0.kind == .background }
            .map(\.rect)
        diagnostics.background.finalCueCount = backgroundRects.count
        for index in diagnostics.background.top12.indices {
            diagnostics.background.top12[index].usedInTop8 = backgroundRects.contains(
                diagnostics.background.top12[index].mappedRect.cgRect
            )
        }
        diagnostics.visualResize = collectedVisual.visualResize
        diagnostics.visionStages = collectedVisual.visionStages
        diagnostics.visualCues = cuesResult.map {
            AutoRegionVisualCueDiag(
                kind: String(describing: $0.kind),
                rect: AutoRegionDiagRect($0.rect, space: .analysisLocalLogicalBottomLeft)
            )
        }
        diagnostics.textBoxesUsedByPicker = boxes.count
        diagnostics.visualCuesUsedByPicker = cuesResult.count
        var cueCounts: [String: Int] = [:]
        for kind in [
            AutoRegionVisualCueKind.attention,
            .attentionFocus,
            .objectness,
            .rectangle,
            .document,
            .background
        ] {
            cueCounts[String(describing: kind)] = cuesResult.filter { $0.kind == kind }.count
        }
        diagnostics.visualWait = AutoRegionVisualWaitDiagnostics(
            visualTaskStartedAtElapsedMs: visualStartedElapsed,
            ocrCompletedAtElapsedMs: ocrCompletedElapsed,
            waitStartedAtElapsedMs: waitStartedElapsed,
            waitDurationMs: waitDurationMs,
            completedBeforeDeadline: completedBeforeDeadline,
            usedByPicker: cueCounts
        )

        return AutoRegionImageAnalysisPackage(
            analysis: AutoRegionImageAnalysis(textBoxes: boxes, visualCues: cuesResult),
            diagnostics: diagnostics
        )
    }

    /// 固定中英文准确识别和语言纠正，使文本框几何与用户最终 OCR 路径保持一致。
    private func configureTextRequest(_ request: VNRecognizeTextRequest) {
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.recognitionLevel = .accurate
    }

    private struct VisualCuePackage {
        let cues: [AutoRegionVisualCue]
        let diagnostics: AutoRegionAnalysisDiagnostics
    }

    /// 汇总显著性、物体性、矩形、文档和背景分区，并按线索种类限制数量以控制 Picker 成本。
    private func visualCuesWithDiagnostics(in cgImage: CGImage, targetSize: CGSize) -> VisualCuePackage {
        var diagnostics = AutoRegionAnalysisDiagnostics()
        var cues: [AutoRegionVisualCue] = []

        let background = AutoRegionBackgroundSegmenter().visualCuesWithDiagnostics(
            in: cgImage,
            targetSize: targetSize
        )
        cues += background.cues
        diagnostics.background = background.diagnostics

        let resize = scaledImageForVisualRequestsWithDiagnostics(cgImage)
        diagnostics.visualResize = resize.diagnostics
        let visionImage = resize.image

        cues += performSaliency(
            request: VNGenerateAttentionBasedSaliencyImageRequest(),
            image: visionImage,
            targetSize: targetSize,
            kind: .attention,
            weight: 1.0,
            diagnostics: &diagnostics
        )
        cues += performSaliency(
            request: VNGenerateObjectnessBasedSaliencyImageRequest(),
            image: visionImage,
            targetSize: targetSize,
            kind: .objectness,
            weight: 1.0,
            diagnostics: &diagnostics
        )

        let rectangleRequest = VNDetectRectanglesRequest()
        rectangleRequest.maximumObservations = 8
        rectangleRequest.minimumConfidence = 0.35
        rectangleRequest.minimumSize = 0.08
        rectangleRequest.minimumAspectRatio = 0.12
        cues += performRectangles(
            request: rectangleRequest,
            image: visionImage,
            targetSize: targetSize,
            diagnostics: &diagnostics
        )

        let documentRequest = VNDetectDocumentSegmentationRequest()
        cues += performDocuments(
            request: documentRequest,
            image: visionImage,
            targetSize: targetSize,
            diagnostics: &diagnostics
        )

        // 保留各类型线索，避免 attention 被背景分区挤出前缀窗口。
        var selected: [AutoRegionVisualCue] = []
        let order: [AutoRegionVisualCueKind] = [
            .attention,
            .attentionFocus,
            .objectness,
            .rectangle,
            .document,
            .background
        ]
        for kind in order {
            let group = cues.filter { $0.kind == kind }
            let nullFiltered = group.filter { $0.rect.isNull }.count
            let sized = group.filter { !$0.rect.isNull && $0.rect.width >= 20 && $0.rect.height >= 20 }
            let limit = kind == .background ? 8 : 10
            let kept = Array(sized.prefix(limit))
            if let index = diagnostics.visionStages.firstIndex(where: { $0.stage == String(describing: kind) }) {
                diagnostics.visionStages[index].filteredByNullRect = nullFiltered
                diagnostics.visionStages[index].filteredByMinimumSize = max(0, group.count - nullFiltered - sized.count)
                diagnostics.visionStages[index].droppedByTypeLimit = max(0, sized.count - kept.count)
                diagnostics.visionStages[index].retainedCount = kept.count
            } else if kind == .background {
                // background 不走 Vision request，补一条聚合阶段
                diagnostics.visionStages.append(
                    AutoRegionVisionStageDiagnostics(
                        stage: "background",
                        durationMs: diagnostics.background.durationMs,
                        status: kept.isEmpty ? "requestSucceededNoObservation" : "requestSucceeded",
                        rawObservationCount: background.diagnostics.qualifiedBeforeTop12,
                        retainedCount: kept.count,
                        filteredByMinimumSize: background.diagnostics.filteredByMappedSizeCount,
                        droppedByTypeLimit: max(0, background.cues.count - kept.count)
                    )
                )
            }
            selected.append(contentsOf: kept)
        }
        return VisualCuePackage(cues: selected, diagnostics: diagnostics)
    }

    private func performSaliency(
        request: VNRequest,
        image: CGImage,
        targetSize: CGSize,
        kind: AutoRegionVisualCueKind,
        weight: Double,
        diagnostics: inout AutoRegionAnalysisDiagnostics
    ) -> [AutoRegionVisualCue] {
        let started = CFAbsoluteTimeGetCurrent()
        var stage = AutoRegionVisionStageDiagnostics(stage: String(describing: kind))
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            let observations = (request as? VNGenerateAttentionBasedSaliencyImageRequest)?.results
                ?? (request as? VNGenerateObjectnessBasedSaliencyImageRequest)?.results
            let salient = (observations ?? []).flatMap { $0.salientObjects ?? [] }
            stage.rawObservationCount = observations?.count ?? 0
            stage.salientObjectCount = salient.count
            var mapped = salient.map {
                AutoRegionVisualCue(
                    rect: rect(from: $0.boundingBox, targetSize: targetSize),
                    weight: weight,
                    kind: kind
                )
            }
            if kind == .attention,
               let attentionRequest = request as? VNGenerateAttentionBasedSaliencyImageRequest {
                let thresholdRatio: Float = attentionRequest.revision >= 2 ? 0.58 : 0.80
                let focusRects: [CGRect] = (observations ?? []).compactMap {
                    focusedSaliencyRect(
                        in: $0.pixelBuffer,
                        thresholdRatio: thresholdRatio
                    )
                }
                let focused = focusRects
                    .filter {
                        let area = $0.width * $0.height
                        return area >= 0.01 && area <= 0.50
                    }
                    .max { $0.width * $0.height < $1.width * $1.height }
                if let focused {
                    mapped.insert(
                        AutoRegionVisualCue(
                            rect: rect(from: focused, targetSize: targetSize),
                            weight: 1.2,
                            kind: .attentionFocus
                        ),
                        at: 0
                    )
                }
            }
            stage.retainedCount = mapped.count
            stage.status = mapped.isEmpty ? "requestSucceededNoObservation" : "requestSucceeded"
            stage.durationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
            diagnostics.visionStages.append(stage)
            return mapped
        } catch {
            let nsError = error as NSError
            stage.status = "requestFailed"
            stage.errorDomain = nsError.domain
            stage.errorCode = nsError.code
            stage.durationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
            diagnostics.visionStages.append(stage)
            return []
        }
    }

    /// 把 Attention 热力图的高响应色块收成一个矩形位置框；多热点需要区分时再升级为连通域。
    private func focusedSaliencyRect(
        in pixelBuffer: CVPixelBuffer,
        thresholdRatio: Float
    ) -> CGRect? {
        guard thresholdRatio > 0, thresholdRatio <= 1,
              CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_OneComponent32Float else {
            return nil
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let rowStride = CVPixelBufferGetBytesPerRow(pixelBuffer) / MemoryLayout<Float>.stride
        let values = baseAddress.assumingMemoryBound(to: Float.self)
        var peak: Float = 0
        for row in 0..<height {
            for column in 0..<width {
                let value = values[row * rowStride + column]
                if value.isFinite {
                    peak = max(peak, value)
                }
            }
        }
        guard peak > 0 else { return nil }

        let cutoff = peak * thresholdRatio
        var minColumn = width
        var maxColumn = -1
        var minRow = height
        var maxRow = -1
        for row in 0..<height {
            for column in 0..<width {
                let value = values[row * rowStride + column]
                guard value.isFinite, value >= cutoff else { continue }
                minColumn = min(minColumn, column)
                maxColumn = max(maxColumn, column)
                minRow = min(minRow, row)
                maxRow = max(maxRow, row)
            }
        }
        guard maxColumn >= minColumn, maxRow >= minRow else { return nil }

        return CGRect(
            x: CGFloat(minColumn) / CGFloat(width),
            y: 1 - CGFloat(maxRow + 1) / CGFloat(height),
            width: CGFloat(maxColumn - minColumn + 1) / CGFloat(width),
            height: CGFloat(maxRow - minRow + 1) / CGFloat(height)
        )
    }

    private func performRectangles(
        request: VNDetectRectanglesRequest,
        image: CGImage,
        targetSize: CGSize,
        diagnostics: inout AutoRegionAnalysisDiagnostics
    ) -> [AutoRegionVisualCue] {
        let started = CFAbsoluteTimeGetCurrent()
        var stage = AutoRegionVisionStageDiagnostics(stage: "rectangle")
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            let observations = request.results ?? []
            stage.rawObservationCount = observations.count
            let mapped = observations.map {
                AutoRegionVisualCue(
                    rect: rect(from: $0.boundingBox, targetSize: targetSize),
                    weight: 0.8,
                    kind: .rectangle
                )
            }
            stage.retainedCount = mapped.count
            stage.status = mapped.isEmpty ? "requestSucceededNoObservation" : "requestSucceeded"
            stage.durationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
            diagnostics.visionStages.append(stage)
            return mapped
        } catch {
            let nsError = error as NSError
            stage.status = "requestFailed"
            stage.errorDomain = nsError.domain
            stage.errorCode = nsError.code
            stage.durationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
            diagnostics.visionStages.append(stage)
            return []
        }
    }

    private func performDocuments(
        request: VNDetectDocumentSegmentationRequest,
        image: CGImage,
        targetSize: CGSize,
        diagnostics: inout AutoRegionAnalysisDiagnostics
    ) -> [AutoRegionVisualCue] {
        let started = CFAbsoluteTimeGetCurrent()
        var stage = AutoRegionVisionStageDiagnostics(stage: "document")
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            let observations = request.results ?? []
            stage.rawObservationCount = observations.count
            let mapped = observations.map {
                AutoRegionVisualCue(
                    rect: rect(from: $0.boundingBox, targetSize: targetSize),
                    weight: 0.6,
                    kind: .document
                )
            }
            stage.retainedCount = mapped.count
            stage.status = mapped.isEmpty ? "requestSucceededNoObservation" : "requestSucceeded"
            stage.durationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
            diagnostics.visionStages.append(stage)
            return mapped
        } catch {
            let nsError = error as NSError
            stage.status = "requestFailed"
            stage.errorDomain = nsError.domain
            stage.errorCode = nsError.code
            stage.durationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
            diagnostics.visionStages.append(stage)
            return []
        }
    }

    /// 将视觉请求输入最长边限制为 1280 像素；OCR 仍使用原图，不牺牲文字定位精度。
    private func scaledImageForVisualRequests(_ cgImage: CGImage) -> CGImage {
        scaledImageForVisualRequestsWithDiagnostics(cgImage).image
    }

    private func scaledImageForVisualRequestsWithDiagnostics(
        _ cgImage: CGImage
    ) -> (image: CGImage, diagnostics: AutoRegionVisualResizeDiagnostics) {
        let maxDimension = 1280
        let original = AutoRegionDiagSize(width: cgImage.width, height: cgImage.height)
        let largestSide = max(cgImage.width, cgImage.height)
        guard largestSide > maxDimension else {
            return (
                cgImage,
                AutoRegionVisualResizeDiagnostics(
                    originalPixelSize: original,
                    targetPixelSize: original,
                    didScale: false,
                    fellBackToOriginal: false
                )
            )
        }

        let scale = CGFloat(maxDimension) / CGFloat(largestSide)
        let width = max(1, Int(CGFloat(cgImage.width) * scale))
        let height = max(1, Int(CGFloat(cgImage.height) * scale))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (
                cgImage,
                AutoRegionVisualResizeDiagnostics(
                    originalPixelSize: original,
                    targetPixelSize: original,
                    didScale: false,
                    fellBackToOriginal: true
                )
            )
        }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        if let scaled = context.makeImage() {
            return (
                scaled,
                AutoRegionVisualResizeDiagnostics(
                    originalPixelSize: original,
                    targetPixelSize: AutoRegionDiagSize(width: width, height: height),
                    didScale: true,
                    fellBackToOriginal: false
                )
            )
        }
        return (
            cgImage,
            AutoRegionVisualResizeDiagnostics(
                originalPixelSize: original,
                targetPixelSize: original,
                didScale: false,
                fellBackToOriginal: true
            )
        )
    }

    /// 把 Vision 左下原点的归一化矩形映射到 Picker 使用的目标图片坐标。
    private func rect(from normalized: CGRect, targetSize: CGSize) -> CGRect {
        CGRect(
            x: normalized.minX * targetSize.width,
            y: normalized.minY * targetSize.height,
            width: normalized.width * targetSize.width,
            height: normalized.height * targetSize.height
        )
    }
}
