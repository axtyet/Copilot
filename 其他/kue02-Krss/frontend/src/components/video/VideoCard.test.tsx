import { act, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/lib/use-authed-image", () => ({
  useAuthedImageUrl: (src?: string) => src,
}));

vi.mock("@/lib/image-proxy", () => ({
  getProxiedImageUrl: (url: string) => url,
  toAbsoluteUrl: (url: string) => url,
}));

vi.mock("@/lib/server-url", () => ({
  apiUrl: (path: string) => path,
}));

vi.mock("@/lib/date-utils", () => ({
  formatRelativeTime: () => "2 天前",
}));

vi.mock("@/components/ui/feed-icon", () => ({
  FeedIcon: () => <span data-testid="feed-icon" />,
}));

vi.mock("@/components/entry-list/entry-source-jump", () => ({
  useEntrySourceJump: () => ({ sourceProps: null }),
}));

// 卡片装饰被 mock：测试只看命中时是否套上模糊层，不关心 feeds 查询。
const decorState = vi.hoisted(() => ({
  value: "clear" as "unknown" | "clear" | "blur",
}));
vi.mock("@/plugins/entry-card-decorations", () => ({
  useEntryCardDecoration: () => decorState.value,
  getEntryCardDecorationState: () => decorState.value,
  invalidateEntryCardDecorations: vi.fn(),
  resetEntryCardDecorations: vi.fn(),
}));

// 卡片右键复用条目卡片的菜单；这里只测卡片本体，把数据/菜单依赖打桩，
// 避免把 QueryClient、feed 查询等整套引入单测（右键菜单交互由浏览器实测覆盖）。
vi.mock("@/hooks/useFeedMenuActions", () => ({
  useFeedMenuActions: () => ({ folders: [] }),
}));

vi.mock("@/components/entry-list/EntryListItem", () => ({
  EntryContextMenuContent: () => null,
}));
// 条目行直接反馈按钮的变更钩子：单测不引入 QueryClient，打桩为空操作。
vi.mock("@/hooks/useEntries", () => ({
  useSetInterested: () => ({ mutate: vi.fn() }),
  useSetNotInterested: () => ({ mutate: vi.fn() }),
}));


// 悬停判定与起播被 mock：测试只需关心「是否挂载 <video> / <iframe>」。
vi.mock("./hover-preview", () => ({
  HOVER_DELAY_MS: 0,
  canHoverPreview: () => true,
  startMutedPreview: vi.fn(),
}));

import { VideoCard } from "./VideoCard";
import { TooltipProvider } from "@/components/ui/tooltip";
import { useTranslationStore } from "@/stores/translation-store";
import { useEntryBriefStore } from "@/stores/entry-brief-store";

function makeEntry(overrides: Partial<Entry>): Entry {
  return {
    id: "1",
    feedId: "10",
    title: "一个视频标题",
    url: "https://example.com/watch",
    content: "",
    thumbnailUrl: "https://example.com/thumb.jpg",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  } as Entry;
}

const feed = { id: "10", title: "频道名", iconPath: undefined } as unknown as Feed;

describe("VideoCard", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    decorState.value = "clear";
    useEntryBriefStore.setState({
      language: "zh-CN",
      featureEnabled: false,
      items: {},
      pending: {},
    });
    // 翻译 store 是全局单例：每个用例前清空，免得上一条的译文串到下一例。
    useTranslationStore.setState({
      data: {},
      disabled: new Set<string>(),
      statuses: {},
      aiSummaryStatuses: {},
    });
  });
  afterEach(() => {
    vi.useRealTimers();
  });

  it("元信息行：源名不占满整行，时间紧跟源名，反馈按钮排在时间之后", () => {
    render(
      <VideoCard
        entry={makeEntry({ publishedAt: "2026-12-16T00:00:00Z" })}
        feed={feed}
        onOpen={() => undefined}
      />,
    );
    const feedName = screen.getByText("频道名");
    // 回归：b067001b 曾把源名改成 min-w-0 flex-1 truncate，把时间顶到行尾。
    expect(feedName.className).not.toMatch(/\bflex-1\b/);
    const dot = screen.getByText("·");
    const time = screen.getByText("2 天前");
    const feedback = screen.getByTestId("entry-feedback-actions");
    expect(
      feedName.compareDocumentPosition(dot) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      dot.compareDocumentPosition(time) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      time.compareDocumentPosition(feedback) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(feedback.className).toContain("shrink-0");
  });

  it("渲染标题与频道，并在有 durationSeconds 时显示时长角标", () => {
    render(
      <VideoCard
        entry={makeEntry({ durationSeconds: 125 })}
        feed={feed}
        onOpen={() => undefined}
      />,
    );
    expect(screen.getByText("一个视频标题")).toBeTruthy();
    expect(screen.getByText("频道名")).toBeTruthy();
    // 125 秒 → 2:05
    expect(screen.getByText("2:05")).toBeTruthy();
  });

  it("没有时长时不显示角标", () => {
    render(
      <VideoCard entry={makeEntry({ durationSeconds: undefined })} feed={feed} onOpen={() => undefined} />,
    );
    expect(screen.queryByText(/^\d+:\d{2}$/)).toBeNull();
  });

  it("直接视频地址悬停约 120ms 后挂载静音预览 <video>（不挂 iframe）", () => {
    const { container } = render(
      <VideoCard
        entry={makeEntry({ url: "https://example.com/clip.mp4" })}
        feed={feed}
        onOpen={() => undefined}
      />,
    );
    const card = screen.getByTestId("video-card");
    fireEvent.mouseEnter(card);
    act(() => {
      vi.runAllTimers();
    });
    expect(container.querySelector("video")).not.toBeNull();
    expect(container.querySelector("iframe")).toBeNull();
  });

  it("装饰状态尚未取回（unknown）时悬停也不挂 video 预览", () => {
    decorState.value = "unknown";
    const { container } = render(
      <VideoCard
        entry={makeEntry({ url: "https://example.com/clip.mp4" })}
        feed={feed}
        onOpen={() => undefined}
      />,
    );
    const card = screen.getByTestId("video-card");
    fireEvent.mouseEnter(card);
    act(() => {
      vi.runAllTimers();
    });
    expect(container.querySelector("video")).toBeNull();
  });

  it("iframe 源（bilibili / youtube）悬停只做微动效，不挂 iframe、不挂 video", () => {
    const { container } = render(
      <VideoCard
        entry={makeEntry({ url: "https://www.bilibili.com/video/BV1xx411c7mD" })}
        feed={feed}
        onOpen={() => undefined}
      />,
    );
    const card = screen.getByTestId("video-card");
    fireEvent.mouseEnter(card);
    act(() => {
      vi.runAllTimers();
    });
    expect(container.querySelector("iframe")).toBeNull();
    expect(container.querySelector("video")).toBeNull();
  });

  it("命中卡片装饰时套上整卡模糊层", () => {
    decorState.value = "blur";
    const { container } = render(
      <VideoCard entry={makeEntry({})} feed={feed} onOpen={() => undefined} />,
    );
    expect(container.querySelector('[data-entry-card-blur]')).not.toBeNull();
  });

  it("普通卡片不渲染模糊层", () => {
    decorState.value = "clear";
    const { container } = render(
      <VideoCard entry={makeEntry({})} feed={feed} onOpen={() => undefined} />,
    );
    expect(container.querySelector('[data-entry-card-blur]')).toBeNull();
  });

  it("点击卡片或标题按钮都触发一次 onOpen", () => {
    const onOpen = vi.fn();
    render(<VideoCard entry={makeEntry({})} feed={feed} onOpen={onOpen} />);
    fireEvent.click(screen.getByTestId("video-card"));
    expect(onOpen).toHaveBeenCalledTimes(1);
    expect(onOpen).toHaveBeenCalledWith("1");
    onOpen.mockClear();
    fireEvent.click(screen.getByText("一个视频标题"));
    expect(onOpen).toHaveBeenCalledTimes(1);
  });

  it("点击缩略图按钮触发一次 onOpen（stopPropagation 不与外层重复）", () => {
    const onOpen = vi.fn();
    render(<VideoCard entry={makeEntry({})} feed={feed} onOpen={onOpen} />);
    fireEvent.click(screen.getByLabelText("一个视频标题"));
    expect(onOpen).toHaveBeenCalledTimes(1);
  });

  it("命中装饰时点击卡片仍可打开（模糊层不拦截点击）", () => {
    decorState.value = "blur";
    const onOpen = vi.fn();
    render(<VideoCard entry={makeEntry({})} feed={feed} onOpen={onOpen} />);
    fireEvent.click(screen.getByTestId("video-card"));
    expect(onOpen).toHaveBeenCalledTimes(1);
    expect(onOpen).toHaveBeenCalledWith("1");
  });

  it("没有译文时显示原文标题，且不挂机器翻译徽章", () => {
    const { container } = render(
      <VideoCard entry={makeEntry({})} feed={feed} onOpen={() => undefined} />,
    );
    expect(screen.getByText("一个视频标题")).toBeTruthy();
    expect(container.querySelector("[data-machine-translated]")).toBeNull();
  });

  it("store 里有目标语言译文时显示译文标题，并显示 done 态徽章", () => {
    useTranslationStore
      .getState()
      .setTranslation("1", "zh-CN", { title: "翻译后的视频标题", summary: null });
    const { container } = render(
      <TooltipProvider>
        <VideoCard
          entry={makeEntry({})}
          feed={feed}
          onOpen={() => undefined}
          targetLanguage="zh-CN"
        />
      </TooltipProvider>,
    );
    expect(screen.getByText("翻译后的视频标题")).toBeTruthy();
    expect(screen.queryByText("一个视频标题")).toBeNull();
    const badge = container.querySelector("[data-machine-translated]");
    expect(badge?.getAttribute("data-translation-state")).toBe("done");
  });

  it("译文语言与 targetLanguage 不匹配时不采用（避免把英文译文顶到中文列表上）", () => {
    useTranslationStore
      .getState()
      .setTranslation("1", "en", { title: "Translated title", summary: null });
    const { container } = render(
      <VideoCard
        entry={makeEntry({})}
        feed={feed}
        onOpen={() => undefined}
        targetLanguage="zh-CN"
      />,
    );
    expect(screen.getByText("一个视频标题")).toBeTruthy();
    expect(container.querySelector("[data-machine-translated]")).toBeNull();
  });

  it("条目被手动关掉翻译（store.disabled）时即使有译文也回退原文", () => {
    useTranslationStore
      .getState()
      .setTranslation("1", "zh-CN", { title: "翻译后的视频标题", summary: null });
    useTranslationStore.getState().disableTranslation("1");
    const { container } = render(
      <VideoCard
        entry={makeEntry({})}
        feed={feed}
        onOpen={() => undefined}
        targetLanguage="zh-CN"
      />,
    );
    expect(screen.getByText("一个视频标题")).toBeTruthy();
    expect(container.querySelector("[data-machine-translated]")).toBeNull();
  });

  it("卡片根元素带 data-entry-id（列表翻译钩子按它算可见性）", () => {
    render(<VideoCard entry={makeEntry({ id: "abc" })} feed={feed} onOpen={() => undefined} />);
    expect(screen.getByTestId("video-card").getAttribute("data-entry-id")).toBe("abc");
  });

  it("默认网格布局：卡片竖向 flex-col，data-layout=grid", () => {
    render(<VideoCard entry={makeEntry({})} feed={feed} onOpen={() => undefined} />);
    const card = screen.getByTestId("video-card");
    expect(card.getAttribute("data-layout")).toBe("grid");
    expect(card.className).toContain("flex-col");
    expect(card.className).not.toContain("flex-row");
  });

  it("横向列表布局：卡片改横向 flex-row，data-layout=list", () => {
    render(
      <VideoCard
        entry={makeEntry({})}
        feed={feed}
        onOpen={() => undefined}
        layout="list"
      />,
    );
    const card = screen.getByTestId("video-card");
    expect(card.getAttribute("data-layout")).toBe("list");
    expect(card.className).toContain("flex-row");
    expect(card.className).not.toContain("flex-col");
    // 缩略图与文字列之间要有间距（未命中装饰时不渲染 wrapper，间距须落在根节点上）
    expect(card.className).toContain("gap-3");
  });
});

describe("VideoCard · 透明悬浮与推荐视图标签/摘要", () => {
  it("始终为透明悬浮样式（不再有对比开关），不带常驻投影", () => {
    const { container } = render(
      <VideoCard entry={makeEntry({})} feed={feed} onOpen={() => undefined} />,
    );
    const root = container.querySelector<HTMLElement>('[data-testid="video-card"]')!;
    expect(root.className).toContain("border-transparent");
    expect(root.className).toContain("bg-transparent");
    expect(root.className).toContain("hover:bg-item-hover");
    expect(root.className).not.toContain("hover:shadow-nf");
    expect(root.className).not.toContain("bg-card");
    // 原生视频视图不强制显示视图标记
    const nativeBadges = container.querySelector('[data-slot="feed-icon-badges"]');
    expect(nativeBadges).not.toBeNull();
    expect(nativeBadges?.getAttribute("data-badge-count")).toBe("0");
    expect(container.querySelector('[data-badge-key="view"]')).toBeNull();
  });

  it("推荐视图：类型标签与画像理由同一行，一句话摘要渲染", () => {
    useEntryBriefStore.setState({
      language: "zh-CN",
      featureEnabled: true,
      items: {
        "rec-video": { brief: "这条视频讲清了核心结论", status: "ready" },
      },
      pending: {},
    });
    const recFeed = { ...feed, type: "video" } as unknown as Feed;
    const { container } = render(
      <VideoCard
        entry={makeEntry({
          id: "rec-video",
          reasons: [{ type: "interest", label: "符合画像", impact: "positive" }],
        })}
        feed={recFeed}
        onOpen={() => undefined}
        showContentTypeBadge
      />,
    );
    // 默认 both：视图标签收进头像角标摞，名称旁的文字药丸隐藏
    expect(container.querySelector('[data-content-type-badge="video"]')).toBeNull();
    const badges = container.querySelector('[data-slot="feed-icon-badges"]');
    expect(badges).not.toBeNull();
    expect(Number(badges?.getAttribute("data-badge-count"))).toBeGreaterThanOrEqual(1);
    expect(badges?.querySelector('[data-badge-key="view"]')).not.toBeNull();
    const chips = container.querySelector('[data-testid="entry-reason-chips"]');
    expect(chips).not.toBeNull();
    expect(chips!.parentElement!.className).toContain("flex-wrap");
    expect(container.querySelector("[data-entry-brief]")?.textContent).toContain(
      "这条视频讲清了核心结论",
    );
  });

  it("推荐视图头像左列（avatarAside）：顶行=订阅名+类型徽标+理由+反馈+日期，缩略图/标题都在头像右侧；原生视图不传时维持原样", () => {
    useEntryBriefStore.setState({
      language: "zh-CN",
      featureEnabled: true,
      items: { "aside-video": { brief: "视频的一句话在订阅名下面", status: "ready" } },
      pending: {},
    });
    const recFeed = { ...feed, type: "video" } as unknown as Feed;
    const { container, unmount } = render(
      <VideoCard
        entry={makeEntry({
          id: "aside-video",
          publishedAt: "2026-12-16T00:00:00Z",
          durationSeconds: 125,
          reasons: [{ type: "interest", label: "符合画像", impact: "positive" }],
        })}
        feed={recFeed}
        onOpen={() => undefined}
        layout="list"
        showContentTypeBadge
        avatarAside
        feedUnreadCount={5}
      />,
    );
    const root = container.querySelector<HTMLElement>('[data-testid="video-card"]')!;
    expect(root.className).toContain("flex-row");
    expect(root.getAttribute("data-layout")).toBe("list");
    const avatarCol = root.querySelector("[data-entry-avatar-col]")!;
    const contentCol = root.querySelector("[data-entry-content-col]")!;
    expect(avatarCol).not.toBeNull();
    expect(contentCol).not.toBeNull();
    expect(avatarCol.textContent ?? "").toBe("");
    // 统一顶行：订阅名 → 类型徽标 → 理由 chips → 感兴趣/不感兴趣 → 时间（贴右）
    const sourceRow = contentCol.querySelector("[data-entry-source-row]")!;
    expect(sourceRow.textContent).toContain("频道名");
    expect(sourceRow.querySelector("[data-entry-time]")?.textContent).toBe("2 天前");
    const chips = sourceRow.querySelector('[data-testid="entry-reason-chips"]');
    const feedback = sourceRow.querySelector('[data-testid="entry-feedback-actions"]');
    const time = sourceRow.querySelector("[data-entry-time]");
    expect(chips).not.toBeNull();
    expect(feedback).not.toBeNull();
    // 类型徽标收进头像列角标摞，顶行文字药丸隐藏
    expect(avatarCol.querySelector('[data-slot="feed-icon-badges"]')).not.toBeNull();
    expect(sourceRow.querySelector('[data-content-type-badge="video"]')).toBeNull();
    // 顶行两组：左组（订阅名 + 理由 chips）/ 右组（只有反馈 + 时间，桌面与移动端一致贴右、时间最右）
    const main = sourceRow.querySelector("[data-entry-source-main]")!;
    const meta = sourceRow.querySelector("[data-entry-source-meta]")!;
    expect(meta.className).toContain("ml-auto");
    expect(meta.className).not.toContain("sm:contents");
    expect(main.contains(chips!)).toBe(true);
    expect(main.contains(feedback!)).toBe(false);
    expect(meta.contains(feedback!)).toBe(true);
    expect(meta.contains(time!)).toBe(true);
    expect(feedback!.compareDocumentPosition(time!) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    // 桌面端与移动端同构：不再用 sm:order-* 拼桌面顺序，反馈在右组、时间左边，时间不再单独 sm:ml-auto
    expect(main.className).not.toContain("sm:contents");
    expect(feedback!.className).not.toMatch(/sm:order-/);
    expect(time!.className).not.toContain("sm:ml-auto");
    // 一句话摘要在标题上面（顶行订阅名下方），不再放标题下面
    const brief = contentCol.querySelector("[data-entry-brief]")!;
    expect(brief).not.toBeNull();
    expect(brief.textContent).toContain("视频的一句话在订阅名下面");
    expect(
      sourceRow.compareDocumentPosition(brief) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(contentCol.querySelectorAll("[data-entry-brief]")).toHaveLength(1);
    // 反馈按钮在顶行用紧凑档（size-5），不撑高 20px 行
    expect(
      sourceRow.querySelector<HTMLButtonElement>('[data-testid="entry-interested-button"]')!
        .className,
    ).toContain("size-5");
    // 缩略图（含时长角标）+ 标题在内容列
    const thumb = contentCol.querySelector<HTMLButtonElement>(
      "button[data-long-press-root][aria-label]",
    )!;
    expect(thumb.className).toContain("aspect-video");
    expect(thumb.textContent).toContain("2:05");
    expect(contentCol.textContent).toContain("一个视频标题");
    // 内容区不重复：顶行之外没有第二份理由 / 反馈
    expect(contentCol.querySelectorAll('[data-content-type-badge="video"]')).toHaveLength(0);
    expect(contentCol.querySelectorAll('[data-testid="entry-reason-chips"]')).toHaveLength(1);
    expect(contentCol.querySelectorAll('[data-testid="entry-feedback-actions"]')).toHaveLength(1);
    expect(contentCol.textContent).not.toContain("·");
    // 左图右文：缩略图在左，标题所在的文字列在右、同一行 flex 排布；摘要排在标题上面
    const titleEl = contentCol.querySelector("button.line-clamp-2")!;
    const textCol = titleEl.parentElement!.parentElement!;
    const layoutRow = thumb.parentElement!;
    expect(layoutRow.className).toContain("flex");
    expect(layoutRow.className).toContain("items-start");
    expect(layoutRow.contains(textCol)).toBe(true);
    expect(textCol.contains(titleEl)).toBe(true);
    expect(
      thumb.compareDocumentPosition(textCol) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      brief.compareDocumentPosition(titleEl) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      brief.compareDocumentPosition(layoutRow) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(layoutRow.contains(brief)).toBe(false);
    unmount();

    // 即使视频视图设置是 grid（默认），推荐视图头像左列形态也固定左图右文
    const gridAside = render(
      <VideoCard
        entry={makeEntry({ id: "aside-video-grid" })}
        feed={recFeed}
        onOpen={() => undefined}
        avatarAside
        showContentTypeBadge
      />,
    );
    const gridContent = gridAside.container.querySelector("[data-entry-content-col]")!;
    const gridThumb = gridContent.querySelector<HTMLButtonElement>(
      "button[data-long-press-root][aria-label]",
    )!;
    const gridTitle = gridContent.querySelector("button.line-clamp-2")!;
    expect(gridThumb.parentElement!.className).toContain("flex");
    expect(gridThumb.className).toContain("w-32");
    expect(gridThumb.parentElement!.contains(gridTitle)).toBe(true);
    gridAside.unmount();

    // 原生视频视图（不传 avatarAside）：无头像列，仍是原来的卡片壳
    const native = render(
      <VideoCard entry={makeEntry({})} feed={recFeed} onOpen={() => undefined} />,
    );
    expect(native.container.querySelector("[data-entry-avatar-col]")).toBeNull();
    expect(native.container.querySelector("[data-entry-content-col]")).toBeNull();
    expect(
      native.container.querySelector<HTMLElement>('[data-testid="video-card"]')!.className,
    ).toContain("rounded-xl");
  });
});
