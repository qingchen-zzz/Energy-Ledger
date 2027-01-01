import SwiftUI
import Charts

struct DashboardView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var settings: SettingsViewModel
    var onOpenBudget: () -> Void = {}
    /// 把本地洞察气泡里的问题直接递交给 AI 浮层对话。
    var onAskAdvisor: (String) -> Void = { _ in }
    @StateObject private var vm = DashboardViewModel()
    @State private var showSettings = false
    @State private var showMonthlyStatistics = false
    /// 眼睛按钮：隐藏/显示金额（隐私模式，仅在当前会话生效）。
    @State private var hideAmounts = false

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    heroSection
                    // 本月预算只在中间「预算」页展示，首页不再重复放预算卡片。
                    reviewBanner
                    // 7 日趋势已并入月支出卡右上角的波浪折线，下面全部是账单。
                    HomeBillsSection(onAskAdvisor: onAskAdvisor)
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.immediately)
            .background(AppTheme.appBackground.ignoresSafeArea())
            .navigationTitle(AppConfiguration.appName)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                            .foregroundStyle(AppTheme.energyBlue)
                    }
                    .accessibilityLabel("设置")
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView(settings: settings) }
            .sheet(isPresented: $showMonthlyStatistics) {
                StatisticsView(presentedAsSheet: true)
            }
            .refreshable {
                vm.refresh()
                settings.refresh()
            }
            .onAppear {
                vm.bind(context)
                settings.refresh()
            }
            // 任意来源入账/编辑/删除/导入后，首页 7 日趋势与汇总立即从数据库重新读取
            .onReceive(NotificationCenter.default.publisher(for: .ledgerTransactionsDidChange)) { _ in
                vm.refresh()
                settings.refresh()
            }
            // 跨过午夜（应用持续运行）时重新计算最近 7 个自然日，不沿用昨天的区间
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                vm.refresh()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { vm.refresh() }
            }
        }
    }

    /// 首页头部：吉祥物徽章压在月支出卡上沿 + 卡片 + 贴边的预算副卡条。
    private var heroSection: some View {
        VStack(spacing: -14) {
            heroCard
                .overlay(alignment: .top) {
                    mascotBadge
                        .offset(y: -31)
                }
                .padding(.top, 31)
                .zIndex(1)
            budgetStrip
        }
    }

    /// 趴在卡片上沿的吉祥物徽章：头像 + 名牌（与灵动岛女仆形象统一）。
    private var mascotBadge: some View {
        VStack(spacing: -6) {
            Image("SavingsMascot")
                .resizable()
                .scaledToFill()
                .frame(width: 58, height: 58)
                .clipShape(Circle())
                .background(Circle().fill(AppTheme.cardBackground))
                .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 2))
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
            Text("Energy | 记账")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .glassSurface(cornerRadius: 10)
        }
        .accessibilityHidden(true)
    }

    /// 贴在大卡下沿的淡蓝副卡条：预算管理入口。
    private var budgetStrip: some View {
        Button {
            onOpenBudget()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chart.pie")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.energyBlue)
                Text("预算管理")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.energyBlue)
                Text("| 看清本月预算与剩余，控制花销节奏")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.energyBlue)
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.9), in: Circle())
            }
            .padding(.horizontal, 14)
            .padding(.top, 26)
            .padding(.bottom, 12)
            .background(AppTheme.energyBlueSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("预算管理，轻点打开预算页")
    }

    private func masked(_ text: String) -> String {
        hideAmounts ? "•••" : text
    }

    /// 月支出卡片：轻点空白处或「统计 ›」弹出收支构成；眼睛按钮隐藏/显示所有金额。
    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(AppTheme.energyBlue)
                            .frame(width: 3, height: 15)
                        Text("月支出")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    HStack(alignment: .center, spacing: 6) {
                        Text(hideAmounts ? "¥ ••••" : MoneyFormatter.string(vm.monthExpense))
                            .font(.system(size: 38, weight: .bold, design: .rounded))
                            .foregroundStyle(AppTheme.primaryText)
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) { hideAmounts.toggle() }
                        } label: {
                            Image(systemName: hideAmounts ? "eye.slash.fill" : "eye")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.secondaryText)
                                .frame(width: 30, height: 30)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(hideAmounts ? "显示金额" : "隐藏金额")
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 6) {
                    Button {
                        showMonthlyStatistics = true
                    } label: {
                        HStack(spacing: 2) {
                            Text("统计")
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.energyBlue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(AppTheme.energyBlueSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开统计")
                    waveTrendChart
                        .frame(width: 118, height: 40)
                        .allowsHitTesting(false)
                }
            }
            HStack(spacing: 10) {
                miniMetric(title: "月收入", value: masked(MoneyFormatter.string(vm.monthIncome)), accent: AppTheme.incomeGreen)
                miniMetric(title: "月结余", value: masked(MoneyFormatter.string(vm.monthBalance)), accent: .orange)
                miniMetric(title: "今日支出", value: masked(MoneyFormatter.string(vm.todayExpense)), accent: .purple)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .glassSurface()
        .contentShape(RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        .onTapGesture { showMonthlyStatistics = true }
        .accessibilityLabel("月支出 \(hideAmounts ? "已隐藏" : MoneyFormatter.string(vm.monthExpense))，轻点查看收支分类构成")
    }

    /// 指标：左侧彩色竖杠区分项，数值字体颜色统一为主文字色。
    private func miniMetric(title: String, value: String, accent: Color) -> some View {
        HStack(alignment: .center, spacing: 6) {
            RoundedRectangle(cornerRadius: 2)
                .fill(accent)
                .frame(width: 3, height: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondaryText)
                Text(value)
                    .font(.system(.footnote, design: .rounded).weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var reviewBanner: some View {
        if vm.pendingCount > 0 {
            NavigationLink {
                ReviewCenterView(settings: settings)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(vm.pendingCount) 笔账单待核实")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.primaryText)
                        Text("已保存并计入可确认统计，点击核对或修改")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .padding(12)
                .glassSurface(cornerRadius: AppTheme.compactRadius)
            }
            .buttonStyle(.plain)
        }
    }

    /// 本月卡右上角：近 7 日消费趋势的圆滑波浪折线（Catmull-Rom 曲线 + 淡蓝渐变填充）。
    private var waveTrendChart: some View {
        let maxValue = max(vm.points.map(\.expense).max() ?? 0, 1)
        return Chart(Array(vm.points.enumerated()), id: \.offset) { item in
            AreaMark(
                x: .value("日期", item.offset),
                yStart: .value("支出", 0),
                yEnd: .value("支出", item.element.expense)
            )
            .interpolationMethod(.catmullRom)
            .foregroundStyle(
                LinearGradient(
                    colors: [AppTheme.energyBlue.opacity(0.38), AppTheme.energyBlue.opacity(0.03)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .shadow(color: AppTheme.energyBlue.opacity(0.25), radius: 4, x: 0, y: 2)
            LineMark(
                x: .value("日期", item.offset),
                y: .value("支出", item.element.expense)
            )
            .interpolationMethod(.catmullRom)
            .foregroundStyle(AppTheme.energyBlue)
            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .shadow(color: AppTheme.energyBlue.opacity(0.65), radius: 3, x: 0, y: 1)
            // 粒子：每个数据点上一颗带光晕的小亮点。
            PointMark(
                x: .value("日期", item.offset),
                y: .value("支出", item.element.expense)
            )
            .symbolSize(15)
            .foregroundStyle(.white)
            .shadow(color: AppTheme.energyBlue.opacity(0.95), radius: 2.5)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartXScale(domain: 0...max(vm.points.count - 1, 1))
        .chartYScale(domain: 0...(maxValue * 1.18))
        .accessibilityLabel("近 7 日消费趋势")
        .accessibilityValue(vm.points.map { "\($0.label) \($0.expenseLabel)" }.joined(separator: "，"))
    }

}

/// 首页按日期分组的完整账单区：保留原「账单」分页的记一笔、语音、拍照、相册、导入、筛选、排序、
/// 明细/编辑/左滑删除与撤销能力，直接嵌在首页滚动视图中。
private struct HomeBillsSection: View {
    @Environment(\.modelContext) private var context
    var onAskAdvisor: (String) -> Void = { _ in }
    @StateObject private var vm = TransactionViewModel()
    @State private var selected: Transaction?
    @State private var editing: Transaction?
    @State private var showFilters = false
    @State private var showSearch = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("记录明细")
                    .font(.headline)
                    .foregroundStyle(AppTheme.primaryText)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.secondaryText)
                Spacer()
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        showSearch.toggle()
                        if !showSearch { vm.searchText = "" }
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(showSearch ? AppTheme.energyBlue : AppTheme.secondaryText)
                        .frame(width: 34, height: 34)
                        .glassSurface(cornerRadius: 12)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("搜索账单")
                Menu {
                    Picker("排序", selection: $vm.sort) {
                        ForEach(TransactionSort.allCases) { Text($0.title).tag($0) }
                    }
                    Button("筛选条件") { showFilters = true }
                    Button("重置全部筛选") { vm.resetFilters() }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                        .frame(width: 34, height: 34)
                        .glassSurface(cornerRadius: 12)
                }
                .accessibilityLabel("排序与筛选")
            }

            if showSearch {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                    TextField("搜索商户、备注、分类…", text: $vm.searchText)
                        .font(.subheadline)
                        .submitLabel(.search)
                    if !vm.searchText.isEmpty {
                        Button {
                            vm.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空搜索")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .glassSurface(cornerRadius: 12)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("筛选结果支出").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                    Text(MoneyFormatter.string(vm.totalExpense))
                        .font(.system(.footnote, design: .rounded).weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText).monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text("筛选结果收入").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                    Text(MoneyFormatter.string(vm.totalIncome))
                        .font(.system(.footnote, design: .rounded).weight(.semibold))
                        .foregroundStyle(AppTheme.incomeGreen).monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let deleted = vm.lastDeleted {
                HStack(spacing: 8) {
                    Text("已删除 \(deleted.merchant)").font(.caption).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                    Spacer()
                    Button("撤销") { vm.undoDelete() }
                        .font(.caption.weight(.semibold)).foregroundStyle(AppTheme.energyBlue)
                    Button { vm.dismissUndo() } label: {
                        Image(systemName: "xmark").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background(AppTheme.energyBlueSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if vm.sections.isEmpty {
                EmptyStateView(icon: "list.bullet.rectangle", title: "还没有账单", subtitle: "轻点手机背面两下即可截屏识别记账")
            } else {
                ForEach(vm.sections) { section in
                    VStack(alignment: .leading, spacing: 4) {
                        dateHeader(section)
                        ForEach(section.items) { tx in
                            billRow(tx)
                                .contentShape(Rectangle())
                                .onTapGesture { selected = tx }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) { vm.deleteWithUndo(tx) } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    Button { editing = tx } label: {
                                        Label("编辑", systemImage: "pencil")
                                    }
                                    .tint(AppTheme.energyBlue)
                                }
                        }
                    }
                }
                if vm.hasMoreHistory {
                    Button { vm.loadNextPage() } label: {
                        HStack(spacing: 6) {
                            if vm.isLoadingMore { ProgressView().controlSize(.small) }
                            Text("加载更早账单").font(.caption)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .foregroundStyle(AppTheme.secondaryText)
                    }
                    .buttonStyle(.plain)
                }
            }

            // 本地洞察气泡（不调 AI，按本月账单统计生成）：点一下把它带进 AI 对话浮层。
            if let insight = advisorInsight {
                Button {
                    onAskAdvisor(insight.question)
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Energy 助手")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.energyBlue)
                            Text(insight.text)
                                .font(.caption)
                                .foregroundStyle(AppTheme.primaryText)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right.circle.fill")
                            .font(.title3)
                            .foregroundStyle(AppTheme.energyBlue)
                    }
                    .padding(10)
                    .background(AppTheme.energyBlueSoft.opacity(0.75), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("问问 Energy 助手：\(insight.text)")
            }
        }
        .padding(16)
        .glassSurface()
        .onAppear { vm.bind(context) }
        .onChange(of: vm.filter) { _, _ in vm.refresh() }
        .onChange(of: vm.searchText) { _, _ in vm.refresh() }
        .onChange(of: vm.sort) { _, _ in vm.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .ledgerTransactionsDidChange)) { _ in vm.refresh() }
        .sheet(item: $selected) { tx in
            TransactionDetailView(transaction: tx, categories: vm.categories)
                .onDisappear { vm.refresh() }
        }
        .sheet(item: $editing) { tx in
            TransactionEditorView(transaction: tx, categories: vm.categories)
        }
        .sheet(isPresented: $showFilters, onDismiss: { vm.refresh() }) {
            TransactionFilterSheet(vm: vm, categories: vm.categories)
        }
    }

    private struct AdvisorInsight {
        let text: String
        let question: String
    }

    /// 由本机账单统计生成的洞察文字：本月记账最多的分类（≥3 笔）优先。
    private var advisorInsight: AdvisorInsight? {
        let calendar = Calendar.current
        let now = Date()
        let year = calendar.component(.year, from: now)
        let month = calendar.component(.month, from: now)
        var counts: [UUID: Int] = [:]
        var total = 0
        for section in vm.sections {
            for tx in section.items where tx.type == .expense {
                let parts = calendar.dateComponents([.year, .month], from: tx.transactionDate)
                guard parts.year == year, parts.month == month else { continue }
                total += 1
                if let categoryID = tx.categoryID {
                    counts[categoryID, default: 0] += 1
                }
            }
        }
        guard total > 0 else { return nil }
        if let top = counts.max(by: { $0.value < $1.value }),
           top.value >= 3,
           let name = vm.categoryName(for: top.key) {
            return AdvisorInsight(
                text: "本月在「\(name)」已经记了 \(top.value) 笔啦，要不要看看该分类本月总共花了多少？",
                question: "帮我看看本月「\(name)」总共花了多少，再给点省钱建议"
            )
        }
        return AdvisorInsight(
            text: "本月已经记了 \(total) 笔支出，要不要我帮你分析下目前的花销？",
            question: "帮我分析一下本月目前的支出情况"
        )
    }

    private func dateHeader(_ section: TransactionSection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(section.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            if section.showsDailyTotals {
                HStack(spacing: 6) {
                    Text("支 \(MoneyFormatter.string(section.expense))")
                    Text("|")
                    Text("收 \(MoneyFormatter.string(section.income))")
                }
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(AppTheme.secondaryText)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            }
        }
        .padding(.top, 6)
    }

    private func billRow(_ tx: Transaction) -> some View {
        HStack(spacing: 10) {
            Image(systemName: vm.category(for: tx.categoryID)?.icon ?? "creditcard")
                .font(.subheadline)
                .frame(width: 34, height: 34)
                .background(AppTheme.energyBlueSoft, in: Circle())
                .foregroundStyle(AppTheme.energyBlue)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    // 主标题优先显示消费大类（如「餐饮」），具体商户与时间放在次行。
                    Text(vm.categoryName(for: tx.categoryID) ?? "未分类")
                        .font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                    if tx.verificationStatus == .needsReview {
                        Text("待核实").font(.caption2).foregroundStyle(.orange)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                }
                Text("\(LedgerFormatters.hourMinute.string(from: tx.transactionDate)) | \(tx.merchant)")
                    .font(.caption2).foregroundStyle(AppTheme.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 4)
            if tx.hasAmount {
                AmountText(amount: tx.amount, type: tx.type)
            } else {
                Text("金额待补充").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 5)
    }
}

struct BudgetProgressBar: View {
    let ratio: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(AppTheme.separator.opacity(0.55))
                Capsule()
                    .fill(color)
                    .frame(width: max(ratio > 0 ? 5 : 0, min(1, max(0, ratio)) * geo.size.width))
            }
        }
        .frame(height: 7)
        .accessibilityElement()
        .accessibilityLabel("预算使用进度")
        .accessibilityValue(String(format: "%.0f%%", ratio * 100))
    }
}
