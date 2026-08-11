import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import StitcherKit

private enum FeedCardRegionPredictorError: LocalizedError {
    case modelNotFound
    case pixelBufferCreationFailed(CVReturn)
    case pixelBufferBaseAddressMissing
    case drawingContextCreationFailed
    case outputMissing(String)
    case invalidOutputShape(name: String, expectedColumns: Int, actual: [Int])

    var errorDescription: String? {
        switch self {
        case .modelNotFound:
            return "应用内缺少内容卡片 Core ML 模型"
        case .pixelBufferCreationFailed(let status):
            return "创建内容卡片模型输入失败：CVReturn=\(status)"
        case .pixelBufferBaseAddressMissing:
            return "内容卡片模型输入没有可写像素地址"
        case .drawingContextCreationFailed:
            return "创建内容卡片模型绘图上下文失败"
        case .outputMissing(let name):
            return "内容卡片 Core ML 模型没有返回 \(name)"
        case .invalidOutputShape(let name, let expectedColumns, let actual):
            return "内容卡片 Core ML 输出 \(name) 形状错误：预期 [N,\(expectedColumns)]，实际 \(actual)"
        }
    }
}

/// 负责 Core ML 模型加载和像素输入；确定性的输出校验与坐标解码位于 StitcherKit。
nonisolated final class FeedCardRegionPredictor: @unchecked Sendable {
    private static let modelName = "FeedCardDetector"
    private static let imageInputName = "image"
    private static let confidenceThresholdInputName = "confidenceThreshold"
    private static let iouThresholdInputName = "iouThreshold"
    private static let coordinatesOutputName = "coordinates"
    private static let confidenceOutputName = "confidence"
    private static let confidenceThreshold = 0.15
    private static let iouThreshold = 0.30

    private let model: MLModel
    private let inferenceLock = NSLock()

    private init() throws {
        guard let modelURL = Bundle.main.url(
            forResource: Self.modelName,
            withExtension: "mlmodelc"
        ) else {
            throw FeedCardRegionPredictorError.modelNotFound
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        model = try MLModel(contentsOf: modelURL, configuration: configuration)
    }

    /// 延迟加载并复用模型；空结果直接交给现有手动框选流程。
    static func predict(
        cgImage: CGImage,
        targetSize: CGSize
    ) throws -> [AutoRegionPickResult] {
        #if DEBUG
        let started = CFAbsoluteTimeGetCurrent()
        debugLog(
            "内容卡片模型推理开始：输入像素=\(cgImage.width)×\(cgImage.height) "
                + "目标逻辑=\(format(targetSize.width))×\(format(targetSize.height))"
        )
        do {
            let results = try shared.get().predict(cgImage: cgImage, targetSize: targetSize)
            let durationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
            let details = results.enumerated().map { index, result in
                "#\(index + 1) 置信度=\(String(format: "%.6f", result.confidence)) 框=\(result.rect)"
            }.joined(separator: "; ")
            debugLog(
                "内容卡片模型推理完成：耗时=\(String(format: "%.1f", durationMs))ms "
                    + "结果数=\(results.count)"
                    + (details.isEmpty ? "" : " \(details)")
            )
            return results
        } catch {
            let durationMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
            debugLog(
                "内容卡片模型推理失败：耗时=\(String(format: "%.1f", durationMs))ms "
                    + "错误=\(error.localizedDescription)"
            )
            throw error
        }
        #else
        return try shared.get().predict(cgImage: cgImage, targetSize: targetSize)
        #endif
    }

    private static let shared: Result<FeedCardRegionPredictor, Error> = Result {
        try FeedCardRegionPredictor()
    }

    #if DEBUG
    private static func debugLog(_ message: String) {
        let timestamp = AutoRegionDiagnosticsFormatting.consoleTimestamp()
        print("[\(timestamp)] [FeedCardRegionPredictor.swift] \(message)")
    }

    private static func format(_ value: CGFloat) -> String {
        String(format: "%.1f", Double(value))
    }
    #endif

    private func predict(
        cgImage: CGImage,
        targetSize: CGSize
    ) throws -> [AutoRegionPickResult] {
        let pixelBuffer = try Self.makePixelBuffer(from: cgImage)
        let input = try MLDictionaryFeatureProvider(dictionary: [
            Self.imageInputName: MLFeatureValue(pixelBuffer: pixelBuffer),
            Self.confidenceThresholdInputName: MLFeatureValue(double: Self.confidenceThreshold),
            Self.iouThresholdInputName: MLFeatureValue(double: Self.iouThreshold),
        ])

        inferenceLock.lock()
        defer { inferenceLock.unlock() }
        let output = try model.prediction(from: input)
        guard let coordinates = output.featureValue(
            for: Self.coordinatesOutputName
        )?.multiArrayValue else {
            throw FeedCardRegionPredictorError.outputMissing(Self.coordinatesOutputName)
        }
        guard let confidence = output.featureValue(
            for: Self.confidenceOutputName
        )?.multiArrayValue else {
            throw FeedCardRegionPredictorError.outputMissing(Self.confidenceOutputName)
        }

        return try FeedCardModelContract.decode(
            coordinates: Self.rows(
                in: coordinates,
                name: Self.coordinatesOutputName,
                expectedColumns: 4
            ),
            confidence: Self.rows(
                in: confidence,
                name: Self.confidenceOutputName,
                expectedColumns: 80
            ),
            sourcePixelSize: CGSize(width: cgImage.width, height: cgImage.height),
            targetLogicalSize: targetSize
        )
    }

    /// 使用多维下标读取，兼容 Core ML 返回的非紧密 stride。
    private static func rows(
        in array: MLMultiArray,
        name: String,
        expectedColumns: Int
    ) throws -> [[Double]] {
        let shape = array.shape.map(\.intValue)
        guard shape.count == 2, shape[1] == expectedColumns else {
            throw FeedCardRegionPredictorError.invalidOutputShape(
                name: name,
                expectedColumns: expectedColumns,
                actual: shape
            )
        }
        return (0..<shape[0]).map { row in
            (0..<expectedColumns).map { column in
                array[[NSNumber(value: row), NSNumber(value: column)]].doubleValue
            }
        }
    }

    /// 先在 sRGB BGRA 画布上完成居中 Letterbox，Core ML 不再执行隐式缩放。
    private static func makePixelBuffer(from image: CGImage) throws -> CVPixelBuffer {
        let geometry = try FeedCardModelContract.letterboxGeometry(
            sourcePixelSize: CGSize(width: image.width, height: image.height)
        )
        var optionalPixelBuffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            FeedCardModelContract.canvasWidth,
            FeedCardModelContract.canvasHeight,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &optionalPixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer = optionalPixelBuffer else {
            throw FeedCardRegionPredictorError.pixelBufferCreationFailed(status)
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw FeedCardRegionPredictorError.pixelBufferBaseAddressMissing
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: baseAddress,
            width: FeedCardModelContract.canvasWidth,
            height: FeedCardModelContract.canvasHeight,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else {
            throw FeedCardRegionPredictorError.drawingContextCreationFailed
        }

        let canvasRect = CGRect(
            x: 0,
            y: 0,
            width: FeedCardModelContract.canvasWidth,
            height: FeedCardModelContract.canvasHeight
        )
        let padding = CGFloat(FeedCardModelContract.paddingColor) / 255
        context.setBlendMode(.copy)
        context.setFillColor(red: padding, green: padding, blue: padding, alpha: 1)
        context.fill(canvasRect)
        // PixelBuffer 原始行序已与窗口截图一致；额外翻转 CGContext 会把模型输入上下颠倒。
        context.interpolationQuality = .medium
        context.draw(
            image,
            in: CGRect(
                x: geometry.padX,
                y: geometry.padY,
                width: geometry.resizedWidth,
                height: geometry.resizedHeight
            )
        )
        context.flush()
        return pixelBuffer
    }
}
