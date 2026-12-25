import { act, fireEvent, render, renderHook, screen, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { useAppearanceViewOrder } from "./useAppearanceViewOrder";
import type { AppearanceViewType } from "@/types/settings";

const setFetchReadableForView = vi.fn();
const setExpandLongForView = vi.fn();
const setReduceMotion = vi.fn();
const setTimelineGranularityForView = vi.fn();
const setTimelineTimeBasisForView = vi.fn();
const setEntryFontSize = vi.fn();
const setEntryLineHeight = vi.fn();
const setArticlePaneFrame = vi.fn();
const setUiScale = vi.fn();
const uiMocks = vi.hoisted(() => ({ setUISetting: vi.fn() }));
const appearanceState = vi.hoisted(() => ({
  data: undefined as { contentTypes?: string[] } | undefined,
}));
const updateAppearanceSettings = vi.hoisted(() => vi.fn());
/** 记录每个 SegmentedControl 的 onChange，便于按 option 集合找到「每行视频数」那一组并模拟非法输入 */
const segmentedControls = vi.hoisted(() => ({
  handlers: [] as { values: string[]; onChange: (value: string) => void }[],
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

vi.mock("@tanstack/react-query", () => ({
  useQueryClient: () => ({
    setQueryData: vi.fn(),
    invalidateQueries: vi.fn(),
  }),
}));

vi.mock("@/api", () => ({
  getAISettings: vi.fn().mockResolvedValue({ providers: [] }),
  updateAppearanceSettings,
  searchThemeMarketplace: vi.fn(),
  importThemeMarketplace: vi.fn(),
}));

vi.mock("@/hooks/useTheme", () => ({
  useTheme: () => ({
    theme: "light",
    lightTheme: "light",
    darkTheme: "dark",
    setTheme: vi.fn(),
    setLightTheme: vi.fn(),
    setDarkTheme: vi.fn(),
    fontSize: "medium",
    setFontSize: vi.fn(),
  }),
  getThemeOptions: (mode: "light" | "dark") =>
    mode === "light"
      ? [{ id: "light", name: "Light", color: "#ffffff" }]
      : [{ id: "dark", name: "Dark", color: "#1e1e1e" }],
  setLightTheme: vi.fn(),
  setDarkTheme: vi.fn(),
  themes: {
    light: [{ id: "light", label: "Light" }],
    dark: [{ id: "dark", label: "Dark" }],
  },
}));

vi.mock("@/hooks/useAppearanceSettings", () => ({
  useAppearanceSettings: () => ({ data: appearanceState.data, isLoading: false }),
}));

/**
 * 2026-12-24：按视图「已读判定」统一走 useReadDecisionSetting：
 * 滚动类默认 clickOnly，视频 / 播客默认 onFinish。
 */
const readDecisionState = vi.hoisted(() => ({
  getDecision: vi.fn((view: string) =>
    view === "video" || view === "podcast"
      ? ("onFinish" as const)
      : ("clickOnly" as const),
  ),
  setDecision: vi.fn(),
}));

/** 单测可临时改写某个 UI 设置键（用于模拟「当前正用着某实验布局」） */
const uiOverride = vi.hoisted(() => ({
  articleLayout: undefined as unknown,
  pictureLayout: undefined as unknown,
  pictureMultiStack: undefined as unknown,
  experimentalFeaturesEnabled: undefined as unknown,
  experimentalArticleHover: undefined as unknown,
  experimentalPictureHover: undefined as unknown,
  experimentalPictureWall: undefined as unknown,
  videoLayout: undefined as unknown,
  uiFontFamily: undefined as unknown,
  uiFontFamilyCjk: undefined as unknown,
  uiScale: undefined as unknown,
}));

vi.mock("@/hooks/useReadDecisionSetting", () => ({
  useReadDecisionSetting: () => ({
    getDecision: readDecisionState.getDecision,
    setDecision: readDecisionState.setDecision,
    resolveFor: () => false,
    timingFor: () => "scrollPast",
    marksReadOnOpenFor: () => true,
  }),
}));

vi.mock("@/hooks/useUISettings", async () => {
  const actual =
    await vi.importActual<typeof import("@/hooks/useUISettings")>(
      "@/hooks/useUISettings",
    );
  const values: Record<string, unknown> = {
    viewModeByView: {
      article: "card",
      picture: "card",
      notification: "card",
    },
    fetchReadableByView: {
      article: false,
      picture: false,
      notification: false,
    },
    expandLongByView: {
      article: false,
      picture: false,
      social: false,
    },
    scrollReadByView: {
      article: "inherit",
      picture: "inherit",
      notification: "inherit",
    },
    scrollReadMode: "perView",
    scrollReadTimingByView: {
      article: "scrollPast",
      picture: "scrollPast",
      notification: "scrollPast",
      social: "scrollPast",
    },
    timelineGranularityByView: {
      article: "hour",
      picture: "hour",
      notification: "hour",
      social: "hour",
    },
    timelineTimeBasisByView: {
      article: "published",
      picture: "published",
      notification: "published",
      social: "published",
    },
    cardImageSize: "small",
    cardPreviewLines: 2,
    entryFontFamily: "system",
    entryFontSize: 16,
    entryLineHeight: 1.7,
    entryFontColor: "",
    entryBoldFontColor: "",
    entryFontWeight: 400,
    reduceMotion: false,
    articleLayout: "list",
    articlePushDirection: "right",
    articleCoverList: false,
    articlePaneFrame: "subtle",
    tocSide: "right",
    tocDefaultExpanded: false,
    pictureLayout: "grid",
    pictureMultiStack: true,
    hoverRowHeight: "compact",
    hoverImageSize: "small",
    notificationBodyOnHover: false,
    experimentalFeaturesEnabled: false,
    experimentalPictureHover: false,
    experimentalPictureWall: false,
    experimentalArticleHover: false,
    videoColumns: 4,
    videoLayout: "grid",
    contentPanelBackground: true,
    viewSwitcherStyle: "classic",
    viewSwitcherOverflow: "wrap",
    uiScale: 1,
    readDecisionByView: {},
  };
  return {
    ...actual,
    setUISetting: uiMocks.setUISetting,
    useUISettingKey: (key: string) =>
      uiOverride[key as keyof typeof uiOverride] ?? values[key],
    useUISettingActions: () => ({
      setUiScale,
      setCardImageSize: vi.fn(),
      setCardPreviewLines: vi.fn(),
      setEntryFont: vi.fn(),
      setEntryFontSize,
      setEntryLineHeight,
      setEntryFontColor: vi.fn(),
      setEntryBoldFontColor: vi.fn(),
      setEntryFontWeight: vi.fn(),
      setFetchReadableForView,
      setExpandLongForView,
      setReduceMotion,
      setArticleLayout: vi.fn(),
      setArticlePaneFrame,
      setPictureLayout: vi.fn(),
      setArticlePushDirection: vi.fn(),
      setArticleCoverList: vi.fn(),
      setTimelineGranularityForView,
      setTimelineTimeBasisForView,
      setEntryToolbar: vi.fn(),
    }),
  };
});

vi.mock("@/components/ui/segmented-control", () => ({
  SegmentedControl: ({
    value,
    onValueChange,
    options,
  }: {
    value: string;
    onValueChange: (value: string) => void;
    options: { value: string; label: string }[];
  }) => {
    segmentedControls.handlers.push({
      values: options.map((option) => option.value),
      onChange: onValueChange,
    });
    return (
      <div data-value={value}>
        {options.map((option) => (
          <button
            key={option.value}
            type="button"
            onClick={() => onValueChange(option.value)}
          >
            {option.value}
          </button>
        ))}
      </div>
    );
  },
}));

import { AppearanceSettings } from "@/components/settings/tabs/AppearanceSettings";

/** 取某一行的容器（SettingRow = 标签 div + 控件 div，共用一个父节点） */
function rowOf(labelKey: string, index = 0): HTMLElement {
  const label = screen.getAllByText(labelKey)[index];
  if (!label?.parentElement) throw new Error(`row not found: ${labelKey}`);
  return label.parentElement;
}


function clickSubTab(sub: "theme" | "reading" | "views") {
  const bar = screen.getByTestId("appearance-subtabs");
  fireEvent.click(within(bar).getByRole("button", { name: sub }));
}

function clickViewTab(view: string) {
  const tabs = screen.getByTestId("appearance-view-tabs");
  fireEvent.click(within(tabs).getByRole("button", { name: view }));
}

function openDetails(view: string) {
  const toggle = screen.getByTestId(`appearance-view-details-toggle-${view}`);
  fireEvent.click(toggle);
}

function openCategoryModal() {
  clickSubTab("views");
  fireEvent.click(screen.getByTestId("appearance-category-manage-button"));
}

describe("AppearanceSettings 设置页精简第二批", () => {
  beforeEach(() => {
    setFetchReadableForView.mockClear();
    setExpandLongForView.mockClear();
    setReduceMotion.mockClear();
    readDecisionState.getDecision.mockClear();
    readDecisionState.setDecision.mockClear();
    readDecisionState.getDecision.mockImplementation((view: string) =>
      view === "video" || view === "podcast"
        ? ("onFinish" as const)
        : ("clickOnly" as const),
    );
    setUiScale.mockClear();
    setTimelineGranularityForView.mockClear();
    setTimelineTimeBasisForView.mockClear();
    setArticlePaneFrame.mockClear();
    uiMocks.setUISetting.mockClear();
    updateAppearanceSettings.mockClear();
    appearanceState.data = undefined;
    segmentedControls.handlers.length = 0;
    uiOverride.uiScale = undefined;
    uiOverride.videoLayout = undefined;
    uiOverride.uiFontFamily = undefined;
    uiOverride.uiFontFamilyCjk = undefined;
    uiOverride.articleLayout = undefined;
    uiOverride.pictureLayout = undefined;
    uiOverride.pictureMultiStack = undefined;
    uiOverride.experimentalFeaturesEnabled = undefined;
    uiOverride.experimentalArticleHover = undefined;
    uiOverride.experimentalPictureHover = undefined;
    uiOverride.experimentalPictureWall = undefined;
  });

  it("外观顶部有「主题 / 阅读 / 视图」三个子标签，默认只显示主题", () => {
    render(<AppearanceSettings />);
    const bar = screen.getByTestId("appearance-subtabs");
    for (const sub of ["theme", "reading", "views"]) {
      expect(within(bar).getByRole("button", { name: sub })).toBeTruthy();
    }
    expect(screen.getByText("theme.label")).toBeTruthy();
    expect(screen.queryByText("appearance_reading.title")).toBeNull();
    expect(screen.queryByText("appearance_view.title")).toBeNull();
  });

  it("子标签条固定在独立头区（非 sticky），正文在下方独立滚动，不压住首张卡", () => {
    render(<AppearanceSettings />);
    const bar = screen.getByTestId("appearance-subtabs");
    const body = screen.getByTestId("appearance-subtabs-body");
    // 不再用 sticky + 负边距贴进滚动内容里
    expect(bar.className).not.toContain("sticky");
    expect(bar.className).not.toContain("-mt-");
    // 头区与正文是兄弟节点；主题卡只属于正文
    expect(bar.nextElementSibling).toBe(body);
    expect(bar.contains(screen.getByText("theme.label"))).toBe(false);
    expect(body.contains(screen.getByText("theme.label"))).toBe(true);
    // 各子标签内容都留在正文滚动区里；切换子标签时正文回到顶部
    body.scrollTop = 300;
    clickSubTab("reading");
    expect(body.contains(screen.getByText("appearance_reading.title"))).toBe(true);
    expect(body.scrollTop).toBe(0);
    body.scrollTop = 300;
    clickSubTab("views");
    expect(body.contains(screen.getByText("appearance_view.title"))).toBe(true);
    expect(body.scrollTop).toBe(0);
  });

  it("阅读子标签：阅读与列表 + 文章工具栏入口 + 移动端折叠卡（默认收起）", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    expect(screen.getByText("appearance_reading.title")).toBeTruthy();
    expect(screen.queryByText("theme.label")).toBeNull();
    expect(screen.queryByText("appearance_view.title")).toBeNull();
    // 文章工具栏入口一行
    expect(screen.getByText("appearance_reading.entry_toolbar_title")).toBeTruthy();
    expect(
      screen.getByTestId("appearance-toolbar-manage-button"),
    ).toBeTruthy();
    // 移动端样式折叠卡：默认收起，点开显示 3 项，再点收起
    const collapsible = screen.getByTestId("appearance-mobile-collapsible");
    const toggle = within(collapsible).getByRole("button", {
      name: /appearance_mobile\.title/,
    });
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    expect(screen.queryByText("appearance_mobile.sidebar_views")).toBeNull();
    fireEvent.click(toggle);
    expect(toggle.getAttribute("aria-expanded")).toBe("true");
    expect(screen.getByText("appearance_mobile.sidebar_views")).toBeTruthy();
    expect(screen.getByText("appearance_mobile.entry_menu")).toBeTruthy();
    expect(screen.getByText("appearance_mobile.swipe_action_style")).toBeTruthy();
    fireEvent.click(toggle);
    expect(screen.queryByText("appearance_mobile.sidebar_views")).toBeNull();
  });

  it("视图子标签：视图切换、已读按钮、按视图设置、分类视图入口", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    expect(screen.getByText("appearance_view.view_switcher_title")).toBeTruthy();
    expect(screen.getByText("appearance_view.mark_read_section")).toBeTruthy();
    expect(screen.getByText("appearance_view.title")).toBeTruthy();
    expect(screen.getByText("settings.appearance_categories")).toBeTruthy();
    expect(screen.getByTestId("appearance-category-manage-button")).toBeTruthy();
    // 移到视图子标签后，阅读子标签不再出现视图切换
    clickSubTab("reading");
    expect(screen.queryByText("appearance_reading.view_switcher_style")).toBeNull();
  });

  it("视图切换样式：经典/面板两档，默认经典，可切面板；滑动方式仍在另一行（未合并）", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    const styleRow = rowOf("appearance_reading.view_switcher_style");
    expect(within(styleRow).getByText("classic")).toBeTruthy();
    expect(within(styleRow).getByText("panel")).toBeTruthy();
    expect(
      styleRow.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("classic");
    fireEvent.click(within(styleRow).getByText("panel"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith(
      "viewSwitcherStyle",
      "panel",
    );

    const overflowRow = rowOf("appearance_reading.view_switcher_overflow");
    for (const value of ["scroll", "squeeze", "wrap"]) {
      expect(within(overflowRow).getByText(value)).toBeTruthy();
    }
    expect(
      overflowRow.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("wrap");
    fireEvent.click(within(overflowRow).getByText("squeeze"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith(
      "viewSwitcherOverflow",
      "squeeze",
    );
  });

  it("全局「已读按钮」：全部已读 / 标记以上已读，切换写入 markReadAction", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    const row = rowOf("appearance_view.mark_read_action_row");
    expect(within(row).getByText("all")).toBeTruthy();
    expect(within(row).getByText("above")).toBeTruthy();
    fireEvent.click(within(row).getByText("above"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("markReadAction", "above");
  });

  it("按视图设置：7 视图分段条（含推荐）+ 单面板，一次只显示当前视图", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    const tabs = screen.getByTestId("appearance-view-tabs");
    for (const view of [
      "recommended",
      "article",
      "picture",
      "notification",
      "social",
      "video",
      "podcast",
    ]) {
      expect(within(tabs).getByRole("button", { name: view })).toBeTruthy();
    }
    // 推荐排在最前；默认仍是文章
    expect(within(tabs).getAllByRole("button")[0]!.textContent).toBe("recommended");
    expect(screen.getByTestId("appearance-view-panel-article")).toBeTruthy();
    expect(screen.queryByTestId("appearance-view-panel-notification")).toBeNull();
    expect(screen.getAllByText("appearance_view.read_decision")).toHaveLength(1);

    for (const view of [
      "recommended",
      "article",
      "picture",
      "notification",
      "social",
      "video",
      "podcast",
    ]) {
      clickViewTab(view);
      expect(screen.getByTestId(`appearance-view-panel-${view}`)).toBeTruthy();
      expect(screen.getAllByText("appearance_view.read_decision")).toHaveLength(1);
    }
  });

  it("通知面板常驻行含「正文显示位置」两档，切换写入 notificationBodyOnHover", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    clickViewTab("notification");
    const row = rowOf("appearance_view.notification_body");
    expect(within(row).getByText("inline")).toBeTruthy();
    expect(within(row).getByText("hover")).toBeTruthy();
    expect(
      row.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("inline");
    fireEvent.click(within(row).getByText("hover"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith(
      "notificationBodyOnHover",
      true,
    );
    // 不埋进「更多细节」：详情未展开时这行就在
    expect(
      screen.queryByTestId("appearance-view-details-notification"),
    ).toBeNull();
  });

  it("通知面板常驻布局 / 单列卡片 / 已读判定；更多细节含时间粒度与时间基准", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    clickViewTab("notification");
    expect(screen.getByText("appearance_view.notification_layout")).toBeTruthy();
    expect(screen.getByText("appearance_view.timeline_single_side")).toBeTruthy();
    expect(screen.getByText("appearance_view.read_decision")).toBeTruthy();
    // 细节默认收起
    expect(screen.queryByText("appearance_view.timeline_granularity")).toBeNull();
    expect(screen.queryByText("appearance_view.timeline_time_basis")).toBeNull();
    openDetails("notification");
    expect(screen.getByText("appearance_view.timeline_granularity")).toBeTruthy();
    expect(screen.getByText("appearance_view.timeline_time_basis")).toBeTruthy();

    const granRow = rowOf("appearance_view.timeline_granularity");
    expect(
      granRow.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("hour");
    for (const value of ["minute", "quarter", "hour", "day"]) {
      expect(within(granRow).getByText(value)).toBeTruthy();
    }
    fireEvent.click(within(granRow).getByText("day"));
    expect(setTimelineGranularityForView).toHaveBeenCalledWith(
      "notification",
      "day",
    );

    const basisRow = rowOf("appearance_view.timeline_time_basis");
    expect(
      basisRow.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("published");
    fireEvent.click(within(basisRow).getByText("fetched"));
    expect(setTimelineTimeBasisForView).toHaveBeenCalledWith(
      "notification",
      "fetched",
    );
    expect(screen.queryByText("appearance_view.timeline_collapse")).toBeNull();
  });

  it("切换视图自动收起「更多细节」", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    clickViewTab("notification");
    openDetails("notification");
    expect(screen.getByTestId("appearance-view-details-notification")).toBeTruthy();
    clickViewTab("article");
    expect(
      screen.queryByTestId("appearance-view-details-article"),
    ).toBeNull();
    clickViewTab("notification");
    expect(
      screen.queryByTestId("appearance-view-details-notification"),
    ).toBeNull();
  });

  it("文章面板：常驻布局 / 缺全文时自动抓取 / 已读判定；细节按布局收纳", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    // 默认文章（list）：常驻项
    const layoutRow = rowOf("appearance_view.article_layout");
    expect(within(layoutRow).getByText("list")).toBeTruthy();
    expect(within(layoutRow).getByText("inoreader")).toBeTruthy();
    expect(screen.getByText("appearance_view.fetch_readable")).toBeTruthy();
    expect(screen.getByText("appearance_view.read_decision")).toBeTruthy();

    // 细节默认收起：列表图片 / 摘要行数不在常驻里
    expect(screen.queryByText("appearance_reading.card_image")).toBeNull();
    expect(screen.queryByText("appearance_reading.preview_lines")).toBeNull();
    openDetails("article");
    expect(screen.getAllByText("appearance_reading.card_image")).toHaveLength(1);
    expect(screen.getAllByText("appearance_reading.preview_lines")).toHaveLength(1);
    expect(screen.getByText("appearance_view.article_push_direction")).toBeTruthy();
    expect(screen.getByText("appearance_view.article_cover_list")).toBeTruthy();
    // 非 Inoreader 不显示仅 Inoreader 生效的 4 项
    expect(screen.queryByText("appearance_view.article_pane_frame")).toBeNull();

    const articleViewBlock = layoutRow.parentElement as HTMLElement;
    expect(
      within(articleViewBlock).queryByText("appearance_reading.card_image"),
    ).not.toBeNull();
    expect(
      within(articleViewBlock).queryByText("appearance_reading.preview_lines"),
    ).not.toBeNull();
  });

  it("文章 · Inoreader 下细节出现行高 / 正文栏外框 / 移动端完整标题 / 行内快捷按钮", () => {
    uiOverride.articleLayout = "inoreader";
    render(<AppearanceSettings />);
    clickSubTab("views");
    expect(screen.queryByText("appearance_view.article_pane_frame")).toBeNull();
    openDetails("article");
    expect(screen.getByText("appearance_view.article_list_row_height")).toBeTruthy();
    expect(screen.getByText("appearance_view.article_mobile_full_title")).toBeTruthy();
    expect(screen.getByText("appearance_view.article_quick_actions")).toBeTruthy();
    const row = rowOf("appearance_view.article_pane_frame");
    for (const value of ["subtle", "none", "full"]) {
      expect(within(row).getByText(value)).toBeTruthy();
    }
    expect(
      row.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("subtle");
    fireEvent.click(within(row).getByText("full"));
    expect(setArticlePaneFrame).toHaveBeenCalledWith("full");
    // 非「传统三栏」不显示列表图片 / 摘要行数
    expect(screen.queryByText("appearance_reading.card_image")).toBeNull();
  });

  it("文章 · 非 Inoreader 布局不显示「正文栏外框」", () => {
    uiOverride.articleLayout = "list";
    render(<AppearanceSettings />);
    clickSubTab("views");
    openDetails("article");
    expect(screen.queryByText("appearance_view.article_pane_frame")).toBeNull();
  });

  it("「缺全文时自动抓取」只在文章视图出现，默认关，可写入", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    const rows = screen.getAllByText("appearance_view.fetch_readable");
    expect(rows).toHaveLength(1);
    const row = rowOf("appearance_view.fetch_readable");
    expect(within(row).queryByText("off")).not.toBeNull();
    fireEvent.click(within(row).getByText("on"));
    expect(setFetchReadableForView).toHaveBeenCalledWith("article", true);
    for (const view of ["picture", "notification", "social", "video", "podcast"]) {
      clickViewTab(view);
      expect(screen.queryByText("appearance_view.fetch_readable")).toBeNull();
    }
  });

  it("社交面板：「长贴自动展开」只在社交视图出现，默认关", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    clickViewTab("social");
    expect(screen.getAllByText("appearance_view.expand_long")).toHaveLength(1);
    const row = rowOf("appearance_view.expand_long");
    expect(
      row.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("off");
    fireEvent.click(within(row).getByText("on"));
    expect(setExpandLongForView).toHaveBeenCalledWith("social", true);
  });

  it("图片面板：布局 / 多图叠加 / 已读判定常驻；网格档不显示悬停大图细节", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    clickViewTab("picture");
    const pictureRow = rowOf("appearance_view.picture_layout");
    expect(within(pictureRow).getByText("grid")).toBeTruthy();
    expect(within(pictureRow).queryByText("hover")).toBeNull();
    expect(within(pictureRow).queryByText("wall")).toBeNull();
    expect(screen.queryByText("appearance_reading.card_image")).toBeNull();
    const row = rowOf("appearance_view.picture_multi_stack");
    expect(row.querySelector('[data-value="on"]')).not.toBeNull();
    fireEvent.click(within(row).getByText("off"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("pictureMultiStack", false);
    fireEvent.click(within(row).getByText("on"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("pictureMultiStack", true);
    // 网格档没有悬停大图细分项 → 不显示「更多细节」
    expect(
      screen.queryByTestId("appearance-view-details-toggle-picture"),
    ).toBeNull();
  });

  it("图片面板 · 悬停大图档：更多细节含行高 / 图片大小 / 多图切换 ×3", () => {
    uiOverride.pictureLayout = "hover";
    render(<AppearanceSettings />);
    clickSubTab("views");
    clickViewTab("picture");
    expect(screen.getByText("appearance_view.picture_layout")).toBeTruthy();
    expect(screen.queryByText("appearance_view.picture_multi_stack")).toBeNull();
    openDetails("picture");
    expect(screen.getByText("appearance_view.hover_row_height")).toBeTruthy();
    expect(screen.getByText("appearance_view.hover_image_size")).toBeTruthy();
    expect(screen.getByText("appearance_view.hover_multi_row_wheel")).toBeTruthy();
    expect(screen.getByText("appearance_view.hover_multi_float_wheel")).toBeTruthy();
    expect(screen.getByText("appearance_view.hover_multi_hswipe")).toBeTruthy();
    const row = rowOf("appearance_view.hover_multi_row_wheel");
    fireEvent.click(within(row).getByText("off"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("hoverMultiImage", {
      rowWheel: false,
      floatWheel: false,
      hSwipe: false,
    });
  });

  it("图片 · 照片墙档不显示「多图叠加」，也没有更多细节", () => {
    uiOverride.pictureLayout = "wall";
    render(<AppearanceSettings />);
    clickSubTab("views");
    clickViewTab("picture");
    expect(screen.queryByText("appearance_view.picture_multi_stack")).toBeNull();
    expect(
      screen.queryByTestId("appearance-view-details-toggle-picture"),
    ).toBeNull();
  });

  it("视频面板：布局常驻；每行视频数在更多细节里；横向列表时隐藏", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    clickViewTab("video");
    const layoutRow = rowOf("appearance_view.video_layout");
    expect(within(layoutRow).getByText("grid")).toBeTruthy();
    expect(within(layoutRow).getByText("list")).toBeTruthy();
    fireEvent.click(within(layoutRow).getByText("list"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("videoLayout", "list");

    expect(screen.queryByText("appearance_view.video_columns")).toBeNull();
    openDetails("video");
    const columnsRow = rowOf("appearance_view.video_columns");
    for (const value of ["auto", "2", "3", "4", "5", "6"]) {
      expect(within(columnsRow).getByText(value)).toBeTruthy();
    }
    fireEvent.click(within(columnsRow).getByText("5"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("videoColumns", 5);

    const columnsControl = segmentedControls.handlers.find(
      (handler) => handler.values.join(",") === "auto,2,3,4,5,6",
    );
    expect(columnsControl).toBeTruthy();
    columnsControl!.onChange("auto");
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("videoColumns", "auto");
    columnsControl!.onChange("9");
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("videoColumns", "auto");
    columnsControl!.onChange("oops");
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("videoColumns", "auto");
  });

  it("视频 · 横向列表布局下隐藏「每行视频数」，布局切换仍在", () => {
    uiOverride.videoLayout = "list";
    render(<AppearanceSettings />);
    clickSubTab("views");
    clickViewTab("video");
    expect(
      screen.queryByTestId("appearance-view-details-toggle-video"),
    ).toBeNull();
    expect(screen.queryByText("appearance_view.video_columns")).toBeNull();
    expect(screen.getByText("appearance_view.video_layout")).toBeTruthy();
  });

  it("视频与播客的「已读判定」五档，默认播完自动标已读，选项互不串视图", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    expect(screen.queryByText("appearance_view.mark_read_on_finish")).toBeNull();

    clickViewTab("video");
    const videoRow = rowOf("appearance_view.read_decision");
    for (const optionValue of [
      "manual",
      "clickOnly",
      "scrollPast",
      "onVisible",
      "onFinish",
    ]) {
      expect(within(videoRow).getAllByText(optionValue).length).toBeGreaterThan(0);
    }
    expect(within(videoRow).queryByText("inherit")).toBeNull();
    expect(videoRow.querySelector("[data-value]")?.getAttribute("data-value")).toBe(
      "onFinish",
    );
    fireEvent.click(within(videoRow).getByText("scrollPast"));
    expect(readDecisionState.setDecision).toHaveBeenCalledWith(
      "video",
      "scrollPast",
    );

    clickViewTab("podcast");
    const podcastRow = rowOf("appearance_view.read_decision");
    expect(podcastRow.querySelector("[data-value]")?.getAttribute("data-value")).toBe(
      "onFinish",
    );
    fireEvent.click(within(podcastRow).getByText("onVisible"));
    expect(readDecisionState.setDecision).toHaveBeenCalledWith(
      "podcast",
      "onVisible",
    );
    // 播客只有已读判定一张面板内容，无「更多细节」
    expect(
      screen.queryByTestId("appearance-view-details-toggle-podcast"),
    ).toBeNull();
  });

  it("按视图「已读判定」五个滚动类视图（含推荐）均为四档（无「跟随通用」）", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    for (const view of ["recommended", "article", "picture", "notification", "social"]) {
      clickViewTab(view);
      const row = rowOf("appearance_view.read_decision");
      for (const optionValue of ["manual", "clickOnly", "scrollPast", "onVisible"]) {
        expect(within(row).getAllByText(optionValue).length).toBeGreaterThan(0);
      }
      expect(within(row).queryByText("inherit")).toBeNull();
      expect(row.querySelector("[data-value]")?.getAttribute("data-value")).toBe(
        "clickOnly",
      );
    }
    // 推荐视图写入 recommended，不影响文章档
    clickViewTab("recommended");
    const recRow = rowOf("appearance_view.read_decision");
    fireEvent.click(within(recRow).getByText("scrollPast"));
    expect(readDecisionState.setDecision).toHaveBeenCalledWith(
      "recommended",
      "scrollPast",
    );
    clickViewTab("article");
    const articleRow = rowOf("appearance_view.read_decision");
    fireEvent.click(within(articleRow).getByText("scrollPast"));
    expect(readDecisionState.setDecision).toHaveBeenLastCalledWith(
      "article",
      "scrollPast",
    );
  });

  it("实验布局批：实验关闭时，文章布局只余常规两档、图片只余网格", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    const articleRow = rowOf("appearance_view.article_layout");
    expect(within(articleRow).getByText("list")).toBeTruthy();
    expect(within(articleRow).getByText("inoreader")).toBeTruthy();
    expect(within(articleRow).queryByText("rows")).toBeNull();
    expect(within(articleRow).queryByText("hover")).toBeNull();
    clickViewTab("picture");
    const pictureRow = rowOf("appearance_view.picture_layout");
    expect(within(pictureRow).getByText("grid")).toBeTruthy();
    expect(within(pictureRow).queryByText("hover")).toBeNull();
    expect(within(pictureRow).queryByText("wall")).toBeNull();
  });

  it("M1 回归：实验关闭时，即使当前正用着 hover/wall，选择器也不泄漏这两个实验入口", () => {
    uiOverride.articleLayout = "hover";
    uiOverride.pictureLayout = "wall";
    render(<AppearanceSettings />);
    clickSubTab("views");
    const articleRow = rowOf("appearance_view.article_layout");
    expect(within(articleRow).queryByText("hover")).toBeNull();
    expect(
      within(articleRow).getByRole("button", { name: "common.more_info" }),
    ).toBeTruthy();
    clickViewTab("picture");
    const pictureRow = rowOf("appearance_view.picture_layout");
    expect(within(pictureRow).queryByText("hover")).toBeNull();
    expect(within(pictureRow).queryByText("wall")).toBeNull();
    expect(
      within(pictureRow).getByRole("button", { name: "common.more_info" }),
    ).toBeTruthy();
  });

  it("实验布局批（正向）：总开关与对应子项都打开时，选择器出现 hover/wall 入口", () => {
    uiOverride.experimentalFeaturesEnabled = true;
    uiOverride.experimentalArticleHover = true;
    uiOverride.experimentalPictureHover = true;
    uiOverride.experimentalPictureWall = true;
    render(<AppearanceSettings />);
    clickSubTab("views");
    const articleRow = rowOf("appearance_view.article_layout");
    expect(within(articleRow).getByText("hover")).toBeTruthy();
    clickViewTab("picture");
    const pictureRow = rowOf("appearance_view.picture_layout");
    expect(within(pictureRow).getByText("hover")).toBeTruthy();
    expect(within(pictureRow).getByText("wall")).toBeTruthy();
  });

  it("分界限随机布局自动联动：外观设置不再暴露任何分界限开关或说明", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    for (const key of [
      "appearance_view.splitter_auto_title",
      "appearance_view.splitter_auto_note",
      "appearance_view.splitter_auto_hide",
      "appearance_view.show_splitter",
    ]) {
      expect(screen.queryAllByText(key)).toHaveLength(0);
    }
  });

  it("没有「切回列表 / 呈现方式」这类项（通知视图只有时间线一种形态）", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    clickViewTab("notification");
    for (const key of [
      "appearance_view.view_mode",
      "appearance_view.timeline_mode",
      "appearance_view.timeline_enabled",
    ]) {
      expect(screen.queryAllByText(key)).toHaveLength(0);
    }
  });

  it("阅读子标签：减少动态效果默认关，上方有下线提示和 Issue 链接", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    const row = rowOf("appearance_reading.reduce_motion");
    expect(within(row).queryByText("off")).not.toBeNull();
    fireEvent.click(within(row).getByText("on"));
    expect(setReduceMotion).toHaveBeenCalledWith(true);
    const link = screen.getByRole("link", {
      name: "appearance_reading.reduce_motion_deprecation_link",
    });
    expect(link.getAttribute("href")).toBe("https://github.com/kue02/Krss/issues");
    const hint = link.parentElement!;
    expect(hint.textContent).toBe(
      "appearance_reading.reduce_motion_deprecationappearance_reading.reduce_motion_deprecation_linkappearance_reading.reduce_motion_deprecation_suffix",
    );
    expect(
      hint.compareDocumentPosition(row) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
  });

  it("阅读子标签保留项落位：第一栏订阅外观 / 引文样式 / 代码块行号 / 内容区背景 / 未读标记", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    for (const key of [
      "appearance_reading.sidebar_feed_appearance",
      "appearance_reading.quote_style",
      "appearance_reading.code_line_numbers",
      "appearance_reading.unread_style",
      "appearance_reading.content_panel_background",
    ]) {
      expect(screen.getByText(key)).toBeTruthy();
    }
    // 这些保留项不随主题 / 视图子标签渲染
    clickSubTab("theme");
    expect(screen.queryByText("appearance_reading.quote_style")).toBeNull();
    clickSubTab("views");
    expect(screen.queryByText("appearance_reading.quote_style")).toBeNull();
  });

  it("「内容区白色背景」默认开，切到关写入 contentPanelBackground=false", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    const row = rowOf("appearance_reading.content_panel_background");
    expect(within(row).getByText("on")).toBeTruthy();
    fireEvent.click(within(row).getByText("off"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith(
      "contentPanelBackground",
      false,
    );
  });

  it("正文字体改为自托管管理入口，字号/行高等排版移入统一「编辑外观」编辑器", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    const manageRow = rowOf("appearance_reading.font_manage_title");
    expect(within(manageRow).getByText("appearance_reading.font_manage")).not.toBeNull();
    expect(screen.queryByText("appearance_reading.font_size")).toBeNull();
    expect(screen.queryByText("appearance_reading.line_height")).toBeNull();
    expect(screen.getByText("appearance_reading.role_editor_open")).not.toBeNull();
  });

  it("「文章目录」分组与「条目透明悬浮样式」已从设置里移除", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    expect(screen.queryByText("appearance_reading.group_toc")).toBeNull();
    expect(screen.queryByText("appearance_reading.toc_side")).toBeNull();
    expect(screen.queryByText("appearance_reading.transparent_entry_cards")).toBeNull();
  });

  it("新增「界面字体」设置：默认不显示恢复默认按钮，可切分别设置并写入界面字体键", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    const row = rowOf("appearance_reading.ui_font");
    expect(within(row).getByText("same")).toBeTruthy();
    expect(within(row).getByText("split")).toBeTruthy();
    expect(within(row).queryByLabelText("appearance_reading.role_reset")).toBeNull();
    fireEvent.click(within(row).getByText("split"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("uiFontFamily", "");
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("uiFontFamilyCjk", "");
  });

  it("界面字体修改过后才显示恢复默认按钮，点击写回默认", () => {
    uiOverride.uiFontFamily = "serif";
    render(<AppearanceSettings />);
    clickSubTab("reading");
    const row = rowOf("appearance_reading.ui_font");
    const reset = within(row).getByLabelText("appearance_reading.role_reset");
    fireEvent.click(reset);
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("uiFontFamily", "");
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("uiFontFamilyCjk", undefined);
  });

  it("界面字号改为比例预设（90%–150%）+ 可手动输入百分比", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    const row = rowOf("appearance_reading.ui_scale");
    for (const preset of ["0.9", "1", "1.1", "1.25", "1.5"]) {
      expect(within(row).getByText(preset)).toBeTruthy();
    }
    const input = within(row).getByRole("textbox");
    expect(input.getAttribute("value") ?? (input as HTMLInputElement).value).toContain(
      "100",
    );
    fireEvent.click(within(row).getByText("1.25"));
    expect(setUiScale).toHaveBeenCalledWith(1.25);
  });

  it("「进视口预载」与「预载并发数」设置项均已移除（并发固定为 5）", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    expect(screen.queryByText("appearance_reading.entry_prefetch")).toBeNull();
    expect(screen.queryByText("appearance_reading.entry_prefetch_concurrency")).toBeNull();
  });

  it("文章工具栏入口：拖拽排序 · N 项入口弹层，弹层内保留 11 项与恢复默认", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    expect(screen.getByText("appearance_reading.entry_toolbar_summary")).toBeTruthy();
    fireEvent.click(screen.getByTestId("appearance-toolbar-manage-button"));
    const modal = screen.getByTestId("appearance-toolbar-modal");
    expect(modal).toBeTruthy();
    for (const key of [
      "appearance_reading.entry_toolbar_item_star",
      "appearance_reading.entry_toolbar_item_appearance",
    ]) {
      expect(within(modal).getByText(key)).toBeTruthy();
    }
    expect(
      within(modal).getByText("appearance_reading.entry_toolbar_reset"),
    ).toBeTruthy();
    // 11 项都在，且每一项都保留「工具栏 / 更多 / 隐藏」三档去向
    const placementControls = modal.querySelectorAll("[data-value]");
    expect(placementControls).toHaveLength(11);
    for (const control of placementControls) {
      expect(within(control as HTMLElement).getByText("toolbar")).toBeTruthy();
      expect(within(control as HTMLElement).getByText("more")).toBeTruthy();
      expect(within(control as HTMLElement).getByText("hidden")).toBeTruthy();
    }
    fireEvent.click(screen.getByRole("button", { name: "actions.close" }));
    expect(screen.queryByTestId("appearance-toolbar-modal")).toBeNull();
  });

  it("分类视图入口行：一行「N 个分类 · 拖拽排序 / 隐藏」入口弹层编辑", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    const row = rowOf("settings.appearance_categories_summary");
    expect(
      within(row).getByTestId("appearance-category-manage-button"),
    ).toBeTruthy();
    // 入口弹层前不直接铺开 chips
    expect(screen.queryByTestId("appearance-category-list")).toBeNull();
    fireEvent.click(screen.getByTestId("appearance-category-manage-button"));
    expect(screen.getByTestId("appearance-category-modal")).toBeTruthy();
    expect(screen.getByTestId("appearance-category-list")).toBeTruthy();
    fireEvent.click(screen.getByText("actions.close"));
    expect(screen.queryByTestId("appearance-category-modal")).toBeNull();
  });

  function categoryTypes(): string[] {
    const list = screen.getByTestId("appearance-category-list");
    return Array.from(list.querySelectorAll("[data-type]")).map((el) =>
      el.getAttribute("data-type"),
    ) as string[];
  }

  it("分类视图默认 8 项：推荐最前、收藏最后，顺序与默认配置一致", () => {
    render(<AppearanceSettings />);
    openCategoryModal();
    expect(categoryTypes()).toEqual([
      "recommended",
      "article",
      "social",
      "picture",
      "video",
      "podcast",
      "notification",
      "favorites",
    ]);
  });

  it("按配置顺序渲染分类视图，被隐藏项进入隐藏区", () => {
    appearanceState.data = {
      contentTypes: ["video", "recommended", "favorites", "article"],
    };
    render(<AppearanceSettings />);
    openCategoryModal();
    expect(categoryTypes()).toEqual([
      "video",
      "recommended",
      "favorites",
      "article",
    ]);
    const hidden = screen.getByTestId("appearance-category-hidden");
    expect(
      Array.from(hidden.querySelectorAll("[data-type]")).map((el) =>
        el.getAttribute("data-type"),
      ) as string[],
    ).toEqual(["social", "picture", "podcast", "notification"]);
  });

  it("隐藏某一项后剩余顺序不乱，保存时携带剩余顺序", () => {
    vi.useFakeTimers();
    try {
      appearanceState.data = {
        contentTypes: [
          "recommended",
          "article",
          "social",
          "picture",
          "video",
          "podcast",
          "notification",
          "favorites",
        ],
      };
      render(<AppearanceSettings />);
      openCategoryModal();
      const list = screen.getByTestId("appearance-category-list");
      fireEvent.click(list.querySelector('[data-type="podcast"] button')!);
      vi.advanceTimersByTime(200);
      expect(updateAppearanceSettings).toHaveBeenCalledWith({
        contentTypes: [
          "recommended",
          "article",
          "social",
          "picture",
          "video",
          "notification",
          "favorites",
        ],
      });
    } finally {
      vi.useRealTimers();
    }
  });

  it("从隐藏区重新添加某一项，追加到末尾并保存", () => {
    vi.useFakeTimers();
    try {
      appearanceState.data = { contentTypes: ["article", "social"] };
      render(<AppearanceSettings />);
      openCategoryModal();
      const hidden = screen.getByTestId("appearance-category-hidden");
      fireEvent.click(hidden.querySelector('[data-type="podcast"]')!);
      vi.advanceTimersByTime(200);
      expect(updateAppearanceSettings).toHaveBeenCalledWith({
        contentTypes: ["article", "social", "podcast"],
      });
    } finally {
      vi.useRealTimers();
    }
  });

  it("分类视图至少保留 1 个：只剩 1 项时不显示隐藏按钮且提示保持", () => {
    appearanceState.data = { contentTypes: ["article"] };
    render(<AppearanceSettings />);
    openCategoryModal();
    const list = screen.getByTestId("appearance-category-list");
    expect(categoryTypes()).toEqual(["article"]);
    expect(list.querySelector('[data-type="article"] button')).toBeNull();
    expect(screen.getByText("settings.appearance_keep_one")).toBeTruthy();
  });

  it("重排链路 hook：保存顺序=界面顺序，隐藏剩余顺序不乱，重新添加追加末尾", () => {
    vi.useFakeTimers();
    try {
      const initial: AppearanceViewType[] = [
        "recommended",
        "article",
        "social",
        "picture",
        "video",
        "podcast",
        "notification",
        "favorites",
      ];
      const settings = { contentTypes: initial };
      const { result } = renderHook(() => useAppearanceViewOrder(settings));
      const reordered: AppearanceViewType[] = [
        "video",
        "recommended",
        "article",
        "social",
        "picture",
        "podcast",
        "notification",
        "favorites",
      ];
      act(() => result.current.handleReorder(reordered));
      vi.advanceTimersByTime(200);
      expect(updateAppearanceSettings).toHaveBeenLastCalledWith({
        contentTypes: reordered,
      });
      expect(result.current.orderedTypes).toEqual(reordered);

      act(() => result.current.handleRemoveType("podcast"));
      vi.advanceTimersByTime(200);
      expect(updateAppearanceSettings).toHaveBeenLastCalledWith({
        contentTypes: [
          "video",
          "recommended",
          "article",
          "social",
          "picture",
          "notification",
          "favorites",
        ],
      });
      expect(result.current.orderedTypes).toEqual([
        "video",
        "recommended",
        "article",
        "social",
        "picture",
        "notification",
        "favorites",
      ]);

      act(() => result.current.handleAddType("podcast"));
      vi.advanceTimersByTime(200);
      expect(updateAppearanceSettings).toHaveBeenLastCalledWith({
        contentTypes: [
          "video",
          "recommended",
          "article",
          "social",
          "picture",
          "notification",
          "favorites",
          "podcast",
        ],
      });
    } finally {
      vi.useRealTimers();
    }
  });

  it("分类 chips 轨道：箭头按可滚动方向显示、不拦截事件", () => {
    render(<AppearanceSettings />);
    openCategoryModal();
    const list = screen.getByTestId("appearance-category-list");
    Object.defineProperty(list, "scrollWidth", { value: 1000, configurable: true });
    Object.defineProperty(list, "clientWidth", { value: 400, configurable: true });
    fireEvent.scroll(list);
    const rightArrow = screen.getByTestId("appearance-category-arrow-right");
    expect(rightArrow.className).toContain("pointer-events-none");
    expect(screen.queryByTestId("appearance-category-arrow-left")).toBeNull();

    Object.defineProperty(list, "scrollLeft", { value: 300, configurable: true });
    fireEvent.scroll(list);
    expect(screen.getByTestId("appearance-category-arrow-left")).toBeTruthy();
    expect(screen.getByTestId("appearance-category-arrow-right")).toBeTruthy();

    Object.defineProperty(list, "scrollLeft", { value: 600, configurable: true });
    fireEvent.scroll(list);
    expect(screen.getByTestId("appearance-category-arrow-left")).toBeTruthy();
    expect(screen.queryByTestId("appearance-category-arrow-right")).toBeNull();
  });
});
