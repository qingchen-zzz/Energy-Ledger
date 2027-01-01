import Foundation
import AppIntents
import SwiftData

/// 由 iOS 快捷指令「截取屏幕」动作传入图片，在后台执行本地 OCR 并自动入账。
/// 与「双击背面 · 截屏记账」共用同一条链路：灵动岛实时活动（大肥鱼形象 + 进度 + 关闭/修改按钮），
/// 结果同时以对话框文字返回。推荐快捷指令只用「截取屏幕」+ 本动作两步，参数会自动接上一步输出。
struct EnergyScreenshotImportIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "fatfish记账 · 识别付款截图"
    static let description = IntentDescription("接收快捷指令截取的付款截图，本地 OCR 识别后自动记账，灵动岛同步显示结果。接在「截取屏幕」之后会自动接收上一步的截图。")
    /// iOS 17+ 后台运行方式；在 iOS 26 SDK 中该属性被标记为废弃，但仍是支持 iOS 17 的兼容写法。
    static let openAppWhenRun = false
    /// 不再暴露给快捷指令列表（统一用「双击背面 · 截屏记账」）；保留实现以兼容已创建的旧快捷指令。
    static let isDiscoverable = false

    @Parameter(title: "付款截图", description: "由快捷指令的“截屏”动作输出传入；接在「截取屏幕」之后会自动连上一步输出",
               supportedTypeIdentifiers: ["public.image"],
               inputConnectionBehavior: .connectToPreviousIntentResult)
    var screenshot: IntentFile?

    static var parameterSummary: some ParameterSummary {
        Summary("识别付款截图 \(\.$screenshot)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let file = screenshot else {
            return .result(dialog: IntentDialog("未收到截图，请在快捷指令中将「截取屏幕」的输出传入本操作。"))
        }
        let data = file.data
        guard !data.isEmpty else {
            return .result(dialog: IntentDialog("截图数据为空，未记账。"))
        }
        // 与「双击背面 · 截屏记账」同一条链路：OCR 入账 + 灵动岛（图标、关闭/修改按钮）。
        let summary = await BackTapCaptureService.handleDoubleTap(screenshotData: data)
        return .result(dialog: IntentDialog(stringLiteral: summary))
    }
}
