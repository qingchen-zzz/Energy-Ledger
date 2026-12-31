import Foundation
import AppIntents
import ActivityKit

/// 灵动岛「关闭」按钮：立即结束背面轻点记账的实时活动。
/// 同时被主 App 与 EnergyLedgerWidget 扩展编译，按钮才能在灵动岛里直接响应。
struct DismissBackTapActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "关闭灵动岛提示"
    static let description = IntentDescription("关闭背面轻点记账的灵动岛实时活动。")
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        if #available(iOS 16.2, *) {
            for activity in Activity<BackTapActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        return .result()
    }
}

/// 灵动岛「修改」按钮：结束实时活动并打开 App，进入最近一笔账单的编辑表单。
struct EditBackTapActivityIntent: AppIntent {
    static let title: LocalizedStringResource = "修改本次记录"
    static let description = IntentDescription("打开 Energy 记账，修改刚才识别的账单。")
    static let openAppWhenRun = true
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        if #available(iOS 16.2, *) {
            for activity in Activity<BackTapActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: BackTapEditRequest.defaultsKey)
        NotificationCenter.default.post(name: BackTapEditRequest.notification, object: nil)
        return .result()
    }
}

/// 「修改」按钮与 App 之间的约定：写入请求时间戳 + 广播通知，App 回到前台后消费。
enum BackTapEditRequest {
    static let notification = Notification.Name("com.energyledger.backtap.editLast")
    static let defaultsKey = "energyledger.backtap.editRequestedAt"

    /// 最近 15 秒内是否有未处理的「修改」请求。
    static func consumePending() -> Bool {
        let stamp = UserDefaults.standard.double(forKey: defaultsKey)
        guard stamp > 0 else { return false }
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        return Date().timeIntervalSince1970 - stamp < 15
    }
}
