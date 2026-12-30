import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/api", () => ({
  getAuthToken: vi.fn(() => "test-token"),
  getUISettings: vi.fn(),
  putUISettings: vi.fn(async () => ({ ok: true })),
}));

import {
  getUISettings,
  readUISettingsPackage,
  resetUISettingsToDefaults,
  sanitizeBag,
  setUISetting,
} from "./useUISettings";

describe("screenEffect 设置：归一 / 同步 / 重置", () => {
  beforeEach(() => {
    localStorage.clear();
    resetUISettingsToDefaults();
  });

  it("sanitizeBag 逐字段归一：非法 tint 回落、越界数值夹取、非布尔回落", () => {
    const bag = sanitizeBag({
      screenEffect: {
        tint: "#zzzzzz",
        grain: 2,
        dim: 5,
        intensity: -1,
        grayscale: "x",
        enabled: "yes",
      },
    });
    expect(bag.screenEffect).toEqual({
      enabled: false,
      tint: "#ffffff",
      intensity: 0,
      grain: 1,
      dim: 0.85,
      grayscale: false,
    });
  });

  it("非对象 / 缺失字段回落中性默认", () => {
    expect(sanitizeBag({ screenEffect: "junk" }).screenEffect).toEqual({
      ...getUISettings().screenEffect,
    });
    expect(sanitizeBag({ screenEffect: {} }).screenEffect).toEqual({
      enabled: false,
      tint: "#ffffff",
      intensity: 1,
      grain: 0,
      dim: 0,
      grayscale: false,
    });
  });

  it("setUISetting 落 shared 段（跨设备同步），不进 device 段", () => {
    setUISetting("screenEffect", {
      enabled: true,
      tint: "#112233",
      intensity: 1,
      grain: 0,
      dim: 0,
      grayscale: false,
    });
    const pkg = readUISettingsPackage();
    expect(pkg.shared.screenEffect).toEqual(
      expect.objectContaining({ tint: "#112233", enabled: true }),
    );
    expect(pkg.device.desktop.screenEffect).toBeUndefined();
    expect(pkg.device.mobile.screenEffect).toBeUndefined();
  });

  it("恢复默认后 screenEffect 回到中性默认", () => {
    setUISetting("screenEffect", {
      enabled: true,
      tint: "#112233",
      intensity: 1,
      grain: 0.4,
      dim: 0.3,
      grayscale: true,
    });
    resetUISettingsToDefaults();
    expect(getUISettings().screenEffect).toEqual({
      enabled: false,
      tint: "#ffffff",
      intensity: 1,
      grain: 0,
      dim: 0,
      grayscale: false,
    });
  });
});
