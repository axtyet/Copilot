import { render, screen, fireEvent } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";
import {
  deferredRemovalIds,
  resetDeferredRemovals,
} from "@/components/entry-list/deferred-removal";

const markAsReadMutate = vi.hoisted(() => vi.fn());
const uiState = vi.hoisted(() => ({
  readDecisionByView: undefined as Record<string, string> | undefined,
}));

vi.mock("@/hooks/useEntries", () => ({
  useMarkAsRead: () => ({ mutate: markAsReadMutate }),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
    i18n: { language: "zh-CN" },
  }),
}));

vi.mock("m3-ripple", () => ({
  Ripple: () => null,
}));

vi.mock("@/hooks/useIsR18", () => ({
  useIsR18: () => false,
}));

vi.mock("@/hooks/useFeedMenuActions", () => ({
  useFeedMenuActions: () => ({ folders: [] }),
}));

vi.mock("@/hooks/useFolders", () => ({
  useFolders: () => ({ data: [] }),
}));

vi.mock("@/hooks/useMobileLongPress", () => ({
  useMobileLongPress: () => ({
    touchHandlers: {},
    consumeClick: () => false,
  }),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) => {
    if (key === "unreadStyle") return "badge";
    if (key === "readDecisionByView") return uiState.readDecisionByView;
    if (key === "unreadBadge") {
      return {
        content: "dot",
        placement: "top-left",
        size: 8,
        followAccent: true,
        color: "accent",
        customColor: null,
        variant: "primary",
        offset: 2,
      };
    }
    return undefined;
  },
}));

vi.mock("@/components/entry-list/entry-source-jump", () => ({
  useEntrySourceJump: () => ({ sourceProps: {} }),
}));

vi.mock("@/components/entry-list/EntryListItem", async () => {
  const React = await import("react");
  const { ContextMenuContent, ContextMenuItem } = await import(
    "@/components/ui/context-menu"
  );
  return {
    EntryContextMenuContent: ({
      entry,
      feed,
    }: {
      entry: { id: string };
      feed?: { id: string };
    }) =>
      React.createElement(
        ContextMenuContent,
        null,
        React.createElement(
          ContextMenuItem,
          null,
          `menu:${entry.id}:${feed?.id ?? ""}`,
        ),
      ),
    SOCIAL_COLLAPSED_PX: 300,
    SOCIAL_CLIPPED_SLACK_PX: 8,
    EntryListItem: () => null,
  };
});

vi.mock("@/components/entry-list/unread-indicator", () => ({
  UnreadIndicator: ({ children }: { children?: React.ReactNode }) => (
    <span data-testid="unread-indicator">{children}</span>
  ),
  unreadRowClass: () => "",
}));

vi.mock("@/components/entry-list/EntryBriefLine", () => ({
  EntryBriefLine: () => null,
}));

vi.mock("@/components/entry-list/EntryFeedbackButtons", () => ({
  EntryFeedbackButtons: () => null,
  entryFeedbackHoverClass: "",
}));

vi.mock("@/components/entry-list/EntryRuleBadge", () => ({
  EntryRuleBadge: () => null,
}));

vi.mock("@/components/entry-list/quality-badges", () => ({
  QualityBadges: () => null,
}));

vi.mock("@/components/entry-list/machine-translated-badge", () => ({
  MachineTranslatedBadge: () => null,
}));

vi.mock("@/components/r18/R18Blur", () => ({
  R18Blur: ({ children }: { children?: React.ReactNode }) => <>{children}</>,
}));

vi.mock("@/stores/translation-store", () => ({
  useTranslationStore: (selector: (state: unknown) => unknown) =>
    selector({ getTranslation: () => undefined }),
}));

vi.mock("@/lib/auto-translate", () => ({
  resolveEntryAutoTranslate: () => false,
}));

// 边界测试（RecommendEntryCard）用的其它类型卡片桩，避免把视频 / 播客 / 图片依赖拉进来
vi.mock("@/components/video/VideoCard", () => ({
  VideoCard: ({
    entry,
    onOpen,
  }: {
    entry: { id: string };
    onOpen: (id: string) => void;
  }) => (
    <button
      type="button"
      data-testid="video-card-stub"
      onClick={() => onOpen(entry.id)}
    >
      {entry.id}
    </button>
  ),
}));

vi.mock("@/components/podcast/PodcastEpisodeRow", () => ({
  PodcastEpisodeRow: ({
    entry,
    onOpen,
  }: {
    entry: { id: string };
    onOpen: (id: string) => void;
  }) => (
    <button
      type="button"
      data-testid="podcast-row-stub"
      onClick={() => onOpen(entry.id)}
    >
      {entry.id}
    </button>
  ),
}));

vi.mock("./RecommendedPictureCard", () => ({
  RecommendedPictureCard: ({
    entry,
    onSelect,
  }: {
    entry: { id: string };
    onSelect: (id: string) => void;
  }) => (
    <button
      type="button"
      data-testid="picture-card-stub"
      onClick={() => onSelect(entry.id)}
    >
      {entry.id}
    </button>
  ),
}));

import { RecommendedNotificationCard } from "./RecommendedNotificationCard";
import { RecommendEntryCard } from "./RecommendEntryCard";

function makeEntry(extra: Partial<Entry> = {}): Entry {
  return {
    id: "n1",
    feedId: "f1",
    title: "MrRSS v1.4.6",
    url: "https://example.com/n1",
    content: "<p>notification body with some clipped text</p>",
    publishedAt: new Date(2026, 11, 24, 10, 5).toISOString(),
    read: false,
    starred: false,
    muted: false,
    createdAt: new Date(2026, 11, 24, 10, 5).toISOString(),
    updatedAt: new Date(2026, 11, 24, 10, 5).toISOString(),
    reasons: [{ type: "keyword", label: "AI", impact: "positive" }],
    ...extra,
  } as Entry;
}

function makeFeed(): Feed {
  return {
    id: "f1",
    title: "MrRSS",
    url: "https://example.com/feed.xml",
    type: "notification",
  } as Feed;
}

function renderCard(
  props: Partial<React.ComponentProps<typeof RecommendedNotificationCard>> = {},
) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
  });
  return render(
    <QueryClientProvider client={client}>
      <RecommendedNotificationCard
        entry={makeEntry()}
        feed={makeFeed()}
        {...props}
      />
    </QueryClientProvider>,
  );
}

/** jsdom 不做布局：把预览正文桩成被截断，「展开全文」按钮才会出现。 */
function stubClippedBody() {
  const scrollHeightDescriptor = Object.getOwnPropertyDescriptor(
    HTMLElement.prototype,
    "scrollHeight",
  );
  const clientHeightDescriptor = Object.getOwnPropertyDescriptor(
    HTMLElement.prototype,
    "clientHeight",
  );
  Object.defineProperty(HTMLElement.prototype, "scrollHeight", {
    configurable: true,
    get: () => 200,
  });
  Object.defineProperty(HTMLElement.prototype, "clientHeight", {
    configurable: true,
    get: () => 40,
  });
  return () => {
    if (scrollHeightDescriptor) {
      Object.defineProperty(
        HTMLElement.prototype,
        "scrollHeight",
        scrollHeightDescriptor,
      );
    }
    if (clientHeightDescriptor) {
      Object.defineProperty(
        HTMLElement.prototype,
        "clientHeight",
        clientHeightDescriptor,
      );
    }
  };
}

/** 展开态外框必须是中性（无边框 / 背景 / 阴影），只留内嵌 reader 自己的描边。 */
function expectNeutralExpanded(card: HTMLElement) {
  expect(card.className).toContain("border-transparent");
  expect(card.className).toContain("bg-transparent");
  expect(card.className).toContain("shadow-none");
  expect(card.className).not.toContain("border-primary/40");
  expect(card.className).not.toContain("border-border/60");
  expect(card.className).not.toContain("bg-card");
  expect(card.className).not.toContain("shadow-nf");
}

describe("RecommendedNotificationCard —— 复用原生通知卡片 embedded 原地展开", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    uiState.readDecisionByView = undefined;
    resetDeferredRemovals();
  });

  it("embedded 渲染：不带日期分段 / 外层居中容器 / 选择框，挂类型徽标与理由", () => {
    renderCard();
    const root = screen.getByTestId("notification-timeline");
    expect(root.dataset.embedded).toBe("true");
    expect(root.querySelector("[data-timeline-section]")).toBeNull();
    expect(root.querySelector("[data-timeline-date]")).toBeNull();
    expect(root.querySelector("[data-entry-selection-row]")).toBeNull();
    const badge = root.querySelector("[data-content-type-badge='notification']");
    const chips = screen.getByTestId("entry-reason-chips");
    expect(badge).not.toBeNull();
    expect(chips).not.toBeNull();
    expect(badge!.parentElement).toBe(chips.parentElement);
    expect(badge!.parentElement!.className).toContain("flex-wrap");
  });

  it("点展开箭头：原地展开内嵌 reader，不回传 App 选择", () => {
    const restore = stubClippedBody();
    try {
      const onSelectEntry = vi.fn();
      render(
        <QueryClientProvider
          client={
            new QueryClient({
              defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
            })
          }
        >
          <RecommendEntryCard
            entry={makeEntry()}
            feed={makeFeed()}
            isSelected={false}
            onSelectEntry={onSelectEntry}
            autoTranslate={false}
            targetLanguage="zh-CN"
          />
        </QueryClientProvider>,
      );

      // 展开前：只有预览，没有内嵌正文容器
      expect(screen.queryByTestId("notification-timeline")).not.toBeNull();
      expect(document.querySelector("[data-timeline-full='n1']")).toBeNull();

      fireEvent.click(document.querySelector("[data-notification-expand='n1']")!);

      // 原地展开：内嵌完整正文 reader 挂在条目下方
      const full = document.querySelector<HTMLElement>("[data-timeline-full='n1']");
      expect(full).not.toBeNull();
      expect(full?.dataset.timelineReader).toBe("n1");
      // 外层无选中描边 / 卡片背景 / 投影
      const card = document.querySelector<HTMLElement>("[data-entry-id='n1']")!;
      expectNeutralExpanded(card);
      // 不触发 App 的条目选择（不打开推荐详情栏）
      expect(onSelectEntry).not.toHaveBeenCalled();
    } finally {
      restore();
    }
  });

  it("「展开全文」展开态与直点一致：同一套中性外框", () => {
    const restore = stubClippedBody();
    try {
      renderCard();
      const toggle = document.querySelector<HTMLButtonElement>(
        "[data-notification-expand='n1']",
      );
      expect(toggle).not.toBeNull();

      fireEvent.click(toggle!);

      const full = document.querySelector("[data-timeline-full='n1']");
      expect(full).not.toBeNull();
      const card = document.querySelector<HTMLElement>("[data-entry-id='n1']")!;
      expectNeutralExpanded(card);

      // 收起回到新样式折叠态（标题 + 摘要 + 展开箭头）
      const collapse = document.querySelector<HTMLButtonElement>(
        "[data-notification-expand='n1']",
      );
      fireEvent.click(collapse!);
      expect(document.querySelector("[data-timeline-full='n1']")).toBeNull();
    } finally {
      restore();
    }
  });

  it("收起态为透明悬浮样式：无描边 / 无底色，悬浮才显底色", () => {
    renderCard();
    const card = document.querySelector<HTMLElement>("[data-entry-id='n1']")!;
    // 条目透明悬浮样式固定开启：收起态透明、无描边，悬浮才出现底色（展开态仍是中性外框）
    expect(card.className).toContain("border-transparent");
    expect(card.className).toContain("bg-transparent");
    expect(card.className).toContain("hover:bg-item-hover");
    expect(card.className).not.toContain("border-border/60");
    expect(card.className).not.toContain("bg-card");
    expect(document.querySelector("[data-timeline-full='n1']")).toBeNull();
  });

  it("embedded 单条显示精确时间 10:05，而不是整点桶 10:00", () => {
    renderCard();
    const time = document.querySelector<HTMLElement>("[data-timeline-time]");
    expect(time?.textContent).toBe("10:05");
  });

  it("推荐流非通知条目仍把 onSelectEntry 交给原生卡片（打开右侧详情栏）", () => {
    const onSelectEntry = vi.fn();
    render(
      <QueryClientProvider
        client={
          new QueryClient({
            defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
          })
        }
      >
        <RecommendEntryCard
          entry={makeEntry()}
          feed={{ ...makeFeed(), type: "video" } as Feed}
          isSelected={false}
          onSelectEntry={onSelectEntry}
          autoTranslate={false}
          targetLanguage="zh-CN"
        />
      </QueryClientProvider>,
    );
    fireEvent.click(screen.getByTestId("video-card-stub"));
    expect(onSelectEntry).toHaveBeenCalledWith("n1");
  });

  it("推荐流播客 / 图片条目也交给 onSelectEntry（打开右侧详情栏）", () => {
    for (const [type, stubId] of [
      ["podcast", "podcast-row-stub"],
      ["picture", "picture-card-stub"],
    ] as const) {
      const onSelectEntry = vi.fn();
      const { unmount } = render(
        <QueryClientProvider
          client={
            new QueryClient({
              defaultOptions: {
                queries: { retry: false },
                mutations: { retry: false },
              },
            })
          }
        >
          <RecommendEntryCard
            entry={makeEntry({ id: `n-${type}` })}
            feed={{ ...makeFeed(), type } as Feed}
            isSelected={false}
            onSelectEntry={onSelectEntry}
            autoTranslate={false}
            targetLanguage="zh-CN"
          />
        </QueryClientProvider>,
      );
      fireEvent.click(screen.getByTestId(stubId));
      expect(onSelectEntry).toHaveBeenCalledWith(`n-${type}`);
      unmount();
    }
  });

  it("右键卡片弹出条目菜单，且不触发原地展开", async () => {
    renderCard();
    const card = document.querySelector<HTMLElement>("[data-entry-id='n1']")!;
    fireEvent.contextMenu(card);
    expect(await screen.findByText("menu:n1:f1")).not.toBeNull();
    expect(document.querySelector("[data-timeline-full='n1']")).toBeNull();
  });

  it("未读通知点开自动标已读；点展开箭头才展开；embedded 单条不记 deferred", () => {
    const restore = stubClippedBody();
    try {
      renderCard();
      fireEvent.click(document.querySelector("[data-entry-id='n1']")!);
      expect(markAsReadMutate).toHaveBeenCalledWith({
        id: "n1",
        read: true,
        skipInvalidate: true,
      });
      expect(deferredRemovalIds()).not.toContain("n1");
      // 新样式：点卡片不展开，点展开箭头才展开
      expect(document.querySelector("[data-timeline-full='n1']")).toBeNull();
      fireEvent.click(document.querySelector("[data-notification-expand='n1']")!);
      expect(document.querySelector("[data-timeline-full='n1']")).not.toBeNull();
    } finally {
      restore();
    }
  });

  it("推荐视图选跟随所属视图：内嵌通知按通知视图自己的已读判定标已读", () => {
    const restore = stubClippedBody();
    try {
      uiState.readDecisionByView = {
        recommended: "followEntryView",
        notification: "clickOnly",
      };
      renderCard();
      fireEvent.click(document.querySelector("[data-entry-id='n1']")!);
      expect(markAsReadMutate).toHaveBeenCalledWith({
        id: "n1",
        read: true,
        skipInvalidate: true,
      });
    } finally {
      restore();
    }
  });

  it("推荐视图选跟随所属视图：通知视图设为手动时点开不自动标已读", () => {
    uiState.readDecisionByView = {
      recommended: "followEntryView",
      notification: "manual",
    };
    renderCard();
    fireEvent.click(document.querySelector("[data-entry-id='n1']")!);
    expect(markAsReadMutate).not.toHaveBeenCalled();
  });
});

// 以下旧用例（拖高手柄 / 长贴自动展开）随旧样式一起移除：新样式展开正文无固定高度，也没有「长贴自动展开」。
