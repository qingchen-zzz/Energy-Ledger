import Foundation

/// 「帮我跟进」页的跟进方案卡片模型：内置的攒钱计划 / 预算守护与用户（或 AI）自定义方案共用同一结构。
/// AI 可通过动作协议 `update_plan` 创建或修改卡片（标题、说明、提示词、图标、统计文本），
/// 这是「攒钱计划/预算守护说明给 AI 可修改的接口」与「自定义方案框架」的统一实现。
/// 新增方案形态时只扩展本结构字段，卡片 UI 与存储逻辑无需改动。
struct FollowUpPlanItem: Codable, Identifiable, Equatable {
    /// 稳定 ID：内置方案固定为 savings / budget；自定义方案创建时生成；AI 按 id 定位更新。
    var id: String
    /// 图标：资产目录图名（如 SavingsMascot）或 SF Symbol 名（AI 可指定）。
    var icon: String
    var title: String
    var subtitle: String
    /// 说明文案（AI 可修改）。
    var detail: String
    /// 点击「开启」时发给 AI 的提示词（AI 可修改）。
    var prompt: String
    /// AI 最近一次按该方案算出的结果文本（如「本周共支出 ¥328」）；卡片上以「跟进结果」区块展示。
    var statsText: String?
    var statsUpdatedAt: Date?
    /// 内置方案只能被 AI 改文案，不能被删除；自定义方案可删除。
    var isBuiltin: Bool
    var createdAt: Date
    var updatedAt: Date
    /// true = 正在跟进（显示在页面上方「正在跟进」，右上角按钮为「关闭」）；nil/false = 为你推荐（下方，按钮为「开启」）。
    var isActive: Bool? = nil
    // MARK: 通知规则（AI 可通过 update_plan / set_reminder 修改；Optional 保证旧 JSON 兼容）
    /// true = 每笔匹配的支出都发本地通知（如「每次饮食花销都提醒」）。
    var notifyEachMatched: Bool?
    /// 匹配的分类名（与 matchKeywords 任一命中即算匹配；与 matchKeywords 均为空时匹配所有支出）。
    var matchCategoryName: String?
    /// 匹配的商户关键词列表。
    var matchKeywords: [String]?
    /// 周期性提醒；nil = 无提醒。
    var weeklyReminder: PlanWeeklyReminder?
}

/// 方案的周期性提醒配置（如「每周一 9 点提醒查看上周饮食花销」）。
struct PlanWeeklyReminder: Codable, Equatable {
    /// 1=周日 … 7=周六（与 DateComponents.weekday 一致）。
    var weekday: Int
    /// 提醒时刻（0-23）。
    var hour: Int
    /// 通知文案（AI 提供或默认）。
    var message: String
}

/// 跟进方案卡片的本地存储（UserDefaults JSON，key 版本化便于未来迁移）。
enum FollowUpPlanStore {
    static let storageKey = "com.energyledger.followUpPlans.v1"

    /// 内置方案种子：首次启动或数据缺失时补齐。说明文案一旦被 AI 更新即随 JSON 保存。
    static func defaultPlans() -> [FollowUpPlanItem] {
        let now = Date()
        return [
            FollowUpPlanItem(
                id: "savings",
                icon: "SavingsMascot",
                title: "攒钱计划",
                subtitle: "持续跟进 · 离目标更近一点",
                detail: "跟着你的攒钱计划，提醒该存的钱、跟进实际进度；进度落后时，一起想想怎么赶上。",
                prompt: "我想定个计划，把钱慢慢攒起来。",
                statsText: nil,
                statsUpdatedAt: nil,
                isBuiltin: true,
                createdAt: now,
                updatedAt: now
            ),
            FollowUpPlanItem(
                id: "budget",
                icon: "BudgetGuardMascot",
                title: "预算守护",
                subtitle: "持续守护 · 开支更有计划",
                detail: "跟进这个账本的预算和支出，结合剩余时间与必要开销，帮你调整花钱节奏，尽量避免超支。",
                prompt: "帮我控制开支，尽量别超预算。",
                statsText: nil,
                statsUpdatedAt: nil,
                isBuiltin: true,
                createdAt: now,
                updatedAt: now
            )
        ]
    }

    static func load() -> [FollowUpPlanItem] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let items = try? JSONDecoder().decode([FollowUpPlanItem].self, from: data),
              !items.isEmpty else {
            return defaultPlans()
        }
        // 兜底：旧数据缺内置项时补上（保留其余项与 AI 已改过的文案）。
        var result = items
        for builtin in defaultPlans() where !result.contains(where: { $0.id == builtin.id }) {
            let insertIndex = result.contains(where: { $0.id == "savings" }) ? min(1, result.count) : 0
            result.insert(builtin, at: insertIndex)
        }
        return result
    }

    static func save(_ items: [FollowUpPlanItem]) {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    /// 恢复默认（内置方案文案回到出厂、删除全部自定义方案）。
    static func reset() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }
}
