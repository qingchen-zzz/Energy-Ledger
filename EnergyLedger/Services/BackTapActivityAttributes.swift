import Foundation
import ActivityKit

/// 真实系统灵动岛 / 锁屏实时活动（ActivityKit Live Activity）的数据模型。
/// 该模型同时被主 App 与 EnergyLedgerWidget 扩展编译，因此只依赖 Foundation 与 ActivityKit。
struct BackTapActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// recognizing / saved / review / duplicate / ignored / failed / album
        var phase: String
        /// 灵动岛展开态与锁屏卡片的主文案（如「¥12.90 · 花小小新疆炒米粉」）。
        var title: String
        /// 次文案（时间戳「2027.01.01 01:08」或补充说明）。
        var subtitle: String
        /// 识别出的消费类型（分类名），展示在展开态次行；空字符串表示未识别。
        var categoryText: String
        /// 紧凑态里用于无障碍播报的金额文本。
        var amountText: String
        /// 紧凑态右侧圆环进度 0...1。
        var progress: Double
    }

    /// 触发来源：双击背面 · 截屏记账 / 三击背面 · 相册记账
    var trigger: String
    var startedAt: Date
}

/// 实时活动统一调度（主 App 侧调用）。
enum BackTapLiveActivity {
    static var isSupported: Bool {
        if #available(iOS 16.2, *) {
            return ActivityAuthorizationInfo().areActivitiesEnabled
        }
        return false
    }

    @discardableResult
    @available(iOS 16.2, *)
    static func start(trigger: String,
                      phase: String,
                      title: String,
                      subtitle: String,
                      categoryText: String = "",
                      amountText: String,
                      progress: Double) -> Activity<BackTapActivityAttributes>? {
        guard isSupported else { return nil }
        // 先结束旧的同类型活动，避免灵动岛里堆叠多个卡片。
        for old in Activity<BackTapActivityAttributes>.activities {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
        let attributes = BackTapActivityAttributes(trigger: trigger, startedAt: Date())
        let state = BackTapActivityAttributes.ContentState(
            phase: phase,
            title: title,
            subtitle: subtitle,
            categoryText: categoryText,
            amountText: amountText,
            progress: progress
        )
        let content = ActivityContent(state: state, staleDate: nil, relevanceScore: 100)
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
                       phase: String,
                       title: String,
                       subtitle: String,
                       categoryText: String = "",
                       amountText: String,
                       progress: Double,
                       alert: String? = nil) {
        guard let activity else { return }
        let state = BackTapActivityAttributes.ContentState(
            phase: phase,
            title: title,
            subtitle: subtitle,
            categoryText: categoryText,
            amountText: amountText,
            progress: progress
        )
        let content = ActivityContent(state: state, staleDate: nil, relevanceScore: 100)
        Task {
            if let alert, !alert.isEmpty {
                // 带 alert 更新：系统会把灵动岛短暂展开并弹出横幅（结果出来时的“弹出”靠它；
                // 只更新内容时灵动岛多数时候只是角落的小圆环，看不见文案）。
                let configuration = AlertConfiguration(
                    title: LocalizedStringResource(stringLiteral: "Energy 记账"),
                    body: LocalizedStringResource(stringLiteral: alert),
                    sound: .default
                )
                await activity.update(content, alertConfiguration: configuration)
            } else {
                await activity.update(content)
            }
        }
    }

    /// 立即结束实时活动（灵动岛随即收起，锁屏卡片也一并移除）。
    @available(iOS 16.2, *)
    static func end(_ activity: Activity<BackTapActivityAttributes>?) {
        guard let activity else { return }
        Task {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
