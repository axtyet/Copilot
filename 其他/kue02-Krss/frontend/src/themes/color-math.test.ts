import { describe, expect, it } from "vitest";
import {
  composite,
  contrast,
  ensureContrast,
  luminance,
  mix,
  normalizeHex,
  parseColor,
  readableInk,
  toHex,
} from "./color-math";

describe("parseColor", () => {
  it("解析 #rgb / #rrggbb / #rrggbbaa", () => {
    expect(parseColor("#fff")).toEqual({ r: 255, g: 255, b: 255, a: 1 });
    expect(parseColor("#0b0b0c")).toEqual({ r: 11, g: 11, b: 12, a: 1 });
    expect(parseColor("#11223380")).toEqual({ r: 17, g: 34, b: 51, a: 0.5019607843137255 });
  });

  it("解析 rgb()/rgba()", () => {
    expect(parseColor("rgb(1, 2, 3)")).toEqual({ r: 1, g: 2, b: 3, a: 1 });
    expect(parseColor("rgba(1,2,3,0.5)")).toEqual({ r: 1, g: 2, b: 3, a: 0.5 });
  });

  it("非法输入返回 null", () => {
    expect(parseColor("")).toBeNull();
    expect(parseColor("nope")).toBeNull();
    expect(parseColor("#12")).toBeNull();
    expect(parseColor("rgb(1,2)")).toBeNull();
    expect(parseColor("#gggggg")).toBeNull();
  });
});

describe("toHex / normalizeHex", () => {
  it("toHex 往返", () => {
    const parsed = parseColor("#1e1e2e");
    expect(parsed).not.toBeNull();
    expect(toHex(parsed!)).toBe("#1e1e2e");
  });

  it("带 alpha 输出 8 位", () => {
    expect(toHex({ r: 255, g: 0, b: 0, a: 0.5 })).toBe("#ff000080");
  });

  it("normalizeHex 归一化与校验", () => {
    expect(normalizeHex("#ABC")).toBe("#aabbcc");
    expect(normalizeHex("not-a-color")).toBeNull();
  });
});

describe("composite / mix", () => {
  it("alpha 叠加到不透明背景", () => {
    const fg = { r: 255, g: 255, b: 255, a: 0.5 };
    const bg = { r: 0, g: 0, b: 0, a: 1 };
    const out = composite(fg, bg);
    expect(Math.round(out.r)).toBe(128);
    expect(out.a).toBe(1);
  });

  it("mix 取中点为两色平均", () => {
    const a = { r: 0, g: 0, b: 0, a: 1 };
    const b = { r: 100, g: 200, b: 40, a: 1 };
    expect(mix(a, b, 0.5)).toEqual({ r: 50, g: 100, b: 20, a: 1 });
    expect(mix(a, b, 0)).toEqual(a);
    expect(mix(a, b, 1)).toEqual(b);
  });
});

describe("luminance / contrast", () => {
  it("黑<白亮度", () => {
    expect(luminance({ r: 0, g: 0, b: 0, a: 1 })).toBe(0);
    expect(luminance({ r: 255, g: 255, b: 255, a: 1 })).toBeCloseTo(1, 5);
  });

  it("黑白对比度为 21", () => {
    const black = { r: 0, g: 0, b: 0, a: 1 };
    const white = { r: 255, g: 255, b: 255, a: 1 };
    expect(contrast(black, white)).toBeCloseTo(21, 5);
  });
});

describe("ensureContrast / readableInk", () => {
  it("不足时把前景拉到目标对比度", () => {
    const bg = { r: 255, g: 255, b: 255, a: 1 };
    const fg = { r: 200, g: 200, b: 200, a: 1 };
    const fixed = ensureContrast(fg, bg, 4.5);
    expect(contrast(fixed, bg)).toBeGreaterThanOrEqual(4.5);
  });

  it("已达标时原样返回", () => {
    const bg = { r: 255, g: 255, b: 255, a: 1 };
    const fg = { r: 0, g: 0, b: 0, a: 1 };
    expect(ensureContrast(fg, bg, 4.5)).toEqual(fg);
  });

  it("可读墨色：亮背景取深墨，暗背景取白", () => {
    expect(readableInk({ r: 250, g: 250, b: 250, a: 1 })).toEqual({ r: 11, g: 11, b: 12, a: 1 });
    expect(readableInk({ r: 10, g: 10, b: 10, a: 1 })).toEqual({ r: 255, g: 255, b: 255, a: 1 });
  });
});
