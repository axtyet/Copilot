import { describe, expect, it } from "vitest";
import {
  coversPlacement,
  feedBadgeOverridesEqual,
  orderFeedBadgeLayers,
  parseFeedBadgeChangedAt,
  resolveFeedBadgeLayers,
} from "./feed-badges";
import type { PluginMeta } from "@/plugins/types";

const t = (key: string) => key;

const plugin = (badges: PluginMeta["badges"]): PluginMeta => ({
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
  badges,
});

describe("coversPlacement", () => {
  it("both 同时覆盖侧栏与条目；sidebar / entries 各管一档", () => {
    expect(coversPlacement("both", "sidebar")).toBe(true);
    expect(coversPlacement("both", "entry")).toBe(true);
    expect(coversPlacement("sidebar", "sidebar")).toBe(true);
    expect(coversPlacement("sidebar", "entry")).toBe(false);
    expect(coversPlacement("entries", "sidebar")).toBe(false);
    expect(coversPlacement("entries", "entry")).toBe(true);
  });
});

describe("feedBadgeOverridesEqual", () => {
  it("visibility 键序不同也视为等价", () => {
    expect(
      feedBadgeOverridesEqual(
        { visibility: { "gh:repo": "show", view: "hide" } },
        { visibility: { view: "hide", "gh:repo": "show" } },
      ),
    ).toBe(true);
    expect(
      feedBadgeOverridesEqual(
        { visibility: { "gh:repo": "show" } },
        { visibility: { "gh:repo": "hide" } },
      ),
    ).toBe(false);
  });
});

describe("resolveFeedBadgeLayers 插件徽标", () => {
  const feed = { pluginBadges: ["gh:repo"] };

  it("插件目录未就绪时不渲染插件徽标（不暴露内部键）", () => {
    expect(resolveFeedBadgeLayers(feed, { t })).toEqual([]);
  });

  it("目录已加载但插件 / 徽标声明不存在时跳过（插件卸载后的残留键）", () => {
    expect(resolveFeedBadgeLayers(feed, { plugins: [], t })).toEqual([]);
    expect(
      resolveFeedBadgeLayers(feed, {
        plugins: [plugin([{ id: "release", label: "新版本", description: "有新版本" }])],
        t,
      }),
    ).toEqual([]);
  });

  it("找到声明时带出标题、解释与图标地址", () => {
    const layers = resolveFeedBadgeLayers(feed, {
      plugins: [
        plugin([
          {
            id: "repo",
            label: " GitHub 仓库 ",
            description: " 来自 GitHub 的仓库徽标 ",
            icon: "/api/plugin-icons/gh/badges/repo",
          },
        ]),
      ],
      t,
    });
    expect(layers).toHaveLength(1);
    expect(layers[0]).toMatchObject({
      key: "gh:repo",
      source: "plugin",
      label: "GitHub 仓库",
      description: "来自 GitHub 的仓库徽标",
      iconUrl: "/api/plugin-icons/gh/badges/repo",
    });
  });

  it("声明缺 description 时用插件名兜底，不留空说明", () => {
    const layers = resolveFeedBadgeLayers(feed, {
      plugins: [plugin([{ id: "repo", label: "GitHub 仓库" }])],
      t,
    });
    expect(layers[0]?.description).toBe("GitHub");
  });
});

describe("resolveFeedBadgeLayers 动态状态 / 生命周期", () => {
  const plugin: PluginMeta = {
    id: "gh",
    name: "GitHub",
    description: "GitHub 插件",
    version: "1.0.0",
    builtin: false,
    transport: "http",
    enabled: true,
    actions: [],
    sections: [],
    badges: [
      { id: "live", label: "正在直播", description: "直播间动态", lifecycle: "oneshot" },
      { id: "repo", label: "仓库更新", description: "仓库有推送" },
    ],
  };

  it("插件动态 title / description 覆盖 manifest；lifecycle 缺省 persistent，sync 是一次性", () => {
    const layers = resolveFeedBadgeLayers(
      {
        iconBadgePath: "badge.png",
        syncSource: { pluginId: "miniflux", label: "Miniflux", icon: "miniflux" },
        pluginBadges: ["gh:live", "gh:repo"],
        badgeStates: {
          "sync:miniflux": { changedAt: "2026-12-29T12:00:00Z" },
          "gh:live": {
            label: "主播正在直播",
            description: "房间：今晚打游戏",
            revision: "room-1",
            changedAt: "2026-12-29T11:00:00Z",
          },
          "gh:repo": { changedAt: "2026-12-29T10:00:00Z", revision: "c1" },
        },
      },
      { plugins: [plugin], t },
    );
    const byKey = Object.fromEntries(layers.map((layer) => [layer.key, layer]));
    expect(byKey["sync:miniflux"]).toMatchObject({
      lifecycle: "oneshot",
      changedAt: "2026-12-29T12:00:00Z",
    });
    expect(byKey["icon"]).toMatchObject({ lifecycle: "persistent" });
    expect(byKey["gh:live"]).toMatchObject({
      label: "主播正在直播",
      description: "房间：今晚打游戏",
      lifecycle: "oneshot",
      revision: "room-1",
      changedAt: "2026-12-29T11:00:00Z",
    });
    expect(byKey["gh:repo"]).toMatchObject({
      label: "仓库更新",
      description: "仓库有推送",
      lifecycle: "persistent",
      changedAt: "2026-12-29T10:00:00Z",
    });
  });
});

describe("orderFeedBadgeLayers 最新变化 / 一次性消费 / 持续", () => {
  const sync = (changedAt?: string) => ({
    key: "sync:miniflux",
    source: "sync" as const,
    label: "Miniflux",
    lifecycle: "oneshot" as const,
    changedAt,
  });
  const live = (changedAt?: string) => ({
    key: "gh:live",
    source: "plugin" as const,
    label: "主播正在直播",
    lifecycle: "persistent" as const,
    changedAt,
  });
  const view = { key: "view", source: "view" as const, label: "View", lifecycle: "persistent" as const };

  it("最新变化的排最前，其次持续 / 未消费，静态徽标垫底", () => {
    const ordered = orderFeedBadgeLayers(
      [sync("2026-12-29T12:00:00Z"), live("2026-12-29T11:00:00Z"), view],
      { feedId: "1", consumed: {} },
    );
    expect(ordered.map((l) => l.key)).toEqual(["sync:miniflux", "gh:live", "view"]);

    // 直播是新发生的持续动态（比 Miniflux 更新）→ 直播在前
    const liveNewer = orderFeedBadgeLayers(
      [sync("2026-12-29T11:00:00Z"), live("2026-12-29T12:00:00Z"), view],
      { feedId: "1", consumed: {} },
    );
    expect(liveNewer.map((l) => l.key)).toEqual(["gh:live", "sync:miniflux", "view"]);
  });

  it("一次性 Miniflux 被消费后沉底，持续直播顶到最前；Miniflux 再变化时自动失效重新置顶", () => {
    const token = `${"2026-12-29T12:00:00Z"}|`;
    const consumed = { "1": { "sync:miniflux": token } };
    const layers = [sync("2026-12-29T12:00:00Z"), live("2026-12-29T11:00:00Z"), view];
    expect(orderFeedBadgeLayers(layers, { feedId: "1", consumed }).map((l) => l.key)).toEqual([
      "gh:live",
      "sync:miniflux",
      "view",
    ]);

    // 同 feed 下再次变化（changedAt / revision 变了）→ 旧 token 失效，重新置顶
    const updated = [sync("2026-12-29T13:00:00Z"), live("2026-12-29T11:00:00Z"), view];
    expect(orderFeedBadgeLayers(updated, { feedId: "1", consumed }).map((l) => l.key)).toEqual([
      "sync:miniflux",
      "gh:live",
      "view",
    ]);
  });

  it("RFC3339Nano 6/9 位小数秒规范到毫秒后再排序；非法时间戳显式回退为静态垫底", () => {
    // 6 位 / 9 位小数秒与 3 位毫秒等值
    expect(parseFeedBadgeChangedAt("2026-12-29T14:42:46.487047Z")).toBe(
      Date.parse("2026-12-29T14:42:46.487Z"),
    );
    expect(parseFeedBadgeChangedAt("2026-12-29T14:42:46.487123456Z")).toBe(
      Date.parse("2026-12-29T14:42:46.487Z"),
    );
    expect(parseFeedBadgeChangedAt("not-a-date")).toBeUndefined();
    expect(parseFeedBadgeChangedAt(undefined)).toBeUndefined();

    // 毫秒位不同才能决定顺序：.500000000 晚于 .400999999
    const fractional = orderFeedBadgeLayers(
      [
        sync("2026-12-29T12:00:00.400999999Z"),
        live("2026-12-29T12:00:00.500000000Z"),
        view,
      ],
      { feedId: "1", consumed: {} },
    );
    expect(fractional.map((l) => l.key)).toEqual(["gh:live", "sync:miniflux", "view"]);

    // 非法 changedAt 不再当 0 参与活跃排序：显式回退到静态桶（保持原候选顺序垫底）
    const invalid = orderFeedBadgeLayers(
      [sync("not-a-date"), live("2026-12-29T11:00:00Z"), view],
      { feedId: "1", consumed: {} },
    );
    expect(invalid.map((l) => l.key)).toEqual(["gh:live", "sync:miniflux", "view"]);
  });

  it("持续徽标不会被消费；不同 feed 的消费互不影响；同一时间戳保持原顺序", () => {
    const consumed = { "1": { "gh:live": `${"2026-12-29T11:00:00Z"}|` } };
    const layers = [live("2026-12-29T11:00:00Z"), sync("2026-12-29T11:00:00Z")];
    expect(orderFeedBadgeLayers(layers, { feedId: "1", consumed }).map((l) => l.key)).toEqual([
      "gh:live",
      "sync:miniflux",
    ]);
    expect(orderFeedBadgeLayers(layers, { feedId: "2", consumed }).map((l) => l.key)).toEqual([
      "gh:live",
      "sync:miniflux",
    ]);
  });
});
