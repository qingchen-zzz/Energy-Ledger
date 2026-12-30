import SwiftUI

struct NASSyncSettingsView: View {
    @AppStorage(AppConfiguration.DefaultsKey.nasSyncEnabled) private var isEnabled = false
    @AppStorage(AppConfiguration.DefaultsKey.nasSyncEndpoint) private var endpoint = ""
    @AppStorage(AppConfiguration.DefaultsKey.nasSyncUsername) private var username = ""
    @State private var password = ""
    @State private var message: String?
    @State private var pendingCount = 0
    @State private var syncing = false

    var body: some View {
        List {
            Section("开关") {
                Toggle("每日合并账单到 NAS", isOn: Binding(
                    get: { isEnabled },
                    set: { newValue in
                        if newValue && !currentConfiguration().canSync {
                            message = "请先填写 WebDAV 目录、账号与密码并保存，再开启同步。"
                            return
                        }
                        isEnabled = newValue
                        message = nil
                        if newValue {
                            NASSyncService.scheduleDailyBackgroundTask()
                            NASSyncService.syncPendingDaily()
                        }
                    }
                ))
                Text("默认关闭。开启后每天定时把新增的多笔账单按日期合并上传到你的飞牛 NAS，也会在打开 App 时补发；不上传截图与 OCR 原文，发送失败会在本机排队重试。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section("WebDAV 配置") {
                TextField("http://192.168.31.127:5005/共享目录/energy-ledger/", text: $endpoint)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("账号", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("密码", text: $password)
                Button("保存配置") { save() }
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
                Text("局域网可用 HTTP（仅放行本机私有网段），公网请使用 HTTPS；密码保存在本机钥匙串，不包含在 .energybackup 备份中。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section("待发队列与账本") {
                Text("当前待发 \(pendingCount) 笔，最多保留 500 笔；按交易 ID 去重。NAS 上按日期生成 YYYY-MM-DD.json，并累计写入 energy-ledger.csv（含金额、具体时间、消费类别与商户）。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
                Button(syncing ? "同步中…" : "立即同步") {
                    syncing = true
                    NASSyncService.syncPendingDaily { _ in
                        DispatchQueue.main.async {
                            syncing = false
                            refresh()
                            message = "同步已完成（失败会保留在队列中重试）。"
                        }
                    }
                }
                .disabled(!currentConfiguration().canSync || syncing)
                Button("清空待发队列", role: .destructive) {
                    NASSyncService.clearQueue()
                    refresh()
                }
            }
        }
        .navigationTitle("NAS 同步")
        .onAppear {
            password = SecurityService.nasSyncPassword ?? ""
            refresh()
        }
    }

    private func currentConfiguration() -> NASSyncConfiguration {
        NASSyncConfiguration(isEnabled: isEnabled, endpoint: endpoint, username: username, password: password)
    }

    private func save() {
        let config = currentConfiguration()
        guard config.normalizedDirectoryURL != nil else {
            message = "请填写有效的 WebDAV 目录地址（局域网 HTTP 或 HTTPS）。"
            return
        }
        guard !config.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "请填写账号。"
            return
        }
        guard !config.password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "请填写密码。"
            return
        }
        config.save()
        message = "已保存。"
        NASSyncService.scheduleDailyBackgroundTask()
        if config.isEnabled { NASSyncService.syncPendingDaily() }
        refresh()
    }

    private func refresh() {
        pendingCount = NASSyncService.pendingCount()
    }
}
