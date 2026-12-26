import SwiftUI

struct SystemSelectionPicker: View {
    var selection: SystemMenuButton.Selection

    var body: some View {
        Picker(
            "",
            selection: Binding(
                get: { selection.options.first(where: \.isSelected)?.title ?? "" },
                set: { title in
                    selection.options.first(where: { $0.title == title })?.action()
                }
            )
        ) {
            ForEach(Array(selection.options.enumerated()), id: \.offset) { _, option in
                Text(option.title)
                    .tag(option.title)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}
