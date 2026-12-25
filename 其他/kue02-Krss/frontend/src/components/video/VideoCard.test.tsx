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

// R18 判定被 mock：测试只看命中时是否套上模糊层，不关心 feeds 查询。
const r18State = vi.hoisted(() => ({ value: false }));
vi.mock("@/hooks/useIsR18", () => ({
  useIsR18: () => r18State.value,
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
    r18State.value = false;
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

  it("R18 订阅命中时套上模糊层（blur 20px）", () => {
    r18State.value = true;
    const { container } = render(
      <VideoCard entry={makeEntry({})} feed={feed} onOpen={() => undefined} />,
    );
    expect(container.querySelector('[style*="blur(20px)"]')).not.toBeNull();
  });

  it("非 R18 订阅不渲染模糊层", () => {
    r18State.value = false;
    const { container } = render(
      <VideoCard entry={makeEntry({})} feed={feed} onOpen={() => undefined} />,
    );
    expect(container.querySelector('[style*="blur(20px)"]')).toBeNull();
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

  it("R18 命中时点击卡片仍可打开（模糊层不拦截点击）", () => {
    r18State.value = true;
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
    // 缩略图与文字列之间要有间距（R18Blur 未命中时不渲染 wrapper，间距须落在根节点上）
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
    const badge = container.querySelector('[data-content-type-badge="video"]');
    const chips = container.querySelector('[data-testid="entry-reason-chips"]');
    expect(badge).not.toBeNull();
    expect(chips).not.toBeNull();
    expect(badge!.parentElement).toBe(chips!.parentElement);
    expect(badge!.parentElement!.className).toContain("flex-wrap");
    expect(container.querySelector("[data-entry-brief]")?.textContent).toContain(
      "这条视频讲清了核心结论",
    );
  });
});
