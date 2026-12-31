import XCTest
import Foundation
@testable import EnergyLedger

/// AI 省钱跟进：默认关闭、配置校验、NAS CSV 聚合统计与计划解析。
final class AIAdvisorTests: XCTestCase {
    func testDefaultDisabledAndURLNormalization() {
        let config = AIAdvisorConfiguration(
            isEnabled: false,
            baseURL: "https://api.deepseek.com/v1/",
            model: "deepseek-chat",
            apiKey: "dummy"
        )
        XCTAssertFalse(config.isEnabled)
        XCTAssertFalse(config.canCall)
        XCTAssertEqual(config.chatCompletionsURL?.absoluteString, "https://api.deepseek.com/v1/chat/completions")

        let local = AIAdvisorConfiguration(
            isEnabled: true,
            baseURL: "http://192.168.31.127:11434/v1",
            model: "qwen2.5:7b",
            apiKey: "ollama"
        )
        XCTAssertTrue(local.canCall)

        let insecurePublic = AIAdvisorConfiguration(
            isEnabled: true,
            baseURL: "http://example.com/v1",
            model: "m",
            apiKey: "k"
        )
        XCTAssertNil(insecurePublic.chatCompletionsURL)
        XCTAssertFalse(insecurePublic.canCall)
    }

    func testCSVRowAggregation() {
        let header = ["tx_id", "date", "time", "amount", "type", "merchant", "category_name", "platform", "payment_method", "source"]
        let today = Calendar.current.startOfDay(for: Date())
        let dateText = NASSyncService.localDateFormatter.string(from: today)
        let rows = [
            header,
            ["t1", dateText, "08:30:00", "25.50", "expense", "早餐店", "餐饮美食", "微信", "零钱", "screenshot"],
            ["t2", dateText, "19:15:00", "120", "expense", "超市", "日用百货", "支付宝", "余额", "screenshot"],
            ["t3", dateText, "20:00:00", "25.50", "expense", "咖啡", "餐饮美食", "微信", "零钱", "screenshot"],
            ["t4", dateText, "10:00:00", "500", "income", "工资", "收入", "", "", "manual"]
        ]
        let digest = AIAdvisorService.digestFromCSVRows(
            rows,
            start: Calendar.current.date(byAdding: .day, value: -29, to: today) ?? today,
            now: Date(),
            period: "近 30 天",
            budget: 1000,
            source: "NAS 账本"
        )
        XCTAssertEqual(digest.source, "NAS 账本")
        XCTAssertEqual(digest.transactionCount, 3)
        XCTAssertEqual(digest.totalExpense, Decimal(string: "171.00"))
        XCTAssertEqual(digest.categoryTotals.first?.name, "餐饮美食")
        XCTAssertEqual(digest.categoryTotals.first?.count, 2)
        XCTAssertTrue(digest.summaryJSON.contains("category_totals"))
    }

    func testSavingsPlanParsing() {
        let raw = """
        {"opportunities": 2, "monthly_saving": 50, "summary": "餐饮可适度压缩", "tips": ["减少外卖", "设置周预算"]}
        """
        let plan = AIAdvisorService.parsePlan(raw)
        XCTAssertNotNil(plan)
        XCTAssertEqual(plan?.opportunityCount, 2)
        XCTAssertEqual(plan?.estimatedMonthlySaving, "50")
        XCTAssertEqual(plan?.tips.count, 2)
        XCTAssertNil(AIAdvisorService.parsePlan("不是 JSON 的回答"))
    }
}
