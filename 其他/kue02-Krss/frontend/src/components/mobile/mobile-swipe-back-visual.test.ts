import { describe, expect, it } from "vitest";
import { applyMobileSwipeBackVisual } from "./mobile-swipe-back-visual";

describe("applyMobileSwipeBackVisual · 左 15% 跟手返回的 App 详情层样式控制", () => {
  it("跟手拖动：写入 1:1 translate3d、禁用过渡并提示合成层", () => {
    const section = document.createElement("section");
    applyMobileSwipeBackVisual(section, 80, 0);

    expect(section.style.transform).toMatch(
      /^translate3d\(80px, 0(px)?, 0(px)?\)$/,
    );
    expect(section.style.transition).toBe("none");
    expect(section.style.willChange).toBe("transform");
  });

  it("收尾 / 回弹：按 durationMs 写 transition 与目标位移", () => {
    const section = document.createElement("section");
    applyMobileSwipeBackVisual(section, 390, 220);
    expect(section.style.transition).toBe(
      "transform 220ms cubic-bezier(0.22, 0.61, 0.36, 1)",
    );
    expect(section.style.transform).toMatch(
      /^translate3d\(390px, 0(px)?, 0(px)?\)$/,
    );

    applyMobileSwipeBackVisual(section, 0, 240);
    expect(section.style.transition).toBe(
      "transform 240ms cubic-bezier(0.22, 0.61, 0.36, 1)",
    );
    expect(section.style.transform).toMatch(
      /^translate3d\(0px, 0(px)?, 0(px)?\)$/,
    );
    expect(section.style.willChange).toBe("transform");
  });

  it("传 null 清理视觉：transform / transition / willChange 全部清空", () => {
    const section = document.createElement("section");
    applyMobileSwipeBackVisual(section, 120, 0);
    applyMobileSwipeBackVisual(section, null);

    expect(section.style.transform).toBe("");
    expect(section.style.transition).toBe("");
    expect(section.style.willChange).toBe("");
  });

  it("section 不存在时安全忽略", () => {
    expect(() => applyMobileSwipeBackVisual(null, 100)).not.toThrow();
    expect(() => applyMobileSwipeBackVisual(null, null)).not.toThrow();
  });
});