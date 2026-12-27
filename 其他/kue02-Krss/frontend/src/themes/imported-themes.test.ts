import { beforeEach, describe, expect, it, vi } from "vitest";
import { LS_KEYS, writeLocalValue } from "@/lib/settings-storage";
import {
  getImportedTheme,
  listImportedThemes,
  removeImportedTheme,
  syncImportedThemeStyles,
  themeOptionsFromImported,
  upsertImportedTheme,
  upsertImportedThemes,
  type ImportedTheme,
} from "./imported-themes";

const SAMPLE: ImportedTheme = {
  id: "vsc-demo",
  name: "Demo Theme",
  mode: "dark",
  source: "acme.demo",
  tokens: { "--background": "#101010", "--foreground": "#eeeeee" },
  importedAt: 1700000000000,
};

beforeEach(() => {
  window.localStorage.clear();
});

describe("imported-themes localStorage 往返", () => {
  it("upsert 后能 list/get 到", () => {
    expect(listImportedThemes()).toEqual([]);
    upsertImportedTheme(SAMPLE);
    const themes = listImportedThemes();
    expect(themes).toHaveLength(1);
    expect(themes[0]).toEqual(SAMPLE);
    expect(getImportedTheme("vsc-demo")).toEqual(SAMPLE);
  });

  it("upsert 同一 id 覆盖而不是追加", () => {
    upsertImportedTheme(SAMPLE);
    upsertImportedTheme({ ...SAMPLE, name: "改名了" });
    const themes = listImportedThemes();
    expect(themes).toHaveLength(1);
    expect(themes[0]?.name).toBe("改名了");
  });

  it("remove 生效", () => {
    upsertImportedTheme(SAMPLE);
    removeImportedTheme("vsc-demo");
    expect(listImportedThemes()).toEqual([]);
    expect(getImportedTheme("vsc-demo")).toBeUndefined();
  });
});

describe("坏数据忽略", () => {
  it("非法 JSON 视为空", () => {
    writeLocalValue(LS_KEYS.importedThemes, "{not-json");
    expect(listImportedThemes()).toEqual([]);
  });

  it("数组里的非法条目被过滤", () => {
    writeLocalValue(
      LS_KEYS.importedThemes,
      JSON.stringify([{}, { id: 5 }, { ...SAMPLE, mode: "blue" }, SAMPLE]),
    );
    const themes = listImportedThemes();
    expect(themes).toHaveLength(1);
    expect(themes[0]?.id).toBe("vsc-demo");
  });
});

describe("样式注入", () => {
  it("注入单个 style，内容含 [data-theme] 与 token 声明", () => {
    upsertImportedTheme(SAMPLE);
    syncImportedThemeStyles();
    const el = document.getElementById("krss-imported-theme-styles");
    expect(el).not.toBeNull();
    expect(el?.textContent).toContain('[data-theme="vsc-demo"]');
    expect(el?.textContent).toContain("--background: #101010;");

    removeImportedTheme("vsc-demo");
    expect(document.getElementById("krss-imported-theme-styles")?.textContent ?? "").not.toContain(
      "vsc-demo",
    );
  });
});

describe("themeOptionsFromImported", () => {
  it("按 mode 过滤，color 取 --background", () => {
    upsertImportedTheme(SAMPLE);
    expect(themeOptionsFromImported("dark")).toEqual([
      { id: "vsc-demo", name: "Demo Theme", color: "#101010" },
    ]);
    expect(themeOptionsFromImported("light")).toEqual([]);
  });
});

describe("批量 upsert：一次写库", () => {
  const theme = (id: string, over: Partial<ImportedTheme> = {}): ImportedTheme => ({
    ...SAMPLE,
    id,
    name: id,
    ...over,
  });

  it("最终库内容与逐条 upsert 完全一致（含覆盖库内已有 id、批内重复 id）", () => {
    const seed = [theme("vsc-a", { importedAt: 1 }), theme("vsc-b", { importedAt: 2 })];
    const batch = [
      theme("vsc-a", { name: "覆盖库内已有", importedAt: 3 }),
      theme("vsc-c", { importedAt: 4 }),
      theme("vsc-c", { name: "批内后写覆盖先写", importedAt: 5 }),
      theme("vsc-d", { importedAt: 6 }),
    ];

    for (const item of seed) upsertImportedTheme(item);
    for (const item of batch) upsertImportedTheme(item);
    const perItem = listImportedThemes();

    window.localStorage.clear();
    for (const item of seed) upsertImportedTheme(item);
    upsertImportedThemes(batch);
    const batched = listImportedThemes();

    expect(batched).toEqual(perItem);
    expect(batched.map((item) => item.id)).toEqual(["vsc-a", "vsc-b", "vsc-c", "vsc-d"]);
    expect(batched[0]?.name).toBe("覆盖库内已有");
    expect(batched[2]?.name).toBe("批内后写覆盖先写");
  });

  it("触发体积上限淘汰时，最终库内容仍与逐条 upsert 一致", () => {
    const big = (id: string, importedAt: number): ImportedTheme =>
      theme(id, {
        importedAt,
        tokens: { "--background": "#101010", "--padding": "x".repeat(120 * 1024) },
      });
    const themes = [big("vsc-1", 1), big("vsc-2", 2), big("vsc-3", 3), big("vsc-4", 4), big("vsc-5", 5)];

    for (const item of themes) upsertImportedTheme(item);
    const perItem = listImportedThemes();
    // 库上限 400KB：5 条 × 120KB 必然触发淘汰
    expect(perItem.length).toBeLessThan(themes.length);

    window.localStorage.clear();
    upsertImportedThemes(themes);
    expect(listImportedThemes()).toEqual(perItem);
  });

  it("批量只写库一次（逐条写会写 N 次）", () => {
    for (const item of [theme("vsc-a"), theme("vsc-b")]) upsertImportedTheme(item);

    const setItem = vi.spyOn(Storage.prototype, "setItem");
    try {
      upsertImportedThemes([theme("vsc-c"), theme("vsc-d"), theme("vsc-e")]);
      expect(setItem.mock.calls.filter(([key]) => key === LS_KEYS.importedThemes.key)).toHaveLength(1);
    } finally {
      setItem.mockRestore();
    }
    expect(listImportedThemes().map((item) => item.id)).toEqual([
      "vsc-a",
      "vsc-b",
      "vsc-c",
      "vsc-d",
      "vsc-e",
    ]);
  });
});
