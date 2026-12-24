import SwiftUI
import WidgetKit

@main
struct ReadingWidgets: WidgetBundle {
    var body: some Widget {
        ContinueReadingWidget()
        if #available(iOSApplicationExtension 16.1, *) { ListeningLiveActivity() }
    }
}

struct ReadingEntry: TimelineEntry {
    let date: Date
    let book: ReadingWidgetSnapshot?

    static let preview = ReadingEntry(date: Date(), book: .init(
        book: .init(library: .local, bookID: "preview"), title: "桃花源记", chapter: "桃花源记",
        percent: 42, coverKey: "", thumbnail: nil
    ))
}

private struct ReadingProvider: TimelineProvider {
    func placeholder(in context: Context) -> ReadingEntry { .preview }
    func getSnapshot(in context: Context, completion: @escaping (ReadingEntry) -> Void) {
        completion(context.isPreview ? .preview : latest())
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ReadingEntry>) -> Void) {
        completion(Timeline(entries: [latest()], policy: .after(Date().addingTimeInterval(3600))))
    }
    private func latest() -> ReadingEntry {
        ReadingEntry(date: Date(), book: ReadingWidgetSnapshot.fileURL.flatMap { try? ReadingWidgetSnapshot.read(from: $0) })
    }
}

struct ContinueReadingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.mantou.mtsk.continue-reading", provider: ReadingProvider()) { entry in
            ReadingCard(entry: entry)
        }
        .configurationDisplayName("继续阅读")
        .description("从上次停下的章节继续读。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct ReadingCard: View {
    @Environment(\.widgetFamily) private var family
    let entry: ReadingEntry

    var body: some View {
        Group {
            if #available(iOSApplicationExtension 17, *) {
                content.containerBackground(for: .widget) { Color(uiColor: .secondarySystemGroupedBackground) }
            } else {
                content.padding().background(Color(uiColor: .secondarySystemGroupedBackground))
            }
        }
        .widgetURL(entry.book?.book.url ?? URL(string: "mtsk://bookshelf"))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("继续阅读", systemImage: "book").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if let book = entry.book {
                HStack(alignment: .center, spacing: 10) {
                    cover(book).frame(width: family == .systemMedium ? 58 : 31, height: family == .systemMedium ? 78 : 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.title).font(.headline).lineLimit(2)
                        if family == .systemMedium { Text(book.chapter).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                    }
                }
                if family == .systemSmall { Text(book.chapter).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if let percent = book.percent {
                    HStack {
                        ProgressView(value: Double(percent), total: 100).tint(.orange)
                        Text("\(percent)%").font(.caption2.monospacedDigit())
                    }
                }
            } else {
                Spacer(minLength: 0)
                Text("还没有阅读记录").font(.headline)
                Text("打开书架，选一本书开始读。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func cover(_ book: ReadingWidgetSnapshot) -> some View {
        GeometryReader { proxy in
            ZStack {
                Color.orange.opacity(0.13)
                if let data = book.thumbnail, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "book.closed.fill").foregroundStyle(.orange)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .accessibilityHidden(true)
    }
}
