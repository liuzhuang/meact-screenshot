import AppKit
import CoreGraphics
import Foundation

/// 自动拾取的统一入口：先并行提取 OCR/视觉线索，再由几何选择器收敛为默认至多四个互不冲突候选。
public enum AutoRegionEngine {
    public static let defaultLimit = 4
    public static let visualCueTimeout: TimeInterval = 0.8

    /// 从原始图片执行生产分析流程；视觉线索最多等待 0.8 秒，返回数量受 `limit` 约束。
    public static func candidates(
        cgImage: CGImage,
        targetSize: CGSize,
        limit: Int = defaultLimit
    ) throws -> [AutoRegionPickResult] {
        try candidatesWithDiagnostics(cgImage: cgImage, targetSize: targetSize, limit: limit).candidates
    }

    /// 对已生成的线索直接运行 Picker，供测试和无需 Vision 的调用路径复用同一候选规则。
    public static func candidates(from input: AutoRegionPickInput, limit: Int = defaultLimit) -> [AutoRegionPickResult] {
        candidatesWithDiagnostics(from: input, limit: limit).candidates
    }

    /// 与图片入口共享同一分析与选择计算，并附带 Analyzer/Picker 诊断包。
    public static func candidatesWithDiagnostics(
        cgImage: CGImage,
        targetSize: CGSize,
        limit: Int = defaultLimit
    ) throws -> AutoRegionEnginePackage {
        let analysisPackage = try AutoRegionImageAnalyzer(visualCueTimeout: visualCueTimeout)
            .analyzeWithDiagnostics(cgImage: cgImage, targetSize: targetSize)
        let input = AutoRegionPickInput(
            bounds: CGRect(origin: .zero, size: targetSize),
            textBoxes: analysisPackage.analysis.textBoxes,
            visualCues: analysisPackage.analysis.visualCues
        )
        let pickerPackage = AutoRegionPicker().candidatesWithDiagnostics(from: input, limit: limit)
        return AutoRegionEnginePackage(
            candidates: pickerPackage.candidates,
            analysis: analysisPackage.diagnostics,
            picker: pickerPackage.diagnostics
        )
    }

    /// 对已有线索运行诊断版 Picker，供测试断言诊断开关不改变候选。
    public static func candidatesWithDiagnostics(
        from input: AutoRegionPickInput,
        limit: Int = defaultLimit
    ) -> AutoRegionPickerPackage {
        AutoRegionPicker().candidatesWithDiagnostics(from: input, limit: limit)
    }
}
