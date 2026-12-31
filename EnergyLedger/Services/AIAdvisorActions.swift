import Foundation
import SwiftData

/// AI 动作协议：AI 回复末尾可附加一个 ```json 代码块（或裸 JSON 对象），
/// 形如 {"actions": [...]}，App 解析后在本地执行。这是「接上 API 后 AI 能批量新增/删除/修改账单、
/// 归纳结果写回跟进卡片」的统一框架——扩展新的动作类型只需在 `AIAdvisorAction` 与
/// `parseSingle` 中各加一个分支，UI 无需改动。
///
/// 支持的动作：
/// - update_plan      创建/更新跟进方案卡片（含攒钱计划、预算守护的说明文案修改、通知规则）
/// - plan_stats       把 AI 的统计/归纳结果写回指定卡片显示
/// - set_reminder     给方案设置/取消每周定时提醒（如每周一 9 点提醒查看上周统计）
/// - add_transactions 批量新增账单（单次最多 50 条）
/// - update_transaction 按 id 修改账单字段
/// - delete_transactions 按 id 申请批量删除（必须经用户确认后才执行，App 绝不静默删账单）
enum AIAdvisorAction {
    case updatePlan(id: String?, title: String?, subtitle: String?, detail: String?, prompt: String?, icon: String?,
                    notifyEach: Bool?, matchCategory: String?, matchKeywords: [String]?)
    case planStats(planID: String, text: String)
    case setReminder(planID: String, weekday: Int, hour: Int, message: String?)
    case addTransactions([AIBillDraft])
    case updateTransaction(id: UUID, amount: Decimal?, merchant: String?, categoryName: String?, dateText: String?, remark: String?)
    case deleteTransactions(ids: [UUID], reason: String?)
}

/// AI 新增账单的单条草稿。金额/商户缺失或非法时整条丢弃并在结果中说明。
struct AIBillDraft {
    var amount: Decimal
    var type: TransactionType
    var merchant: String
    var categoryName: String?
    var date: Date
    var remark: String?
}

/// 动作执行结果：appliedNotes 汇总已执行的内容展示给用户；pendingDeletion 需用户确认后删除。
struct AIActionExecutionResult {
    var appliedNotes: [String] = []
    var pendingDeletion: [Transaction] = []
    var pendingDeletionReason: String?

    var hasChanges: Bool { !appliedNotes.isEmpty || !pendingDeletion.isEmpty }
}

enum AIAdvisorActionExecutor {

    /// 单次批量入账上限，防止 AI 输出失控写爆账本。
    static let maxBatchSize = 50

    // MARK: - 解析

    /// 从 AI 回复文本中提取动作 JSON。识别顺序：最后一个 ```json 代码块 → 裸 JSON 对象（actions 键）。
    static func parseActions(from reply: String) -> [AIAdvisorAction] {
        var candidates: [String] = []
        if let range = reply.range(of: "```json") {
            let tail = reply[range.upperBound...]
            if let end = tail.range(of: "```") {
                candidates.append(String(tail[..<end.lowerBound]))
            }
        }
        // 兜底：找最后一个以 {"actions" 开头的花括号平衡段
        if let range = reply.range(of: "{\"actions\"", options: .backwards) {
            let tail = String(reply[range.lowerBound...])
            if let json = balancedJSONObject(tail) {
                candidates.append(json)
            }
        }
        for candidate in candidates.reversed() {
            if let actions = decode(candidate) { return actions }
        }
        return []
    }

    /// 提取从首个 `{` 开始的花括号平衡 JSON 字符串（容忍 AI 输出多余文字）。
    private static func balancedJSONObject(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < text.endIndex {
            let ch = text[index]
            if escaped {
                escaped = false
            } else if ch == "\\" && inString {
                escaped = true
            } else if ch == "\"" {
                inString.toggle()
            } else if !inString {
                if ch == "{" { depth += 1 }
                if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(text[start...index])
                    }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private static func decode(_ jsonText: String) -> [AIAdvisorAction]? {
        guard let data = jsonText.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["actions"] as? [[String: Any]] else { return nil }
        let actions = list.compactMap(parseSingle)
        return actions.isEmpty ? nil : actions
    }

    private static func parseSingle(_ dict: [String: Any]) -> AIAdvisorAction? {
        guard let type = dict["type"] as? String else { return nil }
        switch type {
        case "update_plan":
            return .updatePlan(
                id: dict["id"] as? String,
                title: dict["title"] as? String,
                subtitle: dict["subtitle"] as? String,
                detail: dict["detail"] as? String,
                prompt: dict["prompt"] as? String,
                icon: dict["icon"] as? String,
                notifyEach: (dict["notify_each"] as? NSNumber)?.boolValue,
                matchCategory: dict["match_category"] as? String,
                matchKeywords: keywordList(from: dict["match_keywords"])
            )
        case "plan_stats":
            guard let planID = dict["plan_id"] as? String,
                  let text = dict["text"] as? String else { return nil }
            return .planStats(planID: planID, text: text)
        case "set_reminder":
            guard let planID = dict["plan_id"] as? String else { return nil }
            let weekday = (dict["weekday"] as? NSNumber)?.intValue ?? 0
            let hour = (dict["hour"] as? NSNumber)?.intValue ?? 9
            return .setReminder(planID: planID, weekday: weekday, hour: hour, message: dict["message"] as? String)
        case "add_transactions":
            guard let list = dict["transactions"] as? [[String: Any]] else { return nil }
            let drafts = list.prefix(maxBatchSize).compactMap(billDraft(from:))
            guard !drafts.isEmpty else { return nil }
            return .addTransactions(Array(drafts))
        case "update_transaction":
            guard let idText = dict["id"] as? String, let id = UUID(uuidString: idText) else { return nil }
            let amount = (dict["amount"] as? NSNumber).flatMap { Decimal(string: $0.stringValue) }
                ?? Decimal(string: dict["amount"] as? String ?? "")
            return .updateTransaction(
                id: id,
                amount: amount,
                merchant: dict["merchant"] as? String,
                categoryName: dict["category"] as? String,
                dateText: dict["date"] as? String,
                remark: dict["remark"] as? String
            )
        case "delete_transactions":
            let ids = ((dict["ids"] as? [Any]) ?? []).compactMap { ($0 as? String).flatMap(UUID.init(uuidString:)) }
            guard !ids.isEmpty else { return nil }
            return .deleteTransactions(ids: ids, reason: dict["reason"] as? String)
        default:
            return nil
        }
    }

    /// match_keywords 兼容两种形式：["美团","外卖"] 数组或 "美团,外卖" 逗号分隔字符串。
    private static func keywordList(from value: Any?) -> [String]? {
        if let list = value as? [String] {
            let result = list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return result.isEmpty ? nil : result
        }
        if let text = value as? String {
            let result = text
                .split(whereSeparator: { ",，、;； ".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return result.isEmpty ? nil : result
        }
        return nil
    }

    private static func billDraft(from dict: [String: Any]) -> AIBillDraft? {
        let amount: Decimal? = (dict["amount"] as? NSNumber).flatMap { Decimal(string: $0.stringValue) }
            ?? Decimal(string: (dict["amount"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        guard let amount, amount > 0 else { return nil }
        let merchant = (dict["merchant"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !merchant.isEmpty else { return nil }
        let typeRaw = (dict["type"] as? String ?? "expense").lowercased()
        let type: TransactionType
        switch typeRaw {
        case "income", "收入": type = .income
        case "refund", "退款": type = .refund
        default: type = .expense
        }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.dateFormat = "HH:mm"

        var date = Date()
        if let text = dict["date"] as? String, let parsed = dateFormatter.date(from: text.trimmingCharacters(in: .whitespaces)) {
            date = parsed
            if let timeText = dict["time"] as? String, let time = timeFormatter.date(from: timeText.trimmingCharacters(in: .whitespaces)) {
                let comps = Calendar.current.dateComponents([.hour, .minute], from: time)
                date = Calendar.current.date(bySettingHour: comps.hour ?? 0, minute: comps.minute ?? 0, second: 0, of: date) ?? date
            }
        }
        return AIBillDraft(
            amount: amount,
            type: type,
            merchant: merchant,
            categoryName: dict["category"] as? String,
            date: date,
            remark: dict["remark"] as? String
        )
    }

    // MARK: - 执行

    /// 在主线程的 ModelContext 上执行动作。删除类动作只登记待确认项，绝不直接删除。
    @discardableResult
    static func execute(actions: [AIAdvisorAction], context: ModelContext) -> AIActionExecutionResult {
        var result = AIActionExecutionResult()
        var plans = FollowUpPlanStore.load()

        for action in actions {
            switch action {
            case .updatePlan(let id, let title, let subtitle, let detail, let prompt, let icon,
                             let notifyEach, let matchCategory, let matchKeywords):
                let planID = (id?.trimmingCharacters(in: .whitespaces).isEmpty == false)
                    ? id!.trimmingCharacters(in: .whitespaces)
                    : "custom-\(UUID().uuidString.prefix(8))"
                if let index = plans.firstIndex(where: { $0.id == planID }) {
                    var item = plans[index]
                    if let title { item.title = title }
                    if let subtitle { item.subtitle = subtitle }
                    if let detail { item.detail = detail }
                    if let prompt { item.prompt = prompt }
                    if let icon { item.icon = icon }
                    if let notifyEach { item.notifyEachMatched = notifyEach }
                    if let matchCategory { item.matchCategoryName = matchCategory }
                    if let matchKeywords { item.matchKeywords = matchKeywords }
                    item.updatedAt = Date()
                    plans[index] = item
                    result.appliedNotes.append("已更新跟进方案「\(item.title)」")
                } else {
                    var item = FollowUpPlanItem(
                        id: planID,
                        icon: icon ?? "sparkles",
                        title: title ?? "自定义方案",
                        subtitle: subtitle ?? "AI 创建 · 可继续跟进",
                        detail: detail ?? "",
                        prompt: prompt ?? "继续跟进我的自定义方案。",
                        statsText: nil,
                        statsUpdatedAt: nil,
                        isBuiltin: false,
                        createdAt: Date(),
                        updatedAt: Date()
                    )
                    item.notifyEachMatched = notifyEach
                    item.matchCategoryName = matchCategory
                    item.matchKeywords = matchKeywords
                    // 新建卡片置顶，用户能立刻看到 AI 刚创建的方案。
                    plans.insert(item, at: 0)
                    result.appliedNotes.append("已创建自定义方案「\(item.title)」并置顶")
                }
                FollowUpPlanStore.save(plans)
                if notifyEach == true {
                    // 首次开启每笔通知时提前请求通知授权，避免首条通知静默丢失。
                    Task { await PlanNotificationService.ensureAuthorization() }
                }

            case .setReminder(let planID, let weekday, let hour, let message):
                if let index = plans.firstIndex(where: { $0.id == planID }) {
                    if weekday <= 0 || weekday > 7 {
                        plans[index].weeklyReminder = nil
                        FollowUpPlanStore.save(plans)
                        Task { await PlanNotificationService.updateWeeklyReminder(for: plans[index]) }
                        result.appliedNotes.append("已取消「\(plans[index].title)」的定时提醒")
                    } else {
                        let weekdayNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
                        plans[index].weeklyReminder = PlanWeeklyReminder(
                            weekday: weekday,
                            hour: max(0, min(23, hour)),
                            message: (message ?? "该看看这期的跟进统计了。").trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        plans[index].updatedAt = Date()
                        FollowUpPlanStore.save(plans)
                        Task { await PlanNotificationService.updateWeeklyReminder(for: plans[index]) }
                        result.appliedNotes.append("已为「\(plans[index].title)」设置每\(weekdayNames[weekday - 1]) \(hour) 点提醒")
                    }
                } else {
                    result.appliedNotes.append("未能找到要设置提醒的方案（id: \(planID)）")
                }

            case .planStats(let planID, let text):
                if let index = plans.firstIndex(where: { $0.id == planID }) {
                    plans[index].statsText = text
                    plans[index].statsUpdatedAt = Date()
                    plans[index].updatedAt = Date()
                    FollowUpPlanStore.save(plans)
                    result.appliedNotes.append("已把跟进结果写回「\(plans[index].title)」")
                } else {
                    result.appliedNotes.append("未能找到要写回结果的方案（id: \(planID)）")
                }

            case .addTransactions(let drafts):
                let categories = CategoryRepository.fetchAll(in: context)
                var added = 0
                var skipped = 0
                for draft in drafts {
                    let categoryID: UUID?
                    if let name = draft.categoryName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                        categoryID = categories.first {
                            $0.name == name && $0.type == draft.type.categoryType
                        }?.id ?? categories.first { $0.name == name }?.id
                    } else {
                        categoryID = nil
                    }
                    let input = ManualTransactionInput(
                        amount: draft.amount,
                        type: draft.type,
                        merchant: draft.merchant,
                        categoryID: categoryID,
                        transactionDate: draft.date,
                        paymentMethod: nil,
                        platform: nil,
                        remark: draft.remark
                    )
                    do {
                        let tx = try TransactionService.saveManual(input, context: context)
                        tx.source = "AI 助手"
                        try context.save()
                        added += 1
                    } catch {
                        skipped += 1
                    }
                }
                if added > 0 {
                    NotificationCenter.postLedgerDidChange()
                }
                result.appliedNotes.append(
                    skipped == 0 ? "已按 AI 指令新增 \(added) 笔账单"
                                 : "已新增 \(added) 笔账单，\(skipped) 笔因信息不完整跳过"
                )

            case .updateTransaction(let id, let amount, let merchant, let categoryName, let dateText, let remark):
                var descriptor = FetchDescriptor<Transaction>(
                    predicate: #Predicate { $0.id == id }
                )
                descriptor.fetchLimit = 1
                guard let tx = try? context.fetch(descriptor).first else {
                    result.appliedNotes.append("未找到要修改的账单（id: \(id.uuidString.prefix(8))）")
                    continue
                }
                if let amount, amount > 0 { tx.amount = amount; tx.hasAmount = true }
                if let merchant, !merchant.isEmpty { tx.merchant = merchant }
                if let categoryName, !categoryName.isEmpty {
                    let categories = CategoryRepository.fetchAll(in: context)
                    tx.categoryID = categories.first { $0.name == categoryName }?.id
                }
                if let dateText, !dateText.isEmpty {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.dateFormat = "yyyy-MM-dd"
                    if let date = formatter.date(from: dateText) {
                        tx.transactionDate = date
                    }
                }
                if let remark { tx.remark = remark }
                tx.isVerified = true
                tx.verificationStatus = .edited
                try? context.save()
                NotificationCenter.postLedgerDidChange()
                result.appliedNotes.append("已按 AI 指令修改账单「\(tx.merchant)」")

            case .deleteTransactions(let ids, let reason):
                let all = TransactionRepository.fetchAll(in: context)
                let targets = all.filter { ids.contains($0.id) }
                if targets.isEmpty {
                    result.appliedNotes.append("AI 请求删除的账单均未找到，未做任何修改")
                } else {
                    result.pendingDeletion = targets
                    result.pendingDeletionReason = reason
                }
            }
        }
        return result
    }

    /// 用户确认后执行批量删除。
    static func confirmDeletion(_ result: AIActionExecutionResult, context: ModelContext) -> Int {
        var deleted = 0
        for tx in result.pendingDeletion {
            try? TransactionService.delete(tx, context: context)
            deleted += 1
        }
        if deleted > 0 {
            NotificationCenter.postLedgerDidChange()
        }
        return deleted
    }
}
