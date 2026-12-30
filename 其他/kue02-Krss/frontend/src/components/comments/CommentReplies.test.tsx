import type { ReactNode } from "react";
import { act, render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { CommentReplies } from "./CommentReplies";
import { fetchEntryCommentReplies } from "./comments-api";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@heroui/react", () => ({
  Button: ({ children, onPress }: { children?: ReactNode; onPress?: () => void }) => (
    <button type="button" onClick={onPress}>
      {children}
    </button>
  ),
}));

vi.mock("./comments-api", () => ({
  fetchEntryCommentReplies: vi.fn(),
}));

const repliesMock = vi.mocked(fetchEntryCommentReplies);

const root = {
  id: "c1",
  author: { name: "Alice" },
  content: "顶层评论",
  replyCount: 2,
  repliesCursor: "replies-cursor-1",
};

const reply = (id: string, content: string, name = "Reply") => ({
  id,
  author: { name },
  content,
});

const repliesResult = (overrides: Record<string, unknown> = {}) => ({
  available: true,
  hasMore: false,
  items: [reply("r1", "回复一")],
  ...overrides,
});

beforeEach(() => {
  repliesMock.mockReset();
});

describe("CommentReplies 楼中楼", () => {
  it("点击展开按需拉取第一页回复", async () => {
    repliesMock.mockResolvedValue(repliesResult() as never);
    render(<CommentReplies entryId="e1" root={root} />);

    expect(screen.queryByText("回复一")).toBeNull();
    screen.getByText("comments.view_replies").click();
    await screen.findByText("回复一");
    expect(repliesMock).toHaveBeenCalledTimes(1);
    expect(repliesMock.mock.calls[0]?.[0]).toBe("e1");
    expect(repliesMock.mock.calls[0]?.[1]).toBe("c1");
  });

  it("再次点击收起回复列表", async () => {
    repliesMock.mockResolvedValue(repliesResult() as never);
    render(<CommentReplies entryId="e1" root={root} />);
    screen.getByText("comments.view_replies").click();
    await screen.findByText("回复一");
    // 展开后按钮文案切成「收起回复」
    expect(screen.queryByText("comments.view_replies")).toBeNull();
    expect(screen.getByText("comments.hide_replies")).not.toBeNull();

    act(() => screen.getByText("comments.hide_replies").click());
    expect(screen.queryByText("回复一")).toBeNull();
    // 收起后恢复「查看回复(N)」
    expect(screen.queryByText("comments.hide_replies")).toBeNull();
    expect(screen.getByText("comments.view_replies")).not.toBeNull();
  });

  it("hasMore 时展示加载更多回复按钮，点击追加下一页", async () => {
    repliesMock
      .mockResolvedValueOnce(
        repliesResult({ hasMore: true, nextCursor: "cursor-2", items: [reply("r1", "回复一")] }) as never,
      )
      .mockResolvedValueOnce(
        repliesResult({ hasMore: false, items: [reply("r2", "回复二", "Bob")] }) as never,
      );
    render(<CommentReplies entryId="e1" root={root} />);
    screen.getByText("comments.view_replies").click();
    await screen.findByText("回复一");

    screen.getByText("comments.load_more_replies").click();
    await screen.findByText("回复二");
    expect(repliesMock).toHaveBeenCalledTimes(2);
    expect(repliesMock.mock.calls[1]?.[2]?.cursor).toBe("cursor-2");
  });

  it("首页失败保留错误块，点击重试重新拉取", async () => {
    repliesMock
      .mockResolvedValueOnce(
        repliesResult({
          items: [],
          error: { kind: "network", message: "回复加载失败", retryable: true },
        }) as never,
      )
      .mockResolvedValueOnce(repliesResult() as never);
    render(<CommentReplies entryId="e1" root={root} />);
    screen.getByText("comments.view_replies").click();
    await screen.findByRole("alert");
    expect(screen.getByText("回复加载失败")).not.toBeNull();

    screen.getByText("comments.retry").click();
    await screen.findByText("回复一");
    expect(repliesMock).toHaveBeenCalledTimes(2);
  });

  it("replyCount 缺省但有 repliesCursor 时渲染纯文案入口", () => {
    const cursorOnly = { ...root, replyCount: undefined, repliesCursor: "r1" };
    render(<CommentReplies entryId="e1" root={cursorOnly} />);
    expect(screen.getByText("comments.view_replies_plain")).not.toBeNull();
  });

  it("无回复数量也无游标时不渲染入口", () => {
    const empty = { ...root, replyCount: 0, repliesCursor: undefined };
    const { container } = render(<CommentReplies entryId="e1" root={empty} />);
    expect(container.textContent).toBe("");
  });
});
