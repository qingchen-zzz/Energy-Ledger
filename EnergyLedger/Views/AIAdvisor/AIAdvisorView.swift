import SwiftUI
import SwiftData
import UIKit
import PhotosUI

struct AdvisorMessage: Identifiable {
    enum Role { case user, assistant }
    let id = UUID()
    let role: Role
    let text: String
    var imageData: Data? = nil
}

extension Notification.Name {
    /// AI 回复完成（跟进页据此兜底生成省钱方案）。
    static let advisorReplyArrived = Notification.Name("com.energyledger.advisor.reply")
    /// 跟进方案卡片被 AI 动作修改（跟进页据此重新加载卡片）。
    static let followUpPlansChanged = Notification.Name("com.energyledger.plan.items.changed")
}

// MARK: - 对话控制器

/// AI 对话控制器：对话内容、请求状态、语音输入统一收在这里。
/// 对话只呈现在独立的液态玻璃浮层（AdvisorChatOverlay）里，不再内嵌在跟进页卡片下方。
@MainActor
final class AdvisorChatController: ObservableObject {
    @Published var messages: [AdvisorMessage] = []
    @Published var busy = false
    @Published var errorMessage: String?
    @Published var isPresented = false
    @Published var draft = ""
    @Published var pendingDeletion: AIActionExecutionResult?
    @Published var needSettings = false
    let voice = VoiceRecognitionService()

    init() {
        voice.onFinish = { [weak self] text in
            guard let self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { self.draft = trimmed }
        }
    }

    func open() {
        guard !isPresented else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { isPresented = true }
    }

    /// 点浮层外 / 在外部滑动：关掉窗口、收起键盘并取消未完成的语音。
    func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if voice.isRecording { voice.cancel() }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) { isPresented = false }
    }

    /// 提问入口：提问条、快捷提问、方案卡片「开启」都走这里。
    func submit(_ raw: String, context: ModelContext) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        draft = ""
        open()
        ask(text, context: context)
    }

    func ask(_ text: String, context: ModelContext) {
        guard !busy else { return }
        let config = AIAdvisorConfiguration.load()
        guard config.canCall else {
            errorMessage = AIAdvisorError.notConfigured.localizedDescription
            needSettings = true
            return
        }
        messages.append(AdvisorMessage(role: .user, text: text))
        busy = true
        errorMessage = nil
        Task {
            let digest = await AIAdvisorService.loadDigest(context: context)
            let snapshot = AIAdvisorService.loadLedgerSnapshotJSON(context: context)
            do {
                let reply = try await AIAdvisorService.ask(text, digest: digest, config: config, ledgerSnapshotJSON: snapshot)
                applyReply(reply, context: context)
            } catch {
                errorMessage = error.localizedDescription
            }
            busy = false
        }
    }

    /// 发送图片：先按账单识别（识别到账单就直接入账）；不是账单则把图交给 AI 看图回答。
    func sendImage(_ image: UIImage, context: ModelContext) {
        guard !busy else { return }
        guard let jpeg = image.jpegData(compressionQuality: 0.9) else {
            errorMessage = "无法读取这张图片。"
            return
        }
        open()
        messages.append(AdvisorMessage(role: .user, text: "", imageData: Self.downscaledJPEG(image, maxDimension: 480)))
        busy = true
        errorMessage = nil
        Task {
            var outcome: ImportOutcome?
            do {
                CategoryRepository.ensureDefaults(in: context)
                outcome = try await TransactionService.process(imageData: jpeg, context: context)
            } catch {
                outcome = nil
            }
            if let outcome {
                switch outcome {
                case .posted, .needsReview:
                    messages.append(AdvisorMessage(role: .assistant, text: "✅ 这是一张账单，已自动入账：\(outcome.summary)"))
                    NotificationCenter.postLedgerDidChange()
                    NotificationCenter.default.post(name: .followUpPlansChanged, object: nil)
                    busy = false
                    return
                case .duplicate:
                    messages.append(AdvisorMessage(role: .assistant, text: "这张图看起来是账单，但\(outcome.summary)，没有重复入账。"))
                    busy = false
                    return
                case .ignored:
                    break // 没识别出账单，按普通图片交给 AI
                }
            }
            let config = AIAdvisorConfiguration.load()
            guard config.canCall else {
                errorMessage = AIAdvisorError.notConfigured.localizedDescription
                needSettings = true
                busy = false
                return
            }
            let digest = await AIAdvisorService.loadDigest(context: context)
            let snapshot = AIAdvisorService.loadLedgerSnapshotJSON(context: context)
            let question = "（我发了一张图片）请结合图片内容正常回答；如果和花钱有关，也可以结合我的账单说说。"
            do {
                let reply = try await AIAdvisorService.ask(question, digest: digest, config: config,
                                                           ledgerSnapshotJSON: snapshot,
                                                           imageJPEGData: Self.downscaledJPEG(image, maxDimension: 1024, quality: 0.72))
                applyReply(reply, context: context)
            } catch {
                errorMessage = "看图回答失败：\(error.localizedDescription)"
            }
            busy = false
        }
    }

    /// 执行 AI 回复里的动作协议并把正文写入对话。
    private func applyReply(_ reply: String, context: ModelContext) {
        let actions = AIAdvisorActionExecutor.parseActions(from: reply)
        let display = AIAdvisorView.strippedDisplayText(reply)
        if !display.isEmpty {
            messages.append(AdvisorMessage(role: .assistant, text: display))
        }
        if !actions.isEmpty {
            let execution = AIAdvisorActionExecutor.execute(actions: actions, context: context)
            if !execution.appliedNotes.isEmpty {
                messages.append(AdvisorMessage(role: .assistant, text: "✅ " + execution.appliedNotes.joined(separator: "；")))
            }
            if !execution.pendingDeletion.isEmpty {
                pendingDeletion = execution
            }
            NotificationCenter.postLedgerDidChange()
            NotificationCenter.default.post(name: .followUpPlansChanged, object: nil)
        }
        NotificationCenter.default.post(name: .advisorReplyArrived, object: nil)
    }

    func confirmPendingDeletion(context: ModelContext) {
        guard let pending = pendingDeletion else { return }
        pendingDeletion = nil
        let deleted = AIAdvisorActionExecutor.confirmDeletion(pending, context: context)
        messages.append(AdvisorMessage(role: .assistant, text: deleted > 0 ? "✅ 已按你的确认删除 \(deleted) 笔账单。" : "删除未生效。"))
        NotificationCenter.postLedgerDidChange()
    }

    func cancelPendingDeletion() {
        guard pendingDeletion != nil else { return }
        pendingDeletion = nil
        messages.append(AdvisorMessage(role: .assistant, text: "已取消 AI 的删除请求，未改动任何账单。"))
    }

    /// 缩到最长边 maxDimension 的 JPEG：聊天展示用 480，发给视觉模型用 1024，控制 token 消耗。
    static func downscaledJPEG(_ image: UIImage, maxDimension: CGFloat, quality: CGFloat = 0.72) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxDimension / max(size.width, size.height))
        if scale >= 1 { return image.jpegData(compressionQuality: quality) }
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: quality)
    }
}

// MARK: - 液态玻璃聊天浮层

/// 液态玻璃半透明聊天窗口：盖在任意页面上；点浮层外或在外部区域滑动即关闭（同时收起键盘与语音）。
struct AdvisorChatOverlay: View {
    @ObservedObject var chat: AdvisorChatController
    @Environment(\.modelContext) private var context
    @State private var showSettings = false

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.16)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { chat.dismiss() }
                .gesture(
                    DragGesture(minimumDistance: 10)
                        .onChanged { _ in chat.dismiss() }
                )
                .accessibilityLabel("关闭 AI 对话")
                .accessibilityAddTraits(.isButton)

            panel
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .transition(.opacity)
        .onChange(of: chat.needSettings) { _, need in
            if need {
                chat.needSettings = false
                showSettings = true
            }
        }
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
        .alert("确认删除账单", isPresented: deletionAlertBinding, presenting: chat.pendingDeletion) { pending in
            Button("删除 \(pending.pendingDeletion.count) 笔", role: .destructive) {
                chat.confirmPendingDeletion(context: context)
            }
            Button("取消", role: .cancel) {
                chat.cancelPendingDeletion()
            }
        } message: { pending in
            Text("\(pending.pendingDeletionReason ?? "AI 认为这些账单需要删除")\n共 \(pending.pendingDeletion.count) 笔，删除后无法恢复。")
        }
    }

    private var deletionAlertBinding: Binding<Bool> {
        Binding(
            get: { chat.pendingDeletion != nil },
            set: { if !$0 { chat.pendingDeletion = nil } }
        )
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(AppTheme.energyBlue)
                Text("Energy 助手")
                    .font(.headline)
                    .foregroundStyle(AppTheme.primaryText)
                Spacer()
                Button {
                    chat.dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                .accessibilityLabel("关闭对话")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider().opacity(0.5)

            messagesArea

            AdvisorComposer(chat: chat)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .frame(maxHeight: 540)
        .glassSurface(cornerRadius: 26)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private var messagesArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if chat.messages.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("嗨，我是 Energy 助手")
                                .font(.subheadline.weight(.semibold))
                            Text("可以直接问我省钱建议；点左下角 ＋ 还能发账单图或普通图片给我看，账单会自动入账。")
                                .font(.caption)
                        }
                        .foregroundStyle(AppTheme.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                    }
                    ForEach(chat.messages) { message in
                        bubble(message)
                            .id(message.id)
                    }
                    if chat.busy {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("AI 正在根据账单思考…")
                                .font(.caption)
                                .foregroundStyle(AppTheme.secondaryText)
                        }
                    }
                    if let voiceError = chat.voice.errorMessage {
                        Text(voiceError)
                            .font(.caption)
                            .foregroundStyle(AppTheme.expenseRed)
                    }
                    if let error = chat.errorMessage {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(AppTheme.expenseRed)
                    }
                    Color.clear.frame(height: 1).id("advisor-chat-bottom")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 140, maxHeight: 360)
            .scrollDismissesKeyboard(.immediately)
            .onChange(of: chat.messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("advisor-chat-bottom", anchor: .bottom) }
            }
            .onChange(of: chat.busy) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("advisor-chat-bottom", anchor: .bottom) }
            }
        }
    }

    private func bubble(_ message: AdvisorMessage) -> some View {
        HStack(alignment: .bottom) {
            if message.role == .user { Spacer(minLength: 48) }
            VStack(alignment: .leading, spacing: 6) {
                if let data = message.imageData, let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 160, maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.subheadline)
                        .foregroundStyle(message.role == .user ? .white : AppTheme.primaryText)
                        .textSelection(.enabled)
                }
            }
            .padding(message.imageData == nil ? 10 : 6)
            .background(
                message.role == .user ? AnyShapeStyle(AppTheme.energyBlue) : AnyShapeStyle(AppTheme.cardBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            if message.role == .assistant { Spacer(minLength: 48) }
        }
    }

}

// MARK: - 液态玻璃提问条（首页 / 预算 / 跟进页底部与聊天浮层共用）

/// 一个液态玻璃胶囊里并排放：＋（快捷提问 / 发图片）、输入框、语音；不设发送按钮，键盘回车即发送。
struct AdvisorComposer: View {
    @ObservedObject var chat: AdvisorChatController
    @Environment(\.modelContext) private var context
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                Button("这个月哪类开销最该压缩？") { chat.submit("这个月哪类开销最该压缩？", context: context) }
                Button("帮我定一个下个月省钱目标") { chat.submit("帮我定一个下个月省钱目标", context: context) }
                Button("按当前节奏月底会超预算吗？") { chat.submit("按当前节奏月底会超预算吗？", context: context) }
                Divider()
                Button {
                    showPhotoPicker = true
                } label: {
                    Label("发图片给 AI（账单图自动入账）", systemImage: "photo.on.rectangle")
                }
            } label: {
                Image(systemName: "plus.circle")
                    .font(.title3)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            .accessibilityLabel("更多：快捷提问或发图片")

            TextField("想让 Energy 帮你做什么？", text: $chat.draft)
                .font(.subheadline)
                .submitLabel(.send)
                .onSubmit { chat.submit(chat.draft, context: context) }

            Button {
                if chat.voice.isRecording {
                    chat.voice.stop()
                } else {
                    chat.voice.start()
                }
            } label: {
                Image(systemName: chat.voice.isRecording ? "mic.fill" : "mic")
                    .font(.body)
                    .foregroundStyle(chat.voice.isRecording ? AppTheme.expenseRed : AppTheme.secondaryText)
            }
            .accessibilityLabel(chat.voice.isRecording ? "停止语音输入" : "语音输入")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassSurface(cornerRadius: 22)
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    chat.sendImage(image, context: context)
                } else {
                    chat.errorMessage = "无法读取所选图片。"
                }
            }
        }
    }
}

// MARK: - 「帮你跟进」页

/// 「帮你跟进」：基于 NAS（或本机）账单聚合统计，调用用户自配的 OpenAI 兼容接口生成省钱计划。
/// 方案卡片与提问入口在此页；AI 对话本身在独立的液态玻璃浮层里（AdvisorChatOverlay）。
struct AIAdvisorView: View {
    @Environment(\.modelContext) private var context
    @ObservedObject var chat: AdvisorChatController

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
    @State private var planBusy = false
    @State private var planError: String?
    @State private var showSettings = false
    /// 跟进方案卡片（攒钱计划/预算守护/自定义方案），AI 可通过动作协议修改。
    @State private var planItems: [FollowUpPlanItem] = FollowUpPlanStore.load()
    @State private var showCustomPlanSheet = false
    @State private var customTitle = ""
    @State private var customDetail = ""
    @State private var customPrompt = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("帮你跟进")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(AppTheme.primaryText)
                    Spacer()
                    Button {
                        chat.open()
                    } label: {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(AppTheme.primaryText)
                            .frame(width: 32, height: 32)
                            .background(AppTheme.cardBackground, in: Circle())
                    }
                    .accessibilityLabel("打开 AI 对话窗口")
                }
                .padding(.horizontal, AppTheme.pagePadding)

                // ===== 正在跟进（上方）=====
                sectionTitle("正在跟进")
                if aiEnabled {
                    if let plan {
                        // 开启 AI 省钱后：蓝色卡片换成绿色的「最新跟进方案」状态卡。
                        latestPlanCard(plan)
                            .padding(.horizontal, AppTheme.pagePadding)
                    } else {
                        latestPlanPendingCard
                            .padding(.horizontal, AppTheme.pagePadding)
                    }
                } else {
                    heroCard
                }
                ForEach(activePlans) { item in
                    planRow(item, active: true)
                }
                if !aiEnabled && activePlans.isEmpty {
                    Text("还没有正在跟进的方案：开启下方推荐方案，或开启 AI 省钱跟进生成最新方案。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                        .padding(.horizontal, AppTheme.pagePadding)
                }

                // ===== 为你推荐（下方，与正在跟进分开展示）=====
                if !recommendedPlans.isEmpty {
                    sectionTitle("为你推荐", hint: "长按卡片可排序 · 左滑可删除")
                    ForEach(recommendedPlans) { item in
                        planRow(item, active: false)
                    }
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

                if let planError {
                    Text(planError)
                        .font(.caption)
                        .foregroundStyle(AppTheme.expenseRed)
                        .padding(.horizontal, AppTheme.pagePadding)
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.immediately)
        .onTapGesture { hideKeyboard() }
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
        .task {
            await reload()
        }
        .onChange(of: showSettings) { _, showing in
            // 从设置页开启 AI 回来后：立即生成最新跟进方案（绿色状态卡）。
            if !showing, plan == nil, AIAdvisorConfiguration.load().canCall, !planBusy {
                generatePlan()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .followUpPlansChanged)) { _ in
            planItems = FollowUpPlanStore.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .advisorReplyArrived)) { _ in
            if plan == nil, AIAdvisorConfiguration.load().canCall, !planBusy {
                generatePlan()
            }
        }
    }

    /// 点击列表空白处收起键盘。
    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var aiEnabled: Bool {
        AIAdvisorConfiguration.load().canCall
    }

    private var activePlans: [FollowUpPlanItem] {
        planItems.filter { $0.isActive == true }
    }

    private var recommendedPlans: [FollowUpPlanItem] {
        planItems.filter { $0.isActive != true }
    }

    /// 分区标题（标题与提示同一行排布，不再用 overlay 叠字）。
    private func sectionTitle(_ text: String, hint: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text)
                .font(.headline)
                .foregroundStyle(AppTheme.primaryText)
            if let hint {
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AppTheme.pagePadding)
    }

    /// 方案行：自定义方案包一层左滑删除；内置方案不能删。
    @ViewBuilder
    private func planRow(_ item: FollowUpPlanItem, active: Bool) -> some View {
        if item.isBuiltin {
            followUpPlanCard(item, active: active)
                .padding(.horizontal, AppTheme.pagePadding)
        } else {
            SwipeToDeleteCard(onDelete: {
                withAnimation {
                    planItems.removeAll { $0.id == item.id }
                    FollowUpPlanStore.save(planItems)
                }
            }) {
                followUpPlanCard(item, active: active)
            }
            .padding(.horizontal, AppTheme.pagePadding)
        }
    }

    /// 「开启」= 进入正在跟进（置顶并让 AI 按方案出一次结果）；「关闭」= 退出跟进回到推荐列表。
    private func togglePlan(_ item: FollowUpPlanItem, toActive: Bool) {
        guard let index = planItems.firstIndex(where: { $0.id == item.id }) else { return }
        planItems[index].isActive = toActive
        planItems[index].updatedAt = Date()
        if toActive {
            let updated = planItems.remove(at: index)
            planItems.insert(updated, at: 0)
        }
        FollowUpPlanStore.save(planItems)
        if toActive {
            chat.submit(item.prompt, context: context)
        }
    }

    /// 开启 AI 后的绿色「最新跟进方案」卡：替代原来的蓝色卡片。
    private func latestPlanCard(_ current: SavingsPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(AppTheme.incomeGreen)
                    .frame(width: 8, height: 8)
                Text("最新跟进方案")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.incomeGreen)
                Text("跟进中")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(AppTheme.incomeGreen, in: Capsule())
                Spacer()
                Button {
                    generatePlan()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.incomeGreen)
                        .frame(width: 28, height: 28)
                }
                .disabled(planBusy)
                .accessibilityLabel("重新生成最新跟进方案")
            }
            Text("发现 \(current.opportunityCount) 项省钱机会 · 每月预计少花 ¥\(current.estimatedMonthlySaving)")
                .font(.headline)
                .foregroundStyle(AppTheme.primaryText)
            if !current.summary.isEmpty {
                Text(current.summary)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !current.tips.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(current.tips.enumerated()), id: \.offset) { _, tip in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "leaf.fill")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.incomeGreen)
                                .padding(.top, 2)
                            Text(tip)
                                .font(.caption)
                                .foregroundStyle(AppTheme.primaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Text("由 AI 根据\(digest.source) \(digest.transactionCount) 笔支出计算，参考预估，实际效果因人而异。")
                .font(.caption2)
                .foregroundStyle(AppTheme.secondaryText)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.incomeGreen.opacity(0.10), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(AppTheme.incomeGreen.opacity(0.35), lineWidth: 1)
        )
    }

    /// 开启 AI 但还没有生成方案时的绿色占位卡。
    private var latestPlanPendingCard: some View {
        HStack(spacing: 8) {
            if planBusy {
                ProgressView().controlSize(.small)
                Text("AI 正在生成最新跟进方案…")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.primaryText)
            } else {
                Circle().fill(AppTheme.incomeGreen).frame(width: 8, height: 8)
                Text("还没有最新跟进方案")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.primaryText)
            }
            Spacer()
            if !planBusy {
                Button("生成") { generatePlan() }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.incomeGreen)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.incomeGreen.opacity(0.10), in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                .stroke(AppTheme.incomeGreen.opacity(0.35), lineWidth: 1)
        )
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
            .disabled(planBusy)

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
    /// active=true 为「正在跟进」卡：带绿色跟进中标记，右上角按钮为「关闭」；否则是推荐卡，按钮为「开启」。
    @ViewBuilder
    private func followUpPlanCard(_ item: FollowUpPlanItem, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                planIcon(item.icon)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.title)
                            .font(.headline)
                            .foregroundStyle(AppTheme.primaryText)
                        if active {
                            Text("跟进中")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(AppTheme.incomeGreen)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(AppTheme.incomeGreen.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(item.subtitle)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                Spacer()
                Button(active ? "关闭" : "开启") { togglePlan(item, toActive: !active) }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(active ? AppTheme.incomeGreen.opacity(0.12) : AppTheme.energyBlueSoft, in: Capsule())
                    .foregroundStyle(active ? AppTheme.incomeGreen : AppTheme.energyBlue)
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
                chat.submit(item.prompt, context: context)
            } label: {
                Text(item.prompt)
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

    private func reload() async {
        digest = await AIAdvisorService.loadDigest(context: context)
        if AIAdvisorConfiguration.load().canCall {
            generatePlan()
        }
    }

    private func generatePlan() {
        guard !planBusy else { return }
        planBusy = true
        planError = nil
        let config = AIAdvisorConfiguration.load()
        let currentDigest = digest
        Task {
            do {
                let generated = try await AIAdvisorService.generatePlan(digest: currentDigest, config: config)
                await MainActor.run {
                    plan = generated
                    planBusy = false
                }
            } catch {
                await MainActor.run {
                    planError = error.localizedDescription
                    planBusy = false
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
}

/// ScrollView 里没有原生 swipeActions，这里用拖拽手势给自定义方案卡片做左滑删除。
private struct SwipeToDeleteCard<Content: View>: View {
    let onDelete: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var offset: CGFloat = 0
    @State private var opened = false
    private let revealWidth: CGFloat = 76

    var body: some View {
        ZStack(alignment: .trailing) {
            // 删除按钮垫底（未展开时不接收点击）。
            Button(role: .destructive, action: onDelete) {
                VStack(spacing: 4) {
                    Image(systemName: "trash")
                        .font(.subheadline.weight(.semibold))
                    Text("删除")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white)
                .frame(width: revealWidth - 8)
                .frame(maxHeight: .infinity)
                .background(Color(red: 0.90, green: 0.26, blue: 0.24), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            .opacity(offset < -4 ? 1 : 0)
            .allowsHitTesting(offset < -4)

            content()
                .offset(x: offset)
                .contentShape(RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
                // 高优先级：卡片里的按钮不抢手势，横向左滑才会识别为删除手势；
                // 竖向滑动不改状态，交还页面滚动。
                .highPriorityGesture(
                    DragGesture(minimumDistance: 16)
                        .onChanged { value in
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            let base: CGFloat = opened ? -revealWidth : 0
                            offset = min(0, max(-revealWidth, base + value.translation.width))
                        }
                        .onEnded { value in
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            let shouldOpen = offset < -revealWidth / 2
                            opened = shouldOpen
                            withAnimation(.snappy(duration: 0.22)) { offset = shouldOpen ? -revealWidth : 0 }
                        }
                )
                // 展开后内容层不接收点击，避免滑动位移后命中区错位把「删除」拦走。
                .allowsHitTesting(!opened)

            // 展开时的覆盖层：左侧透明区点按收起，右侧露出删除按钮。
            if opened {
                HStack(spacing: 0) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { close() }
                        .gesture(
                            DragGesture(minimumDistance: 12)
                                .onEnded { value in
                                    if value.translation.width > 24 { close() }
                                }
                        )
                    Color.clear.frame(width: revealWidth)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func close() {
        opened = false
        withAnimation(.snappy(duration: 0.22)) { offset = 0 }
    }
}
