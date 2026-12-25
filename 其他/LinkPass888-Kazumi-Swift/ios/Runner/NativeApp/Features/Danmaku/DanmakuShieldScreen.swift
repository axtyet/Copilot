//
//  DanmakuShieldScreen.swift
//  Kazumi
//
//  对应 lib/pages/settings/danmaku/danmaku_shield_settings.dart：
//  遮罩词按行保存，支持普通词（包含匹配）与正则（`/pattern/` 语法），
//  保存在 settings 的 danmakuFilterRules 键下，与 Flutter 版同名互通。
//
//  界面（LP 2026-12-11 定案）：规则做成详情页标签同款胶囊，
//  自适应长度流式换行；普通词与正则用 abc / .* 两个 tab 分开列，
//  胶囊右侧小字标注类型（abc / .*）。删除不用胶囊内小 ×：
//  长按胶囊进入编辑模式，编辑模式下点击胶囊删除（暂存，
//  点「完成」才落盘生效，点「取消」恢复进入时的列表）。
//  弹窗里直接
//  嵌在弹幕设置第一页，设置里仍另起一页，两处共用
//  DanmakuShieldEditor 一份实现。
//

import SwiftUI

/// 设置页的关键词屏蔽整页（push 形态）。弹窗里不走这里，
/// 直接把 DanmakuShieldEditor 嵌进弹幕设置第一页。
struct DanmakuShieldScreen: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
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
        // 顶部滚动边缘：渐进模糊（.soft），不另外加材质或底色。
        .scrollEdgeEffectStyle(.soft, for: .top)
        // Colo 3532：二级页统一用分组页底。
        .background {
            KazumiPalette.groupedBackground(for: colorScheme)
                .ignoresSafeArea()
        }
        .containerBackground(
            KazumiPalette.groupedBackground(for: colorScheme),
            for: .navigation
        )
        .navigationTitle("弹幕屏蔽")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 屏蔽规则编辑器：abc / .* 两 tab + 添加输入 + 胶囊列表。
/// 设置页整页与播放页弹窗（全屏抽屉精简版、非全屏居中完整版）
/// 共用这一份，不要再各写一遍。
struct DanmakuShieldEditor: View {
    /// 全屏抽屉里（恒深色）：输入框与胶囊半透。设置页与
    /// 居中面板为 false、跟 App 外观走。
    var onGlass = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var rules: [String] = []
    @State private var newRule = ""
    /// 当前 tab：false = abc 普通关键词，true = .* 正则。
    /// 添加的规则类型由所在 tab 决定，不再用开关切换。
    @State private var showsRegex = false
    /// 编辑（删除）模式：长按任一胶囊进入，编辑模式下点击
    /// 胶囊删除该规则，但只改本地展示、暂不落盘——点「完成」
    /// 才写入存储生效，点「取消」恢复进入时的快照、存储不动
    /// （LP 2026-12-11 定案）。其余退出路径（点胶囊区空白、
    /// 切 tab、添加规则、关闭面板/离开页面）一律等同「完成」
    /// 提交删除，只有「取消」能撤销。两 tab 共用这一份状态。
    @State private var isEditing = false
    /// 进入编辑模式时的规则快照：「取消」靠它恢复，「完成」
    /// 靠它判断有没有真删东西（没删就不写存储）。
    @State private var editingSnapshot: [String]?
    /// 进入编辑模式的时刻：长按松手时 tap 手势可能跟着触发，
    /// 靠它挡住刚进编辑模式就误删长按的那颗。
    @State private var editingSince: Date?
    /// 进编辑模式的触感反馈触发器（只在进入时递增）。
    @State private var editHaptic = 0
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 设置里没有现成的 abc / .* tab，照字面做两个 tab，
            // 样式用全 App 通用的 segmented 分段控件。
            Picker("规则类型", selection: $showsRegex) {
                Text(verbatim: "abc").tag(false)
                Text(verbatim: ".*").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("规则类型")

            // 输入行：输入框在左，添加按钮在右只留 + 号不显示
            // 文字（LP 2026-12-11）；tab 在输入行上方，胶囊区
            // 随后。回车添加与空输入置灰与之前一致。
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
                        // 主题色填充上的字色与其它页面一致走
                        // onAccent：深色档是深主题色（不是纯黑）、
                        // 浅色档白色（LP 2026-12-11）；置灰时仍
                        // 白字压灰底。
                        .foregroundStyle(
                            canAdd ? KazumiPalette.onAccent(for: colorScheme) : Color.white
                        )
                        .frame(width: 44, height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(
                                    canAdd
                                        ? KazumiPalette.accent(for: colorScheme)
                                        // 置灰态抽屉里半透白，不要深灰实面。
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
        // 切 tab 等同「完成」：提交本次删除并退出编辑模式，
        // 免得在另一个 tab 里误点删除。
        .onChange(of: showsRegex) { _, _ in
            commitEditing()
        }
        // 关闭面板 / 离开设置页等同「完成」：视图要没了，
        // 暂存的删除在此落盘，不留删了没生效的中间态。
        // 想撤销只能在编辑模式里点「取消」。
        .onDisappear {
            commitEditing()
        }
        .sensoryFeedback(.selection, trigger: editHaptic)
    }

    private func enterEditing() {
        guard !isEditing else { return }
        inputFocused = false
        // 快照进入时的规则列表：「取消」恢复它，「完成」拿它
        // 对比决定要不要写存储。
        editingSnapshot = rules
        editingSince = Date()
        editHaptic += 1
        withAnimation(.easeInOut(duration: 0.18)) {
            isEditing = true
        }
    }

    /// 「完成」及一切等同完成的退出：暂存的删除在此落盘，
    /// 屏蔽随之失效。没真删东西就不写存储，免得惊动同步。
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

    /// 「取消」：恢复进入编辑模式时的快照，存储纹丝不动，
    /// 被删胶囊全部回来、照常屏蔽。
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

    /// 当前 tab 下的规则：正则认存储格式 `/pattern/`（与匹配
    /// 逻辑 DanmakuOverlayView 同一判定），其余都是普通关键词。
    private var visibleRules: [String] {
        rules.filter { isRegexRule($0) == showsRegex }
    }

    private func isRegexRule(_ rule: String) -> Bool {
        rule.hasPrefix("/") && rule.hasSuffix("/") && rule.count >= 2
    }

    /// 胶囊上显示的文字：正则去掉存储用的两端斜杠，类型靠
    /// 胶囊右侧小字标注（abc / .*，与 tab 文案一致）。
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
                // 长按删除不好发现，留一行小字提示；编辑模式下
                // 这行换成删除说明 + 「取消」/「完成」并排：
                // 取消撤销本次全部删除，完成才落盘生效。
                // 编辑中删空当前 tab 也保留这行，不自动退出，
                // 免得删掉最后一颗就没机会取消。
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
                    // 胶囊照详情页标签：KazumiFlowLayout 按每颗文字
                    // 宽度流式换行，间距 8/8；胶囊 footnote、横 10
                    // 竖 6、Capsule 底（InfoTabPanels.tagChip 数值）。
                    KazumiFlowLayout(spacing: 8, rowSpacing: 8) {
                        ForEach(visibleRules, id: \.self) { rule in
                            capsule(for: rule)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 编辑模式下点胶囊区空白等同「完成」退出；
                    // 胶囊自己的 tap 先于这层处理，删除不会被
                    // 退出抢掉。
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if editingSettled { commitEditing() }
                    }
                }
            }
        }
    }

    /// 编辑模式是否已稳定：刚长按进入的那一下松手可能带出
    /// tap，0.4 秒内不响应删除与点空白退出，防误删刚长按的
    /// 那颗、也防刚进入就被退出。
    private var editingSettled: Bool {
        guard isEditing, let editingSince else { return false }
        return Date().timeIntervalSince(editingSince) > 0.4
    }

    private func capsule(for rule: String) -> some View {
        HStack(spacing: 5) {
            Text(displayText(for: rule))
                .foregroundStyle(.primary)
                // 与详情页标签一致：单颗比整行还宽时在胶囊里
                // 折行，绝不出现省略号。
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            // 类型小字：与 tab 文案一致的 abc / .*，明显小于
            // 规则文本、颜色弱一档（LP 2026-12-11）。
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
        // 编辑模式视觉状态：左上角减号角标（iOS 主屏编辑
        // 惯例）+ 底色转红，明确现在点下去是删除。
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
            // 非编辑模式点击不做任何事，防误触删除。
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

    /// 抽屉恒深色：下面几处半透白只在玻璃上成立，非玻璃
    /// （居中面板/设置页）照旧跟 App 外观走。
    /// 类型小字颜色：弱一档的次级色；深色玻璃上用半透白，
    /// 免得亮画面透上来糊掉。
    private var typeLabelColor: Color {
        onGlass ? Color.white.opacity(0.55) : Color.secondary
    }

    /// 编辑模式胶囊底：红 tint，浅色/深色都认得出在删除
    /// 状态，又不盖住规则文字；深色玻璃上略提一档。
    private var editingCapsuleFill: Color {
        Color.red.opacity(onGlass ? 0.28 : 0.14)
    }

    /// 胶囊底：照详情页标签 primary 6% 透明；深色玻璃上
    /// 略提一档到半透白 10%，免得亮画面透上来糊成一片。
    private var capsuleFill: Color {
        onGlass ? Color.white.opacity(0.10) : Color.primary.opacity(0.06)
    }

    /// 输入框底：灰底页面只留 groupedRow 实面、不描边
    /// （Colo 3532）；抽屉里半透（glassSurface）。
    /// 输入框压在同为 glassSurface 的行面上，叠两层仍透。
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
        // 类型由当前 tab 决定；正则 tab 里已经带了 /…/ 就不再
        // 套一层，免得存出 //pattern// 这种匹配不上的规则。
        let rule: String
        if showsRegex {
            rule = isRegexRule(trimmed) ? trimmed : "/\(trimmed)/"
        } else {
            rule = trimmed
        }
        guard !rules.contains(rule) else { return }
        // 编辑模式下添加等同「完成」先提交暂存删除，再添加
        // 并立即落盘；添加本身不受「取消」影响（取消只撤销
        // 编辑模式期间的删除，添加时已经退出编辑模式）。
        commitEditing()
        rules.append(rule)
        newRule = ""
        persist()
    }

    private func remove(_ rule: String) {
        withAnimation(.easeInOut(duration: 0.18)) {
            rules.removeAll { $0 == rule }
        }
        // 编辑模式下只暂存不落盘：点「完成」才生效、「取消」
        // 能恢复；删空当前 tab 也不自动退出，留着完成/取消。
        // 非编辑模式的无障碍「删除规则」是明确动作，立即落盘。
        if !isEditing {
            persist()
        }
    }

    private func persist() {
        UserDefaults.standard.set(rules.joined(separator: "\n"), forKey: storageKey)
    }
}
