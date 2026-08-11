import AppKit
import CoreImage
import CoreVideo
import Vision
import XCTest

/// 直接检查 macOS Vision API 对同一张真实截屏返回的原始 observation。
final class VisionRequestTests: XCTestCase {
    /// Revision 1 在该截屏上需要更高阈值，以排除右侧离散热点。
    private let attentionRevision1ThresholdRatio: Float = 0.80
    /// Revision 2 的热点更集中，降低阈值可覆盖更多帖子主体。
    private let attentionRevision2ThresholdRatio: Float = 0.58
    /// 调优前的统一阈值，仅用于回归比较。
    private let attentionBaselineThresholdRatio: Float = 0.70
    /// 用户标注只作为 Attention 调参真值，不绘制到任何测试产物。
    private let attentionReferenceRect = CGRect(x: 0.316, y: 0.394, width: 0.314, height: 0.458)

    /// 文字识别应返回可读文字、置信度和归一化边界，并命中截屏中的已知文案。
    func testRecognizeTextRequestReturnsExpectedText() throws {
        let image = try loadScreenshot()
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.automaticallyDetectsLanguage = false
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0

        let supportedLanguages = try request.supportedRecognitionLanguages()
        let unsupportedLanguages = request.recognitionLanguages.filter {
            !supportedLanguages.contains($0)
        }
        print("【文字识别】当前配置支持的语言：\(supportedLanguages.joined(separator: "、"))")
        XCTAssertTrue(
            unsupportedLanguages.isEmpty,
            "当前文字识别配置不支持：\(unsupportedLanguages.joined(separator: "、"))"
        )

        try perform(request, on: image, label: "文字识别")

        let observations = request.results ?? []
        print("【文字识别】共返回 \(observations.count) 条文字 observation")
        XCTAssertFalse(observations.isEmpty, "文字识别不应返回空结果")

        let texts = observations.compactMap { $0.topCandidates(1).first?.string }
        for (index, observation) in observations.enumerated() {
            guard let candidate = observation.topCandidates(1).first else {
                XCTFail("第 \(index + 1) 条文字 observation 缺少候选")
                continue
            }
            print(
                "【文字识别】第 \(index + 1) 条：文字「\(candidate.string)」，"
                    + "置信度 \(format(candidate.confidence))，边界 \(format(observation.boundingBox))"
            )
            assertValidConfidence(candidate.confidence, label: "第 \(index + 1) 条文字")
            assertNormalized(observation.boundingBox, label: "第 \(index + 1) 条文字边界")
        }

        XCTAssertTrue(texts.contains { $0.contains("温度") }, "识别结果应包含截屏中的「温度」")
        XCTAssertTrue(texts.contains { $0.contains("顺丰陆运") }, "识别结果应包含正文中的「顺丰陆运」")
        XCTAssertTrue(texts.contains { $0.contains("泡沫箱") }, "识别结果应包含正文中的「泡沫箱」")
        XCTAssertTrue(texts.contains { $0.contains("3°C") }, "识别结果应包含截屏中的「3°C」")

        let outputURL = try writeOverlay(image: image, named: "01-文字识别-标注") {
            for (index, observation) in observations.enumerated() {
                let rect = self.pixelRect(observation.boundingBox, image: image)
                self.draw(rect: rect, color: .systemRed, lineWidth: 6)
                self.draw(label: "\(index + 1)", at: rect.origin, color: .systemRed)
            }
        }
        print("【文字识别】标注图已写入：\(outputURL.path)")
    }

    /// 注意力显著性应返回热力图；显著对象存在时同时检查并标注其边界。
    func testAttentionBasedSaliencyRequestReturnsInspectableResults() throws {
        let image = try loadScreenshot()
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        request.revision = VNGenerateAttentionBasedSaliencyImageRequestRevision1

        try perform(request, on: image, label: "注意力显著性")

        let observations = try XCTUnwrap(request.results, "注意力显著性请求没有 results")
        try assertSaliencyResults(
            observations,
            image: image,
            label: "注意力显著性",
            artifactPrefix: "02-注意力显著性",
            heatColor: CIColor(red: 1, green: 0.2, blue: 0, alpha: 1),
            expectedObjectCount: 1...1,
            tighteningThresholdRatio: attentionRevision1ThresholdRatio
        )
    }

    /// Revision 2 单独输出原始与收紧结果，便于和兼容 macOS 13 的 Revision 1 对比。
    func testAttentionBasedSaliencyRevision2ReturnsInspectableResults() throws {
        guard #available(macOS 14.0, *) else {
            throw XCTSkip("注意力显著性 Revision 2 仅支持 macOS 14 及以上")
        }

        let image = try loadScreenshot()
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        request.revision = VNGenerateAttentionBasedSaliencyImageRequestRevision2

        try perform(request, on: image, label: "注意力显著性 Revision 2")

        let observations = try XCTUnwrap(
            request.results,
            "注意力显著性 Revision 2 请求没有 results"
        )
        try assertSaliencyResults(
            observations,
            image: image,
            label: "注意力显著性 Revision 2",
            artifactPrefix: "02-注意力显著性-Revision2",
            heatColor: CIColor(red: 1, green: 0.2, blue: 0, alpha: 1),
            expectedObjectCount: 1...1,
            tighteningThresholdRatio: attentionRevision2ThresholdRatio
        )
    }

    /// 物体显著性应返回热力图；显著对象存在时同时检查并标注其边界。
    func testObjectnessBasedSaliencyRequestReturnsInspectableResults() throws {
        let image = try loadScreenshot()
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        request.revision = VNGenerateObjectnessBasedSaliencyImageRequestRevision1

        try perform(request, on: image, label: "物体显著性")

        let observations = try XCTUnwrap(request.results, "物体显著性请求没有 results")
        try assertSaliencyResults(
            observations,
            image: image,
            label: "物体显著性",
            artifactPrefix: "03-物体显著性",
            heatColor: CIColor(red: 0, green: 0.75, blue: 1, alpha: 1),
            expectedObjectCount: 1...3
        )
    }

    /// Revision 2 使用 Apple 标注的精度改进版本，并单独输出结果用于回归观察。
    func testObjectnessBasedSaliencyRevision2ReturnsInspectableResults() throws {
        guard #available(macOS 14.0, *) else {
            throw XCTSkip("物体显著性 Revision 2 仅支持 macOS 14 及以上")
        }

        let image = try loadScreenshot()
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        request.revision = VNGenerateObjectnessBasedSaliencyImageRequestRevision2

        try perform(request, on: image, label: "物体显著性 Revision 2")

        let observations = try XCTUnwrap(
            request.results,
            "物体显著性 Revision 2 请求没有 results"
        )
        try assertSaliencyResults(
            observations,
            image: image,
            label: "物体显著性 Revision 2",
            artifactPrefix: "03-物体显著性-Revision2",
            heatColor: CIColor(red: 0, green: 0.75, blue: 1, alpha: 1),
            expectedObjectCount: 1...3
        )
    }

    /// 矩形检测应在含图片网格的截屏中返回矩形，并输出四角和边界标注图。
    func testDetectRectanglesRequestReturnsInspectableResults() throws {
        let image = try loadScreenshot()
        let request = VNDetectRectanglesRequest()
        request.revision = VNDetectRectanglesRequestRevision1
        request.maximumObservations = 4
        request.minimumConfidence = 0.5
        request.minimumSize = 0.10
        request.minimumAspectRatio = 0.5
        request.maximumAspectRatio = 1
        request.quadratureTolerance = 20

        try perform(request, on: image, label: "矩形检测")

        let observations = try XCTUnwrap(request.results, "矩形检测请求没有 results")
        print("【矩形检测】共返回 \(observations.count) 个矩形 observation")
        XCTAssertFalse(observations.isEmpty, "含图片网格的截屏应至少检测到一个矩形")
        XCTAssertLessThanOrEqual(
            observations.count,
            request.maximumObservations,
            "矩形检测结果数不能超过 maximumObservations"
        )
        XCTAssertTrue(
            observations.allSatisfy { $0.confidence >= request.minimumConfidence },
            "矩形检测结果不能低于 minimumConfidence"
        )
        for (index, observation) in observations.enumerated() {
            logAndValidate(observation, index: index, label: "矩形检测")
        }

        let outputURL = try writeRectangleOverlay(
            observations,
            image: image,
            named: "04-矩形检测-标注",
            color: .systemPurple
        )
        print("【矩形检测】标注图已写入：\(outputURL.path)")
    }

    /// 文档分割应完整记录返回的文档四角和可选分割掩码；普通截屏允许返回空数组。
    func testDocumentSegmentationRequestReturnsInspectableResults() throws {
        let image = try loadScreenshot()
        let request = VNDetectDocumentSegmentationRequest()
        request.revision = VNDetectDocumentSegmentationRequestRevision1

        try perform(request, on: image, label: "文档分割")

        let observations = try XCTUnwrap(request.results, "文档分割请求没有 results")
        print("【文档分割】共返回 \(observations.count) 个文档 observation")
        if observations.isEmpty {
            print("【文档分割】当前截屏未识别到文档区域；请求已正常完成")
        }
        for (index, observation) in observations.enumerated() {
            logAndValidate(observation, index: index, label: "文档分割")
            if let mask = observation.globalSegmentationMask {
                let pixelBuffer = mask.pixelBuffer
                let width = CVPixelBufferGetWidth(pixelBuffer)
                let height = CVPixelBufferGetHeight(pixelBuffer)
                XCTAssertGreaterThan(width, 0, "文档分割掩码宽度必须大于 0")
                XCTAssertGreaterThan(height, 0, "文档分割掩码高度必须大于 0")
                print(
                    "【文档分割】第 \(index + 1) 个全局分割掩码："
                        + "\(width)×\(height)，"
                        + "像素格式 \(formatPixelFormat(pixelBuffer))"
                )
                let artifacts = try writeSaliencyArtifacts(
                    pixelBuffer: pixelBuffer,
                    objects: [],
                    image: image,
                    prefix: "05-文档分割-掩码-\(index + 1)",
                    heatColor: CIColor(red: 0.1, green: 1, blue: 0.25, alpha: 1)
                )
                print("【文档分割】掩码图已写入：\(artifacts.heatmap.path)")
                print("【文档分割】掩码叠加图已写入：\(artifacts.overlay.path)")
            } else {
                print("【文档分割】第 \(index + 1) 个结果未提供全局分割掩码")
            }
        }

        let outputURL = try writeRectangleOverlay(
            observations,
            image: image,
            named: "05-文档分割-边界标注",
            color: .systemGreen
        )
        print("【文档分割】边界标注图已写入：\(outputURL.path)")
    }

    /// 从测试资源加载同一张真实截屏；资源缺失时明确跳过。
    private func loadScreenshot() throws -> CGImage {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("TestImages/AutoRegion/x1.png")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("缺少 Vision 测试截屏：\(url.path)")
        }
        let image = try XCTUnwrap(
            NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
            "无法读取 Vision 测试截屏：\(url.path)"
        )
        print("【测试输入】截屏：\(url.path)，像素尺寸：\(image.width)×\(image.height)")
        return image
    }

    /// 执行单个 Vision 请求，并用中文保留 revision 与完整错误信息。
    private func perform(_ request: VNRequest, on image: CGImage, label: String) throws {
        let requestType = type(of: request)
        let supportedRevisions = requestType.supportedRevisions
        print(
            "【\(label)】支持 revision：\(Array(supportedRevisions))，"
                + "默认 \(requestType.defaultRevision)，当前 \(requestType.currentRevision)，"
                + "本次选择 \(request.revision)"
        )
        XCTAssertTrue(
            supportedRevisions.contains(request.revision),
            "\(label)选择的 revision \(request.revision) 不受当前系统支持"
        )
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            print("【\(label)】请求执行成功，revision：\(request.revision)")
        } catch {
            let nsError = error as NSError
            print(
                "【\(label)】请求执行失败：错误域 \(nsError.domain)，"
                    + "错误码 \(nsError.code)，说明 \(nsError.localizedDescription)"
            )
            throw error
        }
    }

    /// 逐项检查显著性 observation，并输出热力图及其在原截屏上的叠加图。
    private func assertSaliencyResults(
        _ observations: [VNSaliencyImageObservation],
        image: CGImage,
        label: String,
        artifactPrefix: String,
        heatColor: CIColor,
        expectedObjectCount: ClosedRange<Int>,
        tighteningThresholdRatio: Float? = nil
    ) throws {
        print("【\(label)】共返回 \(observations.count) 个显著性 observation")
        XCTAssertFalse(observations.isEmpty, "\(label)请求不应返回空结果")

        for (index, observation) in observations.enumerated() {
            let pixelBuffer = observation.pixelBuffer
            let objects = observation.salientObjects ?? []
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            print(
                "【\(label)】第 \(index + 1) 个热力图：\(width)×\(height)，"
                    + "像素格式 \(formatPixelFormat(pixelBuffer))，"
                    + "置信度 \(format(observation.confidence))，显著对象 \(objects.count) 个"
            )
            XCTAssertGreaterThan(width, 0, "\(label)热力图宽度必须大于 0")
            XCTAssertGreaterThan(height, 0, "\(label)热力图高度必须大于 0")
            assertValidConfidence(observation.confidence, label: "\(label)第 \(index + 1) 个热力图")
            let statistics = try XCTUnwrap(
                saliencyStatistics(in: pixelBuffer),
                "\(label)无法读取浮点热力图"
            )
            XCTAssertEqual(statistics.invalidValueCount, 0, "\(label)热力图不能包含非有限数值")
            XCTAssertGreaterThan(statistics.maximum, statistics.minimum, "\(label)热力图不能是恒定值")
            XCTAssertTrue(
                expectedObjectCount.contains(objects.count),
                "\(label)显著对象数量应位于 \(expectedObjectCount)"
            )
            print(
                "【\(label)】热力值统计：最小 \(format(statistics.minimum))，"
                    + "最大 \(format(statistics.maximum))，"
                    + "平均 \(format(statistics.mean))"
            )
            if statistics.minimum < 0 || statistics.maximum > 1 {
                print(
                    "【\(label)】提示：运行时热力值略超出 Apple 文章描述的 0 到 1，"
                        + "测试保留原值，不做截断"
                )
            }
            var tightening: (rect: CGRect, ratio: Float)?
            if let tighteningThresholdRatio {
                let tightenedRect = try XCTUnwrap(
                    tightenedSaliencyRect(
                        in: pixelBuffer,
                        thresholdRatio: tighteningThresholdRatio
                    ),
                    "\(label)未生成阈值收紧框"
                )
                let tightenedArea = tightenedRect.width * tightenedRect.height
                XCTAssertLessThan(tightenedArea, 0.5, "\(label)阈值收紧框不应继续覆盖大部分截屏")
                let baselineRect = try XCTUnwrap(
                    tightenedSaliencyRect(
                        in: pixelBuffer,
                        thresholdRatio: attentionBaselineThresholdRatio
                    ),
                    "\(label)未生成 70% 基准框"
                )
                let referenceError = maxNormalizedEdgeError(
                    tightenedRect,
                    expected: attentionReferenceRect
                )
                let baselineError = maxNormalizedEdgeError(
                    baselineRect,
                    expected: attentionReferenceRect
                )
                XCTAssertLessThan(
                    referenceError,
                    baselineError,
                    "\(label)调优阈值必须比 70% 基准更接近用户参考框"
                )
                print(
                    "【\(label)】用户参考框仅用于调参：当前最大边误差 "
                        + "\(format(Float(referenceError)))，"
                        + "70% 基准误差 \(format(Float(baselineError)))"
                )
                if let largestRawArea = objects
                    .map({ $0.boundingBox.width * $0.boundingBox.height })
                    .max() {
                    XCTAssertLessThan(tightenedArea, largestRawArea, "\(label)阈值框应小于 Apple 原始框")
                    print(
                        "【\(label)】Apple 原始框最大面积占比 \(format(Float(largestRawArea)))，"
                            + "阈值框面积占比 \(format(Float(tightenedArea)))"
                    )
                }
                tightening = (tightenedRect, tighteningThresholdRatio)
                print(
                    "【\(label)】相对峰值阈值 \(format(tighteningThresholdRatio))，"
                        + "收紧边界 \(format(tightenedRect))，"
                        + "面积占比 \(format(Float(tightenedRect.width * tightenedRect.height)))"
                )
            }

            for (objectIndex, object) in objects.enumerated() {
                logAndValidate(object, index: objectIndex, label: "\(label)显著对象")
            }

            let prefix = observations.count == 1
                ? artifactPrefix
                : "\(artifactPrefix)-\(index + 1)"
            let artifacts = try writeSaliencyArtifacts(
                pixelBuffer: pixelBuffer,
                objects: objects,
                image: image,
                prefix: prefix,
                heatColor: heatColor,
                tightening: tightening
            )
            print("【\(label)】热力图已写入：\(artifacts.heatmap.path)")
            print("【\(label)】叠加图已写入：\(artifacts.overlay.path)")
            if let tightenedOverlay = artifacts.tightenedOverlay {
                print("【\(label)】阈值收紧后处理图已写入：\(tightenedOverlay.path)")
            }
        }
    }

    /// 记录矩形 observation 的置信度、边界和四角，并校验当前截屏中的有效几何。
    private func logAndValidate(_ observation: VNRectangleObservation, index: Int, label: String) {
        print(
            "【\(label)】第 \(index + 1) 个：置信度 \(format(observation.confidence))，"
                + "边界 \(format(observation.boundingBox))，"
                + "左上 \(format(observation.topLeft))，右上 \(format(observation.topRight))，"
                + "右下 \(format(observation.bottomRight))，左下 \(format(observation.bottomLeft))"
        )
        assertValidConfidence(observation.confidence, label: "\(label)第 \(index + 1) 个结果")
        assertFinite(observation.boundingBox, label: "\(label)第 \(index + 1) 个边界")
        XCTAssertTrue(
            observation.boundingBox.intersects(CGRect(x: 0, y: 0, width: 1, height: 1)),
            "\(label)第 \(index + 1) 个边界应与当前截屏相交"
        )
        assertFinite(observation.topLeft, label: "\(label)第 \(index + 1) 个左上角")
        assertFinite(observation.topRight, label: "\(label)第 \(index + 1) 个右上角")
        assertFinite(observation.bottomRight, label: "\(label)第 \(index + 1) 个右下角")
        assertFinite(observation.bottomLeft, label: "\(label)第 \(index + 1) 个左下角")
    }

    /// 置信度必须落在 Vision 约定的 0 到 1 范围内。
    private func assertValidConfidence(_ confidence: VNConfidence, label: String) {
        XCTAssertTrue(confidence.isFinite, "\(label)的置信度必须是有限数值")
        XCTAssertGreaterThanOrEqual(confidence, 0, "\(label)的置信度不能小于 0")
        XCTAssertLessThanOrEqual(confidence, 1, "\(label)的置信度不能大于 1")
    }

    /// Vision observation 的归一化矩形必须完整落在图片坐标范围内。
    private func assertNormalized(_ rect: CGRect, label: String) {
        XCTAssertTrue(
            [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite),
            "\(label)的坐标必须是有限数值"
        )
        XCTAssertGreaterThanOrEqual(rect.minX, 0, "\(label)的最小 X 不能小于 0")
        XCTAssertGreaterThanOrEqual(rect.minY, 0, "\(label)的最小 Y 不能小于 0")
        XCTAssertLessThanOrEqual(rect.maxX, 1, "\(label)的最大 X 不能大于 1")
        XCTAssertLessThanOrEqual(rect.maxY, 1, "\(label)的最大 Y 不能大于 1")
        XCTAssertGreaterThan(rect.width, 0, "\(label)的宽度必须大于 0")
        XCTAssertGreaterThan(rect.height, 0, "\(label)的高度必须大于 0")
    }

    /// 矩形四角可能略超出图片范围，但坐标必须是有限数值。
    private func assertFinite(_ point: CGPoint, label: String) {
        XCTAssertTrue(point.x.isFinite && point.y.isFinite, "\(label)必须是有限数值")
    }

    /// 矩形包围盒必须是有限且具有正面积的几何结果。
    private func assertFinite(_ rect: CGRect, label: String) {
        XCTAssertTrue(
            [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy(\.isFinite),
            "\(label)的坐标必须是有限数值"
        )
        XCTAssertGreaterThan(rect.width, 0, "\(label)的宽度必须大于 0")
        XCTAssertGreaterThan(rect.height, 0, "\(label)的高度必须大于 0")
    }

    /// 计算归一化矩形四条边中的最大误差，仅用于比较调参前后是否更接近用户参考。
    private func maxNormalizedEdgeError(_ rect: CGRect, expected: CGRect) -> CGFloat {
        max(
            abs(rect.minX - expected.minX),
            abs(rect.minY - expected.minY),
            abs(rect.maxX - expected.maxX),
            abs(rect.maxY - expected.maxY)
        )
    }

    /// 读取 Apple 显著性浮点热力图的值域和均值，便于判断结果是否可用。
    private func saliencyStatistics(
        in pixelBuffer: CVPixelBuffer
    ) -> (minimum: Float, maximum: Float, mean: Float, invalidValueCount: Int)? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_OneComponent32Float else {
            XCTFail("当前显著性后处理仅支持 OneComponent32Float 热力图")
            return nil
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            XCTFail("显著性热力图缺少像素数据")
            return nil
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let rowStride = CVPixelBufferGetBytesPerRow(pixelBuffer) / MemoryLayout<Float>.stride
        let values = baseAddress.assumingMemoryBound(to: Float.self)
        var minimum = Float.greatestFiniteMagnitude
        var maximum = -Float.greatestFiniteMagnitude
        var sum = 0.0
        var validValueCount = 0
        var invalidValueCount = 0
        for row in 0..<height {
            for column in 0..<width {
                let value = values[row * rowStride + column]
                guard value.isFinite else {
                    invalidValueCount += 1
                    continue
                }
                minimum = min(minimum, value)
                maximum = max(maximum, value)
                sum += Double(value)
                validValueCount += 1
            }
        }
        guard validValueCount > 0 else { return nil }
        return (
            minimum,
            maximum,
            Float(sum / Double(validValueCount)),
            invalidValueCount
        )
    }

    /// 以热力图峰值的相对阈值提取紧凑边界；阈值是诊断参数，不属于产品发布门禁。
    private func tightenedSaliencyRect(
        in pixelBuffer: CVPixelBuffer,
        thresholdRatio: Float
    ) -> CGRect? {
        guard thresholdRatio > 0, thresholdRatio <= 1 else {
            XCTFail("显著性阈值比例必须位于 0 到 1 之间")
            return nil
        }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_OneComponent32Float else {
            XCTFail("仅支持 OneComponent32Float 显著性热力图")
            return nil
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            XCTFail("显著性热力图缺少像素数据")
            return nil
        }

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

    /// 把显著性浮点掩码保存为伪彩色热力图，并叠加回原始截屏。
    private func writeSaliencyArtifacts(
        pixelBuffer: CVPixelBuffer,
        objects: [VNRectangleObservation],
        image: CGImage,
        prefix: String,
        heatColor: CIColor,
        tightening: (rect: CGRect, ratio: Float)? = nil
    ) throws -> (heatmap: URL, overlay: URL, tightenedOverlay: URL?) {
        let input = CIImage(cvPixelBuffer: pixelBuffer)
        let filter = try XCTUnwrap(CIFilter(name: "CIFalseColor"), "无法创建伪彩色滤镜")
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(CIColor(red: 0, green: 0, blue: 0, alpha: 1), forKey: "inputColor0")
        filter.setValue(heatColor, forKey: "inputColor1")
        let output = try XCTUnwrap(filter.outputImage, "无法生成伪彩色热力图")
        let heatmap = try XCTUnwrap(
            CIContext().createCGImage(output, from: output.extent),
            "无法把显著性热力图转换为图片"
        )
        let heatmapURL = try writePNG(heatmap, named: "\(prefix)-热力图")
        let overlayURL = try writeOverlay(image: image, named: "\(prefix)-叠加图") {
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            NSImage(cgImage: heatmap, size: bounds.size).draw(
                in: bounds,
                from: .zero,
                operation: .screen,
                fraction: 0.72
            )
            for (index, object) in objects.enumerated() {
                let rect = self.pixelRect(object.boundingBox, image: image)
                self.draw(rect: rect, color: .systemYellow, lineWidth: 6)
                self.draw(label: "\(index + 1)", at: rect.origin, color: .systemYellow)
            }
        }
        let tightenedOverlayURL = try tightening.map { tightening in
            try writeOverlay(image: image, named: "\(prefix)-阈值收紧后处理") {
                let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                NSImage(cgImage: heatmap, size: bounds.size).draw(
                    in: bounds,
                    from: .zero,
                    operation: .screen,
                    fraction: 0.72
                )
                for (index, object) in objects.enumerated() {
                    let originalRect = self.pixelRect(object.boundingBox, image: image)
                    self.draw(rect: originalRect, color: .systemYellow, lineWidth: 6)
                    self.draw(
                        label: "Apple 原始 \(index + 1)",
                        at: originalRect.origin,
                        color: .systemYellow
                    )
                }
                let tightenedRect = self.pixelRect(tightening.rect, image: image)
                self.draw(rect: tightenedRect, color: .systemGreen, lineWidth: 8)
                self.draw(
                    label: "阈值 \(Int(tightening.ratio * 100))%",
                    at: tightenedRect.origin,
                    color: .systemGreen
                )
            }
        }
        return (heatmapURL, overlayURL, tightenedOverlayURL)
    }

    /// 把矩形 observation 的真实四边形叠加到原始截屏。
    private func writeRectangleOverlay(
        _ observations: [VNRectangleObservation],
        image: CGImage,
        named name: String,
        color: NSColor
    ) throws -> URL {
        try writeOverlay(image: image, named: name) {
            for (index, observation) in observations.enumerated() {
                let path = NSBezierPath()
                path.move(to: self.pixelPoint(observation.topLeft, image: image))
                path.line(to: self.pixelPoint(observation.topRight, image: image))
                path.line(to: self.pixelPoint(observation.bottomRight, image: image))
                path.line(to: self.pixelPoint(observation.bottomLeft, image: image))
                path.close()
                color.setStroke()
                path.lineWidth = 8
                path.stroke()
                self.draw(
                    label: "\(index + 1)",
                    at: self.pixelPoint(observation.topLeft, image: image),
                    color: color
                )
            }
        }
    }

    /// 在原始截屏上绘制 API 返回结果，并保存为 PNG 中间产物。
    private func writeOverlay(
        image: CGImage,
        named name: String,
        drawing: () -> Void
    ) throws -> URL {
        let size = NSSize(width: image.width, height: image.height)
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: image.width,
                pixelsHigh: image.height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ),
            "无法创建原始像素尺寸的标注图"
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSImage(cgImage: image, size: size).draw(in: CGRect(origin: .zero, size: size))
        drawing()
        NSGraphicsContext.restoreGraphicsState()

        let png = try XCTUnwrap(
            bitmap.representation(using: .png, properties: [:]),
            "无法生成标注图 PNG 数据"
        )
        let url = try artifactURL(named: name)
        try png.write(to: url, options: .atomic)
        return url
    }

    /// 保存 Vision 返回的像素缓冲区渲染图。
    private func writePNG(_ image: CGImage, named name: String) throws -> URL {
        let bitmap = NSBitmapImageRep(cgImage: image)
        let png = try XCTUnwrap(
            bitmap.representation(using: .png, properties: [:]),
            "无法生成中间产物 PNG 数据"
        )
        let url = try artifactURL(named: name)
        try png.write(to: url, options: .atomic)
        return url
    }

    /// 所有中间产物写入固定临时目录，重复运行会更新同名结果。
    private func artifactURL(named name: String) throws -> URL {
        let directory = URL(
            fileURLWithPath: "/tmp/MeactShotNote-Vision-API-Tests",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory.appendingPathComponent("\(name).png")
    }

    /// 绘制一个 observation 边界。
    private func draw(rect: CGRect, color: NSColor, lineWidth: CGFloat) {
        color.setStroke()
        let path = NSBezierPath(rect: rect)
        path.lineWidth = lineWidth
        path.stroke()
    }

    /// 绘制与日志序号对应的短标签。
    private func draw(label: String, at point: CGPoint, color: NSColor) {
        label.draw(
            at: CGPoint(x: point.x + 6, y: point.y + 6),
            withAttributes: [
                .font: NSFont.boldSystemFont(ofSize: 28),
                .foregroundColor: color,
                .backgroundColor: NSColor.black.withAlphaComponent(0.72),
            ]
        )
    }

    /// 把 Vision 左下原点归一化矩形映射到截屏像素坐标。
    private func pixelRect(_ rect: CGRect, image: CGImage) -> CGRect {
        CGRect(
            x: rect.minX * CGFloat(image.width),
            y: rect.minY * CGFloat(image.height),
            width: rect.width * CGFloat(image.width),
            height: rect.height * CGFloat(image.height)
        )
    }

    /// 把 Vision 左下原点归一化点映射到截屏像素坐标。
    private func pixelPoint(_ point: CGPoint, image: CGImage) -> CGPoint {
        CGPoint(
            x: point.x * CGFloat(image.width),
            y: point.y * CGFloat(image.height)
        )
    }

    private func formatPixelFormat(_ pixelBuffer: CVPixelBuffer) -> String {
        String(format: "0x%08X", CVPixelBufferGetPixelFormatType(pixelBuffer))
    }

    private func format(_ confidence: VNConfidence) -> String {
        String(format: "%.4f", confidence)
    }

    private func format(_ rect: CGRect) -> String {
        String(
            format: "(x: %.4f, y: %.4f, 宽: %.4f, 高: %.4f)",
            rect.origin.x,
            rect.origin.y,
            rect.width,
            rect.height
        )
    }

    private func format(_ point: CGPoint) -> String {
        String(format: "(x: %.4f, y: %.4f)", point.x, point.y)
    }
}
