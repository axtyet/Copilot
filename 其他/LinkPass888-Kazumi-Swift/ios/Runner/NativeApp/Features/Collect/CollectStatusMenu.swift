import SwiftUI

struct CollectStatusMenu<LabelContent: View>: View {
    let current: CollectType
    var showsCancelItem: Bool = true
    let onChange: (CollectType) -> Void
    @ViewBuilder var label: () -> LabelContent

    init(
        current: CollectType,
        showsCancelItem: Bool = true,
        onChange: @escaping (CollectType) -> Void,
        @ViewBuilder label: @escaping () -> LabelContent
    ) {
        self.current = current
        self.showsCancelItem = showsCancelItem
        self.onChange = onChange
        self.label = label
    }

    var body: some View {
        Menu {
            Picker(
                "追番状态",
                selection: Binding(
                    get: { current },
                    set: { onChange($0) }
                )
            ) {
                ForEach(CollectType.enabledCases) { type in
                    Label(type.buttonTitle, systemImage: type.statusSymbol)
                        .tag(type)
                }
            }
            .pickerStyle(.inline)

            if showsCancelItem {
                Divider()
                Button(role: .destructive) {
                    onChange(.none)
                } label: {
                    Label("取消追番", systemImage: "trash")
                }
            }
        } label: {
            label()
        }
        .menuOrder(.fixed)
    }
}
