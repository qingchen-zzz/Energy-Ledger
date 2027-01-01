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
    /// 底部选中态的液态玻璃胶囊在三个图标之间滑动。
    @Namespace private var tabNamespace
    @AppStorage(AppConfiguration.DefaultsKey.appearance) private var appearance = "system"

    private var preferredScheme: ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some View {
        // TabView 负责分页与页面状态保持，但隐藏系统的大图标液态玻璃底栏，
        // 底部统一换成自定义的小型扁平三图标分页栏 + 全局液态玻璃提问条。
        VStack(spacing: 0) {
            TabView(selection: $selection) {
                DashboardView(settings: settings,
                               onOpenBudget: { selection = RootTab.budget.rawValue },
                               onAskAdvisor: { chat.submit($0, context: context) })
                    .tag(RootTab.home.rawValue)

                BudgetView()
                    .tag(RootTab.budget.rawValue)

                AIAdvisorView(chat: chat)
                    .tag(RootTab.advisor.rawValue)
            }
            // 分页式 TabView：左右拖动即可切换页面，底部玻璃指示器跟着滑到对应位置。
            .tabViewStyle(.page(indexDisplayMode: .never))
            bottomChrome
        }
        .background(AppTheme.appBackground.ignoresSafeArea())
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

    /// 底部区域：全局液态玻璃提问条（＋ / 输入框 / 语音，回车发送）+ 小型扁平三图标分页栏。
    private var bottomChrome: some View {
        VStack(spacing: 6) {
            AdvisorComposer(chat: chat)
                .padding(.horizontal, AppTheme.pagePadding)

            // 只有选中的那一个图标有液态玻璃胶囊，切页/拖动时胶囊滑到对应位置，不再把三个图标关在同一个玻璃里。
            HStack(spacing: 14) {
                ForEach(RootTab.allCases) { tab in
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                            selection = tab.rawValue
                        }
                    } label: {
                        ZStack {
                            if selection == tab.rawValue {
                                Capsule()
                                    .fill(Color.clear)
                                    .frame(width: 46, height: 30)
                                    .glassSurface(cornerRadius: 15)
                                    .matchedGeometryEffect(id: "tabGlass", in: tabNamespace)
                            }
                            Image(systemName: tab.icon)
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(selection == tab.rawValue ? AppTheme.energyBlue : AppTheme.secondaryText)
                        }
                        .frame(width: 46, height: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(selection == tab.rawValue ? .isSelected : [])
                }
            }
            // 拖动分页或代码切换 selection 时，玻璃胶囊平滑滑到新位置。
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: selection)
            .padding(.bottom, 2)
        }
        .padding(.top, 4)
        .background(AppTheme.appBackground.opacity(0.94).ignoresSafeArea(edges: .bottom))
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
