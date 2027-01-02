import { act, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { TooltipProvider } from "@/components/ui/tooltip";
import { translationActions } from "@/stores/translation-store";
import { ArticlePlainListRow } from "./ArticlePlainList";
import type { Entry, Feed } from "@/types/api";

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

vi.mock("@/hooks/useFeedMenuActions", () => ({
  useFeedMenuActions: () => ({ folders: [] }),
}));

const quickActionMocks = vi.hoisted(() => ({
  read: vi.fn(),
  star: vi.fn(),
}));

vi.mock("@/hooks/useEntries", () => ({
    useSetNotInterested: () => ({ mutate: vi.fn() }),
    useSetInterested: () => ({ mutate: vi.fn() }),
    useMoreLikeEntry: () => ({ mutate: vi.fn(), isPending: false }),
    useRecommendedCount: () => ({ data: { count: 0 } }),
  useMarkAsRead: () => ({ mutate: quickActionMocks.read }),
  useMarkAsStarred: () => ({ mutate: quickActionMocks.star }),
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

describe("ArticlePlainListRow（文章「Inoreader列表」= inoreader）", () => {
  beforeEach(() => {
    decorState.value = "clear";
  });

  it("移动端长按行根按钮打开操作面板（不再因根是 button 而失效）", () => {
    vi.useFakeTimers();
    const onLongPress = vi.fn();
    const onSelectEntry = vi.fn();
    const entry = makeEntry({ id: "e-press", title: "长按标题" });
    const { container } = render(
      <ArticlePlainListRow
        entry={entry}
        feed={makeFeed({})}
        isMobile
        onLongPress={onLongPress}
        onSelectEntry={onSelectEntry}
      />,
    );

    const button = container.querySelector(
      "[data-long-press-root]",
    ) as HTMLElement;
    expect(button).not.toBeNull();
    expect(button.hasAttribute("data-entry-card")).toBe(true);
    fireEvent.touchStart(button, {
      touches: [{ clientX: 12, clientY: 34 }],
    });
    act(() => {
      vi.advanceTimersByTime(520);
    });

    expect(onLongPress).toHaveBeenCalledWith(entry, { x: 12, y: 34 });
    // 长按抬起后的合成 click 必须被吞掉，不能同时进入详情
    fireEvent.click(button);
    expect(onSelectEntry).not.toHaveBeenCalled();
    vi.useRealTimers();
  });

  it("Android 在长按定时器后再派发 contextmenu 不会重复打开", () => {
    vi.useFakeTimers();
    const onLongPress = vi.fn();
    const entry = makeEntry({ id: "e-press-menu", title: "长按菜单" });
    const { container } = render(
      <ArticlePlainListRow
        entry={entry}
        feed={makeFeed({})}
        isMobile
        onLongPress={onLongPress}
      />,
    );
    const button = container.querySelector(
      "[data-long-press-root]",
    ) as HTMLElement;
    fireEvent.touchStart(button, { touches: [{ clientX: 12, clientY: 34 }] });
    act(() => {
      vi.advanceTimersByTime(520);
    });
    fireEvent.contextMenu(button, { clientX: 12, clientY: 34 });
    expect(onLongPress).toHaveBeenCalledTimes(1);
    vi.useRealTimers();
  });

  it("渲染来源图标 + 加粗标题 + 右侧来源·时间，且没有缩略图与摘要", () => {
    const { container } = render(
      <ArticlePlainListRow
        entry={makeEntry({
          id: "e1",
          title: "第一篇标题",
          content: "<p>这是一段正文摘要，不该出现在列表里</p>",
          thumbnailUrl: "https://example.com/t.jpg",
          publishedAt: "2026-11-20T00:00:00Z",
        })}
        feed={makeFeed({ id: "f1", title: "来源甲", iconPath: "a.png" })}
      />,
    );

    expect(screen.getByText("第一篇标题")).toBeTruthy();
    expect(screen.getAllByText(/来源甲/).length).toBeGreaterThan(0);
    // 唯一的 <img> 是 16px 的来源小图标，不是 64×64 缩略图
    const images = container.querySelectorAll("img");
    expect(images).toHaveLength(1);
    expect(images[0]?.getAttribute("width")).toBe("16");
    const badges = container.querySelector('[data-slot="feed-icon-badges"]');
    expect(badges).not.toBeNull();
    expect(badges?.getAttribute("data-badge-count")).toBe("0");
    expect(container.querySelector('[data-badge-key="view"]')).toBeNull();
    expect(container.querySelector(".size-16")).toBeNull();
    expect(container.querySelector(".hover-img-thumbnail-wrapper")).toBeNull();
    expect(container.querySelector(".krss-hover-img")).toBeNull();
    expect(screen.queryByText(/这是一段正文摘要/)).toBeNull();
  });

  it("点击行回调 onSelectEntry(entry.id)，选中行带 data-selected", () => {
    const onSelectEntry = vi.fn();
    const { container } = render(
      <>
        <ArticlePlainListRow
          entry={makeEntry({ id: "e1", title: "已选中" })}
          feed={makeFeed({})}
          onSelectEntry={onSelectEntry}
          selectedEntryId="e1"
        />
        <ArticlePlainListRow
          entry={makeEntry({ id: "e2", title: "未选中" })}
          feed={makeFeed({})}
          onSelectEntry={onSelectEntry}
          selectedEntryId="e1"
        />
      </>,
    );

    const selectedRow = container.querySelector('[data-entry-id="e1"]');
    const otherRow = container.querySelector('[data-entry-id="e2"]');
    expect(selectedRow?.getAttribute("data-selected")).toBe("true");
    expect(otherRow?.getAttribute("data-selected")).toBeNull();

    fireEvent.click(otherRow as Element);
    expect(onSelectEntry).toHaveBeenCalledWith("e2");
  });

  it("未读标记沿用全站样式，显示在行首（圆点/角标挂在来源图标左上角）", () => {
    const { container } = render(
      <>
        <ArticlePlainListRow
          entry={makeEntry({ id: "u1", title: "未读条目", read: false })}
          feed={makeFeed({})}
        />
        <ArticlePlainListRow
          entry={makeEntry({ id: "r1", title: "已读条目", read: true })}
          feed={makeFeed({})}
        />
      </>,
    );
    // 默认「未读标记」= 圆点档，只在未读行出现
    expect(container.querySelectorAll('[data-unread-marker="dot"]')).toHaveLength(1);
    const unreadRow = container.querySelector('[data-entry-id="u1"]');
    // 快捷动作在最左，未读点仍然挂在来源图标处（不是行尾）
    expect(unreadRow?.firstElementChild?.getAttribute("data-testid")).toBe(
      "row-quick-actions",
    );
    expect(
      unreadRow?.querySelector('[data-unread-marker="dot"]'),
    ).toBeTruthy();
  });

  it("行首提供已读/未读与星标按钮，点击只改状态、不触发打开正文", () => {
    quickActionMocks.read.mockClear();
    quickActionMocks.star.mockClear();
    const onSelectEntry = vi.fn();
    render(
      <ArticlePlainListRow
        entry={makeEntry({ id: "q1", title: "快捷动作", read: false })}
        feed={makeFeed({})}
        onSelectEntry={onSelectEntry}
      />,
    );
    fireEvent.click(screen.getByTestId("row-read-toggle"));
    expect(quickActionMocks.read).toHaveBeenCalledWith({ id: "q1", read: true });
    fireEvent.click(screen.getByTestId("row-star-toggle"));
    expect(quickActionMocks.star).toHaveBeenCalledWith({
      id: "q1",
      starred: true,
    });
    expect(onSelectEntry).not.toHaveBeenCalled();
  });

  it("右键弹出条目菜单（复用 EntryContextMenuContent，含星标项）", () => {
    render(
      <ArticlePlainListRow
        entry={makeEntry({ id: "e1", title: "右键我" })}
        feed={makeFeed({})}
      />,
    );
    fireEvent.contextMenu(screen.getByText("右键我"));
    expect(screen.getByText("entry.star")).toBeTruthy();
    expect(screen.getByText("automation.exception_entry")).toBeTruthy();
  });

  it("命中卡片装饰时整卡模糊且不显示文字标识", () => {
    decorState.value = "blur";
    const { container } = render(
      <ArticlePlainListRow
        entry={makeEntry({ id: "blur-1", title: "隐藏标题" })}
        feed={makeFeed({})}
      />,
    );
    expect(container.querySelector("[data-entry-card-blur]")).not.toBeNull();
  });
});

/**
 * 列表标题译文：行组件直接读 translation-store 的 list 槽（与 EntryListItem 同口径），
 * 有译文顶替原文，无译文回落原文，并在有译文时给一个 done 小徽章。
 * 渲染徽章会用到 Radix Tooltip，因此这里必须包 TooltipProvider。
 */
describe("ArticlePlainListRow 译文标题", () => {
  const ID = "tr-e1";

  beforeEach(() => {
    decorState.value = "clear";
  });

  afterEach(() => {
    translationActions.clear(ID);
  });

  function renderRow(props: {
    targetLanguage?: string;
    onSelectEntry?: (entryId: string) => void;
  }) {
    return render(
      <TooltipProvider>
        <ArticlePlainListRow
          entry={makeEntry({ id: ID, title: "原文标题" })}
          feed={makeFeed({})}
          targetLanguage={props.targetLanguage}
          onSelectEntry={props.onSelectEntry}
        />
      </TooltipProvider>,
    );
  }

  it("store 里有译文时显示译文标题", () => {
    translationActions.set(ID, "zh-CN", { title: "译文标题" });
    renderRow({ targetLanguage: "zh-CN" });
    expect(screen.getByText("译文标题")).toBeTruthy();
    expect(screen.queryByText("原文标题")).toBeNull();
  });

  it("store 里没有译文时显示原文标题", () => {
    renderRow({ targetLanguage: "zh-CN" });
    expect(screen.getByText("原文标题")).toBeTruthy();
    expect(screen.queryByText("译文标题")).toBeNull();
  });

  it("有译文时渲染 done 状态小徽章", () => {
    translationActions.set(ID, "zh-CN", { title: "译文标题" });
    const { container } = renderRow({ targetLanguage: "zh-CN" });
    const badge = container.querySelector("[data-machine-translated]");
    expect(badge).not.toBeNull();
    expect(badge?.getAttribute("data-translation-state")).toBe("done");
  });

  it("无译文时不渲染徽章", () => {
    const { container } = renderRow({ targetLanguage: "zh-CN" });
    expect(container.querySelector("[data-machine-translated]")).toBeNull();
  });

  it("点击带译文的行仍然触发 onSelectEntry", () => {
    translationActions.set(ID, "zh-CN", { title: "译文标题" });
    const onSelectEntry = vi.fn();
    const { container } = renderRow({ targetLanguage: "zh-CN", onSelectEntry });
    fireEvent.click(
      container.querySelector(`[data-entry-id="${ID}"]`) as Element,
    );
    expect(onSelectEntry).toHaveBeenCalledWith(ID);
  });
});
