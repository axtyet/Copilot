import { describe, expect, it } from "vitest";
import {
  getMobileGestureZone,
  getMobileGestureZoneAt,
  measureMobileGestureViewport,
  MOBILE_BACK_ZONE_RATIO,
  MOBILE_SWITCH_ZONE_RATIO,
} from "./mobile-gesture-zones";

describe("mobile-gesture-zones", () => {
  it("左 15% 为返回区、右 85% 为切篇区（390 宽分界 58.5）", () => {
    expect(MOBILE_BACK_ZONE_RATIO).toBeCloseTo(0.15);
    expect(MOBILE_SWITCH_ZONE_RATIO).toBeCloseTo(0.85);
    expect(getMobileGestureZone(0, 390)).toBe("back");
    expect(getMobileGestureZone(58.49, 390)).toBe("back");
    expect(getMobileGestureZone(58.5, 390)).toBe("switch");
    expect(getMobileGestureZone(60, 390)).toBe("switch");
    expect(getMobileGestureZone(389, 390)).toBe("switch");
  });

  it("非正宽度保守归入切篇区", () => {
    expect(getMobileGestureZone(10, 0)).toBe("switch");
    expect(getMobileGestureZone(10, -1)).toBe("switch");
    expect(getMobileGestureZone(Number.NaN, 390)).toBe("switch");
  });

  it("clientX 会先减去容器左边界再判定", () => {
    const viewport = { left: 40, width: 390 };
    expect(getMobileGestureZoneAt(40, viewport)).toBe("back");
    expect(getMobileGestureZoneAt(98.49, viewport)).toBe("back");
    expect(getMobileGestureZoneAt(98.5, viewport)).toBe("switch");
    expect(getMobileGestureZoneAt(420, viewport)).toBe("switch");
  });

  it("未启用返回区时（backZoneEnabled=false）左 15% 也归切篇区", () => {
    const viewport = { left: 0, width: 390 };
    expect(getMobileGestureZoneAt(0, viewport, false)).toBe("switch");
    expect(getMobileGestureZoneAt(10, viewport, false)).toBe("switch");
    expect(getMobileGestureZoneAt(400, viewport, false)).toBe("switch");
    expect(getMobileGestureZoneAt(10, viewport, true)).toBe("back");
  });

  it("measureMobileGestureViewport 读取 rect.left + clientWidth，缺省回退到 rect 宽与窗口宽", () => {
    const element = {
      clientWidth: 390,
      getBoundingClientRect: () => ({ left: 12, width: 380 }) as DOMRect,
    } as unknown as HTMLElement;
    expect(measureMobileGestureViewport(element)).toEqual({
      left: 12,
      width: 390,
    });

    const rectOnly = {
      clientWidth: 0,
      getBoundingClientRect: () => ({ left: 0, width: 360 }) as DOMRect,
    } as unknown as HTMLElement;
    expect(measureMobileGestureViewport(rectOnly)).toEqual({
      left: 0,
      width: 360,
    });

    expect(measureMobileGestureViewport(null)).toEqual({
      left: 0,
      width: window.innerWidth || 375,
    });
  });
});