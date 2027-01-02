import { render, screen } from "@testing-library/react";
import { describe, expect, it, vi, beforeEach } from "vitest";
import type { PluginContribution } from "./types";
import { PluginPanel, hostMatches } from "./PluginPanel";
import { useSettingsModalStore } from "@/stores/settings-modal-store";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ i18n: { language: "zh" }, t: (key: string) => key }),
}));

const contributions = vi.hoisted(() => [] as PluginContribution[]);
const frameProps = vi.hoisted(() => ({
  onNavigate: undefined as
    | ((target: { settings?: boolean; entryId?: string; viewId?: string }) => void)
    | undefined,
}));
vi.mock("./useContributions", () => ({
  useContributions: () => contributions,
}));

vi.mock("./SandboxFrame", () => ({
  SandboxFrame: (props: {
    pluginId: string;
    page: string;
    feed?: { id: string; title?: string; url?: string; type?: string };
    onNavigate?: (target: { settings?: boolean; entryId?: string; viewId?: string }) => void;
  }) => {
    frameProps.onNavigate = props.onNavigate;
    return (
      <iframe
        data-testid="sandbox"
        data-plugin={props.pluginId}
        data-page={props.page}
        data-feed-id={props.feed?.id ?? ""}
        data-feed-title={props.feed?.title ?? ""}
      />
    );
  },
}));

/** 造一条富面板贡献（默认命中所有条目；用 overrides 覆盖 page/match/matchSpec/order 等）。 */
function panel(overrides: Partial<PluginContribution> = {}): PluginContribution {
  return {
    plugin: "bilicomments",
    id: "comments",
    surface: "entry.detail.footer",
    action: "",
    label: "评论",
    selection: "none",
    refresh: [],
    page: "index.html",
    ...overrides,
  };
}

function setContributions(next: PluginContribution[]) {
  contributions.length = 0;
  contributions.push(...next);
}

function renderedPlugins(container: HTMLElement): string[] {
  return Array.from(container.querySelectorAll('[data-testid="sandbox"]')).map(
    (el) => el.getAttribute("data-plugin") ?? "",
  );
}

const BILI = "https://www.bilibili.com/video/BV1";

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

describe("PluginPanel 基础渲染", () => {
  beforeEach(() => {
    frameProps.onNavigate = undefined;
    useSettingsModalStore.setState({ open: false, initialTab: null, focusPluginId: null });
  });

  it("面板沙箱收到 navigate 回调；settings 跳转打开设置弹窗的插件标签页", () => {
    setContributions([panel({ match: "bilibili.com" })]);
    render(<PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI }} />);
    expect(frameProps.onNavigate).toBeTypeOf("function");

    frameProps.onNavigate?.({ settings: true });
    expect(useSettingsModalStore.getState().open).toBe(true);
    expect(useSettingsModalStore.getState().initialTab).toBe("plugins");
  });

  it("无匹配贡献时整块不渲染（连容器与占位都不出）", () => {
    setContributions([panel({ match: "bilibili.com" })]);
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
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI }} />,
    );
    expect(container.textContent).toBe("");
    expect(container.firstChild).toBeNull();
  });

  it("命中 match 时渲染沙箱面板", () => {
    setContributions([panel({ match: "bilibili.com" })]);
    render(<PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI }} />);
    const frame = screen.getByTestId("sandbox");
    expect(frame.getAttribute("data-plugin")).toBe("bilicomments");
    expect(frame.getAttribute("data-page")).toBe("index.html");
  });

  it("feed 上下文透传给沙箱面板（feed.edit）；未传时不带 feed", () => {
    setContributions([panel({ surface: "feed.edit" })]);
    const { rerender } = render(
      <PluginPanel
        surface="feed.edit"
        entry={{ id: "1", url: "https://vimeo.com/1" }}
        feed={{ id: "f1", title: "B站", url: "https://b", type: "rss" }}
      />,
    );
    const frame = screen.getByTestId("sandbox");
    expect(frame.getAttribute("data-feed-id")).toBe("f1");
    expect(frame.getAttribute("data-feed-title")).toBe("B站");

    // 未传 feed：旧调用方行为不变
    rerender(
      <PluginPanel surface="feed.edit" entry={{ id: "1", url: "https://vimeo.com/1" }} />,
    );
    expect(screen.getByTestId("sandbox").getAttribute("data-feed-id")).toBe("");
  });

  it("没写 match 的贡献对所有条目都显示", () => {
    setContributions([panel()]);
    render(<PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: "https://vimeo.com/1" }} />);
    expect(screen.getByTestId("sandbox")).toBeTruthy();
  });

  it("没有 page 的贡献即使命中也不渲染", () => {
    setContributions([panel({ page: undefined, match: "bilibili.com" })]);
    const { container } = render(
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI }} />,
    );
    expect(screen.queryByTestId("sandbox")).toBeNull();
    expect(container.textContent).toBe("");
  });

  it("旧 iframe 通道不锁固定高度 / 内部滚动，仅保留最小兜底高度", () => {
    setContributions([panel()]);
    const { container } = render(
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI }} />,
    );
    const slot = container.querySelector('[data-slot="entry.video.comments"]');
    const inner = slot?.querySelector("div");
    const cls = inner?.className ?? "";
    expect(cls).toContain("min-h-[360px]");
    expect(cls).not.toContain("h-[70vh]");
    expect(cls).not.toContain("max-h-");
    expect(cls).not.toContain("sm:h-[480px]");
    expect(cls).not.toContain("overflow");
  });
});

describe("PluginPanel 对象谓词 match（hosts/types/feedIds）", () => {
  it("hosts 命中才渲染", () => {
    setContributions([panel({ match: { hosts: ["bilibili.com"] } })]);
    const { container, rerender } = render(
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI }} />,
    );
    expect(renderedPlugins(container)).toEqual(["bilicomments"]);

    rerender(<PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: "https://vimeo.com/1" }} />);
    expect(screen.queryByTestId("sandbox")).toBeNull();
  });

  it("types 命中才渲染；条目缺 contentType 视为不命中", () => {
    setContributions([panel({ match: { types: ["video"] } })]);

    const { container, rerender } = render(
      <PluginPanel
        surface="entry.detail.footer"
        entry={{ id: "1", url: BILI, contentType: "video" }}
      />,
    );
    expect(renderedPlugins(container)).toEqual(["bilicomments"]);

    rerender(
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI, contentType: "article" }} />,
    );
    expect(screen.queryByTestId("sandbox")).toBeNull();

    rerender(<PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI }} />);
    expect(screen.queryByTestId("sandbox")).toBeNull();
  });

  it("feedIds 命中才渲染（按 String(entry.feedId) 比较）", () => {
    setContributions([panel({ match: { feedIds: [12, 34] } })]);

    const { container, rerender } = render(
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI, feedId: "34" }} />,
    );
    expect(renderedPlugins(container)).toEqual(["bilicomments"]);

    rerender(
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI, feedId: "999" }} />,
    );
    expect(screen.queryByTestId("sandbox")).toBeNull();
  });

  it("types/feedIds/hosts 三者同时满足才命中", () => {
    setContributions([
      panel({ id: "c", match: { hosts: ["bilibili.com"], types: ["video"], feedIds: [12] } }),
    ]);
    const entry = { id: "1", url: BILI, contentType: "video", feedId: "12" };

    const { container, rerender } = render(
      <PluginPanel surface="entry.detail.footer" entry={entry} />,
    );
    expect(renderedPlugins(container)).toEqual(["bilicomments"]);

    // 只差 feedId → 不命中
    rerender(
      <PluginPanel
        surface="entry.detail.footer"
        entry={{ ...entry, feedId: "13" }}
      />,
    );
    expect(screen.queryByTestId("sandbox")).toBeNull();
  });

  it("空对象谓词 = 不限，全部命中", () => {
    setContributions([panel({ match: {} })]);
    render(<PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: "https://vimeo.com/1" }} />);
    expect(screen.getByTestId("sandbox")).toBeTruthy();
  });

  it("matchSpec 优先于 match", () => {
    // match 指向 vimeo（不命中），matchSpec 指向 bilibili（命中）→ 以 matchSpec 为准，应渲染
    setContributions([
      panel({ match: "vimeo.com", matchSpec: { hosts: ["bilibili.com"] } }),
    ]);
    const { container, rerender } = render(
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI }} />,
    );
    expect(renderedPlugins(container)).toEqual(["bilicomments"]);

    // 反过来：match 命中 bilibili，matchSpec 指向 vimeo → 以 matchSpec 为准，不渲染
    setContributions([
      panel({ match: "bilibili.com", matchSpec: { hosts: ["vimeo.com"] } }),
    ]);
    rerender(<PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI }} />);
    expect(screen.queryByTestId("sandbox")).toBeNull();
  });
});

describe("PluginPanel order 排序", () => {
  it("按 order 升序稳定排序后渲染", () => {
    setContributions([
      panel({ plugin: "c", id: "c", order: 30 }),
      panel({ plugin: "a", id: "a", order: 10 }),
      panel({ plugin: "b", id: "b", order: 20 }),
      panel({ plugin: "d", id: "d" }), // 缺省 0，排最前
    ]);
    const { container } = render(
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI }} />,
    );
    expect(renderedPlugins(container)).toEqual(["d", "a", "b", "c"]);
  });

  it("同 order 保持后端原顺序（稳定）", () => {
    setContributions([
      panel({ plugin: "x", id: "x", order: 5 }),
      panel({ plugin: "y", id: "y", order: 5 }),
      panel({ plugin: "z", id: "z", order: 5 }),
    ]);
    const { container } = render(
      <PluginPanel surface="entry.detail.footer" entry={{ id: "1", url: BILI }} />,
    );
    expect(renderedPlugins(container)).toEqual(["x", "y", "z"]);
  });
});
