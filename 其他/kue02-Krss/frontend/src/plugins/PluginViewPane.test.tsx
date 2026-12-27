import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { Entry } from "@/types/api";
import type { PluginView } from "./types";

const mocks = vi.hoisted(() => ({
  listEntries: vi.fn(),
  searchEntries: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, opts?: { count?: number }) =>
      opts && typeof opts.count === "number" ? `${key}:${opts.count}` : key,
  }),
}));

vi.mock("@/api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/api")>()),
  listEntries: mocks.listEntries,
  searchEntries: mocks.searchEntries,
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({ data: [{ id: "7", title: "订阅七", type: "video" }] }),
}));

vi.mock("@/components/entry-list/EntryListItem", () => ({
  EntryListItem: ({
    entry,
    onClick,
  }: {
    entry: Entry;
    onClick: (id: string) => void;
  }) => (
    <button
      data-testid="entry-row"
      data-entry-id={entry.id}
      onClick={() => onClick(entry.id)}
    >
      {entry.title}
    </button>
  ),
}));

vi.mock("@/components/video/VideoCard", () => ({
  VideoCard: ({
    entry,
    onOpen,
  }: {
    entry: Entry;
    onOpen: (id: string) => void;
  }) => (
    <button
      data-testid="video-card"
      data-entry-id={entry.id}
      onClick={() => onOpen(entry.id)}
    >
      {entry.title}
    </button>
  ),
}));

vi.mock("@/components/entry-list/NotificationTimeline", () => ({
  NotificationTimeline: () => <div data-testid="timeline" />,
}));

vi.mock("./SandboxFrame", () => ({
  SandboxFrame: () => <div data-testid="sandbox-frame" />,
}));

vi.mock("./PluginEntryDetail", () => ({
  PluginEntryDetail: ({
    entryId,
    detail,
    onBack,
  }: {
    entryId: string;
    detail?: unknown;
    onBack: () => void;
  }) => (
    <div
      data-testid="plugin-detail"
      data-entry-id={entryId}
      data-has-detail={detail ? "1" : "0"}
    >
      <button onClick={onBack}>back</button>
    </div>
  ),
}));

import { PluginViewPane } from "./PluginViewPane";

function wrapper({ children }: { children: React.ReactNode }) {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
  return (
    <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
  );
}

function entry(overrides: Partial<Entry> = {}): Entry {
  return {
    id: "e1",
    feedId: "7",
    title: "t",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-03-03T12:00:00Z",
    updatedAt: "2026-03-03T12:00:00Z",
    ...overrides,
  };
}

function view(overrides: Partial<PluginView> = {}): PluginView {
  return { plugin: "p", id: "v", label: "V", kind: "declarative", ...overrides };
}

function serve(entries: Entry[]) {
  mocks.listEntries.mockResolvedValue({ entries, hasMore: false });
  mocks.searchEntries.mockResolvedValue({ entries, hasMore: false });
}

beforeEach(() => {
  vi.clearAllMocks();
  serve([]);
});
afterEach(() => cleanup());

describe("PluginViewPane · ListSpec 渲染（P3）", () => {
  it("card.kind=video 用 VideoCard 画，而不是条目行", async () => {
    serve([entry({ id: "v1", title: "视频一", durationSeconds: 90 })]);
    render(
      <PluginViewPane
        view={view({ list: { layout: "grid", card: { kind: "video" } } })}
        onExit={() => undefined}
      />,
      { wrapper },
    );
    const card = await screen.findByTestId("video-card");
    expect(card.getAttribute("data-entry-id")).toBe("v1");
    expect(screen.queryByTestId("entry-row")).toBeNull();
  });

  it("未知 layout / card.kind / groupBy → 回退成条目列表，不白屏", async () => {
    serve([entry({ id: "a", title: "一条" })]);
    render(
      <PluginViewPane
        view={view({
          list: { layout: "masonry", card: { kind: "poster" }, groupBy: "tag" },
        })}
        onExit={() => undefined}
      />,
      { wrapper },
    );
    await waitFor(() =>
      expect(screen.getAllByTestId("entry-row")).toHaveLength(1),
    );
  });

  it("groupBy=feed 出分组标题，filter.keyword 只留命中条目", async () => {
    serve([
      entry({ id: "a", title: "keep me" }),
      entry({ id: "b", title: "drop me" }),
    ]);
    render(
      <PluginViewPane
        view={view({
          list: { layout: "list", groupBy: "feed", filter: { keyword: "keep" } },
        })}
        onExit={() => undefined}
      />,
      { wrapper },
    );
    await waitFor(() =>
      expect(screen.getAllByTestId("entry-row")).toHaveLength(1),
    );
    expect(screen.getByText("订阅七")).toBeTruthy();
    expect(screen.queryByText("drop me")).toBeNull();
  });

  it("query.types=video 且接口 entry 无 contentType 时，用 feed.type 补类型命中（真实 API 兼容）", async () => {
    serve([entry({ id: "bv", feedId: "7", title: "B站视频" })]);
    render(
      <PluginViewPane
        view={view({ query: { types: ["video"] }, list: { layout: "list" } })}
        onExit={() => undefined}
      />,
      { wrapper },
    );
    await waitFor(() =>
      expect(screen.getAllByTestId("entry-row")).toHaveLength(1),
    );
  });

  it("chrome=badge 在视图壳显示未读条数（用真实 read 字段）", async () => {
    serve([
      entry({ id: "a", read: false }),
      entry({ id: "b", read: false }),
      entry({ id: "c", read: true }),
    ]);
    render(
      <PluginViewPane
        view={view({ chrome: "badge", list: { layout: "list" } })}
        onExit={() => undefined}
      />,
      { wrapper },
    );
    await waitFor(() => {
      const badge = document.querySelector<HTMLElement>(
        "[data-plugin-view-unread]",
      );
      expect(badge?.dataset.pluginViewUnread).toBe("2");
    });
  });

  it("切到另一个视图后不残留上一条详情（selectedId 不跨视图）", async () => {
    serve([entry({ id: "d1", title: "视频详情" })]);
    // 用同一个 QueryClient，避免 rerender 时整棵树被 provider 重建（那会掩盖 key 的作用）
    const queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    });
    const ui = (v: PluginView) => (
      <QueryClientProvider client={queryClient}>
        <PluginViewPane view={v} onExit={() => undefined} />
      </QueryClientProvider>
    );

    const viewA = view({
      id: "bili",
      label: "B站视频",
      list: { layout: "grid", card: { kind: "video" } },
      detail: { header: "hero", media: { type: "video" } },
    });
    const { rerender } = render(ui(viewA));
    fireEvent.click(await screen.findByTestId("video-card"));
    await screen.findByTestId("plugin-detail");

    // 切到另一个视图（不同 id，无 detail）
    const viewB = view({ id: "zhihu", label: "知乎文章", list: { layout: "list" } });
    rerender(ui(viewB));

    await waitFor(() =>
      expect(screen.queryByTestId("plugin-detail")).toBeNull(),
    );
    expect(await screen.findByTestId("entry-row")).toBeTruthy();
  });

  it("view.detail 存在时点条目就地出详情，返回回到列表", async () => {
    serve([entry({ id: "d1", title: "详情条目" })]);
    render(
      <PluginViewPane
        view={view({
          list: { layout: "list" },
          detail: { header: "hero", media: { type: "image" } },
        })}
        onExit={() => undefined}
      />,
      { wrapper },
    );
    const row = await screen.findByTestId("entry-row");
    fireEvent.click(row);
    const detail = await screen.findByTestId("plugin-detail");
    expect(detail.getAttribute("data-entry-id")).toBe("d1");
    expect(detail.getAttribute("data-has-detail")).toBe("1");
    // 返回 → 列表回来
    fireEvent.click(screen.getByText("back"));
    await waitFor(() =>
      expect(screen.queryByTestId("plugin-detail")).toBeNull(),
    );
    expect(screen.getAllByTestId("entry-row")).toHaveLength(1);
  });
});
