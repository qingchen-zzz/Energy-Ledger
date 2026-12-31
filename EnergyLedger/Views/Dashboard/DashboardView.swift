import SwiftUI
import Charts

struct DashboardView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var settings: SettingsViewModel
    var onOpenBudget: () -> Void = {}
    @StateObject private var vm = DashboardViewModel()
    @State private var showSettings = false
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
                    // 本月预算只在中间「预算」页展示，首页不再重复放预算卡片。
                    reviewBanner
                    // 7 日趋势已并入本月支出卡右上角的波浪折线，下面全部是账单。
                    HomeBillsSection()
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.top, 4)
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

    /// 本月支出卡片：轻点即弹出按月/周/年/自定义查看收支构成（分类圆环图 + 趋势 + 日历）的统计界面。
    private var heroCard: some View {
        Button { showMonthlyStatistics = true } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(AppTheme.energyBlue)
                            .frame(width: 3, height: 15)
                        Text("月支出")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Spacer()
                    // 原先右上角的「本月结余 ›」换成 7 日消费趋势的圆滑波浪折线。
                    waveTrendChart
                        .frame(width: 118, height: 40)
                        .allowsHitTesting(false)
                }
                Text(MoneyFormatter.string(vm.monthExpense))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(AppTheme.primaryText)
                    .minimumScaleFactor(0.65)
                    .lineLimit(1)
                HStack(spacing: 10) {
                    miniMetric(title: "月收入", value: MoneyFormatter.string(vm.monthIncome), accent: AppTheme.incomeGreen)
                    miniMetric(title: "月结余", value: MoneyFormatter.string(vm.monthBalance), accent: .orange)
                    miniMetric(title: "今日支出", value: MoneyFormatter.string(vm.todayExpense), accent: .purple)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .glassSurface()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("本月支出 \(MoneyFormatter.string(vm.monthExpense))，轻点查看收支分类构成")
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
    @StateObject private var vm = TransactionViewModel()
    @State private var selected: Transaction?
    @State private var editing: Transaction?
    @State private var showFilters = false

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
                    // 主标题优先显示消费大类（如「餐饮」），具体商户与时间放在次行。
                    Text(vm.categoryName(for: tx.categoryID) ?? "未分类")
                        .font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.primaryText).lineLimit(1)
                    if tx.verificationStatus == .needsReview {
                        Text("待核实").font(.caption2).foregroundStyle(.orange)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                }
                Text("\(LedgerFormatters.hourMinute.string(from: tx.transactionDate)) · \(tx.merchant)")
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
