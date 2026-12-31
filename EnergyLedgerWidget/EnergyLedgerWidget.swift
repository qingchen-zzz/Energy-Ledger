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
/// - 展开态：左侧 Q 版女仆店员形象 + 右侧结果文案与时间戳 + 底部「关闭 / 修改」胶囊按钮；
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
                DynamicIslandExpandedRegion(.leading) {
                    Image("IslandMascot")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 68, height: 68)
                        .padding(.leading, 6)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(state.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(state.subtitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 2)
                    .padding(.trailing, 8)
                    .padding(.vertical, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandActionButtons()
                        .padding(.horizontal, 6)
                        .padding(.top, 8)
                        .padding(.bottom, 2)
                }
            } compactLeading: {
                IslandIcon()
            } compactTrailing: {
                IslandRing(progress: state.progress, tint: tint)
            } minimal: {
                IslandRing(progress: state.progress, tint: tint)
            }
            .widgetURL(URL(string: "energyledger://backtap?count=2"))
            .keylineTint(IslandStyle.accent)
        }
    }
}

enum IslandStyle {
    static let accent = Color(red: 0.20, green: 0.72, blue: 0.98)

    static func ringTint(for phase: String) -> Color {
        switch phase {
        case "saved": return Color(red: 0.30, green: 0.85, blue: 0.56)
        case "ignored", "failed": return Color.white.opacity(0.45)
        default: return accent
        }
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
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(Color.white.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)

            Button(intent: EditBackTapActivityIntent()) {
                Text("修改")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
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
                Image("IslandMascot")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(state.subtitle)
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
