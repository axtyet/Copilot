//  SourceGroupEditSheet.swift · 书源分组编辑：已有标签多选 + 新建输入，确认后整体替换所选书源的分组（批量与单源共用）。

import SwiftUI

struct SourceGroupEditSheet: View {
    let targetCount: Int
    let onCancel: () -> Void
    let onConfirm: ([String]) -> Void

    /// 弹层内展示的标签（含本次新建）；`selected` 为已勾选标签，按点选顺序保存。
    @State private var groups: [String]
    @State private var selected: [String]
    @State private var newGroupDraft = ""
    @State private var validationMessage: String?
    @FocusState private var isDraftFocused: Bool

    init(availableGroups: [String], initialSelected: [String], targetCount: Int,
         onCancel: @escaping () -> Void, onConfirm: @escaping ([String]) -> Void) {
        self.targetCount = targetCount
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        _groups = State(initialValue: SourceGroupTags.sortedForDisplay(availableGroups))
        _selected = State(initialValue: initialSelected)
    }

    var body: some View {
        if #available(iOS 16.0, *) { content.presentationDetents([.medium, .large]) } else { content }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: AppSpacing.standard) {
            Text("设置分组").appFont(size: 20, weight: .semibold)
            Text(targetCount > 1 ? "保存后将替换所选 \(targetCount) 个书源的全部分组。" : "保存后将替换该书源的全部分组。")
                .appFont(size: 12).foregroundStyle(Color.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: AppSpacing.small) {
                    if !groups.isEmpty {
                        sectionTitle("已有分组")
                        ForEach(groups, id: \.self) { groupRow($0) }
                    }
                    sectionTitle("新建分组")
                    HStack(spacing: AppSpacing.compact) {
                        TextField("新分组名称", text: $newGroupDraft)
                            .focused($isDraftFocused).submitLabel(.done).autocorrectionDisabled(true)
                            .appFont(size: 15).padding(.horizontal, AppSpacing.compact).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
                                .fill(Color(uiColor: .secondarySystemBackground)))
                            .onSubmit(addNewGroup)
                        Button("添加", action: addNewGroup).buttonStyle(AppSecondaryButtonStyle())
                    }
                    if let validationMessage {
                        Text(validationMessage).appFont(size: 12).foregroundStyle(InkPaper.danger)
                    }
                }
            }

            Text(selectionSummary).appFont(size: 12).foregroundStyle(Color.secondary)

            HStack(spacing: AppSpacing.compact) {
                Button("取消", action: onCancel).buttonStyle(AppSecondaryButtonStyle()).frame(maxWidth: .infinity)
                Button { onConfirm(selected) } label: { Text("保存").frame(maxWidth: .infinity) }.buttonStyle(AppPrimaryButtonStyle())
            }
        }
        .padding(AppSpacing.large)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).appFont(size: 12, weight: .semibold).foregroundStyle(InkPaper.secondaryText)
    }

    /// 保存后的分组按选择顺序写入；清空选择即移出全部分组。
    private var selectionSummary: String {
        !selected.isEmpty ? "已选：\(selected.joined(separator: " · "))" : targetCount > 1
            ? "未选择任何分组，保存后这些书源将不属于任何分组。" : "未选择任何分组，保存后该书源将不属于任何分组。"
    }

    private func groupRow(_ group: String) -> some View {
        let isOn = selected.contains(group)
        let shape = RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
        return Button { toggle(group) } label: {
            HStack(spacing: AppSpacing.small) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isOn ? InkPaper.accent : InkPaper.inkTertiary)
                Text(group).appFont(size: 14, weight: isOn ? .semibold : .regular).lineLimit(1)
                    .foregroundStyle(isOn ? InkPaper.accent : InkPaper.primaryText)
                Spacer(minLength: 4)
                if isOn { Text("已选").appFont(size: 11, weight: .semibold).foregroundStyle(InkPaper.accent) }
            }
            .padding(.horizontal, AppSpacing.compact).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(isOn ? InkPaper.accentSoft : Color(uiColor: .secondarySystemBackground)))
            .overlay(shape.stroke(isOn ? InkPaper.accent.opacity(0.55) : Color.clear, lineWidth: 1.2))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isOn ? group + "，已选中" : group)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func toggle(_ group: String) {
        if let index = selected.firstIndex(of: group) { selected.remove(at: index) } else { selected.append(group) }
    }

    private func addNewGroup() {
        let trimmed = newGroupDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let error = SourceGroupTags.validationError(trimmed) { validationMessage = error; return }
        validationMessage = nil
        if !groups.contains(trimmed) { groups = SourceGroupTags.sortedForDisplay(groups + [trimmed]) }
        if !selected.contains(trimmed) { selected.append(trimmed) }
        newGroupDraft = ""
        isDraftFocused = false
    }
}
