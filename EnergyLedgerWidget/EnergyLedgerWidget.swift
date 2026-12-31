import WidgetKit
import SwiftUI
import ActivityKit

@main
struct EnergyLedgerWidget: WidgetBundle {
    var body: some Widget {
        BackTapLiveActivityWidget()
    }
}

/// 背面轻点记账的系统灵动岛 / 锁屏实时活动。
/// 样式参照主流自动记账 App：
/// - 紧凑态：左侧 App 图标 + 右侧圆环进度；
/// - 展开态：女仆形象与大号结果文案并排贴紧（整块放在底部区域，避免系统按传感器开孔把文字推到最右边），
///   下方为「关闭 / 修改」胶囊按钮；
/// - 识别失败 / 重复账单 / 未识别：形象换成震惊表情（IslandMascotOops）；
/// - 锁屏：同款深色卡片。
struct BackTapLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BackTapActivityAttributes.self) { context in
            BackTapLockScreenCard(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let tint = IslandStyle.ringTint(for: state.phase)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 8) {
                            Image(IslandStyle.mascotName(for: state.phase))
                                .resizable()
                                .scaledToFit()
                                .frame(width: 58, height: 58)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(state.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(IslandStyle.secondaryText(for: state))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        IslandActionButtons()
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 8)
                }
            } compactLeading: {
                IslandIcon()
            } compactTrailing: {
                IslandRing(progress: state.progress, tint: tint)
            } minimal: {
                IslandRing(progress: state.progress, tint: tint)
            }
            // 点灵动岛/锁屏卡片只打开 App 首页查看账单，不再带 backtap 参数，
            // 否则会被当成一次没有截图的双击记账，误报「未收到截图」。
            .widgetURL(URL(string: "energyledger://open"))
            .keylineTint(IslandStyle.accent)
        }
    }
}

enum IslandStyle {
    static let accent = Color(red: 0.20, green: 0.72, blue: 0.98)

    static func ringTint(for phase: String) -> Color {
        switch phase {
        case "saved": return Color(red: 0.30, green: 0.85, blue: 0.56)
        case "review": return Color(red: 1.0, green: 0.72, blue: 0.30)
        case "duplicate", "ignored", "failed": return Color.white.opacity(0.45)
        default: return accent
        }
    }

    /// 失败 / 重复 / 未识别时使用震惊表情，其余状态使用抱金币的女仆形象。
    static func mascotName(for phase: String) -> String {
        switch phase {
        case "duplicate", "ignored", "failed": return "IslandMascotOops"
        default: return "IslandMascot"
        }
    }

    /// 次行文案：识别成功时「消费类型 · 时间」，其余状态只有时间戳。
    static func secondaryText(for state: BackTapActivityAttributes.ContentState) -> String {
        let category = state.categoryText.trimmingCharacters(in: .whitespacesAndNewlines)
        if category.isEmpty { return state.subtitle }
        return "\(category) · \(state.subtitle)"
    }
}

/// 紧凑态左侧：App 图标（Q 版女仆抱金币）。
private struct IslandIcon: View {
    var body: some View {
        Image("IslandAppIcon")
            .resizable()
            .scaledToFill()
            .frame(width: 24, height: 24)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// 紧凑态右侧 / 最小态：圆环进度。
private struct IslandRing: View {
    let progress: Double
    let tint: Color

    private var clamped: Double {
        min(max(progress, 0), 1)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.22), lineWidth: 3)
            if clamped > 0.01 {
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: 20, height: 20)
        .padding(3)
        .accessibilityLabel("进度 \(Int(clamped * 100))%")
    }
}

/// 展开态 / 锁屏底部：关闭（灰）与修改（蓝）两个胶囊按钮。
private struct IslandActionButtons: View {
    var body: some View {
        HStack(spacing: 10) {
            Button(intent: DismissBackTapActivityIntent()) {
                Text("关闭")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Color.white.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)

            Button(intent: EditBackTapActivityIntent()) {
                Text("修改")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(IslandStyle.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

/// 锁屏 / 不支持灵动岛机型上的横幅卡片。
private struct BackTapLockScreenCard: View {
    let state: BackTapActivityAttributes.ContentState

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(IslandStyle.mascotName(for: state.phase))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(IslandStyle.secondaryText(for: state))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                IslandRing(progress: state.progress, tint: IslandStyle.ringTint(for: state.phase))
            }
            IslandActionButtons()
        }
        .padding(16)
    }
}
