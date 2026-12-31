import SwiftUI

struct AIAdvisorSettingsView: View {
    @AppStorage(AppConfiguration.DefaultsKey.aiAdvisorEnabled) private var isEnabled = false
    @AppStorage(AppConfiguration.DefaultsKey.aiAdvisorBaseURL) private var baseURL = ""
    @AppStorage(AppConfiguration.DefaultsKey.aiAdvisorModel) private var model = ""
    @State private var apiKey = ""
    @State private var message: String?
    @State private var testing = false

    var body: some View {
        List {
            Section("开关") {
                Toggle("启用 AI 省钱跟进", isOn: Binding(
                    get: { isEnabled },
                    set: { newValue in
                        if newValue && !currentConfiguration().isConfigured {
                            message = "请先填写接口地址、模型与 API Key 并保存，再开启。"
                            return
                        }
                        isEnabled = newValue
                        message = nil
                    }
                ))
                Text("默认关闭。开启后，「帮你跟进」页面会把你提问时的两类数据发送给你配置的 OpenAI 兼容 AI 接口：① 近 30 天支出聚合统计（总额、类别分布、日均、预算）；② 最近 120 笔账单明细（日期、金额、商户、分类、备注），用于让 AI 归纳账单并代你新增/修改/删除。不会发送任何截图、OCR 原文或图片；API Key 仅存本机钥匙串。使用 DeepSeek 等第三方服务时，上述明细会离开本机并由对方按其隐私政策处理。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section("OpenAI 兼容接口") {
                TextField("Base URL（如 https://api.deepseek.com/v1）", text: $baseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("模型名（如 deepseek-chat）", text: $model)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("API Key（本机钥匙串保存）", text: $apiKey)
                Button("保存配置") { save() }
                Button(testing ? "测试连接中…" : "测试连接") { testConnection() }
                    .disabled(testing || !currentConfiguration().isConfigured)
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }

            Section("常用配置示例") {
                VStack(alignment: .leading, spacing: 8) {
                    exampleLine("DeepSeek", url: "https://api.deepseek.com/v1", model: "deepseek-chat")
                    exampleLine("OpenAI", url: "https://api.openai.com/v1", model: "gpt-4o-mini")
                    exampleLine("NAS 本机 Ollama", url: "http://192.168.31.127:11434/v1", model: "qwen2.5:7b")
                }
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryText)
                Text("公网请使用 HTTPS；HTTP 仅允许 localhost、.local 与私有网段。API Key 仅存于本机钥匙串，不包含在 .energybackup 备份中。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                Text("用第三方中转或聚合平台时，请以对方给你的 Base URL 与模型名原样填写（模型名必须与账号实际可用的模型一致）；填好后点「测试连接」，显示“连接成功”即已生效。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section("数据来源") {
                Text("优先从 NAS 的 energy-ledger.csv 读取账单（沿用「NAS 同步」中的 WebDAV 地址与账号）；NAS 未开启或读取失败时，自动改用本机账单。发送给 AI 的只有聚合统计，API 费用由你与服务方直接结算。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }
        }
        .navigationTitle("AI 省钱跟进")
        .onAppear {
            apiKey = SecurityService.aiAdvisorAPIKey ?? ""
        }
    }

    private func currentConfiguration() -> AIAdvisorConfiguration {
        AIAdvisorConfiguration(isEnabled: isEnabled, baseURL: baseURL, model: model, apiKey: apiKey)
    }

    private func save() {
        let config = currentConfiguration()
        guard config.chatCompletionsURL != nil else {
            message = "请填写有效的接口地址（https，或本机/私有网段的 http，通常以 /v1 结尾）。"
            return
        }
        guard !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "请填写模型名。"
            return
        }
        guard !config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "请填写 API Key（本地模型如 Ollama 无密钥时可填任意占位值）。"
            return
        }
        config.save()
        message = "已保存。"
    }

    private func testConnection() {
        var config = currentConfiguration()
        guard config.isConfigured else {
            message = "请先填写接口地址、模型与 API Key。"
            return
        }
        // 测试连接不要求先打开启用开关；服务层按 canCall（含 isEnabled）校验，这里临时置为已启用。
        config.isEnabled = true
        testing = true
        message = nil
        let digest = SpendingDigest(
            source: "连接测试",
            periodTitle: "近 30 天",
            totalExpense: 0,
            transactionCount: 0,
            dailyAverage: 0,
            monthlyBudget: 0,
            categoryTotals: [],
            peakTimeText: nil
        )
        Task {
            do {
                _ = try await AIAdvisorService.ask("请只回复「连接成功」四个字。", digest: digest, config: config)
                await MainActor.run {
                    testing = false
                    message = "连接成功，接口与密钥可用。"
                }
            } catch {
                await MainActor.run {
                    testing = false
                    message = error.localizedDescription
                }
            }
        }
    }

    private func exampleLine(_ name: String, url: String, model: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(name + "：")
                .fontWeight(.semibold)
            VStack(alignment: .leading, spacing: 2) {
                Text(url)
                Text(model)
            }
            Spacer()
            Button("填入") {
                baseURL = url
                self.model = model
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppTheme.energyBlue)
        }
    }
}
