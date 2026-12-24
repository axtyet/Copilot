import SwiftUI

struct CollapsibleSection<Key: Hashable, Content: View>: View {
    private let title: String
    private let key: Key
    private let expanded: Binding<Set<Key>>
    private let content: () -> Content

    init(
        _ title: String,
        key: Key,
        expanded: Binding<Set<Key>>,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.key = key
        self.expanded = expanded
        self.content = content
    }

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: isExpanded) {
                content()
            } label: {
                Text(title)
                    .font(.headline)
            }
        }
    }

    private var isExpanded: Binding<Bool> {
        Binding(
            get: { expanded.wrappedValue.contains(key) },
            set: { isOn in
                if isOn {
                    expanded.wrappedValue.insert(key)
                } else {
                    expanded.wrappedValue.remove(key)
                }
            }
        )
    }
}

struct SettingsFootnote: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
