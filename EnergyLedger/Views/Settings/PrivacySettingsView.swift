import SwiftUI
import SwiftData

struct PrivacySettingsView: View {
    @ObservedObject var settings: SettingsViewModel
    @State private var showDeleteConfirm = false

    var body: some View {
        List {
            Section("应用锁") {
                Toggle("Face ID / 设备密码解锁", isOn: Binding(
                    get: { SecurityService.isAppLockEnabled },
                    set: { SecurityService.setAppLockEnabled($0) }
                ))
                Text("进入后台或重新启动后需要验证；验证凭据与加密密钥仅存于本机钥匙串。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section("本地数据保护") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("本地优先架构")
                        .font(.subheadline.weight(.medium))
                    Text("OCR 与分类完全在本机进行，默认不联网、不上传截图；成功入账后不保留原始截图；待处理截图以 AES-256-GCM 加密保存。仅当你在设置中手动开启「NAS 同步」后，新增账单才会每天定时合并为结构化摘要（金额、具体时间、类别、商户等），通过 WebDAV 上传到你的 NAS（支持 FN Connect 远程），不上传截图与 OCR 原文；密码存于本机钥匙串。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                    Text("AI 省钱跟进默认关闭。仅当你自行填写 OpenAI 兼容接口并开启后，App 才会把两类数据发送给你指定的 AI 服务：① 近 30 天支出的聚合统计（总额、类别分布、日均、预算）；② 你每次提问时附带的最近 120 笔账单明细（日期、金额、商户、分类、备注），用于让 AI 归纳账单并代你新增/修改/删除账单。不会发送截图、OCR 原文或图片；API Key 仅存于本机钥匙串。")
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }

            Section("数据备份") {
                NavigationLink {
                    BackupRestoreView(settings: settings)
                } label: {
                    Label("备份与恢复", systemImage: "externaldrive.badge.timemachine")
                }
                Text("当前共 \(settings.transactionCount) 笔账单。卸载应用前请先将完整备份保存到「文件」App 或 iCloud Drive。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }

            Section {
                Button("删除全部本地数据", role: .destructive) {
                    showDeleteConfirm = true
                }
            }
        }
        .navigationTitle("隐私与安全")
        .alert("确认删除全部账单？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                settings.deleteAllData()
            }
        } message: {
            Text("将清空全部账单、待处理队列与预算，且不可恢复。建议先导出备份。")
        }
    }
}
