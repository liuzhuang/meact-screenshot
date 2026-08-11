import SwiftUI
import AppKit

/// SwiftUI 对 `NSVisualEffectView` 的薄桥接，创建和更新阶段都保持材质、混合模式与 active 状态一致。
struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode

    /// 创建始终激活的原生材质视图，首次渲染即使用调用方配置。
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    /// SwiftUI 状态变化时同步材质和混合模式，不替换已有 AppKit 视图。
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
    }
}
