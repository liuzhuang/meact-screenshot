import Foundation
import ServiceManagement

/// 登录项状态保留系统“等待用户批准”，不能把已注册但未批准误报为已启用。
enum LoginItemState {
    case disabled
    case enabled
    case requiresApproval
    case unavailable

    var isEnabled: Bool { self == .enabled }

    var description: String {
        switch self {
        case .disabled:
            return "关闭后，下次登录不会自动启动。"
        case .enabled:
            return "已加入系统登录项，下次登录会自动启动。"
        case .requiresApproval:
            return "已请求开启，需要在系统设置的登录项中允许。"
        case .unavailable:
            return "未加入系统登录项；若开启失败，请确认应用已安装在 /Applications。"
        }
    }
}

/// `SMAppService.mainApp` 的幂等封装；设置页只请求注册/注销，系统批准仍由用户在系统设置完成。
enum LoginItemManager {
    static var state: LoginItemState {
        switch SMAppService.mainApp.status {
        case .notRegistered:
            return .disabled
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .unavailable
        @unknown default:
            return .unavailable
        }
    }

    /// 仅在目标状态与系统当前状态不一致时注册或注销，避免重复调用产生无意义错误。
    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            guard state != .enabled else { return }
            try SMAppService.mainApp.register()
        } else {
            guard state != .disabled else { return }
            try SMAppService.mainApp.unregister()
        }
    }
}
