import Foundation
import SwiftUI
import SwiftData
import ActivityKit
import UserNotifications
import UIKit

/// 背面轻点（2 下 / 3 下）统一处理：截屏 OCR 自动记账 + 真实系统灵动岛实时活动（ActivityKit）。
/// 真机上由「设置 → 辅助功能 → 触控 → 轻点背面」绑定对应快捷指令触发，快捷指令在后台运行 App Intent
///（LiveActivityIntent），因此系统会把 Live Activity 呈现在真正的灵动岛位置。
/// 模拟器中可通过设置页测试按钮或 energyledger://backtap?count=2 触发同一条链路。
@MainActor
enum BackTapCaptureService {
    static let openAlbumNotification = Notification.Name("com.energyledger.backtap.openAlbum")
    static let toastNotification = Notification.Name("com.energyledger.backtap.toast")
    private static var activity: Activity<BackTapActivityAttributes>?

    static func handle(count: Int, screenshotData: Data? = nil) async {
        if count == 3 && screenshotData == nil {
            await handleTripleTap()
        } else {
            await handleDoubleTap(screenshotData: screenshotData)
        }
    }

    /// 双击背面：截屏 → 本地 OCR → 自动入账，系统灵动岛实时显示识别与入账结果。
    /// 返回给快捷指令「识别付款截图」对话框展示的结果摘要。
    @discardableResult
    static func handleDoubleTap(screenshotData: Data? = nil) async -> String {
        let trigger = "双击背面 · 截屏记账"
        let startedAt = Date()
        let stamp = timestamp(startedAt)
        let act = startActivity(
            trigger: trigger,
            phase: "recognizing",
            title: "正在识别账单…",
            subtitle: stamp,
            amountText: "识别中",
            progress: 0.35
        )
        let data: Data?
        if let screenshotData {
            data = screenshotData
        } else if let inbox = consumeSimulatorScreenshot() {
            // 模拟器演示：桥接脚本先把「当前模拟器屏幕」截图放进 App Documents，
            // 双击时读进来走真实 OCR，等价于真机上「截屏 → 传给本动作」的输入。
            data = inbox
        } else {
            // 真机快捷指令必须把「截屏」动作的输出接到本动作的「付款截图」参数上。
            // 缺图时明确提示配置问题，绝不回退到固定样例图——否则每次识别同一张图必然判重复。
            data = nil
        }
        guard let imageData = data else {
            update(act, phase: "failed", title: "未收到截图 · 请检查快捷指令里截屏参数是否已连接", subtitle: stamp, amountText: "未完成", progress: 0,
                   alert: "未收到截图，请检查快捷指令里「截取屏幕」的输出是否接到「付款截图」参数。")
            scheduleEnd(act, after: Self.resultHoldSeconds)
            // 灵动岛可能被其他 App 的实时活动占用而看不到，用系统通知兜底提示结果。
            sendNotification(title: "Energy 记账", body: "未收到截图，请检查快捷指令里「截取屏幕」的输出是否接到「付款截图」参数。")
            return "未收到截图，请在快捷指令里把「截取屏幕」的输出接到本动作的「付款截图」参数。"
        }

        do {
            let context = ModelContext(PersistenceController.shared)
            CategoryRepository.ensureDefaults(in: context)
            let outcome = try await TransactionService.process(imageData: imageData, context: context)
            let amount = outcome.transaction.map { MoneyFormatter.string($0.amount) } ?? "—"
            // 识别成功时把消费类型带进灵动岛：金额 + 商户为主文案，类型 + 时间为次文案，
            // 保留 15 秒，用户看得清、来得及点「修改」决定要不要改。
            let categoryText: String
            if let tx = outcome.transaction, let categoryID = tx.categoryID {
                categoryText = CategoryRepository.fetchAll(in: context).first { $0.id == categoryID }?.name ?? ""
            } else {
                categoryText = ""
            }
            let phase: String
            let title: String
            let progress: Double
            switch outcome {
            case .posted(let tx):
                phase = "saved"
                title = "\(MoneyFormatter.string(tx.amount)) · \(tx.merchant)"
                progress = 1.0
            case .needsReview(let tx):
                phase = "review"
                title = "已保存待补充 · \(tx.merchant)"
                progress = 0.9
            case .duplicate:
                phase = "duplicate"
                title = "已跳过 · 疑似重复账单"
                progress = 1.0
            case .ignored:
                phase = "ignored"
                title = "未识别到可记账内容，本次未新增记录"
                progress = 0.0
            }
            // 结果出来时带 alert 更新：灵动岛展开 + 横幅提示，避免只显示角落的小圆环看不到文案。
            let alertText = categoryText.isEmpty ? title : "\(title) · \(categoryText)"
            update(act, phase: phase, title: title, subtitle: stamp, categoryText: categoryText, amountText: amount, progress: progress, alert: alertText)
            NotificationCenter.default.post(name: Self.toastNotification, object: outcome.summary)
            NotificationCenter.postLedgerDidChange()
            sendNotification(title: "Energy 记账", body: outcome.summary)
            // 识别成功（已入账/待补充）保留 15 秒：展示金额与类型，期间可点「修改」改错；
            // 失败/重复等状态仍为短停留。期间也可点「关闭」立即收起。
            let hold: TimeInterval = (phase == "saved" || phase == "review") ? Self.successHoldSeconds : Self.resultHoldSeconds
            scheduleEnd(act, after: hold)
            return outcome.summary
        } catch {
            update(act, phase: "failed", title: "未识别到可记账内容，本次未新增记录", subtitle: stamp, amountText: "未入账", progress: 0,
                   alert: "未识别到可记账内容，本次未新增记录")
            scheduleEnd(act, after: Self.resultHoldSeconds)
            sendNotification(title: "Energy 记账", body: "识别失败，未自动入账：\(error.localizedDescription)")
            return "识别失败，未自动入账：\(error.localizedDescription)"
        }
    }

    /// 三击背面：直接进入相册/拍照识别，灵动岛提示当前动作。
    static func handleTripleTap() async {
        let trigger = "三击背面 · 相册记账"
        let stamp = timestamp(Date())
        let act = startActivity(
            trigger: trigger,
            phase: "album",
            title: "三击背面 · 已打开相册",
            subtitle: stamp,
            amountText: "相册",
            progress: 0.5
        )
        NotificationCenter.default.post(name: Self.openAlbumNotification, object: nil)
        NotificationCenter.default.post(name: Self.toastNotification, object: "三击背面 · 已打开相册识别")
        sendNotification(title: "Energy 记账", body: "三击背面已触发，请选择账单截图")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        update(act, phase: "review", title: "等待选择账单截图 · 选好后自动入账", subtitle: stamp, amountText: "相册", progress: 0.7)
        scheduleEnd(act, after: 6)
    }

    /// 失败 / 重复 / 未识别等结果的停留时长（秒），短停留不长期占用灵动岛。
    private static let resultHoldSeconds: TimeInterval = 6
    /// 识别成功（已入账 / 待补充）的停留时长：展示金额与类型，给用户时间确认并点「修改」。
    private static let successHoldSeconds: TimeInterval = 10

    /// 模拟器演示专用：读取桥接脚本截下的「当前屏幕」图片并立刻删除，避免下次误用旧图。
    /// 真机编译不会包含这段逻辑，真机始终使用快捷指令传入的真实截屏。
    private static func consumeSimulatorScreenshot() -> Data? {
        #if targetEnvironment(simulator)
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let url = documents.appendingPathComponent("sim_backtap_input.png")
        guard let data = try? Data(contentsOf: url) else { return nil }
        try? FileManager.default.removeItem(at: url)
        return data
        #else
        return nil
        #endif
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy.MM.dd HH:mm"
        return formatter.string(from: date)
    }

    private static func startActivity(trigger: String, phase: String, title: String, subtitle: String,
                                      categoryText: String = "",
                                      amountText: String, progress: Double) -> Activity<BackTapActivityAttributes>? {
        guard #available(iOS 16.2, *) else { return nil }
        activity = BackTapLiveActivity.start(
            trigger: trigger,
            phase: phase,
            title: title,
            subtitle: subtitle,
            categoryText: categoryText,
            amountText: amountText,
            progress: progress
        )
        return activity
    }

    private static func update(_ act: Activity<BackTapActivityAttributes>?,
                               phase: String, title: String, subtitle: String,
                               categoryText: String = "",
                               amountText: String, progress: Double,
                               alert: String? = nil) {
        guard #available(iOS 16.2, *) else { return }
        BackTapLiveActivity.update(act, phase: phase, title: title, subtitle: subtitle, categoryText: categoryText, amountText: amountText, progress: progress, alert: alert)
    }

    /// 结果卡片需要在灵动岛里停留一段时间（结束中的活动会被系统立刻移出灵动岛，
    /// 因此保持 active 到展示结束再结束；并申请后台任务时间，保证 App 在后台也能按时收起）。
    private static func scheduleEnd(_ act: Activity<BackTapActivityAttributes>?, after delay: TimeInterval) {
        guard #available(iOS 16.2, *), let act else { return }
        activity = nil
        let bgTask = UIApplication.shared.beginBackgroundTask(withName: "BackTapIslandHold")
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            await act.end(nil, dismissalPolicy: .immediate)
            if bgTask != .invalid {
                UIApplication.shared.endBackgroundTask(bgTask)
            }
        }
    }

    private static func sendNotification(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let req = UNNotificationRequest(identifier: "backtap-\(UUID().uuidString)", content: content, trigger: nil)
            center.add(req)
        }
    }
}
