import SwiftUI

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var settings = SettingsViewModel()
    @State private var locked = false
    @State private var selection = RootTab.home.rawValue
    @State private var showSetupGuide = false
    @State private var showBackTapAlbum = false
    @State private var island: BackTapIslandState?
    @State private var islandExpanded = false
    @State private var didHandleTestBackTap = false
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
                .tabItem {
                    Image(systemName: RootTab.home.icon)
                        .accessibilityLabel(RootTab.home.title)
                }
                .tag(RootTab.home.rawValue)

            BudgetView()
                .tabItem {
                    Image(systemName: RootTab.budget.icon)
                        .accessibilityLabel(RootTab.budget.title)
                }
                .tag(RootTab.budget.rawValue)

            AIAdvisorView()
                .tabItem {
                    Image(systemName: RootTab.advisor.icon)
                        .accessibilityLabel(RootTab.advisor.title)
                }
                .tag(RootTab.advisor.rawValue)
        }
        .tint(AppTheme.energyBlue)
        .preferredColorScheme(preferredScheme)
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
        .overlay(alignment: .top) {
            if let island {
                BackTapIslandView(state: island, expanded: $islandExpanded)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .animation(.spring(response: 0.32, dampingFraction: 0.8), value: islandExpanded)
            }
        }
        .onOpenURL { url in
            guard url.host == "backtap" else { return }
            let count = Int(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "count" })?.value ?? "") ?? 2
            selection = RootTab.home.rawValue
            Task { @MainActor in await BackTapCaptureService.handle(count: count) }
        }
        .onReceive(NotificationCenter.default.publisher(for: BackTapCaptureService.openAlbumNotification)) { _ in
            showBackTapAlbum = true
        }
        .onReceive(NotificationCenter.default.publisher(for: BackTapCaptureService.islandNotification)) { value in
            guard let note = value as? Notification, let info = note.userInfo as? [String: String] else { return }
            island = BackTapIslandState(
                phase: info["phase"] ?? "recognizing",
                title: info["title"] ?? "Energy 记账",
                detail: info["detail"] ?? "",
                amount: info["amount"] ?? ""
            )
            Task {
                try? await Task.sleep(nanoseconds: 7_000_000_000)
                island = nil
                islandExpanded = false
            }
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
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && SecurityService.isAppLockEnabled {
                locked = true
            }
        }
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

struct BackTapIslandState: Equatable {
    var phase: String
    var title: String
    var detail: String
    var amount: String
}

/// 与灵动岛一致的胶囊样式（模拟器内保证可见；真机同时由 ActivityKit 在系统灵动岛呈现）。
private struct BackTapIslandView: View {
    let state: BackTapIslandState
    @Binding var expanded: Bool

    private var accent: Color {
        switch state.phase {
        case "saved": return .green
        case "failed": return .orange
        default: return .cyan
        }
    }

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.3)) { expanded.toggle() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: state.phase == "saved" ? "checkmark.circle.fill" : "hand.tap.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accent)
                if expanded {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(state.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(state.detail)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    Text(state.amount)
                        .font(.system(.footnote, design: .rounded).weight(.bold))
                        .foregroundStyle(.white)
                } else {
                    Text(state.amount)
                        .font(.system(.caption, design: .rounded).weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 16)
            .frame(width: expanded ? 330 : 176, height: expanded ? 76 : 40)
            .background(Color.black, in: Capsule())
            .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(state.title) \(state.detail)")
    }
}
