import Foundation

/// 用递增 Token 保护短暂布尔反馈，较早的延时复位不能清除后来再次触发的状态。
public struct TransientFlagState {
    public private(set) var isActive = false
    private var activeToken = UUID()

    public init() {}

    @discardableResult
    /// 激活状态并返回本轮唯一 Token，供对应延时复位校验。
    public mutating func show() -> UUID {
        let token = UUID()
        activeToken = token
        isActive = true
        return token
    }

    /// 仅当前 Token 可以清除状态；过期计时器返回 `false` 且不写状态。
    public mutating func shouldReset(token: UUID) -> Bool {
        guard token == activeToken else { return false }
        isActive = false
        return true
    }
}
