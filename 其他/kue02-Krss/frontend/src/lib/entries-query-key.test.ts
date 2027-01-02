import { describe, expect, it } from "vitest";
import {
  ENTRIES_LIST_STALE_MS,
  entriesFirstPageSize,
  entriesInfiniteQueryKey,
} from "./entries-query-key";

describe("entriesFirstPageSize —— 首屏小页按视图行高换算", () => {
  it("常规文章卡片流按 148px 行高估算，约一屏多一点", () => {
    // 900 / 148 = 6.08 → 7 + 2 = 9
    expect(
      entriesFirstPageSize("article", {
        articleLayout: "list",
        viewportHeight: 900,
      }),
    ).toBe(9);
  });

  it("紧凑行排布（inoreader / rows）按 42px 行高估算，首屏条数更多", () => {
    // 900 / 42 = 21.4 → 22 + 2 = 24
    expect(
      entriesFirstPageSize("article", {
        articleLayout: "inoreader",
        viewportHeight: 900,
      }),
    ).toBe(24);
    expect(
      entriesFirstPageSize("article", {
        articleLayout: "rows",
        viewportHeight: 900,
      }),
    ).toBe(24);
  });

  it("各内置视图的首屏条数都明显小于整页 50，且至少够铺一屏", () => {
    const cases = [
      ["social", 5],
      ["notification", 14],
      ["recommended", 9],
      ["allview", 9],
      ["picture", 12],
      ["video", 12],
      ["podcast", 11],
    ] as const;
    for (const [contentType, expected] of cases) {
      const size = entriesFirstPageSize(contentType, { viewportHeight: 900 });
      expect(size, contentType).toBe(expected);
      expect(size, contentType).toBeLessThanOrEqual(50);
      expect(size, contentType).toBeGreaterThanOrEqual(5);
    }
  });

  it("视口很矮 / 很高时落在合理区间（不会为 0，也不会把整页拉回来）", () => {
    expect(
      entriesFirstPageSize("article", {
        articleLayout: "list",
        viewportHeight: 120,
      }),
    ).toBe(8);
    expect(
      entriesFirstPageSize("article", {
        articleLayout: "list",
        viewportHeight: 4000,
      }),
    ).toBeLessThanOrEqual(32);
    // 4K 紧凑行需要接近整页才铺得满，上限放到 50 而不是卡在 32 立刻又拉下一页
    expect(
      entriesFirstPageSize("article", {
        articleLayout: "rows",
        viewportHeight: 4000,
      }),
    ).toBe(50);
  });

  it("视频首屏条数跟随列数与布局设置：6 列 / 列表形态 / 宽屏 auto", () => {
    expect(
      entriesFirstPageSize("video", {
        viewportHeight: 900,
        videoLayout: "grid",
        videoColumns: 6,
      }),
    ).toBe(24);
    expect(
      entriesFirstPageSize("video", {
        viewportHeight: 900,
        videoLayout: "list",
      }),
    ).toBe(11);
    expect(
      entriesFirstPageSize("video", {
        viewportHeight: 900,
        viewportWidth: 1440,
        videoColumns: "auto",
      }),
    ).toBe(16);
  });

  it("图片瀑布流首屏条数跟随容器实测列数，未知时按桌面默认 3 列", () => {
    expect(
      entriesFirstPageSize("picture", {
        viewportHeight: 900,
        pictureColumns: 3,
      }),
    ).toBe(12);
    expect(
      entriesFirstPageSize("picture", {
        viewportHeight: 900,
        pictureColumns: 6,
      }),
    ).toBe(24);
  });

  it("视频固定列数跟随响应式断点：窄屏 1 列、中屏 2 列、宽屏才展开到设置列数", () => {
    expect(
      entriesFirstPageSize("video", {
        viewportHeight: 900,
        viewportWidth: 390,
        videoLayout: "grid",
        videoColumns: 6,
      }),
    ).toBe(6);
    expect(
      entriesFirstPageSize("video", {
        viewportHeight: 900,
        viewportWidth: 900,
        videoLayout: "grid",
        videoColumns: 6,
      }),
    ).toBe(8);
    expect(
      entriesFirstPageSize("video", {
        viewportHeight: 900,
        viewportWidth: 1280,
        videoLayout: "grid",
        videoColumns: 6,
      }),
    ).toBe(24);
  });

  it("未知视图回退到默认估算", () => {
    expect(entriesFirstPageSize(undefined, { viewportHeight: 900 })).toBe(10);
  });
});

describe("entriesInfiniteQueryKey / staleTime", () => {
  it("queryKey 保持默认 limit=50（与首屏小页无关，预载与正式查询共用）", () => {
    expect(entriesInfiniteQueryKey({ feedId: "f1" })).toEqual([
      "entries",
      { feedId: "f1", limit: 50 },
    ]);
  });

  it("列表 staleTime 从 30s 拉长到 5 分钟，避免切回旧视图就整窗重拉", () => {
    expect(ENTRIES_LIST_STALE_MS).toBe(5 * 60 * 1000);
  });
});
