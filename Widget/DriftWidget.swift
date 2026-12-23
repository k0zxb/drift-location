import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DriftWidgets: WidgetBundle {
    var body: some Widget { DriftLiveActivity() }
}

struct DriftLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DriftActivityAttributes.self) { context in
            LockScreenCard(state: context.state, isStale: context.isStale)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { icon(context.state).font(.title2).padding(.leading, 4) }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.title).font(.headline).lineLimit(1)
                        DriftActivityStyle.detail(context.state, isStale: context.isStale)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        if context.state.progress != nil { DriftActivityStyle.bar(context.state) }
                        DriftActivityButtons(state: context.state)
                    }
                }
            } compactLeading: {
                icon(context.state)
            } compactTrailing: {
                trailing(context.state)
            } minimal: {
                icon(context.state)
            }
            .keylineTint(context.state.accent.color)
        }
    }

    private func icon(_ state: DriftActivityAttributes.ContentState) -> some View {
        Image(systemName: state.icon).foregroundStyle(state.accent.lightened(to: 0.3).color)
    }

    @ViewBuilder
    private func trailing(_ state: DriftActivityAttributes.ContentState) -> some View {
        switch state.phase {
        case .paused: Image(systemName: "pause.fill")
        case .waiting: Image(systemName: "clock")
        case .arrived: Image(systemName: "checkmark")
        case .reconnecting: Image(systemName: "wifi.exclamationmark")
        case .holding: Image(systemName: "location.fill")
        case .moving: Text("\(Int(((state.progress ?? 0) * 100).rounded()))%").monospacedDigit()
        }
    }
}
