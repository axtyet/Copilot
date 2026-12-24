import SwiftUI

// 书架页头操作区的纯外观布局与标签组件。
// 所有 Button、Menu、禁用条件、无障碍信息与测试标识由 BookshelfHomePane 的共享触发器维护。

// MARK: - 标准（classic / ink / yelan）

struct BookshelfStandardHeaderBar<Banner: View, Sort: View, Selection: View, Display: View>: View {
    private let banner: Banner
    private let sort: Sort
    private let selection: Selection
    private let display: Display

    init(
        @ViewBuilder banner: () -> Banner,
        @ViewBuilder sort: () -> Sort,
        @ViewBuilder selection: () -> Selection,
        @ViewBuilder display: () -> Display
    ) {
        self.banner = banner()
        self.sort = sort()
        self.selection = selection()
        self.display = display()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            banner
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                sort
                selection
                display
            }
            .padding(.horizontal, AppSpacing.small)
        }
    }
}

struct BookshelfStandardHeaderIconLabel: View {
    let systemImage: String
    var iconSize: CGFloat = 15

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: iconSize, weight: .regular))
            .foregroundStyle(InkPaper.inkSecondary)
            .frame(
                minWidth: AppControlMetrics.minimumTouchTarget,
                minHeight: AppControlMetrics.minimumTouchTarget
            )
            .contentShape(Rectangle())
    }
}

// MARK: - 灯下刊头（dengxia）

struct BookshelfDengxiaHeaderBar<Leading: View, Sort: View, Selection: View, Display: View>: View {
    private let leading: Leading
    private let sort: Sort
    private let selection: Selection
    private let display: Display

    init(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder sort: () -> Sort,
        @ViewBuilder selection: () -> Selection,
        @ViewBuilder display: () -> Display
    ) {
        self.leading = leading()
        self.sort = sort()
        self.selection = selection()
        self.display = display()
    }

    var body: some View {
        HStack(spacing: 4) {
            leading
            Spacer(minLength: 8)
            sort
            selection
            display
        }
        .foregroundStyle(InkPaper.ink)
        .padding(.leading, 24)
        .padding(.trailing, 14)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }
}

struct BookshelfDengxiaHeaderIconLabel: View {
    let systemImage: String
    let iconSize: CGFloat

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: iconSize, weight: .regular))
            .foregroundStyle(InkPaper.ink)
            .frame(width: 34, height: 34)
            .background(Circle().fill(InkPaper.surface.opacity(0.6)))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

struct BookshelfDengxiaReturnPrimaryLabel: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "chevron.left")
                .font(.system(size: 10, weight: .semibold))
            Text("默认书架")
                .appFont(size: 12, weight: .medium)
        }
        .foregroundStyle(Dengxia.link)
        .padding(.vertical, 4)
        .frame(minHeight: 30, alignment: .leading)
        .contentShape(Rectangle())
    }
}
