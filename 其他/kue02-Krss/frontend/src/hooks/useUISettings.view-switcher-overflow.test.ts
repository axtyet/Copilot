import { describe, expect, it } from "vitest";
import { defaultUISettings, sanitizeBag } from "./useUISettings";

/**
 * 视图切换滑动方式（viewSwitcherOverflow）跨设备同步回来的脏值清洗：
 * 只认 "scroll" / "squeeze" / "wrap"，其余一律丢弃，读方回落默认 squeeze（挤压等分）。
 */
describe("视图切换滑动方式脏值清洗（viewSwitcherOverflow）", () => {
  it("合法值 scroll / squeeze / wrap 原样保留", () => {
    for (const value of ["scroll", "squeeze", "wrap"]) {
      const bag = sanitizeBag({ viewSwitcherOverflow: value });
      expect(bag.viewSwitcherOverflow).toBe(value);
    }
  });

  it("非法值被丢弃（读方回落默认 squeeze）", () => {
    for (const bad of ["Scroll", "WRAP", "swipe", "segmented", "new", 1, true, null, {}]) {
      const bag = sanitizeBag({ viewSwitcherOverflow: bad });
      expect("viewSwitcherOverflow" in bag).toBe(false);
    }
  });

  it("默认值是 squeeze（挤压等分，不滑动不换行）", () => {
    expect(defaultUISettings.viewSwitcherOverflow).toBe("squeeze");
  });
});
