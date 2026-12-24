import ActivityKit
import SwiftUI
import WidgetKit

@available(iOSApplicationExtension 16.1, *)
struct ListeningLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(context.attributes.title, systemImage: symbol(context)).font(.headline).lineLimit(1)
                    Spacer()
                    if #available(iOSApplicationExtension 17, *) { controls(context) }
                }
                Text(context.state.chapter).font(.subheadline).lineLimit(1)
                progress(context.state)
            }
            .padding().widgetURL(context.attributes.url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: symbol(context)).foregroundStyle(.orange) }
                DynamicIslandExpandedRegion(.center) { Text(context.attributes.title).font(.headline).lineLimit(1) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 5) {
                        Text(context.state.chapter).font(.caption).lineLimit(1)
                        progress(context.state)
                        if #available(iOSApplicationExtension 17, *) { controls(context) }
                        else if let url = context.attributes.url { Link("打开播放器", destination: url) }
                    }
                }
            } compactLeading: { Image(systemName: symbol(context)).foregroundStyle(.orange) }
              compactTrailing: { Image(systemName: context.state.playing ? "waveform" : "pause.fill") }
              minimal: { Image(systemName: context.state.playing ? symbol(context) : "pause.fill") }
            .widgetURL(context.attributes.url)
        }
    }

    private func symbol(_ context: ActivityViewContext<ListeningAttributes>) -> String {
        context.attributes.medium == .audiobook ? "headphones" : "speaker.wave.2.fill"
    }

    @ViewBuilder private func progress(_ state: ListeningAttributes.ContentState) -> some View {
        if let interval = state.timerInterval {
            ProgressView(timerInterval: interval, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                .tint(.orange).accessibilityLabel("章节进度")
        } else {
            ProgressView(value: state.elapsed, total: max(1, state.duration)).tint(.orange).accessibilityLabel("章节进度")
        }
    }

    @available(iOSApplicationExtension 17, *)
    private func controls(_ context: ActivityViewContext<ListeningAttributes>) -> some View {
        let audio = context.attributes.medium == .audiobook
        return HStack(spacing: 12) {
            button(.previous, "backward.end.fill", audio ? "上一章" : "上一段", context)
            button(context.state.playing ? .pause : .play, context.state.playing ? "pause.fill" : "play.fill",
                   context.state.playing ? "暂停" : "播放", context)
            button(.next, "forward.end.fill", audio ? "下一章" : "下一段", context)
        }
        .buttonStyle(.plain)
    }

    @available(iOSApplicationExtension 17, *)
    private func button(_ action: ListeningAction, _ icon: String, _ label: LocalizedStringKey,
                        _ context: ActivityViewContext<ListeningAttributes>) -> some View {
        Button(intent: ListeningControlIntent(action, sessionID: context.attributes.sessionID)) {
            Image(systemName: icon).frame(minWidth: 44, minHeight: 44)
        }.accessibilityLabel(Text(label))
    }
}
