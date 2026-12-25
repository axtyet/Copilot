import { describe, expect, it } from "vitest";
import { defaultUISettings, sanitizeVideoLayoutBag } from "./useUISettings";

/**
 * issue #11：跨设备同步回来的 videoColumns 可能是脏值，
 * 这里锁定「列数只认 auto 或 2..6、旧临时键 videoCardSize 迁移后删除」的容错行为。
 */
describe("视频布局脏值清洗（issue #11：自动 + 列数直选）", () => {
  it("videoColumns 只留 auto / 2/3/4/5/6，非法值删除（读方回落默认 auto）", () => {
    for (const columns of ["auto", 2, 3, 4, 5, 6]) {
      const bag: Record<string, unknown> = { videoColumns: columns };
      sanitizeVideoLayoutBag(bag);
      expect(bag.videoColumns).toBe(columns);
    }
    for (const bad of [0, 1, 7, -2, 2.5, "4", true, null]) {
      const bag: Record<string, unknown> = { videoColumns: bad };
      sanitizeVideoLayoutBag(bag);
      expect("videoColumns" in bag).toBe(false);
    }
  });

  it("旧临时键 videoCardSize 在没有合法列数时迁移：compact→5 / standard→4 / large→3，并删除该键", () => {
    const cases: Array<[string, number]> = [
      ["compact", 5],
      ["standard", 4],
      ["large", 3],
    ];
    for (const [legacy, expected] of cases) {
      // 走 sanitizeBag 的真实路径：第二个参数带原始 videoCardSize
      const viaArg: Record<string, unknown> = {};
      sanitizeVideoLayoutBag(viaArg, legacy);
      expect(viaArg.videoColumns).toBe(expected);
      expect("videoCardSize" in viaArg).toBe(false);

      // 直接放在 bag 里也能识别（防御性）
      const viaBag: Record<string, unknown> = { videoCardSize: legacy };
      sanitizeVideoLayoutBag(viaBag);
      expect(viaBag.videoColumns).toBe(expected);
      expect("videoCardSize" in viaBag).toBe(false);
    }
  });

  it("有合法 videoColumns 时优先用它，不被 videoCardSize 覆盖；两键都在时也删掉 videoCardSize", () => {
    const bag: Record<string, unknown> = {
      videoColumns: 2,
      videoCardSize: "compact",
    };
    sanitizeVideoLayoutBag(bag, "compact");
    expect(bag.videoColumns).toBe(2);
    expect("videoCardSize" in bag).toBe(false);
  });

  it("videoColumns 非法时回退迁移 videoCardSize", () => {
    const bag: Record<string, unknown> = { videoColumns: 9 };
    sanitizeVideoLayoutBag(bag, "large");
    expect(bag.videoColumns).toBe(3);
  });

  it("合法列数与其它类型键并存时不动其它键", () => {
    const bag: Record<string, unknown> = {
      videoColumns: 3,
      entryFontSize: 16,
    };
    sanitizeVideoLayoutBag(bag);
    expect(bag.videoColumns).toBe(3);
    expect(bag.entryFontSize).toBe(16);
  });

  it("videoLayout 只留 grid / list，非法值删除（读方回落默认 grid）", () => {
    for (const layout of ["grid", "list"]) {
      const bag: Record<string, unknown> = { videoLayout: layout };
      sanitizeVideoLayoutBag(bag);
      expect(bag.videoLayout).toBe(layout);
    }
    for (const bad of ["horizontal", "GRID", "", 1, true, null]) {
      const bag: Record<string, unknown> = { videoLayout: bad };
      sanitizeVideoLayoutBag(bag);
      expect("videoLayout" in bag).toBe(false);
    }
  });

  it("默认布局是网格（grid）", () => {
    expect(defaultUISettings.videoLayout).toBe("grid");
  });
});
