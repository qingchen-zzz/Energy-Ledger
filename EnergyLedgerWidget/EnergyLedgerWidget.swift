import WidgetKit
import SwiftUI
import ActivityKit

@main
struct EnergyLedgerWidget: WidgetBundle {
    var body: some Widget {
        BackTapLiveActivityWidget()
    }
}

/// 背面轻点记账的灵动岛 / 锁屏实时活动界面。
struct BackTapLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BackTapActivityAttributes.self) { context in
            let state = context.state
            return VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: state.phase == "saved" ? "checkmark.circle.fill" : "hand.tap.fill")
                        .foregroundStyle(state.phase == "saved" ? .green : .cyan)
                    Text(context.attributes.trigger)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Text(state.amountText)
                        .font(.system(.caption, design: .rounded).weight(.bold))
                        .foregroundStyle(.white)
                }
                Text(state.detail)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }
            .padding(16)
            .activityBackgroundTint(Color.black.opacity(0.78))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        Image(systemName: state.phase == "saved" ? "checkmark.circle.fill" : "hand.tap.fill")
                            .foregroundStyle(state.phase == "saved" ? .green : .cyan)
                        Text("Energy 记账")
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.leading, 10)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(state.amountText)
                        .font(.system(.caption, design: .rounded).weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.trailing, 10)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.attributes.trigger)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.65))
                        Text(state.detail)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                }
            } compactLeading: {
                Image(systemName: state.phase == "saved" ? "checkmark.circle.fill" : "hand.tap.fill")
                    .foregroundStyle(state.phase == "saved" ? .green : .cyan)
            } compactTrailing: {
                Text(state.amountText)
                    .font(.system(.caption2, design: .rounded).weight(.bold))
                    .foregroundStyle(.white)
            } minimal: {
                Image(systemName: state.phase == "saved" ? "checkmark.circle.fill" : "hand.tap.fill")
                    .foregroundStyle(state.phase == "saved" ? .green : .cyan)
            }
        }
    }
}
