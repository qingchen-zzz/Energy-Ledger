import SwiftUI
import SwiftData

struct AppearanceSettingsView: View {
    @AppStorage(AppConfiguration.DefaultsKey.appearance) private var appearance = "system"

    var body: some View {
        Form {
            Section {
                Picker("外观模式", selection: $appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色模式").tag("light")
                    Text("深色模式").tag("dark")
                }
                .pickerStyle(.inline)
            } footer: {
                Text("外观设置立即生效，首页、账单、统计、预算与设置页面均完整适配浅色和深色模式。")
            }
        }
        .navigationTitle("外观")
    }
}

struct BudgetPreferencesView: View {
    @AppStorage(AppConfiguration.DefaultsKey.budgetWarningThreshold) private var warningThreshold = 0.8
    @State private var defaultBudgetText = ""
    @State private var savedMessage: String?

    var body: some View {
        Form {
            Section {
                TextField("默认月预算金额", text: $defaultBudgetText)
                    .keyboardType(.decimalPad)
                Button("保存默认月预算") {
                    guard let amount = MoneyFormatter.decimal(from: defaultBudgetText), amount >= 0 else {
                        savedMessage = "请输入有效金额（可填 0 表示不启用默认预算）"
                        return
                    }
                    FinanceCalculationService.setDefaultMonthlyBudget(amount)
                    savedMessage = amount > 0 ? "已保存默认月预算 \(MoneyFormatter.string(amount))" : "已关闭默认月预算"
                }
            } header: {
                Text("默认月预算")
            } footer: {
                Text("某个月没有单独设置预算时，会自动使用默认月预算；在预算页修改某个月的金额不会影响其他月份。")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("即将超支提醒阈值")
                        Spacer()
                        Text("\(Int((warningThreshold * 100).rounded()))%").monospacedDigit().foregroundStyle(AppTheme.energyBlue)
                    }
                    Slider(value: $warningThreshold, in: 0.5...0.95, step: 0.05)
                    Text("达到该比例时提示「预算即将用完」；达到 100% 提示用完；超过 100% 提示具体超支金额。超支后仍可正常记账。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
            } header: {
                Text("预算提醒阈值")
            }

            Section {
                NavigationLink {
                    NotificationSettingsView()
                } label: {
                    Label("通知权限与提醒开关", systemImage: "bell")
                }
            } header: {
                Text("提醒")
            }

            if let savedMessage {
                Section { Text(savedMessage).font(.caption).foregroundStyle(AppTheme.incomeGreen) }
            }
        }
        .navigationTitle("预算管理设置")
        .onAppear {
            let value = FinanceCalculationService.defaultMonthlyBudget()
            defaultBudgetText = value > 0 ? MoneyFormatter.string(value, showSymbol: false) : ""
        }
    }
}

/// 商户规则管理：展示用户学习到的「商户 → 分类」规则，以及自定义商户/关键词规则。
struct MerchantRulesView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \UserClassificationRule.updatedAt, order: .reverse) private var learnedRules: [UserClassificationRule]
    @Query(sort: \MerchantRule.updatedAt, order: .reverse) private var customRules: [MerchantRule]
    @Query(sort: \Category.sortOrder) private var categories: [Category]
    @State private var showAddRule = false

    var body: some View {
        List {
            Section {
                if learnedRules.isEmpty {
                    Text("还没有学习记录。修改截图识别或导入账单的分类后，系统会自动记住该商户的分类偏好。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
                ForEach(learnedRules) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.originalMerchant).font(.subheadline.weight(.medium))
                            Text("已命中 \(rule.hitCount) 次 · \(rule.applyToFutureTransactions ? "应用于后续交易" : "仅单次")")
                                .font(.caption2).foregroundStyle(AppTheme.secondaryText)
                        }
                        Spacer()
                        Text(categoryName(rule.correctedCategoryID))
                            .font(.caption.weight(.medium)).foregroundStyle(AppTheme.energyBlue)
                    }
                }
                .onDelete { offsets in
                    for index in offsets { context.delete(learnedRules[index]) }
                    try? context.save()
                }
            } header: {
                Text("用户分类学习规则")
            } footer: {
                Text("左滑可删除学习规则；删除后该商户下次将重新按默认规则识别。")
            }

            Section("自定义商户规则") {
                if customRules.isEmpty {
                    Text("可添加“商户/关键词 → 分类”的固定规则，识别时优先级高于平台和通用关键词。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
                ForEach(customRules) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.merchantName).font(.subheadline.weight(.medium))
                            Text(keywordsText(rule)).font(.caption2).foregroundStyle(AppTheme.secondaryText).lineLimit(2)
                        }
                        Spacer()
                        Text(rule.categoryID.map(categoryName) ?? "未指定分类")
                            .font(.caption.weight(.medium)).foregroundStyle(AppTheme.energyBlue)
                    }
                }
                .onDelete { offsets in
                    for index in offsets { context.delete(customRules[index]) }
                    try? context.save()
                }
                Button {
                    showAddRule = true
                } label: {
                    Label("新增商户规则", systemImage: "plus.circle")
                }
            }
        }
        .navigationTitle("商户规则")
        .sheet(isPresented: $showAddRule) {
            MerchantRuleEditor(categories: categories.filter { $0.type == .expense })
        }
    }

    private func categoryName(_ id: UUID) -> String {
        categories.first { $0.id == id }?.name ?? "已删除分类"
    }

    private func keywordsText(_ rule: MerchantRule) -> String {
        let keys = rule.keywords.isEmpty ? ["无附加关键词"] : rule.keywords
        return "关键词：" + keys.joined(separator: "、")
    }
}

private struct MerchantRuleEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let categories: [Category]
    @State private var merchantName = ""
    @State private var keywordsText = ""
    @State private var categoryID: UUID?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("商户名称（如 学校食堂）", text: $merchantName)
                    TextField("附加关键词，用逗号分隔", text: $keywordsText)
                    Picker("默认分类", selection: $categoryID) {
                        Text("请选择分类").tag(nil as UUID?)
                        ForEach(categories) { Text($0.name).tag(Optional($0.id)) }
                    }
                } footer: {
                    Text("同一商户出现多个关键词时，任一关键词命中即可应用该分类。")
                }
                if let error { Section { Text(error).font(.caption).foregroundStyle(.red) } }
            }
            .navigationTitle("新增商户规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        let name = merchantName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { error = "请输入商户名称"; return }
                        guard let categoryID else { error = "请选择分类"; return }
                        let keywords = keywordsText
                            .components(separatedBy: CharacterSet(charactersIn: ",，、\n"))
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        context.insert(MerchantRule(merchantName: name, categoryID: categoryID, direction: .expense, keywords: keywords, isUserDefined: true))
                        try? context.save()
                        dismiss()
                    }.fontWeight(.semibold)
                }
            }
            .onAppear { if categoryID == nil { categoryID = categories.first?.id } }
        }
    }
}

/// App 图标切换（iOS 26+ 分层 Icon Composer 液态玻璃图标，使用系统备用图标 API）。
struct AppIconSettingsView: View {
    private struct IconChoice: Identifiable {
        let name: String?
        let title: String
        let subtitle: String
        let preview: String
        var id: String { name ?? "__primary__" }
    }

    private let choices: [IconChoice] = [
        IconChoice(name: nil, title: "鲸鱼女仆 · 液态玻璃", subtitle: "默认 · 蓝色玻璃高光与折射", preview: "IconPreviewDefault"),
        IconChoice(name: "AppIconGlassCoin", title: "金色 ¥ 玻璃币", subtitle: "蓝色背景 + 玻璃金币", preview: "IconPreviewCoin"),
        IconChoice(name: "AppIconMidnight", title: "午夜蓝 · 液态玻璃", subtitle: "深色玻璃光效", preview: "IconPreviewMidnight"),
    ]

    @State private var current: String? = UIApplication.shared.alternateIconName
    @State private var message: String?

    var body: some View {
        List {
            Section {
                ForEach(choices) { choice in
                    Button {
                        select(choice)
                    } label: {
                        HStack(spacing: 14) {
                            Image(choice.preview)
                                .resizable()
                                .frame(width: 60, height: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(choice.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.primaryText)
                                Text(choice.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondaryText)
                            }
                            Spacer()
                            if current == choice.name {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(AppTheme.energyBlue)
                                    .font(.title3)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("选择主屏幕图标")
            } footer: {
                Text("三套图标均采用 Icon Composer 分层格式，在 iOS 26 及以上自动呈现液态玻璃高光、折射与深色/透明外观；切换时系统会弹出确认提示。")
            }
            if let message {
                Section { Text(message).font(.caption).foregroundStyle(AppTheme.secondaryText) }
            }
        }
        .navigationTitle("App 图标")
        .onAppear { current = UIApplication.shared.alternateIconName }
    }

    private func select(_ choice: IconChoice) {
        guard UIApplication.shared.supportsAlternateIcons else {
            message = "当前系统不支持动态更换图标"
            return
        }
        UIApplication.shared.setAlternateIconName(choice.name) { error in
            DispatchQueue.main.async {
                if let error {
                    message = "切换失败：\(error.localizedDescription)"
                } else {
                    current = choice.name
                    message = "已切换为「\(choice.title)」"
                }
            }
        }
    }
}

/// 背面轻点（2 下 / 3 下）说明与模拟测试入口。
struct BackTapSettingsView: View {
    @State private var testing = false

    var body: some View {
        List {
            Section("系统绑定步骤") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("iOS 不允许第三方 App 直接监听背板敲击，需通过系统「轻点背面」绑定快捷指令：")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                    Text("1. 打开 iPhone「设置 → 辅助功能 → 触控 → 轻点背面」")
                    Text("2.「轻点两下」选择快捷指令：截屏 → Energy 记账 · 双击背面截屏记账（截屏动作的输出要连到「付款截图」参数上）")
                    Text("3.「轻点三下」选择快捷指令：Energy 记账 · 三击背面相册记账")
                    Text("4. 若首次使用，先在「快捷指令」App 中新建上述两条快捷指令")
                }
                .font(.subheadline)
                .foregroundStyle(AppTheme.primaryText)
            }

            Section("灵动岛显示") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(BackTapLiveActivity.isSupported
                         ? "已开启系统实时活动（ActivityKit）：背面轻点后，真正的灵动岛会显示 App 图标 + 圆环进度；长按展开为结果卡片（女仆形象 + 文案 + 时间 +「关闭 / 修改」按钮），锁屏同样可见。结果展示约 4 秒后自动收起；识别失败、疑似重复或未识别到账单时，形象会换成震惊表情。"
                         : "灵动岛实时活动当前未授权；请在系统设置中允许本 App 的实时活动。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                    Text("提示：iOS 在 App 处于前台时会抑制本 App 自己的实时活动在灵动岛重复展示。背面轻点在桌面或其他 App 上触发，灵动岛会正常弹出；在 App 内点下方测试按钮只展示入账结果。")
                        .font(.caption).foregroundStyle(AppTheme.secondaryText)
                }
            }

            Section {
                Button {
                    testing = true
                    Task { @MainActor in
                        await BackTapCaptureService.handle(count: 2)
                        testing = false
                    }
                } label: {
                    Label("模拟双击背面 · 截屏识别记账", systemImage: "hand.tap")
                }
                .disabled(testing)
                Button {
                    Task { @MainActor in await BackTapCaptureService.handle(count: 3) }
                } label: {
                    Label("模拟三击背面 · 打开相册记账", systemImage: "photo.on.rectangle")
                }
            } header: {
                Text("模拟测试（无需真机背板）")
            } footer: {
                Text("背面双击走完整本地链路：截图 → Vision OCR → 金额/商户/时间解析 → 分类权重打分 → 重复检测 → 入账（有效金额即自动入账）。模拟双击使用当前屏幕画面，若画面里没有账单会走识别失败并显示震惊表情。")
            }

        }
        .navigationTitle("背面轻点与灵动岛")
    }
}
