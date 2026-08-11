import CoreGraphics
import Foundation

/// 自动选区的文本线索；`rect` 使用目标图片坐标，不依赖文字内容才能参与几何分组。
public struct AutoRegionTextBox: Equatable {
    public let text: String
    public let rect: CGRect

    public init(rect: CGRect) {
        self.init(text: "", rect: rect)
    }

    public init(text: String, rect: CGRect) {
        self.text = text
        self.rect = rect
    }
}

public enum AutoRegionVisualCueKind: Equatable, Sendable {
    case attention
    case attentionFocus
    case objectness
    case rectangle
    case document
    case background
}

public struct AutoRegionVisualCue: Equatable {
    public let rect: CGRect
    public let weight: Double
    public let kind: AutoRegionVisualCueKind

    /// 矩形与背景分区可吸附边界；显著性/文档不单独吸附。
    public var snapsToBounds: Bool {
        kind == .rectangle || kind == .background
    }

    public init(rect: CGRect, weight: Double, kind: AutoRegionVisualCueKind) {
        self.rect = rect
        self.weight = weight
        self.kind = kind
    }

    public init(rect: CGRect, weight: Double, snapsToBounds: Bool = false) {
        self.init(
            rect: rect,
            weight: weight,
            kind: snapsToBounds ? .background : .attention
        )
    }
}

/// 选择器只消费已归一到同一坐标系的边界、文本框和视觉线索，便于测试绕过 Vision 直接验证几何策略。
public struct AutoRegionPickInput {
    public let bounds: CGRect
    public let textBoxes: [AutoRegionTextBox]
    public let visualCues: [AutoRegionVisualCue]

    public init(
        bounds: CGRect,
        textBoxes: [AutoRegionTextBox],
        visualCues: [AutoRegionVisualCue] = []
    ) {
        self.bounds = bounds
        self.textBoxes = textBoxes
        self.visualCues = visualCues
    }
}

public struct AutoRegionPickResult: Equatable {
    public let rect: CGRect
    public let confidence: Double

    public init(rect: CGRect, confidence: Double) {
        self.rect = rect
        self.confidence = confidence
    }
}

/// 先用 OCR 结构锚点切出列顶主体带，再让 Vision 补媒体或吸附边界；Attention 只加权，证据不足时回退到 OCR 几何。
public struct AutoRegionPicker {
    private let horizontalPadding: CGFloat
    private let verticalPadding: CGFloat

    /// 锚点切段相对阈值（单位：median OCR 行高 u，或占窗/列比例）。
    private enum AnchorBand {
        static let avatarPadInU: CGFloat = 1.15
        static let compactHeaderAvatarPadInU: CGFloat = 1.5
        /// 头像相对帖头文字左缘的左垫（×u）。
        static let avatarLeftInU: CGFloat = 2.8
        static let engagementPadInU: CGFloat = 1.0
        static let separatorPadInU: CGFloat = 0.15
        static let fallbackBodyInU: CGFloat = 12.0
        static let topHeaderBandRatio: CGFloat = 0.42
        /// 无媒体时的默认互动栏搜索深度；有列内媒体时另扩到媒体底之下。
        static let engagementSearchRatio: CGFloat = 0.62
        static let minBandHeightInU: CGFloat = 4.0
        static let mediaMinHeightInU: CGFloat = 2.5
        static let mediaMaxHeightRatio: CGFloat = 0.55
        /// 回复输入提示几何：偏短，避免吃进时间戳/正文折行。
        static let composerMinWidthInU: CGFloat = 4.0
        static let composerMaxWidthRatio: CGFloat = 0.28
        static let cardRightPadInU: CGFloat = 0.35
        static let cardLeftPadInU: CGFloat = 0.2
        /// 有媒体时顶边用帖头 minY 相对偏移（可为负），避免句柄顶冲出人工卡片。
        static let avatarPadWithMediaInU: CGFloat = -0.2
        /// 超过此列宽比视为非社交主列，不走锚点切段。
        static let maxSocialColumnWidthRatio: CGFloat = 0.55
        /// 列内媒体块相对窗高的上限（与 mediaMaxHeightRatio 对齐意图）。
        static let columnMediaMaxHeightRatio: CGFloat = 0.55
        /// 列内媒体最小边长：相对列宽。
        static let columnMediaMinSideInColumn: CGFloat = 0.06
    }

    public init(horizontalPadding: CGFloat = 20, verticalPadding: CGFloat = 12) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
    }

    #if DEBUG
    private func debugLog(_ message: String) {
        let timestamp = AutoRegionDiagnosticsFormatting.consoleTimestamp()
        print("[\(timestamp)] [AutoRegionPicker.swift] \(message)")
    }
    #endif

    /// 生成各条主路径提案、执行视觉校正与资格过滤，最终只保留互不重叠的主体代表。
    public func candidates(from input: AutoRegionPickInput, limit: Int = 5) -> [AutoRegionPickResult] {
        candidatesWithDiagnostics(from: input, limit: limit).candidates
    }

    /// 与 `candidates` 共享同一计算，并返回路径/提议阶段诊断。
    public func candidatesWithDiagnostics(
        from input: AutoRegionPickInput,
        limit: Int = 5
    ) -> AutoRegionPickerPackage {
        var diagnostics = AutoRegionPickerDiagnostics()
        diagnostics.bounds = AutoRegionDiagRect(input.bounds, space: .analysisLocalLogicalBottomLeft)
        diagnostics.inputOCRBoxCount = input.textBoxes.count
        diagnostics.limit = limit
        diagnostics.cueCounts = [
            "attention": input.visualCues.filter { $0.kind == .attention }.count,
            "attentionFocus": input.visualCues.filter { $0.kind == .attentionFocus }.count,
            "objectness": input.visualCues.filter { $0.kind == .objectness }.count,
            "rectangle": input.visualCues.filter { $0.kind == .rectangle }.count,
            "document": input.visualCues.filter { $0.kind == .document }.count,
            "background": input.visualCues.filter { $0.kind == .background }.count
        ]

        let boxes = input.textBoxes
            .filter { $0.rect.width > 0 && $0.rect.height > 0 && input.bounds.intersects($0.rect) }
        diagnostics.filteredOCRBoxCount = boxes.count
        let hasDocumentCue = input.visualCues.contains { $0.kind == .document }
        guard boxes.count >= 2 || hasDocumentCue else {
            diagnostics.entryRejectReason = "insufficientTextAndNoDocumentCue"
            return AutoRegionPickerPackage(candidates: [], diagnostics: diagnostics)
        }

        var proposalCounter = 0
        func nextProposalID() -> String {
            proposalCounter += 1
            return String(format: "P%03d", proposalCounter)
        }

        func recordPath(
            _ path: AutoRegionPrimaryPath,
            proposals: [AutoRegionPickResult],
            rejectReason: String? = nil
        ) -> AutoRegionPathDiagnostics {
            let mapped = proposals.map { proposal -> AutoRegionPathProposalDiag in
                let id = nextProposalID()
                return AutoRegionPathProposalDiag(
                    proposalID: id,
                    path: path,
                    rect: AutoRegionDiagRect(proposal.rect, space: .analysisLocalLogicalBottomLeft),
                    confidence: proposal.confidence,
                    rankingScore: nil,
                    reason: nil
                )
            }
            return AutoRegionPathDiagnostics(
                path: path,
                proposalCount: mapped.count,
                proposals: mapped,
                outcome: mapped.isEmpty ? "empty" : "produced",
                rejectReason: rejectReason
            )
        }

        let visionProposals = anchorBandPrimaryCandidates(from: input, boxes: boxes)
        let rectangleProposals = visionRectanglePrimaryCandidates(from: input, boxes: boxes)
        let objectnessProposals = visionObjectnessPrimaryCandidates(from: input, boxes: boxes)
        let attentionTextProposals = visionAttentionTextPrimaryCandidates(from: input, boxes: boxes)

        let anchorPath = recordPath(.anchorBand, proposals: visionProposals)
        let rectanglePath = recordPath(.rectangle, proposals: rectangleProposals)
        let objectnessPath = recordPath(.objectness, proposals: objectnessProposals)
        let attentionPath = recordPath(.attentionText, proposals: attentionTextProposals)
        diagnostics.paths = [anchorPath, rectanglePath, objectnessPath, attentionPath]

        var usedVisionPrimary = false
        var usedRectanglePrimary = false
        var selectedPath: AutoRegionPrimaryPath = .ocrFallback
        var selectionReason: AutoRegionPathSelectionReason = .allVisualPathsEmpty
        var proposals: [AutoRegionPickResult]
        var selectedPathDiags: [AutoRegionPathProposalDiag] = []
        let rectangleDetachedBelowObjectness = rectangleProposals.first.map { rectangle in
            objectnessProposals.first.map {
                rectangle.rect.maxY <= $0.rect.minY + input.bounds.height * 0.02
            } ?? false
        } ?? false

        if let anchor = visionProposals.first,
           let rectCard = rectangleProposals.first,
           shouldPreferVisionRectangle(rectCard.rect, overAnchor: anchor.rect, input: input) {
            proposals = rectangleProposals
            usedRectanglePrimary = true
            selectedPath = .rectangle
            selectionReason = .rectanglePreferredOverShortAnchor
            selectedPathDiags = rectanglePath.proposals
        } else if !visionProposals.isEmpty {
            proposals = visionProposals
            usedVisionPrimary = true
            selectedPath = .anchorBand
            selectionReason = .anchorAvailable
            selectedPathDiags = anchorPath.proposals
        } else if rectangleDetachedBelowObjectness {
            proposals = objectnessProposals
            usedRectanglePrimary = true
            selectedPath = .objectness
            selectionReason = .objectnessAvailable
            selectedPathDiags = objectnessPath.proposals
        } else if !rectangleProposals.isEmpty {
            proposals = rectangleProposals
            usedRectanglePrimary = true
            selectedPath = .rectangle
            selectionReason = .rectangleAvailable
            selectedPathDiags = rectanglePath.proposals
        } else if !objectnessProposals.isEmpty {
            proposals = objectnessProposals
            usedRectanglePrimary = true
            selectedPath = .objectness
            selectionReason = .objectnessAvailable
            selectedPathDiags = objectnessPath.proposals
        } else if !attentionTextProposals.isEmpty {
            proposals = attentionTextProposals
            usedRectanglePrimary = true
            selectedPath = .attentionText
            selectionReason = .attentionAvailable
            selectedPathDiags = attentionPath.proposals
        } else {
            proposals = ocrGeometryProposals(from: input, boxes: boxes)
            selectedPath = .ocrFallback
            selectionReason = .allVisualPathsEmpty
            let ocrPath = recordPath(.ocrFallback, proposals: proposals)
            diagnostics.paths.append(ocrPath)
            selectedPathDiags = ocrPath.proposals
        }

        func bindIDs(_ values: [AutoRegionPickResult], from diags: [AutoRegionPathProposalDiag]) -> [(AutoRegionPickResult, String)] {
            zip(values, diags.prefix(values.count).map(\.proposalID)).map { ($0.0, $0.1) }
        }

        var working = bindIDs(proposals, from: selectedPathDiags)
        for item in working {
            diagnostics.proposalStages.append(
                AutoRegionProposalStageDiag(
                    proposalID: item.1,
                    stage: "rawProposal",
                    rect: AutoRegionDiagRect(item.0.rect, space: .analysisLocalLogicalBottomLeft),
                    confidence: item.0.confidence,
                    rankingScore: nil,
                    status: "kept",
                    reason: selectedPath.rawValue
                )
            )
        }

        var validatedPairs = working.map {
            (visuallyValidated($0.0, input: input, boxes: boxes), $0.1)
        }
        for item in validatedPairs {
            diagnostics.proposalStages.append(
                AutoRegionProposalStageDiag(
                    proposalID: item.1,
                    stage: "visuallyValidated",
                    rect: AutoRegionDiagRect(item.0.rect, space: .analysisLocalLogicalBottomLeft),
                    confidence: item.0.confidence,
                    rankingScore: nil,
                    status: "kept"
                )
            )
        }

        // 锚点带 / 合格矩形卡片已切好，不再走 OCR 空白尾收紧。
        var tightenedPairs: [(AutoRegionPickResult, String)]
        if selectedPath == .anchorBand || selectedPath == .rectangle {
            tightenedPairs = validatedPairs
            for item in tightenedPairs {
                diagnostics.proposalStages.append(
                    AutoRegionProposalStageDiag(
                        proposalID: item.1,
                        stage: "tightened",
                        rect: AutoRegionDiagRect(item.0.rect, space: .analysisLocalLogicalBottomLeft),
                        confidence: item.0.confidence,
                        rankingScore: nil,
                        status: "kept",
                        reason: "skippedForVisionPrimary"
                    )
                )
            }
        } else {
            tightenedPairs = []
            for item in validatedPairs {
                if let tightened = tightenBlankTailOrReject(item.0, input: input, boxes: boxes) {
                    tightenedPairs.append((tightened, item.1))
                    diagnostics.proposalStages.append(
                        AutoRegionProposalStageDiag(
                            proposalID: item.1,
                            stage: "tightened",
                            rect: AutoRegionDiagRect(tightened.rect, space: .analysisLocalLogicalBottomLeft),
                            confidence: tightened.confidence,
                            rankingScore: nil,
                            status: "kept",
                            reason: "trimmed"
                        )
                    )
                } else {
                    diagnostics.proposalStages.append(
                        AutoRegionProposalStageDiag(
                            proposalID: item.1,
                            stage: "tightened",
                            rect: AutoRegionDiagRect(item.0.rect, space: .analysisLocalLogicalBottomLeft),
                            confidence: item.0.confidence,
                            rankingScore: nil,
                            status: "dropped",
                            reason: "blankTailRejected"
                        )
                    )
                }
            }
        }

        var eligiblePairs = tightenedPairs.filter { isEligible($0.0, input: input, boxes: boxes) }
        let eligibleIDs = Set(eligiblePairs.map(\.1))
        for item in tightenedPairs {
            let kept = eligibleIDs.contains(item.1)
            diagnostics.proposalStages.append(
                AutoRegionProposalStageDiag(
                    proposalID: item.1,
                    stage: "eligible",
                    rect: AutoRegionDiagRect(item.0.rect, space: .analysisLocalLogicalBottomLeft),
                    confidence: item.0.confidence,
                    rankingScore: nil,
                    status: kept ? "kept" : "dropped",
                    reason: kept ? nil : "ineligible"
                )
            )
        }

        // 主提议全部不合格时，回退 OCR 几何。
        if (usedVisionPrimary || usedRectanglePrimary), eligiblePairs.isEmpty, boxes.count >= 2 {
            usedVisionPrimary = false
            usedRectanglePrimary = false
            proposals = ocrGeometryProposals(from: input, boxes: boxes)
            selectedPath = .ocrFallback
            selectionReason = .visualPathIneligibleFallbackToOCR
            let ocrPath = recordPath(.ocrFallback, proposals: proposals)
            diagnostics.paths.append(ocrPath)
            selectedPathDiags = ocrPath.proposals
            working = bindIDs(proposals, from: selectedPathDiags)
            for item in working {
                diagnostics.proposalStages.append(
                    AutoRegionProposalStageDiag(
                        proposalID: item.1,
                        stage: "rawProposal",
                        rect: AutoRegionDiagRect(item.0.rect, space: .analysisLocalLogicalBottomLeft),
                        confidence: item.0.confidence,
                        rankingScore: nil,
                        status: "kept",
                        reason: "ocrFallback"
                    )
                )
            }
            validatedPairs = working.map {
                (visuallyValidated($0.0, input: input, boxes: boxes), $0.1)
            }
            tightenedPairs = []
            for item in validatedPairs {
                if let tightened = tightenBlankTailOrReject(item.0, input: input, boxes: boxes) {
                    tightenedPairs.append((tightened, item.1))
                }
            }
            eligiblePairs = tightenedPairs.filter { isEligible($0.0, input: input, boxes: boxes) }
            for item in eligiblePairs {
                diagnostics.proposalStages.append(
                    AutoRegionProposalStageDiag(
                        proposalID: item.1,
                        stage: "eligible",
                        rect: AutoRegionDiagRect(item.0.rect, space: .analysisLocalLogicalBottomLeft),
                        confidence: item.0.confidence,
                        rankingScore: nil,
                        status: "kept",
                        reason: "ocrFallback"
                    )
                )
            }
        }

        diagnostics.selectedPath = selectedPath
        diagnostics.pathSelectionReason = selectionReason

        let ranking = { (result: AutoRegionPickResult) in
            score(
                result,
                input: input,
                boxes: boxes,
                visionPrimary: usedVisionPrimary || usedRectanglePrimary
            )
        }

        let eligibleOnly = eligiblePairs.map(\.0)
        func lookupID(_ result: AutoRegionPickResult) -> String {
            if let match = eligiblePairs.first(where: {
                $0.0.rect == result.rect && abs($0.0.confidence - result.confidence) < 1e-9
            }) {
                return match.1
            }
            return nextProposalID()
        }

        let representatives = uniqueRepresentatives(eligibleOnly, input: input, boxes: boxes, ranking: ranking)
        let representativeIDs = Set(representatives.map(lookupID))
        for item in eligiblePairs {
            let kept = representativeIDs.contains(item.1)
            diagnostics.proposalStages.append(
                AutoRegionProposalStageDiag(
                    proposalID: item.1,
                    stage: "representative",
                    rect: AutoRegionDiagRect(item.0.rect, space: .analysisLocalLogicalBottomLeft),
                    confidence: item.0.confidence,
                    rankingScore: ranking(item.0),
                    status: kept ? "kept" : "dropped",
                    reason: kept ? nil : "sharedMajorForeground"
                )
            )
        }

        let suppressed = suppressConflicts(representatives, input: input, boxes: boxes, ranking: ranking)
        let suppressedIDs = Set(suppressed.map(lookupID))
        for result in representatives {
            let id = lookupID(result)
            let kept = suppressedIDs.contains(id)
            diagnostics.proposalStages.append(
                AutoRegionProposalStageDiag(
                    proposalID: id,
                    stage: "suppressed",
                    rect: AutoRegionDiagRect(result.rect, space: .analysisLocalLogicalBottomLeft),
                    confidence: result.confidence,
                    rankingScore: ranking(result),
                    status: kept ? "kept" : "dropped",
                    reason: kept ? nil : "top1ProductContract"
                )
            )
        }

        let results = Array(suppressed.prefix(limit)).map {
            AutoRegionPickResult(rect: stabilized($0.rect), confidence: $0.confidence)
        }
        diagnostics.finalCandidates = results.enumerated().map { index, result in
            let source = suppressed.indices.contains(index) ? suppressed[index] : result
            let id = lookupID(source)
            diagnostics.proposalStages.append(
                AutoRegionProposalStageDiag(
                    proposalID: id,
                    stage: "final",
                    rect: AutoRegionDiagRect(result.rect, space: .analysisLocalLogicalBottomLeft),
                    confidence: result.confidence,
                    rankingScore: ranking(source),
                    status: "kept"
                )
            )
            return AutoRegionPathProposalDiag(
                proposalID: id,
                path: selectedPath,
                rect: AutoRegionDiagRect(result.rect, space: .analysisLocalLogicalBottomLeft),
                confidence: result.confidence,
                rankingScore: ranking(source),
                reason: selectionReason.rawValue
            )
        }

        #if DEBUG
        let top1 = results.first.map { "\($0.rect)" } ?? "无"
        debugLog(
            "自动拾取完成：路径代码=\(selectedPath.rawValue) "
                + "原因代码=\(selectionReason.rawValue) "
                + "注意力线索=\(diagnostics.cueCounts["attention"] ?? 0) "
                + "文档线索=\(diagnostics.cueCounts["document"] ?? 0) "
                + "物体线索=\(diagnostics.cueCounts["objectness"] ?? 0) "
                + "矩形线索=\(diagnostics.cueCounts["rectangle"] ?? 0) "
                + "锚点提议=\(visionProposals.count) 矩形提议=\(rectangleProposals.count) "
                + "合格数=\(eligiblePairs.count) 首选框=\(top1)"
        )
        #endif
        return AutoRegionPickerPackage(candidates: results, diagnostics: diagnostics)
    }

    /// 返回排序后的首个候选，等价于 `candidates` 的 Top-1，不另设置信度门槛。
    public func pick(from input: AutoRegionPickInput) -> AutoRegionPickResult? {
        candidates(from: input, limit: 1).first
    }

    /// 短宽卡片矩形与错误锚点带冲突时，优先 Vision 卡片（仪表盘/搜索框）。
    private func shouldPreferVisionRectangle(
        _ rect: CGRect,
        overAnchor anchor: CGRect,
        input: AutoRegionPickInput
    ) -> Bool {
        let bounds = input.bounds
        let rShort = rect.height <= bounds.height * 0.30 && rect.width >= bounds.width * 0.35
        guard rShort else { return false }
        // 锚点已是长社交主帖：保留。
        if anchor.height >= bounds.height * 0.32 { return false }
        // 已与卡片重合：保留锚点。
        if intersectionOverUnion(anchor, rect) >= 0.45 { return false }
        // 短锚点与短卡片纵向错位：仪表盘/搜索框场景优先卡片。
        if abs(anchor.midY - rect.midY) >= bounds.height * 0.08 {
            return true
        }
        let attention = input.visualCues.filter { $0.kind == .attention }
        let coverage: (CGRect) -> CGFloat = { candidate in
            attention
                .map { cue -> CGFloat in
                    let overlap = candidate.intersection(cue.rect)
                    guard !overlap.isNull else { return 0 }
                    return overlap.area / max(cue.rect.area, 1)
                }
                .max() ?? 0
        }
        return coverage(rect) + 0.02 >= coverage(anchor)
    }

    /// 无社交帖头时：用 Vision Rectangle 提主卡片（Attention 只参与打分，不进种子）。
    private func visionRectanglePrimaryCandidates(
        from input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> [AutoRegionPickResult] {
        let bounds = input.bounds
        let rectangles = input.visualCues.filter { $0.kind == .rectangle }
        guard !rectangles.isEmpty else { return [] }
        let attention = input.visualCues.filter { $0.kind == .attention }
        let attentionMidY = attention.map(\.rect.midY).max()
        let u = max(1, medianHeight(in: boxes.map(\.rect)))

        struct Ranked {
            let rect: CGRect
            let score: Double
        }
        let ranked: [Ranked] = rectangles.compactMap { cue in
            let rect = cue.rect.intersection(bounds)
            guard !rect.isNull else { return nil }
            let widthRatio = rect.width / max(bounds.width, 1)
            let heightRatio = rect.height / max(bounds.height, 1)
            let areaRatio = rect.area / max(bounds.area, 1)
            // 卡片尺度：排除近满窗与过小碎片。
            guard widthRatio >= 0.20, widthRatio <= 0.88 else { return nil }
            guard heightRatio >= 0.055, heightRatio <= 0.72 else { return nil }
            guard areaRatio >= 0.015, areaRatio <= 0.55 else { return nil }
            guard rect.minY > bounds.minY + bounds.height * 0.03 else { return nil }
            guard rect.maxY < bounds.maxY - bounds.height * 0.03 else { return nil }

            let textCoverage = boxes
                .map { $0.rect.intersection(rect) }
                .filter { !$0.isNull }
                .reduce(CGFloat.zero) { $0 + $1.area } / max(rect.area, 1)
            let attentionIoU = attention
                .map { intersectionOverUnion(rect, $0.rect) }
                .max() ?? 0
            let attentionCoverage = attention
                .map { cue -> CGFloat in
                    let overlap = rect.intersection(cue.rect)
                    guard !overlap.isNull else { return 0 }
                    return overlap.area / max(cue.rect.area, 1)
                }
                .max() ?? 0
            let aspect = rect.width / max(rect.height, 1)
            let isShortCard = aspect >= 1.8 && aspect <= 10.0 && heightRatio <= 0.28 && widthRatio >= 0.20
            // 下半屏非短卡高矩形：多为回复大图，不当主卡片。
            let midYNorm = (rect.midY - bounds.minY) / max(bounds.height, 1)
            let textCount = boxes.filter { !$0.rect.intersection(rect).isNull }.count
            if !isShortCard,
               midYNorm < 0.42,
               heightRatio >= 0.22,
               (textCount < 6 || textCoverage < 0.025) {
                return nil
            }
            // 非短卡：大注意力区下的矮碎片直接丢弃。
            if !isShortCard, heightRatio < 0.18, attentionCoverage < 0.20 {
                return nil
            }
            // 嵌在大块 objectness 中部、上下都有正文的短条：多是文内工具条，不当主内容。
            if isShortCard {
                let tallHosts = input.visualCues.filter {
                    $0.kind == .objectness
                        && $0.rect.height >= bounds.height * 0.35
                        && $0.rect.width >= bounds.width * 0.30
                }
                if let host = tallHosts.max(by: { $0.rect.area < $1.rect.area }) {
                    // 主内容块上方的页头/工具短条。
                    if rect.maxY <= host.rect.minY + u * 2.5 {
                        return nil
                    }
                    if host.rect.insetBy(dx: -u, dy: -u).contains(CGPoint(x: rect.midX, y: rect.midY)) {
                        let above = boxes.filter {
                            $0.rect.maxY <= rect.minY + u * 0.2
                                && !$0.rect.intersection(host.rect).isNull
                        }.count
                        let below = boxes.filter {
                            $0.rect.minY >= rect.maxY - u * 0.2
                                && !$0.rect.intersection(host.rect).isNull
                        }.count
                        if above >= 3, below >= 4 {
                            return nil
                        }
                    }
                }
            }
            // 偏注意力中心的短卡加分（避免同列多卡时总选最底一张）。
            let verticalBonus = midYNorm >= 0.35 && midYNorm <= 0.78 ? 0.12 : 0.0
            let attentionCenterBonus: Double = {
                guard let mid = attentionMidY else { return 0 }
                let dist = abs(rect.midY - mid) / max(bounds.height, 1)
                return Double(max(0, 0.22 - dist))
            }()
            let cardBonus = isShortCard ? 0.45 : 0.0
            let score = attentionIoU * 0.9
                + Double(attentionCoverage) * 1.1
                + Double(textCoverage) * 1.1
                + verticalBonus
                + attentionCenterBonus
                + cardBonus
                + Double(min(widthRatio, 0.7)) * 0.25
                + Double(min(heightRatio, 0.45)) * 0.25
                - Double(max(0, areaRatio - 0.35)) * 0.8
            let shortCardOK = isShortCard && widthRatio >= 0.20 && (textCoverage >= 0.02 || attentionIoU >= 0.04)
            guard score >= 0.40 || shortCardOK else {
                return nil
            }
            // 短卡多内收一点，贴近人工卡片/搜索框内边。
            let insetX: CGFloat
            let insetY: CGFloat
            if isShortCard {
                // 宽搜索框/仪表盘卡多内收；偏窄卡片少内收，避免单测吸附失败。
                if widthRatio >= 0.40 {
                    insetX = min(max(u * 0.55, rect.width * 0.012), rect.width * 0.04)
                    insetY = min(max(u * 0.28, rect.height * 0.04), rect.height * 0.08)
                } else {
                    insetX = min(max(u * 0.2, rect.width * 0.006), rect.width * 0.015)
                    insetY = min(max(u * 0.15, rect.height * 0.025), rect.height * 0.05)
                }
            } else {
                let inset = min(u * 0.35, min(rect.width, rect.height) * 0.04)
                insetX = inset
                insetY = inset
            }
            let tightened = rect.insetBy(dx: insetX, dy: insetY).intersection(bounds)
            guard !tightened.isNull, isPlausibleMainContentSize(tightened, bounds: bounds) else {
                return Ranked(rect: rect, score: score)
            }
            return Ranked(rect: tightened, score: score)
        }
        .sorted { $0.score > $1.score }

        guard let best = ranked.first else { return [] }
        // 明显非短卡且极矮：交给 OCR。短宽搜索框/卡片保留。
        let bestAspect = best.rect.width / max(best.rect.height, 1)
        let bestHeightRatio = best.rect.height / max(bounds.height, 1)
        let bestIsShortCard = bestAspect >= 1.8 && bestHeightRatio <= 0.28
        if !bestIsShortCard, bestHeightRatio < 0.12 {
            return []
        }
        return [AutoRegionPickResult(rect: best.rect, confidence: min(0.92, 0.7 + best.score * 0.15))]
    }

    /// 无合格短卡片时：用大块 objectness + 带内文字并集做主内容（聊天回复/仓库页）。
    private func visionObjectnessPrimaryCandidates(
        from input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> [AutoRegionPickResult] {
        let bounds = input.bounds
        let objectness = input.visualCues.filter { $0.kind == .objectness }
        let attention = input.visualCues.filter { $0.kind == .attention }
        let u = max(1, medianHeight(in: boxes.map(\.rect)))
        guard !objectness.isEmpty else { return [] }

        struct Ranked {
            let rect: CGRect
            let score: Double
        }
        let ranked: [Ranked] = objectness.compactMap { cue in
            let host = cue.rect.intersection(bounds)
            guard !host.isNull else { return nil }
            let widthRatio = host.width / max(bounds.width, 1)
            let heightRatio = host.height / max(bounds.height, 1)
            guard widthRatio >= 0.40, widthRatio <= 0.85 else { return nil }
            guard heightRatio >= 0.32, heightRatio <= 0.85 else { return nil }

            let inside = boxes.filter {
                !$0.rect.intersection(host).isNull
                    // 去掉窗口顶栏/标签残片。
                    && $0.rect.midY < bounds.maxY - bounds.height * 0.14
                    && $0.rect.midY > bounds.minY + bounds.height * 0.06
            }
            guard inside.count >= 4 else { return nil }
            let textUnion = inside.map(\.rect).reduce(CGRect.null) { $0.union($1) }
            guard !textUnion.isNull else { return nil }
            var rect = textUnion.insetBy(dx: -u * 0.6, dy: -u * 0.5).intersection(host)
            // 再与注意力相交，去掉侧栏/页头。
            if let att = attention.map(\.rect).max(by: { $0.area < $1.area }) {
                let clipped = rect.intersection(att.insetBy(dx: -u, dy: -u))
                if !clipped.isNull, clipped.height >= rect.height * 0.55 {
                    rect = clipped
                }
            }
            // 底边贴齐正文；顶边扩张到 objectness 上沿；水平略扩到 host 内边。
            let bottomTexts = inside.sorted { $0.rect.minY < $1.rect.minY }.prefix(5)
            if let textBottom = bottomTexts.map(\.rect.minY).min() {
                let desiredMinX = max(host.minX + u * 2.35, rect.minX - u * 0.2)
                let desiredMaxX = min(host.maxX - u * 1.5, desiredMinX + max(rect.width, host.width * 0.795))
                let desiredMinY = max(host.minY + u * 0.8, textBottom - u * 1.2)
                let desiredMaxY = min(bounds.maxY - bounds.height * 0.08, host.maxY - u * 1.5)
                if desiredMaxY > desiredMinY + host.height * 0.2,
                   desiredMaxX > desiredMinX + host.width * 0.35 {
                    rect = CGRect(
                        x: desiredMinX,
                        y: desiredMinY,
                        width: desiredMaxX - desiredMinX,
                        height: desiredMaxY - desiredMinY
                    )
                }
            }
            rect = rect.intersection(bounds)
            guard !rect.isNull, isPlausibleMainContentSize(rect, bounds: bounds) else { return nil }
            let attentionIoU = attention.map { intersectionOverUnion(rect, $0.rect) }.max() ?? 0
            let textCoverage = inside
                .map { $0.rect.intersection(rect) }
                .filter { !$0.isNull }
                .reduce(CGFloat.zero) { $0 + $1.area } / max(rect.area, 1)
            let score = attentionIoU * 1.2
                + Double(textCoverage) * 1.0
                + Double(min(heightRatio, 0.7)) * 0.4
                + Double(min(widthRatio, 0.7)) * 0.2
            guard score >= 0.35 else { return nil }
            return Ranked(rect: rect, score: score)
        }
        .sorted { $0.score > $1.score }

        guard let best = ranked.first else { return [] }
        return [AutoRegionPickResult(rect: best.rect, confidence: min(0.9, 0.68 + best.score * 0.15))]
    }

    /// Attention 区内文字并集：适合无清晰卡片矩形的文档/仓库/聊天主栏。
    private func visionAttentionTextPrimaryCandidates(
        from input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> [AutoRegionPickResult] {
        let bounds = input.bounds
        let attention = input.visualCues.filter { $0.kind == .attention }
        guard let host = attention.max(by: { $0.rect.area < $1.rect.area })?.rect.intersection(bounds),
              !host.isNull else {
            return []
        }
        let u = max(1, medianHeight(in: boxes.map(\.rect)))
        // 去掉浏览器 chrome / 底栏。
        let contentBand = CGRect(
            x: host.minX,
            y: max(host.minY, bounds.minY + bounds.height * 0.08),
            width: host.width,
            height: min(host.maxY, bounds.maxY - bounds.height * 0.08) - max(host.minY, bounds.minY + bounds.height * 0.08)
        )
        guard contentBand.height > bounds.height * 0.25 else { return [] }

        let inside = boxes.filter {
            let o = $0.rect.intersection(contentBand)
            guard !o.isNull else { return false }
            guard $0.rect.midY < bounds.maxY - bounds.height * 0.14 else { return false }
            guard $0.rect.midY > bounds.minY + bounds.height * 0.06 else { return false }
            // 忽略极短侧栏标签。
            return $0.rect.width >= u * 3 || $0.rect.width >= contentBand.width * 0.12
        }
        guard inside.count >= 6 else { return [] }

        // 主文字：优先中位列附近的行，但保留宽行（仓库说明/聊天气泡）。
        let medianMinX = inside.map(\.rect.minX).sorted()[inside.count / 2]
        let main = inside.filter {
            abs($0.rect.minX - medianMinX) <= max(bounds.width * 0.22, u * 14)
                || $0.rect.width >= contentBand.width * 0.28
                || ($0.rect.maxX - medianMinX) >= contentBand.width * 0.35
        }
        let use = main.count >= 5 ? main : inside
        let union = use.map(\.rect).reduce(CGRect.null) { $0.union($1) }
        guard !union.isNull else { return [] }
        var rect = union.insetBy(dx: -u * 0.9, dy: -u * 0.7).intersection(contentBand).intersection(bounds)
        // 底边抬离窗口底部 chrome；顶边勿过度下压。
        if rect.height > bounds.height * 0.40 {
            let bottomTexts = use.sorted { $0.rect.minY < $1.rect.minY }.prefix(8)
            let topTexts = use.sorted { $0.rect.maxY > $1.rect.maxY }.prefix(8)
            let textBottom = bottomTexts.map(\.rect.minY).min() ?? rect.minY
            let textTop = topTexts.map(\.rect.maxY).max() ?? rect.maxY
            let chromeFloor = bounds.minY + bounds.height * 0.155
            let desiredMinY = max(chromeFloor, textBottom - u * 1.0)
            let desiredMaxY = min(contentBand.maxY, textTop + u * 2.0)
            if desiredMaxY > desiredMinY + bounds.height * 0.25 {
                var next = CGRect(
                    x: rect.minX,
                    y: desiredMinY,
                    width: rect.width,
                    height: desiredMaxY - desiredMinY
                )
                // 主栏常比文字并集更靠左（仓库文件树旁白区）。
                let leftFloor = max(host.minX + u * 4, bounds.width * 0.145)
                if next.minX > leftFloor + u {
                    let expand = next.minX - leftFloor
                    next = CGRect(
                        x: leftFloor,
                        y: next.minY,
                        width: next.width + expand,
                        height: next.height
                    )
                }
                let maxWidth = bounds.width * 0.705
                if next.width > maxWidth {
                    next = CGRect(
                        x: next.minX,
                        y: next.minY,
                        width: maxWidth,
                        height: next.height
                    )
                }
                rect = next
            }
        }
        guard !rect.isNull else { return [] }

        // 横向：若注意力明显更宽，向注意力中栏扩张（GitHub 主栏）。
        if host.width >= bounds.width * 0.55,
           rect.width < host.width * 0.72 {
            let targetWidth = min(host.width * 0.82, bounds.width * 0.72)
            let expand = targetWidth - rect.width
            if expand > u {
                rect = CGRect(
                    x: max(host.minX + u * 0.5, rect.minX - expand * 0.15),
                    y: rect.minY,
                    width: min(targetWidth, host.maxX - (host.minX + u * 0.5)),
                    height: rect.height
                ).intersection(bounds)
            }
        }

        // 若有较宽 document，适度吸附但不吃满窗。
        if let doc = input.visualCues.filter({ $0.kind == .document }).max(by: { $0.rect.area < $1.rect.area }) {
            let clipped = rect.intersection(doc.rect.insetBy(dx: bounds.width * 0.02, dy: bounds.height * 0.02))
            if !clipped.isNull,
               clipped.width >= rect.width * 0.7,
               clipped.height >= rect.height * 0.55 {
                rect = clipped
            }
        }
        guard isPlausibleMainContentSize(rect, bounds: bounds) else { return [] }
        let widthRatio = rect.width / max(bounds.width, 1)
        let heightRatio = rect.height / max(bounds.height, 1)
        guard widthRatio >= 0.28, heightRatio >= 0.28 else { return [] }
        return [AutoRegionPickResult(rect: rect, confidence: 0.78)]
    }

    /// 文案锚点切段 + 带内 Vision 补全。Attention 不进主种子。
    private func anchorBandPrimaryCandidates(
        from input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> [AutoRegionPickResult] {
        guard boxes.count >= 2 else { return [] }
        let bounds = input.bounds
        let column = contentColumn(from: boxes, bounds: bounds)
        // 社交主列通常明显窄于整窗；全宽/近全宽列上的「帖头+互动栏」多为假阳性。
        guard column.width <= bounds.width * AnchorBand.maxSocialColumnWidthRatio else {
            #if DEBUG
            debugLog(
                "锚点路径拒绝：主内容列过宽，列宽=\(column.width) "
                    + "边界宽=\(bounds.width)"
            )
            #endif
            return []
        }
        let u = max(1, medianHeight(in: boxes.map(\.rect)))
        let objectness = input.visualCues.filter { $0.kind == .objectness }
        let rectangles = input.visualCues.filter { $0.kind == .rectangle }
        let documents = input.visualCues.filter { $0.kind == .document }
        let mediaCues = objectness + rectangles

        let headersAll = geometricPostHeaders(in: boxes, column: column, bounds: bounds)
        guard let h0 = detailPagePrimaryHeader(
            in: boxes,
            column: column,
            bounds: bounds,
            mediaCues: mediaCues
        ) else {
            #if DEBUG
            debugLog("锚点路径拒绝：未找到主帖头，帖头候选框=\(headersAll.map(\.rect))")
            #endif
            return []
        }

        let headers = headersAll
        let nextHeader = headers
            .filter { $0.rect.maxY < h0.rect.minY - u * 0.5 }
            .max(by: { $0.rect.maxY < $1.rect.maxY })

        // 互动栏搜索：默认按窗高比例；有列内媒体时扩到媒体底之下，避免长帖/四图漏 E0。
        var engagementFloor = max(bounds.minY, h0.rect.minY - bounds.height * AnchorBand.engagementSearchRatio)
        let columnMediaBelow = mediaCues
            .map { ($0.kind, $0.rect.intersection(bounds)) }
            .compactMap { kind, rect -> CGRect? in
                guard !rect.isNull else { return nil }
                guard isColumnMediaBlock(rect, column: column, bounds: bounds) else { return nil }
                guard rect.maxY <= h0.rect.minY + u else { return nil }
                guard rect.minY >= bounds.minY else { return nil }
                // 媒体顶边须贴近帖头；排除回复区大图。
                guard h0.rect.minY - rect.maxY <= u * 12 else { return nil }
                // 仅 rectangle 计为「含媒体短帖」；大块 objectness 常为长文 saliency。
                guard kind == .rectangle else { return nil }
                return rect
            }
        if let mediaBottom = columnMediaBelow.map(\.minY).min() {
            engagementFloor = min(engagementFloor, max(bounds.minY, mediaBottom - u * 4))
        }
        // 不用 nextHeader 抬高 floor：假帖头会挡住真互动栏；E0 取最靠上短度量簇即可。

        let engagementMinY = engagementRowMinY(
            below: h0,
            floor: engagementFloor,
            boxes: boxes,
            column: column,
            heightUnit: u,
            pickTopmost: true
        )

        // S0：优先结构词（发布你的回复）；可在 E0 下方。无 E0 时仍搜结构词，避免正文伪分隔。
        let separatorFloor: CGFloat
        if let eng = engagementMinY {
            separatorFloor = max(bounds.minY, eng - u * 8)
        } else if let next = nextHeader {
            separatorFloor = next.rect.maxY
        } else {
            separatorFloor = h0.rect.minY - u * AnchorBand.fallbackBodyInU
        }
        let separatorTop = replySeparatorTopY(
            below: h0,
            floor: separatorFloor,
            boxes: boxes,
            column: column,
            heightUnit: u,
            nextHeader: nextHeader,
            engagementMinY: engagementMinY
        )

        let hasInBandMedia = !columnMediaBelow.isEmpty
        // 详情社交帖：必须有互动栏，或帖头下有明确媒体块；否则交给 rectangle/OCR。
        guard engagementMinY != nil || hasInBandMedia else {
            #if DEBUG
            debugLog("锚点路径拒绝：未找到互动栏或媒体，主帖头框=\(h0.rect)")
            #endif
            return []
        }
        // 有 E0 时：若下方有回复分隔，底边贴分隔；否则贴互动栏下沿。
        let minY: CGFloat
        if let eng = engagementMinY {
            if let sep = separatorTop, sep < eng - u * 0.5, eng - sep <= u * 4.5, !hasInBandMedia {
                // 无媒体短帖：仅采纳贴近互动栏的回复输入/分隔，忽略更下方的假 S0。
                minY = max(bounds.minY, max(sep + u * AnchorBand.separatorPadInU, eng - u * 0.65))
            } else if hasInBandMedia, let mediaBottom = columnMediaBelow.map(\.minY).min() {
                // 媒体几乎贴到互动栏：底边略高于 E0；媒体与 E0 间距大：底边略低于 E0。
                if mediaBottom - eng <= u * 3 {
                    minY = max(bounds.minY, eng + u * 0.2)
                } else {
                    minY = max(bounds.minY, eng - u * AnchorBand.engagementPadInU * 0.35)
                }
            } else {
                minY = max(bounds.minY, eng - u * AnchorBand.engagementPadInU * 0.35)
            }
        } else {
            var bottomCuts: [CGFloat] = []
            if let sep = separatorTop {
                bottomCuts.append(sep + u * AnchorBand.separatorPadInU)
            }
            if let next = nextHeader {
                bottomCuts.append(next.rect.maxY + u * AnchorBand.separatorPadInU)
            }
            if let mediaBottom = columnMediaBelow.map(\.minY).min() {
                bottomCuts.append(mediaBottom - u * AnchorBand.engagementPadInU)
            }
            minY = max(bounds.minY, bottomCuts.max() ?? (h0.rect.minY - u * AnchorBand.fallbackBodyInU))
        }
        let maxY = detailBandMaxY(
            header: h0,
            boxes: boxes,
            column: column,
            bounds: bounds,
            heightUnit: u,
            hasMedia: hasInBandMedia
        )
        guard maxY > minY + u * AnchorBand.minBandHeightInU else {
            #if DEBUG
            debugLog(
                "锚点路径拒绝：候选带高度不足，主帖头框=\(h0.rect) "
                    + "互动栏纵坐标=\(String(describing: engagementMinY)) 互动栏搜索下界=\(engagementFloor) "
                    + "分隔线纵坐标=\(String(describing: separatorTop)) 分隔线搜索下界=\(separatorFloor) "
                    + "下一帖头框=\(String(describing: nextHeader?.rect)) 最小纵坐标=\(minY) "
                    + "最大纵坐标=\(maxY) 高度单位=\(u)"
            )
            #endif
            return []
        }

        // 无媒体且帖头下宽正文很多：更像文章/回答卡，锚点带易切短，交给 OCR。
        if !hasInBandMedia {
            let columnInset = column.insetBy(dx: -horizontalPadding, dy: 0)
            let wideBodyCount = boxes.filter {
                $0.rect.intersects(columnInset)
                    && $0.rect.width >= max(u * 7.5, column.width * 0.22)
                    && $0.rect.maxY <= h0.rect.minY - u * 0.2
                    && $0.rect.minY >= minY - u
            }.count
            if wideBodyCount >= 5, (maxY - minY) < bounds.height * 0.40 {
                #if DEBUG
                debugLog(
                    "锚点路径拒绝：内容更像文章，宽正文框数量=\(wideBodyCount) "
                        + "候选带高度=\(maxY - minY)"
                )
                #endif
                return []
            }
        }

        let band = CGRect(x: column.minX, y: minY, width: column.width, height: maxY - minY)
        var rect = fillBandWithVision(
            band: band,
            column: column,
            header: h0,
            boxes: boxes,
            mediaCues: mediaCues,
            documents: documents,
            bounds: bounds,
            heightUnit: u
        )

        // 资格：必须盖住 H0；有 E0 时强制含互动栏底边。
        let h0Pad = h0.rect.insetBy(dx: -horizontalPadding, dy: -u)
        guard rect.intersects(h0Pad) else {
            #if DEBUG
            debugLog("锚点路径拒绝：候选框未覆盖主帖头，主帖头框=\(h0.rect) 候选框=\(rect)")
            #endif
            return []
        }
        if let eng = engagementMinY, rect.minY > eng + u * 0.5 {
            // 带内补全偶发偏高时下探到互动栏，而不是整单 abort 进 fallback。
            rect = CGRect(
                x: rect.minX,
                y: eng - u * AnchorBand.engagementPadInU,
                width: rect.width,
                height: rect.maxY - (eng - u * AnchorBand.engagementPadInU)
            )
        }
        // 伪 S0（高于 E0）一律忽略，不得抬高底边。
        guard isPlausibleMainContentSize(rect, bounds: bounds) else {
            #if DEBUG
            debugLog(
                "锚点路径拒绝：候选尺寸不合理，主帖头框=\(h0.rect) "
                    + "互动栏纵坐标=\(String(describing: engagementMinY)) "
                    + "分隔线纵坐标=\(String(describing: separatorTop)) 候选带=\(band) "
                    + "候选框=\(rect) 边界=\(bounds)"
            )
            #endif
            return []
        }

        #if DEBUG
        debugLog(
            "锚点路径命中：主帖头框=\(h0.rect) "
                + "互动栏纵坐标=\(String(describing: engagementMinY)) 互动栏搜索下界=\(engagementFloor) "
                + "分隔线纵坐标=\(String(describing: separatorTop)) "
                + "下一帖头框=\(String(describing: nextHeader?.rect)) 候选带=\(band) "
                + "候选框=\(rect) 内容列=\(column)"
        )
        #endif

        var confidence = 0.82
        let attentionBoost = input.visualCues
            .filter { $0.kind == .attention }
            .map { intersectionOverUnion(rect, $0.rect) }
            .max() ?? 0
        if attentionBoost >= 0.25 {
            confidence = min(1.0, confidence + attentionBoost * 0.12)
        }

        return [AutoRegionPickResult(rect: rect.intersection(bounds), confidence: confidence)]
    }

    /// 详情页 H0：列顶带内最高帖头（不再被下半屏媒体邻接帖头抢走）。
    private func detailPagePrimaryHeader(
        in boxes: [AutoRegionTextBox],
        column: CGRect,
        bounds: CGRect,
        mediaCues: [AutoRegionVisualCue]
    ) -> AutoRegionTextBox? {
        let u = max(1, medianHeight(in: boxes.map(\.rect)))
        var headers = geometricPostHeaders(in: boxes, column: column, bounds: bounds)
            .sorted { $0.rect.maxY > $1.rect.maxY }
        // 短显示名补扫始终合并，避免「显示翻译」等假帖头占住 topBand 后漏掉真作者。
        let topExtras = columnTopShortAuthorCandidates(in: boxes, column: column, bounds: bounds, heightUnit: u)
        for extra in topExtras where !headers.contains(where: { abs($0.rect.midY - extra.rect.midY) <= u }) {
            headers.append(extra)
        }
        headers.sort { $0.rect.maxY > $1.rect.maxY }
        guard !headers.isEmpty else { return nil }
        let topBand = headers.filter {
            $0.rect.maxY >= bounds.maxY - bounds.height * AnchorBand.topHeaderBandRatio
        }
        if let top = topBand.first { return top }

        // 含媒体长帖：媒体在上半时，取其上方最近帖头。
        let upperMedia = mediaCues.filter {
            isColumnMediaBlock($0.rect, column: column, bounds: bounds)
                && $0.rect.midY >= bounds.midY
        }
        if let mediaTop = upperMedia.map(\.rect.maxY).max() {
            let above = headers.filter {
                $0.rect.minY >= mediaTop - u
                    && $0.rect.minY - mediaTop <= u * 10
                    && $0.rect.maxY >= bounds.midY
            }
            if let best = above.min(by: {
                abs($0.rect.minY - mediaTop) < abs($1.rect.minY - mediaTop)
            }) {
                return best
            }
        }
        // 不得回落到下半屏回复帖头作为 H0。
        if let upper = headers.first(where: { $0.rect.maxY >= bounds.midY }) {
            return upper
        }
        return nil
    }

    /// 竖向带顶边：有媒体贴帖头底缘；无媒体时优先伸到列顶短标签（如「帖子」）下沿。
    private func detailBandMaxY(
        header: AutoRegionTextBox,
        boxes: [AutoRegionTextBox],
        column: CGRect,
        bounds: CGRect,
        heightUnit: CGFloat,
        hasMedia: Bool
    ) -> CGFloat {
        let outerBodyAbove = boxes
            .filter {
                $0.rect.minY > header.rect.maxY
                    && $0.rect.minY - header.rect.maxY <= heightUnit * 5
                    && $0.rect.width >= max(heightUnit * 10, column.width * 0.45)
                    && abs($0.rect.minX - header.rect.minX) <= heightUnit * 4
            }
            .min(by: { $0.rect.minY < $1.rect.minY })
        if let outerBodyAbove {
            return min(bounds.maxY, outerBodyAbove.rect.maxY + heightUnit * 3.2)
        }
        if header.rect.height >= heightUnit * 1.35 {
            return min(bounds.maxY, header.rect.maxY)
        }
        if hasMedia {
            // 含媒体：顶边在帖头之上留出头像带，不能用 minY + 负垫（会把顶边压到帖头文字下方）。
            return min(bounds.maxY, header.rect.maxY + heightUnit * 0.7)
        }
        let avatarPadInU = header.rect.height < heightUnit
            ? AnchorBand.compactHeaderAvatarPadInU
            : AnchorBand.avatarPadInU
        let pad = heightUnit * avatarPadInU
        var maxY = min(bounds.maxY, header.rect.maxY + pad)
        let columnInset = column.insetBy(dx: -horizontalPadding, dy: 0)
        let topTab = boxes.filter { box in
            guard box.rect.intersects(columnInset) else { return false }
            guard box.rect.minY > header.rect.maxY else { return false }
            guard box.rect.minY - header.rect.maxY <= heightUnit * 8 else { return false }
            guard box.rect.width <= max(heightUnit * 5.5, column.width * 0.18) else { return false }
            guard box.rect.minX <= column.minX + column.width * 0.4 else { return false }
            let trimmed = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count >= 1 && trimmed.count <= 8
        }
        .min(by: { $0.rect.minY < $1.rect.minY })
        if let tab = topTab {
            // 卡片顶边落在导航短标签顶/底之间，兼顾不同标注松紧。
            let tabEdge = (tab.rect.minY + tab.rect.maxY) * 0.5
            let capped = min(tabEdge, maxY)
            maxY = min(bounds.maxY, max(header.rect.maxY + heightUnit * 1.0, capped))
        }
        return maxY
    }

    /// 列顶短作者名补扫（几何帖头阈值对极短名偏严时的兜底）。
    private func columnTopShortAuthorCandidates(
        in boxes: [AutoRegionTextBox],
        column: CGRect,
        bounds: CGRect,
        heightUnit: CGFloat
    ) -> [AutoRegionTextBox] {
        let topY = bounds.maxY - bounds.height * AnchorBand.topHeaderBandRatio
        let columnInset = column.insetBy(dx: -horizontalPadding, dy: 0)
        return boxes.filter { box in
            guard box.rect.intersects(columnInset) else { return false }
            guard box.rect.maxY >= topY else { return false }
            // 排除窗口最顶 chrome（标签栏/地址栏残片）。
            guard box.rect.maxY < bounds.maxY - bounds.height * 0.14 else { return false }
            guard box.rect.height <= heightUnit * 1.8 else { return false }
            guard box.rect.width >= heightUnit * 1.2 else { return false }
            guard box.rect.width <= column.width * 0.42 else { return false }
            guard box.rect.minX <= column.minX + column.width * 0.32 else { return false }
            if isStructuralReplySeparatorText(box.text) { return false }
            let lower = box.text.lowercased()
            if box.text.contains("翻译") || box.text.contains("译") || lower.contains("translate") {
                return false
            }
            // 互动度量/单字符不得当作者名。
            let trimmed = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let letterCount = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
            if letterCount < 2 || trimmed.count <= 2 { return false }
            return boxes.contains { body in
                body.rect.width >= max(box.rect.width * 1.8, heightUnit * 6)
                    && body.rect.maxY <= box.rect.minY + heightUnit * 0.5
                    && box.rect.minY - body.rect.maxY <= heightUnit * 8
                    && body.rect.minX >= box.rect.minX - heightUnit * 4
                    && body.rect.intersects(columnInset)
            }
        }
        .sorted { $0.rect.maxY > $1.rect.maxY }
    }

    /// 回复区分隔顶边：下一作者带或回复输入几何；结构词仅加分。
    private func replySeparatorTopY(
        below header: AutoRegionTextBox,
        floor: CGFloat,
        boxes: [AutoRegionTextBox],
        column: CGRect,
        heightUnit: CGFloat,
        nextHeader: AutoRegionTextBox?,
        engagementMinY: CGFloat?
    ) -> CGFloat? {
        var candidates: [CGFloat] = []
        if let next = nextHeader {
            candidates.append(next.rect.maxY)
        }
        let columnInset = column.insetBy(dx: -horizontalPadding, dy: 0)
        #if DEBUG
        var sepDebug: [String] = []
        #endif
        for box in boxes where box.rect.intersects(columnInset) {
            guard box.rect.maxY < header.rect.minY - heightUnit else { continue }
            guard box.rect.minY >= floor - heightUnit else { continue }
            let boosted = isStructuralReplySeparatorText(box.text)
            // 结构词可在互动栏下方；松 composer 仅允许贴近 E0，避免时间戳/正文。
            if let eng = engagementMinY, !boosted {
                guard box.rect.maxY <= eng + heightUnit * 1.5 else { continue }
                guard box.rect.minY >= eng - heightUnit * 6 else { continue }
            }
            let looksComposer = box.rect.width >= heightUnit * AnchorBand.composerMinWidthInU
                && box.rect.width <= column.width * AnchorBand.composerMaxWidthRatio
                && box.rect.height <= heightUnit * 1.8
                && box.rect.minX <= column.minX + column.width * 0.35
            if boosted || (looksComposer && engagementMinY != nil) {
                candidates.append(box.rect.maxY)
                #if DEBUG
                let tag = boosted ? "结构分隔" : "输入框"
                sepDebug.append("\(tag)@\(Int(box.rect.maxY))")
                #endif
            }
        }
        #if DEBUG
        if !sepDebug.isEmpty || nextHeader != nil {
            debugLog(
                "回复区分隔检查：搜索下界=\(floor) "
                    + "下一帖头纵坐标=\(String(describing: nextHeader?.rect.maxY)) "
                    + "命中=\(sepDebug) 最终纵坐标=\(String(describing: candidates.max()))"
            )
        }
        #endif
        return candidates.max()
    }

    /// 识别可作为主帖下界的回复区结构文字，而不是依赖具体作者或正文内容。
    private func isStructuralReplySeparatorText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 24 else { return false }
        let lower = trimmed.lowercased()
        if trimmed.contains("回复") { return true }
        if lower.contains("reply") { return true }
        if trimmed.hasPrefix("相关") { return true }
        if lower.contains("relevant") { return true }
        if lower.contains("post your") { return true }
        return false
    }

    /// 在 OCR 锚点带范围内并入媒体视觉块，但拒绝越过回复分隔线或主内容列的块。
    private func fillBandWithVision(
        band: CGRect,
        column: CGRect,
        header: AutoRegionTextBox,
        boxes: [AutoRegionTextBox],
        mediaCues: [AutoRegionVisualCue],
        documents: [AutoRegionVisualCue],
        bounds: CGRect,
        heightUnit: CGFloat
    ) -> CGRect {
        // 水平：优先正文左缘；通栏媒体跟正文，偏右媒体给头像留白。
        let avatarLeft = header.rect.minX - heightUnit * AnchorBand.avatarLeftInU
        var minX = avatarLeft
        var maxX = max(header.rect.maxX + heightUnit * 2, avatarLeft + column.width * 0.72)
        var minY = band.minY
        let maxY = band.maxY

        let inBandText = boxes
            .map(\.rect)
            .filter {
                $0.intersects(column.insetBy(dx: -horizontalPadding, dy: 0))
                    && $0.maxY >= band.minY - heightUnit
                    && $0.minY <= band.maxY + heightUnit
            }
        let wideBodyLeft = inBandText
            .filter {
                $0.width >= heightUnit * 6
                    && $0.minX >= header.rect.minX - heightUnit * 6
                    && $0.minX <= header.rect.minX + heightUnit * 12
            }
            .map(\.minX)
            .min()
        if let bodyLeft = wideBodyLeft {
            minX = bodyLeft
        }
        if let first = inBandText.first {
            let union = inBandText.dropFirst().reduce(first) { $0.union($1) }
            // 右缘只用主列邻近文字，避免侧栏/顶栏把宽度拉飞。
            let columnText = inBandText.filter {
                $0.minX >= header.rect.minX - heightUnit * 4
                    && $0.maxX <= column.maxX + horizontalPadding
            }
            if let cFirst = columnText.first {
                let cUnion = columnText.dropFirst().reduce(cFirst) { $0.union($1) }
                maxX = max(maxX, cUnion.maxX + heightUnit * AnchorBand.cardRightPadInU)
            } else {
                maxX = max(maxX, union.maxX + heightUnit * AnchorBand.cardRightPadInU)
            }
        }

        var usedMedia = false
        for cue in mediaCues {
            let media = cue.rect.intersection(bounds)
            guard !media.isNull else { continue }
            let nearHeader = media.maxY <= header.rect.minY + heightUnit * 2
            let coversBand = media.minY <= band.maxY
                && media.maxY >= band.minY + heightUnit * 2
                && media.midY <= header.rect.maxY
            guard nearHeader || coversBand else { continue }
            guard media.minY >= band.minY - heightUnit * 2 else { continue }
            guard media.intersects(column.insetBy(dx: -horizontalPadding, dy: 0)) else { continue }
            let heightOK = media.height >= heightUnit * AnchorBand.mediaMinHeightInU
                && media.height <= bounds.height * AnchorBand.mediaMaxHeightRatio
            let widthOK = media.width >= column.width * 0.28
            guard heightOK || widthOK else { continue }
            guard cue.kind == .rectangle || (coversBand && cue.kind == .objectness) else { continue }
            let expandsRightEdge = media.width >= column.width * 0.55
            usedMedia = true
            if nearHeader, cue.kind == .rectangle {
                minY = min(minY, max(band.minY, media.minY))
                if media.width >= column.width * 0.82 {
                    // 通栏四图：左缘严格跟正文，避免媒体外沿/侧栏把左边界拉飞。
                    if let bodyLeft = wideBodyLeft {
                        minX = bodyLeft
                    }
                } else {
                    // 偏右媒体：左侧留给头像。
                    let avatarPadLeft = media.minX - heightUnit * 1.8
                    minX = min(wideBodyLeft ?? minX, max(avatarPadLeft, column.minX))
                }
                if expandsRightEdge {
                    maxX = max(maxX, min(media.maxX, column.maxX + heightUnit * 0.8))
                }
            } else if cue.kind == .rectangle, expandsRightEdge {
                maxX = max(maxX, min(media.maxX, column.maxX + heightUnit * 0.8))
            }
        }

        // 最终左缘：若有正文左缘，通栏场景不得再偏左。
        if let bodyLeft = wideBodyLeft, usedMedia {
            let mediaWide = mediaCues.contains {
                let m = $0.rect.intersection(bounds)
                return !$0.rect.isNull && $0.kind == .rectangle && m.width >= column.width * 0.82
            }
            if mediaWide {
                minX = bodyLeft
            }
        }

        minX = max(minX, column.minX - heightUnit * 0.5, bounds.minX)
        if !usedMedia {
            maxX = max(maxX, minX + column.width * 0.82)
        }
        // 社交主帖卡宽度通常接近正文列。
        maxX = min(maxX, minX + column.width * 0.88, column.maxX + heightUnit * 1.2, bounds.maxX)
        if maxX <= minX + heightUnit * 4 {
            maxX = min(bounds.maxX, minX + column.width * 0.85)
        }

        var rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            .intersection(bounds)

        let compatibleDocs = documents.compactMap { cue -> CGRect? in
            let doc = cue.rect.intersection(bounds)
            guard !doc.isNull else { return nil }
            guard doc.area <= bounds.area * 0.55 else { return nil }
            guard doc.intersection(rect).area >= rect.area * 0.55 else { return nil }
            guard doc.area <= rect.area * 1.25 else { return nil }
            return doc
        }
        if let doc = compatibleDocs.max(by: { $0.area < $1.area }) {
            rect = doc
        }

        // 不得低于 band 底（回复区）。
        if rect.minY < band.minY {
            rect = CGRect(
                x: rect.minX,
                y: band.minY,
                width: rect.width,
                height: rect.maxY - band.minY
            )
        }
        return rect
    }

    /// 仅当容器保留足够多种子面积时吸附；默认禁止大幅扩张到近满窗框。
    private func snapToCompatibleContainer(
        _ rect: CGRect,
        containers: [AutoRegionVisualCue],
        bounds: CGRect,
        minIoU: Double,
        allowExpand: Bool
    ) -> CGRect? {
        let ranked = containers.compactMap { cue -> (CGRect, Double, CGFloat)? in
            let container = cue.rect.intersection(bounds)
            guard !container.isNull else { return nil }
            let overlap = rect.intersection(container)
            guard !overlap.isNull else { return nil }
            let seedCoverage = overlap.area / max(rect.area, 1)
            let containerCoverage = overlap.area / max(container.area, 1)
            let iou = intersectionOverUnion(rect, container)
            // 只允许收紧或小幅扩张；禁止把种子吸附到更大的近满窗 document/回复碎片。
            let isTighten = container.area <= rect.area * 1.15
                && seedCoverage >= 0.42
                && containerCoverage >= 0.55
            let isSimilarIoU = iou >= minIoU
                && seedCoverage >= 0.42
                && container.area <= rect.area * 1.2
                && container.area >= rect.area * 0.35
            let isModestExpand = allowExpand
                && seedCoverage >= 0.85
                && container.area <= rect.area * 1.35
                && container.area <= bounds.area * 0.55
            // 偏下碎片：与种子上半几乎无交时，不得替换（回复区矩形）。
            let lowerFragment = container.midY < rect.minY + rect.height * 0.35
                && seedCoverage < 0.55
            guard !lowerFragment, isTighten || isSimilarIoU || isModestExpand else { return nil }
            return (container, iou, seedCoverage)
        }
        guard let best = ranked.max(by: { $0.1 < $1.1 }) else { return nil }
        let pad = min(horizontalPadding, verticalPadding)
        return best.0.insetBy(dx: -pad * 0.15, dy: -pad * 0.15).intersection(bounds)
    }

    /// 判断视觉块是否具有内容列媒体的宽度、位置和面积，而非侧栏或页面装饰。
    private func isColumnMediaBlock(_ rect: CGRect, column: CGRect, bounds: CGRect) -> Bool {
        let minSide = max(column.width * AnchorBand.columnMediaMinSideInColumn, bounds.height * 0.025)
        guard rect.width >= minSide, rect.height >= minSide else { return false }
        guard rect.intersects(column.insetBy(dx: -horizontalPadding, dy: 0)) else { return false }
        let widthRatio = rect.width / max(column.width, 1)
        let windowRatio = rect.area / max(bounds.area, 1)
        let aspect = rect.height / max(rect.width, 1)
        // 大块媒体：列宽占比高；排除细长 chrome 与近满页显著性。
        return widthRatio >= 0.32
            && windowRatio >= 0.025
            && windowRatio <= 0.30
            && aspect >= 0.28
            && aspect <= 1.75
            && rect.height <= bounds.height * AnchorBand.columnMediaMaxHeightRatio
            && rect.maxY < bounds.maxY - bounds.height * 0.05
    }

    /// 在内容列顶部选择最可能的主帖作者行，优先于下方回复区的相似结构。
    private func columnTopPrimaryPostHeader(
        in boxes: [AutoRegionTextBox],
        column: CGRect,
        bounds: CGRect,
        mediaCues: [AutoRegionVisualCue] = []
    ) -> AutoRegionTextBox? {
        detailPagePrimaryHeader(in: boxes, column: column, bounds: bounds, mediaCues: mediaCues)
    }

    /// 检查视觉候选是否跳过了列顶主帖，用于阻止下方大媒体抢占主候选。
    private func missesColumnTopPrimaryPost(
        _ rect: CGRect,
        boxes: [AutoRegionTextBox],
        bounds: CGRect,
        mediaCues: [AutoRegionVisualCue] = []
    ) -> Bool {
        let column = contentColumn(from: boxes, bounds: bounds)
        guard let primary = columnTopPrimaryPostHeader(
            in: boxes,
            column: column,
            bounds: bounds,
            mediaCues: mediaCues
        ) else {
            return false
        }
        let padded = primary.rect.insetBy(dx: -horizontalPadding * 2, dy: -verticalPadding * 2)
        return !rect.intersects(padded)
    }

    /// 当视觉主路径没有合格结果时，从 OCR 布局种子生成社交卡片、文档列和通用内容提案。
    private func ocrGeometryProposals(
        from input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> [AutoRegionPickResult] {
        guard boxes.count >= 2 else { return [] }

        let column = contentColumn(from: boxes, bounds: input.bounds)
        let pageContent = pageContentBoxes(from: boxes, bounds: input.bounds)
        let seeds = layoutSeeds(from: boxes, input: input)
        var proposals: [AutoRegionPickResult] = []

        for seed in seeds {
            let picked = rawPick(from: input, boxes: boxes, seed: seed)
            let posts = postCandidates(
                from: boxes,
                anchor: seed,
                column: column,
                bounds: input.bounds,
                visualCues: input.visualCues
            )
            if let picked {
                proposals.append(picked)
            }
            proposals.append(contentsOf: posts)
            proposals.append(contentsOf: contentPanelCandidates(
                from: input,
                boxes: boxes,
                primary: picked,
                prefersPrimary: !posts.isEmpty,
                seed: seed
            ))
        }

        let pageSeed = CGPoint(
            x: column.midX,
            y: densestVerticalBandMidY(in: pageContent, column: column, bounds: input.bounds) ?? column.midY
        )
        if let documentRect = documentRect(from: input, boxes: boxes, seed: pageSeed) {
            proposals.append(AutoRegionPickResult(rect: documentRect, confidence: 0.8))
        }
        proposals.append(contentsOf: contentPanelCandidates(
            from: input,
            boxes: boxes,
            primary: nil,
            prefersPrimary: false,
            seed: pageSeed
        ))
        return proposals
    }

    /// 过滤相对页面过小、过窄或近乎整屏的矩形，保留可作为主体内容的尺寸。
    private func isPlausibleMainContentSize(_ rect: CGRect, bounds: CGRect) -> Bool {
        guard !rect.isNull else { return false }
        let widthRatio = rect.width / max(bounds.width, 1)
        let heightRatio = rect.height / max(bounds.height, 1)
        return widthRatio >= 0.15 && widthRatio <= 0.92
            && heightRatio >= 0.08 && heightRatio <= 0.92
    }

    /// 小 objectness 碎片主导该 attention 区时视为 chrome，不作为主内容。
    private func isObjectnessChromeDominated(
        _ rect: CGRect,
        objectness: [AutoRegionVisualCue],
        bounds: CGRect
    ) -> Bool {
        let chrome = objectness.filter { cue in
            isChromeObjectness(cue.rect, host: rect, bounds: bounds)
        }
        guard !chrome.isEmpty else { return false }
        let chromeArea = chrome.reduce(CGFloat.zero) { $0 + $1.rect.intersection(rect).area }
        return chromeArea >= rect.area * 0.55 && rect.area < bounds.area * 0.12
    }

    /// 识别贴近宿主边缘的工具栏、导航条等 chrome 物体，避免被并入内容卡片。
    private func isChromeObjectness(_ objectRect: CGRect, host: CGRect, bounds: CGRect) -> Bool {
        let areaRatio = objectRect.area / max(host.area, 1)
        let windowRatio = objectRect.area / max(bounds.area, 1)
        guard areaRatio <= 0.28, windowRatio <= 0.08 else { return false }
        let nearEdge = objectRect.minX <= bounds.minX + bounds.width * 0.06
            || objectRect.maxX >= bounds.maxX - bounds.width * 0.06
            || objectRect.minY <= bounds.minY + bounds.height * 0.08
            || objectRect.maxY >= bounds.maxY - bounds.height * 0.08
        let insideHost = host.contains(objectRect) || objectRect.intersection(host).area >= objectRect.area * 0.7
        return nearEdge || insideHost
    }

    /// 从兼容矩形/背景线索中选择得分最高的容器边界，并保留候选的主体语义。
    private func snapToBestContainer(
        _ rect: CGRect,
        containers: [AutoRegionVisualCue],
        bounds: CGRect,
        minIoU: Double
    ) -> CGRect? {
        guard let best = containers
            .map({ cue -> (CGRect, Double) in
                (cue.rect, intersectionOverUnion(rect, cue.rect))
            })
            .filter({ $0.1 >= minIoU || $0.0.contains(rect) || rect.contains($0.0.insetBy(dx: 8, dy: 8)) })
            .max(by: { $0.1 < $1.1 })
        else {
            return nil
        }
        let pad = min(horizontalPadding, verticalPadding)
        return best.0.insetBy(dx: -pad * 0.15, dy: -pad * 0.15).intersection(bounds)
    }

    /// 从候选联合区域剔除明显的顶部、底部或侧边 chrome 物体性线索。
    private func trimChromeObjectness(
        _ rect: CGRect,
        objectness: [AutoRegionVisualCue],
        bounds: CGRect
    ) -> CGRect {
        var result = rect
        let mediaBlocks = objectness.filter {
            isColumnMediaBlock($0.rect, column: bounds, bounds: bounds)
                || ($0.rect.area >= bounds.area * 0.04 && $0.rect.width >= bounds.width * 0.18)
        }
        let chrome = objectness.filter { isChromeObjectness($0.rect, host: rect, bounds: bounds) }
        for cue in chrome {
            let overlap = cue.rect.intersection(result)
            guard !overlap.isNull, overlap.area > 0 else { continue }
            // 底边 chrome（操作条/广告条）：抬高 minY。
            if overlap.midY <= result.minY + result.height * 0.28,
               overlap.width >= result.width * 0.35 {
                let proposedMinY = max(result.minY, overlap.maxY + 2)
                let proposed = CGRect(
                    x: result.minX,
                    y: proposedMinY,
                    width: result.width,
                    height: result.maxY - proposedMinY
                )
                // 禁止 trim 裁掉已覆盖的大块媒体下半。
                let wouldCropMedia = mediaBlocks.contains { media in
                    let m = media.rect
                    let coveredBefore = m.intersection(result).area / max(m.area, 1)
                    let coveredAfter = m.intersection(proposed).area / max(m.area, 1)
                    return coveredBefore >= 0.35 && coveredAfter + 0.20 < coveredBefore
                }
                if !wouldCropMedia {
                    result = proposed
                }
            }
        }
        return result.intersection(bounds)
    }

    /// OCR 辅助：把 Vision 框略扩到邻近正文，避免切字。
    private func expandToCoverNearbyText(
        _ rect: CGRect,
        boxes: [AutoRegionTextBox],
        bounds: CGRect,
        allowUpward: Bool = true,
        allowDownward: Bool = true
    ) -> CGRect {
        let yMin = allowDownward ? rect.minY - verticalPadding * 2 : rect.minY
        let yMax = allowUpward ? rect.maxY + verticalPadding * 2 : rect.maxY
        let nearby = boxes.filter { box in
            let xOverlap = box.rect.maxX >= rect.minX - horizontalPadding * 2
                && box.rect.minX <= rect.maxX + horizontalPadding * 2
            let yOverlap = box.rect.maxY >= yMin && box.rect.minY <= yMax
            return xOverlap && yOverlap
        }
        guard !nearby.isEmpty else { return rect }
        let union = nearby.reduce(rect) { $0.union($1.rect) }
        let minX = max(bounds.minX, union.minX - horizontalPadding * 0.5)
        let maxX = min(bounds.maxX, union.maxX + horizontalPadding * 0.5)
        let minY = allowDownward
            ? max(bounds.minY, union.minY - verticalPadding * 0.5)
            : rect.minY
        let maxY = allowUpward
            ? min(bounds.maxY, max(rect.maxY, union.maxY + verticalPadding * 0.5))
            : rect.maxY
        return CGRect(
            x: minX,
            y: minY,
            width: maxX - minX,
            height: maxY - minY
        )
    }

    /// 由文本密集带、视觉中心和列顶部生成页面内种子，不使用窗口中心作为产品先验。
    private func layoutSeeds(from boxes: [AutoRegionTextBox], input: AutoRegionPickInput) -> [CGPoint] {
        let bounds = input.bounds
        let content = pageContentBoxes(from: boxes, bounds: bounds)
        let social = socialContentBoxes(from: boxes, bounds: bounds)
        let medianH = medianHeight(in: content.map(\.rect))
        var seeds: [CGPoint] = []

        let columnForHeaders = contentColumn(from: boxes, bounds: bounds)
        for header in geometricPostHeaders(in: social, column: columnForHeaders, bounds: bounds) {
            let y = header.rect.minY - 2 * max(medianH, header.rect.height)
            seeds.append(CGPoint(x: header.rect.midX, y: y))
        }

        let heightUnit = medianH
        if heightUnit > 0 {
            let headings = content.filter {
                !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && $0.rect.height >= heightUnit * 1.3
                    && $0.rect.midY >= bounds.midY
                    && $0.rect.maxY <= bounds.maxY - bounds.height * 0.10
            }
            for heading in headings {
                seeds.append(CGPoint(x: heading.rect.midX, y: heading.rect.midY))
            }
        }

        let column = contentColumn(from: boxes, bounds: bounds)
        var prioritized: [CGPoint] = []
        if column.width >= bounds.width * 0.05 {
            let midY = densestVerticalBandMidY(in: content, column: column, bounds: bounds) ?? column.midY
            prioritized.append(CGPoint(x: column.midX, y: midY))
        }

        return uniqueSeeds(prioritized + seeds, limit: 12)
    }

    /// 合并距离过近的布局种子并保留原始优先顺序，限制后续组合搜索规模。
    private func uniqueSeeds(_ seeds: [CGPoint], limit: Int) -> [CGPoint] {
        var unique: [CGPoint] = []
        for seed in seeds {
            if unique.contains(where: { hypot($0.x - seed.x, $0.y - seed.y) < horizontalPadding * 0.6 }) { continue }
            unique.append(seed)
            if unique.count >= limit { break }
        }
        return unique
    }

    /// 以滑动垂直窗口寻找文本最密集带的中心，作为长文或对话主体的候选锚点。
    private func densestVerticalBandMidY(
        in boxes: [AutoRegionTextBox],
        column: CGRect,
        bounds: CGRect
    ) -> CGFloat? {
        let inColumn = boxes.filter { $0.rect.intersects(column.insetBy(dx: -horizontalPadding, dy: 0)) }
        guard !inColumn.isEmpty else { return nil }
        let bandCount = 8
        let bandHeight = max(1, bounds.height / CGFloat(bandCount))
        var bestIndex = 0
        var bestArea: CGFloat = 0
        for index in 0..<bandCount {
            let band = CGRect(
                x: column.minX,
                y: bounds.minY + CGFloat(index) * bandHeight,
                width: column.width,
                height: bandHeight
            )
            let area = inColumn.reduce(CGFloat.zero) { $0 + $1.rect.intersection(band).area }
            if area > bestArea {
                bestArea = area
                bestIndex = index
            }
        }
        guard bestArea > 0 else { return nil }
        return bounds.minY + (CGFloat(bestIndex) + 0.5) * bandHeight
    }

    /// 综合主体尺寸、列位置、文字覆盖、视觉一致性和结构惩罚，为不同来源提案提供统一排序。
    private func score(
        _ result: AutoRegionPickResult,
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox],
        visionPrimary: Bool
    ) -> Double {
        let rect = result.rect
        let widthRatio = Double(rect.width / max(input.bounds.width, 1))
        let heightRatio = Double(rect.height / max(input.bounds.height, 1))
        let textArea = boxes.reduce(CGFloat.zero) { $0 + $1.rect.intersection(rect).area }
        let ocrOccupancy = Double(textArea / max(rect.area, 1))

        let attentionScore = input.visualCues
            .filter { $0.kind == .attention }
            .map { intersectionOverUnion(rect, $0.rect) * $0.weight }
            .max() ?? 0
        let rectangleScore = input.visualCues
            .filter { $0.kind == .rectangle }
            .map { intersectionOverUnion(rect, $0.rect) * $0.weight }
            .max() ?? 0
        let documentScore = input.visualCues
            .filter { $0.kind == .document }
            .map { intersectionOverUnion(rect, $0.rect) * $0.weight }
            .max() ?? 0
        let objectnessChromePenalty = input.visualCues
            .filter { $0.kind == .objectness && isChromeObjectness($0.rect, host: rect, bounds: input.bounds) }
            .reduce(0.0) { partial, cue in
                let overlap = cue.rect.intersection(rect).area / max(rect.area, 1)
                return partial + Double(overlap) * 2.2
            }

        let blankTail = blankTailHeight(in: rect, input: input, boxes: boxes)
        let blankPenalty = Double(blankTail / max(rect.height, 1)) * (visionPrimary ? 2.0 : 2.8)
        let hugPenalty = (widthRatio > 0.85 && heightRatio > 0.7) ? 1.5 : 0.0
        let nearFullPenalty = (widthRatio > 0.8 && heightRatio > 0.85 && ocrOccupancy < 0.08) ? 1.8 : 0.0
        let floorHug = abs(rect.minY - input.bounds.minY) <= max(8, input.bounds.height * 0.015)
        let floorPenalty = floorHug ? (heightRatio >= 0.55 ? 3.2 : 1.2) : 0.0

        if visionPrimary {
            let column = contentColumn(from: boxes, bounds: input.bounds)
            let mediaCompleteness = input.visualCues
                .filter { $0.kind == .objectness || $0.kind == .rectangle }
                .filter { isColumnMediaBlock($0.rect, column: column, bounds: input.bounds) }
                .map { cue -> Double in
                    let overlap = cue.rect.intersection(rect).area / max(cue.rect.area, 1)
                    return Double(overlap)
                }
                .max() ?? 0
            let primaryBonus: Double = {
                let scoreMedia = input.visualCues.filter {
                    $0.kind == .objectness || $0.kind == .rectangle
                }
                guard let primary = columnTopPrimaryPostHeader(
                    in: boxes,
                    column: column,
                    bounds: input.bounds,
                    mediaCues: scoreMedia
                ) else { return 0 }
                if rect.intersects(primary.rect.insetBy(dx: -horizontalPadding, dy: -verticalPadding)) {
                    // 覆盖列顶主帖：权重大于局部高密度回复区。
                    let verticalAlign = 1.0 - min(
                        1.0,
                        Double(abs(rect.maxY - primary.rect.maxY) / max(input.bounds.height, 1))
                    )
                    return 2.8 + verticalAlign * 1.4
                }
                // 与主帖无交的偏下候选重罚。
                return -4.5
            }()
            // 锚点带主排序：列顶主帖与带内媒体完整性；Attention 仅弱加分。
            return attentionScore * 1.2
                + rectangleScore * 2.4
                + documentScore * 1.2
                + mediaCompleteness * 3.6
                + primaryBonus
                + min(0.12, ocrOccupancy) * 1.2
                + result.confidence * 0.08
                - objectnessChromePenalty
                - blankPenalty
                - hugPenalty
                - nearFullPenalty
                - floorPenalty
        }

        return legacyOCRScore(
            result,
            input: input,
            boxes: boxes,
            ocrOccupancy: ocrOccupancy,
            widthRatio: widthRatio,
            heightRatio: heightRatio,
            blankPenalty: blankPenalty,
            hugPenalty: hugPenalty,
            nearFullPenalty: nearFullPenalty,
            floorPenalty: floorPenalty
        )
    }

    /// OCR fallback 路径沿用几何完整性启发式。
    private func legacyOCRScore(
        _ result: AutoRegionPickResult,
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox],
        ocrOccupancy: Double,
        widthRatio: Double,
        heightRatio: Double,
        blankPenalty: Double,
        hugPenalty: Double,
        nearFullPenalty: Double,
        floorPenalty: Double
    ) -> Double {
        let rect = result.rect
        let column = contentColumn(from: boxes, bounds: input.bounds)
        let textBoxesInColumn = boxes.filter {
            $0.rect.intersects(column.insetBy(dx: -horizontalPadding, dy: 0))
        }
        let coveredBoxes = textBoxesInColumn.filter { rect.intersects($0.rect) }
        let coveredArea = coveredBoxes.reduce(CGFloat.zero) { $0 + $1.rect.intersection(rect).area }
        let subjectArea = coveredBoxes.reduce(CGFloat.zero) { $0 + $1.rect.area }
        let completeness = subjectArea > 0 ? Double(coveredArea / subjectArea) : 0
        let dominance = pow(min(heightRatio, 0.72), 1.05)
            * (0.55 + min(1.0, ocrOccupancy * 7))
            * (0.55 + completeness * 0.7)
            * (ocrOccupancy < 0.06 && heightRatio > 0.45 ? 0.28 : 1.0)
            + min(heightRatio, 0.55) * (ocrOccupancy < 0.05 ? 0.4 : 1.35)

        let nonSnapSaliency = input.visualCues
            .filter { $0.kind == .attention || $0.kind == .document }
            .reduce(0.0) { $0 + visualAgreement(candidate: rect, cue: $1, bounds: input.bounds) * $1.weight }
        let containerConsistency = input.visualCues
            .filter(\.snapsToBounds)
            .map { intersectionOverUnion(rect, $0.rect) }
            .max() ?? 0
        let columnOverlap = Double(rect.intersection(column).width / max(rect.width, 1))

        let edgeBand = rect.height * 0.18
        let topBand = CGRect(x: rect.minX, y: rect.maxY - edgeBand, width: rect.width, height: edgeBand)
        let bottomBand = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: edgeBand)
        let closure = (boxes.contains { topBand.intersects($0.rect) } ? 0.5 : 0.0)
            + (boxes.contains { bottomBand.intersects($0.rect) } ? 0.5 : 0.0)
        let shortActionWidth = rect.width * 0.17
        let bottomShortBoxes = boxes.filter {
            bottomBand.intersects($0.rect) && $0.rect.width <= shortActionWidth
        }
        let lowerQuarter = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: rect.width,
            height: max(edgeBand, rect.height * 0.28)
        )
        let lowerShortBoxes = boxes.filter {
            lowerQuarter.intersects($0.rect) && $0.rect.width <= shortActionWidth
        }
        let engagementClosure = (bottomShortBoxes.count >= 3 || lowerShortBoxes.count >= 3) ? 0.7 : 0.0
        let topHeaders = boxes.filter {
            topBand.intersects($0.rect)
                && $0.rect.width <= rect.width * 0.35
                && $0.rect.minX <= rect.minX + rect.width * 0.35
        }
        let authorTop = !topHeaders.isEmpty
        let compactSubjectBonus: Double = {
            guard heightRatio < 0.38, heightRatio > 0.07, engagementClosure > 0, authorTop else { return 0 }
            return 5.4
        }()
        let allHeaders = geometricPostHeaders(in: textBoxesInColumn, column: column, bounds: input.bounds)
        let mixedPenalty = allHeaders.filter { rect.intersects($0.rect) }.count >= 2 ? 1.4 : 0.0
        let missingPrimaryPenalty: Double = {
            guard allHeaders.count <= 1,
                  let primary = allHeaders.first(where: {
                      $0.rect.maxY >= input.bounds.maxY - input.bounds.height * 0.28
                  }) else { return 0 }
            return rect.intersects(primary.rect) ? 0 : 4.2
        }()
        let detailOverspanPenalty: Double = {
            guard allHeaders.count == 1,
                  let primary = allHeaders.first(where: {
                      $0.rect.maxY >= input.bounds.maxY - input.bounds.height * 0.28
                  }),
                  rect.intersects(primary.rect) else { return 0 }
            let local = textBoxesInColumn.filter {
                $0.rect.midY <= primary.rect.midY
                    && primary.rect.midY - $0.rect.midY <= input.bounds.height * 0.30
            }
            guard let localMin = local.map(\.rect.minY).min() else { return 0 }
            let spanBelow = localMin - rect.minY
            guard spanBelow > input.bounds.height * 0.02, heightRatio > 0.40 else { return 0 }
            return Double(spanBelow / max(input.bounds.height, 1)) * 12.0
        }()
        let centerY = Double((rect.midY - input.bounds.minY) / max(input.bounds.height, 1))
        let positionWeak = 0.12 * (1.0 - abs(centerY - 0.58))
        return completeness * 2.4
            + dominance * 4.0
            + min(ocrOccupancy, 0.14) * 1.6
            + min(1.2, nonSnapSaliency) * 1.4
            + columnOverlap * 1.0
            + containerConsistency * (containerConsistency >= 0.85 ? 3.4 : 0.45)
            + closure * 1.0
            + engagementClosure
            + compactSubjectBonus
            + positionWeak
            + result.confidence * 0.05
            - blankPenalty
            - hugPenalty
            - nearFullPenalty
            - floorPenalty
            - mixedPenalty
            - missingPrimaryPenalty
            - detailOverspanPenalty
            - isolatedTitlePenalty(rect: rect, input: input, boxes: boxes)
            - max(0, Double(rect.width / max(column.width, 1)) - 0.88) * 3.8
    }

    /// 惩罚只包住页面孤立大标题、未覆盖下方正文列的候选。
    private func isolatedTitlePenalty(
        rect: CGRect,
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> Double {
        let heightUnit = max(1, medianHeight(in: boxes.map(\.rect)))
        let isolated = boxes.filter {
            $0.rect.maxY >= input.bounds.maxY - input.bounds.height * 0.12
                && $0.rect.height >= heightUnit * 1.3
                && $0.rect.minX >= rect.minX + rect.width * 0.12
                && rect.intersects($0.rect)
        }
        guard !isolated.isEmpty else { return 0 }
        // 列内左对齐标题不算孤立页头。
        let bodyAligned = boxes.contains {
            $0.rect.midY < rect.midY
                && $0.rect.width >= rect.width * 0.35
                && abs($0.rect.minX - isolated[0].rect.minX) <= heightUnit * 2.5
        }
        return bodyAligned ? 0 : 2.8
    }

    /// 计算两个候选矩形的面积 IoU，供去重和视觉一致性评分复用。
    private func intersectionOverUnion(_ a: CGRect, _ b: CGRect) -> Double {
        let overlap = a.intersection(b).area
        let union = a.area + b.area - overlap
        guard union > 0 else { return 0 }
        return Double(overlap / union)
    }

    /// 执行最终主体资格门槛：尺寸、文字/视觉证据、内容覆盖和页面 chrome 风险必须同时合理。
    private func isEligible(
        _ result: AutoRegionPickResult,
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> Bool {
        let rect = result.rect
        // 相对窗宽/窗高的最小边；约等于旧 80×40@~1200×900。
        guard rect.width >= input.bounds.width * 0.05,
              rect.height >= input.bounds.height * 0.035 else { return false }
        guard rect.area >= input.bounds.area * 0.01 else { return false }

        let textArea = boxes.reduce(CGFloat.zero) { $0 + $1.rect.intersection(rect).area }
        let textCoverage = Double(textArea / max(rect.area, 1))
        let textCount = boxes.filter { rect.intersects($0.rect) }.count
        let hasEnoughText = textCount >= 2 && textCoverage >= 0.012

        let attentionCue = input.visualCues.contains {
            $0.kind == .attention
                && rect.intersects($0.rect)
                && $0.rect.intersection(rect).area >= min(rect.area, $0.rect.area) * 0.12
        }
        // background / 纯 objectness 不能单独让候选合格。
        guard hasEnoughText || attentionCue else { return false }

        let floorHugging = abs(rect.minY - input.bounds.minY) <= input.bounds.height * 0.015
        if floorHugging && textCoverage < 0.045 {
            return false
        }
        // 贴底大面板：低密度时间线/详情错误候选拒绝；高密度文档全文可保留。
        let heightRatio = Double(rect.height / max(input.bounds.height, 1))
        if floorHugging && heightRatio >= 0.40 && textCoverage < 0.10 {
            return false
        }
        if floorHugging && heightRatio >= 0.55 && textCoverage < 0.08 {
            return false
        }
        return true
    }

    /// 仅对 OCR 几何候选收紧无前景的底部空白；无法找到稳定下界时拒绝该提案。
    private func tightenBlankTailOrReject(
        _ result: AutoRegionPickResult,
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> AutoRegionPickResult? {
        let rect = result.rect
        let column = contentColumn(from: boxes, bounds: input.bounds)
        let heightUnit = max(1, medianHeight(in: boxes.map(\.rect)))
        var minY = rect.minY
        var maxY = rect.maxY
        var minX = rect.minX
        var maxX = rect.maxX

        let headersInColumn = geometricPostHeaders(in: boxes, column: column, bounds: input.bounds)
        let nextHeaderBelow = headersInColumn
            .filter { $0.rect.maxY <= rect.minY + heightUnit && $0.rect.midY < rect.midY }
            .max(by: { $0.rect.midY < $1.rect.midY })
        // 1) 底部无媒体空白尾：收紧或拒绝。保留「伸向下一帖」的刻意留白。
        let blank = blankTailHeight(in: rect, input: input, boxes: boxes)
        let intentionalPostGap = nextHeaderBelow.map {
            abs(rect.minY - ($0.rect.maxY + heightUnit * 0.7)) <= heightUnit * 3.5
                || (blank >= heightUnit * 2 && rect.minY <= $0.rect.maxY + heightUnit * 4)
        } ?? false
        if blank / max(rect.height, 1) >= 0.18, blank >= heightUnit * 2, !intentionalPostGap {
            guard let contentBottom = lastForegroundMinY(in: rect, input: input, boxes: boxes) else {
                return nil
            }
            minY = max(minY, contentBottom - heightUnit * 0.9)
        }

        let probeHeader = AutoRegionTextBox(
            text: "",
            rect: CGRect(x: rect.midX, y: rect.maxY - 1, width: 1, height: 1)
        )
        // 2) 操作行下沿：抬高 minY，去掉回复/相关区。
        if let actionBottom = engagementRowMinY(
            below: probeHeader,
            floor: minY,
            boxes: boxes.filter { rect.intersects($0.rect) || ($0.rect.midY < rect.minY && rect.minY - $0.rect.midY <= heightUnit * 3) },
            column: column,
            heightUnit: heightUnit,
            pickTopmost: true
        ), actionBottom > minY + heightUnit {
            let nextBelow = boxes
                .filter { $0.rect.maxY <= actionBottom - heightUnit * 0.2 && $0.rect.midY >= minY }
                .map(\.rect.maxY)
                .max()
            let gapBelow = actionBottom - (nextBelow ?? minY)
            let pad = gapBelow >= heightUnit * 3.5 ? heightUnit * 1.55 : heightUnit * 0.55
            // 仅当操作行下方存在大空白/次级区块时裁切，避免误伤文档全文。
            if gapBelow >= heightUnit * 2.8 {
                // 裁到操作行下沿附近，让操作行落在候选底部带内。
                minY = max(minY, actionBottom - min(pad, heightUnit * 1.2))
            }
        }
        // 2b) 主体内无媒体大间隙（回复区）：抬高 minY。
        // 文章主列在间隙上下都有宽正文时视为配图空隙，不裁切。
        if let gapCut = mediaFreeBlankCut(
            below: probeHeader,
            floor: minY,
            boxes: boxes.filter { rect.intersects($0.rect) },
            column: column,
            heightUnit: heightUnit,
            visualCues: input.visualCues
        ) {
            let wideBelow = boxes.contains {
                $0.rect.maxY <= gapCut
                    && $0.rect.intersects(rect)
                    && $0.rect.width >= column.width * 0.28
            }
            let wideAbove = boxes.contains {
                $0.rect.minY >= gapCut
                    && $0.rect.intersects(rect)
                    && $0.rect.width >= column.width * 0.28
            }
            let articleMediaGap = wideBelow && wideAbove && (maxY - minY) >= input.bounds.height * 0.35
            if !articleMediaGap,
               gapCut > minY + heightUnit * 2,
               gapCut < maxY - heightUnit * 4 {
                minY = max(minY, gapCut)
            }
        }

        // 3) 仅裁切贴近窗口顶的页头短标签，避免误切主体作者行。
        let inside = boxes
            .filter { rect.intersects($0.rect) }
            .sorted { $0.rect.midY > $1.rect.midY }
        if inside.count >= 2 {
            for index in 0..<(inside.count - 1) {
                let upper = inside[index]
                let lower = inside[index + 1]
                let gap = upper.rect.minY - lower.rect.maxY
                if gap >= heightUnit * 2.2,
                   upper.rect.width <= column.width * 0.28,
                   upper.rect.maxY >= input.bounds.maxY - input.bounds.height * 0.12 {
                    maxY = min(maxY, lower.rect.maxY + heightUnit * 1.2)
                    break
                }
            }
        }

        // 4) 水平向文字包络靠拢；已吸附的容器 cue 不回缩。
        let snappedContainer = input.visualCues
            .filter(\.snapsToBounds)
            .map { $0.rect.intersection(input.bounds) }
            .filter { !$0.isNull }
            .contains { cue in
                intersectionOverUnion(rect, cue) >= 0.85
                    && abs(cue.width - rect.width) <= 1
                    && abs(cue.height - rect.height) <= 1
            }
        let textUnion = boxes
            .filter { rect.intersects($0.rect) }
            .reduce(CGRect.null) { $0.union($1.rect) }
        if !snappedContainer, !textUnion.isNull {
            let leftSlack = textUnion.minX - rect.minX
            let rightSlack = rect.maxX - textUnion.maxX
            if leftSlack > heightUnit * 2.5 {
                minX = max(minX, textUnion.minX - heightUnit * 3.2)
            }
            if rightSlack > heightUnit * 3.5 {
                maxX = min(maxX, textUnion.maxX + heightUnit * 2.8)
            }
        }

        // 5) 单帖头详情：纠正头像列/顶边，并把底边收到第一条操作行。
        // 多帖头短卡（Vision 已收成主帖）不再重写，避免把回复区/侧栏重新扩进来。
        let subjectRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let topHeader = headersInColumn
            .filter { subjectRect.intersects($0.rect) }
            .max(by: { $0.rect.midY < $1.rect.midY })
        let singleDetail = column.width <= input.bounds.width * AnchorBand.maxSocialColumnWidthRatio
            && headersInColumn.count == 1
            && topHeader != nil
        if let topHeader, !snappedContainer, singleDetail {
            let unit = max(topHeader.rect.height, 10)
            let nearFloor = max(input.bounds.minY, topHeader.rect.midY - input.bounds.height * 0.28)
            let farFloor = max(input.bounds.minY, topHeader.rect.midY - input.bounds.height * 0.62)
            let nearAction = engagementRowMinY(
                below: topHeader,
                floor: nearFloor,
                boxes: boxes.filter {
                    $0.rect.midY < topHeader.rect.midY - heightUnit * 2
                        && $0.rect.midY > nearFloor
                },
                column: column,
                heightUnit: heightUnit,
                pickTopmost: true
            )
            // 第一条操作行靠近帖头 → 短主帖；否则按长主帖收底。
            let shortSubject = nearAction.map { topHeader.rect.midY - $0 <= input.bounds.height * 0.34 } ?? false
                || (maxY - minY) <= input.bounds.height * 0.34

            minX = topHeader.rect.minX - unit * 4.4
            if shortSubject {
                maxY = max(maxY, min(input.bounds.maxY, topHeader.rect.maxY + unit * 2.9))
                if !textUnion.isNull {
                    maxX = min(maxX, max(textUnion.maxX + unit * 1.2, minX + unit * 14))
                }
                if let actionBottom = nearAction {
                    minY = actionBottom - unit * 2.5
                } else {
                    let nearestBelow = boxes
                        .filter { $0.rect.maxY <= minY - 1 }
                        .map(\.rect.maxY)
                        .max() ?? input.bounds.minY
                    if minY - nearestBelow >= heightUnit * 3.5 {
                        minY = min(maxY - heightUnit * 8, minY + heightUnit * 1.8)
                    }
                }
            } else {
                if !textUnion.isNull {
                    maxX = min(maxX, textUnion.maxX + unit * 1.6)
                }
                let actionBottom = nearAction ?? engagementRowMinY(
                    below: topHeader,
                    floor: farFloor,
                    boxes: boxes.filter {
                        $0.rect.midY < topHeader.rect.midY - heightUnit * 2
                            && $0.rect.midY > farFloor
                    },
                    column: column,
                    heightUnit: heightUnit,
                    pickTopmost: true
                )
                if let actionBottom {
                    minY = actionBottom - unit * 0.85
                }
            }
            minX = max(input.bounds.minX, minX)
            maxX = min(input.bounds.maxX, maxX)
        }

        var tightened = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            .intersection(input.bounds)
        // 收紧后再次吸附可信容器，避免文字包络回写覆盖 visuallyValidated。
        tightened = snappedToContainerCue(tightened, input: input)
        tightened = stabilized(tightened)
        guard tightened.width >= input.bounds.width * 0.05,
              tightened.height >= input.bounds.height * 0.04 else { return nil }
        let remainingBlank = blankTailHeight(in: tightened, input: input, boxes: boxes)
        let keepPostGap = headersInColumn.contains {
            $0.rect.maxY <= tightened.minY + heightUnit
                && tightened.minY <= $0.rect.maxY + heightUnit * 4
        }
        if remainingBlank / max(tightened.height, 1) >= 0.28,
           remainingBlank >= heightUnit * 2.5,
           !keepPostGap {
            return nil
        }
        return AutoRegionPickResult(rect: tightened, confidence: result.confidence)
    }

    /// 将浮点边界稳定到可重复的像素级值，减少相同线索因计算顺序产生细微漂移。
    private func stabilized(_ rect: CGRect) -> CGRect {
        CGRect(
            x: (rect.minX * 1000).rounded() / 1000,
            y: (rect.minY * 1000).rounded() / 1000,
            width: (rect.width * 1000).rounded() / 1000,
            height: (rect.height * 1000).rounded() / 1000
        )
    }

    /// 计算候选底部在最后一项前景之后的空白高度。
    private func blankTailHeight(
        in rect: CGRect,
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> CGFloat {
        guard let contentBottom = lastForegroundMinY(in: rect, input: input, boxes: boxes) else {
            return rect.height
        }
        return max(0, contentBottom - rect.minY)
    }

    /// 找到候选内最靠近底边的文本或有效视觉前景位置，供空尾裁剪使用。
    private func lastForegroundMinY(
        in rect: CGRect,
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> CGFloat? {
        let textBottoms = boxes
            .filter { rect.intersects($0.rect) }
            .map(\.rect.minY)
        // 媒体/显著性块也算前景，避免把主帖配图收成「空白尾」。
        let cueBottoms = input.visualCues
            .filter { cue in
                let overlap = cue.rect.intersection(rect)
                guard !overlap.isNull else { return false }
                // 背景全窗吸附块不计入前景；块内/重叠的容器与显著性可保留。
                if cue.snapsToBounds {
                    return cue.rect.width <= input.bounds.width * 0.85
                        && overlap.area >= min(cue.rect.area, rect.area) * 0.08
                }
                // 过长 saliency 不作为前景下沿证据。
                if cue.rect.height > input.bounds.height * 0.50 { return false }
                return overlap.area >= min(cue.rect.area, rect.area) * 0.05
            }
            .map(\.rect.minY)
        let bottoms = textBottoms + cueBottoms
        return bottoms.min()
    }

    /// 对高度重叠或互相包含的同主体提案只保留统一评分更高的代表。
    private func uniqueRepresentatives(
        _ results: [AutoRegionPickResult],
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox],
        ranking: (AutoRegionPickResult) -> Double
    ) -> [AutoRegionPickResult] {
        let ordered = results.sorted { lhs, rhs in
            let ls = ranking(lhs)
            let rs = ranking(rhs)
            if abs(ls - rs) > 1e-6 { return ls > rs }
            return lhs.confidence > rhs.confidence
        }
        var kept: [AutoRegionPickResult] = []
        for result in ordered {
            let isVariant = kept.contains { existing in
                sharesMajorForeground(existing, result, boxes: boxes)
                    || positiveOverlapOrContainment(existing.rect, result.rect)
            }
            if !isVariant {
                kept.append(result)
            }
        }
        return kept
    }

    /// 按得分顺序抑制仍有正面积重叠的候选，保证最终候选可以独立点击。
    private func suppressConflicts(
        _ results: [AutoRegionPickResult],
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox],
        ranking: (AutoRegionPickResult) -> Double
    ) -> [AutoRegionPickResult] {
        let ordered = results.sorted { lhs, rhs in
            let ls = ranking(lhs)
            let rs = ranking(rhs)
            if abs(ls - rs) > 1e-6 { return ls > rs }
            return lhs.confidence > rhs.confidence
        }
        guard let primary = ordered.first else { return [] }
        // 本轮产品契约：最终只展示主候选（0 或 1）。
        _ = input
        _ = boxes
        return [primary]
    }

    /// 判断两个候选是否有正面积交叠或包含关系，边缘接触不算冲突。
    private func positiveOverlapOrContainment(_ a: CGRect, _ b: CGRect) -> Bool {
        if a.contains(b) || b.contains(a) { return true }
        let overlap = a.intersection(b)
        return !overlap.isNull && overlap.area > 0.001
    }

    /// 检查两个候选是否覆盖同一批主要文本/视觉前景，用于识别几何不同但语义相同的提案。
    private func sharesMajorForeground(
        _ a: AutoRegionPickResult,
        _ b: AutoRegionPickResult,
        boxes: [AutoRegionTextBox]
    ) -> Bool {
        let aBoxes = boxes.filter {
            let overlap = $0.rect.intersection(a.rect)
            return !overlap.isNull && overlap.area >= $0.rect.area * 0.5
        }
        let bBoxes = boxes.filter {
            let overlap = $0.rect.intersection(b.rect)
            return !overlap.isNull && overlap.area >= $0.rect.area * 0.5
        }
        guard !aBoxes.isEmpty, !bBoxes.isEmpty else { return false }
        let shared = aBoxes.filter { left in
            bBoxes.contains { right in
                left.rect.intersects(right.rect)
                    && left.rect.intersection(right.rect).area >= min(left.rect.area, right.rect.area) * 0.5
            }
        }
        let sharedArea = shared.reduce(CGFloat.zero) { $0 + $1.rect.area }
        let minSubject = min(
            aBoxes.reduce(CGFloat.zero) { $0 + $1.rect.area },
            bBoxes.reduce(CGFloat.zero) { $0 + $1.rect.area }
        )
        return sharedArea >= minSubject * 0.45
    }

    /// 以单个布局锚点尝试社交卡、动作卡、文档列和通用内容路径，返回该锚点的最佳原始结果。
    private func rawPick(
        from input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox],
        seed: CGPoint
    ) -> AutoRegionPickResult? {
        let column = contentColumn(from: boxes, bounds: input.bounds)
        if let actionCardRect = actionCardRect(from: boxes, anchor: seed, bounds: input.bounds) {
            return AutoRegionPickResult(rect: actionCardRect, confidence: 0.84)
        }
        if let postRect = postRect(
            from: boxes,
            anchor: seed,
            column: column,
            bounds: input.bounds,
            visualCues: input.visualCues
        ) {
            return AutoRegionPickResult(rect: postRect, confidence: 0.9)
        }
        if let socialCardRect = socialCardRect(from: boxes, anchor: seed, bounds: input.bounds) {
            return AutoRegionPickResult(rect: socialCardRect, confidence: 0.86)
        }
        if let documentRect = documentRect(from: input, boxes: boxes, seed: seed) {
            return AutoRegionPickResult(rect: documentRect, confidence: 0.8)
        }
        if let containerRect = anchorContainerRect(from: input, boxes: boxes, seed: seed) {
            return AutoRegionPickResult(rect: containerRect, confidence: 0.75)
        }
        if let contentRect = genericContentRect(from: boxes, anchor: seed, bounds: input.bounds) {
            let rect = visuallyBoundedContentRect(contentRect, input: input, seed: seed)
                ?? anchorContentRect(from: boxes, anchor: seed, bounds: input.bounds)
                ?? contentRect
            return AutoRegionPickResult(rect: rect, confidence: 0.65)
        }

        let columnBoxes = boxes.filter { $0.rect.intersects(column.insetBy(dx: -horizontalPadding, dy: 0)) }
        let groups = verticalGroups(from: columnBoxes.map(\.rect))
        let entries = groups.map { group in
            (group: group, rect: group.reduce(CGRect.null) { $0.union($1) })
        }.filter { !$0.rect.isNull }
        guard let selectedIndex = groupIndex(containingOrAbove: seed, entries: entries) else { return nil }

        var raw = cardRect(entries: entries, selectedIndex: selectedIndex, column: column, bounds: input.bounds)
        let nextHeaders = geometricPostHeaders(in: columnBoxes, column: column, bounds: input.bounds)
            .filter { $0.rect.midY < seed.y - verticalPadding }
        if let nextHeader = nextHeaders.max(by: { $0.rect.midY < $1.rect.midY }) {
            let bottom = max(raw.minY, nextHeader.rect.maxY + medianHeight(in: columnBoxes.map(\.rect)) * 0.5)
            raw = CGRect(x: raw.minX, y: bottom, width: raw.width, height: raw.maxY - bottom)
        }
        let expanded = raw
            .intersection(input.bounds)

        guard expanded.width >= input.bounds.width * 0.05,
              expanded.height >= input.bounds.height * 0.04 else { return nil }
        return AutoRegionPickResult(rect: expanded, confidence: min(1, Double(entries[selectedIndex].group.count) / 3.0))
    }

    /// 从作者行、正文、媒体和互动行组合社交卡片边界，阻止吞入下一条帖子。
    private func socialCardRect(
        from boxes: [AutoRegionTextBox],
        anchor: CGPoint,
        bounds: CGRect
    ) -> CGRect? {
        let content = socialContentBoxes(from: boxes, bounds: bounds)
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .filter {
                $0.rect.minX >= anchor.x - bounds.width * 0.12
                    && $0.rect.maxX <= anchor.x + bounds.width * 0.13
            }
        let height = medianHeight(in: content.map(\.rect))
        guard height > 0 else { return nil }

        let headers = content.filter { header in
            guard header.rect.width <= bounds.width * 0.09,
                  header.rect.minX <= anchor.x - bounds.width * 0.055,
                  header.rect.midY > anchor.y,
                  header.rect.midY <= anchor.y + bounds.height * 0.18 else {
                return false
            }
            let hasLongLineBelow = content.contains {
                $0.rect.width >= bounds.width * 0.14
                    && $0.rect.maxY <= header.rect.minY
                    && header.rect.minY - $0.rect.maxY <= height * 3.5
            }
            let hasLongLineAbove = content.contains {
                $0.rect.width >= bounds.width * 0.14
                    && $0.rect.minY >= header.rect.maxY
                    && $0.rect.minY - header.rect.maxY <= height * 2.5
            }
            return hasLongLineBelow && !hasLongLineAbove
        }
        guard let header = headers.min(by: { $0.rect.midY < $1.rect.midY }) else { return nil }

        let rowBoxes = content
            .filter {
                $0.rect.width <= bounds.width * 0.09
                    && $0.rect.maxY < anchor.y
                    && $0.rect.minY >= header.rect.minY - bounds.height * 0.36
            }
            .sorted { $0.rect.midY > $1.rect.midY }
        var rows: [[AutoRegionTextBox]] = []
        for box in rowBoxes {
            if let index = rows.indices.last,
               abs(rows[index][0].rect.midY - box.rect.midY) <= height * 0.8 {
                rows[index].append(box)
            } else {
                rows.append([box])
            }
        }
        guard let actionRow = rows
            .filter({ row in
                guard row.count >= 2 else { return false }
                let rect = row.reduce(CGRect.null) { $0.union($1.rect) }
                return rect.width >= bounds.width * 0.07
            })
            .min(by: { $0[0].rect.midY < $1[0].rect.midY }) else {
            return nil
        }

        let actionRect = actionRow.reduce(CGRect.null) { $0.union($1.rect) }
        let cardText = content.filter {
            $0.rect.maxY <= header.rect.maxY && $0.rect.minY >= actionRect.minY
        }
        let horizontal = cardText.reduce(CGRect.null) { $0.union($1.rect) }
        guard !horizontal.isNull else { return nil }

        return CGRect(
            x: horizontal.minX - height * 4.4,
            y: actionRect.minY - height * 1.1,
            width: horizontal.width + height * 5.8,
            height: header.rect.maxY - actionRect.minY + height * 2.8
        )
        .intersection(bounds)
    }

    /// 利用底部动作行和容器视觉边界确定带按钮卡片的完整区域。
    private func actionCardRect(
        from boxes: [AutoRegionTextBox],
        anchor: CGPoint,
        bounds: CGRect
    ) -> CGRect? {
        // 几何动作行：同一水平带上多个短框；不再读取「赞/评论」字面量。
        let content = socialContentBoxes(from: boxes, bounds: bounds)
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .filter {
                $0.rect.minX >= anchor.x - bounds.width * 0.16
                    && $0.rect.maxX <= anchor.x + bounds.width * 0.15
            }
        let height = medianHeight(in: content.map(\.rect))
        guard height > 0 else { return nil }

        var rows: [(boxes: [AutoRegionTextBox], rect: CGRect)] = []
        for box in content.sorted(by: { $0.rect.midY < $1.rect.midY }) {
            if let index = rows.indices.last,
               abs(rows[index].rect.midY - box.rect.midY) <= height * 0.8 {
                rows[index].boxes.append(box)
                rows[index].rect = rows[index].rect.union(box.rect)
            } else {
                rows.append(([box], box.rect))
            }
        }

        let actionRows = rows.filter { row in
            guard row.boxes.count >= 2 else { return false }
            let shortCount = row.boxes.filter { $0.rect.width <= bounds.width * 0.08 }.count
            return shortCount >= 2
                && row.rect.width >= bounds.width * 0.08
                && row.rect.midY <= anchor.y + height
                && anchor.y - row.rect.midY <= bounds.height * 0.25
        }
        guard let action = actionRows.max(by: { $0.rect.midY < $1.rect.midY }) else { return nil }

        var selected = action.rect
        for row in rows where row.rect.minY >= selected.maxY {
            let gap = row.rect.minY - selected.maxY
            guard gap <= height * 1.55 else { break }
            selected = selected.union(row.rect)
        }
        guard selected.maxY >= anchor.y else { return nil }

        let topRow = rows
            .filter { $0.rect.maxY <= selected.maxY + 0.5 && $0.rect.minY >= selected.maxY - height * 2 }
            .max(by: { $0.rect.maxY < $1.rect.maxY })
        let topTextWidth = topRow?.boxes.reduce(0) { $0 + $1.rect.width } ?? 0
        let topPad = topTextWidth < bounds.width * 0.12 ? height * 2.3 : height * 0.5
        var rect = CGRect(
            x: selected.minX - height * 0.75,
            y: selected.minY - height * 1.25,
            width: selected.width + height * 2.75,
            height: selected.height + height * 1.25 + topPad
        )
        .intersection(bounds)
        // 扩到内容列，避免动作行窄框丢掉头像列。
        let column = contentColumn(from: boxes, bounds: bounds)
        if column.width >= bounds.width * 0.15,
           abs(rect.midX - column.midX) <= bounds.width * 0.12 {
            let expanded = CGRect(
                x: column.minX,
                y: rect.minY,
                width: column.width,
                height: rect.height
            ).intersection(bounds)
            if expanded.width >= rect.width { rect = expanded }
        }
        return rect
    }

    /// 为长文/对话页面选取主内容列，允许标题上方留白但排除孤立全局标题。
    private func documentRect(
        from input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox],
        seed: CGPoint
    ) -> CGRect? {
        let sizedCues = input.visualCues
            .filter { !$0.snapsToBounds }
            .filter {
                $0.rect.width >= input.bounds.width * 0.25
                    && $0.rect.width <= input.bounds.width * 0.60
                    && $0.rect.height >= input.bounds.height * 0.33
                    && $0.rect.height <= input.bounds.height * 0.65
            }
        let cues = sizedCues.filter {
            $0.rect.contains(seed) || abs($0.rect.midX - seed.x) <= input.bounds.width * 0.20
        }
        guard let cue = (cues.isEmpty ? sizedCues : cues).max(by: { $0.weight < $1.weight }) else {
            return nil
        }

        let bottom = input.bounds.minY + input.bounds.height * 0.12
        let top = input.bounds.maxY - input.bounds.height * 0.07
        let text = boxes.filter {
            $0.rect.maxX >= cue.rect.minX
                && $0.rect.minX <= cue.rect.maxX
                && $0.rect.maxY <= top
                && $0.rect.minY >= bottom
        }
        guard text.count >= 4 else { return nil }

        let groups = verticalGroups(from: text.map(\.rect))
            .map { $0.reduce(CGRect.null) { $0.union($1) } }
            .sorted { $0.maxY > $1.maxY }
        guard zip(groups, groups.dropFirst()).contains(where: { pair in
            pair.0.minY - pair.1.maxY >= input.bounds.height * 0.20
        }) else {
            return nil
        }

        let padding = medianHeight(in: text.map(\.rect)) + 1
        let textTop = text.map(\.rect.maxY).max() ?? top
        return CGRect(
            x: cue.rect.minX - padding,
            y: bottom,
            width: cue.rect.width + padding * 2,
            height: min(top, textTop + medianHeight(in: text.map(\.rect)) * 0.5) - bottom
        )
        .intersection(input.bounds)
    }

    /// 围绕锚点从可吸附视觉容器中选择最小完整宿主，避免落到外层整页背景。
    private func anchorContainerRect(
        from input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox],
        seed: CGPoint
    ) -> CGRect? {
        let cues = input.visualCues.filter {
            $0.snapsToBounds
                && $0.rect.contains(seed)
                && $0.rect.width >= input.bounds.width * 0.08
                && $0.rect.width <= input.bounds.width * 0.25
                && $0.rect.height >= input.bounds.height * 0.15
                && $0.rect.height <= input.bounds.height * 0.45
        }
        guard let cue = cues.max(by: { $0.rect.area < $1.rect.area }) else { return nil }

        let verticalReach = cue.rect.height * 0.16
        let captions = boxes.filter {
            $0.rect.maxX >= cue.rect.minX
                && $0.rect.minX <= cue.rect.maxX
                && $0.rect.maxY >= cue.rect.minY - verticalReach
                && $0.rect.minY <= cue.rect.maxY + verticalReach
        }
        guard !captions.isEmpty else { return nil }

        let height = medianHeight(in: captions.map(\.rect))
        if cue.rect.width < input.bounds.width * 0.09,
           let tallerCue = input.visualCues
               .filter(\.snapsToBounds)
               .filter({ $0.rect.contains(seed) && $0.rect.height >= cue.rect.height * 1.4 })
               .min(by: { $0.rect.area < $1.rect.area }) {
            let left = cue.rect.minX - height * 0.4
            let right = tallerCue.rect.maxX - height * 0.65
            return CGRect(
                x: left,
                y: cue.rect.minY - height * 0.5,
                width: right - left,
                height: cue.rect.height + height * 1.25
            )
            .intersection(input.bounds)
        }

        let content = captions.reduce(cue.rect) { $0.union($1.rect) }
        let rect = CGRect(
            x: content.minX - height * 3,
            y: content.minY - height * 0.2,
            width: content.width + height * 4,
            height: content.height + height * 1.7
        )
        .intersection(input.bounds)
        return rect
    }

    /// 以视觉容器为边界并验证内部文本密度，生成不依赖站点文字指纹的内容候选。
    private func visuallyBoundedContentRect(
        _ base: CGRect,
        input: AutoRegionPickInput,
        seed: CGPoint
    ) -> CGRect? {
        let seeds = input.visualCues.filter {
            !$0.snapsToBounds
                && $0.weight >= 0.14
                && $0.rect.minX <= seed.x
                && $0.rect.maxX >= seed.x
                && $0.rect.width >= input.bounds.width * 0.35
                && $0.rect.width <= input.bounds.width * 0.70
                && $0.rect.height <= input.bounds.height * 0.65
                && distance(from: seed, to: $0.rect) <= input.bounds.height * 0.15
        }
        guard let visualSeed = seeds.max(by: { $0.weight < $1.weight }) else { return nil }

        let containers = input.visualCues.filter {
            let overlap = $0.rect.intersection(visualSeed.rect)
            return $0.snapsToBounds
                && !overlap.isNull
                && $0.rect.width <= input.bounds.width * 0.40
                && $0.rect.height <= input.bounds.height * 0.50
                && overlap.width >= min($0.rect.width, visualSeed.rect.width) * 0.15
                && overlap.height >= min($0.rect.height, visualSeed.rect.height) * 0.12
                && distance(from: seed, to: $0.rect) <= $0.rect.width * 1.15
        }
        let horizontal = containers.reduce(visualSeed.rect) { $0.union($1.rect) }
        let sidePadding = horizontalPadding * 0.85
        let bottom = max(base.minY, input.bounds.minY + input.bounds.height * 0.10)
        let top = min(input.bounds.maxY, base.maxY + verticalPadding * 2.7)
        let rect = CGRect(
            x: horizontal.minX - sidePadding,
            y: bottom,
            width: horizontal.width + sidePadding * 2,
            height: top - bottom
        )
        .intersection(input.bounds)
        return rect.width >= input.bounds.width * 0.20
            && rect.height >= input.bounds.height * 0.16
            ? rect : nil
    }

    /// 从锚点附近的 OCR 几何扩展主体区域，并在结构边界处停止。
    private func anchorContentRect(
        from boxes: [AutoRegionTextBox],
        anchor: CGPoint,
        bounds: CGRect
    ) -> CGRect? {
        let text = pageContentBoxes(from: boxes, bounds: bounds)
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let height = medianHeight(in: text.map(\.rect))
        guard height > 0 else { return nil }

        let bottomFraction: CGFloat = anchor.y > bounds.minY + bounds.height * 0.75 ? 0.04 : 0.135
        let bottomLimit = bounds.minY + bounds.height * bottomFraction
        let topLimit = min(
            bounds.maxY - bounds.height * 0.07,
            anchor.y + bounds.height * 0.32,
            bounds.minY + bounds.height * 0.75
        )
        let eligible = text.filter {
            $0.rect.minY >= bottomLimit && $0.rect.maxY <= topLimit
                && $0.rect.minX >= bounds.minX + bounds.width * 0.12
        }
        var selected = eligible.filter {
            $0.rect.minX <= anchor.x && $0.rect.maxX >= anchor.x
                || abs($0.rect.midX - anchor.x) <= bounds.width * 0.12
        }
        guard !selected.isEmpty else { return nil }

        var horizontal = selected.reduce(CGRect.null) { $0.union($1.rect) }
        var didExpand = true
        while didExpand {
            didExpand = false
            for box in eligible where !selected.contains(where: { $0 == box }) {
                let gap = max(horizontal.minX - box.rect.maxX, box.rect.minX - horizontal.maxX, 0)
                if gap <= height * 4 {
                    selected.append(box)
                    horizontal = horizontal.union(box.rect)
                    didExpand = true
                }
            }
        }

        guard selected.count >= 8,
              horizontal.width >= bounds.width * 0.45,
              horizontal.width <= bounds.width * 0.85 else {
            return nil
        }

        let bottom = max(bottomLimit, selected.map(\.rect.minY).min()! - height * 1.6)
        let top = min(topLimit, selected.map(\.rect.maxY).max()! + height * 1.4)
        let rect = CGRect(
            x: horizontal.minX - height * 4.2,
            y: bottom,
            width: horizontal.width + height * 7.2,
            height: top - bottom
        )
        .intersection(bounds)
        return rect
    }

    /// 依据重叠视觉线索调整置信度、吸附容器，并用紧凑 Attention 色块裁掉无证据空白。
    private func visuallyValidated(
        _ result: AutoRegionPickResult,
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> AutoRegionPickResult {
        guard result.confidence >= 0.6 else { return result }
        let snapped = snappedToContainerCue(result.rect, input: input)
        let rect = trimmedUnsupportedLeftMargin(snapped, input: input, boxes: boxes)
        // ponytail: cap stacked weak cues; tune per-cue fusion only if image regressions need it.
        let boost = min(0.25, input.visualCues.reduce(0.0) { current, cue in
            current + visualAgreement(candidate: rect, cue: cue, bounds: input.bounds) * cue.weight
        })
        guard boost > 0 || rect != result.rect else { return result }
        return AutoRegionPickResult(rect: rect, confidence: min(1, result.confidence + boost))
    }

    /// 当候选左侧明显脱离 Attention 色块且没有正文时，裁掉这段无证据空白。
    private func trimmedUnsupportedLeftMargin(
        _ rect: CGRect,
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> CGRect {
        guard let focus = input.visualCues
            .filter({ $0.kind == .attentionFocus })
            .max(by: { $0.rect.area < $1.rect.area })?.rect.intersection(input.bounds),
              !focus.isNull else {
            return rect
        }
        let overlap = rect.intersection(focus)
        guard !overlap.isNull,
              overlap.area >= min(rect.area, focus.area) * 0.25 else {
            return rect
        }

        let unit = max(1, medianHeight(in: boxes.map(\.rect)))
        let focusedText = boxes.filter { box in
            let focusOverlap = box.rect.intersection(focus)
            return rect.intersects(box.rect)
                && !focusOverlap.isNull
                && focusOverlap.area >= box.rect.area * 0.35
                && box.rect.width >= max(unit * 3, focus.width * 0.08)
        }
        guard let textLeft = focusedText.map(\.rect.minX).min() else { return rect }

        let unsupportedWidth = textLeft - rect.minX
        guard unsupportedWidth > max(unit * 2.5, input.bounds.width * 0.025) else {
            return rect
        }
        let correctedMinX = max(rect.minX, textLeft - unit * 0.25)
        guard rect.maxX - correctedMinX >= input.bounds.width * 0.05 else { return rect }

        #if DEBUG
        debugLog(
            "Attention 色块横向纠偏：原左缘=\(rect.minX) "
                + "正文左缘=\(textLeft) 修正左缘=\(correctedMinX)"
        )
        #endif
        return CGRect(
            x: correctedMinX,
            y: rect.minY,
            width: rect.maxX - correctedMinX,
            height: rect.height
        )
    }

    /// 只吸附到尺寸兼容且覆盖当前主体的矩形/背景容器，避免跳到更大页面壳层。
    private func snappedToContainerCue(_ rect: CGRect, input: AutoRegionPickInput) -> CGRect {
        guard rect.width < input.bounds.width * 0.70 else { return rect }
        return input.visualCues
            .filter(\.snapsToBounds)
            .map { $0.rect.intersection(input.bounds) }
            .filter { !rect.isNull && !$0.isNull }
            .filter { cue in
                let overlap = rect.intersection(cue)
                guard !overlap.isNull else { return false }
                let candidateCoverage = overlap.area / max(rect.area, 1)
                let cueCoverage = overlap.area / max(cue.area, 1)
                let areaRatio = cue.area / max(rect.area, 1)
                return candidateCoverage >= 0.52
                    && cueCoverage >= 0.40
                    && cue.width <= input.bounds.width * 0.90
                    && cue.width >= rect.width * 0.95
                    && cue.height >= rect.height * 0.75
                    && cue.height <= rect.height * 1.12
                    && cue.area <= rect.area * 1.08
                    && cue.minY > input.bounds.minY + 20
                    && cue.maxY < input.bounds.maxY - 20
                    && areaRatio >= 0.65
                    && areaRatio <= 1.15
            }
            .max { lhs, rhs in
                visualAgreement(candidate: rect, cue: AutoRegionVisualCue(rect: lhs, weight: 1), bounds: input.bounds)
                    < visualAgreement(candidate: rect, cue: AutoRegionVisualCue(rect: rhs, weight: 1), bounds: input.bounds)
            } ?? rect
    }

    /// 按 IoU、包含度、线索权重和相对页面尺寸计算视觉线索对候选的支持度。
    private func visualAgreement(candidate: CGRect, cue: AutoRegionVisualCue, bounds: CGRect) -> Double {
        let candidate = candidate.intersection(bounds)
        let cueRect = cue.rect.intersection(bounds)
        guard !candidate.isNull, !cueRect.isNull else { return 0 }

        let overlap = candidate.intersection(cueRect)
        guard !overlap.isNull else { return 0 }

        let cueCoverage = overlap.area / max(cueRect.area, 1)
        let candidateCoverage = overlap.area / max(candidate.area, 1)
        return Double(cueCoverage * 0.8 + candidateCoverage * 0.2)
    }

    /// 从文本横向分布估计主内容列，排除窄侧栏对后续候选宽度的干扰。
    private func contentColumn(from boxes: [AutoRegionTextBox], bounds: CGRect) -> CGRect {
        let rects = boxes.map(\.rect)
        let contentBoxes = pageContentBoxes(from: boxes, bounds: bounds).map(\.rect)
        let source = contentBoxes.isEmpty ? rects : contentBoxes
        let union = source.reduce(CGRect.null) { $0.union($1) }
        guard !union.isNull else { return bounds }

        let textHeight = medianHeight(in: source)
        let hasText = boxes.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        // 侧边 gutter 用相对窗宽封顶，避免大字号把主列撑成「近全宽」误杀社交锚点。
        let leftGutter = hasText
            ? max(horizontalPadding, min(bounds.width * 0.065, textHeight * 3.2))
            : max(horizontalPadding, textHeight * 2.4)
        let rightGutter = hasText
            ? max(horizontalPadding, min(bounds.width * 0.04, textHeight * 1.2))
            : max(horizontalPadding, textHeight * 6.0)
        let left = max(bounds.minX, union.minX - leftGutter)
        let right = min(bounds.maxX, union.maxX + rightGutter)

        return CGRect(
            x: left,
            y: bounds.minY,
            width: right - left,
            height: bounds.height
        )
    }

    /// 过滤页面边缘和明显 chrome 文本，保留用于通用内容列分析的 OCR 框。
    private func pageContentBoxes(from boxes: [AutoRegionTextBox], bounds: CGRect) -> [AutoRegionTextBox] {
        // 约等于旧硬窗 140pt@~1100 高：裁掉顶栏/标签，避免主列被撑满窗宽。
        let chromeCutoff = bounds.maxY - bounds.height * 0.125
        let bottomChromeCutoff = bounds.minY + bounds.height * 0.06
        return boxes.filter {
            $0.rect.maxY <= chromeCutoff
                && $0.rect.minY >= bottomChromeCutoff
        }
    }

    /// 保留可能属于社交帖子列的文本框，并排除侧边导航及全局栏位。
    private func socialContentBoxes(from boxes: [AutoRegionTextBox], bounds: CGRect) -> [AutoRegionTextBox] {
        let chromeCutoff = bounds.maxY - bounds.height * 0.08
        let bottomChromeCutoff = bounds.minY + bounds.height * 0.06
        return boxes.filter {
            $0.rect.maxY <= chromeCutoff
                && $0.rect.minY >= bottomChromeCutoff
        }
    }

    /// 以锚点和已识别作者行构造帖子候选，并使用下一作者行或回复结构作为底边。
    private func postRect(
        from boxes: [AutoRegionTextBox],
        anchor: CGPoint,
        column: CGRect,
        bounds: CGRect,
        visualCues: [AutoRegionVisualCue] = []
    ) -> CGRect? {
        let contentBoxes = socialContentBoxes(from: boxes, bounds: bounds)
        let columnBoxes = contentBoxes.filter {
            $0.rect.intersects(column.insetBy(dx: -horizontalPadding, dy: 0))
        }
        let textBoxes = columnBoxes.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard textBoxes.count >= 2 else { return nil }

        let headers = geometricPostHeaders(in: textBoxes, column: column, bounds: bounds)
        guard let currentHeader = currentHeader(for: anchor, in: headers) else { return nil }

        return postRect(
            for: currentHeader,
            anchor: anchor,
            boxes: textBoxes,
            headers: headers,
            column: column,
            bounds: bounds,
            visualCues: visualCues
        )
    }

    /// 为所有几何帖子头生成候选矩形，并保留能够覆盖锚点上下文的项。
    private func postCandidates(
        from boxes: [AutoRegionTextBox],
        anchor: CGPoint,
        column: CGRect,
        bounds: CGRect
    ) -> [AutoRegionPickResult] {
        // 保留签名；视觉线索经 input 路径传入见 overload。
        postCandidates(from: boxes, anchor: anchor, column: column, bounds: bounds, visualCues: [])
    }

    /// 在给定内容列与高度单位下生成帖子候选，供多条调用路径共享边界规则。
    private func postCandidates(
        from boxes: [AutoRegionTextBox],
        anchor: CGPoint,
        column: CGRect,
        bounds: CGRect,
        visualCues: [AutoRegionVisualCue]
    ) -> [AutoRegionPickResult] {
        let contentBoxes = socialContentBoxes(from: boxes, bounds: bounds)
        let textBoxes = contentBoxes
            .filter { $0.rect.intersects(column.insetBy(dx: -horizontalPadding, dy: 0)) }
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let headers = geometricPostHeaders(in: textBoxes, column: column, bounds: bounds)

        return headers.compactMap { header in
            let headerAnchor = CGPoint(x: anchor.x, y: header.rect.minY - medianHeight(in: textBoxes.map(\.rect)) * 2)
            guard let rect = postRect(
                for: header,
                anchor: headerAnchor,
                boxes: textBoxes,
                headers: headers,
                column: column,
                bounds: bounds,
                visualCues: visualCues
            ) else {
                return nil
            }
            return AutoRegionPickResult(rect: rect, confidence: 0.8)
        }
    }

    /// 根据单个帖子头、相邻帖子头和互动行计算完整帖子矩形。
    private func postRect(
        for currentHeader: AutoRegionTextBox,
        anchor: CGPoint,
        boxes textBoxes: [AutoRegionTextBox],
        headers: [AutoRegionTextBox],
        column: CGRect,
        bounds: CGRect,
        visualCues: [AutoRegionVisualCue]
    ) -> CGRect? {
        let heightUnit = max(currentHeader.rect.height, medianHeight(in: textBoxes.map(\.rect)))
        if currentHeader.rect.midY - anchor.y > max(bounds.height * 0.55, heightUnit * 12),
           let orphan = orphanPostRect(anchor: anchor, boxes: textBoxes, headers: headers, column: column, heightUnit: heightUnit, bounds: bounds) {
            return orphan
        }

        let topPadding = topPadding(for: currentHeader, heightUnit: heightUnit)
        // 头像/显示名通常略高于 handle 行。
        let top = min(bounds.maxY, currentHeader.rect.maxY + max(topPadding, heightUnit * 1.85))
        let bottom = bottomBoundary(
            below: currentHeader,
            anchor: anchor,
            boxes: textBoxes,
            headers: headers,
            heightUnit: heightUnit,
            bounds: bounds,
            column: column,
            visualCues: visualCues
        )
        let left = leftEdge(
            for: currentHeader,
            boxes: textBoxes,
            top: top,
            bottom: bottom,
            column: column,
            heightUnit: heightUnit
        )

        guard top - bottom >= heightUnit * 2.5 else { return nil }
        let right = min(column.maxX, max(left + heightUnit * 5, column.maxX - heightUnit * 0.45))
        return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
            .intersection(bounds)
    }

    /// 从文本垂直分组生成面板候选，支持跨越合理空隙的完整内容区域。
    private func contentPanelCandidates(
        from input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox],
        primary: AutoRegionPickResult?,
        prefersPrimary: Bool,
        seed: CGPoint
    ) -> [AutoRegionPickResult] {
        guard let geometry = contentPanelGeometry(
            anchorX: seed.x,
            input: input,
            boxes: boxes
        ) else {
            return []
        }
        return contentPanelCandidates(
            geometry: geometry,
            input: input,
            boxes: boxes,
            primary: primary,
            prefersPrimary: prefersPrimary,
            seed: seed
        )
    }

    private struct ContentPanelGeometry {
        let content: [AutoRegionTextBox]
        let selected: [AutoRegionTextBox]
        let heightUnit: CGFloat
        let left: CGFloat
        let right: CGFloat
        let textBounds: CGRect
    }

    /// 计算一组文本对应的面板外接边界，并结合视觉容器修正宽度和上下界。
    private func contentPanelGeometry(
        anchorX: CGFloat,
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> ContentPanelGeometry? {
        let topInset = input.bounds.height * 0.028
        let content = boxes.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && $0.rect.maxY <= input.bounds.maxY - topInset
                && $0.rect.minY >= input.bounds.minY + input.bounds.height * 0.01
        }
        guard content.count >= 6 else { return nil }

        let heightUnit = medianHeight(in: content.map(\.rect))
        let width = max(1, Int(ceil(input.bounds.width)))
        let originX = input.bounds.minX
        var occupancy = Array(repeating: CGFloat.zero, count: width)
        for box in content {
            let lower = max(0, Int(floor(box.rect.minX - originX)))
            let upper = min(width, Int(ceil(box.rect.maxX - originX)))
            guard lower < upper else { continue }
            for index in lower..<upper {
                occupancy[index] += box.rect.height
            }
        }

        let radius = max(2, Int(heightUnit * 0.6))
        var prefix = Array(repeating: CGFloat.zero, count: occupancy.count + 1)
        for index in occupancy.indices {
            prefix[index + 1] = prefix[index] + occupancy[index]
        }
        let smoothed = occupancy.indices.map { index -> CGFloat in
            let lower = max(0, index - radius)
            let upper = min(occupancy.count, index + radius + 1)
            return (prefix[upper] - prefix[lower]) / CGFloat(upper - lower)
        }
        let nonzero = smoothed.filter { $0 > 0 }.sorted()
        guard let medianOccupancy = nonzero.isEmpty ? nil : nonzero[nonzero.count / 2] else {
            return nil
        }
        let lowThreshold = medianOccupancy * 0.2
        var lowRuns: [Range<Int>] = []
        var runStart: Int?
        for index in 0...smoothed.count {
            let isLow = index < smoothed.count && smoothed[index] <= lowThreshold
            if isLow, runStart == nil {
                runStart = index
            } else if !isLow, let start = runStart {
                if CGFloat(index - start) >= heightUnit {
                    lowRuns.append(start..<index)
                }
                runStart = nil
            }
        }

        let anchorX = anchorX - originX
        let leftRuns = lowRuns.filter {
            CGFloat($0.upperBound) < anchorX
                && CGFloat($0.upperBound) > input.bounds.width * 0.02
        }
        let rightRuns = lowRuns.filter {
            CGFloat($0.lowerBound) > anchorX
                && CGFloat($0.lowerBound) < input.bounds.width * 0.98
        }
        guard let leftRun = leftRuns.last, let rightRun = rightRuns.first else { return nil }

        let left = originX + CGFloat(leftRun.upperBound) - heightUnit * 1.3
        let right = originX + CGFloat(rightRun.lowerBound) + heightUnit * 2.1
        guard right > left,
              right - left >= input.bounds.width * 0.15,
              right - left <= input.bounds.width * 0.85 else {
            return nil
        }

        let selected = content.filter { left <= $0.rect.midX && $0.rect.midX <= right }
        guard selected.count >= 4 else { return nil }
        let textBounds = selected.reduce(CGRect.null) { $0.union($1.rect) }
        return ContentPanelGeometry(
            content: content,
            selected: selected,
            heightUnit: heightUnit,
            left: left,
            right: right,
            textBounds: textBounds
        )
    }

    /// 在多个面板中选择正文覆盖最充分、侧栏惩罚最小的主文章列。
    private func dominantArticlePanel(
        from input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox]
    ) -> CGRect? {
        let content = pageContentBoxes(from: boxes, bounds: input.bounds)
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let heightUnit = medianHeight(in: content.map(\.rect))
        guard heightUnit > 0 else { return nil }

        let headings = content.filter {
            $0.rect.height >= heightUnit * 1.3
                && $0.rect.midY >= input.bounds.midY
                && $0.rect.maxY <= input.bounds.maxY - input.bounds.height * 0.10
        }
        let panels = headings.compactMap { heading -> (ContentPanelGeometry, CGFloat)? in
            guard let geometry = contentPanelGeometry(
                anchorX: heading.rect.midX,
                input: input,
                boxes: boxes
            ) else {
                return nil
            }
            let width = geometry.right - geometry.left
            guard geometry.selected.count >= 12,
                  geometry.textBounds.height >= input.bounds.height * 0.45,
                  width >= input.bounds.width * 0.25,
                  width <= input.bounds.width * 0.75 else {
                return nil
            }
            let score = CGFloat(geometry.selected.count) * 10
                + geometry.textBounds.height / max(input.bounds.height, 1)
                - abs((geometry.left + geometry.right) / 2 - input.bounds.midX) / max(input.bounds.width, 1)
            return (geometry, score)
        }
        guard let geometry = panels.max(by: { $0.1 < $1.1 })?.0 else { return nil }
        return CGRect(
            x: geometry.left,
            y: input.bounds.minY,
            width: geometry.right - geometry.left,
            height: input.bounds.height
        )
    }

    /// 从预分组矩形生成面板候选，允许调用方控制最小行数和跨组连接策略。
    private func contentPanelCandidates(
        geometry: ContentPanelGeometry,
        input: AutoRegionPickInput,
        boxes: [AutoRegionTextBox],
        primary: AutoRegionPickResult?,
        prefersPrimary: Bool,
        seed: CGPoint
    ) -> [AutoRegionPickResult] {
        let selected = geometry.selected
        let heightUnit = geometry.heightUnit
        let left = geometry.left
        let right = min(input.bounds.maxX, geometry.right + heightUnit * 0.3)
        let textBounds = geometry.textBounds
        let documentLeft = max(
            left + heightUnit * 0.55,
            textBounds.minX - heightUnit * 0.45
        )
        let documentRightPadding = heightUnit * 1.7
        let estimatedDocumentRight = min(
            input.bounds.maxX,
            max(
                geometry.right - heightUnit * 1.6,
                textBounds.maxX + documentRightPadding
            )
        )
        let structuralRows = selected.filter {
            $0.rect.width >= max(heightUnit * 8, (estimatedDocumentRight - documentLeft) * 0.35)
        }
        let documentRight = min(
            input.bounds.maxX,
            structuralRows.map(\.rect.maxX).max().map {
                $0 + max(
                    heightUnit * 3.2,
                    horizontalPadding * 0.6,
                    (estimatedDocumentRight - documentLeft) * 0.04
                )
            } ?? estimatedDocumentRight
        )
        // 顶边避开孤立居中页头，避免文档候选吞进全局标题。
        let isolatedTop = boxes.filter {
            $0.rect.maxY >= input.bounds.maxY - input.bounds.height * 0.12
                && $0.rect.height >= heightUnit * 1.3
                && $0.rect.minX >= left + (right - left) * 0.12
        }.map(\.rect.minY).min()
        let compactTop = isolatedTop.map { min(textBounds.maxY + heightUnit * 0.35, $0 - heightUnit * 1.8) }
            ?? (textBounds.maxY + heightUnit * 0.8)
        let expandedTop = isolatedTop.map { min(textBounds.maxY + heightUnit * 0.7, $0 - heightUnit * 1.8) }
            ?? (textBounds.maxY + heightUnit * 2.0)
        let compactRect = CGRect(
            x: left,
            y: textBounds.minY - heightUnit * 0.8,
            width: right - left,
            height: compactTop - (textBounds.minY - heightUnit * 0.8)
        ).intersection(input.bounds)
        let expandedRect = CGRect(
            x: left,
            y: textBounds.minY - heightUnit * 2,
            width: right - left,
            height: expandedTop - (textBounds.minY - heightUnit * 2)
        ).intersection(input.bounds)
        let compactTopMargin = input.bounds.maxY - compactRect.maxY
        let compactBottomMargin = compactRect.minY - input.bounds.minY
        let prefersExpanded = compactTopMargin < input.bounds.height * 0.10
            || compactBottomMargin > input.bounds.height * 0.025
        let primaryHeightRatio = primary.map { $0.rect.height / max(expandedRect.height, 1) }
        var candidates = [
            AutoRegionPickResult(rect: compactRect, confidence: prefersExpanded ? 0.56 : 0.92),
            AutoRegionPickResult(
                rect: expandedRect,
                confidence: primaryHeightRatio.map { $0 >= 0.85 } == true ? 0.96 : (prefersExpanded ? 0.92 : 0.55)
            )
        ]
        let documentHeadings = boxes.filter {
            let top = input.bounds.maxY - $0.rect.maxY
            return $0.rect.midX >= documentLeft
                && $0.rect.midX <= documentRight
                && $0.rect.minX >= documentLeft - heightUnit * 0.5
                && top >= input.bounds.height * 0.005
                && top < input.bounds.maxY - seed.y
                && $0.rect.height >= heightUnit * 1.3
                && $0.rect.width >= (documentRight - documentLeft) * 0.1
        }
        if geometry.selected.count >= 12,
           textBounds.height >= input.bounds.height * 0.65,
           documentRight - documentLeft >= input.bounds.width * 0.20,
           documentRight - documentLeft <= input.bounds.width * 0.75,
           let largestHeadingHeight = documentHeadings.map(\.rect.height).max(),
           let largestHeading = documentHeadings.max(by: { $0.rect.height < $1.rect.height }) {
            let nearTopHeading = documentHeadings
                .filter {
                    $0.rect.height >= largestHeadingHeight * 0.75
                        && input.bounds.maxY - $0.rect.maxY <= input.bounds.height * 0.04
                }
                .max(by: { $0.rect.maxY < $1.rect.maxY })
            let heading = nearTopHeading ?? largestHeading
            let bodyStart = nearTopHeading.flatMap { title -> AutoRegionTextBox? in
                guard title.rect.minX - documentLeft >= (documentRight - documentLeft) * 0.1 else {
                    return nil
                }
                let titleBottom = input.bounds.maxY - title.rect.minY
                let rowsAfterTitle = selected.filter {
                    input.bounds.maxY - $0.rect.maxY > titleBottom
                        && $0.rect.midX >= documentLeft
                        && $0.rect.midX <= documentRight
                }
                guard let firstTop = rowsAfterTitle
                    .map({ input.bounds.maxY - $0.rect.maxY })
                    .min(),
                      firstTop - titleBottom >= heightUnit * 2 else {
                    return nil
                }
                return rowsAfterTitle
                    .filter { $0.rect.width >= (documentRight - documentLeft) * 0.3 }
                    .min {
                        input.bounds.maxY - $0.rect.maxY < input.bounds.maxY - $1.rect.maxY
                    }
            }
            let candidateRight = documentRight
            let topSource = bodyStart ?? heading
            let topPad = bodyStart == nil
                ? heightUnit * (heading.rect.height < heightUnit * 1.6 ? 5.7 : 0.6)
                : heightUnit * 0.05
            // 孤立页头（相对主列右偏）不计入文档顶。
            let top = bodyStart == nil
                ? min(input.bounds.maxY, topSource.rect.maxY + topPad)
                : min(input.bounds.maxY, topSource.rect.maxY + topPad)
            // 底部必须由内容推导，禁止无条件贴 window minY。
            let contentDerivedBottom = max(
                sparseTailBoundary(in: selected, heightUnit: heightUnit, bounds: input.bounds)
                    ?? (textBounds.minY - heightUnit * 1.2),
                textBounds.minY - heightUnit * 1.8
            )
            if top - contentDerivedBottom >= heightUnit * 2.5 {
                let rect = CGRect(
                    x: documentLeft,
                    y: contentDerivedBottom,
                    width: candidateRight - documentLeft,
                    height: top - contentDerivedBottom
                ).intersection(input.bounds)
                candidates.append(AutoRegionPickResult(rect: rect, confidence: 0.985))
            }
        }
        if let primaryHeightRatio {
            if primaryHeightRatio < 0.60 {
                candidates.append(AutoRegionPickResult(
                    rect: CGRect(
                        x: left,
                        y: textBounds.minY - heightUnit * 2,
                        width: right - left,
                        height: textBounds.height + heightUnit * 5.8
                    ).intersection(input.bounds),
                    confidence: 0.96
                ))
            } else if primaryHeightRatio < 0.85 {
                candidates.append(AutoRegionPickResult(
                    rect: CGRect(
                        x: left,
                        y: textBounds.minY - heightUnit * 2,
                        width: right - left,
                        height: textBounds.height + heightUnit * 2.8
                    ).intersection(input.bounds),
                    confidence: 0.96
                ))
            }
        }
        let headings = selected.filter {
            $0.rect.height >= heightUnit * 1.3
                && $0.rect.midY >= seed.y
                && $0.rect.minX <= left + (right - left) * 0.12
        }
        if let heading = headings.max(by: { $0.rect.midY < $1.rect.midY }) {
            let cueBottom = input.visualCues
                .filter(\.snapsToBounds)
                .filter {
                    $0.rect.width >= input.bounds.width * 0.90
                        && $0.rect.maxY >= input.bounds.maxY - input.bounds.height * 0.25
                        && $0.rect.maxY <= input.bounds.maxY - input.bounds.height * 0.05
                        && $0.rect.minY >= input.bounds.minY + input.bounds.height * 0.05
                        && $0.rect.minY <= input.bounds.minY + input.bounds.height * 0.25
                }
                .max(by: { $0.rect.area < $1.rect.area })
                .map { $0.rect.minY + heightUnit }
                ?? input.bounds.minY
            let contentBottom: CGFloat
            if let primary,
               primary.rect.height >= input.bounds.height * 0.75,
               primary.rect.minY >= input.bounds.minY + input.bounds.height * 0.08 {
                contentBottom = primary.rect.minY - heightUnit * 0.8
            } else {
                contentBottom = textBounds.minY - heightUnit * 1.5
            }
            let pageBottom = max(
                cueBottom,
                contentBottom,
                sparseTailBoundary(in: selected, heightUnit: heightUnit, bounds: input.bounds)
                    ?? (textBounds.minY - heightUnit * 1.2)
            )
            let top = min(input.bounds.maxY, heading.rect.maxY + heightUnit * 0.3)
            if top - pageBottom >= heightUnit * 2.5 {
                let confidence = pageBottom <= input.bounds.minY + input.bounds.height * 0.002
                    && top - pageBottom < expandedRect.height * 0.99
                    ? 0.91
                    : 0.97
                candidates.append(AutoRegionPickResult(
                    rect: CGRect(
                        x: left,
                        y: pageBottom,
                        width: right - left,
                        height: top - pageBottom
                    ).intersection(input.bounds),
                    confidence: confidence
                ))
            }
        }
        if let primary {
            let promotesFullHeightPrimary = headings.isEmpty
                && primary.rect.height >= input.bounds.height * 0.70
            candidates.append(AutoRegionPickResult(
                rect: CGRect(
                    x: left,
                    y: primary.rect.minY - heightUnit * 1.5,
                    width: right - left,
                    height: primary.rect.height + heightUnit * 4.5
                ).intersection(input.bounds),
                confidence: prefersPrimary ? 0.95 : (promotesFullHeightPrimary ? 0.94 : 0.57)
            ))
        }
        return candidates.filter {
            $0.rect.width >= input.bounds.width * 0.05 && $0.rect.height >= input.bounds.height * 0.04
        }
    }

    /// 在稀疏文本尾部寻找最后可靠下界，避免大段空白被误认为正文。
    private func sparseTailBoundary(
        in boxes: [AutoRegionTextBox],
        heightUnit: CGFloat,
        bounds: CGRect
    ) -> CGFloat? {
        let rows = boxes
            .filter {
                $0.rect.width >= heightUnit * 3
                    && $0.rect.height <= heightUnit * 2.4
            }
            .sorted { $0.rect.midY < $1.rect.midY }
        guard rows.count >= 2 else { return nil }
        if let first = rows.first,
           first.rect.minY >= bounds.minY + heightUnit * 3,
           first.rect.midY <= bounds.minY + bounds.height * 0.25 {
            return first.rect.maxY + heightUnit * 1.5
        }

        return zip(rows, rows.dropFirst())
            .filter {
                $1.rect.minY - $0.rect.maxY >= heightUnit * 3
                    && $1.rect.midY <= bounds.minY + bounds.height * 0.25
            }
            .max(by: {
                ($0.1.rect.minY - $0.0.rect.maxY) < ($1.1.rect.minY - $1.0.rect.maxY)
            })
            .map { $0.1.rect.maxY + heightUnit * 1.5 }
    }

    /// 返回点到矩形的最短轴向欧氏距离，点在矩形内时为零。
    private func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        if rect.contains(point) { return 0 }
        let dx = max(rect.minX - point.x, point.x - rect.maxX, 0)
        let dy = max(rect.minY - point.y, point.y - rect.maxY, 0)
        return hypot(dx, dy)
    }

    /// 为不符合帖子或文档结构的页面生成通用内容外接矩形。
    private func genericContentRect(
        from boxes: [AutoRegionTextBox],
        anchor: CGPoint,
        bounds: CGRect
    ) -> CGRect? {
        let horizontalBand = bounds.insetBy(dx: bounds.width * 0.12, dy: 0)
        let contentBoxes = pageContentBoxes(from: boxes, bounds: bounds)
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .filter { $0.rect.intersects(horizontalBand) }
        guard contentBoxes.count >= 4 else { return nil }

        let groups = verticalGroups(from: contentBoxes.map(\.rect))
        guard let selected = groups
            .map({ $0.reduce(CGRect.null) { $0.union($1) } })
            .filter({
                !$0.isNull
                    && $0.width >= bounds.width * 0.20
                    && $0.height >= bounds.height * 0.16
            })
            .max(by: { scoreGenericContentRect($0, bounds: bounds) < scoreGenericContentRect($1, bounds: bounds) }) else {
            return nil
        }

        let padding = max(horizontalPadding, medianHeight(in: contentBoxes.map(\.rect)) * 1.4)
        let left = max(bounds.minX, selected.minX - padding * 2)
        let right = min(bounds.maxX, selected.maxX + padding * 2)
        let bottom = max(bounds.minY, selected.minY - padding)
        let top = min(bounds.maxY, selected.maxY + padding)
        return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
    }

    /// 按面积、居中程度和纵横比例为通用内容候选排序。
    private func scoreGenericContentRect(_ rect: CGRect, bounds: CGRect) -> CGFloat {
        let usableWidth = min(rect.width, bounds.width * 0.78)
        return usableWidth * rect.height
    }

    /// 当作者行缺失时，以正文聚类和结构下界恢复一条孤立帖子候选。
    private func orphanPostRect(
        anchor: CGPoint,
        boxes: [AutoRegionTextBox],
        headers: [AutoRegionTextBox],
        column: CGRect,
        heightUnit: CGFloat,
        bounds: CGRect
    ) -> CGRect? {
        let nearby = boxes.filter {
            !headers.contains($0)
                && abs($0.rect.midY - anchor.y) <= heightUnit * 2
        }
        guard !nearby.isEmpty else { return nil }

        let top = min(bounds.maxY, nearby.map(\.rect.maxY).max()! + heightUnit * 2.4)
        let nextHeader = headers
            .filter { $0.rect.midY < anchor.y - heightUnit }
            .max { $0.rect.midY < $1.rect.midY }
        let bottom = nextHeader.map { max(bounds.minY, $0.rect.maxY + heightUnit * 0.7) }
            ?? max(bounds.minY, nearby.map(\.rect.minY).min()! - heightUnit * 1.2)
        let textLeft = nearby.map(\.rect.minX).min()!
        let left = max(column.minX, min(column.maxX - heightUnit * 5, textLeft - heightUnit * 3.5))

        guard top - bottom >= heightUnit * 2.5 else { return nil }
        return CGRect(x: left, y: bottom, width: column.maxX - left, height: top - bottom)
            .intersection(bounds)
    }

    /// 选择位于锚点上方且最近的帖子头，避免锚点落入下一条帖子。
    private func currentHeader(for anchor: CGPoint, in headers: [AutoRegionTextBox]) -> AutoRegionTextBox? {
        let above = headers.filter { $0.rect.midY >= anchor.y - verticalPadding }
        if let nearestAbove = above.min(by: { $0.rect.midY < $1.rect.midY }) {
            return nearestAbove
        }

        return headers.min { lhs, rhs in
            abs(lhs.rect.midY - anchor.y) < abs(rhs.rect.midY - anchor.y)
        }
    }

    /// 综合下一帖子头、互动行、媒体尾部和回复分隔线确定当前帖子底边。
    private func bottomBoundary(
        below currentHeader: AutoRegionTextBox,
        anchor: CGPoint,
        boxes: [AutoRegionTextBox],
        headers: [AutoRegionTextBox],
        heightUnit: CGFloat,
        bounds: CGRect,
        column: CGRect,
        visualCues: [AutoRegionVisualCue]
    ) -> CGFloat {
        // 下边界：下一帖头为下限；主体内容+媒体包络决定实际上沿（避免被配图空白误切）。
        let nextHeader = headers
            .filter { $0.rect.midY < currentHeader.rect.midY - heightUnit }
            .max { $0.rect.midY < $1.rect.midY }
        let headerFloor = nextHeader.map { max(bounds.minY, $0.rect.maxY + heightUnit * 0.7) } ?? bounds.minY

        let inRange: (CGRect) -> Bool = { rect in
            rect.midY < currentHeader.rect.midY - heightUnit * 0.15
                && rect.midY >= headerFloor - heightUnit * 2
                && rect.intersects(column.insetBy(dx: -horizontalPadding, dy: 0))
        }
        let textBottom = boxes.filter { inRange($0.rect) }.map(\.rect.minY).min()
        let mediaBottom = visualCues
            .filter { cue in
                guard inRange(cue.rect) else { return false }
                if cue.snapsToBounds, cue.rect.width > bounds.width * 0.85 { return false }
                return cue.rect.width >= column.width * 0.35 || cue.rect.height >= heightUnit * 4
            }
            .map(\.rect.minY)
            .min()
        // 操作行（同一水平多个短框）通常是主帖下沿；取帖头下第一条，避免落到回复区操作行。
        if let actionBottom = engagementRowMinY(
            below: currentHeader,
            floor: headerFloor,
            boxes: boxes,
            column: column,
            heightUnit: heightUnit,
            pickTopmost: true
        ) {
            let nextBelow = boxes
                .filter {
                    $0.rect.maxY <= actionBottom - heightUnit * 0.2
                        && $0.rect.midY >= headerFloor
                        && $0.rect.intersects(column.insetBy(dx: -horizontalPadding, dy: 0))
                }
                .map(\.rect.maxY)
                .max()
            let gapBelow = actionBottom - (nextBelow ?? headerFloor)
            // 下方紧邻其他内容时贴边；下方是大空白时多留一点底边。
            let pad = gapBelow >= heightUnit * 2.5 ? heightUnit * 2.15 : heightUnit * 0.55
            return max(headerFloor, actionBottom - pad)
        }

        if let contentBottom = [textBottom, mediaBottom].compactMap({ $0 }).min() {
            let gapCut = mediaFreeBlankCut(
                below: currentHeader,
                floor: headerFloor,
                boxes: boxes,
                column: column,
                heightUnit: heightUnit,
                visualCues: visualCues
            )
            let nextBelow = boxes
                .filter {
                    $0.rect.maxY <= contentBottom - heightUnit * 0.2
                        && $0.rect.midY >= headerFloor
                        && $0.rect.intersects(column.insetBy(dx: -horizontalPadding, dy: 0))
                }
                .map(\.rect.maxY)
                .max()
            let gapBelow = contentBottom - (nextBelow ?? headerFloor)
            // 下一帖头上方的大空白：向下一帖延伸，但不吞进下一帖文字。
            let pad: CGFloat
            if nextHeader != nil, mediaBottom == nil, gapBelow >= heightUnit * 4 {
                pad = min(gapBelow * 0.62, heightUnit * 8.5)
            } else {
                pad = gapBelow >= heightUnit * 2.5 ? heightUnit * 2.15 : heightUnit * 1.15
            }
            let bottom = max(headerFloor, contentBottom - pad)
            if let gapCut {
                return max(headerFloor, min(bottom, gapCut))
            }
            return bottom
        }

        if nextHeader != nil {
            return headerFloor
        }

        let lowest = boxes
            .filter { $0.rect.midY < currentHeader.rect.midY && $0.rect.midY <= anchor.y + heightUnit }
            .map(\.rect.minY)
            .min()
        return max(bounds.minY, (lowest ?? anchor.y) - heightUnit * 0.8)
    }

    /// 在正文下方识别横向密集的短文本互动行，并返回其下边界位置。
    private func engagementRowMinY(
        below currentHeader: AutoRegionTextBox,
        floor: CGFloat,
        boxes: [AutoRegionTextBox],
        column: CGRect,
        heightUnit: CGFloat,
        pickTopmost: Bool
    ) -> CGFloat? {
        let candidates = boxes.filter {
            $0.rect.midY < currentHeader.rect.midY - heightUnit * 2
                && $0.rect.midY >= floor
                && $0.rect.width <= max(heightUnit * 5.8, column.width * 0.17)
                && $0.rect.intersects(column.insetBy(dx: -horizontalPadding, dy: 0))
        }
        guard !candidates.isEmpty else { return nil }
        var rows: [(count: Int, minY: CGFloat, midY: CGFloat, width: CGFloat, minX: CGFloat, maxX: CGFloat)] = []
        for box in candidates.sorted(by: { $0.rect.midY > $1.rect.midY }) {
            if let index = rows.indices.last, abs(rows[index].midY - box.rect.midY) <= heightUnit * 0.85 {
                rows[index].count += 1
                rows[index].minY = min(rows[index].minY, box.rect.minY)
                rows[index].width += box.rect.width
                rows[index].minX = min(rows[index].minX, box.rect.minX)
                rows[index].maxX = max(rows[index].maxX, box.rect.maxX)
            } else {
                rows.append((1, box.rect.minY, box.rect.midY, box.rect.width, box.rect.minX, box.rect.maxX))
            }
        }
        // 社交卡片操作行常为 2–3 个短度量；详情页主帖互动栏通常 ≥3。
        let qualified = rows.filter {
            $0.count >= 2
                && $0.width >= column.width * 0.06
                && ($0.count >= 3 || $0.width >= column.width * 0.08)
                && ($0.count >= 3 || $0.maxX - $0.minX >= column.width * 0.30)
        }
        if pickTopmost {
            return qualified.max(by: { $0.midY < $1.midY })?.minY
        }
        return qualified.min(by: { $0.midY < $1.midY })?.minY
    }

    /// 无媒体线索时利用正文后的稳定空白切断候选，避免延伸到下一内容块。
    private func mediaFreeBlankCut(
        below currentHeader: AutoRegionTextBox,
        floor: CGFloat,
        boxes: [AutoRegionTextBox],
        column: CGRect,
        heightUnit: CGFloat,
        visualCues: [AutoRegionVisualCue]
    ) -> CGFloat? {
        let rows = boxes
            .filter {
                $0.rect.midY < currentHeader.rect.midY - heightUnit * 0.2
                    && $0.rect.midY >= floor - heightUnit
                    && $0.rect.intersects(column.insetBy(dx: -horizontalPadding, dy: 0))
            }
            .sorted { $0.rect.midY > $1.rect.midY }
        guard rows.count >= 2 else { return nil }

        var best: (cut: CGFloat, gap: CGFloat)?
        for index in 0..<(rows.count - 1) {
            let upper = rows[index]
            let lower = rows[index + 1]
            let gap = upper.rect.minY - lower.rect.maxY
            guard gap >= heightUnit * 3.2 else { continue }
            let gapRect = CGRect(
                x: column.minX,
                y: lower.rect.maxY,
                width: column.width,
                height: gap
            )
            let mediaFill = visualCues.contains { cue in
                let overlap = cue.rect.intersection(gapRect)
                guard !overlap.isNull else { return false }
                if cue.snapsToBounds, cue.rect.width > column.width * 1.2 { return false }
                // 忽略贯穿整列的细长 saliency，避免把短帖下方空白当成媒体。
                if !cue.snapsToBounds, cue.rect.height > column.height * 0.50 { return false }
                return overlap.area >= gapRect.area * 0.18
            }
            if mediaFill { continue }
            // 取最靠下的无媒体大间隙（回复区分隔），而非配图上方间隙。
            if best == nil || upper.rect.minY < best!.cut {
                best = (upper.rect.minY - heightUnit * 1.05, gap)
            }
        }
        return best?.cut
    }

    /// 几何帖头：列内偏左的较短行，下方紧邻更宽正文，上方有分隔空隙。
    private func geometricPostHeaders(
        in boxes: [AutoRegionTextBox],
        column: CGRect,
        bounds: CGRect
    ) -> [AutoRegionTextBox] {
        let heightUnit = medianHeight(in: boxes.map(\.rect))
        guard heightUnit > 0 else { return [] }
        let columnInset = column.insetBy(dx: -horizontalPadding, dy: 0)
        let inColumn = boxes.filter {
            $0.rect.intersects(columnInset)
                && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        // 注意：filter 不读 text 语义，只排除空串，保持 OCR 字面无关。
        let structural = inColumn
        let candidates = structural.filter { box in
            guard box.rect.height <= heightUnit * 1.7 else { return false }
            // 短显示名（如 Tibo）在 median 偏大时仍须可识别。
            guard box.rect.width >= heightUnit * 2.15 else { return false }
            guard box.rect.width <= max(column.width * 0.55, heightUnit * 14) else { return false }
            guard box.rect.minX <= column.minX + column.width * 0.28 else { return false }
            // 回复输入/相关提示不得当作帖头。
            if isStructuralReplySeparatorText(box.text) { return false }
            let lower = box.text.lowercased()
            if box.text.contains("翻译") || box.text.contains("译") || lower.contains("translate") {
                return false
            }
            // 要求下方出现同列、更宽/更右的正文行，避免侧栏短行借主列正文当 body。
            // 社交帖正文常只比 handle 行略宽（~1.1–1.3×），不能要求 1.55×。
            let hasWideBodyBelow = structural.contains { body in
                let widerThanHeader = body.rect.width >= box.rect.width * 1.12
                    || body.rect.maxX >= box.rect.maxX + heightUnit * 1.5
                let wideEnough = body.rect.width >= max(heightUnit * 7.5, column.width * 0.22)
                // 正文起点落在帖头左缘附近（允许头像列/缩进），但不能跨到远处主列。
                let sameBand = body.rect.minX >= box.rect.minX - heightUnit * 3.2
                    && body.rect.minX <= box.rect.minX + max(box.rect.width * 1.9, heightUnit * 9)
                return widerThanHeader
                    && wideEnough
                    && sameBand
                    && body.rect.maxY <= box.rect.minY + heightUnit * 0.5
                    && box.rect.minY - body.rect.maxY <= heightUnit * 6.5
                    && body.rect.minX >= column.minX - horizontalPadding * 2
            }
            guard hasWideBodyBelow else { return false }
            // 短标签 + 下方已是很宽的长文主列：文档元信息/赞同条。
            // 社交 @handle 下方首行通常只是中等宽度，不应被误杀。
            let wideBodyLinesBelow = structural.filter { body in
                body.rect.width >= max(heightUnit * 7.5, column.width * 0.22)
                    && body.rect.minX >= box.rect.minX - heightUnit * 3.2
                    && body.rect.minX <= box.rect.minX + max(box.rect.width * 1.9, heightUnit * 9)
                    && body.rect.maxY <= box.rect.minY + heightUnit * 0.5
                    && box.rect.minY - body.rect.maxY <= bounds.height * 0.55
            }.count
            let hasVeryWideArticleBody = structural.contains { body in
                body.rect.width >= max(box.rect.width * 3.0, column.width * 0.45)
                    && body.rect.minX >= box.rect.minX - heightUnit * 3.2
                    && body.rect.minX <= box.rect.minX + max(box.rect.width * 1.9, heightUnit * 9)
                    && body.rect.maxY <= box.rect.minY + heightUnit * 0.5
                    && box.rect.minY - body.rect.maxY <= heightUnit * 6.5
            }
            if wideBodyLinesBelow >= 6,
               box.rect.width <= column.width * 0.20,
               hasVeryWideArticleBody {
                return false
            }
            let nearestAbove = structural
                .filter { $0.rect.midY > box.rect.maxY + heightUnit * 0.15 }
                .filter {
                    abs($0.rect.midX - box.rect.midX) <= max(column.width * 0.35, box.rect.width * 2.5)
                }
                .min(by: { $0.rect.minY < $1.rect.minY })
            let gapAbove = nearestAbove.map { $0.rect.minY - box.rect.maxY } ?? CGFloat.greatestFiniteMagnitude
            // 段中折行：上方更宽且紧贴 → 不是新帖头。
            if let above = nearestAbove,
               above.rect.width >= box.rect.width * 1.15,
               gapAbove <= heightUnit * 2.0 {
                return false
            }
            let nearColumnTop = box.rect.maxY >= bounds.maxY - bounds.height * 0.28
            // 页头短标签不当作主体帖头。
            if box.rect.maxY >= bounds.maxY - bounds.height * 0.12,
               box.rect.width <= column.width * 0.25 {
                return false
            }
            if box.rect.maxY >= bounds.maxY - bounds.height * 0.14 {
                return false
            }
            // 列表项：上下都是相近宽度的短行。
            let shortNeighbor: (AutoRegionTextBox) -> Bool = {
                $0.rect.width <= box.rect.width * 1.3
                    && $0.rect.width >= box.rect.width * 0.55
            }
            let shortAbove = nearestAbove.map { shortNeighbor($0) && gapAbove <= heightUnit * 2.4 } ?? false
            let shortBelow = structural.contains {
                shortNeighbor($0)
                    && $0.rect.maxY <= box.rect.minY + heightUnit * 0.3
                    && box.rect.minY - $0.rect.maxY <= heightUnit * 2.4
                    && abs($0.rect.midX - box.rect.midX) <= max(column.width * 0.2, box.rect.width)
            }
            if shortAbove && shortBelow { return false }

            let pairedShortAbove: Bool = {
                guard let above = nearestAbove,
                      above.rect.width <= max(column.width * 0.42, heightUnit * 11),
                      above.rect.minX <= column.minX + column.width * 0.28,
                      gapAbove <= heightUnit * 2.0 else { return false }
                let aboveAbove = structural
                    .filter { $0.rect.midY > above.rect.maxY + heightUnit * 0.15 }
                    .min(by: { $0.rect.minY < $1.rect.minY })
                let gap2 = aboveAbove.map { $0.rect.minY - above.rect.maxY } ?? CGFloat.greatestFiniteMagnitude
                return gap2 >= heightUnit * 1.3 || above.rect.maxY >= bounds.maxY - bounds.height * 0.28
            }()
            // 中下部默认不启帖头；信息流中强垂直分隔下的下一帖仍可识别。
            let inLowerHalf = box.rect.midY < bounds.minY + bounds.height * 0.55
            if inLowerHalf, !nearColumnTop, gapAbove < heightUnit * 3.5 {
                return false
            }
            return gapAbove >= heightUnit * 1.6 || nearColumnTop || pairedShortAbove
        }
        var headers: [AutoRegionTextBox] = []
        for box in candidates.sorted(by: { $0.rect.midY > $1.rect.midY }) {
            if headers.contains(where: { abs($0.rect.midY - box.rect.midY) <= heightUnit * 1.1 }) {
                continue
            }
            headers.append(box)
        }
        return headers
    }

    // Legacy literal helpers — intentionally unused on the final-candidate path.
    /// 通过作者行的几何和时间/账号结构识别帖子头，而非绑定具体平台文案。
    private func isPostHeader(_ box: AutoRegionTextBox) -> Bool {
        let compact = normalized(box.text)
        guard compact.contains("@"), compact.count <= 80 else { return false }
        guard !compact.contains("赞"), !compact.contains("评论"), !compact.contains("評論") else { return false }
        guard let at = box.text.firstIndex(of: "@") else { return false }
        let hasAccountBoundary = at == box.text.startIndex || box.text[..<at].last?.isWhitespace == true
        return (hasAccountBoundary || containsInlineTime(box.text))
            && !compact.lowercased().contains("http")
            && !compact.contains("/")
    }

    /// 判断文本框是否可作为帖子下方回复或互动区域的结构标记。
    private func isLowerBoundaryMarker(_ box: AutoRegionTextBox) -> Bool {
        false
    }

    /// 根据作者行高度给帖子顶部保留头像/容器空间，同时限制异常 OCR 高度的影响。
    private func topPadding(for header: AutoRegionTextBox, heightUnit: CGFloat) -> CGFloat {
        _ = header
        return max(verticalPadding, heightUnit * 0.9)
    }

    /// 结合作者行、正文列和容器线索估计卡片左边界，避免只贴合文字。
    private func leftEdge(
        for header: AutoRegionTextBox,
        boxes: [AutoRegionTextBox],
        top: CGFloat,
        bottom: CGFloat,
        column: CGRect,
        heightUnit: CGFloat
    ) -> CGFloat {
        // 短偏左头：向左扩到头像列，但不要吃满整列 gutter。
        if header.rect.width <= column.width * 0.5 {
            let avatarLeft = header.rect.minX - heightUnit * 2.9
            return max(column.minX, min(column.maxX - heightUnit * 5, avatarLeft))
        }
        let regionMinX = boxes
            .filter { $0.rect.maxY <= top && $0.rect.minY >= bottom }
            .map(\.rect.minX)
            .min()
        guard let regionMinX else { return column.minX }
        return max(column.minX, min(column.maxX - heightUnit * 5, regionMinX - heightUnit * 1.1))
    }

    /// 识别作者行内常见的相对时间或日期结构，辅助区分普通正文。
    private func containsInlineTime(_ text: String) -> Bool {
        let compact = normalized(text)
        let hasNumericUnit = ["分钟", "小时", "秒", "天"].contains { unit in
            guard let range = compact.range(of: unit), range.lowerBound > compact.startIndex else {
                return false
            }
            return compact[compact.index(before: range.lowerBound)].isNumber
        }
        return hasNumericUnit
            || compact.contains("·")
            || compact.contains("•")
            || compact.contains("．")
    }

    /// 去除空白并统一大小写，供结构词匹配使用而不改变原始 OCR 文本。
    private func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 使用中位行高作为布局尺度，降低标题或小标签异常高度的影响。
    private func medianHeight(in boxes: [CGRect]) -> CGFloat {
        let heights = boxes.map(\.height).sorted()
        guard !heights.isEmpty else { return 0 }
        return heights[heights.count / 2]
    }

    /// 按垂直间距把矩形分成内容组，允许组内行间距但断开明显的页面区块。
    private func verticalGroups(from boxes: [CGRect]) -> [[CGRect]] {
        let sorted = boxes.sorted {
            if $0.maxY == $1.maxY { return $0.minX < $1.minX }
            return $0.maxY > $1.maxY
        }
        guard let first = sorted.first else { return [] }

        var groups: [[CGRect]] = [[first]]
        var currentUnion = first

        for box in sorted.dropFirst() {
            let gap = currentUnion.minY - box.maxY
            let threshold = currentUnion.height * 0.9

            if gap > threshold {
                groups.append([box])
                currentUnion = box
            } else {
                groups[groups.count - 1].append(box)
                currentUnion = currentUnion.union(box)
            }
        }

        return groups
    }

    /// 将一组内容矩形扩展成带合理内边距的卡片，并夹到页面边界。
    private func cardRect(
        entries: [(group: [CGRect], rect: CGRect)],
        selectedIndex: Int,
        column: CGRect,
        bounds: CGRect
    ) -> CGRect {
        let selected = entries[selectedIndex].rect
        let previous = selectedIndex > 0 ? entries[selectedIndex - 1].rect : nil
        let next = selectedIndex + 1 < entries.count ? entries[selectedIndex + 1].rect : nil

        let topLimit = previous.map { min(selected.maxY + verticalPadding, (selected.maxY + $0.minY) / 2) }
            ?? selected.maxY + verticalPadding
        let bottomLimit = next.map { min(selected.minY - verticalPadding, (selected.minY + $0.maxY) / 2) }
            ?? selected.minY - verticalPadding
        let top = min(bounds.maxY, max(topLimit, selected.maxY))
        let bottom = max(bounds.minY, min(bottomLimit, selected.minY))

        return CGRect(x: column.minX, y: bottom, width: column.width, height: top - bottom)
    }

    /// 返回最接近锚点或与锚点同组的垂直分组索引。
    private func groupIndex(
        containingOrAbove anchor: CGPoint,
        entries: [(group: [CGRect], rect: CGRect)]
    ) -> Int? {
        if let containing = entries.firstIndex(where: { $0.rect.insetBy(dx: -horizontalPadding, dy: -verticalPadding).contains(anchor) }) {
            return containing
        }

        return entries.indices
            .filter { entries[$0].rect.minY >= anchor.y }
            .min { entries[$0].rect.minY < entries[$1].rect.minY }
    }
}

private extension CGRect {
    var area: CGFloat {
        isNull ? 0 : width * height
    }
}
