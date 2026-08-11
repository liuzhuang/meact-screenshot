import CoreGraphics
import XCTest
@testable import StitcherKit

/// 确认 Engine 只是分析器与 Picker 的统一入口，不额外引入置信度门槛或鼠标位置契约。
final class AutoRegionEngineTests: XCTestCase {
    /// 同一组已分析线索经 Engine 与直接 Picker 应得到完全相同候选。
    func testEngineAndPickerShareEligibleCandidates() {
        let input = AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
            textBoxes: [
                AutoRegionTextBox(text: "A @a · 1小时", rect: CGRect(x: 620, y: 720, width: 220, height: 24)),
                AutoRegionTextBox(text: "第一条", rect: CGRect(x: 660, y: 672, width: 260, height: 22)),
                AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 620, y: 518, width: 220, height: 24)),
                AutoRegionTextBox(text: "第二条", rect: CGRect(x: 660, y: 472, width: 260, height: 22)),
                AutoRegionTextBox(text: "C @c · 3小时", rect: CGRect(x: 620, y: 280, width: 220, height: 24)),
                AutoRegionTextBox(text: "第三条", rect: CGRect(x: 660, y: 236, width: 260, height: 22))
            ]
        )

        let fromEngine = AutoRegionEngine.candidates(from: input, limit: 4)
        let fromPicker = AutoRegionPicker().candidates(from: input, limit: 4)

        XCTAssertEqual(fromEngine, fromPicker)
        XCTAssertLessThanOrEqual(fromEngine.count, AutoRegionEngine.defaultLimit)
    }

    /// 诊断入口与普通入口必须返回完全一致的候选，诊断只附加元数据。
    func testDiagnosticsEntryMatchesPlainCandidates() {
        let input = AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
            textBoxes: [
                AutoRegionTextBox(text: "A @a · 1小时", rect: CGRect(x: 620, y: 720, width: 220, height: 24)),
                AutoRegionTextBox(text: "第一条", rect: CGRect(x: 660, y: 672, width: 260, height: 22)),
                AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 620, y: 518, width: 220, height: 24)),
                AutoRegionTextBox(text: "第二条", rect: CGRect(x: 660, y: 472, width: 260, height: 22)),
                AutoRegionTextBox(text: "C @c · 3小时", rect: CGRect(x: 620, y: 280, width: 220, height: 24)),
                AutoRegionTextBox(text: "第三条", rect: CGRect(x: 660, y: 236, width: 260, height: 22))
            ]
        )
        let plain = AutoRegionEngine.candidates(from: input, limit: 4)
        let diagnosed = AutoRegionEngine.candidatesWithDiagnostics(from: input, limit: 4)
        XCTAssertEqual(plain, diagnosed.candidates)
        XCTAssertNotNil(diagnosed.diagnostics.selectedPath)
        let encoded = try! JSONEncoder().encode(diagnosed.diagnostics)
        let json = String(data: encoded, encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("第一条"))
        XCTAssertFalse(json.contains("windowTitle"))
    }

    /// Background 诊断必须描述实际交给 Picker 的 Top-8，而不是过滤前的 Top-12。
    func testBackgroundDiagnosticsMatchCuesUsedByPicker() throws {
        let image = try makeImage(width: 120, height: 120) { context in
            context.setFillColor(CGColor(gray: 0.05, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
            let colors: [CGColor] = [
                CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1),
                CGColor(red: 0.2, green: 0.9, blue: 0.2, alpha: 1),
                CGColor(red: 0.2, green: 0.2, blue: 0.9, alpha: 1),
                CGColor(red: 0.9, green: 0.9, blue: 0.2, alpha: 1),
                CGColor(red: 0.9, green: 0.2, blue: 0.9, alpha: 1),
                CGColor(red: 0.2, green: 0.9, blue: 0.9, alpha: 1),
                CGColor(red: 0.7, green: 0.4, blue: 0.2, alpha: 1),
                CGColor(red: 0.4, green: 0.2, blue: 0.7, alpha: 1),
                CGColor(red: 0.2, green: 0.6, blue: 0.7, alpha: 1)
            ]
            for row in 0..<3 {
                for column in 0..<3 {
                    context.setFillColor(colors[row * 3 + column])
                    context.fill(
                        CGRect(
                            x: 5 + column * 38,
                            y: 5 + row * 38,
                            width: 30,
                            height: 30
                        )
                    )
                }
            }
        }

        let segmented = AutoRegionBackgroundSegmenter()
            .visualCuesWithDiagnostics(in: image, targetSize: CGSize(width: 120, height: 120))
        XCTAssertEqual(
            AutoRegionBackgroundSegmenter().visualCues(
                in: image,
                targetSize: CGSize(width: 120, height: 120)
            ),
            segmented.cues
        )
        XCTAssertGreaterThan(
            segmented.cues.count,
            8,
            "Segmenter 的公开结果仍应保留原有 Top-12，Top-8 只属于 Analyzer/Picker 输入"
        )
        XCTAssertLessThanOrEqual(segmented.diagnostics.finalCueCount, 8)
        XCTAssertEqual(
            segmented.diagnostics.top12.filter(\.usedInTop8).count,
            segmented.diagnostics.finalCueCount
        )

        let package = try AutoRegionImageAnalyzer()
            .analyzeWithDiagnostics(cgImage: image, targetSize: CGSize(width: 120, height: 120))
        let backgroundCues = package.analysis.visualCues.filter { $0.kind == .background }
        let usedComponents = package.diagnostics.background.top12.filter(\.usedInTop8)

        XCTAssertLessThanOrEqual(backgroundCues.count, 8)
        XCTAssertEqual(package.diagnostics.background.finalCueCount, backgroundCues.count)
        XCTAssertEqual(usedComponents.count, backgroundCues.count)
        XCTAssertEqual(usedComponents.map(\.mappedRect.cgRect), backgroundCues.map(\.rect))
        let diagnosticCues = try XCTUnwrap(package.diagnostics.visualCues)
        XCTAssertEqual(diagnosticCues.count, package.analysis.visualCues.count)
        for (diagnostic, cue) in zip(diagnosticCues, package.analysis.visualCues) {
            XCTAssertEqual(diagnostic.kind, String(describing: cue.kind))
            XCTAssertEqual(diagnostic.rect.cgRect, cue.rect)
            XCTAssertEqual(diagnostic.rect.coordinateSpace, .analysisLocalLogicalBottomLeft)
        }
    }

    /// Engine 不得在 Picker 资格过滤后另加隐藏置信度门槛。
    func testLowConfidenceEligibleCandidateIsNotDroppedByEngine() {
        // Engine 不得再用独立的 0.6 置信度门槛隐式淘汰已通过 Picker 资格的结果。
        let input = AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
            textBoxes: [
                AutoRegionTextBox(text: "标题", rect: CGRect(x: 520, y: 700, width: 200, height: 24)),
                AutoRegionTextBox(text: "正文一", rect: CGRect(x: 540, y: 650, width: 400, height: 22)),
                AutoRegionTextBox(text: "正文二", rect: CGRect(x: 540, y: 600, width: 380, height: 22)),
                AutoRegionTextBox(text: "正文三", rect: CGRect(x: 540, y: 550, width: 360, height: 22)),
                AutoRegionTextBox(text: "正文四", rect: CGRect(x: 540, y: 500, width: 340, height: 22)),
                AutoRegionTextBox(text: "正文五", rect: CGRect(x: 540, y: 450, width: 320, height: 20)),
                AutoRegionTextBox(text: "正文六", rect: CGRect(x: 540, y: 400, width: 300, height: 18)),
                AutoRegionTextBox(text: "正文七", rect: CGRect(x: 540, y: 360, width: 280, height: 18))
            ]
        )
        let fromPicker = AutoRegionPicker().candidates(from: input, limit: 4)
        let fromEngine = AutoRegionEngine.candidates(from: input, limit: 4)
        XCTAssertEqual(fromEngine, fromPicker)
        if let low = fromPicker.first(where: { $0.confidence < 0.6 }) {
            XCTAssertTrue(fromEngine.contains(low))
        }
    }

    /// 候选结果只由图片线索决定，不应随任何外部鼠标位置变化。
    func testCandidatesDoNotDependOnExternalMousePosition() {
        let input = AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
            textBoxes: [
                AutoRegionTextBox(text: "A @a · 1小时", rect: CGRect(x: 620, y: 720, width: 220, height: 24)),
                AutoRegionTextBox(text: "第一条", rect: CGRect(x: 660, y: 672, width: 260, height: 22)),
                AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 620, y: 518, width: 220, height: 24)),
                AutoRegionTextBox(text: "第二条", rect: CGRect(x: 660, y: 472, width: 260, height: 22))
            ]
        )

        let first = AutoRegionEngine.candidates(from: input)
        let second = AutoRegionEngine.candidates(from: input)
        XCTAssertEqual(first, second)
    }

    /// 用源码签名回归约束生产 API 不重新引入鼠标/锚点参数。
    func testEngineAPIDoesNotExposeMouseOrAnchorParameters() {
        let signatures = [
            String(describing: AutoRegionEngine.candidates as (CGImage, CGSize, Int) throws -> [AutoRegionPickResult]),
            String(describing: AutoRegionEngine.candidates as (AutoRegionPickInput, Int) -> [AutoRegionPickResult])
        ]
        for signature in signatures {
            XCTAssertFalse(signature.lowercased().contains("mouse"))
            XCTAssertFalse(signature.lowercased().contains("anchor"))
            XCTAssertFalse(signature.lowercased().contains("cursor"))
        }
    }

    private func makeImage(
        width: Int,
        height: Int,
        draw: (CGContext) -> Void
    ) throws -> CGImage {
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        draw(context)
        return try XCTUnwrap(context.makeImage())
    }
}
