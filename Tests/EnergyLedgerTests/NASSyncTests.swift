import XCTest
import SwiftData
@testable import EnergyLedger

/// NAS 增量同步测试：开关默认关闭、三条正式账单入口、HTTPS 与 Bearer 鉴权、
/// 结构化载荷字段边界、失败持久化重试与交易 ID 幂等去重。
final class NASSyncTests: XCTestCase {
    private var savedDefaults: (enabled: Bool, endpoint: String?, token: String?)?
    private var queueFile: URL!

    override func setUp() {
        super.setUp()
        savedDefaults = (
            UserDefaults.standard.bool(forKey: AppConfiguration.DefaultsKey.nasSyncEnabled),
            UserDefaults.standard.string(forKey: AppConfiguration.DefaultsKey.nasSyncEndpoint),
            SecurityService.nasSyncToken
        )
        UserDefaults.standard.removeObject(forKey: AppConfiguration.DefaultsKey.nasSyncEnabled)
        UserDefaults.standard.removeObject(forKey: AppConfiguration.DefaultsKey.nasSyncEndpoint)
        SecurityService.clearNASSyncToken()
        queueFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("nas-sync-test-\(UUID().uuidString).json")
        NASSyncService.setQueueFileForTesting(queueFile)
        NASSyncService.clearQueue()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockSyncProtocol.self]
        NASSyncService.urlSession = URLSession(configuration: configuration)
        NASSyncService.retryDelay = 0
        NASSyncService.autoFlushEnabled = false
        MockSyncProtocol.reset()
    }

    override func tearDown() {
        NASSyncService.clearQueue()
        NASSyncService.setQueueFileForTesting(nil)
        NASSyncService.urlSession = .shared
        NASSyncService.retryDelay = 10
        NASSyncService.autoFlushEnabled = true
        if let savedDefaults {
            UserDefaults.standard.set(savedDefaults.enabled, forKey: AppConfiguration.DefaultsKey.nasSyncEnabled)
            if let endpoint = savedDefaults.endpoint {
                UserDefaults.standard.set(endpoint, forKey: AppConfiguration.DefaultsKey.nasSyncEndpoint)
            } else {
                UserDefaults.standard.removeObject(forKey: AppConfiguration.DefaultsKey.nasSyncEndpoint)
            }
            SecurityService.setNASSyncToken(savedDefaults.token ?? "")
        }
        try? FileManager.default.removeItem(at: queueFile)
        super.tearDown()
    }

    private func makeContext() throws -> ModelContext {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        return context
    }

    private func enableSync(endpoint: String = "https://nas.example.ts.net/ledger", token: String = "test-token") {
        NASSyncConfiguration(isEnabled: true, endpoint: endpoint, token: token).save()
    }

    private func category(named name: String, in context: ModelContext) throws -> EnergyLedger.Category {
        try XCTUnwrap(CategoryRepository.fetchAll(in: context).first { $0.name == name })
    }

    func testDisabledByDefaultDoesNotSendAnything() throws {
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        _ = try TransactionService.saveManual(
            ManualTransactionInput(
                amount: Decimal(string: "18.50")!,
                type: .expense,
                merchant: "某便利店",
                categoryID: food.id,
                transactionDate: TestFixtures.captureDate
            ),
            context: context
        )
        XCTAssertFalse(NASSyncConfiguration.load().isEnabled)
        XCTAssertEqual(MockSyncProtocol.requestCount, 0)
        XCTAssertEqual(NASSyncService.pendingCount(), 0)
    }

    func testManualTransactionPostsStructuredSummaryWithBearerAuth() async throws {
        enableSync()
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        let tx = try TransactionService.saveManual(
            ManualTransactionInput(
                amount: Decimal(string: "18.50")!,
                type: .expense,
                merchant: "某便利店",
                categoryID: food.id,
                transactionDate: TestFixtures.captureDate,
                platform: "微信支付"
            ),
            context: context
        )
        await NASSyncService.flushAsync()

        XCTAssertEqual(MockSyncProtocol.requestCount, 1)
        let request = try XCTUnwrap(MockSyncProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertEqual(request.url?.scheme, "https")
        let body = try XCTUnwrap(MockSyncProtocol.bodies.first)
        XCTAssertEqual(body["tx_id"] as? String, tx.id.uuidString)
        XCTAssertEqual(body["amount"] as? String, "18.50")
        XCTAssertEqual(body["merchant"] as? String, "某便利店")
        XCTAssertEqual(body["category_name"] as? String, "餐饮美食")
        XCTAssertEqual(body["platform"] as? String, "微信支付")
        XCTAssertEqual(body["type"] as? String, "expense")
        XCTAssertNotNil(body["transaction_date"] as? String)
        XCTAssertNil(body["ocr_summary"])
        XCTAssertNil(body["image_data"])
        XCTAssertEqual(NASSyncService.pendingCount(), 0)
    }

    func testOCRAutoPostRetriesAfterServerFailure() async throws {
        enableSync()
        MockSyncProtocol.reset(statuses: [500, 200])
        let context = try makeContext()
        let outcome = try TransactionService.process(
            lines: TestFixtures.wechatSuccess,
            now: TestFixtures.captureDate,
            context: context
        )
        guard case .posted = outcome else {
            return XCTFail("预期自动入账成功")
        }
        XCTAssertEqual(NASSyncService.pendingCount(), 1)

        await NASSyncService.flushAsync()
        XCTAssertEqual(MockSyncProtocol.requestCount, 1)
        XCTAssertEqual(NASSyncService.pendingCount(), 1, "服务端 500 时待发队列必须保留")

        await NASSyncService.flushAsync()
        XCTAssertEqual(MockSyncProtocol.requestCount, 2)
        XCTAssertEqual(NASSyncService.pendingCount(), 0, "重试成功后应移出队列")
    }

    func testIngestionAndPendingResolutionBothEnqueue() async throws {
        enableSync()
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)

        let draft = TransactionDraft(
            amount: Decimal(string: "25.00")!,
            type: .expense,
            merchant: "星巴克",
            categoryHint: "餐饮美食",
            transactionDate: TestFixtures.captureDate,
            sourceKind: .voice
        )
        let outcomes = try TransactionIngestionService.ingest([draft], now: TestFixtures.captureDate, context: context)
        XCTAssertEqual(outcomes.count, 1)

        let pending = PendingTransaction(
            recognizedText: "待核实消费",
            candidateAmount: Decimal(string: "9.90")!,
            candidateMerchant: "某快餐店",
            candidateDate: TestFixtures.captureDate,
            candidateType: .expense,
            suggestedCategoryID: food.id
        )
        context.insert(pending)
        try context.save()
        let resolved = try TransactionService.resolvePending(
            pending,
            amount: Decimal(string: "9.90")!,
            type: .expense,
            merchant: "某快餐店",
            categoryID: food.id,
            date: TestFixtures.captureDate,
            platform: nil,
            paymentMethod: nil,
            action: .confirm,
            context: context
        )
        XCTAssertNotNil(resolved)
        XCTAssertEqual(NASSyncService.pendingCount(), 2)

        await NASSyncService.flushAsync()
        XCTAssertEqual(MockSyncProtocol.requestCount, 2)
        let ids = Set(MockSyncProtocol.bodies.compactMap { $0["tx_id"] as? String })
        XCTAssertEqual(ids.count, 2, "按交易 ID 去重，不同账单应各发一次")
        XCTAssertEqual(NASSyncService.pendingCount(), 0)
    }

    func testConfigurationRejectsPlainHTTPAndMissingToken() {
        XCTAssertNil(NASSyncConfiguration(isEnabled: true, endpoint: "http://nas.local/ledger", token: "t").validatedEndpoint)
        XCTAssertNil(NASSyncConfiguration(isEnabled: true, endpoint: "https://", token: "t").validatedEndpoint)
        XCTAssertFalse(NASSyncConfiguration(isEnabled: true, endpoint: "https://nas.local/ledger", token: "  ").canSync)
        XCTAssertTrue(NASSyncConfiguration(isEnabled: true, endpoint: "https://nas.local/ledger", token: "t").canSync)
        XCTAssertFalse(NASSyncConfiguration.load().canSync, "默认配置不可同步")
    }
}

private final class MockSyncProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var statuses: [Int] = []
    private static var requestsValue: [URLRequest] = []
    private static var bodiesValue: [[String: Any]] = []
    private static var networkError = false

    static func reset(statuses: [Int] = [], networkError: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        self.statuses = statuses
        self.networkError = networkError
        requestsValue = []
        bodiesValue = []
    }

    static var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return requestsValue.count
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requestsValue
    }

    static var bodies: [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return bodiesValue
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let shouldFail = MockSyncProtocol.lock.withLock {
            MockSyncProtocol.requestsValue.append(request)
            if let body = request.httpBody,
               let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                MockSyncProtocol.bodiesValue.append(object)
            }
            return MockSyncProtocol.networkError
        }
        if shouldFail {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let status = MockSyncProtocol.lock.withLock {
            MockSyncProtocol.statuses.isEmpty ? 200 : MockSyncProtocol.statuses.removeFirst()
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("ok".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
