import SwiftUI

/// 截屏会话的动作出口；OCR、下载、长截屏、完成和取消均回调控制器处理，不在视图内持有会话状态。
struct AnnotationToolbarView: View {
    @State private var hoveredType: String? = nil

    var onOCR: () -> Void
    var onDownload: () -> Void
    var onScrollCapture: () -> Void
    var onComplete: () -> Void
    var onCancel: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            AnnotationActionButton(imageName: "text.viewfinder", label: "识图", isHovered: hoveredType == "ocr") {
                onOCR()
            }
            .onHover { isHovering in hoveredType = isHovering ? "ocr" : nil }

            Divider().frame(height: 20).padding(.horizontal, 4)

            AnnotationActionButton(imageName: "arrow.down.circle", label: "下载", isHovered: hoveredType == "download") {
                onDownload()
            }
            .onHover { isHovering in hoveredType = isHovering ? "download" : nil }

            Divider().frame(height: 20).padding(.horizontal, 4)

            AnnotationActionButton(imageName: "arrow.up.and.down.text.horizontal", label: "滚动", isHovered: hoveredType == "scroll") {
                onScrollCapture()
            }
            .onHover { isHovering in hoveredType = isHovering ? "scroll" : nil }

            Divider().frame(height: 20).padding(.horizontal, 4)

            AnnotationActionButton(imageName: "xmark.circle", label: "取消", isHovered: hoveredType == "cancel") {
                onCancel()
            }
            .onHover { isHovering in hoveredType = isHovering ? "cancel" : nil }

            AnnotationActionButton(imageName: "checkmark.circle.fill", label: "完成", color: CaptureSelectionStyle.borderColor, isHovered: hoveredType == "complete") {
                onComplete()
            }
            .onHover { isHovering in hoveredType = isHovering ? "complete" : nil }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            ZStack {
                VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                Color.white.opacity(0.62)
            }
            .clipShape(RoundedRectangle(cornerRadius: 9))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.black.opacity(0.22), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.24), radius: 12, x: 0, y: 4)
    }
}

// 通用的按钮样式处理
struct ToolbarButtonStyle: ButtonStyle {
    var isSelected: Bool = false
    var isHovered: Bool = false

    /// 根据按压态和悬停态绘制紧凑按钮，同时禁用键盘 focus ring 避免遮挡截屏画面。
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Color.accentColor.opacity(0.20) : (isHovered ? Color.black.opacity(0.13) : Color.clear))
            )
    }
}

struct AnnotationActionButton: View {
    let imageName: String
    let label: String
    var color: Color = Color.black.opacity(0.88)
    var isHovered: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: imageName)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 32, height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(ToolbarButtonStyle(isSelected: false, isHovered: isHovered))
        .focusable(false)
        .foregroundColor(color)
        .help(label)
        .accessibilityLabel(Text(label))
    }
}
