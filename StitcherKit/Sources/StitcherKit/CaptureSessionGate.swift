import Foundation

/// 用会话 Token 同时阻止重复启动，并让上一轮截屏的异步回调无法写入新会话状态。
public struct CaptureSessionGate {
    public struct Token: Equatable, Sendable {
        fileprivate let id: UUID
    }

    private var isActive = false
    public private(set) var currentToken: Token?

    public init() {}

    /// 仅在无活动会话时生成新 Token；重复菜单点击或热键直接返回失败。
    public mutating func begin() -> Bool {
        guard !isActive else { return false }
        isActive = true
        currentToken = Token(id: UUID())
        return true
    }

    /// 同时清除活动标记和 Token，使所有已派发异步任务立即失效。
    public mutating func end() {
        isActive = false
        currentToken = nil
    }

    /// 只有会话仍活动且 Token 与当前轮一致时才允许异步结果写回。
    public func accepts(_ token: Token) -> Bool {
        isActive && currentToken == token
    }
}
