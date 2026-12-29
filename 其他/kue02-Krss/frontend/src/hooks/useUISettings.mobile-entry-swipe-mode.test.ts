import { describe, expect, it } from "vitest";
import { defaultUISettings, sanitizeBag } from "./useUISettings";

/**
 * 移动端正文滑动切篇模式（mobileEntrySwipeMode）：
 * 旧的开/关布尔键 mobileEntrySwipeSwitch 已替换成左右 / 上下两种手势模式，默认左右滑动。
 */
describe("移动端滑动切篇模式脏值清洗（mobileEntrySwipeMode）", () => {
  it("合法值 horizontal / vertical 原样保留", () => {
    for (const value of ["horizontal", "vertical"]) {
      const bag = sanitizeBag({ mobileEntrySwipeMode: value });
      expect(bag.mobileEntrySwipeMode).toBe(value);
    }
  });

  it("非法值被丢弃（读方回落默认 horizontal）", () => {
    for (const bad of ["HORIZONTAL", "Vertical", "left", "up", "", 1, true, null, {}]) {
      const bag = sanitizeBag({ mobileEntrySwipeMode: bad });
      expect("mobileEntrySwipeMode" in bag).toBe(false);
    }
  });

  it("默认值是左右滑动 horizontal；旧布尔开关 mobileEntrySwipeSwitch 不再保留", () => {
    expect(defaultUISettings.mobileEntrySwipeMode).toBe("horizontal");
    const bag = sanitizeBag({ mobileEntrySwipeSwitch: false });
    expect("mobileEntrySwipeSwitch" in bag).toBe(false);
    expect("mobileEntrySwipeMode" in bag).toBe(false);
  });
});
