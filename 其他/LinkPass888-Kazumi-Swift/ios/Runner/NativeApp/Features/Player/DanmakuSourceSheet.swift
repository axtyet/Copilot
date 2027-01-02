import SwiftUI
import UIKit

struct DanmakuSourceSheet: View {
    let initialKeyword: String
    let currentEpisode: Int
    var onGlass = false
    let onSelectEpisode: (DanmakuEpisode, Int, [DanmakuEpisode]) async -> String?
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var keyword: String
    @State private var animes: [DanmakuSearchAnime] = []
    @State private var selectedAnime: DanmakuSearchAnime?
    @State private var episodes: [DanmakuEpisode] = []
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var didAutoSearch = false

    init(
        initialKeyword: String,
        currentEpisode: Int = 1,
        onGlass: Bool = false,
        onSelectEpisode: @escaping (DanmakuEpisode, Int, [DanmakuEpisode]) async -> String?,
        onClose: @escaping () -> Void
    ) {
        self.initialKeyword = initialKeyword
        self.currentEpisode = max(1, currentEpisode)
        self.onGlass = onGlass
        self.onSelectEpisode = onSelectEpisode
        self.onClose = onClose
        _keyword = State(initialValue: initialKeyword)
    }

    var body: some View {
        VStack(spacing: 0) {
            if onGlass {
                PlayerDrawerHeader(
                    title: selectedAnime == nil
                        ? String(localized: "弹幕检索")
                        : String(localized: "选择分集"),
                    onClose: onClose,
                    onBack: selectedAnime == nil ? nil : { backToSearchResults() }
                )
            } else {
                PlayerCenteredPanelHeader(
                    title: selectedAnime == nil
                        ? String(localized: "弹幕检索")
                        : String(localized: "选择分集"),
                    onClose: onClose,
                    onBack: selectedAnime == nil ? nil : { backToSearchResults() }
                )
            }
            Group {
                if let selectedAnime {
                    episodeContent(selectedAnime)
                } else {
                    searchContent
                }
            }
        }
        .background {
            if !onGlass {
                KazumiPalette.groupedBackground(for: colorScheme)
            }
        }
        .overlay {
            if loading {
                ProgressView()
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .disabled(loading)
        .playerPanelContentHeight(panelContentHeight)
        .task {
            guard !didAutoSearch else { return }
            didAutoSearch = true
            guard !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            await search()
        }
    }

    private var panelContentHeight: CGFloat {
        let errorHeight: CGFloat = errorMessage == nil ? 0 : 28
        if selectedAnime != nil {
            return 44 + 52 + errorHeight + CGFloat(max(episodes.count, 1)) * 44 + 12
        }
        return 44 + 76 + errorHeight + CGFloat(animes.count) * 56
            + (animes.isEmpty ? 24 : 12)
    }

    private var searchContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("番剧名称", text: $keyword)
                    .submitLabel(.search)
                    .onSubmit { Task { await search() } }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background { searchFieldBackground }
                Button {
                    Task { await search() }
                } label: {
                    Text("搜索")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(
                            canSearch ? KazumiPalette.onAccent(for: colorScheme) : Color.white
                        )
                        .padding(.horizontal, 16)
                        .frame(minHeight: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(
                                    canSearch
                                        ? KazumiPalette.accent(for: colorScheme)
                                        : (onGlass ? Color.white.opacity(0.18) : Color.gray)
                                )
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSearch)
            }
            .padding()

            if let errorMessage {
                errorLabel(errorMessage)
            }

            List(animes) { anime in
                Button {
                    Task { await loadEpisodes(for: anime) }
                } label: {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(anime.animeTitle)
                                .foregroundStyle(.primary)
                            if !anime.typeDescription.isEmpty {
                                Text(anime.typeDescription)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(rowBackground)
            }
            .listStyle(.plain)
            .scrollContentBackground(onGlass ? .hidden : .automatic)
        }
    }

    private var canSearch: Bool {
        !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var searchFieldBackground: some View {
        if onGlass {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(KazumiPalette.glassSurface)
        } else {
            KazumiPalette.cardShape(cornerRadius: 12, scheme: colorScheme, bordered: false)
        }
    }

    private var rowBackground: Color {
        onGlass ? Color.clear : Color(UIColor.systemBackground)
    }

    private func backToSearchResults() {
        selectedAnime = nil
        episodes = []
        errorMessage = nil
    }

    private func episodeContent(_ anime: DanmakuSearchAnime) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(anime.animeTitle)
                    .foregroundStyle(onGlass ? KazumiPalette.glassPrimaryText : Color.primary)
                    .lineLimit(1)
                Spacer()
            }
            .padding()

            if let errorMessage {
                errorLabel(errorMessage)
            }

            ScrollViewReader { proxy in
                List(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                    let isCurrent = isCurrentEpisode(episode, index: index, animeID: anime.animeID)
                    Button {
                        Task { await select(episode, animeID: anime.animeID) }
                    } label: {
                        HStack(spacing: 8) {
                            Text(episode.episodeTitle)
                                .foregroundStyle(isCurrent ? KazumiPalette.accent(for: colorScheme) : .primary)
                                .fontWeight(isCurrent ? .semibold : .regular)
                            if isCurrent {
                                Text("当前集")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(KazumiPalette.accent(for: colorScheme).opacity(0.14))
                                    )
                            }
                            Spacer()
                            Image.danmaku(.search, size: DanmakuGlyph.Size.inline)
                                .foregroundStyle(isCurrent ? KazumiPalette.accent(for: colorScheme) : .secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(rowBackground)
                    .id(episode.episodeID)
                }
                .listStyle(.plain)
                .scrollContentBackground(onGlass ? .hidden : .automatic)
                .task(id: episodes.count) {
                    guard let targetID = matchedEpisodeID(for: anime.animeID) else { return }
                    try? await Task.sleep(for: .milliseconds(60))
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(targetID, anchor: .center)
                    }
                }
            }
        }
    }

    private func errorLabel(_ message: String) -> some View {
        Text(message)
            .font(.footnote)
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.bottom, 8)
    }

    private func search() async {
        let query = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            errorMessage = String(localized: "请输入番剧名称")
            return
        }
        loading = true
        errorMessage = nil
        animes = []
        defer { loading = false }
        do {
            animes = try await DanmakuAPI.searchAnimes(query)
            if animes.isEmpty {
                errorMessage = String(localized: "未找到番剧")
            }
        } catch {
            errorMessage = String(localized: "搜索失败：\(error.localizedDescription)")
        }
    }

    private func loadEpisodes(for anime: DanmakuSearchAnime) async {
        loading = true
        errorMessage = nil
        episodes = []
        defer { loading = false }
        do {
            let result = try await DanmakuAPI.episodes(animeID: anime.animeID)
            selectedAnime = anime
            episodes = result
            if result.isEmpty {
                errorMessage = String(localized: "暂无分集")
            }
        } catch {
            errorMessage = String(localized: "分集加载失败：\(error.localizedDescription)")
        }
    }

    private func isCurrentEpisode(_ episode: DanmakuEpisode, index: Int, animeID: Int) -> Bool {
        if let matched = matchedEpisodeID(for: animeID) {
            return episode.episodeID == matched
        }
        return index + 1 == currentEpisode
    }

    private func matchedEpisodeID(for animeID: Int) -> Int? {
        let standardID = animeID * 10_000 + currentEpisode
        if episodes.contains(where: { $0.episodeID == standardID }) {
            return standardID
        }
        let idx = currentEpisode - 1
        return episodes.indices.contains(idx) ? episodes[idx].episodeID : nil
    }

    private func select(_ episode: DanmakuEpisode, animeID: Int) async {
        loading = true
        errorMessage = nil
        if let failure = await onSelectEpisode(episode, animeID, episodes) {
            errorMessage = String(localized: "弹幕源切换失败：\(failure)")
            loading = false
        } else {
            onClose()
        }
    }
}
