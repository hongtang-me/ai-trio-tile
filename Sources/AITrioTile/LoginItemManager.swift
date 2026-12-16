import Foundation
import ServiceManagement

struct LoginItemSnapshot: Equatable, Sendable {
    let isEnabled: Bool
    let statusDescription: String
}

enum LoginItemManager {
    static var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var statusDescription: String {
        description(for: SMAppService.mainApp.status)
    }

    /// Reads `SMAppService.mainApp.status` once and derives both enabled state and localized description.
    /// Safe to invoke on a background queue to keep synchronous XPC off the main thread.
    static func currentSnapshot() -> LoginItemSnapshot {
        let current = SMAppService.mainApp.status
        return LoginItemSnapshot(
            isEnabled: current == .enabled,
            statusDescription: description(for: current)
        )
    }

    static func description(for status: SMAppService.Status) -> String {
        switch status {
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
    static func setEnabled(_ enabled: Bool) -> Result<LoginItemSnapshot, Error> {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return .success(currentSnapshot())
        } catch {
            return .failure(error)
        }
    }
}
