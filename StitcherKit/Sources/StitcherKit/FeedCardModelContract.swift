import CoreGraphics
import Foundation

public enum FeedCardModelContractError: Error, Equatable {
    case invalidSourcePixelSize
    case invalidTargetLogicalSize
    case invalidLimit
    case mismatchedOutputRows
    case invalidCoordinatesShape
    case invalidConfidenceShape
    case nonFiniteOutput
    case nonZeroConfidencePadding
}

extension FeedCardModelContractError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidSourcePixelSize:
            return "模型输入图片尺寸无效"
        case .invalidTargetLogicalSize:
            return "模型目标逻辑尺寸无效"
        case .invalidLimit:
            return "模型候选数量上限无效"
        case .mismatchedOutputRows:
            return "模型坐标与置信度行数不一致"
        case .invalidCoordinatesShape:
            return "模型 coordinates 输出形状不是 [N, 4]"
        case .invalidConfidenceShape:
            return "模型 confidence 输出形状不是 [N, 80]"
        case .nonFiniteOutput:
            return "模型输出包含非有限数值"
        case .nonZeroConfidencePadding:
            return "模型 confidence 附加类别列不是零填充"
        }
    }
}

public struct FeedCardLetterboxGeometry: Equatable {
    public let scale: CGFloat
    public let resizedWidth: CGFloat
    public let resizedHeight: CGFloat
    public let padX: CGFloat
    public let padY: CGFloat
}

/// Feed-card Core ML 模型共享的固定画布与坐标合同。
public enum FeedCardModelContract {
    public static let canvasWidth = 1_344
    public static let canvasHeight = 800
    public static let paddingColor = 114

    private static let confidencePaddingTolerance = 1e-6

    public static func letterboxGeometry(
        sourcePixelSize: CGSize
    ) throws -> FeedCardLetterboxGeometry {
        guard sourcePixelSize.width.isFinite,
              sourcePixelSize.height.isFinite,
              sourcePixelSize.width > 0,
              sourcePixelSize.height > 0 else {
            throw FeedCardModelContractError.invalidSourcePixelSize
        }

        let scale = min(
            CGFloat(canvasWidth) / sourcePixelSize.width,
            CGFloat(canvasHeight) / sourcePixelSize.height
        )
        let resizedWidth = Int(
            (sourcePixelSize.width * scale).rounded(.toNearestOrEven)
        )
        let resizedHeight = Int(
            (sourcePixelSize.height * scale).rounded(.toNearestOrEven)
        )
        guard resizedWidth > 0,
              resizedHeight > 0,
              resizedWidth <= canvasWidth,
              resizedHeight <= canvasHeight else {
            throw FeedCardModelContractError.invalidSourcePixelSize
        }
        return FeedCardLetterboxGeometry(
            scale: scale,
            resizedWidth: CGFloat(resizedWidth),
            resizedHeight: CGFloat(resizedHeight),
            padX: CGFloat((canvasWidth - resizedWidth) / 2),
            padY: CGFloat((canvasHeight - resizedHeight) / 2)
        )
    }

    public static func decode(
        coordinates: [[Double]],
        confidence: [[Double]],
        sourcePixelSize: CGSize,
        targetLogicalSize: CGSize,
        limit: Int = AutoRegionEngine.defaultLimit
    ) throws -> [AutoRegionPickResult] {
        guard targetLogicalSize.width.isFinite,
              targetLogicalSize.height.isFinite,
              targetLogicalSize.width > 0,
              targetLogicalSize.height > 0 else {
            throw FeedCardModelContractError.invalidTargetLogicalSize
        }
        guard limit >= 0 else {
            throw FeedCardModelContractError.invalidLimit
        }
        guard coordinates.count == confidence.count else {
            throw FeedCardModelContractError.mismatchedOutputRows
        }
        guard coordinates.allSatisfy({ $0.count == 4 }) else {
            throw FeedCardModelContractError.invalidCoordinatesShape
        }
        guard confidence.allSatisfy({ $0.count == 80 }) else {
            throw FeedCardModelContractError.invalidConfidenceShape
        }
        guard coordinates.joined().allSatisfy(\.isFinite),
              confidence.joined().allSatisfy(\.isFinite) else {
            throw FeedCardModelContractError.nonFiniteOutput
        }
        guard confidence.allSatisfy({ row in
            row.dropFirst().allSatisfy { abs($0) <= confidencePaddingTolerance }
        }) else {
            throw FeedCardModelContractError.nonZeroConfidencePadding
        }

        let geometry = try letterboxGeometry(sourcePixelSize: sourcePixelSize)
        let canvasWidth = CGFloat(Self.canvasWidth)
        let canvasHeight = CGFloat(Self.canvasHeight)
        let logicalScaleX = targetLogicalSize.width / sourcePixelSize.width
        let logicalScaleY = targetLogicalSize.height / sourcePixelSize.height

        let decoded = zip(coordinates, confidence).compactMap {
            coordinate, scores -> AutoRegionPickResult? in
            let centerX = CGFloat(coordinate[0]) * canvasWidth
            let centerY = CGFloat(coordinate[1]) * canvasHeight
            let width = CGFloat(coordinate[2]) * canvasWidth
            let height = CGFloat(coordinate[3]) * canvasHeight
            let sourceX1 = (centerX - width / 2 - geometry.padX) / geometry.scale
            let sourceY1 = (centerY - height / 2 - geometry.padY) / geometry.scale
            let sourceX2 = (centerX + width / 2 - geometry.padX) / geometry.scale
            let sourceY2 = (centerY + height / 2 - geometry.padY) / geometry.scale

            guard sourceX1 > 4,
                  sourceY1 > 4,
                  sourceX2 < sourcePixelSize.width - 4,
                  sourceY2 < sourcePixelSize.height - 4,
                  sourceX2 > sourceX1,
                  sourceY2 > sourceY1 else {
                return nil
            }

            let x1 = min(max(sourceX1, 0), sourcePixelSize.width)
            let y1 = min(max(sourceY1, 0), sourcePixelSize.height)
            let x2 = min(max(sourceX2, 0), sourcePixelSize.width)
            let y2 = min(max(sourceY2, 0), sourcePixelSize.height)
            return AutoRegionPickResult(
                rect: CGRect(
                    x: x1 * logicalScaleX,
                    y: targetLogicalSize.height - y2 * logicalScaleY,
                    width: (x2 - x1) * logicalScaleX,
                    height: (y2 - y1) * logicalScaleY
                ),
                confidence: scores[0]
            )
        }

        return Array(
            decoded
                .sorted { $0.confidence > $1.confidence }
                .prefix(limit)
        )
    }
}
