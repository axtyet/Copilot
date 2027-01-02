import { describe, it, expect, vi, beforeEach } from "vitest";
import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from "@testing-library/react";
import type { ReactNode } from "react";
import { EditFeedDialog } from "./EditFeedDialog";
import { ApiError } from "@/api";
import { useSettingsModalStore } from "@/stores/settings-modal-store";
import type {
  Feed,
  FeedStats,
  Folder,
  UnreadCountsResponse,
} from "@/types/api";
import type { FilterRule } from "@/types/filters";
import type { AreaContribution } from "@/plugins/areas";
import type { PluginContribution, PluginMeta } from "@/plugins/types";

const mocks = vi.hoisted(() => ({
  updateFeed: vi.fn(),
  moveFeed: vi.fn(),
  updateFeedAI: vi.fn(),
  updateFeedProxy: vi.fn(),
  updateFeedBadges: vi.fn().mockResolvedValue({}),
  updateFeedUrl: vi.fn(),
  getFeedMergePreview: vi.fn(),
  mergeFeed: vi.fn(),
  refreshFeeds: vi.fn(),
  invalidateQueries: vi.fn(),
  onOpenChange: vi.fn(),
  updateFilter: vi.fn(),
  openEditRule: vi.fn(),
  openFilterEditorForFeed: vi.fn(),
  filterEditorState: { open: false },
  filterPending: { current: false },
  folders: { current: [] as Folder[] },
  stats: { current: undefined as FeedStats | undefined },
  unread: { current: { counts: {} } as UnreadCountsResponse | undefined },
  rules: { current: [] as FilterRule[] },
  areaContribs: { current: [] as AreaContribution[] },
  surfaceContribs: { current: [] as PluginContribution[] },
  fetchPlugins: vi.fn(),
  navigate: undefined as
    | ((target: { viewId?: string; entryId?: string; settings?: boolean }) => void)
    | undefined,
  dialogHandlers: {
    onInteractOutside: undefined as
      | ((event: { preventDefault: () => void }) => void)
      | undefined,
    onEscapeKeyDown: undefined as ((event: KeyboardEvent) => void) | undefined,
  },
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, string | number>) => {
      if (key === "feeds.edit_plugins_count") return `${params?.count} 项`;
      if (key === "feeds.edit_plugins_custom_title") return `${params?.name} 自定义设置`;
      if (key === "feeds.summary_prompt_reminder_count") {
        return `${params?.count} / ${params?.max}`;
      }
      if (key === "feeds.summary_prompt_reminder_too_long") {
        return `${key}:${params?.max}`;
      }
      if (
        params &&
        typeof params.count !== "undefined" &&
        typeof params.max !== "undefined"
      ) {
        return `${params.count} / ${params.max}`;
      }
      if (params && typeof params.max !== "undefined") {
        return `${key}:${params.max}`;
      }
      return key;
    },
    i18n: { language: "zh" },
  }),
}));

vi.mock("@/hooks/useFeeds", () => ({
  useUpdateFeed: () => ({
    mutateAsync: mocks.updateFeed,
    isPending: false,
  }),
  useUpdateFeedAI: () => ({
    mutateAsync: mocks.updateFeedAI,
    isPending: false,
  }),
  useUpdateFeedIconBadgeOverrides: () => ({
    mutateAsync: mocks.updateFeedBadges ?? vi.fn().mockResolvedValue({}),
    isPending: false,
  }),
  useMoveFeedToFolder: () => ({
    mutateAsync: mocks.moveFeed,
    isPending: false,
  }),
}));

vi.mock("@/hooks/useFolders", () => ({
  useFolders: () => ({ data: mocks.folders.current }),
}));
vi.mock("@/hooks/useFeedStats", () => ({
  useFeedStats: () => ({ data: mocks.stats.current }),
}));
vi.mock("@/hooks/useEntries", () => ({
  useUnreadCounts: () => ({ data: mocks.unread.current }),
}));
vi.mock("@/hooks/useFilters", () => ({
  useFilters: () => ({ data: mocks.rules.current, isLoading: false }),
  useFilterMutations: () => ({
    update: {
      mutateAsync: mocks.updateFilter,
      isPending: mocks.filterPending.current,
    },
  }),
}));
vi.mock("@/stores/filter-editor-store", () => ({
  useFilterEditorStore: (
    selector: (state: {
      open: boolean;
      openEdit: typeof mocks.openEditRule;
    }) => unknown,
  ) => selector({ open: mocks.filterEditorState.open, openEdit: mocks.openEditRule }),
  openFilterEditorForFeed: mocks.openFilterEditorForFeed,
}));

vi.mock("@tanstack/react-query", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@tanstack/react-query")>();
  return {
    ...actual,
    useQueryClient: () => ({ invalidateQueries: mocks.invalidateQueries }),
  };
});

vi.mock("@/hooks/useProxySources", () => ({
  useProxySources: () => ({ data: undefined }),
  useUpdateFeedProxy: () => ({
    mutateAsync: mocks.updateFeedProxy,
    isPending: false,
  }),
}));

vi.mock("@/api", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/api")>();
  return {
    ...actual,
    updateFeedUrl: mocks.updateFeedUrl,
    getFeedMergePreview: mocks.getFeedMergePreview,
    mergeFeed: mocks.mergeFeed,
    refreshFeeds: mocks.refreshFeeds,
  };
});

vi.mock("@/components/ui/dialog", () => ({
  Dialog: ({ children }: { children: ReactNode }) => <div>{children}</div>,
  DialogContent: ({
    children,
    className,
    onInteractOutside,
    onEscapeKeyDown,
  }: {
    children: ReactNode;
    className?: string;
    onInteractOutside?: (event: { preventDefault: () => void }) => void;
    onEscapeKeyDown?: (event: KeyboardEvent) => void;
  }) => {
    mocks.dialogHandlers.onInteractOutside = onInteractOutside;
    mocks.dialogHandlers.onEscapeKeyDown = onEscapeKeyDown;
    return <div className={className}>{children}</div>;
  },
  DialogHeader: ({
    children,
    className,
  }: {
    children: ReactNode;
    className?: string;
  }) => <div className={className}>{children}</div>,
  DialogTitle: ({ children }: { children: ReactNode }) => <div>{children}</div>,
}));

vi.mock("@/plugins/useAreas", () => ({
  useAreaContributions: (area: string) =>
    area === "feed.edit" ? mocks.areaContribs.current : [],
}));
vi.mock("@/plugins/useContributions", () => ({
  useContributions: (surface: string) =>
    surface === "feed.edit" ? mocks.surfaceContribs.current : [],
}));
vi.mock("@/plugins/api", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/plugins/api")>();
  return {
    ...actual,
    fetchPlugins: mocks.fetchPlugins,
  };
});
vi.mock("@/plugins/AreaHost", () => ({
  AreaEntry: ({
    contribution,
    selection,
    variant,
  }: {
    contribution: AreaContribution;
    selection: { feedIds?: string[] };
    variant: string;
  }) => (
    <div
      data-testid={`mock-area-${contribution.id}`}
      data-variant={variant}
      data-contribution-variant={contribution.variant ?? ""}
      data-feed-ids={JSON.stringify(selection.feedIds)}
    >
      {String(contribution.title)}
    </div>
  ),
}));
vi.mock("@/plugins/DeclarativePanel", () => ({
  PluginDeclarativePanel: (props: {
    plugin: string;
    loadAction: string;
    surface: string;
    selection?: Record<string, unknown>;
  }) => (
    <div
      data-testid={`mock-declarative-panel-${props.loadAction}`}
      data-plugin={props.plugin}
      data-surface={props.surface}
      data-selection={JSON.stringify(props.selection ?? {})}
    />
  ),
}));
vi.mock("@/plugins/SandboxFrame", () => ({
  SandboxFrame: (props: {
    pluginId: string;
    page?: string;
    title: string;
    permissions?: readonly string[];
    feed?: Record<string, unknown>;
    locale?: string;
    onNavigate?: (target: {
      viewId?: string;
      entryId?: string;
      settings?: boolean;
    }) => void;
    className?: string;
  }) => {
    mocks.navigate = props.onNavigate;
    return (
      <div
        data-testid={`mock-sandbox-${props.pluginId}`}
        data-page={props.page}
        data-title={props.title}
        data-feed={JSON.stringify(props.feed ?? null)}
        data-permissions={JSON.stringify(props.permissions ?? [])}
        data-locale={props.locale}
        className={props.className}
      />
    );
  },
}));

function buildFeed(overrides: Partial<Feed> = {}): Feed {
  return {
    id: "feed-1",
    title: "Feed Title",
    url: "https://example.com/feed.xml",
    folderId: "folder-1",
    type: "article",
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  };
}

function buildFolder(overrides: Partial<Folder> = {}): Folder {
  return {
    id: "folder-1",
    name: "技术",
    type: "article",
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  };
}

function buildRule(overrides: Partial<FilterRule> = {}): FilterRule {
  return {
    id: "rule-1",
    name: "只看评测",
    enabled: true,
    position: 0,
    kind: "rule",
    scopeType: "feed",
    scopeId: "feed-1",
    conditions: [{ field: "title", operator: "contains", value: "评测" }],
    actions: { mute: true },
    matchCount: 5,
    lastMatchedAt: "2026-12-28T08:00:00Z",
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  };
}

function buildPluginMeta(overrides: Partial<PluginMeta> & { id: string; name: string }): PluginMeta {
  return {
    description: "",
    version: "0.1.0",
    builtin: false,
    transport: "http",
    enabled: true,
    actions: [],
    sections: [],
    ...overrides,
  };
}

function deferred<T>() {
  let resolve!: (value: T | PromiseLike<T>) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

function goToSection(key: string) {
  fireEvent.click(screen.getByRole("button", { name: key }));
}

/** HeroUI Select：react-aria 在 jsdom 里要 pointerdown + mousedown + click 才展开弹层。 */
async function openSelect(ariaLabel: string) {
  const trigger = screen.getByRole("button", {
    name: new RegExp(ariaLabel),
  });
  fireEvent.pointerDown(trigger, { pointerType: "mouse", button: 0 });
  fireEvent.mouseDown(trigger, { button: 0 });
  fireEvent.click(trigger);
}

function renderDialog(feed: Feed | null = buildFeed(), open = true) {
  return render(
    <EditFeedDialog
      feed={feed}
      open={open}
      onOpenChange={mocks.onOpenChange}
    />,
  );
}

describe("EditFeedDialog（三期：即时保存 / 层级文件夹 / 来自插件）", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mocks.updateFeed.mockImplementation(async (payload: {
      id: string;
      title?: string;
      folderId?: string;
      summaryPromptReminder?: string;
    }) =>
      buildFeed({
        id: payload.id,
        title: payload.title || "默认标题",
        folderId: payload.folderId ?? "folder-1",
        summaryPromptReminder: payload.summaryPromptReminder ?? "",
      }),
    );
    mocks.moveFeed.mockResolvedValue(undefined);
    mocks.updateFeedAI.mockResolvedValue(undefined);
    mocks.updateFeedProxy.mockResolvedValue({
      feed: { id: "feed-1", proxyMode: "proxy" },
      effective: { mode: "proxy", source: "feed" },
    });
    mocks.updateFeedUrl.mockResolvedValue(undefined);
    mocks.mergeFeed.mockResolvedValue({
      targetId: "feed-2",
      movedEntries: 1,
      dedupedEntries: 0,
    });
    mocks.refreshFeeds.mockResolvedValue(undefined);
    mocks.getFeedMergePreview.mockResolvedValue({
      source: { id: "feed-1", title: "Feed Title", entries: 1, starred: 0 },
      target: null,
    });
    mocks.updateFilter.mockResolvedValue(undefined);
    mocks.filterEditorState.open = false;
    mocks.filterPending.current = false;
    mocks.dialogHandlers.onInteractOutside = undefined;
    mocks.dialogHandlers.onEscapeKeyDown = undefined;
    mocks.folders.current = [];
    mocks.stats.current = undefined;
    mocks.unread.current = { counts: {} };
    mocks.rules.current = [];
    mocks.areaContribs.current = [];
    mocks.surfaceContribs.current = [];
    mocks.navigate = undefined;
    useSettingsModalStore.setState({ open: false, initialTab: null, focusPluginId: null });
    // 默认永挂起：只有需要插件显示名/失败回退的用例才解析它，避免后台微任务触发 act 警告
    mocks.fetchPlugins.mockReturnValue(new Promise<PluginMeta[]>(() => {}));
  });

  it("普通表单没有底部保存/取消按钮，也不因提交表单触发整单保存", () => {
    renderDialog();

    expect(screen.queryByRole("button", { name: "actions.save" })).toBeNull();
    expect(screen.queryByRole("button", { name: "actions.cancel" })).toBeNull();
    expect(mocks.updateFeed).not.toHaveBeenCalled();
    expect(mocks.moveFeed).not.toHaveBeenCalled();
  });

  it("最新帖子绿点位于值行相对时间前；无数据时显示 — 且不显示绿点", () => {
    mocks.stats.current = {
      latestEntryAt: new Date(Date.now() - 60 * 60 * 1000).toISOString(),
      entriesPerDay: 12.4,
      weeklyCounts: [3, 6, 9, 12],
    };
    const { unmount } = renderDialog();

    const label = screen.getByText("feeds.edit_stats_latest");
    expect(label.parentElement?.querySelector(".bg-success")).toBeNull();
    const cell = label.parentElement?.parentElement as HTMLElement;
    const dot = cell.querySelector(".bg-success");
    expect(dot).not.toBeNull();
    expect(dot?.parentElement?.firstElementChild).toBe(dot);
    expect(dot?.parentElement?.textContent).toBe("add_feed.hours_ago");
    expect(cell.textContent).toContain("feeds.edit_stats_latest");
    expect(cell.textContent).toContain("add_feed.hours_ago");

    unmount();
    mocks.stats.current = {
      latestEntryAt: null,
      entriesPerDay: 0,
      weeklyCounts: [0, 0, 0, 0],
    };
    renderDialog();
    const emptyLabel = screen.getByText("feeds.edit_stats_latest");
    const emptyCell = emptyLabel.parentElement?.parentElement as HTMLElement;
    expect(emptyCell.querySelector(".bg-success")).toBeNull();
    expect(emptyCell.textContent).toContain("feeds.edit_stats_no_data");
  });

  it("标题失焦即时 PUT：trim 后未变不请求；带当前已保存 folderId 且不传 summaryPromptReminder", async () => {
    renderDialog();
    const input = screen.getByLabelText("feeds.feed_title") as HTMLInputElement;

    fireEvent.change(input, { target: { value: "  Feed Title  " } });
    fireEvent.blur(input);
    expect(mocks.updateFeed).not.toHaveBeenCalled();
    expect(input.value).toBe("Feed Title");

    fireEvent.change(input, { target: { value: "  新标题  " } });
    fireEvent.blur(input);
    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledWith({
        id: "feed-1",
        title: "新标题",
        folderId: "folder-1",
      });
    });
    expect(mocks.onOpenChange).not.toHaveBeenCalled();
  });

  it("标题按 Enter 即时保存，连续 Enter 不重复提交", async () => {
    renderDialog();
    const input = screen.getByLabelText("feeds.feed_title") as HTMLInputElement;

    fireEvent.change(input, { target: { value: "回车标题" } });
    fireEvent.keyDown(input, { key: "Enter" });
    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledTimes(1);
    });
    expect(mocks.updateFeed).toHaveBeenCalledWith({
      id: "feed-1",
      title: "回车标题",
      folderId: "folder-1",
    });
  });

  it("标题清空保存后同步后端回填的默认名；失败保留草稿并显示顶部错误条", async () => {
    mocks.updateFeed.mockResolvedValueOnce(
      buildFeed({ title: "example.com", folderId: "folder-1" }),
    );
    renderDialog();
    const input = screen.getByLabelText("feeds.feed_title") as HTMLInputElement;
    fireEvent.change(input, { target: { value: "   " } });
    fireEvent.blur(input);
    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledWith({
        id: "feed-1",
        title: "",
        folderId: "folder-1",
      });
    });
    await waitFor(() => expect(input.value).toBe("example.com"));

    mocks.updateFeed.mockRejectedValueOnce(new Error("boom"));
    fireEvent.change(input, { target: { value: "失败草稿" } });
    fireEvent.blur(input);
    await waitFor(() => {
      expect(screen.getByRole("alert").textContent).toBe("feeds.update_failed");
    });
    expect(input.value).toBe("失败草稿");
  });

  it("标题保存中显示 保存中…，成功后短暂显示 已保存（aria-live polite），无保存按钮", async () => {
    const pending = deferred<Feed>();
    mocks.updateFeed.mockReturnValueOnce(pending.promise);
    renderDialog();
    const input = screen.getByLabelText("feeds.feed_title");
    fireEvent.change(input, { target: { value: "保存反馈" } });
    fireEvent.blur(input);
    await waitFor(() => {
      expect(screen.getByText("feeds.edit_save_state_saving")).toBeTruthy();
    });
    const live = screen.getByText("feeds.edit_save_state_saving");
    expect(live.getAttribute("aria-live")).toBe("polite");
    pending.resolve(buildFeed({ title: "保存反馈" }));
    await waitFor(() => {
      expect(screen.getByText("feeds.edit_save_state_saved")).toBeTruthy();
    });
    expect(screen.queryByRole("button", { name: "actions.save" })).toBeNull();
  });

  it("摘要提示词防抖 600ms 保存，PUT 带当前已保存 title/folderId；服务端归一值同步回输入框", async () => {
    mocks.updateFeed.mockResolvedValueOnce(
      buildFeed({ summaryPromptReminder: "归一后的提示" }),
    );
    renderDialog();
    goToSection("feeds.edit_section_ai");
    const textarea = screen.getByLabelText(
      "feeds.summary_prompt_reminder",
    ) as HTMLTextAreaElement;
    fireEvent.change(textarea, { target: { value: "  关注核心  " } });
    expect(mocks.updateFeed).not.toHaveBeenCalled();
    await waitFor(
      () => {
        expect(mocks.updateFeed).toHaveBeenCalledWith({
          id: "feed-1",
          title: "Feed Title",
          folderId: "folder-1",
          summaryPromptReminder: "  关注核心  ",
        });
      },
      { timeout: 1500 },
    );
    await waitFor(() => expect(textarea.value).toBe("归一后的提示"));
  });

  it("摘要提示词失焦立即 flush；超过 2000 字符不发请求并内联报错", async () => {
    renderDialog();
    goToSection("feeds.edit_section_ai");
    const textarea = screen.getByLabelText("feeds.summary_prompt_reminder");

    fireEvent.change(textarea, { target: { value: "失焦即存" } });
    fireEvent.blur(textarea);
    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledWith({
        id: "feed-1",
        title: "Feed Title",
        folderId: "folder-1",
        summaryPromptReminder: "失焦即存",
      });
    });

    mocks.updateFeed.mockClear();
    fireEvent.change(textarea, { target: { value: "a".repeat(2001) } });
    expect(screen.getByText("feeds.summary_prompt_reminder_too_long:2000")).toBeTruthy();
    fireEvent.blur(textarea);
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 20));
    });
    expect(mocks.updateFeed).not.toHaveBeenCalled();
  });

  it("摘要提示词关闭/卸载时 flush 未保存草稿", async () => {
    const { unmount } = renderDialog();
    goToSection("feeds.edit_section_ai");
    const textarea = screen.getByLabelText("feeds.summary_prompt_reminder");
    fireEvent.change(textarea, { target: { value: "关闭前草稿" } });
    fireEvent.click(screen.getByRole("button", { name: "entry.close" }));
    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledWith({
        id: "feed-1",
        title: "Feed Title",
        folderId: "folder-1",
        summaryPromptReminder: "关闭前草稿",
      });
    });
    expect(mocks.onOpenChange).toHaveBeenCalledWith(false);
    unmount();
  });

  it("卸载时也会 flush 摘要提示词防抖草稿", async () => {
    const { unmount } = renderDialog();
    goToSection("feeds.edit_section_ai");
    fireEvent.change(screen.getByLabelText("feeds.summary_prompt_reminder"), {
      target: { value: "卸载前草稿" },
    });
    unmount();
    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledWith({
        id: "feed-1",
        title: "Feed Title",
        folderId: "folder-1",
        summaryPromptReminder: "卸载前草稿",
      });
    });
  });

  it("卸载时同时 flush 标题草稿与摘要提示词草稿（串行，标题不丢）", async () => {
    const { unmount } = renderDialog();
    const titleInput = screen.getByLabelText("feeds.feed_title");
    fireEvent.change(titleInput, { target: { value: "卸载前标题" } });
    goToSection("feeds.edit_section_ai");
    fireEvent.change(screen.getByLabelText("feeds.summary_prompt_reminder"), {
      target: { value: "卸载前提示" },
    });
    unmount();
    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenLastCalledWith({
        id: "feed-1",
        title: "卸载前标题",
        folderId: "folder-1",
        summaryPromptReminder: "卸载前提示",
      });
    });
  });

  it("AI PATCH 与标题 PUT 共用串行队列，互不并发覆盖", async () => {
    const titlePending = deferred<Feed>();
    mocks.updateFeed.mockReturnValueOnce(titlePending.promise);
    renderDialog(buildFeed({ autoTranslate: null }));
    const titleInput = screen.getByLabelText("feeds.feed_title");
    fireEvent.change(titleInput, { target: { value: "队列标题" } });
    fireEvent.blur(titleInput);
    await waitFor(() => expect(mocks.updateFeed).toHaveBeenCalledTimes(1));

    goToSection("feeds.edit_section_ai");
    fireEvent.click(
      within(screen.getByText("feeds.auto_translate").parentElement!).getByRole(
        "button",
        { name: "feeds.on" },
      ),
    );
    // 标题 PUT 未完成前，AI 整行写必须在队列里等待，不能并发读旧行覆盖
    expect(mocks.updateFeedAI).not.toHaveBeenCalled();
    titlePending.resolve(buildFeed({ title: "队列标题" }));
    await waitFor(() =>
      expect(mocks.updateFeedAI).toHaveBeenCalledWith({
        id: "feed-1",
        autoTranslate: true,
      }),
    );
  });

  it("连续切换多个 AI 字段按顺序执行，前一笔完成才发下一笔", async () => {
    const first = deferred<void>();
    mocks.updateFeedAI.mockReturnValueOnce(first.promise);
    renderDialog(buildFeed({ autoTranslate: null, autoSummary: null }));
    goToSection("feeds.edit_section_ai");
    fireEvent.click(
      within(screen.getByText("feeds.auto_translate").parentElement!).getByRole(
        "button",
        { name: "feeds.on" },
      ),
    );
    fireEvent.click(
      within(screen.getByText("feeds.auto_summary").parentElement!).getByRole(
        "button",
        { name: "feeds.off" },
      ),
    );
    await waitFor(() =>
      expect(mocks.updateFeedAI).toHaveBeenCalledWith({
        id: "feed-1",
        autoTranslate: true,
      }),
    );
    expect(mocks.updateFeedAI).toHaveBeenCalledTimes(1);
    first.resolve();
    await waitFor(() =>
      expect(mocks.updateFeedAI).toHaveBeenCalledWith({
        id: "feed-1",
        autoSummary: false,
      }),
    );
    expect(mocks.updateFeedAI).toHaveBeenCalledTimes(2);
  });

  it("名字与提示词 PUT 串行执行，提示词执行时读最新 savedRef，避免互相覆盖", async () => {
    mocks.updateFeed.mockImplementation(async (payload: {
      id: string;
      title?: string;
      folderId?: string;
      summaryPromptReminder?: string;
    }) =>
      buildFeed({
        id: payload.id,
        title: payload.title || "默认标题",
        folderId: payload.folderId ?? "folder-1",
        summaryPromptReminder: payload.summaryPromptReminder ?? "",
      }),
    );
    const titlePending = deferred<Feed>();
    mocks.updateFeed.mockReturnValueOnce(titlePending.promise);
    renderDialog();
    const titleInput = screen.getByLabelText("feeds.feed_title");
    fireEvent.change(titleInput, { target: { value: "串行标题" } });
    fireEvent.blur(titleInput);
    await waitFor(() => expect(mocks.updateFeed).toHaveBeenCalledTimes(1));

    goToSection("feeds.edit_section_ai");
    const textarea = screen.getByLabelText("feeds.summary_prompt_reminder");
    fireEvent.change(textarea, { target: { value: "串行提示" } });
    fireEvent.blur(textarea);
    // 第一笔 PUT 未完成前，提示词 PUT 在队列里等待
    expect(mocks.updateFeed).toHaveBeenCalledTimes(1);

    titlePending.resolve(buildFeed({ title: "串行标题" }));
    await waitFor(() => expect(mocks.updateFeed).toHaveBeenCalledTimes(2));
    expect(mocks.updateFeed).toHaveBeenLastCalledWith({
      id: "feed-1",
      title: "串行标题",
      folderId: "folder-1",
      summaryPromptReminder: "串行提示",
    });
  });

  it("文件夹下拉是侧边栏同款可折叠树：有三角与垂直引导线，选中/清空立即 PATCH 且乐观更新", async () => {
    mocks.folders.current = [
      buildFolder({ id: "root", name: "技术", sortOrder: 0 }),
      buildFolder({ id: "child", name: "前端", parentId: "root", sortOrder: 0 }),
      buildFolder({ id: "grand", name: "框架", parentId: "child", sortOrder: 0 }),
      buildFolder({ id: "video", name: "视频", type: "video" }),
    ];
    renderDialog(buildFeed({ folderId: "root" }));

    await openSelect("feeds.edit_folder_label");
    expect(await screen.findByRole("option", { name: "feeds.no_folder" })).toBeTruthy();
    expect(screen.getByRole("option", { name: "技术" })).toBeTruthy();
    expect(screen.getByRole("option", { name: "前端" })).toBeTruthy();
    const grandOption = screen.getByRole("option", { name: "框架" });
    expect(screen.queryByRole("option", { name: "视频" })).toBeNull();

    const rootBranch = screen
      .getByRole("option", { name: "技术" })
      .closest('[data-folder-tree-depth="0"]') as HTMLElement;
    const childBranch = screen
      .getByRole("option", { name: "前端" })
      .closest('[data-folder-tree-depth="1"]') as HTMLElement;
    const grandBranch = grandOption.closest(
      '[data-folder-tree-depth="2"]',
    ) as HTMLElement;
    expect(rootBranch.className).not.toContain("border-l");
    expect(childBranch.className).toContain("border-l");
    expect(grandBranch.className).toContain("border-l");

    // 三角只负责展开/收起：收起父级后子文件夹隐藏，再展开恢复
    const collapseButton = within(rootBranch).getByRole("button", {
      name: /common\.collapse 技术/,
    });
    fireEvent.click(collapseButton);
    expect(screen.queryByRole("option", { name: "前端" })).toBeNull();
    expect(screen.queryByRole("option", { name: "框架" })).toBeNull();
    fireEvent.click(
      within(rootBranch).getByRole("button", { name: /common\.expand 技术/ }),
    );
    expect(screen.getByRole("option", { name: "前端" })).toBeTruthy();

    fireEvent.click(screen.getByRole("option", { name: "框架" }));
    await waitFor(() => {
      expect(mocks.moveFeed).toHaveBeenCalledWith({
        id: "feed-1",
        folderId: "grand",
      });
    });
    expect(mocks.updateFeed).not.toHaveBeenCalled();

    mocks.moveFeed.mockClear();
    await openSelect("feeds.edit_folder_label");
    fireEvent.click(
      await screen.findByRole("option", { name: "feeds.no_folder" }),
    );
    await waitFor(() => {
      expect(mocks.moveFeed).toHaveBeenCalledWith({
        id: "feed-1",
        folderId: null,
      });
    });
  });

  it("文件夹同名不同层级按 value 区分，选子级 PATCH 到子级", async () => {
    mocks.folders.current = [
      buildFolder({ id: "parent", name: "专题", sortOrder: 0 }),
      buildFolder({ id: "child", name: "专题", parentId: "parent", sortOrder: 0 }),
    ];
    renderDialog(buildFeed({ folderId: "parent" }));
    await openSelect("feeds.edit_folder_label");
    const options = await screen.findAllByRole("option", { name: "专题" });
    expect(options).toHaveLength(2);
    expect(
      options[1]!.closest('[data-folder-tree-depth="1"]')?.className,
    ).toContain("border-l");
    fireEvent.click(options[1]!);
    await waitFor(() => {
      expect(mocks.moveFeed).toHaveBeenCalledWith({
        id: "feed-1",
        folderId: "child",
      });
    });
  });

  it("文件夹 PATCH 失败回滚到已保存值并显示错误条；queue 保证后一个标题 PUT 带最新 folderId", async () => {
    mocks.folders.current = [
      buildFolder({ id: "folder-1", name: "技术" }),
      buildFolder({ id: "folder-2", name: "前端" }),
    ];
    renderDialog(buildFeed({ folderId: "folder-1" }));

    mocks.moveFeed.mockRejectedValueOnce(new Error("fail"));
    await openSelect("feeds.edit_folder_label");
    fireEvent.click(await screen.findByRole("option", { name: "前端" }));
    await waitFor(() => {
      expect(screen.getByRole("alert").textContent).toBe("feeds.update_failed");
    });
    const trigger = screen.getByRole("button", {
      name: /feeds\.edit_folder_label/,
    });
    expect(trigger.textContent).toContain("技术");

    // 文件夹 PATCH 未完成时标题失焦，标题 PUT 入队并在执行时读取最新 savedRef.folderId
    mocks.moveFeed.mockClear();
    const movePending = deferred<void>();
    mocks.moveFeed.mockReturnValueOnce(movePending.promise);
    await openSelect("feeds.edit_folder_label");
    fireEvent.click(await screen.findByRole("option", { name: "前端" }));
    const titleInput = screen.getByLabelText("feeds.feed_title");
    fireEvent.change(titleInput, { target: { value: "换文件夹后标题" } });
    fireEvent.blur(titleInput);
    expect(mocks.updateFeed).not.toHaveBeenCalled();
    movePending.resolve();
    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledWith({
        id: "feed-1",
        title: "换文件夹后标题",
        folderId: "folder-2",
      });
    });
  });

  it("图标角标覆盖即时保存：范围 / 逐徽标显隐 / 开关；失败回滚并显示错误条", async () => {
    mocks.updateFeedBadges.mockResolvedValue({});
    renderDialog(buildFeed({ iconBadgeOverrides: null }));
    goToSection("feeds.edit_section_reading");
    const card = screen.getByTestId("feed-badge-overrides");

    fireEvent.click(
      within(card).getByRole("button", { name: "feeds.feed_badge_scope_entries" }),
    );
    await waitFor(() =>
      expect(mocks.updateFeedBadges).toHaveBeenCalledWith({
        id: "feed-1",
        overrides: { scope: "entries" },
      }),
    );

    const viewRow = card.querySelector('[data-badge-key="view"]') as HTMLElement;
    fireEvent.click(
      within(viewRow).getByRole("button", { name: "feeds.feed_badge_hide" }),
    );
    await waitFor(() =>
      expect(mocks.updateFeedBadges).toHaveBeenLastCalledWith({
        id: "feed-1",
        overrides: { scope: "entries", visibility: { view: "hide" } },
      }),
    );

    mocks.updateFeedBadges.mockRejectedValueOnce(new Error("boom"));
    fireEvent.click(within(card).getByRole("button", { name: "feeds.on" }));
    await waitFor(() =>
      expect(mocks.updateFeedBadges).toHaveBeenLastCalledWith({
        id: "feed-1",
        overrides: { scope: "entries", visibility: { view: "hide" }, enabled: true },
      }),
    );
    await waitFor(() =>
      expect(screen.getByText("feeds.update_failed")).toBeTruthy(),
    );
    // 失败回滚到最近一次确认值：开关回到跟随全局，范围与逐徽标保留
    expect(
      within(card)
        .getByRole("button", { name: "feeds.follow_global", pressed: true })
        .textContent,
    ).toBeTruthy();
  });

  it("正文打开方式：显示RSS原文排第一，标签旁带问号说明", () => {
    renderDialog();
    goToSection("feeds.edit_section_reading");

    const label = screen.getByText("feeds.reader_mode");
    const row = label.parentElement!.parentElement!;
    expect(within(row).getByLabelText("common.more_info")).toBeTruthy();
    const optionNames = within(row)
      .getAllByRole("button")
      .map((button) => button.getAttribute("aria-label") || button.textContent?.trim())
      .filter((name): name is string => Boolean(name?.startsWith("feeds.")));
    expect(optionNames).toEqual([
      "feeds.reader_mode_off",
      "feeds.follow_global",
      "feeds.reader_mode_on",
      "feeds.reader_mode_site",
    ]);
  });

  it("AI / 阅读开关即时 PATCH 只发变更字段；失败回滚 + 错误条", async () => {
    renderDialog(
      buildFeed({
        autoTranslate: null,
        autoSummary: null,
        qualityAutoScore: null,
        articleMode: null,
        readerMode: null,
      }),
    );
    goToSection("feeds.edit_section_ai");

    fireEvent.click(
      within(screen.getByText("feeds.auto_translate").parentElement!).getByRole(
        "button",
        { name: "feeds.on" },
      ),
    );
    await waitFor(() =>
      expect(mocks.updateFeedAI).toHaveBeenCalledWith({
        id: "feed-1",
        autoTranslate: true,
      }),
    );
    fireEvent.click(
      within(screen.getByText("feeds.auto_summary").parentElement!).getByRole(
        "button",
        { name: "feeds.off" },
      ),
    );
    await waitFor(() =>
      expect(mocks.updateFeedAI).toHaveBeenCalledWith({
        id: "feed-1",
        autoSummary: false,
      }),
    );
    fireEvent.click(
      within(
        screen.getByText("feeds.quality_auto_score").parentElement!,
      ).getByRole("button", { name: "feeds.off" }),
    );
    await waitFor(() =>
      expect(mocks.updateFeedAI).toHaveBeenCalledWith({
        id: "feed-1",
        qualityAutoScore: false,
      }),
    );

    goToSection("feeds.edit_section_reading");
    fireEvent.click(
      within(
        screen.getByText("feeds.reader_mode").parentElement!.parentElement!,
      ).getByRole("button", { name: "feeds.reader_mode_on" }),
    );
    await waitFor(() =>
      expect(mocks.updateFeedAI).toHaveBeenCalledWith({
        id: "feed-1",
        articleMode: "reader",
      }),
    );

    // 失败回滚：自动翻译从 true 切到 false，失败后回到 true
    goToSection("feeds.edit_section_ai");
    const translateRow = screen.getByText("feeds.auto_translate").parentElement!;
    const pending = deferred<void>();
    mocks.updateFeedAI.mockReturnValueOnce(pending.promise);
    fireEvent.click(
      within(translateRow).getByRole("button", { name: "feeds.off" }),
    );
    expect(
      within(translateRow).getByRole("button", { name: "feeds.off" }).className,
    ).toContain("bg-item-active");
    pending.reject(new Error("fail"));
    await waitFor(() => {
      expect(screen.getByRole("alert").textContent).toBe("feeds.update_failed");
    });
    expect(
      within(translateRow).getByRole("button", { name: "feeds.on" }).className,
    ).toContain("bg-item-active");
  });

  it("代理模式即时 PATCH，pending 时禁用三态防竞态，成功后回显 effective，失败回滚", async () => {
    renderDialog(buildFeed({ proxyMode: "direct" }));
    goToSection("feeds.edit_section_network");
    const proxyRow = screen.getByText("proxy.override_label").parentElement!;
    const buttons = within(proxyRow).getAllByRole("button");

    const pending = deferred<{
      feed: { id: string; proxyMode: string };
      effective: { mode: string; source: string };
    }>();
    mocks.updateFeedProxy.mockReturnValueOnce(pending.promise);
    fireEvent.click(
      within(proxyRow).getByRole("button", { name: "proxy.use_proxy" }),
    );
    expect(mocks.updateFeedProxy).toHaveBeenCalledWith({
      id: "feed-1",
      override: { mode: "proxy" },
    });
    for (const button of buttons) {
      expect((button as HTMLButtonElement).disabled).toBe(true);
    }
    // pending 时再点其它档位被拦
    fireEvent.click(
      within(proxyRow).getByRole("button", { name: "proxy.follow_parent" }),
    );
    expect(mocks.updateFeedProxy).toHaveBeenCalledTimes(1);

    pending.resolve({
      feed: { id: "feed-1", proxyMode: "proxy" },
      effective: { mode: "proxy", source: "feed" },
    });
    await waitFor(() => {
      expect(
        within(proxyRow).getByRole("button", { name: "proxy.use_proxy" })
          .className,
      ).toContain("bg-item-active");
    });
    expect(
      screen.getByText((_, element) =>
        Boolean(
          element?.getAttribute("data-slot") === "proxy-effective" &&
            element.getAttribute("data-mode") === "proxy",
        ),
      ),
    ).toBeTruthy();

    // 失败回滚：从 proxy 切 direct 失败后回到 proxy
    mocks.updateFeedProxy.mockRejectedValueOnce(new Error("fail"));
    fireEvent.click(
      within(proxyRow).getByRole("button", { name: "proxy.direct" }),
    );
    await waitFor(() => {
      expect(screen.getByRole("alert").textContent).toBe("feeds.update_failed");
    });
    expect(
      within(proxyRow).getByRole("button", { name: "proxy.use_proxy" })
        .className,
    ).toContain("bg-item-active");
    for (const button of buttons) {
      expect((button as HTMLButtonElement).disabled).toBe(false);
    }
  });

  it("URL 编辑态：Enter / blur / 确认图标提交，成功退出编辑并刷新订阅，不再关闭弹窗", async () => {
    renderDialog();
    const editButton = screen.getByRole("button", { name: "feeds.url_edit" });
    fireEvent.click(editButton);
    const input = screen.getByLabelText("feeds.feed_url") as HTMLInputElement;
    expect(input.readOnly).toBe(false);

    fireEvent.change(input, { target: { value: "https://new.example.com/rss" } });
    fireEvent.keyDown(input, { key: "Enter" });
    await waitFor(() => {
      expect(mocks.getFeedMergePreview).toHaveBeenCalledWith(
        "feed-1",
        "https://new.example.com/rss",
      );
    });
    await waitFor(() => {
      expect(mocks.updateFeedUrl).toHaveBeenCalledWith(
        "feed-1",
        "https://new.example.com/rss",
      );
    });
    expect(mocks.refreshFeeds).toHaveBeenCalledWith(["feed-1"], true);
    expect(mocks.invalidateQueries).toHaveBeenCalledWith({
      queryKey: ["feeds"],
    });
    expect(mocks.onOpenChange).not.toHaveBeenCalledWith(false);
    await waitFor(() => expect(input.readOnly).toBe(true));
    expect(screen.getByRole("button", { name: "feeds.url_edit" })).toBeTruthy();

    // blur 提交另一条地址
    mocks.getFeedMergePreview.mockClear();
    mocks.updateFeedUrl.mockClear();
    fireEvent.click(screen.getByRole("button", { name: "feeds.url_edit" }));
    fireEvent.change(input, { target: { value: "https://blur.example.com/rss" } });
    fireEvent.blur(input);
    await waitFor(() => {
      expect(mocks.updateFeedUrl).toHaveBeenCalledWith(
        "feed-1",
        "https://blur.example.com/rss",
      );
    });
    await waitFor(() => expect(input.readOnly).toBe(true));

    // 确认图标提交
    mocks.updateFeedUrl.mockClear();
    fireEvent.click(screen.getByRole("button", { name: "feeds.url_edit" }));
    fireEvent.change(input, { target: { value: "https://check.example.com/rss" } });
    fireEvent.click(
      screen.getByRole("button", { name: "feeds.url_edit_confirm" }),
    );
    await waitFor(() => {
      expect(mocks.updateFeedUrl).toHaveBeenCalledWith(
        "feed-1",
        "https://check.example.com/rss",
      );
    });
  });

  it("URL 取消修改不触发失焦提交并复位原地址；非法地址内联报错且不发请求", async () => {
    renderDialog();
    fireEvent.click(screen.getByRole("button", { name: "feeds.url_edit" }));
    const input = screen.getByLabelText("feeds.feed_url") as HTMLInputElement;
    fireEvent.change(input, { target: { value: "https://cancel.example.com/rss" } });
    const cancel = screen.getByRole("button", { name: "feeds.url_edit_cancel" });
    fireEvent.mouseDown(cancel);
    fireEvent.click(cancel);
    expect(mocks.getFeedMergePreview).not.toHaveBeenCalled();
    expect(mocks.updateFeedUrl).not.toHaveBeenCalled();
    expect(input.value).toBe("https://example.com/feed.xml");
    expect(input.readOnly).toBe(true);

    fireEvent.click(screen.getByRole("button", { name: "feeds.url_edit" }));
    fireEvent.change(input, { target: { value: "not-a-url" } });
    fireEvent.keyDown(input, { key: "Enter" });
    await waitFor(() => {
      expect(screen.getByText("feeds.url_invalid")).toBeTruthy();
    });
    expect(mocks.getFeedMergePreview).not.toHaveBeenCalled();
    expect(mocks.updateFeedUrl).not.toHaveBeenCalled();
    expect(input.readOnly).toBe(false);
  });

  it("URL 冲突显示内联卡片，取消/确认合并在卡片内；取消复位地址退出编辑", async () => {
    mocks.getFeedMergePreview.mockResolvedValueOnce({
      source: { id: "feed-1", title: "Feed Title", entries: 3, starred: 1 },
      target: { id: "feed-2", title: "Other Feed", entries: 5, starred: 2 },
    });
    renderDialog();
    fireEvent.click(screen.getByRole("button", { name: "feeds.url_edit" }));
    const input = screen.getByLabelText("feeds.feed_url") as HTMLInputElement;
    fireEvent.change(input, { target: { value: "https://taken.example.com/rss" } });
    fireEvent.keyDown(input, { key: "Enter" });
    await waitFor(() => {
      expect(screen.getByText("feeds.url_conflict_title")).toBeTruthy();
    });
    expect(mocks.updateFeedUrl).not.toHaveBeenCalled();
    expect(screen.queryByRole("button", { name: "actions.save" })).toBeNull();
    const cancel = screen.getByRole("button", { name: "actions.cancel" });
    const confirm = screen.getByRole("button", {
      name: "feeds.url_merge_confirm",
    });
    // 取消 / 确认合并按钮与冲突标题在同一张内联卡片里
    expect(screen.getByText("feeds.url_conflict_title").closest("div"))
      .toBe(cancel.closest("div")?.parentElement ?? null);
    expect(cancel.closest("div")).toBe(confirm.closest("div"));

    fireEvent.click(cancel);
    await waitFor(() => {
      expect(screen.queryByText("feeds.url_conflict_title")).toBeNull();
    });
    const afterInput = screen.getByLabelText("feeds.feed_url") as HTMLInputElement;
    expect(afterInput.value).toBe("https://example.com/feed.xml");
    expect(afterInput.readOnly).toBe(true);
    expect(screen.getByRole("button", { name: "feeds.url_edit" })).toBeTruthy();
  });

  it("URL 冲突确认合并：卡片内按钮触发 mergeFeed 并关闭弹窗", async () => {
    mocks.getFeedMergePreview.mockResolvedValueOnce({
      source: { id: "feed-1", title: "Feed Title", entries: 3, starred: 1 },
      target: { id: "feed-2", title: "Other Feed", entries: 5, starred: 2 },
    });
    renderDialog();
    fireEvent.click(screen.getByRole("button", { name: "feeds.url_edit" }));
    const input = screen.getByLabelText("feeds.feed_url");
    fireEvent.change(input, { target: { value: "https://taken.example.com/rss" } });
    fireEvent.blur(input);
    await waitFor(() => {
      expect(screen.getByText("feeds.url_conflict_title")).toBeTruthy();
    });
    fireEvent.click(
      screen.getByRole("button", { name: "feeds.url_merge_confirm" }),
    );
    await waitFor(() => {
      expect(mocks.mergeFeed).toHaveBeenCalledWith("feed-1", "feed-2");
    });
    expect(mocks.onOpenChange).toHaveBeenCalledWith(false);
  });

  it("URL PATCH 返回 409 时二次探测并转内联冲突卡片", async () => {
    mocks.getFeedMergePreview
      .mockResolvedValueOnce({
        source: { id: "feed-1", title: "Feed Title", entries: 3, starred: 1 },
        target: null,
      })
      .mockResolvedValueOnce({
        source: { id: "feed-1", title: "Feed Title", entries: 3, starred: 1 },
        target: { id: "feed-2", title: "Other Feed", entries: 5, starred: 2 },
      });
    mocks.updateFeedUrl.mockRejectedValueOnce(new ApiError("conflict", 409));
    renderDialog();
    fireEvent.click(screen.getByRole("button", { name: "feeds.url_edit" }));
    const input = screen.getByLabelText("feeds.feed_url");
    fireEvent.change(input, { target: { value: "https://race.example.com/rss" } });
    fireEvent.keyDown(input, { key: "Enter" });
    await waitFor(() => {
      expect(screen.getByText("feeds.url_conflict_title")).toBeTruthy();
    });
    expect(mocks.getFeedMergePreview).toHaveBeenCalledTimes(2);
    expect(screen.getByRole("button", { name: "feeds.url_merge_confirm" })).toBeTruthy();
  });

  it("URL PATCH 409 二次探测仍无目标时退回通用冲突提示并保留编辑态", async () => {
    mocks.getFeedMergePreview.mockResolvedValue({
      source: { id: "feed-1", title: "Feed Title", entries: 3, starred: 1 },
      target: null,
    });
    mocks.updateFeedUrl.mockRejectedValueOnce(new ApiError("conflict", 409));
    renderDialog();
    fireEvent.click(screen.getByRole("button", { name: "feeds.url_edit" }));
    const input = screen.getByLabelText("feeds.feed_url") as HTMLInputElement;
    fireEvent.change(input, { target: { value: "https://race.example.com/rss" } });
    fireEvent.keyDown(input, { key: "Enter" });
    await waitFor(() => {
      expect(screen.getByRole("alert").textContent).toBe("feeds.url_conflict_hint");
    });
    expect(screen.queryByText("feeds.url_conflict_title")).toBeNull();
    expect(input.readOnly).toBe(false);
    expect(input.value).toBe("https://race.example.com/rss");
  });

  it("URL 保存失败保留编辑态与草稿并显示错误条", async () => {
    mocks.updateFeedUrl.mockRejectedValueOnce(new Error("boom"));
    renderDialog();
    fireEvent.click(screen.getByRole("button", { name: "feeds.url_edit" }));
    const input = screen.getByLabelText("feeds.feed_url") as HTMLInputElement;
    fireEvent.change(input, { target: { value: "https://fail.example.com/rss" } });
    fireEvent.keyDown(input, { key: "Enter" });
    await waitFor(() => {
      expect(screen.getByRole("alert").textContent).toBe("feeds.update_failed");
    });
    expect(input.readOnly).toBe(false);
    expect(input.value).toBe("https://fail.example.com/rss");
    expect(screen.getByRole("button", { name: "feeds.url_edit_cancel" })).toBeTruthy();
  });

  it("feeds 刷新（同 feed.id）不重置草稿和当前分区；切换 feed.id 才重新初始化", () => {
    const firstFeed = buildFeed();
    const { rerender } = renderDialog(firstFeed);
    goToSection("feeds.edit_section_ai");
    const textarea = screen.getByLabelText("feeds.summary_prompt_reminder");
    fireEvent.change(textarea, { target: { value: "未保存草稿" } });

    rerender(
      <EditFeedDialog
        feed={buildFeed({ title: "服务端刷新后的标题" })}
        open
        onOpenChange={mocks.onOpenChange}
      />,
    );
    expect(screen.getByLabelText("feeds.summary_prompt_reminder")).toHaveProperty(
      "value",
      "未保存草稿",
    );
    expect(
      screen
        .getByRole("button", { name: "feeds.edit_section_ai" })
        .getAttribute("aria-current"),
    ).toBe("true");

    rerender(
      <EditFeedDialog
        feed={buildFeed({ id: "feed-2", title: "第二个订阅" })}
        open
        onOpenChange={mocks.onOpenChange}
      />,
    );
    expect(
      screen
        .getByRole("button", { name: "feeds.edit_section_general" })
        .getAttribute("aria-current"),
    ).toBe("true");
    expect(screen.getByLabelText("feeds.feed_title")).toHaveProperty(
      "value",
      "第二个订阅",
    );
  });

  it("规则分区保留即时启停，旧保存文案已替换为自动保存口径", async () => {
    mocks.rules.current = [buildRule()];
    renderDialog();
    goToRuleSection();
    expect(screen.getByText("feeds.edit_rules_live_hint")).toBeTruthy();
    expect(screen.queryByRole("button", { name: "actions.save" })).toBeNull();
    const toggle = screen.getByRole("switch", {
      name: "feeds.edit_rules_toggle_aria",
    });
    fireEvent.click(toggle);
    await waitFor(() => {
      expect(mocks.updateFilter).toHaveBeenCalledWith({
        id: "rule-1",
        payload: expect.objectContaining({
          name: "只看评测",
          enabled: false,
          position: 0,
        }),
      });
    });
  });

  it("移动端 390 宽有 6 个等宽 tab（无图标、规则角标保留），没有底部 footer", () => {
    const originalWidth = window.innerWidth;
    Object.defineProperty(window, "innerWidth", {
      writable: true,
      configurable: true,
      value: 390,
    });
    mocks.rules.current = [buildRule()];
    try {
      renderDialog();
      const tabs = screen.getAllByRole("tab");
      expect(tabs).toHaveLength(6);
      expect(tabs.map((tab) => tab.textContent)).toContain(
        "feeds.edit_section_plugins",
      );
      for (const tab of tabs) {
        expect(tab.querySelector("svg")).toBeNull();
        expect(tab.className).toContain("flex-1");
        // 英文「From plugins」可换行不截断
        expect(tab.className).toContain("whitespace-normal");
        expect(tab.className).toContain("min-h-8");
        expect(tab.firstElementChild?.className).not.toContain("truncate");
      }
      expect(within(tabs[1]!).getByText("1")).toBeTruthy();
      expect(screen.queryByRole("button", { name: "actions.save" })).toBeNull();
      expect(screen.queryByRole("button", { name: "actions.cancel" })).toBeNull();

      fireEvent.click(
        screen.getByRole("tab", { name: "feeds.edit_section_plugins" }),
      );
      expect(screen.getByTestId("feed-plugins-empty")).toBeTruthy();
    } finally {
      Object.defineProperty(window, "innerWidth", {
        writable: true,
        configurable: true,
        value: originalWidth,
      });
    }
  });

  it("来自插件空态：虚线卡片 + 图标 + 严格中英文案；只有非 page 贡献也视为空", async () => {
    mocks.surfaceContribs.current = [
      {
        plugin: "only-action",
        id: "no-page",
        surface: "feed.edit",
        action: "noop",
        label: "无页面",
        selection: "none",
      },
    ];
    renderDialog();
    goToSection("feeds.edit_section_plugins");
    await waitFor(() => expect(mocks.fetchPlugins).toHaveBeenCalled());
    const empty = screen.getByTestId("feed-plugins-empty");
    expect(empty.className).toContain("border-dashed");
    expect(empty.querySelector("svg")).not.toBeNull();
    expect(within(empty).getByText("feeds.edit_plugins_empty_title")).toBeTruthy();
    expect(within(empty).getByText("feeds.edit_plugins_empty_desc")).toBeTruthy();
    expect(screen.queryByText("only-action")).toBeNull();
  });

  it("来自插件：feed.edit 声明式面板按插件分组渲染，传入单订阅 feedIds", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      buildPluginMeta({ id: "r18guard", name: "R18 保护" }),
    ]);
    mocks.surfaceContribs.current = [
      {
        plugin: "r18guard",
        id: "feed-panel",
        surface: "feed.edit",
        action: "feedPanel",
        label: "标为 R18",
        panel: true,
        selection: "single",
      },
    ];
    renderDialog(buildFeed({ id: "feed-1", title: "当前订阅" }));
    goToSection("feeds.edit_section_plugins");
    await waitFor(() => expect(screen.getByText("R18 保护")).toBeTruthy());
    const section = document.querySelector<HTMLElement>(
      'section[data-plugin-id="r18guard"]',
    );
    expect(section).not.toBeNull();
    const panel = within(section!).getByTestId("feed-plugin-panel-feed-panel");
    const declarative = within(panel).getByTestId("mock-declarative-panel-feedPanel");
    expect(declarative.getAttribute("data-plugin")).toBe("r18guard");
    expect(declarative.getAttribute("data-surface")).toBe("feed.edit");
    expect(declarative.getAttribute("data-selection")).toBe('{"feedIds":["feed-1"]}');
    expect(screen.queryByTestId("mock-sandbox-r18guard")).toBeNull();
  });

  it("来自插件：按 pluginId 合并统一 area 与沙箱 page，order/id 排序、selection feedIds、feed 上下文、折叠展开", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      buildPluginMeta({ id: "bili", name: "B 站", icon: "bell" }),
    ]);
    mocks.areaContribs.current = [
      {
        id: "bili:area-2",
        plugin: "bili",
        area: "feed.edit",
        title: "设置 A",
        order: 2,
      },
      {
        id: "bili:area-1",
        plugin: "bili",
        area: "feed.edit",
        title: "设置 B",
        order: 1,
        variant: "block",
      } as unknown as AreaContribution,
      {
        id: "other:area",
        plugin: "other-plugin",
        area: "feed.edit",
        title: "其它设置",
        order: 0,
      },
    ];
    mocks.surfaceContribs.current = [
      {
        plugin: "bili",
        id: "bili-page",
        surface: "feed.edit",
        action: "",
        label: "B 站自定义",
        page: "index.html",
        selection: "none",
        order: 1.5,
        permissions: ["data"],
      },
      {
        plugin: "bili",
        id: "bili-no-page",
        surface: "feed.edit",
        action: "noop",
        label: "无页面",
        selection: "none",
        order: 0,
      },
    ];
    renderDialog(buildFeed({ title: "当前订阅", url: "https://feed.example.com/rss" }));
    goToSection("feeds.edit_section_plugins");

    await waitFor(() => {
      expect(screen.getByText("B 站")).toBeTruthy();
    });
    const biliSection = document.querySelector<HTMLElement>(
      'section[data-plugin-id="bili"]',
    );
    expect(biliSection).not.toBeNull();
    const groupButton = within(biliSection!).getByRole("button", {
      name: /B 站/,
    });
    expect(groupButton.textContent).toContain("3 项");
    expect(groupButton.getAttribute("aria-expanded")).toBe("true");
    const panelId = groupButton.getAttribute("aria-controls");
    expect(panelId).toBeTruthy();
    expect(biliSection!.querySelector(`#${panelId}`)).not.toBeNull();
    expect(within(biliSection!).getByText("B 站")).toBeTruthy();
    expect(biliSection!.querySelector("svg")).not.toBeNull();

    // 组内 order/id 排序：area-1(1) → bili-page(1.5) → area-2(2)；非 page 的 surface 不渲染
    const entryNodes = Array.from(
      biliSection!.querySelectorAll<HTMLElement>(
        '[data-testid^="feed-plugin-area-"], [data-testid^="feed-plugin-surface-"]',
      ),
    );
    expect(entryNodes.map((node) => node.getAttribute("data-testid"))).toEqual([
      "feed-plugin-area-bili:area-1",
      "feed-plugin-surface-bili-page",
      "feed-plugin-area-bili:area-2",
    ]);
    expect(screen.queryByTestId("feed-plugin-surface-bili-no-page")).toBeNull();

    // 统一 area：AreaEntry 传 settings/block 与 feedIds selection
    const area1 = screen.getByTestId("mock-area-bili:area-1");
    expect(area1.getAttribute("data-variant")).toBe("block");
    expect(area1.getAttribute("data-feed-ids")).toBe('["feed-1"]');
    const area2 = screen.getByTestId("mock-area-bili:area-2");
    expect(area2.getAttribute("data-variant")).toBe("settings");
    expect(area2.getAttribute("data-feed-ids")).toBe('["feed-1"]');

    // 沙箱页：page/title/permissions/feed 上下文 + 稳定高度容器 + aria
    const sandbox = screen.getByTestId("mock-sandbox-bili");
    expect(sandbox.getAttribute("data-page")).toBe("index.html");
    expect(sandbox.getAttribute("data-title")).toBe("B 站自定义");
    expect(sandbox.getAttribute("data-permissions")).toBe('["data"]');
    const feedContext = JSON.parse(sandbox.getAttribute("data-feed") ?? "null");
    expect(feedContext).toEqual({
      id: "feed-1",
      title: "当前订阅",
      url: "https://feed.example.com/rss",
      type: "article",
    });
    const region = screen.getByRole("region", { name: "B 站自定义" });
    expect(region.querySelector(".h-\\[260px\\]")).not.toBeNull();

    // 另一个插件的显示名回退 pluginId
    const otherSection = document.querySelector<HTMLElement>(
      'section[data-plugin-id="other-plugin"]',
    );
    expect(within(otherSection!).getByText("other-plugin")).toBeTruthy();
    expect(within(otherSection!).getByText("1 项")).toBeTruthy();
    expect(
      within(otherSection!).getByTestId("mock-area-other:area"),
    ).toBeTruthy();

    // 默认展开，点击组头折叠，再点展开
    fireEvent.click(groupButton);
    expect(groupButton.getAttribute("aria-expanded")).toBe("false");
    expect(biliSection!.querySelector(`#${panelId}`)).toBeNull();
    expect(screen.queryByTestId("mock-area-bili:area-1")).toBeNull();
    fireEvent.click(groupButton);
    expect(groupButton.getAttribute("aria-expanded")).toBe("true");
    expect(screen.getByTestId("mock-area-bili:area-1")).toBeTruthy();
  });

  it("feed.edit 内嵌沙箱的 navigate：settings 打开插件设置页；entryId/viewId 静默忽略", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      buildPluginMeta({ id: "bili", name: "B 站" }),
    ]);
    mocks.surfaceContribs.current = [
      {
        plugin: "bili",
        id: "bili-page",
        surface: "feed.edit",
        action: "",
        label: "B 站自定义",
        page: "index.html",
        selection: "none",
        permissions: ["data"],
      },
    ];
    renderDialog(buildFeed({ id: "feed-1", title: "当前订阅" }));
    goToSection("feeds.edit_section_plugins");
    await waitFor(() => screen.getByTestId("mock-sandbox-bili"));

    expect(typeof mocks.navigate).toBe("function");
    // 没有列表上下文：entryId / viewId 被静默忽略，不打开设置弹窗
    mocks.navigate?.({ entryId: "e9", viewId: "stats" });
    expect(useSettingsModalStore.getState().open).toBe(false);

    mocks.navigate?.({ settings: true });
    expect(useSettingsModalStore.getState().open).toBe(true);
    expect(useSettingsModalStore.getState().initialTab).toBe("plugins");
  });

  it("来自插件：surface 按 matchSpec/feedIds/hosts/types 过滤后再分组计数，area 按 selection 过滤并保留 entry 形态", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      buildPluginMeta({ id: "range", name: "范围插件" }),
    ]);
    mocks.areaContribs.current = [
      {
        id: "range:entry",
        plugin: "range",
        area: "feed.edit",
        title: "整行入口",
        selection: "single",
        variant: "entry",
      },
      {
        id: "range:hidden",
        plugin: "range",
        area: "feed.edit",
        title: "隐藏项",
        visible: false,
      },
    ];
    mocks.surfaceContribs.current = [
      {
        plugin: "range",
        id: "ok",
        surface: "feed.edit",
        action: "",
        label: "命中页",
        page: "index.html",
        selection: "none",
        order: 2,
        matchSpec: {
          feedIds: [1],
          hosts: ["example.com"],
          types: ["article"],
        },
      },
      {
        plugin: "range",
        id: "wrong-feed",
        surface: "feed.edit",
        action: "",
        label: "错订阅",
        page: "index.html",
        selection: "none",
        order: 0,
        matchSpec: { feedIds: [999] },
      },
      {
        plugin: "range",
        id: "wrong-host",
        surface: "feed.edit",
        action: "",
        label: "错主机",
        page: "index.html",
        selection: "none",
        order: 0,
        matchSpec: { hosts: ["other.com"] },
      },
      {
        plugin: "range",
        id: "wrong-type",
        surface: "feed.edit",
        action: "",
        label: "错类型",
        page: "index.html",
        selection: "none",
        order: 0,
        matchSpec: { types: ["video"] },
      },
    ];
    renderDialog(buildFeed({ id: "1" }));
    goToSection("feeds.edit_section_plugins");
    await waitFor(() => expect(screen.getByText("范围插件")).toBeTruthy());

    const section = document.querySelector<HTMLElement>(
      'section[data-plugin-id="range"]',
    )!;
    const groupButton = within(section).getByRole("button", {
      name: /范围插件/,
    });
    // 1 个命中 area + 1 个命中 surface；隐藏/不命中项不渲染、不计数
    expect(groupButton.textContent).toContain("2 项");
    expect(screen.getByTestId("feed-plugin-area-range:entry")).toBeTruthy();
    expect(screen.getByTestId("feed-plugin-surface-ok")).toBeTruthy();
    expect(screen.queryByTestId("feed-plugin-area-range:hidden")).toBeNull();
    expect(screen.queryByTestId("feed-plugin-surface-wrong-feed")).toBeNull();
    expect(screen.queryByTestId("feed-plugin-surface-wrong-host")).toBeNull();
    expect(screen.queryByTestId("feed-plugin-surface-wrong-type")).toBeNull();

    const area = screen.getByTestId("mock-area-range:entry");
    expect(area.getAttribute("data-variant")).toBe("settings");
    // 入口形态由 contribution.variant 保留（AreaEntry 内部渲染），未被宿主强转丢失
    expect(area.getAttribute("data-contribution-variant")).toBe("entry");
    expect(area.getAttribute("data-feed-ids")).toBe('["1"]');
  });

  it("来自插件：同 order 同 id 时按 kind 兜底排序，且插件分组 aria-controls 不会因清洗撞名", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      buildPluginMeta({ id: "a.b", name: "点插件" }),
      buildPluginMeta({ id: "a-b", name: "横线插件" }),
    ]);
    mocks.areaContribs.current = [
      {
        id: "tie",
        plugin: "a.b",
        area: "feed.edit",
        title: "同序区",
        order: 1,
      },
      { id: "a-b:entry", plugin: "a-b", area: "feed.edit", title: "横线入口" },
    ];
    mocks.surfaceContribs.current = [
      {
        plugin: "a.b",
        id: "tie",
        surface: "feed.edit",
        action: "",
        label: "同序页",
        page: "index.html",
        selection: "none",
        order: 1,
      },
    ];
    renderDialog();
    goToSection("feeds.edit_section_plugins");
    await waitFor(() => expect(screen.getByText("点插件")).toBeTruthy());
    await waitFor(() => expect(screen.getByText("横线插件")).toBeTruthy());
    const tieSection = document.querySelector<HTMLElement>(
      'section[data-plugin-id="a.b"]',
    )!;
    const nodes = Array.from(
      tieSection.querySelectorAll<HTMLElement>(
        '[data-testid^="feed-plugin-area-"], [data-testid^="feed-plugin-surface-"]',
      ),
    );
    expect(nodes.map((node) => node.getAttribute("data-testid"))).toEqual([
      "feed-plugin-area-tie",
      "feed-plugin-surface-tie",
    ]);

    // 两个 pluginId 清洗后同为 a-b：分组索引参与 id，aria-controls 仍唯一且各自指向自己的面板
    const btnA = within(tieSection).getByRole("button", { name: /点插件/ });
    const panelA = btnA.getAttribute("aria-controls")!;
    expect(tieSection.querySelector(`#${panelA}`)).not.toBeNull();
    const otherSection = document.querySelector<HTMLElement>(
      'section[data-plugin-id="a-b"]',
    )!;
    const btnB = within(otherSection).getByRole("button", { name: /横线插件/ });
    const panelB = btnB.getAttribute("aria-controls")!;
    expect(panelB).not.toBe(panelA);
    expect(otherSection.querySelector(`#${panelB}`)).not.toBeNull();
  });

  it("fetchPlugins 失败时插件分组名回退 pluginId，且沙箱页仍按插件显示", async () => {
    mocks.fetchPlugins.mockRejectedValueOnce(new Error("offline"));
    mocks.surfaceContribs.current = [
      {
        plugin: "ghost-plugin",
        id: "ghost-page",
        surface: "feed.edit",
        action: "",
        label: "幽灵设置",
        page: "index.html",
        selection: "none",
      },
    ];
    renderDialog();
    goToSection("feeds.edit_section_plugins");
    await waitFor(() => {
      expect(screen.getByText("ghost-plugin")).toBeTruthy();
    });
    expect(screen.getByTestId("mock-sandbox-ghost-plugin")).toBeTruthy();
    const ghostButton = screen.getByRole("button", { name: /ghost-plugin/ });
    expect(ghostButton).toBeTruthy();
    // 回退名 + 插件元信息缺失时仍渲染默认图标
    expect(ghostButton.querySelector("svg")).not.toBeNull();
  });
});

function goToRuleSection() {
  fireEvent.click(
    screen.getByRole("button", { name: /feeds\.edit_section_rules/ }),
  );
}

function buildSyncPlugin(overrides: Partial<PluginMeta> = {}): PluginMeta {
  return buildPluginMeta({
    id: "miniflux",
    name: "Miniflux 适配",
    enabled: true,
    sync: {
      feedOperations: ["create", "update", "delete"],
      feedFields: [
        {
          id: "category",
          label: "分类",
          type: "select",
          options: [
            { value: "tech", label: "Tech" },
            { value: "news", label: "News" },
          ],
          contexts: ["create", "edit"],
        },
        {
          id: "note",
          label: "备注",
          type: "textarea",
          default: "默认备注",
        },
        { id: "token", label: "Token", type: "password" },
      ],
    },
    ...overrides,
  });
}

function buildPluginFeed(overrides: Partial<Feed> = {}): Feed {
  return buildFeed({
    sourceType: "plugin",
    syncSource: { pluginId: "miniflux", label: "Miniflux" },
    syncFields: { category: "tech", note: "已有备注", token: "secret" },
    ...overrides,
  });
}

describe("EditFeedDialog 同步源字段（合入主树即时保存）", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mocks.updateFeed.mockImplementation(async (payload: {
      id: string;
      title?: string;
      folderId?: string;
      summaryPromptReminder?: string;
    }) =>
      buildFeed({
        id: payload.id,
        title: payload.title || "默认标题",
        folderId: payload.folderId ?? "folder-1",
        summaryPromptReminder: payload.summaryPromptReminder ?? "",
      }),
    );
    mocks.updateFeedUrl.mockResolvedValue(undefined);
    mocks.refreshFeeds.mockResolvedValue(undefined);
    mocks.getFeedMergePreview.mockResolvedValue({
      source: { id: "feed-1", title: "Feed Title", entries: 1, starred: 0 },
      target: null,
    });
    mocks.folders.current = [buildFolder()];
    mocks.rules.current = [];
    mocks.areaContribs.current = [];
    mocks.surfaceContribs.current = [];
    mocks.fetchPlugins.mockResolvedValue([buildSyncPlugin()]);
  });

  it("plugin 源：按插件声明渲染字段和当前值/缺省值；修改失焦单次 PUT 带全量 syncFields，不走合并预览", async () => {
    mocks.updateFeed.mockImplementationOnce(async (payload: Record<string, unknown>) =>
      buildPluginFeed({
        title: payload.title as string,
        folderId: payload.folderId as string,
        summaryPromptReminder: payload.summaryPromptReminder as string,
        url: payload.url as string,
        syncFields: payload.syncFields as Record<string, string>,
      }),
    );
    renderDialog(buildPluginFeed());

    // 同步字段不再出现在「常规」页，而是并入「来自插件」里所属插件的分组卡片
    await waitFor(() => expect(mocks.fetchPlugins).toHaveBeenCalled());
    expect(screen.queryByTestId("sync-fields-card")).toBeNull();
    expect(screen.queryByText("feeds.sync_fields_title")).toBeNull();
    expect(screen.queryByText("备注")).toBeNull();
    goToSection("feeds.edit_section_plugins");
    await waitFor(() => expect(screen.getByText("备注")).toBeTruthy());
    const minifluxGroup = document.querySelector(
      'section[data-plugin-id="miniflux"]',
    ) as HTMLElement;
    expect(minifluxGroup).not.toBeNull();
    const syncCard = within(minifluxGroup).getByTestId("sync-fields-card");
    expect(within(syncCard).getByText("feeds.sync_fields_title")).toBeTruthy();
    expect(within(minifluxGroup).getByText("Miniflux 适配")).toBeTruthy();
    expect(within(syncCard).getByText("分类")).toBeTruthy();
    expect(within(syncCard).getByText("Token")).toBeTruthy();
    expect(within(minifluxGroup).getByText("1 项")).toBeTruthy();
    expect(screen.getByLabelText("备注")).toHaveProperty("value", "已有备注");

    const note = screen.getByLabelText("备注") as HTMLTextAreaElement;
    fireEvent.change(note, { target: { value: "用户改的备注" } });
    fireEvent.blur(note);

    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledWith({
        id: "feed-1",
        title: "Feed Title",
        folderId: "folder-1",
        summaryPromptReminder: "",
        url: "https://example.com/feed.xml",
        syncFields: {
          category: "tech",
          note: "用户改的备注",
          token: "secret",
        },
      });
    });
    expect(mocks.getFeedMergePreview).not.toHaveBeenCalled();
    expect(mocks.updateFeedUrl).not.toHaveBeenCalled();
  });

  it("plugin 源：缺失字段用声明缺省值兜底，空串原样回传", async () => {
    renderDialog(
      buildPluginFeed({ syncFields: { category: "", token: "" } }),
    );
    goToSection("feeds.edit_section_plugins");
    await waitFor(() => expect(screen.getByText("备注")).toBeTruthy());
    const note = screen.getByLabelText("备注") as HTMLTextAreaElement;
    expect(note.value).toBe("默认备注");

    const token = screen.getByLabelText("Token") as HTMLInputElement;
    fireEvent.change(token, { target: { value: "new-secret" } });
    fireEvent.blur(token);

    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledWith(
        expect.objectContaining({
          syncFields: {
            category: "",
            note: "默认备注",
            token: "new-secret",
          },
        }),
      );
    });
  });

  it("已修改的 syncFields 字段不被后台最新值覆盖；未改字段跟随最新，保存带两者当前值", async () => {
    const { rerender } = render(
      <EditFeedDialog
        feed={buildPluginFeed()}
        open
        onOpenChange={mocks.onOpenChange}
      />,
    );
    goToSection("feeds.edit_section_plugins");
    await waitFor(() => expect(screen.getByLabelText("备注")).toBeTruthy());

    const note = screen.getByLabelText("备注") as HTMLTextAreaElement;
    fireEvent.change(note, { target: { value: "用户改的备注" } });

    rerender(
      <EditFeedDialog
        feed={buildPluginFeed({
          syncFields: {
            category: "tech",
            note: "远端新备注",
            token: "new-secret",
          },
        })}
        open
        onOpenChange={mocks.onOpenChange}
      />,
    );

    await waitFor(() => {
      expect(
        (screen.getByLabelText("Token") as HTMLInputElement).value,
      ).toBe("new-secret");
    });
    expect((screen.getByLabelText("备注") as HTMLTextAreaElement).value).toBe(
      "用户改的备注",
    );

    fireEvent.blur(screen.getByLabelText("备注"));
    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledWith(
        expect.objectContaining({
          syncFields: {
            category: "tech",
            note: "用户改的备注",
            token: "new-secret",
          },
        }),
      );
    });
  });

  it("plugin 源：URL 可解锁编辑，走 updateFeedUrl，不走本地合并预览", async () => {
    renderDialog(buildPluginFeed());
    await waitFor(() => expect(mocks.fetchPlugins).toHaveBeenCalled());
    expect(screen.queryByTestId("sync-fields-card")).toBeNull();

    const input = screen.getByLabelText("feeds.feed_url") as HTMLInputElement;
    expect(input.readOnly).toBe(true);
    fireEvent.click(screen.getByRole("button", { name: "feeds.url_edit" }));
    fireEvent.change(input, { target: { value: "https://new.example.com/rss" } });
    fireEvent.click(
      screen.getByRole("button", { name: "feeds.url_edit_confirm" }),
    );

    await waitFor(() => {
      expect(mocks.updateFeedUrl).toHaveBeenCalledWith(
        "feed-1",
        "https://new.example.com/rss",
      );
    });
    expect(mocks.getFeedMergePreview).not.toHaveBeenCalled();
    expect(mocks.updateFeed).not.toHaveBeenCalled();
  });

  it("plugin 源：后端/上游错误原文直接回显，不兜底成通用失败文案", async () => {
    mocks.updateFeedUrl.mockRejectedValueOnce(
      new ApiError("Miniflux 拒绝请求：分类不存在", 400),
    );
    renderDialog(buildPluginFeed());
    await waitFor(() => expect(mocks.fetchPlugins).toHaveBeenCalled());

    const input = screen.getByLabelText("feeds.feed_url") as HTMLInputElement;
    fireEvent.click(screen.getByRole("button", { name: "feeds.url_edit" }));
    fireEvent.change(input, { target: { value: "https://new.example.com/rss" } });
    fireEvent.blur(input);

    await waitFor(() => {
      expect(
        screen.getByText("Miniflux 拒绝请求：分类不存在"),
      ).toBeTruthy();
    });
    expect(mocks.onOpenChange).not.toHaveBeenCalled();
  });

  it("plugin 源停用：远端字段只读保留并提示插件名；本地摘要提示仍可保存且不带 url/syncFields", async () => {
    mocks.fetchPlugins.mockResolvedValue([buildSyncPlugin({ enabled: false })]);
    renderDialog(
      buildPluginFeed({ summaryPromptReminder: "旧提示" }),
    );
    await waitFor(() =>
      expect(
        screen.getByText("feeds.sync_plugin_paused_edit_hint"),
      ).toBeTruthy(),
    );

    const title = screen.getByLabelText("feeds.feed_title") as HTMLInputElement;
    expect(title.readOnly).toBe(true);
    const url = screen.getByLabelText("feeds.feed_url") as HTMLInputElement;
    expect(url.readOnly).toBe(true);
    const editUrl = screen.getByRole("button", {
      name: "feeds.sync_plugin_fields_locked",
    }) as HTMLButtonElement;
    expect(editUrl.disabled).toBe(true);
    expect(screen.queryByTestId("sync-fields-card")).toBeNull();

    goToSection("feeds.edit_section_plugins");
    await waitFor(() =>
      expect(
        screen.getByText("feeds.sync_plugin_paused_edit_hint"),
      ).toBeTruthy(),
    );
    const minifluxGroup = document.querySelector(
      'section[data-plugin-id="miniflux"]',
    ) as HTMLElement;
    expect(minifluxGroup).not.toBeNull();
    expect(
      within(minifluxGroup).getByTestId("sync-fields-card"),
    ).toBeTruthy();
    const note = screen.getByLabelText("备注") as HTMLTextAreaElement;
    expect(note.disabled).toBe(true);
    expect(note.value).toBe("已有备注");

    goToSection("feeds.edit_section_ai");
    const prompt = screen.getByLabelText(
      "feeds.summary_prompt_reminder",
    ) as HTMLTextAreaElement;
    fireEvent.change(prompt, {
      target: { value: "停用期间仍可保存的本地提示" },
    });
    fireEvent.blur(prompt);

    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledWith({
        id: "feed-1",
        title: "Feed Title",
        folderId: "folder-1",
        summaryPromptReminder: "停用期间仍可保存的本地提示",
      });
    });
    const payload = mocks.updateFeed.mock.calls[0]?.[0] as Record<
      string,
      unknown
    >;
    expect(payload).not.toHaveProperty("url");
    expect(payload).not.toHaveProperty("syncFields");
  });

  it("plugin 源：select 字段变更后立即提交全量 syncFields", async () => {
    renderDialog(buildPluginFeed());
    goToSection("feeds.edit_section_plugins");
    await waitFor(() => expect(screen.getByText("分类")).toBeTruthy());

    await openSelect("分类");
    fireEvent.click(await screen.findByRole("option", { name: "News" }));

    await waitFor(() => {
      expect(mocks.updateFeed).toHaveBeenCalledWith(
        expect.objectContaining({
          syncFields: {
            category: "news",
            note: "已有备注",
            token: "secret",
          },
        }),
      );
    });
  });

  it("通用长表单：多个声明字段都在可滚动的编辑弹层主体内", async () => {
    const longFields = Array.from({ length: 12 }, (_, index) => ({
      id: `field_${index + 1}`,
      label: `字段 ${index + 1}`,
      type: "textarea" as const,
      default: `默认值 ${index + 1}`,
    }));
    mocks.fetchPlugins.mockResolvedValue([
      buildPluginMeta({
        id: "long-form-source",
        name: "Long Form Source",
        sync: { feedFields: longFields },
      }),
    ]);
    renderDialog(
      buildFeed({
        sourceType: "plugin",
        syncSource: { pluginId: "long-form-source", label: "Long Form Source" },
        syncFields: {},
      }),
    );
    goToSection("feeds.edit_section_plugins");
    await waitFor(() =>
      expect(screen.getAllByText(/^字段 \d+$/)).toHaveLength(12),
    );
    const scroll = screen.getByTestId("edit-feed-scroll");
    expect(scroll.className).toContain("overflow-y-auto");
    expect(scroll.className).toContain("min-h-0");
    expect(scroll.className).toContain("flex-1");
  });

  it("本地 RSS：插件声明的字段区块不渲染，来自插件保持空态", async () => {
    renderDialog(buildFeed());
    await waitFor(() => expect(mocks.fetchPlugins).toHaveBeenCalled());
    expect(screen.queryByTestId("sync-fields-card")).toBeNull();
    expect(screen.queryByText("feeds.sync_fields_title")).toBeNull();
    expect(screen.queryByText("分类")).toBeNull();
    goToSection("feeds.edit_section_plugins");
    expect(screen.getByTestId("feed-plugins-empty")).toBeTruthy();
  });

  it("同步字段与同一插件的 feed.edit 贡献合并在同一张插件卡里，不出现重复分组", async () => {
    mocks.areaContribs.current = [
      {
        id: "miniflux-settings",
        plugin: "miniflux",
        area: "feed.edit",
        title: "Miniflux 设置",
      } as never,
    ];
    renderDialog(buildPluginFeed());
    goToSection("feeds.edit_section_plugins");
    await waitFor(() =>
      expect(screen.getByTestId("feed-plugin-area-miniflux-settings")).toBeTruthy(),
    );
    const groups = document.querySelectorAll('section[data-plugin-id="miniflux"]');
    expect(groups).toHaveLength(1);
    const group = groups[0] as HTMLElement;
    expect(within(group).getByText("Miniflux 适配")).toBeTruthy();
    expect(within(group).getByTestId("feed-plugin-area-miniflux-settings")).toBeTruthy();
    expect(within(group).getByTestId("sync-fields-card")).toBeTruthy();
    expect(within(group).getByText("2 项")).toBeTruthy();
    expect(within(group).queryByText("feeds.edit_plugins_empty_title")).toBeNull();
  });

  it("托管订阅但插件没有可编辑 sync.feedFields 且无贡献时，来自插件仍显示空态", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      buildSyncPlugin({ sync: { feedFields: [] } }),
    ]);
    renderDialog(buildPluginFeed({ syncFields: {} }));
    await waitFor(() => expect(mocks.fetchPlugins).toHaveBeenCalled());
    goToSection("feeds.edit_section_plugins");
    await waitFor(() => expect(screen.getByTestId("feed-plugins-empty")).toBeTruthy());
    expect(screen.queryByTestId("sync-fields-card")).toBeNull();
  });
});
