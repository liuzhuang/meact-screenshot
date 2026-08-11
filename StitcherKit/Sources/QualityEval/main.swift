import AppKit
import Darwin
import Foundation
import StitcherKit

/// 评测入口的输入错误与硬门禁失败；validation 失败会明确标记数据集已曝光，避免继续冒充盲测集。
private enum EvalError: LocalizedError {
    case usage
    case invalidSplit(String)
    case invalidDataset(String)
    case outputInsideDataset
    case blindGateFailed
    case missingFile(String)
    case invalidImage(String)

    var errorDescription: String? {
        switch self {
        case .usage:
            return Self.usageText
        case .invalidSplit(let split):
            return "split 必须是 tuning 或 validation，当前为：\(split)"
        case .invalidDataset(let message):
            return "数据集无效：\(message)"
        case .outputInsideDataset:
            return "产物目录不能位于数据集目录内"
        case .blindGateFailed:
            return "生产盲测硬门禁未通过；该数据集现已曝光，后续只能转为调优集"
        case .missingFile(let path):
            return "缺少文件：\(path)"
        case .invalidImage(let path):
            return "无法读取图片：\(path)"
        }
    }

    static let usageText = """
        用法:
          quality-eval auto-region <dataset-root> <tuning|validation> <artifact-dir> [--blind]
          quality-eval scroll-offset <dataset-root> <tuning|validation> <artifact-dir> [--blind]
        """
}

private struct PixelRect: Codable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

private struct AutoCase: Decodable {
    let id: String
    let split: String
    let category: String?
    let expectedRects: [PixelRect]
    let backingScaleFactor: Double?
    let usesLegacyProductScale: Bool
    let hasForbiddenAnchor: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case split
        case category
        case expectedRects
        case expectedRect
        case backingScaleFactor
        case productScale
        case anchor
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        split = try container.decode(String.self, forKey: .split)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        hasForbiddenAnchor = container.contains(.anchor)
        if let rects = try container.decodeIfPresent([PixelRect].self, forKey: .expectedRects) {
            expectedRects = rects
        } else if let single = try container.decodeIfPresent(PixelRect.self, forKey: .expectedRect) {
            expectedRects = [single]
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .expectedRects,
                in: container,
                debugDescription: "缺少 expectedRects"
            )
        }
        if let nativeScale = try container.decodeIfPresent(Double.self, forKey: .backingScaleFactor) {
            backingScaleFactor = nativeScale
            usesLegacyProductScale = false
        } else {
            backingScaleFactor = try container.decodeIfPresent(Double.self, forKey: .productScale)
            usesLegacyProductScale = backingScaleFactor != nil
        }
    }
}

private struct AutoNegativeCase: Decodable {
    let id: String
    let split: String
    let category: String?
    let expectedRects: [PixelRect]
    let backingScaleFactor: Double?
    let hasForbiddenAnchor: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case split
        case category
        case expectedRects
        case backingScaleFactor
        case productScale
        case anchor
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        split = try container.decode(String.self, forKey: .split)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        hasForbiddenAnchor = container.contains(.anchor)
        expectedRects = try container.decodeIfPresent([PixelRect].self, forKey: .expectedRects) ?? []
        if let nativeScale = try container.decodeIfPresent(Double.self, forKey: .backingScaleFactor) {
            backingScaleFactor = nativeScale
        } else {
            backingScaleFactor = try container.decodeIfPresent(Double.self, forKey: .productScale)
        }
    }
}

private struct ScrollCase: Decodable {
    let id: String
    let split: String
    let backingScaleFactor: Double?
    let usesLegacyProductScale: Bool
    let frameSize: ImageSize
    let truthSize: ImageSize
    let frameOffsets: [Double]
    let physicalOffsets: [Double]?

    private enum CodingKeys: String, CodingKey {
        case id
        case split
        case backingScaleFactor
        case productScale
        case frameSize
        case truthSize
        case frameOffsets
        case physicalOffsets
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        split = try container.decode(String.self, forKey: .split)
        frameSize = try container.decode(ImageSize.self, forKey: .frameSize)
        truthSize = try container.decode(ImageSize.self, forKey: .truthSize)
        frameOffsets = try container.decode([Double].self, forKey: .frameOffsets)
        physicalOffsets = try container.decodeIfPresent([Double].self, forKey: .physicalOffsets)
        if let nativeScale = try container.decodeIfPresent(Double.self, forKey: .backingScaleFactor) {
            backingScaleFactor = nativeScale
            usesLegacyProductScale = false
        } else {
            backingScaleFactor = try container.decodeIfPresent(Double.self, forKey: .productScale)
            usesLegacyProductScale = backingScaleFactor != nil
        }
    }
}

private struct ImageSize: Decodable {
    let width: Int
    let height: Int
}

private struct Manifest: Decodable {
    let defaultBackingScaleFactor: Double
    let autoRegion: [AutoCase]
    let autoRegionNegative: [AutoNegativeCase]
    let mainDisplayAutoRegion: [AutoCase]
    let scrollCapture: [ScrollCase]
    let mainDisplayScrollCapture: [ScrollCase]

    private enum CodingKeys: String, CodingKey {
        case defaultBackingScaleFactor
        case logicalScale
        case autoRegion
        case autoRegionNegative
        case mainDisplayAutoRegion
        case scrollCapture
        case mainDisplayScrollCapture
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        defaultBackingScaleFactor = try container.decodeIfPresent(
            Double.self,
            forKey: .defaultBackingScaleFactor
        ) ?? container.decode(Double.self, forKey: .logicalScale)
        autoRegion = try container.decodeIfPresent([AutoCase].self, forKey: .autoRegion) ?? []
        autoRegionNegative = try container.decodeIfPresent([AutoNegativeCase].self, forKey: .autoRegionNegative) ?? []
        mainDisplayAutoRegion = try container.decodeIfPresent([AutoCase].self, forKey: .mainDisplayAutoRegion) ?? []
        scrollCapture = try container.decodeIfPresent([ScrollCase].self, forKey: .scrollCapture) ?? []
        mainDisplayScrollCapture = try container.decodeIfPresent([ScrollCase].self, forKey: .mainDisplayScrollCapture) ?? []
    }
}

private struct AutoResult: Codable {
    let id: String
    let scale: Double
    let category: String?
    let expected: String
    let passed: Bool
    let candidateCount: Int
    let top1IoU: Double?
    let topMatched: Bool?
    let maxEdgeError: Double?
    let top1Rect: PixelRect?
    let candidateRects: [PixelRect]
    let candidateConfidences: [Double]
    let durationMilliseconds: Int
    let error: String?
}

private struct SeamResult: Codable {
    let index: Int
    let expectedOffset: Double
    let actualOffset: Double?
    let error: Double?
    let passed: Bool
}

private struct ScrollResult: Codable {
    let id: String
    let scale: Double
    let passed: Bool
    let frameCount: Int
    let predictedHeight: Double?
    let expectedHeight: Int
    let seams: [SeamResult]
    let durationMilliseconds: Int
    let error: String?
}

private struct AutoSummary: Codable {
    let positiveCount: Int
    let topMatched: Int
    let topHitRate: Double
    let top1Passed: Int
    let top1Accuracy: Double
    let negativeCount: Int
    let falsePositiveCount: Int
    let falsePositiveRate: Double
    let scalePass: [String: Bool]
    let hardGatePassed: Bool
}

private struct ScrollSummary: Codable {
    let caseCount: Int
    let passedCases: Int
    let readableResultRate: Double
    let seamCount: Int
    let correctSeams: Int
    let seamCorrectness: Double
    let scalePass: [String: Bool]
    let hardGatePassed: Bool
}

private struct AutoCaseResults: Codable {
    let split: String
    let capability: String
    let autoRegion: [AutoResult]
}

private struct ScrollCaseResults: Codable {
    let split: String
    let capability: String
    let scrollCapture: [ScrollResult]
}

private struct AutoOnlySummary: Codable {
    let generatedAt: Date
    let split: String
    let capability: String
    let autoRegion: AutoSummary
    let hardGatePassed: Bool
}

private struct ScrollOnlySummary: Codable {
    let generatedAt: Date
    let split: String
    let capability: String
    let scrollCapture: ScrollSummary
    let hardGatePassed: Bool
}

/// 同时加载 AppKit 与 CoreGraphics 表示，避免评测各阶段重复解码同一图片。
private func loadImage(at url: URL) throws -> (NSImage, CGImage) {
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw EvalError.missingFile(url.path)
    }
    guard let image = NSImage(contentsOf: url),
          let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        throw EvalError.invalidImage(url.path)
    }
    return (image, cgImage)
}

/// 将图片左上原点的物理像素真值转换为 Picker 使用的左下原点逻辑点矩形。
private func logicalRect(from pixelRect: PixelRect, imageHeight: Int, scale: Double) -> CGRect {
    let factor = CGFloat(scale)
    return CGRect(
        x: pixelRect.x / factor,
        y: (Double(imageHeight) - pixelRect.y - pixelRect.height) / factor,
        width: pixelRect.width / factor,
        height: pixelRect.height / factor
    )
}

/// 将 Picker 逻辑点结果转回图片左上原点物理像素，供产物和误差报告使用。
private func pixelRect(from logicalRect: CGRect, logicalHeight: CGFloat, scale: Double) -> PixelRect {
    let factor = CGFloat(scale)
    return PixelRect(
        x: Double(logicalRect.minX * factor),
        y: Double((logicalHeight - logicalRect.maxY) * factor),
        width: Double(logicalRect.width * factor),
        height: Double(logicalRect.height * factor)
    )
}

/// 解析自动拾取正样本目录，同时兼容 manifest 中显式相对路径和按 ID 组织的目录。
private func autoCaseDirectory(root: URL, entry: AutoCase) -> URL {
    var directory = root.appendingPathComponent(entry.split, isDirectory: true)
    if let scale = entry.backingScaleFactor {
        directory.appendPathComponent("main-display/\(scaleLabel(scale))", isDirectory: true)
    }
    return directory.appendingPathComponent("auto-region/\(entry.id)", isDirectory: true)
}

/// 解析自动拾取负样本目录，不允许越出数据集根目录的调用约定。
private func negativeCaseDirectory(root: URL, entry: AutoNegativeCase) -> URL {
    var directory = root.appendingPathComponent(entry.split, isDirectory: true)
    if let scale = entry.backingScaleFactor {
        directory.appendPathComponent("main-display/\(scaleLabel(scale))", isDirectory: true)
    }
    return directory.appendingPathComponent("auto-region/\(entry.id)", isDirectory: true)
}

/// 解析长截屏接缝样本目录，支持 manifest 的显式目录字段。
private func scrollCaseDirectory(root: URL, entry: ScrollCase) -> URL {
    var directory = root.appendingPathComponent(entry.split, isDirectory: true)
    if let scale = entry.backingScaleFactor {
        directory.appendPathComponent("main-display/\(scaleLabel(scale))", isDirectory: true)
    }
    return directory.appendingPathComponent("scroll-capture/\(entry.id)", isDirectory: true)
}

/// 对单个正样本运行生产 Engine，以 Top-1 四边误差判断可用区域命中并记录 IoU 诊断。
private func evaluateAuto(root: URL, entry: AutoCase, defaultScale: Double) -> AutoResult {
    let started = Date()
    let scale = entry.backingScaleFactor ?? defaultScale
    do {
        if entry.hasForbiddenAnchor {
            throw EvalError.invalidDataset("\(entry.id) 不得包含 anchor；请使用 expectedRects")
        }
        guard scale > 0 else {
            throw EvalError.invalidDataset("\(entry.id) 的 backingScaleFactor 必须大于 0")
        }
        guard !entry.expectedRects.isEmpty else {
            throw EvalError.invalidDataset("\(entry.id) 正例 expectedRects 不能为空")
        }
        let directory = autoCaseDirectory(root: root, entry: entry)
        let (_, source) = try loadImage(at: directory.appendingPathComponent("source.png"))
        let targetSize = CGSize(
            width: CGFloat(source.width) / CGFloat(scale),
            height: CGFloat(source.height) / CGFloat(scale)
        )
        let expectedLogical = entry.expectedRects.map {
            logicalRect(from: $0, imageHeight: source.height, scale: scale)
        }
        let candidates = try AutoRegionEngine.candidates(
            cgImage: source,
            targetSize: targetSize,
            limit: AutoRegionEngine.defaultLimit
        )
        let matchPairs: [(iou: Double, edge: CGFloat, matched: Bool)] = candidates.map { candidate in
            let best = expectedLogical.map { expected -> (Double, CGFloat, Bool) in
                let iou = CaptureQualityMetrics.intersectionOverUnion(candidate.rect, expected)
                let edge = CaptureQualityMetrics.maxEdgeError(candidate.rect, expected: expected)
                let matched = CaptureQualityMetrics.matchesUsableRegion(
                    candidate.rect,
                    expected: expected,
                    edgeTolerance: 8
                )
                return (iou, edge, matched)
            }.max { lhs, rhs in
                if lhs.2 != rhs.2 { return !lhs.2 && rhs.2 }
                return lhs.0 < rhs.0
            } ?? (0, .greatestFiniteMagnitude, false)
            return (best.0, best.1, best.2)
        }
        let topMatched = matchPairs.contains(where: \.matched)
        let top1IoU = matchPairs.first?.iou
        let top1Edge = matchPairs.first.map { Double($0.edge) }
        return AutoResult(
            id: entry.id,
            scale: scale,
            category: entry.category,
            expected: "region",
            passed: topMatched,
            candidateCount: candidates.count,
            top1IoU: top1IoU,
            topMatched: topMatched,
            maxEdgeError: top1Edge,
            top1Rect: candidates.first.map {
                pixelRect(from: $0.rect, logicalHeight: targetSize.height, scale: scale)
            },
            candidateRects: candidates.map {
                pixelRect(from: $0.rect, logicalHeight: targetSize.height, scale: scale)
            },
            candidateConfidences: candidates.map(\.confidence),
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1_000),
            error: nil
        )
    } catch {
        return AutoResult(
            id: entry.id,
            scale: scale,
            category: entry.category,
            expected: "region",
            passed: false,
            candidateCount: 0,
            top1IoU: nil,
            topMatched: false,
            maxEdgeError: nil,
            top1Rect: nil,
            candidateRects: [],
            candidateConfidences: [],
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1_000),
            error: error.localizedDescription
        )
    }
}

/// 对负样本确认生产 Engine 不返回候选，任何候选都计为假阳性。
private func evaluateNegative(root: URL, entry: AutoNegativeCase, scale: Double) -> AutoResult {
    let started = Date()
    do {
        if entry.hasForbiddenAnchor {
            throw EvalError.invalidDataset("\(entry.id) 不得包含 anchor；负例使用空 expectedRects")
        }
        guard scale > 0 else {
            throw EvalError.invalidDataset("\(entry.id) 的 backingScaleFactor 必须大于 0")
        }
        guard entry.expectedRects.isEmpty else {
            throw EvalError.invalidDataset("\(entry.id) 负例 expectedRects 必须为空")
        }
        let directory = negativeCaseDirectory(root: root, entry: entry)
        let (_, source) = try loadImage(at: directory.appendingPathComponent("source.png"))
        let targetSize = CGSize(
            width: CGFloat(source.width) / CGFloat(scale),
            height: CGFloat(source.height) / CGFloat(scale)
        )
        let candidates = try AutoRegionEngine.candidates(
            cgImage: source,
            targetSize: targetSize,
            limit: AutoRegionEngine.defaultLimit
        )
        return AutoResult(
            id: entry.id,
            scale: scale,
            category: entry.category ?? "negative",
            expected: "no-region",
            passed: candidates.isEmpty,
            candidateCount: candidates.count,
            top1IoU: nil,
            topMatched: nil,
            maxEdgeError: nil,
            top1Rect: candidates.first.map {
                pixelRect(from: $0.rect, logicalHeight: targetSize.height, scale: scale)
            },
            candidateRects: candidates.map {
                pixelRect(from: $0.rect, logicalHeight: targetSize.height, scale: scale)
            },
            candidateConfidences: candidates.map(\.confidence),
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1_000),
            error: nil
        )
    } catch {
        return AutoResult(
            id: entry.id,
            scale: scale,
            category: entry.category ?? "negative",
            expected: "no-region",
            passed: false,
            candidateCount: 0,
            top1IoU: nil,
            topMatched: nil,
            maxEdgeError: nil,
            top1Rect: nil,
            candidateRects: [],
            candidateConfidences: [],
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1_000),
            error: error.localizedDescription
        )
    }
}

/// 回放单个长截屏 case，逐接缝比较已解析位移与真值，并核对最终像素高度。
private func evaluateScroll(root: URL, entry: ScrollCase, defaultScale: Double) -> ScrollResult {
    let started = Date()
    let scale = entry.backingScaleFactor ?? defaultScale
    do {
        let directory = scrollCaseDirectory(root: root, entry: entry)
        let frameDirectory = directory.appendingPathComponent("frames", isDirectory: true)
        let frameURLs = try FileManager.default.contentsOfDirectory(
            at: frameDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension.lowercased() == "png" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard frameURLs.count == entry.frameOffsets.count, frameURLs.count >= 2 else {
            throw EvalError.invalidDataset("\(entry.id) 帧数与 frameOffsets 不一致")
        }
        if let physicalOffsets = entry.physicalOffsets,
           physicalOffsets.count != frameURLs.count || physicalOffsets.first != 0 {
            throw EvalError.invalidDataset("\(entry.id) 的 physicalOffsets 必须与帧数一致且首项为 0")
        }

        let frames = try frameURLs.map { try loadImage(at: $0).0 }
        var seams: [SeamResult] = []
        var predictedHeight = Double(entry.frameSize.height)
        var previousPredictedOffset = 0.0
        let stitcher = ImageStitcher()
        for index in 1..<frames.count {
            let expected = entry.frameOffsets[index] - entry.frameOffsets[index - 1]
            let actual = stitcher.estimateRelativeOffset(
                currentImage: frames[index],
                previousImage: frames[index - 1],
                physicalOffset: entry.physicalOffsets?[index] ?? 0,
                sequencePrior: previousPredictedOffset > 0 ? previousPredictedOffset : nil,
                useVision: true,
                applySuddenDropProtection: false
            )
            let difference = actual.map { abs($0 - expected) }
            let passed = actual.map { CaptureQualityMetrics.isSeamCorrect(actual: $0, expected: expected) } ?? false
            if let actual {
                predictedHeight += actual
                previousPredictedOffset = actual
            }
            seams.append(
                SeamResult(
                    index: index,
                    expectedOffset: expected,
                    actualOffset: actual,
                    error: difference,
                    passed: passed
                )
            )
        }
        let heightMatches = abs(predictedHeight - Double(entry.truthSize.height)) <= 1
        return ScrollResult(
            id: entry.id,
            scale: scale,
            passed: seams.allSatisfy(\.passed) && heightMatches,
            frameCount: frames.count,
            predictedHeight: predictedHeight,
            expectedHeight: entry.truthSize.height,
            seams: seams,
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1_000),
            error: heightMatches ? nil : "预测高度与 truth.png 不一致"
        )
    } catch {
        return ScrollResult(
            id: entry.id,
            scale: scale,
            passed: false,
            frameCount: 0,
            predictedHeight: nil,
            expectedHeight: entry.truthSize.height,
            seams: [],
            durationMilliseconds: Int(Date().timeIntervalSince(started) * 1_000),
            error: error.localizedDescription
        )
    }
}

/// 计算比率；空分母返回零，避免汇总 JSON 出现非有限值。
private func rate(_ numerator: Int, _ denominator: Int) -> Double {
    denominator > 0 ? Double(numerator) / Double(denominator) : 0
}

/// 把倍率规范成稳定字符串键，供分倍率门禁汇总使用。
private func scaleLabel(_ scale: Double) -> String {
    scale.rounded() == scale ? "\(Int(scale))x" : "\(scale)x"
}

/// 按采集倍率分组，只有该倍率下全部样本通过才标记通过。
private func scalePass<T>(_ results: [T], scale: (T) -> Double, passed: (T) -> Bool) -> [String: Bool] {
    Dictionary(grouping: results, by: { scaleLabel(scale($0)) })
        .mapValues { $0.allSatisfy(passed) }
}

/// 汇总正负样本数量、Top-1 命中和假阳性；IoU 只保留为诊断数据，不参与硬门禁。
private func makeAutoSummary(auto: [AutoResult]) -> AutoSummary {
    let positive = auto.filter { $0.expected == "region" }
    let negative = auto.filter { $0.expected == "no-region" }
    let topMatched = positive.filter { $0.topMatched == true }.count
    let top1Passed = positive.filter { $0.top1IoU.map { $0 >= 0.90 } == true }.count
    let falsePositives = negative.filter { !$0.passed }.count
    let autoScalePass = scalePass(auto, scale: \.scale, passed: \.passed)
    let hitRate = rate(topMatched, positive.count)
    return AutoSummary(
        positiveCount: positive.count,
        topMatched: topMatched,
        topHitRate: hitRate,
        top1Passed: top1Passed,
        top1Accuracy: rate(top1Passed, positive.count),
        negativeCount: negative.count,
        falsePositiveCount: falsePositives,
        falsePositiveRate: rate(falsePositives, negative.count),
        scalePass: autoScalePass,
        hardGatePassed: positive.count >= 15
            && negative.count >= 6
            && topMatched >= 12
            && falsePositives == 0
    )
}

/// 汇总所有接缝和各倍率结果，任一接缝或最终高度失败即使整项不通过。
private func makeScrollSummary(scroll: [ScrollResult]) -> ScrollSummary {
    let seams = scroll.flatMap(\.seams)
    let passedCases = scroll.filter(\.passed).count
    let correctSeams = seams.filter(\.passed).count
    let scrollScalePass = scalePass(scroll, scale: \.scale, passed: \.passed)
    return ScrollSummary(
        caseCount: scroll.count,
        passedCases: passedCases,
        readableResultRate: rate(passedCases, scroll.count),
        seamCount: seams.count,
        correctSeams: correctSeams,
        seamCorrectness: rate(correctSeams, seams.count),
        scalePass: scrollScalePass,
        hardGatePassed: !scroll.isEmpty
            && !seams.isEmpty
            && seams.allSatisfy(\.passed)
            && scrollScalePass.values.allSatisfy { $0 }
    )
}

/// 以排序、易读且原子替换的 JSON 写入评测产物。
private func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(value).write(to: url, options: .atomic)
}

/// 在 validation 前验证正负样本数量、倍率、来源唯一性和旧字段禁用，确保数据集具备盲测资格。
private func validateAutoBlindDatasetShape(
    root: URL,
    autoEntries: [AutoCase],
    negativeEntries: [AutoNegativeCase]
) throws {
    let allIDs = autoEntries.map(\.id) + negativeEntries.map(\.id)
    guard Set(allIDs).count == allIDs.count else {
        throw EvalError.invalidDataset("生产盲测样本 ID 必须唯一")
    }
    guard autoEntries.count >= 15, negativeEntries.count >= 6 else {
        throw EvalError.invalidDataset("自动拾取盲测至少需要正例 15 组、负例 6 组")
    }
    guard !autoEntries.contains(where: \.usesLegacyProductScale) else {
        throw EvalError.invalidDataset("生产盲测不接受旧 productScale；请记录系统返回的 backingScaleFactor")
    }
    guard autoEntries.allSatisfy({ $0.backingScaleFactor != nil }),
          negativeEntries.allSatisfy({ $0.backingScaleFactor != nil }) else {
        throw EvalError.invalidDataset("生产盲测每个样本都必须显式记录 backingScaleFactor")
    }
    guard !autoEntries.contains(where: \.hasForbiddenAnchor),
          !negativeEntries.contains(where: \.hasForbiddenAnchor) else {
        throw EvalError.invalidDataset("自动拾取标签不得包含 anchor；请使用 expectedRects")
    }
    let scales = autoEntries.compactMap(\.backingScaleFactor) + negativeEntries.compactMap(\.backingScaleFactor)
    guard scales.allSatisfy({ $0 == 1 || $0 == 2 }) else {
        throw EvalError.invalidDataset("生产盲测只接受 1x 和 2x 目标屏幕原生倍率样本")
    }

    var positiveSources: [(id: String, url: URL, data: Data)] = []
    for positive in autoEntries {
        guard !positive.expectedRects.isEmpty else {
            throw EvalError.invalidDataset("正例 expectedRects 不能为空：\(positive.id)")
        }
        let source = autoCaseDirectory(root: root, entry: positive)
            .appendingPathComponent("source.png")
        guard let data = try? Data(contentsOf: source) else {
            throw EvalError.invalidDataset("自动拾取正例 source.png 不可读取：\(positive.id)")
        }
        if let duplicate = positiveSources.first(where: { $0.data == data }) {
            throw EvalError.invalidDataset(
                "自动拾取正例不能复用同一 source.png：\(duplicate.id)、\(positive.id)"
            )
        }
        positiveSources.append((positive.id, source, data))
    }

    for source in positiveSources {
        guard let image = NSImage(contentsOf: source.url),
              image.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil else {
            throw EvalError.invalidDataset("自动拾取正例 source.png 不是有效图片：\(source.id)")
        }
    }

    for negative in negativeEntries {
        guard negative.expectedRects.isEmpty else {
            throw EvalError.invalidDataset("负例 expectedRects 必须为空：\(negative.id)")
        }
        let source = negativeCaseDirectory(root: root, entry: negative)
            .appendingPathComponent("source.png")
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw EvalError.invalidDataset("自动拾取负例 source.png 不可读取：\(negative.id)")
        }
    }
}

/// 验证长截屏盲测覆盖所需倍率、独立来源和物理位移字段，拒绝可由结果反推的旧夹具。
private func validateScrollBlindDatasetShape(scrollEntries: [ScrollCase]) throws {
    guard scrollEntries.count >= 4 else {
        throw EvalError.invalidDataset("滚动位移盲测至少需要 4 组样本")
    }
    guard !scrollEntries.contains(where: \.usesLegacyProductScale) else {
        throw EvalError.invalidDataset("生产盲测不接受旧 productScale；请记录系统返回的 backingScaleFactor")
    }
    guard scrollEntries.allSatisfy({ $0.backingScaleFactor != nil }) else {
        throw EvalError.invalidDataset("生产盲测每个样本都必须显式记录 backingScaleFactor")
    }
    let scrollScales = scrollEntries.compactMap(\.backingScaleFactor)
    guard scrollScales.allSatisfy({ $0 == 1 || $0 == 2 }) else {
        throw EvalError.invalidDataset("生产盲测只接受 1x 和 2x 目标屏幕原生倍率样本")
    }
    guard scrollScales.filter({ $0 == 1 }).count >= 2,
          scrollScales.filter({ $0 == 2 }).count >= 2 else {
        throw EvalError.invalidDataset("长截屏必须覆盖 2 个 1x、2 个 2x")
    }
    guard scrollEntries.allSatisfy({
        $0.physicalOffsets?.count == $0.frameOffsets.count
            && $0.physicalOffsets?.first == 0
    }) else {
        throw EvalError.invalidDataset("生产盲测长截屏必须记录与帧数一致的 physicalOffsets，且首项为 0")
    }
}

private struct CommonArgs {
    let dataset: URL
    let split: String
    let output: URL
    let blind: Bool
}

/// 解析数据集、split 和产物目录，并禁止产物落入数据集内部污染盲测输入。
private func parseCommonArgs(startingAt index: Int) throws -> CommonArgs {
    let args = CommandLine.arguments
    guard args.count == index + 3 || args.count == index + 4 else { throw EvalError.usage }
    let blind = args.count == index + 4 && args[index + 3] == "--blind"
    guard args.count == index + 3 || blind else { throw EvalError.usage }

    let dataset = URL(fileURLWithPath: args[index], isDirectory: true)
        .standardizedFileURL
        .resolvingSymlinksInPath()
    let split = args[index + 1]
    guard split == "tuning" || split == "validation" else {
        throw EvalError.invalidSplit(split)
    }
    guard !blind || split == "validation" else {
        throw EvalError.invalidDataset("生产盲测只能运行 validation split")
    }
    let output = URL(fileURLWithPath: args[index + 2], isDirectory: true)
        .standardizedFileURL
        .resolvingSymlinksInPath()
    guard output.path != dataset.path, !output.path.hasPrefix(dataset.path + "/") else {
        throw EvalError.outputInsideDataset
    }
    if blind,
       FileManager.default.fileExists(atPath: output.path),
       !(try FileManager.default.contentsOfDirectory(atPath: output.path)).isEmpty {
        throw EvalError.invalidDataset("盲测必须使用不存在或为空的全新产物目录")
    }
    return CommonArgs(dataset: dataset, split: split, output: output, blind: blind)
}

/// 解码 manifest 并把缺失的新字段按兼容规则补为默认空集合。
private func loadManifest(from dataset: URL) throws -> Manifest {
    let manifestURL = dataset.appendingPathComponent("manifest.json")
    guard FileManager.default.fileExists(atPath: manifestURL.path) else {
        throw EvalError.missingFile(manifestURL.path)
    }
    return try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
}

/// 执行自动拾取评测、写入逐 case/汇总产物，并在 validation 硬门禁失败时标记数据集曝光。
private func runAutoRegion() throws {
    let common = try parseCommonArgs(startingAt: 2)
    let manifest = try loadManifest(from: common.dataset)
    let autoEntries = (manifest.autoRegion + manifest.mainDisplayAutoRegion)
        .filter { $0.split == common.split && !$0.expectedRects.isEmpty }
    var negatives = manifest.autoRegionNegative.filter { $0.split == common.split }
    var seenNegativeIDs = Set(negatives.map(\.id))
    for entry in manifest.autoRegion + manifest.mainDisplayAutoRegion
    where entry.split == common.split && entry.expectedRects.isEmpty && !seenNegativeIDs.contains(entry.id) {
        negatives.append(
            AutoNegativeCase(
                id: entry.id,
                split: entry.split,
                category: entry.category ?? "negative",
                expectedRects: [],
                backingScaleFactor: entry.backingScaleFactor,
                hasForbiddenAnchor: entry.hasForbiddenAnchor
            )
        )
        seenNegativeIDs.insert(entry.id)
    }

    guard !autoEntries.isEmpty || !negatives.isEmpty else {
        throw EvalError.invalidDataset("\(common.split) 缺少自动拾取样本")
    }
    if common.blind {
        try validateAutoBlindDatasetShape(
            root: common.dataset,
            autoEntries: autoEntries,
            negativeEntries: negatives
        )
    } else if autoEntries.isEmpty || negatives.isEmpty {
        throw EvalError.invalidDataset("\(common.split) 缺少自动拾取正例或负例")
    }

    let autoResults = autoEntries.map {
        evaluateAuto(root: common.dataset, entry: $0, defaultScale: manifest.defaultBackingScaleFactor)
    } + negatives.map {
        evaluateNegative(
            root: common.dataset,
            entry: $0,
            scale: $0.backingScaleFactor ?? manifest.defaultBackingScaleFactor
        )
    }
    let summary = makeAutoSummary(auto: autoResults)
    try FileManager.default.createDirectory(at: common.output, withIntermediateDirectories: true)
    if !common.blind {
        try writeJSON(
            AutoCaseResults(split: common.split, capability: "auto-region", autoRegion: autoResults),
            to: common.output.appendingPathComponent("case-results.json")
        )
    }
    try writeJSON(
        AutoOnlySummary(
            generatedAt: Date(),
            split: common.split,
            capability: "auto-region",
            autoRegion: summary,
            hardGatePassed: summary.hardGatePassed
        ),
        to: common.output.appendingPathComponent("summary.json")
    )

    print("capability=auto-region")
    print("split=\(common.split)")
    print("auto_top_hit=\(summary.topMatched)/\(summary.positiveCount)")
    print("auto_top1_diag=\(summary.top1Passed)/\(summary.positiveCount)")
    print("auto_false_positive=\(summary.falsePositiveCount)/\(summary.negativeCount)")
    print("hard_gates=\(summary.hardGatePassed ? "PASS" : "FAIL")")
    print("details=\(common.blind ? "WITHHELD" : "WRITTEN")")
    print("artifacts=\(common.output.path)")
    if common.blind, !summary.hardGatePassed {
        throw EvalError.blindGateFailed
    }
}

extension AutoNegativeCase {
    fileprivate init(
        id: String,
        split: String,
        category: String?,
        expectedRects: [PixelRect],
        backingScaleFactor: Double?,
        hasForbiddenAnchor: Bool
    ) {
        self.id = id
        self.split = split
        self.category = category
        self.expectedRects = expectedRects
        self.backingScaleFactor = backingScaleFactor
        self.hasForbiddenAnchor = hasForbiddenAnchor
    }
}

/// 执行长截屏位移评测，validation 模式要求所有接缝及倍率分组均通过。
private func runScrollOffset() throws {
    let common = try parseCommonArgs(startingAt: 2)
    let manifest = try loadManifest(from: common.dataset)
    let scrollEntries = (manifest.scrollCapture + manifest.mainDisplayScrollCapture)
        .filter { $0.split == common.split }
    guard !scrollEntries.isEmpty else {
        throw EvalError.invalidDataset("\(common.split) 缺少长截屏样本")
    }
    if common.blind {
        try validateScrollBlindDatasetShape(scrollEntries: scrollEntries)
    }

    let scrollResults = scrollEntries.map {
        evaluateScroll(root: common.dataset, entry: $0, defaultScale: manifest.defaultBackingScaleFactor)
    }
    let summary = makeScrollSummary(scroll: scrollResults)
    try FileManager.default.createDirectory(at: common.output, withIntermediateDirectories: true)
    if !common.blind {
        try writeJSON(
            ScrollCaseResults(split: common.split, capability: "scroll-offset", scrollCapture: scrollResults),
            to: common.output.appendingPathComponent("case-results.json")
        )
    }
    try writeJSON(
        ScrollOnlySummary(
            generatedAt: Date(),
            split: common.split,
            capability: "scroll-offset",
            scrollCapture: summary,
            hardGatePassed: summary.hardGatePassed
        ),
        to: common.output.appendingPathComponent("summary.json")
    )

    print("capability=scroll-offset")
    print("split=\(common.split)")
    print("scroll_cases=\(summary.passedCases)/\(summary.caseCount)")
    print("scroll_seams=\(summary.correctSeams)/\(summary.seamCount)")
    print("hard_gates=\(summary.hardGatePassed ? "PASS" : "FAIL")")
    print("details=\(common.blind ? "WITHHELD" : "WRITTEN")")
    print("artifacts=\(common.output.path)")
    if common.blind, !summary.hardGatePassed {
        throw EvalError.blindGateFailed
    }
}

/// 按首个子命令分派 auto-region 或 scroll-offset 评测，并拒绝未知命令。
private func run() throws {
    if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--help" {
        print(EvalError.usageText)
        return
    }
    guard CommandLine.arguments.count >= 2 else { throw EvalError.usage }
    switch CommandLine.arguments[1] {
    case "auto-region":
        try runAutoRegion()
    case "scroll-offset":
        try runScrollOffset()
    default:
        throw EvalError.usage
    }
}

do {
    try run()
} catch {
    fputs("quality-eval: \(error.localizedDescription)\n", stderr)
    exit(1)
}
