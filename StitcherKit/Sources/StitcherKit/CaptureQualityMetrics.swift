import CoreGraphics

/// 截屏质量的离线度量：选区边误差使用屏幕逻辑点，长图接缝误差使用输出物理像素。
public enum CaptureQualityMetrics {
    /// 计算候选与真值的面积 IoU；无正交集或无有效并集时返回零。
    public static func intersectionOverUnion(_ lhs: CGRect, _ rhs: CGRect) -> Double {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else { return 0 }
        let unionArea = lhs.width * lhs.height + rhs.width * rhs.height - intersection.width * intersection.height
        guard unionArea > 0 else { return 0 }
        return Double(intersection.width * intersection.height / unionArea)
    }

    /// 检查候选是否在给定逻辑点容差内完整包住真值，专门识别被截断的候选。
    public static func containsExpectedBounds(
        _ candidate: CGRect,
        _ expected: CGRect,
        tolerance: CGFloat
    ) -> Bool {
        candidate.minX <= expected.minX + tolerance
            && candidate.maxX >= expected.maxX - tolerance
            && candidate.minY <= expected.minY + tolerance
            && candidate.maxY >= expected.maxY - tolerance
    }

    /// 候选与真值四条边误差均不超过 `edgeTolerance`（屏幕逻辑点）时视为命中。
    public static func matchesUsableRegion(
        _ candidate: CGRect,
        expected: CGRect,
        edgeTolerance: CGFloat = 8
    ) -> Bool {
        abs(candidate.minX - expected.minX) <= edgeTolerance
            && abs(candidate.maxX - expected.maxX) <= edgeTolerance
            && abs(candidate.minY - expected.minY) <= edgeTolerance
            && abs(candidate.maxY - expected.maxY) <= edgeTolerance
    }

    /// 返回四条边中最大的绝对误差，单位沿用输入矩形的屏幕逻辑点。
    public static func maxEdgeError(_ candidate: CGRect, expected: CGRect) -> CGFloat {
        max(
            abs(candidate.minX - expected.minX),
            abs(candidate.maxX - expected.maxX),
            abs(candidate.minY - expected.minY),
            abs(candidate.maxY - expected.maxY)
        )
    }

    /// 接缝位移相差不超过一个物理像素时视为正确。
    public static func isSeamCorrect(actual: Double, expected: Double) -> Bool {
        abs(actual - expected) <= 1
    }
}
