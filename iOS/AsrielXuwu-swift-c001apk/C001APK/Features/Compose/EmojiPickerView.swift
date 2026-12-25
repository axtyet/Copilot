import SwiftUI

public struct EmojiPickerView: View {
    public enum Category: String, CaseIterable, Identifiable {
        case recent = "最近"
        case coolapk = "酷安"
        case niuniu = "牛牛"
        case coin = "酷币"
        case extended = "扩展"
        case tieba = "贴吧"
        case weibo = "微博"
        case qq = "QQ"
        case unicode = "Emoji"

        public var id: String { rawValue }
    }

    private static let recentStorageKey = "c001apk.recent_emojis.v1"
    private static let maxRecentCount = 28
    private static let unicodeEmojis: [String] = [
        "😂", "🤣", "😭", "😍", "🥰", "😘", "😊", "😉",
        "🤔", "🤨", "😐", "😑", "😶", "🙄", "😏", "😣",
        "😥", "😮", "🤐", "😯", "😪", "😫", "🥱", "😴",
        "😌", "😛", "😜", "😝", "🤤", "😒", "😓", "😔",
        "😕", "🙃", "🫠", "🤑", "😲", "☹️", "🙁", "😖",
        "😞", "😟", "😤", "😢", "😦", "😧", "😨", "😩",
        "🤯", "😬", "😰", "😱", "🥵", "🥶", "😳", "🤪",
        "😵", "🥴", "😠", "😡", "🤬", "😷", "🤒", "🤕",
        "👍", "👎", "👏", "🙌", "🤝", "🙏", "💪", "🫡",
        "❤️", "🧡", "💛", "💚", "💙", "💜", "💔", "🔥",
        "✨", "🎉", "🎊", "💯", "💢", "💥", "💫", "💦"
    ]
    private static let unicodeEmojiSet = Set(unicodeEmojis)

    @Environment(AppState.self) private var appState: AppState?

    public let width: CGFloat?
    public let height: CGFloat
    public var accentColor: Color?
    public let onSelect: (String) -> Void

    @State private var searchText = ""
    @State private var selectedCategory: Category = .coolapk
    @State private var recentItems: [String] = Self.loadRecentItems()

    public init(
        width: CGFloat? = nil,
        height: CGFloat = 276,
        accentColor: Color? = nil,
        onSelect: @escaping (String) -> Void
    ) {
        self.width = width
        self.height = height
        self.accentColor = accentColor
        self.onSelect = onSelect
    }

    private var themeColor: Color {
        accentColor ?? appState?.settings.accentColor ?? .accentColor
    }

    private var availableCategories: [Category] {
        if recentItems.isEmpty {
            return [.coolapk, .niuniu, .coin, .extended, .tieba, .weibo, .qq, .unicode]
        }
        return Category.allCases
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var displayedItems: [String] {
        let all = EmojiBundleStore.allNames
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return all.filter { $0.localizedCaseInsensitiveContains(trimmed) }
        }
        switch selectedCategory {
        case .recent:
            return recentItems.isEmpty ? EmojiBundleStore.officialCoolapkNames : recentItems
        case .coolapk:
            return EmojiBundleStore.officialCoolapkNames
        case .niuniu:
            return EmojiBundleStore.officialNiuniuNames
        case .coin:
            return EmojiBundleStore.officialCoinNames
        case .extended:
            return EmojiBundleStore.extendedCoolapkNames
        case .tieba:
            return EmojiBundleStore.tiebaEmojiNames
        case .weibo:
            return EmojiBundleStore.weiboEmojiNames
        case .qq:
            return EmojiBundleStore.qqEmojiNames
        case .unicode:
            return Self.unicodeEmojis
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(isSearching ? themeColor : Color.secondary)
                TextField("筛选表情…", text: $searchText)
                    .font(.subheadline)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(.tertiarySystemFill), in: Capsule())
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)

            if !isSearching {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(availableCategories) { category in
                            let isSelected = selectedCategory == category
                            Button {
                                withAnimation(.snappy(duration: 0.18)) {
                                    selectedCategory = category
                                }
                            } label: {
                                Text(category.rawValue)
                                    .font(.caption.weight(isSelected ? .semibold : .medium))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 5)
                                    .background(
                                        isSelected ? themeColor.opacity(0.18) : Color(.tertiarySystemFill),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(isSelected ? themeColor : Color.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .scrollEdgeEffectHidden(true)
                .padding(.bottom, 6)
            }

            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 8) {
                    ForEach(displayedItems, id: \.self) { item in
                        Button {
                            recordRecent(item)
                            onSelect(item)
                        } label: {
                            Group {
                                if let image = EmojiBundleStore.image(named: item) {
                                    Image(uiImage: image)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 28, height: 28)
                                } else {
                                    Text(item)
                                        .font(.system(size: 24))
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 12)
            }
            .scrollEdgeEffectHidden(true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: width, height: height, alignment: .top)
        .clipped()
        .tint(themeColor)
        .onAppear {
            recentItems = Self.loadRecentItems()
        }
    }

    private func recordRecent(_ item: String) {
        guard EmojiBundleStore.isSupportedEmojiToken(item) || Self.unicodeEmojiSet.contains(item) else {
            return
        }
        var next = recentItems.filter { $0 != item }
        next.insert(item, at: 0)
        if next.count > Self.maxRecentCount {
            next = Array(next.prefix(Self.maxRecentCount))
        }
        recentItems = next
        UserDefaults.standard.set(next, forKey: Self.recentStorageKey)
    }

    private static func loadRecentItems() -> [String] {
        let raw = UserDefaults.standard.stringArray(forKey: recentStorageKey) ?? []
        let filtered = raw.filter {
            !$0.isEmpty && (EmojiBundleStore.isSupportedEmojiToken($0) || unicodeEmojiSet.contains($0))
        }
        if filtered != raw {
            UserDefaults.standard.set(filtered, forKey: recentStorageKey)
        }
        return filtered
    }
}
