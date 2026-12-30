import { describe, expect, it } from "vitest";
import { catalogEntryToLayer } from "./FeedBadgeCatalogIcon";
import type { FeedBadgeCatalogEntry } from "@/lib/feed-badges";

describe("catalogEntryToLayer", () => {
  it("把目录条目的标题与解释一起转成角标层（设置页预览 tooltip 需要第二行说明）", () => {
    const entry: FeedBadgeCatalogEntry = {
      key: "gh:repo",
      source: "plugin",
      label: "GitHub 仓库",
      description: "来自 GitHub 的仓库徽标",
      iconUrl: "/api/plugin-icons/gh/badges/repo",
      pluginId: "gh",
      badgeId: "repo",
    };
    const layer = catalogEntryToLayer(entry, 0);
    expect(layer.label).toBe("GitHub 仓库");
    expect(layer.description).toBe("来自 GitHub 的仓库徽标");
    expect(layer.iconUrl).toBe("/api/plugin-icons/gh/badges/repo");
  });
});
