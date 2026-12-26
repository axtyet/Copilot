import { beforeEach, describe, expect, it } from "vitest";
import {
  MINI_VIDEO_LAYOUT_STORAGE_KEY,
  MINI_VIDEO_MAX_WIDTH,
  MINI_VIDEO_MIN_WIDTH,
  clampMiniVideoPosition,
  clampMiniVideoWidth,
  getDefaultMiniVideoWidth,
  readMiniVideoLayout,
  writeMiniVideoLayout,
} from "./mini-video-size";

describe("视频小窗尺寸与位置持久化", () => {
  beforeEach(() => {
    window.localStorage.clear();
  });

  it("默认宽度按视口断点：手机 180 / 小平板 240 / 桌面 280；默认位置 null（右下角停靠）", () => {
    expect(getDefaultMiniVideoWidth(390)).toBe(180);
    expect(getDefaultMiniVideoWidth(700)).toBe(240);
    expect(getDefaultMiniVideoWidth(1440)).toBe(280);
    expect(readMiniVideoLayout(390)).toEqual({ width: 180, position: null });
    expect(readMiniVideoLayout(1440)).toEqual({ width: 280, position: null });
  });

  it("宽度夹紧：最小 150、最大 560，且不超过视口宽 - 16px", () => {
    expect(clampMiniVideoWidth(50, 1440)).toBe(MINI_VIDEO_MIN_WIDTH);
    expect(clampMiniVideoWidth(9999, 1440)).toBe(MINI_VIDEO_MAX_WIDTH);
    expect(clampMiniVideoWidth(9999, 390)).toBe(390 - 16);
    expect(clampMiniVideoWidth(300, 390)).toBe(300);
  });

  it("位置夹紧在安全区内（含底栏 / 播客条上界）", () => {
    const bounds = { left: 8, top: 8, right: 382, bottom: 688 };
    const size = { width: 180, height: 196 };
    expect(
      clampMiniVideoPosition({ x: -50, y: 9999 }, size, bounds),
    ).toEqual({ x: 8, y: 688 - 196 });
    expect(
      clampMiniVideoPosition({ x: 9999, y: -20 }, size, bounds),
    ).toEqual({ x: 382 - 180, y: 8 });
    expect(
      clampMiniVideoPosition({ x: 100, y: 200 }, size, bounds),
    ).toEqual({ x: 100, y: 200 });
  });

  it("写入后可读回宽度与位置（取整），覆盖旧值", () => {
    writeMiniVideoLayout({ width: 321.4, position: { x: 10.6, y: 20.2 } });
    expect(readMiniVideoLayout(1440)).toEqual({
      width: 321,
      position: { x: 11, y: 20 },
    });
    writeMiniVideoLayout({ width: 240, position: null });
    expect(readMiniVideoLayout(1440)).toEqual({ width: 240, position: null });
  });

  it("非法 / 损坏的存储回退默认；过宽的历史值按当前视口夹紧", () => {
    window.localStorage.setItem(MINI_VIDEO_LAYOUT_STORAGE_KEY, "{bad json");
    expect(readMiniVideoLayout(390)).toEqual({ width: 180, position: null });

    window.localStorage.setItem(
      MINI_VIDEO_LAYOUT_STORAGE_KEY,
      JSON.stringify({ width: 5000, position: { x: "oops", y: 10 } }),
    );
    expect(readMiniVideoLayout(390)).toEqual({
      width: 390 - 16,
      position: null,
    });
  });
});