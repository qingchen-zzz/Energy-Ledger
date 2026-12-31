import SwiftUI
import SwiftData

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

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("帮你跟进")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(AppTheme.primaryText)
                        Spacer()
                        Button {
                            withAnimation { messages = [] }
                        } label: {
                            Image(systemName: "plus")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(AppTheme.primaryText)
                                .frame(width: 32, height: 32)
                                .background(AppTheme.cardBackground, in: Circle())
                        }
                        .accessibilityLabel("清空对话")
                    }
                    .padding(.horizontal, AppTheme.pagePadding)

                    heroCard

                    Text("为你推荐")
                        .font(.headline)
                        .foregroundStyle(AppTheme.primaryText)
                        .padding(.horizontal, AppTheme.pagePadding)

                    recommendationCard(
                        icon: "SavingsMascot",
                        title: "攒钱计划",
                        subtitle: "持续跟进 · 离目标更近一点",
                        description: "跟着你的攒钱计划，提醒该存的钱、跟进实际进度；进度落后时，一起想想怎么赶上。",
                        prompt: "我想定个计划，把钱慢慢攒起来。"
                    )
                    .padding(.horizontal, AppTheme.pagePadding)

                    recommendationCard(
                        icon: "BudgetGuardMascot",
                        title: "预算守护",
                        subtitle: "持续守护 · 开支更有计划",
                        description: "跟进这个账本的预算和支出，结合剩余时间与必要开销，帮你调整花钱节奏，尽量避免超支。",
                        prompt: "帮我控制开支，尽量别超预算。"
                    )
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

                    if busy {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在根据账单统计生成建议…")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                        .padding(.horizontal, AppTheme.pagePadding)
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 20)
            }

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

    /// 消费首页/预算页递交的提问；正在请求时保留待下次消费。
    private func consumePendingQuestion() {
        guard let text = AdvisorQuestionRequest.pendingText else { return }
        guard !busy else { return }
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
                Text(plan == nil ? "每月预计少花 ¥\(suggestedSaving)" : "每月预计少花 ¥\(plan?.estimatedMonthlySaving ?? suggestedSaving)")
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

            Text("基于\(digest.source) \(digest.transactionCount) 笔支出聚合统计生成，参考预估，实际效果因人而异。")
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

    private func recommendationCard(
        icon: String,
        title: String,
        subtitle: String,
        description: String,
        prompt: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(icon)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 38, height: 38)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(AppTheme.separator, lineWidth: 0.5))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(AppTheme.primaryText)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                Spacer()
                Button("开启") { ask(prompt) }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(AppTheme.energyBlueSoft, in: Capsule())
                    .foregroundStyle(AppTheme.energyBlue)
            }
            Text(description)
                .font(.subheadline)
                .foregroundStyle(AppTheme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                ask(prompt)
            } label: {
                Text(prompt)
                    .font(.caption)
                    .foregroundStyle(AppTheme.energyBlue)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(AppTheme.energyBlueSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                .stroke(AppTheme.separator, lineWidth: 1)
        )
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
            .padding(.vertical, 9)
            .background(AppTheme.cardBackground, in: Capsule())
            .overlay(Capsule().stroke(AppTheme.separator, lineWidth: 1))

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
        .background(AppTheme.appBackground)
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
        Task {
            do {
                let answer = try await AIAdvisorService.ask(text, digest: currentDigest, config: config)
                await MainActor.run {
                    messages.append(AdvisorMessage(role: .assistant, text: answer))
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
}
