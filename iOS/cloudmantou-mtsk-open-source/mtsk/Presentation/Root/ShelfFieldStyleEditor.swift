import SwiftUI
import UIKit

private struct ShelfStyleWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct ShelfFieldStyleEditor: View {
    let field: ShelfCustomField
    let mode: ShelfCustomizationMode
    let configuration: BookshelfRowCustomizationConfiguration
    let sample: ShelfPreviewSample
    let save: (ShelfFieldStyle) -> Void
    @State private var style: ShelfFieldStyle
    @State private var restoreUndo: ShelfFieldStyle?
    @State private var showsFontPicker = false
    @State private var contentWidth: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    init(configuration: BookshelfRowCustomizationConfiguration, field: ShelfCustomField,
         mode: ShelfCustomizationMode = .list, sample: ShelfPreviewSample, save: @escaping (ShelfFieldStyle) -> Void) {
        self.field = field
        self.mode = mode
        self.configuration = configuration
        self.sample = sample
        self.save = save
        _style = State(initialValue: configuration.style(for: field))
    }

    private var previewWidth: CGFloat { contentWidth > 0 ? contentWidth : 390 }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 12) {
                    fieldPreview(width: previewWidth)
                    VStack(spacing: 8) {
                        fontButton
                        ShelfCustomizationHairline()
                        ShelfStyleNumber(title: String(localized: "字号"), value: $style.fontSize,
                                         range: ShelfFieldStyle.fontSizeRange,
                                         resetValue: field.defaultStyle(for: mode).fontSize)
                        ShelfCustomizationHairline()
                        weightControls
                        ShelfStyleNumber(title: String(localized: "字重微调"), value: $style.weightDelta,
                                         range: ShelfFieldStyle.weightDeltaRange)
                        ShelfCustomizationHairline()
                        HStack {
                            Text("文字样式")
                            Spacer()
                            formatButton(\.isBold, title: String(localized: "加粗"), symbol: "bold")
                            formatButton(\.isItalic, title: String(localized: "斜体"), symbol: "italic")
                        }
                        ShelfCustomizationHairline()
                        colorControls
                        fieldOptions
                    }
                    .font(.subheadline)
                    .foregroundStyle(ShelfCustomizationTheme.text)
                    .padding(14)
                    .background(ShelfCustomizationTheme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16)
                    restoreActions
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                }
                .frame(maxWidth: .infinity)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: ShelfStyleWidthKey.self, value: proxy.size.width)
                    }
                )
            }
            .onPreferenceChange(ShelfStyleWidthKey.self) { newWidth in
                // 只跟踪宽度：弹层半屏 / 全屏切换只改高度，不触发预览和表单重算。
                if abs(newWidth - contentWidth) > 0.5 { contentWidth = newWidth }
            }
            .background {
                // iOS 16：弹层里 ScrollView 叠 ignoresSafeArea 背景 + 宽度 preference 回写状态，
                // 容易在 AttributeGraph 里反复失效重排；老系统只铺内容区底色。
                if #available(iOS 17.0, *) {
                    ShelfCustomizationTheme.canvas.ignoresSafeArea()
                } else {
                    ShelfCustomizationTheme.canvas
                }
            }
            .navigationTitle(field.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        save(style)
                        dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(ShelfCustomizationTheme.accent)
        .modifier(ShelfStyleSheetHeight())
        .sheet(isPresented: $showsFontPicker) { ShelfFieldFontPicker(selectedFontName: $style.fontName) }
    }

    private func previewConfiguration() -> BookshelfRowCustomizationConfiguration {
        var preview = configuration
        preview.setStyle(style, for: field)
        return preview
    }

    @ViewBuilder
    private func fieldPreview(width: CGFloat) -> some View {
        let preview = previewConfiguration()
        // 选中缺失内容时仍能看到这个字段的字体效果。
        let example: ShelfPreviewSample = sample.values.text(for: field, style: style).isEmpty ? .regular : sample
        if mode == .cover {
            ShelfCoverSinglePreview(viewportWidth: width, configuration: preview, sample: example)
                .allowsHitTesting(false)
        } else {
            let presentation = ShelfCustomRowMetrics.presentation(
                viewportWidth: width, size: typeSize, configuration: preview, values: example.values
            )
            ShelfLayoutPreview(width: width, presentation: presentation, sample: example)
                .allowsHitTesting(false)
        }
    }

    private var fontButton: some View {
        Button { showsFontPicker = true } label: {
            HStack(spacing: 8) {
                Text("字体").foregroundStyle(ShelfCustomizationTheme.text)
                Spacer()
                Text(fontTitle).foregroundStyle(ShelfCustomizationTheme.secondaryText).lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption).foregroundStyle(ShelfCustomizationTheme.tertiaryText)
            }
            .frame(minHeight: 38).contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityIdentifier("bookshelf.customization.font")
    }

    private var fontTitle: String {
        let name = style.fontName
        if name.isEmpty { return String(localized: "跟随主题") }
        if ShelfRowTextRenderer.availableFontName(name).isEmpty { return String(localized: "不可用，暂随主题") }
        if let option = ReaderAppearanceLibrary.shared.fontOptions.first(where: { $0.fontName == name }) {
            return option.title
        }
        return UIFont(name: name, size: 15)?.familyName ?? name
    }

    private var weightControls: some View {
        let value = Int(style.resolvedWeightValue)
        let titles = [String(localized: "常规"), String(localized: "适中"),
                      String(localized: "半粗"), String(localized: "加粗")]
        return HStack(spacing: 4) {
            ForEach(titles.indices, id: \.self) { index in
                Button {
                    guard value != index else { return }
                    AppHaptics.selection()
                    withAnimation(AppMotion.fast) {
                        style.isBold = index >= 2
                        style.weightDelta = index >= 2 ? index - 2 : index
                    }
                } label: {
                    Text(titles[index]).font(.subheadline)
                        .foregroundStyle(value == index ? ShelfCustomizationTheme.accent : ShelfCustomizationTheme.text)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(value == index ? ShelfCustomizationTheme.accent.opacity(0.13)
                                                   : ShelfCustomizationTheme.controlFill,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(AppPressableButtonStyle())
                .accessibilityAddTraits(value == index ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("字重")
    }

    private var colorControls: some View {
        VStack(spacing: 8) {
            Picker("文字颜色", selection: choice(\.color)) {
                ForEach(ShelfFieldColor.allCases, id: \.self) { role in
                    Text(role.title).tag(role)
                }
            }
            .pickerStyle(.segmented)
            if style.color == .custom {
                ColorPicker("自选颜色", selection: customColorBinding, supportsOpacity: false)
                    .foregroundStyle(ShelfCustomizationTheme.text)
                    .accessibilityIdentifier("bookshelf.customization.style.customColor")
            }
        }
    }

    @ViewBuilder private var fieldOptions: some View {
        if mode == .cover {
            ShelfCustomizationHairline()
            HStack {
                Text("对齐方式").foregroundStyle(ShelfCustomizationTheme.text)
                Spacer()
                Picker("对齐方式", selection: choice(\.align)) {
                    ForEach(ShelfFieldAlignment.allCases, id: \.self) { alignment in
                        Text(alignment.title).tag(alignment)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 190)
                .accessibilityIdentifier("bookshelf.customization.style.align")
            }
            if field.supportsMaxLines {
                ShelfCustomizationHairline()
                HStack {
                    Text("最多行数").foregroundStyle(ShelfCustomizationTheme.text)
                    Spacer()
                    Picker("最多行数", selection: choice(\.maxLines)) {
                        ForEach(Array(ShelfFieldStyle.maxLinesRange), id: \.self) { lines in
                            Text("\(lines) 行").tag(lines)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 190)
                    .accessibilityIdentifier("bookshelf.customization.style.maxLines")
                }
            }
        }
        if let prefix = field.prefix {
            ShelfCustomizationHairline()
            Toggle("显示「\(prefix)」前缀", isOn: choice(\.showsPrefix))
        }
        if field == .percentage {
            ShelfCustomizationHairline()
            Picker("小数位", selection: choice(\.percentageFractionDigits)) {
                Text("整数").tag(0)
                Text("1 位小数").tag(1)
                Text("2 位小数").tag(2)
            }
            .pickerStyle(.segmented)
        }
    }

    private var restoreActions: some View {
        VStack(spacing: 8) {
            Button("恢复默认") { restoreStyle() }
                .accessibilityIdentifier("bookshelf.customization.style.restore")
            if restoreUndo != nil {
                Button {
                    undoRestore()
                } label: {
                    Label("回退", systemImage: "arrow.uturn.backward")
                }
                .accessibilityLabel("回退到恢复前样式")
                .accessibilityIdentifier("bookshelf.customization.style.undoRestore")
            }
        }
        .font(.subheadline)
        .buttonStyle(.bordered)
        .tint(ShelfCustomizationTheme.accent)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var customColorBinding: Binding<Color> {
        Binding(
            get: { ShelfCustomizationTheme.color(fromHex: style.customColorHex) ?? ShelfCustomizationTheme.accent },
            set: { newValue in
                guard let hex = ShelfCustomizationTheme.hex(from: newValue) else { return }
                guard hex != style.customColorHex || style.color != .custom else { return }
                // 选色过程由系统取色器处理，实时更新预览，不额外震动。
                style.customColorHex = hex
                style.color = .custom
            }
        )
    }

    private func restoreStyle() {
        let defaultStyle = field.defaultStyle(for: mode)
        guard style != defaultStyle else { return }
        restoreUndo = style
        AppHaptics.selection()
        withAnimation(AppMotion.spring) { style = defaultStyle }
    }

    private func undoRestore() {
        guard let previous = restoreUndo else { return }
        AppHaptics.selection()
        withAnimation(AppMotion.spring) { style = previous }
        restoreUndo = nil
    }

    private func choice<T: Equatable>(_ key: WritableKeyPath<ShelfFieldStyle, T>) -> Binding<T> {
        Binding(get: { style[keyPath: key] }, set: { value in
            guard style[keyPath: key] != value else { return }
            AppHaptics.selection()
            withAnimation(AppMotion.fast) { style[keyPath: key] = value }
        })
    }

    private func formatButton(_ key: WritableKeyPath<ShelfFieldStyle, Bool>, title: String, symbol: String) -> some View {
        let active = style[keyPath: key]
        return Button { choice(key).wrappedValue = !active } label: {
            Image(systemName: symbol).frame(width: 46, height: 38)
                .foregroundStyle(active ? ShelfCustomizationTheme.accent : ShelfCustomizationTheme.text)
                .background(active ? ShelfCustomizationTheme.accent.opacity(0.13) : ShelfCustomizationTheme.controlFill,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct ShelfStyleNumber: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var resetValue: Int? = nil
    @State private var input = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(title).foregroundStyle(ShelfCustomizationTheme.text)
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                step(-1)
                TextField(title, text: Binding(get: { input }, set: { text in
                    input = text
                    // 直接键入只改草稿，不触发轻触反馈。允许中间态为空或单独一个负号。
                    guard let number = Int(text) else { return }
                    value = min(max(number, range.lowerBound), range.upperBound)
                }))
                .keyboardType(range.lowerBound < 0 ? .numbersAndPunctuation : .numberPad)
                .multilineTextAlignment(.center)
                .monospacedDigit()
                .foregroundStyle(ShelfCustomizationTheme.text)
                .tint(ShelfCustomizationTheme.accent)
                .focused($focused)
                .frame(width: 52, height: 38)
                .overlay(alignment: .leading) { ShelfNumberSeparator() }
                .overlay(alignment: .trailing) { ShelfNumberSeparator() }
                .onSubmit { focused = false }
                step(1)
            }
            .background(ShelfCustomizationTheme.controlFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            if let resetValue {
                Button("默认") { resetToDefault(resetValue) }
                    .font(.footnote)
                    .foregroundStyle(value == resetValue ? ShelfCustomizationTheme.tertiaryText
                                                         : ShelfCustomizationTheme.accent)
                    .frame(minWidth: 40, minHeight: 38)
                    .buttonStyle(.plain)
                    .accessibilityLabel("恢复默认\(title)")
                    .accessibilityIdentifier("bookshelf.customization.style.defaultSize")
            }
        }
        .onAppear { input = String(value) }
        .onChangeCompat(of: value) { newValue in
            if !focused { input = String(newValue) }
        }
        .onChangeCompat(of: focused) { isFocused in
            if !isFocused { input = String(value) }
        }
    }

    private func step(_ delta: Int) -> some View {
        Button {
            focused = false
            let next = min(max(value + delta, range.lowerBound), range.upperBound)
            guard next != value else { return }
            AppHaptics.light()
            withAnimation(AppMotion.spring) { value = next }
            input = String(next)
        } label: {
            Image(systemName: delta < 0 ? "minus" : "plus")
                .frame(width: 42, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .foregroundStyle(range.contains(value + delta) ? ShelfCustomizationTheme.text
                                                       : ShelfCustomizationTheme.tertiaryText)
        .accessibilityLabel(delta < 0 ? "减小\(title)" : "增大\(title)")
        .disabled(!range.contains(value + delta))
    }

    private func resetToDefault(_ defaultValue: Int) {
        focused = false
        guard value != defaultValue else {
            input = String(defaultValue)
            return
        }
        AppHaptics.light()
        withAnimation(AppMotion.spring) { value = defaultValue }
        input = String(defaultValue)
    }
}

private struct ShelfNumberSeparator: View {
    var body: some View {
        Rectangle()
            .fill(ShelfCustomizationTheme.separator)
            .frame(width: 0.5)
    }
}

struct ShelfStyleSheetHeight: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            // 初始高度接近整屏，保证所有控件默认可见；仍可继续上拉到全屏。
            content
                .presentationDetents([.fraction(0.88), .large])
                .presentationDragIndicator(.visible)
        } else {
            content.background(ShelfLegacySheetHeight())
        }
    }
}

struct ShelfLegacySheetHeight: UIViewControllerRepresentable {
    final class Controller: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard let sheet = parent?.sheetPresentationController else { return }
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ uiViewController: Controller, context: Context) {}
}
