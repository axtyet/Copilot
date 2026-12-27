import { beforeEach, describe, expect, it, vi } from "vitest";
import { LS_KEYS, writeLocalValue } from "@/lib/settings-storage";
import {
  IMPORTED_THEMES_CHANGED_EVENT,
  listImportedThemes,
  removeImportedTheme,
  upsertImportedTheme,
  type ImportedTheme,
} from "./imported-themes";
import {
  applyThemeWrite,
  isThemeWritten,
  THEME_LIGHT_PREFERENCE,
  THEME_DARK_PREFERENCE,
  THEME_WRITE_LIMITS,
  THEME_WRITE_MESSAGE_KEYS,
  type ThemeWriteInput,
  type ThemeWriteLimits,
} from "./theme-write-effect";

beforeEach(() => {
  window.localStorage.clear();
});

/** 一条合法主题原文（纯 ASCII，字符数 = 字节数），补到恰好 `size` 字节。 */
function themeOfBytes(size: number, type: "dark" | "light" = "dark"): string {
  const build = (pad: string) =>
    `{"name":"${pad}","type":"${type}","colors":{"editor.background":"#011627"}}`;
  const base = build("");
  const pad = size - base.length;
  if (pad < 0) throw new Error(`size ${size} 比最小主题原文 ${base.length} 还小`);
  return build("x".repeat(pad));
}

const bytes = (text: string) => new TextEncoder().encode(text).length;

const input = (themes: ThemeWriteInput["themes"]): ThemeWriteInput => ({
  extensionId: "acme.demo",
  themes,
});

const limits = (over: Partial<ThemeWriteLimits>): ThemeWriteLimits => ({
  ...THEME_WRITE_LIMITS,
  ...over,
});

describe("默认闸门与原内置服务同值", () => {
  it("单条 16MiB / 64 条 / 总量 64MiB", () => {
    expect(THEME_WRITE_LIMITS).toEqual({
      entryBytes: 16 << 20,
      maxThemes: 64,
      totalBytes: 64 << 20,
    });
  });
});

describe("正常输入行为不变", () => {
  it("两条主题（dark + light）全写库，计数 / 提示 / 选中项与闸门引入前一致", async () => {
    const result = await applyThemeWrite(
      input([
        { name: "Night Owl", mode: "vs-dark", colors: themeOfBytes(200, "dark"), hasInclude: false },
        { name: "Night Owl Light", mode: "vs", colors: themeOfBytes(200, "light"), hasInclude: false },
      ]),
    );

    expect(result.applied).toBe(2);
    expect(result.skipped).toBe(0);
    expect(result.failed).toBe(0);
    expect(result.messages).toEqual([{ key: THEME_WRITE_MESSAGE_KEYS.success, args: { n: 2 } }]);
    expect(result.selections).toEqual([
      { key: THEME_LIGHT_PREFERENCE, value: "vsc-acme-demo-night-owl-light" },
      { key: THEME_DARK_PREFERENCE, value: "vsc-acme-demo-night-owl" },
    ]);
    expect(listImportedThemes().map((theme) => theme.id)).toEqual([
      "vsc-acme-demo-night-owl",
      "vsc-acme-demo-night-owl-light",
    ]);
  });

  it("hasInclude 仍计 skipped、坏原文仍计 failed（闸门不动既有计数语义）", async () => {
    const result = await applyThemeWrite(
      input([
        { name: "带 include", colors: themeOfBytes(120), hasInclude: true },
        { name: "坏原文", colors: "{不是 JSON", hasInclude: false },
      ]),
    );
    expect(result.applied).toBe(0);
    expect(result.skipped).toBe(1);
    expect(result.failed).toBe(1);
    expect(result.messages).toEqual([
      { key: THEME_WRITE_MESSAGE_KEYS.skipped, args: { n: 1 } },
      { key: THEME_WRITE_MESSAGE_KEYS.failed, args: { n: 1 } },
    ]);
  });
});

describe("三道闸（语义照搬原内置服务 extractThemesFromVSIX）", () => {
  it("单条闸：超过单条上限的主题丢弃，不计入 applied / skipped / failed", async () => {
    const result = await applyThemeWrite(
      input([
        { name: "太大", colors: themeOfBytes(101), hasInclude: false },
        { name: "刚好", colors: themeOfBytes(100), hasInclude: false },
      ]),
      limits({ entryBytes: 100, maxThemes: 10, totalBytes: 10_000 }),
    );

    expect(result.applied).toBe(1);
    expect(result.skipped).toBe(0);
    expect(result.failed).toBe(0);
    expect(result.messages).toEqual([{ key: THEME_WRITE_MESSAGE_KEYS.success, args: { n: 1 } }]);
    expect(listImportedThemes().map((theme) => theme.name)).toEqual(["刚好"]);
  });

  it("单条闸超限按上限扣总量预算（原服务 remaining -= limit），后续主题跟着被丢", async () => {
    // 总量 150、单条 100：第一条 120 字节 > min(100, 150)=100 ⇒ 丢弃并扣 100，剩 50；
    // 第二条 80 字节 > min(100, 50)=50 ⇒ 丢弃并扣 50，剩 0。
    const result = await applyThemeWrite(
      input([
        { name: "大", colors: themeOfBytes(120), hasInclude: false },
        { name: "中", colors: themeOfBytes(80), hasInclude: false },
      ]),
      limits({ entryBytes: 100, maxThemes: 10, totalBytes: 150 }),
    );

    expect(result.applied).toBe(0);
    expect(result.skipped).toBe(0);
    expect(result.failed).toBe(0);
    expect(result.messages).toEqual([{ key: THEME_WRITE_MESSAGE_KEYS.empty }]);
    expect(listImportedThemes()).toEqual([]);
  });

  it("条数闸：超过条数上限的主题静默丢弃（break），不计数", async () => {
    const result = await applyThemeWrite(
      input([
        // 名字用 ASCII：主题 id 是 slug 化的，非 ASCII 名字会撞成同一个 id
        { name: "one", colors: themeOfBytes(120), hasInclude: false },
        { name: "two", colors: themeOfBytes(120), hasInclude: false },
        { name: "three", colors: themeOfBytes(120), hasInclude: false },
      ]),
      limits({ maxThemes: 2 }),
    );

    expect(result.applied).toBe(2);
    expect(result.messages).toEqual([{ key: THEME_WRITE_MESSAGE_KEYS.success, args: { n: 2 } }]);
    expect(listImportedThemes().map((theme) => theme.name)).toEqual(["one", "two"]);
  });

  it("条数闸把 hasInclude 的主题也算进条数（原服务 len(themes) 含它们）", async () => {
    const result = await applyThemeWrite(
      input([
        { name: "带 include", colors: themeOfBytes(120), hasInclude: true },
        { name: "正常", colors: themeOfBytes(120), hasInclude: false },
      ]),
      limits({ maxThemes: 1 }),
    );

    expect(result.applied).toBe(0);
    expect(result.skipped).toBe(1);
    expect(listImportedThemes()).toEqual([]);
  });

  it("总量闸：预算用尽后剩余主题静默丢弃（break）", async () => {
    const result = await applyThemeWrite(
      input([
        { name: "一", colors: themeOfBytes(120), hasInclude: false },
        { name: "二", colors: themeOfBytes(80), hasInclude: false },
      ]),
      limits({ entryBytes: 1000, maxThemes: 10, totalBytes: 120 }),
    );

    expect(result.applied).toBe(1);
    expect(listImportedThemes().map((theme) => theme.name)).toEqual(["一"]);
  });

  it("hasInclude 的主题不占总量预算", async () => {
    const result = await applyThemeWrite(
      input([
        { name: "带 include", colors: themeOfBytes(200), hasInclude: true },
        { name: "正常", colors: themeOfBytes(120), hasInclude: false },
      ]),
      limits({ entryBytes: 1000, maxThemes: 10, totalBytes: 120 }),
    );

    expect(result.applied).toBe(1);
    expect(result.skipped).toBe(1);
    expect(listImportedThemes().map((theme) => theme.name)).toEqual(["正常"]);
  });

  it("体积按 UTF-8 字节数算，不按 String.length", async () => {
    const colors = '{"name":"汉字","type":"dark","colors":{"editor.background":"#011627"}}';
    expect(colors.length).toBeLessThan(bytes(colors));

    const tooSmall = await applyThemeWrite(
      input([{ name: "汉字", colors, hasInclude: false }]),
      // 字符数刚好够、字节数不够：按字节算必须被丢
      limits({ entryBytes: colors.length, maxThemes: 10, totalBytes: 10_000 }),
    );
    expect(tooSmall.applied).toBe(0);
    expect(tooSmall.messages).toEqual([{ key: THEME_WRITE_MESSAGE_KEYS.empty }]);

    const fits = await applyThemeWrite(
      input([{ name: "汉字", colors, hasInclude: false }]),
      limits({ entryBytes: bytes(colors), maxThemes: 10, totalBytes: 10_000 }),
    );
    expect(fits.applied).toBe(1);
    expect(fits.failed).toBe(0);
  });

  it("全部被闸门丢掉 ⇒ 三个计数都是 0，只落 empty，不新增任何文案", async () => {
    const result = await applyThemeWrite(
      input([{ name: "太大", colors: themeOfBytes(200), hasInclude: false }]),
      limits({ entryBytes: 66, maxThemes: 10, totalBytes: 10_000 }),
    );

    expect(result).toEqual({
      applied: 0,
      skipped: 0,
      failed: 0,
      messages: [{ key: THEME_WRITE_MESSAGE_KEYS.empty }],
      selections: [],
    });
  });
});

describe("isThemeWritten：source 集合按库版本缓存", () => {
  const imported = (id: string, source: string): ImportedTheme => ({
    id,
    name: id,
    mode: "dark",
    source,
    tokens: { "--background": "#011627" },
    importedAt: 1,
  });

  it("重复推导不再每行重读整库（存储读取计数）", () => {
    upsertImportedTheme(imported("vsc-acme-a", "acme.a"));
    // 预热：第一次推导把整座库读一遍并建缓存
    expect(isThemeWritten("acme.a")).toBe(true);

    const getItem = vi.spyOn(Storage.prototype, "getItem");
    try {
      const rows = Array.from({ length: 200 }, (_, index) => `acme.row-${index}`);
      expect(rows.map((id) => isThemeWritten(id))).toEqual(rows.map(() => false));
      expect(isThemeWritten("acme.a")).toBe(true);
      expect(isThemeWritten({ extensionId: "acme.a", themes: [] })).toBe(true);
      // 200+ 次推导：整库读取 0 次（缓存命中）
      expect(getItem).not.toHaveBeenCalled();
    } finally {
      getItem.mockRestore();
    }
  });

  it("写库 / 删主题 / 事件广播 / 整库被清掉后缓存都失效", () => {
    upsertImportedTheme(imported("vsc-acme-a", "acme.a"));
    expect(isThemeWritten("acme.a")).toBe(true);
    expect(isThemeWritten("acme.b")).toBe(false);

    // 写库
    upsertImportedTheme(imported("vsc-acme-b", "acme.b"));
    expect(isThemeWritten("acme.b")).toBe(true);

    // 删主题
    removeImportedTheme("vsc-acme-a");
    expect(isThemeWritten("acme.a")).toBe(false);
    expect(isThemeWritten("acme.b")).toBe(true);

    // 库内容被别处直接改过（键还在、不经写路径），只有事件广播能让缓存失效
    writeLocalValue(LS_KEYS.importedThemes, JSON.stringify([imported("vsc-acme-c", "acme.c")]));
    const getItem = vi.spyOn(Storage.prototype, "getItem");
    try {
      window.dispatchEvent(new Event(IMPORTED_THEMES_CHANGED_EVENT));
      expect(isThemeWritten("acme.c")).toBe(true);
      // 失效后重读整座库一次
      expect(getItem.mock.calls.filter(([key]) => key === LS_KEYS.importedThemes.key)).toHaveLength(1);
    } finally {
      getItem.mockRestore();
    }

    // 整库被别处清掉（绕开写路径、也不发事件）也要失效
    window.localStorage.clear();
    expect(isThemeWritten("acme.c")).toBe(false);
  });
});
