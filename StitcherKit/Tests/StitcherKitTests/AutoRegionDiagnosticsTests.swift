import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import StitcherKit

final class AutoRegionDiagnosticsTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("auto-region-diag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testSessionDirectoryNamesDoNotCollideWithinSameSecond() throws {
        let now = Date()
        let first = try AutoRegionDiagnosticsSession(
            runID: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
            startedAt: now,
            baseDirectory: tempRoot
        )
        let second = try AutoRegionDiagnosticsSession(
            runID: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
            startedAt: now,
            baseDirectory: tempRoot
        )
        XCTAssertNotEqual(first.directory.path, second.directory.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.directory.path))
    }

    func testSummaryRoundTripEncoding() throws {
        var summary = AutoRegionRunSummary(
            runID: "RID",
            startedAt: AutoRegionDiagnosticsFormatting.iso8601LocalTimestamp()
        )
        summary.analysisOutcome = .candidatesProduced
        summary.interactionOutcome = .candidateKeyboardConfirmed
        summary.input.sourceBundleIdentifier = "com.apple.Safari"
        summary.picker.selectedPath = .anchorBand

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(summary)
        let decoded = try JSONDecoder().decode(AutoRegionRunSummary.self, from: data)
        XCTAssertEqual(decoded, summary)

        let json = String(data: data, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("\"text\""))
        XCTAssertFalse(json.lowercased().contains("http"))
        XCTAssertFalse(json.contains("windowTitle"))
    }

    func testAnalysisDiagnosticsDecodesLegacyJSONWithoutVisualCues() throws {
        let encoded = try JSONEncoder().encode(AutoRegionAnalysisDiagnostics())
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "visualCues")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(AutoRegionAnalysisDiagnostics.self, from: legacyData)

        XCTAssertNil(decoded.visualCues)
    }

    func testEventSequenceStrictlyIncreases() throws {
        let session = try AutoRegionDiagnosticsSession(baseDirectory: tempRoot)
        // init 已写入 runStarted（sequence=1）
        let e1 = session.appendEvent("ocrCompleted", message: "OCR 完成", sourceFile: "AutoRegionImageAnalyzer.swift")
        let e2 = session.appendEvent("pickerCompleted", message: "候选计算完成，共生成 1 个候选", sourceFile: "AutoRegionPicker.swift")
        let e3 = session.appendEvent("candidatesPresented", message: "已展示候选", sourceFile: "CaptureWindowController.swift")
        XCTAssertEqual(e1.sequence, 2)
        XCTAssertEqual(e2.sequence, 3)
        XCTAssertEqual(e3.sequence, 4)
        XCTAssertTrue(e1.sourceFile.hasSuffix(".swift"))
        XCTAssertFalse(e2.message.isEmpty)
        XCTAssertTrue(e3.timestamp.contains("T"))
    }

    func testPruneKeepsTenAndCurrentSession() throws {
        var sessions: [AutoRegionDiagnosticsSession] = []
        for i in 0..<11 {
            let session = try AutoRegionDiagnosticsSession(
                runID: UUID().uuidString,
                startedAt: Date().addingTimeInterval(TimeInterval(i)),
                baseDirectory: tempRoot
            )
            sessions.append(session)
            // Ensure distinct mtimes for prune ordering.
            Thread.sleep(forTimeInterval: 0.02)
            try writeMinimalSummary(for: session)
        }
        try AutoRegionDiagnosticsSession.pruneRecent(
            keeping: sessions.last?.directory,
            baseDirectory: tempRoot
        )
        let remaining = try FileManager.default.contentsOfDirectory(
            at: tempRoot.appendingPathComponent("recent"),
            includingPropertiesForKeys: nil
        ).filter(\.hasDirectoryPath)
        XCTAssertEqual(remaining.count, 10)
        XCTAssertTrue(remaining.contains(where: { $0.lastPathComponent == sessions.last?.directory.lastPathComponent }))
    }

    func testHTMLEscapesSpecialCharactersAndRendersReport() throws {
        var summary = AutoRegionRunSummary(
            runID: "ABCD-1234",
            startedAt: "2026-07-27T15:30:12.345+08:00"
        )
        summary.finishedAt = "2026-07-27T15:30:13.000+08:00"
        summary.durationMs = 655
        summary.analysisOutcome = .candidatesProduced
        summary.interactionOutcome = .candidatePointerConfirmed
        summary.artifacts.analysisInput = "00-analysis-input.png"

        let events = """
        {"runID":"ABCD-1234","sequence":1,"timestamp":"2026-07-27T15:30:12.345+08:00","elapsedMs":0,"sourceFile":"AutoRegionPicker.swift","event":"pickerCompleted","message":"候选 <完成> & \\"完成\\""}
        """
        let html = AutoRegionDiagnosticsSession.renderReportHTML(summary: summary, eventsJSONL: events)
        XCTAssertTrue(html.contains("runID"))
        XCTAssertTrue(html.contains("00-analysis-input.png"))
        XCTAssertTrue(html.contains("&lt;完成&gt;"))
        XCTAssertTrue(html.contains("&amp;"))
        XCTAssertFalse(html.contains("<script"))
        XCTAssertTrue(html.contains("href=\"summary.json\""))
        XCTAssertTrue(html.contains("name=\"diag-tab\""), "详情页应使用纯 CSS TAB")
        XCTAssertTrue(html.contains("for=\"tab-artifacts\""))
        XCTAssertTrue(html.contains("id=\"panel-timeline\""))

        let index = AutoRegionDiagnosticsSession.renderIndexHTML(items: [])
        XCTAssertTrue(index.contains("自动拾取诊断"))
        XCTAssertTrue(index.contains("暂无会话"))
    }

    func testHTMLRendersChinesePickerStageSummary() {
        var summary = AutoRegionRunSummary(runID: "RID", startedAt: "2026-07-28T09:00:00.000+08:00")
        summary.picker.entryRejectReason = "insufficientTextAndNoDocumentCue"
        summary.picker.proposalStages = [
            AutoRegionProposalStageDiag(
                proposalID: "P001",
                stage: "eligible",
                rect: nil,
                confidence: 0.8,
                rankingScore: nil,
                status: "dropped",
                reason: "ineligible",
                replacedBy: nil
            )
        ]

        let html = AutoRegionDiagnosticsSession.renderReportHTML(summary: summary, eventsJSONL: "")

        XCTAssertTrue(html.contains("资格过滤"))
        XCTAssertTrue(html.contains("丢弃"))
        XCTAssertTrue(html.contains("不满足候选资格"))
        XCTAssertTrue(html.contains("文本框不足且没有文档线索"))
    }

    func testOverlayCoordinateMappingMatchesStructuredRect() {
        let logical = CGSize(width: 100, height: 200)
        let pixels = CGSize(width: 200, height: 400)
        let mapped = AutoRegionDiagnosticsSession.analysisRectToOverlayPixels(
            CGRect(x: 10, y: 20, width: 30, height: 40),
            analysisLogicalSize: logical,
            imagePixelSize: pixels,
            overlayScale: 1
        )
        // bottom-left logical -> top-left pixel
        XCTAssertEqual(mapped.origin.x, 20, accuracy: 0.001)
        XCTAssertEqual(mapped.size.width, 60, accuracy: 0.001)
        XCTAssertEqual(mapped.size.height, 80, accuracy: 0.001)
        XCTAssertEqual(mapped.origin.y, (200 - 60) * 2, accuracy: 0.001)
    }

    func testDecisionOverlayModelIncludesActualVisualCueRects() {
        var analysis = AutoRegionAnalysisDiagnostics()
        let kinds = ["attention", "objectness", "rectangle", "document", "background"]
        analysis.visualCues = kinds.enumerated().map { index, kind in
            AutoRegionVisualCueDiag(
                kind: kind,
                rect: AutoRegionDiagRect(
                    CGRect(x: 10 + index, y: 20, width: 30, height: 40),
                    space: .analysisLocalLogicalBottomLeft
                )
            )
        }

        let model = AutoRegionOverlayBuilder.decisionModel(
            from: analysis,
            picker: AutoRegionPickerDiagnostics(),
            analysisLogicalSize: CGSize(width: 100, height: 100),
            imagePixelSize: CGSize(width: 200, height: 200)
        )

        XCTAssertEqual(model.cues.map(\.kind), kinds)
        XCTAssertEqual(model.cues.map(\.id), ["V1", "V2", "V3", "V4", "V5"])
        XCTAssertEqual(model.cues[0].rect, CGRect(x: 20, y: 80, width: 60, height: 80))
    }

    func testFinishWritesReportAndIndex() throws {
        let sessionDir: URL
        do {
            let session = try AutoRegionDiagnosticsSession(baseDirectory: tempRoot)
            sessionDir = session.directory
            session.setAnalysisOutcome(.noCandidates)
            session.setInteractionOutcome(.cancelled)
            session.appendEvent("runCancelled", message: "用户取消截屏", sourceFile: "CaptureWindowController.swift")
            // 模拟 Controller：finish 后立刻丢掉强引用。
            session.finish()
        }

        let expectation = expectation(description: "finish")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3)

        XCTAssertTrue(FileManager.default.fileExists(atPath: sessionDir.appendingPathComponent("summary.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessionDir.appendingPathComponent("report.html").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempRoot.appendingPathComponent("index.html").path))

        let report = try String(contentsOf: sessionDir.appendingPathComponent("report.html"), encoding: .utf8)
        XCTAssertTrue(report.contains("自动拾取诊断详情"))
        XCTAssertFalse(report.contains("OCR原文"))
    }

    func testFinishIncludesFinalEventAndRejectsLateMutations() throws {
        let session = try AutoRegionDiagnosticsSession(baseDirectory: tempRoot)
        session.setAnalysisOutcome(.noCandidates)
        session.finish(interactionOutcome: .noFurtherAction)

        session.setAnalysisOutcome(.engineError)
        session.updateInput { $0.preparationFailure = "结束后的写入" }
        session.appendEvent(
            "lateEngineResult",
            message: "结束后的引擎结果",
            sourceFile: "AutoRegionEngine.swift"
        )

        let expectation = expectation(description: "finished snapshot")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3)

        XCTAssertEqual(session.summarySnapshot.analysisOutcome, .noCandidates)
        XCTAssertNil(session.summarySnapshot.input.preparationFailure)

        let eventsText = try String(
            contentsOf: session.directory.appendingPathComponent("events.jsonl"),
            encoding: .utf8
        )
        let events = try eventsText
            .split(separator: "\n")
            .map { try JSONDecoder().decode(AutoRegionDiagEvent.self, from: Data($0.utf8)) }
        XCTAssertEqual(events.last?.event, "runFinished")
        XCTAssertFalse(events.contains(where: { $0.event == "lateEngineResult" }))

        let report = try String(
            contentsOf: session.directory.appendingPathComponent("report.html"),
            encoding: .utf8
        )
        XCTAssertTrue(report.contains("runFinished"))
        XCTAssertFalse(report.contains("lateEngineResult"))
    }

    func testFinishWritesOutcomeOverlayWhenCandidatesPresented() throws {
        let sessionDir: URL
        do {
            let session = try AutoRegionDiagnosticsSession(baseDirectory: tempRoot)
            sessionDir = session.directory
            let image = try XCTUnwrap(Self.makeSolidCGImage(width: 80, height: 60))
            session.setAnalysisInputImage(image)
            session.setAnalysisOutcome(.candidatesProduced)
            session.updatePresentation { $0.presented = true }
            session.setOutcomeOverlayModel(
                AutoRegionOutcomeOverlayModel(
                    engineCandidateRects: [CGRect(x: 8, y: 8, width: 40, height: 30)],
                    presentedRects: [CGRect(x: 8, y: 8, width: 40, height: 30)],
                    finalSelectionRect: nil,
                    edgeDeltas: [:]
                )
            )
            session.setInteractionOutcome(.cancelled)
            session.updateInteraction { $0.cancelled = true }
            session.finish(interactionOutcome: .cancelled)
        }

        let expectation = expectation(description: "outcome overlay")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3)

        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: sessionDir.appendingPathComponent("20-outcome-overlay.png").path
            )
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: sessionDir.appendingPathComponent("10-decision-overlay.png").path
            )
        )
        let data = try Data(contentsOf: sessionDir.appendingPathComponent("summary.json"))
        let summary = try JSONDecoder().decode(AutoRegionRunSummary.self, from: data)
        XCTAssertEqual(summary.artifacts.outcomeOverlay, "20-outcome-overlay.png")
    }

    func testOutcomeOverlayScalesRectsWithDownsampledPreview() throws {
        let session = try AutoRegionDiagnosticsSession(baseDirectory: tempRoot)
        let image = try XCTUnwrap(Self.makeSolidCGImage(width: 2_000, height: 1_000))
        session.setAnalysisInputImage(image)
        session.setAnalysisOutcome(.candidatesProduced)
        session.updatePresentation { $0.presented = true }
        session.setOutcomeOverlayModel(
            AutoRegionOutcomeOverlayModel(
                engineCandidateRects: [CGRect(x: 1_000, y: 500, width: 200, height: 100)]
            )
        )
        session.finish()

        let expectation = expectation(description: "scaled outcome overlay")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3)

        let url = session.directory.appendingPathComponent("20-outcome-overlay.png")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let overlay = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(overlay.width, 1_600)
        let coloredBounds = try XCTUnwrap(Self.nonBlackPixelBounds(in: overlay))
        XCTAssertLessThan(coloredBounds.minX, 900, "原图 x=1000 的矩形应缩放到预览 x=800")
        XCTAssertGreaterThan(coloredBounds.minX, 790)
    }

    func testOutcomeOverlayKeepsLogicalTopEdgeAtImageTop() throws {
        let session = try AutoRegionDiagnosticsSession(baseDirectory: tempRoot)
        let image = try XCTUnwrap(Self.makeSolidCGImage(width: 200, height: 100))
        session.setAnalysisInputImage(image)
        session.setAnalysisOutcome(.candidatesProduced)
        session.updatePresentation { $0.presented = true }
        session.setOutcomeOverlayModel(
            AutoRegionOverlayBuilder.outcomeModel(
                engineLocalRects: [CGRect(x: 10, y: 80, width: 20, height: 10)],
                presentedAnalysisLocalRects: [],
                finalAnalysisLocalRect: nil,
                edgeDeltas: [:],
                analysisLogicalSize: CGSize(width: 100, height: 100),
                imagePixelSize: CGSize(width: 200, height: 100)
            )
        )
        session.finish()

        let expectation = expectation(description: "top edge overlay")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3)

        let url = session.directory.appendingPathComponent("20-outcome-overlay.png")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let overlay = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let coloredBounds = try XCTUnwrap(Self.nonBlackPixelBounds(in: overlay))
        XCTAssertLessThan(coloredBounds.minY, 20, "逻辑坐标顶部的矩形应绘制在图片顶部")
    }

    func testFinishWritesFinalResultPNGWhenProvided() throws {
        let sessionDir: URL
        do {
            let session = try AutoRegionDiagnosticsSession(baseDirectory: tempRoot)
            sessionDir = session.directory
            let image = try XCTUnwrap(Self.makeSolidCGImage(width: 32, height: 24))
            let png = try XCTUnwrap(Self.pngData(from: image))
            session.setFinalResultPNGData(png)
            session.setAnalysisOutcome(.candidatesProduced)
            session.setInteractionOutcome(.candidatePointerConfirmed)
            session.finish(interactionOutcome: .candidatePointerConfirmed)
        }

        let expectation = expectation(description: "final result")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 3)

        let resultURL = sessionDir.appendingPathComponent("30-final-result.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: resultURL.path))
        let data = try Data(contentsOf: sessionDir.appendingPathComponent("summary.json"))
        let summary = try JSONDecoder().decode(AutoRegionRunSummary.self, from: data)
        XCTAssertEqual(summary.artifacts.finalResult, "30-final-result.png")
    }

    func testEventsFileContainsOneJSONObjectPerLine() throws {
        let session = try AutoRegionDiagnosticsSession(baseDirectory: tempRoot)
        session.appendEvent("ocrCompleted", message: "OCR 完成", sourceFile: "AutoRegionImageAnalyzer.swift")

        let expectation = expectation(description: "events flushed")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 2)

        let text = try String(
            contentsOf: session.directory.appendingPathComponent("events.jsonl"),
            encoding: .utf8
        )
        XCTAssertFalse(text.hasPrefix("["), "JSONL 不应包裹为 JSON 数组")
        let decoded = try text
            .split(separator: "\n")
            .map { Data($0.utf8) }
            .map { try JSONDecoder().decode(AutoRegionDiagEvent.self, from: $0) }
        XCTAssertGreaterThanOrEqual(decoded.count, 2)
        XCTAssertEqual(decoded.map(\.sequence), Array(1...decoded.count))
    }

    private func writeMinimalSummary(for session: AutoRegionDiagnosticsSession) throws {
        var summary = session.summarySnapshot
        summary.finishedAt = AutoRegionDiagnosticsFormatting.iso8601LocalTimestamp()
        summary.durationMs = 1
        summary.analysisOutcome = .noCandidates
        summary.interactionOutcome = .noFurtherAction
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(summary)
        try data.write(to: session.directory.appendingPathComponent("summary.json"), options: .atomic)
    }

    private static func makeSolidCGImage(width: Int, height: Int) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func nonBlackPixelBounds(in image: CGImage) -> CGRect? {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let context = pixels.withUnsafeMutableBytes { bytes in
            CGContext(
                data: bytes.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    | CGBitmapInfo.byteOrder32Big.rawValue
            )
        }
        guard let context else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                if pixels[offset] > 8 || pixels[offset + 1] > 8 || pixels[offset + 2] > 8 {
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    private static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
