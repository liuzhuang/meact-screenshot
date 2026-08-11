import AppKit

/// 统一快捷键的 UserDefaults 存储、Cocoa 修饰键位图和 Carbon keyCode 展示，避免注册值与设置页文案分叉。
public enum CaptureHotkeyPreferences {
    public static let modifiersKey = "hotkeyModifiers"
    public static let keyCodeKey = "hotkeyKeyCode"

    public static let controlModifier = Int(NSEvent.ModifierFlags.control.rawValue)
    public static let optionModifier = Int(NSEvent.ModifierFlags.option.rawValue)
    public static let shiftModifier = Int(NSEvent.ModifierFlags.shift.rawValue)
    public static let commandModifier = Int(NSEvent.ModifierFlags.command.rawValue)

    public static let defaultModifiers = controlModifier
    public static let defaultKeyCode = 0
    public static var defaultDisplayString: String {
        displayString(modifiers: defaultModifiers, keyCode: defaultKeyCode)
    }

    /// 未持久化修饰键时返回产品默认值，避免 `integer(forKey:)` 的零值改变默认快捷键。
    public static func storedModifiers(in defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: modifiersKey) != nil else { return defaultModifiers }
        return defaults.integer(forKey: modifiersKey)
    }

    /// 未持久化 keyCode 时返回默认 A 键对应值，已保存的零值仍被视为合法配置。
    public static func storedKeyCode(in defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: keyCodeKey) != nil else { return defaultKeyCode }
        return defaults.integer(forKey: keyCodeKey)
    }

    /// 按 macOS 惯例拼接修饰键符号与 Carbon keyCode 的可读键名。
    public static func displayString(modifiers: Int, keyCode: Int) -> String {
        var parts: [String] = []
        let flags = NSEvent.ModifierFlags(rawValue: UInt(modifiers))

        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option) { parts.append("⌥") }
        if flags.contains(.shift) { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }

        parts.append(keyName(for: keyCode))
        return parts.joined()
    }

    /// 将设置页可能录制的 Carbon keyCode 映射为显示字符，未知键保留数值便于诊断。
    public static func keyName(for keyCode: Int) -> String {
        keyNames[keyCode] ?? "?"
    }

    private static let keyNames: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
        8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
        16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
        23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
        31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K",
        45: "N", 46: "M"
    ]
}
