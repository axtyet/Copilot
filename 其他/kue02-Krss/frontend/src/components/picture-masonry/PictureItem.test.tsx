import { render, screen, fireEvent } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";

const dims = vi.hoisted(() => new Map<string, { ratio: number }>());
const setDimension = vi.hoisted(() =>
  vi.fn((src: string, width: number, height: number) => {
    dims.set(src, { ratio: width / height });
  }),
);
const markFailed = vi.hoisted(() => vi.fn());
const openLightboxMock = vi.hoisted(() => vi.fn());

const decorState = vi.hoisted(() => ({ value: "clear" as "clear" | "blur" }));
vi.mock("@/plugins/entry-card-decorations", () => ({
  useEntryCardDecoration: () => decorState.value,
  getEntryCardDecorationState: () => decorState.value,
  invalidateEntryCardDecorations: vi.fn(),
  resetEntryCardDecorations: vi.fn(),
}));
vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));
vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: () => ({
    data: { summaryLanguage: "zh-CN", autoTranslate: false },
  }),
}));

vi.mock("@/stores/image-dimensions-store", () => ({
  useImageDimensionsStore: Object.assign(
    (selector: (state: unknown) => unknown) =>
      selector({
        setDimension,
        markFailed,
        loadFromDB: vi.fn(),
        dimensions: {},
        failedImages: new Set(),
      }),
    { getState: () => ({ setDimension, markFailed }) },
  ),
  useImageDimension: (src?: string) => (src ? dims.get(src) : undefined),
  useImageFailed: () => false,
}));

vi.mock("@/stores/lightbox-store", () => ({
  useLightboxStore: (selector: (state: unknown) => unknown) =>
    selector({ open: openLightboxMock }),
}));

vi.mock("@/lib/image-proxy", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/image-proxy")>();
  return {
    ...actual,
    getProxiedImageUrl: (url: string) => url,
  };
});
// 条目行直接反馈按钮的变更钩子：单测不引入 QueryClient，打桩为空操作。
vi.mock("@/hooks/useEntries", () => ({
  useSetInterested: () => ({ mutate: vi.fn() }),
  useSetNotInterested: () => ({ mutate: vi.fn() }),
}));

import { PictureItem } from "./PictureItem";
import { useTranslationStore } from "@/stores/translation-store";

const entry = {
  id: "1",
  feedId: "10",
  title: "A picture",
  url: "https://example.com/post",
  content: "",
  thumbnailUrl: "https://example.com/a.jpg",
  read: false,
  starred: false,
  muted: false,
  createdAt: "2026-01-01T00:00:00Z",
  updatedAt: "2026-01-01T00:00:00Z",
} as unknown as Entry;

const feed = { id: "10", title: "F", iconPath: undefined } as unknown as Feed;

/** 把「这张图已在缓存里」的假象装到所有 <img> 上 */
function pretendCached(width: number, height: number) {
  Object.defineProperty(HTMLImageElement.prototype, "complete", {
    get: () => true,
    configurable: true,
  });
  Object.defineProperty(HTMLImageElement.prototype, "naturalWidth", {
    get: () => width,
    configurable: true,
  });
  Object.defineProperty(HTMLImageElement.prototype, "naturalHeight", {
    get: () => height,
    configurable: true,
  });
}

function restoreImageProto() {
  delete (HTMLImageElement.prototype as unknown as Record<string, unknown>)
    .complete;
  delete (HTMLImageElement.prototype as unknown as Record<string, unknown>)
    .naturalWidth;
  delete (HTMLImageElement.prototype as unknown as Record<string, unknown>)
    .naturalHeight;
}

describe("PictureItem 图片尺寸记录", () => {
  beforeEach(() => {
    setDimension.mockClear();
    dims.clear();
    openLightboxMock.mockClear();
    decorState.value = "clear";
    // 每个用例前清空译文缓存，避免相互污染
    useTranslationStore.setState({ data: {}, statuses: {} });
  });

  afterEach(() => {
    restoreImageProto();
  });

  /** 图片容器上写着 aspect-ratio —— 瀑布流「不规则」全靠它 */
  function containerRatio(container: HTMLElement): number {
    const el = container.querySelector("[style*='aspect-ratio']") as HTMLElement;
    return Number.parseFloat(el.style.aspectRatio);
  }

  it("未知尺寸时退回默认 3:4（0.75）", () => {
    const { container } = render(<PictureItem entry={entry} feed={feed} />);
    expect(containerRatio(container)).toBeCloseTo(0.75, 2);
    expect(setDimension).not.toHaveBeenCalled();
  });

  /**
   * 回归（用户 2026-09-17 反馈「格子一样高、不是不规则那种」）：
   * 命中缓存的图片不会再触发 onLoad，只靠 onLoad 记尺寸的话真实宽高永远是空的，
   * 于是所有格子都退回 0.75 → 看起来是规整网格。挂载时补记一次即可解决。
   */
  it("图片已缓存（complete=true）时，挂载就记录真实宽高，并按真实比例排版", () => {
    pretendCached(1200, 400);
    const { container } = render(<PictureItem entry={entry} feed={feed} />);

    expect(setDimension).toHaveBeenCalledWith(
      "https://example.com/a.jpg",
      1200,
      400,
    );
    // 记录之后容器要按真实比例（3:1）排版 —— 格子高度才会参差
    expect(containerRatio(container)).toBeCloseTo(3, 2);
  });

  it("无固有尺寸（如无尺寸 SVG）加载成功时也要显示，不能一直透明停在 loading", () => {
    // 挂载即 complete 且 naturalWidth/Height=0：不记尺寸，但必须标记为已加载
    pretendCached(0, 0);
    const { container } = render(<PictureItem entry={entry} feed={feed} />);
    const img = container.querySelector("img") as HTMLImageElement;
    expect(img.className).toContain("opacity-100");
    expect(setDimension).not.toHaveBeenCalled();
    // 仍按默认 3:4 排版
    expect(containerRatio(container)).toBeCloseTo(0.75, 2);
  });

  it("onLoad 触发但 naturalWidth=0 时同样结束 loading 显示图片", () => {
    const { container } = render(<PictureItem entry={entry} feed={feed} />);
    const img = container.querySelector("img") as HTMLImageElement;
    expect(img.className).toContain("opacity-0");
    Object.defineProperty(img, "naturalWidth", {
      value: 0,
      configurable: true,
    });
    Object.defineProperty(img, "naturalHeight", {
      value: 0,
      configurable: true,
    });
    fireEvent.load(img);
    expect(img.className).toContain("opacity-100");
    expect(setDimension).not.toHaveBeenCalled();
  });

  it("命中卡片装饰时整卡模糊且不显示文字标识", () => {
    decorState.value = "blur";
    const { container } = render(<PictureItem entry={entry} feed={feed} />);
    expect(container.querySelector("[data-entry-card-blur]")).not.toBeNull();
  });

  it("图下说明：未读圆点 + 标题 + 源名 · 时间；已读后圆点消失", () => {
    const { container, rerender } = render(
      <PictureItem entry={entry} feed={feed} />,
    );
    expect(container.querySelector(".bg-orange-500")).not.toBeNull();
    expect(screen.getByText("F")).toBeDefined();

    rerender(<PictureItem entry={{ ...entry, read: true } as Entry} feed={feed} />);
    expect(container.querySelector(".bg-orange-500")).toBeNull();
  });

  describe("标题（译文优先）", () => {
    it("有译文时显示译文标题", () => {
      useTranslationStore.setState({
        data: {
          "1": { "zh-CN": { title: "译文标题", summary: null, content: null } },
        },
      });
      render(<PictureItem entry={entry} feed={feed} />);
      expect(screen.getByTestId("picture-item-title").textContent).toContain(
        "译文标题",
      );
    });

    it("无译文时显示原文标题", () => {
      render(<PictureItem entry={entry} feed={feed} />);
      expect(screen.getByTestId("picture-item-title").textContent).toContain(
        "A picture",
      );
    });

    it("空标题不渲染标题元素", () => {
      const emptyEntry = { ...entry, title: "" } as Entry;
      render(<PictureItem entry={emptyEntry} feed={feed} />);
      expect(screen.queryByTestId("picture-item-title")).toBeNull();
    });

    it("标题放在图下也不阻挡点击：点卡片仍打开灯箱", () => {
      useTranslationStore.setState({
        data: {
          "1": { "zh-CN": { title: "译文标题", summary: null, content: null } },
        },
      });
      const { container } = render(<PictureItem entry={entry} feed={feed} />);
      const card = container.querySelector(".cursor-pointer") as HTMLElement;
      fireEvent.click(card);
      expect(openLightboxMock).toHaveBeenCalledTimes(1);
    });
  });

  describe("多图叠加", () => {
    const multiEntry = {
      ...entry,
      content:
        '<img src="https://example.com/b.jpg"><img src="https://example.com/c.jpg">',
    } as unknown as Entry;

    it("叠加开且多图：渲染叠层与张数角标，点击从第一张打开灯箱", () => {
      render(<PictureItem entry={multiEntry} feed={feed} stackCount={3} />);

      const card = screen.getByTestId("picture-item");
      expect(card.dataset.stackCount).toBe("3");
      expect(screen.getByTestId("picture-stack-badge").textContent).toContain(
        "3",
      );
      // 角标有无障碍文案（读屏 / 悬浮提示都能知道这是张数）
      expect(
        screen.getByTestId("picture-stack-badge").getAttribute("aria-label"),
      ).toBe("entry.image_count_label");
      expect(
        screen.getByTestId("picture-stack-badge").getAttribute("title"),
      ).toBe("entry.image_count_label");
      // 三张图 → 两张背层（第 2、3 张各露出一条边）
      expect(screen.getAllByTestId("picture-stack-layer")).toHaveLength(2);

      fireEvent.click(card);
      expect(openLightboxMock).toHaveBeenCalledTimes(1);
      const call = openLightboxMock.mock.calls[0] as unknown[];
      expect((call[0] as Entry).id).toBe("1");
      expect(call[2]).toEqual([
        "https://example.com/a.jpg",
        "https://example.com/b.jpg",
        "https://example.com/c.jpg",
      ]);
      expect(call[3]).toBe(0);
    });

    it("两张图只露一层背层；单图或不叠加不渲染任何叠层", () => {
      const { rerender } = render(
        <PictureItem entry={multiEntry} feed={feed} stackCount={2} />,
      );
      expect(screen.getAllByTestId("picture-stack-layer")).toHaveLength(1);
      expect(screen.getByTestId("picture-stack-badge").textContent).toContain(
        "2",
      );

      rerender(<PictureItem entry={multiEntry} feed={feed} stackCount={1} />);
      expect(screen.queryByTestId("picture-stack-badge")).toBeNull();
      expect(screen.queryByTestId("picture-stack-layer")).toBeNull();
      expect(screen.getByTestId("picture-item").dataset.stackCount).toBe(
        undefined,
      );
    });

    it("叠加关：按格传入 imageUrl/imageIndex，展示该张图并从该张打开灯箱", () => {
      const { container } = render(
        <PictureItem
          entry={multiEntry}
          feed={feed}
          imageUrl="https://example.com/b.jpg"
          imageIndex={1}
        />,
      );

      expect(screen.queryByTestId("picture-stack-badge")).toBeNull();
      expect(screen.queryByTestId("picture-stack-layer")).toBeNull();
      const img = container.querySelector("img") as HTMLImageElement;
      expect(img.getAttribute("src")).toBe("https://example.com/b.jpg");

      fireEvent.click(screen.getByTestId("picture-item"));
      const call = openLightboxMock.mock.calls[0] as unknown[];
      expect(call[2]).toHaveLength(3);
      expect(call[3]).toBe(1);
    });

    it("多图叠层：背层只留纯色卡边（不放真实图片）", () => {
      decorState.value = "blur";
      render(<PictureItem entry={multiEntry} feed={feed} stackCount={3} />);
      const layers = screen.getAllByTestId("picture-stack-layer");
      expect(layers).toHaveLength(2);
      // 背层是纯色卡边 div（外层管抬升、内层管倾斜）：内部不放 img，不额外拉整张图片
      for (const layer of layers) {
        expect(layer.tagName).toBe("DIV");
        expect(layer.querySelector("img")).toBeNull();
        expect(layer.firstElementChild?.children).toHaveLength(0);
      }
    });

    it("向上叠：背层贴着格子顶、封面往下让出空间，4 张及以上最多露三层", () => {
      const { rerender } = render(
        <PictureItem entry={multiEntry} feed={feed} stackCount={8} />,
      );
      const layers = screen.getAllByTestId("picture-stack-layer");
      expect(layers).toHaveLength(3);
      // 背层容器贴着格子顶（top-0），封面被往下让出顶部空间 → 文件从封面上沿探出来
      const holder = layers[0]?.parentElement as HTMLElement;
      expect(holder.className).toContain("top-0");
      expect(holder.parentElement?.className).toContain("pt-8");
      // 每一层都靠 top-* 决定露出高度（底边藏在封面后面），越靠后越窄、探得越高
      for (const layer of layers) {
        expect(layer.className).toMatch(/\btop-/);
        expect(layer.className).toContain("bottom-0");
      }

      rerender(<PictureItem entry={multiEntry} feed={feed} stackCount={3} />);
      expect(screen.getAllByTestId("picture-stack-layer")).toHaveLength(2);
      expect(
        screen.getAllByTestId("picture-stack-layer")[0]?.parentElement
          ?.parentElement?.className,
      ).toContain("pt-[22px]");
    });

    it("悬停两段式：外层无延迟先抬升，内层延迟 100ms 再倾斜展开", () => {
      render(<PictureItem entry={multiEntry} feed={feed} stackCount={3} />);
      const layers = screen.getAllByTestId("picture-stack-layer");
      expect(layers).toHaveLength(2);
      for (const layer of layers) {
        // 外层：只管抬升，没有延迟
        expect(layer.className).toMatch(/group-hover:-translate-y-/);
        expect(layer.className).toContain("transition-transform");
        expect(layer.className).not.toContain("transition-all");
        expect(layer.className).not.toContain("delay-");
        // 内层：过渡属性必须含 rotate（Tailwind 4 把 rotate-* 编译成独立属性，
        // 只写 transform 的话倾斜会一步到位、延迟也失效）
        const sheet = layer.firstElementChild as HTMLElement;
        expect(sheet.className).toContain("origin-bottom");
        expect(sheet.className).toMatch(/group-hover:-?rotate-/);
        expect(sheet.className).toContain(
          "transition-[transform,translate,rotate]",
        );
        expect(sheet.className).toContain("group-hover:delay-100");
        expect(sheet.className).not.toContain("transition-all");
      }
    });

    it("张数角标留出内边距：胶囊固定 24px 高、图标 14px，不贴着边缘", () => {
      render(<PictureItem entry={multiEntry} feed={feed} stackCount={3} />);
      const badge = screen.getByTestId("picture-stack-badge");
      // HeroUI Chip 的 sm 档上下内边距是 0，不显式给高度的话图标会顶满胶囊
      expect(badge.className).toContain("h-6");
      expect(badge.className).toContain("px-2");
      expect(badge.querySelector("svg")?.getAttribute("class")).toContain(
        "size-3.5",
      );
    });

    it("三层叠：最远与最近两层向两侧倾斜、中间层端正；纸片只有细边不加投影", () => {
      render(<PictureItem entry={multiEntry} feed={feed} stackCount={8} />);
      // DOM 顺序 = 从最远一层到最近一层
      const layers = screen.getAllByTestId("picture-stack-layer");
      expect(layers).toHaveLength(3);
      const sheets = layers.map(
        (layer) => layer.firstElementChild as HTMLElement,
      );
      expect(sheets[0]?.className).toMatch(/group-hover:rotate-/);
      expect(sheets[1]?.className).not.toMatch(/group-hover:-?rotate-/);
      expect(sheets[2]?.className).toMatch(/group-hover:-rotate-/);
      for (const sheet of sheets) {
        expect(sheet.className).toContain("group-hover:delay-100");
        expect(sheet.className).toContain("border-border");
        // 无边框纸片：不加投影，悬停也不加深（层次留给封面）
        expect(sheet.className).not.toMatch(/\bshadow-/);
      }
    });

    it("叠加关：只在条目首格保留图下说明，其余格只有图", () => {
      const { rerender } = render(
        <PictureItem
          entry={multiEntry}
          feed={feed}
          imageUrl="https://example.com/b.jpg"
          imageIndex={1}
        />,
      );
      expect(screen.queryByTestId("picture-item-title")).toBeNull();

      rerender(
        <PictureItem
          entry={multiEntry}
          feed={feed}
          imageUrl="https://example.com/a.jpg"
          imageIndex={0}
        />,
      );
      expect(screen.getByTestId("picture-item-title").textContent).toContain(
        "A picture",
      );
    });
  });
});

describe("PictureItem 页脚元信息顺序（反馈按钮布局回归）", () => {
  beforeEach(() => {
    setDimension.mockClear();
    dims.clear();
    decorState.value = "clear";
    useTranslationStore.setState({ data: {}, statuses: {} });
    pretendCached(600, 600);
    dims.set("https://example.com/a.jpg", { ratio: 1 });
  });
  afterEach(() => {
    restoreImageProto();
  });

  it("源名不 flex-1，时间紧跟源名，反馈按钮排在时间之后", () => {
    render(
      <PictureItem
        entry={{ ...entry, publishedAt: "2026-12-16T00:00:00Z" }}
        feed={feed}
      />,
    );
    const feedName = screen.getByText("F");
    expect(feedName.className).not.toMatch(/\bflex-1\b/);
    const dot = screen.getByText("·");
    const feedback = screen.getByTestId("entry-feedback-actions");
    const time = feedback.previousElementSibling as HTMLElement | null;
    expect(time).toBeTruthy();
    expect(time?.textContent).not.toBe("·");
    expect(
      feedName.compareDocumentPosition(dot) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      dot.compareDocumentPosition(time as HTMLElement) &
        Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      (time as HTMLElement).compareDocumentPosition(feedback) &
        Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(feedback.className).toContain("shrink-0");
  });
});

describe("PictureItem 订阅图标角标", () => {
  it("默认 both 下源名行渲染角标组件，原生图片视图不强制视图标记", () => {
    const { container } = render(<PictureItem entry={entry} feed={feed} />);
    const badges = container.querySelector('[data-slot="feed-icon-badges"]');
    expect(badges).not.toBeNull();
    expect(badges?.getAttribute("data-badge-count")).toBe("0");
    expect(container.querySelector('[data-badge-key="view"]')).toBeNull();
  });
});
