//
//  DanmakuSourceSheet.swift
//  Kazumi
//

import SwiftUI
import UIKit

struct DanmakuSourceSheet: View {
    let initialKeyword: String
    let currentEpisode: Int
    /// 全屏抽屉的深色玻璃上：标题行改抽屉式（标题居左、关闭
    /// 居右），藏掉导航栏（LP 2026-12-11）。居中面板为 false。
    var onGlass = false
    let onSelectEpisode: (DanmakuEpisode, Int, [DanmakuEpisode]) async -> String?
    /// 居中面板呈现后没有 sheet 的 dismiss，关闭走回调置空 activeSheet。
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
        // 不带 NavigationStack（PlayerScreen 那边也不再包）：
        // 面板挂播放页 overlay，内层导航容器会与外层栈冲突把
        // 播放页 pop 掉（LP 2026-12-11）。标题行自绘：抽屉
        // 居左、居中面板居中，关闭统一 X。
        VStack(spacing: 0) {
            // 二级页（选完番剧进分集列表）标题行左侧给返回箭头
            // 回一级检索结果（LP 2026-12-11 真机反馈：二级页
            // 无法返回；原来内容行里那颗小 chevron 热区太小又
            // 不在标题行，找不到也点不中）。一级仍只有标题 + X。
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
            // U5：弹窗打开时有预填词即自动发起检索，省去一次手动点「搜索」。
            guard !didAutoSearch else { return }
            didAutoSearch = true
            guard !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            await search()
        }
    }

    /// 居中面板期望高度（标题行 44 + 内容估算）：空检索只
    /// 剩检索行、面板就短，出结果按行数长，超过外壳上限
    /// 列表内部滚动（LP 2026-12-11：竖屏弹窗太长）。
    /// 估矮了也只是多滚一点，不截断；抽屉不读。
    private var panelContentHeight: CGFloat {
        let errorHeight: CGFloat = errorMessage == nil ? 0 : 28
        if selectedAnime != nil {
            // 番剧名行 52 + 分集行 44/集。
            return 44 + 52 + errorHeight + CGFloat(max(episodes.count, 1)) * 44 + 12
        }
        // 检索行 76 + 结果行 56/条（标题 + 类型小字）。
        return 44 + 76 + errorHeight + CGFloat(animes.count) * 56
            + (animes.isEmpty ? 24 : 12)
    }

    private var searchContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // 输入框不用 .roundedBorder：深色玻璃上它是纯黑
                // 实底（LP 2026-12-11 真机反馈）。与屏蔽编辑器
                // 同款：玻璃上半透白、非玻璃 groupedRow 实面。
                TextField("番剧名称", text: $keyword)
                    .submitLabel(.search)
                    .onSubmit { Task { await search() } }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background { searchFieldBackground }
                // 搜索按钮主题色填充，字色与其它页面一致走
                // onAccent（深色档深主题色、浅色档白色，
                // LP 2026-12-11）；
                // 不用 .borderedProminent，它的字色不跟 onAccent。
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
                                        // 置灰态抽屉里半透白，不要深灰实面。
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
                // 玻璃上列表行不要系统实底（深色下整片黑，LP
                // 2026-12-11 真机反馈）；非玻璃给回系统底不变。
                .listRowBackground(rowBackground)
            }
            .listStyle(.plain)
            .scrollContentBackground(onGlass ? .hidden : .automatic)
        }
    }

    private var canSearch: Bool {
        !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 检索输入框底：与屏蔽编辑器输入框同一套，不要
    /// .roundedBorder 的纯黑实底。抽屉恒深色、半透白
    /// （glassSurface）；居中面板照旧 groupedRow 实面。
    @ViewBuilder
    private var searchFieldBackground: some View {
        if onGlass {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(KazumiPalette.glassSurface)
        } else {
            KazumiPalette.cardShape(cornerRadius: 12, scheme: colorScheme, bordered: false)
        }
    }

    /// 列表行底：抽屉里透明透玻璃（恒深色）；非玻璃照旧
    /// 系统底。
    private var rowBackground: Color {
        onGlass ? Color.clear : Color(UIColor.systemBackground)
    }

    /// 二级页回一级：清掉选中番剧与分集，检索结果列表还在，
    /// 不用重新搜。
    private func backToSearchResults() {
        selectedAnime = nil
        episodes = []
        errorMessage = nil
    }

    private func episodeContent(_ anime: DanmakuSearchAnime) -> some View {
        VStack(spacing: 0) {
            // 返回在标题行左侧（见 body 的 onBack），这里只留
            // 番剧名，不再重复一颗小 chevron。
            HStack(spacing: 10) {
                // 番剧名直接压在玻璃上（抽屉恒深色）：用白色。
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
                            Image(systemName: "captions.bubble")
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
