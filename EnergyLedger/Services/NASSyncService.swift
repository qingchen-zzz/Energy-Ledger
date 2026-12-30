import Foundation
import SwiftData

/// NAS 同步配置。默认关闭；只有用户手动开启并填写 HTTPS 地址与令牌后才允许发起网络请求。
struct NASSyncConfiguration: Equatable {
    var isEnabled: Bool
    var endpoint: String
    var token: String

    static func load(defaults: UserDefaults = .standard) -> NASSyncConfiguration {
        NASSyncConfiguration(
            isEnabled: defaults.bool(forKey: AppConfiguration.DefaultsKey.nasSyncEnabled),
            endpoint: defaults.string(forKey: AppConfiguration.DefaultsKey.nasSyncEndpoint) ?? "",
            token: SecurityService.nasSyncToken ?? ""
        )
    }

    func save(defaults: UserDefaults = .standard) {
        defaults.set(isEnabled, forKey: AppConfiguration.DefaultsKey.nasSyncEnabled)
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(trimmed, forKey: AppConfiguration.DefaultsKey.nasSyncEndpoint)
        SecurityService.setNASSyncToken(token)
    }

    /// 只允许 HTTPS：不添加 ATS 例外，配合 Tailscale 等组网在 NAS 侧终结 TLS。
    var validatedEndpoint: URL? {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    var canSync: Bool {
        isEnabled && validatedEndpoint != nil && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
}

/// 入账成功后的增量推送：本地先落库，再异步入队与发送；失败持久化排队重试，绝不阻塞或影响本地账单。
enum NASSyncService {
    private static let lock = NSLock()
    private static let maxQueueSize = 500
    private static var queueFileOverride: URL?
    private static var pending: [NASSyncPayload]?
    private static var isFlushing = false

    /// 仅供单元测试注入 mock 会话与队列文件、关闭自动发送。
    static var urlSession: URLSession = .shared
    static var retryDelay: TimeInterval = 10
    static var autoFlushEnabled = true

    static func setQueueFileForTesting(_ url: URL?) {
        lock.lock()
        defer { lock.unlock() }
        queueFileOverride = url
        pending = nil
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

    /// 统一入口：在各条「新增正式账单」写入 SwiftData 成功后调用。
    static func enqueueNewTransactions(_ transactions: [Transaction], context: ModelContext) {
        let config = NASSyncConfiguration.load()
        guard config.canSync else { return }
        let categories = CategoryRepository.fetchAll(in: context)
        let names = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
        let payloads = transactions.compactMap { NASSyncPayload(transaction: $0, categoryNames: names) }
        guard !payloads.isEmpty else { return }
        enqueue(payloads)
        if autoFlushEnabled { flush() }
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

    static func flush() {
        guard NASSyncConfiguration.load().canSync else { return }
        Task { await flushAsync() }
    }

    /// 串行发送待发队列；HTTP 2xx 视为成功并移除该条，其余保留并安排退避重试。
    static func flushAsync() async {
        let config = NASSyncConfiguration.load()
        guard config.canSync, let endpoint = config.validatedEndpoint else { return }
        lock.lock()
        if isFlushing {
            lock.unlock()
            return
        }
        isFlushing = true
        let snapshot = currentQueue()
        lock.unlock()

        var failed = false
        for payload in snapshot {
            do {
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
                request.timeoutInterval = 10
                request.httpBody = try JSONEncoder().encode(payload)
                let (_, response) = try await urlSession.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    failed = true
                    break
                }
                lock.lock()
                var remaining = currentQueue()
                remaining.removeAll { $0.txID == payload.txID }
                pending = remaining
                persist(remaining)
                lock.unlock()
            } catch {
                failed = true
                break
            }
        }

        lock.lock()
        isFlushing = false
        let stillPending = currentQueue().count
        lock.unlock()

        if failed, stillPending > 0, retryDelay > 0 {
            let delay = retryDelay
            Task {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                await flushAsync()
            }
        }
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
