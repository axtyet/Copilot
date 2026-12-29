import { describe, expect, it } from "vitest";
import type { Feed } from "@/types/api";
import {
  computeFolderOverridesDiff,
  hasOverrideSelection,
  isPluginFieldDiff,
  type FolderOverrideSelection,
} from "./folder-overrides-diff";

function feed(overrides: Partial<Feed> = {}): Feed {
  return {
    id: "f1",
    title: "订阅一",
    url: "https://example.com/rss",
    type: "article",
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  };
}

const keepAll: FolderOverrideSelection = {
  autoTranslate: "keep",
  autoSummary: "keep",
  qualityAutoScore: "keep",
  readerMode: "keep",
  isR18: undefined,
  proxyMode: undefined,
};

describe("folder-overrides-diff", () => {
  it("全不修改时 hasOverrideSelection=false，diff 为空", () => {
    expect(hasOverrideSelection(keepAll)).toBe(false);
    const diff = computeFolderOverridesDiff(
      [feed({ autoTranslate: true, isR18: true })],
      keepAll,
    );
    expect(diff.changed).toEqual([]);
    expect(diff.changedIds).toEqual([]);
  });

  it("null 与 undefined 都等于跟随全局；已相同的订阅不改变", () => {
    const feeds = [
      feed({ id: "null", autoTranslate: null }),
      feed({ id: "undef" }),
      feed({ id: "on", autoTranslate: true }),
      feed({ id: "off", autoTranslate: false }),
    ];
    const diff = computeFolderOverridesDiff(feeds, {
      ...keepAll,
      autoTranslate: "global",
    });
    expect(diff.changedIds).toEqual(["on", "off"]);
    expect(diff.changed[0]!.diffs[0]).toEqual({
      field: "autoTranslate",
      labelKey: "feeds.auto_translate",
      beforeKey: "feeds.on",
      afterKey: "feeds.follow_global",
    });
    expect(diff.changed[0]!.hasCustom).toBe(true);
    expect(diff.changed[1]!.hasCustom).toBe(true);
  });

  it("只选部分字段时只计算该字段；AI on/off 与已有自定义判定正确", () => {
    const feeds = [
      feed({ id: "a", autoTranslate: null, autoSummary: false }),
      feed({ id: "b", autoTranslate: true, autoSummary: null }),
      feed({ id: "c", autoTranslate: false, autoSummary: true }),
    ];
    const diff = computeFolderOverridesDiff(feeds, {
      ...keepAll,
      autoTranslate: "on",
    });
    expect(diff.changedIds).toEqual(["a", "c"]);
    expect(diff.changed[0]!.diffs).toEqual([
      {
        field: "autoTranslate",
        labelKey: "feeds.auto_translate",
        beforeKey: "feeds.follow_global",
        afterKey: "feeds.on",
      },
    ]);
    // a 当前是默认（跟随全局），不算已有自定义；c 当前 false 是显式关，算已有自定义
    expect(diff.changed[0]!.hasCustom).toBe(false);
    expect(diff.changed[1]!.hasCustom).toBe(true);
    expect(diff.other.map((item) => item.feed.id)).toEqual(["a"]);
    expect(diff.hasCustom.map((item) => item.feed.id)).toEqual(["c"]);
  });

  it("正文打开方式：global/on/off 用 reader_mode_on/off 文案，默认跟随全局", () => {
    const diff = computeFolderOverridesDiff(
      [
        feed({ id: "global" }),
        feed({ id: "reader", readerMode: true }),
        feed({ id: "orig", readerMode: false }),
      ],
      { ...keepAll, readerMode: "off" },
    );
    expect(diff.changedIds).toEqual(["global", "reader"]);
    expect(diff.changed[0]!.diffs[0]).toEqual({
      field: "readerMode",
      labelKey: "feeds.reader_mode",
      beforeKey: "feeds.follow_global",
      afterKey: "feeds.reader_mode_off",
    });
    const readerBefore = diff.changed[1]!.diffs[0]!;
    expect(isPluginFieldDiff(readerBefore)).toBe(false);
    if (!isPluginFieldDiff(readerBefore)) {
      expect(readerBefore.beforeKey).toBe("feeds.reader_mode_on");
    }
    expect(diff.changed[1]!.hasCustom).toBe(true);
  });

  it("R18：undefined 与 false 都算关；开→关才变化并标已有自定义，关→开不算已有自定义", () => {
    const diffOff = computeFolderOverridesDiff(
      [
        feed({ id: "u" }),
        feed({ id: "f", isR18: false }),
        feed({ id: "t", isR18: true }),
      ],
      { ...keepAll, isR18: false },
    );
    expect(diffOff.changedIds).toEqual(["t"]);
    expect(diffOff.changed[0]!.diffs[0]).toEqual({
      field: "isR18",
      labelKey: "feeds.r18_content",
      beforeKey: "feeds.on",
      afterKey: "feeds.off",
    });
    expect(diffOff.changed[0]!.hasCustom).toBe(true);

    const diffOn = computeFolderOverridesDiff(
      [feed({ id: "u" }), feed({ id: "t", isR18: true })],
      { ...keepAll, isR18: true },
    );
    expect(diffOn.changedIds).toEqual(["u"]);
    expect(diffOn.changed[0]!.diffs[0]).toEqual({
      field: "isR18",
      labelKey: "feeds.r18_content",
      beforeKey: "feeds.off",
      afterKey: "feeds.on",
    });
    expect(diffOn.changed[0]!.hasCustom).toBe(false);
  });

  it("代理：undefined 与 inherit 语义相等；smart 等非默认值能正确显示旧值并标已有自定义", () => {
    const feeds = [
      feed({ id: "inherit", proxyMode: "inherit" }),
      feed({ id: "none" }),
      feed({ id: "proxy", proxyMode: "proxy" }),
      feed({ id: "direct", proxyMode: "direct" }),
      feed({ id: "smart", proxyMode: "smart" }),
    ];
    const diff = computeFolderOverridesDiff(feeds, {
      ...keepAll,
      proxyMode: "proxy",
    });
    expect(diff.changedIds).toEqual(["inherit", "none", "direct", "smart"]);
    expect(diff.changed[3]!.diffs[0]).toEqual({
      field: "proxyMode",
      labelKey: "proxy.override_label",
      beforeKey: "proxy.smart",
      afterKey: "proxy.use_proxy",
    });
    expect(diff.changed[3]!.hasCustom).toBe(true);
    expect(diff.changed[0]!.hasCustom).toBe(false);
    expect(diff.changed[2]!.hasCustom).toBe(true);
  });

  it("全部选字段但无变化时 changed 为 0；多个字段按 AI→阅读→R18→代理顺序", () => {
    const same = computeFolderOverridesDiff(
      [feed({ autoTranslate: true, autoSummary: true, qualityAutoScore: true })],
      {
        autoTranslate: "on",
        autoSummary: "on",
        qualityAutoScore: "on",
        readerMode: "global",
        isR18: false,
        proxyMode: "inherit",
      },
    );
    expect(same.changed).toEqual([]);
    expect(same.changedIds).toEqual([]);

    const multiple = computeFolderOverridesDiff(
      [feed({ id: "x", isR18: false, proxyMode: "smart" })],
      {
        autoTranslate: "on",
        autoSummary: "off",
        qualityAutoScore: "global",
        readerMode: "on",
        isR18: true,
        proxyMode: "direct",
      },
    );
    expect(multiple.changed[0]!.diffs.map((d) => d.field)).toEqual([
      "autoTranslate",
      "autoSummary",
      "readerMode",
      "isR18",
      "proxyMode",
    ]);
    expect(multiple.changed[0]!.hasCustom).toBe(true);
  });

  it("插件字段：只作用于匹配插件的托管订阅（含嵌套子孙），不碰本地 RSS 与其他插件", () => {
    const feeds = [
      feed({ id: "folder-feed", folderId: "folder-root", title: "父级订阅", sourceType: "plugin", syncSource: { pluginId: "miniflux" }, syncFields: { scraper_rules: "旧" } }),
      feed({ id: "child-feed", title: "子级订阅", sourceType: "plugin", syncSource: { pluginId: "miniflux" }, syncFields: { scraper_rules: "" } }),
      feed({ id: "nested-feed", title: "孙级订阅", sourceType: "plugin", syncSource: { pluginId: "miniflux" }, syncFields: {} }),
      feed({ id: "other-plugin", title: "别的插件", sourceType: "plugin", syncSource: { pluginId: "other" }, syncFields: { scraper_rules: "旧" } }),
      feed({ id: "local", title: "本地 RSS" }),
    ];
    const diff = computeFolderOverridesDiff(feeds, keepAll, [
      {
        pluginId: "miniflux",
        field: { id: "scraper_rules", label: "采集规则", type: "textarea" },
        value: "新",
      },
    ]);
    expect(diff.changedIds).toEqual(["folder-feed", "child-feed", "nested-feed"]);
    expect(diff.standardChangedIds).toEqual([]);
    expect(diff.pluginUpdates).toEqual([
      { id: "folder-feed", title: "父级订阅", folderId: "folder-root", syncFields: { scraper_rules: "新" } },
      { id: "child-feed", title: "子级订阅", syncFields: { scraper_rules: "新" } },
      { id: "nested-feed", title: "孙级订阅", syncFields: { scraper_rules: "新" } },
    ]);
    expect(diff.changed[0]!.diffs[0]).toEqual({
      kind: "plugin",
      field: "plugin:miniflux:scraper_rules",
      pluginId: "miniflux",
      fieldId: "scraper_rules",
      label: "采集规则",
      before: "旧",
      after: "新",
    });
  });

  it("显式空串是有效目标值，能与不修改区分；已是空串时不算变化", () => {
    const feeds = [
      feed({ id: "nonempty", title: "有值", sourceType: "plugin", syncSource: { pluginId: "miniflux" }, syncFields: { scraper_rules: "旧规则" } }),
      feed({ id: "empty", title: "空值", sourceType: "plugin", syncSource: { pluginId: "miniflux" }, syncFields: { scraper_rules: "" } }),
    ];
    // 不传插件目标（= 不修改）：即使旧值非空也不产生变化
    expect(computeFolderOverridesDiff(feeds, keepAll).changedIds).toEqual([]);
    const cleared = computeFolderOverridesDiff(feeds, keepAll, [
      {
        pluginId: "miniflux",
        field: { id: "scraper_rules", label: "采集规则", type: "textarea" },
        value: "",
      },
    ]);
    expect(cleared.changedIds).toEqual(["nonempty"]);
    expect(cleared.pluginUpdates).toEqual([
      { id: "nonempty", title: "有值", syncFields: { scraper_rules: "" } },
    ]);
    expect(cleared.changed[0]!.diffs[0]).toMatchObject({
      kind: "plugin",
      before: "旧规则",
      after: "",
    });
    expect(cleared.changed[0]!.hasCustom).toBe(true);
  });

  it("标准覆盖与插件字段同次合并：diff 同时包含两类，标准 feedIds 与插件更新互不污染", () => {
    const feeds = [
      feed({
        id: "f1",
        title: "订阅一",
        autoTranslate: false,
        sourceType: "plugin",
        syncSource: { pluginId: "miniflux" },
        syncFields: { scraper_rules: "旧", rewrite_rules: "保留" },
      }),
      feed({
        id: "f2",
        title: "仅插件",
        autoTranslate: true,
        sourceType: "plugin",
        syncSource: { pluginId: "miniflux" },
        syncFields: { scraper_rules: "旧", rewrite_rules: "保留" },
      }),
    ];
    const diff = computeFolderOverridesDiff(
      feeds,
      { ...keepAll, autoTranslate: "on" },
      [
        {
          pluginId: "miniflux",
          field: { id: "scraper_rules", label: "采集规则", type: "textarea" },
          value: "新",
        },
      ],
    );
    expect(diff.changedIds).toEqual(["f1", "f2"]);
    expect(diff.standardChangedIds).toEqual(["f1"]);
    expect(diff.pluginUpdates).toEqual([
      { id: "f1", title: "订阅一", syncFields: { scraper_rules: "新" } },
      { id: "f2", title: "仅插件", syncFields: { scraper_rules: "新" } },
    ]);
    expect(diff.changed[0]!.diffs.map((d) => d.field)).toEqual([
      "autoTranslate",
      "plugin:miniflux:scraper_rules",
    ]);
  });
});
