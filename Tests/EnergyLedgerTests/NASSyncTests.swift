import XCTest
import SwiftData
@testable import EnergyLedger

/// NAS 每日批量同步测试：默认关闭、WebDAV 鉴权、按日期 JSON 合并幂等、
/// 累计 CSV（金额/具体时间/类别）与失败持久化重试。
final class NASSyncTests: XCTestCase {
    private var savedDefaults: (enabled: Bool, endpoint: String?, username: String?, password: String?)?
    private var queueFile: URL!

    override func setUp() {
        super.setUp()
        savedDefaults = (
            UserDefaults.standard.bool(forKey: AppConfiguration.DefaultsKey.nasSyncEnabled),
            UserDefaults.standard.string(forKey: AppConfiguration.DefaultsKey.nasSyncEndpoint),
            UserDefaults.standard.string(forKey: AppConfiguration.DefaultsKey.nasSyncUsername),
            SecurityService.nasSyncPassword
        )
        UserDefaults.standard.removeObject(forKey: AppConfiguration.DefaultsKey.nasSyncEnabled)
        UserDefaults.standard.removeObject(forKey: AppConfiguration.DefaultsKey.nasSyncEndpoint)
        UserDefaults.standard.removeObject(forKey: AppConfiguration.DefaultsKey.nasSyncUsername)
        SecurityService.setNASSyncPassword("")
        queueFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("nas-sync-test-\(UUID().uuidString).json")
        NASSyncService.setQueueFileForTesting(queueFile)
        NASSyncService.clearQueue()

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockWebDAVProtocol.self]
        NASSyncService.urlSession = URLSession(configuration: configuration)
        NASSyncService.retryDelay = 0
        MockWebDAVProtocol.reset()
    }

    override func tearDown() {
        NASSyncService.clearQueue()
        NASSyncService.resetTestingState()
        NASSyncService.urlSession = .shared
        NASSyncService.retryDelay = 60
        if let savedDefaults {
            UserDefaults.standard.set(savedDefaults.enabled, forKey: AppConfiguration.DefaultsKey.nasSyncEnabled)
            setOrRemove(savedDefaults.endpoint, AppConfiguration.DefaultsKey.nasSyncEndpoint)
            setOrRemove(savedDefaults.username, AppConfiguration.DefaultsKey.nasSyncUsername)
            SecurityService.setNASSyncPassword(savedDefaults.password ?? "")
        }
        try? FileManager.default.removeItem(at: queueFile)
        super.tearDown()
    }

    private func setOrRemove(_ value: String?, _ key: String) {
        if let value { UserDefaults.standard.set(value, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }

    private func makeContext() throws -> ModelContext {
        let container = try TestFixtures.makeContainer()
        let context = ModelContext(container)
        CategoryRepository.ensureDefaults(in: context)
        return context
    }

    private func enableSync(
        endpoint: String = "http://192.168.31.127:5005/qingchen 共享给我/workbuddy/energy-ledger/",
        username: String = "ai-test",
        password: String = "test-password"
    ) {
        NASSyncConfiguration(isEnabled: true, endpoint: endpoint, username: username, password: password).save()
    }

    private func category(named name: String, in context: ModelContext) throws -> EnergyLedger.Category {
        try XCTUnwrap(CategoryRepository.fetchAll(in: context).first { $0.name == name })
    }

    private func saveManual(
        amount: String,
        merchant: String,
        category: EnergyLedger.Category,
        date: Date,
        context: ModelContext
    ) throws {
        _ = try TransactionService.saveManual(
            ManualTransactionInput(
                amount: Decimal(string: amount)!,
                type: .expense,
                merchant: merchant,
                categoryID: category.id,
                transactionDate: date
            ),
            context: context
        )
    }

    func testDisabledByDefaultDoesNotQueueOrSend() throws {
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        try saveManual(amount: "18.50", merchant: "便利店", category: food, date: TestFixtures.captureDate, context: context)
        XCTAssertEqual(NASSyncService.pendingCount(), 0)
        XCTAssertTrue(MockWebDAVProtocol.requests.isEmpty)
    }

    func testDailyBatchWritesDateJSONAndCSVWithAmountTimeCategory() async throws {
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        let transport = try category(named: "交通出行", in: context)
        enableSync()

        let morning = TestFixtures.captureDate
        let evening = try XCTUnwrap(Calendar.current.date(byAdding: .hour, value: 3, to: morning))
        try saveManual(amount: "18.50", merchant: "便利店, 24小时", category: food, date: morning, context: context)
        try saveManual(amount: "6.00", merchant: "地铁", category: transport, date: evening, context: context)
        XCTAssertEqual(NASSyncService.pendingCount(), 2)
        XCTAssertTrue(MockWebDAVProtocol.requests.isEmpty, "入账时不应逐条即时联网")

        let success = await NASSyncService.syncPendingDailyAsync()
        XCTAssertTrue(success)
        XCTAssertEqual(NASSyncService.pendingCount(), 0)

        let dateKey = NASSyncService.localDateFormatter.string(from: morning)
        let jsonPath = "/qingchen%20%E5%85%B1%E4%BA%AB%E7%BB%99%E6%88%91/workbuddy/energy-ledger/\(dateKey).json"
        let csvPath = "/qingchen%20%E5%85%B1%E4%BA%AB%E7%BB%99%E6%88%91/workbuddy/energy-ledger/energy-ledger.csv"
        let daily = try XCTUnwrap(MockWebDAVProtocol.files[jsonPath]).flatMap {
            try? JSONDecoder().decode(NASDailyLedgerFile.self, from: $0)
        }
        XCTAssertEqual(daily?.date, dateKey)
        XCTAssertEqual(daily?.transactions.count, 2)
        XCTAssertTrue(daily?.transactions.contains { $0.amount == "18.50" && $0.categoryName == "餐饮美食" } ?? false)
        XCTAssertTrue(daily?.transactions.contains { $0.amount == "6" && $0.categoryName == "交通出行" } ?? false)

        let csvText = try XCTUnwrap(MockWebDAVProtocol.files[csvPath]).flatMap { String(data: $0, encoding: .utf8) }
        XCTAssertTrue(csvText?.contains(NASSyncService.localTimeFormatter.string(from: morning)) ?? false)
        XCTAssertTrue(csvText?.contains(",18.50,expense,\"便利店, 24小时\",餐饮美食") ?? false)
        XCTAssertTrue(MockWebDAVProtocol.requests.allSatisfy {
            $0.auth == "Basic \(Data("ai-test:test-password".utf8).base64EncodedString())"
        })
    }

    func testSecondBatchMergesIntoExistingDateFileWithoutLoss() async throws {
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        enableSync()
        try saveManual(amount: "10.00", merchant: "早餐店", category: food, date: TestFixtures.captureDate, context: context)
        XCTAssertTrue(await NASSyncService.syncPendingDailyAsync())

        try saveManual(amount: "25.00", merchant: "午餐店", category: food, date: TestFixtures.captureDate, context: context)
        XCTAssertTrue(await NASSyncService.syncPendingDailyAsync())

        let dateKey = NASSyncService.localDateFormatter.string(from: TestFixtures.captureDate)
        let jsonPath = "/qingchen%20%E5%85%B1%E4%BA%AB%E7%BB%99%E6%88%91/workbuddy/energy-ledger/\(dateKey).json"
        let daily = try XCTUnwrap(MockWebDAVProtocol.files[jsonPath]).flatMap {
            try? JSONDecoder().decode(NASDailyLedgerFile.self, from: $0)
        }
        XCTAssertEqual(daily?.transactions.count, 2)
        let csvPath = "/qingchen%20%E5%85%B1%E4%BA%AB%E7%BB%99%E6%88%91/workbuddy/energy-ledger/energy-ledger.csv"
        let csvText = try XCTUnwrap(MockWebDAVProtocol.files[csvPath]).flatMap { String(data: $0, encoding: .utf8) }
        XCTAssertEqual(csvText?.components(separatedBy: "\n").filter { $0.contains("餐饮美食") }.count, 2)
    }

    func testFailureKeepsQueueForRetry() async throws {
        let context = try makeContext()
        let food = try category(named: "餐饮美食", in: context)
        enableSync()
        try saveManual(amount: "18.50", merchant: "便利店", category: food, date: TestFixtures.captureDate, context: context)

        MockWebDAVProtocol.failPUT = true
        XCTAssertFalse(await NASSyncService.syncPendingDailyAsync())
        XCTAssertEqual(NASSyncService.pendingCount(), 1)

        MockWebDAVProtocol.failPUT = false
        XCTAssertTrue(await NASSyncService.syncPendingDailyAsync())
        XCTAssertEqual(NASSyncService.pendingCount(), 0)
    }

    func testEndpointValidationAllowsLocalHTTPAndHTTPSOnly() {
        XCTAssertNotNil(NASSyncConfiguration(isEnabled: true, endpoint: "http://192.168.31.127:5005/a b/", username: "u", password: "p").normalizedDirectoryURL)
        XCTAssertNotNil(NASSyncConfiguration(isEnabled: true, endpoint: "https://nas.example.ts.net/ledger/", username: "u", password: "p").normalizedDirectoryURL)
        XCTAssertNil(NASSyncConfiguration(isEnabled: true, endpoint: "http://nas.example.com/ledger/", username: "u", password: "p").normalizedDirectoryURL)
        XCTAssertNil(NASSyncConfiguration(isEnabled: true, endpoint: "ftp://192.168.31.127/ledger/", username: "u", password: "p").normalizedDirectoryURL)
    }
}

private final class MockWebDAVProtocol: URLProtocol {
    static var files: [String: Data] = [:]
    static var requests: [(method: String, path: String, auth: String?, body: Data?)] = []
    static var failPUT = false

    static func reset() {
        files = [:]
        requests = []
        failPUT = false
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? ""
        Self.requests.append((method, path, request.value(forHTTPHeaderField: "Authorization"), request.httpBody))
        let status: Int
        var data = Data()
        switch method {
        case "MKCOL":
            status = 405
        case "PUT":
            if Self.failPUT {
                status = 500
            } else {
                Self.files[path] = request.httpBody ?? Data()
                status = 201
            }
        case "GET":
            if let stored = Self.files[path] {
                data = stored
                status = 200
            } else {
                status = 404
            }
        default:
            status = 405
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
