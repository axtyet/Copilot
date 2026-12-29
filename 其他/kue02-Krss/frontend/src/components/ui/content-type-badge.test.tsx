import { render } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { ContentTypeBadge } from "./content-type-badge";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

describe("ContentTypeBadge —— 内容类型标签", () => {
  it("默认（原样）：显示 图标 + 文字，不带 aria-label / title / role，文字不隐藏", () => {
    const { container } = render(<ContentTypeBadge type="video" />);
    const badge = container.querySelector('[data-content-type-badge="video"]')!;
    expect(badge.tagName).toBe("SPAN");
    expect(badge.textContent).toBe("content_type.video");
    expect(badge.getAttribute("aria-label")).toBeNull();
    expect(badge.getAttribute("title")).toBeNull();
    expect(badge.getAttribute("role")).toBeNull();
    // 文字是直接文本节点，没有被包进 `hidden sm:inline` 的 span
    expect(badge.querySelector("span")).toBeNull();
    expect(badge.className).toContain("px-1.5");
    expect(badge.className).not.toContain("px-1 ");
    expect(badge.querySelector("svg")!.getAttribute("class")).toContain("size-2.5");
  });

  it("iconOnlyOnMobile：文字包进 hidden sm:inline（移动端只留图标、桌面端照常显示文字）", () => {
    const { container } = render(
      <ContentTypeBadge type="podcast" iconOnlyOnMobile />,
    );
    const badge = container.querySelector('[data-content-type-badge="podcast"]')!;
    const label = badge.querySelector("span")!;
    expect(label).not.toBeNull();
    expect(label.textContent).toBe("content_type.podcast");
    expect(label.className).toContain("hidden");
    expect(label.className).toContain("sm:inline");
    // textContent 仍含文字（桌面端 sm:inline 显示）
    expect(badge.textContent).toBe("content_type.podcast");
  });

  it("iconOnlyOnMobile：标签用 role=img + aria-label / title 补回文字（可访问），图标仍是装饰性占位", () => {
    const { container } = render(
      <ContentTypeBadge type="notification" iconOnlyOnMobile />,
    );
    const badge = container.querySelector(
      '[data-content-type-badge="notification"]',
    )!;
    expect(badge.getAttribute("role")).toBe("img");
    expect(badge.getAttribute("aria-label")).toBe("content_type.notification");
    expect(badge.getAttribute("title")).toBe("content_type.notification");
    const svg = badge.querySelector("svg")!;
    expect(svg).not.toBeNull();
    // 图标 svg 自身不带可读文本 / title（role=img 容器的子节点视为 presentational）
    expect(svg.querySelector("title")).toBeNull();
    // 移动端图标略大一号（12px），桌面端回到 10px；内边距移动端更紧
    const iconClass = svg.getAttribute("class")!;
    expect(iconClass).toContain("size-3");
    expect(iconClass).toContain("sm:size-2.5");
    expect(badge.className).toContain("px-1");
  });
});