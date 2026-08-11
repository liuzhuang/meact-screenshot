import SwiftUI
import StitcherKit

/// 只展示拼接器提供的降采样预览；接受帧数增加时单次跟随底部，复制反馈采用最后一次操作生效。
struct ScrollPreviewView: View {
    var image: NSImage?
    var frameCount: Int
    var isStitching: Bool
    var statusHint: String?
    var shouldAutoScrollToBottom: Bool
    var onCopy: () -> Void

    @State private var showCopySuccess = false
    @State private var copyFeedbackState = TransientFlagState()
    private let bottomAnchorID = "scroll-preview-bottom"

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("长截屏预览")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer()

                Button(action: copyCurrentImage) {
                    Label(showCopySuccess ? "已复制" : "复制图片", systemImage: showCopySuccess ? "checkmark.circle.fill" : "doc.on.doc")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.borderless)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.primary.opacity(showCopySuccess ? 0.14 : 0.07))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
                .help(showCopySuccess ? "已复制到剪贴板" : "复制当前长截图")
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        if let image {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: ScrollPreviewResolution.logicalWidthPoints)
                        }

                        Color.clear
                            .frame(height: 1)
                            .id(bottomAnchorID)
                    }
                }
                .onAppear {
                    guard shouldAutoScrollToBottom else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo(bottomAnchorID, anchor: .bottom)
                    }
                }
            }
            .frame(width: ScrollPreviewResolution.logicalWidthPoints)
            .frame(maxHeight: 580)
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
            )

            if isStitching {
                HStack {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在拼接...")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            } else if let statusHint {
                Text(statusHint)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.orange)
            } else {
                Text("已获 \(frameCount) 帧")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(VisualEffectView(material: .hudWindow, blendingMode: .behindWindow).clipShape(RoundedRectangle(cornerRadius: 10)))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.24), radius: 14, x: 0, y: 8)
    }

    /// 调用控制器复制当前全分辨率结果，并以 Token 保护短暂成功反馈。
    private func copyCurrentImage() {
        onCopy()
        let token = copyFeedbackState.show()
        showCopySuccess = copyFeedbackState.isActive
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard copyFeedbackState.shouldReset(token: token) else { return }
            showCopySuccess = copyFeedbackState.isActive
        }
    }
}
