import { describe, expect, it } from "vitest";
import type { ContentType, Entry, Feed } from "@/types/api";
import type { PluginView } from "./types";
import {
  entryTypeOf,
  filterEntries,
  groupEntries,
  matchesViewQuery,
  resolveDetailSpec,
  resolveListViewSpec,
  sortEntries,
} from "./view-plan";

/** 造一条最小可用条目：只填 Entry 的必填字段，其余按需覆盖。 */
function entry(
  overrides: Partial<Entry> & { contentType?: string } = {},
): Entry {
  return {
    id: "e1",
    feedId: "1",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T12:00:00Z",
    updatedAt: "2026-01-01T12:00:00Z",
    ...overrides,
  };
}

function view(overrides: Partial<PluginView> = {}): PluginView {
  return {
    plugin: "p",
    id: "v",
    label: "V",
    kind: "declarative",
    ...overrides,
  };
}

describe("resolveListViewSpec 归一与回退（§5.2/§5.5）", () => {
  it("未知 layout / card.kind / groupBy / density 全部回退到安全默认", () => {
    const spec = resolveListViewSpec(
      view({
        list: {
          layout: "masonry",
          card: { kind: "poster" },
          groupBy: "tag",
          density: "spacious",
          sort: { field: "date", dir: "sideways" },
        },
      }),
    );
    expect(spec.layout).toBe("list");
    expect(spec.cardKind).toBe("entry");
    expect(spec.groupBy).toBe("none");
    expect(spec.density).toBe("comfortable");
    expect(spec.sort.dir).toBe("desc");
    // 媒体默认：position=top，aspect=16:9
    expect(spec.cardMedia).toEqual({ position: "top", aspect: "16:9" });
  });

  it("认得的取值原样保留", () => {
    const spec = resolveListViewSpec(
      view({
        list: {
          layout: "grid",
          card: {
            kind: "video",
            media: { position: "left", aspect: "1:1" },
            titleLines: 3,
          },
          groupBy: "feed",
          density: "compact",
          sort: { field: "title", dir: "asc" },
        },
      }),
    );
    expect(spec.layout).toBe("grid");
    expect(spec.cardKind).toBe("video");
    expect(spec.cardMedia).toEqual({ position: "left", aspect: "1:1" });
    expect(spec.titleLines).toBe(3);
    expect(spec.groupBy).toBe("feed");
    expect(spec.density).toBe("compact");
    expect(spec.sort).toEqual({ field: "title", dir: "asc" });
  });

  it("没有 list 时退回旧 view.layout，且缺省 sort.field=date", () => {
    const spec = resolveListViewSpec(view({ layout: "timeline" }));
    expect(spec.layout).toBe("timeline");
    expect(spec.sort.field).toBe("date");
  });

  it("titleLines 非法（0/负/NaN）回退 2", () => {
    for (const bad of [0, -5, Number.NaN]) {
      const spec = resolveListViewSpec(
        view({ list: { card: { kind: "entry", titleLines: bad } } }),
      );
      expect(spec.titleLines).toBe(2);
    }
  });
});

describe("resolveDetailSpec 归一与回退（§5.3/§5.5）", () => {
  it("undefined → minimal / none，不白屏", () => {
    const spec = resolveDetailSpec(undefined);
    expect(spec.header).toBe("minimal");
    expect(spec.media.type).toBe("none");
    expect(spec.media.position).toBe("top");
    expect(spec.media.aspect).toBe("16:9");
    expect(spec.mode).toBe("host");
  });

  it("未知 header / media.type 回退，认得的保留", () => {
    const unknown = resolveDetailSpec({
      header: "fancy",
      media: { type: "hologram", position: "left", aspect: "4:3" },
    });
    expect(unknown.header).toBe("minimal");
    expect(unknown.media.type).toBe("none");
    // position/aspect 是独立字段，合法值照样保留
    expect(unknown.media.position).toBe("left");
    expect(unknown.media.aspect).toBe("4:3");

    const known = resolveDetailSpec({
      header: "hero",
      media: { type: "video", position: "top", aspect: "16:9" },
      mode: "plugin",
    });
    expect(known.header).toBe("hero");
    expect(known.media.type).toBe("video");
    expect(known.mode).toBe("plugin");
  });
});

describe("filterEntries（types / feedIds / keyword）", () => {
  it("按 types 过滤（缺 contentType 视为 article）", () => {
    const entries = [entry({ id: "a" }), entry({ id: "b", contentType: "video" })];
    expect(filterEntries(entries, { types: ["article"] }).map((e) => e.id)).toEqual([
      "a",
    ]);
    expect(filterEntries(entries, { types: ["video"] }).map((e) => e.id)).toEqual([
      "b",
    ]);
  });

  it("按 feedIds 过滤（字符串化比较）", () => {
    const entries = [entry({ id: "a", feedId: "1" }), entry({ id: "b", feedId: "2" })];
    expect(
      filterEntries(entries, { feedIds: [2] }).map((e) => e.id),
    ).toEqual(["b"]);
  });

  it("keyword 对 title+content 小写包含，命中无标题也不崩", () => {
    const entries = [
      entry({ id: "a", title: "Hello World" }),
      entry({ id: "b", title: "其他", content: "正文里有 Rust 语言" }),
      entry({ id: "c" }),
    ];
    expect(
      filterEntries(entries, { keyword: "world" }).map((e) => e.id),
    ).toEqual(["a"]);
    expect(
      filterEntries(entries, { keyword: "rust" }).map((e) => e.id),
    ).toEqual(["b"]);
  });

  it("空 filter 原样返回", () => {
    const entries = [entry(), entry({ id: "b" })];
    expect(filterEntries(entries, undefined)).toBe(entries);
    expect(filterEntries(entries, {})).toBe(entries);
  });
});

describe("sortEntries（asc / desc）", () => {
  const entries = [
    entry({ id: "old", publishedAt: "2026-01-01T00:00:00Z" }),
    entry({ id: "new", publishedAt: "2026-05-01T00:00:00Z" }),
  ];

  it("默认（缺省/未知 dir）按时间倒序", () => {
    expect(sortEntries(entries, undefined).map((e) => e.id)).toEqual(["new", "old"]);
    expect(sortEntries(entries, { dir: "weird" }).map((e) => e.id)).toEqual([
      "new",
      "old",
    ]);
  });

  it("asc 按时间正序", () => {
    expect(sortEntries(entries, { dir: "asc" }).map((e) => e.id)).toEqual([
      "old",
      "new",
    ]);
  });

  it("field=title 按标题排序", () => {
    const titled = [entry({ id: "b", title: "B" }), entry({ id: "a", title: "A" })];
    expect(sortEntries(titled, { field: "title", dir: "asc" }).map((e) => e.id)).toEqual([
      "a",
      "b",
    ]);
  });
});

describe("groupEntries（date / feed / none）", () => {
  const feedsById = new Map<string, Feed>();

  it("none 只出一组且无标题", () => {
    const groups = groupEntries([entry({ id: "a" }), entry({ id: "b" })], "none", feedsById);
    expect(groups).toHaveLength(1);
    expect(groups[0]!.label).toBe("");
  });

  it("date 按发布日的日分组", () => {
    const groups = groupEntries(
      [
        entry({ id: "a", publishedAt: "2026-03-03T12:00:00Z" }),
        entry({ id: "b", publishedAt: "2026-03-03T12:00:00Z" }),
        entry({ id: "c", publishedAt: "2026-04-04T12:00:00Z" }),
      ],
      "date",
      feedsById,
    );
    expect(groups).toHaveLength(2);
    expect(groups[0]!.entries.map((e) => e.id)).toEqual(["a", "b"]);
    expect(groups[1]!.entries.map((e) => e.id)).toEqual(["c"]);
  });

  it("feed 按订阅分组，缺 Feed 时标签回退到 feedId", () => {
    const groups = groupEntries(
      [
        entry({ id: "a", feedId: "7" }),
        entry({ id: "b", feedId: "8" }),
        entry({ id: "c", feedId: "7" }),
      ],
      "feed",
      feedsById,
    );
    expect(groups.map((g) => g.key)).toEqual(["7", "8"]);
    expect(groups[0]!.label).toBe("7");
    expect(groups[0]!.entries.map((e) => e.id)).toEqual(["a", "c"]);
  });

  it("空列表返回空分组", () => {
    expect(groupEntries([], "date", feedsById)).toEqual([]);
  });
});

describe("matchesViewQuery（types / feedIds / hosts 后缀）", () => {
  it("无 query 全通过", () => {
    expect(matchesViewQuery(entry(), undefined)).toBe(true);
  });

  it("hosts 按后缀匹配", () => {
    const e = entry({ url: "https://www.bilibili.com/video/1" });
    expect(matchesViewQuery(e, { hosts: ["bilibili.com"] })).toBe(true);
    expect(matchesViewQuery(e, { hosts: ["youtube.com"] })).toBe(false);
    // 无 url 时 hosts 不通过
    expect(matchesViewQuery(entry(), { hosts: ["bilibili.com"] })).toBe(false);
  });

  it("types / feedIds 都命中才通过", () => {
    const e = entry({ feedId: "7" });
    expect(matchesViewQuery(e, { types: ["article"], feedIds: [7] })).toBe(true);
    expect(matchesViewQuery(e, { feedIds: [8] })).toBe(false);
  });
});

describe("entryTypeOf（真实 API 无 contentType 时按 feed.type 补齐）", () => {
  it("entry.contentType 缺失且 feed.type=video → 视作 video，video 视图命中", () => {
    const e = entry({ feedId: "9" }); // 真实接口：没有 contentType 字段
    expect(entryTypeOf(e)).toBe("article"); // 无 feed 类型时缺省 article
    expect(entryTypeOf(e, "video")).toBe("video");

    // 模拟 Pane 的补类型后，video 类型视图能命中
    const enriched = { ...e, contentType: "video" } as Entry;
    expect(matchesViewQuery(enriched, { types: ["video"] })).toBe(true);
    // 回归保护：未补类型时会被当成 article 而漏掉
    expect(matchesViewQuery(e, { types: ["video"] })).toBe(false);
  });

  it("entry.contentType 优先于 feed.type", () => {
    const e = { ...entry(), contentType: "article" } as Entry;
    expect(entryTypeOf(e, "video")).toBe("article");
  });

  it("feed.type 非法时回退 article", () => {
    const e = entry();
    expect(entryTypeOf(e, "bogus" as ContentType)).toBe("article");
  });
});
