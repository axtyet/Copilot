import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/api", () => ({
  getAuthToken: vi.fn(() => "test-token"),
  getUISettings: vi.fn(),
  putUISettings: vi.fn(async () => ({ ok: true })),
}));

import { getUISettings, resetUISettingsToDefaults } from "@/hooks/useUISettings";
import { getHostEffect } from "@/plugins/host-effects";
import {
  applyScreenWrite,
  isScreenEffectApplied,
  readScreenEffect,
} from "./screen-write-effect";

describe("screen.write 执行器", () => {
  beforeEach(() => {
    localStorage.clear();
    resetUISettingsToDefaults();
  });

  it("注册在宿主效果表里，能力词 screen.write，带 read 回读", () => {
    const executor = getHostEffect("screen.write");
    expect(executor?.capability).toBe("screen.write");
    expect(typeof executor?.read).toBe("function");
  });

  it("apply 把归一后的参数写进 screenEffect 设置，回 applied=1", () => {
    const result = applyScreenWrite({
      tint: "#FF0000",
      intensity: 0.8,
      grain: 0.3,
      dim: 1,
      grayscale: true,
    });
    expect(result).toEqual({ applied: 1, skipped: 0, failed: 0 });

    const current = getUISettings().screenEffect;
    expect(current.enabled).toBe(true);
    expect(current.tint).toBe("#ff0000");
    expect(current.intensity).toBeCloseTo(0.8);
    expect(current.grain).toBeCloseTo(0.3);
    expect(current.dim).toBe(0.85);
    expect(current.grayscale).toBe(true);
  });

  it("read 返回当前持久化状态的纯副本", () => {
    applyScreenWrite({ grain: 0.2, dim: 0.1 });
    const read = readScreenEffect();
    expect(read).toEqual(getUISettings().screenEffect);
    // 改读回值不影响宿主状态
    read.grain = 0.9;
    expect(getUISettings().screenEffect.grain).toBeCloseTo(0.2);
  });

  it("isApplied：归一后一致才 true；改动 / 非对象为 false", () => {
    applyScreenWrite({ tint: "#808080", intensity: 1, grain: 0.4, dim: 0.2, grayscale: false });

    expect(
      isScreenEffectApplied({ tint: "#808080", intensity: 1, grain: 0.4, dim: 0.2 }),
    ).toBe(true);
    // tint 大小写不敏感
    expect(isScreenEffectApplied({ tint: "#808080", grain: 0.4, dim: 0.2, intensity: 1 })).toBe(true);
    // 数值差超容差
    expect(isScreenEffectApplied({ tint: "#808080", grain: 0.5, dim: 0.2 })).toBe(false);
    // 改了灰度
    expect(
      isScreenEffectApplied({ tint: "#808080", grain: 0.4, dim: 0.2, grayscale: true }),
    ).toBe(false);
    expect(isScreenEffectApplied(null)).toBe(false);
    expect(isScreenEffectApplied("junk")).toBe(false);
  });
});
