import { render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import type { PluginContribution } from "./types";
import { PluginPanel, hostMatches } from "./PluginPanel";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ i18n: { language: "zh" }, t: (key: string) => key }),
}));

const contributions = vi.hoisted(() => [] as PluginContribution[]);
vi.mock("./useContributions", () => ({
  useContributions: () => contributions,
}));

vi.mock("./SandboxFrame", () => ({
  SandboxFrame: (props: { pluginId: string; page: string }) => (
    <iframe data-testid="sandbox" data-plugin={props.pluginId} data-page={props.page} />
  ),
}));

function panel(page = "index.html", match?: string): PluginContribution {
  return {
    plugin: "bilicomments",
    id: "comments",
    surface: "entry.detail.footer",
    action: "",
    label: "评论",
    selection: "none",
    refresh: [],
    page,
    match,
  };
}

function setContributions(next: PluginContribution[]) {
  contributions.length = 0;
  contributions.push(...next);
}

describe("hostMatches", () => {
  it("命中裸域名与子域名", () => {
    expect(hostMatches("https://bilibili.com/video/BV1", "bilibili.com")).toBe(true);
    expect(hostMatches("https://www.bilibili.com/video/BV1", "bilibili.com")).toBe(true);
  });

  it("不命中伪装域名", () => {
    expect(hostMatches("https://evil-bilibili.com/video/BV1", "bilibili.com")).toBe(false);
    expect(hostMatches("https://bilibili.com.evil.com/v", "bilibili.com")).toBe(false);
  });

  it("支持逗号分隔的多个后缀", () => {
    expect(hostMatches("https://youtu.be/abc", "youtube.com,youtu.be")).toBe(true);
    expect(hostMatches("https://www.youtube.com/watch?v=abc", "youtube.com,youtu.be")).toBe(true);
    expect(hostMatches("https://vimeo.com/1", "youtube.com,youtu.be")).toBe(false);
  });

  it("非法 url 或空后缀返回 false", () => {
    expect(hostMatches(undefined, "bilibili.com")).toBe(false);
    expect(hostMatches("", "bilibili.com")).toBe(false);
    expect(hostMatches("/relative/path", "bilibili.com")).toBe(false);
    expect(hostMatches("https://bilibili.com/v", "")).toBe(false);
  });
});

describe("PluginPanel", () => {
  it("无匹配贡献时整块不渲染（连容器与占位都不出）", () => {
    setContributions([panel("index.html", "bilibili.com")]);
    const { container } = render(
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: "https://vimeo.com/1" }} />,
    );
    expect(screen.queryByTestId("sandbox")).toBeNull();
    expect(container.querySelector('[data-slot="entry.video.comments"]')).toBeNull();
    expect(container.textContent).toBe("");
  });

  it("插件停用（没有任何贡献）时什么都不渲染", () => {
    setContributions([]);
    const { container } = render(
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: "https://www.bilibili.com/video/BV1" }} />,
    );
    expect(container.textContent).toBe("");
    expect(container.firstChild).toBeNull();
  });

  it("命中 match 时渲染沙箱面板", () => {
    setContributions([panel("index.html", "bilibili.com")]);
    render(<PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: "https://www.bilibili.com/video/BV1" }} />);
    const frame = screen.getByTestId("sandbox");
    expect(frame.getAttribute("data-plugin")).toBe("bilicomments");
    expect(frame.getAttribute("data-page")).toBe("index.html");
  });

  it("没写 match 的贡献对所有条目都显示", () => {
    setContributions([panel("index.html")]);
    render(<PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: "https://vimeo.com/1" }} />);
    expect(screen.getByTestId("sandbox")).toBeTruthy();
  });
});
