import SwiftUI

struct NASSyncSettingsView: View {
    @AppStorage(AppConfiguration.DefaultsKey.nasSyncEnabled) private var isEnabled = false
    @AppStorage(AppConfiguration.DefaultsKey.nasSyncEndpoint) private var endpoint = ""
    @State private var token = ""
    @State private var message: String?
    @State private var pendingCount = 0

    var body: some View {
        List {
            Section("开关") {
                Toggle("同步新增账单到 NAS", isOn: Binding(
                    get: { isEnabled },
                    set: { newValue in
                        if newValue && !currentConfiguration().canSync {
                            message = "请先填写 HTTPS 地址与访问令牌并保存，再开启同步。"
                            return
                        }
                        isEnabled = newValue
                        message = nil
                        if newValue { NASSyncService.flush() }
                    }
                ))
                Text("默认关闭。仅在开启后，新增正式账单才会于本地入库成功后异步 POST 到你的 NAS；不上传截图与 OCR 原文，发送失败会在本机排队重试。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section("接收端配置") {
                TextField("https://nas.example.ts.net/ledger", text: $endpoint)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("Bearer Token", text: $token)
                Button("保存配置") { save() }
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                Text("仅支持 HTTPS（建议 Tailscale Serve 等组网）；令牌保存在本机钥匙串，不包含在 .energybackup 备份中。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section("待发队列") {
                Text("当前待发 \(pendingCount) 笔，最多保留 500 笔；按交易 ID 去重，接收端可据此做幂等。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                Button("立即重试发送") {
                    NASSyncService.flush()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { refresh() }
                }
                .disabled(!currentConfiguration().canSync)
                Button("清空待发队列", role: .destructive) {
                    NASSyncService.clearQueue()
                    refresh()
                }
            }
        }
        .navigationTitle("NAS 同步")
        .onAppear {
            token = SecurityService.nasSyncToken ?? ""
            refresh()
        }
    }

    private func currentConfiguration() -> NASSyncConfiguration {
        NASSyncConfiguration(isEnabled: isEnabled, endpoint: endpoint, token: token)
    }

    private func save() {
        let config = currentConfiguration()
        guard config.validatedEndpoint != nil else {
            message = "地址必须是有效的 HTTPS URL。"
            return
        }
        guard !config.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "请填写访问令牌。"
            return
        }
        config.save()
        message = "已保存。"
        if config.isEnabled { NASSyncService.flush() }
        refresh()
    }

    private func refresh() {
        pendingCount = NASSyncService.pendingCount()
    }
}
