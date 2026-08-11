import CoreGraphics

/// 指示器与可交互预览均使用全局屏幕坐标，预览需避让选区以免截获用户在滚动区域内的鼠标事件。
public struct ScrollCaptureOverlayFrames: Equatable {
    public let indicator: CGRect
    public let preview: CGRect?
    public let previewAcceptsMouseEvents: Bool
}

/// 优先把预览放到选区右侧，其次左侧，最后选取重叠面积最小且夹在目标屏幕内的位置。
public enum ScrollCaptureOverlayLayout {
    public static let indicatorSize = CGSize(width: 200, height: 60)
    public static let previewSize = CGSize(width: 360, height: 640)
    public static let margin: CGFloat = 20
    public static let indicatorGap: CGFloat = 20

    /// 为指示器和预览选择屏幕内位置；预览始终接收鼠标以支持复制按钮。
    public static func frames(
        selectionInScreen: CGRect,
        screenFrame: CGRect
    ) -> ScrollCaptureOverlayFrames {
        let indicator = clampedFrame(
            preferredOrigin: CGPoint(
                x: selectionInScreen.midX - indicatorSize.width / 2,
                y: selectionInScreen.minY - indicatorSize.height - indicatorGap
            ),
            size: indicatorSize,
            screenFrame: screenFrame
        )

        let preview = leastOverlappingFrame(
            preferredOrigins: [
                CGPoint(
                    x: selectionInScreen.maxX + margin,
                    y: selectionInScreen.midY - previewSize.height / 2
                ),
                CGPoint(
                    x: selectionInScreen.minX - previewSize.width - margin,
                    y: selectionInScreen.midY - previewSize.height / 2
                )
            ],
            size: previewSize,
            avoidedFrame: selectionInScreen,
            screenFrame: screenFrame
        )

        return ScrollCaptureOverlayFrames(
            indicator: indicator,
            preview: preview,
            previewAcceptsMouseEvents: true
        )
    }

    /// 将给定尺寸和首选原点夹到屏幕内，屏幕过小时同步收缩尺寸。
    private static func clampedFrame(
        preferredOrigin: CGPoint,
        size: CGSize,
        screenFrame: CGRect
    ) -> CGRect {
        guard screenFrame.width > 0, screenFrame.height > 0 else {
            return CGRect(origin: preferredOrigin, size: size)
        }

        let width = min(size.width, screenFrame.width)
        let height = min(size.height, screenFrame.height)
        let minX = screenFrame.minX
        let maxX = screenFrame.maxX - width
        let minY = screenFrame.minY
        let maxY = screenFrame.maxY - height

        return CGRect(
            x: min(max(preferredOrigin.x, minX), maxX),
            y: min(max(preferredOrigin.y, minY), maxY),
            width: width,
            height: height
        )
    }

    /// 比较多个首选位置与选区的交叠面积，面积相同时保留调用方给出的优先级。
    private static func leastOverlappingFrame(
        preferredOrigins: [CGPoint],
        size: CGSize,
        avoidedFrame: CGRect,
        screenFrame: CGRect
    ) -> CGRect {
        let candidates = preferredOrigins.map {
            clampedFrame(preferredOrigin: $0, size: size, screenFrame: screenFrame)
        }

        return candidates.enumerated().min { lhs, rhs in
            let lhsOverlap = intersectionArea(lhs.element, avoidedFrame)
            let rhsOverlap = intersectionArea(rhs.element, avoidedFrame)
            if lhsOverlap == rhsOverlap {
                return lhs.offset < rhs.offset
            }
            return lhsOverlap < rhsOverlap
        }?.element ?? clampedFrame(
            preferredOrigin: preferredOrigins.first ?? .zero,
            size: size,
            screenFrame: screenFrame
        )
    }

    /// 返回两个 frame 的正交叠面积，无交集时为零。
    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        guard lhs.intersects(rhs) else { return 0 }
        let intersection = lhs.intersection(rhs)
        return max(0, intersection.width) * max(0, intersection.height)
    }
}
