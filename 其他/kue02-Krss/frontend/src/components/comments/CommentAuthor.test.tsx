import { render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { TooltipProvider } from "@/components/ui/tooltip";
import { CommentAuthor, CommentAvatar } from "./CommentAuthor";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

describe("CommentAvatar 头像列", () => {
  it("profileUrl 合法时头像本身是新标签外链，带 no-referrer 与懒加载", () => {
    render(
      <TooltipProvider>
        <CommentAvatar
          author={{
            name: "Alice",
            profileUrl: "https://example.com/u/alice",
            avatarUrl: "https://example.com/a.png",
          }}
        />
      </TooltipProvider>,
    );
    const link = screen.getByRole("link");
    expect(link.getAttribute("href")).toBe("https://example.com/u/alice");
    expect(link.getAttribute("target")).toBe("_blank");
    expect(link.getAttribute("rel")).toBe("noopener noreferrer");
    expect(link.getAttribute("aria-label")).toBe("comments.author_profile_tooltip");
    expect(link.textContent).toBe("");
    const img = link.querySelector("img");
    expect(img).not.toBeNull();
    expect(img?.getAttribute("referrerpolicy")).toBe("no-referrer");
    expect(img?.getAttribute("loading")).toBe("lazy");
  });

  it("无 profileUrl 时头像不可点，回落通用图标", () => {
    const { container } = render(
      <TooltipProvider>
        <CommentAvatar author={{ name: "Bob" }} />
      </TooltipProvider>,
    );
    expect(screen.queryByRole("link")).toBeNull();
    expect(container.querySelector('[data-slot="comment-avatar"]')).not.toBeNull();
    expect(container.querySelector("img")).toBeNull();
  });

  it("javascript: 协议 profileUrl 与 data: 协议头像都被拒绝", () => {
    const { container } = render(
      <TooltipProvider>
        <CommentAvatar
          author={{
            name: "Mallory",
            profileUrl: "javascript:alert(1)",
            avatarUrl: "data:text/html,<script>x</script>",
          }}
        />
      </TooltipProvider>,
    );
    expect(screen.queryByRole("link")).toBeNull();
    expect(container.querySelector("img")).toBeNull();
  });
});

describe("CommentAuthor 作者名", () => {
  it("profileUrl 合法时名字是新标签外链", () => {
    render(
      <TooltipProvider>
        <CommentAuthor
          author={{ name: "Alice", profileUrl: "https://example.com/u/alice" }}
        />
      </TooltipProvider>,
    );
    const link = screen.getByRole("link");
    expect(link.getAttribute("href")).toBe("https://example.com/u/alice");
    expect(link.getAttribute("target")).toBe("_blank");
    expect(link.getAttribute("rel")).toBe("noopener noreferrer");
    expect(link.textContent).toContain("Alice");
    expect(link.querySelector("img")).toBeNull();
  });

  it("无 profileUrl 时不可点，只有静态名字", () => {
    render(
      <TooltipProvider>
        <CommentAuthor author={{ name: "Bob" }} />
      </TooltipProvider>,
    );
    expect(screen.queryByRole("link")).toBeNull();
    expect(screen.getByText("Bob")).not.toBeNull();
  });

  it("javascript: 协议 profileUrl 被拒绝，不渲染链接", () => {
    render(
      <TooltipProvider>
        <CommentAuthor author={{ name: "Eve", profileUrl: "javascript:alert(1)" }} />
      </TooltipProvider>,
    );
    expect(screen.queryByRole("link")).toBeNull();
    expect(screen.getByText("Eve")).not.toBeNull();
  });
});
