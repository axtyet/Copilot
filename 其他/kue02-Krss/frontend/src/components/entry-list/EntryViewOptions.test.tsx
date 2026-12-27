import { useEffect, useState } from "react";
import { act, fireEvent, render, screen, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  ENTRY_VIEW_OPTIONS_PANEL_WIDTH,
  useEntryViewOptionsStore,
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
  }),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) => state[key as keyof typeof state],
  useUISettingActions: () => actions,
  setUISetting,
}));

function OptionsHarness(props: {
  view: "article" | "notification" | "picture" | "video";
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
  view: "article" | "notification" | "picture" | "video";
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

  it("紧凑尺寸：面板宽 250px、布局缩略图 36×24、方向缩略图 32×20", () => {
    renderOptions({
      view: "article",
      current: "list",
      order: ["list", "inoreader", "rows"],
    });
    const dialog = openPanel();
    expect(ENTRY_VIEW_OPTIONS_PANEL_WIDTH).toBe(250);
    expect(dialog.style.width).toBe("250px");
    const layoutThumb = within(dialog)
      .getByTestId("view-option-list")
      .querySelector("svg");
    expect(layoutThumb?.getAttribute("class")).toContain("h-6 w-9");
    const directionThumb = within(dialog)
      .getByTestId("push-direction-right")
      .querySelector("svg");
    expect(directionThumb?.getAttribute("class")).toContain("h-5 w-8");
    const layoutBox = within(dialog).getByTestId("view-option-list")
      .firstElementChild as HTMLElement;
    expect(layoutBox.className).toContain("h-10");
    const directionBox = within(dialog).getByTestId("push-direction-right")
      .firstElementChild as HTMLElement;
    expect(directionBox.className).toContain("h-9");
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
      expect(after.style.width).toBe("250px");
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