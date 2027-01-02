import { describe, expect, it } from "vitest";
import {
  ENTRY_TOOLBAR_ITEM_IDS,
  defaultEntryToolbar,
  groupEntryToolbar,
  moveEntryToolbarItem,
  normalizeEntryToolbar,
  type EntryToolbarItemId,
} from "./entry-toolbar";

describe("normalizeEntryToolbar", () => {
  it("默认：正文外观与朗读收进「更多」，其余在工具栏", () => {
    const byId = Object.fromEntries(
      defaultEntryToolbar().map((i) => [i.id, i.placement]),
    );
    expect(byId.appearance).toBe("more");
    expect(byId.speak).toBe("more");
    expect(
      defaultEntryToolbar()
        .filter((i) => i.id !== "appearance" && i.id !== "speak")
        .every((i) => i.placement === "toolbar"),
    ).toBe(true);
  });

  it("保留三档去向并去重", () => {
    const out = normalizeEntryToolbar([
      { id: "star", placement: "more" },
      { id: "translate", placement: "hidden" },
      { id: "star", placement: "toolbar" },
    ]);
    const byId = Object.fromEntries(
      out.map((i) => [i.id as EntryToolbarItemId, i.placement]),
    );
    expect(byId.star).toBe("more");
    expect(byId.translate).toBe("hidden");
    expect(out.filter((i) => i.id === "star")).toHaveLength(1);
  });

  it("兼容旧数据 hidden 布尔", () => {
    const out = normalizeEntryToolbar([
      { id: "read", hidden: true },
      { id: "readable", hidden: false },
    ]);
    const byId = Object.fromEntries(out.map((i) => [i.id, i.placement]));
    expect(byId.read).toBe("hidden");
    expect(byId.readable).toBe("toolbar");
  });

  it("缺失项补回、脏值回落 toolbar", () => {
    const out = normalizeEntryToolbar([{ id: "star", placement: "bogus" }]);
    expect(out).toHaveLength(12);
    expect(out[0]).toEqual({ id: "star", placement: "toolbar" });
  });

  it("老配置缺 similar：按默认顺序插到 quality 与 translate 之间，不落到末尾", () => {
    const legacy = ENTRY_TOOLBAR_ITEM_IDS.filter((id) => id !== "similar").map((id) => ({
      id,
      placement: "toolbar" as const,
    }));
    const out = normalizeEntryToolbar(legacy);
    expect(out.map((item) => item.id)).toEqual([...ENTRY_TOOLBAR_ITEM_IDS]);
    expect(out.findIndex((item) => item.id === "similar")).toBe(
      out.findIndex((item) => item.id === "quality") + 1,
    );
  });

  it("用户自定义顺序：缺失项跟随最近前序已知项，不破坏用户排序", () => {
    const out = normalizeEntryToolbar([
      { id: "translate", placement: "toolbar" },
      { id: "star", placement: "toolbar" },
      { id: "quality", placement: "toolbar" },
    ]);
    const ids = out.map((item) => item.id);
    expect(ids).toHaveLength(ENTRY_TOOLBAR_ITEM_IDS.length);
    // 用户已有三项的相对顺序不变；similar 作为 quality 的默认后继紧跟其后。
    expect(ids.indexOf("translate")).toBeLessThan(ids.indexOf("star"));
    expect(ids.indexOf("star")).toBeLessThan(ids.indexOf("quality"));
    expect(ids.indexOf("similar")).toBe(ids.indexOf("quality") + 1);
  });
});

describe("groupEntryToolbar / moveEntryToolbarItem", () => {
  it("按工具栏 / 收起 / 隐藏分组且保持组内顺序", () => {
    const grouped = groupEntryToolbar(defaultEntryToolbar());
    expect(grouped.toolbar.map((item) => item.id)).toEqual([
      "star",
      "read",
      "summary",
      "quality",
      "similar",
      "translate",
      "originalsite",
      "readable",
      "openexternal",
      "share",
    ]);
    expect(grouped.more.map((item) => item.id)).toEqual(["speak", "appearance"]);
    expect(grouped.hidden).toEqual([]);
  });

  it("同行重排：把星标移到已读之后", () => {
    const next = moveEntryToolbarItem(defaultEntryToolbar(), "star", "toolbar", 1);
    expect(next.filter((item) => item.placement === "toolbar").map((item) => item.id).slice(0, 3)).toEqual([
      "read",
      "star",
      "summary",
    ]);
  });

  it("跨行移动：把星标拖进隐藏并落到该行末尾", () => {
    const next = moveEntryToolbarItem(defaultEntryToolbar(), "star", "hidden", 0);
    const star = next.find((item) => item.id === "star");
    expect(star).toEqual({ id: "star", placement: "hidden" });
    expect(next.filter((item) => item.placement === "toolbar").some((item) => item.id === "star")).toBe(false);
  });

  it("跨行插到目标行指定位置，不丢项不重复", () => {
    const next = moveEntryToolbarItem(defaultEntryToolbar(), "star", "more", 0);
    expect(next.filter((item) => item.placement === "more").map((item) => item.id)).toEqual([
      "star",
      "speak",
      "appearance",
    ]);
    expect(next).toHaveLength(12);
    expect(new Set(next.map((item) => item.id)).size).toBe(12);
  });
});
