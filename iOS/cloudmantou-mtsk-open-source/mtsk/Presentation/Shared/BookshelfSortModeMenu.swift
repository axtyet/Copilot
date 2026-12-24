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

    private var selectedMode: BookshelfSortMode {
        BookshelfSortMode.fromPersistedValue(selectionRaw)
    }

    private var selection: Binding<BookshelfSortMode> {
        Binding(get: { selectedMode }, set: { selectionRaw = $0.rawValue })
    }

    var body: some View {
        Picker(title, selection: selection) {
            ForEach(BookshelfSortMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("settings.bookshelf.sort")
        .accessibilityValue(Text(selectedMode.title))
    }
}
