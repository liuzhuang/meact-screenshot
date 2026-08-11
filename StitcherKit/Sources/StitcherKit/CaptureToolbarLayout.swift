import CoreGraphics

/// 工具栏优先放在选区下方，空间不足时翻到上方，并始终夹在目标显示器的可见区域内。
public enum CaptureToolbarLayout {
    public static let sideInset: CGFloat = 8
    public static let selectionGap: CGFloat = 10

    /// 在目标显示器可见区域内计算工具栏 frame，并处理工具栏大于可用区域的极端情况。
    public static func frame(
        selectionInScreen: CGRect,
        visibleFrame: CGRect,
        toolbarSize: CGSize,
        gap: CGFloat = selectionGap
    ) -> CGRect {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else {
            return CGRect(origin: selectionInScreen.origin, size: toolbarSize)
        }

        guard visibleFrame.width > sideInset * 2,
              visibleFrame.height > sideInset * 2 else {
            return visibleFrame
        }

        let width = min(toolbarSize.width, max(1, visibleFrame.width - sideInset * 2))
        let height = min(toolbarSize.height, max(1, visibleFrame.height - sideInset * 2))
        let minX = visibleFrame.minX + sideInset
        let maxX = visibleFrame.maxX - width - sideInset
        let x = maxX >= minX
            ? min(max(selectionInScreen.midX - width / 2, minX), maxX)
            : minX

        let minY = visibleFrame.minY + sideInset
        let maxY = visibleFrame.maxY - height - sideInset
        let preferredBelowY = selectionInScreen.minY - height - gap
        let preferredAboveY = selectionInScreen.maxY + gap
        let unclampedY = preferredBelowY >= minY ? preferredBelowY : preferredAboveY
        let y = maxY >= minY ? min(max(unclampedY, minY), maxY) : minY

        return CGRect(x: x, y: y, width: width, height: height)
    }
}
