import CoreGraphics

/// 在 AppKit 左下原点的逻辑点选区与图片左上原点的物理像素之间转换，并对裁剪边界做向外取整和夹取。
public enum CaptureGeometry {
    /// 先计算安全像素裁剪框，再从完整显示器帧截取选区；无有效交集时返回 `nil`。
    public static func croppedImage(
        from image: CGImage,
        selectionRect: CGRect,
        screenFrame: CGRect
    ) -> CGImage? {
        guard let cropRect = pixelCropRect(
            selectionRect: selectionRect,
            screenFrame: screenFrame,
            imagePixelSize: CGSize(width: image.width, height: image.height)
        ) else { return nil }

        return image.cropping(to: cropRect)
    }

    /// 按实际图片/屏幕比例分别换算 X、Y，并使用 floor/ceil 覆盖完整逻辑点选区。
    public static func pixelCropRect(
        selectionRect: CGRect,
        screenFrame: CGRect,
        imagePixelSize: CGSize
    ) -> CGRect? {
        guard selectionRect.width > 0,
              selectionRect.height > 0,
              screenFrame.width > 0,
              screenFrame.height > 0,
              imagePixelSize.width >= 1,
              imagePixelSize.height >= 1 else {
            return nil
        }

        let scaleX = imagePixelSize.width / screenFrame.width
        let scaleY = imagePixelSize.height / screenFrame.height

        let rawMinX = floor(selectionRect.minX * scaleX)
        let rawMaxX = ceil(selectionRect.maxX * scaleX)
        let rawMinY = floor((screenFrame.height - selectionRect.maxY) * scaleY)
        let rawMaxY = ceil((screenFrame.height - selectionRect.minY) * scaleY)

        let clampedMinX = max(0, min(rawMinX, imagePixelSize.width - 1))
        let clampedMaxX = min(imagePixelSize.width, max(rawMaxX, clampedMinX + 1))
        let clampedMinY = max(0, min(rawMinY, imagePixelSize.height - 1))
        let clampedMaxY = min(imagePixelSize.height, max(rawMaxY, clampedMinY + 1))

        let cropRect = CGRect(
            x: clampedMinX,
            y: clampedMinY,
            width: clampedMaxX - clampedMinX,
            height: clampedMaxY - clampedMinY
        )

        guard cropRect.width >= 1, cropRect.height >= 1 else {
            return nil
        }

        return cropRect
    }

    /// 返回可安全记入已消费滚动量的视觉位移，绝不超过本次物理先验且拒绝非正或非有限值。
    public static func safeConsumedOffset(recordedOffset: Double?, physicalOffset: Double) -> Double {
        let physical = max(0, physicalOffset)
        guard physical > 0 else { return 0 }

        guard let recordedOffset, recordedOffset.isFinite else {
            return 0
        }

        let recorded = max(0, recordedOffset)
        guard recorded > 0 else {
            return 0
        }

        return min(recorded, physical)
    }
}
