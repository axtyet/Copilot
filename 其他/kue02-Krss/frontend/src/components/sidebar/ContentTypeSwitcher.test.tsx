import {
  cleanup,
  fireEvent,
  render,
  screen,
  within,
} from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { ContentTypeSwitcher } from "./ContentTypeSwitcher";
import type { ContentType, ListViewType } from "@/types/api";
import type { AppearanceViewType } from "@/types/settings";

const uiState = vi.hoisted(() => ({
  viewSwitcherStyle: "panel" as "panel" | "classic" | undefined,
  viewSwitcherOverflow: undefined as "scroll" | "squeeze" | "wrap" | undefined,
}));

vi.mock("@/hooks/useUISettings", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/hooks/useUISettings")>()),
  useUISettingKey: (key: string) =>
    key === "viewSwitcherStyle"
      ? uiState.viewSwitcherStyle
      : key === "viewSwitcherOverflow"
        ? uiState.viewSwitcherOverflow
        : undefined,
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, options?: { name?: string }) =>
      options?.name ? `${key}:${options.name}` : key,
  }),
}));

/** 让测试能塞进超出当前 6 个内置类型的未来视图（推荐/收藏）验证面板不会撑高 */
vi.mock("@/lib/content-type-meta", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/content-type-meta")>();
  const fallbackIcon = () => null;
  return {
    ...actual,
    contentTypeMeta: new Proxy(actual.contentTypeMeta, {
      get(target, prop) {
        if (typeof prop === "string" && !(prop in target)) {
          return { icon: fallbackIcon, labelKey: "content_type.article" };
        }
        return target[prop as keyof typeof target];
      },
    }),
  };
});

const counts = {
  article: 238,
  picture: 0,
  notification: 1123,
  social: 502,
  video: 40,
  podcast: 0,
};

const ALL_TYPES: ContentType[] = [
  "article",
  "social",
  "picture",
  "video",
  "podcast",
  "notification",
];

/** 默认 8 项（推荐最前、收藏最后），与外观设置默认顺序一致 */
const DEFAULT_EIGHT: AppearanceViewType[] = [
  "recommended",
  "article",
  "social",
  "picture",
  "video",
  "podcast",
  "notification",
  "favorites",
];

afterEach(() => {
  uiState.viewSwitcherStyle = "panel";
  uiState.viewSwitcherOverflow = undefined;
  cleanup();
});

function renderSwitcher(
  types: AppearanceViewType[],
  {
    active = (types.find((type) => type !== "favorites") as ListViewType | undefined) ?? "article",
    onSelect = vi.fn(),
    favoritesActive = false,
    favoritesCount = 19,
    onSelectFavorites = vi.fn(),
    recommendedCount = 77,
  }: {
    active?: ListViewType;
    onSelect?: (type: ListViewType) => void;
    favoritesActive?: boolean;
    favoritesCount?: number;
    onSelectFavorites?: () => void;
    recommendedCount?: number;
  } = {},
) {
  render(
    <ContentTypeSwitcher
      contentType={active}
      counts={counts}
      recommendedCount={recommendedCount}
      onSelect={onSelect}
      visibleViewTypes={types}
      favoritesActive={favoritesActive}
      favoritesCount={favoritesCount}
      onSelectFavorites={onSelectFavorites}
    />,
  );
  return {
    builtin: screen.getByTestId("view-switcher-builtin"),
    onSelect,
    onSelectFavorites,
  };
}

/** 打开「当前视图条」弹出的视图面板（单视图时没有触发器） */
async function openBoard() {
  const trigger = screen.getByTestId("view-switcher-trigger");
  fireEvent.click(trigger);
  const board = await screen.findByTestId("view-switcher-board");
  return { trigger, board };
}

describe("ContentTypeSwitcher「当前视图条 + 视图面板」重做（2026-12-23）", () => {
  it("一行固定 44px 的当前视图条：图标 + 名称 + 未读数，不再把视图摊成多行", () => {
    const { builtin } = renderSwitcher(ALL_TYPES);
    const trigger = within(builtin).getByTestId("view-switcher-trigger");
    expect(trigger.className).toContain("h-11");
    expect(trigger.textContent).toContain("content_type.article");
    expect(trigger.textContent).toContain("238");
    expect(trigger.getAttribute("aria-label")).toContain(
      "content_type.switch_view",
    );
    // 未读数也进触发条的无障碍名称，读屏不会漏读
    expect(trigger.getAttribute("aria-label")).toContain("238");
    // 面板默认关闭：视图选项不占任何页面高度
    expect(screen.queryByTestId("view-switcher-board")).toBeNull();
  });

  it("面板顺序完全跟随 visibleViewTypes（推荐不再固定置顶）", async () => {
    renderSwitcher(["video", "recommended", "article"]);
    const { board } = await openBoard();
    const items = within(board).getAllByTestId("view-switcher-board-item");
    expect(items.map((el) => el.getAttribute("data-type"))).toEqual([
      "video",
      "recommended",
      "article",
    ]);
  });

  it("面板两列网格、高度有上限且内部滚动：6 个视图一样高，8 个视图也不撑高", async () => {
    renderSwitcher(ALL_TYPES);
    const { board } = await openBoard();
    const grid = within(board).getAllByTestId(
      "view-switcher-board-item",
    )[0]!.parentElement!;
    // 面板标题与选项组关联，读屏能听出这是一组视图切换
    expect(
      within(board).getByRole("group", { name: "content_type.switch_view" }),
    ).toBe(grid);
    expect(grid.className).toContain("grid-cols-2");
    expect(grid.className).toContain("overflow-y-auto");
    expect(grid.className).toContain("max-h-[min(60vh,18rem)]");
    expect(within(board).getAllByTestId("view-switcher-board-item")).toHaveLength(
      ALL_TYPES.length,
    );
  });

  it("推荐/收藏共 8 个视图：面板 8 项全在、按配置顺序排列", async () => {
    renderSwitcher(DEFAULT_EIGHT);
    const { board } = await openBoard();
    const items = within(board).getAllByTestId("view-switcher-board-item");
    expect(items).toHaveLength(8);
    expect(items.map((el) => el.getAttribute("data-type"))).toEqual(DEFAULT_EIGHT);
    // 触发条仍是同一行 h-11，不随视图数变高
    expect(screen.getByTestId("view-switcher-trigger").className).toContain(
      "h-11",
    );
  });

  it("当前视图 tile 带 aria-pressed；点另一个 tile 回调 onSelect 并关闭面板", async () => {
    const { onSelect } = renderSwitcher(ALL_TYPES, { active: "video" });
    const { board } = await openBoard();
    const items = within(board).getAllByTestId("view-switcher-board-item");
    const video = items.find((el) => el.getAttribute("data-type") === "video")!;
    const article = items.find(
      (el) => el.getAttribute("data-type") === "article",
    )!;
    expect(video.getAttribute("aria-pressed")).toBe("true");
    expect(article.getAttribute("aria-pressed")).toBe("false");

    fireEvent.click(article);
    expect(onSelect).toHaveBeenCalledWith("article");
    expect(screen.queryByTestId("view-switcher-board")).toBeNull();
  });

  it("每个视图 tile 显示名称与计数（未读数不丢）", async () => {
    renderSwitcher(DEFAULT_EIGHT);
    const { board } = await openBoard();
    const items = within(board).getAllByTestId("view-switcher-board-item");
    expect(items[0]!.textContent).toContain("content_type.recommended");
    expect(items[0]!.textContent).toContain("77");
    expect(items[1]!.textContent).toContain("content_type.article");
    expect(items[1]!.textContent).toContain("238");
    expect(items[7]!.textContent).toContain("favorites.title");
  });

  it("选中 tile 不再显示右上角勾选图标，只靠底色表示当前", async () => {
    renderSwitcher(ALL_TYPES, { active: "video" });
    const { board } = await openBoard();
    const video = within(board)
      .getAllByTestId("view-switcher-board-item")
      .find((el) => el.getAttribute("data-type") === "video")!;
    expect(video.getAttribute("aria-pressed")).toBe("true");
    expect(video.querySelector("svg.lucide-check")).toBeNull();
    expect(board.querySelector("svg.lucide-check")).toBeNull();
  });

  it("推荐被隐藏（visibleViewTypes 不含 recommended）时面板不出现推荐", async () => {
    renderSwitcher(["article", "social", "favorites"]);
    const { board } = await openBoard();
    expect(
      within(board)
        .getAllByTestId("view-switcher-board-item")
        .map((el) => el.getAttribute("data-type")),
    ).toEqual(["article", "social", "favorites"]);
  });
});

describe("ContentTypeSwitcher 经典样式（分段胶囊，2026-12-24）", () => {
  it("未设置/默认时按经典渲染（不是面板），排布默认换行", () => {
    uiState.viewSwitcherStyle = undefined;
    uiState.viewSwitcherOverflow = undefined;
    renderSwitcher(ALL_TYPES.slice(0, 5));
    const classic = screen.getByTestId("view-switcher-classic");
    expect(classic.getAttribute("data-layout")).toBe("wrap");
    expect(screen.queryByTestId("view-switcher-trigger")).toBeNull();
    expect(screen.queryByTestId("view-switcher-board")).toBeNull();
  });

  it("经典样式改用 HeroUI ToggleButtonGroup：radiogroup + radio + data-selected，不再挂 m3-ripple", () => {
    uiState.viewSwitcherStyle = "classic";
    const onSelect = vi.fn();
    renderSwitcher(ALL_TYPES.slice(0, 5), { active: "video", onSelect });
    const classic = screen.getByTestId("view-switcher-classic");
    // 组本身承担轨道 flex 容器（不再套 display: contents 的透明 div）
    const group = screen.getByRole("radiogroup", {
      name: "content_type.switch_view",
    });
    expect(group).toBe(classic);
    const radios = within(group).getAllByRole("radio");
    expect(radios).toHaveLength(5);
    for (const radio of radios) {
      expect(radio.className).toContain("toggle-button");
      expect(radio.className).not.toContain("transition-all");
      // 盖掉 HeroUI 默认 px-4：44px 瓦片的内容区不能被挤成 12px（三位计数会截断）
      expect(radio.className).toContain("p-0");
      // 盖掉 HeroUI .toggle-button svg 的 my-0.5/sm:my-1，避免计数被往下挤 4px
      expect(radio.querySelector("svg")?.getAttribute("class")).toContain("m-0");
      // 选中态 shadow-nf 会抢掉 HeroUI 的 ring box-shadow，焦点环改走 outline
      expect(radio.className).toContain("focus-visible:outline-solid");
      expect(radio.className).toContain("focus-visible:outline-2");
      // 旧版原生悬停名称提示保留
      expect(radio.getAttribute("title")).toBeTruthy();
    }
    const video = radios.find((el) => el.getAttribute("data-type") === "video")!;
    expect(video.getAttribute("data-selected")).toBe("true");
    expect(video.getAttribute("aria-checked")).toBe("true");
    expect(video.className).toContain("data-[selected=true]:bg-card");
    expect(video.className).toContain("data-[selected=true]:shadow-nf");
    // 点当前已选中项仍回调（保留旧版「点当前收藏也回调」语义）
    fireEvent.click(video);
    expect(onSelect).toHaveBeenCalledWith("video");
    // m3-ripple 的 DOM 节点彻底移除
    expect(classic.querySelector(".salty-ripple-surface")).toBeNull();
  });

  it("经典样式当前项变化后 radio / data-selected / aria-checked 随之迁移", () => {
    uiState.viewSwitcherStyle = "classic";
    const props = {
      counts,
      recommendedCount: 77,
      onSelect: vi.fn(),
      visibleViewTypes: ALL_TYPES.slice(0, 5),
      favoritesActive: false,
      favoritesCount: 19,
      onSelectFavorites: vi.fn(),
    };
    const { rerender } = render(
      <ContentTypeSwitcher {...props} contentType="video" />,
    );
    rerender(<ContentTypeSwitcher {...props} contentType="article" />);
    const classic = screen.getByTestId("view-switcher-classic");
    const radios = within(classic).getAllByRole("radio");
    const article = radios.find((el) => el.getAttribute("data-type") === "article")!;
    const video = radios.find((el) => el.getAttribute("data-type") === "video")!;
    expect(article.getAttribute("data-selected")).toBe("true");
    expect(article.getAttribute("aria-checked")).toBe("true");
    expect(video.getAttribute("data-selected")).toBeNull();
    expect(video.getAttribute("aria-checked")).toBe("false");
  });

  it("切回经典样式：滑动下 ≤6 项单行 fit 等分撑满，选中项只保留原样高亮", () => {
    uiState.viewSwitcherStyle = "classic";
    uiState.viewSwitcherOverflow = "scroll";
    const onSelect = vi.fn();
    renderSwitcher(ALL_TYPES.slice(0, 5), { active: "video", onSelect });
    const classic = screen.getByTestId("view-switcher-classic");
    const items = within(classic).getAllByTestId("view-switcher-classic-item");
    expect(items).toHaveLength(5);
    expect(
      items.find((el) => el.getAttribute("data-type") === "video")!.getAttribute(
        "data-selected",
      ),
    ).toBe("true");
    expect(classic.getAttribute("data-layout")).toBe("fit");
    expect(screen.queryByTestId("view-switcher-trigger")).toBeNull();
    expect(screen.queryByTestId("view-switcher-board")).toBeNull();
    for (const item of items) {
      expect(item.className).toContain("shrink-0");
      expect(item.className).toContain("grow");
    }
    fireEvent.click(items.find((el) => el.getAttribute("data-type") === "article")!);
    expect(onSelect).toHaveBeenCalledWith("article");
  });

  it("scroll 模式下 >6 项：固定宽单行横滑，两侧箭头按可滚动方向出现且不拦截事件", () => {
    uiState.viewSwitcherStyle = "classic";
    uiState.viewSwitcherOverflow = "scroll";
    renderSwitcher(DEFAULT_EIGHT);
    const classic = screen.getByTestId("view-switcher-classic");
    expect(classic.getAttribute("data-layout")).toBe("rail");
    expect(classic.className).toContain("overflow-x-auto");
    expect(classic.className).toContain("overscroll-x-contain");
    const items = within(classic).getAllByRole("radio");
    expect(items).toHaveLength(8);
    for (const item of items) {
      expect(item.className).toContain("w-11");
      expect(item.className).toContain("shrink-0");
    }

    // 模拟轨道可向右滚动：初始只出现右箭头，且箭头不拦截事件
    Object.defineProperty(classic, "scrollWidth", { value: 1000, configurable: true });
    Object.defineProperty(classic, "clientWidth", { value: 400, configurable: true });
    fireEvent.scroll(classic);
    const rightArrow = screen.getByTestId("view-switcher-arrow-right");
    expect(rightArrow.className).toContain("pointer-events-none");
    expect(screen.queryByTestId("view-switcher-arrow-left")).toBeNull();

    // 滚到中间：左右箭头都出现
    Object.defineProperty(classic, "scrollLeft", { value: 300, configurable: true });
    fireEvent.scroll(classic);
    expect(screen.getByTestId("view-switcher-arrow-left")).toBeTruthy();
    expect(screen.getByTestId("view-switcher-arrow-right")).toBeTruthy();

    // 滚到最右：左箭头保留、右箭头消失
    Object.defineProperty(classic, "scrollLeft", { value: 600, configurable: true });
    fireEvent.scroll(classic);
    expect(screen.getByTestId("view-switcher-arrow-left")).toBeTruthy();
    expect(screen.queryByTestId("view-switcher-arrow-right")).toBeNull();
  });

  it("设置从 panel 异步加载切到 classic：8 项 rail 右侧箭头立即显示（回归：effect 漏依赖 isClassic）", () => {
    uiState.viewSwitcherStyle = "panel";
    uiState.viewSwitcherOverflow = "scroll";

    // jsdom 下 scrollWidth/clientWidth 恒为 0；临时在原型上给固定溢出尺寸，
    // 让 classic 挂载时 effect 的首次计算就能读到真实宽度。
    const proto = HTMLDivElement.prototype;
    Object.defineProperty(proto, "scrollWidth", {
      configurable: true,
      get: () => 404,
    });
    Object.defineProperty(proto, "clientWidth", {
      configurable: true,
      get: () => 248,
    });
    try {
      const { rerender } = render(
        <ContentTypeSwitcher
          contentType="article"
          counts={counts}
          recommendedCount={77}
          onSelect={() => {}}
          visibleViewTypes={DEFAULT_EIGHT}
          favoritesActive={false}
          favoritesCount={19}
          onSelectFavorites={() => {}}
        />,
      );
      // 初始 panel：无 classic 轨道与箭头
      expect(screen.queryByTestId("view-switcher-classic")).toBeNull();

      // 设置异步加载完成：从 panel 切到 classic
      uiState.viewSwitcherStyle = "classic";
      rerender(
        <ContentTypeSwitcher
          contentType="article"
          counts={counts}
          recommendedCount={77}
          onSelect={() => {}}
          visibleViewTypes={DEFAULT_EIGHT}
          favoritesActive={false}
          favoritesCount={19}
          onSelectFavorites={() => {}}
        />,
      );
      const classic = screen.getByTestId("view-switcher-classic");
      expect(classic.getAttribute("data-layout")).toBe("rail");
      // 进入 classic 即按真实宽度计算，无需手动滚动：右侧箭头立即出现
      const rightArrow = screen.getByTestId("view-switcher-arrow-right");
      expect(rightArrow.className).toContain("pointer-events-none");
      expect(screen.queryByTestId("view-switcher-arrow-left")).toBeNull();

      // 滚动后方向更新仍正常（max = 404 - 248 = 156，中间位置 78）
      Object.defineProperty(classic, "scrollLeft", {
        value: 78,
        configurable: true,
      });
      fireEvent.scroll(classic);
      expect(screen.getByTestId("view-switcher-arrow-left")).toBeTruthy();
      expect(screen.getByTestId("view-switcher-arrow-right")).toBeTruthy();
    } finally {
      delete (proto as unknown as Record<string, unknown>).scrollWidth;
      delete (proto as unknown as Record<string, unknown>).clientWidth;
    }
  });

  it("wrap 模式下 >6 项：自动换行多行，全部显示、不出横滑箭头", () => {
    uiState.viewSwitcherStyle = "classic";
    uiState.viewSwitcherOverflow = "wrap";
    renderSwitcher(DEFAULT_EIGHT);
    const classic = screen.getByTestId("view-switcher-classic");
    expect(classic.getAttribute("data-layout")).toBe("wrap");
    expect(classic.className).toContain("flex-wrap");
    expect(classic.className).not.toContain("overflow-x-auto");
    const items = within(classic).getAllByRole("radio");
    expect(items).toHaveLength(8);
    for (const item of items) {
      expect(item.className).toContain("w-11");
      expect(item.className).toContain("shrink-0");
    }
    expect(screen.queryByTestId("view-switcher-arrow-left")).toBeNull();
    expect(screen.queryByTestId("view-switcher-arrow-right")).toBeNull();
  });

  it("squeeze 模式：不滑动、不换行，全部视图挤在同一行等分（原经典样式）", () => {
    uiState.viewSwitcherStyle = "classic";
    uiState.viewSwitcherOverflow = "squeeze";
    renderSwitcher(DEFAULT_EIGHT);
    const classic = screen.getByTestId("view-switcher-classic");
    expect(classic.getAttribute("data-layout")).toBe("squeeze");
    expect(classic.className).toContain("overflow-hidden");
    expect(classic.className).not.toContain("overflow-x-auto");
    expect(classic.className).not.toContain("flex-wrap");
    const items = within(classic).getAllByRole("radio");
    expect(items).toHaveLength(8);
    for (const item of items) {
      expect(item.className).toContain("flex-1");
      expect(item.className).toContain("basis-0");
      expect(item.className).toContain("min-w-0");
    }
    expect(screen.queryByTestId("view-switcher-arrow-left")).toBeNull();
    expect(screen.queryByTestId("view-switcher-arrow-right")).toBeNull();
  });

  it("scroll 模式桌面端可按住鼠标左右拖动横滑，拖完不误触切换", async () => {
    uiState.viewSwitcherStyle = "classic";
    uiState.viewSwitcherOverflow = "scroll";
    const onSelect = vi.fn();
    renderSwitcher(DEFAULT_EIGHT, { onSelect });
    const classic = screen.getByTestId("view-switcher-classic");
    Object.defineProperties(classic, {
      scrollWidth: { value: 1000, configurable: true },
      clientWidth: { value: 400, configurable: true },
      scrollLeft: { value: 100, writable: true, configurable: true },
    });
    fireEvent.scroll(classic);

    // 从瓦片按钮上按下开始拖：HeroUI ToggleButton（React Aria usePress）
    // 在 pointerdown 会 stopPropagation，轨道必须靠捕获阶段收到 pointerdown。
    const firstItem = within(classic).getAllByTestId("view-switcher-classic-item")[0]!;
    fireEvent.pointerDown(firstItem, {
      pointerId: 1,
      pointerType: "mouse",
      button: 0,
      clientX: 300,
    });
    fireEvent.pointerMove(classic, {
      pointerId: 1,
      pointerType: "mouse",
      clientX: 180,
    });
    expect(classic.scrollLeft).toBe(220);

    // 拖完松手的那一下 click 被吞掉，不会误切视图
    fireEvent.pointerUp(classic, { pointerId: 1, pointerType: "mouse" });
    fireEvent.click(firstItem);
    expect(onSelect).not.toHaveBeenCalled();

    // 下一次正常点击仍可切换
    await new Promise((resolve) => setTimeout(resolve, 0));
    fireEvent.click(firstItem);
    expect(onSelect).toHaveBeenCalledTimes(1);

    // 从轨道空白处按下同样可以拖动横滑（捕获监听在容器自身）
    classic.scrollLeft = 100;
    fireEvent.pointerDown(classic, {
      pointerId: 2,
      pointerType: "mouse",
      button: 0,
      clientX: 300,
    });
    fireEvent.pointerMove(classic, {
      pointerId: 2,
      pointerType: "mouse",
      clientX: 260,
    });
    expect(classic.scrollLeft).toBe(140);
    fireEvent.pointerUp(classic, { pointerId: 2, pointerType: "mouse" });
  });

  it("经典样式下插件视图激活时内置项不标当前，插件分组仍保留", () => {
    uiState.viewSwitcherStyle = "classic";
    const pluginViews = [
      {
        plugin: "alpha",
        id: "picks",
        label: "精选",
        icon: "star",
        kind: "custom" as const,
        entry: "index.html",
      },
    ];
    render(
      <ContentTypeSwitcher
        contentType="article"
        counts={counts}
        onSelect={() => undefined}
        visibleViewTypes={["article", "video"]}
        pluginViews={pluginViews}
        activePluginView="alpha:picks"
        onSelectPluginView={() => undefined}
      />,
    );
    const items = screen.getAllByTestId("view-switcher-classic-item");
    expect(items.map((el) => el.getAttribute("data-selected"))).toEqual([
      null,
      null,
    ]);
    expect(screen.getByTestId("view-switcher-plugin")).toBeTruthy();
  });
});

describe("ContentTypeSwitcher 插件视图激活态（2026-12-23 审查修复）", () => {
  const pluginViews = [
    {
      plugin: "alpha",
      id: "picks",
      label: "精选",
      icon: "star",
      kind: "custom" as const,
      entry: "index.html",
    },
  ];

  function renderWithPlugin(
    types: AppearanceViewType[],
    onSelect = vi.fn(),
    activePluginView: string | null = "alpha:picks",
  ) {
    render(
      <ContentTypeSwitcher
        contentType="article"
        counts={counts}
        onSelect={onSelect}
        visibleViewTypes={types}
        pluginViews={pluginViews}
        activePluginView={activePluginView}
        onSelectPluginView={() => undefined}
      />,
    );
    return { onSelect };
  }

  it("触发条显示实际激活的插件视图，面板不再把内置视图标成当前", async () => {
    renderWithPlugin(["article", "video"]);
    const trigger = screen.getByTestId("view-switcher-trigger");
    expect(trigger.textContent).toContain("精选");
    expect(trigger.textContent).not.toContain("content_type.article");
    expect(trigger.getAttribute("aria-label")).toContain(
      "content_type.switch_view_label:精选",
    );

    fireEvent.click(trigger);
    const board = await screen.findByTestId("view-switcher-board");
    const items = within(board).getAllByTestId("view-switcher-board-item");
    expect(items.map((el) => el.getAttribute("aria-pressed"))).toEqual([
      "false",
      "false",
    ]);
  });

  it("只有 1 个内置视图 + 插件视图激活时，触发条仍可点开面板切回内置视图", async () => {
    const { onSelect } = renderWithPlugin(["article"]);
    const trigger = screen.getByTestId("view-switcher-trigger");
    fireEvent.click(trigger);
    const board = await screen.findByTestId("view-switcher-board");
    const items = within(board).getAllByTestId("view-switcher-board-item");
    expect(items).toHaveLength(1);
    fireEvent.click(items[0]!);
    expect(onSelect).toHaveBeenCalledWith("article");
    expect(screen.queryByTestId("view-switcher-board")).toBeNull();
  });

  it("插件视图不在列表里（回落）时仍按内置当前视图渲染", () => {
    render(
      <ContentTypeSwitcher
        contentType="article"
        counts={counts}
        onSelect={() => undefined}
        visibleViewTypes={["article", "video"]}
        pluginViews={[]}
        activePluginView={null}
      />,
    );
    const trigger = screen.getByTestId("view-switcher-trigger");
    expect(trigger.textContent).toContain("content_type.article");
    expect(trigger.textContent).toContain("238");
  });
});

describe("ContentTypeSwitcher 收藏入口（合入主树）", () => {
  it("当前样式（视图面板）：收藏排在分类视图配置的位置，带图标与计数，点击回调收藏", async () => {
    const { onSelectFavorites } = renderSwitcher(
      ["video", "favorites", "article"],
      { favoritesCount: 19 },
    );
    const trigger = screen.getByTestId("view-switcher-trigger");
    expect(trigger.textContent).toContain("content_type.video");
    fireEvent.click(trigger);
    const board = await screen.findByTestId("view-switcher-board");
    const items = within(board).getAllByTestId("view-switcher-board-item");
    expect(items.map((el) => el.getAttribute("data-type"))).toEqual([
      "video",
      "favorites",
      "article",
    ]);
    const favorite = items[1]!;
    expect(favorite.textContent).toContain("favorites.title");
    expect(favorite.textContent).toContain("19");
    fireEvent.click(favorite);
    expect(onSelectFavorites).toHaveBeenCalledTimes(1);
    expect(screen.queryByTestId("view-switcher-board")).toBeNull();
  });

  it("当前样式：停在收藏时触发条显示收藏名称与数量，内容类型 tile 不高亮", async () => {
    renderSwitcher(["article", "favorites"], {
      favoritesActive: true,
      favoritesCount: 19,
    });
    const trigger = screen.getByTestId("view-switcher-trigger");
    expect(trigger.textContent).toContain("favorites.title");
    expect(trigger.textContent).toContain("19");
    fireEvent.click(trigger);
    const board = await screen.findByTestId("view-switcher-board");
    const items = within(board).getAllByTestId("view-switcher-board-item");
    expect(items[0]!.getAttribute("aria-pressed")).toBe("false");
    expect(items[1]!.getAttribute("aria-pressed")).toBe("true");
  });

  it("隐藏收藏（visibleViewTypes 不含 favorites）后面板和经典样式都不渲染收藏入口", async () => {
    renderSwitcher(["article", "social"]);
    fireEvent.click(screen.getByTestId("view-switcher-trigger"));
    const board = await screen.findByTestId("view-switcher-board");
    expect(
      within(board)
        .getAllByTestId("view-switcher-board-item")
        .map((el) => el.getAttribute("data-type")),
    ).toEqual(["article", "social"]);

    cleanup();
    uiState.viewSwitcherStyle = "classic";
    renderSwitcher(["article", "social"]);
    expect(screen.queryByTestId("view-switcher-favorites")).toBeNull();
  });

  it("经典样式（分段胶囊）：收藏和内容类型同排，选中收藏时高亮且不点亮内容类型", () => {
    uiState.viewSwitcherStyle = "classic";
    const { onSelectFavorites } = renderSwitcher(
      ["video", "favorites", "article"],
      { favoritesActive: true },
    );
    const classic = screen.getByTestId("view-switcher-classic");
    const buttons = within(classic).getAllByRole("radio");
    expect(buttons).toHaveLength(3);
    const favorite = within(classic).getByTestId("view-switcher-favorites");
    expect(favorite.getAttribute("data-active")).toBe("true");
    expect(favorite.getAttribute("data-selected")).toBe("true");
    expect(buttons[0]!.getAttribute("data-selected")).toBeNull();
    expect(buttons[2]!.getAttribute("data-selected")).toBeNull();
    fireEvent.click(favorite);
    expect(onSelectFavorites).toHaveBeenCalledTimes(1);
  });

  it("推荐选中的路由下切到收藏时只高亮收藏，不再同时点亮推荐（面板 + 经典）", async () => {
    uiState.viewSwitcherStyle = "panel";
    renderSwitcher(["recommended", "article", "favorites"], {
      active: "recommended",
      favoritesActive: true,
    });
    const trigger = screen.getByTestId("view-switcher-trigger");
    expect(trigger.textContent).toContain("favorites.title");
    fireEvent.click(trigger);
    const board = await screen.findByTestId("view-switcher-board");
    const items = within(board).getAllByTestId("view-switcher-board-item");
    expect(items.map((el) => el.getAttribute("aria-pressed"))).toEqual([
      "false",
      "false",
      "true",
    ]);

    cleanup();
    uiState.viewSwitcherStyle = "classic";
    renderSwitcher(["recommended", "article", "favorites"], {
      active: "recommended",
      favoritesActive: true,
    });
    const classic = screen.getByTestId("view-switcher-classic");
    expect(
      within(classic)
        .getAllByRole("radio")
        .map((el) => el.getAttribute("data-selected") === "true"),
    ).toEqual([false, false, true]);
  });
});

describe("ContentTypeSwitcher · 全部视图（allview）", () => {
  const TYPES: AppearanceViewType[] = [
    "recommended",
    "allview",
    "article",
    "favorites",
  ];
  // counts 合计 = 238+0+1123+502+40+0 = 1903
  const ALL_UNREAD = "1903";

  it("当前视图为 allview：触发条显示「全部视图」与全部未读总数", () => {
    renderSwitcher(TYPES, { active: "allview" });
    const trigger = screen.getByTestId("view-switcher-trigger");
    expect(trigger.textContent).toContain("content_type.allview");
    expect(trigger.textContent).toContain(ALL_UNREAD);
  });

  it("面板里 allview 带全部未读总数，点选回调 allview", async () => {
    const onSelect = vi.fn();
    renderSwitcher(TYPES, { active: "article", onSelect });
    const { board } = await openBoard();
    const item = within(board)
      .getAllByTestId("view-switcher-board-item")
      .find((el) => el.getAttribute("data-type") === "allview")!;
    expect(item).toBeTruthy();
    expect(item.textContent).toContain(ALL_UNREAD);
    fireEvent.click(item);
    expect(onSelect).toHaveBeenCalledWith("allview");
  });

  it("favoritesActive 时 allview 不高亮（同推荐逻辑）", async () => {
    renderSwitcher(TYPES, { active: "allview", favoritesActive: true });
    const trigger = screen.getByTestId("view-switcher-trigger");
    expect(trigger.textContent).toContain("favorites.title");
    fireEvent.click(trigger);
    const board = await screen.findByTestId("view-switcher-board");
    const allviewItem = within(board)
      .getAllByTestId("view-switcher-board-item")
      .find((el) => el.getAttribute("data-type") === "allview")!;
    expect(allviewItem.getAttribute("aria-pressed")).toBe("false");
  });
});

describe("ContentTypeSwitcher · 悬停/聚焦预载首屏", () => {
  it("经典样式：指针扫过 / 聚焦视图项时按 data-type 回调 onPrefetchView，收藏不触发", () => {
    uiState.viewSwitcherStyle = "classic";
    const onPrefetchView = vi.fn();
    render(
      <ContentTypeSwitcher
        contentType="article"
        counts={counts}
        recommendedCount={77}
        onSelect={() => undefined}
        onPrefetchView={onPrefetchView}
        visibleViewTypes={["article", "video", "favorites"]}
        favoritesActive={false}
        favoritesCount={19}
        onSelectFavorites={() => undefined}
      />,
    );
    const classic = screen.getByTestId("view-switcher-classic");
    const video = within(classic)
      .getAllByRole("radio")
      .find((el) => el.getAttribute("data-type") === "video")!;
    fireEvent.pointerOver(video);
    fireEvent.pointerOver(video);
    expect(onPrefetchView).toHaveBeenCalledTimes(1);
    expect(onPrefetchView).toHaveBeenCalledWith("video");

    onPrefetchView.mockClear();
    fireEvent.focus(video);
    expect(onPrefetchView).toHaveBeenCalledWith("video");

    // 指针离开该项后再次悬停应恢复触发（去重不能永久缓存）
    onPrefetchView.mockClear();
    fireEvent.pointerOut(video, { relatedTarget: document.body });
    fireEvent.pointerOver(video);
    expect(onPrefetchView).toHaveBeenCalledTimes(1);
    expect(onPrefetchView).toHaveBeenCalledWith("video");

    onPrefetchView.mockClear();
    const favorite = within(classic).getByTestId("view-switcher-favorites");
    fireEvent.pointerOver(favorite);
    fireEvent.focus(favorite);
    expect(onPrefetchView).not.toHaveBeenCalled();
  });

  it("视图面板样式：指针移到面板里的视图项上同样预载", async () => {
    uiState.viewSwitcherStyle = "panel";
    const onPrefetchView = vi.fn();
    render(
      <ContentTypeSwitcher
        contentType="article"
        counts={counts}
        recommendedCount={77}
        onSelect={() => undefined}
        onPrefetchView={onPrefetchView}
        visibleViewTypes={["article", "social", "favorites"]}
        favoritesActive={false}
        favoritesCount={19}
        onSelectFavorites={() => undefined}
      />,
    );
    fireEvent.click(screen.getByTestId("view-switcher-trigger"));
    const board = await screen.findByTestId("view-switcher-board");
    const social = within(board)
      .getAllByTestId("view-switcher-board-item")
      .find((el) => el.getAttribute("data-type") === "social")!;
    fireEvent.pointerOver(social);
    expect(onPrefetchView).toHaveBeenCalledWith("social");
  });
});

describe("ContentTypeSwitcher · 预载去重在上下文变化时复位", () => {
  it("onPrefetchView 回调变化（如未读档位/作用域切换）后，同项再次悬停会重新预载", () => {
    uiState.viewSwitcherStyle = "classic";
    const first = vi.fn();
    const second = vi.fn();
    const props = {
      contentType: "article" as const,
      counts,
      recommendedCount: 77,
      onSelect: () => undefined,
      visibleViewTypes: ["article", "video"] as ("article" | "video")[],
      favoritesActive: false,
      favoritesCount: 19,
      onSelectFavorites: () => undefined,
    };
    const { rerender } = render(
      <ContentTypeSwitcher {...props} onPrefetchView={first} />,
    );
    const classic = screen.getByTestId("view-switcher-classic");
    const video = within(classic)
      .getAllByRole("radio")
      .find((el) => el.getAttribute("data-type") === "video")!;
    fireEvent.pointerOver(video);
    expect(first).toHaveBeenCalledTimes(1);

    rerender(<ContentTypeSwitcher {...props} onPrefetchView={second} />);
    fireEvent.pointerOver(video);
    expect(second).toHaveBeenCalledWith("video");
  });
});
