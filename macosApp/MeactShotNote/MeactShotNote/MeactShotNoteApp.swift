import SwiftUI
import StitcherKit
import Carbon

/// 菜单栏应用入口；不创建常规主窗口，设置和截屏窗口均由各自控制器按需显示。
@main
struct MeactShotNoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            SettingsView()
        }
    }
}

/// 管理唯一状态项、Carbon 全局快捷键和权限重启流程，并用瞬时 Token 防止旧提示覆盖新状态。
class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) var shared: AppDelegate?

    private let defaultStatusSymbolName = "viewfinder"
    private let defaultStatusDescription = "截屏助手"
    private var transientStatusState = TransientStatusState(defaultSymbolName: "viewfinder")
    private var permissionWindowController: ScreenCapturePermissionWindowController?
    private var permissionRelaunchWatcherStarted = false

    var statusItem: NSStatusItem!

    /// 建立菜单栏入口、加载持久快捷键并处理仅供自动化使用的启动参数。
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        // 状态项同时接收左右键：左键开始截屏，右键临时挂载应用菜单。
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.image = defaultStatusImage()
            button.toolTip = defaultStatusDescription
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        // accessory 模式隐藏 Dock 图标，菜单栏状态项是应用唯一常驻入口。
        NSApp.setActivationPolicy(.accessory)

        // 注册 UserDefaults 中当前快捷键；管理器会先注销旧 Carbon 引用。
        setupHotkey()

        // 设置页保存后重新注册，确保展示值与系统实际监听值同步。
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hotkeyDidChange),
            name: .hotkeyChanged,
            object: nil
        )

        if ProcessInfo.processInfo.arguments.contains("--show-screen-permission-help"),
           !CGPreflightScreenCaptureAccess() {
            DispatchQueue.main.async {
                self.showScreenCapturePermissionHint()
            }
        }

        let arguments = ProcessInfo.processInfo.arguments
        if let modelIndex = arguments.firstIndex(of: "--e2e-feed-card-model"),
           arguments.indices.contains(modelIndex + 1) {
            let imagePath = arguments[modelIndex + 1]
            DispatchQueue.global(qos: .userInitiated).async {
                self.runFeedCardModelForE2E(imagePath: imagePath)
            }
            return
        }
        if let exportIndex = arguments.firstIndex(of: "--e2e-export-screen"),
           arguments.indices.contains(exportIndex + 2) {
            let displayName = arguments[exportIndex + 1]
            let outputPath = arguments[exportIndex + 2]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                self.exportScreenForE2E(displayName: displayName, outputPath: outputPath)
            }
            return
        }
        if arguments.contains("--e2e-auto-pick-after-launch")
            || arguments.contains("--e2e-area-capture-after-launch") {
            let autoPickRegion = arguments.contains("--e2e-auto-pick-after-launch")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                self.startAreaCapture(autoPickRegion: autoPickRegion)
            }
        }
    }

    /// E2E 专用：对给定窗口图片执行应用内 Core ML 推理，并输出全部展示候选。
    nonisolated private func runFeedCardModelForE2E(imagePath: String) {
        do {
            guard let image = NSImage(contentsOfFile: imagePath),
                  let cgImage = image.cgImage(
                    forProposedRect: nil,
                    context: nil,
                    hints: nil
                  ) else {
                throw NSError(
                    domain: "FeedCardModelE2E",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "无法读取图片：\(imagePath)"]
                )
            }

            let started = CFAbsoluteTimeGetCurrent()
            let results = try FeedCardRegionPredictor.predict(
                cgImage: cgImage,
                targetSize: CGSize(width: cgImage.width, height: cgImage.height)
            )
            let payload: [String: Any] = [
                "durationMs": (CFAbsoluteTimeGetCurrent() - started) * 1000,
                "count": results.count,
                "detections": results.map { result in
                    [
                        "confidence": result.confidence,
                        "rectBottomLeftXYXY": [
                            result.rect.minX,
                            result.rect.minY,
                            result.rect.maxX,
                            result.rect.maxY
                        ]
                    ] as [String: Any]
                }
            ]
            let data = try JSONSerialization.data(
                withJSONObject: payload,
                options: [.prettyPrinted, .sortedKeys]
            )
            print(String(decoding: data, as: UTF8.self))
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        } catch {
            fputs("e2e-feed-card-model: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    /// E2E 专用：按显示器名称截取整屏并写到显式路径，不进入交互式截屏流程。
    private func exportScreenForE2E(displayName: String, outputPath: String) {
        guard let screen = NSScreen.screens.first(where: { $0.localizedName == displayName }),
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            fputs("e2e-export-screen: display not found: \(displayName)\n", stderr)
            exit(1)
        }

        ScreenCapture.shared.captureFullScreen(
            scale: screen.backingScaleFactor,
            displayID: displayID
        ) { result in
            do {
                let data = try result.get()
                try data.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
                print("e2e-export-screen=\(outputPath) scale=\(screen.backingScaleFactor)")
                NSApp.terminate(nil)
            } catch {
                fputs("e2e-export-screen: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
    }

    /// 把 Cocoa 修饰键转换为 Carbon 掩码后注册当前持久快捷键。
    private func setupHotkey() {
        // 从 UserDefaults 读取快捷键配置
        let defaults = UserDefaults.standard

        // 默认值: Control + A
        let cocoaModifiers = UInt(CaptureHotkeyPreferences.storedModifiers(in: defaults))
        let targetKeyCode = CaptureHotkeyPreferences.storedKeyCode(in: defaults)

        // 将 Cocoa 修饰符转换为 Carbon
        var carbonModifiers: UInt32 = 0
        let flags = NSEvent.ModifierFlags(rawValue: cocoaModifiers)
        if flags.contains(.control) { carbonModifiers |= UInt32(controlKey) }
        if flags.contains(.option) { carbonModifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { carbonModifiers |= UInt32(shiftKey) }
        if flags.contains(.command) { carbonModifiers |= UInt32(cmdKey) }

        ShortcutManager.shared.register(keyCode: targetKeyCode, modifiers: carbonModifiers) {
            DispatchQueue.main.async {
                self.startAreaCapture(autoPickRegion: AppPreferences.autoPickRegion())
            }
        }
    }


    @objc private func hotkeyDidChange() {
        setupHotkey()
    }

    @objc func startAreaCapture() {
        startAreaCapture(autoPickRegion: false)
    }

    /// 先完成权限状态机，再启动普通或自动拾取区域截屏。
    private func startAreaCapture(autoPickRegion: Bool) {
        ScreenCapture.shared.checkAndRequestPermission { permissionStatus in
            self.handleScreenCapturePermissionStatus(permissionStatus) {
                CaptureWindowController.shared.startCapture(autoPickRegion: autoPickRegion)
            }
        }
    }

    /// 授权后执行截屏；等待或拒绝时仅更新提示，并在需要时展示权限引导。
    func handleScreenCapturePermissionStatus(
        _ permissionStatus: ScreenCapturePermissionStatus,
        onGranted: () -> Void
    ) {
        switch permissionStatus {
        case .granted:
            onGranted()
        case .prompted:
            showPermissionStatusFeedback(for: .prompted)
        case .denied:
            showPermissionStatusFeedback(for: .denied)
            showScreenCapturePermissionHint()
        }
    }

    /// 将权限状态映射为菜单栏短暂图标，不覆盖已授权时的默认状态。
    private func showPermissionStatusFeedback(for status: ScreenCapturePermissionPresentation.Status) {
        guard let feedback = ScreenCapturePermissionPresentation.statusFeedback(for: status) else { return }
        showTransientStatusIcon(feedback.symbolName, description: feedback.description, duration: 2.4)
    }

    /// 展示可拖入系统设置的权限说明面板，并开始观察用户是否离开设置应用。
    func showScreenCapturePermissionHint() {
        startPermissionRelaunchWatcher()
        openScreenRecordingSettingsPane()

        if permissionWindowController == nil {
            permissionWindowController = ScreenCapturePermissionWindowController()
        }
        permissionWindowController?.showWindow(nil)
        permissionWindowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 用户完成系统设置操作后通过独立 helper 重新启动应用，使 TCC 状态在新进程生效。
    private func startPermissionRelaunchWatcher() {
        guard !permissionRelaunchWatcherStarted else { return }
        permissionRelaunchWatcherStarted = true

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.environment = [
            "SCREENSHOT_APP_PID": "\(ProcessInfo.processInfo.processIdentifier)",
            "SCREENSHOT_APP_PATH": Bundle.main.bundleURL.path
        ]
        process.arguments = [
            "-c",
            """
            while kill -0 "$SCREENSHOT_APP_PID" 2>/dev/null; do sleep 0.5; done
            sleep 1
            open "$SCREENSHOT_APP_PATH"
            """
        ]
        try? process.run()
    }

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            showStatusMenu()
        } else {
            startAreaCapture()
        }
    }

    /// 右键时临时构建状态菜单，关闭后恢复按钮的左/右键处理。
    private func showStatusMenu() {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "设置", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.showWindow()
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    /// 显示有时限的状态项图标，并用 Token 阻止旧定时器提前恢复默认图标。
    func showTransientStatusIcon(
        _ symbolName: String,
        description: String,
        duration: TimeInterval = 1.8
    ) {
        guard let button = statusItem?.button else { return }

        let token = transientStatusState.show(symbolName: symbolName)
        button.image = statusImage(symbolName: symbolName, accessibilityDescription: description)
        button.toolTip = description

        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, let button = self.statusItem?.button else { return }
            guard self.transientStatusState.shouldReset(token: token) else { return }
            button.image = self.defaultStatusImage()
            button.toolTip = self.defaultStatusDescription
        }
    }

    /// 默认入口使用紧凑的加粗取景框，增强辨识度但不放大到超过相邻菜单栏图标。
    private func defaultStatusImage() -> NSImage? {
        statusImage(
            symbolName: defaultStatusSymbolName,
            accessibilityDescription: defaultStatusDescription
        )?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 13, weight: .black)
        )
    }

    /// 创建模板化 SF Symbol 状态图，并附带 VoiceOver 可读描述。
    private func statusImage(symbolName: String, accessibilityDescription: String) -> NSImage? {
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription)
        image?.isTemplate = true
        return image
    }

}

/// 直接打开系统设置的屏幕录制隐私页；无法打开专用 URL 时回退到隐私设置首页。
private func openScreenRecordingSettingsPane() {
    let urls = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    ]

    for value in urls {
        guard let url = URL(string: value) else { continue }
        if NSWorkspace.shared.open(url) { return }
    }
}

private final class ScreenCapturePermissionWindowController: NSWindowController {
    init() {
        let contentView = ScreenCapturePermissionView()
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 220),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        window.title = "授予屏幕录制权限"
        window.contentView = contentView
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.level = .floating
        window.center()

        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }
}

private final class ScreenCapturePermissionView: NSView {
    private let appURL = Bundle.main.bundleURL

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 360, height: 220))
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        let iconView = DraggableAppIconView(appURL: appURL)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.toolTip = "拖动到系统设置的权限列表"

        let title = NSTextField(labelWithString: "把图标拖到权限列表")
        title.font = .boldSystemFont(ofSize: 16)
        title.alignment = .center

        let detail = NSTextField(wrappingLabelWithString: "系统设置已打开。将下面的 MeactShotNote 图标拖到“屏幕与系统音频录制”列表，然后开启开关。")
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center

        let button = NSButton(title: "打开系统设置", target: self, action: #selector(openSettings))
        button.bezelStyle = .rounded

        let stack = NSStackView(views: [title, detail, iconView, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 64),
            iconView.heightAnchor.constraint(equalToConstant: 64)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    @objc private func openSettings() {
        openScreenRecordingSettingsPane()
    }
}

private final class DraggableAppIconView: NSImageView, NSDraggingSource {
    private let appURL: URL

    init(appURL: URL) {
        self.appURL = appURL
        super.init(frame: .zero)
        image = NSWorkspace.shared.icon(forFile: appURL.path)
        imageScaling = .scaleProportionallyUpOrDown
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// 开始拖拽应用图标文件，使用户可按系统要求手动拖入权限列表。
    override func mouseDown(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    /// 声明拖拽结束后不执行源文件移动，应用包只作为权限设置的引用。
    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        .copy
    }
}
