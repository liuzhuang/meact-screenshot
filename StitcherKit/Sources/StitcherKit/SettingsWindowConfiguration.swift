import AppKit

/// 设置窗口的稳定原生配置；固定 autosave 名称使关闭重开后仍恢复用户调整过的位置与大小。
public struct SettingsWindowConfiguration {
    public let title: String
    public let contentSize: NSSize
    public let styleMask: NSWindow.StyleMask
    public let frameAutosaveName: String
    public let releasesWhenClosed: Bool

    public static let `default` = SettingsWindowConfiguration(
        title: "截屏助手设置",
        contentSize: NSSize(width: 520, height: 560),
        styleMask: [.titled, .closable, .miniaturizable],
        frameAutosaveName: "MeactShotNote.SettingsWindow",
        releasesWhenClosed: false
    )
}
