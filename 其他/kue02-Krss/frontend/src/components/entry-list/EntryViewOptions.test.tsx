import { useEffect, useState } from "react";
import { act, fireEvent, render, screen, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  ENTRY_VIEW_OPTIONS_PANEL_WIDTH,
  useEntryViewOptionsStore,
  type EntryViewOptionsView,
} from "@/stores/entry-view-options-store";
import { EntryViewOptions, EntryViewOptionsPanel } from "./EntryViewOptions";

/**
 * 条目栏「查看选项」面板：档位点选即生效、选中态高亮、文章视图独有「正文展现方式」
 * 区块（推入方向 + 覆盖开关）、关闭方式与样式约束。
 *
 * 第 3 轮起浮层宿主（EntryViewOptionsPanel）常驻 App 顶层、触发按钮只写 store +
 * 登记锚点；所以用例统一渲染「触发按钮 + 宿主」组合，并直接清 store 状态。
 * 设置读写全部打桩到 hook 层，不碰真实 localStorage / 服务端同步。
 */
const state = vi.hoisted(() => ({
  articleLayout: "list",
  notificationLayout: "timeline",
  pictureLayout: "grid",
  videoLayout: "grid",
  articlePushDirection: "right",
  articleCoverList: false,
  fetchReadableByView: { article: false } as Record<string, boolean>,
  expandLongByView: { social: false } as Record<string, boolean>,
  pictureMultiStack: false,
  hoverRowHeight: "compact",
  hoverImageSize: "small",
  hoverMultiImage: { rowWheel: true, floatWheel: false, hSwipe: false },
  recommendMediaInlineHeader: false,
  cardImageSize: "small",
  cardPreviewLines: 2,
  articleListRowHeight: "compact",
  articlePaneFrame: "subtle",
  articleMobileFullTitle: false,
  articleQuickActionMode: "expand",
  timelineSingleSideByView: {} as Record<string, boolean>,
  timelineGranularityByView: {} as Record<string, string>,
  timelineTimeBasisByView: {} as Record<string, string>,
  notificationBodyOnHover: false,
  videoColumns: "auto",
  experimentalFeaturesEnabled: false,
  experimentalPictureHover: false,
  experimentalArticleRows: false,
  language: "zh",
}));

const actions = vi.hoisted(() => ({
  setArticleLayout: vi.fn((layout: string) => {
    state.articleLayout = layout;
  }),
  setPictureLayout: vi.fn((layout: string) => {
    state.pictureLayout = layout;
  }),
  setArticlePushDirection: vi.fn((direction: string) => {
    state.articlePushDirection = direction;
  }),
  setArticleCoverList: vi.fn((cover: boolean) => {
    state.articleCoverList = cover;
  }),
  setFetchReadableForView: vi.fn((view: string, enabled: boolean) => {
    state.fetchReadableByView = { ...state.fetchReadableByView, [view]: enabled };
  }),
  setExpandLongForView: vi.fn((view: string, enabled: boolean) => {
    state.expandLongByView = { ...state.expandLongByView, [view]: enabled };
  }),
  setCardImageSize: vi.fn((size: string) => {
    state.cardImageSize = size;
  }),
  setCardPreviewLines: vi.fn((lines: number) => {
    state.cardPreviewLines = lines;
  }),
  setArticleListRowHeight: vi.fn((height: string) => {
    state.articleListRowHeight = height;
  }),
  setArticlePaneFrame: vi.fn((frame: string) => {
    state.articlePaneFrame = frame;
  }),
  setArticleMobileFullTitle: vi.fn((enabled: boolean) => {
    state.articleMobileFullTitle = enabled;
  }),
  setArticleQuickActionMode: vi.fn((mode: string) => {
    state.articleQuickActionMode = mode;
  }),
  setHoverRowHeight: vi.fn((height: string) => {
    state.hoverRowHeight = height;
  }),
  setHoverImageSize: vi.fn((size: string) => {
    state.hoverImageSize = size;
  }),
  setTimelineSingleSideForView: vi.fn((view: string, enabled: boolean) => {
    state.timelineSingleSideByView = {
      ...state.timelineSingleSideByView,
      [view]: enabled,
    };
  }),
  setTimelineGranularityForView: vi.fn((view: string, granularity: string) => {
    state.timelineGranularityByView = {
      ...state.timelineGranularityByView,
      [view]: granularity,
    };
  }),
  setTimelineTimeBasisForView: vi.fn((view: string, basis: string) => {
    state.timelineTimeBasisByView = {
      ...state.timelineTimeBasisByView,
      [view]: basis,
    };
  }),
}));

const readDecision = vi.hoisted(() => ({
  byView: {} as Record<string, string>,
  defaults: {} as Record<string, string>,
  setDecision: vi.fn((view: string, decision: string) => {
    readDecision.byView[view] = decision;
  }),
}));

const setUISetting = vi.hoisted(() =>
  vi.fn((key: string, value: unknown) => {
    if (key in state) {
      (state as Record<string, unknown>)[key] = value;
    }
  }),
);

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
    i18n: { language: state.language },
  }),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) => state[key as keyof typeof state],
  useUISettingActions: () => actions,
  setUISetting,
  resolvePictureLayout: (value: unknown) => (value === "hover" ? "hover" : "grid"),
  resolveExperimentalLayoutVisibility: (input: {
    experimentalFeaturesEnabled?: boolean;
    experimentalPictureHover?: boolean;
    experimentalArticleRows?: boolean;
  }) => ({
    articleRows: Boolean(
      input.experimentalFeaturesEnabled && input.experimentalArticleRows,
    ),
    pictureHover: Boolean(
      input.experimentalFeaturesEnabled && input.experimentalPictureHover,
    ),
  }),
}));

vi.mock("@/hooks/useReadDecisionSetting", () => ({
  useReadDecisionSetting: () => ({
    getDecision: (view: string) => readDecision.byView[view] ?? "clickOnly",
    setDecision: readDecision.setDecision,
  }),
}));

function OptionsHarness(props: {
  view: EntryViewOptionsView;
  current: string;
  order: readonly string[];
}) {
  return (
    <>
      <EntryViewOptions {...props} />
      <EntryViewOptionsPanel />
    </>
  );
}

function renderOptions(props: {
  view: EntryViewOptionsView;
  current: string;
  order: readonly string[];
}) {
  return render(<OptionsHarness {...props} />);
}

function openPanel() {
  fireEvent.click(screen.getByTestId("entry-view-options-trigger"));
  return screen.getByRole("dialog");
}

function resetState() {
  useEntryViewOptionsStore.getState().closePanel();
  state.articleLayout = "list";
  state.notificationLayout = "timeline";
  state.pictureLayout = "grid";
  state.videoLayout = "grid";
  state.articlePushDirection = "right";
  state.articleCoverList = false;
  state.fetchReadableByView = { article: false };
  state.expandLongByView = { social: false };
  state.pictureMultiStack = false;
  state.hoverRowHeight = "compact";
  state.hoverImageSize = "small";
  state.hoverMultiImage = { rowWheel: true, floatWheel: false, hSwipe: false };
  state.recommendMediaInlineHeader = false;
  state.cardImageSize = "small";
  state.cardPreviewLines = 2;
  state.articleListRowHeight = "compact";
  state.articlePaneFrame = "subtle";
  state.articleMobileFullTitle = false;
  state.articleQuickActionMode = "expand";
  state.timelineSingleSideByView = {};
  state.timelineGranularityByView = {};
  state.timelineTimeBasisByView = {};
  state.notificationBodyOnHover = false;
  state.videoColumns = "auto";
  state.experimentalFeaturesEnabled = false;
  state.experimentalPictureHover = false;
  state.experimentalArticleRows = false;
  readDecision.byView = {};
  state.language = "zh";
}

describe("EntryViewOptions · 布局档位", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    resetState();
  });

  it("文章视图：按 order 渲染档位，点选调用 setArticleLayout 且面板保持同一 DOM 不关闭", () => {
    const view = renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader", "rows"],
    });
    const dialog = openPanel();

    expect(within(dialog).getByTestId("view-option-list")).toBeTruthy();
    expect(within(dialog).getByTestId("view-option-inoreader")).toBeTruthy();
    expect(within(dialog).getByTestId("view-option-rows")).toBeTruthy();

    fireEvent.click(within(dialog).getByTestId("view-option-rows"));
    expect(actions.setArticleLayout).toHaveBeenCalledWith("rows");
    // 点选不关闭面板，也不换 DOM 节点
    expect(screen.getByRole("dialog")).toBe(dialog);
    // 设置变化后的重渲染（真实环境由 useUISettings 的 store 订阅触发）：选中态跟随、仍是同一面板
    view.rerender(
      <OptionsHarness
        view="article"
        current="rows"
        order={["list", "inoreader", "rows"]}
      />,
    );
    expect(screen.getByRole("dialog")).toBe(dialog);
    expect(
      within(dialog).getByTestId("view-option-rows").getAttribute("aria-pressed"),
    ).toBe("true");
  });

  it("order 过滤：实验档关闭时 rows 不出现", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    expect(within(dialog).queryByTestId("view-option-rows")).toBeNull();
    expect(within(dialog).getByTestId("view-option-inoreader")).toBeTruthy();
  });

  it("通知视图：点选写 notificationLayout，且不出现「正文展现方式」区块", () => {
    renderOptions({
      view: "notification",
      current: "timeline",
      order: ["timeline", "cards"],
    });
    const dialog = openPanel();
    expect(
      within(dialog).queryByRole("group", {
        name: "entry.view_options_article_display",
      }),
    ).toBeNull();

    fireEvent.click(within(dialog).getByTestId("view-option-cards"));
    expect(setUISetting).toHaveBeenCalledWith("notificationLayout", "cards");
    expect(screen.getByRole("dialog")).toBe(dialog);
  });

  it("图片视图：点选调用 setPictureLayout", () => {
    renderOptions({
      view: "picture",
      current: "grid",
      order: ["grid", "hover"],
    });
    const dialog = openPanel();
    fireEvent.click(within(dialog).getByTestId("view-option-hover"));
    expect(actions.setPictureLayout).toHaveBeenCalledWith("hover");
  });

  it("视频视图：点选归一后写 videoLayout", () => {
    renderOptions({
      view: "video",
      current: "grid",
      order: ["grid", "list"],
    });
    const dialog = openPanel();
    fireEvent.click(within(dialog).getByTestId("view-option-list"));
    expect(setUISetting).toHaveBeenCalledWith("videoLayout", "list");
  });

  it("当前档选中态：aria-pressed=true，其余为 false", () => {
    state.notificationLayout = "cards";
    renderOptions({
      view: "notification",
      current: "cards",
      order: ["timeline", "cards"],
    });
    const dialog = openPanel();
    expect(
      within(dialog).getByTestId("view-option-cards").getAttribute("aria-pressed"),
    ).toBe("true");
    expect(
      within(dialog)
        .getByTestId("view-option-timeline")
        .getAttribute("aria-pressed"),
    ).toBe("false");
  });
});

describe("EntryViewOptions · 正文展现方式（仅文章视图）", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    resetState();
  });

  it("分组标题用「正文展现方式」键，渲染四档推入方向，点选调用 setArticlePushDirection", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    const group = within(dialog).getByRole("group", {
      name: "entry.view_options_article_display",
    });
    expect(
      within(dialog).getByText("entry.view_options_article_display"),
    ).toBeTruthy();
    for (const direction of ["right", "bottom", "down", "none"]) {
      expect(
        within(group).getByTestId(`push-direction-${direction}`),
      ).toBeTruthy();
    }
    fireEvent.click(within(group).getByTestId("push-direction-bottom"));
    expect(actions.setArticlePushDirection).toHaveBeenCalledWith("bottom");
    expect(screen.getByRole("dialog")).toBe(dialog);
  });

  it("布局分组标题用「布局」键，不再出现旧的密度/打开文章键", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    expect(
      within(dialog).getByRole("group", { name: "entry.view_options_layout" }),
    ).toBeTruthy();
    expect(within(dialog).getByText("entry.view_options_layout")).toBeTruthy();
    expect(within(dialog).queryByText("entry.view_options_density")).toBeNull();
    expect(
      within(dialog).queryByText("entry.view_options_open_article"),
    ).toBeNull();
  });

  it("方向为「向下」时覆盖行保留占位但不可见、不可操作（高度不变）", () => {
    state.articlePushDirection = "down";
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    const row = within(dialog).getByTestId("entry-view-options-cover-row");
    expect(row.getAttribute("data-hidden")).toBe("true");
    expect(row.className).toContain("invisible");
    // aria-hidden + visibility:hidden：无障碍树与键盘 Tab 都不会到达开关
    expect(within(dialog).queryByRole("switch")).toBeNull();
  });

  it("其它方向：覆盖开关可见，切换调用 setArticleCoverList，面板不关闭", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    const row = within(dialog).getByTestId("entry-view-options-cover-row");
    expect(row.getAttribute("data-hidden")).toBe("false");
    const switchEl = within(dialog).getByRole("switch", {
      name: "appearance_view.article_cover_list",
    });
    fireEvent.click(switchEl);
    expect(actions.setArticleCoverList).toHaveBeenCalledWith(true);
    expect(screen.getByRole("dialog")).toBe(dialog);
  });

  it("非文章视图不渲染推入方向区块", () => {
    renderOptions({
      view: "picture",
      current: "grid",
      order: ["grid", "hover"],
    });
    const dialog = openPanel();
    expect(within(dialog).queryByTestId("push-direction-right")).toBeNull();
    expect(
      within(dialog).queryByTestId("entry-view-options-cover-row"),
    ).toBeNull();
  });
});

describe("EntryViewOptions · 关闭与样式约束", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    resetState();
  });

  it("不含「布局和外观…」底部入口", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    expect(
      within(dialog).queryByTestId("entry-view-options-open-settings"),
    ).toBeNull();
    expect(
      within(dialog).queryByText("entry.layout_and_appearance"),
    ).toBeNull();
  });

  it("选项卡片只靠边框表达选中态，不带 hover/transition/scale 等悬浮类", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    const activeCard = within(dialog).getByTestId("view-option-list");
    const inactiveCard = within(dialog).getByTestId("view-option-inoreader");
    const activeBox = activeCard.firstElementChild as HTMLElement;
    const inactiveBox = inactiveCard.firstElementChild as HTMLElement;

    expect(activeBox.className).toContain("border-primary");
    expect(inactiveBox.className).toContain("border-border/70");
    expect(activeBox.className).not.toContain("ring-primary");
    expect(activeBox.className).not.toContain("bg-primary/5");
    for (const box of [activeBox, inactiveBox]) {
      expect(box.className).not.toMatch(
        /hover:|group-hover:|transition|scale|translate|bg-background/,
      );
    }
    for (const card of [activeCard, inactiveCard]) {
      expect(card.className).not.toMatch(/hover:|transition|scale|translate/);
    }
    const directionCard = within(dialog).getByTestId("push-direction-right");
    expect(directionCard.className).not.toMatch(/hover:|transition|scale|translate/);
    expect(
      (directionCard.firstElementChild as HTMLElement).className,
    ).not.toMatch(/hover:|group-hover:|transition|scale|translate/);
  });

  it("尺寸：面板宽 300px、布局图示放大到 56×35、方向图示放大到 48×30", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader", "rows"],
    });
    const dialog = openPanel();
    expect(ENTRY_VIEW_OPTIONS_PANEL_WIDTH).toBe(300);
    expect(dialog.style.width).toBe("300px");
    const layoutThumb = within(dialog)
      .getByTestId("view-option-list")
      .querySelector("svg");
    expect(layoutThumb?.getAttribute("class")).toContain("h-[35px] w-14");
    const directionThumb = within(dialog)
      .getByTestId("push-direction-right")
      .querySelector("svg");
    expect(directionThumb?.getAttribute("class")).toContain("h-[30px] w-12");
    const layoutBox = within(dialog).getByTestId("view-option-list")
      .firstElementChild as HTMLElement;
    expect(layoutBox.className).toContain("h-14");
    const directionBox = within(dialog).getByTestId("push-direction-right")
      .firstElementChild as HTMLElement;
    expect(directionBox.className).toContain("h-12");
  });

  it("打开时按触发按钮 rect 记录 fixed 锚点，后续切选项不改坐标", () => {
    const getRect = vi
      .spyOn(HTMLElement.prototype, "getBoundingClientRect")
      .mockReturnValue({
        left: 120,
        bottom: 60,
        top: 30,
        right: 160,
        height: 30,
        width: 40,
        x: 120,
        y: 30,
        toJSON: () => ({}),
      } as DOMRect);
    try {
      renderOptions({
        view: "article",
        current: "list",
        order: ["list", "inoreader"],
      });
      const dialog = openPanel();
      expect(dialog.style.left).toBe("120px");
      expect(dialog.style.top).toBe("64px");
      fireEvent.click(within(dialog).getByTestId("view-option-inoreader"));
      const after = screen.getByRole("dialog");
      expect(after).toBe(dialog);
      expect(after.style.left).toBe("120px");
      expect(after.style.top).toBe("64px");
      expect(after.style.width).toBe("300px");
    } finally {
      getRect.mockRestore();
    }
  });

  it("锚点夹在视口内：触发按钮靠右时面板不溢出右边缘", () => {
    const getRect = vi
      .spyOn(HTMLElement.prototype, "getBoundingClientRect")
      .mockReturnValue({
        left: window.innerWidth - 20,
        bottom: 50,
        top: 20,
        right: window.innerWidth,
        height: 30,
        width: 40,
        x: window.innerWidth - 20,
        y: 20,
        toJSON: () => ({}),
      } as DOMRect);
    try {
      renderOptions({
        view: "article",
        current: "list",
        order: ["list", "inoreader"],
      });
      const dialog = openPanel();
      const expectedLeft = Math.max(
        8,
        window.innerWidth - ENTRY_VIEW_OPTIONS_PANEL_WIDTH - 8,
      );
      expect(dialog.style.left).toBe(`${expectedLeft}px`);
    } finally {
      getRect.mockRestore();
    }
  });

  it("Esc 关闭面板并把焦点还给触发按钮", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    fireEvent.keyDown(dialog, { key: "Escape" });
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(document.activeElement).toBe(
      screen.getByTestId("entry-view-options-trigger"),
    );
  });

  it("点击外部关闭面板；点击面板内部不关闭", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    fireEvent.pointerDown(dialog);
    expect(screen.getByRole("dialog")).toBe(dialog);
    fireEvent.pointerDown(document.body);
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("再次点击触发按钮关闭面板（外部点击监听不抢先关掉）", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const trigger = screen.getByTestId("entry-view-options-trigger");
    openPanel();
    fireEvent.pointerDown(trigger);
    fireEvent.click(trigger);
    expect(screen.queryByRole("dialog")).toBeNull();
  });
});

describe("EntryViewOptions · 宿主重挂保持与边界", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    resetState();
  });

  let remountHost: () => void = () => {};

  /** 模拟真实宿主：点选 setter 引发父级结构变化 → 触发按钮所在子树整棵卸载重挂 */
  function RemountHarness({
    view = "article",
    order,
  }: {
    view?: "article" | "notification";
    order: readonly string[];
  }) {
    const [inline, setInline] = useState(false);
    useEffect(() => {
      remountHost = () => setInline((value) => !value);
    });
    const current =
      view === "article"
        ? state.articleLayout
        : state.notificationLayout;
    return (
      <>
        <div key={inline ? "inline" : "columns"}>
          <EntryViewOptions view={view} current={current} order={order} />
        </div>
        <EntryViewOptionsPanel />
      </>
    );
  }

  it("点选布局后宿主重挂：面板是同一个 DOM，保持打开，选中态跟随新设置", () => {
    actions.setArticleLayout.mockImplementation((layout: string) => {
      state.articleLayout = layout;
      remountHost();
    });
    render(<RemountHarness order={["list", "inoreader"]} />);
    const dialog = openPanel();
    fireEvent.click(within(dialog).getByTestId("view-option-inoreader"));
    expect(actions.setArticleLayout).toHaveBeenCalledWith("inoreader");
    const same = screen.getByRole("dialog");
    expect(same).toBe(dialog);
    expect(
      within(same)
        .getByTestId("view-option-inoreader")
        .getAttribute("aria-pressed"),
    ).toBe("true");
  });

  it("宿主异步重挂（点击后约 20ms 才提交）：面板从头到尾不关闭、不重建", async () => {
    actions.setArticlePushDirection.mockImplementation((direction: string) => {
      state.articlePushDirection = direction;
      setTimeout(() => remountHost(), 20);
    });
    render(<RemountHarness order={["list", "inoreader"]} />);
    const dialog = openPanel();
    fireEvent.click(within(dialog).getByTestId("push-direction-down"));
    // 重挂前：面板仍在
    expect(screen.getByRole("dialog")).toBe(dialog);
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 60));
    });
    const same = screen.getByRole("dialog");
    expect(same).toBe(dialog);
    expect(
      within(same)
        .getByTestId("push-direction-down")
        .getAttribute("aria-pressed"),
    ).toBe("true");
    // 向下时覆盖行仍在 DOM 里占位（invisible），高度不变
    expect(
      within(same)
        .getByTestId("entry-view-options-cover-row")
        .getAttribute("data-hidden"),
    ).toBe("true");
  });

  it("切到其它视图：新视图触发按钮挂载时收掉旧视图面板，不误开", () => {
    const view = render(<RemountHarness order={["list", "inoreader"]} />);
    openPanel();
    view.rerender(
      <RemountHarness view="notification" order={["timeline", "cards"]} />,
    );
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("触发按钮真正卸载（无新实例接替）：孤儿清理超时后收掉面板", () => {
    vi.useFakeTimers();
    try {
      // 宿主单独挂（与 App 顶层宿主一致）：只卸载触发按钮，浮层宿主仍在页面
      const trigger = render(
        <EntryViewOptions
          view="article"
          current="list"
          order={["list", "inoreader"]}
        />,
      );
      render(<EntryViewOptionsPanel />);
      const dialog = openPanel();
      trigger.unmount();
      // 卸载瞬间面板仍在（布局重排重挂的交接窗口）
      expect(screen.getByRole("dialog")).toBe(dialog);
      act(() => {
        vi.advanceTimersByTime(399);
      });
      expect(screen.getByRole("dialog")).toBe(dialog);
      act(() => {
        vi.advanceTimersByTime(1);
      });
      expect(screen.queryByRole("dialog")).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });

  it("手动关闭后不残留：重挂同视图不会自动打开", () => {
    const view = renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    fireEvent.keyDown(dialog, { key: "Escape" });
    expect(screen.queryByRole("dialog")).toBeNull();
    view.rerender(
      <OptionsHarness
        view="article"
        current="inoreader"
        order={["list", "inoreader"]}
      />,
    );
    expect(screen.queryByRole("dialog")).toBeNull();
  });

  it("当前档不在 order 里：没有选中态，其它可见档仍可点选生效", () => {
    state.articleLayout = "rows";
    renderOptions({
      view: "article",
      current: "rows",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    const layoutButtons = ["view-option-list", "view-option-inoreader"].map(
      (id) => within(dialog).getByTestId(id),
    );
    expect(
      layoutButtons.filter(
        (btn) => btn.getAttribute("aria-pressed") === "true",
      ),
    ).toHaveLength(0);
    fireEvent.click(within(dialog).getByTestId("view-option-inoreader"));
    expect(actions.setArticleLayout).toHaveBeenCalledWith("inoreader");
  });

  it("选项组带可访问名（role=group），按钮用 aria-pressed 而非 radio", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    expect(
      within(dialog).getByRole("group", { name: "entry.view_options_layout" }),
    ).toBeTruthy();
    expect(
      within(dialog).getByRole("group", {
        name: "entry.view_options_article_display",
      }),
    ).toBeTruthy();
    expect(within(dialog).queryByRole("radio")).toBeNull();
  });
});

describe("EntryViewOptions · 视图标签与按视图设置", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    resetState();
  });

  it("英文 locale 下 9 个视图标签为 3 列网格，避免 300px 面板内横向溢出", () => {
    state.language = "en";
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    const tablist = within(dialog).getByRole("tablist", {
      name: "entry.view_options_switch_view",
    });
    expect(tablist.className).toContain("grid-cols-3");
    expect(tablist.className).not.toContain("[&>button]:flex-1");
    expect(within(tablist).getAllByRole("tab")).toHaveLength(9);
  });

  it("中文 locale 下 9 个视图标签同样用 3 列网格（300px 放不下一行）", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    const tablist = within(dialog).getByRole("tablist", {
      name: "entry.view_options_switch_view",
    });
    expect(tablist.className).toContain("grid-cols-3");
    expect(tablist.className).not.toContain("[&>button]:flex-1");
    expect(within(tablist).getAllByRole("tab")).toHaveLength(9);
  });

  it("顶部提供 9 个视图标签；切换标签显示对应视图的布局与设置，面板不关闭也不换 DOM", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    const tablist = within(dialog).getByRole("tablist", {
      name: "entry.view_options_switch_view",
    });
    const tabs = within(tablist).getAllByRole("tab");
    expect(tabs).toHaveLength(9);
    expect(
      within(tablist).getByRole("tab", {
        name: "appearance_view.view_tab_article",
      }).getAttribute("aria-selected"),
    ).toBe("true");

    // 切到图片视图：布局卡换成图片档位，文章专属的推入方向消失，显示图片视图设置
    fireEvent.click(
      within(tablist).getByRole("tab", {
        name: "appearance_view.view_tab_picture",
      }),
    );
    expect(screen.getByRole("dialog")).toBe(dialog);
    expect(within(dialog).getByTestId("view-option-grid")).toBeTruthy();
    expect(within(dialog).queryByTestId("push-direction-right")).toBeNull();
    expect(within(dialog).getByText("appearance_view.picture_multi_stack")).toBeTruthy();
    expect(within(dialog).getByRole("tablist", { name: "appearance_view.read_decision" })).toBeTruthy();

    // 切到播客视图：没有布局档位与专属设置，只保留已读判定
    fireEvent.click(
      within(tablist).getByRole("tab", {
        name: "appearance_view.view_tab_podcast",
      }),
    );
    expect(
      within(dialog).queryByRole("group", { name: "entry.view_options_layout" }),
    ).toBeNull();
    expect(within(dialog).getByRole("tablist", { name: "appearance_view.read_decision" })).toBeTruthy();
    // 播客的已读判定含「播完自动标已读」
    fireEvent.click(
      within(dialog).getByRole("tab", { name: "appearance_view.read_decision_onFinish" }),
    );
    expect(readDecision.setDecision).toHaveBeenCalledWith("podcast", "onFinish");
  });

  it("推荐视图：媒体布局切换写入 recommendMediaInlineHeader，并带已读判定", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    const tablist = within(dialog).getByRole("tablist", {
      name: "entry.view_options_switch_view",
    });
    fireEvent.click(
      within(tablist).getByRole("tab", {
        name: "appearance_view.view_tab_recommended",
      }),
    );
    // 推荐视图现在提供「布局 → 混合布局」（单档）
    expect(
      within(dialog).getByRole("group", { name: "entry.view_options_layout" }),
    ).toBeTruthy();
    expect(within(dialog).getByTestId("view-option-mixed")).toBeTruthy();
    fireEvent.click(
      within(dialog).getByRole("tab", {
        name: "appearance_view.recommend_media_layout_right",
      }),
    );
    expect(setUISetting).toHaveBeenCalledWith("recommendMediaInlineHeader", true);
    expect(
      within(dialog).getByRole("tab", {
        name: "appearance_view.read_decision_followEntryView",
      }),
    ).toBeTruthy();
  });

  it("全部视图：布局为唯一档「混合布局」，并带已读判定（含跟随所属视图）", () => {
    renderOptions({ view: "allview", current: "mixed", order: ["mixed"] });
    const dialog = openPanel();
    expect(
      within(dialog).getByRole("group", { name: "entry.view_options_layout" }),
    ).toBeTruthy();
    expect(within(dialog).getByTestId("view-option-mixed")).toBeTruthy();
    expect(
      within(dialog).getByRole("tab", {
        name: "appearance_view.read_decision_followEntryView",
      }),
    ).toBeTruthy();
  });

  it("收藏视图：布局两档（列表 / 混合），点「混合布局」写入 favoritesLayout，且无已读判定", () => {
    renderOptions({
      view: "favorites",
      current: "list",
      order: ["list", "mixed"],
    });
    const dialog = openPanel();
    expect(
      within(dialog).getByRole("group", { name: "entry.view_options_layout" }),
    ).toBeTruthy();
    fireEvent.click(within(dialog).getByTestId("view-option-mixed"));
    expect(setUISetting).toHaveBeenCalledWith("favoritesLayout", "mixed");
    expect(
      within(dialog).queryByRole("tablist", {
        name: "appearance_view.read_decision",
      }),
    ).toBeNull();
  });

  it("文章视图（列表布局）：展示可读正文抓取、配图/摘要行数，切换即写回设置", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader", "rows"],
    });
    const dialog = openPanel();
    expect(within(dialog).getByText("appearance_view.fetch_readable")).toBeTruthy();
    expect(within(dialog).getByText("appearance_reading.card_image")).toBeTruthy();
    expect(within(dialog).getByText("appearance_reading.preview_lines")).toBeTruthy();

    fireEvent.click(
      within(dialog).getByRole("tab", { name: "appearance_view.on" }),
    );
    expect(actions.setFetchReadableForView).toHaveBeenCalledWith("article", true);

    fireEvent.click(
      within(dialog).getByRole("tab", { name: "appearance_reading.card_image_large" }),
    );
    expect(actions.setCardImageSize).toHaveBeenCalledWith("large");

    const previewGroup = within(dialog).getByRole("tablist", {
      name: "appearance_reading.preview_lines",
    });
    fireEvent.click(
      within(previewGroup).getByRole("tab", { name: "3" }),
    );
    expect(actions.setCardPreviewLines).toHaveBeenCalledWith(3);
  });

  it("文章视图（Inoreader 列表布局）：展示行高、正文面板边框、移动端完整标题、快捷操作", () => {
    state.articleLayout = "inoreader";
    renderOptions({
      view: "article",
      current: "inoreader",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    expect(within(dialog).getByText("appearance_view.article_list_row_height")).toBeTruthy();
    expect(within(dialog).getByText("appearance_view.article_pane_frame")).toBeTruthy();
    expect(within(dialog).getByText("appearance_view.article_mobile_full_title")).toBeTruthy();
    expect(within(dialog).getByText("appearance_view.article_quick_actions")).toBeTruthy();
    expect(within(dialog).queryByText("appearance_reading.card_image")).toBeNull();

    fireEvent.click(
      within(dialog).getByRole("tab", {
        name: "appearance_view.article_list_row_height_comfortable",
      }),
    );
    expect(actions.setArticleListRowHeight).toHaveBeenCalledWith("comfortable");
    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.article_pane_frame",
        }),
      ).getByRole("tab", { name: "appearance_view.article_pane_frame_full" }),
    );
    expect(actions.setArticlePaneFrame).toHaveBeenCalledWith("full");
    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.article_mobile_full_title",
        }),
      ).getByRole("tab", { name: "appearance_view.on" }),
    );
    expect(actions.setArticleMobileFullTitle).toHaveBeenCalledWith(true);
    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.article_quick_actions",
        }),
      ).getByRole("tab", { name: "appearance_view.article_quick_actions_hover" }),
    );
    expect(actions.setArticleQuickActionMode).toHaveBeenCalledWith("hover");
  });

  it("通知视图：时间线单侧、正文、时间粒度与时间基准全部在浮层内可设", () => {
    renderOptions({
      view: "notification",
      current: "timeline",
      order: ["timeline", "cards"],
    });
    const dialog = openPanel();
    expect(within(dialog).getByText("appearance_view.timeline_single_side")).toBeTruthy();
    expect(within(dialog).getByText("appearance_view.notification_body")).toBeTruthy();
    expect(within(dialog).getByText("appearance_view.timeline_granularity")).toBeTruthy();
    expect(within(dialog).getByText("appearance_view.timeline_time_basis")).toBeTruthy();

    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.timeline_single_side",
        }),
      ).getByRole("tab", { name: "appearance_view.off" }),
    );
    expect(actions.setTimelineSingleSideForView).toHaveBeenCalledWith(
      "notification",
      false,
    );
    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.notification_body",
        }),
      ).getByRole("tab", { name: "appearance_view.notification_body_hover" }),
    );
    expect(setUISetting).toHaveBeenCalledWith("notificationBodyOnHover", true);
    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.timeline_granularity",
        }),
      ).getByRole("tab", { name: "appearance_view.timeline_granularity_day" }),
    );
    expect(actions.setTimelineGranularityForView).toHaveBeenCalledWith(
      "notification",
      "day",
    );
    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.timeline_time_basis",
        }),
      ).getByRole("tab", { name: "appearance_view.timeline_time_basis_fetched" }),
    );
    expect(actions.setTimelineTimeBasisForView).toHaveBeenCalledWith(
      "notification",
      "fetched",
    );
  });

  it("图片视图（宫格布局）：展示多图叠放开关；切到悬停布局展示行高/图大小/多图范围", () => {
    state.experimentalFeaturesEnabled = true;
    state.experimentalPictureHover = true;
    renderOptions({
      view: "picture",
      current: "grid",
      order: ["grid", "hover"],
    });
    const dialog = openPanel();
    expect(within(dialog).getByText("appearance_view.picture_multi_stack")).toBeTruthy();
    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.picture_multi_stack",
        }),
      ).getByRole("tab", { name: "appearance_view.on" }),
    );
    expect(setUISetting).toHaveBeenCalledWith("pictureMultiStack", true);
    // 宫格布局下不显示悬停布局的设置
    expect(within(dialog).queryByText("appearance_view.hover_row_height")).toBeNull();

    fireEvent.click(within(dialog).getByTestId("view-option-hover"));
    expect(actions.setPictureLayout).toHaveBeenCalledWith("hover");
  });

  it("图片视图（悬停布局）：展示行高、图大小与多图范围三个开关", () => {
    state.experimentalFeaturesEnabled = true;
    state.experimentalPictureHover = true;
    state.pictureLayout = "hover";
    renderOptions({
      view: "picture",
      current: "hover",
      order: ["grid", "hover"],
    });
    const dialog = openPanel();
    expect(within(dialog).getByText("appearance_view.hover_row_height")).toBeTruthy();
    expect(within(dialog).getByText("appearance_view.hover_image_size")).toBeTruthy();
    expect(within(dialog).getByText("appearance_view.hover_multi_scope")).toBeTruthy();
    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.hover_row_height",
        }),
      ).getByRole("tab", { name: "appearance_view.hover_row_height_comfortable" }),
    );
    expect(actions.setHoverRowHeight).toHaveBeenCalledWith("comfortable");
    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.hover_multi_float_wheel",
        }),
      ).getByRole("tab", { name: "appearance_view.on" }),
    );
    expect(setUISetting).toHaveBeenCalledWith("hoverMultiImage", {
      rowWheel: true,
      floatWheel: true,
      hSwipe: false,
    });
  });

  it("社交视图：展开长文开关；视频视图：网格布局时可设每行视频数，列表布局时隐藏", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader"],
    });
    const dialog = openPanel();
    const tablist = within(dialog).getByRole("tablist", {
      name: "entry.view_options_switch_view",
    });

    fireEvent.click(
      within(tablist).getByRole("tab", {
        name: "appearance_view.view_tab_social",
      }),
    );
    expect(within(dialog).getByText("appearance_view.expand_long")).toBeTruthy();
    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.expand_long",
        }),
      ).getByRole("tab", { name: "appearance_view.on" }),
    );
    expect(actions.setExpandLongForView).toHaveBeenCalledWith("social", true);

    fireEvent.click(
      within(tablist).getByRole("tab", {
        name: "appearance_view.view_tab_video",
      }),
    );
    expect(within(dialog).getByText("appearance_view.video_columns")).toBeTruthy();
    fireEvent.click(
      within(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.video_columns",
        }),
      ).getByRole("tab", { name: "appearance_view.video_columns_3" }),
    );
    expect(setUISetting).toHaveBeenCalledWith("videoColumns", 3);

    // 把视频布局设为列表，再回视频视图：列数设置应隐藏
    fireEvent.click(
      within(tablist).getByRole("tab", {
        name: "appearance_view.view_tab_article",
      }),
    );
    state.videoLayout = "list";
    fireEvent.click(
      within(tablist).getByRole("tab", {
        name: "appearance_view.view_tab_video",
      }),
    );
    expect(within(dialog).queryByText("appearance_view.video_columns")).toBeNull();
  });
});

describe("EntryViewOptions · 全视图入口与默认标签", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    resetState();
  });

  const ALL_VIEWS: EntryViewOptionsView[] = [
    "recommended",
    "allview",
    "article",
    "picture",
    "notification",
    "social",
    "video",
    "podcast",
    "favorites",
  ];
  const LAYOUT_VIEWS: EntryViewOptionsView[] = [
    "recommended",
    "allview",
    "article",
    "notification",
    "picture",
    "video",
    "favorites",
  ];

  it.each(ALL_VIEWS)(
    "%s 视图：触发按钮可打开面板，默认标签落在当前视图",
    (view) => {
      renderOptions({ view, current: "", order: [] });
      const dialog = openPanel();
      expect(dialog.getAttribute("data-view")).toBe(view);
      expect(dialog.getAttribute("data-active-view")).toBe(view);
      const tablist = within(dialog).getByRole("tablist", {
        name: "entry.view_options_switch_view",
      });
      expect(
        within(tablist)
          .getByRole("tab", { name: `appearance_view.view_tab_${view}` })
          .getAttribute("aria-selected"),
      ).toBe("true");
    },
  );

  it.each(ALL_VIEWS.filter((v) => !LAYOUT_VIEWS.includes(v)))(
    "%s 为非布局视图：面板不渲染布局档位区块，缺 VIEW_CONFIG 不崩溃",
    (view) => {
      renderOptions({ view, current: "", order: [] });
      const dialog = openPanel();
      expect(
        within(dialog).queryByRole("group", {
          name: "entry.view_options_layout",
        }),
      ).toBeNull();
      // 非布局视图仍带已读判定
      expect(
        within(dialog).getByRole("tablist", {
          name: "appearance_view.read_decision",
        }),
      ).toBeTruthy();
    },
  );

  it.each(LAYOUT_VIEWS)(
    "%s 为布局视图：面板保留布局档位区块",
    (view) => {
      renderOptions({ view, current: "", order: [] });
      const dialog = openPanel();
      expect(
        within(dialog).getByRole("group", {
          name: "entry.view_options_layout",
        }),
      ).toBeTruthy();
    },
  );
});
