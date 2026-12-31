import SwiftUI
import SwiftData
import UIKit

/// 跨页面提问递交：首页/预算页的全局提问条把问题递交给「帮你跟进」页处理。
/// 使用静态 pendingText 保证目标 Tab 懒加载创建后仍能取到问题（通知只是唤醒信号）。
enum AdvisorQuestionRequest {
    static let notification = Notification.Name("com.energyledger.advisor.question")
    static var pendingText: String?

    static func submit(_ text: String) {
        pendingText = text
        NotificationCenter.default.post(name: notification, object: nil)
    }
}

private struct AdvisorMessage: Identifiable {
    enum Role { case user, assistant }
    let id = UUID()
    let role: Role
    let text: String
}

/// 「帮你跟进」：基于 NAS（或本机）账单聚合统计，调用用户自配的 OpenAI 兼容接口生成省钱计划并支持自由提问。
struct AIAdvisorView: View {
    @Environment(\.modelContext) private var context
    @StateObject private var voice = VoiceRecognitionService()

    @State private var digest = SpendingDigest(
        source: "本机账本",
        periodTitle: "近 30 天",
        totalExpense: 0,
        transactionCount: 0,
        dailyAverage: 0,
        monthlyBudget: 0,
        categoryTotals: [],
        peakTimeText: nil
    )
    @State private var plan: SavingsPlan?
    @State private var messages: [AdvisorMessage] = []
    @State private var question = ""
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var showSettings = false
    @State private var showQuickPrompts = false
    /// 对话历史 sheet：对话内容不常驻在主列表，点「查看历史」才显示。
    @State private var showHistorySheet = false
    /// 跟进方案卡片（攒钱计划/预算守护/自定义方案），AI 可通过动作协议修改。
    @State private var planItems: [FollowUpPlanItem] = FollowUpPlanStore.load()
    @State private var showCustomPlanSheet = false
    /// AI 申请删除账单时先弹确认，用户同意才执行。
    @State private var pendingDeletion: AIActionExecutionResult?
    @State private var customTitle = ""
    @State private var customDetail = ""
    @State private var customPrompt = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("帮你跟进")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(AppTheme.primaryText)
                        Spacer()
                        if !messages.isEmpty {
                            Button {
                                showHistorySheet = true
                            } label: {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(AppTheme.primaryText)
                                    .frame(width: 32, height: 32)
                                    .background(AppTheme.cardBackground, in: Circle())
                            }
                            .accessibilityLabel("查看对话历史")
                        }
                    }
                    .padding(.horizontal, AppTheme.pagePadding)

                    heroCard

                    Text("跟进方案")
                        .font(.headline)
                        .foregroundStyle(AppTheme.primaryText)
                        .padding(.horizontal, AppTheme.pagePadding)
                        .overlay(alignment: .trailing) {
                            Text("长按卡片可排序")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.secondaryText)
                                .padding(.trailing, AppTheme.pagePadding)
                        }

                    ForEach(planItems) { item in
                        followUpPlanCard(item)
                            .padding(.horizontal, AppTheme.pagePadding)
                    }

                    // 自定义方案入口：手动新增；AI 也可通过 update_plan 动作自动创建。
                    Button {
                        customTitle = ""
                        customDetail = ""
                        customPrompt = ""
                        showCustomPlanSheet = true
                    } label: {
                        Label("新增自定义方案", systemImage: "plus.circle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.energyBlue)
                            .frame(maxWidth: .infinity)
                            .padding(12)
                            .background(AppTheme.energyBlueSoft, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, AppTheme.pagePadding)

                    if !messages.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("AI 对话")
                                .font(.headline)
                                .foregroundStyle(AppTheme.primaryText)
                            ForEach(messages) { message in
                                messageBubble(message)
                            }
                        }
                        .padding(.horizontal, AppTheme.pagePadding)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(AppTheme.expenseRed)
                            .padding(.horizontal, AppTheme.pagePadding)
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 20)
                // 键盘可被轻易收起：滚动即收 + 点击列表空白处即收。
                .scrollDismissesKeyboard(.immediately)
                .onTapGesture { hideKeyboard() }
            }

            latestActivityBar
            composerBar
        }
        .background(AppTheme.appBackground.ignoresSafeArea())
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                AIAdvisorSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showSettings = false }
                        }
                    }
            }
        }
        .confirmationDialog("快捷提问", isPresented: $showQuickPrompts) {
            Button("这个月哪类开销最该压缩？") { ask("这个月哪类开销最该压缩？") }
            Button("帮我定一个下个月省钱目标") { ask("帮我定一个下个月省钱目标") }
            Button("按当前节奏月底会超预算吗？") { ask("按当前节奏月底会超预算吗？") }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showHistorySheet) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if messages.isEmpty {
                            Text("还没有对话记录。")
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 60)
                        } else {
                            ForEach(messages) { message in
                                messageBubble(message)
                            }
                        }
                    }
                    .padding(.horizontal, AppTheme.pagePadding)
                    .padding(.vertical, 16)
                }
                .background(AppTheme.appBackground.ignoresSafeArea())
                .navigationTitle("对话历史")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清空", role: .destructive) {
                            messages = []
                            showHistorySheet = false
                        }
                        .disabled(messages.isEmpty)
                    }
                }
            }
        }
        .alert("确认删除账单", isPresented: deletionAlertBinding, presenting: pendingDeletion) { pending in
            Button("删除 \(pending.pendingDeletion.count) 笔", role: .destructive) {
                let deleted = AIAdvisorActionExecutor.confirmDeletion(pending, context: context)
                messages.append(AdvisorMessage(role: .assistant, text: deleted > 0 ? "✅ 已按你的确认删除 \(deleted) 笔账单。" : "删除未生效。"))
                Task { await refreshDigestOnly() }
            }
            Button("取消", role: .cancel) {
                messages.append(AdvisorMessage(role: .assistant, text: "已取消 AI 的删除请求，未改动任何账单。"))
            }
        } message: { pending in
            Text("\(pending.pendingDeletionReason ?? "AI 认为这些账单需要删除")\n共 \(pending.pendingDeletion.count) 笔，删除后无法恢复。")
        }
        .sheet(isPresented: $showCustomPlanSheet) {
            NavigationStack {
                Form {
                    Section("方案信息") {
                        TextField("方案名称（如：每周开销统计）", text: $customTitle)
                        TextField("说明文案（卡片上展示）", text: $customDetail, axis: .vertical)
                            .lineLimit(2...4)
                    }
                    Section("开启时发给 AI 的问题") {
                        TextField("如：统计我每周花了多少钱", text: $customPrompt, axis: .vertical)
                            .lineLimit(2...4)
                    }
                    Section {
                        Text("保存后卡片出现在「跟进方案」里；之后也可以直接让 AI 修改或补充方案说明。")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                }
                .navigationTitle("自定义方案")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showCustomPlanSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            let title = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !title.isEmpty else { return }
                            let prompt = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                            let item = FollowUpPlanItem(
                                id: "custom-\(UUID().uuidString.prefix(8))",
                                icon: "sparkles",
                                title: title,
                                subtitle: "自定义 · 持续跟进",
                                detail: customDetail.trimmingCharacters(in: .whitespacesAndNewlines),
                                prompt: prompt.isEmpty ? "继续跟进「\(title)」这个方案。" : prompt,
                                statsText: nil,
                                statsUpdatedAt: nil,
                                isBuiltin: false,
                                createdAt: Date(),
                                updatedAt: Date()
                            )
                            planItems.insert(item, at: 0)
                            FollowUpPlanStore.save(planItems)
                            showCustomPlanSheet = false
                        }
                        .disabled(customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .onAppear {
            voice.onFinish = { text in
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    question = text
                }
            }
        }
        .task {
            await reload()
            consumePendingQuestion()
        }
        .onReceive(NotificationCenter.default.publisher(for: AdvisorQuestionRequest.notification)) { _ in
            consumePendingQuestion()
        }
    }

    /// 消费首页/预算页递交的提问；正在请求时保留待 1.5 秒后重试，避免问题被丢弃。
    private func consumePendingQuestion() {
        guard let text = AdvisorQuestionRequest.pendingText else { return }
        guard !busy else {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                consumePendingQuestion()
            }
            return
        }
        AdvisorQuestionRequest.pendingText = nil
        ask(text)
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.subheadline.weight(.semibold))
                Text(plan == nil ? "开启 AI 跟进，自动发现省钱机会" : "发现 \(plan?.opportunityCount ?? 0) 项省钱机会")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "sparkles")
                    .font(.title2)
                    .opacity(0.85)
            }
            .foregroundStyle(.white)

            VStack(alignment: .leading, spacing: 4) {
                Text("结合支出和预算调整开销")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.88))
                // 未开启 AI 时显示本地固定比例估算（打星号注明）；开启后由 AI 根据历史账单计算。
                Text(plan == nil ? "每月预计少花 ¥\(suggestedSaving) *" : "每月预计少花 ¥\(plan?.estimatedMonthlySaving ?? suggestedSaving)")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
            }

            Button {
                if !AIAdvisorConfiguration.load().canCall {
                    showSettings = true
                } else {
                    generatePlan()
                }
            } label: {
                Text(plan == nil ? "开启 AI 省钱方案" : "重新生成省钱方案")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color(uiColor: UIColor { traits in
                        traits.userInterfaceStyle == .dark
                            ? UIColor(red: 0.043, green: 0.059, blue: 0.090, alpha: 1)
                            : UIColor(red: 0.122, green: 0.388, blue: 1.000, alpha: 1)
                    }))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(.white, in: Capsule())
            }
            .disabled(busy)

            Text(plan == nil
                 ? "* 本地按预算/支出的固定比例估算，仅供参考；开启 AI 后由 AI 根据历史账单计算实际可省金额。"
                 : "金额由 AI 根据\(digest.source) \(digest.transactionCount) 笔支出计算，参考预估，实际效果因人而异。")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.78))
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [
                    Color(uiColor: UIColor(red: 0.17, green: 0.40, blue: 0.98, alpha: 1)),
                    Color(uiColor: UIColor(red: 0.04, green: 0.52, blue: 1.00, alpha: 1))
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .padding(.horizontal, AppTheme.pagePadding)
    }

    private var suggestedSaving: String {
        let ratio = Decimal(string: "0.08") ?? 0
        let value = digest.monthlyBudget > 0 ? digest.monthlyBudget * ratio : digest.totalExpense * ratio
        return AIAdvisorService.decimalString(value)
    }

    /// 方案图标：优先资产目录图（内置女仆形象），否则按 SF Symbol 渲染（AI 自定义方案可指定）。
    @ViewBuilder
    private func planIcon(_ name: String) -> some View {
        if UIImage(named: name) != nil {
            Image(name)
                .resizable()
                .scaledToFill()
                .frame(width: 38, height: 38)
                .clipShape(Circle())
                .overlay(Circle().stroke(AppTheme.separator, lineWidth: 0.5))
        } else {
            Image(systemName: name.isEmpty ? "sparkles" : name)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(AppTheme.energyBlue)
                .frame(width: 38, height: 38)
                .background(AppTheme.energyBlueSoft, in: Circle())
                .overlay(Circle().stroke(AppTheme.separator, lineWidth: 0.5))
        }
    }

    /// 跟进方案卡片：说明文案与提示词均来自 FollowUpPlanStore（AI 可通过 update_plan / plan_stats 修改）。
    @ViewBuilder
    private func followUpPlanCard(_ item: FollowUpPlanItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                planIcon(item.icon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.headline)
                        .foregroundStyle(AppTheme.primaryText)
                    Text(item.subtitle)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                Spacer()
                Button("开启") { ask(item.prompt) }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(AppTheme.energyBlueSoft, in: Capsule())
                    .foregroundStyle(AppTheme.energyBlue)
            }
            if !item.detail.isEmpty {
                Text(item.detail)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if item.notifyEachMatched == true || item.weeklyReminder != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if item.notifyEachMatched == true {
                        HStack(spacing: 4) {
                            Image(systemName: "bell.badge")
                            Text(Self.planNotifyScopeText(item))
                        }
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                    }
                    if let reminder = item.weeklyReminder {
                        HStack(spacing: 4) {
                            Image(systemName: "clock.badge")
                            Text("每\(Self.weekdayNames[reminder.weekday - 1]) \(reminder.hour) 点提醒查看跟进统计")
                        }
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryText)
                    }
                }
            }
            if let stats = item.statsText, !stats.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: "chart.bar.doc.horizontal")
                            .font(.caption)
                        Text("跟进结果")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(AppTheme.secondaryText)
                    Text(stats)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if let date = item.statsUpdatedAt {
                        Text("更新于 \(Self.statsFormatter.string(from: date))")
                            .font(.caption2)
                            .foregroundStyle(AppTheme.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(AppTheme.energyBlueSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            Button {
                ask(item.prompt)
            } label: {
                Text(item.prompt)
                    .font(.caption)
                    .foregroundStyle(AppTheme.energyBlue)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(AppTheme.energyBlueSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            if !item.isBuiltin {
                Button(role: .destructive) {
                    planItems.removeAll { $0.id == item.id }
                    FollowUpPlanStore.save(planItems)
                } label: {
                    Text("删除该方案")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.expenseRed)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                .stroke(AppTheme.separator, lineWidth: 1)
        )
        .contextMenu {
            Button {
                withAnimation { pinPlan(item) }
            } label: {
                Label("置顶", systemImage: "arrow.up.to.line")
            }
            Button {
                withAnimation { movePlan(item, offset: -1) }
            } label: {
                Label("上移", systemImage: "arrow.up")
            }
            Button {
                withAnimation { movePlan(item, offset: 1) }
            } label: {
                Label("下移", systemImage: "arrow.down")
            }
            if !item.isBuiltin {
                Divider()
                Button(role: .destructive) {
                    withAnimation {
                        planItems.removeAll { $0.id == item.id }
                        FollowUpPlanStore.save(planItems)
                    }
                } label: {
                    Label("删除该方案", systemImage: "trash")
                }
            }
        }
    }

    /// 卡片置顶（排序持久化）。
    private func pinPlan(_ item: FollowUpPlanItem) {
        guard let index = planItems.firstIndex(where: { $0.id == item.id }) else { return }
        planItems.remove(at: index)
        planItems.insert(item, at: 0)
        FollowUpPlanStore.save(planItems)
    }

    /// 卡片上移/下移（offset -1 / +1，排序持久化）。
    private func movePlan(_ item: FollowUpPlanItem, offset: Int) {
        guard let index = planItems.firstIndex(where: { $0.id == item.id }) else { return }
        let target = index + offset
        guard planItems.indices.contains(target) else { return }
        planItems.swapAt(index, target)
        FollowUpPlanStore.save(planItems)
    }

    private static let statsFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    /// 1=周日 … 7=周六 的中文简称。
    static let weekdayNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    /// 每笔通知的匹配范围说明。
    private static func planNotifyScopeText(_ item: FollowUpPlanItem) -> String {
        let category = item.matchCategoryName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let keywords = (item.matchKeywords ?? []).filter { !$0.isEmpty }
        if let category, !category.isEmpty, !keywords.isEmpty {
            return "每笔「\(category)」或含 \(keywords.joined(separator: "/")) 的支出会通知你"
        }
        if let category, !category.isEmpty {
            return "每笔「\(category)」支出会通知你"
        }
        if !keywords.isEmpty {
            return "每笔含 \(keywords.joined(separator: "/")) 的支出会通知你"
        }
        return "每笔支出都会通知你"
    }

    private func messageBubble(_ message: AdvisorMessage) -> some View {
        HStack {
            if message.role == .user { Spacer(minLength: 40) }
            Text(message.text)
                .font(.subheadline)
                .foregroundStyle(message.role == .user ? .white : AppTheme.primaryText)
                .padding(12)
                .background(
                    message.role == .user
                        ? AnyShapeStyle(AppTheme.energyBlue)
                        : AnyShapeStyle(AppTheme.cardBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            if message.role == .assistant { Spacer(minLength: 40) }
        }
    }

    /// 输入条上方的最新动态条：对话内容不常驻主列表，这里只显示一条摘要，点按查看完整历史。
    @ViewBuilder
    private var latestActivityBar: some View {
        if busy || !messages.isEmpty {
            Button {
                showHistorySheet = true
            } label: {
                HStack(spacing: 8) {
                    if busy {
                        ProgressView().controlSize(.small)
                        Text("AI 正在根据账单思考…")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                    } else {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.caption)
                            .foregroundStyle(AppTheme.energyBlue)
                        Text(messages.last(where: { $0.role == .assistant })?.text ?? "AI 已回复")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(messages.isEmpty ? "" : "历史 ›")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.energyBlue)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(AppTheme.cardBackground)
                // 让整条（含 Spacer 空白区）都可点击打开历史。
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// 点击列表空白处收起键盘。
    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var composerBar: some View {
        HStack(spacing: 8) {
            Button {
                showQuickPrompts = true
            } label: {
                Image(systemName: "plus.circle")
                    .font(.title2)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            HStack(spacing: 6) {
                TextField("想让 Energy 帮你做什么？", text: $question)
                    .font(.subheadline)
                    .submitLabel(.send)
                    .onSubmit { sendQuestion() }
                Button {
                    if voice.isRecording { voice.stop() } else { voice.start() }
                } label: {
                    Image(systemName: voice.isRecording ? "mic.fill" : "mic")
                        .foregroundStyle(voice.isRecording ? AppTheme.expenseRed : AppTheme.secondaryText)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassSurface(cornerRadius: 20)

            Button {
                sendQuestion()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .foregroundStyle(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? AppTheme.secondaryText : AppTheme.energyBlue)
            }
            .disabled(busy || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, AppTheme.pagePadding)
        .padding(.vertical, 10)
    }

    private func reload() async {
        digest = await AIAdvisorService.loadDigest(context: context)
        if AIAdvisorConfiguration.load().canCall {
            generatePlan()
        }
    }

    private func generatePlan() {
        guard !busy else { return }
        busy = true
        errorMessage = nil
        let config = AIAdvisorConfiguration.load()
        let currentDigest = digest
        Task {
            do {
                let generated = try await AIAdvisorService.generatePlan(digest: currentDigest, config: config)
                await MainActor.run {
                    plan = generated
                    busy = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    busy = false
                }
            }
        }
    }

    private func sendQuestion() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        question = ""
        ask(text)
    }

    private func ask(_ text: String) {
        guard !busy else { return }
        let config = AIAdvisorConfiguration.load()
        guard config.canCall else {
            errorMessage = AIAdvisorError.notConfigured.localizedDescription
            showSettings = true
            return
        }
        messages.append(AdvisorMessage(role: .user, text: text))
        busy = true
        errorMessage = nil
        let currentDigest = digest
        let snapshot = AIAdvisorService.loadLedgerSnapshotJSON(context: context)
        Task {
            do {
                let reply = try await AIAdvisorService.ask(text, digest: currentDigest, config: config, ledgerSnapshotJSON: snapshot)
                // 解析并执行 AI 动作（改卡片 / 批量记账 / 改账单；删除只登记，待用户确认）
                let actions = AIAdvisorActionExecutor.parseActions(from: reply)
                let display = Self.strippedDisplayText(reply)
                await MainActor.run {
                    messages.append(AdvisorMessage(role: .assistant, text: display))
                    if !actions.isEmpty {
                        let execution = AIAdvisorActionExecutor.execute(actions: actions, context: context)
                        planItems = FollowUpPlanStore.load()
                        if !execution.appliedNotes.isEmpty {
                            messages.append(AdvisorMessage(role: .assistant, text: "✅ " + execution.appliedNotes.joined(separator: "；")))
                        }
                        if !execution.pendingDeletion.isEmpty {
                            pendingDeletion = execution
                        }
                    }
                    busy = false
                    // 兜底：提问先于「AI 省钱方案」生成时（如从首页提问条直接进来），补一次生成，
                    // 避免 heroCard 一直停留在本地估算星号状态。
                    if plan == nil, AIAdvisorConfiguration.load().canCall {
                        generatePlan()
                    }
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    busy = false
                }
            }
        }
    }

    /// 从 AI 回复中剥离动作 JSON 代码块，只展示正文。
    static func strippedDisplayText(_ reply: String) -> String {
        var text = reply
        if let range = text.range(of: "```json") {
            text = String(text[..<range.lowerBound])
        } else if let range = text.range(of: "{\"actions\"", options: .backwards) {
            text = String(text[..<range.lowerBound])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// AI 删除请求确认弹窗绑定。
    private var deletionAlertBinding: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )
    }

    /// 动作执行后只刷新统计，不自动重新生成省钱方案（避免额外 API 调用）。
    private func refreshDigestOnly() async {
        digest = await AIAdvisorService.loadDigest(context: context)
    }
}
