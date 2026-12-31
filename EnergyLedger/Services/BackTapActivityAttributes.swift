import Foundation
import ActivityKit

/// 灵动岛 / 锁屏实时活动：背面轻点触发的截屏识别与记账状态。
/// 该模型同时被主 App 与 EnergyLedgerWidget 扩展编译，因此只依赖 Foundation 与 ActivityKit。
struct BackTapActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// recognizing / saved / review / failed
        var phase: String
        var title: String
        var detail: String
        var amountText: String
    }

    var trigger: String
    var startedAt: Date
}

/// 灵动岛实时活动统一调度（主 App 侧调用）。
enum BackTapLiveActivity {
    static var isSupported: Bool {
        if #available(iOS 16.2, *) {
            return ActivityAuthorizationInfo().areActivitiesEnabled
        }
        return false
    }

    @discardableResult
    @available(iOS 16.2, *)
    static func start(trigger: String, title: String, detail: String) -> Activity<BackTapActivityAttributes>? {
        guard isSupported else { return nil }
        let attributes = BackTapActivityAttributes(trigger: trigger, startedAt: Date())
        let state = BackTapActivityAttributes.ContentState(
            phase: "recognizing",
            title: title,
            detail: detail,
            amountText: "识别中"
        )
        let content = ActivityContent(state: state, staleDate: nil)
        do {
            let activity: Activity<BackTapActivityAttributes>
            if #available(iOS 18.0, *) {
                activity = try Activity.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil,
                    style: .standard
                )
            } else {
                activity = try Activity.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
            }
            return activity
        } catch {
            return nil
        }
    }

    @available(iOS 16.2, *)
    static func update(_ activity: Activity<BackTapActivityAttributes>?,
                       phase: String, title: String, detail: String, amountText: String) {
        guard let activity else { return }
        let state = BackTapActivityAttributes.ContentState(
            phase: phase,
            title: title,
            detail: detail,
            amountText: amountText
        )
        Task {
            await activity.update(using: state)
        }
    }

    @available(iOS 16.2, *)
    static func end(_ activity: Activity<BackTapActivityAttributes>?, delay: TimeInterval = 4) {
        guard let activity else { return }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            await activity.end(dismissalPolicy: .after(Date().addingTimeInterval(1)))
        }
    }
}
