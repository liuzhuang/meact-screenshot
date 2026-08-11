import Foundation

/// 预览保持 320 逻辑点宽，并使用本次截屏锁定的真实 `backingScaleFactor` 换算像素上限。
public enum ScrollPreviewResolution {
    public static let logicalWidthPoints: CGFloat = 320

    /// 按锁定屏幕倍率向上取整预览像素宽度，无效倍率按 1x 处理。
    public static func maximumPixelWidth(backingScaleFactor: CGFloat) -> Int {
        Int(ceil(logicalWidthPoints * max(1, backingScaleFactor)))
    }
}
