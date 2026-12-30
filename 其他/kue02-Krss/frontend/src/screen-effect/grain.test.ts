import { describe, expect, it } from "vitest";
import { grainPixels, getGrainDataURL } from "./grain";

describe("grainPixels：xorshift64 噪点", () => {
  it("生成 256×256 = 65536 个像素，alpha 落在 0..255", () => {
    const pixels = grainPixels();
    expect(pixels).toHaveLength(256 * 256);
    for (const pixel of pixels) {
      expect(pixel.alpha).toBeGreaterThanOrEqual(0);
      expect(pixel.alpha).toBeLessThanOrEqual(255);
      expect(typeof pixel.white).toBe("boolean");
    }
  });

  it("同一伪随机序列两次生成完全一致（确定性）", () => {
    expect(grainPixels()).toEqual(grainPixels());
  });

  it("白 / 黑像素都存在，alpha 不是常数", () => {
    const pixels = grainPixels();
    expect(pixels.some((p) => p.white)).toBe(true);
    expect(pixels.some((p) => !p.white)).toBe(true);
    const alphas = new Set(pixels.map((p) => p.alpha));
    expect(alphas.size).toBeGreaterThan(10);
  });
});

describe("getGrainDataURL：无 canvas 能力时安全返回 null", () => {
  it("jsdom / SSR 环境不抛错，返回 null 或 dataURL 字符串", () => {
    const url = getGrainDataURL();
    if (url !== null) {
      expect(typeof url).toBe("string");
      expect(url.startsWith("data:image/")).toBe(true);
    }
    // 缓存命中：第二次返回同值
    expect(getGrainDataURL()).toBe(url);
  });
});
