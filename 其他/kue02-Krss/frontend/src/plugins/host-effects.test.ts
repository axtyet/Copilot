/**
 * K1 · 宿主效果（结果 kind `hostEffects`）测试。
 *
 * 断言全部落到行为上：执行 / 不执行、三个计数、toast 键、主题 id、宿主偏好写入。
 * 不做快照。
 */
import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("./api", () => ({ fetchPluginGrants: vi.fn() }));
vi.mock("@/hooks/useTheme", () => ({ setLightTheme: vi.fn(), setDarkTheme: vi.fn() }));

import { fetchPluginGrants } from "./api";
import { setDarkTheme, setLightTheme } from "@/hooks/useTheme";
import { emptyGrants } from "./grants";
import {
  applyHostEffectSelections,
  getHostEffect,
  hostEffectMessages,
  registerHostEffect,
  resolvePluginMessage,
  runHostEffects,
  type HostEffectExecutor,
  type HostEffectResult,
} from "./host-effects";
import "@/themes/theme-write-effect";
import {
  applyThemeWrite,
  isThemeWritten,
  parseThemeWriteInput,
  THEME_DARK_PREFERENCE,
  THEME_LIGHT_PREFERENCE,
  THEME_WRITE_MESSAGE_KEYS,
} from "@/themes/theme-write-effect";
import { listImportedThemes } from "@/themes/imported-themes";
import { vscodeThemeSlug } from "@/themes/vscode-theme";
import type { TextContext } from "./areas";

const grantsMock = vi.mocked(fetchPluginGrants);

const DARK = JSON.stringify({
  name: "Night Owl",
  type: "dark",
  colors: { "editor.background": "#011627", "editor.foreground": "#d6deeb" },
});
const LIGHT = JSON.stringify({
  name: "Light Owl",
  type: "light",
  colors: { "editor.background": "#fbfbfb", "editor.foreground": "#403f53" },
});

/** 一份只授 / 不授某个能力词的授权。 */
function grantsFor(capability: string, granted: boolean, builtin = false) {
  const grants = emptyGrants("vscode-theme-store");
  grants.builtin = builtin;
  grants.capabilities = [capability];
  grants.capabilityEntries = [{ value: capability, granted, source: granted ? "user" : null }];
  return grants;
}

beforeEach(() => {
  window.localStorage.clear();
  grantsMock.mockReset();
  vi.mocked(setLightTheme).mockReset();
  vi.mocked(setDarkTheme).mockReset();
});

/* ------------------------------------------------------------------ 门禁 */

describe("runHostEffects：注册表 + 前端执行门", () => {
  function fakeExecutor(apply: HostEffectExecutor<{ id: string }>["apply"]) {
    const executor: HostEffectExecutor<{ id: string }> = {
      effect: "test.effect",
      capability: "test.cap",
      apply,
      isApplied: () => false,
    };
    registerHostEffect(executor);
    return executor;
  }

  it("未注册的 effect 词 → unknown，不执行也不查授权", async () => {
    const apply = vi.fn<HostEffectExecutor<{ id: string }>["apply"]>();
    const outcomes = await runHostEffects([{ effect: "no.such.effect", input: {} }], {
      pluginId: "p",
    });
    expect(outcomes).toEqual([{ type: "unknown", effect: "no.such.effect" }]);
    expect(apply).not.toHaveBeenCalled();
    expect(grantsMock).not.toHaveBeenCalled();
  });

  it("能力未授予 → forbidden（带 capability），执行器不被调用", async () => {
    const apply = vi.fn<HostEffectExecutor<{ id: string }>["apply"]>();
    fakeExecutor(apply);
    grantsMock.mockResolvedValue(grantsFor("test.cap", false));

    const outcomes = await runHostEffects([{ effect: "test.effect", input: { id: "a" } }], {
      pluginId: "p",
    });
    expect(outcomes).toEqual([{ type: "forbidden", effect: "test.effect", capability: "test.cap" }]);
    expect(apply).not.toHaveBeenCalled();
  });

  it("能力已授予 → applied，执行器收到入参与插件 id", async () => {
    const result: HostEffectResult = { applied: 1, skipped: 0, failed: 0 };
    const apply = vi.fn<HostEffectExecutor<{ id: string }>["apply"]>(async () => result);
    fakeExecutor(apply);
    grantsMock.mockResolvedValue(grantsFor("test.cap", true));

    const outcomes = await runHostEffects([{ effect: "test.effect", input: { id: "a" } }], {
      pluginId: "vscode-theme-store",
    });
    expect(outcomes).toEqual([{ type: "applied", effect: "test.effect", result }]);
    expect(apply).toHaveBeenCalledTimes(1);
    expect(apply).toHaveBeenCalledWith({ id: "a" }, { pluginId: "vscode-theme-store" });
  });

  it("内置插件（builtin）视为已授予", async () => {
    const apply = vi.fn<HostEffectExecutor<{ id: string }>["apply"]>(async () => ({
      applied: 0,
      skipped: 0,
      failed: 0,
    }));
    fakeExecutor(apply);
    grantsMock.mockResolvedValue(grantsFor("test.cap", false, true));

    const outcomes = await runHostEffects([{ effect: "test.effect", input: { id: "a" } }], {
      pluginId: "p",
    });
    expect(outcomes[0]?.type).toBe("applied");
    expect(apply).toHaveBeenCalledTimes(1);
  });

  it("读授权失败（请求抛错）按未授予处理：写操作宁可不做", async () => {
    const apply = vi.fn<HostEffectExecutor<{ id: string }>["apply"]>();
    fakeExecutor(apply);
    grantsMock.mockRejectedValue(new Error("network down"));

    const outcomes = await runHostEffects([{ effect: "test.effect", input: { id: "a" } }], {
      pluginId: "p",
    });
    expect(outcomes).toEqual([{ type: "forbidden", effect: "test.effect", capability: "test.cap" }]);
    expect(apply).not.toHaveBeenCalled();
  });

  it("同一次调用里同一能力只查一次授权", async () => {
    const apply = vi.fn<HostEffectExecutor<{ id: string }>["apply"]>(async () => ({
      applied: 0,
      skipped: 0,
      failed: 0,
    }));
    fakeExecutor(apply);
    grantsMock.mockResolvedValue(grantsFor("test.cap", true));

    const outcomes = await runHostEffects(
      [
        { effect: "test.effect", input: { id: "a" } },
        { effect: "test.effect", input: { id: "b" } },
      ],
      { pluginId: "p" },
    );
    expect(outcomes.map((item) => item.type)).toEqual(["applied", "applied"]);
    expect(grantsMock).toHaveBeenCalledTimes(1);
  });

  it("执行器自己抛错 → failed（带 error），不影响后面那条", async () => {
    const boom = new Error("boom");
    const apply = vi
      .fn<HostEffectExecutor<{ id: string }>["apply"]>()
      .mockRejectedValueOnce(boom)
      .mockResolvedValueOnce({ applied: 1, skipped: 0, failed: 0 });
    fakeExecutor(apply);
    grantsMock.mockResolvedValue(grantsFor("test.cap", true));

    const outcomes = await runHostEffects(
      [
        { effect: "test.effect", input: { id: "a" } },
        { effect: "test.effect", input: { id: "b" } },
      ],
      { pluginId: "p" },
    );
    expect(outcomes[0]).toEqual({ type: "failed", effect: "test.effect", error: boom });
    expect(outcomes[1]?.type).toBe("applied");
  });

  it("顺序保持：unknown → forbidden → applied", async () => {
    const apply = vi.fn<HostEffectExecutor<{ id: string }>["apply"]>(async () => ({
      applied: 1,
      skipped: 0,
      failed: 0,
    }));
    fakeExecutor(apply);
    grantsMock.mockResolvedValue(grantsFor("test.cap", true));

    const outcomes = await runHostEffects(
      [
        { effect: "no.such.effect", input: {} },
        { effect: "test.effect", input: { id: "a" } },
      ],
      { pluginId: "p" },
    );
    expect(outcomes.map((item) => item.type)).toEqual(["unknown", "applied"]);
  });
});

/* ------------------------------------------------------------------ theme.write */

describe("theme.write 执行器：计数、toast 键、主题 id", () => {
  it("注册在宿主效果表里，能力词是 theme.write", () => {
    const executor = getHostEffect("theme.write");
    expect(executor?.capability).toBe("theme.write");
    expect(executor?.isApplied).toBe(isThemeWritten);
  });

  it("applied / skipped(hasInclude) / failed(解析失败) 三个计数与 toast 键", async () => {
    const result = await applyThemeWrite({
      extensionId: "sdras.night-owl",
      themes: [
        { name: "Night Owl", colors: DARK },
        { name: "Light Owl", colors: LIGHT },
        { name: "Broken", colors: "{not json" },
        { name: "No Colors", colors: JSON.stringify({ name: "No Colors" }) },
        { name: "With Include", colors: DARK, hasInclude: true },
      ],
    });

    expect(result.applied).toBe(2);
    expect(result.skipped).toBe(1);
    expect(result.failed).toBe(2);
    expect(result.messages).toEqual([
      { key: THEME_WRITE_MESSAGE_KEYS.success, args: { n: 2 } },
      { key: THEME_WRITE_MESSAGE_KEYS.skipped, args: { n: 1 } },
      { key: THEME_WRITE_MESSAGE_KEYS.failed, args: { n: 2 } },
    ]);
  });

  it("主题 id = vscodeThemeSlug(`${extensionId}-${name}`)，source 记扩展 id", async () => {
    await applyThemeWrite({
      extensionId: "sdras.night-owl",
      themes: [
        { name: "Night Owl", colors: DARK },
        { name: "Light Owl", colors: LIGHT },
      ],
    });

    const themes = listImportedThemes();
    expect(themes.map((theme) => theme.id)).toEqual([
      vscodeThemeSlug("sdras.night-owl-Night Owl"),
      vscodeThemeSlug("sdras.night-owl-Light Owl"),
    ]);
    expect(themes.every((theme) => theme.source === "sdras.night-owl")).toBe(true);
    expect(themes.map((theme) => theme.mode)).toEqual(["dark", "light"]);
    expect(themes[0]?.tokens["--background"]).toBe("#011627");
    expect(themes[1]?.tokens["--background"]).toBe("#fbfbfb");
  });

  it("id 含 48 字符截断（与主树一致，不许改）", async () => {
    const name = "A".repeat(80);
    await applyThemeWrite({
      extensionId: "acme.long",
      themes: [{ name, colors: DARK }],
    });
    const id = listImportedThemes()[0]?.id ?? "";
    expect(id).toBe(vscodeThemeSlug(`acme.long-${name}`));
    expect(id.startsWith("vsc-")).toBe(true);
    expect(id.length).toBe(52);
  });

  it("写成功后交给宿主统一选中：每个明暗只取第一个", async () => {
    const result = await applyThemeWrite({
      extensionId: "acme.demo",
      themes: [
        { name: "Dark One", colors: DARK },
        { name: "Light One", colors: LIGHT },
        { name: "Dark Two", colors: DARK },
      ],
    });

    expect(result.selections).toEqual([
      { key: THEME_LIGHT_PREFERENCE, value: vscodeThemeSlug("acme.demo-Light One") },
      { key: THEME_DARK_PREFERENCE, value: vscodeThemeSlug("acme.demo-Dark One") },
    ]);
  });

  it("一个都没写进去（themes 为空）→ 只有 empty 提示，没有选中项", async () => {
    const result = await applyThemeWrite({ extensionId: "acme.demo", themes: [] });
    expect(result).toEqual({
      applied: 0,
      skipped: 0,
      failed: 0,
      messages: [{ key: THEME_WRITE_MESSAGE_KEYS.empty }],
      selections: [],
    });
  });

  it("重复导入同一主题：按 id 覆盖，不追加", async () => {
    const input = {
      extensionId: "sdras.night-owl",
      themes: [{ name: "Night Owl", colors: DARK }],
    };
    await applyThemeWrite(input);
    await applyThemeWrite(input);
    expect(listImportedThemes()).toHaveLength(1);
  });

  it("主题名缺失时回落 JSON 里的 name，再回落扩展 id", async () => {
    await applyThemeWrite({
      extensionId: "acme.demo",
      themes: [{ name: "", colors: DARK }, { name: "", colors: JSON.stringify({ colors: {} }) }],
    });
    expect(listImportedThemes().map((theme) => theme.name)).toEqual(["Night Owl", "acme.demo"]);
  });
});

describe("isThemeWritten：「已导入」推导（零新字段）", () => {
  it("主题库里有来源是这个扩展的主题 → true；别的扩展 / 没导入过 → false", async () => {
    expect(isThemeWritten("sdras.night-owl")).toBe(false);
    await applyThemeWrite({
      extensionId: "sdras.night-owl",
      themes: [{ name: "Night Owl", colors: DARK }],
    });
    expect(isThemeWritten("sdras.night-owl")).toBe(true);
    expect(isThemeWritten({ extensionId: "sdras.night-owl", themes: [] })).toBe(true);
    expect(isThemeWritten("acme.other")).toBe(false);
  });

  it("入参不合法（空串 / 缺 extensionId / 非对象）→ false，不抛", () => {
    expect(isThemeWritten("")).toBe(false);
    expect(isThemeWritten(undefined)).toBe(false);
    expect(isThemeWritten({ themes: [] })).toBe(false);
    expect(isThemeWritten(42)).toBe(false);
  });
});

describe("parseThemeWriteInput：形状不对整条不执行", () => {
  it("非对象 / 缺 extensionId / themes 不是数组 → null", () => {
    expect(parseThemeWriteInput(null)).toBeNull();
    expect(parseThemeWriteInput("x")).toBeNull();
    expect(parseThemeWriteInput({ extensionId: "", themes: [] })).toBeNull();
    expect(parseThemeWriteInput({ extensionId: "a" })).toBeNull();
    expect(parseThemeWriteInput({ extensionId: "a", themes: {} })).toBeNull();
  });

  it("themes 里没有 colors 字符串的条目被跳过，其余收成规范形状", () => {
    expect(
      parseThemeWriteInput({
        extensionId: "a",
        themes: [{ name: "x" }, "junk", null, { name: "y", colors: "{}", mode: "vs-dark", hasInclude: true }],
      }),
    ).toEqual({
      extensionId: "a",
      themes: [{ name: "y", colors: "{}", mode: "vs-dark", hasInclude: true }],
    });
  });

  it("注册的执行器对形状不对的入参不写库，只回 empty 提示", async () => {
    grantsMock.mockResolvedValue(grantsFor("theme.write", true));
    const [outcome] = await runHostEffects([{ effect: "theme.write", input: { themes: [] } }], {
      pluginId: "vscode-theme-store",
    });
    expect(outcome).toEqual({
      type: "applied",
      effect: "theme.write",
      result: {
        applied: 0,
        skipped: 0,
        failed: 0,
        messages: [{ key: THEME_WRITE_MESSAGE_KEYS.empty }],
      },
    });
    expect(listImportedThemes()).toHaveLength(0);
  });
});

describe("theme.write 端到端：过门禁才写宿主主题库", () => {
  const effect = {
    effect: "theme.write",
    input: { extensionId: "acme.demo", themes: [{ name: "Demo", colors: DARK }] },
  };

  it("授予 theme.write → 写进主题库", async () => {
    grantsMock.mockResolvedValue(grantsFor("theme.write", true));
    const [outcome] = await runHostEffects([effect], { pluginId: "vscode-theme-store" });
    expect(outcome?.type).toBe("applied");
    expect(listImportedThemes().some((theme) => theme.source === "acme.demo")).toBe(true);
  });

  it("未授予 theme.write → forbidden，主题库一个字节都不动", async () => {
    grantsMock.mockResolvedValue(grantsFor("theme.write", false));
    const [outcome] = await runHostEffects([effect], { pluginId: "vscode-theme-store" });
    expect(outcome).toEqual({
      type: "forbidden",
      effect: "theme.write",
      capability: "theme.write",
    });
    expect(listImportedThemes()).toHaveLength(0);
  });
});

/* ------------------------------------------------------------------ 写后偏好 / 提示 */

describe("applyHostEffectSelections：宿主统一落偏好", () => {
  it("写成功后浅色 / 深色各落一次；不认识的键忽略", () => {
    applyHostEffectSelections([
      { key: THEME_LIGHT_PREFERENCE, value: "vsc-light" },
      { key: THEME_DARK_PREFERENCE, value: "vsc-dark" },
      { key: "no.such.preference", value: "x" },
    ]);
    expect(setLightTheme).toHaveBeenCalledTimes(1);
    expect(setLightTheme).toHaveBeenCalledWith("vsc-light");
    expect(setDarkTheme).toHaveBeenCalledTimes(1);
    expect(setDarkTheme).toHaveBeenCalledWith("vsc-dark");
  });
});

describe("提示文案：查插件字典 + {{name}} 插值", () => {
  const ctx: TextContext = {
    dictionaries: {
      "vscode-theme-store": {
        zh: { "theme.import.success": "已导入 {{n}} 个主题" },
        en: { "theme.import.success": "Imported {{n}} themes" },
      },
    },
    plugin: "vscode-theme-store",
    lang: "zh",
  };

  it("命中字典并插值", () => {
    expect(resolvePluginMessage(ctx, { key: "theme.import.success", args: { n: 4 } })).toBe(
      "已导入 4 个主题",
    );
  });

  it("缺键回落 key 本身；缺的插值原样留着", () => {
    expect(resolvePluginMessage(ctx, { key: "theme.import.failed", args: { n: 1 } })).toBe(
      "theme.import.failed",
    );
    expect(resolvePluginMessage(ctx, { key: "theme.import.success", args: {} })).toBe(
      "已导入 {{n}} 个主题",
    );
  });

  it("hostEffectMessages：message 在前，messages 按序在后", () => {
    expect(
      hostEffectMessages({
        applied: 1,
        skipped: 0,
        failed: 0,
        message: { key: "a" },
        messages: [{ key: "b" }, { key: "c" }],
      }),
    ).toEqual([{ key: "a" }, { key: "b" }, { key: "c" }]);
    expect(hostEffectMessages({ applied: 0, skipped: 0, failed: 0 })).toEqual([]);
  });
});
