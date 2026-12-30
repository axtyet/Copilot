import type { ReactNode } from "react";
import { act, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { EntryComments } from "./EntryComments";
import { fetchEntryComments, fetchEntryCommentReplies } from "./comments-api";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

// 项目既有口径：测试里把 HeroUI Button 替身成原生 button（onPress → onClick），
// 避开 Pressable 在 jsdom 里的指针事件细节。
vi.mock("@heroui/react", () => ({
  Button: ({ children, onPress }: { children?: ReactNode; onPress?: () => void }) => (
    <button type="button" onClick={onPress}>
      {children}
    </button>
  ),
}));

vi.mock("./comments-api", () => ({
  fetchEntryComments: vi.fn(),
  fetchEntryCommentReplies: vi.fn(),
}));

const listMock = vi.mocked(fetchEntryComments);
const repliesMock = vi.mocked(fetchEntryCommentReplies);

/** 手动触发的 IntersectionObserver 实例：测试里直接回调通知哨兵进入视口。 */
const ioInstances: Array<{
  cb: (entries: Array<{ isIntersecting: boolean }>) => void;
  disconnect: () => void;
}> = [];

class FakeIntersectionObserver {
  cb: (entries: Array<{ isIntersecting: boolean }>) => void;
  constructor(cb: (entries: Array<{ isIntersecting: boolean }>) => void) {
    this.cb = cb;
    ioInstances.push(this);
  }
  observe(): void {}
  unobserve(): void {}
  disconnect(): void {
    const index = ioInstances.indexOf(this);
    if (index >= 0) ioInstances.splice(index, 1);
  }
}

function triggerSentinel(intersecting: boolean) {
  act(() => {
    ioInstances.forEach((instance) => instance.cb([{ isIntersecting: intersecting }]));
  });
}

const makeItem = (id: string, content: string, name = "Alice") => ({
  id,
  author: { name },
  content,
});

const commentsResult = (overrides: Record<string, unknown> = {}) => ({
  available: true,
  sorts: ["hot", "new"],
  sort: "hot",
  total: 2,
  hasMore: false,
  items: [makeItem("c1", "第一条评论", "Alice"), makeItem("c2", "第二条评论", "Bob")],
  ...overrides,
});

const entry = { id: "e1", url: "https://www.bilibili.com/video/BV1" };

beforeEach(() => {
  listMock.mockReset();
  repliesMock.mockReset();
  ioInstances.length = 0;
  vi.stubGlobal("IntersectionObserver", FakeIntersectionObserver);
});

describe("EntryComments 首屏状态", () => {
  it("available:true 加载完成后渲染顶层评论列表", async () => {
    listMock.mockResolvedValue(commentsResult() as never);
    render(
      <EntryComments entry={entry} legacyFallback={<div>legacy-fallback</div>} />,
    );
    await screen.findByText("第一条评论");
    expect(screen.getByText("第二条评论")).not.toBeNull();
  });

  it("available:false 不渲染宿主评论区，回落旧 iframe 通道", async () => {
    listMock.mockResolvedValue({ available: false, items: [], hasMore: false } as never);
    render(
      <EntryComments entry={entry} legacyFallback={<div>legacy-fallback</div>} />,
    );
    await screen.findByText("legacy-fallback");
    expect(screen.queryByText("comments.title")).toBeNull();
  });

  it("空态：available:true 且 items 为空时显示空态", async () => {
    listMock.mockResolvedValue(commentsResult({ items: [], total: 0 }) as never);
    render(<EntryComments entry={entry} />);
    await screen.findByText("comments.empty");
  });

  it("auth 未登录态：独立错误块、不可重试", async () => {
    listMock.mockResolvedValue(
      commentsResult({
        items: [],
        error: { kind: "auth", message: "请先在插件设置登录", retryable: false },
      }) as never,
    );
    render(<EntryComments entry={entry} />);
    await screen.findByRole("alert");
    expect(screen.getByText("请先在插件设置登录")).not.toBeNull();
    expect(screen.queryByText("comments.retry")).toBeNull();
    // auth 态提供可点击「前往设置」入口：打开设置弹窗并落到插件页
    const openSettings = screen.getByText("comments.open_settings");
    openSettings.click();
    const { useSettingsModalStore } = await import("@/stores/settings-modal-store");
    expect(useSettingsModalStore.getState().open).toBe(true);
    expect(useSettingsModalStore.getState().initialTab).toBe("plugins");
    useSettingsModalStore.getState().close();
    useSettingsModalStore.getState().consumeInitialTab();
  });

  it("可重试错误态：点击重试重新拉取首屏", async () => {
    listMock
      .mockResolvedValueOnce(
        commentsResult({
          items: [],
          error: { kind: "network", message: "网络失败", retryable: true },
        }) as never,
      )
      .mockResolvedValue(commentsResult() as never);
    render(<EntryComments entry={entry} />);
    await screen.findByRole("alert");
    screen.getByText("comments.retry").click();
    await screen.findByText("第一条评论");
    expect(listMock).toHaveBeenCalledTimes(2);
  });
});

describe("EntryComments 分页", () => {
  it("哨兵进入视口自动加载下一页并追加列表", async () => {
    listMock
      .mockResolvedValueOnce(
        commentsResult({
          hasMore: true,
          nextCursor: "cursor-2",
          items: [makeItem("c1", "第一页评论")],
        }) as never,
      )
      .mockResolvedValueOnce(
        commentsResult({ hasMore: false, items: [makeItem("c3", "第二页评论", "Carol")] }) as never,
      );
    render(<EntryComments entry={entry} />);
    await screen.findByText("第一页评论");
    await waitFor(() => expect(ioInstances.length).toBeGreaterThan(0));

    triggerSentinel(true);
    await screen.findByText("第二页评论");

    expect(listMock).toHaveBeenCalledTimes(2);
    const secondCall = listMock.mock.calls[1];
    expect(secondCall?.[0]).toBe("e1");
    expect(secondCall?.[1]?.cursor).toBe("cursor-2");
  });

  it("分页失败保留已加载列表，错误块不触发自动死循环重试", async () => {
    listMock
      .mockResolvedValueOnce(
        commentsResult({
          hasMore: true,
          nextCursor: "cursor-2",
          items: [makeItem("c1", "第一页评论")],
        }) as never,
      )
      .mockResolvedValueOnce(
        commentsResult({
          hasMore: true,
          items: [],
          error: { kind: "network", message: "分页失败", retryable: true },
        }) as never,
      );
    render(<EntryComments entry={entry} />);
    await screen.findByText("第一页评论");
    await waitFor(() => expect(ioInstances.length).toBeGreaterThan(0));

    triggerSentinel(true);
    await screen.findByRole("alert");
    expect(screen.getByText("分页失败")).not.toBeNull();

    // 失败后不再自动发第三页请求（重试只能由用户点按钮触发）
    expect(listMock).toHaveBeenCalledTimes(2);
  });
});

describe("EntryComments 排序与安全渲染", () => {
  it("切换排序带新排序口径重新拉取，回包整体替换列表", async () => {
    listMock
      .mockResolvedValueOnce(commentsResult({ items: [makeItem("c1", "最热评论", "Alice")] }) as never)
      .mockResolvedValueOnce(
        commentsResult({ items: [makeItem("c9", "最新评论", "Dave")] }) as never,
      );
    const { container } = render(<EntryComments entry={entry} />);
    await screen.findByText("最热评论");

    // 评论区顶部不再提供「查看原站」入口（正文/工具栏其他原文入口不受影响）。
    expect(screen.queryByRole("link", { name: "comments.view_original_aria" })).toBeNull();
    expect(container.querySelector(`a[href="${entry.url}"]`)).toBeNull();

    screen.getByText("comments.sort_new").click();
    await screen.findByText("最新评论");

    expect(listMock).toHaveBeenCalledTimes(2);
    expect(listMock.mock.calls[1]?.[1]?.sort).toBe("new");
    expect(screen.queryByText("最热评论")).toBeNull();
  });

  it("正文纯文本渲染：<script> 不生成元素、不执行", async () => {
    const dangerous = '<script>alert(1)</script><img src=x onerror="alert(1)">';
    listMock.mockResolvedValue(
      commentsResult({ items: [makeItem("cx", dangerous, "X")] }) as never,
    );
    const { container } = render(<EntryComments entry={entry} />);
    await screen.findByText(/<script>alert\(1\)<\/script>/);
    expect(container.querySelector("script")).toBeNull();
    expect(container.querySelector("img[onerror]")).toBeNull();
  });
});
