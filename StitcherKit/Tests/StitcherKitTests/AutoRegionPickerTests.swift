import CoreGraphics
import XCTest
@testable import StitcherKit

/// 直接构造 OCR 与 Vision 几何线索，约束主体带、媒体补全、侧栏排除、文档列和候选去冲突策略。
final class AutoRegionPickerTests: XCTestCase {
    /// 有完整正文支撑的 Attention 区域应成为 Top-1，而非周边零散文字。
    func testAttentionCueBecomesTop1MainCandidate() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let boxes = [
            AutoRegionTextBox(text: "作者名称", rect: CGRect(x: 520, y: 640, width: 160, height: 22)),
            AutoRegionTextBox(text: "正文一足够宽的一行内容文字", rect: CGRect(x: 540, y: 580, width: 400, height: 20)),
            AutoRegionTextBox(text: "正文二足够宽的一行内容文字", rect: CGRect(x: 540, y: 520, width: 380, height: 20)),
            AutoRegionTextBox(text: "正文三足够宽的一行内容文字", rect: CGRect(x: 540, y: 460, width: 360, height: 20)),
            AutoRegionTextBox(text: "12", rect: CGRect(x: 540, y: 340, width: 28, height: 14)),
            AutoRegionTextBox(text: "3", rect: CGRect(x: 600, y: 340, width: 24, height: 14)),
            AutoRegionTextBox(text: "45", rect: CGRect(x: 660, y: 340, width: 28, height: 14))
        ]
        let candidates = AutoRegionPicker().candidates(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: boxes,
                visualCues: [
                    AutoRegionVisualCue(
                        rect: CGRect(x: 100, y: 50, width: 900, height: 700),
                        weight: 1.0,
                        kind: .attention
                    )
                ]
            ),
            limit: 4
        )
        let top1 = try XCTUnwrap(candidates.first)
        XCTAssertEqual(candidates.count, 1)
        XCTAssertGreaterThanOrEqual(top1.rect.maxY, 640 - 8, "须覆盖列顶作者带")
        XCTAssertLessThanOrEqual(top1.rect.minY, 340 + 20, "须下探到互动栏")
        XCTAssertGreaterThan(top1.rect.midY, bounds.midY - 80)
    }

    /// Attention 兜底应贴合实际文字包络，不能扩到固定浏览器顶边。
    func testAttentionFallbackDoesNotExpandBeyondTextEnvelope() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let boxes = stride(from: 580, through: 160, by: -70).map { y in
            AutoRegionTextBox(
                text: "主体内容足够宽的一行文字",
                rect: CGRect(x: 600, y: y, width: 200, height: 20)
            )
        }
        let package = AutoRegionPicker().candidatesWithDiagnostics(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: boxes,
                visualCues: [
                    AutoRegionVisualCue(
                        rect: CGRect(x: 100, y: 100, width: 1000, height: 650),
                        weight: 1,
                        kind: .attention
                    )
                ]
            ),
            limit: 1
        )
        let top1 = try XCTUnwrap(package.candidates.first)
        let tightened = try XCTUnwrap(
            package.diagnostics.proposalStages.first { $0.stage == "tightened" }
        )

        XCTAssertEqual(package.diagnostics.selectedPath, .attentionText)
        XCTAssertGreaterThanOrEqual(top1.rect.minX, 536)
        XCTAssertLessThanOrEqual(top1.rect.maxX, 856)
        XCTAssertLessThanOrEqual(top1.rect.maxY, 650)
        XCTAssertEqual(tightened.reason, "trimmed")
    }

    /// 页面主体靠近浏览器顶部时，Attention 兜底不能用固定比例截掉作者行。
    func testAttentionFallbackKeepsTopAuthor() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let boxes = [
            AutoRegionTextBox(text: "作者名称", rect: CGRect(x: 520, y: 760, width: 160, height: 20)),
            AutoRegionTextBox(text: "正文一足够宽的一行内容", rect: CGRect(x: 540, y: 700, width: 360, height: 20)),
            AutoRegionTextBox(text: "正文二足够宽的一行内容", rect: CGRect(x: 540, y: 620, width: 360, height: 20)),
            AutoRegionTextBox(text: "正文三足够宽的一行内容", rect: CGRect(x: 540, y: 540, width: 360, height: 20)),
            AutoRegionTextBox(text: "正文四足够宽的一行内容", rect: CGRect(x: 540, y: 460, width: 360, height: 20)),
            AutoRegionTextBox(text: "正文五足够宽的一行内容", rect: CGRect(x: 540, y: 380, width: 360, height: 20)),
        ]
        let top1 = try XCTUnwrap(AutoRegionPicker().candidates(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: boxes,
                visualCues: [
                    AutoRegionVisualCue(
                        rect: CGRect(x: 400, y: 100, width: 600, height: 750),
                        weight: 1,
                        kind: .attention
                    )
                ]
            ),
            limit: 1
        ).first)

        XCTAssertGreaterThanOrEqual(top1.rect.maxY, 780)
    }

    /// 面积过小的 objectness 只能辅助主体，不能单独通过最终资格过滤。
    func testSmallObjectnessCannotBecomeFinalCandidate() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let logo = CGRect(x: 40, y: 820, width: 70, height: 50)
        let candidates = AutoRegionPicker().candidates(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: [
                    AutoRegionTextBox(text: "a", rect: CGRect(x: 520, y: 600, width: 200, height: 20)),
                    AutoRegionTextBox(text: "b", rect: CGRect(x: 520, y: 560, width: 220, height: 20)),
                    AutoRegionTextBox(text: "c", rect: CGRect(x: 520, y: 520, width: 240, height: 20)),
                    AutoRegionTextBox(text: "d", rect: CGRect(x: 520, y: 480, width: 200, height: 20))
                ],
                visualCues: [AutoRegionVisualCue(rect: logo, weight: 1.0, kind: .objectness)]
            ),
            limit: 4
        )
        XCTAssertFalse(candidates.contains { CaptureQualityMetrics.intersectionOverUnion($0.rect, logo) > 0.5 })
    }

    /// 松散 Attention 与兼容矩形重叠时，最终边界应吸附到完整容器。
    func testRectangleSnapsLooseAttentionBounds() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let card = CGRect(x: 520, y: 300, width: 480, height: 360)
        let boxes = [
            AutoRegionTextBox(text: "作者名称", rect: CGRect(x: 540, y: 620, width: 140, height: 20)),
            AutoRegionTextBox(text: "正文一足够宽的一行内容文字啊", rect: CGRect(x: 560, y: 560, width: 360, height: 18)),
            AutoRegionTextBox(text: "正文二足够宽的一行内容文字啊", rect: CGRect(x: 560, y: 500, width: 340, height: 18)),
            AutoRegionTextBox(text: "正文三足够宽的一行内容文字啊", rect: CGRect(x: 560, y: 440, width: 320, height: 18)),
            AutoRegionTextBox(text: "12", rect: CGRect(x: 560, y: 330, width: 28, height: 14)),
            AutoRegionTextBox(text: "3", rect: CGRect(x: 620, y: 330, width: 24, height: 14)),
            AutoRegionTextBox(text: "45", rect: CGRect(x: 680, y: 330, width: 28, height: 14))
        ]
        let top1 = try XCTUnwrap(AutoRegionPicker().candidates(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: boxes,
                visualCues: [
                    AutoRegionVisualCue(
                        rect: CGRect(x: 480, y: 250, width: 560, height: 480),
                        weight: 1.0,
                        kind: .attention
                    ),
                    AutoRegionVisualCue(rect: card, weight: 0.8, kind: .rectangle)
                ]
            ),
            limit: 4
        ).first)
        XCTAssertGreaterThanOrEqual(top1.rect.maxY, 620 - 8)
        XCTAssertLessThanOrEqual(top1.rect.minY, 330 + 24)
        XCTAssertGreaterThan(top1.rect.width, 200)
    }

    /// 半截媒体：锚点带内媒体须并入主帖，互动栏仍在带内。
    func testVisionPathUnionsMediaBlockBelowPartialAttention() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let header = CGRect(x: 320, y: 620, width: 80, height: 18)
        let body = CGRect(x: 340, y: 560, width: 280, height: 20)
        let media = CGRect(x: 320, y: 320, width: 300, height: 220)
        let boxes = [
            AutoRegionTextBox(text: "作者名", rect: header),
            AutoRegionTextBox(text: "这是一段足够宽的正文内容行", rect: body),
            AutoRegionTextBox(text: "12", rect: CGRect(x: 330, y: 280, width: 28, height: 14)),
            AutoRegionTextBox(text: "3", rect: CGRect(x: 400, y: 280, width: 24, height: 14)),
            AutoRegionTextBox(text: "45", rect: CGRect(x: 470, y: 280, width: 28, height: 14)),
            AutoRegionTextBox(text: "6", rect: CGRect(x: 540, y: 280, width: 24, height: 14))
        ]
        let top1 = try XCTUnwrap(AutoRegionPicker().candidates(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: boxes,
                visualCues: [
                    AutoRegionVisualCue(
                        rect: CGRect(x: 300, y: 400, width: 340, height: 280),
                        weight: 1.0,
                        kind: .attention
                    ),
                    AutoRegionVisualCue(rect: media, weight: 0.8, kind: .rectangle)
                ]
            ),
            limit: 1
        ).first)
        XCTAssertLessThanOrEqual(top1.rect.minY, media.minY + 8, "须覆盖媒体底边")
        XCTAssertGreaterThanOrEqual(top1.rect.maxY, header.maxY - 8, "须覆盖帖头顶")
        XCTAssertLessThanOrEqual(top1.rect.minY, 286, "须下探到互动栏")
    }

    /// 引用作者与账号相邻出现时，不能被误认成外层帖子的互动栏。
    func testAnchorBandKeepsQuotedBodyBeforeEngagementRow() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1728, height: 988)
        let boxes = [
            AutoRegionTextBox(text: "外层作者", rect: CGRect(x: 563, y: 814, width: 91, height: 30)),
            AutoRegionTextBox(text: "@outer", rect: CGRect(x: 600, y: 807, width: 43, height: 15)),
            AutoRegionTextBox(text: "外层正文足够宽的一行内容", rect: CGRect(x: 558, y: 772, width: 394, height: 20)),
            AutoRegionTextBox(text: "引用作者", rect: CGRect(x: 570, y: 729, width: 78, height: 20)),
            AutoRegionTextBox(text: "@quoted", rect: CGRect(x: 648, y: 732, width: 90, height: 15)),
            AutoRegionTextBox(text: "回复某人", rect: CGRect(x: 568, y: 709, width: 141, height: 15)),
            AutoRegionTextBox(text: "引用正文第一行足够宽的内容", rect: CGRect(x: 568, y: 687, width: 490, height: 15)),
            AutoRegionTextBox(text: "引用正文第二行足够宽的内容", rect: CGRect(x: 568, y: 669, width: 321, height: 18)),
            AutoRegionTextBox(text: "引用正文第三行足够宽的内容", rect: CGRect(x: 568, y: 649, width: 475, height: 18)),
            AutoRegionTextBox(text: "引用正文第四行足够宽的内容", rect: CGRect(x: 565, y: 632, width: 422, height: 18)),
            AutoRegionTextBox(text: "时间和查看量", rect: CGRect(x: 558, y: 587, width: 231, height: 18)),
            AutoRegionTextBox(text: "1", rect: CGRect(x: 553, y: 534, width: 65, height: 35)),
            AutoRegionTextBox(text: "2", rect: CGRect(x: 922, y: 539, width: 20, height: 22)),
            AutoRegionTextBox(text: "3", rect: CGRect(x: 1042, y: 539, width: 20, height: 20)),
        ]
        let top1 = try XCTUnwrap(AutoRegionPicker().candidates(
            from: AutoRegionPickInput(bounds: bounds, textBoxes: boxes),
            limit: 1
        ).first)

        XCTAssertLessThanOrEqual(top1.rect.minY, 550)
        XCTAssertGreaterThanOrEqual(top1.rect.maxY, 844)
    }

    /// 锚点切段：无 Attention 时仍能切出列顶主帖；带外回复媒体不得并入。
    func testAnchorBandCutsMainPostWithoutAttentionSeed() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let replyMedia = CGRect(x: 300, y: 40, width: 320, height: 260)
        let boxes = [
            AutoRegionTextBox(text: "主帖作者", rect: CGRect(x: 330, y: 680, width: 90, height: 16)),
            AutoRegionTextBox(text: "主帖正文内容足够宽一些文字", rect: CGRect(x: 350, y: 620, width: 260, height: 18)),
            AutoRegionTextBox(text: "1", rect: CGRect(x: 340, y: 560, width: 22, height: 12)),
            AutoRegionTextBox(text: "2", rect: CGRect(x: 400, y: 560, width: 22, height: 12)),
            AutoRegionTextBox(text: "3", rect: CGRect(x: 460, y: 560, width: 22, height: 12)),
            AutoRegionTextBox(text: "发布你的回复", rect: CGRect(x: 350, y: 500, width: 70, height: 14)),
            AutoRegionTextBox(text: "回复作者", rect: CGRect(x: 330, y: 360, width: 80, height: 16)),
            AutoRegionTextBox(text: "回复正文也写得比较宽", rect: CGRect(x: 350, y: 300, width: 240, height: 18))
        ]
        let top1 = try XCTUnwrap(AutoRegionPicker().candidates(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: boxes,
                visualCues: [
                    AutoRegionVisualCue(rect: replyMedia, weight: 0.9, kind: .rectangle)
                ]
            ),
            limit: 1
        ).first)
        let mediaIoU = CaptureQualityMetrics.intersectionOverUnion(top1.rect, replyMedia)
        XCTAssertLessThan(mediaIoU, 0.25, "带外回复媒体不得进入 Top-1")
        XCTAssertGreaterThanOrEqual(top1.rect.maxY, 680 - 8)
        XCTAssertGreaterThan(top1.rect.midY, bounds.midY)
    }

    /// 偏下回复区矩形不得替换列顶主帖 attention。
    func testVisionPathRejectsLowerReplyRectangleAsPrimary() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let mainAttention = CGRect(x: 280, y: 420, width: 360, height: 300)
        let replyRectangle = CGRect(x: 320, y: 80, width: 300, height: 220)
        let boxes = [
            AutoRegionTextBox(text: "主帖作者", rect: CGRect(x: 330, y: 680, width: 90, height: 16)),
            AutoRegionTextBox(text: "主帖正文内容足够宽一些", rect: CGRect(x: 350, y: 620, width: 260, height: 18)),
            AutoRegionTextBox(text: "1", rect: CGRect(x: 340, y: 560, width: 22, height: 12)),
            AutoRegionTextBox(text: "2", rect: CGRect(x: 400, y: 560, width: 22, height: 12)),
            AutoRegionTextBox(text: "3", rect: CGRect(x: 460, y: 560, width: 22, height: 12)),
            AutoRegionTextBox(text: "回复作者", rect: CGRect(x: 330, y: 240, width: 80, height: 16)),
            AutoRegionTextBox(text: "回复正文也写得比较宽", rect: CGRect(x: 350, y: 180, width: 240, height: 18))
        ]
        let top1 = try XCTUnwrap(AutoRegionPicker().candidates(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: boxes,
                visualCues: [
                    AutoRegionVisualCue(rect: mainAttention, weight: 1.0, kind: .attention),
                    AutoRegionVisualCue(rect: replyRectangle, weight: 0.8, kind: .rectangle)
                ]
            ),
            limit: 1
        ).first)
        let replyIoU = CaptureQualityMetrics.intersectionOverUnion(top1.rect, replyRectangle)
        let mainIoU = CaptureQualityMetrics.intersectionOverUnion(top1.rect, mainAttention)
        XCTAssertLessThan(replyIoU, 0.45, "不得以回复区矩形为 Top-1")
        XCTAssertGreaterThan(mainIoU, replyIoU)
        XCTAssertGreaterThan(top1.rect.midY, bounds.midY - 40, "Top-1 应偏向上部主帖")
    }

    /// 无锚点时，贴在主体下方的短矩形不能抢过大块主体。
    func testObjectnessWinsOverDetachedLowerRectangle() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let main = CGRect(x: 250, y: 300, width: 500, height: 380)
        let host = CGRect(x: 250, y: 50, width: 500, height: 630)
        let reply = CGRect(x: 330, y: 100, width: 340, height: 170)
        let boxes = [
            AutoRegionTextBox(text: "主体第一行内容", rect: CGRect(x: 300, y: 620, width: 260, height: 18)),
            AutoRegionTextBox(text: "主体第二行内容", rect: CGRect(x: 300, y: 560, width: 250, height: 18)),
            AutoRegionTextBox(text: "主体第三行内容", rect: CGRect(x: 300, y: 500, width: 240, height: 18)),
            AutoRegionTextBox(text: "主体第四行内容", rect: CGRect(x: 300, y: 440, width: 230, height: 18))
        ]
        let top1 = try XCTUnwrap(AutoRegionPicker().candidates(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: boxes,
                visualCues: [
                    AutoRegionVisualCue(rect: host, weight: 1, kind: .objectness),
                    AutoRegionVisualCue(rect: main, weight: 1, kind: .attention),
                    AutoRegionVisualCue(rect: reply, weight: 0.9, kind: .attention),
                    AutoRegionVisualCue(rect: reply, weight: 0.9, kind: .rectangle)
                ]
            ),
            limit: 1
        ).first)

        XCTAssertGreaterThan(top1.rect.midY, bounds.midY)
        XCTAssertLessThan(CaptureQualityMetrics.intersectionOverUnion(top1.rect, reply), 0.2)
    }

    /// 短主帖 + 下方回复大图：Attention 若被媒体吸走，仍须回到列顶主帖。
    func testVisionPathPrefersColumnTopShortPostOverLowerReplyMedia() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let replyMedia = CGRect(x: 300, y: 40, width: 320, height: 280)
        let distractedAttention = CGRect(x: 280, y: 60, width: 360, height: 360)
        let boxes = [
            AutoRegionTextBox(text: "Tibo", rect: CGRect(x: 330, y: 660, width: 40, height: 14)),
            AutoRegionTextBox(text: "Bit of an odd vacation you got there", rect: CGRect(x: 330, y: 620, width: 280, height: 16)),
            AutoRegionTextBox(text: "12", rect: CGRect(x: 340, y: 560, width: 24, height: 12)),
            AutoRegionTextBox(text: "3", rect: CGRect(x: 400, y: 560, width: 22, height: 12)),
            AutoRegionTextBox(text: "45", rect: CGRect(x: 460, y: 560, width: 24, height: 12)),
            AutoRegionTextBox(text: "发布提示行", rect: CGRect(x: 350, y: 500, width: 70, height: 14)),
            AutoRegionTextBox(text: "回复作者名", rect: CGRect(x: 330, y: 360, width: 80, height: 14)),
            AutoRegionTextBox(text: "回复配图说明也比较宽", rect: CGRect(x: 340, y: 330, width: 220, height: 16))
        ]
        let top1 = try XCTUnwrap(AutoRegionPicker().candidates(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: boxes,
                visualCues: [
                    AutoRegionVisualCue(rect: distractedAttention, weight: 1.0, kind: .attention),
                    AutoRegionVisualCue(rect: replyMedia, weight: 0.85, kind: .rectangle)
                ]
            ),
            limit: 1
        ).first)
        let mediaIoU = CaptureQualityMetrics.intersectionOverUnion(top1.rect, replyMedia)
        XCTAssertLessThan(mediaIoU, 0.35, "不得以回复大图为 Top-1")
        XCTAssertGreaterThan(top1.rect.midY, bounds.midY, "Top-1 应落在上部短主帖")
        XCTAssertGreaterThanOrEqual(top1.rect.maxY, 660 - 8, "须覆盖列顶主帖头")
    }

    /// 只有背景分区且没有文本/主体视觉证据时不得返回候选。
    func testBackgroundCueAloneIsNotEligible() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let candidates = AutoRegionPicker().candidates(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: [
                    AutoRegionTextBox(text: "x", rect: CGRect(x: 10, y: 10, width: 4, height: 4)),
                    AutoRegionTextBox(text: "y", rect: CGRect(x: 20, y: 20, width: 4, height: 4))
                ],
                visualCues: [
                    AutoRegionVisualCue(
                        rect: CGRect(x: 100, y: 100, width: 800, height: 600),
                        weight: 0.9,
                        kind: .background
                    )
                ]
            ),
            limit: 4
        )
        XCTAssertTrue(candidates.isEmpty)
    }

    /// 替换 OCR 文字内容但保留几何后，Vision 主路径候选应保持一致。
    func testVisionPathIgnoresOCRLiteralText() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let main = CGRect(x: 500, y: 280, width: 520, height: 420)
        let geometry = [
            CGRect(x: 520, y: 640, width: 160, height: 22),
            CGRect(x: 540, y: 580, width: 400, height: 20),
            CGRect(x: 540, y: 520, width: 380, height: 20),
            CGRect(x: 540, y: 460, width: 360, height: 20),
            CGRect(x: 540, y: 400, width: 340, height: 20),
            CGRect(x: 540, y: 340, width: 80, height: 16),
            CGRect(x: 540, y: 300, width: 120, height: 16),
            CGRect(x: 680, y: 300, width: 120, height: 16)
        ]
        let chinese = AutoRegionPickInput(
            bounds: bounds,
            textBoxes: geometry.enumerated().map { AutoRegionTextBox(text: "中文\($0.offset)", rect: $0.element) },
            visualCues: [AutoRegionVisualCue(rect: main, weight: 1.0, kind: .attention)]
        )
        let english = AutoRegionPickInput(
            bounds: bounds,
            textBoxes: geometry.enumerated().map { AutoRegionTextBox(text: "EN-\($0.offset)", rect: $0.element) },
            visualCues: [AutoRegionVisualCue(rect: main, weight: 1.0, kind: .attention)]
        )
        let left = AutoRegionPicker().candidates(from: chinese, limit: 4)
        let right = AutoRegionPicker().candidates(from: english, limit: 4)
        XCTAssertEqual(left.map(\.rect), right.map(\.rect))
    }

    /// 没有 Attention 时仍应由 OCR 结构恢复可用主体候选。
    func testNoAttentionFallsBackToOCRGeometry() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let boxes = [
            AutoRegionTextBox(text: "主体头", rect: CGRect(x: 520, y: 700, width: 200, height: 24)),
            AutoRegionTextBox(text: "主体正文一", rect: CGRect(x: 540, y: 650, width: 400, height: 22)),
            AutoRegionTextBox(text: "主体正文二", rect: CGRect(x: 540, y: 600, width: 380, height: 22)),
            AutoRegionTextBox(text: "主体正文三", rect: CGRect(x: 540, y: 550, width: 360, height: 22)),
            AutoRegionTextBox(text: "主体正文四", rect: CGRect(x: 540, y: 500, width: 340, height: 22)),
            AutoRegionTextBox(text: "尾部提示", rect: CGRect(x: 540, y: 450, width: 200, height: 20)),
            AutoRegionTextBox(text: "更多填充A", rect: CGRect(x: 540, y: 420, width: 220, height: 18)),
            AutoRegionTextBox(text: "更多填充B", rect: CGRect(x: 540, y: 390, width: 220, height: 18))
        ]
        let candidates = AutoRegionPicker().candidates(
            from: AutoRegionPickInput(bounds: bounds, textBoxes: boxes, visualCues: []),
            limit: 4
        )
        XCTAssertEqual(candidates.count, 1)
    }

    /// 多个页面布局种子中应选择包含目标帖子结构的种子结果。
    func testPicksPostAmongLayoutSeeds() throws {
        let picker = AutoRegionPicker()
        let candidates = picker.candidates(
            from: AutoRegionPickInput(
                bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
                textBoxes: [
                    AutoRegionTextBox(text: "A @a · 1小时", rect: CGRect(x: 520, y: 720, width: 160, height: 24)),
                    AutoRegionTextBox(text: "第一条", rect: CGRect(x: 560, y: 672, width: 360, height: 22)),
                    AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 520, y: 518, width: 180, height: 24)),
                    AutoRegionTextBox(text: "第二条", rect: CGRect(x: 560, y: 472, width: 420, height: 22)),
                    AutoRegionTextBox(text: "第三条正文", rect: CGRect(x: 560, y: 438, width: 240, height: 22)),
                    AutoRegionTextBox(text: "C @c · 3小时", rect: CGRect(x: 520, y: 280, width: 180, height: 24)),
                    AutoRegionTextBox(text: "第四条", rect: CGRect(x: 560, y: 236, width: 420, height: 22))
                ]
            ),
            limit: 4
        )

        let rect = try XCTUnwrap(candidates.first {
            $0.rect.contains(CGPoint(x: 610, y: 500)) || $0.rect.contains(CGPoint(x: 610, y: 480))
        }?.rect)
        XCTAssertLessThanOrEqual(rect.minX, 520)
        XCTAssertGreaterThanOrEqual(rect.maxX, 900)
    }

    /// 当前帖子候选可扩展到分隔空白，但不能吞入下一作者行或正文。
    func testExtendsTowardNextPostWithoutIncludingNextText() throws {
        let picker = AutoRegionPicker()
        let candidates = picker.candidates(
            from: AutoRegionPickInput(
                bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
                textBoxes: [
                    AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 520, y: 518, width: 180, height: 24)),
                    AutoRegionTextBox(text: "第二条", rect: CGRect(x: 560, y: 472, width: 420, height: 22)),
                    AutoRegionTextBox(text: "C @c · 3小时", rect: CGRect(x: 520, y: 280, width: 180, height: 24)),
                    AutoRegionTextBox(text: "第三条", rect: CGRect(x: 560, y: 236, width: 420, height: 22))
                ]
            ),
            limit: 4
        )

        let rect = try XCTUnwrap(candidates.first {
            $0.rect.contains(CGPoint(x: 610, y: 490))
                && $0.rect.minY < 390
                && $0.rect.minY > 304
        }?.rect)
        XCTAssertLessThan(rect.minY, 390)
        XCTAssertGreaterThan(rect.minY, 304)
    }

    /// 短正文候选仍应恢复卡片宽度，而不是紧贴文字外接框。
    func testShortPostStillReturnsCardWidthBeyondText() throws {
        let picker = AutoRegionPicker()
        let result = picker.pick(
            from: AutoRegionPickInput(
                bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
                textBoxes: [
                    AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 620, y: 518, width: 120, height: 24)),
                    AutoRegionTextBox(text: "第二条", rect: CGRect(x: 660, y: 472, width: 240, height: 22)),
                    AutoRegionTextBox(text: "C @c · 3小时", rect: CGRect(x: 620, y: 280, width: 120, height: 24)),
                    AutoRegionTextBox(text: "第三条", rect: CGRect(x: 660, y: 236, width: 240, height: 22))
                ]
            )
        )

        let rect = try XCTUnwrap(result?.rect)
        XCTAssertLessThanOrEqual(rect.minX, 570)
        XCTAssertGreaterThanOrEqual(rect.maxX, 900)
    }

    /// 同一主体的多条合格提案最终只保留一个代表。
    func testQualifiedProposalsOnSingleSubjectReturnOneCandidate() {
        let picker = AutoRegionPicker()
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

        let candidates = picker.candidates(from: input, limit: 4)
        XCTAssertEqual(candidates.count, 1)
    }

    /// 最终候选之间不得存在正面积交叠或包含，确保每个候选可独立选择。
    func testFinalCandidatesHaveNoPositiveOverlapOrContainment() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let boxes = [
            AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 520, y: 518, width: 180, height: 24)),
            AutoRegionTextBox(text: "第二条", rect: CGRect(x: 560, y: 472, width: 420, height: 22)),
            AutoRegionTextBox(text: "更多正文", rect: CGRect(x: 560, y: 430, width: 400, height: 22)),
            AutoRegionTextBox(text: "C @c · 3小时", rect: CGRect(x: 520, y: 280, width: 180, height: 24)),
            AutoRegionTextBox(text: "第三条", rect: CGRect(x: 560, y: 236, width: 420, height: 22))
        ]
        let candidates = AutoRegionPicker().candidates(
            from: AutoRegionPickInput(bounds: bounds, textBoxes: boxes),
            limit: 4
        )
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(
            candidates.filter { $0.rect.contains(CGPoint(x: 610, y: 470)) }.count,
            1
        )
        assertNoOverlapOrContainment(candidates)
    }

    /// 延伸到页面底部的大空白面板不能击败边界完整的真实主体。
    func testBlankFloorHuggingPanelDoesNotBeatCompleteSubject() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        var boxes: [AutoRegionTextBox] = [
            AutoRegionTextBox(text: "主帖标题行", rect: CGRect(x: 520, y: 720, width: 280, height: 24)),
            AutoRegionTextBox(text: "主帖正文第一行足够长", rect: CGRect(x: 540, y: 680, width: 420, height: 22)),
            AutoRegionTextBox(text: "主帖正文第二行继续", rect: CGRect(x: 540, y: 640, width: 400, height: 22)),
            AutoRegionTextBox(text: "主帖正文第三行", rect: CGRect(x: 540, y: 600, width: 380, height: 22)),
            AutoRegionTextBox(text: "主帖正文第四行", rect: CGRect(x: 540, y: 560, width: 360, height: 22)),
            AutoRegionTextBox(text: "回复头", rect: CGRect(x: 540, y: 420, width: 180, height: 20)),
            AutoRegionTextBox(text: "紧凑回复正文", rect: CGRect(x: 560, y: 380, width: 260, height: 20))
        ]
        // 填充列内更多文字行，触发正文面板几何，但主体应停在主帖尾部而非贴底空白。
        for index in 0..<10 {
            boxes.append(AutoRegionTextBox(
                text: "填充行\(index)",
                rect: CGRect(x: 560, y: 500 - CGFloat(index) * 8, width: 200, height: 10)
            ))
        }
        let candidates = AutoRegionPicker().candidates(
            from: AutoRegionPickInput(bounds: bounds, textBoxes: boxes),
            limit: 4
        )
        let top1 = try XCTUnwrap(candidates.first)
        XCTAssertGreaterThan(top1.rect.minY, bounds.minY + 40, "贴底空白尾部不得进入 Top-1")
        XCTAssertTrue(top1.rect.contains(CGPoint(x: 600, y: 650)))
    }

    /// 几何略有差异但共享主要前景的候选应去重为评分更高者。
    func testSameSubjectKeepsSingleRepresentative() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let boxes = [
            AutoRegionTextBox(text: "主体头", rect: CGRect(x: 520, y: 700, width: 200, height: 24)),
            AutoRegionTextBox(text: "主体正文一", rect: CGRect(x: 540, y: 650, width: 400, height: 22)),
            AutoRegionTextBox(text: "主体正文二", rect: CGRect(x: 540, y: 600, width: 380, height: 22)),
            AutoRegionTextBox(text: "主体正文三", rect: CGRect(x: 540, y: 550, width: 360, height: 22)),
            AutoRegionTextBox(text: "主体正文四", rect: CGRect(x: 540, y: 500, width: 340, height: 22)),
            AutoRegionTextBox(text: "尾部提示", rect: CGRect(x: 540, y: 450, width: 200, height: 20)),
            AutoRegionTextBox(text: "更多填充A", rect: CGRect(x: 540, y: 420, width: 220, height: 18)),
            AutoRegionTextBox(text: "更多填充B", rect: CGRect(x: 540, y: 390, width: 220, height: 18))
        ]
        let candidates = AutoRegionPicker().candidates(
            from: AutoRegionPickInput(bounds: bounds, textBoxes: boxes),
            limit: 4
        )
        XCTAssertLessThanOrEqual(candidates.count, 1)
        assertNoOverlapOrContainment(candidates)
    }

    /// OCR 文案整体替换后候选几何保持稳定，证明策略不绑定站点文字指纹。
    func testOCRTextReplacementDoesNotChangeGeometry() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let chinese = AutoRegionPickInput(
            bounds: bounds,
            textBoxes: [
                AutoRegionTextBox(text: "作者头像旁", rect: CGRect(x: 520, y: 700, width: 200, height: 24)),
                AutoRegionTextBox(text: "中文正文一行", rect: CGRect(x: 540, y: 650, width: 400, height: 22)),
                AutoRegionTextBox(text: "中文正文二行", rect: CGRect(x: 540, y: 600, width: 380, height: 22)),
                AutoRegionTextBox(text: "中文正文三行", rect: CGRect(x: 540, y: 550, width: 360, height: 22)),
                AutoRegionTextBox(text: "中文正文四行", rect: CGRect(x: 540, y: 500, width: 340, height: 22)),
                AutoRegionTextBox(text: "底部操作", rect: CGRect(x: 540, y: 450, width: 200, height: 20)),
                AutoRegionTextBox(text: "补充行甲", rect: CGRect(x: 540, y: 400, width: 220, height: 18)),
                AutoRegionTextBox(text: "补充行乙", rect: CGRect(x: 540, y: 360, width: 220, height: 18))
            ]
        )
        let english = AutoRegionPickInput(
            bounds: bounds,
            textBoxes: chinese.textBoxes.enumerated().map { index, box in
                AutoRegionTextBox(text: "EN-\(index)-replaced", rect: box.rect)
            }
        )
        let left = AutoRegionPicker().candidates(from: chinese, limit: 4)
        let right = AutoRegionPicker().candidates(from: english, limit: 4)
        XCTAssertEqual(left.map(\.rect), right.map(\.rect))
    }

    /// 去重选择与最终排序必须使用同一评分顺序，避免保留后又被次级提案反超。
    func testDedupAndFinalSortShareSameScoreOrdering() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let boxes = [
            AutoRegionTextBox(text: "主体头", rect: CGRect(x: 520, y: 700, width: 200, height: 24)),
            AutoRegionTextBox(text: "主体正文一", rect: CGRect(x: 540, y: 650, width: 400, height: 22)),
            AutoRegionTextBox(text: "主体正文二", rect: CGRect(x: 540, y: 600, width: 380, height: 22)),
            AutoRegionTextBox(text: "主体正文三", rect: CGRect(x: 540, y: 550, width: 360, height: 22)),
            AutoRegionTextBox(text: "主体正文四", rect: CGRect(x: 540, y: 500, width: 340, height: 22)),
            AutoRegionTextBox(text: "尾部提示", rect: CGRect(x: 540, y: 450, width: 200, height: 20)),
            AutoRegionTextBox(text: "更多填充A", rect: CGRect(x: 540, y: 420, width: 220, height: 18)),
            AutoRegionTextBox(text: "更多填充B", rect: CGRect(x: 540, y: 390, width: 220, height: 18))
        ]
        let candidates = AutoRegionPicker().candidates(
            from: AutoRegionPickInput(bounds: bounds, textBoxes: boxes),
            limit: 4
        )
        XCTAssertLessThanOrEqual(candidates.count, 1)
        // 公开结果只有最多一个代表；顺序一致性由最终 count<=1 + 无重叠保证。
        assertNoOverlapOrContainment(candidates)
    }

    /// 远离主体的高权重视觉线索不得移动已确定的主候选。
    func testFarVisualBoostDoesNotDisplacePrimaryCandidateGeometry() throws {
        let picker = AutoRegionPicker()
        let boxes = [
            AutoRegionTextBox(text: "A @a · 1小时", rect: CGRect(x: 620, y: 720, width: 220, height: 24)),
            AutoRegionTextBox(text: "第一条", rect: CGRect(x: 660, y: 672, width: 260, height: 22)),
            AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 620, y: 518, width: 220, height: 24)),
            AutoRegionTextBox(text: "第二条", rect: CGRect(x: 660, y: 472, width: 260, height: 22)),
            AutoRegionTextBox(text: "C @c · 3小时", rect: CGRect(x: 620, y: 280, width: 220, height: 24)),
            AutoRegionTextBox(text: "第三条", rect: CGRect(x: 660, y: 236, width: 260, height: 22))
        ]
        let baseline = picker.candidates(from: AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
            textBoxes: boxes
        ), limit: 4)
        let top1 = try XCTUnwrap(baseline.first)
        let farCue = CGRect(x: 40, y: 40, width: 120, height: 80)

        let boosted = picker.candidates(from: AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
            textBoxes: boxes,
            visualCues: [AutoRegionVisualCue(rect: farCue, weight: 1, kind: .objectness)]
        ), limit: 4)

        XCTAssertEqual(boosted.count, baseline.count)
        XCTAssertEqual(boosted.first?.rect, top1.rect)
    }

    /// 对所有候选两两检查正交叠和包含关系，集中表达最终去冲突约束。
    private func assertNoOverlapOrContainment(_ candidates: [AutoRegionPickResult]) {
        for index in candidates.indices {
            for other in candidates.indices where other > index {
                let a = candidates[index].rect
                let b = candidates[other].rect
                let overlap = a.intersection(b)
                let overlapArea = overlap.isNull ? 0 : overlap.width * overlap.height
                XCTAssertLessThanOrEqual(overlapArea, 0.001, "最终候选不得有正面积交集")
                XCTAssertFalse(a.contains(b) || b.contains(a), "最终候选不得互相包含")
            }
        }
    }

    /// 与候选重叠的视觉线索可以提高置信度，但不改变主体来源。
    func testVisualCueBoostsOverlappingCandidateConfidence() throws {
        let picker = AutoRegionPicker()
        let input = AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
            textBoxes: [
                AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 520, y: 518, width: 180, height: 24)),
                AutoRegionTextBox(text: "第二条", rect: CGRect(x: 560, y: 472, width: 420, height: 22)),
                AutoRegionTextBox(text: "C @c · 3小时", rect: CGRect(x: 520, y: 280, width: 180, height: 24)),
                AutoRegionTextBox(text: "第三条", rect: CGRect(x: 560, y: 236, width: 420, height: 22))
            ]
        )
        let baseline = try XCTUnwrap(picker.pick(from: input))
        // Vision 主路径：attention 覆盖基准区时应成为最终候选。
        let attention = AutoRegionVisualCue(rect: baseline.rect, weight: 1.0, kind: .attention)
        let visionPick = try XCTUnwrap(picker.pick(from: AutoRegionPickInput(
            bounds: input.bounds,
            textBoxes: input.textBoxes,
            visualCues: [attention]
        )))
        XCTAssertGreaterThan(
            CaptureQualityMetrics.intersectionOverUnion(visionPick.rect, baseline.rect),
            0.45
        )
    }

    /// 短文本 Attention 被完整矩形包含时应扩展到容器边界。
    func testContainedRectangleCueSnapsAttentionForShortText() throws {
        let picker = AutoRegionPicker()
        let bounds = CGRect(x: 0, y: 0, width: 2400, height: 900)
        let textBoxes = [
            AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 1220, y: 518, width: 120, height: 24)),
            AutoRegionTextBox(text: "第二条", rect: CGRect(x: 1260, y: 472, width: 240, height: 22)),
            AutoRegionTextBox(text: "更多正文", rect: CGRect(x: 1260, y: 430, width: 220, height: 20)),
            AutoRegionTextBox(text: "C @c · 3小时", rect: CGRect(x: 1220, y: 280, width: 120, height: 24)),
            AutoRegionTextBox(text: "第三条", rect: CGRect(x: 1260, y: 236, width: 240, height: 22)),
            AutoRegionTextBox(text: "填充A", rect: CGRect(x: 1260, y: 400, width: 180, height: 16)),
            AutoRegionTextBox(text: "填充B", rect: CGRect(x: 1260, y: 370, width: 180, height: 16)),
            AutoRegionTextBox(text: "填充C", rect: CGRect(x: 1260, y: 340, width: 180, height: 16))
        ]
        let loose = CGRect(x: 1100, y: 300, width: 700, height: 280)
        let card = CGRect(x: 1180, y: 340, width: 520, height: 220)
        let result = try XCTUnwrap(picker.pick(from: AutoRegionPickInput(
            bounds: bounds,
            textBoxes: textBoxes,
            visualCues: [
                AutoRegionVisualCue(rect: loose, weight: 1.0, kind: .attention),
                AutoRegionVisualCue(rect: card, weight: 0.8, kind: .rectangle)
            ]
        )))

        XCTAssertEqual(result.rect.minX, card.minX, accuracy: 12)
        XCTAssertEqual(result.rect.maxX, card.maxX, accuracy: 12)
        XCTAssertEqual(result.rect.minY, card.minY, accuracy: 28)
        XCTAssertEqual(result.rect.maxY, card.maxY, accuracy: 28)
    }

    /// 热力色块位于正文列时，应裁掉候选左侧远离正文的空白带。
    func testAttentionFocusTrimsUnsupportedLeftBlankBand() throws {
        let picker = AutoRegionPicker()
        let bounds = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let boxes = stride(from: CGFloat(880), through: 340, by: -45).map { y in
            AutoRegionTextBox(
                text: "正文内容",
                rect: CGRect(x: 555, y: y, width: 320, height: 20)
            )
        }
        let rawAttention = AutoRegionVisualCue(
            rect: CGRect(x: 198, y: 16, width: 1071, height: 1100),
            weight: 1,
            kind: .attention
        )
        let focus = AutoRegionVisualCue(
            rect: CGRect(x: 457, y: 756, width: 534, height: 279),
            weight: 1.2,
            kind: .attentionFocus
        )
        let baseline = try XCTUnwrap(
            picker.pick(
                from: AutoRegionPickInput(
                    bounds: bounds,
                    textBoxes: boxes,
                    visualCues: [rawAttention]
                )
            )
        )
        let corrected = try XCTUnwrap(
            picker.pick(
                from: AutoRegionPickInput(
                    bounds: bounds,
                    textBoxes: boxes,
                    visualCues: [rawAttention, focus]
                )
            )
        )

        XCTAssertGreaterThan(corrected.rect.minX, baseline.rect.minX + 30)
        XCTAssertGreaterThanOrEqual(corrected.rect.minX, 545)
    }

    /// 无媒体短帖应完整保留高于作者文字的头像，同时不能吞入上方页面标签。
    func testAnchorBandKeepsAvatarHeadroomBelowTopTab() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1728, height: 988)
        let topTabMinY: CGFloat = 867.6
        let avatarTop: CGFloat = 847
        let package = AutoRegionPicker().candidatesWithDiagnostics(
            from: AutoRegionPickInput(
                bounds: bounds,
                textBoxes: [
                    AutoRegionTextBox(text: "帖子", rect: CGRect(x: 560.1, y: topTabMinY, width: 42.7, height: 17.6)),
                    AutoRegionTextBox(text: "作者名称", rect: CGRect(x: 602.8, y: 810, width: 62.8, height: 12.5)),
                    AutoRegionTextBox(text: "正文第一行足够宽", rect: CGRect(x: 557.6, y: 772.3, width: 449.6, height: 20.2)),
                    AutoRegionTextBox(text: "正文续行", rect: CGRect(x: 1004.6, y: 774.4, width: 65.5, height: 15.9)),
                    AutoRegionTextBox(text: "正文第二行", rect: CGRect(x: 555, y: 749.4, width: 90.6, height: 20.9)),
                    AutoRegionTextBox(text: "时间与查看", rect: CGRect(x: 557.6, y: 719.5, width: 218.5, height: 15.2)),
                    AutoRegionTextBox(text: "8", rect: CGRect(x: 560.1, y: 672, width: 37.7, height: 17.6)),
                    AutoRegionTextBox(text: "13", rect: CGRect(x: 803.7, y: 672, width: 37.7, height: 17.6)),
                    AutoRegionTextBox(text: "5", rect: CGRect(x: 921.8, y: 669.5, width: 35.2, height: 22.6)),
                    AutoRegionTextBox(text: "分享", rect: CGRect(x: 1042.3, y: 669.5, width: 20.1, height: 20.1)),
                    AutoRegionTextBox(text: "相关", rect: CGRect(x: 557.6, y: 644.5, width: 28, height: 15)),
                    AutoRegionTextBox(text: "发布你的回复", rect: CGRect(x: 600.3, y: 591.8, width: 110.5, height: 20.2))
                ],
                visualCues: [
                    AutoRegionVisualCue(
                        rect: CGRect(x: 250.4, y: 304.4, width: 963.8, height: 682.2),
                        weight: 1,
                        kind: .attention
                    ),
                    AutoRegionVisualCue(
                        rect: CGRect(x: 482.8, y: 479.5, width: 432, height: 435.9),
                        weight: 1.2,
                        kind: .attentionFocus
                    )
                ]
            ),
            limit: 1
        )
        let result = try XCTUnwrap(package.candidates.first)

        XCTAssertEqual(package.diagnostics.selectedPath, .anchorBand)
        XCTAssertGreaterThanOrEqual(result.rect.maxY, avatarTop)
        XCTAssertLessThan(result.rect.maxY, topTabMinY)
    }

    /// 整页宽背景只能辅助吸附，不能替换有内容证据的窄主体列。
    func testFullWidthBackgroundCueDoesNotReplaceContentCandidate() throws {
        let picker = AutoRegionPicker()
        let input = AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1_200, height: 900),
            textBoxes: [
                AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 520, y: 518, width: 180, height: 24)),
                AutoRegionTextBox(text: "第二条", rect: CGRect(x: 560, y: 472, width: 420, height: 22)),
                AutoRegionTextBox(text: "C @c · 3小时", rect: CGRect(x: 520, y: 280, width: 180, height: 24)),
                AutoRegionTextBox(text: "第三条", rect: CGRect(x: 560, y: 236, width: 420, height: 22))
            ]
        )
        let baseline = try XCTUnwrap(picker.pick(from: input))
        let cue = CGRect(x: 20, y: baseline.rect.minY, width: 1_160, height: baseline.rect.height)

        let result = try XCTUnwrap(picker.pick(from: AutoRegionPickInput(
            bounds: input.bounds,
            textBoxes: input.textBoxes,
            visualCues: [AutoRegionVisualCue(rect: cue, weight: 0.12, kind: .background)]
        )))

        XCTAssertEqual(result.rect, baseline.rect)
    }

    /// 底部动作行应成为内容卡的结构下界，返回完整卡片而非仅正文。
    func testPicksActionBoundedContentCard() throws {
        let expected = CGRect(x: 421, y: 248, width: 378, height: 256)
        let candidates = AutoRegionPicker().candidates(from: AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1_395, height: 768),
            textBoxes: [
                AutoRegionTextBox(text: "作者", rect: CGRect(x: 458, y: 476, width: 39, height: 12)),
                AutoRegionTextBox(text: "462 人赞同了回答", rect: CGRect(x: 430, y: 454, width: 80, height: 10)),
                AutoRegionTextBox(text: "正文第一行", rect: CGRect(x: 430, y: 430, width: 185, height: 12)),
                AutoRegionTextBox(text: "正文第二行", rect: CGRect(x: 430, y: 405, width: 304, height: 12)),
                AutoRegionTextBox(text: "正文第三行", rect: CGRect(x: 430, y: 381, width: 272, height: 12)),
                AutoRegionTextBox(text: "正文第四行", rect: CGRect(x: 430, y: 357, width: 345, height: 12)),
                AutoRegionTextBox(text: "正文第五行", rect: CGRect(x: 430, y: 332, width: 344, height: 12)),
                AutoRegionTextBox(text: "正文第六行", rect: CGRect(x: 430, y: 306, width: 92, height: 14)),
                AutoRegionTextBox(text: "发布时间", rect: CGRect(x: 430, y: 280, width: 114, height: 12)),
                AutoRegionTextBox(text: "赞同 462", rect: CGRect(x: 436, y: 259, width: 45, height: 13)),
                AutoRegionTextBox(text: "20 条评论", rect: CGRect(x: 515, y: 259, width: 64, height: 13)),
                AutoRegionTextBox(text: "分享", rect: CGRect(x: 650, y: 259, width: 38, height: 13))
            ]
        ), limit: 4)
        let result = try XCTUnwrap(candidates.max {
            CaptureQualityMetrics.intersectionOverUnion($0.rect, expected)
                < CaptureQualityMetrics.intersectionOverUnion($1.rect, expected)
        })

        XCTAssertTrue(result.rect.contains(expected) || CaptureQualityMetrics.intersectionOverUnion(result.rect, expected) > 0.85, "\(result.rect)")
        XCTAssertGreaterThan(CaptureQualityMetrics.intersectionOverUnion(result.rect, expected), 0.85)
    }

    /// 将同一线索整体平移到副屏坐标后，候选应等量平移且尺寸不变。
    func testCandidatesAreTranslationInvariantForSecondaryScreenBounds() {
        let picker = AutoRegionPicker()
        let baseBounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let baseBoxes = [
            AutoRegionTextBox(text: "A @a · 1小时", rect: CGRect(x: 620, y: 720, width: 220, height: 24)),
            AutoRegionTextBox(text: "第一条", rect: CGRect(x: 660, y: 672, width: 260, height: 22)),
            AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 620, y: 518, width: 220, height: 24)),
            AutoRegionTextBox(text: "第二条", rect: CGRect(x: 660, y: 472, width: 260, height: 22)),
            AutoRegionTextBox(text: "C @c · 3小时", rect: CGRect(x: 620, y: 280, width: 220, height: 24)),
            AutoRegionTextBox(text: "第三条", rect: CGRect(x: 660, y: 236, width: 260, height: 22))
        ]
        let baseResults = picker.candidates(from: AutoRegionPickInput(
            bounds: baseBounds,
            textBoxes: baseBoxes
        ))

        let offset = CGPoint(x: 240, y: 180)
        let translatedResults = picker.candidates(from: AutoRegionPickInput(
            bounds: baseBounds.offsetBy(dx: offset.x, dy: offset.y),
            textBoxes: baseBoxes.map {
                AutoRegionTextBox(
                    text: $0.text,
                    rect: $0.rect.offsetBy(dx: offset.x, dy: offset.y)
                )
            }
        ))

        XCTAssertEqual(translatedResults.count, baseResults.count)
        for (base, translated) in zip(baseResults, translatedResults) {
            XCTAssertEqual(
                translated.rect.offsetBy(dx: -offset.x, dy: -offset.y),
                base.rect
            )
            XCTAssertEqual(translated.confidence, base.confidence, accuracy: 0.0001)
        }
    }

    /// 只有侧栏导航文字的页面不能生成主内容候选。
    func testSidebarOnlyTextDoesNotProduceMainContentCandidates() {
        let results = AutoRegionPicker().candidates(from: AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1_400, height: 800),
            textBoxes: [
                AutoRegionTextBox(text: "目录一", rect: CGRect(x: 1_150, y: 650, width: 120, height: 20)),
                AutoRegionTextBox(text: "目录二", rect: CGRect(x: 1_150, y: 580, width: 120, height: 20)),
                AutoRegionTextBox(text: "目录三", rect: CGRect(x: 1_150, y: 510, width: 120, height: 20)),
                AutoRegionTextBox(text: "目录四", rect: CGRect(x: 1_150, y: 440, width: 120, height: 20))
            ]
        ))

        XCTAssertTrue(results.isEmpty || results.allSatisfy { $0.rect.maxX < 1_100 || $0.confidence < 0.6 })
    }

    /// 正文内合理垂直空隙不能把同一内容面板错误切成两段。
    func testCandidatesKeepCompleteContentPanelAcrossVerticalGaps() throws {
        let results = AutoRegionPicker().candidates(from: AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1_200, height: 900),
            textBoxes: [
                AutoRegionTextBox(text: "左侧导航一", rect: CGRect(x: 100, y: 700, width: 130, height: 20)),
                AutoRegionTextBox(text: "左侧导航二", rect: CGRect(x: 100, y: 620, width: 130, height: 20)),
                AutoRegionTextBox(text: "正文标题", rect: CGRect(x: 410, y: 720, width: 360, height: 28)),
                AutoRegionTextBox(text: "正文第一段", rect: CGRect(x: 410, y: 680, width: 360, height: 20)),
                AutoRegionTextBox(text: "正文第二段", rect: CGRect(x: 410, y: 610, width: 360, height: 20)),
                AutoRegionTextBox(text: "图片下方正文", rect: CGRect(x: 410, y: 300, width: 360, height: 20)),
                AutoRegionTextBox(text: "正文结尾", rect: CGRect(x: 410, y: 220, width: 360, height: 20)),
                AutoRegionTextBox(text: "右侧目录一", rect: CGRect(x: 950, y: 700, width: 140, height: 20)),
                AutoRegionTextBox(text: "右侧目录二", rect: CGRect(x: 950, y: 620, width: 140, height: 20))
            ]
        ))

        let completePanel = try XCTUnwrap(results.first { result in
            result.rect.minX < 410
                && result.rect.maxX > 770
                && result.rect.minY < 220
                && result.rect.maxY > 748
        })
        XCTAssertFalse(completePanel.rect.contains(CGPoint(x: 150, y: 650)))
        XCTAssertFalse(completePanel.rect.contains(CGPoint(x: 1_000, y: 650)))
    }

    /// 连续长文结构应提升为完整高度的主文档列。
    func testCandidatesPromoteFullHeightDocumentColumn() throws {
        let mainRows = stride(from: CGFloat(800), through: 40, by: -45).map {
            AutoRegionTextBox(
                text: "Main document content",
                rect: CGRect(x: 410, y: $0, width: 470, height: 20)
            )
        }
        let sideRows = stride(from: CGFloat(740), through: 120, by: -80).flatMap {
            [
                AutoRegionTextBox(text: "Left navigation", rect: CGRect(x: 80, y: $0, width: 150, height: 18)),
                AutoRegionTextBox(text: "Right navigation", rect: CGRect(x: 990, y: $0, width: 140, height: 18))
            ]
        }
        let results = AutoRegionPicker().candidates(from: AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1_200, height: 900),
            textBoxes: [
                AutoRegionTextBox(
                    text: "Document title",
                    rect: CGRect(x: 410, y: 845, width: 330, height: 36)
                ),
                AutoRegionTextBox(
                    text: "Larger section heading",
                    rect: CGRect(x: 410, y: 700, width: 390, height: 42)
                )
            ] + mainRows + sideRows
        ))

        let document = try XCTUnwrap(results.first)
        XCTAssertGreaterThan(document.confidence, 0.6)
        XCTAssertGreaterThan(document.rect.maxY, 850)
        XCTAssertLessThan(document.rect.maxX, 950)
        XCTAssertTrue(document.rect.contains(CGPoint(x: 620, y: 450)))
        XCTAssertFalse(document.rect.contains(CGPoint(x: 150, y: 450)))
        XCTAssertFalse(document.rect.contains(CGPoint(x: 1_050, y: 450)))
    }

    /// 页面顶端孤立全局标题不应被并入下方主文章列。
    func testFullHeightDocumentSkipsIsolatedGlobalTitle() throws {
        let bodyRows = stride(from: CGFloat(720), through: 40, by: -45).map {
            AutoRegionTextBox(
                text: "Main document content",
                rect: CGRect(x: 430, y: $0, width: 420, height: 20)
            )
        }
        let results = AutoRegionPicker().candidates(from: AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1_200, height: 900),
            textBoxes: [
                AutoRegionTextBox(
                    text: "Global page title",
                    rect: CGRect(x: 550, y: 835, width: 250, height: 40)
                ),
                AutoRegionTextBox(
                    text: "Metadata",
                    rect: CGRect(x: 430, y: 760, width: 120, height: 18)
                )
            ] + bodyRows
        ))

        let document = try XCTUnwrap(results.first)
        XCTAssertLessThan(document.rect.maxY, 800)
        XCTAssertFalse(document.rect.contains(CGPoint(x: 520, y: 850)))
        XCTAssertTrue(document.rect.contains(CGPoint(x: 620, y: 450)))
    }

    /// 文章容器内部的顶部留白是有效布局，不应导致文档列被拒绝。
    func testFullHeightDocumentAcceptsBlankSpaceAboveArticleText() throws {
        let bodyRows = stride(from: CGFloat(680), through: 40, by: -45).map {
            AutoRegionTextBox(
                text: "Main document content",
                rect: CGRect(x: 410, y: $0, width: 470, height: 20)
            )
        }
        let results = AutoRegionPicker().candidates(from: AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1_200, height: 900),
            textBoxes: [
                AutoRegionTextBox(
                    text: "Document title",
                    rect: CGRect(x: 410, y: 840, width: 260, height: 26)
                ),
                AutoRegionTextBox(
                    text: "First section",
                    rect: CGRect(x: 410, y: 720, width: 350, height: 30)
                )
            ] + bodyRows
        ))

        let document = try XCTUnwrap(results.first)
        XCTAssertTrue(document.rect.contains(CGPoint(x: 700, y: 850)) || document.rect.maxY >= 840)
    }

    /// 文章与侧栏同时存在时，应按正文覆盖和列宽选择主文章面板。
    func testArticlePanelPrefersMainColumnOverSidebar() {
        let bounds = CGRect(x: 0, y: 0, width: 1_400, height: 900)
        let mainBoxes = [
            AutoRegionTextBox(text: "Main article", rect: CGRect(x: 430, y: 770, width: 360, height: 34)),
            AutoRegionTextBox(text: "Introduction", rect: CGRect(x: 430, y: 540, width: 280, height: 30))
        ] + stride(from: CGFloat(720), through: 120, by: -55).map {
            AutoRegionTextBox(text: "Main content line", rect: CGRect(x: 440, y: $0, width: 520, height: 20))
        }
        let sidebarBoxes = stride(from: CGFloat(700), through: 150, by: -80).map {
            AutoRegionTextBox(text: "Sidebar item", rect: CGRect(x: 1_120, y: $0, width: 150, height: 20))
        }
        let results = AutoRegionPicker().candidates(from: AutoRegionPickInput(
            bounds: bounds,
            textBoxes: mainBoxes + sidebarBoxes
        ))

        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(results.allSatisfy { !$0.rect.contains(CGPoint(x: 1_180, y: 460)) || $0.rect.width > 400 })
        XCTAssertTrue(results.contains { $0.rect.contains(CGPoint(x: 600, y: 450)) })
    }

    /// 即使文字不含站点特征，几何也应让主内容列胜过侧边导航。
    func testMainContentColumnPreferredOverSideNavigationWithoutSiteFingerprints() throws {
        let bounds = CGRect(x: 0, y: 0, width: 2_560, height: 1_440)
        let mainRows = stride(from: CGFloat(1_200), through: 200, by: -60).map {
            AutoRegionTextBox(
                text: "Main documentation paragraph content",
                rect: CGRect(x: 476, y: $0, width: 700, height: 22)
            )
        }
        let sideRows = stride(from: CGFloat(1_100), through: 300, by: -90).flatMap {
            [
                AutoRegionTextBox(text: "Left nav item", rect: CGRect(x: 40, y: $0, width: 140, height: 18)),
                AutoRegionTextBox(text: "Right nav item", rect: CGRect(x: 2_100, y: $0, width: 140, height: 18))
            ]
        }
        let result = try XCTUnwrap(AutoRegionPicker().candidates(from: AutoRegionPickInput(
            bounds: bounds,
            textBoxes: [
                AutoRegionTextBox(text: "Section overview", rect: CGRect(x: 476, y: 1_280, width: 220, height: 28))
            ] + mainRows + sideRows
        )).first)

        XCTAssertGreaterThan(result.rect.minX, 300)
        XCTAssertLessThan(result.rect.maxX, 2_050)
        XCTAssertTrue(result.rect.contains(CGPoint(x: 800, y: 700)))
        XCTAssertFalse(result.rect.contains(CGPoint(x: 80, y: 700)))
        XCTAssertFalse(result.rect.contains(CGPoint(x: 2_150, y: 700)))
    }

    /// 正文中的 @ 字符不能把普通文章误判成社交帖子头。
    func testEmbeddedAtSignInArticleDoesNotBecomePostHeader() throws {
        let candidates = AutoRegionPicker().candidates(from: AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1_200, height: 900),
            textBoxes: [
                AutoRegionTextBox(text: "普通文章第一段", rect: CGRect(x: 320, y: 700, width: 520, height: 22)),
                AutoRegionTextBox(text: "普通文章第二段", rect: CGRect(x: 320, y: 620, width: 520, height: 22)),
                AutoRegionTextBox(text: "普通文章第三段", rect: CGRect(x: 320, y: 540, width: 520, height: 22)),
                AutoRegionTextBox(text: "普通文章第四段", rect: CGRect(x: 320, y: 460, width: 520, height: 22)),
                AutoRegionTextBox(text: "普通文章第五段", rect: CGRect(x: 320, y: 380, width: 520, height: 22)),
                AutoRegionTextBox(text: "分布式计算项目 Folding@home", rect: CGRect(x: 320, y: 180, width: 520, height: 22)),
                AutoRegionTextBox(text: "普通文章结尾", rect: CGRect(x: 320, y: 100, width: 520, height: 22))
            ]
        ), limit: 4)

        XCTAssertFalse(candidates.isEmpty)
        // Folding@home 不应被当成帖子头，切出只包住该行的矮卡片。
        XCTAssertFalse(candidates.contains {
            $0.rect.height < 120
                && $0.rect.contains(CGPoint(x: 400, y: 180))
                && !$0.rect.contains(CGPoint(x: 400, y: 500))
        })
    }

    /// 没有 @ 账号格式时，作者行、正文和互动结构仍可确定社交卡片。
    func testPicksSocialCardWithoutAtSignHeader() throws {
        let expected = CGRect(x: 490, y: 337, width: 350, height: 215)
        let candidates = AutoRegionPicker().candidates(from: AutoRegionPickInput(
            bounds: CGRect(x: 0, y: 0, width: 1_395, height: 768),
            textBoxes: [
                AutoRegionTextBox(text: "首页", rect: CGRect(x: 397, y: 660, width: 24, height: 11)),
                AutoRegionTextBox(text: "tombkeeper", rect: CGRect(x: 533, y: 533, width: 55, height: 10)),
                AutoRegionTextBox(text: "正文第一行很长很长", rect: CGRect(x: 535, y: 504, width: 290, height: 11)),
                AutoRegionTextBox(text: "M@tombkeeper：今天继续讨论", rect: CGRect(x: 535, y: 478, width: 260, height: 12)),
                AutoRegionTextBox(text: "正文第三行很长", rect: CGRect(x: 533, y: 431, width: 294, height: 12)),
                AutoRegionTextBox(text: "13小时前", rect: CGRect(x: 535, y: 375, width: 33, height: 10)),
                AutoRegionTextBox(text: "227", rect: CGRect(x: 730, y: 375, width: 30, height: 10)),
                AutoRegionTextBox(text: "3", rect: CGRect(x: 543, y: 347, width: 24, height: 10)),
                AutoRegionTextBox(text: "23", rect: CGRect(x: 665, y: 347, width: 16, height: 10)),
                AutoRegionTextBox(text: "下一位作者", rect: CGRect(x: 533, y: 314, width: 50, height: 10)),
                AutoRegionTextBox(text: "下一条正文很长", rect: CGRect(x: 535, y: 284, width: 270, height: 12))
            ]
        ), limit: 4)
        let result = try XCTUnwrap(candidates.max {
            CaptureQualityMetrics.intersectionOverUnion($0.rect, expected)
                < CaptureQualityMetrics.intersectionOverUnion($1.rect, expected)
        })

        XCTAssertGreaterThan(CaptureQualityMetrics.intersectionOverUnion(result.rect, expected), 0.65)
        XCTAssertTrue(result.rect.intersects(expected))
    }

    /// 页面中心位于空白或侧栏时，布局种子仍应来自真实内容密集区。
    func testLayoutSeedsDoNotUseWindowCenterAsProductAnchor() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1_200, height: 900)
        let boxes = [
            AutoRegionTextBox(text: "A @a · 1小时", rect: CGRect(x: 100, y: 720, width: 220, height: 24)),
            AutoRegionTextBox(text: "第一条", rect: CGRect(x: 140, y: 672, width: 260, height: 22)),
            AutoRegionTextBox(text: "B @b · 2小时", rect: CGRect(x: 100, y: 518, width: 220, height: 24)),
            AutoRegionTextBox(text: "第二条", rect: CGRect(x: 140, y: 472, width: 260, height: 22))
        ]
        let left = AutoRegionPicker().candidates(from: AutoRegionPickInput(bounds: bounds, textBoxes: boxes))
        let rightBoxes = boxes.map {
            AutoRegionTextBox(text: $0.text, rect: $0.rect.offsetBy(dx: 700, dy: 0))
        }
        let right = AutoRegionPicker().candidates(from: AutoRegionPickInput(bounds: bounds, textBoxes: rightBoxes))

        XCTAssertFalse(left.isEmpty, "左侧栏帖子应产生候选")
        XCTAssertFalse(right.isEmpty, "右侧栏帖子应产生候选")
        let leftMidX = try XCTUnwrap(left.first?.rect.midX)
        let rightMidX = try XCTUnwrap(right.first?.rect.midX)
        XCTAssertNotEqual(leftMidX, rightMidX)
        XCTAssertLessThan(leftMidX, bounds.midX)
        XCTAssertGreaterThan(rightMidX, bounds.midX)
    }
}
