import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { OriginalSiteView } from "./OriginalSiteView";

// OriginalSiteView 挂载口径：pending 不挂原 URL iframe；命中走同源 frameSrc；未命中回退原 URL。

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

afterEach(() => {
  cleanup();
});

describe("OriginalSiteView 原文 iframe 挂载", () => {
  it("pending 期间不挂载指向原 URL 的 iframe，只显示加载占位", () => {
    render(
      <OriginalSiteView url="https://example.com/post/1" pending />,
    );

    expect(document.querySelector("iframe")).toBeNull();
    expect(screen.getByText("entry.original_site_loading")).toBeTruthy();
    // 外链出口在加载完成前不渲染
    expect(screen.queryByText("entry.open_in_new_tab")).toBeNull();
  });

  it("命中同源代理 → iframe 加载 frameSrc", () => {
    render(
      <OriginalSiteView
        url="https://example.com/post/1"
        frameSrc="/api/entries/entry-1/original-site"
      />,
    );

    const iframe = document.querySelector("iframe");
    expect(iframe).not.toBeNull();
    expect(iframe?.getAttribute("src")).toBe(
      "/api/entries/entry-1/original-site",
    );
  });

  it("未命中（无 frameSrc）→ iframe 回退加载原 URL", () => {
    render(<OriginalSiteView url="https://example.com/post/1" />);

    const iframe = document.querySelector("iframe");
    expect(iframe).not.toBeNull();
    expect(iframe?.getAttribute("src")).toBe("https://example.com/post/1");
  });
});
