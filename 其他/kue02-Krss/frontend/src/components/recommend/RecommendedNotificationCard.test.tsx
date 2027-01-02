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
// 记录桩掉的 EntryListItem 收到的 props，用来断言推荐卡分支的参数传递
const entryListItemProps = vi.hoisted(
  () => [] as Array<{ avatarAside?: boolean; social?: boolean }>,
);
// 记录推荐流里其它类型卡片（视频 / 播客 / 图片）收到的 props，断言它们也走头像左列
const otherCardProps = vi.hoisted(() => ({
  video: [] as Array<{ avatarAside?: boolean; feedUnreadCount?: number }>,
  podcast: [] as Array<{ avatarAside?: boolean; feedUnreadCount?: number }>,
  picture: [] as Array<{ feedUnreadCount?: number }>,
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

vi.mock("@/plugins/entry-card-decorations", () => ({
  useEntryCardDecoration: () => "clear",
  getEntryCardDecorationState: () => "clear",
  invalidateEntryCardDecorations: vi.fn(),
  resetEntryCardDecorations: vi.fn(),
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
    EntryListItem: (props: { avatarAside?: boolean; social?: boolean }) => {
      entryListItemProps.push(props);
      return null;
    },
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
  EntryFeedbackButtons: (props: { size?: string; className?: string }) => (
    <span
      data-testid="entry-feedback-actions"
      data-feedback-size={props.size ?? "md"}
      className={props.className}
    />
  ),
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

vi.mock("@/stores/translation-store", () => ({
  useTranslationStore: (selector: (state: unknown) => unknown) =>
    selector({ getTranslation: () => undefined }),
}));

vi.mock("@/lib/auto-translate", () => ({
  resolveEntryAutoTranslate: () => false,
}));

// 边界测试（RecommendEntryCard）用的其它类型卡片桩，避免把视频 / 播客 / 图片依赖拉进来
vi.mock("@/components/video/VideoCard", () => ({
  VideoCard: (props: {
    entry: { id: string };
    onOpen: (id: string) => void;
    avatarAside?: boolean;
    feedUnreadCount?: number;
  }) => {
    otherCardProps.video.push(props);
    return (
      <button
        type="button"
        data-testid="video-card-stub"
        onClick={() => props.onOpen(props.entry.id)}
      >
        {props.entry.id}
      </button>
    );
  },
}));

vi.mock("@/components/podcast/PodcastEpisodeRow", () => ({
  PodcastEpisodeRow: (props: {
    entry: { id: string };
    onOpen: (id: string) => void;
    avatarAside?: boolean;
    feedUnreadCount?: number;
  }) => {
    otherCardProps.podcast.push(props);
    return (
      <button
        type="button"
        data-testid="podcast-row-stub"
        onClick={() => props.onOpen(props.entry.id)}
      >
        {props.entry.id}
      </button>
    );
  },
}));

vi.mock("./RecommendedPictureCard", () => ({
  RecommendedPictureCard: (props: {
    entry: { id: string };
    onSelect: (id: string) => void;
    feedUnreadCount?: number;
  }) => {
    otherCardProps.picture.push(props);
    return (
      <button
        type="button"
        data-testid="picture-card-stub"
        onClick={() => props.onSelect(props.entry.id)}
      >
        {props.entry.id}
      </button>
    );
  },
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
    entryListItemProps.length = 0;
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
    // 顶行两组：标签与理由都在左组 [data-entry-source-main]（移动端标签在订阅名后、只留图标）
    expect(badge!.parentElement).toBe(root.querySelector("[data-entry-source-main]"));
    expect(chips.parentElement).toBe(root.querySelector("[data-entry-source-main]"));
    expect(chips.parentElement!.className).toContain("flex-wrap");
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

  it("头像左列卡顶行写「日期 + 时刻」（12月24日 10:05），不是整点桶 10:00", () => {
    renderCard();
    const time = document.querySelector<HTMLElement>("[data-timeline-time]");
    expect(time?.textContent).toBe("12月24日 10:05");
  });

  it("头像左列外壳：顶行=订阅名+类型徽标+理由+反馈+日期时刻，标题/摘要/展开/质量徽章都在头像右侧，头像下方不留内容", () => {
    const restore = stubClippedBody();
    try {
      renderCard();
      const card = document.querySelector<HTMLElement>("[data-entry-id='n1']")!;
      expect(card.className).toContain("flex-row");
      const avatarCol = card.querySelector("[data-entry-avatar-col]")!;
      const contentCol = card.querySelector("[data-entry-content-col]")!;
      expect(avatarCol).not.toBeNull();
      expect(contentCol).not.toBeNull();
      // 头像列无文字（未读指示器在 jsdom 里是空 span 桩）
      expect(avatarCol.textContent ?? "").toBe("");
      // 顶行：订阅名 + 日期时刻（时间基准仍走通知视图设置）
      const sourceRow = contentCol.querySelector("[data-entry-source-row]")!;
      expect(sourceRow.querySelector("[data-timeline-time]")?.textContent).toBe(
        "12月24日 10:05",
      );
      expect(sourceRow.textContent).toContain("MrRSS");
      expect(sourceRow.textContent).toContain("12月24日 10:05");
      // 顶行内顺序：类型徽标 → 理由 → 反馈 → 时间
      const badge = sourceRow.querySelector('[data-content-type-badge="notification"]');
      const chips = sourceRow.querySelector('[data-testid="entry-reason-chips"]');
      const feedback = sourceRow.querySelector('[data-testid="entry-feedback-actions"]');
      const time = sourceRow.querySelector("[data-timeline-time]");
      expect(badge).not.toBeNull();
      expect(chips).not.toBeNull();
      expect(feedback).not.toBeNull();
      // 顶行反馈用紧凑档（sm → 20px 按钮，不撑高 20px 行）
      expect(feedback!.getAttribute("data-feedback-size")).toBe("sm");
      // 顶行两组：左组（订阅名 + 标签图标 + 理由 chips）/ 右组（只有反馈 + 时间，桌面与移动端一致贴右、时间最右）
      const main = sourceRow.querySelector("[data-entry-source-main]")!;
      const meta = sourceRow.querySelector("[data-entry-source-meta]")!;
      expect(meta.className).toContain("ml-auto");
      expect(meta.className).not.toContain("sm:contents");
      expect(main.contains(chips!)).toBe(true);
      expect(main.contains(badge!)).toBe(true);
      expect(main.contains(feedback!)).toBe(false);
      expect(meta.contains(badge!)).toBe(false);
      expect(meta.contains(feedback!)).toBe(true);
      expect(meta.contains(time!)).toBe(true);
      expect(badge!.compareDocumentPosition(chips!) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
      expect(feedback!.compareDocumentPosition(time!) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
      // 桌面端与移动端同构：不再用 sm:order-* 拼桌面顺序，反馈在右组、时间左边，时间不再单独 sm:ml-auto
      expect(main.className).not.toContain("sm:contents");
      expect(feedback!.className).not.toMatch(/sm:order-/);
      expect(time!.className).not.toContain("sm:ml-auto");
      // 移动端标签只留图标：文字 hidden sm:inline，aria-label / title 补文字
      expect(badge!.getAttribute("aria-label")).toBe("content_type.notification");
      expect(badge!.getAttribute("title")).toBe("content_type.notification");
      expect(badge!.querySelector("span")!.className).toContain("hidden");
      // 内容区不重复：整张卡里徽标 / 理由 / 反馈各只有顶行那一份
      expect(contentCol.querySelectorAll('[data-content-type-badge="notification"]')).toHaveLength(1);
      expect(contentCol.querySelectorAll('[data-testid="entry-reason-chips"]')).toHaveLength(1);
      expect(contentCol.querySelectorAll('[data-testid="entry-feedback-actions"]')).toHaveLength(1);
      // 标题 + 展开控件都在内容列里；展开控件为文字型（推荐流专用），不是原生渐隐大箭头
      expect(contentCol.textContent).toContain("MrRSS v1.4.6");
      const expand = contentCol.querySelector<HTMLButtonElement>(
        "[data-notification-expand='n1']",
      )!;
      expect(expand.getAttribute("data-notification-expand-variant")).toBe("aside");
      expect(expand.textContent).toContain("timeline.expand");
    } finally {
      restore();
    }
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

  it("推荐视图文章卡与社媒卡都传 avatarAside（社媒卡头像左列与其它卡统一）", () => {
    const renderWithClient = (entryId: string, type: Feed["type"]) =>
      render(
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
            entry={makeEntry({ id: entryId })}
            feed={{ ...makeFeed(), type } as Feed}
            isSelected={false}
            onSelectEntry={vi.fn()}
            autoTranslate={false}
            targetLanguage="zh-CN"
          />
        </QueryClientProvider>,
      );

    renderWithClient("article-1", "article");
    const articleProps = entryListItemProps.at(-1);
    expect(articleProps?.avatarAside).toBe(true);
    expect(articleProps?.social).toBe(false);

    renderWithClient("social-1", "social");
    const socialProps = entryListItemProps.at(-1);
    expect(socialProps?.avatarAside).toBe(true);
    expect(socialProps?.social).toBe(true);
  });

  it("推荐视图的视频 / 播客 / 图片卡也走头像左列（avatarAside + 未读数透传）；社媒 / 文章卡不变", () => {
    const renderWithClient = (entryId: string, type: Feed["type"]) =>
      render(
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
            entry={makeEntry({ id: entryId })}
            feed={{ ...makeFeed(), type } as Feed}
            isSelected={false}
            onSelectEntry={vi.fn()}
            feedUnreadCount={7}
            autoTranslate={false}
            targetLanguage="zh-CN"
          />
        </QueryClientProvider>,
      );

    renderWithClient("video-1", "video");
    const videoProps = otherCardProps.video.at(-1);
    expect(videoProps?.avatarAside).toBe(true);
    expect(videoProps?.feedUnreadCount).toBe(7);

    renderWithClient("podcast-1", "podcast");
    const podcastProps = otherCardProps.podcast.at(-1);
    expect(podcastProps?.avatarAside).toBe(true);
    expect(podcastProps?.feedUnreadCount).toBe(7);

    renderWithClient("picture-1", "picture");
    const pictureProps = otherCardProps.picture.at(-1);
    expect(pictureProps?.feedUnreadCount).toBe(7);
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

  it("全部视图使用自己的已读判定： recommended=clickOnly 而 allview=manual 时点开不标已读", () => {
    uiState.readDecisionByView = {
      recommended: "clickOnly",
      allview: "manual",
    };
    renderCard({ view: "allview" });
    fireEvent.click(document.querySelector("[data-entry-id='n1']")!);
    expect(markAsReadMutate).not.toHaveBeenCalled();
  });

  it("全部视图选跟随所属视图：内嵌通知按通知视图口径标已读", () => {
    const restore = stubClippedBody();
    try {
      uiState.readDecisionByView = {
        recommended: "manual",
        allview: "followEntryView",
        notification: "clickOnly",
      };
      renderCard({ view: "allview" });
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
});

// 以下旧用例（拖高手柄 / 长贴自动展开）随旧样式一起移除：新样式展开正文无固定高度，也没有「长贴自动展开」。
