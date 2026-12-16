import Foundation
import ServiceManagement

enum LoginItemManager {
    static var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var statusDescription: String {
        switch SMAppService.mainApp.status {
        case .enabled:
            return "已开启开机自启"
        case .requiresApproval:
            return "请在「系统设置 → 通用 → 登录项」中批准"
        case .notRegistered:
            return "未开启"
        case .notFound:
            return "仅从 .app 安装包运行时支持开机自启"
        @unknown default:
            return "未知状态"
        }
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Result<Bool, Error> {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return .success(SMAppService.mainApp.status == .enabled)
        } catch {
            return .failure(error)
        }
    }
}
