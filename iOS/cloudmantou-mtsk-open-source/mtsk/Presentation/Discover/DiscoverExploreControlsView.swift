//
//  DiscoverExploreControlsView.swift
//  mtsk
//
//  新版发现筛选的控件区：分组标题 + select / toggle / button / text。
//  放在分类 chips 上方，按脚本给出的顺序与 `layout_flexBasisPercent` 折行；
//  控件的当前值来自脚本的 `infoMap`，操作后由 ViewModel 执行脚本动作并按需刷新菜单。
//

import SwiftUI

struct DiscoverExploreControlsView: View {
    let items: [ExploreMenuItem]
    let infoMap: [String: String]
    let isBusy: Bool
    let usesPairedControls: Bool
    let onPerform: (ExploreMenuItem, String?, [String: String]) -> Void

    @State private var textDrafts: [String: String] = [:]

    private let spacing: CGFloat = 8

    var body: some View {
        Group {
            if usesPairedControls {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing), count: 2), spacing: spacing) {
                    ForEach(items.filter { $0.kind.isControl }) { control($0) }
                }
            } else {
                sourceLayout
            }
        }
        .opacity(isBusy ? 0.55 : 1)
        .disabled(isBusy)
        .accessibilityIdentifier("discover.exploreControls")
    }

    private var sourceLayout: some View {
        let rows = ExploreMenuItem.layoutRows(items)
        return VStack(alignment: .leading, spacing: spacing) {
            ForEach(0..<rows.count, id: \.self) { rowIndex in
                let row = rows[rowIndex]
                if row.count == 1, row[0].kind == .header {
                    header(row[0])
                } else {
                    ExploreRow(fractions: row.map(\.rowFraction), spacing: spacing, height: 34) { index, width in
                        control(row[index]).frame(width: width)
                    }
                }
            }
        }
    }

    private func header(_ item: ExploreMenuItem) -> some View {
        Text(item.title)
            .appFont(size: 13, weight: .medium)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
    }

    @ViewBuilder
    private func control(_ item: ExploreMenuItem) -> some View {
        switch item.kind {
        case .select:
            selectControl(item)
        case .toggle:
            toggleControl(item)
        case .button:
            Button {
                AppHaptics.selection()
                onPerform(item, nil, textDrafts)
            } label: {
                chrome(Text(item.title).foregroundStyle(XiangseStyle.accent), trailing: nil)
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityIdentifier("discover.control.\(item.id)")
        case .text:
            textControl(item)
        case .header, .category:
            EmptyView()
        }
    }

    private func selectControl(_ item: ExploreMenuItem) -> some View {
        let current = item.displayValue(infoMap: infoMap)
        let hasChosen = infoMap[item.title]?.isEmpty == false
        let label: String
        if let current, hasChosen || item.viewNameLiteral == nil {
            label = "\(item.title)：\(current)"
        } else {
            label = item.viewNameLiteral ?? item.title
        }
        return Menu {
            ForEach(item.chars, id: \.self) { option in
                Toggle(isOn: .radio(isOn: option == current) {
                    AppHaptics.selection()
                    onPerform(item, option, textDrafts)
                }) {
                    Text(option)
                }
            }
        } label: {
            chrome(Text(label).foregroundStyle(.primary), trailing: "chevron.up.chevron.down")
        }
        .accessibilityIdentifier("discover.control.\(item.id)")
    }

    private func toggleControl(_ item: ExploreMenuItem) -> some View {
        let current = item.displayValue(infoMap: infoMap)
        return Button {
            AppHaptics.selection()
            onPerform(item, item.nextToggleValue(current: current), textDrafts)
        } label: {
            chrome(Text("\(item.title) \(current ?? "")").foregroundStyle(.primary), trailing: nil)
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityIdentifier("discover.control.\(item.id)")
    }

    private func textControl(_ item: ExploreMenuItem) -> some View {
        let binding = Binding<String>(
            get: { textDrafts[item.title] ?? infoMap[item.title] ?? "" },
            set: { textDrafts[item.title] = $0 }
        )
        return TextField(item.title, text: binding)
            .appFont(size: 14)
            .textInputAutocapitalization(.never)
            .disableAutocorrection(true)
            .submitLabel(.done)
            .onSubmit { onPerform(item, binding.wrappedValue, textDrafts) }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: AppRadius.small, style: .continuous))
            .accessibilityIdentifier("discover.control.\(item.id)")
    }

    private func chrome(_ text: some View, trailing: String?) -> some View {
        HStack(spacing: 6) {
            text
                .appFont(size: 14)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let trailing {
                Image(systemName: trailing)
                    .font(.system(size: 10, weight: .semibold))
                    // 显式系统语义色：Menu label 内层级样式 .tertiary 会叠在强调色上发淡。
                    .foregroundStyle(Color(.tertiaryLabel))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: AppRadius.small, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// 一行内按比例分宽：宽度取自父视图实际提供的宽度（GeometryReader），不会把页面撑宽。
/// 行高固定为控件高度，避免 GeometryReader 在纵向无限伸展。
private struct ExploreRow<Content: View>: View {
    let fractions: [Double]
    let spacing: CGFloat
    let height: CGFloat
    let content: (Int, CGFloat) -> Content

    var body: some View {
        GeometryReader { proxy in
            let usable = max(proxy.size.width - spacing * CGFloat(max(fractions.count - 1, 0)), 0)
            HStack(spacing: spacing) {
                ForEach(0..<fractions.count, id: \.self) { index in
                    content(index, floor(usable * fractions[index]))
                }
            }
            .frame(width: proxy.size.width, alignment: .leading)
        }
        .frame(height: height)
    }
}
