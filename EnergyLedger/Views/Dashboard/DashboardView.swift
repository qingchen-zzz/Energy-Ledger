import SwiftUI
import SwiftData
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
                    dashboardHeader
                    heroSection
                    // 本月预算只在中间「预算」页展示，首页不再重复放预算卡片。
                    reviewBanner
                    // 7 日趋势已并入月支出卡右上角的波浪折线，下面全部是账单。
                    HomeBillsSection(onAskAdvisor: onAskAdvisor)
                }
                .padding(.horizontal, AppTheme.pagePadding)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.immediately)
            .background(AppTheme.appBackground.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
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

    /// 自定义首页标题：圆润可爱的圆体大标题 + 玻璃设置按钮（替代系统大标题）。
    private var dashboardHeader: some View {
        HStack(alignment: .center) {
            Text(AppConfiguration.appName)
                .font(.system(size: 30, weight: .heavy, design: .rounded))
                .foregroundStyle(AppTheme.primaryText)
            Spacer()
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.energyBlue)
                    .frame(width: 36, height: 36)
                    .glassSurface(cornerRadius: 14)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("设置")
        }
        .padding(.top, 6)
    }

    /// 首页头部：fatfish 吉祥物压在月支出卡上沿 + 卡片 + 贴边的预算副卡条。
    private var heroSection: some View {
        VStack(spacing: -14) {
            heroCard
                .overlay(alignment: .top) {
                    mascotBadge
                        .offset(y: -34)
                }
                .padding(.top, 36)
                .zIndex(1)
            budgetStrip
        }
    }

    /// 趴在上沿的大号胖鱼吉祥物（无名牌，纯图片）。
    private var mascotBadge: some View {
        Image("FatFishMascot")
            .resizable()
            .scaledToFill()
            .frame(width: 76, height: 76)
            .clipShape(Circle())
            .background(Circle().fill(AppTheme.cardBackground))
            .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 2))
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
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

    /// 月支出卡片：轻点空白处或「统计 ›」弹出收支构成；无眼睛按钮、无今日支出。
    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(AppTheme.energyBlue)
                            .frame(width: 3, height: 12)
                        Text("月支出")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    Text(MoneyFormatter.string(vm.monthExpense))
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .foregroundStyle(AppTheme.primaryText)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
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
            // 月收入 / 月结余紧凑并排（去掉今日支出）。
            HStack(spacing: 22) {
                miniMetric(title: "月收入", value: MoneyFormatter.string(vm.monthIncome), accent: AppTheme.incomeGreen)
                miniMetric(title: "月结余", value: MoneyFormatter.string(vm.monthBalance), accent: .orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassSurface()
        .contentShape(RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        .onTapGesture { showMonthlyStatistics = true }
        .accessibilityLabel("月支出 \(MoneyFormatter.string(vm.monthExpense))，轻点查看收支分类构成")
    }

    /// 指标：左侧彩色短竖杠区分项，数值字体颜色统一为主文字色；宽度随内容收紧。
    private func miniMetric(title: String, value: String, accent: Color) -> some View {
        HStack(alignment: .center, spacing: 5) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(accent)
                .frame(width: 3, height: 18)
            VStack(alignment: .leading, spacing: 1) {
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
        }
        .fixedSize(horizontal: true, vertical: false)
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
    @State private var showCalendar = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button {
                    showCalendar = true
                } label: {
                    HStack(spacing: 4) {
                        Text("记录明细")
                            .font(.headline)
                            .foregroundStyle(AppTheme.primaryText)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开账本日历")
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
                            Text("大肥鱼助手")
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
                .accessibilityLabel("问问大肥鱼助手：\(insight.text)")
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
        .sheet(isPresented: $showCalendar) {
            NavigationStack {
                LedgerCalendarView()
            }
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

/// 账本日历（点「记录明细 ›」打开）：按月显示每日支出热力，点任意一天查看当日账单。
private struct LedgerCalendarView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Transaction.transactionDate, order: .reverse) private var allTransactions: [Transaction]

    @State private var monthAnchor: Date = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
    @State private var selectedDay: Date = Calendar.current.startOfDay(for: Date())
    @State private var categories: [UUID: Category] = [:]

    private let calendar = Calendar.current
    private let weekdaySymbols = ["一", "二", "三", "四", "五", "六", "日"]

    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月"
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日（EEE）"
        return f
    }()

    private var monthInterval: DateInterval {
        calendar.dateInterval(of: .month, for: monthAnchor)
            ?? DateInterval(start: monthAnchor, duration: 31 * 86_400)
    }

    private var monthTransactions: [Transaction] {
        allTransactions.filter { $0.transactionDate >= monthInterval.start && $0.transactionDate < monthInterval.end }
    }

    private var dailyStats: [Date: (expense: Decimal, income: Decimal)] {
        var map: [Date: (expense: Decimal, income: Decimal)] = [:]
        for tx in monthTransactions where tx.hasAmount {
            let key = calendar.startOfDay(for: tx.transactionDate)
            var entry = map[key] ?? (expense: 0, income: 0)
            if tx.type == .expense {
                entry.expense += tx.amount
            } else if tx.type == .income || tx.type == .refund {
                entry.income += tx.amount
            }
            map[key] = entry
        }
        return map
    }

    private var monthExpenseTotal: Decimal {
        dailyStats.values.reduce(Decimal(0)) { $0 + $1.expense }
    }

    private var monthIncomeTotal: Decimal {
        dailyStats.values.reduce(Decimal(0)) { $0 + $1.income }
    }

    private var maxDailyExpense: Double {
        dailyStats.values.map { NSDecimalNumber(decimal: $0.expense).doubleValue }.max() ?? 0
    }

    /// 公历月网格：周一开头，首尾用 nil 补齐整周。
    private var monthCells: [Date?] {
        let firstDay = monthInterval.start
        let firstWeekday = calendar.component(.weekday, from: firstDay)
        let leading = (firstWeekday + 5) % 7
        let dayRange = calendar.range(of: .day, in: .month, for: firstDay) ?? 1..<1
        var cells: [Date?] = Array(repeating: nil, count: leading)
        for day in dayRange {
            if let date = calendar.date(byAdding: .day, value: day - 1, to: firstDay) {
                cells.append(calendar.startOfDay(for: date))
            }
        }
        while cells.count % 7 != 0 { cells.append(nil) }
        return cells
    }

    private var selectedDayTransactions: [Transaction] {
        allTransactions.filter { calendar.isDate($0.transactionDate, inSameDayAs: selectedDay) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                monthHeader
                summaryRow
                calendarCard
                selectedDaySection
            }
            .padding(.horizontal, AppTheme.pagePadding)
            .padding(.vertical, 10)
        }
        .background(AppTheme.appBackground.ignoresSafeArea())
        .navigationTitle("账本日历")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
            }
        }
        .onAppear {
            var map: [UUID: Category] = [:]
            for category in CategoryRepository.fetchAll(in: context) {
                map[category.id] = category
            }
            categories = map
        }
    }

    private var monthHeader: some View {
        HStack(spacing: 8) {
            Text(Self.monthFormatter.string(from: monthAnchor))
                .font(.title3.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
            Button("回今天") {
                let today = calendar.startOfDay(for: Date())
                monthAnchor = calendar.dateInterval(of: .month, for: today)?.start ?? today
                selectedDay = today
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppTheme.energyBlue)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(AppTheme.energyBlueSoft, in: Capsule())
            Spacer()
            Button {
                shiftMonth(-1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(width: 34, height: 34)
                    .glassSurface(cornerRadius: 12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("上个月")
            Button {
                shiftMonth(1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .frame(width: 34, height: 34)
                    .glassSurface(cornerRadius: 12)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("下个月")
        }
    }

    private func shiftMonth(_ delta: Int) {
        guard let target = calendar.date(byAdding: .month, value: delta, to: monthAnchor),
              let interval = calendar.dateInterval(of: .month, for: target) else { return }
        monthAnchor = interval.start
        let dayCount = calendar.range(of: .day, in: .month, for: interval.start)?.count ?? 1
        let day = min(calendar.component(.day, from: selectedDay), dayCount)
        selectedDay = calendar.date(byAdding: .day, value: day - 1, to: interval.start) ?? interval.start
    }

    private var summaryRow: some View {
        HStack(spacing: 6) {
            Text("月支出 \(MoneyFormatter.string(monthExpenseTotal))")
            Text("|")
            Text("月收入 \(MoneyFormatter.string(monthIncomeTotal))")
            Spacer()
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(AppTheme.secondaryText)
        .monospacedDigit()
    }

    private var calendarCard: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(weekdaySymbols, id: \.self) { symbol in
                    Text(symbol)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(AppTheme.secondaryText)
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(Array(monthCells.enumerated()), id: \.offset) { _, date in
                    dayCell(date)
                }
            }
            HStack(spacing: 3) {
                Spacer()
                Text("收入多")
                    .font(.system(size: 9))
                    .foregroundStyle(AppTheme.secondaryText)
                ForEach(0..<5, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(AppTheme.energyBlue.opacity(0.08 + Double(index) * 0.15))
                        .frame(width: 14, height: 6)
                }
                Text("支出多")
                    .font(.system(size: 9))
                    .foregroundStyle(AppTheme.secondaryText)
            }
            .padding(.top, 2)
        }
        .padding(12)
        .glassSurface()
    }

    @ViewBuilder
    private func dayCell(_ date: Date?) -> some View {
        if let date {
            let stats = dailyStats[date] ?? (expense: Decimal(0), income: Decimal(0))
            let expense = NSDecimalNumber(decimal: stats.expense).doubleValue
            let ratio = maxDailyExpense > 0 ? expense / maxDailyExpense : 0
            let isSelected = calendar.isDate(date, inSameDayAs: selectedDay)
            let isToday = calendar.isDateInToday(date)
            VStack(spacing: 0) {
                Text("\(calendar.component(.day, from: date))")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(isSelected ? Color.white : AppTheme.primaryText)
                if expense > 0 {
                    Text("-" + MoneyFormatter.string(stats.expense).replacingOccurrences(of: "¥", with: ""))
                        .font(.system(size: 8, weight: .medium, design: .rounded))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.92) : AppTheme.energyBlue)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                } else {
                    Color.clear.frame(height: 10)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected
                          ? AnyShapeStyle(AppTheme.energyBlue)
                          : AnyShapeStyle(AppTheme.energyBlue.opacity(expense > 0 ? 0.08 + 0.26 * ratio : 0)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isToday && !isSelected ? AppTheme.energyBlue.opacity(0.7) : Color.clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
            .onTapGesture { selectedDay = date }
            .accessibilityLabel("\(Self.dayFormatter.string(from: date)) 支出 \(expense > 0 ? MoneyFormatter.string(stats.expense) : "0")")
        } else {
            Color.clear.frame(height: 46)
        }
    }

    private var selectedDaySection: some View {
        let stats = dailyStats[calendar.startOfDay(for: selectedDay)] ?? (expense: Decimal(0), income: Decimal(0))
        let items = selectedDayTransactions
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.dayFormatter.string(from: selectedDay))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Spacer()
                Text("支 \(MoneyFormatter.string(stats.expense)) | 收 \(MoneyFormatter.string(stats.income))")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(AppTheme.secondaryText)
                    .monospacedDigit()
            }
            if items.isEmpty {
                Text("这一天没有账单")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                ForEach(items) { tx in
                    let category = tx.categoryID.flatMap { categories[$0] }
                    HStack(spacing: 10) {
                        Image(systemName: category?.icon ?? "creditcard")
                            .font(.subheadline)
                            .frame(width: 34, height: 34)
                            .background(AppTheme.energyBlueSoft, in: Circle())
                            .foregroundStyle(AppTheme.energyBlue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category?.name ?? "未分类")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.primaryText)
                                .lineLimit(1)
                            Text("\(LedgerFormatters.hourMinute.string(from: tx.transactionDate)) | \(tx.merchant)")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.secondaryText)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if tx.hasAmount {
                            AmountText(amount: tx.amount, type: tx.type)
                        } else {
                            Text("金额待补充")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                .stroke(AppTheme.separator, lineWidth: 1)
        )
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
