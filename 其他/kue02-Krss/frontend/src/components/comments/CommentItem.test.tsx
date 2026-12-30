import { render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { TooltipProvider } from "@/components/ui/tooltip";
import { CommentRow } from "./CommentItem";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh-CN" } }),
}));

describe("CommentRow 评论项双列布局", () => {
  it("头像只占左列，作者/时间/正文/操作用同一右列承载", () => {
    const { container } = render(
      <TooltipProvider>
        <CommentRow
          item={{
            id: "c1",
            author: {
              name: "Alice",
              profileUrl: "https://example.com/u/alice",
              avatarUrl: "https://example.com/a.png",
            },
            content: "评论正文",
          }}
          replies={<button type="button">查看回复 (2)</button>}
        />
      </TooltipProvider>,
    );
    const row = container.querySelector('[data-slot="comment-row"]')!;
    const avatar = row.querySelector('[data-slot="comment-avatar-link"]')!;
    const body = row.querySelector('[data-slot="comment-body"]')!;
    expect(avatar).not.toBeNull();
    expect(body).not.toBeNull();
    expect(avatar.contains(screen.getByText("评论正文"))).toBe(false);
    expect(avatar.contains(screen.getByText("查看回复 (2)"))).toBe(false);
    expect(body.contains(screen.getByText("Alice"))).toBe(true);
    expect(body.contains(screen.getByText("评论正文"))).toBe(true);
    expect(body.contains(screen.getByText("查看回复 (2)"))).toBe(true);
  });
});
