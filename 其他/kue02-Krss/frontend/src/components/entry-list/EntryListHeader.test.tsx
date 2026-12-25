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
  it("默认显示标题与未读计数", () => {
    render(<EntryListHeader {...baseProps} />);

    expect(screen.getByText("全部文章")).toBeTruthy();
    expect(screen.getByText("entry.unread_count")).toBeTruthy();
  });

  it("给了 subtitle 时用它替换未读计数（「已静音」回看视图用）", () => {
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
    expect(screen.getByTitle("entry.mark_all_read")).toBeTruthy();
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

  it("刷新/全部已读直接沿用 Web 端（按钮 size-8、图标 size-4）", () => {
    render(<EntryListHeader {...baseProps} isMobile onRefresh={vi.fn()} />);

    const refresh = mobileButton("entry.refresh_view");
    expect(refresh.className).toContain("size-8");
    const refreshSvg = refresh.querySelector("svg");
    expect(refreshSvg?.getAttribute("class")).toBe("size-4");
    expect(refreshSvg?.querySelector("path")?.getAttribute("d")).toBe(
      REFRESH_ICON_PATH,
    );

    const markAllRead = mobileButton("entry.mark_all_read");
    expect(markAllRead.className).toContain("size-8");
    const checkSvg = markAllRead.querySelector("svg");
    expect(checkSvg?.getAttribute("class")).toBe("size-4");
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

  it("顶栏四颗动作按钮（刷新/未读切换/全部已读/更多）都是 Web 端的 size-8 按钮盒", () => {
    render(<EntryListHeader {...baseProps} isMobile onRefresh={vi.fn()} />);

    const labels = [
      "entry.refresh_view",
      "entry.show_unread_only",
      "entry.mark_all_read",
      "actions.more",
    ];
    for (const label of labels) {
      expect(mobileButton(label).className).toContain("size-8");
    }
  });

  it("刷新中仍显示 RefreshSpinner（保留进度数字，不改尺寸）", () => {
    render(
      <EntryListHeader
        {...baseProps}
        isMobile
        onRefresh={vi.fn()}
        isRefreshing
        refreshTotal={9}
        refreshCompleted={4}
      />,
    );

    const refresh = mobileButton("entry.refreshing");
    expect(refresh.querySelector(".animate-spin")).not.toBeNull();
    expect(refresh.textContent).toBe("5");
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

describe("EntryListHeader 通知视图布局切换", () => {
  it("时间轴档：按钮提示下一档是卡片流，点击触发切换", () => {
    const onToggleNotificationLayout = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        notificationLayout="timeline"
        notificationLayoutOrder={["timeline", "cards"]}
        onToggleNotificationLayout={onToggleNotificationLayout}
      />,
    );

    const button = screen.getByLabelText(
      "appearance_view.notification_layout_cards",
    );
    fireEvent.click(button);
    expect(onToggleNotificationLayout).toHaveBeenCalledTimes(1);
  });

  it("卡片流档：按钮提示下一档是时间轴", () => {
    render(
      <EntryListHeader
        {...baseProps}
        notificationLayout="cards"
        notificationLayoutOrder={["timeline", "cards"]}
        onToggleNotificationLayout={vi.fn()}
      />,
    );

    expect(
      screen.getByLabelText("appearance_view.notification_layout_timeline"),
    ).toBeTruthy();
  });
});

describe("EntryListHeader 视频视图布局切换", () => {
  it("网格档：按钮提示下一档是横向列表，点击触发切换", () => {
    const onToggleVideoLayout = vi.fn();
    render(
      <EntryListHeader
        {...baseProps}
        videoLayout="grid"
        onToggleVideoLayout={onToggleVideoLayout}
      />,
    );

    const button = screen.getByLabelText("appearance_view.video_layout_list");
    fireEvent.click(button);
    expect(onToggleVideoLayout).toHaveBeenCalledTimes(1);
  });

  it("横向列表档：按钮提示下一档是网格", () => {
    render(
      <EntryListHeader
        {...baseProps}
        videoLayout="list"
        onToggleVideoLayout={vi.fn()}
      />,
    );

    expect(
      screen.getByLabelText("appearance_view.video_layout_grid"),
    ).toBeTruthy();
  });

  it("不传 onToggleVideoLayout 时不渲染切换按钮", () => {
    render(<EntryListHeader {...baseProps} />);

    expect(screen.queryByLabelText("appearance_view.video_layout_list")).toBeNull();
    expect(screen.queryByLabelText("appearance_view.video_layout_grid")).toBeNull();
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

    const button = screen.getByTitle("entry.mark_all_read");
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

    fireEvent.click(screen.getByLabelText("entry.mark_all_read"));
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

    fireEvent.click(screen.getByLabelText("entry.mark_visible_above_read"));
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

    const button = screen.getByTitle("entry.mark_all_read");
    fireEvent.click(button);
    expect(onMarkAllRead).toHaveBeenCalledTimes(1);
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
