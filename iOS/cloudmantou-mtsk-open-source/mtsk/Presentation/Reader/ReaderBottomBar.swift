import SwiftUI

/// 阅读器底栏纯几何常量（在线、本地、漫画与面板外壳共用）。
///
/// 不随面板状态变化：进度行收起/展开只做视觉位移，底栏总高度与面板高度预算恒定，
/// 避免面板与底栏在开合时互相挤压，也让右下悬浮按钮的锚点保持固定。
struct ReaderBottomBarLayout {
    var isInk: Bool { AppSkinLayout.active.readerBars.isInk }
    var background: Color { isInk ? InkChrome.paperBar : ReadingChromeStyle.background }
    var toolbarHeight: CGFloat { ReadingChromeStyle.toolbarHeight }
    var progressHeight: CGFloat { isInk ? 56 : ReadingChromeStyle.stepperHeight }
    /// 完整底栏高度（工具栏 + 进度行）：chrome 隐藏位移、悬浮按钮固定锚点使用。
    var height: CGFloat { toolbarHeight + progressHeight }
    /// 面板贴靠锚点：只到工具栏顶部；面板卡片从工具栏后升起并盖住进度行所在的带状区域。
    var panelAnchorHeight: CGFloat { toolbarHeight }
}

extension View {
    /// 底栏底色只铺工具栏与底部安全区，进度行收起时不遮挡后面的面板。
    func readerBottomBarBackground(_ layout: ReaderBottomBarLayout, safeBottomInset: CGFloat) -> some View {
        background(alignment: .bottom) {
            layout.background
                .frame(height: layout.toolbarHeight + safeBottomInset)
                .ignoresSafeArea(edges: .bottom)
        }
    }
}

/// 底栏控件：工具栏行固定，进度行常驻并向下滑入工具栏后方收起。
/// 进度行不再按面板状态插入/移除，展开与收起随面板开合事务即时发生。
struct ReaderBottomControls: View {
    let layout: ReaderBottomBarLayout
    let stepper: ReaderBottomChapterStepper
    let items: [ReaderBottomBar.Item]
    let animation: Animation
    /// 进度行是否展开（一般传 `!panelState.retractsProgressRow`）。
    let showsProgress: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            progressRow
                .padding(.bottom, layout.toolbarHeight)
                .offset(y: showsProgress || reduceMotion ? 0 : layout.progressHeight)
                .opacity(reduceMotion && !showsProgress ? 0 : 1)
                .allowsHitTesting(showsProgress)
                .accessibilityHidden(!showsProgress)
            toolbarRow
        }
        .frame(height: layout.height, alignment: .bottom)
        .padding(.horizontal, layout.isInk ? 6 : 0)
    }

    private var progressRow: some View {
        stepper
            .frame(height: layout.progressHeight)
            .padding(.horizontal, layout.isInk ? 8 : 0)
            .overlay(alignment: .bottom) {
                if !layout.isInk { ReadingChromeStyle.wellFill.frame(height: 1) }
            }
    }

    private var toolbarRow: some View {
        ReaderBottomBar(items: items, accent: ReadingChromeStyle.accent, animation: animation)
            .padding(.horizontal, layout.isInk ? 0 : AppSpacing.xSmall)
            .frame(height: layout.toolbarHeight)
            .background(layout.background)
            .overlay(alignment: .top) {
                if !layout.isInk { ReadingChromeStyle.hairline.frame(height: 1) }
            }
    }
}

/// 在线阅读器、本地阅读器与漫画阅读器共用的底栏条目行。
///
/// 只负责条目的视觉切换：皮肤统一按 `readerBars.isInk` 判定，纸墨皮肤用 `InkReaderBarIcon`（图标由 `Item.inkSymbol` 统一解析），
/// 经典皮肤用位图 `ReaderBottomToolbar`。条目按 `ReaderCapabilities` 过滤。
struct ReaderBottomBar: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        /// 纸墨皮肤用文字代替图标（如设置按钮的 “A”）；为 nil 时图标由资源名解析。
        var text: String? = nil
        let assetName: String
        let selectedAssetName: String
        /// 没有经典位图资源的新候选功能改用 SF Symbol（经典与纸墨皮肤共用）。
        var systemImage: String? = nil
        let isSelected: Bool
        var accessibilityID: String? = nil
        let action: () -> Void

        /// 纸墨皮肤底栏图标的唯一解析入口：文字按钮保留文字，有 SF Symbol 的直接使用，其余统一由资源名经 `InkReader.symbol(forAsset:)` 映射。
        var inkSymbol: String? {
            if text != nil { return nil }
            if let systemImage { return systemImage }
            return InkReader.symbol(forAsset: assetName)
        }
    }

    let items: [Item]
    let accent: Color
    let animation: Animation

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerBars.isInk {
            HStack(spacing: 0) {
                ForEach(items) { item in
                    InkReaderBarIcon(
                        systemImage: item.inkSymbol,
                        text: item.text,
                        accessibilityLabel: item.title,
                        isSelected: item.isSelected,
                        accessibilityID: item.accessibilityID,
                        action: item.action
                    )
                }
            }
        } else {
            ReaderBottomToolbar(
                items: items.map { item in
                    ReaderBottomToolbar.Item(
                        id: item.id,
                        title: item.title,
                        assetName: item.assetName,
                        selectedAssetName: item.selectedAssetName,
                        systemImage: item.systemImage,
                        isSelected: item.isSelected,
                        action: item.action,
                        accessibilityID: item.accessibilityID
                    )
                },
                accent: accent,
                animation: animation
            )
        }
    }
}

// MARK: - 条目构造

extension ReaderBottomBar {
    /// 目录、翻页、缓存、设置、换源是否显示由能力配置决定。
    /// - Parameter accessibilityIDPrefix: 传入时为每个条目生成 `"<前缀>.<id>"` 的无障碍标识（漫画传 `"comic.tab"`）。
    static func makeItems(capabilities: ReaderCapabilities, accessibilityIDPrefix: String? = nil,
                            isSelected: (String) -> Bool,
                            action: @escaping (String) -> Void) -> [Item] {
        func identifier(_ id: String) -> String? {
            accessibilityIDPrefix.map { "\($0).\(id)" }
        }
        var items: [Item] = []
        items.append(Item(
            id: "catalog", title: "目录",
            assetName: "target_mulu", selectedAssetName: "target_mulu_hl",
            isSelected: isSelected("catalog"),
            accessibilityID: identifier("catalog")
        ) { action("catalog") })
        if capabilities.showsPageTurnMenu {
            items.append(Item(
                id: "pageTurn", title: "翻页",
                assetName: "target_fanye", selectedAssetName: "target_fanye_hl",
                isSelected: isSelected("pageTurn"),
                accessibilityID: identifier("pageTurn")
            ) { action("pageTurn") })
        }
        if capabilities.showsChapterCache {
            // target_yudu 是「预读」图标，即香色底栏的「缓存」。
            items.append(Item(
                id: "cache", title: "缓存",
                assetName: "target_yudu", selectedAssetName: "target_yudu_hl",
                isSelected: isSelected("cache"),
                accessibilityID: identifier("cache")
            ) { action("cache") })
        }
        items.append(Item(
            id: "settings", title: "设置", text: "A",
            assetName: "target_zihao", selectedAssetName: "target_zihao_hl",
            isSelected: isSelected("settings"),
            accessibilityID: identifier("settings")
        ) { action("settings") })
        if capabilities.showsSourceSwitch {
            items.append(Item(
                id: "sourceSwitch", title: "换源",
                assetName: "target_shuaxin", selectedAssetName: "target_shuaxin_hl",
                isSelected: isSelected("sourceSwitch"),
                accessibilityID: identifier("sourceSwitch")
            ) { action("sourceSwitch") })
        }
        return items
    }
}
