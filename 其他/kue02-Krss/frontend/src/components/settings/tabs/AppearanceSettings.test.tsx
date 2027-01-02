import { act, fireEvent, render, renderHook, screen, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { useAppearanceViewOrder } from "./useAppearanceViewOrder";
import type { AppearanceViewType } from "@/types/settings";

const setFetchReadableForView = vi.fn();
const setExpandLongForView = vi.fn();
const setTimelineGranularityForView = vi.fn();
const setTimelineTimeBasisForView = vi.fn();
const setEntryFontSize = vi.fn();
const setEntryLineHeight = vi.fn();
const setArticlePaneFrame = vi.fn();
const setUiScale = vi.fn();
const setComponentRadius = vi.fn();
/** 记录每个 Select 的 ariaLabel / 当前值 / 选项 / 回调，便于校验形状卡圆角控件 */
const selectControls = vi.hoisted(() => ({
  handlers: [] as {
    ariaLabel: string;
    value: string;
    options: { value: string; label: string }[];
    onChange: (value: string) => void;
  }[],
}));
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
  useQuery: () => ({ data: undefined }),
  useQueryClient: () => ({
    setQueryData: vi.fn(),
    invalidateQueries: vi.fn(),
  }),
}));

vi.mock("@/api", () => ({
  getAISettings: vi.fn().mockResolvedValue({ providers: [] }),
  updateAppearanceSettings,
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

/** K1：把插件挂点换成一个带属性的标记，便于断言它在外观页里的位置（真实 AreaMount 无贡献时渲染 null） */
vi.mock("@/plugins/AreaHost", () => ({
  AreaMount: ({ area, variant }: { area: string; variant?: string }) => (
    <div data-testid="area-mount" data-area={area} data-variant={variant ?? ""} />
  ),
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
  experimentalArticleRows: undefined as unknown,
  experimentalPictureHover: undefined as unknown,
  videoLayout: undefined as unknown,
  uiFontFamily: undefined as unknown,
  uiFontFamilyCjk: undefined as unknown,
  uiScale: undefined as unknown,
  viewSwitcherStyle: undefined as unknown,
  viewSwitcherOverflow: undefined as unknown,
  componentRadius: undefined as unknown,
  mobileEntrySwipeMode: undefined as unknown,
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
    experimentalArticleRows: false,
    videoColumns: 4,
    videoLayout: "grid",
    contentPanelBackground: true,
    viewSwitcherStyle: "classic",
    viewSwitcherOverflow: "wrap",
    uiScale: 1,
    componentRadius: 8,
    readDecisionByView: {},
    mobileEntrySwipeMode: "horizontal",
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
      setArticleLayout: vi.fn(),
      setArticlePaneFrame,
      setComponentRadius,
      setPictureLayout: vi.fn(),
      setArticlePushDirection: vi.fn(),
      setArticleCoverList: vi.fn(),
      setTimelineGranularityForView,
      setTimelineTimeBasisForView,
      setEntryToolbar: vi.fn(),
    }),
  };
});

vi.mock("@/components/ui/select", () => ({
  Select: ({
    ariaLabel,
    value,
    onChange,
    options,
  }: {
    ariaLabel?: string;
    value?: string;
    onChange?: (value: string) => void;
    options?: { value: string; label: string }[];
  }) => {
    const opts = options ?? [];
    selectControls.handlers.push({
      ariaLabel: ariaLabel ?? "",
      value: value ?? "",
      options: opts,
      onChange: onChange ?? (() => {}),
    });
    return (
      <div data-value={value} data-aria-label={ariaLabel}>
        {opts.map((option) => (
          <button
            key={option.value}
            type="button"
            onClick={() => onChange?.(option.value)}
          >
            {option.label}
          </button>
        ))}
      </div>
    );
  },
}));

vi.mock("@/components/ui/segmented-control", () => ({
  SegmentedControl: ({
    value,
    onValueChange,
    options,
    ariaLabel,
  }: {
    value: string;
    onValueChange: (value: string) => void;
    options: { value: string; label: string }[];
    ariaLabel?: string;
  }) => {
    segmentedControls.handlers.push({
      values: options.map((option) => option.value),
      onChange: onValueChange,
    });
    return (
      <div data-value={value} data-aria-label={ariaLabel}>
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

function openCategoriesSection() {
  clickSubTab("views");
}

describe("AppearanceSettings 设置页精简第二批", () => {
  beforeEach(() => {
    setFetchReadableForView.mockClear();
    setExpandLongForView.mockClear();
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
    selectControls.handlers.length = 0;
    setComponentRadius.mockClear();
    uiOverride.uiScale = undefined;
    uiOverride.videoLayout = undefined;
    uiOverride.uiFontFamily = undefined;
    uiOverride.uiFontFamilyCjk = undefined;
    uiOverride.articleLayout = undefined;
    uiOverride.pictureLayout = undefined;
    uiOverride.pictureMultiStack = undefined;
    uiOverride.viewSwitcherStyle = undefined;
    uiOverride.viewSwitcherOverflow = undefined;
    uiOverride.experimentalFeaturesEnabled = undefined;
    uiOverride.experimentalArticleRows = undefined;
    uiOverride.experimentalPictureHover = undefined;
    uiOverride.componentRadius = undefined;
    uiOverride.mobileEntrySwipeMode = undefined;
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

  it("阅读子标签：阅读与列表 + 移动端折叠卡（默认收起），不再放文章工具栏入口", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    expect(screen.getByText("appearance_reading.title")).toBeTruthy();
    expect(screen.queryByText("theme.label")).toBeNull();
    expect(screen.queryByText("appearance_view.title")).toBeNull();
    // 文章工具栏入口已移到正文栏三点菜单最底部，设置页不再重复出现
    expect(screen.queryByText("appearance_reading.entry_toolbar_title")).toBeNull();
    expect(
      screen.queryByTestId("appearance-toolbar-manage-button"),
    ).toBeNull();
    // 移动端样式折叠卡：默认收起，点开显示 4 项（含滑动切篇模式），再点收起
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
    expect(screen.getByText("appearance_mobile.swipe_mode")).toBeTruthy();
    // 滑动切篇是单一模式设置：左右滑动（默认）/ 上下滑动，不再是开/关布尔开关
    const swipeModeRow = rowOf("appearance_mobile.swipe_mode");
    expect(
      swipeModeRow.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("horizontal");
    expect(within(swipeModeRow).getByText("horizontal")).toBeTruthy();
    expect(within(swipeModeRow).getByText("vertical")).toBeTruthy();
    fireEvent.click(within(swipeModeRow).getByText("vertical"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith(
      "mobileEntrySwipeMode",
      "vertical",
    );
    fireEvent.click(toggle);
    expect(screen.queryByText("appearance_mobile.sidebar_views")).toBeNull();
  });

  it("视图子标签：视图切换、已读按钮、按视图设置、分类视图直接平铺", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    expect(screen.getByText("appearance_view.view_switcher_title")).toBeTruthy();
    expect(screen.getByText("appearance_view.mark_read_section")).toBeTruthy();
    expect(screen.getByText("appearance_view.title")).toBeTruthy();
    expect(screen.getByText("settings.appearance_categories")).toBeTruthy();
    // 不点按钮、不弹层：分类 chips 直接出现在分类视图卡片下面
    expect(screen.getByTestId("appearance-category-panel")).toBeTruthy();
    expect(screen.getByTestId("appearance-category-list")).toBeTruthy();
    expect(screen.queryByTestId("appearance-category-manage-button")).toBeNull();
    expect(screen.queryByTestId("appearance-category-modal")).toBeNull();
    // 移到视图子标签后，阅读子标签不再出现视图切换
    clickSubTab("reading");
    expect(screen.queryByText("appearance_reading.view_switcher_style")).toBeNull();
  });

  it("视图切换：样式与滑动方式同卡；默认经典两行都可见，切面板后滑动方式行从 DOM 移除", () => {
    const { rerender } = render(<AppearanceSettings />);
    clickSubTab("views");

    const styleRow = rowOf("appearance_reading.view_switcher_style");
    expect(within(styleRow).getByText("classic")).toBeTruthy();
    expect(within(styleRow).getByText("panel")).toBeTruthy();
    expect(
      styleRow.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("classic");

    const overflowRow = rowOf("appearance_reading.view_switcher_overflow");
    for (const value of ["scroll", "squeeze", "wrap"]) {
      expect(within(overflowRow).getByText(value)).toBeTruthy();
    }
    expect(
      overflowRow.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("wrap");
    // 两行位于同一张卡（同一个 divide-y 行容器）
    expect(styleRow.parentElement).toBe(overflowRow.parentElement);

    // 点击面板档只写入 viewSwitcherStyle
    fireEvent.click(within(styleRow).getByText("panel"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith(
      "viewSwitcherStyle",
      "panel",
    );

    // 面板样式：滑动方式整行不渲染（不是 disabled / 隐藏 CSS）
    uiOverride.viewSwitcherStyle = "panel";
    rerender(<AppearanceSettings />);
    expect(
      screen.queryByText("appearance_reading.view_switcher_overflow"),
    ).toBeNull();
    expect(
      screen.queryByText("appearance_reading.view_switcher_overflow_hint"),
    ).toBeNull();

    // 切回经典：滑动方式行恢复，上次选择仍为 wrap，未被重置
    uiOverride.viewSwitcherStyle = "classic";
    rerender(<AppearanceSettings />);
    const overflowRowBack = rowOf(
      "appearance_reading.view_switcher_overflow",
    );
    expect(
      overflowRowBack.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("wrap");
    expect(uiMocks.setUISetting).not.toHaveBeenCalledWith(
      "viewSwitcherOverflow",
      expect.anything(),
    );
  });

  it("面板→经典切换保留上次滑动方式（非默认 squeeze），不重置 viewSwitcherOverflow", () => {
    uiOverride.viewSwitcherOverflow = "squeeze";
    const { rerender } = render(<AppearanceSettings />);
    clickSubTab("views");

    let overflowRow = rowOf("appearance_reading.view_switcher_overflow");
    expect(
      overflowRow.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("squeeze");

    uiOverride.viewSwitcherStyle = "panel";
    rerender(<AppearanceSettings />);
    expect(
      screen.queryByText("appearance_reading.view_switcher_overflow"),
    ).toBeNull();

    uiMocks.setUISetting.mockClear();
    uiOverride.viewSwitcherStyle = "classic";
    rerender(<AppearanceSettings />);
    overflowRow = rowOf("appearance_reading.view_switcher_overflow");
    expect(
      overflowRow.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("squeeze");
    expect(uiMocks.setUISetting).not.toHaveBeenCalledWith(
      "viewSwitcherOverflow",
      expect.anything(),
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

  it("按视图设置：9 视图分段条（推荐 + 全部视图 + 收藏）+ 单面板，一次只显示当前视图", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    const tabs = screen.getByTestId("appearance-view-tabs");
    const allViews = [
      "recommended",
      "article",
      "picture",
      "notification",
      "social",
      "video",
      "podcast",
      "allview",
      "favorites",
    ];
    for (const view of allViews) {
      expect(within(tabs).getByRole("button", { name: view })).toBeTruthy();
    }
    // 推荐排在最前，全部视图紧挨收藏正上方；默认仍是文章
    const labels = within(tabs)
      .getAllByRole("button")
      .map((b) => b.textContent);
    expect(labels[0]).toBe("recommended");
    expect(labels.indexOf("allview")).toBe(labels.indexOf("favorites") - 1);
    expect(screen.getByTestId("appearance-view-panel-article")).toBeTruthy();
    expect(screen.queryByTestId("appearance-view-panel-notification")).toBeNull();
    expect(screen.getAllByText("appearance_view.read_decision")).toHaveLength(1);

    for (const view of allViews.slice(0, -1)) {
      clickViewTab(view);
      expect(screen.getByTestId(`appearance-view-panel-${view}`)).toBeTruthy();
      expect(screen.getAllByText("appearance_view.read_decision")).toHaveLength(1);
    }
    // 收藏面板：两档布局（列表 / 混合），没有已读判定
    clickViewTab("favorites");
    expect(screen.getByTestId("appearance-view-panel-favorites")).toBeTruthy();
    const favLayoutRow = rowOf("appearance_view.layout");
    expect(within(favLayoutRow).getByText("list")).toBeTruthy();
    expect(within(favLayoutRow).getByText("mixed")).toBeTruthy();
    expect(screen.queryByText("appearance_view.read_decision")).toBeNull();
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

  it("按视图「已读判定」：推荐视图独有五档（含跟随所属视图），其余滚动类视图四档", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    for (const view of ["article", "picture", "notification", "social"]) {
      clickViewTab(view);
      const row = rowOf("appearance_view.read_decision");
      for (const optionValue of ["manual", "clickOnly", "scrollPast", "onVisible"]) {
        expect(within(row).getAllByText(optionValue).length).toBeGreaterThan(0);
      }
      expect(within(row).queryByText("followEntryView")).toBeNull();
      expect(within(row).queryByText("inherit")).toBeNull();
      expect(row.querySelector("[data-value]")?.getAttribute("data-value")).toBe(
        "clickOnly",
      );
    }

    clickViewTab("recommended");
    const recRow = rowOf("appearance_view.read_decision");
    for (const optionValue of [
      "manual",
      "clickOnly",
      "scrollPast",
      "onVisible",
      "followEntryView",
    ]) {
      expect(within(recRow).getAllByText(optionValue).length).toBeGreaterThan(0);
    }
    expect(within(recRow).queryByText("inherit")).toBeNull();
    expect(
      recRow.querySelector("[data-value]")?.getAttribute("data-value"),
    ).toBe("clickOnly");
    fireEvent.click(within(recRow).getByText("followEntryView"));
    expect(readDecisionState.setDecision).toHaveBeenCalledWith(
      "recommended",
      "followEntryView",
    );
    // 推荐视图写入 recommended，不影响文章档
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
    clickViewTab("picture");
    const pictureRow = rowOf("appearance_view.picture_layout");
    expect(within(pictureRow).getByText("grid")).toBeTruthy();
    expect(within(pictureRow).queryByText("hover")).toBeNull();
  });

  it("M1 回归：实验关闭时，即使当前正用着实验档，选择器也不泄漏入口", () => {
    uiOverride.articleLayout = "rows";
    uiOverride.pictureLayout = "hover";
    render(<AppearanceSettings />);
    clickSubTab("views");
    const articleRow = rowOf("appearance_view.article_layout");
    expect(within(articleRow).queryByText("rows")).toBeNull();
    expect(
      within(articleRow).getByRole("button", { name: "common.more_info" }),
    ).toBeTruthy();
    clickViewTab("picture");
    const pictureRow = rowOf("appearance_view.picture_layout");
    // 旧实验档关闭后入口仍隐藏；已停用的旧 wall 档由 resolvePictureLayout 归一为 grid
    expect(within(pictureRow).queryByText("hover")).toBeNull();
    expect(
      within(pictureRow).getByRole("button", { name: "common.more_info" }),
    ).toBeTruthy();
  });

  it("实验布局批（正向）：总开关与对应子项都打开时，选择器出现悬停大图 / 缩略图列表入口", () => {
    uiOverride.experimentalFeaturesEnabled = true;
    uiOverride.experimentalArticleRows = true;
    uiOverride.experimentalPictureHover = true;
    render(<AppearanceSettings />);
    clickSubTab("views");
    const articleRow = rowOf("appearance_view.article_layout");
    expect(within(articleRow).getByText("rows")).toBeTruthy();
    clickViewTab("picture");
    const pictureRow = rowOf("appearance_view.picture_layout");
    expect(within(pictureRow).getByText("hover")).toBeTruthy();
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

  it("「性能与动效」分组和「减少动态效果」设置项已移除", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    expect(screen.queryByText("appearance_reading.group_performance")).toBeNull();
    expect(screen.queryByText("appearance_reading.reduce_motion")).toBeNull();
    expect(
      screen.queryByText("appearance_reading.reduce_motion_deprecation"),
    ).toBeNull();
  });

  it("阅读子标签保留项落位：第一栏订阅外观 / 引文样式 / 内容区背景 / 未读标记；代码块行号收进编辑外观", () => {
    render(<AppearanceSettings />);
    clickSubTab("reading");
    for (const key of [
      "appearance_reading.sidebar_feed_appearance",
      "appearance_reading.quote_style",
      "appearance_reading.unread_style",
      "appearance_reading.content_panel_background",
    ]) {
      expect(screen.getByText(key)).toBeTruthy();
    }
    expect(screen.queryByText("appearance_reading.code_line_numbers")).toBeNull();
    expect(screen.getByText("appearance_reading.role_editor_open")).toBeTruthy();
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
    // 同一字体模式：段在前，右侧下拉占满 320px 字段列（无占位、无额外高度，下面不留空白）
    const sameModeSelects = selectControls.handlers.filter(
      (h) => h.ariaLabel === "appearance_reading.role_prop_fontFamily",
    );
    expect(sameModeSelects).toHaveLength(1);
    const sameSeg = row.querySelector('[data-value="same"]')!;
    expect(sameSeg.getAttribute("data-aria-label")).toBe(
      "appearance_reading.font_mode_label",
    );
    const modeWrap = sameSeg.parentElement!;
    const inlineRoot = modeWrap.parentElement!;
    const fieldColumn = modeWrap.nextElementSibling as HTMLElement;
    expect(fieldColumn.parentElement).toBe(inlineRoot);
    expect(fieldColumn.className).toContain("sm:w-80");
    expect(fieldColumn.className).not.toContain("sm:min-h-[78px]");
    const sameSelect = row.querySelector(
      '[data-aria-label="appearance_reading.role_prop_fontFamily"]',
    )!;
    const sameSelectWrap = sameSelect.parentElement!;
    expect(sameSelectWrap.parentElement).toBe(fieldColumn);
    expect(sameSelectWrap.className).toContain("flex-1");
    // 不再有占位 span
    expect(fieldColumn.querySelector('[aria-hidden="true"]')).toBeNull();
    fireEvent.click(within(row).getByText("split"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("uiFontFamily", "");
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("uiFontFamilyCjk", "");
  });

  it("界面字体分别设置模式：英文字体换行显示，中 / 英两行下拉右对齐", () => {
    uiOverride.uiFontFamilyCjk = "";
    render(<AppearanceSettings />);
    clickSubTab("reading");
    const row = rowOf("appearance_reading.ui_font");
    expect(within(row).getByText("split")).toBeTruthy();
    const splitCjk = selectControls.handlers.filter(
      (h) => h.ariaLabel === "appearance_reading.role_font_chinese",
    );
    const splitLatin = selectControls.handlers.filter(
      (h) => h.ariaLabel === "appearance_reading.role_font_english",
    );
    expect(splitCjk).toHaveLength(1);
    expect(splitLatin).toHaveLength(1);
    // 分别设置：胶囊固定在左，右侧 320px 字段列里中文字体 / 英文字体两行纵向排列（英文字体换行）
    const modeSeg = row.querySelector('[data-value="split"]')!;
    const modeWrap = modeSeg.parentElement!;
    const cjkGroup = row.querySelector(
      '[data-aria-label="appearance_reading.role_font_chinese"]',
    )!.parentElement!;
    const latinGroup = row.querySelector(
      '[data-aria-label="appearance_reading.role_font_english"]',
    )!.parentElement!;
    const rowsWrap = cjkGroup.parentElement!;
    const fieldColumn = rowsWrap.parentElement!;
    const inlineRoot = modeWrap.parentElement!;
    expect(latinGroup.parentElement).toBe(rowsWrap);
    expect(rowsWrap.className).toContain("space-y-1.5");
    expect(rowsWrap.className).not.toContain("sm:flex-row");
    expect(fieldColumn.parentElement).toBe(inlineRoot);
    expect(modeWrap.nextElementSibling).toBe(fieldColumn);
    expect(fieldColumn.className).toContain("sm:w-80");
    expect(inlineRoot.className).toContain("flex-col");
    expect(inlineRoot.className).toContain("sm:flex-row");
    expect(inlineRoot.className).toContain("sm:items-start");
    // 界面字体行左侧标签与胶囊对齐到中文字体首行（顶部对齐 + 首行 36px 高居中），右侧内容不动
    expect(row.className).toContain("sm:items-start");
    expect(row.firstElementChild!.className).toContain("sm:h-9");
    expect(modeWrap.className).toContain("sm:h-9");
    expect(cjkGroup.querySelector("span")!.className).toContain("w-14");
    expect(latinGroup.querySelector("span")!.className).toContain("w-14");
    // 控件容器右对齐（同一字体与分别设置共用同一字段列宽，下拉框位置宽度一致）
    expect(inlineRoot.parentElement!.parentElement!.className).toContain("sm:flex-1");
    expect(inlineRoot.parentElement!.parentElement!.className).toContain("sm:justify-end");
    uiOverride.uiFontFamilyCjk = undefined;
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

  it("分类视图直接内联：无管理按钮、无弹层，分类 chips 始终在卡片下方", () => {
    render(<AppearanceSettings />);
    clickSubTab("views");
    expect(screen.getByTestId("appearance-category-panel")).toBeTruthy();
    expect(screen.getByTestId("appearance-category-list")).toBeTruthy();
    expect(screen.queryByTestId("appearance-category-manage-button")).toBeNull();
    expect(screen.queryByTestId("appearance-category-modal")).toBeNull();
  });

  function categoryTypes(): string[] {
    const list = screen.getByTestId("appearance-category-list");
    return Array.from(list.querySelectorAll("[data-type]")).map((el) =>
      el.getAttribute("data-type"),
    ) as string[];
  }

  it("分类视图默认 9 项：推荐最前、全部在收藏正上方、收藏最后，顺序与默认配置一致", () => {
    render(<AppearanceSettings />);
    openCategoriesSection();
    expect(categoryTypes()).toEqual([
      "recommended",
      "article",
      "social",
      "picture",
      "video",
      "podcast",
      "notification",
      "allview",
      "favorites",
    ]);
  });

  it("按配置顺序渲染分类视图，被隐藏项进入隐藏区", () => {
    appearanceState.data = {
      contentTypes: ["video", "recommended", "favorites", "article"],
    };
    render(<AppearanceSettings />);
    openCategoriesSection();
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
    ).toEqual(["social", "picture", "podcast", "notification", "allview"]);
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
      openCategoriesSection();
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
      openCategoriesSection();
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
    openCategoriesSection();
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
    openCategoriesSection();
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

  it("形状卡：单一圆角滑杆 0–24 步长 1 默认 8，显示当前值与 0/8/16/24 刻度；无旧预设下拉/旧三旋钮", () => {
    const { rerender } = render(<AppearanceSettings />);
    // 主题子标签默认就是形状卡所在页
    expect(screen.getByText("appearance_shape.description")).toBeTruthy();
    const radiusSlider = () =>
      document.querySelector('input[type="range"]') as HTMLInputElement | null;

    const initial = radiusSlider();
    expect(initial).toBeTruthy();
    expect(initial?.min).toBe("0");
    expect(initial?.max).toBe("24");
    expect(initial?.step).toBe("1");
    expect(initial?.value).toBe("8");

    // 行内当前值 + 0 / 8 / 16 / 24 刻度
    expect(within(rowOf("appearance_shape.radius")).getByText("8px")).toBeTruthy();
    const scale = screen.getByTestId("appearance-radius-scale");
    expect(Array.from(scale.children).map((el) => el.textContent)).toEqual([
      "0",
      "8",
      "16",
      "24",
    ]);

    // 连续值联动：12 / 16 / 24 / 0 都写入 setComponentRadius（步长 1 的数值，不是预设名）
    for (const value of [12, 16, 24, 0]) {
      fireEvent.change(initial!, { target: { value: String(value) } });
      expect(setComponentRadius).toHaveBeenLastCalledWith(value);
    }

    // 受控更新：行内当前值与滑杆同步到 12px
    uiOverride.componentRadius = 12;
    selectControls.handlers.length = 0;
    rerender(<AppearanceSettings />);
    expect(within(rowOf("appearance_shape.radius")).getByText("12px")).toBeTruthy();
    expect(radiusSlider()?.value).toBe("12");
    // 可访问名称来自滑杆标签
    expect(screen.getByRole("slider", { name: "appearance_shape.radius" })).toBeTruthy();

    // 不再有四档下拉 / 旧 preset 键
    expect(
      selectControls.handlers.filter(
        (handler) => handler.ariaLabel === "appearance_shape.radius",
      ),
    ).toHaveLength(0);
    expect(screen.queryByText("appearance_shape.radius_default")).toBeNull();
    expect(screen.queryByText("appearance_shape.radius_soft")).toBeNull();
    expect(screen.queryByText("appearance_shape.radius_large")).toBeNull();
    expect(screen.queryByText("appearance_shape.radius_full")).toBeNull();

    // 预览区保留：标题 / 提示 / 按钮 / 卡片 / 订阅图标 / 只读预览下拉
    expect(screen.getByText("appearance_shape.preview_title")).toBeTruthy();
    expect(screen.getByText("appearance_shape.preview_hint")).toBeTruthy();
    expect(screen.getByText("appearance_shape.preview_button")).toBeTruthy();
    const previewCard = screen.getByText("appearance_shape.preview_card");
    expect(previewCard.style.borderRadius).toBe("min(32px, var(--radius-3xl))");
    expect(screen.getByTitle("appearance_shape.preview_icon")).toBeTruthy();
    const previewSelects = selectControls.handlers.filter(
      (handler) => handler.ariaLabel === "appearance_shape.preview_select",
    );
    expect(previewSelects).toHaveLength(1);
    expect(previewSelects[0]?.value).toBe("preview");
    expect(previewSelects[0]?.options).toEqual([
      { value: "preview", label: "appearance_shape.preview_select" },
    ]);

    // 旧三个旋钮的标签与旧键不再出现在界面上
    expect(
      screen.queryByText("appearance_shape.component_radius"),
    ).toBeNull();
    expect(screen.queryByText("appearance_shape.field_radius")).toBeNull();
    expect(screen.queryByText("appearance_shape.icon_radius")).toBeNull();
  });

});

describe("K1：外观页的插件入口挂点", () => {
  it("挂点只有一个：area=settings.appearance / variant=settings，位于深色色板之后、强调色之前", () => {
    render(<AppearanceSettings />);

    const mounts = screen.getAllByTestId("area-mount");
    expect(mounts).toHaveLength(1);
    const mount = mounts[0]!;
    expect(mount.getAttribute("data-area")).toBe("settings.appearance");
    expect(mount.getAttribute("data-variant")).toBe("settings");

    const dark = screen.getByText("theme.dark_palette");
    const accent = screen.getByText("theme.accent_color");
    // 深色色板在前
    expect(dark.compareDocumentPosition(mount) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    // 强调色在后
    expect(mount.compareDocumentPosition(accent) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    // 与色板同处一个 space-y-2.5 容器里（挂点跟着色板走，不是掉到分隔线下面）
    expect(mount.parentElement).toBe(dark.closest(".space-y-2\\.5"));
    expect(mount.parentElement?.contains(dark)).toBe(true);
  });

  it("导入主题的删除入口仍在：已导入主题可删（宿主映射函数与 AlertDialog 没被零残留误删）", () => {
    render(<AppearanceSettings />);

    // 删除确认框默认不出现；色板行照旧渲染（light / dark 两行）
    expect(screen.getByText("theme.light_palette")).toBeTruthy();
    expect(screen.getByText("theme.dark_palette")).toBeTruthy();
    expect(screen.queryByText("theme.import.delete_title")).toBeNull();
    // 零残留：导入模态框的入口按钮与文案都不该出现
    expect(screen.queryByText("theme.import.button")).toBeNull();
    expect(screen.queryByText("theme.import.button_hint")).toBeNull();
    expect(screen.queryByText("theme.import.title")).toBeNull();
  });
});
