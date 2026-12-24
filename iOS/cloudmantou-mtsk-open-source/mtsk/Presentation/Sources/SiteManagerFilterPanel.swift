import SwiftUI

struct SiteManagerFilterPanel: View {
    @Binding var filterState: SiteReplicaStateFilter
    @Binding var filterFormat: SiteReplicaFormatFilter
    @Binding var filterGroup: SiteReplicaGroupFilter
    /// 全库出现过的分组标签；一个都没有且未在筛选时隐藏分组筛选。
    let availableGroups: [String]
    /// 是否存在未分组书源；没有时「未分组」选项不列出。
    let hasUngroupedSources: Bool
    /// 各格式的书源数（当前启用状态 / 搜索 / 分组范围）；用于分段文案与候选项。
    let formatCounts: [SourceFormat: Int]
    /// 全库各格式的书源数：只有全库仅一种格式时才隐藏格式筛选，不随分组或搜索范围收缩而消失。
    let libraryFormatCounts: [SourceFormat: Int]
    @Binding var searchText: String
    let isEditingList: Bool
    let selectedCount: Int

    var body: some View {
        VStack(spacing: AppSpacing.small) {
            AppSearchBar(
                text: $searchText,
                placeholder: "搜索名称与 host",
                style: .capsule,
                clearAccessibilityLabel: "清除搜索"
            )

            AppSegmentedControl(
                options: SiteReplicaStateFilter.allCases.map { ($0, $0.rawValue) },
                selection: $filterState,
                style: .surface,
                height: 34,
                accessibilityIdentifier: "site.filter.state"
            )

            if filterFormat != .all || libraryFormatCounts.filter({ $0.value > 0 }).count > 1 {
                formatPicker
            }

            if !availableGroups.isEmpty || filterGroup != .all {
                groupPicker
            }

            if isEditingList {
                HStack(spacing: AppSpacing.compact) {
                    Text("点按书源可选择，批量操作仅应用于已选书源。")
                        .appFont(size: 12)
                        .foregroundStyle(InkPaper.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text("已选 \(selectedCount)")
                        .appFont(size: 12, weight: .semibold)
                        .foregroundStyle(XiangseStyle.readerAccent)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.top, AppSpacing.small)
        // 分组胶囊到第一条书源标题之间留白收紧（原 8 + 表头上下留白显得空）。
        .padding(.bottom, AppSpacing.xSmall)
        .background(InkPaper.groupedCanvas)
    }

    /// 「全部格式 / 香色 753 / 阅读 86」：与上面的状态筛选同一套分段控件。
    @ViewBuilder
    private var formatPicker: some View {
        let options = SiteReplicaFormatFilter.allCases.filter { filter in
            filter == .all || filter == filterFormat || (filter.format.map { formatCounts[$0, default: 0] > 0 } ?? false)
        }
        let labeled = options.map { filter -> (SiteReplicaFormatFilter, String) in
            guard let format = filter.format else { return (filter, filter.rawValue) }
            return (filter, "\(format.title) \(formatCounts[format, default: 0])")
        }
        AppSegmentedControl(
            options: labeled,
            selection: $filterFormat,
            style: .surface,
            height: 34,
            accessibilityIdentifier: "site.filter.format"
        )
    }

    /// 「分组：全部 / 未分组 / 标签名」。标签数量不定且可能很多，用菜单而不是分段控件。
    private var groupPicker: some View {
        Menu {
            Button(String(localized: "全部分组")) { filterGroup = .all }
            if hasUngroupedSources {
                Button(String(localized: "未分组")) { filterGroup = .ungrouped }
            }
            ForEach(availableGroups, id: \.self) { group in
                Button(group) { filterGroup = .group(group) }
            }
        } label: {
            HStack(spacing: 4) {
                Text("分组：\(filterGroup.title)")
                    .appFont(size: 12, weight: .semibold)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(InkPaper.primaryText)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(Capsule().stroke(Color.skin(.siteChipOutline), lineWidth: 0.7))
        }
        .accessibilityIdentifier("site.filter.group")
    }

}
