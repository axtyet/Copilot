import SwiftUI
import UniformTypeIdentifiers

/// 排版行编辑：字段标签长按拖动调整行内/跨行位置；行首手柄长按拖动调整整行顺序，沿用系统原生拖拽升起与预览。
struct ShelfLineEditorRow: View {
    let index: Int
    let line: ShelfLine
    let lineCount: Int
    let selected: ShelfCustomField?
    let unused: [ShelfCustomField]
    let session: UUID
    let select: (ShelfCustomField) -> Void
    let place: (ShelfCustomField, Int, Int?) -> Void
    let moveLine: (Int, Int) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            if lineCount > 1 {
                dragHandle
            }
            Text("\(index + 1)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(ShelfCustomizationTheme.secondaryText)
                .frame(minWidth: 18)
                .accessibilityLabel("第 \(index + 1) 行")
            GeometryReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(line.fields) { field in
                            if field == line.trailing { Spacer(minLength: 4) }
                            chip(field)
                        }
                    }
                    .frame(minWidth: proxy.size.width, minHeight: 48, alignment: .leading)
                }
            }
            .frame(height: 48)
            if let selected, !line.fields.contains(selected) {
                Button("移到这里") { place(selected, index, nil) }
                    .font(.footnote)
                    .lineLimit(1)
                    .fixedSize()
                    .buttonStyle(.bordered)
                    .accessibilityLabel("把\(selected.title)移到第 \(index + 1) 行")
                    .accessibilityIdentifier("bookshelf.customization.line.dropTarget.\(index)")
            } else if !unused.isEmpty {
                Menu {
                    ForEach(unused) { field in
                        Button(field.title) { place(field, index, nil) }
                    }
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.body)
                        .foregroundStyle(ShelfCustomizationTheme.accent)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("在第 \(index + 1) 行添加字段")
                .accessibilityIdentifier("bookshelf.customization.line.add.\(index)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .background(hovering ? ShelfCustomizationTheme.accent.opacity(0.10) : Color.clear)
        .onDrop(of: [UTType.utf8PlainText], isTargeted: $hovering) { providers in
            receive(providers, position: nil)
        }
    }

    private var dragHandle: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(ShelfCustomizationTheme.secondaryText)
            .frame(width: 24, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel("按住拖动调整第 \(index + 1) 行顺序")
            .accessibilityAction(named: Text("上移一行")) {
                if index > 0 { moveLine(index, index - 1) }
            }
            .accessibilityAction(named: Text("下移一行")) {
                if index + 1 < lineCount { moveLine(index, index + 1) }
            }
            .onDrag {
                makeProvider("\(session.uuidString)/line/\(index)")
            } preview: {
                ShelfLineDragPreview(index: index, line: line)
            }
    }

    private func chip(_ field: ShelfCustomField) -> some View {
        let active = field == selected
        return Button { select(field) } label: {
            Text(field.title)
                .font(.system(size: 14, weight: active ? .medium : .regular))
                .lineLimit(1).fixedSize()
                .foregroundStyle(active ? ShelfCustomizationTheme.accent : ShelfCustomizationTheme.text)
                .padding(.horizontal, 10).frame(height: 33)
                .background(active ? ShelfCustomizationTheme.accent.opacity(0.13) : ShelfCustomizationTheme.controlFill,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    if active {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(ShelfCustomizationTheme.accent, lineWidth: 1)
                    }
                }
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("bookshelf.customization.field.\(field.rawValue)")
        .onDrag {
            makeProvider("\(session.uuidString)/field/\(field.rawValue)")
        }
        .onDrop(of: [UTType.utf8PlainText], isTargeted: nil) { providers in
            receive(providers, position: line.fields.firstIndex(of: field))
        }
    }

    private func makeProvider(_ value: String) -> NSItemProvider {
        let provider = NSItemProvider()
        let data = Data(value.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier,
                                            visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    private func receive(_ providers: [NSItemProvider], position: Int?) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier) { data, _ in
            guard let data, let value = String(data: data, encoding: .utf8),
                  let payload = Self.parsePayload(value, session: session) else { return }
            DispatchQueue.main.async {
                switch payload {
                case .field(let field):
                    place(field, index, position)
                case .line(let source):
                    moveLine(source, index)
                }
            }
        }
        return true
    }

    private static func parsePayload(_ value: String, session: UUID) -> ShelfDragPayload? {
        let prefix = session.uuidString + "/"
        guard value.hasPrefix(prefix) else { return nil }
        let rest = value.dropFirst(prefix.count)
        if rest.hasPrefix("field/") {
            return ShelfCustomField(rawValue: String(rest.dropFirst("field/".count))).map { .field($0) }
        }
        if rest.hasPrefix("line/"), let source = Int(rest.dropFirst("line/".count)) {
            return .line(source)
        }
        return nil
    }
}

private enum ShelfDragPayload {
    case field(ShelfCustomField)
    case line(Int)
}

/// 拖拽行时系统升起预览里的内容，只做展示。
private struct ShelfLineDragPreview: View {
    let index: Int
    let line: ShelfLine

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ShelfCustomizationTheme.secondaryText)
            Text("\(index + 1)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(ShelfCustomizationTheme.secondaryText)
            Text(line.fields.map(\.title).joined(separator: "  "))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ShelfCustomizationTheme.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .frame(maxWidth: 320, alignment: .leading)
        .background(ShelfCustomizationTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ShelfCustomizationTheme.separator, lineWidth: 0.6)
        }
    }
}
