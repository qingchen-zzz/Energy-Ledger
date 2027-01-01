import Foundation
import SwiftData
import BackgroundTasks

/// NAS（飞牛 fnOS WebDAV）同步配置。默认关闭；只有用户手动开启并填写地址、账号、密码后才发起网络请求。
struct NASSyncConfiguration: Equatable {
    var isEnabled: Bool
    var endpoint: String
    var username: String
    var password: String

    static func load(defaults: UserDefaults = .standard) -> NASSyncConfiguration {
        NASSyncConfiguration(
            isEnabled: defaults.bool(forKey: AppConfiguration.DefaultsKey.nasSyncEnabled),
            endpoint: defaults.string(forKey: AppConfiguration.DefaultsKey.nasSyncEndpoint) ?? "",
            username: defaults.string(forKey: AppConfiguration.DefaultsKey.nasSyncUsername) ?? "",
            password: SecurityService.nasSyncPassword ?? ""
        )
    }

    func save(defaults: UserDefaults = .standard) {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(isEnabled, forKey: AppConfiguration.DefaultsKey.nasSyncEnabled)
        defaults.set(trimmed, forKey: AppConfiguration.DefaultsKey.nasSyncEndpoint)
        defaults.set(user, forKey: AppConfiguration.DefaultsKey.nasSyncUsername)
        SecurityService.setNASSyncPassword(password)
    }

    var normalizedDirectoryURL: URL? {
        NASSyncService.normalizedDirectoryURL(endpoint)
    }

    var canSync: Bool {
        isEnabled
            && normalizedDirectoryURL != nil
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    var authorizationHeader: String {
        let raw = "\(username.trimmingCharacters(in: .whitespacesAndNewlines)):\(password)"
        return "Basic \(Data(raw.utf8).base64EncodedString())"
    }
}

/// 发往 NAS 的结构化交易摘要。不含截图、不含 OCR 全文；金额以 Decimal 精确字符串传输。
struct NASSyncPayload: Codable, Equatable {
    let txID: String
    let amount: String
    let type: String
    let merchant: String
    let categoryName: String?
    let categoryID: String?
    let transactionDate: String
    let createdAt: String
    let platform: String?
    let paymentMethod: String?
    let source: String
    let status: String
    let transactionIdentifier: String?
    let screenshotHash: String?

    enum CodingKeys: String, CodingKey {
        case txID = "tx_id"
        case amount
        case type
        case merchant
        case categoryName = "category_name"
        case categoryID = "category_id"
        case transactionDate = "transaction_date"
        case createdAt = "created_at"
        case platform
        case paymentMethod = "payment_method"
        case source
        case status
        case transactionIdentifier = "transaction_identifier"
        case screenshotHash = "screenshot_hash"
    }

    init?(transaction: Transaction, categoryNames: [UUID: String]) {
        // 仅推送正式账单：有效金额 + 计入收支 + 已入账/已退款；待核实、待付款、失败、转账均不推送。
        guard transaction.hasAmount,
              transaction.amount > 0,
              transaction.isCountedForFinance,
              transaction.status == .posted || transaction.status == .refunded else { return nil }
        var decimal = transaction.amount
        let formatter = ISO8601DateFormatter()
        self.txID = transaction.id.uuidString
        self.amount = NSDecimalString(&decimal, nil)
        self.type = transaction.type.rawValue
        self.merchant = transaction.merchant
        self.categoryID = transaction.categoryID?.uuidString
        self.categoryName = transaction.categoryID.flatMap { categoryNames[$0] }
        self.transactionDate = formatter.string(from: transaction.transactionDate)
        self.createdAt = formatter.string(from: transaction.createdAt)
        self.platform = transaction.platform
        self.paymentMethod = transaction.paymentMethod
        self.source = transaction.source
        self.status = transaction.status.rawValue
        self.transactionIdentifier = transaction.transactionIdentifier
        self.screenshotHash = transaction.screenshotHash
    }

    /// 交易发生日期（本机日历 yyyy-MM-dd），用于 NAS 按日期归档。
    var localDateKey: String {
        NASSyncService.localDateFormatter.string(from: parsedTransactionDate ?? Date())
    }

    /// 一天中的具体交易时间（本机日历 HH:mm:ss），截图中有时间时来自 OCR，否则为截图时刻。
    var localTimeText: String {
        NASSyncService.localTimeFormatter.string(from: parsedTransactionDate ?? Date())
    }

    private var parsedTransactionDate: Date? {
        ISO8601DateFormatter().date(from: transactionDate)
    }
}

/// NAS 上每个日期账本文件的内容：YYYY-MM-DD.json
struct NASDailyLedgerFile: Codable, Equatable {
    let date: String
    let generatedAt: String
    let transactions: [NASSyncPayload]

    enum CodingKeys: String, CodingKey {
        case date
        case generatedAt = "generated_at"
        case transactions
    }
}

/// 每日账单汇总（bill-summary-YYYY-MM-DD.json）：给 NAS 上的大肥鱼定时取用的
/// 「今日账单」JSON —— 总额、分类占比、当日全部交易明细。由本机数据库汇总生成。
struct NASDailySummary: Codable, Equatable {
    struct CategoryTotal: Codable, Equatable {
        let category: String
        let amount: String
        let count: Int
    }

    let date: String
    let generatedAt: String
    let app: String
    let currency: String
    let totalExpense: String
    let totalIncome: String
    let count: Int
    let byCategory: [CategoryTotal]
    let transactions: [NASSyncPayload]

    enum CodingKeys: String, CodingKey {
        case date
        case generatedAt = "generated_at"
        case app
        case currency
        case totalExpense = "total_expense"
        case totalIncome = "total_income"
        case count
        case byCategory = "by_category"
        case transactions
    }
}

private enum NASSyncError: Error {
    case http(Int)
}

/// 每日批量增量同步：本地先落库并入队，不逐条即时发送；
/// 每天由后台任务或打开 App 时把待发多笔按日期合并，GET 已有文件后合并 PUT，保证幂等。
enum NASSyncService {
    static let backgroundTaskID = "com.energyledger.nas.daily-sync"

    private static let lock = NSLock()
    private static let maxQueueSize = 500
    private static let csvFileName = "energy-ledger.csv"
    private static let csvHeader = "tx_id,date,time,amount,type,merchant,category_name,platform,payment_method,source"

    static let localDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static let localTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static var queueFileOverride: URL?
    private static var pending: [NASSyncPayload]?
    private static var isFlushing = false
    private static var ensuredDirectory: String?

    /// 仅供单元测试注入 mock 会话与队列文件。
    static var urlSession: URLSession = .shared
    static var retryDelay: TimeInterval = 60

    static func setQueueFileForTesting(_ url: URL?) {
        lock.lock()
        defer { lock.unlock() }
        queueFileOverride = url
        pending = nil
        ensuredDirectory = nil
    }

    static func resetTestingState() {
        lock.lock()
        defer { lock.unlock() }
        queueFileOverride = nil
        pending = nil
        ensuredDirectory = nil
    }

    private static var queueFile: URL? {
        if let override = queueFileOverride { return override }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let folder = support.appendingPathComponent("EnergyLedger", isDirectory: true)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return folder.appendingPathComponent("nas_sync_queue.json")
    }

    /// 四条文账单写入入口的统一钩子：仅入队持久化，当天不逐条联网。
    static func enqueueNewTransactions(_ transactions: [Transaction], context: ModelContext) {
        let config = NASSyncConfiguration.load()
        guard config.canSync else { return }
        let categories = CategoryRepository.fetchAll(in: context)
        let names = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
        let payloads = transactions.compactMap { NASSyncPayload(transaction: $0, categoryNames: names) }
        guard !payloads.isEmpty else { return }
        enqueue(payloads)
    }

    static func pendingCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return currentQueue().count
    }

    static func clearQueue() {
        lock.lock()
        defer { lock.unlock() }
        pending = []
        persist([])
    }

    /// 供 AI 省钱跟进读取 NAS 累计账本（energy-ledger.csv）。返回原始 CSV 行，调用方负责聚合统计。
    static func fetchLedgerRowsFromNAS() async throws -> [[String]] {
        let config = NASSyncConfiguration.load()
        guard let directory = config.normalizedDirectoryURL else { throw NASSyncError.http(-1) }
        let csvURL = directory.appendingPathComponent("energy-ledger.csv")
        let request = webDAVRequest("GET", csvURL, config: config)
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw NASSyncError.http(-1) }
        if http.statusCode == 404 { return [] }
        guard (200..<300).contains(http.statusCode) else { throw NASSyncError.http(http.statusCode) }
        let text = String(data: data, encoding: .utf8) ?? ""
        return parseCSVRows(text)
    }

    /// 兼容旧调用名：执行一次每日批量同步。
    static func flush() {
        syncPendingDaily()
    }

    static func syncPendingDaily(completion: ((Bool) -> Void)? = nil) {
        Task {
            let success = await syncPendingDailyAsync()
            completion?(success)
        }
    }

    // MARK: - 后台每日任务

    /// 注册系统后台处理任务，由 AppDelegate 在启动时调用。
    static func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: backgroundTaskID, using: nil) { task in
            guard let processing = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            syncPendingDaily { success in
                scheduleDailyBackgroundTask()
                processing.setTaskCompleted(success: success)
            }
        }
    }

    /// 调度下一次本地时间 22:00 的每日同步（含今日汇总 JSON）；系统会根据电量与网络情况在合理窗口执行。
    static func scheduleDailyBackgroundTask() {
        guard NASSyncConfiguration.load().canSync else { return }
        let request = BGProcessingTaskRequest(identifier: backgroundTaskID)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        var calendar = Calendar.current
        calendar.timeZone = .current
        var components = calendar.dateComponents([.year, .month, .day], from: Date())
        components.hour = 22
        components.minute = 0
        components.second = 0
        let tonight = calendar.date(from: components) ?? Date().addingTimeInterval(3600)
        request.earliestBeginDate = tonight > Date() ? tonight : calendar.date(byAdding: .day, value: 1, to: tonight)
        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: - 每日批量同步核心

    static func syncPendingDailyAsync() async -> Bool {
        let config = NASSyncConfiguration.load()
        guard config.canSync, let directory = config.normalizedDirectoryURL else { return true }
        lock.lock()
        if isFlushing {
            lock.unlock()
            return true
        }
        isFlushing = true
        let snapshot = currentQueue()
        lock.unlock()

        guard !snapshot.isEmpty else {
            lock.lock()
            isFlushing = false
            lock.unlock()
            // 队列为空也要把「今日账单汇总」补传一份：保证 NAS 每天都有当天 summary 供大肥鱼取用。
            await uploadDailySummary(directory: directory, config: config)
            return true
        }

        var byDate: [String: [NASSyncPayload]] = [:]
        for payload in snapshot {
            byDate[payload.localDateKey, default: []].append(payload)
        }

        var syncedIDs = Set<String>()
        var failed = false

        do {
            try await ensureDirectory(directory, config: config)
            for (dateKey, items) in byDate.sorted(by: { $0.key < $1.key }) {
                let fileURL = directory.appendingPathComponent("\(dateKey).json")
                let existing = try await fetchDailyFile(fileURL, config: config)
                var merged: [String: NASSyncPayload] = [:]
                for item in existing { merged[item.txID] = item }
                for item in items { merged[item.txID] = item }
                let sorted = merged.values.sorted { lhs, rhs in
                    if lhs.transactionDate != rhs.transactionDate { return lhs.transactionDate < rhs.transactionDate }
                    return lhs.txID < rhs.txID
                }
                let daily = NASDailyLedgerFile(
                    date: dateKey,
                    generatedAt: ISO8601DateFormatter().string(from: Date()),
                    transactions: sorted
                )
                let body = try JSONEncoder().encode(daily)
                try await putData(body, to: fileURL, config: config, contentType: "application/json; charset=utf-8")
                syncedIDs.formUnion(items.map { $0.txID })
            }
            if !syncedIDs.isEmpty {
                try await mergeCSV(
                    csvURL: directory.appendingPathComponent(csvFileName),
                    newItems: snapshot.filter { syncedIDs.contains($0.txID) },
                    config: config
                )
            }
        } catch {
            failed = true
        }

        lock.lock()
        if !failed {
            let remaining = currentQueue().filter { !syncedIDs.contains($0.txID) }
            pending = remaining
            persist(remaining)
        }
        isFlushing = false
        let stillPending = currentQueue().count
        lock.unlock()

        // 无论本次有没有新交易（甚至推送失败），都尝试上传今日汇总。
        await uploadDailySummary(directory: directory, config: config)

        if failed && stillPending > 0 && retryDelay > 0 {
            let delay = retryDelay
            Task {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                _ = await syncPendingDailyAsync()
            }
        }
        return !failed
    }

    // MARK: - WebDAV 操作

    fileprivate static func normalizedDirectoryURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else { return nil }
        if scheme == "http" && !isLocalHost(host) { return nil }
        let segments = components.path.split(separator: "/", omittingEmptySubsequences: true)
        let encoded = segments.compactMap { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) }
        guard encoded.count == segments.count else { return nil }
        components.percentEncodedPath = "/" + encoded.joined(separator: "/") + "/"
        components.percentEncodedQuery = nil
        components.percentEncodedFragment = nil
        return components.url
    }

    private static func isLocalHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower == "127.0.0.1" || lower.hasSuffix(".local") { return true }
        let parts = lower.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        if parts[0] == 10 { return true }
        if parts[0] == 192 && parts[1] == 168 { return true }
        if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
        return false
    }

    private static func webDAVRequest(
        _ method: String,
        _ url: URL,
        config: NASSyncConfiguration,
        body: Data? = nil,
        contentType: String? = nil
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(config.authorizationHeader, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        if let body {
            request.httpBody = body
            request.setValue(contentType ?? "application/octet-stream", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// WebDAV 目录逐级 MKCOL；405 表示目录已存在，视为成功。
    private static func ensureDirectory(_ directory: URL, config: NASSyncConfiguration) async throws {
        let key = directory.absoluteString
        if ensuredDirectory == key { return }
        guard var components = URLComponents(url: directory, resolvingAgainstBaseURL: false) else {
            throw NASSyncError.http(-1)
        }
        let segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true)
        var current = components
        current.percentEncodedPath = "/"
        current.percentEncodedQuery = nil
        current.percentEncodedFragment = nil
        for segment in segments {
            current.percentEncodedPath += segment + "/"
            guard let levelURL = current.url else { continue }
            let request = webDAVRequest("MKCOL", levelURL, config: config)
            let (_, response) = try await urlSession.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) || code == 405 else {
                throw NASSyncError.http(code)
            }
        }
        lock.lock()
        ensuredDirectory = key
        lock.unlock()
    }

    private static func fetchDailyFile(_ url: URL, config: NASSyncConfiguration) async throws -> [NASSyncPayload] {
        let request = webDAVRequest("GET", url, config: config)
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw NASSyncError.http(-1) }
        if http.statusCode == 404 { return [] }
        guard (200..<300).contains(http.statusCode) else { throw NASSyncError.http(http.statusCode) }
        return try JSONDecoder().decode(NASDailyLedgerFile.self, from: data).transactions
    }

    private static func putData(_ body: Data, to url: URL, config: NASSyncConfiguration, contentType: String) async throws {
        let request = webDAVRequest("PUT", url, config: config, body: body, contentType: contentType)
        let (_, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NASSyncError.http((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
    }

    // MARK: - 每日账单汇总（大肥鱼取用）

    /// 从本机数据库汇总某一天的账单（与推送同一口径：有效金额 + 计入收支 + 已入账/退款）。
    @MainActor
    static func buildDailySummary(dateKey: String, context: ModelContext) -> NASDailySummary? {
        let dayStart = localDateFormatter.date(from: dateKey) ?? Date()
        guard let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: dayStart) else { return nil }
        let descriptor = FetchDescriptor<Transaction>(
            predicate: #Predicate { $0.transactionDate >= dayStart && $0.transactionDate < dayEnd },
            sortBy: [SortDescriptor(\.transactionDate)]
        )
        guard let transactions = try? context.fetch(descriptor) else { return nil }
        let categories = CategoryRepository.fetchAll(in: context)
        let names = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
        let payloads = transactions.compactMap { NASSyncPayload(transaction: $0, categoryNames: names) }
        guard !payloads.isEmpty else { return nil }

        func decStr(_ d: Decimal) -> String {
            var copy = d
            return NSDecimalString(&copy, nil)
        }
        var totalExpense = Decimal(0)
        var totalIncome = Decimal(0)
        var categoryTotals: [String: (amount: Decimal, count: Int)] = [:]
        for payload in payloads {
            guard let value = Decimal(string: payload.amount) else { continue }
            if payload.type == TransactionType.expense.rawValue {
                totalExpense += value
                let name = payload.categoryName ?? "未分类"
                let current = categoryTotals[name] ?? (0, 0)
                categoryTotals[name] = (current.amount + value, current.count + 1)
            } else if payload.type == TransactionType.income.rawValue || payload.type == TransactionType.refund.rawValue {
                totalIncome += value
            }
        }
        let byCategory = categoryTotals
            .map { NASDailySummary.CategoryTotal(category: $0.key, amount: decStr($0.value.amount), count: $0.value.count) }
            .sorted { (Decimal(string: $0.amount) ?? 0) > (Decimal(string: $1.amount) ?? 0) }
        let currency = UserDefaults.standard.string(forKey: AppConfiguration.DefaultsKey.currency) ?? "CNY"
        return NASDailySummary(
            date: dateKey,
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            app: AppConfiguration.appName,
            currency: currency,
            totalExpense: decStr(totalExpense),
            totalIncome: decStr(totalIncome),
            count: payloads.count,
            byCategory: byCategory,
            transactions: payloads
        )
    }

    /// 上传今日汇总到 NAS 的 bill-summary-YYYY-MM-DD.json；任何失败都静默（不阻塞主同步）。
    @MainActor
    private static func uploadDailySummary(directory: URL, config: NASSyncConfiguration) async {
        let dateKey = localDateFormatter.string(from: Date())
        let context = ModelContext(PersistenceController.shared)
        guard let summary = buildDailySummary(dateKey: dateKey, context: context),
              let body = try? JSONEncoder().encode(summary) else { return }
        let url = directory.appendingPathComponent("bill-summary-\(dateKey).json")
        try? await ensureDirectory(directory, config: config)
        _ = try? await putData(body, to: url, config: config, contentType: "application/json; charset=utf-8")
    }

    // MARK: - 累计 CSV 总表

    private static func csvRow(_ payload: NASSyncPayload) -> [String] {
        [
            payload.txID,
            payload.localDateKey,
            payload.localTimeText,
            payload.amount,
            payload.type,
            payload.merchant,
            payload.categoryName ?? "",
            payload.platform ?? "",
            payload.paymentMethod ?? "",
            payload.source
        ]
    }

    private static func mergeCSV(csvURL: URL, newItems: [NASSyncPayload], config: NASSyncConfiguration) async throws {
        var rowsByID: [String: [String]] = [:]
        let getRequest = webDAVRequest("GET", csvURL, config: config)
        let (data, response) = try await urlSession.data(for: getRequest)
        guard let http = response as? HTTPURLResponse else { throw NASSyncError.http(-1) }
        if (200..<300).contains(http.statusCode) {
            let text = String(data: data, encoding: .utf8) ?? ""
            for row in parseCSVRows(text).dropFirst() where row.count >= 10 {
                rowsByID[row[0]] = Array(row.prefix(10))
            }
        } else if http.statusCode != 404 {
            throw NASSyncError.http(http.statusCode)
        }

        for item in newItems {
            rowsByID[item.txID] = csvRow(item)
        }
        let sorted = rowsByID.values.sorted { lhs, rhs in
            if lhs[1] != rhs[1] { return lhs[1] < rhs[1] }
            if lhs[2] != rhs[2] { return lhs[2] < rhs[2] }
            return lhs[0] < rhs[0]
        }
        let lines = [csvHeader] + sorted.map { $0.map(escapeCSV).joined(separator: ",") }
        let csv = "\u{FEFF}" + lines.joined(separator: "\n") + "\n"
        try await putData(Data(csv.utf8), to: csvURL, config: config, contentType: "text/csv; charset=utf-8")
    }

    private static func escapeCSV(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    private static func parseCSVRows(_ text: String) -> [[String]] {
        let cleaned = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var iterator = cleaned.makeIterator()
        while let character = iterator.next() {
            if quoted {
                if character == "\"" {
                    var lookahead = iterator
                    if let next = lookahead.next(), next == "\"" {
                        field.append("\"")
                        _ = iterator.next()
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(character)
                }
            } else {
                switch character {
                case "\"":
                    quoted = true
                case ",":
                    row.append(field)
                    field = ""
                case "\n":
                    row.append(field)
                    rows.append(row)
                    row = []
                    field = ""
                case "\r":
                    break
                default:
                    field.append(character)
                }
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows.filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    }

    // MARK: - 队列持久化（调用方必须已持有 lock）

    private static func currentQueue() -> [NASSyncPayload] {
        if let pending { return pending }
        let loaded = loadFromDisk()
        pending = loaded
        return loaded
    }

    private static func loadFromDisk() -> [NASSyncPayload] {
        guard let url = queueFile,
              let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([NASSyncPayload].self, from: data) else { return [] }
        return Array(items.suffix(maxQueueSize))
    }

    private static func persist(_ items: [NASSyncPayload]) {
        guard let url = queueFile else { return }
        let capped = Array(items.suffix(maxQueueSize))
        guard let data = try? JSONEncoder().encode(capped) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func enqueue(_ payloads: [NASSyncPayload]) {
        lock.lock()
        defer { lock.unlock() }
        var items = currentQueue()
        var known = Set(items.map { $0.txID })
        for payload in payloads where !known.contains(payload.txID) {
            items.append(payload)
            known.insert(payload.txID)
        }
        pending = items
        persist(items)
    }
}
