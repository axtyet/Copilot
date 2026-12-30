import { afterEach, describe, expect, it, vi } from "vitest";
import { act, fireEvent, render, waitFor } from "@testing-library/react";
import type { CSSProperties } from "react";
import { FeedIconBadges } from "./FeedIconBadges";
import type { FeedBadgeLayer, FeedBadgeGlobalSettings } from "@/lib/feed-badges";
import { setPluginCatalogSnapshot } from "@/plugins/plugin-catalog-store";
import {
  getFeedBadgeConsumedSnapshot,
  resetFeedBadgeConsumedForTest,
} from "@/lib/feed-badge-consumption";
import type { PluginMeta } from "@/plugins/types";

const pluginCatalog = (overrides: Partial<PluginMeta> = {}): PluginMeta[] => [
  {
    id: "gh",
    name: "GitHub",
    description: "GitHub 插件",
    version: "1.0.0",
    builtin: false,
    transport: "http",
    enabled: true,
    icon: "github",
    actions: [],
    sections: [],
    badges: [
      {
        id: "repo",
        label: "GitHub 仓库",
        description: "来自 GitHub 的仓库徽标",
        icon: "/api/plugin-icons/gh/badges/repo",
      },
    ],
    ...overrides,
  },
];

afterEach(() => {
  setPluginCatalogSnapshot(undefined);
  resetFeedBadgeConsumedForTest({});
  window.localStorage.clear();
});

const layers = (n: number): FeedBadgeLayer[] =>
  Array.from({ length: n }, (_, index) => {
    if (index === 0) {
      return {
        key: "sync:miniflux",
        source: "sync",
        label: "Miniflux",
        description: "同步源插件的托管标记",
        pluginIcon: "miniflux",
        pluginId: "miniflux",
      };
    }
    if (index === n - 1) {
      return {
        key: "view",
        source: "view",
        label: "View",
        description: "视图标记说明",
        contentType: "social",
      };
    }
    return {
      key: `gh:repo${index}`,
      source: "plugin",
      label: `GitHub ${index}`,
      description: `插件徽标说明 ${index}`,
      iconUrl: `/api/plugin-icons/gh/badges/repo${index}`,
      pluginId: "gh",
      badgeId: `repo${index}`,
    };
  });

const entryGlobal: FeedBadgeGlobalSettings = {
  enabled: true,
  scope: "entries",
  hidden: [],
};

describe("FeedIconBadges（v7 右下角徽标摞）", () => {
  it("3 枚静置步进 3px、5 枚到边界收紧到 1.5px（总宽锁死 16px）", () => {
    const { rerender } = render(
      <FeedIconBadges rawLayers={layers(3)} placement="entry" globalOverride={entryGlobal} size={20} />,
    );
    const root = document.querySelector<HTMLElement>('[data-slot="feed-icon-badges"]')!;
    expect(root.getAttribute("data-badge-count")).toBe("3");
    expect(root.style.getPropertyValue("--fb-step")).toBe("3px");
    expect(root.style.getPropertyValue("--fb-maxi")).toBe("2");
    expect(root.querySelectorAll("[data-badge-key]")).toHaveLength(3);

    rerender(
      <FeedIconBadges rawLayers={layers(5)} placement="entry" globalOverride={entryGlobal} size={20} />,
    );
    expect(root.style.getPropertyValue("--fb-step")).toBe("1.5px");
    expect(root.style.getPropertyValue("--fb-maxi")).toBe("4");
    expect(root.getAttribute("aria-expanded")).toBe("false");
  });

  it("多枚时点击 / Enter 展开，Esc 与点击外部收起", () => {
    render(
      <FeedIconBadges rawLayers={layers(3)} placement="entry" globalOverride={entryGlobal} size={20} />,
    );
    const root = document.querySelector<HTMLElement>('[data-slot="feed-icon-badges"]')!;
    fireEvent.click(root);
    expect(root.getAttribute("data-open")).toBe("true");
    expect(root.getAttribute("aria-expanded")).toBe("true");
    root.focus();
    expect(document.activeElement).toBe(root);
    fireEvent.keyDown(root, { key: "Escape" });
    expect(root.getAttribute("data-open")).toBeNull();
    // :focus-visible 也会展开；Esc 后必须失焦，否则键盘操作看着没收起。
    expect(document.activeElement).not.toBe(root);
    fireEvent.keyDown(root, { key: "Enter" });
    expect(root.getAttribute("data-open")).toBe("true");
    fireEvent.pointerDown(document.body);
    expect(root.getAttribute("data-open")).toBeNull();
  });

  it("展开内容挂到 body 顶层浮层，不被侧栏裁剪；悬浮、点击与外部点击状态互通", async () => {
    render(
      <FeedIconBadges
        rawLayers={layers(5)}
        placement="sidebar"
        globalOverride={{ enabled: true, scope: "sidebar", hidden: [] }}
        size={16}
      />,
    );
    const root = document.querySelector<HTMLElement>('[data-slot="feed-icon-badges"]')!;
    expect(document.querySelector('[data-slot="feed-icon-badges-overlay"]')).toBeNull();

    fireEvent.mouseEnter(root);
    const overlay = await waitFor(() => {
      const node = document.querySelector<HTMLElement>(
        '[data-slot="feed-icon-badges-overlay"]',
      );
      expect(node).not.toBeNull();
      return node!;
    });
    expect(overlay.parentElement).toBe(document.body);
    expect(root.getAttribute("data-portal-active")).toBe("true");
    expect(overlay.className).toContain("krss-fb-portal--sidebar");
    expect(overlay.querySelectorAll("[data-badge-key]")).toHaveLength(5);
    expect(overlay.querySelector(".krss-fb-portal-card")).not.toBeNull();
    // 常态头像 16px 不变；订阅栏白色浮层里的头像副本放大到 24px（避免白条里图标显得过小）
    expect(root.style.getPropertyValue("--fb-avsize")).toBe("16px");
    expect(overlay.style.getPropertyValue("--fb-avsize")).toBe("24px");

    // 指针移入浮层保持展开，移出后等待 160ms 才收起（留出跨过头像到浮层的缓冲）
    fireEvent.mouseLeave(root);
    fireEvent.mouseEnter(overlay);
    await new Promise((resolve) => setTimeout(resolve, 200));
    expect(
      document.querySelector('[data-slot="feed-icon-badges-overlay"]'),
    ).not.toBeNull();
    fireEvent.mouseLeave(overlay);
    await waitFor(
      () =>
        expect(
          document.querySelector('[data-slot="feed-icon-badges-overlay"]'),
        ).toBeNull(),
      { timeout: 600 },
    );

    fireEvent.click(root);
    const pinned = await waitFor(() => {
      const node = document.querySelector<HTMLElement>(
        '[data-slot="feed-icon-badges-overlay"]',
      );
      expect(node).not.toBeNull();
      return node!;
    });
    // 点浮层本身不算点击外部；再点浮层等价点头像，切回未钉住
    fireEvent.pointerDown(pinned);
    expect(root.getAttribute("data-open")).toBe("true");
    fireEvent.click(pinned);
    expect(root.getAttribute("data-open")).toBeNull();
    await waitFor(() =>
      expect(
        document.querySelector('[data-slot="feed-icon-badges-overlay"]'),
      ).toBeNull(),
    );
  });

  it("条目栏展开同样走顶层浮层（无订阅栏卡片），并透传自定义 CSS 变量", async () => {
    render(
      <FeedIconBadges
        rawLayers={layers(3)}
        placement="entry"
        globalOverride={entryGlobal}
        size={20}
        style={{ "--fb-ring": "rgb(1, 2, 3)" } as CSSProperties}
      />,
    );
    const root = document.querySelector<HTMLElement>('[data-slot="feed-icon-badges"]')!;
    fireEvent.mouseEnter(root);
    const overlay = await waitFor(() => {
      const node = document.querySelector<HTMLElement>(
        '[data-slot="feed-icon-badges-overlay"]',
      );
      expect(node).not.toBeNull();
      return node!;
    });
    expect(overlay.parentElement).toBe(document.body);
    expect(overlay.className).not.toContain("krss-fb-portal--sidebar");
    expect(overlay.querySelector(".krss-fb-portal-card")).toBeNull();
    expect(overlay.querySelector(".krss-fb-portal-avatar")).toBeNull();
    expect(overlay.style.getPropertyValue("--fb-ring")).toBe("rgb(1, 2, 3)");
    // 条目栏浮层不画头像副本，沿用原头像尺寸（size=20）
    expect(overlay.style.getPropertyValue("--fb-avsize")).toBe("20px");
    expect(root.getAttribute("aria-expanded")).toBe("true");
    fireEvent.pointerDown(document.body);
  });

  it("每枚角标悬浮显示标题 + 解释两行说明", async () => {
    render(
      <FeedIconBadges rawLayers={layers(3)} placement="entry" globalOverride={entryGlobal} />,
    );
    const chip = document.querySelector<HTMLElement>('[data-badge-key="gh:repo1"]')!;
    expect(chip.getAttribute("aria-label")).toBe("GitHub 1");
    await act(async () => {
      fireEvent.pointerMove(chip, { pointerType: "mouse" });
      await new Promise((resolve) => setTimeout(resolve, 380));
    });
    expect(document.querySelector("[role='tooltip']")?.textContent).toContain("GitHub 1");
    expect(document.querySelector("[role='tooltip']")?.textContent).toContain(
      "插件徽标说明 1",
    );
  });

  it("插件目录未就绪或插件已卸载时插件徽标不渲染；目录就绪后显示声明标题与说明", async () => {
    const feed = {
      iconBadgePath: "badge.png",
      pluginBadges: ["gh:repo", "gone:old"],
    };
    render(
      <FeedIconBadges
        feed={feed}
        placement="entry"
        globalOverride={entryGlobal}
      />,
    );
    const root = document.querySelector<HTMLElement>('[data-slot="feed-icon-badges"]')!;
    // 目录未加载：不能把内部键 gh:repo 暴露出来，只保留内置图标徽标
    expect(root.getAttribute("data-badge-count")).toBe("1");
    expect(root.querySelector('[data-badge-key="gh:repo"]')).toBeNull();

    act(() => {
      setPluginCatalogSnapshot(pluginCatalog());
    });
    const pluginChip = await waitFor(() => {
      const node = root.querySelector<HTMLElement>('[data-badge-key="gh:repo"]');
      expect(node).not.toBeNull();
      return node!;
    });
    expect(root.getAttribute("data-badge-count")).toBe("2");
    expect(pluginChip.getAttribute("aria-label")).toBe("GitHub 仓库");
    // 已卸载插件残留的 gone:old 键始终跳过
    expect(root.querySelector('[data-badge-key="gone:old"]')).toBeNull();
  });

  it("全局开关 / 显示范围 / 逐徽标隐藏与订阅覆盖生效", () => {
    setPluginCatalogSnapshot(pluginCatalog());
    const feed = {
      iconBadgePath: "badge.png",
      syncSource: { pluginId: "miniflux", label: "Miniflux", icon: "miniflux" },
      pluginBadges: ["gh:repo"],
      iconBadgeOverrides: undefined,
    };
    const { rerender } = render(
      <FeedIconBadges
        feed={feed}
        placement="entry"
        globalOverride={{ enabled: true, scope: "entries", hidden: ["gh:repo"] }}
      />,
    );
    const root = document.querySelector<HTMLElement>('[data-slot="feed-icon-badges"]')!;
    expect(root.querySelector('[data-badge-key="gh:repo"]')).toBeNull();
    expect(root.querySelector('[data-badge-key="icon"]')).not.toBeNull();
    expect(root.querySelector('[data-badge-key="sync:miniflux"]')).not.toBeNull();

    rerender(
      <FeedIconBadges
        feed={{
          ...feed,
          iconBadgeOverrides: { scope: "sidebar", visibility: { "gh:repo": "show" } },
        }}
        placement="entry"
        globalOverride={{ enabled: true, scope: "entries", hidden: ["gh:repo"] }}
      />,
    );
    expect(root.getAttribute("data-badge-count")).toBe("0");

    rerender(
      <FeedIconBadges
        feed={{
          ...feed,
          iconBadgeOverrides: { scope: "sidebar", visibility: { "gh:repo": "show" } },
        }}
        placement="sidebar"
        globalOverride={{ enabled: true, scope: "entries", hidden: ["gh:repo"] }}
      />,
    );
    expect(root.querySelector('[data-badge-key="gh:repo"]')).not.toBeNull();
    expect(root.getAttribute("data-badge-count")).toBe("3");
  });

  it("全局关闭或未命中范围不渲染徽标；单枚点击回调头像能触发跳源", () => {
    const onAvatarClick = vi.fn();
    const { rerender } = render(
      <FeedIconBadges
        rawLayers={layers(1)}
        placement="entry"
        globalOverride={{ enabled: true, scope: "sidebar", hidden: [] }}
      />,
    );
    expect(
      document.querySelector('[data-slot="feed-icon-badges"]')?.getAttribute("data-badge-count"),
    ).toBe("0");

    rerender(
      <FeedIconBadges
        rawLayers={layers(1)}
        placement="entry"
        globalOverride={{ enabled: true, scope: "entries", hidden: [] }}
        onAvatarClick={onAvatarClick}
      />,
    );
    const root = document.querySelector<HTMLElement>('[data-slot="feed-icon-badges"]')!;
    expect(root.getAttribute("data-badge-count")).toBe("1");
    expect(root.getAttribute("title")).toBeNull();
    expect(root.querySelector('[data-badge-key="sync:miniflux"]')).not.toBeNull();
    fireEvent.click(root);
    expect(onAvatarClick).toHaveBeenCalledTimes(1);
  });

  it("mirror 时角标排镜像到左下", () => {
    render(
      <FeedIconBadges rawLayers={layers(2)} placement="entry" mirror globalOverride={entryGlobal} />,
    );
    expect(
      document.querySelector('[data-slot="feed-icon-badges"]')?.className,
    ).toContain("krss-fb-avatar--mirror");
  });
});

describe("FeedIconBadges 最新变化 / 一次性消费 / 持续动态", () => {
  it("提示被看过并收起后一次性 Miniflux 沉底、持续直播顶到最前；Miniflux 再变化重新置顶", async () => {
    setPluginCatalogSnapshot(
      pluginCatalog({
        badges: [
          {
            id: "live",
            label: "主播正在直播",
            description: "直播动态",
            lifecycle: "persistent",
            icon: "/api/plugin-icons/gh/badges/live",
          },
        ],
      }),
    );
    const feed = {
      id: "feed-1",
      syncSource: { pluginId: "miniflux", label: "Miniflux", icon: "miniflux" },
      pluginBadges: ["gh:live"],
      badgeStates: {
        "sync:miniflux": { changedAt: "2026-12-29T12:00:00Z" },
        "gh:live": {
          label: "主播正在直播",
          description: "房间：今晚打游戏",
          revision: "live-1",
          changedAt: "2026-12-29T11:00:00Z",
        },
      },
    };
    const { rerender } = render(
      <FeedIconBadges
        feed={feed}
        placement="entry"
        globalOverride={entryGlobal}
      />,
    );
    const inlineKeys = () =>
      Array.from(
        document.querySelectorAll<HTMLElement>(
          '[data-slot="feed-icon-badges"] > .krss-fb-stack > [data-badge-key]',
        ),
      ).map((node) => node.getAttribute("data-badge-key"));
    expect(inlineKeys()).toEqual(["sync:miniflux", "gh:live"]);

    const root = document.querySelector<HTMLElement>('[data-slot="feed-icon-badges"]')!;
    fireEvent.mouseEnter(root);
    const overlay = await waitFor(() => {
      const node = document.querySelector<HTMLElement>(
        '[data-slot="feed-icon-badges-overlay"]',
      );
      expect(node).not.toBeNull();
      return node!;
    });
    const syncChip = overlay.querySelector<HTMLElement>('[data-badge-key="sync:miniflux"]')!;
    await act(async () => {
      fireEvent.pointerMove(syncChip, { pointerType: "mouse" });
      await new Promise((resolve) => setTimeout(resolve, 380));
    });
    expect(document.querySelector("[role='tooltip']")?.textContent).toContain("feeds.sync_source_tooltip");

    // 悬停期间顺序保持稳定（不在鼠标下换位）
    expect(
      Array.from(overlay.querySelectorAll<HTMLElement>("[data-badge-key]")).map((node) =>
        node.getAttribute("data-badge-key"),
      ),
    ).toEqual(["sync:miniflux", "gh:live"]);

    fireEvent.mouseLeave(overlay);
    await waitFor(
      () => expect(document.querySelector('[data-slot="feed-icon-badges-overlay"]')).toBeNull(),
      { timeout: 800 },
    );
    await waitFor(() => expect(inlineKeys()).toEqual(["gh:live", "sync:miniflux"]));

    // Miniflux 再次更新（changedAt 变新）→ 旧消费 token 失效，重新排最前
    rerender(
      <FeedIconBadges
        feed={{
          ...feed,
          badgeStates: {
            ...feed.badgeStates,
            "sync:miniflux": { changedAt: "2026-12-29T13:00:00Z" },
          },
        }}
        placement="entry"
        globalOverride={entryGlobal}
      />,
    );
    await waitFor(() => expect(inlineKeys()).toEqual(["sync:miniflux", "gh:live"]));
  });

  it("feedId 变化时清空未提交的查看记录，不把消费记到新订阅头上", async () => {
    const dynamicLayers: FeedBadgeLayer[] = [
      {
        key: "sync:miniflux",
        source: "sync",
        label: "Miniflux",
        lifecycle: "oneshot",
        changedAt: "2026-12-29T12:00:00Z",
      },
      {
        key: "view",
        source: "view",
        label: "View",
        lifecycle: "persistent",
        contentType: "social",
      },
    ];
    const { rerender } = render(
      <FeedIconBadges
        rawLayers={dynamicLayers}
        feed={{ id: "feed-1" }}
        placement="entry"
        globalOverride={entryGlobal}
      />,
    );
    const root = document.querySelector<HTMLElement>('[data-slot="feed-icon-badges"]')!;
    fireEvent.mouseEnter(root);
    const overlay = await waitFor(() => {
      const node = document.querySelector<HTMLElement>(
        '[data-slot="feed-icon-badges-overlay"]',
      );
      expect(node).not.toBeNull();
      return node!;
    });
    const syncChip = overlay.querySelector<HTMLElement>('[data-badge-key="sync:miniflux"]')!;
    await act(async () => {
      fireEvent.pointerMove(syncChip, { pointerType: "mouse" });
      await new Promise((resolve) => setTimeout(resolve, 380));
    });
    expect(document.querySelector("[role='tooltip']")).not.toBeNull();

    // 未收起前同一实例换成另一条订阅：待提交的查看记录必须丢弃
    rerender(
      <FeedIconBadges
        rawLayers={dynamicLayers}
        feed={{ id: "feed-2" }}
        placement="entry"
        globalOverride={entryGlobal}
      />,
    );
    const overlayAfter = document.querySelector<HTMLElement>(
      '[data-slot="feed-icon-badges-overlay"]',
    );
    if (overlayAfter) fireEvent.mouseLeave(overlayAfter);
    fireEvent.mouseLeave(root);
    await waitFor(
      () => expect(document.querySelector('[data-slot="feed-icon-badges-overlay"]')).toBeNull(),
      { timeout: 800 },
    );
    expect(getFeedBadgeConsumedSnapshot()).toEqual({});
  });

  it("当前层 token 变化时清理该订阅已过期的消费记录", async () => {
    resetFeedBadgeConsumedForTest({ "feed-1": { "sync:miniflux": "old-token" } });
    const dynamicLayers: FeedBadgeLayer[] = [
      {
        key: "sync:miniflux",
        source: "sync",
        label: "Miniflux",
        lifecycle: "oneshot",
        changedAt: "2026-12-29T12:00:00Z",
      },
    ];
    render(
      <FeedIconBadges
        rawLayers={dynamicLayers}
        feed={{ id: "feed-1" }}
        placement="entry"
        globalOverride={entryGlobal}
      />,
    );
    await waitFor(() => expect(getFeedBadgeConsumedSnapshot()).toEqual({}));
  });
});
