import SwiftUI

extension BookshelfSortMode {
    /// One menu definition for the shelf quick entry.
    /// Native menu toggles own the checkmark, so labels share its leading column and only one item is checked.
    @ViewBuilder
    static func menuItems(selected: BookshelfSortMode, onSelect: @escaping (BookshelfSortMode) -> Void) -> some View {
        ForEach(allCases) { mode in
            Toggle(isOn: Binding(
                get: { mode == selected },
                set: { isOn in
                    if isOn { onSelect(mode) }
                }
            )) {
                Text(mode.title)
            }
        }
    }
}

/// A menu row in Settings that opens the shared Bookshelf sort options.
/// 用原生 `Picker(.menu)` 而不是自绘 `Menu` label：标题、右侧当前值和箭头由系统按设置行统一着色与布局，
/// 不会出现文字发淡、选中后标题消失等问题。
struct BookshelfSortModeMenuRow: View {
    @Binding var selectionRaw: String
    var title: LocalizedStringKey = "书架排序方式"
    var systemImage: String? = nil

    private var selectedMode: BookshelfSortMode {
        BookshelfSortMode.fromPersistedValue(selectionRaw)
    }

    private var selection: Binding<BookshelfSortMode> {
        Binding(get: { selectedMode }, set: { selectionRaw = $0.rawValue })
    }

    var body: some View {
        Picker(selection: selection) {
            ForEach(BookshelfSortMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        } label: {
            if let systemImage {
                HStack(spacing: AppSpacing.compact) {
                    Image(systemName: systemImage)
                        .appChromeFont(size: 16.5, weight: .regular)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .center)
                        .accessibilityHidden(true)
                    Text(title)
                        .lineLimit(1)
                }
            } else {
                Text(title)
                    .lineLimit(1)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("settings.bookshelf.sort")
        .accessibilityValue(Text(selectedMode.title))
    }
}
