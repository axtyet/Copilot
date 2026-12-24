import SwiftUI

struct AudioBookSourceTranscriptSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: AudioBookPlayerViewModel
    let source: LegadoBookSource
    let service: LegadoAccessActionService

    @State private var lines: [AudioBookTranscript.Line] = []
    @State private var isLoading = true
    @State private var failedLoading = false

    private var activeLine: Int? {
        lines.lastIndex { line in
            guard let time = line.time else { return false }
            return time <= viewModel.currentTime
        }
    }

    var body: some View {
        let highlighted = activeLine
        CompatibleNavigationRoot {
            Group {
                if isLoading {
                    ProgressView("正在加载文稿")
                } else if lines.isEmpty {
                    Text(failedLoading ? String(localized: "无法加载文稿") : String(localized: "暂无文稿"))
                        .foregroundStyle(.secondary)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: AppSpacing.compact) {
                                ForEach(lines.indices, id: \.self) { index in
                                    Text(lines[index].text)
                                        .appChromeFont(size: 17, weight: index == highlighted ? .semibold : .regular)
                                        .foregroundStyle(index == highlighted ? Color.primary : Color.secondary)
                                        .id(index)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(AppSpacing.large)
                        }
                        .onAppear {
                            if let highlighted { proxy.scrollTo(highlighted, anchor: .center) }
                        }
                        .onChangeCompat(of: highlighted) { index in
                            if let index { proxy.scrollTo(index, anchor: .center) }
                        }
                    }
                }
            }
            .navigationTitle("文稿")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task(id: viewModel.currentChapter.id) { await load() }
        }
    }

    private func load() async {
        let chapter = viewModel.currentChapter
        let book = viewModel.sourceActionBookContext
        let service = service
        let source = source
        isLoading = true
        failedLoading = false
        lines = []
        let task = Task.detached(priority: .utility) {
            try await service.supplementalChapterContent(
                source: source, book: book,
                chapter: ["url": chapter.url, "title": chapter.title, "index": String(chapter.index)]
            )
        }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled, chapter.id == viewModel.currentChapter.id else { return }
        isLoading = false
        switch result {
        case .success(let text): lines = AudioBookTranscript.parse(text ?? "")
        case .failure: failedLoading = true
        }
    }
}

enum AudioBookTranscript {
    struct Line: Equatable {
        let time: TimeInterval?
        let text: String
    }

    static func parse(_ text: String) -> [Line] {
        let rawOffset = text.split(whereSeparator: \.isNewline).first {
            $0.hasPrefix("[offset:") && $0.hasSuffix("]")
        }.flatMap { Double($0.dropFirst(8).dropLast()) } ?? 0
        let offset = rawOffset.isFinite ? rawOffset / 1000 : 0
        var timed: [Line] = []
        var plain: [Line] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var content = raw[...]
            var times: [TimeInterval] = []
            while content.first == "[", let end = content.firstIndex(of: "]") {
                let stamp = content[content.index(after: content.startIndex)..<end]
                let parts = stamp.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, let minutes = Double(parts[0]),
                      let seconds = Double(parts[1].replacingOccurrences(of: ",", with: ".")),
                      minutes.isFinite, seconds.isFinite, minutes >= 0, (0..<60).contains(seconds) else { break }
                let time = minutes * 60 + seconds + offset
                if time.isFinite { times.append(max(0, time)) }
                content = content[content.index(after: end)...]
            }
            let line = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if times.isEmpty {
                if !(line.hasPrefix("[") && line.hasSuffix("]") && line.contains(":")) {
                    plain.append(Line(time: nil, text: line))
                }
            } else {
                timed.append(contentsOf: times.map { Line(time: $0, text: line) })
            }
        }
        return timed.isEmpty ? plain : timed.sorted { ($0.time ?? 0) < ($1.time ?? 0) } + plain
    }
}
