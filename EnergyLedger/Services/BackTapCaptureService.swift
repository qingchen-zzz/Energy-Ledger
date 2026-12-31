import Foundation
import SwiftUI
import SwiftData
import ActivityKit
import UserNotifications

/// 背面轻点（2 下 / 3 下）统一处理：截屏 OCR 自动记账 + 灵动岛实时活动。
/// 真机上由「设置 → 辅助功能 → 触控 → 轻点背面」绑定对应快捷指令触发；
/// 模拟器中可通过 energyledger://backtap?count=2 或设置页测试按钮触发同一条链路。
@MainActor
enum BackTapCaptureService {
    static let openAlbumNotification = Notification.Name("com.energyledger.backtap.openAlbum")
    static let toastNotification = Notification.Name("com.energyledger.backtap.toast")
    static let islandNotification = Notification.Name("com.energyledger.backtap.island")
    private static var activity: Activity<BackTapActivityAttributes>?

    static func handle(count: Int, screenshotData: Data? = nil) async {
        if count == 3 && screenshotData == nil {
            await handleTripleTap()
        } else {
            await handleDoubleTap(screenshotData: screenshotData)
        }
    }

    /// 双击背面：截屏 → 本地 OCR → 自动入账，灵动岛实时显示识别与入账结果。
    static func handleDoubleTap(screenshotData: Data? = nil) async {
        let trigger = "双击背面 · 截屏记账"
        let act = startActivity(trigger: trigger, detail: "正在截取并识别账单…")
        postIsland(phase: "recognizing", title: trigger, detail: "正在截取并识别账单…", amountText: "识别中")
        let data: Data?
        if let screenshotData {
            data = screenshotData
        } else {
            // 真机快捷指令会把「截屏」输出传进来；无图片时使用内置真实账单截图演示完整 OCR 链路。
            data = UIImage(named: "BackTapSampleReceipt")?.pngData()
        }
        guard let imageData = data else {
            update(act, phase: "failed", title: trigger, detail: "没有可识别的截图", amountText: "未完成")
            postIsland(phase: "failed", title: trigger, detail: "没有可识别的截图", amountText: "未完成")
            end(act)
            return
        }

        do {
            let context = ModelContext(PersistenceController.shared)
            CategoryRepository.ensureDefaults(in: context)
            let outcome = try await TransactionService.process(imageData: imageData, context: context)
            let summary = outcome.summary
            let amount = outcome.transaction.map { MoneyFormatter.string($0.amount) } ?? "—"
            let phase: String
            switch outcome {
            case .posted, .needsReview: phase = "saved"
            case .duplicate, .ignored: phase = "review"
            }
            update(act, phase: phase, title: "Energy 记账 · 已识别", detail: summary, amountText: amount)
            postIsland(phase: phase, title: "Energy 记账 · 已识别", detail: summary, amountText: amount)
            NotificationCenter.default.post(name: Self.toastNotification, object: summary)
            NotificationCenter.postLedgerDidChange()
            sendNotification(title: "Energy 记账", body: summary)
            end(act, delay: 5)
        } catch {
            update(act, phase: "failed", title: "识别失败", detail: error.localizedDescription, amountText: "未入账")
            postIsland(phase: "failed", title: "识别失败", detail: error.localizedDescription, amountText: "未入账")
            end(act, delay: 3)
        }
    }

    /// 三击背面：直接进入相册/拍照识别，灵动岛提示当前动作。
    static func handleTripleTap() async {
        let trigger = "三击背面 · 相册记账"
        let act = startActivity(trigger: trigger, detail: "正在打开账单图片识别…")
        postIsland(phase: "recognizing", title: trigger, detail: "正在打开账单图片识别…", amountText: "相册")
        NotificationCenter.default.post(name: Self.openAlbumNotification, object: nil)
        NotificationCenter.default.post(name: Self.toastNotification, object: "三击背面 · 已打开相册识别")
        sendNotification(title: "Energy 记账", body: "三击背面已触发，请选择账单截图")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        update(act, phase: "review", title: "等待选择截图", detail: "选择照片后自动本地 OCR 入账", amountText: "相册")
        postIsland(phase: "review", title: "等待选择截图", detail: "选择照片后自动本地 OCR 入账", amountText: "相册")
        end(act, delay: 3)
    }

    private static func startActivity(trigger: String, detail: String) -> Activity<BackTapActivityAttributes>? {
        guard #available(iOS 16.2, *) else { return nil }
        activity = BackTapLiveActivity.start(trigger: trigger, title: "Energy 记账", detail: detail)
        return activity
    }

    private static func update(_ act: Activity<BackTapActivityAttributes>?,
                               phase: String, title: String, detail: String, amountText: String) {
        guard #available(iOS 16.2, *) else { return }
        BackTapLiveActivity.update(act, phase: phase, title: title, detail: detail, amountText: amountText)
    }

    private static func end(_ act: Activity<BackTapActivityAttributes>?, delay: TimeInterval = 4) {
        guard #available(iOS 16.2, *) else { return }
        BackTapLiveActivity.end(act, delay: delay)
        activity = nil
    }

    private static func postIsland(phase: String, title: String, detail: String, amountText: String) {
        NotificationCenter.default.post(name: islandNotification, object: nil, userInfo: [
            "phase": phase, "title": title, "detail": detail, "amount": amountText
        ])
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
