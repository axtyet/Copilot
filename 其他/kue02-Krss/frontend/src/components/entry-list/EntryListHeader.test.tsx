import { fireEvent, render, screen, within } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { EntryListHeader } from "./EntryListHeader";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
  }),
}));

vi.mock("@/hooks/useScrollToTop", () => ({
  dispatchScrollToTop: vi.fn(),
}));

/** 56-15：工具栏插槽要 react-query Provider；本文件不关心插件，按「无贡献」打桩 */
vi.mock("@/plugins/useContributions", () => ({
  useContributions: () => [],
}));

vi.mock("@/plugins/useInvokePluginAction", () => ({
  useInvokePluginAction: () => ({ mutate: vi.fn(), isPending: false }),
}));

const baseProps = {
  title: "全部文章",
  unreadCount: 12,
  unreadOnly: false,
  onToggleUnreadOnly: vi.fn(),
  onMarkAllRead: vi.fn(),
};

function refreshButton() {
  return screen.getByTitle("entry.refresh_view");
}

describe("EntryListHeader 刷新按钮", () => {
  it("非刷新态：普通刷新图标，没有进度数字", () => {
    render(<EntryListHeader {...baseProps} onRefresh={vi.fn()} />);

    const button = refreshButton();
    expect(button.querySelector(".animate-spin")).toBeNull();
    expect(button.textContent).toBe("");
  });

  it("刷新中：图标持续转圈，圈内显示「还剩几个源」", () => {
    render(
      <EntryListHeader
        {...baseProps}
        onRefresh={vi.fn()}
        isRefreshing
        refreshTotal={23}
        refreshCompleted={8}
      />,
    );

    const button = refreshButton();
    expect(button.querySelector(".animate-spin")).not.toBeNull();
    expect(button.getAttribute("aria-busy")).toBe("true");
    expect(button.textContent).toBe("15");
  });

  it("刷新中：每完成一个源，圈内数字减一", () => {
    const { rerender } = render(
      <EntryListHeader
        {...baseProps}
        onRefresh={vi.fn()}
        isRefreshing
        refreshTotal={3}
        refreshCompleted={0}
      />,
    );
    expect(refreshButton().textContent).toBe("3");

    rerender(
      <EntryListHeader
        {...baseProps}
        onRefresh={vi.fn()}
        isRefreshing
        refreshTotal={3}
        refreshCompleted={1}
      />,
    );
    expect(refreshButton().textContent).toBe("2");

    rerender(
      <EntryListHeader
        {...baseProps}
        onRefresh={vi.fn()}
        isRefreshing
        refreshTotal={3}
        refreshCompleted={3}
      />,
    );
    expect(refreshButton().textContent).toBe("0");
  });

  it("刷新中：进度取不到（total 为 0）时不显示负数", () => {
    render(
      <EntryListHeader
        {...baseProps}
        onRefresh={vi.fn()}
        isRefreshing
        refreshTotal={0}
        refreshCompleted={5}
      />,
    );
    expect(refreshButton().textContent).toBe("0");
  });

  it("点击刷新按钮会触发 onRefresh", () => {
    const onRefresh = vi.fn();
    render(<EntryListHeader {...baseProps} onRefresh={onRefresh} />);

    fireEvent.click(refreshButton());
    expect(onRefresh).toHaveBeenCalledTimes(1);
  });

  it("不传 onRefresh 时不渲染刷新按钮", () => {
    render(<EntryListHeader {...baseProps} />);
    expect(screen.queryByTitle("entry.refresh_view")).toBeNull();
  });
});

describe("EntryListHeader 标题行", () => {
  it("默认只显示标题：未读计数挪到已读按钮上，标题下不再出现「xx 条未读」", () => {
    render(<EntryListHeader {...baseProps} />);

    expect(screen.getByText("全部文章")).toBeTruthy();
    expect(screen.queryByText("entry.unread_count")).toBeNull();
    // 未读数跟在已读按钮后面显示
    const markButton = screen.getByTitle("entry.mark_all_read_count");
    expect(markButton.textContent).toBe("12");
  });

  it("给了 subtitle 时照常显示说明（「已静音」回看视图用）", () => {
    render(
      <EntryListHeader
        {...baseProps}
        title="已静音"
        subtitle="被规则静音 · 仍可阅读与取消"
      />,
    );

    expect(screen.getByText("已静音")).toBeTruthy();
    expect(screen.getByText("被规则静音 · 仍可阅读与取消")).toBeTruthy();
    expect(screen.queryByText("entry.unread_count")).toBeNull();
  });
});

describe("EntryListHeader 星标视图去掉已读/未读切换（58-1）", () => {
  it("默认视图仍然显示「只看未读 / 全部」切换", () => {
    render(<EntryListHeader {...baseProps} />);
    expect(screen.getByTitle("entry.show_unread_only")).toBeTruthy();
  });

  it("showUnreadToggle=false（星标视图）时这颗按钮整颗不渲染，刷新/全读不受影响", () => {
    render(<EntryListHeader {...baseProps} showUnreadToggle={false} />);

    expect(screen.queryByTitle("entry.show_unread_only")).toBeNull();
    expect(screen.queryByTitle("entry.show_all")).toBeNull();
    expect(screen.getByTitle("entry.mark_all_read_count")).toBeTruthy();
  });
});

describe("EntryListHeader 移动端顶栏与 Web 图标统一", () => {
  /** 项目自定义 RefreshIcon 的首段 path，用来和 lucide 的 RefreshCw 区分 */
  const REFRESH_ICON_PATH = "M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8";
  /** 「全部已读」用的圆圈对勾（CheckCircleIcon）首段 path；与「标上方为已读」的上箭头区分 */
  const CHECK_CIRCLE_ICON_PATH = "M22 11.08V12a10 10 0 1 1-5.93-9.14";

  function mobileButton(label: string) {
    return screen.getByLabelText(label);
  }

  it("移动端不渲染刷新按钮；全部已读仍是带未读数的 h-8 胶囊（图标 size-4）", () => {
    render(<EntryListHeader {...baseProps} isMobile onRefresh={vi.fn()} />);

    // 移动端刷新统一走下拉刷新：顶栏不再有刷新按钮（含刷新中态）。
    expect(screen.queryByLabelText("entry.refresh_view")).toBeNull();
    expect(screen.queryByLabelText("entry.refreshing")).toBeNull();

    const markAllRead = mobileButton("entry.mark_all_read_count");
    expect(markAllRead.className).toContain("h-8");
    expect(markAllRead.textContent).toBe("12");
    const checkSvg = markAllRead.querySelector("svg");
    expect(checkSvg?.getAttribute("class")).toBe("size-4 shrink-0");
    expect(checkSvg?.querySelector("path")?.getAttribute("d")).toBe(
      CHECK_CIRCLE_ICON_PATH,
    );
  });

  it("未读切换沿用 Web 的实心/描边圆点（按钮 size-8、图标 size-5）", () => {
    const { rerender } = render(
      <EntryListHeader {...baseProps} isMobile unreadOnly={false} />,
    );

    const outlineButton = mobileButton("entry.show_unread_only");
    expect(outlineButton.className).toContain("size-8");
    expect(outlineButton.querySelector("circle")).toBeTruthy();
    expect(outlineButton.querySelector("svg")?.getAttribute("class")).toBe(
      "size-5",
    );

    rerender(<EntryListHeader {...baseProps} isMobile unreadOnly />);
    const filledButton = mobileButton("entry.show_all");
    expect(filledButton.className).toContain("size-8");
    expect(filledButton.querySelector("path")).toBeNull();
    expect(filledButton.querySelector("circle")).toBeTruthy();
    expect(filledButton.querySelector("svg")?.getAttribute("class")).toBe(
      "size-5",
    );
  });

  it("顶栏动作按钮（未读切换/星标/更多）都是 size-8 按钮盒，全部已读为 h-8", () => {
    render(
      <EntryListHeader
        {...baseProps}
        isMobile
        onRefresh={vi.fn()}
        onToggleStarred={vi.fn()}
      />,
    );

    for (const label of [
      "entry.show_unread_only",
      "entry.view_starred",
      "actions.more",
    ]) {
      expect(mobileButton(label).className).toContain("size-8");
    }
    expect(mobileButton("entry.mark_all_read_count").className).toContain("h-8");
  });

  it("移动端标题旁不再显示未读胶囊；星标按钮在已读/未读切换后面并回传切换", () => {
    const onToggleStarred = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        isMobile
        onRefresh={vi.fn()}
        onToggleStarred={onToggleStarred}
      />,
    );

    expect(screen.queryByLabelText("entry.unread_count")).toBeNull();
    expect(screen.queryByText("12", { selector: "span.shrink-0" })).toBeNull();

    const mark = mobileButton("entry.mark_all_read_count");
    const unread = mobileButton("entry.show_unread_only");
    const star = mobileButton("entry.view_starred");
    expect(
      mark.compareDocumentPosition(unread) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      unread.compareDocumentPosition(star) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(mark.textContent).toBe("12");
    fireEvent.click(star);
    expect(onToggleStarred).toHaveBeenCalledTimes(1);
  });

  it("移动端星标视图：星标按钮选中态（琥珀填充），无未读时不渲染全部已读", () => {
    render(
      <EntryListHeader
        {...baseProps}
        isMobile
        unreadCount={0}
        showUnreadToggle={false}
        starredActive
        onToggleStarred={vi.fn()}
      />,
    );

    const star = mobileButton("entry.exit_starred");
    expect(star.getAttribute("aria-pressed")).toBe("true");
    expect(star.getAttribute("data-active")).toBe("true");
    expect(star.className).toContain("text-amber-500");
    expect(star.querySelector("svg")?.getAttribute("class")).toContain("fill-amber-500");
    expect(screen.queryByLabelText("entry.mark_all_read_count")).toBeNull();
  });

  it("移动端无未读（unreadCount=0）时顶栏全部已读与「更多」里的已读动作都隐藏", () => {
    render(
      <EntryListHeader
        {...baseProps}
        isMobile
        unreadCount={0}
        onMarkAllRead={vi.fn()}
        onMarkAboveVisibleRead={vi.fn()}
      />,
    );

    expect(screen.queryByLabelText("entry.mark_all_read_count")).toBeNull();
    fireEvent.click(mobileButton("actions.more"));
    const panel = screen.getByRole("dialog");
    expect(within(panel).queryByText("entry.mark_visible_above_read")).toBeNull();
  });

  it("「更多」面板不再出现刷新/只看未读/全部已读，保留其余动作", () => {
    const onSearchClick = vi.fn();
    const onForceRefresh = vi.fn();
    const onToggleStarredViewOnly = vi.fn();
    const onToggleArticleLayout = vi.fn();

    render(
      <EntryListHeader
        {...baseProps}
        isMobile
        onRefresh={vi.fn()}
        onForceRefresh={onForceRefresh}
        onSearchClick={onSearchClick}
        onToggleStarredViewOnly={onToggleStarredViewOnly}
        articleLayout="list"
        onToggleArticleLayout={onToggleArticleLayout}
      />,
    );

    fireEvent.click(mobileButton("actions.more"));
    const panel = screen.getByRole("dialog");

    /* 已移到顶栏的三项，面板里不能再有 */
    expect(within(panel).queryByText("entry.refresh_view")).toBeNull();
    expect(within(panel).queryByText("entry.show_unread_only")).toBeNull();
    expect(within(panel).queryByText("entry.show_all")).toBeNull();
    expect(within(panel).queryByText("entry.mark_all_read")).toBeNull();

    /* 面板保留的动作 */
    expect(within(panel).getByText("search.title")).toBeTruthy();
    const forceRefresh = within(panel).getByText("entry.force_refresh");
    expect(forceRefresh).toBeTruthy();
    expect(within(panel).getByText("sidebar.starred_view")).toBeTruthy();
    expect(
      within(panel).getByText("appearance_view.article_layout_inoreader"),
    ).toBeTruthy();

    /* 强制刷新与 Web 右键菜单同一颗 RefreshIcon；面板内图标统一 20px(size-5) */
    const forceRefreshRow = forceRefresh.closest("button");
    const forceRefreshSvg = forceRefreshRow?.querySelector("svg");
    expect(forceRefreshSvg?.getAttribute("class")).toBe("size-5");
    expect(forceRefreshSvg?.querySelector("path")?.getAttribute("d")).toBe(
      REFRESH_ICON_PATH,
    );

    fireEvent.click(forceRefreshRow as HTMLElement);
    expect(onForceRefresh).toHaveBeenCalledTimes(1);
  });
});

describe("EntryListHeader 桌面「查看选项」复合按钮", () => {
  const ALL_VIEWS = [
    "recommended",
    "article",
    "picture",
    "notification",
    "social",
    "video",
    "podcast",
  ] as const;

  it.each(ALL_VIEWS)("%s 视图（非收藏）标题旁渲染触发按钮", (view) => {
    render(<EntryListHeader {...baseProps} entryView={view} />);
    expect(screen.getByTestId("entry-view-options-trigger")).toBeTruthy();
  });

  it("文章视图：带布局档位状态时触发按钮照常渲染，旧循环圆钮不再出现", () => {
    render(
      <EntryListHeader
        {...baseProps}
        entryView="article"
        articleLayout="list"
        articleLayoutOrder={["list", "inoreader"]}
        onToggleArticleLayout={vi.fn()}
      />,
    );
    expect(screen.getByTestId("entry-view-options-trigger")).toBeTruthy();
    expect(
      screen.queryByLabelText("appearance_view.article_layout_inoreader"),
    ).toBeNull();
  });

  it("通知视图：传了通知档位状态时渲染触发按钮，旧循环圆钮不再出现", () => {
    render(
      <EntryListHeader
        {...baseProps}
        entryView="notification"
        notificationLayout="timeline"
        notificationLayoutOrder={["timeline", "cards"]}
        onToggleNotificationLayout={vi.fn()}
      />,
    );
    expect(screen.getByTestId("entry-view-options-trigger")).toBeTruthy();
    // 旧的单档循环圆钮（按下一档文案做 aria-label）已并入面板
    expect(
      screen.queryByLabelText("appearance_view.notification_layout_cards"),
    ).toBeNull();
    expect(
      screen.queryByLabelText("appearance_view.notification_layout_timeline"),
    ).toBeNull();
  });

  it("视频视图：传了视频档位状态时渲染触发按钮", () => {
    render(
      <EntryListHeader
        {...baseProps}
        entryView="video"
        videoLayout="grid"
        onToggleVideoLayout={vi.fn()}
      />,
    );
    expect(screen.getByTestId("entry-view-options-trigger")).toBeTruthy();
    expect(
      screen.queryByLabelText("appearance_view.video_layout_list"),
    ).toBeNull();
  });

  it("不传 entryView 时不渲染触发按钮（复用方零变化）", () => {
    render(<EntryListHeader {...baseProps} />);
    expect(screen.queryByTestId("entry-view-options-trigger")).toBeNull();
  });

  it("收藏（星标）视图：即使传了 entryView 也不渲染触发按钮", () => {
    render(
      <EntryListHeader
        {...baseProps}
        entryView="article"
        starredActive
        onToggleStarred={vi.fn()}
      />,
    );
    expect(screen.queryByTestId("entry-view-options-trigger")).toBeNull();
  });
});

describe("EntryListHeader 已读按钮（可配置，默认全部已读）", () => {
  it("桌面默认：左键=全部已读，右键菜单提供「视区以上标为已读」", async () => {
    const onMarkAllRead = vi.fn();
    const onMarkAboveVisibleRead = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        onMarkAllRead={onMarkAllRead}
        onMarkAboveVisibleRead={onMarkAboveVisibleRead}
      />,
    );

    const button = screen.getByTitle("entry.mark_all_read_count");
    expect(button).toBeTruthy();
    expect(screen.queryByTitle("entry.mark_visible_above_read")).toBeNull();
    fireEvent.click(button);
    expect(onMarkAllRead).toHaveBeenCalledTimes(1);
    expect(onMarkAboveVisibleRead).not.toHaveBeenCalled();

    fireEvent.contextMenu(button);
    const item = await screen.findByText("entry.mark_visible_above_read");
    expect(item).toBeTruthy();
    fireEvent.click(item.closest("[role='menuitem']") as HTMLElement);
    expect(onMarkAboveVisibleRead).toHaveBeenCalledTimes(1);
  });

  it("桌面 markReadAction='above'：左键=标上方为已读，右键菜单提供「全部已读」", async () => {
    const onMarkAllRead = vi.fn();
    const onMarkAboveVisibleRead = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        markReadAction="above"
        onMarkAllRead={onMarkAllRead}
        onMarkAboveVisibleRead={onMarkAboveVisibleRead}
      />,
    );

    const button = screen.getByTitle("entry.mark_visible_above_read");
    // 「视区以上」只作用于一部分条目，不显示整表未读数（审查 P2-4）
    expect(button.textContent).toBe("");
    fireEvent.click(button);
    expect(onMarkAboveVisibleRead).toHaveBeenCalledTimes(1);
    expect(onMarkAllRead).not.toHaveBeenCalled();

    fireEvent.contextMenu(button);
    const item = await screen.findByText("entry.mark_all_read");
    fireEvent.click(item.closest("[role='menuitem']") as HTMLElement);
    expect(onMarkAllRead).toHaveBeenCalledTimes(1);
  });

  it("移动端默认：顶栏=全部已读，「更多」面板提供「视区以上标为已读」", () => {
    const onMarkAboveVisibleRead = vi.fn();
    const onMarkAllRead = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        isMobile
        onMarkAboveVisibleRead={onMarkAboveVisibleRead}
        onMarkAllRead={onMarkAllRead}
      />,
    );

    fireEvent.click(screen.getByLabelText("entry.mark_all_read_count"));
    expect(onMarkAllRead).toHaveBeenCalledTimes(1);

    fireEvent.click(screen.getByLabelText("actions.more"));
    const panel = screen.getByRole("dialog");
    const item = within(panel).getByText("entry.mark_visible_above_read");
    expect(item).toBeTruthy();
    fireEvent.click(item.closest("button") as HTMLElement);
    expect(onMarkAboveVisibleRead).toHaveBeenCalledTimes(1);
  });

  it("移动端 markReadAction='above'：顶栏=标上方为已读，「更多」面板提供「全部已读」", () => {
    const onMarkAboveVisibleRead = vi.fn();
    const onMarkAllRead = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        isMobile
        markReadAction="above"
        onMarkAboveVisibleRead={onMarkAboveVisibleRead}
        onMarkAllRead={onMarkAllRead}
      />,
    );

    const aboveButton = screen.getByLabelText("entry.mark_visible_above_read");
    expect(aboveButton.textContent).toBe("");
    fireEvent.click(aboveButton);
    expect(onMarkAboveVisibleRead).toHaveBeenCalledTimes(1);

    fireEvent.click(screen.getByLabelText("actions.more"));
    const panel = screen.getByRole("dialog");
    const item = within(panel).getByText("entry.mark_all_read");
    fireEvent.click(item.closest("button") as HTMLElement);
    expect(onMarkAllRead).toHaveBeenCalledTimes(1);
  });

  it("不传 onMarkAboveVisibleRead（图片视图）：只有一颗「全部已读」，无右键菜单", () => {
    const onMarkAllRead = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        markReadAction="above"
        onMarkAllRead={onMarkAllRead}
      />,
    );

    const button = screen.getByTitle("entry.mark_all_read_count");
    fireEvent.click(button);
    expect(onMarkAllRead).toHaveBeenCalledTimes(1);
  });
});

describe("EntryListHeader 第二栏顶栏（星标入口 / 未读计数 / 动作顺序）", () => {
  it("有未读时：已读按钮在最前，后面跟未读数；顺序为 已读 → 刷新 → 未读/已读 → 星标", () => {
    const onToggleStarred = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        onRefresh={vi.fn()}
        onToggleStarred={onToggleStarred}
      />,
    );

    const mark = screen.getByTitle("entry.mark_all_read_count");
    const refresh = screen.getByTitle("entry.refresh_view");
    const unread = screen.getByTitle("entry.show_unread_only");
    const star = screen.getByLabelText("entry.view_starred");

    expect(mark.textContent).toBe("12");
    expect(mark.compareDocumentPosition(refresh) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(refresh.compareDocumentPosition(unread) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(unread.compareDocumentPosition(star) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();

    fireEvent.click(star);
    expect(onToggleStarred).toHaveBeenCalledTimes(1);
  });

  it("当前条目列表没有未读（unreadCount=0）时不渲染已读按钮", () => {
    render(
      <EntryListHeader
        {...baseProps}
        unreadCount={0}
        onRefresh={vi.fn()}
        onToggleStarred={vi.fn()}
      />,
    );

    expect(screen.queryByTitle("entry.mark_all_read_count")).toBeNull();
    expect(screen.queryByTitle("entry.mark_visible_above_read")).toBeNull();
    expect(screen.getByTitle("entry.refresh_view")).toBeTruthy();
  });

  it("已读按钮设为「视区以上」时不带整表未读数；无未读时隐藏", () => {
    const { rerender } = render(
      <EntryListHeader
        {...baseProps}
        markReadAction="above"
        onMarkAboveVisibleRead={vi.fn()}
      />,
    );
    const above = screen.getByTitle("entry.mark_visible_above_read");
    expect(above.textContent).toBe("");
    expect(screen.queryByTitle("entry.mark_all_read_count")).toBeNull();

    rerender(
      <EntryListHeader
        {...baseProps}
        unreadCount={0}
        markReadAction="above"
        onMarkAboveVisibleRead={vi.fn()}
      />,
    );
    expect(screen.queryByTitle("entry.mark_visible_above_read")).toBeNull();
  });

  it("未读数超过 999 时收口显示 999+，避免超大数字挤爆动作区（P3-3）", () => {
    render(<EntryListHeader {...baseProps} unreadCount={1234} />);
    expect(screen.getByTitle("entry.mark_all_read_count").textContent).toBe(
      "999+",
    );
  });

  it("移动端未读数超过 999 时同样收口为 999+", () => {
    render(<EntryListHeader {...baseProps} isMobile unreadCount={4321} />);
    expect(
      screen.getByLabelText("entry.mark_all_read_count").textContent,
    ).toBe("999+");
  });

  it("星标按钮选中态：aria-pressed=true、文案切换为退出星标，图标填充琥珀色", () => {
    const onToggleStarred = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        unreadCount={0}
        showUnreadToggle={false}
        starredActive
        onToggleStarred={onToggleStarred}
      />,
    );

    const star = screen.getByLabelText("entry.exit_starred");
    expect(star.getAttribute("aria-pressed")).toBe("true");
    expect(star.getAttribute("data-active")).toBe("true");
    expect(star.className).toContain("text-amber-500");
    expect(star.querySelector("svg")?.getAttribute("class")).toContain("fill-current");
    fireEvent.click(star);
    expect(onToggleStarred).toHaveBeenCalledTimes(1);
  });

  it("未选中星标时：aria-pressed=false、描边不填充", () => {
    render(<EntryListHeader {...baseProps} onToggleStarred={vi.fn()} />);

    const star = screen.getByLabelText("entry.view_starred");
    expect(star.getAttribute("aria-pressed")).toBe("false");
    expect(star.getAttribute("data-active")).toBe("false");
    expect(star.querySelector("svg")?.getAttribute("class")).not.toContain("fill-current");
  });

  it("不传 onToggleStarred 时不渲染星标按钮（其它复用方零变化）", () => {
    render(<EntryListHeader {...baseProps} />);

    expect(screen.queryByLabelText("entry.view_starred")).toBeNull();
    expect(screen.queryByLabelText("entry.exit_starred")).toBeNull();
  });

  it("星标徽标：数量 >0 时在星标按钮右上角显示当前口径数量", () => {
    render(
      <EntryListHeader
        {...baseProps}
        onToggleStarred={vi.fn()}
        starredCount={5}
      />,
    );

    const star = screen.getByLabelText("entry.view_starred");
    const anchor = star.parentElement!;
    expect(within(anchor).getByText("5")).toBeTruthy();
  });

  it("星标徽标：数量为 0 时不渲染徽标", () => {
    render(
      <EntryListHeader
        {...baseProps}
        onToggleStarred={vi.fn()}
        starredCount={0}
      />,
    );

    const star = screen.getByLabelText("entry.view_starred");
    const anchor = star.parentElement!;
    expect(within(anchor).queryByText("0")).toBeNull();
  });

  it("星标徽标：数量超过 99 时收口显示 99+", () => {
    render(
      <EntryListHeader
        {...baseProps}
        onToggleStarred={vi.fn()}
        starredCount={120}
      />,
    );

    const anchor = screen.getByLabelText("entry.view_starred").parentElement!;
    expect(within(anchor).getByText("99+")).toBeTruthy();
  });

  it("移动端顶栏星标按钮同样显示数量徽标", () => {
    render(
      <EntryListHeader
        {...baseProps}
        isMobile
        onToggleStarred={vi.fn()}
        starredCount={7}
      />,
    );

    const anchor = screen.getByLabelText("entry.view_starred").parentElement!;
    expect(within(anchor).getByText("7")).toBeTruthy();
  });

  it("星标视图里只看当前视图在前、退出星标在动作区最后（与普通视图的星标同位）", () => {
    render(
      <EntryListHeader
        {...baseProps}
        unreadCount={0}
        showUnreadToggle={false}
        starredActive
        onToggleStarred={vi.fn()}
        starredViewOnly
        onToggleStarredViewOnly={vi.fn()}
      />,
    );

    const star = screen.getByLabelText("entry.exit_starred");
    const filter = screen.getByLabelText("sidebar.starred_view");
    expect(filter.compareDocumentPosition(star) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(star.compareDocumentPosition(filter) & Node.DOCUMENT_POSITION_PRECEDING).toBeTruthy();
  });
});

describe("EntryListHeader 推荐视图（v3 验收返工：回归普通未读切换）", () => {
  it("标题旁的问号说明（titleHint）渲染 InfoHint", () => {
    render(
      <EntryListHeader
        {...baseProps}
        title="推荐"
        titleHint="按你的阅读画像 + 阅读反馈排序 · 已判定 3 / 5"
      />,
    );
    expect(screen.getByLabelText("common.more_info")).toBeTruthy();
  });

  it("推荐视图复用普通两态未读切换，不再渲染三态阅读过滤下拉", () => {
    const onToggleUnreadOnly = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        title="推荐"
        unreadOnly
        onToggleUnreadOnly={onToggleUnreadOnly}
      />,
    );
    expect(screen.queryByTestId("recommended-read-filter")).toBeNull();
    const toggles = screen.getAllByTitle("entry.show_all");
    expect(toggles.length).toBeGreaterThan(0);
    fireEvent.click(toggles[0]!);
    expect(onToggleUnreadOnly).toHaveBeenCalledTimes(1);
  });
});

describe("EntryListHeader 通知卡片样式切换已移除", () => {
  it("通知视图不再渲染新/旧样式切换按钮（只保留新样式）", () => {
    render(<EntryListHeader {...baseProps} />);
    expect(screen.queryByTestId("notification-style-toggle")).toBeNull();
  });
});

describe("EntryListHeader 推荐页刷新入口合并（2027-01-01）", () => {
  it("推荐页只保留右侧刷新按钮（标题旁不再有第二颗重排按钮），文案为「立即重排推荐」", () => {
    const onRefresh = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        title="推荐"
        entryView="recommended"
        refreshKind="ranking"
        onRefresh={onRefresh}
      />,
    );

    const buttons = screen.getAllByTitle("recommended.refresh_ranking");
    expect(buttons).toHaveLength(1);
    expect(screen.queryByTitle("entry.refresh_view")).toBeNull();
    fireEvent.click(buttons[0]!);
    expect(onRefresh).toHaveBeenCalledTimes(1);
  });

  it("推荐页重排进行中：右侧按钮只转圈、不显示订阅刷新的剩余源数", () => {
    render(
      <EntryListHeader
        {...baseProps}
        refreshKind="ranking"
        onRefresh={vi.fn()}
        isRefreshing
        refreshTotal={23}
        refreshCompleted={8}
      />,
    );

    const button = screen.getByTitle("recommended.refresh_ranking");
    expect(button.querySelector(".animate-spin")).not.toBeNull();
    expect(button.getAttribute("aria-busy")).toBe("true");
    expect(button.textContent).toBe("");
  });

  it("普通视图（默认 feeds）仍保持订阅刷新：原标题不变、转圈显示剩余源数", () => {
    render(
      <EntryListHeader
        {...baseProps}
        onRefresh={vi.fn()}
        isRefreshing
        refreshTotal={3}
        refreshCompleted={1}
      />,
    );

    const button = screen.getByTitle("entry.refresh_view");
    expect(button.textContent).toBe("2");
    expect(screen.queryByTitle("recommended.refresh_ranking")).toBeNull();
  });
});
