import Foundation
import UserNotifications
import SwiftData

/// 跟进方案通知框架：
/// 1. 每笔匹配支出的实时通知 —— 入账后由 TransactionService 调用 `notifyIfMatching`，
///    命中方案规则（分类 / 商户关键词）时发本地通知并汇总当日累计。
/// 2. 周期性提醒 —— `updateWeeklyReminder` 按方案配置注册 UNCalendarNotificationTrigger
///    （如每周一 9 点提醒查看上周统计）。
/// 通知只做提醒，点击后打开 App 由用户自行查看；不携带敏感账单全文。
enum PlanNotificationService {

    static let eachMatchedIdentifierPrefix = "plan.each."
    static let reminderIdentifierPrefix = "plan.reminder."

    /// 前台也展示 banner（记账常发生在 App 内，否则收不到提示）。静态持有保证 delegate 生命周期。
    static let foregroundPresenter = ForegroundPresenter()

    final class ForegroundPresenter: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter,
                                    willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .sound])
        }
    }

    static func activateForegroundPresentation() {
        UNUserNotificationCenter.current().delegate = foregroundPresenter
    }

    static func ensureAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        default:
            return false
        }
    }

    // MARK: - 每笔匹配支出通知

    /// 入账后调用（posted 才通知）。只对「今天」的支出发通知，避免批量导入历史账单时刷屏。
    static func notifyIfMatching(_ tx: Transaction, context: ModelContext) {
        activateForegroundPresentation()
        guard tx.type == .expense,
              tx.status == .posted || tx.status == .refunded,
              tx.amount > 0,
              Calendar.current.isDateInToday(tx.transactionDate) else { return }

        let plans = FollowUpPlanStore.load().filter { $0.notifyEachMatched == true }
        guard !plans.isEmpty else { return }

        let categoryNames = Dictionary(uniqueKeysWithValues: CategoryRepository.fetchAll(in: context).map { ($0.id, $0.name) })
        let categoryName = tx.categoryID.flatMap { categoryNames[$0] }
        let matchedPlans = plans.filter { matches($0, merchant: tx.merchant, categoryName: categoryName) }
        guard !matchedPlans.isEmpty else { return }

        // 当日累计（同一匹配口径），通知里给出上下文。
        let startOfDay = Calendar.current.startOfDay(for: Date())
        let todays = TransactionRepository.fetchAll(in: context).filter {
            $0.type == .expense && $0.amount > 0 &&
            ($0.status == .posted || $0.status == .refunded) &&
            $0.transactionDate >= startOfDay
        }

        for plan in matchedPlans {
            let matchedToday = todays.filter {
                matches(plan, merchant: $0.merchant, categoryName: $0.categoryID.flatMap { categoryNames[$0] })
            }
            let total = matchedToday.reduce(Decimal(0)) { $0 + $1.amount }
            let categoryText = categoryName ?? "未分类"
            let content = UNMutableNotificationContent()
            content.title = "「\(plan.title)」跟进"
            content.body = "\(categoryText) · \(tx.merchant) 支出 ¥\(AIAdvisorService.decimalString(tx.amount))，今日累计 \(matchedToday.count) 笔 ¥\(AIAdvisorService.decimalString(total))"
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "\(eachMatchedIdentifierPrefix)\(plan.id).\(tx.id.uuidString)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request)
        }
    }

    /// 匹配规则：给了分类则分类需命中；给了关键词则商户需命中任一；两者都未设置 = 匹配所有支出。
    static func matches(_ plan: FollowUpPlanItem, merchant: String, categoryName: String?) -> Bool {
        let category = plan.matchCategoryName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let keywords = (plan.matchKeywords ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let hasCategory = category != nil && !category!.isEmpty
        var hasCondition = false
        if hasCategory {
            hasCondition = true
            if (categoryName ?? "").caseInsensitiveCompare(category!) != .orderedSame { return false }
        }
        if !keywords.isEmpty {
            hasCondition = true
            guard keywords.contains(where: { merchant.localizedCaseInsensitiveContains($0) }) else { return false }
        }
        return hasCondition || (!hasCategory && keywords.isEmpty)
    }

    // MARK: - 周期性提醒

    /// 注册/取消方案的每周提醒。weekday 1=周日 … 7=周六；weeklyReminder 为 nil 时取消。
    static func updateWeeklyReminder(for plan: FollowUpPlanItem) async {
        activateForegroundPresentation()
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["\(reminderIdentifierPrefix)\(plan.id)"])
        guard let reminder = plan.weeklyReminder else { return }
        guard await ensureAuthorization() else { return }

        var components = DateComponents()
        components.weekday = max(1, min(7, reminder.weekday))
        components.hour = max(0, min(23, reminder.hour))
        components.minute = 0
        let content = UNMutableNotificationContent()
        content.title = "「\(plan.title)」定时提醒"
        content.body = reminder.message.isEmpty ? "该看看这期的跟进统计了。" : reminder.message
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        try? await center.add(UNNotificationRequest(
            identifier: "\(reminderIdentifierPrefix)\(plan.id)",
            content: content,
            trigger: trigger
        ))
    }
}
