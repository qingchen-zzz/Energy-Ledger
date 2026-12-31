import SwiftUI
import Charts

struct DashboardView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var settings: SettingsViewModel
    var onOpenBudget: () -> Void = {}
    @StateObject private var vm = DashboardViewModel()
    @State private var showSettings = false
    @State private var showTrendDrilldown = false
    @State private var showMonthlyStatistics = false

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    heroCard
                    budgetCard
                    reviewBanner
                    trendCard
                    HomeBillsSection()
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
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
            .sheet(isPresented: $showTrendDrilldown) {
                TransactionDrilldownSheet(
                    title: vm.drilldownTitle,
                    transactions: vm.drilldownTransactions,
                    categories: vm.categories,
                    summary: vm.drilldownSummary
                )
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

    /// 本月支出卡片：轻点即弹出按月/周/年/自定义查看收支构成（分类圆环图 + 趋势 + 日历）的统计界面。
    private var heroCard: some View {
        Button { showMonthlyStatistics = true } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("本月支出")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.secondaryText)
                    Spacer()
                    Label("本月结余 \(MoneyFormatter.string(vm.monthBalance))", systemImage: "chart.line.uptrend.xyaxis")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(vm.monthBalance >= 0 ? AppTheme.incomeGreen : AppTheme.expenseRed)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                }
                Text(MoneyFormatter.string(vm.monthExpense))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(AppTheme.primaryText)
                    .minimumScaleFactor(0.65)
                    .lineLimit(1)
                HStack(spacing: 10) {
                    miniMetric(title: "本月收入", value: MoneyFormatter.string(vm.monthIncome), color: AppTheme.incomeGreen)
                    miniMetric(title: "本月结余", value: MoneyFormatter.string(vm.monthBalance), color: vm.monthBalance >= 0 ? AppTheme.primaryText : AppTheme.expenseRed)
                    miniMetric(title: "今日支出", value: MoneyFormatter.string(vm.todayExpense), color: AppTheme.primaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .glassSurface()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("本月支出 \(MoneyFormatter.string(vm.monthExpense))，轻点查看收支分类构成")
    }

    private func miniMetric(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(AppTheme.secondaryText)
            Text(value)
                .font(.system(.footnote, design: .rounded).weight(.semibold))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var budgetCard: some View {
        Button(action: onOpenBudget) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Label("本月预算", systemImage: "gauge.with.dots.needle.50percent")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.secondaryText)
                }
                if let budget = vm.budget, budget.hasBudget {
                    budgetContent(budget)
                } else {
                    budgetEmptyContent
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .glassSurface()
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func budgetContent(_ budget: MonthlyBudgetSnapshot) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(MoneyFormatter.string(budget.spent))
                .font(.system(.title2, design: .rounded).weight(.bold))
                .foregroundStyle(budget.status == .over || budget.status == .usedUp ? AppTheme.expenseRed : AppTheme.primaryText)
            Text("/ \(MoneyFormatter.string(budget.totalBudget))")
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondaryText)
            Spacer()
            Text(String(format: "%.1f%%", budget.usageRatio * 100))
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.budgetColor(budget.status))
                .monospacedDigit()
        }
        BudgetProgressBar(ratio: budget.usageRatio, color: AppTheme.budgetColor(budget.status))
        HStack(spacing: 8) {
            budgetFact("剩余预算", MoneyFormatter.string(budget.remaining), color: budget.remaining < 0 ? AppTheme.expenseRed : AppTheme.primaryText)
            budgetFact("每日基础", MoneyFormatter.string(budget.dailyBaseBudget), color: AppTheme.primaryText)
            budgetFact("今日剩余", MoneyFormatter.string(budget.todayRemaining), color: budget.todayRemaining < 0 ? AppTheme.expenseRed : AppTheme.primaryText)
        }
        Text(budget.statusText)
            .font(.caption.weight(.medium))
            .foregroundStyle(AppTheme.budgetColor(budget.status))
    }

    private var budgetEmptyContent: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus.circle.fill")
                .foregroundStyle(AppTheme.energyBlue)
            VStack(alignment: .leading, spacing: 2) {
                Text("设置本月预算")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.primaryText)
                Text("自动计算每日预算、剩余可用金额与超支提醒")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            Spacer()
        }
    }

    private func budgetFact(_ title: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(AppTheme.secondaryText)
            Text(value)
                .font(.system(.caption, design: .rounded).weight(.semibold))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    /// 近 7 日消费趋势：始终渲染完整的 7 个自然日（今天 + 前 6 天），无消费日期显示 0，不省略。
    /// 单击柱形或对应日期区域即打开该日账单列表（SpatialTapGesture，无需长按）。
    private var trendCard: some View {
        let maxExpense = vm.points.map(\.expense).max() ?? 0
        let hasAnyExpense = maxExpense > 0
        // 为柱顶金额标签预留纵向空间（最高柱上方留出约 32% 余量），避免标签被图表边界裁切
        let yMax = max(1.0, maxExpense * 1.32)
        let labels = vm.points.map(\.label)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("近 7 日消费趋势").font(.headline).foregroundStyle(AppTheme.primaryText)
                Spacer()
                Text("每日支出（柱顶金额）").font(.caption2).foregroundStyle(AppTheme.secondaryText)
            }
            Chart(vm.points) { point in
                BarMark(x: .value("日期", point.label), y: .value("支出", point.expense))
                    .foregroundStyle(AppTheme.energyBlue)
                    .cornerRadius(5)
                    // 柱子的无障碍标签与柱顶金额标签完全一致（Swift Charts 默认只暴露日期与数值，
                    // 不会把 annotation 文本放入辅助功能树），VoiceOver 与 UI 测试都会读到「12/24 支出 ¥11.55」
                    .accessibilityLabel("\(point.label) 支出 \(point.expenseLabel)")
                    .annotation(position: .top, alignment: .center, spacing: 2) {
                        // 每根柱子正上方直接显示当天总消费金额（含零消费 ¥0.00），始终可见、无需点击
                        Text(point.expenseLabel)
                            .font(.system(size: 8, weight: .semibold, design: .rounded))
                            .foregroundStyle(point.expenseDecimal > 0 ? AppTheme.primaryText : AppTheme.secondaryText)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.45)
                            .frame(maxWidth: 46)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("\(point.label) 支出 \(point.expenseLabel)")
                    }
            }
            .chartXScale(domain: labels)
            .chartYScale(domain: 0...yMax)
            .chartPlotStyle { plotArea in
                plotArea.padding(.top, 2)
            }
            .chartXAxis {
                AxisMarks(values: labels) { value in
                    AxisValueLabel {
                        if let label = value.as(String.self) {
                            Text(label)
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundStyle(AppTheme.secondaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                }
            }
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 158)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    if let plotAnchor = proxy.plotFrame {
                        let frame = geo[plotAnchor]
                        Rectangle()
                            .fill(.clear)
                            .contentShape(Rectangle())
                            .gesture(
                                SpatialTapGesture()
                                    .onEnded { value in
                                        handleTrendTap(at: value.location, in: frame)
                                    }
                            )
                    }
                }
            }
            if !hasAnyExpense {
                Text("近 7 日暂无消费记录，自动记账或手动记一笔后会显示真实趋势")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .padding(16)
        .glassSurface()
    }

    /// 单击柱形/日期区域：按横向位置定位到对应自然日并打开当日账单。
    private func handleTrendTap(at location: CGPoint, in frame: CGRect) {
        guard !vm.points.isEmpty, frame.width > 0 else { return }
        let relativeX = min(max(location.x - frame.minX, 0), frame.width - 0.001)
        let slot = frame.width / CGFloat(vm.points.count)
        let index = min(vm.points.count - 1, max(0, Int(relativeX / slot)))
        vm.select(point: vm.points[index])
        showTrendDrilldown = true
    }

}

/// 首页按日期分组的完整账单区：保留原「账单」分页的记一笔、语音、拍照、相册、导入、筛选、排序、
/// 明细/编辑/左滑删除与撤销能力，直接嵌在首页滚动视图中。
private struct HomeBillsSection: View {
    @Environment(\.modelContext) private var context
    @StateObject private var vm = TransactionViewModel()
    @State private var selected: Transaction?
    @State private var editing: Transaction?
    @State private var showAdd = false
    @State private var showImport = false
    @State private var showFilters = false
    @State private var showVoice = false
    @State private var photoMode: PhotoBookkeepingMode?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("账单").font(.headline).foregroundStyle(AppTheme.primaryText)
                Text("按日期").font(.caption2).foregroundStyle(AppTheme.secondaryText)
                Spacer()
                Menu {
                    Picker("排序", selection: $vm.sort) {
                        ForEach(TransactionSort.allCases) { Text($0.title).tag($0) }
                    }
                    Button("筛选条件") { showFilters = true }
                    Button("重置全部筛选") { vm.resetFilters() }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .foregroundStyle(AppTheme.energyBlue)
                }
                .accessibilityLabel("排序与筛选")
            }

            HStack(spacing: 6) {
                quickAction("记一笔", icon: "square.and.pencil") { showAdd = true }
                quickAction("语音", icon: "mic.fill") { showVoice = true }
                quickAction("拍照", icon: "camera.fill") { photoMode = .camera }
                quickAction("相册", icon: "photo.on.rectangle") { photoMode = .album }
                quickAction("导入", icon: "square.and.arrow.down") { showImport = true }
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
                EmptyStateView(icon: "list.bullet.rectangle", title: "还没有账单", subtitle: "点击「记一笔」或双击背板自动记账")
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
        .sheet(isPresented: $showAdd, onDismiss: { vm.refresh() }) {
            TransactionEditorView(transaction: nil, categories: vm.categories.isEmpty ? CategoryRepository.fetchAll(in: context) : vm.categories)
        }
        .sheet(isPresented: $showImport, onDismiss: { vm.refresh() }) {
            NavigationStack { ExcelImportView() }
        }
        .sheet(isPresented: $showVoice, onDismiss: { vm.refresh() }) {
            VoiceBookkeepingView { vm.refresh() }
        }
        .sheet(item: $photoMode, onDismiss: { vm.refresh() }) { mode in
            PhotoBookkeepingView(mode: mode) { vm.refresh() }
        }
        .sheet(isPresented: $showFilters, onDismiss: { vm.refresh() }) {
            TransactionFilterSheet(vm: vm, categories: vm.categories)
        }
    }

    private func quickAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .frame(width: 34, height: 34)
                    .background(AppTheme.energyBlueSoft, in: Circle())
                    .foregroundStyle(AppTheme.energyBlue)
                Text(title).font(.caption2).foregroundStyle(AppTheme.secondaryText)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    private func dateHeader(_ section: TransactionSection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(section.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            if section.showsDailyTotals {
                HStack(spacing: 8) {
                    Text("收入 \(MoneyFormatter.string(section.income))").foregroundStyle(AppTheme.incomeGreen)
                    Text("支出 \(MoneyFormatter.string(section.expense))").foregroundStyle(AppTheme.expenseRed)
                }
                .font(.system(size: 11, weight: .medium, design: .rounded))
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
                    Text(tx.merchant).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                    if tx.verificationStatus == .needsReview {
                        Text("待核实").font(.caption2).foregroundStyle(.orange)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                }
                Text("\(vm.categoryName(for: tx.categoryID) ?? "未分类") · \(LedgerFormatters.hourMinute.string(from: tx.transactionDate))")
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
