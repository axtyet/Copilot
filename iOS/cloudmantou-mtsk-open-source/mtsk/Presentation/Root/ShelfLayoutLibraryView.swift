import SwiftUI

/// 个人样式增删改查只操作传入的草稿副本；点「使用」回填当前草稿，返回编辑页后再点「应用」才写入书架。
struct ShelfLayoutLibraryView: View {
    let apply: (ShelfLayoutLibrary) -> Void
    var mode: ShelfCustomizationMode = .list
    @Environment(\.dismiss) private var dismiss
    @State private var working: ShelfLayoutLibrary
    @State private var name = ""
    @State private var overwriteTarget: ShelfLayoutEntry?
    @State private var renamingID: UUID?
    @State private var renameText = ""
    @State private var message: String?

    init(library: ShelfLayoutLibrary, mode: ShelfCustomizationMode = .list,
         apply: @escaping (ShelfLayoutLibrary) -> Void) {
        self.mode = mode
        self.apply = apply
        _working = State(initialValue: library)
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    TextField("样式名称（留空自动命名）", text: $name)
                        .foregroundStyle(ShelfCustomizationTheme.text)
                        .onChangeCompat(of: name) { value in
                            if value.count > ShelfLayoutLibrary.nameLimit {
                                name = String(value.prefix(ShelfLayoutLibrary.nameLimit))
                            }
                        }
                        .listRowBackground(ShelfCustomizationTheme.card)
                        .accessibilityIdentifier("bookshelf.customization.library.name")
                    Button("另存当前样式") { saveCurrent() }
                        .foregroundStyle(ShelfCustomizationTheme.accent)
                        .listRowBackground(ShelfCustomizationTheme.card)
                        .accessibilityIdentifier("bookshelf.customization.library.save")
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(ShelfCustomizationTheme.secondaryText)
                            .listRowBackground(ShelfCustomizationTheme.card)
                    }
                } header: {
                    Text("另存样式").foregroundStyle(ShelfCustomizationTheme.secondaryText)
                } footer: {
                    Text("不填写名称保存为「自定义」，同名时自动编号；显式输入同名样式会提示是否更新。保存当前字段排列和每个字段的样式，最多保存 \(ShelfLayoutLibrary.maxSavedCount) 个。")
                        .foregroundStyle(ShelfCustomizationTheme.secondaryText)
                }

                Section {
                    if working.saved.isEmpty {
                        Text("还没有已保存的样式，先在上方起个名字保存吧。")
                            .font(.subheadline).foregroundStyle(ShelfCustomizationTheme.secondaryText)
                            .listRowBackground(ShelfCustomizationTheme.card)
                    }
                    ForEach(working.saved) { entry in
                        savedRow(entry)
                    }
                    .onDelete { offsets in
                        working.saved.remove(atOffsets: offsets)
                        if let renamingID, !working.saved.contains(where: { $0.id == renamingID }) {
                            self.renamingID = nil
                        }
                        message = nil
                        commitChanges()
                    }
                } header: {
                    Text("已保存的样式").foregroundStyle(ShelfCustomizationTheme.secondaryText)
                } footer: {
                    Text("保存或修改后会立刻同步到编辑页草稿；返回后点击「应用」才会写入书架。点「使用」直接应用该样式，左滑可删除或复制。")
                        .foregroundStyle(ShelfCustomizationTheme.secondaryText)
                }
            }
            .modifier(ShelfThemedListBackground())
            .navigationTitle("我的样式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !working.saved.isEmpty {
                        EditButton()
                    }
                }
            }
            .alert("更新同名样式？", isPresented: Binding(get: { overwriteTarget != nil },
                                                        set: { if !$0 { overwriteTarget = nil } })) {
                Button("更新", role: .destructive) { commitOverwrite() }
                Button("取消", role: .cancel) { overwriteTarget = nil }
            } message: {
                Text("「\(overwriteTarget?.name ?? "")」将被当前编辑页的样式覆盖。")
            }
        }
        .navigationViewStyle(.stack)
        .tint(ShelfCustomizationTheme.accent)
        .modifier(ShelfStyleSheetHeight())
    }

    @ViewBuilder
    private func savedRow(_ entry: ShelfLayoutEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if renamingID == entry.id {
                HStack(spacing: 8) {
                    TextField("样式名称", text: $renameText)
                        .foregroundStyle(ShelfCustomizationTheme.text)
                        .onChangeCompat(of: renameText) { value in
                            if value.count > ShelfLayoutLibrary.nameLimit {
                                renameText = String(value.prefix(ShelfLayoutLibrary.nameLimit))
                            }
                        }
                    Button("完成") { commitRename(entry) }
                        .buttonStyle(.borderedProminent)
                    Button("取消") { renamingID = nil }
                }
            } else {
                HStack(spacing: 12) {
                    Group {
                        if mode == .cover {
                            ShelfCoverLayoutThumbnail(configuration: entry.configuration)
                        } else {
                            ShelfLayoutThumbnail(lines: entry.configuration.lines)
                        }
                    }.fixedSize()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.name).font(.headline).lineLimit(1)
                            .foregroundStyle(ShelfCustomizationTheme.text)
                        Text("\(entry.configuration.lines.count) 行")
                            .font(.caption).foregroundStyle(ShelfCustomizationTheme.secondaryText)
                    }
                    Spacer(minLength: 4)
                    Button("使用") { use(entry) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("使用样式\(entry.name)")
                }
            }
        }
        .contextMenu {
            Button {
                renamingID = entry.id
                renameText = entry.name
            } label: {
                Label("重命名", systemImage: "pencil")
            }
            Button { duplicate(entry) } label: {
                Label("复制", systemImage: "plus.square.on.square")
            }
            Button(role: .destructive) { delete(entry) } label: {
                Label("删除", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { delete(entry) } label: {
                Label("删除", systemImage: "trash")
            }
            Button { duplicate(entry) } label: {
                Label("复制", systemImage: "plus.square.on.square")
            }
            .tint(ShelfCustomizationTheme.accent)
        }
        .listRowBackground(ShelfCustomizationTheme.card)
    }

    private func saveCurrent() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            appendStyle(named: ShelfLayoutLibrary.unnamedStyleName(existing: working.saved))
            return
        }
        let title = ShelfLayoutLibrary.cleanedName(name)
        if let existing = working.saved.first(where: { $0.name == title }) {
            overwriteTarget = existing
            return
        }
        appendStyle(named: title)
    }

    private func appendStyle(named title: String) {
        guard working.saved.count < ShelfLayoutLibrary.maxSavedCount else {
            message = String(localized: "最多保存 \(ShelfLayoutLibrary.maxSavedCount) 个样式，请先删除不需要的样式。")
            return
        }
        working.saved.append(ShelfLayoutEntry(name: title, configuration: working.current))
        working.normalize()
        name = ""
        message = String(localized: "已保存「\(title)」。返回后点击「应用」写入书架。")
        commitChanges()
        AppHaptics.success()
    }

    private func commitOverwrite() {
        guard let target = overwriteTarget,
              let index = working.saved.firstIndex(where: { $0.id == target.id }) else { return }
        working.saved[index].configuration = working.current
        working.normalize()
        name = ""
        overwriteTarget = nil
        message = String(localized: "已更新「\(working.saved[index].name)」。返回后点击「应用」写入书架。")
        commitChanges()
        AppHaptics.success()
    }

    private func commitRename(_ entry: ShelfLayoutEntry) {
        guard let index = working.saved.firstIndex(where: { $0.id == entry.id }) else { return }
        let title = ShelfLayoutLibrary.cleanedName(renameText)
        if working.saved.contains(where: { $0.id != entry.id && $0.name == title }) {
            message = String(localized: "已有同名样式「\(title)」，换一个名字吧。")
            return
        }
        working.saved[index].name = title
        renamingID = nil
        message = nil
        commitChanges()
        AppHaptics.selection()
    }

    private func duplicate(_ entry: ShelfLayoutEntry) {
        guard working.saved.count < ShelfLayoutLibrary.maxSavedCount else {
            message = String(localized: "最多保存 \(ShelfLayoutLibrary.maxSavedCount) 个样式，请先删除不需要的样式。")
            return
        }
        let base = String(entry.name.prefix(ShelfLayoutLibrary.nameLimit - 5))
        var title = "\(base) 副本"
        var suffix = 2
        while working.saved.contains(where: { $0.name == title }) {
            title = String("\(base) 副本 \(suffix)".prefix(ShelfLayoutLibrary.nameLimit))
            suffix += 1
        }
        working.saved.append(ShelfLayoutEntry(name: title, configuration: entry.configuration))
        working.normalize()
        message = String(localized: "已复制为「\(title)」。")
        commitChanges()
        AppHaptics.selection()
    }

    private func delete(_ entry: ShelfLayoutEntry) {
        working.saved.removeAll { $0.id == entry.id }
        if renamingID == entry.id { renamingID = nil }
        message = nil
        commitChanges()
    }

    private func use(_ entry: ShelfLayoutEntry) {
        working.current = entry.configuration
        working.normalize()
        apply(working)
        AppHaptics.selection()
        dismiss()
    }

    /// 保存、重命名、复制、删除后立刻回传草稿，返回时不会丢失；主页面仍需点「应用」才写入存储。
    private func commitChanges() {
        working.normalize()
        apply(working)
    }
}
