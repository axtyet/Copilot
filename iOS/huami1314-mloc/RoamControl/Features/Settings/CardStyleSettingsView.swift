import SwiftUI

/// 锁屏卡片与灵动岛外观设置。写入 `UserDefaults`，由 `LocationActivityController`
/// 在构建实时活动状态时读取。主色可用取色器自选任意颜色，或从「常用颜色」挑语义色
/// （有名字、跟随深浅模式）。token↔Color 的互转与扩展共用 `Shared/TintPalette`。
struct CardStyleSettingsView: View {
    @AppStorage(CardStyleSettings.Key.cardStatus) private var cardStatus = CardStatusMode.auto.rawValue
    @AppStorage(CardStyleSettings.Key.cardCustomStatus) private var cardCustomStatus = ""
    @AppStorage(CardStyleSettings.Key.cardSubtitle) private var cardSubtitle = CardSubtitleMode.place.rawValue
    @AppStorage(CardStyleSettings.Key.cardCustomSubtitle) private var cardCustomSubtitle = ""
    @AppStorage(CardStyleSettings.Key.restoreTint) private var restoreTint = "systemRed"
    @AppStorage(CardStyleSettings.Key.islandTint) private var islandTint = "systemGreen"
    @AppStorage(CardStyleSettings.Key.islandIcon) private var islandIcon = IslandIconMode.mode.rawValue
    @AppStorage(CardStyleSettings.Key.islandEmoji) private var islandEmoji = "📍"
    @AppStorage(CardStyleSettings.Key.islandText) private var islandText = IslandTextMode.elapsed.rawValue
    @AppStorage(CardStyleSettings.Key.islandCustomText) private var islandCustomText = ""
    @State private var presetsExpanded = false

    var body: some View {
        Form {
            Section {
                Picker(selection: $cardStatus) {
                    ForEach(CardStatusMode.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    Label("大标题", systemImage: "textformat.size.larger")
                }
                if cardStatus == CardStatusMode.custom.rawValue {
                    TextField("想固定显示的一句话", text: $cardCustomStatus)
                }

                Picker(selection: $cardSubtitle) {
                    ForEach(CardSubtitleMode.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    Label("副标题", systemImage: "textformat.size.smaller")
                }
                if cardSubtitle == CardSubtitleMode.custom.rawValue {
                    TextField("想显示的副标题", text: $cardCustomSubtitle)
                }

                ColorPicker(selection: tintColorBinding($restoreTint), supportsOpacity: false) {
                    Label("恢复按钮颜色", systemImage: "location.slash.fill")
                }
            } header: {
                Text("锁屏卡片")
            } footer: {
                Text("大标题默认跟着状态走（位置模拟中 / 步行中），选自定义可固定一句话——但暂停时仍显示「已暂停」。副标题选「坐标」时，底行的精确坐标会省掉，不重复显示。")
            }

            Section {
                ColorPicker(selection: tintColorBinding($islandTint), supportsOpacity: false) {
                    Label("主色", systemImage: "paintpalette")
                }
                presetSwatches($islandTint)

                Picker(selection: $islandIcon) {
                    ForEach(IslandIconMode.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    Label("图标", systemImage: "app.badge")
                }
                if islandIcon == IslandIconMode.emoji.rawValue {
                    TextField("📍 任意 Emoji 或文字", text: $islandEmoji)
                }

                Picker(selection: $islandText) {
                    ForEach(IslandTextMode.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    Label("文字", systemImage: "character")
                }
                if islandText == IslandTextMode.custom.rawValue {
                    TextField("想显示的文字，短一点", text: $islandCustomText)
                }
            } header: {
                Text("灵动岛（收起态）")
            } footer: {
                Text("只影响灵动岛收起时那一条。暂停移动时主色强制转橙——一眼看出状态比好看要紧。")
            }
        }
        .navigationTitle("卡片外观")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// @AppStorage 存的是字符串（预设 token 或 hex），取色器要 `Binding<Color>`：
    /// 读时解析成 Color，写时把选中的颜色转成 hex 存回。解析与扩展共用 `TintPalette`。
    private func tintColorBinding(_ token: Binding<String>) -> Binding<Color> {
        Binding(
            get: { TintPalette.color(for: token.wrappedValue) },
            set: { token.wrappedValue = TintPalette.storageValue(for: $0) }
        )
    }

    /// 常用颜色色块：一点就填对应预设，含 hex 取色器表达不了的「随系统」。
    @ViewBuilder
    private func presetSwatches(_ token: Binding<String>) -> some View {
        DisclosureGroup("常用颜色", isExpanded: $presetsExpanded) {
            HStack {
                Spacer()
                ForEach(TintPalette.presets, id: \.self) { preset in
                    // 必须 borderless：List 一行默认整行是一个点击目标，
                    // 不然同一行里多个按钮只有最后一个会响应。
                    Button {
                        token.wrappedValue = preset
                    } label: {
                        Image(systemName: token.wrappedValue == preset ? "checkmark.circle.fill" : "circle.fill")
                            .font(.title3)
                            .foregroundStyle(TintPalette.color(for: preset))
                    }
                    .buttonStyle(.borderless)
                }
                Spacer()
            }
        }
    }
}
