import Foundation

/// 菜单栏短暂图标采用最后写入生效语义，只有当前 Token 的定时器可以恢复默认图标。
public struct TransientStatusState {
    public let defaultSymbolName: String
    public private(set) var currentSymbolName: String
    private var activeToken = UUID()

    public init(defaultSymbolName: String) {
        self.defaultSymbolName = defaultSymbolName
        self.currentSymbolName = defaultSymbolName
    }

    @discardableResult
    /// 切换到临时图标并生成复位 Token，后续提示会使此前 Token 失效。
    public mutating func show(symbolName: String) -> UUID {
        let token = UUID()
        activeToken = token
        currentSymbolName = symbolName
        return token
    }

    /// 只有最新提示的 Token 能恢复默认图标，避免旧计时器覆盖新反馈。
    public mutating func shouldReset(token: UUID) -> Bool {
        guard token == activeToken else { return false }
        currentSymbolName = defaultSymbolName
        return true
    }
}
