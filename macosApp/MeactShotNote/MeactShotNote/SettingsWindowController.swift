import Cocoa
import SwiftUI
import StitcherKit

/// 复用同一个设置窗口实例；恢复 autosave 位置并使用当前默认内容尺寸，首次打开时才居中。
class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    private init() {}

    /// 首次调用创建窗口并恢复位置，后续调用复用实例并激活应用。
    func showWindow() {
        if window == nil {
            let configuration = SettingsWindowConfiguration.default
            let settingsView = SettingsView()
            let hostingController = NSHostingController(rootView: settingsView)

            window = NSWindow(contentViewController: hostingController)
            window?.title = configuration.title
            window?.styleMask = configuration.styleMask
            window?.isReleasedWhenClosed = configuration.releasesWhenClosed
            window?.setFrameAutosaveName(configuration.frameAutosaveName)
            let restoredFrame = window?.setFrameUsingName(configuration.frameAutosaveName) == true
            window?.setContentSize(configuration.contentSize)
            if !restoredFrame {
                window?.center()
            }
        }

        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
