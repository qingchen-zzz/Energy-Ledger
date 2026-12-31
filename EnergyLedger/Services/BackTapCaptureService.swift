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
    static func handleDoubleTap(screenshotData: Data? = nil) async {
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
        } else {
            // 真机快捷指令会把「截屏」输出传进来；无图片时使用内置真实账单截图演示完整 OCR 链路。
            data = UIImage(named: "BackTapSampleReceipt")?.pngData()
        }
        guard let imageData = data else {
            update(act, phase: "failed", title: "没有可识别的截图", subtitle: stamp, amountText: "未完成", progress: 0)
            scheduleEnd(act, after: 14)
            return
        }

        do {
            let context = ModelContext(PersistenceController.shared)
            CategoryRepository.ensureDefaults(in: context)
            let outcome = try await TransactionService.process(imageData: imageData, context: context)
            let amount = outcome.transaction.map { MoneyFormatter.string($0.amount) } ?? "—"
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
            update(act, phase: phase, title: title, subtitle: stamp, amountText: amount, progress: progress)
            NotificationCenter.default.post(name: Self.toastNotification, object: outcome.summary)
            NotificationCenter.postLedgerDidChange()
            sendNotification(title: "Energy 记账", body: outcome.summary)
            // 结果卡片保留 20 秒，用户可点灵动岛上的「关闭」或「修改」。
            scheduleEnd(act, after: 20)
        } catch {
            update(act, phase: "failed", title: "未识别到可记账内容，本次未新增记录", subtitle: stamp, amountText: "未入账", progress: 0)
            scheduleEnd(act, after: 14)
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
        scheduleEnd(act, after: 20)
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy.MM.dd HH:mm"
        return formatter.string(from: date)
    }

    private static func startActivity(trigger: String, phase: String, title: String, subtitle: String,
                                      amountText: String, progress: Double) -> Activity<BackTapActivityAttributes>? {
        guard #available(iOS 16.2, *) else { return nil }
        activity = BackTapLiveActivity.start(
            trigger: trigger,
            phase: phase,
            title: title,
            subtitle: subtitle,
            amountText: amountText,
            progress: progress
        )
        return activity
    }

    private static func update(_ act: Activity<BackTapActivityAttributes>?,
                               phase: String, title: String, subtitle: String, amountText: String, progress: Double) {
        guard #available(iOS 16.2, *) else { return }
        BackTapLiveActivity.update(act, phase: phase, title: title, subtitle: subtitle, amountText: amountText, progress: progress)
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
