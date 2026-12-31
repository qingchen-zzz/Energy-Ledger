import SwiftUI
import AppIntents
import UIKit
import UniformTypeIdentifiers

struct AutoSetupView: View {
    @ObservedObject var settings: SettingsViewModel
    @State private var showImagePicker = false
    @State private var userConfirmedSetup = false
    @State private var testResult: String?

    private var connected: Bool {
        userConfirmedSetup && settings.lastTestSucceeded
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label(connected ? "已连接" : "待配置", systemImage: connected ? "checkmark.circle.fill" : "circle.dashed")
                        .font(.headline)
                        .foregroundStyle(connected ? AppTheme.incomeGreen : AppTheme.secondaryText)
                    Text("双击背板 → 快捷指令截屏 → 本地 OCR → 自动入账。App 不监听背板动作。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                    Text("App Intent 内置于主 App，直接读写主 App 默认沙盒数据库，不依赖 App Groups。")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                    if let date = UserDefaults.standard.object(forKey: AppConfiguration.DefaultsKey.lastTestDate) as? Date {
                        Text("最近识别测试：\(DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short))")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                }
                .padding(.vertical, 6)
            }

            Section("第一步：创建自动记账快捷指令（只需两步）") {
                Text("App 安装后，系统会自动在「快捷指令」中登记「双击背面 · 截屏记账」动作（无需额外安装）。新建快捷指令后添加：① 「截取屏幕」 ② 「Energy 记账 · 双击背面截屏记账」——第二个动作的「付款截图」参数会自动接上一步的截图输出，不用手动连。若没自动接上，长按该参数选「截取屏幕」的结果即可。")
                    .font(.subheadline)
                Text("只需这一条快捷指令：识别入账后会在灵动岛显示大肥鱼图标、进度以及「关闭 / 修改」按钮；灵动岛被其他实时活动占用时会发系统通知兜底。iOS 不开放由 App 替用户创建含「截取屏幕」系统动作的快捷指令，所以这一步只能手动做一次。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                ShortcutsLink()
                Button("打开快捷指令 App") {
                    if let url = URL(string: "shortcuts://") {
                        UIApplication.shared.open(url)
                    }
                }
            }

            Section("第二步：绑定轻点背面") {
                Text("设置 → 辅助功能 → 触控 → 轻点背面 → 轻点两下 → 选择「Energy 记账 - 双击背板自动记账」。")
                    .font(.subheadline)
                Button("打开系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }

            Section("第三步：完成测试") {
                Button {
                    showImagePicker = true
                } label: {
                    HStack {
                        Label("测试自动记账（选择一张付款截图）", systemImage: "doc.text.viewfinder")
                        Spacer()
                        if settings.isTesting { ProgressView() }
                    }
                }
                .disabled(settings.isTesting)

                Text("此按钮会真实执行 Vision OCR 与数据库保存逻辑；不使用模拟数据。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)

                if let testResult {
                    Text(testResult)
                        .font(.subheadline)
                        .foregroundStyle(settings.lastTestSucceeded ? AppTheme.incomeGreen : AppTheme.expenseRed)
                }

                Toggle("我已按前两步完成快捷指令与轻点背面配置", isOn: $userConfirmedSetup)
                Text("系统未向第三方 App 开放快捷指令安装状态的查询接口，因此此处只依据你的确认与实际测试结果显示“已连接”，不伪造安装成功状态。")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section("排查提示") {
                Text("若双击背板无反应：确认「轻点两下」已绑定该快捷指令；若运行后出现系统确认提示，请记录 iOS 版本并按 Docs/iOS系统限制说明.md 中的兼容方案处理。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }
        }
        .navigationTitle("自动记账设置")
        .fileImporter(isPresented: $showImagePicker, allowedContentTypes: [.image], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url) {
                        let summary = await settings.testRecognition(imageData: data)
                        testResult = summary
                    } else {
                        testResult = "无法读取所选图片"
                    }
                }
            case .failure(let error):
                testResult = "未选择图片：\(error.localizedDescription)"
            }
        }
    }
}
