import StitcherKit
import SwiftUI

enum CaptureSelectionStyle {
    static let borderColor = Color(red: 0.85, green: 0.47, blue: 0.34)
}

/// 将控制器的 AppKit 左下原点选区转换为 SwiftUI 左上原点，并在透明浮层上绘制选区状态。
struct SelectionOverlayView: View {
    var selectionRect: CGRect?
    var candidateRects: [CGRect] = []
    var isScrollMode: Bool = false
    var isAutoPicking: Bool = false
    var showsAdjustmentHandles: Bool = false
    var scrollCaptureCount: Int = 0
    var screenHeight: CGFloat

    /// 将 AppKit 左下原点矩形翻转到 SwiftUI 左上原点，尺寸保持逻辑点不变。
    private func convertRect(_ rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX,
            y: screenHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// 只翻转 Y 轴以定位调整手柄和指针提示。
    private func convertPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: screenHeight - point.y)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Color.clear

                if let rect = selectionRect {
                    let convertedRect = convertRect(rect)
                    let labelX = min(
                        max(convertedRect.midX, 36),
                        max(36, geometry.size.width - 36)
                    )
                    let labelY = convertedRect.minY > 28
                        ? convertedRect.minY - 15
                        : min(convertedRect.maxY + 15, geometry.size.height - 14)

                    Rectangle()
                        .strokeBorder(CaptureSelectionStyle.borderColor, lineWidth: 1.5)
                        .frame(width: convertedRect.width, height: convertedRect.height)
                        .position(x: convertedRect.midX, y: convertedRect.midY)

                    if showsAdjustmentHandles && !isScrollMode {
                        ForEach(CaptureSelectionResizeHandle.allCases, id: \.self) { handle in
                            let handlePoint = convertPoint(
                                CaptureSelectionGeometry.handlePoint(for: handle, in: rect)
                            )
                            Rectangle()
                                .fill(CaptureSelectionStyle.borderColor)
                                .frame(width: 7, height: 7)
                                .overlay(
                                    Rectangle()
                                        .stroke(Color.white.opacity(0.95), lineWidth: 1)
                                )
                                .position(x: handlePoint.x, y: handlePoint.y)
                        }
                    }

                    // 尺寸标签
                    if !isScrollMode {
                        Text("\(Int(rect.width)) x \(Int(rect.height))")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.58))
                            .clipShape(Capsule())
                            .position(x: labelX, y: labelY)
                    }
                }

                if selectionRect == nil {
                    ForEach(Array(candidateRects.enumerated()), id: \.offset) { index, rect in
                        let convertedRect = convertRect(rect)

                        Rectangle()
                            .strokeBorder(CaptureSelectionStyle.borderColor, lineWidth: 2)
                            .background(CaptureSelectionStyle.borderColor.opacity(0.08))
                            .frame(width: convertedRect.width, height: convertedRect.height)
                            .position(x: convertedRect.midX, y: convertedRect.midY)

                        Text("\(index + 1)")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .frame(width: 22, height: 22)
                            .background(CaptureSelectionStyle.borderColor)
                            .clipShape(Circle())
                            .position(x: convertedRect.minX + 14, y: convertedRect.minY + 14)
                    }
                }

                if isAutoPicking {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在识别区域")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .background(
                        ZStack {
                            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                            Color.white.opacity(0.70)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.black.opacity(0.18), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.24), radius: 14, x: 0, y: 5)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                }
            }
        }
        .edgesIgnoringSafeArea(.all)
    }
}

/// 放大镜独立于主遮罩更新，避免鼠标移动时重建整层候选框和选区蒙版。
struct MagnifierView: View {
    var image: NSImage
    static let imageSize: CGFloat = 96
    static let layoutSize: CGFloat = 120

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.none)
            .frame(width: Self.imageSize, height: Self.imageSize)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.white.opacity(0.9), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.28), radius: 8, x: 0, y: 4)
            .frame(width: Self.layoutSize, height: Self.layoutSize)
    }
}

// SelectionOverlayView 只渲染选区层；放大镜由 CaptureView 独立托管，避免普通鼠标移动重绘全屏。
