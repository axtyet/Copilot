import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, render } from "@testing-library/react";

vi.mock("@/api", () => ({
  getAuthToken: vi.fn(() => "test-token"),
  getUISettings: vi.fn(),
  putUISettings: vi.fn(async () => ({ ok: true })),
}));

// 纸纹 dataURL 在 jsdom 里取不到 canvas；这里桩一个固定纹理，便于断言纸纹层样式。
vi.mock("./grain", () => ({
  getGrainDataURL: () => "data:image/png;base64,fake-grain",
}));

import { setUISetting, resetUISettingsToDefaults } from "@/hooks/useUISettings";
import { HOST_LAYER_SLOTS } from "@/lib/layer-slots";
import { ScreenEffectLayer } from "./ScreenEffectLayer";
import type { ScreenEffectState } from "./model";

const BASE: ScreenEffectState = {
  enabled: true,
  tint: "#ffffff",
  intensity: 1,
  grain: 0,
  dim: 0,
  grayscale: false,
};

function layers(): HTMLElement[] {
  return [...document.body.querySelectorAll<HTMLElement>("[data-screen-effect-layer]")];
}

describe("ScreenEffectLayer", () => {
  beforeEach(() => {
    localStorage.clear();
    resetUISettingsToDefaults();
  });

  afterEach(() => {
    cleanup();
  });

  it("默认关闭：body 下不渲染任何效果层", () => {
    render(<ScreenEffectLayer />);
    expect(layers()).toHaveLength(0);
  });

  it("未启用时即使参数非中性也不渲染", () => {
    setUISetting("screenEffect", { ...BASE, enabled: false, grayscale: true, dim: 0.3 });
    render(<ScreenEffectLayer />);
    expect(layers()).toHaveLength(0);
  });

  it("灰度 / 染色 / 压暗层各自存在，样式与 z-index 顺序正确", () => {
    setUISetting("screenEffect", {
      ...BASE,
      grayscale: true,
      tint: "#808080",
      intensity: 1,
      dim: 0.4,
    });
    render(<ScreenEffectLayer />);

    const byName = Object.fromEntries(layers().map((el) => [el.dataset.screenEffectLayer, el]));

    const gray = byName.grayscale;
    expect(gray).toBeDefined();
    expect(gray?.style.backdropFilter).toBe("grayscale(1)");
    expect(gray?.style.WebkitBackdropFilter).toBe("grayscale(1)");
    expect(Number(gray?.style.zIndex)).toBe(100020);

    const tint = byName.tint;
    expect(tint).toBeDefined();
    expect(tint?.style.backgroundColor).toBe("rgb(128, 128, 128)");
    expect(tint?.style.mixBlendMode).toBe("multiply");
    expect(Number(tint?.style.zIndex)).toBe(HOST_LAYER_SLOTS.screenTint);
    expect(Number(tint?.style.zIndex)).toBe(100030);

    const dim = byName.dim;
    expect(dim).toBeDefined();
    expect(dim?.style.backgroundColor).toBe("rgb(0, 0, 0)");
    expect(Number(dim?.style.opacity)).toBeCloseTo(0.4);
    expect(Number(dim?.style.zIndex)).toBe(HOST_LAYER_SLOTS.screenDim);
    expect(Number(dim?.style.zIndex)).toBe(100031);

    // 浮层槽必须严格夹在灰度/纸纹与染色/压暗之间（面板保持本色的层级契约）
    expect(HOST_LAYER_SLOTS.screenGrayscale).toBeLessThan(HOST_LAYER_SLOTS.screenGrain);
    expect(HOST_LAYER_SLOTS.screenGrain).toBeLessThan(HOST_LAYER_SLOTS.screenPanel);
    expect(HOST_LAYER_SLOTS.screenPanel).toBeLessThan(HOST_LAYER_SLOTS.screenTint);
    expect(HOST_LAYER_SLOTS.screenTint).toBeLessThan(HOST_LAYER_SLOTS.screenDim);

    // 四个层的公共基础：fixed / inset 0 / 不挡交互 / 对辅助技术隐藏
    for (const el of layers()) {
      expect(el.style.position).toBe("fixed");
      expect(el.style.inset).toBe("0px");
      expect(el.style.pointerEvents).toBe("none");
      expect(el.getAttribute("aria-hidden")).toBe("true");
    }
  });

  it("纸纹层：噪点平铺、透明度 = 颗粒 × 0.22、z-index 取宿主纸纹槽", () => {
    setUISetting("screenEffect", { ...BASE, grain: 0.5 });
    render(<ScreenEffectLayer />);

    const grain = document.body.querySelector<HTMLElement>('[data-screen-effect-layer="grain"]');
    expect(grain).toBeDefined();
    expect(grain?.style.backgroundImage).toContain("data:image/png;base64,fake-grain");
    expect(grain?.style.backgroundRepeat).toBe("repeat");
    expect(grain?.style.backgroundSize).toBe("128px 128px");
    expect(Number(grain?.style.opacity)).toBeCloseTo(0.11);
    expect(Number(grain?.style.zIndex)).toBe(HOST_LAYER_SLOTS.screenGrain);
  });

  it("层 portal 到 body 平级，不在 #root 容器内", () => {
    setUISetting("screenEffect", { ...BASE, grayscale: true });
    render(<ScreenEffectLayer />);
    const layer = document.body.querySelector<HTMLElement>('[data-screen-effect-layer="grayscale"]');
    expect(layer).toBeDefined();
    expect(layer?.parentElement).toBe(document.body);
  });

  it("染色强度为 0（计算后纯白）时不渲染染色层", () => {
    setUISetting("screenEffect", { ...BASE, tint: "#808080", intensity: 0, grayscale: true });
    render(<ScreenEffectLayer />);
    expect(
      document.body.querySelector('[data-screen-effect-layer="tint"]'),
    ).toBeNull();
  });
});
