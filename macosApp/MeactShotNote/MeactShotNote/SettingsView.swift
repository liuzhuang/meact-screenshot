import SwiftUI
import AppKit
import Carbon.HIToolbox
import StitcherKit
import UniformTypeIdentifiers

/// 用户设置的唯一编辑面：上传地址、自动拾取、登录项和快捷键分别写回现有服务使用的持久键。
struct SettingsView: View {
    @AppStorage("uploadUrl") private var uploadUrl: String = ""
    @AppStorage(CaptureHotkeyPreferences.modifiersKey) private var hotkeyModifiers: Int = CaptureHotkeyPreferences.defaultModifiers
    @AppStorage(CaptureHotkeyPreferences.keyCodeKey) private var hotkeyKeyCode: Int = CaptureHotkeyPreferences.defaultKeyCode
    @AppStorage(AppPreferences.autoPickRegionKey) private var autoPickRegion: Bool = AppPreferences.defaultAutoPickRegion
    @State private var isRecordingHotkey = false
    @State private var loginItemState = LoginItemManager.state
    @State private var isUpdatingLoginItem = false
    @State private var loginItemError: String?

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    Text("截屏助手设置")
                        .font(.title2)
                        .fontWeight(.semibold)

                    Text("配置上传服务、自动拾取和快捷键")
                        .foregroundColor(.secondary)
                }
                .padding(.bottom, 8)
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("上传服务地址")
                        .font(.headline)

                    TextField("", text: $uploadUrl)
                        .textFieldStyle(.roundedBorder)

                    Text("截图完成后会自动发送到这里")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section {
                UploadDiagnosticsView()
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("自动拾取区域", isOn: $autoPickRegion)

                    Text("按截屏快捷键时，自动预选鼠标附近的帖子区域；确认后再截图。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("开机自动启动", isOn: Binding(
                        get: { loginItemState.isEnabled },
                        set: setLaunchAtLogin
                    ))
                    .disabled(isUpdatingLoginItem)

                    Text(loginItemState.description)
                        .font(.caption)
                        .foregroundColor(loginItemState == .requiresApproval ? .orange : .secondary)
                }
            }

            Section {
                ScrollCaptureDiagnosticsView()
            }

            Section {
                AutoRegionDiagnosticsView()
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("截屏快捷键")
                        .font(.headline)

                    HStack {
                        Text(hotkeyDisplayString)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(isRecordingHotkey ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1))
                            .cornerRadius(6)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(isRecordingHotkey ? Color.accentColor : Color.clear, lineWidth: 2)
                            )

                        Button(isRecordingHotkey ? "取消" : "修改") {
                            isRecordingHotkey.toggle()
                        }
                        .buttonStyle(.bordered)
                    }

                    if isRecordingHotkey {
                        Text("请按下新的快捷键组合...")
                            .font(.caption)
                            .foregroundColor(.accentColor)
                    } else {
                        Text("点击「修改」后按下新的快捷键组合")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .background(
                HotkeyRecorderView(isRecording: $isRecordingHotkey) { modifiers, keyCode in
                    hotkeyModifiers = modifiers
                    hotkeyKeyCode = keyCode
                    isRecordingHotkey = false
                    // 通知 AppDelegate 更新快捷键
                    NotificationCenter.default.post(name: .hotkeyChanged, object: nil)
                }
            )
        }
        .formStyle(.grouped)
        .frame(
            width: SettingsWindowConfiguration.default.contentSize.width,
            height: SettingsWindowConfiguration.default.contentSize.height
        )
        .onAppear(perform: refreshLoginItemState)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginItemState()
        }
        .alert("自动启动设置失败", isPresented: Binding(
            get: { loginItemError != nil },
            set: { if !$0 { loginItemError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(loginItemError ?? "")
        }
    }


    private var hotkeyDisplayString: String {
        CaptureHotkeyPreferences.displayString(modifiers: hotkeyModifiers, keyCode: hotkeyKeyCode)
    }

    /// 从 `SMAppService` 重新读取真实状态，避免开关只反映本地期望值。
    private func refreshLoginItemState() {
        loginItemState = LoginItemManager.state
    }

    /// 串行提交注册变化，完成后刷新系统状态并展示可操作错误。
    private func setLaunchAtLogin(_ enabled: Bool) {
        isUpdatingLoginItem = true
        defer {
            refreshLoginItemState()
            isUpdatingLoginItem = false
        }

        do {
            try LoginItemManager.setEnabled(enabled)
        } catch {
            loginItemError = error.localizedDescription
        }
    }
}

// MARK: - 快捷键录制视图
/// AppKit 录制器只采集一次“修饰键 + 普通键”，再由设置页通知 AppDelegate 重注册 Carbon 热键。
struct HotkeyRecorderView: NSViewRepresentable {
    @Binding var isRecording: Bool
    var onHotkeyRecorded: (Int, Int) -> Void

    /// 创建可成为 first responder 的按键视图，并连接 SwiftUI binding 与回调。
    func makeNSView(context: Context) -> NSView {
        let view = HotkeyRecorderNSView()
        view.onHotkeyRecorded = onHotkeyRecorded
        context.coordinator.view = view
        return view
    }

    /// 录制开始时请求 first responder，结束时主动释放以恢复设置页键盘交互。
    func updateNSView(_ nsView: NSView, context: Context) {
        if let view = nsView as? HotkeyRecorderNSView {
            view.isRecording = isRecording
            if isRecording {
                view.window?.makeFirstResponder(view)
            }
        }
    }

    /// 保存 SwiftUI binding 和录制完成闭包，供 AppKit 视图回写。
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    class Coordinator {
        var view: HotkeyRecorderNSView?
    }
}

class HotkeyRecorderNSView: NSView {
    var isRecording = false
    var onHotkeyRecorded: ((Int, Int) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    /// 只接受带修饰键的普通键；Escape 取消，单独修饰键不会保存为无效快捷键。
    override func keyDown(with event: NSEvent) {
        guard isRecording else { return }

        // 确保有修饰键
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !mods.isEmpty else { return }

        onHotkeyRecorded?(Int(mods.rawValue), Int(event.keyCode))
    }
}

// MARK: - 通知名称
extension Notification.Name {
    static let hotkeyChanged = Notification.Name("hotkeyChanged")
}

enum AppPreferences {
    static let autoPickRegionKey = "autoPickRegion"
    static let defaultAutoPickRegion = true

    /// 区分“未设置”和显式关闭，首次运行使用产品默认自动拾取值。
    static func autoPickRegion(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: autoPickRegionKey) != nil else { return defaultAutoPickRegion }
        return defaults.bool(forKey: autoPickRegionKey)
    }
}
