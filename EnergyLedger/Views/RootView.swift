import SwiftUI
import SwiftData

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var settings = SettingsViewModel()
    @State private var locked = false
    @State private var selection = RootTab.home.rawValue
    @State private var showSetupGuide = false
    @State private var showBackTapAlbum = false
    @State private var editingLast: Transaction?
    @State private var didHandleTestBackTap = false
    /// AI 对话统一收在浮层控制器里：首页 / 预算页提问条、跟进页卡片共用同一份对话。
    @StateObject private var chat = AdvisorChatController()
    @AppStorage(AppConfiguration.DefaultsKey.appearance) private var appearance = "system"

    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some View {
        // 原生 TabView：iOS 26 自动采用系统 Liquid Glass 底栏，
        // 自带正确命中测试、安全区与滚动行为，不再使用悬浮覆盖层。
        // 仅保留首页 / 预算 / 跟进三个分页，底栏只显示系统图标，不显示文字。
        // 账单按日期整合在首页，统计整合在首页「本月支出」卡片弹出的收支构成页。
        TabView(selection: $selection) {
            DashboardView(settings: settings, onOpenBudget: { selection = RootTab.budget.rawValue })
                .safeAreaInset(edge: .bottom) {
                    // 提问入口全局可见：首页/预算页底部显示（tab bar 上方），
                    // 发送后递交并切到「帮你跟进」；跟进页自带完整输入条，不重复显示。
                    globalAdvisorBar
                }
                .tabItem {
                    Image(systemName: RootTab.home.icon)
                        .accessibilityLabel(RootTab.home.title)
                }
                .tag(RootTab.home.rawValue)

            BudgetView()
                .safeAreaInset(edge: .bottom) {
                    globalAdvisorBar
                }
                .tabItem {
                    Image(systemName: RootTab.budget.icon)
                        .accessibilityLabel(RootTab.budget.title)
                }
                .tag(RootTab.budget.rawValue)

            AIAdvisorView(chat: chat)
                .safeAreaInset(edge: .bottom) {
                    // 跟进页同样显示提问条：提问后在当前页弹出聊天浮层回复。
                    globalAdvisorBar
                }
                .tabItem {
                    Image(systemName: RootTab.advisor.icon)
                        .accessibilityLabel(RootTab.advisor.title)
                }
                .tag(RootTab.advisor.rawValue)
        }
        .tint(AppTheme.energyBlue)
        .preferredColorScheme(preferredScheme)
        .overlay {
            if chat.isPresented {
                AdvisorChatOverlay(chat: chat)
                    .zIndex(10)
            }
        }
        .onChange(of: chat.voice.transcript) { _, newValue in
            // 语音实时输入：识别中的部分结果直接回填到输入框。
            if chat.voice.isRecording, !newValue.isEmpty {
                chat.draft = newValue
            }
        }
        .fullScreenCover(isPresented: $locked) {
            AppLockView {
                locked = false
            }
        }
        .sheet(isPresented: $showSetupGuide) {
            NavigationStack {
                AutoSetupView(settings: settings)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                UserDefaults.standard.set(true, forKey: AppConfiguration.DefaultsKey.setupGuideShown)
                                showSetupGuide = false
                            }
                        }
                    }
            }
        }
        .sheet(isPresented: $showBackTapAlbum) {
            PhotoBookkeepingView(mode: .album) { NotificationCenter.postLedgerDidChange() }
        }
        .sheet(item: $editingLast) { tx in
            TransactionEditorView(transaction: tx, categories: CategoryRepository.fetchAll(in: context))
        }
        .onOpenURL { url in
            if url.host == "open" {
                // 点灵动岛 / 锁屏实时活动卡片：只回到首页查看账单，不触发识别。
                selection = RootTab.home.rawValue
                return
            }
            guard url.host == "backtap" else { return }
            let count = Int(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "count" })?.value ?? "") ?? 2
            selection = RootTab.home.rawValue
            Task { @MainActor in await BackTapCaptureService.handle(count: count) }
        }
        .onReceive(NotificationCenter.default.publisher(for: BackTapCaptureService.openAlbumNotification)) { _ in
            showBackTapAlbum = true
        }
        .onReceive(NotificationCenter.default.publisher(for: BackTapEditRequest.notification)) { _ in
            consumeBackTapEditRequest()
        }
        .onAppear {
            // 仅模拟器 UI 截图自动化使用：ENERGYLEDGER_UITEST_TAB=0..2 指定初始 Tab，正常启动不生效。
            if let raw = ProcessInfo.processInfo.environment["ENERGYLEDGER_UITEST_TAB"],
               let index = Int(raw), let tab = RootTab(rawValue: index) {
                selection = tab.rawValue
            }
            settings.bind(context)
            if SecurityService.isAppLockEnabled {
                locked = true
            } else if !UserDefaults.standard.bool(forKey: AppConfiguration.DefaultsKey.setupGuideShown) {
                showSetupGuide = true
            }
            // 仅模拟器实时演示使用：ENERGYLEDGER_UITEST_BACKTAP=2/3 触发真实背面轻点链路，正常启动不生效。
            if !didHandleTestBackTap,
               let raw = ProcessInfo.processInfo.environment["ENERGYLEDGER_UITEST_BACKTAP"],
               let count = Int(raw), count == 2 || count == 3 {
                didHandleTestBackTap = true
                Task { @MainActor in await BackTapCaptureService.handle(count: count) }
            }
            // 仅模拟器演示使用：ENERGYLEDGER_SIM_ASK 直递交一条提问（走真实 AI 请求链路），正常启动不生效。
            if let demoAsk = ProcessInfo.processInfo.environment["ENERGYLEDGER_SIM_ASK"], !demoAsk.isEmpty {
                chat.submit(demoAsk, context: context)
            }
            consumeBackTapEditRequest()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && SecurityService.isAppLockEnabled {
                locked = true
            }
            if phase == .active {
                consumeBackTapEditRequest()
            }
        }
    }

    /// 响应灵动岛「修改」按钮：打开最近一笔账单的编辑表单（同一请求 15 秒内只消费一次）。
    private func consumeBackTapEditRequest() {
        guard !locked, editingLast == nil, BackTapEditRequest.consumePending() else { return }
        var descriptor = FetchDescriptor<Transaction>(
            sortBy: [SortDescriptor(\.transactionDate, order: .reverse), SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        if let latest = try? context.fetch(descriptor).first {
            editingLast = latest
        }
    }

    /// 全局提问条：液态玻璃胶囊输入区（iOS 26 原生 glassEffect，低版本 Material 兼容）。
    /// 提问后在当前页直接弹出液态玻璃聊天浮层回复，不跳页。
    private var globalAdvisorBar: some View {
        HStack(spacing: 8) {
            Button {
                chat.open()
            } label: {
                Image(systemName: "plus.circle")
                    .font(.title2)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            .accessibilityLabel("打开 AI 对话窗口")
            HStack(spacing: 6) {
                TextField("想让 Energy 帮你做什么？", text: $chat.draft)
                    .font(.subheadline)
                    .submitLabel(.send)
                    .onSubmit(submitAdvisorQuestion)
                Button {
                    if chat.voice.isRecording {
                        chat.voice.stop()
                    } else {
                        chat.voice.start()
                    }
                } label: {
                    Image(systemName: chat.voice.isRecording ? "mic.fill" : "mic")
                        .foregroundStyle(chat.voice.isRecording ? AppTheme.expenseRed : AppTheme.secondaryText)
                }
                .accessibilityLabel(chat.voice.isRecording ? "停止语音输入" : "语音输入")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassSurface(cornerRadius: 20)

            Button {
                submitAdvisorQuestion()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .foregroundStyle(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || chat.busy ? AppTheme.secondaryText : AppTheme.energyBlue)
            }
            .disabled(chat.busy || chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("发送提问")
        }
        .padding(.horizontal, AppTheme.pagePadding)
        .padding(.vertical, 10)
    }

    /// 提交全局提问：就地弹出聊天浮层并交给控制器调用 AI。
    private func submitAdvisorQuestion() {
        chat.submit(chat.draft, context: context)
    }
}

private enum RootTab: Int, CaseIterable, Identifiable {
    case home = 0
    case budget = 1
    case advisor = 2

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .home: return "首页"
        case .budget: return "预算"
        case .advisor: return "跟进"
        }
    }
    var icon: String {
        switch self {
        case .home: return "house"
        case .budget: return "gauge.with.dots.needle.50percent"
        case .advisor: return "target"
        }
    }
}

private struct AppLockView: View {
    let onUnlock: () -> Void
    @State private var message = "请验证 Face ID / 设备密码以解锁账单"

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 56))
                .foregroundStyle(AppTheme.energyBlue)
            Text("Energy 记账已锁定")
                .font(.title2.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryText)
                .multilineTextAlignment(.center)
            Button("解锁") {
                Task {
                    let ok = await SecurityService.unlockWithBiometrics()
                    if ok {
                        onUnlock()
                    } else {
                        message = "验证未通过，请重试"
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(AppTheme.energyBlue)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.appBackground.ignoresSafeArea())
        .task {
            let ok = await SecurityService.unlockWithBiometrics()
            if ok { onUnlock() }
        }
    }
}
