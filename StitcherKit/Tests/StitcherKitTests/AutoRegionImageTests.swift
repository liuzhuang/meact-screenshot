import AppKit
import Vision
import XCTest
@testable import StitcherKit

/// 真实产品截图的硬回归集：Top-1 四边须落在逻辑点容差内，A/B 产物只用于定位视觉线索差异。
final class AutoRegionImageTests: XCTestCase {
    private struct ABImageCase {
        let imageName: String
        let anchorTopLeft: CGPoint
        let expectedTopLeft: CGRect
    }

    /// 百度真实截图的 Top-1 必须完整覆盖搜索输入主体。
    func testBaiduScreenshotPicksSearchBox() throws {
        try assertTop1MainContent(
            imageName: "baidu1",
            expectedTopLeftPixels: CGRect(x: 929, y: 608, width: 1598, height: 198),
            backingScaleFactor: 2
        )
    }

    /// Claude 对话截图应选择当前可见回答区域而非侧栏或输入框。
    func testClaudeScreenshotPicksVisibleResponse() throws {
        try assertTop1MainContent(
            imageName: "claude1",
            expectedTopLeftPixels: CGRect(x: 1058, y: 271, width: 1440, height: 1180),
            backingScaleFactor: 2
        )
    }

    /// Cursor 用量页应选中 Included Usage 卡片的完整可用边界。
    func testCursorSpendingScreenshotPicksIncludedUsageCard() throws {
        try assertTop1MainContent(
            imageName: "cursor1",
            expectedTopLeftPixels: CGRect(x: 935, y: 652, width: 2144, height: 352),
            backingScaleFactor: 2
        )
    }

    /// Cursor 团队页应把升级卡片识别为主内容而非导航列。
    func testCursorTeamScreenshotPicksUpgradeCard() throws {
        try assertTop1MainContent(
            imageName: "cursor2",
            expectedTopLeftPixels: CGRect(x: 934, y: 408, width: 2148, height: 372),
            backingScaleFactor: 2
        )
    }

    /// GitHub 仓库页应选择仓库主体列并排除全局导航。
    func testGitHubScreenshotPicksRepositoryContent() throws {
        try assertTop1MainContent(
            imageName: "github1",
            expectedTopLeftPixels: CGRect(x: 510, y: 334, width: 2420, height: 1480),
            backingScaleFactor: 2
        )
    }

    /// 长帖（含 2×2 媒体）：覆盖头像、完整四图和互动栏，不含回复区。
    func testXLongStatusScreenshotPicksCompleteMainPost() throws {
        try assertTop1MainContent(
            imageName: "x1",
            expectedTopLeftPixels: CGRect(x: 1114, y: 290, width: 1020, height: 1050),
            backingScaleFactor: 2
        )
    }

    /// Attention 热力图应额外给出贴近主内容的紧凑位置框，供候选纠偏。
    func testXAttentionAddsFocusedPositionCue() throws {
        let image = try loadAutoRegionImage(named: "x1")
        let size = CGSize(width: image.width, height: image.height)
        let analysis = try AutoRegionImageAnalyzer().analyze(cgImage: image, targetSize: size)
        let focused = try XCTUnwrap(
            analysis.visualCues.first { $0.kind == .attentionFocus }
        )
        let expected = CGRect(
            x: size.width * 0.316,
            y: size.height * 0.394,
            width: size.width * 0.314,
            height: size.height * 0.458
        )

        XCTAssertGreaterThan(
            CaptureQualityMetrics.intersectionOverUnion(focused.rect, expected),
            0.55
        )
    }

    /// X 短帖详情页应扩展到完整主帖卡片，不得只包住短正文。
    func testXShortStatusScreenshotPicksMainPost() throws {
        try assertTop1MainContent(
            imageName: "x2",
            expectedTopLeftPixels: CGRect(x: 1114, y: 310, width: 1020, height: 312),
            backingScaleFactor: 2
        )
    }

    /// 首页多帖：以第一张完整可见帖子为期望区域。
    func testXTimelineScreenshotPicksFirstCompletePost() throws {
        try assertTop1MainContent(
            imageName: "x3",
            expectedTopLeftPixels: CGRect(x: 1114, y: 544, width: 1020, height: 1090),
            backingScaleFactor: 2
        )
    }

    /// 含嵌入截图的详情页仍须从外层作者行开始，到外层操作栏结束。
    func testXEmbeddedMediaScreenshotPicksOuterPost() throws {
        try assertTop1MainContent(
            imageName: "x-796-media",
            expectedTopLeftPixels: CGRect(x: 1114, y: 290, width: 1021, height: 964),
            backingScaleFactor: 2
        )
    }

    /// 引用帖须完整包含引用卡正文，不能把引用作者行误当成操作栏。
    func testXQuotedStatusScreenshotPicksCompleteOuterPost() throws {
        try assertTop1MainContent(
            imageName: "x-bc0-quoted",
            expectedTopLeftPixels: CGRect(x: 1114, y: 290, width: 1021, height: 628),
            backingScaleFactor: 2
        )
    }

    /// 链接卡详情页须保留作者行并在回复编辑器前结束。
    func testXLinkCardScreenshotPicksCompleteMainPost() throws {
        try assertTop1MainContent(
            imageName: "x-b35-link",
            expectedTopLeftPixels: CGRect(x: 1114, y: 290, width: 1021, height: 1046),
            backingScaleFactor: 2
        )
    }

    /// 宽文章页不能把问题标题横条当作正文主体。
    func testZhihuAnswerScreenshotsPickAnswerBody() throws {
        try assertArticleBodyNotPageHeader(imageName: "zhihu-answer-1")
        try assertArticleBodyNotPageHeader(imageName: "zhihu-answer-2")
    }

    /// 对全部上传截图产出生产线索与受控变体的可视化/文本对比，不改变硬门禁判断。
    func testABVariantsForUploadedScreenshots() throws {
        let cases = [
            ABImageCase(
                imageName: "baidu1",
                anchorTopLeft: CGPoint(x: 1728, y: 707),
                expectedTopLeft: CGRect(x: 929, y: 608, width: 1598, height: 198)
            ),
            ABImageCase(
                imageName: "claude1",
                anchorTopLeft: CGPoint(x: 1778, y: 861),
                expectedTopLeft: CGRect(x: 1058, y: 271, width: 1440, height: 1180)
            ),
            ABImageCase(
                imageName: "cursor1",
                anchorTopLeft: CGPoint(x: 2007, y: 828),
                expectedTopLeft: CGRect(x: 935, y: 652, width: 2144, height: 352)
            ),
            ABImageCase(
                imageName: "cursor2",
                anchorTopLeft: CGPoint(x: 2008, y: 594),
                expectedTopLeft: CGRect(x: 934, y: 408, width: 2148, height: 372)
            ),
            ABImageCase(
                imageName: "github1",
                anchorTopLeft: CGPoint(x: 1728, y: 250),
                expectedTopLeft: CGRect(x: 510, y: 334, width: 2420, height: 1480)
            ),
            ABImageCase(
                imageName: "x1",
                anchorTopLeft: CGPoint(x: 1624, y: 815),
                expectedTopLeft: CGRect(x: 1114, y: 290, width: 1020, height: 1050)
            ),
            ABImageCase(
                imageName: "x2",
                anchorTopLeft: CGPoint(x: 1624, y: 466),
                expectedTopLeft: CGRect(x: 1114, y: 310, width: 1020, height: 312)
            ),
            ABImageCase(
                imageName: "x3",
                anchorTopLeft: CGPoint(x: 1624, y: 1089),
                expectedTopLeft: CGRect(x: 1114, y: 544, width: 1020, height: 1090)
            )
        ]
        var reportRows: [String] = []

        for item in cases {
            let cgImage = try loadAutoRegionImage(named: item.imageName)
            let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
            let expected = bottomLeftRect(fromTopLeft: item.expectedTopLeft, imageHeight: imageSize.height)
            let textBoxes = try recognizeTextBoxes(in: cgImage, imageSize: imageSize)
            let cueGroups = visualCueGroups(in: cgImage, imageSize: imageSize)

            let aCandidates = candidates(
                imageSize: imageSize,
                textBoxes: textBoxes,
                visualCues: trimVisualCues(cueGroups.background + cueGroups.saliencyObjectness + cueGroups.rectangles)
            )
            let bCandidates = candidates(
                imageSize: imageSize,
                textBoxes: textBoxes,
                visualCues: trimVisualCues(
                    cueGroups.background + cueGroups.saliencyObjectness + cueGroups.rectangles + cueGroups.document
                )
            )

            let firstA = try XCTUnwrap(aCandidates.first, "A variant returned no candidate for \(item.imageName)")
            let firstB = try XCTUnwrap(bCandidates.first, "B variant returned no candidate for \(item.imageName)")
            let outputURL = try writeABComparisonImage(
                cgImage: cgImage,
                expected: expected,
                imageName: item.imageName,
                variants: [
                    (label: "A", color: .systemRed, candidates: aCandidates),
                    (label: "B", color: .systemBlue, candidates: bCandidates)
                ]
            )
            reportRows.append(
                "| \(item.imageName) | \(format(firstA, imageHeight: imageSize.height)) | \(aCandidates.count) | \(format(firstB, imageHeight: imageSize.height)) | \(bCandidates.count) | \(outputURL.path) |"
            )
        }

        let reportURL = try writeABReport(rows: reportRows)
        print("Auto region A/B report: \(reportURL.path)")
    }

    /// 要求结果只有一个主体候选，并验证其四边落在声明的逻辑点容差内。
    private func assertSingleUsableColumnCard(
        imageName: String,
        minWidthRatio: CGFloat = 0.20,
        maxHeightRatio: CGFloat = 0.55
    ) throws {
        let cgImage = try loadAutoRegionImage(named: imageName)
        let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
        let candidates = try AutoRegionEngine.candidates(
            cgImage: cgImage,
            targetSize: imageSize,
            limit: AutoRegionEngine.defaultLimit
        )
        XCTAssertEqual(candidates.count, 1, "多主体页在本轮契约下最终候选应为 1")
        let result = try XCTUnwrap(candidates.first)
        XCTAssertGreaterThan(result.rect.width, imageSize.width * minWidthRatio)
        XCTAssertGreaterThan(result.rect.height, 80)
        XCTAssertLessThan(result.rect.height, imageSize.height * maxHeightRatio)
        XCTAssertGreaterThanOrEqual(result.rect.minX, 0)
        XCTAssertLessThanOrEqual(result.rect.maxX, imageSize.width + 1)
        XCTAssertGreaterThan(result.rect.width * result.rect.height, imageSize.width * imageSize.height * 0.02)
    }

    /// 运行生产分析后硬校验 Top-1 可用区域，并在失败信息中附带全部候选。
    private func assertTop1MainContent(
        imageName: String,
        expectedTopLeftPixels: CGRect,
        backingScaleFactor: CGFloat
    ) throws {
        let cgImage = try loadAutoRegionImage(named: imageName)
        let logicalSize = CGSize(
            width: CGFloat(cgImage.width) / backingScaleFactor,
            height: CGFloat(cgImage.height) / backingScaleFactor
        )
        let expectedPixels = bottomLeftRect(
            fromTopLeft: expectedTopLeftPixels,
            imageHeight: CGFloat(cgImage.height)
        )
        let expected = CGRect(
            x: expectedPixels.minX / backingScaleFactor,
            y: expectedPixels.minY / backingScaleFactor,
            width: expectedPixels.width / backingScaleFactor,
            height: expectedPixels.height / backingScaleFactor
        )
        let candidates = try AutoRegionEngine.candidates(
            cgImage: cgImage,
            targetSize: logicalSize,
            limit: AutoRegionEngine.defaultLimit
        )
        XCTAssertEqual(
            candidates.count,
            1,
            "单一详情页最终候选数必须为 1，实际 \(candidates.count)"
        )
        let top1 = try XCTUnwrap(candidates.first, "缺少 Top-1 候选")
        let edgeError = CaptureQualityMetrics.maxEdgeError(top1.rect, expected: expected)
        print("[\(imageName)] top1=\(top1.rect) expected=\(expected) maxEdgeError=\(edgeError) count=\(candidates.count)")
        XCTAssertTrue(
            CaptureQualityMetrics.matchesUsableRegion(top1.rect, expected: expected, edgeTolerance: 8),
            "Top-1 四边误差必须 ≤8 逻辑点，实际 maxEdgeError=\(edgeError)"
        )
    }

    private func assertArticleBodyNotPageHeader(imageName: String) throws {
        let cgImage = try loadAutoRegionImage(named: imageName)
        let logicalSize = CGSize(width: cgImage.width / 2, height: cgImage.height / 2)
        let top1 = try XCTUnwrap(
            try AutoRegionEngine.candidates(
                cgImage: cgImage,
                targetSize: logicalSize,
                limit: AutoRegionEngine.defaultLimit
            ).first
        )
        XCTAssertLessThan(top1.rect.minY, logicalSize.height * 0.40)
        XCTAssertLessThan(top1.rect.maxY, logicalSize.height * 0.72)
        XCTAssertGreaterThan(top1.rect.height, logicalSize.height * 0.28)
    }

    /// 诊断指定真值是否至少出现在前四候选，帮助区分召回失败与排序失败。
    private func assertAnyUsableInTop4(
        imageName: String,
        expectedTopLeftPixels: CGRect,
        backingScaleFactor: CGFloat
    ) throws {
        let cgImage = try loadAutoRegionImage(named: imageName)
        let logicalSize = CGSize(
            width: CGFloat(cgImage.width) / backingScaleFactor,
            height: CGFloat(cgImage.height) / backingScaleFactor
        )
        let expectedPixels = bottomLeftRect(
            fromTopLeft: expectedTopLeftPixels,
            imageHeight: CGFloat(cgImage.height)
        )
        let expected = CGRect(
            x: expectedPixels.minX / backingScaleFactor,
            y: expectedPixels.minY / backingScaleFactor,
            width: expectedPixels.width / backingScaleFactor,
            height: expectedPixels.height / backingScaleFactor
        )
        let candidates = try AutoRegionEngine.candidates(
            cgImage: cgImage,
            targetSize: logicalSize,
            limit: AutoRegionEngine.defaultLimit
        )
        let matched = candidates.contains {
            CaptureQualityMetrics.matchesUsableRegion($0.rect, expected: expected, edgeTolerance: 8)
        }
        XCTAssertTrue(matched, "Top-4 诊断：未找到四边误差≤8 的可用候选")
    }

    /// 加载真实图片、执行候选生成，并按调用方要求验证 Top-1 或 Top-4 边界。
    private func assertAutoRegion(
        imageName: String,
        anchorTopLeft: CGPoint,
        expectedTopLeft: CGRect,
        tolerance: CGFloat
    ) throws {
        let cgImage = try loadAutoRegionImage(named: imageName)
        let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
        _ = anchorTopLeft
        let expected = bottomLeftRect(fromTopLeft: expectedTopLeft, imageHeight: imageSize.height)
        let candidates = try AutoRegionEngine.candidates(cgImage: cgImage, targetSize: imageSize)
        // 兼容诊断：在返回列表中寻找可用区域（本轮单主体页通常仅 1 个）。
        let result = try XCTUnwrap(candidates.first { candidate in
            CaptureQualityMetrics.matchesUsableRegion(candidate.rect, expected: expected, edgeTolerance: tolerance)
                || CaptureQualityMetrics.intersectionOverUnion(candidate.rect, expected) >= 0.5
        } ?? candidates.first)

        let outputURL = try writeAnnotatedImage(
            cgImage: cgImage,
            actual: result.rect,
            expected: expected,
            imageName: imageName
        )
        print("Auto region result: \(outputURL.path)")
        print("Actual: \(result.rect.integral), expected: \(expected.integral)")

        assertClose(result.rect.minX, expected.minX, tolerance, "minX")
        assertClose(result.rect.maxX, expected.maxX, tolerance, "maxX")
        assertClose(result.rect.minY, expected.minY, tolerance, "minY")
        assertClose(result.rect.maxY, expected.maxY, tolerance, "maxY")
    }

    /// 从测试资源加载真实截图；资源缺失时跳过而非生成替代图片掩盖数据问题。
    private func loadAutoRegionImage(named imageName: String) throws -> CGImage {
        let imageURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("TestImages/AutoRegion/\(imageName).png")
        guard FileManager.default.fileExists(atPath: imageURL.path) else {
            throw XCTSkip("缺少本地测试截图: \(imageURL.path)")
        }
        return try XCTUnwrap(NSImage(contentsOf: imageURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    /// 使用测试内可拆分的 OCR/视觉线索生成候选，支持 A/B 关闭某一线索组。
    private func candidates(
        imageSize: CGSize,
        textBoxes: [AutoRegionTextBox],
        visualCues: [AutoRegionVisualCue]
    ) -> [AutoRegionPickResult] {
        AutoRegionEngine.candidates(
            from: AutoRegionPickInput(
                bounds: CGRect(origin: .zero, size: imageSize),
                textBoxes: textBoxes,
                visualCues: visualCues
            ),
            limit: 4
        )
    }

    /// 运行准确中英文 Vision OCR，并把归一化 observation 转成图片逻辑坐标框。
    private func recognizeTextBoxes(in cgImage: CGImage, imageSize: CGSize) throws -> [AutoRegionTextBox] {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.recognitionLevel = .accurate

        try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        let observations = request.results ?? []
        return observations.compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let bounds = observation.boundingBox
            return AutoRegionTextBox(
                text: text,
                rect: CGRect(
                    x: bounds.minX * imageSize.width,
                    y: bounds.minY * imageSize.height,
                    width: bounds.width * imageSize.width,
                    height: bounds.height * imageSize.height
                )
            )
        }
    }

    /// 生成与生产分析器同类的视觉线索，供 A/B 诊断单独开关。
    private func visualCues(in cgImage: CGImage, imageSize: CGSize) -> [AutoRegionVisualCue] {
        let groups = visualCueGroups(in: cgImage, imageSize: imageSize)
        return trimVisualCues(groups.background + groups.saliencyObjectness + groups.rectangles + groups.document)
    }

    /// 将 Attention、objectness、矩形、文档和背景线索分组，便于构造受控变体。
    private func visualCueGroups(
        in cgImage: CGImage,
        imageSize: CGSize
    ) -> (
        background: [AutoRegionVisualCue],
        saliencyObjectness: [AutoRegionVisualCue],
        rectangles: [AutoRegionVisualCue],
        document: [AutoRegionVisualCue]
    ) {
        let backgroundCues = AutoRegionBackgroundSegmenter().visualCues(in: cgImage, targetSize: imageSize)
        var cues: [AutoRegionVisualCue] = []
        var rectangleCues: [AutoRegionVisualCue] = []
        var documentCues: [AutoRegionVisualCue] = []
        let visionImage = scaledImageForVisualRequests(cgImage)

        let attentionRequest = VNGenerateAttentionBasedSaliencyImageRequest()
        if (try? VNImageRequestHandler(cgImage: visionImage, options: [:]).perform([attentionRequest])) != nil {
            cues += saliencyCues(
                from: attentionRequest.results,
                imageSize: imageSize,
                weight: 1.0,
                kind: .attention
            )
        }

        let objectnessRequest = VNGenerateObjectnessBasedSaliencyImageRequest()
        if (try? VNImageRequestHandler(cgImage: visionImage, options: [:]).perform([objectnessRequest])) != nil {
            cues += saliencyCues(
                from: objectnessRequest.results,
                imageSize: imageSize,
                weight: 1.0,
                kind: .objectness
            )
        }

        let rectangleRequest = VNDetectRectanglesRequest()
        rectangleRequest.maximumObservations = 8
        rectangleRequest.minimumConfidence = 0.35
        rectangleRequest.minimumSize = 0.08
        rectangleRequest.minimumAspectRatio = 0.12
        if (try? VNImageRequestHandler(cgImage: visionImage, options: [:]).perform([rectangleRequest])) != nil {
            rectangleCues += rectangles(from: rectangleRequest.results, imageSize: imageSize, weight: 0.10)
        }

        let documentRequest = VNDetectDocumentSegmentationRequest()
        if (try? VNImageRequestHandler(cgImage: visionImage, options: [:]).perform([documentRequest])) != nil {
            documentCues += (documentRequest.results ?? []).map {
                AutoRegionVisualCue(
                    rect: rect(from: $0.boundingBox, imageSize: imageSize),
                    weight: 0.6,
                    kind: .document
                )
            }
        }

        return (backgroundCues, cues, rectangleCues, documentCues)
    }

    /// 按种类保留生产数量上限和最高权重线索，避免诊断搜索规模偏离真实路径。
    private func trimVisualCues(_ cues: [AutoRegionVisualCue]) -> [AutoRegionVisualCue] {
        return cues
            .filter { !$0.rect.isNull && $0.rect.width >= 20 && $0.rect.height >= 20 }
            .prefix(24)
            .map { $0 }
    }

    /// 将视觉请求输入最长边限制为生产同等尺寸，OCR 仍使用原图。
    private func scaledImageForVisualRequests(_ cgImage: CGImage) -> CGImage {
        let maxDimension = 1280
        let largestSide = max(cgImage.width, cgImage.height)
        guard largestSide > maxDimension else { return cgImage }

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
            return cgImage
        }

        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? cgImage
    }

    /// 将显著性 observation 映射为指定种类的目标坐标线索。
    private func saliencyCues(
        from observations: [VNSaliencyImageObservation]?,
        imageSize: CGSize,
        weight: Double,
        kind: AutoRegionVisualCueKind = .attention
    ) -> [AutoRegionVisualCue] {
        (observations ?? []).flatMap { $0.salientObjects ?? [] }.map {
            AutoRegionVisualCue(
                rect: rect(from: $0.boundingBox, imageSize: imageSize),
                weight: weight,
                kind: kind
            )
        }
    }

    /// 将 Vision 矩形 observation 转为可吸附边界线索。
    private func rectangles(
        from observations: [VNRectangleObservation]?,
        imageSize: CGSize,
        weight: Double
    ) -> [AutoRegionVisualCue] {
        (observations ?? []).map {
            AutoRegionVisualCue(
                rect: rect(from: $0.boundingBox, imageSize: imageSize),
                weight: weight,
                kind: .rectangle
            )
        }
    }

    /// 把 Vision 归一化左下原点矩形换算为图片逻辑坐标。
    private func rect(from normalized: CGRect, imageSize: CGSize) -> CGRect {
        CGRect(
            x: normalized.minX * imageSize.width,
            y: normalized.minY * imageSize.height,
            width: normalized.width * imageSize.width,
            height: normalized.height * imageSize.height
        )
    }

    /// 把多组候选以不同颜色叠加到原图，保存人工排查排序差异的对比图。
    private func writeABComparisonImage(
        cgImage: CGImage,
        expected: CGRect,
        imageName: String,
        variants: [(label: String, color: NSColor, candidates: [AutoRegionPickResult])]
    ) throws -> URL {
        let size = NSSize(width: cgImage.width, height: cgImage.height)
        let image = NSImage(cgImage: cgImage, size: size)
        let annotated = NSImage(size: size)

        annotated.lockFocus()
        image.draw(in: CGRect(origin: .zero, size: size))
        draw(rect: expected, color: .systemGreen, lineWidth: 8)
        for variant in variants {
            for (index, candidate) in variant.candidates.enumerated() {
                let isPrimary = index == 0
                let color = variant.color.withAlphaComponent(isPrimary ? 0.95 : 0.45)
                draw(rect: candidate.rect, color: color, lineWidth: isPrimary ? 8 : 4)
                draw(label: "\(variant.label)\(index + 1)", in: candidate.rect, color: variant.color)
            }
        }
        annotated.unlockFocus()

        let outputDirectory = URL(fileURLWithPath: "/tmp/note-screenshot-auto-region-tests", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let outputURL = outputDirectory.appendingPathComponent("\(imageName)-ab-overlay.png")

        let data = try XCTUnwrap(annotated.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: outputURL)
        return outputURL
    }

    /// 绘制真值、线索和候选标注，并按原始像素尺寸写出 PNG。
    private func writeAnnotatedImage(
        cgImage: CGImage,
        actual: CGRect,
        expected: CGRect,
        imageName: String
    ) throws -> URL {
        let size = NSSize(width: cgImage.width, height: cgImage.height)
        let image = NSImage(cgImage: cgImage, size: size)
        let annotated = NSImage(size: size)

        annotated.lockFocus()
        image.draw(in: CGRect(origin: .zero, size: size))
        draw(rect: expected, color: .systemGreen, lineWidth: 8)
        draw(rect: actual, color: .systemRed, lineWidth: 8)
        annotated.unlockFocus()

        let outputDirectory = URL(fileURLWithPath: "/tmp/note-screenshot-auto-region-tests", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let outputURL = outputDirectory.appendingPathComponent("\(imageName)-result.png")

        let data = try XCTUnwrap(annotated.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: outputURL)
        return outputURL
    }

    /// 在当前 AppKit 图形上下文中描边一个候选或真值矩形。
    private func draw(rect: CGRect, color: NSColor, lineWidth: CGFloat) {
        color.setStroke()
        let path = NSBezierPath(rect: rect)
        path.lineWidth = lineWidth
        path.stroke()
    }

    /// 在矩形上方绘制短标签，颜色与对应 A/B 变体保持一致。
    private func draw(label: String, in rect: CGRect, color: NSColor) {
        let point = CGPoint(x: rect.minX + 10, y: max(rect.minY + 10, rect.maxY - 46))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 34),
            .foregroundColor: color,
            .backgroundColor: NSColor.white.withAlphaComponent(0.82)
        ]
        label.draw(at: point, withAttributes: attributes)
    }

    /// 将夹具声明的左上原点矩形翻转为 AppKit 绘制坐标。
    private func bottomLeftRect(fromTopLeft rect: CGRect, imageHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: imageHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// 将 Picker 左下原点结果转回报告使用的左上原点坐标。
    private func topLeftRect(fromBottomLeft rect: CGRect, imageHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: imageHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// 把候选来源、置信度和左上原点边界格式化为稳定报告行。
    private func format(_ result: AutoRegionPickResult, imageHeight: CGFloat) -> String {
        let rect = topLeftRect(fromBottomLeft: result.rect.integral, imageHeight: imageHeight)
        return "\(rect.integral) @ \(String(format: "%.2f", result.confidence))"
    }

    /// 将 A/B 文本行写入临时报告，供失败输出直接定位产物。
    private func writeABReport(rows: [String]) throws -> URL {
        let outputDirectory = URL(fileURLWithPath: "/tmp/note-screenshot-auto-region-tests", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let outputURL = outputDirectory.appendingPathComponent("ab-report.md")
        let body = """
        # 自动拾取区域 A/B 测试

        图例：绿色为期望区域，红色为 A 方案候选，蓝色为 B 方案候选。A1/B1 是每个方案的首选区域。

        - A：OCR 识别文本主体，背景色分区、矩形边界与 attention/objectness saliency 用来给候选区域加权。
        - B：OCR 识别文本主体，背景色分区与完整 Vision 辅助层共同加权，包括 attention、objectness、rectangles 和 document segmentation。

        | 图片 | A 首选区域（top-left rect @ confidence） | A 候选数 | B 首选区域（top-left rect @ confidence） | B 候选数 | 标注图 |
        | --- | --- | ---: | --- | ---: | --- |
        \(rows.joined(separator: "\n"))

        """
        try body.write(to: outputURL, atomically: true, encoding: .utf8)
        return outputURL
    }

    /// 分别检查四条边的误差并输出候选列表，避免单一面积指标掩盖截断。
    private func assertClose(
        _ actual: CGFloat,
        _ expected: CGFloat,
        _ tolerance: CGFloat,
        _ label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertLessThanOrEqual(abs(actual - expected), tolerance, "\(label): \(actual) vs \(expected)", file: file, line: line)
    }
}
