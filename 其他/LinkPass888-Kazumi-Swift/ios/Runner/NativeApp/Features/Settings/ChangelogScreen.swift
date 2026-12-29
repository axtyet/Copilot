import SwiftUI

struct ChangelogScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    @State private var state: LoadState = .loading

    private enum LoadState: Equatable {
        case loading
        case loaded([ChangelogSection])
        case failed(String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch state {
                case .loading:
                    HStack {
                        Spacer()
                        ProgressView("正在获取更新日志…")
                        Spacer()
                    }
                    .padding(.top, 40)
                case .failed(let message):
                    failureState(message)
                case .loaded(let sections):
                    ForEach(sections) { section in
                        sectionView(section)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .navigationTitle("更新日志")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard case .loading = state else { return }
            await load()
        }
        .refreshable { await load() }
    }

    // MARK: - 加载

    private func load() async {
        do {
            let text = try await ChangelogLoader.fetch()
            let sections = ChangelogParser.parse(text)
            guard !sections.isEmpty else {
                state = .failed(String(localized: "仓库里的更新日志是空的。"))
                return
            }
            state = .loaded(sections)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: - 排版

    private func sectionView(_ section: ChangelogSection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let version = section.version {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(version)
                        .font(.headline)
                    if let date = section.date {
                        Text(date)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(section.groups) { group in
                VStack(alignment: .leading, spacing: 6) {
                    if let title = group.title {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(group.bullets) { bullet in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Circle()
                                .fill(KazumiPalette.secondaryText(for: colorScheme).opacity(0.55))
                                .frame(width: 4, height: 4)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1 }
                                .accessibilityHidden(true)
                            Text(bullet.text)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(KazumiPalette.groupedRow(for: colorScheme))
        )
    }

    private func failureState(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("没能取到更新日志")
                .font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("在浏览器打开") {
                openURL(KazumiAppInfo.releasesURL)
            }
            .buttonStyle(.bordered)
        }
        .padding(.top, 24)
    }
}

// MARK: - 数据

struct ChangelogSection: Identifiable, Equatable {
    var id: String { version ?? title ?? UUID().uuidString }
    var version: String?
    var title: String?
    var date: String?
    var groups: [ChangelogGroup] = []
}

struct ChangelogGroup: Identifiable, Equatable {
    var id: String { "\(title ?? "")#\(bullets.first?.id.uuidString ?? "")" }
    var title: String?
    var bullets: [ChangelogBullet] = []
}

struct ChangelogBullet: Identifiable, Equatable {
    let id = UUID()
    var text: String
}

enum ChangelogLoader {
    static let url = URL(
        string: "https://raw.githubusercontent.com/LinkPass888/Kazumi-Swift/main/CHANGELOG.md"
    )!

    static func fetch() async throws -> String {
        let resolvedURL = URL(string: RulesRepoClient.mirrored(url.absoluteString)) ?? url
        var request = URLRequest(url: resolvedURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        request.setValue("text/plain", forHTTPHeaderField: "Accept")
        let (data, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ChangelogError.badStatus(http.statusCode)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ChangelogError.notUTF8
        }
        return text
    }

    enum ChangelogError: LocalizedError {
        case badStatus(Int)
        case notUTF8

        var errorDescription: String? {
            switch self {
            case .badStatus(let code):
                String(localized: "服务器返回 \(String(describing: code))。")
            case .notUTF8:
                String(localized: "文件不是 UTF-8 文本。")
            }
        }
    }
}

enum ChangelogParser {
    static func parse(_ text: String) -> [ChangelogSection] {
        var sections: [ChangelogSection] = []
        var current = ChangelogSection(version: nil, title: nil, date: nil)
        var currentGroup = ChangelogGroup(title: nil)

        func flushGroup() {
            if currentGroup.title != nil || !currentGroup.bullets.isEmpty {
                current.groups.append(currentGroup)
                currentGroup = ChangelogGroup(title: nil)
            }
        }
        func flushSection() {
            flushGroup()
            if current.version != nil || !current.groups.isEmpty || current.title != nil {
                sections.append(current)
            }
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("### ") {
                flushGroup()
                currentGroup.title = String(line.dropFirst(4))
            } else if line.hasPrefix("## ") {
                flushSection()
                let heading = String(line.dropFirst(3))
                current = parseVersionHeading(heading)
            } else if line.hasPrefix("# ") {
                flushSection()
                current = ChangelogSection(version: nil, title: String(line.dropFirst(2)), date: nil)
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                let body = String(line.dropFirst(2))
                currentGroup.bullets.append(ChangelogBullet(text: body))
            } else {
                currentGroup.bullets.append(ChangelogBullet(text: line))
            }
        }
        flushSection()
        return sections
    }

    private static func parseVersionHeading(_ heading: String) -> ChangelogSection {
        var version = heading
        var date: String?
        if let open = heading.firstIndex(of: "("), let close = heading.lastIndex(of: ")"), open < close {
            version = String(heading[heading.startIndex..<open]).trimmingCharacters(in: .whitespaces)
            date = String(heading[heading.index(after: open)..<close])
        }
        return ChangelogSection(version: version, title: nil, date: date)
    }
}
