import { describe, expect, it } from "vitest";
import { defaultUISettings, sanitizeBag } from "./useUISettings";

/**
 * 视图切换器样式（viewSwitcherStyle）跨设备同步回来的脏值清洗：
 * 只认 "classic" / "panel"，其余一律丢弃，读方回落默认 classic（经典）。
 */
describe("视图切换样式脏值清洗（viewSwitcherStyle）", () => {
  it("合法值 classic / panel 原样保留", () => {
    for (const value of ["classic", "panel"]) {
      const bag = sanitizeBag({ viewSwitcherStyle: value });
      expect(bag.viewSwitcherStyle).toBe(value);
    }
  });

  it("非法值被丢弃（读方回落默认 classic）", () => {
    for (const bad of ["CLASSIC", "Panel", "", "segmented", "new", 1, true, null, {}]) {
      const bag = sanitizeBag({ viewSwitcherStyle: bad });
      expect("viewSwitcherStyle" in bag).toBe(false);
    }
  });

  it("默认值是 classic（经典）", () => {
    expect(defaultUISettings.viewSwitcherStyle).toBe("classic");
  });
});
