import { beforeEach, describe, expect, it } from "vitest";
import { LS_KEYS, writeLocalValue } from "@/lib/settings-storage";
import {
  getImportedTheme,
  listImportedThemes,
  removeImportedTheme,
  syncImportedThemeStyles,
  themeOptionsFromImported,
  upsertImportedTheme,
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
