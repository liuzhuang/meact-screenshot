import Vision
import Cocoa
import StitcherKit

/// 对用户最终选区执行准确中英文 OCR；自动拾取所需的框选几何由 `AutoRegionImageAnalyzer` 独立提供。
class OCRManager {
    static let shared = OCRManager()

    /// 对最终截图运行准确中英文识别，并按 Vision observation 顺序拼成换行文本。
    func recognizeText(in image: NSImage, completion: @escaping (Result<String, Error>) -> Void) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            completion(.failure(NSError(
                domain: "OCRManager",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to get CGImage from NSImage"]
            )))
            return
        }

        let requestHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let request = VNRecognizeTextRequest { request, error in
            if let error = error {
                completion(.failure(error))
                return
            }

            guard let observations = request.results as? [VNRecognizedTextObservation] else {
                completion(.success(""))
                return
            }

            let recognizedText = observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            completion(.success(recognizedText))
        }

        configureTextRequest(request)

        do {
            try requestHandler.perform([request])
        } catch {
            completion(.failure(error))
        }
    }

    /// 调用生产图片分析器返回 OCR 框和视觉线索，结果统一切回主线程。
    func analyzeAutoRegion(
        in image: NSImage,
        targetSize: CGSize,
        completion: @escaping (Result<AutoRegionImageAnalysis, Error>) -> Void
    ) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            completion(.failure(NSError(
                domain: "OCRManager",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to get CGImage from NSImage"]
            )))
            return
        }

        do {
            let analysis = try AutoRegionImageAnalyzer(visualCueTimeout: AutoRegionEngine.visualCueTimeout)
                .analyze(cgImage: cgImage, targetSize: targetSize)
            completion(.success(analysis))
        } catch {
            completion(.failure(error))
        }
    }

    /// 对现成分析结果执行几何 Picker，并限制返回数量供遮罩数字快捷键展示。
    func pickAutoRegionCandidates(
        in image: NSImage,
        targetSize: CGSize,
        limit: Int = AutoRegionEngine.defaultLimit
    ) throws -> [AutoRegionPickResult] {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw NSError(
                domain: "OCRManager",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to get CGImage from NSImage"]
            )
        }
        return try AutoRegionEngine.candidates(cgImage: cgImage, targetSize: targetSize, limit: limit)
    }

    /// 与自动分析器保持相同的准确中英文和语言纠正配置。
    private func configureTextRequest(_ request: VNRecognizeTextRequest) {
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.recognitionLevel = .accurate
    }
}
