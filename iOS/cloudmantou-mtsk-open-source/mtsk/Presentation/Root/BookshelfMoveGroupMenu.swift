import SwiftUI

struct BookshelfMoveGroupMenu: View {
    let bookID: String
    let currentGroupID: String?
    let customGroups: [BookshelfCustomGroup]
    let onSelectGroup: (String?) -> Void
    var onCreateAndMove: (() -> Void)? = nil
    var compactLabel = false

    private var resolvedCurrentGroupID: String? {
        BookshelfCustomGroups.resolvedGroupID(
            currentGroupID,
            validGroupIDs: Set(customGroups.map(\.id))
        )
    }

    var body: some View {
        Menu {
            groupButton(
                title: String(localized: "默认书架"),
                groupID: nil,
                isCurrent: resolvedCurrentGroupID == nil
            )
            ForEach(customGroups) { group in
                groupButton(
                    title: group.name,
                    groupID: group.id,
                    isCurrent: resolvedCurrentGroupID == group.id
                )
            }
            if let onCreateAndMove {
                Divider()
                Button(action: onCreateAndMove) {
                    Label(String(localized: "新建分组并移入…"), systemImage: "folder.badge.plus")
                }
            }
        } label: {
            if compactLabel {
                Image(systemName: "folder")
                    .frame(width: AppControlMetrics.minimumTouchTarget, height: AppControlMetrics.minimumTouchTarget)
                    .accessibilityLabel("移动到分组")
            } else {
                Label(String(localized: "移动到分组"), systemImage: "folder")
            }
        }
        // 让 SwiftUI/UIKit 在分组列表变更后重建菜单子项，避免长按菜单残留旧快照。
        .id(customGroups.map { "\($0.id):\($0.name)" })
        .accessibilityIdentifier("bookshelf.move.\(bookID)")
    }

    @ViewBuilder
    private func groupButton(title: String, groupID: String?, isCurrent: Bool) -> some View {
        Toggle(isOn: .radio(isOn: isCurrent) {
            guard !isCurrent else { return }
            onSelectGroup(groupID)
        }) {
            Text(title)
        }
    }
}
