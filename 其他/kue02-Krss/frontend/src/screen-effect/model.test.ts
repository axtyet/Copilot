import { describe, expect, it } from "vitest";
import {
  normalizeScreenEffect,
  SCREEN_EFFECT_DEFAULT,
  screenEffectDimOpacity,
  screenEffectGrainOpacity,
  screenEffectTintColor,
  isScreenEffectVisible,
  type ScreenEffectState,
} from "./model";

describe("normalizeScreenEffect：归一分支", () => {
  it("非对象 → 中性默认；enabled 按 defaultEnabled", () => {
    expect(normalizeScreenEffect(null)).toEqual(SCREEN_EFFECT_DEFAULT);
    expect(normalizeScreenEffect("x")).toEqual(SCREEN_EFFECT_DEFAULT);
    expect(normalizeScreenEffect([1, 2])).toEqual(SCREEN_EFFECT_DEFAULT);
    expect(normalizeScreenEffect(undefined)).toEqual(SCREEN_EFFECT_DEFAULT);
    expect(normalizeScreenEffect(null, { defaultEnabled: true })).toEqual({
      ...SCREEN_EFFECT_DEFAULT,
      enabled: true,
    });
  });

  it("tint 只接受 6 位 hex，非法回落 #ffffff；合法值转小写", () => {
    expect(normalizeScreenEffect({ tint: "#808080" }).tint).toBe("#808080");
    expect(normalizeScreenEffect({ tint: "#FF00AA" }).tint).toBe("#ff00aa");
    for (const bad of ["#fff", "#ffffff00", "red", "#12345", 12345, null]) {
      expect(normalizeScreenEffect({ tint: bad }).tint).toBe("#ffffff");
    }
  });

  it("intensity / grain 夹到 [0,1]；dim 夹到 [0,0.85]", () => {
    const out = normalizeScreenEffect({
      intensity: 1.5,
      grain: -0.2,
      dim: 2,
    });
    expect(out.intensity).toBe(1);
    expect(out.grain).toBe(0);
    expect(out.dim).toBe(0.85);

    const low = normalizeScreenEffect({ intensity: -1, grain: 3, dim: -0.5 });
    expect(low.intensity).toBe(0);
    expect(low.grain).toBe(1);
    expect(low.dim).toBe(0);

    const nan = normalizeScreenEffect({ intensity: "abc", grain: NaN, dim: Infinity });
    expect(nan.intensity).toBe(0);
    expect(nan.grain).toBe(0);
    expect(nan.dim).toBe(0);
  });

  it("grayscale 取布尔；enabled 缺失按 defaultEnabled", () => {
    expect(normalizeScreenEffect({ grayscale: 1 }).grayscale).toBe(false);
    expect(normalizeScreenEffect({ grayscale: "yes" }).grayscale).toBe(false);
    expect(normalizeScreenEffect({ grayscale: true }).grayscale).toBe(true);
    expect(normalizeScreenEffect({}).enabled).toBe(false);
    expect(normalizeScreenEffect({}, { defaultEnabled: true }).enabled).toBe(true);
    expect(normalizeScreenEffect({ enabled: "yes" }).enabled).toBe(false);
  });

  it("缺失字段用中性默认补齐", () => {
    const out = normalizeScreenEffect({ tint: "#123456", grain: 0.4 });
    expect(out).toEqual({
      enabled: false,
      tint: "#123456",
      intensity: 1,
      grain: 0.4,
      dim: 0,
      grayscale: false,
    });
  });
});

describe("视觉换算", () => {
  it("tint 颜色：向白混合后 multiply，强度 0 或基色白时仍是纯白", () => {
    const white = normalizeScreenEffect({ tint: "#ffffff", intensity: 1 });
    expect(screenEffectTintColor(white)).toBe("#ffffff");

    const gray = normalizeScreenEffect({ tint: "#808080", intensity: 1 });
    expect(screenEffectTintColor(gray)).toBe("#808080");

    const half = normalizeScreenEffect({ tint: "#808080", intensity: 0.5 });
    // 255 * (1 - 0.5 * (1 - 128/255)) ≈ 191.5 → 192
    expect(screenEffectTintColor(half)).toBe("#c0c0c0");

    const zero = normalizeScreenEffect({ tint: "#808080", intensity: 0 });
    expect(screenEffectTintColor(zero)).toBe("#ffffff");
  });

  it("纸纹透明度 = grain × 0.22；压暗透明度 = dim（上限 0.85）", () => {
    expect(screenEffectGrainOpacity(normalizeScreenEffect({ grain: 0.5 }))).toBeCloseTo(0.11);
    expect(screenEffectDimOpacity(normalizeScreenEffect({ dim: 0.4 }))).toBeCloseTo(0.4);
    expect(screenEffectDimOpacity(normalizeScreenEffect({ dim: 1 }))).toBe(0.85);
  });
});

describe("isScreenEffectVisible", () => {
  const off: ScreenEffectState = { ...SCREEN_EFFECT_DEFAULT };

  it("关闭时不可见；任一通道非中性时可见", () => {
    expect(isScreenEffectVisible(off)).toBe(false);
    expect(isScreenEffectVisible({ ...off, enabled: true })).toBe(false);
    expect(isScreenEffectVisible({ ...off, enabled: true, grayscale: true })).toBe(true);
    expect(isScreenEffectVisible({ ...off, enabled: true, grain: 0.1 })).toBe(true);
    expect(isScreenEffectVisible({ ...off, enabled: true, dim: 0.2 })).toBe(true);
    expect(isScreenEffectVisible({ ...off, enabled: true, tint: "#808080", intensity: 1 })).toBe(true);
    // 染色强度为 0 → 计算后仍是纯白，不算可见
    expect(isScreenEffectVisible({ ...off, enabled: true, tint: "#808080", intensity: 0 })).toBe(false);
  });
});
