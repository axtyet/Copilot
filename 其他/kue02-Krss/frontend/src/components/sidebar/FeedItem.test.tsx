import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { ListBox } from "@heroui/react";
import { FeedItem } from "./FeedItem";
import { queryClient } from "@/lib/queryClient";
import { useFilterEditorStore } from "@/stores/filter-editor-store";
import type { Feed } from "@/types/api";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, string>) =>
      params?.name != null ? key.replace("{{name}}", params.name) : key,
  }),
}));

// 第一栏订阅外观（用户 11-12）：默认只有名称；切成 name_and_site 才挂 @源站
const uiSettings: Record<string, unknown> = { sidebarFeedAppearance: "default" };
/**
 * 56-13：订阅右键菜单末尾挂了插件插槽（内部要 react-query 的 Provider）。
 * 这个用例集不关心插件 —— 按「这个挂点没有贡献」打桩，插槽不渲染、菜单项数不变。
 */
vi.mock("@/plugins/useContributions", () => ({
  useContributions: () => [],
}));

vi.mock("@/hooks/useUISettings", async () => {
  const actual = await vi.importActual<typeof import("@/hooks/useUISettings")>(
    "@/hooks/useUISettings",
  );
  return { ...actual, useUISettingKey: (key: string) => uiSettings[key] };
});

const feed: Feed = {
  id: "feed-1",
  title: "Example Feed",
  url: "https://example.com/feed.xml",
  type: "article",
  createdAt: "2024-01-01T00:00:00.000Z",
  updatedAt: "2024-01-01T00:00:00.000Z",
};

const syncSource = {
  pluginId: "miniflux",
  label: "Miniflux",
  icon: "miniflux",
};

describe("FeedItem 右键菜单", () => {
  afterEach(() => {
    cleanup();
    useFilterEditorStore.getState().close();
    queryClient.clear();
    uiSettings.sidebarFeedAppearance = "default";
  });

  it("「为此订阅新建规则」按该订阅打开规则编辑器", () => {
    queryClient.setQueryData(["feeds"], [feed]);

    render(<FeedItem feedId={feed.id} name={feed.title} feedUrl={feed.url} />);

    fireEvent.contextMenu(screen.getByText(feed.title));
    fireEvent.click(screen.getByText("automation.rule_from_feed"));

    const state = useFilterEditorStore.getState();
    expect(state.open).toBe(true);
    expect(state.draft?.scopeType).toBe("feed");
    expect(state.draft?.scopeId).toBe(feed.id);
  });

  it("有主站地址时右键菜单出现「前往主站 / 复制主站地址」（用户 11-11）", () => {
    queryClient.setQueryData(["feeds"], [feed]);
    const opened: string[] = [];
    const openSpy = vi
      .spyOn(window, "open")
      .mockImplementation((url: string | URL | undefined) => {
        opened.push(String(url));
        return null;
      });
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, "clipboard", {
      configurable: true,
      value: { writeText },
    });

    render(
      <FeedItem
        feedId="feed-tw"
        name="Twitter @歸藏"
        feedUrl="https://rsshub.example.com/twitter/user/op7418?key=secret"
      />,
    );
    fireEvent.contextMenu(screen.getByText("Twitter @歸藏"));

    expect(screen.getByText("actions.open_site")).toBeTruthy();
    expect(screen.getByText("actions.copy_site_url")).toBeTruthy();

    // 点「复制主站地址」→ 写进剪贴板的必须是那个主页地址（菜单点完就收起，后面再开一次点另一项）
    fireEvent.click(screen.getByText("actions.copy_site_url"));
    expect(writeText).toHaveBeenCalledWith("https://x.com/op7418");

    fireEvent.contextMenu(screen.getByText("Twitter @歸藏"));
    fireEvent.click(screen.getByText("actions.open_site"));
    expect(opened).toEqual(["https://x.com/op7418"]);
    openSpy.mockRestore();
  });

  it("拿不到主站地址时这两项不出现（不给假地址）", () => {
    queryClient.setQueryData(["feeds"], [feed]);

    render(
      <FeedItem
        feedId="feed-unknown"
        name="有知有行"
        feedUrl="https://rsshub.example.com/youzhiyouxing/materials"
      />,
    );
    fireEvent.contextMenu(screen.getByText("有知有行"));

    expect(screen.queryByText("actions.open_site")).toBeNull();
    expect(screen.queryByText("actions.copy_site_url")).toBeNull();
  });

  it("feeds 缓存里没有该订阅时按 props 兜底", () => {
    render(
      <FeedItem
        feedId="feed-uncached"
        name="Uncached Feed"
        feedUrl="https://example.com/other.xml"
      />,
    );

    fireEvent.contextMenu(screen.getByText("Uncached Feed"));
    fireEvent.click(screen.getByText("automation.rule_from_feed"));

    const state = useFilterEditorStore.getState();
    expect(state.open).toBe(true);
    expect(state.draft?.scopeType).toBe("feed");
    expect(state.draft?.scopeId).toBe("feed-uncached");
  });

  it("「名称 + @源站」外观：行里挂一条指向主页的链接（用户 11-12）", () => {
    uiSettings.sidebarFeedAppearance = "name_and_site";

    render(
      <FeedItem
        feedId="feed-tw"
        name="Twitter @歸藏"
        feedUrl="https://rsshub.example.com/twitter/user/op7418"
      />,
    );

    const link = screen.getByText("@x.com");
    expect(link.getAttribute("href")).toBe("https://x.com/op7418");
    expect(link.getAttribute("target")).toBe("_blank");
  });

  it("ListBox 模式：渲染成 ListBox.Item，名称与 @源站 走 Label + Description（用户 11-12）", () => {
    uiSettings.sidebarFeedAppearance = "name_and_site";

    render(
      <ListBox aria-label="订阅">
        <FeedItem
          feedId="feed-tw"
          name="Twitter @歸藏"
          feedUrl="https://rsshub.example.com/twitter/user/op7418"
          asListBoxItem
        />
      </ListBox>,
    );

    const option = document.querySelector('[role="option"]');
    expect(option).not.toBeNull();
    // 两行：Label（名称）+ Description（@源站）—— 这正是 HeroUI 文档里那种排版
    expect(option?.querySelector('[data-slot="label"]')?.textContent).toBe("Twitter @歸藏");
    const desc = option?.querySelector('[data-slot="description"]');
    expect(desc?.textContent).toBe("@x.com");
    expect(desc?.querySelector("a")?.getAttribute("href")).toBe("https://x.com/op7418");
  });

  it("默认外观：行里没有 @源站 链接", () => {
    render(
      <FeedItem
        feedId="feed-tw"
        name="Twitter @歸藏"
        feedUrl="https://rsshub.example.com/twitter/user/op7418"
      />,
    );

    expect(screen.queryByText("@x.com")).toBeNull();
  });

  it("普通模式：同步源角标叠在图标右下角，tooltip / aria-label 带同步源名，无文字徽标", () => {
    render(
      <FeedItem
        feedId="feed-mf"
        name="Miniflux 订阅"
        feedUrl="https://reader.example.com/feed.xml"
        sourceType="plugin"
        syncSource={syncSource}
      />,
    );

    const avatar = document.querySelector('[data-slot="feed-icon-badges"]');
    expect(avatar).toBeTruthy();
    expect(avatar?.getAttribute("data-badge-count")).toBe("1");
    expect(avatar?.getAttribute("title")).toBeNull();
    expect(avatar?.getAttribute("aria-label")).toBe("feeds.sync_source_tooltip");
    const badge = document.querySelector('[data-badge-key="sync:miniflux"]');
    expect(badge).toBeTruthy();
    expect(badge?.getAttribute("aria-label")).toBe("feeds.sync_source_tooltip");
    // 旧的名称旁文字徽标不再出现
    expect(screen.queryByText("feeds.sync_source_badge")).toBeNull();
  });

  it("ListBox 模式：同步源角标同样叠在图标上", () => {
    uiSettings.sidebarFeedAppearance = "name_and_site";

    render(
      <ListBox aria-label="订阅">
        <FeedItem
          feedId="feed-mf"
          name="Miniflux 订阅"
          feedUrl="https://reader.example.com/feed.xml"
          sourceType="plugin"
          syncSource={syncSource}
          asListBoxItem
        />
      </ListBox>,
    );

    const option = document.querySelector('[role="option"]');
    expect(option?.querySelector('[data-slot="feed-icon-badges"]')).toBeTruthy();
    expect(option?.querySelector('[data-badge-key="sync:miniflux"]')).toBeTruthy();
    expect(within(option as HTMLElement).queryByText("feeds.sync_source_badge")).toBeNull();
  });

  it("长标题 + 类型标签 + 未读数：ListBox 模式名称不被遗留 wrapper 包裹，保持可截断", () => {
    uiSettings.sidebarFeedAppearance = "name_and_site";
    const longName = "交易员江河 的 bilibili 空间 很长的订阅标题用于验证省略号";
    render(
      <ListBox aria-label="订阅">
        <FeedItem
          feedId="feed-long"
          name={longName}
          feedUrl="https://space.bilibili.com/123/feed.xml"
          asListBoxItem
          showTypeBadge
          contentType="article"
          unreadCount={3}
        />
      </ListBox>,
    );
    const option = document.querySelector('[role="option"]') as HTMLElement;
    const label = option.querySelector('[data-slot="label"]') as HTMLElement;
    expect(label.textContent).toBe(longName);
    // 文本列必须直接以 Label 作为子项；遗留的 items-center gap-1.5 wrapper 会撑开 intrinsic 宽度导致 truncate 失效
    const column = label.parentElement as HTMLElement;
    expect(column.className).toContain("min-w-0");
    expect(column.className).toContain("flex-col");
    expect(column.className).toContain("items-start");
    expect(label.className).toContain("max-w-full");
    expect(label.className).toContain("truncate");
    const strayWrappers = Array.from(column.children).filter(
      (el) => el.tagName === "SPAN" && el.classList.contains("items-center") && el.classList.contains("gap-1.5"),
    );
    expect(strayWrappers).toHaveLength(0);
    expect(option.querySelector('[data-content-type-badge="article"]')).toBeTruthy();
    expect(within(option).getByText("3")).toBeTruthy();
  });

  it("长标题 + 未读数：普通模式名称直接作为文本列 flex 子项且可截断", () => {
    const longName = "交易员江河 的 bilibili 空间 很长的订阅标题用于验证省略号";
    render(
      <FeedItem
        feedId="feed-long"
        name={longName}
        feedUrl="https://space.bilibili.com/123/feed.xml"
        unreadCount={3}
      />,
    );
    const nameEl = screen.getByText(longName);
    expect(nameEl.tagName).toBe("SPAN");
    expect(nameEl.className).toContain("min-w-0");
    expect(nameEl.className).toContain("truncate");
    // 名称直接挂在文本列 flex 行下，不再套一层断掉截断的 inline wrapper
    expect(nameEl.parentElement?.className).toContain("flex");
    expect(nameEl.parentElement?.className).toContain("gap-2");
    expect(screen.getByText("3")).toBeTruthy();
  });
});
