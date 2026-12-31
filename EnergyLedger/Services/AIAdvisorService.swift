import Foundation
import SwiftData

/// AI 省钱跟进配置。默认关闭；只有用户手动填写 OpenAI 兼容接口并开启后才会调用外部 API。
struct AIAdvisorConfiguration: Equatable {
    var isEnabled: Bool
    var baseURL: String
    var model: String
    var apiKey: String

    static func load(defaults: UserDefaults = .standard) -> AIAdvisorConfiguration {
        var baseURL = defaults.string(forKey: AppConfiguration.DefaultsKey.aiAdvisorBaseURL) ?? ""
        var modelName = defaults.string(forKey: AppConfiguration.DefaultsKey.aiAdvisorModel) ?? ""
        var apiKey = SecurityService.aiAdvisorAPIKey ?? ""
        var enabled = defaults.bool(forKey: AppConfiguration.DefaultsKey.aiAdvisorEnabled)
        // 仅模拟器演示使用：ENERGYLEDGER_SIM_AI_BASE / _MODEL / _KEY 全量注入配置（配合本地 mock 接口
        // 验证动作协议）。simctl spawn defaults write 在 iOS 27 模拟器上写的是设备级 plist，
        // App 沙盒读不到，所以演示配置必须走环境变量；三项齐全即视为开启。真机编译不含此分支。
        #if targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        if let value = env["ENERGYLEDGER_SIM_AI_BASE"], !value.isEmpty { baseURL = value }
        if let value = env["ENERGYLEDGER_SIM_AI_MODEL"], !value.isEmpty { modelName = value }
        if let value = env["ENERGYLEDGER_SIM_AI_KEY"], !value.isEmpty { apiKey = value }
        if !(env["ENERGYLEDGER_SIM_AI_BASE"] ?? "").isEmpty,
           !(env["ENERGYLEDGER_SIM_AI_MODEL"] ?? "").isEmpty,
           !(env["ENERGYLEDGER_SIM_AI_KEY"] ?? "").isEmpty {
            enabled = true
        }
        #endif
        return AIAdvisorConfiguration(
            isEnabled: enabled,
            baseURL: baseURL,
            model: modelName,
            apiKey: apiKey
        )
    }

    func save(defaults: UserDefaults = .standard) {
        let url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelName = model.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(isEnabled, forKey: AppConfiguration.DefaultsKey.aiAdvisorEnabled)
        defaults.set(url, forKey: AppConfiguration.DefaultsKey.aiAdvisorBaseURL)
        defaults.set(modelName, forKey: AppConfiguration.DefaultsKey.aiAdvisorModel)
        SecurityService.setAIAdvisorAPIKey(apiKey)
    }

    var chatCompletionsURL: URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty else { return nil }
        if scheme == "http" && !AIAdvisorService.isAllowedLocalHost(host) { return nil }
        var path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !path.hasSuffix("/chat/completions") {
            path += "/chat/completions"
        }
        components.percentEncodedPath = "/" + path
        components.percentEncodedQuery = nil
        components.percentEncodedFragment = nil
        return components.url
    }

    /// 三要素齐全（与是否启用无关）：设置页据此判断「测试连接」可点、允许打开启用开关。
    var isConfigured: Bool {
        chatCompletionsURL != nil
            && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canCall: Bool {
        isEnabled && isConfigured
    }
}

/// 发给 AI 的支出聚合摘要：只有总额、类别分布与预算，不含截图与 OCR 原文。
/// （提问时还会额外附带最近 120 笔账单明细快照，见 loadLedgerSnapshotJSON。）
struct SpendingDigest {
    var source: String
    var periodTitle: String
    var totalExpense: Decimal
    var transactionCount: Int
    var dailyAverage: Decimal
    var monthlyBudget: Decimal
    var categoryTotals: [(name: String, amount: Decimal, count: Int)]
    var peakTimeText: String?

    var summaryJSON: String {
        var categoryObjects: [[String: Any]] = []
        for item in categoryTotals.prefix(10) {
            categoryObjects.append([
                "category": item.name,
                "amount": AIAdvisorService.decimalString(item.amount),
                "transactions": item.count
            ])
        }
        let payload: [String: Any] = [
            "data_source": source,
            "period": periodTitle,
            "total_expense": AIAdvisorService.decimalString(totalExpense),
            "transaction_count": transactionCount,
            "daily_average": AIAdvisorService.decimalString(dailyAverage),
            "monthly_budget": AIAdvisorService.decimalString(monthlyBudget),
            "peak_time": peakTimeText ?? "",
            "category_totals": categoryObjects
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}

struct SavingsPlan: Identifiable {
    let id = UUID()
    let opportunityCount: Int
    let estimatedMonthlySaving: String
    let summary: String
    let tips: [String]
}

enum AIAdvisorError: LocalizedError {
    case notConfigured
    case invalidURL
    case http(Int, String?)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "请先在「设置 → AI 省钱跟进」中开启并填写接口地址、模型与密钥。"
        case .invalidURL: return "接口地址无效。请填写 https 地址，或本机/局域网的 http 地址，并以 /v1 结尾。"
        case .http(let code, let detail):
            let suffix = (detail?.trimmingCharacters(in: .whitespacesAndNewlines)).map { "：\($0)" } ?? ""
            switch code {
            case 400: return "AI 接口拒绝了请求（400）\(suffix)。请检查模型名是否正确（推理模型请用 deepseek-chat 等名称）。"
            case 401, 403: return "AI 接口鉴权失败（\(code)）\(suffix)，请检查 API Key。"
            case 404: return "接口地址不存在（404）\(suffix)，请检查 Base URL 是否需要以 /v1 结尾。"
            case 429: return "请求过于频繁或额度不足（429）\(suffix)，请稍后再试。"
            default: return "AI 接口返回错误（\(code)）\(suffix)。"
            }
        case .invalidResponse: return "AI 返回内容格式异常，请重试。"
        }
    }
}

enum AIAdvisorService {
    private static let systemPrompt = """
    你是「Energy 记账」的省钱跟进顾问。只依据用户提供的账单数据（聚合统计 JSON 与 recent_transactions 明细）回答，不要臆造未提供的交易、商户或时间。
    用简洁、可执行的简体中文回答，金额单位为人民币（¥），语气温和，不输出 Markdown 代码块标记（动作 JSON 除外），不给出投资建议。
    当用户询问具体省钱计划时，优先指出占比最高的消费类别、可压缩的金额区间与本周可落地的小目标。

    ## 跟进方案卡片
    App 的跟进页展示若干方案卡片：savings=攒钱计划，budget=预算守护，custom-* 为用户或 AI 自定义方案。
    用户要求调整某张卡片的说明文案、新增自定义方案（例如「统计每周花了多少钱」）时，用 update_plan 动作实现；
    按方案口径算出阶段性结果（如本周支出总额）后，用 plan_stats 动作把结果写回卡片展示。

    ## 动作协议
    回答正文之后，如需修改数据或卡片，可附加一个 json 代码块，只含一个对象：
    {"actions": [
      {"type": "update_plan", "id": "savings|budget|新方案id", "title": "标题", "subtitle": "副标题", "detail": "说明文案", "prompt": "点击开启时发给你的提示词", "icon": "SF Symbol 名或资产图名", "notify_each": true, "match_category": "餐饮", "match_keywords": ["美团", "肯德基"]},
      {"type": "plan_stats", "plan_id": "方案id", "text": "要展示在卡片上的统计结果"},
      {"type": "set_reminder", "plan_id": "方案id", "weekday": 2, "hour": 9, "message": "每周提醒文案"},
      {"type": "add_transactions", "transactions": [{"amount": "26.80", "type": "expense|income|refund", "merchant": "商户", "category": "分类名", "date": "2027-01-01", "time": "10:20", "remark": "备注"}]},
      {"type": "update_transaction", "id": "明细里的 transaction_id", "amount": "15.00", "merchant": "新商户", "category": "新分类", "date": "2027-01-02"},
      {"type": "delete_transactions", "ids": ["transaction_id1", "transaction_id2"], "reason": "删除原因，会展示给用户确认"}
    ]}
    规则：动作字段都是可选的（update_plan 只传要改的字段）；新增账单单次不超过 50 条；
    删除账单永远只是申请，App 会先弹窗让用户确认，绝不静默删除；不需要修改数据时不要输出 actions。
    通知规则：notify_each=true 表示该方案每笔匹配支出都发本地通知（match_category=分类名、match_keywords=商户关键词，任一命中即通知；两者都不传则所有支出都通知），
    适合「每次饮食花销都提醒」这类需求；新创建的方案卡片会自动置顶。
    set_reminder 给方案设置每周定时提醒：weekday 1=周日、2=周一 … 7=周六，hour 为提醒时刻（0-23），weekday 传 0 表示取消该方案提醒；
    「每周统计」类方案建议同时设置提醒（如周一早上提醒查看上周统计）。
    """

    static func decimalString(_ value: Decimal) -> String {
        var copy = value
        return NSDecimalString(&copy, nil)
    }

    static func isAllowedLocalHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower == "127.0.0.1" || lower.hasSuffix(".local") { return true }
        let parts = lower.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        return false
    }

    /// 读取近 30 天支出摘要：优先 NAS 累计 CSV，失败或未配置时回退本机 SwiftData。
    static func loadDigest(context: ModelContext) async -> SpendingDigest {
        let budget = FinanceCalculationService.defaultMonthlyBudget()
        let calendar = Calendar.current
        let now = Date()
        let start = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now)) ?? now
        let period = "近 30 天"

        if NASSyncConfiguration.load().normalizedDirectoryURL != nil,
           let rows = try? await NASSyncService.fetchLedgerRowsFromNAS(),
           !rows.isEmpty {
            let digest = digestFromCSVRows(rows, start: start, now: now, period: period, budget: budget, source: "NAS 账本")
            if digest.transactionCount > 0 { return digest }
        }

        return digestFromLocal(context: context, start: start, now: now, period: period, budget: budget)
    }

    /// 解析 NAS 累计账本 energy-ledger.csv：tx_id,date,time,amount,type,merchant,category_name,...
    static func digestFromCSVRows(
        _ rows: [[String]],
        start: Date,
        now: Date,
        period: String,
        budget: Decimal,
        source: String
    ) -> SpendingDigest {
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        timeFormatter.dateFormat = "HH:mm:ss"

        var totals: [String: (amount: Decimal, count: Int)] = [:]
        var total: Decimal = 0
        var count = 0
        var hours: [Int: Int] = [:]

        for row in rows.dropFirst() where row.count >= 7 {
            guard row[4] == "expense" else { continue }
            guard let amount = Decimal(string: row[3].trimmingCharacters(in: .whitespacesAndNewlines)),
                  amount > 0 else { continue }
            guard let date = dateFormatter.date(from: row[1].trimmingCharacters(in: .whitespacesAndNewlines)),
                  date >= start, date <= now else { continue }
            let category = row[6].trimmingCharacters(in: .whitespacesAndNewlines)
            let name = category.isEmpty ? "未分类" : category
            let old = totals[name] ?? (0, 0)
            totals[name] = (old.amount + amount, old.count + 1)
            total += amount
            count += 1
            let timeText = row[2].trimmingCharacters(in: .whitespacesAndNewlines)
            if let time = timeFormatter.date(from: timeText) {
                let hour = Calendar.current.component(.hour, from: time)
                hours[hour, default: 0] += 1
            }
        }
        let breakdown = totals.map { (name: $0.key, amount: $0.value.amount, count: $0.value.count) }
            .sorted { $0.amount > $1.amount }
        let days = max(1, Calendar.current.dateComponents([.day], from: start, to: now).day ?? 30)
        return SpendingDigest(
            source: source,
            periodTitle: period,
            totalExpense: total,
            transactionCount: count,
            dailyAverage: total / Decimal(days),
            monthlyBudget: budget,
            categoryTotals: breakdown,
            peakTimeText: peakHourText(hours)
        )
    }

    private static func digestFromLocal(
        context: ModelContext,
        start: Date,
        now: Date,
        period: String,
        budget: Decimal
    ) -> SpendingDigest {
        let transactions = (try? context.fetch(FetchDescriptor<Transaction>())) ?? []
        let names = Dictionary(uniqueKeysWithValues: CategoryRepository.fetchAll(in: context).map { ($0.id, $0.name) })
        var totals: [String: (amount: Decimal, count: Int)] = [:]
        var total: Decimal = 0
        var count = 0
        var hours: [Int: Int] = [:]

        for tx in transactions {
            guard tx.type == .expense, tx.isCountedForFinance, tx.amount > 0,
                  tx.status == .posted || tx.status == .refunded,
                  tx.transactionDate >= start, tx.transactionDate <= now else { continue }
            let name = tx.categoryID.flatMap { names[$0] } ?? "未分类"
            let old = totals[name] ?? (0, 0)
            totals[name] = (old.amount + tx.amount, old.count + 1)
            total += tx.amount
            count += 1
            let hour = Calendar.current.component(.hour, from: tx.transactionDate)
            hours[hour, default: 0] += 1
        }
        let breakdown = totals.map { (name: $0.key, amount: $0.value.amount, count: $0.value.count) }
            .sorted { $0.amount > $1.amount }
        let days = max(1, Calendar.current.dateComponents([.day], from: start, to: now).day ?? 30)
        return SpendingDigest(
            source: "本机账本",
            periodTitle: period,
            totalExpense: total,
            transactionCount: count,
            dailyAverage: total / Decimal(days),
            monthlyBudget: budget,
            categoryTotals: breakdown,
            peakTimeText: peakHourText(hours)
        )
    }

    private static func peakHourText(_ hours: [Int: Int]) -> String? {
        guard let peak = hours.max(by: { $0.value < $1.value }), peak.value >= 2 else { return nil }
        return String(format: "%02d:00-%02d:59 消费最集中", peak.key, peak.key)
    }

    /// 读取最近账单明细快照（供 AI 引用 transaction_id 做修改/删除与更细的归纳）。
    /// 明细只含 id、日期、方向、商户、分类与金额，不含截图与 OCR 原文。
    static func loadLedgerSnapshotJSON(context: ModelContext, limit: Int = 120) -> String {
        var descriptor = FetchDescriptor<Transaction>(
            sortBy: [SortDescriptor(\.transactionDate, order: .reverse), SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        let transactions = (try? context.fetch(descriptor)) ?? []
        let names = Dictionary(uniqueKeysWithValues: CategoryRepository.fetchAll(in: context).map { ($0.id, $0.name) })
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        let items: [[String: String]] = transactions.map { tx in
            var item: [String: String] = [
                "transaction_id": tx.id.uuidString,
                "date": formatter.string(from: tx.transactionDate),
                "type": tx.type.rawValue,
                "merchant": tx.merchant,
                "amount": decimalString(tx.amount)
            ]
            if let name = tx.categoryID.flatMap({ names[$0] }) { item["category"] = name }
            if let remark = tx.remark, !remark.isEmpty { item["remark"] = remark }
            return item
        }
        guard let data = try? JSONSerialization.data(withJSONObject: items, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    @discardableResult
    static func ask(_ question: String, digest: SpendingDigest, config: AIAdvisorConfiguration,
                    ledgerSnapshotJSON: String? = nil,
                    imageJPEGData: Data? = nil) async throws -> String {
        guard config.canCall else { throw AIAdvisorError.notConfigured }
        guard let url = config.chatCompletionsURL else { throw AIAdvisorError.invalidURL }
        var userPrompt = "以下是用户的账单聚合统计（JSON）：\n\(digest.summaryJSON)"
        if let ledgerSnapshotJSON {
            userPrompt += "\n\n以下是用户最近账单明细（JSON，transaction_id 可用于 update_transaction / delete_transactions）：\n\(ledgerSnapshotJSON)"
        }
        userPrompt += "\n\n用户问题：\(question)"
        let userContent: Any
        if let imageJPEGData, !imageJPEGData.isEmpty {
            // OpenAI 兼容的视觉消息格式：text + image_url(data URL)。模型不支持图片时服务端会返回 4xx 错误原文。
            userContent = [
                ["type": "text", "text": userPrompt] as [String: Any],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + imageJPEGData.base64EncodedString()]] as [String: Any]
            ]
        } else {
            userContent = userPrompt
        }
        return try await requestCompletion(url: url, config: config, userContent: userContent)
    }

    static func generatePlan(digest: SpendingDigest, config: AIAdvisorConfiguration) async throws -> SavingsPlan {
        guard config.canCall else { throw AIAdvisorError.notConfigured }
        guard let url = config.chatCompletionsURL else { throw AIAdvisorError.invalidURL }
        let userPrompt = """
        以下是用户的账单聚合统计（JSON）：
        \(digest.summaryJSON)

        请据此制定一份省钱计划，并严格只输出一个 JSON 对象，不要输出其他文字或代码块：
        {"opportunities": 数字, "monthly_saving": 数字, "summary": "一句话总结", "tips": ["建议1", "建议2", "建议3"]}
        """
        let text = try await requestCompletion(url: url, config: config, userPrompt: userPrompt)
        if let plan = parsePlan(text) { return plan }
        return SavingsPlan(opportunityCount: 0, estimatedMonthlySaving: "—", summary: text, tips: [])
    }

    private static func requestCompletion(
        url: URL,
        config: AIAdvisorConfiguration,
        userPrompt: String
    ) async throws -> String {
        try await requestCompletion(url: url, config: config, userContent: userPrompt)
    }

    private static func requestCompletion(
        url: URL,
        config: AIAdvisorConfiguration,
        userContent: Any
    ) async throws -> String {
        var body: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userContent]
            ],
            "max_tokens": 1600
        ]
        // 推理模型（deepseek-reasoner / o1 / r1 等）不支持采样参数，带上 temperature 会直接 400。
        let modelName = config.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isReasoningModel = modelName.contains("reasoner") || modelName.hasPrefix("o1") || modelName.hasPrefix("o3") || modelName.hasPrefix("r1")
        if !isReasoningModel {
            body["temperature"] = 0.4
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])

        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            // 把服务端返回的 error.message 带出来，方便排查模型名/额度/参数问题。
            var detail: String?
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = json["error"] as? [String: Any],
               let message = error["message"] as? String {
                detail = message
            }
            throw AIAdvisorError.http(code, detail)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIAdvisorError.invalidResponse
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parsePlan(_ text: String) -> SavingsPlan? {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            cleaned = cleaned.replacingOccurrences(of: "```json", with: "")
                .replacingOccurrences(of: "```", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = cleaned.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let opportunities = (json["opportunities"] as? NSNumber)?.intValue ?? 0
        let savingValue = (json["monthly_saving"] as? NSNumber)?.stringValue ?? "—"
        let summary = json["summary"] as? String ?? ""
        let tips = (json["tips"] as? [String]) ?? []
        return SavingsPlan(
            opportunityCount: opportunities,
            estimatedMonthlySaving: savingValue,
            summary: summary,
            tips: tips
        )
    }
}
