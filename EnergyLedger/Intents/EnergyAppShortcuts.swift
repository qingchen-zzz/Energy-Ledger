import Foundation
import AppIntents

/// 向「快捷指令」App 暴露背面轻点记账动作。
/// 绑定方式：iPhone「设置 → 辅助功能 → 触控 → 轻点背面 → 轻点两下 / 轻点三下」，
/// 选择对应的快捷指令（快捷指令内容：截屏 → 本 App 的「双击背面 · 截屏记账」）。
/// App 不直接监听背板手势，遵循 iOS 系统隐私与辅助功能规范。
struct EnergyAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: EnergyScreenshotImportIntent(),
            phrases: [
                "用 \(.applicationName) 识别截图",
                "用 \(.applicationName) 自动记账"
            ],
            shortTitle: "识别付款截图",
            systemImageName: "doc.text.viewfinder"
        )
        AppShortcut(
            intent: EnergyBackTapDoubleIntent(),
            phrases: [
                "用 \(.applicationName) 双击背面记账",
                "用 \(.applicationName) 双击背面截屏记账"
            ],
            shortTitle: "双击背面 · 截屏记账",
            systemImageName: "hand.tap"
        )
        AppShortcut(
            intent: EnergyBackTapTripleIntent(),
            phrases: [
                "用 \(.applicationName) 三击背面拍照记账",
                "用 \(.applicationName) 三击背面记账"
            ],
            shortTitle: "三击背面 · 相册记账",
            systemImageName: "camera"
        )
    }
}

/// 轻点背面两下：接收「截屏」动作输出，本地 OCR 入账，并在真正的系统灵动岛（Live Activity）显示进度与结果。
/// 采用 LiveActivityIntent：快捷指令在后台运行该 Intent 时，ActivityKit 允许其启动/更新实时活动，
/// 因此 App 不在前台也会在灵动岛弹出卡片（island 只会对前台 App 自身的活动做抑制）。
struct EnergyBackTapDoubleIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Energy 记账 · 双击背面截屏记账"
    static let description = IntentDescription("背面轻点两下触发：本地识别付款截图并自动入账，灵动岛同步显示状态。")
    static let openAppWhenRun = false
    static let isDiscoverable = true

    @Parameter(title: "付款截图", description: "由快捷指令的“截屏”动作输出传入")
    var screenshot: IntentFile?

    func perform() async throws -> some IntentResult {
        await BackTapCaptureService.handle(count: 2, screenshotData: screenshot?.data)
        return .result()
    }
}

/// 轻点背面三下：打开相册/拍照识别账单，灵动岛显示等待状态。
struct EnergyBackTapTripleIntent: AppIntent {
    static let title: LocalizedStringResource = "Energy 记账 · 三击背面相册记账"
    static let description = IntentDescription("背面轻点三下触发：打开相册选择账单截图并本地识别入账。")
    static let openAppWhenRun = true
    static let isDiscoverable = true

    func perform() async throws -> some IntentResult {
        await BackTapCaptureService.handle(count: 3)
        return .result()
    }
}
