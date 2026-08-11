import Foundation

/// 将权限探测结果映射为菜单栏的短暂反馈；已授权不返回状态，避免覆盖正常截屏图标。
public enum ScreenCapturePermissionPresentation {
    public enum Status {
        case granted
        case prompted
        case denied
    }

    public struct StatusFeedback: Equatable {
        public let symbolName: String
        public let description: String
    }

    /// 为等待授权和拒绝状态返回图标文案；授权成功用 `nil` 表示恢复默认状态项。
    public static func statusFeedback(for status: Status) -> StatusFeedback? {
        switch status {
        case .granted:
            return nil
        case .prompted:
            return StatusFeedback(symbolName: "hourglass", description: "等待屏幕录制授权")
        case .denied:
            return StatusFeedback(symbolName: "exclamationmark.triangle.fill", description: "需要屏幕录制权限")
        }
    }
}
