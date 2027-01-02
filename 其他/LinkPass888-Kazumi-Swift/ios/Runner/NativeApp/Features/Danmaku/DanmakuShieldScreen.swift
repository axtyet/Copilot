import SwiftUI

struct DanmakuShieldScreen: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        shieldContent
            .containerBackground(
                KazumiPalette.groupedBackground(for: colorScheme),
                for: .navigation
            )
            .settingsDetailNavigationTitle("弹幕屏蔽", .inline)
    }

    private var shieldContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("屏蔽规则")
                        .font(.headline)
                    Text("普通词在 abc 里加，正则在 .* 里加；命中任一条的弹幕不会显示。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                DanmakuShieldEditor()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background {
            KazumiPalette.groupedBackground(for: colorScheme)
                .ignoresSafeArea()
        }
    }
}

struct DanmakuShieldEditor: View {
    var onGlass = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var rules: [String] = []
    @State private var newRule = ""
    @State private var showsRegex = false
    @State private var isEditing = false
    @State private var editingSnapshot: [String]?
    @State private var editingSince: Date?
    @State private var editHaptic = 0
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("规则类型", selection: $showsRegex) {
                Text(verbatim: "abc").tag(false)
                Text(verbatim: ".*").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("规则类型")

            HStack(spacing: 10) {
                TextField(
                    showsRegex ? String(localized: "输入正则表达式") : String(localized: "输入要屏蔽的文字"),
                    text: $newRule
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($inputFocused)
                .submitLabel(.done)
                .onSubmit { addRule() }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background { inputBackground }

                Button {
                    addRule()
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(
                            canAdd ? KazumiPalette.onAccent(for: colorScheme) : Color.white
                        )
                        .frame(width: 44, height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(
                                    canAdd
                                        ? KazumiPalette.accent(for: colorScheme)
                                        : (onGlass ? Color.white.opacity(0.18) : Color.gray)
                                )
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canAdd)
                .accessibilityLabel(
                    showsRegex ? String(localized: "添加正则规则") : String(localized: "添加屏蔽词")
                )
            }

            capsuleList
        }
        .task {
            loadRules()
        }
        .onChange(of: showsRegex) { _, _ in
            commitEditing()
        }
        .onDisappear {
            commitEditing()
        }
        .sensoryFeedback(.selection, trigger: editHaptic)
    }

    private func enterEditing() {
        guard !isEditing else { return }
        inputFocused = false
        editingSnapshot = rules
        editingSince = Date()
        editHaptic += 1
        withAnimation(.easeInOut(duration: 0.18)) {
            isEditing = true
        }
    }

    private func commitEditing() {
        guard isEditing else { return }
        if let editingSnapshot, rules != editingSnapshot {
            persist()
        }
        editingSnapshot = nil
        editingSince = nil
        withAnimation(.easeInOut(duration: 0.18)) {
            isEditing = false
        }
    }

    private func cancelEditing() {
        guard isEditing else { return }
        if let editingSnapshot {
            withAnimation(.easeInOut(duration: 0.18)) {
                rules = editingSnapshot
            }
        }
        editingSnapshot = nil
        editingSince = nil
        withAnimation(.easeInOut(duration: 0.18)) {
            isEditing = false
        }
    }

    private var canAdd: Bool {
        !newRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var visibleRules: [String] {
        rules.filter { isRegexRule($0) == showsRegex }
    }

    private func isRegexRule(_ rule: String) -> Bool {
        rule.hasPrefix("/") && rule.hasSuffix("/") && rule.count >= 2
    }

    private func displayText(for rule: String) -> String {
        isRegexRule(rule) ? String(rule.dropFirst().dropLast()) : rule
    }

    @ViewBuilder
    private var capsuleList: some View {
        if visibleRules.isEmpty && !isEditing {
            Text(showsRegex ? String(localized: "还没有正则规则") : String(localized: "还没有屏蔽词"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(isEditing
                        ? String(localized: "点击胶囊删除规则")
                        : String(localized: "长按胶囊删除规则"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isEditing {
                        Button {
                            cancelEditing()
                        } label: {
                            Text("取消")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("取消删除")
                        .padding(.trailing, 16)
                        Button {
                            commitEditing()
                        } label: {
                            Text("完成")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("完成删除")
                    }
                }

                if visibleRules.isEmpty {
                    Text(showsRegex ? String(localized: "还没有正则规则") : String(localized: "还没有屏蔽词"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                } else {
                    KazumiFlowLayout(spacing: 8, rowSpacing: 8) {
                        ForEach(visibleRules, id: \.self) { rule in
                            capsule(for: rule)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if editingSettled { commitEditing() }
                    }
                }
            }
        }
    }

    private var editingSettled: Bool {
        guard isEditing, let editingSince else { return false }
        return Date().timeIntervalSince(editingSince) > 0.4
    }

    private func capsule(for rule: String) -> some View {
        HStack(spacing: 5) {
            Text(displayText(for: rule))
                .foregroundStyle(.primary)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: isRegexRule(rule) ? ".*" : "abc")
                .font(.caption2)
                .foregroundStyle(typeLabelColor)
                .fixedSize()
        }
        .font(.footnote)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(isEditing ? editingCapsuleFill : capsuleFill)
        )
        .overlay(alignment: .topLeading) {
            if isEditing {
                Image(systemName: "minus.circle.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white, .red)
                    .offset(x: -5, y: -5)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .contentShape(Capsule(style: .continuous))
        .onTapGesture {
            if editingSettled { remove(rule) }
        }
        .onLongPressGesture(minimumDuration: 0.45) {
            enterEditing()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(displayText(for: rule))，\(isRegexRule(rule) ? String(localized: "正则规则") : String(localized: "关键词规则"))"
        )
        .accessibilityHint(isEditing
            ? String(localized: "点按删除这条规则")
            : String(localized: "长按进入删除模式"))
        .accessibilityAddTraits(.isButton)
        .accessibilityActions {
            if !isEditing {
                Button("进入删除模式") { enterEditing() }
            }
            Button("删除规则") { remove(rule) }
        }
    }

    private var typeLabelColor: Color {
        onGlass ? Color.white.opacity(0.55) : Color.secondary
    }

    private var editingCapsuleFill: Color {
        Color.red.opacity(onGlass ? 0.28 : 0.14)
    }

    private var capsuleFill: Color {
        onGlass ? Color.white.opacity(0.10) : Color.primary.opacity(0.06)
    }

    @ViewBuilder
    private var inputBackground: some View {
        if onGlass {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(KazumiPalette.glassSurface)
        } else {
            KazumiPalette.cardShape(cornerRadius: 12, scheme: colorScheme, bordered: false)
        }
    }

    // MARK: - 存取（存储格式不变：一条一行，正则 /pattern/）

    private var storageKey: String { "kazumi.settings." + SettingsKey.danmakuFilterRules }

    private func loadRules() {
        let raw = UserDefaults.standard.string(forKey: storageKey) ?? ""
        rules = raw
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func addRule() {
        let trimmed = newRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let rule: String
        if showsRegex {
            rule = isRegexRule(trimmed) ? trimmed : "/\(trimmed)/"
        } else {
            rule = trimmed
        }
        guard !rules.contains(rule) else { return }
        commitEditing()
        rules.append(rule)
        newRule = ""
        persist()
    }

    private func remove(_ rule: String) {
        withAnimation(.easeInOut(duration: 0.18)) {
            rules.removeAll { $0 == rule }
        }
        if !isEditing {
            persist()
        }
    }

    private func persist() {
        UserDefaults.standard.set(rules.joined(separator: "\n"), forKey: storageKey)
    }
}
