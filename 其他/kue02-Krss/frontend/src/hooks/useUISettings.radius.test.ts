import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, it, expect, beforeEach } from "vitest";
import {
  applyComponentRadiusToDocument,
  applyUISettingsPackageFromServer,
  getUISettings,
  resetUISettingsToDefaults,
  normalizeComponentRadius,
  COMPONENT_RADIUS_MIN,
  COMPONENT_RADIUS_MAX,
  COMPONENT_RADIUS_DEFAULT,
} from "./useUISettings";

/**
 * 第五批 J 项（形状 · 圆角三合一重做：0–24px 可拖拽滑杆，默认 8px）：
 * ① 持久化单键 `componentRadius` 存数值 px（0–24，默认 8）；旧预设字符串与越界/NaN 归一到 0–24；
 * ② apply 写 `--radius = {v}px` 与 `--ui-icon-radius = {v}px`（+ 两个 data 属性）；
 *    表单 `--field-radius` 由 HeroUI 原生 `calc(var(--radius) * 1.5)` 计算，不写内联；
 * ③ `index.css` 不再压 Button 成 `var(--radius)`，保留 HeroUI 原生 ×3（8px→24px 旧版默认观感）；
 *    大容器派生圆角对 0–24 所有 v 统一封顶 32px（无 full 专用分支）；
 * ④ 老键 `buttonRadius` 搬家链继续可用；旧 `fieldRadius` / `iconRadius` 键安全丢弃。
 */
describe("圆角基准数值归一", () => {
  it("常量：0–24，默认 8", () => {
    expect(COMPONENT_RADIUS_MIN).toBe(0);
    expect(COMPONENT_RADIUS_MAX).toBe(24);
    expect(COMPONENT_RADIUS_DEFAULT).toBe(8);
  });

  it("数字：0/8/12/16/24 保留，四舍五入并钳制到 0–24，NaN/Infinity → 8", () => {
    for (const value of [0, 8, 12, 16, 24]) {
      expect(normalizeComponentRadius(value)).toBe(value);
    }
    expect(normalizeComponentRadius(-1)).toBe(0);
    expect(normalizeComponentRadius(-100)).toBe(0);
    expect(normalizeComponentRadius(25)).toBe(24);
    expect(normalizeComponentRadius(999)).toBe(24);
    expect(normalizeComponentRadius(12.4)).toBe(12);
    expect(normalizeComponentRadius(12.6)).toBe(13);
    expect(normalizeComponentRadius(Number.NaN)).toBe(8);
    expect(normalizeComponentRadius(Number.POSITIVE_INFINITY)).toBe(8);
    expect(normalizeComponentRadius(Number.NEGATIVE_INFINITY)).toBe(8);
  });

  it("旧字符串迁移：default→8、soft/xl→12、large→16、full→24、none→0、xs→2、sm→4、lg→10", () => {
    const cases: Array<[string, number]> = [
      ["default", 8],
      ["soft", 12],
      ["xl", 12],
      ["large", 16],
      ["full", 24],
      ["none", 0],
      ["xs", 2],
      ["sm", 4],
      ["lg", 10],
    ];
    for (const [raw, expected] of cases) {
      expect(normalizeComponentRadius(raw)).toBe(expected);
    }
    // 数字字符串按数字处理
    expect(normalizeComponentRadius("0")).toBe(0);
    expect(normalizeComponentRadius(" 14 ")).toBe(14);
    expect(normalizeComponentRadius("30")).toBe(24);
    // 未知脏值 / 非法类型回落默认 8
    for (const raw of ["weird", "md", "", "12px", null, undefined, true, {}, []]) {
      expect(normalizeComponentRadius(raw)).toBe(8);
    }
  });
});

describe("圆角 CSS 变量与 index.css 派生规则", () => {
  beforeEach(() => {
    const root = document.documentElement;
    root.removeAttribute("data-component-radius");
    root.removeAttribute("data-icon-radius");
    root.removeAttribute("data-field-radius");
    root.style.removeProperty("--radius");
    root.style.removeProperty("--field-radius");
    root.style.removeProperty("--ui-icon-radius");
  });

  it("0/8/12/16/24：写 --radius 与 --ui-icon-radius = {v}px、两个 data 属性；不写死 --field-radius", () => {
    const root = document.documentElement;
    for (const v of [0, 8, 12, 16, 24]) {
      applyComponentRadiusToDocument(v);
      expect(root.style.getPropertyValue("--radius")).toBe(`${v}px`);
      expect(root.style.getPropertyValue("--ui-icon-radius")).toBe(`${v}px`);
      // 保留 HeroUI 原生表单比例 calc(var(--radius) * 1.5)：不写内联覆盖
      expect(root.style.getPropertyValue("--field-radius")).toBe("");
      expect(root.getAttribute("data-component-radius")).toBe(String(v));
      expect(root.getAttribute("data-icon-radius")).toBe(String(v));
      expect(root.hasAttribute("data-field-radius")).toBe(false);
    }
  });

  it("切换覆盖：24 → 0 → 12 时属性与变量逐项更新；清理旧版 data-field-radius / --field-radius 残留", () => {
    const root = document.documentElement;
    applyComponentRadiusToDocument(24);
    expect(root.getAttribute("data-component-radius")).toBe("24");
    expect(root.style.getPropertyValue("--radius")).toBe("24px");

    applyComponentRadiusToDocument(0);
    expect(root.getAttribute("data-component-radius")).toBe("0");
    expect(root.getAttribute("data-icon-radius")).toBe("0");
    expect(root.style.getPropertyValue("--radius")).toBe("0px");
    expect(root.style.getPropertyValue("--ui-icon-radius")).toBe("0px");

    root.setAttribute("data-field-radius", "soft");
    root.style.setProperty("--field-radius", "18px");
    applyComponentRadiusToDocument(12);
    expect(root.getAttribute("data-component-radius")).toBe("12");
    expect(root.getAttribute("data-icon-radius")).toBe("12");
    expect(root.style.getPropertyValue("--radius")).toBe("12px");
    expect(root.style.getPropertyValue("--ui-icon-radius")).toBe("12px");
    expect(root.style.getPropertyValue("--field-radius")).toBe("");
    expect(root.hasAttribute("data-field-radius")).toBe(false);
  });

  it("运行期非法值 apply 按默认 8 落地", () => {
    const root = document.documentElement;
    applyComponentRadiusToDocument(Number.NaN);
    expect(root.style.getPropertyValue("--radius")).toBe("8px");
    expect(root.style.getPropertyValue("--ui-icon-radius")).toBe("8px");
    expect(root.getAttribute("data-component-radius")).toBe("8");
    expect(root.getAttribute("data-icon-radius")).toBe("8");
  });

  it("index.css：保留按钮原生 ×3（不压成 var(--radius)），大容器派生圆角对所有 v 封顶 32px、无 full 专用分支", () => {
    const css = readFileSync(resolve(process.cwd(), "src/index.css"), "utf8");
    // Button 不再被强制成 var(--radius)，HeroUI 原生 calc(var(--radius) * 3) 生效
    expect(css).not.toContain('html[data-component-radius] [data-slot="button"]');
    // 大容器 2xl/3xl 与 Tailwind rounded-2xl/3xl 统一封顶 32px
    expect(css).toContain("--radius-2xl: min(32px, calc(var(--radius) * 2));");
    expect(css).toContain("--radius-3xl: min(32px, calc(var(--radius) * 3));");
    expect(css).toContain("border-radius: min(32px, calc(var(--radius) * 2));");
    expect(css).toContain("border-radius: min(32px, calc(var(--radius) * 3));");
    // 不再有 full 属性专用分支
    expect(css).not.toContain('data-component-radius="full"');
    // 订阅图标仍走 data-icon-radius 收口
    expect(css).toContain('html[data-icon-radius] [data-slot="feed-avatar"]');
  });
});

describe("圆角旧值迁移与同步兼容", () => {
  it("旧的已保存 componentRadius 字符串归一为数值：default→8、soft→12、xl→12、large→16、full→24、none→0、xs→2、sm→4、lg→10、未知→8", () => {
    const cases: Array<[string, number]> = [
      ["default", 8],
      ["soft", 12],
      ["xl", 12],
      ["large", 16],
      ["full", 24],
      ["none", 0],
      ["xs", 2],
      ["sm", 4],
      ["lg", 10],
      ["md", 8],
      ["weird", 8],
    ];
    for (const [legacy, expected] of cases) {
      applyUISettingsPackageFromServer({
        shared: { componentRadius: legacy },
        device: { desktop: {}, mobile: {} },
      });
      expect(getUISettings().componentRadius).toBe(expected);
    }
  });

  it("已保存的数值 componentRadius：合法值保留，越界钳制到 0–24，数字字符串转数值", () => {
    for (const [raw, expected] of [
      [0, 0],
      [12, 12],
      [24, 24],
      [30, 24],
      [-5, 0],
      ["16", 16],
    ] as Array<[number | string, number]>) {
      applyUISettingsPackageFromServer({
        shared: { componentRadius: raw },
        device: { desktop: {}, mobile: {} },
      });
      expect(getUISettings().componentRadius).toBe(expected);
    }
  });

  it("老键 buttonRadius 搬家链继续可用：xl→12、large→16、full→24、none→0、其余旧值/未知→8", () => {
    const cases: Array<[string, number]> = [
      ["xl", 12],
      ["large", 16],
      ["full", 24],
      ["none", 0],
      ["xs", 2],
      ["sm", 4],
      ["lg", 10],
      ["default", 8],
      ["weird", 8],
    ];
    for (const [legacy, expected] of cases) {
      applyUISettingsPackageFromServer({
        shared: { buttonRadius: legacy },
        device: { desktop: {}, mobile: {} },
      });
      expect(getUISettings().componentRadius).toBe(expected);
    }
  });

  it("旧三键同步丢弃：fieldRadius / iconRadius / buttonRadius 不残留在设置里，新数值键不被覆盖", () => {
    applyUISettingsPackageFromServer({
      shared: {
        componentRadius: 16,
        fieldRadius: "soft",
        iconRadius: "large",
        buttonRadius: "full",
      },
      device: { desktop: {}, mobile: {} },
    });
    const settings = getUISettings() as unknown as Record<string, unknown>;
    expect(settings.componentRadius).toBe(16);
    expect("fieldRadius" in settings).toBe(false);
    expect("iconRadius" in settings).toBe(false);
    expect("buttonRadius" in settings).toBe(false);
  });

  it("恢复默认后 componentRadius 回到 8，apply 落地 8px 且旧版默认变量齐全", () => {
    applyUISettingsPackageFromServer({
      shared: { componentRadius: 24 },
      device: { desktop: {}, mobile: {} },
    });
    expect(getUISettings().componentRadius).toBe(24);

    resetUISettingsToDefaults();
    expect(getUISettings().componentRadius).toBe(8);

    const root = document.documentElement;
    applyComponentRadiusToDocument(24);
    applyComponentRadiusToDocument(getUISettings().componentRadius);
    expect(root.style.getPropertyValue("--radius")).toBe("8px");
    expect(root.style.getPropertyValue("--ui-icon-radius")).toBe("8px");
    expect(root.style.getPropertyValue("--field-radius")).toBe("");
    expect(root.getAttribute("data-component-radius")).toBe("8");
    expect(root.getAttribute("data-icon-radius")).toBe("8");
  });
});
