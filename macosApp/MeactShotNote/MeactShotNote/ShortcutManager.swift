import Cocoa
import Carbon

/// 维护应用唯一 Carbon 全局热键；重新注册前先释放旧引用，事件处理器只转发当前闭包。
class ShortcutManager {
    static let shared = ShortcutManager()

    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyID = EventHotKeyID(signature: 0x53534150, id: 1)
    var triggeredAction: (() -> Void)?

    /// 先注销旧热键，再向应用事件目标注册新 Carbon 组合；注册失败时不保留无效引用。
    func register(keyCode: Int, modifiers: UInt32, action: @escaping () -> Void) {
        unregister()
        triggeredAction = action

        var newHotKeyRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(keyCode),
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &newHotKeyRef
        )

        guard status == noErr else { return }
        hotKeyRef = newHotKeyRef
        setupHotKeyHandler()
    }

    /// 注销当前 Carbon 引用并清空回调，确保设置变更后旧组合不再触发。
    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    /// 安装应用级 Carbon handler，只处理匹配当前热键 ID 的 pressed 事件。
    private func setupHotKeyHandler() {
        var eventHandler: EventHandlerRef?
        let eventSpec = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))]

        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ -> OSStatus in
                ShortcutManager.shared.triggeredAction?()
                return noErr
            },
            eventSpec.count,
            eventSpec,
            nil,
            &eventHandler
        )
    }
}
