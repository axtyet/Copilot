import { describe, expect, it } from "vitest";
import { contrast, parseColor } from "./color-math";
import {
  convertVscodeTheme,
  detectMode,
  parseVscodeThemeJson,
  vscodeThemeSlug,
  type ConvertedVscodeTheme,
} from "./vscode-theme";

const REQUIRED_TOKENS = [
  "--background",
  "--foreground",
  "--surface",
  "--surface-foreground",
  "--overlay",
  "--overlay-foreground",
  "--muted",
  "--scrollbar",
  "--default",
  "--default-foreground",
  "--accent",
  "--accent-foreground",
  "--field-background",
  "--field-foreground",
  "--field-placeholder",
  "--field-border",
  "--success",
  "--success-foreground",
  "--warning",
  "--warning-foreground",
  "--danger",
  "--danger-foreground",
  "--segment",
  "--segment-foreground",
  "--border",
  "--separator",
  "--focus",
  "--surface-secondary",
  "--surface-secondary-foreground",
  "--background-secondary",
  "--background-tertiary",
  "--accent-ink",
  "--accent-ink-foreground",
];

const DARK_THEME = {
  name: "One Dark Pro",
  type: "dark",
  colors: {
    "editor.background": "#282c34",
    "editor.foreground": "#abb2bf",
    "button.background": "#4d78cc",
    "sideBar.background": "#21252b",
    "activityBar.background": "#21252b",
    "editorWidget.background": "#2c313a",
    "panel.border": "#3a3f4b",
    "input.background": "#1d1f23",
    descriptionForeground: "#7f848e",
    errorForeground: "#e06c75",
    "charts.green": "#98c379",
    "editorWarning.foreground": "#e5c07b",
  },
};

const LIGHT_THEME = {
  name: "Light Plus",
  type: "light",
  colors: {
    "editor.background": "#ffffff",
    "editor.foreground": "#24292e",
    "button.background": "#0366d6",
    "sideBar.background": "#f6f8fa",
    "editorWidget.background": "#ffffff",
    "input.background": "#ffffff",
    descriptionForeground: "#6a737d",
    errorForeground: "#d73a49",
  },
};

const WEIRD_THEME = {
  name: "Weird Weird",
  colors: {
    "editor.background": "#102030",
    "editor.foreground": "rgb(230, 220, 210)",
    "textLink.foreground": "rgba(255, 200, 0, 0.8)",
    "sideBar.background": "#0a0f14",
    "panel.border": "#334455",
  },
};

function assertValidOutput(result: ConvertedVscodeTheme) {
  for (const key of REQUIRED_TOKENS) {
    const value = result.tokens[key];
    expect(value, `缺少 token ${key}`).toBeTruthy();
    expect(value).not.toContain("undefined");
    expect(value).not.toContain("NaN");
    expect(parseColor(value!), `token ${key} 不是合法颜色: ${value}`).not.toBeNull();
  }
  const accent = parseColor(result.tokens["--accent"]!);
  const accentFg = parseColor(result.tokens["--accent-foreground"]!);
  expect(accent && accentFg).toBeTruthy();
  expect(contrast(accent!, accentFg!)).toBeGreaterThanOrEqual(4.5);
}

describe("parseVscodeThemeJson", () => {
  it("容忍注释与尾逗号", () => {
    const text = `{
      // 行注释
      "name": "Demo", /* 块注释 */
      "type": "dark",
      "colors": { "editor.background": "#000000", },
    }`;
    const raw = parseVscodeThemeJson(text);
    expect(raw.name).toBe("Demo");
  });

  it("非对象抛错", () => {
    expect(() => parseVscodeThemeJson("[1, 2, 3]")).toThrow();
    expect(() => parseVscodeThemeJson("42")).toThrow();
  });
});

describe("vscodeThemeSlug", () => {
  it("小写、非字母数字转 -、前缀 vsc-", () => {
    expect(vscodeThemeSlug("One Dark Pro")).toBe("vsc-one-dark-pro");
    expect(vscodeThemeSlug("  Änß--Theme!! ")).toBe("vsc-n-theme");
  });

  it("空名兜底", () => {
    expect(vscodeThemeSlug("***")).toBe("vsc-theme");
  });
});

describe("detectMode", () => {
  it("type 优先", () => {
    expect(detectMode({ type: "light" }, "#000000")).toBe("light");
    expect(detectMode({ type: "dark" }, "#ffffff")).toBe("dark");
    expect(detectMode({ type: "hc-black" }, "#ffffff")).toBe("dark");
  });

  it("无 type 按背景亮度", () => {
    expect(detectMode({}, "#101010")).toBe("dark");
    expect(detectMode({}, "#fafafa")).toBe("light");
  });
});

describe("convertVscodeTheme", () => {
  it("暗色主题：mode、必备 token、对比度", () => {
    const result = convertVscodeTheme(DARK_THEME);
    expect(result.mode).toBe("dark");
    assertValidOutput(result);
    expect(result.tokens["--background"]).toBe("#282c34");
  });

  it("亮色主题：前景在 light 下可读", () => {
    const result = convertVscodeTheme(LIGHT_THEME);
    expect(result.mode).toBe("light");
    assertValidOutput(result);
    const fg = parseColor(result.tokens["--foreground"]!);
    const bg = parseColor(result.tokens["--background"]!);
    expect(contrast(fg!, bg!)).toBeGreaterThanOrEqual(4.5);
  });

  it("颜色奇怪的 rgba/无 type 主题也不产出非法值", () => {
    const result = convertVscodeTheme(WEIRD_THEME);
    expect(result.mode).toBe("dark");
    assertValidOutput(result);
  });

  it("缺 colors 抛错", () => {
    expect(() => convertVscodeTheme({ name: "x" })).toThrow();
  });
});
