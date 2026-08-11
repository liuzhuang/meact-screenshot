import CoreGraphics

/// 八个缩放手柄对应选区四边与四角，命中后固定本次拖拽改变哪些边。
public enum CaptureSelectionResizeHandle: CaseIterable, Hashable, Sendable {
    case topLeft
    case top
    case topRight
    case right
    case bottomRight
    case bottom
    case bottomLeft
    case left
}

public enum CaptureSelectionAdjustmentAction: Equatable, Sendable {
    case move
    case resize(CaptureSelectionResizeHandle)
}

/// 一次拖拽始终以按下瞬间的选区和指针为基准，避免连续回写造成累计漂移。
public struct CaptureSelectionAdjustmentSession: Equatable, Sendable {
    public let action: CaptureSelectionAdjustmentAction
    public let initialRect: CGRect
    public let initialPoint: CGPoint

    public init(
        action: CaptureSelectionAdjustmentAction,
        initialRect: CGRect,
        initialPoint: CGPoint
    ) {
        self.action = action
        self.initialRect = initialRect
        self.initialPoint = initialPoint
    }

    /// 根据本次固定的动作类型和起始几何，计算当前指针位置对应的新选区。
    public func rect(
        at currentPoint: CGPoint,
        within bounds: CGRect,
        minimumSize: CGFloat = CaptureSelectionGeometry.minimumSize
    ) -> CGRect {
        CaptureSelectionGeometry.adjustedRect(
            action: action,
            initialRect: initialRect,
            initialPoint: initialPoint,
            currentPoint: currentPoint,
            bounds: bounds,
            minimumSize: minimumSize
        )
    }
}

public enum CaptureSelectionGeometry {
    public static let minimumSize: CGFloat = 10
    public static let hitTolerance: CGFloat = 8

    /// 返回指定手柄在 AppKit 选区坐标中的中心点，供绘制与命中测试共享。
    public static func handlePoint(
        for handle: CaptureSelectionResizeHandle,
        in rect: CGRect
    ) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .top: return CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.minY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    /// 优先选择容差内最近手柄；未命中手柄但位于选区内时退化为整体移动。
    public static func action(
        at point: CGPoint,
        in rect: CGRect,
        hitTolerance: CGFloat = CaptureSelectionGeometry.hitTolerance
    ) -> CaptureSelectionAdjustmentAction? {
        let hits = CaptureSelectionResizeHandle.allCases.enumerated().compactMap { index, handle -> (
            handle: CaptureSelectionResizeHandle,
            distanceSquared: CGFloat,
            order: Int
        )? in
            let center = handlePoint(for: handle, in: rect)
            let deltaX = point.x - center.x
            let deltaY = point.y - center.y
            guard abs(deltaX) <= hitTolerance,
                  abs(deltaY) <= hitTolerance else {
                return nil
            }

            return (handle, deltaX * deltaX + deltaY * deltaY, index)
        }

        guard let nearest = hits.min(by: { lhs, rhs in
            if lhs.distanceSquared == rhs.distanceSquared {
                return lhs.order < rhs.order
            }
            return lhs.distanceSquared < rhs.distanceSquared
        }) else {
            return rect.contains(point) ? .move : nil
        }

        let visualHitRadius = hitTolerance / 2
        if rect.contains(point),
           hits.count > 1,
           nearest.distanceSquared > visualHitRadius * visualHitRadius {
            return .move
        }

        return .resize(nearest.handle)
    }

    /// 对移动或指定边缩放应用最小尺寸和边界夹取，保证矩形不会翻转或离开屏幕。
    public static func adjustedRect(
        action: CaptureSelectionAdjustmentAction,
        initialRect: CGRect,
        initialPoint: CGPoint,
        currentPoint: CGPoint,
        bounds: CGRect,
        minimumSize: CGFloat = CaptureSelectionGeometry.minimumSize
    ) -> CGRect {
        let deltaX = currentPoint.x - initialPoint.x
        let deltaY = currentPoint.y - initialPoint.y

        switch action {
        case .move:
            let x = clamp(
                initialRect.minX + deltaX,
                lower: bounds.minX,
                upper: bounds.maxX - initialRect.width
            )
            let y = clamp(
                initialRect.minY + deltaY,
                lower: bounds.minY,
                upper: bounds.maxY - initialRect.height
            )
            return CGRect(origin: CGPoint(x: x, y: y), size: initialRect.size)

        case .resize(let handle):
            var minX = initialRect.minX
            var maxX = initialRect.maxX
            var minY = initialRect.minY
            var maxY = initialRect.maxY

            if [.left, .topLeft, .bottomLeft].contains(handle) {
                minX = clamp(initialRect.minX + deltaX, lower: bounds.minX, upper: initialRect.maxX - minimumSize)
            }
            if [.right, .topRight, .bottomRight].contains(handle) {
                maxX = clamp(initialRect.maxX + deltaX, lower: initialRect.minX + minimumSize, upper: bounds.maxX)
            }
            if [.bottom, .bottomLeft, .bottomRight].contains(handle) {
                minY = clamp(initialRect.minY + deltaY, lower: bounds.minY, upper: initialRect.maxY - minimumSize)
            }
            if [.top, .topLeft, .topRight].contains(handle) {
                maxY = clamp(initialRect.maxY + deltaY, lower: initialRect.minY + minimumSize, upper: bounds.maxY)
            }

            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }

    /// 在上下界可能重合的极小屏幕场景下仍返回有效范围内的值。
    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }
}
