import { act, fireEvent, render, renderHook, screen, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { useAppearanceViewOrder } from "./useAppearanceViewOrder";
import type { AppearanceViewType } from "@/types/settings";

const setFetchReadableForView = vi.fn();
const setExpandLongForView = vi.fn();
const setReduceMotion = vi.fn();
const setTimelineGranularityForView = vi.fn();
const setTimelineCollapseForView = vi.fn();
const setTimelineTimeBasisForView = vi.fn();
const setEntryFontSize = vi.fn();
const setEntryLineHeight = vi.fn();
const setArticlePaneFrame = vi.fn();
const setUiScale = vi.fn();
const setEntryPrefetchConcurrency = vi.fn();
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
      notification: false,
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
    timelineCollapseByView: {
      article: "2",
      picture: "2",
      notification: "2",
      social: "2",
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
    viewSwitcherOverflow: "squeeze",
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
      setEntryPrefetchConcurrency,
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
      setTimelineCollapseForView,
      setTimelineTimeBasisForView,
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

describe("AppearanceSettings 按视图设置", () => {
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
    setEntryPrefetchConcurrency.mockClear();
    setTimelineGranularityForView.mockClear();
    setTimelineCollapseForView.mockClear();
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
  });

  it("六个内容类型（含社交媒体、视频与播客）各有一组按视图设置", () => {
    render(<AppearanceSettings />);

    const readRows = screen.getAllByText("appearance_view.read_decision");
    expect(readRows).toHaveLength(6);
  });

  it("视频视图有「每行视频数」设置（issue #11）", () => {
    render(<AppearanceSettings />);

    const columnsRow = rowOf("appearance_view.video_columns");
    for (const value of ["auto", "2", "3", "4", "5", "6"]) {
      expect(within(columnsRow).getByText(value)).toBeTruthy();
    }
    fireEvent.click(within(columnsRow).getByText("5"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("videoColumns", 5);

    // 写入 auto 或数字；越界/非数字都会经过 normalizeVideoColumns 回落为默认 auto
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

  it("新增全局「已读按钮」设置：全部已读 / 视区以上，切换写入 markReadAction", () => {
    render(<AppearanceSettings />);

    const row = rowOf("appearance_view.mark_read_action");
    expect(within(row).getByText("all")).toBeTruthy();
    expect(within(row).getByText("above")).toBeTruthy();

    fireEvent.click(within(row).getByText("above"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("markReadAction", "above");

    const control = segmentedControls.handlers.find(
      (handler) => handler.values.join(",") === "all,above",
    );
    expect(control).toBeTruthy();
    control!.onChange("all");
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("markReadAction", "all");
  });

  it("视频视图新增「布局」切换（网格 / 横向列表），切换写入 videoLayout", () => {
    render(<AppearanceSettings />);

    const layoutRow = rowOf("appearance_view.video_layout");
    expect(within(layoutRow).getByText("grid")).toBeTruthy();
    expect(within(layoutRow).getByText("list")).toBeTruthy();
    fireEvent.click(within(layoutRow).getByText("list"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("videoLayout", "list");
  });

  it("视频与播客的「已读判定」含手动/点开/滚出顶部/看到即已读/播完五档，默认播完自动标已读", () => {
    render(<AppearanceSettings />);

    // 独立的「播完自动标已读」开关行已并入「已读判定」
    expect(screen.queryByText("appearance_view.mark_read_on_finish")).toBeNull();
    const videoRow = rowOf("appearance_view.read_decision", 4);
    const podcastRow = rowOf("appearance_view.read_decision", 5);
    for (const optionValue of [
      "manual",
      "clickOnly",
      "scrollPast",
      "onVisible",
      "onFinish",
    ]) {
      expect(within(videoRow).getAllByText(optionValue).length).toBeGreaterThan(0);
      expect(within(podcastRow).getAllByText(optionValue).length).toBeGreaterThan(0);
    }
    expect(within(videoRow).queryByText("inherit")).toBeNull();
    expect(videoRow.querySelector("[data-value]")?.getAttribute("data-value")).toBe("onFinish");
    expect(podcastRow.querySelector("[data-value]")?.getAttribute("data-value")).toBe("onFinish");

    fireEvent.click(within(videoRow).getByText("scrollPast"));
    expect(readDecisionState.setDecision).toHaveBeenCalledWith("video", "scrollPast");
    fireEvent.click(within(podcastRow).getByText("onVisible"));
    expect(readDecisionState.setDecision).toHaveBeenCalledWith("podcast", "onVisible");
    fireEvent.click(within(videoRow).getByText("manual"));
    expect(readDecisionState.setDecision).toHaveBeenCalledWith("video", "manual");
    fireEvent.click(within(podcastRow).getByText("clickOnly"));
    expect(readDecisionState.setDecision).toHaveBeenCalledWith("podcast", "clickOnly");
  });

  it("横向列表布局下隐藏「每行视频数」，布局切换仍在", () => {
    uiOverride.videoLayout = "list";
    render(<AppearanceSettings />);

    expect(screen.queryByText("appearance_view.video_columns")).toBeNull();
    expect(screen.getByText("appearance_view.video_layout")).toBeTruthy();
  });

  it("「缺全文时自动抓取」只在文章视图出现（社交链接抓回的是登录墙），默认关", () => {
    render(<AppearanceSettings />);

    const rows = screen.getAllByText("appearance_view.fetch_readable");
    expect(rows).toHaveLength(1);

    const row = rowOf("appearance_view.fetch_readable");
    expect(within(row).queryByText("off")).not.toBeNull();
    fireEvent.click(within(row).getByText("on"));

    expect(setFetchReadableForView).toHaveBeenCalledWith("article", true);
  });

  it("「减少动态效果」默认关，可打开", () => {
    render(<AppearanceSettings />);

    const row = rowOf("appearance_reading.reduce_motion");
    expect(within(row).queryByText("off")).not.toBeNull();
    fireEvent.click(within(row).getByText("on"));

    expect(setReduceMotion).toHaveBeenCalledWith(true);
  });

  it("正文字体改为自托管管理入口，字号/行高等排版移入统一「编辑外观」编辑器", () => {
    render(<AppearanceSettings />);

    // 字体管理入口仍在「阅读与列表」：标题行 + 「管理字体」按钮
    const manageRow = rowOf("appearance_reading.font_manage_title");
    expect(
      within(manageRow).getByText("appearance_reading.font_manage"),
    ).not.toBeNull();

    // 老的「正文字号 / 行高」控件已并入统一编辑器，设置页不再单独出现
    expect(screen.queryByText("appearance_reading.font_size")).toBeNull();
    expect(screen.queryByText("appearance_reading.line_height")).toBeNull();

    // 「按角色精修」不再是内联大编辑器，而是一张预览卡 + 「编辑外观」按钮
    expect(
      screen.getByText("appearance_reading.role_editor_open"),
    ).not.toBeNull();
  });

  it("「文章目录」分组已从设置里移除（目录位置改由正文里的目录条自身控制）", () => {
    render(<AppearanceSettings />);

    expect(screen.queryByText("appearance_reading.group_toc")).toBeNull();
    expect(screen.queryByText("appearance_reading.toc_side")).toBeNull();
    expect(screen.queryByText("appearance_reading.toc_default")).toBeNull();
  });

  it("「列表图片」「摘要行数」挪进文章视图专属块（卡片分组不再出现，各只剩一处）", () => {
    render(<AppearanceSettings />);

    expect(screen.getAllByText("appearance_reading.card_image")).toHaveLength(1);
    expect(screen.getAllByText("appearance_reading.preview_lines")).toHaveLength(1);

    // 文章视图那组里应同时含 article_layout 与挪来的两项
    const articleViewRow = rowOf("appearance_view.article_layout");
    const articleViewBlock = articleViewRow.parentElement as HTMLElement;
    expect(
      within(articleViewBlock).queryByText("appearance_view.article_layout"),
    ).not.toBeNull();
    expect(
      within(articleViewBlock).queryByText("appearance_reading.card_image"),
    ).not.toBeNull();
    expect(
      within(articleViewBlock).queryByText("appearance_reading.preview_lines"),
    ).not.toBeNull();

    // 图片视图那组不该再出现这两项
    const pictureViewRow = rowOf("appearance_view.picture_layout");
    const pictureViewBlock = pictureViewRow.parentElement as HTMLElement;
    expect(
      within(pictureViewBlock).queryByText("appearance_reading.card_image"),
    ).toBeNull();
  });

  /**
   * 第十五批（15-5）：通知视图 = 时间线。设置里只有**粒度**与**折叠行数**两项 ——
   * 「通知视图只有时间线这一种模式」（用户拍板），所以**没有**「切回列表 / 形态」这一类开关。
   */
  it("通知视图有「时间粒度」四档，默认每小时", () => {
    render(<AppearanceSettings />);

    expect(screen.getAllByText("appearance_view.timeline_granularity")).toHaveLength(1);
    const row = rowOf("appearance_view.timeline_granularity");
    // 四档都在，默认选中「每小时」
    expect(row.querySelector("[data-value]")?.getAttribute("data-value")).toBe("hour");
    expect(within(row).getByText("minute")).not.toBeNull();
    expect(within(row).getByText("quarter")).not.toBeNull();
    expect(within(row).getByText("hour")).not.toBeNull();
    expect(within(row).getByText("day")).not.toBeNull();

    fireEvent.click(within(row).getByText("day"));
    expect(setTimelineGranularityForView).toHaveBeenCalledWith("notification", "day");
  });

  it("通知视图有「折叠行数」四档，默认 2 行", () => {
    render(<AppearanceSettings />);

    const row = rowOf("appearance_view.timeline_collapse");
    expect(row.querySelector("[data-value]")?.getAttribute("data-value")).toBe("2");
    expect(within(row).getByText("full")).not.toBeNull();

    fireEvent.click(within(row).getByText("full"));
    expect(setTimelineCollapseForView).toHaveBeenCalledWith("notification", "full");
  });

  /**
   * 26-2：通知视图时间线的时间基准 —— 紧挨「时间粒度」，两档：发布时间（默认 = 现状）/
   * 抓取时间（本机抓回 = 刷新批次）。
   */
  it("通知视图有「时间基准」两档，默认发布时间", () => {
    render(<AppearanceSettings />);

    expect(screen.getAllByText("appearance_view.timeline_time_basis")).toHaveLength(1);
    const row = rowOf("appearance_view.timeline_time_basis");
    // 两档都在，默认选中「发布时间」
    expect(row.querySelector("[data-value]")?.getAttribute("data-value")).toBe(
      "published",
    );
    expect(within(row).getByText("published")).not.toBeNull();
    expect(within(row).getByText("fetched")).not.toBeNull();

    fireEvent.click(within(row).getByText("fetched"));
    expect(setTimelineTimeBasisForView).toHaveBeenCalledWith(
      "notification",
      "fetched",
    );
  });

  it("「长贴自动展开」在社交与通知视图出现（文章/图片视图不显示），默认关", () => {
    render(<AppearanceSettings />);

    // 社交 + 通知各一行，文章/图片没有（视图顺序 article/picture/notification/social → 通知在前）
    expect(screen.getAllByText("appearance_view.expand_long")).toHaveLength(2);

    const row = rowOf("appearance_view.expand_long", 0);
    expect(row.querySelector("[data-value]")?.getAttribute("data-value")).toBe(
      "off",
    );
    fireEvent.click(within(row).getByText("on"));

    expect(setExpandLongForView).toHaveBeenCalledWith("notification", true);
  });

  it("粒度与折叠行数只出现在通知视图（其余视图不显示）", () => {
    render(<AppearanceSettings />);

    // 时间粒度 / 折叠行数 / 时间基准 只出现在通知视图那组
    expect(screen.getAllByText("appearance_view.timeline_granularity")).toHaveLength(1);
    expect(screen.getAllByText("appearance_view.timeline_collapse")).toHaveLength(1);
    expect(screen.getAllByText("appearance_view.timeline_time_basis")).toHaveLength(1);
  });

  it("没有「切回列表 / 呈现方式」这类项（通知视图只有时间线一种形态）", () => {
    render(<AppearanceSettings />);

    // 设置里任何把通知视图切回卡片列表的开关都不该存在
    for (const key of [
      "appearance_view.view_mode",
      "appearance_view.timeline_mode",
      "appearance_view.timeline_enabled",
    ]) {
      expect(screen.queryAllByText(key)).toHaveLength(0);
    }
  });

  it("按视图「已读判定」一行四档（无「跟随通用」），选「滚出顶部」写入该视图", () => {
    render(<AppearanceSettings />);

    // 滚动类视图四档：手动标记已读 / 点开才标已读（默认）/ 滚出顶部 / 看到即已读
    const firstRow = rowOf("appearance_view.read_decision");
    for (const optionValue of ["manual", "clickOnly", "scrollPast", "onVisible"]) {
      expect(within(firstRow).getAllByText(optionValue).length).toBeGreaterThan(0);
    }
    expect(within(firstRow).queryByText("inherit")).toBeNull();
    expect(firstRow.querySelector("[data-value]")?.getAttribute("data-value")).toBe("clickOnly");

    fireEvent.click(within(firstRow).getByText("scrollPast"));
    expect(readDecisionState.setDecision).toHaveBeenCalledWith(
      "article",
      "scrollPast",
    );

    fireEvent.click(within(firstRow).getByText("manual"));
    expect(readDecisionState.setDecision).toHaveBeenCalledWith("article", "manual");
  });


  it("实验布局批：实验关闭时，文章布局只余常规两档（传统三栏 / Inoreader列表）、图片选择器只余网格", () => {
    render(<AppearanceSettings />);

    const articleRow = rowOf("appearance_view.article_layout");
    expect(within(articleRow).getByText("list")).toBeTruthy();
    expect(within(articleRow).getByText("inoreader")).toBeTruthy();
    expect(within(articleRow).queryByText("rows")).toBeNull();
    expect(within(articleRow).queryByText("hover")).toBeNull();

    const pictureRow = rowOf("appearance_view.picture_layout");
    expect(within(pictureRow).getByText("grid")).toBeTruthy();
    expect(within(pictureRow).queryByText("hover")).toBeNull();
    expect(within(pictureRow).queryByText("wall")).toBeNull();
  });

  it("Inoreader 下出现「正文栏外框」三档（默认淡边框），选中即写入 articlePaneFrame", () => {
    uiOverride.articleLayout = "inoreader";
    try {
      render(<AppearanceSettings />);

      const row = rowOf("appearance_view.article_pane_frame");
      for (const optionValue of ["subtle", "none", "full"]) {
        expect(within(row).getByText(optionValue)).toBeTruthy();
      }
      expect(row.querySelector("[data-value]")?.getAttribute("data-value")).toBe(
        "subtle",
      );

      fireEvent.click(within(row).getByText("full"));
      expect(setArticlePaneFrame).toHaveBeenCalledWith("full");
    } finally {
      uiOverride.articleLayout = undefined;
    }
  });

  it("非 Inoreader 布局不显示「正文栏外框」", () => {
    uiOverride.articleLayout = "list";
    try {
      render(<AppearanceSettings />);
      expect(screen.queryByText("appearance_view.article_pane_frame")).toBeNull();
    } finally {
      uiOverride.articleLayout = undefined;
    }
  });

  it("M1 回归：实验关闭时，即使当前正用着 hover/wall，选择器也不泄漏这两个实验入口", () => {
    uiOverride.articleLayout = "hover";
    uiOverride.pictureLayout = "wall";
    try {
      render(<AppearanceSettings />);

      const articleRow = rowOf("appearance_view.article_layout");
      expect(within(articleRow).queryByText("hover")).toBeNull();
      // 当前正用着已停用的实验布局时，给出解释性提示（长说明收敛为标签旁的问号 Tooltip）
      expect(
        within(articleRow).getByRole("button", { name: "common.more_info" }),
      ).toBeTruthy();

      const pictureRow = rowOf("appearance_view.picture_layout");
      expect(within(pictureRow).queryByText("hover")).toBeNull();
      expect(within(pictureRow).queryByText("wall")).toBeNull();
      expect(
        within(pictureRow).getByRole("button", { name: "common.more_info" }),
      ).toBeTruthy();
    } finally {
      uiOverride.articleLayout = undefined;
      uiOverride.pictureLayout = undefined;
    }
  });

  it("实验布局批（正向）：总开关与对应子项都打开时，选择器出现 hover/wall 入口", () => {
    uiOverride.experimentalFeaturesEnabled = true;
    uiOverride.experimentalArticleHover = true;
    uiOverride.experimentalPictureHover = true;
    uiOverride.experimentalPictureWall = true;
    try {
      render(<AppearanceSettings />);

      const articleRow = rowOf("appearance_view.article_layout");
      expect(within(articleRow).getByText("hover")).toBeTruthy();

      const pictureRow = rowOf("appearance_view.picture_layout");
      expect(within(pictureRow).getByText("hover")).toBeTruthy();
      expect(within(pictureRow).getByText("wall")).toBeTruthy();
    } finally {
      uiOverride.experimentalFeaturesEnabled = undefined;
      uiOverride.experimentalArticleHover = undefined;
      uiOverride.experimentalPictureHover = undefined;
      uiOverride.experimentalPictureWall = undefined;
    }
  });

  it("按视图「已读判定」常显，不受已移除的通用总开关门控", () => {
    render(<AppearanceSettings />);

    expect(screen.getAllByText("appearance_view.read_decision")).toHaveLength(6);
  });

  it("分界限改为随布局自动联动：外观设置不再暴露任何分界限开关或说明（2026-11-25）", () => {
    render(<AppearanceSettings />);

    // 分界限已随布局自动联动，设置页不再有手动开关，也不再有说明文案。
    for (const key of [
      "appearance_view.splitter_auto_title",
      "appearance_view.splitter_auto_note",
      "appearance_view.splitter_auto_hide",
      "appearance_view.show_splitter",
    ]) {
      expect(screen.queryAllByText(key)).toHaveLength(0);
    }
  });

  it("新增「第三栏白色背景」设置：默认开，切到关写入 contentPanelBackground=false", () => {
    render(<AppearanceSettings />);

    const row = rowOf("appearance_reading.content_panel_background");
    expect(within(row).getByText("on")).toBeTruthy();
    fireEvent.click(within(row).getByText("off"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith(
      "contentPanelBackground",
      false,
    );
  });

  it("「视图切换样式」设置：经典/面板两档，默认选中经典，可切到面板（桌面与移动共用）", () => {
    render(<AppearanceSettings />);

    const row = rowOf("appearance_reading.view_switcher_style");
    expect(within(row).getByText("classic")).toBeTruthy();
    expect(within(row).getByText("panel")).toBeTruthy();
    expect(row.querySelector("[data-value]")?.getAttribute("data-value")).toBe(
      "classic",
    );
    fireEvent.click(within(row).getByText("panel"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith(
      "viewSwitcherStyle",
      "panel",
    );
  });

  it("新增「界面字体」设置：默认不显示恢复默认按钮，可切分别设置并写入界面字体键", () => {
    render(<AppearanceSettings />);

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

    const row = rowOf("appearance_reading.ui_font");
    const reset = within(row).getByLabelText("appearance_reading.role_reset");
    fireEvent.click(reset);
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("uiFontFamily", "");
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("uiFontFamilyCjk", undefined);
  });

  it("图片视图（网格档）新增「多图叠加」设置：默认开，切档写入 pictureMultiStack", () => {
    render(<AppearanceSettings />);

    const row = rowOf("appearance_view.picture_multi_stack");
    expect(row.querySelector('[data-value="on"]')).not.toBeNull();
    fireEvent.click(within(row).getByText("off"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith(
      "pictureMultiStack",
      false,
    );
    fireEvent.click(within(row).getByText("on"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith("pictureMultiStack", true);
  });

  it("照片墙档不显示「多图叠加」（只作用于网格/瀑布流档）", () => {
    uiOverride.pictureLayout = "wall";
    render(<AppearanceSettings />);

    expect(screen.queryByText("appearance_view.picture_multi_stack")).toBeNull();
  });

  function categoryTypes(): string[] {
    const list = screen.getByTestId("appearance-category-list");
    return Array.from(list.querySelectorAll("[data-type]")).map((el) =>
      el.getAttribute("data-type"),
    ) as string[];
  }

  it("分类视图默认 8 项：推荐最前、收藏最后，顺序与默认配置一致", () => {
    render(<AppearanceSettings />);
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

      // 拖拽重排：把 video 挪到最前，保存收到的就是重排后的界面顺序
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

      // 隐藏 podcast：剩余保持当前界面顺序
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

      // 从隐藏区重新添加：追加到末尾并保存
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
    const list = screen.getByTestId("appearance-category-list");
    // 模拟轨道可向右滚动：初始只出现右箭头
    Object.defineProperty(list, "scrollWidth", { value: 1000, configurable: true });
    Object.defineProperty(list, "clientWidth", { value: 400, configurable: true });
    fireEvent.scroll(list);
    const rightArrow = screen.getByTestId("appearance-category-arrow-right");
    expect(rightArrow.className).toContain("pointer-events-none");
    expect(screen.queryByTestId("appearance-category-arrow-left")).toBeNull();

    // 滚到中间：左右箭头都出现
    Object.defineProperty(list, "scrollLeft", { value: 300, configurable: true });
    fireEvent.scroll(list);
    expect(screen.getByTestId("appearance-category-arrow-left")).toBeTruthy();
    expect(screen.getByTestId("appearance-category-arrow-right")).toBeTruthy();

    // 滚到最右：左箭头保留、右箭头消失
    Object.defineProperty(list, "scrollLeft", { value: 600, configurable: true });
    fireEvent.scroll(list);
    expect(screen.getByTestId("appearance-category-arrow-left")).toBeTruthy();
    expect(screen.queryByTestId("appearance-category-arrow-right")).toBeNull();
  });

  it("「视图切换滑动方式」默认挤压，有滑动/挤压/换行三档，可切滑动与换行", () => {
    render(<AppearanceSettings />);
    const row = rowOf("appearance_reading.view_switcher_overflow");
    for (const optionValue of ["scroll", "squeeze", "wrap"]) {
      expect(within(row).getByText(optionValue)).toBeTruthy();
    }
    expect(row.querySelector("[data-value]")?.getAttribute("data-value")).toBe("squeeze");
    fireEvent.click(within(row).getByText("scroll"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith(
      "viewSwitcherOverflow",
      "scroll",
    );
    fireEvent.click(within(row).getByText("wrap"));
    expect(uiMocks.setUISetting).toHaveBeenCalledWith(
      "viewSwitcherOverflow",
      "wrap",
    );
  });
  it("界面字号改为比例预设（90%–150%）+ 可手动输入百分比", () => {
    render(<AppearanceSettings />);
    const row = rowOf("appearance_reading.ui_scale");
    for (const preset of ["0.9", "1", "1.1", "1.25", "1.5"]) {
      expect(within(row).getByText(preset)).toBeTruthy();
    }
    // 右侧是 HeroUI NumberField（百分比格式），可手动输入
    const input = within(row).getByRole("textbox");
    expect(input.getAttribute("value") ?? (input as HTMLInputElement).value).toContain(
      "100",
    );
    fireEvent.click(within(row).getByText("1.25"));
    expect(setUiScale).toHaveBeenCalledWith(1.25);
  });

  it("「进视口预载」设置项已移除，预载并发数仍保留且始终可见", () => {
    render(<AppearanceSettings />);
    expect(screen.queryByText("appearance_reading.entry_prefetch")).toBeNull();
    const row = rowOf("appearance_reading.entry_prefetch_concurrency");
    expect(within(row).getByText("3")).toBeTruthy();
    fireEvent.click(within(row).getByText("5"));
    expect(setEntryPrefetchConcurrency).toHaveBeenCalledWith(5);
  });
});;
