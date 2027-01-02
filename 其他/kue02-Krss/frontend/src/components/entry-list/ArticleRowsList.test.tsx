import { fireEvent, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";
import { TooltipProvider } from "@/components/ui/tooltip";
import { translationActions } from "@/stores/translation-store";
import { ArticleRowsList } from "./ArticleRowsList";
import type { Entry, Feed } from "@/types/api";

vi.mock("@/plugins/entry-card-decorations", () => ({
  useEntryCardDecoration: () => "clear",
  getEntryCardDecorationState: () => "clear",
  invalidateEntryCardDecorations: vi.fn(),
  resetEntryCardDecorations: vi.fn(),
}));
vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

vi.mock("@/hooks/useFeedMenuActions", () => ({
  useFeedMenuActions: () => ({
    folders: [],
    onRefresh: vi.fn(),
    onEdit: vi.fn(),
    onDelete: vi.fn(),
    onMoveToFolder: vi.fn(),
    onChangeType: vi.fn(),
  }),
}));

vi.mock("@/hooks/useEntries", () => ({
    useSetNotInterested: () => ({ mutate: vi.fn() }),
    useSetInterested: () => ({ mutate: vi.fn() }),
    useMoreLikeEntry: () => ({ mutate: vi.fn(), isPending: false }),
    useRecommendedCount: () => ({ data: { count: 0 } }),
  useMarkAsRead: () => ({ mutate: vi.fn() }),
  useMarkAsStarred: () => ({ mutate: vi.fn() }),
}));

vi.mock("@/hooks/useFilters", () => ({
  useUnmuteEntry: () => ({ mutate: vi.fn() }),
  useCreateFilterException: () => ({ mutate: vi.fn(), isPending: false }),
  useFilters: () => ({ data: [], isLoading: false, isError: false }),
}));

vi.mock("@/plugins/useContributions", () => ({
  useContributions: () => [],
}));

vi.mock("@/plugins/useInvokePluginAction", () => ({
  useInvokePluginAction: () => ({ mutate: vi.fn(), isPending: false }),
}));

const mocks = vi.hoisted(() => ({
  invokePluginAction: vi.fn(),
}));
vi.mock("@/plugins/api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/plugins/api")>()),
  invokePluginAction: mocks.invokePluginAction,
}));

import { __setPluginAreas, resetPluginAreas } from "@/plugins/useAreas";
import type { AreaContribution } from "@/plugins/areas";

const LIST_ACTION_FIXTURE: AreaContribution = {
  id: "demo:mark",
  plugin: "demo",
  area: "entry.list.actions",
  title: "标记已读",
  icon: "check",
  action: "mark",
  selection: "single",
  visible: true,
};

function makeEntry(overrides: Partial<Entry>): Entry {
  return {
    id: "e1",
    feedId: "f1",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-11-20T00:00:00Z",
    updatedAt: "2026-11-20T00:00:00Z",
    ...overrides,
  } as Entry;
}

function makeFeed(overrides: Partial<Feed>): Feed {
  return {
    id: "f1",
    title: "示例来源",
    ...overrides,
  } as Feed;
}

describe("ArticleRowsList（文章「列表」布局 = rows）", () => {
  it("渲染紧凑行：标题 + 来源名 + 元信息，且无悬停浮层大图", () => {
    const { container } = render(
      <ArticleRowsList
        items={[
          {
            entry: makeEntry({
              id: "e1",
              title: "第一篇标题",
              publishedAt: "2026-11-20T00:00:00Z",
            }),
            feed: makeFeed({ id: "f1", title: "来源甲" }),
          },
        ]}
      />,
    );

    expect(screen.getByTestId("article-rows-list")).toBeTruthy();
    expect(screen.getByText("第一篇标题")).toBeTruthy();
    expect(screen.getByText("来源甲")).toBeTruthy();

    // rows 布局不带图片悬停行 / 浮层大图
    expect(container.querySelector(".krss-hover-img")).toBeNull();
    expect(container.querySelector(".hover-img-thumbnail-wrapper")).toBeNull();
  });

  it("点击行回调 onSelectEntry(entry.id)，选中行带 data-selected", () => {
    const onSelectEntry = vi.fn();
    render(
      <ArticleRowsList
        items={[
          { entry: makeEntry({ id: "e1", title: "已选中" }), feed: makeFeed({}) },
          { entry: makeEntry({ id: "e2", title: "未选中" }), feed: makeFeed({}) },
        ]}
        onSelectEntry={onSelectEntry}
        selectedEntryId="e1"
      />,
    );

    const selectedRow = document.querySelector('[data-entry-id="e1"]');
    const otherRow = document.querySelector('[data-entry-id="e2"]');
    expect(selectedRow?.getAttribute("data-selected")).toBe("true");
    expect(otherRow?.getAttribute("data-selected")).toBeNull();

    fireEvent.click(otherRow as Element);
    expect(onSelectEntry).toHaveBeenCalledWith("e2");
  });
});

/**
 * 列表标题译文：ArticleRowsListRow 直接读 translation-store 的 list 槽，
 * 有译文顶替原文、无译文回落原文，有译文时给一个 done 小徽章。
 * 渲染徽章用到 Radix Tooltip，因此必须包 TooltipProvider。
 */
describe("ArticleRowsList 译文标题", () => {
  const ID = "tr-row-e1";

  afterEach(() => {
    translationActions.clear(ID);
  });

  function renderList(props: {
    targetLanguage?: string;
    onSelectEntry?: (entryId: string) => void;
  }) {
    return render(
      <TooltipProvider>
        <ArticleRowsList
          items={[{ entry: makeEntry({ id: ID, title: "原文标题" }), feed: makeFeed({}) }]}
          targetLanguage={props.targetLanguage}
          onSelectEntry={props.onSelectEntry}
        />
      </TooltipProvider>,
    );
  }

  it("store 里有译文时显示译文标题", () => {
    translationActions.set(ID, "zh-CN", { title: "译文标题" });
    renderList({ targetLanguage: "zh-CN" });
    expect(screen.getByText("译文标题")).toBeTruthy();
    expect(screen.queryByText("原文标题")).toBeNull();
  });

  it("store 里没有译文时显示原文标题", () => {
    renderList({ targetLanguage: "zh-CN" });
    expect(screen.getByText("原文标题")).toBeTruthy();
    expect(screen.queryByText("译文标题")).toBeNull();
  });

  it("有译文时渲染 done 状态小徽章", () => {
    translationActions.set(ID, "zh-CN", { title: "译文标题" });
    const { container } = renderList({ targetLanguage: "zh-CN" });
    const badge = container.querySelector("[data-machine-translated]");
    expect(badge).not.toBeNull();
    expect(badge?.getAttribute("data-translation-state")).toBe("done");
  });

  it("点击带译文的行仍然触发 onSelectEntry", () => {
    translationActions.set(ID, "zh-CN", { title: "译文标题" });
    const onSelectEntry = vi.fn();
    const { container } = renderList({ targetLanguage: "zh-CN", onSelectEntry });
    fireEvent.click(
      container.querySelector(`[data-entry-id="${ID}"]`) as Element,
    );
    expect(onSelectEntry).toHaveBeenCalledWith(ID);
  });
});

describe("ArticleRowsList 插件条目动作挂点", () => {
  afterEach(() => {
    resetPluginAreas();
    mocks.invokePluginAction.mockClear();
  });

  it("渲染 entry.list.actions 行内按钮，点击带当前条目调用插件动作", async () => {
    mocks.invokePluginAction.mockResolvedValue({ message: "ok" });
    __setPluginAreas({
      areas: [LIST_ACTION_FIXTURE],
      dictionaries: {},
      capabilities: [],
    });

    const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    render(
      <QueryClientProvider client={queryClient}>
        <TooltipProvider>
          <ArticleRowsList
            items={[{ entry: makeEntry({ id: "e1", title: "文章标题" }), feed: makeFeed({}) }]}
          />
        </TooltipProvider>
      </QueryClientProvider>,
    );

    const button = await screen.findByRole("button", { name: "标记已读" });
    fireEvent.mouseDown(button);
    fireEvent.mouseUp(button);
    fireEvent.click(button);

    expect(mocks.invokePluginAction).toHaveBeenCalledWith("demo", "mark", expect.objectContaining({
      surface: "entry.list.actions",
      selection: { entryIds: ["e1"] },
    }));
  });
});
